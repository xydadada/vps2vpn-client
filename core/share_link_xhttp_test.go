package core

import (
	"maps"
	"reflect"
	"testing"
)

func TestXHTTPShareLinksKeepSupportedTransport(t *testing.T) {
	for _, mode := range []string{"auto", "packet-up", "stream-up", "stream-one"} {
		fields := proxyFields{
			"name": "test", "type": "vless", "server": "example.com", "port": 443,
			"uuid": "00000000-0000-4000-8000-000000000001", "network": "xhttp", "tls": true,
			"xhttp-opts": map[string]any{"path": "/test", "host": "example.com", "mode": mode},
		}
		link := encodeShareLink(fields)
		decoded := handleDecodeShareLinks(LinesParams{Lines: []string{link}})
		if link == "" || len(decoded) != 1 || len(decoded[0]) != 1 {
			t.Fatalf("basic XHTTP transport did not round trip for %s", mode)
		}
		if !reflect.DeepEqual(decoded[0][0]["xhttp-opts"], fields["xhttp-opts"]) {
			t.Fatalf("XHTTP transport changed for %s", mode)
		}
	}
}

func TestXHTTPShareLinksRejectUnencodedTransport(t *testing.T) {
	base := proxyFields{
		"name": "test", "type": "vless", "server": "example.com", "port": 443,
		"uuid": "00000000-0000-4000-8000-000000000001", "network": "xhttp", "tls": true,
	}
	for name, extra := range map[string]any{
		"download-settings": map[string]any{"server": "example.com", "name-cert-verify": "example.com", "fingerprint": "REDACTED"},
		"reuse-settings":    map[string]any{"max-concurrency": "1-2"},
		"headers":           map[string]any{"X-Test": "REDACTED"},
		"x-padding-bytes":   "0-0",
		"no-grpc-header":    true,
		"unknown-field":     false,
	} {
		t.Run(name, func(t *testing.T) {
			fields := maps.Clone(base)
			fields["xhttp-opts"] = map[string]any{"path": "/test", name: extra}
			if encodeShareLink(fields) != "" {
				t.Fatal("share link would discard XHTTP transport or TLS settings")
			}
		})
	}
	base["xhttp-opts"] = "invalid"
	if encodeShareLink(base) != "" {
		t.Fatal("malformed XHTTP transport was silently discarded")
	}
}
