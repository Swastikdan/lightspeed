// Lightspeed Nearby. The native UI owns this process through stdin/stdout.
// No local control socket or credentials are exposed to the network.
package main

import (
	"bufio"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode"
)

const port = 48372

type Peer struct {
	ID, Name, IP  string
	Known, Online bool
}
type Command struct {
	Op, ID, IP string
	Paths      []string
}
type Event struct {
	Type        string
	Text        string `json:",omitempty"`
	ID          string `json:",omitempty"`
	Hidden      bool
	Local       string
	Peers       []Peer `json:",omitempty"`
	Done, Total int64
}
type attempt struct {
	peer string
	at   time.Time
}
type Node struct {
	attempted                map[string]attempt
	dir, downloads, name, id string
	cert                     []byte
	key                      *ecdsa.PrivateKey
	emit                     func(Event)
	mu                       sync.Mutex
	saved                    map[string]Peer
	seen                     map[string]time.Time
	replies                  map[string]chan bool
	incoming                 chan struct{}
	wake, scan               chan struct{}
	udp                      *net.UDPConn
	active                   net.Conn
	activeID                 string
	hidden                   atomic.Bool
	progressAt               atomic.Int64
}

func digest(data []byte) string { return fmt.Sprintf("%x", sha256.Sum256(data)) }
func validID(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}
func label(s string) string {
	var b strings.Builder
	for _, r := range s {
		if b.Len() >= 64 {
			break
		}
		if unicode.IsPrint(r) {
			b.WriteRune(r)
		}
	}
	return strings.TrimSpace(b.String())
}
func store(path string, v any) error {
	b, e := json.Marshal(v)
	if e != nil {
		return e
	}
	f, e := os.CreateTemp(filepath.Dir(path), ".writing-")
	if e != nil {
		return e
	}
	defer os.Remove(f.Name())
	_, e = f.Write(b)
	if e == nil {
		e = f.Sync()
	}
	if err := f.Close(); e == nil {
		e = err
	}
	if e != nil {
		return e
	}
	return os.Rename(f.Name(), path)
}
func load(path string, v any) error {
	b, e := os.ReadFile(path)
	if e != nil {
		return e
	}
	return json.Unmarshal(b, v)
}
func newNode(dir, downloads, name string, emit func(Event)) (*Node, error) {
	if e := os.MkdirAll(dir, 0700); e != nil {
		return nil, e
	}
	n := &Node{dir: dir, downloads: downloads, name: label(name), emit: emit, saved: map[string]Peer{}, seen: map[string]time.Time{}, replies: map[string]chan bool{}, incoming: make(chan struct{}, 1), wake: make(chan struct{}, 1), scan: make(chan struct{}, 1)}
	var identity struct{ Key, Cert []byte }
	path := filepath.Join(dir, "identity.json")
	if e := load(path, &identity); errors.Is(e, os.ErrNotExist) {
		key, e := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
		if e != nil {
			return nil, e
		}
		tpl := &x509.Certificate{SerialNumber: big.NewInt(1), NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().AddDate(30, 0, 0), KeyUsage: x509.KeyUsageDigitalSignature}
		identity.Cert, e = x509.CreateCertificate(rand.Reader, tpl, tpl, &key.PublicKey, key)
		if e != nil {
			return nil, e
		}
		identity.Key, e = x509.MarshalECPrivateKey(key)
		if e != nil {
			return nil, e
		}
		if e = store(path, identity); e != nil {
			return nil, e
		}
	} else if e != nil {
		return nil, e
	}
	key, e := x509.ParseECPrivateKey(identity.Key)
	if e != nil {
		return nil, e
	}
	n.cert, n.key = identity.Cert, key
	n.id = digest(identity.Cert)
	if e = load(filepath.Join(dir, "devices.json"), &n.saved); e != nil && !errors.Is(e, os.ErrNotExist) {
		return nil, e
	}
	var hidden bool
	load(filepath.Join(dir, "hidden.json"), &hidden)
	n.hidden.Store(hidden)
	return n, nil
}
func (n *Node) status(text string) { n.emit(Event{Type: "status", Text: text}) }
func (n *Node) ask(text string) bool {
	id := rand.Text()
	ch := make(chan bool, 1)
	n.mu.Lock()
	n.replies[id] = ch
	n.mu.Unlock()
	defer func() { n.mu.Lock(); delete(n.replies, id); n.mu.Unlock() }()
	n.emit(Event{Type: "ask", Text: text, ID: id})
	select {
	case ok := <-ch:
		return ok
	case <-time.After(80 * time.Second):
		return false
	}
}
func (n *Node) command(c Command) {
	switch c.Op {
	case "accept", "deny":
		n.mu.Lock()
		ch := n.replies[c.ID]
		n.mu.Unlock()
		select {
		case ch <- c.Op == "accept":
		default:
		}
	case "hide", "show":
		hidden := c.Op == "hide"
		n.hidden.Store(hidden)
		if store(filepath.Join(n.dir, "hidden.json"), hidden) != nil {
			n.status("Could not save visibility")
		}
		n.list()
	case "probe":
		ip := net.ParseIP(c.IP)
		if !localIP(ip) {
			n.status("Enter a private IPv4 address")
			return
		}
		n.announce(ip, true)
	case "sync":
		n.startSync(c)
	case "unsync":
		n.stopSync(c.ID)
	case "send":
		go n.enqueue(c)
	case "retry", "discard":
		n.control(c)
	case "forget":
		n.mu.Lock()
		grants, _ := filepath.Glob(filepath.Join(n.dir, "*.grant"))
		for _, path := range grants {
			var id string
			if load(path, &id) == nil && id == c.ID {
				os.Remove(path)
			}
		}
		delete(n.saved, c.ID)
		n.signalSync()
		delete(n.seen, c.ID)
		n.persist()
		n.mu.Unlock()
		n.list()
	}
}
func (n *Node) run() error {
	listener, e := net.Listen("tcp4", fmt.Sprintf(":%d", port))
	if e != nil {
		return e
	}
	defer listener.Close()
	n.discover()
	go n.worker()
	go n.watch()
	go func() {
		for {
			c, e := listener.Accept()
			if e != nil {
				return
			}
			if n.hidden.Load() || !localIP(c.RemoteAddr().(*net.TCPAddr).IP) {
				c.Close()
				continue
			}
			select {
			case n.incoming <- struct{}{}:
				go func() { defer func() { <-n.incoming }(); defer c.Close(); n.receive(c) }()
			default:
				c.Close()
			}
		}
	}()
	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 4096), 8<<20)
	for scanner.Scan() {
		var c Command
		if json.Unmarshal(scanner.Bytes(), &c) == nil {
			n.command(c)
		}
	}
	return scanner.Err()
}
func main() {
	if len(os.Args) != 4 {
		return
	}
	var output sync.Mutex
	emit := func(ev Event) { output.Lock(); defer output.Unlock(); json.NewEncoder(os.Stdout).Encode(ev) }
	n, e := newNode(os.Args[1], os.Args[2], os.Args[3], emit)
	if e == nil {
		e = n.run()
	}
	if e != nil {
		emit(Event{Type: "status", Text: "Nearby unavailable: " + e.Error()})
		os.Exit(1)
	}
}
