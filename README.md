# Twinport

Twinport connects a Mac and an Android phone over standard USB File Transfer (MTP), a private local Wi-Fi network, or **both at the same time**. Developer options, USB debugging, and wireless debugging stay off. USB by itself requires no phone app.

## Connection modes

| Mode | Setup | Behavior |
|---|---|---|
| **USB only** | Plug in a data cable and select **File transfer** | Standard wired MTP transfer. No phone app required. |
| **Wi-Fi only** | Install `Twinport.apk`, tap **Start sharing**, enter the address on Mac, and confirm the 4-digit code | Encrypted TLS 1.3/1.2 transfer over your local network. |
| **USB + Wi-Fi** | Start sharing in the Android app on the same Wi-Fi, then plug in USB (**File transfer**) | Pairs automatically over USB with zero code entry and splits files ≥ 2 MiB across USB + dual Wi-Fi streams, verified by SHA-256. |

## Measured speed (Motorola Edge 70 Pro, 1 GiB file)

The Motorola Edge 70 Pro uses a **USB 2.0 port** (480 Mbps physical ceiling, ~30–35 MB/s over MTP). Combining USB with two parallel TLS Wi-Fi streams pushes throughput past the cable ceiling:

| Direction | USB carried | Wi-Fi carried | Chunk transfer | Including SHA-256 verify |
|---|---:|---:|---:|---:|
| Mac → Phone | 696.3 MB | 377.5 MB | **49.0 MB/s** | 44.3 MB/s |
| Phone → Mac | 822.1 MB | 251.7 MB | **39.7 MB/s** | 36.7 MB/s |

Both directions were verified byte-for-byte. On a faster 5 GHz or 6 GHz Wi-Fi link with less interference, the Wi-Fi lanes automatically claim a larger share of chunks.

## Updates from GitHub Releases

Both apps check `https://api.github.com/repos/Swastikdan/twinport/releases/latest` and download updates directly into the device’s **Downloads** folder:

- **macOS:** **Twinport → Check for Updates…** downloads `Twinport-macOS.zip` to `~/Downloads/` and reveals it in Finder.
- **Android:** **Check for updates** in the companion app downloads `Twinport.apk` to `Downloads/` via `DownloadManager`. Open the file to update in place.

Because the Mac build is ad hoc signed (not notarized by Apple), on first launch open **System Settings → Privacy & Security → Open Anyway** if macOS prompts.

## Set up the Android companion

1. Connect your phone over USB in **File transfer** mode and click **Send Android installer** in Twinport (or download `Twinport.apk` from [GitHub Releases](https://github.com/Swastikdan/twinport/releases/latest)).
2. Open **Downloads → Twinport.apk** and approve installation.
3. On Android 11+, grant **All files access** so Twinport can read, write, and delete files in shared storage.
4. Connect both devices to the same trusted Wi-Fi network and tap **Start sharing**. Keep the app open and the phone unlocked.

## Android companion features

- Live status badge (`OFFLINE`, `READY`, `USB + WI-FI · 2 LINKS`, `WI-FI · CONNECTED`)
- Proportional USB vs. Wi-Fi usage bar showing bytes carried by each link
- Persistent **Recent transfers** history (Sent / Received, file size, timestamp, expandable up to 100 entries, with Clear confirmation)
- One-tap **Check for updates** from GitHub Releases

## Mac shortcuts & file actions

| Shortcut | Action |
|---|---|
| `⌘[` / `⌘]` | Back / Forward in focused pane |
| `⌘↑` | Enclosing folder |
| `⌘R` | Refresh & reconnect |
| `Delete` / `⌘Delete` | Delete selected phone items (with confirmation) |
| `Return` | Rename single selected phone item |
| `⌘E` | Edit phone file on Mac |
| `⌘S` | Save edited copy back to phone (verified before replacing) |
| `⌘P` | Pause / Resume active transfer |
| `⌘.` | Stop active transfer |

Right-click items in the phone pane for **Edit on Mac…**, **Rename…**, and **Delete from Phone…**. Working copies are stored under `~/Library/Application Support/Twinport/Edits`.

## Build with CreateKit

`createkit/build.sh` builds the Android APK, the macOS app bundle, the Cloudflare landing page, and release archives:

```bash
./createkit/build.sh android   # Build & sign android/Twinport.apk
./createkit/build.sh mac       # Build & ad-hoc sign Twinport.app (bundles Twinport.apk)
./createkit/build.sh site      # Build Cloudflare static assets into site/dist
./createkit/build.sh test      # Run unit tests & TLS companion fixture tests
./createkit/build.sh release   # Build all targets & package dist/Twinport-macOS.zip, dist/Twinport.apk, SHA256SUMS.txt
./createkit/build.sh all       # Default: android + mac + site
```

### Prerequisites

- **macOS build:** Xcode (Command Line Tools or full Xcode.app) and Homebrew (`brew install libmtp`).
- **Android build:** JDK 17 (`openjdk@17`), Android SDK 36, and build tools `36.0.0`. Set `TWINPORT_KEYSTORE` (defaults to `~/.android/ferry-local.p12`) to keep the same signing key across updates.
- **Site build:** Node.js 18+ (no npm dependencies required).

## Deploy the landing page to Cloudflare

The repository includes [`wrangler.jsonc`](wrangler.jsonc) configured for Cloudflare Workers Static Assets:

```jsonc
{
  "name": "twinport",
  "compatibility_date": "2026-06-01",
  "build": { "command": "node site/build.mjs" },
  "assets": { "directory": "./site/dist" }
}
```

### Option 1: Cloudflare Dashboard (Git integration)

1. In Cloudflare Dashboard, go to **Workers & Pages → Create → Import a repository** and select `Swastikdan/twinport`.
2. Build command: `node site/build.mjs`
3. Build output / assets directory: `site/dist`
4. Deploy. Every push to `main` rebuilds and deploys automatically.

### Option 2: Deploy locally with Wrangler

```bash
node site/build.mjs
npx wrangler deploy
```

Download buttons on the landing page point to:
- `https://github.com/Swastikdan/twinport/releases/latest/download/Twinport-macOS.zip`
- `https://github.com/Swastikdan/twinport/releases/latest/download/Twinport.apk`

## Testing

```bash
./test.sh                 # Mac navigation, queue, copy, and shortcut tests
bash Tests/wireless.sh    # Local TLS Java companion server, dual-link writes, failover, traversal & cert-pinning tests
```
