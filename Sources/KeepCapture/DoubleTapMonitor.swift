import AppKit
import ApplicationServices
import CoreGraphics

/// 「连按两次修饰键」全局监听器（⌘⌘ / ⌥⌥）
///
/// Carbon `RegisterEventHotKey` 无法监听单独的修饰键，因此这里使用只读（listenOnly）的 CGEventTap：
/// - 监听 flagsChanged 识别修饰键的按下/松开时序；
/// - 同时监听 keyDown / 鼠标点击 / 滚轮，用于打断连击（避免 ⌘C→⌘V、⌘+点击 等被误判）。
/// 监听 keyDown 需要用户授予「输入监控」（或「辅助功能」）权限；未授权时会自动轮询，授权后即时生效。
final class DoubleTapMonitor {
    static let stateChangedNotification = Notification.Name("KeepCaptureDoubleTapStateChanged")

    enum Modifier {
        case command
        case option

        var flag: CGEventFlags {
            switch self {
            case .command: return .maskCommand
            case .option: return .maskAlternate
            }
        }
    }

    /// 触发回调（主线程）
    var onTriggered: (() -> Void)?

    /// 事件监听是否已成功安装（false 且 target != nil 即表示正在等待授权）
    private(set) var isActive = false
    private(set) var target: Modifier?

    // 时序阈值：单次按住不超过 0.3s；两次之间（第一次松开 → 第二次按下）不超过 0.35s
    private let maxHoldDuration: TimeInterval = 0.30
    private let maxGapDuration: TimeInterval = 0.35

    private enum State {
        case idle
        case firstDown(TimeInterval)
        case firstUp(TimeInterval)
        case secondDown(TimeInterval)
    }

    private var state: State = .idle
    private var lastFlags: CGEventFlags = []

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var retryTimer: Timer?
    private var hasRequestedAccess = false

    private static let relevantMask: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn]

    /// 是否已具备全局键盘监听权限
    static var hasPermission: Bool {
        return CGPreflightListenEventAccess() || AXIsProcessTrusted()
    }

    /// 打开「系统设置 → 隐私与安全性 → 输入监控」
    static func openInputMonitoringSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - 生命周期

    func start(modifier: Modifier) {
        stop()
        target = modifier
        if !installTap() {
            requestPermissionIfNeeded()
            startRetryTimer()
        }
        notifyStateChanged()
    }

    func stop() {
        retryTimer?.invalidate()
        retryTimer = nil
        removeTap()
        target = nil
        resetState()
        notifyStateChanged()
    }

    private func notifyStateChanged() {
        NotificationCenter.default.post(name: Self.stateChangedNotification, object: self)
    }

    // MARK: - EventTap 安装

    private func installTap() -> Bool {
        guard target != nil, tap == nil else { return tap != nil }
        guard Self.hasPermission else { return false }

        let types: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            if let refcon = refcon {
                let monitor = Unmanaged<DoubleTapMonitor>.fromOpaque(refcon).takeUnretainedValue()
                monitor.handle(type: type, event: event)
            }
            return Unmanaged.passUnretained(event)
        }

        guard let newTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            NSLog("[DoubleTapMonitor] 创建 EventTap 失败（可能缺少输入监控权限）")
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)

        tap = newTap
        runLoopSource = source
        isActive = true
        resetState()
        NSLog("[DoubleTapMonitor] 已开始监听连按两次修饰键")
        return true
    }

    private func removeTap() {
        if let tap = tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        tap = nil
        runLoopSource = nil
        isActive = false
    }

    private func requestPermissionIfNeeded() {
        guard !hasRequestedAccess, !Self.hasPermission else { return }
        hasRequestedAccess = true
        // 首次调用会弹出系统授权提示，并将本应用加入「输入监控」列表
        _ = CGRequestListenEventAccess()
    }

    private func startRetryTimer() {
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] timer in
            guard let self = self else { timer.invalidate(); return }
            if self.installTap() {
                timer.invalidate()
                self.retryTimer = nil
                self.notifyStateChanged()
            }
        }
    }

    // MARK: - 连击状态机

    private func resetState() {
        state = .idle
        lastFlags = []
    }

    private func handle(type: CGEventType, event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap = tap { CGEvent.tapEnable(tap: tap, enable: true) }
            resetState()
        case .flagsChanged:
            handleFlagsChanged(event.flags.intersection(Self.relevantMask))
        default:
            // 任何普通按键 / 鼠标点击 / 滚轮都会打断连击
            state = .idle
        }
    }

    private func handleFlagsChanged(_ flags: CGEventFlags) {
        guard let targetFlag = target?.flag else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let isPress = lastFlags.isEmpty && flags == targetFlag
        let isRelease = lastFlags == targetFlag && flags.isEmpty
        lastFlags = flags

        if isPress {
            if case .firstUp(let upTime) = state, now - upTime <= maxGapDuration {
                state = .secondDown(now)
            } else {
                state = .firstDown(now)
            }
        } else if isRelease {
            switch state {
            case .firstDown(let downTime) where now - downTime <= maxHoldDuration:
                state = .firstUp(now)
            case .secondDown(let downTime) where now - downTime <= maxHoldDuration:
                state = .idle
                DispatchQueue.main.async { [weak self] in
                    self?.onTriggered?()
                }
            default:
                state = .idle
            }
        } else {
            // 混入其他修饰键或非目标修饰键变化，直接重置
            state = .idle
        }
    }

    deinit {
        retryTimer?.invalidate()
        removeTap()
    }
}
