"""Carry the authoritative Pocket outline paths into Xcode vector assets."""
from pathlib import Path
import json
import re

root = Path(__file__).resolve().parents[2]
source = root / "android/app/src/main/java/dev/codexpocket/app/ui/PocketIcons.kt"
destination = root / "apple/ios/Resources/Assets.xcassets/PocketIcons"
destination.mkdir(parents=True, exist_ok=True)
(destination / "Contents.json").write_text(json.dumps({"info": {"author": "xcode", "version": 1}}) + "\n")
count = 0
def write_icon(name, paths):
    folder = destination / f"Pocket.{name}.imageset"
    folder.mkdir(exist_ok=True)
    svg = '<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24">'
    svg += ''.join(f'<path d="{path}" fill="none" stroke="black" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"/>' for path in paths)
    svg += '</svg>\n'
    (folder / "icon.svg").write_text(svg, encoding="utf-8")
    (folder / "Contents.json").write_text(json.dumps({"images": [{"filename": "icon.svg", "idiom": "universal"}], "info": {"author": "xcode", "version": 1}, "properties": {"preserves-vector-representation": True, "template-rendering-intent": "template"}}, indent=2) + "\n")
for match in re.finditer(r'val (\w+): ImageVector by lazy \{ icon\("\w+",\s*((?:"[^"]+"\s*,?\s*)+)\)', source.read_text(encoding="utf-8")):
    name, literals = match.groups()
    write_icon(name, re.findall(r'"([^"]+)"', literals))
    count += 1
assistant = (source.parent / "AssistantVisuals.kt").read_text(encoding="utf-8")
head = re.search(r'const val Head = "([^"]+)"', assistant).group(1)
write_icon("AssistantHead", [head])
for match in re.finditer(r'val (\w+): ImageVector by lazy \{\s*icon\(\s*"\w+",\s*((?:(?:"[^"]+"|AssistantGlyphs.Head)\s*,?\s*)+)\)', assistant):
    name, literals = match.groups()
    paths = re.findall(r'"([^"]+)"', literals)
    if 'AssistantGlyphs.Head' in literals: paths.insert(0, head)
    write_icon("Assistant" + name, paths)
print(f"Generated {count} vector assets from PocketIcons.kt")
