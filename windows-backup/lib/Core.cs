// Engine behind Backup.ps1 and Restore-Windows.ps1.
// Must stay C# 5: Windows PowerShell 5.1 compiles this with the old .NET Framework compiler.
//
// The rule the whole tool hangs on: the scan builds its own list of every file that has to
// survive, and verification works from that list, not from what robocopy says it did.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace HonestBackup
{
    internal static class Native
    {
        [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern IntPtr FindFirstFileExW(string path, int level, IntPtr data, int op, IntPtr filter, int flags);
        [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool FindNextFileW(IntPtr h, IntPtr data);
        [DllImport("kernel32")] public static extern bool FindClose(IntPtr h);
        [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern IntPtr CreateFileW(string path, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
        [DllImport("kernel32", SetLastError = true)]
        public static extern bool ReadFile(IntPtr h, IntPtr buf, int n, out int read, IntPtr ov);
        [DllImport("kernel32", SetLastError = true)]
        public static extern bool WriteFile(IntPtr h, IntPtr buf, int n, out int written, IntPtr ov);
        [DllImport("kernel32", SetLastError = true)] public static extern bool FlushFileBuffers(IntPtr h);
        [DllImport("kernel32", SetLastError = true)] public static extern bool CloseHandle(IntPtr h);
        [DllImport("kernel32", SetLastError = true)]
        public static extern bool GetFileTime(IntPtr h, out long c, out long a, out long w);
        [DllImport("kernel32", SetLastError = true)]
        public static extern bool SetFileTime(IntPtr h, ref long c, ref long a, ref long w);
        [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern uint GetFileAttributesW(string path);
        [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool SetFileAttributesW(string path, uint attr);
        [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool DeleteFileW(string path);
        [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool CreateDirectoryW(string path, IntPtr sec);
        [DllImport("kernel32", SetLastError = true)]
        public static extern IntPtr VirtualAlloc(IntPtr a, IntPtr size, uint type, uint prot);
        [DllImport("kernel32")] public static extern bool VirtualFree(IntPtr a, IntPtr size, uint type);
        [DllImport("kernel32")] public static extern uint SetThreadExecutionState(uint f);
        [DllImport("kernel32")] public static extern IntPtr GetStdHandle(int n);
        [DllImport("kernel32")] public static extern bool GetConsoleMode(IntPtr h, out uint m);
        [DllImport("kernel32")] public static extern bool SetConsoleMode(IntPtr h, uint m);
        [StructLayout(LayoutKind.Sequential)]
        public struct IoCounters { public ulong ROps, WOps, OOps, RBytes, WBytes, OBytes; }
        [DllImport("kernel32")] public static extern bool GetProcessIoCounters(IntPtr h, out IoCounters c);
        [DllImport("kernel32")] public static extern IntPtr GetCurrentProcess();
        [DllImport("ntdll")] public static extern sbyte RtlSetProcessPlaceholderCompatibilityMode(sbyte m);
        [DllImport("advapi32", SetLastError = true)]
        public static extern bool OpenProcessToken(IntPtr p, uint access, out IntPtr t);
        [DllImport("advapi32", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool LookupPrivilegeValueW(string sys, string name, out long luid);
        [StructLayout(LayoutKind.Sequential, Pack = 4)]
        public struct TokPriv { public int Count; public long Luid; public int Attr; }
        [DllImport("advapi32", SetLastError = true)]
        public static extern bool AdjustTokenPrivileges(IntPtr t, bool dis, ref TokPriv n, int len, IntPtr prev, IntPtr ret);
    }

    public class Entry
    {
        public string Rel;      // "C\Users\bob\Documents\a.txt" - where it is on the PC
        public Source Src;
        public long Size;
        public string Hash;     // SHA-256, set once source and copy agree
        public string Error;
        public Extra Extra;     // null for what is always saved
        public bool Vanished;   // deleted by Windows or an app while the backup was running
        public string Dest { get { return Src.Map(Rel.Substring(Src.Name.Length + 1)); } }    // where it goes on the backup
        internal string A, B, ErrA, ErrB;
        internal bool GoneA;
    }

    public class Skip
    {
        public string Path, Reason; public long Size; internal Extra Extra;
        public Skip(string p, string r, long s) { Path = p; Reason = r; Size = s; }
    }

    public class Source
    {
        public string Name;     // the drive letter, also its folder name under Other files\
        public string Live;     // "C:\"
        public string Snap;     // same folder inside the shadow copy, or null
        public bool System;     // the Windows drive, where only the main folders are saved unless asked
        public string RoboRoot; // what robocopy reads from (snapshot link, or Live)
        internal string LiveLong { get { return Util.Long(Live); } }

        // A person's folder goes straight into Files\ (Files\Desktop, Files\Documents), or Files\name when there are several people.
        // Their app settings and everything from elsewhere go to Other files\, under the path they had.
        List<string[]> homes = new List<string[]>();
        public void AddHome(string from, string to) { Add(from, to, "AppData\\"); }
        // Desktop, Documents and so on that were moved, such as into OneDrive, still go to Files\Desktop. The deepest folder wins.
        public void AddFolder(string from, string to) { Add(from, to, null); }
        void Add(string from, string to, string except)
        {
            homes.Add(new string[] { from, to, except });
            homes.Sort(delegate(string[] a, string[] b) { return b[0].Length.CompareTo(a[0].Length); });
        }
        public string Map(string rel)
        {
            foreach (string[] h in homes)
            {
                if (string.Equals(rel, h[0], StringComparison.OrdinalIgnoreCase)) return h[1];
                if (!rel.StartsWith(h[0] + "\\", StringComparison.OrdinalIgnoreCase)) continue;
                string below = rel.Substring(h[0].Length + 1);
                if (h[2] == null || !(below + "\\").StartsWith(h[2], StringComparison.OrdinalIgnoreCase)) return h[1] + "\\" + below;
            }
            return "Other files\\" + Name + (rel == "" ? "" : "\\" + rel);
        }
    }

    // Live: synced cloud files that are fully on this PC. They are read from the running drive and
    // without backup mode, which would try to copy the cloud marker instead of just the contents.
    // A folder outside the main ones. It is measured and shown, and only saved when someone asks for it.
    public class Extra { public string Path; public long Bytes, Count, Folders, Unread; public bool Keep;
        public bool Media;      // Pictures, Music or Videos: Keep turns off when there is no media in it
        internal bool Any;      // every file counts: an old Desktop that was moved, dropped only when empty
        public string Sample;   // one of the files in it
    }

    public class Job { public Source Src; public Extra Extra; public string Rel; public bool Recurse, Live; public List<string> Names; }

    public static class Util
    {
        public static string Long(string p)
        {
            if (p.StartsWith(@"\\?\")) return p;
            if (p.StartsWith(@"\\")) return @"\\?\UNC\" + p.Substring(2);
            return @"\\?\" + p;
        }

        public static string Err(int code) { return new System.ComponentModel.Win32Exception(code).Message + " (" + code + ")"; }

        // Backup privilege lets an administrator read folders the customer locked down.
        public static bool EnablePrivilege(string name)
        {
            IntPtr t; long luid;
            if (!Native.OpenProcessToken(Native.GetCurrentProcess(), 0x28, out t)) return false;
            try
            {
                if (!Native.LookupPrivilegeValueW(null, name, out luid)) return false;
                Native.TokPriv p = new Native.TokPriv(); p.Count = 1; p.Luid = luid; p.Attr = 2;
                return Native.AdjustTokenPrivileges(t, false, ref p, 0, IntPtr.Zero, IntPtr.Zero) && Marshal.GetLastWin32Error() == 0;
            }
            finally { Native.CloseHandle(t); }
        }

        // Ask Windows to show us cloud placeholders as they really are instead of disguising them.
        public static void ExposePlaceholders()
        {
            try { Native.RtlSetProcessPlaceholderCompatibilityMode(2); } catch (EntryPointNotFoundException) { }
        }

        // A stray click in a console window freezes the program until a key is pressed. Turn that off.
        public static void DisableQuickEdit()
        {
            IntPtr h = Native.GetStdHandle(-10); uint m;
            if (Native.GetConsoleMode(h, out m)) Native.SetConsoleMode(h, (m & ~0x40u) | 0x80u);
        }

        internal static void MakeDirs(string longPath)
        {
            if (Native.GetFileAttributesW(longPath) != 0xFFFFFFFF) return;
            int i = longPath.LastIndexOf('\\');
            if (i > 6) MakeDirs(longPath.Substring(0, i));
            if (!Native.CreateDirectoryW(longPath, IntPtr.Zero))
            {
                int e = Marshal.GetLastWin32Error();
                if (e != 183) throw new IOException("Cannot create folder: " + Err(e));
            }
        }

        static IntPtr Open(string path, uint access, uint disp, uint flags, out int err)
        {
            IntPtr h = Native.CreateFileW(path, access, 7, IntPtr.Zero, disp, flags, IntPtr.Zero);
            err = h == new IntPtr(-1) ? Marshal.GetLastWin32Error() : 0;
            return h;
        }

        const int Chunk = 1 << 20;
        // BACKUP_SEMANTICS | OPEN_NO_RECALL | SEQUENTIAL_SCAN
        const uint ReadFlags = 0x02000000 | 0x00100000 | 0x08000000;

        static HashAlgorithm NewSha()
        {
            // The CNG version uses the CPU's SHA instructions; the .NET Framework default does not.
            Type t = Type.GetType("System.Security.Cryptography.SHA256Cng, System.Core, Version=4.0.0.0, Culture=neutral, PublicKeyToken=b77a5c561934e089");
            if (t != null) { try { return (HashAlgorithm)Activator.CreateInstance(t); } catch { } }
            return SHA256.Create();
        }

        // Returns the hash, or null with err set. fromDisk bypasses the Windows file cache so we
        // check what is really on the drive and not a copy still sitting in memory.
        public static string Hash(string longPath, bool fromDisk, Action<int> onBytes, out int err)
        {
            IntPtr h = Open(longPath, 0x80000000, 3, fromDisk ? ReadFlags | 0x20000000 : ReadFlags, out err);
            if (err == 87 && fromDisk) return Hash(longPath, false, onBytes, out err);
            if (err != 0) return null;
            IntPtr buf = Native.VirtualAlloc(IntPtr.Zero, new IntPtr(Chunk), 0x3000, 4);
            byte[] m = new byte[Chunk];
            try
            {
                using (HashAlgorithm sha = NewSha())
                {
                    while (true)
                    {
                        int n;
                        if (!Native.ReadFile(h, buf, Chunk, out n, IntPtr.Zero))
                        {
                            err = Marshal.GetLastWin32Error();
                            if (err == 38) { err = 0; break; }
                            return null;
                        }
                        if (n == 0) break;
                        Marshal.Copy(buf, m, 0, n);
                        sha.TransformBlock(m, 0, n, null, 0);
                        if (onBytes != null) onBytes(n);
                        if (fromDisk && n < Chunk) break; // short unbuffered read = end of file
                    }
                    sha.TransformFinalBlock(m, 0, 0);
                    return BitConverter.ToString(sha.Hash).Replace("-", "").ToLowerInvariant();
                }
            }
            finally { Native.VirtualFree(buf, IntPtr.Zero, 0x8000); Native.CloseHandle(h); }
        }

        // Plain copy for whatever robocopy could not or must not handle. Written as a new,
        // unencrypted file, so EFS files stay readable after the old Windows is gone.
        public static string Copy(string from, string to)
        {
            int err;
            IntPtr r = Open(from, 0x80000000, 3, ReadFlags, out err);
            if (err != 0) return "read: " + Err(err);
            IntPtr w = new IntPtr(-1), buf = IntPtr.Zero;
            try
            {
                MakeDirs(to.Substring(0, to.LastIndexOf('\\')));
                uint a = Native.GetFileAttributesW(to);
                if (a != 0xFFFFFFFF) { Native.SetFileAttributesW(to, 0x80); Native.DeleteFileW(to); }
                w = Open(to, 0xC0000000, 2, 0x80, out err);
                if (err != 0) return "write: " + Err(err);
                buf = Native.VirtualAlloc(IntPtr.Zero, new IntPtr(Chunk), 0x3000, 4);
                while (true)
                {
                    int n, k;
                    if (!Native.ReadFile(r, buf, Chunk, out n, IntPtr.Zero)) return "read: " + Err(Marshal.GetLastWin32Error());
                    if (n == 0) break;
                    if (!Native.WriteFile(w, buf, n, out k, IntPtr.Zero) || k != n) return "write: " + Err(Marshal.GetLastWin32Error());
                }
                long c, ac, wr;
                if (Native.GetFileTime(r, out c, out ac, out wr)) Native.SetFileTime(w, ref c, ref ac, ref wr);
                if (!Native.FlushFileBuffers(w)) return "write: " + Err(Marshal.GetLastWin32Error());
                return null;
            }
            catch (IOException e) { return e.Message; }
            finally
            {
                if (buf != IntPtr.Zero) Native.VirtualFree(buf, IntPtr.Zero, 0x8000);
                if (w != new IntPtr(-1)) Native.CloseHandle(w);
                Native.CloseHandle(r);
            }
        }

        [StructLayout(LayoutKind.Sequential)]
        struct AttrData { public uint Attr; public uint C1, C2, A1, A2, W1, W2, SizeHigh, SizeLow; }
        [DllImport("kernel32", CharSet = CharSet.Unicode)]
        static extern bool GetFileAttributesExW(string p, int level, out AttrData d);

        // Space already used by an interrupted run, so resuming does not ask for it twice.
        public static long AlreadyCopied(List<Entry> files, string destFiles, long cluster)
        {
            long sum = 0; AttrData d;
            foreach (Entry e in files)
                if (GetFileAttributesExW(Long(destFiles + "\\" + e.Dest), 0, out d) && (((long)d.SizeHigh << 32) | d.SizeLow) == e.Size)
                    sum += (e.Size + cluster - 1) / cluster * cluster;
            return sum;
        }

        // sha256sum format, so Linux can check the backup with: sha256sum -c SHA256SUMS.txt
        public static void WriteSums(List<Entry> files, string path)
        {
            using (StreamWriter w = new StreamWriter(path, false, new UTF8Encoding(false)))
            {
                w.NewLine = "\n";
                foreach (Entry e in files) if (e.Hash != null) w.WriteLine(e.Hash + " *" + e.Dest.Replace('\\', '/'));
            }
        }

        // Hidden and system files show up on the backup, so nothing seems to be missing from it. The PC is not touched.
        public static void Unhide(string longPath)
        {
            IntPtr d = Marshal.AllocHGlobal(600); List<string> subs = new List<string>();
            try
            {
                IntPtr h = Native.FindFirstFileExW(longPath + "\\*", 1, d, 0, IntPtr.Zero, 2);
                if (h == new IntPtr(-1)) return;
                try
                {
                    do
                    {
                        string name = Marshal.PtrToStringUni(new IntPtr(d.ToInt64() + 44)); uint attr = (uint)Marshal.ReadInt32(d, 0);
                        if (name == "." || name == "..") continue;
                        uint plain = attr & 0x21;     // read-only and archive stay
                        if ((attr & 6) != 0) Native.SetFileAttributesW(longPath + "\\" + name, plain == 0 ? 0x80 : plain);
                        if ((attr & 0x410) == 0x10) subs.Add(name);
                    } while (Native.FindNextFileW(h, d));
                }
                finally { Native.FindClose(h); }
            }
            finally { Marshal.FreeHGlobal(d); }
            foreach (string s in subs) Unhide(longPath + "\\" + s);
        }

        // Two files must never end up as one. Returns the first clash, or null.
        public static string Clash(List<Entry> files)
        {
            HashSet<string> seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (Entry e in files) if (!seen.Add(e.Dest)) return e.Rel;
            return null;
        }

        // Biggest folders, for when the backup will not fit.
        public static List<KeyValuePair<string, long>> Largest(List<Entry> files, int depth, int top)
        {
            Dictionary<string, long> t = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
            foreach (Entry e in files)
            {
                string[] p = e.Rel.Split('\\'); int n = Math.Min(depth, p.Length - 1);
                string k = string.Join("\\", p, 0, n); long v; t.TryGetValue(k, out v); t[k] = v + e.Size;
            }
            List<KeyValuePair<string, long>> l = new List<KeyValuePair<string, long>>(t);
            l.Sort(delegate(KeyValuePair<string, long> a, KeyValuePair<string, long> b) { return b.Value.CompareTo(a.Value); });
            if (l.Count > top) l.RemoveRange(top, l.Count - top);
            return l;
        }

        // An EFS file or a cloud placeholder on the backup would be useless after the wipe,
        // even if its contents match today.
        public static bool IsTied(string p)
        {
            uint a = Native.GetFileAttributesW(Long(p));
            return a != 0xFFFFFFFF && (a & (0x4000 | 0x400)) != 0;
        }
    }

    // Base for long-running work: runs on its own thread while PowerShell draws the progress line.
    public abstract class Worker
    {
        Thread thread;
        public volatile string Current = "";
        public volatile string Fatal;
        protected volatile bool Stopping;
        protected virtual void OnCancel() { }
        // For Ctrl+C: the window can stay open after it, so the work has to be told to stop.
        public void Cancel() { Stopping = true; OnCancel(); if (thread != null) thread.Join(5000); }
        public bool Running { get { return thread != null && thread.IsAlive; } }
        public void Start()
        {
            thread = new Thread(delegate() { try { Run(); } catch (IOException e) { Fatal = e.Message; } catch (Exception e) { Fatal = e.ToString(); } }, 64 << 20);
            thread.IsBackground = true;
            thread.Start();
        }
        protected abstract void Run();
    }

    public class Scanner : Worker
    {
        public List<Source> Sources = new List<Source>();
        public List<Entry> Files = new List<Entry>();
        public List<Job> Jobs = new List<Job>();
        public List<Skip> CloudOnly = new List<Skip>();
        public List<Skip> Skipped = new List<Skip>();   // left out on purpose
        public List<Skip> Links = new List<Skip>();     // shortcuts to other folders, made by hand
        public List<Skip> Problems = new List<Skip>();  // could not be read: blocks "safe to wipe"
        public List<Extra> Extras = new List<Extra>();
        public long Bytes, LargestFile, Count, Folders;

        // Room this takes on a drive: every file fills whole clusters, and a big exFAT drive has big ones.
        public long Needed(long cluster)
        {
            long sum = Folders * cluster;
            foreach (Entry e in Files) sum += (e.Size + cluster - 1) / cluster * cluster;
            return sum;
        }

        void Recount()
        {
            Bytes = LargestFile = 0; Count = Files.Count;
            foreach (Entry e in Files) { Bytes += e.Size; if (e.Size > LargestFile) LargestFile = e.Size; }
        }

        static string Parent(string p) { int i = p.LastIndexOf('\\'); return i < 0 ? "" : p.Substring(0, i); }
        static bool Covers(Job j, Entry e, string dir)
        {
            if (j.Src != e.Src) return false;
            if (string.Equals(j.Rel, dir, StringComparison.OrdinalIgnoreCase)) return true;
            return j.Recurse && (j.Rel == "" || dir.StartsWith(j.Rel + "\\", StringComparison.OrdinalIgnoreCase));
        }

        // Takes files out of the backup, and splits the robocopy jobs that would have copied them.
        public void Remove(List<Dup> dups)
        {
            HashSet<Entry> gone = new HashSet<Entry>(); foreach (Dup d in dups) gone.Add(d.Copy);
            Files.RemoveAll(delegate(Entry e) { return gone.Contains(e); });
            List<Job> todo = new List<Job>();
            foreach (Job j in Jobs)
            {
                // every folder between the job's top and a dropped file has to be copied by name
                HashSet<string> named = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (Entry e in gone)
                {
                    string dir = Parent(e.Rel.Substring(e.Src.Name.Length + 1)); if (!Covers(j, e, dir)) continue;
                    while (named.Add(dir) && !string.Equals(dir, j.Rel, StringComparison.OrdinalIgnoreCase)) dir = Parent(dir);
                }
                if (named.Count == 0) { todo.Add(j); continue; }
                Dictionary<string, List<string>> names = new Dictionary<string, List<string>>(StringComparer.OrdinalIgnoreCase);
                HashSet<string> whole = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (Entry e in Files)
                {
                    string p = e.Rel.Substring(e.Src.Name.Length + 1), dir = Parent(p); if (!Covers(j, e, dir)) continue;
                    if (named.Contains(dir))
                    {
                        List<string> l; if (!names.TryGetValue(dir, out l)) names[dir] = l = new List<string>();
                        l.Add(p.Substring(dir == "" ? 0 : dir.Length + 1)); continue;
                    }
                    while (!named.Contains(Parent(dir))) dir = Parent(dir);
                    whole.Add(dir);
                }
                foreach (KeyValuePair<string, List<string>> n in names) { Job k = Like(j, n.Key); k.Names = n.Value; todo.Add(k); }
                foreach (string w in whole) { Job k = Like(j, w); k.Recurse = true; todo.Add(k); }
            }
            Jobs = todo; Recount();
        }
        static Job Like(Job j, string rel) { Job k = new Job(); k.Src = j.Src; k.Extra = j.Extra; k.Live = j.Live; k.Rel = rel; return k; }

        // Drops every extra that was not marked Keep. Each one has its own robocopy jobs, so nothing else is touched.
        public void DropExtras()
        {
            Files.RemoveAll(delegate(Entry e) { return Out(e.Extra); }); Jobs.RemoveAll(delegate(Job j) { return Out(j.Extra); });
            foreach (List<Skip> l in new List<Skip>[] { CloudOnly, Skipped, Links, Problems }) l.RemoveAll(delegate(Skip k) { return Out(k.Extra); });
            Recount();
            foreach (Extra x in Extras) if (!x.Keep) { Folders -= x.Folders; if (x.Count + x.Unread > 0) Skipped.Add(new Skip(x.Path, x.Media ? "no pictures, music or videos in it" : "not a main folder, and not added", x.Bytes)); }
        }
        // Quick copy: extras are not even measured, except on the way to a main folder that was moved into one.
        public bool MainOnly;
        string[] mainPaths = new string[0];
        bool OnTheWay(string r) { foreach (string m in mainPaths) if (m.StartsWith(r + "\\", StringComparison.OrdinalIgnoreCase)) return true; return false; }

        static bool Out(Extra x) { return x != null && !x.Keep; }

        // On the Windows drive a folder matching extra stands apart, unless main brings it back. games applies to every drive.
        public void SetMain(string[] main, string[] extra, string[] games)
        {
            mainPaths = main;
            foreach (string m in main) mainDirs.Add(Rule(m));
            foreach (string m in extra) extraDirs.Add(Rule(m));
            foreach (string m in games) gameDirs.Add(Rule(m));
        }
        // Folders that are only worth saving when there is media in them.
        public void SetMedia(string[] dirs, string[] exts) { foreach (string m in dirs) mediaDirs.Add(Rule(m)); foreach (string e in exts) mediaExt.Add(e); }
        public void SetOld(string[] dirs) { foreach (string m in dirs) oldDirs.Add(Rule(m)); }
        List<Regex> oldDirs = new List<Regex>();
        List<Regex> mediaDirs = new List<Regex>(); HashSet<string> mediaExt = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        List<Regex> mainDirs = new List<Regex>(), extraDirs = new List<Regex>(), gameDirs = new List<Regex>();

        List<Regex> skipDirs = new List<Regex>(), dataOnly = new List<Regex>(), keepDirs = new List<Regex>(), skipFiles = new List<Regex>();
        HashSet<string> dataExt = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        string avoid;

        static Regex Rule(string p)
        {
            return new Regex("^" + Regex.Escape(p).Replace("\\*", "[^\\\\]*") + "$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
        }
        static bool Hit(List<Regex> l, string rel) { foreach (Regex r in l) if (r.IsMatch(rel)) return true; return false; }

        // Rules are paths below the drive root; * matches within one folder name.
        public void SetRules(string[] skip, string[] data, string[] keep, string[] files, string[] exts, string avoidPath)
        {
            foreach (string s in skip) skipDirs.Add(Rule(s));
            foreach (string s in data) dataOnly.Add(Rule(s));
            foreach (string s in keep) keepDirs.Add(Rule(s));
            foreach (string s in files) skipFiles.Add(Rule(s));
            foreach (string s in exts) dataExt.Add(s);
            avoid = avoidPath == null ? null : avoidPath.TrimEnd('\\');
        }

        // Online-only: the contents live in the cloud and reading them would trigger a download.
        // An old "offline" flag with no cloud provider behind it is an ordinary local file.
        public static bool IsCloudOnly(uint attr, uint tag)
        {
            if ((attr & (0x00400000 | 0x00040000)) != 0) return true;
            bool cloudTag = (attr & 0x400) != 0 && (tag & 0xFFFF0FFF) == 0x9000001A;
            return cloudTag && (attr & 0x1000) != 0;
        }

        protected override void Run()
        {
            foreach (Source s in Sources)
            {
                if (Stopping) return;
                List<Job> jobs = new List<Job>();
                Side side;
                if (Walk(s, "", false, null, jobs, out side)) { Job j = new Job(); j.Src = s; j.Rel = ""; j.Recurse = true; j.Live = side == Side.Live; Jobs.Add(j); }
                else Jobs.AddRange(jobs);
            }
        }

        enum Side { Either, Snap, Live }

        // Returns true when the whole folder can be handed to one recursive robocopy.
        bool Walk(Source s, string rel, bool onlyData, Extra x, List<Job> jobs, out Side side)
        {
            side = Side.Either;
            if (Stopping) return false;
            string shown = s.Live + rel;
            Current = shown;
            string dir = s.LiveLong + (rel == "" ? "" : rel + "\\");
            // WIN32_FIND_DATAW read by offset: attributes 0, size 28/32, reparse tag 36, name 44.
            IntPtr d = Marshal.AllocHGlobal(600);
            List<string> names = new List<string>(), subs = new List<string>();
            HashSet<string> seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            bool clean = !onlyData;
            try
            {
                IntPtr h = Native.FindFirstFileExW(dir + "*", 1, d, 0, IntPtr.Zero, 2);
                if (h == new IntPtr(-1))
                {
                    int e = Marshal.GetLastWin32Error();
                    if (e == 2) return clean;              // empty drive root
                    if (e == 3) return false;              // folder removed while we were scanning
                    Add(Problems, x, shown, "folder could not be opened: " + Util.Err(e), 0); if (x != null) x.Unread++;
                    return false;
                }
                try
                {
                    do
                    {
                        string name = Marshal.PtrToStringUni(new IntPtr(d.ToInt64() + 44));
                        if (name == "." || name == "..") continue;
                        uint attr = (uint)Marshal.ReadInt32(d, 0);
                        uint tag = (attr & 0x400) != 0 ? (uint)Marshal.ReadInt32(d, 36) : 0;
                        long size = ((long)(uint)Marshal.ReadInt32(d, 28) << 32) | (uint)Marshal.ReadInt32(d, 32);
                        string r = rel == "" ? name : rel + "\\" + name;
                        bool isDir = (attr & 0x10) != 0;
                        bool link = tag == 0xA0000003 || tag == 0xA000000C;

                        if (link)
                        {
                            clean = false;
                            if (x != null && x.Media && (attr & 6) != 6) x.Keep = true;   // the media may be behind this link
                            // Windows' own compatibility links are hidden + system; people's are not.
                            if ((attr & 6) != 6 && !onlyData && !(isDir && Hit(skipDirs, r)))
                                Add(Links, x, s.Live + r, "link to another location; contents not followed", 0);
                            continue;
                        }
                        if (isDir) { subs.Add(name); if (!seen.Add(name)) Dup(s, r, x); continue; }
                        if (tag == 0x8000001B) { clean = false; continue; } // app launch alias, no data
                        if (string.Equals(name, "desktop.ini", StringComparison.OrdinalIgnoreCase) || string.Equals(name, "thumbs.db", StringComparison.OrdinalIgnoreCase)) continue; // folder icons; robocopy /XF skips them too
                        if (x != null && x.Media) { if (x.Any || mediaExt.Contains(Path.GetExtension(name))) x.Keep = true; else if (x.Sample == null) x.Sample = name; }
                        if (Hit(skipFiles, r)) { clean = false; Add(Skipped, x, s.Live + r, "Windows system file", size); continue; }
                        if (onlyData && !dataExt.Contains(Path.GetExtension(name))) continue;
                        if (IsCloudOnly(attr, tag))
                        {
                            if (x != null && x.Media) x.Keep = true;
                            Add(CloudOnly, x, s.Live + r, "online-only", size);
                            if ((attr & 0x1000) == 0) clean = false; // robocopy /XA:O would not catch it
                            continue;
                        }
                        if (!seen.Add(name)) Dup(s, r, x);
                        names.Add(name);
                        if ((tag & 0xFFFF0FFF) == 0x9000001A) side = Side.Live;
                        else if (side == Side.Either) side = Side.Snap;
                        Entry en = new Entry(); en.Src = s; en.Size = size; en.Rel = s.Name + "\\" + r; en.Extra = x;
                        Files.Add(en);
                        Count++; Bytes += size; if (x != null) { x.Count++; x.Bytes += size; }
                        if (size > LargestFile) LargestFile = size;
                    } while (Native.FindNextFileW(h, d));
                    int e2 = Marshal.GetLastWin32Error();
                    if (e2 != 18) { Add(Problems, x, shown, "folder listing stopped early: " + Util.Err(e2), 0); if (x != null) x.Unread++; clean = false; }
                }
                finally { Native.FindClose(h); }
            }
            finally { Marshal.FreeHGlobal(d); }

            Folders++; if (x != null) x.Folders++;
            bool ownClean = clean, live = side == Side.Live;
            List<Job> below = new List<Job>();
            foreach (string sub in subs)
            {
                string r = rel == "" ? sub : rel + "\\" + sub;
                bool keep = Hit(keepDirs, r);
                if (!keep && Hit(skipDirs, r)) { clean = false; Add(Skipped, x, s.Live + r, "Windows, cache or temporary folder", 0); continue; }
                if (avoid != null && string.Equals((s.Live + r).TrimEnd('\\'), avoid, StringComparison.OrdinalIgnoreCase)) { clean = false; continue; }
                Extra sub_x = x;
                if (s.System && Hit(mainDirs, r)) sub_x = null;
                else if ((s.System && Hit(extraDirs, r)) || Hit(gameDirs, r)) { sub_x = new Extra(); sub_x.Path = s.Live + r; Extras.Add(sub_x); }
                Extra box = null;
                if (s.System && sub_x == null && (Hit(mediaDirs, r) || Hit(oldDirs, r))) { box = sub_x = new Extra(); box.Path = s.Live + r; box.Media = true; box.Any = !Hit(mediaDirs, r); }
                if (MainOnly && sub_x != null && !sub_x.Media && !OnTheWay(r)) { clean = false; continue; }
                if (sub_x != x) clean = false;     // copied on its own, so it can be dropped on its own
                if (!string.Equals(s.Map(r), s.Map(rel) + "\\" + sub, StringComparison.OrdinalIgnoreCase)) clean = false;   // goes somewhere else on the backup
                bool only = !keep && (onlyData || Hit(dataOnly, r));
                if (only && !onlyData) Add(Skipped, x, s.Live + r, "installed programs: only document-type files kept", 0);
                List<Job> mine = new List<Job>();
                Side its;
                if (Walk(s, r, only, sub_x, mine, out its))
                {
                    Job j = new Job(); j.Src = s; j.Rel = r; j.Extra = sub_x; j.Recurse = true; j.Live = its == Side.Live; below.Add(j);
                    if (side == Side.Either) side = its;
                    else if (its != Side.Either && its != side) clean = false; // snapshot and live parts are copied separately
                }
                else { clean = false; below.AddRange(mine); }
                if (box != null && box.Unread > 0) box.Keep = true;
                if (box != null && !box.Keep) Extras.Add(box);
            }
            if (clean) return true;
            if (names.Count == 0) { }     // no loose files here
            else if (ownClean) { Job j = new Job(); j.Src = s; j.Rel = rel; j.Extra = x; j.Live = live; jobs.Add(j); }
            else { Job j = new Job(); j.Src = s; j.Rel = rel; j.Extra = x; j.Names = names; j.Live = live; jobs.Add(j); }
            jobs.AddRange(below);
            return false;
        }

        static void Add(List<Skip> l, Extra x, string path, string why, long size) { Skip k = new Skip(path, why, size); k.Extra = x; l.Add(k); }

        void Dup(Source s, string r, Extra x)
        {
            Add(Problems, x, s.Live + r, "two items here differ only by upper/lower case; copy this folder by hand", 0);
            if (x != null) x.Unread++;
        }
    }

    public class Dup { public Entry Copy, Saved; public string Hash; public string Path { get { return Copy.Src.Live + Copy.Rel.Substring(Copy.Src.Name.Length + 1); } } }

    // OneDrive often holds a second copy of what is in the user folder. A file in it is dropped only when one with the
    // same name is being saved from the user folder and both have exactly the same contents. Otherwise both are kept.
    public class Deduper : Worker
    {
        public Scanner Scan; public string[] Homes;   // "Users\ann"
        public string[] Real;                         // Desktop, Documents... that Windows moved into OneDrive: always saved
        public List<Dup> Found = new List<Dup>(); public long BytesRead, Saved;

        static bool Under(string p, string dir) { return p.StartsWith(dir + "\\", StringComparison.OrdinalIgnoreCase); }
        static string Below(Entry e) { return e.Rel.Substring(e.Src.Name.Length + 1); }

        string HashOf(Entry e)
        {
            int err; string h = null; Action<int> tick = delegate(int n) { BytesRead += n; if (Stopping) throw new OperationCanceledException(); };
            Current = e.Rel;
            if (e.Src.Snap != null) h = Util.Hash(e.Src.Snap + Below(e), false, tick, out err);
            return h ?? Util.Hash(e.Src.LiveLong + Below(e), false, tick, out err);
        }

        protected override void Run() { try { Find(); } catch (OperationCanceledException) { } }

        void Find()
        {
            foreach (string home in Homes)
            {
                Dictionary<string, List<Entry>> own = new Dictionary<string, List<Entry>>(StringComparer.OrdinalIgnoreCase); List<Entry> cloud = new List<Entry>();
                foreach (Entry e in Scan.Files)
                {
                    if (!e.Src.System || e.Size == 0) continue;
                    string p = Below(e);
                    if (!Under(p, home) || Under(p, home + "\\AppData")) continue;
                    string rest = p.Substring(home.Length + 1);
                    if (rest.IndexOf('\\') > 0 && rest.StartsWith("OneDrive", StringComparison.OrdinalIgnoreCase))
                    {
                        bool real = false; foreach (string r in Real) if (Under(p, r)) real = true;
                        if (!real) cloud.Add(e);
                        continue;
                    }
                    string k = Key(e); List<Entry> l;
                    if (!own.TryGetValue(k, out l)) own[k] = l = new List<Entry>();
                    l.Add(e);
                }
                Dictionary<Entry, string> hashes = new Dictionary<Entry, string>();
                foreach (Entry e in cloud)
                {
                    List<Entry> l; if (!own.TryGetValue(Key(e), out l)) continue;
                    string h = HashOf(e); if (h == null) continue;      // unreadable: leave it to the copy, which reports it
                    foreach (Entry o in l)
                    {
                        string g; if (!hashes.TryGetValue(o, out g)) hashes[o] = g = HashOf(o);
                        if (g != h) continue;
                        Dup d = new Dup(); d.Copy = e; d.Saved = o; d.Hash = h; Found.Add(d); Saved += e.Size; break;
                    }
                }
            }
            if (Found.Count > 0) Scan.Remove(Found);
        }
        static string Key(Entry e) { return e.Size + "|" + e.Rel.Substring(e.Rel.LastIndexOf('\\') + 1); }
    }

    public class Copier : Worker
    {
        public List<Job> Jobs; public string DestFiles, LogPath, RoboExe = "robocopy.exe"; public int Threads = 8;
        public int WorstExit, JobsDone; public long Files, ListedBytes;
        internal const string Gone = "The backup drive disappeared. Check the cable, then run the backup again to resume.";
        int lastLook;
        long finishedIo; Process cur; readonly object gate = new object();

        // Bytes robocopy has written so far, including inside a large file that is still copying.
        public long LiveBytes
        {
            get
            {
                long io;
                lock (gate)
                {
                    io = finishedIo;
                    Native.IoCounters c;
                    if (cur != null) { try { if (Native.GetProcessIoCounters(cur.Handle, out c)) io += (long)c.WBytes; } catch (InvalidOperationException) { } }
                }
                return Math.Max(io, Interlocked.Read(ref ListedBytes));
            }
        }

        // Everything put in this job dies with us, so closing the window cannot leave robocopy running.
        [DllImport("kernel32", CharSet = CharSet.Unicode)] static extern IntPtr CreateJobObjectW(IntPtr sec, string name);
        [DllImport("kernel32")] static extern bool SetInformationJobObject(IntPtr job, int cls, IntPtr info, int len);
        [DllImport("kernel32")] static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
        static IntPtr leash = IntPtr.Zero;
        static void Leash(Process p)
        {
            if (leash == IntPtr.Zero)
            {
                leash = CreateJobObjectW(IntPtr.Zero, null);
                int len = IntPtr.Size == 8 ? 144 : 112;              // JOBOBJECT_EXTENDED_LIMIT_INFORMATION
                IntPtr info = Marshal.AllocHGlobal(len);
                for (int i = 0; i < len; i++) Marshal.WriteByte(info, i, 0);
                Marshal.WriteInt32(info, 16, 0x2000);                // LimitFlags = KILL_ON_JOB_CLOSE
                SetInformationJobObject(leash, 9, info, len);
                Marshal.FreeHGlobal(info);
            }
            AssignProcessToJobObject(leash, p.Handle);
        }

        protected override void OnCancel()
        {
            lock (gate) { if (cur != null) { try { cur.Kill(); } catch (InvalidOperationException) { } catch (System.ComponentModel.Win32Exception) { } } }
        }

        static string Q(string p) { return "\"" + (p.EndsWith("\\") ? p + "\\" : p) + "\""; }
        static readonly Regex FileLine = new Regex(@"^\s*(\d+)\s+(\S.*?)\s*$");

        protected override void Run()
        {
            // Unplugging the drive can also surface here first, as a failed write to the log on it.
            try { RunJobs(); }
            catch (IOException) { if (Directory.Exists(DestFiles)) throw; }
            if (Fatal == null && !Directory.Exists(DestFiles)) Fatal = Gone;
        }

        void RunJobs()
        {
            using (StreamWriter log = new StreamWriter(LogPath, true, new UTF8Encoding(false)))
            {
                foreach (Job j in Jobs)
                {
                    if (!Directory.Exists(DestFiles)) { Fatal = Gone; return; }
                    if (j.Names == null) { One(j, null, log); }
                    else
                    {
                        StringBuilder sb = new StringBuilder();
                        foreach (string n in j.Names)
                        {
                            if (sb.Length + n.Length > 12000) { One(j, sb.ToString(), log); sb.Length = 0; }
                            sb.Append(' ').Append(Q(n));
                        }
                        One(j, sb.ToString(), log);
                    }
                    if (Stopping) return;   // jobs after a cancel were skipped, not done
                    JobsDone++;
                }
            }
        }

        void One(Job j, string names, StreamWriter log)
        {
            if (Stopping) return;
            string src = (j.Live ? j.Src.Live : j.Src.RoboRoot).TrimEnd('\\') + "\\" + j.Rel;
            string dst = DestFiles.TrimEnd('\\') + "\\" + j.Src.Map(j.Rel);
            // /B       backup mode, reads files the customer locked down
            // /XA:OE   online-only files stay in the cloud; EFS files are copied decrypted afterwards
            // /A-:SH   nothing on the backup is hidden
            // /XJ      do not follow links (would loop or copy twice)
            // /R:1 /W:1  one quick retry; the verifier tries again itself
            string args = Q(src) + " " + Q(dst) + names + (j.Recurse ? " /E" : " /LEV:1")
                + (j.Live ? "" : " /B") + " /COPY:DAT /DCOPY:T /A-:SH /XA:OE /XF desktop.ini thumbs.db /XJ /R:1 /W:1 /MT:" + Threads + " /BYTES /FP /NC /NDL /NP /NJH /NJS";
            log.WriteLine("> robocopy " + args);
            ProcessStartInfo si = new ProcessStartInfo(RoboExe, args);
            si.UseShellExecute = false; si.CreateNoWindow = true; si.RedirectStandardOutput = true; 
            // Only for the log and the live line. Names the console code page lacks show as "?" there,
            // which is harmless: checking and error reports use the names from our own scan.
            si.StandardOutputEncoding = Encoding.GetEncoding(System.Globalization.CultureInfo.CurrentCulture.TextInfo.OEMCodePage);
            using (Process p = Process.Start(si))
            {
                lock (gate) cur = p;
                Leash(p);
                if (Stopping) OnCancel();
                string line;
                try { while ((line = p.StandardOutput.ReadLine()) != null)
                {
                    line = line.Trim('\uFEFF', '\0', ' ', '\t', '\r');
                    if (line == "") continue;
                    log.WriteLine(line);
                    // With the drive unplugged, robocopy would fail and wait on every remaining file. Stop it instead.
                    if (Environment.TickCount - lastLook > 1000 || Environment.TickCount < lastLook)
                    {
                        lastLook = Environment.TickCount;
                        if (!Directory.Exists(DestFiles)) { Fatal = Gone; Stopping = true; OnCancel(); }
                    }
                    Match m = FileLine.Match(line);
                    if (!m.Success) continue;
                    Interlocked.Add(ref ListedBytes, long.Parse(m.Groups[1].Value)); Files++;
                    Current = m.Groups[2].Value;
                } }
                catch (IOException) { OnCancel(); throw; }
                p.WaitForExit();
                lock (gate)
                {
                    Native.IoCounters c;
                    if (Native.GetProcessIoCounters(p.Handle, out c)) finishedIo += (long)c.WBytes;
                    cur = null;
                }
                if (p.ExitCode > WorstExit) WorstExit = p.ExitCode;
                log.WriteLine("< exit " + p.ExitCode);
            }
        }
    }

    // Hashes original and copy side by side (they are on different drives), then recopies and
    // rechecks anything that is missing or different.
    public class Verifier : Worker
    {
        public List<Entry> Files; public string DestFiles;
        public long BytesA, BytesB; public int Ok, Bad, Recopied, Vanished; public volatile bool Repairing;

        string DestOf(Entry e) { return Util.Long(DestFiles.TrimEnd('\\') + "\\" + e.Dest); }
        static string Below(Entry e) { return e.Rel.Substring(e.Src.Name.Length + 1); }

        void HashSource(Entry e, Action<int> tick)
        {
            int err; e.A = null; e.ErrA = null; e.GoneA = false;
            if (e.Src.Snap != null)
            {
                e.A = Util.Hash(e.Src.Snap + Below(e), false, tick, out err);
                if (e.A != null) return;
            }
            e.A = Util.Hash(e.Src.LiveLong + Below(e), false, tick, out err);
            if (e.A == null) { e.ErrA = Util.Err(err); e.GoneA = err == 2 || err == 3; }
        }

        void HashCopy(Entry e, Action<int> tick)
        {
            int err; e.ErrB = null;
            e.B = Util.Hash(DestOf(e), true, tick, out err);
            if (e.B != null) return;
            e.ErrB = Util.Err(err);
            if (!Directory.Exists(DestFiles)) { Stopping = true; throw new IOException(Copier.Gone); }
        }

        bool Settle(Entry e)
        {
            if (e.A != null && e.A == e.B && !Util.IsTied(DestOf(e))) { e.Hash = e.A; e.Error = null; return true; }
            return false;
        }

        protected override void Run()
        {
            Exception other = null;
            Thread t = new Thread(delegate()
            {
                try { foreach (Entry e in Files) { if (Stopping) return; HashSource(e, delegate(int n) { Interlocked.Add(ref BytesA, n); }); } }
                catch (Exception x) { other = x; }
            });
            t.IsBackground = true; t.Start();
            foreach (Entry e in Files) { if (Stopping) return; Current = e.Rel; HashCopy(e, delegate(int n) { Interlocked.Add(ref BytesB, n); }); }
            t.Join();
            if (other != null) throw other;

            Repairing = true;
            foreach (Entry e in Files)
            {
                if (Stopping) return;
                if (Settle(e)) { Ok++; continue; }
                Current = e.Rel;
                if (e.GoneA) { e.Vanished = true; Vanished++; continue; }
                string msg = null;
                for (int i = 0; i < 2; i++)
                {
                    msg = e.Src.Snap == null ? "" : Util.Copy(e.Src.Snap + Below(e), DestOf(e));
                    if (msg != null) msg = Util.Copy(e.Src.LiveLong + Below(e), DestOf(e));
                    if (msg != null) continue;
                    HashSource(e, null); HashCopy(e, null);
                    if (Settle(e)) break;
                    msg = e.ErrA ?? e.ErrB ?? "copy does not match the original";
                }
                if (e.Hash != null) { Ok++; Recopied++; }
                else { e.Error = msg; Bad++; }
            }
        }
    }

    // Checks files against a SHA256SUMS list. Used on the restore side.
    public class ListChecker : Worker
    {
        public List<string> Paths = new List<string>(), Hashes = new List<string>(); public List<string> Failed = new List<string>();
        public int Done;
        protected override void Run()
        {
            for (int i = 0; i < Paths.Count; i++)
            {
                int err; Current = Paths[i];
                string h = Util.Hash(Util.Long(Paths[i]), true, null, out err);
                if (h != Hashes[i]) Failed.Add(Paths[i] + "  [" + (h == null ? Util.Err(err) : "contents differ") + "]");
                Done++;
            }
        }
    }

    public static class KeepAwake
    {
        static Thread t; static ManualResetEvent stop;
        public static void Start()
        {
            if (t != null) return;
            stop = new ManualResetEvent(false);
            // The request belongs to the thread that makes it, so it gets a thread of its own.
            t = new Thread(delegate()
            {
                do { Native.SetThreadExecutionState(0x80000003); } while (!stop.WaitOne(30000));
                Native.SetThreadExecutionState(0x80000000);
            });
            t.IsBackground = true; t.Start();
        }
        public static void Stop() { if (t == null) return; stop.Set(); t.Join(2000); t = null; }
    }

    // Reads browser databases with the SQLite that ships in Windows 10 and 11. Used for bookmarks
    // and for counting saved logins. Nothing here decrypts a password.
    public static class Sqlite
    {
        const string L = "winsqlite3"; const CallingConvention S = CallingConvention.StdCall;
        [DllImport(L, CallingConvention = S)] static extern int sqlite3_open_v2(byte[] f, out IntPtr db, int flags, IntPtr vfs);
        [DllImport(L, CallingConvention = S)] static extern int sqlite3_close(IntPtr db);
        [DllImport(L, CallingConvention = S)] static extern int sqlite3_prepare_v2(IntPtr db, byte[] sql, int n, out IntPtr st, IntPtr tail);
        [DllImport(L, CallingConvention = S)] static extern int sqlite3_step(IntPtr st);
        [DllImport(L, CallingConvention = S)] static extern int sqlite3_finalize(IntPtr st);
        [DllImport(L, CallingConvention = S)] static extern int sqlite3_column_count(IntPtr st);
        [DllImport(L, CallingConvention = S)] static extern IntPtr sqlite3_column_text(IntPtr st, int i);
        [DllImport(L, CallingConvention = S)] static extern int sqlite3_column_bytes(IntPtr st, int i);

        public static List<string[]> Query(string file, string sql)
        {
            IntPtr db, st; List<string[]> rows = new List<string[]>();
            int rc = sqlite3_open_v2(Encoding.UTF8.GetBytes(file + "\0"), out db, 2, IntPtr.Zero);
            try
            {
                if (rc != 0) throw new IOException("sqlite open error " + rc);
                rc = sqlite3_prepare_v2(db, Encoding.UTF8.GetBytes(sql + "\0"), -1, out st, IntPtr.Zero);
                if (rc != 0) throw new IOException("sqlite query error " + rc);
                try
                {
                    while ((rc = sqlite3_step(st)) == 100)
                    {
                        string[] r = new string[sqlite3_column_count(st)];
                        for (int i = 0; i < r.Length; i++)
                        {
                            IntPtr p = sqlite3_column_text(st, i);
                            if (p == IntPtr.Zero) continue;
                            byte[] b = new byte[sqlite3_column_bytes(st, i)];
                            Marshal.Copy(p, b, 0, b.Length); r[i] = Encoding.UTF8.GetString(b);
                        }
                        rows.Add(r);
                    }
                    if (rc != 101) throw new IOException("sqlite read error " + rc);
                }
                finally { sqlite3_finalize(st); }
            }
            finally { sqlite3_close(db); }
            return rows;
        }
    }
}
