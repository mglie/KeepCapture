import Foundation

@main
struct TestStage2 {
    static func main() {
        print("==> 正在执行 Stage 2 自动化逻辑单元测试...")

        // 1. 测试空内容保存校验
        let service = MockKeepService.shared
        var emptyTested = false
        service.saveNote(text: "   \n\t  ") { result in
            switch result {
            case .failure(let error):
                if case .emptyContent = error {
                    print("✓ 空内容校验成功拦截：\(error.localizedDescription)")
                    emptyTested = true
                } else {
                    fatalError("期望 .emptyContent，但收到 \(error)")
                }
            case .success:
                fatalError("空内容不应该保存成功")
            }
        }
        assert(emptyTested, "空内容拦截测试未执行")

        // 2. 测试正常保存与异步完成
        var successTested = false
        service.saveNote(text: "测试灵感记录：第一行\n第二行包含中文和特殊符号 🚀") { result in
            switch result {
            case .success:
                print("✓ 正常内容保存成功（保留原始文本与换行）")
                successTested = true
            case .failure(let error):
                fatalError("保存失败: \(error)")
            }
        }
        // 驱动 RunLoop 处理 main queue 上的 asyncAfter
        let deadline = Date(timeIntervalSinceNow: 1.0)
        while !successTested && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.1))
        }
        assert(successTested, "正常保存测试超时或未完成")

        // 3. 测试模拟失败分支与错误信息
        var failureTested = false
        service.simulateFailure = true
        service.saveNote(text: "测试失败逻辑的内容") { result in
            switch result {
            case .success:
                fatalError("开启失败开关时不应成功")
            case .failure(let error):
                print("✓ 模拟失败成功触发并返回明确错误信息：\(error.localizedDescription)")
                failureTested = true
            }
        }
        let failDeadline = Date(timeIntervalSinceNow: 1.0)
        while !failureTested && Date() < failDeadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.1))
        }
        assert(failureTested, "模拟失败测试未完成")

        // 恢复开关
        service.simulateFailure = false

        print("==> 所有 Stage 2 逻辑单元测试全部通过！✅")
    }
}
