import AppKit

let app = NSApplication.shared

if CommandLine.arguments.contains("--self-test") {
    app.setActivationPolicy(.prohibited)
    WebKitKeepService.shared.runSelfTest { ok, msg in
        print("[SELF-TEST] \(ok ? "PASS" : "FAIL"): \(msg)")
        fflush(stdout)
        exit(ok ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 25.0) {
        print("[SELF-TEST] FAIL: Timeout")
        fflush(stdout)
        exit(2)
    }
    app.run()
} else {
    let delegate = AppDelegate()
    app.delegate = delegate

    // 设置为 accessory 辅助应用模式（不在 Dock 栏显示大图标，无缝融入后台）
    app.setActivationPolicy(.accessory)

    app.run()
}
