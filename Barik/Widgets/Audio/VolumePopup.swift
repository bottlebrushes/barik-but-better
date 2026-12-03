import AppKit
import CoreAudio
import SwiftUI

/// A Control Center style sound popup: volume slider with a mute button, then the output and
/// input devices to choose from. Controls the output device does not allow are left out.
struct VolumePopup: View {
    let showInputDevices: Bool

    @ObservedObject private var audioManager = AudioManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Sound")
                .font(.headline)
                .foregroundColor(.white)
                .padding(.bottom, 10)

            volumeSection

            if !audioManager.outputDevices.isEmpty {
                sectionDivider
                deviceSection(
                    title: "Output",
                    devices: audioManager.outputDevices,
                    selectedID: audioManager.defaultOutputID,
                    select: audioManager.setDefaultOutput)
            }

            if showInputDevices && !audioManager.inputDevices.isEmpty {
                sectionDivider
                deviceSection(
                    title: "Input",
                    devices: audioManager.inputDevices,
                    selectedID: audioManager.defaultInputID,
                    select: audioManager.setDefaultInput)
            }

            sectionDivider

            Button {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Text("Sound Settings...")
                    .font(.body)
                    .foregroundColor(.white)
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(16)
        .frame(width: 280)
        .background(Color.black)
    }

    private var sectionDivider: some View {
        Divider()
            .background(Color.gray.opacity(0.3))
            .padding(.vertical, 8)
    }

    @ViewBuilder
    private var volumeSection: some View {
        if let volume = audioManager.volume {
            HStack(spacing: 10) {
                if audioManager.canMute {
                    Button {
                        audioManager.setMuted(!audioManager.isMuted)
                    } label: {
                        Image(systemName: audioManager.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .contentTransition(.symbolEffect(.replace))
                            .font(.system(size: 12))
                            .foregroundColor(audioManager.isMuted ? .black : .white)
                            .frame(width: 28, height: 28)
                            .background(
                                Circle().fill(audioManager.isMuted ? Color.white : Color.white.opacity(0.15)))
                    }
                    .buttonStyle(PlainButtonStyle())
                    .help(audioManager.isMuted ? "Unmute" : "Mute")
                }

                VolumeSlider(
                    value: audioManager.isMuted ? 0 : volume,
                    isEnabled: audioManager.canSetVolume,
                    onChange: audioManager.setVolume)

                Text("\(Int((volume * 100).rounded()))%")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(.gray)
                    .frame(width: 36, alignment: .trailing)
            }
        } else {
            Text("This output device has no volume control")
                .font(.subheadline)
                .foregroundColor(.gray)
        }
    }

    private func deviceSection(
        title: String, devices: [AudioDevice], selectedID: AudioObjectID,
        select: @escaping (AudioDevice) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline)
                .foregroundColor(.gray)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(devices) { device in
                    AudioDeviceRow(device: device, isSelected: device.id == selectedID) {
                        select(device)
                    }
                }
            }
        }
    }
}

/// A thick Control Center style slider: the white fill ends in a round knob and the whole track
/// takes clicks and drags.
private struct VolumeSlider: View {
    let value: Float
    let isEnabled: Bool
    let onChange: (Float) -> Void

    private let height: CGFloat = 22

    var body: some View {
        GeometryReader { geometry in
            let travel = max(geometry.size.width - height, 1)
            let fillWidth = height + travel * CGFloat(min(max(value, 0), 1))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.15))
                Capsule()
                    .fill(Color.white)
                    .frame(width: fillWidth)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.35), radius: 2)
                    .frame(width: height, height: height)
                    .offset(x: fillWidth - height)
            }
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        onChange(Float((gesture.location.x - height / 2) / travel))
                    }
            )
        }
        .frame(height: height)
        .opacity(isEnabled ? 1 : 0.4)
        .allowsHitTesting(isEnabled)
        .animation(.smooth(duration: 0.1), value: value)
    }
}

private struct AudioDeviceRow: View {
    let device: AudioDevice
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(isSelected ? Color.blue : Color.white.opacity(0.15))
                        .frame(width: 26, height: 26)
                    Image(systemName: device.symbolName)
                        .font(.system(size: 12))
                        .foregroundColor(.white)
                }

                Text(device.name)
                    .font(.body)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 0)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(isHovering ? 0.1 : 0))
        )
        .padding(.horizontal, -6)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

struct VolumePopup_Previews: PreviewProvider {
    static var previews: some View {
        VolumePopup(showInputDevices: true)
            .previewLayout(.sizeThatFits)
    }
}
