import SwiftUI

/// macOS's Control Center icon; clicking it opens Control Center itself under
/// the bar. Stands in for the Control Center item in the system menu bar, which
/// the status items tray then leaves out.
struct ControlCenterWidget: View {
    @State private var rect: CGRect = .zero

    var body: some View {
        SystemMenuBarIcon(extra: "controlcenter") {
            Image(systemName: "switch.2")
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect = $0 }
        .contentShape(Rectangle())
        .font(.system(size: 15))
        .experimentalConfiguration(cornerRadius: 15)
        .frame(maxHeight: .infinity)
        .background(.black.opacity(0.001))
        .onTapGesture {
            SystemMenuExtras.open([.controlCenter], under: rect) {}
        }
    }
}
