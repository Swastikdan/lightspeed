package main

import (
	"bytes"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func testNode(t *testing.T, dir string, observe func(Event)) *Node {
	t.Helper()
	var node *Node
	var e error
	node, e = newNode(filepath.Join(dir, "private"), filepath.Join(dir, "downloads"), "test device", func(ev Event) {
		if observe != nil {
			observe(ev)
		}
		if ev.Type == "ask" {
			node.command(Command{Op: "accept", ID: ev.ID})
		}
	})
	if e != nil {
		t.Fatal(e)
	}
	return node
}

func exchange(t *testing.T, a, b *Node, j Job, cut bool) error {
	t.Helper()
	l, e := net.Listen("tcp4", "127.0.0.1:0")
	if e != nil {
		t.Fatal(e)
	}
	defer l.Close()
	c, e := net.Dial("tcp4", l.Addr().String())
	if e != nil {
		t.Fatal(e)
	}
	server, e := l.Accept()
	if e != nil {
		t.Fatal(e)
	}
	done := make(chan bool)
	go func() { defer close(done); defer server.Close(); b.receive(server) }()
	old := a.emit
	if cut {
		a.emit = func(ev Event) {
			old(ev)
			if ev.Type == "progress" {
				c.Close()
			}
		}
	}
	e = a.transmit(c, j, j.Target)
	c.Close()
	<-done
	a.emit = old
	return e
}

func TestRecovery(t *testing.T) {
	first, second := t.TempDir(), t.TempDir()
	a, b := testNode(t, first, nil), testNode(t, second, nil)
	dir := filepath.Join(t.TempDir(), "旅行")
	if e := os.MkdirAll(filepath.Join(dir, "empty"), 0700); e != nil {
		t.Fatal(e)
	}
	content := bytes.Repeat([]byte("payload"), 500000)
	file := filepath.Join(dir, "item.bin")
	if e := os.WriteFile(file, content, 0600); e != nil {
		t.Fatal(e)
	}
	if e := os.WriteFile(filepath.Join(dir, "zero"), nil, 0600); e != nil {
		t.Fatal(e)
	}
	j, e := prepare([]string{dir}, Peer{ID: b.id, IP: "127.0.0.1", Name: b.name})
	if e != nil {
		t.Fatal(e)
	}
	path := a.jobPath(j.Offer.ID)
	if e = store(path, j); e != nil {
		t.Fatal(e)
	}
	if e = exchange(t, a, b, j, true); e == nil {
		t.Fatal("drop expected")
	}
	key := receiptID(a.id, j.Offer)
	part := filepath.Join(b.downloads, ".lightspeed-"+key+".partial", "旅行", "item.bin")
	info, e := os.Stat(part)
	if e != nil || info.Size() < 1 || info.Size() >= int64(len(content)) {
		t.Fatal("missing partial", e)
	}
	if e = load(path, &j); e != nil {
		t.Fatal(e)
	}
	var sent []int64
	a = testNode(t, first, func(ev Event) {
		if ev.Type == "ask" {
			t.Error("unexpected second pairing")
		}
		if ev.Type == "progress" {
			sent = append(sent, ev.Done)
		}
	})
	b = testNode(t, second, func(ev Event) {
		if ev.Type == "ask" {
			t.Error("unexpected second approval")
		}
	})
	if e = exchange(t, a, b, j, false); e != nil {
		t.Fatal(e)
	}
	if len(sent) == 0 || sent[0] <= info.Size() {
		t.Fatal("did not resume", sent)
	}
	if e = exchange(t, a, b, j, false); e != nil {
		t.Fatal(e)
	}
	files, e := os.ReadDir(b.downloads)
	if e != nil || len(files) != 1 {
		t.Fatal("duplicate batch")
	}
	received, e := os.ReadFile(filepath.Join(b.downloads, files[0].Name(), "旅行", "item.bin"))
	if e != nil || !bytes.Equal(content, received) {
		t.Fatal("corrupt result")
	}
}

// Small files are announced in groups. Mix in large files, partials and a refusal.
func TestGroups(t *testing.T) {
	a, b := testNode(t, t.TempDir(), nil), testNode(t, t.TempDir(), nil)
	dir := filepath.Join(t.TempDir(), "selection")
	want := map[string][]byte{}
	for i := range 400 {
		size := i * 9
		if i%90 == 0 {
			size = smallFile + 1000 + i
		}
		name := filepath.Join(fmt.Sprintf("part %d", i/100), fmt.Sprintf("file-%d", i))
		data := bytes.Repeat([]byte{byte(i), byte(i >> 8), 3}, size/3+1)[:size]
		want[name] = data
		os.MkdirAll(filepath.Dir(filepath.Join(dir, name)), 0700)
		if e := os.WriteFile(filepath.Join(dir, name), data, 0600); e != nil {
			t.Fatal(e)
		}
	}
	j, e := prepare([]string{dir}, Peer{ID: b.id})
	if e != nil {
		t.Fatal(e)
	}
	key := receiptID(a.id, j.Offer)
	stage := filepath.Join(b.downloads, ".lightspeed-"+key+".partial", "selection", "part 0")
	os.MkdirAll(filepath.Join(stage, "file-60"), 0700)
	os.WriteFile(filepath.Join(stage, "file-50"), want[filepath.Join("part 0", "file-50")][:200], 0600)
	os.WriteFile(filepath.Join(stage, "file-51"), make([]byte, 100), 0600)
	os.WriteFile(filepath.Join(stage, "file-52"), make([]byte, 9000), 0600)
	var stop stopped
	if e = exchange(t, a, b, j, false); !errors.As(e, &stop) || !strings.Contains(e.Error(), "could not save") {
		t.Fatal("refusal", e)
	}
	os.Remove(filepath.Join(stage, "file-60"))
	if e = exchange(t, a, b, j, false); e != nil {
		t.Fatal(e)
	}
	final := filepath.Join(b.downloads, "Lightspeed-"+key[:16], "selection")
	for name, data := range want {
		if got, e := os.ReadFile(filepath.Join(final, name)); e != nil || !bytes.Equal(got, data) {
			t.Fatal(name, e)
		}
	}
	for bytes, text := range map[int64]string{1: "1 byte", 999: "999 bytes", 1_500_000: "1.5 MB", 999_999: "1.0 MB"} {
		if got := sizeLabel(bytes); got != text {
			t.Errorf("size %d = %q, want %q", bytes, got, text)
		}
	}
}
func TestChangedSourceAndPartial(t *testing.T) {
	a, b := testNode(t, t.TempDir(), nil), testNode(t, t.TempDir(), nil)
	file := filepath.Join(t.TempDir(), "test")
	content := bytes.Repeat([]byte{8}, 2<<20)
	os.WriteFile(file, content, 0600)
	j, e := prepare([]string{file}, Peer{ID: b.id})
	if e != nil {
		t.Fatal(e)
	}
	if exchange(t, a, b, j, true) == nil {
		t.Fatal("drop expected")
	}
	key := receiptID(a.id, j.Offer)
	part := filepath.Join(b.downloads, ".lightspeed-"+key+".partial", "test")
	if e = os.WriteFile(part, []byte("bad"), 0600); e != nil {
		t.Fatal(e)
	}
	os.WriteFile(file, bytes.Repeat([]byte{7}, len(content)), 0600)
	var stop stopped
	if e = exchange(t, a, b, j, false); !errors.As(e, &stop) || !strings.Contains(e.Error(), "Source changed") {
		t.Fatal(e)
	}
	os.WriteFile(file, content, 0600)
	if e = exchange(t, a, b, j, false); e != nil {
		t.Fatal(e)
	}
}
func TestIdentityAndPaths(t *testing.T) {
	a, b, c := testNode(t, t.TempDir(), nil), testNode(t, t.TempDir(), nil), testNode(t, t.TempDir(), nil)
	j, e := prepare([]string{t.TempDir()}, Peer{ID: b.id})
	if e != nil {
		t.Fatal(e)
	}
	if exchange(t, a, c, j, false) == nil {
		t.Fatal("wrong destination")
	}
	for _, s := range []string{"../x", "/root", "x/../y", "x\\y", "C:/x", "."} {
		j.Offer.Files[0].Path = s
		if _, e = j.Offer.validate(); e == nil {
			t.Errorf("accepted %s", s)
		}
	}
}

func TestDenialAndReadOnly(t *testing.T) {
	a, b := testNode(t, t.TempDir(), nil), testNode(t, t.TempDir(), nil)
	j, e := prepare([]string{t.TempDir()}, Peer{ID: b.id})
	if e != nil {
		t.Fatal(e)
	}
	b.emit = func(ev Event) {
		if ev.Type == "ask" {
			b.command(Command{Op: "deny", ID: ev.ID})
		}
	}
	var stop stopped
	if e = exchange(t, a, b, j, false); !errors.As(e, &stop) {
		t.Fatalf("denial: %v", e)
	}
	t.Setenv("LIGHTSPEED_READ_ONLY", "1")
	if e = exchange(t, a, b, j, false); !errors.As(e, &stop) || !strings.Contains(e.Error(), "read-only") {
		t.Fatalf("read-only: %v", e)
	}
	if _, e = os.Stat(b.downloads); !os.IsNotExist(e) {
		t.Fatal("unexpected publication")
	}
}
func TestQueueControls(t *testing.T) {
	dir := t.TempDir()
	a, b := testNode(t, dir, nil), testNode(t, t.TempDir(), nil)
	a.remember(Peer{ID: b.id, Name: "phone", IP: "192.168.1.15"})
	a = testNode(t, dir, nil)
	a.enqueue(Command{ID: b.id, Paths: []string{t.TempDir()}})
	paths, _ := filepath.Glob(filepath.Join(a.dir, "*.job"))
	if len(paths) != 1 {
		t.Fatal(paths)
	}
	var j Job
	if load(paths[0], &j) != nil || j.Target.ID != b.id {
		t.Fatal("wrong target")
	}
	a.command(Command{Op: "discard", ID: j.Offer.ID})
	if _, e := os.Stat(paths[0]); !os.IsNotExist(e) {
		t.Fatal("queue item not removed")
	}
	a.command(Command{Op: "hide"})
	if !testNode(t, dir, nil).hidden.Load() {
		t.Fatal("visibility not saved")
	}
}

func TestSyncChanges(t *testing.T) {
	a, b := testNode(t, t.TempDir(), nil), testNode(t, t.TempDir(), nil)
	p := Peer{ID: b.id, Name: "Phone", Known: true}
	a.remember(p)
	dir := t.TempDir()
	src := filepath.Join(dir, "note.txt")
	os.WriteFile(src, []byte("first"), 0600)
	a.startSync(Command{ID: b.id, Paths: []string{dir}})
	paths, _ := filepath.Glob(filepath.Join(a.dir, "*.sync"))
	if len(paths) != 1 {
		t.Fatal(paths)
	}
	var r rule
	run := func(want int) {
		if e := load(paths[0], &r); e != nil {
			t.Fatal(e)
		}
		if e := a.scanRule(r, p); e != nil {
			t.Fatal(e)
		}
		if e := load(paths[0], &r); e != nil {
			t.Fatal(e)
		}
		if want == 0 && r.Pending == "" {
			return
		}
		var j Job
		if e := load(a.jobPath(r.Pending), &j); e != nil {
			t.Fatal(e)
		}
		if len(j.Sources) != want {
			t.Fatal(j)
		}
		if e := exchange(t, a, b, j, false); e != nil {
			t.Fatal(e)
		}
		if e := a.finishSync(j, false); e != nil {
			t.Fatal(e)
		}
	}
	run(2)
	run(0)
	dest := filepath.Join(b.downloads, syncFolder(a.id, r.ID), filepath.Base(dir), "note.txt")
	if e := os.WriteFile(dest, []byte("local"), 0600); e != nil {
		t.Fatal(e)
	}
	os.WriteFile(src, []byte("second"), 0600)
	run(1)
	old, _ := filepath.Glob(dest + ".previous-*")
	if len(old) != 1 {
		t.Fatal(old)
	}
	data, _ := os.ReadFile(old[0])
	if string(data) != "local" {
		t.Fatal("lost edit")
	}
	os.Remove(src)
	run(0)
	data, _ = os.ReadFile(dest)
	if string(data) != "second" {
		t.Fatal("lost copy")
	}
	a.stopSync(r.ID)
	if _, e := os.Stat(paths[0]); !os.IsNotExist(e) {
		t.Fatal("rule survived")
	}
}

func TestEdgeCasesAndValidation(t *testing.T) {
	if validID("") || validID(strings.Repeat("A", 64)) || validID(strings.Repeat("a", 63)) {
		t.Fatal("validID accepted malformed ID")
	}
	if !validID(strings.Repeat("a", 64)) {
		t.Fatal("validID rejected valid lowercase hex ID")
	}
	if got := label("hi\x00\n\tthere"); got != "hithere" {
		t.Fatalf("label did not strip control chars: %q", got)
	}
	if len(label(strings.Repeat("x", 200))) > 64 {
		t.Fatal("label exceeded 64-byte bound")
	}
	for _, okIP := range []string{"127.0.0.1", "10.0.0.1", "172.16.0.1", "192.168.1.5", "169.254.1.2"} {
		if !localIP(net.ParseIP(okIP)) {
			t.Errorf("expected localIP(%s) == true", okIP)
		}
	}
	for _, badIP := range []string{"8.8.8.8", "0.0.0.0", "224.0.0.1", "::1", "not-an-ip"} {
		if localIP(net.ParseIP(badIP)) {
			t.Errorf("expected localIP(%s) == false", badIP)
		}
	}
	validHash := strings.Repeat("b", 64)
	base := Offer{ID: strings.Repeat("a", 64)}
	badOffers := []Offer{
		base,
		{ID: base.ID, Sync: "invalid", Files: []Entry{{Path: "dir", Directory: true}}},
		{ID: base.ID, Files: []Entry{{Path: "dir", Directory: true, Size: 1}}},
		{ID: base.ID, Files: []Entry{{Path: "dir", Directory: true, Hash: validHash}}},
		{ID: base.ID, Files: []Entry{{Path: "file", Hash: "bad"}}},
		{ID: base.ID, Files: []Entry{{Path: "A.txt", Hash: validHash}, {Path: "a.txt", Hash: validHash}}},
	}
	for _, bad := range badOffers {
		if _, err := bad.validate(); err == nil {
			t.Errorf("accepted invalid offer: %+v", bad)
		}
	}
}

func TestQueueEligibility(t *testing.T) {
	n := &Node{dir: t.TempDir()}
	p := Peer{ID: digest([]byte("destination")), Known: true}
	n.saved = map[string]Peer{p.ID: p}
	j := Job{Target: p, Offer: Offer{ID: digest(nil), Sync: digest([]byte("rule"))}}
	r := rule{ID: j.Offer.Sync, PeerID: p.ID, Pending: j.Offer.ID}
	check := func(expected bool) {
		t.Helper()
		if err := store(n.rulePath(j.Offer.Sync), r); err != nil {
			t.Fatal(err)
		}
		if (n.delay(j, p) == 0) != expected {
			t.Fatalf("unexpected queue decision for %+v", r)
		}
	}
	check(true)
	r.PeerID = digest([]byte("other"))
	check(false)
	r.PeerID = p.ID
	r.ID = digest(nil)
	check(false)
	r.ID = j.Offer.Sync
	r.Pending = ""
	check(false)
	r.Pending = j.Offer.ID
	delete(n.saved, p.ID)
	check(false)
	p.Known = false
	check(false)
	j.Offer.Sync = ""
	if n.delay(j, p) != 0 {
		t.Fatal("manual pairing blocked")
	}
	n.attempted = map[string]attempt{j.Offer.ID: {p.ID, time.Now()}}
	if n.delay(j, p) == 0 {
		t.Fatal("unrelated wake must not retry")
	}
	if !validFrame(4096, 4096) || validFrame(0, 4096) || validFrame(4097, 4096) || peerReturned(false, 9999) || !peerReturned(true, 0) {
		t.Fatal("invalid wire or discovery boundary")
	}
}
