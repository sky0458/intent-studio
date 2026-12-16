import Foundation
import StudioCore

/// Explicit local command-line actions. They don't activate the GUI or guess the user's default store.
@MainActor
public enum StudioCommand {
    public static func run(arguments args: [String]) throws -> Bool {
        let fm = FileManager.default
        let usage = StudioError.invalid("""
            IntentStudio --create-example <new-workspace>
            IntentStudio --create-collaboration-example <new-workspace>
            IntentStudio --workspace <workspace> [--export-all <new-folder>]
            IntentStudio --workspace <workspace> --export-version <revision-uuid> <new-folder>
            IntentStudio --workspace <workspace> --export-handoff <handoff-uuid> <new-folder>
            """)
        if args.first == "--create-example" || args.first == "--create-collaboration-example" {
            guard args.count == 2 else { throw usage }
            let root = URL(filePath: args[1], directoryHint: .isDirectory)
            guard !fm.fileExists(atPath: root.path) else { throw StudioError.invalid("示例必须使用全新的目录。") }
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let revision = try createExample(root)
            if args.first == "--create-collaboration-example" {
                print(revision.uuidString + " " + (try createCollaborationExample(root, from: revision).uuidString))
            } else { print(revision.uuidString) }
            return true
        }
        if args.contains("--workspace"), args.last == "--workspace" { throw usage }
        let modes = ["--export-version", "--export-all", "--export-handoff"]
        guard !Set(args).isDisjoint(with: modes) else { return false }
        guard args.first == "--workspace", args.count >= 4 else { throw usage }
        let root = URL(filePath: args[1], directoryHint: .isDirectory)
        guard fm.fileExists(atPath: root.appending(path: "workspace.sqlite").path) else { throw StudioError.missing }
        let id: UUID?
        let output: String
        if ["--export-version", "--export-handoff"].contains(args[2]), args.count == 5, let uuid = UUID(uuidString: args[3]) {
            id = uuid
            output = args[4]
        } else if args[2] == "--export-all", args.count == 4 {
            id = nil
            output = args[3]
        } else { throw usage }
        let session = try StudioStore(root: root)
        let target = URL(filePath: output, directoryHint: .isDirectory)
        if args[2] == "--export-handoff", let id {
            try session.handoffArchive(id).write(to: target)
        } else {
            try session.export(revisionID: id).write(to: target)
        }
        return true
    }

    /// A reproducible introductory workspace; the empty personal workspace is never seeded automatically.
    private static func createExample(_ root: URL) throws -> UUID {
        let model = try StudioSession(root: root)
        try model.createIntent("给书单增加搜索", project: nil, newProject: "示例 · 阅读助手")
        let files = model.store.files
        let a = try model.register(files.prepareText("按书名查找。"), title: "检索规则", source: "访谈", update: nil)
        try model.attach(a)
        model.edit { content in
            content.draft = "输入书名，列出命中的图书。"
            content.prompt = "请审查书名匹配的边界。"
            var note = ContextNote()
            note.title = "讨论"
            note.body = "搜索范围限于当前书架。"
            content.notes = [note]
            var decision = Decision()
            decision.text = "仅在本地查询"
            decision.reason = "支持离线阅读"
            decision.status = .accepted
            content.decisions = [decision]
        }
        model.editReason("记录最初的检索范围")
        try model.commit()
        guard let first = model.history.first else { throw StudioError.missing }
        try model.baseline(first)
        let b = try model.register(files.prepareText("按书名或作者查找。"), title: "", source: "补充", update: a)
        let extra = try model.register(files.prepareText("不区分大小写。"), title: "英文规则", source: "讨论", update: nil)
        try model.attach(b)
        try model.attach(extra)
        model.edit { content in
            content.draft = "按书名或作者查询，忽略大小写。"
            content.prompt = "请检查作者查询和英文大小写。"
        }
        model.editReason("补充作者检索和英文规则")
        try model.commit()
        model.edit { $0.draft += "\n待确认：是否支持标签？" }
        try model.flush()
        return first.id
    }

    private static func createCollaborationExample(_ root: URL, from id: UUID) throws -> UUID {
        let model = try StudioSession(root: root)
        let revision = try model.store.revision(id)
        var plan = HandoffPlan(revision: revision)
        plan.purpose = .review
        plan.focus = "检查空字符串和特殊符号"
        plan.materials[0].includeText = true
        plan.materials[0].includeOriginal = true
        let preview = try model.store.prepareHandoff(id, plan: plan)
        try model.archive(preview)
        var input = ReceiptInput()
        input.source = "合成验收 · 未调用外部服务"
        input.sentInput = .changedText
        input.sentText = "合成样例：只提供书名，不提供作者。\n"
        input.result = "建议加入空字符串用例。\n此回复是合成样例。"
        let receipt = try model.record(runID: preview.run.id, input: input)
        let inserted = try model.adopt(result: receipt, title: "回归建议", excerpt: "建议加入空字符串用例。", selected: false)
        let duplicate = try model.adopt(result: receipt, title: "不应重复", excerpt: "建议加入空字符串用例。", selected: false)
        guard inserted, !duplicate else { throw StudioError.damaged("示例结果回流") }
        return preview.run.id
    }
}
