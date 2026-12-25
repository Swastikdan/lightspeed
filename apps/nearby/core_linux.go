//go:build nativecore && cgo

package main

/*
#cgo LDFLAGS: -L${SRCDIR}/../core/target/release -ltransfer
#include "../core/transfer.h"
*/
import "C"

func nativeCode(n uint32) uint32 { return uint32(C.ls_approval_code(C.uint32_t(n))) }
func nativeReceipt(peer, data []byte) string {
	var out [64]byte
	if C.ls_receipt((*C.uint8_t)(&peer[0]), (*C.uint8_t)(&data[0]), C.size_t(len(data)), (*C.uint8_t)(&out[0])) == 0 {
		return ""
	}
	return string(out[:])
}
func nativeLocal(addr uint32) bool { return C.ls_nearby_ipv4(C.uint32_t(addr)) != 0 }
func nativeSync(a, b []byte) uint64 {
	return uint64(C.ls_sync_key((*C.uint8_t)(&a[0]), (*C.uint8_t)(&b[0])))
}
