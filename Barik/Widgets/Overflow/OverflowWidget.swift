import SwiftUI

/// The `+N` pill standing in for the widgets that did not fit one side of the
/// bar. Clicking it opens a popup hosting those widgets.
struct OverflowWidget: View {
    let side: MenuBarOverflow.Side
    let items: [TomlWidgetItem]
    let hostedView: (TomlWidgetItem) -> AnyView

    @State private var rect: CGRect = .zero

    var body: some View {
        Text("+\(items.count)")
            .font(.system(size: 13, weight: .semibold))
            .monospacedDigit()
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(Color.noActive))
            .background(
                GeometryReader { geometry in
                    Color.clear
                        .onAppear {
                            rect = geometry.frame(in: .global)
                        }
                        .onChange(of: geometry.frame(in: .global)) { _, newState in
                            rect = newState
                        }
                }
            )
            .experimentalConfiguration(cornerRadius: 15)
            .frame(maxHeight: .infinity)
            .background(.black.opacity(0.001))
            .onTapGesture {
                MenuBarPopup.show(rect: rect, id: "overflow-\(side)") {
                    OverflowPopup(items: items, hostedView: hostedView)
                }
            }
    }
}

/// Hosts the overflowed widgets; each keeps working as it does in the bar.
struct OverflowPopup: View {
    let items: [TomlWidgetItem]
    let hostedView: (TomlWidgetItem) -> AnyView

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Hidden widgets")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            ForEach(items, id: \.instanceID) { item in
                hostedView(item)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(height: 38)
            }
        }
        .frame(minWidth: 160, alignment: .leading)
        .padding(20)
        .foregroundStyle(Color.foregroundOutside)
    }
}
