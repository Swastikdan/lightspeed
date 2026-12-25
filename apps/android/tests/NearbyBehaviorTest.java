package local.lightspeed;

import static local.lightspeed.NearbyFiles.*;

import java.net.*;
import java.nio.file.*;
import java.security.*;
import java.util.*;
import org.conscrypt.Conscrypt;
import org.json.*;

/**
 * Behavioral tests for Nearby edge cases, security boundaries, null safety, Unicode label
 * truncation, and TLS failure cleanup (no thread/socket leaks).
 */
public final class NearbyBehaviorTest {
  private static void check(boolean condition, String message) {
    if (!condition) throw new AssertionError(message);
  }

  public static void main(String[] args) throws Exception {
    JSONObject vectors =
        new JSONObject(Files.readString(Paths.get("../../tests/vectors/core.json")));
    JSONObject offer = vectors.getJSONObject("offer");
    check(validate(offer) == 7, "offer total");
    check(
        receipt(vectors.getString("sender"), offer).equals(vectors.getString("receipt")),
        "receipt");
    JSONObject codes = vectors.getJSONObject("codes");
    for (Iterator<String> keys = codes.keys(); keys.hasNext(); ) {
      String key = keys.next();
      check(
          NearbyTLS.approvalCode(Integer.parseUnsignedInt(key)).equals(codes.getString(key)), key);
    }
    JSONObject cases = vectors.getJSONObject("paths");
    for (Iterator<String> keys = cases.keys(); keys.hasNext(); ) {
      String key = keys.next();
      offer.getJSONArray("Files").getJSONObject(1).put("Path", key);
      try {
        validate(offer);
        check(cases.getBoolean(key), "accepted " + key);
      } catch (Hold rejected) {
        check(!cases.getBoolean(key), "rejected " + key);
      }
    }
    Security.insertProviderAt(Conscrypt.newProvider(), 1);
    Path base = Paths.get(args[0]).resolve("behavior");
    Files.createDirectories(base);

    // 1. Label sanitization: null, control chars, line separators, emoji surrogate safety.
    check("Nearby device".equals(Nearby.label(null)), "null label");
    check(
        "Nearby device".equals(Nearby.label("  \u0000\u2028\u2029\u0007  ")),
        "blank/control label");
    String emojis = "🚀".repeat(80);
    String truncated = Nearby.label(emojis);
    check(
        truncated.codePointCount(0, truncated.length()) == 64,
        "label must clamp to 64 code points");
    check(
        !Character.isHighSurrogate(truncated.charAt(truncated.length() - 1)),
        "split surrogate pair");

    // 2. Local IP filtering rejects public, multicast, unspecified, and IPv6 addresses.
    check(Nearby.local(InetAddress.getByName("127.0.0.1")), "loopback allowed");
    check(Nearby.local(InetAddress.getByName("192.168.1.42")), "RFC1918 192.168 allowed");
    check(Nearby.local(InetAddress.getByName("10.0.0.5")), "RFC1918 10.x allowed");
    check(Nearby.local(InetAddress.getByName("172.16.5.4")), "RFC1918 172.16 allowed");
    check(Nearby.local(InetAddress.getByName("169.254.1.2")), "link-local allowed");
    check(!Nearby.local(InetAddress.getByName("8.8.8.8")), "public IPv4 rejected");
    check(!Nearby.local(InetAddress.getByName("0.0.0.0")), "unspecified rejected");
    check(!Nearby.local(InetAddress.getByName("224.0.0.1")), "multicast rejected");
    check(!Nearby.local(InetAddress.getByName("::1")), "IPv6 rejected");

    // 3. Offer validation catches duplicates, invalid checksums, oversized dirs, invalid IDs.
    String validId = "a".repeat(64);
    String validHash = "b".repeat(64);
    JSONObject[] badOffers = {
      object(
          "ID",
          "short",
          "Files",
          new JSONArray().put(object("Path", "a", "Directory", true, "Size", 0))),
      object(
          "ID",
          validId,
          "Sync",
          "bad",
          "Files",
          new JSONArray().put(object("Path", "a", "Directory", true, "Size", 0))),
      object("ID", validId, "Files", new JSONArray()),
      object(
          "ID",
          validId,
          "Files",
          new JSONArray().put(object("Path", "a", "Directory", true, "Size", 1))),
      object(
          "ID",
          validId,
          "Files",
          new JSONArray()
              .put(object("Path", "a", "Directory", true, "Size", 0, "Hash", validHash))),
      object(
          "ID",
          validId,
          "Files",
          new JSONArray().put(object("Path", "a", "Directory", false, "Size", 1, "Hash", "bad"))),
      object(
          "ID",
          validId,
          "Files",
          new JSONArray()
              .put(object("Path", "Photo.JPG", "Directory", false, "Size", 1, "Hash", validHash))
              .put(object("Path", "photo.jpg", "Directory", false, "Size", 1, "Hash", validHash))),
      object(
          "ID",
          validId,
          "Files",
          new JSONArray().put(object("Path", "a".repeat(4097), "Directory", true, "Size", 0))),
    };
    for (JSONObject bad : badOffers) {
      boolean rejected = false;
      try {
        validate(bad);
      } catch (Hold expected) {
        rejected = true;
      }
      check(rejected, "accepted invalid offer: " + bad);
    }

    // 4. Null-safe commands, malformed IPv4 octets, and release(null) never crash.
    List<String> statuses = Collections.synchronizedList(new ArrayList<>());
    Nearby node =
        new Nearby(
            base.resolve("private").toFile(),
            base.resolve("downloads").toFile(),
            "Tester",
            false,
            socket -> Conscrypt.exportKeyingMaterial(socket, NearbyTLS.LABEL, null, 4),
            ev -> {
              if ("status".equals(ev.optString("Type"))) statuses.add(ev.optString("Text"));
            },
            () -> {});
    node.initialize();
    try {
      node.command(null, null, null, null);
      node.command("accept", null, null, "");
      node.command("send", null, null, "");
      node.release(null);
      node.release(new JSONArray().put(""));
      Path unrelated = Files.writeString(base.resolve("keep.txt"), "keep");
      node.release(new JSONArray().put(unrelated.toString()));
      check(Files.exists(unrelated), "release() must never delete non-import user files");

      // Malformed IPv4 octet must emit user-friendly message instead of throwing
      // UnknownHostException.
      node.command("probe", "", null, "999.999.999.999");
      long deadline = System.currentTimeMillis() + 3000;
      while (statuses.isEmpty() && System.currentTimeMillis() < deadline) Thread.sleep(20);
      check(
          statuses.stream().anyMatch(s -> s.contains("private IPv4")),
          "expected private IPv4 message for 999.999.999.999, got: " + statuses);

      // 5. startSync rejects partial staging directories and null paths.
      node.remember(object("ID", validId, "IP", "127.0.0.1", "Name", "Peer"));
      Path partial = Files.createDirectories(base.resolve(".lightspeed-abc.partial"));
      boolean partialRejected = false;
      try {
        node.startSync(validId, new JSONArray().put(partial.toString()));
      } catch (Hold expected) {
        partialRejected = true;
      }
      check(partialRejected, "startSync must reject .lightspeed- partial directory");

      boolean nullRejected = false;
      try {
        node.startSync(validId, null);
      } catch (Hold expected) {
        nullRejected = true;
      }
      check(nullRejected, "startSync must reject null paths");

      // 6. Failed TLS handshakes do not spawn leaking watchdog threads.
      int beforeThreads = Thread.activeCount();
      try (ServerSocket dummy = new ServerSocket(0, 16, InetAddress.getByName("127.0.0.1"))) {
        for (int i = 0; i < 10; i++) {
          Thread responder =
              new Thread(
                  () -> {
                    try (Socket s = dummy.accept()) {
                      s.getOutputStream().write("NOT-TLS".getBytes());
                    } catch (Exception ignored) {
                    }
                  });
          responder.setDaemon(true);
          responder.start();
          try (Socket raw = new Socket("127.0.0.1", dummy.getLocalPort())) {
            node.tls.new Session(raw, validId).close();
            throw new AssertionError("expected TLS handshake failure");
          } catch (Exception expected) {
          }
        }
      }
      Thread.sleep(100);
      int afterThreads = Thread.activeCount();
      check(
          afterThreads <= beforeThreads + 2,
          "thread leak detected across failed handshakes: before="
              + beforeThreads
              + " after="
              + afterThreads);
    } finally {
      node.destroy();
    }
    System.out.println("NearbyBehaviorTest passed");
  }
}
