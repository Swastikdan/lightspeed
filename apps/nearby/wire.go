package main

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"time"
)

type hello struct {
	Name  string
	Count int
	Bytes int64
	Pair  bool
}
type reply struct {
	State  string
	Offset int64
	Hash   string
}
type wire struct{ net.Conn }

// Files up to this size are sent in one write and announced in groups.
const smallFile = 256 << 10

func frame(v any) ([]byte, error) {
	data, e := json.Marshal(v)
	if e != nil {
		return nil, e
	}
	var header [4]byte
	if len(data) > 16<<20 || frameHeader(&header, uint32(len(data)), 16<<20) == 0 {
		return nil, stopped("Selection metadata exceeds 16 MiB")
	}
	return append(header[:], data...), nil
}
func (w wire) send(data []byte) error {
	w.SetWriteDeadline(time.Now().Add(time.Minute))
	_, e := w.Write(data)
	return e
}
func (w wire) write(v any) error {
	data, e := frame(v)
	if e != nil {
		return e
	}
	return w.send(data)
}
func (w wire) read(v any, max uint32) error {
	w.SetReadDeadline(time.Now().Add(3 * time.Minute))
	var header [4]byte
	if _, e := io.ReadFull(w, header[:]); e != nil {
		return e
	}
	size := frameHeader(&header, 0, max)
	if size == 0 {
		return stopped("Invalid response size")
	}
	b := make([]byte, size)
	if _, e := io.ReadFull(w, b); e != nil {
		return e
	}
	if json.Unmarshal(b, v) != nil {
		return stopped("Invalid transfer response")
	}
	return nil
}
func (w wire) response() (reply, error) {
	var r reply
	e := w.read(&r, 4096)
	if e == nil && r.State == "readonly" {
		e = stopped("Receiver is in read-only mode")
	}
	if e == nil && r.State == "deny" {
		e = stopped("Declined. Retry when both devices are ready.")
	}
	if e == nil && r.State == "error" {
		e = stopped("Receiver could not save files. Check permissions and free space.")
	}
	return r, e
}
func (n *Node) send(j Job, p Peer) error {
	if p.ID != j.Target.ID || !localIP(net.ParseIP(p.IP)) {
		return stopped("Choose the original device")
	}
	c, e := net.DialTimeout("tcp4", fmt.Sprintf("%s:%d", p.IP, port), 5*time.Second)
	if e != nil {
		return e
	}
	defer c.Close()
	n.mu.Lock()
	if _, e = os.Stat(n.jobPath(j.Offer.ID)); e != nil {
		n.mu.Unlock()
		return e
	}
	n.activeID = j.Offer.ID
	n.active = c
	n.mu.Unlock()
	return n.transmit(c, j, p)
}
func (n *Node) transmit(c net.Conn, j Job, p Peer) error {
	w, _, code, e := n.secure(c, j.Target.ID)
	if e != nil {
		return e
	}
	defer w.release()
	total, e := j.Offer.validate()
	if e != nil {
		return e
	}
	if e = w.write(hello{n.name, len(j.Sources), total, !n.peer(p.ID).Known}); e != nil {
		return e
	}
	r, e := w.response()
	if e != nil {
		return e
	}
	if r.State != "known" && r.State != "pair" {
		return stopped("Invalid pairing response")
	}
	if (r.State == "pair" || !n.peer(p.ID).Known) && !n.ask("Send to "+p.Name+"? Compare "+code+" on both devices before accepting.") {
		return stopped("Pairing cancelled")
	}
	r, e = w.response()
	if e != nil {
		return e
	}
	if r.State != "ready" {
		return stopped("Unexpected pairing response")
	}
	if e = w.write(j.Offer); e != nil {
		return e
	}
	n.progressAt.Store(0)
	var done int64
	for i, f := range j.Offer.Files {
		if f.Directory {
			continue
		}
		r, e = w.response()
		if e != nil {
			return e
		}
		if r.State == "complete" {
			n.remember(p)
			return nil
		}
		if r.State != "offset" || r.Offset < 0 || r.Offset > f.Size {
			return stopped("Invalid resume offset")
		}
		if !n.peer(p.ID).Known {
			n.remember(p)
		}
		if e = n.sendFile(w, j.Sources[i], f, r, done, total); e != nil {
			return e
		}
		done += f.Size
	}
	if total >= 2<<20 {
		n.status("Waiting for confirmation from " + p.Name)
	}
	r, e = w.response()
	if e != nil {
		return e
	}
	if r.State != "complete" {
		return stopped("Delivery not confirmed")
	}
	n.remember(p)
	return nil
}
func (n *Node) sendFile(w wire, path string, f Entry, r reply, done, total int64) error {
	file, e := os.Open(path)
	if e != nil {
		return stopped("Source unavailable: " + f.Path)
	}
	defer file.Close()
	info, e := file.Stat()
	if e != nil || !info.Mode().IsRegular() || info.Size() != f.Size {
		return stopped("Source changed: " + f.Path)
	}
	// Snapshot the prefix digest while validating the full source. A resume
	// must still reject a changed suffix before sending any file data.
	off := r.Offset
	h := sha256.New()
	if off == 0 && f.Size <= smallFile {
		// Check and send the same bytes, with the header and contents in one write.
		data, e := frame(reply{State: "data"})
		if e != nil {
			return e
		}
		start := len(data)
		data = append(data, make([]byte, f.Size)...)
		if _, e = io.ReadFull(file, data[start:]); e != nil && f.Size > 0 || digest(data[start:]) != f.Hash {
			return stopped("Source changed: " + f.Path)
		}
		if e = w.send(data); e != nil {
			return e
		}
		n.progress("Sending", f, done+f.Size, total)
		return nil
	}
	if off > 0 {
		if count, err := hashInto(h, io.LimitReader(file, off)); err != nil || count != off {
			return stopped("Source changed: " + f.Path)
		}
		if fmt.Sprintf("%x", h.Sum(nil)) != r.Hash {
			off = 0
		}
	}
	if _, e = hashInto(h, file); e != nil || fmt.Sprintf("%x", h.Sum(nil)) != f.Hash {
		return stopped("Source changed: " + f.Path)
	}
	if e = w.write(reply{State: "data", Offset: off}); e != nil {
		return e
	}
	return n.copy(w, w, io.NewSectionReader(file, off, f.Size-off), f, off, done, total, "Sending")
}
func (n *Node) copy(w wire, dst io.Writer, src io.Reader, f Entry, off, done, total int64, phase string) error {
	if off == f.Size {
		return nil
	}
	buf := make([]byte, min(256<<10, f.Size-off))
	for off < f.Size {
		w.SetDeadline(time.Now().Add(90 * time.Second))
		size := min(int64(len(buf)), f.Size-off)
		count, e := io.ReadFull(src, buf[:size])
		if e != nil {
			return e
		}
		if _, e = dst.Write(buf[:count]); e != nil {
			return e
		}
		off += int64(count)
		n.progress(phase, f, done+off, total)
	}
	return nil
}

// Small files share the same update limit as large ones.
func (n *Node) progress(phase string, f Entry, done, total int64) {
	now := time.Now().UnixMilli()
	if now-n.progressAt.Load() <= 150 && done != total {
		return
	}
	n.progressAt.Store(now)
	n.emit(Event{Type: "progress", Text: phase + " · " + f.Path, Done: done, Total: total})
}
func (n *Node) receive(c net.Conn) {
	w, id, code, e := n.secure(c, "")
	if e != nil {
		return
	}
	defer w.release()

	var h hello
	if w.read(&h, 2048) != nil || h.Count < 1 || h.Count > 50000 || h.Bytes < 0 {
		return
	}
	if os.Getenv("LIGHTSPEED_READ_ONLY") == "1" {
		w.write(reply{State: "readonly"})
		return
	}
	p := Peer{ID: id, Name: label(h.Name), IP: c.RemoteAddr().(*net.TCPAddr).IP.String()}
	known := n.peer(id)
	if known.Known {
		p.Name = known.Name
	}
	pair := !known.Known || h.Pair
	mode := "known"
	if pair {
		mode = "pair"
	}
	if w.write(reply{State: mode}) != nil {
		return
	}
	if pair && !n.ask("Pair with "+p.Name+"? Compare "+code+" on both devices.") {
		w.write(reply{State: "deny"})
		return
	}
	if w.write(reply{State: "ready"}) != nil {
		return
	}
	var o Offer
	if w.read(&o, 16<<20) != nil {
		return
	}
	total, e := o.validate()
	if e != nil || len(o.Files) != h.Count || total != h.Bytes {
		return
	}
	key := receiptID(id, o)
	if !validID(key) {
		return
	}
	receipt := filepath.Join(n.dir, key+".receipt")
	var state string
	load(receipt, &state)
	if state == "complete" {
		w.write(reply{State: "complete"})
		return
	}
	// Forget revokes pending selections through the same mechanism as sync grants.
	approval := filepath.Join(n.dir, key+".grant")
	folder := "Lightspeed-" + key[:16]
	if o.Sync != "" {
		folder = syncFolder(id, o.Sync)
		grant := filepath.Join(n.dir, folder+".grant")
		var allowed string
		load(grant, &allowed)
		if !known.Known || allowed != id {
			if !n.ask(fmt.Sprintf("Allow ongoing one-way sync from %s into Downloads/%s? Future changes arrive automatically. Forget this device to revoke.", p.Name, folder)) {
				w.write(reply{State: "deny"})
				return
			}
			if store(grant, id) != nil {
				w.write(reply{State: "error"})
				return
			}
		}
	} else {
		var allowed string
		load(approval, &allowed)
		if !known.Known || !n.peer(id).Known || allowed != id {
			if !n.ask(fmt.Sprintf("Receive %s (%s) from %s in Downloads? First item: %s", countLabel(len(o.Files)), sizeLabel(total), p.Name, label(o.Files[0].Path))) {
				w.write(reply{State: "deny"})
				return
			}
			if store(approval, id) != nil {
				w.write(reply{State: "error"})
				return
			}
		}
	}
	n.remember(p)
	if e = n.saveBatch(w, o, key, total); e != nil {
		var network net.Error
		if errors.As(e, &network) || errors.Is(e, io.EOF) || errors.Is(e, io.ErrUnexpectedEOF) {
			n.status("Interrupted · waiting for " + p.Name)
			return
		}
		n.status("Receive failed: " + e.Error())
		w.write(reply{State: "error"})
		return
	}
	if o.Sync != "" {
		if e = n.publishSync(o, key, folder); e != nil {
			n.status(e.Error())
			w.write(reply{State: "error"})
			return
		}
	}
	if store(receipt, "complete") != nil {
		w.write(reply{State: "error"})
		return
	}
	if o.Sync == "" {
		os.Remove(approval)
	}
	w.write(reply{State: "complete"})
	n.emit(Event{Type: "complete", Total: total, Text: "Received from " + p.Name + " in Downloads/" + folder})
}

func countLabel(n int) string {
	if n == 1 {
		return "1 item"
	}
	return fmt.Sprintf("%d items", n)
}
func sizeLabel(bytes int64) string {
	if bytes == 1 {
		return "1 byte"
	}
	if bytes < 1000 {
		return fmt.Sprintf("%d bytes", bytes)
	}
	value, unit := float64(bytes)/1000, 0
	units := []string{"KB", "MB", "GB", "TB"}
	for value >= 999.95 && unit < len(units)-1 {
		value /= 1000
		unit++
	}
	if value < 10 {
		return fmt.Sprintf("%.1f %s", value, units[unit])
	}
	return fmt.Sprintf("%.0f %s", value, units[unit])
}

// The socket belongs to the caller. Release the protocol state on its worker.
func (w wire) release() {
	if owner, ok := w.Conn.(interface{ release() }); ok {
		owner.release()
	}
}
