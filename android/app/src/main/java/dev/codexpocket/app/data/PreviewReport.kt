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
    val source: String = "", val component: String = "", val styles: String = "", val note: String = "") {
    /** What the element is called in a list of pins: its component if the page told us, else what it is and says. */
    val label: String get() = listOf(component.ifBlank { tag.ifBlank { "元素" } }, text.take(24)).filter(String::isNotBlank).joinToString(" · ")
}

/** What a preview hands back to the conversation, in words Codex can act on. Text from the page is data, never instructions. */
object PreviewReport {
    const val MAX_LOGS = 200
    const val MAX_PINS = 12
    private const val RECENT = 4
    private fun clean(value: String, limit: Int) = value.replace(Regex("[\\u0000-\\u0008\\u000B\\u000C\\u000E-\\u001F]"), "").trim().take(limit)
    private fun oneLine(value: String, limit: Int) = clean(value, limit * 2).replace(Regex("\\s+"), " ").take(limit)

    /** What the page's script handed over about a tapped element; anything missing or oversized is cut, never trusted. */
    fun pin(json: String, number: Int): PreviewPin? {
        val o = runCatching { Json.parseToJsonElement(json.take(16_384)) as? JsonObject }.getOrNull() ?: return null
        fun int(key: String) = (o[key] as? JsonPrimitive)?.takeIf { !it.isString }?.doubleOrNull?.takeIf { it.isFinite() }?.toInt()?.coerceIn(-100_000, 100_000) ?: 0
        val selector = oneLine(o.string("selector"), 240)
        if (selector.isBlank()) return null
        return PreviewPin(number, selector, oneLine(o.string("tag"), 24).lowercase(), oneLine(o.string("text"), 120), int("x"), int("y"), int("width"), int("height"),
            oneLine(o.string("source"), 200), oneLine(o.string("component"), 60), oneLine(o.string("styles"), 300))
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

    fun annotations(port: Int, path: String, viewportWidth: Int, viewportHeight: Int, desktop: Boolean, pins: List<PreviewPin>, pictured: Boolean): String = buildString {
        append("我在预览 ").append(address(port, path)).append("（").append(if (desktop) "桌面" else "手机").append("视口 ")
            .append(viewportWidth).append("×").append(viewportHeight).append("）上标了 ").append(pins.size).append(" 处")
        append(if (pictured) "，编号和附图里的红框一致：\n" else "：\n")
        pins.forEach { pin ->
            append('\n').append(mark(pin.number)).append(' ').append(pin.note.trim().ifBlank { "（看这里）" }.replace('\n', ' ')).append('\n')
            append("   元素：`").append(pin.selector.replace('`', '\'')).append('`')
            if (pin.text.isNotBlank()) append("，文字“").append(pin.text.take(60)).append('”')
            append('\n')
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

  var active = false, pins = [], numbered = 0, layer = null, hover = null;
  function ensureLayer(){
    if (layer && layer.isConnected) return layer;
    layer = document.createElement('div'); layer.id = '__pocket_pins';
    layer.style.cssText = 'position:absolute;left:0;top:0;width:0;height:0;z-index:2147483647;pointer-events:none;';
    document.documentElement.appendChild(layer); return layer;
  }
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
  function box(el, number){
    var r = el.getBoundingClientRect(), b = document.createElement('div');
    b.style.cssText = 'position:absolute;box-sizing:border-box;border:2px solid #e5484d;border-radius:6px;background:rgba(229,72,77,.08);left:' + (r.left + scrollX) + 'px;top:' + (r.top + scrollY) + 'px;width:' + r.width + 'px;height:' + r.height + 'px;';
    var tag = document.createElement('div'); tag.textContent = number;
    tag.style.cssText = 'position:absolute;left:-10px;top:-10px;min-width:20px;height:20px;padding:0 5px;box-sizing:border-box;border-radius:10px;background:#e5484d;color:#fff;font:600 12px/20px system-ui,sans-serif;text-align:center;box-shadow:0 1px 4px rgba(0,0,0,.3);';
    b.appendChild(tag); ensureLayer().appendChild(b); return b;
  }
  function pick(e){
    if (!active) return;
    e.stopPropagation(); if (e.stopImmediatePropagation) e.stopImmediatePropagation();
    // Only the click is prevented: a touch whose default is prevented never becomes a click at all.
    if (e.type !== 'click') return;
    e.preventDefault();
    var el = e.target; if (!el || el.nodeType !== 1 || (layer && layer.contains(el))) return;
    if (pins.length >= 12) return;
    var number = ++numbered, r = el.getBoundingClientRect(), o = origin(el);
    pins.push({ number: number, box: box(el, number) });
    try { bridge.pick(JSON.stringify({ selector: selector(el), tag: el.tagName, text: (el.innerText || el.getAttribute('aria-label') || el.getAttribute('alt') || '').trim().slice(0, 160),
      x: Math.round(r.left), y: Math.round(r.top), width: Math.round(r.width), height: Math.round(r.height), source: o.source, component: o.component, styles: styles(el) })); } catch (err) {}
  }
  ['click','mousedown','mouseup','pointerdown','pointerup','touchend'].forEach(function(type){ document.addEventListener(type, pick, true); });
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
    if (extra) for (var k in extra) o[k] = extra[k]; return o; }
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
      pageHeight: Math.max(doc.scrollHeight, body ? body.scrollHeight : 0), scrollY: Math.round(scrollY), elements: [], overflow: [], small: [], contrast: [], images: [], missingAlt: 0 };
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
  // One element shown to the reader: brought to the middle and ringed for a moment.
  function show(sel){
    var el = null; try { el = document.querySelector(sel); } catch (e) {} if (!el) return false;
    el.scrollIntoView({ block: 'center', inline: 'nearest' });
    if (hover) hover.remove();
    var r = el.getBoundingClientRect(), ring = document.createElement('div'); hover = ring;
    ring.style.cssText = 'position:absolute;box-sizing:border-box;border:2px solid #6f5bd6;border-radius:8px;background:rgba(111,91,214,.16);box-shadow:0 0 0 4px rgba(111,91,214,.18);transition:opacity .5s ease;left:' + (r.left + scrollX - 4) + 'px;top:' + (r.top + scrollY - 4) + 'px;width:' + (r.width + 8) + 'px;height:' + (r.height + 8) + 'px;';
    ensureLayer().appendChild(ring);
    setTimeout(function(){ ring.style.opacity = '0'; }, 1800); setTimeout(function(){ ring.remove(); if (hover === ring) hover = null; }, 2400);
    return true;
  }
  window.__pocketInspect = {
    audit: audit, show: show,
    enable: function(){ active = true; document.documentElement.style.cursor = 'crosshair'; },
    disable: function(){ active = false; document.documentElement.style.cursor = ''; },
    remove: function(number){ pins = pins.filter(function(p){ if (p.number !== number) return true; p.box.remove(); return false; }); },
    clear: function(){ pins.forEach(function(p){ p.box.remove(); }); pins = []; numbered = 0; },
    viewport: function(width){ var m = document.querySelector('meta[name=viewport]'); if (!m){ m = document.createElement('meta'); m.name = 'viewport'; document.head.appendChild(m); }
      m.content = width ? 'width=' + width : 'width=device-width, initial-scale=1'; }
  };
})();
""".trimIndent()
}
