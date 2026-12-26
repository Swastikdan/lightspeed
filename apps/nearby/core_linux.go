//go:build nativecore && cgo

package main

/*
#cgo LDFLAGS: -L${SRCDIR}/../core/target/release -ltransfer
#include "../core/transfer.h"
*/
import "C"
import "unsafe"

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

type peerHandle struct{ ptr unsafe.Pointer }

func beginPeer(cert, key, pin []byte) peerHandle {
	return peerHandle{C.ls_peer_new((*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(cert))), C.size_t(len(cert)), (*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(key))), C.size_t(len(key)), (*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(pin))))}
}
func (h peerHandle) valid() bool { return h.ptr != nil }
func (h peerHandle) release()    { C.ls_peer_free(h.ptr) }
func (h peerHandle) io(op int, b []byte) int {
	return int(C.ls_peer_io(h.ptr, C.uint32_t(op), (*C.uint8_t)(&b[0]), C.size_t(len(b))))
}

func queueDelay(sync, known, matches bool, elapsed uint64) uint32 {
	return uint32(C.ls_queue_delay(C.uint8_t(flagByte(sync)), C.uint8_t(flagByte(known)), C.uint8_t(flagByte(matches)), C.uint64_t(elapsed)))
}
func validFrame(size uint64, limit uint32) bool {
	return C.ls_nearby_frame(C.uint64_t(size), C.uint32_t(limit)) != 0
}
func peerReturned(changed bool, elapsed uint64) bool {
	return C.ls_peer_returned(C.uint8_t(flagByte(changed)), C.uint64_t(elapsed)) != 0
}

func coreBytes(data []byte) *C.uint8_t { return (*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(data))) }
func nativePlan(offer, previous, mask []byte) int64 {
	return int64(C.ls_nearby_plan(coreBytes(offer), C.size_t(len(offer)), coreBytes(previous), C.size_t(len(previous)), coreBytes(mask), C.size_t(len(mask))))
}
func nativeBeacon(encode bool, input, out []byte) int {
	return int(C.ls_beacon(C.uint8_t(flagByte(encode)), coreBytes(input), C.size_t(len(input)), coreBytes(out), C.size_t(len(out))))
}
func frameHeader(h *[4]byte, n, limit uint32) uint32 {
	return uint32(C.ls_frame_header(coreBytes(h[:]), C.uint32_t(n), C.uint32_t(limit)))
}
func portablePath(path string) bool {
	return C.ls_portable_path(coreBytes([]byte(path)), C.size_t(len(path))) != 0
}

func nativeUpdate(path, peer, data []byte, confirmed bool) int32 {
	return int32(C.ls_sync_update((*C.char)(unsafe.Pointer(&path[0])), coreBytes(peer), coreBytes(data), C.size_t(len(data)), C.uint8_t(flagByte(confirmed))))
}
