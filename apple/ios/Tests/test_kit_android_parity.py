"""Source/resource parity checks that also run without an Apple SDK.

Run with: python apple/ios/Tests/test_kit_android_parity.py
Runtime font registration and SwiftUI layout are covered by PocketKitTests.
"""
import re
import unittest
from pathlib import Path
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[3]
ANDROID = ROOT / "android/app/src/main"
UI = ROOT / "apple/ios/UI"
TOKENS = (ANDROID / "java/dev/codexpocket/app/ui/kit/PocketTokens.kt").read_text(encoding="utf-8")


class AndroidKitParityTests(unittest.TestCase):
    def test_primary_action_aliases_reuse_pocket_assets(self):
        source = (UI / "PocketSymbols.swift").read_text(encoding="utf-8")
        aliases = dict(re.findall(r'"([^"\n]+)": "([^"\n]+)"', source))
        expected = {
            "line.3.horizontal.decrease": "Tune", "square.and.pencil": "Edit",
            "arrow.up.circle.fill": "ArrowUpward", "paperclip": "Link", "lock.shield": "ShieldCheck",
        }
        for alias, name in expected.items():
            self.assertEqual(aliases.get(alias), name, alias)
        catalog = ROOT / "apple/ios/Resources/Assets.xcassets/PocketIcons"
        for name in set(aliases.values()):
            if name == "LightningFilled":
                self.assertIn('M13 2L4 14h7l-1 8 10-12h-7z', source)
                continue
            self.assertTrue((catalog / f"Pocket.{name}.imageset/icon.svg").is_file(), name)

    def test_every_color_role_matches_both_android_palettes(self):
        palettes = []
        for mode in ("Light", "Dark"):
            block = re.search(rf"Pocket{mode}Colors = PocketColors\((.*?)\n\)", TOKENS, re.S)[1]
            palettes.append(dict((name, int(rgb, 16) if rgb else 0xFFFFFF) for name, rgb in
                                 re.findall(r"(\w+) = Color(?:\(0xFF([0-9A-F]+)\)|\.White)", block)))
        source = "\n".join(p.read_text(encoding="utf-8") for p in UI.glob("Pocket*.swift"))
        actual = {name: (int(light, 16), int(dark, 16)) for name, light, dark in
                  re.findall(r"static let (\w+) = adaptive\(0x([0-9A-F]+), 0x([0-9A-F]+)\)", source)}
        for name, light in palettes[0].items():
            with self.subTest(role=name):
                self.assertEqual(actual.get(name), (light, palettes[1][name]))

    def test_reading_sizes_leading_and_tracking_match_android(self):
        path = UI / "PocketTypography.swift"
        self.assertTrue(path.exists(), "The shared reading scale is missing")
        source = path.read_text(encoding="utf-8")
        actual = {name: (int(size), int(line), face, float(tracking or 0)) for name, size, line, face, tracking in
                  re.findall(r"static let (\w+) = PocketTextStyle\(size: (\d+), lineHeight: (\d+), face: \.(\w+)(?:, tracking: (-?[\d.]+))?\)", source)}
        weights = {"SemiBold": "semibold", "Medium": "medium", "Normal": "regular", "": "regular"}
        for name, size, line, weight, tracking in re.findall(
                r"(\w+) = reading\((\d+), (\d+)(?:, FontWeight\.(\w+))?(?:, (-?[\d.]+)f)?\)", TOKENS):
            with self.subTest(style=name):
                self.assertEqual(actual.get(name), (int(size), int(line), weights[weight], float(tracking or 0)))

    def test_fonts_and_license_are_the_actual_android_resources(self):
        fonts = ROOT / "apple/ios/Resources/Fonts"
        project = (ROOT / "apple/project.yml").read_text(encoding="utf-8")
        for weight in ("regular", "medium", "semibold", "bold"):
            name = f"misans_{weight}.ttf"
            with self.subTest(font=name):
                target = fonts / name
                self.assertTrue(target.exists(), f"Missing Android reading font: {name}")
                self.assertEqual(target.read_bytes(), (ANDROID / "res/font" / name).read_bytes())
                self.assertRegex(project, rf"(?m)^\s+- {re.escape(name)}$")
        for name in ("misans-license.txt", "misans-license.pdf"):
            self.assertTrue((fonts / name).exists())
            self.assertEqual((fonts / name).read_bytes(), (ANDROID / "assets" / name).read_bytes())

    def test_android_icon_names_resolve_without_native_substitution(self):
        android = (ANDROID / "java/dev/codexpocket/app/ui/PocketIcons.kt").read_text(encoding="utf-8")
        swift = (UI / "PocketSymbols.swift").read_text(encoding="utf-8")
        self.assertIn("static func assetName(for", swift)
        catalog = ROOT / "apple/ios/Resources/Assets.xcassets/PocketIcons"
        for name, arguments in re.findall(r'icon\("(\w+)",\s*((?:"[^"]+"\s*,?\s*)+)\)', android):
            paths = re.findall(r'"([^"]+)"', arguments)
            with self.subTest(icon=name):
                document = ET.parse(catalog / f"Pocket.{name}.imageset/icon.svg")
                shapes = document.findall("{http://www.w3.org/2000/svg}path")
                self.assertEqual([shape.attrib["d"] for shape in shapes], paths)
                self.assertTrue(all(shape.attrib["stroke-width"] == "1.65" for shape in shapes))

    def test_shared_controls_do_not_inherit_system_visuals(self):
        source = "\n".join((UI / name).read_text(encoding="utf-8") for name in
                           ("PocketKit.swift", "PocketGlass.swift"))
        for forbidden in ("Form {", "GroupBox", ".glassEffect(", ".glassProminent", ".regularMaterial", "ContentUnavailableView"):
            with self.subTest(default=forbidden):
                self.assertNotIn(forbidden, source)
        all_kit = "\n".join(p.read_text(encoding="utf-8") for p in UI.glob("Pocket*.swift"))
        for api in ("struct PocketTextFieldStyle", "struct PocketToggleStyle", "struct PocketIconButton", "func pocketPanel("):
            self.assertIn(api, all_kit)


if __name__ == "__main__":
    unittest.main()
