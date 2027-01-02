<p align="center">
  <img src="apps/web/icon.svg" width="64" height="64" alt="Lightspeed logo">
</p>

<h1 align="center">Lightspeed</h1>

<p align="center">
  <strong>AirDrop-style wireless file sharing for Mac, Windows and Android</strong><br>
  No cloud · No account · Optional USB acceleration for Android storage transfers.
</p>

<p align="center">
  <a href="https://lightspeedapp.vercel.app/"><strong>Website</strong></a> ·
  <a href="https://github.com/Swastikdan/lightspeed/releases/latest"><strong>Download Latest Release</strong></a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#why-lightspeed">Why Lightspeed</a> ·
  <a href="#cicd--releases">CI/CD &amp; Releases</a> ·
  <a href="#contributing">Contributing</a>
</p>

<p align="center">
  <a href="https://lightspeed-media.swastikdan.workers.dev/launch-v1.mp4">
    <img src="docs/screenshots/launch-video.png" width="820" alt="Play the Lightspeed video: send files between Mac, Windows and Android">
  </a>
</p>

<p align="center">
  <a href="https://lightspeed-media.swastikdan.workers.dev/launch-v1.mp4"><strong>Watch the 48-second video</strong></a><br>
  A 9 GB file goes to a phone over USB and Wi-Fi, then resumes after the Wi-Fi drops.<br>
  <sub>App screens are recreated, and the 9 GB transfer is a sped-up sample.</sub>
</p>

---

[Changelog](https://lightspeedapp.vercel.app/changelog/) · [Nearby sharing across Mac, Windows and Android](docs/nearby.md) · [Windows x64 setup and resumable transfers on Mac and Windows](docs/resume.md)

## What’s new

- **Smaller downloads.** Nearby now runs directly in Swift on Mac and Java on Android. One APK of about 180 KB supports all CPU architectures on **Android 12 and newer**. Android 11 users can keep their [previous build](https://github.com/Swastikdan/lightspeed/releases/tag/v0.0.16).
- **Faster folders.** Nearby sends small files in groups instead of waiting for a reply after each one. Update the receiving app to get the speedup. Older versions stay compatible. Large folders also open and filter faster on Mac.
- **Easier setup.** Choose **Get Android app** on Mac and scan the QR code with your phone. The Mac download no longer includes an APK. Downloading the phone app requires internet access. USB transfers still work offline.
- **Fewer interruptions.** Drop files on the notch or menu bar to send to the only connected phone’s Downloads folder. Hold Option to choose a destination. Queue more files while a transfer is running or paused, remove individual items, and keep browsing over Wi-Fi.
- **Faster recovery.** Trusted phones reconnect sooner. Android overlaps storage and network operations and checks the received files before marking a transfer complete.

## What Lightspeed does

**Nearby** lets you send files directly between devices on the same private network. Choose the recipient, compare the six-digit code on first contact, and accept the transfer on the receiving device. Interrupted transfers can resume when the two devices reconnect.

- **Mac** supports the notch and menu bar drop targets, Finder sharing and the Nearby picker.
- **Windows** supports drag and drop, file and folder selection, and the Nearby picker.
- **Android** supports the system share sheet and in-app file selection.

The separate Android storage browser supports additional features.

- **USB + Wi-Fi together.** Wi-Fi works on its own. For multi-gigabyte movies or backups, plug in a USB cable and the Mac app splits files of 2 MiB or more between USB file transfer (MTP) and up to 4 parallel encrypted Wi-Fi streams. Every file is verified with **SHA-256**.
- **File preview.** Double-click a file or press Space in either pane. Supported movies and audio play automatically and stream over Wi-Fi. Quick Look previews other files. Phone documents and USB-only media use temporary copies that are removed when the preview closes.
- **Native apps.** Built with SwiftUI, WPF and Android views. Nearby runs in Swift on Mac and Java on Android 12 and newer. Windows uses a Go helper. There is no Electron, no account and no ads.
- **Clean updates.** Mac and Android download updates into a temporary private folder, verify signatures, update in place, and delete the temporary file. Nothing is left in **Downloads**.

## Screenshots

### macOS app (`USB + Wi-Fi` at `91.5 MB/s`)

<p align="center">
  <img src="docs/screenshots/macos-home.png" width="820" alt="Lightspeed for macOS transferring 9GB FILE.mkv at 91.5 MB/s across USB and Wi-Fi">
</p>

### Android companion (Android 12+)

| Home workspace | First-run setup gate |
| :---: | :---: |
| <img src="docs/screenshots/android-home.png" width="280" alt="Lightspeed Android home screen with Start sharing button, summary tiles, Read-only over Wi-Fi toggle, and Trusted computers section"> | <img src="docs/screenshots/android-access-gate.png" width="280" alt="Lightspeed Android first-run setup screen with grouped permissions list and circular check badges"> |

- **Left:** Redesigned monochrome workspace with one-tap **Start sharing**, summary tiles, **Read-only over Wi-Fi** toggle, background battery prompt, **Trusted computers** management, **Recent transfers**, and in-app **Check for updates**. During transfers, a live progress card appears inline.
- **Right:** Grouped setup gate requesting shared storage access upfront with circular check badges, while keeping optional permissions one tap away.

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
| **Android Share Sheet → selected device** | **Yes** | No | Manual | No | Sync delay |
| **Trusted devices (approve once)** | **Yes** | N/A | Partial | ADB keys | Account |
| **Android companion size** | **~180 KB APK** | — | 15–50 MB | — | 100+ MB |

## Connection modes

| Mode | Setup | Behavior |
| :--- | :--- | :--- |
| **Nearby** | Choose a device and compare six digits on first contact | Direct, resumable transfers over the local network. The receiver approves each new selection. |
| **USB only** | Plug in a data cable and select **File transfer** | Standard wired MTP transfer. No phone app required. |
| **Wi-Fi only** | Install the [Android APK](https://lightspeedapp.vercel.app/downloads/#android), tap **Start sharing**, enter the address on Mac, and confirm the 4-digit code | Encrypted TLS 1.3/1.2 transfer over your local network. |
| **USB + Wi-Fi** | Start sharing in the Android app on the same Wi-Fi, then plug in USB (**File transfer**) | Match the displayed code and approve both devices once. Trusted pairs reconnect automatically and split files ≥ 2 MiB across USB + parallel Wi-Fi streams, verified by SHA-256. |

### Transferring folders in either direction

Select a folder or multiple files in Lightspeed on the Mac and drag them to the other pane. The progress bar tracks the whole selection, including file counts and bytes transferred over each link.

- **Wi-Fi** can transfer up to three files or batches at once. Update both apps to batch up to 50 small files per request, each up to 256 KiB. The receiver checks each file’s SHA-256 before publishing it.
- **USB + Wi-Fi** can use both links for one large file while two other transfers use Wi-Fi. Small files use Wi-Fi batches.
- **USB only** works without the Android app. MTP transfers one file at a time. The Mac prepares up to eight upcoming uploads or checks and saves the previous download while the phone sends the next file.

### Quiet background reconnection

Open **Connection** or **Connect Wi-Fi** on the Mac and find **Trusted phones**. Match the six-character phone ID shown in Lightspeed on Android. Enter a nickname such as “Work” or “Personal” and click **Save**. Nicknames stay on this Mac and appear in the file browser, menu bar and sharing picker. Clear the nickname and save to restore the model name and short ID.

**Auto-reconnect** is a separate switch for each phone. Newly trusted phones have it on by default. When upgrading, only the previously enabled phone keeps auto-reconnect on. **Allow once** never enables it. Lightspeed connects to one available trusted phone at a time and leaves an active connection alone.

You can close the Mac window and leave Android sharing on. Lightspeed stays in the Mac menu bar, listens for local network changes and retries less often when phones are away, up to once every two minutes. Background checks never request pairing. If trust has been revoked, reconnect manually to approve it again.

**Disconnect Wi-Fi** pauses automatic connections on the Mac until you choose **Resume auto-reconnect** or reconnect manually. **Stop sharing** on Android stops the phone’s listener. Quitting the Mac app or force-stopping Android also stops background operation. If Android ends the sharing service, open Lightspeed on the phone and start sharing again.

### Reconnecting after a Wi-Fi or IP change

The Mac connects to the phone, even when the phone sends files. The Android app advertises its current address on the local network. The Mac remembers the phone’s certificate, uses Bonjour to find it, and checks that certificate before sending credentials. Saving the laptop’s IP would not tell the Mac where to reach the phone.

Moving between 2.4 GHz and 5 GHz on the same local network usually keeps the same address. Different network names, separate subnets, a different randomized Wi-Fi MAC address or a new DHCP lease can change it, for example from `192.168.1.5` to `192.168.1.6`. **A static IP is optional.**

1. Keep sharing enabled on Android. Choose **Trust this computer** on the phone and **Trust and Connect** on the Mac during pairing. Lightspeed tries to reconnect automatically.
2. If the phone stays offline, open **Connect Wi-Fi** on the Mac and choose **Reconnect** beside your saved phone. If discovery fails, enter the current address shown in Lightspeed on Android and check the pairing code if prompted. Retry any interrupted transfer.
3. Check that both devices can reach each other. Guest Wi-Fi, client isolation, VLANs and multicast filtering can block connections or Bonjour discovery. A fixed IP cannot bypass network isolation.
4. For a predictable address, use your router’s **DHCP reservation** for the phone’s Wi-Fi MAC address and leave the phone on DHCP. Check the MAC address shown for each saved Wi-Fi network. If you already set a static address on Android, check each network’s IP settings separately. Avoid assigning the same IP to multiple devices.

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
- **Android:** the storage server reuses one 512 KiB buffer per worker. Nearby uses up to two 512 KiB transfer buffers per large transfer so storage and network operations can overlap.

## Security model

[Nearby](docs/nearby.md) uses mutual TLS 1.3, device-specific queues and receiver approval. The Android storage browser has separate controls.

- **TLS 1.3 / 1.2** with a pinned phone certificate. A new private LAN address is allowed only when the certificate still matches.
- **Trusted computers** are recorded on Android as SHA-256 hashes. The Mac stores a random 256-bit credential per phone certificate in plaintext in `~/Library/Application Support/Lightspeed/Pairings/devices.json` (directory mode 0700, file mode 0600). Other apps running as your Mac user may be able to read these credentials and impersonate your Mac. A USB receipt links the transports and requires the same approval as Wi-Fi.
- **Read-only over Wi-Fi** lets a connected Mac browse and download shared storage. Changing the setting stops the sharing session. USB access is controlled separately by Android.
- **Share imports** accept up to 100 files and 8 GiB per share, keeping 128 MiB free. Nearby stores outgoing copies privately until delivery or removal from the queue.
- **Rate limiting** (3 failed/denied attempts → 60 s cooldown) and serialized approval dialogs.
- **Protected paths** block remote writes/creates/moves/deletes targeting `Lightspeed-Link-*`, `Lightspeed-USB-*`, `Android/data`, and `Android/obb`.

## Downloads & installing

Get the latest release from **[itch.io](https://swastik-git-dev.itch.io/lightspeed)** (direct downloads via [`flux.swastik.workers.dev`](https://flux.swastik.workers.dev/games/lightspeed/latest)), **[GitHub Releases](https://github.com/Swastikdan/lightspeed/releases/latest)**, or **Homebrew**:

### Homebrew (macOS, Apple Silicon)

Install directly from the cask in this repository ([`Casks/lightspeed.rb`](Casks/lightspeed.rb)) — no separate tap repo required:

```bash
brew tap swastikdan/lightspeed https://github.com/Swastikdan/lightspeed
brew install --cask swastikdan/lightspeed/lightspeed
```

### Direct download

- **macOS (`Lightspeed-macOS.dmg`):** Open the disk image, drag Lightspeed to Applications, then eject the image and open Lightspeed from Applications. On a first install you can also double-click the app in the image and choose **Install and Open** if available. The ZIP remains available for automatic updates and Homebrew. Verify checksums against `SHA256SUMS.txt` from the same release (`shasum -a 256 -c SHA256SUMS.txt`). Mac releases are self-signed. If macOS blocks a verified download, use **System Settings → Privacy & Security → Open Anyway**. To enable the Share menu extension, right-click any file → **Share → Edit Extensions…** and enable **Lightspeed**.
- **[Android downloads](https://lightspeedapp.vercel.app/downloads/#android)** — Download `Lightspeed.apk` for **Android 12 or newer** on any processor. Install once (if upgrading from an older `1.x` / `2.0.0` test APK, uninstall it once first since `v0.0.1` reset `versionCode` to `1`). Complete setup by granting **All files access**. Notifications and background activity are optional.

### Signing, notarization & store availability

- **Mac signing and saved devices** — Releases after 0.0.12 use a stable self-signed certificate. On upgrade, Lightspeed imports saved phone credentials that Keychain can release without prompting. Pair again with any phone that cannot reconnect. Legacy Keychain entries remain untouched. Preview and local builds are still ad hoc signed. Self-signing does not provide Apple notarization.
- **Release maintainers** — The main-only GitHub environment `mac-signing` holds `LIGHTSPEED_MAC_P12` (base64-encoded PKCS#12) and `LIGHTSPEED_MAC_P12_PASSWORD`. Restore both from the same encrypted backup if needed. The [signing script](apps/macos/tools/sign-release.sh) checks the certificate fingerprint and bundle ID. The update manifest uses a separate key.
- **Homebrew / `homebrew-cask`:** Official `homebrew-cask` requires repository notability thresholds and signed apps, so Lightspeed ships a self-hosted cask right in this repo ([`Casks/lightspeed.rb`](Casks/lightspeed.rb)) that `.github/workflows/release.yml` updates on release.

Update both apps and pair once again after upgrading from shared credentials. Start sharing with Android open. Compare the four digits, choose **Trust this computer** on Android and **Trust and Connect** on the Mac for automatic reconnection. Lightspeed checks the saved certificate for each enabled phone and uses Bonjour to find it if the address changes. Android resumes sharing on launch for trusted Macs and after Wi-Fi returns. **Allow once** expires when the phone sharing session ends.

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

The single APK uses Android 12’s TLS APIs and contains no native libraries. On Mac, choose **Get Android app** and scan the QR code to download directly on your phone. USB file transfer works offline without the Android app.

Mac packaging is independent of Android. The Mac app uses native Swift for Nearby sharing and generates the Android download QR code locally.

### Prerequisites

- **macOS** needs Xcode with `swift format` and Homebrew packages `libmtp` and `libusb`.
- **Android** needs JDK 17, Android SDK 36, build tools 36.0.0 and the command-line tools including Android Lint. Set `JAVA_HOME` and `ANDROID_HOME` to their installation paths. Set `LIGHTSPEED_KEYSTORE` to keep the same signing key across updates. It defaults to `~/.android/lightspeed-local.p12`.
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

Run `pnpm run validate:web` with Node 22.18+ to snapshot release metadata, build the site, check the generated download links and run web tests and style checks. Turbo includes the snapshot in the validation build key. An API outage produces an empty snapshot and links to the releases page. Ordinary `build:web` builds fetch live metadata and bypass caching.

Turbo also caches unsigned native compilation. Packaging and signing run each time. After changing local SDKs, run `pnpm run build --force` to refresh compiled outputs. Releases skip the GitHub Actions compilation cache. With the `TURBO_TEAM` repository variable and `TURBO_TOKEN` secret configured, builds on main read and write the Vercel Remote Cache. PRs request read-only access. Jobs without credentials use the local cache.

## CI/CD & Releases

[GitLab CI](.gitlab-ci.yml) runs web validation, Go race and Android interoperability tests, and shared Rust transfer tests in parallel. Download the site from the web job for seven days. Keep protected and unprotected caches separate. An unchanged merge can restore the validation build when the runner has the same cache, platform, toolchain and release data. Cache misses rebuild automatically. Never publish a merge request APK with its temporary key. Native signing and publication remain in the existing release workflow.

[PR validation](.github/workflows/ci.yml) selects Android, macOS and web from the diff against the PR base. The jobs run in parallel. Android server and fixture changes also run the Mac TLS tests. Successful workspace checks are cached by input tree within the PR, even when another job fails. A failed check runs again on the next push. PR APKs use a temporary signing key.

[Release](.github/workflows/release.yml) handles merged PRs on `main`. It compares native inputs with the last published release and builds only changed native apps. GitHub and itch.io receive the changed binaries and checksums. The shared release tag follows the existing version scheme. Each platform keeps its own last shipped version, notes, URL and checksum in the itch.io update manifest. Web-only merges deploy through Vercel and skip native publication.

For a combined release, the workflow prefers tested local builds when a matching manifest exists. Build the Mac app locally with the release version and build number, then run `bash createkit/build.sh stage`. Build Android on the Android box with the same version and a temporary key. Upload `Lightspeed-macOS.zip` and `Lightspeed.apk` to a draft named `staging-<version>`. Commit their SHA-256 checksums in `.github/staged/<version>.sha256` and the SHA-256 of `git ls-tree HEAD apps/android apps/core apps/nearby apps/macos` in `.github/staged/<version>.tree`. The workflow checks both inputs before re-signing. The signing runner can use Intel hardware because it never runs the Apple Silicon app. Without a matching manifest the hosted build path remains available.

The [website changelog](https://lightspeedapp.vercel.app/changelog/) reads stable GitHub releases automatically. Write user-facing changes under `## Release notes` in the PR description. The release includes that section up to the next top-level or second-level heading. If it is empty, the PR title is used.

### macOS builds on CircleCI

**Currently disabled:** Remote macOS builds (both GitHub Actions and CircleCI) are disabled. Build and verify the macOS app locally until re-enabled.

With `CIRCLECI_TOKEN` and `CIRCLECI_PROJECT_SLUG` configured, macOS builds and tests run directly on CircleCI instead of GitHub-hosted Mac runners. CircleCI uses the unique pipeline matching this repository and `.circleci/config.yml`. Set `CIRCLECI_PIPELINE_DEFINITION_ID` to select a specific pipeline. Fork PRs skip CircleCI because repository secrets are unavailable.

CircleCI builds, tests and packages the Mac app independently. Release signing keys stay in GitHub’s protected `mac-signing` and `release` environments.

The Mac bundle ID is `local.lightspeed.app` and the Finder extension is `local.lightspeed.app.share`. From 0.0.9 or earlier, quit the app, manually replace it in Applications and enable the new extension. Previous settings and pairings do not transfer.

The Android Java sources live in `apps/android/src/local/lightspeed`. The Android application ID is `local.lightspeed`. When upgrading from 0.0.9 or earlier, stop sharing on the old phone app, install the new APK manually, grant permissions, and pair again with the updated Mac app. The two Android installs can coexist. Remove the old one once the new connection works.

### Optional repository setup

- **Manual approval gate before publishing:** Go to **Settings → Environments → `release`** and enable **Required reviewers**.
- **Consistent Android signing key in CI:** Add these repository secrets so release APKs share your update key: `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASS`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASS`. PR validation uses a temporary key. Releases require the signing certificate used by v0.0.1.
- **Mac update signatures** use an Ed25519 PKCS#8 PEM stored as `LIGHTSPEED_MAC_UPDATE_SIGNING_KEY` in the GitHub `release` environment. The app checks the signature over its version, SHA-256, URL and notes. To rotate keys, ship both public keys in `AppUpdate.publisherKeys` with the current signer before switching the publishing key.
- **itch.io publishing & in-app updates:** Add the `ITCH_API_KEY` repository secret (from the `swastik-git-dev` itch.io account) so releases upload builds and `update.json` to `swastik-git-dev/lightspeed`.

## Landing page

**Live site:** **https://lightspeedapp.vercel.app/**

The static landing page lives in [`apps/web/`](apps/web/) and builds into `apps/web/dist/` via Astro and Tailwind using `pnpm run build:web`. It is hosted on **Vercel**, which automatically builds and deploys on each push to `main`, while GitHub Actions validates the generated site and runs web checks.

## Contributing

Lightspeed is built for community contributions — everyone is welcome to help improve it!

- **Found a bug or have an idea?** Open a [GitHub Issue](https://github.com/Swastikdan/lightspeed/issues) with steps to reproduce or details on what you'd like to see.
- **Have a fix or feature?** Open a [Pull Request](https://github.com/Swastikdan/lightspeed/pulls) with your changes. Every PR runs the CI build & test suite automatically.
- **Review & merge timing:** PRs will be reviewed and merged, though it may take some time.
- **Need your changes right away?** Don't wait on a merge or release — just follow the [Build locally with CreateKit](#build-locally-with-createkit) instructions above (`./createkit/build.sh`) to build and run your own copy of Lightspeed immediately.

## License

Lightspeed is released under the [MIT License](LICENSE). macOS builds dynamically link and bundle `libmtp` and `libusb` (licenses included inside `Lightspeed.app/Contents/Resources/`).
