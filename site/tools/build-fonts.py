"""Subsets the site's fonts to the characters the page actually uses.

Run from the repository root after the page's words change:
    python site/tools/build-fonts.py [directory holding SourceHanSansCN-*.otf]
Source Han Sans CN 1.000 (Apache-2.0) comes from the fonts installed for this user.
Both inputs must match that release; the published license and NOTICE are in assets/fonts.
Geist is kept whole under OFL.
"""
import sys
from html.parser import HTMLParser
from pathlib import Path

from fontTools import subset
from fontTools.ttLib import TTFont

ROOT = Path(__file__).resolve().parents[2]
PUBLIC = ROOT / "site" / "public"
OUT = PUBLIC / "assets" / "fonts"
SHS = Path(sys.argv[1]) if len(sys.argv) > 1 else Path.home() / "AppData/Local/Microsoft/Windows/Fonts"
HEAVY = set()

def validate(source):
    with TTFont(source) as font:
        version = font["name"].getDebugName(5) or ""
        license_url = font["name"].getDebugName(14) or ""
        if (font["head"].fontRevision != 1.0 or not version.startswith("Version 1.000;")
                or "apache.org/licenses/LICENSE-2.0" not in license_url):
            raise ValueError(f"{source}: expected Source Han Sans CN 1.000 (Apache-2.0); "
                             "update the source, bundled license and NOTICE together to change releases")


class Words(HTMLParser):
    def __init__(self):
        super().__init__()
        self.stack, self.all, self.heavy = [], set(), set()

    def handle_starttag(self, tag, attrs):
        if tag in {"br", "meta", "link", "input", "use", "path", "circle", "rect", "stop", "mpath"}:
            return
        classes = set((dict(attrs).get("class") or "").split())
        self.stack.append(bool(classes & HEAVY) or (bool(self.stack) and self.stack[-1]))
        for name, value in attrs:
            if name in {"aria-label", "content", "alt", "title"} and value:
                self.all.update(value)

    def handle_endtag(self, tag):
        if self.stack and tag not in {"br", "meta", "link", "input", "use", "path", "circle", "rect", "stop", "mpath"}:
            self.stack.pop()

    def handle_data(self, data):
        self.all.update(data)
        if self.stack and self.stack[-1]:
            self.heavy.update(data)


def build(source, target, text, **options):
    font = TTFont(source, **options)
    chosen = subset.Options(flavor="woff2", layout_features=["kern", "liga", "tnum", "calt", "palt"], desubroutinize=True,
                            name_IDs=[0, 1, 2, 5, 13, 14], notdef_outline=True, drop_tables=["DSIG", "vhea", "vmtx", "VORG"])
    worker = subset.Subsetter(chosen)
    worker.populate(text="".join(sorted(text)))
    worker.subset(font)
    font.flavor = "woff2"
    font.save(target)
    print(f"{target.name}: {len(text)} characters, {target.stat().st_size / 1024:.1f} KB")


words = Words()
words.feed((PUBLIC / "index.html").read_text(encoding="utf-8"))
script = (PUBLIC / "assets" / "site.js").read_text(encoding="utf-8")
words.all.update(ch for ch in script if ord(ch) > 0x2000)
wide = {ch for ch in words.all if ord(ch) > 0x2E7F} | set("，。、：；！？「」（）《》·…—“”‘’›−")

# Check both inputs before replacing either public subset.
for weight in ("Regular", "Bold"):
    validate(SHS / f"SourceHanSansCN-{weight}.otf")
OUT.mkdir(parents=True, exist_ok=True)
build(SHS / "SourceHanSansCN-Regular.otf", OUT / "shs-400.woff2", wide)
build(SHS / "SourceHanSansCN-Bold.otf", OUT / "shs-700.woff2", wide)
