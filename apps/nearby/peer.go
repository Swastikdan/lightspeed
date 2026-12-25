//go:build nativecore

package main

import (
	"crypto/ecdsa"
	"crypto/x509"
	"encoding/binary"
	"errors"
	"io"
	"net"
	"time"
)

const (
	feed = iota
	drain
	plaintext
	encrypt
	identity
)

// The protocol worker owns the TLS state. Cancellation only closes the transport.
type peerStream struct {
	net.Conn
	peerHandle
	in, out []byte
	pending []byte
}

var interrupted = errors.New("Nearby TLS interrupted")

func (s *peerStream) flush() error {
	for {
		n := s.io(drain, s.out)
		if n < 0 {
			return interrupted
		}
		if n == 0 {
			return nil
		}
		wrote, err := s.Conn.Write(s.out[:n])
		if err != nil {
			return err
		}
		if wrote != n {
			return io.ErrShortWrite
		}
	}
}
func (s *peerStream) receive() error {
	if len(s.pending) == 0 {
		n, err := s.Conn.Read(s.in)
		if n == 0 {
			if err != nil {
				return err
			}
			return io.ErrNoProgress
		}
		s.pending = s.in[:n]
	}
	n := s.io(feed, s.pending)
	if n <= 0 {
		return interrupted
	}
	s.pending = s.pending[n:]
	return s.flush()
}
func (s *peerStream) Read(b []byte) (int, error) {
	if len(b) == 0 {
		return 0, nil
	}
	for {
		n := s.io(plaintext, b)
		if n < 0 {
			return 0, interrupted
		}
		if n > 0 {
			return n, nil
		}
		if err := s.receive(); err != nil {
			return 0, err
		}
	}
}
func (s *peerStream) Write(b []byte) (int, error) {
	done := 0
	for done < len(b) {
		n := s.io(encrypt, b[done:])
		if n <= 0 {
			return done, interrupted
		}
		done += n
		if err := s.flush(); err != nil {
			return done, err
		}
	}
	return done, nil
}
func (n *Node) secure(c net.Conn, pin string) (wire, string, string, error) {
	var expected []byte
	if pin != "" {
		if !validID(pin) {
			return wire{}, "", "", stopped("Invalid identity")
		}
		expected = []byte(pin)
	}
	key, ok := n.cert.PrivateKey.(*ecdsa.PrivateKey)
	if !ok || len(n.cert.Certificate) != 1 {
		return wire{}, "", "", stopped("Invalid local identity")
	}
	der, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		return wire{}, "", "", err
	}
	handle := beginPeer(n.cert.Certificate[0], der, expected)
	clear(der)
	if !handle.valid() {
		return wire{}, "", "", stopped("Cannot load local identity")
	}
	s := &peerStream{Conn: c, peerHandle: handle, in: make([]byte, 64<<10), out: make([]byte, 64<<10)}
	c.SetDeadline(time.Now().Add(12 * time.Second))
	result := make([]byte, 68)
	err = s.flush()
	for err == nil {
		switch s.io(identity, result) {
		case 68:
			return wire{s}, string(result[:64]), approvalCode(binary.BigEndian.Uint32(result[64:])), nil
		case 0:
			err = s.receive()
		default:
			err = interrupted
		}
	}
	handle.release()
	return wire{}, "", "", err
}
