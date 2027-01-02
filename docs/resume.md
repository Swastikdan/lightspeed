# Recovering an Android storage transfer

For direct sharing between any two devices, see [Lightspeed Nearby](nearby.md). The storage browser uses a separate connection.

Install the matching Android companion and enable sharing. On Mac, connect as usual. On Windows, enter the IP shown by the phone and choose **Connect**. Compare the four digits on the two screens before approving. Trust the computer if you want it to reconnect automatically.

Choose a destination folder on Android and drag files or folders into the Windows window. To copy in the other direction, select Android items and choose **Receive**. Both desktop apps use a 48-segment progress bar for individual files and selections.

## When the connection drops

Leave the partial files in place. Once preparation has finished, the desktop keeps a local queue. With the original trusted phone reachable and sharing enabled, the app can reconnect and resume. The desktop app must be running or reopened. If the phone's IP changes, enter its new address on Windows and choose **Connect**. Mac uses Bonjour discovery for phones with automatic reconnection enabled.

Open **Transfers** to inspect pending and recent transfers. **Pause** keeps the current session open. **Stop** interrupts copying. Use **Resume** to retry a stopped job and **Discard** to delete its partial files. Connect the original phone to discard upload partials. Discarding leaves published files and directories intact. If the source or an existing destination changed, keep the original copy, discard the old job and start a new transfer to a fresh destination.

## Recovery protocol

The desktop stores paths, sizes, SHA-256 digests, the certificate fingerprint and random staging IDs in an atomically replaced JSON journal. Pairing secrets are kept separately. Mac uses one file per selection under `~/Library/Application Support/Lightspeed/Transfers/v1`. Windows keeps one selection in `%LOCALAPPDATA%\Lightspeed\queue.lsresume`. The desktop journal formats are local to each app.

Uploads use `Lightspeed-<UUID>.part` on Android. Downloads use a sibling `.<UUID>.partial`. On retry, the desktop rechecks the source and skips already published files only after verifying their contents. The authenticated Android operation `blocks1` takes a path and a block size from 1 to 8 MiB in the count field. It returns consecutive raw SHA-256 digests including the last short block. The desktop compares both manifests and copies missing or mismatched ranges. This also recovers out-of-order writes and lost acknowledgments. Both sides check the full file before publication.

For new Mac uploads of 2 MiB or more per file, preparation records the source device, inode, size, modification time and change time. Transfer can start before the Mac reads the entire source. The Mac hashes the source during the upload. The phone reads the finished file and computes its full SHA-256 digest before publication. A changed source version or mismatched digest prevents publication. On resume, the Mac checks the saved version and fills in any pending source digest before reusing blocks. Smaller uploads are hashed during preparation. Downloads start right away. The Mac checks each one against the phone’s digest before publication, and reads that digest again before it reuses a partial download. A failure during initial folder creation or hashing can leave empty folders before the journal exists. Older companions without `blocks1` retain the original Mac transfer behavior. USB-only Mac transfers do not persist a job. Windows requires a Wi-Fi session, including for USB acceleration. The optional Windows USB path uses a matching session marker, tries whole-file USB writes and can alternate USB and network reads. Device support varies. Disable USB and resume over Wi-Fi if a provider rejects writes.

## Development builds

Android 12+ uses platform TLS APIs. Mac builds need Cargo and Rust with the host Darwin target, libmtp and libusb. Mac and Android interoperability tests use Go 1.25 or newer.

Windows uses .NET 10 WPF, NSIS, Go 1.25 or newer, and Rust with the `x86_64-pc-windows-msvc` target and MSVC build tools. Run `pwsh -File apps/windows/build.ps1` from the repository root to produce the `Lightspeed-Setup-win-x64.exe` installer and SHA-256 file in `apps/windows/dist` (pass `-IncludeZip` for the optional ZIP, or `-EnableUsbMtp` to include WinRT USB MTP acceleration). Publishing builds and checks `transfer.dll` automatically. Run `cargo test --locked --manifest-path apps/core/Cargo.toml` to verify the shared core.

The **Windows x64** GitHub Actions workflow runs on relevant PRs, main pushes, version tags and manual dispatch. It tests Nearby and publishes the single-file installer and checksum as workflow artifacts. Run `Lightspeed-Setup-win-x64.exe` to install (prompts for the [.NET 10 Desktop Runtime for Windows x64](https://dotnet.microsoft.com/en-us/download/dotnet/10.0) if missing).

The integration tests compile the Java fixture automatically. To reuse a prebuilt fixture, set LIGHTSPEED_FIXTURE_JAR to the absolute JAR path. Run `bash apps/macos/Tests/wireless.sh` and `bash apps/windows/Tests/run.sh` separately. Both start a temporary TLS fixture on loopback port 48371. The Windows protocol tests run on .NET without loading WPF or the Windows credential store.

### Measuring desktop transfers

Run `LIGHTSPEED_BENCH=1 bash apps/windows/Tests/run.sh` with Cargo, Java 17 and .NET 10.
This runs a 64 MiB plus 13 byte transfer on loopback, interrupts the upload, reloads the job,
and times the resumed download including both checksum checks. It reports managed allocations
in the .NET process and fails if those allocations reach the payload size, excluding the fixture, native allocations and setup. Compare repeated
runs on the same host. Loopback cannot measure Wi-Fi, cable, phone storage or thermal limits.

### Nearby compatibility

The packaged Windows peer loads transfer.dll beside nearby.exe. macOS links the same
Cargo library statically. Rust handles mutual TLS 1.3, beacon encoding and decoding,
frame headers and limits, receipt keys, offer validation, dispatch eligibility,
retry timing, sync deltas and atomic updates to sync rules. A pending selection
advances only after acknowledgement from its original peer. The desktop hosts
serialize journal access with stop, discard and forget operations.

Windows still launches nearby.exe for device discovery sockets, UI commands,
queue processing, directory scans and safe publication with version history.
The native build excludes the reference peer's Go TLS implementation.
The untagged Go peer remains an independent interoperability check. macOS uses
Swift for Network.framework, user approvals and filesystem operations.

To exercise the shared library on Linux from the repository root, run

```sh
cargo build --locked --release --manifest-path apps/core/Cargo.toml
(cd apps/nearby && LD_LIBRARY_PATH="$PWD/../core/target/release" go test -race -count=1 -tags nativecore ./...)
LIGHTSPEED_NATIVE_NEARBY=1 bash apps/android/tests/nearby.sh
```

Use `apps/core/target/release/nearby-check SENDER_ID < offer.json` to validate
a saved offer and print its receipt key offline. A receipt key identifies an offer.
It never authorizes a transfer or authenticates a sender.

### Paired phone connections

The shared rustls client connects to port 48371 and checks the enrolled SHA-256
certificate fingerprint and TLS handshake signature before sending a token.
The first contact on Windows and the Mac certificate probe remain native. A failed
pin check never retries with a new identity. The caller owns cancellation and
serializes each request through its complete response.

Both desktops use a common range scheduler and stream SHA-256 updates to Rust.
The faster lane claims more ranges. A failed USB download returns its unfinished
range to Wi-Fi, even if the Wi-Fi worker has already finished. Windows MTP writes
stay exclusive because a provider can buffer writes until the handle closes.
Recovery files keep the existing JSON layouts. Rust syncs the replacement file
before renaming it in the same directory.
