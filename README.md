<p align="center">
  <img src="site/icon.svg" width="64" height="64" alt="Lightspeed logo">
</p>

<h1 align="center">Lightspeed</h1>

<p align="center">
  <strong>AirDrop-style wireless file sharing for Mac ↔ Android</strong> — tiny, private, and zero bloat.<br>
  <strong>53 KB</strong> Android app · <strong>1.2 MB</strong> Mac download · No cloud · No Developer Options · Plug in USB anytime to go even faster.
</p>

<p align="center">
  <a href="https://lightspeedapp.swastik.workers.dev"><strong>Website</strong></a> ·
  <a href="https://github.com/Swastikdan/lightspeed/releases/latest"><strong>Download Latest Release</strong></a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#why-lightspeed">Why Lightspeed</a> ·
  <a href="#cicd--releases">CI/CD &amp; Releases</a> ·
  <a href="#contributing">Contributing</a>
</p>

---

## What Lightspeed does

Lightspeed brings an **AirDrop-like wireless workflow** to Mac and Android in two ultra-small native apps (**3.1 MB** `Lightspeed.app`, **53 KB** `Lightspeed.apk`) with zero bloat, zero trackers, and zero cloud servers:

- **Wireless-first, AirDrop-like sharing** — Keep background sharing on over your local Wi-Fi, **trust your Mac once** (no repeat prompts), and send files from anywhere:
  - **MacBook notch drop tray** — Drag any file toward the top center and drop it straight to your phone.
  - **Menu bar drop target** — Drop onto the Lightspeed icon with live transfer **%** right beside it.
  - **Share menus on both devices** — Right-click → **Share → Lightspeed** on Mac, or **Send with Lightspeed** on Android to auto-pull directly into `~/Downloads/`.
- **Extra feature: Wired + Wi-Fi speed boost** — Wi-Fi is the default, effortless experience. Whenever Wi-Fi is congested or a bottleneck (multi-gigabyte movies or backups), plug in a USB cable anytime to bond USB File Transfer (MTP) with up to 4 parallel TLS 1.3/1.2 Wi-Fi streams for files ≥ 2 MiB — verified byte-for-byte with **SHA-256**.
- **Extra feature: Optional clipboard & link sharing** — Off by default (zero forced permissions). Enable **Clipboard & links** to send your phone's clipboard with one tap, share links from any app via **Send with Lightspeed**, or push clipboard/links from Mac to Android (auto-opening `http://`/`https://` links in your default browser when enabled, or via a quiet notification in the background).
- **Extra feature: Stream / open files directly on Mac** — Right-click any file over Wi-Fi → **Open on Mac (Stream)** to play movies, audio, photos, or PDFs instantly through a loopback-only HTTP-Range proxy (`127.0.0.1`, random per-session token) without downloading the full file first.
- **Tiny & bloat-free** — Built directly in native Swift and plain Android views (`53 KB` APK, `≤ 4 MB` buffer pool even on 20 GB files). No Electron, no accounts, no ads, no Java install needed.
- **Self-updating without clutter** — Both apps download updates into a temporary private folder, verify signatures, update in place, and delete the temp file immediately. Nothing stays stuck in **Downloads**.

## Screenshots

### macOS app (`USB + Wi-Fi` at `91.5 MB/s`)

<p align="center">
  <img src="docs/screenshots/macos-home.png" width="820" alt="Lightspeed for macOS transferring 9GB FILE.mkv at 91.5 MB/s across USB and Wi-Fi">
</p>

### Android companion (`v0.0.1`)

| Home workspace | First-run storage gate |
| :---: | :---: |
| <img src="docs/screenshots/android-home.png" width="280" alt="Lightspeed Android home screen showing sharing toggle, background permission row, trusted Macs, and recent transfers"> | <img src="docs/screenshots/android-access-gate.png" width="280" alt="Lightspeed Android permission gate requesting shared storage access before opening the app"> |

- **Left:** Clean monochrome workspace with one-tap **Start sharing**, background battery optimization prompt, **Trusted Macs** management, **Recent transfers**, and in-app **Check for updates**. During transfers, a live progress card appears at the top.
- **Right:** Hard storage permission gate on launch so you never land on a half-broken file browser before granting access.

## Why Lightspeed?

Moving large files between a Mac and an Android phone is still frustrating:

1. **Google's Android File Transfer** is discontinued, unstable, and slow.
2. **Phones with USB 2.0 ports** (still common on modern Android phones) hit a hard **~30–35 MB/s** MTP ceiling over cable alone.
3. **Cloud drives & messaging apps** upload your private files to someone else's server and burn bandwidth.
4. **ADB-based tools** require enabling Developer Options and USB/Wireless Debugging.

Lightspeed uses **only standard MTP + local encrypted Wi-Fi**, keeps every byte on your own hardware, and bonds both links when both are connected to blow past the USB 2.0 ceiling.

## How Lightspeed is better than alternatives

| Feature | **Lightspeed** | Android File Transfer / OpenMTP | AirDrop / LocalSend | `adb push/pull` | Cloud drives |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **USB + Wi-Fi simultaneous bonding** | **Yes** | No | No | No | No |
| **Zero Developer Options / Debugging** | **Yes** | Yes | Yes | No | Yes |
| **USB works with no phone app** | **Yes** | Yes | No | No | No |
| **Private local transfer (no internet)** | **Yes** | Yes | Yes | Yes | No |
| **End-to-end TLS + SHA-256 verification** | **Yes** | No | Varies | No | Server-side |
| **Mac notch, menu bar & Share menu** | **Yes** | No | Partial | No | Partial |
| **Android Share Sheet → auto-pull to Mac** | **Yes** | No | Manual | No | Sync delay |
| **Trusted devices (approve once)** | **Yes** | N/A | Partial | ADB keys | Account |
| **Android companion size** | **~53 KB** | — | 15–50 MB | — | 100+ MB |

## Connection modes

| Mode | Setup | Behavior |
| :--- | :--- | :--- |
| **USB only** | Plug in a data cable and select **File transfer** | Standard wired MTP transfer. No phone app required. |
| **Wi-Fi only** | Install `Lightspeed.apk`, tap **Start sharing**, enter the address on Mac, and confirm the 4-digit code | Encrypted TLS 1.3/1.2 transfer over your local network. |
| **USB + Wi-Fi** | Start sharing in the Android app on the same Wi-Fi, then plug in USB (**File transfer**) | Pairs automatically over USB with zero code entry and splits files ≥ 2 MiB across USB + parallel Wi-Fi streams, verified by SHA-256. |

## Measured speed & memory efficiency

### Throughput (Motorola Edge 70 Pro — USB 2.0 port)

| Scenario | USB carried | Wi-Fi carried | Throughput |
| :--- | ---: | ---: | ---: |
| **1 GiB · Mac → Phone** (USB + Wi-Fi) | 696.3 MB | 377.5 MB | **49.0 MB/s** (44.3 MB/s w/ SHA-256) |
| **1 GiB · Phone → Mac** (USB + Wi-Fi) | 822.1 MB | 251.7 MB | **39.7 MB/s** (36.7 MB/s w/ SHA-256) |
| **5 GHz Wi-Fi + USB** | Stacked | Stacked | **~90 MB/s** peak in real transfers |
| **Localhost TLS fixture** | — | Loopback | **119+ MB/s** incl. SHA-256 verify |

### Flat RAM usage (even on 10–20 GB files)

- **Mac:** streams fixed slices with `autoreleasepool` — measured **89.7 MB RSS** on a 512 MiB upload.
- **Android:** compiled to native ARM64 via ART (no Java install needed), reuses one **512 KB** buffer per worker (**≤ 4 MB** max across all 8 workers).

## Security model

- **TLS 1.3 / 1.2** with certificate pinning bound strictly to the private LAN Wi-Fi IPv4 address.
- **Trusted Macs** store only **SHA-256 hashes** of a 256-bit CSPRNG token (`~/Library/Application Support/Twinport/device.token`, `0600` perms), compared in constant time (`MessageDigest.isEqual`).
- **Rate limiting** (3 failed/denied attempts → 60 s cooldown) and serialized approval dialogs.
- **Protected paths** block remote writes/creates/moves/deletes targeting `Ferry-Link-*`, `Ferry-USB-*`, `Android/data`, and `Android/obb`.

## Downloads & installing

Get the latest release from **[GitHub Releases](https://github.com/Swastikdan/lightspeed/releases/latest)**:

- **macOS (`Lightspeed-macOS.zip`):** Unzip and move `Lightspeed.app` to `/Applications`. Because builds are ad hoc signed (not Apple-notarized), on first launch open **System Settings → Privacy & Security → Open Anyway** if prompted. To enable the Share menu extension, right-click any file → **Share → Edit Extensions…** and enable **Lightspeed**.
- **Android (`Lightspeed.apk`):** Install once (if upgrading from an older `1.x` / `2.0.0` test APK, uninstall it once first since `v0.0.1` reset `versionCode` to `1`). Grant **All files access**, and optionally allow unrestricted battery use so background sharing stays alive.

## Mac shortcuts & file actions

| Shortcut | Action |
| :--- | :--- |
| `⌘[` / `⌘]` | Back / Forward in focused pane |
| `⌘↑` | Enclosing folder |
| `⌘R` | Refresh & reconnect |
| `Delete` / `⌘Delete` | Delete selected phone items (with confirmation) |
| `Return` | Rename single selected phone item |
| `⌘E` | Edit phone file on Mac |
| `⌘S` | Save edited copy back to phone (verified before replacing) |
| `⌘P` | Pause / Resume active transfer |
| `⌘.` | Stop active transfer |

## Build locally with CreateKit

```bash
./createkit/build.sh android   # Build & sign android/Lightspeed.apk
./createkit/build.sh mac       # Build & ad-hoc sign Lightspeed.app + LightspeedShare.appex
./createkit/build.sh site      # Build landing page static assets into site/dist
./createkit/build.sh test      # Run Mac unit tests & TLS companion fixture tests
./createkit/build.sh release   # Package dist/Lightspeed-macOS.zip, dist/Lightspeed.apk, SHA256SUMS.txt
./createkit/build.sh all       # Default: android + mac + site
```

### Prerequisites

- **macOS build:** Xcode (Command Line Tools or Xcode.app) and Homebrew (`brew install libmtp libusb`).
- **Android build:** JDK 17 (`openjdk@17`), Android SDK 36, and build tools `36.0.0`. Set `LIGHTSPEED_KEYSTORE` (defaults to `~/.android/ferry-local.p12`) to keep the same signing key across updates.
- **Site build:** Node.js 18+ (zero npm dependencies).

## CI/CD & Releases

GitHub Actions handles builds and testing automatically, while **releases only publish when you explicitly trigger them**:

| Workflow | Trigger | What it does | Publishes Release? |
| :--- | :--- | :--- | :---: |
| [`.github/workflows/ci.yml`](.github/workflows/ci.yml) | Every push / PR to `main` | Auto-increments build number (`github.run_number`) & patch version (`0.0.<run_number>`), builds Android APK (`ubuntu-latest`), builds & **auto-deploys Landing Page to Cloudflare Workers** on merges to `main`, builds macOS app + Share Extension & runs all tests (`macos-26`), uploads artifacts for 14 days. | **No** |
| [`.github/workflows/release.yml`](.github/workflows/release.yml) | Manual **Run workflow** (`workflow_dispatch`) or pushing a `v*` tag | Validates version/build number, runs `ci.yml` as a reusable workflow, verifies SHA-256 checksums, and creates/updates the GitHub Release inside the `release` environment. | **Yes (explicit only)** |

### Optional repository setup

- **Manual approval gate before publishing:** Go to **Settings → Environments → `release`** and enable **Required reviewers**.
- **Consistent Android signing key in CI:** Add these repository secrets so every CI/release APK shares your update key: `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASS`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASS`. (Without them, CI falls back to an ephemeral keystore so builds still pass.)

## Landing page

**Live site:** **https://lightspeedapp.swastik.workers.dev**

The static landing page lives in [`site/`](site/) and builds into `site/dist/` via `node site/build.mjs` (zero npm dependencies). It is deployed to **Cloudflare Workers Static Assets** via [`wrangler.jsonc`](wrangler.jsonc) (`name: "lightspeedapp"`), and **every push/merge to `main` automatically rebuilds and deploys it** using the `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` GitHub Actions secrets.

## Contributing

Lightspeed is built for community contributions — everyone is welcome to help improve it!

- **Found a bug or have an idea?** Open a [GitHub Issue](https://github.com/Swastikdan/lightspeed/issues) with steps to reproduce or details on what you'd like to see.
- **Have a fix or feature?** Open a [Pull Request](https://github.com/Swastikdan/lightspeed/pulls) with your changes. Every PR runs the CI build & test suite automatically.
- **Review & merge timing:** PRs will be reviewed and merged, though it may take some time.
- **Need your changes right away?** Don't wait on a merge or release — just follow the [Build locally with CreateKit](#build-locally-with-createkit) instructions above (`./createkit/build.sh`) to build and run your own copy of Lightspeed immediately.
