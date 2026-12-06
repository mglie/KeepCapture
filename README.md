# Keep Capture

一款轻量、原生的 **macOS** 菜单栏速记工具。通过全局快捷键随时随地唤起悬浮输入框，将灵感、文字和截图快速保存到 **Google Keep**，无需切换窗口，不打断当前工作流。

---

## 核心特性

- **全局快捷键随时唤起**：支持无边框悬浮面板，全屏应用之上也可直接呼出。内置多组预设快捷键（默认 `⌥ Space`，基于 Carbon 热键无需辅助功能权限），并支持 **连按两次 `⌘` 或 `⌥`** 快速唤起。
- **智能标题与正文解析**：输入多行内容时，首行非空并回车换行后会自动识别为笔记标题（输入框内实时加粗预览），后续内容作为正文；单行或首行留空则作为纯正文保存。
- **原生图片粘贴与上传**：在输入框直接 `⌘V` 粘贴系统截图、剪贴板图片或从访达复制的图片文件（支持 PNG、JPG、WebP、GIF、HEIC、TIFF 等），自带缩略图预览与单张移除，并可靠上传至 Google Keep。
- **内置 WebKit 后台保存与原位登录**：默认通过原生 WebKit 在后台完成保存，首次使用或登录过期时可直接在浮窗内原位登录 Google 账号。
- **个性化定制**：
  - **三种主题**：白色（Light）、黑色（Dark）、Keep 经典黄色（Yellow）
  - **浮窗外观**：支持 40%–100% 透明度调节，自动记住拖拽后的窗口尺寸
  - **便捷开关**：可配置菜单栏图标显隐、“在浏览器打开 Google Keep”按钮显隐、以及原生开机自动启动（开机时静默驻留后台不打扰）

---

## 系统要求

- **操作系统**：macOS 14.0（Sonoma）及以上
- **芯片架构**：默认编译目标为 Apple Silicon（`arm64`）；Intel Mac 用户可将 `build.sh` 中的 `-target arm64-apple-macosx14.0` 改为 `x86_64-apple-macosx14.0`
- **编译环境**：Xcode Command Line Tools（如未安装，运行 `xcode-select --install`）

---

## 编译与安装

仓库仅包含源代码，编译后即可生成标准的 `KeepCapture.app`：

```bash
# 1. 克隆仓库（或下载 ZIP 解压后进入目录）
git clone https://github.com/mglie/KeepCapture.git
cd KeepCapture

# 2. 执行编译脚本
chmod +x build.sh
./build.sh
```

编译完成后，会在项目根目录生成 `build/KeepCapture.app`：

1. 将 `build/KeepCapture.app` 拖入 **「应用程序（Applications）」** 文件夹即可正常使用。
2. 首次打开若 macOS 提示“无法验证开发者”，请**右键点击 `KeepCapture.app` → 选择「打开」**。
3. 应用以菜单栏后台模式运行（不会出现在 Dock 栏），启动后可在屏幕顶部菜单栏看到图标。

> **进阶提示（可选）**：如果使用了 `⌘⌘` / `⌥⌥` 连按快捷键，需要授予「系统设置 → 隐私与安全性 → 输入监控」权限。在钥匙串访问中创建名为 `KeepCapture Local Dev` 的本机代码签名证书（或通过环境变量 `SIGN_IDENTITY` 指定证书名），`build.sh` 会自动使用固定证书签名，避免每次重新编译后需要重新授权。

---

## 使用说明与快捷键

| 操作 | 快捷键 / 交互方式 |
| --- | --- |
| 唤起 / 收起速记浮窗 | `⌥ Space`（默认，可在设置中更改）或 **左键点击** 顶部菜单栏图标 |
| 保存笔记到 Google Keep | `⌘ Enter` |
| 取消 / 关闭浮窗 | `Esc` |
| 粘贴文字或图片附件 | `⌘ V` |
| 打开设置窗口 | 浮窗内按 `⌘ ,` 或 **右键点击** 顶部菜单栏图标 →「设置...」 |

**标题解析规则示例：**

- 输入单行文字 → 全部保存为**正文**（无标题）
- 第一行输入文字后按回车换行 → 第一行自动作为**标题**，后续内容作为**正文**
- 第一行留空再输入文字 → 自动忽略开头空行，全部作为**纯正文**保存

---

## 项目结构

```text
KeepCapture/
├── build.sh                                     # 一键编译、签名并打包 .app 的脚本
├── Package.swift                                # Swift Package 描述文件
├── Resources/
│   ├── Info.plist                               # 应用元信息与权限声明
│   ├── AppIcon.icns                             # 应用图标
│   └── keep_bulb.png                            # 界面图标资源
├── Sources/KeepCapture/
│   ├── main.swift                               # 应用入口
│   ├── AppDelegate.swift                        # 生命周期、菜单栏图标与单实例保护
│   ├── CapturePanel.swift                       # 无边框悬浮窗口与快捷键拦截
│   ├── CaptureViewController.swift              # 速记输入界面、实时标题预览与图片粘贴
│   ├── PanelWindowController.swift              # 浮窗显隐与位置尺寸管理
│   ├── KeepService.swift                        # 笔记/附件模型与标题正文解析器
│   ├── WebKitKeepService.swift                  # 基于 WebKit 的 Google Keep 后台保存与图片上传
│   ├── AppleScriptKeepService.swift             # AppleScript 备选保存实现
│   ├── LoginWindowController.swift              # 登录窗口控制器
│   ├── HotKeyManager.swift                      # 全局热键管理
│   ├── DoubleTapMonitor.swift                   # 连按两次修饰键监听（CGEventTap）
│   ├── SettingsManager.swift                    # 主题、快捷键、透明度与开机自启配置
│   └── SettingsWindowController.swift           # 设置界面
└── Tests/
    └── test_title_parser.swift                  # 标题/正文解析单元测试
```
