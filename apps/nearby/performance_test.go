package main

import (
	"bytes"
	"io"
	"testing"
)

func BenchmarkHash(b *testing.B) {
	for _, size := range []int{4096, 1 << 20} {
		data := make([]byte, size)
		b.Run(map[int]string{4096: "4KiB", 1 << 20: "1MiB"}[size], func(b *testing.B) {
			b.ReportAllocs()
			b.SetBytes(int64(size))
			r := bytes.NewReader(data)
			for b.Loop() {
				if _, err := hash(io.NewSectionReader(r, 0, int64(size))); err != nil {
					b.Fatal(err)
				}
			}
		})
	}
}
