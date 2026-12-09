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

with sync_playwright() as p:
    browser = p.chromium.launch(headless=True)
    page = browser.new_page(viewport={'width': 412, 'height': 800})
    page.set_content('''<html><body><button id="one">One</button><button id="two">Two</button>
      <button id="three">Three</button><label for="password">Password</label>
      <input id="password" type="password" value="synthetic-secret-42">
      <input id="token" type="text" autocomplete="one-time-code" value="synthetic-token-12" placeholder="Code">
      <textarea id="note">private-draft-content</textarea></body></html>''')
    page.evaluate('''() => {window.received=[];window.PocketPreview={log(){},pick(text){received.push(JSON.parse(text));}}}''')
    page.evaluate(script)
    audit = page.evaluate('() => __pocketInspect.audit()')
    results['audit'] = json.loads(audit)
    check('synthetic-secret-42' not in audit, 'Password value leaked into audit')
    check('synthetic-token-12' not in audit, 'OTP value leaked into audit')
    check('private-draft-content' not in audit, 'Textarea value leaked into audit')
    page.evaluate('() => __pocketInspect.enable()')
    page.locator('#one').click()
    page.locator('#two').click()
    page.evaluate('() => __pocketInspect.remove(2)')
    page.locator('#three').click()
    results['numbers'] = page.evaluate('() => Array.from(document.querySelector("#__pocket_pins").children,x=>x.textContent)')
    check(results['numbers'] == ['1','3'], 'Deleted final pin number reused')
    page.evaluate('() => __pocketInspect.remove(3)')
    check(page.locator('#__pocket_pins > div').count() == 1, 'Native remove cannot remove new pin')
    page.evaluate('() => {__pocketInspect.clear(); received=[];}')
    for _ in range(13):
        page.locator('#one').click()
    results['limited'] = page.evaluate('() => ({drawn:document.querySelector("#__pocket_pins").childElementCount,reported:received.length})')
    check(results['limited'] == {'drawn':12,'reported':12}, 'Pin limit differs from native list')
    page.screenshot(path=str(OUT / 'inspector-fixed.png'))
    browser.close()
results['failures'] = failures
(OUT / 'inspector-regression-results.json').write_text(json.dumps(results,ensure_ascii=False,indent=2),encoding='utf-8')
print(json.dumps({'failures':failures,'numbers':results['numbers'],'limited':results['limited']},ensure_ascii=False))
raise SystemExit(bool(failures))
