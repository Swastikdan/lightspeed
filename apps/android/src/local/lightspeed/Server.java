package local.lightspeed;

import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.security.*;
import java.util.*;
import java.util.concurrent.*;
import javax.net.ssl.*;

public final class Server implements Closeable {
  public interface Listener {
    boolean approve(String client) throws Exception;

    default boolean approveHost(String client, String hostName) throws Exception {
      return approve(client);
    }

    default boolean isTrusted(String tokenHash) {
      return false;
    }

    default boolean readOnly() {
      return false;
    }

    default void onActivity() {}

    void changed(File f);

    default void changedBatch(List<File> files) {
      for (File file : files) changed(file);
    }

    default void completed(String name, boolean sent, long bytes) {}

    default void pairedByCable() {}

    default void progress(String phase, long usb, long wifi, int available) {}

    default void progress(
        String phase, long usb, long wifi, int available, int chunksDone, int chunksTotal) {
      progress(phase, usb, wifi, available);
    }
  }

  // Checked on every request.
  private static final java.util.regex.Pattern TOKEN =
      java.util.regex.Pattern.compile("[a-f0-9]{64}");
  private static final java.util.regex.Pattern PART =
      java.util.regex.Pattern.compile("Lightspeed-[A-Fa-f0-9-]+[.]part");
  static final String STOPPED_MESSAGE = "STOPPED_SHARING";
  static final int MAX = 8 * 1024 * 1024;
  static final int IO_BUF = 512 * 1024;
  static final int MAX_FAILED_ATTEMPTS = 3;
  static final long COOLDOWN_MS = 60_000L;

  final File root;
  final String model, marker;
  final SSLServerSocket server;
  final Listener listener;

  private static final class ClientSession {
    final Socket socket;
    final DataOutputStream out;
    final Object writeLock = new Object();
    final java.util.concurrent.atomic.AtomicBoolean inRequest =
        new java.util.concurrent.atomic.AtomicBoolean(false);
    volatile boolean notified;

    ClientSession(Socket socket, DataOutputStream out) {
      this.socket = socket;
      this.out = out;
    }

    void notifyStopped() {
      if (notified || inRequest.get()) return;
      synchronized (writeLock) {
        if (notified || inRequest.get()) return;
        notified = true;
        try {
          byte[] msg = utf(STOPPED_MESSAGE);
          out.writeInt(-msg.length);
          out.write(msg);
          out.flush();
        } catch (IOException ignored) {
        }
      }
    }
  }

  final Set<Socket> clients = ConcurrentHashMap.newKeySet();
  final Set<ClientSession> sessions = ConcurrentHashMap.newKeySet();
  final ExecutorService workers = Executors.newFixedThreadPool(8);
  final ConcurrentHashMap<String, long[]> rateLimits = new ConcurrentHashMap<>();
  final Object approvalLock = new Object();
  private volatile String authorized;
  volatile boolean closed;
  volatile boolean stoppedByUser;

  public Server(
      SSLContext context,
      InetAddress bind,
      File root,
      String model,
      String marker,
      Listener listener)
      throws Exception {
    this.root = root.getCanonicalFile();
    this.model = model;
    this.marker = marker;
    this.listener = listener;
    server = (SSLServerSocket) context.getServerSocketFactory().createServerSocket(48371, 8, bind);
    server.setEnabledProtocols(new String[] {"TLSv1.3", "TLSv1.2"});
    try {
      server.setReceiveBufferSize(IO_BUF);
    } catch (Exception ignored) {
    }
  }

  private static final class WorkerState implements Closeable {
    final byte[] buffer = new byte[IO_BUF];
    File openFile;
    String openMode;
    RandomAccessFile raf;

    RandomAccessFile file(File target, String mode) throws IOException {
      if (raf != null && target.equals(openFile) && mode.equals(openMode)) return raf;
      close();
      raf = new RandomAccessFile(target, mode);
      openFile = target;
      openMode = mode;
      return raf;
    }

    void closeIfMatches(File target) {
      if (openFile != null && openFile.toPath().startsWith(target.toPath())) {
        close();
      }
    }

    public void close() {
      if (raf != null) {
        try {
          raf.close();
        } catch (Exception ignored) {
        }
        raf = null;
        openFile = null;
        openMode = null;
      }
    }
  }

  static String sanitizeHost(String raw) {
    if (raw == null) return "Unknown Mac";
    StringBuilder out = new StringBuilder();
    for (int i = 0; i < raw.length() && out.length() < 48; i++) {
      char c = raw.charAt(i);
      if (c >= 32 && c != 127) out.append(c);
    }
    String clean = out.toString().trim();
    return clean.isEmpty() ? "Unknown Mac" : clean;
  }

  static String hashToken(String token) throws Exception {
    return hex(MessageDigest.getInstance("SHA-256").digest(utf(token.toLowerCase(Locale.US))));
  }

  static final int MAX_RATE_LIMIT_ENTRIES = 256;
  static final int MAX_BLOCKS = 200_000;
  static final int INITIAL_TIMEOUT_MS = 15_000;
  static final int ACTIVE_TIMEOUT_MS = 120_000;

  private boolean isBlocked(String ip) {
    if (ip == null) return true;
    long[] entry = rateLimits.get(ip);
    if (entry == null) return false;
    return entry[0] >= MAX_FAILED_ATTEMPTS && (System.currentTimeMillis() - entry[1]) < COOLDOWN_MS;
  }

  private void pruneRateLimits(long now) {
    rateLimits.entrySet().removeIf(e -> now - e.getValue()[1] > COOLDOWN_MS);
    if (rateLimits.size() >= MAX_RATE_LIMIT_ENTRIES) {
      String oldestKey = null;
      long oldestTime = Long.MAX_VALUE;
      for (Map.Entry<String, long[]> e : rateLimits.entrySet()) {
        if (e.getValue()[1] < oldestTime) {
          oldestTime = e.getValue()[1];
          oldestKey = e.getKey();
        }
      }
      if (oldestKey != null) rateLimits.remove(oldestKey);
    }
  }

  private void recordFailure(String ip) {
    if (ip == null) return;
    long now = System.currentTimeMillis();
    if (rateLimits.size() >= 64) pruneRateLimits(now);
    rateLimits.compute(
        ip,
        (k, old) -> {
          if (old == null || now - old[1] > COOLDOWN_MS) return new long[] {1, now};
          return new long[] {old[0] + 1, now};
        });
  }

  private void clearFailure(String ip) {
    if (ip != null) rateLimits.remove(ip);
  }

  public void serve() {
    while (!closed)
      try {
        Socket client = server.accept();
        InetAddress remote = client.getInetAddress();
        String ip = remote != null ? remote.getHostAddress() : null;
        if (closed || ip == null || isBlocked(ip)) {
          client.close();
          continue;
        }
        synchronized (clients) {
          if (closed || clients.size() >= 8) {
            client.close();
            continue;
          }
          clients.add(client);
        }
        workers.execute(
            () -> {
              WorkerState state = new WorkerState();
              ClientSession session = null;
              try (Socket s = client;
                  WorkerState autoClose = state) {
                s.setSoTimeout(INITIAL_TIMEOUT_MS);
                s.setTcpNoDelay(true);
                try {
                  s.setSendBufferSize(IO_BUF);
                  s.setReceiveBufferSize(IO_BUF);
                } catch (Exception ignored) {
                }
                DataInputStream in =
                    new DataInputStream(new BufferedInputStream(s.getInputStream(), IO_BUF));
                DataOutputStream out =
                    new DataOutputStream(new BufferedOutputStream(s.getOutputStream(), IO_BUF));
                session = new ClientSession(s, out);
                sessions.add(session);
                while (!closed || (stoppedByUser && !session.notified)) {
                  int length = in.readInt();
                  if (length <= 0 || length > 96 * 1024) break;
                  String[] fields =
                      new String(read(in, length), StandardCharsets.UTF_8).split("\n", -1);
                  if (fields.length != 6) break;
                  s.setSoTimeout(ACTIVE_TIMEOUT_MS);
                  synchronized (session.writeLock) {
                    if (session.notified) break;
                    if (stoppedByUser) {
                      session.notified = true;
                      byte[] msg = utf(STOPPED_MESSAGE);
                      out.writeInt(-msg.length);
                      out.write(msg);
                      out.flush();
                      break;
                    }
                    session.inRequest.set(true);
                  }
                  try {
                    if (stoppedByUser) throw new IOException(STOPPED_MESSAGE);
                    boolean pairing = fields[0].equals("pair") || fields[0].equals("pairUSB");
                    String hostName = "Mac";
                    if (pairing) {
                      String meta = decode(fields[3]);
                      if (!meta.startsWith("host:")) throw new IOException("Missing Mac name.");
                      hostName = sanitizeHost(meta.substring(5));
                    }
                    if ((fields[0].equals("resume") && !listener.isTrusted(hashToken(fields[1])))
                        || !allow(fields[1], fields[0].equals("pairUSB"), pairing, hostName, ip))
                      throw new IOException("Approve Lightspeed on the phone.");
                    listener.onActivity();
                    handle(fields, in, out, state);
                    out.flush();
                  } catch (Exception e) {
                    state.close();
                    synchronized (session.writeLock) {
                      if (!session.notified) {
                        session.notified = stoppedByUser;
                        byte[] msg =
                            utf(
                                stoppedByUser
                                    ? STOPPED_MESSAGE
                                    : e.getMessage() == null
                                        ? "Phone request failed"
                                        : e.getMessage());
                        out.writeInt(-msg.length);
                        out.write(msg);
                        out.flush();
                      }
                    }
                    break;
                  } finally {
                    session.inRequest.set(false);
                  }
                }
              } catch (Exception ignored) {
              } finally {
                if (session != null) sessions.remove(session);
                clients.remove(client);
              }
            });
      } catch (Exception e) {
        if (closed) return;
      }
  }

  static String approvalCode(String fingerprint, String token) throws Exception {
    byte[] hash = MessageDigest.getInstance("SHA-256").digest(utf(fingerprint + token));
    return String.format(
        Locale.US,
        "%04d",
        (((hash[0] & 255) << 16) | ((hash[1] & 255) << 8) | (hash[2] & 255)) % 10000);
  }

  void revokeSessions() {
    authorized = null;
    for (Socket socket : clients) {
      try {
        socket.close();
      } catch (IOException ignored) {
      }
    }
  }

  private boolean allow(String token, boolean cable, boolean pairing, String hostName, String ip)
      throws Exception {
    if (closed || isBlocked(ip)) return false;
    if (!TOKEN.matcher(token).matches()) {
      recordFailure(ip);
      return false;
    }
    String tokenHash = hashToken(token);
    // A cable receipt binds the two transports. It never grants permission by itself.
    if (cable) {
      String proof = hex(MessageDigest.getInstance("SHA-256").digest(utf(marker + token)));
      File receipt = new File(root, "Download/Lightspeed-USB-" + proof + ".txt");
      if (!Files.isRegularFile(receipt.toPath(), LinkOption.NOFOLLOW_LINKS)
          || receipt.length() != 64
          || !MessageDigest.isEqual(Files.readAllBytes(receipt.toPath()), utf(proof))
          || !receipt.delete()) {
        recordFailure(ip);
        return false;
      }
      listener.changed(receipt);
    }
    if (listener.isTrusted(tokenHash)) return !closed;
    String current = authorized;
    if (current != null && MessageDigest.isEqual(utf(current), utf(token))) return !closed;
    if (!pairing) return false;
    synchronized (approvalLock) {
      if (closed) return false;
      if (listener.isTrusted(tokenHash)) return true;
      if (authorized != null && MessageDigest.isEqual(utf(authorized), utf(token))) return true;
      if (!listener.approveHost(token, hostName) || closed) {
        recordFailure(ip);
        return false;
      }
      if (!listener.isTrusted(tokenHash)) authorized = token;
      clearFailure(ip);
      if (cable) listener.pairedByCable();
      return true;
    }
  }

  public static String hex(byte[] bytes) {
    String digits = "0123456789abcdef";
    StringBuilder s = new StringBuilder(bytes.length * 2);
    for (byte b : bytes) s.append(digits.charAt((b & 255) >>> 4)).append(digits.charAt(b & 15));
    return s.toString();
  }

  static byte[] utf(String s) {
    return s.getBytes(StandardCharsets.UTF_8);
  }

  static byte[] read(DataInputStream in, int n) throws IOException {
    byte[] bytes = new byte[n];
    in.readFully(bytes);
    return bytes;
  }

  static String decode(String text) {
    return new String(Base64.getDecoder().decode(text), StandardCharsets.UTF_8);
  }

  // Wire paths always use '/', including when the fixture runs on Windows.
  private String relativePath(File target) {
    Path base = root.toPath();
    Path path;
    try {
      path = target.getCanonicalFile().toPath();
    } catch (IOException e) {
      path = target.toPath().normalize();
    }
    return path.startsWith(base)
        ? base.relativize(path).toString().replace(File.separatorChar, '/')
        : "";
  }

  private boolean isProtectedControlPath(File target) {
    String rel = relativePath(target);
    String name = target.getName();
    if (name.startsWith("Lightspeed-Link-") || name.startsWith("Lightspeed-USB-")) return true;
    String lower = rel.toLowerCase(Locale.US);
    return lower.equals("android/data")
        || lower.startsWith("android/data/")
        || lower.equals("android/obb")
        || lower.startsWith("android/obb/");
  }

  private boolean containsProtectedControlPath(File target) {
    if (isProtectedControlPath(target)) return true;
    String lower = relativePath(target).toLowerCase(Locale.US);
    if (lower.isEmpty()) return false;
    if (lower.equals("android") || lower.equals("download")) {
      if (lower.equals("android")) return true;
      File activeMarker = new File(target, marker);
      if (activeMarker.exists()) return true;
    }
    File[] children = target.listFiles();
    if (children != null) {
      for (File child : children) {
        String childName = child.getName();
        if (childName.equals(marker)
            || childName.startsWith("Lightspeed-Link-")
            || childName.startsWith("Lightspeed-USB-")) return true;
      }
    }
    return false;
  }

  File resolve(String encoded) throws IOException {
    return resolvePath(decode(encoded));
  }

  private File resolvePath(String path) throws IOException {
    if (path.isEmpty()) return root;
    File f = root;
    for (String part : path.split("/", -1)) {
      if (part.isEmpty()
          || part.equals(".")
          || part.equals("..")
          || part.indexOf(0) >= 0
          || (File.separatorChar != '/' && part.indexOf(File.separatorChar) >= 0))
        throw new IOException("Invalid path");
      f = new File(f, part);
      if (Files.isSymbolicLink(f.toPath())) throw new IOException("Links are not supported");
    }
    Path canonical = f.getCanonicalFile().toPath();
    if (canonical.equals(root.toPath()) || !canonical.startsWith(root.toPath()))
      throw new IOException("Outside shared storage");
    return f;
  }

  private static void reply(DataOutputStream out, byte[] data) throws IOException {
    out.writeInt(data.length);
    if (data.length > 0) out.write(data);
  }

  // Offset 1 carries only length-prefixed UTF-8 directory paths, parents first.
  // Offset 0 adds content length, SHA-256 and contents per path, in network byte order.
  private void receiveBatch(
      DataInputStream input, int count, WorkerState state, boolean directories) throws Exception {
    if (count == 0 || count > 2 * 1024 * 1024) throw new IOException("Invalid batch size.");
    DataInputStream in = new DataInputStream(new ByteArrayInputStream(read(input, count)));
    List<File> published = new ArrayList<>();
    long bytes = 0;
    MessageDigest hash = MessageDigest.getInstance("SHA-256");
    try {
      while (in.available() > 0) {
        if (closed || published.size() >= 50)
          throw new IOException("Invalid or interrupted batch.");
        int length = in.readUnsignedShort();
        if (length == 0 || length > 4096) throw new IOException("Invalid path length.");
        File dest = resolvePath(new String(read(in, length), StandardCharsets.UTF_8));
        if (isProtectedControlPath(dest))
          throw new IOException("Protected system or session file.");
        if (directories) {
          if (!dest.mkdir()) throw new IOException("Cannot create folder.");
          published.add(dest);
          continue;
        }
        int size = in.readInt();
        byte[] expected = read(in, 32);
        if (size < 0 || size > 256 * 1024 || size > in.available())
          throw new IOException("Invalid file size.");
        if (dest.exists()) throw new IOException("Destination already exists.");
        File temp = File.createTempFile("Lightspeed-", ".part", dest.getParentFile());
        try {
          in.readFully(state.buffer, 0, size);
          try (OutputStream file = new FileOutputStream(temp)) {
            file.write(state.buffer, 0, size);
          }
          try (InputStream file = new FileInputStream(temp)) {
            int n;
            while ((n = file.read(state.buffer)) != -1) hash.update(state.buffer, 0, n);
          }
          if (!MessageDigest.isEqual(expected, hash.digest()))
            throw new IOException("Checksum mismatch.");
          if (closed) throw new IOException("Sharing stopped.");
          Files.move(temp.toPath(), dest.toPath());
          published.add(dest);
          bytes += size;
        } catch (Exception e) {
          temp.delete();
          throw e;
        }
      }
    } finally {
      if (!published.isEmpty()) {
        listener.changedBatch(published);
        if (!directories)
          listener.completed(
              published.size() == 1 ? published.get(0).getName() : published.size() + " files",
              false,
              bytes);
      }
    }
  }

  // The Mac already has names and sizes from list. Return a SHA-256 and the exact
  // bytes for each requested file, in request order, with one bounded response.
  private void sendBatch(DataInputStream input, DataOutputStream out, int count, WorkerState state)
      throws Exception {
    if (count == 0 || count > 50 * (4096 + 6)) throw new IOException("Invalid request size.");
    DataInputStream in = new DataInputStream(new ByteArrayInputStream(read(input, count)));
    ByteArrayOutputStream result = new ByteArrayOutputStream();
    MessageDigest hash = MessageDigest.getInstance("SHA-256");
    int files = 0;
    while (in.available() > 0) {
      if (closed || ++files > 50) throw new IOException("Invalid or interrupted batch.");
      int length = in.readUnsignedShort();
      if (length == 0 || length > 4096) throw new IOException("Invalid path length.");
      File source = resolvePath(new String(read(in, length), StandardCharsets.UTF_8));
      int size = in.readInt();
      if (size < 0 || size > 256 * 1024 || result.size() + 32 + size > 2 * 1024 * 1024)
        throw new IOException("Invalid file size.");
      if (isProtectedControlPath(source) || !source.isFile() || source.length() != size)
        throw new IOException("Source changed or unavailable.");
      try (DataInputStream file = new DataInputStream(new FileInputStream(source))) {
        file.readFully(state.buffer, 0, size);
        if (file.read() != -1) throw new IOException("Source changed.");
      }
      hash.update(state.buffer, 0, size);
      result.write(hash.digest());
      result.write(state.buffer, 0, size);
    }
    out.writeInt(result.size());
    result.writeTo(out);
  }

  // Keep one SHA-256 stream in file order. While the digest consumes one
  // buffer, read the next from the finished file. Never hash network buffers.
  private String verifiedHash(File source, WorkerState state) throws Exception {
    long size = source.length(), modified = source.lastModified(), read = 0;
    MessageDigest digest = MessageDigest.getInstance("SHA-256");
    ExecutorService hashing =
        size >= 16L * 1024 * 1024 ? Executors.newSingleThreadExecutor() : null;
    try (InputStream file = new FileInputStream(source)) {
      byte[] current = hashing == null ? state.buffer : new byte[IO_BUF];
      byte[] spare = hashing == null ? null : new byte[IO_BUF];
      Future<?> pending = null;
      while (!closed) {
        int n = file.read(current);
        if (pending != null) pending.get();
        if (n < 0) break;
        read += n;
        if (hashing == null) {
          digest.update(current, 0, n);
        } else {
          byte[] ready = current;
          pending = hashing.submit(() -> digest.update(ready, 0, n));
          current = spare;
          spare = ready;
        }
      }
      if (closed || read != size || source.length() != size || source.lastModified() != modified)
        throw new IOException("File changed or sharing stopped during verification.");
      return hex(digest.digest());
    } finally {
      if (hashing != null) hashing.shutdownNow();
    }
  }

  private void handle(String[] a, DataInputStream in, DataOutputStream out, WorkerState state)
      throws Exception {
    if (listener.readOnly()
        && !Arrays.asList(
                "status",
                "inbox",
                "resume",
                "pair",
                "pairUSB",
                "hello",
                "fetch1",
                "sentBatch",
                "list",
                "read",
                "blocks1",
                "hash")
            .contains(a[0])) {
      throw new IOException("Read-only sharing is enabled on the phone.");
    }
    File f = resolve(a[2]);
    long pos = Long.parseLong(a[4]);
    int count = Integer.parseInt(a[5]);
    if (pos < 0 || count < 0 || count > MAX) throw new IOException("Invalid byte range");
    if (f.equals(root)
        && !Arrays.asList(
                "list",
                "hello",
                "resume",
                "pair",
                "pairUSB",
                "status",
                "inbox",
                "batch1",
                "fetch1",
                "sentBatch")
            .contains(a[0])) throw new IOException("Protected folder");
    if (Arrays.asList("mkdir", "create", "write", "move", "remove").contains(a[0])
        && isProtectedControlPath(f)) throw new IOException("Protected system or session file.");
    if (!a[3].isEmpty()
        && Arrays.asList("hello", "read", "write", "hash", "status").contains(a[0])) {
      String meta = decode(a[3]);
      if (!meta.startsWith("host:")) {
        String[] info = meta.split(",");
        // The Mac reports completion only after publishing the verified file.
        if (a[0].equals("status")
            && info.length >= 4
            && (info[0].equals("sent") || info[0].equals("received"))) {
          if (!f.equals(root)) listener.completed(f.getName(), info[0].equals("sent"), pos);
          reply(out, new byte[0]);
          return;
        }
        if (info.length >= 4) {
          try {
            int done = info.length >= 6 ? Integer.parseInt(info[4]) : 0;
            int total = info.length >= 6 ? Integer.parseInt(info[5]) : 0;
            listener.progress(
                info[0],
                Long.parseLong(info[1]),
                Long.parseLong(info[2]),
                Integer.parseInt(info[3]),
                Math.max(0, done),
                Math.max(0, total));
          } catch (NumberFormatException ignored) {
          }
        }
      }
    }
    switch (a[0]) {
      case "status":
        reply(out, new byte[0]);
        return;
      case "inbox": // Older clients still poll. Nearby delivers only to the selected peer.
        reply(out, new byte[0]);
        return;
      case "resume":
      case "pair":
      case "pairUSB":
        reply(
            out,
            utf(
                model
                    + "\n"
                    + marker
                    + "\n"
                    + (listener.isTrusted(hashToken(a[1])) ? "trusted" : "once")));
        return;
      case "hello":
        reply(out, utf(model + "\n" + marker + "\nbatch1\nfetch1\nblocks1"));
        return;
      case "fetch1":
        sendBatch(in, out, count, state);
        return;
      case "sentBatch":
        if (count < 1 || count > 50) throw new IOException("Invalid completion.");
        listener.completed(count == 1 ? f.getName() : count + " files", true, pos);
        reply(out, new byte[0]);
        return;
      case "batch1":
        receiveBatch(in, count, state, pos == 1);
        reply(out, new byte[0]);
        return;
      case "list":
        {
          File[] items = f.listFiles();
          if (items == null) throw new IOException("Cannot read this folder.");
          StringBuilder text = new StringBuilder();
          for (File file : items) {
            if (file.getName().equals(marker)) continue;
            // One lookup per file. Shared storage is slow to answer each question separately.
            java.nio.file.attribute.BasicFileAttributes attrs;
            try {
              attrs =
                  Files.readAttributes(
                      file.toPath(),
                      java.nio.file.attribute.BasicFileAttributes.class,
                      LinkOption.NOFOLLOW_LINKS);
            } catch (IOException | InvalidPathException gone) {
              continue;
            }
            boolean directory = attrs.isDirectory();
            if (!directory && !attrs.isRegularFile()) continue;
            text.append(directory ? "d " : "f ")
                .append(directory ? 0 : attrs.size())
                .append(" ")
                .append(Base64.getEncoder().encodeToString(utf(file.getName())))
                .append("\n");
          }
          reply(out, utf(text.toString()));
          return;
        }
      case "mkdir":
        if (!f.mkdir()) throw new IOException("Cannot create folder.");
        break;
      case "create":
        if (!f.createNewFile()) throw new IOException("File already exists.");
        break;
      case "read":
        {
          RandomAccessFile file = state.file(f, "r");
          file.seek(pos);
          out.writeInt(count);
          int remaining = count;
          while (remaining > 0) {
            int want = Math.min(state.buffer.length, remaining);
            int n = file.read(state.buffer, 0, want);
            if (n < 0) throw new EOFException("Unexpected end of file.");
            out.write(state.buffer, 0, n);
            remaining -= n;
          }
          return;
        }
      case "write":
        {
          if (!f.isFile() || !PART.matcher(f.getName()).matches())
            throw new IOException("Missing temporary file.");
          RandomAccessFile file = state.file(f, "rw");
          file.seek(pos);
          int remaining = count;
          while (remaining > 0) {
            int want = Math.min(state.buffer.length, remaining);
            in.readFully(state.buffer, 0, want);
            file.write(state.buffer, 0, want);
            remaining -= want;
          }
          reply(out, new byte[0]);
          return;
        }
      case "blocks1":
        {
          if (count < 1024 * 1024 || !f.isFile()) throw new IOException("Invalid block request.");
          state.closeIfMatches(f);
          long size = f.length();
          long modified = f.lastModified();
          if (size / count >= MAX_BLOCKS) throw new IOException("Too many blocks.");
          MessageDigest sha = MessageDigest.getInstance("SHA-256");
          ByteArrayOutputStream result = new ByteArrayOutputStream();
          try (DataInputStream file = new DataInputStream(new FileInputStream(f))) {
            for (long offset = 0; offset < size; offset += count) {
              int left = (int) Math.min(count, size - offset);
              while (left > 0) {
                if (closed) throw new IOException("Sharing stopped.");
                int n = Math.min(left, state.buffer.length);
                file.readFully(state.buffer, 0, n);
                sha.update(state.buffer, 0, n);
                left -= n;
              }
              result.write(sha.digest());
            }
            if (file.read() != -1 || f.lastModified() != modified)
              throw new IOException("Source changed.");
          }
          reply(out, result.toByteArray());
          return;
        }
      case "hash":
        {
          state.closeIfMatches(f);
          reply(out, utf(verifiedHash(f, state)));
          return;
        }
      case "move":
        {
          state.closeIfMatches(f);
          File dest = resolve(a[3]);
          if (isProtectedControlPath(dest))
            throw new IOException("Protected system or session file.");
          File parent = f.getParentFile();
          if (parent == null || !parent.equals(dest.getParentFile()) || dest.exists())
            throw new IOException("Destination already exists.");
          Files.move(f.toPath(), dest.toPath());
          listener.changed(dest);
          break;
        }
      case "remove":
        if (containsProtectedControlPath(f))
          throw new IOException("Protected system or session file.");
        state.closeIfMatches(f);
        if (f.isDirectory())
          Files.walkFileTree(
              f.toPath(),
              new SimpleFileVisitor<Path>() {
                public FileVisitResult visitFile(
                    Path path, java.nio.file.attribute.BasicFileAttributes attrs)
                    throws IOException {
                  Files.delete(path);
                  return FileVisitResult.CONTINUE;
                }

                public FileVisitResult postVisitDirectory(Path path, IOException e)
                    throws IOException {
                  if (e != null) throw e;
                  Files.delete(path);
                  return FileVisitResult.CONTINUE;
                }
              });
        else Files.delete(f.toPath());
        break;
      default:
        throw new IOException("Unknown request.");
    }
    listener.changed(f);
    reply(out, new byte[0]);
  }

  public void closeByUser() {
    stoppedByUser = true;
    closed = true;
    try {
      server.close();
    } catch (Exception ignored) {
    }
    for (ClientSession session : sessions) {
      session.notifyStopped();
    }
    // Wait until notified or in-flight sessions drain (or 5s) before forcing close.
    long deadline = System.currentTimeMillis() + 5000L;
    while (!sessions.isEmpty() && System.currentTimeMillis() < deadline) {
      try {
        Thread.sleep(50);
      } catch (InterruptedException ignored) {
        Thread.currentThread().interrupt();
        break;
      }
    }
    close();
  }

  public void close() {
    closed = true;
    rateLimits.clear();
    try {
      server.close();
    } catch (Exception ignored) {
    }
    for (Socket s : clients)
      try {
        s.close();
      } catch (Exception ignored) {
      }
    workers.shutdownNow();
  }
}
