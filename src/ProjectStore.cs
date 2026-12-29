using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Collections.Generic;
using System.Text;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;
public sealed partial class ProjectStore : IDisposable
{
    const string Dll = "winsqlite3.dll";
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_open_v2(byte[] file, out IntPtr db, int flags, IntPtr vfs);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_close(IntPtr db);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_prepare_v2(IntPtr db, byte[] sql, int len, out IntPtr st, IntPtr tail);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_step(IntPtr st);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_finalize(IntPtr st);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_column_count(IntPtr st);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] static extern IntPtr sqlite3_column_text16(IntPtr st, int i);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] static extern IntPtr sqlite3_errmsg16(IntPtr db);
    [DllImport(Dll, CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_bind_text(IntPtr st, int i, byte[] v, int n, IntPtr d);
    IntPtr db;
    static byte[] B(string x) { return Encoding.UTF8.GetBytes(x + "\0"); }
    public void Dispose() { if (db != IntPtr.Zero) { sqlite3_close(db); db = IntPtr.Zero; } }
    ProjectStore(string file, bool create)
    {
        if (sqlite3_open_v2(B(file), out db, create ? 6 : 1, IntPtr.Zero) != 0) { Dispose(); throw new IOException("Cannot open " + file); }
        Q("PRAGMA trusted_schema=OFF");
    }
    Exception Error() { return new IOException(Marshal.PtrToStringUni(sqlite3_errmsg16(db))); }
    List<string[]> Q(string sql, params string[] values)
    {
        IntPtr st;
        if (sqlite3_prepare_v2(db, B(sql), -1, out st, IntPtr.Zero) != 0) throw Error();
        var result = new List<string[]>();
        try
        {
            for (int i = 0; i < values.Length; i++)
            {
                byte[] b = B(values[i]);
                if (sqlite3_bind_text(st, i + 1, b, b.Length - 1, new IntPtr(-1)) != 0) throw Error();
            }
            int rc;
            while ((rc = sqlite3_step(st)) == 100)
            {
                var r = new string[sqlite3_column_count(st)];
                for (int j = 0; j < r.Length; j++) r[j] = Marshal.PtrToStringUni(sqlite3_column_text16(st, j));
                result.Add(r);
            }
            if (rc != 101) throw Error();
        }
        finally { sqlite3_finalize(st); }
        return result;
    }
    static readonly Regex global = new Regex(@"^(local-projects|project-order|project-appearances|thread-project-assignments|thread-project-membership-host-ids|sidebar-project-thread-orders|app-server-project-id-by-legacy-project-id-by-host|pinned-thread-ids|electron-saved-workspace-roots|electron-workspace-root-labels|active-workspace-roots|electron-owner-value:(app-server-projects-migration-by-host|active-workspace-roots|electron-saved-workspace-roots|electron-workspace-root-labels|app-server-migrated-pinned-thread-ids-by-host|selected-project):[^:]+)$");
    static readonly Regex scoped = new Regex(@"^(sidebar-custom-sections(-v[0-9]+)?|sidebar-collapsed-sections(-v[0-9]+)?|sidebar-project-expanded-v[0-9]+-codex|sidebar-project-filters|sidebar-project-list-expanded-v[0-9]+|flat-project-sidebar-preferences-v[0-9]+|unified-sidebar-project-order-v[0-9]+|unified-sidebar-pinned-order-v[0-9]+|app-server-pinned-thread-order-v[0-9]+|account-section-import-owner|sidebar-project-thread-orders|project-order|pinned-thread-ids)(:.*)?$");
    static bool Wanted(string scope, string key)
    {
        if (scope == "global") return global.IsMatch(key);
        return (scope == "atom" || scope.StartsWith("electron-owner-atoms:")) && scoped.IsMatch(key);
    }
    static JavaScriptSerializer Json() { return new JavaScriptSerializer { MaxJsonLength = Int32.MaxValue, RecursionLimit = 128 }; }
    static List<string[]> Rows(string file)
    {
        var result = new List<string[]>();
        using (var src = new ProjectStore(file, false))
        {
            if (src.Q("PRAGMA quick_check")[0][0] != "ok") throw new IOException("Sidebar database needs repair.");
            foreach (var k in src.Q("SELECT scope,key FROM settings"))
            {
                if (!Wanted(k[0], k[1])) continue;
                result.Add(new string[] { k[0], k[1], src.Q("SELECT value FROM settings WHERE scope=? AND key=?", k[0], k[1])[0][0] });
            }
        }
        return result;
    }
    static List<string[]> Legacy(string path)
    {
        var result = new List<string[]>();
        var json = Json();
        var all = json.Deserialize<Dictionary<string, object>>(File.ReadAllText(path));
        foreach (var k in all)
        {
            if (Wanted("global", k.Key)) result.Add(new string[] { "global", k.Key, json.Serialize(k.Value) });
            if (k.Key == "electron-persisted-atom-state" || k.Key.StartsWith("electron-owner-atoms:"))
            {
                var scope = k.Key == "electron-persisted-atom-state" ? "atom" : k.Key;
                var inner = k.Value as Dictionary<string, object>;
                if (inner != null) foreach (var p in inner) if (Wanted(scope, p.Key)) result.Add(new string[] { scope, p.Key, json.Serialize(p.Value) });
            }
        }
        return result;
    }
    static void Write(string path, List<string[]> rows, bool existing)
    {
        if (File.Exists(path) != existing) throw new IOException("Unexpected settings destination");
        using (var dst = new ProjectStore(path, true))
        {
            dst.Q("BEGIN IMMEDIATE");
            if (!existing)
            {
                dst.Q("CREATE TABLE settings(scope TEXT NOT NULL,key TEXT NOT NULL,value TEXT NOT NULL,PRIMARY KEY(scope,key)) WITHOUT ROWID");
                dst.Q("PRAGMA user_version=1");
            }
            foreach (var r in rows) dst.Q("INSERT OR REPLACE INTO settings(scope,key,value) VALUES(?,?,?)", r);
            if (dst.Q("PRAGMA quick_check")[0][0] != "ok") throw new IOException("Sidebar validation failed.");
            dst.Q("COMMIT");
        }
    }
    public static string Export(string source, string output)
    {
        var sql = Path.Combine(source, ".codex-global-state.sqlite");
        var legacy = Path.Combine(source, ".codex-global-state.json");
        var rows = File.Exists(sql) ? Rows(sql) : Legacy(legacy);
        if (rows.Count == 0) throw new IOException("No supported sidebar settings in this version. Keep the old drive.");
        var j = Json(); int projects = 0, assign = 0, sections = 0;
        foreach (var r in rows)
        {
            if (r[1] == "local-projects") projects = j.Deserialize<Dictionary<string, object>>(r[2]).Count;
            if (r[1] == "thread-project-assignments") assign = j.Deserialize<Dictionary<string, object>>(r[2]).Count;
            if (r[1].StartsWith("sidebar-custom-sections")) sections++;
        }
        Write(output, rows, false);
        return String.Format("Sidebar: {0} local projects, {1} explicit chat assignments, {2} custom section settings, {3} layout settings total.", projects, assign, sections, rows.Count);
    }
    // Snapshot a live WAL as one file. Only the output copy is ever edited.
    public static void SnapshotState(string file, string copy)
    {
        if (File.Exists(copy)) throw new IOException("State destination already exists.");
        using (var src = new ProjectStore(file, false))
        {
            src.Q("VACUUM INTO ?", copy);
        }
        using (var dst = new ProjectStore(copy, true))
        {
            if (dst.Q("SELECT 1 FROM sqlite_master WHERE type='table' AND name='remote_control_enrollments'").Count > 0)
            {
                dst.Q("PRAGMA secure_delete=ON");
                dst.Q("DELETE FROM remote_control_enrollments");
            }
            dst.Q("PRAGMA wal_checkpoint(TRUNCATE)");
            if (dst.Q("PRAGMA quick_check")[0][0] != "ok") throw new IOException("State database failed integrity check.");
        }
    }
    public static string[] Scheduled(string file)
    {
        var result = new List<string>();
        using (var src = new ProjectStore(file, false))
        {
            if (src.Q("SELECT 1 FROM sqlite_master WHERE type='table' AND name='automations'").Count == 0) return result.ToArray();
            var fields = new List<string>();
            foreach (var col in src.Q("PRAGMA table_info(automations)"))
            {
                if (Regex.IsMatch(col[1], "^(id|name|prompt|status|rrule|cwds|schedule|model|reasoning_effort|created_at|updated_at|kind|thread_id|execution_environment)$"))
                    fields.Add(col[1]);
            }
            if (fields.Count == 0) throw new IOException("Unknown automation schema.");
            var serializer = Json();
            foreach (var row in src.Q("SELECT " + String.Join(",", fields.ToArray()) + " FROM automations"))
            {
                var vals = new Dictionary<string, string>();
                for (int i = 0; i < fields.Count; i++) vals.Add(fields[i], row[i]);
                result.Add(serializer.Serialize(vals));
            }
        }
        return result.ToArray();
    }
}
