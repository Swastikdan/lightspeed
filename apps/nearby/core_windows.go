//go:build nativecore

package main

import (
	"os"
	"path/filepath"
	"runtime"
	"syscall"
	"unsafe"
)

// Bind only the library packaged alongside nearby.exe. Never search the cwd.
var transferDLL = func() *syscall.LazyDLL {
	exe, err := os.Executable()
	if err != nil {
		panic(err)
	}
	return syscall.NewLazyDLL(filepath.Join(filepath.Dir(exe), "transfer.dll"))
}()
var receiptProc = transferDLL.NewProc("ls_receipt")
var codeProc = transferDLL.NewProc("ls_approval_code")

func nativeCode(n uint32) uint32 {
	v, _, _ := codeProc.Call(uintptr(n))
	return uint32(v)
}

func nativeReceipt(peer, data []byte) string {
	var out [64]byte
	ok, _, _ := receiptProc.Call(uintptr(unsafe.Pointer(&peer[0])), uintptr(unsafe.Pointer(&data[0])), uintptr(len(data)), uintptr(unsafe.Pointer(&out[0])))
	runtime.KeepAlive(peer)
	runtime.KeepAlive(data)
	if byte(ok) == 0 {
		return ""
	}
	return string(out[:])
}

var localProc = transferDLL.NewProc("ls_nearby_ipv4")
var syncProc = transferDLL.NewProc("ls_sync_key")

func nativeLocal(addr uint32) bool {
	ok, _, _ := localProc.Call(uintptr(addr))
	return byte(ok) != 0
}

func nativeSync(a, b []byte) uint64 {
	key, _, _ := syncProc.Call(uintptr(unsafe.Pointer(&a[0])), uintptr(unsafe.Pointer(&b[0])))
	runtime.KeepAlive(a)
	runtime.KeepAlive(b)
	return uint64(key)
}

type peerHandle uintptr

var peerNew = transferDLL.NewProc("ls_peer_new")
var peerIO = transferDLL.NewProc("ls_peer_io")
var peerFree = transferDLL.NewProc("ls_peer_free")

func beginPeer(cert, key, pin []byte) peerHandle {
	h, _, _ := peerNew.Call(uintptr(unsafe.Pointer(unsafe.SliceData(cert))), uintptr(len(cert)), uintptr(unsafe.Pointer(unsafe.SliceData(key))), uintptr(len(key)), uintptr(unsafe.Pointer(unsafe.SliceData(pin))))
	runtime.KeepAlive(cert)
	runtime.KeepAlive(key)
	runtime.KeepAlive(pin)
	return peerHandle(h)
}
func (h peerHandle) valid() bool { return h != 0 }
func (h peerHandle) release()    { peerFree.Call(uintptr(h)) }
func (h peerHandle) io(op int, b []byte) int {
	n, _, _ := peerIO.Call(uintptr(h), uintptr(op), uintptr(unsafe.Pointer(&b[0])), uintptr(len(b)))
	runtime.KeepAlive(b)
	return int(int32(n))
}

var delayProc = transferDLL.NewProc("ls_queue_delay")
var frameProc = transferDLL.NewProc("ls_nearby_frame")
var returnedProc = transferDLL.NewProc("ls_peer_returned")

func queueDelay(sync, known, matches bool, elapsed uint64) uint32 {
	v, _, _ := delayProc.Call(uintptr(flagByte(sync)), uintptr(flagByte(known)), uintptr(flagByte(matches)), uintptr(elapsed))
	return uint32(v)
}
func validFrame(size uint64, limit uint32) bool {
	v, _, _ := frameProc.Call(uintptr(size), uintptr(limit))
	return byte(v) != 0
}
func peerReturned(changed bool, elapsed uint64) bool {
	v, _, _ := returnedProc.Call(uintptr(flagByte(changed)), uintptr(elapsed))
	return byte(v) != 0
}

var planProc = transferDLL.NewProc("ls_nearby_plan")
var beaconProc = transferDLL.NewProc("ls_beacon")
var headerProc = transferDLL.NewProc("ls_frame_header")
var portableProc = transferDLL.NewProc("ls_portable_path")

func nativePlan(offer, previous, mask []byte) int64 {
	n, _, _ := planProc.Call(uintptr(unsafe.Pointer(unsafe.SliceData(offer))), uintptr(len(offer)), uintptr(unsafe.Pointer(unsafe.SliceData(previous))), uintptr(len(previous)), uintptr(unsafe.Pointer(unsafe.SliceData(mask))), uintptr(len(mask)))
	runtime.KeepAlive(offer)
	runtime.KeepAlive(previous)
	runtime.KeepAlive(mask)
	return int64(n)
}
func nativeBeacon(encode bool, input, out []byte) int {
	n, _, _ := beaconProc.Call(uintptr(flagByte(encode)), uintptr(unsafe.Pointer(unsafe.SliceData(input))), uintptr(len(input)), uintptr(unsafe.Pointer(unsafe.SliceData(out))), uintptr(len(out)))
	runtime.KeepAlive(input)
	runtime.KeepAlive(out)
	return int(n)
}
func frameHeader(h *[4]byte, n, limit uint32) uint32 {
	v, _, _ := headerProc.Call(uintptr(unsafe.Pointer(h)), uintptr(n), uintptr(limit))
	runtime.KeepAlive(h)
	return uint32(v)
}
func portablePath(path string) bool {
	v, _, _ := portableProc.Call(uintptr(unsafe.Pointer(unsafe.StringData(path))), uintptr(len(path)))
	runtime.KeepAlive(path)
	return byte(v) != 0
}

var updateProc = transferDLL.NewProc("ls_sync_update")

func nativeUpdate(path, peer, data []byte, confirmed bool) int32 {
	n, _, _ := updateProc.Call(uintptr(unsafe.Pointer(&path[0])), uintptr(unsafe.Pointer(&peer[0])), uintptr(unsafe.Pointer(&data[0])), uintptr(len(data)), uintptr(flagByte(confirmed)))
	runtime.KeepAlive(path)
	runtime.KeepAlive(peer)
	runtime.KeepAlive(data)
	return int32(n)
}
