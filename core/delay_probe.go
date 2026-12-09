package core

import (
	"context"
	"crypto/x509"
	"errors"
	"net"
	neturl "net/url"
	"strings"
	"syscall"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/component/ca"
	"github.com/metacubex/mihomo/constant"

	"github.com/metacubex/http"
	"github.com/metacubex/tls"
)

type delayKind string

const (
	delayOK             delayKind = "ok"
	delayStatusRejected delayKind = "status"
	delayTimeout        delayKind = "timeout"
	delayDNS            delayKind = "dns"
	delayRefused        delayKind = "refused"
	delayTLS            delayKind = "tls"
	delayUnavailable    delayKind = "unavailable"
	delayError          delayKind = "error"
)

func delayOutcome(delay uint16, err error, timedOut bool) (int32, delayKind) {
	if err == nil && delay > 0 {
		return int32(delay), delayOK
	}
	if timedOut {
		return delayTimedOut, delayTimeout
	}
	return delayFailed, delayErrorKind(err)
}

func delayErrorKind(err error) delayKind {
	if err == nil {
		return delayError
	}
	var dnsErr *net.DNSError
	var certErr *tls.CertificateVerificationError
	var unknownAuthority x509.UnknownAuthorityError
	var hostnameErr x509.HostnameError
	var recordErr tls.RecordHeaderError
	var netErr net.Error
	switch {
	case errors.Is(err, context.DeadlineExceeded), errors.As(err, &netErr) && netErr.Timeout():
		return delayTimeout
	case errors.As(err, &dnsErr):
		return delayDNS
	case errors.Is(err, syscall.ECONNREFUSED):
		return delayRefused
	case errors.As(err, &certErr), errors.As(err, &unknownAuthority),
		errors.As(err, &hostnameErr), errors.As(err, &recordErr):
		return delayTLS
	}
	text := err.Error()
	switch {
	case strings.Contains(text, "connection refused"):
		return delayRefused
	case strings.Contains(text, "tls:"), strings.Contains(text, "x509:"):
		return delayTLS
	case strings.Contains(text, "no such host"):
		return delayDNS
	}
	return delayError
}

// diagnosticProbe measures like URLTest but writes no alive or history
// record, so timing a site never changes which line a group picks.
func diagnosticProbe(ctx context.Context, proxy constant.Proxy, url string) (uint16, int, error) {
	addr, err := delayProbeMetadata(url)
	if err != nil {
		return 0, 0, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodHead, url, nil)
	if err != nil {
		return 0, 0, err
	}
	tlsConfig, err := ca.GetTLSConfig(ca.Option{})
	if err != nil {
		return 0, 0, err
	}

	start := time.Now()
	instance, err := proxy.DialContext(ctx, addr)
	if err != nil {
		return 0, 0, err
	}
	defer func() { _ = instance.Close() }()

	transport := &http.Transport{
		DialContext: func(context.Context, string, string) (net.Conn, error) {
			return instance, nil
		},
		TLSHandshakeTimeout: 10 * time.Second,
		TLSClientConfig:     tlsConfig,
	}
	client := http.Client{
		Timeout:   30 * time.Second,
		Transport: transport,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	defer client.CloseIdleConnections()

	resp, err := client.Do(req)
	if err != nil {
		return 0, 0, err
	}
	_ = resp.Body.Close()
	if adapter.UnifiedDelay.Load() {
		second := time.Now()
		if again, err := client.Do(req); err == nil {
			_ = again.Body.Close()
			resp, start = again, second
		}
	}
	elapsed := min(max(time.Since(start)/time.Millisecond, 1), 65535)
	return uint16(elapsed), resp.StatusCode, nil
}

func delayProbeMetadata(rawURL string) (*constant.Metadata, error) {
	u, err := neturl.Parse(rawURL)
	if err != nil {
		return nil, err
	}
	port := u.Port()
	if port == "" {
		switch u.Scheme {
		case "https":
			port = "443"
		case "http":
			port = "80"
		default:
			return nil, errors.New("unsupported scheme in " + rawURL)
		}
	}
	addr := &constant.Metadata{}
	if err := addr.SetRemoteAddress(net.JoinHostPort(u.Hostname(), port)); err != nil {
		return nil, err
	}
	return addr, nil
}
