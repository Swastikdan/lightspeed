package local.ferry;

import android.app.*;
import android.content.*;
import android.content.res.ColorStateList;
import android.graphics.*;
import android.graphics.drawable.*;
import android.media.MediaScannerConnection;
import android.net.*;
import android.net.wifi.WifiManager;
import android.os.*;
import android.provider.Settings;
import android.security.keystore.*;
import android.text.TextUtils;
import android.view.*;
import android.widget.*;
import java.io.*;
import java.net.*;
import java.security.*;
import java.security.spec.ECGenParameterSpec;
import java.util.*;
import java.util.concurrent.*;
import javax.net.ssl.*;
import org.json.*;

public class Main extends Activity implements Server.Listener {
  static final int BG = 0xFFF2F5FA;
  static final int INK = 0xFF0E1F38;
  static final int MUTED = 0xFF536982;
  static final int SUBTLE = 0xFF7B8FA6;
  static final int BORDER = 0xFFE2E8F2;
  static final int BLUE = 0xFF0B5BF0;
  static final int CYAN = 0xFF14B8E8;
  static final int GREEN = 0xFF149E5A;
  static final int AMBER = 0xFFC47A00;
  static final int RED = 0xFFC6283B;

  volatile String fingerprint;
  volatile Server server;
  volatile File marker;
  volatile int generation;
  WifiManager.WifiLock wifiLock;

  TextView badgeText, status, details, ipChip, links, usbStat, wifiStat;
  View badgeDot, linkCard, usbBar, wifiBar;
  LinearLayout badgeWrap, records;
  Button toggle, clear, more;
  String version;
  JSONArray entries;
  boolean expanded;

  int dp(int n) {
    return Math.round(n * getResources().getDisplayMetrics().density);
  }

  GradientDrawable rounded(int fill, int radiusDp, int strokeColor, int strokePx) {
    GradientDrawable d = new GradientDrawable();
    d.setColor(fill);
    d.setCornerRadius(dp(radiusDp));
    if (strokePx > 0) d.setStroke(strokePx, strokeColor);
    return d;
  }

  TextView text(ViewGroup parent, String value, int sizeSp, int color, boolean bold) {
    TextView v = new TextView(this);
    v.setText(value);
    v.setTextSize(sizeSp);
    v.setTextColor(color);
    if (bold) v.setTypeface(Typeface.create("sans-serif-medium", Typeface.BOLD));
    parent.addView(v);
    return v;
  }

  LinearLayout card(LinearLayout parent, int topMarginDp) {
    LinearLayout panel = new LinearLayout(this);
    panel.setOrientation(LinearLayout.VERTICAL);
    panel.setPadding(dp(20), dp(20), dp(20), dp(20));
    panel.setBackground(rounded(Color.WHITE, 22, BORDER, Math.max(1, dp(1))));
    panel.setElevation(dp(2));
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
    lp.topMargin = dp(topMarginDp);
    parent.addView(panel, lp);
    return panel;
  }

  Button ghostButton(LinearLayout parent, String title, int color) {
    Button b = new Button(this, null, android.R.attr.borderlessButtonStyle);
    b.setText(title);
    b.setAllCaps(false);
    b.setTextSize(14);
    b.setTextColor(color);
    b.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
    b.setMinHeight(0);
    b.setMinimumHeight(0);
    b.setMinWidth(0);
    b.setMinimumWidth(0);
    b.setPadding(dp(10), dp(6), dp(10), dp(6));
    b.setBackground(new RippleDrawable(ColorStateList.valueOf(0x180B5BF0), rounded(Color.TRANSPARENT, 10, 0, 0), rounded(Color.WHITE, 10, 0, 0)));
    parent.addView(b);
    return b;
  }

  void setBadge(String label, int dotColor, int bgColor, int textColor) {
    badgeWrap.setBackground(rounded(bgColor, 99, 0, 0));
    badgeDot.setBackground(rounded(dotColor, 99, 0, 0));
    badgeText.setText(label);
    badgeText.setTextColor(textColor);
  }

  void stylePrimaryButton(boolean active) {
    if (active) {
      GradientDrawable bg = rounded(0xFFFDECEF, 15, 0xFFF4CBD2, Math.max(1, dp(1)));
      toggle.setBackground(new RippleDrawable(ColorStateList.valueOf(0x22C6283B), bg, null));
      toggle.setTextColor(RED);
    } else {
      GradientDrawable bg = new GradientDrawable(
          GradientDrawable.Orientation.TL_BR, new int[] {0xFF0B5BF0, 0xFF149EF5});
      bg.setCornerRadius(dp(15));
      toggle.setBackground(new RippleDrawable(ColorStateList.valueOf(0x33FFFFFF), bg, null));
      toggle.setTextColor(Color.WHITE);
    }
  }

  public void onCreate(Bundle b) {
    super.onCreate(b);
    try {
      version = getPackageManager().getPackageInfo(getPackageName(), 0).versionName;
    } catch (android.content.pm.PackageManager.NameNotFoundException e) {
      throw new IllegalStateException(e);
    }

    ScrollView scroll = new ScrollView(this);
    scroll.setBackgroundColor(BG);
    scroll.setFillViewport(true);
    scroll.setOnApplyWindowInsetsListener(
        (v, insets) -> {
          Insets edges =
              insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
          v.setPadding(edges.left, edges.top, edges.right, edges.bottom);
          return insets;
        });

    LinearLayout root = new LinearLayout(this);
    root.setOrientation(LinearLayout.VERTICAL);
    root.setPadding(dp(18), dp(18), dp(18), dp(28));
    scroll.addView(root);
    setContentView(scroll);

    Window window = getWindow();
    window.setStatusBarColor(BG);
    window.setNavigationBarColor(BG);
    WindowInsetsController controller = window.getInsetsController();
    if (controller != null) {
      controller.setSystemBarsAppearance(
          WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
              | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS,
          WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
              | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS);
    }

    // Header: App icon + brand name + version pill
    LinearLayout header = new LinearLayout(this);
    header.setGravity(Gravity.CENTER_VERTICAL);
    header.setPadding(dp(2), dp(2), dp(2), dp(4));
    root.addView(header, new LinearLayout.LayoutParams(-1, -2));

    ImageView logo = new ImageView(this);
    logo.setImageResource(R.mipmap.twinport);
    logo.setClipToOutline(true);
    logo.setOutlineProvider(
        new ViewOutlineProvider() {
          public void getOutline(View view, Outline outline) {
            outline.setRoundRect(0, 0, view.getWidth(), view.getHeight(), dp(11));
          }
        });
    LinearLayout.LayoutParams logoLp = new LinearLayout.LayoutParams(dp(40), dp(40));
    logoLp.rightMargin = dp(12);
    header.addView(logo, logoLp);

    LinearLayout brandStack = new LinearLayout(this);
    brandStack.setOrientation(LinearLayout.VERTICAL);
    header.addView(brandStack, new LinearLayout.LayoutParams(0, -2, 1));
    text(brandStack, "Twinport", 22, INK, true);
    TextView sub = text(brandStack, "Local USB + Wi-Fi transfer", 12, SUBTLE, false);
    sub.setPadding(0, dp(1), 0, 0);

    TextView pill = new TextView(this);
    pill.setText("v" + version);
    pill.setTextSize(12);
    pill.setTextColor(MUTED);
    pill.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
    pill.setPadding(dp(10), dp(4), dp(10), dp(4));
    pill.setBackground(rounded(0xFFE7ECF5, 99, 0, 0));
    header.addView(pill);

    // Main connection card
    LinearLayout panel = card(root, 16);

    badgeWrap = new LinearLayout(this);
    badgeWrap.setGravity(Gravity.CENTER_VERTICAL);
    badgeWrap.setPadding(dp(10), dp(5), dp(11), dp(5));
    badgeDot = new View(this);
    LinearLayout.LayoutParams dotLp = new LinearLayout.LayoutParams(dp(7), dp(7));
    dotLp.rightMargin = dp(7);
    badgeWrap.addView(badgeDot, dotLp);
    badgeText = new TextView(this);
    badgeText.setTextSize(12);
    badgeText.setTypeface(Typeface.create("sans-serif-medium", Typeface.BOLD));
    badgeWrap.addView(badgeText);
    panel.addView(badgeWrap, new LinearLayout.LayoutParams(-2, -2));

    status = text(panel, "", 24, INK, true);
    LinearLayout.LayoutParams stLp = new LinearLayout.LayoutParams(-1, -2);
    stLp.topMargin = dp(12);
    status.setLayoutParams(stLp);

    details = text(panel, "", 14, MUTED, false);
    details.setLineSpacing(dp(3), 1f);
    LinearLayout.LayoutParams detLp = new LinearLayout.LayoutParams(-1, -2);
    detLp.topMargin = dp(6);
    details.setLayoutParams(detLp);

    ipChip = new TextView(this);
    ipChip.setTextSize(14);
    ipChip.setTextColor(INK);
    ipChip.setTypeface(Typeface.MONOSPACE);
    ipChip.setTextIsSelectable(true);
    ipChip.setPadding(dp(12), dp(8), dp(12), dp(8));
    ipChip.setBackground(rounded(0xFFF3F6FC, 12, BORDER, Math.max(1, dp(1))));
    LinearLayout.LayoutParams ipLp = new LinearLayout.LayoutParams(-1, -2);
    ipLp.topMargin = dp(12);
    panel.addView(ipChip, ipLp);
    ipChip.setVisibility(View.GONE);

    // Live link activity sub-panel
    LinearLayout activityBox = new LinearLayout(this);
    activityBox.setOrientation(LinearLayout.VERTICAL);
    activityBox.setPadding(dp(14), dp(12), dp(14), dp(12));
    activityBox.setBackground(rounded(0xFFF4F7FD, 14, 0xFFDCE6F7, Math.max(1, dp(1))));
    LinearLayout.LayoutParams actLp = new LinearLayout.LayoutParams(-1, -2);
    actLp.topMargin = dp(14);
    panel.addView(activityBox, actLp);
    linkCard = activityBox;

    links = text(activityBox, "", 14, BLUE, true);

    // Proportional dual-link bar
    LinearLayout barTrack = new LinearLayout(this);
    barTrack.setOrientation(LinearLayout.HORIZONTAL);
    barTrack.setBackground(rounded(0xFFE0E8F5, 99, 0, 0));
    barTrack.setClipToOutline(true);
    barTrack.setOutlineProvider(
        new ViewOutlineProvider() {
          public void getOutline(View view, Outline outline) {
            outline.setRoundRect(0, 0, view.getWidth(), view.getHeight(), dp(99));
          }
        });
    LinearLayout.LayoutParams barLp = new LinearLayout.LayoutParams(-1, dp(7));
    barLp.topMargin = dp(9);
    activityBox.addView(barTrack, barLp);

    usbBar = new View(this);
    usbBar.setBackgroundColor(BLUE);
    barTrack.addView(usbBar, new LinearLayout.LayoutParams(0, -1, 1f));
    wifiBar = new View(this);
    wifiBar.setBackgroundColor(CYAN);
    barTrack.addView(wifiBar, new LinearLayout.LayoutParams(0, -1, 0f));

    LinearLayout statsRow = new LinearLayout(this);
    statsRow.setOrientation(LinearLayout.HORIZONTAL);
    LinearLayout.LayoutParams srLp = new LinearLayout.LayoutParams(-1, -2);
    srLp.topMargin = dp(8);
    activityBox.addView(statsRow, srLp);
    usbStat = text(statsRow, "USB  —", 12, MUTED, false);
    usbStat.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
    wifiStat = text(statsRow, "Wi-Fi  —", 12, MUTED, false);
    wifiStat.setGravity(Gravity.END);
    wifiStat.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
    linkCard.setVisibility(View.GONE);

    toggle = new Button(this);
    toggle.setAllCaps(false);
    toggle.setTextSize(16);
    toggle.setTypeface(Typeface.create("sans-serif-medium", Typeface.BOLD));
    LinearLayout.LayoutParams tgLp = new LinearLayout.LayoutParams(-1, dp(52));
    tgLp.topMargin = dp(18);
    panel.addView(toggle, tgLp);
    toggle.setOnClickListener(
        v -> {
          if (server != null) {
            stop();
            return;
          }
          if (!Environment.isExternalStorageManager()) {
            startActivity(
                new Intent(
                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                    Uri.parse("package:" + getPackageName())));
            return;
          }
          start();
        });

    TextView footnote =
        text(
            root,
            "USB File transfer pairs automatically. Only connect your own Mac — sharing grants access to read, change, and delete files.",
            12,
            SUBTLE,
            false);
    footnote.setLineSpacing(dp(2), 1f);
    footnote.setPadding(dp(6), dp(12), dp(6), 0);

    // Transfer history card
    LinearLayout history = card(root, 16);
    LinearLayout histHeader = new LinearLayout(this);
    histHeader.setGravity(Gravity.CENTER_VERTICAL);
    history.addView(histHeader, new LinearLayout.LayoutParams(-1, -2));
    text(histHeader, "Recent transfers", 17, INK, true)
        .setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
    clear = ghostButton(histHeader, "Clear", SUBTLE);
    clear.setOnClickListener(
        v ->
            new AlertDialog.Builder(this)
                .setTitle("Clear transfer history?")
                .setMessage("Your files stay untouched on both devices.")
                .setNegativeButton("Cancel", null)
                .setPositiveButton(
                    "Clear",
                    (dialog, which) -> {
                      entries = new JSONArray();
                      getPreferences(0).edit().remove("history").apply();
                      showHistory();
                    })
                .show());

    records = new LinearLayout(this);
    records.setOrientation(LinearLayout.VERTICAL);
    LinearLayout.LayoutParams recLp = new LinearLayout.LayoutParams(-1, -2);
    recLp.topMargin = dp(8);
    history.addView(records, recLp);

    more = ghostButton(history, "Show all", BLUE);
    LinearLayout.LayoutParams moreLp = new LinearLayout.LayoutParams(-2, -2);
    moreLp.topMargin = dp(6);
    moreLp.gravity = Gravity.CENTER_HORIZONTAL;
    more.setLayoutParams(moreLp);
    more.setOnClickListener(
        v -> {
          expanded = !expanded;
          showHistory();
        });

    try {
      entries = new JSONArray(getPreferences(0).getString("history", "[]"));
    } catch (JSONException e) {
      entries = new JSONArray();
    }
    showHistory();

    // Update row
    Button updates = ghostButton(root, "Check for updates", BLUE);
    LinearLayout.LayoutParams updLp = new LinearLayout.LayoutParams(-2, -2);
    updLp.topMargin = dp(14);
    updLp.gravity = Gravity.CENTER_HORIZONTAL;
    updates.setLayoutParams(updLp);
    updates.setOnClickListener(v -> checkUpdates(updates));
  }

  void checkUpdates(Button button) {
    button.setEnabled(false);
    button.setText("Checking GitHub…");
    new Thread(
            () -> {
              try {
                Updates update = Updates.latest(version);
                runOnUiThread(
                    () -> {
                      if (isDestroyed() || isFinishing()) return;
                      if (update == null) {
                        notice("Twinport is up to date.");
                        return;
                      }
                      new AlertDialog.Builder(this)
                          .setTitle("Twinport " + update.version + " is available")
                          .setMessage(
                              "Download Twinport.apk from GitHub to your Downloads folder. Open it to install.")
                          .setNegativeButton("Later", null)
                          .setPositiveButton(
                              "Download",
                              (d, i) -> {
                                try {
                                  update.download(this);
                                  notice("Downloading Twinport.apk to Downloads.");
                                } catch (Exception e) {
                                  notice("Couldn’t download. " + e.getMessage());
                                }
                              })
                          .show();
                    });
              } catch (Exception e) {
                runOnUiThread(() -> notice("Couldn’t check for updates. " + e.getMessage()));
              } finally {
                runOnUiThread(
                    () -> {
                      button.setEnabled(true);
                      button.setText("Check for updates");
                    });
              }
            })
        .start();
  }

  void notice(String text) {
    if (!isDestroyed() && !isFinishing()) Toast.makeText(this, text, Toast.LENGTH_LONG).show();
  }

  public void completed(String name, boolean sent, long bytes) {
    long time = System.currentTimeMillis();
    runOnUiThread(
        () -> {
          entries.put(new JSONArray().put(name).put(sent).put(bytes).put(time));
          if (entries.length() > 100) entries.remove(0);
          getPreferences(0).edit().putString("history", entries.toString()).apply();
          showHistory();
        });
  }

  void showHistory() {
    records.removeAllViews();
    int count = entries.length();
    clear.setVisibility(count == 0 ? View.GONE : View.VISIBLE);
    more.setVisibility(count > 5 ? View.VISIBLE : View.GONE);
    more.setText(expanded ? "Show less" : "Show all (" + count + ")");
    if (count == 0) {
      TextView empty =
          text(records, "Completed transfers will appear here.", 14, SUBTLE, false);
      empty.setPadding(0, dp(10), 0, dp(4));
      return;
    }
    java.text.DateFormat date =
        java.text.DateFormat.getDateTimeInstance(
            java.text.DateFormat.SHORT, java.text.DateFormat.SHORT);
    int start = Math.max(0, count - (expanded ? 100 : 5));
    for (int i = count - 1; i >= start; i--) {
      JSONArray item = entries.optJSONArray(i);
      if (item == null) continue;
      boolean sent = item.optBoolean(1);
      LinearLayout row = new LinearLayout(this);
      row.setGravity(Gravity.CENTER_VERTICAL);
      row.setPadding(0, dp(11), 0, dp(11));
      records.addView(row);

      TextView icon = new TextView(this);
      icon.setText(sent ? "↑" : "↓");
      icon.setTextSize(16);
      icon.setGravity(Gravity.CENTER);
      icon.setTypeface(Typeface.DEFAULT_BOLD);
      icon.setTextColor(sent ? GREEN : BLUE);
      icon.setBackground(rounded(sent ? 0xFFE9F8F0 : 0xFFEAF2FF, 99, 0, 0));
      LinearLayout.LayoutParams icLp = new LinearLayout.LayoutParams(dp(34), dp(34));
      icLp.rightMargin = dp(12);
      row.addView(icon, icLp);

      LinearLayout col = new LinearLayout(this);
      col.setOrientation(LinearLayout.VERTICAL);
      row.addView(col, new LinearLayout.LayoutParams(0, -2, 1f));

      TextView name = text(col, item.optString(0), 14, INK, true);
      name.setSingleLine();
      name.setEllipsize(TextUtils.TruncateAt.MIDDLE);
      TextView meta =
          text(
              col,
              (sent ? "Sent" : "Received")
                  + "  ·  "
                  + amount(item.optLong(2))
                  + "  ·  "
                  + date.format(new Date(item.optLong(3))),
              12,
              SUBTLE,
              false);
      meta.setPadding(0, dp(2), 0, 0);

      if (i > start) {
        View divider = new View(this);
        divider.setBackgroundColor(0xFFEEF2F8);
        records.addView(divider, new LinearLayout.LayoutParams(-1, Math.max(1, dp(1))));
      }
    }
  }

  public void onResume() {
    super.onResume();
    if (server == null) idle();
  }

  void idle() {
    linkCard.setVisibility(View.GONE);
    ipChip.setVisibility(View.GONE);
    boolean ready = Environment.isExternalStorageManager();
    toggle.setEnabled(true);
    stylePrimaryButton(false);
    toggle.setText(ready ? "Start sharing" : "Allow file access");
    if (ready) {
      setBadge("OFFLINE", SUBTLE, 0xFFECF0F6, MUTED);
      status.setText("Sharing is off");
      details.setText(
          "Connect both devices to the same Wi-Fi, then start sharing. Plug in a USB data cable to transfer over both links at once.");
    } else {
      setBadge("PERMISSION NEEDED", AMBER, 0xFFFFF4E2, AMBER);
      status.setText("File access required");
      details.setText(
          "Grant All files access so Twinport can copy files into shared storage, then return here.");
    }
  }

  InetAddress address() throws Exception {
    ConnectivityManager cm = getSystemService(ConnectivityManager.class);
    for (Network net : cm.getAllNetworks()) {
      NetworkCapabilities caps = cm.getNetworkCapabilities(net);
      LinkProperties props = cm.getLinkProperties(net);
      if (caps == null || props == null || !caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI))
        continue;
      for (LinkAddress a : props.getLinkAddresses())
        if (a.getAddress() instanceof Inet4Address && a.getAddress().isSiteLocalAddress())
          return a.getAddress();
    }
    throw new IOException("Connect to a private Wi-Fi network first.");
  }

  void start() {
    int gen = ++generation;
    toggle.setEnabled(false);
    setBadge("STARTING", BLUE, 0xFFEAF2FF, BLUE);
    status.setText("Starting…");
    new Thread(
            () -> {
              try {
                InetAddress ip = address();
                KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
                ks.load(null);
                if (!ks.containsAlias("ferry")) {
                  KeyPairGenerator g = KeyPairGenerator.getInstance("EC", "AndroidKeyStore");
                  g.initialize(
                      new KeyGenParameterSpec.Builder(
                              "ferry", KeyProperties.PURPOSE_SIGN | KeyProperties.PURPOSE_VERIFY)
                          .setAlgorithmParameterSpec(new ECGenParameterSpec("secp256r1"))
                          .setDigests(
                              KeyProperties.DIGEST_NONE,
                              KeyProperties.DIGEST_SHA256,
                              KeyProperties.DIGEST_SHA384,
                              KeyProperties.DIGEST_SHA512)
                          .build());
                  g.generateKeyPair();
                }
                String pin =
                    Server.hex(
                            MessageDigest.getInstance("SHA-256")
                                .digest(ks.getCertificate("ferry").getEncoded()))
                        .toUpperCase(Locale.US);
                fingerprint = pin;
                KeyManagerFactory km =
                    KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());
                km.init(ks, null);
                SSLContext tls = SSLContext.getInstance("TLS");
                tls.init(km.getKeyManagers(), null, null);
                File rootDir = Environment.getExternalStorageDirectory();
                File f = new File(rootDir, "Download/Ferry-Link-" + UUID.randomUUID() + ".txt");
                Server s = new Server(tls, ip, rootDir, Build.MODEL, f.getName(), this);
                try (FileOutputStream stream = new FileOutputStream(f)) {
                  stream.write(
                      Server.utf("FERRY2\n" + ip.getHostAddress() + "\n" + pin + "\n" + f.getName()));
                } catch (Exception e) {
                  s.close();
                  throw e;
                }
                changed(f);
                runOnUiThread(
                    () -> {
                      if (gen != generation) {
                        s.close();
                        f.delete();
                        return;
                      }
                      marker = f;
                      server = s;
                      try {
                        WifiManager wm = getApplicationContext().getSystemService(WifiManager.class);
                        if (wm != null) {
                          if (wifiLock == null) {
                            wifiLock =
                                wm.createWifiLock(
                                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "Twinport:Transfer");
                            wifiLock.setReferenceCounted(false);
                          }
                          if (!wifiLock.isHeld()) wifiLock.acquire();
                        }
                      } catch (Exception ignored) {
                      }
                      linkCard.setVisibility(View.VISIBLE);
                      ipChip.setVisibility(View.VISIBLE);
                      ipChip.setText("Wi-Fi  ·  " + ip.getHostAddress());
                      getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                      toggle.setEnabled(true);
                      stylePrimaryButton(true);
                      toggle.setText("Stop sharing");
                      setBadge("READY", GREEN, 0xFFE8F7EF, GREEN);
                      status.setText("Ready to pair");
                      details.setText(
                          "USB pairs automatically in File transfer mode. For Wi-Fi only, enter the address below on your Mac and compare the 4 digits.");
                      links.setText("Waiting for Mac");
                      usbStat.setText("USB  —");
                      wifiStat.setText("Wi-Fi  ready");
                      updateSplitBar(0, 1);
                    });
                s.serve();
              } catch (Exception e) {
                runOnUiThread(
                    () -> {
                      if (gen == generation) {
                        idle();
                        details.setText("Couldn’t start sharing. " + e.getMessage());
                      }
                    });
              }
            })
        .start();
  }

  public void pairedByCable() {
    runOnUiThread(
        () -> {
          if (server != null) {
            setBadge("USB + WI-FI", BLUE, 0xFFEAF2FF, BLUE);
            status.setText("Paired over USB");
          }
        });
  }

  public boolean approve(String token) throws Exception {
    CountDownLatch wait = new CountDownLatch(1);
    boolean[] ok = {false};
    String check = Server.approvalCode(fingerprint, token);
    int gen = generation;
    runOnUiThread(
        () -> {
          if (server == null || gen != generation) {
            wait.countDown();
            return;
          }
          AlertDialog dialog =
              new AlertDialog.Builder(this)
                  .setTitle("Allow this Mac?")
                  .setMessage(
                      "Only allow if Twinport on your Mac shows "
                          + check
                          + ". This grants access to shared files.")
                  .setNegativeButton("Deny", null)
                  .setPositiveButton(
                      "Allow",
                      (d, i) -> {
                        ok[0] = true;
                        setBadge("CONNECTED", GREEN, 0xFFE8F7EF, GREEN);
                        status.setText("Sharing with your Mac");
                      })
                  .create();
          dialog.setOnDismissListener(d -> wait.countDown());
          dialog.show();
          details.postDelayed(dialog::dismiss, 29000);
        });
    return wait.await(30, TimeUnit.SECONDS) && ok[0] && generation == gen;
  }

  private final Runnable stale =
      () -> {
        if (server != null) {
          setBadge("READY", GREEN, 0xFFE8F7EF, GREEN);
          links.setText("Waiting for Mac");
          usbStat.setText("USB  —");
          wifiStat.setText("Wi-Fi  ready");
          updateSplitBar(0, 1);
        }
      };

  void updateSplitBar(long usb, long wifi) {
    float u = usb <= 0 && wifi <= 0 ? 0f : (float) usb;
    float w = usb <= 0 && wifi <= 0 ? 1f : (float) wifi;
    usbBar.setLayoutParams(new LinearLayout.LayoutParams(0, -1, Math.max(0f, u)));
    wifiBar.setLayoutParams(new LinearLayout.LayoutParams(0, -1, Math.max(0f, w)));
  }

  String amount(long n) {
    return android.text.format.Formatter.formatShortFileSize(this, n);
  }

  public void progress(String phase, long usb, long wifi, int available) {
    progress(phase, usb, wifi, available, 0, 0);
  }

  public void progress(
      String phase, long usb, long wifi, int available, int chunksDone, int chunksTotal) {
    int current = generation;
    runOnUiThread(
        () -> {
          if (server == null || generation != current) return;
          links.removeCallbacks(stale);
          links.postDelayed(stale, phase.equals("verify") ? 180000 : 20000);
          boolean both = usb > 0 && wifi > 0;
          String mode = both ? "USB + Wi-Fi" : usb > 0 ? "USB" : "Wi-Fi";
          if (available == 2 || both) {
            setBadge("USB + WI-FI  ·  2 LINKS", BLUE, 0xFFEAF2FF, BLUE);
          } else {
            setBadge("WI-FI  ·  CONNECTED", GREEN, 0xFFE8F7EF, GREEN);
          }
          if (phase.equals("ready")) {
            links.setText(available == 2 ? "USB + Wi-Fi  ·  2 connected" : "Wi-Fi  ·  Connected");
            if (usb + wifi == 0) {
              usbStat.setText(available == 2 ? "USB  ready" : "USB  —");
              wifiStat.setText("Wi-Fi  ready");
              updateSplitBar(available == 2 ? 1 : 0, 1);
            }
          } else {
            String action =
                phase.equals("verify")
                    ? "Verifying"
                    : phase.equals("done")
                        ? "Verified"
                        : phase.equals("send") ? "Receiving" : "Sending";
            String chunkSuffix = chunksTotal > 1 ? "  ·  " + chunksDone + "/" + chunksTotal + " chunks" : "";
            links.setText(action + "  ·  " + (usb + wifi == 0 ? "Starting" : mode) + chunkSuffix);
          }
          if (usb + wifi > 0) {
            usbStat.setText("USB  " + amount(usb));
            wifiStat.setText("Wi-Fi  " + amount(wifi));
            updateSplitBar(usb, wifi);
          }
        });
  }

  public void changed(File file) {
    MediaScannerConnection.scanFile(this, new String[] {file.getPath()}, null, null);
  }

  void stop() {
    generation++;
    links.removeCallbacks(stale);
    Server old = server;
    server = null;
    if (old != null) new Thread(old::close).start();
    if (marker != null) {
      marker.delete();
      changed(marker);
      marker = null;
    }
    try {
      if (wifiLock != null && wifiLock.isHeld()) wifiLock.release();
    } catch (Exception ignored) {
    }
    getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
    idle();
  }

  public void onDestroy() {
    stop();
    super.onDestroy();
  }
}
