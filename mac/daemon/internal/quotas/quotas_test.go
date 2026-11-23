package quotas

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestCodexSelectsLatestObservation(t *testing.T) {
	root := t.TempDir()
	old := `{"timestamp":"2026-11-10T01:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":40,"resets_at":1794367189},"secondary":{"used_percent":50}}}}` + "\n"
	latest := `{"timestamp":"2026-11-11T01:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":12,"resets_at":1794367189},"secondary":{"used_percent":34}}}}` + "\n"
	os.WriteFile(filepath.Join(root, "a.jsonl"), []byte(latest), 0600)
	os.WriteFile(filepath.Join(root, "b.jsonl"), []byte(old), 0600)
	q, e := ReadCodexLogs(root)
	if e != nil || !q.Available || q.FiveHour.Remaining != 88 || q.Weekly.Used != 34 {
		t.Fatalf("bad parse: %+v %v", q, e)
	}
	if q.FiveHour.ResetsAt == nil {
		t.Fatal("lost reset")
	}
}
func TestCreditsNoFabricatedWindows(t *testing.T) {
	now := time.Date(2026, 11, 11, 0, 0, 0, 0, time.UTC)
	q := ParseCredits("Remaining AI Credits: AI Credits not enabled", now)
	if q.Available || q.FiveHour != nil || q.Weekly != nil {
		t.Fatal("fabricated provider quotas")
	}
	q = ParseCredits("\x1b[32m5-hour: 80% remaining resets in 2h 30m\x1b[0m\nWeekly: used 25% resets 2026-11-16T00:00:00Z", now)
	if !q.Available || q.FiveHour == nil || q.FiveHour.Used != 20 || q.Weekly == nil || q.Weekly.Remaining != 75 {
		t.Fatalf("bad labeled parse %+v", q)
	}
	if q.FiveHour.ResetsAt == nil || q.FiveHour.ResetsAt.Sub(now) != 150*time.Minute {
		t.Fatal("relative reset incorrect")
	}
}
func TestPersistedTimerIsSeparateFromQuota(t *testing.T) {
	dir := t.TempDir()
	m := New(dir, t.TempDir())
	now := time.Now().UTC()
	expiry := now.Add(5 * time.Hour)
	m.mu.Lock()
	q := m.items["codex"]
	q.StartedAt = &now
	q.ExpiresAt = &expiry
	q.Estimated = true
	m.items["codex"] = q
	m.persistLocked()
	m.mu.Unlock()
	m = New(dir, t.TempDir())
	q = m.Snapshot()[0]
	if q.Available || !q.Estimated || q.ExpiresAt == nil || !q.ExpiresAt.Equal(expiry) {
		t.Fatal("timer persistence/fidelity failure")
	}
}

// Only fake runners are used: no model prompt is submitted by these tests.
func TestStartRunsOnceAndDoesNotInventQuota(t *testing.T) {
	for _, success := range []bool{true, false} {
		m := New(t.TempDir(), t.TempDir())
		entered := make(chan struct{})
		release := make(chan struct{})
		finished := make(chan struct{}, 4)
		m.runTurn = func(ctx context.Context, p string) error {
			close(entered)
			<-release
			if !success {
				return errors.New("fixture failure")
			}
			return nil
		}
		m.refreshAfterTrigger = func(context.Context, bool) {}
		m.Notify = func() {
			select {
			case finished <- struct{}{}:
			default:
			}
		}
		if e := m.Start(context.Background(), "codex"); e != nil {
			t.Fatal(e)
		}
		<-entered
		if e := m.Start(context.Background(), "codex"); e == nil {
			t.Fatal("duplicate concurrent start accepted")
		}
		if !m.Snapshot()[0].Triggering {
			t.Fatal("start status missing")
		}
		close(release)
		deadline := time.After(time.Second)
		for m.Snapshot()[0].Triggering {
			select {
			case <-finished:
			case <-deadline:
				t.Fatal("trigger did not finish")
			}
		}
		q := m.Snapshot()[0]
		if q.Available {
			t.Fatal("local timer fabricated provider allowance")
		}
		if success {
			if q.StartedAt == nil || q.ExpiresAt == nil || !q.Estimated {
				t.Fatal("successful trigger missing estimated countdown")
			}
		} else if q.StartedAt != nil || q.TriggerError == "" {
			t.Fatal("failed trigger started a countdown")
		}
	}
}

func TestEarlierRefreshCannotReleaseANewerTrigger(t *testing.T) {
	m := New(t.TempDir(), t.TempDir())
	var turns, refreshes atomic.Int32
	var oldRefreshReturned atomic.Bool
	oldRefreshEntered := make(chan struct{})
	releaseOldRefresh := make(chan struct{})
	newTurnEntered := make(chan struct{})
	releaseNewTurn := make(chan struct{})
	oldFinished := make(chan struct{})
	newFinished := make(chan struct{})
	var oldRelease, finishedOnce, refreshedOnce sync.Once
	m.runTurn = func(context.Context, string) error {
		if turns.Add(1) == 2 {
			close(newTurnEntered)
			<-releaseNewTurn
		}
		return nil
	}
	m.refreshAfterTrigger = func(context.Context, bool) {
		if refreshes.Add(1) == 1 {
			close(oldRefreshEntered)
			<-releaseOldRefresh
			oldRefreshReturned.Store(true)
		} else {
			refreshedOnce.Do(func() { close(newFinished) })
		}
	}
	m.Notify = func() {
		if oldRefreshReturned.Load() && turns.Load() == 2 {
			finishedOnce.Do(func() { close(oldFinished) })
		}
	}
	wait := func(c <-chan struct{}) {
		t.Helper()
		select {
		case <-c:
		case <-time.After(time.Second):
			t.Fatal("fixture did not reach lifecycle checkpoint")
		}
	}
	t.Cleanup(func() {
		oldRelease.Do(func() { close(releaseOldRefresh) })
		close(releaseNewTurn)
		select {
		case <-newFinished:
		case <-time.After(time.Second):
		}
	})
	if e := m.Start(context.Background(), "codex"); e != nil {
		t.Fatal(e)
	}
	wait(oldRefreshEntered)
	if e := m.Start(context.Background(), "codex"); e != nil {
		t.Fatal(e)
	}
	wait(newTurnEntered)
	oldRelease.Do(func() { close(releaseOldRefresh) })
	wait(oldFinished)
	if e := m.Start(context.Background(), "codex"); e == nil {
		t.Fatal("earlier refresh released the newer trigger's concurrency guard")
	}
}
