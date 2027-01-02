package local.lightspeed;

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
      SHEET_BG,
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
    SHEET_BG = getColor(R.color.sheet_bg);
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
  ImageView filesCheck, notificationsCheck, batteryCheck;
  boolean ready, resumed;
  static volatile boolean starting;
  static int bindRetries;
  // UI edits happen on the main thread. Server workers read an immutable snapshot
  // shared across activity recreation, including immediately after revocation.
  static volatile Set<String> trustedHashes = Collections.emptySet();
  JSONArray trustedHosts;
  TextView statusDotText, status, details, ipLine;
  TextView deviceIdValue, modeValue;
  TextView trustedCountValue, transfersCountValue;
  View statusDot, liveCard, batteryRow;
  Motion.Bar liveBar;
  Motion.Pulse pulse;
  View beaconDisc;
  ImageView beaconIcon;
  TextView batteryStateValue;
  LinearLayout records, trustedList;
  Button toggle, more, revokeAll;
  View clear;
  View tabShare, tabHistory, tabSettings;
  final ImageView[] navIcons = new ImageView[3];
  final TextView[] navLabels = new TextView[3];
  final View[] navPills = new View[3];
  android.window.OnBackInvokedCallback backToShare;
  int activeTab;
  final AppUpdates updates = new AppUpdates(this);
  CancellationSignal shareImport;
  Dialog importSheet;
  Dialog askDialog, approvalDialog;
  Runnable askTimeout, approvalTimeout;
  static final int MAX_SHARE_ITEMS = 100;
  static final long MAX_SHARE_BYTES = 8L * 1024 * 1024 * 1024;
  static final long STORAGE_RESERVE = 128L * 1024 * 1024;
  static final int MAX_IMPORT_NAME_BYTES = 200;

  static boolean readOnlyPref(Context ctx) {
    return ctx != null && ctx.getSharedPreferences("Main", 0).getBoolean("readOnly", false);
  }

  public boolean readOnly() {
    return readOnlyPref(this);
  }

  String version;
  long versionCode;
  JSONArray entries;
  boolean expanded;

  static void dismissSafely(Dialog dialog) {
    if (dialog == null) return;
    try {
      if (dialog.isShowing()) dialog.dismiss();
    } catch (IllegalArgumentException | IllegalStateException ignored) {
    }
  }

  static void runOnMain(Runnable action) {
    if (Looper.myLooper() == Looper.getMainLooper()) action.run();
    else mainHandler.post(action);
  }

  static String sanitizeImportName(String raw, long nowMs) {
    String fallback = "shared-" + nowMs;
    if (raw == null) return fallback;
    StringBuilder out = new StringBuilder();
    for (int i = 0; i < raw.length(); i++) {
      char c = raw.charAt(i);
      if (c == '/' || c == '\\' || c == '\0') out.append('_');
      else if (c >= 32 && c != 127) out.append(c);
    }
    String name = out.toString().trim();
    if (name.isEmpty() || name.equals(".") || name.equals("..")) return fallback;
    byte[] utf8 = name.getBytes(java.nio.charset.StandardCharsets.UTF_8);
    if (utf8.length <= MAX_IMPORT_NAME_BYTES) return name;
    int dot = name.lastIndexOf('.');
    String ext = dot > 0 ? name.substring(dot) : "";
    if (ext.getBytes(java.nio.charset.StandardCharsets.UTF_8).length > 32) ext = "";
    String stem = ext.isEmpty() ? name : name.substring(0, dot);
    int budget =
        MAX_IMPORT_NAME_BYTES - ext.getBytes(java.nio.charset.StandardCharsets.UTF_8).length;
    StringBuilder truncated = new StringBuilder();
    int used = 0;
    for (int i = 0; i < stem.length(); ) {
      int cp = stem.codePointAt(i);
      int bytes =
          new String(Character.toChars(cp))
              .getBytes(java.nio.charset.StandardCharsets.UTF_8)
              .length;
      if (used + bytes > budget) break;
      truncated.appendCodePoint(cp);
      used += bytes;
      i += Character.charCount(cp);
    }
    String result = (truncated.toString() + ext).trim();
    return result.isEmpty() || result.equals(".") || result.equals("..") ? fallback : result;
  }

  static String fileExtension(String leaf) {
    if (leaf == null) return "";
    int dot = leaf.lastIndexOf('.');
    if (dot <= 0 || dot == leaf.length() - 1) return "";
    return leaf.substring(dot + 1).toLowerCase(Locale.US);
  }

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

  private Typeface regular, medium;

  Typeface font(boolean strong) {
    if (regular == null) {
      regular = getResources().getFont(R.font.schibsted_regular);
      medium = getResources().getFont(R.font.schibsted_medium);
    }
    return strong ? medium : regular;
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
    panel.setBackground(rounded(SURFACE_MUTED, 16, 0, 0));
    panel.setElevation(0f);
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
    lp.topMargin = dp(topMarginDp);
    parent.addView(panel, lp);
    return panel;
  }

  View hairline(ViewGroup parent, int topMarginDp, int bottomMarginDp) {
    View line = new View(this);
    line.setBackgroundColor(BORDER);
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, 1);
    lp.topMargin = dp(topMarginDp);
    lp.bottomMargin = dp(bottomMarginDp);
    parent.addView(line, lp);
    return line;
  }

  RippleDrawable ripple(int fill, int rippleColor, int radiusDp) {
    return new RippleDrawable(
        ColorStateList.valueOf(rippleColor),
        rounded(fill, radiusDp, 0, 0),
        rounded(Color.WHITE, radiusDp, 0, 0));
  }

  Button plainButton() {
    Button b = new Button(this, null, android.R.attr.borderlessButtonStyle);
    b.setAllCaps(false);
    b.setTextSize(15);
    b.setLetterSpacing(0f);
    b.setTypeface(font(true));
    b.setStateListAnimator(null);
    b.setMinHeight(0);
    b.setMinWidth(0);
    b.setMinimumWidth(0);
    b.setMinimumHeight(dp(48));
    attachPressFeedback(b);
    return b;
  }

  // Full-width action. styleWide sets its label, icon and emphasis.
  Button wideButton(LinearLayout parent, int topMarginDp) {
    Button b = plainButton();
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, dp(52));
    lp.topMargin = dp(topMarginDp);
    parent.addView(b, lp);
    return b;
  }

  void styleWide(Button b, String label, int icon, boolean prominent) {
    int color = prominent ? SURFACE : INK;
    b.setTextColor(color);
    b.setBackground(
        prominent
            ? ripple(INK, INVERSE_RIPPLE, 14)
            : new RippleDrawable(
                ColorStateList.valueOf(RIPPLE),
                rounded(SURFACE, 14, BORDER, Math.max(1, dp(1))),
                rounded(Color.WHITE, 14, 0, 0)));
    b.setText(iconLabel(b, label, icon, color));
  }

  CharSequence iconLabel(Button b, String label, int iconRes, int color) {
    if (iconRes == 0) return label;
    Drawable icon = symbol(iconRes, color);
    int size = Math.round(b.getTextSize() * 1.2f);
    icon.setBounds(0, 0, size, size);
    android.text.SpannableString text = new android.text.SpannableString("   " + label);
    text.setSpan(
        new android.text.style.ImageSpan(icon, android.text.style.ImageSpan.ALIGN_CENTER), 0, 1, 0);
    return text;
  }

  ImageButton iconButton(int iconRes, int color, String description) {
    ImageButton b = new ImageButton(this);
    b.setScaleType(ImageView.ScaleType.FIT_CENTER);
    b.setImageDrawable(symbol(iconRes, color));
    b.setPadding(dp(12), dp(12), dp(12), dp(12));
    b.setBackground(ripple(SURFACE_MUTED, RIPPLE, 14));
    b.setContentDescription(description);
    attachPressFeedback(b);
    return b;
  }

  LinearLayout pageHeader(LinearLayout root, String title) {
    LinearLayout header = new LinearLayout(this);
    header.setGravity(Gravity.CENTER_VERTICAL);
    root.addView(header, new LinearLayout.LayoutParams(-1, -2));
    ImageButton back = iconButton(R.drawable.ic_back, INK, "Back to Share");
    back.setOnClickListener(v -> selectTab(0));
    LinearLayout.LayoutParams backLp = new LinearLayout.LayoutParams(dp(48), dp(48));
    backLp.rightMargin = dp(14);
    header.addView(back, backLp);
    TextView name = text(header, title, 26, INK, true);
    name.setLetterSpacing(-0.03f);
    name.setAccessibilityHeading(true);
    name.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
    return header;
  }

  TextView liveTitle, liveMeta, usbStat, wifiStat;

  TextView monoLabel(ViewGroup parent, String value, int sizeSp, int color) {
    TextView v = new TextView(this);
    v.setText(value);
    v.setTextSize(sizeSp);
    v.setTextColor(color);
    v.setTypeface(Typeface.MONOSPACE);
    v.setLetterSpacing(0.02f);
    parent.addView(v);
    return v;
  }

  void selectTab(int index) {
    int previous = activeTab;
    View[] pages = {tabShare, tabHistory, tabSettings};
    activeTab = index;
    for (int i = 0; i < pages.length; i++) {
      if (i != index) Motion.leave(pages[i]);
      else if (pages[i].getVisibility() != View.VISIBLE)
        Motion.enter(pages[i], dp(index > previous ? 28 : -28));
      boolean selected = i == index;
      navIcons[i].setImageTintList(ColorStateList.valueOf(selected ? INK : MUTED));
      navLabels[i].setTextColor(selected ? INK : MUTED);
      ((View) navLabels[i].getParent()).setSelected(selected);
      navPills[i]
          .animate()
          .alpha(selected ? 1f : 0f)
          .scaleX(selected ? 1f : 0.5f)
          .setDuration(220)
          .setInterpolator(Motion.EASE)
          .start();
    }
    syncBack();
  }

  // Claim the system Back gesture only where it has somewhere to go. On Share it
  // leaves the app as usual, with the system's own preview.
  void syncBack() {
    if (Build.VERSION.SDK_INT < 33) return;
    android.window.OnBackInvokedDispatcher dispatcher = getOnBackInvokedDispatcher();
    boolean claim = ready && activeTab != 0;
    if (claim && backToShare == null) {
      backToShare = () -> selectTab(0);
      dispatcher.registerOnBackInvokedCallback(
          android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT, backToShare);
    } else if (!claim && backToShare != null) {
      dispatcher.unregisterOnBackInvokedCallback(backToShare);
      backToShare = null;
    }
  }

  // Android 12 still delivers Back here.
  @Override
  @SuppressWarnings("deprecation")
  public void onBackPressed() {
    if (ready && activeTab != 0) selectTab(0);
    else super.onBackPressed();
  }

  void styleCheckBadge(ImageView badge, boolean granted) {
    if (granted) {
      badge.setBackground(rounded(INK, 99, 0, 0));
      badge.setImageDrawable(symbol(R.drawable.ic_check, SURFACE));
      badge.setPadding(dp(4), dp(4), dp(4), dp(4));
    } else {
      badge.setBackground(rounded(Color.TRANSPARENT, 99, WIFI_BAR, Math.max(1, dp(1))));
      badge.setImageDrawable(null);
      badge.setPadding(0, 0, 0, 0);
    }
  }

  LinearLayout summaryTile(LinearLayout row, String label, boolean first) {
    LinearLayout tile = new LinearLayout(this);
    tile.setOrientation(LinearLayout.VERTICAL);
    tile.setPadding(dp(16), dp(14), dp(16), dp(14));
    tile.setBackground(rounded(SURFACE_MUTED, 14, 0, 0));
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, -2, 1f);
    if (first) lp.rightMargin = dp(6);
    else lp.leftMargin = dp(6);
    row.addView(tile, lp);
    TextView lbl = text(tile, label, 14, SECONDARY, false);
    lbl.setLetterSpacing(-0.005f);
    return tile;
  }

  Button ghostButton(LinearLayout parent, String title, int color) {
    Button b = new Button(this, null, android.R.attr.borderlessButtonStyle);
    b.setText(title);
    b.setAllCaps(false);
    b.setTextSize(14);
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
    int bg = active ? STOP_FILL : INK;
    int stroke = active ? DANGER : 0;
    toggle.setTextColor(foreground);
    toggle.setBackground(
        new RippleDrawable(
            ColorStateList.valueOf(active ? RIPPLE : INVERSE_RIPPLE),
            rounded(bg, 16, stroke, stroke == 0 ? 0 : Math.max(1, dp(1))),
            null));
    toggle.setText(
        iconLabel(
            toggle,
            active ? "Stop sharing" : "Start sharing",
            active ? R.drawable.ic_stop : R.drawable.ic_play,
            foreground));
  }

  // Bottom sheet window. Content is padded for the gesture bar and the keyboard.
  Dialog sheetDialog(LinearLayout sheet) {
    Dialog dialog = new Dialog(this);
    dialog.requestWindowFeature(Window.FEATURE_NO_TITLE);
    sheet.setOrientation(LinearLayout.VERTICAL);
    sheet.setPadding(dp(16), dp(10), dp(16), dp(20));
    GradientDrawable bg = new GradientDrawable();
    bg.setColor(SHEET_BG);
    float r = dp(28);
    bg.setCornerRadii(new float[] {r, r, r, r, 0, 0, 0, 0});
    sheet.setBackground(bg);
    sheet.setOnApplyWindowInsetsListener(
        (v, insets) -> {
          Insets edges = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.ime());
          v.setPadding(dp(16), dp(10), dp(16), dp(20) + edges.bottom);
          return insets;
        });

    View handle = new View(this);
    handle.setBackground(rounded(WIFI_BAR, 99, 0, 0));
    LinearLayout.LayoutParams hLp = new LinearLayout.LayoutParams(dp(38), dp(4));
    hLp.gravity = Gravity.CENTER_HORIZONTAL;
    hLp.bottomMargin = dp(18);
    sheet.addView(handle, 0, hLp);

    dialog.setContentView(sheet);
    Window w = dialog.getWindow();
    if (w != null) {
      w.setDecorFitsSystemWindows(false);
      w.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
      w.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
      w.setGravity(Gravity.BOTTOM);
      w.setDimAmount(0.4f);
      w.setWindowAnimations(R.style.Sheet);
      w.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
    }
    return dialog;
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
    LinearLayout sheet = new LinearLayout(this);
    Dialog dialog = sheetDialog(sheet);

    LinearLayout body = new LinearLayout(this);
    body.setOrientation(LinearLayout.VERTICAL);
    body.setPadding(dp(20), dp(18), dp(20), dp(18));
    body.setBackground(rounded(SURFACE, 18, 0, 0));
    // Long release notes scroll while the actions below them stay on screen.
    ScrollView scroll = new ScrollView(this);
    scroll.setVerticalScrollBarEnabled(false);
    scroll.addView(body);
    LinearLayout.LayoutParams bLp = new LinearLayout.LayoutParams(-1, -2, 1f);
    bLp.bottomMargin = dp(14);
    sheet.addView(scroll, bLp);

    TextView t = text(body, title, 19, INK, true);
    t.setLetterSpacing(-0.025f);

    if (message != null && !message.isEmpty()) {
      TextView m = text(body, message, 14, SECONDARY, false);
      m.setLineSpacing(dp(3), 1f);
      LinearLayout.LayoutParams mLp = new LinearLayout.LayoutParams(-1, -2);
      mLp.topMargin = dp(8);
      m.setLayoutParams(mLp);
    }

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
              rounded(destructive ? DANGER : INK, 14, 0, 0),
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
              rounded(SURFACE, 14, BORDER, Math.max(1, dp(1))),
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
      Button cancel = ghostButton(sheet, cancelLabel, SECONDARY);
      LinearLayout.LayoutParams cLp = new LinearLayout.LayoutParams(-1, dp(46));
      cLp.topMargin = dp(6);
      cancel.setLayoutParams(cLp);
      cancel.setOnClickListener(
          v -> {
            dialog.dismiss();
            if (cancelAction != null) cancelAction.run();
          });
    }

    dialog.show();
    return dialog;
  }

  public void onCreate(Bundle b) {
    super.onCreate(b);
    loadColors();
    try {
      android.content.pm.PackageInfo info = getPackageManager().getPackageInfo(getPackageName(), 0);
      version = info.versionName != null ? info.versionName : "0.0.0";
      versionCode = info.getLongVersionCode();
    } catch (android.content.pm.PackageManager.NameNotFoundException e) {
      throw new IllegalStateException(e);
    }

    loadTrusted();
    appContext = getApplicationContext();
    activeUI = this;
    watchWifi();
    ShareService.onStopRequested = () -> stopSession(appContext);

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
    updates.start();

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

  ImageView accessRow(
      LinearLayout group, String title, String explanation, Runnable request, boolean[] lastRef) {
    LinearLayout row = new LinearLayout(this);
    row.setOrientation(LinearLayout.HORIZONTAL);
    row.setGravity(Gravity.CENTER_VERTICAL);
    row.setPadding(dp(18), dp(16), dp(18), dp(16));
    row.setBackground(
        new RippleDrawable(
            ColorStateList.valueOf(RIPPLE),
            new ColorDrawable(Color.TRANSPARENT),
            new ColorDrawable(Color.WHITE)));
    row.setOnClickListener(v -> request.run());
    group.addView(row, new LinearLayout.LayoutParams(-1, -2));

    LinearLayout labels = new LinearLayout(this);
    labels.setOrientation(LinearLayout.VERTICAL);
    LinearLayout.LayoutParams lLp = new LinearLayout.LayoutParams(0, -2, 1f);
    lLp.rightMargin = dp(14);
    row.addView(labels, lLp);
    TextView t = text(labels, title, 15, INK, true);
    t.setLetterSpacing(-0.01f);
    TextView d = text(labels, explanation, 13, SECONDARY, false);
    d.setLineSpacing(dp(2), 1f);
    LinearLayout.LayoutParams dLp = new LinearLayout.LayoutParams(-1, -2);
    dLp.topMargin = dp(2);
    d.setLayoutParams(dLp);

    ImageView badge = new ImageView(this);
    styleCheckBadge(badge, false);
    row.addView(badge, new LinearLayout.LayoutParams(dp(24), dp(24)));

    if (!lastRef[0]) {
      View div = new View(this);
      div.setBackgroundColor(BORDER);
      LinearLayout.LayoutParams divLp = new LinearLayout.LayoutParams(-1, 1);
      divLp.leftMargin = dp(18);
      divLp.rightMargin = dp(18);
      group.addView(div, divLp);
    }
    return badge;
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
    scroll.setBackgroundColor(BG);
    scroll.setVerticalScrollBarEnabled(false);
    scroll.setFillViewport(true);

    LinearLayout gate = new LinearLayout(this);
    gate.setOrientation(LinearLayout.VERTICAL);
    gate.setPadding(dp(20), dp(36), dp(20), dp(24));
    scroll.addView(gate);

    // Top centered header — inspired by Threads setup screen
    LinearLayout topSpacer = new LinearLayout(this);
    topSpacer.setOrientation(LinearLayout.VERTICAL);
    topSpacer.setGravity(Gravity.CENTER_HORIZONTAL);
    gate.addView(topSpacer, new LinearLayout.LayoutParams(-1, -2));

    ImageView logo = new ImageView(this);
    logo.setImageResource(R.mipmap.lightspeed);
    logo.setClipToOutline(true);
    logo.setOutlineProvider(
        new ViewOutlineProvider() {
          public void getOutline(View view, Outline outline) {
            outline.setRoundRect(0, 0, view.getWidth(), view.getHeight(), dp(12));
          }
        });
    topSpacer.addView(logo, new LinearLayout.LayoutParams(dp(56), dp(56)));

    TextView heading = text(topSpacer, "Set up Lightspeed", 26, INK, true);
    heading.setLetterSpacing(-0.03f);
    heading.setGravity(Gravity.CENTER);
    LinearLayout.LayoutParams hLp = new LinearLayout.LayoutParams(-1, -2);
    hLp.topMargin = dp(16);
    heading.setLayoutParams(hLp);

    TextView sub =
        text(
            topSpacer,
            "Only file access is required. You can change the rest later.",
            14,
            SECONDARY,
            false);
    sub.setGravity(Gravity.CENTER);
    LinearLayout.LayoutParams sLp = new LinearLayout.LayoutParams(-1, -2);
    sLp.topMargin = dp(6);
    sub.setLayoutParams(sLp);

    // Single grouped card with hairline dividers and circular check badges
    LinearLayout group = new LinearLayout(this);
    group.setOrientation(LinearLayout.VERTICAL);
    group.setBackground(rounded(SURFACE_MUTED, 18, 0, 0));
    LinearLayout.LayoutParams gLp = new LinearLayout.LayoutParams(-1, -2);
    gLp.topMargin = dp(28);
    gate.addView(group, gLp);

    TextView sectionTitle = text(group, "Permissions", 15, INK, true);
    sectionTitle.setLetterSpacing(-0.015f);
    sectionTitle.setPadding(dp(18), dp(16), dp(18), dp(4));

    Runnable filesAction =
        () ->
            openSettings(
                Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION);
    Runnable notifAction =
        () -> {
          if (Build.VERSION.SDK_INT >= 33) {
            if (getSharedPreferences("Main", 0).getBoolean("askedNotifications", false)
                && !shouldShowRequestPermissionRationale(
                    android.Manifest.permission.POST_NOTIFICATIONS)) {
              openSettings(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Settings.ACTION_SETTINGS);
            } else {
              getSharedPreferences("Main", 0).edit().putBoolean("askedNotifications", true).apply();
              requestPermissions(
                  new String[] {android.Manifest.permission.POST_NOTIFICATIONS}, 100);
            }
          }
        };

    filesCheck =
        accessRow(
            group,
            "All files access",
            "Browse and transfer files in shared storage.",
            filesAction,
            new boolean[] {false});
    notificationsCheck =
        accessRow(
            group,
            "Notifications",
            "See sharing status and stop transfers.",
            notifAction,
            new boolean[] {false});
    batteryCheck =
        accessRow(
            group,
            "Background activity",
            "Keep sharing when the screen locks. May use more battery.",
            this::requestBackground,
            new boolean[] {true});

    // Hidden trigger buttons preserved for internal click delegation
    filesAccess = new Button(this);
    filesAccess.setOnClickListener(v -> filesAction.run());
    notificationsAccess = new Button(this);
    notificationsAccess.setOnClickListener(v -> notifAction.run());
    batteryAccess = new Button(this);
    batteryAccess.setOnClickListener(v -> requestBackground());

    View flex = new View(this);
    gate.addView(flex, new LinearLayout.LayoutParams(-1, 0, 1f));

    finishSetup = new Button(this);
    finishSetup.setStateListAnimator(null);
    finishSetup.setElevation(0);
    finishSetup.setAllCaps(false);
    finishSetup.setTextSize(15);
    finishSetup.setLetterSpacing(-0.01f);
    finishSetup.setTypeface(font(true));
    finishSetup.setTextColor(SURFACE);
    finishSetup.setBackground(
        new RippleDrawable(ColorStateList.valueOf(INVERSE_RIPPLE), rounded(INK, 14, 0, 0), null));
    attachPressFeedback(finishSetup);
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, dp(52));
    lp.topMargin = dp(24);
    gate.addView(finishSetup, lp);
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
    LinearLayout shell = new LinearLayout(this);
    shell.setOrientation(LinearLayout.VERTICAL);
    shell.setBackgroundColor(BG);

    FrameLayout pages = new FrameLayout(this);
    shell.addView(pages, new LinearLayout.LayoutParams(-1, 0, 1f));

    // =========================================================================
    // TAB 0 — SHARE (Scanline viewfinder / radar layout, monochrome theme)
    // =========================================================================
    ScrollView shareScroll = new ScrollView(this);
    shareScroll.setBackgroundColor(BG);
    shareScroll.setVerticalScrollBarEnabled(false);
    shareScroll.setFillViewport(true);
    LinearLayout share = new LinearLayout(this);
    share.setOrientation(LinearLayout.VERTICAL);
    share.setPadding(dp(18), dp(14), dp(18), dp(22));
    shareScroll.addView(share);

    // Top bar: brand + status chip
    LinearLayout shareHeader = new LinearLayout(this);
    shareHeader.setGravity(Gravity.CENTER_VERTICAL);
    share.addView(shareHeader, new LinearLayout.LayoutParams(-1, -2));

    ImageView logo = new ImageView(this);
    logo.setImageResource(R.mipmap.lightspeed);
    logo.setClipToOutline(true);
    logo.setOutlineProvider(
        new ViewOutlineProvider() {
          public void getOutline(View view, Outline outline) {
            outline.setRoundRect(0, 0, view.getWidth(), view.getHeight(), dp(8));
          }
        });
    LinearLayout.LayoutParams logoLp = new LinearLayout.LayoutParams(dp(28), dp(28));
    logoLp.rightMargin = dp(10);
    shareHeader.addView(logo, logoLp);

    TextView brand = text(shareHeader, "Lightspeed", 19, INK, true);
    brand.setLetterSpacing(-0.03f);
    brand.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));

    LinearLayout statusLine = new LinearLayout(this);
    statusLine.setGravity(Gravity.CENTER_VERTICAL);
    statusLine.setPadding(dp(10), dp(5), dp(10), dp(5));
    statusLine.setBackground(rounded(SURFACE_MUTED, 99, 0, 0));
    shareHeader.addView(statusLine);
    statusDot = new View(this);
    statusDot.setBackground(rounded(MUTED, 99, 0, 0));
    LinearLayout.LayoutParams sdLp = new LinearLayout.LayoutParams(dp(6), dp(6));
    sdLp.rightMargin = dp(6);
    statusLine.addView(statusDot, sdLp);
    statusDotText = text(statusLine, "Off", 12, SECONDARY, true);

    updates.banner(share);

    // Hero beacon card
    // Keep the sharing button on screen on short phones.
    boolean compact = getResources().getConfiguration().screenHeightDp < 700;
    LinearLayout beaconCard = new LinearLayout(this);
    beaconCard.setOrientation(LinearLayout.VERTICAL);
    beaconCard.setGravity(Gravity.CENTER_HORIZONTAL);
    beaconCard.setPadding(dp(20), dp(compact ? 10 : 16), dp(20), dp(compact ? 14 : 22));
    beaconCard.setBackground(rounded(SURFACE_MUTED, 20, 0, 0));
    LinearLayout.LayoutParams bcLp = new LinearLayout.LayoutParams(-1, -2);
    bcLp.topMargin = dp(16);
    share.addView(beaconCard, bcLp);

    FrameLayout beacon = new FrameLayout(this);
    beaconCard.addView(
        beacon, new LinearLayout.LayoutParams(dp(compact ? 84 : 136), dp(compact ? 84 : 136)));
    pulse = new Motion.Pulse(this, LIVE, dp(compact ? 24 : 32));
    beacon.addView(pulse, new FrameLayout.LayoutParams(-1, -1));
    beaconDisc = new View(this);
    beaconDisc.setBackground(rounded(SURFACE, 99, 0, 0));
    int disc = dp(compact ? 48 : 64);
    beacon.addView(beaconDisc, new FrameLayout.LayoutParams(disc, disc, Gravity.CENTER));

    beaconIcon = new ImageView(this);
    beaconIcon.setScaleType(ImageView.ScaleType.FIT_CENTER);
    beaconIcon.setImageDrawable(symbol(R.drawable.ic_wifi, SECONDARY));
    beacon.addView(beaconIcon, new FrameLayout.LayoutParams(dp(30), dp(30), Gravity.CENTER));

    status = text(beaconCard, "", 24, INK, true);
    status.setLetterSpacing(-0.03f);
    status.setGravity(Gravity.CENTER);
    LinearLayout.LayoutParams stLp = new LinearLayout.LayoutParams(-1, -2);
    stLp.topMargin = dp(4);
    status.setLayoutParams(stLp);

    details = text(beaconCard, "", 14, SECONDARY, false);
    details.setGravity(Gravity.CENTER);
    details.setLineSpacing(dp(3), 1f);
    LinearLayout.LayoutParams detLp = new LinearLayout.LayoutParams(-1, -2);
    detLp.topMargin = dp(6);
    details.setLayoutParams(detLp);

    ipLine = new TextView(this);
    ipLine.setTextSize(15f);
    ipLine.setTextColor(INK);
    ipLine.setTypeface(Typeface.MONOSPACE);
    ipLine.setTextIsSelectable(true);
    ipLine.setPadding(dp(12), dp(8), dp(12), dp(8));
    ipLine.setBackground(rounded(SURFACE, 8, 0, 0));
    ipLine.setCompoundDrawablesRelativeWithIntrinsicBounds(
        symbol(R.drawable.ic_wifi, SECONDARY), null, null, null);
    ipLine.setCompoundDrawablePadding(dp(8));
    LinearLayout.LayoutParams ipLp = new LinearLayout.LayoutParams(-2, -2);
    ipLp.topMargin = dp(14);
    beaconCard.addView(ipLine, ipLp);
    ipLine.setVisibility(View.GONE);

    // Device specs inside beacon card (body font for labels, monospace only for the hex ID)
    LinearLayout idRow = new LinearLayout(this);
    idRow.setGravity(Gravity.CENTER_VERTICAL);
    LinearLayout.LayoutParams idrLp = new LinearLayout.LayoutParams(-1, -2);
    idrLp.topMargin = dp(18);
    text(idRow, "Device ID", 14, SECONDARY, false)
        .setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
    deviceIdValue = monoLabel(idRow, "—", 14, INK);
    beaconCard.addView(idRow, idrLp);

    LinearLayout modeRow = new LinearLayout(this);
    modeRow.setGravity(Gravity.CENTER_VERTICAL);
    LinearLayout.LayoutParams mrLp = new LinearLayout.LayoutParams(-1, -2);
    mrLp.topMargin = dp(10);
    text(modeRow, "Access mode", 14, SECONDARY, false)
        .setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
    modeValue = text(modeRow, readOnly() ? "Read-only" : "Read-write", 14, INK, true);
    beaconCard.addView(modeRow, mrLp);

    // Live active transfer block (visible strictly during active transfers)
    LinearLayout live = card(share, 12);
    live.setVisibility(View.GONE);
    text(live, "Active transfer", 13, SECONDARY, true);
    liveTitle = text(live, "", 16, INK, true);
    liveTitle.setLetterSpacing(-0.015f);
    LinearLayout.LayoutParams ltLp = new LinearLayout.LayoutParams(-1, -2);
    ltLp.topMargin = dp(6);
    liveTitle.setLayoutParams(ltLp);
    liveMeta = text(live, "", 13, SECONDARY, false);
    liveMeta.setFontFeatureSettings("tnum");

    liveBar = new Motion.Bar(this, BORDER, INK, MUTED);
    LinearLayout.LayoutParams barLp = new LinearLayout.LayoutParams(-1, dp(8));
    barLp.topMargin = dp(12);
    live.addView(liveBar, barLp);

    LinearLayout statsRow = new LinearLayout(this);
    statsRow.setOrientation(LinearLayout.HORIZONTAL);
    LinearLayout.LayoutParams srLp = new LinearLayout.LayoutParams(-1, -2);
    srLp.topMargin = dp(8);
    live.addView(statsRow, srLp);
    usbStat = text(statsRow, "USB  —", 13, SECONDARY, false);
    usbStat.setFontFeatureSettings("tnum");
    usbStat.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
    wifiStat = text(statsRow, "Wi-Fi  —", 13, SECONDARY, false);
    wifiStat.setFontFeatureSettings("tnum");
    wifiStat.setGravity(Gravity.END);
    wifiStat.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
    liveCard = live;

    // Primary full-width CTA
    toggle = plainButton();
    toggle.setTextSize(17);
    LinearLayout.LayoutParams tgLp = new LinearLayout.LayoutParams(-1, dp(58));
    tgLp.topMargin = dp(14);
    share.addView(toggle, tgLp);
    toggle.setOnClickListener(
        v -> {
          v.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);
          if (sharing) stop();
          else start();
        });

    // Split secondary buttons
    LinearLayout actionRow = new LinearLayout(this);
    actionRow.setOrientation(LinearLayout.HORIZONTAL);
    LinearLayout.LayoutParams arLp = new LinearLayout.LayoutParams(-1, -2);
    arLp.topMargin = dp(10);
    share.addView(actionRow, arLp);

    Button sendFilesBtn = plainButton();
    sendFilesBtn.setTextColor(INK);
    sendFilesBtn.setText(iconLabel(sendFilesBtn, "Send files", R.drawable.ic_send, INK));
    sendFilesBtn.setBackground(ripple(SURFACE_MUTED, RIPPLE, 16));
    LinearLayout.LayoutParams sfLp = new LinearLayout.LayoutParams(0, dp(54), 1f);
    sfLp.rightMargin = dp(5);
    actionRow.addView(sendFilesBtn, sfLp);
    sendFilesBtn.setOnClickListener(
        v -> {
          Intent selection =
              new Intent(Intent.ACTION_OPEN_DOCUMENT)
                  .addCategory(Intent.CATEGORY_OPENABLE)
                  .setType("*/*")
                  .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
          try {
            startActivityForResult(selection, 4837);
          } catch (ActivityNotFoundException e) {
            notice("No file picker is available on this device.");
          }
        });

    Button nearbyBtn = plainButton();
    nearbyBtn.setTextColor(INK);
    nearbyBtn.setText(iconLabel(nearbyBtn, "Nearby", R.drawable.ic_nearby, INK));
    nearbyBtn.setBackground(ripple(SURFACE_MUTED, RIPPLE, 16));
    LinearLayout.LayoutParams nbLp = new LinearLayout.LayoutParams(0, dp(54), 1f);
    nbLp.leftMargin = dp(5);
    actionRow.addView(nearbyBtn, nbLp);
    nearbyBtn.setOnClickListener(v -> chooseNearby(null));

    // Nearby status & monochrome segmented progress bar
    LinearLayout nearbyBox = new LinearLayout(this);
    nearbyBox.setOrientation(LinearLayout.VERTICAL);
    nearbyBox.setPadding(dp(16), dp(14), dp(16), dp(14));
    nearbyBox.setBackground(rounded(SURFACE_MUTED, 16, 0, 0));
    LinearLayout.LayoutParams nbxLp = new LinearLayout.LayoutParams(-1, -2);
    nbxLp.topMargin = dp(12);
    share.addView(nearbyBox, nbxLp);
    text(nearbyBox, "Nearby", 13, SECONDARY, true);
    nearbyStatus = text(nearbyBox, "Start sharing to discover devices", 14, SECONDARY, false);
    nearbyStatus.setPadding(0, dp(4), 0, dp(2));
    nearbyBar = new Motion.Bar(this, BORDER, INK, INK);
    LinearLayout.LayoutParams barSegLp = new LinearLayout.LayoutParams(-1, dp(6));
    barSegLp.topMargin = dp(8);
    nearbyBox.addView(nearbyBar, barSegLp);
    nearbyBar.setVisibility(View.GONE);

    // 2-column navigable summary tiles with chevron cues
    LinearLayout summaryRow = new LinearLayout(this);
    summaryRow.setOrientation(LinearLayout.HORIZONTAL);
    LinearLayout.LayoutParams sumLp = new LinearLayout.LayoutParams(-1, -2);
    sumLp.topMargin = dp(12);
    share.addView(summaryRow, sumLp);

    LinearLayout trustedTile = summaryTile(summaryRow, "Trusted", true);
    trustedTile.setBackground(
        new RippleDrawable(
            ColorStateList.valueOf(RIPPLE),
            rounded(SURFACE_MUTED, 14, 0, 0),
            rounded(Color.WHITE, 14, 0, 0)));
    trustedTile.setOnClickListener(v -> selectTab(2));
    LinearLayout trustedValRow = new LinearLayout(this);
    trustedValRow.setGravity(Gravity.CENTER_VERTICAL);
    trustedValRow.setPadding(0, dp(4), 0, 0);
    trustedCountValue = text(trustedValRow, "0", 22, INK, true);
    trustedCountValue.setFontFeatureSettings("tnum");
    trustedCountValue.setLetterSpacing(-0.02f);
    trustedCountValue.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
    ImageView trustedChev = new ImageView(this);
    trustedChev.setImageDrawable(symbol(R.drawable.ic_chevron, MUTED));
    trustedValRow.addView(trustedChev, new LinearLayout.LayoutParams(dp(16), dp(16)));
    trustedTile.addView(trustedValRow, new LinearLayout.LayoutParams(-1, -2));

    LinearLayout transfersTile = summaryTile(summaryRow, "Transfers", false);
    transfersTile.setBackground(
        new RippleDrawable(
            ColorStateList.valueOf(RIPPLE),
            rounded(SURFACE_MUTED, 14, 0, 0),
            rounded(Color.WHITE, 14, 0, 0)));
    transfersTile.setOnClickListener(v -> selectTab(1));
    LinearLayout transfersValRow = new LinearLayout(this);
    transfersValRow.setGravity(Gravity.CENTER_VERTICAL);
    transfersValRow.setPadding(0, dp(4), 0, 0);
    transfersCountValue = text(transfersValRow, "0", 22, INK, true);
    transfersCountValue.setFontFeatureSettings("tnum");
    transfersCountValue.setLetterSpacing(-0.02f);
    transfersCountValue.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
    ImageView transfersChev = new ImageView(this);
    transfersChev.setImageDrawable(symbol(R.drawable.ic_chevron, MUTED));
    transfersValRow.addView(transfersChev, new LinearLayout.LayoutParams(dp(16), dp(16)));
    transfersTile.addView(transfersValRow, new LinearLayout.LayoutParams(-1, -2));

    tabShare = shareScroll;
    pages.addView(tabShare, new FrameLayout.LayoutParams(-1, -1));

    // =========================================================================
    // TAB 1 — HISTORY (Scanline grouped history feed with bracket thumbnails)
    // =========================================================================
    ScrollView histScroll = new ScrollView(this);
    histScroll.setBackgroundColor(BG);
    histScroll.setVerticalScrollBarEnabled(false);
    histScroll.setFillViewport(true);
    LinearLayout histRoot = new LinearLayout(this);
    histRoot.setOrientation(LinearLayout.VERTICAL);
    histRoot.setPadding(dp(18), dp(14), dp(18), dp(22));
    histScroll.addView(histRoot);

    LinearLayout histHeader = pageHeader(histRoot, "History");
    ImageButton clearBtn = iconButton(R.drawable.ic_trash, SECONDARY, "Clear transfer history");
    clearBtn.setOnClickListener(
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
    histHeader.addView(clearBtn, new LinearLayout.LayoutParams(dp(48), dp(48)));
    clear = clearBtn;

    records = new LinearLayout(this);
    records.setOrientation(LinearLayout.VERTICAL);
    LinearLayout.LayoutParams recLp = new LinearLayout.LayoutParams(-1, -2);
    recLp.topMargin = dp(8);
    histRoot.addView(records, recLp);

    more = plainButton();
    more.setTextColor(INK);
    more.setPadding(dp(20), 0, dp(20), 0);
    more.setBackground(ripple(SURFACE_MUTED, RIPPLE, 14));
    LinearLayout.LayoutParams moreLp = new LinearLayout.LayoutParams(-2, dp(48));
    moreLp.topMargin = dp(12);
    moreLp.gravity = Gravity.CENTER_HORIZONTAL;
    histRoot.addView(more, moreLp);
    more.setOnClickListener(
        v -> {
          expanded = !expanded;
          showHistory();
        });

    tabHistory = histScroll;
    pages.addView(tabHistory, new FrameLayout.LayoutParams(-1, -1));

    // =========================================================================
    // TAB 2 — SETTINGS (grouped sections & monochrome switches)
    // =========================================================================
    ScrollView setScroll = new ScrollView(this);
    setScroll.setBackgroundColor(BG);
    setScroll.setVerticalScrollBarEnabled(false);
    setScroll.setFillViewport(true);
    LinearLayout setRoot = new LinearLayout(this);
    setRoot.setOrientation(LinearLayout.VERTICAL);
    setRoot.setPadding(dp(18), dp(14), dp(18), dp(24));
    setScroll.addView(setRoot);

    pageHeader(setRoot, "Settings");

    // Section: App updates
    TextView updatesLabel = text(setRoot, "App updates", 14, SECONDARY, true);
    updatesLabel.setPadding(0, dp(20), 0, 0);
    updates.card(setRoot);

    // Section: Connection
    TextView connectionLabel = text(setRoot, "Connection", 14, SECONDARY, true);
    connectionLabel.setPadding(0, dp(22), 0, 0);
    LinearLayout engineCard = new LinearLayout(this);
    engineCard.setOrientation(LinearLayout.VERTICAL);
    engineCard.setBackground(rounded(SURFACE_MUTED, 16, 0, 0));
    engineCard.setClipToOutline(true);
    LinearLayout.LayoutParams ecLp = new LinearLayout.LayoutParams(-1, -2);
    ecLp.topMargin = dp(8);
    setRoot.addView(engineCard, ecLp);

    LinearLayout roRow = new LinearLayout(this);
    roRow.setGravity(Gravity.CENTER_VERTICAL);
    roRow.setPadding(dp(16), dp(12), dp(16), dp(12));
    roRow.setBackground(
        new RippleDrawable(
            ColorStateList.valueOf(RIPPLE),
            new ColorDrawable(Color.TRANSPARENT),
            new ColorDrawable(Color.WHITE)));
    engineCard.addView(roRow, new LinearLayout.LayoutParams(-1, -2));

    ImageView roIcon = new ImageView(this);
    roIcon.setImageDrawable(symbol(R.drawable.ic_shield, SECONDARY));
    LinearLayout.LayoutParams roiLp = new LinearLayout.LayoutParams(dp(20), dp(20));
    roiLp.rightMargin = dp(12);
    roRow.addView(roIcon, roiLp);

    LinearLayout roText = new LinearLayout(this);
    roText.setOrientation(LinearLayout.VERTICAL);
    LinearLayout.LayoutParams rotLp = new LinearLayout.LayoutParams(0, -2, 1f);
    rotLp.rightMargin = dp(12);
    roRow.addView(roText, rotLp);
    text(roText, "Read-only over Wi-Fi", 16, INK, true);
    text(roText, "Block file changes from computers over Wi-Fi", 13, SECONDARY, false);

    Switch readOnlyMode = new Switch(this);
    readOnlyMode.setMinHeight(dp(48));
    readOnlyMode.setChecked(readOnly());
    readOnlyMode.setOnCheckedChangeListener(
        (button, checked) -> {
          getSharedPreferences("Main", 0).edit().putBoolean("readOnly", checked).apply();
          if (modeValue != null) modeValue.setText(checked ? "Read-only" : "Read-write");
          if (sharing) {
            stop();
            notice("Sharing stopped. Start again to use the new access setting.");
          }
        });
    roRow.addView(readOnlyMode, new LinearLayout.LayoutParams(-2, -2));
    roRow.setOnClickListener(v -> readOnlyMode.toggle());

    // Background activity row
    LinearLayout batRow = new LinearLayout(this);
    batRow.setGravity(Gravity.CENTER_VERTICAL);
    batRow.setPadding(dp(16), dp(16), dp(16), dp(16));
    batRow.setBackground(
        new RippleDrawable(
            ColorStateList.valueOf(RIPPLE),
            new ColorDrawable(Color.TRANSPARENT),
            new ColorDrawable(Color.WHITE)));
    batRow.setOnClickListener(v -> requestBackground());
    engineCard.addView(batRow, new LinearLayout.LayoutParams(-1, -2));
    batteryRow = batRow;

    LinearLayout batText = new LinearLayout(this);
    batText.setOrientation(LinearLayout.VERTICAL);
    batRow.addView(batText, new LinearLayout.LayoutParams(0, -2, 1f));
    text(batText, "Background activity", 16, INK, true);
    text(batText, "Allow unrestricted battery use", 13, SECONDARY, false);
    batteryStateValue = text(batRow, "Allow", 14, INK, true);
    ImageView batChev = new ImageView(this);
    batChev.setImageDrawable(symbol(R.drawable.ic_chevron, MUTED));
    LinearLayout.LayoutParams bcChLp = new LinearLayout.LayoutParams(dp(16), dp(16));
    bcChLp.leftMargin = dp(6);
    batRow.addView(batChev, bcChLp);

    // Section: Trusted computers
    LinearLayout trustHeader = new LinearLayout(this);
    trustHeader.setGravity(Gravity.CENTER_VERTICAL);
    LinearLayout.LayoutParams thLp = new LinearLayout.LayoutParams(-1, -2);
    thLp.topMargin = dp(22);
    setRoot.addView(trustHeader, thLp);
    text(trustHeader, "Trusted computers", 14, SECONDARY, true)
        .setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
    revokeAll = ghostButton(trustHeader, "Revoke all", DANGER);
    revokeAll.setOnClickListener(
        v ->
            showSheet(
                "Revoke all trusted computers?",
                "Every computer will need your approval again over Wi-Fi.",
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

    LinearLayout trustCard = new LinearLayout(this);
    trustCard.setOrientation(LinearLayout.VERTICAL);
    trustCard.setPadding(dp(16), dp(8), dp(16), dp(8));
    trustCard.setBackground(rounded(SURFACE_MUTED, 16, 0, 0));
    LinearLayout.LayoutParams tcLp = new LinearLayout.LayoutParams(-1, -2);
    tcLp.topMargin = dp(8);
    setRoot.addView(trustCard, tcLp);
    trustedList = new LinearLayout(this);
    trustedList.setOrientation(LinearLayout.VERTICAL);
    trustCard.addView(trustedList, new LinearLayout.LayoutParams(-1, -2));
    showTrusted();

    tabSettings = setScroll;
    pages.addView(tabSettings, new FrameLayout.LayoutParams(-1, -1));

    // =========================================================================
    // BOTTOM NAVIGATION BAR (3 icons — no top divider line)
    // =========================================================================
    LinearLayout bottomNav = new LinearLayout(this);
    bottomNav.setOrientation(LinearLayout.HORIZONTAL);
    bottomNav.setBackgroundColor(SURFACE);
    bottomNav.setPadding(dp(12), dp(8), dp(12), dp(8));
    shell.addView(bottomNav, new LinearLayout.LayoutParams(-1, -2));

    addNavItem(bottomNav, R.drawable.ic_nav_scan, "Share", 0);
    addNavItem(bottomNav, R.drawable.ic_nav_history, "History", 1);
    addNavItem(bottomNav, R.drawable.ic_nav_settings, "Settings", 2);

    try {
      entries = new JSONArray(getSharedPreferences("Main", 0).getString("history", "[]"));
    } catch (JSONException e) {
      entries = new JSONArray();
    }
    showHistory();
    tabHistory.setVisibility(View.GONE);
    tabSettings.setVisibility(View.GONE);
    selectTab(0);
    return shell;
  }

  void addNavItem(LinearLayout bar, int iconRes, String label, int index) {
    LinearLayout slot = new LinearLayout(this);
    slot.setOrientation(LinearLayout.VERTICAL);
    slot.setGravity(Gravity.CENTER);
    slot.setContentDescription(label);
    slot.setOnClickListener(v -> selectTab(index));
    slot.setMinimumHeight(dp(58));
    bar.addView(slot, new LinearLayout.LayoutParams(0, -2, 1f));
    FrameLayout mark = new FrameLayout(this);
    slot.addView(mark, new LinearLayout.LayoutParams(dp(60), dp(32)));
    View pill = new View(this);
    pill.setBackground(rounded(SURFACE_MUTED, 99, 0, 0));
    pill.setAlpha(0f);
    mark.addView(pill, new FrameLayout.LayoutParams(-1, -1));
    ImageView icon = new ImageView(this);
    icon.setImageDrawable(getDrawable(iconRes).mutate());
    mark.addView(icon, new FrameLayout.LayoutParams(dp(24), dp(24), Gravity.CENTER));
    TextView name = text(slot, label, 12, MUTED, true);
    name.setGravity(Gravity.CENTER);
    name.setSingleLine(true);
    name.setPadding(0, dp(3), 0, 0);
    attachPressFeedback(slot);
    navIcons[index] = icon;
    navLabels[index] = name;
    navPills[index] = pill;
  }

  void accessState(Button button, ImageView badge, boolean granted) {
    button.setText(granted ? "Allowed" : "Allow");
    button.setTextColor(granted ? SECONDARY : INK);
    button.setEnabled(!granted);
    if (badge != null) styleCheckBadge(badge, granted);
  }

  void syncAccessGate() {
    boolean files = Environment.isExternalStorageManager();
    SharedPreferences prefs = getSharedPreferences("Main", 0);
    if (!files && sharing) stopSession(this);
    ready = files && prefs.getBoolean("setupComplete", false);
    gateView.setVisibility(ready ? View.GONE : View.VISIBLE);
    mainView.setVisibility(ready ? View.VISIBLE : View.GONE);
    syncBack();
    if (!ready) {
      accessState(filesAccess, filesCheck, files);
      boolean showNotif = Build.VERSION.SDK_INT >= 33;
      if (notificationsCheck != null) {
        ((View) notificationsCheck.getParent()).setVisibility(showNotif ? View.VISIBLE : View.GONE);
      }
      accessState(
          notificationsAccess,
          notificationsCheck,
          !showNotif
              || checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)
                  == android.content.pm.PackageManager.PERMISSION_GRANTED);
      PowerManager pm = getSystemService(PowerManager.class);
      accessState(
          batteryAccess,
          batteryCheck,
          pm != null && pm.isIgnoringBatteryOptimizations(getPackageName()));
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
    if (batteryRow == null || batteryStateValue == null) return;
    PowerManager pm = getSystemService(PowerManager.class);
    boolean unrestricted = pm != null && pm.isIgnoringBatteryOptimizations(getPackageName());
    batteryStateValue.setText(unrestricted ? "Allowed" : "Allow");
    batteryStateValue.setTextColor(unrestricted ? SECONDARY : INK);
  }

  protected void onNewIntent(Intent intent) {
    super.onNewIntent(intent);
    setIntent(intent);
    if (ready && Environment.isExternalStorageManager()) handleShareIntent(intent);
  }

  static volatile Nearby nativeNearby;

  static boolean nearbyRunning() {
    return nativeNearby != null;
  }

  String syncRecipient;
  static final Map<String, String> syncs = new LinkedHashMap<>();
  static JSONArray peers = new JSONArray();
  static final Map<String, String> jobs = new LinkedHashMap<>();
  TextView nearbyStatus, pickerStatus;
  Motion.Bar nearbyBar;
  Dialog nearbyDialog;
  Runnable refreshPicker;

  void startNearby() {
    if (nearbyRunning()) return;
    Nearby[] owner = new Nearby[1];
    owner[0] =
        new Nearby(
            new File(getFilesDir(), "nearby"),
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
            Build.MODEL,
            readOnly(),
            socket ->
                android.net.ssl.SSLSockets.exportKeyingMaterial(socket, NearbyTLS.LABEL, null, 4),
            event ->
                mainHandler.post(
                    () -> {
                      if (nativeNearby == owner[0]) nearbyEvent(event);
                    }),
            () ->
                mainHandler.post(
                    () -> {
                      if (nativeNearby != owner[0]) return;
                      nativeNearby = null;
                      if (activeUI != null)
                        activeUI.nearbyStatus.setText(
                            "Nearby stopped. Restart sharing to reconnect.");
                    }));
    nativeNearby = owner[0];
    nativeNearby.start();
  }

  static void nearbyCommand(String op, String id, JSONArray paths, String ip) {
    Nearby engine = nativeNearby;
    if (engine != null) engine.command(op, id, paths, ip);
    else if (activeUI != null) activeUI.notice("Start sharing first.");
  }

  static void nearbyEvent(JSONObject ev) {
    Main ui = activeUI;
    String type = ev.optString("Type"), id = ev.optString("ID"), message = ev.optString("Text");
    if (type.equals("sync")) syncs.put(id, message);
    else if (type.equals("unsync")) syncs.remove(id);
    else if (type.equals("peers")) {
      JSONArray next = ev.optJSONArray("Peers");
      if (next == null) next = new JSONArray();
      // Keep focus and scroll position when a discovery heartbeat changes nothing.
      if (next.toString().equals(peers.toString())) return;
      peers = next;
    } else if (type.equals("ask")) {
      if (ui == null || !ui.resumed || ui.isDestroyed() || ui.isFinishing()) {
        nearbyCommand("deny", id, null, "");
        return;
      }
      java.util.concurrent.atomic.AtomicBoolean answered =
          new java.util.concurrent.atomic.AtomicBoolean(false);
      Runnable replyDeny =
          () -> {
            if (answered.compareAndSet(false, true)) nearbyCommand("deny", id, null, "");
          };
      Dialog dialog =
          ui.showSheet(
              "Lightspeed Nearby",
              message,
              "Accept",
              () -> {
                if (answered.compareAndSet(false, true)) nearbyCommand("accept", id, null, "");
              },
              null,
              null,
              "Decline",
              replyDeny,
              false);
      Runnable timeout = () -> dismissSafely(dialog);
      ui.askDialog = dialog;
      ui.askTimeout = timeout;
      dialog.setOnDismissListener(
          d -> {
            mainHandler.removeCallbacks(timeout);
            if (ui.askDialog == dialog) {
              ui.askDialog = null;
              ui.askTimeout = null;
            }
            replyDeny.run();
          });
      mainHandler.postDelayed(timeout, 79000);
      return;
    } else {
      if (type.equals("job")) jobs.put(id, message);
      if (type.equals("complete")) {
        jobs.remove(id);
        if (!message.equals("Removed from queue"))
          recordCompletion(appContext, message, !id.isEmpty(), ev.optLong("Total"));
      }
      if (ui == null) return;
      boolean progress = type.equals("progress");
      if (progress) {
        double fraction = ev.optDouble("Done") / Math.max(1, ev.optDouble("Total"));
        ui.nearbyBar.set((float) fraction, 0f);
        message += " (" + (int) (fraction * 100) + "%)";
      }
      Motion.reveal(ui.nearbyBar, progress);
      ui.nearbyStatus.setText(message);
      if (ui.pickerStatus != null) ui.pickerStatus.setText(message);
      if (progress) return;
    }
    if (ui != null && ui.refreshPicker != null) ui.refreshPicker.run();
  }

  void chooseNearby(java.util.function.Consumer<String> send) {
    if (!sharing) {
      showSheet(
          "Start sharing?",
          "Nearby discovery and Android storage sharing will stay on until you stop sharing."
              + " Previously trusted computers can reconnect.",
          "Start sharing",
          () -> {
            start();
            if (sharing) chooseNearby(send);
          },
          null,
          null,
          "Cancel",
          null,
          false);
      return;
    }
    if (!nearbyRunning()) startNearby();
    if (!nearbyRunning()) return;
    LinearLayout sheet = new LinearLayout(this);
    Dialog dialog = sheetDialog(sheet);
    nearbyDialog = dialog;
    LinearLayout header = new LinearLayout(this);
    header.setGravity(Gravity.CENTER_VERTICAL);
    TextView heading =
        text(header, send == null ? "Nearby devices" : "Send to device", 22, INK, true);
    heading.setLetterSpacing(-0.025f);
    heading.setAccessibilityHeading(true);
    heading.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
    ImageButton close = iconButton(R.drawable.ic_close, INK, "Close");
    close.setOnClickListener(v -> dialog.dismiss());
    header.addView(close, new LinearLayout.LayoutParams(dp(48), dp(48)));
    sheet.addView(header, new LinearLayout.LayoutParams(-1, -2));
    ScrollView scroll = new ScrollView(this);
    scroll.setVerticalScrollBarEnabled(false);
    sheet.addView(scroll, new LinearLayout.LayoutParams(-1, -2, 1f));
    LinearLayout body = new LinearLayout(this);
    body.setOrientation(LinearLayout.VERTICAL);
    body.setPadding(0, dp(4), 0, dp(4));
    // Hold the first focus so the address field does not open the keyboard by itself.
    body.setFocusableInTouchMode(true);
    scroll.addView(body);
    pickerStatus = text(body, nearbyStatus.getText().toString(), 14, SECONDARY, false);
    LinearLayout rows = new LinearLayout(this);
    rows.setOrientation(LinearLayout.VERTICAL);
    body.addView(rows);
    hairline(body, 16, 12);
    text(body, "Find a device manually", 15, INK, true);
    TextView ipLabel = text(body, "IP address", 13, SECONDARY, false);
    LinearLayout.LayoutParams iplLp = new LinearLayout.LayoutParams(-1, -2);
    iplLp.topMargin = dp(8);
    ipLabel.setLayoutParams(iplLp);
    EditText ip = new EditText(this);
    ip.setHint("192.168.1.8");
    ip.setSingleLine(true);
    ip.setTextColor(INK);
    ip.setHintTextColor(MUTED);
    ip.setMinHeight(dp(48));
    ip.setInputType(
        android.text.InputType.TYPE_CLASS_TEXT
            | android.text.InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
    ip.setImeOptions(android.view.inputmethod.EditorInfo.IME_ACTION_SEARCH);
    body.addView(ip);
    Button find = wideButton(body, 10);
    styleWide(find, "Find by IP", 0, false);
    find.setOnClickListener(
        v -> {
          String address = ip.getText().toString().trim();
          if (!android.util.Patterns.IP_ADDRESS.matcher(address).matches()) {
            ip.setError("Enter an IPv4 address, like 192.168.1.8");
            ip.requestFocus();
            return;
          }
          TextView feedback = pickerStatus;
          String looking = "Looking for " + address + "…";
          feedback.setText(looking);
          feedback.postDelayed(
              () -> {
                if (feedback == pickerStatus && looking.contentEquals(feedback.getText()))
                  feedback.setText(nearbyStatus.getText());
              },
              4000);
          nearbyCommand("probe", "", null, address);
          scroll.smoothScrollTo(0, 0);
        });
    ip.setOnEditorActionListener(
        (v, action, event) -> {
          if (action != android.view.inputmethod.EditorInfo.IME_ACTION_SEARCH) return false;
          return find.performClick();
        });
    refreshPicker =
        () -> {
          rows.removeAllViews();
          if (peers.length() == 0)
            text(
                rows,
                "Open Lightspeed on the other device and connect to the same network.",
                14,
                SECONDARY,
                false);
          for (int i = 0; i < peers.length(); i++) {
            JSONObject p = peers.optJSONObject(i);
            if (p == null) continue;
            String id = p.optString("ID");
            String shortId = id.length() > 6 ? id.substring(0, 6) : id;
            LinearLayout device = card(rows, 10);
            device.setBackground(rounded(SURFACE, 16, 0, 0));
            LinearLayout titleRow = new LinearLayout(this);
            titleRow.setGravity(Gravity.CENTER_VERTICAL);
            TextView peerName = text(titleRow, p.optString("Name"), 16, INK, true);
            peerName.setSingleLine();
            peerName.setEllipsize(TextUtils.TruncateAt.END);
            peerName.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
            TextView idBadge = monoLabel(titleRow, shortId, 12, SECONDARY);
            idBadge.setPadding(dp(8), 0, 0, 0);
            device.addView(titleRow, new LinearLayout.LayoutParams(-1, -2));
            boolean known = p.optBoolean("Known");
            boolean online = p.optBoolean("Online");
            String subtitle =
                online
                    ? (known ? "Paired on " : "Found at ") + p.optString("IP")
                    : (known ? "Paired, offline" : "Offline");
            text(device, subtitle, 13, SECONDARY, false);
            if (send != null) {
              Button choose = wideButton(device, 12);
              styleWide(
                  choose,
                  online ? "Send" : "Queue until online",
                  online ? R.drawable.ic_send : 0,
                  online);
              choose.setOnClickListener(
                  v -> {
                    dialog.dismiss();
                    send.accept(id);
                  });
            } else {
              if (known)
                ghostButton(device, "Sync folder to this device", INK)
                    .setOnClickListener(
                        v -> {
                          syncRecipient = id;
                          dialog.dismiss();
                          try {
                            startActivityForResult(
                                new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), 4838);
                          } catch (ActivityNotFoundException e) {
                            notice("No folder picker is available on this device.");
                          }
                        });
              if (known)
                ghostButton(device, "Forget device", DANGER)
                    .setOnClickListener(v -> nearbyCommand("forget", id, null, ""));
            }
          }
          if (send != null) return;
          if (!syncs.isEmpty())
            text(rows, "One-way sync", 16, INK, true).setPadding(0, dp(16), 0, dp(2));
          for (Map.Entry<String, String> entry : syncs.entrySet()) {
            LinearLayout syncCard = card(rows, 8);
            syncCard.setBackground(rounded(SURFACE, 16, 0, 0));
            text(syncCard, entry.getValue(), 14, INK, true);
            ghostButton(syncCard, "Stop sync", DANGER)
                .setOnClickListener(v -> nearbyCommand("unsync", entry.getKey(), null, ""));
          }
          if (!jobs.isEmpty())
            text(rows, "Transfer queue", 16, INK, true).setPadding(0, dp(16), 0, dp(2));
          for (Map.Entry<String, String> entry : jobs.entrySet()) {
            LinearLayout jobCard = card(rows, 8);
            jobCard.setBackground(rounded(SURFACE, 16, 0, 0));
            text(jobCard, entry.getValue(), 14, INK, true);
            ghostButton(jobCard, "Retry", INK)
                .setOnClickListener(v -> nearbyCommand("retry", entry.getKey(), null, ""));
            ghostButton(jobCard, "Remove from queue", DANGER)
                .setOnClickListener(v -> nearbyCommand("discard", entry.getKey(), null, ""));
          }
        };
    dialog.setOnDismissListener(
        d -> {
          // This runs after a reopened picker may already have replaced this one.
          if (nearbyDialog != dialog) return;
          refreshPicker = null;
          pickerStatus = null;
          nearbyDialog = null;
        });
    refreshPicker.run();
    dialog.show();
  }

  @Override
  protected void onActivityResult(int requestCode, int resultCode, Intent data) {
    super.onActivityResult(requestCode, resultCode, data);
    if (requestCode == 4838
        && resultCode == RESULT_OK
        && data != null
        && data.getData() != null
        && syncRecipient != null) {
      Uri tree = data.getData();
      if (!"com.android.externalstorage.documents".equals(tree.getAuthority())) {
        notice("Select a folder in internal storage.");
        return;
      }
      String doc;
      try {
        doc = android.provider.DocumentsContract.getTreeDocumentId(tree);
      } catch (IllegalArgumentException e) {
        notice("Select a folder in internal storage.");
        return;
      }
      if (doc == null || !doc.startsWith("primary:") || doc.length() <= 8) {
        notice("Select a folder in internal storage.");
        return;
      }
      File storageRoot = Environment.getExternalStorageDirectory();
      File rawFolder = new File(storageRoot, doc.substring(8));
      final File folder;
      try {
        String rootCanonical = storageRoot.getCanonicalPath() + File.separator;
        String folderCanonical = rawFolder.getCanonicalPath();
        if (!folderCanonical.startsWith(rootCanonical)) {
          notice("Select a folder in internal storage.");
          return;
        }
        folder = new File(folderCanonical);
      } catch (IOException e) {
        notice("Select a folder in internal storage.");
        return;
      }
      String peer = syncRecipient;
      showSheet(
          "Sync this folder?",
          folder.getAbsolutePath()
              + " and future changes will be sent to the selected device while sharing is on.",
          "Start one-way sync",
          () -> nearbyCommand("sync", peer, new JSONArray().put(folder.getAbsolutePath()), ""),
          null,
          null,
          "Cancel",
          null,
          false);
      return;
    }
    if (requestCode != 4837 || resultCode != RESULT_OK || data == null || !ready) return;
    ArrayList<Uri> selected = new ArrayList<>();
    ClipData clip = data.getClipData();
    if (clip != null) {
      for (int i = 0; i < clip.getItemCount(); i++) {
        Uri item = clip.getItemAt(i).getUri();
        if (item != null) selected.add(item);
      }
    } else if (data.getData() != null) selected.add(data.getData());
    if (!selected.isEmpty())
      handleShareIntent(
          new Intent(Intent.ACTION_SEND_MULTIPLE)
              .putParcelableArrayListExtra(Intent.EXTRA_STREAM, selected));
  }

  void handleShareIntent(Intent intent) {
    if (intent == null) return;
    String action = intent.getAction();
    if (!Intent.ACTION_SEND.equals(action) && !Intent.ACTION_SEND_MULTIPLE.equals(action)) return;
    intent.setAction(Intent.ACTION_MAIN);
    chooseNearby(id -> acceptShare(intent, action, id));
  }

  void acceptShare(Intent intent, String action, String recipient) {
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
            "Up to 8 GiB. Private copies are removed after delivery or removal from the queue.",
            null,
            null,
            null,
            null,
            "Cancel import",
            cancel::cancel,
            false);
    importSheet.setOnCancelListener(dialog -> cancel.cancel());
    new Thread(() -> importFiles(uris, cancel, recipient)).start();
  }

  void importFiles(List<Uri> uris, CancellationSignal cancel, String recipient) {
    JSONArray paths = new JSONArray();
    File dir = new File(getFilesDir(), "nearby/imports/" + UUID.randomUUID());
    int queued = 0;
    long remaining = MAX_SHARE_BYTES;
    String failure = null;
    byte[] buffer = new byte[131072];
    try {
      if (!dir.isDirectory() && !dir.mkdirs()) throw new IOException();
      for (Uri uri : uris) {
        cancel.throwIfCanceled();
        if (uri == null
            || !"content".equals(uri.getScheme())
            || (getPackageName() + ".updates").equals(uri.getAuthority())) continue;
        String name = sanitizeImportName(queryDisplayName(uri, cancel), System.currentTimeMillis());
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
          paths.put(target.getAbsolutePath());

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
      if (reason != null || count == 0 || !nearbyRunning()) {
        for (int i = 0; i < count; i++) new File(paths.optString(i)).delete();
        dir.delete();
      }
      mainHandler.post(
          () -> {
            if (shareImport != cancel) return;
            shareImport = null;
            dismissSafely(importSheet);
            importSheet = null;
            if (isDestroyed() || isFinishing()) {
              if (reason == null && count > 0 && nearbyRunning())
                nearbyCommand("send", recipient, paths, "");
              return;
            }
            if (reason != null) {
              notice(reason);
              return;
            }
            if (count == 0) {
              notice("Couldn’t read the shared files.");
              return;
            }
            nearbyCommand("send", recipient, paths, "");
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

  static boolean isTrustedHash(String tokenHash) {
    if (tokenHash == null) return false;
    byte[] candidate = Server.utf(tokenHash.toLowerCase(Locale.US));
    for (String stored : trustedHashes) {
      if (stored.length() == 64 && MessageDigest.isEqual(Server.utf(stored), candidate))
        return true;
    }
    return false;
  }

  public boolean isTrusted(String tokenHash) {
    return isTrustedHash(tokenHash);
  }

  void showTrusted() {
    trustedList.removeAllViews();
    int count = trustedHosts.length();
    if (trustedCountValue != null) trustedCountValue.setText(String.valueOf(count));
    revokeAll.setVisibility(count >= 2 ? View.VISIBLE : View.GONE);
    if (count == 0) {
      TextView empty =
          text(trustedList, "Approve a computer over Wi-Fi to add it here.", 14, SECONDARY, false);
      empty.setPadding(0, dp(8), 0, dp(8));
      return;
    }
    for (int i = 0; i < count; i++) {
      JSONObject item = trustedHosts.optJSONObject(i);
      if (item == null) continue;
      final String hash = item.optString("hash", "");
      LinearLayout row = new LinearLayout(this);
      row.setGravity(Gravity.CENTER_VERTICAL);
      row.setPadding(0, dp(8), 0, dp(8));
      FrameLayout macBox = new FrameLayout(this);
      macBox.setBackground(rounded(SURFACE, 10, 0, 0));
      ImageView mac = new ImageView(this);
      mac.setScaleType(ImageView.ScaleType.FIT_CENTER);
      mac.setImageDrawable(symbol(R.drawable.ic_mac, INK));
      FrameLayout.LayoutParams mp = new FrameLayout.LayoutParams(dp(18), dp(18));
      mp.gravity = Gravity.CENTER;
      macBox.addView(mac, mp);
      LinearLayout.LayoutParams macLp = new LinearLayout.LayoutParams(dp(36), dp(36));
      macLp.rightMargin = dp(12);
      row.addView(macBox, macLp);
      trustedList.addView(row);
      TextView name = text(row, item.optString("name", "computer"), 15, INK, true);
      name.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
      name.setSingleLine();
      name.setEllipsize(TextUtils.TruncateAt.END);
      Button remove = ghostButton(row, "Remove", DANGER);
      remove.setOnClickListener(
          v -> {
            synchronized (this) {
              for (int j = trustedHosts.length() - 1; j >= 0; j--) {
                JSONObject existing = trustedHosts.optJSONObject(j);
                if (existing != null && hash.equals(existing.optString("hash", ""))) {
                  trustedHosts.remove(j);
                  break;
                }
              }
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

  void notice(String text) {
    if (!isDestroyed() && !isFinishing()) Toast.makeText(this, text, Toast.LENGTH_LONG).show();
  }

  static void recordCompletion(Context ctx, String name, boolean sent, long bytes) {
    if (ctx == null) return;
    long time = System.currentTimeMillis();
    mainHandler.post(
        () -> {
          JSONArray list;
          try {
            list = new JSONArray(ctx.getSharedPreferences("Main", 0).getString("history", "[]"));
          } catch (JSONException e) {
            list = new JSONArray();
          }
          list.put(new JSONArray().put(name).put(sent).put(Math.max(0L, bytes)).put(time));
          while (list.length() > 100) list.remove(0);
          ctx.getSharedPreferences("Main", 0).edit().putString("history", list.toString()).apply();
          Main ui = activeUI;
          if (ui != null && !ui.isDestroyed() && !ui.isFinishing()) {
            ui.entries = list;
            ui.showHistory();
          }
        });
  }

  public void completed(String name, boolean sent, long bytes) {
    recordCompletion(appContext != null ? appContext : this, name, sent, bytes);
  }

  void openHistoryFile(String rawName) {
    if (rawName == null || rawName.isEmpty()) return;
    String leaf = new File(rawName).getName();
    Uri contentUri = null;
    try (Cursor cursor =
        getContentResolver()
            .query(
                android.provider.MediaStore.Files.getContentUri("external"),
                new String[] {android.provider.MediaStore.MediaColumns._ID},
                android.provider.MediaStore.MediaColumns.DISPLAY_NAME + "=?",
                new String[] {leaf},
                android.provider.MediaStore.MediaColumns.DATE_MODIFIED + " DESC")) {
      if (cursor != null && cursor.moveToFirst()) {
        long id = cursor.getLong(0);
        contentUri =
            ContentUris.withAppendedId(
                android.provider.MediaStore.Files.getContentUri("external"), id);
      }
    } catch (Exception ignored) {
    }
    if (contentUri == null) {
      notice("File not found on this device.");
      return;
    }
    try {
      String ext = fileExtension(leaf);
      String mime =
          ext.isEmpty()
              ? null
              : android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext);
      if (mime == null || mime.isEmpty()) mime = "*/*";
      Intent open = new Intent(Intent.ACTION_VIEW);
      open.setDataAndType(contentUri, mime);
      open.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_GRANT_READ_URI_PERMISSION);
      startActivity(Intent.createChooser(open, "Open " + leaf));
    } catch (Exception e) {
      notice("No app available to open this file.");
    }
  }

  void showHistory() {
    records.removeAllViews();
    int count = entries.length();
    if (transfersCountValue != null) transfersCountValue.setText(String.valueOf(count));
    clear.setVisibility(count == 0 ? View.GONE : View.VISIBLE);
    more.setVisibility(count > 5 ? View.VISIBLE : View.GONE);
    more.setText(expanded ? "Show less" : "Show all (" + count + ")");
    if (count == 0) {
      TextView empty = text(records, "Completed transfers will appear here.", 15, SECONDARY, false);
      empty.setGravity(Gravity.CENTER);
      empty.setPadding(dp(16), dp(72), dp(16), dp(72));
      empty.setLayoutParams(new LinearLayout.LayoutParams(-1, -2));
      return;
    }
    java.text.DateFormat timeFmt = java.text.DateFormat.getTimeInstance(java.text.DateFormat.SHORT);
    Calendar today = Calendar.getInstance();
    Calendar yesterday = Calendar.getInstance();
    yesterday.add(Calendar.DAY_OF_YEAR, -1);
    String lastSection = "";
    int start = Math.max(0, count - (expanded ? 100 : 5));
    for (int i = count - 1; i >= start; i--) {
      JSONArray item = entries.optJSONArray(i);
      if (item == null) continue;
      final String fileName = item.optString(0);
      boolean sent = item.optBoolean(1);
      long ts = item.optLong(3);
      Calendar cal = Calendar.getInstance();
      cal.setTimeInMillis(ts);
      String section;
      if (cal.get(Calendar.YEAR) == today.get(Calendar.YEAR)
          && cal.get(Calendar.DAY_OF_YEAR) == today.get(Calendar.DAY_OF_YEAR)) {
        section = "Today";
      } else if (cal.get(Calendar.YEAR) == yesterday.get(Calendar.YEAR)
          && cal.get(Calendar.DAY_OF_YEAR) == yesterday.get(Calendar.DAY_OF_YEAR)) {
        section = "Yesterday";
      } else {
        section = "Earlier";
      }
      if (!section.equals(lastSection)) {
        TextView secLabel = text(records, section, 14, SECONDARY, true);
        secLabel.setPadding(0, lastSection.isEmpty() ? dp(6) : dp(16), 0, dp(6));
        lastSection = section;
      }

      LinearLayout row = new LinearLayout(this);
      row.setGravity(Gravity.CENTER_VERTICAL);
      row.setPadding(dp(14), dp(12), dp(12), dp(12));
      row.setBackground(
          new RippleDrawable(
              ColorStateList.valueOf(RIPPLE),
              rounded(SURFACE_MUTED, 16, 0, 0),
              rounded(Color.WHITE, 16, 0, 0)));
      row.setOnClickListener(v -> openHistoryFile(fileName));
      LinearLayout.LayoutParams rLp = new LinearLayout.LayoutParams(-1, -2);
      rLp.bottomMargin = dp(6);
      records.addView(row, rLp);

      FrameLayout thumb = new FrameLayout(this);
      thumb.setBackground(rounded(SURFACE, 9, 0, 0));
      ImageView icon = new ImageView(this);
      icon.setScaleType(ImageView.ScaleType.FIT_CENTER);
      icon.setImageDrawable(symbol(R.drawable.ic_arrow, sent ? INK : SECONDARY));
      icon.setRotation(sent ? 45 : 225);
      FrameLayout.LayoutParams icLp = new FrameLayout.LayoutParams(dp(16), dp(16));
      icLp.gravity = Gravity.CENTER;
      thumb.addView(icon, icLp);
      LinearLayout.LayoutParams thLp = new LinearLayout.LayoutParams(dp(34), dp(34));
      thLp.rightMargin = dp(10);
      row.addView(thumb, thLp);

      TextView name = text(row, fileName, 15, INK, true);
      name.setSingleLine();
      name.setEllipsize(TextUtils.TruncateAt.MIDDLE);
      name.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));

      LinearLayout metaCol = new LinearLayout(this);
      metaCol.setOrientation(LinearLayout.VERTICAL);
      metaCol.setGravity(Gravity.END);
      LinearLayout.LayoutParams mcLp = new LinearLayout.LayoutParams(-2, -2);
      mcLp.leftMargin = dp(10);
      row.addView(metaCol, mcLp);

      TextView size = text(metaCol, amount(item.optLong(2)), 13, INK, true);
      size.setFontFeatureSettings("tnum");
      size.setGravity(Gravity.END);
      TextView timeView = text(metaCol, timeFmt.format(new Date(ts)), 12, MUTED, false);
      timeView.setFontFeatureSettings("tnum");
      timeView.setGravity(Gravity.END);
      timeView.setPadding(0, dp(2), 0, 0);

      ImageView chev = new ImageView(this);
      chev.setImageDrawable(symbol(R.drawable.ic_chevron, MUTED));
      LinearLayout.LayoutParams chLp = new LinearLayout.LayoutParams(dp(14), dp(14));
      chLp.leftMargin = dp(6);
      row.addView(chev, chLp);
    }
  }

  public void onResume() {
    super.onResume();
    resumed = true;
    activeUI = this;
    syncAccessGate();
    updates.resume();
  }

  void showRunningState() {
    String ip = activeIP != null ? activeIP : "";
    statusDot.setBackground(rounded(LIVE, 99, 0, 0));
    statusDotText.setText("Active");
    statusDotText.setTextColor(INK);
    beacon(true);
    ipLine.setText(ip);
    Motion.reveal(ipLine, true);
    toggle.setEnabled(true);
    stylePrimaryButton(true);
    Motion.text(status, "Ready to transfer");
    String pin = fingerprint;
    if (deviceIdValue != null) {
      deviceIdValue.setText(
          pin == null || pin.length() < 6 ? "—" : pin.substring(pin.length() - 6));
    }
    if (modeValue != null) modeValue.setText(readOnly() ? "Read-only" : "Read-write");
    details.setText("Trusted computers can connect in the background.");
  }

  void beacon(boolean active) {
    beaconDisc.setBackground(rounded(active ? INK : SURFACE, 99, 0, 0));
    beaconIcon.setImageDrawable(symbol(R.drawable.ic_wifi, active ? SURFACE : SECONDARY));
    pulse.setActive(active);
  }

  void idle() {
    Motion.reveal(liveCard, false);
    Motion.reveal(ipLine, false);
    statusDot.setBackground(rounded(MUTED, 99, 0, 0));
    statusDotText.setText("Off");
    statusDotText.setTextColor(SECONDARY);
    beacon(false);
    if (deviceIdValue != null) deviceIdValue.setText("—");
    if (modeValue != null) modeValue.setText(readOnly() ? "Read-only" : "Read-write");
    toggle.setEnabled(true);
    stylePrimaryButton(false);
    Motion.text(status, "Connect your computer");
    details.setText(
        "Use the same Wi-Fi network on both devices. Connect USB for faster transfers.");
  }

  InetAddress address() throws Exception {
    ConnectivityManager cm = getSystemService(ConnectivityManager.class);
    if (cm == null) throw new IOException("Connect to a private Wi-Fi network first.");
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

  static volatile boolean sharing;
  static ConnectivityManager.NetworkCallback wifiCallback;
  static NsdManager.RegistrationListener registration;

  @Override
  public void onPause() {
    resumed = false;
    super.onPause();
  }

  void watchWifi() {
    if (wifiCallback != null) return;
    ConnectivityManager cm =
        appContext != null ? appContext.getSystemService(ConnectivityManager.class) : null;
    if (cm == null) return;
    wifiCallback = new WifiWatcher();
    try {
      cm.registerNetworkCallback(
          new NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(),
          wifiCallback);
    } catch (RuntimeException ignored) {
      wifiCallback = null;
    }
  }

  static final class WifiWatcher extends ConnectivityManager.NetworkCallback {
    void changed() {
      mainHandler.post(
          () -> {
            Main owner = activeUI;
            if (owner != null && !owner.isDestroyed() && !owner.isFinishing()) {
              owner.restoreSharing();
            } else if (sharing && appContext != null) {
              if (!Environment.isExternalStorageManager()) stopSession(appContext);
            }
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
          && (trustedHosts.length() > 0 || new File(getFilesDir(), "nearby/identity.json").exists())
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
    NsdManager nsd = appContext != null ? appContext.getSystemService(NsdManager.class) : null;
    if (nsd == null) return;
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
      nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, registration);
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
    startNearby();
    bindRetries = 0;
    getSharedPreferences("Main", 0).edit().putBoolean("resumeSharing", true).apply();
    restoreSharing();
  }

  // Activity-free listener shared with background Server threads so rotating or closing Main
  // never retains a destroyed Activity instance.
  static final Server.Listener SESSION_LISTENER =
      new Server.Listener() {
        public boolean approve(String token) throws Exception {
          return approveHost(token, "computer");
        }

        public boolean approveHost(String token, String hostName) throws Exception {
          return Main.requestApproval(token, hostName);
        }

        public boolean isTrusted(String tokenHash) {
          return isTrustedHash(tokenHash);
        }

        public boolean readOnly() {
          return readOnlyPref(appContext);
        }

        public void changed(File f) {
          scanFiles(new String[] {f.getPath()});
        }

        public void changedBatch(List<File> files) {
          String[] paths = new String[files.size()];
          for (int i = 0; i < paths.length; i++) paths[i] = files.get(i).getPath();
          scanFiles(paths);
        }

        public void completed(String name, boolean sent, long bytes) {
          recordCompletion(appContext, name, sent, bytes);
        }

        public void pairedByCable() {
          onPairedByCable();
        }

        public void progress(
            String phase, long usb, long wifi, int available, int chunksDone, int chunksTotal) {
          reportProgress(phase, usb, wifi, available, chunksDone, chunksTotal);
        }
      };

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
                Server s = new Server(tls, ip, rootDir, Build.MODEL, f.getName(), SESSION_LISTENER);
                try (FileOutputStream stream = new FileOutputStream(f)) {
                  stream.write(
                      Server.utf(
                          "LIGHTSPEED2\n" + ip.getHostAddress() + "\n" + pin + "\n" + f.getName()));
                } catch (Exception e) {
                  s.close();
                  throw e;
                }
                SESSION_LISTENER.changed(f);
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
                      ShareService.update(ctx, "Ready on " + activeIP);
                      Main ui = activeUI;
                      if (ui != null && !ui.isDestroyed() && !ui.isFinishing()) {
                        ui.showRunningState();
                        ui.restoreSharing();
                      }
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
                              Main ui = activeUI;
                              if (sharing && gen == generation && ui != null) ui.restoreSharing();
                            },
                            delay);
                        return;
                      }
                      endSharing(ctx);
                      Main ui = activeUI;
                      if (ui != null && !ui.isDestroyed() && !ui.isFinishing()) {
                        ui.idle();
                        String msg = e.getMessage();
                        ui.details.setText(
                            "Couldn’t start sharing. " + (msg != null ? msg : "Try again."));
                      }
                    });
              }
            })
        .start();
  }

  static void onPairedByCable() {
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

  public void pairedByCable() {
    onPairedByCable();
  }

  public boolean approve(String token) throws Exception {
    return approveHost(token, "computer");
  }

  public boolean approveHost(String token, String hostName) throws Exception {
    return requestApproval(token, hostName);
  }

  static boolean requestApproval(String token, String hostName) throws Exception {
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
                      + " on your computer. "
                      + (ui.readOnly()
                          ? "Wi-Fi access can read all shared storage."
                          : "Wi-Fi access can read, change and delete files throughout shared"
                              + " storage.")
                      + " Trusted computers reconnect silently with the current access setting.",
                  "Trust this computer",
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
          Runnable timeout = () -> dismissSafely(sheet);
          ui.approvalDialog = sheet;
          ui.approvalTimeout = timeout;
          sheet.setOnDismissListener(
              d -> {
                mainHandler.removeCallbacks(timeout);
                if (ui.approvalDialog == sheet) {
                  ui.approvalDialog = null;
                  ui.approvalTimeout = null;
                }
                wait.countDown();
              });
          mainHandler.postDelayed(timeout, 29000);
        });
    return wait.await(30, TimeUnit.SECONDS) && ok[0] && generation == gen;
  }

  private final Runnable hideLive =
      () -> {
        if (liveCard != null) Motion.reveal(liveCard, false);
      };

  void updateSplitBar(long usb, long wifi, float fraction) {
    float total = Math.max(1f, (float) usb + wifi);
    liveBar.set(fraction * usb / total, fraction * wifi / total);
  }

  String amount(long n) {
    return android.text.format.Formatter.formatShortFileSize(this, Math.max(0L, n));
  }

  public void progress(String phase, long usb, long wifi, int available) {
    progress(phase, usb, wifi, available, 0, 0);
  }

  public void progress(
      String phase, long usb, long wifi, int available, int chunksDone, int chunksTotal) {
    reportProgress(phase, usb, wifi, available, chunksDone, chunksTotal);
  }

  static void reportProgress(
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
                  : usb + wifi == 0
                      ? "Starting transfer"
                      : (phase.equals("verify")
                              ? "Verifying"
                              : phase.equals("done")
                                  ? "Verified"
                                  : phase.equals("send") ? "Receiving" : "Sending")
                          + " over "
                          + mode;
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
          ui.liveTitle.setText(note);
          boolean finished = phase.equals("verify") || phase.equals("done");
          float fraction =
              finished ? 1f : chunksTotal > 1 ? Math.min(1f, (float) chunksDone / chunksTotal) : 0f;
          ui.liveMeta.setText(
              phase.equals("verify")
                  ? "Checking every byte"
                  : phase.equals("done")
                      ? "Complete"
                      : chunksTotal > 1 ? Math.round(fraction * 100) + "%" : "Transferring");
          if (fraction <= 0f || phase.equals("verify")) ui.liveBar.setBusy();
          else ui.updateSplitBar(usb, wifi, fraction);
          if (usb + wifi > 0) {
            ui.usbStat.setText("USB  " + ui.amount(usb));
            ui.wifiStat.setText("Wi-Fi  " + ui.amount(wifi));
          }
          Motion.reveal(ui.liveCard, true);
          if (phase.equals("done")) {
            mainHandler.postDelayed(ui.hideLive, 2500);
          }
        });
  }

  static void scanFiles(String[] paths) {
    Context ctx = appContext;
    if (ctx != null && paths.length > 0) MediaScannerConnection.scanFile(ctx, paths, null, null);
  }

  public void changedBatch(java.util.List<File> files) {
    String[] paths = new String[files.size()];
    for (int i = 0; i < paths.length; i++) paths[i] = files.get(i).getPath();
    Context ctx = appContext != null ? appContext : this;
    if (ctx != null && paths.length > 0) MediaScannerConnection.scanFile(ctx, paths, null, null);
  }

  public void changed(File file) {
    Context ctx = appContext != null ? appContext : this;
    if (ctx != null && file != null)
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
        NsdManager nsd = ctx != null ? ctx.getSystemService(NsdManager.class) : null;
        if (nsd != null) nsd.unregisterService(registration);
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
    if (ctx != null)
      ctx.getSharedPreferences("Main", 0).edit().putBoolean("resumeSharing", false).apply();
    endSharing(ctx);
  }

  static void endSharing(Context ctx) {
    sharing = false;
    Nearby oldNearby = nativeNearby;
    nativeNearby = null;
    if (oldNearby != null) oldNearby.destroy();
    closeListener(ctx, true);
    if (ctx != null) ShareService.stop(ctx);
    runOnMain(
        () -> {
          peers = new JSONArray();
          jobs.clear();
          syncs.clear();
          Main ui = activeUI;
          if (ui != null && !ui.isDestroyed() && !ui.isFinishing()) {
            dismissSafely(ui.nearbyDialog);
            if (ui.nearbyStatus != null) ui.nearbyStatus.setText("Nearby stopped");
            if (ui.nearbyBar != null) Motion.reveal(ui.nearbyBar, false);
            if (!sharing) ui.idle();
          }
        });
  }

  void stop() {
    stopSession(getApplicationContext());
  }

  public void onDestroy() {
    updates.destroy();
    mainHandler.removeCallbacks(hideLive);
    if (askTimeout != null) {
      mainHandler.removeCallbacks(askTimeout);
      askTimeout = null;
    }
    dismissSafely(askDialog);
    askDialog = null;
    if (approvalTimeout != null) {
      mainHandler.removeCallbacks(approvalTimeout);
      approvalTimeout = null;
    }
    dismissSafely(approvalDialog);
    approvalDialog = null;
    if (shareImport != null) {
      shareImport.cancel();
      dismissSafely(importSheet);
      shareImport = null;
      importSheet = null;
    }
    dismissSafely(nearbyDialog);
    nearbyDialog = null;
    if (activeUI == this) activeUI = null;
    super.onDestroy();
  }
}
