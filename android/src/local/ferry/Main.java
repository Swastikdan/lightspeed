package local.ferry;

import android.app.*;
import android.content.*;
import android.content.res.ColorStateList;
import android.database.Cursor;
import android.graphics.*;
import android.graphics.drawable.*;
import android.media.MediaScannerConnection;
import android.net.*;
import android.net.wifi.WifiManager;
import android.os.*;
import android.provider.OpenableColumns;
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
  // Galileo monochrome palette — zero shadows, crisp hairlines, single live dot accent.
  static final int BG = 0xFFF6F6F7;
  static final int SURFACE = 0xFFFFFFFF;
  static final int SURFACE_MUTED = 0xFFF0F0F2;
  static final int BORDER = 0xFFE4E4E7;
  static final int INK = 0xFF0A0A0A;
  static final int SECONDARY = 0xFF52525B;
  static final int MUTED = 0xFF8A8A93;
  static final int LIVE = 0xFF16A34A;
  static final int WIFI_BAR = 0xFFA1A1AA;
  static final int DANGER = 0xFFB91C1C;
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

  Typeface font(boolean medium) {
    return Typeface.create(medium ? "sans-serif-medium" : "sans-serif", Typeface.NORMAL);
  }

  TextView text(ViewGroup parent, String value, int sizeSp, int color, boolean medium) {
    TextView v = new TextView(this);
    v.setText(value);
    v.setTextSize(sizeSp);
    v.setTextColor(color);
    v.setTypeface(font(medium));
    parent.addView(v);
    return v;
  }

  LinearLayout card(LinearLayout parent, int topMarginDp) {
    LinearLayout panel = new LinearLayout(this);
    panel.setOrientation(LinearLayout.VERTICAL);
    panel.setPadding(dp(20), dp(20), dp(20), dp(20));
    panel.setBackground(rounded(SURFACE, 20, BORDER, Math.max(1, dp(1))));
    // Flat design: zero drop shadow.
    panel.setElevation(0f);
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
    lp.topMargin = dp(topMarginDp);
    parent.addView(panel, lp);
    return panel;
  }

  Button ghostButton(LinearLayout parent, String title, int color) {
    Button b = new Button(this, null, android.R.attr.borderlessButtonStyle);
    b.setText(title);
    b.setAllCaps(false);
    b.setTextSize(13.5f);
    b.setTextColor(color);
    b.setTypeface(font(true));
    b.setLetterSpacing(-0.01f);
    b.setMinHeight(0);
    b.setMinimumHeight(0);
    b.setMinWidth(0);
    b.setMinimumWidth(0);
    b.setStateListAnimator(null);
    b.setPadding(dp(10), dp(6), dp(10), dp(6));
    b.setBackground(
        new RippleDrawable(
            ColorStateList.valueOf(0x140A0A0A),
            rounded(Color.TRANSPARENT, 8, 0, 0),
            rounded(Color.WHITE, 8, 0, 0)));
    parent.addView(b);
    return b;
  }

  TextView linkChip(LinearLayout parent, String label, int color, int bg) {
    TextView chip = new TextView(this);
    chip.setText(label);
    chip.setTextSize(11);
    chip.setTextColor(color);
    chip.setTypeface(font(true));
    chip.setLetterSpacing(0.02f);
    chip.setPadding(dp(10), dp(4), dp(10), dp(4));
    chip.setBackground(rounded(bg, 99, 0, 0));
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-2, -2);
    lp.rightMargin = dp(6);
    parent.addView(chip, lp);
    return chip;
  }

  void setBadge(String label, int dotColor) {
    badgeWrap.setBackground(rounded(SURFACE_MUTED, 99, 0, 0));
    badgeDot.setBackground(rounded(dotColor, 99, 0, 0));
    badgeText.setText(label);
    badgeText.setTextColor(SECONDARY);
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
    toggle.setStateListAnimator(null);
    toggle.setElevation(0f);
    if (active) {
      GradientDrawable bg = rounded(SURFACE, 12, 0xFFD4D4D8, Math.max(1, dp(1)));
      toggle.setBackground(new RippleDrawable(ColorStateList.valueOf(0x140A0A0A), bg, null));
      toggle.setTextColor(INK);
    } else {
      GradientDrawable bg = rounded(INK, 12, 0, 0);
      toggle.setBackground(new RippleDrawable(ColorStateList.valueOf(0x28FFFFFF), bg, null));
      toggle.setTextColor(SURFACE);
    }
  }

  // Custom Galileo bottom-sheet modal (replaces all default Android AlertDialog boxes).
  Dialog showSheet(
      String title,
      String message,
      String primaryLabel,
      Runnable primaryAction,
      String secondaryLabel,
      Runnable secondaryAction,
      String cancelLabel,
      Runnable cancelAction,
      boolean destructive) {
    Dialog dialog = new Dialog(this);
    dialog.requestWindowFeature(Window.FEATURE_NO_TITLE);
    LinearLayout sheet = new LinearLayout(this);
    sheet.setOrientation(LinearLayout.VERTICAL);
    sheet.setPadding(dp(22), dp(12), dp(22), dp(24));
    GradientDrawable bg = new GradientDrawable();
    bg.setColor(SURFACE);
    float r = dp(24);
    bg.setCornerRadii(new float[] {r, r, r, r, 0, 0, 0, 0});
    sheet.setBackground(bg);

    View handle = new View(this);
    handle.setBackground(rounded(0xFFD4D4D8, 99, 0, 0));
    LinearLayout.LayoutParams hLp = new LinearLayout.LayoutParams(dp(36), dp(4));
    hLp.gravity = Gravity.CENTER_HORIZONTAL;
    hLp.bottomMargin = dp(20);
    sheet.addView(handle, hLp);

    TextView t = text(sheet, title, 20, INK, true);
    t.setLetterSpacing(-0.02f);

    TextView m = text(sheet, message, 14, SECONDARY, false);
    m.setLineSpacing(dp(3), 1f);
    LinearLayout.LayoutParams mLp = new LinearLayout.LayoutParams(-1, -2);
    mLp.topMargin = dp(8);
    mLp.bottomMargin = dp(22);
    m.setLayoutParams(mLp);

    if (primaryLabel != null) {
      Button primary = new Button(this);
      primary.setText(primaryLabel);
      primary.setAllCaps(false);
      primary.setTextSize(15);
      primary.setTypeface(font(true));
      primary.setTextColor(SURFACE);
      primary.setStateListAnimator(null);
      primary.setBackground(
          new RippleDrawable(
              ColorStateList.valueOf(0x28FFFFFF),
              rounded(destructive ? DANGER : INK, 12, 0, 0),
              null));
      LinearLayout.LayoutParams pLp = new LinearLayout.LayoutParams(-1, dp(50));
      sheet.addView(primary, pLp);
      primary.setOnClickListener(
          v -> {
            dialog.dismiss();
            if (primaryAction != null) primaryAction.run();
          });
    }

    if (secondaryLabel != null) {
      Button secondary = new Button(this);
      secondary.setText(secondaryLabel);
      secondary.setAllCaps(false);
      secondary.setTextSize(15);
      secondary.setTypeface(font(true));
      secondary.setTextColor(INK);
      secondary.setStateListAnimator(null);
      secondary.setBackground(
          new RippleDrawable(
              ColorStateList.valueOf(0x140A0A0A),
              rounded(SURFACE, 12, BORDER, Math.max(1, dp(1))),
              null));
      LinearLayout.LayoutParams sLp = new LinearLayout.LayoutParams(-1, dp(50));
      sLp.topMargin = dp(10);
      sheet.addView(secondary, sLp);
      secondary.setOnClickListener(
          v -> {
            dialog.dismiss();
            if (secondaryAction != null) secondaryAction.run();
          });
    }

    if (cancelLabel != null) {
      Button cancel = ghostButton(sheet, cancelLabel, MUTED);
      cancel.setTextSize(14.5f);
      LinearLayout.LayoutParams cLp = new LinearLayout.LayoutParams(-1, dp(44));
      cLp.topMargin = dp(8);
      cancel.setLayoutParams(cLp);
      cancel.setOnClickListener(
          v -> {
            dialog.dismiss();
            if (cancelAction != null) cancelAction.run();
          });
    }

    dialog.setContentView(sheet);
    Window w = dialog.getWindow();
    if (w != null) {
      w.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
      w.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
      w.setGravity(Gravity.BOTTOM);
      w.setDimAmount(0.32f);
    }
    dialog.show();
    return dialog;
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
    root.setPadding(dp(20), dp(18), dp(20), dp(32));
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

    // Header: Galileo icon + wordmark + minimal version label
    LinearLayout header = new LinearLayout(this);
    header.setGravity(Gravity.CENTER_VERTICAL);
    header.setPadding(dp(2), dp(2), dp(2), dp(6));
    root.addView(header, new LinearLayout.LayoutParams(-1, -2));

    ImageView logo = new ImageView(this);
    logo.setImageResource(R.mipmap.twinport);
    logo.setClipToOutline(true);
    logo.setOutlineProvider(
        new ViewOutlineProvider() {
          public void getOutline(View view, Outline outline) {
            outline.setRoundRect(0, 0, view.getWidth(), view.getHeight(), dp(10));
          }
        });
    LinearLayout.LayoutParams logoLp = new LinearLayout.LayoutParams(dp(38), dp(38));
    logoLp.rightMargin = dp(12);
    header.addView(logo, logoLp);

    LinearLayout brandStack = new LinearLayout(this);
    brandStack.setOrientation(LinearLayout.VERTICAL);
    header.addView(brandStack, new LinearLayout.LayoutParams(0, -2, 1));
    TextView brand = text(brandStack, "Galileo", 21, INK, true);
    brand.setLetterSpacing(-0.025f);
    TextView sub = text(brandStack, "Local USB + Wi-Fi", 12, MUTED, false);
    sub.setPadding(0, dp(1), 0, 0);

    TextView pill = new TextView(this);
    pill.setText("v" + version);
    pill.setTextSize(11.5f);
    pill.setTextColor(MUTED);
    pill.setTypeface(font(true));
    pill.setFontFeatureSettings("tnum");
    pill.setPadding(dp(10), dp(4), dp(10), dp(4));
    pill.setBackground(rounded(SURFACE, 99, BORDER, Math.max(1, dp(1))));
    header.addView(pill);

    // Primary connection card
    LinearLayout panel = card(root, 16);

    badgeWrap = new LinearLayout(this);
    badgeWrap.setGravity(Gravity.CENTER_VERTICAL);
    badgeWrap.setPadding(dp(9), dp(4), dp(10), dp(4));
    badgeDot = new View(this);
    LinearLayout.LayoutParams dotLp = new LinearLayout.LayoutParams(dp(6), dp(6));
    dotLp.rightMargin = dp(7);
    badgeWrap.addView(badgeDot, dotLp);
    badgeText = new TextView(this);
    badgeText.setTextSize(10.5f);
    badgeText.setLetterSpacing(0.06f);
    badgeText.setTypeface(font(true));
    badgeWrap.addView(badgeText);
    panel.addView(badgeWrap, new LinearLayout.LayoutParams(-2, -2));

    chipRow = new LinearLayout(this);
    chipRow.setOrientation(LinearLayout.HORIZONTAL);
    chipRow.setGravity(Gravity.CENTER_VERTICAL);
    panel.addView(chipRow, new LinearLayout.LayoutParams(-2, -2));
    usbChip = linkChip(chipRow, "USB", SURFACE, INK);
    wifiChip = linkChip(chipRow, "Wi-Fi", INK, SURFACE_MUTED);
    chipRow.setVisibility(View.GONE);

    status = text(panel, "", 24, INK, true);
    status.setLetterSpacing(-0.025f);
    LinearLayout.LayoutParams stLp = new LinearLayout.LayoutParams(-1, -2);
    stLp.topMargin = dp(14);
    status.setLayoutParams(stLp);

    details = text(panel, "", 14, SECONDARY, false);
    details.setLineSpacing(dp(3), 1f);
    LinearLayout.LayoutParams detLp = new LinearLayout.LayoutParams(-1, -2);
    detLp.topMargin = dp(6);
    details.setLayoutParams(detLp);

    ipChip = new TextView(this);
    ipChip.setTextSize(13.5f);
    ipChip.setTextColor(INK);
    ipChip.setTypeface(Typeface.MONOSPACE);
    ipChip.setTextIsSelectable(true);
    ipChip.setPadding(dp(12), dp(9), dp(12), dp(9));
    ipChip.setBackground(rounded(SURFACE_MUTED, 10, 0, 0));
    LinearLayout.LayoutParams ipLp = new LinearLayout.LayoutParams(-1, -2);
    ipLp.topMargin = dp(14);
    panel.addView(ipChip, ipLp);
    ipChip.setVisibility(View.GONE);

    // Flat monochrome live link sub-panel
    LinearLayout activityBox = new LinearLayout(this);
    activityBox.setOrientation(LinearLayout.VERTICAL);
    activityBox.setPadding(dp(14), dp(12), dp(14), dp(12));
    activityBox.setBackground(rounded(BG, 12, BORDER, Math.max(1, dp(1))));
    LinearLayout.LayoutParams actLp = new LinearLayout.LayoutParams(-1, -2);
    actLp.topMargin = dp(14);
    panel.addView(activityBox, actLp);
    linkCard = activityBox;

    links = text(activityBox, "", 13, INK, true);
    links.setLetterSpacing(-0.01f);

    LinearLayout barTrack = new LinearLayout(this);
    barTrack.setOrientation(LinearLayout.HORIZONTAL);
    barTrack.setBackground(rounded(0xFFE4E4E7, 99, 0, 0));
    barTrack.setClipToOutline(true);
    barTrack.setOutlineProvider(
        new ViewOutlineProvider() {
          public void getOutline(View view, Outline outline) {
            outline.setRoundRect(0, 0, view.getWidth(), view.getHeight(), dp(99));
          }
        });
    LinearLayout.LayoutParams barLp = new LinearLayout.LayoutParams(-1, dp(5));
    barLp.topMargin = dp(10);
    activityBox.addView(barTrack, barLp);

    usbBar = new View(this);
    usbBar.setBackgroundColor(INK);
    barTrack.addView(usbBar, new LinearLayout.LayoutParams(0, -1, 1f));
    wifiBar = new View(this);
    wifiBar.setBackgroundColor(WIFI_BAR);
    barTrack.addView(wifiBar, new LinearLayout.LayoutParams(0, -1, 0f));

    LinearLayout statsRow = new LinearLayout(this);
    statsRow.setOrientation(LinearLayout.HORIZONTAL);
    LinearLayout.LayoutParams srLp = new LinearLayout.LayoutParams(-1, -2);
    srLp.topMargin = dp(8);
    activityBox.addView(statsRow, srLp);
    usbStat = text(statsRow, "USB  —", 12, SECONDARY, false);
    usbStat.setFontFeatureSettings("tnum");
    usbStat.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
    wifiStat = text(statsRow, "Wi-Fi  —", 12, MUTED, false);
    wifiStat.setFontFeatureSettings("tnum");
    wifiStat.setGravity(Gravity.END);
    wifiStat.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
    linkCard.setVisibility(View.GONE);

    toggle = new Button(this);
    toggle.setAllCaps(false);
    toggle.setTextSize(15);
    toggle.setLetterSpacing(-0.01f);
    toggle.setTypeface(font(true));
    LinearLayout.LayoutParams tgLp = new LinearLayout.LayoutParams(-1, dp(50));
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
            "Trusted Macs connect without prompts. New devices must match a 4-digit code first.",
            12,
            MUTED,
            false);
    footnote.setLineSpacing(dp(2), 1f);
    footnote.setPadding(dp(4), dp(12), dp(4), 0);

    // Trusted Macs card
    trustedCard = card(root, 16);
    LinearLayout trustHeader = new LinearLayout(this);
    trustHeader.setGravity(Gravity.CENTER_VERTICAL);
    trustedCard.addView(trustHeader, new LinearLayout.LayoutParams(-1, -2));
    TextView trustTitle = text(trustHeader, "Trusted Macs", 16, INK, true);
    trustTitle.setLetterSpacing(-0.015f);
    trustTitle.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1));
    revokeAll = ghostButton(trustHeader, "Revoke all", DANGER);
    revokeAll.setOnClickListener(
        v ->
            showSheet(
                "Revoke all trusted Macs?",
                "Every Mac will need your approval again the next time it connects over Wi-Fi.",
                "Revoke all",
                () -> {
                  trustedHosts = new JSONArray();
                  saveTrusted();
                  showTrusted();
                  if (server != null) server.authorized = null;
                },
                null,
                null,
                "Cancel",
                null,
                true));
    trustedList = new LinearLayout(this);
    trustedList.setOrientation(LinearLayout.VERTICAL);
    LinearLayout.LayoutParams tlLp = new LinearLayout.LayoutParams(-1, -2);
    tlLp.topMargin = dp(6);
    trustedCard.addView(trustedList, tlLp);
    showTrusted();

    // Transfer history card
    LinearLayout history = card(root, 14);
    LinearLayout histHeader = new LinearLayout(this);
    histHeader.setGravity(Gravity.CENTER_VERTICAL);
    history.addView(histHeader, new LinearLayout.LayoutParams(-1, -2));
    TextView histTitle = text(histHeader, "Recent transfers", 16, INK, true);
    histTitle.setLetterSpacing(-0.015f);
    histTitle.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1));
    clear = ghostButton(histHeader, "Clear", MUTED);
    clear.setOnClickListener(
        v ->
            showSheet(
                "Clear transfer history?",
                "This clears only the list in Galileo. Your files stay untouched on both devices.",
                "Clear history",
                () -> {
                  entries = new JSONArray();
                  getSharedPreferences("Main", 0).edit().remove("history").apply();
                  showHistory();
                },
                null,
                null,
                "Cancel",
                null,
                true));

    records = new LinearLayout(this);
    records.setOrientation(LinearLayout.VERTICAL);
    LinearLayout.LayoutParams recLp = new LinearLayout.LayoutParams(-1, -2);
    recLp.topMargin = dp(6);
    history.addView(records, recLp);

    more = ghostButton(history, "Show all", INK);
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
      entries = new JSONArray(getSharedPreferences("Main", 0).getString("history", "[]"));
    } catch (JSONException e) {
      entries = new JSONArray();
    }
    showHistory();

    // Subtle footer update link
    Button updates = ghostButton(root, "Check for updates", SECONDARY);
    LinearLayout.LayoutParams updLp = new LinearLayout.LayoutParams(-2, -2);
    updLp.topMargin = dp(18);
    updLp.gravity = Gravity.CENTER_HORIZONTAL;
    updates.setLayoutParams(updLp);
    updates.setOnClickListener(v -> checkUpdates(updates));

    handleShareIntent(getIntent());
  }

  protected void onNewIntent(Intent intent) {
    super.onNewIntent(intent);
    setIntent(intent);
    handleShareIntent(intent);
  }

  // Receives files shared via Android's system Share sheet, saves to Download/Galileo,
  // and queues them so a connected Mac automatically pulls them into ~/Downloads/.
  void handleShareIntent(Intent intent) {
    if (intent == null) return;
    String action = intent.getAction();
    if (!Intent.ACTION_SEND.equals(action) && !Intent.ACTION_SEND_MULTIPLE.equals(action)) return;
    ArrayList<Uri> uris = new ArrayList<>();
    if (Intent.ACTION_SEND.equals(action)) {
      Uri single = intent.getParcelableExtra(Intent.EXTRA_STREAM);
      if (single != null) uris.add(single);
    } else {
      ArrayList<Uri> list = intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM);
      if (list != null) uris.addAll(list);
    }
    if (uris.isEmpty()) return;
    intent.setAction(Intent.ACTION_MAIN);
    if (!Environment.isExternalStorageManager()) {
      notice("Allow file access first, then share again.");
      return;
    }
    new Thread(
            () -> {
              File outDir =
                  new File(
                      Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                      "Galileo");
              if (!outDir.exists()) outDir.mkdirs();
              int queued = 0;
              for (Uri uri : uris) {
                try {
                  String name = queryDisplayName(uri);
                  if (name == null || name.isEmpty()) name = "shared-" + System.currentTimeMillis();
                  name = name.replaceAll("[/\\\\\0]", "_");
                  File target = uniqueFile(outDir, name);
                  try (InputStream in = getContentResolver().openInputStream(uri);
                      OutputStream out = new FileOutputStream(target)) {
                    if (in == null) continue;
                    byte[] buf = new byte[131072];
                    int n;
                    while ((n = in.read(buf)) != -1) out.write(buf, 0, n);
                  }
                  changed(target);
                  Server.enqueueShare("Download/Galileo/" + target.getName());
                  completed(target.getName(), true, target.length());
                  queued++;
                } catch (Exception ignored) {
                }
              }
              final int sentCount = queued;
              mainHandler.post(
                  () -> {
                    if (sentCount == 0) {
                      notice("Couldn’t read the shared file.");
                    } else if (server != null) {
                      notice(
                          "Queued "
                              + sentCount
                              + (sentCount == 1 ? " item" : " items")
                              + " — sending to your Mac automatically.");
                    } else {
                      notice(
                          "Saved "
                              + sentCount
                              + (sentCount == 1 ? " item" : " items")
                              + " in Downloads/Galileo. Turn on sharing or connect USB.");
                    }
                  });
            })
        .start();
  }

  String queryDisplayName(Uri uri) {
    try (Cursor c = getContentResolver().query(uri, null, null, null, null)) {
      if (c != null && c.moveToFirst()) {
        int idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME);
        if (idx >= 0) return c.getString(idx);
      }
    } catch (Exception ignored) {
    }
    return uri.getLastPathSegment();
  }

  File uniqueFile(File dir, String name) {
    File f = new File(dir, name);
    if (!f.exists()) return f;
    int dot = name.lastIndexOf('.');
    String stem = dot > 0 ? name.substring(0, dot) : name;
    String ext = dot > 0 ? name.substring(dot) : "";
    for (int i = 2; i < 1000; i++) {
      File next = new File(dir, stem + "-" + i + ext);
      if (!next.exists()) return next;
    }
    return new File(dir, System.currentTimeMillis() + "-" + name);
  }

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
      mainHandler.post(
          () -> {
            Main ui = activeUI;
            if (ui != null && !ui.isDestroyed() && !ui.isFinishing()) ui.showTrusted();
          });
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
              "No trusted Macs yet. Approve once with “Trust this Mac” for silent reconnects.",
              13,
              MUTED,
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
      row.setPadding(0, dp(9), 0, dp(9));
      trustedList.addView(row);
      TextView name = text(row, item.optString("name", "Mac"), 14, INK, true);
      name.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
      name.setSingleLine();
      name.setEllipsize(TextUtils.TruncateAt.END);
      Button remove = ghostButton(row, "Remove", DANGER);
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
        divider.setBackgroundColor(SURFACE_MUTED);
        trustedList.addView(divider, new LinearLayout.LayoutParams(-1, Math.max(1, dp(1))));
      }
    }
  }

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
                    wm.createWifiLock(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "Galileo:Transfer");
                wifiLock.setReferenceCounted(false);
              }
            }
            if (wifiLock != null && !wifiLock.isHeld()) wifiLock.acquire();
            if (wakeLock == null) {
              PowerManager pm = ctx.getSystemService(PowerManager.class);
              if (pm != null) {
                wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Galileo:Transfer");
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
                        notice("Galileo is up to date.");
                        return;
                      }
                      showSheet(
                          "Update to v" + update.version,
                          "Download Galileo "
                              + update.version
                              + " directly in the app. Android will ask you to confirm the update.",
                          "Update now",
                          () -> downloadAndInstall(update, button),
                          null,
                          null,
                          "Later",
                          null,
                          false);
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
      showSheet(
          "Allow app updates",
          "Android requires one-time permission so Galileo can open its own installer. Enable “Allow from this source” and return here.",
          "Open Settings",
          () ->
              startActivity(
                  new Intent(
                      Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                      Uri.parse("package:" + getPackageName()))),
          null,
          null,
          "Cancel",
          () -> pendingInstall = false,
          false);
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
      TextView empty = text(records, "Completed transfers will appear here.", 13, MUTED, false);
      empty.setPadding(0, dp(8), 0, dp(2));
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
      icon.setTextSize(14);
      icon.setGravity(Gravity.CENTER);
      icon.setTypeface(font(true));
      icon.setTextColor(sent ? INK : SECONDARY);
      icon.setBackground(rounded(SURFACE_MUTED, 99, 0, 0));
      LinearLayout.LayoutParams icLp = new LinearLayout.LayoutParams(dp(32), dp(32));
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
              MUTED,
              false);
      meta.setFontFeatureSettings("tnum");
      meta.setPadding(0, dp(2), 0, 0);

      if (i > start) {
        View divider = new View(this);
        divider.setBackgroundColor(SURFACE_MUTED);
        records.addView(divider, new LinearLayout.LayoutParams(-1, Math.max(1, dp(1))));
      }
    }
  }

  public void onResume() {
    super.onResume();
    activeUI = this;
    if (server == null) idle();
    else showRunningState();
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
    setBadge("READY", LIVE);
    status.setText("Ready to receive");
    details.setText(
        "Trusted Macs connect silently. Galileo stays active in the background until you tap Stop.");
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
      setBadge("OFFLINE", MUTED);
      status.setText("Sharing is off");
      details.setText(
          "Turn sharing on to send and receive with your Mac over Wi-Fi. Plug in USB anytime to combine both links.");
    } else {
      setBadge("PERMISSION REQUIRED", INK);
      status.setText("File access required");
      details.setText(
          "Grant All files access so Galileo can read and write shared storage, then return here.");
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
    setBadge("STARTING", INK);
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
                      if (gen == generation
                          && ui != null
                          && !ui.isDestroyed()
                          && !ui.isFinishing()) {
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
          if (server == null
              || gen != generation
              || ui == null
              || ui.isDestroyed()
              || ui.isFinishing()) {
            wait.countDown();
            return;
          }
          Dialog sheet =
              ui.showSheet(
                  "Allow " + displayHost + "?",
                  "Match code "
                      + check
                      + " on your Mac before allowing access. Trusted Macs connect silently next time.",
                  "Trust this Mac",
                  () -> {
                    ui.trustToken(token, displayHost);
                    ok[0] = true;
                    ui.setLinkChips(false, true);
                    ui.status.setText("Connected to " + displayHost);
                  },
                  "Allow once",
                  () -> {
                    ok[0] = true;
                    ui.setLinkChips(false, true);
                    ui.status.setText("Connected to " + displayHost);
                  },
                  "Deny",
                  null,
                  false);
          sheet.setOnDismissListener(d -> wait.countDown());
          mainHandler.postDelayed(sheet::dismiss, 29000);
        });
    return wait.await(30, TimeUnit.SECONDS) && ok[0] && generation == gen;
  }

  private final Runnable stale =
      () -> {
        if (server != null) {
          setLinkChips(false, false);
          setBadge("READY", LIVE);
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
          if (ctx != null
              && (phase.equals("ready") || phase.equals("done") || phase.equals("verify"))) {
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
