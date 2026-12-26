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
    public void Dispose() => tcp.Dispose();
    static string Encode(string text) => Convert.ToBase64String(Encoding.UTF8.GetBytes(text));

    public async Task Connect(string address, string? pin, Action<string> status, CancellationToken ct)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(12));
        await tcp.ConnectAsync(IPAddress.Parse(address), 48371, timeout.Token);
        tls = new SslStream(tcp.GetStream(), false, (_, cert, _, _) =>
        {
            if (cert == null) return false;
            Pin = Convert.ToHexString(SHA256.HashData(cert.GetRawCertData()));
            return pin == null || pin == Pin;
        });
        await tls.AuthenticateAsClientAsync(new SslClientAuthenticationOptions { TargetHost = address }, timeout.Token);
        if (pin == null)
        {
            token = Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(32));
            var bytes = SHA256.HashData(Encoding.UTF8.GetBytes(Pin + token));
            var code = (BinaryPrimitives.ReadUInt32BigEndian(bytes) >> 8) % 10000;
            PairingCode = $"{code:D4}";
            status($"Approve only if your phone shows {PairingCode}");
        }
        else
        {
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
        long offset = 0, int count = 0, byte[]? data = null)
    {
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(ct);
        deadline.CancelAfter(TimeSpan.FromSeconds(op is "hash" or "blocks1" ? 1800 : 45));
        var cancel = deadline.Token;
        var header = Encoding.UTF8.GetBytes(FormattableString.Invariant(
            $"{op}\n{token}\n{Encode(path)}\n{Encode(to)}\n{offset}\n{data?.Length ?? count}"));
        var frame = new byte[header.Length + 4];
        BinaryPrimitives.WriteInt32BigEndian(frame, header.Length);
        header.CopyTo(frame, 4);
        try
        {
            await tls.WriteAsync(frame, cancel);
            if (data != null) await tls.WriteAsync(data, cancel);
            await tls.ReadExactlyAsync(frame.AsMemory(0, 4), cancel);
            int length = BinaryPrimitives.ReadInt32BigEndian(frame);
            if (length is < -65536 or > 67108864) throw new InvalidDataException("Unexpected response.");
            var body = new byte[Math.Abs(length)];
            await tls.ReadExactlyAsync(body, cancel);
            if (length < 0)
            {
                string reason = Encoding.UTF8.GetString(body);
                throw new InvalidOperationException(reason == "STOPPED_SHARING" ? "Android stopped sharing." : reason);
            }
            return body;
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        { throw new LinkLost("Phone timed out.", new TimeoutException()); }
        catch (IOException ex) when (!ct.IsCancellationRequested)
        { throw new LinkLost("Connection interrupted.", ex); }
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
