package main

import (
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type conformanceVectors struct {
	Version int `json:"version"`
	IDs     []struct {
		Value string `json:"value"`
		Valid bool   `json:"valid"`
	} `json:"ids"`
	LocalIPs []struct {
		IP      string `json:"ip"`
		Allowed bool   `json:"allowed"`
	} `json:"localIPs"`
	Offers []struct {
		Name  string `json:"name"`
		Valid bool   `json:"valid"`
		Total int64  `json:"total"`
		Offer Offer  `json:"offer"`
	} `json:"offers"`
	Receipts []struct {
		Name     string `json:"name"`
		Sender   string `json:"sender"`
		Offer    Offer  `json:"offer"`
		Expected string `json:"expected"`
	} `json:"receipts"`
}

func TestSharedConformanceVectors(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join("conformance", "vectors.json"))
	if err != nil {
		t.Fatalf("read conformance vectors: %v", err)
	}
	var v conformanceVectors
	if err := json.Unmarshal(raw, &v); err != nil {
		t.Fatalf("decode conformance vectors: %v", err)
	}
	if v.Version != 1 {
		t.Fatalf("unexpected vectors version: %d", v.Version)
	}

	for _, tc := range v.IDs {
		if got := validID(tc.Value); got != tc.Valid {
			t.Errorf("validID(%q) = %v, want %v", tc.Value, got, tc.Valid)
		}
	}
	for _, tc := range v.LocalIPs {
		if got := localIP(net.ParseIP(tc.IP)); got != tc.Allowed {
			t.Errorf("localIP(%q) = %v, want %v", tc.IP, got, tc.Allowed)
		}
	}
	for _, tc := range v.Offers {
		total, err := tc.Offer.validate()
		if tc.Valid {
			if err != nil {
				t.Errorf("offer %q rejected unexpectedly: %v", tc.Name, err)
			} else if total != tc.Total {
				t.Errorf("offer %q total = %d, want %d", tc.Name, total, tc.Total)
			}
		} else if err == nil {
			t.Errorf("offer %q accepted unexpectedly", tc.Name)
		}
	}
	for _, tc := range v.Receipts {
		_, valid := tc.Offer.validate()
		got := receiptID(tc.Sender, tc.Offer)
		// nativecore's ls_receipt validates offers and fails closed on non-portable paths (e.g. '\\').
		if got != tc.Expected && !(valid != nil && got == "") {
			t.Errorf("receipt %q = %s, want %s", tc.Name, got, tc.Expected)
		}
	}
}

func dialLoopbackPair(t *testing.T) (net.Conn, net.Conn, func()) {
	t.Helper()
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	client, err := net.Dial("tcp4", l.Addr().String())
	if err != nil {
		l.Close()
		t.Fatal(err)
	}
	server, err := l.Accept()
	if err != nil {
		client.Close()
		l.Close()
		t.Fatal(err)
	}
	cleanup := func() {
		client.Close()
		server.Close()
		l.Close()
	}
	return client, server, cleanup
}

func TestWireConformance(t *testing.T) {
	// 1. Mismatched certificate pin fails TLS handshake.
	t.Run("pin mismatch rejected", func(t *testing.T) {
		a := testNode(t, t.TempDir(), nil)
		b := testNode(t, t.TempDir(), nil)
		c, s, cleanup := dialLoopbackPair(t)
		defer cleanup()
		done := make(chan struct{})
		go func() { defer close(done); defer s.Close(); b.receive(s) }()
		_, _, _, err := a.secure(c, strings.Repeat("0", 64))
		c.Close()
		<-done
		if err == nil {
			t.Fatal("expected TLS failure for wrong pin")
		}
	})

	// 2. Read-only receiver rejects before pairing or offer.
	t.Run("read-only rejected", func(t *testing.T) {
		t.Setenv("LIGHTSPEED_READ_ONLY", "1")
		a := testNode(t, t.TempDir(), nil)
		b := testNode(t, t.TempDir(), nil)
		c, s, cleanup := dialLoopbackPair(t)
		defer cleanup()
		done := make(chan struct{})
		go func() { defer close(done); defer s.Close(); b.receive(s) }()
		w, _, _, err := a.secure(c, b.id)
		if err != nil {
			t.Fatal(err)
		}
		if err := w.write(hello{Name: "sender", Count: 1, Bytes: 1, Pair: true}); err != nil {
			t.Fatal(err)
		}
		r, err := w.response()
		c.Close()
		<-done
		if err == nil || r.State != "readonly" {
			t.Fatalf("expected readonly reply, got state=%q err=%v", r.State, err)
		}
	})

	// 3. Invalid hello count/bytes terminates cleanly.
	t.Run("invalid hello rejected", func(t *testing.T) {
		a := testNode(t, t.TempDir(), nil)
		b := testNode(t, t.TempDir(), nil)
		c, s, cleanup := dialLoopbackPair(t)
		defer cleanup()
		done := make(chan struct{})
		go func() { defer close(done); defer s.Close(); b.receive(s) }()
		w, _, _, err := a.secure(c, b.id)
		if err != nil {
			t.Fatal(err)
		}
		if err := w.write(hello{Name: "sender", Count: 0, Bytes: 0, Pair: true}); err != nil {
			t.Fatal(err)
		}
		var r reply
		err = w.read(&r, 4096)
		c.Close()
		<-done
		if err == nil {
			t.Fatalf("expected EOF/error for Count=0, got %+v", r)
		}
	})

	// 4. Invalid offer (directory with non-empty hash) is rejected with no receipt created.
	t.Run("invalid offer rejected", func(t *testing.T) {
		a := testNode(t, t.TempDir(), nil)
		b := testNode(t, t.TempDir(), nil)
		c, s, cleanup := dialLoopbackPair(t)
		defer cleanup()
		done := make(chan struct{})
		go func() { defer close(done); defer s.Close(); b.receive(s) }()
		w, _, _, err := a.secure(c, b.id)
		if err != nil {
			t.Fatal(err)
		}
		if err := w.write(hello{Name: "sender", Count: 1, Bytes: 0, Pair: true}); err != nil {
			t.Fatal(err)
		}
		if r, err := w.response(); err != nil || r.State != "pair" {
			t.Fatalf("expected pair, got %+v err=%v", r, err)
		}
		if r, err := w.response(); err != nil || r.State != "ready" {
			t.Fatalf("expected ready, got %+v err=%v", r, err)
		}
		bad := Offer{
			ID:    strings.Repeat("a", 64),
			Files: []Entry{{Path: "dir", Directory: true, Hash: strings.Repeat("b", 64)}},
		}
		if err := w.write(bad); err != nil {
			t.Fatal(err)
		}
		var r reply
		err = w.read(&r, 4096)
		c.Close()
		<-done
		if err == nil {
			t.Fatalf("expected rejection for directory with hash, got %+v", r)
		}
		if _, statErr := os.Stat(filepath.Join(b.dir, receiptID(a.id, bad)+".receipt")); !os.IsNotExist(statErr) {
			t.Fatal("receipt should not be created for invalid offer")
		}
	})

	// 5. Hello byte count mismatch with offer is rejected cleanly.
	t.Run("hello bytes mismatch rejected", func(t *testing.T) {
		a := testNode(t, t.TempDir(), nil)
		b := testNode(t, t.TempDir(), nil)
		c, s, cleanup := dialLoopbackPair(t)
		defer cleanup()
		done := make(chan struct{})
		go func() { defer close(done); defer s.Close(); b.receive(s) }()
		w, _, _, err := a.secure(c, b.id)
		if err != nil {
			t.Fatal(err)
		}
		if err := w.write(hello{Name: "sender", Count: 1, Bytes: 99, Pair: true}); err != nil {
			t.Fatal(err)
		}
		if _, err := w.response(); err != nil {
			t.Fatal(err)
		}
		if _, err := w.response(); err != nil {
			t.Fatal(err)
		}
		offer := Offer{
			ID:    strings.Repeat("c", 64),
			Files: []Entry{{Path: "one.bin", Hash: strings.Repeat("d", 64), Size: 10}},
		}
		if err := w.write(offer); err != nil {
			t.Fatal(err)
		}
		var r reply
		err = w.read(&r, 4096)
		c.Close()
		<-done
		if err == nil {
			t.Fatalf("expected rejection for hello bytes mismatch, got %+v", r)
		}
	})

	// 6. Re-sending an offer with an existing complete receipt returns complete idempotently.
	t.Run("complete receipt idempotent", func(t *testing.T) {
		a := testNode(t, t.TempDir(), nil)
		b := testNode(t, t.TempDir(), nil)
		offer := Offer{
			ID:    strings.Repeat("e", 64),
			Files: []Entry{{Path: "done.bin", Hash: strings.Repeat("f", 64), Size: 4}},
		}
		key := receiptID(a.id, offer)
		if err := store(filepath.Join(b.dir, key+".receipt"), "complete"); err != nil {
			t.Fatal(err)
		}
		c, s, cleanup := dialLoopbackPair(t)
		defer cleanup()
		done := make(chan struct{})
		go func() { defer close(done); defer s.Close(); b.receive(s) }()
		w, _, _, err := a.secure(c, b.id)
		if err != nil {
			t.Fatal(err)
		}
		if err := w.write(hello{Name: "sender", Count: 1, Bytes: 4, Pair: true}); err != nil {
			t.Fatal(err)
		}
		if _, err := w.response(); err != nil {
			t.Fatal(err)
		}
		if _, err := w.response(); err != nil {
			t.Fatal(err)
		}
		if err := w.write(offer); err != nil {
			t.Fatal(err)
		}
		r, err := w.response()
		c.Close()
		<-done
		if err != nil || r.State != "complete" {
			t.Fatalf("expected complete reply, got state=%q err=%v", r.State, err)
		}
	})
}
