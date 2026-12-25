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

func (o Offer) validate() (int64, error) {
	data, err := json.Marshal(o)
	if err != nil {
		return 0, err
	}
	total := nativePlan(data, nil, nil)
	if total < 0 {
		return 0, stopped("Invalid selection")
	}
	return total, nil
}
func syncMask(o Offer, delivered map[string]Entry) ([]byte, error) {
	data, err := json.Marshal(o)
	if err != nil {
		return nil, err
	}
	prior := make(map[string]Entry)
	for _, f := range o.Files {
		if old, ok := delivered[f.Path]; ok {
			prior[f.Path] = old
		}
	}
	previous, err := json.Marshal(prior)
	if err != nil {
		return nil, err
	}
	mask := make([]byte, len(o.Files))
	if nativePlan(data, previous, mask) < 0 {
		return nil, stopped("Invalid sync selection")
	}
	return mask, nil
}
func encodeBeacon(b beacon) []byte {
	if !validID(b.ID) {
		return nil
	}
	record := append([]byte(b.ID), flagByte(b.Query))
	record = append(record, b.Name...)
	out := make([]byte, 1024)
	return out[:nativeBeacon(true, record, out)]
}
func decodeBeacon(input []byte) (beacon, bool) {
	var buf [1024]byte
	n := nativeBeacon(false, input, buf[:])
	if n < 66 {
		return beacon{}, false
	}
	return beacon{1, string(buf[:64]), string(buf[65:n]), buf[64] != 0}, true
}

func updateRule(path string, j Job, confirmed bool) (bool, error) {
	if !validID(j.Target.ID) || !validID(j.Offer.Sync) {
		return false, stopped("Invalid sync peer or rule")
	}
	data, err := json.Marshal(j.Offer)
	if err != nil {
		return false, err
	}
	result := nativeUpdate(append([]byte(path), 0), []byte(j.Target.ID), data, confirmed)
	if result < 0 {
		return false, stopped("Cannot persist sync rule")
	}
	return result == 1, nil
}
