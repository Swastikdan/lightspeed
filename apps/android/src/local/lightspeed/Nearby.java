package local.lightspeed;

import static java.nio.charset.StandardCharsets.UTF_8;
import static local.lightspeed.NearbyFiles.*;

import java.io.*;
import java.net.*;
import java.nio.file.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;
import org.json.*;

final class Nearby {
  static final int PORT = 48372;
  final Path dir, downloads;
  final String name;
  final boolean readOnly;
  final NearbyTLS.Exporter exporter;
  final Consumer<JSONObject> events;
  final Runnable stopped;
  NearbyTLS tls;
  private final ExecutorService control = Executors.newSingleThreadExecutor();
  final ExecutorService network = Executors.newCachedThreadPool();
  private final ExecutorService prepareQueue = Executors.newSingleThreadExecutor();
  private final Map<String, JSONObject> peers = new HashMap<>();
  private final Map<String, Long> seen = new HashMap<>();
  private final Map<String, CompletableFuture<Boolean>> prompts = new ConcurrentHashMap<>();
  private final BlockingQueue<Boolean> wake = new ArrayBlockingQueue<>(1),
      scan = new ArrayBlockingQueue<>(1);
  private volatile boolean closed;
  private volatile ServerSocket listener;
  private volatile DatagramSocket udp;
  private volatile Socket incoming, outgoing;
  private String active = "";
  private final Object jobs = new Object();

  Nearby(
      File state,
      File downloads,
      String name,
      boolean readOnly,
      NearbyTLS.Exporter exporter,
      Consumer<JSONObject> events,
      Runnable stopped) {
    this.dir = state.toPath();
    this.downloads = downloads.toPath();
    this.name = label(name);
    this.readOnly = readOnly;
    this.exporter = exporter;
    this.events = events;
    this.stopped = stopped;
  }

  interface Task {
    void run() throws Exception;
  }

  void submit(ExecutorService executor, Task task) {
    if (closed) return;
    try {
      executor.execute(
          () -> {
            try {
              if (!closed) task.run();
            } catch (Exception e) {
              if (!closed) status("Nearby: " + e.getMessage());
            }
          });
    } catch (RejectedExecutionException ignored) {
    }
  }

  void initialize() throws Exception {
    Files.createDirectories(dir);
    tls = new NearbyTLS(dir, exporter);
    Path saved = dir.resolve("devices.json");
    if (Files.exists(saved)) {
      JSONObject devices = read(saved);
      Iterator<String> keys = devices.keys();
      while (keys.hasNext()) {
        String id = keys.next();
        peers.put(id, devices.getJSONObject(id));
      }
    }
  }

  void start() {
    submit(
        control,
        () -> {
          try {
            initialize();
            listener = new ServerSocket();
            listener.setReuseAddress(true);
            listener.bind(new InetSocketAddress("0.0.0.0", PORT));
            if (closed) {
              close(listener);
              return;
            }
            submit(network, this::listen);
            submit(network, this::worker);
            submit(network, this::watch);
            list();
            udp = new DatagramSocket(new InetSocketAddress("0.0.0.0", PORT));
            udp.setBroadcast(true);
            if (closed) {
              close(udp);
              return;
            }
            submit(network, this::broadcast);
            submit(network, this::discover);
            status("Nearby · Ready");
          } catch (Exception e) {
            if (listener == null || !listener.isBound()) {
              destroy();
              stopped.run();
            } else status("Discovery unavailable: " + e.getMessage());
          }
        });
  }

  static void close(Closeable resource) {
    if (resource != null)
      try {
        resource.close();
      } catch (IOException ignored) {
      }
  }

  void destroy() {
    closed = true;
    for (CompletableFuture<Boolean> answer : prompts.values()) answer.complete(false);
    close(udp);
    close(listener);
    close(incoming);
    close(outgoing);
    control.shutdownNow();
    network.shutdownNow();
    prepareQueue.shutdownNow();
  }

  void listen() throws Exception {
    while (!closed) {
      Socket socket = listener.accept();
      if (closed || incoming != null || !local(socket.getInetAddress())) {
        close(socket);
        continue;
      }
      incoming = socket;
      submit(
          network,
          () -> {
            try (Socket connection = socket) {
              new NearbyProtocol(this).receive(connection);
            } finally {
              incoming = null;
            }
          });
      if (closed) close(socket);
    }
  }

  void emit(JSONObject event) {
    if (!closed) events.accept(event);
  }

  void event(String type, String id, String text) {
    emit(object("Type", type, "ID", id, "Text", text));
  }

  void status(String text) {
    event("status", "", text);
  }

  boolean ask(String text) throws Exception {
    String id = UUID.randomUUID().toString();
    CompletableFuture<Boolean> answer = new CompletableFuture<>();
    prompts.put(id, answer);
    try {
      event("ask", id, text);
      return answer.get(80, TimeUnit.SECONDS);
    } catch (TimeoutException e) {
      return false;
    } finally {
      prompts.remove(id);
    }
  }

  void command(String op, String id, JSONArray paths, String ip) {
    if (op == null) return;
    if (op.equals("accept") || op.equals("deny")) {
      if (id == null) return;
      CompletableFuture<Boolean> answer = prompts.get(id);
      if (answer != null) answer.complete(op.equals("accept"));
      return;
    }
    submit(
        control,
        () -> {
          if (op.equals("probe")) {
            InetAddress target = null;
            if (ip != null && ip.matches("[0-9]{1,3}(\\.[0-9]{1,3}){3}")) {
              // Parse literals locally so invalid octets never trigger DNS on the control thread.
              String[] parts = ip.split("\\.");
              byte[] address = new byte[4];
              for (int i = 0; i < parts.length; i++) {
                int octet = Integer.parseInt(parts[i]);
                if (octet > 255) break;
                address[i] = (byte) octet;
                if (i == 3) target = InetAddress.getByAddress(address);
              }
            }
            if (target == null || !local(target)) {
              status("Enter a private IPv4 address");
              return;
            }
            announce(target, true);
            return;
          }
          if (id == null || !ID.matcher(id).matches()) return;
          switch (op) {
            case "send":
              submit(prepareQueue, () -> enqueue(id, paths));
              break;
            case "sync":
              startSync(id, paths);
              break;
            case "unsync":
              stopSync(id);
              break;
            case "forget":
              forget(id);
              break;
            case "retry":
            case "discard":
              changeJob(id, op.equals("discard"));
              break;
          }
        });
  }

  static String label(String raw) {
    if (raw == null) return "Nearby device";
    String clean = raw.replaceAll("[\\p{C}\\p{Zl}\\p{Zp}]", "").trim();
    return clean.isEmpty()
        ? "Nearby device"
        : clean.substring(
            0, clean.offsetByCodePoints(0, Math.min(64, clean.codePointCount(0, clean.length()))));
  }

  static boolean local(InetAddress ip) {
    return ip instanceof Inet4Address
        && (ip.isSiteLocalAddress() || ip.isLinkLocalAddress() || ip.isLoopbackAddress());
  }

  void announce(InetAddress addr, boolean query) throws Exception {
    if (udp == null) return;
    byte[] data =
        object("Lightspeed", 1, "Name", name, "ID", tls.id, "Query", query)
            .toString()
            .getBytes(UTF_8);
    udp.send(new DatagramPacket(data, data.length, addr, PORT));
  }

  void broadcast() throws Exception {
    while (!closed) {
      try {
        Set<InetAddress> addresses = new HashSet<>();
        addresses.add(InetAddress.getByName("255.255.255.255"));
        for (NetworkInterface net : Collections.list(NetworkInterface.getNetworkInterfaces()))
          for (InterfaceAddress a : net.getInterfaceAddresses())
            if (a.getBroadcast() != null && local(a.getAddress())) addresses.add(a.getBroadcast());
        for (InetAddress addr : addresses)
          try {
            announce(addr, false);
          } catch (IOException ignored) {
          }
      } catch (SocketException ignored) {
      }
      list();
      Thread.sleep(3000);
    }
  }

  void discover() throws Exception {
    byte[] buf = new byte[1024];
    while (!closed) {
      DatagramPacket packet = new DatagramPacket(buf, buf.length);
      udp.receive(packet);
      if (!local(packet.getAddress())) continue;
      try {
        JSONObject b = new JSONObject(new String(buf, 0, packet.getLength(), UTF_8));
        String id = b.getString("ID"), ip = packet.getAddress().getHostAddress();
        if (b.getInt("Lightspeed") != 1 || !ID.matcher(id).matches() || id.equals(tls.id)) continue;
        boolean fresh, returned;
        synchronized (peers) {
          JSONObject old = peers.get(id);
          fresh = old == null;
          if (fresh && peers.size() >= 128) continue;
          boolean known = known(id);
          returned = known && (!online(id) || !ip.equals(old.optString("IP")));
          String name = known ? old.getString("Name") : label(b.getString("Name"));
          peers.put(id, object("ID", id, "IP", ip, "Name", name, "Known", known));
          seen.put(id, System.nanoTime());
        }
        if (returned) wake.offer(true);
        if (fresh || returned) list();
        if (fresh || b.optBoolean("Query")) announce(packet.getAddress(), false);
      } catch (JSONException | IOException ignored) {
      }
    }
  }

  JSONObject peer(String id) {
    synchronized (peers) {
      return peers.get(id);
    }
  }

  boolean known(String id) {
    JSONObject p = peer(id);
    return p != null && p.optBoolean("Known");
  }

  boolean online(String id) {
    return seen.containsKey(id) && System.nanoTime() - seen.get(id) < 10000000000L;
  }

  void list() throws Exception {
    List<JSONObject> result = new ArrayList<>();
    synchronized (peers) {
      Iterator<JSONObject> it = peers.values().iterator();
      while (it.hasNext()) {
        JSONObject p = it.next();
        String id = p.getString("ID");
        if (!online(id) && !known(id)) {
          it.remove();
          seen.remove(id);
          continue;
        }
        result.add(new JSONObject(p.toString()).put("Online", online(id)));
      }
    }
    result.sort(
        Comparator.comparing((JSONObject p) -> !p.optBoolean("Known"))
            .thenComparing(p -> p.optString("Name"))
            .thenComparing(p -> p.optString("ID")));
    emit(object("Type", "peers", "Peers", new JSONArray(result)));
  }

  private String lastSaved;

  void persist() throws Exception {
    JSONObject saved = new JSONObject();
    for (String id : peers.keySet()) if (known(id)) saved.put(id, peers.get(id));
    // A discovery beacon can update an IP before a trusted connection proves it.
    // Compare with the last successful save, not the in-memory discovery list.
    String snapshot = saved.toString();
    if (!snapshot.equals(lastSaved)) {
      store(dir.resolve("devices.json"), saved);
      lastSaved = snapshot;
    }
  }

  void remember(JSONObject p) throws Exception {
    String id = p.getString("ID");
    synchronized (peers) {
      require(!closed, "Sharing stopped");
      peers.put(id, new JSONObject(p.toString()).put("Known", true));
      seen.put(id, System.nanoTime());
      persist();
    }
    list();
  }

  void forget(String id) throws Exception {
    synchronized (peers) {
      for (Path path : paths(".grant")) if (id.equals(state(path))) Files.delete(path);
      peers.remove(id);
      seen.remove(id);
      persist();
    }
    list();
    scan.offer(true);
  }

  List<Path> paths(String suffix) throws Exception {
    List<Path> result = new ArrayList<>();
    try (DirectoryStream<Path> stream = Files.newDirectoryStream(dir, "*" + suffix)) {
      for (Path p : stream) result.add(p);
    }
    Collections.sort(result);
    return result;
  }

  void release(JSONArray sources) {
    if (sources == null) return;
    Path imports = dir.resolve("imports");
    for (int i = 0; i < sources.length(); i++) {
      String raw = sources.optString(i);
      if (raw == null || raw.isEmpty()) continue;
      Path path = Paths.get(raw).normalize();
      Path parent = path.getParent();
      if (parent != null && imports.equals(parent.getParent())) {
        try {
          Files.deleteIfExists(path);
          Files.deleteIfExists(parent);
        } catch (IOException ignored) {
        }
      }
    }
  }

  void enqueue(String id, JSONArray sources) throws Exception {
    JSONObject p = peer(id);
    try {
      require(p != null, "Select a nearby or saved device");
      require(sources != null && sources.length() > 0, "Choose local files");
      status("Preparing files for " + p.getString("Name"));
      JSONObject job = prepare(sources, p, null);
      String key = job.getJSONObject("Offer").getString("ID");
      store(dir.resolve(key + ".job"), job);
    } catch (Exception e) {
      release(sources);
      throw e;
    }
    status("Queued for " + p.getString("Name"));
    wake.offer(true);
  }

  void changeJob(String id, boolean discard) throws Exception {
    synchronized (jobs) {
      Path path = dir.resolve(id + ".job");
      JSONObject job = read(path);
      if (discard) {
        if (id.equals(active)) close(outgoing);
        finishSync(job.getJSONObject("Offer"), true);
        Files.delete(path);
        release(job.getJSONArray("Sources"));
        event("complete", id, "Removed from queue");
      } else store(path, job.put("Hold", ""));
    }
    wake.offer(true);
  }

  void worker() throws Exception {
    while (!closed) {
      for (Path path : paths(".job")) {
        if (closed) return;
        try {
          deliver(path);
        } catch (Exception e) {
          if (Files.exists(path)) status("Queue: " + e.getMessage());
        }
      }
      wake.poll(8, TimeUnit.SECONDS);
    }
  }

  void deliver(Path path) throws Exception {
    JSONObject job = read(path),
        offer = job.getJSONObject("Offer"),
        target = job.getJSONObject("Target");
    String id = offer.getString("ID"),
        sync = offer.optString("Sync"),
        recipient = target.getString("ID");
    JSONObject p = peer(recipient);
    if (p == null) p = target;
    String name = p.getString("Name");
    if (!job.optString("Hold").isEmpty()) {
      event("job", id, name + " · " + job.getString("Hold"));
      return;
    }
    Socket socket;
    synchronized (jobs) {
      if (closed || !Files.exists(path)) return;
      if (!sync.isEmpty()
          && (!known(recipient)
              || !id.equals(read(dir.resolve(sync + ".sync")).optString("Pending")))) return;
      socket = new Socket();
      outgoing = socket;
      active = id;
    }
    event("job", id, "Sending to " + name);
    Exception failure = null;
    try (Socket connection = socket) {
      InetAddress address = InetAddress.getByName(p.getString("IP"));
      require(local(address), "Choose the original device");
      connection.connect(new InetSocketAddress(address, PORT), 5000);
      new NearbyProtocol(this).transmit(connection, job, p);
    } catch (Exception e) {
      failure = e;
    }
    synchronized (jobs) {
      outgoing = null;
      active = "";
      if (closed || !Files.exists(path)) return;
      if (failure == null) {
        finishSync(offer, false);
        Files.delete(path);
        release(job.getJSONArray("Sources"));
        emit(
            object(
                "Type", "complete", "ID", id, "Text", "Sent to " + name, "Total", validate(offer)));
      } else if (failure instanceof Hold || failure instanceof JSONException) {
        store(path, job.put("Hold", failure.getMessage()));
        event("job", id, name + " · " + failure.getMessage());
      } else event("job", id, "Waiting for " + name + " · will retry");
    }
  }

  void startSync(String id, JSONArray paths) throws Exception {
    require(known(id) && paths != null && paths.length() == 1, "Pair the device first");
    Path root = Paths.get(paths.getString(0)).toRealPath();
    String lowerRoot = root.toString().toLowerCase(Locale.ROOT);
    require(
        Files.isDirectory(root)
            && !downloads.startsWith(root)
            && !dir.startsWith(root)
            && !root.startsWith(dir)
            && !lowerRoot.contains("/lightspeed-sync-")
            && !lowerRoot.contains("/.lightspeed-"),
        "Choose a local folder outside Lightspeed state and incoming sync folders");
    String key = digest(id + "\n" + root);
    Path file = dir.resolve(key + ".sync");
    synchronized (jobs) {
      require(!Files.exists(file), "Already syncing this folder");
      store(
          file,
          object(
              "ID",
              key,
              "PeerID",
              id,
              "Folder",
              root.toString(),
              "Delivered",
              object(),
              "Pending",
              ""));
    }
    scan.offer(true);
  }

  void stopSync(String id) throws Exception {
    synchronized (jobs) {
      Path path = dir.resolve(id + ".sync");
      if (!Files.exists(path)) return;
      String pending = read(path).optString("Pending");
      Files.delete(path);
      if (ID.matcher(pending).matches() && Files.exists(dir.resolve(pending + ".job")))
        changeJob(pending, true);
      event("unsync", id, "");
    }
  }

  void finishSync(JSONObject offer, boolean discard) throws Exception {
    String sync = offer.optString("Sync");
    if (sync.isEmpty()) return;
    Path path = dir.resolve(sync + ".sync");
    if (!Files.exists(path)) return;
    JSONObject rule = read(path);
    if (!rule.optString("Pending").equals(offer.getString("ID"))) return;
    if (discard) {
      Files.delete(path);
      event("unsync", sync, "");
      return;
    }
    JSONObject delivered = rule.getJSONObject("Delivered");
    JSONArray files = offer.getJSONArray("Files");
    for (int i = 0; i < files.length(); i++) {
      JSONObject entry = files.getJSONObject(i);
      delivered.put(entry.getString("Path"), entry);
    }
    store(path, rule.put("Pending", ""));
  }

  void watch() throws Exception {
    while (!closed) {
      for (Path file : paths(".sync")) {
        if (closed) return;
        try {
          scanRule(file);
        } catch (Exception e) {
          if (Files.exists(file)) status("Sync: " + e.getMessage());
        }
      }
      scan.poll(60, TimeUnit.SECONDS);
    }
  }

  void scanRule(Path file) throws Exception {
    JSONObject rule = read(file);
    String id = rule.getString("ID"),
        recipient = rule.getString("PeerID"),
        folder = rule.getString("Folder");
    JSONObject p = peer(recipient);
    if (p == null || !p.optBoolean("Known")) {
      stopSync(id);
      return;
    }
    event("sync", id, folder + " → " + p.getString("Name"));
    if (!rule.optString("Pending").isEmpty()) return;
    require(Files.isDirectory(Paths.get(folder), LinkOption.NOFOLLOW_LINKS), "Folder unavailable");
    JSONObject job = prepare(new JSONArray().put(folder), p, rule);
    if (job == null) return;
    synchronized (jobs) {
      if (closed
          || !Files.exists(file)
          || !known(recipient)
          || !read(file).optString("Pending").isEmpty()) return;
      String pending = job.getJSONObject("Offer").getString("ID");
      Path path = dir.resolve(pending + ".job");
      store(path, job);
      try {
        store(file, rule.put("Pending", pending));
      } catch (Exception e) {
        Files.deleteIfExists(path);
        throw e;
      }
    }
    wake.offer(true);
  }
}
