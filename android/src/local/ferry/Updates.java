package local.ferry;

import android.content.Context;
import android.content.pm.*;
import android.net.Uri;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import org.json.*;

final class Updates {
  static final String REPO = "Swastikdan/lightspeed";
  static final String APK = "Lightspeed.apk";
  static final String FALLBACK_APK = "Galileo.apk";
  static final long MAX_APK_BYTES = 20L * 1024L * 1024L;
  final String version;
  final Uri url;

  interface Progress {
    void onPercent(int percent);
  }

  private Updates(String version, Uri url) {
    this.version = version;
    this.url = url;
  }

  static boolean newer(String candidate, String installed) throws IOException {
    if (!candidate.matches("[0-9]{1,9}([.][0-9]{1,9}){1,2}"))
      throw new IOException("Unexpected release version.");
    String[] a = candidate.split("[.]"), b = installed.split("[.]");
    for (int i = 0; i < 3; i++) {
      int x = i < a.length ? Integer.parseInt(a[i]) : 0;
      int y = i < b.length ? Integer.parseInt(b[i]) : 0;
      if (x != y) return x > y;
    }
    return false;
  }

  static Updates latest(String installed) throws Exception {
    URL endpoint = new URL("https://api.github.com/repos/" + REPO + "/releases/latest");
    HttpURLConnection connection = (HttpURLConnection) endpoint.openConnection();
    connection.setConnectTimeout(10000);
    connection.setReadTimeout(15000);
    connection.setRequestProperty("User-Agent", "Lightspeed-Android/" + installed);
    connection.setRequestProperty("Accept", "application/vnd.github+json");
    JSONObject release;
    try {
      int code = connection.getResponseCode();
      if (code != 200) throw new IOException("GitHub returned HTTP " + code + ". Try again later.");
      try (InputStream in = connection.getInputStream()) {
        ByteArrayOutputStream data = new ByteArrayOutputStream();
        byte[] buf = new byte[8192];
        int n;
        while ((n = in.read(buf)) != -1) {
          if (data.size() + n > 2097152) throw new IOException("Release details too large.");
          data.write(buf, 0, n);
        }
        release = new JSONObject(data.toString(StandardCharsets.UTF_8.name()));
      }
    } finally {
      connection.disconnect();
    }
    String version = release.getString("tag_name").replaceFirst("^[vV]", "");
    if (!newer(version, installed)) return null;
    JSONArray assets = release.getJSONArray("assets");
    for (int i = 0; i < assets.length(); i++) {
      JSONObject asset = assets.getJSONObject(i);
      String name = asset.getString("name");
      if (!APK.equals(name) && !FALLBACK_APK.equals(name)) continue;
      String link = asset.getString("browser_download_url");
      if (link.startsWith("https://github.com/" + REPO + "/releases/download/")
          && link.endsWith("/" + name)) return new Updates(version, Uri.parse(link));
    }
    throw new IOException("Lightspeed " + version + " has no Android download yet.");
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
          if (received > MAX_APK_BYTES) throw new IOException("Update package exceeded size limit.");
          out.write(buf, 0, n);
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
      if (info == null
          || info.versionName == null
          || !newer(info.versionName, installed)) {
        cached.delete();
      }
    } catch (IOException e) {
      cached.delete();
    }
  }
}
