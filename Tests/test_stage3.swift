import Foundation
import AppKit

@main
struct TestStage3 {
    static func main() {
        print("==> 正在执行 Stage 3 自动化测试与完整 AppleScript 语法验证...")

        // 1. 测试 AppleScript 完整脚本静态语法编译
        let sampleBase64 = Data("这是一条包含中文、换行\n以及引号 \"Hello\" 的测试文本".utf8).base64EncodedString()
        let scriptSource = AppleScriptKeepService.generateChromeScript(base64Text: sampleBase64)
        
        if let script = NSAppleScript(source: scriptSource) {
            var errorInfo: NSDictionary?
            let compiled = script.compileAndReturnError(&errorInfo)
            if compiled {
                print("✓ 完整 Chrome AppleScript 脚本语法编译验证 100% 通过！")
            } else {
                fatalError("AppleScript 语法编译失败: \(String(describing: errorInfo))")
            }
        } else {
            fatalError("无法初始化 NSAppleScript")
        }

        // 2. 测试 Base64 双向编解码与中文字符保真度
        let originalText = """
        【灵感测试】Keep Capture 深度测试
        1. 第一行：包含双引号 "引用" 与单引号 '单引'
        2. 第二行：特殊符号 \\ 反斜杠 & 路径 /usr/local/bin
        3. 第三行：Emoji 表情 🚀💡🔥🎯
        4. 第四行：多行空行

        5. 第五行：测试结束。
        """
        let b64 = Data(originalText.utf8).base64EncodedString()
        guard let decodedData = Data(base64Encoded: b64),
              let decodedText = String(data: decodedData, encoding: .utf8) else {
            fatalError("Base64 编解码失败")
        }
        assert(decodedText == originalText, "文本经 Base64 还原后与原始文本不一致！")
        print("✓ 中文、特殊字符、Emoji、多行换行 Base64 保真还原测试通过")

        // 3. 测试空内容过滤
        var emptyTested = false
        AppleScriptKeepService.shared.saveNote(text: "  \n\t  ") { result in
            switch result {
            case .failure(let err):
                if case .emptyContent = err {
                    print("✓ 空内容校验成功拦截：\(err.localizedDescription)")
                    emptyTested = true
                }
            case .success:
                fatalError("空内容不应成功")
            }
        }
        assert(emptyTested, "空内容拦截未生效")

        print("==> 所有 Stage 3 自动化验证全部通过！✅")
    }
}
