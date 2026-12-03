import AppKit
import SwiftUI

/// `script.<name>`: draws what the widget's command printed last. Nothing
/// shows until the command prints, or while it prints no items.
struct ScriptWidget: View {
    @ObservedObject var model: ScriptWidgetModel

    var body: some View {
        switch model.state {
        case .waiting:
            EmptyView()
        case .items(let items):
            if !items.isEmpty {
                HStack(spacing: 8) {
                    ForEach(items) { item in
                        ScriptItemView(item: item, model: model)
                    }
                }
                .experimentalConfiguration(cornerRadius: 15)
                .frame(maxHeight: .infinity)
                .background(.black.opacity(0.001))
                .animation(.smooth(duration: 0.3), value: items)
            }
        case .failed(let failure):
            ScriptFailureView(failure: failure, model: model)
        }
    }
}

private struct ScriptItemView: View {
    let item: ScriptItem
    let model: ScriptWidgetModel

    @State private var rect: CGRect = .zero

    var body: some View {
        HStack(spacing: 4) {
            if let icon = item.icon {
                ScriptIconView(icon: icon)
            }
            if let label = item.label {
                Text(label)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .font(.headline)
        .foregroundStyle(item.color ?? .foregroundOutside)
        .shadow(color: .foregroundShadowOutside, radius: 3)
        .padding(.horizontal, item.style == .pill ? 8 : 0)
        .padding(.vertical, item.style == .pill ? 4 : 0)
        .background {
            if item.style == .pill {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.noActive)
                    .shadow(color: .shadow, radius: 2)
            }
        }
        .background(
            GeometryReader { geometry in
                Color.clear
                    .onAppear {
                        rect = geometry.frame(in: .global)
                    }
                    .onChange(of: geometry.frame(in: .global)) { _, newFrame in
                        rect = newFrame
                    }
            }
        )
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            if let click = item.click {
                model.perform(click)
            } else if !item.popup.isEmpty {
                let itemID = item.id
                MenuBarPopup.show(rect: rect, id: "script.\(model.name).\(itemID)") {
                    [model] in
                    ScriptPopup(model: model, itemID: itemID)
                }
            }
        }
        .help(item.tooltip ?? "")
        .transition(.blurReplace)
    }
}

/// Shown while the command fails; the popup says why.
private struct ScriptFailureView: View {
    let failure: ScriptFailure
    let model: ScriptWidgetModel

    @State private var rect: CGRect = .zero

    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.headline)
            .foregroundStyle(.yellow)
            .shadow(color: .foregroundShadowOutside, radius: 3)
            .background(
                GeometryReader { geometry in
                    Color.clear
                        .onAppear {
                            rect = geometry.frame(in: .global)
                        }
                        .onChange(of: geometry.frame(in: .global)) { _, newFrame in
                            rect = newFrame
                        }
                }
            )
            .experimentalConfiguration(cornerRadius: 15)
            .frame(maxHeight: .infinity)
            .background(.black.opacity(0.001))
            .onTapGesture {
                MenuBarPopup.show(rect: rect, id: "script.\(model.name).failure") { [model] in
                    ScriptFailurePopup(model: model)
                }
            }
            .help("\(ScriptWidgetManager.idPrefix)\(model.name): \(failure.message)")
    }
}

struct ScriptIconView: View {
    let icon: ScriptIcon

    var body: some View {
        switch icon {
        case .symbol(let name):
            Image(systemName: name)
        case .text(let text):
            Text(text)
                .fixedSize()
        case .app(let bundleID):
            if let image = Self.appIcon(bundleID) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 18, height: 18)
            } else {
                Image(systemName: "app.dashed")
            }
        }
    }

    private static func appIcon(_ bundleID: String) -> NSImage? {
        let key = "script-app-icon:\(bundleID)" as NSString
        if let cached = ImageCache.shared.object(forKey: key) { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        ImageCache.shared.setObject(image, forKey: key)
        return image
    }
}
