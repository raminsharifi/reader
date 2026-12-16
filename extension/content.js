(() => {
  if (window.__phononReaderLoaded) {
    return;
  }
  window.__phononReaderLoaded = true;

  const SKIP_TAGS = new Set([
    "SCRIPT",
    "STYLE",
    "NOSCRIPT",
    "TEMPLATE",
    "IFRAME",
    "SVG",
    "CANVAS",
    "AUDIO",
    "VIDEO",
    "HEAD",
    "META",
    "LINK",
    "OBJECT",
    "EMBED"
  ]);

  let pickerActive = false;
  let pickerMode = "from-here";
  let hoveredElement = null;
  let highlightBox = null;
  let floatingBadge = null;

  function isElementVisible(el) {
    if (!el || el.nodeType !== Node.ELEMENT_NODE) {
      return false;
    }
    if (SKIP_TAGS.has(el.tagName)) {
      return false;
    }
    const style = window.getComputedStyle(el);
    if (
      style.display === "none" ||
      style.visibility === "hidden" ||
      Number.parseFloat(style.opacity) === 0
    ) {
      return false;
    }
    const rect = el.getBoundingClientRect();
    return rect.width > 1 && rect.height > 1;
  }

  function isPickerUiElement(el) {
    if (!el || el.nodeType !== Node.ELEMENT_NODE) {
      return false;
    }
    return Boolean(el.closest("#br-picker-highlight, #br-picker-badge"));
  }

  function resolveReadableTarget(rawTarget) {
    if (!rawTarget || rawTarget.nodeType !== Node.ELEMENT_NODE) {
      return null;
    }
    if (isPickerUiElement(rawTarget)) {
      return null;
    }
    if (rawTarget === document.documentElement || rawTarget === document.body) {
      return null;
    }

    const inlineTags = new Set([
      "SPAN",
      "A",
      "STRONG",
      "B",
      "EM",
      "I",
      "U",
      "SMALL",
      "MARK",
      "CODE",
      "SUP",
      "SUB",
      "ABBR",
      "TIME",
      "LABEL"
    ]);

    let candidate = rawTarget;
    while (
      candidate &&
      candidate !== document.body &&
      inlineTags.has(candidate.tagName) &&
      candidate.parentElement &&
      candidate.parentElement !== document.body
    ) {
      candidate = candidate.parentElement;
    }

    return candidate;
  }

  function ensurePickerOverlay() {
    if (!highlightBox) {
      highlightBox = document.createElement("div");
      highlightBox.id = "br-picker-highlight";
      document.documentElement.appendChild(highlightBox);
    }
    if (!floatingBadge) {
      floatingBadge = document.createElement("div");
      floatingBadge.id = "br-picker-badge";
      const dot = document.createElement("span");
      dot.className = "br-badge-dot";
      const label = document.createElement("span");
      label.className = "br-badge-label";
      floatingBadge.appendChild(dot);
      floatingBadge.appendChild(label);
      document.documentElement.appendChild(floatingBadge);
    }
    const labelEl = floatingBadge.querySelector(".br-badge-label");
    if (labelEl) {
      labelEl.textContent =
        pickerMode === "block-only"
          ? "Click to read this block \u2022 Esc to cancel"
          : "Click to read from here \u2022 Esc to cancel";
    }
  }

  function updateOverlayForElement(el) {
    if (!highlightBox || !floatingBadge) {
      return;
    }
    if (!el || !isElementVisible(el)) {
      highlightBox.classList.remove("br-visible");
      floatingBadge.classList.remove("br-visible");
      return;
    }

    const rect = el.getBoundingClientRect();
    highlightBox.style.top = `${Math.max(0, rect.top)}px`;
    highlightBox.style.left = `${Math.max(0, rect.left)}px`;
    highlightBox.style.width = `${Math.max(4, rect.width)}px`;
    highlightBox.style.height = `${Math.max(4, rect.height)}px`;
    highlightBox.classList.add("br-visible");

    floatingBadge.classList.add("br-visible");
    const badgeRect = floatingBadge.getBoundingClientRect();
    const margin = 10;
    let badgeTop = rect.top - badgeRect.height - margin;
    if (badgeTop < margin) {
      badgeTop = Math.min(window.innerHeight - badgeRect.height - margin, rect.bottom + margin);
    }
    let badgeLeft = rect.left;
    if (badgeLeft + badgeRect.width + margin > window.innerWidth) {
      badgeLeft = window.innerWidth - badgeRect.width - margin;
    }
    badgeLeft = Math.max(margin, badgeLeft);

    floatingBadge.style.top = `${Math.max(margin, badgeTop)}px`;
    floatingBadge.style.left = `${badgeLeft}px`;
  }

  function removePickerOverlay() {
    if (highlightBox && highlightBox.parentNode) {
      highlightBox.parentNode.removeChild(highlightBox);
    }
    if (floatingBadge && floatingBadge.parentNode) {
      floatingBadge.parentNode.removeChild(floatingBadge);
    }
    highlightBox = null;
    floatingBadge = null;
  }

  function handleMouseMove(event) {
    if (!pickerActive) {
      return;
    }
    const target = resolveReadableTarget(event.target);
    if (target !== hoveredElement) {
      hoveredElement = target;
      updateOverlayForElement(hoveredElement);
    }
  }

  function handleScrollOrResize() {
    if (pickerActive && hoveredElement) {
      updateOverlayForElement(hoveredElement);
    }
  }

  function startPicker(mode) {
    pickerMode = mode === "block-only" ? "block-only" : "from-here";
    if (!pickerActive) {
      pickerActive = true;
      document.documentElement.classList.add("br-picker-active");
      document.addEventListener("mousemove", handleMouseMove, true);
      document.addEventListener("click", handlePickerClick, true);
      document.addEventListener("keydown", handleKeyDown, true);
      document.addEventListener("contextmenu", handleContextMenu, true);
      window.addEventListener("scroll", handleScrollOrResize, true);
      window.addEventListener("resize", handleScrollOrResize, true);
    }
    ensurePickerOverlay();
  }

  function stopPicker() {
    if (!pickerActive) {
      return;
    }
    pickerActive = false;
    hoveredElement = null;
    document.documentElement.classList.remove("br-picker-active");
    document.removeEventListener("mousemove", handleMouseMove, true);
    document.removeEventListener("click", handlePickerClick, true);
    document.removeEventListener("keydown", handleKeyDown, true);
    document.removeEventListener("contextmenu", handleContextMenu, true);
    window.removeEventListener("scroll", handleScrollOrResize, true);
    window.removeEventListener("resize", handleScrollOrResize, true);
    removePickerOverlay();
  }

  const ignore = [
    "script", "style", "noscript", "template", "svg", "canvas", "audio", "video", "iframe",
    "button", "input", "textarea", "select", "dialog", "[hidden]", "[inert]", "[aria-hidden=true]",
    "[role=button]", "[role=menu]", "[role=toolbar]", "[contenteditable]:not([contenteditable=false])",
    "#br-picker-badge", "#br-picker-highlight"
  ].join(",");
  const chromeSelector = "nav,aside,footer,menu,[role=navigation],[role=banner],[role=complementary],[role=contentinfo],body > header";
  const highlightName = "phonon-current-sentence";
  let ranges = [];
  let owner;
  let includeImages = false;

  function articleRoot() {
    const main = [...document.querySelectorAll("main,[role=main]")].find(isElementVisible);
    const candidates = [...(main || document).querySelectorAll("article,[role=article]")]
      .filter(el => !el.closest(ignore + "," + chromeSelector) && isElementVisible(el));
    // A feed of sibling articles should be read as a list.
    return candidates.length === 1 && candidates[0].innerText.trim().length >= 80
      ? candidates[0] : main || document.body;
  }

  // Collect visible text once, preserving block order and original UTF-16 positions,
  // including sentences split across links, inline styling or repeated paragraphs.
  function extract({selection, start, blockOnly} = {}) {
    const root = selection ? document.body : start
      ? (blockOnly ? start : start.closest("article,main,[role=main]") || document.body)
      : articleRoot();
    const lang = document.documentElement.lang || "en";
    const sentences = [];
    ranges = [];
    let reached = !start;
    let raw = "";
    let pieces = [];
    function flush() {
      let i = 0;
      for (const item of phononSentences(raw, lang)) {
        while (pieces[i].end <= item.start) i++;
        const first = pieces[i];
        while (pieces[i].end < item.end) i++;
        const last = pieces[i];
        const range = document.createRange();
        range.setStart(first.node, item.start - first.base);
        range.setEnd(last.node, item.end - last.base);
        ranges.push(range);
        sentences.push(item.text);
      }
      raw = "";
      pieces = [];
    }
    function visit(node) {
      if (selection && !selection.intersectsNode(node)) return;
      if (node.nodeType === Node.TEXT_NODE) {
        if (!reached || !node.length) return;
        const begin = node === selection?.startContainer ? selection.startOffset : 0;
        const end = node === selection?.endContainer ? selection.endOffset : node.length;
        if (begin >= end) return;
        const base = raw.length - begin;
        raw += node.data.slice(begin, end);
        pieces.push({node, base, end: raw.length});
        return;
      }
      if (node.nodeType !== Node.ELEMENT_NODE || node.matches(ignore)) return;
      if (!selection && node.matches(chromeSelector) && !(start && node.contains(start))) return;
      const style = getComputedStyle(node);
      if (style.display === "none" || style.visibility === "hidden" || style.opacity === "0" ||
          style.contentVisibility === "hidden") return;
      if (node === start) reached = true;
      if (node.tagName === "BR") return flush();
      if (node.tagName === "IMG") {
        if (reached && includeImages && node.alt.trim() && isElementVisible(node)) {
          flush();
          for (const item of phononSentences(node.alt, lang)) {
            const range = document.createRange();
            range.selectNode(node);
            ranges.push(range);
            sentences.push(item.text);
          }
        }
        return;
      }
      const block = !["inline", "contents", "inline-block", "inline-flex", "inline-grid"].includes(style.display);
      if (block) flush();
      for (const child of node.childNodes) visit(child);
      if (block) flush();
    }
    if (root) visit(root);
    flush();
    return {sentences, title: document.title, url: location.href, lang};
  }

  function showSentence(index, follow) {
    CSS.highlights.delete(highlightName);
    const range = ranges[index];
    if (!range || !range.startContainer.isConnected || range.collapsed) return;
    CSS.highlights.set(highlightName, new Highlight(range));
    const rect = range.getBoundingClientRect();
    if (follow && (rect.top < 48 || rect.bottom > innerHeight - 44)) {
      const element = range.startContainer.parentElement;
      const behavior = matchMedia("(prefers-reduced-motion: reduce)").matches ? "instant" : "smooth";
      element?.scrollIntoView({block: "center", behavior});
      if (element?.getBoundingClientRect().height > innerHeight) {
        window.scrollBy({top: rect.top - innerHeight / 3, behavior});
      }
    }
  }

  function handlePickerClick(event) {
    event.preventDefault();
    event.stopImmediatePropagation();
    const start = resolveReadableTarget(event.target) || hoveredElement;
    stopPicker();
    if (!start) return owner.postMessage({cancelled: true});
    sendReading({start, blockOnly: pickerMode === "block-only"});
  }

  function handleKeyDown(event) {
    if (event.key === "Escape") handleContextMenu(event);
  }

  function handleContextMenu(event) {
    event.preventDefault();
    stopPicker();
    owner.postMessage({cancelled: true});
  }

  function sendReading(options) {
    try {
      owner.postMessage(extract(options));
    } catch (error) {
      owner.postMessage({error: error.message});
    }
  }

  function release() {
    stopPicker();
    CSS.highlights.delete(highlightName);
    ranges = [];
    owner = null;
  }

  chrome.runtime.onConnect.addListener(port => {
    if (port.name !== "phonon-reading") return;
    if (owner) {
      owner.disconnect();
      release();
    }
    owner = port;
    port.onDisconnect.addListener(() => { if (port === owner) release(); });
    port.onMessage.addListener(message => {
      if (port !== owner) return;
      if (message.type === "highlight") return showSentence(message.index, message.follow);
      if (message.url !== location.href) return port.postMessage({error: "The page changed. Read the tab again."});
      includeImages = message.includeImages;
      if (message.type === "pick") return startPicker(message.mode);
      if (message.type === "selection") {
        const sel = window.getSelection();
        if (!sel?.rangeCount || sel.isCollapsed) {
          return port.postMessage({error: "Select text on the page first."});
        }
        return sendReading({selection: sel.getRangeAt(0)});
      }
      if (message.type === "tab") sendReading();
    });
  });
  chrome.runtime.onMessage.addListener((message, sender, reply) => {
    if (message.type === "PHONON_PING") reply(true);
  });
})();
