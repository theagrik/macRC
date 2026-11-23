package api

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/gorilla/websocket"
	"io"
	"macrc/internal/auth"
	"macrc/internal/ipc"
	"macrc/internal/processes"
	"macrc/internal/quotas"
	"macrc/internal/sys"
	"math/big"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

type pairing struct {
	ID, Code, Name, OS, Status, Commitment string
	Expires                                time.Time
}
type Server struct {
	Fingerprint string // SHA-256 of the certificate actually served by this host.
	Store       *auth.Store
	replays     replays
	Bridge      ipc.Bridge
	Quotas      *quotas.Manager
	Context     context.Context
	mu          sync.RWMutex
	pending     map[string]*pairing
	attempts    map[string]time.Time
	cached      map[string]any
	lastActive  time.Time
	events      map[chan struct{}]bool
}

func New(ctx context.Context, a *auth.Store, b ipc.Bridge, q *quotas.Manager) *Server {
	s := &Server{Store: a, Bridge: b, Quotas: q, Context: ctx, pending: map[string]*pairing{}, attempts: map[string]time.Time{}, events: map[chan struct{}]bool{}, cached: map[string]any{"system": map[string]any{}, "hardware": map[string]any{"status": "unknown"}}}
	q.Notify = s.broadcast
	return s
}
func reply(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(v)
}
func fail(w http.ResponseWriter, code int, e error) {
	reply(w, code, map[string]string{"error": e.Error()})
}
func decode(r *http.Request, v any) error {
	d := json.NewDecoder(r.Body)
	if d.Decode(v) != nil {
		return errors.New("invalid JSON body")
	}
	if d.Decode(new(any)) != io.EOF {
		return errors.New("trailing JSON")
	}
	return nil
}
func token(r *http.Request) string {
	v := r.Header.Get("Authorization")
	if !strings.HasPrefix(v, "Bearer ") {
		return ""
	}
	return strings.TrimPrefix(v, "Bearer ")
}
func (s *Server) Handler() http.Handler {
	m := http.NewServeMux()
	m.HandleFunc("GET /health", func(w http.ResponseWriter, r *http.Request) { reply(w, 200, map[string]bool{"ok": true}) })
	m.HandleFunc("POST /api/v1/pair", s.pair)
	m.HandleFunc("GET /api/v1/pair/{id}", s.poll)
	m.HandleFunc("POST /api/v1/pair/{id}/verify", s.verifyPairing)
	m.Handle("/api/v1/", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !s.Store.Valid(token(r)) {
			fail(w, 401, errors.New("invalid or revoked credential"))
			return
		}
		s.mu.Lock()
		s.lastActive = time.Now()
		s.mu.Unlock()
		s.withReplay(w, r, s.route)
	}))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		r.Body = http.MaxBytesReader(w, r.Body, 65536)
		m.ServeHTTP(w, r)
	})
}
func (s *Server) pair(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Name       string `json:"name"`
		OS         string `json:"os"`
		Identifier string `json:"identifier"`
		Commitment string `json:"commitment"`
	}
	if e := decode(r, &b); e != nil {
		fail(w, 400, e)
		return
	}
	if len(b.Name) < 1 || len(b.Name) > 100 || len(b.OS) > 32 || len(b.Identifier) < 8 || len(b.Identifier) > 128 {
		fail(w, 400, errors.New("invalid identity"))
		return
	}
	if b.Commitment != "" && (!validPairingHex(b.Commitment) || !validPairingHex(s.Fingerprint)) {
		fail(w, 400, errors.New("invalid automatic pairing commitment"))
		return
	}
	host, _, _ := net.SplitHostPort(r.RemoteAddr)
	s.mu.Lock()
	now := time.Now()
	for id, p := range s.pending {
		if now.After(p.Expires) {
			delete(s.pending, id)
		}
	}
	for ip, t := range s.attempts {
		if now.Sub(t) > time.Minute {
			delete(s.attempts, ip)
		}
	}
	if len(s.pending) >= 4 || len(s.attempts) > 1024 || now.Sub(s.attempts[host]) < 10*time.Second {
		s.mu.Unlock()
		fail(w, 429, errors.New("pairing busy; retry later"))
		return
	}
	s.attempts[host] = now
	p := &pairing{ID: auth.Secret(), Name: b.Name, OS: b.OS, Status: "committed", Commitment: b.Commitment, Expires: now.Add(120 * time.Second)}
	response := map[string]string{"id": p.ID, "status": p.Status}
	if b.Commitment == "" { // Preserve the strictly pinned legacy client flow.
		n, e := rand.Int(rand.Reader, big.NewInt(1000000))
		if e != nil {
			s.mu.Unlock()
			fail(w, 500, e)
			return
		}
		p.Code = fmt.Sprintf("%06d", n)
		p.Status = "pending"
		response["code"], response["status"] = p.Code, p.Status
	}
	s.pending[p.ID] = p
	s.mu.Unlock()
	reply(w, 202, response)
	if b.Commitment == "" {
		go s.authorizePairing(p)
	}
}

func validPairingHex(value string) bool {
	b, err := hex.DecodeString(value)
	return err == nil && len(b) == 32 && value == strings.ToLower(value)
}

func pairingCode(fingerprint, id, nonce string) string {
	sum := sha256.Sum256([]byte("macrc-pair-v1:" + fingerprint + ":" + id + ":" + nonce))
	return fmt.Sprintf("%06d", binary.BigEndian.Uint32(sum[:4])%1000000)
}

func (s *Server) verifyPairing(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Nonce string `json:"nonce"`
	}
	if decode(r, &b) != nil || !validPairingHex(b.Nonce) {
		fail(w, 400, errors.New("invalid pairing nonce"))
		return
	}
	sum := sha256.Sum256([]byte(b.Nonce))
	s.mu.Lock()
	p := s.pending[r.PathValue("id")]
	if p == nil || time.Now().After(p.Expires) {
		s.mu.Unlock()
		fail(w, 404, errors.New("pair request expired"))
		return
	}
	if subtle.ConstantTimeCompare([]byte(p.Commitment), []byte(hex.EncodeToString(sum[:]))) != 1 {
		s.mu.Unlock()
		fail(w, 403, errors.New("pairing commitment does not match"))
		return
	}
	start := p.Status == "committed"
	if start {
		p.Code = pairingCode(s.Fingerprint, p.ID, b.Nonce)
		p.Status = "pending"
	}
	s.mu.Unlock()
	if start {
		go s.authorizePairing(p)
	}
	reply(w, 202, map[string]string{"status": "pending"})
}

func (s *Server) authorizePairing(p *pairing) {
	ctx, cancel := context.WithDeadline(s.Context, p.Expires)
	defer cancel()
	v, e := s.Bridge.Call(ctx, map[string]any{"type": "pair", "name": p.Name, "os": p.OS, "code": p.Code})
	s.mu.Lock()
	defer s.mu.Unlock()
	if time.Now().After(p.Expires) {
		delete(s.pending, p.ID)
		return
	}
	if e != nil || v["approved"] != true {
		p.Status = "denied"
	} else {
		p.Status = "approved"
	}
}

func (s *Server) poll(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	defer s.mu.Unlock()
	id := r.PathValue("id")
	p := s.pending[id]
	if p == nil || time.Now().After(p.Expires) {
		delete(s.pending, id)
		fail(w, 404, errors.New("pair request expired"))
		return
	}
	switch p.Status {
	case "committed", "pending":
		reply(w, 202, map[string]string{"status": p.Status})
	case "denied":
		delete(s.pending, id)
		fail(w, 403, errors.New("pairing declined"))
	case "approved":
		d, token, err := s.Store.Issue(p.Name, "device")
		if err != nil {
			fail(w, 500, errors.New("could not save pairing credential"))
			return
		}
		delete(s.pending, id)
		reply(w, 200, map[string]any{"token": token, "device_id": d.ID, "network": sys.Interfaces()})
	}
}
func (s *Server) call(ctx context.Context, c map[string]any) (map[string]any, error) {
	if e := Validate(c); e != nil {
		return nil, e
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	return s.Bridge.Call(ctx, c)
}
func (s *Server) route(w http.ResponseWriter, r *http.Request) {
	p := strings.TrimPrefix(r.URL.Path, "/api/v1/")
	switch {
	case p == "state" && r.Method == "GET":
		reply(w, 200, s.State())
	case p == "quotas" && r.Method == "GET":
		reply(w, 200, s.Quotas.Snapshot())
	case p == "quotas/refresh" && r.Method == "POST":
		go s.Quotas.Refresh(s.Context, true)
		reply(w, 202, map[string]string{"status": "refreshing"})
	case strings.HasPrefix(p, "quotas/") && strings.HasSuffix(p, "/start") && r.Method == "POST":
		v := strings.TrimSuffix(strings.TrimPrefix(p, "quotas/"), "/start")
		if e := s.Quotas.Start(s.Context, v); e != nil {
			fail(w, 409, e)
			return
		}
		reply(w, 202, map[string]string{"status": "starting"})
	case p == "processes" && r.Method == "GET":
		ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
		defer cancel()
		v, e := processes.List(ctx, r.URL.Query().Get("sort"), r.URL.Query().Get("search"))
		if e != nil {
			fail(w, 503, e)
			return
		}
		reply(w, 200, v)
	case strings.HasPrefix(p, "processes/") && strings.HasSuffix(p, "/kill") && r.Method == "POST":
		pid, e := strconv.Atoi(strings.TrimSuffix(strings.TrimPrefix(p, "processes/"), "/kill"))
		var b struct {
			Force bool `json:"force"`
		}
		if e != nil || decode(r, &b) != nil {
			fail(w, 400, errors.New("invalid process request"))
			return
		}
		if e = processes.Kill(r.Context(), pid, b.Force); e != nil {
			fail(w, 403, e)
			return
		}
		reply(w, 200, map[string]bool{"ok": true})
	case p == "clipboard" && (r.Method == "GET" || r.Method == "POST"):
		c := map[string]any{"type": "clipboard_get"}
		if r.Method == "POST" {
			var b struct {
				Text string `json:"text"`
			}
			if decode(r, &b) != nil || len(b.Text) > 32768 {
				fail(w, 400, errors.New("invalid clipboard text"))
				return
			}
			c = map[string]any{"type": "clipboard_set", "text": b.Text}
		}
		ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
		defer cancel()
		v, e := s.Bridge.Call(ctx, c)
		if e != nil {
			fail(w, 503, e)
			return
		}
		reply(w, 200, v)
	case p == "command" && r.Method == "POST":
		var c map[string]any
		if e := decode(r, &c); e != nil {
			fail(w, 400, e)
			return
		}
		v, e := s.call(r.Context(), c)
		if e != nil {
			fail(w, 422, e)
			return
		}
		reply(w, 200, map[string]any{"ok": true, "data": v})
	case p == "ws" && r.Method == "GET":
		s.websocket(w, r)
	default:
		fail(w, 404, errors.New("route not found"))
	}
}
func (s *Server) State() map[string]any {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return map[string]any{"system": s.cached["system"], "hardware": s.cached["hardware"], "quotas": s.Quotas.Snapshot()}
}
func (s *Server) Run() {
	go func() {
		tick := time.NewTicker(2 * time.Second)
		defer tick.Stop()
		for {
			system, hardware := s.collectState(sys.Snapshot, 1500*time.Millisecond)
			s.mu.Lock()
			s.cached = map[string]any{"system": system, "hardware": hardware}
			active := time.Since(s.lastActive) < 2*time.Minute
			s.mu.Unlock()
			if active {
				go s.Quotas.Refresh(s.Context, false)
			}
			select {
			case <-s.Context.Done():
				return
			case <-tick.C:
			}
		}
	}()
}

// System metrics launch bounded helper processes. Their budget must not consume
// the hardware bridge's budget and temporarily disable otherwise usable controls.
func (s *Server) collectState(snapshot func(context.Context) map[string]any, budget time.Duration) (map[string]any, map[string]any) {
	ctx, cancel := context.WithTimeout(s.Context, budget)
	system := snapshot(ctx)
	cancel()
	ctx, cancel = context.WithTimeout(s.Context, budget)
	hardware, err := s.Bridge.Call(ctx, map[string]any{"type": "state"})
	cancel()
	if err != nil {
		hardware = map[string]any{"status": "unknown", "error": err.Error()}
	}
	if system != nil {
		for _, key := range []string{"thermal", "soc_temperature_celsius"} {
			if value, ok := hardware[key]; ok {
				system[key] = value
			}
		}
	}
	return system, hardware
}
func (s *Server) broadcast() {
	s.mu.RLock()
	defer s.mu.RUnlock()
	for c := range s.events {
		select {
		case c <- struct{}{}:
		default:
		}
	}
}
func (s *Server) websocket(w http.ResponseWriter, r *http.Request) {
	up := websocket.Upgrader{ReadBufferSize: 4096, WriteBufferSize: 4096, CheckOrigin: func(r *http.Request) bool { return r.Header.Get("Origin") == "" }}
	c, e := up.Upgrade(w, r, nil)
	if e != nil {
		return
	}
	defer c.Close()
	c.SetReadLimit(65536)
	c.SetReadDeadline(time.Now().Add(20 * time.Second))
	c.SetPongHandler(func(string) error { c.SetReadDeadline(time.Now().Add(20 * time.Second)); return nil })
	events := make(chan struct{}, 1)
	s.mu.Lock()
	s.events[events] = true
	s.mu.Unlock()
	defer func() { s.mu.Lock(); delete(s.events, events); s.mu.Unlock() }()
	responses := make(chan map[string]any, 16)
	done := make(chan struct{})
	defer close(done)
	go func() {
		defer c.Close()
		for {
			var cmd map[string]any
			if c.ReadJSON(&cmd) != nil {
				return
			}
			if !s.Store.Valid(token(r)) {
				return
			}
			if cmd["type"] == "ping" {
				select {
				case responses <- map[string]any{"type": "pong", "id": cmd["id"]}:
				case <-done:
					return
				}
				continue
			}
			v, e := s.call(r.Context(), cmd)
			resp := map[string]any{"type": "ack", "id": cmd["id"], "ok": true, "data": v}
			if e != nil {
				resp = map[string]any{"type": "error", "id": cmd["id"], "error": e.Error()}
			}
			select {
			case responses <- resp:
			case <-done:
				return
			}
		}
	}()
	tick := time.NewTicker(2 * time.Second)
	defer tick.Stop()
	ping := time.NewTicker(15 * time.Second)
	defer ping.Stop()
	write := func(v any) bool {
		c.SetWriteDeadline(time.Now().Add(1500 * time.Millisecond))
		return c.WriteJSON(v) == nil
	}
	if !write(map[string]any{"type": "state", "data": s.State()}) {
		return
	}
	for {
		select {
		case <-s.Context.Done():
			return
		case resp := <-responses:
			if !write(resp) {
				return
			}
		case <-events:
			if !write(map[string]any{"type": "quotas", "data": s.Quotas.Snapshot()}) {
				return
			}
		case <-tick.C:
			if !s.Store.Valid(token(r)) {
				return
			}
			s.mu.Lock()
			s.lastActive = time.Now()
			s.mu.Unlock()
			if !write(map[string]any{"type": "state", "data": s.State()}) {
				return
			}
		case <-ping.C:
			c.SetReadDeadline(time.Now().Add(1500 * time.Millisecond))
			if c.WriteControl(websocket.PingMessage, nil, time.Now().Add(1500*time.Millisecond)) != nil {
				return
			}
		}
	}
}
