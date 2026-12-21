import HoustonChatUI
import HoustonChatEngine
import AppKit
import SwiftUI
import WebKit

/// Contents of one web-preview window: toolbar, the WKWebView, the
/// element-inspector panel (bottom, when an element is selected), and the
/// annotations list (trailing, when toggled).
struct WebPreviewView: View {
    @ObservedObject var model: WebPreviewModel
    @State private var inspectHovered = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle()
                .fill(Theme.borderHeader)
                .frame(height: 1)
            HStack(spacing: 0) {
                WebViewRepresentable(webView: model.webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // Anchored at the clicked element; dismissing it (click
                    // away, Escape) deselects the element and unpins the
                    // page highlight.
                    .popover(
                        isPresented: inspectorShown,
                        attachmentAnchor: .rect(.rect(anchorRect)),
                        arrowEdge: .bottom
                    ) {
                        InspectorPopover(model: model)
                    }
                if model.showAnnotations, let store = model.annotations {
                    Rectangle()
                        .fill(Theme.borderHeader)
                        .frame(width: 1)
                    AnnotationsPanel(model: model, store: store)
                        .frame(width: 300)
                }
            }
        }
        .background(Theme.background)
    }

    /// Presented while an element is selected; setting it false (any
    /// popover dismissal path) clears the selection.
    private var inspectorShown: Binding<Bool> {
        Binding(
            get: { model.selection != nil },
            set: { shown in if !shown { model.clearSelection() } }
        )
    }

    /// The clicked element's viewport rect — CSS pixels match the web
    /// view's points, so it doubles as the popover anchor.
    private var anchorRect: CGRect {
        guard let rect = model.selection?.rect else { return .zero }
        return CGRect(
            x: rect.x, y: rect.y,
            width: max(rect.width, 4), height: max(rect.height, 4)
        )
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            ToolbarIconButton(icon: "refresh-cw", help: "Reload") {
                model.reload()
            }
            Text(model.currentURL.replacingOccurrences(of: "http://", with: ""))
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.mutedForeground)
                .lineLimit(1)
                .truncationMode(.middle)
            if let error = model.loadError {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Theme.warning)
                        .frame(width: 8, height: 8)
                    Text("Not loading")
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.destructive)
                }
                .help(error)
            }
            Spacer(minLength: 12)
            if let store = model.annotations {
                AnnotationsToggle(model: model, store: store)
                ToolbarIconButton(
                    icon: "map-pin",
                    help: model.showPins ? "Hide pins on the page" : "Show pins on the page",
                    active: model.showPins
                ) {
                    model.showPins.toggle()
                }
            }
            ToolbarIconButton(icon: "compass", help: "Open in Browser") {
                model.openInBrowser()
            }
            inspectToggle
        }
        .padding(.horizontal, 8)
        .frame(height: Theme.Control.lg)
        .background(Theme.card)
    }

    private var inspectToggle: some View {
        Button {
            model.inspectMode.toggle()
        } label: {
            HStack(spacing: 6) {
                LucideIcon("mouse-pointer-click", size: 16)
                Text("Inspect")
                    .font(Theme.Fonts.bodyMedium)
                    .lineLimit(1)
            }
        }
        // A toggle: the raised outline at rest, a solid `primary` fill on.
        .buttonStyle(HoustonButtonStyle(
            variant: model.inspectMode ? .primary : .outline, size: .sm,
            hovered: inspectHovered, hasIcon: true
        ))
        .onHover { inspectHovered = $0 }
        .help("Click an element on the page to see where it lives, then describe a change")
    }
}

/// The annotations toolbar button in its own view: the badge count comes
/// from the store, a *nested* ObservableObject the window's root view would
/// never re-render for.
private struct AnnotationsToggle: View {
    @ObservedObject var model: WebPreviewModel
    @ObservedObject var store: AnnotationStore

    var body: some View {
        ToolbarIconButton(
            icon: "list-checks",
            help: "Saved changes",
            active: model.showAnnotations,
            badge: store.open.count
        ) {
            model.showAnnotations.toggle()
        }
    }
}

// MARK: - Inspector popover

private struct InspectorPopover: View {
    @ObservedObject var model: WebPreviewModel

    @State private var instruction = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let element = model.selection {
                sourceRow(
                    label: "STRUCTURE",
                    resolved: model.resolvedStructure,
                    raw: element.structure?.file
                )
                sourceRow(
                    label: "STYLES",
                    resolved: model.resolvedStyles.first,
                    extra: max(0, model.resolvedStyles.count - 1),
                    raw: element.styles.first(where: { !$0.inline })?.source
                )
                sourceRow(
                    label: "SCRIPT",
                    resolved: model.resolvedScript,
                    raw: scriptFallback(element)
                )
            }
            promptField
        }
        .padding(16)
        .frame(width: 460, alignment: .leading)
        .onAppear {
            // One async hop — focusing during popover presentation is
            // silently dropped.
            DispatchQueue.main.async { fieldFocused = true }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let element = model.selection {
                Text("<\(element.summary)>")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(1)
                if let text = element.text, !text.isEmpty {
                    Text("“\(text.prefix(60))\(text.count > 60 ? "…" : "")”")
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.mutedForeground)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func sourceRow(
        label: String,
        resolved: ResolvedSource?,
        extra: Int = 0,
        raw: String?
    ) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .sectionLabelStyle()
                .frame(width: 72, alignment: .leading)
            if let resolved {
                Text(resolved.display)
                    .font(Theme.Fonts.mono)
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if extra > 0 {
                    Text("+\(extra) more")
                        .font(Theme.Fonts.secondary)
                        .foregroundStyle(Theme.mutedForeground)
                }
                CopyIconButton(text: resolved.absolutePath, help: "Copy path")
            } else if let raw, !raw.isEmpty {
                Text(raw)
                    .font(Theme.Fonts.secondary)
                    .foregroundStyle(Theme.mutedForeground)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("not detected")
                    .font(Theme.Fonts.secondary)
                    .foregroundStyle(Theme.mutedForeground)
            }
            Spacer(minLength: 0)
        }
        // Every row the height of its copy button, found or not.
        .frame(minHeight: Theme.Control.xs)
    }

    /// Something honest when no script file resolved: the first attributed
    /// handler ("onClick · React"), or nothing.
    private func scriptFallback(_ element: InspectedElement) -> String? {
        guard let handler = element.scripts.first else { return nil }
        if let source = handler.source { return source }
        switch handler.origin {
        case "reactProp": return "\(handler.type) · React"
        case "inline": return "\(handler.type) attribute"
        default: return handler.type
        }
    }

    private var canPrompt: Bool {
        model.server.cwd != nil
            && !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var promptField: some View {
        HStack(spacing: 8) {
            TextField("Describe a change to this element…", text: $instruction)
                .textFieldStyle(.plain)
                .font(Theme.Fonts.body)
                .focused($fieldFocused)
                .onSubmit { sendNow() }
                .padding(.horizontal, 10)
                .frame(height: Theme.Control.sm)
                .fieldSurface(focused: fieldFocused)
            HoustonButton(
                title: "Send to Claude", variant: .primary, size: .sm, enabled: canPrompt
            ) { sendNow() }
            HoustonButton(
                title: "Save for Later", variant: .outline, size: .sm,
                enabled: canPrompt && model.annotations != nil
            ) { saveToList() }
        }
    }

    private func sendNow() {
        guard canPrompt else { return }
        model.send(instruction: instruction)
        instruction = ""
        // Done with this element — dismiss the popover and unpin.
        model.clearSelection()
    }

    private func saveToList() {
        guard canPrompt else { return }
        model.saveComment(instruction)
        instruction = ""
        // The annotations badge (and pins, when shown) confirm the save.
        model.clearSelection()
    }
}

// MARK: - Annotations panel

private struct AnnotationsPanel: View {
    @ObservedObject var model: WebPreviewModel
    @ObservedObject var store: AnnotationStore

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("TASKS")
                    .sectionLabelStyle()
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if store.items.isEmpty {
                        Text("Click an element in inspect mode and “Save for Later” to queue up changes.")
                            .font(Theme.Fonts.body)
                            .foregroundStyle(Theme.mutedForeground)
                            .padding(.horizontal, 12)
                            .padding(.top, 4)
                    }
                    ForEach(Array(store.open.enumerated()), id: \.element.id) { index, item in
                        row(item, pin: index + 1)
                    }
                    if !store.doneItems.isEmpty {
                        Text("DONE")
                            .sectionLabelStyle()
                            .padding(.horizontal, 12)
                            .padding(.top, 12)
                            .padding(.bottom, 4)
                        ForEach(store.doneItems) { item in
                            row(item, pin: nil).opacity(0.55)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(maxHeight: .infinity)
            if !unsentOpen.isEmpty {
                Rectangle()
                    .fill(Theme.border)
                    .frame(height: 1)
                HoustonButton(
                    title: "Send all open (\(unsentOpen.count))", variant: .primary,
                    size: .sm, enabled: model.server.cwd != nil
                ) {
                    model.sendAllOpen()
                }
                .padding(.vertical, 12)
            }
        }
        .background(Theme.card)
    }

    private var unsentOpen: [Annotation] {
        store.open.filter { !$0.sent }
    }

    private func row(_ item: Annotation, pin: Int?) -> some View {
        AnnotationRowView(
            item: item,
            projectPath: model.server.cwd,
            onSend: { model.sendAnnotation(item.id) },
            onToggleDone: {
                item.done ? store.markUndone(item.id) : store.markDone(item.id)
            },
            onDelete: { store.remove(item.id) },
            onEdit: { store.updateComment(item.id, comment: $0) }
        )
    }
}

// MARK: - Small pieces

private struct ToolbarIconButton: View {
    let icon: String
    let help: String
    var active = false
    var badge = 0
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            LucideIcon(icon, size: 16)
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        // Pinned 4pt past the button's corner with a 2pt
                        // ring in the bar's own colour.
                        CountBubble(count: badge)
                            .background(Capsule().fill(Theme.card).padding(-2))
                            .offset(x: 12, y: -12)
                    }
                }
        }
        // A square sm icon button: ghost at rest, a solid `primary` fill
        // while its toggle is on.
        .buttonStyle(HoustonButtonStyle(
            variant: active ? .primary : .ghost, size: .sm, hovered: hovered, square: true
        ))
        .onHover { hovered = $0 }
        .help(help)
    }
}

/// The model owns the WKWebView; SwiftUI only adopts it — same ownership
/// philosophy as `TerminalHostView`, so representable re-creation never
/// tears down page state.
private struct WebViewRepresentable: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
