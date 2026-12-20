package local.lightspeed;

import android.animation.LayoutTransition;
import android.app.*;
import android.content.*;
import android.content.res.AssetFileDescriptor;
import android.content.res.ColorStateList;
import android.database.Cursor;
import android.graphics.*;
import android.graphics.drawable.*;
import android.media.MediaScannerConnection;
import android.net.*;
import android.net.nsd.*;
import android.os.*;
import android.provider.OpenableColumns;
import android.provider.Settings;
import android.security.keystore.*;
import android.text.TextUtils;
import android.view.*;
import android.widget.*;
import java.io.*;
import java.net.*;
import java.nio.file.Files;
import java.security.*;
import java.security.spec.ECGenParameterSpec;
import java.util.*;
import java.util.concurrent.*;
import javax.net.ssl.*;
import org.json.*;

public class Main extends Activity implements Server.Listener {
  int BG,
      SURFACE,
      SURFACE_MUTED,
      BORDER,
      INK,
      SECONDARY,
      MUTED,
      LIVE,
      WIFI_BAR,
      DANGER,
      STOP_FILL,
      RIPPLE,
      INVERSE_RIPPLE;

  void loadColors() {
    BG = getColor(R.color.bg);
    SURFACE = getColor(R.color.surface);
    SURFACE_MUTED = getColor(R.color.surface_muted);
    BORDER = getColor(R.color.border);
    INK = getColor(R.color.ink);
    SECONDARY = getColor(R.color.secondary);
    MUTED = getColor(R.color.muted);
    LIVE = getColor(R.color.live);
    WIFI_BAR = getColor(R.color.wifi_bar);
    DANGER = getColor(R.color.danger);
    STOP_FILL = getColor(R.color.stop_fill);
    RIPPLE = getColor(R.color.ripple);
    INVERSE_RIPPLE = getColor(R.color.inverse_ripple);
  }

  static volatile String fingerprint;
  static volatile Server server;
  static volatile File marker;
  static volatile int generation;
  static volatile String activeIP;
  static volatile Main activeUI;
  static volatile Context appContext;
  static final Handler mainHandler = new Handler(Looper.getMainLooper());

  View gateView, mainView;
  Button filesAccess, notificationsAccess, batteryAccess, finishSetup;
  boolean ready, resumed;
  static boolean starting;
  static int bindRetries;
  // UI edits happen on the main thread. Server workers read an immutable snapshot
  // shared across activity recreation, including immediately after revocation.
  static volatile Set<String> trustedHashes = Collections.emptySet();
  JSONArray trustedHosts;
  TextView statusDotText, status, details, ipLine;
  View statusDot, liveCard, batteryRow, usbBar, wifiBar;
  TextView liveTitle, liveMeta, usbStat, wifiStat;
  LinearLayout records, trustedList;
  Button toggle, clear, more, revokeAll, updateButton;
  boolean autoUpdateChecked;
  CancellationSignal shareImport;
  Dialog importSheet;
  static final int MAX_SHARE_ITEMS = 100;
  static final long MAX_SHARE_BYTES = 8L * 1024 * 1024 * 1024;
  static final long STORAGE_RESERVE = 128L * 1024 * 1024;

  public boolean readOnly() {
    return getSharedPreferences("Main", 0).getBoolean("readOnly", false);
  }

  String version;
  JSONArray entries;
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

  void attachPressFeedback(View view) {
    view.animate()
        .setInterpolator(new android.view.animation.PathInterpolator(0.23f, 1f, 0.32f, 1f));
    view.setOnTouchListener(
        (v, event) -> {
          if (!v.isEnabled() || !android.animation.ValueAnimator.areAnimatorsEnabled())
            return false;
          if (event.getAction() == MotionEvent.ACTION_DOWN) {
            v.animate().scaleX(0.97f).scaleY(0.97f).setDuration(100).start();
          } else if (event.getAction() == MotionEvent.ACTION_UP
              || event.getAction() == MotionEvent.ACTION_CANCEL) {
            v.animate().scaleX(1f).scaleY(1f).setDuration(120).start();
          }
          return false;
        });
  }

  LinearLayout card(LinearLayout parent, int topMarginDp) {
    LinearLayout panel = new LinearLayout(this);
    panel.setOrientation(LinearLayout.VERTICAL);
    panel.setPadding(dp(18), dp(16), dp(18), dp(16));
    panel.setBackground(rounded(SURFACE, 18, BORDER, 1));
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
    b.setTextSize(13);
    b.setTextColor(color);
    b.setTypeface(font(true));
    b.setLetterSpacing(-0.01f);
    b.setMinHeight(0);
    b.setMinimumHeight(dp(48));
    b.setMinWidth(0);
    b.setMinimumWidth(0);
    b.setStateListAnimator(null);
    b.setPadding(dp(10), dp(6), dp(10), dp(6));
    b.setBackground(
        new RippleDrawable(
            ColorStateList.valueOf(RIPPLE),
            rounded(Color.TRANSPARENT, 8, 0, 0),
            rounded(Color.WHITE, 8, 0, 0)));
    attachPressFeedback(b);
    parent.addView(b);
    return b;
  }

  Drawable symbol(int resource, int color) {
    Drawable icon = getDrawable(resource).mutate();
    icon.setTint(color);
    return icon;
  }

  void stylePrimaryButton(boolean active) {
    int foreground = active ? DANGER : SURFACE;
    toggle.setTextColor(foreground);
    toggle.setBackground(
        new RippleDrawable(
            ColorStateList.valueOf(active ? RIPPLE : INVERSE_RIPPLE),
            rounded(active ? STOP_FILL : INK, 99, 0, 0),
            null));
    Drawable icon = symbol(active ? R.drawable.ic_stop : R.drawable.ic_play, foreground);
    int size = Math.round(toggle.getTextSize());
    icon.setBounds(0, 0, size, size);
    android.text.SpannableString label =
        new android.text.SpannableString(active ? "  Stop sharing" : "  Start sharing");
    label.setSpan(
        new android.text.style.ImageSpan(icon, android.text.style.ImageSpan.ALIGN_CENTER), 0, 1, 0);
    toggle.setText(label);
  }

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
    handle.setBackground(rounded(WIFI_BAR, 99, 0, 0));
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
      primary.setFilterTouchesWhenObscured(true);
      primary.setText(primaryLabel);
      primary.setAllCaps(false);
      primary.setTextSize(15);
      primary.setTypeface(font(true));
      primary.setTextColor(SURFACE);
      primary.setStateListAnimator(null);
      primary.setBackground(
          new RippleDrawable(
              ColorStateList.valueOf(INVERSE_RIPPLE),
              rounded(destructive ? DANGER : INK, 12, 0, 0),
              null));
      attachPressFeedback(primary);
      sheet.addView(primary, new LinearLayout.LayoutParams(-1, dp(50)));
      primary.setOnClickListener(
          v -> {
            if (primaryAction != null) primaryAction.run();
            dialog.dismiss();
          });
    }

    if (secondaryLabel != null) {
      Button secondary = new Button(this);
      secondary.setFilterTouchesWhenObscured(true);
      secondary.setText(secondaryLabel);
      secondary.setAllCaps(false);
      secondary.setTextSize(15);
      secondary.setTypeface(font(true));
      secondary.setTextColor(INK);
      secondary.setStateListAnimator(null);
      secondary.setBackground(
          new RippleDrawable(
              ColorStateList.valueOf(RIPPLE),
              rounded(SURFACE, 12, BORDER, Math.max(1, dp(1))),
              null));
      attachPressFeedback(secondary);
      LinearLayout.LayoutParams sLp = new LinearLayout.LayoutParams(-1, dp(50));
      sLp.topMargin = dp(10);
      sheet.addView(secondary, sLp);
      secondary.setOnClickListener(
          v -> {
            if (secondaryAction != null) secondaryAction.run();
            dialog.dismiss();
          });
    }

    if (cancelLabel != null) {
      Button cancel = ghostButton(sheet, cancelLabel, MUTED);
      LinearLayout.LayoutParams cLp = new LinearLayout.LayoutParams(-1, dp(44));
      cLp.topMargin = dp(8);
      cancel.setLayoutParams(cLp);
      cancel.setOnClickListener(
          v -> {
            dialog.dismiss();
            if (cancelAction != null) cancelAction.run();
          });
    }

    ScrollView scroll = new ScrollView(this);
    scroll.addView(sheet);
    dialog.setContentView(scroll);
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
    loadColors();
    try {
      version = getPackageManager().getPackageInfo(getPackageName(), 0).versionName;
    } catch (android.content.pm.PackageManager.NameNotFoundException e) {
      throw new IllegalStateException(e);
    }

    loadTrusted();
    appContext = getApplicationContext();
    activeUI = this;
    watchWifi();
    ShareService.onStopRequested = () -> stopSession(appContext);
    Updates.cleanupCache(this, version);

    FrameLayout host = new FrameLayout(this);
    host.setBackgroundColor(BG);
    host.setOnApplyWindowInsetsListener(
        (v, insets) -> {
          Insets edges =
              insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
          v.setPadding(edges.left, edges.top, edges.right, edges.bottom);
          return insets;
        });

    gateView = buildPermissionGate();
    mainView = buildWorkspace();
    host.addView(gateView, new FrameLayout.LayoutParams(-1, -1));
    host.addView(mainView, new FrameLayout.LayoutParams(-1, -1));
    setContentView(host);
    mainHandler.postDelayed(
        () -> {
          if (ready
              && !autoUpdateChecked
              && !isDestroyed()
              && !isFinishing()
              && updateButton != null) {
            autoUpdateChecked = true;
            checkUpdates(updateButton, true);
          }
        },
        1500);

    Window window = getWindow();
    window.setStatusBarColor(BG);
    window.setNavigationBarColor(BG);
    WindowInsetsController controller = window.getInsetsController();
    if (controller != null) {
      int lightBars =
          WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
              | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
      controller.setSystemBarsAppearance(
          getResources().getConfiguration().isNightModeActive() ? 0 : lightBars, lightBars);
    }

    mainView.setVisibility(View.GONE);
  }

  Button accessRow(LinearLayout parent, String title, String explanation, Runnable request) {
    LinearLayout row = card(parent, 12);
    row.setOrientation(LinearLayout.HORIZONTAL);
    row.setGravity(Gravity.CENTER_VERTICAL);
    LinearLayout labels = new LinearLayout(this);
    labels.setOrientation(LinearLayout.VERTICAL);
    row.addView(labels, new LinearLayout.LayoutParams(0, -2, 1));
    text(labels, title, 15, INK, true);
    text(labels, explanation, 13, SECONDARY, false).setLineSpacing(dp(2), 1);
    Button action = ghostButton(row, "Allow", INK);
    action.setMinimumHeight(dp(48));
    action.setOnClickListener(v -> request.run());
    return action;
  }

  void openSettings(String action, String fallback) {
    try {
      startActivity(new Intent(action, Uri.parse("package:" + getPackageName())));
    } catch (ActivityNotFoundException e) {
      try {
        startActivity(new Intent(fallback));
      } catch (ActivityNotFoundException missing) {
        notice("Open Lightspeed in Android Settings.");
      }
    }
  }

  void requestBackground() {
    openSettings(
        Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
        Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS);
  }

  View buildPermissionGate() {
    ScrollView scroll = new ScrollView(this);
    scroll.setVerticalScrollBarEnabled(false);
    scroll.setFillViewport(true);
    LinearLayout gate = new LinearLayout(this);
    gate.setOrientation(LinearLayout.VERTICAL);
    gate.setGravity(Gravity.CENTER_VERTICAL);
    gate.setPadding(dp(18), dp(24), dp(18), dp(24));
    scroll.addView(gate);
    ImageView logo = new ImageView(this);
    logo.setImageResource(R.mipmap.lightspeed);
    gate.addView(logo, new LinearLayout.LayoutParams(dp(48), dp(48)));
    text(gate, "Set up Lightspeed", 26, INK, true).setPadding(0, dp(16), 0, dp(6));
    text(
            gate,
            "Only file access is required. Choose which other features to enable.",
            14,
            SECONDARY,
            false)
        .setPadding(0, 0, 0, dp(8));
    filesAccess =
        accessRow(
            gate,
            "All files access",
            "Browse and transfer files in shared storage.",
            () ->
                openSettings(
                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                    Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION));
    notificationsAccess =
        accessRow(
            gate,
            "Notifications",
            "See sharing status and stop transfers.",
            () -> {
              if (Build.VERSION.SDK_INT >= 33) {
                if (getSharedPreferences("Main", 0).getBoolean("askedNotifications", false)
                    && !shouldShowRequestPermissionRationale(
                        android.Manifest.permission.POST_NOTIFICATIONS)) {
                  openSettings(
                      Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Settings.ACTION_SETTINGS);
                } else {
                  getSharedPreferences("Main", 0)
                      .edit()
                      .putBoolean("askedNotifications", true)
                      .apply();
                  requestPermissions(
                      new String[] {android.Manifest.permission.POST_NOTIFICATIONS}, 100);
                }
              }
            });
    batteryAccess =
        accessRow(
            gate,
            "Background activity",
            "Keep sharing when the screen locks. May use more battery.",
            this::requestBackground);
    finishSetup = ghostButton(gate, "Continue", SURFACE);
    finishSetup.setTextSize(16);
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, dp(52));
    lp.topMargin = dp(20);
    finishSetup.setLayoutParams(lp);
    finishSetup.setBackground(rounded(INK, 14, 0, 0));
    finishSetup.setOnClickListener(
        v -> {
          if (!Environment.isExternalStorageManager()) {
            filesAccess.performClick();
            return;
          }
          getSharedPreferences("Main", 0).edit().putBoolean("setupComplete", true).apply();
          syncAccessGate();
        });
    return scroll;
  }

  View buildWorkspace() {
    ScrollView scroll = new ScrollView(this);
    scroll.setBackgroundColor(BG);
    scroll.setVerticalScrollBarEnabled(false);
    scroll.setFillViewport(true);

    LinearLayout root = new LinearLayout(this);
    root.setOrientation(LinearLayout.VERTICAL);
    root.setLayoutTransition(new LayoutTransition());
    root.setPadding(dp(16), dp(18), dp(16), dp(32));
    scroll.addView(root);

    // Clean minimal header — no version pill, no status pill clutter.
    LinearLayout header = new LinearLayout(this);
    header.setGravity(Gravity.CENTER_VERTICAL);
    header.setPadding(dp(2), dp(2), dp(2), dp(8));
    root.addView(header, new LinearLayout.LayoutParams(-1, -2));

    ImageView logo = new ImageView(this);
    logo.setImageResource(R.mipmap.lightspeed);
    logo.setClipToOutline(true);
    logo.setOutlineProvider(
        new ViewOutlineProvider() {
          public void getOutline(View view, Outline outline) {
            outline.setRoundRect(0, 0, view.getWidth(), view.getHeight(), dp(10));
          }
        });
    LinearLayout.LayoutParams logoLp = new LinearLayout.LayoutParams(dp(36), dp(36));
    logoLp.rightMargin = dp(12);
    header.addView(logo, logoLp);

    TextView brand = text(header, "Lightspeed", 21, INK, true);
    brand.setLetterSpacing(-0.025f);
    brand.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1));
    LinearLayout statusLine = new LinearLayout(this);
    statusLine.setGravity(Gravity.CENTER_VERTICAL);
    statusLine.setPadding(dp(10), dp(6), dp(10), dp(6));
    statusLine.setBackground(rounded(SURFACE_MUTED, 99, 0, 0));
    header.addView(statusLine);
    statusDot = new View(this);
    statusDot.setBackground(rounded(MUTED, 99, 0, 0));
    LinearLayout.LayoutParams sdLp = new LinearLayout.LayoutParams(dp(6), dp(6));
    sdLp.rightMargin = dp(6);
    statusLine.addView(statusDot, sdLp);
    statusDotText = text(statusLine, "Off", 12, SECONDARY, true);

    // Primary control card
    LinearLayout panel = card(root, 12);
    status = text(panel, "", 22, INK, true);
    status.setLetterSpacing(-0.025f);

    details = text(panel, "", 14, SECONDARY, false);
    details.setLineSpacing(dp(3), 1f);
    LinearLayout.LayoutParams detLp = new LinearLayout.LayoutParams(-1, -2);
    detLp.topMargin = dp(6);
    details.setLayoutParams(detLp);

    ipLine = new TextView(this);
    ipLine.setTextSize(13.5f);
    ipLine.setTextColor(INK);
    ipLine.setTypeface(Typeface.MONOSPACE);
    ipLine.setTextIsSelectable(true);
    ipLine.setCompoundDrawablesRelativeWithIntrinsicBounds(
        symbol(R.drawable.ic_wifi, SECONDARY), null, null, null);
    ipLine.setCompoundDrawablePadding(dp(9));

    LinearLayout.LayoutParams ipLp = new LinearLayout.LayoutParams(-1, -2);
    ipLp.topMargin = dp(14);
    panel.addView(ipLine, ipLp);
    ipLine.setVisibility(View.GONE);

    toggle = new Button(this);
    toggle.setStateListAnimator(null);
    toggle.setElevation(0);
    toggle.setMinimumHeight(dp(50));
    toggle.setPadding(dp(12), dp(12), dp(12), dp(12));
    toggle.setAllCaps(false);
    toggle.setTextSize(15);
    toggle.setLetterSpacing(-0.01f);
    toggle.setTypeface(font(true));
    attachPressFeedback(toggle);
    LinearLayout.LayoutParams tgLp = new LinearLayout.LayoutParams(-1, -2);
    tgLp.topMargin = dp(18);
    panel.addView(toggle, tgLp);
    toggle.setOnClickListener(
        v -> {
          if (sharing) stop();
          else start();
        });

    CheckBox readOnlyMode = new CheckBox(this);
    readOnlyMode.setText("Read-only over Wi-Fi");
    readOnlyMode.setTextColor(INK);
    readOnlyMode.setChecked(readOnly());
    readOnlyMode.setOnCheckedChangeListener(
        (button, checked) -> {
          getSharedPreferences("Main", 0).edit().putBoolean("readOnly", checked).apply();
          if (sharing) {
            stop();
            notice("Sharing stopped. Start again to use the new access setting.");
          }
        });
    panel.addView(readOnlyMode, new LinearLayout.LayoutParams(-1, -2));

    // Subtle background battery exemption row (only shown when battery optimization is still on)
    LinearLayout bat = card(root, 12);
    LinearLayout batRow = new LinearLayout(this);
    batRow.setGravity(Gravity.CENTER_VERTICAL);
    bat.addView(batRow, new LinearLayout.LayoutParams(-1, -2));
    LinearLayout batText = new LinearLayout(this);
    batText.setOrientation(LinearLayout.VERTICAL);
    batRow.addView(batText, new LinearLayout.LayoutParams(0, -2, 1));
    text(batText, "Keep active in background", 14, INK, true);
    text(batText, "Allow unrestricted battery use", 12, MUTED, false);
    Button batBtn = ghostButton(batRow, "Allow", INK);
    batBtn.setOnClickListener(v -> requestBackground());
    batteryRow = bat;

    // Live active transfer card (visible strictly during active transfers!)
    LinearLayout live = card(root, 14);
    live.setVisibility(View.GONE);
    text(live, "Active transfer", 12, MUTED, true).setLetterSpacing(0.03f);
    liveTitle = text(live, "", 16, INK, true);
    liveTitle.setLetterSpacing(-0.015f);
    LinearLayout.LayoutParams ltLp = new LinearLayout.LayoutParams(-1, -2);
    ltLp.topMargin = dp(6);
    liveTitle.setLayoutParams(ltLp);
    liveMeta = text(live, "", 12, SECONDARY, false);
    liveMeta.setFontFeatureSettings("tnum");

    LinearLayout barTrack = new LinearLayout(this);
    barTrack.setOrientation(LinearLayout.HORIZONTAL);
    barTrack.setBackground(rounded(BORDER, 99, 0, 0));
    barTrack.setClipToOutline(true);
    barTrack.setOutlineProvider(
        new ViewOutlineProvider() {
          public void getOutline(View view, Outline outline) {
            outline.setRoundRect(0, 0, view.getWidth(), view.getHeight(), dp(99));
          }
        });
    LinearLayout.LayoutParams barLp = new LinearLayout.LayoutParams(-1, dp(5));
    barLp.topMargin = dp(10);
    live.addView(barTrack, barLp);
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
    live.addView(statsRow, srLp);
    usbStat = text(statsRow, "USB  —", 12, SECONDARY, false);
    usbStat.setFontFeatureSettings("tnum");
    usbStat.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
    wifiStat = text(statsRow, "Wi-Fi  —", 12, MUTED, false);
    wifiStat.setFontFeatureSettings("tnum");
    wifiStat.setGravity(Gravity.END);
    wifiStat.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
    liveCard = live;

    // Trusted Macs card
    LinearLayout trustCard = card(root, 14);
    LinearLayout trustHeader = new LinearLayout(this);
    trustHeader.setGravity(Gravity.CENTER_VERTICAL);
    trustCard.addView(trustHeader, new LinearLayout.LayoutParams(-1, -2));
    TextView trustTitle = text(trustHeader, "Trusted Macs", 15, INK, true);
    trustTitle.setLetterSpacing(-0.015f);
    trustTitle.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1));
    revokeAll = ghostButton(trustHeader, "Revoke all", DANGER);
    revokeAll.setOnClickListener(
        v ->
            showSheet(
                "Revoke all trusted Macs?",
                "Every Mac will need your approval again over Wi-Fi.",
                "Revoke all",
                () -> {
                  trustedHosts = new JSONArray();
                  saveTrusted();
                  showTrusted();
                  Server active = server;
                  if (active != null) active.revokeSessions();
                },
                null,
                null,
                "Cancel",
                null,
                true));
    trustedList = new LinearLayout(this);
    trustedList.setOrientation(LinearLayout.VERTICAL);
    LinearLayout.LayoutParams tlLp = new LinearLayout.LayoutParams(-1, -2);
    trustCard.setPadding(dp(18), dp(12), dp(18), dp(8));
    trustHeader.setMinimumHeight(dp(32));
    trustCard.addView(trustedList, tlLp);
    showTrusted();

    // Transfer history card
    LinearLayout history = card(root, 14);
    LinearLayout histHeader = new LinearLayout(this);
    histHeader.setGravity(Gravity.CENTER_VERTICAL);
    history.addView(histHeader, new LinearLayout.LayoutParams(-1, -2));
    TextView histTitle = text(histHeader, "Recent transfers", 15, INK, true);
    histTitle.setLetterSpacing(-0.015f);
    histTitle.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1));
    clear = ghostButton(histHeader, "Clear", MUTED);
    clear.setOnClickListener(
        v ->
            showSheet(
                "Clear transfer history?",
                "Clears the list only. Your files stay untouched on both devices.",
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
    history.setPadding(dp(18), dp(12), dp(18), dp(8));
    histHeader.setMinimumHeight(dp(32));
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

    // Minimal footer: Check for updates + quiet version text
    LinearLayout footer = new LinearLayout(this);
    footer.setGravity(Gravity.CENTER);
    LinearLayout.LayoutParams fLp = new LinearLayout.LayoutParams(-1, -2);
    fLp.topMargin = dp(20);
    root.addView(footer, fLp);
    updateButton = ghostButton(footer, "Check for updates", SECONDARY);
    updateButton.setOnClickListener(v -> checkUpdates(updateButton, false));
    TextView ver = text(footer, "·  " + version, 12, MUTED, false);
    ver.setFontFeatureSettings("tnum");
    ver.setPadding(dp(4), 0, 0, 0);

    return scroll;
  }

  void accessState(Button button, boolean granted) {
    button.setText(granted ? "Allowed" : "Allow");
    button.setTextColor(granted ? LIVE : INK);
    button.setEnabled(!granted);
  }

  void syncAccessGate() {
    boolean files = Environment.isExternalStorageManager();
    SharedPreferences prefs = getSharedPreferences("Main", 0);
    if (!files && sharing) stopSession(this);
    ready = files && prefs.getBoolean("setupComplete", false);
    gateView.setVisibility(ready ? View.GONE : View.VISIBLE);
    mainView.setVisibility(ready ? View.VISIBLE : View.GONE);
    if (!ready) {
      accessState(filesAccess, files);
      ((View) notificationsAccess.getParent())
          .setVisibility(Build.VERSION.SDK_INT >= 33 ? View.VISIBLE : View.GONE);
      accessState(
          notificationsAccess,
          Build.VERSION.SDK_INT < 33
              || checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)
                  == android.content.pm.PackageManager.PERMISSION_GRANTED);
      accessState(
          batteryAccess,
          getSystemService(PowerManager.class).isIgnoringBatteryOptimizations(getPackageName()));
      finishSetup.setText(files ? "Continue" : "Allow file access");
      return;
    }
    updateBatteryRow();
    if (server != null) showRunningState();
    else if (sharing) waitingForWifi();
    else idle();
    handleShareIntent(getIntent());
    restoreSharing();
  }

  void updateBatteryRow() {
    if (batteryRow == null) return;
    PowerManager pm = getSystemService(PowerManager.class);
    boolean unrestricted = pm != null && pm.isIgnoringBatteryOptimizations(getPackageName());
    batteryRow.setVisibility(unrestricted ? View.GONE : View.VISIBLE);
  }

  protected void onNewIntent(Intent intent) {
    super.onNewIntent(intent);
    setIntent(intent);
    if (ready && Environment.isExternalStorageManager()) handleShareIntent(intent);
  }

  void handleShareIntent(Intent intent) {
    if (intent == null) return;
    String action = intent.getAction();
    if (!Intent.ACTION_SEND.equals(action) && !Intent.ACTION_SEND_MULTIPLE.equals(action)) return;
    intent.setAction(Intent.ACTION_MAIN);
    showSheet(
        "Share with Lightspeed?",
        "Send these items to a connected Mac or queue them for the next connection.",
        "Share",
        () -> acceptShare(intent, action),
        null,
        null,
        "Cancel",
        null,
        false);
  }

  void acceptShare(Intent intent, String action) {
    ArrayList<Uri> uris = new ArrayList<>();
    if (Intent.ACTION_SEND.equals(action)) {
      Object single = intent.getParcelableExtra(Intent.EXTRA_STREAM);
      if (single instanceof Uri) uris.add((Uri) single);
    } else {
      ArrayList<?> list = intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM);
      if (list != null) for (Object item : list) if (item instanceof Uri) uris.add((Uri) item);
    }
    if (shareImport != null) {
      notice("Another share is being imported.");
      return;
    }
    if (uris.size() > MAX_SHARE_ITEMS) {
      notice("Share up to 100 items at a time.");
      return;
    }
    if (uris.isEmpty()) {
      notice("Only files can be shared right now.");
      return;
    }
    if (!Environment.isExternalStorageManager()) {
      notice("Allow file access first, then share again.");
      return;
    }
    CancellationSignal cancel = new CancellationSignal();
    shareImport = cancel;
    importSheet =
        showSheet(
            "Importing shared files",
            "Up to 8 GiB per share. Completed files stay in Downloads/Lightspeed.",
            null,
            null,
            null,
            null,
            "Cancel import",
            cancel::cancel,
            false);
    importSheet.setOnCancelListener(dialog -> cancel.cancel());
    new Thread(() -> importFiles(uris, cancel)).start();
  }

  void importFiles(List<Uri> uris, CancellationSignal cancel) {
    File dir =
        new File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
            "Lightspeed");
    int queued = 0;
    long remaining = MAX_SHARE_BYTES;
    String failure = null;
    byte[] buffer = new byte[131072];
    try {
      if (!dir.isDirectory() && !dir.mkdirs()) throw new IOException();
      for (Uri uri : uris) {
        cancel.throwIfCanceled();
        if (!"content".equals(uri.getScheme()) || ApkProvider.AUTHORITY.equals(uri.getAuthority()))
          continue;
        String name = queryDisplayName(uri, cancel);
        if (name == null || name.isEmpty() || name.equals(".") || name.equals(".."))
          name = "shared-" + System.currentTimeMillis();
        name = name.replace('/', '_').replace('\\', '_').replace('\0', '_');
        File partial = File.createTempFile(".import-", ".part", dir);
        try {
          try (AssetFileDescriptor descriptor =
              getContentResolver().openAssetFileDescriptor(uri, "r", cancel)) {
            if (descriptor == null) throw new IOException();
            if (descriptor.getLength() > remaining) throw new EOFException();
            try (InputStream in = descriptor.createInputStream();
                OutputStream out = new FileOutputStream(partial)) {
              cancel.setOnCancelListener(
                  () -> {
                    try {
                      in.close();
                    } catch (IOException ignored) {
                    }
                  });
              long untilStorageCheck = 0;
              for (; ; ) {
                cancel.throwIfCanceled();
                int n = in.read(buffer);
                if (n < 0) break;
                if (n > remaining) throw new EOFException();
                if (untilStorageCheck < n) {
                  untilStorageCheck =
                      Math.min(
                          8L * 1024 * 1024,
                          new StatFs(dir.getPath()).getAvailableBytes() - STORAGE_RESERVE);
                }
                if (untilStorageCheck < n) throw new IOException();
                out.write(buffer, 0, n);
                remaining -= n;
                untilStorageCheck -= n;
              }
            } finally {
              cancel.setOnCancelListener(null);
            }
          }
          cancel.throwIfCanceled();
          File target = uniqueFile(dir, name);
          Files.move(partial.toPath(), target.toPath());
          changed(target);
          Server.enqueueShare("Download/Lightspeed/" + target.getName());
          completed(target.getName(), true, target.length());
          queued++;
        } finally {
          partial.delete();
        }
      }
    } catch (EOFException e) {
      failure = "Share exceeds the 8 GiB limit.";
    } catch (Exception e) {
      failure = "Import stopped. Check file access and available space.";
    } finally {
      int count = queued;
      String reason = cancel.isCanceled() ? "Import cancelled." : failure;
      mainHandler.post(
          () -> {
            if (shareImport != cancel) return;
            shareImport = null;
            importSheet.dismiss();
            importSheet = null;
            if (isDestroyed() || isFinishing()) return;
            String summary = count + (count == 1 ? " item" : " items") + " queued.";
            if (reason != null) notice(reason + " " + summary);
            else if (count == 0) notice("Couldn’t read the shared files.");
            else
              notice(
                  summary
                      + (server == null
                          ? " Start sharing or connect USB."
                          : " Sending to your Mac."));
          });
    }
  }

  String queryDisplayName(Uri uri, CancellationSignal cancel) {
    try (Cursor c =
        getContentResolver()
            .query(uri, new String[] {OpenableColumns.DISPLAY_NAME}, null, null, null, cancel)) {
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
          new JSONArray(getSharedPreferences("trusted_hosts_v2", 0).getString("hosts", "[]"));
    } catch (JSONException e) {
      trustedHosts = new JSONArray();
    }
    refreshTrustedHashes();
  }

  void refreshTrustedHashes() {
    Set<String> hashes = new HashSet<>();
    for (int i = 0; i < trustedHosts.length(); i++) {
      JSONObject item = trustedHosts.optJSONObject(i);
      if (item != null) hashes.add(item.optString("hash", "").toLowerCase(Locale.US));
    }
    trustedHashes = Collections.unmodifiableSet(hashes);
  }

  synchronized void saveTrusted() {
    refreshTrustedHashes();
    getSharedPreferences("trusted_hosts_v2", 0)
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

  public boolean isTrusted(String tokenHash) {
    byte[] candidate = Server.utf(tokenHash.toLowerCase(Locale.US));
    for (String stored : trustedHashes) {
      if (stored.length() == 64 && MessageDigest.isEqual(Server.utf(stored), candidate))
        return true;
    }
    return false;
  }

  void showTrusted() {
    trustedList.removeAllViews();
    int count = trustedHosts.length();
    revokeAll.setVisibility(count >= 2 ? View.VISIBLE : View.GONE);
    if (count == 0) {
      TextView empty =
          text(trustedList, "Approve a Mac over Wi-Fi to add it here.", 13, MUTED, false);
      empty.setPadding(0, dp(2), 0, dp(10));
      return;
    }
    for (int i = 0; i < count; i++) {
      JSONObject item = trustedHosts.optJSONObject(i);
      if (item == null) continue;
      final int idx = i;
      LinearLayout row = new LinearLayout(this);
      row.setGravity(Gravity.CENTER_VERTICAL);
      ImageView mac = new ImageView(this);
      mac.setImageDrawable(symbol(R.drawable.ic_mac, SECONDARY));
      LinearLayout.LayoutParams macLp = new LinearLayout.LayoutParams(dp(24), dp(24));
      macLp.rightMargin = dp(10);
      row.addView(mac, macLp);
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
            Server active = server;
            if (active != null) active.revokeSessions();
            showTrusted();
          });
      if (i < count - 1) {
        View divider = new View(this);
        divider.setBackgroundColor(BORDER);
        trustedList.addView(divider, new LinearLayout.LayoutParams(-1, 1));
      }
    }
  }

  public void onActivity() {
    // ShareService holds the wake & Wi-Fi locks continuously while sharing is enabled.
  }

  void checkUpdates(Button button) {
    checkUpdates(button, false);
  }

  void checkUpdates(Button button, boolean silent) {
    if (!silent) {
      button.setEnabled(false);
      button.setText("Checking…");
    }
    new Thread(
            () -> {
              try {
                Updates update = Updates.latest(version);
                runOnUiThread(
                    () -> {
                      if (!silent) {
                        button.setEnabled(true);
                        button.setText("Check for updates");
                      }
                      if (isDestroyed() || isFinishing()) return;
                      if (update == null) {
                        if (!silent) notice("Lightspeed is up to date.");
                        return;
                      }
                      if (silent && liveCard != null && liveCard.getVisibility() == View.VISIBLE) {
                        return;
                      }
                      showSheet(
                          "Update to " + update.version,
                          update.summary.isEmpty() ? "" : "What’s new\n\n" + update.summary,
                          "Update now",
                          () -> downloadAndInstall(update, button),
                          "Release notes",
                          () -> {
                            try {
                              startActivity(new Intent(Intent.ACTION_VIEW, update.releaseUrl));
                            } catch (ActivityNotFoundException e) {
                              notice("No browser available to open release notes.");
                            }
                          },
                          "Later",
                          null,
                          false);
                    });
              } catch (Exception e) {
                runOnUiThread(
                    () -> {
                      if (!silent) {
                        button.setEnabled(true);
                        button.setText("Check for updates");
                        notice("Couldn’t check for updates. " + e.getMessage());
                      }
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
                                button.setText("Downloading " + pct + "%");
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
      notice("Update file missing. Check again.");
      return;
    }
    if (!getPackageManager().canRequestPackageInstalls()) {
      pendingInstall = true;
      showSheet(
          "Allow app updates",
          "Enable “Allow from this source” once so Lightspeed can update itself automatically.",
          "Open Settings",
          () ->
              startActivity(
                  new Intent(
                      Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                      Uri.parse("package:" + getPackageName()))),
          null,
          null,
          "Cancel",
          () -> {
            pendingInstall = false;
            apk.delete();
          },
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
      empty.setPadding(0, dp(2), 0, dp(10));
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
      row.setPadding(0, dp(10), 0, dp(10));
      records.addView(row);

      ImageView icon = new ImageView(this);
      icon.setImageDrawable(symbol(R.drawable.ic_arrow, sent ? SECONDARY : LIVE));
      icon.setRotation(sent ? 45 : 225);
      icon.setPadding(dp(6), dp(6), dp(6), dp(6));
      icon.setBackground(rounded(SURFACE_MUTED, 99, 0, 0));
      LinearLayout.LayoutParams icLp = new LinearLayout.LayoutParams(dp(30), dp(30));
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
        divider.setBackgroundColor(BORDER);
        records.addView(divider, new LinearLayout.LayoutParams(-1, 1));
      }
    }
  }

  public void onResume() {
    super.onResume();
    resumed = true;
    activeUI = this;
    syncAccessGate();
    if (pendingInstall && getPackageManager().canRequestPackageInstalls()) {
      installDownloadedUpdate();
    }
  }

  void showRunningState() {
    String ip = activeIP != null ? activeIP : "";
    statusDot.setBackground(rounded(LIVE, 99, 0, 0));
    statusDotText.setText("Active");
    ipLine.setVisibility(View.VISIBLE);
    ipLine.setText(ip);
    toggle.setEnabled(true);
    stylePrimaryButton(true);
    status.setText("Ready to transfer");
    String pin = fingerprint;
    String id = pin == null ? "" : "Phone ID " + pin.substring(pin.length() - 6) + " · ";
    details.setText(id + "Trusted Macs can connect in the background.");
  }

  void idle() {
    liveCard.setVisibility(View.GONE);
    ipLine.setVisibility(View.GONE);
    statusDot.setBackground(rounded(MUTED, 99, 0, 0));
    statusDotText.setText("Off");
    toggle.setEnabled(true);
    stylePrimaryButton(false);
    status.setText("Connect your Mac");
    details.setText(
        "Use the same Wi-Fi network on both devices. Connect USB for faster transfers.");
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

  static boolean sharing;
  static Main sessionOwner;
  static ConnectivityManager.NetworkCallback wifiCallback;
  static NsdManager.RegistrationListener registration;

  @Override
  public void onPause() {
    resumed = false;
    super.onPause();
  }

  void watchWifi() {
    if (wifiCallback != null) return;
    wifiCallback = new WifiWatcher();
    appContext
        .getSystemService(ConnectivityManager.class)
        .registerNetworkCallback(
            new NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .build(),
            wifiCallback);
  }

  static final class WifiWatcher extends ConnectivityManager.NetworkCallback {
    void changed() {
      mainHandler.post(
          () -> {
            Main owner = activeUI != null ? activeUI : sessionOwner;
            if (owner != null) owner.restoreSharing();
          });
    }

    public void onLinkPropertiesChanged(Network n, LinkProperties p) {
      changed();
    }

    public void onLost(Network n) {
      changed();
    }
  }

  void waitingForWifi() {
    idle();
    stylePrimaryButton(true);
    status.setText(starting ? "Starting…" : "Waiting for Wi-Fi");
    statusDotText.setText("Paused");
    details.setText("Sharing resumes when a private Wi-Fi connection is available.");
  }

  void restoreSharing() {
    if (!Environment.isExternalStorageManager()) {
      if (sharing) stopSession(appContext);
      return;
    }
    if (starting) return;
    InetAddress ip = null;
    try {
      ip = address();
    } catch (Exception ignored) {
    }
    if (!sharing) {
      if (ready
          && resumed
          && ip != null
          && trustedHosts.length() > 0
          && getSharedPreferences("Main", 0).getBoolean("resumeSharing", true)) start();
      return;
    }
    if (ip != null && ip.getHostAddress().equals(activeIP)) return;
    if (server != null) closeListener(appContext, false);
    if (ip != null) bindServer(ip);
    else {
      ShareService.update(appContext, "Waiting for Wi-Fi");
      if (activeUI != null) activeUI.waitingForWifi();
    }
  }

  void advertise() {
    NsdServiceInfo info = new NsdServiceInfo();
    info.setServiceName("Lightspeed");
    info.setServiceType("_lightspeed._tcp.");
    info.setPort(48371);
    registration =
        new NsdManager.RegistrationListener() {
          public void onServiceRegistered(NsdServiceInfo info) {}

          public void onServiceUnregistered(NsdServiceInfo info) {}

          public void onRegistrationFailed(NsdServiceInfo info, int error) {}

          public void onUnregistrationFailed(NsdServiceInfo info, int error) {}
        };
    try {
      appContext
          .getSystemService(NsdManager.class)
          .registerService(info, NsdManager.PROTOCOL_DNS_SD, registration);
    } catch (RuntimeException ignored) {
      registration = null;
    }
  }

  void start() {
    if (!ready || sharing || !Environment.isExternalStorageManager()) return;
    try {
      ShareService.start(appContext, "Starting…");
    } catch (RuntimeException e) {
      notice("Couldn’t start background sharing.");
      return;
    }
    sharing = true;
    bindRetries = 0;
    sessionOwner = this;
    getSharedPreferences("Main", 0).edit().putBoolean("resumeSharing", true).apply();
    restoreSharing();
  }

  void bindServer(InetAddress ip) {
    int gen = ++generation;
    starting = true;
    if (activeUI != null) activeUI.waitingForWifi();
    Context ctx = getApplicationContext();
    new Thread(
            () -> {
              try {
                KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
                ks.load(null);
                if (!ks.containsAlias("lightspeed")) {
                  KeyPairGenerator g = KeyPairGenerator.getInstance("EC", "AndroidKeyStore");
                  g.initialize(
                      new KeyGenParameterSpec.Builder(
                              "lightspeed",
                              KeyProperties.PURPOSE_SIGN | KeyProperties.PURPOSE_VERIFY)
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
                                .digest(ks.getCertificate("lightspeed").getEncoded()))
                        .toUpperCase(Locale.US);
                fingerprint = pin;
                KeyManagerFactory km =
                    KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());
                km.init(ks, null);
                SSLContext tls = SSLContext.getInstance("TLS");
                tls.init(km.getKeyManagers(), null, null);
                File rootDir = Environment.getExternalStorageDirectory();
                File f =
                    new File(rootDir, "Download/Lightspeed-Link-" + UUID.randomUUID() + ".txt");
                Server s = new Server(tls, ip, rootDir, Build.MODEL, f.getName(), this);
                try (FileOutputStream stream = new FileOutputStream(f)) {
                  stream.write(
                      Server.utf(
                          "LIGHTSPEED2\n" + ip.getHostAddress() + "\n" + pin + "\n" + f.getName()));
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
                      starting = false;
                      bindRetries = 0;
                      marker = f;
                      server = s;
                      activeIP = ip.getHostAddress();
                      advertise();
                      ShareService.update(ctx, "Wi-Fi · " + activeIP + " · Ready");
                      Main ui = activeUI;
                      if (ui != null && !ui.isDestroyed() && !ui.isFinishing()) {
                        ui.showRunningState();
                      }
                      restoreSharing();
                    });
                s.serve();
              } catch (Exception e) {
                mainHandler.post(
                    () -> {
                      if (gen != generation) return;
                      starting = false;
                      // The old address can disappear while TLS and the listener are starting.
                      // Retry transient socket errors without restarting a stopped session.
                      if (sharing && e instanceof SocketException && bindRetries < 4) {
                        long delay = 2000L << bindRetries++;
                        ShareService.update(ctx, "Waiting for Wi-Fi");
                        mainHandler.postDelayed(
                            () -> {
                              if (sharing && gen == generation) restoreSharing();
                            },
                            delay);
                        return;
                      }
                      sharing = false;
                      sessionOwner = null;
                      ShareService.stop(ctx);
                      Main ui = activeUI;
                      if (ui != null && !ui.isDestroyed() && !ui.isFinishing()) {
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
            ui.statusDotText.setText("USB + Wi-Fi");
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
              || !ui.resumed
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
                      + " on your Mac. "
                      + (ui.readOnly()
                          ? "Wi-Fi access can read all shared storage."
                          : "Wi-Fi access can read, change and delete files throughout shared"
                              + " storage.")
                      + " Trusted Macs reconnect silently with the current access setting.",
                  "Trust this Mac",
                  () -> {
                    if (gen != generation || !ui.resumed || ui != activeUI || server == null)
                      return;
                    ui.trustToken(token, displayHost);
                    ok[0] = true;
                    ui.status.setText("Connected to " + displayHost);
                  },
                  "Allow once",
                  () -> {
                    if (gen != generation || !ui.resumed || ui != activeUI || server == null)
                      return;
                    ok[0] = true;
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

  private final Runnable hideLive =
      () -> {
        if (liveCard != null) liveCard.setVisibility(View.GONE);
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
          String note =
              phase.equals("ready")
                  ? (hasUSB ? "USB + Wi-Fi connected" : "Wi-Fi connected")
                  : (phase.equals("verify")
                          ? "Verifying"
                          : phase.equals("done")
                              ? "Verified"
                              : phase.equals("send") ? "Receiving" : "Sending")
                      + " · "
                      + (usb + wifi == 0 ? "Starting" : mode);
          if (ctx != null
              && (phase.equals("ready") || phase.equals("done") || phase.equals("verify"))) {
            ShareService.update(ctx, note);
          }
          Main ui = activeUI;
          if (ui == null || ui.isDestroyed() || ui.isFinishing()) return;
          ui.statusDotText.setText(hasUSB ? "USB + Wi-Fi" : "Active");
          if (phase.equals("ready")) {
            mainHandler.removeCallbacks(ui.hideLive);
            mainHandler.postDelayed(ui.hideLive, 1500);
            return;
          }
          mainHandler.removeCallbacks(ui.hideLive);
          ui.liveCard.setVisibility(View.VISIBLE);
          ui.liveTitle.setText(note);
          ui.liveMeta.setText(
              chunksTotal > 1 ? chunksDone + " of " + chunksTotal + " segments" : "Transferring");
          if (usb + wifi > 0) {
            ui.usbStat.setText("USB  " + ui.amount(usb));
            ui.wifiStat.setText("Wi-Fi  " + ui.amount(wifi));
            ui.updateSplitBar(usb, wifi);
          }
          if (phase.equals("done")) {
            mainHandler.postDelayed(ui.hideLive, 2500);
          }
        });
  }

  public void changedBatch(java.util.List<File> files) {
    Context ctx = appContext != null ? appContext : this;
    String[] paths = new String[files.size()];
    for (int i = 0; i < paths.length; i++) paths[i] = files.get(i).getPath();
    MediaScannerConnection.scanFile(ctx, paths, null, null);
  }

  public void changed(File file) {
    Context ctx = appContext != null ? appContext : this;
    MediaScannerConnection.scanFile(ctx, new String[] {file.getPath()}, null, null);
  }

  static void closeListener(Context ctx) {
    closeListener(ctx, false);
  }

  static void closeListener(Context ctx, boolean notifyStopped) {
    generation++;
    starting = false;
    if (registration != null) {
      try {
        ctx.getSystemService(NsdManager.class).unregisterService(registration);
      } catch (RuntimeException ignored) {
      }
      registration = null;
    }
    Server old = server;
    server = null;
    activeIP = null;
    if (old != null) new Thread(notifyStopped ? old::closeByUser : old::close).start();
    File oldMarker = marker;
    marker = null;
    if (oldMarker != null) {
      oldMarker.delete();
      if (ctx != null) {
        MediaScannerConnection.scanFile(ctx, new String[] {oldMarker.getPath()}, null, null);
      }
    }
  }

  static void stopSession(Context ctx) {
    ctx.getSharedPreferences("Main", 0).edit().putBoolean("resumeSharing", false).apply();
    endSharing(ctx);
  }

  static void endSharing(Context ctx) {
    sharing = false;
    sessionOwner = null;
    closeListener(ctx, true);
    ShareService.stop(ctx);
    mainHandler.post(
        () -> {
          Main ui = activeUI;
          if (!sharing && ui != null && !ui.isDestroyed() && !ui.isFinishing()) {
            ui.idle();
          }
        });
  }

  void stop() {
    stopSession(getApplicationContext());
  }

  public void onDestroy() {
    if (shareImport != null) {
      shareImport.cancel();
      importSheet.dismiss();
      shareImport = null;
      importSheet = null;
    }
    if (activeUI == this) activeUI = null;
    super.onDestroy();
  }
}
