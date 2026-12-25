package main

import (
	"crypto/rand"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// A rule advances only after the receiving device confirms publication.
type rule struct {
	ID, PeerID, Folder string
	Delivered          map[string]Entry
	Pending            string
}

func (n *Node) rulePath(id string) string { return filepath.Join(n.dir, id+".sync") }
func (n *Node) startSync(c Command) {
	p := n.peer(c.ID)
	if !p.Known || len(c.Paths) != 1 {
		n.status("Pair the device first")
		return
	}
	dir, err := filepath.EvalSymlinks(c.Paths[0])
	info, e := os.Stat(dir)
	if err != nil || e != nil || !filepath.IsAbs(dir) || !info.IsDir() {
		n.status("Select a local folder")
		return
	}
	for _, protected := range []string{n.downloads, n.dir} {
		rel, _ := filepath.Rel(dir, protected)
		if rel != "" && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
			n.status("Choose a subfolder outside Lightspeed state and incoming transfers")
			return
		}
	}
	if strings.Contains(strings.ToLower(filepath.ToSlash(dir)), "/lightspeed-sync-") || strings.HasPrefix(dir+string(filepath.Separator), n.dir+string(filepath.Separator)) {
		n.status("Cannot sync received folders back")
		return
	}
	id := digest([]byte(c.ID + "\n" + dir))
	n.mu.Lock()
	defer n.mu.Unlock()
	if _, e = os.Stat(n.rulePath(id)); e == nil {
		n.status("Already syncing this folder")
		return
	}
	r := rule{ID: id, PeerID: p.ID, Folder: dir, Delivered: map[string]Entry{}}
	if e = store(n.rulePath(id), r); e != nil {
		n.status(e.Error())
		return
	}
	n.signalSync()
}
func (n *Node) signalSync() {
	select {
	case n.scan <- struct{}{}:
	default:
	}
}
func (n *Node) stopSync(id string) {
	if !validID(id) {
		return
	}
	n.mu.Lock()
	var r rule
	path := n.rulePath(id)
	if load(path, &r) != nil || os.Remove(path) != nil {
		n.mu.Unlock()
		return
	}
	n.mu.Unlock()
	if r.Pending != "" {
		n.control(Command{Op: "discard", ID: r.Pending})
	}
	n.emit(Event{Type: "unsync", ID: id})
}
func (n *Node) watch() {
	for {
		paths, _ := filepath.Glob(filepath.Join(n.dir, "*.sync"))
		for _, path := range paths {
			var r rule
			if load(path, &r) != nil || !validID(r.ID) || n.rulePath(r.ID) != path {
				continue
			}
			p := n.peer(r.PeerID)
			if !p.Known {
				n.stopSync(r.ID)
				continue
			}
			text := r.Folder + " → " + p.Name
			n.emit(Event{Type: "sync", ID: r.ID, Text: text})
			if r.Pending == "" {
				if e := n.scanRule(r, p); e != nil {
					n.status("Sync: " + e.Error())
				}
			}
		}
		select {
		case <-n.scan:
		case <-time.After(time.Minute):
		}
	}
}
func (n *Node) scanRule(r rule, p Peer) error {
	info, e := os.Lstat(r.Folder)
	if e != nil {
		return e
	}
	if !info.IsDir() {
		return errors.New("Folder unavailable")
	}
	j, e := prepare([]string{r.Folder}, p)
	if e != nil {
		return e
	}
	j.Offer.Sync = r.ID
	mask, e := syncMask(j.Offer, r.Delivered)
	if e != nil {
		return e
	}
	var entries []Entry
	var sources []string
	for i, f := range j.Offer.Files {
		if mask[i] != 0 {
			entries = append(entries, f)
			sources = append(sources, j.Sources[i])
		}
	}
	if len(entries) == 0 {
		return nil
	}
	j.Sources = sources
	j.Offer.Files = entries
	n.mu.Lock()
	defer n.mu.Unlock()
	var current rule
	if load(n.rulePath(r.ID), &current) != nil || current.ID != r.ID || current.PeerID != p.ID || current.Pending != "" || !n.saved[p.ID].Known {
		return nil
	}
	r.Pending = j.Offer.ID
	if e = store(n.jobPath(r.Pending), j); e != nil {
		return e
	}
	if e = store(n.rulePath(r.ID), r); e != nil {
		os.Remove(n.jobPath(r.Pending))
		return e
	}
	n.signal()
	return nil
}

// Called under mu. A discarded update stops its rule to avoid retry loops.
func (n *Node) finishSync(j Job, discard bool) error {
	id := j.Offer.Sync
	if id == "" {
		return nil
	}
	if !validID(id) {
		return errors.New("Invalid sync rule")
	}
	var r rule
	path := n.rulePath(id)
	if e := load(path, &r); e != nil {
		if os.IsNotExist(e) {
			return nil
		}
		return e
	}
	if r.ID != id || r.PeerID != j.Target.ID || r.Pending != j.Offer.ID {
		return nil
	}
	if discard {
		n.emit(Event{Type: "unsync", ID: id})
		return os.Remove(path)
	}
	if r.Delivered == nil {
		r.Delivered = map[string]Entry{}
	}
	for _, f := range j.Offer.Files {
		r.Delivered[f.Path] = f
	}
	r.Pending = ""
	return store(path, r)
}

// Move verified changes into a stable per-pair folder. Preserve every
// replaced version, including edits made locally on the receiving device.
func (n *Node) publishSync(o Offer, key, folder string) error {
	root, e := os.OpenRoot(n.downloads)
	if e != nil {
		return e
	}
	defer root.Close()
	if e = root.Mkdir(folder, 0700); e != nil && !os.IsExist(e) {
		return e
	}
	dest, e := openDir(root, folder)
	if e != nil {
		return e
	}
	defer dest.Close()
	stage := ".lightspeed-" + key + ".partial"
	for _, item := range o.Files {
		path, e := filepath.Localize(item.Path)
		if e != nil {
			return e
		}
		if item.Directory {
			if e = dest.MkdirAll(path, 0700); e != nil {
				return e
			}
			continue
		}
		if e = dest.MkdirAll(filepath.Dir(path), 0700); e != nil {
			return e
		}
		if st, err := dest.Lstat(path); err == nil {
			if !st.Mode().IsRegular() {
				return fmt.Errorf("Destination conflict at %s", path)
			}
			file, err := dest.Open(path)
			if err != nil {
				return err
			}
			h, err := hash(file)
			file.Close()
			if err != nil {
				return err
			}
			if h == item.Hash {
				root.Remove(filepath.Join(stage, path))
				continue
			}
			if e = dest.Rename(path, path+".previous-"+rand.Text()); e != nil {
				return e
			}
		} else if !os.IsNotExist(err) {
			return err
		}
		if e = root.Rename(filepath.Join(stage, path), filepath.Join(folder, path)); e != nil {
			return e
		}
	}
	for i := len(o.Files) - 1; i >= 0; i-- {
		path, _ := filepath.Localize(o.Files[i].Path)
		if !o.Files[i].Directory {
			path = filepath.Dir(path)
		}
		for path != "." {
			root.Remove(filepath.Join(stage, path))
			path = filepath.Dir(path)
		}
	}
	root.Remove(stage)
	return nil
}
