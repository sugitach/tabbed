import AppKit
import Carbon
import CoreGraphics

/// Receives registered hotkey actions. A false result means the focused window
/// is ineligible; it does not replay the reserved chord into another app.
@MainActor
protocol KeyboardShortcutMonitorDelegate: AnyObject {
    func keyboardShortcutSelectTab(at index: Int) -> Bool
    func keyboardShortcutCycleTab(forward: Bool) -> Bool
    func keyboardShortcutHoldTabsHidden(_ held: Bool)
    func keyboardShortcutToggleTabsHidden()
}

struct SystemHotKeyChord: Hashable {
    let keyCode: UInt32
    let modifiers: UInt32
}

/// OS registration boundary, replaceable in tests without registering any keys.
@MainActor
protocol SystemHotKeyRegistering: AnyObject {
    func systemShortcuts() -> (OSStatus, Set<SystemHotKeyChord>)
    /// The handler receives the hotkey ID and whether it was pressed or released.
    func installHandler(_ handler: @escaping (UInt32, Bool) -> Void) -> OSStatus
    func register(_ chord: SystemHotKeyChord, id: UInt32) -> OSStatus
    func stop()
}

/// Registers only configured chords with the system. No keyboard event tap,
/// raw key observer, input suppression callback, or synthetic input is used.
/// A modifiers-only hold cannot be registered; `DragMonitor` forwards its
/// passively observed modifier changes for that case.
@MainActor
final class KeyboardShortcutMonitor {
    weak var delegate: KeyboardShortcutMonitorDelegate?
    private(set) var settings: ShortcutSettings
    private(set) var registrationIssues: [String] = [] {
        didSet { onRegistrationIssuesChanged?(registrationIssues) }
    }
    var onRegistrationIssuesChanged: (([String]) -> Void)?

    /// Label of the registered "Hide All Tabbed Tabs" chord, if any.
    private(set) var hideTabsToggleLabel: String?

    private enum Action { case select(Int), cycle(Bool), holdTabsHidden, toggleTabsHidden }
    private let registrar: SystemHotKeyRegistering
    private var actions: [UInt32: Action] = [:]
    private var isStarted = false
    private var isHoldingTabsHidden = false
    private var isTogglePressed = false
    private var modifierReleaseTimer: Timer?
    /// Live modifier state, replaceable in tests.
    var currentModifiers: () -> CGEventFlags = { CGEventSource.flagsState(.combinedSessionState) }
    // Do not reuse IDs on reload: queued events from old registrations are stale.
    private var nextID: UInt32 = 1

    init(settings: ShortcutSettings, registrar: SystemHotKeyRegistering? = nil) {
        self.settings = settings
        self.registrar = registrar ?? CarbonHotKeyRegistrar()
    }

    @discardableResult
    func start() -> Bool {
        guard !isStarted else { return true }
        registrationIssues = []
        guard settings.enabled else { return true }

        let (queryStatus, reserved) = registrar.systemShortcuts()
        guard queryStatus == noErr else {
            registrationIssues = ["Could not check system shortcuts (\(queryStatus)); no shortcuts registered."]
            // Window management can still run without keyboard shortcuts.
            isStarted = true
            return true
        }
        let status = registrar.installHandler { [weak self] id, pressed in
            self?.handle(id: id, pressed: pressed)
        }
        guard status == noErr else {
            registrationIssues = ["Could not install shortcut handler (\(status))."]
            registrar.stop()
            return false
        }
        isStarted = true

        let base = Self.carbonModifiers(settings.modifiers)
        var bindings: [(UInt32, UInt32, String, Action)] = []
        if settings.selectByNumber {
            let codes: [UInt32] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
            for (index, code) in codes.enumerated() {
                bindings.append((code, base, String(index + 1), .select(index)))
            }
        }
        if settings.cycle {
            bindings.append((48, base, "Tab", .cycle(true)))
            if !settings.modifiers.contains(.maskShift) {
                bindings.append((48, base | UInt32(shiftKey), "Tab", .cycle(false)))
            }
        }

        for (chord, action) in [(settings.hideTabsHold, Action.holdTabsHidden),
                                (settings.hideTabsToggle, .toggleTabsHidden)] {
            guard let chord else { continue }
            bindings.append((chord.keyCode, Self.carbonModifiers(chord.modifiers), chord.key, action))
        }

        var issues = settings.invalidChords.map { "\($0): not a valid key combination; not registered." }
        var used: Set<SystemHotKeyChord> = []
        for (code, modifiers, key, action) in bindings {
            let chord = SystemHotKeyChord(keyCode: code, modifiers: modifiers)
            let label = Self.label(modifiers: modifiers, key: key)
            guard !reserved.contains(chord) else {
                issues.append("\(label): conflicts with a system shortcut; not registered.")
                continue
            }
            guard used.insert(chord).inserted else {
                issues.append("\(label): already used by another Tabbed shortcut; not registered.")
                continue
            }
            let id = nextID
            nextID &+= 1
            let result = registrar.register(chord, id: id)
            if result == noErr {
                actions[id] = action
                if case .toggleTabsHidden = action { hideTabsToggleLabel = label }
            } else {
                issues.append("\(label): could not register (\(result)); choose another modifier in Configuration.")
            }
        }
        registrationIssues = issues
        for issue in issues { NSLog("[KeyboardShortcutMonitor] %@", issue) }
        return true
    }

    func stop() {
        actions.removeAll()
        registrar.stop()
        isStarted = false
        hideTabsToggleLabel = nil
        isTogglePressed = false
        // An unregistered hotkey reports no release; do not leave tabs hidden.
        setHoldingTabsHidden(false)
    }

    func apply(settings: ShortcutSettings) {
        stop()
        self.settings = settings
        start()
    }

    /// Hide only for exactly the configured modifiers, so a longer combination
    /// such as another app's shortcut does not keep the tabs hidden.
    func modifiersDidChange(_ flags: CGEventFlags) {
        guard isStarted, settings.enabled, let required = settings.hideTabsHoldModifiers else { return }
        let relevant: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
        setHoldingTabsHidden(flags.intersection(relevant) == required)
        guard isHoldingTabsHidden, modifierReleaseTimer == nil else { return }
        // Secure input or our own active window can swallow the release event.
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseIfModifiersAreUp() }
        }
        modifierReleaseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func releaseIfModifiersAreUp() {
        guard let required = settings.hideTabsHoldModifiers,
              !currentModifiers().isSuperset(of: required) else { return }
        setHoldingTabsHidden(false)
    }

    private func setHoldingTabsHidden(_ held: Bool) {
        guard isHoldingTabsHidden != held else { return }
        isHoldingTabsHidden = held
        if !held {
            modifierReleaseTimer?.invalidate()
            modifierReleaseTimer = nil
        }
        delegate?.keyboardShortcutHoldTabsHidden(held)
    }

    private func handle(id: UInt32, pressed: Bool) {
        guard isStarted, settings.enabled, let action = actions[id], let delegate else { return }
        switch action {
        case .select(let index):
            if pressed { _ = delegate.keyboardShortcutSelectTab(at: index) }
        case .cycle(let forward):
            if pressed { _ = delegate.keyboardShortcutCycleTab(forward: forward) }
        case .holdTabsHidden:
            setHoldingTabsHidden(pressed)
        case .toggleTabsHidden:
            // Key repeat must not flip the menu item again before release.
            let isRepeat = pressed && isTogglePressed
            isTogglePressed = pressed
            if pressed, !isRepeat { delegate.keyboardShortcutToggleTabsHidden() }
        }
    }

    private static func carbonModifiers(_ flags: CGEventFlags) -> UInt32 {
        var result: UInt32 = 0
        for (flag, mask): (CGEventFlags, Int) in [
            (.maskCommand, cmdKey), (.maskControl, controlKey),
            (.maskAlternate, optionKey), (.maskShift, shiftKey),
            (.maskSecondaryFn, kEventKeyModifierFnMask)
        ] where flags.contains(flag) { result |= UInt32(mask) }
        return result
    }

    private static func label(modifiers: UInt32, key: String) -> String {
        var result = ""
        for (mask, symbol): (Int, String) in [
            (controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"),
            (cmdKey, "⌘"), (kEventKeyModifierFnMask, "fn+")
        ] where modifiers & UInt32(mask) != 0 { result += symbol }
        return result + key
    }
}

@MainActor
final class CarbonHotKeyRegistrar: SystemHotKeyRegistering {
    private static let signature: OSType = 0x54616264 // Tabd
    private var handlerRef: EventHandlerRef?
    private var handler: ((UInt32, Bool) -> Void)?
    private var hotKeys: [EventHotKeyRef] = []

    func systemShortcuts() -> (OSStatus, Set<SystemHotKeyChord>) {
        var array: Unmanaged<CFArray>?
        let status = CopySymbolicHotKeys(&array)
        guard status == noErr, let entries = array?.takeRetainedValue() as? [[String: Any]] else {
            return (status == noErr ? OSStatus(paramErr) : status, [])
        }
        let chords = entries.compactMap { entry -> SystemHotKeyChord? in
            guard (entry[kHISymbolicHotKeyEnabled as String] as? NSNumber)?.boolValue == true,
                  let code = entry[kHISymbolicHotKeyCode as String] as? NSNumber,
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? NSNumber else { return nil }
            return SystemHotKeyChord(keyCode: code.uint32Value, modifiers: modifiers.uint32Value)
        }
        return (noErr, Set(chords))
    }

    func installHandler(_ handler: @escaping (UInt32, Bool) -> Void) -> OSStatus {
        self.handler = handler
        let types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        return InstallEventHandler(GetApplicationEventTarget(), Self.callback, types.count, types,
            Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
    }

    func register(_ chord: SystemHotKeyChord, id: UInt32) -> OSStatus {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(chord.keyCode, chord.modifiers,
            EventHotKeyID(signature: Self.signature, id: id), GetApplicationEventTarget(),
            OptionBits(kEventHotKeyExclusive), &ref)
        if status == noErr, let ref { hotKeys.append(ref) }
        return status
    }

    func stop() {
        handler = nil
        for ref in hotKeys {
            let status = UnregisterEventHotKey(ref)
            if status != noErr { NSLog("[KeyboardShortcutMonitor] unregister failed: %d", status) }
        }
        hotKeys.removeAll()
        if let handlerRef { RemoveEventHandler(handlerRef) }
        handlerRef = nil
    }

    private static let callback: EventHandlerUPP = { _, event, context in
        guard let event, let context else { return OSStatus(eventNotHandledErr) }
        var key = EventHotKeyID()
        let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
        guard status == noErr else { return status }
        let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
        return MainActor.assumeIsolated {
            guard key.signature == signature else { return OSStatus(eventNotHandledErr) }
            let registrar = Unmanaged<CarbonHotKeyRegistrar>.fromOpaque(context).takeUnretainedValue()
            registrar.handler?(key.id, pressed)
            return noErr
        }
    }
}
