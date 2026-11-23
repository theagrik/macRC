package main

import (
	"context"
	"sync/atomic"
	"testing"
	"time"
)

func TestOwningMenuExitStopsDaemonContext(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	var parent atomic.Int64
	parent.Store(100)
	go monitorParent(ctx, 100, func() int { return int(parent.Load()) }, cancel, time.Millisecond)
	select {
	case <-ctx.Done():
		t.Fatal("live parent was treated as dead")
	case <-time.After(3 * time.Millisecond):
	}
	parent.Store(1)
	select {
	case <-ctx.Done():
	case <-time.After(time.Second):
		t.Fatal("orphan daemon did not stop")
	}
}
