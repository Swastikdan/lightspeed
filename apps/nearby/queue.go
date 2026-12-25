package main

import (
	"crypto/rand"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode"
)

type Entry struct {
	Path, Hash string
	Size       int64
	Directory  bool
}
type Offer struct {
	Sync  string `json:",omitempty"`
	ID    string
	Files []Entry
}
type Job struct {
	Target  Peer
	Offer   Offer
	Sources []string
	Hold    string
}
type stopped string

func (s stopped) Error() string { return string(s) }

// Each active hash gets its own scratch space. Hide File.WriteTo so
// io.CopyBuffer uses the supplied buffer even for regular files.
var hashBuffers = sync.Pool{New: func() any { return new([32 << 10]byte) }}

func hashInto(dst io.Writer, src io.Reader) (int64, error) {
	buf := hashBuffers.Get().(*[32 << 10]byte)
	defer hashBuffers.Put(buf)
	return io.CopyBuffer(dst, struct{ io.Reader }{src}, buf[:])
}

func hash(r io.Reader) (string, error) {
	h := sha256.New()
	_, e := hashInto(h, r)
	return fmt.Sprintf("%x", h.Sum(nil)), e
}
func fileHash(path string) (string, error) {
	f, e := os.Open(path)
	if e != nil {
		return "", e
	}
	defer f.Close()
	return hash(f)
}
func portablePath(name string) bool {
	if len(name) > 4096 || !fs.ValidPath(name) || name == "." ||
		strings.ContainsAny(name, "\\:") || strings.IndexFunc(name, unicode.IsControl) >= 0 {
		return false
	}
	// Windows can normalize away these suffixes, aliasing distinct entries.
	for part := range strings.SplitSeq(name, "/") {
		if strings.HasSuffix(part, ".") || strings.HasSuffix(part, " ") {
			return false
		}
	}
	return true
}

func (o Offer) validate() (int64, error) {
	if (o.Sync != "" && !validID(o.Sync)) || !validID(o.ID) || len(o.Files) == 0 || len(o.Files) > 50000 {
		return 0, stopped("Invalid selection")
	}
	type entryKey struct {
		name      string
		directory bool
	}
	keys := make([]entryKey, len(o.Files))
	var total int64
	for i, f := range o.Files {
		if !portablePath(f.Path) {
			return 0, stopped("Unsafe or unsupported path")
		}
		// The separator keeps descendants adjacent to their parent when sorted.
		keys[i] = entryKey{strings.ToLower(f.Path) + "/", f.Directory}
		if f.Size < 0 || f.Size > 1<<50 || f.Size > (1<<55)-total ||
			(!f.Directory && !validID(f.Hash)) || (f.Directory && (f.Size != 0 || f.Hash != "")) {
			return 0, stopped("Invalid file size or checksum")
		}
		total += f.Size
	}
	slices.SortFunc(keys, func(a, b entryKey) int { return strings.Compare(a.name, b.name) })
	for i, key := range keys[1:] {
		prev := keys[i]
		if prev.name == key.name || (!prev.directory && strings.HasPrefix(key.name, prev.name)) {
			return 0, stopped("Duplicate or conflicting path: " + strings.TrimSuffix(prev.name, "/"))
		}
	}
	return total, nil
}
func prepare(paths []string, p Peer) (Job, error) {
	j := Job{Target: p, Offer: Offer{ID: digest([]byte(rand.Text()))}}
	for _, path := range paths {
		if !filepath.IsAbs(path) {
			return j, stopped("Choose local files")
		}
		e := filepath.WalkDir(path, func(src string, d fs.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if len(j.Sources) >= 50000 {
				return stopped("Select at most 50,000 items")
			}
			info, e := d.Info()
			if e != nil {
				return e
			}
			rel, e := filepath.Rel(filepath.Dir(path), src)
			if e != nil {
				return e
			}
			f := Entry{Path: filepath.ToSlash(rel), Directory: d.IsDir()}
			if !f.Directory {
				if !info.Mode().IsRegular() {
					return stopped("Links and special files cannot be shared")
				}
				f.Size = info.Size()
				f.Hash, e = fileHash(src)
				if e != nil {
					return e
				}
			}
			j.Sources = append(j.Sources, src)
			j.Offer.Files = append(j.Offer.Files, f)
			return nil
		})
		if e != nil {
			return j, e
		}
	}
	_, e := j.Offer.validate()
	return j, e
}

// Android imports content URIs into app-private snapshots. Only these
// temporary copies belong to the queue. Never remove original source files.
func (n *Node) releaseImports(paths []string) {
	if runtime.GOOS != "android" {
		return
	}
	for _, path := range paths {
		parent := filepath.Dir(path)
		if filepath.Dir(parent) == filepath.Join(n.dir, "imports") {
			os.Remove(path)
			os.Remove(parent)
		}
	}
}
func (n *Node) enqueue(c Command) {
	p := n.peer(c.ID)
	if p.ID == "" {
		n.releaseImports(c.Paths)
		n.status("Select a nearby or saved device")
		return
	}
	n.status("Preparing files for " + p.Name)
	j, e := prepare(c.Paths, p)
	if e == nil {
		e = store(n.jobPath(j.Offer.ID), j)
	}
	if e != nil {
		n.releaseImports(c.Paths)
		n.status("Could not queue: " + e.Error())
		return
	}
	n.status("Queued for " + p.Name)
	n.signal()
}
func (n *Node) jobPath(id string) string { return filepath.Join(n.dir, id+".job") }
func (n *Node) signal() {
	select {
	case n.wake <- struct{}{}:
	default:
	}
}
func (n *Node) control(c Command) {
	if !validID(c.ID) {
		return
	}
	n.mu.Lock()
	path := n.jobPath(c.ID)
	var j Job
	e := load(path, &j)
	if e == nil {
		delete(n.attempted, c.ID)
		if c.Op == "discard" {
			e = n.finishSync(j, true)
			if e == nil {
				e = os.Remove(path)
			}
			if n.activeID == c.ID && n.active != nil {
				n.active.Close()
			}
		} else {
			j.Hold = ""
			e = store(path, j)
		}
	}
	n.mu.Unlock()
	if e != nil {
		n.status(e.Error())
	} else {
		if c.Op == "discard" {
			n.releaseImports(j.Sources)
			n.emit(Event{Type: "complete", ID: c.ID, Text: "Removed from queue"})
		}
		n.signal()
	}
}
func (n *Node) delay(j Job, p Peer) uint32 {
	n.mu.Lock()
	defer n.mu.Unlock()
	var r struct{ ID, PeerID, Pending string }
	key := j.Offer.Sync
	matches := validID(key) && load(n.rulePath(key), &r) == nil && r.ID == key && r.PeerID == j.Target.ID && r.Pending == j.Offer.ID
	elapsed := uint64(max(0, time.Since(n.attempted[j.Offer.ID].at).Milliseconds()))
	return queueDelay(key != "", p.Known && p.ID == j.Target.ID && n.saved[p.ID].Known, matches, elapsed)
}

func (n *Node) worker() {
	for {
		wait := 8 * time.Second
		paths, _ := filepath.Glob(filepath.Join(n.dir, "*.job"))
		for _, path := range paths {
			var j Job
			if load(path, &j) != nil || !validID(j.Offer.ID) || !validID(j.Target.ID) || n.jobPath(j.Offer.ID) != path {
				n.status("Cannot read saved transfer")
				continue
			}
			id := j.Offer.ID
			if j.Hold != "" {
				n.emit(Event{Type: "job", ID: id, Text: j.Target.Name + " · " + j.Hold})
				continue
			}
			p := n.peer(j.Target.ID)
			if delay := n.delay(j, p); delay != 0 {
				wait = min(wait, time.Duration(delay)*time.Millisecond)
				continue
			}
			if p.ID == "" {
				p = j.Target
			}
			n.emit(Event{Type: "job", ID: id, Text: "Sending to " + p.Name})
			e := n.send(j, p)
			n.mu.Lock()
			n.active = nil
			n.activeID = ""
			if _, missing := os.Stat(path); missing != nil {
				n.mu.Unlock()
				continue
			}
			delete(n.attempted, id)
			var stop stopped
			switch {
			case e == nil:
				if n.finishSync(j, false) == nil && os.Remove(path) == nil {
					n.releaseImports(j.Sources)
					total, _ := j.Offer.validate()
					n.emit(Event{Type: "complete", Total: total, ID: id, Text: "Sent to " + p.Name})
				}
			case errors.As(e, &stop):
				j.Hold = e.Error()
				if err := store(path, j); err != nil {
					n.status(err.Error())
				}
				n.emit(Event{Type: "job", ID: id, Text: p.Name + " · " + j.Hold})
			default:
				if n.attempted == nil {
					n.attempted = make(map[string]attempt)
				}
				n.attempted[id] = attempt{p.ID, time.Now()}
				n.emit(Event{Type: "job", ID: id, Text: "Waiting for " + p.Name + " · will retry"})
			}
			n.mu.Unlock()
		}
		select {
		case <-n.wake:
		case <-time.After(wait):
		}
	}
}
