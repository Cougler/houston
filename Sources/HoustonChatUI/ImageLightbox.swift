import HoustonChatEngine
import AppKit
import SwiftUI

/// A picture shown large over the window (2026-12-17): the chat's image
/// thumbnails (staged in the composer, in a sent bubble, in the
/// transcript) open here instead of jumping out to Preview. A borderless
/// child window over the main window's content, so it needs no slot in
/// the root view (that body is at the type-checker's limit). Click
/// anywhere or Esc closes; the corner offers Preview for the real file.
@MainActor
public enum ImageLightbox {
    private static var window: LightboxWindow?
    private static var resizeObserver: NSObjectProtocol?

    /// `openInPreview` hands the picture to Preview (the file, or pasted
    /// bytes written out); nil hides that button.
    public static func show(_ image: NSImage, openInPreview: (() -> Void)? = nil) {
        guard let parent = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        close(animated: false)
        let frame = parent.contentRect(forFrameRect: parent.frame)
        let lightbox = LightboxWindow(
            contentRect: frame, styleMask: [.borderless],
            backing: .buffered, defer: false
        )
        lightbox.isOpaque = false
        lightbox.backgroundColor = .clear
        lightbox.hasShadow = false
        lightbox.isReleasedWhenClosed = false
        lightbox.onClose = { close(animated: true) }
        let host = NSHostingView(rootView: LightboxView(
            image: image, openInPreview: openInPreview, onClose: { close(animated: true) }
        ))
        host.frame = NSRect(origin: .zero, size: frame.size)
        host.autoresizingMask = [.width, .height]
        lightbox.contentView = host
        lightbox.alphaValue = 0
        parent.addChildWindow(lightbox, ordered: .above)
        lightbox.makeKeyAndOrderFront(nil)
        window = lightbox
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            lightbox.animator().alphaValue = 1
        }
        // A resize underneath would leave the box misfit: just close.
        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: parent, queue: .main
        ) { _ in MainActor.assumeIsolated { close(animated: false) } }
    }

    public static func close(animated: Bool) {
        guard let lightbox = window else { return }
        window = nil
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        resizeObserver = nil
        if animated {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.10
                lightbox.animator().alphaValue = 0
            }, completionHandler: { MainActor.assumeIsolated { dismiss(lightbox) } })
        } else {
            dismiss(lightbox)
        }
    }

    private static func dismiss(_ lightbox: NSWindow) {
        let parent = lightbox.parent
        parent?.removeChildWindow(lightbox)
        lightbox.orderOut(nil)
        parent?.makeKeyAndOrderFront(nil)
    }
}

/// Borderless windows refuse key status by default; the lightbox takes
/// it so Esc reaches it.
private final class LightboxWindow: NSWindow {
    public var onClose: (() -> Void)?
    public override var canBecomeKey: Bool { true }

    public override func cancelOperation(_ sender: Any?) { onClose?() }

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 || event.keyCode == 49 { onClose?() } else { super.keyDown(with: event) }
    }
}

private struct LightboxView: View {
    public let image: NSImage
    public let openInPreview: (() -> Void)?
    public let onClose: () -> Void

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                // The modal scrim. No surface: the picture itself takes
                // the radius and the modal layer's `xl` shadow.
                Theme.overlay
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onClose)
                let fitted = fit(image.size, in: CGSize(
                    width: geo.size.width - 96, height: geo.size.height - 96
                ))
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: fitted.width, height: fitted.height)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
                    .elevation(.xl)
                    .onTapGesture(perform: onClose)
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 8) {
                    if let openInPreview {
                        corner("external-link", help: "Open in Preview") {
                            openInPreview()
                            onClose()
                        }
                    }
                    corner("x", help: "Close", action: onClose)
                }
                .padding(16)
            }
        }
    }

    /// A round 32pt control on the scrim. White on a white wash: the
    /// scrim is black in both appearances, so no page token fits here.
    private func corner(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            LucideIcon(icon, size: 16)
                .foregroundStyle(.white)
                .frame(width: Theme.Control.sm, height: Theme.Control.sm)
                .background(Circle().fill(Color.white.opacity(0.14)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// The picture at its own size, scaled down (never up) to fit.
    private func fit(_ size: CGSize, in box: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0, box.width > 0, box.height > 0 else {
            return CGSize(width: 1, height: 1)
        }
        let scale = min(1, box.width / size.width, box.height / size.height)
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }
}
