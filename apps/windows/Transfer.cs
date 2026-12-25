using System.IO;
using System.Security.Cryptography;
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
        using var stream = File.OpenRead(path);
        return Convert.ToHexStringLower(await SHA256.HashDataAsync(stream, ct));
    }
    public static async Task<string> RemoteHash(Phone phone, string path, CancellationToken ct) =>
        Encoding.ASCII.GetString(await phone.Call("hash", ct, path));

    static async Task<byte[]> Blocks(Stream file, byte[] buffer, CancellationToken ct)
    {
        using var hashes = new MemoryStream();
        int block = buffer.Length;
        file.Position = 0;
        while (file.Position < file.Length)
        {
            var data = buffer.AsMemory(0, (int)Math.Min(block, file.Length - file.Position));
            await file.ReadExactlyAsync(data, ct);
            hashes.Write(SHA256.HashData(data.Span));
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
        long wired = 0;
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
            bool useUsb = usb?.CanSeek == true;
            for (long pos = 0; pos < Size; pos += step)
            {
                await checkpoint();
                ct.ThrowIfCancellationRequested();
                int length = (int)Math.Min(Size - pos, step);
                if (reuse.Length == 0 || reuse[pos / step] == 0)
                {
                    file.Position = pos;
                    buffer ??= new byte[(int)Math.Min(Size, step)];
                    var data = buffer.AsMemory(0, length);
                    if (upload) await file.ReadExactlyAsync(data, ct);
                    bool sent = false;
                    if (useUsb && (upload || pos / step % 2 == 0))
                    {
                        try
                        {
                            usb!.Position = pos;
                            if (upload) { await usb.WriteAsync(data, ct); await usb.FlushAsync(ct); }
                            else await usb.ReadExactlyAsync(data, ct);
                            sent = true;
                            wired += length;
                        }
                        catch (Exception) when (!ct.IsCancellationRequested)
                        {
                            if (upload) throw new IOException("USB write failed. Disable USB and resume over Wi-Fi.");
                            useUsb = false;
                        }
                    }
                    if (!sent)
                    {
                        var stats = $"{(upload ? "send" : "receive")},{wired},{pos - wired},{(useUsb ? 2 : 1)},{pos / step},{(Size + step - 1) / step}";
                        if (upload) await phone.Call("write", ct, Part, stats, offset: pos, data: data);
                        else await phone.Call("read", ct, Remote, stats, offset: pos, count: length, destination: data);
                    }
                    if (!upload)
                    {
                        await file.WriteAsync(data, ct);
                    }
                }
                progress(pos + length, wired);
            }
        }
        if (Size == 0) progress(0, 0);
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
    public void Save()
    {
        Directory.CreateDirectory(Root);
        File.WriteAllText(Journal + ".new", JsonSerializer.Serialize(this));
        File.Move(Journal + ".new", Journal, true);
    }
}
