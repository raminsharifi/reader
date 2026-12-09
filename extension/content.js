(() => {
  if (window.__browserReaderContentLoaded) {
    return;
  }
  window.__browserReaderContentLoaded = true;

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

  const NOISE_TAGS = new Set(["NAV", "FOOTER", "HEADER", "ASIDE", "MENU", "DIALOG"]);

  const BLOCK_SELECTOR = [
    "p",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "li",
    "blockquote",
    "pre",
    "figcaption",
    "dt",
    "dd",
    "td",
    "th",
    "summary",
    "article",
    "section"
  ].join(",");

  let pickerActive = false;
  let pickerMode = "from-here";
  let hoveredElement = null;
  let highlightBox = null;
  let floatingBadge = null;
  let blockIdCounter = 0;

  function normalizeText(text) {
    return (text || "").replace(/\s+/g, " ").trim();
  }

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

  function getOrAssignBlockId(el) {
    if (!el.dataset.brBlockId) {
      blockIdCounter += 1;
      el.dataset.brBlockId = `br-b-${blockIdCounter}`;
    }
    return el.dataset.brBlockId;
  }

  function findBestContainer(startEl) {
    const preferred = startEl.closest("article, main, [role='main']");
    if (preferred && normalizeText(preferred.innerText).length >= 80) {
      return preferred;
    }
    return document.body || document.documentElement;
  }

  function isInsideNoise(el, startEl) {
    let curr = el;
    while (curr && curr !== document.body) {
      if (NOISE_TAGS.has(curr.tagName)) {
        if (curr.contains(startEl)) {
          return false;
        }
        return true;
      }
      curr = curr.parentElement;
    }
    return false;
  }

  function serializeImage(img) {
    const rect = img.getBoundingClientRect();
    const alt = normalizeText(img.getAttribute("alt") || img.getAttribute("aria-label") || img.title || "");
    const src = img.currentSrc || img.src || "";
    return {
      src,
      alt,
      has_alt: Boolean(alt),
      width: Math.round(rect.width || img.naturalWidth || 0),
      height: Math.round(rect.height || img.naturalHeight || 0),
      rect: {
        top: Math.round(rect.top),
        left: Math.round(rect.left),
        width: Math.round(rect.width),
        height: Math.round(rect.height)
      }
    };
  }

  function collectImagesFromElements(elements, seenSrcs) {
    const images = [];
    for (const el of elements) {
      if (!el || el.nodeType !== Node.ELEMENT_NODE) {
        continue;
      }
      const candidates = el.tagName === "IMG" ? [el] : Array.from(el.querySelectorAll("img"));
      for (const img of candidates) {
        if (!isElementVisible(img)) {
          continue;
        }
        const rect = img.getBoundingClientRect();
        if (rect.width < 24 && rect.height < 24) {
          continue;
        }
        const info = serializeImage(img);
        const key = info.src || `${info.alt}:${info.rect.top}:${info.rect.left}`;
        if (!key || seenSrcs.has(key)) {
          continue;
        }
        seenSrcs.add(key);
        images.push(info);
      }
    }
    return images;
  }

  function isAtOrAfter(node, startEl) {
    if (node === startEl || startEl.contains(node)) {
      return true;
    }
    const pos = startEl.compareDocumentPosition(node);
    return Boolean(pos & Node.DOCUMENT_POSITION_FOLLOWING);
  }

  function extractFromElement(startEl, mode) {
    const blocks = [];
    const seenTexts = new Set();
    const seenImgKeys = new Set();
    const images = [];

    if (mode === "block-only") {
      const text = normalizeText(startEl.innerText || startEl.textContent || "");
      const blockId = getOrAssignBlockId(startEl);
      if (text) {
        blocks.push({ id: blockId, text });
      }
      images.push(...collectImagesFromElements([startEl], seenImgKeys));
      return {
        mode,
        url: window.location.href,
        title: document.title || "",
        text,
        blocks,
        images
      };
    }

    const container = findBestContainer(startEl);
    const allCandidates = Array.from(container.querySelectorAll(BLOCK_SELECTOR));

    const leafBlocks = [];
    const visitedElements = new Set();

    const addCandidate = (el) => {
      if (!el || visitedElements.has(el) || !isElementVisible(el)) {
        return;
      }
      if (isInsideNoise(el, startEl)) {
        return;
      }

      // Avoid container wrappers (article/section/li) that contain nested readable children
      if (el !== startEl && (el.tagName === "ARTICLE" || el.tagName === "SECTION")) {
        const hasChildBlocks = el.querySelector("p, h1, h2, h3, h4, h5, h6, li, blockquote, pre");
        if (hasChildBlocks) {
          return;
        }
      }

      const text = normalizeText(el.innerText || el.textContent || "");
      if (!text || text.length < 2) {
        return;
      }

      // Skip if an already-collected ancestor fully covers this element
      for (const prev of leafBlocks) {
        if (prev.contains(el)) {
          return;
        }
      }

      // If this element contains already-added children, skip wrapper
      if (leafBlocks.some((prev) => el.contains(prev))) {
        return;
      }

      visitedElements.add(el);
      leafBlocks.push(el);
    };

    // Ensure the clicked element itself is represented if it isn't a container of block children
    const startHasBlockChildren =
      startEl.matches("article, section, main, div") &&
      Boolean(startEl.querySelector("p, h1, h2, h3, h4, h5, h6, li, blockquote"));
    if (!startHasBlockChildren) {
      addCandidate(startEl);
    }

    for (const candidate of allCandidates) {
      if (!isAtOrAfter(candidate, startEl)) {
        continue;
      }
      // If startEl contains candidate, include it; if candidate contains startEl, skip wrapper
      if (candidate !== startEl && candidate.contains(startEl)) {
        continue;
      }
      addCandidate(candidate);
    }

    // Fallback if page uses nested <div>s without semantic tags
    if (leafBlocks.length === 0) {
      const startText = normalizeText(startEl.innerText || startEl.textContent || "");
      if (startText) {
        leafBlocks.push(startEl);
      }
    }

    for (const el of leafBlocks) {
      const text = normalizeText(el.innerText || el.textContent || "");
      if (!text || seenTexts.has(text)) {
        continue;
      }
      seenTexts.add(text);
      const id = getOrAssignBlockId(el);
      blocks.push({ id, text });
    }

    // Detect images starting from startEl onward inside container
    const allImgs = Array.from(container.querySelectorAll("img"));
    const imgsInRange = allImgs.filter((img) => {
      if (!isElementVisible(img) || isInsideNoise(img, startEl)) {
        return false;
      }
      return isAtOrAfter(img, startEl);
    });
    images.push(...collectImagesFromElements(imgsInRange, seenImgKeys));

    const combinedText = blocks.map((b) => b.text).join("\n\n");
    return {
      mode,
      url: window.location.href,
      title: document.title || "",
      text: combinedText,
      blocks,
      images
    };
  }

  function extractSelection() {
    const selection = window.getSelection();
    const text = normalizeText(selection ? selection.toString() : "");
    const images = [];
    const seenImgKeys = new Set();

    if (selection && selection.rangeCount > 0 && text) {
      const range = selection.getRangeAt(0);
      const common = range.commonAncestorContainer;
      const rootEl = common.nodeType === Node.ELEMENT_NODE ? common : common.parentElement;
      if (rootEl) {
        const imgs = Array.from(rootEl.querySelectorAll("img"));
        for (const img of imgs) {
          try {
            if (range.intersectsNode(img) && isElementVisible(img)) {
              images.push(...collectImagesFromElements([img], seenImgKeys));
            }
          } catch (_err) {
            // Ignore cross-boundary range errors
          }
        }
      }
    }

    return {
      url: window.location.href,
      title: document.title || "",
      text,
      images
    };
  }

  function clearLiveHighlights() {
    const active = document.querySelectorAll(".br-reading-active");
    for (const el of active) {
      el.classList.remove("br-reading-active");
    }
  }

  function scrollIntoViewIfNeeded(el) {
    const rect = el.getBoundingClientRect();
    const inView = rect.top >= 40 && rect.bottom <= window.innerHeight - 40;
    if (!inView) {
      el.scrollIntoView({ behavior: "smooth", block: "center" });
    }
  }

  function highlightChunk(blockId, chunkText) {
    clearLiveHighlights();

    let target = null;
    if (blockId) {
      target = document.querySelector(`[data-br-block-id="${CSS.escape(blockId)}"]`);
    }

    if (!target && chunkText) {
      const snippet = normalizeText(chunkText).slice(0, 48).toLowerCase();
      if (snippet.length >= 12) {
        const candidates = document.querySelectorAll("p, h1, h2, h3, h4, h5, h6, li, blockquote, figcaption, td, dd");
        for (const el of candidates) {
          if (!isElementVisible(el)) {
            continue;
          }
          const txt = normalizeText(el.innerText || el.textContent || "").toLowerCase();
          if (txt.includes(snippet)) {
            target = el;
            break;
          }
        }
      }
    }

    if (target) {
      target.classList.add("br-reading-active");
      scrollIntoViewIfNeeded(target);
      return true;
    }
    return false;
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

  async function handlePickerClick(event) {
    if (!pickerActive) {
      return;
    }
    event.preventDefault();
    event.stopPropagation();
    event.stopImmediatePropagation();

    const target = resolveReadableTarget(event.target) || hoveredElement;
    const activeMode = pickerMode;
    stopPicker();

    if (!target) {
      try {
        await chrome.runtime.sendMessage({ type: "PICKER_CANCELLED" });
      } catch (_err) {
        // Side panel may have closed
      }
      return;
    }

    const payload = extractFromElement(target, activeMode);
    try {
      await chrome.runtime.sendMessage({ type: "PICKER_RESULT", payload });
    } catch (_err) {
      // Side panel may have closed
    }
  }

  async function handleKeyDown(event) {
    if (!pickerActive) {
      return;
    }
    if (event.key === "Escape") {
      event.preventDefault();
      event.stopPropagation();
      stopPicker();
      try {
        await chrome.runtime.sendMessage({ type: "PICKER_CANCELLED" });
      } catch (_err) {
        // Side panel may have closed
      }
    }
  }

  async function handleContextMenu(event) {
    if (!pickerActive) {
      return;
    }
    event.preventDefault();
    stopPicker();
    try {
      await chrome.runtime.sendMessage({ type: "PICKER_CANCELLED" });
    } catch (_err) {
      // Side panel may have closed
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

  async function handleMessage(message) {
    if (!message || !message.type) {
      return { ok: false, error: "Invalid message" };
    }

    switch (message.type) {
      case "PING":
        return { ok: true, loaded: true };

      case "START_PICKER":
        startPicker(message.mode);
        return { ok: true, mode: pickerMode };

      case "STOP_PICKER":
        stopPicker();
        return { ok: true };

      case "GET_SELECTION": {
        const result = extractSelection();
        return { ok: true, payload: result };
      }

      case "HIGHLIGHT_CHUNK": {
        const highlighted = highlightChunk(message.blockId || null, message.text || "");
        return { ok: true, highlighted };
      }

      case "CLEAR_HIGHLIGHT":
        clearLiveHighlights();
        return { ok: true };

      case "GET_PAGE_INFO": {
        const imgCount = document.querySelectorAll("img").length;
        return {
          ok: true,
          payload: {
            url: window.location.href,
            title: document.title || "",
            imageCount: imgCount
          }
        };
      }

      default:
        return { ok: false, error: `Unknown message type: ${message.type}` };
    }
  }

  chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
    (async () => {
      try {
        const response = await handleMessage(message);
        sendResponse(response);
      } catch (error) {
        sendResponse({
          ok: false,
          error: error instanceof Error ? error.message : String(error)
        });
      }
    })();
    return true;
  });
})();
