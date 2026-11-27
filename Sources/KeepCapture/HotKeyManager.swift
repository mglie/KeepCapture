import Foundation
import Carbon
import AppKit

/// 基于 Carbon RegisterEventHotKey 的全局热键管理器
/// 特点：无需辅助功能（Accessibility）权限即可全局监听快捷键，支持自定义快捷键动态重新注册
final class HotKeyManager {
    static let shared = HotKeyManager()
    
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    
    /// 当全局热键被触发时的回调（在主线程调用）
    var onHotKeyTriggered: (() -> Void)?
    
    private init() {
        // 监听快捷键修改通知，动态生效
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleShortcutChanged(_:)),
            name: SettingsManager.shortcutChangedNotification,
            object: nil
        )
    }

    @objc private func handleShortcutChanged(_ notification: Notification) {
        if let config = notification.object as? ShortcutConfig {
            register(shortcut: config)
        }
    }

    /// 注册当前设置中保存的全局热键
    func registerSavedHotKey() {
        register(shortcut: SettingsManager.shared.currentShortcut)
    }
    
    /// 注册指定的快捷键配置
    func register(shortcut: ShortcutConfig) {
        unregisterHotKey()
        
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: OSType(kEventHotKeyPressed)
        )
        
        let handler: EventHandlerUPP = { _, event, _ -> OSStatus in
            guard let event = event else { return noErr }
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
            if status == noErr && hotKeyID.id == 1 {
                DispatchQueue.main.async {
                    HotKeyManager.shared.onHotKeyTriggered?()
                }
            }
            return noErr
        }
        
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            handler,
            1,
            &eventType,
            nil,
            &eventHandler
        )
        
        if installStatus != noErr {
            NSLog("[HotKeyManager] 安装 EventHandler 失败，状态码: %d", installStatus)
            return
        }
        
        // 签名: 'KEEP' (0x4B454550), ID: 1
        let hotKeyID = EventHotKeyID(signature: OSType(0x4B454550), id: 1)
        
        let registerStatus = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        
        if registerStatus != noErr {
            NSLog("[HotKeyManager] 注册快捷键 (%@) 失败，状态码: %d", shortcut.displayString, registerStatus)
        } else {
            NSLog("[HotKeyManager] 成功注册全局热键: %@", shortcut.displayString)
        }
    }
    
    func unregisterHotKey() {
        if let hotKeyRef = hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandler = eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
    }
    
    deinit {
        unregisterHotKey()
        NotificationCenter.default.removeObserver(self)
    }
}
