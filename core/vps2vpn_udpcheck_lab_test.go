package core

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"testing"

	"github.com/metacubex/mihomo/adapter"
)

// Lab only (vps2vpn tools/protocol-lab, run.py e173u): VPS2VPN_LAB_LINES is a
// JSON object {"hysteria2": {...}, "tuic": {...}, "vless": {...}} of mihomo
// proxy entries already pointed at the lab cores, VPS2VPN_LAB_URL the bulk
// download (format string with %d for the size). Prints one JSON line with the
// goodput of each line and the verdict the UDP check would reach.
func TestUDPCheckLab(t *testing.T) {
	path := os.Getenv("VPS2VPN_LAB_LINES")
	if path == "" {
		t.Skip("lab only")
	}
	if u := os.Getenv("VPS2VPN_LAB_URL"); u != "" {
		udpCheckURL = u
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var lines map[string]map[string]any
	if err := json.Unmarshal(raw, &lines); err != nil {
		t.Fatal(err)
	}
	out := map[string]any{}
	samples := map[string]udpSample{}
	for _, kind := range []string{"hysteria2", "tuic", "vless"} {
		m, found := lines[kind]
		if !found {
			continue
		}
		p, err := adapter.ParseProxy(m)
		if err != nil {
			t.Fatalf("%s: %v", kind, err)
		}
		sample := goodput(context.Background(), p, udpProbeURLs())
		samples[kind] = sample
		out[kind+"_mbps"] = sample.rate * 8 / 1e6
		if sample.err != nil {
			out[kind+"_err"] = sample.err.Error()
		}
	}
	verdict := func(udp string) string {
		return [...]string{"keep", "throttled", "recovered"}[compareGoodput(samples[udp], samples["vless"])]
	}
	out["hysteria2_verdict"], out["tuic_verdict"] = verdict("hysteria2"), verdict("tuic")
	b, _ := json.Marshal(out)
	fmt.Println("UDPCHECK " + string(b))
}
