package local.lightspeed;

import android.content.*;
import android.net.Uri;
import android.provider.Settings;
import android.view.*;
import android.widget.*;
import java.io.File;

final class AppUpdates {
  enum State {
    IDLE,
    CHECKING,
    CURRENT,
    AVAILABLE,
    DOWNLOADING,
    READY,
    FAILED
  }

  private final Main app;
  private State state = State.IDLE;
  private Updates update;
  private int percent = -1;
  private String failure = "";
  private boolean announce;
  private boolean pendingInstall;
  private Runnable startupCheck;

  private TextView status, bannerTitle, bannerDetail;
  private Button action;
  private Motion.Bar bar, bannerBar;
  private View banner;

  AppUpdates(Main app) {
    this.app = app;
  }

  private static String safeMessage(Exception e) {
    String msg = e != null ? e.getMessage() : null;
    return msg == null || msg.isEmpty() ? "Try again later." : msg;
  }

  // Settings always shows the version, the last result and one full-width action.
  void card(LinearLayout parent) {
    LinearLayout card = app.card(parent, 8);
    app.text(card, "Lightspeed " + app.version, 16, app.INK, true);
    status = app.text(card, "", 14, app.SECONDARY, false);
    status.setPadding(0, app.dp(4), 0, 0);
    status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
    bar = new Motion.Bar(app, app.BORDER, app.INK, app.INK);
    LinearLayout.LayoutParams barLp = new LinearLayout.LayoutParams(-1, app.dp(6));
    barLp.topMargin = app.dp(14);
    card.addView(bar, barLp);
    bar.setVisibility(View.GONE);
    action = app.wideButton(card, 14);
    action.setOnClickListener(v -> act());
    render();
  }

  void banner(LinearLayout parent) {
    LinearLayout card = app.card(parent, 14);
    card.setBackground(app.ripple(app.INK, app.INVERSE_RIPPLE, 18));
    LinearLayout row = new LinearLayout(app);
    row.setGravity(Gravity.CENTER_VERTICAL);
    card.addView(row, new LinearLayout.LayoutParams(-1, -2));
    ImageView icon = new ImageView(app);
    icon.setImageDrawable(app.symbol(R.drawable.ic_update, app.SURFACE));
    LinearLayout.LayoutParams iconLp = new LinearLayout.LayoutParams(app.dp(24), app.dp(24));
    iconLp.rightMargin = app.dp(14);
    row.addView(icon, iconLp);
    LinearLayout labels = new LinearLayout(app);
    labels.setOrientation(LinearLayout.VERTICAL);
    row.addView(labels, new LinearLayout.LayoutParams(0, -2, 1f));
    bannerTitle = app.text(labels, "", 16, app.SURFACE, true);
    bannerDetail = app.text(labels, "", 13, app.SURFACE, false);
    bannerDetail.setPadding(0, app.dp(2), 0, 0);
    bannerBar = new Motion.Bar(app, app.SECONDARY, app.SURFACE, app.SURFACE);
    LinearLayout.LayoutParams barLp = new LinearLayout.LayoutParams(-1, app.dp(4));
    barLp.topMargin = app.dp(12);
    card.addView(bannerBar, barLp);
    bannerBar.setVisibility(View.GONE);
    app.attachPressFeedback(card);
    card.setOnClickListener(v -> act());
    banner = card;
    banner.setVisibility(View.GONE);
  }

  void act() {
    if (state == State.AVAILABLE) offer();
    else if (state == State.READY) installDownloadedUpdate();
    else check(false);
  }

  private void set(State next) {
    state = next;
    if (!app.isDestroyed() && !app.isFinishing()) render();
  }

  private void render() {
    if (action == null || banner == null) return;
    String version = update != null ? update.version : "";
    String detail;
    String label;
    switch (state) {
      case CHECKING:
        detail = "Checking for updates…";
        label = "Checking…";
        break;
      case CURRENT:
        detail = "You have the latest version.";
        label = "Check again";
        break;
      case AVAILABLE:
        detail = "Version " + version + " is available.";
        label = "Update now";
        break;
      case DOWNLOADING:
        detail = percent < 0 ? "Downloading " + version + "…" : "Downloading… " + percent + "%";
        label = "Downloading…";
        break;
      case READY:
        detail = "Version " + version + " is ready to install.";
        label = "Install update";
        break;
      case FAILED:
        detail = failure;
        label = "Try again";
        break;
      default:
        detail = "Updates are checked when Lightspeed opens.";
        label = "Check for updates";
    }
    boolean working = state == State.CHECKING || state == State.DOWNLOADING;
    boolean prominent = state == State.AVAILABLE || state == State.READY;
    status.setText(detail);
    status.setTextColor(state == State.FAILED ? app.DANGER : app.SECONDARY);
    app.styleWide(action, label, working ? 0 : R.drawable.ic_update, prominent);
    action.setEnabled(!working);
    action.setAlpha(working ? 0.6f : 1f);
    progress(bar, working);
    Motion.reveal(bar, working);

    bannerTitle.setText(
        state == State.READY
            ? "Update ready"
            : state == State.DOWNLOADING ? "Updating Lightspeed" : "Update available");
    bannerDetail.setText(
        state == State.AVAILABLE
            ? "Version " + version + ". Tap to update."
            : state == State.READY ? "Tap to install version " + version + "." : detail);
    banner.setEnabled(state != State.DOWNLOADING);
    progress(bannerBar, state == State.DOWNLOADING);
    bannerBar.setVisibility(state == State.DOWNLOADING ? View.VISIBLE : View.GONE);
    Motion.reveal(banner, prominent || state == State.DOWNLOADING);
  }

  private void progress(Motion.Bar target, boolean working) {
    if (!working) return;
    if (state == State.DOWNLOADING && percent >= 0) target.set(percent / 100f, 0f);
    else target.setBusy();
  }

  void start() {
    Updates.cleanupCache(app, app.version);
    destroy();
    startupCheck =
        () -> {
          startupCheck = null;
          if (app.ready && !app.isDestroyed() && !app.isFinishing()) check(true);
        };
    Main.mainHandler.postDelayed(startupCheck, 1500);
  }

  void destroy() {
    if (startupCheck != null) {
      Main.mainHandler.removeCallbacks(startupCheck);
      startupCheck = null;
    }
  }

  void resume() {
    if (pendingInstall && app.getPackageManager().canRequestPackageInstalls())
      installDownloadedUpdate();
  }

  private void check(boolean silent) {
    // A tap during the quiet launch check takes over that check and reports its result.
    if (!silent) announce = true;
    if (state == State.CHECKING || state == State.DOWNLOADING) return;
    if (silent) announce = false;
    set(State.CHECKING);
    new Thread(
            () -> {
              try {
                Updates latest = Updates.latest(app.version);
                app.runOnUiThread(
                    () -> {
                      update = latest;
                      set(latest == null ? State.CURRENT : State.AVAILABLE);
                      if (latest != null && announce) offer();
                    });
              } catch (Exception e) {
                app.runOnUiThread(
                    () -> {
                      failure = "Couldn’t check for updates. " + safeMessage(e);
                      set(announce ? State.FAILED : State.IDLE);
                    });
              }
            })
        .start();
  }

  private void offer() {
    Updates next = update;
    if (next == null || app.isDestroyed() || app.isFinishing()) return;
    app.showSheet(
        "Update to " + next.version,
        next.summary.isEmpty() ? "" : "What’s new\n\n" + next.summary,
        "Update now",
        () -> download(next),
        "Release notes",
        () -> {
          try {
            app.startActivity(new Intent(Intent.ACTION_VIEW, next.releaseUrl));
          } catch (ActivityNotFoundException e) {
            app.notice("No browser available to open release notes.");
          }
        },
        "Later",
        null,
        false);
  }

  private void download(Updates next) {
    if (state == State.CHECKING || state == State.DOWNLOADING) return;
    percent = -1;
    set(State.DOWNLOADING);
    new Thread(
            () -> {
              try {
                next.downloadToCache(
                    app,
                    app.version,
                    pct ->
                        app.runOnUiThread(
                            () -> {
                              if (state != State.DOWNLOADING) return;
                              percent = pct;
                              set(State.DOWNLOADING);
                            }));
                app.runOnUiThread(
                    () -> {
                      set(State.READY);
                      if (!app.isDestroyed() && !app.isFinishing()) installDownloadedUpdate();
                    });
              } catch (Exception e) {
                app.runOnUiThread(
                    () -> {
                      failure = "Update failed. " + safeMessage(e);
                      set(State.FAILED);
                      if (!app.isDestroyed()) app.notice(failure);
                    });
              }
            })
        .start();
  }

  void installDownloadedUpdate() {
    File apk = ApkProvider.updateFile(app);
    if (!apk.isFile()) {
      pendingInstall = false;
      failure = "Update file missing. Check again.";
      set(State.FAILED);
      return;
    }
    if (!app.getPackageManager().canRequestPackageInstalls()) {
      pendingInstall = true;
      app.showSheet(
          "Allow app updates",
          "Enable “Allow from this source” once so Lightspeed can update itself automatically.",
          "Open Settings",
          () -> {
            try {
              app.startActivity(
                  new Intent(
                      Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                      Uri.parse("package:" + app.getPackageName())));
            } catch (ActivityNotFoundException e) {
              app.notice("Open Lightspeed in Android Settings to allow updates.");
            }
          },
          null,
          null,
          "Not now",
          () -> pendingInstall = false,
          false);
      return;
    }
    pendingInstall = false;
    try {
      Intent intent = new Intent(Intent.ACTION_VIEW);
      intent.setDataAndType(ApkProvider.contentUri(), "application/vnd.android.package-archive");
      intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK);
      app.startActivity(intent);
    } catch (Exception e) {
      app.notice("Couldn’t open installer. " + safeMessage(e));
    }
  }
}
