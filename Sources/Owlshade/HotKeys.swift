import Carbon.HIToolbox

/// Global shortcuts through Carbon, which needs no Accessibility permission.
final class HotKeys {
    private static var actions: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            HotKeys.actions[id.id]?()
            return noErr
        }, 1, &spec, nil, nil)
    }

    /// Runs what the shortcut with this number would, for the UI test.
    static func simulate(_ id: Int) { actions[UInt32(id)]?() }

    func removeAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        Self.actions = [:]
    }

    /// False if another app already owns the combination.
    func add(_ shortcut: Shortcut, register: Bool, _ action: @escaping () -> Void) -> Bool {
        let id = UInt32(Self.actions.count + 1)
        Self.actions[id] = action
        guard register else { return true }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(shortcut.key), UInt32(shortcut.modifiers),
                                         EventHotKeyID(signature: 0x494E4B47, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        refs.append(ref)
        return true
    }
}
