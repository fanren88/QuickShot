import Carbon.HIToolbox
import Foundation

/// 全局快捷键（Carbon RegisterEventHotKey）——支持按 Action 注销/重注册
final class HotkeyCenter {
    static let shared = HotkeyCenter()

    private var handlers: [UInt32: () -> Void] = [:]
    /// 注册 ID → Carbon 热键引用（注销用）
    private var refs: [UInt32: EventHotKeyRef?] = [:]
    /// Action → 注册 ID（重注册用）
    private var actionIDs: [String: UInt32] = [:]
    private var nextID: UInt32 = 1
    private var installed = false

    private let signature: OSType = 0x5153_4853 // 'QSHS'

    /// 注册全局快捷键。同一 action 会先注销旧键。
    @discardableResult
    func register(keyCode: Int, modifiers: UInt32, action: String,
                  handler: @escaping () -> Void) -> Bool {
        installIfNeeded()
        unregister(action: action)
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: signature, id: id)
        let status = RegisterEventHotKey(UInt32(keyCode), modifiers, hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr else { return false }
        handlers[id] = handler
        refs[id] = ref
        actionIDs[action] = id
        return true
    }

    func isRegistered(_ action: String) -> Bool {
        actionIDs[action] != nil
    }

    /// 注销某 Action 的快捷键
    func unregister(action: String) {
        guard let id = actionIDs.removeValue(forKey: action) else { return }
        handlers.removeValue(forKey: id)
        if let ref = refs.removeValue(forKey: id), let ref {
            UnregisterEventHotKey(ref)
        }
    }

    func unregisterAll() {
        for action in Array(actionIDs.keys) {
            unregister(action: action)
        }
    }

    private func dispatch(_ id: UInt32) {
        handlers[id]?()
    }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, eventRef, userData in
            guard let userData else { return noErr }
            let center = Unmanaged<HotkeyCenter>.fromOpaque(userData).takeUnretainedValue()
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(eventRef,
                                           EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID),
                                           nil,
                                           MemoryLayout<EventHotKeyID>.size,
                                           nil,
                                           &hotKeyID)
            guard status == noErr else { return noErr }
            center.dispatch(hotKeyID.id)
            return noErr
        }
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec, selfPointer, nil)
    }
}
