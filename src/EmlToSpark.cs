// EmlToSpark: opens an .eml file as a new Spark draft (forward-style) with the original .eml attached.
// Usage: EmlToSpark.exe "C:\path\message.eml"
// Build:  C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /target:winexe /out:EmlToSpark.exe
//         /r:System.Web.Extensions.dll /r:System.Windows.Forms.dll EmlToSpark.cs
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;

static class EmlToSpark
{
    const string Title = "EML to Spark";
    const int MaxBodyChars = 20000;
    static readonly string LogPath = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "EmlToSpark", "EmlToSpark.log");

    [STAThread]
    static int Main(string[] args)
    {
        // Diagnostics: EmlToSpark.exe --preview <file.eml> <out.txt> writes the draft subject/body without calling Spark.
        if (args.Length == 3 && args[0] == "--preview")
        {
            var m = MimePart.Parse(File.ReadAllBytes(args[1]));
            File.WriteAllText(args[2], "SUBJECT: " + m.Header("Subject") + "\n\n" + BuildBody(m), Encoding.UTF8);
            return 0;
        }
        if (args.Length == 0) { Fail("No .eml file given.\n\nUsage: EmlToSpark.exe <file.eml>"); return 1; }
        string path = Path.GetFullPath(args[0]);
        if (!File.Exists(path)) { Fail("File not found:\n" + path); return 1; }

        try
        {
            var msg = MimePart.Parse(File.ReadAllBytes(path));
            string subject = msg.Header("Subject");
            string draftSubject = string.IsNullOrWhiteSpace(subject) ? "Fwd: " + Path.GetFileNameWithoutExtension(path)
                : (Regex.IsMatch(subject, @"^\s*(fwd?|doorst|wg)\s*:", RegexOptions.IgnoreCase) ? subject : "Fwd: " + subject);

            string body = BuildBody(msg);
            string spark = FindSparkCli();
            if (spark == null) { Fail("Could not find Spark's command-line tool (spark.exe). Is Spark Desktop installed?"); return 1; }

            EnsureSparkRunning();

            // Use --opt=value so values starting with "-" (e.g. "---------- Forwarded message") aren't parsed as options.
            var cliArgs = new List<string> { "draft", "--json", "--no-signature", "--subject=" + draftSubject, "--body=" + body, "--attach=" + path };
            string stdout = null, stderr = null; int code = -1;
            for (int attempt = 0; attempt < 10; attempt++)
            {
                code = Run(spark, cliArgs, out stdout, out stderr);
                if (code == 0) break;
                string all = (stdout ?? "") + (stderr ?? "");
                // Retry only while Spark is still starting up.
                if (!Regex.IsMatch(all, "running|connect|not ready|instance", RegexOptions.IgnoreCase)) break;
                Thread.Sleep(3000);
            }
            Log(string.Format("{0} | exit {1} | {2} {3}", path, code, Trim(stdout), Trim(stderr)));

            if (code != 0)
            {
                string err = ExtractError(stdout) ?? ExtractError(stderr) ?? ((stdout ?? "") + (stderr ?? "")).Trim();
                string hint = "";
                if (Regex.IsMatch(err, "read-only|access|permission|failed to create or load draft", RegexOptions.IgnoreCase))
                    hint = "\n\nSpark's CLI probably has read-only access. In Spark Desktop go to Settings > Connect AI agents " +
                           "and give the account \"triage\" access (drafting), then try again.";
                Fail("Spark could not create the draft:\n\n" + err + hint);
                return 1;
            }

            // Open the new draft: Spark accepts its deep link the same way its mailto handler does.
            string link = ExtractField(stdout, "link");
            // We were launched by a double-click, so we may hand foreground rights to Spark.
            AllowSetForegroundWindow(-1);
            if (!string.IsNullOrEmpty(link) && File.Exists(SparkExe()))
            {
                Process.Start(new ProcessStartInfo(SparkExe(), "--win-open-url -- " + QuoteArg(link)) { UseShellExecute = false });
                Thread.Sleep(1500);
            }
            BringSparkToFront();
            return 0;
        }
        catch (Exception ex)
        {
            Log(path + " | exception | " + ex);
            Fail("Something went wrong opening this message:\n\n" + ex.Message);
            return 1;
        }
    }

    // ---------- draft body ----------
    static string BuildBody(MimePart msg)
    {
        var sb = new StringBuilder();
        sb.AppendLine("---------- Forwarded message ----------  ");
        foreach (var h in new[] { "From", "Date", "Subject", "To", "Cc" })
        {
            string v = msg.Header(h);
            if (!string.IsNullOrWhiteSpace(v)) sb.AppendLine("**" + h + ":** " + EscapeMd(v) + "  ");
        }
        sb.AppendLine();

        string text = (msg.FindText() ?? "").Trim('\r', '\n', ' ', '\t');
        if (string.IsNullOrWhiteSpace(text)) text = "(no readable text body; see the attached .eml)";
        bool truncated = false;
        if (text.Length > MaxBodyChars) { text = text.Substring(0, MaxBodyChars); truncated = true; }

        foreach (var line in text.Replace("\r\n", "\n").Replace('\r', '\n').Split('\n'))
            sb.AppendLine("> " + EscapeMd(line.TrimEnd()) + "  ");
        if (truncated) sb.AppendLine().AppendLine("_(message truncated; the full original is attached)_");
        return sb.ToString();
    }

    static string EscapeMd(string s)
    {
        // Keep the text literal: escape characters markdown would otherwise interpret.
        return Regex.Replace(s, @"([\\`*_\[\]<>#|~])", @"\$1");
    }

    // ---------- Spark process helpers ----------
    static string FindSparkCli()
    {
        string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        string p = Path.Combine(local, @"Programs\SparkDesktop\resources\app.asar.unpacked\node_modules\@readdle\sparkcore-win\bin\Release\SparkCore.bundle\spark.exe");
        if (File.Exists(p)) return p;
        foreach (var dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';'))
        {
            try { var c = Path.Combine(dir.Trim(), "spark.exe"); if (File.Exists(c)) return c; } catch { }
        }
        return null;
    }

    static string SparkExe()
    {
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), @"Programs\SparkDesktop\Spark Desktop.exe");
    }

    static void EnsureSparkRunning()
    {
        if (Process.GetProcessesByName("Spark Desktop").Length > 0) return;
        if (!File.Exists(SparkExe())) return;
        Process.Start(new ProcessStartInfo(SparkExe()) { UseShellExecute = true });
        Thread.Sleep(8000);
    }

    [DllImport("user32.dll")] static extern bool AllowSetForegroundWindow(int pid);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);

    static void BringSparkToFront()
    {
        foreach (var p in Process.GetProcessesByName("Spark Desktop"))
        {
            if (p.MainWindowHandle == IntPtr.Zero) continue;
            if (IsIconic(p.MainWindowHandle)) ShowWindow(p.MainWindowHandle, 9);
            SetForegroundWindow(p.MainWindowHandle);
            return;
        }
        // Spark may live in the tray with no window; launching it again re-opens the main window.
        if (File.Exists(SparkExe())) Process.Start(new ProcessStartInfo(SparkExe()) { UseShellExecute = true });
    }

    static int Run(string exe, IList<string> args, out string stdout, out string stderr)
    {
        var psi = new ProcessStartInfo(exe, string.Join(" ", args.Select(QuoteArg)))
        {
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardOutput = true, RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8,
        };
        using (var p = Process.Start(psi))
        {
            var errTask = p.StandardError.ReadToEndAsync();
            stdout = p.StandardOutput.ReadToEnd();
            p.WaitForExit(120000);
            stderr = errTask.Result;
            return p.HasExited ? p.ExitCode : -1;
        }
    }

    // Standard Windows command-line quoting (CommandLineToArgvW rules).
    static string QuoteArg(string a)
    {
        if (a.Length > 0 && a.IndexOfAny(new[] { ' ', '\t', '\n', '\v', '"' }) < 0) return a;
        var sb = new StringBuilder("\"");
        for (int i = 0; i < a.Length; i++)
        {
            int bs = 0;
            while (i < a.Length && a[i] == '\\') { bs++; i++; }
            if (i == a.Length) { sb.Append('\\', bs * 2); break; }
            if (a[i] == '"') sb.Append('\\', bs * 2 + 1).Append('"');
            else sb.Append('\\', bs).Append(a[i]);
        }
        return sb.Append('"').ToString();
    }

    static string ExtractError(string json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        try
        {
            var o = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(json);
            object e; if (o.TryGetValue("error", out e) && e is Dictionary<string, object>)
            {
                object m; if (((Dictionary<string, object>)e).TryGetValue("message", out m)) return Convert.ToString(m);
            }
        }
        catch { }
        return null;
    }

    static string ExtractField(string json, string key)
    {
        try
        {
            var o = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(json);
            object v; return o.TryGetValue(key, out v) ? Convert.ToString(v) : null;
        }
        catch { return null; }
    }

    static string Trim(string s) { s = (s ?? "").Replace("\r", " ").Replace("\n", " "); return s.Length > 500 ? s.Substring(0, 500) : s; }
    static void Log(string s) { try { File.AppendAllText(LogPath, DateTime.Now.ToString("s") + " " + s + Environment.NewLine); } catch { } }
    static void Fail(string s) { MessageBox.Show(s, Title, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
}

// ---------- minimal MIME parser ----------
class MimePart
{
    public List<KeyValuePair<string, string>> Headers = new List<KeyValuePair<string, string>>();
    public byte[] Body;
    public List<MimePart> Children = new List<MimePart>();

    static readonly Encoding Latin1 = Encoding.GetEncoding(28591);

    public string RawHeader(string name)
    {
        foreach (var h in Headers) if (string.Equals(h.Key, name, StringComparison.OrdinalIgnoreCase)) return h.Value;
        return null;
    }
    public string Header(string name) { var v = RawHeader(name); return v == null ? null : DecodeWords(v).Trim(); }

    public string ContentType { get { return ((RawHeader("Content-Type") ?? "text/plain").Split(';')[0]).Trim().ToLowerInvariant(); } }
    public string Param(string header, string param)
    {
        var v = RawHeader(header); if (v == null) return null;
        var m = Regex.Match(v, @"(?:^|;)\s*" + Regex.Escape(param) + @"\s*=\s*(?:""([^""]*)""|([^;\s]+))", RegexOptions.IgnoreCase);
        return m.Success ? (m.Groups[1].Success ? m.Groups[1].Value : m.Groups[2].Value) : null;
    }

    public static MimePart Parse(byte[] data)
    {
        var part = new MimePart();
        // Header block ends at the first empty line.
        int bodyStart = data.Length, i = 0;
        if (data.Length >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF) i = 3; // skip UTF-8 BOM
        var headerText = new StringBuilder();
        while (i < data.Length)
        {
            int eol = Array.IndexOf(data, (byte)'\n', i);
            int end = eol < 0 ? data.Length : eol;
            int len = end - i; if (len > 0 && data[end - 1] == '\r') len--;
            if (len == 0) { bodyStart = eol < 0 ? data.Length : eol + 1; break; }
            headerText.Append(Latin1.GetString(data, i, len)).Append('\n');
            i = eol < 0 ? data.Length : eol + 1;
            if (eol < 0) bodyStart = data.Length;
        }
        string cur = null;
        foreach (var line in headerText.ToString().Split('\n'))
        {
            if (line.Length == 0) continue;
            if ((line[0] == ' ' || line[0] == '\t') && cur != null) { cur += " " + line.Trim(); continue; }
            if (cur != null) part.AddHeader(cur);
            cur = line;
        }
        if (cur != null) part.AddHeader(cur);

        part.Body = new byte[data.Length - bodyStart];
        Buffer.BlockCopy(data, bodyStart, part.Body, 0, part.Body.Length);

        if (part.ContentType.StartsWith("multipart/"))
        {
            string boundary = part.Param("Content-Type", "boundary");
            if (!string.IsNullOrEmpty(boundary)) part.Children = SplitMultipart(part.Body, boundary);
        }
        else if (part.ContentType == "message/rfc822")
        {
            part.Children.Add(Parse(part.DecodedBytes()));
        }
        return part;
    }

    void AddHeader(string line)
    {
        int c = line.IndexOf(':');
        if (c > 0) Headers.Add(new KeyValuePair<string, string>(line.Substring(0, c).Trim(), line.Substring(c + 1).Trim()));
    }

    static List<MimePart> SplitMultipart(byte[] body, string boundary)
    {
        var parts = new List<MimePart>();
        string text = Latin1.GetString(body); // byte-preserving
        string delim = "--" + boundary;
        var segments = new List<string>();
        int pos = text.IndexOf(delim, StringComparison.Ordinal);
        while (pos >= 0)
        {
            int lineEnd = text.IndexOf('\n', pos);
            if (lineEnd < 0) break;
            if (text.Substring(pos + delim.Length).StartsWith("--")) break;
            int next = text.IndexOf("\n" + delim, lineEnd, StringComparison.Ordinal);
            int segEnd = next < 0 ? text.Length : next;
            string seg = text.Substring(lineEnd + 1, segEnd - lineEnd - 1);
            if (seg.EndsWith("\r")) seg = seg.Substring(0, seg.Length - 1);
            segments.Add(seg);
            pos = next < 0 ? -1 : next + 1;
        }
        foreach (var s in segments) parts.Add(Parse(Latin1.GetBytes(s)));
        return parts;
    }

    public byte[] DecodedBytes()
    {
        string cte = (RawHeader("Content-Transfer-Encoding") ?? "").Trim().ToLowerInvariant();
        if (cte == "base64")
        {
            string b64 = Regex.Replace(Latin1.GetString(Body), @"[^A-Za-z0-9+/=]", "");
            b64 = b64.TrimEnd('=');
            b64 = b64.PadRight(b64.Length + (4 - b64.Length % 4) % 4, '=');
            try { return Convert.FromBase64String(b64); } catch { return Body; }
        }
        if (cte == "quoted-printable") return DecodeQP(Latin1.GetString(Body), false);
        return Body;
    }

    public string DecodedText()
    {
        return GetEnc(Param("Content-Type", "charset")).GetString(DecodedBytes());
    }

    // Prefer text/plain anywhere in the tree, then fall back to text/html stripped to text.
    public string FindText()
    {
        var plain = Find(p => p.ContentType == "text/plain" && !p.IsAttachment());
        if (plain != null) return plain.DecodedText();
        var html = Find(p => p.ContentType == "text/html" && !p.IsAttachment());
        if (html != null) return HtmlToText(html.DecodedText());
        return null;
    }

    bool IsAttachment() { return (RawHeader("Content-Disposition") ?? "").Trim().StartsWith("attachment", StringComparison.OrdinalIgnoreCase); }

    MimePart Find(Func<MimePart, bool> pred)
    {
        if (Children.Count == 0) return pred(this) ? this : null;
        foreach (var c in Children) { var r = c.Find(pred); if (r != null) return r; }
        return null;
    }

    static string HtmlToText(string html)
    {
        string s = Regex.Replace(html, @"<(script|style|head)[^>]*>.*?</\1>", "", RegexOptions.Singleline | RegexOptions.IgnoreCase);
        s = Regex.Replace(s, @"<br\s*/?>|</p>|</div>|</tr>|</h\d>|</li>", "\n", RegexOptions.IgnoreCase);
        s = Regex.Replace(s, @"<[^>]+>", "");
        s = WebUtility.HtmlDecode(s);
        s = Regex.Replace(s, @"[ \t\u00A0]+", " ");
        s = Regex.Replace(s, @"\n\s*\n\s*\n+", "\n\n");
        return s.Trim();
    }

    static Encoding GetEnc(string charset)
    {
        if (string.IsNullOrWhiteSpace(charset)) return Encoding.UTF8;
        try { return Encoding.GetEncoding(charset.Trim().Trim('"')); } catch { return Encoding.UTF8; }
    }

    static byte[] DecodeQP(string s, bool underscoreIsSpace)
    {
        var o = new List<byte>(s.Length);
        for (int i = 0; i < s.Length; i++)
        {
            char c = s[i];
            if (c == '=')
            {
                if (i + 2 < s.Length && IsHex(s[i + 1]) && IsHex(s[i + 2]))
                { o.Add(Convert.ToByte(s.Substring(i + 1, 2), 16)); i += 2; continue; }
                // soft line break
                if (i + 1 < s.Length && s[i + 1] == '\n') { i += 1; continue; }
                if (i + 2 < s.Length && s[i + 1] == '\r' && s[i + 2] == '\n') { i += 2; continue; }
                o.Add((byte)c);
            }
            else if (underscoreIsSpace && c == '_') o.Add((byte)' ');
            else o.Add((byte)c);
        }
        return o.ToArray();
    }
    static bool IsHex(char c) { return Uri.IsHexDigit(c); }

    // RFC 2047 encoded words; header bytes were read as Latin-1, so raw 8-bit UTF-8 headers are repaired too.
    static string DecodeWords(string v)
    {
        // Raw 8-bit header (non-RFC2047): reinterpret as UTF-8 when valid.
        if (v.Any(ch => ch > 127))
        {
            var bytes = Latin1.GetBytes(v);
            try { v = new UTF8Encoding(false, true).GetString(bytes); } catch { }
        }
        // Whitespace between adjacent encoded words is dropped.
        v = Regex.Replace(v, @"(\?=)\s+(=\?)", "$1$2");
        return Regex.Replace(v, @"=\?([^?]+)\?([BbQq])\?([^?]*)\?=", m =>
        {
            var enc = GetEnc(m.Groups[1].Value.Split('*')[0]);
            try
            {
                byte[] b = m.Groups[2].Value.ToUpperInvariant() == "B"
                    ? Convert.FromBase64String(m.Groups[3].Value.PadRight(m.Groups[3].Value.Length + (4 - m.Groups[3].Value.Length % 4) % 4, '='))
                    : DecodeQP(m.Groups[3].Value, true);
                return enc.GetString(b);
            }
            catch { return m.Value; }
        });
    }
}
