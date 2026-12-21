import HoustonChatUI
import HoustonChatEngine
import AppKit
import Foundation

// Sharing a document (2026-11-17): a read-only SNAPSHOT published to
// `https://docs.gohouston.live/<id>`. Not a tunnel — the copy is stored
// and served by the relay (`docs.go` in `~/Apps/houston-relay`, the
// same Hetzner box as the dev-server share links), so the link works
// with this Mac asleep. Houston renders the markdown to HTML here
// (`DocHTML`, off the same block model the editor uses, so the page
// matches the editor) and uploads it with its pictures. Republishing
// keeps the link, and links never expire.
//
// FREE for every user: no account, no Pro token. Each install makes a
// random secret on first use (`installSecret`); the relay stores only
// its hash, and only that install can update or remove what it shared.
//
// The relay treats the HTML as untrusted (no scripts, no forms), and
// `DocHTML` only ever emits escaped text inside tags it writes itself:
// raw HTML in a document is shown as text, never passed through.

enum DocHTML {
    struct Asset: Sendable {
        let name: String
        let type: String
        let data: Data
    }

    /// Per-picture and whole-upload ceilings; a picture over them is
    /// left out (its alt text shows instead).
    /// (The relay takes 16 MB a request, and pictures travel base64.)
    static let maxAssetBytes = 4 << 20
    static let maxTotalBytes = 10 << 20
    /// The relay swaps this for the picture's real address.
    static let assetScheme = "houston-asset:"

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Only links a reader can safely follow.
    static func safeHref(_ link: String) -> String? {
        let lower = link.lowercased()
        guard lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("mailto:") else { return nil }
        return link
    }

    static func inline(_ runs: [DocRun]) -> String {
        var out = ""
        for run in MarkdownDocument.mergeRuns(runs) {
            var text = escape(run.text)
                .replacingOccurrences(of: String(MarkdownDocument.hardBreak), with: "<br>")
            if run.style.contains(.code) { text = "<code>" + text + "</code>" }
            if run.style.contains(.bold) { text = "<strong>" + text + "</strong>" }
            if run.style.contains(.italic) { text = "<em>" + text + "</em>" }
            if run.style.contains(.strike) { text = "<s>" + text + "</s>" }
            if let link = run.link, let href = safeHref(link) {
                text = "<a href=\"" + escape(href) + "\" target=\"_blank\" rel=\"noopener noreferrer nofollow\">"
                    + text + "</a>"
            }
            out += text
        }
        return out
    }

    /// Blocks → the page body, plus the local pictures it refers to.
    static func render(_ blocks: [DocBlock], baseDirectory: String) -> (html: String, assets: [Asset]) {
        var out: [String] = []
        var assets: [Asset] = []
        var total = 0
        var lists: [String] = []   // open list tags, outermost first
        var listIsTodo: [Bool] = []  // parallel: is that list a to-do list

        func closeLists(to depth: Int = 0) {
            while lists.count > depth {
                out.append("</li></" + lists.removeLast() + ">")
                listIsTodo.removeLast()
            }
        }
        func open(_ tag: String, todo: Bool) {
            out.append(todo ? "<ul class=\"todo\">" : "<" + tag + ">")
            lists.append(tag)
            listIsTodo.append(todo)
        }

        var index = 0
        while index < blocks.count {
            let block = blocks[index]
            index += 1

            if let depth = block.kind.listDepth {
                var tag = "ul"
                var todo = false
                var done = false
                switch block.kind {
                case .numbered: tag = "ol"
                case let .todo(checked, _): todo = true; done = checked
                default: break
                }
                // Lists are told apart by tag + todo-ness; a change at
                // the same depth closes one list and opens the next.
                let key = todo ? "ul" : tag
                closeLists(to: depth + 1)
                if lists.count == depth + 1 {
                    let sameList = lists.last == key && listIsTodo.last == todo
                    if sameList {
                        out.append("</li>")
                    } else {
                        out.append("</li></" + lists.removeLast() + ">")
                        listIsTodo.removeLast()
                    }
                }
                while lists.count < depth + 1 { open(key, todo: todo) }
                let body = inline(block.runs)
                out.append(todo
                    ? "<li" + (done ? " class=\"done\"" : "") + "><span>" + body + "</span>"
                    : "<li>" + body)
                continue
            }
            closeLists()

            switch block.kind {
            case .paragraph:
                out.append("<p>" + inline(block.runs) + "</p>")
            case let .heading(n):
                let level = min(max(n, 1), 6)
                out.append("<h\(level)>" + inline(block.runs) + "</h\(level)>")
            case .quote:
                out.append("<blockquote>" + inline(block.runs) + "</blockquote>")
            case let .callout(type):
                out.append("<div class=\"callout " + type.lowercased() + "\"><span class=\"ico\">"
                    + DocBlockKind.calloutIcon(type) + "</span><div><p>" + inline(block.runs) + "</p></div></div>")
            case .code, .raw:
                // Raw HTML in the file is shown as text, never run.
                out.append("<pre><code>" + escape(block.plainText) + "</code></pre>")
            case .rule:
                out.append("<hr>")
            case let .image(src, alt):
                if let href = safeHref(src), !href.lowercased().hasPrefix("mailto:") {
                    out.append("<img src=\"" + escape(href) + "\" alt=\"" + escape(alt) + "\">")
                } else if let asset = loadAsset(src, baseDirectory: baseDirectory, index: assets.count + 1),
                          total + asset.data.count <= maxTotalBytes {
                    total += asset.data.count
                    assets.append(asset)
                    out.append("<img src=\"" + assetScheme + asset.name + "\" alt=\"" + escape(alt) + "\">")
                } else if !alt.isEmpty {
                    out.append("<p><em>" + escape(alt) + "</em></p>")
                }
            case let .cell(table, _, _, _, _):
                var cells = [block]
                while index < blocks.count, case let .cell(next, _, _, _, _) = blocks[index].kind, next == table {
                    cells.append(blocks[index])
                    index += 1
                }
                out.append(tableHTML(cells))
            case .bullet, .numbered, .todo:
                break
            }
        }
        closeLists()
        return (out.joined(separator: "\n"), assets)
    }

    private static func tableHTML(_ cells: [DocBlock]) -> String {
        var grid: [Int: [Int: DocBlock]] = [:]
        var cols = 1
        var specs: [Int: String] = [:]
        for block in cells {
            guard case let .cell(_, row, col, n, align) = block.kind else { continue }
            grid[row, default: [:]][col] = block
            cols = max(cols, n, col + 1)
            specs[col] = align
        }
        func alignCSS(_ col: Int) -> String {
            switch DocColumn.letter(specs[col] ?? "n") {
            case "c": " style=\"text-align:center\""
            case "r": " style=\"text-align:right\""
            default: ""
            }
        }
        var html = "<div class=\"table\"><table>"
        let widths = (0..<cols).map { DocColumn.width(specs[$0] ?? "n") }
        if widths.allSatisfy({ $0 > 0 }) {
            html += "<colgroup>"
            for width in widths {
                let percent = String(format: "%.1f", Double(width) / 10)
                html += "<col style=\"width:" + percent + "%\">"
            }
            html += "</colgroup>"
        }
        for (i, row) in grid.keys.sorted().enumerated() {
            let tag = i == 0 ? "th" : "td"
            if i == 0 { html += "<thead>" } else if i == 1 { html += "<tbody>" }
            html += "<tr>"
            for col in 0..<cols {
                let body: String = inline(grid[row]?[col]?.runs ?? [])
                html += "<" + tag + alignCSS(col) + ">"
                html += body
                html += "</" + tag + ">"
            }
            html += "</tr>"
            if i == 0 { html += "</thead>" }
        }
        if grid.count > 1 { html += "</tbody>" }
        return html + "</table></div>"
    }

    private static func loadAsset(_ src: String, baseDirectory: String, index: Int) -> Asset? {
        let clean = src.removingPercentEncoding ?? src
        let path: String
        if clean.hasPrefix("/") { path = clean }
        else if clean.hasPrefix("~") { path = (clean as NSString).expandingTildeInPath }
        else { path = (baseDirectory as NSString).appendingPathComponent(clean) }
        guard var data = FileManager.default.contents(atPath: path) else { return nil }
        var ext = (path as NSString).pathExtension.lowercased()
        let types = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp"]
        if types[ext] == nil {
            // Anything else the system can read (HEIC, TIFF…) goes up as PNG.
            guard let rep = NSBitmapImageRep(data: data),
                  let png = rep.representation(using: .png, properties: [:]) else { return nil }
            data = png
            ext = "png"
        }
        guard data.count <= maxAssetBytes, let type = types[ext] else { return nil }
        return Asset(name: "img\(index)." + ext, type: type, data: data)
    }
}

@MainActor
final class DocShareStore: ObservableObject {
    static let shared = DocShareStore()

    struct Share: Codable, Equatable {
        /// Houston's stable name for the document on the relay — it
        /// survives renames and republishes, so the link does too.
        var key: String
        var url: String
        var updated: Date
    }

    enum Failure: Error, Equatable {
        case rejected
        case unsupported
        case tooLarge
        case tooMany
        case rateLimited
        case blocked
        case unreadable
        case network(String)

        var message: String {
            switch self {
            case .rejected: "The share service did not accept this copy of Houston."
            case .unsupported: "The share service isn't available yet."
            case .tooLarge: "This document is too large to share. Try fewer or smaller pictures."
            case .tooMany: "You've reached the limit of shared documents. Stop sharing one first."
            case .rateLimited: "Too many shares in a short time. Try again in a moment."
            case .blocked: "This shared document was taken down."
            case .unreadable: "The document could not be read."
            case let .network(detail): "Could not reach the share service. " + detail
            }
        }
    }

    /// Published documents, by file path.
    @Published private(set) var shares: [String: Share] = [:]
    @Published private(set) var busy: Set<String> = []

    private static var storePath: String {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Houston")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("doc-shares.json").path
    }

    /// The share service; `HOUSTON_DOCS_BASE` points a dev build at a
    /// local `houston-relay serve-local` (http://localhost:8787).
    nonisolated static var base: String {
        ProcessInfo.processInfo.environment["HOUSTON_DOCS_BASE"] ?? "https://docs.gohouston.live"
    }

    /// This install's identity to the share service: 48 random
    /// characters, made on first use, kept user-only on disk. Losing it
    /// only means old links can no longer be updated or removed from
    /// here.
    nonisolated static func installSecret() -> String {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Houston")
        let file = dir.appendingPathComponent("share-identity").path
        if let saved = try? String(contentsOfFile: file, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), saved.count >= 32 {
            return saved
        }
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        var generator = SystemRandomNumberGenerator()
        let secret = String((0..<48).map { _ in alphabet.randomElement(using: &generator)! })
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: file, contents: Data(secret.utf8), attributes: [.posixPermissions: 0o600]
        )
        return secret
    }

    init() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = FileManager.default.contents(atPath: Self.storePath),
           let saved = try? decoder.decode([String: Share].self, from: data) {
            shares = saved
        }
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(shares) else { return }
        try? data.write(to: URL(fileURLWithPath: Self.storePath), options: .atomic)
    }

    func share(for path: String) -> Share? { shares[path] }

    /// A renamed file keeps its link.
    func moved(from old: String, to new: String) {
        guard let share = shares.removeValue(forKey: old) else { return }
        shares[new] = share
        persist()
    }

    /// Publishes (or republishes) the file as it is on disk. Returns the link.
    func publish(_ path: String, secret: String? = nil) async -> Result<String, Failure> {
        let token = secret ?? Self.installSecret()
        guard !busy.contains(path) else { return .failure(.network("Already publishing.")) }
        busy.insert(path)
        defer { busy.remove(path) }
        let key = shares[path]?.key ?? UUID().uuidString.lowercased()
        let result = await Self.upload(path: path, key: key, token: token)
        if case let .success(url) = result {
            shares[path] = Share(key: key, url: url, updated: Date())
            persist()
        }
        return result
    }

    /// Takes the link down. nil = gone (or was never published).
    func unpublish(_ path: String, secret: String? = nil) async -> Failure? {
        guard let share = shares[path] else { return nil }
        let token = secret ?? Self.installSecret()
        busy.insert(path)
        defer { busy.remove(path) }
        guard var parts = URLComponents(string: Self.base + "/api/docs") else { return .network("") }
        parts.queryItems = [URLQueryItem(name: "key", value: share.key)]
        var request = URLRequest(url: parts.url!)
        request.httpMethod = "DELETE"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let failure = Self.failure(for: response, body: data) { return failure }
        } catch {
            return .network(error.localizedDescription)
        }
        shares.removeValue(forKey: path)
        persist()
        return nil
    }

    private nonisolated static func failure(for response: URLResponse, body: Data) -> Failure? {
        guard let http = response as? HTTPURLResponse else { return .network("") }
        if (200..<300).contains(http.statusCode) { return nil }
        // The service names its refusals: {"error": "too_many"} and so on.
        let code = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["error"] as? String
        switch (http.statusCode, code) {
        case (_, "too_large"), (413, _): return .tooLarge
        case (_, "too_many"): return .tooMany
        case (_, "rate_limited"), (429, _): return .rateLimited
        case (_, "blocked"): return .blocked
        case (401, _), (403, _): return .rejected
        case (404, _), (405, _): return .unsupported
        default: return .network("The service answered \(http.statusCode).")
        }
    }

    private nonisolated static func upload(path: String, key: String, token: String) async -> Result<String, Failure> {
        guard let markdown = try? String(contentsOfFile: path, encoding: .utf8) else { return .failure(.unreadable) }
        let rendered = DocHTML.render(
            MarkdownDocument.parse(markdown),
            baseDirectory: (path as NSString).deletingLastPathComponent
        )
        let body: [String: Any] = [
            "key": key,
            "title": ((path as NSString).lastPathComponent as NSString).deletingPathExtension,
            "html": rendered.html,
            "assets": rendered.assets.map {
                ["name": $0.name, "type": $0.type, "data": $0.data.base64EncodedString()]
            },
        ]
        guard let url = URL(string: base + "/api/docs"),
              let payload = try? JSONSerialization.data(withJSONObject: body) else { return .failure(.unreadable) }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60
        do {
            let (data, response) = try await URLSession.shared.upload(for: request, from: payload)
            if let failure = failure(for: response, body: data) { return .failure(failure) }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let link = json["url"] as? String else { return .failure(.unsupported) }
            return .success(link)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }
}
