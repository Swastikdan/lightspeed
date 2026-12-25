using System.IO;
using System.Buffers;
using System.Text;
using System.Text.Json;


namespace Lightspeed;

record Item(string Local, string Remote, long Size, string Hash, Guid Id)
{
    public string Folder => Remote.Contains('/') ? Remote[..Remote.LastIndexOf('/')] : "";
    public string Part => Remote[..(Remote.LastIndexOf('/') + 1)] + $"Lightspeed-{Id}.part";
    public string Temp => Path.Combine(Path.GetDirectoryName(Local)!, $".{Id}.partial");
    public static async Task<string> LocalHash(string path, CancellationToken ct)
    {
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read,
            1, FileOptions.Asynchronous | FileOptions.SequentialScan);
        using var digest = new TransferDigest();
        var bytes = ArrayPool<byte>.Shared.Rent((int)Math.Clamp(stream.Length, 4096, 1 << 20));
        try
        {
            int n;
            while ((n = await stream.ReadAsync(bytes.AsMemory(), ct).ConfigureAwait(false)) != 0)
                digest.Append(bytes, n);
            return Convert.ToHexStringLower(digest.FinishBlock());
        }
        finally { ArrayPool<byte>.Shared.Return(bytes, clearArray: true); }
    }
    public static async Task<string> RemoteHash(Phone phone, string path, CancellationToken ct) =>
        Encoding.ASCII.GetString(await phone.Call("hash", ct, path));

    static async Task<byte[]> Blocks(Stream file, byte[] buffer, CancellationToken ct)
    {
        using var hashes = new MemoryStream();
        using var digest = new TransferDigest();
        int block = buffer.Length;
        file.Position = 0;
        while (file.Position < file.Length)
        {
            var data = buffer.AsMemory(0, (int)Math.Min(block, file.Length - file.Position));
            await file.ReadExactlyAsync(data, ct);
            digest.Append(buffer, data.Length);
            hashes.Write(digest.FinishBlock());
        }
        return hashes.ToArray();
    }

    public async Task Copy(Phone phone, bool upload, ICable? cable,
        Action<long, long> progress, Func<Task> checkpoint, CancellationToken ct)
    {
        if (upload && (File.GetAttributes(Local).HasFlag(System.IO.FileAttributes.ReparsePoint) ||
            new FileInfo(Local).Length != Size)) throw new InvalidOperationException("Source changed.");
        var listing = await phone.List(Folder, ct);
        var dest = listing.FirstOrDefault(e => e.Name == Remote.Split('/').Last());
        if (!upload && dest?.Size != Size) throw new InvalidOperationException("Source changed.");
        if ((upload ? await LocalHash(Local, ct) : await RemoteHash(phone, Remote, ct)) != Hash)
            throw new InvalidOperationException($"Source changed: {Remote}");
        if (upload ? dest != null : File.Exists(Local))
        {
            if ((upload ? await RemoteHash(phone, Remote, ct) : await LocalHash(Local, ct)) != Hash)
                throw new InvalidOperationException($"Destination already exists: {Remote}");
            progress(Size, 0);
            return;
        }
        var saved = listing.FirstOrDefault(e => e.Name == Part.Split('/').Last());
        if (upload && saved == null) await phone.Call("create", ct, Part);
        if (!upload && File.Exists(Temp) && File.GetAttributes(Temp).HasFlag(System.IO.FileAttributes.ReparsePoint))
            throw new InvalidOperationException("Partial file was replaced.");
        using (var file = upload ? File.OpenRead(Local) : File.Open(Temp, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None))
        {
            int step = (int)Core.Block(Size);
            long partial = upload ? saved?.Size ?? 0 : file.Length;
            byte[] reuse = [];
            if (partial < 0 || partial > Size) throw new InvalidDataException("Invalid partial size.");
            byte[]? buffer = null;
            if (partial > 0)
            {
                // Join both reads before reusing the stream or issuing another request.
                buffer = new byte[(int)Math.Min(Size, step)];
                var manifests = await Task.WhenAll(
                    phone.Call("blocks1", ct, upload ? Part : Remote, count: step),
                    Blocks(file, buffer, ct));
                var remote = manifests[0];
                var local = manifests[1];
                reuse = Core.Reuse(Size, partial, upload ? local : remote, upload ? remote : local);
            }
            // WPD providers may buffer a whole write until Close. Never interleave
            // another writer with that stream, or reopen a saved upload in truncate mode.
            using var usb = cable == null || upload && partial != 0 ? null : await cable.Open(this, upload);
            bool hybrid = !upload && usb?.CanSeek == true;
            using var schedule = new Schedule(Size, hybrid, reuse);
            var reportLock = new object();
            long reported = -1;
            using var stop = CancellationTokenSource.CreateLinkedTokenSource(ct);
            async Task Worker(bool cableLane)
            {
                uint lane = cableLane ? 1u : 0u;
                byte[]? storage = cableLane && hybrid ? null : buffer;
                try
                {
                    while (true)
                    {
                        stop.Token.ThrowIfCancellationRequested();
                        var part = schedule.Step(lane, Schedule.Action.Claim);
                        if (part.Length == 0) return;
                        await checkpoint();
                        stop.Token.ThrowIfCancellationRequested();
                        storage ??= new byte[(int)Math.Min(Size, step)];
                        var data = storage.AsMemory(0, (int)part.Length);
                        if (upload)
                        {
                            file.Position = part.Offset;
                            await file.ReadExactlyAsync(data, stop.Token);
                        }
                        if (cableLane)
                        {
                            try
                            {
                                usb!.Position = part.Offset;
                                if (upload)
                                {
                                    await usb.WriteAsync(data, stop.Token);
                                    await usb.FlushAsync(stop.Token);
                                }
                                else await usb.ReadExactlyAsync(data, stop.Token);
                            }
                            catch (Exception ex) when (!stop.IsCancellationRequested)
                            {
                                if (upload) throw new IOException("USB write failed. Disable USB and resume over Wi-Fi.", ex);
                                schedule.Step(lane, Schedule.Action.Retry);
                                return;
                            }
                        }
                        else
                        {
                            var stats = $"{(upload ? "send" : "receive")},{part.Wired},{part.Completed - part.Wired},{(hybrid ? 2 : 1)},{part.Chunks},{part.Total}";
                            if (upload) await phone.Call("write", stop.Token, Part, stats, offset: part.Offset, data: data);
                            else await phone.Call("read", stop.Token, Remote, stats, offset: part.Offset, count: data.Length, destination: data);
                        }
                        if (!upload) await RandomAccess.WriteAsync(file.SafeFileHandle, data, part.Offset, stop.Token);
                        var done = schedule.Step(lane, Schedule.Action.Complete);
                        lock (reportLock)
                        {
                            if (done.Completed > reported)
                            {
                                reported = done.Completed;
                                progress(done.Completed, done.Wired);
                            }
                        }
                    }
                }
                catch { stop.Cancel(); throw; }
            }

            if (hybrid)
            {
                await Task.WhenAll(Worker(true), Worker(false));
                // USB may fail after Wi-Fi has exhausted its claims.
                if (schedule.Step(0, Schedule.Action.Status).Completed < Size)
                    await Worker(false);
            }
            else await Worker(upload && usb?.CanSeek == true);
            var final = schedule.Step(0, Schedule.Action.Status);
            if (final.Completed != Size) throw new IOException("Incomplete transfer.");
            if (reported < Size) progress(Size, final.Wired);
        }
        var hashes = await Task.WhenAll(RemoteHash(phone, upload ? Part : Remote, ct),
            LocalHash(upload ? Local : Temp, ct));
        if (hashes[0] != Hash || hashes[1] != Hash)
            throw new InvalidOperationException("Verification failed. Resume to repair damaged blocks.");
        if (upload) await phone.Call("move", ct, Part, Remote);
        else File.Move(Temp, Local);
        await phone.Call("status", ct, Remote, upload ? "received,0,0,1" : "sent,0,0,1", Size);
    }

}
interface ICable
{
    Task<Stream?> Open(Item item, bool upload);
}

record Job(string Pin, bool Upload, List<Item> Files, bool Automatic = true)
{
    public static readonly string Root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Lightspeed");
    public static readonly string Journal = Path.Combine(Root, "queue.lsresume");
    public void Save() => SaveTo(Journal);
    internal void SaveTo(string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var bytes = JsonSerializer.SerializeToUtf8Bytes(this);
        if (Core.SaveJob(path, bytes, (nuint)bytes.Length) == 0)
            throw new IOException("Could not commit the transfer journal.");
    }
}
