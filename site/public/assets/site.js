/* Codex Pocket: what moves on the page.
   The controls beside the chapters are adapted from the originals of UI Moments
   (https://github.com/guanmo-ai/ui-moments, MIT; see LICENSE-ui-moments.txt). */
import { bindDrag, rubberBand, springValue, vibrateOnTouch } from './interaction.js';

const root = document.documentElement;
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
let motionAllowed = !reducedMotion.matches;
reducedMotion.addEventListener('change', event => { motionAllowed = !event.matches; });
const motionEnabled = () => motionAllowed;
const $ = (selector, scope = document) => scope.querySelector(selector);
const $$ = (selector, scope = document) => Array.from(scope.querySelectorAll(selector));
const clamp = (value, min, max) => Math.min(max, Math.max(min, value));
const REPO = 'znjhahaha/Codex-Pocket';
const themed = [];

Promise.race([document.fonts ? document.fonts.ready : Promise.resolve(), new Promise(done => setTimeout(done, 1200))])
  .then(() => requestAnimationFrame(() => root.classList.add('is-ready')));

/* ---------- Theme: the other one opens out of the button ---------- */
{
  const meta = $('meta[name="theme-color"]');
  const paint = () => { meta.content = root.dataset.theme === 'dark' ? '#0b0b0c' : '#fafafa'; };
  paint();
  const flip = button => {
    const next = root.dataset.theme === 'dark' ? 'light' : 'dark';
    const apply = () => {
      root.dataset.theme = next;
      paint();
      themed.forEach(redraw => redraw());
      try { localStorage.setItem('pocket-theme', next); } catch { /* storage may be closed */ }
    };
    if (!document.startViewTransition || !motionEnabled()) return apply();
    const box = button.getBoundingClientRect();
    const x = box.left + box.width / 2, y = box.top + box.height / 2;
    const reach = Math.hypot(Math.max(x, innerWidth - x), Math.max(y, innerHeight - y));
    document.startViewTransition(apply).ready.then(() => {
      root.animate({ clipPath: [`circle(0px at ${x}px ${y}px)`, `circle(${reach}px at ${x}px ${y}px)`] },
        { duration: 720, easing: 'cubic-bezier(.3,0,.2,1)', pseudoElement: '::view-transition-new(root)' });
    }).catch(() => {});
  };
  for (const button of [$('#theme'), $('#orb')]) button.addEventListener('click', () => flip(button));
}

/* ---------- Leaf Tabs: the leaf turns over on its way to the next tab ---------- */
function leafTabs(tabs, onSelect) {
  const leaf = $('.tab-leaf', tabs), buttons = $$('[role="tab"]', tabs);
  let index = Math.max(0, buttons.findIndex(button => button.getAttribute('aria-selected') === 'true')), flip;
  function select(wanted, focus = false, quiet = false) {
    const next = (wanted + buttons.length) % buttons.length;
    if (next === index) return;
    const width = buttons[0].offsetWidth, from = index * width, to = next * width;
    const turn = next > index ? -180 : 180, previous = index;
    buttons.forEach((button, position) => {
      button.setAttribute('aria-selected', String(position === next));
      button.tabIndex = position === next ? 0 : -1;
    });
    if (focus) buttons[next].focus();
    index = next;
    leaf.style.setProperty('--index', next);
    flip?.cancel();
    if (motionEnabled()) {
      flip = leaf.animate([
        { transform: `translateX(${from}px) rotateY(0deg)`, filter: 'brightness(1)' },
        { transform: `translateX(${(from + to) / 2}px) translateZ(14px) rotateY(${turn / 2}deg) scaleY(1.08)`, filter: 'brightness(.82)', offset: .5 },
        { transform: `translateX(${to}px) rotateY(${turn}deg)`, filter: 'brightness(1)' },
      ], { duration: 460, easing: 'cubic-bezier(.45,.05,.25,1)' });
    }
    if (!quiet) onSelect(next, previous);
  }
  tabs.addEventListener('click', event => {
    const button = event.target.closest('[role="tab"]');
    if (button) select(buttons.indexOf(button));
  });
  tabs.addEventListener('keydown', event => {
    const next = { ArrowRight: index + 1, ArrowLeft: index - 1, Home: 0, End: buttons.length - 1 }[event.key];
    if (next === undefined) return;
    event.preventDefault();
    select(next, true);
  });
  leaf.style.setProperty('--index', index);
  // The leaf is as wide as a tab, whatever the tabs have been given.
  const fit = () => { if (buttons[0].offsetWidth) tabs.style.setProperty('--leaf', buttons[0].offsetWidth + 'px'); };
  new ResizeObserver(fit).observe(tabs);
  return { select, get index() { return index; }, leaf };
}

/* ---------- The scroll: one clock for everything that follows it ----------
   Nothing below writes a style straight from the scroll position: each follower eases towards
   where the page is, and the clock stops when they have all arrived. */
const stage = matchMedia('(min-width: 1080px) and (min-height: 620px)'), narrow = matchMedia('(max-width: 759px)');
const view = { w: innerWidth, h: innerHeight };
const layouts = [], measures = [], followers = [], anchors = { content: () => 0 };
const smooth = amount => amount * amount * (3 - 2 * amount);
let clock = 0, last = 0;
function put(element, name, value) {
  const kept = element.kept || (element.kept = {});
  const text = typeof value === 'number' ? String(Math.round(value * 10000) / 10000) : value;
  if (kept[name] === text) return;
  kept[name] = text;
  element.style.setProperty(name, text);
}
function turn(now) {
  clock = 0;
  const ease = motionEnabled() ? 1 - Math.exp(-Math.min(64, Math.max(1, now - last)) / 95) : 1;
  last = now;
  let moving = false;
  for (const follow of followers) moving = follow(scrollY, ease) || moving;
  if (moving) clock = requestAnimationFrame(turn);
}
function wake() {
  if (clock) return;
  last = performance.now() - 16;
  clock = requestAnimationFrame(turn);
}
function measure() {
  view.w = innerWidth; view.h = innerHeight;
  layouts.forEach(run => run());
  measures.forEach(run => run());
  wake();
}
function within(element, ancestor) {
  let y = 0;
  for (let node = element; node && node !== ancestor; node = node.offsetParent) y += node.offsetTop;
  return y;
}
addEventListener('scroll', wake, { passive: true });
addEventListener('resize', measure);
stage.addEventListener('change', measure);
reducedMotion.addEventListener('change', measure);

/* ---------- Sheets: the next part of the page slides over this one ---------- */
const sheets = $$('.sheet');
{
  const main = $('main'), under = new Set(['lid', 'iris', 'wipe', 'turn']);
  // A sheet that opens onto the next one lies above it; one that is covered lies below.
  let level = 0;
  const levels = sheets.map((sheet, index) => {
    if (index) { sheet.dataset.enter = sheets[index - 1].dataset.exit; level += under.has(sheet.dataset.enter) ? -1 : 1; }
    return level;
  });
  sheets.forEach((sheet, index) => { sheet.style.zIndex = levels[index] - Math.min(...levels) + 1; });
  layouts.push(() => put(root, '--vh', view.h + 'px'));
  measures.push(() => {
    let y = main.offsetTop;
    for (const sheet of sheets) {
      sheet.top = y;
      sheet.tall = sheet.offsetHeight;
      y += sheet.tall;
      put(sheet, '--stick', Math.min(0, view.h - sheet.tall) + 'px');
      anchors[sheet.id] = () => sheet.top;
    }
  });
  followers.push(y => {
    let changed = false;
    sheets.forEach((sheet, index) => {
      const next = sheets[index + 1];
      if (!next) return;
      const out = clamp((y + view.h - next.top) / view.h, 0, 1);
      if (out === sheet.out) return;
      sheet.out = out;
      put(sheet, '--out', out);
      sheet.classList.toggle('is-cut', out >= .5);
      put(sheet, '--t', smooth(clamp((out - .04) / .96, 0, 1)));
      put(next, '--in', out);
      sheet.classList.toggle('is-leaving', out > 0 && out < 1);
      if (sheet.covered !== (out >= 1)) {
        sheet.covered = out >= 1;
        sheet.classList.toggle('is-covered', sheet.covered);
        changed = true;
      }
    });
    if (changed) document.dispatchEvent(new Event('sheets'));
    return false;
  });
  let waiting = 0;
  const sizes = new ResizeObserver(() => { if (!waiting) waiting = requestAnimationFrame(() => { waiting = 0; measure(); }); });
  sheets.forEach(sheet => sizes.observe(sheet));
}
const hiddenBySheet = element => Boolean(element.closest('.sheet')?.covered);

/* ---------- Tours: chapters that take turns on one pinned stage ----------
   Pinned, the scroll through the track is the position among the chapters. Each chapter is told how far
   it is from being shown (--d) and the styles do the rest: back-to-back phones that flip, or a deck.
   Not pinned, every chapter is a block of its own and its phone stands up as it is scrolled to (--e). */
for (const tour of $$('.tour')) {
  const track = $('.tour__track', tour), pin = $('.tour__pin', tour), scene = $('.tour__scene', tour), chapters = $$('.chapter', tour);
  const phones = chapters.map(chapter => $('.chapter__phone', chapter)), videos = chapters.map(chapter => $('video', chapter));
  const hud = $('.tour__hud', tour);
  const deck = tour.dataset.tour === 'deck', intro = Number(tour.dataset.intro) || 0, count = chapters.length;
  let top = 0, lead = 0, step = 1, pos = 0, stood = intro ? 0 : 1, shown = -1, pinned = false, swiped = false, live = false, jump = -1, jumpTimer = 0;
  const lean = { x: 0, y: 0, tx: 0, ty: 0 };

  chapters.forEach((chapter, order) => {
    put(chapter, '--n', order);
    $$('.chapter__copy, .chapter__side', chapter).forEach(part => part.setAttribute('data-reveal', ''));
    // Half of the slab's edge: the other half is the phone standing behind this one.
    if (!deck) for (let layer = 0; layer < 8; layer++) {
      const rim = document.createElement('i');
      rim.className = 'rim';
      rim.style.setProperty('--k', layer);
      phones[order].prepend(rim);
    }
  });

  const load = video => { if (video && video.dataset.src) { video.src = video.dataset.src; delete video.dataset.src; video.load(); } };
  const sync = () => {
    const playing = live && !document.hidden && motionEnabled();
    videos.forEach((video, order) => {
      if (order !== shown || !playing) return video.pause();
      load(video);
      video.play()?.catch(() => {});
    });
    if (playing) load(videos[shown + 1]);
  };
  const tabs = leafTabs($('.tour__tabs', tour), index => {
    jump = index;
    clearTimeout(jumpTimer);
    jumpTimer = setTimeout(() => { jump = -1; }, 1600);
    const behavior = motionEnabled() ? 'smooth' : 'auto';
    if (pinned) scrollTo({ top: top + lead + index * step + 1, behavior });
    else if (swiped) scene.scrollTo({ left: index * scene.clientWidth, behavior });
    else scrollTo({ top: chapters[index].y - 96, behavior });
  });
  videos.forEach((video, order) => video.addEventListener('timeupdate', () => {
    if (order === shown && video.duration) put(tabs.leaf, '--p', clamp(video.currentTime / video.duration, 0, 1));
  }));
  function show(index) {
    if (index === shown) return;
    shown = index;
    chapters.forEach((chapter, order) => {
      chapter.classList.toggle('is-on', order === index);
      chapter.inert = pinned && order !== index;
    });
    if (jump === index) jump = -1;
    if (jump < 0) tabs.select(index, false, true);
    put(tabs.leaf, '--p', 0);
    sync();
  }

  layouts.push(() => {
    pinned = stage.matches;
    swiped = !pinned && narrow.matches;
    if (!swiped) scene.scrollLeft = 0;
    step = view.h * .9;
    lead = intro * view.h * .85;
    track.style.height = pinned ? Math.round(view.h + lead + (count - 1) * step + step * .5) + 'px' : '';
    tour.classList.toggle('is-pinned', pinned);
    hud.inert = pinned && intro && stood <= .62;
    chapters.forEach((chapter, order) => { chapter.inert = pinned && order !== shown; });
  });
  measures.push(() => {
    top = tour.top + within(track, tour);
    chapters.forEach((chapter, order) => {
      chapter.y = tour.top + within(phones[order], tour);
      chapter.tall = phones[order].offsetHeight;
      if (pinned) return;
      chapter.inert = false;
      for (const name of ['--d', '--a', '--vis', '--u', '--o', '--po', '--lie']) { chapter.style.removeProperty(name); if (chapter.kept) delete chapter.kept[name]; }
    });
    if (intro) anchors.showcase = () => pinned ? top + lead + 1 : chapters[0].y - 84;
  });

  function pinnedFrame(y, ease) {
    const scrolled = y - top;
    const aimStood = intro ? clamp(scrolled / lead, 0, 1) : 1, aimPos = clamp((scrolled - lead) / step, 0, count - 1);
    stood += (aimStood - stood) * ease;
    pos += (aimPos - pos) * ease;
    lean.x += (lean.tx - lean.x) * ease;
    lean.y += (lean.ty - lean.y) * ease;
    const still = Math.abs(aimStood - stood) + Math.abs(aimPos - pos) < .0006 && Math.abs(lean.tx - lean.x) + Math.abs(lean.ty - lean.y) < .002;
    if (still) { stood = aimStood; pos = aimPos; }

    // A chapter rests for the first and last quarter of its stretch; the turn happens in between.
    const whole = Math.min(count - 1, Math.floor(pos)), swing = smooth(clamp((pos - whole - .27) / .46, 0, 1)), at = whole + swing;
    const on = intro ? smooth(clamp((stood - .5) / .5, 0, 1)) : 1;
    put(tour, '--h', stood);
    put(tour, '--on', on);
    put(tour, '--mid', Math.sin(Math.PI * swing));
    put(tour, '--ry', (lean.x * 7).toFixed(2) + 'deg');
    put(tour, '--rx', (lean.y * -5).toFixed(2) + 'deg');
    tour.classList.toggle('is-toured', stood > .62);
    hud.inert = intro && stood <= .62;
    chapters.forEach((chapter, order) => {
      const d = order - at, far = Math.abs(d);
      put(chapter, '--d', d);
      put(chapter, '--vis', clamp(1 - far * 2.1, 0, 1) * (order === 0 ? on : 1));
      chapter.classList.toggle('is-near', far < 1);
      if (deck) {
        put(chapter, '--u', clamp(d, 0, 3));
        put(chapter, '--o', clamp(-d, 0, 1));
        put(chapter, '--po', d < 0 ? clamp(1 - (-d - .5) / .42, 0, 1) : clamp(3 - d, 0, 1));
      }
      if (intro && order === 0) put(chapter, '--lie', 1 - smooth(stood));
    });
    show(Math.round(at));
    return !still;
  }
  function swipedFrame(y) {
    // Side by side: where the row has been swiped to is the position among the chapters.
    const at = scene.scrollLeft / (scene.clientWidth || 1);
    const stand = motionEnabled() ? smooth(clamp((view.h - (chapters[0].y - y)) / (view.h * .62), 0, 1)) : 1;
    chapters.forEach((chapter, order) => {
      put(chapter, '--d', motionEnabled() ? clamp(order - at, -1, 1) : 0);
      put(chapter, '--a', motionEnabled() ? Math.min(1, Math.abs(order - at)) : 0);
      put(phones[order], '--e', stand);
    });
    show(clamp(Math.round(at), 0, count - 1));
    return false;
  }
  function stackedFrame(y) {
    let nearest = 0, least = Infinity;
    chapters.forEach((chapter, order) => {
      const from = chapter.y - y;
      put(phones[order], '--e', motionEnabled() ? smooth(clamp((view.h - from) / (view.h * .62), 0, 1)) : 1);
      const off = Math.abs(from + chapter.tall / 2 - view.h / 2);
      if (off < least) { least = off; nearest = order; }
    });
    show(nearest);
    return false;
  }
  followers.push((y, ease) => {
    const seen = !tour.covered && y + view.h > tour.top && y < tour.top + tour.tall;
    if (seen !== live) { live = seen; sync(); }
    return pinned ? pinnedFrame(y, ease) : swiped ? swipedFrame(y) : stackedFrame(y);
  });
  scene.addEventListener('scroll', wake, { passive: true });
  document.addEventListener('visibilitychange', sync);
  reducedMotion.addEventListener('change', sync);

  // The phone turns a little towards the pointer.
  pin.addEventListener('pointermove', event => {
    if (!pinned || event.pointerType !== 'mouse' || !motionEnabled()) return;
    lean.tx = clamp(event.clientX / view.w - .5, -.5, .5) * 2;
    lean.ty = clamp(event.clientY / view.h - .5, -.5, .5) * 2;
    wake();
  }, { passive: true });
  pin.addEventListener('pointerleave', () => { lean.tx = lean.ty = 0; wake(); });
}

/* ---------- Links inside the page ----------
   A sheet that has been passed is stuck under the others, so the browser no longer knows where it starts. */
function go(id, behavior) {
  const where = anchors[id];
  if (!where) return false;
  scrollTo({ top: id === 'top' ? 0 : where(), behavior: behavior || (motionEnabled() ? 'smooth' : 'auto') });
  return true;
}
document.addEventListener('click', event => {
  const link = event.target.closest('a[href^="#"]');
  if (!link || event.defaultPrevented || event.metaKey || event.ctrlKey) return;
  const id = link.getAttribute('href').slice(1);
  if (!go(id)) return;
  event.preventDefault();
  history.replaceState(null, '', id === 'top' ? location.pathname + location.search : '#' + id);
  if (link.classList.contains('skip')) document.getElementById(id).focus({ preventScroll: true });
});

/* ---------- Top bar ---------- */
{
  const bar = $('#bar'), links = $$('.top__links a'), ids = links.map(link => link.getAttribute('href').slice(1));
  let current = -2;
  followers.push(y => {
    bar.classList.toggle('is-scrolled', y > 28);
    const line = y + view.h * .4;
    let next = -1;
    ids.forEach((id, index) => { if (anchors[id] && anchors[id]() <= line) next = index; });
    if (y < 40) next = -1;
    if (next !== current) {
      current = next;
      links.forEach((link, index) => link.classList.toggle('is-on', index === next));
    }
    return false;
  });
}

/* ---------- Headings come up a character at a time ---------- */
for (const heading of $$('[data-split]')) {
  let order = 0;
  heading.setAttribute('aria-label', heading.textContent.trim());
  for (const node of Array.from(heading.childNodes)) {
    if (node.nodeType !== Node.TEXT_NODE) continue;
    const pieces = document.createDocumentFragment();
    // A Latin word stays whole, and a mark never starts a line.
    for (const token of node.textContent.match(/\s+|[A-Za-z0-9.]+|[^\s][，。、：；！？」）]?/gu) || []) {
      if (!token.trim()) { pieces.append(' '); continue; }
      const word = document.createElement('span');
      word.className = 'w';
      word.setAttribute('aria-hidden', 'true');
      for (const letter of token) {
        const span = document.createElement('span');
        span.className = 'ch';
        span.style.setProperty('--c', order++);
        span.textContent = letter;
        word.append(span);
      }
      pieces.append(word);
    }
    node.replaceWith(pieces);
  }
}

/* ---------- Things arrive when they are scrolled to ---------- */
{
  const arrive = new IntersectionObserver(entries => {
    for (const entry of entries) {
      if (!entry.isIntersecting) continue;
      entry.target.classList.add('is-in');
      arrive.unobserve(entry.target);
    }
  }, { threshold: .12, rootMargin: '0px 0px -6% 0px' });
  $$('[data-reveal]').forEach(element => arrive.observe(element));
}

/* ---------- A card leans towards the pointer ---------- */
if (matchMedia('(hover: hover) and (pointer: fine)').matches) {
  for (const card of $$('[data-tilt]')) {
    card.addEventListener('pointermove', event => {
      const box = card.getBoundingClientRect();
      const x = clamp((event.clientX - box.left) / box.width, 0, 1), y = clamp((event.clientY - box.top) / box.height, 0, 1);
      card.style.setProperty('--mx', (x * 100).toFixed(1) + '%');
      card.style.setProperty('--my', (y * 100).toFixed(1) + '%');
      if (motionEnabled()) {
        card.style.setProperty('--ty', ((x - .5) * 8).toFixed(2) + 'deg');
        card.style.setProperty('--tx', ((.5 - y) * 8).toFixed(2) + 'deg');
      }
      card.classList.add('is-tilting');
    }, { passive: true });
    card.addEventListener('pointerleave', () => {
      card.classList.remove('is-tilting');
      card.style.setProperty('--tx', '0deg');
      card.style.setProperty('--ty', '0deg');
    });
  }
}

/* ---------- Recordings outside the tours play while they can be seen ---------- */
for (const video of $$('video[data-auto]')) {
  let seen = false;
  const sync = () => {
    if (!seen || hiddenBySheet(video) || document.hidden || !motionEnabled()) return video.pause();
    if (video.dataset.src) { video.src = video.dataset.src; delete video.dataset.src; }
    video.play()?.catch(() => {});
  };
  new IntersectionObserver(([entry]) => { seen = entry.isIntersecting; sync(); }, { threshold: .25 }).observe(video);
  document.addEventListener('sheets', sync);
  document.addEventListener('visibilitychange', sync);
  reducedMotion.addEventListener('change', sync);
}

/* ---------- Detent Dial: thinking effort, four stops ---------- */
{
  const dial = $('.dial'), knob = $('.dial-knob', dial), output = $('.dial-value', dial), ticks = $('.dial-ticks', dial);
  const names = ['低', '中', '高', '超高'], per = 3, max = (names.length - 1) * per, sweep = 135, unit = sweep * 2 / max;
  const angleOf = value => -sweep + value * unit;
  const normalize = value => clamp(Math.round(value / per) * per, 0, max);
  let value = normalize(Number(knob.getAttribute('aria-valuenow')) * per), dragAngle, offset, pop;

  ticks.append(...Array.from({ length: max + 1 }, (_, index) => {
    const tick = document.createElement('i');
    tick.style.setProperty('--a', angleOf(index) + 'deg');
    tick.toggleAttribute('data-stop', index % per === 0);
    return tick;
  }));
  const tickList = Array.from(ticks.children);
  const position = springValue([angleOf(value)], ([turn]) => dial.style.setProperty('--turn', turn + 'deg'), motionEnabled);

  function render() {
    output.value = names[value / per];
    knob.setAttribute('aria-valuenow', value / per);
    knob.setAttribute('aria-valuetext', names[value / per]);
    tickList.forEach((tick, index) => tick.toggleAttribute('data-on', index <= value));
  }
  function setValue(next, pointerTurn) {
    const previous = value;
    value = normalize(next);
    const detent = angleOf(value);
    const turn = pointerTurn !== undefined && motionEnabled() ? detent + (pointerTurn - detent) * .32 : detent;
    if (pointerTurn === undefined) position.to([turn]); else position.set([turn]);
    if (previous === value) return;
    render();
    pop?.cancel();
    if (motionEnabled()) {
      pop = output.animate([
        { transform: `translateY(${value > previous ? 7 : -7}px)`, opacity: .2 },
        { transform: 'none', opacity: 1 },
      ], { duration: 260, easing: 'cubic-bezier(.2,.9,.3,1.2)' });
      tickList[value].animate([{ scale: '1 1.6' }, { scale: '1 1' }], { duration: 300, easing: 'ease-out' });
    }
  }
  function pointerAngle(event) {
    const box = dial.getBoundingClientRect();
    const dx = event.clientX - (box.left + box.width / 2), dy = event.clientY - (box.top + box.height / 2);
    if (Math.hypot(dx, dy) < box.width * .07) return dragAngle;
    const angle = Math.atan2(dx, -dy) * 180 / Math.PI;
    // Crossing the gap at the bottom keeps the current side.
    return Math.abs(angle) > sweep ? (dragAngle < 0 ? -sweep : sweep) : angle;
  }
  bindDrag(knob, {
    horizontal: true,
    start(event) {
      position.stop();
      dragAngle = position.value[0];
      offset = position.value[0] - pointerAngle(event);
      dial.dataset.dragging = '';
    },
    move(event) {
      const angle = pointerAngle(event);
      dragAngle = angle;
      const turn = rubberBand(angle + offset, -sweep, sweep, 22);
      setValue((turn + sweep) / unit, turn);
    },
    end() {
      delete dial.dataset.dragging;
      position.to([angleOf(value)]);
    },
  });
  knob.addEventListener('keydown', event => {
    const delta = { ArrowUp: per, ArrowRight: per, ArrowDown: -per, ArrowLeft: -per }[event.key];
    let next = delta === undefined ? null : value + delta;
    if (event.key === 'Home') next = 0;
    if (event.key === 'End') next = max;
    if (next === null) return;
    event.preventDefault();
    setValue(next);
  });
  position.set(position.value);
  render();
}

/* ---------- Ink Switch: Plan mode ---------- */
{
  const ink = $('.ink'), fill = $('.ink-fill', ink), knob = $('.ink-knob', ink), splash = $$('.ink-splash i', ink);
  const holder = ink.closest('.widget');
  let motions = [];
  const cancel = () => { motions.forEach(motion => motion.cancel()); motions = []; };
  reducedMotion.addEventListener('change', cancel);
  ink.addEventListener('click', () => {
    const on = ink.getAttribute('aria-checked') !== 'true';
    ink.setAttribute('aria-checked', String(on));
    holder.toggleAttribute('data-done', on);
    cancel();
    if (!motionEnabled()) return;
    motions.push(knob.animate([
      { scale: '1 1' }, { scale: '1.3 .84', offset: .32 }, { scale: '.94 1.06', offset: .68 }, { scale: '1 1' },
    ], { duration: 520, easing: 'cubic-bezier(.3,.7,.4,1)' }));
    if (on) {
      motions.push(fill.animate([
        { clipPath: 'circle(0px at 23px 50%)' }, { clipPath: 'circle(14px at 23px 50%)', offset: .18 }, { clipPath: 'circle(80px at 23px 50%)' },
      ], { duration: 640, easing: 'cubic-bezier(.2,.75,.25,1)' }));
      splash.forEach((drop, index) => {
        const angle = (-60 + index * 60) * Math.PI / 180;
        const x = Math.cos(angle) * (22 + index * 4), y = Math.sin(angle) * 14;
        motions.push(drop.animate([
          { opacity: 1, transform: 'translate(0, 0) scale(1)' },
          { opacity: 1, transform: `translate(${x}px, ${y}px) scale(.9)`, offset: .55 },
          { opacity: 0, transform: `translate(${x * 1.25}px, ${y * 1.25}px) scale(0)` },
        ], { duration: 460, delay: 40 + index * 30, easing: 'cubic-bezier(.2,.8,.3,1)' }));
      });
    } else {
      motions.push(fill.animate([
        { clipPath: 'circle(80px at 61px 50%)' }, { clipPath: 'circle(18px at 61px 50%)', offset: .7 }, { clipPath: 'circle(0px at 61px 50%)' },
      ], { duration: 460, easing: 'cubic-bezier(.5,0,.3,1)' }));
    }
  });
}

/* ---------- Hold to Confirm: approving a command ---------- */
{
  const button = $('.hold'), fill = $('.hold-fill', button), label = $('.hold-label', button), hint = $('#hold-status');
  const duration = 1100;
  let progress, tremble, started, hintTimer, resetTimer, holdTimer, pointer;
  const level = springValue([0], ([value]) => { fill.style.scale = clamp(value, 0, 1) + ' 1'; }, motionEnabled);
  function say(text) {
    clearTimeout(hintTimer);
    hint.textContent = text;
    hint.toggleAttribute('data-show', Boolean(text));
    if (text) hintTimer = setTimeout(() => hint.removeAttribute('data-show'), 1500);
  }
  function start() {
    if (button.hasAttribute('data-done') || button.hasAttribute('data-holding')) return false;
    started = performance.now();
    button.dataset.holding = '';
    level.stop();
    if (motionEnabled()) {
      progress = fill.animate([{ scale: fill.style.scale || '0 1' }, { scale: '1 1' }], { duration, easing: 'cubic-bezier(.45,0,.6,1)', fill: 'forwards' });
      tremble = label.animate([{ translate: '0 0' }, { translate: '-.6px 0' }, { translate: '.6px 0' }, { translate: '0 0' }], { duration: 110, iterations: Infinity, delay: duration * .55 });
    } else level.set([1]);
    holdTimer = setTimeout(finished, duration);
    return true;
  }
  function release() {
    if (!button.hasAttribute('data-holding')) return;
    delete button.dataset.holding;
    clearTimeout(holdTimer);
    const amount = parseFloat(getComputedStyle(fill).scale) || 0;
    progress?.cancel();
    tremble?.cancel();
    level.set([amount]);
    level.to([0]);
    if (performance.now() - started < 240) say('继续按住才会批准');
  }
  function finished() {
    if (!button.hasAttribute('data-holding')) return;
    progress?.cancel();
    tremble?.cancel();
    level.set([1]);
    delete button.dataset.holding;
    button.dataset.done = '';
    button.setAttribute('aria-label', '已批准');
    say('已批准，Codex 继续运行');
    vibrateOnTouch(pointer);
    clearTimeout(resetTimer);
    resetTimer = setTimeout(() => {
      delete button.dataset.done;
      button.removeAttribute('aria-label');
      level.to([0]);
    }, 1900);
  }
  bindDrag(button, {
    start(event) { if (!start()) return false; pointer = event; },
    end() { pointer = null; release(); },
  });
  button.addEventListener('contextmenu', event => event.preventDefault());
  button.addEventListener('keydown', event => {
    if (event.key !== ' ' && event.key !== 'Enter') return;
    event.preventDefault();
    if (!event.repeat) start();
  });
  button.addEventListener('keyup', event => { if (event.key === ' ' || event.key === 'Enter') release(); });
  button.addEventListener('blur', release);
  addEventListener('blur', release);
  document.addEventListener('visibilitychange', release);
}

/* ---------- Swipe to Confirm: handing an idea to Codex ---------- */
{
  const track = $('.swipe'), knob = $('.swipe-knob', track), status = $('#swipe-status');
  const max = () => track.offsetWidth - 52;
  let origin, scale, timer, completion;
  const position = springValue([0], ([x]) => {
    track.style.setProperty('--x', x);
    track.style.setProperty('--progress', clamp(x / max(), 0, 1));
  }, motionEnabled);
  function confirm(event) {
    position.to([max()]);
    track.dataset.done = '';
    status.textContent = '已交给 Codex';
    if (motionEnabled()) completion = knob.animate([{ scale: '.96' }, { scale: '1.06' }, { scale: '1' }], { duration: 260, easing: 'cubic-bezier(.2,.9,.34,1.16)' });
    vibrateOnTouch(event);
    clearTimeout(timer);
    timer = setTimeout(() => {
      delete track.dataset.done;
      status.textContent = '';
      position.to([0]);
    }, 1600);
  }
  reducedMotion.addEventListener('change', () => completion?.cancel());
  bindDrag(knob, {
    horizontal: true,
    start(event) {
      if (track.hasAttribute('data-done')) return false;
      position.stop();
      scale = track.getBoundingClientRect().width / track.offsetWidth || 1;
      origin = event.clientX / scale - position.value[0];
      track.dataset.drag = '';
    },
    move(event) {
      const extent = max(), x = event.clientX / scale - origin, snap = extent - 12;
      position.set([rubberBand(x > snap && x < extent ? snap + Math.sqrt((x - snap) / 12) * 12 : x, 0, extent, 20)]);
    },
    end(event, { released, vx }) {
      delete track.dataset.drag;
      const x = position.value[0], velocity = vx / scale;
      if (released && (x >= max() * .88 || (x > max() * .32 && velocity > 450 && x + velocity * .12 >= max()))) confirm(event);
      else position.to([0], [velocity * .4]);
    },
  });
  knob.addEventListener('click', event => { if (event.detail === 0 && track.dataset.done === undefined) confirm(); });
}

/* ---------- Usage: a range and its bars ---------- */
{
  const panel = $('#usage-bars');
  const data = [[2, 4, 3, 6, 5, 3, 4], [5, 7, 6, 8, 7, 9, 6], [3, 5, 8, 6, 9, 7, 10], [4, 6, 5, 7, 8, 9, 10]];
  const names = ['今天的用量趋势', '近 7 天的用量趋势', '近 30 天的用量趋势', '全部用量趋势'];
  panel.append(...Array.from({ length: 7 }, (_, bar) => {
    const item = document.createElement('i');
    item.style.setProperty('--i', bar);
    return item;
  }));
  const bars = Array.from(panel.children);
  const paint = index => {
    const series = data[index], peak = Math.max(...series);
    bars.forEach((bar, at) => {
      bar.style.setProperty('--h', Math.round(series[at] / 10 * 56) + 'px');
      bar.style.setProperty('--tone', series[at] === peak ? '100%' : `${30 + series[at] * 4}%`);
    });
    panel.setAttribute('aria-label', names[index] + '（示例数据）');
  };
  paint(leafTabs($('#usage-tabs'), paint).index);
}

/* ---------- Scrub Wave: a voice note ---------- */
{
  const bars = $('.wave-bars'), toggle = $('.wave-play');
  const heights = [12, 20, 30, 18, 38, 44, 26, 16, 34, 40, 22, 14, 28, 42, 36, 20, 12, 24, 38, 30, 18, 26, 44, 32, 16, 22, 34, 20, 14, 10];
  const items = heights.map(height => {
    const bar = document.createElement('i');
    bar.style.setProperty('--h', height + 'px');
    return bars.appendChild(bar);
  });
  let value = 35, frame = 0, box;
  function set(next) {
    value = clamp(next, 0, 100);
    const lit = Math.round(value / 100 * items.length);
    items.forEach((bar, index) => bar.toggleAttribute('data-on', index < lit));
    bars.setAttribute('aria-valuenow', Math.round(value));
    bars.setAttribute('aria-valuetext', `${Math.round(value)}%`);
  }
  const stop = () => { cancelAnimationFrame(frame); frame = 0; toggle.setAttribute('aria-pressed', 'false'); toggle.setAttribute('aria-label', '播放'); };
  function run(last) {
    frame = requestAnimationFrame(now => {
      if (!motionEnabled()) return stop();
      set(value + (now - last) / 60);
      if (value >= 100) { set(0); return stop(); }
      run(now);
    });
  }
  const position = springValue([value], ([next]) => set(next), motionEnabled);
  toggle.addEventListener('click', () => {
    if (frame) return stop();
    position.stop();
    toggle.setAttribute('aria-pressed', 'true');
    toggle.setAttribute('aria-label', '暂停');
    run(performance.now());
  });
  const fromPointer = event => position.set([(event.clientX - box.left) / box.width * 100]);
  bindDrag(bars, {
    horizontal: true,
    start(event) {
      if (frame) stop();
      position.stop();
      box = bars.getBoundingClientRect();
      fromPointer(event);
    },
    move: fromPointer,
    end(_event, { released, vx }) {
      const velocity = vx / box.width * 100;
      position.to([clamp(value + (released ? velocity * .07 : 0), 0, 100)], [velocity * .3]);
    },
  });
  bars.addEventListener('keydown', event => {
    const delta = { ArrowRight: 5, ArrowUp: 5, ArrowLeft: -5, ArrowDown: -5 }[event.key];
    if (event.key === 'Home') set(0); else if (event.key === 'End') set(100); else if (delta !== undefined) set(value + delta); else return;
    event.preventDefault();
    position.stop();
  });
  set(value);
}

/* ---------- Bell Toggle: reminders ---------- */
{
  const button = $('.bell'), state = $('.bell-state');
  button.addEventListener('click', () => {
    const on = button.getAttribute('aria-pressed') !== 'true';
    button.setAttribute('aria-pressed', String(on));
    state.textContent = on ? '到点提醒已开' : '到点提醒已关';
    if (!on || !motionEnabled()) return;
    const swing = [0, 18, -15, 11, -7, 3, 0].map(degrees => ({ rotate: degrees + 'deg' }));
    $('.body', button).animate(swing, { duration: 760, easing: 'ease-out' });
    $('.clapper', button).animate(swing.map(({ rotate }) => ({ rotate: (-parseFloat(rotate) * 1.4) + 'deg', translate: `${parseFloat(rotate) * .08}px 0` })), { duration: 760, delay: 40, easing: 'ease-out' });
  });
}

/* ---------- A page opens out of the row that was tapped ---------- */
{
  const box = $('#morph'), list = $('.morph__list', box), page = $('.morph__page', box), title = $('.morph__bar strong', page);
  const back = $('.morph__back', page), rows = $$('.morph__row', box);
  let from = null, motion = null;
  const hole = row => {
    const outer = box.getBoundingClientRect(), inner = row.getBoundingClientRect();
    return `inset(${inner.top - outer.top}px ${outer.right - inner.right}px ${outer.bottom - inner.bottom}px ${inner.left - outer.left}px round 12px)`;
  };
  function run(open) {
    motion?.cancel();
    const small = hole(from), full = 'inset(0px 0px 0px 0px round 18px)';
    if (!motionEnabled()) return open ? null : finish();
    motion = page.animate({ clipPath: open ? [small, full] : [full, small], opacity: open ? [.6, 1] : [1, 1, .4] },
      { duration: open ? 620 : 440, easing: open ? 'cubic-bezier(.16,1,.3,1)' : 'cubic-bezier(.5,0,.2,1)' });
    motion.onfinish = () => { motion = null; if (!open) finish(); };
  }
  function finish() {
    page.hidden = true;
    from.removeAttribute('data-away');
    from.focus({ preventScroll: true });
    from = null;
  }
  rows.forEach(row => row.addEventListener('click', () => {
    if (from) return;
    from = row;
    title.textContent = $('strong', row).textContent;
    page.hidden = false;
    list.inert = true;
    box.dataset.open = '';
    run(true);
    row.dataset.away = '';
    back.focus({ preventScroll: true });
  }));
  back.addEventListener('click', () => {
    if (!from || !box.hasAttribute('data-open')) return;
    delete box.dataset.open;
    list.inert = false;
    from.removeAttribute('data-away');
    run(false);
  });
}

/* ---------- A sent message leaves the field and lands in the conversation ---------- */
{
  const box = $('#flight'), talk = $('.flight__talk', box), text = $('.flight__text', box), send = $('.flight__go', box);
  const lines = [
    ['把排序改成按截止日期', '好，改 list.sort，再跑一遍测试。'],
    ['过期的条目标成红色', '加一个 overdue 样式，马上。'],
    ['顺便补上测试', '补了 3 个用例，全部通过。'],
  ];
  let turnAt = 0, busy = false;
  const bubble = (kind, words) => {
    const item = document.createElement('p');
    item.className = 'bubble bubble--' + kind;
    item.textContent = words;
    talk.append(item);
    while (talk.children.length > 5) talk.firstElementChild.remove();
    return item;
  };
  const wait = time => new Promise(done => setTimeout(done, motionEnabled() ? time : 0));
  send.addEventListener('click', async () => {
    if (busy) return;
    busy = true;
    const [ask, answer] = lines[turnAt % lines.length];
    const start = text.getBoundingClientRect();
    const mine = bubble('me', ask), end = mine.getBoundingClientRect();
    if (motionEnabled()) {
      mine.animate([
        { transform: `translate(${start.left - end.left - 13}px, ${start.top - end.top + (start.height - end.height) / 2}px)`, background: 'transparent', color: 'var(--ink)' },
        { transform: 'none' },
      ], { duration: 560, easing: 'cubic-bezier(.2,.9,.3,1.1)' });
      text.animate({ opacity: [0, 0, 1], transform: ['translateY(8px)', 'translateY(8px)', 'none'] }, { duration: 520, easing: 'ease-out' });
    }
    text.textContent = lines[++turnAt % lines.length][0];
    await wait(620);
    const reply = bubble('it bubble--dots', '');
    reply.innerHTML = '<i style="--n:0"></i><i style="--n:1"></i><i style="--n:2"></i>';
    if (motionEnabled()) reply.animate({ transform: ['scale(.4)', 'none'], opacity: [0, 1] }, { duration: 320, easing: 'cubic-bezier(.2,.9,.3,1.2)' });
    await wait(1100);
    reply.className = 'bubble bubble--it';
    reply.textContent = answer;
    if (motionEnabled()) reply.animate({ transform: ['scale(.94)', 'none'] }, { duration: 300, easing: 'cubic-bezier(.2,.9,.3,1.2)' });
    busy = false;
  });
  bubble('it', '排序现在是按标题来的。');
}

/* ---------- Icons that answer a tap ---------- */
{
  const grid = $('#glyphs');
  const set = [['Terminal', 'draw', '终端'], ['Edit', 'wiggle', '编辑'], ['Lock', 'pop', '锁'], ['ShieldCheck', 'draw', '已校验'], ['Wifi', 'draw', '网络'],
    ['Refresh', 'spin', '刷新'], ['Search', 'wiggle', '搜索'], ['PushPin', 'drop', '置顶'], ['Link', 'wiggle', '链接'], ['ArrowDownToLine', 'drop', '下载'],
    ['AutoAwesome', 'spin', '灵感'], ['Checklist', 'draw', '清单'], ['NotificationsNone', 'wiggle', '提醒'], ['ChatBubbleOutline', 'pop', '对话'], ['CallSplit', 'draw', '子代理'],
    ['FolderOpen', 'pop', '文件夹'], ['Tune', 'nudge', '调整'], ['Code', 'nudge', '代码'], ['Power', 'spin', '电源'], ['RobotOutline', 'wiggle', '助理']];
  const buttons = set.map(([name, move, label]) => {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'glyph';
    button.dataset.m = move;
    button.setAttribute('aria-label', label);
    button.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true"><use href="#i-${name}"/></svg>`;
    const play = () => { if (motionEnabled()) button.classList.add('is-playing'); };
    button.addEventListener('pointerenter', play);
    button.addEventListener('click', play);
    button.addEventListener('animationend', () => button.classList.remove('is-playing'));
    return grid.appendChild(button);
  });
  // The first time they are seen, a wave runs through them.
  const once = new IntersectionObserver(([entry]) => {
    if (!entry.isIntersecting) return;
    once.disconnect();
    if (motionEnabled()) buttons.forEach((button, order) => setTimeout(() => button.classList.add('is-playing'), 500 + order * 55));
  }, { threshold: .6 });
  once.observe(grid);
}

/* ---------- Motion that stops when it is told to ---------- */
{
  const box = $('#calm'), toggle = $('.calm__switch', box), state = $('.state', box);
  toggle.addEventListener('click', () => {
    const still = toggle.getAttribute('aria-checked') !== 'true';
    toggle.setAttribute('aria-checked', String(still));
    box.toggleAttribute('data-still', still);
    state.textContent = still ? '直接到位，不再播放' : '动效开着';
  });
}

/* ---------- A comment on a changed line goes to the draft first ---------- */
{
  const box = $('#patch'), note = $('.patch__note', box), words = $('span', note), lines = $$('.patch__line', box);
  lines.forEach(line => line.addEventListener('click', () => {
    const on = !line.hasAttribute('data-on');
    lines.forEach(other => other.toggleAttribute('data-on', on && other === line));
    note.toggleAttribute('data-on', on);
    words.textContent = on ? `草稿里多了一条：第 ${line.dataset.n} 行的评论` : '评论会先进草稿';
    if (on && motionEnabled()) note.animate({ transform: ['translateY(6px) scale(.97)', 'none'], opacity: [.3, 1] }, { duration: 360, easing: 'cubic-bezier(.2,.9,.3,1.15)' });
  }));
}

/* ---------- Connect: three steps ---------- */
{
  const track = $('.guide .steps-track'), dots = $$('i', track), panes = $$('.guide__pane');
  const [back, next] = $$('.guide .steps-nav button');
  let step = 1, timer = 0, seen = false;
  function set(value) {
    step = clamp(value, 1, dots.length);
    track.style.setProperty('--f', ((step - 1) / (dots.length - 1)).toFixed(3));
    dots.forEach((dot, index) => {
      dot.toggleAttribute('data-on', index < step);
      dot.toggleAttribute('data-current', index === step - 1);
    });
    panes.forEach((pane, index) => pane.classList.toggle('is-on', index === step - 1));
    track.setAttribute('aria-valuenow', step);
    track.setAttribute('aria-valuetext', `第 ${step} 步，共 ${dots.length} 步`);
    back.disabled = step === 1;
    next.disabled = step === dots.length;
  }
  const quiet = () => { clearInterval(timer); timer = -1; };
  back.addEventListener('click', () => { quiet(); set(step - 1); });
  next.addEventListener('click', () => { quiet(); set(step + 1); });
  // Until someone steps through it, it walks itself while it is on screen.
  const sync = () => {
    if (timer === -1) return;
    clearInterval(timer);
    timer = seen && motionEnabled() && !document.hidden && !hiddenBySheet(track)
      ? setInterval(() => set(step === dots.length ? 1 : step + 1), 3600) : 0;
  };
  new IntersectionObserver(([entry]) => { seen = entry.isIntersecting; sync(); }, { threshold: .6 }).observe(track);
  reducedMotion.addEventListener('change', sync);
  document.addEventListener('sheets', sync);
  document.addEventListener('visibilitychange', sync);
  set(step);
}

/* ---------- Connect: one line between the phone and the computer (after Elastic String) ---------- */
{
  const box = $('.string'), svg = $('svg', box), path = $('.string__line', box), packets = $$('.string__packet', box);
  const relay = $('.string__relay', box), relayText = $('text', relay), panes = $$('.route__pane');
  const a = { x: 96, y: 88 }, b = { x: 424, y: 88 }, hops = ['', 'Cloudflare 隧道', '你的域名', '你的 VPS'];
  let x = 260, bend = 0, origin, units, frame = 0, seen = false;
  const at = t => {
    const u = 1 - t, cy = 88 + bend * 2;
    return [u * u * a.x + 2 * u * t * x + t * t * b.x, u * u * a.y + 2 * u * t * cy + t * t * b.y];
  };
  function place(now) {
    const time = motionEnabled() ? now / 2600 : 0;
    packets.forEach((packet, index) => {
      const turn = (time + index / packets.length) % 1;
      const [px, py] = at(index === 1 ? 1 - turn : turn);
      packet.setAttribute('cx', px.toFixed(1));
      packet.setAttribute('cy', py.toFixed(1));
    });
    const [rx, ry] = at(.5);
    relay.setAttribute('transform', `translate(${rx.toFixed(1)} ${ry.toFixed(1)})`);
  }
  const position = springValue([0], ([y]) => {
    bend = y;
    path.setAttribute('d', `M${a.x} ${a.y} Q${x.toFixed(1)} ${(88 + y * 2).toFixed(1)} ${b.x} ${b.y}`);
    if (!frame) place(performance.now());
  }, motionEnabled);
  const run = now => { place(now); frame = seen && motionEnabled() && !document.hidden && !hiddenBySheet(box) ? requestAnimationFrame(run) : 0; };
  const sync = () => { if (!frame) frame = requestAnimationFrame(run); };
  new IntersectionObserver(([entry]) => { seen = entry.isIntersecting; sync(); }).observe(box);
  document.addEventListener('visibilitychange', sync);
  document.addEventListener('sheets', sync);
  reducedMotion.addEventListener('change', sync);
  const toSvg = event => new DOMPoint(event.clientX, event.clientY).matrixTransform(svg.getScreenCTM().inverse());
  bindDrag(box, {
    start(event) {
      position.stop();
      origin = toSvg(event).y / 2 - position.value[0];
      units = 1 / Math.abs(svg.getScreenCTM().d);
    },
    move(event) {
      const point = toSvg(event);
      x = clamp(point.x, 150, 370);
      position.set([rubberBand(point.y / 2 - origin, -26, 26, 14)]);
    },
    end(_event, { vy }) { position.to([0], [vy * units * .23]); },
  });
  const pluck = amount => { x = 260; position.set([motionEnabled() ? amount : 0]); position.to([0]); };
  box.addEventListener('keydown', event => {
    if (event.key !== ' ' && event.key !== 'Enter') return;
    event.preventDefault();
    pluck(20);
  });
  const route = index => {
    panes.forEach((pane, at) => pane.classList.toggle('is-on', at === index));
    relay.style.opacity = index ? 1 : 0;
    if (index) relayText.textContent = hops[index];
    pluck(index ? -14 : 12);
  };
  leafTabs($('#route-tabs'), route);
  relay.style.opacity = 0;
  position.set([0]);
}

/* ---------- Figures roll to their number ---------- */
for (const figure of $$('[data-reels]')) {
  [...figure.dataset.reels].forEach((digit, order) => {
    const reel = document.createElement('span'), strip = document.createElement('span');
    reel.className = 'reel';
    strip.className = 'strip';
    strip.style.setProperty('--digit', motionEnabled() ? 10 + Number(digit) : Number(digit));
    strip.style.setProperty('--n', order);
    strip.setAttribute('aria-hidden', 'true');
    for (let turn = 0; turn < 20; turn++) {
      const cell = document.createElement('span');
      cell.textContent = turn % 10;
      strip.append(cell);
    }
    reel.append(strip);
    figure.append(reel);
  });
}

/* ---------- Questions open and close at their own height ---------- */
for (const item of $$('.faq details')) {
  const summary = $('summary', item), answer = $('.faq__a', item);
  let motion = null;
  const run = open => {
    motion?.cancel();
    const from = answer.offsetHeight;
    if (open) item.open = true;
    item.classList.toggle('is-open', open);
    const to = open ? answer.scrollHeight : 0;
    if (!motionEnabled() || !answer.animate) { item.open = open; return; }
    motion = answer.animate({ height: [from + 'px', to + 'px'], opacity: open ? [.2, 1] : [1, 0] },
      { duration: open ? 520 : 300, easing: 'cubic-bezier(.16,1,.3,1)' });
    motion.onfinish = () => { motion = null; if (!open) item.open = false; };
  };
  summary.addEventListener('click', event => {
    event.preventDefault();
    const open = !item.classList.contains('is-open');
    if (open) for (const other of $$('.faq details.is-open')) if (other !== item) $('summary', other).click();
    run(open);
  });
}

/* ---------- The film opens out of its button ---------- */
{
  const film = $('#film'), video = $('video', film), box = $('.film__box', film);
  let opener = null;
  const close = () => {
    if (!film.open || !film.classList.contains('is-open')) return;
    film.classList.remove('is-open');
    video.pause();
    setTimeout(() => { film.close(); opener?.focus(); }, motionEnabled() ? 360 : 0);
  };
  for (const button of $$('[data-film]')) {
    button.addEventListener('click', () => {
      opener = button;
      if (video.dataset.src) { video.src = video.dataset.src; delete video.dataset.src; }
      film.showModal();
      const from = button.getBoundingClientRect(), to = box.getBoundingClientRect();
      box.style.setProperty('--fx', from.left + from.width / 2 - (to.left + to.width / 2) + 'px');
      box.style.setProperty('--fy', from.top + from.height / 2 - (to.top + to.height / 2) + 'px');
      void box.offsetWidth;
      film.classList.add('is-open');
      video.play()?.catch(() => {});
    });
  }
  $('.film__close', film).addEventListener('click', close);
  film.addEventListener('click', event => { if (event.target === film) close(); });
  film.addEventListener('cancel', event => { event.preventDefault(); close(); });
}

/* ---------- The latest release, straight from GitHub ---------- */
{
  const megabytes = bytes => (bytes / 1048576).toFixed(1) + ' MB';
  function showRelease(release) {
    if (!release || !release.tag_name || !Array.isArray(release.assets)) return;
    const find = pattern => release.assets.find(asset => pattern.test(asset.name));
    const files = { android: find(/\.apk$/i), windows: find(/Setup\.exe$/i), zip: find(/windows\.zip$/i), sums: find(/^SHA256SUMS\.txt$/i) };
    if (!files.android || !files.windows) return;
    $$('[data-version]').forEach(element => { element.textContent = release.tag_name; });
    for (const kind of ['android', 'windows']) {
      $$(`[data-dl="${kind}"]`).forEach(link => { link.href = files[kind].browser_download_url; });
      $$(`[data-size="${kind}"]`).forEach(element => { element.textContent = megabytes(files[kind].size); });
    }
    for (const kind of ['zip', 'sums']) $$(`[data-link="${kind}"]`).forEach(link => {
      const file = files[kind];
      link.closest('li').hidden = !file;
      if (file) link.href = file.browser_download_url;
      else link.removeAttribute('href');
    });
    const date = new Date(release.published_at), element = $('[data-date]');
    element.hidden = Number.isNaN(date.getTime());
    if (!Number.isNaN(date.getTime())) {
      element.textContent = `，发布于 ${date.getFullYear()} 年 ${date.getMonth() + 1} 月 ${date.getDate()} 日`;
      element.hidden = false;
    }
  }
  function showStars(count) {
    const element = $('[data-stars]');
    if (!(count > 0)) return;
    element.textContent = count >= 1000 ? (count / 1000).toFixed(1) + 'k' : count;
    element.hidden = false;
  }
  async function remote(key, url, use) {
    try {
      const kept = JSON.parse(sessionStorage.getItem(key) || 'null');
      if (kept && Date.now() - kept.at < 600000) return use(kept.data);
    } catch { /* storage may be closed */ }
    try {
      const response = await fetch(url, { headers: { Accept: 'application/vnd.github+json' } });
      if (!response.ok) return;
      const data = await response.json();
      use(data);
      try { sessionStorage.setItem(key, JSON.stringify({ at: Date.now(), data })); } catch { /* same */ }
    } catch { /* the page keeps the version it was built with */ }
  }
  remote('pocket-release', `https://api.github.com/repos/${REPO}/releases/latest`, showRelease);
  remote('pocket-repo', `https://api.github.com/repos/${REPO}`, data => showStars(data && data.stargazers_count));
}

/* ---------- Start: measure once everything above has said what it needs ---------- */
root.classList.add('js');
measure();
if (location.hash) go(location.hash.slice(1), 'auto');
document.fonts?.ready.then(measure);
addEventListener('load', measure);
