package core

import (
	"testing"
	"time"
)

func TestIdleTrimReleasesOnceAfterAnIdleSpell(t *testing.T) {
	now := time.Unix(0, 0)
	var total int64
	released := 0
	trim := &idleTrim{
		after:   time.Minute,
		now:     func() time.Time { return now },
		total:   func() int64 { return total },
		release: func() { released++ },
	}
	step := func(d time.Duration) {
		now = now.Add(d)
		trim.tick()
	}

	step(0)
	step(59 * time.Second)
	if released != 0 {
		t.Fatalf("released %d times before the idle spell ended", released)
	}
	step(time.Second)
	step(10 * time.Minute)
	if released != 1 {
		t.Fatalf("released %d times in one idle spell, want 1", released)
	}

	total += 1500
	step(time.Second)
	step(30 * time.Second)
	if released != 1 {
		t.Fatalf("traffic did not restart the idle clock: released %d", released)
	}
	step(30 * time.Second)
	if released != 2 {
		t.Fatalf("second idle spell released %d times in total, want 2", released)
	}
}
