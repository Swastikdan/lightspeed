<p align="center">
  <img src="apps/web/icon.svg" width="64" height="64" alt="Lightspeed logo">
</p>

<h1 align="center">Lightspeed</h1>

<p align="center">
  <strong>AirDrop-style wireless file sharing for Mac ↔ Android</strong> — tiny, private, and zero bloat.<br>
  <strong>53 KB</strong> Android app · <strong>1.2 MB</strong> Mac download · No cloud · No Developer Options · Plug in USB anytime to go even faster.
</p>

<p align="center">
  <a href="https://lightspeedapp.vercel.app/"><strong>Website</strong></a> ·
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
- **File preview** — Double-click a file or press Space in either pane. Supported movies and audio play automatically and stream over Wi-Fi. Quick Look previews other files. Phone documents and USB-only media use temporary copies that are removed when the preview closes.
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
| **USB + Wi-Fi** | Start sharing in the Android app on the same Wi-Fi, then plug in USB (**File transfer**) | Match the displayed code and approve both devices once. Trusted pairs reconnect automatically and split files ≥ 2 MiB across USB + parallel Wi-Fi streams, verified by SHA-256. |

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

- **TLS 1.3 / 1.2** with a pinned phone certificate. A new private LAN address is allowed only when the certificate still matches.
- **Trusted Macs** are recorded on Android as SHA-256 hashes. The Mac stores an independent random 256-bit credential per phone certificate in `~/Library/Application Support/Twinport/` with mode `0600`. A USB receipt links the transports and requires the same approval as Wi-Fi.
- **Rate limiting** (3 failed/denied attempts → 60 s cooldown) and serialized approval dialogs.
- **Protected paths** block remote writes/creates/moves/deletes targeting `Ferry-Link-*`, `Ferry-USB-*`, `Android/data`, and `Android/obb`.

## Downloads & installing

Get the latest release from **[itch.io](https://swastik-git-dev.itch.io/lightspeed)** (direct downloads via [`flux.swastik.workers.dev`](https://flux.swastik.workers.dev/games/lightspeed/latest)), **[GitHub Releases](https://github.com/Swastikdan/lightspeed/releases/latest)**, or **Homebrew**:

### Homebrew (macOS, Apple Silicon)

Install directly from the cask in this repository ([`Casks/lightspeed.rb`](Casks/lightspeed.rb)) — no separate tap repo required:

```bash
brew tap swastikdan/lightspeed https://github.com/Swastikdan/lightspeed
brew install --cask swastikdan/lightspeed/lightspeed
```

### Direct download

- **macOS (`Lightspeed-macOS.zip`):** Unzip and move `Lightspeed.app` to `/Applications`. Verify checksums against `SHA256SUMS.txt` from the same release (`shasum -a 256 -c SHA256SUMS.txt`). Because current builds are ad hoc signed (not Apple-notarized), on first launch either run `xattr -dr com.apple.quarantine "/Applications/Lightspeed.app"` or open **System Settings → Privacy & Security → Open Anyway**. To enable the Share menu extension, right-click any file → **Share → Edit Extensions…** and enable **Lightspeed**.
- **Android (`Lightspeed.apk`):** Install once (if upgrading from an older `1.x` / `2.0.0` test APK, uninstall it once first since `v0.0.1` reset `versionCode` to `1`). Complete setup by granting **All files access**. Notifications and background activity are optional.

### Signing, notarization & store availability

- **Why macOS builds are ad hoc signed:** Apple Developer ID signing and notarization require a paid Apple Developer Program membership ($99/year). [`apps/macos/build.sh`](apps/macos/build.sh) and [`createkit/build.sh`](createkit/build.sh) already support `MACOS_CODESIGN_IDENTITY` (Hardened Runtime + timestamp) and `xcrun notarytool` + `stapler` so notarized builds can be enabled once a certificate is configured. Until then, releases publish `SHA256SUMS.txt` and you can build from source directly.
- **Homebrew / `homebrew-cask`:** Official `homebrew-cask` requires repository notability thresholds and signed apps, so Lightspeed ships a self-hosted cask right in this repo ([`Casks/lightspeed.rb`](Casks/lightspeed.rb)) that `.github/workflows/release.yml` updates on release.
- **F-Droid / IzzyOnDroid:** The repository is MIT-licensed ([`LICENSE`](LICENSE)), includes Fastlane metadata in [`fastlane/metadata/android/en-US/`](fastlane/metadata/android/en-US/), and provides an `fdroiddata` recipe template in [`docs/fdroid/local.ferry.yml`](docs/fdroid/local.ferry.yml). Pass `LIGHTSPEED_DISABLE_SELF_UPDATE=1` when building Android to strip `REQUEST_INSTALL_PACKAGES`, `ApkProvider`, and the in-app updater for F-Droid policy compliance. (Note: IzzyOnDroid accepts inclusion requests on [Codeberg](https://codeberg.org/IzzyOnDroid) and tracks signed GitHub Release APKs — either publish a separate `LIGHTSPEED_DISABLE_SELF_UPDATE=1` APK variant for IzzyOnDroid or make the self-updater strictly opt-in with a warning that it bypasses repository checks.)
- **Legacy internal identifiers:** For seamless upgrades and existing device trust records, the Android package ID remains `local.ferry`, the macOS bundle ID remains `local.twinport.app`, and macOS stores credentials in `~/Library/Application Support/Twinport/`.

Update both apps and pair once again after upgrading from shared credentials. Start sharing with Android open. Compare the four digits, choose **Trust this Mac** on Android and **Trust and Connect** on the Mac for automatic reconnection. Lightspeed remembers the last phone, checks its saved certificate and uses Bonjour to find it if the address changes. Android resumes sharing on launch for trusted Macs and after Wi-Fi returns. **Stop sharing** on Android or **Disconnect Wi-Fi** on Mac keeps that side off until you reconnect manually. **Allow once** expires when the phone sharing session ends.

## Mac shortcuts & file actions

| Shortcut | Action |
| :--- | :--- |
| `⌘[` / `⌘]` | Back / Forward in focused pane |
| `⌘↑` | Enclosing folder |
| `⌘R` | Refresh & reconnect |
| `Delete` / `⌘Delete` | Move Mac items to Trash or confirm permanent deletion on the phone |
| `Space` | Open or close a file preview |
| `Return` | Rename single selected phone item |
| `⌘E` | Edit phone file on Mac |
| `⌘S` | Save edited copy back to phone (verified before replacing) |
| `⌘P` | Pause / Resume active transfer |
| `⌘.` | Stop active transfer |

## Turborepo workspaces

Install Node.js 22 and pnpm 10.30.3, then run `pnpm install --frozen-lockfile` at the repository root. All three apps use the root pnpm lockfile.

| Workspace | Source | Build command | Output |
| --- | --- | --- | --- |
| `@lightspeed/web` | [Astro and Tailwind](apps/web/) | `pnpm run build:web` | `apps/web/dist/` |
| `@lightspeed/android` | [Android companion](apps/android/) | `pnpm run build:android` | `apps/android/dist/Lightspeed.apk` |
| `@lightspeed/macos` | [Swift app, extension and tests](apps/macos/) | `pnpm run build:macos` | `apps/macos/dist/Lightspeed.app` |

The Mac workspace depends on Android. Turbo compiles the native apps in parallel and waits for the signed APK before packaging the Mac app. The web workspace builds independently. CI downloads the Android job’s signed APK and runs the Mac `bundle` task to embed that exact artifact.

### Prerequisites

- **macOS** needs Xcode with `swift format` and Homebrew packages `libmtp` and `libusb`.
- **Android** needs JDK 17, Android SDK 36, build tools 36.0.0 and the command-line tools including Android Lint. Set `JAVA_HOME` and `ANDROID_HOME` to their installation paths. Set `LIGHTSPEED_KEYSTORE` to keep the same signing key across updates. It defaults to `~/.android/ferry-local.p12`.
- **Web** needs only the root install. Run `pnpm run dev:web` for development.

### Build locally with CreateKit

```bash
pnpm install --frozen-lockfile
pnpm run format        # Apply formatting across the three workspaces
pnpm run check         # Check formatting and lint without editing source
pnpm run build         # Build all three apps
pnpm test              # Run Swift unit tests and the Java TLS fixture
pnpm run release       # Check, build, test and package the native apps in dist/
```

The existing `./createkit/build.sh` entry point accepts `android`, `mac`, `site`, `all`, `test` and `release`. To check one workspace, run `pnpm run check --filter=@lightspeed/web` or substitute the Android or macOS workspace name.

Biome checks Astro markup, scripts, CSS and JSON. Android uses Google Java Format and Android Lint. The formatter downloads from Maven Central on first use and its SHA-256 is verified. Swift uses the Xcode formatter and strict lint checks. CI rejects formatting changes and lint errors before signing or deployment. Android Lint warnings remain visible.

Turbo caches web output and unsigned native compilation. Packaging, signing, tests and source checks run each time. After changing local SDKs, run `pnpm run build --force` to refresh compiled outputs. Releases skip the GitHub Actions compilation cache. With the `TURBO_TEAM` repository variable and `TURBO_TOKEN` secret configured, builds on main read and write the Vercel Remote Cache. PRs request read-only access. Jobs without credentials use the local cache.

## CI/CD & Releases

[PR validation](.github/workflows/ci.yml) runs formatting checks, lint, builds and tests for changes targeting `main`. It uses a temporary Android signing key and does not deploy or publish.

[Release](.github/workflows/release.yml) checks each push to `main` for a merged PR matching the commit. Direct pushes skip publication. A merge rebuilds the apps, verifies the artifacts, publishes a GitHub Release with the ZIP, APK and checksums, and uploads the verified builds and `update.json` manifest to **itch.io** (`swastik-git-dev/lightspeed`) when `ITCH_API_KEY` is configured. In-app updates and landing-page downloads are served from itch.io through the reusable owner-locked Cloudflare Worker at `flux.swastik.workers.dev/games/lightspeed/...`. Vercel automatically builds and deploys the landing page on push to `main`.

Write user-facing changes under `## Release notes` in the PR description. The release includes that section up to the next top-level or second-level heading. If it is empty, the PR title is used.

### macOS runner fallback

With `CIRCLECI_TOKEN`, `CIRCLECI_PROJECT_SLUG` and `CIRCLECI_PIPELINE_DEFINITION_ID` configured, the coordinator requests a GitHub runner first. After five minutes without an assigned runner it cancels that request and sends the same revision to CircleCI. A failed build or test stays failed. Fork PRs and repositories without a pipeline definition run directly on GitHub. Enable the definition only after the macOS workflow exists on the default branch.

CircleCI retrieves the public Android artifact through nightly.link and verifies its SHA-256 against the Android job before packaging. The Android signing key stays on GitHub. GitHub compares the embedded APK to the original before publishing.

The Android Java sources live in `apps/android/src/local/lightspeed`. Keep the application ID `local.ferry` and update provider authority stable for existing installations.

### Optional repository setup

- **Manual approval gate before publishing:** Go to **Settings → Environments → `release`** and enable **Required reviewers**.
- **Consistent Android signing key in CI:** Add these repository secrets so release APKs share your update key: `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASS`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASS`. PR validation uses a temporary key. Releases require the signing certificate used by v0.0.1.
- **itch.io publishing & in-app updates:** Add the `ITCH_API_KEY` repository secret (from the `swastik-git-dev` itch.io account) so releases upload builds and `update.json` to `swastik-git-dev/lightspeed`.

## Landing page

**Live site:** **https://lightspeedapp.vercel.app/**

The static landing page lives in [`apps/web/`](apps/web/) and builds into `apps/web/dist/` via Astro and Tailwind using `pnpm run build:web`. It is hosted on **Vercel**, which automatically builds and deploys on each push to `main`, while GitHub Actions only validates formatting and linting.

## Contributing

Lightspeed is built for community contributions — everyone is welcome to help improve it!

- **Found a bug or have an idea?** Open a [GitHub Issue](https://github.com/Swastikdan/lightspeed/issues) with steps to reproduce or details on what you'd like to see.
- **Have a fix or feature?** Open a [Pull Request](https://github.com/Swastikdan/lightspeed/pulls) with your changes. Every PR runs the CI build & test suite automatically.
- **Review & merge timing:** PRs will be reviewed and merged, though it may take some time.
- **Need your changes right away?** Don't wait on a merge or release — just follow the [Build locally with CreateKit](#build-locally-with-createkit) instructions above (`./createkit/build.sh`) to build and run your own copy of Lightspeed immediately.

## License

Lightspeed is released under the [MIT License](LICENSE). macOS builds dynamically link and bundle `libmtp` and `libusb` (licenses included inside `Lightspeed.app/Contents/Resources/`).
