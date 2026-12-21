package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/gorilla/websocket"
)

const (
	signalMaxMsgBytes        = 16384
	maxSpectatorStateBytes   = 4096
	signalReadWait           = 75 * time.Second
	signalWriteWait          = 5 * time.Second
	signalPingPeriod         = 25 * time.Second
	signalMaxMsgsPerMinute   = 180
	spectatorSendQueueLength = 8
)

var allowedSignalTypes = map[string]bool{
	"offer":            true,
	"answer":           true,
	"ice":              true,
	"ice_restart":      true,
	"p2p_retry":        true,
	"fallback_livekit": true,
	"spectator_state":  true,
	"leave":            true,
	"ping":             true,
}

type signalPeer struct {
	conn             *websocket.Conn
	guestID          string
	role             string
	intentionalLeave bool
	writeMu          sync.Mutex
	sendCh           chan []byte // Non-nil for spectators (non-blocking pump; never closed)
	endCh            chan []byte // Cap-1 graceful end notice channel for spectators
	closed           atomic.Bool
}

func (p *signalPeer) writeJSON(v any) error {
	raw, err := json.Marshal(v)
	if err != nil {
		return err
	}
	return p.writeRaw(raw)
}

func (p *signalPeer) writeRaw(msg []byte) error {
	return p.writeRawWithDeadline(msg, signalWriteWait)
}

func (p *signalPeer) writeRawWithDeadline(msg []byte, timeout time.Duration) error {
	p.writeMu.Lock()
	defer p.writeMu.Unlock()
	_ = p.conn.SetWriteDeadline(time.Now().Add(timeout))
	return p.conn.WriteMessage(websocket.TextMessage, msg)
}

func (p *signalPeer) writePing() error {
	p.writeMu.Lock()
	defer p.writeMu.Unlock()
	_ = p.conn.SetWriteDeadline(time.Now().Add(signalWriteWait))
	return p.conn.WriteMessage(websocket.PingMessage, nil)
}

// tryEnqueueRaw pushes raw bytes to a spectator's non-blocking writer queue.
// If the spectator is backed up (slow network), the oldest stale snapshot is
// dropped in favor of the latest chess state so healthy peers are NEVER blocked.
func (p *signalPeer) tryEnqueueRaw(msg []byte) bool {
	if p.closed.Load() {
		return false
	}
	if p.sendCh == nil {
		return p.writeRaw(msg) == nil
	}
	select {
	case p.sendCh <- msg:
		return true
	default:
		select {
		case <-p.sendCh:
		default:
		}
		select {
		case p.sendCh <- msg:
			return true
		default:
			return false
		}
	}
}

// signalEnd triggers non-blocking delivery of a final match_ended notice and socket close.
func (p *signalPeer) signalEnd(endMsg []byte) {
	if p.closed.Swap(true) {
		return
	}
	if p.endCh != nil {
		select {
		case p.endCh <- endMsg:
			return
		default:
		}
	}
	if p.conn != nil {
		_ = p.conn.Close()
	}
}

func closeSpectatorsAsync(specs []*signalPeer, reason string) {
	if len(specs) == 0 {
		return
	}
	msg, _ := json.Marshal(map[string]any{
		"type":   "match_ended",
		"reason": reason,
	})
	for _, sp := range specs {
		sp.signalEnd(msg)
	}
}

type signalRoom struct {
	host          *signalPeer
	joiner        *signalPeer
	spectators    map[*signalPeer]struct{}
	lastStateRaw  []byte
	lastSyncReqAt time.Time
	everPaired    bool
	msgCount      int
	windowStart   time.Time
}

func (sr *signalRoom) snapshotSpectatorsLocked() []*signalPeer {
	if len(sr.spectators) == 0 {
		return nil
	}
	out := make([]*signalPeer, 0, len(sr.spectators))
	for sp := range sr.spectators {
		out = append(out, sp)
	}
	return out
}

// takeSpectatorsLocked detaches all spectators from the room under s.mu and updates the
// global spectator counter so callers can close them cleanly AFTER releasing s.mu.
func (sr *signalRoom) takeSpectatorsLocked(s *Server) []*signalPeer {
	if len(sr.spectators) == 0 {
		return nil
	}
	out := make([]*signalPeer, 0, len(sr.spectators))
	for sp := range sr.spectators {
		out = append(out, sp)
	}
	s.totalSpectators.Add(-int64(len(out)))
	sr.spectators = nil
	return out
}

func (s *Server) allowSignalMessageLocked(sr *signalRoom, now time.Time) bool {
	if sr.windowStart.IsZero() || now.Sub(sr.windowStart) > time.Minute {
		sr.windowStart = now
		sr.msgCount = 0
	}
	if sr.msgCount >= signalMaxMsgsPerMinute {
		return false
	}
	sr.msgCount++
	return true
}

func (s *Server) handleSignalWS(w http.ResponseWriter, r *http.Request) {
	if !s.enforceRateLimit(w, r, s.joinLimiter) {
		return
	}

	rawTok := strings.TrimSpace(r.URL.Query().Get("token"))
	if rawTok == "" {
		if authHeader := strings.TrimSpace(r.Header.Get("Authorization")); strings.HasPrefix(strings.ToLower(authHeader), "bearer ") {
			rawTok = strings.TrimSpace(authHeader[7:])
		}
	}
	claims, err := s.verifyGuestToken(rawTok)
	if err != nil {
		writeError(w, http.StatusUnauthorized, "Valid session token required for signaling")
		return
	}

	roomID := strings.TrimSpace(r.URL.Query().Get("room_id"))
	role := strings.TrimSpace(strings.ToLower(r.URL.Query().Get("role")))
	if !validRoomIDRegex.MatchString(roomID) || (role != "host" && role != "joiner") {
		writeError(w, http.StatusBadRequest, "Valid room_id and role (host|joiner) are required")
		return
	}

	// Verify caller belongs to this room and slot is available.
	s.mu.Lock()
	orphans := s.evictStaleRoomsLocked(time.Now())
	cfg, ok := s.rooms[roomID]
	if !ok {
		s.mu.Unlock()
		closeSpectatorsAsync(orphans, "Match expired")
		writeError(w, http.StatusNotFound, "Match room not found or expired")
		return
	}
	if role == "host" && cfg.HostGuestID != claims.Sub {
		s.mu.Unlock()
		closeSpectatorsAsync(orphans, "Match expired")
		writeError(w, http.StatusForbidden, "Not authorized as host for this room")
		return
	}
	if role == "joiner" && cfg.JoinerGuestID != claims.Sub {
		s.mu.Unlock()
		closeSpectatorsAsync(orphans, "Match expired")
		writeError(w, http.StatusForbidden, "Not authorized as joiner for this room")
		return
	}
	sr := s.signals[roomID]
	if sr != nil {
		if role == "host" && sr.host != nil && sr.host.guestID != claims.Sub {
			s.mu.Unlock()
			closeSpectatorsAsync(orphans, "Match expired")
			writeError(w, http.StatusConflict, "Signaling slot already connected")
			return
		}
		if role == "joiner" && sr.joiner != nil && sr.joiner.guestID != claims.Sub {
			s.mu.Unlock()
			closeSpectatorsAsync(orphans, "Match expired")
			writeError(w, http.StatusConflict, "Signaling slot already connected")
			return
		}
	}
	s.mu.Unlock()
	closeSpectatorsAsync(orphans, "Match expired")

	upgrader := websocket.Upgrader{
		ReadBufferSize:  2048,
		WriteBufferSize: 2048,
		WriteBufferPool: &s.wsWritePool,
		CheckOrigin: func(req *http.Request) bool {
			origin := strings.TrimRight(strings.TrimSpace(req.Header.Get("Origin")), "/")
			if origin == "" {
				return true // native Android/iOS/desktop clients send no Origin header
			}
			return s.isOriginAllowed(origin)
		},
	}

	conn, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		return
	}

	peer := &signalPeer{
		conn:    conn,
		guestID: claims.Sub,
		role:    role,
	}

	var hostPeer, joinerPeer, replacedPeer *signalPeer
	var existingSpecs int
	reconnected := false
	s.mu.Lock()
	roomCfg, exists := s.rooms[roomID]
	if !exists {
		s.mu.Unlock()
		_ = conn.Close()
		return
	}
	roomCfg.LastEmptyAt = time.Time{}
	sr = s.signals[roomID]
	if sr == nil {
		sr = &signalRoom{}
		s.signals[roomID] = sr
	}
	if role == "host" {
		if sr.host != nil {
			if sr.host.guestID != claims.Sub {
				s.mu.Unlock()
				_ = conn.Close()
				return
			}
			replacedPeer = sr.host
		}
		sr.host = peer
	} else {
		if sr.joiner != nil {
			if sr.joiner.guestID != claims.Sub {
				s.mu.Unlock()
				_ = conn.Close()
				return
			}
			replacedPeer = sr.joiner
		}
		sr.joiner = peer
	}
	hostPeer = sr.host
	joinerPeer = sr.joiner
	existingSpecs = len(sr.spectators)
	if hostPeer != nil && joinerPeer != nil {
		reconnected = sr.everPaired
		sr.everPaired = true
	}
	s.bumpLobbyVersion()
	s.mu.Unlock()

	if replacedPeer != nil {
		_ = replacedPeer.conn.Close()
	}

	defer func() {
		var other *signalPeer
		var lingeringSpecs []*signalPeer
		endReason := "Players disconnected"
		intentional := false
		promoted := false
		var promotedName, promotedColor string

		s.mu.Lock()
		if cur := s.signals[roomID]; cur != nil {
			curRole := peer.role
			intentional = peer.intentionalLeave
			if curRole == "host" && cur.host == peer {
				cur.host = nil
				other = cur.joiner
			} else if curRole == "joiner" && cur.joiner == peer {
				cur.joiner = nil
				other = cur.host
			}

			roomCfg, exists := s.rooms[roomID]
			if other != nil && intentional && exists {
				// Leaving player explicitly clicked Leave -> immediately promote
				// the remaining player to Host and re-list the room for Find Session!
				now := time.Now()
				other.role = "host"
				cur.host = other
				cur.joiner = nil
				cur.everPaired = false
				cur.lastStateRaw = nil
				lingeringSpecs = cur.takeSpectatorsLocked(s)
				endReason = "Match ended"
				roomCfg.HostGuestID = other.guestID
				roomCfg.JoinerGuestID = ""
				roomCfg.IsOccupied = false
				roomCfg.CreatedAt = now
				roomCfg.OccupiedAt = time.Time{}
				roomCfg.LiveKitFallbackAt = time.Time{}
				roomCfg.LastEmptyAt = time.Time{}
				promoted = true
				promotedName = roomCfg.SessionName
				promotedColor = roomCfg.HostColor
			} else if cur.host == nil && cur.joiner == nil {
				// Detach spectators under lock; notify & close them OUTSIDE s.mu!
				lingeringSpecs = cur.takeSpectatorsLocked(s)
				delete(s.signals, roomID)
				if exists {
					if !roomCfg.IsOccupied || intentional {
						delete(s.rooms, roomID)
						s.activeRooms.Store(int64(len(s.rooms)))
					} else {
						roomCfg.LastEmptyAt = time.Now()
					}
				}
			}
			s.bumpLobbyVersion()
		}
		s.mu.Unlock()

		// Perform all socket writes & closes strictly outside s.mu so slow sockets can NEVER stall the server.
		closeSpectatorsAsync(lingeringSpecs, endReason)

		if other != nil {
			if promoted {
				_ = other.writeJSON(map[string]any{
					"type":         "promoted_to_host",
					"room_id":      roomID,
					"session_name": promotedName,
					"color":        promotedColor,
				})
			} else if intentional {
				_ = other.writeJSON(map[string]any{"type": "peer_left"})
			} else {
				_ = other.writeJSON(map[string]any{
					"type":          "peer_disconnected",
					"grace_seconds": 50,
				})
			}
		}
		_ = conn.Close()
	}()

	// Notify peers once both sides are present so Host initiates WebRTC SDP Offer (or ICE renegotiation).
	if hostPeer != nil && joinerPeer != nil {
		_ = hostPeer.writeJSON(map[string]any{"type": "peer_joined", "reconnected": reconnected})
		_ = joinerPeer.writeJSON(map[string]any{"type": "peer_ready", "reconnected": reconnected})
	}
	if existingSpecs > 0 {
		_ = peer.writeJSON(map[string]any{
			"type":           "spectator_count",
			"count":          existingSpecs,
			"max_spectators": s.cfg.MaxSpectatorsPerRoom,
		})
	}

	conn.SetReadLimit(signalMaxMsgBytes)
	_ = conn.SetReadDeadline(time.Now().Add(signalReadWait))
	conn.SetPongHandler(func(string) error {
		return conn.SetReadDeadline(time.Now().Add(signalReadWait))
	})

	doneCh := make(chan struct{})
	defer close(doneCh)
	go func() {
		ticker := time.NewTicker(signalPingPeriod)
		defer ticker.Stop()
		for {
			select {
			case <-ticker.C:
				if err := peer.writePing(); err != nil {
					_ = conn.Close()
					return
				}
			case <-doneCh:
				return
			}
		}
	}()

	for {
		msgType, raw, err := conn.ReadMessage()
		if err != nil {
			return
		}
		if msgType != websocket.TextMessage {
			continue
		}
		_ = conn.SetReadDeadline(time.Now().Add(signalReadWait))

		var env struct {
			Type string `json:"type"`
		}
		if err := json.Unmarshal(raw, &env); err != nil || !allowedSignalTypes[env.Type] {
			continue
		}
		if env.Type == "ping" {
			_ = peer.writeJSON(map[string]any{"type": "pong"})
			continue
		}
		if env.Type == "leave" {
			s.mu.Lock()
			peer.intentionalLeave = true
			s.mu.Unlock()
			return
		}
		if env.Type == "spectator_state" {
			if len(raw) > maxSpectatorStateBytes {
				continue
			}
			var specs []*signalPeer
			var immutable []byte
			s.mu.Lock()
			if cur := s.signals[roomID]; cur != nil && s.allowSignalMessageLocked(cur, time.Now()) {
				immutable = make([]byte, len(raw))
				copy(immutable, raw)
				cur.lastStateRaw = immutable
				specs = cur.snapshotSpectatorsLocked()
			}
			s.mu.Unlock()
			// Non-blocking zero-copy fan-out: slow spectators drop stale snapshots instead of stalling players!
			for _, sp := range specs {
				sp.tryEnqueueRaw(immutable)
			}
			continue
		}

		var target *signalPeer
		s.mu.Lock()
		if cur := s.signals[roomID]; cur != nil && s.allowSignalMessageLocked(cur, time.Now()) {
			if peer.role == "host" {
				target = cur.joiner
			} else {
				target = cur.host
			}
		}
		s.mu.Unlock()

		if target != nil {
			_ = target.writeRaw(raw)
		}
	}
}

// handleSpectateWS allows read-only spectators (up to MaxSpectatorsPerRoom per match and
// MaxTotalSpectators server-wide) to watch a live public chess match (board, moves, clocks only —
// zero video/audio/chat) using a shared buffer pool and non-blocking writer pump.
func (s *Server) handleSpectateWS(w http.ResponseWriter, r *http.Request) {
	if !s.enforceRateLimit(w, r, s.joinLimiter) {
		return
	}

	rawTok := strings.TrimSpace(r.URL.Query().Get("token"))
	if rawTok == "" {
		if authHeader := strings.TrimSpace(r.Header.Get("Authorization")); strings.HasPrefix(strings.ToLower(authHeader), "bearer ") {
			rawTok = strings.TrimSpace(authHeader[7:])
		}
	}
	claims, err := s.verifyGuestToken(rawTok)
	if err != nil {
		writeError(w, http.StatusUnauthorized, "Valid session token required to spectate")
		return
	}

	roomID := strings.TrimSpace(r.URL.Query().Get("room_id"))
	if !validRoomIDRegex.MatchString(roomID) {
		writeError(w, http.StatusBadRequest, "Valid room_id is required")
		return
	}

	maxPerRoom := s.cfg.MaxSpectatorsPerRoom
	maxGlobal := int64(s.cfg.MaxTotalSpectators)

	if s.totalSpectators.Load() >= maxGlobal {
		writeError(w, http.StatusServiceUnavailable, "Global spectator capacity reached. Please try again shortly.")
		return
	}

	s.mu.RLock()
	cfg, ok := s.rooms[roomID]
	if !ok {
		s.mu.RUnlock()
		writeError(w, http.StatusNotFound, "Live match not found or already ended")
		return
	}
	if cfg.IsPrivate {
		s.mu.RUnlock()
		writeError(w, http.StatusForbidden, "Cannot spectate a private room")
		return
	}
	if !cfg.IsOccupied {
		s.mu.RUnlock()
		writeError(w, http.StatusConflict, "Match has not started yet")
		return
	}
	sr := s.signals[roomID]
	if sr == nil || (sr.host == nil && sr.joiner == nil) {
		s.mu.RUnlock()
		writeError(w, http.StatusNotFound, "Live match is no longer active")
		return
	}
	if len(sr.spectators) >= maxPerRoom {
		s.mu.RUnlock()
		writeError(w, http.StatusConflict, fmt.Sprintf("Spectator limit reached (max %d watching this match)", maxPerRoom))
		return
	}
	sessionName := cfg.SessionName
	gameMins := cfg.GameMinutes
	incSecs := cfg.IncrementSeconds
	s.mu.RUnlock()

	upgrader := websocket.Upgrader{
		ReadBufferSize:  512,
		WriteBufferSize: 1024,
		WriteBufferPool: &s.wsWritePool,
		CheckOrigin: func(req *http.Request) bool {
			origin := strings.TrimRight(strings.TrimSpace(req.Header.Get("Origin")), "/")
			if origin == "" {
				return true
			}
			return s.isOriginAllowed(origin)
		},
	}

	conn, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		return
	}

	spec := &signalPeer{
		conn:    conn,
		guestID: claims.Sub,
		role:    "spectator",
		sendCh:  make(chan []byte, spectatorSendQueueLength),
		endCh:   make(chan []byte, 1),
	}

	var hostPeer, joinerPeer *signalPeer
	var allSpecs []*signalPeer
	var cachedState []byte
	var specCount int
	shouldSyncReq := false
	now := time.Now()

	s.mu.Lock()
	sr = s.signals[roomID]
	if sr == nil || (sr.host == nil && sr.joiner == nil) || len(sr.spectators) >= maxPerRoom || s.totalSpectators.Load() >= maxGlobal {
		s.mu.Unlock()
		_ = conn.Close()
		return
	}
	if sr.spectators == nil {
		sr.spectators = make(map[*signalPeer]struct{}, 4)
	}
	sr.spectators[spec] = struct{}{}
	s.totalSpectators.Add(1)
	specCount = len(sr.spectators)
	hostPeer = sr.host
	joinerPeer = sr.joiner
	allSpecs = sr.snapshotSpectatorsLocked()
	if len(sr.lastStateRaw) > 0 {
		cachedState = sr.lastStateRaw // immutable byte slice
	}
	if len(cachedState) == 0 || specCount == 1 || now.Sub(sr.lastSyncReqAt) >= 3*time.Second {
		sr.lastSyncReqAt = now
		shouldSyncReq = true
	}
	s.bumpLobbyVersion()
	s.mu.Unlock()

	// Single combined writer + ping pump goroutine (zero head-of-line blocking for any room).
	doneCh := make(chan struct{})
	go func() {
		ticker := time.NewTicker(signalPingPeriod)
		defer ticker.Stop()
		for {
			select {
			case msg := <-spec.sendCh:
				if err := spec.writeRaw(msg); err != nil {
					spec.closed.Store(true)
					_ = conn.Close()
					return
				}
			case endMsg := <-spec.endCh:
				if len(endMsg) > 0 {
					_ = spec.writeRawWithDeadline(endMsg, 1*time.Second)
				}
				spec.closed.Store(true)
				_ = conn.Close()
				return
			case <-ticker.C:
				if err := spec.writePing(); err != nil {
					spec.closed.Store(true)
					_ = conn.Close()
					return
				}
			case <-doneCh:
				return
			}
		}
	}()

	defer func() {
		var hPeer, jPeer *signalPeer
		var remSpecs []*signalPeer
		var remCount int
		wasPresent := false

		s.mu.Lock()
		if cur := s.signals[roomID]; cur != nil && cur.spectators != nil {
			if _, ok := cur.spectators[spec]; ok {
				delete(cur.spectators, spec)
				s.totalSpectators.Add(-1)
				wasPresent = true
				remCount = len(cur.spectators)
				hPeer = cur.host
				jPeer = cur.joiner
				remSpecs = cur.snapshotSpectatorsLocked()
				s.bumpLobbyVersion()
			}
		}
		s.mu.Unlock()

		spec.closed.Store(true)
		close(doneCh)
		_ = conn.Close()

		if wasPresent {
			countBytes, _ := json.Marshal(map[string]any{
				"type":           "spectator_count",
				"count":          remCount,
				"max_spectators": maxPerRoom,
			})
			if hPeer != nil {
				_ = hPeer.writeRaw(countBytes)
			}
			if jPeer != nil {
				_ = jPeer.writeRaw(countBytes)
			}
			for _, sp := range remSpecs {
				sp.tryEnqueueRaw(countBytes)
			}
		}
	}()

	// Enqueue welcome + cached board state immediately via non-blocking pump
	welcomeBytes, _ := json.Marshal(map[string]any{
		"type":              "spectator_welcome",
		"room_id":           roomID,
		"session_name":      sessionName,
		"game_minutes":      gameMins,
		"increment_seconds": incSecs,
		"spectators":        specCount,
		"max_spectators":    maxPerRoom,
	})
	spec.tryEnqueueRaw(welcomeBytes)
	if len(cachedState) > 0 {
		spec.tryEnqueueRaw(cachedState)
	}

	// Pre-marshal spectator_count ONCE and fan out non-blockingly!
	countBytes, _ := json.Marshal(map[string]any{
		"type":           "spectator_count",
		"count":          specCount,
		"max_spectators": maxPerRoom,
	})
	syncReqBytes := []byte(`{"type":"spectator_sync_request"}`)

	if hostPeer != nil {
		_ = hostPeer.writeRaw(countBytes)
		if shouldSyncReq {
			_ = hostPeer.writeRaw(syncReqBytes)
		}
	}
	if joinerPeer != nil {
		_ = joinerPeer.writeRaw(countBytes)
		if hostPeer == nil && shouldSyncReq {
			_ = joinerPeer.writeRaw(syncReqBytes)
		}
	}
	for _, sp := range allSpecs {
		if sp != spec {
			sp.tryEnqueueRaw(countBytes)
		}
	}

	conn.SetReadLimit(512)
	_ = conn.SetReadDeadline(time.Now().Add(signalReadWait))
	conn.SetPongHandler(func(string) error {
		return conn.SetReadDeadline(time.Now().Add(signalReadWait))
	})

	// Spectators are strictly read-only (only ping/pong keepalive accepted)
	pongBytes := []byte(`{"type":"pong"}`)
	for {
		msgType, raw, err := conn.ReadMessage()
		if err != nil {
			return
		}
		if msgType != websocket.TextMessage {
			continue
		}
		_ = conn.SetReadDeadline(time.Now().Add(signalReadWait))
		var env struct {
			Type string `json:"type"`
		}
		if json.Unmarshal(raw, &env) == nil && env.Type == "ping" {
			spec.tryEnqueueRaw(pongBytes)
		}
	}
}
