import Carbon.HIToolbox

/// 全局热键中心：Carbon `RegisterEventHotKey`，支持注册多个，不拦截其他按键。
/// v1.0 固定两组：F4 = 启动台开关；Ctrl+Option+H = 桌面收拢开关。
/// 自定义热键能力在 Settings 模块（M2）落地。
final class HotKeyCenter {

    static let shared = HotKeyCenter()

    private var eventHandler: EventHandlerRef?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]    // id -> ref
    private var handlers: [UInt32: () -> Void] = [:]
    private var nextID: UInt32 = 1
    private var installed = false

    private enum Const {
        /// 事件签名 'dHuh'，仅用于区分本应用注册的热键
        static let signature: OSType = 0x6448_7568
    }

    struct HotKeyBinding {
        let keyCode: UInt32        // Carbon 虚拟键码
        let modifiers: UInt32      // Carbon 修饰键位（controlKey、optionKey 等）
    }

    func register(_ hotKey: HotKeyBinding, handler: @escaping () -> Void) {
        installIfNeeded()
        let id = nextID
        nextID += 1
        let keyID = EventHotKeyID(signature: Const.signature, id: id)
        var ref: EventHotKeyRef?
        RegisterEventHotKey(hotKey.keyCode, hotKey.modifiers, keyID, GetApplicationEventTarget(), 0, &ref)
        if let ref { hotKeyRefs[id] = ref }
        handlers[id] = handler
    }

    /// 全部注销（设置里改绑热键后重新注册用）
    func unregisterAll() {
        for (_, ref) in hotKeyRefs { UnregisterEventHotKey(ref) }
        hotKeyRefs.removeAll()
        handlers.removeAll()
    }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, _ in
                // 多热键共用一个回调，从事件里取回注册时的 id 分发
                guard let eventRef else { return noErr }
                var keyID = EventHotKeyID()
                let status = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &keyID
                )
                if status == noErr {
                    HotKeyCenter.shared.dispatch(id: keyID.id)
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &eventHandler
        )
    }

    private func dispatch(id: UInt32) {
        handlers[id]?()
    }
}
