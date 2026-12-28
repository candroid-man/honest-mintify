// Makes real OneDrive-style placeholders with the Windows Cloud Files API, for the tests only.
using System; using System.IO; using System.Runtime.InteropServices;
public static class CloudFiles
{
    [StructLayout(LayoutKind.Sequential)] struct Reg { public uint Size; public IntPtr Name, Version, SyncId; public uint SyncIdLen; public IntPtr FileId; public uint FileIdLen; public Guid Provider; }
    [StructLayout(LayoutKind.Sequential)] struct Pol { public uint Size; public ushort Hyd, HydMod, Pop, PopMod; public uint InSync, HardLink, PhMgmt; }
    [StructLayout(LayoutKind.Sequential)] struct Ph { public IntPtr RelName; public long C, A, W, Ch; public uint Attr; public uint pad; public long Size; public IntPtr Id; public uint IdLen; public uint Flags; public int Result; public long Usn; }
    [DllImport("cldapi", CharSet = CharSet.Unicode)] static extern int CfRegisterSyncRoot(string p, ref Reg r, ref Pol pol, uint f);
    [DllImport("cldapi", CharSet = CharSet.Unicode)] static extern int CfUnregisterSyncRoot(string p);
    [DllImport("cldapi", CharSet = CharSet.Unicode)] static extern int CfCreatePlaceholders(string p, [In, Out] Ph[] a, uint n, uint f, out uint done);
    [DllImport("cldapi")] static extern int CfConvertToPlaceholder(IntPtr h, byte[] id, uint len, uint flags, IntPtr usn, IntPtr ov);
    static void Check(int hr) { if (hr != 0) throw new Exception("0x" + hr.ToString("X8")); }
    public static void Register(string root)
    {
        Reg r = new Reg(); r.Size = (uint)Marshal.SizeOf(typeof(Reg)); r.Name = Marshal.StringToHGlobalUni("HonestTest"); r.Version = Marshal.StringToHGlobalUni("1"); r.Provider = Guid.NewGuid();
        Pol p = new Pol(); p.Size = (uint)Marshal.SizeOf(typeof(Pol)); p.Hyd = 2; p.Pop = 3;
        Check(CfRegisterSyncRoot(root, ref r, ref p, 0));
    }
    public static void Unregister(string root) { CfUnregisterSyncRoot(root); }
    public static void OnlineOnly(string root, string name, long size)
    {
        Ph[] a = new Ph[1]; long now = DateTime.UtcNow.ToFileTimeUtc(); uint n;
        a[0].RelName = Marshal.StringToHGlobalUni(name); a[0].C = a[0].A = a[0].W = a[0].Ch = now; a[0].Attr = 0x80; a[0].Size = size;
        a[0].Id = Marshal.StringToHGlobalUni("x"); a[0].IdLen = 4; a[0].Flags = 2;
        Check(CfCreatePlaceholders(root, a, 1, 0, out n)); Check(a[0].Result);
    }
    [DllImport("kernel32", CharSet = CharSet.Unicode)] static extern IntPtr CreateFileW(string p, uint a, uint s, IntPtr sec, uint d, uint f, IntPtr t);
    [DllImport("kernel32")] static extern bool CloseHandle(IntPtr h);
    public static void Folder(string dir)
    {
        IntPtr h = CreateFileW(dir, 0xC0000000, 7, IntPtr.Zero, 3, 0x02000000, IntPtr.Zero);
        try { Check(CfConvertToPlaceholder(h, new byte[] { 2 }, 1, 1, IntPtr.Zero, IntPtr.Zero)); } finally { CloseHandle(h); }
    }
    public static void KeptLocal(string file)
    {
        using (FileStream f = new FileStream(file, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
            Check(CfConvertToPlaceholder(f.SafeFileHandle.DangerousGetHandle(), new byte[] { 1 }, 1, 1, IntPtr.Zero, IntPtr.Zero));
    }
}
