import SwiftUI

/// Pocket's own 24-point outlines. Native-only actions keep their familiar SF symbol.
enum PocketSymbols {
    static let names: [String: String] = [
        "terminal": "Terminal", "terminal.fill": "Terminal", "chevron.left.forwardslash.chevron.right": "Code",
        "lightbulb": "Lightbulb", "lightbulb.fill": "Lightbulb", "bolt": "Lightning", "bolt.fill": "Lightning",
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
        "shippingbox": "Cube", "cursorarrow": "PointerFrame"
    ]
}

extension Image {
    init(pocket symbol: String) {
        if let name = PocketSymbols.names[symbol] { self = Image("Pocket." + name).renderingMode(.template) }
        else { self = Image(systemName: symbol) }
    }
}

struct PocketLabel: View {
    let title: String
    let icon: String
    init(_ title: String, icon: String) { self.title = title; self.icon = icon }
    var body: some View { Label { Text(title) } icon: { Image(pocket: icon).accessibilityHidden(true) } }
}

enum PocketMotion {
    static let press = Animation.interpolatingSpring(stiffness: 900, damping: 2 * 0.82 * 30)
    static let release = Animation.spring(response: 0.34, dampingFraction: 0.68)
    static let page = Animation.spring(response: 0.44, dampingFraction: 1)
    static let morph = Animation.spring(response: 0.36, dampingFraction: 0.84)
    static let unfold = Animation.spring(response: 0.46, dampingFraction: 0.86)
    static let follow = Animation.spring(response: 0.24, dampingFraction: 0.86)
    static let entrance = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.22)
    static let exit = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.14)
}

/// Applies one motion policy to custom page, control and progress animations.
struct PocketMotionPolicy: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast
    @StateObject private var power = PocketPowerState()
    var allowed: Bool { !reduced && contrast != .increased && !power.lowPower && !PocketAccessibilityFixture.reducedEffects }
    func animation(_ value: Animation) -> Animation? { allowed ? value : nil }
}

private final class PocketPowerState: ObservableObject {
    @Published var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var observer: NSObjectProtocol?
    init() {
        observer = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
}
