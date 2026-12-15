import Foundation
import Carbon.HIToolbox
import os.log

/// System-wide / app-wide Carbon hotkey controller for mid-call Voice FX switching (#14).
///
/// Uses `RegisterEventHotKey` / `UnregisterEventHotKey` (`Carbon.HIToolbox`), which works
/// across active apps on macOS without requiring Accessibility / Input Monitoring prompts.
@MainActor
public final class VoiceFXHotkeyManager {

    public enum Action: Equatable, Sendable {
        case toggleVoiceFX
        case triggerVoiceCheck
        /// 0-based preset slot index (`0...4` corresponding to `⌃⌥1` … `⌃⌥5`).
        case selectPresetSlot(Int)
    }

    /// Human-readable shortcut legend for UI display.
    public static let shortcutLegend: [(keys: String, label: String)] = [
        (keys: "⌃⌥V", label: "Toggle Voice FX On / Off"),
        (keys: "⌃⌥R", label: "Start / Stop 5s Voice Check Preview"),
        (keys: "⌃⌥1", label: "Clean Broadcast"),
        (keys: "⌃⌥2", label: "Ancient Dragon"),
        (keys: "⌃⌥3", label: "Colossal Titan"),
        (keys: "⌃⌥4", label: "Trailer Baritone"),
        (keys: "⌃⌥5", label: "Sci-Fi Cyborg"),
    ]

    public var onAction: ((Action) -> Void)?
    public private(set) var isRegistered: Bool = false

    nonisolated private static let logger = Logger(subsystem: "com.sonarvoice.app", category: "VoiceFXHotkeys")
    nonisolated private static let hotKeySignature: OSType = 0x5356_4658 // 'SVFX'

    private struct BindingSpec: Sendable {
        let id: UInt32
        let keyCode: UInt32
        let modifiers: UInt32
        let action: Action
    }

    nonisolated private static let bindings: [BindingSpec] = {
        let mods = UInt32(controlKey | optionKey)
        return [
            BindingSpec(id: 1, keyCode: UInt32(kVK_ANSI_V), modifiers: mods, action: .toggleVoiceFX),
            BindingSpec(id: 2, keyCode: UInt32(kVK_ANSI_R), modifiers: mods, action: .triggerVoiceCheck),
            BindingSpec(id: 3, keyCode: UInt32(kVK_ANSI_1), modifiers: mods, action: .selectPresetSlot(0)),
            BindingSpec(id: 4, keyCode: UInt32(kVK_ANSI_2), modifiers: mods, action: .selectPresetSlot(1)),
            BindingSpec(id: 5, keyCode: UInt32(kVK_ANSI_3), modifiers: mods, action: .selectPresetSlot(2)),
            BindingSpec(id: 6, keyCode: UInt32(kVK_ANSI_4), modifiers: mods, action: .selectPresetSlot(3)),
            BindingSpec(id: 7, keyCode: UInt32(kVK_ANSI_5), modifiers: mods, action: .selectPresetSlot(4)),
        ]
    }()

    private var token: CarbonRegistrationToken?

    public init() {}

    /// Registers or unregisters the global Voice FX hotkeys cleanly.
    /// Safe no-op if Carbon event target registration is unavailable (e.g. headless CI).
    public func setEnabled(_ enabled: Bool) {
        if enabled {
            guard !isRegistered else { return }
            let newToken = CarbonRegistrationToken(owner: self)
            if newToken.register(bindings: Self.bindings, signature: Self.hotKeySignature) {
                token = newToken
                isRegistered = true
            } else {
                newToken.unregister()
                token = nil
                isRegistered = false
            }
        } else {
            token?.unregister()
            token = nil
            isRegistered = false
        }
    }

    nonisolated static func action(forHotKeyID id: UInt32) -> Action? {
        bindings.first { $0.id == id }?.action
    }

    private func deliver(_ action: Action) {
        onAction?(action)
    }

    // MARK: - Non-isolated RAII Carbon Registration Wrapper

    /// Holds Carbon `EventHandlerRef` and `EventHotKeyRef` handles so `deinit` can clean
    /// them up safely without violating `@MainActor` isolation on `VoiceFXHotkeyManager`.
    private final class CarbonRegistrationToken {
        weak var owner: VoiceFXHotkeyManager?
        private var eventHandlerRef: EventHandlerRef?
        private var hotKeyRefs: [EventHotKeyRef] = []
        private var signature: OSType = 0

        init(owner: VoiceFXHotkeyManager) {
            self.owner = owner
        }

        deinit {
            unregister()
        }

        func register(bindings: [BindingSpec], signature: OSType) -> Bool {
            unregister()
            self.signature = signature

            guard let target = GetApplicationEventTarget() else {
                VoiceFXHotkeyManager.logger.warning("Carbon GetApplicationEventTarget unavailable; hotkeys disabled")
                return false
            }

            var eventSpec = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )
            var installedHandler: EventHandlerRef?
            let handlerStatus = InstallEventHandler(
                target,
                Self.eventCallback,
                1,
                &eventSpec,
                Unmanaged.passUnretained(self).toOpaque(),
                &installedHandler
            )
            guard handlerStatus == noErr, let installedHandler else {
                VoiceFXHotkeyManager.logger.warning(
                    "Carbon InstallEventHandler failed (OSStatus: \(handlerStatus)); hotkeys disabled"
                )
                return false
            }
            self.eventHandlerRef = installedHandler

            var registeredRefs: [EventHotKeyRef] = []
            for spec in bindings {
                let hotKeyID = EventHotKeyID(signature: signature, id: spec.id)
                var hotKeyRef: EventHotKeyRef?
                let regStatus = RegisterEventHotKey(
                    spec.keyCode,
                    spec.modifiers,
                    hotKeyID,
                    target,
                    0,
                    &hotKeyRef
                )
                if regStatus == noErr, let hotKeyRef {
                    registeredRefs.append(hotKeyRef)
                } else {
                    VoiceFXHotkeyManager.logger.warning(
                        "Could not register VoiceFX hotkey id \(spec.id) (OSStatus: \(regStatus))"
                    )
                }
            }

            guard !registeredRefs.isEmpty else {
                unregister()
                return false
            }
            self.hotKeyRefs = registeredRefs
            return true
        }

        func unregister() {
            for ref in hotKeyRefs {
                _ = UnregisterEventHotKey(ref)
            }
            hotKeyRefs.removeAll()

            if let handler = eventHandlerRef {
                _ = RemoveEventHandler(handler)
                eventHandlerRef = nil
            }
        }

        private static let eventCallback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else {
                return OSStatus(eventNotHandledErr)
            }
            let token = Unmanaged<CarbonRegistrationToken>.fromOpaque(userData).takeUnretainedValue()

            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr,
                  hotKeyID.signature == token.signature,
                  let action = VoiceFXHotkeyManager.action(forHotKeyID: hotKeyID.id) else {
                return OSStatus(eventNotHandledErr)
            }

            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    token.owner?.deliver(action)
                }
            } else {
                let owner = token.owner
                Task { @MainActor in
                    owner?.deliver(action)
                }
            }
            return noErr
        }
    }
}
