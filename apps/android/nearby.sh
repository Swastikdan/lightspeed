#!/bin/bash
set -eu
cd "$(dirname "$0")"
ndk=${ANDROID_NDK_HOME:-$(ls -d "$ANDROID_HOME"/ndk/* | sort -V | tail -1)}
bin=$(echo "$ndk"/toolchains/llvm/prebuilt/*/bin)
out="$PWD/.native-build/lib"
cd ../nearby
build() {
  mkdir -p "$out/$1"
  GOOS=android GOARCH="$2" CGO_ENABLED=1 CC="$bin/${3}30-clang" \
    go build -trimpath -ldflags="-s -w -extldflags=-Wl,-z,max-page-size=16384" -o "$out/$1/libnearby.so" .
}
build arm64-v8a arm64 aarch64-linux-android
build armeabi-v7a arm armv7a-linux-androideabi
build x86_64 amd64 x86_64-linux-android
build x86 386 i686-linux-android
