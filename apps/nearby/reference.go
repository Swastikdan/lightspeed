//go:build !nativecore

package main

import (
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io/fs"
	"net"
	"os"
	"slices"
	"strings"
	"unicode"

	"lightspeed/nearby/internal/legacy"
)

func approvalCode(n uint32) string { return fmt.Sprintf("%06d", n%1000000) }

func receiptID(id string, o Offer) string {
	b, _ := json.Marshal(o)
	return digest(append([]byte(id), b...))
}

func localIP(ip net.IP) bool {
	return ip.To4() != nil && (ip.IsPrivate() || ip.IsLinkLocalUnicast() || ip.IsLoopback())
}

func syncFolder(sender, rule string) string {
	return "Lightspeed-Sync-" + digest([]byte(sender + rule))[:16]
}

func (n *Node) secure(c net.Conn, pin string) (wire, string, string, error) {
	conn, id, code, err := legacy.Secure(c, pin, n.cert, n.key)
	return wire{conn}, id, code, err
}

func queueDelay(sync, known, matches bool, elapsed uint64) uint32 {
	if sync && (!known || !matches) {
		return ^uint32(0)
	}
	if elapsed >= 8000 {
		return 0
	}
	return 8000 - uint32(elapsed)
}
func validFrame(size uint64, limit uint32) bool {
	return size > 0 && size <= uint64(limit) && size <= 16<<20
}
func peerReturned(changed bool, elapsed uint64) bool { return changed || elapsed >= 10000 }

func frameHeader(h *[4]byte, n, limit uint32) uint32 {
	if n == 0 {
		n = binary.BigEndian.Uint32(h[:])
	}
	if !validFrame(uint64(n), limit) {
		return 0
	}
	binary.BigEndian.PutUint32(h[:], n)
	return n
}
func syncMask(o Offer, delivered map[string]Entry) ([]byte, error) {
	mask := make([]byte, len(o.Files))
	for i, f := range o.Files {
		if delivered[f.Path] != f {
			mask[i] = 1
		}
	}
	return mask, nil
}
func encodeBeacon(b beacon) []byte { data, _ := json.Marshal(b); return data }
func decodeBeacon(input []byte) (beacon, bool) {
	var b beacon
	ok := len(input) <= 1024 && json.Unmarshal(input, &b) == nil && b.Lightspeed == 1 && validID(b.ID) && strings.TrimSpace(b.Name) != ""
	return b, ok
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

func updateRule(path string, j Job, confirmed bool) (bool, error) {
	var r rule
	if err := load(path, &r); err != nil {
		if os.IsNotExist(err) {
			return false, nil
		}
		return false, err
	}
	if r.ID != j.Offer.Sync || r.PeerID != j.Target.ID {
		return false, nil
	}
	if confirmed {
		if r.Pending != j.Offer.ID {
			return false, nil
		}
		if r.Delivered == nil {
			r.Delivered = map[string]Entry{}
		}
		for _, f := range j.Offer.Files {
			r.Delivered[f.Path] = f
		}
		r.Pending = ""
	} else {
		if r.Pending != "" {
			return false, nil
		}
		r.Pending = j.Offer.ID
	}
	err := store(path, r)
	return err == nil, err
}
