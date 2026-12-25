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
	"strings"
	"time"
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
func hash(r io.Reader) (string, error) {
	h := sha256.New()
	_, e := io.Copy(h, r)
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
func (o Offer) validate() (int64, error) {
	if (o.Sync != "" && !validID(o.Sync)) || !validID(o.ID) || len(o.Files) == 0 || len(o.Files) > 50000 {
		return 0, stopped("Invalid selection")
	}
	seen := map[string]bool{}
	var total int64
	for _, f := range o.Files {
		key := strings.ToLower(f.Path)
		if !fs.ValidPath(f.Path) || f.Path == "." || strings.ContainsAny(f.Path, "\\:\x00") || seen[key] || len(f.Path) > 4096 {
			return 0, stopped("Unsafe or duplicate path: " + f.Path)
		}
		seen[key] = true
		if f.Size < 0 || f.Size > 1<<50 || total > 1<<55 || (!f.Directory && !validID(f.Hash)) || (f.Directory && (f.Size != 0 || f.Hash != "")) {
			return 0, stopped("Invalid file size or checksum")
		}
		total += f.Size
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
func (n *Node) worker() {
	for {
		paths, _ := filepath.Glob(filepath.Join(n.dir, "*.job"))
		for _, path := range paths {
			var j Job
			if load(path, &j) != nil {
				n.status("Cannot read saved transfer")
				continue
			}
			id := j.Offer.ID
			if j.Hold != "" {
				n.emit(Event{Type: "job", ID: id, Text: j.Target.Name + " · " + j.Hold})
				continue
			}
			p := n.peer(j.Target.ID)
			if j.Offer.Sync != "" {
				var r rule
				if !p.Known || load(n.rulePath(j.Offer.Sync), &r) != nil || r.Pending != id {
					continue
				}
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
				n.emit(Event{Type: "job", ID: id, Text: "Waiting for " + p.Name + " · will retry"})
			}
			n.mu.Unlock()
		}
		select {
		case <-n.wake:
		case <-time.After(8 * time.Second):
		}
	}
}
