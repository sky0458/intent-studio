//
//  MarkdownStyler+Images.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 16.03.26.
//
//  Image embed (`![[...]]`) styling and layout.
//

// Modified for Intent Studio: viewport-prioritized local media.
import AppKit
import Foundation

extension MarkdownStyler {

    // MARK: Markdown Image Links ![alt](url)

    /// Style standalone `![alt](url)` paragraphs by routing the URL through
    /// the embedder's `EmbeddedImageProvider` (URL goes into the request's
    /// `name` field — providers that don't speak URLs simply return `nil`,
    /// at which point we fall back to dimming the markdown source).
    static func styleImageLinks(_ ctx: StylingContext) -> [StyledRange] {
        var attrs: [StyledRange] = []
        for (idx, token) in ctx.scoped(ctx.imageLinkIndexed) {
            if MarkdownDetection.isInsideCodeBlock(range: token.range, codeTokens: ctx.codeTokens) { continue }

            // The URL lives between markerRanges[2] ('(') and markerRanges[3] (')').
            guard token.markerRanges.count >= 4 else {
                appendSecondaryMarkers(for: token, to: &attrs, theme: ctx.configuration.theme)
                continue
            }
            let openParen = token.markerRanges[2]
            let closeParen = token.markerRanges[3]
            let urlStart = NSMaxRange(openParen)
            let urlLength = closeParen.location - urlStart
            guard urlLength > 0 else {
                appendSecondaryMarkers(for: token, to: &attrs, theme: ctx.configuration.theme)
                continue
            }
            let urlRange = NSRange(location: urlStart, length: urlLength)
            let url = ctx.nsText.substring(with: urlRange)
            let isActive = ctx.configuration.interactiveObjects
                ? (ctx.configuration.interactiveSourceOffset.map { NSLocationInRange($0, token.range) } ?? false)
                : ctx.activeTokenIndices.contains(idx)

            var preferred: MarkdownObjectAppearance?
            let pixelImage: NSImage?
            let image: NSImage
            if ctx.configuration.standardMarkdownOnly {
                guard !isActive, let link = StandardMarkdownInspection.link(token, source: ctx.nsText) else { continue }
                let eligible = ctx.configuration.standardImageRange.map { NSIntersectionRange($0, token.range).length > 0 } ?? false
                if ctx.configuration.interactiveObjects {
                    attrs.append((token.range, [.standardObject: link]))
                    preferred = ctx.services.images.appearance(for: link, visible: eligible)
                }
                if case .badge(let title, let detail) = preferred {
                    pixelImage = nil
                    image = standardObjectCard(title, subtitle: detail, theme: ctx.configuration.theme)
                } else if eligible {
                    pixelImage = ctx.services.images.image(for: EmbeddedImageRequest(name: url, standardLink: link))
                    if let pixelImage { image = pixelImage }
                    else if let size = ctx.services.images.retainedImageSize(for: link) {
                        image = NSImage(size: size, flipped: false) { _ in true }
                    } else {
                        image = standardImagePlaceholder(link, status: ctx.services.images.placeholderStatus(for: link),
                                                         reservesPhoto: link.href.hasPrefix("../../"), theme: ctx.configuration.theme)
                    }
                } else if let size = ctx.services.images.retainedImageSize(for: link) {
                    // Evict pixels, not the space already occupied by the image.
                    // Otherwise photos above the viewport collapse as one scrolls
                    // past them and repeatedly move the next reference out of view.
                    pixelImage = nil
                    image = NSImage(size: size, flipped: false) { _ in true }
                } else if link.href.hasPrefix("../../") {
                    // Reserve an estimated photo box without reading its file.
                    // The true aspect ratio replaces this estimate after it enters
                    // the viewport. Geometry is not tied to cache residency.
                    pixelImage = nil
                    image = NSImage(size: NSSize(width: 1024, height: 576), flipped: false) { _ in true }
                } else if ctx.configuration.interactiveObjects {
                    pixelImage = nil
                    image = standardImagePlaceholder(link, status: ctx.services.images.placeholderStatus(for: link),
                                                     reservesPhoto: false, theme: ctx.configuration.theme)
                } else {
                    continue
                }
            } else {
                guard let photo = ctx.services.images.image(for: EmbeddedImageRequest(name: url)) else {
                    appendSecondaryMarkers(for: token, to: &attrs, theme: ctx.configuration.theme)
                    continue
                }
                pixelImage = photo
                image = photo
            }

            let imageEmbedConfig = ctx.configuration.imageEmbed
            let maxWidth: CGFloat = {
                if let tc = ctx.layoutBridge?.firstTextContainer {
                    let w = tc.containerSize.width - tc.lineFragmentPadding * 2
                    if w > 0 && w < imageEmbedConfig.unreasonableMaxWidth { return w }
                }
                return imageEmbedConfig.fallbackMaxWidth
            }()

            let minWidth = ctx.configuration.standardMarkdownOnly ? 1 : imageEmbedConfig.minimumWidth
            let imageSize = image.size
            let available: CGFloat
            if case .photo(let fraction, let custom) = preferred {
                available = min(maxWidth, max(1, custom ?? maxWidth * min(1, max(0.10, fraction))))
            } else { available = maxWidth }
            let targetWidth = min(max(imageSize.width, minWidth), available)
            let scale = imageSize.width > 0 ? targetWidth / imageSize.width : 1
            let displayWidth = imageSize.width * scale
            let displayHeight = imageSize.height * scale
            let imageBounds = CGRect(x: 0, y: 0, width: displayWidth, height: displayHeight)

            let rawContent = ctx.nsText.substring(with: token.range)
            let rendered: Bool
            if isActive {
                rendered = appendRenderedStandaloneBlock(
                    for: token,
                    rawContent: rawContent,
                    image: image,
                    imageBounds: imageBounds,
                    paragraphSpacingBefore: imageEmbedConfig.paragraphSpacing,
                    paragraphSpacing: imageEmbedConfig.paragraphSpacing,
                    alignment: .left,
                    mode: .visibleSource(imageGap: imageEmbedConfig.imageGap),
                    ctx: ctx,
                    attrs: &attrs
                )
            } else {
                rendered = appendRenderedStandaloneBlock(
                    for: token,
                    rawContent: rawContent,
                    image: image,
                    imageBounds: imageBounds,
                    paragraphSpacingBefore: imageEmbedConfig.paragraphSpacing,
                    paragraphSpacing: imageEmbedConfig.paragraphSpacing,
                    alignment: .left,
                    mode: .collapsedSource(markerTexts: ["![", "]", "(", ")"]),
                    ctx: ctx,
                    attrs: &attrs
                )
                if rendered {
                    // The standalone helper hides the alt text + the four
                    // markers, but the URL between '(' and ')' is its own
                    // range and stays visible unless we collapse it too.
                    let urlText = ctx.nsText.substring(with: urlRange)
                    attrs.append((urlRange, [
                        .foregroundColor: NSColor.clear,
                        .font: ctx.latexMarkerFont,
                        .kern: -HeadingHelpers.textWidth(urlText, font: ctx.latexMarkerFont)
                    ]))
                }
            }
            if ctx.configuration.interactiveObjects, case .photo = preferred {
                attrs.append((token.range, [.standardPhoto: true]))
            }
            if ctx.configuration.standardMarkdownOnly, rendered, let pixelImage {
                attrs.append((token.range, [.verifiedLocalImage: pixelImage]))
            }
            if !rendered {
                if ctx.configuration.standardMarkdownOnly {
                    appendInlineLocalImage(token, image: image, verified: pixelImage, width: available, ctx: ctx, attrs: &attrs)
                } else {
                    appendSecondaryMarkers(for: token, to: &attrs, theme: ctx.configuration.theme)
                }
            }
        }
        return attrs
    }

    static func styleStandardObjects(_ ctx: StylingContext) -> [StyledRange] {
        guard ctx.configuration.interactiveObjects else { return [] }
        var result: [StyledRange] = []
        for token in ctx.tokens where token.kind == .link && ctx.scopedRangesContain(token.range) {
            guard let link = StandardMarkdownInspection.link(token, source: ctx.nsText),
                  !(ctx.configuration.interactiveSourceOffset.map { NSLocationInRange($0, token.range) } ?? false) else { continue }
            result.append((token.range, [.standardObject: link]))
            let visible = ctx.configuration.standardImageRange.map { NSIntersectionRange($0, token.range).length > 0 } ?? false
            let width = ctx.layoutBridge?.firstTextContainer?.containerSize.width ?? 320
            switch ctx.services.images.appearance(for: link, visible: visible) {
            case .badge(let title, let subtitle):
                appendInlineLocalImage(token, image: standardObjectCard(title, subtitle: subtitle, theme: ctx.configuration.theme),
                                       verified: nil, width: width - 10, ctx: ctx, attrs: &result)
            case .thumbnail(let title, let fallback):
                let request = EmbeddedImageRequest(name: link.href, standardLink: link)
                let image = (visible ? ctx.services.images.image(for: request) : nil) ??
                    standardObjectCard(title, subtitle: fallback, theme: ctx.configuration.theme)
                appendInlineLocalImage(token, image: image, verified: nil, width: width - 10, ctx: ctx, attrs: &result)
            default: break
            }
        }
        return result
    }

    private static func standardObjectCard(_ title: String, subtitle: String?, theme: MarkdownEditorTheme) -> NSImage {
        let label = NSAttributedString(string: String(title.prefix(130)), attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: theme.bodyText
        ])
        let detail = subtitle.map { NSAttributedString(string: String($0.prefix(80)), attributes: [
            .font: NSFont.systemFont(ofSize: 10), .foregroundColor: theme.mutedText
        ]) }
        let width = min(430, max(84, (max(label.size().width, detail?.size().width ?? 0)) + 42))
        let size = NSSize(width: width, height: detail == nil ? 27 : 43)
        return NSImage(size: size, flipped: false) { rect in
            theme.mutedText.withAlphaComponent(0.10).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).fill()
            NSImage(systemSymbolName: "doc", accessibilityDescription: nil)?.draw(in: CGRect(x: 9, y: (rect.height - 14) / 2, width: 14, height: 14))
            label.draw(with: NSRect(x: 31, y: detail == nil ? 5 : 21, width: rect.width - 42, height: 17),
                       options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
            detail?.draw(with: NSRect(x: 31, y: 6, width: rect.width - 42, height: 14),
                         options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
            return true
        }
    }

    private static func standardImagePlaceholder(_ link: MarkdownLinkEvent, status: String, reservesPhoto: Bool, theme: MarkdownEditorTheme) -> NSImage {
        let pathEnd = link.href.split(separator: "/").last.map(String.init)
        let file = pathEnd.flatMap { $0.removingPercentEncoding } ?? link.label
        let name = file.isEmpty ? "本地图片" : String(file.prefix(65))
        let caption = NSAttributedString(string: status + " · " + name, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: theme.mutedText
        ])
        let width = reservesPhoto ? 1024 : min(440, max(125, caption.size().width + 25))
        let height: CGFloat = reservesPhoto ? 576 : 34
        return NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            theme.mutedText.withAlphaComponent(0.085).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).fill()
            caption.draw(with: CGRect(x: 10, y: max(6, rect.height - 26), width: rect.width - 20, height: 22),
                         options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
            return true
        }
    }

    private static func appendInlineLocalImage(_ token: MarkdownToken, image: NSImage, verified: NSImage?,
        width: CGFloat, ctx: StylingContext, attrs: inout [StyledRange]) {
        guard token.range.length > 0, image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(1, width / image.size.width)
        let bounds = CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
        let anchor = NSRange(location: token.range.location, length: 1)
        let font = ctx.latexMarkerFont
        attrs.append((token.range, [.foregroundColor: NSColor.clear, .font: font,
            .kern: -hiddenRunKern(ctx.nsText.substring(with: token.range), font: font)]))
        attrs.append((anchor, [.latexImage: image, .latexBounds: NSValue(rect: bounds), .latexIsBlock: false,
            .kern: max(0, bounds.width - HeadingHelpers.textWidth(ctx.nsText.substring(with: anchor), font: font))]))
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = max(bounds.height + 5, ctx.baseFont.pointSize * 1.25)
        attrs.append((ctx.nsText.paragraphRange(for: token.range), [.paragraphStyle: paragraph]))
        if let verified { attrs.append((token.range, [.verifiedLocalImage: verified])) }
    }

    // MARK: Image Embeds ![[Name]]

    static func styleImageEmbeds(_ ctx: StylingContext) -> [StyledRange] {
        var attrs: [StyledRange] = []
        for (idx, token) in ctx.scoped(ctx.imageEmbedIndexed) {
            if MarkdownDetection.isInsideCodeBlock(range: token.range, codeTokens: ctx.codeTokens) { continue }

            let isActive = ctx.activeTokenIndices.contains(idx)
            let rawContent = ctx.nsText.substring(with: token.contentRange)  // = `Name` or `Name|300`
            // The id lives in the `.wikiLinkID` side-channel (same as node links); the size is in the text.
            let suffix = ctx.wikiLinkIDProvider(token.range)
            // Re-apply the attribute every restyle so makeStorageState can recover the suffix on
            // save — even on the image-not-found path (mirrors styleWikiLink). Load-bearing.
            if let suffix, !suffix.isEmpty {
                attrs.append((token.contentRange, [.wikiLinkID: suffix]))
            }
            let referenceContent = (suffix?.isEmpty == false) ? "\(rawContent)|\(suffix!)" : rawContent
            guard let reference = ImageEmbedReference(content: referenceContent) else {
                appendSecondaryMarkers(for: token, to: &attrs, theme: ctx.configuration.theme)
                continue
            }

            if let image = EmbeddedImageCache.shared.image(for: reference, services: ctx.services) {
                let imageEmbedConfig = ctx.configuration.imageEmbed
                let maxWidth = imageEmbedConfig.maxWidth(in: ctx.layoutBridge?.firstTextContainer)

                let minWidth = imageEmbedConfig.minimumWidth
                let imageSize = image.size
                let targetWidth: CGFloat
                if let rw = reference.requestedWidth, rw > 0 {
                    targetWidth = min(max(rw, minWidth), maxWidth)
                } else {
                    targetWidth = min(imageSize.width, maxWidth)
                }
                let scale = targetWidth / imageSize.width
                let displayWidth = imageSize.width * scale
                let displayHeight = imageSize.height * scale
                let imageBounds = CGRect(x: 0, y: 0, width: displayWidth, height: displayHeight)
                let rendered: Bool
                if isActive {
                    rendered = appendRenderedStandaloneBlock(
                        for: token,
                        rawContent: rawContent,
                        image: image,
                        imageBounds: imageBounds,
                        paragraphSpacingBefore: imageEmbedConfig.paragraphSpacing,
                        paragraphSpacing: imageEmbedConfig.paragraphSpacing,
                        alignment: .left,
                        mode: .visibleSource(imageGap: imageEmbedConfig.imageGap),
                        ctx: ctx,
                        attrs: &attrs
                    )
                } else {
                    rendered = appendRenderedStandaloneBlock(
                        for: token,
                        rawContent: rawContent,
                        image: image,
                        imageBounds: imageBounds,
                        paragraphSpacingBefore: imageEmbedConfig.paragraphSpacing,
                        paragraphSpacing: imageEmbedConfig.paragraphSpacing,
                        alignment: .left,
                        mode: .collapsedSource(markerTexts: ["![[", "]]"]),
                        ctx: ctx,
                        attrs: &attrs
                    )
                }
                if !rendered {
                    appendSecondaryMarkers(for: token, to: &attrs, theme: ctx.configuration.theme)
                } else if isActive {
                    appendMutedSizeTail(for: token, to: &attrs, ctx: ctx)
                    if let handle = imageEmbedConfig.resizeHandle {
                        attrs.append((token.range, [.imageResizeHandle: handle]))
                    }
                }
            } else {
                // Image not found — show syntax with marker coloring (like broken link)
                appendSecondaryMarkers(for: token, to: &attrs, theme: ctx.configuration.theme)
            }
        }
        return attrs
    }

    /// `|300` after an open image's name reads as syntax, in the markers' ink.
    private static func appendMutedSizeTail(for token: MarkdownToken, to attrs: inout [StyledRange], ctx: StylingContext) {
        let content = token.contentRange
        let bar = ctx.nsText.range(of: "|", options: [], range: content)
        guard bar.location != NSNotFound else { return }
        let tail = NSRange(location: bar.location, length: NSMaxRange(content) - bar.location)
        attrs.append((tail, [.foregroundColor: ctx.configuration.theme.mutedText]))
    }
}
