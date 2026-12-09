"""Run the product inspector in a browser, with synthetic data only."""
import json
from pathlib import Path
from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / '.local' / 'preview-inspector-tests'
OUT.mkdir(parents=True, exist_ok=True)
source = (ROOT / 'android/app/src/main/java/dev/codexpocket/app/data/PreviewReport.kt').read_text(encoding='utf-8')
script = source.split('val INSPECT = """', 1)[1].split('""".trimIndent()', 1)[0].replace('$BRIDGE', 'PocketPreview')
failures = []
results = {}
def check(condition, message):
    if not condition:
        failures.append(message)

PAGE = '''<html><head><meta name="viewport" content="width=device-width, initial-scale=1"><style data-vite-dev-id="D:/shop/src/App.css">.card{}</style></head>
  <body style="margin:0;font:16px sans-serif">
  <div id="top" style="padding:12px">
    <button id="one">One</button><button id="two">Two</button><button id="three">Three</button>
    <label for="password">Password</label>
    <input id="password" type="password" value="synthetic-secret-42">
    <input id="token" type="text" autocomplete="one-time-code" value="synthetic-token-12" placeholder="Code">
    <textarea id="note">private-draft-content</textarea>
  </div>
  <div id="grid" style="display:flex;gap:8px;padding:12px">
    <div class="card" id="c1" style="width:90px;height:60px;background:#ddd"><span>Alpha</span></div>
    <div class="card" id="c2" style="width:90px;height:60px;background:#ddd"><span>Beta</span></div>
    <div class="card" id="c3" style="width:90px;height:60px;background:#ddd"><span>Gamma</span></div>
  </div>
  <h3 id="cut" style="padding:0 12px"><span class="ch" style="display:inline-block">口</span><span class="ch" style="display:inline-block">袋</span><span class="ch" style="display:inline-block">里</span><span class="ch" style="display:inline-block">的</span><span class="ch" style="display:inline-block">本</span><span class="ch" style="display:inline-block">子</span></h3>
  <p id="links" style="padding:0 12px"><a href="#a">首</a> <a href="#b">文</a> <a href="#c">下</a></p>
  <div id="many" style="padding:12px">''' + ''.join(f'<p id="p{i}" style="margin:4px 0">Row {i}</p>' for i in range(14)) + '''</div>
  <div style="height:1600px"></div><h2 id="far">Far below</h2><div style="height:900px"></div><footer id="foot" data-source="src/Foot.tsx" data-inspector-line="7">Foot</footer>
  </body></html>'''

def boxes(page):
    return page.evaluate('() => Array.from(document.querySelector("#__pocket_pins").children).filter(x => x.firstChild && x.firstChild.textContent).map(x => x.firstChild.textContent)')

with sync_playwright() as p:
    browser = p.chromium.launch(headless=True)
    context = browser.new_context(viewport={'width': 412, 'height': 800}, has_touch=True, reduced_motion='reduce')
    page = context.new_page()
    page.set_content(PAGE)
    page.evaluate('''() => {window.received=[];window.marks=[];window.PocketPreview={log(){},pick(text){received.push(JSON.parse(text));},mark(kind,number){marks.push([kind,number]);}}}''')
    page.evaluate(script)
    audit = page.evaluate('() => __pocketInspect.audit()')
    results['audit'] = json.loads(audit)
    check('synthetic-secret-42' not in audit, 'Password value leaked into audit')
    check('synthetic-token-12' not in audit, 'OTP value leaked into audit')
    check('private-draft-content' not in audit, 'Textarea value leaked into audit')
    # Where the page's sources are: a dev server's injected style names its file, and an element says where it was written.
    check(results['audit'].get('sheets') == ['D:/shop/src/App.css'] and results['audit'].get('scripts') == [], 'The page did not name its own style sheets')
    check([row.get('source') for row in results['audit']['elements'] if row['selector'] == '#foot'] == ['src/Foot.tsx:7'], 'An element did not say where it was written')

    # Numbers are never used twice, and a removed mark is gone from the page.
    page.evaluate('() => __pocketInspect.enable()')
    page.locator('#one').click()
    page.locator('#two').click()
    page.evaluate('() => __pocketInspect.remove(2)')
    page.locator('#three').click()
    results['numbers'] = boxes(page)
    check(results['numbers'] == ['1', '3'], 'Deleted final pin number reused')
    page.evaluate('() => __pocketInspect.remove(3)')
    check(boxes(page) == ['1'], 'Native remove cannot remove new pin')

    # The same element tapped again is the same mark, said to the app as a selection.
    page.evaluate('() => {__pocketInspect.clear(); received=[]; marks=[];}')
    for _ in range(5):
        page.locator('#one').click()
    results['same'] = page.evaluate('() => ({drawn: document.querySelectorAll("#__pocket_pins > div").length, reported: received.length, marks})')
    check(results['same']['drawn'] == 1 and results['same']['reported'] == 1, 'An element tapped again was marked again')
    check(results['same']['marks'] == [['select', 1]] * 4, 'A second tap did not select the existing mark')

    # A touch is a tap too, and what a field holds is never read.
    page.touchscreen.tap(*[page.locator('#password').bounding_box()[k] + 4 for k in ('x', 'y')])
    page.wait_for_timeout(450)
    picked = page.evaluate('() => received[received.length - 1]')
    results['field'] = picked
    check(picked and picked['selector'] == '#password', 'A touch did not pick the element under it')
    check('synthetic-secret-42' not in json.dumps(page.evaluate('() => received')), 'Password value leaked into a pick')
    check(page.evaluate('() => document.querySelectorAll("#__pocket_pins > div").length') == 2, 'The lit candidate stayed after the tap')

    # Twelve marks at most, and the thirteenth says so.
    page.evaluate('() => {__pocketInspect.clear(); received=[]; marks=[];}')
    for i in range(13):
        page.locator(f'#p{i}').click()
    results['limited'] = page.evaluate('() => ({drawn: document.querySelectorAll("#__pocket_pins > div").length, reported: received.length, last: marks[marks.length - 1]})')
    check(results['limited'] == {'drawn': 12, 'reported': 12, 'last': ['full', 0]}, 'Pin limit differs from native list')

    # A mark stays on its element when the page moves it.
    page.evaluate('() => {__pocketInspect.clear(); received=[]; marks=[];}')
    page.locator('#c2').click(position={'x': 80, 'y': 50})
    before = page.evaluate('() => document.querySelector("#__pocket_pins > div").style.transform')
    page.evaluate('() => { document.querySelector("#top").style.paddingBottom = "140px"; }')
    page.wait_for_timeout(120)
    after = page.evaluate('() => ({mark: document.querySelector("#__pocket_pins > div").style.transform, el: (r => [Math.round(r.left + scrollX), Math.round(r.top + scrollY)])(document.querySelector("#c2").getBoundingClientRect())})')
    results['follow'] = {'before': before, 'after': after}
    check(before != after['mark'] and after['mark'] == f"translate({after['el'][0]}px, {after['el'][1]}px)", 'A mark did not follow its element')

    # A box drawn round several things is one mark for the region; round one thing, that thing; a tap in box mode still picks.
    page.evaluate('() => {__pocketInspect.clear(); received=[]; marks=[]; __pocketInspect.enable("box");}')
    grid = page.locator('#grid').bounding_box()
    page.mouse.move(grid['x'] + 4, grid['y'] + 4); page.mouse.down()
    page.mouse.move(grid['x'] + 120, grid['y'] + 40, steps=4)
    page.mouse.move(grid['x'] + 12 + 90 + 8 + 90 + 6, grid['y'] + 12 + 60 + 6, steps=4)
    drawing = page.evaluate('() => document.querySelectorAll("#__pocket_pins > div").length')
    page.mouse.up()
    page.wait_for_timeout(250)
    region = page.evaluate('() => received[0]')
    results['region'] = region
    check(drawing == 1, 'No box was drawn while dragging')
    check(region and region['region'] is True and region['count'] == 2 and region['parts'] == ['#c1', '#c2'], 'A dragged box did not take the two cards inside it')
    check(region and region['selector'] == '#grid' and 'Alpha' in region['text'] and 'Beta' in region['text'], 'A region is not named by what holds it')
    check(page.evaluate('() => document.querySelectorAll("#__pocket_pins > div").length') == 1, 'The drawn box stayed after it was let go')
    c3 = page.locator('#c3').bounding_box()
    page.mouse.move(c3['x'] - 4, c3['y'] - 4); page.mouse.down()
    page.mouse.move(c3['x'] + 50, c3['y'] + 30, steps=3); page.mouse.move(c3['x'] + 96, c3['y'] + 66, steps=3); page.mouse.up()
    page.wait_for_timeout(250)
    single = page.evaluate('() => received[1]')
    check(single and single['region'] is False and single['selector'] == '#c3', 'A box round one thing did not pick that thing')
    # With a finger: the page does not scroll under a box, and a still finger is a tap.
    cdp = context.new_cdp_session(page)
    def touch(kind, x=None, y=None):
        points = [] if x is None else [{'x': x, 'y': y}]
        cdp.send('Input.dispatchTouchEvent', {'type': kind, 'touchPoints': points})
    scroll_before = page.evaluate('() => scrollY')
    touch('touchStart', 200, 500); touch('touchMove', 200, 420); touch('touchMove', 200, 300); touch('touchEnd')
    page.wait_for_timeout(250)
    check(page.evaluate('() => scrollY') == scroll_before, 'The page scrolled while a box was being drawn')
    one = page.locator('#one').bounding_box()
    touch('touchStart', one['x'] + 6, one['y'] + 6); touch('touchEnd')
    page.wait_for_timeout(450)
    tapped = page.evaluate('() => received[received.length - 1]')
    results['box_tap'] = tapped
    check(tapped and tapped['selector'] == '#one', 'A tap in box mode did not pick the element')
    # In tap mode a finger still scrolls the page.
    page.evaluate('() => __pocketInspect.enable("tap")')
    touch('touchStart', 200, 600); touch('touchMove', 200, 500); touch('touchMove', 200, 300); touch('touchMove', 200, 200); touch('touchEnd')
    page.wait_for_timeout(400)
    check(page.evaluate('() => scrollY') > scroll_before, 'The page no longer scrolls while pointing')

    # What the page does to itself is not the reader pointing: a script's own click goes through to the page, unmarked.
    page.evaluate('() => {__pocketInspect.clear(); received=[]; marks=[]; scrollTo(0, 0); __pocketInspect.enable("tap"); window.own=0; document.querySelector("#two").addEventListener("click", () => own++); document.querySelector("#two").click();}')
    check(page.evaluate('() => [own, received.length]') == [1, 0], "A script's own click was taken as a mark")
    # A mark on something the page has covered or made invisible is not drawn, and is not in any picture, until it shows again.
    page.locator('#one').click()
    page.wait_for_timeout(200)
    page.evaluate('() => { const c = document.createElement("div"); c.id = "cover"; c.style.cssText = "position:fixed;left:0;top:0;width:100%;height:120px;background:#fff"; document.body.appendChild(c); }')
    page.wait_for_timeout(300)
    covered = page.evaluate('() => [document.querySelector("#__pocket_pins > div").style.visibility, __pocketInspect.inView()]')
    page.evaluate('() => document.querySelector("#cover").remove()')
    page.wait_for_timeout(300)
    shown_again = page.evaluate('() => [document.querySelector("#__pocket_pins > div").style.visibility, __pocketInspect.inView()]')
    results['covered'] = [covered, shown_again]
    check(covered == ['hidden', '[]'] and shown_again == ['visible', '[1]'], 'A mark on something covered was still drawn')
    page.evaluate('() => document.querySelector("#one").style.opacity = "0"')
    page.wait_for_timeout(300)
    check(page.evaluate('() => document.querySelector("#__pocket_pins > div").style.visibility') == 'hidden', 'A mark on something invisible was still drawn')
    page.evaluate('() => document.querySelector("#one").style.opacity = ""')
    # A heading cut into one span per character is marked whole; a short link among links is still that link.
    page.evaluate('() => {__pocketInspect.clear(); received=[]; marks=[]; scrollTo(0, 0);}')
    page.locator('#cut span').nth(4).click()
    page.locator('#links a').nth(1).click()
    results['cut'] = page.evaluate('() => received.map(r => [r.selector, r.text])')
    check(results['cut'] == [['#cut', '口袋里的本子'], ['#links > a:nth-of-type(2)', '文']], 'A character of a cut-up heading was marked instead of the heading')
    # Turned edge-on, a marked element has a place but nothing to see: its mark waits.
    page.evaluate('() => { document.querySelector("#cut").style.transform = "rotateX(90deg)"; }')
    page.wait_for_timeout(300)
    check(page.evaluate('() => document.querySelector("#__pocket_pins > div").style.visibility') == 'hidden', 'A mark on something turned edge-on was still drawn')
    page.evaluate('() => { document.querySelector("#cut").style.transform = ""; }')
    page.wait_for_timeout(300)
    check(page.evaluate('() => document.querySelector("#__pocket_pins > div").style.visibility') == 'visible', 'A mark did not come back with its element')
    # For pictures: each mark can be brought back into view, and the page says which marks are in view.
    page.evaluate('() => {__pocketInspect.clear(); received=[]; marks=[]; scrollTo(0, 0);}')
    page.locator('#one').click()
    page.evaluate('() => document.querySelector("#far").scrollIntoView()')
    page.locator('#far').click()
    check(json.loads(page.evaluate('() => __pocketInspect.inView()')) == [2], 'Marks in view are wrong after scrolling down')
    page.evaluate('() => __pocketInspect.reveal(1)')
    check(json.loads(page.evaluate('() => __pocketInspect.inView()')) == [1], 'A mark was not brought back for its picture')
    where = json.loads(page.evaluate('() => __pocketInspect.where()'))
    page.evaluate('() => __pocketInspect.reveal(2)')
    check(json.loads(page.evaluate('() => __pocketInspect.inView()')) == [2], 'The second mark was not brought back')
    page.evaluate(f'() => __pocketInspect.back({where["x"]}, {where["y"]})')
    check(page.evaluate('() => scrollY') == where['y'], 'The page was not put back where it was')
    page.evaluate('() => __pocketInspect.select(2, 0.5)')
    far = page.locator('#far').bounding_box()
    check(0 <= far['y'] <= 400, 'A selected mark was not brought into the open half of the window')
    page.screenshot(path=str(OUT / 'inspector-fixed.png'))
    page.evaluate('() => __pocketInspect.disable()')
    page.locator('#three').click()
    check(page.evaluate('() => received.length') == 2, 'A click was taken after pointing was switched off')
    browser.close()
results['failures'] = failures
(OUT / 'inspector-regression-results.json').write_text(json.dumps(results, ensure_ascii=False, indent=2), encoding='utf-8')
print(json.dumps({'failures': failures, 'numbers': results.get('numbers'), 'limited': results.get('limited'), 'region': results.get('region')}, ensure_ascii=False))
raise SystemExit(bool(failures))
