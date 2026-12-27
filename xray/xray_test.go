package xray

import (
	"errors"
	"testing"
)

// A config without a stats section must start (or fail) with an error,
// never panic on the stats feature assertion — a panic in the gomobile
// binding aborts the whole Android process. A second Start while running
// must report ErrAlreadyRunning instead of silently keeping the old
// config.
func TestStartWithoutStatsAndAlreadyRunning(t *testing.T) {
	c := NewController()
	const cfg = `{"log":{"loglevel":"none"}}`
	if err := c.Start(cfg, 0); err != nil {
		t.Fatalf("start without stats config: %v", err)
	}
	defer c.Stop()
	if !c.IsRunning() {
		t.Fatal("controller should report running after Start")
	}
	if err := c.Start(cfg, 0); !errors.Is(err, ErrAlreadyRunning) {
		t.Fatalf("second Start: got %v, want ErrAlreadyRunning", err)
	}
	// Traffic counters may error when stats is absent; they must not panic.
	_, _ = c.TrafficUp()
	_, _ = c.TrafficDown()
	c.Stop()
	if c.IsRunning() {
		t.Fatal("controller should report stopped after Stop")
	}
	if err := c.Start(cfg, 0); err != nil {
		t.Fatalf("restart after Stop: %v", err)
	}
}
