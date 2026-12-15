// Minimal WMIC compatibility shim for Arduino IDE 2 on Windows 11 24H2+.
//
// Windows 11 no longer ships %SystemRoot%\System32\wmic.exe by default. Arduino
// IDE's Theia backend calls wmic for two process-tree cleanup queries, and the
// bundled plugin host calls it for a network-interface query. Without wmic the
// backend logs "spawn wmic.exe ENOENT" and may throw uncaught exceptions while
// closing. This shim implements only the queries used by Arduino IDE.
//
// Supported:
//   wmic process get Name,ProcessId,ParentProcessId,Status
//   wmic process get ParentProcessId
//   wmic nic get NetConnectionID
//
// Unknown queries are ignored (exit code 0). Set WMIC_SHIM_LOG to a file path
// to log every invocation for debugging.
//
// This file targets C# 5 / .NET Framework 4.x so it can be built with the csc.exe
// that ships with Windows.

using System;
using System.Collections.Generic;
using System.IO;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

internal static class Program
{
    private const uint TH32CS_SNAPPROCESS = 0x00000002;
    private const int MAX_PATH = 260;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Auto)]
    private struct PROCESSENTRY32
    {
        public uint dwSize;
        public uint cntUsage;
        public uint th32ProcessID;
        public IntPtr th32DefaultHeapID;
        public uint th32ModuleID;
        public uint cntThreads;
        public uint th32ParentProcessID;
        public int pcPriClassBase;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = MAX_PATH)]
        public string szExeFile;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr CreateToolhelp32Snapshot(uint dwFlags, uint th32ProcessID);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Auto)]
    private static extern bool Process32First(IntPtr hSnapshot, ref PROCESSENTRY32 lppe);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Auto)]
    private static extern bool Process32Next(IntPtr hSnapshot, ref PROCESSENTRY32 lppe);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr hObject);

    private sealed class ProcessInfo
    {
        public string Name;
        public uint Pid;
        public uint ParentPid;
    }

    private static readonly Regex Whitespace = new Regex("\\s+", RegexOptions.Compiled);

    private static int Main(string[] args)
    {
        try
        {
            Console.OutputEncoding = new UTF8Encoding(false);
            LogInvocation(args);

            string lower = JoinArgs(args).ToLowerInvariant();

            if (lower.IndexOf("nic", StringComparison.Ordinal) >= 0 &&
                lower.IndexOf("get", StringComparison.Ordinal) >= 0 &&
                lower.IndexOf("netconnectionid", StringComparison.Ordinal) >= 0)
            {
                WriteNicConnections();
                return 0;
            }

            if (lower.IndexOf("process", StringComparison.Ordinal) >= 0 &&
                lower.IndexOf("get", StringComparison.Ordinal) >= 0)
            {
                string[] fields = GetRequestedFields(args);
                if (fields != null && fields.Length > 0)
                {
                    WriteProcesses(fields);
                }
                return 0;
            }

            // Unsupported invocation. Stay silent so callers do not treat the
            // compatibility layer as a hard failure.
            return 0;
        }
        catch (Exception ex)
        {
            LogError(ex);
            return 1;
        }
    }

    private static string JoinArgs(string[] args)
    {
        if (args == null || args.Length == 0) return string.Empty;
        return string.Join(" ", args);
    }

    private static string[] GetRequestedFields(string[] args)
    {
        int getIndex = -1;
        for (int i = 0; i < args.Length; i++)
        {
            if (string.Equals(args[i], "get", StringComparison.OrdinalIgnoreCase))
            {
                getIndex = i;
                break;
            }
        }
        if (getIndex < 0) return null;

        List<string> fields = new List<string>();
        for (int i = getIndex + 1; i < args.Length; i++)
        {
            string[] tokens = args[i].Split(',');
            for (int j = 0; j < tokens.Length; j++)
            {
                string canonical = CanonicalField(tokens[j]);
                if (canonical != null && !fields.Contains(canonical))
                {
                    fields.Add(canonical);
                }
            }
        }

        // The ps-tree style call always supplies fields. If it did not, return
        // the full default set used by Arduino IDE's process cleanup.
        if (fields.Count == 0)
        {
            fields.Add("Name");
            fields.Add("ProcessId");
            fields.Add("ParentProcessId");
            fields.Add("Status");
        }
        return fields.ToArray();
    }

    private static string CanonicalField(string field)
    {
        if (field == null) return null;
        switch (field.Trim().ToLowerInvariant())
        {
            case "name":
            case "command":
                return "Name";
            case "processid":
            case "pid":
                return "ProcessId";
            case "parentprocessid":
            case "ppid":
                return "ParentProcessId";
            case "status":
            case "stat":
                return "Status";
            default:
                return null;
        }
    }

    private static void WriteProcesses(string[] fields)
    {
        List<ProcessInfo> processes = SnapshotProcesses();
        Console.Out.WriteLine(string.Join(" ", fields));

        for (int i = 0; i < processes.Count; i++)
        {
            ProcessInfo p = processes[i];
            List<string> values = new List<string>();
            for (int f = 0; f < fields.Length; f++)
            {
                switch (fields[f])
                {
                    case "Name":
                        // The consumer splits rows on whitespace and only uses
                        // PIDs. Replace whitespace in process names so "Arduino
                        // IDE.exe" does not break column alignment.
                        values.Add(SafeName(p.Name));
                        break;
                    case "ProcessId":
                        values.Add(p.Pid.ToString());
                        break;
                    case "ParentProcessId":
                        values.Add(p.ParentPid.ToString());
                        break;
                    case "Status":
                        values.Add("Unknown");
                        break;
                }
            }
            Console.Out.WriteLine(string.Join(" ", values.ToArray()));
        }
    }

    private static List<ProcessInfo> SnapshotProcesses()
    {
        List<ProcessInfo> result = new List<ProcessInfo>();
        IntPtr snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if (snapshot == (IntPtr)(-1)) return result;

        PROCESSENTRY32 entry = new PROCESSENTRY32();
        entry.dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32));
        bool ok = Process32First(snapshot, ref entry);
        while (ok)
        {
            ProcessInfo info = new ProcessInfo();
            info.Name = entry.szExeFile;
            info.Pid = entry.th32ProcessID;
            info.ParentPid = entry.th32ParentProcessID;
            result.Add(info);

            entry.dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32));
            ok = Process32Next(snapshot, ref entry);
        }
        CloseHandle(snapshot);
        return result;
    }

    private static string SafeName(string name)
    {
        if (string.IsNullOrEmpty(name)) return "_";
        string safe = Whitespace.Replace(name, "_");
        return safe.Length == 0 ? "_" : safe;
    }

    private static void WriteNicConnections()
    {
        Console.Out.WriteLine("NetConnectionID");
        try
        {
            NetworkInterface[] interfaces = NetworkInterface.GetAllNetworkInterfaces();
            for (int i = 0; i < interfaces.Length; i++)
            {
                string name = interfaces[i].Name;
                if (string.IsNullOrEmpty(name)) continue;
                name = Regex.Replace(name, "\\s{2,}", " ").Trim();
                if (name.Length > 0) Console.Out.WriteLine(name);
            }
        }
        catch (Exception ex)
        {
            LogError(ex);
        }
    }

    private static void LogInvocation(string[] args)
    {
        string path = Environment.GetEnvironmentVariable("WMIC_SHIM_LOG");
        if (string.IsNullOrEmpty(path)) return;
        try
        {
            File.AppendAllText(
                path,
                DateTime.Now.ToString("s") + " " + JoinArgs(args) + Environment.NewLine,
                new UTF8Encoding(false));
        }
        catch
        {
            // Logging must never affect the compatibility layer.
        }
    }

    private static void LogError(Exception ex)
    {
        string path = Environment.GetEnvironmentVariable("WMIC_SHIM_LOG");
        if (string.IsNullOrEmpty(path)) return;
        try
        {
            File.AppendAllText(
                path,
                DateTime.Now.ToString("s") + " ERROR: " + ex.GetType().Name + ": " + ex.Message + Environment.NewLine,
                new UTF8Encoding(false));
        }
        catch
        {
            // Ignore logging failures.
        }
    }
}
