package main

import (
	"fmt"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// Compiled for Darwin in a temporary directory alongside the production Go peer.
func TestInterop(t *testing.T) {
	base := os.Getenv("NEARBY_TEST_ROOT")
	if base == "" {
		t.Skip()
	}
	node := testNode(t, filepath.Join(base, "peer"), func(e Event) {
		if e.Type == "ask" {
			fmt.Println(e.Text)
		}
	})
	other := testNode(t, filepath.Join(base, "mac"), nil)
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	fmt.Println(node.id, l.Addr().(*net.TCPAddr).Port, other.id)
	c, err := l.Accept()
	if err != nil {
		t.Fatal(err)
	}
	node.receive(c)
	c.Close()
	var port int
	if _, err = fmt.Scanln(&port); err != nil {
		t.Fatal(err)
	}
	target := Peer{ID: other.id, IP: "127.0.0.1", Name: "Mac"}
	j, err := prepare([]string{filepath.Join(base, "旅行 & photos")}, target)
	if err != nil {
		t.Fatal(err)
	}
	fmt.Println(receiptID(node.id, j.Offer))
	for i := 0; i < 2; i++ {
		conn, e := net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", port), 5*time.Second)
		if e != nil {
			t.Fatal(e)
		}
		original := node.emit
		if i == 0 {
			node.emit = func(ev Event) {
				if ev.Type == "progress" {
					conn.Close()
				}
				original(ev)
			}
		}
		start := time.Now()
		err = node.transmit(conn, j, target)
		conn.Close()
		node.emit = original
		if i == 0 && err == nil {
			t.Fatal("expected interruption")
		}
		if i == 1 && err != nil {
			t.Fatal(err)
		}
		if i == 1 {
			fmt.Println("Go to Swift", time.Since(start))
		}
	}
}
