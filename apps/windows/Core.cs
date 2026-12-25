using System.IO;
using System.Runtime.InteropServices;

namespace Lightspeed;

static class Core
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
