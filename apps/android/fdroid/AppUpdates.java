package local.lightspeed;

import android.widget.LinearLayout;

// Store builds delegate all updates to F-Droid.
final class AppUpdates {
  private final Main app;

  AppUpdates(Main app) {
    this.app = app;
  }

  String footer(LinearLayout footer) {
    return app.version;
  }

  void start() {}

  void resume() {}

  void destroy() {}
}
