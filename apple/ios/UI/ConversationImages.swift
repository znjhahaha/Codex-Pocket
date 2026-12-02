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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 9) {
                    Image(systemName: "photo.on.rectangle.angled").frame(width: 18)
                    Text(item.activityTitle)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2)
                }
                .font(.subheadline)
                .foregroundStyle(PColor.muted)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.activityTitle)
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            .accessibilityIdentifier("viewed-images-\(item.itemID)")
            if expanded {
                ConversationImages(item: item, chat: chat)
                    .padding(.leading, 27)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(PColor.line).frame(width: 1).padding(.leading, 8)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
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
    @State private var album: Album?

    init(item: TimelineItem, chat: Chat) {
        _photos = State(initialValue: item.media.map { HistoryPhoto(block: $0, item: item, chat: chat) })
        self.itemID = item.itemID
        tiles = item.isViewedGallery
    }

    var body: some View {
        strip.fullScreenCover(item: $album) { GalleryViewer(album: $0) }
    }

    @ViewBuilder private var strip: some View {
        if tiles {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 8), count: 3),
                      alignment: .leading, spacing: 8) {
                ForEach(photos.indices, id: \.self) { index in
                    let shape = RoundedRectangle(cornerRadius: 11)
                    PColor.fill.aspectRatio(1, contentMode: .fit)
                        .overlay { thumbnail(index) }
                        .clipShape(shape)
                        .overlay { shape.strokeBorder(PColor.line, lineWidth: 0.6).allowsHitTesting(false) }
                }
            }.frame(maxWidth: 304, alignment: .leading)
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
    @ViewBuilder var content: (UIImage) -> Content

    var body: some View {
        Group {
            if let image = photo.image { content(image) }
            else if photo.failed {
                Button { photo.load(using: model) } label: {
                    if compact { Image(systemName: "arrow.clockwise") }
                    else { Label("图片暂不可用，轻点重试", systemImage: "photo") }
                }.accessibilityLabel("图片暂不可用，轻点重试")
                    .frame(minHeight: 44)
            } else { ProgressView().frame(height: compact ? 44 : 140) }
        }.onAppear { if !photo.failed { photo.load(using: model) } }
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
                    Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                }.accessibilityLabel("关闭").accessibilityIdentifier("gallery-close")
            }
            .overlay {
                Text(verbatim: "\(page + 1) / \(album.photos.count)")
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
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
