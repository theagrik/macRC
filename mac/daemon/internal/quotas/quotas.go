package quotas

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/creack/pty"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

type Window struct {
	Used           float64    `json:"used_percent"`
	Remaining      float64    `json:"remaining_percent"`
	ResetsAt       *time.Time `json:"resets_at"`
	ResetEstimated bool       `json:"reset_estimated,omitempty"`
}
type QuotaGroup struct {
	Name     string  `json:"name"`
	FiveHour *Window `json:"five_hour"`
	Weekly   *Window `json:"weekly"`
}
type Quota struct {
	Provider     string       `json:"provider"`
	Available    bool         `json:"available"`
	Source       string       `json:"source"`
	Error        string       `json:"error,omitempty"`
	UpdatedAt    time.Time    `json:"updated_at"`
	FiveHour     *Window      `json:"five_hour"`
	Weekly       *Window      `json:"weekly"`
	Groups       []QuotaGroup `json:"groups,omitempty"`
	StartedAt    *time.Time   `json:"started_at,omitempty"`
	ExpiresAt    *time.Time   `json:"expires_at,omitempty"`
	Estimated    bool         `json:"estimated"`
	Triggering   bool         `json:"triggering"`
	TriggerError string       `json:"trigger_error,omitempty"`
}
type Manager struct {
	mu          sync.RWMutex
	items       map[string]Quota
	running     map[string]bool
	dir, home   string
	lastRefresh time.Time
	refreshing  bool
	Notify      func()
	// Set before starting refreshes. An empty value uses the private scratch directory.
	AntigravityDirectory string
	runTurn              func(context.Context, string) error
	refreshAfterTrigger  func(context.Context, bool)
}

func New(dir, home string) *Manager {
	m := &Manager{dir: dir, home: home, items: map[string]Quota{}, running: map[string]bool{}}
	b, _ := os.ReadFile(filepath.Join(dir, "quota_timers.json"))
	var saved map[string]Quota
	if json.Unmarshal(b, &saved) == nil && saved != nil {
		m.items = saved
	}
	for _, p := range []string{"codex", "antigravity"} {
		q := m.items[p]
		q.Provider = p
		q.Triggering = false
		m.items[p] = q
	}
	m.runTurn = runMinimalTurn
	m.refreshAfterTrigger = m.Refresh
	return m
}
func (m *Manager) Snapshot() []Quota {
	m.mu.RLock()
	defer m.mu.RUnlock()
	return []Quota{m.items["codex"], m.items["antigravity"]}
}
func (m *Manager) publish() {
	if m.Notify != nil {
		m.Notify()
	}
}
func (m *Manager) store(q Quota) {
	m.mu.Lock()
	old := m.items[q.Provider]
	q.StartedAt = old.StartedAt
	q.ExpiresAt = old.ExpiresAt
	q.Estimated = old.Estimated
	q.Triggering = old.Triggering
	q.TriggerError = old.TriggerError
	if q.FiveHour != nil && q.FiveHour.ResetsAt != nil {
		q.ExpiresAt = q.FiveHour.ResetsAt
		q.Estimated = q.FiveHour.ResetEstimated
	}
	m.items[q.Provider] = q
	m.persistLocked()
	m.mu.Unlock()
}
func (m *Manager) persistLocked() {
	b, _ := json.Marshal(m.items)
	p := filepath.Join(m.dir, "quota_timers.json")
	if os.WriteFile(p+".tmp", b, 0600) == nil {
		os.Rename(p+".tmp", p)
	}
}
func (m *Manager) Refresh(ctx context.Context, force bool) {
	m.mu.Lock()
	if m.refreshing || (!force && time.Since(m.lastRefresh) < 10*time.Minute) {
		m.mu.Unlock()
		return
	}
	m.refreshing = true
	m.mu.Unlock()
	defer func() { m.mu.Lock(); m.refreshing = false; m.lastRefresh = time.Now(); m.mu.Unlock(); m.publish() }()
	cctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	q, e := readCodexRPC(cctx)
	cancel()
	if e != nil {
		q, e = ReadCodexLogs(filepath.Join(m.home, ".codex", "sessions"))
	}
	q.Provider = "codex"
	if e != nil {
		q.Error = e.Error()
	}
	m.store(q)
	q = Quota{Provider: "antigravity", UpdatedAt: time.Now().UTC(), Source: "pty /usage"}
	b, e := os.ReadFile(filepath.Join(m.dir, "antigravity-quota.json"))
	if e == nil {
		if e = json.Unmarshal(b, &q); e == nil {
			q.Provider = "antigravity"
			q.Source = "local export"
			q.Available = q.FiveHour != nil || q.Weekly != nil
		}
	} else {
		cached := Quota{}
		if m.AntigravityDirectory == "" {
			cached, _ = ReadManagerCache(filepath.Join(m.home, ".antigravity_tools"), time.Now().UTC())
		}
		if cached.Available {
			q, e = cached, nil
		} else {
			actx, stop := context.WithTimeout(ctx, 20*time.Second)
			directory := m.AntigravityDirectory
			if directory == "" {
				directory = filepath.Join(m.dir, "quota-scratch")
			}
			b, e = usage(actx, directory)
			stop()
			if e == nil {
				q = ParseUsage(string(b), time.Now().UTC())
				q.Provider = "antigravity"
			}
		}
	}
	if e != nil {
		q.Error = "Antigravity status unavailable: " + e.Error()
	}
	m.store(q)
}
func limitWindow(raw map[string]any) *Window {
	if raw == nil {
		return nil
	}
	n, ok := raw["used_percent"].(float64)
	if !ok {
		n, ok = raw["usedPercent"].(float64)
	}
	if !ok || n < 0 || n > 100 {
		return nil
	}
	w := &Window{Used: n, Remaining: 100 - n}
	t, ok := raw["resets_at"].(float64)
	if !ok {
		t, ok = raw["resetsAt"].(float64)
	}
	if ok && t > 0 {
		v := time.Unix(int64(t), 0).UTC()
		w.ResetsAt = &v
	}
	return w
}
func obj(v any) map[string]any { m, _ := v.(map[string]any); return m }
func parseLimits(v map[string]any) Quota {
	window := func(raw map[string]any, minutes float64) *Window {
		if n, ok := raw["window_minutes"].(float64); ok && n != minutes {
			return nil
		}
		if n, ok := raw["windowDurationMins"].(float64); ok && n != minutes {
			return nil
		}
		return limitWindow(raw)
	}
	five, week := window(obj(v["primary"]), 300), window(obj(v["secondary"]), 10080)
	return Quota{Available: five != nil || week != nil, FiveHour: five, Weekly: week}
}
func ReadCodexLogs(root string) (Quota, error) {
	type file struct {
		p string
		t time.Time
	}
	fs := []file{}
	filepath.WalkDir(root, func(p string, d os.DirEntry, e error) error {
		if e != nil {
			return nil
		}
		if !d.IsDir() && strings.HasSuffix(p, ".jsonl") {
			i, e := d.Info()
			if e == nil {
				fs = append(fs, file{p, i.ModTime()})
			}
		}
		return nil
	})
	sort.Slice(fs, func(i, j int) bool { return fs[i].t.After(fs[j].t) })
	if len(fs) > 40 {
		fs = fs[:40]
	}
	var best Quota
	var bestAt time.Time
	for _, f := range fs {
		fd, e := os.Open(f.p)
		if e != nil {
			continue
		}
		st, _ := fd.Stat()
		if st.Size() > 4<<20 {
			fd.Seek(st.Size()-(4<<20), io.SeekStart)
		}
		sc := bufio.NewScanner(fd)
		sc.Buffer(make([]byte, 4096), 1024*1024)
		for sc.Scan() {
			var v map[string]any
			if json.Unmarshal(sc.Bytes(), &v) != nil || v["type"] != "event_msg" {
				continue
			}
			p := obj(v["payload"])
			if p["type"] != "token_count" {
				continue
			}
			limits := obj(p["rate_limits"])
			if limits == nil {
				continue
			}
			at, _ := time.Parse(time.RFC3339Nano, fmt.Sprint(v["timestamp"]))
			if at.IsZero() {
				at = f.t
			}
			if at.After(bestAt) {
				best = parseLimits(limits)
				bestAt = at
				best.UpdatedAt = at
				best.Source = "Codex local session cache"
			}
		}
		fd.Close()
	}
	best.Available = best.FiveHour != nil || best.Weekly != nil
	if !best.Available {
		return best, errors.New("no structured Codex quota observations found")
	}
	return best, nil
}
func readCodexRPC(ctx context.Context) (Quota, error) {
	cmd := exec.CommandContext(ctx, "codex", "app-server")
	configureCLI(cmd)
	in, e := cmd.StdinPipe()
	if e != nil {
		return Quota{}, e
	}
	out, e := cmd.StdoutPipe()
	if e != nil {
		return Quota{}, e
	}
	cmd.Stderr = io.Discard
	if e = cmd.Start(); e != nil {
		return Quota{}, e
	}
	defer func() { in.Close(); syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL); cmd.Wait() }()
	enc := json.NewEncoder(in)
	enc.Encode(map[string]any{"id": 1, "method": "initialize", "params": map[string]any{"clientInfo": map[string]string{"name": "macrc", "version": "0.1.0"}}})
	sc := bufio.NewScanner(out)
	sc.Buffer(make([]byte, 4096), 1<<20)
	for sc.Scan() {
		var v map[string]any
		if json.Unmarshal(sc.Bytes(), &v) != nil {
			continue
		}
		id, _ := v["id"].(float64)
		if id == 1 {
			if v["error"] != nil {
				return Quota{}, errors.New("Codex initialization failed")
			}
			enc.Encode(map[string]any{"method": "initialized"})
			enc.Encode(map[string]any{"id": 2, "method": "account/rateLimits/read"})
		}
		if id == 2 {
			r := obj(v["result"])
			q := parseLimits(obj(r["rateLimits"]))
			q.Available = q.FiveHour != nil || q.Weekly != nil
			if !q.Available {
				return q, errors.New("Codex did not return quota windows")
			}
			q.Source = "Codex app-server"
			q.UpdatedAt = time.Now().UTC()
			return q, nil
		}
	}
	return Quota{}, errors.New("Codex rate-limit read unavailable")
}

var ansi = regexp.MustCompile("\x1b(?:\\[[0-?]*[ -/]*[@-~]|\\][^\x07]*(?:\x07|\x1b\\\\))")
var label = regexp.MustCompile(`(?i)(5[- ]?h(?:our)?|five[- ]?hour|weekly|week|7[- ]?day)`)
var percent = regexp.MustCompile(`(?i)(\d+(?:\.\d+)?)\s*%\s*(remaining|used)|(?:remaining|used)\s*:?\s*(\d+(?:\.\d+)?)\s*%`)
var reset = regexp.MustCompile(`\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:Z|[+-]\d{2}:\d{2})`)
var relative = regexp.MustCompile(`(?i)resets?\s+in\s+(?:(\d+)h\s*)?(?:(\d+)m)?`)

func ParseCredits(s string, now time.Time) Quota {
	q := Quota{Provider: "antigravity", Source: "pty /credits", UpdatedAt: now}
	s = ansi.ReplaceAllString(s, "")
	s = strings.ReplaceAll(s, "\r", "\n")
	for _, line := range strings.Split(s, "\n") {
		l := label.FindString(line)
		p := percent.FindStringSubmatch(line)
		if l == "" || len(p) == 0 {
			continue
		}
		v := p[1]
		kind := p[2]
		if v == "" {
			v = p[3]
			if strings.Contains(strings.ToLower(p[0]), "remaining") {
				kind = "remaining"
			} else {
				kind = "used"
			}
		}
		n, _ := strconv.ParseFloat(v, 64)
		if n > 100 {
			continue
		}
		if strings.EqualFold(kind, "remaining") {
			n = 100 - n
		}
		w := &Window{Used: n, Remaining: 100 - n}
		if t, e := time.Parse(time.RFC3339, reset.FindString(line)); e == nil {
			w.ResetsAt = &t
		} else if m := relative.FindStringSubmatch(line); len(m) > 0 && (m[1] != "" || m[2] != "") {
			h, _ := strconv.Atoi(m[1])
			mns, _ := strconv.Atoi(m[2])
			t := now.Add(time.Duration(h*60+mns) * time.Minute)
			w.ResetsAt = &t
			w.ResetEstimated = true
		}
		if strings.Contains(strings.ToLower(l), "week") || strings.HasPrefix(l, "7") {
			q.Weekly = w
		} else {
			q.FiveHour = w
		}
	}
	q.Available = q.FiveHour != nil || q.Weekly != nil
	if !q.Available {
		q.Error = "Provider did not expose five-hour or weekly quota values"
	}
	return q
}
func usage(ctx context.Context, directory string) ([]byte, error) {
	if e := os.MkdirAll(directory, 0700); e != nil {
		return nil, e
	}
	cmd := exec.CommandContext(ctx, "agy", "--sandbox", "--mode", "plan")
	cmd.Dir = directory
	// A full viewport avoids scrolling, truncated labels and mixing model groups.
	terminal, e := pty.StartWithSize(cmd, &pty.Winsize{Rows: 80, Cols: 160})
	if e != nil {
		return nil, e
	}
	done := make(chan struct{})
	defer close(done)
	var cleanupOnce sync.Once
	cleanup := func() { cleanupOnce.Do(func() { syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL); terminal.Close() }) }
	defer func() { cleanup(); cmd.Wait() }()
	go func() {
		select {
		case <-ctx.Done():
			cleanup()
		case <-done:
		}
	}()
	var output bytes.Buffer
	buffer := make([]byte, 4096)
	sent := false
	for output.Len() < 256<<10 {
		n, readError := terminal.Read(buffer)
		if n > 0 {
			output.Write(buffer[:n])
		}
		clean := ansi.ReplaceAllString(output.String(), "")
		lower := strings.ToLower(clean)
		// Never accept a workspace trust or sign-in prompt on behalf of the user.
		if strings.Contains(lower, "do you trust") || strings.Contains(lower, "trust this folder") {
			return nil, errors.New("open agy in the selected quota folder and authorize it locally; macRC does not grant trust")
		}
		if !sent && (strings.Contains(clean, "? for shortcuts") || strings.Contains(clean, "Plan mode:")) {
			terminal.Write([]byte("/usage\r"))
			sent = true
		}
		if sent && strings.Contains(lower, "models & quota") && strings.Contains(lower, "weekly limit remaining") && strings.Contains(lower, "tier.") && strings.Contains(lower, "esc close") {
			return output.Bytes(), nil
		}
		if readError != nil {
			break
		}
	}
	if !sent {
		return nil, errors.New("Antigravity terminal did not become ready; check sign-in locally")
	}
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	return nil, errors.New("Antigravity /usage screen did not finish loading")
}

// Start performs a real model turn, only after an authenticated explicit request.
func (m *Manager) Start(ctx context.Context, provider string) error {
	if provider != "codex" && provider != "antigravity" {
		return errors.New("unknown provider")
	}
	m.mu.Lock()
	if m.running[provider] {
		m.mu.Unlock()
		return errors.New("provider trigger already running")
	}
	m.running[provider] = true
	starting := m.items[provider]
	starting.Triggering = true
	starting.TriggerError = ""
	m.items[provider] = starting
	m.mu.Unlock()
	m.publish()
	go func() {
		// Refresh may outlive this turn and overlap a newer trigger. Only the
		// turn-completion critical section below owns its running flag.
		defer m.publish()
		cctx, cancel := context.WithTimeout(ctx, 60*time.Second)
		defer cancel()
		e := m.runTurn(cctx, provider)
		m.mu.Lock()
		q := m.items[provider]
		if e != nil {
			q.TriggerError = "Trigger failed; check local CLI sign-in (" + e.Error() + ")"
		} else {
			now := time.Now().UTC()
			expiry := now.Add(5 * time.Hour)
			q.StartedAt = &now
			q.ExpiresAt = &expiry
			q.Estimated = true
			q.Error = ""
			if q.FiveHour != nil && q.FiveHour.ResetsAt != nil && q.FiveHour.ResetsAt.After(now) {
				q.ExpiresAt = q.FiveHour.ResetsAt
				q.Estimated = q.FiveHour.ResetEstimated
			}
		}
		q.Triggering = false
		m.running[provider] = false
		m.items[provider] = q
		m.persistLocked()
		m.mu.Unlock()
		m.publish()
		if e == nil {
			m.refreshAfterTrigger(cctx, true)
		}
	}()
	return nil
}

func runMinimalTurn(ctx context.Context, provider string) error {
	var cmd *exec.Cmd
	if provider == "codex" {
		cmd = exec.CommandContext(ctx, "codex", "exec", "--ignore-user-config", "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only", "Reply exactly OK. Do not use tools.")
	} else {
		cmd = exec.CommandContext(ctx, "agy", "--sandbox", "--mode", "plan", "--print", "Reply exactly OK. Do not use tools.", "--print-timeout", "45s", "--output-format", "json")
	}
	configureCLI(cmd)
	directory, e := os.MkdirTemp("", "macrc-trigger-")
	if e != nil {
		return e
	}
	defer os.RemoveAll(directory)
	cmd.Dir = directory
	cmd.Stdin = nil
	cmd.Stdout = io.Discard
	cmd.Stderr = io.Discard
	return cmd.Run()
}

// Codex's Node launcher spawns a native child. Bound the entire private process
// group so a timeout cannot leave the child holding stdout or a refresh lock.
func configureCLI(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.WaitDelay = time.Second
	cmd.Cancel = func() error {
		e := syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
		if e == syscall.ESRCH {
			return os.ErrProcessDone
		}
		return e
	}
}
