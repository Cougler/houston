import SwiftUI

/// The Map module: where you are in a split terminal's layout.
///
/// Trellis's layout is nested — a panel can be maximized, then zoomed
/// back out a level at a time through the groups that hold it — so once a
/// panel fills the terminal there is no telling what sits around it. The
/// map always draws the WHOLE layout: the panel holding the keyboard is
/// filled, and when the dock is zoomed in, the part on screen is outlined
/// and the rest dims.
///
/// Click a panel to hand it the keyboard; double-click to maximize it (or
/// restore). "Zoom out" steps up one level.
struct DockMapView: View {
    @ObservedObject var store: DockMapStore
    let tabID: UUID
    let onFocus: (UUID) -> Void
    let onToggleMaximize: (UUID) -> Void
    let onZoomOut: () -> Void

    /// Air between neighbouring panels.
    private static let gap: CGFloat = 3

    var body: some View {
        if let map = store.maps[tabID], !map.panels.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                canvas(map)
                caption(map)
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 4)
        } else {
            // The dock reports a moment after the first split.
            Text("No split panes")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 8)
                .frame(height: 26)
        }
    }

    /// The layout at the dock's own proportions, within a sane band — a
    /// very wide or very tall terminal would otherwise make a sliver.
    private func canvas(_ map: DockMap) -> some View {
        let aspect = map.size.width > 0 && map.size.height > 0
            ? map.size.height / map.size.width : 0.6
        return GeometryReader { geo in
            let bounds = geo.size
            ZStack(alignment: .topLeading) {
                ForEach(map.panels) { panel in
                    cell(panel, map: map, in: bounds)
                }
                if map.framed {
                    let frame = Self.frame(map.camera, in: bounds, inset: 0)
                    RoundedRectangle(cornerRadius: Theme.radiusControl)
                        .strokeBorder(Theme.buttonActiveStroke, lineWidth: 1.5)
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
        }
        .aspectRatio(1 / min(max(aspect, 0.4), 0.9), contentMode: .fit)
    }

    private func cell(_ panel: DockMap.Panel, map: DockMap, in bounds: CGSize) -> some View {
        let frame = Self.frame(panel.rect, in: bounds, inset: Self.gap / 2)
        let focused = map.focused.map(panel.panes.contains) ?? false
        // Off screen while the dock is zoomed in elsewhere.
        let onScreen = !map.framed || map.camera.insetBy(dx: -0.001, dy: -0.001)
            .contains(CGPoint(x: panel.rect.midX, y: panel.rect.midY))
        return MapCell(
            title: panel.title,
            tabs: panel.panes.count,
            focused: focused,
            size: frame.size
        )
        .opacity(onScreen ? 1 : 0.4)
        .offset(x: frame.minX, y: frame.minY)
        // Both fire on a double-click: the first click focuses at once
        // (no wait to rule a second one out), the second maximizes.
        .onTapGesture {
            if let pane = panel.selected { onFocus(pane) }
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            if let pane = panel.selected { onToggleMaximize(pane) }
        })
    }

    /// Where you are, in words, with the way back out.
    private func caption(_ map: DockMap) -> some View {
        let shown = map.panels.filter {
            map.camera.insetBy(dx: -0.001, dy: -0.001)
                .contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY))
        }.count
        let total = map.panels.count
        return HStack(spacing: 8) {
            Text(map.framed
                ? "Showing \(shown) of \(total) panels"
                : "\(total) panels")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if map.framed {
                LinkButton(title: "Zoom out", action: onZoomOut)
            }
        }
        .frame(height: 18)
    }

    /// A world rect (unit square) on the canvas, on whole points.
    private static func frame(_ rect: CGRect, in bounds: CGSize, inset: CGFloat) -> CGRect {
        let minX = (rect.minX * bounds.width + inset).rounded()
        let minY = (rect.minY * bounds.height + inset).rounded()
        let maxX = (rect.maxX * bounds.width - inset).rounded()
        let maxY = (rect.maxY * bounds.height - inset).rounded()
        return CGRect(
            x: minX, y: minY,
            width: max(maxX - minX, 2), height: max(maxY - minY, 2)
        )
    }
}

/// One panel on the map: its showing tab's title, and how many tabs it
/// holds when more than one.
private struct MapCell: View {
    let title: String
    let tabs: Int
    let focused: Bool
    let size: CGSize

    @State private var hovered = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: Theme.radiusControl)
                .fill(focused ? Theme.buttonActiveFill : Theme.controlChip)
            if hovered, !focused {
                RoundedRectangle(cornerRadius: Theme.radiusControl)
                    .fill(Theme.rowHovered)
            }
            // A label only where there is room to read one.
            if size.width >= 44, size.height >= 20 {
                HStack(spacing: 4) {
                    Text(title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if tabs > 1 {
                        Text("+\(tabs - 1)")
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .font(.system(size: 10, weight: focused ? .medium : .regular))
                .foregroundStyle(focused ? Theme.text : Theme.textSecondary)
                .padding(.horizontal, 6)
                .padding(.top, 5)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .help(tabs > 1 ? "\(title) (+\(tabs - 1) more)" : title)
    }
}
