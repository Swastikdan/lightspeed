package local.lightspeed;

import java.io.*;
import java.net.*;
import java.security.*;
import javax.net.ssl.*;

class Fixture {
  public static void main(String[] args) throws Exception {
    KeyStore ks = KeyStore.getInstance("PKCS12");
    ks.load(new FileInputStream(args[0]), "fixture".toCharArray());
    KeyManagerFactory km = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());
    km.init(ks, "fixture".toCharArray());
    SSLContext ctx = SSLContext.getInstance("TLS");
    ctx.init(km.getKeyManagers(), null, null);
    Server s =
        new Server(
            ctx,
            InetAddress.getByName("127.0.0.1"),
            new File(args[1]),
            "Android fixture",
            "Ferry-Link-12345678-1234-1234-1234-123456789abc.txt",
            new Server.Listener() {
              public boolean approve(String token) {
                System.out.println("APPROVAL");
                return token.equals("a".repeat(64));
              }

              public boolean isTrusted(String hash) {
                try {
                  return !new File(args[1], "revoked").exists()
                      && hash.equals(Server.hashToken("b".repeat(64)));
                } catch (Exception e) {
                  throw new IllegalStateException(e);
                }
              }

              public void changed(File f) {}

              public void completed(String name, boolean sent, long bytes) {
                System.out.println("COMPLETED " + (sent ? "sent" : "received") + " " + bytes);
              }

              public void progress(String phase, long usb, long wifi, int available) {
                if (phase.equals("done") && usb > 0 && wifi > 0 && available == 2)
                  System.out.println("BOTH " + (usb + wifi));
              }

              public void receivedClip(String text, boolean automatic) {
                if (automatic) {
                  System.out.println("AUTO " + Server.utf(text).length);
                  return;
                }
                System.out.println("CLIP " + text);
              }
            });
    Server.enqueueClip("https://example.com/from-phone");
    String pin =
        Server.hex(
                MessageDigest.getInstance("SHA-256").digest(ks.getCertificate("test").getEncoded()))
            .toUpperCase();
    System.out.println(pin);
    System.out.println(Server.approvalCode(pin, "a".repeat(64)));
    System.out.flush();
    s.serve();
  }
}
