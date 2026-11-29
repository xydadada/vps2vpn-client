package core

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha1"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"testing"
	"time"

	"github.com/gobwas/ws"
	MHTTP "github.com/metacubex/http"
	"github.com/metacubex/mihomo/transport/vmess"
)

// Exercise the production WebSocket constructor after a real HTTP upgrade. A
// pipe keeps every byte in process; the declared control length stays at 126
// so the old implementation fails safely instead of allocating an OOM payload.
func websocketControlPeer(t *testing.T, exchange func(net.Conn) error) net.Conn {
	t.Helper()
	client, server := net.Pipe()
	deadline := time.Now().Add(3 * time.Second)
	_ = client.SetDeadline(deadline)
	_ = server.SetDeadline(deadline)
	done := make(chan error, 1)
	go func() {
		defer server.Close()
		request, err := http.ReadRequest(bufio.NewReader(server))
		if err != nil {
			done <- err
			return
		}
		defer request.Body.Close()
		digest := sha1.Sum([]byte(request.Header.Get("Sec-WebSocket-Key") + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))
		_, err = fmt.Fprintf(server, "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Accept: %s\r\n\r\n", base64.StdEncoding.EncodeToString(digest[:]))
		if err == nil {
			err = exchange(server)
		}
		done <- err
	}()
	t.Cleanup(func() {
		_ = client.Close()
		_ = server.Close()
		if err := <-done; err != nil && !errors.Is(err, net.ErrClosed) && !errors.Is(err, io.ErrClosedPipe) {
			t.Errorf("WebSocket peer: %v", err)
		}
	})
	connection, err := vmess.StreamWebsocketConn(context.Background(), client, &vmess.WebsocketConfig{
		Host: "example.com", Port: "80", Path: "/", Headers: MHTTP.Header{},
	})
	if err != nil {
		t.Fatal(err)
	}
	return connection
}

func TestWebsocketRejectsOversizeControlBeforeReadingPayload(t *testing.T) {
	for _, opcode := range []ws.OpCode{ws.OpPing, ws.OpPong, ws.OpClose} {
		for _, fragmented := range []bool{false, true} {
			t.Run(fmt.Sprintf("opcode=%d/fragmented=%t", opcode, fragmented), func(t *testing.T) {
				connection := websocketControlPeer(t, func(peer net.Conn) error {
					if fragmented {
						if err := ws.WriteFrame(peer, ws.NewFrame(ws.OpBinary, false, []byte{'a'})); err != nil {
							return err
						}
					}
					return ws.WriteHeader(peer, ws.Header{Fin: true, OpCode: opcode, Length: 126})
				})
				buffer := make([]byte, 1)
				if fragmented {
					if _, err := io.ReadFull(connection, buffer); err != nil || buffer[0] != 'a' {
						t.Fatalf("initial data fragment: %q, %v", buffer, err)
					}
				}
				if _, err := connection.Read(buffer); !errors.Is(err, ws.ErrProtocolControlPayloadOverflow) {
					t.Fatalf("control header must fail before its absent payload is read: %v", err)
				}
			})
		}
	}
}

func TestWebsocketRetainsValidControlAndDataFrames(t *testing.T) {
	for _, opcode := range []ws.OpCode{ws.OpPing, ws.OpPong} {
		for _, size := range []int{0, 125} {
			t.Run(fmt.Sprintf("opcode=%d/length=%d", opcode, size), func(t *testing.T) {
				control := bytes.Repeat([]byte{'c'}, size)
				data := bytes.Repeat([]byte{'d'}, 256)
				connection := websocketControlPeer(t, func(peer net.Conn) error {
					// net.Pipe can block on an empty Write; a zero-length frame
					// consists only of its header on the wire.
					if err := ws.WriteHeader(peer, ws.Header{Fin: true, OpCode: opcode, Length: int64(size)}); err != nil {
						return err
					}
					if size > 0 {
						if _, err := peer.Write(control); err != nil {
							return err
						}
					}
					if opcode == ws.OpPing {
						pong, err := ws.ReadFrame(peer)
						if err != nil {
							return err
						}
						pong = ws.UnmaskFrameInPlace(pong)
						if pong.Header.OpCode != ws.OpPong || !bytes.Equal(pong.Payload, control) {
							return errors.New("unexpected pong response")
						}
					}
					return ws.WriteFrame(peer, ws.NewFrame(ws.OpBinary, true, data))
				})
				actual := make([]byte, len(data))
				if _, err := io.ReadFull(connection, actual); err != nil || !bytes.Equal(actual, data) {
					t.Fatalf("valid data after control: %v", err)
				}
			})
		}
	}
}
