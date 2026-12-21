using System.IO;
using System.Runtime.InteropServices;

namespace Lightspeed;

static class NativeCore
{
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


// Framework-only distributions can run without installing the native library.
static class Core
{
    static readonly bool Native = File.Exists(Path.Combine(AppContext.BaseDirectory, "transfer.dll"));
    public static long Block(long size) => Native ? NativeCore.Block(size) : Math.Clamp(size / 4, 1 << 20, 8 << 20);
    public static byte Segment(uint index, uint count, double fraction, double usb)
    {
        if (Native) return NativeCore.Segment(index, count, fraction, usb);
        int filled = (int)Math.Floor(Math.Clamp(fraction, 0, 1) * count);
        if (index >= filled) return (byte)(fraction > 0 && index == filled ? 1 : 0);
        return (byte)(index < Math.Round(filled * Math.Clamp(usb, 0, 1), MidpointRounding.AwayFromZero) ? 2 : 3);
    }
    public static byte[] Reuse(long size, long partial, byte[] source, byte[] saved)
    {
        if (Native) return NativeCore.Reuse(size, partial, source, saved);
        long block = Block(size);
        long Count(long length) => length == 0 ? 0 : (length - 1) / block + 1;
        if (size < 0 || partial < 0 || partial > size || Count(size) * 32 != source.Length ||
            Count(partial) * 32 != saved.Length) throw new InvalidDataException("Invalid block manifest.");
        var mask = new byte[source.Length / 32];
        for (int i = 0; i < mask.Length && Math.Min(size, (i + 1) * block) <= partial; ++i)
            if (source.AsSpan(i * 32, 32).SequenceEqual(saved.AsSpan(i * 32, 32))) mask[i] = 1;
        return mask;
    }
}
