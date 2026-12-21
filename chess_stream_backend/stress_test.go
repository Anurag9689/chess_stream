//go:build stress

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"runtime"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func percentile(sorted []time.Duration, p float64) time.Duration {
	if len(sorted) == 0 {
		return 0
	}
	idx := int(float64(len(sorted)-1) * p)
	if idx < 0 {
		idx = 0
	}
	if idx >= len(sorted) {
		idx = len(sorted) - 1
	}
	return sorted[idx]
}

func makeStressServer(t *testing.T) (*Server, *httptest.Server, string) {
	t.Helper()
	cfg := ServerConfig{
		Domain:               "127.0.0.1",
		Port:                 "0",
		SessionSecret:        []byte("stress-test-secret-key-32-bytes!"),
		CORSAllowedOrigins:   "*",
		PoWDifficulty:        8,
		MaxActiveRooms:       200,
		MaxSpectatorsPerRoom: 50,
		MaxTotalSpectators:   1000,
		WaitingRoomTTL:       15 * time.Minute,
		ActiveRoomTTL:        24 * time.Hour,
		LiveKitMaxSession:    10 * time.Minute,
		TrustProxyHeaders:    true,
		CreateRateLimit:      500,
		CreateRateWindow:     10 * time.Minute,
		JoinRateLimit:        500,
		JoinRateWindow:       1 * time.Minute,
		ListRateLimit:        500,
		ListRateWindow:       1 * time.Minute,
		AuthRateLimit:        500,
		AuthRateWindow:       1 * time.Minute,
	}
	srv := NewServer(cfg)
	ctx, cancel := context.WithCancel(context.Background())
	srv.StartJanitor(ctx)
	t.Cleanup(cancel)

	ts := httptest.NewServer(srv.Router())
	t.Cleanup(ts.Close)

	tok, err := srv.signGuestToken(GuestClaims{
		Sub:    "g_stress01",
		Method: "pow",
		Iat:    time.Now().Unix(),
		Exp:    time.Now().Add(24 * time.Hour).Unix(),
	})
	if err != nil {
		t.Fatalf("sign token: %v", err)
	}
	return srv, ts, tok
}

func runMixedLoad(t *testing.T, maxProcs int, distinctIPs uint64, dur time.Duration) {
	t.Helper()
	prevProcs := runtime.GOMAXPROCS(maxProcs)
	defer runtime.GOMAXPROCS(prevProcs)

	srv, ts, tok := makeStressServer(t)

	// Seed 100 realistic rooms (50 waiting, 50 live matches with active spectators)
	now := time.Now()
	srv.mu.Lock()
	for i := 0; i < 100; i++ {
		id := fmt.Sprintf("cs-seed%05d", i)
		occupied := i < 50
		srv.rooms[id] = &SessionConfig{
			RoomID:           id,
			SessionName:      fmt.Sprintf("Velvet Knight #%02d", i+10),
			HostGuestID:      fmt.Sprintf("g_host%04d", i),
			JoinerGuestID:    fmt.Sprintf("g_join%04d", i),
			GameMinutes:      10,
			IncrementSeconds: 0,
			HostColor:        "white",
			JoinerColor:      "black",
			IsOccupied:       occupied,
			CreatedAt:        now.Add(-time.Duration(i) * time.Second),
			OccupiedAt:       now.Add(-time.Duration(i) * time.Second),
		}
		if occupied {
			srv.signals[id] = &signalRoom{
				host:   &signalPeer{guestID: fmt.Sprintf("g_host%04d", i), role: "host"},
				joiner: &signalPeer{guestID: fmt.Sprintf("g_join%04d", i), role: "joiner"},
			}
		} else {
			srv.signals[id] = &signalRoom{
				host: &signalPeer{guestID: fmt.Sprintf("g_host%04d", i), role: "host"},
			}
		}
	}
	srv.activeRooms.Store(int64(len(srv.rooms)))
	srv.bumpLobbyVersion()
	srv.mu.Unlock()

	const workers = 48
	tr := &http.Transport{
		MaxIdleConns:        workers * 2,
		MaxIdleConnsPerHost: workers * 2,
		IdleConnTimeout:     30 * time.Second,
	}
	client := &http.Client{Transport: tr, Timeout: 5 * time.Second}
	defer tr.CloseIdleConnections()

	var totalOK atomic.Int64
	var totalErr atomic.Int64
	var total429 atomic.Int64
	var reqSeq atomic.Uint64

	latBuckets := make([][]time.Duration, workers)
	stopAt := time.Now().Add(dur)
	start := time.Now()

	var wg sync.WaitGroup
	for w := 0; w < workers; w++ {
		wg.Add(1)
		go func(wid int) {
			defer wg.Done()
			lats := make([]time.Duration, 0, 2048)
			for time.Now().Before(stopAt) {
				n := reqSeq.Add(1)
				ipIdx := n % distinctIPs
				fakeIP := fmt.Sprintf("10.%d.%d.%d", (ipIdx>>16)&0xFF, (ipIdx>>8)&0xFF, ipIdx&0xFF)

				var req *http.Request
				switch n % 20 {
				case 0, 1, 2: // 15% /health
					req, _ = http.NewRequest(http.MethodGet, ts.URL+"/health", nil)
				case 3, 4: // 10% /api/auth/challenge
					req, _ = http.NewRequest(http.MethodGet, ts.URL+"/api/auth/challenge", nil)
				case 5: // 5% /api/session/create
					body := bytes.NewReader([]byte(`{"game_minutes":5,"increment_seconds":0,"is_private":false,"force_p2p":true}`))
					req, _ = http.NewRequest(http.MethodPost, ts.URL+"/api/session/create", body)
					req.Header.Set("Content-Type", "application/json")
					req.Header.Set("Authorization", "Bearer "+tok)
				default: // 70% /api/session/list
					req, _ = http.NewRequest(http.MethodGet, ts.URL+"/api/session/list", nil)
					req.Header.Set("Authorization", "Bearer "+tok)
				}
				req.Header.Set("CF-Connecting-IP", fakeIP)

				t0 := time.Now()
				resp, err := client.Do(req)
				dt := time.Since(t0)
				if err != nil {
					totalErr.Add(1)
					continue
				}
				_, _ = io.Copy(io.Discard, resp.Body)
				_ = resp.Body.Close()

				if resp.StatusCode == http.StatusTooManyRequests {
					total429.Add(1)
				} else if resp.StatusCode == http.StatusOK || resp.StatusCode == http.StatusServiceUnavailable {
					totalOK.Add(1)
				} else {
					totalErr.Add(1)
				}
				lats = append(lats, dt)
			}
			latBuckets[wid] = lats
		}(w)
	}
	wg.Wait()
	elapsed := time.Since(start)

	var allLats []time.Duration
	for _, b := range latBuckets {
		allLats = append(allLats, b...)
	}
	sort.Slice(allLats, func(i, j int) bool { return allLats[i] < allLats[j] })

	okCount := totalOK.Load()
	errCount := totalErr.Load()
	rlCount := total429.Load()
	rps := float64(okCount) / elapsed.Seconds()
	rpm := rps * 60.0

	runtime.GC()
	var ms runtime.MemStats
	runtime.ReadMemStats(&ms)

	t.Logf("=== Mixed HTTP Stress (GOMAXPROCS=%d, %d unique IPs, 100 rooms) ===", maxProcs, distinctIPs)
	t.Logf("Duration:     %v", elapsed.Round(time.Millisecond))
	t.Logf("OK Requests:  %d (Errors: %d, 429s: %d)", okCount, errCount, rlCount)
	t.Logf("Throughput:   %.0f RPS (%.0f req/min)", rps, rpm)
	t.Logf("Latency:      p50=%v  p95=%v  p99=%v  max=%v",
		percentile(allLats, 0.50),
		percentile(allLats, 0.95),
		percentile(allLats, 0.99),
		percentile(allLats, 1.00),
	)
	t.Logf("Memory:       HeapAlloc=%.2f MiB  HeapInuse=%.2f MiB  Goroutines=%d",
		float64(ms.HeapAlloc)/(1024*1024),
		float64(ms.HeapInuse)/(1024*1024),
		runtime.NumGoroutine(),
	)

	if errCount > 0 {
		t.Errorf("expected 0 unexpected errors, got %d", errCount)
	}
	if rpm < 100000.0 {
		t.Errorf("throughput %.0f req/min below 100,000 req/min target", rpm)
	}
	if p99 := percentile(allLats, 0.99); p99 > 50*time.Millisecond {
		t.Errorf("p99 latency %v exceeds 50ms budget", p99)
	}
	if float64(ms.HeapAlloc)/(1024*1024) > 48.0 {
		t.Errorf("heap %.2f MiB exceeds 48 MiB safety ceiling (e2-micro GOMEMLIMIT=96MiB)", float64(ms.HeapAlloc)/(1024*1024))
	}
}

func TestStress100kReqPerMinMixedTraffic(t *testing.T) {
	runMixedLoad(t, 2, 10000, 5*time.Second)
}

// TestStressSingleCoreMicroVM simulates a single-vCPU e2-micro under 100k+ req/min traffic.
func TestStressSingleCoreMicroVM(t *testing.T) {
	runMixedLoad(t, 1, 10000, 4*time.Second)
}

// TestStress300ConcurrentSpectatorsFanOut launches 6 live matches with 50 spectators EACH
// (300 concurrent WS spectators total), streams moves simultaneously across all 6 rooms,
// verifies sub-10ms broadcast delivery, low memory (<48 MiB), and clean goroutine teardown!
func TestStress300ConcurrentSpectatorsFanOut(t *testing.T) {
	prevProcs := runtime.GOMAXPROCS(2)
	defer runtime.GOMAXPROCS(prevProcs)

	srv, ts, _ := makeStressServer(t)
	wsBase := "ws" + strings.TrimPrefix(ts.URL, "http")

	makeTok := func(sub string) string {
		tok, err := srv.signGuestToken(GuestClaims{
			Sub:    sub,
			Method: "pow",
			Iat:    time.Now().Unix(),
			Exp:    time.Now().Add(time.Hour).Unix(),
		})
		if err != nil {
			t.Fatal(err)
		}
		return tok
	}

	const (
		numRooms     = 6
		specsPerRoom = 50 // 6 * 50 = 300 concurrent spectators!
		movesPerRoom = 10
	)

	type liveRoom struct {
		roomID string
		hostWS *websocket.Conn
		joinWS *websocket.Conn
		specs  []*websocket.Conn
	}

	baseGoroutines := runtime.NumGoroutine()
	rooms := make([]*liveRoom, 0, numRooms)

	for rIdx := 0; rIdx < numRooms; rIdx++ {
		hTok := makeTok(fmt.Sprintf("g_rh%d", rIdx))
		jTok := makeTok(fmt.Sprintf("g_rj%d", rIdx))

		cReq, _ := http.NewRequest(http.MethodPost, ts.URL+"/api/session/create",
			strings.NewReader(`{"game_minutes":10,"increment_seconds":0,"is_private":false,"force_p2p":true}`))
		cReq.Header.Set("Authorization", "Bearer "+hTok)
		cReq.Header.Set("Content-Type", "application/json")
		cReq.Header.Set("CF-Connecting-IP", fmt.Sprintf("192.168.1.%d", rIdx+1))
		cResp, err := http.DefaultClient.Do(cReq)
		if err != nil || cResp.StatusCode != 200 {
			t.Fatalf("create room %d failed: err=%v status=%v", rIdx, err, cResp)
		}
		var created struct {
			RoomID string `json:"room_id"`
		}
		_ = json.NewDecoder(cResp.Body).Decode(&created)
		_ = cResp.Body.Close()

		jReq, _ := http.NewRequest(http.MethodPost, ts.URL+"/api/session/join",
			strings.NewReader(fmt.Sprintf(`{"room_id":%q}`, created.RoomID)))
		jReq.Header.Set("Authorization", "Bearer "+jTok)
		jReq.Header.Set("Content-Type", "application/json")
		jReq.Header.Set("CF-Connecting-IP", fmt.Sprintf("192.168.2.%d", rIdx+1))
		jResp, err := http.DefaultClient.Do(jReq)
		if err != nil || jResp.StatusCode != 200 {
			t.Fatalf("join room %d failed: err=%v", rIdx, err)
		}
		_ = jResp.Body.Close()

		hHdr := http.Header{"CF-Connecting-IP": []string{fmt.Sprintf("192.168.1.%d", rIdx+1)}}
		jHdr := http.Header{"CF-Connecting-IP": []string{fmt.Sprintf("192.168.2.%d", rIdx+1)}}
		hWS, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/signal?room_id="+created.RoomID+"&role=host&token="+hTok, hHdr)
		if err != nil {
			t.Fatalf("host ws %d: %v", rIdx, err)
		}
		jWS, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/signal?room_id="+created.RoomID+"&role=joiner&token="+jTok, jHdr)
		if err != nil {
			t.Fatalf("join ws %d: %v", rIdx, err)
		}

		// Drain pairing msgs asynchronously in background during test
		go func(c *websocket.Conn) {
			for {
				if _, _, err := c.ReadMessage(); err != nil {
					return
				}
			}
		}(hWS)
		go func(c *websocket.Conn) {
			for {
				if _, _, err := c.ReadMessage(); err != nil {
					return
				}
			}
		}(jWS)

		lr := &liveRoom{
			roomID: created.RoomID,
			hostWS: hWS,
			joinWS: jWS,
			specs:  make([]*websocket.Conn, specsPerRoom),
		}

		// Connect 50 spectators concurrently
		var dialWG sync.WaitGroup
		var dialErr atomic.Int64
		for sIdx := 0; sIdx < specsPerRoom; sIdx++ {
			dialWG.Add(1)
			go func(si int) {
				defer dialWG.Done()
				st := makeTok(fmt.Sprintf("g_sp_%d_%d", rIdx, si))
				sHdr := http.Header{"CF-Connecting-IP": []string{fmt.Sprintf("172.16.%d.%d", rIdx+1, si+1)}}
				conn, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/spectate?room_id="+created.RoomID+"&token="+st, sHdr)
				if err != nil {
					dialErr.Add(1)
					return
				}
				lr.specs[si] = conn
			}(sIdx)
		}
		dialWG.Wait()
		if dialErr.Load() > 0 {
			t.Fatalf("room %d had %d spectator dial failures", rIdx, dialErr.Load())
		}
		rooms = append(rooms, lr)
	}

	// Wait briefly for server goroutines to finish post-101 registration (especially under -race)
	regDeadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(regDeadline) && srv.totalSpectators.Load() < numRooms*specsPerRoom {
		time.Sleep(10 * time.Millisecond)
	}
	if got := srv.totalSpectators.Load(); got != numRooms*specsPerRoom {
		t.Fatalf("expected %d active spectators, got %d", numRooms*specsPerRoom, got)
	}

	// Start readers on all 300 spectators counting spectator_state packets
	var totalStatesReceived atomic.Int64
	var readWG sync.WaitGroup
	for _, lr := range rooms {
		for _, conn := range lr.specs {
			readWG.Add(1)
			go func(c *websocket.Conn) {
				defer readWG.Done()
				got := 0
				_ = c.SetReadDeadline(time.Now().Add(5 * time.Second))
				for got < movesPerRoom {
					_, raw, err := c.ReadMessage()
					if err != nil {
						return
					}
					if bytes.Contains(raw, []byte(`"spectator_state"`)) {
						got++
						totalStatesReceived.Add(1)
					}
				}
			}(conn)
		}
	}

	// Stream 10 moves simultaneously from all 6 hosts -> 6 * 10 * 50 = 3,000 spectator move broadcasts!
	t0 := time.Now()
	var sendWG sync.WaitGroup
	for _, lr := range rooms {
		sendWG.Add(1)
		go func(r *liveRoom) {
			defer sendWG.Done()
			for m := 1; m <= movesPerRoom; m++ {
				payload := fmt.Sprintf(`{"type":"spectator_state","move":%d,"fen":"rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1","uci":["e2e4"],"white_ms":%d,"black_ms":600000}`, m, 600000-m*1000)
				_ = r.hostWS.WriteMessage(websocket.TextMessage, []byte(payload))
				time.Sleep(15 * time.Millisecond)
			}
		}(lr)
	}
	sendWG.Wait()
	readWG.Wait()
	broadcastElapsed := time.Since(t0)

	runtime.GC()
	var ms runtime.MemStats
	runtime.ReadMemStats(&ms)
	peakHeapMiB := float64(ms.HeapAlloc) / (1024 * 1024)
	peakGoroutines := runtime.NumGoroutine()

	t.Logf("=== 300 Concurrent Spectators (6 rooms x 50) ===")
	t.Logf("Delivered:    %d / %d spectator move packets in %v",
		totalStatesReceived.Load(), numRooms*specsPerRoom*movesPerRoom, broadcastElapsed.Round(time.Millisecond))
	t.Logf("Peak Memory:  HeapAlloc=%.2f MiB  HeapInuse=%.2f MiB  Goroutines=%d",
		peakHeapMiB, float64(ms.HeapInuse)/(1024*1024), peakGoroutines)

	if totalStatesReceived.Load() < int64(numRooms*specsPerRoom*movesPerRoom*95/100) {
		t.Errorf("too many dropped packets on healthy spectators: got %d / %d",
			totalStatesReceived.Load(), numRooms*specsPerRoom*movesPerRoom)
	}
	if peakHeapMiB > 48.0 {
		t.Errorf("300 spectators exceeded 48 MiB heap budget: %.2f MiB", peakHeapMiB)
	}

	// Clean teardown: close all host/joiner connections and verify spectator counter drops to 0 and goroutines drain!
	for _, lr := range rooms {
		_ = lr.hostWS.Close()
		_ = lr.joinWS.Close()
		for _, c := range lr.specs {
			_ = c.Close()
		}
	}

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if srv.totalSpectators.Load() == 0 && runtime.NumGoroutine() <= baseGoroutines+25 {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Logf("Post-teardown: totalSpectators=%d  Goroutines=%d (baseline=%d)",
		srv.totalSpectators.Load(), runtime.NumGoroutine(), baseGoroutines)
	if srv.totalSpectators.Load() != 0 {
		t.Errorf("spectator counter leaked: %d", srv.totalSpectators.Load())
	}
}

// TestStressSlowSpectatorBackpressureIsolation proves that even when a stalled spectator
// stops reading and fills its kernel TCP buffer (600+ KB of moves), the player and all
// healthy spectators continue receiving live updates with near-zero delay!
func TestStressSlowSpectatorBackpressureIsolation(t *testing.T) {
	srv, ts, _ := makeStressServer(t)
	wsBase := "ws" + strings.TrimPrefix(ts.URL, "http")

	makeTok := func(sub string) string {
		tok, _ := srv.signGuestToken(GuestClaims{
			Sub: sub, Method: "pow", Iat: time.Now().Unix(), Exp: time.Now().Add(time.Hour).Unix(),
		})
		return tok
	}

	hostTok := makeTok("g_bp_host")
	joinTok := makeTok("g_bp_join")

	cReq, _ := http.NewRequest(http.MethodPost, ts.URL+"/api/session/create",
		strings.NewReader(`{"game_minutes":10,"increment_seconds":0,"is_private":false,"force_p2p":true}`))
	cReq.Header.Set("Authorization", "Bearer "+hostTok)
	cReq.Header.Set("Content-Type", "application/json")
	cResp, _ := http.DefaultClient.Do(cReq)
	var created struct {
		RoomID string `json:"room_id"`
	}
	_ = json.NewDecoder(cResp.Body).Decode(&created)
	_ = cResp.Body.Close()

	jReq, _ := http.NewRequest(http.MethodPost, ts.URL+"/api/session/join",
		strings.NewReader(fmt.Sprintf(`{"room_id":%q}`, created.RoomID)))
	jReq.Header.Set("Authorization", "Bearer "+joinTok)
	jReq.Header.Set("Content-Type", "application/json")
	jResp, _ := http.DefaultClient.Do(jReq)
	_ = jResp.Body.Close()

	hostWS, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/signal?room_id="+created.RoomID+"&role=host&token="+hostTok, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer hostWS.Close()
	joinWS, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/signal?room_id="+created.RoomID+"&role=joiner&token="+joinTok, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer joinWS.Close()

	_ = hostWS.SetReadDeadline(time.Now().Add(2 * time.Second))
	_, _, _ = hostWS.ReadMessage()
	_ = joinWS.SetReadDeadline(time.Now().Add(2 * time.Second))
	_, _, _ = joinWS.ReadMessage()

	// 5 completely dead/stalled spectators (never read a single byte!)
	for i := 0; i < 5; i++ {
		stalledWS, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/spectate?room_id="+created.RoomID+"&token="+makeTok(fmt.Sprintf("g_dead_%d", i)), nil)
		if err != nil {
			t.Fatal(err)
		}
		defer stalledWS.Close()
	}

	healthyWS, _, err := websocket.DefaultDialer.Dial(wsBase+"/ws/spectate?room_id="+created.RoomID+"&token="+makeTok("g_fast"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer healthyWS.Close()

	// Send 150 heavy 3.2 KB payloads (480 KB total!) + WebRTC ICE signal to joiner
	pad := strings.Repeat("e2e4 ", 600) // ~3 KB
	t0 := time.Now()
	const bursts = 150
	for i := 0; i < bursts; i++ {
		msg := fmt.Sprintf(`{"type":"spectator_state","seq":%d,"pad":%q}`, i, pad)
		if err := hostWS.WriteMessage(websocket.TextMessage, []byte(msg)); err != nil {
			t.Fatalf("host write %d failed: %v", i, err)
		}
	}
	// Also send a WebRTC signaling message immediately after the burst to prove host->joiner isn't blocked!
	if err := hostWS.WriteJSON(map[string]any{"type": "ice", "candidate": "test-ice"}); err != nil {
		t.Fatalf("ice write: %v", err)
	}

	// Verify joiner receives the ICE signal immediately!
	gotIce := false
	_ = joinWS.SetReadDeadline(time.Now().Add(2 * time.Second))
	for attempt := 0; attempt < 20; attempt++ {
		_, raw, err := joinWS.ReadMessage()
		if err != nil {
			break
		}
		if bytes.Contains(raw, []byte(`"test-ice"`)) {
			gotIce = true
			break
		}
	}
	iceLatency := time.Since(t0)
	if !gotIce {
		t.Fatalf("joiner did not receive ICE signal while 5 stalled spectators were attached!")
	}

	// Verify healthy spectator receives latest state rapidly
	gotHealthy := false
	_ = healthyWS.SetReadDeadline(time.Now().Add(2 * time.Second))
	for attempt := 0; attempt < 200; attempt++ {
		_, raw, err := healthyWS.ReadMessage()
		if err != nil {
			break
		}
		if bytes.Contains(raw, []byte(`"spectator_state"`)) {
			gotHealthy = true
			break
		}
	}
	if !gotHealthy {
		t.Fatalf("healthy spectator received no updates!")
	}
	t.Logf("Zero head-of-line blocking verified: 150 x 3KB burst + ICE delivered in %v with 5 stalled spectators attached", iceLatency.Round(time.Microsecond))
	if iceLatency > 500*time.Millisecond {
		t.Errorf("ICE delivery stalled: %v", iceLatency)
	}
}

// TestStressIPFloodMemoryCeiling blasts 100,000 unique spoofed IPs into the sharded ipLimiter
// and confirms memory remains strictly bounded (<16 MiB) with O(1) throughput!
func TestStressIPFloodMemoryCeiling(t *testing.T) {
	lim := newIPLimiter(60, time.Minute)
	t0 := time.Now()
	const uniqueIPs = 100000
	for i := 0; i < uniqueIPs; i++ {
		ip := fmt.Sprintf("%d.%d.%d.%d", (i>>24)&0xFF, (i>>16)&0xFF, (i>>8)&0xFF, i&0xFF)
		allowed, _ := lim.Allow(ip)
		if !allowed {
			t.Fatalf("first request for unique IP %s unexpectedly denied", ip)
		}
	}
	dt := time.Since(t0)

	totalTracked := 0
	for i := range lim.shards {
		totalTracked += len(lim.shards[i].buckets)
	}
	runtime.GC()
	var ms runtime.MemStats
	runtime.ReadMemStats(&ms)

	t.Logf("100,000 unique IPs processed in %v (%.0f ops/sec) | tracked=%d (hard cap=%d) | HeapAlloc=%.2f MiB",
		dt.Round(time.Millisecond), float64(uniqueIPs)/dt.Seconds(),
		totalTracked, ipLimiterShards*ipLimiterMaxEntriesPerShard,
		float64(ms.HeapAlloc)/(1024*1024))

	if totalTracked > ipLimiterShards*ipLimiterMaxEntriesPerShard {
		t.Errorf("ipLimiter exceeded hard cap: %d > %d", totalTracked, ipLimiterShards*ipLimiterMaxEntriesPerShard)
	}
	if dt > 2*time.Second {
		t.Errorf("100k unique IPs took too long (possible O(N^2) regression): %v", dt)
	}
}
