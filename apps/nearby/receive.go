package main

import (
	"errors"
	"io"
	"os"
	"path/filepath"
)

// A private receipt binds the staging directory to the sender and immutable
// manifest. Publish the whole selection at once, including empty directories.
func (n *Node) saveBatch(w wire, o Offer, key string, total int64) error {
	if e := os.MkdirAll(n.downloads, 0700); e != nil {
		return e
	}
	root, e := os.OpenRoot(n.downloads)
	if e != nil {
		return e
	}
	defer root.Close()
	stage := ".lightspeed-" + key + ".partial"
	final := "Lightspeed-" + key[:16]
	if o.Sync == "" {
		if _, e = root.Lstat(final); e == nil {
			// A crash between publication and the receipt must not duplicate the batch.
			return verify(root, final, o)
		} else if !errors.Is(e, os.ErrNotExist) {
			return e
		}
	}
	if e = root.Mkdir(stage, 0700); e != nil && !errors.Is(e, os.ErrExist) {
		return e
	}
	dir, e := openDir(root, stage)
	if e != nil {
		return e
	}
	defer dir.Close()
	var done int64
	for _, f := range o.Files {
		path, e := filepath.Localize(f.Path)
		if e != nil {
			return e
		}
		if f.Directory {
			if e = dir.MkdirAll(path, 0700); e != nil {
				return e
			}
			continue
		}
		if e = dir.MkdirAll(filepath.Dir(path), 0700); e != nil {
			return e
		}
		if e = n.receiveFile(w, dir, path, f, done, total); e != nil {
			return e
		}
		done += f.Size
	}
	dir.Close()
	if total >= 2<<20 {
		n.status("Verifying received files…")
	}
	if e = verify(root, stage, o); e != nil {
		return e
	}
	if o.Sync != "" {
		return nil
	}
	if _, e = root.Lstat(final); !errors.Is(e, os.ErrNotExist) {
		return os.ErrExist
	}
	return root.Rename(stage, final)
}
func openDir(root *os.Root, name string) (*os.Root, error) {
	info, e := root.Lstat(name)
	if e != nil {
		return nil, e
	}
	if !info.IsDir() {
		return nil, os.ErrInvalid
	}
	return root.OpenRoot(name)
}
func verify(root *os.Root, name string, o Offer) error {
	r, e := openDir(root, name)
	if e != nil {
		return e
	}
	defer r.Close()
	for _, item := range o.Files {
		path, e := filepath.Localize(item.Path)
		if e != nil {
			return e
		}
		info, e := r.Lstat(path)
		if e != nil {
			return e
		}
		if item.Directory && info.IsDir() {
			continue
		}
		if !info.Mode().IsRegular() || info.Size() != item.Size {
			return os.ErrInvalid
		}
		f, e := r.Open(path)
		if e != nil {
			return e
		}
		h, e := hash(f)
		f.Close()
		if e != nil || h != item.Hash {
			return errors.New("File changed during transfer")
		}
	}
	return nil
}
func (n *Node) receiveFile(w wire, dir *os.Root, path string, f Entry, done, total int64) error {
	if info, e := dir.Lstat(path); e == nil && !info.Mode().IsRegular() {
		return os.ErrInvalid
	}
	file, e := dir.OpenFile(path, os.O_RDWR|os.O_CREATE, 0600)
	if e != nil {
		return e
	}
	defer file.Close()
	off, e := file.Seek(0, io.SeekEnd)
	if e != nil {
		return e
	}
	if off > f.Size {
		off = 0
	}
	h, e := hash(io.NewSectionReader(file, 0, off))
	if e != nil {
		return e
	}
	if e = w.write(reply{State: "offset", Offset: off, Hash: h}); e != nil {
		return e
	}
	var r reply
	if e = w.read(&r, 2048); e != nil {
		return e
	}
	if r.State != "data" || r.Offset != 0 && r.Offset != off {
		return os.ErrInvalid
	}
	if e = file.Truncate(r.Offset); e != nil {
		return e
	}
	if _, e = file.Seek(r.Offset, io.SeekStart); e != nil {
		return e
	}
	if e = n.copy(w, file, w, f, r.Offset, done, total, "Receiving"); e != nil {
		return e
	}
	return file.Sync()
}
