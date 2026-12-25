package local.lightspeed;

import static java.nio.file.LinkOption.NOFOLLOW_LINKS;
import static java.nio.file.StandardOpenOption.*;
import static local.lightspeed.NearbyFiles.*;

import java.io.*;
import java.net.*;
import java.nio.*;
import java.nio.channels.*;
import java.nio.file.*;
import java.security.*;
import java.util.concurrent.Future;
import org.json.*;

final class NearbyProtocol {
  private static final int LARGE_TRANSFER = 2 << 20;
  final Nearby node;

  private static byte[] transferBuffer(long bytes) {
    // Keep a usable minimum for verifying an existing sync destination.
    return new byte
        [bytes >= LARGE_TRANSFER ? 2 * BLOCK : (int) Math.min(BLOCK, Math.max(8192, bytes))];
  }

  private byte[] block;
  private ByteBuffer second;
  long total, done, last;

  NearbyProtocol(Nearby node) {
    this.node = node;
  }

  void transmit(Socket socket, JSONObject job, JSONObject peer) throws Exception {
    String id = job.getJSONObject("Target").getString("ID"), name = peer.getString("Name");
    require(id.equals(peer.getString("ID")), "Choose the original device");
    JSONObject offer = job.getJSONObject("Offer");
    JSONArray files = offer.getJSONArray("Files"), sources = job.getJSONArray("Sources");
    total = validate(offer);
    block = transferBuffer(total);
    try (NearbyTLS.Session w = node.tls.new Session(socket, id)) {
      boolean pair = !node.known(id);
      w.write(object("Name", node.name, "Count", files.length(), "Bytes", total, "Pair", pair));
      String mode = w.response().getString("State");
      require(mode.equals("pair") || mode.equals("known"), "Unexpected pairing response");
      if (pair || mode.equals("pair"))
        require(
            node.ask(
                "Send to " + name + "? Compare " + w.code + " on both devices before accepting."),
            "Pairing cancelled");
      require(w.response().getString("State").equals("ready"), "Device is not ready");
      w.write(offer);
      for (int i = 0; i < files.length(); i++) {
        JSONObject e = files.getJSONObject(i);
        if (e.getBoolean("Directory")) continue;
        JSONObject response = w.response();
        if (response.getString("State").equals("complete")) {
          node.remember(peer);
          return;
        }
        require(response.getString("State").equals("offset"), "Invalid resume response");
        if (!node.known(id)) node.remember(peer);
        sendFile(w, Paths.get(sources.getString(i)), e, response);
      }
      if (total >= LARGE_TRANSFER) node.status("Waiting for confirmation from " + name);
      require(w.response().getString("State").equals("complete"), "Delivery not confirmed");
      node.remember(peer);
    }
  }

  void sendFile(NearbyTLS.Session w, Path path, JSONObject e, JSONObject response)
      throws Exception {
    long size = e.getLong("Size"), offset = response.getLong("Offset");
    require(offset >= 0 && offset <= size, "Invalid resume offset");
    String changed = "Source changed: " + e.getString("Path");
    require(Files.isRegularFile(path, NOFOLLOW_LINKS), changed);
    try (FileChannel file = FileChannel.open(path, READ, NOFOLLOW_LINKS)) {
      require(file.size() == size, changed);
      MessageDigest md = MessageDigest.getInstance("SHA-256");
      // Snapshot when supported. Providers without clone support reread the prefix.
      long checked = 0;
      if (offset > 0) {
        String prefix;
        updateHash(file, offset, md, block);
        try {
          prefix = hex(((MessageDigest) md.clone()).digest());
          checked = offset;
        } catch (CloneNotSupportedException unsupported) {
          prefix = hex(md.digest());
          file.position(0);
        }
        if (!prefix.equals(response.optString("Hash"))) offset = 0;
      }
      require(hash(file, size - checked, md, block).equals(e.getString("Hash")), changed);
      w.write(object("State", "data", "Offset", offset, "Hash", ""));
      copy(w, file, e, offset, true);
    }
  }

  private static void writeBlock(FileChannel file, ByteBuffer data) throws IOException {
    while (data.hasRemaining()) file.write(data);
  }

  void copy(NearbyTLS.Session w, FileChannel file, JSONObject e, long offset, boolean sending)
      throws Exception {
    long size = e.getLong("Size");
    file.position(offset);
    ByteBuffer first = ByteBuffer.wrap(block);
    ByteBuffer buffer = first;
    Future<?> pending = null;
    try {
      while (offset < size) {
        int n = (int) Math.min(block.length, size - offset);
        buffer.clear();
        buffer.limit(n);
        if (sending) {
          n = file.read(buffer);
          require(n > 0, "Source changed");
        } else {
          // Save even a short final block if the connection drops mid-read.
          int received = 0;
          try {
            while (received < n) {
              int count = w.in.read(buffer.array(), received, n - received);
              if (count < 0) throw new EOFException();
              received += count;
            }
          } catch (IOException interrupted) {
            if (pending != null) pending.get();
            buffer.limit(received);
            writeBlock(file, buffer);
            throw interrupted;
          }
        }
        // One ordered write at a time. The other buffer is free for the next
        // disk or TLS read. Drain the pending write on failure as well.
        if (pending != null) {
          pending.get();
          pending = null;
        }
        buffer.position(0);
        buffer.limit(n);
        if (offset + n < size) {
          if (second == null) second = ByteBuffer.allocate(block.length);
          ByteBuffer ready = buffer;
          pending =
              node.network.submit(
                  () -> {
                    if (sending) w.send(ready.array(), ready.limit());
                    else writeBlock(file, ready);
                    return null;
                  });
          buffer = ready == first ? second : first;
        } else if (sending) w.send(buffer.array(), n);
        else writeBlock(file, buffer);
        offset += n;
        long now = System.nanoTime();
        if (now - last >= 150000000L || done + offset == total) {
          node.emit(
              object(
                  "Type",
                  "progress",
                  "Text",
                  (sending ? "Sending" : "Receiving") + " · " + e.getString("Path"),
                  "Done",
                  done + offset,
                  "Total",
                  total));
          last = now;
        }
      }
    } finally {
      if (pending != null) pending.get();
    }
    done += size;
  }

  void receive(Socket socket) throws Exception {
    try (NearbyTLS.Session w = node.tls.new Session(socket, null)) {
      JSONObject hello = w.read(2048);
      int count = hello.getInt("Count");
      require(count > 0 && count <= 50000 && hello.getLong("Bytes") >= 0, "Invalid transfer");
      if (node.readOnly) {
        w.reply("readonly");
        return;
      }
      String id = w.peer;
      JSONObject saved = node.peer(id);
      boolean known = saved != null && saved.optBoolean("Known");
      String name = known ? saved.getString("Name") : Nearby.label(hello.optString("Name"));
      boolean pair = !known || hello.optBoolean("Pair");
      w.reply(pair ? "pair" : "known");
      if (pair && !node.ask("Pair with " + name + "? Compare " + w.code + " on both devices.")) {
        w.reply("deny");
        return;
      }
      w.reply("ready");
      JSONObject offer = w.read(16 << 20);
      total = validate(offer);
      block = transferBuffer(total);
      JSONArray files = offer.getJSONArray("Files");
      require(files.length() == count && total == hello.getLong("Bytes"), "Selection changed");
      String key = receipt(id, offer), sync = offer.optString("Sync");
      Path marker = node.dir.resolve(key + ".receipt");
      // Forget removes grants for this identity, including interrupted selections.
      Path approval = node.dir.resolve(key + ".grant");
      String previous = state(marker);
      if (previous.equals("complete")) {
        w.reply("complete");
        return;
      }
      String folder =
          sync.isEmpty()
              ? "Lightspeed-" + key.substring(0, 16)
              : "Lightspeed-Sync-" + digest(id + sync).substring(0, 16);
      try {
        if (!sync.isEmpty()) {
          Path grant = node.dir.resolve(folder + ".grant");
          if (!known || !node.known(id) || !id.equals(state(grant))) {
            if (!node.ask(
                "Allow ongoing one-way sync from "
                    + name
                    + " into Downloads/"
                    + folder
                    + "? Future changes arrive automatically. Forget this device to revoke.")) {
              w.reply("deny");
              return;
            }
            store(grant, id);
          }
        } else if (!known || !node.known(id) || !id.equals(state(approval))) {
          if (!node.ask(
              "Receive "
                  + count
                  + " items ("
                  + total
                  + " bytes) from "
                  + name
                  + " in Downloads? First item: "
                  + Nearby.label(files.getJSONObject(0).getString("Path")))) {
            w.reply("deny");
            return;
          }
          store(approval, id);
        }
        node.remember(
            object("Name", name, "ID", id, "IP", socket.getInetAddress().getHostAddress()));
        save(w, files, key, node.downloads.resolve(folder), !sync.isEmpty());
        store(marker, "complete");
        if (sync.isEmpty()) Files.deleteIfExists(approval);
      } catch (SocketException
          | EOFException
          | InterruptedIOException
          | javax.net.ssl.SSLException e) {
        node.status("Interrupted · waiting for " + name);
        return;
      } catch (Exception e) {
        node.status("Receive failed: " + e.getMessage());
        w.reply("error");
        return;
      }
      w.reply("complete");
      node.emit(
          object(
              "Type",
              "complete",
              "Total",
              total,
              "Text",
              "Received from " + name + " in Downloads/" + folder));
    }
  }

  void save(NearbyTLS.Session w, JSONArray files, String key, Path dest, boolean sync)
      throws Exception {
    Files.createDirectories(node.downloads);
    if (!sync && Files.exists(dest, NOFOLLOW_LINKS)) {
      verify(dest, files, block);
      return;
    }
    Path stage = directory(node.downloads.resolve(".lightspeed-" + key + ".partial"));
    boolean verified = false;
    for (int i = 0; i < files.length(); i++) {
      JSONObject e = files.getJSONObject(i);
      Path path = target(stage, e, true);
      if (e.getBoolean("Directory")) continue;
      try (FileChannel file = FileChannel.open(path, CREATE, READ, WRITE, NOFOLLOW_LINKS)) {
        long off = file.size();
        if (off > e.getLong("Size")) off = 0;
        String prefix = hash(file, off, MessageDigest.getInstance("SHA-256"), block);
        w.write(object("State", "offset", "Offset", off, "Hash", prefix));
        JSONObject response = w.read(2048);
        long start = response.getLong("Offset");
        require(
            response.getString("State").equals("data") && (start == 0 || start == off),
            "Invalid resume offset");
        file.truncate(start);
        copy(w, file, e, start, false);
        if (i == files.length() - 1 && total >= LARGE_TRANSFER) {
          // All writes have completed. Read back the staged files while the
          // filesystem flushes them. Wait for both before publishing anything.
          node.status("Verifying received files…");
          Future<?> flush =
              node.network.submit(
                  () -> {
                    file.force(true);
                    return null;
                  });
          try {
            verify(stage, files, block);
            verified = true;
          } finally {
            flush.get();
          }
        } else file.force(true);
      }
    }
    if (!verified) verify(stage, files, block);
    if (sync) publishSync(stage, dest, files, block);
    else Files.move(stage, dest);
  }
}
