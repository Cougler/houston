import HoustonChatUI
import HoustonChatEngine
import AppKit
import SwiftUI

/// `HOUSTON_SCROLL_BENCH=<transcript.jsonl>`: renders the transcript the
/// way the chat does, scrolls it programmatically, and prints what each
/// scroll step costs on the main thread. `HOUSTON_SCROLL_VARIANT`
/// picks what is rendered, to find the expensive part.
@MainActor
enum ScrollBench {
    static func run(path: String) -> Int32 {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let ref = ChatSessionRef(harness: .claude, filePath: path, title: "", modified: Date())
        let all = ChatArchive.transcript(ref, cache: false)
        var messages = Array(all.suffix(200))
        let keep = ProcessInfo.processInfo.environment["HOUSTON_BENCH_KEEP"] ?? ""
        if !keep.isEmpty {
            for index in messages.indices {
                messages[index].blocks = messages[index].blocks.filter { block in
                    switch block {
                    case .text: keep.contains("text")
                    case .code: keep.contains("code")
                    case .tool: keep.contains("tool")
                    default: keep.contains("other")
                    }
                }
            }
        }
        var counts: [String: Int] = [:]
        for message in messages {
            for block in message.blocks {
                let key: String
                switch block {
                case .text: key = "text"
                case .code: key = "code"
                case .tool: key = "tool"
                default: key = "other"
                }
                counts[key, default: 0] += 1
            }
        }
        print("blocks: \(counts)")
        let variant = ProcessInfo.processInfo.environment["HOUSTON_SCROLL_VARIANT"] ?? "message"
        print("messages: \(messages.count) variant: \(variant)")

        let root = BenchTranscript(messages: messages, variant: variant)
        let host = NSHostingView(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 800),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -3000, y: 0))
        window.orderFrontRegardless()
        pump(1.0)

        guard let scroll = findScroll(host) else {
            print("no scroll view")
            return 1
        }
        let clip = scroll.contentView
        let docHeight = scroll.documentView?.frame.height ?? 0
        print("document height: \(Int(docHeight))")

        // Start at the bottom, scroll up in 40pt steps, then back down.
        var y = max(0, docHeight - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(clip)
        pump(0.5)

        // HOUSTON_BENCH_SWEEP=1: scroll the whole history to the top and
        // back first, so every lazy row has been built before measuring.
        if ProcessInfo.processInfo.environment["HOUSTON_BENCH_SWEEP"] == "1" {
            let bottom = y
            while y > 0 { y = max(0, y - 200); clip.scroll(to: NSPoint(x: 0, y: y)); scroll.reflectScrolledClipView(clip); pump(0.01) }
            while y < bottom { y = min(bottom, y + 200); clip.scroll(to: NSPoint(x: 0, y: y)); scroll.reflectScrolledClipView(clip); pump(0.01) }
            pump(0.5)
            print("swept to top and back (document now \(Int(scroll.documentView?.frame.height ?? 0)))")
        }

        var times: [Double] = []
        let steps = Int(ProcessInfo.processInfo.environment["HOUSTON_BENCH_STEPS"] ?? "300") ?? 300
        for step in 0..<steps {
            y += (step / 150) % 2 == 0 ? -40 : 40
            y = max(0, y)
            let start = CFAbsoluteTimeGetCurrent()
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
            RunLoop.current.run(until: Date())
            window.displayIfNeeded()
            CATransaction.flush()
            times.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
        }
        let sorted = times.sorted()
        let mean = times.reduce(0, +) / Double(times.count)
        print(String(
            format: "per step ms: mean %.2f  p50 %.2f  p90 %.2f  p99 %.2f  max %.2f  (>8ms: %d)",
            mean, sorted[times.count / 2], sorted[times.count * 9 / 10],
            sorted[times.count * 99 / 100], sorted.last ?? 0,
            times.filter { $0 > 8 }.count
        ))
        return 0
    }

    private static func pump(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    }

    private static func findScroll(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for sub in view.subviews { if let hit = findScroll(sub) { return hit } }
        return nil
    }
}

private struct BenchTranscript: View {
    let messages: [ChatMessage]
    let variant: String

    var body: some View {
        ScrollView {
            stack {
                ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                    row(message)
                        .allowsHitTesting(!variant.contains("nohit") || abs(index - messages.count / 2) < 4)
                }
                if variant.contains("sentinel") {
                    Color.clear.frame(height: 1)
                        .background(GeometryReader { g in
                            Color.clear.preference(
                                key: BenchKey.self, value: g.frame(in: .named("bench")).minY
                            )
                        })
                }
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: 800)
            .frame(maxWidth: .infinity)
        }
        .coordinateSpace(name: "bench")
        .modifier(OneHover(on: variant.contains("onehover")))
        .onPreferenceChange(BenchKey.self) { _ in }
    }

    @ViewBuilder
    private func stack<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        if variant.contains("lazy") {
            LazyVStack(alignment: .leading, spacing: 28) { content() }
        } else {
            VStack(alignment: .leading, spacing: 28) { content() }
        }
    }

    @ViewBuilder
    private func row(_ message: ChatMessage) -> some View {
        if variant.hasPrefix("plain") {
            Text(Self.plain(message))
                .font(.system(size: 16))
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if variant == "select-hover" {
            BenchHoverRow(text: Self.plain(message))
        } else if variant.hasPrefix("select") {
            Text(Self.plain(message))
                .font(.system(size: 16))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            MessageView(
                message: message, harness: .claude,
                onThread: variant.contains("thread") ? { _ in } : nil
            )
        }
    }

    static func plain(_ message: ChatMessage) -> String {
        message.blocks.compactMap {
            if case let .text(t) = $0 { return t }
            return nil
        }.joined(separator: "\n\n")
    }
}

private struct BenchKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct BenchHoverRow: View {
    let text: String
    @State private var hovered = false
    var body: some View {
        Text(text)
            .font(.system(size: 16))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onHover { hovered = $0 }
    }
}

private struct OneHover: ViewModifier {
    let on: Bool
    @ViewBuilder
    func body(content: Content) -> some View {
        if on { content.onContinuousHover { _ in } } else { content }
    }
}
