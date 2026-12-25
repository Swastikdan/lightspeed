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
var path = Path.Combine(root, "local.bin");
var measure = Environment.GetEnvironmentVariable("LIGHTSPEED_BENCH") == "1";
var bytes = RandomNumberGenerator.GetBytes(((measure ? 64 : 5) << 20) + 13);
await File.WriteAllBytesAsync(path, bytes);
var item = new Item(path, "remote.bin", bytes.Length, await Item.LocalHash(path, ct), Guid.NewGuid());
var job = new Job(pin, true, [item]);
var saved = JsonSerializer.Serialize(job);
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
var restored = JsonSerializer.Deserialize<Job>(saved)!.Files.Single();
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
