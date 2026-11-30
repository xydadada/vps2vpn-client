package core

import (
	"context"
	"sync"
	"testing"
	"time"
)

func TestServiceChecksForDifferentTargetsDoNotCancelEachOther(t *testing.T) {
	started := make(chan string, serviceCheckConcurrency)
	finish := make(chan struct{})
	var once sync.Once
	release := func() { once.Do(func() { close(finish) }) }
	defer release()
	withServiceCheckers(t, serviceChecker{name: "synthetic", check: func(env serviceEnv) ServiceCheckItem {
		started <- env.proxyName
		select {
		case <-env.ctx.Done():
			return ServiceCheckItem{Status: serviceFailed}
		case <-finish:
			return ServiceCheckItem{Status: serviceAvailable}
		}
	}})
	results := make([]chan []ServiceCheckItem, 0, serviceCheckConcurrency)
	for _, target := range []string{"", "DIRECT", "Node A", "Node B"} {
		result := make(chan []ServiceCheckItem, 1)
		results = append(results, result)
		go func(target string) {
			result <- handleServiceCheck(&ServiceCheckParams{ProxyName: target, Timeout: 1000})
		}(target)
		select {
		case got := <-started:
			if got != target {
				t.Fatalf("started target = %q, want %q", got, target)
			}
		case <-time.After(2 * time.Second):
			t.Fatal("target never started")
		}
	}
	release()
	for index, result := range results {
		select {
		case items := <-result:
			if len(items) != 1 || items[0].Status != serviceAvailable {
				t.Errorf("target %d result = %+v, want available", index, items)
			}
		case <-time.After(2 * time.Second):
			t.Errorf("target %d never finished", index)
		}
	}
}

func TestServiceClaimOldReleaseCannotDeleteReplacement(t *testing.T) {
	key := serviceClaimKey{service: "synthetic", proxyName: "Node A"}
	older, releaseOlder := claimService(context.Background(), key)
	defer releaseOlder()
	newer, releaseNewer := claimService(context.Background(), key)
	defer releaseNewer()
	if older.Err() == nil || newer.Err() != nil {
		t.Fatal("replacement must cancel only the older claim")
	}
	releaseOlder()
	third, releaseThird := claimService(context.Background(), key)
	defer releaseThird()
	if newer.Err() == nil || third.Err() != nil {
		t.Fatal("old release removed the current claim")
	}
}
