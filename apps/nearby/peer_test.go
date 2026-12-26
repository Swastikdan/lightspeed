//go:build nativecore

package main

import (
	"bytes"
	"fmt"
	"io"
	"net"
	"strings"
	"testing"

	"lightspeed/nearby/internal/legacy"
)

func TestMixedTLS(t *testing.T) {
	a := testNode(t, t.TempDir(), nil)
	b := testNode(t, t.TempDir(), nil)
	for _, serverNative := range []bool{false, true} {
		for _, badPin := range []bool{false, true} {
			t.Run(fmt.Sprintf("nativeServer=%t/badPin=%t", serverNative, badPin), func(t *testing.T) {
				listen, err := net.Listen("tcp4", "127.0.0.1:0")
				if err != nil {
					t.Fatal(err)
				}
				defer listen.Close()
				client, err := net.Dial("tcp4", listen.Addr().String())
				if err != nil {
					t.Fatal(err)
				}
				defer client.Close()
				server, err := listen.Accept()
				if err != nil {
					t.Fatal(err)
				}
				defer server.Close()
				accept, dial := a.referenceSecure, b.secure
				if serverNative {
					accept, dial = a.secure, b.referenceSecure
				}
				payload := bytes.Repeat([]byte("元data"), 100003)
				type result struct {
					id, code string
					err      error
				}
				done := make(chan result, 1)
				go func() {
					defer server.Close()
					s, id, code, e := accept(server, "")
					if e == nil {
						defer s.release()
						data := make([]byte, len(payload))
						if _, e = io.ReadFull(s, data); e == nil {
							_, e = s.Write(data)
						}
					}
					done <- result{id, code, e}
				}()
				pin := a.id
				if badPin {
					pin = strings.Repeat("0", 64)
				}
				c, id, code, e := dial(client, pin)
				if badPin {
					client.Close()
					if e == nil {
						c.release()
						t.Fatal("accepted mismatched certificate")
					}
					if (<-done).err == nil {
						t.Fatal("expected rejection")
					}
					return
				}
				if e != nil {
					t.Fatal(e)
				}
				defer c.release()
				if _, err = c.Write(payload); err != nil {
					t.Fatal(err)
				}
				data := make([]byte, len(payload))
				if _, err = io.ReadFull(c, data); err != nil {
					t.Fatal(err)
				}
				got := <-done
				if got.err != nil || got.id != b.id || id != a.id || got.code != code || len(code) != 6 || !bytes.Equal(payload, data) {
					t.Fatal("mutual identity, comparison code or body mismatch", got.err)
				}
			})
		}
	}
}

func (n *Node) referenceSecure(c net.Conn, pin string) (wire, string, string, error) {
	conn, id, code, err := legacy.Secure(c, pin, n.cert, n.key)
	return wire{conn}, id, code, err
}
