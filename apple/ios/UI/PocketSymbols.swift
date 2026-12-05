import SwiftUI
import UIKit

/// Android PocketIcons.kt paths, already present in the Pocket vector asset catalog.
/// SF symbols are used only for actions that have no Pocket artwork.
enum PocketSymbols {
    static let names: [String: String] = [
        "terminal": "Terminal", "terminal.fill": "Terminal", "chevron.left.forwardslash.chevron.right": "Code",
        "lightbulb": "Lightbulb", "lightbulb.fill": "Lightbulb", "bolt": "Lightning", "bolt.fill": "LightningFilled",
        "arrow.right": "ArrowForward", "arrow.left": "ArrowBack", "arrow.up": "ArrowUpward", "arrow.down": "ArrowDownward",
        "chevron.right": "ChevronRight", "chevron.left": "ChevronLeft", "chevron.down": "ExpandMore", "chevron.up": "ExpandLess",
        "bubble.left": "ChatBubbleOutline", "bubble.left.and.bubble.right": "ChatBubbleOutline", "bubble.left.and.text.bubble.right": "ChatBubbleOutline",
        "bell": "NotificationsNone", "desktopcomputer": "Computer", "display": "Computer", "iphone": "PhoneAndroid", "laptopcomputer": "Computer",
        "plus": "Add", "xmark": "Close", "magnifyingglass": "Search", "ellipsis": "MoreHoriz", "pencil": "Edit",
        "doc.on.doc": "ContentCopy", "doc": "Description", "doc.text": "Description", "folder": "Folder", "folder.fill": "Folder", "folder.badge.plus": "FolderOpen",
        "photo": "Image", "camera": "PhotoCamera", "checklist": "Checklist", "list.bullet": "ListTree", "list.bullet.rectangle": "Checklist",
        "checkmark.circle": "CheckCircle", "checkmark.circle.fill": "CheckCircle", "exclamationmark.circle": "ErrorOutline", "info.circle": "Info",
        "play.circle": "PlayCircle", "stop.circle": "StopCircle", "lock": "Lock", "lock.fill": "Lock", "link": "Link", "arrow.triangle.branch": "CallSplit",
        "arrow.clockwise": "Refresh", "gearshape": "Settings", "slider.horizontal.3": "Tune", "pin": "PushPin", "pin.fill": "PushPin",
        "trash": "DeleteOutline", "archivebox": "Inventory2", "qrcode.viewfinder": "QrCodeScanner", "sparkles": "AutoAwesome", "at": "AlternateEmail",
        "checkmark": "Check", "moon": "Moon", "sun.max": "Sun", "power": "Power", "checkmark.shield": "ShieldCheck", "wifi": "Wifi",
        "book": "BookOpen", "book.closed": "BookOpen", "wrench": "Wrench", "globe": "Globe", "person.2": "Users", "brain": "AgentBrain",
        "mic": "Mic", "mic.fill": "Mic", "square.and.arrow.up": "Share", "play.fill": "Play", "pause.fill": "Pause", "arrow.down.to.line": "Download",
        "shippingbox": "Cube", "cursorarrow": "PointerFrame",
        "sparkle": "Sparkle", "square.and.pencil": "Edit", "text.bubble": "ChatBubbleOutline",
        "text.append": "PlaylistAdd", "line.3.horizontal.decrease": "Tune",
        "line.3.horizontal.decrease.circle": "Tune", "arrow.up.circle.fill": "ArrowUpward",
        "arrow.down.circle": "Download", "arrow.down.circle.fill": "Download",
        "stop.fill": "StopCircle", "pause": "Pause", "pause.circle": "Pause", "play": "Play",
        "photo.on.rectangle.angled": "Image", "photo.fill": "Image",
        "bubble.left.fill": "ChatBubbleOutline", "bell.fill": "NotificationsNone",
        "gearshape.fill": "Settings", "trash.fill": "DeleteOutline", "archivebox.fill": "Inventory2",
        "paperclip": "Link", "lock.shield": "ShieldCheck", "lock.shield.fill": "ShieldCheck",
        "calendar.badge.clock": "PendingActions", "clock": "PendingActions", "clock.fill": "PendingActions",
        "circle": "RadioButtonUnchecked", "circle.dashed": "LoaderCircle",
        "point.3.connected.trianglepath.dotted": "Devices", "iphone.and.arrow.forward": "PhoneAndroid",
        "waveform": "Mic", "record.circle": "Mic", "checkmark.circle.badge.questionmark": "CheckCircle",
        "arrow.down.to.line.compact": "ArrowDownToLine", "rectangle.expand.vertical": "OpenInFull"
    ]

    static func assetName(for symbol: String) -> String? {
        if let name = names[symbol] { return name == "LightningFilled" ? nil : "Pocket." + name }
        let name = symbol.hasPrefix("Pocket.") ? symbol : "Pocket." + symbol
        return UIImage(named: name) == nil ? nil : name
    }

    static func drawnImage(for symbol: String) -> UIImage? {
        let name = names[symbol] ?? (symbol.hasPrefix("Pocket.") ? String(symbol.dropFirst(7)) : symbol)
        return name == "LightningFilled" ? lightningFilled : nil
    }

    // The sole filled PocketIcons path is not part of the outline SVG catalog.
    // M13 2L4 14h7l-1 8 10-12h-7z, copied from PocketIcons.LightningFilled.
    private static let lightningFilled: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { _ in
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 13, y: 2))
        for point in [CGPoint(x: 4, y: 14), CGPoint(x: 11, y: 14), CGPoint(x: 10, y: 22), CGPoint(x: 20, y: 10), CGPoint(x: 13, y: 10)] {
            path.addLine(to: point)
        }
        path.close()
        UIColor.black.setFill()
        path.fill()
    }.withRenderingMode(.alwaysTemplate)
}

extension Image {
    init(pocket symbol: String) {
        if let drawn = PocketSymbols.drawnImage(for: symbol) { self = Image(uiImage: drawn).renderingMode(.template) }
        else if let name = PocketSymbols.assetName(for: symbol) { self = Image(name).renderingMode(.template) }
        else { self = Image(systemName: symbol) }
    }
}

struct PocketLabel: View {
    let title: String
    let icon: String
    init(_ title: String, icon: String) { self.title = title; self.icon = icon }
    var body: some View {
        Label { Text(title) } icon: {
            PocketGlyph(icon: icon, size: 18).accessibilityHidden(true)
        }
    }
}

enum PocketMotion {
    static let press = Animation.interpolatingSpring(stiffness: 900, damping: 2 * 0.82 * 30)
    static let release = Animation.spring(response: 0.34, dampingFraction: 0.68)
    static let page = Animation.spring(response: 0.44, dampingFraction: 1)
    static let morph = Animation.spring(response: 0.36, dampingFraction: 0.84)
    static let unfold = Animation.spring(response: 0.46, dampingFraction: 0.86)
    static let follow = Animation.spring(response: 0.24, dampingFraction: 0.86)
    static let state = Animation.interpolatingSpring(stiffness: 420, damping: 2 * 0.85 * sqrt(420))
    static let color = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.14)
    static let entrance = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.22)
    static let exit = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.14)
}

/// Applies one motion policy to custom page, control and progress animations.
struct PocketMotionPolicy: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast
    @StateObject private var power = PocketPowerState.shared
    var allowed: Bool { !reduced && contrast != .increased && !power.lowPower && !PocketAccessibilityFixture.reducedEffects }
    var glassAllowed: Bool { contrast != .increased && !power.lowPower && !PocketAccessibilityFixture.reducedEffects }
    func animation(_ value: Animation) -> Animation? { allowed ? value : nil }
}

private final class PocketPowerState: ObservableObject {
    static let shared = PocketPowerState()
    @Published var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var observer: NSObjectProtocol?
    init() {
        observer = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
}
