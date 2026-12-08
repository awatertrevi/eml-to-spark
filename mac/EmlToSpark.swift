// EmlToSpark for macOS: opens an .eml file as a new Spark draft.
//
// - An .eml marked as unsent ("X-Unsent: 1", what applications write when they prepare a mail for you)
//   becomes that draft: recipients, subject, body and attachments are taken over as they are.
// - Any other .eml becomes a forward-style draft with the original .eml attached (same as the Windows helper).
//
// Usage:  EmlToSpark.app is registered as the handler for .eml files (see install.sh).
//         EmlToSpark --preview <file.eml> [out.txt]   show what would be drafted, without calling Spark
//         EmlToSpark --register                        make this app the default for .eml files
// Build:  swiftc -swift-version 5 -O -o EmlToSpark mac/EmlToSpark.swift
import AppKit
import UniformTypeIdentifiers

let appTitle = "EML to Spark"
let sparkBundleID = "com.readdle.SparkDesktop"
let maxBodyChars = 20000        // quoted text in a forward-style draft
let maxHtmlChars = 200_000      // HTML taken over as is; larger bodies fall back to text
let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/EmlToSpark.log")

// MARK: - Small helpers

func latin1(_ bytes: [UInt8]) -> String { String(bytes: bytes, encoding: .isoLatin1) ?? "" }
func latin1Bytes(_ s: String) -> [UInt8] { s.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) } }

func encoding(named charset: String?) -> String.Encoding {
    let name = (charset ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
    if name.isEmpty { return .utf8 }
    let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
    if cf == kCFStringEncodingInvalidId { return .utf8 }
    return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
}

func decodeText(_ bytes: [UInt8], charset: String?) -> String {
    if let s = String(bytes: bytes, encoding: encoding(named: charset)) { return s }
    return String(decoding: bytes, as: UTF8.self) // lossy, never fails
}

/// Regex replace with a closure; groups[0] is the whole match, unmatched groups are nil.
func replace(_ pattern: String, in s: String, options: NSRegularExpression.Options = [], _ transform: ([String?]) -> String) -> String {
    guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return s }
    let ns = s as NSString
    var out = "", last = 0
    for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
        out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
        out += transform((0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)) })
        last = m.range.location + m.range.length
    }
    return out + ns.substring(from: last)
}

func replace(_ pattern: String, in s: String, with template: String, options: NSRegularExpression.Options = []) -> String {
    guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return s }
    return re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
}

func matches(_ pattern: String, _ s: String) -> Bool {
    s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
}

func find(_ needle: [UInt8], in hay: [UInt8], from start: Int) -> Int? {
    guard !needle.isEmpty, hay.count >= needle.count, start <= hay.count - needle.count else { return nil }
    let first = needle[0]
    var i = max(start, 0)
    let last = hay.count - needle.count
    while i <= last {
        if hay[i] == first {
            var j = 1
            while j < needle.count && hay[i + j] == needle[j] { j += 1 }
            if j == needle.count { return i }
        }
        i += 1
    }
    return nil
}

func decodeQP(_ bytes: [UInt8], underscoreIsSpace: Bool) -> [UInt8] {
    func hex(_ b: UInt8) -> UInt8? {
        switch b {
        case 48...57: return b - 48
        case 65...70: return b - 55
        case 97...102: return b - 87
        default: return nil
        }
    }
    var out = [UInt8](); out.reserveCapacity(bytes.count)
    var i = 0
    while i < bytes.count {
        let c = bytes[i]
        if c == UInt8(ascii: "=") {
            if i + 2 < bytes.count, let h = hex(bytes[i + 1]), let l = hex(bytes[i + 2]) { out.append(h << 4 | l); i += 3; continue }
            // soft line break
            if i + 1 < bytes.count, bytes[i + 1] == 10 { i += 2; continue }
            if i + 2 < bytes.count, bytes[i + 1] == 13, bytes[i + 2] == 10 { i += 3; continue }
            out.append(c)
        } else if underscoreIsSpace && c == UInt8(ascii: "_") {
            out.append(32)
        } else {
            out.append(c)
        }
        i += 1
    }
    return out
}

func decodeBase64(_ s: String) -> [UInt8]? {
    var b64 = replace("[^A-Za-z0-9+/]", in: s, with: "")
    b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
    return Data(base64Encoded: b64).map { [UInt8]($0) }
}

/// RFC 2047 encoded words; header bytes were read as Latin-1, so raw 8-bit UTF-8 headers are repaired too.
func decodeWords(_ value: String) -> String {
    var v = value
    if v.unicodeScalars.contains(where: { $0.value > 127 }), let utf8 = String(bytes: latin1Bytes(v), encoding: .utf8) { v = utf8 }
    v = replace(#"(\?=)\s+(=\?)"#, in: v, with: "$1$2") // whitespace between adjacent encoded words is dropped
    return replace(#"=\?([^?]+)\?([BbQq])\?([^?]*)\?="#, in: v) { g in
        let charset = g[1]!.components(separatedBy: "*")[0]
        let bytes = g[2]!.uppercased() == "B" ? decodeBase64(g[3]!) : decodeQP(latin1Bytes(g[3]!), underscoreIsSpace: true)
        guard let b = bytes else { return g[0]! }
        return decodeText(b, charset: charset)
    }
}

func htmlDecode(_ s: String) -> String {
    let named: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "euro": "€",
                                   "copy": "©", "reg": "®", "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘", "rsquo": "’",
                                   "ldquo": "“", "rdquo": "”", "eacute": "é", "egrave": "è", "euml": "ë", "iuml": "ï", "ouml": "ö",
                                   "uuml": "ü", "auml": "ä", "ccedil": "ç", "agrave": "à", "oacute": "ó", "aacute": "á"]
    return replace(#"&(#[xX]?[0-9A-Fa-f]+|[A-Za-z]+);"#, in: s) { g in
        let e = g[1]!
        if e.hasPrefix("#") {
            let isHex = e.dropFirst().lowercased().hasPrefix("x")
            let digits = String(isHex ? e.dropFirst(2) : e.dropFirst())
            if let n = UInt32(digits, radix: isHex ? 16 : 10), let u = Unicode.Scalar(n) { return String(Character(u)) }
            return g[0]!
        }
        return named[e] ?? named[e.lowercased()] ?? g[0]!
    }
}

func htmlEscape(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
}

func htmlToText(_ html: String) -> String {
    var s = replace(#"<(script|style|head)[^>]*>.*?</\1>"#, in: html, with: "", options: [.dotMatchesLineSeparators, .caseInsensitive])
    s = replace(#"<br\s*/?>|</p>|</div>|</tr>|</h\d>|</li>"#, in: s, with: "\n", options: .caseInsensitive)
    s = replace("<[^>]+>", in: s, with: "")
    s = htmlDecode(s)
    s = replace(#"[ \t\x{00A0}]+"#, in: s, with: " ")
    s = replace(#"\n\s*\n\s*\n+"#, in: s, with: "\n\n")
    return s.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Keep the text literal: escape characters markdown would otherwise interpret.
func escapeMd(_ s: String) -> String { replace(#"([\\`*_\[\]<>#|~])"#, in: s, with: #"\\$1"#) }

func lines(_ text: String) -> [String] {
    text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
}

// MARK: - Minimal MIME parser

final class MimePart {
    var headers: [(name: String, value: String)] = []
    var body: [UInt8] = []
    var children: [MimePart] = []

    func rawHeader(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
    func header(_ name: String) -> String? {
        rawHeader(name).map { decodeWords($0).trimmingCharacters(in: .whitespaces) }
    }

    var contentType: String {
        (rawHeader("Content-Type") ?? "text/plain").components(separatedBy: ";")[0].trimmingCharacters(in: .whitespaces).lowercased()
    }

    func param(_ header: String, _ name: String) -> String? {
        guard let v = rawHeader(header) else { return nil }
        let n = NSRegularExpression.escapedPattern(for: name)
        var found: String?
        _ = replace("(?:^|;)\\s*" + n + "\\s*=\\s*(?:\"([^\"]*)\"|([^;\\s]+))", in: v, options: .caseInsensitive) { g in
            if found == nil { found = g[1] ?? g[2] }
            return ""
        }
        return found
    }

    /// Parameter that may be RFC 2231 encoded (name*=charset''value, optionally split as name*0*, name*1*, ...).
    func extendedParam(_ header: String, _ name: String) -> String? {
        guard let v = rawHeader(header) else { return nil }
        let n = NSRegularExpression.escapedPattern(for: name)
        var pieces: [(index: Int, encoded: Bool, value: String)] = []
        _ = replace("(?:^|;)\\s*" + n + "\\*(\\d+)?(\\*)?\\s*=\\s*(?:\"([^\"]*)\"|([^;\\s]+))", in: v, options: .caseInsensitive) { g in
            pieces.append((Int(g[1] ?? "0") ?? 0, g[2] != nil || g[1] == nil, g[3] ?? g[4] ?? ""))
            return ""
        }
        if pieces.isEmpty { return param(header, name).map(decodeWords) }
        pieces.sort { $0.index < $1.index }
        var charset = "utf-8"
        var bytes = [UInt8]()
        for (i, p) in pieces.enumerated() {
            var value = p.value
            if p.encoded {
                if i == 0, let r = value.range(of: "'[^']*'", options: .regularExpression) {
                    charset = String(value[..<r.lowerBound])
                    value = String(value[r.upperBound...])
                }
                bytes += decodeQP(latin1Bytes(value.replacingOccurrences(of: "%", with: "=")), underscoreIsSpace: false)
            } else {
                bytes += latin1Bytes(value)
            }
        }
        return decodeText(bytes, charset: charset)
    }

    var filename: String? {
        let n = extendedParam("Content-Disposition", "filename") ?? extendedParam("Content-Type", "name")
        return (n?.isEmpty ?? true) ? nil : n
    }

    var isAttachment: Bool {
        (rawHeader("Content-Disposition") ?? "").trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment")
    }

    static func parse(_ data: [UInt8]) -> MimePart {
        let part = MimePart()
        // Header block ends at the first empty line.
        var i = 0, bodyStart = data.count
        if data.count >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF { i = 3 } // skip UTF-8 BOM
        var headerLines = [String]()
        while i < data.count {
            let eol = data[i...].firstIndex(of: 10)
            let end = eol ?? data.count
            var len = end - i
            if len > 0 && data[end - 1] == 13 { len -= 1 }
            if len == 0 { bodyStart = eol.map { $0 + 1 } ?? data.count; break }
            headerLines.append(latin1(Array(data[i..<(i + len)])))
            i = eol.map { $0 + 1 } ?? data.count
        }
        var cur: String?
        for line in headerLines {
            if let c = cur, line.hasPrefix(" ") || line.hasPrefix("\t") { cur = c + " " + line.trimmingCharacters(in: .whitespaces); continue }
            if let c = cur { part.addHeader(c) }
            cur = line
        }
        if let c = cur { part.addHeader(c) }

        part.body = Array(data[bodyStart...])

        if part.contentType.hasPrefix("multipart/") {
            if let boundary = part.param("Content-Type", "boundary"), !boundary.isEmpty {
                part.children = splitMultipart(part.body, boundary)
            }
        } else if part.contentType == "message/rfc822" {
            part.children.append(parse(part.decodedBytes()))
        }
        return part
    }

    private func addHeader(_ line: String) {
        guard let c = line.firstIndex(of: ":"), c != line.startIndex else { return }
        headers.append((line[..<c].trimmingCharacters(in: .whitespaces), line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)))
    }

    private static func splitMultipart(_ body: [UInt8], _ boundary: String) -> [MimePart] {
        var parts = [MimePart]()
        let delim = latin1Bytes("--" + boundary)
        let nextDelim = [UInt8(10)] + delim
        var pos = find(delim, in: body, from: 0)
        while let p = pos {
            let after = p + delim.count
            if after + 1 < body.count && body[after] == 45 && body[after + 1] == 45 { break } // closing delimiter
            guard let lineEnd = body[p...].firstIndex(of: 10) else { break }
            let next = find(nextDelim, in: body, from: lineEnd)
            var segEnd = next ?? body.count
            let segStart = min(lineEnd + 1, segEnd)
            if segEnd > segStart && body[segEnd - 1] == 13 { segEnd -= 1 }
            parts.append(parse(Array(body[segStart..<segEnd])))
            pos = next.map { $0 + 1 }
        }
        return parts
    }

    func decodedBytes() -> [UInt8] {
        let cte = (rawHeader("Content-Transfer-Encoding") ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if cte == "base64" { return decodeBase64(latin1(body)) ?? body }
        if cte == "quoted-printable" { return decodeQP(body, underscoreIsSpace: false) }
        return body
    }

    func decodedText() -> String { decodeText(decodedBytes(), charset: param("Content-Type", "charset")) }

    /// First body part of the given type, skipping attachments.
    func findBody(_ type: String) -> MimePart? {
        if isAttachment { return nil }
        if children.isEmpty { return contentType == type ? self : nil }
        for c in children { if let r = c.findBody(type) { return r } }
        return nil
    }

    /// Prefer text/plain anywhere in the tree, then fall back to text/html stripped to text.
    func findText() -> String? {
        if let plain = findBody("text/plain") { return plain.decodedText() }
        if let html = findBody("text/html") { return htmlToText(html.decodedText()) }
        return nil
    }

    /// Files a prepared (unsent) message carries: attachment parts, attached messages and other named parts.
    func attachments() -> [(name: String, data: [UInt8])] {
        var out = [(name: String, data: [UInt8])]()
        func walk(_ p: MimePart, isRoot: Bool) {
            if !isRoot && p.contentType == "message/rfc822" {
                out.append((p.filename ?? "message.eml", p.decodedBytes())); return
            }
            if !p.children.isEmpty { p.children.forEach { walk($0, isRoot: false) }; return }
            if p.isAttachment || (p.filename != nil && !p.contentType.hasPrefix("multipart/")) {
                out.append((p.filename ?? "attachment", p.decodedBytes()))
            }
        }
        walk(self, isRoot: true)
        return out
    }
}

// MARK: - Draft content

struct Draft {
    var composed = false            // true: the .eml is itself the draft; false: forward-style
    var subject = ""
    var body = ""
    var to: [String] = [], cc: [String] = [], bcc: [String] = []
    var from: String?               // address only, to pick the Spark account
    var attachments: [(name: String, data: [UInt8])] = []
}

/// Splits an address header into "Name <address>" entries the Spark CLI accepts.
func addresses(_ raw: String?) -> [String] {
    guard let raw = raw else { return [] }
    var pieces = [String](), cur = "", inQuote = false, depth = 0, escaped = false
    for ch in raw {
        if escaped { cur.append(ch); escaped = false; continue }
        switch ch {
        case "\\" where inQuote: escaped = true; cur.append(ch)
        case "\"": inQuote.toggle(); cur.append(ch)
        case "<" where !inQuote: depth += 1; cur.append(ch)
        case ">" where !inQuote: depth = max(0, depth - 1); cur.append(ch)
        case ",", ";":
            if inQuote || depth > 0 { cur.append(ch) } else { pieces.append(cur); cur = "" }
        default: cur.append(ch)
        }
    }
    pieces.append(cur)
    return pieces.compactMap { piece in
        let p = piece.trimmingCharacters(in: .whitespaces)
        if p.isEmpty { return nil }
        guard let open = p.lastIndex(of: "<"), let close = p.lastIndex(of: ">"), open < close else {
            return p.contains("@") ? decodeWords(p) : nil
        }
        let address = p[p.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
        var name = decodeWords(String(p[..<open])).trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("\"") && name.hasSuffix("\"") && name.count >= 2 {
            name = String(name.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
        }
        if name.isEmpty { return address }
        return "\"" + name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\" <" + address + ">"
    }
}

func addressOnly(_ entry: String) -> String {
    guard let open = entry.lastIndex(of: "<"), let close = entry.lastIndex(of: ">"), open < close else { return entry }
    return String(entry[entry.index(after: open)..<close])
}

func isUnsent(_ msg: MimePart) -> Bool {
    (msg.rawHeader("X-Unsent") ?? "").trimmingCharacters(in: .whitespaces) == "1"
}

func buildDraft(_ msg: MimePart, emlName: String, emlData: [UInt8]) -> Draft {
    var d = Draft()
    let subject = msg.header("Subject") ?? ""
    d.from = addresses(msg.rawHeader("From")).first.map(addressOnly)

    if isUnsent(msg) {
        d.composed = true
        d.subject = subject
        d.to = addresses(msg.rawHeader("To"))
        d.cc = addresses(msg.rawHeader("Cc"))
        d.bcc = addresses(msg.rawHeader("Bcc"))
        d.body = composedBody(msg)
        d.attachments = msg.attachments()
        return d
    }

    d.subject = subject.isEmpty ? "Fwd: (no subject)" : (matches(#"^\s*(fwd?|doorst|wg)\s*:"#, subject) ? subject : "Fwd: " + subject)
    d.body = forwardBody(msg)
    d.attachments = [(emlName, emlData)]
    return d
}

/// Spark turns the markdown body into HTML and passes HTML through, so the original is handed over as one
/// HTML block on a single line: nothing in it is read as markdown.
func composedBody(_ msg: MimePart) -> String {
    if let part = msg.findBody("text/html") {
        var html = part.decodedText()
        html = replace(#"<(script|style|head|title)[^>]*>.*?</\1>"#, in: html, with: "", options: [.dotMatchesLineSeparators, .caseInsensitive])
        html = replace(#"<!--.*?-->"#, in: html, with: "", options: .dotMatchesLineSeparators)
        html = replace(#"<!doctype[^>]*>|</?(html|body)[^>]*>"#, in: html, with: "", options: .caseInsensitive)
        html = replace(#"\s+"#, in: html, with: " ").trimmingCharacters(in: .whitespaces)
        if !html.isEmpty && html.count <= maxHtmlChars { return "<div>" + html + "</div>" }
    }
    var text = (msg.findText() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if text.count > maxHtmlChars { text = String(text.prefix(maxHtmlChars)) }
    if text.isEmpty { return "" }
    return "<div>" + lines(text).map { htmlEscape($0.replacingOccurrences(of: "\t", with: "    ")) }.joined(separator: "<br>") + "</div>"
}

func forwardBody(_ msg: MimePart) -> String {
    var out = "---------- Forwarded message ----------  \n"
    for h in ["From", "Date", "Subject", "To", "Cc"] {
        if let v = msg.header(h), !v.trimmingCharacters(in: .whitespaces).isEmpty { out += "**" + h + ":** " + escapeMd(v) + "  \n" }
    }
    out += "\n"
    var text = (msg.findText() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { text = "(no readable text body; see the attached .eml)" }
    let truncated = text.count > maxBodyChars
    if truncated { text = String(text.prefix(maxBodyChars)) }
    for line in lines(text) {
        out += "> " + escapeMd(replace(#"\s+$"#, in: line, with: "")) + "  \n"
    }
    if truncated { out += "\n_(message truncated; the full original is attached)_\n" }
    return out
}

func preview(_ d: Draft) -> String {
    var out = "Mode: " + (d.composed ? "draft taken over from the .eml (X-Unsent)" : "forward with the .eml attached") + "\n"
    out += "Subject: " + d.subject + "\n"
    if !d.to.isEmpty { out += "To: " + d.to.joined(separator: ", ") + "\n" }
    if !d.cc.isEmpty { out += "Cc: " + d.cc.joined(separator: ", ") + "\n" }
    if !d.bcc.isEmpty { out += "Bcc: " + d.bcc.joined(separator: ", ") + "\n" }
    for a in d.attachments { out += "Attachment: \(a.name) (\(a.data.count) bytes)\n" }
    return out + "\n" + d.body + "\n"
}

// MARK: - Spark

func log(_ s: String) {
    let line = ISO8601DateFormatter().string(from: Date()) + " " + s + "\n"
    guard let data = line.data(using: .utf8) else { return }
    if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(data); try? h.close() }
    else { try? data.write(to: logURL) }
}

func sparkAppURL() -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: sparkBundleID) }

func sparkCLI() -> String? {
    var candidates = [String]()
    if let app = sparkAppURL() { candidates.append(app.appendingPathComponent("Contents/MacOS/SparklyRemote").path) }
    candidates += ["/usr/local/bin/spark", "/opt/homebrew/bin/spark"]
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
}

func run(_ exe: String, _ args: [String], timeout: TimeInterval = 120) -> (code: Int32, out: String, err: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    let outPipe = Pipe(), errPipe = Pipe()
    p.standardOutput = outPipe; p.standardError = errPipe; p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, "", error.localizedDescription) }
    var errData = Data()
    let group = DispatchGroup()
    DispatchQueue.global().async(group: group) { errData = errPipe.fileHandleForReading.readDataToEndOfFile() }
    let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    killer.cancel()
    group.wait()
    return (p.terminationStatus, String(decoding: outData, as: UTF8.self), String(decoding: errData, as: UTF8.self))
}

func sparkIsRunning() -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: sparkBundleID).isEmpty }

/// Spark's CLI talks to the running app; this asks it something cheap to see whether the app answers yet.
func sparkAnswers(_ cli: String) -> Bool { run(cli, ["accounts", "--json"], timeout: 15).code == 0 }

func waitUntilSparkAnswers(_ cli: String, seconds: Int) -> Bool {
    let deadline = Date().addingTimeInterval(TimeInterval(seconds))
    while Date() < deadline {
        if sparkAnswers(cli) { return true }
        Thread.sleep(forTimeInterval: 1)
    }
    return false
}

func open(_ urls: [URL], with app: URL?, activate: Bool) {
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = activate
    let done = DispatchSemaphore(value: 0)
    if let app = app, urls.isEmpty { NSWorkspace.shared.openApplication(at: app, configuration: cfg) { _, _ in done.signal() } }
    else if let app = app { NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: cfg) { _, _ in done.signal() } }
    else if let u = urls.first { NSWorkspace.shared.open(u, configuration: cfg) { _, _ in done.signal() } }
    else { return }
    _ = done.wait(timeout: .now() + 30)
}

func json(_ s: String) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
}

func errorMessage(_ s: String) -> String? { (json(s)?["error"] as? [String: Any])?["message"] as? String }

/// The Spark account that matches the sender of a prepared message, if there is one.
func account(for from: String?, cli: String) -> String? {
    guard let from = from?.lowercased(), let accounts = json(run(cli, ["accounts", "--json"], timeout: 15).out)?["accounts"] as? [[String: Any]] else { return nil }
    return accounts.compactMap { $0["email"] as? String }.first { $0.lowercased() == from }
}

func safeFileName(_ name: String, used: inout Set<String>) -> String {
    var base = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: "\0", with: "")
    base = base.trimmingCharacters(in: .whitespacesAndNewlines)
    if base.isEmpty || base == "." || base == ".." { base = "attachment" }
    var candidate = base, n = 2
    let ext = (base as NSString).pathExtension, stem = (base as NSString).deletingPathExtension
    while used.contains(candidate.lowercased()) { candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"; n += 1 }
    used.insert(candidate.lowercased())
    return candidate
}

enum Failure: Error { case message(String) }

func createDraft(fromFile path: String) throws {
    guard let data = FileManager.default.contents(atPath: path) else { throw Failure.message("Could not read this file:\n\n" + path) }
    let bytes = [UInt8](data)
    let draft = buildDraft(MimePart.parse(bytes), emlName: (path as NSString).lastPathComponent, emlData: bytes)

    guard let cli = sparkCLI() else { throw Failure.message("Could not find Spark's command-line tool. Is Spark Desktop installed?") }

    if !sparkIsRunning() {
        open([], with: sparkAppURL(), activate: false)
        if !waitUntilSparkAnswers(cli, seconds: 90) { throw Failure.message("Spark Desktop was started but did not become ready within 90 seconds.") }
    }

    // Attachments go through a temporary folder: Spark copies them into the draft, and may not be allowed to read
    // the folder the .eml came from (Downloads, Desktop).
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("EmlToSpark-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    // --opt=value, so values starting with "-" (e.g. "---------- Forwarded message") aren't parsed as options.
    var args = ["draft", "--json", "--no-signature", "--subject=" + draft.subject, "--body=" + draft.body]
    args += draft.to.map { "--to=" + $0 } + draft.cc.map { "--cc=" + $0 } + draft.bcc.map { "--bcc=" + $0 }
    var used = Set<String>()
    for a in draft.attachments {
        let file = tmp.appendingPathComponent(safeFileName(a.name, used: &used))
        try Data(a.data).write(to: file)
        args.append("--attach=" + file.path)
    }
    if draft.composed, let acc = account(for: draft.from, cli: cli) { args.append("--account=" + acc) }

    var r = run(cli, args)
    // Spark may be running but not ready yet (just started by hand): wait until it answers and try once more.
    if r.code != 0 && !sparkAnswers(cli) && waitUntilSparkAnswers(cli, seconds: 60) { r = run(cli, args) }
    let flat = (r.out + " " + r.err).replacingOccurrences(of: "\n", with: " ")
    log("\(path) | \(draft.composed ? "composed" : "forward") | exit \(r.code) | \(String(flat.prefix(500)))")

    if r.code != 0 {
        let err = errorMessage(r.out) ?? errorMessage(r.err) ?? (r.out + r.err).trimmingCharacters(in: .whitespacesAndNewlines)
        var hint = ""
        if matches("read-only|access|permission|failed to create or load draft", err) {
            hint = "\n\nSpark's CLI probably has read-only access. In Spark Desktop go to Settings > Connect AI agents " +
                   "and give the account \"triage\" access (drafting), then try again."
        }
        throw Failure.message("Spark could not create the draft:\n\n" + err + hint)
    }

    // Open the new draft by handing its link to Spark itself, so no browser gets involved.
    if let link = json(r.out)?["link"] as? String, let url = URL(string: link) {
        open([url], with: sparkAppURL(), activate: true)
    } else {
        open([], with: sparkAppURL(), activate: true)
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let queue = DispatchQueue(label: "EmlToSpark.work")
    private var seen = Set<String>()
    private var pending = 0
    var initialFiles: [String] = []

    func application(_ application: NSApplication, open urls: [URL]) { handle(urls.filter { $0.isFileURL }.map { $0.path }) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        handle(initialFiles)
        // Started without a file (double-click on the app itself): explain and quit.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if self.seen.isEmpty {
                self.alert("Open an .eml file with this app to turn it into a Spark draft.\n\nTo make it the default: select an .eml file in Finder, choose File > Get Info, pick \"EmlToSpark\" under \"Open with\" and click \"Change All\".")
                NSApp.terminate(nil)
            }
        }
    }

    private func handle(_ paths: [String]) {
        let fresh = paths.map { ($0 as NSString).standardizingPath }.filter { seen.insert($0).inserted }
        if fresh.isEmpty { return }
        pending += fresh.count
        for path in fresh {
            queue.async {
                do { try createDraft(fromFile: path) }
                catch Failure.message(let m) { DispatchQueue.main.sync { self.alert(m) } }
                catch { log("\(path) | exception | \(error)"); DispatchQueue.main.sync { self.alert("Something went wrong opening this message:\n\n" + error.localizedDescription) } }
                DispatchQueue.main.async {
                    self.pending -= 1
                    if self.pending == 0 { NSApp.terminate(nil) }
                }
            }
        }
    }

    private func alert(_ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = appTitle
        a.informativeText = text
        a.alertStyle = .warning
        a.runModal()
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())

if arguments.first == "--preview" {
    guard arguments.count >= 2, let data = FileManager.default.contents(atPath: arguments[1]) else {
        FileHandle.standardError.write(Data("Usage: EmlToSpark --preview <file.eml> [out.txt]\n".utf8)); exit(2)
    }
    let bytes = [UInt8](data)
    let text = preview(buildDraft(MimePart.parse(bytes), emlName: (arguments[1] as NSString).lastPathComponent, emlData: bytes))
    if arguments.count >= 3 { try? text.write(toFile: arguments[2], atomically: true, encoding: .utf8) } else { print(text, terminator: "") }
    exit(0)
}

if arguments.first == "--register" {
    guard let type = UTType("com.apple.mail.email") else { exit(1) }
    let done = DispatchSemaphore(value: 0)
    var failure: Error?
    NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: type) { failure = $0; done.signal() }
    _ = done.wait(timeout: .now() + 60)
    if let f = failure { FileHandle.standardError.write(Data("Could not set the default app for .eml: \(f.localizedDescription)\n".utf8)); exit(1) }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
delegate.initialFiles = arguments.filter { !$0.hasPrefix("-") }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
