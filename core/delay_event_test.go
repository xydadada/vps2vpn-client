//go:build !cgo && !android

package core

import (
	"context"
	"encoding/json"
	"net"
	"net/http"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/constant"
	cp "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/tunnel"
)

// A marker in the same FIFO drains earlier probe events without assuming
// anything about the batch timer or the order of other event classes.
func automaticDelayEvents(t *testing.T, url string, run func()) []Delay {
	t.Helper()
	if _, ok := any(&adapter.UrlTestHook).(scopedURLTestHook); !ok {
		t.Fatal("apply the pinned URL test patch before running the Core suite")
	}
	reader, writer := net.Pipe()
	previous := swapConn(writer)
	defer swapConn(previous)
	defer reader.Close()
	defer writer.Close()
	if err := reader.SetReadDeadline(time.Now().Add(5 * time.Second)); err != nil {
		t.Fatal(err)
	}
	run()
	const marker = "delay-queue-drained"
	if !sendMessage(DelayMessage, &Delay{Url: url, Name: marker}) {
		t.Fatal("could not queue marker")
	}
	var delays []Delay
	for {
		data, err := readFrame(reader)
		if err != nil {
			t.Fatal(err)
		}
		var batch struct {
			Arguments []struct {
				Type MessageType
				Data json.RawMessage
			}
		}
		if err := json.Unmarshal(data, &batch); err != nil {
			t.Fatal(err)
		}
		for _, event := range batch.Arguments {
			if event.Type != DelayMessage {
				continue
			}
			var delay Delay
			if err := json.Unmarshal(event.Data, &delay); err != nil {
				t.Fatal(err)
			}
			if delay.Url != url {
				continue
			}
			if delay.Name == marker {
				return delays
			}
			delays = append(delays, delay)
		}
	}
}

func TestAutomaticDelayMatchesProviderStatus(t *testing.T) {
	url := statusServer(t, http.StatusServiceUnavailable)
	node := namedProxy("edge")
	provider := statusCheckedProvider(t, "subscription", url, "204", node)
	tunnel.UpdateProxies(nil, map[string]cp.ProxyProvider{"subscription": provider})
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })
	events := automaticDelayEvents(t, url, provider.HealthCheck)
	if node.AliveForTestUrl(url) || len(events) != 1 || events[0].Name != "edge" || events[0].Value != delayFailed {
		t.Fatalf("a 503 rejected by the provider should be a failed check, got %+v", events)
	}
}

func TestAutomaticDelayIgnoresReplacedProxyAndManualReply(t *testing.T) {
	url := statusServer(t, http.StatusNoContent)
	old, current := namedProxy("edge"), namedProxy("edge")
	tunnel.UpdateProxies(map[string]constant.Proxy{"edge": current}, nil)
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })
	events := automaticDelayEvents(t, url, func() {
		// A provider round keeps its old proxy slice even after replacement.
		ctx, cancel := context.WithCancel(context.Background())
		cancel()
		_, _ = old.URLTest(ctx, url, nil)
		reply := handleTestDelay(&TestDelayParams{ProxyName: "edge", TestUrl: url, Timeout: 5000})
		if reply == nil || reply.Value <= 0 {
			t.Fatalf("manual reply = %+v", reply)
		}
		if _, err := current.URLTest(context.Background(), url, nil); err != nil {
			t.Fatal(err)
		}
	})
	if len(events) != 1 || events[0].Name != "edge" || events[0].Value <= 0 {
		t.Fatalf("want only the active proxy's automatic success, got %+v", events)
	}
}
