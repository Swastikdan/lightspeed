package local.lightspeed;

import org.json.JSONObject;

/**
 * Behavioral tests for Updates manifest validation, version parsing, checksum parsing, and download
 * URL trust checks.
 */
public final class UpdatesBehaviorTest {
  private static final String VALID_SHA = "a".repeat(64);
  private static final String VALID_URL =
      "https://flux.swastik.workers.dev/games/lightspeed/android/v0.0.20-build.20";

  private static void check(boolean condition, String message) {
    if (!condition) throw new AssertionError(message);
  }

  private static String manifest(String version, String url, String sha, Object notes)
      throws Exception {
    JSONObject android = new JSONObject();
    if (version != null) android.put("version", version);
    if (url != null) android.put("url", url);
    if (sha != null) android.put("sha256", sha);
    if (notes != null) android.put("notes", notes);
    return new JSONObject().put("android", android).toString();
  }

  public static void main(String[] args) throws Exception {
    var versions =
        new JSONObject(
                java.nio.file.Files.readString(
                    java.nio.file.Path.of("../../tests/vectors/core.json")))
            .getJSONArray("versions");
    for (int i = 0; i < versions.length(); i++) {
      var row = versions.getJSONArray(i);
      check(Updates.newer(row.getString(0), row.getString(1)) == row.getBoolean(2), row.toString());
    }
    // Version tags
    check("0.0.20".equals(Updates.versionFromTag("v0.0.20")), "v prefix");
    check("0.0.20".equals(Updates.versionFromTag("V0.0.20-build.20")), "V prefix + build");
    check(Updates.versionFromTag(null) == null, "null tag");
    check(Updates.versionFromTag("0.0.20-build.") == null, "empty build suffix");
    check(Updates.versionFromTag("0.0.20-build.abc") == null, "non-numeric build suffix");
    check(Updates.versionFromTag("1.2.3.4") == null, "4-part version rejected");

    // Version ordering & null/prerelease installed handling
    check(Updates.newer("0.0.20", "0.0.19"), "patch bump");
    check(Updates.newer("0.1.0", "0.0.99"), "minor bump");
    check(Updates.newer("1.0", "0.9.9"), "2-part major bump");
    check(!Updates.newer("0.0.19", "0.0.19"), "equal version");
    check(!Updates.newer("0.0.18", "0.0.19"), "downgrade");
    check(Updates.newer("0.0.1", null), "null installed treated as 0.0.0");
    check(Updates.newer("0.0.1", "0.0.0-dev"), "prerelease installed handled safely");

    // Checksum parsing
    check(VALID_SHA.equals(Updates.parseSha256(VALID_SHA.toUpperCase())), "uppercase SHA");
    check(VALID_SHA.equals(Updates.parseSha256("SHA256:" + VALID_SHA)), "sha256: prefix");
    check(Updates.parseSha256(null) == null, "null SHA");
    check(Updates.parseSha256("a".repeat(63)) == null, "short SHA");
    check(Updates.parseSha256("g".repeat(64)) == null, "non-hex SHA");

    // Download URL trust checks
    check(Updates.isAllowedDownloadUrl(VALID_URL), "allowed host HTTPS");
    check(
        Updates.isAllowedDownloadUrl("https://flux-itch-downloads.swastik.workers.dev:443/x"),
        "allowed secondary host explicit 443");
    check(!Updates.isAllowedDownloadUrl("http://flux.swastik.workers.dev/x"), "HTTP rejected");
    check(
        !Updates.isAllowedDownloadUrl("https://flux.swastik.workers.dev:8443/x"),
        "non-443 port rejected");
    check(
        !Updates.isAllowedDownloadUrl("https://user@flux.swastik.workers.dev/x"),
        "userinfo rejected");
    check(
        !Updates.isAllowedDownloadUrl("https://flux.swastik.workers.dev.evil.com/x"),
        "suffix spoof rejected");
    check(!Updates.isAllowedDownloadUrl("https://evil.com/x"), "untrusted host rejected");
    check(!Updates.isAllowedDownloadUrl(""), "empty URL rejected");
    check(!Updates.isAllowedDownloadUrl(null), "null URL rejected");

    // Manifest parsing
    Updates up =
        Updates.parseManifest(
            manifest("v0.0.20-build.20", VALID_URL, VALID_SHA, "- Fast sync."), "0.0.19");
    check(
        up != null && "0.0.20".equals(up.version) && VALID_SHA.equals(up.expectedSha256),
        "valid manifest");
    check("• Fast sync.".equals(up.summary), "notes summary");
    check(
        Updates.parseManifest(manifest("v0.0.19-build.19", VALID_URL, VALID_SHA, ""), "0.0.19")
            == null,
        "same version returns null");
    check(
        Updates.parseManifest(
                manifest("v0.0.20-build.20", VALID_URL, VALID_SHA, JSONObject.NULL), null)
            != null,
        "null notes & installed");

    for (String bad :
        new String[] {
          "{}",
          manifest("invalid", VALID_URL, VALID_SHA, ""),
          manifest("v0.0.20-build.20", "https://evil.com/app.apk", VALID_SHA, ""),
          manifest("v0.0.20-build.20", VALID_URL, "badsha", ""),
          manifest("v0.0.20-build.20", VALID_URL, null, ""),
        }) {
      boolean rejected = false;
      try {
        Updates.parseManifest(bad, "0.0.19");
      } catch (Exception expected) {
        rejected = true;
      }
      check(rejected, "accepted invalid manifest: " + bad);
    }

    System.out.println("UpdatesBehaviorTest passed");
  }
}
