import AppKit
import MarkdownEngine
import StudioCore
import SwiftUI

enum VaultEditorMode: String, CaseIterable, Identifiable {
    case live, source, reading
    var id: String { rawValue }
    var title: String {
        switch self {
        case .live: "实时预览"
        case .source: "Markdown 源码"
        case .reading: "只读阅读"
        }
    }
    var icon: String {
        switch self {
        case .live: "text.document"
        case .source: "chevron.left.forwardslash.chevron.right"
        case .reading: "eye"
        }
    }
}

struct EditorModeMenu: View {
    let part: VaultDocument
    @Environment(VaultSession.self) private var model

    var body: some View {
        Menu {
            Picker("编辑模式", selection: Binding(get: { model.editorMode(part) }, set: { model.setEditorMode($0, for: part) })) {
                ForEach(VaultEditorMode.allCases) { mode in Label(mode.title, systemImage: mode.icon).tag(mode) }
            }
        } label: {
            Image(systemName: model.editorMode(part).icon)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("\(part.title)模式：\(model.editorMode(part).title)")
            .help("选择实时预览、Markdown 源码或只读阅读")
    }
}

/// Exactly one AppKit editor per pane. All modes render this same text view.
struct LiveMarkdownEditor: View {
    var part: VaultDocument
    var history: PromptReading?
    @Environment(VaultSession.self) private var model
    @State private var selectedLink: MarkdownLinkEvent?
    @State private var largeImage: MarkdownLinkEvent?
    @State private var visibleImages: VaultVisibleImages?
    @State private var focusSerial = 0

    var body: some View {
        let selectionID = model.selectionID
        let id = selectionID.uuidString + ":" + part.rawValue + (history.map { ":V\($0.version.number)" } ?? "")
        let saved = history?.text.value
        let buffer = model.buffer(part)
        let mode = saved == nil ? model.editorMode(part) : .reading

        surface(id: id, selectionID: selectionID, buffer: buffer, saved: saved, mode: mode)
            .task(id: id) {
                visibleImages = model.store.flatMap { vault in model.demand.map { VaultVisibleImages(vault: vault, demand: $0) } }
            }
            .sheet(isPresented: Binding(get: { largeImage != nil }, set: { if !$0 { largeImage = nil } })) {
                if let largeImage {
                    VaultLargeImagePreview(link: largeImage, selection: selectionID, edit: history == nil ? {
                        model.setEditorMode(.live, for: part)
                        model.requestCaret(largeImage.range, in: part)
                        focusSerial += 1
                    } : nil)
                }
            }
            .popover(isPresented: Binding(get: { selectedLink != nil }, set: { if !$0 { selectedLink = nil } })) {
                if let selectedLink {
                    attachmentActions(selectedLink, selection: selectionID).padding(13).frame(width: 305)
                }
            }
    }

    private func surface(id: String, selectionID: UUID, buffer: EditorBuffer,
                         saved: String?, mode: VaultEditorMode) -> NativeTextViewWrapper {
        var config = MarkdownEditorConfiguration()
        config.standardMarkdownOnly = true
        config.rawSourceMode = mode == .source
        config.spellChecking = .init(continuousSpellChecking: false, grammarChecking: false,
                                    automaticSpellingCorrection: false, automaticQuoteSubstitution: false)
        config.textInsets = .init(horizontal: 14, vertical: 12)
        config.lists.autoClosePairsEnabled = false
        config.services = MarkdownEditorServices(
            images: visibleImages as (any EmbeddedImageProvider)? ?? NoOpEmbeddedImageProvider(),
            syntaxHighlighter: NativePromptHighlight())

        let label = saved == nil ? part.title : "Prompt 历史"
        var view = NativeTextViewWrapper(
            text: Binding(get: { saved ?? model.buffer(part).text }, set: { source in
                guard saved == nil, selectionID == model.selectionID else { return }
                model.edit(source, in: part)
            }),
            configuration: config, fontName: "Helvetica Neue", fontSize: 14,
            documentId: id, isEditable: mode != .reading && model.importing != part,
            fileDrop: EditorFileDrop(action: { _, _ in mode == .reading ? .refuse : .insert },
                                     markdown: { _ in nil }, handOff: { _ in })
        )
        var host = MarkdownEditorHost()
        host.accessibilityIdentifier = "vault-editor-" + label
        host.accessibilityLabel = label
        host.mounted = { [visibleImages] view in visibleImages?.mount(view) }
        host.activate = { [selectionID] event in
            guard model.selectionID == selectionID else { return }
            if event.image { largeImage = event } else { selectedLink = event }
        }
        if saved == nil {
            host.focusSerial = focusSerial
            host.selection = MarkdownSourceSelection(serial: buffer.caretRequest, range: buffer.caret)
            host.sourceEdit = buffer.nativeEdit
            host.selected = { [selectionID] range in
                if model.selectionID == selectionID { model.setCaret(range, in: part) }
            }
            host.focused = { [selectionID] focus in
                if focus, model.selectionID == selectionID { model.focus(part) }
            }
            host.paste = { [selectionID] pasteboard, range in
                guard model.selectionID == selectionID, let files = VaultPasteboard.attachments(from: pasteboard) else { return false }
                model.startPaste(files, at: range, into: part, selection: selectionID)
                return true
            }
            host.drop = { [selectionID] urls, range in
                guard model.selectionID == selectionID, model.progress == nil else { return false }
                model.startPaste(urls.map(VaultImport.file), at: range, into: part, selection: selectionID)
                return true
            }
        }
        view.standardHost = host
        return view
    }

    private func attachmentActions(_ link: MarkdownLinkEvent, selection: UUID) -> some View {
        let reference = MarkdownReference(href: link.href, label: link.label, image: link.image)
        return VStack(alignment: .leading, spacing: 9) {
            Text(link.label.isEmpty ? link.href : link.label).font(.headline).lineLimit(2)
            HStack {
                Button("在 Finder 显示") { model.revealMarkdown(reference, selection: selection) }
                Button("打开原件…") { model.openMarkdown(reference, selection: selection) }
            }
            HStack {
                let document = history?.text.value ?? model.buffer(part).text
                Button("复制 Markdown 链接") {
                    if let range = Range(link.range, in: document) {
                        model.copySource(String(document[range]), to: .general)
                    }
                }
                if history == nil {
                    Button("编辑链接") {
                        model.setEditorMode(.live, for: part)
                        model.requestCaret(link.range, in: part)
                        selectedLink = nil
                        focusSerial += 1
                    }
                }
            }
        }
    }
}

struct NativePromptHighlight: SyntaxHighlighter {
    var appearanceDidChangeNotification: Notification.Name? { nil }
    func backgroundColor() -> NSColor { NSColor.secondaryLabelColor.withAlphaComponent(0.065) }
    func codeFont(size: CGFloat) -> NSFont { .monospacedSystemFont(ofSize: size, weight: .regular) }

    private static let token = try! NSRegularExpression(pattern:
        #"(?m)(//[^\r\n]*|--[ \t][^\r\n]*|^[ \t]*#[^\r\n]*)|("(?:[^"\\\r\n]|\\.)*"|'(?:[^'\\\r\n]|\\.)*')|\b(\d+(?:\.\d+)?)\b|\b(class|interface|public|private|void|return|if|else|while|for|func|let|var|import|def|true|false|null|SELECT|FROM|WHERE|INSERT|UPDATE|VALUES|JOIN|AND|OR|CREATE|TABLE|COMMIT)\b"#,
        options: [.caseInsensitive])
    func highlight(code: String, language: String?) -> NSAttributedString? {
        let ns = code as NSString
        guard language?.isEmpty == false, ns.length <= 24_000 else { return nil }
        let attributed = NSMutableAttributedString(string: code)
        for match in Self.token.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
            let color: NSColor = match.range(at: 1).location != NSNotFound ? .secondaryLabelColor
                : match.range(at: 2).location != NSNotFound ? .systemGreen
                : match.range(at: 3).location != NSNotFound ? .systemOrange : .systemPurple
            attributed.addAttribute(.foregroundColor, value: color, range: match.range)
        }
        return attributed
    }
}
