package local.ferry;

import android.app.*;
import android.content.*;
import android.content.pm.ServiceInfo;
import android.os.*;

// Keeps Twinport sharing alive in the background with a quiet ongoing notification and Stop button.
public final class ShareService extends Service {
  static final String CHANNEL = "twinport_sharing";
  static final String ACTION_START = "local.ferry.START";
  static final String ACTION_STOP = "local.ferry.STOP";
  static final String ACTION_UPDATE = "local.ferry.UPDATE";
  static final String EXTRA_TEXT = "text";
  static final int NOTIFICATION_ID = 1;

  static volatile Runnable onStopRequested;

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

  private void ensureChannel() {
    NotificationManager nm = getSystemService(NotificationManager.class);
    if (nm == null) return;
    NotificationChannel ch =
        new NotificationChannel(CHANNEL, "Twinport Sharing", NotificationManager.IMPORTANCE_LOW);
    ch.setDescription("Shown while Twinport is ready to transfer files in the background.");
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
        .setSmallIcon(R.drawable.twinport_fg)
        .setContentTitle("Twinport sharing is on")
        .setContentText(text == null || text.isEmpty() ? "Ready on your Wi-Fi network" : text)
        .setOngoing(true)
        .setOnlyAlertOnce(true)
        .setContentIntent(openPending)
        .addAction(new Notification.Action.Builder(null, "Stop", stopPending).build())
        .build();
  }

  public int onStartCommand(Intent intent, int flags, int startId) {
    ensureChannel();
    String action = intent != null ? intent.getAction() : ACTION_START;
    if (ACTION_STOP.equals(action)) {
      Runnable stop = onStopRequested;
      if (stop != null) stop.run();
      stopForeground(STOP_FOREGROUND_REMOVE);
      stopSelf();
      return START_NOT_STICKY;
    }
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

  public IBinder onBind(Intent intent) {
    return null;
  }
}
