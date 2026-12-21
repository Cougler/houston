import HoustonChatEngine
import AppKit
import SwiftUI

/// Pointing hand over the links in a selectable `Text`, and a click that
/// always opens them. SwiftUI draws AttributedString links but never
/// changes the cursor, and in a selectable Text the first click goes to
/// the selection layer. The same string is laid out with TextKit at the
/// view's width (same fonts, same fixed line height as
/// `selectionStable`) to find the character under the pointer.
public struct LinkInteraction: ViewModifier {
    public let text: AttributedString
    public let size: CGFloat
    public var weight: Font.Weight = .regular
    public var spacing: CGFloat = 0
    /// Held by reference and never observed: hover and layout changes
    /// re-render nothing (the pointer crosses paragraphs constantly
    /// while a chat scrolls).
    @State private var box = LinkHoverBox()
    /// The chat's working directory: relative file links resolve here.
    @Environment(\.chatProjectRoot) private var root

    @ViewBuilder
    public func body(content: Content) -> some View {
        if !BenchFlags.off.contains("links"), text.runs.contains(where: { $0.link != nil }) {
            let box = box
            content
                .background(GeometryReader { geo in
                    Color.clear
                        .onAppear { box.width = geo.size.width }
                        .onChange(of: geo.size.width) { _, new in box.width = new }
                })
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(point):
                        let on = url(at: point) != nil
                        if on {
                            NSCursor.pointingHand.set()
                        } else if box.overLink {
                            NSCursor.iBeam.set()
                        }
                        box.overLink = on
                    case .ended:
                        if box.overLink { NSCursor.arrow.set() }
                        box.overLink = false
                    }
                }
                .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                    if let link = url(at: tap.location) { LinkOpener.open(link, root: root) }
                })
                .environment(\.openURL, OpenURLAction { link in
                    LinkOpener.open(link, root: root)
                    return .handled
                })
        } else {
            content
        }
    }

    private func url(at point: CGPoint) -> URL? {
        let width = box.width
        guard width > 0 else { return nil }
        if box.layout?.width != width || box.layout?.text != text {
            box.layout = LinkLayout(text: text, size: size, weight: weight, spacing: spacing, width: width)
        }
        return box.layout?.url(at: point)
    }

    public init(text: AttributedString, size: CGFloat, weight: Font.Weight = .regular, spacing: CGFloat = 0) {
        self.text = text
        self.size = size
        self.weight = weight
        self.spacing = spacing
    }
}

public final class LinkHoverBox {
    public var width: CGFloat = 0
    public var overLink = false
    public var layout: LinkLayout?
}

/// One paragraph laid out by TextKit, only for hit-testing links.
public final class LinkLayout {
    public let text: AttributedString
    public let width: CGFloat
    private let storage: NSTextStorage
    private let manager = NSLayoutManager()
    private let container: NSTextContainer

    public init(text: AttributedString, size: CGFloat, weight: Font.Weight, spacing: CGFloat, width: CGFloat) {
        self.text = text
        self.width = width
        let base = NSFont.systemFont(ofSize: size, weight: weight == .semibold ? .semibold : .regular)
        let style = NSMutableParagraphStyle()
        let lineHeight = base.ascender - base.descender + base.leading
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        style.lineSpacing = spacing
        let plain = String(text.characters)
        let out = NSMutableAttributedString(
            string: plain, attributes: [.font: base, .paragraphStyle: style]
        )
        for run in text.runs {
            let range = NSRange(run.range, in: text)
            guard range.location != NSNotFound else { continue }
            if let link = run.link { out.addAttribute(.link, value: link, range: range) }
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    out.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: (size * 0.875).rounded(), weight: .medium), range: range)
                } else if intent.contains(.stronglyEmphasized) {
                    out.addAttribute(.font, value: NSFont.systemFont(ofSize: size, weight: .semibold), range: range)
                } else if intent.contains(.emphasized) {
                    out.addAttribute(.font, value: NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask), range: range)
                }
            }
        }
        storage = NSTextStorage(attributedString: out)
        container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
    }

    public func url(at point: CGPoint) -> URL? {
        guard storage.length > 0 else { return nil }
        var fraction: CGFloat = 0
        let glyph = manager.glyphIndex(for: point, in: container, fractionOfDistanceThroughGlyph: &fraction)
        let rect = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard rect.insetBy(dx: -1, dy: -1).contains(point) else { return nil }
        let index = manager.characterIndexForGlyph(at: glyph)
        guard index < storage.length else { return nil }
        switch storage.attribute(.link, at: index, effectiveRange: nil) {
        case let url as URL: return url
        case let string as String: return URL(string: string)
        default: return nil
        }
    }
}

/// Both the tap and SwiftUI's own link handling can fire for one click;
/// the second open of the same URL within a beat is dropped.
@MainActor
public enum LinkOpener {
    private static var last: (URL, Date)?

    public static func open(_ url: URL, root: String? = nil) {
        if let (prev, at) = last, prev == url, Date().timeIntervalSince(at) < 0.8 { return }
        last = (url, Date())
        // A file reference (`[x](Sources/x.swift:42)`, the form Houston's
        // system prompt asks for) opens in the editor at its line. A
        // relative target that names no file is dropped: NSWorkspace
        // can't open a relative URL, and guessing would open the wrong
        // thing.
        if let file = FileLink.resolve(url, root: root) {
            if FileManager.default.fileExists(atPath: file.path) {
                ChatUI.openFile(file.path, file.line)
            }
            return
        }
        NSWorkspace.shared.open(url)
    }
}

/// A link target that names a file: no scheme (relative or absolute
/// path) or `file:`, with an optional `:line[:col]` or `#L42` suffix.
public enum FileLink {
    public nonisolated static func resolve(_ url: URL, root: String?) -> (path: String, line: Int?)? {
        var target: String
        if url.scheme == nil {
            target = url.relativeString
        } else if url.isFileURL {
            target = url.path
            if let fragment = url.fragment { target += "#" + fragment }
        } else {
            return nil
        }
        target = target.removingPercentEncoding ?? target
        guard !target.isEmpty, !target.hasPrefix("#") else { return nil }
        var line: Int?
        if let hash = target.range(of: "#L", options: .backwards),
           let n = Int(target[hash.upperBound...].prefix { $0.isNumber }) {
            line = n
            target = String(target[..<hash.lowerBound])
        }
        // `:line` or `:line:col`, peeled from the end.
        var parts = target.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count >= 3, Int(parts[parts.count - 1]) != nil, let n = Int(parts[parts.count - 2]) {
            line = line ?? n
            parts.removeLast(2)
        } else if parts.count >= 2, let n = Int(parts[parts.count - 1]) {
            line = line ?? n
            parts.removeLast()
        }
        var path = parts.joined(separator: ":")
        if path.hasPrefix("~") {
            path = NSString(string: path).expandingTildeInPath
        } else if !path.hasPrefix("/") {
            guard let root else { return nil }
            path = URL(fileURLWithPath: root).appendingPathComponent(path).standardizedFileURL.path
        }
        return (path, line)
    }
}

/// The working directory of the chat a view renders, so relative file
/// links in its messages resolve against the right project.
private struct ChatProjectRootKey: EnvironmentKey {
    public static let defaultValue: String? = nil
}

extension EnvironmentValues {
    public var chatProjectRoot: String? {
        get { self[ChatProjectRootKey.self] }
        set { self[ChatProjectRootKey.self] = newValue }
    }
}

/// Parts the scroll benchmark can switch off (`HOUSTON_BENCH_OFF`,
/// comma-separated). Empty in normal runs.
public enum BenchFlags {
    public static let off: Set<String> = Set(
        (ProcessInfo.processInfo.environment["HOUSTON_BENCH_OFF"] ?? "")
            .split(separator: ",").map(String.init)
    )
}
