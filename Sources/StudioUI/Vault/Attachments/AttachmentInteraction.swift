import AppKit
import MarkdownEngine
import Combine
import StudioCore

extension MarkdownLinkEvent {
    var reference: MarkdownReference { .init(href: href, label: label, image: image) }
    var presentationReference: PresentationReference {
        .init(range: range, target: href, label: label, kind: image ? "image" : "link")
    }
    var isVaultAttachment: Bool { href.hasPrefix("../../") }
    var title: String {
        if !label.isEmpty { return label }
        return href.split(separator: "/").last.flatMap { String($0).removingPercentEncoding } ?? href
    }
}

struct AttachmentPreviewRequest: Identifiable {
    let id = UUID()
    let links: [MarkdownLinkEvent]
    let start: Int
}

@MainActor final class AttachmentInteraction: NSObject, ObservableObject, NSDraggingSource {
    let provider: VaultVisibleImages
    let vault: VaultStore
    let demand: VaultDemand
    let part: VaultDocument
    let version: PromptVersion?
    let selection: UUID
    weak var session: VaultSession?
    private weak var editor: NSTextView?
    private var active = true
    private var pendingIO: Task<Void, Never>?
    private var pendingReconcile: Task<Void, Never>?
    private var persist: Task<Void, Never>?
    private var resizeStart: AttachmentPresentation??
    private var dragging: (editor: NSTextView, links: [MarkdownLinkEvent], source: String)?
    private(set) var available = false
    @Published var preview: AttachmentPreviewRequest?

    init(vault: VaultStore, demand: VaultDemand, part: VaultDocument, version: PromptVersion?,
         selection: UUID, session: VaultSession, defaultSize: AttachmentDisplayMode) {
        self.provider = VaultVisibleImages(vault: vault, demand: demand)
        self.vault = vault; self.demand = demand; self.part = part
        self.version = version; self.selection = selection; self.session = session
        provider.setDefault(defaultSize)
    }

    var current: Bool { active && session?.selectionID == selection }
    var canModify: Bool { current && version == nil && editor?.isEditable == true }

    func mount(_ editor: NSTextView) {
        guard self.editor !== editor else { return }
        self.editor = editor
        provider.mount(editor)
    }

    func load(_ source: String) async {
        active = true
        provider.resume()
        let vault = self.vault, demand = self.demand, part = self.part, version = self.version
        let work = Task.detached {
            try Task.checkCancellation()
            return try vault.presentation(in: demand, document: part, history: version)
        }
        let stored = await withTaskCancellationHandler { try? await work.value } onCancel: { work.cancel() }
        guard current, !Task.isCancelled else { return }
        let text = editor?.string ?? source
        available = true
        if let stored, !stored.entries.isEmpty {
            provider.reconcile(text, saved: stored)
            if stored.entries.contains(where: { $0.kind.hasPrefix("block:") && $0.presentation.collapsed }) {
                refreshViewport(changed: NSRange(location: 0, length: text.utf16.count))
            } else { refreshViewport() }
        }
    }

    func stop() {
        active = false
        pendingIO?.cancel(); pendingIO = nil
        pendingReconcile?.cancel(); pendingReconcile = nil
        provider.unmount()
        if let editor { MarkdownEditorAccess.clearInteractiveObjects(in: editor) }
        preview = nil
        dragging = nil
        if resizeStart != nil { resizeStart = nil }
    }

    func changed(_ source: String) {
        guard available, current, provider.hasPresentationHistory else { return }
        pendingReconcile?.cancel()
        pendingReconcile = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled, let self, current,
                  editor?.string.utf8.elementsEqual(source.utf8) == true else { return }
            let work = Task.detached { VaultVisibleImages.references(source) }
            let refs = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, current, editor?.string.utf8.elementsEqual(source.utf8) == true else { return }
            provider.reconcile(source, references: refs)
            persistOverrides()
            refreshViewport()
        }
    }

    func updateDefault(_ mode: AttachmentDisplayMode) {
        guard provider.defaultSize != mode else { return }
        provider.setDefault(mode)
        refreshViewport()
    }

    func action(_ title: String, _ icon: String? = nil, active: Bool = false, enabled: Bool = true,
                _ body: @escaping (AttachmentInteraction) -> Void) -> MarkdownObjectAction {
        guard enabled else { return .init(title, icon: icon, active: active) }
        return MarkdownObjectAction(title, icon: icon, active: active, perform: { [weak self] in
            guard let self, current else { return }
            body(self)
        })
    }

    func routing() -> MarkdownObjectHost {
        var host = MarkdownObjectHost()
        host.command = { [weak self] command, references, editor, board in self?.perform(command, references, in: editor, board: board) }
        host.menu = { [weak self] links, view in self?.menu(links, in: view) ?? [] }
        host.toolbar = { [weak self] link, view in self?.toolbar(link, in: view) ?? [] }
        host.blockToolbar = { [weak self] block, view in self?.blockToolbar(block, in: view) ?? [] }
        host.resize = { [weak self] link, width, finished, view in self?.resize(link, width: width, ended: finished, in: view) }
        host.drag = { [weak self] links, event, view in self?.beginDrag(links, event: event, view: view) ?? false }
        host.canGroup = { first, next in first.isVaultAttachment && next.isVaultAttachment || first == next }
        return host
    }

    func menu(_ links: [MarkdownLinkEvent], in view: NSTextView) -> [MarkdownObjectAction] {
        guard let link = links.first else { return [] }
        let edit = view.isEditable && version == nil
        if !links.allSatisfy(\.isVaultAttachment) {
            var result = [
                action("打开链接", "arrow.up.right") { $0.openExternal(link.href) },
                action("复制目标地址", "link") { _ in AttachmentClipboard.copyText(link.href, to: .general) },
                action("复制 Markdown 引用", "doc.on.doc") { $0.copyMarkdown(links, in: view) },
            ]
            if edit {
                result += [action("编辑 Markdown 源码", "chevron.left.forwardslash.chevron.right") { _ in MarkdownEditorAccess.editObjectSource(link, in: view) },
                           action("编辑链接标题及地址", "square.and.pencil") { $0.rename(link, in: view, allowURL: true) },
                           action("移除链接并保留文字", "link.badge.plus") { $0.replace(link, with: link.label, in: view, actionName: "移除链接") }]
            }
            return result
        }
        let available = links.allSatisfy { provider.originalAvailable($0) }
        let preview = previewAction(for: link)
        var result = [
            action(preview.title, preview.icon) { $0.showPreview(links, start: 0, in: view) },
            action(link.image ? "打开原图" : "打开原件", "arrow.up.right.square", enabled: available) { $0.session?.openMarkdown(link.reference, selection: $0.selection) },
            action(links.allSatisfy(\.image) ? "复制图片" : "复制所选附件", "doc.on.doc", enabled: available) { $0.copy(links, in: view, board: .general) },
        ]
        if edit {
            result.append(action("剪切引用", "scissors", enabled: available) { $0.copy(links, in: view, board: .general, cut: true) })
        }
        result.append(.init(""))
        if links.count == 1 {
            result.append(.init("展示方式", children: presets(link, in: view,
                modes: link.image ? [.large, .medium, .small, .title] : fileModes(link)) +
                [action("恢复默认") { $0.applyStyle(nil, link: link, in: view) }]))
            if link.image {
                result.append(action("自定义显示宽度…") { $0.requestWidth(link, in: view) })
            }
            if edit {
                result += [action("编辑标题") { $0.rename(link, in: view, allowURL: false) },
                           action("编辑 Markdown 源码") { _ in MarkdownEditorAccess.editObjectSource(link, in: view) },
                           action(link.image ? "替换图片…" : "替换附件…") { $0.replaceFile(link, in: view) }]
            }
        }
        result += [.init(""),
                   action("复制 Markdown 引用", "chevron.left.forwardslash.chevron.right") { $0.copyMarkdown(links, in: view) },
                   action("复制原始文件", "doc", enabled: available) { $0.copy(links, in: view, board: .general, images: false) },
                   action("复制文件路径", enabled: available) { $0.path(links, in: view) },
                   action("在 Finder 中显示", "folder", enabled: available) { $0.session?.revealMarkdown(link.reference, selection: $0.selection) },
                   action("另存为…", "square.and.arrow.down", enabled: available) { $0.export(link) }]
        if links.count == 1 {
            result += [action("在原始材料中定位", "paperclip", enabled: available) {
                $0.session?.locateOriginalMaterial(link.reference, selection: $0.selection)
            }]
        }
        if edit { result += [.init(""), action("移除当前引用", "trash") { $0.remove(links, from: view, actionName: "移除附件引用") }] }
        return result
    }

    func toolbar(_ ref: MarkdownLinkEvent, in view: NSTextView) -> [MarkdownObjectAction] {
        if !ref.isVaultAttachment {
            return [.init(String(ref.href.prefix(90))),
                    action("打开链接", "arrow.up.right") { $0.openExternal(ref.href) },
                    action("复制地址", "doc.on.doc") { _ in AttachmentClipboard.copyText(ref.href, to: .general) },
                    .init("更多操作", icon: "ellipsis", children: menu([ref], in: view))]
        }
        let size = ref.image ? presets(ref, in: view, modes: [.large, .medium, .small, .title]) : []
        let available = provider.originalAvailable(ref)
        let preview = previewAction(for: ref)
        return size + [
            action(preview.title + " · 空格", preview.icon) { $0.showPreview([ref], start: 0, in: view) },
            action(ref.image ? "复制原图 · ⌘C" : "复制文件 · ⌘C", "doc.on.doc", enabled: available) { $0.copy([ref], in: view, board: .general) },
            action("打开原件", "arrow.up.right.square", enabled: available) { $0.session?.openMarkdown(ref.reference, selection: $0.selection) },
            .init("更多操作", icon: "ellipsis", children: menu([ref], in: view))
        ]
    }

    private func fileKind(_ link: MarkdownLinkEvent) -> AttachmentPreviewKind {
        let components = link.href.split(separator: "/")
        let group = components.dropLast().last.flatMap { VaultAttachmentGroup(rawValue: String($0)) } ?? .others
        return AttachmentPreviewKind(filename: components.last.map { String($0).removingPercentEncoding ?? String($0) } ?? "", group: group)
    }

    private func fileModes(_ link: MarkdownLinkEvent) -> [AttachmentDisplayMode] {
        [.pdf, .office, .table, .video].contains(fileKind(link)) ? [.title, .card, .preview] : [.title, .card]
    }

    private func previewAction(for link: MarkdownLinkEvent) -> (title: String, icon: String) {
        if link.image { return ("放大预览", "eye") }
        switch fileKind(link) {
        case .pdf: return ("浏览 PDF", "doc.richtext")
        case .table: return ("预览表格", "tablecells")
        case .text: return ("预览代码或文本", "chevron.left.forwardslash.chevron.right")
        case .audio: return ("音频播放器", "waveform")
        case .video: return ("视频播放器", "play.rectangle")
        default: return ("快速预览", "eye")
        }
    }

    private func presets(_ link: MarkdownLinkEvent, in view: NSTextView, modes: [AttachmentDisplayMode]) -> [MarkdownObjectAction] {
        let current = provider.style(link)?.mode ?? (link.image ? provider.defaultSize : .card)
        return modes.map { mode in
            let name = mode == .large ? "大" : mode == .medium ? "中" : mode == .small ? "小" :
                mode == .title ? "仅标题" : mode == .card ? "卡片" : "缩略预览"
            return action(name, active: mode == current) { $0.applyStyle(.init(mode), link: link, in: view) }
        }
    }

    func perform(_ command: MarkdownObjectCommand, _ links: [MarkdownLinkEvent], in view: NSTextView, board: NSPasteboard) {
        guard current, !links.isEmpty else { return }
        switch command {
        case .preview:
            if let first = links.first, first.isVaultAttachment { showPreview(links, start: 0, in: view) }
        case .copy:
            if links.allSatisfy(\.isVaultAttachment) { copy(links, in: view, board: board) }
            else { copyMarkdown(links, in: view, to: board) }
        case .cut:
            guard canModify else { return }
            if links.allSatisfy(\.isVaultAttachment) { copy(links, in: view, board: board, cut: true) }
            else if copyMarkdown(links, in: view, to: board) { remove(links, from: view, actionName: "剪切链接") }
            else { session?.error = "未能写入剪贴板，引用已保留。" }
        case .remove:
            remove(links, from: view, actionName: "移除引用")
        }
    }

    func copy(_ links: [MarkdownLinkEvent], in view: NSTextView? = nil,
              board: NSPasteboard, images: Bool = true, cut: Bool = false) {
        guard current, !links.isEmpty else { return }
        let incoming = links.map(\.reference)
        let spellings = view.flatMap { editor -> [String]? in
            let ns = editor.string as NSString
            guard links.allSatisfy({ valid($0, in: ns) }) else { return nil }
            return links.map { ns.substring(with: $0.range) }
        }
        let vault = self.vault, demand = self.demand
        let captured = view?.string
        let boardRevision = board.changeCount
        pendingIO?.cancel()
        pendingIO = Task { [weak self, weak view] in
            guard let self else { return }
            let worker = Task.detached(priority: .userInitiated) {
                try AttachmentClipboard.prepare(incoming, vault: vault, demand: demand, images: images)
            }
            do {
                let payload = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard current else { return }
                guard board.changeCount == boardRevision,
                      !cut || (view?.string.utf8.elementsEqual(captured?.utf8 ?? "".utf8) == true && canModify) else {
                    if cut { session?.error = "剪贴板或正文已变化，未剪切引用。" }
                    return
                }
                let ticket = AttachmentClipboard.Ticket(vault: vault, demand: demand, references: incoming, spellings: spellings)
                guard AttachmentClipboard.publish(payload, ticket: ticket, to: board) else { throw VaultError.invalid("无法写入剪贴板；引用已保留。") }
                if cut, let view { remove(links, from: view, actionName: "剪切附件引用") }
            } catch is CancellationError { }
            catch { if current { session?.error = error.localizedDescription } }
        }
    }

    @discardableResult
    private func copyMarkdown(_ links: [MarkdownLinkEvent], in view: NSTextView, to board: NSPasteboard = .general) -> Bool {
        let ns = view.string as NSString
        guard !links.isEmpty, links.allSatisfy({ valid($0, in: ns) }) else { return false }
        let text = links.map { ns.substring(with: $0.range) }.joined(separator: "\n")
        return AttachmentClipboard.copyText(text, to: board)
    }

    private func valid(_ link: MarkdownLinkEvent, in text: NSString) -> Bool {
        guard link.range.location >= 0, link.range.location < text.length, link.range.length <= text.length - link.range.location else { return false }
        let source = text.substring(with: link.range)
        return StandardMarkdownInspection(source).links.first.map { $0.href == link.href && $0.label == link.label && $0.image == link.image } == true
    }

    private func remove(_ links: [MarkdownLinkEvent], from view: NSTextView, actionName: String) {
        guard canModify else { return }
        let ns = view.string as NSString
        let sorted = links.sorted { $0.range.location < $1.range.location }
        guard let a = sorted.first, let z = sorted.last, sorted.allSatisfy({ valid($0, in: ns) }) else { return }
        let scope = NSUnionRange(a.range, z.range)
        let expected = ns.substring(with: scope)
        let result = NSMutableString(string: expected)
        for entry in sorted.reversed() {
            result.deleteCharacters(in: NSRange(location: entry.range.location - scope.location, length: entry.range.length))
        }
        _ = MarkdownEditorAccess.replaceObjectSource(in: view, range: scope, expected: expected,
                                                     replacement: result as String, action: actionName)
    }

    private func replace(_ link: MarkdownLinkEvent, with new: String, in view: NSTextView, actionName: String) {
        guard canModify else { return }
        let ns = view.string as NSString
        guard valid(link, in: ns) else { return }
        _ = MarkdownEditorAccess.replaceObjectSource(in: view, range: link.range, expected: ns.substring(with: link.range),
                                                     replacement: new, action: actionName)
    }

    private func rename(_ link: MarkdownLinkEvent, in view: NSTextView, allowURL: Bool) {
        let dialog = NSAlert()
        dialog.messageText = allowURL ? "编辑链接" : "编辑附件标题"
        dialog.addButton(withTitle: "确定"); dialog.addButton(withTitle: "取消")
        let title = NSTextField(string: link.label)
        let href = NSTextField(string: link.href)
        title.placeholderString = "标题"; href.placeholderString = "目标地址"
        let fields = NSStackView(views: allowURL ? [title, href] : [title])
        fields.orientation = .vertical; fields.alignment = .leading
        fields.frame = NSRect(x: 0, y: 0, width: 330, height: allowURL ? 57 : 26)
        title.widthAnchor.constraint(equalToConstant: 320).isActive = true
        if allowURL { href.widthAnchor.constraint(equalToConstant: 320).isActive = true }
        dialog.accessoryView = fields
        guard dialog.runModal() == .alertFirstButtonReturn, current else { return }
        let label = title.stringValue.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]").replacingOccurrences(of: "\n", with: " ")
        let url = href.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, url.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            session?.error = "链接地址为空或含未编码空白。可在源码中编辑。"; return
        }
        replace(link, with: "\(link.image ? "!" : "")[\(label)](\(url))", in: view, actionName: "编辑附件引用")
    }

    private func replaceFile(_ ref: MarkdownLinkEvent, in view: NSTextView) {
        let picker = NSOpenPanel()
        picker.canChooseFiles = true; picker.canChooseDirectories = false; picker.resolvesAliases = false
        if ref.image { picker.allowedContentTypes = [.image] }
        guard picker.runModal() == .OK, let url = picker.url, canModify, valid(ref, in: view.string as NSString) else { return }
        session?.startReplacement(url, range: ref.range, in: part, selection: selection)
    }

    private func path(_ links: [MarkdownLinkEvent], in view: NSTextView) {
        let vault = self.vault, demand = self.demand, board = NSPasteboard.general, revision = board.changeCount
        pendingIO?.cancel()
        pendingIO = Task { [weak self] in
            let work = Task.detached { try links.map { try vault.attachmentInfo($0.reference, demand: demand).url.path } }
            do {
                let paths = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard let self, current, !Task.isCancelled, board.changeCount == revision else { return }
                AttachmentClipboard.copyText(paths.joined(separator: "\n"), to: board)
            } catch { self?.session?.error = error.localizedDescription }
        }
    }

    private func export(_ link: MarkdownLinkEvent) {
        let picker = NSSavePanel()
        picker.canCreateDirectories = true
        picker.nameFieldStringValue = link.href.split(separator: "/").last.flatMap { String($0).removingPercentEncoding } ?? link.title
        guard picker.runModal() == .OK, let target = picker.url, current else { return }
        let vault = self.vault, demand = self.demand
        pendingIO?.cancel()
        pendingIO = Task { [weak self] in
            let work = Task.detached { _ = try vault.exportAttachment(link.reference, demand: demand, to: target) }
            do { try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() } }
            catch is CancellationError {}
            catch { if self?.current == true { self?.session?.error = error.localizedDescription } }
        }
    }

    private func openExternal(_ href: String) {
        guard let url = URL(string: href), let scheme = url.scheme?.lowercased(), ["https", "http", "mailto"].contains(scheme) else {
            session?.error = "不是受支持的外部链接。可复制地址或修改源码。"; return
        }
        NSWorkspace.shared.open(url)
    }

    func showPreview(_ selected: [MarkdownLinkEvent], start: Int, in view: NSTextView) {
        guard current, selected.indices.contains(start), selected[start].isVaultAttachment else { return }
        let selectedLink = selected[start]
        if selectedLink.image {
            let pictures = StandardMarkdownInspection(view.string).links.filter { $0.image && $0.isVaultAttachment }
            let index = pictures.firstIndex(of: selectedLink) ?? 0
            preview = AttachmentPreviewRequest(links: pictures.isEmpty ? [selectedLink] : pictures, start: index)
        } else { preview = AttachmentPreviewRequest(links: [selectedLink], start: 0) }
    }

    private func requestWidth(_ link: MarkdownLinkEvent, in view: NSTextView) {
        let dialog = NSAlert()
        dialog.messageText = "自定义显示宽度"
        dialog.informativeText = "宽度以点为单位，并受编辑器宽度与图片分辨率限制。"
        let field = NSTextField(string: "\(Int(provider.style(link)?.width ?? 360))")
        field.frame = NSRect(x: 0, y: 0, width: 150, height: 25)
        dialog.accessoryView = field
        dialog.addButton(withTitle: "应用"); dialog.addButton(withTitle: "取消")
        if dialog.runModal() == .alertFirstButtonReturn, let width = Double(field.stringValue),
           width.isFinite, width >= 40, width <= 4096 {
            applyStyle(.init(.custom, width: width), link: link, in: view)
        }
    }

    private func resize(_ link: MarkdownLinkEvent, width: CGFloat, ended: Bool, in view: NSTextView) {
        guard current, canModify else { return }
        if resizeStart == nil { resizeStart = .some(provider.style(link)) }
        let choice = AttachmentPresentation(.custom, width: width)
        if ended {
            let before = resizeStart ?? nil
            resizeStart = nil
            applyStyle(choice, link: link, in: view, register: true, previous: .some(before))
        } else {
            applyStyle(choice, link: link, in: view, register: false, transient: true)
        }
    }

    private func applyStyle(_ style: AttachmentPresentation?, link: MarkdownLinkEvent, in view: NSTextView,
                            register: Bool = true, previous: AttachmentPresentation?? = nil, transient: Bool = false) {
        guard current else { return }
        if resizeStart == nil || register { provider.reconcile(view.string) }
        let old = previous ?? provider.style(link)
        provider.set(style, for: link)
        if register, old != style, let undo = view.undoManager {
            MarkdownEditorAccess.registerObjectUndo(in: undo, name: "更改附件展示") {
                undo.registerUndo(withTarget: self) { [weak view] target in
                    MainActor.assumeIsolated {
                        if let view { target.applyStyle(old, link: link, in: view, register: true) }
                    }
                }
            }
        }
        MarkdownEditorAccess.refreshObject(link, in: view)
        if !transient { persistOverrides() }
    }

    func persistOverrides() {
        let data = provider.catalog, vault = self.vault, demand = self.demand, part = self.part, version = self.version
        persist?.cancel()
        persist = Task { [weak self] in
            let work = Task.detached {
                try Task.checkCancellation()
                try vault.savePresentation(data, in: demand, document: part, history: version)
            }
            do { try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() } }
            catch is CancellationError {}
            catch { if self?.current == true { self?.session?.error = "展示设置未保存；Markdown 未更改。\n" + error.localizedDescription } }
        }
    }

    func refreshViewport(changed: NSRange? = nil) {
        guard let editor, current else { return }
        MarkdownEditorAccess.refreshObjectViewport(in: editor, changed: changed)
    }
}

extension AttachmentInteraction {
    func pasteTicket(from board: NSPasteboard, at range: NSRange) -> Bool {
        guard canModify, session?.progress == nil, let ticket = AttachmentClipboard.recognized(on: board), let editor else { return false }
        let vault = ticket.vault, demand = ticket.demand, refs = ticket.references
        let expected = editor.string
        guard vault.root == self.vault.root, demand.project == self.demand.project else { return false }
        pendingIO?.cancel()
        pendingIO = Task { [weak self, weak editor] in
            let worker = Task.detached { try refs.map { try vault.attachmentInfo($0, demand: demand) } }
            do {
                let infos = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard let self, let editor, current, !Task.isCancelled, canModify,
                      editor.string.utf8.elementsEqual(expected.utf8) else { return }
                let entries = ticket.spellings ?? infos.map(\.attachment.markdown)
                _ = insertReferences(entries, at: range.location + range.length, in: editor, action: "粘贴附件引用")
            } catch is CancellationError {}
            catch { if self?.current == true { self?.session?.error = error.localizedDescription } }
        }
        return true
    }

    private func separated(_ entries: [String], at index: Int, of text: NSString) -> String {
        let before = index == 0 || text.character(at: index - 1) == 10 ? "" : "\n"
        let after = index < text.length && text.character(at: index) == 10 ? "" : "\n"
        return before + entries.joined(separator: "\n") + after
    }

    private func insertReferences(_ entries: [String], at index: Int, in view: NSTextView, action: String) -> Bool {
        let ns = view.string as NSString
        guard !entries.isEmpty, index >= 0, index <= ns.length else { return false }
        return MarkdownEditorAccess.replaceObjectSource(in: view, range: NSRange(location: index, length: 0), expected: "",
            replacement: separated(entries, at: index, of: ns), action: action)
    }

    /// Identical payload for the system drag session and its headless regression.
    func stageDrag(_ values: [MarkdownLinkEvent], view: NSTextView) throws -> [(MarkdownLinkEvent, NSPasteboardItem)] {
        let source = view.string
        guard current, !values.isEmpty, values.allSatisfy({ $0.isVaultAttachment && valid($0, in: source as NSString) }) else {
            throw VaultError.invalid("没有可拖拽的本地附件。")
        }
        let links = values.sorted { $0.range.location < $1.range.location }
        let files = try links.map { try vault.attachmentInfo($0.reference, demand: demand) }
        let token = AttachmentClipboard.issue(.init(vault: vault, demand: demand, references: links.map(\.reference),
            spellings: links.map { (source as NSString).substring(with: $0.range) }))
        let items = files.enumerated().map { index, info in
            let board = NSPasteboardItem()
            board.setString(info.url.absoluteString, forType: .fileURL)
            if index == 0 { board.setString(token.uuidString, forType: AttachmentClipboard.privateType) }
            return (links[index], board)
        }
        dragging = (view, links, source)
        return items
    }

    func beginDrag(_ values: [MarkdownLinkEvent], event: NSEvent, view: NSTextView) -> Bool {
        do {
            let data = try stageDrag(values, view: view)
            let point = view.convert(event.locationInWindow, from: nil)
            let items = data.enumerated().map { index, pair -> NSDraggingItem in
                let item = NSDraggingItem(pasteboardWriter: pair.1)
                let icon = NSImage(systemSymbolName: pair.0.image ? "photo.on.rectangle" : "doc", accessibilityDescription: pair.0.title)
                item.setDraggingFrame(NSRect(x: point.x - 14 - CGFloat(index) * 3, y: point.y - 14 - CGFloat(index) * 3,
                                            width: 31, height: 31), contents: icon)
                return item
            }
            view.beginDraggingSession(with: items, event: event, source: self)
            return true
        } catch {
            session?.error = error.localizedDescription
            return false
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.copy, .move] : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = nil // external copies never remove a source reference
    }

    func drop(_ sender: NSDraggingInfo, at range: NSRange, modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) -> MarkdownObjectDrop {
        guard let source = sender.draggingSource as? AttachmentInteraction else {
            let board = sender.draggingPasteboard
            guard board.availableType(from: [AttachmentClipboard.privateType]) != nil else { return .unhandled }
            return pasteTicket(from: board, at: range) ? .accepted : .rejected
        }
        guard canModify, session?.progress == nil, let editor, let transfer = source.dragging, source.current,
              transfer.editor.string.utf8.elementsEqual(transfer.source.utf8),
              range.location >= 0, range.location <= editor.string.utf16.count else {
            session?.error = "拖拽期间对应编辑器已更改或关闭，未移动附件。"
            return .rejected
        }
        guard source.vault.root == vault.root, source.demand.project == demand.project else {
            session?.error = "跨项目请先复制，再确认导入；拖拽没有改动原件或正文。"
            return .rejected
        }
        return completeDrop(transfer, from: source, into: editor, at: range, modifiers: modifiers) ? .accepted : .rejected
    }

    private func completeDrop(_ transfer: (editor: NSTextView, links: [MarkdownLinkEvent], source: String),
                              from source: AttachmentInteraction, into editor: NSTextView, at range: NSRange,
                              modifiers: NSEvent.ModifierFlags) -> Bool {
        let original = transfer.source as NSString
        let refs = transfer.links
        guard refs.allSatisfy({ source.valid($0, in: original) }) else { return false }
        let entries = refs.map { original.substring(with: $0.range) }
        let option = modifiers.contains(.option)
        if editor !== transfer.editor {
            if !option, modifiers.contains(.shift), source.canModify {
                guard let first = refs.first, let last = refs.last, range.location <= editor.string.utf16.count else { return false }
                let scope = NSUnionRange(first.range, last.range)
                let remaining = NSMutableString(string: original.substring(with: scope))
                for item in refs.reversed() {
                    remaining.deleteCharacters(in: NSRange(location: item.range.location - scope.location, length: item.range.length))
                }
                let origin = MarkdownTextMutation(range: scope, replacement: remaining as String)
                let insertion = separated(entries, at: range.location, of: editor.string as NSString)
                let receiver = MarkdownTextMutation(range: range, replacement: insertion)
                var destination = range.location + (insertion.hasPrefix("\n") ? 1 : 0)
                var moved: [(PresentationCatalog.Entry, Int)] = []
                if source.provider.hasPresentationHistory {
                    source.provider.reconcile(transfer.source)
                    let catalog = source.provider.catalog
                    for (link, spelling) in zip(refs, entries) {
                        if let old = catalog.entries.first(where: { $0.range == link.range && $0.target == link.href }) {
                            moved.append((old, destination))
                        }
                        destination += spelling.utf16.count + 1
                    }
                }
                return MarkdownEditorAccess.replaceObjectPair(left: editor, right: transfer.editor,
                    leftMutation: receiver, rightMutation: origin, canApply: { [weak self, weak source] in
                        self?.current == true && source?.current == true
                    }, applied: { [weak self, weak source, weak editor, weak originView = transfer.editor] forward in
                        guard let self, let source, let editor, let originView, !moved.isEmpty else { return }
                        let ids = Set(moved.map { $0.0.id })
                        if forward {
                            source.provider.reconcile(originView.string)
                            source.provider.discard(ids)
                            self.provider.move(moved, in: editor.string)
                        } else {
                            self.provider.reconcile(editor.string)
                            self.provider.discard(ids)
                            source.provider.move(moved.map { ($0.0, $0.0.range.location) }, in: originView.string)
                        }
                        self.persistOverrides(); source.persistOverrides()
                        self.refreshViewport(); source.refreshViewport()
                    }, blocked: { [weak self] in
                        self?.session?.error = "其中一栏已更改或关闭，未跨栏覆盖正文。"
                    })
            }
            return insertReferences(entries, at: range.location, in: editor, action: "复制附件引用")
        }
        if option { return insertReferences(entries, at: range.location, in: editor, action: "复制附件引用") }
        if refs.contains(where: { range.location >= $0.range.location && range.location <= NSMaxRange($0.range) }) { return true }
        provider.reconcile(transfer.source)
        let prior = provider.catalog
        let remainder = NSMutableString(string: transfer.source)
        let target = range.location - refs.filter { NSMaxRange($0.range) <= range.location }.reduce(0) { $0 + $1.range.length }
        for ref in refs.reversed() { remainder.deleteCharacters(in: ref.range) }
        guard target >= 0, target <= remainder.length else { return false }
        let insertion = separated(entries, at: target, of: remainder)
        remainder.insert(insertion, at: target)
        let first = min(refs.first?.range.location ?? 0, range.location)
        let last = max(refs.last.map { NSMaxRange($0.range) } ?? 0, range.location)
        let after = last + remainder.length - original.length
        guard after >= first, after <= remainder.length else { return false }
        let oldRange = NSRange(location: first, length: last - first)
        let result = MarkdownEditorAccess.replaceObjectSource(in: editor, range: oldRange, expected: original.substring(with: oldRange),
            replacement: remainder.substring(with: NSRange(location: first, length: after - first)), action: "移动附件引用")
        if result {
            var offset = target + (insertion.hasPrefix("\n") ? 1 : 0)
            var transfers: [(PresentationCatalog.Entry, Int)] = []
            for (link, snippet) in zip(refs, entries) {
                if let old = prior.entries.first(where: { $0.range == link.range && $0.target == link.href }) {
                    transfers.append((old, offset))
                }
                offset += snippet.utf16.count + 1
            }
            provider.move(transfers, in: editor.string)
            persistOverrides()
            refreshViewport()
        }
        return result
    }
}
