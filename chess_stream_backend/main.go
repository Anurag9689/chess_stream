package main

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"hash"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/livekit/protocol/auth"
)

const (
	roomIDAlphabet               = "abcdefghjkmnpqrstuvwxyz23456789"
	maxJSONBodyBytes             = 4096
	challengeTTL                 = 2 * time.Minute
	sessionTokenTTL              = 24 * time.Hour
	defaultPoWDiff               = 18
	defaultMaxRooms              = 100
	defaultWaitTTLMin            = 15
	defaultActiveTTLMin          = 1440 // 24 hours for Direct P2P sessions
	defaultLiveKitMaxMin         = 10   // Strict 10-minute cap for LiveKit Cloud fallback
	defaultEmptyRoomGraceSec     = 55   // Evict rooms with 0 connected sockets after 55s
	defaultMaxSpectatorsPerRoom  = 50   // Configurable via MAX_SPECTATORS_PER_ROOM (1..500)
	defaultMaxTotalSpectators    = 1000 // Global spectator cap protecting RAM & FDs
	ipLimiterShards              = 64
	ipLimiterMaxEntriesPerShard  = 1024 // 64 * 1024 = 65,536 max tracked IPs (~4 MiB ceiling)
	maxTrackedNonces             = 16384
)

var (
	sessionAdjectives = []string{
		"Velvet", "Crimson", "Golden", "Silver", "Midnight", "Emerald",
		"Royal", "Cobalt", "Amber", "Obsidian", "Aurora", "Stellar",
		"Noble", "Swift", "Silent", "Radiant", "Arctic", "Blazing",
		"Ivory", "Cosmic", "Mystic", "Iron", "Thunder", "Sapphire",
	}
	sessionNouns = []string{
		"Knight", "Gambit", "Rook", "Queen", "Bishop", "Citadel",
		"Crown", "Castle", "Palace", "Fortress", "Endgame", "Fork",
		"Tempo", "Vanguard", "Master", "Arena", "Duel", "Chronicle",
		"Opening", "Tactic", "Spire", "Lancer", "Shield", "Beacon",
	}
)

var validRoomIDRegex = regexp.MustCompile(`^[a-zA-Z0-9_-]{4,36}$`)

// ServerConfig holds runtime configuration loaded from environment variables.
type ServerConfig struct {
	Domain             string
	Port               string
	LiveKitURL         string
	LiveKitAPIKey      string
	LiveKitAPISecret   string
	SessionSecret      []byte
	CORSAllowedOrigins string
	TurnstileSecretKey string
	TurnstileVerifyURL string
	PoWDifficulty        int
	MaxActiveRooms       int
	MaxSpectatorsPerRoom int
	MaxTotalSpectators   int
	WaitingRoomTTL       time.Duration
	ActiveRoomTTL        time.Duration
	LiveKitMaxSession    time.Duration
	TrustProxyHeaders    bool
	CreateRateLimit      int
	CreateRateWindow     time.Duration
	JoinRateLimit        int
	JoinRateWindow       time.Duration
	ListRateLimit        int
	ListRateWindow       time.Duration
	AuthRateLimit        int
	AuthRateWindow       time.Duration
}

func loadConfigFromEnv() ServerConfig {
	domain := strings.TrimSpace(getEnv("DOMAIN", "0.0.0.0"))
	port := strings.TrimSpace(getEnv("PORT", "8080"))

	secretStr := strings.TrimSpace(os.Getenv("SESSION_SECRET"))
	var secret []byte
	if secretStr != "" {
		secret = []byte(secretStr)
	} else {
		secret = make([]byte, 32)
		if _, err := rand.Read(secret); err != nil {
			log.Fatalf("failed to generate ephemeral session secret: %v", err)
		}
		log.Println("WARNING: SESSION_SECRET not set; using ephemeral key (sessions reset on restart)")
	}

	trustProxy := domain == "127.0.0.1" || domain == "::1"
	if raw := strings.ToLower(strings.TrimSpace(os.Getenv("TRUST_PROXY_HEADERS"))); raw != "" {
		trustProxy = raw == "true" || raw == "1" || raw == "yes"
	}

	return ServerConfig{
		Domain:             domain,
		Port:               port,
		LiveKitURL:         strings.TrimSpace(os.Getenv("LIVEKIT_URL")),
		LiveKitAPIKey:      strings.TrimSpace(os.Getenv("LIVEKIT_API_KEY")),
		LiveKitAPISecret:   strings.TrimSpace(os.Getenv("LIVEKIT_API_SECRET")),
		SessionSecret:      secret,
		CORSAllowedOrigins: strings.TrimSpace(getEnv("CORS_ALLOWED_ORIGINS", "*")),
		TurnstileSecretKey: strings.TrimSpace(os.Getenv("TURNSTILE_SECRET_KEY")),
		TurnstileVerifyURL: strings.TrimSpace(getEnv("TURNSTILE_VERIFY_URL", "https://challenges.cloudflare.com/turnstile/v0/siteverify")),
		PoWDifficulty:        getEnvInt("POW_DIFFICULTY", defaultPoWDiff, 4, 24),
		MaxActiveRooms:       getEnvInt("MAX_ACTIVE_ROOMS", defaultMaxRooms, 1, 10000),
		MaxSpectatorsPerRoom: getEnvInt("MAX_SPECTATORS_PER_ROOM", defaultMaxSpectatorsPerRoom, 1, 500),
		MaxTotalSpectators:   getEnvInt("MAX_TOTAL_SPECTATORS", defaultMaxTotalSpectators, 10, 4000),
		WaitingRoomTTL:       time.Duration(getEnvInt("WAITING_ROOM_TTL_MIN", defaultWaitTTLMin, 1, 120)) * time.Minute,
		ActiveRoomTTL:        time.Duration(getEnvInt("ACTIVE_ROOM_TTL_MIN", defaultActiveTTLMin, 5, 2880)) * time.Minute,
		LiveKitMaxSession:    time.Duration(getEnvInt("LIVEKIT_MAX_SESSION_MIN", defaultLiveKitMaxMin, 1, 30)) * time.Minute,
		TrustProxyHeaders:    trustProxy,
		CreateRateLimit:      getEnvInt("RATE_LIMIT_CREATE", 5, 1, 1000),
		CreateRateWindow:     10 * time.Minute,
		JoinRateLimit:        getEnvInt("RATE_LIMIT_JOIN", 60, 1, 5000),
		JoinRateWindow:       1 * time.Minute,
		ListRateLimit:        getEnvInt("RATE_LIMIT_LIST", 120, 1, 5000),
		ListRateWindow:       1 * time.Minute,
		AuthRateLimit:        getEnvInt("RATE_LIMIT_AUTH", 30, 1, 5000),
		AuthRateWindow:       1 * time.Minute,
	}
}

func getEnv(key, fallback string) string {
	if value, ok := os.LookupEnv(key); ok {
		return value
	}
	return fallback
}

func getEnvInt(key string, fallback, minVal, maxVal int) int {
	raw := strings.TrimSpace(os.Getenv(key))
	if raw == "" {
		return fallback
	}
	n, err := strconv.Atoi(raw)
	if err != nil {
		return fallback
	}
	if n < minVal {
		return minVal
	}
	if n > maxVal {
		return maxVal
	}
	return n
}

// SessionConfig stores configuration for an active or waiting chess match room.
type SessionConfig struct {
	RoomID            string    `json:"room_id"`
	SessionName       string    `json:"session_name"`
	HostGuestID       string    `json:"-"`
	JoinerGuestID     string    `json:"-"`
	GameMinutes       int       `json:"game_minutes"`
	IncrementSeconds  int       `json:"increment_seconds"`
	StartMuted        bool      `json:"start_muted"`
	StartCameraOff    bool      `json:"start_camera_off"`
	StartChatOff      bool      `json:"start_chat_off"`
	IsPrivate         bool      `json:"is_private"`
	ForceP2P          bool      `json:"force_p2p"`
	HostColor         string    `json:"host_color"`
	JoinerColor       string    `json:"joiner_color"`
	IsOccupied        bool      `json:"is_occupied"`
	CreatedAt         time.Time `json:"created_at"`
	OccupiedAt        time.Time `json:"occupied_at,omitempty"`
	LiveKitFallbackAt time.Time `json:"-"`
	LastEmptyAt       time.Time `json:"-"`
}

// GuestClaims is the payload of a signed 24h guest session token.
type GuestClaims struct {
	Sub    string `json:"sub"`
	Method string `json:"m"`
	Iat    int64  `json:"iat"`
	Exp    int64  `json:"exp"`
}

// ipWindow tracks a fixed-size O(1) sliding-window counter per IP (24 bytes, zero slice allocs).
type ipWindow struct {
	windowStart int64
	prevCount   int32
	currCount   int32
}

type ipLimiterShard struct {
	mu          sync.Mutex
	buckets     map[string]ipWindow
	lastCleanup int64
}

// ipLimiter implements a 64-shard, O(1), strictly-bounded-memory sliding-window
// per-IP rate limiter capable of sustaining 100k+ req/min without O(N^2) lock stalls.
type ipLimiter struct {
	limit      int
	windowNano int64
	shards     [ipLimiterShards]ipLimiterShard
}

func newIPLimiter(limit int, window time.Duration) *ipLimiter {
	if limit <= 0 {
		limit = 60
	}
	if window <= 0 {
		window = time.Minute
	}
	now := time.Now().UnixNano()
	l := &ipLimiter{
		limit:      limit,
		windowNano: window.Nanoseconds(),
	}
	for i := range l.shards {
		l.shards[i].buckets = make(map[string]ipWindow, 64)
		l.shards[i].lastCleanup = now
	}
	return l
}

func fnv32a(s string) uint32 {
	var h uint32 = 2166136261
	for i := 0; i < len(s); i++ {
		h ^= uint32(s[i])
		h *= 16777619
	}
	return h
}

func (l *ipLimiter) Allow(ip string) (bool, time.Duration) {
	nowNano := time.Now().UnixNano()
	winNano := l.windowNano
	sh := &l.shards[fnv32a(ip)&(ipLimiterShards-1)]

	sh.mu.Lock()
	defer sh.mu.Unlock()

	// Time-bounded periodic sweep (at most once every 30s per shard; never O(N^2) per request).
	if nowNano-sh.lastCleanup >= int64(30*time.Second) {
		for k, b := range sh.buckets {
			if nowNano-b.windowStart >= 2*winNano {
				delete(sh.buckets, k)
			}
		}
		sh.lastCleanup = nowNano
	}

	b, exists := sh.buckets[ip]
	if !exists {
		if len(sh.buckets) >= ipLimiterMaxEntriesPerShard {
			// Hard memory cap: sweep expired entries at most once every 5s, otherwise O(1) evict 1 entry.
			if nowNano-sh.lastCleanup >= int64(5*time.Second) {
				for k, v := range sh.buckets {
					if nowNano-v.windowStart >= 2*winNano {
						delete(sh.buckets, k)
					}
				}
				sh.lastCleanup = nowNano
			}
			if len(sh.buckets) >= ipLimiterMaxEntriesPerShard {
				for k := range sh.buckets {
					delete(sh.buckets, k)
					break
				}
			}
		}
		sh.buckets[ip] = ipWindow{windowStart: nowNano, currCount: 1}
		return true, 0
	}

	elapsed := nowNano - b.windowStart
	if elapsed >= 2*winNano {
		sh.buckets[ip] = ipWindow{windowStart: nowNano, currCount: 1}
		return true, 0
	}
	if elapsed >= winNano {
		b.prevCount = b.currCount
		b.currCount = 0
		b.windowStart += winNano
		elapsed = nowNano - b.windowStart
	}

	weight := float64(winNano-elapsed) / float64(winNano)
	est := float64(b.currCount) + float64(b.prevCount)*weight
	if est >= float64(l.limit) {
		retryAfter := time.Duration(winNano - elapsed)
		if retryAfter < time.Second {
			retryAfter = time.Second
		}
		sh.buckets[ip] = b
		return false, retryAfter
	}

	b.currCount++
	sh.buckets[ip] = b
	return true, 0
}

func (l *ipLimiter) SweepExpired() {
	nowNano := time.Now().UnixNano()
	winNano := l.windowNano
	for i := range l.shards {
		sh := &l.shards[i]
		sh.mu.Lock()
		for k, b := range sh.buckets {
			if nowNano-b.windowStart >= 2*winNano {
				delete(sh.buckets, k)
			}
		}
		sh.lastCleanup = nowNano
		sh.mu.Unlock()
	}
}

// corsWildcardPattern matches origins like "https://*.pages.dev".
type corsWildcardPattern struct {
	schemePrefix string
	domainSuffix string
}

func (p corsWildcardPattern) matches(origin string) bool {
	if len(origin) <= len(p.schemePrefix)+len(p.domainSuffix) {
		return false
	}
	if !strings.HasPrefix(origin, p.schemePrefix) || !strings.HasSuffix(origin, p.domainSuffix) {
		return false
	}
	sub := origin[len(p.schemePrefix) : len(origin)-len(p.domainSuffix)]
	if sub == "" || strings.HasPrefix(sub, ".") || strings.HasSuffix(sub, ".") {
		return false
	}
	return !strings.ContainsAny(sub, "/?#@:\\ \t\r\n")
}

// cachedLobbySnapshot stores an immutable pre-marshaled JSON payload for GET /api/session/list
// so 100k+ req/min traffic can be served completely lock-free with zero JSON/sort overhead.
type cachedLobbySnapshot struct {
	version uint64
	builtAt time.Time
	body    []byte
}

// Server encapsulates state, rate limiters, anti-bot verification, and LiveKit token signing.
type Server struct {
	cfg        ServerConfig
	httpClient *http.Client

	corsWildcard bool
	corsExact    map[string]struct{}
	corsPatterns []corsWildcardPattern

	mu      sync.RWMutex
	rooms   map[string]*SessionConfig
	signals map[string]*signalRoom

	activeRooms     atomic.Int64
	totalSpectators atomic.Int64
	lobbyVersion    atomic.Uint64
	lastEvictNano   atomic.Int64
	lobbyCache      atomic.Pointer[cachedLobbySnapshot]
	lobbyRebuildMu  sync.Mutex

	hmacPool    sync.Pool
	wsWritePool sync.Pool

	noncesMu       sync.Mutex
	usedNonces     map[string]time.Time
	lastNonceSweep time.Time

	createLimiter *ipLimiter
	joinLimiter   *ipLimiter
	listLimiter   *ipLimiter
	authLimiter   *ipLimiter
}

func NewServer(cfg ServerConfig) *Server {
	if cfg.MaxSpectatorsPerRoom <= 0 {
		cfg.MaxSpectatorsPerRoom = defaultMaxSpectatorsPerRoom
	}
	if cfg.MaxTotalSpectators <= 0 {
		cfg.MaxTotalSpectators = defaultMaxTotalSpectators
	}
	if cfg.ListRateLimit <= 0 {
		cfg.ListRateLimit = 120
	}
	if cfg.ListRateWindow <= 0 {
		cfg.ListRateWindow = time.Minute
	}

	secretCopy := append([]byte(nil), cfg.SessionSecret...)
	s := &Server{
		cfg: cfg,
		httpClient: &http.Client{
			Timeout: 5 * time.Second,
		},
		rooms:          make(map[string]*SessionConfig, 64),
		signals:        make(map[string]*signalRoom, 64),
		usedNonces:     make(map[string]time.Time, 128),
		lastNonceSweep: time.Now(),
		createLimiter:  newIPLimiter(cfg.CreateRateLimit, cfg.CreateRateWindow),
		joinLimiter:    newIPLimiter(cfg.JoinRateLimit, cfg.JoinRateWindow),
		listLimiter:    newIPLimiter(cfg.ListRateLimit, cfg.ListRateWindow),
		authLimiter:    newIPLimiter(cfg.AuthRateLimit, cfg.AuthRateWindow),
	}
	s.hmacPool = sync.Pool{
		New: func() any {
			return hmac.New(sha256.New, secretCopy)
		},
	}
	s.initCORS()
	return s
}

// StartJanitor runs a lightweight periodic cleanup goroutine that evicts stale rooms,
// closes orphaned spectator sockets outside s.mu, and sweeps expired nonces & rate-limit shards.
func (s *Server) StartJanitor(ctx context.Context) {
	go func() {
		ticker := time.NewTicker(15 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ticker.C:
				now := time.Now()
				s.mu.Lock()
				orphans := s.evictStaleRoomsLocked(now)
				s.mu.Unlock()
				closeSpectatorsAsync(orphans, "Match expired")
				s.sweepExpiredNonces(now)
				s.createLimiter.SweepExpired()
				s.joinLimiter.SweepExpired()
				s.listLimiter.SweepExpired()
				s.authLimiter.SweepExpired()
			case <-ctx.Done():
				return
			}
		}
	}()
}

func (s *Server) bumpLobbyVersion() {
	s.lobbyVersion.Add(1)
}

func (s *Server) initCORS() {
	allowedRaw := strings.TrimSpace(s.cfg.CORSAllowedOrigins)
	if allowedRaw == "" || allowedRaw == "*" {
		s.corsWildcard = true
		return
	}
	s.corsExact = make(map[string]struct{})
	for _, candidate := range strings.Split(allowedRaw, ",") {
		trimmed := strings.TrimRight(strings.TrimSpace(candidate), "/")
		if trimmed == "" {
			continue
		}
		if trimmed == "*" {
			s.corsWildcard = true
			return
		}
		if scheme, domain, ok := strings.Cut(trimmed, "://*."); ok {
			if (scheme == "http" || scheme == "https") && domain != "" && !strings.HasPrefix(domain, ".") && !strings.ContainsAny(domain, "/*?#@ \t") {
				s.corsPatterns = append(s.corsPatterns, corsWildcardPattern{
					schemePrefix: scheme + "://",
					domainSuffix: "." + domain,
				})
			}
			continue
		}
		s.corsExact[trimmed] = struct{}{}
	}
}

func (s *Server) isOriginAllowed(origin string) bool {
	if s.corsWildcard {
		return true
	}
	if _, ok := s.corsExact[origin]; ok {
		return true
	}
	for _, p := range s.corsPatterns {
		if p.matches(origin) {
			return true
		}
	}
	return false
}

func (s *Server) isLiveKitConfigured() bool {
	return s.cfg.LiveKitURL != "" && s.cfg.LiveKitAPIKey != "" && s.cfg.LiveKitAPISecret != ""
}

func (s *Server) Router() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/health", s.handleHealth)
	mux.HandleFunc("/api/auth/challenge", s.handleAuthChallenge)
	mux.HandleFunc("/api/auth/verify", s.handleAuthVerify)
	mux.HandleFunc("/api/session/create", s.requireGuestAuth(s.handleCreateSession))
	mux.HandleFunc("/api/session/list", s.requireGuestAuth(s.handleListSessions))
	mux.HandleFunc("/api/session/find_random", s.requireGuestAuth(s.handleFindRandomSession))
	mux.HandleFunc("/api/session/join", s.requireGuestAuth(s.handleJoinSession))
	mux.HandleFunc("/api/session/leave", s.requireGuestAuth(s.handleLeaveSession))
	mux.HandleFunc("/api/session/reopen", s.requireGuestAuth(s.handleReopenSession))
	mux.HandleFunc("/api/session/fallback", s.requireGuestAuth(s.handleLiveKitFallback))
	mux.HandleFunc("/ws/signal", s.handleSignalWS)
	mux.HandleFunc("/ws/spectate", s.handleSpectateWS)
	return s.securityAndCORSMiddleware(mux)
}

func (s *Server) securityAndCORSMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("X-Frame-Options", "DENY")
		h.Set("Referrer-Policy", "no-referrer")
		if strings.HasPrefix(r.URL.Path, "/api/") {
			h.Set("Cache-Control", "no-store")
		}

		if s.corsWildcard {
			h.Set("Access-Control-Allow-Origin", "*")
		} else {
			h.Add("Vary", "Origin")
			if origin := strings.TrimRight(strings.TrimSpace(r.Header.Get("Origin")), "/"); origin != "" && s.isOriginAllowed(origin) {
				h.Set("Access-Control-Allow-Origin", origin)
			}
		}
		h.Set("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
		h.Set("Access-Control-Allow-Headers", "Content-Type, Authorization")
		h.Set("Access-Control-Max-Age", "86400")

		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}

		next.ServeHTTP(w, r)
	})
}

func (s *Server) clientIP(r *http.Request) string {
	if s.cfg.TrustProxyHeaders {
		if cfIP := strings.TrimSpace(r.Header.Get("CF-Connecting-IP")); cfIP != "" {
			return cfIP
		}
		if realIP := strings.TrimSpace(r.Header.Get("X-Real-IP")); realIP != "" {
			return realIP
		}
		if xff := strings.TrimSpace(r.Header.Get("X-Forwarded-For")); xff != "" {
			if first, _, ok := strings.Cut(xff, ","); ok {
				return strings.TrimSpace(first)
			}
			return xff
		}
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

func (s *Server) enforceRateLimit(w http.ResponseWriter, r *http.Request, lim *ipLimiter) bool {
	ip := s.clientIP(r)
	allowed, retryAfter := lim.Allow(ip)
	if !allowed {
		w.Header().Set("Retry-After", strconv.Itoa(int(retryAfter.Seconds())+1))
		writeError(w, http.StatusTooManyRequests, "Too many requests. Please wait a moment and try again.")
		return false
	}
	return true
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeError(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}
	// Trigger at most one room sweep every 5s so /health stays completely lock-free under 100k req/min.
	now := time.Now()
	last := s.lastEvictNano.Load()
	if now.UnixNano()-last >= int64(5*time.Second) && s.lastEvictNano.CompareAndSwap(last, now.UnixNano()) {
		s.mu.Lock()
		orphans := s.evictStaleRoomsLocked(now)
		s.mu.Unlock()
		closeSpectatorsAsync(orphans, "Match expired")
	}

	writeJSON(w, http.StatusOK, map[string]any{
		"status":                  "healthy",
		"active_rooms":            s.activeRooms.Load(),
		"max_active_rooms":        s.cfg.MaxActiveRooms,
		"total_spectators":        s.totalSpectators.Load(),
		"max_spectators_per_room": s.cfg.MaxSpectatorsPerRoom,
		"max_total_spectators":    s.cfg.MaxTotalSpectators,
		"turnstile_enabled":       s.cfg.TurnstileSecretKey != "",
		"livekit_fallback":        s.isLiveKitConfigured(),
		"p2p_primary":             true,
	})
}

// handleAuthChallenge issues a signed, single-use Proof-of-Work challenge (and signals whether Turnstile is active).
func (s *Server) handleAuthChallenge(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeError(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}
	if !s.enforceRateLimit(w, r, s.authLimiter) {
		return
	}

	nonce, err := randomHex(16)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "Failed to generate challenge")
		return
	}
	exp := time.Now().Add(challengeTTL).Unix()
	diff := s.cfg.PoWDifficulty
	sig := s.signChallenge(nonce, exp, diff)
	challengeID := fmt.Sprintf("%s.%d.%d.%s", nonce, exp, diff, sig)

	writeJSON(w, http.StatusOK, map[string]any{
		"turnstile_enabled": s.cfg.TurnstileSecretKey != "",
		"challenge_id":      challengeID,
		"nonce":             nonce,
		"difficulty":        diff,
		"expires_at":        exp,
	})
}

// handleAuthVerify verifies either a Cloudflare Turnstile token (Web) or a solved SHA-256 PoW challenge (Android/fallback)
// and issues a 24-hour signed guest session JWT.
func (s *Server) handleAuthVerify(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}
	if !s.enforceRateLimit(w, r, s.authLimiter) {
		return
	}

	var req struct {
		TurnstileToken string `json:"turnstile_token"`
		ChallengeID    string `json:"challenge_id"`
		Solution       string `json:"solution"`
	}
	if err := decodeLimitedJSON(w, r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "Invalid request payload")
		return
	}

	method := ""
	if strings.TrimSpace(req.TurnstileToken) != "" {
		if s.cfg.TurnstileSecretKey == "" {
			writeError(w, http.StatusBadRequest, "Turnstile verification is not configured on this server")
			return
		}
		if err := s.verifyTurnstileToken(r.Context(), strings.TrimSpace(req.TurnstileToken), s.clientIP(r)); err != nil {
			log.Printf("Turnstile verification failed from %s: %v", s.clientIP(r), err)
			writeError(w, http.StatusForbidden, "Human verification failed. Please retry.")
			return
		}
		method = "turnstile"
	} else if strings.TrimSpace(req.ChallengeID) != "" && strings.TrimSpace(req.Solution) != "" {
		if err := s.verifyAndConsumePoW(strings.TrimSpace(req.ChallengeID), strings.TrimSpace(req.Solution)); err != nil {
			writeError(w, http.StatusForbidden, err.Error())
			return
		}
		method = "pow"
	} else {
		writeError(w, http.StatusBadRequest, "Provide turnstile_token or challenge_id + solution")
		return
	}

	guestID, err := randomHex(6)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "Failed to issue session")
		return
	}
	now := time.Now()
	claims := GuestClaims{
		Sub:    "g_" + guestID,
		Method: method,
		Iat:    now.Unix(),
		Exp:    now.Add(sessionTokenTTL).Unix(),
	}
	tok, err := s.signGuestToken(claims)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "Failed to sign session token")
		return
	}

	writeJSON(w, http.StatusOK, map[string]any{
		"session_token": tok,
		"expires_at":    claims.Exp,
		"method":        method,
	})
}

func (s *Server) verifyTurnstileToken(ctx context.Context, token, remoteIP string) error {
	form := url.Values{}
	form.Set("secret", s.cfg.TurnstileSecretKey)
	form.Set("response", token)
	if remoteIP != "" {
		form.Set("remoteip", remoteIP)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, s.cfg.TurnstileVerifyURL, strings.NewReader(form.Encode()))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")

	resp, err := s.httpClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()

	var body struct {
		Success    bool     `json:"success"`
		Hostname   string   `json:"hostname"`
		Action     string   `json:"action"`
		ErrorCodes []string `json:"error-codes"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 8192)).Decode(&body); err != nil {
		return err
	}
	if !body.Success {
		return fmt.Errorf("turnstile rejected: %v", body.ErrorCodes)
	}
	if body.Action != "guest_session" {
		return fmt.Errorf("turnstile unexpected action: %q", body.Action)
	}
	if !s.corsWildcard {
		host := strings.ToLower(strings.TrimSpace(body.Hostname))
		if host == "" || (!s.isOriginAllowed("https://"+host) && !s.isOriginAllowed("http://"+host)) {
			return fmt.Errorf("turnstile unexpected hostname: %q", body.Hostname)
		}
	}
	return nil
}

func (s *Server) signChallenge(nonce string, exp int64, diff int) string {
	mac := s.hmacPool.Get().(hash.Hash)
	mac.Reset()
	fmt.Fprintf(mac, "pow|%s|%d|%d", nonce, exp, diff)
	var sum [sha256.Size]byte
	out := hex.EncodeToString(mac.Sum(sum[:0]))
	s.hmacPool.Put(mac)
	return out
}

func (s *Server) sweepExpiredNonces(now time.Time) {
	s.noncesMu.Lock()
	for k, expiry := range s.usedNonces {
		if now.After(expiry) {
			delete(s.usedNonces, k)
		}
	}
	s.lastNonceSweep = now
	s.noncesMu.Unlock()
}

func (s *Server) verifyAndConsumePoW(challengeID, solution string) error {
	parts := strings.Split(challengeID, ".")
	if len(parts) != 4 {
		return errors.New("invalid challenge format")
	}
	nonce, expStr, diffStr, providedSig := parts[0], parts[1], parts[2], parts[3]
	exp, err := strconv.ParseInt(expStr, 10, 64)
	if err != nil {
		return errors.New("invalid challenge expiry")
	}
	diff, err := strconv.Atoi(diffStr)
	if err != nil || diff < s.cfg.PoWDifficulty {
		return errors.New("invalid challenge difficulty")
	}
	if time.Now().Unix() > exp {
		return errors.New("challenge expired; please retry")
	}
	expectedSig := s.signChallenge(nonce, exp, diff)
	if !hmac.Equal([]byte(providedSig), []byte(expectedSig)) {
		return errors.New("invalid challenge signature")
	}
	if len(solution) > 64 {
		return errors.New("solution too long")
	}

	hashSum := sha256.Sum256([]byte(nonce + ":" + solution))
	if !hasLeadingZeroBits(hashSum[:], diff) {
		return errors.New("invalid proof-of-work solution")
	}

	// Mark nonce as consumed to prevent replay attacks; sweep periodically (never O(N) per request).
	now := time.Now()
	s.noncesMu.Lock()
	defer s.noncesMu.Unlock()
	if now.Sub(s.lastNonceSweep) >= 30*time.Second || len(s.usedNonces) >= maxTrackedNonces {
		for k, expiry := range s.usedNonces {
			if now.After(expiry) {
				delete(s.usedNonces, k)
			}
		}
		s.lastNonceSweep = now
		if len(s.usedNonces) >= maxTrackedNonces {
			for k := range s.usedNonces {
				delete(s.usedNonces, k)
				break
			}
		}
	}
	if _, alreadyUsed := s.usedNonces[nonce]; alreadyUsed {
		return errors.New("challenge already used")
	}
	s.usedNonces[nonce] = time.Unix(exp, 0).Add(time.Minute)
	return nil
}

func hasLeadingZeroBits(hash []byte, bits int) bool {
	fullBytes := bits / 8
	remBits := bits % 8
	for i := 0; i < fullBytes; i++ {
		if hash[i] != 0 {
			return false
		}
	}
	if remBits > 0 {
		mask := byte(0xFF) << (8 - remBits)
		if hash[fullBytes]&mask != 0 {
			return false
		}
	}
	return true
}

func (s *Server) signGuestToken(claims GuestClaims) (string, error) {
	payloadBytes, err := json.Marshal(claims)
	if err != nil {
		return "", err
	}
	payloadB64 := base64.RawURLEncoding.EncodeToString(payloadBytes)
	mac := s.hmacPool.Get().(hash.Hash)
	mac.Reset()
	mac.Write([]byte("v1."))
	mac.Write([]byte(payloadB64))
	var sum [sha256.Size]byte
	sigB64 := base64.RawURLEncoding.EncodeToString(mac.Sum(sum[:0]))
	s.hmacPool.Put(mac)
	return "v1." + payloadB64 + "." + sigB64, nil
}

func (s *Server) verifyGuestToken(tokenStr string) (*GuestClaims, error) {
	ver, rest, ok := strings.Cut(tokenStr, ".")
	if !ok || ver != "v1" {
		return nil, errors.New("malformed token")
	}
	payloadB64, sigB64, ok := strings.Cut(rest, ".")
	if !ok || payloadB64 == "" || sigB64 == "" || strings.IndexByte(sigB64, '.') != -1 {
		return nil, errors.New("malformed token")
	}

	var providedSig [sha256.Size]byte
	if base64.RawURLEncoding.DecodedLen(len(sigB64)) != sha256.Size {
		return nil, errors.New("invalid token signature")
	}
	n, err := base64.RawURLEncoding.Decode(providedSig[:], []byte(sigB64))
	if err != nil || n != sha256.Size {
		return nil, errors.New("invalid token signature")
	}

	mac := s.hmacPool.Get().(hash.Hash)
	mac.Reset()
	mac.Write([]byte("v1."))
	mac.Write([]byte(payloadB64))
	var expectedSig [sha256.Size]byte
	mac.Sum(expectedSig[:0])
	s.hmacPool.Put(mac)

	if !hmac.Equal(providedSig[:], expectedSig[:]) {
		return nil, errors.New("invalid token signature")
	}

	payloadBytes, err := base64.RawURLEncoding.DecodeString(payloadB64)
	if err != nil {
		return nil, errors.New("invalid token encoding")
	}
	var claims GuestClaims
	if err := json.Unmarshal(payloadBytes, &claims); err != nil {
		return nil, errors.New("invalid token payload")
	}
	if claims.Sub == "" || time.Now().Unix() > claims.Exp {
		return nil, errors.New("session expired")
	}
	return &claims, nil
}

type guestContextKey struct{}

func (s *Server) requireGuestAuth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		authHeader := strings.TrimSpace(r.Header.Get("Authorization"))
		if !strings.HasPrefix(strings.ToLower(authHeader), "bearer ") {
			writeError(w, http.StatusUnauthorized, "Verification required. Please complete human check.")
			return
		}
		rawTok := strings.TrimSpace(authHeader[7:])
		claims, err := s.verifyGuestToken(rawTok)
		if err != nil {
			writeError(w, http.StatusUnauthorized, "Session expired or invalid. Please re-verify.")
			return
		}
		ctx := context.WithValue(r.Context(), guestContextKey{}, claims)
		next(w, r.WithContext(ctx))
	}
}

func guestClaimsFromContext(r *http.Request) *GuestClaims {
	claims, _ := r.Context().Value(guestContextKey{}).(*GuestClaims)
	return claims
}

// evictStaleRoomsLocked removes expired/abandoned rooms and returns any lingering
// spectator sockets that MUST be closed by the caller AFTER releasing s.mu.
func (s *Server) evictStaleRoomsLocked(now time.Time) []*signalPeer {
	emptyGrace := defaultEmptyRoomGraceSec * time.Second
	var orphanedSpecs []*signalPeer
	evicted := false
	for id, cfg := range s.rooms {
		stale := (!cfg.IsOccupied && now.Sub(cfg.CreatedAt) > s.cfg.WaitingRoomTTL) ||
			(cfg.IsOccupied && !cfg.LastEmptyAt.IsZero() && now.Sub(cfg.LastEmptyAt) > emptyGrace) ||
			(cfg.IsOccupied && now.Sub(cfg.OccupiedAt) > s.cfg.ActiveRoomTTL)
		if !stale {
			continue
		}
		if sr := s.signals[id]; sr != nil && len(sr.spectators) > 0 {
			for sp := range sr.spectators {
				orphanedSpecs = append(orphanedSpecs, sp)
			}
			s.totalSpectators.Add(-int64(len(sr.spectators)))
			sr.spectators = nil
		}
		delete(s.rooms, id)
		delete(s.signals, id)
		evicted = true
	}
	if evicted {
		s.activeRooms.Store(int64(len(s.rooms)))
		s.bumpLobbyVersion()
	}
	return orphanedSpecs
}

func (s *Server) liveKitMaxSession() time.Duration {
	if s.cfg.LiveKitMaxSession > 0 {
		return s.cfg.LiveKitMaxSession
	}
	return defaultLiveKitMaxMin * time.Minute
}

func (s *Server) generateUniqueSessionNameLocked() string {
	used := make(map[string]bool, len(s.rooms))
	for _, r := range s.rooms {
		used[strings.ToLower(r.SessionName)] = true
	}
	adjLen := len(sessionAdjectives)
	nounLen := len(sessionNouns)
	var rnd [72]byte
	_, _ = rand.Read(rnd[:])
	for attempt := 0; attempt < 24; attempt++ {
		ai := int(rnd[attempt*3]) % adjLen
		ni := int(rnd[attempt*3+1]) % nounLen
		num := int(rnd[attempt*3+2]) % 90
		candidate := fmt.Sprintf("%s %s #%02d", sessionAdjectives[ai], sessionNouns[ni], num+10)
		if !used[strings.ToLower(candidate)] {
			return candidate
		}
	}
	suffix, _ := randomHex(2)
	return "Arena Match #" + strings.ToUpper(suffix)
}

func (s *Server) handleCreateSession(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}
	if !s.enforceRateLimit(w, r, s.createLimiter) {
		return
	}

	var req struct {
		GameMinutes      int  `json:"game_minutes"`
		IncrementSeconds int  `json:"increment_seconds"`
		StartMuted       bool `json:"start_muted"`
		StartCameraOff   bool `json:"start_camera_off"`
		StartChatOff     bool `json:"start_chat_off"`
		IsPrivate        bool `json:"is_private"`
		ForceP2P         bool `json:"force_p2p"`
	}
	if err := decodeLimitedJSON(w, r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "Invalid request payload")
		return
	}
	if req.GameMinutes < 0 || req.GameMinutes > 60 || req.IncrementSeconds < 0 || req.IncrementSeconds > 60 {
		writeError(w, http.StatusBadRequest, "Invalid match timing parameters")
		return
	}
	if req.GameMinutes == 0 && req.IncrementSeconds < 2 {
		req.IncrementSeconds = 2
	}

	roomID, err := randomRoomID()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "Failed to generate room ID")
		return
	}

	hostColor, joinerColor := "white", "black"
	if coinFlip() {
		hostColor, joinerColor = "black", "white"
	}

	claims := guestClaimsFromContext(r)
	now := time.Now()

	s.mu.Lock()
	orphans := s.evictStaleRoomsLocked(now)
	if len(s.rooms) >= s.cfg.MaxActiveRooms {
		s.mu.Unlock()
		closeSpectatorsAsync(orphans, "Match expired")
		writeError(w, http.StatusServiceUnavailable, "Arena is currently at capacity. Please try again in a minute.")
		return
	}
	// Always auto-generate a curated, safe, unique table name server-side (never accept custom host strings).
	sessionName := s.generateUniqueSessionNameLocked()
	cfg := &SessionConfig{
		RoomID:           roomID,
		SessionName:      sessionName,
		HostGuestID:      claims.Sub,
		GameMinutes:      req.GameMinutes,
		IncrementSeconds: req.IncrementSeconds,
		StartMuted:       req.StartMuted,
		StartCameraOff:   req.StartCameraOff,
		StartChatOff:     req.StartChatOff,
		IsPrivate:        req.IsPrivate,
		ForceP2P:         req.ForceP2P,
		HostColor:        hostColor,
		JoinerColor:      joinerColor,
		IsOccupied:       false,
		CreatedAt:        now,
	}
	s.rooms[roomID] = cfg
	s.activeRooms.Store(int64(len(s.rooms)))
	s.bumpLobbyVersion()
	s.mu.Unlock()
	closeSpectatorsAsync(orphans, "Match expired")

	livekitAvail := s.isLiveKitConfigured() && !cfg.ForceP2P
	writeJSON(w, http.StatusOK, map[string]any{
		"room_id":             roomID,
		"session_name":        cfg.SessionName,
		"role":                "host",
		"signal_path":         "/ws/signal",
		"livekit_available":   livekitAvail,
		"force_p2p":           cfg.ForceP2P,
		"is_private":          cfg.IsPrivate,
		"livekit_max_seconds": int(s.liveKitMaxSession().Seconds()),
		"color":               hostColor,
		"game_minutes":        cfg.GameMinutes,
		"increment_seconds":   cfg.IncrementSeconds,
	})
}

// handleListSessions returns open (public, waiting) hosted sessions, ongoing public
// live matches, and exact real-time connected player counts. Uses a lock-free atomic
// pre-marshaled JSON cache so 100k+ req/min traffic serves with zero lock contention.
func (s *Server) handleListSessions(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeError(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}
	if !s.enforceRateLimit(w, r, s.listLimiter) {
		return
	}

	now := time.Now()
	// Run stale-room eviction at most once every 2 seconds so reads never stampede write locks.
	lastEvict := s.lastEvictNano.Load()
	if now.UnixNano()-lastEvict >= int64(2*time.Second) && s.lastEvictNano.CompareAndSwap(lastEvict, now.UnixNano()) {
		s.mu.Lock()
		orphans := s.evictStaleRoomsLocked(now)
		s.mu.Unlock()
		closeSpectatorsAsync(orphans, "Match expired")
	}

	curVer := s.lobbyVersion.Load()
	if snap := s.lobbyCache.Load(); snap != nil && snap.version == curVer && now.Sub(snap.builtAt) < time.Second {
		writeRawJSON(w, http.StatusOK, snap.body)
		return
	}

	s.lobbyRebuildMu.Lock()
	curVer = s.lobbyVersion.Load()
	if snap := s.lobbyCache.Load(); snap != nil && snap.version == curVer && now.Sub(snap.builtAt) < time.Second {
		s.lobbyRebuildMu.Unlock()
		writeRawJSON(w, http.StatusOK, snap.body)
		return
	}
	body := s.buildLobbySnapshotBytes(now)
	s.lobbyCache.Store(&cachedLobbySnapshot{
		version: curVer,
		builtAt: now,
		body:    body,
	})
	s.lobbyRebuildMu.Unlock()

	writeRawJSON(w, http.StatusOK, body)
}

func (s *Server) buildLobbySnapshotBytes(now time.Time) []byte {
	type publicSession struct {
		RoomID           string    `json:"room_id"`
		SessionName      string    `json:"session_name"`
		GameMinutes      int       `json:"game_minutes"`
		IncrementSeconds int       `json:"increment_seconds"`
		ForceP2P         bool      `json:"force_p2p"`
		HostColor        string    `json:"host_color"`
		StartMuted       bool      `json:"start_muted"`
		StartCameraOff   bool      `json:"start_camera_off"`
		StartChatOff     bool      `json:"start_chat_off"`
		CreatedAt        time.Time `json:"created_at"`
		WaitingSeconds   int       `json:"waiting_seconds"`
	}
	type liveMatch struct {
		RoomID           string    `json:"room_id"`
		SessionName      string    `json:"session_name"`
		GameMinutes      int       `json:"game_minutes"`
		IncrementSeconds int       `json:"increment_seconds"`
		ForceP2P         bool      `json:"force_p2p"`
		PlayersConnected int       `json:"players_connected"`
		Spectators       int       `json:"spectators"`
		MaxSpectators    int       `json:"max_spectators"`
		StartedAt        time.Time `json:"started_at"`
		ElapsedSeconds   int       `json:"elapsed_seconds"`
	}

	sessions := make([]publicSession, 0, 16)
	liveMatches := make([]liveMatch, 0, 16)
	waitingCount := 0
	activeCount := 0
	playersOnline := 0
	maxSpecs := s.cfg.MaxSpectatorsPerRoom

	s.mu.RLock()
	for id, cfg := range s.rooms {
		sr := s.signals[id]
		connPeers := 0
		if sr != nil {
			if sr.host != nil {
				connPeers++
			}
			if sr.joiner != nil {
				connPeers++
			}
		}

		if cfg.IsOccupied {
			if connPeers == 0 && (now.Sub(cfg.OccupiedAt) > 12*time.Second || !cfg.LastEmptyAt.IsZero()) {
				continue
			}
			effectivePlayers := connPeers
			if effectivePlayers == 0 {
				effectivePlayers = 1
			}
			specCount := 0
			if sr != nil {
				specCount = len(sr.spectators)
			}
			activeCount++
			playersOnline += effectivePlayers + specCount
			if !cfg.IsPrivate {
				elapsed := int(now.Sub(cfg.OccupiedAt).Seconds())
				if elapsed < 0 {
					elapsed = 0
				}
				liveMatches = append(liveMatches, liveMatch{
					RoomID:           cfg.RoomID,
					SessionName:      cfg.SessionName,
					GameMinutes:      cfg.GameMinutes,
					IncrementSeconds: cfg.IncrementSeconds,
					ForceP2P:         cfg.ForceP2P,
					PlayersConnected: effectivePlayers,
					Spectators:       specCount,
					MaxSpectators:    maxSpecs,
					StartedAt:        cfg.OccupiedAt,
					ElapsedSeconds:   elapsed,
				})
			}
			continue
		}

		if connPeers == 0 && now.Sub(cfg.CreatedAt) > 12*time.Second {
			continue
		}
		waitingCount++
		if connPeers > 0 {
			playersOnline += connPeers
		} else {
			playersOnline++
		}
		if cfg.IsPrivate {
			continue
		}
		waitSec := int(now.Sub(cfg.CreatedAt).Seconds())
		if waitSec < 0 {
			waitSec = 0
		}
		sessions = append(sessions, publicSession{
			RoomID:           cfg.RoomID,
			SessionName:      cfg.SessionName,
			GameMinutes:      cfg.GameMinutes,
			IncrementSeconds: cfg.IncrementSeconds,
			ForceP2P:         cfg.ForceP2P,
			HostColor:        cfg.HostColor,
			StartMuted:       cfg.StartMuted,
			StartCameraOff:   cfg.StartCameraOff,
			StartChatOff:     cfg.StartChatOff,
			CreatedAt:        cfg.CreatedAt,
			WaitingSeconds:   waitSec,
		})
	}
	s.mu.RUnlock()

	sort.Slice(sessions, func(i, j int) bool {
		return sessions[i].CreatedAt.After(sessions[j].CreatedAt)
	})
	sort.Slice(liveMatches, func(i, j int) bool {
		return liveMatches[i].StartedAt.After(liveMatches[j].StartedAt)
	})

	body, _ := json.Marshal(map[string]any{
		"sessions":     sessions,
		"live_matches": liveMatches,
		"stats": map[string]any{
			"waiting_rooms":  waitingCount,
			"active_matches": activeCount,
			"players_online": playersOnline,
		},
	})
	return body
}

func (s *Server) handleFindRandomSession(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost && r.Method != http.MethodGet {
		writeError(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}
	if !s.enforceRateLimit(w, r, s.joinLimiter) {
		return
	}

	now := time.Now()
	var matched SessionConfig
	found := false

	s.mu.Lock()
	orphans := s.evictStaleRoomsLocked(now)
	var oldest *SessionConfig
	for _, cfg := range s.rooms {
		if !cfg.IsOccupied && !cfg.IsPrivate {
			if oldest == nil || cfg.CreatedAt.Before(oldest.CreatedAt) {
				oldest = cfg
			}
		}
	}
	claims := guestClaimsFromContext(r)
	if oldest != nil {
		oldest.IsOccupied = true
		oldest.JoinerGuestID = claims.Sub
		oldest.OccupiedAt = now
		matched = *oldest
		found = true
		s.bumpLobbyVersion()
	}
	s.mu.Unlock()
	closeSpectatorsAsync(orphans, "Match expired")

	if !found {
		writeJSON(w, http.StatusOK, map[string]any{
			"found": false,
			"msg":   "No waiting sessions found",
		})
		return
	}

	livekitAvail := s.isLiveKitConfigured() && !matched.ForceP2P
	writeJSON(w, http.StatusOK, map[string]any{
		"found":               true,
		"room_id":             matched.RoomID,
		"session_name":        matched.SessionName,
		"role":                "joiner",
		"signal_path":         "/ws/signal",
		"livekit_available":   livekitAvail,
		"force_p2p":           matched.ForceP2P,
		"livekit_max_seconds": int(s.liveKitMaxSession().Seconds()),
		"color":               matched.JoinerColor,
		"game_minutes":        matched.GameMinutes,
		"increment_seconds":   matched.IncrementSeconds,
	})
}

func (s *Server) handleJoinSession(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}
	if !s.enforceRateLimit(w, r, s.joinLimiter) {
		return
	}

	var req struct {
		RoomID string `json:"room_id"`
	}
	if err := decodeLimitedJSON(w, r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "Invalid request payload")
		return
	}
	roomID := strings.TrimSpace(req.RoomID)
	if roomID == "" {
		s.handleFindRandomSession(w, r)
		return
	}
	if !validRoomIDRegex.MatchString(roomID) {
		writeError(w, http.StatusBadRequest, "Invalid room code format")
		return
	}

	now := time.Now()
	var matched SessionConfig

	s.mu.Lock()
	orphans := s.evictStaleRoomsLocked(now)
	cfg, ok := s.rooms[roomID]
	if !ok {
		s.mu.Unlock()
		closeSpectatorsAsync(orphans, "Match expired")
		writeError(w, http.StatusNotFound, "Session not found or expired")
		return
	}
	if cfg.IsOccupied {
		s.mu.Unlock()
		closeSpectatorsAsync(orphans, "Match expired")
		writeError(w, http.StatusConflict, "This match room is already full")
		return
	}
	claims := guestClaimsFromContext(r)
	cfg.IsOccupied = true
	cfg.JoinerGuestID = claims.Sub
	cfg.OccupiedAt = now
	matched = *cfg
	s.bumpLobbyVersion()
	s.mu.Unlock()
	closeSpectatorsAsync(orphans, "Match expired")

	livekitAvail := s.isLiveKitConfigured() && !matched.ForceP2P
	writeJSON(w, http.StatusOK, map[string]any{
		"found":               true,
		"room_id":             matched.RoomID,
		"session_name":        matched.SessionName,
		"role":                "joiner",
		"signal_path":         "/ws/signal",
		"livekit_available":   livekitAvail,
		"force_p2p":           matched.ForceP2P,
		"livekit_max_seconds": int(s.liveKitMaxSession().Seconds()),
		"color":               matched.JoinerColor,
		"game_minutes":        matched.GameMinutes,
		"increment_seconds":   matched.IncrementSeconds,
	})
}

// handleLiveKitFallback mints a least-privilege LiveKit Cloud token on demand ONLY when
// direct P2P WebRTC fails due to strict NAT/firewall traversal.
func (s *Server) handleLiveKitFallback(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}
	if !s.enforceRateLimit(w, r, s.joinLimiter) {
		return
	}
	if !s.isLiveKitConfigured() {
		writeError(w, http.StatusServiceUnavailable, "LiveKit Cloud fallback is not configured on this server")
		return
	}

	var req struct {
		RoomID string `json:"room_id"`
		Role   string `json:"role"`
	}
	if err := decodeLimitedJSON(w, r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "Invalid request payload")
		return
	}
	roomID := strings.TrimSpace(req.RoomID)
	reqRole := strings.TrimSpace(strings.ToLower(req.Role))
	if !validRoomIDRegex.MatchString(roomID) {
		writeError(w, http.StatusBadRequest, "Invalid room code")
		return
	}

	claims := guestClaimsFromContext(r)
	now := time.Now()
	maxRelay := s.liveKitMaxSession()

	s.mu.Lock()
	orphans := s.evictStaleRoomsLocked(now)
	cfg, ok := s.rooms[roomID]
	if !ok {
		s.mu.Unlock()
		closeSpectatorsAsync(orphans, "Match expired")
		writeError(w, http.StatusNotFound, "Session not found or expired")
		return
	}
	if cfg.ForceP2P {
		s.mu.Unlock()
		closeSpectatorsAsync(orphans, "Match expired")
		writeError(w, http.StatusForbidden, "This session is locked to Direct P2P only.")
		return
	}
	isHost := false
	if reqRole == "host" && cfg.HostGuestID == claims.Sub {
		isHost = true
	} else if reqRole == "joiner" && cfg.JoinerGuestID == claims.Sub {
		isHost = false
	} else if cfg.HostGuestID == claims.Sub {
		isHost = true
	} else if cfg.JoinerGuestID == claims.Sub {
		isHost = false
	} else {
		s.mu.Unlock()
		closeSpectatorsAsync(orphans, "Match expired")
		writeError(w, http.StatusForbidden, "Not a participant of this match room")
		return
	}
	if cfg.LiveKitFallbackAt.IsZero() {
		cfg.LiveKitFallbackAt = now
	}
	deadline := cfg.LiveKitFallbackAt.Add(maxRelay)
	remaining := deadline.Sub(now)
	s.mu.Unlock()
	closeSpectatorsAsync(orphans, "Match expired")

	if remaining <= 5*time.Second {
		writeError(w, http.StatusGone, "LiveKit 10-minute relay limit reached. Switch to Direct P2P for free 24-hour sessions.")
		return
	}

	identSuffix, _ := randomHex(3)
	prefix := "joiner_"
	if isHost {
		prefix = "host_"
	}
	token, err := s.generateLiveKitToken(roomID, prefix+identSuffix, isHost, remaining)
	if err != nil {
		log.Printf("Error generating fallback LiveKit token: %v", err)
		writeError(w, http.StatusInternalServerError, "Failed to generate LiveKit fallback token")
		return
	}

	writeJSON(w, http.StatusOK, map[string]any{
		"room_id":              roomID,
		"livekit_url":          s.cfg.LiveKitURL,
		"token":                token,
		"expires_at_ms":        deadline.UnixMilli(),
		"max_duration_seconds": int(maxRelay.Seconds()),
		"remaining_seconds":    int(remaining.Seconds()),
	})
}

func (s *Server) handleLeaveSession(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}
	if !s.enforceRateLimit(w, r, s.joinLimiter) {
		return
	}

	var req struct {
		RoomID string `json:"room_id"`
	}
	if err := decodeLimitedJSON(w, r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "Invalid request payload")
		return
	}
	roomID := strings.TrimSpace(req.RoomID)
	if !validRoomIDRegex.MatchString(roomID) {
		writeError(w, http.StatusBadRequest, "Invalid room code")
		return
	}

	claims := guestClaimsFromContext(r)
	removed := false
	var lingeringSpecs []*signalPeer
	s.mu.Lock()
	if cfg, ok := s.rooms[roomID]; ok {
		if cfg.HostGuestID == claims.Sub && !cfg.IsOccupied {
			if sr := s.signals[roomID]; sr != nil && len(sr.spectators) > 0 {
				lingeringSpecs = sr.takeSpectatorsLocked(s)
			}
			delete(s.rooms, roomID)
			delete(s.signals, roomID)
			removed = true
		} else if cfg.HostGuestID == claims.Sub || cfg.JoinerGuestID == claims.Sub {
			sr := s.signals[roomID]
			if sr == nil || (sr.host == nil && sr.joiner == nil) {
				if sr != nil && len(sr.spectators) > 0 {
					lingeringSpecs = sr.takeSpectatorsLocked(s)
				}
				delete(s.rooms, roomID)
				delete(s.signals, roomID)
				removed = true
			}
		}
	}
	if removed {
		s.activeRooms.Store(int64(len(s.rooms)))
		s.bumpLobbyVersion()
	}
	s.mu.Unlock()
	closeSpectatorsAsync(lingeringSpecs, "Match ended")

	writeJSON(w, http.StatusOK, map[string]any{"removed": removed})
}

// handleReopenSession lets a remaining player whose opponent timed out / abandoned
// become the room's Host immediately so the next player on Find Session / Dashboard can join them.
func (s *Server) handleReopenSession(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}
	if !s.enforceRateLimit(w, r, s.joinLimiter) {
		return
	}

	var req struct {
		RoomID string `json:"room_id"`
	}
	if err := decodeLimitedJSON(w, r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "Invalid request payload")
		return
	}
	roomID := strings.TrimSpace(req.RoomID)
	if !validRoomIDRegex.MatchString(roomID) {
		writeError(w, http.StatusBadRequest, "Invalid room code")
		return
	}

	claims := guestClaimsFromContext(r)
	now := time.Now()
	var roomName, hostColor string

	var toClosePeers []*signalPeer
	var lingeringSpecs []*signalPeer

	s.mu.Lock()
	orphans := s.evictStaleRoomsLocked(now)
	cfg, ok := s.rooms[roomID]
	if !ok {
		s.mu.Unlock()
		closeSpectatorsAsync(orphans, "Match expired")
		writeError(w, http.StatusNotFound, "Session not found or expired")
		return
	}
	if cfg.HostGuestID != claims.Sub && cfg.JoinerGuestID != claims.Sub {
		s.mu.Unlock()
		closeSpectatorsAsync(orphans, "Match expired")
		writeError(w, http.StatusForbidden, "Not a participant of this match room")
		return
	}

	// Promote caller to Host and re-open room for a new challenger
	cfg.HostGuestID = claims.Sub
	cfg.JoinerGuestID = ""
	cfg.IsOccupied = false
	cfg.CreatedAt = now
	cfg.OccupiedAt = time.Time{}
	cfg.LiveKitFallbackAt = time.Time{}
	cfg.LastEmptyAt = time.Time{}
	roomName = cfg.SessionName
	hostColor = cfg.HostColor

	if sr := s.signals[roomID]; sr != nil {
		var survivor *signalPeer
		if sr.host != nil && sr.host.guestID == claims.Sub {
			survivor = sr.host
		} else if sr.joiner != nil && sr.joiner.guestID == claims.Sub {
			survivor = sr.joiner
		}
		if sr.host != nil && sr.host != survivor {
			toClosePeers = append(toClosePeers, sr.host)
		}
		if sr.joiner != nil && sr.joiner != survivor {
			toClosePeers = append(toClosePeers, sr.joiner)
		}
		if len(sr.spectators) > 0 {
			lingeringSpecs = sr.takeSpectatorsLocked(s)
		}
		if survivor != nil {
			survivor.role = "host"
			sr.host = survivor
		} else {
			sr.host = nil
		}
		sr.joiner = nil
		sr.everPaired = false
		sr.lastStateRaw = nil
	}
	s.bumpLobbyVersion()
	s.mu.Unlock()

	for _, p := range toClosePeers {
		_ = p.conn.Close()
	}
	closeSpectatorsAsync(orphans, "Match expired")
	closeSpectatorsAsync(lingeringSpecs, "Match ended")

	writeJSON(w, http.StatusOK, map[string]any{
		"reopened":     true,
		"room_id":      roomID,
		"session_name": roomName,
		"role":         "host",
		"color":        hostColor,
	})
}

func (s *Server) generateLiveKitToken(roomName, identity string, isHost bool, ttl time.Duration) (string, error) {
	at := auth.NewAccessToken(s.cfg.LiveKitAPIKey, s.cfg.LiveKitAPISecret)
	canPublish := true
	canSubscribe := true
	canPublishData := true

	grant := &auth.VideoGrant{
		RoomJoin:       true,
		RoomCreate:     isHost,
		Room:           roomName,
		CanPublish:     &canPublish,
		CanSubscribe:   &canSubscribe,
		CanPublishData: &canPublishData,
	}

	at.AddGrant(grant)
	at.SetIdentity(identity)
	at.SetValidFor(ttl)
	return at.ToJWT()
}

func randomHex(numBytes int) (string, error) {
	b := make([]byte, numBytes)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}

func randomRoomID() (string, error) {
	var raw [10]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return "", err
	}
	var out [13]byte
	out[0], out[1], out[2] = 'c', 's', '-'
	for i := 0; i < 10; i++ {
		out[3+i] = roomIDAlphabet[int(raw[i])%len(roomIDAlphabet)]
	}
	return string(out[:]), nil
}

func coinFlip() bool {
	var b [1]byte
	if _, err := rand.Read(b[:]); err != nil {
		return false
	}
	return (b[0] & 1) == 1
}

func decodeLimitedJSON(w http.ResponseWriter, r *http.Request, dst any) error {
	r.Body = http.MaxBytesReader(w, r.Body, maxJSONBodyBytes)
	dec := json.NewDecoder(r.Body)
	if err := dec.Decode(dst); err != nil {
		return err
	}
	return nil
}

func writeRawJSON(w http.ResponseWriter, status int, body []byte) {
	h := w.Header()
	h.Set("Content-Type", "application/json")
	h.Set("Content-Length", strconv.Itoa(len(body)))
	w.WriteHeader(status)
	_, _ = w.Write(body)
}

func writeJSON(w http.ResponseWriter, status int, payload any) {
	body, err := json.Marshal(payload)
	if err != nil {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusInternalServerError)
		_, _ = w.Write([]byte(`{"error":"internal error"}`))
		return
	}
	writeRawJSON(w, status, body)
}

func writeError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]string{"error": msg})
}

func main() {
	cfg := loadConfigFromEnv()
	srv := NewServer(cfg)

	janitorCtx, stopJanitor := context.WithCancel(context.Background())
	defer stopJanitor()
	srv.StartJanitor(janitorCtx)

	addr := net.JoinHostPort(cfg.Domain, cfg.Port)
	httpSrv := &http.Server{
		Addr:              addr,
		Handler:           srv.Router(),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      10 * time.Second,
		IdleTimeout:       60 * time.Second,
		MaxHeaderBytes:    16 << 10,
	}

	stopCh := make(chan os.Signal, 1)
	signal.Notify(stopCh, os.Interrupt, syscall.SIGTERM)
	go func() {
		<-stopCh
		log.Println("Shutting down Chess Stream backend gracefully...")
		stopJanitor()
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = httpSrv.Shutdown(ctx)
	}()

	log.Printf("Chess Stream backend listening on %s (p2p=primary, livekit_fallback=%v, turnstile=%v, pow_bits=%d, max_rooms=%d, max_specs_room=%d, max_specs_total=%d)",
		addr, srv.isLiveKitConfigured(), cfg.TurnstileSecretKey != "", cfg.PoWDifficulty, cfg.MaxActiveRooms, cfg.MaxSpectatorsPerRoom, cfg.MaxTotalSpectators)
	if err := httpSrv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Fatalf("Server failed: %v", err)
	}
}
