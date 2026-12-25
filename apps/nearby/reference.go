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
