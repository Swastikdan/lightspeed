package local.lightspeed;

import android.content.*;
import android.net.Uri;
import android.provider.Settings;
import android.view.View;
import android.widget.*;
import java.io.File;

final class AppUpdates {
  private final Main app;
  private Button button;
  private boolean pendingInstall;
  private boolean busy;
  private Runnable startupCheck;

  AppUpdates(Main app) {
    this.app = app;
  }

  private static String safeMessage(Exception e) {
    String msg = e != null ? e.getMessage() : null;
    return msg == null || msg.isEmpty() ? "Try again later." : msg;
  }

  String footer(LinearLayout footer) {
    button = app.ghostButton(footer, "Check for updates", app.SECONDARY);
    button.setOnClickListener(v -> checkUpdates(button, false));
    return "·  " + app.version;
  }

  void start() {
    Updates.cleanupCache(app, app.version);
    destroy();
    startupCheck =
        () -> {
          startupCheck = null;
          if (app.ready && !app.isDestroyed() && !app.isFinishing()) checkUpdates(button, true);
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

  void checkUpdates(Button button, boolean silent) {
    if (busy) return;
    busy = true;
    if (!silent && button != null) {
      button.setEnabled(false);
      button.setText("Checking…");
    }
    new Thread(
            () -> {
              try {
                Updates update = Updates.latest(app.version);
                app.runOnUiThread(
                    () -> {
                      busy = false;
                      if (!silent && button != null) {
                        button.setEnabled(true);
                        button.setText("Check for updates");
                      }
                      if (app.isDestroyed() || app.isFinishing()) return;
                      if (update == null) {
                        if (!silent) app.notice("Lightspeed is up to date.");
                        return;
                      }
                      if (silent
                          && app.liveCard != null
                          && app.liveCard.getVisibility() == View.VISIBLE) {
                        return;
                      }
                      app.showSheet(
                          "Update to " + update.version,
                          update.summary.isEmpty() ? "" : "What’s new\n\n" + update.summary,
                          "Update now",
                          () -> downloadAndInstall(update, button),
                          "Release notes",
                          () -> {
                            try {
                              app.startActivity(new Intent(Intent.ACTION_VIEW, update.releaseUrl));
                            } catch (ActivityNotFoundException e) {
                              app.notice("No browser available to open release notes.");
                            }
                          },
                          "Later",
                          null,
                          false);
                    });
              } catch (Exception e) {
                app.runOnUiThread(
                    () -> {
                      busy = false;
                      if (!silent && button != null) {
                        button.setEnabled(true);
                        button.setText("Check for updates");
                        app.notice("Couldn’t check for updates. " + safeMessage(e));
                      }
                    });
              }
            })
        .start();
  }

  void downloadAndInstall(Updates update, Button button) {
    if (busy) return;
    busy = true;
    if (button != null) {
      button.setEnabled(false);
      button.setText("Downloading…");
    }
    new Thread(
            () -> {
              try {
                update.downloadToCache(
                    app,
                    app.version,
                    pct ->
                        app.runOnUiThread(
                            () -> {
                              if (button != null && !app.isDestroyed() && !app.isFinishing()) {
                                button.setText("Downloading " + pct + "%");
                              }
                            }));
                app.runOnUiThread(
                    () -> {
                      busy = false;
                      if (button != null) {
                        button.setEnabled(true);
                        button.setText("Check for updates");
                      }
                      if (!app.isDestroyed() && !app.isFinishing()) installDownloadedUpdate();
                    });
              } catch (Exception e) {
                app.runOnUiThread(
                    () -> {
                      busy = false;
                      if (button != null) {
                        button.setEnabled(true);
                        button.setText("Check for updates");
                      }
                      app.notice("Update failed. " + safeMessage(e));
                    });
              }
            })
        .start();
  }

  void installDownloadedUpdate() {
    File apk = ApkProvider.updateFile(app);
    if (!apk.isFile()) {
      app.notice("Update file missing. Check again.");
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
      app.startActivity(intent);
    } catch (Exception e) {
      app.notice("Couldn’t open installer. " + safeMessage(e));
    }
  }
}
