import HoustonChatUI
import HoustonChatEngine
import AppKit
import SwiftUI

// The documents editor (2026-10-20): a native NSTextView editing
// markdown as rich text. The text storage carries two custom attributes
// — `.docBlock` (the paragraph's `DocBlockKind.token`) and `.docInline`
// (a `DocInline` bitmask) — plus the standard `.link`; everything
// visual (fonts, indents, colors) is DERIVED from those by `DocStyle`
// on every edit, and list markers / quote bars / code backgrounds are
// drawn by `DocLayoutManager`, never stored as characters. Saving is
// `DocText.blocks(of:)` → `MarkdownDocument.serialize`. Markdown is the
// only persisted form; there is no sidecar.

extension NSAttributedString.Key {
    static let docBlock = NSAttributedString.Key("houston.docBlock")
    static let docInline = NSAttributedString.Key("houston.docInline")
}

// MARK: - Palette (dynamic NSColors; Theme.swift's tokens are SwiftUI Colors)

private enum DocPalette {
    static func dynamic(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { NSColor(hex: $0.isDark ? dark : light) }
    }
    static let text = dynamic(0x09090B, 0xE8E8EA)
    /// `Theme.mutedForeground`.
    static let secondary = dynamic(0x737373, 0xA1A1A1)
    static let link = dynamic(0x5B3FE0, 0xA99BFF)
    /// A code block is `Theme.muted`.
    static let codeFill = dynamic(0xF5F5F5, 0x2B2B29)
    static let inlineCodeFill = dynamic(0xF4F4F5, 0x2E2E2B)
    static let quoteBar = dynamic(0xD4D4D8, 0x42423E)
    /// `Theme.border`.
    static let rule = NSColor(name: nil) {
        $0.isDark ? NSColor.white.withAlphaComponent(0.10) : NSColor(hex: 0xE5E5E5)
    }
    static let checkboxBorder = dynamic(0xA1A1AA, 0x71717A)
    static let tableBorder = dynamic(0xE4E4E7, 0x31312E)
    static let tableHeaderFill = dynamic(0xF4F4F5, 0x262624)
    static let handleFill = dynamic(0xF4F4F5, 0x282826)
    static let handleHover = dynamic(0xE4E4E7, 0x383835)
    static func calloutFill(_ type: String) -> NSColor {
        switch type {
        case "WARNING": dynamic(0xFEF3C7, 0x33290F)
        case "CAUTION": dynamic(0xFEE2E2, 0x351818)
        case "TIP": dynamic(0xDCFCE7, 0x132B1C)
        case "IMPORTANT": dynamic(0xEDE9FE, 0x231B3D)
        default: dynamic(0xF4F4F5, 0x272725)
        }
    }
    static let selection = NSColor(name: nil) {
        $0.isDark
            ? NSColor(hex: 0xA99BFF).withAlphaComponent(0.28)
            : NSColor(hex: 0x5B3FE0).withAlphaComponent(0.18)
    }
}

// MARK: - Styling

enum DocStyle {
    static let bodySize: CGFloat = 15
    static let maxTextWidth: CGFloat = 700
    static let calloutIndent: CGFloat = 40
    /// Space between a boxed block's edge and its text, top and bottom.
    static let boxPad: CGFloat = 12
    /// Space above and below every non-text block — tables, callouts,
    /// code, images, dividers. The user's choice (Small / Medium /
    /// Large in the document's settings menu), one value for all
    /// documents; changing it restyles the open one. Main thread only.
    nonisolated(unsafe) static var blockMargin: CGFloat = margin(for: "md")

    static func margin(for spacing: String) -> CGFloat {
        switch spacing {
        case "sm": 6
        case "lg": 30
        default: 14
        }
    }

    static func isBoxed(_ kind: DocBlockKind) -> Bool {
        switch kind {
        case .code, .raw, .callout: true
        default: false
        }
    }

    /// Whether this paragraph opens / closes its run of same-kind
    /// paragraphs — a code block or callout is one box over several.
    static func groupEdges(
        _ storage: NSAttributedString, paragraph para: NSRange, kind: DocBlockKind
    ) -> (first: Bool, last: Bool) {
        let text = storage.string as NSString
        var first = true
        var last = true
        if para.location > 0 {
            let prev = text.paragraphRange(for: NSRange(location: para.location - 1, length: 0))
            first = blockKind(storage, paragraph: prev) != kind
        }
        let end = NSMaxRange(para)
        if para.length > 0, end < text.length || text.character(at: end - 1) == 0x0A {
            let next = text.paragraphRange(for: NSRange(location: min(end, text.length), length: 0))
            last = blockKind(storage, paragraph: next) != kind
        }
        return (first, last)
    }
    static let listIndentStep: CGFloat = 22
    static let listIndentBase: CGFloat = 26

    static func kind(of attrs: [NSAttributedString.Key: Any]) -> DocBlockKind {
        (attrs[.docBlock] as? String).flatMap(DocBlockKind.init(token:)) ?? .paragraph
    }

    static func inline(of attrs: [NSAttributedString.Key: Any]) -> DocInline {
        DocInline(rawValue: (attrs[.docInline] as? NSNumber)?.uint8Value ?? 0)
    }

    static func font(kind: DocBlockKind, inline: DocInline) -> NSFont {
        var font: NSFont
        switch kind {
        case let .heading(n):
            let size: CGFloat = n == 1 ? 28 : n == 2 ? 22 : n == 3 ? 18 : 15.5
            font = .systemFont(ofSize: size, weight: n == 1 ? .bold : .semibold)
        case let .cell(_, row, _, _, _):
            font = .systemFont(ofSize: 14, weight: row == 0 ? .semibold : .regular)
        case .code, .raw:
            return .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        default:
            font = .systemFont(ofSize: bodySize)
        }
        if inline.contains(.code) {
            font = .monospacedSystemFont(ofSize: font.pointSize - 1.5, weight: .regular)
        }
        var traits: NSFontDescriptor.SymbolicTraits = []
        if inline.contains(.bold) { traits.insert(.bold) }
        if inline.contains(.italic) { traits.insert(.italic) }
        if !traits.isEmpty {
            let desc = font.fontDescriptor.withSymbolicTraits(
                font.fontDescriptor.symbolicTraits.union(traits)
            )
            font = NSFont(descriptor: desc, size: font.pointSize) ?? font
        }
        return font
    }

    /// `first` / `last`: the paragraph's place in its box (boxed kinds
    /// only) — the box's padding is real paragraph spacing on its first
    /// and last line, so neighbours make room for it.
    static func paragraphStyle(kind: DocBlockKind, first: Bool = true, last: Bool = true) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = 1.3
        p.paragraphSpacing = 8
        switch kind {
        case .paragraph:
            break
        case let .heading(n):
            p.paragraphSpacingBefore = n == 1 ? 26 : n == 2 ? 20 : 14
            p.paragraphSpacing = 6
            p.lineHeightMultiple = 1.15
        case let .bullet(depth), let .numbered(depth), let .todo(_, depth):
            let indent = listIndentBase + CGFloat(depth) * listIndentStep
            p.firstLineHeadIndent = indent
            p.headIndent = indent
            p.paragraphSpacing = 3
        case .quote:
            p.firstLineHeadIndent = 18
            p.headIndent = 18
        case .code, .raw:
            p.firstLineHeadIndent = 14
            p.headIndent = 14
            p.tailIndent = -14
            p.paragraphSpacingBefore = first ? boxPad + blockMargin : 0
            p.paragraphSpacing = last ? boxPad + blockMargin : 0
            p.lineHeightMultiple = 1.15
        case .rule:
            p.paragraphSpacingBefore = blockMargin
            p.paragraphSpacing = blockMargin
        case let .cell(table, row, col, cols, align):
            p.textBlocks = [DocTables.block(
                table: table, row: row, col: col, cols: cols, permille: DocColumn.width(align)
            )]
            p.paragraphSpacing = 0
            // No line-height stretch in a cell: it lands above the text
            // and unbalances the cell's padding.
            p.lineHeightMultiple = 1
            p.lineSpacing = 2
            let letter = DocColumn.letter(align)
            p.alignment = letter == "c" ? .center : letter == "r" ? .right : .left
        case .callout:
            p.firstLineHeadIndent = calloutIndent
            p.headIndent = calloutIndent
            p.tailIndent = -14
            p.paragraphSpacingBefore = first ? boxPad + blockMargin : 0
            p.paragraphSpacing = last ? boxPad + blockMargin : 6
        case let .image(src, _):
            let height = DocImages.displaySize(src).height + 8
            p.lineHeightMultiple = 1
            p.minimumLineHeight = height
            p.maximumLineHeight = height
            p.paragraphSpacingBefore = blockMargin
            p.paragraphSpacing = blockMargin
        }
        return p
    }

    /// Re-derives every visual attribute in the paragraphs covering
    /// `range`, and normalises each paragraph to ONE block kind (the one
    /// on its newline — the character that survives typing at its
    /// start — else its first character).
    static func restyle(_ storage: NSMutableAttributedString, range: NSRange) {
        let text = storage.string as NSString
        guard text.length > 0 else { return }
        let safe = NSRange(
            location: min(range.location, text.length),
            length: min(range.length, text.length - min(range.location, text.length))
        )
        var full = text.paragraphRange(for: safe)
        // One paragraph either side too: a boxed block's first and last
        // lines carry its padding, and an edit next door can change
        // which line that is.
        if full.location > 0 {
            full = NSUnionRange(text.paragraphRange(for: NSRange(location: full.location - 1, length: 0)), full)
        }
        if NSMaxRange(full) < text.length {
            full = NSUnionRange(full, text.paragraphRange(for: NSRange(location: NSMaxRange(full), length: 0)))
        }
        var loc = full.location
        while loc < NSMaxRange(full) || (loc == NSMaxRange(full) && loc == text.length && full.length == 0) {
            let para = text.paragraphRange(for: NSRange(location: loc, length: 0))
            restyleParagraph(storage, para)
            if para.length == 0 { break }
            loc = NSMaxRange(para)
            if loc >= text.length { break }
        }
    }

    static func blockKind(_ storage: NSAttributedString, paragraph: NSRange) -> DocBlockKind {
        guard paragraph.length > 0 else {
            // The empty final paragraph: inherit the newline before it.
            if paragraph.location > 0 {
                let inherited = kind(of: storage.attributes(at: paragraph.location - 1, effectiveRange: nil))
                // A table cell or an image never spills into the empty
                // last line.
                return inherited.isCell || inherited.isImage ? .paragraph : inherited
            }
            return .paragraph
        }
        let text = storage.string as NSString
        let last = NSMaxRange(paragraph) - 1
        let anchor = text.character(at: last) == 0x0A ? last : paragraph.location
        return kind(of: storage.attributes(at: anchor, effectiveRange: nil))
    }

    private static func restyleParagraph(_ storage: NSMutableAttributedString, _ para: NSRange) {
        guard para.length > 0 else { return }
        let kind = blockKind(storage, paragraph: para)
        let edges = isBoxed(kind) ? groupEdges(storage, paragraph: para, kind: kind) : (first: true, last: true)
        var pstyle = paragraphStyle(kind: kind, first: edges.first, last: edges.last)
        // The space under a table: carried by whatever follows it (a
        // table can't hold a bottom margin, and one always has a
        // paragraph after it).
        if !kind.isCell, para.location > 0 {
            let text = storage.string as NSString
            let prev = text.paragraphRange(for: NSRange(location: para.location - 1, length: 0))
            if blockKind(storage, paragraph: prev).isCell,
               let widened = pstyle.mutableCopy() as? NSMutableParagraphStyle {
                widened.paragraphSpacingBefore += blockMargin
                pstyle = widened
            }
        }
        storage.addAttributes([.docBlock: kind.token, .paragraphStyle: pstyle], range: para)
        storage.enumerateAttributes(in: para, options: []) { attrs, sub, _ in
            var inline = inline(of: attrs)
            if case .code = kind { inline = [] }
            if kind == .raw { inline = [] }
            // A ticked to-do reads as done: struck through and dimmed.
            let done = kind.isCheckedTodo
            var new: [NSAttributedString.Key: Any] = [
                .font: font(kind: kind, inline: inline),
                .foregroundColor: attrs[.link] != nil ? DocPalette.link
                    : done ? DocPalette.secondary : DocPalette.text,
                .strikethroughStyle: inline.contains(.strike) || done
                    ? NSUnderlineStyle.single.rawValue : 0,
                .underlineStyle: attrs[.link] != nil ? NSUnderlineStyle.single.rawValue : 0,
            ]
            if inline.contains(.code) {
                new[.backgroundColor] = DocPalette.inlineCodeFill
            } else if attrs[.backgroundColor] != nil {
                storage.removeAttribute(.backgroundColor, range: sub)
            }
            if case .heading = kind {
                new[.foregroundColor] = DocPalette.text
            } else if kind == .quote, attrs[.link] == nil {
                new[.foregroundColor] = DocPalette.secondary
            }
            storage.addAttributes(new, range: sub)
        }
    }
}

// MARK: - Bridge: blocks ↔ attributed string

enum DocText {
    static func attributed(_ blocks: [DocBlock]) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        var first = true
        // The separator newline belongs to the paragraph BEFORE it, so it
        // wears that paragraph's kind — tracked here because an empty
        // paragraph (a rule) leaves no character to read it back from.
        var lastToken = DocBlockKind.paragraph.token
        for block in blocks {
            // Code/raw bodies span paragraphs; each line is its own
            // paragraph wearing the same kind.
            let paragraphs: [NSAttributedString]
            switch block.kind {
            case .code, .raw:
                paragraphs = block.plainText
                    .split(separator: "\n", omittingEmptySubsequences: false)
                    .map { NSAttributedString(string: String($0), attributes: [.docBlock: block.kind.token]) }
            case .rule, .image:
                paragraphs = [NSAttributedString(string: "", attributes: [.docBlock: block.kind.token])]
            default:
                let p = NSMutableAttributedString()
                for run in block.runs {
                    var attrs: [NSAttributedString.Key: Any] = [
                        .docBlock: block.kind.token,
                        .docInline: NSNumber(value: run.style.rawValue),
                    ]
                    if let link = run.link { attrs[.link] = link }
                    p.append(NSAttributedString(string: run.text, attributes: attrs))
                }
                paragraphs = [p]
            }
            for p in paragraphs {
                if !first {
                    out.append(NSAttributedString(string: "\n", attributes: [.docBlock: lastToken]))
                }
                out.append(p)
                lastToken = block.kind.token
                first = false
            }
        }
        // A trailing empty paragraph is where the cursor lands after the
        // last block; without it a file ending in a rule or code has no
        // place to type.
        if let last = blocks.last, last.kind == .rule || {
            if case .code = last.kind { return true }
            return last.kind == .raw || last.kind.isCell || last.kind.isImage
        }() {
            out.append(NSAttributedString(string: "\n", attributes: [.docBlock: last.kind.token]))
            if last.kind.isCell {
                // A table always has a real paragraph under it — the
                // empty last line would otherwise lay out inside it.
                out.append(NSAttributedString(string: "\n", attributes: [.docBlock: DocBlockKind.paragraph.token]))
            }
            out.append(NSAttributedString(string: "", attributes: [.docBlock: DocBlockKind.paragraph.token]))
        }
        DocStyle.restyle(out, range: NSRange(location: 0, length: out.length))
        return out
    }

    static func blocks(of storage: NSAttributedString) -> [DocBlock] {
        let text = storage.string as NSString
        var blocks: [DocBlock] = []
        var loc = 0
        while loc <= text.length {
            let para = text.paragraphRange(for: NSRange(location: loc, length: 0))
            let kind = DocStyle.blockKind(storage, paragraph: para)
            var content = para
            if content.length > 0, text.character(at: NSMaxRange(content) - 1) == 0x0A {
                content.length -= 1
            }
            let plain = text.substring(with: content)
            switch kind {
            case .code, .raw:
                // Consecutive lines of one kind fold into a single block.
                if var last = blocks.last, last.kind == kind {
                    last.runs = [DocRun(text: last.plainText + "\n" + plain)]
                    blocks[blocks.count - 1] = last
                } else {
                    blocks.append(DocBlock(kind: kind, runs: [DocRun(text: plain)]))
                }
            case .rule, .image:
                blocks.append(DocBlock(kind: kind, runs: []))
            default:
                var runs: [DocRun] = []
                if content.length > 0 {
                    storage.enumerateAttributes(in: content, options: []) { attrs, sub, _ in
                        runs.append(DocRun(
                            text: text.substring(with: sub),
                            style: DocStyle.inline(of: attrs),
                            link: linkString(attrs[.link])
                        ))
                    }
                }
                let merged = MarkdownDocument.mergeRuns(runs)
                // Empty paragraphs are editor breathing room, not content.
                if !merged.isEmpty || kind != .paragraph {
                    blocks.append(DocBlock(kind: kind, runs: merged))
                }
            }
            if para.length == 0 { break }
            loc = NSMaxRange(para)
            if loc >= text.length {
                // A trailing newline leaves an empty final paragraph
                // (already covered: it serialises to nothing).
                break
            }
        }
        // Drop empty paragraphs that only existed to give the cursor a
        // home, and empty trailing list items / quotes.
        while let last = blocks.last, last.runs.isEmpty, last.kind != .rule,
              !last.kind.isCell, !last.kind.isImage, !isCodeLike(last.kind) {
            blocks.removeLast()
        }
        return blocks
    }

    private static func isCodeLike(_ k: DocBlockKind) -> Bool {
        if case .code = k { return true }
        return k == .raw
    }

    private static func linkString(_ value: Any?) -> String? {
        if let url = value as? URL { return url.absoluteString }
        if let s = value as? String { return s }
        return nil
    }
}

// MARK: - Layout manager: markers, bars, code backgrounds, rules

final class DocLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage, let container = textContainers.first else { return }
        let text = storage.string as NSString
        let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let width = container.size.width - container.lineFragmentPadding * 2
        let pad = container.lineFragmentPadding

        var loc = charRange.location
        while loc <= text.length {
            let para = text.paragraphRange(for: NSRange(location: loc, length: 0))
            if para.location > NSMaxRange(charRange) { break }
            let kind = DocStyle.blockKind(storage, paragraph: para)
            let rect = paragraphRect(para, in: container)
            if rect.height > 0 {
                let frame = rect.offsetBy(dx: origin.x, dy: origin.y)
                switch kind {
                case let .bullet(depth):
                    drawMarker(depth == 0 ? "•" : depth == 1 ? "◦" : "▪", para: para, kind: kind, origin: origin)
                case let .numbered(depth):
                    drawMarker("\(ordinal(of: para, depth: depth, storage: storage)).", para: para, kind: kind, origin: origin)
                case let .todo(checked, _):
                    drawCheckbox(checked: checked, in: checkboxRect(for: para, kind: kind).offsetBy(dx: origin.x, dy: origin.y))
                case .code, .raw, .callout:
                    let edges = DocStyle.groupEdges(storage, paragraph: para, kind: kind)
                    let span = boxSpan(para: para, kind: kind, frame: frame, origin: origin, edges: edges)
                    let segment = NSRect(x: frame.minX + pad, y: span.top, width: width, height: span.bottom - span.top)
                    // Round only the box's outer corners: the path runs
                    // past the joined edges and is clipped to this line.
                    var box = segment
                    if !edges.first { box.origin.y -= 10; box.size.height += 10 }
                    if !edges.last { box.size.height += 10 }
                    NSGraphicsContext.saveGraphicsState()
                    NSBezierPath(rect: segment).addClip()
                    if case let .callout(type) = kind {
                        DocPalette.calloutFill(type).setFill()
                    } else {
                        DocPalette.codeFill.setFill()
                    }
                    NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
                    NSGraphicsContext.restoreGraphicsState()
                    if case let .callout(type) = kind, edges.first, para.length > 0 {
                        let glyph = glyphIndexForCharacter(at: para.location)
                        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                        let font = NSFont.systemFont(ofSize: 15)
                        let baseline = line.minY + location(forGlyphAt: glyph).y
                        (DocBlockKind.calloutIcon(type) as NSString).draw(
                            at: NSPoint(x: frame.minX + pad + 12, y: origin.y + baseline - font.ascender),
                            withAttributes: [.font: font]
                        )
                    }
                case let .image(src, alt):
                    // Measured up from the line's bottom: the margin below
                    // is always inside the line rect, the one above isn't
                    // (AppKit drops it on a document's first paragraph).
                    let height = DocImages.displaySize(src).height
                    drawImage(src: src, alt: alt, in: NSRect(
                        x: frame.minX + pad, y: frame.maxY - DocStyle.blockMargin - 4 - height,
                        width: width, height: height
                    ))
                case .quote:
                    let bar = NSRect(x: frame.minX + pad + 4, y: frame.minY + 2, width: 3, height: frame.height - 4)
                    DocPalette.quoteBar.setFill()
                    NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
                case .rule:
                    // Centered on the text line itself, not the margins.
                    let y = (frame.maxY - DocStyle.blockMargin - (frame.height - 2 * DocStyle.blockMargin) / 2)
                        .rounded() + 0.5
                    DocPalette.rule.setFill()
                    NSRect(x: frame.minX + pad, y: y, width: width, height: 1).fill()
                default:
                    break
                }
            }
            if para.length == 0 { break }
            loc = NSMaxRange(para)
            if loc >= text.length { break }
        }
    }

    /// Union of the paragraph's full-width line fragments.
    private func paragraphRect(_ para: NSRange, in container: NSTextContainer) -> NSRect {
        if para.length == 0 { return extraLineFragmentRect }
        let glyphs = glyphRange(forCharacterRange: para, actualCharacterRange: nil)
        var union = NSRect.null
        enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
            union = union.union(rect)
        }
        return union.isNull ? .zero : union
    }

    private func drawMarker(_ marker: String, para: NSRange, kind: DocBlockKind, origin: NSPoint) {
        let font = DocStyle.font(kind: kind, inline: [])
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: DocPalette.secondary,
        ]
        let size = (marker as NSString).size(withAttributes: attrs)
        let glyph = glyphIndexForCharacter(at: para.location)
        let line = para.length == 0
            ? extraLineFragmentRect
            : lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let baseline: CGFloat = para.length == 0
            ? line.minY + font.ascender
            : line.minY + location(forGlyphAt: glyph).y
        let indent = (kind.listDepth.map { DocStyle.listIndentBase + CGFloat($0) * DocStyle.listIndentStep } ?? 0)
        let x = origin.x + (textContainers.first?.lineFragmentPadding ?? 0) + indent - size.width - 8
        (marker as NSString).draw(
            at: NSPoint(x: x, y: origin.y + baseline - font.ascender), withAttributes: attrs
        )
    }

    /// Top and bottom of this paragraph's slice of its box, in view
    /// coordinates. The outer edges are measured from the TEXT (first
    /// line's ascender, last line's descender) plus one fixed pad, so
    /// the padding is equal above and below whatever the line height
    /// does; inner edges just meet the neighbouring line.
    private func boxSpan(
        para: NSRange, kind: DocBlockKind, frame: NSRect, origin: NSPoint, edges: (first: Bool, last: Bool)
    ) -> (top: CGFloat, bottom: CGFloat) {
        let font = DocStyle.font(kind: kind, inline: [])
        var top = frame.minY
        var bottom = frame.maxY
        guard para.length > 0 else {
            // The empty last line of a block at the document's end.
            if edges.last { bottom = frame.maxY + DocStyle.boxPad }
            return (top, bottom)
        }
        if edges.first {
            let glyph = glyphIndexForCharacter(at: para.location)
            let baseline = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + location(forGlyphAt: glyph).y
            top = (origin.y + baseline - font.ascender - DocStyle.boxPad).rounded()
        }
        if edges.last {
            let glyph = glyphIndexForCharacter(at: NSMaxRange(para) - 1)
            let baseline = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + location(forGlyphAt: glyph).y
            bottom = (origin.y + baseline - font.descender + DocStyle.boxPad).rounded()
        }
        return (top, bottom)
    }

    private func drawImage(src: String, alt: String, in slot: NSRect) {
        guard let image = DocImages.image(src) else {
            DocPalette.codeFill.setFill()
            NSBezierPath(roundedRect: slot, xRadius: 8, yRadius: 8).fill()
            let label = "Image not found: " + (alt.isEmpty ? src : alt)
            (label as NSString).draw(
                at: NSPoint(x: slot.minX + 12, y: slot.minY + (slot.height - 16) / 2),
                withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: DocPalette.secondary]
            )
            return
        }
        var size = DocImages.displaySize(src)
        if size.width > slot.width, size.width > 0 {
            size = NSSize(width: slot.width, height: size.height * slot.width / size.width)
        }
        let rect = NSRect(x: slot.minX, y: slot.minY, width: size.width.rounded(), height: size.height.rounded())
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).addClip()
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The to-do item's checkbox, in text-container coordinates — drawn
    /// here and hit-tested by the text view, so the two can't disagree.
    func checkboxRect(for para: NSRange, kind: DocBlockKind) -> NSRect {
        let font = DocStyle.font(kind: kind, inline: [])
        let side: CGFloat = 14
        let baseline: CGFloat
        if para.length == 0 {
            baseline = extraLineFragmentRect.minY + font.ascender
        } else {
            let glyph = glyphIndexForCharacter(at: para.location)
            baseline = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
                + location(forGlyphAt: glyph).y
        }
        let indent = kind.listDepth.map { DocStyle.listIndentBase + CGFloat($0) * DocStyle.listIndentStep } ?? 0
        let x = (textContainers.first?.lineFragmentPadding ?? 0) + indent - side - 7
        let y = baseline - font.capHeight / 2 - side / 2
        return NSRect(x: x.rounded(), y: y.rounded(), width: side, height: side)
    }

    private func drawCheckbox(checked: Bool, in rect: NSRect) {
        let box = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: 3.5, yRadius: 3.5)
        if checked {
            DocPalette.link.setFill()
            box.fill()
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: rect.minX + 3.6, y: rect.midY + 0.3))
            tick.line(to: NSPoint(x: rect.minX + 6.1, y: rect.midY + 2.8))
            tick.line(to: NSPoint(x: rect.maxX - 3.4, y: rect.midY - 2.6))
            tick.lineWidth = 1.6
            tick.lineCapStyle = .round
            tick.lineJoinStyle = .round
            NSColor.white.setStroke()
            tick.stroke()
        } else {
            DocPalette.checkboxBorder.setStroke()
            box.lineWidth = 1.5
            box.stroke()
        }
    }

    private func previousKind(_ para: NSRange, storage: NSAttributedString) -> DocBlockKind? {
        guard para.location > 0 else { return nil }
        let text = storage.string as NSString
        let prev = text.paragraphRange(for: NSRange(location: para.location - 1, length: 0))
        return DocStyle.blockKind(storage, paragraph: prev)
    }

    private func nextKind(_ para: NSRange, storage: NSAttributedString, text: NSString) -> DocBlockKind? {
        let end = NSMaxRange(para)
        guard para.length > 0, end < text.length || (end == text.length && text.character(at: end - 1) == 0x0A) else { return nil }
        let next = text.paragraphRange(for: NSRange(location: end, length: 0))
        return DocStyle.blockKind(storage, paragraph: next)
    }

    /// 1-based position among the consecutive numbered items at this depth.
    private func ordinal(of para: NSRange, depth: Int, storage: NSAttributedString) -> Int {
        let text = storage.string as NSString
        var n = 1
        var cursor = para
        while cursor.location > 0 {
            let prev = text.paragraphRange(for: NSRange(location: cursor.location - 1, length: 0))
            let kind = DocStyle.blockKind(storage, paragraph: prev)
            guard let d = kind.listDepth, d >= depth else { break }
            if case .numbered = kind, d == depth { n += 1 }
            if case .bullet = kind, d == depth { break }
            if case .todo = kind, d == depth { break }
            cursor = prev
        }
        return n
    }
}

// MARK: - The text view

@MainActor
protocol DocTextViewDelegate: AnyObject {
    func docTextDidChange(_ view: DocTextView)
    func docSelectionDidChange(_ view: DocTextView)
    func docRequestsSave(_ view: DocTextView)
}

final class DocTextView: NSTextView, NSTextStorageDelegate {
    weak var docDelegate: DocTextViewDelegate?
    private var restyling = false
    var placeholder = "Start writing, or type / for blocks"

    static func make() -> DocTextView {
        let storage = NSTextStorage()
        let layout = DocLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 6
        layout.addTextContainer(container)
        let view = DocTextView(frame: .zero, textContainer: container)
        view.configure()
        storage.delegate = view
        return view
    }

    private func configure() {
        isRichText = true
        allowsUndo = true
        usesFontPanel = false
        usesRuler = false
        importsGraphics = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        isContinuousSpellCheckingEnabled = true
        isGrammarCheckingEnabled = false
        drawsBackground = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        minSize = NSSize(width: 0, height: 0)
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        insertionPointColor = DocPalette.text
        selectedTextAttributes = [.backgroundColor: DocPalette.selection]
        linkTextAttributes = [
            .foregroundColor: DocPalette.link,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        resetTypingAttributes()
    }

    /// Plain-paragraph typing attributes — on load, so a document never
    /// inherits the previous one's cursor state.
    /// Applies a new block spacing to the open document. Looks only —
    /// the text is untouched, so nothing is marked as edited.
    func applyBlockSpacing(_ spacing: String) {
        DocStyle.blockMargin = DocStyle.margin(for: spacing)
        guard let storage = textStorage, storage.length > 0 else { return }
        storage.beginEditing()
        DocStyle.restyle(storage, range: NSRange(location: 0, length: storage.length))
        storage.endEditing()
        clearTableHover()
        needsDisplay = true
    }

    func resetTypingAttributes() {
        typingAttributes = [
            .docBlock: DocBlockKind.paragraph.token,
            .font: DocStyle.font(kind: .paragraph, inline: []),
            .foregroundColor: DocPalette.text,
            .paragraphStyle: DocStyle.paragraphStyle(kind: .paragraph),
        ]
    }

    // Center the column: side insets grow with the view, the text never
    // runs wider than `maxTextWidth`.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let side = max(28, ((newSize.width - DocStyle.maxTextWidth) / 2).rounded(.down))
        let inset = NSSize(width: side, height: 28 + titleHeight)
        if textContainerInset != inset { textContainerInset = inset }
        let pad = textContainer?.lineFragmentPadding ?? 0
        handleOverlay.frame = NSRect(origin: .zero, size: newSize)
        titleView?.frame = NSRect(
            x: side + pad, y: 26, width: max(0, newSize.width - 2 * (side + pad)), height: titleHeight
        )
    }

    // The page title lives INSIDE the text view (top inset), so it sits
    // on the text column and scrolls away with the document.
    private var titleView: NSView?
    private var titleHeight: CGFloat = 0

    func installTitle(_ view: NSView, height: CGFloat) {
        titleView?.removeFromSuperview()
        titleView = view
        titleHeight = height
        addSubview(view)
        setFrameSize(frame.size)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: DocStyle.font(kind: .paragraph, inline: []),
                .foregroundColor: DocPalette.secondary,
            ]
            let origin = NSPoint(
                x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0),
                y: textContainerInset.height
            )
            (placeholder as NSString).draw(at: origin, withAttributes: attrs)
        }
    }

    /// NSTextView clips its own drawing to the text column, so anything
    /// in the margins (the block grip, the add-column bar) drawn from
    /// `draw(_:)` is cut off. The handles are painted by this overlay
    /// instead: a click-through subview covering the whole page.
    private lazy var handleOverlay: DocHandleOverlay = {
        let overlay = DocHandleOverlay(frame: bounds)
        overlay.paint = { [weak self] in
            self?.drawTableHandles()
            self?.drawBlockHandle()
        }
        addSubview(overlay)
        return overlay
    }()

    // MARK: Storage delegate — the styling pass

    nonisolated func textStorage(
        _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange, changeInLength delta: Int
    ) {
        MainActor.assumeIsolated {
            // `self.textStorage` is the same object as the parameter; the
            // parameter can't cross into the actor under strict checking.
            guard !restyling, let storage = self.textStorage else { return }
            restyling = true
            DocStyle.restyle(storage, range: editedRange)
            restyling = false
        }
    }

    override func didChangeText() {
        super.didChangeText()
        clearTableHover()
        refreshSlash()
        docDelegate?.docTextDidChange(self)
    }

    override func setSelectedRange(_ charRange: NSRange, affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRange(charRange, affinity: affinity, stillSelecting: stillSelecting)
        if !stillSelecting {
            refreshSlash()
            refreshFormatBar()
            docDelegate?.docSelectionDidChange(self)
        }
    }

    // MARK: To-do checkboxes

    /// The to-do paragraph whose checkbox sits under `point` (view coords).
    private func todoParagraph(at point: NSPoint) -> (NSRange, DocBlockKind)? {
        guard let layout = layoutManager as? DocLayoutManager, let container = textContainer,
              let storage = textStorage, storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        let local = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let index = layout.characterIndex(
            for: local, in: container, fractionOfDistanceBetweenInsertionPoints: nil
        )
        let para = text.paragraphRange(for: NSRange(location: min(index, storage.length - 1), length: 0))
        let kind = DocStyle.blockKind(storage, paragraph: para)
        guard case .todo = kind, para.length > 0,
              layout.checkboxRect(for: para, kind: kind).insetBy(dx: -4, dy: -4).contains(local)
        else { return nil }
        return (para, kind)
    }

    /// Ticks / unticks one to-do item without moving the cursor.
    func toggleTodo(in para: NSRange) {
        guard let storage = textStorage,
              case let .todo(checked, depth) = DocStyle.blockKind(storage, paragraph: para),
              para.length > 0, shouldChangeText(in: para, replacementString: nil) else { return }
        let flipped = DocBlockKind.todo(checked: !checked, depth: depth)
        let sel = selectedRange()
        storage.beginEditing()
        storage.addAttribute(.docBlock, value: flipped.token, range: para)
        storage.endEditing()
        didChangeText()
        setSelectedRange(sel)
        if NSLocationInRange(sel.location, para) || sel.location == NSMaxRange(para) && sel.location == text.length {
            var attrs = typingAttributes
            attrs[.docBlock] = flipped.token
            typingAttributes = attrs
        }
        docDelegate?.docSelectionDidChange(self)
    }

    override func mouseDown(with event: NSEvent) {
        // A control-click in a table opens its menu, not a caret.
        if event.modifierFlags.contains(.control), presentTableMenu(for: event) { return }
        closeSlash()
        formatPanel.hide()
        if handleBlockMouseDown(event) { return }
        if handleTableMouseDown(event) { return }
        if let (para, _) = todoParagraph(at: convert(event.locationInWindow, from: nil)) {
            toggleTodo(in: para)
            return
        }
        super.mouseDown(with: event)
    }

    // MARK: Slash commands

    /// Where the open menu's "/" sits; nil while the menu is closed.
    private var slashStart: Int?
    private var slashQuery = ""
    private lazy var slashPanel = DocSlashPanel()

    var slashIsOpen: Bool { slashStart != nil }
    var slashItems: [DocSlashCommand] { slashIsOpen ? slashPanel.state.items : [] }

    /// "/" opens the menu at the start of a paragraph or after a space —
    /// never mid-word (paths, and/or) and never inside code.
    private func openSlashIfTriggered() {
        let sel = selectedRange()
        guard sel.length == 0, sel.location > 0 else { return }
        let kind = currentKind
        if case .code = kind { return }
        if kind == .raw || kind.isCell { return }
        let at = sel.location - 1
        guard text.character(at: at) == 0x2F else { return }
        if at > currentParagraph.location {
            let before = text.character(at: at - 1)
            guard before == 0x20 || before == 0x09 || before == 0x2028 else { return }
        }
        slashStart = at
        slashQuery = ""
        slashPanel.state.index = 0
        refreshSlash()
    }

    /// Re-filters from the text after the "/", closing the menu when the
    /// cursor leaves it, the "/" is gone, or nothing matches.
    private func refreshSlash() {
        guard let start = slashStart else { return }
        let sel = selectedRange()
        guard sel.length == 0, sel.location > start, start < text.length,
              text.character(at: start) == 0x2F else { closeSlash(); return }
        let query = text.substring(with: NSRange(location: start + 1, length: sel.location - start - 1))
        guard query.count <= 24, !query.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            closeSlash()
            return
        }
        let items = DocSlashCommand.matching(query)
        guard !items.isEmpty else { closeSlash(); return }
        let state = slashPanel.state
        if query != slashQuery || state.items.isEmpty { state.index = 0 }
        slashQuery = query
        state.items = items
        state.index = min(state.index, items.count - 1)
        state.onPick = { [weak self] command in self?.acceptSlash(command) }
        presentSlash(at: start)
    }

    private func presentSlash(at start: Int) {
        guard let window else { return }
        let anchor = firstRect(forCharacterRange: NSRange(location: start, length: 1), actualRange: nil)
        guard anchor.height > 0 else { return }
        slashPanel.show(below: anchor, in: window)
    }

    func closeSlash() {
        guard slashStart != nil else { return }
        slashStart = nil
        slashQuery = ""
        slashPanel.hide()
    }

    /// Swaps the typed "/query" for the chosen block.
    func acceptSlash(_ picked: DocSlashCommand? = nil) {
        guard let start = slashStart else { return }
        let state = slashPanel.state
        let command = picked ?? (state.items.indices.contains(state.index) ? state.items[state.index] : nil)
        let caret = selectedRange().location
        closeSlash()
        guard let command else { return }
        insertText("", replacementRange: NSRange(location: start, length: max(0, caret - start)))
        run(command)
        window?.makeFirstResponder(self)
    }

    private func run(_ command: DocSlashCommand) {
        switch command.action {
        case let .kind(kind): setKind(kind)
        case .rule: insertRule()
        case .table: insertTable()
        case .image: chooseImage()
        case .link: promptForLink()
        case .date:
            let formatter = DateFormatter()
            formatter.dateStyle = .long
            insertText(formatter.string(from: Date()), replacementRange: selectedRange())
        }
    }

    // MARK: Selection toolbar

    private lazy var formatPanel = DocFormatPanel()

    /// The floating format bar: up while text is selected, gone otherwise.
    private func refreshFormatBar() {
        let sel = selectedRange()
        guard sel.length > 0, !slashIsOpen, let window, window.firstResponder === self else {
            formatPanel.hide()
            return
        }
        let state = formatPanel.state
        state.view = self
        state.inline = currentInline
        state.kind = currentKind
        state.hasLink = currentLink != nil
        let anchor = firstRect(forCharacterRange: sel, actualRange: nil)
        guard anchor.height > 0 else { formatPanel.hide(); return }
        formatPanel.show(above: anchor, in: window)
    }

    // MARK: Tables

    /// Set while Houston itself rewrites a table, so the guard below
    /// lets the edit through.
    private var structural = false

    private func kind(at location: Int) -> DocBlockKind {
        guard let storage = textStorage else { return .paragraph }
        let para = text.paragraphRange(for: NSRange(location: min(location, text.length), length: 0))
        return DocStyle.blockKind(storage, paragraph: para)
    }

    /// The run of cell paragraphs around `location` sharing one table id.
    func tableRange(containing location: Int) -> NSRange? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        var range = text.paragraphRange(for: NSRange(location: min(location, text.length), length: 0))
        guard range.length > 0,
              case let .cell(id, _, _, _, _) = DocStyle.blockKind(storage, paragraph: range) else { return nil }
        func same(_ p: NSRange) -> Bool {
            guard p.length > 0, case let .cell(other, _, _, _, _) = DocStyle.blockKind(storage, paragraph: p)
            else { return false }
            return other == id
        }
        while range.location > 0 {
            let prev = text.paragraphRange(for: NSRange(location: range.location - 1, length: 0))
            guard same(prev) else { break }
            range = NSUnionRange(prev, range)
        }
        while NSMaxRange(range) < text.length {
            let next = text.paragraphRange(for: NSRange(location: NSMaxRange(range), length: 0))
            guard same(next) else { break }
            range = NSUnionRange(range, next)
        }
        return range
    }

    private func readTable(_ range: NSRange) -> DocTableModel? {
        guard let storage = textStorage else { return nil }
        var cells: [Int: NSAttributedString] = [:]
        var aligns: [Int: String] = [:]
        var id = ""
        var cols = 1
        var maxRow = 0
        var loc = range.location
        while loc < NSMaxRange(range) {
            let para = text.paragraphRange(for: NSRange(location: loc, length: 0))
            if case let .cell(table, row, col, n, align) = DocStyle.blockKind(storage, paragraph: para) {
                id = table
                cols = max(cols, n, col + 1)
                maxRow = max(maxRow, row)
                aligns[col] = align
                var content = para
                if content.length > 0, text.character(at: NSMaxRange(content) - 1) == 0x0A { content.length -= 1 }
                cells[row * 10_000 + col] = storage.attributedSubstring(from: content)
            }
            if para.length == 0 { break }
            loc = NSMaxRange(para)
        }
        guard !id.isEmpty else { return nil }
        return DocTableModel(
            id: id,
            aligns: (0..<cols).map { aligns[$0] ?? "n" },
            rows: (0...maxRow).map { r in (0..<cols).map { cells[r * 10_000 + $0] ?? NSAttributedString() } }
        )
    }

    /// Every cell as its own paragraph, in reading order.
    private func tableString(_ model: DocTableModel) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        for (r, row) in model.rows.enumerated() {
            for (c, cell) in row.enumerated() {
                let token = DocBlockKind.cell(
                    table: model.id, row: r, col: c, cols: model.cols, align: model.aligns[c]
                ).token
                let content = NSMutableAttributedString(attributedString: cell)
                content.addAttribute(.docBlock, value: token, range: NSRange(location: 0, length: content.length))
                out.append(content)
                out.append(NSAttributedString(string: "\n", attributes: [.docBlock: token]))
            }
        }
        return out
    }

    /// Rewrites a whole table in one undoable edit (nil removes it).
    private func writeTable(_ model: DocTableModel?, over range: NSRange, caret: (row: Int, col: Int)?) {
        guard let storage = textStorage else { return }
        let new = model.map(tableString) ?? NSMutableAttributedString()
        structural = true
        defer { structural = false }
        guard shouldChangeText(in: range, replacementString: new.string) else { return }
        storage.replaceCharacters(in: range, with: new)
        didChangeText()
        guard let model, let caret else {
            setSelectedRange(NSRange(location: min(range.location, text.length), length: 0))
            return
        }
        var offset = range.location
        for (r, row) in model.rows.enumerated() {
            for (c, cell) in row.enumerated() {
                if r == caret.row, c == caret.col {
                    setSelectedRange(NSRange(location: offset + cell.length, length: 0))
                    return
                }
                offset += cell.length + 1
            }
        }
    }

    private func placeCaret(row: Int, col: Int, in range: NSRange) {
        guard let storage = textStorage else { return }
        var loc = range.location
        while loc < NSMaxRange(range) {
            let para = text.paragraphRange(for: NSRange(location: loc, length: 0))
            if case let .cell(_, r, c, _, _) = DocStyle.blockKind(storage, paragraph: para), r == row, c == col {
                setSelectedRange(NSRange(location: max(para.location, NSMaxRange(para) - 1), length: 0))
                scrollRangeToVisible(selectedRange())
                return
            }
            if para.length == 0 { break }
            loc = NSMaxRange(para)
        }
    }

    /// Tab / ⇧Tab: the next or previous cell; Tab past the end adds a row.
    private func moveCell(_ delta: Int) {
        guard case let .cell(_, row, col, _, _) = currentKind,
              let range = tableRange(containing: selectedRange().location),
              var model = readTable(range) else { return }
        let index = row * model.cols + col + delta
        guard index >= 0 else { return }
        if index >= model.rows.count * model.cols {
            model.rows.append(model.emptyRow)
            writeTable(model, over: range, caret: (model.rows.count - 1, 0))
            return
        }
        placeCaret(row: index / model.cols, col: index % model.cols, in: range)
    }

    /// Return: the same column one row down, adding a row at the bottom.
    private func moveCellDown() {
        guard case let .cell(_, row, col, _, _) = currentKind,
              let range = tableRange(containing: selectedRange().location),
              var model = readTable(range) else { return }
        if row + 1 >= model.rows.count {
            model.rows.append(model.emptyRow)
            writeTable(model, over: range, caret: (row + 1, col))
        } else {
            placeCaret(row: row + 1, col: col, in: range)
        }
    }

    /// Runs `change` on the table under the cursor; it returns where the
    /// cursor lands, or nil to delete the table.
    private func editTable(_ change: (inout DocTableModel, Int, Int) -> (Int, Int)?) {
        guard case let .cell(_, row, col, _, _) = currentKind,
              let range = tableRange(containing: selectedRange().location),
              var model = readTable(range) else { return }
        if let caret = change(&model, row, col) {
            writeTable(model, over: range, caret: (caret.0, caret.1))
        } else {
            writeTable(nil, over: range, caret: nil)
        }
    }

    @objc func tableInsertRowAbove(_ sender: Any?) {
        editTable { m, r, c in m.rows.insert(m.emptyRow, at: r); return (r, c) }
    }
    @objc func tableInsertRowBelow(_ sender: Any?) {
        editTable { m, r, c in m.rows.insert(m.emptyRow, at: r + 1); return (r + 1, c) }
    }
    @objc func tableInsertColumnLeft(_ sender: Any?) {
        editTable { m, r, c in m.insertColumn(at: c); return (r, c) }
    }
    @objc func tableInsertColumnRight(_ sender: Any?) {
        editTable { m, r, c in m.insertColumn(at: c + 1); return (r, c + 1) }
    }
    @objc func tableDeleteRow(_ sender: Any?) {
        editTable { m, r, c in
            guard m.rows.count > 1 else { return nil }
            m.rows.remove(at: r)
            return (min(r, m.rows.count - 1), c)
        }
    }
    @objc func tableDeleteColumn(_ sender: Any?) {
        editTable { m, r, c in
            guard m.cols > 1 else { return nil }
            m.aligns.remove(at: c)
            m.clearWidths()
            for i in m.rows.indices { m.rows[i].remove(at: c) }
            return (r, min(c, m.cols - 1))
        }
    }
    @objc func tableDelete(_ sender: Any?) {
        editTable { _, _, _ in nil }
    }

    // MARK: Block grip (drag any block to a new place)

    /// The block under the pointer, its grip in the left margin, and
    /// whether the pointer is on the grip.
    private var blockHover: (range: NSRange, grip: NSRect, lit: Bool)?
    /// Where a dragged block would land: a paragraph boundary and the
    /// y of the line that marks it.
    private var blockDrop: (index: Int, y: CGFloat)?

    /// What moves as one piece: a whole table, a whole code block or
    /// callout, a list item with the items nested under it, otherwise
    /// one paragraph. nil on the empty last line.
    func blockRange(containing location: Int) -> NSRange? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        var range = text.paragraphRange(for: NSRange(location: min(location, text.length), length: 0))
        guard range.length > 0 else { return nil }
        let kind = DocStyle.blockKind(storage, paragraph: range)
        func next() -> (NSRange, DocBlockKind)? {
            guard NSMaxRange(range) < text.length else { return nil }
            let p = text.paragraphRange(for: NSRange(location: NSMaxRange(range), length: 0))
            return p.length > 0 ? (p, DocStyle.blockKind(storage, paragraph: p)) : nil
        }
        if kind.isCell { return tableRange(containing: range.location) }
        if DocStyle.isBoxed(kind) {
            while range.location > 0 {
                let prev = text.paragraphRange(for: NSRange(location: range.location - 1, length: 0))
                guard DocStyle.blockKind(storage, paragraph: prev) == kind else { break }
                range = NSUnionRange(prev, range)
            }
            while let (p, k) = next(), k == kind { range = NSUnionRange(range, p) }
        } else if let depth = kind.listDepth {
            while let (p, k) = next(), let d = k.listDepth, d > depth { range = NSUnionRange(range, p) }
        }
        return range
    }

    /// The block's outline in view coordinates.
    private func blockRect(_ range: NSRange) -> NSRect? {
        guard let layout = layoutManager, let container = textContainer else { return nil }
        if kind(at: range.location).isCell { return tableGeometry(range)?.frame }
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let origin = textContainerOrigin
        return layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
    }

    /// The grip sits in the left margin, level with the block's first line.
    private func gripRect(for range: NSRange) -> NSRect? {
        guard let layout = layoutManager, let rect = blockRect(range) else { return nil }
        let origin = textContainerOrigin
        let kind = kind(at: range.location)
        let centerY: CGFloat
        if kind.isCell || kind.isImage {
            centerY = rect.minY + 16
        } else if kind == .rule {
            centerY = rect.midY
        } else {
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let baseline = line.minY + layout.location(forGlyphAt: glyph).y
            centerY = origin.y + baseline - DocStyle.font(kind: kind, inline: []).capHeight / 2
        }
        let x = origin.x + (textContainer?.lineFragmentPadding ?? 0) - 28
        return NSRect(x: x.rounded(), y: (centerY - 13).rounded(), width: 20, height: 26)
    }

    private func updateBlockHover(at point: NSPoint) {
        var hover: (range: NSRange, grip: NSRect, lit: Bool)?
        if let storage = textStorage, storage.length > 0,
           let range = blockRange(containing: min(characterIndexForInsertion(at: point), storage.length)),
           let rect = blockRect(range), let grip = gripRect(for: range),
           point.y >= rect.minY - 4, point.y <= rect.maxY + 4, point.x >= grip.minX - 8 {
            hover = (range, grip, grip.insetBy(dx: -3, dy: -2).contains(point))
        }
        if hover?.range != blockHover?.range || hover?.lit != blockHover?.lit {
            blockHover = hover
            handleOverlay.needsDisplay = true
        }
        if hover?.lit == true { NSCursor.openHand.set() }
    }

    /// Six dots in the margin beside the hovered block, and the line
    /// showing where a dragged block will land.
    private func drawBlockHandle() {
        if let hover = blockHover {
            if hover.lit || blockDrop != nil {
                DocPalette.handleHover.setFill()
                NSBezierPath(roundedRect: hover.grip, xRadius: 4, yRadius: 4).fill()
            }
            // Six dots, two per row: big and bright enough to read as a
            // grab handle on either theme.
            let active = hover.lit || blockDrop != nil
            DocPalette.text.withAlphaComponent(active ? 1 : 0.6).setFill()
            let dot: CGFloat = 3.5
            let gap: CGFloat = 6.5
            for column in 0..<2 {
                for row in 0..<3 {
                    let center = NSPoint(
                        x: hover.grip.midX + (CGFloat(column) - 0.5) * gap,
                        y: hover.grip.midY + (CGFloat(row) - 1) * gap
                    )
                    NSBezierPath(ovalIn: NSRect(
                        x: center.x - dot / 2, y: center.y - dot / 2, width: dot, height: dot
                    )).fill()
                }
            }
        }
        if let drop = blockDrop, let container = textContainer {
            let pad = container.lineFragmentPadding
            DocPalette.link.setFill()
            NSBezierPath(
                roundedRect: NSRect(
                    x: textContainerOrigin.x + pad, y: drop.y.rounded() - 1.5,
                    width: container.size.width - 2 * pad, height: 3
                ),
                xRadius: 1.5, yRadius: 1.5
            ).fill()
        }
    }

    /// The boundary a block dropped at `point` would move to: above the
    /// block under the pointer when the pointer is in its top half,
    /// below it otherwise. nil where the move would change nothing.
    private func dropTarget(at point: NSPoint, moving source: NSRange) -> (index: Int, y: CGFloat)? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        let index = min(characterIndexForInsertion(at: point), storage.length)
        guard let block = blockRange(containing: index) ?? blockRange(containing: max(0, index - 1)),
              let rect = blockRect(block) else { return nil }
        let above = point.y < rect.midY
        let target = above ? block.location : NSMaxRange(block)
        guard target < source.location || target > NSMaxRange(source) else { return nil }
        return (target, above ? rect.minY - 3 : rect.maxY + 3)
    }

    private func handleBlockMouseDown(_ event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        updateBlockHover(at: point)
        guard let hover = blockHover, hover.lit, let window else { return false }
        let source = hover.range
        var dragged = false
        NSCursor.closedHand.push()
        tracking: while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let here = convert(next.locationInWindow, from: nil)
            if next.type == .leftMouseUp { break tracking }
            if !dragged, hypot(here.x - point.x, here.y - point.y) < 3 { continue }
            dragged = true
            autoscroll(with: next)
            blockDrop = dropTarget(at: convert(next.locationInWindow, from: nil), moving: source)
            handleOverlay.needsDisplay = true
            displayIfNeeded()
        }
        NSCursor.pop()
        let drop = blockDrop
        blockDrop = nil
        handleOverlay.needsDisplay = true
        window.makeFirstResponder(self)
        if dragged {
            if let drop { moveBlock(source, to: drop.index) }
        } else {
            // A plain click selects the block.
            var content = source
            if text.character(at: NSMaxRange(content) - 1) == 0x0A { content.length -= 1 }
            setSelectedRange(content)
        }
        return true
    }

    /// Moves whole paragraphs `source` to the paragraph boundary
    /// `destination`, as one undoable edit.
    func moveBlock(_ source: NSRange, to destination: Int) {
        guard let storage = textStorage, source.length > 0, NSMaxRange(source) <= storage.length,
              destination >= 0, destination <= storage.length,
              destination < source.location || destination > NSMaxRange(source) else { return }
        func newline(_ kind: DocBlockKind) -> NSAttributedString {
            NSAttributedString(string: "\n", attributes: [.docBlock: kind.token])
        }
        func endsWithNewline(_ a: NSAttributedString) -> Bool {
            a.length > 0 && (a.string as NSString).character(at: a.length - 1) == 0x0A
        }
        func lastParagraph(_ a: NSAttributedString) -> NSRange {
            (a.string as NSString).paragraphRange(for: NSRange(location: max(0, a.length - 1), length: 0))
        }
        func lastKind(_ a: NSAttributedString) -> DocBlockKind {
            DocStyle.blockKind(a, paragraph: lastParagraph(a))
        }
        // Every paragraph that changes place must carry its own newline;
        // only the document's final paragraph may lack one.
        let piece = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: source))
        if !endsWithNewline(piece) { piece.append(newline(lastKind(piece))) }
        let up = destination < source.location
        let between = up
            ? NSRange(location: destination, length: source.location - destination)
            : NSRange(location: NSMaxRange(source), length: destination - NSMaxRange(source))
        let rest = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: between))
        if rest.length > 0, !endsWithNewline(rest) { rest.append(newline(lastKind(rest))) }
        let span = NSMutableAttributedString()
        span.append(up ? piece : rest)
        span.append(up ? rest : piece)
        let range = NSRange(location: min(source.location, destination), length: source.length + between.length)
        if NSMaxRange(range) == storage.length, span.length > 0 {
            if lastKind(span).isCell {
                // A table at the end keeps a paragraph under it.
                span.append(newline(.paragraph))
            } else if !endsWithNewline(storage), lastParagraph(span).length > 1 {
                // The document didn't end in a newline: it still doesn't.
                span.deleteCharacters(in: NSRange(location: span.length - 1, length: 1))
            }
        }
        structural = true
        defer { structural = false }
        guard shouldChangeText(in: range, replacementString: span.string) else { return }
        storage.replaceCharacters(in: range, with: span)
        didChangeText()
        let landed = up ? range.location : range.location + rest.length
        setSelectedRange(NSRange(location: min(landed, text.length), length: 0))
        scrollRangeToVisible(selectedRange())
    }

    // MARK: Table handles (hover to see what can be grabbed)

    /// Where a table sits on screen: its outline and the x of each
    /// border between two columns (view coordinates).
    struct TableGeometry {
        let range: NSRange
        let frame: NSRect
        let borders: [CGFloat]

        var addRowBar: NSRect { NSRect(x: frame.minX, y: frame.maxY + 4, width: frame.width, height: 14) }
        var addColumnBar: NSRect { NSRect(x: frame.maxX + 4, y: frame.minY, width: 14, height: frame.height) }
    }

    enum TablePart: Equatable {
        case inside
        case border(Int)
        case addRow
        case addColumn
    }

    private var tableHover: (geometry: TableGeometry, part: TablePart)?
    /// The guide line while a column border is being dragged.
    private var tableDragX: CGFloat?
    private var handleTracking: NSTrackingArea?

    func tableGeometry(_ range: NSRange) -> TableGeometry? {
        guard let storage = textStorage, let layout = layoutManager, range.length > 0,
              NSMaxRange(range) <= storage.length else { return nil }
        let origin = textContainerOrigin
        var union = NSRect.null
        var firstRow: [NSRect] = []
        var loc = range.location
        while loc < NSMaxRange(range) {
            let para = text.paragraphRange(for: NSRange(location: loc, length: 0))
            guard para.length > 0,
                  case let .cell(_, row, _, _, _) = DocStyle.blockKind(storage, paragraph: para),
                  let style = storage.attribute(.paragraphStyle, at: para.location, effectiveRange: nil) as? NSParagraphStyle,
                  let block = style.textBlocks.first else { return nil }
            let glyphs = layout.glyphRange(forCharacterRange: para, actualCharacterRange: nil)
            let rect = layout.boundsRect(for: block, glyphRange: glyphs).offsetBy(dx: origin.x, dy: origin.y)
            union = union.union(rect)
            if row == 0 { firstRow.append(rect) }
            loc = NSMaxRange(para)
        }
        guard !union.isNull, !firstRow.isEmpty else { return nil }
        return TableGeometry(range: range, frame: union, borders: firstRow.dropLast().map(\.maxX))
    }

    private func tablePart(at point: NSPoint) -> (TableGeometry, TablePart)? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        let index = min(characterIndexForInsertion(at: point), storage.length)
        let para = text.paragraphRange(for: NSRange(location: index, length: 0))
        // The table under the pointer, or the one ending just above it
        // (the add-row bar hangs below the last row).
        guard let range = tableRange(containing: index)
                ?? (para.location > 0 ? tableRange(containing: para.location - 1) : nil),
              let geometry = tableGeometry(range),
              geometry.frame.insetBy(dx: -24, dy: -22).contains(point) else { return nil }
        if geometry.addRowBar.insetBy(dx: 0, dy: -3).contains(point) { return (geometry, .addRow) }
        if geometry.addColumnBar.insetBy(dx: -3, dy: 0).contains(point) { return (geometry, .addColumn) }
        if point.y >= geometry.frame.minY, point.y <= geometry.frame.maxY,
           let i = geometry.borders.firstIndex(where: { abs($0 - point.x) <= 4 }) {
            return (geometry, .border(i))
        }
        return (geometry, .inside)
    }

    private func clearTableHover() {
        guard tableHover != nil || tableDragX != nil || blockHover != nil || blockDrop != nil else { return }
        tableHover = nil
        tableDragX = nil
        blockHover = nil
        blockDrop = nil
        handleOverlay.needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let handleTracking { removeTrackingArea(handleTracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil
        )
        addTrackingArea(area)
        handleTracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        // super just put the I-beam back: re-assert a handle's cursor.
        pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    /// Hover is driven by a local mouse-moved monitor, not only the
    /// tracking area: NSTextView manages its own tracking and the
    /// area-delivered `mouseMoved` never reached this view reliably —
    /// the grip could be dragged (mouseDown hit-tests live) but was
    /// never drawn. Same lesson as the sidebar's hover.
    private var moveMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let moveMonitor { NSEvent.removeMonitor(moveMonitor) }
        moveMonitor = nil
        guard window != nil else { return }
        moveMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            if let self, event.window === self.window {
                let point = self.convert(event.locationInWindow, from: nil)
                // Only while the pointer is really over the document —
                // not over a sheet or menu covering it.
                let over = self.window?.contentView?.hitTest(event.locationInWindow)
                if self.visibleRect.contains(point), over === self {
                    self.pointerMoved(to: point)
                } else {
                    self.clearTableHover()
                }
            }
            return event
        }
    }

    /// Updates which handles show for a pointer at `point` (view coords).
    func pointerMoved(to point: NSPoint) {
        let hit = tablePart(at: point)
        if hit?.0.range != tableHover?.geometry.range || hit?.1 != tableHover?.part {
            tableHover = hit.map { (geometry: $0.0, part: $0.1) }
            handleOverlay.needsDisplay = true
        }
        switch hit?.1 {
        case .border: NSCursor.resizeLeftRight.set()
        case .addRow, .addColumn: NSCursor.pointingHand.set()
        default: break
        }
        updateBlockHover(at: point)
    }

    /// The hovered block's grip, for the self-test.
    var blockGripRect: NSRect? { blockHover?.grip }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        clearTableHover()
    }

    /// The handles of the table under the pointer: an add-row bar under
    /// it, an add-column bar beside it, and the column border that a
    /// drag would move — each lit when the pointer is on it.
    private func drawTableHandles() {
        guard let (geometry, part) = tableHover else { return }
        func bar(_ rect: NSRect, lit: Bool) {
            (lit ? DocPalette.handleHover : DocPalette.handleFill).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            let plus = NSBezierPath()
            plus.move(to: NSPoint(x: rect.midX - 3.5, y: rect.midY))
            plus.line(to: NSPoint(x: rect.midX + 3.5, y: rect.midY))
            plus.move(to: NSPoint(x: rect.midX, y: rect.midY - 3.5))
            plus.line(to: NSPoint(x: rect.midX, y: rect.midY + 3.5))
            plus.lineWidth = 1.3
            plus.lineCapStyle = .round
            (lit ? DocPalette.text : DocPalette.secondary).setStroke()
            plus.stroke()
        }
        bar(geometry.addRowBar, lit: part == .addRow)
        bar(geometry.addColumnBar, lit: part == .addColumn)
        var lineX: CGFloat?
        if let tableDragX { lineX = tableDragX }
        else if case let .border(i) = part, i < geometry.borders.count { lineX = geometry.borders[i] }
        if let lineX {
            DocPalette.link.setFill()
            NSBezierPath(
                roundedRect: NSRect(x: lineX.rounded() - 1.5, y: geometry.frame.minY, width: 3, height: geometry.frame.height),
                xRadius: 1.5, yRadius: 1.5
            ).fill()
        }
    }

    /// A click on a handle: drag a border, or add a row / column.
    private func handleTableMouseDown(_ event: NSEvent) -> Bool {
        guard let (geometry, part) = tablePart(at: convert(event.locationInWindow, from: nil)),
              part != .inside, var model = readTable(geometry.range) else { return false }
        switch part {
        case .inside:
            return false
        case .addRow:
            model.rows.append(model.emptyRow)
            writeTable(model, over: geometry.range, caret: (model.rows.count - 1, 0))
        case .addColumn:
            model.insertColumn(at: model.cols)
            writeTable(model, over: geometry.range, caret: (0, model.cols - 1))
        case let .border(index):
            dragColumnBorder(index, geometry: geometry, model: model)
        }
        clearTableHover()
        window?.makeFirstResponder(self)
        return true
    }

    private func dragColumnBorder(_ index: Int, geometry: TableGeometry, model: DocTableModel) {
        guard let window, index < geometry.borders.count else { return }
        let minWidth: CGFloat = 44
        let left = index == 0 ? geometry.frame.minX : geometry.borders[index - 1]
        let right = index + 1 < geometry.borders.count ? geometry.borders[index + 1] : geometry.frame.maxX
        guard right - left > 2 * minWidth else { return }
        tableHover = (geometry, .border(index))
        var x = geometry.borders[index]
        tracking: while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            x = min(max(convert(next.locationInWindow, from: nil).x, left + minWidth), right - minWidth)
            tableDragX = x
            handleOverlay.needsDisplay = true
            displayIfNeeded()
            if next.type == .leftMouseUp { break tracking }
        }
        tableDragX = nil
        guard abs(x - geometry.borders[index]) >= 1 else { return }
        var edges = [geometry.frame.minX] + geometry.borders + [geometry.frame.maxX]
        edges[index + 1] = x
        setColumnWidths(
            (0..<model.cols).map { (edges[$0 + 1] - edges[$0]) / geometry.frame.width },
            in: geometry.range
        )
    }

    /// Column shares (fractions of the table) → stored widths. Snapped
    /// to 2% steps that sum to exactly 100%, which is what one dash of
    /// the markdown delimiter row stands for — so a save and reload
    /// gives back the same widths.
    func setColumnWidths(_ fractions: [CGFloat], in range: NSRange) {
        guard var model = readTable(range), fractions.count == model.cols else { return }
        var widths = fractions.map { max(60, Int(($0 * 50).rounded()) * 20) }
        if let widest = widths.indices.max(by: { widths[$0] < widths[$1] }) {
            widths[widest] += 1000 - widths.reduce(0, +)
        }
        model.setWidths(widths)
        var caret: (row: Int, col: Int) = (0, 0)
        if case let .cell(_, row, col, _, _) = currentKind, NSLocationInRange(selectedRange().location, range) {
            caret = (row, col)
        }
        writeTable(model, over: range, caret: caret)
    }

    /// A new empty table under the current block, cursor in its first cell.
    func insertTable(rows: Int = 3, cols: Int = 3) {
        guard let storage = textStorage, !currentKind.isCell else { return }
        var para = currentParagraph
        let content = paragraphContent(para)
        if content.isEmpty, currentKind != .paragraph {
            setKind(.paragraph)
            para = currentParagraph
        }
        let model = DocTableModel(
            id: String(UUID().uuidString.prefix(8)).lowercased(),
            aligns: Array(repeating: "n", count: cols),
            rows: Array(repeating: Array(repeating: NSAttributedString(), count: cols), count: rows)
        )
        let insertion = NSMutableAttributedString()
        var at = para.location
        if !content.isEmpty {
            at = NSMaxRange(para)
            if text.character(at: at - 1) != 0x0A {
                insertion.append(NSAttributedString(string: "\n", attributes: [.docBlock: currentKind.token]))
            }
        }
        let lead = insertion.length
        insertion.append(tableString(model))
        if at >= text.length {
            // Keep a paragraph under the table (see DocText.attributed).
            insertion.append(NSAttributedString(string: "\n", attributes: [.docBlock: DocBlockKind.paragraph.token]))
        }
        structural = true
        defer { structural = false }
        guard shouldChangeText(in: NSRange(location: at, length: 0), replacementString: insertion.string) else { return }
        storage.insert(insertion, at: at)
        didChangeText()
        setSelectedRange(NSRange(location: at + lead, length: 0))
    }

    /// Tables only survive edits that keep them whole. Typing inside one
    /// cell is fine; anything that would delete a cell boundary without
    /// taking the entire table, or push a line break into a cell, is
    /// refused. Houston's own table rewrites and undo pass through.
    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        if !structural, let replacementString,
           undoManager?.isUndoing != true, undoManager?.isRedoing != true,
           !tableAllows(affectedCharRange, replacementString) {
            return false
        }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }

    private func tableAllows(_ range: NSRange, _ replacement: String) -> Bool {
        guard let storage = textStorage, storage.length > 0, range.location <= text.length else { return true }
        let startsInCell = kind(at: range.location).isCell
        if startsInCell, replacement.contains(where: \.isNewline) { return false }
        guard range.length > 0 else { return true }
        let end = min(NSMaxRange(range), text.length)
        var touched = false
        var scan = range.location
        while scan < end {
            let hit = text.range(of: "\n", options: [], range: NSRange(location: scan, length: end - scan))
            guard hit.location != NSNotFound else { break }
            if DocStyle.kind(of: storage.attributes(at: hit.location, effectiveRange: nil)).isCell {
                touched = true
                // A cell boundary goes only when its whole table goes.
                guard let table = tableRange(containing: hit.location),
                      table.location >= range.location, NSMaxRange(table) <= end else { return false }
                scan = NSMaxRange(table)
            } else {
                scan = hit.location + 1
            }
        }
        if !touched, !startsInCell, end < text.length, text.character(at: end - 1) == 0x0A, kind(at: end).isCell {
            // Would pull the paragraph above into the table's first cell.
            return false
        }
        return true
    }

    /// The event whose table menu is already up: a control-click can reach
    /// both `menu(for:)` and `mouseDown`.
    private var tableMenuEvent: TimeInterval = -1

    /// A right-click (or control-click) in a table cell: the row / column
    /// commands above the text view's own items, drawn as Houston's menu.
    /// False outside a table, where the text view's menu stays AppKit's.
    private func presentTableMenu(for event: NSEvent) -> Bool {
        if event.timestamp == tableMenuEvent, MenuPresenter.isOpen { return true }
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        guard kind(at: index).isCell else { return false }
        let menu = super.menu(for: event) ?? NSMenu()
        if !NSLocationInRange(index, selectedRange()) {
            setSelectedRange(NSRange(location: index, length: 0))
        }
        let items: [(String, Selector)?] = [
            ("Insert Row Above", #selector(tableInsertRowAbove(_:))),
            ("Insert Row Below", #selector(tableInsertRowBelow(_:))),
            ("Insert Column Left", #selector(tableInsertColumnLeft(_:))),
            ("Insert Column Right", #selector(tableInsertColumnRight(_:))),
            nil,
            ("Delete Row", #selector(tableDeleteRow(_:))),
            ("Delete Column", #selector(tableDeleteColumn(_:))),
            ("Delete Table", #selector(tableDelete(_:))),
            nil,
        ]
        for (i, entry) in items.enumerated() {
            guard let entry else { menu.insertItem(.separator(), at: i); continue }
            let item = NSMenuItem(title: entry.0, action: entry.1, keyEquivalent: "")
            item.target = self
            menu.insertItem(item, at: i)
        }
        tableMenuEvent = event.timestamp
        MenuPresenter.popUpContextMenu(menu)
        return true
    }

    override func rightMouseDown(with event: NSEvent) {
        // Not passed on: AppKit would put its own menu up as well.
        if presentTableMenu(for: event) { return }
        super.rightMouseDown(with: event)
    }

    /// Nil in a table (Houston's menu is up instead); anywhere else the
    /// text view's own menu, shown by AppKit.
    override func menu(for event: NSEvent) -> NSMenu? {
        if presentTableMenu(for: event) { return nil }
        return super.menu(for: event)
    }

    // MARK: Images

    /// Pick a picture; it's copied into `assets/` beside the document so
    /// the markdown reference stays relative and travels with the repo.
    func chooseImage() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            if let src = DocImages.adopt(file: url.path) {
                self.insertVoid(.image(src: src, alt: ""))
            }
            self.window?.makeFirstResponder(self)
        }
    }

    /// A pasted picture: saved into `assets/`, then inserted.
    func insertImage(_ image: NSImage) {
        guard let src = DocImages.save(image) else { return }
        insertVoid(.image(src: src, alt: ""))
    }

    override func keyDown(with event: NSEvent) {
        if slashIsOpen {
            switch event.keyCode {
            case 125: slashPanel.state.move(1); return
            case 126: slashPanel.state.move(-1); return
            case 36, 76, 48: acceptSlash(); return
            case 53: closeSlash(); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        closeSlash()
        formatPanel.hide()
        return super.resignFirstResponder()
    }

    override func scrollWheel(with event: NSEvent) {
        closeSlash()
        formatPanel.hide()
        clearTableHover()
        super.scrollWheel(with: event)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { closeSlash(); formatPanel.hide() }
        super.viewWillMove(toWindow: newWindow)
    }

    // MARK: Paragraph helpers

    private var text: NSString { string as NSString }

    var currentParagraph: NSRange {
        text.paragraphRange(for: NSRange(location: selectedRange().location, length: 0))
    }

    var currentKind: DocBlockKind {
        guard let storage = textStorage else { return .paragraph }
        return DocStyle.blockKind(storage, paragraph: currentParagraph)
    }

    var currentInline: DocInline {
        let sel = selectedRange()
        if sel.length > 0, let storage = textStorage, sel.location < storage.length {
            return DocStyle.inline(of: storage.attributes(at: sel.location, effectiveRange: nil))
        }
        return DocStyle.inline(of: typingAttributes)
    }

    var currentLink: String? {
        let sel = selectedRange()
        guard let storage = textStorage else { return nil }
        let at = sel.length > 0 ? sel.location : max(0, sel.location - 1)
        guard at < storage.length else { return nil }
        let v = storage.attribute(.link, at: at, effectiveRange: nil)
        return (v as? URL)?.absoluteString ?? v as? String
    }

    /// Text of the paragraph before the insertion point (no newline).
    private func paragraphPrefix() -> String {
        let para = currentParagraph
        let upTo = selectedRange().location - para.location
        return text.substring(with: NSRange(location: para.location, length: max(0, upTo)))
    }

    private func paragraphContent(_ para: NSRange) -> String {
        var r = para
        if r.length > 0, text.character(at: NSMaxRange(r) - 1) == 0x0A { r.length -= 1 }
        return text.substring(with: r)
    }

    /// Sets the block kind on whole paragraphs (undoable).
    func setKind(_ kind: DocBlockKind, in range: NSRange? = nil) {
        guard let storage = textStorage else { return }
        let target = text.paragraphRange(for: range ?? selectedRange())
        let sel = selectedRange()
        // Table cells keep their kind: a cell can't become a heading.
        var hitsCell = false
        if target.length > 0 {
            storage.enumerateAttribute(.docBlock, in: target, options: []) { value, _, stop in
                if (value as? String)?.hasPrefix("tc:") == true { hitsCell = true; stop.pointee = true }
            }
        }
        guard !hitsCell else { return }
        if target.length == 0 {
            // Empty document / empty trailing paragraph: the kind rides
            // the typing attributes until a character lands.
            var attrs = typingAttributes
            attrs[.docBlock] = kind.token
            attrs[.font] = DocStyle.font(kind: kind, inline: DocStyle.inline(of: attrs))
            attrs[.paragraphStyle] = DocStyle.paragraphStyle(kind: kind)
            typingAttributes = attrs
            if storage.length == 0 {
                // Give the layout manager a paragraph to decorate.
                insertText(NSAttributedString(string: "", attributes: attrs), replacementRange: sel)
            }
            docDelegate?.docSelectionDidChange(self)
            return
        }
        guard shouldChangeText(in: target, replacementString: nil) else { return }
        storage.beginEditing()
        storage.addAttribute(.docBlock, value: kind.token, range: target)
        storage.endEditing()
        didChangeText()
        setSelectedRange(sel)
        var attrs = typingAttributes
        attrs[.docBlock] = kind.token
        typingAttributes = attrs
        docDelegate?.docSelectionDidChange(self)
    }

    func toggleInline(_ flag: DocInline) {
        guard let storage = textStorage else { return }
        let sel = selectedRange()
        if sel.length == 0 {
            var attrs = typingAttributes
            var inline = DocStyle.inline(of: attrs)
            if inline.contains(flag) { inline.remove(flag) } else { inline.insert(flag) }
            attrs[.docInline] = NSNumber(value: inline.rawValue)
            attrs[.font] = DocStyle.font(kind: currentKind, inline: inline)
            attrs[.backgroundColor] = inline.contains(.code) ? DocPalette.inlineCodeFill : nil
            typingAttributes = attrs
            docDelegate?.docSelectionDidChange(self)
            return
        }
        var all = true
        storage.enumerateAttribute(.docInline, in: sel, options: []) { v, _, stop in
            let inline = DocInline(rawValue: (v as? NSNumber)?.uint8Value ?? 0)
            if !inline.contains(flag) { all = false; stop.pointee = true }
        }
        guard shouldChangeText(in: sel, replacementString: nil) else { return }
        storage.beginEditing()
        storage.enumerateAttribute(.docInline, in: sel, options: []) { v, sub, _ in
            var inline = DocInline(rawValue: (v as? NSNumber)?.uint8Value ?? 0)
            if all { inline.remove(flag) } else { inline.insert(flag) }
            storage.addAttribute(.docInline, value: NSNumber(value: inline.rawValue), range: sub)
        }
        storage.endEditing()
        didChangeText()
        setSelectedRange(sel)
        docDelegate?.docSelectionDidChange(self)
    }

    func setLink(_ url: String?) {
        guard let storage = textStorage else { return }
        var sel = selectedRange()
        if sel.length == 0, let url, !url.isEmpty {
            // Nothing selected: the URL becomes linked text.
            let attrs = typingAttributes.merging([.link: url]) { $1 }
            insertText(NSAttributedString(string: url, attributes: attrs), replacementRange: sel)
            sel = NSRange(location: sel.location, length: (url as NSString).length)
        }
        guard sel.length > 0, shouldChangeText(in: sel, replacementString: nil) else { return }
        storage.beginEditing()
        if let url, !url.isEmpty {
            storage.addAttribute(.link, value: url, range: sel)
        } else {
            storage.removeAttribute(.link, range: sel)
        }
        storage.endEditing()
        didChangeText()
        setSelectedRange(sel)
        docDelegate?.docSelectionDidChange(self)
    }

    func insertRule() { insertVoid(.rule) }

    /// A block with no text of its own (divider, image) on its own line.
    func insertVoid(_ kind: DocBlockKind) {
        guard !currentKind.isCell else { return }
        let para = currentParagraph
        let content = paragraphContent(para)
        var insertion = NSMaxRange(para)
        let rule = NSMutableAttributedString()
        if !content.isEmpty, text.character(at: max(0, insertion - 1)) != 0x0A || insertion == text.length {
            if insertion == text.length, !content.isEmpty {
                rule.append(NSAttributedString(string: "\n", attributes: [.docBlock: currentKind.token]))
            }
        }
        if content.isEmpty { insertion = para.location }
        rule.append(NSAttributedString(string: "\n", attributes: [.docBlock: kind.token]))
        if content.isEmpty, para.length > 0 {
            // Replace the empty paragraph's newline.
            insertText(rule, replacementRange: NSRange(location: para.location, length: 0))
        } else {
            insertText(rule, replacementRange: NSRange(location: insertion, length: 0))
        }
        let after = NSRange(location: insertion + rule.length, length: 0)
        if after.location >= text.length {
            insertText(NSAttributedString(string: "", attributes: typingAttributes), replacementRange: after)
        }
        setSelectedRange(after)
        setKind(.paragraph)
    }

    // MARK: Keys

    override func insertNewline(_ sender: Any?) {
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
            insertLineBreak(sender)
            return
        }
        let para = currentParagraph
        let kind = currentKind
        if kind.isCell { moveCellDown(); return }
        let content = paragraphContent(para)
        let atEnd = selectedRange().location >= NSMaxRange(para) - (para.length > 0 && text.character(at: NSMaxRange(para) - 1) == 0x0A ? 1 : 0)
        // The inserted newline becomes THIS paragraph's anchor character,
        // so it must wear this paragraph's kind — the typing attributes
        // may still hold whatever the cursor last sat on.
        var attrs = typingAttributes
        attrs[.docBlock] = kind.token
        typingAttributes = attrs

        switch kind {
        case .bullet, .numbered, .todo:
            if content.isEmpty {
                // Enter on an empty item leaves the list (outdenting first).
                if let d = kind.listDepth, d > 0 { setKind(kind.withListDepth(d - 1)) }
                else { setKind(.paragraph) }
                return
            }
            super.insertNewline(sender)
            // The next to-do starts unticked.
            setKind(kind.unchecked)
        case .quote, .callout:
            if content.isEmpty { setKind(.paragraph); return }
            super.insertNewline(sender)
            setKind(kind)
        case .code, .raw:
            // Two empty lines then Enter: step out of the block.
            if content.isEmpty, para.location > 0 {
                let prev = text.paragraphRange(for: NSRange(location: para.location - 1, length: 0))
                if paragraphContent(prev).isEmpty,
                   DocStyle.blockKind(textStorage!, paragraph: prev) == kind {
                    insertText("", replacementRange: NSRange(location: prev.location, length: para.location - prev.location))
                    setKind(.paragraph)
                    return
                }
            }
            super.insertNewline(sender)
            setKind(kind)
        case .heading:
            super.insertNewline(sender)
            setKind(atEnd ? .paragraph : kind)
        case .rule, .image:
            super.insertNewline(sender)
            setKind(.paragraph)
        case .cell:
            break
        case .paragraph:
            if content == "---" || content == "***" {
                // The typed rule: swap the dashes for a rule paragraph.
                let r = NSRange(location: para.location, length: (content as NSString).length)
                insertText("", replacementRange: r)
                setKind(.rule, in: NSRange(location: para.location, length: 0))
                super.insertNewline(sender)
                setKind(.paragraph)
                return
            }
            super.insertNewline(sender)
            setKind(.paragraph)
        }
    }

    override func insertTab(_ sender: Any?) {
        let kind = currentKind
        if kind.isCell { moveCell(1); return }
        if let d = kind.listDepth {
            setKind(kind.withListDepth(min(d + 1, 5)))
        } else if case .code = kind {
            insertText("    ", replacementRange: selectedRange())
        } else if kind == .raw {
            insertText("\t", replacementRange: selectedRange())
        }
    }

    override func insertBacktab(_ sender: Any?) {
        let kind = currentKind
        if kind.isCell { moveCell(-1); return }
        if let d = kind.listDepth, d > 0 { setKind(kind.withListDepth(d - 1)) }
    }

    override func deleteBackward(_ sender: Any?) {
        let sel = selectedRange()
        let para = currentParagraph
        guard sel.length == 0, sel.location == para.location else {
            super.deleteBackward(sender)
            return
        }
        let kind = currentKind
        switch kind {
        case .bullet, .numbered, .todo:
            if let d = kind.listDepth, d > 0 { setKind(kind.withListDepth(d - 1)) }
            else { setKind(.paragraph) }
        case .quote, .heading, .rule, .callout:
            setKind(.paragraph)
        case .cell:
            // A cell's edge is a wall: nothing merges across it.
            return
        case .image:
            insertText("", replacementRange: para)
        case .code, .raw:
            // First line of the block → paragraph; inner lines join.
            if para.location == 0 {
                setKind(.paragraph)
            } else {
                let prev = text.paragraphRange(for: NSRange(location: para.location - 1, length: 0))
                if DocStyle.blockKind(textStorage!, paragraph: prev) == kind {
                    super.deleteBackward(sender)
                } else {
                    setKind(.paragraph)
                }
            }
        case .paragraph:
            guard para.location > 0, let storage = textStorage else {
                super.deleteBackward(sender)
                return
            }
            // Joining onto the previous paragraph keeps ITS kind.
            let prev = text.paragraphRange(for: NSRange(location: para.location - 1, length: 0))
            let prevKind = DocStyle.blockKind(storage, paragraph: prev)
            if prevKind.isCell {
                // Never merge into a table: step into its last cell.
                setSelectedRange(NSRange(location: para.location - 1, length: 0))
                return
            }
            if prevKind == .rule || prevKind.isImage {
                // Backspacing into a rule or an image removes it.
                insertText("", replacementRange: NSRange(location: prev.location, length: prev.length))
                return
            }
            super.deleteBackward(sender)
            setKind(prevKind, in: NSRange(location: selectedRange().location, length: 0))
        }
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        guard let typed = string as? String ?? (string as? NSAttributedString)?.string else { return }
        if typed == "/" { openSlashIfTriggered(); return }
        guard typed == " " || typed == "`" else { return }
        applyInputRule()
    }

    /// Markdown shortcuts at the start of a paragraph: `# `, `- `,
    /// `1. `, `> `, "```" (TipTap's input rules, the ones people type
    /// without thinking).
    private func applyInputRule() {
        let kind = currentKind
        let para = currentParagraph
        let prefix = paragraphPrefix()
        var target: DocBlockKind?
        if case .code = kind { return }
        if kind == .raw { return }
        if prefix == "```" {
            target = .code(lang: "")
        } else if prefix.hasSuffix(" ") {
            let head = String(prefix.dropLast())
            if head.allSatisfy({ $0 == "#" }), (1...6).contains(head.count) {
                target = .heading(head.count)
            } else if head == "-" || head == "*" || head == "+" {
                target = .bullet(depth: kind.listDepth ?? 0)
            } else if head == ">" {
                target = .quote
            } else if head == "[]" || head == "[ ]" || head == "[x]" {
                target = .todo(checked: head == "[x]", depth: kind.listDepth ?? 0)
            } else if head.count <= 3, head.allSatisfy(\.isNumber), head.hasSuffix("") {
                target = nil
            } else if head.hasSuffix("."), head.dropLast().allSatisfy(\.isNumber), !head.dropLast().isEmpty {
                target = .numbered(depth: kind.listDepth ?? 0)
            }
        }
        guard let target, kind == .paragraph || (kind.isList && target.isList) else { return }
        insertText("", replacementRange: NSRange(location: para.location, length: (prefix as NSString).length))
        setKind(target, in: NSRange(location: para.location, length: 0))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == [.command] {
            switch key {
            case "b": toggleInline(.bold); return true
            case "i": toggleInline(.italic); return true
            case "e": toggleInline(.code); return true
            case "k": promptForLink(); return true
            case "s": docDelegate?.docRequestsSave(self); return true
            default: break
            }
        }
        if flags == [.command, .shift] {
            switch key {
            case "x": toggleInline(.strike); return true
            case "7", "&": setKind(currentKind.isNumberedList ? .paragraph : .numbered(depth: 0)); return true
            case "8", "*": setKind(currentKind.isBulletList ? .paragraph : .bullet(depth: 0)); return true
            case "9", "(": setDocTodo(nil); return true
            case ".", ">": setKind(currentKind == .quote ? .paragraph : .quote); return true
            default: break
            }
        }
        if flags == [.command, .option] {
            switch key {
            case "0": setKind(.paragraph); return true
            case "1": setKind(.heading(1)); return true
            case "2": setKind(.heading(2)); return true
            case "3": setKind(.heading(3)); return true
            case "c": setKind({ if case .code = currentKind { return .paragraph }; return .code(lang: "") }()); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Menu actions (Format menu; validated via the responder chain)

    @objc func toggleDocBold(_ sender: Any?) { toggleInline(.bold) }
    @objc func toggleDocItalic(_ sender: Any?) { toggleInline(.italic) }
    @objc func toggleDocStrike(_ sender: Any?) { toggleInline(.strike) }
    @objc func toggleDocCode(_ sender: Any?) { toggleInline(.code) }
    @objc func setDocLink(_ sender: Any?) { promptForLink() }
    @objc func setDocParagraph(_ sender: Any?) { setKind(.paragraph) }
    @objc func setDocHeading1(_ sender: Any?) { setKind(.heading(1)) }
    @objc func setDocHeading2(_ sender: Any?) { setKind(.heading(2)) }
    @objc func setDocHeading3(_ sender: Any?) { setKind(.heading(3)) }
    @objc func setDocBullet(_ sender: Any?) { setKind(currentKind.isBulletList ? .paragraph : .bullet(depth: 0)) }
    @objc func setDocNumbered(_ sender: Any?) { setKind(currentKind.isNumberedList ? .paragraph : .numbered(depth: 0)) }
    @objc func setDocTodo(_ sender: Any?) { setKind(currentKind.isTodo ? .paragraph : .todo(checked: false, depth: 0)) }
    @objc func setDocQuote(_ sender: Any?) { setKind(currentKind == .quote ? .paragraph : .quote) }
    @objc func setDocCodeBlock(_ sender: Any?) {
        if case .code = currentKind { setKind(.paragraph) } else { setKind(.code(lang: "")) }
    }
    @objc func insertDocRule(_ sender: Any?) { insertRule() }

    func promptForLink() {
        let alert = NSAlert()
        alert.messageText = "Link"
        alert.informativeText = selectedRange().length > 0
            ? "The selected text links to this URL." : "Inserted as linked text."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "https://"
        field.stringValue = currentLink ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Set Link")
        alert.addButton(withTitle: "Cancel")
        if currentLink != nil { alert.addButton(withTitle: "Remove Link") }
        alert.window.initialFirstResponder = field
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn:
                var url = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !url.isEmpty, !url.contains("://"), !url.hasPrefix("mailto:"), !url.hasPrefix("/") {
                    url = "https://" + url
                }
                self.setLink(url.isEmpty ? nil : url)
            case .alertThirdButtonReturn:
                self.setLink(nil)
            default:
                break
            }
            self.window?.makeFirstResponder(self)
        }
    }

    // MARK: Clipboard — markdown out, markdown in

    override func copy(_ sender: Any?) {
        let sel = selectedRange()
        guard sel.length > 0, let storage = textStorage else { return }
        let sub = storage.attributedSubstring(from: sel)
        var blocks = DocText.blocks(of: sub)
        // Text from inside one cell is just text, not a one-cell table.
        if blocks.count == 1, blocks[0].kind.isCell { blocks[0].kind = .paragraph }
        let md = MarkdownDocument.serialize(blocks)
            .trimmingCharacters(in: .newlines)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(md, forType: .string)
    }

    override func cut(_ sender: Any?) {
        copy(sender)
        delete(sender)
    }

    override func paste(_ sender: Any?) {
        guard var raw = NSPasteboard.general.string(forType: .string) else {
            if let image = NSImage(pasteboard: .general) { insertImage(image) }
            return
        }
        // A cell holds one line: a multi-line paste is flattened.
        let inCell = currentKind.isCell
        if inCell { raw = raw.split(whereSeparator: \.isNewline).joined(separator: " ") }
        let sel = selectedRange()
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
        let blocky = !inCell && lines.count > 1 && lines.contains { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("|") || t.hasPrefix("#") || t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("> ")
                || t.hasPrefix("```") || t.range(of: #"^\d+\. "#, options: .regularExpression) != nil
        }
        if blocky {
            // Multi-line markdown pastes as structure: lists stay lists.
            let parsed = DocText.attributed(MarkdownDocument.parse(raw))
            let para = currentParagraph
            var body = NSMutableAttributedString()
            if paragraphContent(para).isEmpty || sel.location != para.location {
                body = parsed
            } else {
                body = parsed
            }
            if sel.location != para.location, !paragraphContent(para).isEmpty {
                body.insert(NSAttributedString(string: "\n", attributes: typingAttributes), at: 0)
            }
            insertText(body, replacementRange: sel)
        } else {
            let attrs = typingAttributes
            if case .code = currentKind {
                insertText(NSAttributedString(string: raw, attributes: attrs), replacementRange: sel)
            } else {
                // Single paragraph: inline markup is honored, line breaks
                // become paragraphs of the current kind.
                let out = NSMutableAttributedString()
                for (i, line) in lines.enumerated() {
                    if i > 0 { out.append(NSAttributedString(string: "\n", attributes: attrs)) }
                    for run in MarkdownDocument.parseInline(String(line)) {
                        var a = attrs
                        a[.docInline] = NSNumber(value: run.style.union(DocStyle.inline(of: attrs)).rawValue)
                        if let link = run.link { a[.link] = link }
                        out.append(NSAttributedString(string: run.text, attributes: a))
                    }
                }
                insertText(out, replacementRange: sel)
            }
        }
    }
}

extension DocBlockKind {
    var isBulletList: Bool { if case .bullet = self { return true }; return false }
    var isNumberedList: Bool { if case .numbered = self { return true }; return false }
    var isTodo: Bool { if case .todo = self { return true }; return false }
    var isCell: Bool { if case .cell = self { return true }; return false }
    var isImage: Bool { if case .image = self { return true }; return false }
    var isCallout: Bool { if case .callout = self { return true }; return false }
    static func calloutIcon(_ type: String) -> String {
        switch type {
        case "WARNING": "⚠️"
        case "CAUTION": "🛑"
        case "IMPORTANT": "❗"
        default: "💡"
        }
    }
    var isCheckedTodo: Bool { if case .todo(true, _) = self { return true }; return false }
    /// A to-do item with its tick cleared; every other kind unchanged.
    var unchecked: DocBlockKind {
        if case let .todo(_, depth) = self { return .todo(checked: false, depth: depth) }
        return self
    }
}

/// Paints the editor's handles over the page; never takes a click.
final class DocHandleOverlay: NSView {
    var paint: (() -> Void)?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) { paint?() }
}

// MARK: - Tables and images (support)

/// One table read out of the text storage: cell contents by row.
struct DocTableModel {
    var id: String
    var aligns: [String]
    var rows: [[NSAttributedString]]

    var cols: Int { aligns.count }
    var emptyRow: [NSAttributedString] { Array(repeating: NSAttributedString(), count: cols) }

    /// Column widths in thousandths of the table (0 = equal shares).
    var widths: [Int] { aligns.map(DocColumn.width) }

    mutating func setWidths(_ widths: [Int]) {
        for i in aligns.indices where i < widths.count {
            aligns[i] = DocColumn.spec(letter: DocColumn.letter(aligns[i]), width: widths[i])
        }
    }

    /// Adding or removing a column goes back to equal shares.
    mutating func clearWidths() { setWidths(Array(repeating: 0, count: cols)) }

    mutating func insertColumn(at index: Int) {
        clearWidths()
        aligns.insert("n", at: index)
        for i in rows.indices { rows[i].insert(NSAttributedString(), at: index) }
    }
}

/// AppKit lays a table out from `NSTextTableBlock`s on the paragraph
/// style. Cells of one table must share ONE `NSTextTable` object, and a
/// stable block per cell keeps the paragraph style equal between
/// restyles (no relayout on every keystroke) — hence the cache. Main
/// thread only, like everything that touches the text storage.
enum DocTables {
    nonisolated(unsafe) private static var tables: [String: NSTextTable] = [:]
    nonisolated(unsafe) private static var blocks: [String: NSTextTableBlock] = [:]

    /// `permille`: the column's share of the table's width (0 = equal).
    static func block(table id: String, row: Int, col: Int, cols: Int, permille: Int) -> NSTextTableBlock {
        let margin = DocStyle.blockMargin
        let tableKey = id + ":" + String(cols) + ":" + String(Int(margin))
        let key = tableKey + ":" + String(row) + ":" + String(col) + ":" + String(permille)
        if let block = blocks[key] { return block }
        let table = tables[tableKey] ?? {
            let t = NSTextTable()
            t.numberOfColumns = max(1, cols)
            t.layoutAlgorithm = .fixedLayoutAlgorithm
            t.collapsesBorders = true
            t.hidesEmptyCells = false
            t.setContentWidth(100, type: .percentageValueType)
            // Only the TOP margin works on a table (measured: a bottom
            // margin is ignored on the table and on its cells alike), so
            // the space below is added to the paragraph after it — see
            // `restyleParagraph`.
            t.setWidth(margin, type: .absoluteValueType, for: .margin, edge: .minY)
            tables[tableKey] = t
            return t
        }()
        let block = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: col, columnSpan: 1)
        block.setContentWidth(
            permille > 0 ? CGFloat(permille) / 10 : 100 / CGFloat(max(1, cols)), type: .percentageValueType
        )
        block.setWidth(1, type: .absoluteValueType, for: .border)
        block.setWidth(8, type: .absoluteValueType, for: .padding)
        block.setBorderColor(DocPalette.tableBorder)
        block.verticalAlignment = .topAlignment
        if row == 0 { block.backgroundColor = DocPalette.tableHeaderFill }
        blocks[key] = block
        return block
    }
}

/// Pictures referenced by a document: resolved against the folder of
/// the document on screen (one editor is mounted at a time).
enum DocImages {
    nonisolated(unsafe) static var baseDirectory = ""
    nonisolated(unsafe) private static var cache: [String: NSImage] = [:]

    static func path(for src: String) -> String? {
        if src.hasPrefix("http://") || src.hasPrefix("https://") { return nil }
        let clean = src.removingPercentEncoding ?? src
        if clean.hasPrefix("file://") { return URL(string: src)?.path }
        if clean.hasPrefix("/") { return clean }
        if clean.hasPrefix("~") { return (clean as NSString).expandingTildeInPath }
        return (baseDirectory as NSString).appendingPathComponent(clean)
    }

    static func image(_ src: String) -> NSImage? {
        guard let path = path(for: src) else { return nil }
        if let hit = cache[path] { return hit }
        guard let image = NSImage(contentsOfFile: path), image.size.width > 0 else { return nil }
        cache[path] = image
        return image
    }

    /// The size an image is shown at: never wider than the text column,
    /// never taller than 460pt. A missing image gets a 40pt placeholder.
    static func displaySize(_ src: String) -> NSSize {
        guard let size = image(src)?.size, size.width > 0, size.height > 0 else {
            return NSSize(width: 0, height: 40)
        }
        let scale = min(1, (DocStyle.maxTextWidth - 12) / size.width, 460 / size.height)
        return NSSize(width: size.width * scale, height: size.height * scale)
    }

    private static func assetsDirectory() -> String? {
        guard !baseDirectory.isEmpty else { return nil }
        let dir = (baseDirectory as NSString).appendingPathComponent("assets")
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            return dir
        } catch {
            return nil
        }
    }

    private static func freeName(_ name: String, in dir: String) -> String {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = name
        var n = 2
        while FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent(candidate)) {
            candidate = base + "-" + String(n) + (ext.isEmpty ? "" : "." + ext)
            n += 1
        }
        return candidate
    }

    private static func reference(_ name: String) -> String {
        "assets/" + (name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name)
            .replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
    }

    /// Copies a chosen file into `assets/`; returns its markdown src.
    static func adopt(file: String) -> String? {
        guard let dir = assetsDirectory() else { return nil }
        let name = freeName((file as NSString).lastPathComponent, in: dir)
        do {
            try FileManager.default.copyItem(atPath: file, toPath: (dir as NSString).appendingPathComponent(name))
            return reference(name)
        } catch {
            return nil
        }
    }

    /// Writes a pasted image into `assets/` as PNG.
    static func save(_ image: NSImage) -> String? {
        guard let dir = assetsDirectory(), let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return nil }
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let name = freeName("image-" + stamp.string(from: Date()) + ".png", in: dir)
        do {
            try png.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
            return reference(name)
        } catch {
            return nil
        }
    }
}

// MARK: - Selection toolbar (floats over selected text)

@MainActor
final class DocFormatState: ObservableObject {
    @Published var inline: DocInline = []
    @Published var kind: DocBlockKind = .paragraph
    @Published var hasLink = false
    weak var view: DocTextView?
}

private struct DocFormatBar: View {
    @ObservedObject var state: DocFormatState

    var body: some View {
        // The floating toolbar: padding 4, controls 4 apart.
        HStack(spacing: 4) {
            block("pilcrow", "Text", state.kind == .paragraph) { $0.setKind(.paragraph) }
            block("heading-1", "Heading 1", state.kind == .heading(1)) { $0.setKind(.heading(1)) }
            block("heading-2", "Heading 2", state.kind == .heading(2)) { $0.setKind(.heading(2)) }
            block("heading-3", "Heading 3", state.kind == .heading(3)) { $0.setKind(.heading(3)) }
            divider
            block("bold", "Bold (⌘B)", state.inline.contains(.bold)) { $0.toggleInline(.bold) }
            block("italic", "Italic (⌘I)", state.inline.contains(.italic)) { $0.toggleInline(.italic) }
            block("strikethrough", "Strikethrough (⇧⌘X)", state.inline.contains(.strike)) { $0.toggleInline(.strike) }
            block("code", "Inline code (⌘E)", state.inline.contains(.code)) { $0.toggleInline(.code) }
            block("link", "Link (⌘K)", state.hasLink) { $0.promptForLink() }
            divider
            block("list", "Bulleted list", state.kind.isBulletList) { $0.setDocBullet(nil) }
            block("list-ordered", "Numbered list", state.kind.isNumberedList) { $0.setDocNumbered(nil) }
            block("list-checks", "To-do list", state.kind.isTodo) { $0.setDocTodo(nil) }
            block("text-quote", "Quote", state.kind == .quote) { $0.setDocQuote(nil) }
        }
        .padding(4)
        .floatingSurface()
        // Room for the surface's shadow: the panel is sized to this view
        // and a window clips whatever is drawn past its edge.
        .padding(DocFloat.shadowPad)
        .fixedSize()
    }

    private var divider: some View {
        Rectangle().fill(Theme.border).frame(width: 1, height: 16).padding(.horizontal, 2)
    }

    private func block(
        _ icon: String, _ help: String, _ active: Bool, _ action: @escaping (DocTextView) -> Void
    ) -> some View {
        DocToolButton(icon: icon, help: help, active: active) {
            if let view = state.view { action(view) }
        }
    }
}

/// The floating panels draw the paradigm's own shadow, so each window is
/// its surface plus this much clear margin on every side (and the system
/// window shadow is off).
private enum DocFloat {
    static let shadowPad: CGFloat = 12
}

private final class DocFormatHostingView: NSHostingView<DocFormatBar> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The format bar's window: borderless, never key, so the selection it
/// acts on stays selected.
@MainActor
final class DocFormatPanel {
    let state = DocFormatState()
    private var panel: NSPanel?
    private var host: DocFormatHostingView?

    func show(above anchor: NSRect, in window: NSWindow) {
        let panel = self.panel ?? {
            let p = NSPanel(
                contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: true
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.isReleasedWhenClosed = false
            let host = DocFormatHostingView(rootView: DocFormatBar(state: state))
            p.contentView = host
            self.host = host
            self.panel = p
            return p
        }()
        panel.appearance = window.effectiveAppearance
        // `size` is the bar itself; the window adds the shadow margin.
        let pad = DocFloat.shadowPad
        let fitting = host?.fittingSize ?? NSSize(width: 520 + pad * 2, height: 40 + pad * 2)
        let size = NSSize(width: fitting.width - pad * 2, height: fitting.height - pad * 2)
        var origin = NSPoint(x: anchor.minX - 6, y: anchor.maxY + 8)
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            // No room above the selection: sit under it.
            if origin.y + size.height > visible.maxY { origin.y = anchor.minY - size.height - 8 }
            origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
        }
        panel.setFrame(
            NSRect(origin: origin, size: size).insetBy(dx: -pad, dy: -pad), display: true
        )
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
    }

    func hide() {
        guard let panel, panel.parent != nil || panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}

// MARK: - Slash commands ("/" menu)

/// One entry of the "/" menu. Typing after the slash filters by title
/// and keywords; the hint is the markdown shortcut that does the same.
struct DocSlashCommand: Identifiable {
    enum Action {
        case kind(DocBlockKind)
        case rule, table, image, link, date
    }

    let id: String
    let title: String
    let detail: String
    let icon: String
    let hint: String
    let keywords: [String]
    let action: Action

    static let all: [DocSlashCommand] = [
        .init(id: "text", title: "Text", detail: "Plain paragraph", icon: "pilcrow", hint: "",
              keywords: ["paragraph", "plain", "p"], action: .kind(.paragraph)),
        .init(id: "h1", title: "Heading 1", detail: "Big section title", icon: "heading-1", hint: "#",
              keywords: ["h1", "title"], action: .kind(.heading(1))),
        .init(id: "h2", title: "Heading 2", detail: "Section title", icon: "heading-2", hint: "##",
              keywords: ["h2", "subtitle"], action: .kind(.heading(2))),
        .init(id: "h3", title: "Heading 3", detail: "Small title", icon: "heading-3", hint: "###",
              keywords: ["h3"], action: .kind(.heading(3))),
        .init(id: "bullet", title: "Bulleted list", detail: "A simple list", icon: "list", hint: "-",
              keywords: ["ul", "unordered", "list"], action: .kind(.bullet(depth: 0))),
        .init(id: "numbered", title: "Numbered list", detail: "A list with numbers", icon: "list-ordered", hint: "1.",
              keywords: ["ol", "ordered", "list"], action: .kind(.numbered(depth: 0))),
        .init(id: "todo", title: "To-do list", detail: "Tasks you can tick off", icon: "list-checks", hint: "[]",
              keywords: ["todo", "task", "checkbox", "check"], action: .kind(.todo(checked: false, depth: 0))),
        .init(id: "quote", title: "Quote", detail: "Set a passage apart", icon: "text-quote", hint: ">",
              keywords: ["blockquote"], action: .kind(.quote)),
        .init(id: "code", title: "Code block", detail: "Monospaced, kept verbatim", icon: "square-code", hint: "```",
              keywords: ["snippet", "pre"], action: .kind(.code(lang: ""))),
        .init(id: "divider", title: "Divider", detail: "A line between sections", icon: "minus", hint: "---",
              keywords: ["rule", "hr", "line", "separator"], action: .rule),
        .init(id: "table", title: "Table", detail: "Rows and columns", icon: "table", hint: "",
              keywords: ["grid", "columns", "rows"], action: .table),
        .init(id: "callout", title: "Callout", detail: "Make a note stand out", icon: "lightbulb", hint: "",
              keywords: ["note", "info", "tip", "highlight"], action: .kind(.callout("NOTE"))),
        .init(id: "warning", title: "Warning", detail: "A callout for risks", icon: "triangle-alert", hint: "",
              keywords: ["caution", "alert", "danger"], action: .kind(.callout("WARNING"))),
        .init(id: "image", title: "Image", detail: "A picture from your Mac", icon: "image", hint: "",
              keywords: ["picture", "photo", "screenshot"], action: .image),
        .init(id: "link", title: "Link", detail: "Linked text", icon: "link", hint: "⌘K",
              keywords: ["url", "href"], action: .link),
        .init(id: "date", title: "Today's date", detail: "Inserted as text", icon: "calendar", hint: "",
              keywords: ["date", "today", "now"], action: .date),
    ]

    /// Title prefix first, then keyword prefix, then anywhere in the title.
    static func matching(_ query: String) -> [DocSlashCommand] {
        let q = query.lowercased()
        guard !q.isEmpty else { return all }
        func rank(_ c: DocSlashCommand) -> Int? {
            let title = c.title.lowercased().replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "-", with: "")
            if title.hasPrefix(q) { return 0 }
            if c.keywords.contains(where: { $0.hasPrefix(q) }) { return 1 }
            if title.contains(q) { return 2 }
            return nil
        }
        return all.enumerated()
            .compactMap { i, c in rank(c).map { (r: $0, i: i, c: c) } }
            .sorted { ($0.r, $0.i) < ($1.r, $1.i) }
            .map(\.c)
    }
}

@MainActor
final class DocSlashState: ObservableObject {
    @Published var items: [DocSlashCommand] = []
    @Published var index = 0
    /// Bumped by arrow keys only — hover moves the highlight without
    /// scrolling the list out from under the pointer.
    @Published var keyboardTick = 0
    var onPick: ((DocSlashCommand) -> Void)?

    func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        index = (index + delta + items.count) % items.count
        keyboardTick += 1
    }
}

private struct DocSlashMenuView: View {
    @ObservedObject var state: DocSlashState
    static let width: CGFloat = 268
    /// A two-line row: 14pt title over a 12pt line.
    static let rowHeight: CGFloat = 44
    static let maxRows = 8

    /// The list's own height: its rows plus the 4pt padding (360 at most).
    static func height(rows: Int) -> CGFloat {
        CGFloat(min(max(rows, 1), maxRows)) * rowHeight + 8
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(state.items.enumerated()), id: \.element.id) { i, item in
                        row(item, selected: i == state.index)
                            .id(item.id)
                            .onHover { if $0 { state.index = i } }
                            .onTapGesture { state.onPick?(item) }
                    }
                }
                .padding(4)
            }
            .onChange(of: state.keyboardTick) { _, _ in
                if state.items.indices.contains(state.index) {
                    proxy.scrollTo(state.items[state.index].id)
                }
            }
        }
        .frame(width: Self.width, height: Self.height(rows: state.items.count))
        // The floating surface, hand-laid so the edge stays over the
        // scrolling rows: `popover` fill, md shadow, 1pt border, radius lg.
        .clipShape(Self.surface)
        .background(Self.surface.fill(Theme.popover).elevation(.md))
        .overlay(Self.surface.strokeBorder(Theme.border, lineWidth: 1))
        .padding(DocFloat.shadowPad)
    }

    private static let surface = RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)

    /// A row of the floating list: padding 6 / 8, a 16pt muted icon, the
    /// concentric 6pt radius, `accent` when highlighted.
    private func row(_ item: DocSlashCommand, selected: Bool) -> some View {
        HStack(spacing: 8) {
            LucideIcon(item.icon, size: 16)
                .foregroundStyle(Theme.mutedForeground)
                .frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title)
                    .font(Theme.Fonts.bodyMedium)
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(1)
                Text(item.detail)
                    .font(Theme.Fonts.secondary)
                    .foregroundStyle(Theme.mutedForeground)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if !item.hint.isEmpty {
                Text(item.hint)
                    .font(Theme.Fonts.monoSmall)
                    .foregroundStyle(Theme.mutedForeground)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.item, style: .continuous)
                .fill(selected ? Theme.accent : Color.clear)
        )
        .contentShape(Rectangle())
    }
}

/// Clicks land on the first try: the panel never becomes key, so the
/// document keeps the keyboard while the menu is up.
private final class DocSlashHostingView: NSHostingView<DocSlashMenuView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The floating "/" menu: a borderless child window under the caret.
/// The text view owns the state and the keys; this only shows it.
@MainActor
final class DocSlashPanel {
    let state = DocSlashState()
    private var panel: NSPanel?

    func show(below anchor: NSRect, in window: NSWindow) {
        let panel = self.panel ?? {
            let p = NSPanel(
                contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: true
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.isReleasedWhenClosed = false
            p.contentView = DocSlashHostingView(rootView: DocSlashMenuView(state: state))
            self.panel = p
            return p
        }()
        panel.appearance = window.effectiveAppearance
        let size = NSSize(
            width: DocSlashMenuView.width,
            height: DocSlashMenuView.height(rows: state.items.count)
        )
        var origin = NSPoint(x: anchor.minX - 8, y: anchor.minY - size.height - 6)
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            // No room below the line: open above it.
            if origin.y < visible.minY { origin.y = anchor.maxY + 6 }
            origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
        }
        // `size` is the list itself; the window adds the shadow margin.
        panel.setFrame(
            NSRect(origin: origin, size: size)
                .insetBy(dx: -DocFloat.shadowPad, dy: -DocFloat.shadowPad),
            display: true
        )
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
    }

    func hide() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}

// MARK: - Model: file ↔ text view, autosave

@MainActor
final class DocumentEditorModel: ObservableObject, DocTextViewDelegate {
    let path: String
    @Published var kind: DocBlockKind = .paragraph
    @Published var inline: DocInline = []
    @Published var hasLink = false
    @Published var dirty = false
    @Published var loadError: String?

    weak var textView: DocTextView? {
        didSet { textView?.docDelegate = self }
    }
    private var lastWritten = ""
    private var knownMTime: Date?
    private var saveWork: DispatchWorkItem?
    private var watch: Timer?

    init(path: String) {
        self.path = path
    }

    var title: String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    func attach(_ view: DocTextView) {
        textView = view
        DocStyle.blockMargin = DocStyle.margin(for: HoustonSettings.read().docBlockSpacing)
        DocImages.baseDirectory = (path as NSString).deletingLastPathComponent
        load()
        watch = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkExternalChange() }
        }
    }

    func detach() {
        saveWork?.cancel()
        saveNow()
        watch?.invalidate()
        watch = nil
    }

    private func mtime() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    func load() {
        guard let view = textView, let storage = view.textStorage else { return }
        let markdown = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        lastWritten = markdown
        knownMTime = mtime()
        let attributed = DocText.attributed(MarkdownDocument.parse(markdown))
        storage.setAttributedString(attributed)
        view.resetTypingAttributes()
        view.undoManager?.removeAllActions()
        view.setSelectedRange(NSRange(location: 0, length: 0))
        dirty = false
        docSelectionDidChange(view)
    }

    /// An agent (or anything else) rewrote the file: reload unless the
    /// editor holds unsaved edits — then ours win on the next save.
    private func checkExternalChange() {
        guard !dirty, let current = mtime(), let known = knownMTime, current > known else { return }
        let onDisk = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        guard onDisk != lastWritten else { knownMTime = current; return }
        let sel = textView?.selectedRange() ?? NSRange(location: 0, length: 0)
        load()
        if let view = textView, sel.location <= view.string.utf16.count {
            view.setSelectedRange(NSRange(location: sel.location, length: 0))
        }
    }

    func docTextDidChange(_ view: DocTextView) {
        dirty = true
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func docSelectionDidChange(_ view: DocTextView) {
        kind = view.currentKind
        inline = view.currentInline
        hasLink = view.currentLink != nil
    }

    func docRequestsSave(_ view: DocTextView) {
        saveWork?.cancel()
        saveNow()
    }

    func saveNow() {
        guard let storage = textView?.textStorage else { return }
        let markdown = MarkdownDocument.serialize(DocText.blocks(of: storage))
        dirty = false
        guard markdown != lastWritten else { return }
        do {
            try markdown.write(toFile: path, atomically: true, encoding: .utf8)
            lastWritten = markdown
            knownMTime = mtime()
        } catch {
            loadError = error.localizedDescription
        }
    }
}

// MARK: - SwiftUI

/// The page title's draft; committing it renames the file.
@MainActor
final class DocTitleState: ObservableObject {
    @Published var draft: String
    var onCommit: (String) -> Void = { _ in }
    var onReturn: () -> Void = {}

    init(draft: String) { self.draft = draft }
}

private struct DocTitleField: View {
    @ObservedObject var state: DocTitleState
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Untitled", text: $state.draft)
            .textFieldStyle(.plain)
            .font(.system(size: 32, weight: .bold))
            .foregroundStyle(Theme.text)
            .focused($focused)
            .onSubmit {
                state.onCommit(state.draft)
                state.onReturn()
            }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { state.onCommit(state.draft) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }
}

private struct DocTextRepresentable: NSViewRepresentable {
    @ObservedObject var model: DocumentEditorModel
    let title: DocTitleState

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScroller = ThinScroller()
        let view = DocTextView.make()
        scroll.documentView = view
        let host = NSHostingView(rootView: DocTitleField(state: title))
        host.sizingOptions = []
        view.installTitle(host, height: 52)
        title.onReturn = { [weak view] in
            guard let view else { return }
            view.window?.makeFirstResponder(view)
        }
        model.attach(view)
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {}

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: ()) {
        (nsView.documentView as? DocTextView)?.docDelegate.map { delegate in
            (delegate as? DocumentEditorModel)?.detach()
        }
    }
}

/// The document surface, Notion-plain: a quiet strip (where the file
/// lives, saved state, close), then the page — a large title and the
/// text on one centered column. No toolbar: blocks come from "/", and
/// formatting from the bar that floats over a selection.
struct DocumentEditorView: View {
    let path: String
    /// Project-relative label ("docs/Spec.md"), or "Global" for the
    /// shared folder.
    let subtitle: String
    let onRename: (String) -> Void
    let onClose: () -> Void

    @StateObject private var model: DocumentEditorModel
    @StateObject private var title: DocTitleState
    @ObservedObject private var shares = DocShareStore.shared
    @State private var shareNote: String?
    @State private var blockSpacing = HoustonSettings.read().docBlockSpacing
    @State private var shareFailed = false

    init(path: String, subtitle: String, onRename: @escaping (String) -> Void, onClose: @escaping () -> Void) {
        self.path = path
        self.subtitle = subtitle
        self.onRename = onRename
        self.onClose = onClose
        let model = DocumentEditorModel(path: path)
        _model = StateObject(wrappedValue: model)
        _title = StateObject(wrappedValue: DocTitleState(draft: model.title))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            DocTextRepresentable(model: model, title: title)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.background)
        .onAppear {
            title.onCommit = { commitTitle($0) }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Spacer()
            Text(statusText)
                .font(Theme.Fonts.secondary)
                .foregroundStyle(statusIsError ? Theme.textDanger : Theme.mutedForeground)
                .lineLimit(1)
                .padding(.trailing, 4)
            shareControl
            // Where the file lives, and what can be done with the file
            // itself — out of the page's way until asked for.
            DropdownMenu(align: .trailing) {
                .label(subtitle)
                .item("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
                .item("Copy File Path") { copyToPasteboard(path) }
                .item("Copy as Markdown") {
                    model.saveNow()
                    copyToPasteboard((try? String(contentsOfFile: path, encoding: .utf8)) ?? "")
                }
                // Room above and below everything that isn't running
                // text: tables, callouts, code, images, dividers.
                .separator
                .label("Space Around Blocks")
                for (name, value) in [("Small", "sm"), ("Medium", "md"), ("Large", "lg")] {
                    .radio(name, selected: blockSpacing == value) { setBlockSpacing(value) }
                }
            } label: {
                DocHeaderChip(icon: "settings-2")
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("Document settings")
            Button(action: onClose) { DocHeaderChip(icon: "x") }
                .buttonStyle(.plain)
                .help("Close")
        }
        .padding(.horizontal, 12)
        .frame(height: 56)
    }

    private var statusText: String {
        shareNote ?? model.loadError ?? (model.dirty ? "Editing…" : "Saved")
    }

    private var statusIsError: Bool {
        shareNote != nil ? shareFailed : model.loadError != nil
    }

    /// Share: one click publishes a read-only copy to the web and puts
    /// its link on the clipboard. Once shared, the button is a menu —
    /// copy the link, update the copy, or stop sharing.
    @ViewBuilder
    private var shareControl: some View {
        if shares.busy.contains(path) {
            DocHeaderChip(icon: "share", label: "Sharing…")
        } else if let share = shares.share(for: path) {
            DropdownMenu(align: .trailing) {
                .label(share.url)
                .item("Copy Link") {
                    copyToPasteboard(share.url)
                    note("Link copied")
                }
                .item("Open in Browser") {
                    if let url = URL(string: share.url) { NSWorkspace.shared.open(url) }
                }
                .item("Update Shared Copy") { publish() }
                .separator
                .item("Stop Sharing") { unpublish() }
            } label: {
                DocHeaderChip(icon: "share", label: "Shared", dot: true)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("Shared on the web. Readers see the copy you last published.")
        } else {
            Button(action: publish) { DocHeaderChip(icon: "share", label: "Share") }
                .buttonStyle(.plain)
                .help("Publish a read-only copy to the web and copy its link")
        }
    }

    private func publish() {
        model.saveNow()
        Task {
            switch await shares.publish(path) {
            case let .success(url):
                copyToPasteboard(url)
                note("Link copied")
            case let .failure(failure):
                note(failure.message, failed: true)
            }
        }
    }

    private func unpublish() {
        Task {
            if let failure = await shares.unpublish(path) {
                note(failure.message, failed: true)
            } else {
                note("No longer shared")
            }
        }
    }

    /// A short line beside the buttons; it clears itself.
    private func note(_ text: String, failed: Bool = false) {
        shareNote = text
        shareFailed = failed
        let shown = text
        DispatchQueue.main.asyncAfter(deadline: .now() + (failed ? 8 : 3)) {
            if shareNote == shown { shareNote = nil }
        }
    }

    private func setBlockSpacing(_ spacing: String) {
        blockSpacing = spacing
        var settings = HoustonSettings.read()
        settings.docBlockSpacing = spacing
        HoustonSettings.write(settings)
        model.textView?.applyBlockSpacing(spacing)
    }

    private func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    private func commitTitle(_ draft: String) {
        let clean = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != model.title else {
            title.draft = model.title
            return
        }
        onRename(clean)
    }
}

/// A header control's face, on the button recipe at the small size
/// (32pt, radius md). An icon alone is a ghost square: clear at rest,
/// `hoverBg` under the pointer. An icon and a word (Share) is the
/// secondary button.
private struct DocHeaderChip: View {
    let icon: String
    var label: String? = nil
    /// The dot that marks a document as shared.
    var dot = false
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
        HStack(spacing: 6) {
            LucideIcon(icon, size: 16)
            if let label {
                Text(label)
                    .font(Theme.Fonts.bodyMedium)
            }
            if dot {
                Circle().fill(Theme.brand).frame(width: 6, height: 6)
            }
        }
        .foregroundStyle(label != nil || hovered ? Theme.foreground : Theme.mutedForeground)
        .padding(.horizontal, label == nil ? 0 : 10)
        .frame(minWidth: Theme.Control.sm, minHeight: Theme.Control.sm)
        .frame(height: Theme.Control.sm)
        .background {
            if label == nil {
                shape.fill(hovered ? Theme.hoverBg : .clear)
            } else {
                shape.fill(Theme.secondary)
                    .overlay(shape.fill(Theme.foreground.opacity(hovered ? 0.08 : 0)))
            }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .animation(Theme.quick, value: hovered)
    }
}

/// A format-bar toggle: a 32pt square icon button, ghost at rest, a solid
/// `primary` fill while its format is on.
private struct DocToolButton: View {
    let icon: String
    let help: String
    let active: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            LucideIcon(icon, size: 16)
        }
        .buttonStyle(HoustonButtonStyle(
            variant: active ? .primary : .ghost, size: .sm,
            hovered: hovered, square: true
        ))
        .onHover { hovered = $0 }
        .help(help)
    }
}

// MARK: - Headless self-test (HOUSTON_DOC_SELFTEST=1)

/// Exercises the bridge and the editor's key handling without a window:
/// `HOUSTON_DOC_SELFTEST=1 .build/debug/Houston` prints results and
/// exits. Not a unit-test target (the package has none); it's the
/// cheapest way to keep "Enter on an empty bullet leaves the list"
/// true after a refactor.
enum DocumentSelfTest {
    @MainActor
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ got: String, _ want: String) {
            if got == want {
                print("ok   \(name)")
            } else {
                failures += 1
                print("FAIL \(name)\n--- want\n\(want)\n--- got\n\(got)")
            }
        }

        // Bridge round trip.
        for md in [
            "# Title\n\nSome **bold** and *italic*.\n",
            "- one\n- two\n  - nested\n- three\n",
            "1. a\n2. b\n",
            "> quote\n",
            "```swift\nlet x = 1\n\nprint(x)\n```\n",
            "a\n\n---\n\nb\n",
            "| a | b |\n|---|---|\n",
            "[link](https://x.y) and `code`\n",
            "line\\\nbreak\n",
            "- [ ] a\n- [x] b\n  - [ ] c\n- plain\n",
            "| a | b |\n| --- | :---: |\n| **x** | y\\|z |\n\nafter\n",
            "> [!WARNING]\n> careful **now**\n",
            "before\n\n![shot](assets/a%20b.png)\n\nafter\n",
        ] {
            let blocks = MarkdownDocument.parse(md)
            let back = DocText.blocks(of: DocText.attributed(blocks))
            expect("bridge " + md.prefix(12).replacingOccurrences(of: "\n", with: "⏎"),
                   MarkdownDocument.serialize(back), MarkdownDocument.serialize(blocks))
        }

        // The new blocks come back in canonical form.
        for md in [
            "| a | b |\n| --- | :---: |\n| **x** | y\\|z |\n\nafter\n",
            "| h |\n| --- |\n| one<br>two |\n",
            "> [!WARNING]\n> careful **now**\n",
            "before\n\n![shot](assets/a%20b.png)\n\nafter\n",
        ] {
            let viaEditor = MarkdownDocument.serialize(DocText.blocks(of: DocText.attributed(MarkdownDocument.parse(md))))
            expect("canonical " + md.prefix(12).replacingOccurrences(of: "\n", with: "⏎"), viaEditor, md)
        }
        expect("broken table stays raw", MarkdownDocument.serialize(MarkdownDocument.parse("| a | b |\nnot a table\n")),
               "| a | b |\nnot a table\n")

        // The shared web page: the same blocks as HTML, everything escaped.
        let shared = DocHTML.render(MarkdownDocument.parse(
            "# T\n\ntext **b** [l](https://x.y) <script>\n\n- a\n  - b\n- [x] done\n\n1. one\n\n"
                + "| h | i |\n| --- | --- |\n| c | d |\n\n> [!WARNING]\n> w\n\n```\n<b>\n```\n\n![pic](assets/none.png)\n"
        ), baseDirectory: NSTemporaryDirectory()).html.replacingOccurrences(of: "\n", with: "")
        func has(_ name: String, _ fragment: String) {
            expect("html " + name, shared.contains(fragment) ? fragment : shared, fragment)
        }
        has("heading", "<h1>T</h1>")
        has("inline", "<p>text <strong>b</strong> <a href=\"https://x.y\" target=\"_blank\"")
        has("escapes markup", "&lt;script&gt;")
        expect("html never passes a tag through", String(shared.contains("<script>") || shared.contains("<b>")), "false")
        has("lists", "<ul><li>a<ul><li>b</li></ul></li></ul><ul class=\"todo\"><li class=\"done\"><span>done</span></li></ul><ol><li>one</li></ol>")
        has("table", "<div class=\"table\"><table><thead><tr><th>h</th><th>i</th></tr></thead><tbody><tr><td>c</td><td>d</td></tr></tbody></table></div>")
        has("callout", "<div class=\"callout warning\">")
        has("code", "<pre><code>&lt;b&gt;</code></pre>")
        has("a missing picture falls back to its alt text", "<p><em>pic</em></p>")
        expect("html drops script links", DocHTML.safeHref("javascript:alert(1)") ?? "nil", "nil")

        // A real publish → read → unpublish round trip against the share
        // service named by HOUSTON_DOCS_BASE (HOUSTON_DOCSHARE_LIVE=1 turns
        // it on). It uses throwaway identities, never this install's.
        if ProcessInfo.processInfo.environment["HOUSTON_DOCSHARE_LIVE"] != nil {
            let token = "selftest" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
            let dir = NSTemporaryDirectory() + "houston-share-" + UUID().uuidString
            try? FileManager.default.createDirectory(atPath: dir + "/assets", withIntermediateDirectories: true)
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            )
            let png = rep?.representation(using: .png, properties: [:]) ?? Data()
            try? png.write(to: URL(fileURLWithPath: dir + "/assets/p.png"))
            let file = dir + "/Launch Plan.md"
            try? "# Goals\n\nShip **it**.\n\n![p](assets/p.png)\n".write(toFile: file, atomically: true, encoding: .utf8)
            var finished = false
            Task { @MainActor in
                func fetch(_ address: String) async -> (Int, Data) {
                    guard let url = URL(string: address),
                          let (data, response) = try? await URLSession.shared.data(from: url) else { return (0, Data()) }
                    return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
                }
                let store = DocShareStore.shared
                switch await store.publish(file, secret: token) {
                case let .failure(failure):
                    expect("live publish", failure.message, "a link")
                case let .success(link):
                    print("ok   live publish → \(link)")
                    let (status, data) = await fetch(link)
                    let page = String(data: data, encoding: .utf8) ?? ""
                    expect("live page status", String(status), "200")
                    expect("live page title", String(page.contains("<h1 class=\"title\">Launch Plan</h1>")), "true")
                    expect("live page body", String(page.contains("<h1>Goals</h1>") && page.contains("<strong>it</strong>")), "true")
                    let id = link.components(separatedBy: "/").last ?? ""
                    expect("live picture address", String(page.contains("src=\"/\(id)/a/img1.png\"")), "true")
                    let (assetStatus, asset) = await fetch(link + "/a/img1.png")
                    expect("live picture", String(assetStatus) + " " + String(asset == png), "200 true")
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    if case let .success(again) = await store.publish(file, secret: token) {
                        expect("live republish keeps the link", again, link)
                    } else {
                        expect("live republish", "failed", "ok")
                    }
                    expect("live unpublish", (await store.unpublish(file, secret: token))?.message ?? "ok", "ok")
                    expect("live page gone", String(await fetch(link).0), "404")
                }
                expect("live: a malformed identity is refused", {
                    if case .failure(.rejected) = $0 { return "rejected" }
                    return "accepted"
                }(await store.publish(file, secret: "short")), "rejected")
                finished = true
            }
            while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            try? FileManager.default.removeItem(atPath: dir)
        }

        // Editor behaviour.
        let view = DocTextView.make()
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        func load(_ md: String) {
            view.textStorage?.setAttributedString(DocText.attributed(MarkdownDocument.parse(md)))
            view.resetTypingAttributes()
            view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        }
        func out() -> String {
            MarkdownDocument.serialize(DocText.blocks(of: view.textStorage!))
        }

        load("- one")
        view.insertNewline(nil)
        view.insertText("two", replacementRange: view.selectedRange())
        expect("enter continues list", out(), "- one\n- two\n")
        view.insertNewline(nil)
        view.insertNewline(nil)
        view.insertText("para", replacementRange: view.selectedRange())
        expect("enter on empty item exits", out(), "- one\n- two\n\npara\n")

        load("")
        view.insertText("-", replacementRange: view.selectedRange())
        view.insertText(" ", replacementRange: view.selectedRange())
        view.insertText("item", replacementRange: view.selectedRange())
        expect("input rule dash", out(), "- item\n")
        view.insertTab(nil)
        expect("tab indents", out(), "  - item\n")
        view.insertBacktab(nil)
        expect("backtab outdents", out(), "- item\n")

        load("")
        for c in ["#", "#", " ", "H"] { view.insertText(c, replacementRange: view.selectedRange()) }
        expect("input rule heading", out(), "## H\n")
        view.insertNewline(nil)
        view.insertText("body", replacementRange: view.selectedRange())
        expect("enter after heading is paragraph", out(), "## H\n\nbody\n")

        load("")
        for c in ["1", ".", " ", "x"] { view.insertText(c, replacementRange: view.selectedRange()) }
        view.insertNewline(nil)
        view.insertText("y", replacementRange: view.selectedRange())
        expect("numbered", out(), "1. x\n2. y\n")

        load("")
        for c in ["`", "`", "`"] { view.insertText(c, replacementRange: view.selectedRange()) }
        view.insertText("let a = 1", replacementRange: view.selectedRange())
        view.insertNewline(nil)
        view.insertText("let b = 2", replacementRange: view.selectedRange())
        expect("code fence rule", out(), "```\nlet a = 1\nlet b = 2\n```\n")
        view.insertNewline(nil)
        view.insertNewline(nil)
        view.insertNewline(nil)
        view.insertText("after", replacementRange: view.selectedRange())
        expect("triple enter exits code", out(), "```\nlet a = 1\nlet b = 2\n```\n\nafter\n")

        load("hello world")
        view.setSelectedRange(NSRange(location: 6, length: 5))
        view.toggleInline(.bold)
        expect("bold selection", out(), "hello **world**\n")
        view.toggleInline(.italic)
        expect("bold+italic", out(), "hello ***world***\n")
        view.toggleInline(.bold)
        expect("unbold", out(), "hello *world*\n")
        view.setLink("https://x.y")
        expect("link", out(), "hello [*world*](https://x.y)\n")

        load("- a\n- b")
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.deleteBackward(nil)
        expect("backspace at item start → paragraph", out(), "- a\n\nb\n")
        view.deleteBackward(nil)
        expect("backspace joins onto previous kind", out(), "- ab\n")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.deleteBackward(nil)
        expect("backspace at doc start leaves list", out(), "ab\n")

        load("# H\npara")
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.deleteBackward(nil)
        expect("join keeps first kind", out(), "# Hpara\n")

        load("x")
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.insertRule()
        view.insertText("y", replacementRange: view.selectedRange())
        expect("insert rule", out(), "x\n\n---\n\ny\n")

        load("x")
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.insertNewline(nil)
        for c in ["-", "-", "-"] { view.insertText(c, replacementRange: view.selectedRange()) }
        view.insertNewline(nil)
        view.insertText("z", replacementRange: view.selectedRange())
        expect("typed --- rule", out(), "x\n\n---\n\nz\n")

        load("")
        view.setKind(.heading(1))
        view.insertText("T", replacementRange: view.selectedRange())
        expect("kind on empty doc", out(), "# T\n")

        load("para")
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.setKind(.quote)
        expect("set quote", out(), "> para\n")
        view.setKind(.quote)
        expect("toggle via menu action", out(), "> para\n")
        view.setDocQuote(nil)
        expect("toggle off quote", out(), "para\n")

        // To-do items.
        func type(_ s: String) {
            for c in s { view.insertText(String(c), replacementRange: view.selectedRange()) }
        }
        load("")
        type("[] task")
        expect("input rule todo", out(), "- [ ] task\n")
        view.toggleTodo(in: view.currentParagraph)
        expect("tick todo", out(), "- [x] task\n")
        view.insertNewline(nil)
        type("next")
        expect("enter after ticked starts unticked", out(), "- [x] task\n- [ ] next\n")

        // Slash commands.
        load("")
        type("/")
        expect("slash opens", String(view.slashIsOpen), "true")
        type("h2")
        expect("slash filters", view.slashItems.first?.title ?? "", "Heading 2")
        view.acceptSlash()
        type("T")
        expect("slash heading", out(), "## T\n")
        expect("slash closed after accept", String(view.slashIsOpen), "false")

        load("intro")
        view.insertNewline(nil)
        type("/todo")
        view.acceptSlash()
        type("x")
        expect("slash todo", out(), "intro\n\n- [ ] x\n")

        load("")
        type("/table")
        view.acceptSlash()
        let emptyTable = "|  |  |  |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |\n"
        expect("slash table", out(), emptyTable)
        type("Name")
        view.insertTab(nil)
        type("Age")
        expect("type and tab across cells", out(), "| Name | Age |  |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |\n")
        for _ in 0..<8 { view.insertTab(nil) }
        type("z")
        let grown = "| Name | Age |  |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |\n| z |  |  |\n"
        expect("tab past the end adds a row", out(), grown)
        view.deleteBackward(nil)
        view.deleteBackward(nil)
        view.deleteBackward(nil)
        type("z")
        expect("backspace stops at the cell edge", out(), grown)
        view.insertNewline(nil)
        type("y")
        expect("return goes down a row", out(), grown + "| y |  |  |\n")
        view.tableDeleteRow(nil)
        expect("delete row", out(), grown)
        view.tableInsertColumnRight(nil)
        type("c")
        expect("insert column", out(),
               "| Name |  | Age |  |\n| --- | --- | --- | --- |\n|  |  |  |  |\n|  |  |  |  |\n| z | c |  |  |\n")
        view.tableDeleteColumn(nil)
        expect("delete column", out(), grown)
        view.setSelectedRange(NSRange(location: 2, length: 6))
        view.insertText("", replacementRange: view.selectedRange())
        expect("a delete across cells is refused", out(), grown)
        view.setKind(.heading(1))
        expect("a cell can't become a heading", out(), grown)
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        type("after")
        expect("text under the table", out(), grown + "\nafter\n")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.tableDelete(nil)
        expect("delete table", out(), "after\n")

        // The table really lays out as a grid: cells of one row share
        // a line, sit left to right, and the next row is underneath.
        load("| a | b |\n| --- | --- |\n| c | d |\n\nafter\n")
        if let layout = view.layoutManager, let container = view.textContainer {
            layout.ensureLayout(for: container)
            func origin(_ needle: String) -> NSPoint {
                let at = (view.string as NSString).range(of: needle).location
                let glyph = layout.glyphIndexForCharacter(at: at)
                let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let spot = layout.location(forGlyphAt: glyph)
                return NSPoint(x: line.minX + spot.x, y: line.minY)
            }
            let a = origin("a"), b = origin("b"), c = origin("c"), d = origin("d"), after = origin("after")
            expect("grid: a row shares a line", String(abs(a.y - b.y) < 1 && abs(c.y - d.y) < 1), "true")
            expect("grid: columns run left to right", String(b.x > a.x + 40 && abs(a.x - c.x) < 1 && abs(b.x - d.x) < 1), "true")
            expect("grid: rows stack", String(c.y > a.y + 8 && after.y > c.y + 8), "true")

            // A right-click in a cell opens Houston's menu and hands AppKit
            // none; outside the table the text view's own menu comes back.
            func rightClick(_ spot: NSPoint) -> NSEvent? {
                let inset = view.textContainerOrigin
                let inView = NSPoint(x: spot.x + inset.x + 2, y: spot.y + inset.y + 4)
                return NSEvent.mouseEvent(
                    with: .rightMouseDown, location: view.convert(inView, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1
                )
            }
            if let inCell = rightClick(c), let outside = rightClick(after) {
                view.rightMouseDown(with: inCell)
                expect("right-click in a cell opens Houston's menu", String(MenuPresenter.isOpen), "true")
                expect("and gives AppKit no menu", String(view.menu(for: inCell) == nil), "true")
                MenuPresenter.dismiss()
                expect("outside a table the text menu is AppKit's",
                       String(view.menu(for: outside) != nil && !MenuPresenter.isOpen), "true")
            }
        }

        // Column widths ride in the delimiter row's dash counts.
        load("| a | b |\n| --- | --- |\n| c | d |\n")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        if let range = view.tableRange(containing: 0) {
            view.setColumnWidths([0.2, 0.8], in: range)
        }
        let sized = "| a | b |\n| ---------- | ---------------------------------------- |\n| c | d |\n"
        expect("column widths save as dashes", out(), sized)
        load(sized)
        expect("column widths reload unchanged", out(), sized)
        if let layout = view.layoutManager, let container = view.textContainer,
           let range = view.tableRange(containing: 0) {
            layout.ensureLayout(for: container)
            if let geometry = view.tableGeometry(range), let border = geometry.borders.first {
                let share = (border - geometry.frame.minX) / geometry.frame.width
                expect("first column is a fifth of the table", String(abs(share - 0.2) < 0.03), "true")
            } else {
                expect("table geometry", "missing", "found")
            }
        }

        // Space around blocks: Large opens more room above and below a
        // table, a callout and a divider than Small, by the same amount.
        func gaps(_ spacing: String) -> [CGFloat] {
            load("before\n\n| a | b |\n| --- | --- |\n\nmiddle\n\n> [!NOTE]\n> note\n\nafter\n\n---\n\nend\n")
            view.applyBlockSpacing(spacing)
            guard let layout = view.layoutManager, let container = view.textContainer else { return [] }
            layout.ensureLayout(for: container)
            let ns = view.string as NSString
            func top(_ needle: String) -> CGFloat {
                let glyph = layout.glyphIndexForCharacter(at: ns.range(of: needle).location)
                return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
                    + layout.location(forGlyphAt: glyph).y
            }
            return [top("a") - top("before"), top("middle") - top("a"), top("note") - top("middle"),
                    top("after") - top("note"), top("end") - top("after")]
        }
        let small = gaps("sm"), large = gaps("lg")
        let grew = zip(small, large).map { $1 - $0 }
        let step = Double(DocStyle.margin(for: "lg") - DocStyle.margin(for: "sm"))
        expect("large spacing adds room above and below each block",
               grew.map { String(format: "%.0f", Double($0)) }.joined(separator: " "),
               [step, step, step, step, step * 2].map { String(format: "%.0f", $0) }.joined(separator: " "))
        expect("spacing leaves the text alone", out(),
               "before\n\n| a | b |\n| --- | --- |\n\nmiddle\n\n> [!NOTE]\n> note\n\nafter\n\n---\n\nend\n")
        view.applyBlockSpacing("md")

        // Boxed blocks: equal padding above the first line and below
        // the last, measured from the text.
        load("before\n\n> [!NOTE]\n> one line that is long enough to be a callout\n\nafter\n")
        if let layout = view.layoutManager as? DocLayoutManager, let container = view.textContainer,
           let storage = view.textStorage {
            layout.ensureLayout(for: container)
            let at = (view.string as NSString).range(of: "one line").location
            let para = (view.string as NSString).paragraphRange(for: NSRange(location: at, length: 0))
            let style = storage.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle
            expect("box pad above", String(Double(style?.paragraphSpacingBefore ?? -1)), String(Double(DocStyle.boxPad + DocStyle.blockMargin)))
            expect("box pad below", String(Double(style?.paragraphSpacing ?? -1)), String(Double(DocStyle.boxPad + DocStyle.blockMargin)))
            let glyph = layout.glyphIndexForCharacter(at: para.location)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let baseline = line.minY + layout.location(forGlyphAt: glyph).y
            let font = DocStyle.font(kind: .callout("NOTE"), inline: [])
            let roomAbove = baseline - font.ascender - line.minY
            let roomBelow = line.maxY - (baseline - font.descender)
            expect("box fits inside its own line", String(roomAbove >= DocStyle.boxPad - 0.5 && roomBelow >= DocStyle.boxPad - 0.5), "true")
        }

        // The grip shows on hover — and really paints. Render the view
        // offscreen and look for the dots' ink in the left margin.
        load("first block\n\nsecond block\n")
        if let layout = view.layoutManager, let container = view.textContainer {
            layout.ensureLayout(for: container)
            let origin = view.textContainerOrigin
            let glyph = layout.glyphIndexForCharacter(at: 0)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            func inked(_ rect: NSRect) -> Bool {
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
                view.cacheDisplay(in: view.bounds, to: rep)
                let scale = CGFloat(rep.pixelsWide) / view.bounds.width
                for x in stride(from: rect.minX, to: rect.maxX, by: 0.5) {
                    for y in stride(from: rect.minY, to: rect.maxY, by: 0.5) {
                        if let color = rep.colorAt(x: Int(x * scale), y: Int(y * scale)), color.alphaComponent > 0.3 {
                            return true
                        }
                    }
                }
                return false
            }
            view.pointerMoved(to: NSPoint(x: origin.x + 40, y: origin.y + line.midY))
            if let grip = view.blockGripRect {
                expect("grip sits in the left margin", String(grip.maxX <= origin.x + 6 && grip.minX >= 0), "true")
                expect("grip paints on hover", String(inked(grip)), "true")
                view.pointerMoved(to: NSPoint(x: origin.x + 40, y: 5000))
                expect("grip gone off the block", String(view.blockGripRect == nil && !inked(grip)), "true")
            } else {
                expect("grip on hover", "missing", "shown")
            }
        }

        // Moving blocks.
        func move(_ needle: String, toStartOf target: String?) {
            let ns = view.string as NSString
            guard let block = view.blockRange(containing: ns.range(of: needle).location) else { return }
            let destination = target.flatMap { view.blockRange(containing: ns.range(of: $0).location)?.location }
                ?? ns.length
            view.moveBlock(block, to: destination)
        }
        load("a\n\nb\n\nc\n")
        move("a", toStartOf: nil)
        expect("move first block to the end", out(), "b\n\nc\n\na\n")
        move("a", toStartOf: "b")
        expect("move last block to the top", out(), "a\n\nb\n\nc\n")
        move("b", toStartOf: "a")
        expect("move a middle block up", out(), "b\n\na\n\nc\n")
        load("- p\n  - k\n- q\n")
        move("p", toStartOf: nil)
        expect("a list item moves with its children", out(), "- q\n- p\n  - k\n")
        load("x\n\n| a | b |\n| --- | --- |\n\ny\n")
        move("a", toStartOf: "x")
        expect("a table moves whole", out(), "| a | b |\n| --- | --- |\n\nx\n\ny\n")
        move("a", toStartOf: nil)
        expect("a table moved to the end", out(), "x\n\ny\n\n| a | b |\n| --- | --- |\n")
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        type("z")
        expect("text still goes under a moved table", out(), "x\n\ny\n\n| a | b |\n| --- | --- |\n\nz\n")
        load("```\n1\n2\n```\n\n# H\n")
        move("1", toStartOf: nil)
        expect("a code block moves whole", out(), "# H\n\n```\n1\n2\n```\n")
        load("> [!NOTE]\n> n\n\n---\n\nend\n")
        move("end", toStartOf: "n")
        expect("move above a callout, past a divider", out(), "end\n\n> [!NOTE]\n> n\n\n---\n")

        load("")
        type("/callout")
        view.acceptSlash()
        type("heads up")
        expect("slash callout", out(), "> [!NOTE]\n> heads up\n")
        view.insertNewline(nil)
        view.insertNewline(nil)
        type("plain")
        expect("empty callout line exits", out(), "> [!NOTE]\n> heads up\n\nplain\n")

        load("text")
        view.insertVoid(.image(src: "assets/x.png", alt: ""))
        type("after")
        expect("insert image", out(), "text\n\n![](assets/x.png)\n\nafter\n")

        load("above")
        type(" /div")
        view.acceptSlash()
        type("below")
        expect("slash divider", out(), "above \n\n---\n\nbelow\n")

        load("and")
        type("/")
        expect("slash stays shut mid-word", String(view.slashIsOpen), "false")
        load("")
        type("/zzz")
        expect("slash closes on no match", String(view.slashIsOpen), "false")
        expect("unmatched slash stays as text", out(), "/zzz\n")
        load("```\ncode\n```")
        view.setSelectedRange(NSRange(location: 4, length: 0))
        type(" /")
        expect("slash stays shut in code", String(view.slashIsOpen), "false")

        // Copy writes markdown.
        load("a **b** c")
        view.setSelectedRange(NSRange(location: 0, length: 3))
        view.copy(nil)
        expect("copy markdown", NSPasteboard.general.string(forType: .string) ?? "", "a **b**")

        // Paste: multi-line markdown becomes structure.
        load("")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("- p\n- q", forType: .string)
        view.paste(nil)
        expect("paste list", out(), "- p\n- q\n")

        // CLAUDE.md through the whole pipeline.
        let claudePath = NSHomeDirectory() + "/Apps/houston/CLAUDE.md"
        if let md = try? String(contentsOfFile: claudePath, encoding: .utf8) {
            let viaParser = MarkdownDocument.serialize(MarkdownDocument.parse(md))
            load(md)
            expect("CLAUDE.md editor round trip", out(), viaParser)
        }

        print(failures == 0 ? "ALL OK" : "\(failures) FAILED")
        return failures == 0 ? 0 : 1
    }
}
