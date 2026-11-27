import AppKit
import Carbon

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static weak var shared: AppDelegate?
    private static let showPanelDistributedNotification = NSNotification.Name("com.personal.KeepCapture.ShowPanel")
    
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var windowController: PanelWindowController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        // -1. 单实例保护：若后台已有 KeepCapture 实例在运行，通知其唤起浮窗并退出当前重复进程
        if let bundleID = Bundle.main.bundleIdentifier {
            let myPID = ProcessInfo.processInfo.processIdentifier
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != myPID }
            if !others.isEmpty {
                DistributedNotificationCenter.default().postNotificationName(
                    Self.showPanelDistributedNotification,
                    object: nil,
                    userInfo: nil,
                    deliverImmediately: true
                )
                NSApp.terminate(nil)
                return
            }
        }

        AppDelegate.shared = self

        // 0. 注册标准编辑菜单，确保 ⌘V / ⌘C / ⌘X / ⌘A / ⌘Z 在无 Storyboard 的 accessory 应用中全链路生效
        setupMainMenu()

        // 1. 初始化窗口控制器（默认采用内置原生 WebKit 后台 Keep 保存服务）
        windowController = PanelWindowController(keepService: WebKitKeepService.shared)

        // 2. 根据设置配置菜单栏图标 (NSStatusItem)
        updateStatusItemVisibility()

        // 3. 配置全局快捷键 (使用设置中保存的快捷键)
        setupHotKey()

        // 4. 监听外部打开设置通知（如浮窗中按下 ⌘,）
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(openSettingsAction),
            name: NSNotification.Name("OpenKeepCaptureSettings"),
            object: nil
        )

        // 5. 监听菜单栏显示设置变动
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMenuBarVisibilityChanged),
            name: SettingsManager.menuBarVisibilityChangedNotification,
            object: nil
        )

        // 6. 监听重复启动时发来的跨进程唤起信号
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleExternalShowPanelRequest),
            name: Self.showPanelDistributedNotification,
            object: nil
        )

        // 7. 若为开机登录自动启动，则静默驻留后台不弹窗打扰；若为用户手动双击打开，则弹出浮窗确认
        if !isLaunchedAsLoginItem() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.windowController.showPanel()
            }
        }

        NSLog("[KeepCapture] 应用已成功启动并就绪（单实例保护 + 开机静默驻留）")
    }

    private func isLaunchedAsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication &&
            event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    @objc private func handleExternalShowPanelRequest() {
        DispatchQueue.main.async { [weak self] in
            self?.windowController.showPanel()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        windowController?.showPanel()
        return true
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 Keep Capture", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func handleMenuBarVisibilityChanged() {
        updateStatusItemVisibility()
    }

    private func updateStatusItemVisibility() {
        if SettingsManager.shared.showMenuBarIcon {
            if statusItem == nil {
                setupStatusItem()
            }
        } else {
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
        }
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem?.button else { return }

        if let image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: "Keep Capture") {
            image.isTemplate = true
            button.image = image
        } else {
            button.title = "📝"
        }

        let menu = NSMenu()

        // 设置入口 (⌘,)
        let settingsItem = NSMenuItem(title: "设置...", action: #selector(openSettingsAction), keyEquivalent: ",")
        settingsItem.keyEquivalentModifierMask = [.command]
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        menu.delegate = self
        self.statusMenu = menu

        // 不直接绑定 statusItem.menu，改为手动区分左键（打开/收起浮窗）与右键（弹出菜单）
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            windowController.togglePanel()
            return
        }

        let isRightClick = (event.type == .rightMouseUp) ||
            (event.type == .leftMouseUp && event.modifierFlags.contains(.control))

        if isRightClick {
            if let menu = statusMenu {
                statusItem?.menu = menu
                statusItem?.button?.performClick(nil)
            }
        } else {
            windowController.togglePanel()
        }
    }

    // 菜单关闭后解绑，保证下一次左键点击继续触发打开浮窗
    func menuDidClose(_ menu: NSMenu) {
        statusItem?.menu = nil
    }

    private func setupHotKey() {
        HotKeyManager.shared.onHotKeyTriggered = { [weak self] in
            self?.windowController.togglePanel()
        }
        HotKeyManager.shared.registerSavedHotKey()
    }

    @objc func openSettingsAction() {
        SettingsWindowController.shared.showSettingsWindow()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        HotKeyManager.shared.unregisterHotKey()
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }
}
