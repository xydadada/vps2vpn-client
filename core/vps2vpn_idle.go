package core

import (
	"runtime/debug"
	"time"

	"github.com/metacubex/mihomo/tunnel/statistic"
)

// An idle Core keeps the free heap its last busy spell left: the runtime's
// scavenger hands back only what lies above the heap goal (#388).
const idleTrimAfter = 5 * time.Minute

type idleTrim struct {
	after   time.Duration
	now     func() time.Time
	total   func() int64
	release func()

	last    int64
	since   time.Time
	trimmed bool
}

var idleMemory = &idleTrim{
	after: idleTrimAfter,
	now:   time.Now,
	total: func() int64 {
		up, down := statistic.DefaultManager.Total()
		return up + down
	},
	release: debug.FreeOSMemory,
}

func (t *idleTrim) tick() {
	now, total := t.now(), t.total()
	if t.since.IsZero() || total != t.last {
		t.last, t.since, t.trimmed = total, now, false
		return
	}
	if !t.trimmed && now.Sub(t.since) >= t.after {
		t.trimmed = true
		t.release()
	}
}
