package core

import (
	"slices"
	"testing"
	"time"
)

func stallLineNames(batch []stallSuspect) []string {
	var names []string
	for _, candidate := range batch {
		names = append(names, candidate.line)
	}
	return names
}

func TestUDPStallFlagsALineThatSendsButHearsNothing(t *testing.T) {
	now := time.Unix(1_000_000, 0)
	s := newUDPStall(func() time.Time { return now })
	wait := func(string) time.Duration { return 4 * time.Second }
	tick := func(conns ...stallConn) []string {
		now = now.Add(lineWatchInterval)
		return stallLineNames(s.observe(s.networkContext(), conns, wait))
	}
	if got := tick(stallConn{id: "a", line: "SG HY2", up: 500, down: 4000}); got != nil {
		t.Fatalf("a connection that got its answer: %v", got)
	}
	// A request goes out and nothing comes back.
	if got := tick(stallConn{id: "a", line: "SG HY2", up: 900, down: 4000}); got != nil {
		t.Fatalf("too early: %v", got)
	}
	if got := tick(stallConn{id: "a", line: "SG HY2", up: 900, down: 4000}); got != nil {
		t.Fatalf("still within the wait: %v", got)
	}
	got := tick(stallConn{id: "a", line: "SG HY2", up: 900, down: 4000},
		stallConn{id: "b", line: "SG HY2", up: 300})
	if !slices.Equal(got, []string{"SG HY2"}) {
		t.Fatalf("silent past the wait: got %v", got)
	}
	if got := tick(stallConn{id: "b", line: "SG HY2", up: 600}); got != nil {
		t.Fatalf("probed just now, again: %v", got)
	}
	now = now.Add(udpStallProbeEvery)
	if got := tick(stallConn{id: "b", line: "SG HY2", up: 700}); !slices.Equal(got, []string{"SG HY2"}) {
		t.Fatalf("still silent after the probe interval: got %v", got)
	}
}

func TestUDPStallAnswerOrDownloadClearsTheWait(t *testing.T) {
	now := time.Unix(1_000_000, 0)
	s := newUDPStall(func() time.Time { return now })
	wait := func(string) time.Duration { return 3 * time.Second }
	tick := func(conns ...stallConn) []string {
		now = now.Add(lineWatchInterval)
		return stallLineNames(s.observe(s.networkContext(), conns, wait))
	}
	tick(stallConn{id: "a", line: "SG TUIC", up: 100})
	// Another connection on the same line hears back: the line is alive.
	tick(stallConn{id: "a", line: "SG TUIC", up: 100}, stallConn{id: "b", line: "SG TUIC", up: 50, down: 9000})
	if got := tick(stallConn{id: "a", line: "SG TUIC", up: 100}); got != nil {
		t.Fatalf("the line answered in between: %v", got)
	}
	tick(stallConn{id: "a", line: "SG TUIC", up: 200})
	tick(stallConn{id: "a", line: "SG TUIC", up: 200})
	s.answered(s.networkContext(), "SG TUIC")
	if got := tick(stallConn{id: "a", line: "SG TUIC", up: 200}); got != nil {
		t.Fatalf("the probe answered, nothing is waiting: %v", got)
	}
	// A quiet line that sends nothing is idle, not cut off.
	for range 5 {
		if got := tick(stallConn{id: "c", line: "SG HY2", up: 10, down: 10}); got != nil {
			t.Fatalf("an idle line: %v", got)
		}
	}
	if len(s.conns) != 1 || len(s.lines) != 1 {
		t.Fatalf("closed connections and lines must be forgotten: %d conns, %d lines", len(s.conns), len(s.lines))
	}
}

func TestUDPStallHoldDoublesWhenCutOffAgainSoon(t *testing.T) {
	now := time.Unix(1_000_000, 0)
	s := newUDPStall(func() time.Time { return now })
	id := new(int)
	look := func(fixed string) func(string) (stallGroupNow, bool) {
		return func(string) (stallGroupNow, bool) {
			return stallGroupNow{id: id, fixed: fixed, has: func(string) bool { return true }}, true
		}
	}
	want := []time.Duration{5 * time.Minute, 10 * time.Minute, 20 * time.Minute, 40 * time.Minute,
		80 * time.Minute, 2 * time.Hour, 2 * time.Hour}
	for i, w := range want {
		if got := s.hold(t.Context(), "⚡ SG", id, "SG HY2", "SG Reality"); got != w {
			t.Fatalf("hold %d: got %v, want %v", i+1, got, w)
		}
		now = now.Add(w - time.Second)
		if a := s.review(look("SG Reality")); a != nil {
			t.Fatalf("hold %d ended early: %v", i+1, a)
		}
		now = now.Add(time.Second)
		if a := s.review(look("SG Reality")); !slices.Equal(a, []stallAction{{group: "⚡ SG"}}) {
			t.Fatalf("hold %d did not end: %v", i+1, a)
		}
		now = now.Add(time.Minute)
	}
	now = now.Add(2*time.Hour + time.Second)
	if got := s.hold(t.Context(), "⚡ SG", id, "SG HY2", "SG Reality"); got != udpStallHoldBase {
		t.Fatalf("cut off again long after: got %v, want the first hold again", got)
	}
}

func TestUDPStallHoldGivesWayToAHandPickAndSurvivesAReload(t *testing.T) {
	now := time.Unix(1_000_000, 0)
	s := newUDPStall(func() time.Time { return now })
	id, reloaded := new(int), new(int)
	s.hold(t.Context(), "⚡ SG", id, "SG HY2", "SG Reality")
	alive := true
	group := func(gid any, fixed string) func(string) (stallGroupNow, bool) {
		return func(string) (stallGroupNow, bool) {
			return stallGroupNow{id: gid, fixed: fixed, has: func(string) bool { return alive }}, true
		}
	}
	now = now.Add(time.Minute)
	if a := s.review(group(reloaded, "")); !slices.Equal(a, []stallAction{{group: "⚡ SG", line: "SG Reality"}}) {
		t.Fatalf("a reload dropped the pick; it must be put back: %v", a)
	}
	if a := s.review(group(reloaded, "SG Reality")); a != nil {
		t.Fatalf("held as it should be: %v", a)
	}
	if a := s.review(group(reloaded, "SG HY2 IPv6")); a != nil {
		t.Fatalf("a hand pick is not undone: %v", a)
	}
	if s.holds["⚡ SG"].on != "" {
		t.Fatal("a hand pick ends the hold")
	}
	s.hold(t.Context(), "⚡ SG", reloaded, "SG HY2", "SG Reality")
	alive = false
	if a := s.review(group(new(int), "")); a != nil {
		t.Fatalf("the held line is down after a reload: let the group pick, got %v", a)
	}
	s.hold(t.Context(), "⚡ SG", id, "SG HY2", "SG Reality")
	if a := s.review(func(string) (stallGroupNow, bool) { return stallGroupNow{}, false }); a != nil {
		t.Fatalf("a group that is gone has nothing to set: %v", a)
	}
	if s.holds["⚡ SG"].on != "" {
		t.Fatal("a hold on a group that is gone is forgotten")
	}
}

func TestUDPStallResetLetsGoButKeepsTheBackoff(t *testing.T) {
	now := time.Unix(1_000_000, 0)
	s := newUDPStall(func() time.Time { return now })
	id := new(int)
	s.hold(t.Context(), "⚡ SG", id, "SG HY2", "SG Reality")
	s.observe(s.networkContext(), []stallConn{{id: "a", line: "SG HY2", up: 1}}, func(string) time.Duration { return time.Second })
	held := s.reset()
	if held["⚡ SG"].on != "SG Reality" || len(s.conns) != 0 || len(s.lines) != 0 {
		t.Fatalf("reset: held %v, %d conns, %d lines", held, len(s.conns), len(s.lines))
	}
	now = now.Add(time.Minute)
	if got := s.hold(t.Context(), "⚡ SG", id, "SG HY2", "SG Reality"); got != 2*udpStallHoldBase {
		t.Fatalf("cut off again right after a network change: got %v", got)
	}
}

func TestUDPStallBound(t *testing.T) {
	cases := []struct {
		delay uint16
		want  time.Duration
	}{
		{0, udpStallMaxWait},
		{0xffff, udpStallMaxWait},
		{100, udpStallMinWait},
		{900, 3600 * time.Millisecond},
		{3000, udpStallMaxWait},
	}
	for _, c := range cases {
		if got := stallBound(c.delay, udpStallWaitDelays, udpStallMinWait, udpStallMaxWait); got != c.want {
			t.Errorf("delay %d: got %v, want %v", c.delay, got, c.want)
		}
	}
}
