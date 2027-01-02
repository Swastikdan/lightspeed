package local.lightspeed;

import static local.lightspeed.NearbyFiles.*;

import java.io.*;
import java.net.*;
import java.nio.file.*;
import java.security.*;
import java.util.*;
import java.util.concurrent.*;
import org.conscrypt.Conscrypt;
import org.json.*;

final class NearbyTest {
  static Nearby node(Path root, List<String> prompts) throws Exception {
    return node(root, prompts, false);
  }

  static Nearby node(Path root, List<String> prompts, boolean readOnly) throws Exception {
    Nearby[] owner = new Nearby[1];
    owner[0] =
        new Nearby(
            root.resolve("private").toFile(),
            root.resolve("downloads").toFile(),
            "Android",
            readOnly,
            socket -> Conscrypt.exportKeyingMaterial(socket, NearbyTLS.LABEL, null, 4),
            event -> {
              String text = event.optString("Text");
              if (event.optString("Type").equals("ask")) {
                prompts.add(text);
                owner[0].command("accept", event.optString("ID"), null, "");
              }
              if (event.optString("Type").equals("status")) System.out.println(text);
            },
            () -> {
              throw new AssertionError("Nearby unavailable");
            });
    owner[0].initialize();
    return owner[0];
  }

  static void deliver(Nearby sender, Nearby receiver, Path job) throws Exception {
    try (ServerSocket server =
        new ServerSocket(Nearby.PORT, 1, InetAddress.getByName("127.0.0.1"))) {
      server.setSoTimeout(5000);
      FutureTask<Void> receive =
          new FutureTask<>(
              () -> {
                try (Socket socket = server.accept()) {
                  new NearbyProtocol(receiver).receive(socket);
                }
                return null;
              });
      new Thread(receive).start();
      sender.deliver(job);
      receive.get(10, TimeUnit.SECONDS);
    }
  }

  static void testQueue(Path base, Nearby sender) throws Exception {
    List<String> approvals = new ArrayList<>();
    Path other = base.resolve("receiver");
    Nearby receiver = node(other, approvals);
    String id = receiver.tls.id;
    JSONObject target = object("ID", id, "IP", "127.0.0.1", "Name", "Receiver");
    Path folder = Files.createDirectory(base.resolve("sync"));
    Path source = Files.write(folder.resolve("item"), new byte[] {1, 2, 3});
    JSONObject first = prepare(new JSONArray().put(source.toString()), target, null);
    Path queued = sender.dir.resolve(first.getJSONObject("Offer").getString("ID") + ".job");
    String batch = receipt(sender.tls.id, first.getJSONObject("Offer"));
    Path partial =
        Files.createDirectories(receiver.downloads.resolve(".lightspeed-" + batch + ".partial"));
    Files.write(partial.resolve("item"), new byte[] {1, 2});
    store(receiver.dir.resolve(batch + ".receipt"), "accepted");
    store(queued, first);
    deliver(sender, receiver, queued);
    assert !Files.exists(queued) && sender.known(id) && receiver.known(sender.tls.id);
    assert approvals.size() == 2;
    assert receiver.paths(".grant").isEmpty();
    assert Arrays.equals(
        Files.readAllBytes(
            receiver.downloads.resolve("Lightspeed-" + batch.substring(0, 16)).resolve("item")),
        new byte[] {1, 2, 3});
    store(queued, first);
    deliver(sender, receiver, queued);
    assert !Files.exists(queued) && approvals.size() == 2;
    sender.startSync(id, new JSONArray().put(folder.toString()));
    Path rule = sender.paths(".sync").get(0);
    sender.scanRule(rule);
    deliver(sender, receiver, sender.paths(".job").get(0));
    assert approvals.size() == 3;
    Files.write(source, new byte[] {4, 5});
    sender.scanRule(rule);
    deliver(sender, receiver, sender.paths(".job").get(0));
    assert approvals.size() == 3;
    String syncFolder =
        "Lightspeed-Sync-" + digest(sender.tls.id + read(rule).getString("ID")).substring(0, 16);
    Path received = receiver.downloads.resolve(syncFolder).resolve("sync");
    assert Arrays.equals(Files.readAllBytes(received.resolve("item")), new byte[] {4, 5});
    try (DirectoryStream<Path> versions = Files.newDirectoryStream(received, "item.previous-*")) {
      assert Arrays.equals(Files.readAllBytes(versions.iterator().next()), new byte[] {1, 2, 3});
    }
    receiver.forget(sender.tls.id);
    assert receiver.paths(".grant").isEmpty();
    receiver.destroy();
    Nearby locked = node(other, approvals, true);
    sender.enqueue(id, new JSONArray().put(source.toString()));
    Path held = sender.paths(".job").get(0);
    deliver(sender, locked, held);
    assert read(held).getString("Hold").contains("read-only");
    String job = read(held).getJSONObject("Offer").getString("ID");
    sender.changeJob(job, false);
    assert read(held).getString("Hold").isEmpty();
    sender.changeJob(job, true);
    assert Files.exists(source) && sender.paths(".job").isEmpty();
    locked.destroy();
    System.out.println(
        "Fresh identities, queue, sync history, forget, read-only, retry and removal passed");
  }

  // Cross several buffer boundaries, including a tail shorter than a TLS record.
  static void testPipeline(Path base) throws Exception {
    Nearby sender = node(base.resolve("pipeline-sender"), new ArrayList<>());
    Nearby receiver = node(base.resolve("pipeline-receiver"), new ArrayList<>());
    try {
      Path source = Files.createDirectory(base.resolve("pipeline-files"));
      Random random = new Random(35);
      for (int length : new int[] {0, 71, 3 * 1024 * 1024 + 17, 4 * 1024 * 1024 + 129}) {
        byte[] bytes = new byte[length];
        random.nextBytes(bytes);
        Files.write(source.resolve("file-" + length), bytes);
      }
      JSONObject target = object("ID", receiver.tls.id, "Name", "Receiver", "IP", "127.0.0.1");
      JSONObject job = prepare(new JSONArray().put(source.toString()), target, null);
      JSONObject offer = job.getJSONObject("Offer");
      String key = receipt(sender.tls.id, offer);
      Path stage =
          Files.createDirectories(
              receiver
                  .downloads
                  .resolve(".lightspeed-" + key + ".partial")
                  .resolve(source.getFileName()));
      for (int length : new int[] {3 * 1024 * 1024 + 17, 4 * 1024 * 1024 + 129}) {
        String name = "file-" + length;
        byte[] prefix = Arrays.copyOf(Files.readAllBytes(source.resolve(name)), 65539);
        if (length > 4 * 1024 * 1024) prefix[0] ^= 1;
        Files.write(stage.resolve(name), prefix);
      }
      Path queued = sender.dir.resolve(offer.getString("ID") + ".job");
      store(queued, job);
      deliver(sender, receiver, queued);
      Path dest =
          receiver
              .downloads
              .resolve("Lightspeed-" + key.substring(0, 16))
              .resolve(source.getFileName());
      if (Files.exists(queued) || Files.exists(stage))
        throw new AssertionError("Incomplete publication");
      try (DirectoryStream<Path> paths = Files.newDirectoryStream(source)) {
        for (Path path : paths)
          if (!Arrays.equals(
              Files.readAllBytes(path), Files.readAllBytes(dest.resolve(path.getFileName()))))
            throw new AssertionError("Wrong bytes: " + path);
      }
      System.out.println(
          "Ordered writes, valid and damaged prefixes and partial final blocks passed");
    } finally {
      sender.destroy();
      receiver.destroy();
    }
  }

  // Small files are announced in groups. Mix in large files, partials and a refusal.
  static void testGroups(Path base) throws Exception {
    Nearby sender = node(base.resolve("group-sender"), new ArrayList<>());
    Nearby receiver = node(base.resolve("group-receiver"), new ArrayList<>());
    try {
      Path source = Files.createDirectory(base.resolve("group-files"));
      Random random = new Random(7);
      for (int i = 0; i < 400; i++) {
        Path dir = Files.createDirectories(source.resolve("part " + i / 100));
        byte[] bytes = new byte[i % 90 == 0 ? BLOCK + 1000 + i : i * 9];
        random.nextBytes(bytes);
        Files.write(dir.resolve("file-" + i), bytes);
      }
      JSONObject target = object("ID", receiver.tls.id, "Name", "Receiver", "IP", "127.0.0.1");
      JSONObject job = prepare(new JSONArray().put(source.toString()), target, null);
      JSONObject offer = job.getJSONObject("Offer");
      String key = receipt(sender.tls.id, offer);
      Path stage = receiver.downloads.resolve(".lightspeed-" + key + ".partial");
      Path part = Files.createDirectories(stage.resolve("group-files/part 0"));
      Files.write(
          part.resolve("file-50"),
          Arrays.copyOf(Files.readAllBytes(source.resolve("part 0/file-50")), 200));
      Files.write(part.resolve("file-51"), new byte[100]);
      Files.write(part.resolve("file-52"), new byte[9000]);
      Path blocked = Files.createDirectory(part.resolve("file-60"));
      Path queued = sender.dir.resolve(offer.getString("ID") + ".job");
      store(queued, job);
      deliver(sender, receiver, queued);
      assert read(queued).getString("Hold").contains("could not save") : read(queued);
      Files.delete(blocked);
      sender.changeJob(offer.getString("ID"), false);
      long started = System.nanoTime();
      deliver(sender, receiver, queued);
      assert !Files.exists(queued) && !Files.exists(stage);
      Path dest = receiver.downloads.resolve("Lightspeed-" + key.substring(0, 16));
      try (java.util.stream.Stream<Path> tree = Files.walk(source)) {
        for (Path path : (Iterable<Path>) tree.filter(Files::isRegularFile)::iterator)
          assert Arrays.equals(
                  Files.readAllBytes(path),
                  Files.readAllBytes(dest.resolve(base.relativize(path).toString())))
              : path;
      }
      assert NearbyProtocol.size(1).equals("1 byte")
          && NearbyProtocol.size(999).equals("999 bytes");
      assert NearbyProtocol.size(1_500_000).endsWith(" MB")
          && NearbyProtocol.size(999_999).startsWith("1");
      System.out.println(
          "Grouped small files, partials and refusal passed in "
              + (System.nanoTime() - started) / 1000000
              + " ms");
    } finally {
      sender.destroy();
      receiver.destroy();
    }
  }

  public static void main(String[] args) throws Exception {
    Security.insertProviderAt(Conscrypt.newProvider(), 1);
    Path base = Paths.get(args[0]);
    Path folder = Files.createDirectories(base.resolve("旅行 & photos"));
    byte[] data = new byte[8 * 1024 * 1024];
    new Random(17).nextBytes(data);
    Files.write(folder.resolve("item"), data);
    Files.createDirectory(folder.resolve("empty"));
    ProcessBuilder builder =
        new ProcessBuilder(base.resolve("interop").toString(), "-test.run=^TestInterop$");
    builder.environment().put("NEARBY_TEST_ROOT", base.toString());
    Process process = builder.redirectError(ProcessBuilder.Redirect.INHERIT).start();
    List<String> prompts = new ArrayList<>();
    try (BufferedReader reader =
            new BufferedReader(new InputStreamReader(process.getInputStream()));
        PrintWriter writer = new PrintWriter(process.getOutputStream(), true);
        ServerSocket listener = new ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))) {
      listener.setSoTimeout(15000);
      String[] remote = reader.readLine().split(" ");
      Nearby a = node(base.resolve("mac"), prompts);
      assert a.tls.id.equals(remote[2]);
      JSONObject peer = object("ID", remote[0], "Name", "Go", "IP", "127.0.0.1");
      JSONObject job = prepare(new JSONArray().put(folder.toString()), peer, null);
      try (Socket socket = new Socket("127.0.0.1", Integer.parseInt(remote[1]))) {
        new NearbyProtocol(a).transmit(socket, job, peer);
      }
      String code = reader.readLine().split("Compare ")[1].substring(0, 6);
      assert prompts.get(0).contains(code);
      assert reader.readLine().startsWith("Receive");
      String sent = receipt(a.tls.id, job.getJSONObject("Offer"));
      assert state(base.resolve("peer/private/" + sent + ".receipt")).equals("complete");
      assert node(base.resolve("mac"), prompts).known(remote[0]);
      writer.println(listener.getLocalPort());
      String key = reader.readLine();
      for (int i = 0; i < 2; i++) {
        try (Socket socket = listener.accept()) {
          new NearbyProtocol(a).receive(socket);
        }
        if (i == 0) {
          Path part =
              a.downloads
                  .resolve(".lightspeed-" + key + ".partial")
                  .resolve(folder.getFileName())
                  .resolve("item");
          assert Files.size(part) > 0 && Files.size(part) < data.length;
        }
      }
      assert process.waitFor(10, TimeUnit.SECONDS) && process.exitValue() == 0 : reader.readLine();
      assert state(a.dir.resolve(key + ".receipt")).equals("complete");
      assert Arrays.equals(
          data,
          Files.readAllBytes(
              a.downloads
                  .resolve("Lightspeed-" + key.substring(0, 16))
                  .resolve(folder.getFileName())
                  .resolve("item")));
      assert prompts.size() == 2 : prompts;
      System.out.println(
          "Matched pairing codes, Go identity, bidirectional transfer, receipts and resume passed");
      a.destroy();
    } finally {
      process.destroyForcibly();
    }
    Nearby fresh = node(base.resolve("fresh"), prompts);
    assert node(base.resolve("fresh"), prompts).tls.id.equals(fresh.tls.id);
    for (String bad :
        new String[] {
          "dir./file",
          "bad ",
          "a\nb",
          "../escape",
          "/absolute",
          "dir//file",
          "dir/..",
          "C:drive",
          "dir\\name"
        }) {
      JSONObject offer =
          object(
              "ID",
              fresh.tls.id,
              "Files",
              new JSONArray().put(object("Path", bad, "Directory", true, "Size", 0)));
      try {
        validate(offer);
        throw new AssertionError(bad);
      } catch (Hold expected) {
      }
    }
    JSONArray entries = new JSONArray();
    JSONObject selection = object("ID", fresh.tls.id, "Files", entries);
    for (int i = 0; i < 32; i++) {
      entries.put(
          object("Path", "file" + i, "Directory", false, "Hash", fresh.tls.id, "Size", 1L << 50));
    }
    assert validate(selection) == (1L << 55);
    for (String name : new String[] {"extra", "FILE0/child"}) {
      entries.put(
          object(
              "Path",
              name,
              "Directory",
              false,
              "Hash",
              fresh.tls.id,
              "Size",
              name.equals("extra") ? 1 : 0));
      try {
        validate(selection);
        throw new AssertionError(name);
      } catch (Hold expected) {
      }
      entries.remove(entries.length() - 1);
    }
    testQueue(base, fresh);
    testPipeline(base);
    testGroups(base);
    fresh.destroy();
  }
}
