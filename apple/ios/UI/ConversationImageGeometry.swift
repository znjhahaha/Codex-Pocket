import Foundation

/// ImageGallery.kt. Both poses reserve the same frame; only layers move.
struct ConversationImageGeometry: Equatable {
    let width: CGFloat
    let height: CGFloat
    let cell: CGFloat
    let card: CGFloat
    let columns: Int
    let shown: Int

    init(count: Int, availableWidth: CGFloat) {
        shown = min(9, max(2, count))
        columns = shown == 2 || shown == 4 ? 2 : 3
        cell = max(1, min(columns == 2 ? 104 : 84, (availableWidth - CGFloat(columns - 1) * 4) / CGFloat(columns)))
        card = min(150, max(1, availableWidth - 30))
        let rows = (shown + columns - 1) / columns
        width = max(cell * CGFloat(columns) + CGFloat(columns - 1) * 4, card + 30)
        height = max(cell * CGFloat(rows) + CGFloat(rows - 1) * 4, card + 24)
    }

    func pose(index: Int, alignEnd: Bool, progress: Double) -> ConversationImagePose {
        let rows = (shown + columns - 1) / columns, row = index / columns
        let inRow = min(columns, shown - row * columns), depth = CGFloat(min(index, 2))
        let gridHeight = cell * CGFloat(rows) + CGFloat(rows - 1) * 4
        let rowWidth = cell * CGFloat(inRow) + CGFloat(inRow - 1) * 4
        let delay = Double(index) * 0.025
        let phase = min(1, max(0, (progress - delay) / (1 - delay)))
        let t = CGFloat(phase * phase * (3 - 2 * phase))
        let fan = t == 0 || t == 1 ? 0 : sin(.pi * t)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        let size = mix(card, cell), rotation = depth * (3.5 * (1 - t) + 3 * fan)
        let deckX = (alignEnd ? width - card - 30 : 0) + depth * 9
        let gridX = (alignEnd ? width - rowWidth : 0) + (cell + 4) * CGFloat(index % columns)
        let x = mix(deckX, gridX) + depth * 3 * fan
        let y = mix((height - card) / 2, (height - gridHeight) / 2 + (cell + 4) * CGFloat(row))
        let radians = rotation * .pi / 180
        let outset = size * (abs(cos(radians)) + abs(sin(radians)) - 1) / 2
        return ConversationImagePose(x: min(max(outset, x), width - size - outset),
                                     y: min(max(outset, y), height - size - outset),
                                     size: size, rotation: rotation, gridFraction: t)
    }
}

struct ConversationImagePose: Equatable {
    let x: CGFloat
    let y: CGFloat
    let size: CGFloat
    let rotation: CGFloat
    let gridFraction: CGFloat
}
