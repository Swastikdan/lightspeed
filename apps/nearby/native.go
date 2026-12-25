//go:build nativecore

package main

import (
	"encoding/binary"
	"encoding/json"
	"fmt"
	"net"
)

func approvalCode(n uint32) string { return fmt.Sprintf("%06d", nativeCode(n)) }
func receiptID(id string, o Offer) string {
	if !validID(id) {
		return ""
	}
	data, err := json.Marshal(o)
	if err != nil {
		return ""
	}
	return nativeReceipt([]byte(id), data)
}
func localIP(ip net.IP) bool {
	v := ip.To4()
	return v != nil && nativeLocal(binary.BigEndian.Uint32(v))
}
func syncFolder(sender, rule string) string {
	if !validID(sender) || !validID(rule) {
		return ""
	}
	return fmt.Sprintf("Lightspeed-Sync-%016x", nativeSync([]byte(sender), []byte(rule)))
}

func flagByte(value bool) uint8 {
	if value {
		return 1
	}
	return 0
}
