package core

import (
	"net"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outbound"
	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/constant"
)

func TestFallbackFirstDialAfterLosingFixedMember(t *testing.T) {
	url, _, down := holdProbe(t)
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
	}))
	t.Cleanup(target.Close)
	for _, fixed := range []string{"offline", "missing"} {
		t.Run(fixed, func(t *testing.T) {
			reject := adapter.NewProxy(outbound.NewRejectWithOption(outbound.RejectOption{Name: "first"}))
			members := []constant.Proxy{reject, namedProxy("working"), namedProxy("offline")}
			down(members[0])
			down(members[2])
			group := newLocalFallback(t, "server", url, outboundgroup.FallbackOption{}, members)
			group.ForceSet(fixed)
			// Now() can clear an unhealthy pick. Dial before any status read.
			rig := labRig{proxy: adapter.NewProxy(group), traffic: uint16(target.Listener.Addr().(*net.TCPAddr).Port)}
			for attempt := 1; attempt <= 2; attempt++ {
				if !rig.request() {
					t.Fatalf("request %d missed the only working member", attempt)
				}
			}
			if group.Now() != "working" {
				t.Fatal("status and traffic disagree")
			}
		})
	}
}

func TestFallbackKeepsOrderWhenFixedMemberGoesDown(t *testing.T) {
	url, _, down := holdProbe(t)
	members := []constant.Proxy{namedProxy("first"), namedProxy("fixed"), namedProxy("last")}
	group := newLocalFallback(t, "server", url, outboundgroup.FallbackOption{}, members)
	group.ForceSet("fixed")
	if group.Now() != "fixed" {
		t.Fatal("a working fixed member lost priority")
	}
	down(members[1])
	if got := group.Now(); got != "first" {
		t.Fatalf("picked %s, want the first live member", got)
	}
	if fallbackFixed(group) != "" {
		t.Fatal("a failed fixed member stayed pinned")
	}
	down(members[0])
	down(members[2])
	if group.Now() != "first" {
		t.Fatal("all-down behavior changed")
	}
}
