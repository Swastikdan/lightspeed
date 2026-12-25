// Package legacy supplies the independent Go peer for interoperability tests.
// The Windows nativecore executable has no dependency on this package.
package legacy

import (
	"crypto/ecdsa"
	"crypto/sha256"
	"crypto/tls"
	"encoding/binary"
	"errors"
	"fmt"
	"net"
	"time"
)

func digest(data []byte) string { return fmt.Sprintf("%x", sha256.Sum256(data)) }

func Secure(c net.Conn, pin string, cert []byte, key *ecdsa.PrivateKey) (net.Conn, string, string, error) {
	cfg := &tls.Config{Certificates: []tls.Certificate{{Certificate: [][]byte{cert}, PrivateKey: key}}, MinVersion: tls.VersionTLS13}
	c.SetDeadline(time.Now().Add(12 * time.Second))
	var conn *tls.Conn
	if pin == "" {
		cfg.ClientAuth = tls.RequireAnyClientCert
		conn = tls.Server(c, cfg)
	} else {
		// Nearby uses exact certificate pins instead of public DNS identities.
		cfg.InsecureSkipVerify = true
		cfg.VerifyConnection = func(s tls.ConnectionState) error {
			if len(s.PeerCertificates) != 1 || digest(s.PeerCertificates[0].Raw) != pin {
				return errors.New("Device identity changed")
			}
			return nil
		}
		conn = tls.Client(c, cfg)
	}
	if e := conn.Handshake(); e != nil {
		return nil, "", "", e
	}
	state := conn.ConnectionState()
	material, e := state.ExportKeyingMaterial("lightspeed-nearby-1", nil, 4)
	if e != nil {
		return nil, "", "", e
	}
	return conn, digest(state.PeerCertificates[0].Raw), fmt.Sprintf("%06d", binary.BigEndian.Uint32(material)%1000000), nil
}
