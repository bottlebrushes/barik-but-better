import SwiftUI

/// Widgets that did not fit on each side of the bar, in bar order.
struct MenuBarOverflow: Equatable {
    enum Side {
        /// The whole bar on screens without a notch (or without a `notch`
        /// item); the part before the notch otherwise.
        case left
        /// The part after the notch.
        case right
    }

    var left: [UUID] = []
    var right: [UUID] = []

    subscript(side: Side) -> [UUID] {
        get { side == .left ? left : right }
        set {
            if side == .left { left = newValue } else { right = newValue }
        }
    }
}

/// How `MenuBarLayout` treats one of its direct children.
struct MenuBarItemRole {
    enum Kind {
        /// Sized to its ideal width; moved into its side's overflow pill when
        /// the side runs out of room.
        case widget
        /// Takes an equal share of its side's free space, none when the side is full.
        case spacer
        /// Covers the notch: the items before it fill the space left of the
        /// notch, the items after it the space right of it. Takes no space on
        /// screens without a notch.
        case notch
        /// The `+N` pill of one side.
        case overflowPill
        /// Follows the last item without spacing.
        case trailingAttachment
    }

    var kind: Kind
    /// Never moved into the overflow pill.
    var pinned = false
    /// Draws itself narrower when proposed less than its ideal width; offered
    /// the room left once its side's unpinned widgets have overflowed.
    var compressible = false
    /// Draws itself narrower when proposed less than its ideal width, and does
    /// so before any widget of its side overflows (the clock's event line).
    var truncatesFirst = false
    /// Reported (and listed in the pill's popup) when the item overflows.
    /// Items without one (dividers, drop targets) simply disappear.
    var overflowID: UUID?
    /// The side an overflow pill belongs to.
    var side: MenuBarOverflow.Side = .left
}

private struct MenuBarItemRoleKey: LayoutValueKey {
    static let defaultValue = MenuBarItemRole(kind: .widget, pinned: true)
}

extension View {
    func menuBarItemRole(_ role: MenuBarItemRole) -> some View {
        layoutValue(key: MenuBarItemRoleKey.self, value: role)
    }
}

/// Lays the bar out like an `HStack`, except that:
/// - a `notch` item is placed exactly over the screen's notch, so the items
///   before it end left of the notch and the items after it start right of it;
/// - widgets that do not fit their side are taken out of the bar (from the
///   side's inner end inwards, skipping pinned widgets) and replaced by that
///   side's overflow pill; if the side is still too full, compressible widgets
///   are proposed the width that is left, so nothing runs under the notch or
///   off-screen. Widgets that truncate first give up width before anything
///   overflows, and take back what the overflow frees.
struct MenuBarLayout: Layout {
    /// x of the layout's leading edge in the bar window, whose origin is the
    /// left edge of the screen the bar is on.
    let originX: CGFloat
    let notch: BarNotch?
    let spacing: CGFloat
    /// The overflow last reported through `onOverflowChange`.
    let overflow: MenuBarOverflow
    let onOverflowChange: (MenuBarOverflow) -> Void

    private enum Alignment {
        case leading, center, trailing
    }

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGSize {
        if let width = proposal.width, let height = proposal.height {
            return CGSize(width: width, height: height)
        }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(
            width: proposal.width
                ?? sizes.reduce(0) { $0 + $1.width }
                + spacing * CGFloat(max(0, subviews.count - 1)),
            height: proposal.height ?? sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
        cache: inout ()
    ) {
        let roles = subviews.map { $0[MenuBarItemRoleKey.self] }
        let height = bounds.height
        var widths = subviews.indices.map { index -> CGFloat in
            switch roles[index].kind {
            case .spacer, .notch:
                return 0
            case .widget, .overflowPill, .trailingAttachment:
                return subviews[index].sizeThatFits(
                    ProposedViewSize(width: nil, height: height)
                ).width
            }
        }
        var pills: [MenuBarOverflow.Side: Int] = [:]
        for index in subviews.indices where roles[index].kind == .overflowPill {
            pills[roles[index].side] = index
        }

        var placed = Set<Int>()
        func place(_ index: Int, x: CGFloat, width: CGFloat) {
            subviews[index].place(
                at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: width, height: height))
            placed.insert(index)
        }

        func gap(before index: Int, at position: Int) -> CGFloat {
            position == 0 || roles[index].kind == .trailingAttachment ? 0 : spacing
        }

        var result = MenuBarOverflow()

        func arrange(
            _ items: [Int], from lowerX: CGFloat, to upperX: CGFloat,
            alignment: Alignment, side: MenuBarOverflow.Side
        ) {
            let pill = pills[side]

            /// The items left in the bar once `hidden` are taken out, with the
            /// pill where the first listed hidden widget was.
            func row(hiding hidden: Set<Int>) -> [Int] {
                var row: [Int] = []
                var pillInserted = false
                for index in items {
                    if !hidden.contains(index) {
                        row.append(index)
                    } else if !pillInserted, let pill, roles[index].overflowID != nil {
                        row.append(pill)
                        pillInserted = true
                    }
                }
                return row
            }

            func width(of row: [Int]) -> CGFloat {
                row.enumerated().reduce(0) { total, entry in
                    total + gap(before: entry.element, at: entry.offset) + widths[entry.element]
                }
            }

            // Widgets give way from the inner end of the side inwards: those
            // after its first spacer from the spacer onwards, then those
            // before it from the spacer backwards. Without a spacer the right
            // side gives way from the notch rightwards and the other sides
            // from their end leftwards.
            let firstSpacer = items.firstIndex { roles[$0].kind == .spacer }
            let before = firstSpacer.map { Array(items[..<$0]) } ?? (alignment == .trailing ? [] : items)
            let after = firstSpacer.map { Array(items[($0 + 1)...]) } ?? (alignment == .trailing ? items : [])
            let candidates = (after + before.reversed()).filter {
                roles[$0].kind == .widget && !roles[$0].pinned && widths[$0] > 0
            }

            /// Proposes `index` a new width; returns how much narrower it got.
            func resize(_ index: Int, to proposed: CGFloat) -> CGFloat {
                let fitted = subviews[index].sizeThatFits(
                    ProposedViewSize(width: max(0, proposed), height: height)
                ).width
                defer { widths[index] = fitted }
                return widths[index] - fitted
            }

            let available = upperX - lowerX
            let idealWidths = widths
            var hidden = Set<Int>()
            var visible = row(hiding: hidden)

            var excess = width(of: visible) - available
            for index in visible where excess > 0 && roles[index].truncatesFirst {
                excess -= resize(index, to: widths[index] - excess)
            }

            for candidate in candidates {
                if width(of: visible) <= available { break }
                hidden.insert(candidate)
                visible = row(hiding: hidden)
            }

            if !hidden.isEmpty {
                var spare = available - width(of: visible)
                for index in visible where spare > 0 && roles[index].truncatesFirst {
                    spare += resize(index, to: min(idealWidths[index], widths[index] + spare))
                }
            }

            // Widgets that can draw narrower (the spaces) take what is left.
            excess = width(of: visible) - available
            for index in visible where excess > 0 && roles[index].compressible {
                excess -= resize(index, to: widths[index] - excess)
            }

            let used = width(of: visible)
            let free = available - used
            let spacerCount = visible.filter { roles[$0].kind == .spacer }.count
            let spacerWidth = spacerCount > 0 ? max(0, free) / CGFloat(spacerCount) : 0
            var x: CGFloat =
                if spacerCount > 0 || free < 0 {
                    lowerX
                } else {
                    switch alignment {
                    case .leading: lowerX
                    case .center: lowerX + free / 2
                    case .trailing: upperX - used
                    }
                }
            for (position, index) in visible.enumerated() {
                x += gap(before: index, at: position)
                let width = roles[index].kind == .spacer ? spacerWidth : widths[index]
                place(index, x: x, width: width)
                x += width
            }

            result[side] = items.filter { hidden.contains($0) }.compactMap { roles[$0].overflowID }
        }

        let flow = subviews.indices.filter {
            roles[$0].kind != .overflowPill && roles[$0].kind != .notch
        }
        let notchItem = subviews.indices.first { roles[$0].kind == .notch }
        let notchSpan: ClosedRange<CGFloat>? = notch.flatMap { notch in
            let minX = bounds.minX + notch.minX - originX
            let maxX = bounds.minX + notch.maxX - originX
            return minX > bounds.minX && maxX < bounds.maxX ? minX...maxX : nil
        }

        if let notchItem, let notchSpan {
            place(notchItem, x: notchSpan.lowerBound, width: notchSpan.upperBound - notchSpan.lowerBound)
            arrange(
                flow.filter { $0 < notchItem }, from: bounds.minX,
                to: notchSpan.lowerBound - spacing, alignment: .leading, side: .left)
            arrange(
                flow.filter { $0 > notchItem }, from: notchSpan.upperBound + spacing,
                to: bounds.maxX, alignment: .trailing, side: .right)
        } else {
            arrange(flow, from: bounds.minX, to: bounds.maxX, alignment: .center, side: .left)
        }

        // Overflowed widgets, unused pills and notch items without a notch
        // stay alive (so they keep measuring) but are parked off-screen.
        for index in subviews.indices where !placed.contains(index) {
            subviews[index].place(
                at: CGPoint(x: bounds.minX - 10_000, y: bounds.midY), anchor: .trailing,
                proposal: ProposedViewSize(width: widths[index], height: height))
        }

        if result != overflow {
            DispatchQueue.main.async { onOverflowChange(result) }
        }
    }
}
