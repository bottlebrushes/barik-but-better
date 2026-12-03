import ApplicationServices

/// Typed reads of Accessibility attributes.
///
/// Every value comes from another process, so the Core Foundation type is
/// checked before any cast to an `AXUIElement` or `AXValue`: a force cast on
/// whatever a misbehaving application returns would take the bar down.
extension AXUIElement {
    /// How long a read may wait on the other application before giving up.
    /// The default is six seconds, long enough for one hung application to
    /// stall whatever is reading it.
    static let messagingTimeout: Float = 0.5

    static func application(_ pid: pid_t) -> AXUIElement {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        return element
    }

    func value(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success
        else { return nil }
        return value
    }

    func string(_ attribute: String) -> String? {
        value(attribute) as? String
    }

    func bool(_ attribute: String) -> Bool? {
        value(attribute) as? Bool
    }

    func element(_ attribute: String) -> AXUIElement? {
        guard let value = value(attribute),
            CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }

    func elements(_ attribute: String) -> [AXUIElement] {
        Self.elements(in: value(attribute))
    }

    var children: [AXUIElement] { elements(kAXChildrenAttribute) }

    /// Number of children, without copying them across processes.
    var childCount: Int {
        var count: CFIndex = 0
        guard
            AXUIElementGetAttributeValueCount(self, kAXChildrenAttribute as CFString, &count)
                == .success
        else { return 0 }
        return count
    }

    var frame: CGRect? {
        guard let value = value("AXFrame"),
            CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &rect) else { return nil }
        return rect
    }

    var pid: pid_t? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(self, &pid) == .success else { return nil }
        return pid
    }

    var actionNames: [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(self, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    /// Reads several attributes in one round trip. Missing attributes come
    /// back as nil rather than failing the whole read.
    func values(_ attributes: [String]) -> [CFTypeRef?] {
        var values: CFArray?
        guard
            AXUIElementCopyMultipleAttributeValues(
                self, attributes as CFArray, AXCopyMultipleAttributeOptions(), &values)
                == .success,
            let values, CFArrayGetCount(values) == attributes.count
        else { return Array(repeating: nil, count: attributes.count) }

        return (0..<attributes.count).map { index in
            let value = unsafeBitCast(
                CFArrayGetValueAtIndex(values, index), to: CFTypeRef.self)
            // A missing attribute is reported in place, as an AXValue
            // wrapping the error.
            if CFGetTypeID(value) == AXValueGetTypeID(),
                AXValueGetType(value as! AXValue) == .axError
            {
                return nil
            }
            return value
        }
    }

    /// The elements in an array value, skipping anything that is not one.
    static func elements(in value: CFTypeRef?) -> [AXUIElement] {
        guard let value, CFGetTypeID(value) == CFArrayGetTypeID() else { return [] }
        let array = value as! CFArray
        return (0..<CFArrayGetCount(array)).compactMap { index in
            let item = unsafeBitCast(
                CFArrayGetValueAtIndex(array, index), to: CFTypeRef.self)
            guard CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
            return (item as! AXUIElement)
        }
    }

    @discardableResult
    func perform(_ action: String) -> AXError {
        AXUIElementPerformAction(self, action as CFString)
    }
}
