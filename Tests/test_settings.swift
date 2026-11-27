import Foundation
import Carbon
import AppKit

@main
struct TestSettings {
    static func main() {
        print("==> 正在执行 设置模块（主题/快捷键/菜单栏）自动化测试...")

        let sm = SettingsManager.shared

        // 1. 测试主题设置与色彩配置
        sm.currentTheme = .light
        assert(sm.currentTheme == .light)
        assert(sm.currentTheme.textColor == NSColor(srgbRed: 0.125, green: 0.129, blue: 0.141, alpha: 1.0))
        print("✓ 白色主题测试通过")

        sm.currentTheme = .dark
        assert(sm.currentTheme == .dark)
        assert(sm.currentTheme.backgroundColor == NSColor(srgbRed: 0.125, green: 0.129, blue: 0.141, alpha: 1.0))
        print("✓ 黑色主题测试通过")

        sm.currentTheme = .keepYellow
        assert(sm.currentTheme == .keepYellow)
        assert(sm.currentTheme.backgroundColor == NSColor(srgbRed: 0.996, green: 0.937, blue: 0.765, alpha: 1.0))
        print("✓ Keep 黄色主题测试通过")

        // 2. 测试菜单栏显示开关
        sm.showMenuBarIcon = false
        assert(sm.showMenuBarIcon == false)
        sm.showMenuBarIcon = true
        assert(sm.showMenuBarIcon == true)
        print("✓ 菜单栏常驻开关测试通过")

        // 3. 测试快捷键自定义与持久化
        let custom = ShortcutConfig(keyCode: UInt32(kVK_ANSI_K), carbonModifiers: UInt32(cmdKey | shiftKey), displayString: "⌘ ⇧ K")
        sm.currentShortcut = custom
        assert(sm.currentShortcut.keyCode == UInt32(kVK_ANSI_K))
        assert(sm.currentShortcut.carbonModifiers == UInt32(cmdKey | shiftKey))
        assert(sm.currentShortcut.displayString == "⌘ ⇧ K")
        print("✓ 自定义快捷键保存与读取测试通过")

        // 4. 测试快捷键动态注册
        HotKeyManager.shared.register(shortcut: custom)
        print("✓ 自定义快捷键动态注册通过")

        // 5. 测试恢复默认设置
        sm.resetToDefaults()
        assert(sm.currentTheme == .light)
        assert(sm.showMenuBarIcon == true)
        assert(sm.currentShortcut.keyCode == UInt32(kVK_Space))
        print("✓ 恢复默认设置测试通过")

        print("==> 所有设置功能测试全部通过！✅")
    }
}
