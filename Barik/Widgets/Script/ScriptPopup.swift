import SwiftUI

/// An item's `popup` rows, kept live while the command keeps printing.
struct ScriptPopup: View {
    @ObservedObject var model: ScriptWidgetModel
    let itemID: String

    private var item: ScriptItem? {
        guard case .items(let items) = model.state else { return nil }
        return items.first { $0.id == itemID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let item, item.icon != nil || item.label != nil {
                HStack(spacing: 8) {
                    if let icon = item.icon {
                        ScriptIconView(icon: icon)
                            .foregroundStyle(item.color ?? .white)
                    }
                    if let label = item.label {
                        Text(label)
                    }
                }
                .font(.system(size: 13, weight: .semibold))
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array((item?.popup ?? []).enumerated()), id: \.offset) { _, row in
                    ScriptPopupRowView(row: row, model: model)
                }
            }
        }
        .foregroundStyle(.white)
        .frame(minWidth: 220, alignment: .leading)
        .fixedSize()
        .padding(20)
    }
}

private struct ScriptPopupRowView: View {
    let row: ScriptPopupRow
    let model: ScriptWidgetModel

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            if let icon = row.icon {
                ScriptIconView(icon: icon)
                    .frame(width: 18)
                    .foregroundStyle(row.color ?? .white)
            }
            if let label = row.label {
                Text(label)
                    .foregroundStyle(row.icon == nil ? row.color ?? .white : .white)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(.white.opacity(isHovered && row.click != nil ? 0.12 : 0))
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            guard row.click != nil else { return }
            isHovered = hovering
            if hovering {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
        .onTapGesture {
            if let click = row.click {
                model.perform(click)
            }
        }
    }
}

/// Why the command failed, with its stderr, and a way to run it again.
struct ScriptFailurePopup: View {
    @ObservedObject var model: ScriptWidgetModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                Text("\(ScriptWidgetManager.idPrefix)\(model.name)")
                Spacer(minLength: 16)
                Button {
                    model.refresh(reason: "retry")
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12))
                        .opacity(0.6)
                }
                .buttonStyle(.plain)
                .help("Run again")
                .onHover { hovering in
                    if hovering {
                        NSCursor.pointingHand.push()
                    } else {
                        NSCursor.pop()
                    }
                }
            }
            .font(.system(size: 13, weight: .semibold))

            if case .failed(let failure) = model.state {
                Text(failure.message)
                    .font(.system(size: 12))
                if !failure.detail.isEmpty {
                    ScrollView {
                        Text(failure.detail)
                            .font(.system(size: 11, design: .monospaced))
                            .opacity(0.7)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 200)
                }
            } else {
                Text("The command runs fine again.")
                    .font(.system(size: 12))
                    .opacity(0.7)
            }
        }
        .foregroundStyle(.white)
        .frame(width: 360, alignment: .leading)
        .padding(20)
    }
}
