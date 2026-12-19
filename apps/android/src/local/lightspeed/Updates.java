package local.lightspeed;

import android.content.Context;
import android.content.pm.*;
import android.net.Uri;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import org.json.*;

final class Updates {
  static final String REPO = "Swastikdan/lightspeed";
  static final String APK = "Lightspeed.apk";
  static final String FALLBACK_APK = "Galileo.apk";
  static final long MAX_APK_BYTES = 20L * 1024L * 1024L;
  final String version;
  final Uri url;
  final String expectedSha256;

  interface Progress {
    void onPercent(int percent);
  }

  private Updates(String version, Uri url, String expectedSha256) {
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
    if (!candidate.matches("[0-9]{1,9}([.][0-9]{1,9}){1,2}"))
      throw new IOException("Unexpected release version.");
    return compareVersions(parseVersion(candidate), parseVersion(installed)) > 0;
  }

  static String parseDigest(String digest) {
    if (digest == null) return null;
    String lower = digest.toLowerCase(java.util.Locale.ROOT);
    if (!lower.startsWith("sha256:")) return null;
    String hex = lower.substring("sha256:".length());
    return hex.matches("[a-f0-9]{64}") ? hex : null;
  }

  private static String toHex(byte[] bytes) {
    StringBuilder sb = new StringBuilder(bytes.length * 2);
    for (byte b : bytes) {
      sb.append(String.format(java.util.Locale.ROOT, "%02x", b));
    }
    return sb.toString();
  }

  static Updates latest(String installed) throws Exception {
    int[] current =
        parseVersion(installed.matches("[0-9]{1,9}([.][0-9]{1,9}){1,2}") ? installed : "0.0.0");
    Updates best = null;
    int[] bestNum = current;
    String downloadPrefix = "https://github.com/" + REPO + "/releases/download/";

    for (int page = 1; page <= 10; page++) {
      URL endpoint =
          new URL("https://api.github.com/repos/" + REPO + "/releases?per_page=100&page=" + page);
      HttpURLConnection connection = (HttpURLConnection) endpoint.openConnection();
      connection.setConnectTimeout(10000);
      connection.setReadTimeout(15000);
      connection.setRequestProperty("User-Agent", "Lightspeed-Android/" + installed);
      connection.setRequestProperty("Accept", "application/vnd.github+json");
      JSONArray releases;
      String linkHeader;
      try {
        int code = connection.getResponseCode();
        if (code == 404) throw new IOException("No published releases found yet.");
        if (code != 200)
          throw new IOException("GitHub returned HTTP " + code + ". Try again later.");
        linkHeader = connection.getHeaderField("Link");
        try (InputStream in = connection.getInputStream()) {
          ByteArrayOutputStream data = new ByteArrayOutputStream();
          byte[] buf = new byte[8192];
          int n;
          while ((n = in.read(buf)) != -1) {
            if (data.size() + n > 4194304) throw new IOException("Release details too large.");
            data.write(buf, 0, n);
          }
          releases = new JSONArray(data.toString(StandardCharsets.UTF_8.name()));
        }
      } finally {
        connection.disconnect();
      }

      for (int r = 0; r < releases.length(); r++) {
        JSONObject release = releases.getJSONObject(r);
        if (release.optBoolean("draft", false) || release.optBoolean("prerelease", false)) continue;
        String version = versionFromTag(release.optString("tag_name", null));
        if (version == null) continue;
        int[] candidate = parseVersion(version);
        if (compareVersions(candidate, bestNum) <= 0) continue;
        JSONArray assets = release.optJSONArray("assets");
        if (assets == null) continue;
        for (int i = 0; i < assets.length(); i++) {
          JSONObject asset = assets.getJSONObject(i);
          String name = asset.optString("name", "");
          if (!APK.equals(name) && !FALLBACK_APK.equals(name)) continue;
          String link = asset.optString("browser_download_url", "");
          if (link.startsWith(downloadPrefix) && link.endsWith("/" + name)) {
            String sha256 = parseDigest(asset.optString("digest", null));
            best = new Updates(version, Uri.parse(link), sha256);
            bestNum = candidate;
            break;
          }
        }
      }

      if (linkHeader == null || !linkHeader.contains("rel=\"next\"")) break;
    }
    return best;
  }

  private static HttpURLConnection openHttpsFollow(URL target) throws IOException {
    URL current = target;
    for (int hops = 0; hops < 6; hops++) {
      if (!"https".equalsIgnoreCase(current.getProtocol())) {
        throw new IOException("Insecure update redirect blocked.");
      }
      HttpURLConnection conn = (HttpURLConnection) current.openConnection();
      conn.setInstanceFollowRedirects(false);
      conn.setConnectTimeout(15000);
      conn.setReadTimeout(30000);
      conn.setRequestProperty("User-Agent", "Lightspeed-Android");
      int code = conn.getResponseCode();
      if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
        String next = conn.getHeaderField("Location");
        conn.disconnect();
        if (next == null) throw new IOException("Invalid redirect from GitHub.");
        current = new URL(current, next);
        continue;
      }
      if (code != 200) {
        conn.disconnect();
        throw new IOException("Download failed (HTTP " + code + ").");
      }
      return conn;
    }
    throw new IOException("Too many redirects while downloading update.");
  }

  File downloadToCache(Context context, String installed, Progress progress) throws Exception {
    File dest = ApkProvider.updateFile(context);
    File tmp = new File(dest.getParentFile(), "Lightspeed.apk.tmp");
    if (tmp.exists()) tmp.delete();
    MessageDigest sha256 = expectedSha256 != null ? MessageDigest.getInstance("SHA-256") : null;
    HttpURLConnection conn = openHttpsFollow(new URL(url.toString()));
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
          if (sha256 != null) sha256.update(buf, 0, n);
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

    if (sha256 != null && !expectedSha256.equals(toHex(sha256.digest()))) {
      tmp.delete();
      throw new IOException("Update checksum did not match the GitHub release.");
    }

    // Verify downloaded archive matches Lightspeed's package, signing certificate, and is newer.
    PackageManager pm = context.getPackageManager();
    PackageInfo archive =
        pm.getPackageArchiveInfo(tmp.getPath(), PackageManager.GET_SIGNING_CERTIFICATES);
    if (archive == null || !context.getPackageName().equals(archive.packageName)) {
      tmp.delete();
      throw new IOException("Downloaded file is not a valid Lightspeed update.");
    }
    PackageInfo current =
        pm.getPackageInfo(context.getPackageName(), PackageManager.GET_SIGNING_CERTIFICATES);
    if (archive.signingInfo == null
        || current.signingInfo == null
        || !java.util.Arrays.equals(
            archive.signingInfo.getApkContentsSigners(),
            current.signingInfo.getApkContentsSigners())) {
      tmp.delete();
      throw new IOException("Update signature does not match the installed app.");
    }
    if (!newer(archive.versionName != null ? archive.versionName : "0.0.0", installed)) {
      tmp.delete();
      throw new IOException("Downloaded version is not newer than installed.");
    }
    if (dest.exists()) dest.delete();
    if (!tmp.renameTo(dest)) {
      tmp.delete();
      throw new IOException("Could not save update file.");
    }
    return dest;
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
