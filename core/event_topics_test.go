//go:build !android

package core

import (
	"encoding/json"
	"testing"
)

func TestEventTopicsDefaultToEverything(t *testing.T) {
	resetEventTopics()
	if !wantsEvents(requestEvents) || !wantsEvents(dnsEvents) {
		t.Fatal("a Core the UI has not told anything must send request and DNS events")
	}
}

func TestEventTopicsFollowTheUI(t *testing.T) {
	t.Cleanup(resetEventTopics)
	set := func(args string) {
		t.Helper()
		if _, err := methodHandlers[eventTopicsMethod](&MethodCall{
			Method:    eventTopicsMethod,
			Arguments: json.RawMessage(args),
		}); err != nil {
			t.Fatalf("event.topics %s: %v", args, err)
		}
	}

	set(`{"requests":false,"dns":false}`)
	if wantsEvents(requestEvents) || wantsEvents(dnsEvents) {
		t.Fatal("events still wanted after the UI turned them off")
	}
	set(`{"requests":true,"dns":false}`)
	if !wantsEvents(requestEvents) || wantsEvents(dnsEvents) {
		t.Fatal("requests on, DNS off was not kept apart")
	}
	set(`{"requests":false,"dns":true}`)
	if wantsEvents(requestEvents) || !wantsEvents(dnsEvents) {
		t.Fatal("DNS on, requests off was not kept apart")
	}
}

func TestRequestTrafficWatchStopsWhenRequestsAreOff(t *testing.T) {
	t.Cleanup(resetEventTopics)
	w := &requestTrafficWatch{requests: map[string]*watchedRequest{"a": {}}, running: true}
	if w.clearIfUnheard() {
		t.Fatal("the watch stopped while requests were wanted")
	}
	handleSetEventTopics(EventTopicsParams{Dns: true})
	if !w.clearIfUnheard() || len(w.requests) != 0 || w.running {
		t.Fatal("the watch kept running after requests were turned off")
	}
}
