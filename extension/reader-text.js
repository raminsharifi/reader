// UTF-16 offsets are shared by Intl.Segmenter and DOM Range.
globalThis.phononSentences = function* (text, lang, limit = 320) {
  let splitter;
  try {
    splitter = new Intl.Segmenter(lang || undefined, {granularity: "sentence"});
  } catch {
    splitter = new Intl.Segmenter(undefined, {granularity: "sentence"});
  }
  for (const {segment, index} of splitter.segment(text)) {
    let start = index + segment.length - segment.trimStart().length;
    const end = index + segment.trimEnd().length;
    while (start < end) {
      let stop = Math.min(start + limit, end);
      if (stop < end) {
        const piece = text.slice(start, stop);
        const boundary = piece.search(/\s+\S*$/u);
        if (boundary > limit / 3) stop = start + boundary;
        else if (/[\ud800-\udbff]/.test(text[stop - 1])) stop--;
      }
      yield {text: text.slice(start, stop).replace(/\s+/gu, " ").trim(), start, end: stop};
      start = stop;
      while (start < end && /\s/u.test(text[start])) start++;
    }
  }
};
