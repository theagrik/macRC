package api

import (
	"context"
	"testing"
	"time"
)

type stateBridgeFunc func(context.Context, map[string]any) (map[string]any, error)

func (f stateBridgeFunc) Call(ctx context.Context, c map[string]any) (map[string]any, error) {
	return f(ctx, c)
}

func TestSlowMetricsDoNotExpireHardwareRead(t *testing.T) {
	s := &Server{Context: context.Background(), Bridge: stateBridgeFunc(func(ctx context.Context, c map[string]any) (map[string]any, error) {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		return map[string]any{"brightness": 0.6, "unlock_available": true, "thermal": "nominal", "soc_temperature_celsius": 37.5}, nil
	})}
	system, hardware := s.collectState(func(ctx context.Context) map[string]any {
		<-ctx.Done()
		return map[string]any{}
	}, 10*time.Millisecond)
	if hardware["brightness"] != 0.6 || hardware["unlock_available"] != true {
		t.Fatalf("slow metrics hid valid hardware state: %v", hardware)
	}
	if system["thermal"] != "nominal" || system["soc_temperature_celsius"] != 37.5 {
		t.Fatalf("dashboard system metrics lost the host thermal readings: %v", system)
	}
}

func TestHardwareReadStillRespectsShutdown(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	s := &Server{Context: ctx, Bridge: stateBridgeFunc(func(ctx context.Context, c map[string]any) (map[string]any, error) {
		return nil, ctx.Err()
	})}
	_, hardware := s.collectState(func(context.Context) map[string]any { return nil }, time.Second)
	if hardware["status"] != "unknown" || hardware["error"] != context.Canceled.Error() {
		t.Fatalf("cancellation was not preserved: %v", hardware)
	}
}
