import AppKit
import Carbon

protocol CaptureKeyHandlerDelegate: AnyObject {
    func handleSaveShortcut()
    func handleCancelShortcut()
    func handleOpenSettings()
}

/// 专用于极简快速记录的浮动面板
/// 特点：悬浮层级、无边框、支持全屏幕空间、捕获 ⌘+Enter (保存)、Esc (取消)、⌘, (设置)
final class CapturePanel: NSPanel {
    weak var keyHandlerDelegate: CaptureKeyHandlerDelegate?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.titled, .resizable, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        self.minSize = NSSize(width: 340, height: 180)
        self.maxSize = NSSize(width: 1200, height: 900)

        self.isFloatingPanel = true
        self.hidesOnDeactivate = false
        self.level = .floating
        // 不设置 canJoinAllSpaces 和 moveToActiveSpace，并显式设为 managed：
        // 切换桌面时浮窗严格留在原桌面，绝不自动跟随到新桌面
        self.collectionBehavior = [.managed, .fullScreenAuxiliary]
        self.isMovableByWindowBackground = true
        self.titleVisibility = .hidden
        self.titlebarAppearsTransparent = true
        self.isReleasedWhenClosed = false
        self.hasShadow = true

        // 隐藏标准红黄绿按钮，保持界面极简
        self.standardWindowButton(.closeButton)?.isHidden = true
        self.standardWindowButton(.miniaturizeButton)?.isHidden = true
        self.standardWindowButton(.zoomButton)?.isHidden = true

        applyTheme(SettingsManager.shared.currentTheme)
        applyOpacity(SettingsManager.shared.panelOpacity)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleOpacityChanged(_:)),
            name: SettingsManager.opacityChangedNotification,
            object: nil
        )
    }

    @objc private func handleOpacityChanged(_ notification: Notification) {
        if let opacity = notification.object as? Double {
            applyOpacity(opacity)
        }
    }

    /// 动态应用浮窗透明度
    func applyOpacity(_ opacity: Double) {
        let clamped = min(max(opacity, 0.4), 1.0)
        self.alphaValue = CGFloat(clamped)
    }

    /// 动态应用主题到窗口级属性
    func applyTheme(_ theme: AppTheme) {
        self.backgroundColor = theme.backgroundColor
        self.appearance = theme.appearance
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// 允许浮动面板获取键盘焦点与主窗口状态
    override var canBecomeKey: Bool {
        return true
    }

    override var canBecomeMain: Bool {
        return true
    }

    /// 统一拦截键盘快捷事件
    /// ⌘ + Enter -> 保存
    /// Esc -> 取消
    /// ⌘ + , -> 打开设置
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Return / Enter 键码为 36 (kVK_Return)
        if event.keyCode == 36 && event.modifierFlags.contains(.command) {
            keyHandlerDelegate?.handleSaveShortcut()
            return true
        }
        
        // Escape 键码为 53 (kVK_Escape)
        if event.keyCode == 53 {
            keyHandlerDelegate?.handleCancelShortcut()
            return true
        }

        // Comma ',' 键码为 43 (kVK_ANSI_Comma)，支持 ⌘, 打开设置
        if event.keyCode == 43 && event.modifierFlags.contains(.command) {
            keyHandlerDelegate?.handleOpenSettings()
            return true
        }

        // 在 nonactivatingPanel 中显式保障标准编辑快捷键（⌘V / ⌘C / ⌘X / ⌘A / ⌘Z）直达当前焦点控件
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods == .command {
            switch event.keyCode {
            case 9: // V
                if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) { return true }
            case 8: // C
                if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self) { return true }
            case 7: // X
                if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self) { return true }
            case 0: // A
                if NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self) { return true }
            case 6: // Z
                if NSApp.sendAction(Selector(("undo:")), to: nil, from: self) { return true }
            default:
                break
            }
        } else if mods == [.command, .shift] && event.keyCode == 6 {
            if NSApp.sendAction(Selector(("redo:")), to: nil, from: self) { return true }
        }

        return super.performKeyEquivalent(with: event)
    }
}
