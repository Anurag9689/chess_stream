package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func newTestConfig(turnstileURL string) ServerConfig {
	return ServerConfig{
		Domain:             "127.0.0.1",
		Port:               "0",
		LiveKitURL:         "wss://demo.livekit.cloud",
		LiveKitAPIKey:      "API_TEST_KEY",
		LiveKitAPISecret:   "TEST_SECRET_LONG_ENOUGH_FOR_JWT_SIGNING_123456",
		SessionSecret:      []byte("unit-test-session-secret-32bytes!"),
		CORSAllowedOrigins: "https://chess.feignbird.live, https://*.pages.dev",
		TurnstileSecretKey: "ts-secret-key",
		TurnstileVerifyURL: turnstileURL,
		PoWDifficulty:      8,
		MaxActiveRooms:     5,
		WaitingRoomTTL:     10 * time.Minute,
		ActiveRoomTTL:      24 * time.Hour,
		LiveKitMaxSession:  10 * time.Minute,
		TrustProxyHeaders:  true,
		CreateRateLimit:    5,
		CreateRateWindow:   10 * time.Minute,
		JoinRateLimit:      20,
		JoinRateWindow:     1 * time.Minute,
		AuthRateLimit:      20,
		AuthRateWindow:     1 * time.Minute,
	}
}

func solvePoW(nonce string, diff int) string {
	for i := 0; ; i++ {
		sol := strconv.Itoa(i)
		h := sha256.Sum256([]byte(nonce + ":" + sol))
		if hasLeadingZeroBits(h[:], diff) {
			return sol
		}
	}
}

func doReq(t *testing.T, handler http.Handler, method, path, token, origin, cfIP string, body any) *httptest.ResponseRecorder {
	t.Helper()
	var buf bytes.Buffer
	if body != nil {
		if err := json.NewEncoder(&buf).Encode(body); err != nil {
			t.Fatalf("encode body: %v", err)
		}
	}
	req := httptest.NewRequest(method, path, &buf)
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	if origin != "" {
		req.Header.Set("Origin", origin)
	}
	if cfIP != "" {
		req.Header.Set("CF-Connecting-IP", cfIP)
	}
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	return rec
}

func obtainPoWToken(t *testing.T, handler http.Handler, ip string) string {
	t.Helper()
	rec := doReq(t, handler, http.MethodGet, "/api/auth/challenge", "", "https://chess.feignbird.live", ip, nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("challenge status=%d body=%s", rec.Code, rec.Body.String())
	}
	var ch struct {
		ChallengeID string `json:"challenge_id"`
		Nonce       string `json:"nonce"`
		Difficulty  int    `json:"difficulty"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &ch); err != nil {
		t.Fatalf("decode challenge: %v", err)
	}
	sol := solvePoW(ch.Nonce, ch.Difficulty)
	verRec := doReq(t, handler, http.MethodPost, "/api/auth/verify", "", "https://chess.feignbird.live", ip, map[string]string{
		"challenge_id": ch.ChallengeID,
		"solution":     sol,
	})
	if verRec.Code != http.StatusOK {
		t.Fatalf("verify pow status=%d body=%s", verRec.Code, verRec.Body.String())
	}
	var res struct {
		SessionToken string `json:"session_token"`
	}
	_ = json.Unmarshal(verRec.Body.Bytes(), &res)
	if res.SessionToken == "" {
		t.Fatalf("expected non-empty session_token")
	}

	// Replaying the same challenge must fail
	replayRec := doReq(t, handler, http.MethodPost, "/api/auth/verify", "", "https://chess.feignbird.live", ip, map[string]string{
		"challenge_id": ch.ChallengeID,
		"solution":     sol,
	})
	if replayRec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 on challenge replay, got %d", replayRec.Code)
	}
	return res.SessionToken
}

func TestUnauthenticatedRejectedAndPoWFlow(t *testing.T) {
	srv := NewServer(newTestConfig(""))
	h := srv.Router()

	// Unauthenticated create must fail with 401
	rec := doReq(t, h, http.MethodPost, "/api/session/create", "", "https://chess.feignbird.live", "1.1.1.1", map[string]any{
		"game_minutes": 10,
	})
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 without session token, got %d", rec.Code)
	}

	// Solve PoW and obtain 24h guest token
	hostTok := obtainPoWToken(t, h, "1.1.1.1")
	joinerTok := obtainPoWToken(t, h, "2.2.2.2")

	// Host creates a room
	createRec := doReq(t, h, http.MethodPost, "/api/session/create", hostTok, "https://chess.feignbird.live", "1.1.1.1", map[string]any{
		"game_minutes":      10,
		"increment_seconds": 5,
	})
	if createRec.Code != http.StatusOK {
		t.Fatalf("create failed (%d): %s", createRec.Code, createRec.Body.String())
	}
	var created map[string]any
	_ = json.Unmarshal(createRec.Body.Bytes(), &created)
	roomID, _ := created["room_id"].(string)
	if !strings.HasPrefix(roomID, "cs-") || len(roomID) != 13 {
		t.Fatalf("expected unguessable cs- room id, got %q", roomID)
	}

	// Joiner joins via private room_id
	joinRec := doReq(t, h, http.MethodPost, "/api/session/join", joinerTok, "https://chess.feignbird.live", "2.2.2.2", map[string]string{
		"room_id": roomID,
	})
	if joinRec.Code != http.StatusOK {
		t.Fatalf("join failed (%d): %s", joinRec.Code, joinRec.Body.String())
	}

	// A 3rd player attempting to hijack the occupied room must get 409 Conflict
	thirdTok := obtainPoWToken(t, h, "3.3.3.3")
	hijackRec := doReq(t, h, http.MethodPost, "/api/session/join", thirdTok, "https://chess.feignbird.live", "3.3.3.3", map[string]string{
		"room_id": roomID,
	})
	if hijackRec.Code != http.StatusConflict {
		t.Fatalf("expected 409 on occupied room hijack, got %d (%s)", hijackRec.Code, hijackRec.Body.String())
	}
}

func TestTurnstileVerification(t *testing.T) {
	mockTS := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_ = r.ParseForm()
		if r.FormValue("secret") != "ts-secret-key" {
			_ = json.NewEncoder(w).Encode(map[string]any{"success": false, "error-codes": []string{"invalid-input-secret"}})
			return
		}
		switch r.FormValue("response") {
		case "valid-cf-token":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"success":  true,
				"hostname": "chess.feignbird.live",
				"action":   "guest_session",
			})
		case "wrong-host-token":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"success":  true,
				"hostname": "evil.example.com",
				"action":   "guest_session",
			})
		case "wrong-action-token":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"success":  true,
				"hostname": "chess.feignbird.live",
				"action":   "other_form",
			})
		default:
			_ = json.NewEncoder(w).Encode(map[string]any{"success": false, "error-codes": []string{"invalid-input-response"}})
		}
	}))
	defer mockTS.Close()

	srv := NewServer(newTestConfig(mockTS.URL))
	h := srv.Router()

	for _, tok := range []string{"spoof-token", "wrong-host-token", "wrong-action-token"} {
		badRec := doReq(t, h, http.MethodPost, "/api/auth/verify", "", "https://chess.feignbird.live", "9.9.9.9", map[string]string{
			"turnstile_token": tok,
		})
		if badRec.Code != http.StatusForbidden {
			t.Fatalf("expected 403 for %s, got %d", tok, badRec.Code)
		}
	}

	goodRec := doReq(t, h, http.MethodPost, "/api/auth/verify", "", "https://chess.feignbird.live", "9.9.9.9", map[string]string{
		"turnstile_token": "valid-cf-token",
	})
	if goodRec.Code != http.StatusOK {
		t.Fatalf("expected 200 for valid turnstile token, got %d: %s", goodRec.Code, goodRec.Body.String())
	}
}

func TestRateLimitAndRoomCapacityAndLeave(t *testing.T) {
	cfg := newTestConfig("")
	cfg.CreateRateLimit = 2
	cfg.MaxActiveRooms = 2
	srv := NewServer(cfg)
	h := srv.Router()

	tok1 := obtainPoWToken(t, h, "10.0.0.1")
	tok2 := obtainPoWToken(t, h, "10.0.0.2")

	var firstRoomID string
	for i := 0; i < 2; i++ {
		rec := doReq(t, h, http.MethodPost, "/api/session/create", tok1, "https://chess.feignbird.live", "10.0.0.1", map[string]any{"game_minutes": 5})
		if rec.Code != http.StatusOK {
			t.Fatalf("expected create #%d OK, got %d", i+1, rec.Code)
		}
		if i == 0 {
			var body map[string]any
			_ = json.Unmarshal(rec.Body.Bytes(), &body)
			firstRoomID = body["room_id"].(string)
		}
	}

	// 3rd create from same IP triggers 429 Too Many Requests
	rec429 := doReq(t, h, http.MethodPost, "/api/session/create", tok1, "https://chess.feignbird.live", "10.0.0.1", map[string]any{"game_minutes": 5})
	if rec429.Code != http.StatusTooManyRequests {
		t.Fatalf("expected 429 rate limit, got %d", rec429.Code)
	}

	// Different IP hits global MaxActiveRooms=2 -> 503
	rec503 := doReq(t, h, http.MethodPost, "/api/session/create", tok2, "https://chess.feignbird.live", "10.0.0.2", map[string]any{"game_minutes": 5})
	if rec503.Code != http.StatusServiceUnavailable {
		t.Fatalf("expected 503 max capacity, got %d", rec503.Code)
	}

	// Non-host cannot delete host's waiting room
	leaveOther := doReq(t, h, http.MethodPost, "/api/session/leave", tok2, "https://chess.feignbird.live", "10.0.0.2", map[string]string{"room_id": firstRoomID})
	if leaveOther.Code != http.StatusOK || !strings.Contains(leaveOther.Body.String(), `"removed":false`) {
		t.Fatalf("non-host should not remove room: %d %s", leaveOther.Code, leaveOther.Body.String())
	}

	// Host leaves -> room removed, freeing capacity for IP 2
	leaveHost := doReq(t, h, http.MethodPost, "/api/session/leave", tok1, "https://chess.feignbird.live", "10.0.0.1", map[string]string{"room_id": firstRoomID})
	if leaveHost.Code != http.StatusOK || !strings.Contains(leaveHost.Body.String(), `"removed":true`) {
		t.Fatalf("host should remove room: %d %s", leaveHost.Code, leaveHost.Body.String())
	}

	recOK := doReq(t, h, http.MethodPost, "/api/session/create", tok2, "https://chess.feignbird.live", "10.0.0.2", map[string]any{"game_minutes": 5})
	if recOK.Code != http.StatusOK {
		t.Fatalf("expected create after leave OK, got %d", recOK.Code)
	}
}

func TestConcurrentFindRandomNoDoubleMatchAndCORS(t *testing.T) {
	srv := NewServer(newTestConfig(""))
	h := srv.Router()

	hostTok := obtainPoWToken(t, h, "20.0.0.1")
	_ = doReq(t, h, http.MethodPost, "/api/session/create", hostTok, "https://chess.feignbird.live", "20.0.0.1", map[string]any{"game_minutes": 10})

	// 10 concurrent joiners race for 1 open room -> EXACTLY ONE must get found=true
	var wg sync.WaitGroup
	var mu sync.Mutex
	foundCount := 0
	for i := 0; i < 10; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			ip := "30.0.0." + strconv.Itoa(idx+1)
			tok := obtainPoWToken(t, h, ip)
			rec := doReq(t, h, http.MethodPost, "/api/session/find_random", tok, "https://preview-1.pages.dev", ip, nil)
			var body map[string]any
			_ = json.Unmarshal(rec.Body.Bytes(), &body)
			if body["found"] == true {
				mu.Lock()
				foundCount++
				mu.Unlock()
			}
		}(i)
	}
	wg.Wait()
	if foundCount != 1 {
		t.Fatalf("expected exactly 1 matched joiner under concurrency, got %d", foundCount)
	}

	// Verify CORS accepts allowed origins & rejects spoofed origins
	goodCORS := doReq(t, h, http.MethodGet, "/health", "", "https://branch.pages.dev", "1.2.3.4", nil)
	if goodCORS.Header().Get("Access-Control-Allow-Origin") != "https://branch.pages.dev" {
		t.Fatalf("expected wildcard pages.dev origin allowed, got %q", goodCORS.Header().Get("Access-Control-Allow-Origin"))
	}
	badCORS := doReq(t, h, http.MethodGet, "/health", "", "https://evil.com/.pages.dev", "1.2.3.4", nil)
	if badCORS.Header().Get("Access-Control-Allow-Origin") != "" {
		t.Fatalf("expected spoofed origin rejected, got %q", badCORS.Header().Get("Access-Control-Allow-Origin"))
	}
}

func TestWebRTCSignalingRelayAndLiveKitFallback(t *testing.T) {
	srv := NewServer(newTestConfig(""))
	ts := httptest.NewServer(srv.Router())
	defer ts.Close()
	wsBase := "ws" + strings.TrimPrefix(ts.URL, "http")

	h := srv.Router()
	hostTok := obtainPoWToken(t, h, "40.0.0.1")
	joinerTok := obtainPoWToken(t, h, "40.0.0.2")
	outsiderTok := obtainPoWToken(t, h, "40.0.0.3")

	createRec := doReq(t, h, http.MethodPost, "/api/session/create", hostTok, "https://chess.feignbird.live", "40.0.0.1", map[string]any{"game_minutes": 10})
	if createRec.Code != http.StatusOK {
		t.Fatalf("create failed: %d %s", createRec.Code, createRec.Body.String())
	}
	var created map[string]any
	_ = json.Unmarshal(createRec.Body.Bytes(), &created)
	roomID := created["room_id"].(string)
	if created["livekit_available"] != true {
		t.Fatalf("expected livekit_available=true, got %+v", created)
	}

	joinRec := doReq(t, h, http.MethodPost, "/api/session/join", joinerTok, "https://chess.feignbird.live", "40.0.0.2", map[string]string{"room_id": roomID})
	if joinRec.Code != http.StatusOK {
		t.Fatalf("join failed: %d %s", joinRec.Code, joinRec.Body.String())
	}

	// Unauthenticated signaling dial must fail
	if _, resp, err := websocket.DefaultDialer.Dial(wsBase+"/ws/signal?room_id="+roomID+"&role=host", nil); err == nil {
		t.Fatalf("expected unauthenticated WS dial to fail")
	} else if resp != nil && resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expected 401 for unauthenticated WS, got %d", resp.StatusCode)
	}

	hdr := http.Header{"Origin": []string{"https://chess.feignbird.live"}}
	hostWS, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/signal?room_id="+roomID+"&role=host&token="+hostTok, hdr)
	if err != nil {
		t.Fatalf("host ws dial failed: %v", err)
	}
	defer hostWS.Close()

	joinerWS, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/signal?room_id="+roomID+"&role=joiner&token="+joinerTok, hdr)
	if err != nil {
		t.Fatalf("joiner ws dial failed: %v", err)
	}
	defer joinerWS.Close()

	// Both peers receive ready/joined notifications
	var hostMsg, joinerMsg map[string]any
	_ = hostWS.SetReadDeadline(time.Now().Add(3 * time.Second))
	if err := hostWS.ReadJSON(&hostMsg); err != nil || hostMsg["type"] != "peer_joined" {
		t.Fatalf("expected host peer_joined, got %+v err=%v", hostMsg, err)
	}
	_ = joinerWS.SetReadDeadline(time.Now().Add(3 * time.Second))
	if err := joinerWS.ReadJSON(&joinerMsg); err != nil || joinerMsg["type"] != "peer_ready" {
		t.Fatalf("expected joiner peer_ready, got %+v err=%v", joinerMsg, err)
	}

	// Relay SDP offer host -> joiner and fallback_livekit joiner -> host
	if err := hostWS.WriteJSON(map[string]any{"type": "offer", "sdp": "v=0-dummy-sdp"}); err != nil {
		t.Fatalf("host write offer failed: %v", err)
	}
	var relayedOffer map[string]any
	if err := joinerWS.ReadJSON(&relayedOffer); err != nil || relayedOffer["type"] != "offer" || relayedOffer["sdp"] != "v=0-dummy-sdp" {
		t.Fatalf("expected relayed offer, got %+v err=%v", relayedOffer, err)
	}

	if err := joinerWS.WriteJSON(map[string]any{"type": "fallback_livekit", "reason": "ice_failed"}); err != nil {
		t.Fatalf("joiner write fallback failed: %v", err)
	}
	var relayedFallback map[string]any
	if err := hostWS.ReadJSON(&relayedFallback); err != nil || relayedFallback["type"] != "fallback_livekit" {
		t.Fatalf("expected relayed fallback_livekit, got %+v err=%v", relayedFallback, err)
	}

	// Outsider cannot request LiveKit fallback token for someone else's room
	outsiderFB := doReq(t, h, http.MethodPost, "/api/session/fallback", outsiderTok, "https://chess.feignbird.live", "40.0.0.3", map[string]string{
		"room_id": roomID,
		"role":    "joiner",
	})
	if outsiderFB.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for outsider fallback request, got %d", outsiderFB.Code)
	}

	// Both host and joiner successfully obtain on-demand LiveKit fallback credentials
	for _, tc := range []struct{ tok, role, ip string }{
		{hostTok, "host", "40.0.0.1"},
		{joinerTok, "joiner", "40.0.0.2"},
	} {
		fbRec := doReq(t, h, http.MethodPost, "/api/session/fallback", tc.tok, "https://chess.feignbird.live", tc.ip, map[string]string{
			"room_id": roomID,
			"role":    tc.role,
		})
		if fbRec.Code != http.StatusOK {
			t.Fatalf("fallback for %s failed: %d %s", tc.role, fbRec.Code, fbRec.Body.String())
		}
		var fbBody map[string]any
		_ = json.Unmarshal(fbRec.Body.Bytes(), &fbBody)
		if fbBody["token"] == "" || fbBody["livekit_url"] != "wss://demo.livekit.cloud" {
			t.Fatalf("unexpected fallback body for %s: %+v", tc.role, fbBody)
		}
		if int(fbBody["max_duration_seconds"].(float64)) != 600 {
			t.Fatalf("expected 600s max LiveKit duration, got %+v", fbBody)
		}
	}
}

func TestDashboardListForceP2PAndLiveKit10MinCapAndReconnect(t *testing.T) {
	srv := NewServer(newTestConfig(""))
	ts := httptest.NewServer(srv.Router())
	defer ts.Close()
	wsBase := "ws" + strings.TrimPrefix(ts.URL, "http")
	h := srv.Router()

	host1 := obtainPoWToken(t, h, "50.0.0.1")
	host2 := obtainPoWToken(t, h, "50.0.0.2")
	joiner := obtainPoWToken(t, h, "50.0.0.3")

	// Public Force-P2P room gets an auto-generated nice unique session name (any client-supplied name is ignored!)
	c1 := doReq(t, h, http.MethodPost, "/api/session/create", host1, "https://chess.feignbird.live", "50.0.0.1", map[string]any{
		"session_name":      "BadCustomNameShouldBeIgnored",
		"game_minutes":      5,
		"increment_seconds": 3,
		"force_p2p":         true,
		"is_private":        false,
	})
	if c1.Code != http.StatusOK {
		t.Fatalf("create1 failed: %d %s", c1.Code, c1.Body.String())
	}
	var b1 map[string]any
	_ = json.Unmarshal(c1.Body.Bytes(), &b1)
	room1 := b1["room_id"].(string)
	name1, _ := b1["session_name"].(string)
	if name1 == "" || name1 == "BadCustomNameShouldBeIgnored" || b1["force_p2p"] != true || b1["livekit_available"] != false {
		t.Fatalf("unexpected force_p2p room payload: %+v", b1)
	}

	// Private room should NOT show up on public dashboard list
	c2 := doReq(t, h, http.MethodPost, "/api/session/create", host2, "https://chess.feignbird.live", "50.0.0.2", map[string]any{
		"game_minutes": 10,
		"is_private":   true,
	})
	if c2.Code != http.StatusOK {
		t.Fatalf("create2 failed: %d %s", c2.Code, c2.Body.String())
	}

	listRec := doReq(t, h, http.MethodGet, "/api/session/list", joiner, "https://chess.feignbird.live", "50.0.0.3", nil)
	if listRec.Code != http.StatusOK {
		t.Fatalf("list failed: %d %s", listRec.Code, listRec.Body.String())
	}
	var listBody struct {
		Sessions []struct {
			RoomID      string `json:"room_id"`
			SessionName string `json:"session_name"`
			ForceP2P    bool   `json:"force_p2p"`
		} `json:"sessions"`
	}
	_ = json.Unmarshal(listRec.Body.Bytes(), &listBody)
	if len(listBody.Sessions) != 1 || listBody.Sessions[0].RoomID != room1 || !listBody.Sessions[0].ForceP2P {
		t.Fatalf("expected only 1 public force_p2p room in dashboard, got %+v", listBody.Sessions)
	}

	// Join room1 and confirm LiveKit fallback is blocked with 403 because force_p2p=true
	jRec := doReq(t, h, http.MethodPost, "/api/session/join", joiner, "https://chess.feignbird.live", "50.0.0.3", map[string]string{"room_id": room1})
	if jRec.Code != http.StatusOK {
		t.Fatalf("join room1 failed: %d %s", jRec.Code, jRec.Body.String())
	}
	fbBlocked := doReq(t, h, http.MethodPost, "/api/session/fallback", host1, "https://chess.feignbird.live", "50.0.0.1", map[string]string{
		"room_id": room1,
		"role":    "host",
	})
	if fbBlocked.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for LiveKit fallback on force_p2p room, got %d", fbBlocked.Code)
	}

	// Test graceful disconnect -> auto-reconnect on signaling WS
	hdr := http.Header{"Origin": []string{"https://chess.feignbird.live"}}
	hWS, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/signal?room_id="+room1+"&role=host&token="+host1, hdr)
	if err != nil {
		t.Fatalf("host ws dial failed: %v", err)
	}
	defer hWS.Close()
	jWS, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/signal?room_id="+room1+"&role=joiner&token="+joiner, hdr)
	if err != nil {
		t.Fatalf("joiner ws dial failed: %v", err)
	}

	var m map[string]any
	_ = hWS.SetReadDeadline(time.Now().Add(3 * time.Second))
	_ = hWS.ReadJSON(&m) // peer_joined
	_ = jWS.SetReadDeadline(time.Now().Add(3 * time.Second))
	_ = jWS.ReadJSON(&m) // peer_ready

	// Simulate sudden network drop of joiner (no "leave" message) -> host gets peer_disconnected (NOT peer_left)
	_ = jWS.Close()
	_ = hWS.SetReadDeadline(time.Now().Add(3 * time.Second))
	if err := hWS.ReadJSON(&m); err != nil || m["type"] != "peer_disconnected" {
		t.Fatalf("expected peer_disconnected on network drop, got %+v err=%v", m, err)
	}

	// Same joiner reconnects seamlessly -> host gets peer_joined with reconnected=true
	jWS2, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/signal?room_id="+room1+"&role=joiner&token="+joiner, hdr)
	if err != nil {
		t.Fatalf("joiner ws reconnect failed: %v", err)
	}
	defer jWS2.Close()
	_ = hWS.SetReadDeadline(time.Now().Add(3 * time.Second))
	if err := hWS.ReadJSON(&m); err != nil || m["type"] != "peer_joined" || m["reconnected"] != true {
		t.Fatalf("expected peer_joined reconnected=true, got %+v err=%v", m, err)
	}

	// Test LiveKit 10-minute cap expiration -> 410 Gone
	srv.mu.Lock()
	srv.rooms[room1].ForceP2P = false
	srv.rooms[room1].LiveKitFallbackAt = time.Now().Add(-11 * time.Minute)
	srv.mu.Unlock()
	fbExpired := doReq(t, h, http.MethodPost, "/api/session/fallback", host1, "https://chess.feignbird.live", "50.0.0.1", map[string]string{
		"room_id": room1,
		"role":    "host",
	})
	if fbExpired.Code != http.StatusGone {
		t.Fatalf("expected 410 Gone when 10-min LiveKit window elapsed, got %d (%s)", fbExpired.Code, fbExpired.Body.String())
	}

	// Verify live_matches & exact players_online (2 live in room1 + 1 waiting in private c2 = 3!)
	liveRec := doReq(t, h, http.MethodGet, "/api/session/list", joiner, "https://chess.feignbird.live", "50.0.0.3", nil)
	var liveBody struct {
		LiveMatches []map[string]any `json:"live_matches"`
		Stats       map[string]any   `json:"stats"`
	}
	_ = json.Unmarshal(liveRec.Body.Bytes(), &liveBody)
	if len(liveBody.LiveMatches) != 1 || int(liveBody.Stats["players_online"].(float64)) != 3 {
		t.Fatalf("expected 1 live match & 3 online players, got live=%d stats=%+v", len(liveBody.LiveMatches), liveBody.Stats)
	}

	// Host explicitly clicks Leave -> Joiner is IMMEDIATELY promoted to Host & room re-opens for Find Session!
	_ = jWS2.SetReadDeadline(time.Now().Add(3 * time.Second))
	_ = jWS2.ReadJSON(&m) // drain initial peer_ready from jWS2 reconnect
	if err := hWS.WriteJSON(map[string]any{"type": "leave"}); err != nil {
		t.Fatalf("host leave write failed: %v", err)
	}
	m = nil
	_ = jWS2.SetReadDeadline(time.Now().Add(3 * time.Second))
	if err := jWS2.ReadJSON(&m); err != nil || m["type"] != "promoted_to_host" {
		t.Fatalf("expected joiner to receive promoted_to_host, got %+v err=%v", m, err)
	}

	// 3rd player calls find_random -> immediately matches the newly promoted host!
	third := obtainPoWToken(t, h, "50.0.0.4")
	findRec := doReq(t, h, http.MethodPost, "/api/session/find_random", third, "https://chess.feignbird.live", "50.0.0.4", nil)
	var findBody map[string]any
	_ = json.Unmarshal(findRec.Body.Bytes(), &findBody)
	if findBody["found"] != true || findBody["room_id"] != room1 {
		t.Fatalf("expected 3rd player to match promoted host's room %s, got %+v", room1, findBody)
	}
}

func TestSpectatorRelayMax3Cap(t *testing.T) {
	cfg := newTestConfig("")
	cfg.MaxSpectatorsPerRoom = 3
	srv := NewServer(cfg)
	ts := httptest.NewServer(srv.Router())
	defer ts.Close()
	wsBase := "ws" + strings.TrimPrefix(ts.URL, "http")
	h := srv.Router()

	hostTok := obtainPoWToken(t, h, "60.0.0.1")
	joinerTok := obtainPoWToken(t, h, "60.0.0.2")

	cRec := doReq(t, h, http.MethodPost, "/api/session/create", hostTok, "https://chess.feignbird.live", "60.0.0.1", map[string]any{
		"game_minutes": 10,
	})
	var cBody map[string]any
	_ = json.Unmarshal(cRec.Body.Bytes(), &cBody)
	roomID := cBody["room_id"].(string)

	_ = doReq(t, h, http.MethodPost, "/api/session/join", joinerTok, "https://chess.feignbird.live", "60.0.0.2", map[string]string{
		"room_id": roomID,
	})

	hdr := http.Header{"Origin": []string{"https://chess.feignbird.live"}}
	hWS, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/signal?room_id="+roomID+"&role=host&token="+hostTok, hdr)
	if err != nil {
		t.Fatalf("host dial: %v", err)
	}
	defer hWS.Close()
	jWS, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/signal?room_id="+roomID+"&role=joiner&token="+joinerTok, hdr)
	if err != nil {
		t.Fatalf("joiner dial: %v", err)
	}
	defer jWS.Close()

	// Drain initial peer_joined / peer_ready
	var tmp map[string]any
	_ = hWS.SetReadDeadline(time.Now().Add(2 * time.Second))
	_ = hWS.ReadJSON(&tmp)
	_ = jWS.SetReadDeadline(time.Now().Add(2 * time.Second))
	_ = jWS.ReadJSON(&tmp)

	// Connect 3 spectators -> all 3 succeed!
	specs := make([]*websocket.Conn, 0, 3)
	for i := 1; i <= 3; i++ {
		st := obtainPoWToken(t, h, "60.0.1."+strconv.Itoa(i))
		sws, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/spectate?room_id="+roomID+"&token="+st, hdr)
		if err != nil {
			t.Fatalf("spectator %d dial failed: %v", i, err)
		}
		defer sws.Close()
		var welcome map[string]any
		_ = sws.SetReadDeadline(time.Now().Add(2 * time.Second))
		if err := sws.ReadJSON(&welcome); err != nil || welcome["type"] != "spectator_welcome" {
			t.Fatalf("spectator %d expected welcome, got %+v err=%v", i, welcome, err)
		}
		specs = append(specs, sws)
	}

	// 4th spectator MUST be rejected with 409 Conflict (max 3!)
	s4 := obtainPoWToken(t, h, "60.0.1.4")
	if _, resp, err := websocket.DefaultDialer.Dial(wsBase+"/ws/spectate?room_id="+roomID+"&token="+s4, hdr); err == nil {
		t.Fatalf("expected 4th spectator to be rejected")
	} else if resp == nil || resp.StatusCode != http.StatusConflict {
		t.Fatalf("expected 409 Conflict for 4th spectator, got resp=%v err=%v", resp, err)
	}

	// Host publishes lightweight spectator_state -> spectator 3 receives it immediately!
	if err := hWS.WriteJSON(map[string]any{
		"type":        "spectator_state",
		"uci_history": []string{"e2e4", "e7e5"},
		"white_ms":    595000,
		"black_ms":    592000,
	}); err != nil {
		t.Fatalf("write spectator_state failed: %v", err)
	}

	// Drain any spectator_count notices until spectator_state arrives on spec[2]
	gotState := false
	_ = specs[2].SetReadDeadline(time.Now().Add(3 * time.Second))
	for attempt := 0; attempt < 5; attempt++ {
		var msg map[string]any
		if err := specs[2].ReadJSON(&msg); err != nil {
			t.Fatalf("spec read err: %v", err)
		}
		if msg["type"] == "spectator_state" {
			gotState = true
			break
		}
	}
	if !gotState {
		t.Fatalf("spectator did not receive broadcasted spectator_state")
	}
}

func TestSpectatorHighScaleGlobalCapAndLeaveCleanup(t *testing.T) {
	cfg := newTestConfig("")
	cfg.MaxSpectatorsPerRoom = 25
	cfg.MaxTotalSpectators = 20
	cfg.JoinRateLimit = 200
	cfg.AuthRateLimit = 200
	srv := NewServer(cfg)
	ts := httptest.NewServer(srv.Router())
	defer ts.Close()
	wsBase := "ws" + strings.TrimPrefix(ts.URL, "http")
	h := srv.Router()

	hostTok := obtainPoWToken(t, h, "70.0.0.1")
	joinTok := obtainPoWToken(t, h, "70.0.0.2")

	cRec := doReq(t, h, http.MethodPost, "/api/session/create", hostTok, "https://chess.feignbird.live", "70.0.0.1", map[string]any{"game_minutes": 10})
	var cBody map[string]any
	_ = json.Unmarshal(cRec.Body.Bytes(), &cBody)
	roomID := cBody["room_id"].(string)
	_ = doReq(t, h, http.MethodPost, "/api/session/join", joinTok, "https://chess.feignbird.live", "70.0.0.2", map[string]string{"room_id": roomID})

	hdr := http.Header{"Origin": []string{"https://chess.feignbird.live"}}
	hWS, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/signal?room_id="+roomID+"&role=host&token="+hostTok, hdr)
	if err != nil {
		t.Fatalf("host dial: %v", err)
	}
	defer hWS.Close()
	jWS, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/signal?room_id="+roomID+"&role=joiner&token="+joinTok, hdr)
	if err != nil {
		t.Fatalf("joiner dial: %v", err)
	}
	defer jWS.Close()

	var tmp map[string]any
	_ = hWS.SetReadDeadline(time.Now().Add(2 * time.Second))
	_ = hWS.ReadJSON(&tmp)
	_ = jWS.SetReadDeadline(time.Now().Add(2 * time.Second))
	_ = jWS.ReadJSON(&tmp)

	// Connect 20 spectators -> hits global MaxTotalSpectators=20 cleanly
	specs := make([]*websocket.Conn, 0, 20)
	for i := 0; i < 20; i++ {
		st := obtainPoWToken(t, h, fmt.Sprintf("70.1.0.%d", i+1))
		sws, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/spectate?room_id="+roomID+"&token="+st, hdr)
		if err != nil {
			t.Fatalf("spectator %d dial failed: %v", i+1, err)
		}
		defer sws.Close()
		var welcome map[string]any
		_ = sws.SetReadDeadline(time.Now().Add(2 * time.Second))
		if err := sws.ReadJSON(&welcome); err != nil || welcome["type"] != "spectator_welcome" {
			t.Fatalf("spectator %d welcome err=%v msg=%+v", i+1, err, welcome)
		}
		specs = append(specs, sws)
	}

	// 21st spectator hits global cap -> 503 Service Unavailable
	s21 := obtainPoWToken(t, h, "70.1.0.99")
	if _, resp, err := websocket.DefaultDialer.Dial(wsBase+"/ws/spectate?room_id="+roomID+"&token="+s21, hdr); err == nil {
		t.Fatalf("expected 21st spectator to hit global cap")
	} else if resp == nil || resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("expected 503 for global spectator cap, got resp=%v err=%v", resp, err)
	}

	// Host explicitly clicks Leave -> joiner promoted to host AND all spectators receive match_ended!
	if err := hWS.WriteJSON(map[string]any{"type": "leave"}); err != nil {
		t.Fatalf("write leave: %v", err)
	}
	_ = hWS.Close()

	gotEnded := false
	_ = specs[0].SetReadDeadline(time.Now().Add(2 * time.Second))
	for attempt := 0; attempt < 25; attempt++ {
		var msg map[string]any
		if err := specs[0].ReadJSON(&msg); err != nil {
			break
		}
		if msg["type"] == "match_ended" {
			gotEnded = true
			break
		}
	}
	if !gotEnded {
		t.Fatalf("expected spectator to receive match_ended when player explicitly left")
	}
}
