import StudioCore
import SwiftUI

struct RawMaterialThumbnail: View {
    let file: VaultAttachment
    @Environment(VaultSession.self) private var model
    @State private var loaded: MarkdownAsset?
    @State private var finished = false

    var body: some View {
        ZStack {
            if let image = loaded?.thumbnail {
                Image(decorative: image, scale: 1).resizable().scaledToFit().accessibilityLabel(file.filename)
            } else {
                Text(finished ? "原图不可预览" : "读取本地图像…").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity).frame(height: 58)
        .background(Color.mist, in: RoundedRectangle(cornerRadius: 6))
        .task(id: file.id) {
            guard let store = model.store, let demand = model.demand else { return }
            let ref = MarkdownReference(href: file.markdownHref, label: file.filename, image: true)
            let transfer = Task.detached(priority: .userInitiated) { try? store.markdownAsset(ref, demand: demand) }
            let preview = await withTaskCancellationHandler { await transfer.value } onCancel: { transfer.cancel() }
            guard !Task.isCancelled else { return }
            loaded = preview
            finished = true
        }
    }
}
