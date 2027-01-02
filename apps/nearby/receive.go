package main

import (
	"errors"
	"io"
	"net"
	"os"
	"path/filepath"
	"sync"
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
	if e = n.receiveFiles(w, dir, o, total); e != nil {
		return e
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
	return parallel(len(o.Files), func(i int) error {
		item := o.Files[i]
		path, e := filepath.Localize(item.Path)
		if e != nil {
			return e
		}
		info, e := r.Lstat(path)
		if e != nil {
			return e
		}
		if item.Directory && info.IsDir() {
			return nil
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
		return nil
	})
}

type incoming struct {
	Entry
	path   string
	offset int64
}

// A resume request that does not follow the protocol leaves nothing to drain.
var errResume = errors.New("invalid resume request")

// The sender answers one resume offset at a time and ignores any that arrive early.
// Announcing a run of small files together removes a network round trip per file and
// stays compatible with every earlier sender.
func (n *Node) receiveFiles(w wire, dir *os.Root, o Offer, total int64) error {
	var files []incoming
	for _, f := range o.Files {
		path, e := filepath.Localize(f.Path)
		if e != nil {
			return e
		}
		parent := path
		if !f.Directory {
			parent = filepath.Dir(path)
			files = append(files, incoming{f, path, 0})
		}
		if e = dir.MkdirAll(parent, 0700); e != nil {
			return e
		}
	}
	// Files reach the disk on other goroutines. Nothing is published until all have.
	disk := flusher{slots: make(chan struct{}, 8)}
	defer disk.wait.Wait()
	n.progressAt.Store(0)
	var done int64
	for next := 0; next < len(files); {
		start := next
		var frames []byte
		for {
			f := &files[next]
			data, e := announce(dir, f)
			if e != nil {
				return e
			}
			frames = append(frames, data...)
			next++
			if next == len(files) || next-start == 64 || f.Size > smallFile || files[next].Size > smallFile {
				break
			}
		}
		if e := w.send(frames); e != nil {
			return e
		}
		for i := start; i < next; i++ {
			left := int64(-1)
			if e := n.receiveFile(w, dir, files[i], &left, done, total, &disk); e != nil {
				// The sender only reads our error after sending what we already announced.
				var network net.Error
				if files[i].Size <= smallFile && !errors.Is(e, errResume) && !errors.As(e, &network) &&
					!errors.Is(e, io.EOF) && !errors.Is(e, io.ErrUnexpectedEOF) {
					discard(w, files[i:next], left)
				}
				return e
			}
			done += files[i].Size
		}
	}
	disk.wait.Wait()
	return disk.failure()
}

type flusher struct {
	slots chan struct{}
	wait  sync.WaitGroup
	mu    sync.Mutex
	err   error
}

func (d *flusher) failure() error { d.mu.Lock(); defer d.mu.Unlock(); return d.err }
func (d *flusher) close(file *os.File) {
	d.slots <- struct{}{}
	d.wait.Go(func() {
		e := errors.Join(file.Sync(), file.Close())
		<-d.slots
		if e != nil {
			d.mu.Lock()
			d.err = e
			d.mu.Unlock()
		}
	})
}
func openPartial(dir *os.Root, path string) (*os.File, error) {
	if info, e := dir.Lstat(path); e == nil && !info.Mode().IsRegular() {
		return nil, os.ErrInvalid
	}
	return dir.OpenFile(path, os.O_RDWR|os.O_CREATE, 0600)
}
func announce(dir *os.Root, f *incoming) ([]byte, error) {
	file, e := openPartial(dir, f.path)
	if e != nil {
		return nil, e
	}
	defer file.Close()
	if f.offset, e = file.Seek(0, io.SeekEnd); e != nil {
		return nil, e
	}
	if f.offset > f.Size {
		f.offset = 0
	}
	h, e := hash(io.NewSectionReader(file, 0, f.offset))
	if e != nil {
		return nil, e
	}
	return frame(reply{State: "offset", Offset: f.offset, Hash: h})
}

// Sets left to the number of file bytes still on the wire.
func (n *Node) receiveFile(w wire, dir *os.Root, f incoming, left *int64, done, total int64, disk *flusher) error {
	if e := disk.failure(); e != nil {
		return e
	}
	file, e := openPartial(dir, f.path)
	if e != nil {
		return e
	}
	handed := false
	defer func() {
		if !handed {
			file.Close()
		}
	}()
	start, e := header(w, f.Size)
	if e != nil {
		return e
	}
	if start != 0 && start != f.offset {
		return errResume
	}
	*left = f.Size - start
	if e = file.Truncate(start); e != nil {
		return e
	}
	if _, e = file.Seek(start, io.SeekStart); e != nil {
		return e
	}
	if e = n.copy(w, file, counted{w, left}, f.Entry, start, done, total, "Receiving"); e != nil {
		return e
	}
	handed = true
	disk.close(file)
	return nil
}
func header(w wire, size int64) (int64, error) {
	var r reply
	if e := w.read(&r, 2048); e != nil {
		return 0, e
	}
	if r.State != "data" || r.Offset < 0 || r.Offset > size {
		return 0, errResume
	}
	return r.Offset, nil
}

type counted struct {
	io.Reader
	left *int64
}

func (c counted) Read(b []byte) (int, error) {
	count, e := c.Reader.Read(b)
	*c.left -= int64(count)
	return count, e
}
func discard(w wire, files []incoming, left int64) {
	for _, f := range files {
		if left < 0 {
			start, e := header(w, f.Size)
			if e != nil {
				return
			}
			left = f.Size - start
		}
		if _, e := io.CopyN(io.Discard, w, left); e != nil {
			return
		}
		left = -1
	}
}
