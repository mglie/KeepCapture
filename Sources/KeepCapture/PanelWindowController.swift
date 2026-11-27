import AppKit

/// 管理浮动窗口生命周期、屏幕居中、显示与隐藏控制
final class PanelWindowController: NSObject, NSWindowDelegate {
    
    let panel: CapturePanel
    let viewController: CaptureViewController

    var isPanelVisible: Bool {
        return panel.isVisible
    }

    init(keepService: KeepServiceProtocol = WebKitKeepService.shared) {
        let savedSize = SettingsManager.shared.panelSize
        let panelRect = NSRect(origin: .zero, size: savedSize)
        self.panel = CapturePanel(contentRect: panelRect)
        self.viewController = CaptureViewController()
        self.viewController.keepService = keepService
        
        super.init()
        
        self.panel.contentViewController = self.viewController
        self.panel.keyHandlerDelegate = self.viewController
        self.panel.delegate = self
        
        self.viewController.onDismissRequested = { [weak self] in
            self?.hidePanel()
        }

        self.viewController.onOpenSettingsRequested = {
            NotificationCenter.default.post(name: NSNotification.Name("OpenKeepCaptureSettings"), object: nil)
        }
    }

    /// 显示浮窗并自动聚焦（若当前停留在其他桌面，先从原桌面撤下，再在当前桌面唤起，绝不拉回原桌面）
    func showPanel() {
        if panel.isVisible && !panel.isOnActiveSpace {
            panel.orderOut(nil)
        }
        panel.applyTheme(SettingsManager.shared.currentTheme)
        panel.applyOpacity(SettingsManager.shared.panelOpacity)
        viewController.applyTheme(SettingsManager.shared.currentTheme)
        positionPanelOnScreen()

        // 唤起瞬间临时启用 moveToActiveSpace，确保在当前桌面打开而不会触发系统切回旧桌面
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        viewController.focusInput()

        // 落位到当前桌面后立即切回 managed，保证后续手动切换桌面时浮窗原地停留、不再跟随
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.panel.collectionBehavior = [.managed, .fullScreenAuxiliary]
        }

        // 利用用户打字窗口，在后台静默预热展开 Keep 记事框
        WebKitKeepService.shared.prewarmComposer()
    }

    /// 隐藏浮窗
    func hidePanel() {
        panel.orderOut(nil)
    }

    /// 切换显示 / 隐藏（供全局热键与菜单栏左键使用）
    /// 若浮窗当前停留在其他桌面空间，则将其从原桌面移出并在当前活跃桌面重新唤起
    func togglePanel() {
        if panel.isVisible && panel.isOnActiveSpace && panel.isKeyWindow {
            hidePanel()
        } else {
            if panel.isVisible && !panel.isOnActiveSpace {
                panel.orderOut(nil)
            }
            showPanel()
        }
    }

    /// 将面板置于当前鼠标指针所在屏幕的中央偏上位置（多屏办公时精准跟随视线）
    private func positionPanelOnScreen() {
        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen = targetScreen else { return }

        let screenFrame = screen.visibleFrame
        let panelSize = panel.frame.size

        let x = screenFrame.origin.x + (screenFrame.width - panelSize.width) / 2
        let y = screenFrame.origin.y + (screenFrame.height - panelSize.height) * 0.65

        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    // MARK: - NSWindowDelegate
    func windowDidResize(_ notification: Notification) {
        // 原位展开登录态期间不覆盖用户自定义的浮窗尺寸
        guard !viewController.isShowingInlineLogin else { return }
        SettingsManager.shared.panelSize = panel.frame.size
    }

    func windowDidResignKey(_ notification: Notification) {
    }
}
