# Lightspeed Nearby

Install a build with Nearby on both devices. Use a private IPv4 network where devices can reach each other. No account or internet connection is required. Each app can send and receive, including between two computers or two Android devices.

## Send a selection

- On **Mac**, use the antenna button → **Send files or folders**, the notch, the menu bar drop target, or Finder → Share → Lightspeed.
- On **Windows**, choose **Send files** or **Send folder**, or drop a selection into the window. Use **Nearby** to manage devices and pending transfers. Right-click the tray icon to enable or remove the Explorer **Send to → Lightspeed** shortcut. On Windows 11, use **Show more options** to find **Send to**.
- On **Android**, start sharing. Use **Send files** or the system share sheet. Up to 100 files and 8 GiB can be imported per share. Keep Lightspeed visible when approving requests. The app needs room for a private copy of the selection.

Choose the intended device. On first contact compare the six digits on **both** screens and decline if they differ. By default, the recipient approves each new selection. A remembered device can be selected while offline. The queue keeps that destination even if a different computer connects.

Received items appear together under `Downloads/Lightspeed-<id>`. Each selection gets its own directory. Sharing a folder copies its contents once. Subsequent edits and deletions stay local.

## Automatic receipt on Mac

Open **Nearby** on the receiving Mac and turn on **Automatically receive files** for a paired device. This gives that device permission to save new selections in Downloads while Nearby is visible. It cannot open files, browse the Mac, or start folder sync through this permission. Turn the switch off to ask again, or choose **Forget** to remove the pairing and its grants.

Each side keeps its own permissions. Pairing records the certificate fingerprint after code comparison. Mutual TLS proves possession of the corresponding private key on subsequent connections. The receiver checks its own grants for that fingerprint. A matching device name or IP address cannot grant access. A new identity must pair again.

## One-way folder sync

Send a file once to pair the devices. On the sending device open **Nearby**, select **Sync folder** next to the paired recipient and choose a folder. On Android choose a subfolder of internal storage. The recipient must approve ongoing sync. A rule copies new and changed files into its own `Downloads/Lightspeed-Sync-<id>` folder. Future updates for that rule arrive automatically.

The sender scans roughly once a minute while running. The current scanner reads the full folder to detect content changes, so large folders can increase disk and battery use. Prior versions are kept beside updated files with a `.previous-<id>` suffix. Deletions stay local. Renames create another copy. Choose **Stop sync** at the source or **Forget device** on the receiver to revoke automatic acceptance. Removing a pending sync update also stops its rule.

## Connections and privacy

Devices advertise their name and certificate fingerprint over UDP on port 48372 every three seconds. A visible desktop accepts requests while Lightspeed is running, including when the Mac window is closed. Turn off discovery and receiving in **Nearby** to hide the desktop and block new incoming requests. On Android, stop sharing to stop both Nearby and Android storage connections. Read-only mode blocks incoming Nearby transfers.

**Find by IP** sends a directed discovery request when broadcasts are filtered. Check the address in Nearby on the receiving desktop or the sharing screen on Android. Permit local network access and UDP and TCP 48372 on the private network. Guest Wi-Fi can prevent devices from reaching one another even by IP.

Nearby verifies the selected certificate during mutual TLS 1.3. The comparison code comes from the live TLS session. Pairing for Nearby does not grant permission to browse storage. The separate [Android storage connection](resume.md) retains its own four-digit approval, file browser and optional USB acceleration. Use a matching Nearby build for Android share-sheet sends.

## Recovery

After hashing the selection, the sender saves an atomic JSON job in the app's private state directory. Keep the original files available on desktops. Android sends the private snapshots imported when sharing and removes them after delivery or queue removal.

Leave the hidden `.lightspeed-<id>.partial` directory in place. After a disconnection, reopen both apps and enable sharing. The sender retries automatically, rechecks the source, and compares the receiver's SHA-256 prefix against the source. A damaged prefix restarts that file. The receiver verifies the full selection before publishing it, then saves a receipt so a lost final acknowledgement cannot create duplicates.

Use **Retry** after a declined request or storage failure. If a desktop source changed, remove the job and send a new selection. **Remove from queue** stops the outgoing job. It leaves partial data on the receiver, which can be removed manually when no longer needed. Forgetting a device removes the pairing. Remove pending jobs separately.

## Development

The Mac app uses Swift, Network.framework and CryptoKit. Its tests use Go 1.25 or newer to run a compatible peer over loopback. Android 12+ uses the platform TLS exporter and Java file APIs. The default APK has no native libraries. Run `bash apps/android/tests/nearby.sh` on Linux for Android protocol tests against the Go peer. Windows uses the Go helper over private pipes and ships nearby.exe. The Mac app keeps existing Nearby identities, receipts, queued jobs and sync rules in Application Support.

Run `go test -race ./...` from `apps/nearby` for loopback and shared conformance tests (`conformance/vectors.json`, also validated by `NearbyConformanceTest` on Android and `checkConformance()` on macOS). For device verification, send in both directions for each pairing, compare the codes, decline a selection, disconnect Wi-Fi mid-file, reconnect with a different address, and compare the received files. Repeat with a second paired receiver online to confirm that only the chosen peer gets the request.
