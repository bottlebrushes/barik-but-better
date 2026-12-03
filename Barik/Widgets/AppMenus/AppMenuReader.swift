import AppKit
import ApplicationServices

/// One top-level menu of an application's menu bar, such as File or Edit.
struct AppMenuTitle: Identifiable, Equatable {
    let id: String
    let title: String
    /// The live menu bar item, pressed or read when the menu is opened.
    let element: AXUIElement

    static func == (lhs: AppMenuTitle, rhs: AppMenuTitle) -> Bool {
        lhs.id == rhs.id && CFEqual(lhs.element, rhs.element)
    }
}

/// One entry inside a menu, or a separator.
struct AppMenuEntry {
    let title: String
    let element: AXUIElement
    let isSeparator: Bool
    let isEnabled: Bool
    let state: NSControl.StateValue
    let hasSubmenu: Bool
    let keyEquivalent: String
    let modifiers: NSEvent.ModifierFlags
    /// Whether this is the Option-key variant of the entry above it, which
    /// macOS shows in its place only while Option is held.
    let isAlternate: Bool
}

/// An application's menu bar as read through Accessibility.
struct AppMenuBar {
    let element: AXUIElement
    let apple: AppMenuTitle?
    /// The application's own menus, its name menu first.
    let menus: [AppMenuTitle]
}

enum AppMenuReader {
    /// The Apple menu and the application's own menus, read in one pass.
    ///
    /// Only the titles are read here, which is cheap enough to run on every
    /// application switch. What is inside each menu is read when it opens.
    static func menuBar(of pid: pid_t) -> AppMenuBar? {
        let application = AXUIElement.application(pid)
        guard let bar = application.element(kAXMenuBarAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(bar, AXUIElement.messagingTimeout)
        let items = bar.children
        let apple = items.first.map { AppMenuTitle(id: "apple", title: "Apple", element: $0) }
        let menus = items.dropFirst().enumerated().compactMap { index, item -> AppMenuTitle? in
            guard let title = item.string(kAXTitleAttribute), !title.isEmpty else { return nil }
            return AppMenuTitle(id: "\(index)-\(title)", title: title, element: item)
        }
        return AppMenuBar(element: bar, apple: apple, menus: menus)
    }

    private static let entryAttributes = [
        kAXTitleAttribute,
        kAXEnabledAttribute,
        kAXMenuItemMarkCharAttribute,
        kAXMenuItemCmdCharAttribute,
        kAXMenuItemCmdGlyphAttribute,
        kAXMenuItemCmdModifiersAttribute,
        kAXChildrenAttribute,
    ]

    /// The entries of the menu under a menu bar item or a submenu item.
    ///
    /// A menu item holds a single child, its menu, whose children are the
    /// entries. Each entry is read in one round trip.
    static func entries(under item: AXUIElement) -> [AppMenuEntry] {
        AXUIElementSetMessagingTimeout(item, AXUIElement.messagingTimeout)
        guard let menu = item.children.first else { return [] }
        AXUIElementSetMessagingTimeout(menu, AXUIElement.messagingTimeout)

        var entries: [AppMenuEntry] = []
        var previous: (character: String, modifiers: Int)?

        for element in menu.children {
            AXUIElementSetMessagingTimeout(element, AXUIElement.messagingTimeout)
            let values = element.values(entryAttributes)
            let title = values[0] as? String ?? ""

            // Separators carry no title, which is the only thing telling them
            // apart through the Accessibility API.
            guard !title.isEmpty else {
                previous = nil
                entries.append(
                    AppMenuEntry(
                        title: "", element: element, isSeparator: true, isEnabled: false,
                        state: .off, hasSubmenu: false, keyEquivalent: "", modifiers: [],
                        isAlternate: false))
                continue
            }

            let mark = values[2] as? String ?? ""
            let character = values[3] as? String ?? ""
            let glyph = values[4] as? Int ?? 0
            let rawModifiers = values[5] as? Int ?? 0
            let submenu = AXUIElement.elements(in: values[6]).first

            // Accessibility publishes no alternate flag. An alternate carries
            // the Option bit and shares its key with the entry just above it,
            // which is the arrangement `NSMenuItem.isAlternate` describes.
            let isAlternate =
                previous.map {
                    $0.character == character
                        && rawModifiers & Modifier.option != 0
                        && $0.modifiers & Modifier.option == 0
                } ?? false
            previous = (character, rawModifiers)

            let key = keyEquivalent(character: character, glyph: glyph)
            entries.append(
                AppMenuEntry(
                    title: title,
                    element: element,
                    isSeparator: false,
                    isEnabled: values[1] as? Bool ?? true,
                    state: state(forMark: mark),
                    hasSubmenu: submenu.map { $0.childCount > 0 } ?? false,
                    keyEquivalent: key,
                    modifiers: modifiers(for: key, raw: rawModifiers, isAlternate: isAlternate),
                    isAlternate: isAlternate))
        }
        return entries
    }

    /// An entry without a shortcut shows no modifiers, except an alternate:
    /// `NSMenuItem` tells an alternate apart from the entry above by the
    /// modifier mask alone, and Option is the key that reveals it.
    private static func modifiers(for key: String, raw: Int, isAlternate: Bool)
        -> NSEvent.ModifierFlags
    {
        guard key.isEmpty else { return modifierFlags(raw) }
        return isAlternate ? .option : []
    }

    private static func state(forMark mark: String) -> NSControl.StateValue {
        switch mark {
        case "": .off
        case "-", "–", "—": .mixed
        default: .on
        }
    }

    /// Bit layout of `AXMenuItemCmdModifiers`. Command is implied unless the
    /// no-Command bit is set.
    private enum Modifier {
        static let shift = 1
        static let option = 2
        static let control = 4
        static let noCommand = 8
        static let function = 16
    }

    private static func modifierFlags(_ raw: Int) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if raw & Modifier.noCommand == 0 { flags.insert(.command) }
        if raw & Modifier.shift != 0 { flags.insert(.shift) }
        if raw & Modifier.option != 0 { flags.insert(.option) }
        if raw & Modifier.control != 0 { flags.insert(.control) }
        if raw & Modifier.function != 0 { flags.insert(.function) }
        return flags
    }

    /// The key equivalent to display. A shortcut on a named key, such as
    /// Delete or an arrow, has no character and is published as a Carbon menu
    /// glyph instead.
    private static func keyEquivalent(character: String, glyph: Int) -> String {
        if !character.isEmpty {
            // Uppercase would add an implied Shift; Shift is its own bit.
            return character.count == 1 && character.first!.isLetter
                ? character.lowercased() : character
        }
        if let key = glyphKeys[glyph] { return key }
        if (0x6F...0x7A).contains(glyph) {
            return functionKey(glyph - 0x6F + 1)
        }
        if (0x87...0x89).contains(glyph) {
            return functionKey(glyph - 0x87 + 13)
        }
        if (0x8F...0x92).contains(glyph) {
            return functionKey(glyph - 0x8F + 16)
        }
        return ""
    }

    private static func functionKey(_ number: Int) -> String {
        String(UnicodeScalar(UInt16(NSF1FunctionKey + number - 1))!)
    }

    private static func key(_ value: Int) -> String {
        String(UnicodeScalar(UInt16(value))!)
    }

    private static let glyphKeys: [Int: String] = [
        0x02: "\t",
        0x04: key(NSEnterCharacter),
        0x09: " ",
        0x0A: key(NSDeleteFunctionKey),
        0x0B: "\r",
        0x17: key(NSBackspaceCharacter),
        0x1B: "\u{1B}",
        0x1C: key(NSClearLineFunctionKey),
        0x62: key(NSPageUpFunctionKey),
        0x64: key(NSLeftArrowFunctionKey),
        0x65: key(NSRightArrowFunctionKey),
        0x66: key(NSHomeFunctionKey),
        0x68: key(NSUpArrowFunctionKey),
        0x69: key(NSEndFunctionKey),
        0x6A: key(NSDownArrowFunctionKey),
        0x6B: key(NSPageDownFunctionKey),
    ]

    /// How long to wait for the target application to come back to the front
    /// before pressing anyway.
    private static let reactivationTimeout: TimeInterval = 0.3

    /// Presses the real menu item, so the application does exactly what its
    /// own menu bar would have done.
    ///
    /// Actions that open a window or a sheet need their application to be
    /// active when they run, so it is reactivated first if anything took the
    /// front in the meantime. The press itself runs off the main thread: a
    /// press that opens a modal panel does not return until the panel does.
    static func press(_ element: AXUIElement, then completion: @escaping () -> Void) {
        let perform = {
            DispatchQueue.global(qos: .userInitiated).async {
                element.perform(kAXPressAction)
                DispatchQueue.main.async(execute: completion)
            }
        }

        guard let pid = element.pid,
            let application = NSRunningApplication(processIdentifier: pid),
            !application.isActive
        else {
            perform()
            return
        }

        let center = NSWorkspace.shared.notificationCenter
        var observer: NSObjectProtocol?
        var finished = false
        let finish = {
            guard !finished else { return }
            finished = true
            if let observer { center.removeObserver(observer) }
            perform()
        }
        observer = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { notification in
            let activated =
                notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard activated?.processIdentifier == pid else { return }
            finish()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + reactivationTimeout, execute: finish)
        application.activate()
    }
}
