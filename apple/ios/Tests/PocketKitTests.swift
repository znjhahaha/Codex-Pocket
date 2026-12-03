import XCTest
import SwiftUI
import UIKit
@testable import CodexPocket

final class PocketKitTests: XCTestCase {
    @MainActor func testEveryAndroidReadingWeightIsRegisteredFromTheAppBundle() throws {
        for face in PocketFontFace.allCases {
            let font = try XCTUnwrap(UIFont(name: face.rawValue, size: 16), face.rawValue)
            XCTAssertEqual(font.familyName, "MiSans")
            XCTAssertEqual(font.fontName, face.rawValue)
        }
        XCTAssertEqual(PFont.uiBody.fontName, "MiSans-Regular")
        XCTAssertNotNil(PFont.licenseURL)
    }

    @MainActor func testUIKitTypeScalesTogetherAndKeepsAndroidLeading() throws {
        let normal = UITraitCollection(preferredContentSizeCategory: .large)
        let larger = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraLarge)
        let body = PFont.uiFont(PType.body, compatibleWith: normal)
        let largeBody = PFont.uiFont(PType.body, compatibleWith: larger)
        let title = PFont.uiFont(PType.titleLarge, compatibleWith: larger)
        XCTAssertEqual(body.pointSize, 16, accuracy: 0.01)
        XCTAssertGreaterThan(largeBody.pointSize, body.pointSize)
        XCTAssertEqual(title.pointSize / largeBody.pointSize, 21.0 / 16.0, accuracy: 0.01)
        let attributes = PFont.uiAttributes(compatibleWith: normal)
        let paragraph = try XCTUnwrap(attributes[.paragraphStyle] as? NSParagraphStyle)
        XCTAssertEqual(paragraph.minimumLineHeight, 26)
        XCTAssertEqual(paragraph.maximumLineHeight, 26)
    }

    @MainActor func testPrimaryActionsKeepPocketArtwork() throws {
        let expected = [
            "line.3.horizontal.decrease": "Tune", "square.and.pencil": "Edit",
            "arrow.up.circle.fill": "ArrowUpward", "paperclip": "Link", "lock.shield": "ShieldCheck"
        ]
        for (alias, name) in expected {
            XCTAssertEqual(PocketSymbols.assetName(for: alias), "Pocket." + name)
            XCTAssertEqual(PocketSymbols.assetName(for: name), "Pocket." + name)
            XCTAssertEqual(PocketSymbols.assetName(for: "Pocket." + name), "Pocket." + name)
            XCTAssertNotNil(UIImage(named: "Pocket." + name))
        }
        for name in Set(PocketSymbols.names.values) {
            XCTAssertNotNil(PocketSymbols.drawnImage(for: name) ?? UIImage(named: "Pocket." + name), name)
        }
        XCTAssertNotNil(PocketSymbols.drawnImage(for: "LightningFilled"))
        XCTAssertNotNil(PocketSymbols.drawnImage(for: "bolt.fill"))
        XCTAssertNil(PocketSymbols.assetName(for: "airplayaudio"))
    }

    @MainActor func testIconTargetAndButtonKeepAndroidMinimumHeights() {
        let icon = UIHostingController(rootView: PocketIconButton(icon: "Add", label: "新增", solid: true) {})
        let iconSize = icon.sizeThatFits(in: CGSize(width: 100, height: 200))
        XCTAssertEqual(iconSize.width, 48, accuracy: 0.5)
        XCTAssertEqual(iconSize.height, 48, accuracy: 0.5)
        let button = UIHostingController(rootView: Button("继续") {}.buttonStyle(PocketButtonStyle(primary: true))
            .environment(\.dynamicTypeSize, .large))
        let buttonSize = button.sizeThatFits(in: CGSize(width: 300, height: 200))
        XCTAssertEqual(buttonSize.height, 50, accuracy: 0.5)
        let largeButton = UIHostingController(rootView: Button("继续") {}.buttonStyle(PocketButtonStyle(primary: true))
            .environment(\.dynamicTypeSize, .accessibility3))
        XCTAssertGreaterThan(largeButton.sizeThatFits(in: CGSize(width: 300, height: 300)).height, buttonSize.height)
    }

}
