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
  static final long WIFILOCK_IDLE_MS = 20_000L;

  static volatile String fingerprint;
  static volatile Server server;
  static volatile File marker;
  static volatile int generation;
  static volatile String activeIP;
  static volatile Main activeUI;
  static WifiManager.WifiLock wifiLock;
  static PowerManager.WakeLock wakeLock;
  static final Handler mainHandler = new Handler(Looper.getMainLooper());
  static volatile Context appContext;

  TextView status, details, ipChip, links, usbStat, wifiStat, usbChip, wifiChip, badgeText;
  View badgeDot, linkCard, usbBar, wifiBar;
  LinearLayout badgeWrap, chipRow, records, trustedList, trustedCard;
  Button toggle, clear, more, revokeAll;
  String version;
  JSONArray entries;
  JSONArray trustedHosts;
  boolean expanded;
  boolean pendingInstall;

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
    b.setBackground(
        new RippleDrawable(
            ColorStateList.valueOf(0x180B5BF0),
            rounded(Color.TRANSPARENT, 10, 0, 0),
            rounded(Color.WHITE, 10, 0, 0)));
    parent.addView(b);
    return b;
  }

  TextView linkChip(LinearLayout parent, String label, int color, int bg) {
    TextView chip = new TextView(this);
    chip.setText(label);
    chip.setTextSize(11);
    chip.setTextColor(color);
    chip.setTypeface(Typeface.create("sans-serif-medium", Typeface.BOLD));
    chip.setPadding(dp(10), dp(4), dp(10), dp(4));
    chip.setBackground(rounded(bg, 99, 0, 0));
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-2, -2);
    lp.rightMargin = dp(6);
    parent.addView(chip, lp);
    return chip;
  }

  void setBadge(String label, int dotColor, int bgColor, int textColor) {
    badgeWrap.setBackground(rounded(bgColor, 99, 0, 0));
    badgeDot.setBackground(rounded(dotColor, 99, 0, 0));
    badgeText.setText(label);
    badgeText.setTextColor(textColor);
  }

  void setLinkChips(boolean hasUSB, boolean hasWiFi) {
    if (!hasUSB && !hasWiFi) {
      chipRow.setVisibility(View.GONE);
      badgeWrap.setVisibility(View.VISIBLE);
      return;
    }
    badgeWrap.setVisibility(View.GONE);
    chipRow.setVisibility(View.VISIBLE);
    usbChip.setVisibility(hasUSB ? View.VISIBLE : View.GONE);
    wifiChip.setVisibility(hasWiFi ? View.VISIBLE : View.GONE);
  }

  void stylePrimaryButton(boolean active) {
    if (active) {
      GradientDrawable bg = rounded(0xFFFDECEF, 15, 0xFFF4CBD2, Math.max(1, dp(1)));
      toggle.setBackground(new RippleDrawable(ColorStateList.valueOf(0x22C6283B), bg, null));
      toggle.setTextColor(RED);
    } else {
      GradientDrawable bg =
          new GradientDrawable(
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

    loadTrusted();
    appContext = getApplicationContext();
    activeUI = this;
    ShareService.onStopRequested = () -> stopSession(appContext);
    Updates.cleanupCache(this, version);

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

    chipRow = new LinearLayout(this);
    chipRow.setOrientation(LinearLayout.HORIZONTAL);
    chipRow.setGravity(Gravity.CENTER_VERTICAL);
    panel.addView(chipRow, new LinearLayout.LayoutParams(-2, -2));
    usbChip = linkChip(chipRow, "●  USB", BLUE, 0xFFEAF2FF);
    wifiChip = linkChip(chipRow, "●  Wi-Fi", 0xFF0A8BB8, 0xFFE6F7FC);
    chipRow.setVisibility(View.GONE);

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
            "Trusted Macs connect silently without prompts. Untrusted devices always require your approval before seeing or sending files.",
            12,
            SUBTLE,
            false);
    footnote.setLineSpacing(dp(2), 1f);
    footnote.setPadding(dp(6), dp(12), dp(6), 0);

    // Trusted Macs card
    trustedCard = card(root, 16);
    LinearLayout trustHeader = new LinearLayout(this);
    trustHeader.setGravity(Gravity.CENTER_VERTICAL);
    trustedCard.addView(trustHeader, new LinearLayout.LayoutParams(-1, -2));
    text(trustHeader, "Trusted Macs", 17, INK, true)
        .setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1));
    revokeAll = ghostButton(trustHeader, "Revoke all", RED);
    revokeAll.setOnClickListener(
        v ->
            new AlertDialog.Builder(this)
                .setTitle("Revoke all trusted Macs?")
                .setMessage("Every Mac will need your approval again over Wi-Fi.")
                .setNegativeButton("Cancel", null)
                .setPositiveButton(
                    "Revoke all",
                    (d, w) -> {
                      trustedHosts = new JSONArray();
                      saveTrusted();
                      showTrusted();
                      if (server != null) server.authorized = null;
                    })
                .show());
    trustedList = new LinearLayout(this);
    trustedList.setOrientation(LinearLayout.VERTICAL);
    LinearLayout.LayoutParams tlLp = new LinearLayout.LayoutParams(-1, -2);
    tlLp.topMargin = dp(6);
    trustedCard.addView(trustedList, tlLp);
    showTrusted();

    // Transfer history card
    LinearLayout history = card(root, 16);
    LinearLayout histHeader = new LinearLayout(this);
    histHeader.setGravity(Gravity.CENTER_VERTICAL);
    history.addView(histHeader, new LinearLayout.LayoutParams(-1, -2));
    text(histHeader, "Recent transfers", 17, INK, true)
        .setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1));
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

  // Persistent trusted hosts store (SHA-256 token hashes ONLY — never raw tokens).
  synchronized void loadTrusted() {
    try {
      trustedHosts =
          new JSONArray(getSharedPreferences("trusted_hosts", 0).getString("hosts", "[]"));
    } catch (JSONException e) {
      trustedHosts = new JSONArray();
    }
  }

  synchronized void saveTrusted() {
    getSharedPreferences("trusted_hosts", 0)
        .edit()
        .putString("hosts", trustedHosts.toString())
        .apply();
  }

  synchronized void trustToken(String token, String hostName) {
    try {
      String hash = Server.hashToken(token);
      if (isTrusted(hash)) return;
      JSONObject obj = new JSONObject();
      obj.put("hash", hash);
      obj.put("name", Server.sanitizeHost(hostName));
      obj.put("added", System.currentTimeMillis());
      trustedHosts.put(obj);
      saveTrusted();
      runOnUiThread(this::showTrusted);
    } catch (Exception ignored) {
    }
  }

  public synchronized boolean isTrusted(String tokenHash) {
    byte[] candidate = Server.utf(tokenHash.toLowerCase(Locale.US));
    for (int i = 0; i < trustedHosts.length(); i++) {
      JSONObject item = trustedHosts.optJSONObject(i);
      if (item == null) continue;
      String stored = item.optString("hash", "").toLowerCase(Locale.US);
      if (stored.length() == 64 && MessageDigest.isEqual(Server.utf(stored), candidate)) {
        return true;
      }
    }
    return false;
  }

  void showTrusted() {
    trustedList.removeAllViews();
    int count = trustedHosts.length();
    revokeAll.setVisibility(count >= 2 ? View.VISIBLE : View.GONE);
    if (count == 0) {
      TextView empty =
          text(
              trustedList,
              "No trusted Macs yet. Choose “Trust this Mac” when connecting over Wi-Fi for instant, prompt-free transfers.",
              13,
              SUBTLE,
              false);
      empty.setPadding(0, dp(6), 0, dp(2));
      empty.setLineSpacing(dp(2), 1f);
      return;
    }
    for (int i = 0; i < count; i++) {
      JSONObject item = trustedHosts.optJSONObject(i);
      if (item == null) continue;
      final int idx = i;
      LinearLayout row = new LinearLayout(this);
      row.setGravity(Gravity.CENTER_VERTICAL);
      row.setPadding(0, dp(8), 0, dp(8));
      trustedList.addView(row);
      TextView name = text(row, item.optString("name", "Mac"), 14, INK, true);
      name.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
      name.setSingleLine();
      name.setEllipsize(TextUtils.TruncateAt.END);
      Button remove = ghostButton(row, "Remove", RED);
      remove.setOnClickListener(
          v -> {
            synchronized (this) {
              trustedHosts.remove(idx);
              saveTrusted();
            }
            if (server != null) server.authorized = null;
            showTrusted();
          });
      if (i < count - 1) {
        View divider = new View(this);
        divider.setBackgroundColor(0xFFEEF2F8);
        trustedList.addView(divider, new LinearLayout.LayoutParams(-1, Math.max(1, dp(1))));
      }
    }
  }

  // Dynamic battery-saving WifiLock + partial CPU wake lock during active transfers only.
  private static final Runnable releaseWifiLock =
      () -> {
        try {
          if (wifiLock != null && wifiLock.isHeld()) wifiLock.release();
          if (wakeLock != null && wakeLock.isHeld()) wakeLock.release();
        } catch (Exception ignored) {
        }
      };

  public void onActivity() {
    Context ctx = appContext;
    if (ctx == null || server == null) return;
    mainHandler.post(
        () -> {
          if (server == null) return;
          mainHandler.removeCallbacks(releaseWifiLock);
          try {
            if (wifiLock == null) {
              WifiManager wm = ctx.getSystemService(WifiManager.class);
              if (wm != null) {
                wifiLock =
                    wm.createWifiLock(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "Twinport:Transfer");
                wifiLock.setReferenceCounted(false);
              }
            }
            if (wifiLock != null && !wifiLock.isHeld()) wifiLock.acquire();
            if (wakeLock == null) {
              PowerManager pm = ctx.getSystemService(PowerManager.class);
              if (pm != null) {
                wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Twinport:Transfer");
                wakeLock.setReferenceCounted(false);
              }
            }
            if (wakeLock != null && !wakeLock.isHeld()) wakeLock.acquire(5 * 60 * 1000L);
          } catch (Exception ignored) {
          }
          mainHandler.postDelayed(releaseWifiLock, WIFILOCK_IDLE_MS);
        });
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
                      button.setEnabled(true);
                      button.setText("Check for updates");
                      if (isDestroyed() || isFinishing()) return;
                      if (update == null) {
                        notice("Twinport is up to date.");
                        return;
                      }
                      new AlertDialog.Builder(this)
                          .setTitle("Twinport " + update.version + " is available")
                          .setMessage(
                              "Download and install Twinport "
                                  + update.version
                                  + " directly in the app. Android will ask you to confirm the update.")
                          .setNegativeButton("Later", null)
                          .setPositiveButton(
                              "Update now", (d, i) -> downloadAndInstall(update, button))
                          .show();
                    });
              } catch (Exception e) {
                runOnUiThread(
                    () -> {
                      button.setEnabled(true);
                      button.setText("Check for updates");
                      notice("Couldn’t check for updates. " + e.getMessage());
                    });
              }
            })
        .start();
  }

  void downloadAndInstall(Updates update, Button button) {
    button.setEnabled(false);
    button.setText("Downloading…");
    new Thread(
            () -> {
              try {
                update.downloadToCache(
                    this,
                    version,
                    pct ->
                        runOnUiThread(
                            () -> {
                              if (!isDestroyed() && !isFinishing()) {
                                button.setText("Downloading " + pct + "%…");
                              }
                            }));
                runOnUiThread(
                    () -> {
                      button.setEnabled(true);
                      button.setText("Check for updates");
                      if (!isDestroyed() && !isFinishing()) installDownloadedUpdate();
                    });
              } catch (Exception e) {
                runOnUiThread(
                    () -> {
                      button.setEnabled(true);
                      button.setText("Check for updates");
                      notice("Update failed. " + e.getMessage());
                    });
              }
            })
        .start();
  }

  void installDownloadedUpdate() {
    File apk = ApkProvider.updateFile(this);
    if (!apk.isFile()) {
      notice("Update file missing. Check for updates again.");
      return;
    }
    if (!getPackageManager().canRequestPackageInstalls()) {
      pendingInstall = true;
      new AlertDialog.Builder(this)
          .setTitle("Allow app updates")
          .setMessage(
              "Android requires permission once so Twinport can launch its own update installer. Enable “Allow from this source” and return here.")
          .setNegativeButton("Cancel", (d, i) -> pendingInstall = false)
          .setPositiveButton(
              "Open Settings",
              (d, i) ->
                  startActivity(
                      new Intent(
                          Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                          Uri.parse("package:" + getPackageName()))))
          .show();
      return;
    }
    pendingInstall = false;
    try {
      Intent intent = new Intent(Intent.ACTION_VIEW);
      intent.setDataAndType(ApkProvider.contentUri(), "application/vnd.android.package-archive");
      intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK);
      startActivity(intent);
    } catch (Exception e) {
      notice("Couldn’t open installer. " + e.getMessage());
    }
  }

  void notice(String text) {
    if (!isDestroyed() && !isFinishing()) Toast.makeText(this, text, Toast.LENGTH_LONG).show();
  }

  public void completed(String name, boolean sent, long bytes) {
    long time = System.currentTimeMillis();
    Context ctx = appContext != null ? appContext : this;
    mainHandler.post(
        () -> {
          JSONArray list;
          try {
            list = new JSONArray(ctx.getSharedPreferences("Main", 0).getString("history", "[]"));
          } catch (JSONException e) {
            list = new JSONArray();
          }
          list.put(new JSONArray().put(name).put(sent).put(bytes).put(time));
          if (list.length() > 100) list.remove(0);
          ctx.getSharedPreferences("Main", 0).edit().putString("history", list.toString()).apply();
          Main ui = activeUI;
          if (ui != null && !ui.isDestroyed() && !ui.isFinishing()) {
            ui.entries = list;
            ui.showHistory();
          }
        });
  }

  void showHistory() {
    records.removeAllViews();
    int count = entries.length();
    clear.setVisibility(count == 0 ? View.GONE : View.VISIBLE);
    more.setVisibility(count > 5 ? View.VISIBLE : View.GONE);
    more.setText(expanded ? "Show less" : "Show all (" + count + ")");
    if (count == 0) {
      TextView empty = text(records, "Completed transfers will appear here.", 14, SUBTLE, false);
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
    activeUI = this;
    if (server == null) {
      idle();
    } else {
      showRunningState();
    }
    if (pendingInstall && getPackageManager().canRequestPackageInstalls()) {
      installDownloadedUpdate();
    }
  }

  void showRunningState() {
    String ip = activeIP != null ? activeIP : "";
    linkCard.setVisibility(View.VISIBLE);
    ipChip.setVisibility(View.VISIBLE);
    ipChip.setText("Wi-Fi  ·  " + ip);
    toggle.setEnabled(true);
    stylePrimaryButton(true);
    toggle.setText("Stop sharing");
    setBadge("READY", GREEN, 0xFFE8F7EF, GREEN);
    status.setText("Ready to receive");
    details.setText(
        "Trusted Macs connect automatically. Twinport stays active in the background until you tap Stop.");
    links.setText("Waiting for Mac");
    usbStat.setText("USB  —");
    wifiStat.setText("Wi-Fi  idle");
    updateSplitBar(0, 1);
  }

  void idle() {
    linkCard.setVisibility(View.GONE);
    ipChip.setVisibility(View.GONE);
    setLinkChips(false, false);
    boolean ready = Environment.isExternalStorageManager();
    toggle.setEnabled(true);
    stylePrimaryButton(false);
    toggle.setText(ready ? "Start sharing" : "Allow file access");
    if (ready) {
      setBadge("OFFLINE", SUBTLE, 0xFFECF0F6, MUTED);
      status.setText("Sharing is off");
      details.setText(
          "Turn sharing on to receive files from trusted Macs over Wi-Fi. Plug in a USB data cable anytime to combine both links.");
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
    if (Build.VERSION.SDK_INT >= 33
        && checkSelfPermission("android.permission.POST_NOTIFICATIONS")
            != android.content.pm.PackageManager.PERMISSION_GRANTED) {
      requestPermissions(new String[] {"android.permission.POST_NOTIFICATIONS"}, 100);
    }
    int gen = ++generation;
    toggle.setEnabled(false);
    setLinkChips(false, false);
    setBadge("STARTING", BLUE, 0xFFEAF2FF, BLUE);
    status.setText("Starting…");
    Context ctx = getApplicationContext();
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
                mainHandler.post(
                    () -> {
                      if (gen != generation) {
                        s.close();
                        f.delete();
                        return;
                      }
                      marker = f;
                      server = s;
                      activeIP = ip.getHostAddress();
                      ShareService.start(ctx, "Wi-Fi · " + activeIP + " · Ready");
                      Main ui = activeUI;
                      if (ui != null && !ui.isDestroyed() && !ui.isFinishing()) {
                        ui.showRunningState();
                      }
                    });
                s.serve();
              } catch (Exception e) {
                mainHandler.post(
                    () -> {
                      Main ui = activeUI;
                      if (gen == generation && ui != null && !ui.isDestroyed() && !ui.isFinishing()) {
                        ui.idle();
                        ui.details.setText("Couldn’t start sharing. " + e.getMessage());
                      }
                    });
              }
            })
        .start();
  }

  public void pairedByCable() {
    Context ctx = appContext;
    mainHandler.post(
        () -> {
          if (server == null) return;
          if (ctx != null) ShareService.update(ctx, "USB + Wi-Fi paired");
          Main ui = activeUI;
          if (ui != null && !ui.isDestroyed() && !ui.isFinishing()) {
            ui.setLinkChips(true, true);
            ui.status.setText("Paired over USB");
          }
        });
  }

  public boolean approve(String token) throws Exception {
    return approveHost(token, "Mac");
  }

  public boolean approveHost(String token, String hostName) throws Exception {
    CountDownLatch wait = new CountDownLatch(1);
    boolean[] ok = {false};
    String check = Server.approvalCode(fingerprint, token);
    String displayHost = Server.sanitizeHost(hostName);
    int gen = generation;
    mainHandler.post(
        () -> {
          Main ui = activeUI;
          if (server == null || gen != generation || ui == null || ui.isDestroyed() || ui.isFinishing()) {
            wait.countDown();
            return;
          }
          AlertDialog dialog =
              new AlertDialog.Builder(ui)
                  .setTitle("Allow " + displayHost + "?")
                  .setMessage(
                      "Verify that "
                          + displayHost
                          + " shows code "
                          + check
                          + ".\n\nTrusted Macs can connect and transfer files without asking again.")
                  .setNegativeButton("Deny", null)
                  .setNeutralButton(
                      "Allow once",
                      (d, i) -> {
                        ok[0] = true;
                        ui.setLinkChips(false, true);
                        ui.status.setText("Connected to " + displayHost);
                      })
                  .setPositiveButton(
                      "Trust this Mac",
                      (d, i) -> {
                        ui.trustToken(token, displayHost);
                        ok[0] = true;
                        ui.setLinkChips(false, true);
                        ui.status.setText("Connected to " + displayHost);
                      })
                  .create();
          dialog.setOnDismissListener(d -> wait.countDown());
          dialog.show();
          mainHandler.postDelayed(dialog::dismiss, 29000);
        });
    return wait.await(30, TimeUnit.SECONDS) && ok[0] && generation == gen;
  }

  private final Runnable stale =
      () -> {
        if (server != null) {
          setLinkChips(false, false);
          setBadge("READY", GREEN, 0xFFE8F7EF, GREEN);
          links.setText("Waiting for Mac");
          usbStat.setText("USB  —");
          wifiStat.setText("Wi-Fi  idle");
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
    Context ctx = appContext;
    mainHandler.post(
        () -> {
          if (server == null || generation != current) return;
          boolean both = usb > 0 && wifi > 0;
          boolean hasUSB = available == 2 || usb > 0;
          String mode = both ? "USB + Wi-Fi" : usb > 0 ? "USB" : "Wi-Fi";
          String note;
          if (phase.equals("ready")) {
            note = hasUSB ? "USB + Wi-Fi connected" : "Wi-Fi connected";
          } else {
            String action =
                phase.equals("verify")
                    ? "Verifying"
                    : phase.equals("done")
                        ? "Verified"
                        : phase.equals("send") ? "Receiving" : "Sending";
            note = action + " · " + (usb + wifi == 0 ? "Starting" : mode);
          }
          if (ctx != null && (phase.equals("ready") || phase.equals("done") || phase.equals("verify"))) {
            ShareService.update(ctx, note);
          }
          Main ui = activeUI;
          if (ui == null || ui.isDestroyed() || ui.isFinishing()) return;
          ui.links.removeCallbacks(ui.stale);
          ui.links.postDelayed(ui.stale, phase.equals("verify") ? 180000 : 20000);
          ui.setLinkChips(hasUSB, true);
          ui.links.setText(note);
          if (phase.equals("ready") && usb + wifi == 0) {
            ui.usbStat.setText(hasUSB ? "USB  ready" : "USB  —");
            ui.wifiStat.setText("Wi-Fi  ready");
            ui.updateSplitBar(hasUSB ? 1 : 0, 1);
          }
          if (usb + wifi > 0) {
            ui.usbStat.setText("USB  " + ui.amount(usb));
            ui.wifiStat.setText("Wi-Fi  " + ui.amount(wifi));
            ui.updateSplitBar(usb, wifi);
          }
        });
  }

  public void changed(File file) {
    Context ctx = appContext != null ? appContext : this;
    MediaScannerConnection.scanFile(ctx, new String[] {file.getPath()}, null, null);
  }

  static void stopSession(Context ctx) {
    generation++;
    mainHandler.removeCallbacks(releaseWifiLock);
    Server old = server;
    server = null;
    activeIP = null;
    if (old != null) new Thread(old::close).start();
    File oldMarker = marker;
    marker = null;
    if (oldMarker != null) {
      oldMarker.delete();
      if (ctx != null) {
        MediaScannerConnection.scanFile(ctx, new String[] {oldMarker.getPath()}, null, null);
      }
    }
    try {
      if (wifiLock != null && wifiLock.isHeld()) wifiLock.release();
      if (wakeLock != null && wakeLock.isHeld()) wakeLock.release();
    } catch (Exception ignored) {
    }
    if (ctx != null) ShareService.stop(ctx);
    mainHandler.post(
        () -> {
          Main ui = activeUI;
          if (ui != null && !ui.isDestroyed() && !ui.isFinishing()) {
            ui.idle();
          }
        });
  }

  void stop() {
    stopSession(getApplicationContext());
  }

  public void onDestroy() {
    if (activeUI == this) activeUI = null;
    super.onDestroy();
  }
}
