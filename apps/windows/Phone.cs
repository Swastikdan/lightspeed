using System.Buffers.Binary;
using System.IO;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
namespace Lightspeed;

sealed class LinkLost(string message, Exception cause) : IOException(message, cause);

record Entry(string Name, bool Directory, long Size)
{
    public override string ToString() => Directory ? $"📁  {Name}" : $"{Name}   ·   {Size:N0} bytes";
}

sealed class Phone(Func<string,string> retrieve, Action<string,string> save) : IDisposable
{
    readonly TcpClient tcp = new();
    SslStream tls = null!;
    string token = "";
    public string Pin { get; private set; } = "";
    public string Marker { get; private set; } = "";
    public string PairingCode { get; private set; } = "";
    public bool Trusted { get; private set; }
    PairedChannel? paired;
    int disposed;
    public void Dispose()
    {
        Interlocked.Exchange(ref disposed, 1);
        paired?.Interrupt();
        paired?.Dispose();
        tcp.Dispose();
    }
    // One request at a time per TLS connection, including its response.
    readonly SemaphoreSlim requests = new(1, 1);
    readonly byte[] frame = new byte[96 * 1024 + 4];

    public async Task Connect(string address, string? pin, Action<string> status, CancellationToken ct)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(12));
        if (pin == null)
        {
            // First-use pairing still requires the native confirmation flow.
            await tcp.ConnectAsync(IPAddress.Parse(address), 48371, timeout.Token);
            tls = new SslStream(tcp.GetStream(), false, (_, cert, _, _) =>
            {
                if (cert == null) return false;
                Pin = Convert.ToHexString(SHA256.HashData(cert.GetRawCertData()));
                return true;
            });
            await tls.AuthenticateAsClientAsync(new SslClientAuthenticationOptions { TargetHost = address }, timeout.Token);
            token = Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(32));
            var bytes = Encoding.UTF8.GetBytes(Pin + token);
            var code = Core.PhoneCode(bytes, (nuint)bytes.Length);
            PairingCode = $"{code:D4}";
            status($"Approve only if your phone shows {PairingCode}");
        }
        else
        {
            paired = await Task.Run(() => new PairedChannel(IPAddress.Parse(address).ToString(), pin), timeout.Token);
            if (Volatile.Read(ref disposed) != 0 || timeout.IsCancellationRequested)
            {
                paired.Dispose();
                timeout.Token.ThrowIfCancellationRequested();
                throw new ObjectDisposedException(nameof(Phone));
            }
            Pin = pin;
            token = retrieve(Pin);
        }
        var fields = Encoding.UTF8.GetString(await Call(pin == null ? "pair" : "resume", ct,
            to: pin == null ? "host:" + Environment.MachineName : "")).Split('\n');
        if (fields.Length != 3 || !fields[1].StartsWith("Lightspeed-Link-") || !Safe(fields[1]))
            throw new InvalidDataException("Invalid phone response.");
        Trusted = fields[2] == "trusted";
        Marker = fields[1];
        if (pin != null && !Trusted) throw new InvalidOperationException("Pair again on your phone.");
        if (Trusted && pin == null) save(Pin, token);
        status($"Connected to {fields[0]}");
    }

    public async Task<byte[]> Call(string op, CancellationToken ct, string path = "", string to = "",
        long offset = 0, int count = 0, ReadOnlyMemory<byte>? data = null, Memory<byte>? destination = null)
    {
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(ct);
        var cancel = deadline.Token;
        if (op.Contains('\0') || token.Contains('\0') || path.Contains('\0') || to.Contains('\0'))
            throw new InvalidDataException("Invalid request.");
        await requests.WaitAsync(ct);
        try
        {
            var size = (int)Core.Frame(op, token, path, to, offset, data?.Length ?? count,
                frame, (nuint)frame.Length);
            if (size == 0) throw new InvalidDataException("Invalid request header.");
            uint milliseconds = op is "hash" or "blocks1" ? 1800000u : 45000u;
            deadline.CancelAfter(TimeSpan.FromMilliseconds(milliseconds));
            if (paired is { } channel)
                return await Task.Run(() => channel.Exchange(frame, size, data, destination, milliseconds, cancel), cancel);
            await tls.WriteAsync(frame.AsMemory(0, size), cancel);
            if (data is { } payload) await tls.WriteAsync(payload, cancel);
            await tls.ReadExactlyAsync(frame.AsMemory(0, 4), cancel);
            int length = BinaryPrimitives.ReadInt32BigEndian(frame);
            if (Core.ResponseValid(length) == 0 ||
                (length >= 0 && destination is { } target && target.Length != length))
            {
                Dispose();
                throw new InvalidDataException("Unexpected response length.");
            }
            if (length >= 0 && destination is { } buffer)
            {
                await tls.ReadExactlyAsync(buffer, cancel);
                return [];
            }
            var body = new byte[Math.Abs(length)];
            await tls.ReadExactlyAsync(body, cancel);
            if (length < 0)
            {
                string reason = Encoding.UTF8.GetString(body);
                throw new InvalidOperationException(reason == "STOPPED_SHARING" ? "Android stopped sharing." : reason);
            }
            return body;
        }
        catch (OperationCanceledException)
        {
            // A cancelled frame may leave unread bytes on the stream.
            Dispose();
            if (ct.IsCancellationRequested) throw;
            throw new LinkLost("Phone timed out.", new TimeoutException());
        }
        catch (IOException ex) when (!ct.IsCancellationRequested)
        { throw new LinkLost("Connection interrupted.", ex); }
        finally { requests.Release(); }
    }

    public static bool Safe(string name) => name.Length > 0 && name.TrimEnd(' ', '.') == name
        && name.IndexOfAny(Path.GetInvalidFileNameChars()) < 0
        && !System.Text.RegularExpressions.Regex.IsMatch(name, @"^(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(\.|$)",
            System.Text.RegularExpressions.RegexOptions.IgnoreCase);

    public async Task<Entry[]> List(string folder, CancellationToken ct)
    {
        var body = await Call("list", ct, folder);
        return Encoding.UTF8.GetString(body).Split('\n', StringSplitOptions.RemoveEmptyEntries)
            .Select(row => row.Split(' ')).Select(fields => new Entry(
                Encoding.UTF8.GetString(Convert.FromBase64String(fields[2])), fields[0] == "d", long.Parse(fields[1])))
            .Where(e => Safe(e.Name)).OrderByDescending(e => e.Directory).ThenBy(e => e.Name).ToArray();
    }

}
