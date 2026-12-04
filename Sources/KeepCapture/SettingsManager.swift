import AppKit
import Carbon
import ServiceManagement

// MARK: - 主题定义
enum AppTheme: String, CaseIterable {
    case light = "light"
    case dark = "dark"
    case keepYellow = "keepYellow"

    var displayName: String {
        switch self {
        case .light: return "⚪ 白色 (Light)"
        case .dark: return "⚫ 黑色 (Dark)"
        case .keepYellow: return "🟡 Keep 黄色 (Yellow)"
        }
    }

    var backgroundColor: NSColor {
        switch self {
        case .light:
            return NSColor(srgbRed: 0.99, green: 0.99, blue: 0.99, alpha: 1.0)
        case .dark:
            // Google Keep 深色灰底 #202124
            return NSColor(srgbRed: 0.125, green: 0.129, blue: 0.141, alpha: 1.0)
        case .keepYellow:
            // Google Keep 经典黄色记事底色 #FEEFC3
            return NSColor(srgbRed: 0.996, green: 0.937, blue: 0.765, alpha: 1.0)
        }
    }

    var textColor: NSColor {
        switch self {
        case .light, .keepYellow:
            return NSColor(srgbRed: 0.125, green: 0.129, blue: 0.141, alpha: 1.0)
        case .dark:
            return NSColor(srgbRed: 0.91, green: 0.92, blue: 0.93, alpha: 1.0)
        }
    }

    var placeholderColor: NSColor {
        switch self {
        case .light:
            return NSColor(srgbRed: 0.50, green: 0.52, blue: 0.54, alpha: 1.0)
        case .dark:
            return NSColor(srgbRed: 0.60, green: 0.63, blue: 0.65, alpha: 1.0)
        case .keepYellow:
            return NSColor(srgbRed: 0.52, green: 0.48, blue: 0.38, alpha: 1.0)
        }
    }

    var cancelButtonBackgroundColor: NSColor {
        switch self {
        case .light:
            // 浅灰底色 #F0F0F2
            return NSColor(srgbRed: 0.941, green: 0.941, blue: 0.949, alpha: 1.0)
        case .dark:
            // 深灰底色 #3E3E40
            return NSColor(srgbRed: 0.243, green: 0.243, blue: 0.251, alpha: 1.0)
        case .keepYellow:
            // 柔和米白色 #FDF5DF
            return NSColor(srgbRed: 0.992, green: 0.961, blue: 0.875, alpha: 1.0)
        }
    }

    var cancelButtonHoverBackgroundColor: NSColor {
        switch self {
        case .light:
            return NSColor(srgbRed: 0.902, green: 0.902, blue: 0.918, alpha: 1.0)
        case .dark:
            return NSColor(srgbRed: 0.294, green: 0.294, blue: 0.306, alpha: 1.0)
        case .keepYellow:
            return NSColor(srgbRed: 0.973, green: 0.922, blue: 0.816, alpha: 1.0)
        }
    }

    var cancelButtonBorderColor: NSColor {
        switch self {
        case .light:
            // 柔和浅灰描边 #C8C8CC
            return NSColor(srgbRed: 0.784, green: 0.784, blue: 0.800, alpha: 1.0)
        case .dark:
            // 柔和浅灰描边 #636366
            return NSColor(srgbRed: 0.388, green: 0.388, blue: 0.400, alpha: 1.0)
        case .keepYellow:
            // 柔和暖灰描边 #D2C8AE
            return NSColor(srgbRed: 0.824, green: 0.784, blue: 0.682, alpha: 1.0)
        }
    }

    var cancelButtonTextColor: NSColor {
        switch self {
        case .light:
            return NSColor(srgbRed: 0.114, green: 0.114, blue: 0.122, alpha: 1.0)
        case .dark:
            return NSColor(srgbRed: 0.949, green: 0.949, blue: 0.969, alpha: 1.0)
        case .keepYellow:
            return NSColor(srgbRed: 0.200, green: 0.192, blue: 0.169, alpha: 1.0)
        }
    }

    var saveButtonBackgroundColor: NSColor {
        switch self {
        case .light:
            // 经典系统蓝 #0F74EC
            return NSColor(srgbRed: 0.059, green: 0.455, blue: 0.925, alpha: 1.0)
        case .dark:
            // Keep 暖金色 #DFB43A
            return NSColor(srgbRed: 0.875, green: 0.706, blue: 0.227, alpha: 1.0)
        case .keepYellow:
            // 深橄榄褐 #665E40
            return NSColor(srgbRed: 0.400, green: 0.369, blue: 0.251, alpha: 1.0)
        }
    }

    var saveButtonHoverBackgroundColor: NSColor {
        switch self {
        case .light:
            return NSColor(srgbRed: 0.043, green: 0.388, blue: 0.808, alpha: 1.0)
        case .dark:
            return NSColor(srgbRed: 0.918, green: 0.753, blue: 0.286, alpha: 1.0)
        case .keepYellow:
            return NSColor(srgbRed: 0.341, green: 0.314, blue: 0.212, alpha: 1.0)
        }
    }

    var saveButtonTextColor: NSColor {
        switch self {
        case .light, .keepYellow:
            return NSColor.white
        case .dark:
            return NSColor(srgbRed: 0.118, green: 0.118, blue: 0.118, alpha: 1.0)
        }
    }

    var appearance: NSAppearance {
        switch self {
        case .light, .keepYellow:
            return NSAppearance(named: .aqua)!
        case .dark:
            return NSAppearance(named: .darkAqua)!
        }
    }
}

// MARK: - 快捷键配置结构
struct ShortcutConfig: Equatable {
    var keyCode: UInt32
    var carbonModifiers: UInt32
    var displayString: String

    /// 哨兵 keyCode：表示“连按两次修饰键”类快捷键（carbonModifiers 指明是哪个修饰键）。
    /// 选用超出物理键码范围的值，保证与普通组合键的持久化格式完全兼容。
    static let doubleTapKeyCode: UInt32 = 0xFFFF

    /// 是否为“连按两次修饰键”类快捷键（需走 CGEventTap，依赖输入监控权限）
    var isDoubleTap: Bool { keyCode == Self.doubleTapKeyCode }

    static let doubleTapCommand = ShortcutConfig(
        keyCode: doubleTapKeyCode,
        carbonModifiers: UInt32(cmdKey),
        displayString: "⌘ ⌘ 连按两次"
    )

    static let doubleTapOption = ShortcutConfig(
        keyCode: doubleTapKeyCode,
        carbonModifiers: UInt32(optionKey),
        displayString: "⌥ ⌥ 连按两次"
    )

    static let defaultShortcut = ShortcutConfig(
        keyCode: UInt32(kVK_Space),
        carbonModifiers: UInt32(optionKey),
        displayString: "⌥ Space"
    )

    static let presets: [ShortcutConfig] = [
        ShortcutConfig(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(optionKey), displayString: "⌥ Space (默认)"),
        ShortcutConfig(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(controlKey), displayString: "⌃ Space"),
        ShortcutConfig(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(shiftKey | optionKey), displayString: "⇧ ⌥ Space"),
        ShortcutConfig(keyCode: UInt32(kVK_ANSI_K), carbonModifiers: UInt32(optionKey), displayString: "⌥ K"),
        ShortcutConfig(keyCode: UInt32(kVK_ANSI_K), carbonModifiers: UInt32(cmdKey | shiftKey), displayString: "⌘ ⇧ K"),
        doubleTapCommand,
        doubleTapOption
    ]
}

// MARK: - 全局设置管理器
final class SettingsManager {
    static let shared = SettingsManager()

    private let kThemeKey = "AppSetting_Theme"
    private let kOpacityKey = "AppSetting_PanelOpacity"
    private let kShowMenuBarKey = "AppSetting_ShowMenuBar"
    private let kShowOpenKeepButtonKey = "AppSetting_ShowOpenKeepButton"
    private let kPanelWidthKey = "AppSetting_PanelWidth"
    private let kPanelHeightKey = "AppSetting_PanelHeight"
    private let kShortcutKeyCode = "AppSetting_ShortcutKeyCode"
    private let kShortcutModifiers = "AppSetting_ShortcutModifiers"
    private let kShortcutDisplay = "AppSetting_ShortcutDisplay"

    static let themeChangedNotification = Notification.Name("KeepCaptureThemeChanged")
    static let opacityChangedNotification = Notification.Name("KeepCaptureOpacityChanged")
    static let shortcutChangedNotification = Notification.Name("KeepCaptureShortcutChanged")
    static let menuBarVisibilityChangedNotification = Notification.Name("KeepCaptureMenuBarVisibilityChanged")
    static let openKeepButtonVisibilityChangedNotification = Notification.Name("KeepCaptureOpenKeepButtonVisibilityChanged")

    private init() {}

    // 1. 当前主题
    var currentTheme: AppTheme {
        get {
            if let saved = UserDefaults.standard.string(forKey: kThemeKey),
               let theme = AppTheme(rawValue: saved) {
                return theme
            }
            return .light
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: kThemeKey)
            NotificationCenter.default.post(name: SettingsManager.themeChangedNotification, object: newValue)
        }
    }

    // 2. 浮窗透明度 (0.40 ~ 1.00，默认 1.00)
    var panelOpacity: Double {
        get {
            if UserDefaults.standard.object(forKey: kOpacityKey) == nil {
                return 1.0
            }
            let val = UserDefaults.standard.double(forKey: kOpacityKey)
            return min(max(val, 0.4), 1.0)
        }
        set {
            let clamped = min(max(newValue, 0.4), 1.0)
            UserDefaults.standard.set(clamped, forKey: kOpacityKey)
            NotificationCenter.default.post(name: SettingsManager.opacityChangedNotification, object: clamped)
        }
    }

    // 3. 是否在菜单栏显示图标
    var showMenuBarIcon: Bool {
        get {
            if UserDefaults.standard.object(forKey: kShowMenuBarKey) == nil {
                return true // 默认显示
            }
            return UserDefaults.standard.bool(forKey: kShowMenuBarKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: kShowMenuBarKey)
            NotificationCenter.default.post(name: SettingsManager.menuBarVisibilityChangedNotification, object: newValue)
        }
    }

    // 4. 是否在浮窗显示“在浏览器打开 Google Keep”小按钮
    var showOpenKeepButton: Bool {
        get {
            if UserDefaults.standard.object(forKey: kShowOpenKeepButtonKey) == nil {
                return true // 默认显示
            }
            return UserDefaults.standard.bool(forKey: kShowOpenKeepButtonKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: kShowOpenKeepButtonKey)
            NotificationCenter.default.post(name: SettingsManager.openKeepButtonVisibilityChangedNotification, object: newValue)
        }
    }

    // 3. 当前全局快捷键
    var currentShortcut: ShortcutConfig {
        get {
            if UserDefaults.standard.object(forKey: kShortcutKeyCode) == nil {
                return ShortcutConfig.defaultShortcut
            }
            let code = UInt32(UserDefaults.standard.integer(forKey: kShortcutKeyCode))
            let mods = UInt32(UserDefaults.standard.integer(forKey: kShortcutModifiers))
            let display = UserDefaults.standard.string(forKey: kShortcutDisplay) ?? "⌥ Space"
            return ShortcutConfig(keyCode: code, carbonModifiers: mods, displayString: display)
        }
        set {
            UserDefaults.standard.set(Int(newValue.keyCode), forKey: kShortcutKeyCode)
            UserDefaults.standard.set(Int(newValue.carbonModifiers), forKey: kShortcutModifiers)
            UserDefaults.standard.set(newValue.displayString, forKey: kShortcutDisplay)
            NotificationCenter.default.post(name: SettingsManager.shortcutChangedNotification, object: newValue)
        }
    }

    // 5. 记住浮窗尺寸（默认 480 × 240）
    static let defaultPanelSize = NSSize(width: 480, height: 240)

    var panelSize: NSSize {
        get {
            let w = UserDefaults.standard.double(forKey: kPanelWidthKey)
            let h = UserDefaults.standard.double(forKey: kPanelHeightKey)
            guard w >= 340, h >= 180 else {
                return Self.defaultPanelSize
            }
            return NSSize(width: min(w, 1200), height: min(h, 900))
        }
        set {
            let clampedW = min(max(newValue.width, 340), 1200)
            let clampedH = min(max(newValue.height, 180), 900)
            UserDefaults.standard.set(clampedW, forKey: kPanelWidthKey)
            UserDefaults.standard.set(clampedH, forKey: kPanelHeightKey)
        }
    }

    // 6. 开机自动启动（直接与 macOS 原生 SMAppService 登录项同步）
    var launchAtLogin: Bool {
        get {
            return SMAppService.mainApp.status == .enabled
        }
        set {
            do {
                if newValue {
                    if SMAppService.mainApp.status != .enabled {
                        try SMAppService.mainApp.register()
                    }
                } else {
                    if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
                        try SMAppService.mainApp.unregister()
                    }
                }
            } catch {
                NSLog("[SettingsManager] 更新开机自启失败: %@", error.localizedDescription)
            }
        }
    }

    // 重置所有设置为默认
    func resetToDefaults() {
        currentTheme = .light
        panelOpacity = 1.0
        showMenuBarIcon = true
        showOpenKeepButton = true
        launchAtLogin = false
        panelSize = Self.defaultPanelSize
        currentShortcut = ShortcutConfig.defaultShortcut
    }
}
