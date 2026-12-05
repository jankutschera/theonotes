// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import AppKit
import Carbon.HIToolbox

enum GlobalHotKeyError: Error { case taken }

@MainActor
protocol HotKeyRegistering: AnyObject {
    func register(_ combo: KeyCombo, handler: @escaping @MainActor () -> Void) throws
    func unregister()
}

/// One Carbon hot key on the application event target. Needs no Accessibility or Input Monitoring permission.
@MainActor
final class GlobalHotKey: HotKeyRegistering {
    nonisolated(unsafe) private var hotKeyRef: EventHotKeyRef?
    nonisolated(unsafe) private var handlerRef: EventHandlerRef?
    private var handler: (@MainActor () -> Void)?
    /// Tells this key's presses from another instance's: every handler sees every hot key of the app.
    nonisolated private let id: UInt32

    init(id: UInt32 = 1) { self.id = id }

    func register(_ combo: KeyCombo, handler: @escaping @MainActor () -> Void) throws {
        unregister()
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var installed: EventHandlerRef?
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let userData else { return OSStatus(eventNotHandledErr) }
                let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
                var pressed = EventHotKeyID()
                let read = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &pressed)
                guard read == noErr, pressed.id == hotKey.id else { return OSStatus(eventNotHandledErr) }
                Task { @MainActor in hotKey.handler?() }
                return noErr
            },
            1, &spec, Unmanaged.passUnretained(self).toOpaque(), &installed)
        guard installStatus == noErr else { throw GlobalHotKeyError.taken }

        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x544E_4348), id: id)  // 'TNCH'
        let status = RegisterEventHotKey(
            combo.keyCode, Self.carbonModifiers(combo.flags), hotKeyID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr else {
            if let installed { RemoveEventHandler(installed) }
            throw GlobalHotKeyError.taken
        }
        handlerRef = installed
        hotKeyRef = ref
        self.handler = handler
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
        hotKeyRef = nil
        handlerRef = nil
        handler = nil
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }
}

/// Keeps one slot's registration in step with `CaptureSettings`.
@MainActor
final class CaptureHotKeyController {
    static let takenMessage = "This shortcut is used by another app."

    private let slot: HotKeySlot
    private let settings: CaptureSettings
    private let registrar: HotKeyRegistering
    private let onPress: @MainActor () -> Void
    private(set) var lastError: String?

    init(slot: HotKeySlot = .capture, settings: CaptureSettings, registrar: HotKeyRegistering, onPress: @escaping @MainActor () -> Void) {
        self.slot = slot
        self.settings = settings
        self.registrar = registrar
        self.onPress = onPress
    }

    /// The other slot's name when it is on and already holds `combo`.
    private func conflict(_ combo: KeyCombo) -> String? {
        let other = slot.other
        guard settings.isEnabled(other), settings.combo(other) == combo else { return nil }
        return "\(other.title) already uses this shortcut."
    }

    /// Registers the current combo when the shortcut is enabled, else unregisters. When both slots
    /// hold one combo, Capture Thought keeps it.
    func apply() {
        guard settings.isEnabled(slot) else {
            registrar.unregister()
            lastError = nil
            return
        }
        if slot == .openApp, let message = conflict(settings.combo(slot)) {
            registrar.unregister()
            lastError = message
            return
        }
        do {
            try registrar.register(settings.combo(slot), handler: onPress)
            lastError = nil
        } catch {
            lastError = Self.takenMessage
        }
    }

    /// Switches to `combo`; on failure the previous combo stays registered and in settings.
    @discardableResult
    func change(to combo: KeyCombo) -> Bool {
        if let message = conflict(combo) {
            lastError = message
            return false
        }
        guard settings.isEnabled(slot) else {
            settings.setCombo(combo, slot)
            lastError = nil
            return true
        }
        let previous = settings.combo(slot)
        do {
            try registrar.register(combo, handler: onPress)
            settings.setCombo(combo, slot)
            lastError = nil
            return true
        } catch {
            try? registrar.register(previous, handler: onPress)
            lastError = Self.takenMessage
            return false
        }
    }
}
