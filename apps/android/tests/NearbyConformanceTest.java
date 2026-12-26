package local.lightspeed;

import static java.nio.charset.StandardCharsets.UTF_8;
import static local.lightspeed.NearbyFiles.*;

import java.net.InetAddress;
import java.nio.file.Files;
import java.nio.file.Paths;
import org.json.JSONArray;
import org.json.JSONObject;

/**
 * Validates Android's Nearby implementation against the shared conformance vectors in
 * apps/nearby/conformance/vectors.json so validation and receipt rules cannot drift across OSes.
 */
public final class NearbyConformanceTest {
  private static void check(boolean condition, String message) {
    if (!condition) throw new AssertionError(message);
  }

  public static void main(String[] args) throws Exception {
    String raw = new String(Files.readAllBytes(Paths.get(args[0])), UTF_8);
    JSONObject vectors = new JSONObject(raw);
    check(vectors.getInt("version") == 1, "unexpected vectors version");

    JSONArray ids = vectors.getJSONArray("ids");
    for (int i = 0; i < ids.length(); i++) {
      JSONObject tc = ids.getJSONObject(i);
      String value = tc.getString("value");
      boolean expected = tc.getBoolean("valid");
      check(
          ID.matcher(value).matches() == expected,
          "id mismatch for " + value + " expected=" + expected);
    }

    JSONArray ips = vectors.getJSONArray("localIPs");
    for (int i = 0; i < ips.length(); i++) {
      JSONObject tc = ips.getJSONObject(i);
      String ip = tc.getString("ip");
      boolean expected = tc.getBoolean("allowed");
      boolean actual = false;
      if (ip.matches("[0-9]{1,3}(\\.[0-9]{1,3}){3}") || ip.equals("::1")) {
        try {
          actual = Nearby.local(InetAddress.getByName(ip));
        } catch (Exception ignored) {
          actual = false;
        }
      }
      check(actual == expected, "localIP mismatch for " + ip + " expected=" + expected);
    }

    JSONArray offers = vectors.getJSONArray("offers");
    for (int i = 0; i < offers.length(); i++) {
      JSONObject tc = offers.getJSONObject(i);
      String name = tc.getString("name");
      boolean expected = tc.getBoolean("valid");
      JSONObject offer = tc.getJSONObject("offer");
      if (expected) {
        long total = validate(offer);
        long wantTotal = tc.getLong("total");
        check(
            total == wantTotal,
            "offer total mismatch for " + name + ": got=" + total + " want=" + wantTotal);
      } else {
        boolean rejected = false;
        try {
          validate(offer);
        } catch (Hold expectedErr) {
          rejected = true;
        }
        check(rejected, "accepted invalid offer: " + name);
      }
    }

    JSONArray receipts = vectors.getJSONArray("receipts");
    for (int i = 0; i < receipts.length(); i++) {
      JSONObject tc = receipts.getJSONObject(i);
      String name = tc.getString("name");
      String actual = receipt(tc.getString("sender"), tc.getJSONObject("offer"));
      String want = tc.getString("expected");
      check(
          want.equals(actual),
          "receipt mismatch for " + name + ": got=" + actual + " want=" + want);
    }

    System.out.println("NearbyConformanceTest passed");
  }
}
