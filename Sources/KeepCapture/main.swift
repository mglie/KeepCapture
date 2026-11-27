import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate

// 设置为 accessory 辅助应用模式（不在 Dock 栏显示大图标，无缝融入后台）
app.setActivationPolicy(.accessory)

app.run()
