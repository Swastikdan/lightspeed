package local.lightspeed;

import static java.nio.charset.StandardCharsets.UTF_8;
import static java.nio.file.LinkOption.NOFOLLOW_LINKS;

import java.io.*;
import java.nio.*;
import java.nio.channels.*;
import java.nio.file.*;
import java.nio.file.attribute.BasicFileAttributes;
import java.security.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.regex.Pattern;
import org.json.*;

final class NearbyFiles {
  static final int BLOCK = 256 * 1024;
  static final Pattern ID = Pattern.compile("[a-f0-9]{64}");

  static final class Hold extends IOException {
    Hold(String message) {
      super(message);
    }
  }

  static void require(boolean valid, String message) throws Hold {
    if (!valid) throw new Hold(message);
  }

  static JSONObject object(Object... pairs) {
    JSONObject value = new JSONObject();
    try {
      for (int i = 0; i < pairs.length; i += 2) value.put((String) pairs[i], pairs[i + 1]);
    } catch (JSONException e) {
      throw new IllegalArgumentException(e);
    }
    return value;
  }

  static JSONObject read(Path path) throws Exception {
    return new JSONObject(new String(Files.readAllBytes(path), UTF_8));
  }

  static String state(Path path) throws IOException {
    if (!Files.exists(path)) return "";
    String value = new String(Files.readAllBytes(path), UTF_8);
    return value.length() >= 2 && value.startsWith("\"") && value.endsWith("\"")
        ? value.substring(1, value.length() - 1)
        : "";
  }

  static void store(Path path, Object value) throws IOException {
    String text = value instanceof String ? JSONObject.quote((String) value) : value.toString();
    Path tmp = Files.createTempFile(path.getParent(), ".writing-", null);
    try {
      try (FileOutputStream out = new FileOutputStream(tmp.toFile())) {
        out.write(text.getBytes(UTF_8));
        out.getFD().sync();
      }
      Files.move(tmp, path, StandardCopyOption.ATOMIC_MOVE);
    } finally {
      Files.deleteIfExists(tmp);
    }
  }

  static String hex(byte[] bytes) {
    String digits = "0123456789abcdef";
    StringBuilder result = new StringBuilder(bytes.length * 2);
    for (byte b : bytes)
      result.append(digits.charAt((b & 255) >>> 4)).append(digits.charAt(b & 15));
    return result.toString();
  }

  static String digest(byte[] b) throws GeneralSecurityException {
    return hex(MessageDigest.getInstance("SHA-256").digest(b));
  }

  static String digest(String s) throws GeneralSecurityException {
    return digest(s.getBytes(UTF_8));
  }

  static void updateHash(FileChannel file, long bytes, MessageDigest md, byte[] block)
      throws Exception {
    ByteBuffer buffer = ByteBuffer.wrap(block);
    while (bytes > 0) {
      if (Thread.currentThread().isInterrupted()) throw new InterruptedIOException();
      buffer.clear();
      buffer.limit((int) Math.min(bytes, block.length));
      int n = file.read(buffer);
      if (n < 0) throw new Hold("Source changed");
      md.update(block, 0, n);
      bytes -= n;
    }
  }

  static String hash(FileChannel file, long bytes, MessageDigest md, byte[] block)
      throws Exception {
    updateHash(file, bytes, md, block);
    return hex(md.digest());
  }

  interface Work<R> {
    R run(int index, byte[] block) throws Exception;
  }

  // Run independent file checks on a few threads, each with its own buffer. Results keep
  // their order, and the first failure is the one a caller would have seen in sequence.
  static <R> List<R> parallel(int count, int buffer, Work<R> work) throws Exception {
    int threads = Math.min(4, count);
    List<R> results = new ArrayList<>(Collections.nCopies(count, null));
    if (threads < 2) {
      byte[] block = new byte[buffer];
      for (int i = 0; i < count; i++) results.set(i, work.run(i, block));
      return results;
    }
    java.util.concurrent.atomic.AtomicInteger next =
        new java.util.concurrent.atomic.AtomicInteger();
    TreeMap<Integer, Exception> failures = new TreeMap<>();
    ExecutorService pool = Executors.newFixedThreadPool(threads);
    try {
      List<Callable<Void>> jobs =
          Collections.nCopies(
              threads,
              () -> {
                byte[] block = new byte[buffer];
                int i;
                while ((i = next.getAndIncrement()) < count) {
                  try {
                    R value = work.run(i, block);
                    synchronized (failures) {
                      results.set(i, value);
                    }
                  } catch (Exception e) {
                    next.set(count);
                    synchronized (failures) {
                      failures.put(i, e);
                    }
                  }
                }
                return null;
              });
      for (Future<Void> job : pool.invokeAll(jobs)) job.get();
    } finally {
      pool.shutdownNow();
    }
    if (!failures.isEmpty()) throw failures.firstEntry().getValue();
    return results;
  }

  static String hash(Path path, byte[] block) throws Exception {
    try (FileChannel in = FileChannel.open(path, StandardOpenOption.READ, NOFOLLOW_LINKS)) {
      return hash(in, in.size(), MessageDigest.getInstance("SHA-256"), block);
    }
  }

  static long validate(JSONObject offer) throws Exception {
    JSONArray files = offer.getJSONArray("Files");
    String sync = offer.optString("Sync");
    require(
        ID.matcher(offer.getString("ID")).matches()
            && (sync.isEmpty() || ID.matcher(sync).matches())
            && files.length() > 0
            && files.length() <= 50000,
        "Invalid selection");
    TreeMap<String, Boolean> paths = new TreeMap<>();
    long total = 0;
    for (int i = 0; i < files.length(); i++) {
      JSONObject entry = files.getJSONObject(i);
      String path = entry.getString("Path");
      require(
          path.length() <= 4096
              && path.getBytes(UTF_8).length <= 4096
              && path.indexOf(':') < 0
              && path.indexOf('\\') < 0
              && path.chars().noneMatch(Character::isISOControl)
              && paths.put(path.toLowerCase(Locale.ROOT) + "/", entry.getBoolean("Directory"))
                  == null,
          "Unsafe or duplicate path");
      for (String part : path.split("/", -1))
        require(!part.isEmpty() && !part.endsWith(".") && !part.endsWith(" "), "Unsafe path");
      long size = entry.getLong("Size");
      require(
          size >= 0
              && size <= (1L << 50)
              && size <= (1L << 55) - total
              && (entry.getBoolean("Directory")
                  ? size == 0 && entry.optString("Hash").isEmpty()
                  : ID.matcher(entry.getString("Hash")).matches()),
          "Invalid size or checksum");
      total += size;
    }
    // Sorting with a final slash makes descendants follow their parent.
    String previousFile = null;
    for (Map.Entry<String, Boolean> item : paths.entrySet()) {
      require(previousFile == null || !item.getKey().startsWith(previousFile), "Conflicting paths");
      previousFile = item.getValue() ? null : item.getKey();
    }
    return total;
  }

  // Match Go encoding/json field order and escaping for receipts created before an upgrade.
  static String receipt(String sender, JSONObject offer) throws Exception {
    StringBuilder text = new StringBuilder(sender).append('{');
    if (!offer.optString("Sync").isEmpty())
      text.append("\"Sync\":\"").append(offer.getString("Sync")).append("\",");
    text.append("\"ID\":\"").append(offer.getString("ID")).append("\",\"Files\":[");
    JSONArray files = offer.getJSONArray("Files");
    for (int i = 0; i < files.length(); i++) {
      JSONObject e = files.getJSONObject(i);
      if (i > 0) text.append(',');
      String name =
          JSONObject.quote(e.getString("Path"))
              .replace("\\/", "/")
              .replace("&", "\\u0026")
              .replace("<", "\\u003c")
              .replace(">", "\\u003e")
              .replace("\u2028", "\\u2028")
              .replace("\u2029", "\\u2029");
      text.append("{\"Path\":")
          .append(name)
          .append(",\"Hash\":\"")
          .append(e.optString("Hash"))
          .append("\",\"Size\":")
          .append(e.getLong("Size"))
          .append(",\"Directory\":")
          .append(e.getBoolean("Directory"))
          .append('}');
    }
    return digest(text.append("]}").toString());
  }

  static JSONObject prepare(JSONArray paths, JSONObject peer, JSONObject rule) throws Exception {
    JSONArray files = new JSONArray(), sources = new JSONArray();
    JSONObject offer = object("ID", digest(UUID.randomUUID().toString()), "Files", files);
    JSONObject delivered = rule == null ? null : rule.getJSONObject("Delivered");
    if (rule != null) offer.put("Sync", rule.getString("ID"));
    // List everything first so an oversized selection fails before any file is read.
    List<Path> found = new ArrayList<>();
    List<String> names = new ArrayList<>();
    List<BasicFileAttributes> kinds = new ArrayList<>();
    for (int i = 0; i < paths.length(); i++) {
      Path root = Paths.get(paths.getString(i));
      require(root.isAbsolute() && root.getParent() != null, "Choose local files");
      try (java.util.stream.Stream<Path> tree = Files.walk(root)) {
        Iterator<Path> it = tree.iterator();
        while (it.hasNext()) {
          if (found.size() == 50000) throw new Hold("Select at most 50,000 items");
          Path path = it.next();
          BasicFileAttributes attrs =
              Files.readAttributes(path, BasicFileAttributes.class, NOFOLLOW_LINKS);
          require(
              attrs.isDirectory() || attrs.isRegularFile(), "Cannot share links or special files");
          found.add(path);
          names.add(root.getParent().relativize(path).toString());
          kinds.add(attrs);
        }
      }
    }
    List<String> sums =
        parallel(
            found.size(),
            BLOCK,
            (i, block) -> kinds.get(i).isDirectory() ? "" : hash(found.get(i), block));
    for (int i = 0; i < found.size(); i++) {
      String name = names.get(i), sum = sums.get(i);
      boolean directory = kinds.get(i).isDirectory();
      JSONObject old = delivered == null ? null : delivered.optJSONObject(name);
      if (old != null
          && old.getString("Hash").equals(sum)
          && old.getBoolean("Directory") == directory) continue;
      files.put(
          object(
              "Path",
              name,
              "Hash",
              sum,
              "Size",
              directory ? 0 : kinds.get(i).size(),
              "Directory",
              directory));
      sources.put(found.get(i).toString());
    }
    if (rule != null && files.length() == 0) return null;
    validate(offer);
    return object("Offer", offer, "Target", peer, "Sources", sources, "Hold", "");
  }

  // Android shared storage is emulated. Reject symlinks at each component and at open.
  static Path directory(Path path) throws IOException {
    if (Files.isDirectory(path, NOFOLLOW_LINKS)) return path;
    try {
      Files.createDirectory(path);
    } catch (FileAlreadyExistsException exists) {
      require(Files.isDirectory(path, NOFOLLOW_LINKS), "Unsafe destination");
    }
    return path;
  }

  static Path target(Path root, JSONObject entry, boolean create) throws Exception {
    Path dest = root.resolve(entry.getString("Path"));
    Path parent = entry.getBoolean("Directory") ? dest : dest.getParent();
    Path cursor = root;
    for (Path part : root.relativize(parent)) {
      cursor = cursor.resolve(part);
      if (create) directory(cursor);
      else require(Files.isDirectory(cursor, NOFOLLOW_LINKS), "Unsafe directory");
    }
    if (!entry.getBoolean("Directory") && Files.exists(dest, NOFOLLOW_LINKS))
      require(Files.isRegularFile(dest, NOFOLLOW_LINKS), "Unsafe destination");
    return dest;
  }

  static void verify(Path root, JSONArray files, byte[] block) throws Exception {
    require(Files.isDirectory(root, NOFOLLOW_LINKS), "Unsafe destination");
    parallel(
        files.length(),
        block.length,
        (i, buffer) -> {
          JSONObject e = files.getJSONObject(i);
          Path path = target(root, e, false);
          if (!e.getBoolean("Directory"))
            require(
                Files.size(path) == e.getLong("Size")
                    && hash(path, buffer).equals(e.getString("Hash")),
                "File changed during transfer");
          return null;
        });
  }

  static void publishSync(Path stage, Path dest, JSONArray files, byte[] block) throws Exception {
    directory(dest);
    Set<Path> cleanup = new HashSet<>();
    for (int i = 0; i < files.length(); i++) {
      JSONObject e = files.getJSONObject(i);
      Path from = target(stage, e, false), to = target(dest, e, true);
      boolean dir = e.getBoolean("Directory");
      for (Path p = dir ? from : from.getParent(); p.startsWith(stage); p = p.getParent())
        cleanup.add(p);
      if (dir) continue;
      if (Files.exists(to, NOFOLLOW_LINKS)) {
        if (hash(to, block).equals(e.getString("Hash"))) {
          Files.delete(from);
          continue;
        }
        Files.move(to, to.resolveSibling(to.getFileName() + ".previous-" + UUID.randomUUID()));
      }
      Files.move(from, to);
    }
    List<Path> dirs = new ArrayList<>(cleanup);
    dirs.sort(Comparator.reverseOrder());
    for (Path p : dirs)
      try {
        Files.deleteIfExists(p);
      } catch (DirectoryNotEmptyException ignored) {
      }
  }
}
