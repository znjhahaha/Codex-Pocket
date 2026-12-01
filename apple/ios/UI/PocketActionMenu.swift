import SwiftUI
import UIKit

struct PocketMenuAction {
    let title: String
    let icon: String
    let perform: () -> Void
    init(_ title: String, icon: String, perform: @escaping () -> Void) { self.title = title; self.icon = icon; self.perform = perform }
}

/// A single native accessibility target remains tappable while the UIKit
/// composer is first responder. The system owns menu placement and dismissal.
struct PocketActionMenu: UIViewRepresentable {
    let title: String
    let identifier: String
    let actions: [PocketMenuAction]
    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.showsMenuAsPrimaryAction = true
        button.setImage(UIImage(named: "Pocket.MoreHoriz")?.withRenderingMode(.alwaysTemplate) ?? UIImage(systemName: "ellipsis"), for: .normal)
        return button
    }
    func updateUIView(_ button: UIButton, context: Context) {
        button.accessibilityLabel = title; button.accessibilityIdentifier = identifier
        button.tintColor = UIColor(PColor.ink)
        button.menu = UIMenu(children: actions.map { action in
            let image = PocketSymbols.names[action.icon].flatMap { UIImage(named: "Pocket." + $0) } ?? UIImage(systemName: action.icon)
            return UIAction(title: action.title, image: image) { _ in action.perform() }
        })
    }
}
