/// The JavaScript that lays out a chapter inside the web view: it splits the text into pages, finds and
/// restores places in it, draws highlights and reports what the reader does.
///
/// A place in a chapter is a number of UTF-16 units into the text of its body, counted over every text node in
/// order. That doesn't depend on the font, the window or the highlights drawn, and is the same number Swift gets
/// by adding up the chapter's text (see `ReaderText`), so search results found in Swift can be shown here.
///
/// It runs in a content world of its own. Scripts inside books never run.
enum ReaderScript {
    static let source = #"""
(function () {
  'use strict';
  if (window.nightstand) return;

  const post = message => {
    try { window.webkit.messageHandlers.nightstand.postMessage(Object.assign({ url: location.href }, message)); } catch (error) { /* no app to tell */ }
  };
  const XHTML = 'http://www.w3.org/1999/xhtml';
  const TOP = 40, BOTTOM = 32;

  let settings = null;        // what the app asked for: theme, font, spacing, pages or scrolling
  let highlights = [];        // [{id, start, end, text, color}]
  let marks = [];             // ids of the places in this chapter that the table of contents points at
  let target = { kind: 'start' };
  let page = 0, pages = 1, width = 0, height = 0, rightToLeft = false;
  let textNodes = null, total = 0;
  let isImagePage = false;
  let declaredViewport = '';    // the size the publisher gave the page, for a fixed layout
  const touch = 'ontouchstart' in window;
  let fixed = null;             // {width, height} of a page whose layout the publisher fixed

  const root = () => document.documentElement;
  const body = () => document.body;
  const clamp = (value, low, high) => Math.min(high, Math.max(low, value));

  // MARK: Text and offsets

  /// Every text node with where it starts. Rebuilt after highlights change the nodes.
  function nodes() {
    if (textNodes) return textNodes;
    textNodes = [];
    total = 0;
    const walker = document.createTreeWalker(body(), NodeFilter.SHOW_TEXT | NodeFilter.SHOW_CDATA_SECTION);
    while (walker.nextNode()) {
      const node = walker.currentNode, length = node.data.length;
      if (length) textNodes.push({ node, start: total, length, blank: !/\S/.test(node.data) });
      total += length;
    }
    return textNodes;
  }

  const fullText = () => nodes().map(entry => entry.node.data).join('');

  /// The node holding an offset, as an index into `nodes()`.
  function nodeIndex(offset) {
    const list = nodes();
    let low = 0, high = list.length - 1;
    while (low < high) {
      const middle = (low + high + 1) >> 1;
      if (list[middle].start <= offset) low = middle; else high = middle - 1;
    }
    return low;
  }

  function offsetOf(container, offset) {
    const range = document.createRange();
    range.selectNodeContents(body());
    try { range.setEnd(container, offset); } catch (error) { return 0; }
    return range.toString().length;
  }

  const visible = rect => rect.width > 0 || rect.height > 0;

  /// Where the character at an offset is drawn, or the next one that is drawn at all (spaces between
  /// paragraphs aren't).
  function rectAt(offset) {
    const list = nodes();
    if (!list.length) return null;
    const range = document.createRange();
    let tries = 0;
    for (let index = nodeIndex(offset); index < list.length; index++) {
      const entry = list[index];
      if (entry.blank) continue;
      for (let i = Math.max(0, offset - entry.start); i < entry.length; i++) {
        if (++tries > 4000) return null;
        range.setStart(entry.node, i);
        range.setEnd(entry.node, i + 1);
        const rect = Array.from(range.getClientRects()).find(visible);
        if (rect) return rect;
      }
    }
    return null;
  }

  /// Finds a passage near where it is expected. The text is what identifies it: if the book's file has been
  /// replaced or the offsets are out, it is still found.
  function locate(text, start, end) {
    const flat = value => value.replace(/\s+/g, ' ').trim();
    const wanted = flat(text || ''), whole = fullText();
    if (!wanted) return end > start ? { start, end } : null;
    if (end > start && flat(whole.slice(start, end)) === wanted) return { start, end };
    const pattern = wanted.split(' ').map(word => word.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('\\s+');
    const search = new RegExp(pattern, 'gi');
    let best = null, match;
    while ((match = search.exec(whole))) {
      if (!best || Math.abs(match.index - start) < Math.abs(best.start - start)) {
        best = { start: match.index, end: match.index + match[0].length };
      }
      if (match.index > start) break;
      search.lastIndex = match.index + 1;
    }
    return best;
  }

  // MARK: Style

  function styleElement(id) {
    let element = document.getElementById(id);
    if (!element) {
      element = document.createElementNS(XHTML, 'style');
      element.id = id;
      (document.head || root()).appendChild(element);
    }
    return element;
  }

  /// Marks the ordinary text, so that changing its alignment leaves centred and right-aligned lines alone.
  function markBodyText() {
    for (const element of body().querySelectorAll('p, li, dd, blockquote')) {
      const align = getComputedStyle(element).textAlign;
      if (/^(start|left|justify|-webkit-auto|auto)$/.test(align)) element.classList.add('ns-text');
    }
  }

  function highlightRules(s) {
    const colors = Object.entries(s.highlightColors).map(([name, value]) =>
      `body .ns-hl[data-ns-color="${name}"] { background-color: ${value} !important; }`);
    return `body .ns-hl, body .ns-hit { border-radius: 2px; -webkit-box-decoration-break: clone;
        box-decoration-break: clone; }
      body .ns-hl { cursor: pointer; } ${colors.join('\n')}
      body .ns-hit { background-color: ${s.hit} !important; }
      body .ns-noted { text-decoration: underline dotted !important; text-underline-offset: 3px; }`;
  }

  /// The page size a fixed-layout chapter declares, in its viewport.
  function fixedSize() {
    const content = declaredViewport;
    const w = /width\s*=\s*([\d.]+)/.exec(content), h = /height\s*=\s*([\d.]+)/.exec(content);
    return w && h ? { width: Number(w[1]), height: Number(h[1]) } : null;
  }

  function css() {
    const s = settings, rules = [];
    if (fixed) {
      return `html { overflow: hidden !important; margin: 0 !important; width: 100vw !important; height: 100vh !important;
          background: ${s.background} !important; }
        html body { opacity: 1 !important; position: absolute !important; left: 0 !important; top: 0 !important;
          margin: 0 !important; width: ${fixed.width}px !important; height: ${fixed.height}px !important;
          overflow: hidden !important; transform-origin: 0 0 !important; }
        ${highlightRules(s)}`;
    }
    const inner = height - TOP - BOTTOM;
    const zoom = s.zoom || 1;
    const spread = s.paged && !isImagePage && (s.columns === 2 || (s.columns === 0 && width * zoom >= 1080));
    const columns = spread ? 2 : 1;
    const perColumn = width / columns;
    // Margins that suit a window take too much of a phone.
    const narrow = touch ? Math.min(1, width * zoom / 700) : 1;
    const margin = isImagePage ? 0 : Math.max(s.minimumMargin * narrow / zoom, (perColumn - s.lineLength) / 2);
    // Asked for by width, as WebKit doesn't split a box into columns when told to make just one. The browser
    // widens the columns to fill the page, so a hair less than the exact width gives the right number of them.
    const columnWidth = Math.max(40, perColumn - margin * 2 - 1);
    const top = isImagePage ? 0 : TOP, bottom = isImagePage ? 0 : BOTTOM;

    rules.push(`html { margin: 0 !important; padding: 0 !important;
      border: 0 !important; width: 100vw !important; max-width: none !important; min-width: 0 !important;
      background: ${s.background} !important; writing-mode: horizontal-tb !important;
      -webkit-text-size-adjust: none; }`);
    if (s.paged) {
      rules.push(`html { overflow: hidden !important; height: 100vh !important; }
        body { box-sizing: border-box !important; position: static !important; float: none !important;
          display: block !important; width: ${width}px !important; max-width: none !important; min-width: 0 !important;
          height: ${height}px !important; min-height: 0 !important; max-height: none !important;
          margin: 0 !important; border: 0 !important; padding: ${top}px ${margin}px ${bottom}px !important;
          overflow: visible !important; column-count: auto !important; column-width: ${columnWidth}px !important;
          column-gap: ${margin * 2}px !important; column-fill: auto !important; column-rule: none !important;
          writing-mode: horizontal-tb !important; }
        img, svg, video { max-width: 100% !important; max-height: ${inner}px !important; object-fit: contain;
          break-inside: avoid; }`);
    } else {
      rules.push(`html { overflow-x: hidden !important; overflow-y: auto !important; height: auto !important; }
        body { box-sizing: border-box !important; width: auto !important; max-width: none !important;
          height: auto !important; min-height: 100vh !important; margin: 0 !important; border: 0 !important;
          padding: ${top}px ${margin}px ${bottom * 3}px !important; writing-mode: horizontal-tb !important; }
        img, svg, video { max-width: 100% !important; object-fit: contain; }`);
    }
    rules.push(`html body { opacity: 1 !important; }
      body { overflow-wrap: break-word; background: transparent !important; }
      h1, h2, h3, h4, h5, h6 { break-after: avoid; break-inside: avoid; }
      p { orphans: 2; widows: 2; }
      pre { white-space: pre-wrap !important; } table { max-width: 100% !important; }`);
    if (isImagePage) {
      rules.push(`body img { display: block !important; margin: 0 auto !important;
        ${s.paged ? `width: 100% !important; height: ${height}px !important; max-height: ${height}px !important;`
                  : 'width: auto !important; height: auto !important;'} }`);
    }

    const text = 'body, body p, body li, body dd, body blockquote, body div';
    if (s.fontFaces) rules.push(s.fontFaces);
    if (s.fontFamily) {
      rules.push(`body, body *:not(pre):not(code):not(kbd):not(samp):not(pre *):not(code *):not(svg *):not(math *)
        { font-family: ${s.fontFamily} !important; }`);
    }
    if (s.lineHeight) rules.push(`${text} { line-height: ${s.lineHeight} !important; }`);
    if (s.align) rules.push(`body .ns-text { text-align: ${s.align} !important; }`);
    if (s.hyphenate !== null && s.hyphenate !== undefined) {
      const value = s.hyphenate ? 'auto' : 'manual';
      rules.push(`body, body * { -webkit-hyphens: ${value} !important; hyphens: ${value} !important; }`);
    }
    if (s.recolor) {
      rules.push(`body, body *:not(svg):not(svg *) { color: ${s.foreground} !important;
          background-color: transparent !important; border-color: currentColor !important; text-shadow: none !important; }
        body a[href], body a[href] * { color: ${s.link} !important; }`);
    }
    rules.push(highlightRules(s));
    return rules.join('\n');
  }

  // MARK: Layout

  /// Where something is in the unscrolled chapter: which page, whatever page is showing now.
  function pageOf(rect) {
    if (!settings.paged || fixed) return 0;
    const box = body().getBoundingClientRect();
    const along = rightToLeft ? box.right - rect.right : rect.left - box.left;
    return clamp(Math.floor((along + 1) / width), 0, pages - 1);
  }

  function layout() {
    if (!settings) return;
    width = root().getBoundingClientRect().width || window.innerWidth;
    height = window.innerHeight;
    if (!width || !height) return;
    styleElement('ns-style').textContent = css();
    // Measured again now that the chapter's own rules for the page are out of the way.
    const measured = root().getBoundingClientRect().width;
    if (Math.abs(measured - width) > 0.01) {
      width = measured;
      styleElement('ns-style').textContent = css();
    }
    rightToLeft = getComputedStyle(body()).direction === 'rtl';
    pages = settings.paged && !isImagePage && !fixed ? Math.max(1, Math.ceil((body().scrollWidth - 2) / width)) : 1;
    show(target, false);
    report();
  }

  function setPage(value, animated) {
    page = clamp(value, 0, pages - 1);
    const style = body().style;
    if (fixed) {
      const scale = Math.min(width / fixed.width, height / fixed.height);
      const x = (width - fixed.width * scale) / 2, y = (height - fixed.height * scale) / 2;
      style.setProperty('transform', `translate(${x}px, ${y}px) scale(${scale})`, 'important');
      return;
    }
    const still = !animated || !settings.animate || window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    style.setProperty('transition', still ? 'none' : 'transform 0.22s ease-out', 'important');
    style.setProperty('transform', settings.paged ? `translateX(${(rightToLeft ? 1 : -1) * page * width}px)` : 'none', 'important');
  }

  function elementFor(id) {
    if (!id) return null;
    return document.getElementById(id) || Array.from(document.getElementsByName(id))[0] || null;
  }

  function rectOfElement(element) {
    const own = Array.from(element.getClientRects()).find(visible);
    if (own) return own;
    // An empty anchor: whatever comes right after it.
    const range = document.createRange();
    range.selectNodeContents(body());
    range.setEndBefore(element);
    return rectAt(range.toString().length) || element.getBoundingClientRect();
  }

  function rectOf(place) {
    nodes();
    switch (place.kind) {
      case 'offset': return rectAt(place.value);
      case 'fraction': return rectAt(Math.floor(total * place.value));
      case 'fragment': {
        const element = elementFor(place.value);
        return element ? rectOfElement(element) : null;
      }
      case 'text': {
        const found = locate(place.text, place.start, place.end);
        return rectAt(found ? found.start : place.start);
      }
    }
    return null;
  }

  function show(place, animated) {
    if (place.kind === 'end') {
      if (settings.paged) setPage(pages - 1, animated);
      else { setPage(0, false); window.scrollTo(0, root().scrollHeight); }
      return;
    }
    const rect = place.kind === 'start' ? null : rectOf(place);
    if (settings.paged) {
      setPage(rect ? pageOf(rect) : 0, animated);
    } else {
      setPage(0, false);
      window.scrollTo(0, rect ? rect.top + window.scrollY - TOP : 0);
    }
  }

  // MARK: Reporting

  /// The offset of the first character on a page (or below the top of the window when scrolling).
  function firstOffset(on) {
    const list = nodes().filter(entry => !entry.blank);
    if (!list.length) return 0;
    const range = document.createRange();
    const reaches = rect => settings.paged ? pageOf(rect) >= on : rect.bottom > on;
    const lastRect = entry => {
      range.selectNodeContents(entry.node);
      const rects = Array.from(range.getClientRects()).filter(visible);
      return rects[rects.length - 1];
    };
    // Text that isn't drawn has no place of its own, so the search steps over it.
    let low = 0, high = list.length;
    while (low < high) {
      const middle = (low + high) >> 1;
      let probe = middle, rect = lastRect(list[probe]);
      while (!rect && probe + 1 < high) rect = lastRect(list[++probe]);
      if (!rect || reaches(rect)) high = middle; else low = probe + 1;
    }
    if (low >= list.length) return total;
    const entry = list[low];
    let first = 0, last = entry.length - 1;
    const charReaches = i => {
      for (let j = i; j < entry.length; j++) {
        range.setStart(entry.node, j);
        range.setEnd(entry.node, j + 1);
        const rect = Array.from(range.getClientRects()).find(visible);
        if (rect) return reaches(rect);
      }
      return true;
    };
    while (first < last) {
      const middle = (first + last) >> 1;
      if (charReaches(middle)) last = middle; else first = middle + 1;
    }
    return entry.start + first;
  }

  function atEnd() {
    if (settings.paged || fixed) return page >= pages - 1;
    return window.scrollY + window.innerHeight >= root().scrollHeight - 4;
  }

  function report(byReader) {
    nodes();
    const start = settings.paged ? firstOffset(page) : firstOffset(TOP / 2);
    const end = settings.paged ? (page + 1 < pages ? firstOffset(page + 1) : total)
                               : firstOffset(window.innerHeight);
    let mark = null;
    for (const id of marks) {
      const element = elementFor(id);
      if (!element) continue;
      const rect = rectOfElement(element);
      if (settings.paged ? pageOf(rect) <= page : rect.top < window.innerHeight / 2) mark = id;
    }
    let shownPage = page, shownPages = pages;
    if (!settings.paged) {
      shownPages = Math.max(1, Math.ceil(root().scrollHeight / window.innerHeight));
      shownPage = atEnd() ? shownPages - 1 : Math.floor(window.scrollY / window.innerHeight);
    }
    post({ type: 'moved', page: shownPage, pages: shownPages, offset: start, end: Math.max(end, start), total,
           atEnd: atEnd(), mark, byReader: !!byReader });
    return start;
  }

  /// After the reader has moved: this is now the place to keep when the window or the font changes.
  function moved() {
    clearHit();
    target = { kind: 'offset', value: report(true) };
    if (page === 0 && settings.paged) target = { kind: 'start' };
    if (!total && settings.paged && page === pages - 1 && page > 0) target = { kind: 'end' };
  }

  // MARK: Moving

  function turn(direction) {
    if (!settings) return;
    post({ type: 'selection', selection: null });
    if (settings.paged) {
      const next = page + direction;
      if (next < 0 || next >= pages) { post({ type: 'edge', direction }); return; }
      setPage(next, true);
      moved();
      return;
    }
    if (direction > 0 ? atEnd() : window.scrollY <= 1) { post({ type: 'edge', direction }); return; }
    window.scrollBy({ top: direction * (window.innerHeight - TOP * 1.5), behavior: settings.animate ? 'smooth' : 'auto' });
  }

  // MARK: Highlights

  function unwrap(selector) {
    for (const span of document.querySelectorAll(selector)) {
      const parent = span.parentNode;
      while (span.firstChild) parent.insertBefore(span.firstChild, span);
      span.remove();
      parent.normalize();
    }
    textNodes = null;
  }

  function wrap(start, end, make) {
    const list = nodes(), pieces = [];
    for (let index = nodeIndex(start); index < list.length && list[index].start < end; index++) {
      const entry = list[index];
      if (entry.blank) continue;
      const from = Math.max(0, start - entry.start), to = Math.min(entry.length, end - entry.start);
      if (to > from) pieces.push({ node: entry.node, from, to });
    }
    for (const piece of pieces.reverse()) {
      let node = piece.node;
      if (piece.to < node.data.length) node.splitText(piece.to);
      if (piece.from > 0) node = node.splitText(piece.from);
      const span = make();
      node.parentNode.insertBefore(span, node);
      span.appendChild(node);
    }
    textNodes = null;
  }

  function span(className) {
    const element = document.createElementNS(XHTML, 'span');
    element.className = className;
    return element;
  }

  function drawHighlights() {
    unwrap('.ns-hl');
    for (const highlight of highlights) {
      const found = locate(highlight.text, highlight.start, highlight.end);
      if (!found) continue;
      wrap(found.start, found.end, () => {
        const element = span(highlight.noted ? 'ns-hl ns-noted' : 'ns-hl');
        element.dataset.nsId = highlight.id;
        element.dataset.nsColor = highlight.color;
        return element;
      });
    }
  }

  function clearHit() { if (document.querySelector('.ns-hit')) unwrap('.ns-hit'); }

  // MARK: Selection

  const plainRect = rect => ({ x: rect.left, y: rect.top, width: rect.width, height: rect.height });

  /// The part of a range that is on screen, to place the highlight bar beside.
  function screenRect(rects) {
    const shown = Array.from(rects).filter(rect => visible(rect) && rect.right > 0 && rect.left < width
      && rect.bottom > 0 && rect.top < window.innerHeight);
    if (!shown.length) return null;
    const left = Math.min(...shown.map(r => r.left)), right = Math.max(...shown.map(r => r.right));
    const top = Math.min(...shown.map(r => r.top)), bottom = Math.max(...shown.map(r => r.bottom));
    return { x: left, y: top, width: right - left, height: bottom - top };
  }

  function reportSelection() {
    const selection = window.getSelection();
    if (!settings || !selection.rangeCount || selection.isCollapsed) { post({ type: 'selection', selection: null }); return; }
    const range = selection.getRangeAt(0), raw = range.toString();
    if (!/\S/.test(raw) || !body().contains(range.commonAncestorContainer)) { post({ type: 'selection', selection: null }); return; }
    let start = offsetOf(range.startContainer, range.startOffset);
    start += raw.length - raw.trimStart().length;
    const text = raw.trim();
    const rect = screenRect(range.getClientRects());
    if (rect) post({ type: 'selection', selection: { start, end: start + text.length, text: text.replace(/\s+/g, ' '), rect } });
  }

  // MARK: Events

  /// Swiping sideways turns the page. When scrolling, pulling past the end or the start goes to the next chapter
  /// or the one before.
  function listenForSwipes() {
    let from = null;
    document.addEventListener('touchstart', event => {
      const point = event.touches[0];
      // More than one finger, or words being selected, is something else.
      from = event.touches.length === 1 && window.getSelection().isCollapsed
        ? { x: point.clientX, y: point.clientY, time: Date.now(), top: window.scrollY <= 1, bottom: atEnd() } : null;
    }, { passive: true });
    document.addEventListener('touchend', event => {
      if (!from || !settings || !window.getSelection().isCollapsed) return;
      const point = event.changedTouches[0], x = point.clientX - from.x, y = point.clientY - from.y;
      if (settings.paged) {
        if (Math.abs(x) > 30 && Math.abs(x) > Math.abs(y) * 1.5 && Date.now() - from.time < 900) {
          turn((x < 0 ? 1 : -1) * (settings.rightToLeft ? -1 : 1));
        }
      } else if (Math.abs(y) > 90 && Math.abs(y) > Math.abs(x) * 1.5) {
        if (y < 0 && from.bottom) post({ type: 'edge', direction: 1 });
        else if (y > 0 && from.top) post({ type: 'edge', direction: -1 });
      }
      from = null;
    });
    // The handles at the ends of a selection are the system's, so moving them sends no touches here.
    let changed = null;
    document.addEventListener('selectionchange', () => { clearTimeout(changed); changed = setTimeout(reportSelection, 250); });
  }

  function listen() {
    document.addEventListener('mouseup', () => setTimeout(reportSelection, 0));
    document.addEventListener('touchend', () => setTimeout(reportSelection, 50));
    document.addEventListener('keyup', event => { if (event.shiftKey || event.key === 'Shift') reportSelection(); });

    document.addEventListener('click', event => {
      const element = event.target.nodeType === 1 ? event.target : event.target.parentElement;
      const link = element && element.closest('a');
      const href = link && (link.getAttribute('href') || link.getAttributeNS('http://www.w3.org/1999/xlink', 'href'));
      if (href) {
        event.preventDefault();
        try { post({ type: 'link', href: new URL(href, document.baseURI).href }); } catch (error) { /* not a link */ }
        return;
      }
      if (event.button !== 0 || !window.getSelection().isCollapsed) return;
      const highlight = element && element.closest('.ns-hl');
      if (highlight) {
        const parts = document.querySelectorAll(`.ns-hl[data-ns-id="${CSS.escape(highlight.dataset.nsId)}"]`);
        const rects = Array.from(parts).flatMap(part => Array.from(part.getClientRects()));
        post({ type: 'highlight', id: highlight.dataset.nsId, rect: screenRect(rects) || plainRect(highlight.getBoundingClientRect()) });
        return;
      }
      const edge = Math.min(width * (touch ? 0.2 : 0.14), 160);
      const side = !settings || !settings.paged ? 0 : event.clientX < edge ? -1 : event.clientX > width - edge ? 1 : 0;
      post({ type: 'tap', edge: side !== 0 });
      if (side && event.detail <= 1) turn(settings.rightToLeft ? -side : side);
    });
    if (touch) listenForSwipes();

    document.addEventListener('keydown', event => {
      if (!settings || event.metaKey || event.ctrlKey || event.altKey) return;
      const forward = settings.rightToLeft ? -1 : 1;
      let direction = 0;
      switch (event.key) {
        case 'ArrowRight': direction = event.shiftKey ? 0 : forward; break;
        case 'ArrowLeft': direction = event.shiftKey ? 0 : -forward; break;
        case 'PageDown': direction = 1; break;
        case 'PageUp': direction = -1; break;
        case ' ': direction = event.shiftKey ? -1 : 1; break;
        case 'ArrowDown': direction = settings.paged && !event.shiftKey ? 1 : 0; break;
        case 'ArrowUp': direction = settings.paged && !event.shiftKey ? -1 : 0; break;
        case 'Home': event.preventDefault(); show({ kind: 'start' }, true); moved(); return;
        case 'End': event.preventDefault(); show({ kind: 'end' }, true); moved(); return;
        case 'Escape': window.getSelection().removeAllRanges(); post({ type: 'selection', selection: null }); post({ type: 'tap' }); return;
      }
      if (direction) { event.preventDefault(); turn(direction); }
    });

    // One swipe turns one page: after a turn, the rest of the same swipe (and its momentum) is ignored.
    let gathered = 0, turned = false, quiet = null;
    window.addEventListener('wheel', event => {
      if (!settings || event.ctrlKey) return;
      const sideways = Math.abs(event.deltaX) > Math.abs(event.deltaY);
      let delta = sideways ? event.deltaX * (settings.rightToLeft ? -1 : 1) : event.deltaY;
      if (event.deltaMode === 1) delta *= 20;
      if (settings.paged) event.preventDefault();
      clearTimeout(quiet);
      quiet = setTimeout(() => { gathered = 0; turned = false; }, 140);
      if (turned) return;
      if (settings.paged) {
        gathered += delta;
        if (Math.abs(gathered) > 40) { turned = true; turn(gathered > 0 ? 1 : -1); }
      } else if (!sideways && (delta > 0 ? atEnd() : window.scrollY <= 0)) {
        gathered += delta;
        if (Math.abs(gathered) > 260) { turned = true; post({ type: 'edge', direction: gathered > 0 ? 1 : -1 }); }
      }
    }, { passive: false });

    let settling = null;
    window.addEventListener('scroll', () => {
      if (!settings) return;
      // Dragging a selection past the edge can nudge the page sideways; put it back.
      if (settings.paged) { if (window.scrollX || window.scrollY) window.scrollTo(0, 0); return; }
      clearTimeout(settling);
      settling = setTimeout(() => {
        if (Math.abs(window.scrollY - placed) < 2) return;
        placed = window.scrollY;
        moved();
      }, 120);
    });

    let pending = null;
    const again = () => { clearTimeout(pending); pending = setTimeout(relayout, 60); };
    window.addEventListener('resize', again);
    // Pictures and fonts that arrive late move the text.
    document.addEventListener('load', event => { if (event.target.nodeName !== 'STYLE') again(); }, true);
    window.addEventListener('load', again);
    if (document.fonts) document.fonts.addEventListener('loadingdone', again);
  }

  let placed = 0;
  function relayout() { layout(); placed = window.scrollY; }

  // MARK: What the app calls

  window.nightstand = {
    /// Lays the chapter out and goes to a place in it.
    open(options) {
      settings = options.settings;
      highlights = options.highlights || [];
      marks = options.marks || [];
      target = options.target || { kind: 'start' };
      fixed = settings.fixedLayout ? fixedSize() : null;
      isImagePage = body().classList.contains('ns-image');
      markBodyText();
      drawHighlights();
      this.flash(target);
      relayout();
      post({ type: 'opened' });
    },
    setSettings(value) { settings = value; fixed = value.fixedLayout ? fixedSize() : null; relayout(); },
    setHighlights(list) { highlights = list; drawHighlights(); relayout(); },
    goTo(place) {
      clearHit();
      target = place;
      this.flash(place);
      show(place, false);
      placed = window.scrollY;
      report(true);
    },
    /// Marks a search result until the reader moves on.
    flash(place) {
      if (place.kind !== 'text' || !place.flash) return;
      const found = locate(place.text, place.start, place.end);
      if (found) wrap(found.start, found.end, () => span('ns-hit'));
    },
    turn,
    clearSelection() { window.getSelection().removeAllRanges(); post({ type: 'selection', selection: null }); },
  };

  function ready() {
    if (!document.body) { post({ type: 'unreadable' }); return; }
    let viewport = document.querySelector('meta[name="viewport"]');
    declaredViewport = (viewport && viewport.getAttribute('content')) || '';
    if (touch) {
      // Without this a phone lays pages out for a desktop screen and shrinks them.
      if (!viewport) {
        viewport = document.createElementNS(XHTML, 'meta');
        viewport.setAttribute('name', 'viewport');
        (document.head || root()).appendChild(viewport);
      }
      viewport.setAttribute('content', 'width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=1, user-scalable=no');
    }
    listen();
    post({ type: 'ready' });
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', ready); else ready();
})();
"""#
}
