import AppKit
import Carbon.HIToolbox

// The address field from any app (Settings › General, off unless turned on): ⌥Space, wherever you are, brings
// Backlight forward with a new tab's field open, as Spotlight's key does (after Search's Launcher and HotKey). Carbon's
// hot keys are still how macOS gives an app a key of its own that works while another app is in front.
@MainActor
enum HotKey {
    static let key = "hotkey.addressField"
    private static var ref: EventHotKeyRef?
    private static var handler: EventHandlerRef?

    static func apply() {
        if let ref { UnregisterEventHotKey(ref); self.ref = nil }
        guard UserDefaults.standard.bool(forKey: key) else { return }
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { HotKey.pressed() } }
                return noErr
            }, 1, &type, nil, &handler)
        }
        let id = EventHotKeyID(signature: OSType(0x426C_6774), id: 1) // "Blgt"
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &ref)
    }

    /// For an update (Handover): the next core takes the key for itself.
    static func retire() {
        if let ref { UnregisterEventHotKey(ref); self.ref = nil }
        if let handler { RemoveEventHandler(handler); self.handler = nil }
    }

    private static func pressed() {
        Headless.reveal()
        NSApp.activate()
        let window = Windows.front ?? Windows.open(empty: true)
        window.bringToFront()
        window.ask(.newTab(privately: false))
    }
}
