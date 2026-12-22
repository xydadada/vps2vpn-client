package core

import (
	"context"
	"errors"
	"io"
	"net"
	"net/netip"
	"runtime"
	"sync"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/inbound"
	"github.com/metacubex/mihomo/adapter/outbound"
	"github.com/metacubex/mihomo/common/utils"
	"github.com/metacubex/mihomo/component/ca"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/transport/socks5"
	"github.com/metacubex/mihomo/transport/tuic"
	"github.com/metacubex/quic-go"
	"github.com/metacubex/tls"
)

type tuicTestSocket struct {
	net.PacketConn
	closed chan struct{}
	once   sync.Once
}

func (s *tuicTestSocket) Close() error {
	err := s.PacketConn.Close()
	s.once.Do(func() { close(s.closed) })
	return err
}

type tuicTestDialer struct {
	C.Dialer
	sockets chan *tuicTestSocket
	gate    <-chan struct{}
}

func (d *tuicTestDialer) ListenPacket(ctx context.Context, _, _ string, addr netip.AddrPort) (net.PacketConn, error) {
	if !addr.Addr().IsLoopback() {
		return nil, errors.New("expected loopback")
	}
	pc, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	s := &tuicTestSocket{PacketConn: pc, closed: make(chan struct{})}
	d.sockets <- s
	if d.gate != nil {
		select {
		case <-d.gate:
		case <-ctx.Done():
			_ = s.Close()
			return nil, ctx.Err()
		}
	}
	return s, nil
}

func tuicTestServer(t *testing.T) outbound.TuicOption {
	t.Helper()
	cert, key, fp, err := ca.NewRandomTLSKeyPair(ca.KeyPairTypeP256)
	if err != nil {
		t.Fatal(err)
	}
	pair, err := tls.X509KeyPair([]byte(cert), []byte(key))
	if err != nil {
		t.Fatal(err)
	}
	pc, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = pc.Close() })
	id := utils.NewUUIDV4()
	s, err := tuic.NewServer(&tuic.ServerOption{
		TlsConfig:             &tls.Config{Certificates: []tls.Certificate{pair}, NextProtos: []string{"h3"}},
		QuicConfig:            &quic.Config{EnableDatagrams: true},
		Users:                 map[[16]byte]string{id: id.String()},
		Tokens:                [][32]byte{tuic.GenTKN(id.String())},
		AuthenticationTimeout: 5 * time.Second,
		MaxUdpRelayPacketSize: 1252,
		HandleTcpFn: func(c net.Conn, _ socks5.Addr, _ ...inbound.Addition) error {
			go func() {
				defer c.Close()
				_, _ = io.Copy(c, c)
			}()
			return nil
		},
		HandleUdpFn: func(a socks5.Addr, p C.UDPPacket, _ ...inbound.Addition) error {
			defer p.Drop()
			_, err := p.WriteBack(p.Data(), a.UDPAddr())
			return err
		},
	}, pc)
	if err != nil {
		t.Fatal(err)
	}
	go func() { _ = s.Serve() }()
	t.Cleanup(func() { _ = s.Close() })
	return outbound.TuicOption{
		Name: "loopback", Server: "127.0.0.1", Port: pc.LocalAddr().(*net.UDPAddr).Port,
		UUID: id.String(), Password: id.String(), Fingerprint: fp,
	}
}

func tuicTarget(network C.NetWork) *C.Metadata {
	return &C.Metadata{NetWork: network, DstIP: netip.MustParseAddr("192.0.2.1"), DstPort: 443}
}

func checkTuicStream(t *testing.T, c net.Conn) {
	t.Helper()
	_ = c.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := c.Write([]byte("ping")); err != nil {
		t.Fatal(err)
	}
	var buf [4]byte
	if _, err := io.ReadFull(c, buf[:]); err != nil || string(buf[:]) != "ping" {
		t.Fatalf("TCP echo: %q, %v", buf, err)
	}
}

func checkTuicPacket(t *testing.T, pc net.PacketConn) {
	t.Helper()
	_ = pc.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := pc.WriteTo([]byte("pong"), tuicTarget(C.UDP).UDPAddr()); err != nil {
		t.Fatal(err)
	}
	var buf [32]byte
	if n, _, err := pc.ReadFrom(buf[:]); err != nil || string(buf[:n]) != "pong" {
		t.Fatalf("UDP echo: %q, %v", buf, err)
	}
}

func waitTuicRetired(t *testing.T, sockets ...*tuicTestSocket) {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), 12*time.Second)
	defer cancel()
	for _, s := range sockets {
		for {
			runtime.GC()
			select {
			case <-s.closed:
			case <-ctx.Done():
				t.Fatal("discarded TUIC session still owns its socket")
			case <-time.After(150 * time.Millisecond):
				continue
			}
			break
		}
	}
}

func TestTuicRetiresBothPoolsWithoutInterruptingStreams(t *testing.T) {
	for _, version := range []string{"v4", "v5"} {
		t.Run(version, func(t *testing.T) {
			opt := tuicTestServer(t)
			d := &tuicTestDialer{sockets: make(chan *tuicTestSocket, 8)}
			opt.DialerForAPI = d
			if version == "v4" {
				opt.Token = opt.Password
			}
			p, err := outbound.NewTuic(opt)
			if err != nil {
				t.Fatal(err)
			}
			ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
			defer cancel()
			c, err := p.DialContext(ctx, tuicTarget(C.TCP))
			if err != nil {
				t.Fatal(err)
			}
			defer c.Close()
			pc, err := p.ListenPacketContext(ctx, tuicTarget(C.UDP))
			if err != nil {
				t.Fatal(err)
			}
			defer pc.Close()
			checkTuicStream(t, c)
			checkTuicPacket(t, pc)
			p.ResetNetwork()
			fresh, err := p.DialContext(ctx, tuicTarget(C.TCP))
			if err != nil {
				t.Fatal(err)
			}
			defer fresh.Close()
			if len(d.sockets) != 3 {
				t.Fatalf("opened %d sockets, want 3", len(d.sockets))
			}
			if err := p.Close(); err != nil {
				t.Fatal(err)
			}
			p.ResetNetwork()
			if err := p.Close(); err != nil {
				t.Fatal(err)
			}
			if _, err := p.DialContext(ctx, tuicTarget(C.TCP)); !errors.Is(err, net.ErrClosed) {
				t.Fatalf("TCP after Close: %v", err)
			}
			if _, err := p.ListenPacketContext(ctx, tuicTarget(C.UDP)); !errors.Is(err, net.ErrClosed) {
				t.Fatalf("UDP after Close: %v", err)
			}
			runtime.GC()
			checkTuicStream(t, c)
			checkTuicPacket(t, pc)
			checkTuicStream(t, fresh)
			_ = c.Close()
			_ = pc.Close()
			_ = fresh.Close()
			waitTuicRetired(t, <-d.sockets, <-d.sockets, <-d.sockets)
		})
	}
}

func TestTuicRetiresDiscardedParsedProxy(t *testing.T) {
	opt := tuicTestServer(t)
	d := &tuicTestDialer{sockets: make(chan *tuicTestSocket, 1)}
	func() {
		p, err := adapter.ParseProxy(map[string]any{
			"name": opt.Name, "type": "tuic", "server": opt.Server, "port": opt.Port,
			"uuid": opt.UUID, "password": opt.Password, "fingerprint": opt.Fingerprint,
		}, adapter.WithDialerForAPI(d))
		if err != nil {
			t.Fatal(err)
		}
		ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
		defer cancel()
		c, err := p.DialContext(ctx, tuicTarget(C.TCP))
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		checkTuicStream(t, c)
	}()
	waitTuicRetired(t, <-d.sockets)
}

func TestTuicRetiresInFlightDial(t *testing.T) {
	opt := tuicTestServer(t)
	gate := make(chan struct{})
	d := &tuicTestDialer{sockets: make(chan *tuicTestSocket, 2), gate: gate}
	opt.DialerForAPI = d
	p, err := outbound.NewTuic(opt)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	type result struct {
		c   C.Conn
		err error
	}
	dialed := make(chan result, 1)
	go func() { c, err := p.DialContext(ctx, tuicTarget(C.TCP)); dialed <- result{c, err} }()
	var socket *tuicTestSocket
	select {
	case socket = <-d.sockets:
	case <-ctx.Done():
		t.Fatal(ctx.Err())
	}
	var wg sync.WaitGroup
	for range 4 {
		wg.Go(func() { _ = p.Close() })
		wg.Go(p.ResetNetwork)
	}
	done := make(chan struct{})
	go func() { wg.Wait(); close(done) }()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("retirement blocked on a cold dial")
	}
	if _, err := p.ListenPacketContext(ctx, tuicTarget(C.UDP)); !errors.Is(err, net.ErrClosed) {
		t.Fatalf("UDP admitted during retirement: %v", err)
	}
	close(gate)
	r := <-dialed
	if r.err != nil {
		t.Fatal(r.err)
	}
	defer r.c.Close()
	checkTuicStream(t, r.c)
	_ = r.c.Close()
	waitTuicRetired(t, socket)
}
