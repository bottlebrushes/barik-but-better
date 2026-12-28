import AppKit
import ScreenCaptureKit
import SwiftUI

/// The icons macOS draws for status items, cut out of MenuBarAgent's menu bar
/// window, so the tray and the bar show the real ones (Malwarebytes' glyph, the
/// battery's charge and state) instead of stand-ins. macOS 27 only, and needs
/// Screen Recording; without either there are no icons and callers draw their
/// stand-ins.
///
/// Every capture shows macOS's screen recording indicator for a few seconds,
/// so this captures only when an item appears, resizes or changes its
/// description (the battery's level, the Wi-Fi's state), at most every
/// `minimumInterval` unless asked to be prompt. Main thread only.
final class StatusItemImages: ObservableObject {
    static let shared = StatusItemImages()

    /// One item's icon, cropped to what is drawn.
    struct Icon {
        let image: NSImage
        /// Drawn in a single color, so it can take the bar's foreground color
        /// like the system tints it; colored icons keep their colors.
        let isTemplate: Bool
    }

    @Published private(set) var icons: [String: Icon] = [:]

    private static let minimumInterval: TimeInterval = 15
    /// Lets the menu bar finish drawing a change before a prompt capture.
    private static let settleTime: TimeInterval = 0.4
    /// Status item icons are drawn in the middle 22 pt of the menu bar.
    private static let iconHeight: CGFloat = 22

    private var signature: [String] = []
    private var lastCapture = Date.distantPast
    private var scheduled: (work: DispatchWorkItem, date: Date)?
    private var isCapturing = false
    private var requestedAccess = false

    func icon(forSystemExtra name: String) -> Icon? {
        icons["com.apple.menuextra.\(name)"]
    }

    /// Captures again if `items` changed since the last capture; `promptly`
    /// without waiting out `minimumInterval`.
    func update(_ items: [StatusItem], promptly: Bool = false) {
        guard let windowID = items.lazy.compactMap(\.windowID).first else { return }
        guard CGPreflightScreenCaptureAccess() else {
            if !requestedAccess {
                requestedAccess = true
                CGRequestScreenCaptureAccess()
            }
            return
        }
        // Not where the items are, nor their order: the recording indicator
        // each capture shows moves the clock and reshuffles the items stacked
        // behind the chevron, which would set off the next capture, forever.
        let signature = items.map {
            "\($0.id)|\($0.detail)|\($0.frame.width)|\(Self.isDrawn($0, among: items))"
        }.sorted()
        // A prompt update also hurries along a capture already waiting.
        guard signature != self.signature || (promptly && scheduled != nil) else { return }
        self.signature = signature

        let now = Date()
        var date =
            promptly
            ? now.addingTimeInterval(Self.settleTime)
            : max(now, lastCapture.addingTimeInterval(Self.minimumInterval))
        if let scheduled {
            scheduled.work.cancel()
            date = min(date, scheduled.date)
        }
        let work = DispatchWorkItem { [weak self] in
            self?.scheduled = nil
            self?.capture(items, windowID: windowID)
        }
        scheduled = (work, date)
        DispatchQueue.main.asyncAfter(
            deadline: .now() + max(0, date.timeIntervalSince(now)), execute: work)
    }

    private func capture(_ items: [StatusItem], windowID: CGWindowID) {
        guard !isCapturing else {
            // Wait for the capture under way rather than run two at once.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.capture(items, windowID: windowID)
            }
            return
        }
        isCapturing = true
        lastCapture = Date()
        let scale = NSScreen.screens.first?.backingScaleFactor ?? 2
        Task.detached(priority: .utility) { [weak self] in
            let icons = await Self.icons(for: items, windowID: windowID, scale: scale)
            await MainActor.run {
                guard let self else { return }
                self.isCapturing = false
                if let icons {
                    self.icons = icons
                } else {
                    // Try again with the next read.
                    self.signature = []
                }
            }
        }
    }

    private static func icons(for items: [StatusItem], windowID: CGWindowID, scale: CGFloat) async
        -> [String: Icon]?
    {
        guard
            let content = try? await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: false),
            let window = content.windows.first(where: { $0.windowID == windowID })
        else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width * scale)
        configuration.height = Int(window.frame.height * scale)
        configuration.showsCursor = false
        guard
            let image = try? await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: window),
                configuration: configuration)
        else { return nil }

        var icons: [String: Icon] = [:]
        for item in items where isDrawn(item, among: items) {
            let rect = CGRect(
                x: (item.frame.minX - window.frame.minX) * scale,
                y: (window.frame.height - iconHeight) / 2 * scale,
                width: item.frame.width * scale,
                height: iconHeight * scale
            ).integral
            if let cropped = image.cropping(to: rect), let icon = icon(from: cropped, scale: scale) {
                icons[item.id] = icon
            }
        }
        return icons
    }

    /// Items the menu bar has no room for are stacked on top of each other
    /// behind its overflow chevron and not drawn.
    private static func isDrawn(_ item: StatusItem, among items: [StatusItem]) -> Bool {
        item.frame.width > 0
            && !items.contains { other in
                other.id != item.id && other.frame.intersection(item.frame).width > 1
            }
    }

    /// Trims the transparent columns around the icon and checks whether it is
    /// drawn in one color.
    private static func icon(from image: CGImage, scale: CGFloat) -> Icon? {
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
        var maxX = -1
        var isTemplate = true
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let alpha = pixels[i + 3]
                guard alpha > 24 else { continue }
                minX = min(minX, x)
                maxX = max(maxX, x)
                let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
                if max(abs(r - g), abs(g - b), abs(r - b)) > 24 { isTemplate = false }
            }
        }
        guard maxX >= minX,
            let trimmed = image.cropping(
                to: CGRect(x: minX, y: 0, width: maxX - minX + 1, height: height))
        else { return nil }
        let nsImage = NSImage(
            cgImage: trimmed,
            size: NSSize(width: CGFloat(trimmed.width) / scale, height: CGFloat(height) / scale))
        nsImage.isTemplate = isTemplate
        return Icon(image: nsImage, isTemplate: isTemplate)
    }
}

/// A status item's real icon at the size the menu bar draws it.
struct StatusItemIconImage: View {
    let icon: StatusItemImages.Icon

    var body: some View {
        Image(nsImage: icon.image)
            .renderingMode(icon.isTemplate ? .template : .original)
            .frame(width: icon.image.size.width, height: icon.image.size.height)
    }
}

/// macOS's own icon for one of its menu bar extras ("wifi", "battery"), or
/// `fallback` until there is one.
struct SystemMenuBarIcon<Fallback: View>: View {
    let extra: String
    @ViewBuilder let fallback: () -> Fallback

    @ObservedObject private var images = StatusItemImages.shared

    var body: some View {
        Group {
            if let icon = images.icon(forSystemExtra: extra) {
                StatusItemIconImage(icon: icon)
            } else {
                fallback()
            }
        }
        // The icons come from the status items, read once something asks.
        .onAppear { StatusItemsManager.shared.start() }
    }
}
