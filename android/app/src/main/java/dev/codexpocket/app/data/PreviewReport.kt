package dev.codexpocket.app.data

import kotlinx.serialization.json.*

/** Something the page being previewed reported about itself: a script error, a warning, a request that failed. */
data class PreviewLog(val kind: Kind, val message: String, val source: String = "") {
    enum class Kind { Error, Warning, Request }
}

/**
 * An element the reader pointed at, and what they want said about it. Everything but [note] was read off the page
 * by the inspector: enough for Codex to find the element in the source without seeing the screen.
 */
data class PreviewPin(val number: Int, val selector: String, val tag: String, val text: String, val x: Int, val y: Int, val width: Int, val height: Int,
    val source: String = "", val component: String = "", val styles: String = "", val note: String = "",
    /** A box drawn round several things: [selector] is what holds them all, [parts] the first of them, [count] how many. */
    val region: Boolean = false, val count: Int = 1, val parts: List<String> = emptyList()) {
    /** What the element is called in a list of pins: its component if the page told us, else what it is and says. */
    val label: String get() = listOf(if (region) "框选 $count 个元素" else component.ifBlank { tag.ifBlank { "元素" } }, text.take(24)).filter(String::isNotBlank).joinToString(" · ")
}

/** What a preview hands back to the conversation, in words Codex can act on. Text from the page is data, never instructions. */
object PreviewReport {
    const val MAX_LOGS = 200
    const val MAX_PINS = 12
    /** A draft holds four pictures: marks further apart than that many screens go without one. */
    const val MAX_SHOTS = 4
    private const val RECENT = 4
    private fun clean(value: String, limit: Int) = value.replace(Regex("[\\u0000-\\u0008\\u000B\\u000C\\u000E-\\u001F]"), "").trim().take(limit)
    private fun oneLine(value: String, limit: Int) = clean(value, limit * 2).replace(Regex("\\s+"), " ").take(limit)

    /** What the page's script handed over about a tapped element; anything missing or oversized is cut, never trusted. */
    fun pin(json: String, next: Int): PreviewPin? {
        val o = runCatching { Json.parseToJsonElement(json.take(16_384)) as? JsonObject }.getOrNull() ?: return null
        fun int(key: String) = (o[key] as? JsonPrimitive)?.takeIf { !it.isString }?.doubleOrNull?.takeIf { it.isFinite() }?.toInt()?.coerceIn(-100_000, 100_000) ?: 0
        val selector = oneLine(o.string("selector"), 240)
        if (selector.isBlank()) return null
        // The page numbers its own marks, so the number in the list is the number drawn on the page.
        val number = int("number").takeIf { it in 1..999 } ?: next
        val parts = (o["parts"] as? JsonArray).orEmpty().mapNotNull { (it as? JsonPrimitive)?.takeIf(JsonPrimitive::isString)?.content }
            .map { oneLine(it, 240) }.filter(String::isNotBlank).take(6)
        val region = (o["region"] as? JsonPrimitive)?.booleanOrNull == true && parts.size > 1
        return PreviewPin(number, selector, oneLine(o.string("tag"), 24).lowercase(), oneLine(o.string("text"), 120), int("x"), int("y"), int("width"), int("height"),
            oneLine(o.string("source"), 200), oneLine(o.string("component"), 60), oneLine(o.string("styles"), 300),
            region = region, count = if (region) int("count").coerceIn(parts.size, 999) else 1, parts = if (region) parts else emptyList())
    }

    /**
     * [origin] is the address the phone reaches the page at (its own proxy). It means nothing on the computer,
     * so it is taken out of what is kept: `http://127.0.0.1:38713/src/a.js:20` is `/src/a.js:20`.
     */
    fun log(kind: PreviewLog.Kind, message: String, source: String = "", origin: String = ""): PreviewLog? {
        fun plain(value: String) = if (origin.isBlank()) value else value.replace(origin, "")
        val text = clean(plain(message), 600)
        return if (text.isBlank()) null else PreviewLog(kind, text, oneLine(plain(source), 160))
    }
    /** A request that came back as an error. The icon the WebView asks for by itself is not the page's request. */
    fun failedRequest(method: String, path: String, status: Int): PreviewLog? =
        if (path == "/favicon.ico") null else log(PreviewLog.Kind.Request, "$method $path → $status")
    /**
     * The same thing said again (a render loop, a polling request) is one line with the others, not two hundred.
     * An uncaught error reaches us twice at once, from the console and from the page's own handler: that is one too.
     */
    fun add(logs: List<PreviewLog>, entry: PreviewLog): List<PreviewLog> =
        if (entry in logs.takeLast(RECENT) || logs.count { it == entry } >= 3) logs else (logs + entry).takeLast(MAX_LOGS)

    /** What the WebView hands back for a JSON string the page returned: the JSON inside it. */
    private fun returned(result: String?): JsonElement? {
        val outer = runCatching { Json.parseToJsonElement(result?.takeIf { it.length <= 4_096 } ?: return null) }.getOrNull()
        val inner = (outer as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return outer
        return runCatching { Json.parseToJsonElement(inner) }.getOrNull()
    }
    /** The marks the page says are in view, for a picture of them. */
    fun numbers(result: String?): List<Int> = (returned(result) as? JsonArray).orEmpty()
        .mapNotNull { (it as? JsonPrimitive)?.takeIf { number -> !number.isString }?.intOrNull }.filter { it in 1..999 }.distinct().take(MAX_PINS)
    /** Where the page is scrolled to, so it can be put back there after its pictures are taken. */
    fun scrolled(result: String?): Pair<Int, Int>? = (returned(result) as? JsonObject)?.let { o ->
        fun at(key: String) = (o[key] as? JsonPrimitive)?.takeIf { !it.isString }?.doubleOrNull?.takeIf { it.isFinite() }?.toInt()?.coerceIn(0, 10_000_000)
        val x = at("x") ?: return null; val y = at("y") ?: return null
        x to y
    }

    /** The page's own address, as it is on the computer: what Codex knows it as. */
    fun address(port: Int, path: String) = "localhost:$port" + path.ifBlank { "/" }.take(200)

    /** Only a path within the already selected preview. An address in an old message cannot select another host. */
    fun relativePath(path: String): String? {
        if (!path.startsWith('/') || path.startsWith("//") || path.length > 8192 || path.any { it <= ' ' || it == '\\' || it == '\u007f' }) return null
        return runCatching { java.net.URI(path) }.getOrNull()?.takeIf { !it.isAbsolute && it.rawAuthority == null }?.let { path }
    }

    fun problems(port: Int, path: String, logs: List<PreviewLog>): String = buildString {
        append("预览 ").append(address(port, path)).append(" 时页面报告了这些问题：\n")
        logs.takeLast(30).forEach { log ->
            append("- ").append(when (log.kind) { PreviewLog.Kind.Error -> "[报错] "; PreviewLog.Kind.Warning -> "[警告] "; PreviewLog.Kind.Request -> "[请求] " })
            append(log.message.replace('\n', ' ').take(400))
            if (log.source.isNotBlank()) append("（").append(log.source).append("）")
            append('\n')
        }
        if (logs.size > 30) append("（只列出最近 30 条，共 ").append(logs.size).append(" 条）\n")
    }.trimEnd()

    private val circled = "①②③④⑤⑥⑦⑧⑨⑩⑪⑫"
    fun mark(number: Int) = circled.getOrNull(number - 1)?.toString() ?: "($number)"

    /**
     * [shots] says which marks each attached picture shows, in the order the pictures are attached: marks a screen
     * apart cannot be in one picture, so each picture is of the page where its marks are.
     */
    fun annotations(port: Int, path: String, viewportWidth: Int, viewportHeight: Int, desktop: Boolean, pins: List<PreviewPin>, shots: List<List<Int>>): String = buildString {
        append("我在预览 ").append(address(port, path)).append("（").append(if (desktop) "桌面" else "手机").append("视口 ")
            .append(viewportWidth).append("×").append(viewportHeight).append("）上标了 ").append(pins.size).append(" 处")
        append(when (shots.size) {
            0 -> "：\n"
            1 -> "，编号和附图里的红框一致：\n"
            else -> "，编号和 ${shots.size} 张附图里的红框一致（" + shots.mapIndexed { index, marks -> "图 ${index + 1}：" + marks.joinToString("", transform = ::mark) }.joinToString("；") + "）：\n"
        })
        pins.forEach { pin ->
            append('\n').append(mark(pin.number)).append(' ').append(pin.note.trim().ifBlank { "（看这里）" }.replace('\n', ' ')).append('\n')
            append(if (pin.region) "   区域：`" else "   元素：`").append(pin.selector.replace('`', '\'')).append('`')
            if (pin.text.isNotBlank()) append("，文字“").append(pin.text.take(60)).append('”')
            append('\n')
            if (pin.region) append("   框选了其中 ").append(pin.count).append(" 个元素：").append(pin.parts.joinToString("、") { "`" + it.replace('`', '\'') + "`" })
                .append(if (pin.count > pin.parts.size) " 等" else "").append('\n')
            if (pin.source.isNotBlank() || pin.component.isNotBlank()) append("   源码：").append(listOf(pin.component, pin.source).filter(String::isNotBlank).joinToString(" · ")).append('\n')
            append("   位置：x ").append(pin.x).append(", y ").append(pin.y).append("，宽 ").append(pin.width).append("，高 ").append(pin.height).append('\n')
            if (pin.styles.isNotBlank()) append("   样式：").append(pin.styles).append('\n')
        }
    }.trimEnd()

    /** Why the computer would not open a port, in the reader's words. */
    fun refusal(code: String?, port: Int): String = when (code) {
        "not_found" -> "电脑的 $port 端口上没有程序在运行。"
        "rejected" -> "电脑的 $port 端口不能预览：它不是一个网页，或者是不对手机开放的端口。"
        "invalid_params" -> "这个端口号不能用。"
        "unsupported", "method_not_found", "unsupported_method", "-32601" -> "电脑端的 Pocket 更新后才能预览页面。"
        "offline", "disconnected", "closed" -> "还没有连上电脑。"
        "timeout", "request_timeout" -> "电脑没有及时回应，稍后再试。"
        else -> "暂时打不开 $port 端口的页面。"
    }
}

/**
 * The script put into every page of a preview. It never changes what the server sent: it is run in the page by the
 * WebView itself, so content-security policies and integrity checks are untouched. It reports errors and failed
 * requests to `PocketPreview`, and, when asked, lets an element be picked by a tap and numbers it where it stands.
 */
object PreviewScripts {
    const val BRIDGE = "PocketPreview"
    val INSPECT = """
(function(){
  if (window.__pocketInspect) return;
  var bridge = window.$BRIDGE; if (!bridge) return;
  function say(kind, message, source){ try { bridge.log(String(kind), String(message).slice(0, 800), String(source || '').slice(0, 200)); } catch (e) {} }
  window.addEventListener('error', function(e){
    if (e && e.message) say('error', e.message, (e.filename || '') + (e.lineno ? ':' + e.lineno : ''));
    else if (e && e.target && e.target !== window && (e.target.src || e.target.href)) say('request', '加载失败 ' + (e.target.src || e.target.href), e.target.tagName);
  }, true);
  window.addEventListener('unhandledrejection', function(e){ var r = e && e.reason; say('error', '未处理的 Promise：' + (r && (r.stack || r.message) || r), ''); });
  var nativeFetch = window.fetch;
  if (nativeFetch) window.fetch = function(input, init){
    var method = (init && init.method) || (input && input.method) || 'GET';
    var url = (typeof input === 'string') ? input : (input && input.url) || String(input);
    return nativeFetch.apply(this, arguments).then(function(r){ if (r && r.status >= 400) say('request', method + ' ' + url + ' → ' + r.status, ''); return r; },
      function(err){ say('request', method + ' ' + url + ' 失败：' + (err && err.message || err), ''); throw err; });
  };
  var open = XMLHttpRequest.prototype.open, send = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function(method, url){ this.__pocket = method + ' ' + url; return open.apply(this, arguments); };
  XMLHttpRequest.prototype.send = function(){ var x = this;
    x.addEventListener('loadend', function(){ if (x.status >= 400) say('request', x.__pocket + ' → ' + x.status, ''); else if (x.status === 0) say('request', x.__pocket + ' 失败', ''); });
    return send.apply(this, arguments); };

  var active = false, mode = 'tap', pins = [], numbered = 0, chosen = 0, layer = null, hover = null, aimed = null, drag = null, quiet = 0, ticking = false, beat = 0;
  var RED = '229,72,77', VIOLET = '111,91,214';
  function ensureLayer(){
    if (layer && layer.isConnected) return layer;
    layer = document.createElement('div'); layer.id = '__pocket_pins';
    layer.style.cssText = 'position:absolute;left:0;top:0;width:0;height:0;z-index:2147483647;pointer-events:none;';
    document.documentElement.appendChild(layer); return layer;
  }
  function still(){ try { return matchMedia('(prefers-reduced-motion: reduce)').matches; } catch (e) { return false; } }
  // Marks move by the Web Animations API: it is not a style sheet, so a page's content-security policy has no say in it.
  function play(el, frames, millis, easing){ try { if (el.animate && !still()) return el.animate(frames, { duration: millis, easing: easing || 'cubic-bezier(.2,.8,.2,1)' }); } catch (e) {} return null; }
  function part(el){
    if (el.id) return '#' + CSS.escape(el.id);
    var name = el.tagName.toLowerCase();
    var classes = Array.prototype.slice.call(el.classList || []).filter(function(c){ return c.length < 40; }).slice(0, 3).map(function(c){ return '.' + CSS.escape(c); }).join('');
    var same = el.parentElement ? Array.prototype.filter.call(el.parentElement.children, function(s){ return s.tagName === el.tagName; }) : [];
    return name + classes + (same.length > 1 ? ':nth-of-type(' + (same.indexOf(el) + 1) + ')' : '');
  }
  function selector(el){ var parts = []; for (var n = el, i = 0; n && n.nodeType === 1 && i < 5 && n !== document.documentElement; n = n.parentElement, i++){ parts.unshift(part(n)); if (n.id) break; } return parts.join(' > '); }
  function origin(el){
    var source = '', component = '';
    for (var n = el, depth = 0; n && depth < 12 && !(source && component); n = n.parentElement, depth++){
      for (var key in n){
        if (key.indexOf('__reactFiber$') === 0 || key.indexOf('__reactInternalInstance$') === 0){
          for (var f = n[key], i = 0; f && i < 25; f = f.return, i++){
            if (!source && f._debugSource) source = f._debugSource.fileName + ':' + f._debugSource.lineNumber;
            if (!component && f.type && typeof f.type !== 'string') component = f.type.displayName || f.type.name || '';
            if (source && component) break;
          }
        }
      }
      var vue = n.__vueParentComponent;
      if (vue && vue.type){ if (!source && vue.type.__file) source = vue.type.__file; if (!component) component = vue.type.__name || vue.type.name || ''; }
      if (!source && n.__svelte_meta && n.__svelte_meta.loc) source = n.__svelte_meta.loc.file + ':' + n.__svelte_meta.loc.line;
      if (!source && n.getAttribute){ source = n.getAttribute('data-source') || n.getAttribute('data-inspector-relative-path') || n.getAttribute('data-astro-source-file') || '';
        var line = n.getAttribute('data-inspector-line') || n.getAttribute('data-astro-source-loc'); if (source && line) source += ':' + line; }
    }
    return { source: source, component: component };
  }
  function styles(el){ var s = getComputedStyle(el); return ['font-size','font-weight','color','background-color','padding','margin','display','border-radius'].map(function(k){ return k + ' ' + s.getPropertyValue(k); }).join('; '); }
  function mine(el){ return !!layer && layer.contains(el); }
  function find(number){ for (var i = 0; i < pins.length; i++) if (pins[i].number === number) return pins[i]; return null; }
  // Where a mark's elements are now, in the window. Null once none of them is on the page: the mark stays where it last was.
  function rectOf(p){
    var l = Infinity, t = Infinity, r = -Infinity, b = -Infinity, any = false;
    for (var i = 0; i < p.els.length; i++){ var el = p.els[i]; if (!el.isConnected) continue; var q = el.getBoundingClientRect(); if (q.width < 1 && q.height < 1) continue;
      any = true; l = Math.min(l, q.left); t = Math.min(t, q.top); r = Math.max(r, q.right); b = Math.max(b, q.bottom); }
    return any ? { left: l, top: t, width: r - l, height: b - t } : null;
  }
  function frame(kind, dashed){
    var b = document.createElement('div');
    b.style.cssText = 'position:absolute;left:0;top:0;box-sizing:border-box;border:2px ' + (dashed ? 'dashed' : 'solid') + ' rgb(' + kind + ');border-radius:6px;background:rgba(' + kind + ',.08);';
    ensureLayer().appendChild(b); return b;
  }
  // Whether what a mark is on can be seen: on the page, not made invisible, and not lying under something else.
  // A page that pins and swaps its sections keeps the old ones where they were, unseen; a mark on one waits with it.
  // What lies on top at a point of the window: the element itself (true), something else (false), or it cannot be told (null).
  function over(el, x, y){
    if (x < 0 || y < 0 || x >= innerWidth || y >= innerHeight) return null;
    var top = document.elementFromPoint(x, y); if (!top) return null;
    // Under one of its own ancestors: clipped away by it, unless the element simply takes no touches.
    return el.contains(top) || (top.contains(el) && getComputedStyle(el).pointerEvents === 'none');
  }
  function seen(p){
    for (var i = 0; i < p.els.length; i++){ var el = p.els[i]; if (!el.isConnected) continue;
      // Turned edge-on or squeezed flat it has a place and nothing to see.
      var q = el.getBoundingClientRect(); if (q.width < 2 || q.height < 2) continue;
      try { if (el.checkVisibility && !el.checkVisibility({ opacityProperty: true, visibilityProperty: true })) continue; } catch (e) {}
      // Text that runs over several lines is asked about on its first line: the middle of all of it may be a gap.
      var first = el.getClientRects()[0] || q;
      var a = over(el, first.left + first.width / 2, first.top + first.height / 2), b = over(el, q.left + q.width / 2, q.top + q.height / 2);
      if (a || b || (a === null && b === null)) return true;
    }
    return false;
  }
  function put(b, x, y, w, h){ b.style.transform = 'translate(' + x + 'px,' + y + 'px)'; b.style.width = w + 'px'; b.style.height = h + 'px'; }
  // A mark stays on its element: the page scrolls, reflows and moves things about under it.
  function place(p){
    // Looked at a few times a second, not on every frame: it asks the page what lies on top.
    if (beat % 6 === p.number % 6){ var on = seen(p); if (on !== p.on){ p.on = on; p.box.style.visibility = on ? 'visible' : 'hidden'; } }
    var q = rectOf(p); if (!q) return;
    var x = Math.round(q.left + scrollX), y = Math.round(q.top + scrollY), w = Math.round(q.width), h = Math.round(q.height);
    if (p.x === x && p.y === y && p.w === w && p.h === h) return;
    p.x = x; p.y = y; p.w = w; p.h = h; put(p.box, x, y, w, h);
    p.tag.style.left = (x < 12 ? 2 : -10) + 'px'; p.tag.style.top = (y < 12 ? 2 : -10) + 'px';
  }
  function tick(){
    ticking = false; beat++;
    for (var i = 0; i < pins.length; i++) place(pins[i]);
    if (aimed && aimed.el.isConnected){ var q = aimed.el.getBoundingClientRect(); put(aimed.box, q.left + scrollX, q.top + scrollY, q.width, q.height); }
    if (drag && drag.moved) stretch();
    if (pins.length || aimed || drag) watch();
  }
  function watch(){ if (!ticking){ ticking = true; requestAnimationFrame(tick); } }
  function tell(kind, number){ try { bridge.mark(String(kind), number || 0); } catch (e) {} }
  // The mark being talked about is drawn heavier than the others.
  function choose(number, pulse){
    chosen = number;
    for (var i = 0; i < pins.length; i++){ var p = pins[i], on = p.number === number;
      p.box.style.borderWidth = on ? '3px' : '2px'; p.box.style.background = 'rgba(' + RED + ',' + (on ? '.16' : '.08') + ')'; }
    var hit = find(number); if (!hit || !pulse) return;
    play(hit.box, [{ boxShadow: '0 0 0 0 rgba(' + RED + ',.5)' }, { boxShadow: '0 0 0 12px rgba(' + RED + ',0)' }], 420);
    play(hit.tag, [{ transform: 'scale(1)' }, { transform: 'scale(1.35)' }, { transform: 'scale(1)' }], 320);
  }
  function add(els, region){
    var number = ++numbered, b = frame(RED, region), tag = document.createElement('div'); tag.textContent = number;
    tag.style.cssText = 'position:absolute;left:-10px;top:-10px;min-width:20px;height:20px;padding:0 5px;box-sizing:border-box;border-radius:10px;background:rgb(' + RED + ');color:#fff;font:600 12px/20px system-ui,sans-serif;text-align:center;box-shadow:0 1px 4px rgba(0,0,0,.3);';
    b.appendChild(tag);
    var p = { number: number, els: els, region: region, box: b, tag: tag, sx: scrollX, sy: scrollY, on: true };
    pins.push(p); place(p); choose(number, false); watch();
    // It closes in on what was picked, and its number pops out of the corner.
    play(b, [{ opacity: 0, boxShadow: '0 0 0 14px rgba(' + RED + ',.28)' }, { opacity: 1, boxShadow: '0 0 0 0 rgba(' + RED + ',0)' }], 300);
    play(tag, [{ transform: 'scale(.2)', opacity: 0 }, { transform: 'scale(1.2)', opacity: 1, offset: .7 }, { transform: 'scale(1)', opacity: 1 }], 340);
    var head = region ? common(els) : els[0], r = rectOf(p) || { left: 0, top: 0, width: 0, height: 0 }, o = origin(head);
    var words = region ? els.map(label).filter(Boolean).join(' / ') : (label(head) || head.getAttribute('aria-label') || '');
    try { bridge.pick(JSON.stringify({ number: number, selector: selector(head), tag: head.tagName, text: words.slice(0, 160),
      x: Math.round(r.left), y: Math.round(r.top), width: Math.round(r.width), height: Math.round(r.height), source: o.source, component: o.component,
      styles: region ? '' : styles(head), region: region, count: els.length, parts: region ? els.slice(0, 6).map(selector) : [] })); } catch (err) {}
  }
  // An element tapped twice is one mark, not two: the second tap is about the mark it has.
  // A heading cut into one piece per character (for an animation) is pointed at as the heading, not as the character under the finger.
  function single(el){ return el.children.length === 0 && !el.attributes.href && !el.onclick && (el.textContent || '').trim().length <= 1; }
  function whole(el){
    var up = el.parentElement;
    if (!up || up === document.body || !single(el) || getComputedStyle(el).display.indexOf('inline') !== 0) return el;
    var kids = up.children, cut = 0; for (var i = 0; i < kids.length; i++) if (single(kids[i])) cut++;
    return kids.length >= 3 && cut >= kids.length * 0.6 ? up : el;
  }
  function pickOne(el){
    if (!el || el.nodeType !== 1 || mine(el)) return;
    if (el === document.documentElement && document.body) el = document.body;
    el = whole(el);
    for (var i = 0; i < pins.length; i++) if (!pins[i].region && pins[i].els[0] === el){ choose(pins[i].number, true); tell('select', pins[i].number); return; }
    if (pins.length >= 12){ tell('full', 0); return; }
    add([el], false);
  }
  function drop(p){
    var b = p.box, gone = play(b, [{ opacity: 1 }, { opacity: 0 }], 140, 'ease-out');
    if (gone) gone.onfinish = function(){ b.remove(); }; else b.remove();
  }
  // What the finger is on, before it is let go: lit, so the reader sees what a tap would take.
  function aim(el){
    unaim(); if (!el || el.nodeType !== 1 || mine(el)) return;
    el = whole(el);
    aimed = { el: el, box: frame(VIOLET, false) }; aimed.box.style.borderWidth = '1.5px';
    var q = el.getBoundingClientRect(); put(aimed.box, q.left + scrollX, q.top + scrollY, q.width, q.height);
    play(aimed.box, [{ opacity: 0 }, { opacity: 1 }], 120, 'ease-out'); watch();
  }
  function unaim(){ if (aimed){ aimed.box.remove(); aimed = null; } }
  function at(e){ var t = (e.touches && e.touches[0]) || (e.changedTouches && e.changedTouches[0]) || e; return { x: t.clientX, y: t.clientY }; }
  function common(els){ var a = els[0]; while (a && !els.every(function(el){ return a.contains(el); })) a = a.parentElement; return a || document.body; }
  // What a dragged box takes: every thing wholly inside it, each once (not a thing and also what is in it).
  function inside(l, t, r, b){
    var all = document.body ? document.body.querySelectorAll('*') : [], held = [], seen = typeof WeakSet === 'function' ? new WeakSet() : null;
    for (var i = 0; i < all.length && i < 6000 && held.length < 40; i++){
      var el = all[i]; if (mine(el) || !shown(el)) continue;
      var q = el.getBoundingClientRect(); if (q.left < l - 2 || q.top < t - 2 || q.right > r + 2 || q.bottom > b + 2) continue;
      var nested = false; if (seen) for (var n = el.parentElement; n; n = n.parentElement) if (seen.has(n)){ nested = true; break; }
      if (seen) seen.add(el); if (!nested) held.push(el);
    }
    return held;
  }
  function stretch(){
    var d = drag; if (!d) return;
    // Held near the top or bottom edge the page moves along, so a box can be longer than the screen.
    if (d.cy < 56) scrollBy(0, -10); else if (d.cy > innerHeight - 56) scrollBy(0, 10);
    var x = d.cx + scrollX, y = d.cy + scrollY;
    if (!d.box){ d.box = frame(VIOLET, true); d.box.style.borderWidth = '1.5px'; }
    put(d.box, Math.min(d.x, x), Math.min(d.y, y), Math.abs(x - d.x), Math.abs(y - d.y));
  }
  function release(take){
    var d = drag; drag = null; if (!d) return;
    if (d.box){ var b = d.box, gone = play(b, [{ opacity: 1 }, { opacity: 0 }], 160, 'ease-out'); if (gone) gone.onfinish = function(){ b.remove(); }; else b.remove(); }
    if (!take || !d.moved) return;
    quiet = Date.now();
    var x = d.cx + scrollX, y = d.cy + scrollY, l = Math.min(d.x, x) - scrollX, t = Math.min(d.y, y) - scrollY, w = Math.abs(x - d.x), h = Math.abs(y - d.y);
    if (w < 12 || h < 12) return;
    var held = inside(l, t, l + w, t + h);
    // A box inside one large thing (part of a picture, of a panel) means that thing.
    if (!held.length){ var under = document.elementFromPoint(Math.max(0, Math.min(innerWidth - 1, l + w / 2)), Math.max(0, Math.min(innerHeight - 1, t + h / 2))); if (under) pickOne(under); return; }
    if (held.length === 1){ pickOne(held[0]); return; }
    if (pins.length >= 12){ tell('full', 0); return; }
    add(held, true);
  }
  // Drawing a box: one finger draws and the page stays put, so nothing here is left to the browser.
  function boxing(e){
    var t = e.type, mouse = t.indexOf('mouse') === 0;
    if (t === 'touchstart' || t === 'mousedown'){
      if ((e.touches && e.touches.length > 1) || (mouse && e.button !== 0)){ release(false); return; }
      if (e.cancelable) e.preventDefault();
      var p = at(e); drag = { x: p.x + scrollX, y: p.y + scrollY, px: p.x, py: p.y, cx: p.x, cy: p.y, moved: false, box: null, mouse: mouse };
    } else if (t === 'touchmove' || t === 'mousemove'){
      if (!drag || drag.mouse !== mouse) return;
      if (e.cancelable) e.preventDefault();
      var m = at(e); drag.cx = m.x; drag.cy = m.y;
      if (!drag.moved && Math.abs(m.x - drag.px) + Math.abs(m.y - drag.py) < 8) return;
      drag.moved = true; stretch(); watch();
    } else if (t === 'touchend' || t === 'mouseup'){
      if (!drag || drag.mouse !== mouse) return;
      if (e.cancelable) e.preventDefault();
      // A finger put down and lifted where it was is a tap: the touch was kept from the browser, so it is taken here.
      if (drag.moved) release(true); else { var u = at(e); drag = null; if (!mouse) pickOne(document.elementFromPoint(u.x, u.y)); }
    } else if (t === 'touchcancel') release(false);
    else if (t === 'click'){ e.preventDefault(); if (Date.now() - quiet > 400) pickOne(e.target); }
  }
  function pick(e){
    // What the page does to itself (a script's own click on a tab, a timer) is not the reader pointing at anything.
    if (!active || e.isTrusted === false) return;
    e.stopPropagation(); if (e.stopImmediatePropagation) e.stopImmediatePropagation();
    if (mode === 'box'){ boxing(e); return; }
    var t = e.type;
    if (t === 'touchstart' || t === 'mousedown'){ var p = at(e); aim(e.target); if (aimed){ aimed.x = p.x; aimed.y = p.y; } return; }
    if (t === 'touchmove'){ var m = at(e); if (aimed && Math.abs(m.x - aimed.x) + Math.abs(m.y - aimed.y) > 10) unaim(); return; }
    if (t === 'touchcancel'){ unaim(); return; }
    // Lifted without a click following (a long press): nothing was taken, and nothing stays lit.
    if (t === 'touchend' || t === 'mouseup'){ var was = aimed; setTimeout(function(){ if (aimed === was) unaim(); }, 320); return; }
    // Only the click is prevented: a touch whose default is prevented never becomes a click at all.
    if (t !== 'click') return;
    e.preventDefault(); unaim();
    pickOne(e.target);
  }
  ['click','mousedown','mouseup','mousemove','pointerdown','pointerup','touchstart','touchmove','touchend','touchcancel'].forEach(function(type){
    document.addEventListener(type, pick, { capture: true, passive: false });
  });
  // The page scrolled under a finger held down: that was not a tap.
  window.addEventListener('scroll', function(){ if (active && mode === 'tap') unaim(); }, true);
  // What the page can say of itself when someone is asked to look it over: what is on it and where, and what measuring finds.
  function shown(el){ var r = el.getBoundingClientRect(); if (r.width < 1 || r.height < 1) return false; var s = getComputedStyle(el); return s.visibility !== 'hidden' && s.display !== 'none' && parseFloat(s.opacity) > 0.05; }
  function field(el){ return /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName) || el.isContentEditable; }
  function label(el){
    // Form values can contain passwords, tokens or drafts. Only their public labels describe their layout.
    var caption = el.getAttribute('aria-label') || el.getAttribute('placeholder') || el.getAttribute('alt') || '';
    if (field(el)) return caption.trim().replace(/\s+/g, ' ').slice(0, 80);
    return (el.innerText || caption).trim().replace(/\s+/g, ' ').slice(0, 80);
  }
  function row(el, extra){ var r = el.getBoundingClientRect(), o = { selector: selector(el), tag: el.tagName.toLowerCase(), text: label(el), sensitive: field(el), x: Math.round(r.left + scrollX), y: Math.round(r.top + scrollY), width: Math.round(r.width), height: Math.round(r.height) };
    var g = origin(el); if (g.source) o.source = String(g.source).slice(0, 200); if (g.component) o.component = String(g.component).slice(0, 60);
    if (extra) for (var k in extra) o[k] = extra[k]; return o; }
  // The page's own style sheets and scripts, as paths on its server (a dev server's injected styles name their file): where its sources are to be looked for.
  function local(url){ try { var u = new URL(url, location.href); return u.origin === location.origin ? u.pathname : ''; } catch (e) { return ''; } }
  function files(out){
    var i, v, sheets = document.styleSheets || [], scripts = document.scripts || [];
    for (i = 0; i < sheets.length && i < 200 && out.sheets.length < 12; i++){ var node = sheets[i].ownerNode;
      v = sheets[i].href ? local(sheets[i].href) : (node && node.getAttribute ? node.getAttribute('data-vite-dev-id') || '' : '');
      v = String(v).slice(0, 160); if (v && out.sheets.indexOf(v) < 0) out.sheets.push(v); }
    for (i = 0; i < scripts.length && i < 200 && out.scripts.length < 12; i++){ v = scripts[i].src ? local(scripts[i].src).slice(0, 160) : ''; if (v && out.scripts.indexOf(v) < 0) out.scripts.push(v); }
  }
  function rgba(text){ if (!text || text.indexOf('rgb') !== 0) return null; var p = text.replace(/[^0-9.,]/g, '').split(',').map(parseFloat); if (p.length < 3) return null; return { r: p[0], g: p[1], b: p[2], a: p.length > 3 ? p[3] : 1 }; }
  function lum(c){ function f(v){ v /= 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); } return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b); }
  // The colour text is read against: the nearest opaque one behind it. A picture or a tint behind it cannot be judged from here.
  function backdrop(el){ for (var n = el; n && n.nodeType === 1; n = n.parentElement){ var s = getComputedStyle(n); if (s.backgroundImage && s.backgroundImage !== 'none') return null;
    var c = rgba(s.backgroundColor); if (c && c.a > 0.95) return c; if (c && c.a > 0.05) return null; } return { r: 255, g: 255, b: 255, a: 1 }; }
  // Inside something that scrolls or clips sideways, reaching past the edge is how it is meant to be.
  function contained(el){ for (var n = el.parentElement; n && n !== document.body && n !== document.documentElement; n = n.parentElement){ var x = getComputedStyle(n).overflowX; if (x === 'auto' || x === 'scroll' || x === 'hidden' || x === 'clip') return true; } return false; }
  function audit(){
    var doc = document.documentElement, body = document.body, vw = window.innerWidth;
    var out = { title: document.title, viewportWidth: vw, viewportHeight: window.innerHeight, pageWidth: Math.max(doc.scrollWidth, body ? body.scrollWidth : 0),
      pageHeight: Math.max(doc.scrollHeight, body ? body.scrollHeight : 0), scrollY: Math.round(scrollY), elements: [], overflow: [], small: [], contrast: [], images: [], missingAlt: 0, sheets: [], scripts: [] };
    try { files(out); } catch (e) {}
    var all = body ? body.querySelectorAll('*') : [], seen = 0;
    for (var i = 0; i < all.length && seen < 1500; i++){
      var el = all[i]; if ((layer && layer.contains(el)) || !shown(el)) continue; seen++;
      var tag = el.tagName.toLowerCase(), r = el.getBoundingClientRect(), s = getComputedStyle(el);
      var interactive = /^(a|button|input|select|textarea|summary)$/.test(tag) || el.getAttribute('role') === 'button' || el.onclick != null;
      if ((interactive || /^(h1|h2|h3|h4|nav|header|footer|main|form|img|label|table|dialog)$/.test(tag)) && out.elements.length < 60) out.elements.push(row(el));
      if ((r.right > vw + 1 || r.left < -1) && out.overflow.length < 10 && !contained(el)){
        var pr = el.parentElement && el.parentElement !== body ? el.parentElement.getBoundingClientRect() : null;
        if (!pr || !(pr.right > vw + 1 || pr.left < -1)) out.overflow.push(row(el));
      }
      if (interactive && (r.width < 32 || r.height < 32) && !(tag === 'a' && s.display === 'inline') && s.pointerEvents !== 'none' && out.small.length < 10) out.small.push(row(el));
      if (out.contrast.length < 10){
        var direct = false; for (var c = el.firstChild; c; c = c.nextSibling) if (c.nodeType === 3 && c.nodeValue.trim().length > 1){ direct = true; break; }
        var fg = direct ? rgba(s.color) : null, bg = fg && fg.a > 0.5 ? backdrop(el) : null;
        if (fg && bg){ var a = lum(fg), b = lum(bg), ratio = (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05), size = parseFloat(s.fontSize), big = size >= 24 || (size >= 18.5 && parseInt(s.fontWeight, 10) >= 700);
          if (ratio < (big ? 3 : 4.5)) out.contrast.push(row(el, { ratio: Math.round(ratio * 10) / 10, fontSize: Math.round(size) })); }
      }
    }
    var pictures = document.images || [];
    for (var j = 0; j < pictures.length && j < 400; j++){ var img = pictures[j]; if (!img.hasAttribute('alt')) out.missingAlt++;
      if (img.complete && img.naturalWidth === 0 && img.getAttribute('src') && out.images.length < 10) out.images.push(row(img, { src: img.getAttribute('src').slice(0, 160) })); }
    return JSON.stringify(out);
  }
  // Brought to where the reader can see it: the middle of the part of the window nothing of the app covers.
  function bring(el, room){
    el.scrollIntoView({ block: 'center', inline: 'nearest' });
    var open = room > 0 && room < 1 ? room : 1, r = el.getBoundingClientRect(), off = r.top + Math.min(r.height, innerHeight * open) / 2 - innerHeight * open / 2;
    if (Math.abs(off) > 8) scrollBy({ top: off, left: 0, behavior: 'instant' });
  }
  // One element shown to the reader: brought into view and ringed for a moment.
  function show(sel, room){
    var el = null; try { el = document.querySelector(sel); } catch (e) {} if (!el) return false;
    bring(el, room);
    if (hover) hover.remove();
    var r = el.getBoundingClientRect(), ring = document.createElement('div'); hover = ring;
    ring.style.cssText = 'position:absolute;box-sizing:border-box;border:2px solid rgb(' + VIOLET + ');border-radius:8px;background:rgba(' + VIOLET + ',.16);box-shadow:0 0 0 4px rgba(' + VIOLET + ',.18);transition:opacity .5s ease;left:' + (r.left + scrollX - 4) + 'px;top:' + (r.top + scrollY - 4) + 'px;width:' + (r.width + 8) + 'px;height:' + (r.height + 8) + 'px;';
    ensureLayer().appendChild(ring);
    play(ring, [{ boxShadow: '0 0 0 18px rgba(' + VIOLET + ',0)', opacity: .2 }, { boxShadow: '0 0 0 4px rgba(' + VIOLET + ',.18)', opacity: 1 }], 320);
    setTimeout(function(){ ring.style.opacity = '0'; }, 1800); setTimeout(function(){ ring.remove(); if (hover === ring) hover = null; }, 2400);
    return true;
  }
  // For a picture of a mark: the page put back where the reader was when they made it; if that no longer shows it, the mark itself brought into view.
  function reveal(number){
    var p = find(number); if (!p) return false;
    scrollTo({ left: p.sx, top: p.sy, behavior: 'instant' });
    var q = rectOf(p);
    if (!seen(p)) q = null;
    if (q && (q.top < 0 || q.left < 0 || q.top + Math.min(q.height, innerHeight) > innerHeight || q.left + Math.min(q.width, innerWidth) > innerWidth)){
      for (var i = 0; i < p.els.length; i++) if (p.els[i].isConnected){ p.els[i].scrollIntoView({ block: 'center', inline: 'nearest' }); break; }
    }
    for (var j = 0; j < pins.length; j++){ var m = pins[j]; m.on = seen(m); m.box.style.visibility = m.on ? 'visible' : 'hidden'; place(m); }
    return true;
  }
  // The marks a picture taken now would show: most of each one is in the window.
  function inView(){
    var out = [];
    for (var i = 0; i < pins.length; i++){ var q = rectOf(pins[i]); if (!q || !seen(pins[i])) continue;
      var w = Math.min(q.left + q.width, innerWidth) - Math.max(q.left, 0), h = Math.min(q.top + q.height, innerHeight) - Math.max(q.top, 0);
      if (w > 0 && h > 0 && w * h >= 0.6 * Math.max(1, q.width * q.height)) out.push(pins[i].number); }
    return JSON.stringify(out);
  }
  window.__pocketInspect = {
    audit: audit, show: show, reveal: reveal, inView: inView,
    enable: function(how){ active = true; mode = how === 'box' ? 'box' : 'tap'; unaim(); release(false); document.documentElement.style.cursor = 'crosshair'; },
    disable: function(){ active = false; unaim(); release(false); choose(0, false); document.documentElement.style.cursor = ''; },
    select: function(number, room){ var p = find(number); choose(number, true); if (p) for (var i = 0; i < p.els.length; i++) if (p.els[i].isConnected){ bring(p.els[i], room); break; } },
    remove: function(number){ pins = pins.filter(function(p){ if (p.number !== number) return true; drop(p); return false; }); if (chosen === number) chosen = 0; },
    clear: function(){ pins.forEach(drop); pins = []; numbered = 0; chosen = 0; },
    rest: function(){ unaim(); choose(0, false); },
    where: function(){ return JSON.stringify({ x: Math.round(scrollX), y: Math.round(scrollY) }); },
    back: function(x, y){ scrollTo({ left: x, top: y, behavior: 'instant' }); },
    viewport: function(width){ var m = document.querySelector('meta[name=viewport]'); if (!m){ m = document.createElement('meta'); m.name = 'viewport'; document.head.appendChild(m); }
      m.content = width ? 'width=' + width : 'width=device-width, initial-scale=1'; }
  };
})();
""".trimIndent()
}
