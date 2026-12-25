//go:build !nativecore

package main

import (
	"encoding/json"
	"fmt"
	"net"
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
	return n.referenceSecure(c, pin)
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
