using System;
using System.IO;
using System.Text.RegularExpressions;
using System.Collections.Generic;

// Only rewrite known, active path fields. Stored prompts, messages and rollouts
// are historical evidence and can contain unrelated strings that look like paths.
public sealed partial class ProjectStore
{
    static string Map(string text, string oldRoot, string newRoot)
    {
        if (text == null || oldRoot == newRoot) return text;
        // Match JSON-escaped, native and slash-separated paths in a single pass.
        string[] seps = { @"\\", @"\", "/" };
        var replacements = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var alternatives = new List<string>();
        foreach (string sep in seps)
        {
            string old = oldRoot.Replace(@"\", sep);
            replacements[old] = newRoot.Replace(@"\", sep);
            alternatives.Add(Regex.Escape(old));
        }
        return Regex.Replace(text, "(?:" + String.Join("|", alternatives) + ")(?=[\\\\/\"':]|$)",
            m => replacements[m.Value], RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    }

    bool Has(string table, string column)
    {
        foreach (var row in Q("PRAGMA table_info(" + table + ")"))
            if (row[1] == column) return true;
        return false;
    }

    void RemapColumn(string table, string column, string oldRoot, string newRoot)
    {
        // Identifiers come from constants below. Always bind path values.
        if (!Has(table, column)) return;
        var values = Q("SELECT DISTINCT " + column + " FROM " + table + " WHERE " + column + " IS NOT NULL");
        foreach (var row in values)
        {
            string updated = Map(row[0], oldRoot, newRoot);
            if (updated != row[0]) Q("UPDATE " + table + " SET " + column + "=? WHERE " + column + "=?", updated, row[0]);
        }
    }

    public static void RemapState(string staged, string oldRoot, string newRoot)
    {
        using (var db = new ProjectStore(staged, true))
        {
            if (!db.Has("threads", "id")) throw new IOException("Unknown thread database schema.");
            db.Q("BEGIN IMMEDIATE");
            db.RemapColumn("threads", "cwd", oldRoot, newRoot);
            db.RemapColumn("threads", "rollout_path", oldRoot, newRoot);
            db.RemapColumn("threads", "sandbox_policy", oldRoot, newRoot);
            db.RemapColumn("project_roots", "path", oldRoot, newRoot);
            db.RemapColumn("rollout_migration_skipped_rollouts", "rollout_path", oldRoot, newRoot);
            if (
                db.Q("SELECT 1 FROM sqlite_master WHERE type='table' AND name='remote_control_enrollments'").Count > 0)
                db.Q("DELETE FROM remote_control_enrollments");
            db.Q("COMMIT");
        }
        Check(staged);
    }

    public static void Check(string file)
    {
        using (var db = new ProjectStore(file, false))
        {
            if (db.Q("PRAGMA quick_check")[0][0] != "ok") throw new IOException("Database integrity error: " + file);
        }
    }

    public static string[] ThreadIds(string file)
    {
        using (var db = new ProjectStore(file, false))
        {
            var ids = new List<string>();
            if (db.Has("threads", "id"))
                foreach (var row in db.Q("SELECT id FROM threads")) ids.Add(row[0]);
            return ids.ToArray();
        }
    }

    public static string[] Roots(string file)
    {
        var paths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        if (Path.GetFileName(file) == ".codex-global-state.sqlite")
        {
            foreach (var row in Rows(file))
            {
                if (row[1] != "local-projects") continue;
                var projects = Json().Deserialize<Dictionary<string, Dictionary<string, object>>>(row[2]);
                foreach (var p in projects.Values)
                {
                    object roots;
                    if (!p.TryGetValue("rootPaths", out roots) || !(roots is System.Collections.IEnumerable)) continue;
                    foreach (var path in (System.Collections.IEnumerable)roots)
                        if (path is string) paths.Add((string)path);
                }
            }
        }
        else
        {
            using (var db = new ProjectStore(file, false))
            {
                if (db.Has("project_roots", "path"))
                    foreach (var row in db.Q("SELECT DISTINCT path FROM project_roots WHERE path IS NOT NULL"))
                        paths.Add(row[0]);
            }
        }
        return new List<string>(paths).ToArray();
    }

    public static int Layout(string input, string destination, string previous, string oldRoot, string newRoot)
    {
        var rows = Rows(input);
        if (rows.Count == 0) throw new IOException("No supported sidebar settings.");
        foreach (var row in rows)
        {
            row[1] = Map(row[1], oldRoot, newRoot);
            row[2] = Map(row[2], oldRoot, newRoot);
        }
        bool exists = File.Exists(destination);
        if (exists)
        {
            if (String.IsNullOrEmpty(previous)) throw new IOException("Unexpected sidebar destination.");
            Write(previous, Rows(destination), false);
        }
        Write(destination, rows, exists);
        return rows.Count;
    }
}
