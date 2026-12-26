package local.lightspeed;

import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.security.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import javax.net.ssl.*;

/**
 * End-to-end behavioral tests exercising Server over real loopback TLS sockets. Verifies security
 * invariants, protocol error handling, read-only enforcement, protected-path blocking,
 * rate-limiting bounds, and clean shutdown semantics.
 */
public final class ServerBehaviorTest {
  private static final String TRUSTED_TOKEN = "b".repeat(64);
  private static final String ONCE_TOKEN = "a".repeat(64);
  private static final String UNTRUSTED_TOKEN = "c".repeat(64);

  private static void check(boolean condition, String message) {
    if (!condition) throw new AssertionError(message);
  }

  private static String b64(String text) {
    return Base64.getEncoder().encodeToString(text.getBytes(StandardCharsets.UTF_8));
  }

  private static byte[] sha256(byte[] data) throws Exception {
    return MessageDigest.getInstance("SHA-256").digest(data);
  }

  private static SSLContext createTestContext(Path dir) throws Exception {
    Path ksPath = dir.resolve("test.p12");
    Process p =
        new ProcessBuilder(
                "keytool",
                "-genkeypair",
                "-alias",
                "test",
                "-keyalg",
                "EC",
                "-groupname",
                "secp256r1",
                "-validity",
                "1",
                "-storetype",
                "PKCS12",
                "-storepass",
                "fixture",
                "-keypass",
                "fixture",
                "-keystore",
                ksPath.toString(),
                "-dname",
                "CN=LightspeedTest")
            .redirectErrorStream(true)
            .start();
    if (!p.waitFor(20, TimeUnit.SECONDS) || p.exitValue() != 0) {
      throw new IllegalStateException("keytool failed");
    }
    KeyStore ks = KeyStore.getInstance("PKCS12");
    try (InputStream in = Files.newInputStream(ksPath)) {
      ks.load(in, "fixture".toCharArray());
    }
    KeyManagerFactory km = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());
    km.init(ks, "fixture".toCharArray());
    SSLContext ctx = SSLContext.getInstance("TLS");
    ctx.init(km.getKeyManagers(), null, null);
    return ctx;
  }

  private static SSLContext trustAllClientContext() throws Exception {
    TrustManager[] tm =
        new TrustManager[] {
          new X509TrustManager() {
            public java.security.cert.X509Certificate[] getAcceptedIssuers() {
              return new java.security.cert.X509Certificate[0];
            }

            public void checkClientTrusted(
                java.security.cert.X509Certificate[] chain, String authType) {}

            public void checkServerTrusted(
                java.security.cert.X509Certificate[] chain, String authType) {}
          }
        };
    SSLContext ctx = SSLContext.getInstance("TLS");
    ctx.init(null, tm, null);
    return ctx;
  }

  private static final class Response {
    final boolean ok;
    final byte[] body;
    final String error;

    Response(boolean ok, byte[] body, String error) {
      this.ok = ok;
      this.body = body;
      this.error = error;
    }

    String text() {
      return new String(body, StandardCharsets.UTF_8);
    }
  }

  private static final class Client implements Closeable {
    final SSLSocket socket;
    final DataInputStream in;
    final DataOutputStream out;

    Client(SSLContext ctx, int port) throws Exception {
      socket = (SSLSocket) ctx.getSocketFactory().createSocket("127.0.0.1", port);
      socket.setSoTimeout(5000);
      socket.startHandshake();
      in = new DataInputStream(new BufferedInputStream(socket.getInputStream()));
      out = new DataOutputStream(new BufferedOutputStream(socket.getOutputStream()));
    }

    Response send(
        String op,
        String token,
        String pathB64,
        String metaB64,
        long pos,
        int count,
        byte[] payload)
        throws IOException {
      String header =
          op + "\n" + token + "\n" + pathB64 + "\n" + metaB64 + "\n" + pos + "\n" + count;
      byte[] headerBytes = header.getBytes(StandardCharsets.UTF_8);
      out.writeInt(headerBytes.length);
      out.write(headerBytes);
      if (payload != null && payload.length > 0) out.write(payload);
      out.flush();
      int len = in.readInt();
      if (len < 0) {
        byte[] err = new byte[-len];
        in.readFully(err);
        return new Response(false, new byte[0], new String(err, StandardCharsets.UTF_8));
      }
      byte[] data = new byte[len];
      in.readFully(data);
      return new Response(true, data, null);
    }

    Response readRawError() throws IOException {
      int len = in.readInt();
      if (len < 0) {
        byte[] err = new byte[-len];
        in.readFully(err);
        return new Response(false, new byte[0], new String(err, StandardCharsets.UTF_8));
      }
      byte[] data = new byte[len];
      in.readFully(data);
      return new Response(true, data, null);
    }

    public void close() throws IOException {
      socket.close();
    }
  }

  private static byte[] buildBatchFileEntry(String path, byte[] data, byte[] checksum)
      throws IOException {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    DataOutputStream d = new DataOutputStream(out);
    byte[] pathBytes = path.getBytes(StandardCharsets.UTF_8);
    d.writeShort(pathBytes.length);
    d.write(pathBytes);
    d.writeInt(data.length);
    d.write(checksum);
    d.write(data);
    return out.toByteArray();
  }

  private static byte[] buildFetchEntry(String path, int size) throws IOException {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    DataOutputStream d = new DataOutputStream(out);
    byte[] pathBytes = path.getBytes(StandardCharsets.UTF_8);
    d.writeShort(pathBytes.length);
    d.write(pathBytes);
    d.writeInt(size);
    return out.toByteArray();
  }

  public static void main(String[] args) throws Exception {
    Path temp = Files.createTempDirectory("lightspeed-server-test-");
    Path root = Files.createDirectories(temp.resolve("storage"));
    Path download = Files.createDirectories(root.resolve("Download"));
    Path androidData = Files.createDirectories(root.resolve("Android/data/com.example"));
    Path outside = Files.createDirectories(temp.resolve("outside"));
    Path secret = Files.writeString(outside.resolve("secret.txt"), "do-not-leak");
    Files.createDirectories(root.resolve("docs"));
    byte[] sampleData = "hello lightspeed behavior test".getBytes(StandardCharsets.UTF_8);
    Files.write(root.resolve("docs/hello.txt"), sampleData);
    String markerName = "Lightspeed-Link-12345678-1234-1234-1234-123456789abc.txt";
    Files.writeString(download.resolve(markerName), "LIGHTSPEED2");
    Files.writeString(androidData.resolve("private.txt"), "protected");
    Path symlink = root.resolve("docs/escape");
    Files.createSymbolicLink(symlink, secret);

    AtomicBoolean readOnly = new AtomicBoolean(false);
    AtomicBoolean trustedEnabled = new AtomicBoolean(true);
    AtomicReference<String> lastHost = new AtomicReference<>();
    AtomicInteger completedCount = new AtomicInteger();

    SSLContext serverCtx = createTestContext(temp);
    SSLContext clientCtx = trustAllClientContext();
    String trustedHash = Server.hashToken(TRUSTED_TOKEN);
    String model = "TestPhone";

    Server server =
        new Server(
            serverCtx,
            InetAddress.getByName("127.0.0.1"),
            root.toFile(),
            model,
            markerName,
            new Server.Listener() {
              public boolean approve(String token) {
                return ONCE_TOKEN.equals(token);
              }

              public boolean approveHost(String token, String hostName) {
                lastHost.set(hostName);
                return ONCE_TOKEN.equals(token);
              }

              public boolean isTrusted(String hash) {
                return trustedEnabled.get() && trustedHash.equals(hash);
              }

              public boolean readOnly() {
                return readOnly.get();
              }

              public void changed(File f) {}

              public void completed(String name, boolean sent, long bytes) {
                completedCount.incrementAndGet();
              }
            });

    int port = server.server.getLocalPort();
    Thread loop = new Thread(server::serve, "test-server");
    loop.setDaemon(true);
    loop.start();

    try {
      // 1. Pairing strips control characters from host name.
      try (Client c = new Client(clientCtx, port)) {
        Response r =
            c.send("pair", ONCE_TOKEN, b64(""), b64("host:My\u0007Mac\n\rBook"), 0, 0, null);
        check(
            r.ok && r.text().startsWith(model + "\n" + markerName + "\nonce"),
            "pair failed: " + r.error);
        check("MyMacBook".equals(lastHost.get()), "control chars not stripped: " + lastHost.get());
      }

      // 2. Hostile host sanitization & short/null handling.
      check("Unknown Mac".equals(Server.sanitizeHost(null)), "null host");
      check("Unknown Mac".equals(Server.sanitizeHost("\u0000\u001b\n")), "control-only host");
      check(Server.sanitizeHost("a".repeat(200)).length() == 48, "host must clamp to 48 chars");

      // 3. Trusted resume succeeds; marker is hidden from directory listing and symlinks skipped.
      try (Client c = new Client(clientCtx, port)) {
        Response r = c.send("resume", TRUSTED_TOKEN, b64(""), "", 0, 0, null);
        check(r.ok && r.text().endsWith("\ntrusted"), "resume failed: " + r.error);
        Response list = c.send("list", TRUSTED_TOKEN, b64("Download"), "", 0, 0, null);
        check(list.ok && !list.text().contains(b64(markerName)), "marker leaked in list");
        Response docs = c.send("list", TRUSTED_TOKEN, b64("docs"), "", 0, 0, null);
        check(docs.ok && docs.text().contains(b64("hello.txt")), "missing hello.txt in list");
        check(!docs.text().contains(b64("escape")), "symlink leaked in list");
      }

      // 4. Path traversal and symlink escape attempts are all blocked.
      for (String badPath :
          new String[] {
            "../outside/secret.txt",
            "docs/../../outside/secret.txt",
            "/etc/passwd",
            "docs/escape",
            "docs/a\0b"
          }) {
        try (Client c = new Client(clientCtx, port)) {
          Response r = c.send("read", TRUSTED_TOKEN, b64(badPath), "", 0, 10, null);
          check(!r.ok, "accepted unsafe path: " + badPath);
        }
      }

      // 5. Protected control paths and their ancestor directories cannot be modified or deleted.
      for (String protectedPath :
          new String[] {
            "Download/" + markerName,
            "Download/Lightspeed-USB-" + "0".repeat(64) + ".txt",
            "Android/data/com.example/private.txt",
            "Android/data",
            "Android/obb",
            "Android",
            "Download"
          }) {
        try (Client c = new Client(clientCtx, port)) {
          Response r = c.send("remove", TRUSTED_TOKEN, b64(protectedPath), "", 0, 0, null);
          check(!r.ok, "allowed removing protected path: " + protectedPath);
        }
      }
      check(Files.exists(download.resolve(markerName)), "marker was deleted");
      check(Files.exists(androidData.resolve("private.txt")), "android/data file was deleted");

      // 6. Read-only mode blocks mutations while permitting reads.
      readOnly.set(true);
      try (Client c = new Client(clientCtx, port)) {
        Response r = c.send("list", TRUSTED_TOKEN, b64("docs"), "", 0, 0, null);
        check(r.ok, "read-only blocked list");
        Response h = c.send("hash", TRUSTED_TOKEN, b64("docs/hello.txt"), "", 0, 0, null);
        check(h.ok && h.text().equals(Server.hex(sha256(sampleData))), "read-only hash mismatch");
      }
      for (String writeOp : new String[] {"mkdir", "create", "write", "move", "remove", "batch1"}) {
        try (Client c = new Client(clientCtx, port)) {
          Response r = c.send(writeOp, TRUSTED_TOKEN, b64("docs/ro-test"), "", 0, 0, null);
          check(
              !r.ok && r.error.contains("Read-only"),
              "read-only allowed " + writeOp + ": " + r.error);
        }
      }
      readOnly.set(false);

      // 7. batch1 verifies SHA-256 and cleans up temp file on checksum mismatch; succeeds on valid
      // data.
      byte[] badSum = new byte[32];
      byte[] corruptBatch = buildBatchFileEntry("docs/bad.bin", sampleData, badSum);
      try (Client c = new Client(clientCtx, port)) {
        Response r =
            c.send("batch1", TRUSTED_TOKEN, b64(""), "", 0, corruptBatch.length, corruptBatch);
        check(!r.ok && r.error.contains("Checksum"), "accepted corrupt batch: " + r.error);
      }
      check(!Files.exists(root.resolve("docs/bad.bin")), "corrupt file published");
      try (DirectoryStream<Path> parts =
          Files.newDirectoryStream(root.resolve("docs"), "Lightspeed-*.part")) {
        check(!parts.iterator().hasNext(), "leaked .part file after checksum mismatch");
      }

      byte[] validBatch = buildBatchFileEntry("docs/good.bin", sampleData, sha256(sampleData));
      try (Client c = new Client(clientCtx, port)) {
        Response r = c.send("batch1", TRUSTED_TOKEN, b64(""), "", 0, validBatch.length, validBatch);
        check(r.ok, "valid batch failed: " + r.error);
      }
      check(
          Arrays.equals(Files.readAllBytes(root.resolve("docs/good.bin")), sampleData),
          "good.bin mismatch");
      check(completedCount.get() >= 1, "completion listener not invoked");

      // 8. fetch1 returns exact checksum + bytes; write rejects non-.part target names.
      byte[] fetchReq = buildFetchEntry("docs/good.bin", sampleData.length);
      try (Client c = new Client(clientCtx, port)) {
        Response r = c.send("fetch1", TRUSTED_TOKEN, b64(""), "", 0, fetchReq.length, fetchReq);
        check(r.ok && r.body.length == 32 + sampleData.length, "fetch1 wrong length");
        check(
            Arrays.equals(Arrays.copyOfRange(r.body, 0, 32), sha256(sampleData))
                && Arrays.equals(Arrays.copyOfRange(r.body, 32, r.body.length), sampleData),
            "fetch1 bytes/hash mismatch");
      }
      try (Client c = new Client(clientCtx, port)) {
        Response r =
            c.send("write", TRUSTED_TOKEN, b64("docs/good.bin"), "", 0, 4, new byte[] {1, 2, 3, 4});
        check(!r.ok, "write allowed modifying non-.part file");
      }

      // 9. Malformed progress metadata and negative bounds do not crash the server.
      try (Client c = new Client(clientCtx, port)) {
        Response r =
            c.send(
                "status", TRUSTED_TOKEN, b64(""), b64("send,notanumber,0,1,bad,bad"), 0, 0, null);
        check(r.ok, "malformed progress metadata broke status");
      }
      try (Client c = new Client(clientCtx, port)) {
        Response r = c.send("read", TRUSTED_TOKEN, b64("docs/good.bin"), "", -1, 10, null);
        check(!r.ok, "accepted negative pos");
      }

      // 10. Revoking trust + revokeSessions cuts access immediately.
      trustedEnabled.set(false);
      server.revokeSessions();
      try (Client c = new Client(clientCtx, port)) {
        Response r = c.send("resume", TRUSTED_TOKEN, b64(""), "", 0, 0, null);
        check(!r.ok, "revoked token still accepted");
      }
      trustedEnabled.set(true);

      // 11. Three failed approvals trigger rate limiting for the client IP.
      for (int i = 0; i < Server.MAX_FAILED_ATTEMPTS; i++) {
        try (Client c = new Client(clientCtx, port)) {
          Response r = c.send("pair", UNTRUSTED_TOKEN, b64(""), b64("host:Attacker"), 0, 0, null);
          check(!r.ok, "untrusted token unexpectedly approved");
        }
      }
      boolean blocked = false;
      try (Client c = new Client(clientCtx, port)) {
        c.send("resume", TRUSTED_TOKEN, b64(""), "", 0, 0, null);
      } catch (IOException expected) {
        blocked = true;
      }
      check(blocked, "IP was not rate-limited after repeated failures");

      // Clear rate limit for clean stop test.
      server.rateLimits.clear();

      // 12. closeByUser notifies idle connected client with STOPPED_MESSAGE.
      try (Client idleClient = new Client(clientCtx, port)) {
        Response ok = idleClient.send("status", TRUSTED_TOKEN, b64(""), "", 0, 0, null);
        check(ok.ok, "idle client setup failed");
        new Thread(server::closeByUser, "stop-server").start();
        Response stopped = idleClient.readRawError();
        check(
            !stopped.ok && Server.STOPPED_MESSAGE.equals(stopped.error),
            "expected STOPPED_SHARING notification, got: " + stopped.error);
      }

      check(server.rateLimits.isEmpty(), "close() should clear rateLimits map");
      System.out.println("ServerBehaviorTest passed");
    } finally {
      server.close();
      try (java.util.stream.Stream<Path> walk = Files.walk(temp)) {
        walk.sorted(Comparator.reverseOrder()).forEach(p -> p.toFile().delete());
      }
    }
  }
}
