using Lightspeed;
using System.Security.Cryptography;
using System.Text.Json;

using var vectors = JsonDocument.Parse(File.ReadAllText("tests/vectors/core.json"));
foreach (var row in vectors.RootElement.GetProperty("blocks").EnumerateObject())
    if (Core.Block(long.Parse(row.Name)) != row.Value.GetInt64()) throw new Exception("Block size mismatch");
var ct = CancellationToken.None;
var pin = args[0];
var root = args[1];
var material = System.Text.Encoding.UTF8.GetBytes(pin + new string('a', 64));
if (Core.PhoneCode(material, (nuint)material.Length).ToString("D4") != args[2])
    throw new Exception("Android pairing code mismatch");
Phone Open() => new(_ => new string('b', 64), (_, _) => throw new Exception("Unexpected pairing"));
using (var mismatch = new Phone(_ => throw new Exception("Credentials requested before authentication"),
    (_, _) => throw new Exception("Unexpected enrollment")))
{
    try
    {
        await mismatch.Connect("127.0.0.1", new string('0', 64), Console.WriteLine, ct);
        throw new Exception("Accepted the wrong certificate");
    }
    catch (IOException) { }
}
var path = Path.Combine(root, "local.bin");
var measure = Environment.GetEnvironmentVariable("LIGHTSPEED_BENCH") == "1";
var bytes = RandomNumberGenerator.GetBytes(((measure ? 64 : 5) << 20) + 13);
await File.WriteAllBytesAsync(path, bytes);
var item = new Item(path, "remote.bin", bytes.Length, await Item.LocalHash(path, ct), Guid.NewGuid());
var job = new Job(pin, true, [item]);
var journal = Path.Combine(Path.GetDirectoryName(root)!, "test.lsresume");
(job with { Automatic = false }).SaveTo(journal);
job.SaveTo(journal);
using (var first = Open())
{
    await first.Connect("127.0.0.1", pin, Console.WriteLine, ct);
    try
    {
        await item.Copy(first, true, null, (n, _) => { if (n > 0) first.Dispose(); }, () => Task.CompletedTask, ct);
        throw new Exception("Expected disconnect");
    }
    catch (Exception e) when (e is ObjectDisposedException or IOException) { }
}
using var second = Open();
await second.Connect("127.0.0.1", pin, Console.WriteLine, ct);
var loaded = JsonSerializer.Deserialize<Job>(await File.ReadAllBytesAsync(journal))!;
if (!loaded.Automatic || loaded.Pin != pin) throw new Exception("Wrong journal revision");
var restored = loaded.Files.Single();
await restored.Copy(second, true, null, (_, _) => { }, () => Task.CompletedTask, ct);
File.Delete(path);
await File.WriteAllBytesAsync(item.Temp, bytes[..(3 << 20)]);
long before = GC.GetTotalAllocatedBytes(true);
var clock = System.Diagnostics.Stopwatch.StartNew();
await restored.Copy(second, false, null, (_, _) => { }, () => Task.CompletedTask, ct);
clock.Stop();
if (measure)
{
    long allocated = GC.GetTotalAllocatedBytes(true) - before;
    Console.WriteLine($"Download + verification: {clock.Elapsed.TotalSeconds:F3}s, managed allocations {allocated:N0} bytes");
    // Leave headroom for TLS and runtime differences, but reject a full-file allocation.
    if (allocated >= bytes.LongLength) throw new Exception("Download allocation budget exceeded");
}
var actual = await File.ReadAllBytesAsync(path); if (!bytes.SequenceEqual(actual)) throw new Exception("Download corrupted");
var hashes = new byte[128];
var damaged = new byte[128];
damaged[32] = 1;
if (!Core.Reuse(4 << 20, 4 << 20, hashes, damaged).SequenceEqual(new byte[] {1,0,1,1}))
    throw new Exception("Bad block plan");
if (Core.Segment(0, 48, 1, 0.5) != 2 || Core.Segment(47, 48, 1, 0.5) != 3)
    throw new Exception("Bad progress grid");
Console.WriteLine("PASS Windows protocol, dropped socket, reload, both directions, block repair and progress");

// A blocked USB read must not stall Wi-Fi. Force Wi-Fi to exhaust the remaining
// ranges before returning the USB result or simulating an unplug.
foreach (bool unplug in new[] { false, true })
{
    File.Delete(path);
    var cable = new TestCable(bytes, unplug);
    long last = 0, wired = 0;
    await restored.Copy(second, false, cable, (done, usb) =>
    {
        if (done < last || usb > done) throw new Exception("Non-monotonic progress");
        last = done;
        wired = usb;
        if (done == bytes.Length - Core.Block(bytes.Length)) cable.Release();
    }, () => Task.CompletedTask, ct);
    var assembled = await File.ReadAllBytesAsync(path);
    if (last != bytes.Length || wired != (unplug ? 0 : Core.Block(bytes.Length)) ||
        !bytes.SequenceEqual(assembled))
        throw new Exception("Hybrid reassembly failed");
}
Console.WriteLine("PASS simultaneous USB and Wi-Fi, late cable loss and range retry");

await File.WriteAllBytesAsync(Path.Combine(root, "stopByUser"), []);
bool stopped = false;
for (int attempt = 0; attempt < 40 && !stopped; attempt++)
{
    await Task.Delay(50);
    try { await second.Call("hello", ct); }
    catch (InvalidOperationException e) when (e.Message == "Android stopped sharing.") { stopped = true; }
}
if (!stopped) throw new Exception("Missing stop-sharing notice");
Console.WriteLine("PASS Android stop-sharing notice");

sealed class TestCable(byte[] data, bool unplug) : MemoryStream(data, writable: false), ICable
{
    readonly TaskCompletionSource ready = new(TaskCreationOptions.RunContinuationsAsynchronously);
    public void Release() => ready.TrySetResult();
    public Task<Stream?> Open(Item item, bool upload) => Task.FromResult<Stream?>(this);
    public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken token = default)
    {
        await ready.Task.WaitAsync(TimeSpan.FromSeconds(30), token);
        if (unplug) throw new IOException("Disconnected");
        return await base.ReadAsync(buffer, token);
    }
}
