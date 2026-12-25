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
