import AppKit
import SwiftUI

/// macOS's Control Center icon; clicking it opens Control Center itself under
/// the bar. Stands in for the Control Center item in the system menu bar, which
/// the status items tray then leaves out.
///
/// The system draws its indicators (the location arrow) to the right of the
/// toggles; here they sit small on the toggles' top right corner instead, and
/// while a Focus such as Do Not Disturb is on, a moon sits on the bottom
/// right one.
struct ControlCenterWidget: View {
    @ObservedObject private var focus = FocusModeState.shared
    @ObservedObject private var images = StatusItemImages.shared
    @State private var rect: CGRect = .zero

    private static let moonColor = Color(red: 114 / 255, green: 126 / 255, blue: 246 / 255)
    /// How far a badge's center sits in from the toggles' corner.
    private static let badgeInset: CGFloat = 1.5
    private static let badgeSize: CGFloat = 7.5
    /// The gap cut around a badge so it reads over the toggles.
    private static let badgeCutout: CGFloat = 10.5

    private enum Corner {
        case topTrailing, bottomTrailing

        var alignment: Alignment { self == .topTrailing ? .topTrailing : .bottomTrailing }
    }

    var body: some View {
        let parts = images.icon(forSystemExtra: "controlcenter").map(ControlCenterIcon.parts)
        let showsMoon = focus.isActive
        let indicators = parts?.indicators
        toggles(parts)
            .mask {
                Rectangle()
                    .overlay(alignment: Corner.topTrailing.alignment) {
                        if indicators != nil { cutout(at: .topTrailing) }
                    }
                    .overlay(alignment: Corner.bottomTrailing.alignment) {
                        if showsMoon { cutout(at: .bottomTrailing) }
                    }
                    .compositingGroup()
            }
            .overlay(alignment: Corner.topTrailing.alignment) {
                if let indicators {
                    badge(at: .topTrailing) {
                        Image(nsImage: indicators.image)
                            .renderingMode(indicators.isTemplate ? .template : .original)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(height: Self.badgeSize)
                    }
                }
            }
            .overlay(alignment: Corner.bottomTrailing.alignment) {
                if showsMoon {
                    badge(at: .bottomTrailing) {
                        Image(systemName: "moon.fill")
                            .font(.system(size: Self.badgeSize, weight: .bold))
                            .foregroundStyle(Self.moonColor)
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: showsMoon)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect = $0 }
            .padding(.horizontal, 2)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .font(.system(size: 15))
            .experimentalConfiguration(cornerRadius: 15)
            .background(.black.opacity(0.001))
            .onTapGesture {
                SystemMenuExtras.open([.controlCenter], under: rect) {}
            }
            .onAppear {
                StatusItemsManager.shared.start()
                focus.start()
            }
    }

    @ViewBuilder
    private func toggles(_ parts: ControlCenterIcon.Parts?) -> some View {
        if let parts {
            Image(nsImage: parts.toggles.image)
                .renderingMode(parts.toggles.isTemplate ? .template : .original)
        } else {
            // Until the system's icon is captured, or without Screen
            // Recording: the symbol at the size the widget always drew it.
            Image(systemName: "switch.2")
        }
    }

    private func cutout(at corner: Corner) -> some View {
        badge(at: corner) { Circle().frame(width: Self.badgeCutout, height: Self.badgeCutout) }
            .blendMode(.destinationOut)
    }

    /// `content` centered just inside one of the toggles' right corners, in
    /// an overlay aligned to that corner.
    private func badge<Content: View>(at corner: Corner, @ViewBuilder _ content: () -> Content)
        -> some View
    {
        let outward = Self.badgeCutout / 2 - Self.badgeInset
        return content()
            .frame(width: Self.badgeCutout, height: Self.badgeCutout)
            .offset(x: outward, y: corner == .topTrailing ? -outward : outward)
    }
}

/// The system's Control Center icon cut in two: the toggles, and whatever it
/// draws to their right (the location arrow), each trimmed to what is drawn.
enum ControlCenterIcon {
    struct Parts {
        let toggles: StatusItemImages.Icon
        let indicators: StatusItemImages.Icon?
    }

    private static var cache: (image: NSImage, parts: Parts)?

    /// Main thread only.
    static func parts(of icon: StatusItemImages.Icon) -> Parts {
        if let cache, cache.image === icon.image { return cache.parts }
        let parts = split(icon)
        cache = (icon.image, parts)
        return parts
    }

    /// The toggles are 13.5 pt wide; anything past a gap after them is an
    /// indicator.
    private static func split(_ icon: StatusItemImages.Icon) -> Parts {
        let size = icon.image.size
        guard let image = icon.image.cgImage(forProposedRect: nil, context: nil, hints: nil),
            size.width > 0
        else { return Parts(toggles: icon, indicators: nil) }
        let scale = CGFloat(image.width) / size.width
        let togglesWidth = min(image.width, Int((13.5 * scale).rounded()))
        let toggles = image.cropping(to: CGRect(x: 0, y: 0, width: togglesWidth, height: image.height))
            .flatMap { trimmed($0) }
        let rest = image.width - togglesWidth
        let indicators =
            rest > Int(scale)
            ? image.cropping(
                to: CGRect(x: togglesWidth, y: 0, width: rest, height: image.height)
            ).flatMap { trimmed($0) } : nil
        func make(_ cropped: CGImage) -> StatusItemImages.Icon {
            StatusItemImages.Icon(
                image: NSImage(
                    cgImage: cropped,
                    size: NSSize(
                        width: CGFloat(cropped.width) / scale,
                        height: CGFloat(cropped.height) / scale)),
                isTemplate: icon.isTemplate)
        }
        return Parts(
            toggles: toggles.map(make) ?? icon,
            indicators: indicators.map(make))
    }

    /// `image` cropped to its drawn pixels, nil when nothing is drawn.
    private static func trimmed(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard
            let context = CGContext(
                data: &pixels, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        for y in 0..<height {
            for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 20 {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= minX else { return nil }
        // The buffer's rows run top to bottom, as cropping counts them.
        return image.cropping(
            to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
    }
}

/// Whether a Focus, such as Do Not Disturb, is on.
///
/// The Focus state is only served to Apple's own processes, so it is followed
/// in the system log instead: `donotdisturbd` logs the active mode it
/// delivers to its subscribers each time it changes, `(null)` when none is.
/// A `log stream` filtered to those lines runs while the widget is shown;
/// at start, the latest such line in the last hour, day or week gives the
/// current state. Main thread only.
final class FocusModeState: ObservableObject {
    static let shared = FocusModeState()

    @Published private(set) var isActive = false

    private static let logPath = "/usr/bin/log"
    private static let predicate =
        #"process == "donotdisturbd" AND eventMessage BEGINSWITH "Delivering active mode update""#
    private static let marker = "activeModeIdentifier="

    private var started = false
    /// Set once the stream has reported, after which the look back is stale.
    private var hasStreamed = false
    private let lock = NSLock()
    private var stream: Process?

    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.lock.withLock { self?.stream }?.terminate()
        }
        let thread = Thread { [weak self] in self?.follow() }
        thread.name = "focus-state"
        thread.qualityOfService = .utility
        thread.start()
        DispatchQueue.global(qos: .utility).async { [weak self] in self?.lookBack() }
    }

    /// Keeps `log stream` running, restarting it should it exit.
    private func follow() {
        // A Barik that was killed rather than quit leaves its stream running,
        // under launchd, until the stream next writes.
        _ = SubprocessRunner.run(
            "/usr/bin/pkill",
            arguments: ["-P", "1", "-f", "^\(Self.logPath) stream --style compact --predicate process == \"donotdisturbd\""])
        while true {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: Self.logPath)
            process.arguments = ["stream", "--style", "compact", "--predicate", Self.predicate]
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let output = Pipe()
            process.standardOutput = output
            guard (try? process.run()) != nil else { return }
            lock.withLock { stream = process }

            let reader = output.fileHandleForReading
            var buffer = Data()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                    let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                    buffer.removeSubrange(buffer.startIndex...newline)
                    if let active = Self.isActive(in: line) { publish(active, fromStream: true) }
                }
            }
            process.waitUntilExit()
            sleep(5)
        }
    }

    private func lookBack() {
        for window in ["1h", "1d", "7d"] {
            guard
                let result = SubprocessRunner.run(
                    Self.logPath,
                    arguments: ["show", "--last", window, "--style", "compact", "--predicate", Self.predicate],
                    timeout: 60),
                result.succeeded
            else { return }
            let lines = String(decoding: result.standardOutput, as: UTF8.self)
                .split(whereSeparator: \.isNewline)
            if let active = lines.lazy.reversed().compactMap({ Self.isActive(in: String($0)) }).first {
                publish(active, fromStream: false)
                return
            }
        }
    }

    private func publish(_ active: Bool, fromStream: Bool) {
        DispatchQueue.main.async { [self] in
            if fromStream {
                hasStreamed = true
            } else if hasStreamed {
                return
            }
            if isActive != active { isActive = active }
        }
    }

    /// The state a log line reports, if it is one of those lines.
    private static func isActive(in line: String) -> Bool? {
        guard let range = line.range(of: marker) else { return nil }
        return !line[range.upperBound...].hasPrefix("(null)")
    }
}
