package local.lightspeed;

import android.content.Context;
import android.content.pm.*;
import android.net.Uri;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.HashSet;
import java.util.Locale;
import java.util.Set;
import org.json.*;

final class Updates {
  static final String UPDATE_ORIGIN = "https://flux.swastik.workers.dev";
  static final String MANIFEST_URL = UPDATE_ORIGIN + "/games/lightspeed/update-manifest/latest";
  static final Set<String> ALLOWED_HOSTS =
      new HashSet<>(
          Arrays.asList("flux.swastik.workers.dev", "flux-itch-downloads.swastik.workers.dev"));
  static final long MAX_APK_BYTES = 20L * 1024L * 1024L;
  static final int MAX_MANIFEST_BYTES = 256 * 1024;
  final String version;
  final String summary;
  final Uri releaseUrl;
  final Uri url;
  final String expectedSha256;

  interface Progress {
    void onPercent(int percent);
  }

  private Updates(String version, Uri url, String expectedSha256, String notes) {
    this.summary = ReleaseNotes.summary(notes);
    this.releaseUrl =
        Uri.parse("https://github.com/Swastikdan/lightspeed/releases/tag/v" + version);
    this.version = version;
    this.url = url;
    this.expectedSha256 = expectedSha256;
  }

  static String versionFromTag(String tag) {
    if (tag == null) return null;
    String raw = tag.replaceFirst("^[vV]", "");
    int buildIdx = raw.indexOf("-build.");
    if (buildIdx > 0) {
      String build = raw.substring(buildIdx + "-build.".length());
      if (build.isEmpty() || !build.matches("[0-9]+")) return null;
      raw = raw.substring(0, buildIdx);
    }
    return raw.matches("[0-9]{1,9}([.][0-9]{1,9}){1,2}") ? raw : null;
  }

  static int[] parseVersion(String v) {
    String[] parts = v.split("[.]");
    return new int[] {
      Integer.parseInt(parts[0]),
      parts.length > 1 ? Integer.parseInt(parts[1]) : 0,
      parts.length > 2 ? Integer.parseInt(parts[2]) : 0
    };
  }

  static int compareVersions(int[] a, int[] b) {
    for (int i = 0; i < 3; i++) {
      if (a[i] != b[i]) return Integer.compare(a[i], b[i]);
    }
    return 0;
  }

  static boolean newer(String candidate, String installed) throws IOException {
    if (candidate == null || !candidate.matches("[0-9]{1,9}([.][0-9]{1,9}){1,2}"))
      throw new IOException("Unexpected release version.");
    String safeInstalled =
        installed != null && installed.matches("[0-9]{1,9}([.][0-9]{1,9}){1,2}")
            ? installed
            : "0.0.0";
    return compareVersions(parseVersion(candidate), parseVersion(safeInstalled)) > 0;
  }

  static String parseSha256(String value) {
    if (value == null) return null;
    String lower = value.toLowerCase(Locale.ROOT);
    if (lower.startsWith("sha256:")) {
      lower = lower.substring("sha256:".length());
    }
    return lower.matches("[a-f0-9]{64}") ? lower : null;
  }

  static boolean isAllowedDownloadUrl(String raw) {
    if (raw == null || raw.isEmpty()) return false;
    try {
      URL parsed = new URL(raw);
      String host = parsed.getHost() != null ? parsed.getHost().toLowerCase(Locale.ROOT) : "";
      int port = parsed.getPort();
      return "https".equalsIgnoreCase(parsed.getProtocol())
          && parsed.getUserInfo() == null
          && (port == -1 || port == 443)
          && ALLOWED_HOSTS.contains(host);
    } catch (MalformedURLException e) {
      return false;
    }
  }

  private static String toHex(byte[] bytes) {
    StringBuilder sb = new StringBuilder(bytes.length * 2);
    for (byte b : bytes) {
      sb.append(String.format(Locale.ROOT, "%02x", b));
    }
    return sb.toString();
  }

  static Updates parseManifest(String body, String installed) throws Exception {
    JSONObject json = new JSONObject(body);
    JSONObject android = json.optJSONObject("android");
    if (android == null) throw new IOException("Update manifest is missing Android metadata.");
    String rawVersion = android.optString("version", json.optString("version", null));
    String version = versionFromTag(rawVersion);
    if (version == null) throw new IOException("Unexpected update manifest version.");
    int[] current =
        parseVersion(
            installed != null && installed.matches("[0-9]{1,9}([.][0-9]{1,9}){1,2}")
                ? installed
                : "0.0.0");
    if (compareVersions(parseVersion(version), current) <= 0) return null;

    String link = android.optString("url", "");
    if (!isAllowedDownloadUrl(link)) {
      throw new IOException("Update download URL is not trusted.");
    }
    String sha256 = parseSha256(android.optString("sha256", null));
    if (sha256 == null) {
      throw new IOException("Update manifest is missing a valid SHA-256 checksum.");
    }
    Object notes = android.has("notes") ? android.opt("notes") : json.opt("notes");
    return new Updates(
        version, Uri.parse(link), sha256, notes instanceof String ? (String) notes : "");
  }

  static Updates latest(String installed) throws Exception {
    HttpURLConnection connection = openHttpsFollow(new URL(MANIFEST_URL), 15000);
    String body;
    try {
      try (InputStream in = connection.getInputStream()) {
        ByteArrayOutputStream data = new ByteArrayOutputStream();
        byte[] buf = new byte[8192];
        int n;
        while ((n = in.read(buf)) != -1) {
          if (data.size() + n > MAX_MANIFEST_BYTES)
            throw new IOException("Update details too large.");
          data.write(buf, 0, n);
        }
        body = data.toString(StandardCharsets.UTF_8.name());
      }
    } finally {
      connection.disconnect();
    }
    return parseManifest(body, installed);
  }

  private static HttpURLConnection openHttpsFollow(URL target, int readTimeoutMs)
      throws IOException {
    URL current = target;
    for (int hops = 0; hops < 6; hops++) {
      if (!"https".equalsIgnoreCase(current.getProtocol()) || current.getUserInfo() != null) {
        throw new IOException("Insecure update redirect blocked.");
      }
      String query = current.getQuery();
      if (query != null && query.toLowerCase(Locale.ROOT).contains("api_key=")) {
        throw new IOException("Unexpected credential in update redirect.");
      }
      HttpURLConnection conn = (HttpURLConnection) current.openConnection();
      try {
        conn.setInstanceFollowRedirects(false);
        conn.setConnectTimeout(15000);
        conn.setReadTimeout(readTimeoutMs);
        conn.setRequestProperty("User-Agent", "Lightspeed-Android");
        int code = conn.getResponseCode();
        if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
          String next = conn.getHeaderField("Location");
          conn.disconnect();
          if (next == null) throw new IOException("Invalid redirect from update server.");
          current = new URL(current, next);
          continue;
        }
        if (code == 404) {
          conn.disconnect();
          throw new IOException("No published updates found yet.");
        }
        if (code != 200) {
          conn.disconnect();
          throw new IOException("Update server returned HTTP " + code + ". Try again later.");
        }
        return conn;
      } catch (IOException | RuntimeException e) {
        conn.disconnect();
        throw e;
      }
    }
    throw new IOException("Too many redirects while downloading update.");
  }

  File downloadToCache(Context context, String installed, Progress progress) throws Exception {
    File dest = ApkProvider.updateFile(context);
    File tmp = new File(dest.getParentFile(), "Lightspeed.apk.tmp");
    if (tmp.exists()) tmp.delete();
    if (expectedSha256 == null) {
      throw new IOException("Missing update checksum.");
    }
    MessageDigest sha256 = MessageDigest.getInstance("SHA-256");
    HttpURLConnection conn = openHttpsFollow(new URL(url.toString()), 30000);
    boolean committed = false;
    try {
      try {
        long total = conn.getContentLengthLong();
        if (total > MAX_APK_BYTES) throw new IOException("Update package is unexpectedly large.");
        long received = 0;
        int lastPercent = -1;
        try (InputStream in = conn.getInputStream();
            OutputStream out = new FileOutputStream(tmp)) {
          byte[] buf = new byte[65536];
          int n;
          while ((n = in.read(buf)) != -1) {
            received += n;
            if (received > MAX_APK_BYTES)
              throw new IOException("Update package exceeded size limit.");
            out.write(buf, 0, n);
            sha256.update(buf, 0, n);
            if (total > 0 && progress != null) {
              int pct = (int) Math.min(100, (received * 100L) / total);
              if (pct != lastPercent) {
                lastPercent = pct;
                progress.onPercent(pct);
              }
            }
          }
        }
      } finally {
        conn.disconnect();
      }

      if (!expectedSha256.equals(toHex(sha256.digest()))) {
        throw new IOException("Update checksum did not match the published release.");
      }

      // Verify downloaded archive matches Lightspeed's package, signing certificate, and is newer.
      PackageManager pm = context.getPackageManager();
      PackageInfo archive =
          pm.getPackageArchiveInfo(tmp.getPath(), PackageManager.GET_SIGNING_CERTIFICATES);
      if (archive == null || !context.getPackageName().equals(archive.packageName)) {
        throw new IOException("Downloaded file is not a valid Lightspeed update.");
      }
      PackageInfo current =
          pm.getPackageInfo(context.getPackageName(), PackageManager.GET_SIGNING_CERTIFICATES);
      Signature[] archiveSigners =
          archive.signingInfo != null ? archive.signingInfo.getApkContentsSigners() : null;
      Signature[] currentSigners =
          current.signingInfo != null ? current.signingInfo.getApkContentsSigners() : null;
      if (archiveSigners == null
          || archiveSigners.length == 0
          || currentSigners == null
          || currentSigners.length == 0
          || !Arrays.equals(archiveSigners, currentSigners)) {
        throw new IOException("Update signature does not match the installed app.");
      }
      if (!newer(archive.versionName != null ? archive.versionName : "0.0.0", installed)) {
        throw new IOException("Downloaded version is not newer than installed.");
      }
      if (dest.exists()) dest.delete();
      if (!tmp.renameTo(dest)) {
        throw new IOException("Could not save update file.");
      }
      committed = true;
      return dest;
    } finally {
      if (!committed) tmp.delete();
    }
  }

  static void cleanupCache(Context context, String installed) {
    File cached = ApkProvider.updateFile(context);
    if (!cached.isFile()) return;
    PackageInfo info = context.getPackageManager().getPackageArchiveInfo(cached.getPath(), 0);
    try {
      if (info == null || info.versionName == null || !newer(info.versionName, installed)) {
        cached.delete();
      }
    } catch (IOException e) {
      cached.delete();
    }
  }
}
