import SwiftUI
import UIKit
import PocketCore

extension TimelineItem {
    var isViewedGallery: Bool {
        kind == "functionCallOutput" && raw["pocketViewedImageGallery"].bool && !media.isEmpty
    }
}

struct ViewedImageRecord: View {
    let item: TimelineItem
    let chat: Chat?
    @State private var expanded = false
    private var motion = PocketMotionPolicy()
    init(item: TimelineItem, chat: Chat?) { self.item = item; self.chat = chat }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(motion.animation(PocketMotion.unfold)) { expanded.toggle() } } label: {
                HStack(spacing: 9) {
                    PocketGlyph(icon: "Image", size: 18)
                    Text(item.activityTitle)
                    PocketGlyph(icon: "ChevronRight", size: 14).rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(PFont.bodySmall)
                .foregroundStyle(PColor.muted)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.activityTitle)
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            .accessibilityIdentifier("viewed-images-\(item.itemID)")
            if expanded {
                ConversationImages(item: item, chat: chat)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Only the pictures belonging to this timeline item take part in paging.
struct ConversationImages: View {
    let item: TimelineItem
    let chat: Chat?

    var body: some View {
        if let chat, !item.media.isEmpty {
            PhotoStrip(item: item, chat: chat)
                .id(PhotoGroup(chat: chat.key, runtime: chat.runtimeID, item: item.id, blocks: item.media))
        }
    }

    private struct PhotoGroup: Hashable {
        let chat: ThreadKey
        let runtime: String
        let item: String
        let blocks: [JSON]
    }
}

private struct Album: Identifiable {
    let id = UUID()
    let photos: [HistoryPhoto]
    let start: Int
}

/// The thumbnail and its full-screen page share one decoded original and one pending read.
@MainActor private final class HistoryPhoto: ObservableObject {
    @Published private(set) var image: UIImage?
    @Published private(set) var failed = false
    private let block: JSON
    private let item: TimelineItem
    private let chat: Chat
    private var request: Task<Void, Never>?

    init(block: JSON, item: TimelineItem, chat: Chat) {
        self.block = block
        self.item = item
        self.chat = chat
    }

    func load(using model: PocketModel) {
        guard image == nil, request == nil else { return }
        failed = false
        request = Task { [weak self, block, item, chat] in
            defer { self?.request = nil }
            do {
                let bytes = try await model.media(block, in: item, chat: chat)
                try Task.checkCancellation()
                guard let image = UIImage(data: bytes) else { throw PocketError.protocolFailure("image_decode") }
                self?.image = image
            } catch {
                if !Task.isCancelled { self?.failed = true }
            }
        }
    }

    deinit { request?.cancel() }
}

private struct PhotoStrip: View {
    @State private var photos: [HistoryPhoto]
    let itemID: String
    let tiles: Bool
    let alignEnd: Bool
    @State private var album: Album?
    @State private var expanded = false
    @State private var revealed = false
    private var motion = PocketMotionPolicy()

    init(item: TimelineItem, chat: Chat) {
        _photos = State(initialValue: item.media.map { HistoryPhoto(block: $0, item: item, chat: chat) })
        self.itemID = item.itemID
        tiles = item.isViewedGallery
        alignEnd = item.kind == "userMessage"
    }

    var body: some View {
        strip.fullScreenCover(item: $album) { GalleryViewer(album: $0) }
    }

    @ViewBuilder private var strip: some View {
        if tiles {
            GeometryReader { geometry in
                let side = min(88, max(1, (geometry.size.width - 31) / 3))
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(photos.indices, id: \.self) { index in
                            thumbnail(index).frame(width: side, height: side)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }.padding(.leading, 15).frame(height: side)
                    .overlay(alignment: .leading) { Rectangle().fill(PColor.line).frame(width: 1, height: side) }
            }.frame(height: 88)
        } else if photos.count > 1 {
            ConversationDeckLayout(count: photos.count, alignEnd: alignEnd) {
                Button {
                    if !expanded { revealed = true }
                    withAnimation(motion.animation(expanded ? .linear(duration: 0.36) : .linear(duration: 0.22))) { expanded.toggle() }
                } label: {
                    Text(expanded ? "收起" : "展开 \(photos.count)").pocketText(PType.label).foregroundStyle(PColor.muted)
                        .lineLimit(1).padding(.horizontal, 14).padding(.vertical, 7)
                        .frame(width: 88).background(PColor.fillStrong, in: Capsule())
                }.buttonStyle(PocketRowButtonStyle()).accessibilityIdentifier("image-deck-toggle-" + itemID)
                    .accessibilityValue(expanded ? "图片已展开" : "图片已收起")
                GeometryReader { proxy in
                    let geometry = ConversationImageGeometry(count: photos.count, availableWidth: proxy.size.width)
                    ZStack(alignment: .topLeading) {
                        ForEach(0..<geometry.shown, id: \.self) { index in
                            PhotoContent(photo: photos[index], compact: true, load: index < 3 || revealed) { image in
                                Button { album = Album(photos: photos, start: index) } label: {
                                    Image(uiImage: image).resizable().scaledToFill()
                                        .frame(width: geometry.cell, height: geometry.cell).clipped()
                                        .contentShape(Rectangle())
                                        .overlay {
                                            if index == 8, photos.count > 9 {
                                                PColor.solid.opacity(0.45).overlay(Text("+\(photos.count - 9)").font(PFont.titleLarge).foregroundStyle(PColor.onSolid))
                                            }
                                        }
                                }.buttonStyle(.plain).disabled(!expanded && index >= 3)
                                    .accessibilityLabel("查看第 \(index + 1) 张图片，共 \(photos.count) 张")
                                    .accessibilityIdentifier("gallery-thumbnail-\(itemID)-\(index + 1)")
                            }.frame(width: geometry.cell, height: geometry.cell)
                                .modifier(ConversationDeckCard(geometry: geometry, index: index, alignEnd: alignEnd, progress: expanded ? 1 : 0))
                                .zIndex(Double(geometry.shown - index))
                                .allowsHitTesting(expanded || index < 3).accessibilityHidden(!expanded && index >= 3)
                        }
                    }.frame(width: geometry.width, height: geometry.height, alignment: .topLeading).clipped()
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(photos.indices, id: \.self) { thumbnail($0) }
            }
        }
    }

    private func thumbnail(_ index: Int) -> some View {
        PhotoContent(photo: photos[index], compact: tiles) { image in
            Button { album = Album(photos: photos, start: index) } label: {
                if tiles {
                    GeometryReader { geometry in
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    }.contentShape(Rectangle())
                } else {
                    Image(uiImage: image).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("查看第 \(index + 1) 张图片，共 \(photos.count) 张")
            .accessibilityIdentifier("gallery-thumbnail-\(itemID)-\(index + 1)")
        }
    }
}

private struct PhotoContent<Content: View>: View {
    @EnvironmentObject private var model: PocketModel
    @ObservedObject var photo: HistoryPhoto
    var compact = false
    var load = true
    @ViewBuilder var content: (UIImage) -> Content

    var body: some View {
        Group {
            if let image = photo.image { content(image) }
            else if photo.failed {
                Button { photo.load(using: model) } label: {
                    if compact { Image(pocket: "arrow.clockwise") }
                    else { PocketLabel("图片暂不可用，轻点重试", icon: "photo") }
                }.accessibilityLabel("图片暂不可用，轻点重试")
                    .frame(minHeight: 44)
            } else { QuietWorking().frame(height: compact ? 44 : 140) }
        }.onAppear { if load && !photo.failed { photo.load(using: model) } }
            .onChange(of: load) { _, allowed in if allowed && !photo.failed { photo.load(using: model) } }
    }
}

/// Fixed frame before and after expansion. The thumb-sized cells never relayout
/// while their layers follow ImageGallery.kt's staggered, reversible trajectory.
private struct ConversationDeckLayout: Layout {
    let count: Int
    let alignEnd: Bool
    private func geometry(_ width: CGFloat) -> ConversationImageGeometry {
        ConversationImageGeometry(count: count, availableWidth: max(32, width - 98))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let value = geometry(proposal.width ?? 360)
        return CGSize(width: value.width + 98, height: value.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let value = geometry(bounds.width)
        subviews[0].place(at: CGPoint(x: alignEnd ? bounds.minX : bounds.minX + value.width + 10, y: bounds.midY),
                          anchor: .leading, proposal: .init(width: 88, height: nil))
        subviews[1].place(at: CGPoint(x: alignEnd ? bounds.minX + 98 : bounds.minX, y: bounds.minY),
                          proposal: .init(width: value.width, height: value.height))
    }
}

private struct ConversationDeckCard: AnimatableModifier {
    let geometry: ConversationImageGeometry
    let index: Int
    let alignEnd: Bool
    var progress: Double
    var animatableData: Double { get { progress } set { progress = newValue } }
    func body(content: Content) -> some View {
        let pose = geometry.pose(index: index, alignEnd: alignEnd, progress: progress)
        let ratio = pose.size / geometry.cell
        let rows = (geometry.shown + geometry.columns - 1) / geometry.columns
        let row = index / geometry.columns, column = index % geometry.columns
        let lastInRow = column == geometry.columns - 1 || index == geometry.shown - 1
        let big = (16 - 2 * pose.gridFraction) / ratio, small = (16 - 12 * pose.gridFraction) / ratio
        let shape = UnevenRoundedRectangle(topLeadingRadius: row == 0 && column == 0 ? big : small,
            bottomLeadingRadius: row == rows - 1 && column == 0 ? big : small,
            bottomTrailingRadius: row == rows - 1 && lastInRow ? big : small,
            topTrailingRadius: row == 0 && lastInRow ? big : small)
        content.clipShape(shape)
            .shadow(color: PColor.ink.opacity(index < 3 ? 0.12 * (1 - pose.gridFraction) : 0), radius: 4 * (1 - pose.gridFraction))
            .scaleEffect(ratio).rotationEffect(.degrees(pose.rotation))
            .offset(x: pose.x - (geometry.cell - pose.size) / 2, y: pose.y - (geometry.cell - pose.size) / 2)
    }
}

private struct GalleryViewer: View {
    @Environment(\.dismiss) private var dismiss
    let album: Album
    @State private var page: Int

    init(album: Album) {
        self.album = album
        _page = State(initialValue: album.start)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            TabView(selection: $page) {
                ForEach(album.photos.indices, id: \.self) { index in
                    PhotoContent(photo: album.photos[index]) { image in
                        Image(uiImage: image).resizable().scaledToFit()
                            .accessibilityLabel("第 \(index + 1) 张图片")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            HStack {
                Spacer()
                Button { dismiss() } label: {
                    PocketGlyph(icon: "Close", size: 24).frame(width: 48, height: 48)
                        .pocketGlass(in: Circle(), interactive: true)
                }.accessibilityLabel("关闭").accessibilityIdentifier("gallery-close")
            }
            .overlay {
                Text(verbatim: "\(page + 1) / \(album.photos.count)")
                    .font(PFont.label).monospacedDigit()
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .pocketGlass(in: Capsule())
                    .accessibilityIdentifier("gallery-position")
            }
            .padding(.horizontal, 16)
        }
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .tint(.white)
        .accessibilityAction(.escape) { dismiss() }
    }
}
