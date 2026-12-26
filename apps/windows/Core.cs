using System.IO;
using System.Runtime.InteropServices;

namespace Lightspeed;

static class Core
{
    [DllImport("transfer", EntryPoint = "ls_save_job")]
    internal static extern byte SaveJob([MarshalAs(UnmanagedType.LPUTF8Str)] string path,
        byte[] json, nuint length);
    [DllImport("transfer", EntryPoint = "ls_phone_code")]
    public static extern uint PhoneCode(byte[] input, nuint length);
    [DllImport("transfer", EntryPoint = "ls_response_valid")]
    public static extern byte ResponseValid(int length);
    [DllImport("transfer", EntryPoint = "ls_phone_frame")]
    public static extern nuint Frame(
        [MarshalAs(UnmanagedType.LPUTF8Str)] string op,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string token,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string path,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string to,
        long offset, long count, [Out] byte[] output, nuint capacity);
    [DllImport("transfer", EntryPoint = "ls_block_size")]
    public static extern long Block(long size);
    [DllImport("transfer", EntryPoint = "ls_segment")]
    public static extern byte Segment(uint i, uint count, double fraction, double usbShare);
    [DllImport("transfer", EntryPoint = "ls_plan")]
    static extern int Plan(long size, long partial, byte[] source, nuint length, byte[] saved,
        nuint savedLength, [Out] byte[] mask, nuint capacity);
    public static byte[] Reuse(long size, long partial, byte[] source, byte[] saved)
    {
        byte[] mask = new byte[source.Length / 32];
        if (Plan(size, partial, source, (nuint)source.Length, saved, (nuint)saved.Length, mask,
            (nuint)mask.Length) != 0) throw new InvalidDataException("Invalid block manifest.");
        return mask;
    }
}

// The Rust scheduler serializes range claims. No native pointers refer to managed buffers.
sealed class Schedule : Microsoft.Win32.SafeHandles.SafeHandleZeroOrMinusOneIsInvalid
{
    internal enum Action : byte { Status, Claim, Complete, Retry }

    [StructLayout(LayoutKind.Sequential)]
    internal struct Progress
    {
        internal long Offset, Length, Completed, Wired, Chunks, Total;
    }

    [DllImport("transfer", EntryPoint = "ls_schedule_new")]
    static extern IntPtr Create(long size, byte hybrid, byte[] mask, nuint length);
    [DllImport("transfer", EntryPoint = "ls_schedule")]
    static extern byte Update(Schedule handle, uint lane, Action action, out Progress result);
    [DllImport("transfer", EntryPoint = "ls_schedule_free")]
    static extern void Free(IntPtr handle);

    internal Schedule(long size, bool hybrid, byte[] mask) : base(true)
    {
        SetHandle(Create(size, (byte)(hybrid ? 1 : 0), mask, (nuint)mask.Length));
        if (IsInvalid) throw new InvalidDataException("Invalid transfer layout.");
    }

    internal Progress Step(uint lane, Action action)
    {
        if (Update(this, lane, action, out var result) == 0)
            throw new InvalidOperationException("Invalid transfer state.");
        return result;
    }

    protected override bool ReleaseHandle() { Free(handle); return true; }
}

sealed class TransferDigest : Microsoft.Win32.SafeHandles.SafeHandleZeroOrMinusOneIsInvalid
{
    [DllImport("transfer", EntryPoint = "ls_hash_new")]
    static extern IntPtr Create();
    [DllImport("transfer", EntryPoint = "ls_hash_update")]
    static extern void Update(TransferDigest handle, byte[] data, nuint length);
    [DllImport("transfer", EntryPoint = "ls_hash_finish")]
    static extern void Finish(TransferDigest handle, [Out] byte[] result);
    [DllImport("transfer", EntryPoint = "ls_hash_free")]
    static extern void Free(IntPtr handle);

    internal TransferDigest() : base(true) => SetHandle(Create());
    internal void Append(byte[] data, int length)
    {
        if ((uint)length > data.Length) throw new ArgumentOutOfRangeException(nameof(length));
        Update(this, data, (nuint)length);
    }
    internal byte[] FinishBlock()
    {
        byte[] result = new byte[32];
        Finish(this, result);
        return result;
    }
    protected override bool ReleaseHandle() { Free(handle); return true; }
}

sealed class PairedChannel : Microsoft.Win32.SafeHandles.SafeHandleZeroOrMinusOneIsInvalid
{
    [DllImport("transfer", EntryPoint = "ls_tls_open")]
    static extern IntPtr Open([MarshalAs(UnmanagedType.LPUTF8Str)] string ip,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string pin, uint timeout);
    [DllImport("transfer", EntryPoint = "ls_tls_request")]
    static extern int Request(PairedChannel channel, byte[] frame, nuint size,
        byte[]? payload, nuint length, uint timeout);
    [DllImport("transfer", EntryPoint = "ls_tls_body")]
    static extern byte Read(PairedChannel channel, [Out] byte[] data, nuint count);
    [DllImport("transfer", EntryPoint = "ls_tls_cancel")]
    static extern void Cancel(PairedChannel channel);
    [DllImport("transfer", EntryPoint = "ls_tls_free")]
    static extern void Free(IntPtr channel);

    public PairedChannel(string address, string pin) : base(true)
    {
        if (pin.Length != 64 || !pin.All(char.IsAsciiHexDigit))
            throw new InvalidDataException("Invalid phone identity.");
        SetHandle(Open(address, pin, 12000));
        if (IsInvalid) throw new IOException("Cannot connect to the paired phone. Check its identity and network.");
    }

    public void Interrupt()
    {
        try { if (!IsClosed && !IsInvalid) Cancel(this); }
        catch (ObjectDisposedException) { }
    }

    protected override bool ReleaseHandle() { Free(handle); return true; }

    public byte[] Exchange(byte[] frame, int size, ReadOnlyMemory<byte>? payload,
        Memory<byte>? destination, uint timeout, CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();
        using var registration = ct.Register(Interrupt);
        byte[]? bytes = null;
        if (payload is { } input)
            bytes = MemoryMarshal.TryGetArray(input, out var segment) && segment.Offset == 0
                ? segment.Array : input.ToArray();
        int result = Request(this, frame, (nuint)size, bytes, (nuint)(payload?.Length ?? 0), timeout);
        ct.ThrowIfCancellationRequested();
        if (result == int.MinValue) throw new IOException("Phone request interrupted.");
        int count = Math.Abs(result);
        if (result >= 0 && destination is { } target && target.Length != count)
        {
            Interrupt();
            throw new InvalidDataException("Unexpected response length.");
        }
        byte[] body;
        if (result >= 0 && destination is { } output &&
            MemoryMarshal.TryGetArray((ReadOnlyMemory<byte>)output, out var buffer) && buffer.Offset == 0)
            body = buffer.Array!;
        else body = new byte[count];
        if (count != 0 && Read(this, body, (nuint)count) == 0)
        {
            ct.ThrowIfCancellationRequested();
            throw new IOException("Phone response interrupted.");
        }
        if (result < 0)
        {
            string reason = System.Text.Encoding.UTF8.GetString(body);
            throw new InvalidOperationException(reason == "STOPPED_SHARING" ? "Android stopped sharing." : reason);
        }
        if (destination is not { } dest) return body;
        if (!body.AsMemory(0, count).Equals(dest)) body.AsMemory(0, count).CopyTo(dest);
        return [];
    }
}
