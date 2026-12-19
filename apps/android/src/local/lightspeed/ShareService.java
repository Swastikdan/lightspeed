package local.lightspeed;

import android.app.*;
import android.content.*;
import android.content.pm.ServiceInfo;
import android.net.wifi.WifiManager;
import android.os.*;

// Keeps Lightspeed sharing alive in the background across app switches, screen lock, and task
// swiping.
public final class ShareService extends Service {
  static final String CHANNEL = "lightspeed_sharing";
  static final String ACTION_START = "local.lightspeed.START";
  static final String ACTION_STOP = "local.lightspeed.STOP";
  static final String ACTION_UPDATE = "local.lightspeed.UPDATE";
  static final String EXTRA_TEXT = "text";
  static final int NOTIFICATION_ID = 1;
  static final int CLIP_NOTIFICATION_ID = 2;

  static volatile Runnable onStopRequested;
  private WifiManager.WifiLock wifiLock;
  private PowerManager.WakeLock wakeLock;

  static void start(Context context, String text) {
    Intent intent = new Intent(context, ShareService.class);
    intent.setAction(ACTION_START);
    intent.putExtra(EXTRA_TEXT, text);
    context.startForegroundService(intent);
  }

  static void update(Context context, String text) {
    Intent intent = new Intent(context, ShareService.class);
    intent.setAction(ACTION_UPDATE);
    intent.putExtra(EXTRA_TEXT, text);
    try {
      context.startService(intent);
    } catch (Exception ignored) {
    }
  }

  static void stop(Context context) {
    try {
      context.stopService(new Intent(context, ShareService.class));
    } catch (Exception ignored) {
    }
  }

  private void acquireLocks() {
    try {
      if (wakeLock == null) {
        PowerManager pm = getSystemService(PowerManager.class);
        if (pm != null) {
          wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Lightspeed:Service");
          wakeLock.setReferenceCounted(false);
        }
      }
      if (wakeLock != null && !wakeLock.isHeld()) wakeLock.acquire();
      if (wifiLock == null) {
        WifiManager wm = getApplicationContext().getSystemService(WifiManager.class);
        if (wm != null) {
          wifiLock =
              wm.createWifiLock(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "Lightspeed:Service");
          wifiLock.setReferenceCounted(false);
        }
      }
      if (wifiLock != null && !wifiLock.isHeld()) wifiLock.acquire();
    } catch (Exception ignored) {
    }
  }

  private void releaseLocks() {
    try {
      if (wifiLock != null && wifiLock.isHeld()) wifiLock.release();
      if (wakeLock != null && wakeLock.isHeld()) wakeLock.release();
    } catch (Exception ignored) {
    }
  }

  private void ensureChannel() {
    NotificationManager nm = getSystemService(NotificationManager.class);
    if (nm == null) return;
    NotificationChannel ch =
        new NotificationChannel(CHANNEL, "Lightspeed Sharing", NotificationManager.IMPORTANCE_LOW);
    ch.setDescription("Keeps Lightspeed ready for local file transfers in the background.");
    ch.setShowBadge(false);
    nm.createNotificationChannel(ch);
  }

  private Notification buildNotification(String text) {
    Intent openIntent = new Intent(this, Main.class);
    openIntent.setFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
    PendingIntent openPending =
        PendingIntent.getActivity(
            this, 0, openIntent, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);

    Intent stopIntent = new Intent(this, ShareService.class);
    stopIntent.setAction(ACTION_STOP);
    PendingIntent stopPending =
        PendingIntent.getService(
            this, 1, stopIntent, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);

    return new Notification.Builder(this, CHANNEL)
        .setSmallIcon(R.drawable.lightspeed_glyph)
        .setContentTitle("Lightspeed sharing is on")
        .setContentText(text == null || text.isEmpty() ? "Ready on your Wi-Fi network" : text)
        .setOngoing(true)
        .setOnlyAlertOnce(true)
        .setCategory(Notification.CATEGORY_SERVICE)
        .setContentIntent(openPending)
        .addAction(new Notification.Action.Builder(null, "Stop", stopPending).build())
        .build();
  }

  public int onStartCommand(Intent intent, int flags, int startId) {
    if (intent == null && !Main.sharing) {
      stopSelf();
      return START_NOT_STICKY;
    }
    ensureChannel();
    String action = intent != null ? intent.getAction() : ACTION_START;
    if (ACTION_STOP.equals(action)) {
      Runnable stop = onStopRequested;
      if (stop != null) stop.run();
      else Main.stopSession(this);
      releaseLocks();
      stopForeground(STOP_FOREGROUND_REMOVE);
      stopSelf();
      return START_NOT_STICKY;
    }
    acquireLocks();
    String text = intent != null ? intent.getStringExtra(EXTRA_TEXT) : null;
    Notification n = buildNotification(text);
    if (ACTION_UPDATE.equals(action)) {
      NotificationManager nm = getSystemService(NotificationManager.class);
      if (nm != null) nm.notify(NOTIFICATION_ID, n);
    } else if (Build.VERSION.SDK_INT >= 34) {
      startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC);
    } else {
      startForeground(NOTIFICATION_ID, n);
    }
    return START_STICKY;
  }

  @Override
  public void onTimeout(int startId, int fgsType) {
    Main.endSharing(this);
    stopSelf();
  }

  public void onTaskRemoved(Intent rootIntent) {
    // Keep foreground sharing active even if the user swipes Lightspeed out of Recents.
    super.onTaskRemoved(rootIntent);
  }

  static void notifyClip(Context context, String text) {
    if (context == null || text == null || text.isEmpty()) return;
    NotificationManager nm = context.getSystemService(NotificationManager.class);
    if (nm == null) return;
    NotificationChannel ch =
        new NotificationChannel(CHANNEL, "Lightspeed Sharing", NotificationManager.IMPORTANCE_LOW);
    ch.setShowBadge(false);
    nm.createNotificationChannel(ch);

    boolean isUrl = text.startsWith("https://") || text.startsWith("http://");
    String preview = text.length() > 120 ? text.substring(0, 117) + "…" : text;

    Intent copyIntent = new Intent(context, Main.class);
    copyIntent.setFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
    PendingIntent copyPending =
        PendingIntent.getActivity(
            context,
            10,
            copyIntent,
            PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);

    Notification.Builder builder =
        new Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.lightspeed_glyph)
            .setContentTitle(isUrl ? "Link from Mac" : "Copied from Mac")
            .setContentText(preview)
            .setAutoCancel(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentIntent(copyPending);

    if (isUrl) {
      try {
        Intent view = new Intent(Intent.ACTION_VIEW, android.net.Uri.parse(text.trim()));
        view.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        PendingIntent openPending =
            PendingIntent.getActivity(
                context,
                11,
                view,
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        builder.addAction(new Notification.Action.Builder(null, "Open link", openPending).build());
      } catch (Exception ignored) {
      }
    }
    nm.notify(CLIP_NOTIFICATION_ID, builder.build());
  }

  public void onDestroy() {
    releaseLocks();
    super.onDestroy();
  }

  public IBinder onBind(Intent intent) {
    return null;
  }
}
