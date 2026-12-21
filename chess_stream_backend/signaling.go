package main

import (
	"encoding/json"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

const (
	signalMaxMsgBytes      = 16384
	signalReadWait         = 75 * time.Second
	signalWriteWait        = 10 * time.Second
	signalPingPeriod       = 25 * time.Second
	signalMaxMsgsPerMinute = 120
)

var allowedSignalTypes = map[string]bool{
	"offer":            true,
	"answer":           true,
	"ice":              true,
	"ice_restart":      true,
	"p2p_retry":        true,
	"fallback_livekit": true,
	"leave":            true,
	"ping":             true,
}

type signalPeer struct {
	conn             *websocket.Conn
	guestID          string
	role             string
	intentionalLeave bool
	writeMu          sync.Mutex
}

func (p *signalPeer) writeJSON(v any) error {
	p.writeMu.Lock()
	defer p.writeMu.Unlock()
	_ = p.conn.SetWriteDeadline(time.Now().Add(signalWriteWait))
	return p.conn.WriteJSON(v)
}

func (p *signalPeer) writeRaw(msg []byte) error {
	p.writeMu.Lock()
	defer p.writeMu.Unlock()
	_ = p.conn.SetWriteDeadline(time.Now().Add(signalWriteWait))
	return p.conn.WriteMessage(websocket.TextMessage, msg)
}

func (p *signalPeer) writePing() error {
	p.writeMu.Lock()
	defer p.writeMu.Unlock()
	_ = p.conn.SetWriteDeadline(time.Now().Add(signalWriteWait))
	return p.conn.WriteMessage(websocket.PingMessage, nil)
}

type signalRoom struct {
	host        *signalPeer
	joiner      *signalPeer
	everPaired  bool
	msgCount    int
	windowStart time.Time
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
	s.evictStaleRoomsLocked(time.Now())
	cfg, ok := s.rooms[roomID]
	if !ok {
		s.mu.Unlock()
		writeError(w, http.StatusNotFound, "Match room not found or expired")
		return
	}
	if role == "host" && cfg.HostGuestID != claims.Sub {
		s.mu.Unlock()
		writeError(w, http.StatusForbidden, "Not authorized as host for this room")
		return
	}
	if role == "joiner" && cfg.JoinerGuestID != claims.Sub {
		s.mu.Unlock()
		writeError(w, http.StatusForbidden, "Not authorized as joiner for this room")
		return
	}
	sr := s.signals[roomID]
	if sr != nil {
		if role == "host" && sr.host != nil && sr.host.guestID != claims.Sub {
			s.mu.Unlock()
			writeError(w, http.StatusConflict, "Signaling slot already connected")
			return
		}
		if role == "joiner" && sr.joiner != nil && sr.joiner.guestID != claims.Sub {
			s.mu.Unlock()
			writeError(w, http.StatusConflict, "Signaling slot already connected")
			return
		}
	}
	s.mu.Unlock()

	upgrader := websocket.Upgrader{
		ReadBufferSize:  4096,
		WriteBufferSize: 4096,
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
	reconnected := false
	s.mu.Lock()
	if _, exists := s.rooms[roomID]; !exists {
		s.mu.Unlock()
		_ = conn.Close()
		return
	}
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
	if hostPeer != nil && joinerPeer != nil {
		reconnected = sr.everPaired
		sr.everPaired = true
	}
	s.mu.Unlock()

	if replacedPeer != nil {
		_ = replacedPeer.conn.Close()
	}

	defer func() {
		var other *signalPeer
		intentional := false
		s.mu.Lock()
		if cur := s.signals[roomID]; cur != nil {
			if role == "host" && cur.host == peer {
				cur.host = nil
				other = cur.joiner
				intentional = peer.intentionalLeave
				if roomCfg, exists := s.rooms[roomID]; exists && !roomCfg.IsOccupied {
					delete(s.rooms, roomID)
				}
			} else if role == "joiner" && cur.joiner == peer {
				cur.joiner = nil
				other = cur.host
				intentional = peer.intentionalLeave
			}
			if cur.host == nil && cur.joiner == nil {
				delete(s.signals, roomID)
			}
		}
		s.mu.Unlock()
		if other != nil {
			if intentional {
				_ = other.writeJSON(map[string]any{"type": "peer_left"})
			} else {
				_ = other.writeJSON(map[string]any{"type": "peer_disconnected"})
			}
		}
		_ = conn.Close()
	}()

	// Notify peers once both sides are present so Host initiates WebRTC SDP Offer (or ICE renegotiation).
	if hostPeer != nil && joinerPeer != nil {
		_ = hostPeer.writeJSON(map[string]any{"type": "peer_joined", "reconnected": reconnected})
		_ = joinerPeer.writeJSON(map[string]any{"type": "peer_ready", "reconnected": reconnected})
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

		var target *signalPeer
		s.mu.Lock()
		if cur := s.signals[roomID]; cur != nil && s.allowSignalMessageLocked(cur, time.Now()) {
			if role == "host" {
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
