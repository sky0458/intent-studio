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
            .disabled(model.importing == part)
            .accessibilityLabel("\(part.title)模式：\(model.editorMode(part).title)")
            .help("选择实时预览、Markdown 源码或只读阅读")
    }
}

/// One native editor and one interaction scope per document/reading version.
struct LiveMarkdownEditor: View {
    var part: VaultDocument
    var history: PromptReading?
    @Environment(VaultSession.self) private var model

    var body: some View {
        let selection = model.selectionID
        let id = model.streamDocumentID(part, history: history?.version) ??
            (selection.uuidString + ":" + part.rawValue + (history.map { ":V\($0.version.number)" } ?? ""))
        if let vault = model.store, let demand = model.editorDemand {
            AttachmentEditorSurface(part: part, history: history, selection: selection, id: id,
                                    vault: vault, demand: demand, session: model).id(id)
        }
    }
}

private struct AttachmentEditorSurface: View {
    let part: VaultDocument
    let history: PromptReading?
    let selection: UUID
    let id: String
    let session: VaultSession
    // A StateObject's initializer is lazy, but the provider exists synchronously
    // when the native editor mounts. Do not create an NSCache on each view value
    // or race the first visible-image layout against a SwiftUI task.
    @StateObject private var interactions: AttachmentInteraction
    @AppStorage("IntentStudio.ImageDefaultSize") private var imageDefault = AttachmentDisplayMode.medium.rawValue

    init(part: VaultDocument, history: PromptReading?, selection: UUID, id: String,
         vault: VaultStore, demand: VaultDemand, session: VaultSession) {
        self.part = part; self.history = history; self.selection = selection; self.id = id; self.session = session
        _interactions = StateObject(wrappedValue: AttachmentInteraction(vault: vault, demand: demand, part: part,
            version: history?.version, selection: selection, session: session, defaultSize: .medium))
    }

    var body: some View {
        let saved = history?.text.value
        let buffer = session.buffer(part)
        let mode = session.editorMode(part)
        surface(buffer: buffer, saved: saved, mode: mode)
            .background(StudioPalette.canvas)
            .task(id: session.workspaceDraft == nil) {
                guard session.workspaceDraft == nil else { return }
                interactions.updateDefault(AttachmentDisplayMode(rawValue: imageDefault) ?? .medium)
                await interactions.load(saved ?? buffer.text)
            }
            .onChange(of: imageDefault) { _, choice in
                interactions.updateDefault(AttachmentDisplayMode(rawValue: choice) ?? .medium)
            }
            .onChange(of: buffer.revision) { _, _ in
                if saved == nil { interactions.changed(session.buffer(part).text) }
            }
            .onDisappear { interactions.stop() }
            .sheet(item: $interactions.preview) { request in
                AttachmentPreview(request: request, controller: interactions)
            }
    }

    private func surface(buffer: EditorBuffer, saved: String?, mode: VaultEditorMode) -> NativeTextViewWrapper {
        var config = MarkdownEditorConfiguration()
        config.standardMarkdownOnly = true
        config.theme = StudioPalette.editor
        config.interactiveObjects = true
        config.rawSourceMode = mode == .source
        config.spellChecking = .init(continuousSpellChecking: false, grammarChecking: false,
                                    automaticSpellingCorrection: false, automaticQuoteSubstitution: false)
        config.textInsets = .init(horizontal: 14, vertical: 12)
        config.lists.autoClosePairsEnabled = false
        config.services = MarkdownEditorServices(images: interactions.provider, syntaxHighlighter: NativePromptHighlight())

        let label = saved == nil ? part.title : "Prompt 历史"
        let writable = saved == nil && mode != .reading && !session.editorInputBlocked(part)
        var view = NativeTextViewWrapper(
            text: Binding(get: { saved ?? session.buffer(part).text }, set: { source in
                guard saved == nil, selection == session.selectionID else { return }
                session.edit(source, in: part)
            }),
            configuration: config, fontName: NSFont.systemFont(ofSize: 14).fontName, fontSize: 14,
            documentId: id, parkingKey: session.usesIntentStream ? session.streamParkingKey(part) : nil, isEditable: writable,
            fileDrop: EditorFileDrop(action: { _, _ in writable ? .insert : .refuse },
                                     markdown: { _ in nil }, handOff: { _ in })
        )
        var host = MarkdownEditorHost()
        host.accessibilityIdentifier = "vault-editor-" + label
        host.accessibilityLabel = label
        host.mounted = { view in
            interactions.mount(view)
            if saved == nil || session.usesIntentStream { session.mountMaterialEditor(view, in: part, selection: selection) }
            if saved == nil && session.usesIntentStream { session.applyStreamScroll(part, view: view, selection: selection) }
        }
        host.objects = interactions.routing()
        if saved == nil || session.usesIntentStream {
            host.unmounted = { session.unmountMaterialEditor($0, in: part, selection: selection) }
        }
        host.focused = { focus in
            if focus, selection == session.selectionID { session.focus(part) }
        }
        if saved == nil {
            if !session.usesIntentStream || buffer.explicitCaret {
                host.selection = MarkdownSourceSelection(serial: buffer.caretRequest, range: buffer.caret)
            }
            host.sourceEdit = buffer.nativeEdit
            host.compositionEnded = {
                if selection == session.selectionID { session.draftCompositionEnded() }
            }
            host.focusSerial = session.requestedEditorFocus == part ? session.editorRevealSerial : 0
            host.selected = { range in
                if selection == session.selectionID { session.setCaret(range, in: part) }
            }
            host.paste = { pasteboard, range in
                guard selection == session.selectionID else { return false }
                if session.pasteCopiedMaterials(pasteboard, at: range, into: part, selection: selection) { return true }
                if interactions.pasteTicket(from: pasteboard, at: range) { return true }
                guard let files = VaultPasteboard.attachments(from: pasteboard) else { return false }
                session.startPaste(files, at: range, into: part, selection: selection)
                return true
            }
            host.drop = { urls, range in
                guard selection == session.selectionID, session.progress == nil else { return false }
                session.startPaste(urls.map(VaultImport.file), at: range, into: part, selection: selection)
                return true
            }
            host.dropImage = { pasteboard, range in
                guard selection == session.selectionID, session.progress == nil,
                      let files = VaultPasteboard.attachments(from: pasteboard), !files.isEmpty else { return false }
                session.startPaste(files, at: range, into: part, selection: selection)
                return true
            }
            host.dropObject = { sender, range in
                let board = sender.draggingPasteboard
                if board.availableType(from: [AttachmentClipboard.materialCopyType]) != nil {
                    return .rejected  // Use Paste or drag directly from the materials list.
                }
                return interactions.drop(sender, at: range)
            }
        }
        host.dropReference = MarkdownReferenceDrop(type: AttachmentClipboard.materialDragType,
            prefersBlock: { sender in
                guard saved == nil else { return nil }
                if let workspace = WorkspaceMaterialDrag.recognize(sender.draggingPasteboard), session.store === workspace.vault,
                   session.mayInsertMaterials(into: part, selection: selection) {
                    return MaterialLinkEdit.prefersBlock(workspace.assets)
                }
                return materialDrag(sender, into: part, selection: selection).map { MaterialLinkEdit.prefersBlock($0.assets) }
            }, perform: { sender, landing in
                guard saved == nil else { return false }
                if let workspace = WorkspaceMaterialDrag.recognize(sender.draggingPasteboard) {
                    return workspace.apply(into: session, part: part, selection: selection, landing: landing)
                }
                guard let payload = materialDrag(sender, into: part, selection: selection) else { return false }
                return session.insertMaterials(payload.assets, into: part, selection: selection, landing: landing)
            })
        view.standardHost = host
        return view
    }

    private func materialDrag(_ sender: NSDraggingInfo, into part: VaultDocument, selection: UUID) -> MaterialDragPayload? {
        guard session.mayInsertMaterials(into: part, selection: selection), let vault = session.store, let demand = session.demand,
              let list = sender.draggingSource as? MaterialTableView,
              let payload = list.payload(on: sender.draggingPasteboard),
              payload.vaultRoot == vault.root, payload.project == demand.project,
              payload.selection == selection else { return nil }
        return payload
    }
}
struct NativePromptHighlight: SyntaxHighlighter {
    var appearanceDidChangeNotification: Notification.Name? { nil }
    func backgroundColor() -> NSColor { StudioPalette.codeSurface }
    func codeFont(size: CGFloat) -> NSFont { .monospacedSystemFont(ofSize: size, weight: .regular) }

    private static let token = try! NSRegularExpression(pattern:
        #"(?m)(//[^\r\n]*|--[ \t][^\r\n]*|^[ \t]*#[^\r\n]*)|("(?:[^"\\\r\n]|\\.)*"|'(?:[^'\\\r\n]|\\.)*')|\b(\d+(?:\.\d+)?)\b|\b(class|interface|public|private|void|return|if|else|while|for|func|let|var|import|def|true|false|null|SELECT|FROM|WHERE|INSERT|UPDATE|VALUES|JOIN|AND|OR|CREATE|TABLE|COMMIT)\b"#,
        options: [.caseInsensitive])
    func highlight(code: String, language: String?) -> NSAttributedString? {
        let ns = code as NSString
        guard language?.isEmpty == false, ns.length <= 24_000 else { return nil }
        let attributed = NSMutableAttributedString(string: code)
        for match in Self.token.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
            let color: NSColor = match.range(at: 1).location != NSNotFound ? StudioPalette.syntaxComment
                : match.range(at: 2).location != NSNotFound ? StudioPalette.syntaxString
                : match.range(at: 3).location != NSNotFound ? StudioPalette.syntaxNumber : StudioPalette.syntaxKeyword
            attributed.addAttribute(.foregroundColor, value: color, range: match.range)
        }
        return attributed
    }
}
