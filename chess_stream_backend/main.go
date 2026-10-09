package main

import (
	"encoding/json"
	"fmt"
	"log"
	"math/rand"
	"net/http"
	"os"
	"sync"
	"time"

	"github.com/livekit/protocol/auth"
)

// SessionConfig stores configuration for a chess stream session.
type SessionConfig struct {
	RoomID           string    `json:"room_id"`
	GameMinutes      int       `json:"game_minutes"`
	IncrementSeconds int       `json:"increment_seconds"`
	StartMuted       bool      `json:"start_muted"`
	StartCameraOff   bool      `json:"start_camera_off"`
	StartChatOff     bool      `json:"start_chat_off"`
	HostColor        string    `json:"host_color"` // "white" or "black"
	JoinerColor      string    `json:"joiner_color"`
	IsOccupied       bool      `json:"is_occupied"`
	CreatedAt        time.Time `json:"created_at"`
}

// Global thread-safe map to cache active sessions.
// Note: In a multi-node production deployment, this would be stored in Redis.
var sessions sync.Map

// API credentials loaded from environment variables (with default values for dev mode)
var (
	livekitURL    = getEnv("LIVEKIT_URL", "http://localhost:7880")
	livekitKey    = getEnv("LIVEKIT_API_KEY", "devkey")
	livekitSecret = getEnv("LIVEKIT_API_SECRET", "secret")
	serverPort    = getEnv("PORT", "8080")
)

func getEnv(key, fallback string) string {
	if value, ok := os.LookupEnv(key); ok {
		return value
	}
	return fallback
}

func main() {
	// Initialize random seed
	rand.Seed(time.Now().UnixNano())

	// Configure handlers
	http.HandleFunc("/api/session/create", handleCreateSession)
	http.HandleFunc("/api/session/join", handleJoinSession)
	http.HandleFunc("/api/session/find_random", handleFindRandomSession)

	// Health check endpoint
	http.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		w.Write([]byte("OK"))
	})

	log.Printf("Chess Stream backend running on port %s", serverPort)
	log.Printf("Connecting to LiveKit server at %s", livekitURL)

	if err := http.ListenAndServe(":"+serverPort, nil); err != nil {
		log.Fatalf("Server failed: %v", err)
	}
}

// Helper to write JSON error responses
func writeError(w http.ResponseWriter, status int, msg string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]string{"error": msg})
}

// Enable CORS for all incoming requests (crucial for local testing)
func enableCORS(w http.ResponseWriter) {
	w.Header().Set("Access-Control-Allow-Origin", "*")
	w.Header().Set("Access-Control-Allow-Methods", "POST, GET, OPTIONS")
	w.Header().Set("Access-Control-Allow-Headers", "Content-Type, Authorization")
}

func handleCreateSession(w http.ResponseWriter, r *http.Request) {
	enableCORS(w)
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}

	var req struct {
		GameMinutes      int  `json:"game_minutes"`
		IncrementSeconds int  `json:"increment_seconds"`
		StartMuted       bool `json:"start_muted"`
		StartCameraOff   bool `json:"start_camera_off"`
		StartChatOff     bool `json:"start_chat_off"`
	}

	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "Invalid request payload")
		return
	}

	// Generate a unique 6-digit room ID
	roomID := fmt.Sprintf("room_%d", rand.Intn(900000)+100000)

	// Assign random color to host
	hostColor := "white"
	joinerColor := "black"
	if rand.Intn(2) == 1 {
		hostColor = "black"
		joinerColor = "white"
	}

	config := SessionConfig{
		RoomID:           roomID,
		GameMinutes:      req.GameMinutes,
		IncrementSeconds: req.IncrementSeconds,
		StartMuted:       req.StartMuted,
		StartCameraOff:   req.StartCameraOff,
		StartChatOff:     req.StartChatOff,
		HostColor:        hostColor,
		JoinerColor:      joinerColor,
		IsOccupied:       false,
		CreatedAt:        time.Now(),
	}

	// Save session configuration
	sessions.Store(roomID, config)

	// Generate Host LiveKit token
	token, err := generateLiveKitToken(roomID, "HostPlayer", true)
	if err != nil {
		log.Printf("Error generating token: %v", err)
		writeError(w, http.StatusInternalServerError, "Failed to generate session credentials")
		return
	}

	response := map[string]interface{}{
		"room_id":           roomID,
		"livekit_url":       livekitURL,
		"token":             token,
		"color":             hostColor,
		"game_minutes":      config.GameMinutes,
		"increment_seconds": config.IncrementSeconds,
	}

	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusOK)
	_ = json.NewEncoder(w).Encode(response)
}

func handleFindRandomSession(w http.ResponseWriter, r *http.Request) {
	enableCORS(w)
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}
	if r.Method != http.MethodPost && r.Method != http.MethodGet {
		writeError(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}

	var targetConfig *SessionConfig

	// Search for an available open room
	sessions.Range(func(key, value interface{}) bool {
		config := value.(SessionConfig)
		if !config.IsOccupied {
			targetConfig = &config
			return false // stop iteration
		}
		return true
	})

	if targetConfig == nil {
		// No open session waiting for opponent
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusOK)
		_ = json.NewEncoder(w).Encode(map[string]interface{}{
			"found": false,
			"msg":   "No waiting sessions found",
		})
		return
	}

	// Mark session as occupied
	targetConfig.IsOccupied = true
	sessions.Store(targetConfig.RoomID, *targetConfig)

	// Generate Joiner LiveKit token
	token, err := generateLiveKitToken(targetConfig.RoomID, "OpponentPlayer", false)
	if err != nil {
		log.Printf("Error generating token: %v", err)
		writeError(w, http.StatusInternalServerError, "Failed to generate session credentials")
		return
	}

	response := map[string]interface{}{
		"found":             true,
		"room_id":           targetConfig.RoomID,
		"livekit_url":       livekitURL,
		"token":             token,
		"color":             targetConfig.JoinerColor,
		"game_minutes":      targetConfig.GameMinutes,
		"increment_seconds": targetConfig.IncrementSeconds,
	}

	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusOK)
	_ = json.NewEncoder(w).Encode(response)
}

func handleJoinSession(w http.ResponseWriter, r *http.Request) {
	enableCORS(w)
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}

	var req struct {
		RoomID string `json:"room_id"`
	}

	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "Invalid request payload")
		return
	}

	if req.RoomID == "" {
		handleFindRandomSession(w, r)
		return
	}

	// Retrieve session
	val, ok := sessions.Load(req.RoomID)
	if !ok {
		writeError(w, http.StatusNotFound, "Session not found")
		return
	}
	config := val.(SessionConfig)
	config.IsOccupied = true
	sessions.Store(config.RoomID, config)

	// Generate Joiner LiveKit token
	token, err := generateLiveKitToken(config.RoomID, "OpponentPlayer", false)
	if err != nil {
		log.Printf("Error generating token: %v", err)
		writeError(w, http.StatusInternalServerError, "Failed to generate session credentials")
		return
	}

	response := map[string]interface{}{
		"found":             true,
		"room_id":           config.RoomID,
		"livekit_url":       livekitURL,
		"token":             token,
		"color":             config.JoinerColor,
		"game_minutes":      config.GameMinutes,
		"increment_seconds": config.IncrementSeconds,
	}

	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusOK)
	_ = json.NewEncoder(w).Encode(response)
}

func generateLiveKitToken(roomName, identity string, isHost bool) (string, error) {
	at := auth.NewAccessToken(livekitKey, livekitSecret)
	
	grant := &auth.VideoGrant{
		RoomJoin: true,
		Room:     roomName,
	}
	if isHost {
		grant.RoomCreate = true
	}
	
	at.AddGrant(grant)
	at.SetIdentity(identity)
	at.SetValidFor(time.Hour * 4) // valid for 4 hours

	return at.ToJWT()
}
