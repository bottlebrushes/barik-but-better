import AppKit
import SwiftUI

/// Shows the output volume as a speaker (or headphones) symbol with an optional percentage.
/// Scrolling over it changes the volume; clicking opens the sound popup.
struct VolumeWidget: View {
    @EnvironmentObject var configProvider: ConfigProvider
    var config: ConfigData { configProvider.config }
    var showPercentage: Bool { config["show-percentage"]?.boolValue ?? false }
    var scrollEnabled: Bool { config["scroll-enabled"]?.boolValue ?? true }
    /// Volume change per scroll-wheel notch, in percent.
    var scrollStep: Int { max(config["scroll-step"]?.intValue ?? 5, 1) }
    var showInputDevices: Bool { config["show-input-devices"]?.boolValue ?? true }
    /// `click-action = "system"` opens macOS's own Sound panel, or Control
    /// Center when Sound isn't in the menu bar.
    var opensSystemPanel: Bool { config["click-action"]?.stringValue == "system" }

    @ObservedObject private var audioManager = AudioManager.shared
    @State private var rect: CGRect = .zero

    var body: some View {
        HStack(spacing: 5) {
            // macOS's own Sound icon when Sound is in the menu bar.
            SystemMenuBarIcon(extra: "sound") {
                symbol
                    .contentTransition(.symbolEffect(.replace))
            }
            if showPercentage, let volume = audioManager.volume {
                Text("\(Int((volume * 100).rounded()))%")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .opacity(audioManager.isMuted ? 0.5 : 1)
            }
        }
        .font(.system(size: 15))
        .foregroundStyle(Color.foregroundOutside)
        .shadow(color: .foregroundShadowOutside, radius: 3)
        .background(
            GeometryReader { geometry in
                Color.clear
                    .onAppear { rect = geometry.frame(in: .global) }
                    .onChange(of: geometry.frame(in: .global)) { _, newValue in
                        rect = newValue
                    }
            }
        )
        .contentShape(Rectangle())
        .experimentalConfiguration(cornerRadius: 15)
        .frame(maxHeight: .infinity)
        .background(.black.opacity(0.001))
        .background(ScrollWheelReader(onScroll: handleScroll))
        .onTapGesture {
            let rect = rect
            let showInputDevices = showInputDevices
            let showPopup = {
                MenuBarPopup.show(rect: rect, id: "volume") {
                    VolumePopup(showInputDevices: showInputDevices)
                }
            }
            if opensSystemPanel {
                SystemMenuExtras.open([.sound, .controlCenter], under: rect, fallback: showPopup)
            } else {
                showPopup()
            }
        }
    }

    /// Muted shows a slashed speaker; headphones show their own symbol; otherwise the speaker's waves
    /// fill with the volume, as in Control Center. One symbol keeps the widget's width steady.
    private var symbol: Image {
        guard let volume = audioManager.volume else {
            return Image(systemName: audioManager.currentOutput?.symbolName ?? "speaker.fill")
        }
        if audioManager.isMuted || volume == 0 {
            return Image(systemName: "speaker.slash.fill")
        }
        if let output = audioManager.currentOutput, output.isHeadphones {
            return Image(systemName: output.symbolName)
        }
        return Image(systemName: "speaker.wave.3.fill", variableValue: Double(volume))
    }

    private func handleScroll(_ event: NSEvent) {
        guard scrollEnabled, audioManager.canSetVolume,
            // Momentum after a trackpad swipe would keep changing the volume after the fingers lift.
            event.momentumPhase.isEmpty
        else { return }
        // Up (fingers or wheel away from the user) raises the volume, whatever the scroll direction setting.
        let delta = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
        guard delta != 0 else { return }
        let step = Float(scrollStep) / 100
        if event.hasPreciseScrollingDeltas {
            audioManager.adjustVolume(by: Float(delta) * step / 10)
        } else {
            audioManager.adjustVolume(by: delta > 0 ? step : -step)
        }
    }
}

/// Delivers scroll-wheel events over the view it backs without taking clicks or drags from the
/// SwiftUI views above it.
private struct ScrollWheelReader: NSViewRepresentable {
    let onScroll: (NSEvent) -> Void

    func makeNSView(context: Context) -> ScrollWheelReaderView {
        let view = ScrollWheelReaderView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ nsView: ScrollWheelReaderView, context: Context) {
        nsView.onScroll = onScroll
    }
}

private final class ScrollWheelReaderView: NSView {
    var onScroll: ((NSEvent) -> Void)?
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeMonitor()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let window = self.window, event.window === window,
                self.bounds.contains(self.convert(event.locationInWindow, from: nil))
            else { return event }
            self.onScroll?(event)
            return nil
        }
    }

    deinit {
        removeMonitor()
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}

struct VolumeWidget_Previews: PreviewProvider {
    static var previews: some View {
        ZStack {
            VolumeWidget()
        }.frame(width: 200, height: 100)
            .background(.yellow)
            .environmentObject(ConfigProvider(config: [:]))
    }
}
