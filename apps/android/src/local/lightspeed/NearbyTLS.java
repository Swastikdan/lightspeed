package local.lightspeed;

import static local.lightspeed.NearbyFiles.*;

import java.io.*;
import java.net.*;
import java.nio.*;
import java.nio.file.*;
import java.security.*;
import java.security.cert.CertificateException;
import java.security.cert.CertificateFactory;
import java.security.cert.X509Certificate;
import java.security.interfaces.ECPrivateKey;
import java.security.spec.*;
import java.util.*;
import javax.net.ssl.*;
import org.json.*;

final class NearbyTLS {
  static String approvalCode(int value) {
    return String.format(Locale.ROOT, "%06d", Integer.toUnsignedLong(value) % 1000000);
  }

  final String id;
  final X509Certificate certificate;
  final PrivateKey key;

  interface Exporter {
    byte[] export(SSLSocket socket) throws IOException;
  }

  final Exporter exporter;
  static final String LABEL = "lightspeed-nearby-1";

  // SEC1 is the on-disk format shared with the Android 11 helper. Wrap it in
  // PKCS#8 for KeyFactory. Use JCA for all key generation and signing.
  static byte[] join(byte[]... values) throws IOException {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    for (byte[] bytes : values) out.write(bytes);
    return out.toByteArray();
  }

  static byte[] der(int tag, byte[]... values) throws IOException {
    byte[] data = join(values);
    int n = data.length;
    byte[] size =
        n < 128
            ? new byte[] {(byte) n}
            : n < 256
                ? new byte[] {(byte) 129, (byte) n}
                : new byte[] {(byte) 130, (byte) (n >>> 8), (byte) n};
    return join(new byte[] {(byte) tag}, size, data);
  }

  static final byte[] CURVE = {6, 8, 42, (byte) 134, 72, (byte) 206, 61, 3, 1, 7};
  static final byte[] ONE = {2, 1, 1};

  static JSONObject create() throws Exception {
    KeyPairGenerator gen = KeyPairGenerator.getInstance("EC");
    gen.initialize(new ECGenParameterSpec("secp256r1"));
    KeyPair pair = gen.generateKeyPair();
    byte[] scalar = ((ECPrivateKey) pair.getPrivate()).getS().toByteArray();
    byte[] secret = new byte[32];
    int size = Math.min(32, scalar.length);
    System.arraycopy(scalar, scalar.length - size, secret, 32 - size, size);
    byte[] sec1 = der(48, ONE, der(4, secret), der(160, CURVE));
    byte[] algorithm = der(48, new byte[] {6, 8, 42, (byte) 134, 72, (byte) 206, 61, 4, 3, 2});
    byte[] name = new javax.security.auth.x500.X500Principal("CN=Lightspeed").getEncoded();
    byte[] validity =
        der(
            48,
            der(23, "200101000000Z".getBytes(java.nio.charset.StandardCharsets.US_ASCII)),
            der(24, "21200101000000Z".getBytes(java.nio.charset.StandardCharsets.US_ASCII)));
    byte[] tbs = der(48, ONE, algorithm, name, validity, name, pair.getPublic().getEncoded());
    Signature signature = Signature.getInstance("SHA256withECDSA");
    signature.initSign(pair.getPrivate());
    signature.update(tbs);
    byte[] cert = der(48, tbs, algorithm, der(3, new byte[] {0}, signature.sign()));
    return object(
        "Key",
        Base64.getEncoder().encodeToString(sec1),
        "Cert",
        Base64.getEncoder().encodeToString(cert));
  }

  NearbyTLS(Path dir, Exporter exporter) throws Exception {
    this.exporter = exporter;
    Path path = dir.resolve("identity.json");
    boolean fresh = Files.notExists(path);
    JSONObject identity = fresh ? create() : read(path);
    byte[] encoded = Base64.getDecoder().decode(identity.getString("Cert"));
    id = digest(encoded);
    certificate =
        (X509Certificate)
            CertificateFactory.getInstance("X.509")
                .generateCertificate(new ByteArrayInputStream(encoded));
    byte[] ec = der(48, new byte[] {6, 7, 42, (byte) 134, 72, (byte) 206, 61, 2, 1}, CURVE);
    byte[] pkcs8 =
        der(
            48,
            new byte[] {2, 1, 0},
            ec,
            der(4, Base64.getDecoder().decode(identity.getString("Key"))));
    key = KeyFactory.getInstance("EC").generatePrivate(new PKCS8EncodedKeySpec(pkcs8));
    if (fresh) store(path, identity);
  }

  private static final java.util.concurrent.ScheduledExecutorService WATCHDOG =
      java.util.concurrent.Executors.newSingleThreadScheduledExecutor(
          runnable -> {
            Thread t = new Thread(runnable, "Nearby write timeout");
            t.setDaemon(true);
            return t;
          });

  final class Session implements Closeable {
    final SSLSocket socket;
    final String peer, code;
    final DataInputStream in;
    final DataOutputStream out;
    private final java.util.concurrent.ScheduledFuture<?> watchdog;
    private volatile long writingSince;

    // SO_TIMEOUT only covers reads. Close a stalled write so the queue can reconnect.
    void send(byte[] data, int length) throws IOException {
      writingSince = System.nanoTime();
      try {
        out.write(data, 0, length);
      } finally {
        writingSince = 0;
      }
    }

    Session(Socket raw, String pin) throws Exception {
      boolean client = pin != null;
      // A new context per connection prevents session reuse across pairings.
      SSLContext context = SSLContext.getInstance("TLS");
      X509KeyManager keys =
          new X509KeyManager() {
            public String[] getClientAliases(String t, Principal[] issuers) {
              return "EC".equals(t) ? new String[] {"nearby"} : null;
            }

            public String[] getServerAliases(String t, Principal[] issuers) {
              return getClientAliases(t, issuers);
            }

            public String chooseClientAlias(String[] types, Principal[] issuers, Socket s) {
              return Arrays.asList(types).contains("EC") ? "nearby" : null;
            }

            public String chooseServerAlias(String type, Principal[] issuers, Socket s) {
              return "EC".equals(type) ? "nearby" : null;
            }

            public X509Certificate[] getCertificateChain(String alias) {
              return new X509Certificate[] {certificate};
            }

            public PrivateKey getPrivateKey(String alias) {
              return key;
            }
          };
      X509TrustManager trust =
          new X509TrustManager() {
            public X509Certificate[] getAcceptedIssuers() {
              return new X509Certificate[0];
            }

            // An inbound certificate only identifies a peer. Pairing and approval
            // happen before any paths or file contents are accepted.
            public void checkClientTrusted(X509Certificate[] chain, String auth)
                throws CertificateException {
              if (client || chain.length != 1)
                throw new CertificateException("Expected one client certificate");
            }

            public void checkServerTrusted(X509Certificate[] chain, String auth)
                throws CertificateException {
              try {
                if (!client || chain.length != 1 || !digest(chain[0].getEncoded()).equals(pin))
                  throw new CertificateException("Device identity changed");
              } catch (GeneralSecurityException e) {
                throw new CertificateException(e);
              }
            }
          };
      context.init(new KeyManager[] {keys}, new TrustManager[] {trust}, null);
      raw.setTcpNoDelay(true);
      SSLSocket created =
          (SSLSocket)
              context
                  .getSocketFactory()
                  .createSocket(raw, raw.getInetAddress().getHostAddress(), raw.getPort(), true);
      try {
        created.setUseClientMode(client);
        created.setEnabledProtocols(new String[] {"TLSv1.3"});
        if (!client) created.setNeedClientAuth(true);
        created.setSoTimeout(12000);
        created.startHandshake();
        peer = digest(created.getSession().getPeerCertificates()[0].getEncoded());
        require(!client || peer.equals(pin), "Device identity changed");
        byte[] material = exporter.export(created);
        require(material != null && material.length == 4, "Could not verify pairing");
        code = approvalCode(ByteBuffer.wrap(material).getInt());
        created.setSoTimeout(180000);
        in = new DataInputStream(created.getInputStream());
        out = new DataOutputStream(created.getOutputStream());
        socket = created;
        watchdog =
            WATCHDOG.scheduleWithFixedDelay(
                () -> {
                  long start = writingSince;
                  if (start != 0 && System.nanoTime() - start > 90000000000L) Nearby.close(raw);
                },
                5,
                5,
                java.util.concurrent.TimeUnit.SECONDS);
      } catch (Exception e) {
        Nearby.close(created);
        throw e;
      }
    }

    public void close() throws IOException {
      watchdog.cancel(false);
      socket.close();
    }

    void write(JSONObject json) throws Exception {
      byte[] frame = frame(json);
      send(frame, frame.length);
    }

    byte[] frame(JSONObject json) throws Exception {
      byte[] data = json.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8);
      require(data.length <= 16 << 20, "Selection metadata exceeds 16 MiB");
      return ByteBuffer.allocate(4 + data.length).putInt(data.length).put(data).array();
    }

    JSONObject read(int max) throws Exception {
      int n = in.readInt();
      require(n > 0 && n <= max, "Invalid response size");
      byte[] bytes = new byte[n];
      in.readFully(bytes);
      return new JSONObject(new String(bytes, java.nio.charset.StandardCharsets.UTF_8));
    }

    void reply(String state) throws Exception {
      // Swift decodes all three fields even for acknowledgements.
      write(object("State", state, "Offset", 0, "Hash", ""));
    }

    JSONObject response() throws Exception {
      JSONObject response = read(4096);
      switch (response.getString("State")) {
        case "readonly":
          throw new Hold("Receiver is in read-only mode");
        case "deny":
          throw new Hold("Declined. Retry when both devices are ready.");
        case "error":
          throw new Hold("Receiver could not save files. Check permissions and free space.");
        default:
          return response;
      }
    }
  }
}
