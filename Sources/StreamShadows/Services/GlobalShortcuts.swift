import Carbon.HIToolbox
import AppKit

/// Register only the chosen shortcuts. No keyboard event tap or accessibility permission.
@MainActor
final class GlobalShortcuts {
    static let shared = GlobalShortcuts()
    static let signature: OSType = 0x53534833
    static let bindings: [(Int, String)] = [
        (kVK_ANSI_R, "R · Start or stop recording"), (kVK_ANSI_P, "P · Pause or resume"),
        (kVK_ANSI_S, "S · Save replay"), (kVK_ANSI_M, "M · Mute or unmute microphone"),
        (kVK_ANSI_L, "L · Go live or stop streaming")
    ] + [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
         kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9].enumerated().map { ($1, "\($0 + 1) · Scene \($0 + 1)") }

    private var handler: EventHandlerRef?
    private var registered: [EventHotKeyRef] = []
    private weak var owner: StreamViewModel?

    func configure(_ model: StreamViewModel, enabled: Bool) -> [String] {
        for ref in registered { UnregisterEventHotKey(ref) }
        registered.removeAll()
        owner = enabled ? model : nil
        guard enabled else { return [] }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var code = EventHotKeyID()
                guard let event, GetEventParameter(event, EventParamName(kEventParamDirectObject),
                      EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &code) == noErr,
                      code.signature == 0x53534833 else { return OSStatus(eventNotHandledErr) }
                let id = Int(code.id)
                Task { @MainActor in GlobalShortcuts.shared.handle(id) }
                return noErr
            }, 1, &spec, nil, &handler)
            guard status == noErr else { return ["Shortcut registration failed"] }
        }
        var conflicts: [String] = []
        for (index, shortcut) in Self.bindings.enumerated() {
            var ref: EventHotKeyRef?
            let code = EventHotKeyID(signature: Self.signature, id: UInt32(index))
            let status = RegisterEventHotKey(UInt32(shortcut.0), UInt32(cmdKey | optionKey | shiftKey),
                                            code, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { registered.append(ref) } else { conflicts.append(shortcut.1) }
        }
        return conflicts
    }

    private func handle(_ id: Int) {
        guard let owner, !owner.shuttingDown, NSApp.modalWindow == nil else { return }
        switch id {
        case 0: owner.toggleRecording()
        case 1: owner.togglePauseRecording()
        case 2: owner.saveReplay()
        case 3: owner.micAudioMuted.toggle()
        case 4: owner.toggleStream()
        default: owner.applyScene(at: id - 5)
        }
    }
}
