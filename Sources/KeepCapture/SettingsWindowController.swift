import AppKit
import Carbon

// MARK: - 快捷键录制控件
final class ShortcutRecorderButton: NSButton {
    var isRecording = false {
        didSet {
            updateAppearance()
        }
    }

    var currentShortcut: ShortcutConfig = SettingsManager.shared.currentShortcut {
        didSet {
            updateAppearance()
        }
    }

    var onShortcutRecorded: ((ShortcutConfig) -> Void)?

    init() {
        super.init(frame: .zero)
        self.bezelStyle = .rounded
        self.target = self
        self.action = #selector(handleClick)
        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool {
        return true
    }

    @objc func handleClick() {
        isRecording.toggle()
        if isRecording {
            window?.makeFirstResponder(self)
        }
    }

    private func updateAppearance() {
        if isRecording {
            title = "请按下组合键... (Esc 取消)"
            contentTintColor = .systemOrange
        } else {
            title = "当前自定义：\(currentShortcut.displayString)（点击重录）"
            contentTintColor = nil
        }
    }

    override func resignFirstResponder() -> Bool {
        if isRecording {
            isRecording = false
        }
        return super.resignFirstResponder()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isRecording {
            return processKeyEvent(event)
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if isRecording {
            if processKeyEvent(event) { return }
        }
        super.keyDown(with: event)
    }

    private func processKeyEvent(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            isRecording = false
            return true
        }

        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers.isEmpty {
            NSSound.beep()
            return true
        }

        var carbonMods: UInt32 = 0
        var modString = ""
        if modifiers.contains(.control) {
            carbonMods |= UInt32(controlKey)
            modString += "⌃ "
        }
        if modifiers.contains(.option) {
            carbonMods |= UInt32(optionKey)
            modString += "⌥ "
        }
        if modifiers.contains(.shift) {
            carbonMods |= UInt32(shiftKey)
            modString += "⇧ "
        }
        if modifiers.contains(.command) {
            carbonMods |= UInt32(cmdKey)
            modString += "⌘ "
        }

        let keyName: String
        switch event.keyCode {
        case 49: keyName = "Space"
        case 36: keyName = "Return"
        case 48: keyName = "Tab"
        default:
            keyName = (event.charactersIgnoringModifiers ?? "").uppercased()
        }

        guard !keyName.isEmpty else {
            NSSound.beep()
            return true
        }

        let display = "\(modString)\(keyName)".trimmingCharacters(in: .whitespaces)
        let newConfig = ShortcutConfig(
            keyCode: UInt32(event.keyCode),
            carbonModifiers: carbonMods,
            displayString: display
        )

        self.currentShortcut = newConfig
        self.isRecording = false
        self.onShortcutRecorded?(newConfig)
        return true
    }
}

// MARK: - 设置窗口控制器
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    // 快捷键
    private let shortcutPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let recorderButton = ShortcutRecorderButton()
    private let permissionHintButton = NSButton(title: "⚠️ 需授权「输入监控」（点击前往）", target: nil, action: nil)

    // 主题
    private let themeSegmented = NSSegmentedControl(labels: ["白色", "黑色", "Keep 黄色"], trackingMode: .selectOne, target: nil, action: nil)

    // 透明度
    private let opacitySlider = NSSlider(value: 1.0, minValue: 0.4, maxValue: 1.0, target: nil, action: nil)
    private let opacityValueLabel = NSTextField(labelWithString: "100%")

    // 菜单栏常驻 & 浮窗小按钮 & 开机自启
    private let menuBarCheckbox = NSButton(checkboxWithTitle: "在顶部菜单栏显示图标", target: nil, action: nil)
    private let openKeepButtonCheckbox = NSButton(checkboxWithTitle: "在浮窗左下角显示“打开 Google Keep”按钮", target: nil, action: nil)
    private let launchAtLoginCheckbox = NSButton(checkboxWithTitle: "开机自动启动", target: nil, action: nil)

    // Google 账号（轻量单行状态与入口）
    private let accountStatusLabel = NSTextField(labelWithString: "")
    private let loginButton = NSButton(title: "登录账号", target: nil, action: nil)
    private let logoutButton = NSButton(title: "退出登录", target: nil, action: nil)

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 520),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Keep Capture 设置"
        window.center()
        window.isReleasedWhenClosed = false

        super.init(window: window)
        setupContentView()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleLoginStateChanged),
            name: NSNotification.Name("KeepLoginStateChanged"),
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDoubleTapStateChanged),
            name: DoubleTapMonitor.stateChangedNotification,
            object: nil
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupContentView() {
        guard let window = self.window else { return }
        let container = NSView(frame: window.contentView!.bounds)
        window.contentView = container

        // 1. 全局呼出快捷键
        let shortcutHeader = makeSectionHeader("全局呼出快捷键")
        container.addSubview(shortcutHeader)

        shortcutPopUp.translatesAutoresizingMaskIntoConstraints = false
        shortcutPopUp.target = self
        shortcutPopUp.action = #selector(handlePresetSelected(_:))
        container.addSubview(shortcutPopUp)

        recorderButton.translatesAutoresizingMaskIntoConstraints = false
        recorderButton.isHidden = true
        recorderButton.onShortcutRecorded = { [weak self] newConfig in
            SettingsManager.shared.currentShortcut = newConfig
            self?.refreshShortcutUI()
        }
        container.addSubview(recorderButton)

        permissionHintButton.translatesAutoresizingMaskIntoConstraints = false
        permissionHintButton.bezelStyle = .rounded
        permissionHintButton.contentTintColor = .systemOrange
        permissionHintButton.target = self
        permissionHintButton.action = #selector(handleOpenPermissionSettings)
        permissionHintButton.toolTip = "连按两次修饰键需要全局监听键盘时序。请在「系统设置 → 隐私与安全性 → 输入监控」中勾选 Keep Capture，授权后自动生效。"
        permissionHintButton.isHidden = true
        container.addSubview(permissionHintButton)

        // 2. 浮窗主题
        let themeHeader = makeSectionHeader("浮窗主题")
        container.addSubview(themeHeader)

        themeSegmented.translatesAutoresizingMaskIntoConstraints = false
        themeSegmented.segmentStyle = .rounded
        themeSegmented.target = self
        themeSegmented.action = #selector(handleThemeChanged(_:))
        themeSegmented.setWidth(76, forSegment: 0)
        themeSegmented.setWidth(76, forSegment: 1)
        themeSegmented.setWidth(96, forSegment: 2)
        container.addSubview(themeSegmented)

        // 3. 浮窗透明度
        let opacityHeader = makeSectionHeader("浮窗透明度")
        container.addSubview(opacityHeader)

        opacitySlider.translatesAutoresizingMaskIntoConstraints = false
        opacitySlider.isContinuous = true
        opacitySlider.target = self
        opacitySlider.action = #selector(handleOpacityChanged(_:))
        container.addSubview(opacitySlider)

        opacityValueLabel.translatesAutoresizingMaskIntoConstraints = false
        opacityValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        opacityValueLabel.textColor = .secondaryLabelColor
        opacityValueLabel.alignment = .right
        container.addSubview(opacityValueLabel)

        // 4. 菜单栏常驻
        let menuBarHeader = makeSectionHeader("菜单栏常驻")
        container.addSubview(menuBarHeader)

        menuBarCheckbox.translatesAutoresizingMaskIntoConstraints = false
        menuBarCheckbox.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        menuBarCheckbox.target = self
        menuBarCheckbox.action = #selector(handleMenuBarToggled(_:))
        container.addSubview(menuBarCheckbox)

        let menuBarTip = NSTextField(labelWithString: "关闭图标后，可随时按快捷键唤起记录浮窗，并在浮窗中按 ⌘, 重新打开此设置。")
        menuBarTip.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        menuBarTip.textColor = .secondaryLabelColor
        menuBarTip.lineBreakMode = .byWordWrapping
        menuBarTip.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(menuBarTip)

        openKeepButtonCheckbox.translatesAutoresizingMaskIntoConstraints = false
        openKeepButtonCheckbox.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        openKeepButtonCheckbox.target = self
        openKeepButtonCheckbox.action = #selector(handleOpenKeepButtonToggled(_:))
        container.addSubview(openKeepButtonCheckbox)

        launchAtLoginCheckbox.translatesAutoresizingMaskIntoConstraints = false
        launchAtLoginCheckbox.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        launchAtLoginCheckbox.target = self
        launchAtLoginCheckbox.action = #selector(handleLaunchAtLoginToggled(_:))
        container.addSubview(launchAtLoginCheckbox)

        // 5. 分割线
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(separator)

        // 6. 轻量 Google 账号单行栏（确保隐藏菜单栏时仍可登录/退出）
        accountStatusLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        accountStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(accountStatusLabel)

        loginButton.bezelStyle = .rounded
        loginButton.controlSize = .small
        loginButton.target = self
        loginButton.action = #selector(handleLoginAction)

        logoutButton.bezelStyle = .rounded
        logoutButton.controlSize = .small
        logoutButton.target = self
        logoutButton.action = #selector(handleLogoutAction)

        let accountButtonStack = NSStackView(views: [loginButton, logoutButton])
        accountButtonStack.orientation = .horizontal
        accountButtonStack.spacing = 8
        accountButtonStack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(accountButtonStack)

        // 7. 底部操作按钮
        let resetBtn = NSButton(title: "恢复默认", target: self, action: #selector(handleResetDefaults))
        resetBtn.bezelStyle = .rounded
        resetBtn.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(resetBtn)

        let doneBtn = NSButton(title: "完成", target: self, action: #selector(handleDone))
        doneBtn.bezelStyle = .rounded
        doneBtn.keyEquivalent = "\r"
        doneBtn.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(doneBtn)

        // 布局约束（对齐简洁舒适的原生间距）
        NSLayoutConstraint.activate([
            // 1. 快捷键
            shortcutHeader.topAnchor.constraint(equalTo: container.topAnchor, constant: 24),
            shortcutHeader.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),

            shortcutPopUp.topAnchor.constraint(equalTo: shortcutHeader.bottomAnchor, constant: 10),
            shortcutPopUp.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),
            shortcutPopUp.widthAnchor.constraint(equalToConstant: 196),

            recorderButton.centerYAnchor.constraint(equalTo: shortcutPopUp.centerYAnchor),
            recorderButton.leadingAnchor.constraint(equalTo: shortcutPopUp.trailingAnchor, constant: 10),
            recorderButton.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -28),

            permissionHintButton.centerYAnchor.constraint(equalTo: shortcutPopUp.centerYAnchor),
            permissionHintButton.leadingAnchor.constraint(equalTo: shortcutPopUp.trailingAnchor, constant: 10),
            permissionHintButton.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -28),

            // 2. 浮窗主题
            themeHeader.topAnchor.constraint(equalTo: shortcutPopUp.bottomAnchor, constant: 24),
            themeHeader.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),

            themeSegmented.topAnchor.constraint(equalTo: themeHeader.bottomAnchor, constant: 10),
            themeSegmented.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),

            // 3. 浮窗透明度
            opacityHeader.topAnchor.constraint(equalTo: themeSegmented.bottomAnchor, constant: 24),
            opacityHeader.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),

            opacitySlider.topAnchor.constraint(equalTo: opacityHeader.bottomAnchor, constant: 10),
            opacitySlider.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),
            opacitySlider.trailingAnchor.constraint(equalTo: opacityValueLabel.leadingAnchor, constant: -14),

            opacityValueLabel.centerYAnchor.constraint(equalTo: opacitySlider.centerYAnchor),
            opacityValueLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28),
            opacityValueLabel.widthAnchor.constraint(equalToConstant: 44),

            // 4. 菜单栏常驻
            menuBarHeader.topAnchor.constraint(equalTo: opacitySlider.bottomAnchor, constant: 24),
            menuBarHeader.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),

            menuBarCheckbox.topAnchor.constraint(equalTo: menuBarHeader.bottomAnchor, constant: 8),
            menuBarCheckbox.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),

            menuBarTip.topAnchor.constraint(equalTo: menuBarCheckbox.bottomAnchor, constant: 6),
            menuBarTip.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),
            menuBarTip.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28),

            openKeepButtonCheckbox.topAnchor.constraint(equalTo: menuBarTip.bottomAnchor, constant: 12),
            openKeepButtonCheckbox.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),

            launchAtLoginCheckbox.topAnchor.constraint(equalTo: openKeepButtonCheckbox.bottomAnchor, constant: 10),
            launchAtLoginCheckbox.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),

            // 5. 分割线
            separator.topAnchor.constraint(equalTo: launchAtLoginCheckbox.bottomAnchor, constant: 16),
            separator.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),
            separator.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28),

            // 6. 账号单行栏
            accountStatusLabel.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 14),
            accountStatusLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),

            accountButtonStack.centerYAnchor.constraint(equalTo: accountStatusLabel.centerYAnchor),
            accountButtonStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28),

            // 7. 底部操作按钮
            resetBtn.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),
            resetBtn.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -20),
            resetBtn.widthAnchor.constraint(equalToConstant: 86),

            doneBtn.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28),
            doneBtn.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -20),
            doneBtn.widthAnchor.constraint(equalToConstant: 86)
        ])

        refreshAllUI()
    }

    private func makeSectionHeader(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    func showSettingsWindow() {
        refreshAllUI()
        self.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func refreshAllUI() {
        refreshAccountUI()
        refreshShortcutUI()
        refreshThemeUI()
        refreshOpacityUI()
        refreshMenuBarUI()
    }

    @objc private func handleLoginStateChanged() {
        DispatchQueue.main.async { [weak self] in
            self?.refreshAccountUI()
        }
    }

    private func refreshAccountUI() {
        switch WebKitKeepService.shared.loginState {
        case .loggedIn:
            accountStatusLabel.textColor = .secondaryLabelColor
            accountStatusLabel.stringValue = "Google Keep：已登录 🟢"
            loginButton.title = "切换账号"
            logoutButton.isHidden = false
        case .checking:
            accountStatusLabel.textColor = .secondaryLabelColor
            accountStatusLabel.stringValue = "Google Keep：连接检测中... 🟡"
            loginButton.title = "刷新状态"
            logoutButton.isHidden = true
        case .loggedOut:
            accountStatusLabel.textColor = .systemRed
            accountStatusLabel.stringValue = "Google Keep：未登录 🔴"
            loginButton.title = "登录账号"
            logoutButton.isHidden = true
        }
    }

    private func refreshShortcutUI() {
        let current = SettingsManager.shared.currentShortcut
        recorderButton.currentShortcut = current

        shortcutPopUp.removeAllItems()
        for preset in ShortcutConfig.presets {
            shortcutPopUp.addItem(withTitle: preset.displayString)
        }
        shortcutPopUp.addItem(withTitle: "自定义录制...")

        if let index = ShortcutConfig.presets.firstIndex(where: { $0.keyCode == current.keyCode && $0.carbonModifiers == current.carbonModifiers }) {
            shortcutPopUp.selectItem(at: index)
            recorderButton.isHidden = true
        } else {
            shortcutPopUp.selectItem(at: shortcutPopUp.numberOfItems - 1)
            recorderButton.isHidden = false
        }
        refreshPermissionHint()
    }

    private func refreshPermissionHint() {
        let current = SettingsManager.shared.currentShortcut
        let monitor = HotKeyManager.shared.doubleTapMonitor
        permissionHintButton.isHidden = !(current.isDoubleTap && !monitor.isActive && recorderButton.isHidden)
    }

    @objc private func handleDoubleTapStateChanged() {
        DispatchQueue.main.async { [weak self] in
            self?.refreshPermissionHint()
        }
    }

    @objc private func handleOpenPermissionSettings() {
        DoubleTapMonitor.openInputMonitoringSettings()
    }

    private func refreshThemeUI() {
        let current = SettingsManager.shared.currentTheme
        switch current {
        case .light: themeSegmented.selectedSegment = 0
        case .dark: themeSegmented.selectedSegment = 1
        case .keepYellow: themeSegmented.selectedSegment = 2
        }
    }

    private func refreshOpacityUI() {
        let opacity = SettingsManager.shared.panelOpacity
        opacitySlider.doubleValue = opacity
        opacityValueLabel.stringValue = "\(Int(round(opacity * 100)))%"
    }

    private func refreshMenuBarUI() {
        menuBarCheckbox.state = SettingsManager.shared.showMenuBarIcon ? .on : .off
        openKeepButtonCheckbox.state = SettingsManager.shared.showOpenKeepButton ? .on : .off
        launchAtLoginCheckbox.state = SettingsManager.shared.launchAtLogin ? .on : .off
    }

    @objc private func handleLoginAction() {
        if WebKitKeepService.shared.loginState == .checking {
            WebKitKeepService.shared.reload()
        } else {
            LoginWindowController.shared.showLoginWindow()
        }
    }

    @objc private func handleLogoutAction() {
        LoginWindowController.signOut { [weak self] in
            DispatchQueue.main.async {
                self?.refreshAccountUI()
            }
        }
    }

    @objc private func handlePresetSelected(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        if idx >= 0 && idx < ShortcutConfig.presets.count {
            let selected = ShortcutConfig.presets[idx]
            SettingsManager.shared.currentShortcut = selected
            recorderButton.currentShortcut = selected
            recorderButton.isHidden = true
        } else {
            permissionHintButton.isHidden = true
            recorderButton.isHidden = false
            recorderButton.handleClick()
        }
        refreshPermissionHint()
    }

    @objc private func handleThemeChanged(_ sender: NSSegmentedControl) {
        let theme: AppTheme
        switch sender.selectedSegment {
        case 0: theme = .light
        case 1: theme = .dark
        case 2: theme = .keepYellow
        default: theme = .light
        }
        SettingsManager.shared.currentTheme = theme
    }

    @objc private func handleOpacityChanged(_ sender: NSSlider) {
        let val = sender.doubleValue
        opacityValueLabel.stringValue = "\(Int(round(val * 100)))%"
        SettingsManager.shared.panelOpacity = val
    }

    @objc private func handleMenuBarToggled(_ sender: NSButton) {
        SettingsManager.shared.showMenuBarIcon = (sender.state == .on)
    }

    @objc private func handleOpenKeepButtonToggled(_ sender: NSButton) {
        SettingsManager.shared.showOpenKeepButton = (sender.state == .on)
    }

    @objc private func handleLaunchAtLoginToggled(_ sender: NSButton) {
        let desired = (sender.state == .on)
        SettingsManager.shared.launchAtLogin = desired
        // 若系统因权限或路径原因未立即生效，回读真实状态避免 UI 假勾选
        sender.state = SettingsManager.shared.launchAtLogin ? .on : .off
    }

    @objc private func handleResetDefaults() {
        SettingsManager.shared.resetToDefaults()
        refreshAllUI()
    }

    @objc private func handleDone() {
        self.window?.close()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}
