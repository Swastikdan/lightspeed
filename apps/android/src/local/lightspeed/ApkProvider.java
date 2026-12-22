package local.lightspeed;

import android.content.*;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import java.io.*;

// Minimal read-only provider exposing strictly the cached update APK to Android's package
// installer.
public final class ApkProvider extends ContentProvider {
  static final String AUTHORITY = "local.lightspeed.updates";
  static final String FILE_NAME = "Lightspeed.apk";

  static File updateFile(Context context) {
    File dir = new File(context.getCacheDir(), "updates");
    if (!dir.exists()) dir.mkdirs();
    return new File(dir, FILE_NAME);
  }

  static Uri contentUri() {
    return Uri.parse("content://" + AUTHORITY + "/" + FILE_NAME);
  }

  private File checked(Uri uri) throws FileNotFoundException {
    if (uri == null
        || !AUTHORITY.equals(uri.getAuthority())
        || !("/" + FILE_NAME).equals(uri.getPath())) {
      throw new FileNotFoundException("Not found");
    }
    Context context = getContext();
    if (context == null) throw new FileNotFoundException("Provider unavailable");
    File f = updateFile(context);
    if (!f.isFile()) throw new FileNotFoundException("Update file missing");
    return f;
  }

  public boolean onCreate() {
    return true;
  }

  public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
    if (!"r".equals(mode)) throw new SecurityException("Read-only provider");
    return ParcelFileDescriptor.open(checked(uri), ParcelFileDescriptor.MODE_READ_ONLY);
  }

  public String getType(Uri uri) {
    return "application/vnd.android.package-archive";
  }

  public Cursor query(
      Uri uri, String[] projection, String selection, String[] selectionArgs, String sortOrder) {
    try {
      File f = checked(uri);
      String[] cols =
          projection != null
              ? projection
              : new String[] {OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE};
      MatrixCursor cursor = new MatrixCursor(cols, 1);
      Object[] row = new Object[cols.length];
      for (int i = 0; i < cols.length; i++) {
        if (OpenableColumns.DISPLAY_NAME.equals(cols[i])) row[i] = FILE_NAME;
        else if (OpenableColumns.SIZE.equals(cols[i])) row[i] = f.length();
      }
      cursor.addRow(row);
      return cursor;
    } catch (FileNotFoundException e) {
      return null;
    }
  }

  public Uri insert(Uri uri, ContentValues values) {
    throw new UnsupportedOperationException();
  }

  public int delete(Uri uri, String selection, String[] selectionArgs) {
    throw new UnsupportedOperationException();
  }

  public int update(Uri uri, ContentValues values, String selection, String[] selectionArgs) {
    throw new UnsupportedOperationException();
  }
}
