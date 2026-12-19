package core

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	"github.com/metacubex/mihomo/config"
)

func TestProfileRevisionDuringMerge(t *testing.T) {
	withSpillHome(t, responseSpillThreshold)
	path := writeBaseProfile(t, "dns: {enable: true, nameserver: [192.0.2.1]}\nrules: [\"MATCH,DIRECT\"]\n")
	base, err := handleGetProfileBase(PathParams{Path: path})
	if err != nil {
		t.Fatal(err)
	}
	overlay := overlayOf(t, base, nil, nil)
	args, err := json.Marshal(map[string]string{"path": path, "overlay": overlay, "digest": base.Digest})
	if err != nil {
		t.Fatal(err)
	}
	var input SetupBase
	if err := json.Unmarshal(args, &input); err != nil {
		t.Fatal(err)
	}
	dir := filepath.Dir(path)
	tmp := filepath.Join(dir, "incoming")
	if err := os.WriteFile(tmp, []byte("dns: {enable: true, nameserver: [192.0.2.2]}\nrules: [\"MATCH,REJECT\"]\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := renameReplacing(tmp, path); err != nil {
		t.Fatal(err)
	}
	if built, err := handleBuildProfile(&input); err != errProfileChanged || built != "" {
		t.Fatalf("stale preview = %q, %v, want profile_changed without a spill", built, err)
	}
	target := filepath.Join(dir, "config.yaml")
	if err := os.WriteFile(target, []byte("previous"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, active := range []*config.Config{nil, {}} {
		withCurrentConfig(t, active)
		previousSmart := vpsSmartEnabled.Load()
		err := applyConfig(&SetupParams{Base: &input, Options: CoreOptions{SmartLines: !previousSmart}})
		if err != errProfileChanged || asMethodError(err).Code != "profile_changed" {
			t.Fatalf("stale setup = %v, want profile_changed", err)
		}
		if currentConfig != active || vpsSmartEnabled.Load() != previousSmart {
			t.Fatal("stale setup changed the running graph or smart line options")
		}
	}
	if got, err := os.ReadFile(target); err != nil || string(got) != "previous" {
		t.Error("stale setup replaced the saved config")
	}
	next, err := handleGetProfileBase(PathParams{Path: path})
	if err != nil {
		t.Fatal(err)
	}
	fresh := &SetupBase{Path: path, Digest: next.Digest, Overlay: overlayOf(t, next, nil, nil)}
	_, raw, err := loadConfigWithBaseRaw(fresh, target)
	if err != nil {
		t.Fatal(err)
	}
	if len(raw.DNS.NameServer) != 1 || raw.DNS.NameServer[0] != "192.0.2.2" ||
		len(raw.Rule) != 1 || raw.Rule[0] != "MATCH,REJECT" {
		t.Fatalf("rebuilt config did not use the new DNS and rules together")
	}
}
