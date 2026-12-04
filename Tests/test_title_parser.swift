import Foundation

@main
struct TestTitleParser {
    static func main() {
        print("==> 正在执行标题/正文拆分规则全边界单元测试...")

        // 1. 纯空白与空字符串
        assertEqual(NoteContentParser.parse(""), title: "", body: "", hasRange: false, label: "空字符串")
        assertEqual(NoteContentParser.parse("   \n\t  \n "), title: "", body: "", hasRange: false, label: "纯空白多行")

        // 2. 单行无换行 -> 全部作为正文
        assertEqual(NoteContentParser.parse("晚上买牛奶"), title: "", body: "晚上买牛奶", hasRange: false, label: "普通单行")
        assertEqual(NoteContentParser.parse("  单行带缩进"), title: "", body: "  单行带缩进", hasRange: false, label: "单行带前导空格")

        // 3. 首行输入文字后回车换行（即使尚未输入正文） -> 首行即刻成为标题，正文为空
        let trailingSingle = NoteContentParser.parse("晚上买牛奶\n")
        assertEqual(trailingSingle, title: "晚上买牛奶", body: "", hasRange: true, label: "首行回车即刻变标题")
        assert(trailingSingle.titleUTF16Range == NSRange(location: 0, length: 5), "首行回车标题 Range 不匹配")

        let trailingMulti = NoteContentParser.parse("晚上买牛奶\n\n   \n\t")
        assertEqual(trailingMulti, title: "晚上买牛奶", body: "", hasRange: true, label: "首行回车加多空行")
        assert(trailingMulti.titleUTF16Range == NSRange(location: 0, length: 5), "首行多空行标题 Range 不匹配")

        let trailingCRLF = NoteContentParser.parse("晚上买牛奶\r\n\r\n")
        assertEqual(trailingCRLF, title: "晚上买牛奶", body: "", hasRange: true, label: "CRLF 首行回车")
        assert(trailingCRLF.titleUTF16Range == NSRange(location: 0, length: 5), "CRLF 首行回车标题 Range 不匹配")

        // 4. 首行留空 -> 显式无标题纯正文，裁剪开头纯空行
        assertEqual(NoteContentParser.parse("\n纯正文内容"), title: "", body: "纯正文内容", hasRange: false, label: "首行留空单行正文")
        assertEqual(NoteContentParser.parse("   \n\n第一段\n第二段"), title: "", body: "第一段\n第二段", hasRange: false, label: "首行留空多行正文")

        // 5. 标准标题 + 正文
        let std = NoteContentParser.parse("会议纪要\n1. 确认需求\n2. 排期评估")
        assertEqual(std, title: "会议纪要", body: "1. 确认需求\n2. 排期评估", hasRange: true, label: "标准标题+多行正文")
        assert(std.titleUTF16Range == NSRange(location: 0, length: 4), "标准标题 UTF-16 Range 不匹配: \(String(describing: std.titleUTF16Range))")

        // 6. 标题与正文间有额外空行 -> 裁剪紧跟标题的纯空行，但保留正文首行缩进
        let spaced = NoteContentParser.parse("周报要点\n\n   \n  - 完成标题拆分\n  - 验证动态预览")
        assertEqual(spaced, title: "周报要点", body: "  - 完成标题拆分\n  - 验证动态预览", hasRange: true, label: "标题与正文间含空行且保留缩进")
        assert(spaced.titleUTF16Range == NSRange(location: 0, length: 4), "带空行标题 Range 不匹配")

        // 7. Emoji 与 CRLF 的 UTF-16 范围精确性
        let emojiText = "🚀 发布计划\r\n上线验证"
        let emojiParsed = NoteContentParser.parse(emojiText)
        assertEqual(emojiParsed, title: "🚀 发布计划", body: "上线验证", hasRange: true, label: "Emoji + CRLF 拆分")
        // 🚀 在 UTF-16 中占 2 个码元，加上空格(1) + 4个汉字 = 7
        assert(emojiParsed.titleUTF16Range == NSRange(location: 0, length: 7), "Emoji 标题 UTF-16 Range 应为 7，实际为 \(String(describing: emojiParsed.titleUTF16Range))")

        print("==> 所有标题/正文拆分单元测试全部通过！✅")
    }

    private static func assertEqual(
        _ parsed: ParsedNoteContent,
        title: String,
        body: String,
        hasRange: Bool,
        label: String
    ) {
        assert(parsed.title == title, "[\(label)] 标题不匹配：期望 '\(title)'，实际 '\(parsed.title)'")
        assert(parsed.body == body, "[\(label)] 正文不匹配：期望 '\(body)'，实际 '\(parsed.body)'")
        assert((parsed.titleUTF16Range != nil) == hasRange, "[\(label)] titleUTF16Range 存在性不匹配")
        print("✓ \(label)")
    }
}
