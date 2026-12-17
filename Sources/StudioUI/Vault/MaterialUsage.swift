import MarkdownEngine
import StudioCore
import SwiftUI

enum MaterialUsageScope: String, CaseIterable, Identifiable, Sendable {
    case current, project, history
    var id: Self { self }
    var title: String {
        switch self {
        case .current: "当前需求"
        case .project: "项目工作稿"
        case .history: "含 Prompt 历史"
        }
    }
}

struct MaterialUsageSearch: Identifiable, Equatable, Sendable {
    let id = UUID()
    let asset: VaultAttachment
    let selection: UUID
}

struct MaterialReferenceLocation: Identifiable, Sendable {
    let demand: VaultDemand
    let part: VaultDocument
    let version: PromptVersion?
    let range: NSRange
    let label: String

    var id: String { "\(demand.name)|\(part.rawValue)|\(version?.number ?? 0)|\(range.location)" }
    var location: String { version.map { "Prompt V\($0.number) · 只读" } ?? part.title }
}

struct MaterialUsageReport: Sendable {
    var locations: [MaterialReferenceLocation] = []
    var scanned = 0
    var unreadable = 0
    var truncated = false
}

enum MaterialReferenceSearch {
    /// Deliberately on demand and bounded to this project. An incomplete answer
    /// is explicitly labeled; it never becomes a write-time or deletion rule.
    static func find(_ asset: VaultAttachment, vault: VaultStore, in selected: VaultDemand,
                     scope: MaterialUsageScope, drafts: [VaultDocument: String]) throws -> MaterialUsageReport {
        let original = try vault.attachmentInfo(asset.materialReference, demand: selected)
        guard original.attachment == asset else { throw VaultError.missing }
        var result = MaterialUsageReport()
        var tried = 0
        var consumed = 0
        let jobLimit = 120, byteLimit = 24 * 1024 * 1024, resultLimit = 240
        func checkBudget() -> Bool {
            if tried >= jobLimit || consumed >= byteLimit || result.locations.count >= resultLimit {
                result.truncated = true
                return false
            }
            return true
        }
        func scan(_ demand: VaultDemand, _ part: VaultDocument, _ version: PromptVersion?) throws {
            guard checkBudget() else { return }
            try Task.checkCancellation()
            tried += 1
            let text: String
            do {
                if let version { text = try vault.readPromptVersion(version, of: demand).value }
                else if demand == selected, let draft = drafts[part] { text = draft }
                else { text = try vault.read(part, of: demand).value }
            } catch is CancellationError { throw CancellationError() }
            catch { result.unreadable += 1; return }
            guard text.utf8.count <= min(4 * 1024 * 1024, byteLimit - consumed) else {
                result.truncated = true
                result.unreadable += 1
                return
            }
            consumed += text.utf8.count
            result.scanned += 1
            guard text.contains("](") else { return }
            for link in StandardMarkdownInspection.links(in: text)
                where VaultMarkdownPath.referenceID(link.href) == asset.id {
                try Task.checkCancellation()
                guard result.locations.count < resultLimit else { result.truncated = true; return }
                result.locations.append(.init(demand: demand, part: part, version: version,
                    range: link.range, label: String(link.label.prefix(100))))
            }
        }
        var demands = [selected]
        if scope != .current { demands += try vault.demands(in: selected.project).filter { $0 != selected } }
        for room in demands {
            guard checkBudget() else { break }
            for part in VaultDocument.allCases { try scan(room, part, nil) }
        }
        if scope == .history {
            for room in demands {
                guard checkBudget() else { break }
                try Task.checkCancellation()
                let versions: [PromptVersion]
                do { versions = try vault.promptVersions(of: room) }
                catch is CancellationError { throw CancellationError() }
                catch { result.unreadable += 1; continue }
                for version in versions {
                    guard checkBudget() else { break }
                    try scan(room, .prompt, version)
                }
            }
        }
        return result
    }
}

struct MaterialReferencesSheet: View {
    @Environment(VaultSession.self) private var model
    @Environment(\.dismiss) private var dismiss
    let search: MaterialUsageSearch
    @State private var scope: MaterialUsageScope = .current
    @State private var result: MaterialUsageReport?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.regular) {
            HStack {
                VStack(alignment: .leading, spacing: StudioMetrics.fine) {
                    Label("查看材料引用", systemImage: "link").font(.headline).accessibilityAddTraits(.isHeader)
                    Text(search.asset.filename).foregroundStyle(StudioPalette.secondary).lineLimit(1)
                }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("查找范围", selection: $scope) {
                ForEach(MaterialUsageScope.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            if let failure {
                StudioEmptyNotice(title: "未能检查引用", symbol: "exclamationmark.triangle", detail: failure, warning: true)
                Spacer()
            } else if let result {
                if result.locations.isEmpty {
                    StudioEmptyNotice(title: "没有找到引用", symbol: "link", detail: "只检查了所选范围，不影响原件。")
                    Spacer()
                } else {
                    List(result.locations) { entry in
                        Button {
                            dismiss()
                            model.perform { try model.openMaterialReference(entry, asset: search.asset, selection: search.selection) }
                        } label: {
                            VStack(alignment: .leading, spacing: StudioMetrics.fine) {
                                Label(entry.demand.name, systemImage: entry.version == nil ? "doc.text" : "clock")
                                    .font(.callout.weight(.medium)).lineLimit(1)
                                Text(entry.location + (entry.label.isEmpty ? "" : " · " + entry.label))
                                    .font(.caption).foregroundStyle(StudioPalette.secondary).lineLimit(1)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).help("打开 \(entry.demand.name) 的\(entry.location)")
                    }.listStyle(.inset)
                }
                Text("\(result.scanned) 份文档，\(result.locations.count) 处引用" +
                     (result.unreadable > 0 ? " · \(result.unreadable) 份未能读取或超出大小" : "") +
                     (result.truncated ? " · 达到安全上限，结果不完整" : ""))
                    .font(.caption).foregroundStyle(result.truncated ? StudioPalette.warning : StudioPalette.secondary)
            } else {
                ProgressView("在所选范围查找…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.padding(StudioMetrics.modal)
            .frame(width: 480, height: 385)
            .task(id: scope) { await scan() }
    }

    private func scan() async {
        result = nil; failure = nil
        guard model.selectionID == search.selection, let vault = model.store, let selected = model.demand else { return }
        let scope = self.scope, asset = search.asset
        let drafts = Dictionary(uniqueKeysWithValues: VaultDocument.allCases.map { ($0, model.buffer($0).text) })
        let work = Task.detached(priority: .utility) {
            try MaterialReferenceSearch.find(asset, vault: vault, in: selected, scope: scope, drafts: drafts)
        }
        do {
            let found = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, model.selectionID == search.selection else { return }
            result = found
        } catch is CancellationError {}
        catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}
