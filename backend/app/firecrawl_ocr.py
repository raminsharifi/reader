"""Firecrawl web scraping + image analysis and local Vision/Tesseract OCR."""

from __future__ import annotations

import asyncio
import base64
import binascii
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import weakref
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

import httpx

from app.config import get_settings
from app.text_chunker import (
    DEFAULT_MAX_CHARS,
    _is_generic_alt,
    chunk_text_for_speech,
    clean_text_for_speech,
)

# Markdown image syntax: ![alt](url) or ![alt](url "title") or ![alt](<url>)
_MD_IMAGE_PATTERN = re.compile(
    r"!\[([^\]]*)\]\((?:<([^>]+)>|([^)\s]+))(?:\s+(?:\"[^\"]*\"|'[^']*'))?\)"
)
_HTML_IMG_PATTERN = re.compile(r"<img\b[^>]*>", re.IGNORECASE)
_HTML_SRC_ATTR = re.compile(r"""\bsrc\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s>]+))""", re.IGNORECASE)
_HTML_ALT_ATTR = re.compile(r"""\balt\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))""", re.IGNORECASE)
_DATA_URI_PREFIX = re.compile(r"^data:image/[a-zA-Z0-9.+-]+;base64,", re.IGNORECASE)
_H1_PATTERN = re.compile(r"^\s*#\s+(.+)$", re.MULTILINE)

_IMAGE_EXTENSIONS = (".png", ".jpg", ".jpeg", ".webp", ".gif", ".svg", ".avif", ".bmp")
_MAX_IMAGE_BYTES = 20 * 1024 * 1024  # 20 MB safety guard

_MACOS_VISION_SWIFT_SCRIPT = r"""
import Foundation
import Vision
import ImageIO

guard CommandLine.arguments.count > 1 else {
    fputs("Missing image path\n", stderr)
    exit(2)
}

let imagePath = CommandLine.arguments[1]
let imageURL = URL(fileURLWithPath: imagePath)

guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
      let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    fputs("Failed to decode image\n", stderr)
    exit(3)
}

func recognize(cpuOnly: Bool) throws -> [String] {
    var lines: [String] = []
    var requestError: Error?

    let request = VNRecognizeTextRequest { req, err in
        if let err = err {
            requestError = err
            return
        }
        guard let observations = req.results as? [VNRecognizedTextObservation] else { return }
        for obs in observations {
            if let candidate = obs.topCandidates(1).first {
                let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    lines.append(trimmed)
                }
            }
        }
    }

    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    if cpuOnly {
        request.usesCPUOnly = true
    }

    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
    try handler.perform([request])
    if let err = requestError {
        throw err
    }
    return lines
}

do {
    let lines: [String]
    do {
        lines = try recognize(cpuOnly: false)
    } catch {
        lines = try recognize(cpuOnly: true)
    }
    let data = try JSONSerialization.data(withJSONObject: lines, options: [])
    if let jsonString = String(data: data, encoding: .utf8) {
        print(jsonString)
    }
} catch {
    fputs("Vision exception: \(error.localizedDescription)\n", stderr)
    exit(5)
}
"""

_VISION_COMPILE_LOCK = threading.Lock()
_VISION_BINARY_PATH: Path | None = None

# Capture original `httpx.AsyncClient` so `patch("app.firecrawl_ocr.httpx.AsyncClient")`
# in unit tests continues to use the patched context manager, while production requests
# share a per-event-loop keep-alive pool.
_ORIG_ASYNC_CLIENT = httpx.AsyncClient
_ASYNC_CLIENTS_BY_LOOP: weakref.WeakKeyDictionary[
    asyncio.AbstractEventLoop, httpx.AsyncClient
] = weakref.WeakKeyDictionary()

_OCR_DETECT_LOCK = threading.Lock()
_OCR_DETECT_CACHE_KEY: tuple[str, str, Any] | None = None
_OCR_DETECT_CACHE_VALUE: list[str] = []


def _get_shared_async_client() -> httpx.AsyncClient:
    """Return a pooled `httpx.AsyncClient` bound to the active asyncio event loop."""
    loop = asyncio.get_running_loop()
    client = _ASYNC_CLIENTS_BY_LOOP.get(loop)
    if client is None or client.is_closed:
        client = _ORIG_ASYNC_CLIENT(
            limits=httpx.Limits(max_keepalive_connections=8, max_connections=16),
        )
        _ASYNC_CLIENTS_BY_LOOP[loop] = client
    return client


class FirecrawlConfigError(ValueError):
    """Raised when no Firecrawl API key is configured or provided."""


class FirecrawlAPIError(RuntimeError):
    """Raised when the Firecrawl API returns an error or cannot be reached."""

    def __init__(self, message: str, *, status_code: int = 502) -> None:
        super().__init__(message)
        self.status_code = status_code


def _classify_alt(alt: str) -> str:
    """Classify image alt text as 'missing', 'generic', or 'descriptive'."""
    stripped = (alt or "").strip()
    if not stripped:
        return "missing"
    if _is_generic_alt(stripped):
        return "generic"
    return "descriptive"


def _is_image_url(url: str) -> bool:
    """Return True if a URL path ends with a common image file extension."""
    try:
        parsed = urlparse(url)
    except ValueError:
        return False
    return parsed.path.lower().endswith(_IMAGE_EXTENSIONS)


def extract_images_from_markdown(
    markdown: str,
    links: list[str] | None = None,
) -> list[dict[str, Any]]:
    """Extract and analyze images referenced in scraped markdown and links."""
    seen_urls: set[str] = set()
    raw_images: list[tuple[str, str]] = []

    if markdown:
        for match in _MD_IMAGE_PATTERN.finditer(markdown):
            alt = (match.group(1) or "").strip()
            url = (match.group(2) or match.group(3) or "").strip()
            if url and url not in seen_urls:
                seen_urls.add(url)
                raw_images.append((url, alt))

        for tag_match in _HTML_IMG_PATTERN.finditer(markdown):
            tag = tag_match.group(0)
            src_m = _HTML_SRC_ATTR.search(tag)
            if not src_m:
                continue
            url = (src_m.group(1) or src_m.group(2) or src_m.group(3) or "").strip()
            if not url or url in seen_urls:
                continue
            alt_m = _HTML_ALT_ATTR.search(tag)
            alt = (
                (alt_m.group(1) or alt_m.group(2) or alt_m.group(3) or "").strip()
                if alt_m
                else ""
            )
            seen_urls.add(url)
            raw_images.append((url, alt))

    if links:
        for link in links:
            if isinstance(link, str):
                cleaned_link = link.strip()
                if cleaned_link and cleaned_link not in seen_urls and _is_image_url(cleaned_link):
                    seen_urls.add(cleaned_link)
                    raw_images.append((cleaned_link, ""))

    analyzed: list[dict[str, Any]] = []
    for idx, (url, alt) in enumerate(raw_images):
        quality = _classify_alt(alt)
        has_alt = quality != "missing"
        needs_ocr = quality in ("missing", "generic")

        if quality == "descriptive":
            description = f"Image {idx + 1}: {alt}"
        elif quality == "generic":
            description = (
                f"Image {idx + 1} has generic alt text ('{alt}'); "
                "visual OCR can inspect it for embedded text."
            )
        else:
            description = (
                f"Image {idx + 1} is missing alt text; "
                "visual OCR can inspect it for embedded text."
            )

        analyzed.append(
            {
                "index": idx,
                "url": url,
                "alt": alt,
                "has_alt": has_alt,
                "alt_quality": quality,
                "needs_ocr": needs_ocr,
                "ocr_text": None,
                "description": description,
            }
        )

    return analyzed


def build_visual_summary(
    images: list[dict[str, Any]],
    *,
    has_screenshot: bool = False,
    screenshot_ocr_text: str | None = None,
) -> str:
    """Build a concise human-readable visual context summary for the page."""
    count = len(images)
    if count == 0:
        if screenshot_ocr_text:
            return (
                "No inline images were detected in the page markdown, "
                "but visual OCR extracted text from the page screenshot."
            )
        if has_screenshot:
            return "No inline images were detected in the page markdown. A page screenshot was captured."
        return "No images were detected on this page."

    descriptive = [img for img in images if img["alt_quality"] == "descriptive"]
    generic = [img for img in images if img["alt_quality"] == "generic"]
    missing = [img for img in images if img["alt_quality"] == "missing"]

    noun = "image" if count == 1 else "images"
    parts = [f"Found {count} {noun} on this page."]

    breakdown: list[str] = []
    if descriptive:
        breakdown.append(f"{len(descriptive)} with descriptive alt text")
    if generic:
        breakdown.append(f"{len(generic)} with generic alt text")
    if missing:
        breakdown.append(f"{len(missing)} missing alt text")
    if breakdown:
        parts.append("Breakdown: " + ", ".join(breakdown) + ".")

    if descriptive:
        highlights = "; ".join(img["alt"] for img in descriptive[:3])
        parts.append(f"Visual highlights: {highlights}.")
    elif missing or generic:
        parts.append("Use OCR Visible Tab to extract text from unlabeled images.")

    if screenshot_ocr_text:
        parts.append("Additional text was extracted from the page screenshot via OCR.")

    return " ".join(parts)


async def analyze_page_with_firecrawl(
    url: str,
    *,
    firecrawl_api_key: str | None = None,
    include_image_descriptions: bool = False,
    max_chunk_chars: int = DEFAULT_MAX_CHARS,
    run_screenshot_ocr: bool = False,
    timeout: float = 45.0,
) -> dict[str, Any]:
    """Scrape a page with Firecrawl /v1/scrape and analyze its text and images."""
    settings = get_settings()
    api_key = (firecrawl_api_key or settings.firecrawl_api_key or "").strip()
    if not api_key:
        raise FirecrawlConfigError(
            "Firecrawl API key is not configured. Set FIRECRAWL_API_KEY in backend/.env "
            "or pass 'firecrawl_api_key' in the request."
        )

    scrape_url = f"{settings.firecrawl_base_url.rstrip('/')}/scrape"
    headers = {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json",
    }
    payload = {
        "url": url,
        "formats": ["markdown", "screenshot", "links"],
    }

    try:
        if httpx.AsyncClient is not _ORIG_ASYNC_CLIENT:
            async with httpx.AsyncClient(timeout=timeout) as client:
                response = await client.post(scrape_url, headers=headers, json=payload)
        else:
            client = _get_shared_async_client()
            response = await client.post(
                scrape_url, headers=headers, json=payload, timeout=timeout
            )
    except httpx.TimeoutException as exc:
        raise FirecrawlAPIError(
            "Firecrawl scrape request timed out.", status_code=504
        ) from exc
    except httpx.HTTPError as exc:
        raise FirecrawlAPIError(
            f"Failed to connect to Firecrawl API: {exc}", status_code=502
        ) from exc

    if response.status_code >= 400:
        detail = _extract_firecrawl_error(response)
        raise FirecrawlAPIError(
            f"Firecrawl API error ({response.status_code}): {detail}",
            status_code=502 if response.status_code >= 500 else response.status_code,
        )

    try:
        body = response.json()
    except ValueError as exc:
        raise FirecrawlAPIError(
            "Firecrawl returned a non-JSON response.", status_code=502
        ) from exc

    if isinstance(body, dict) and body.get("success") is False:
        err_msg = body.get("error") or "Unknown Firecrawl failure"
        raise FirecrawlAPIError(f"Firecrawl scrape failed: {err_msg}", status_code=502)

    data = body.get("data", body) if isinstance(body, dict) else {}
    if not isinstance(data, dict):
        data = {}

    markdown = str(data.get("markdown") or "")
    raw_links = data.get("links")
    links = [str(item) for item in raw_links if isinstance(item, str)] if isinstance(raw_links, list) else []
    metadata = data.get("metadata") if isinstance(data.get("metadata"), dict) else {}
    screenshot = data.get("screenshot") if isinstance(data.get("screenshot"), str) else None

    title = str(metadata.get("title") or "").strip()
    if not title and markdown:
        h1_match = _H1_PATTERN.search(markdown)
        if h1_match:
            title = clean_text_for_speech(h1_match.group(1))

    images = extract_images_from_markdown(markdown, links=links)
    missing_alt_count = sum(1 for img in images if img["alt_quality"] == "missing")
    generic_alt_count = sum(1 for img in images if img["alt_quality"] == "generic")
    descriptive_alt_count = sum(1 for img in images if img["alt_quality"] == "descriptive")

    screenshot_ocr_text: str | None = None
    if run_screenshot_ocr and screenshot and _DATA_URI_PREFIX.match(screenshot):
        ocr_result = ocr_base64_image(screenshot, max_chunk_chars=max_chunk_chars)
        if ocr_result["success"] and ocr_result["text"]:
            screenshot_ocr_text = ocr_result["text"]

    reading_text = clean_text_for_speech(
        markdown,
        include_image_alts=include_image_descriptions,
    )
    extra_descriptions: list[str] = []
    if include_image_descriptions and screenshot_ocr_text:
        extra_descriptions.append(f"Text detected in page screenshot: {screenshot_ocr_text}")

    chunks = chunk_text_for_speech(
        markdown,
        max_chars=max_chunk_chars,
        include_image_alts=include_image_descriptions,
        extra_image_descriptions=extra_descriptions or None,
    )

    visual_summary = build_visual_summary(
        images,
        has_screenshot=bool(screenshot),
        screenshot_ocr_text=screenshot_ocr_text,
    )

    return {
        "url": url,
        "title": title,
        "has_images": len(images) > 0,
        "image_count": len(images),
        "descriptive_alt_count": descriptive_alt_count,
        "generic_alt_count": generic_alt_count,
        "missing_alt_count": missing_alt_count,
        "images": images,
        "visual_summary": visual_summary,
        "reading_text": reading_text,
        "chunks": chunks,
        "markdown": markdown,
        "has_screenshot": bool(screenshot),
        "screenshot_url": screenshot if screenshot and not screenshot.startswith("data:") else None,
        "screenshot_ocr_text": screenshot_ocr_text,
        "links_count": len(links),
    }


def _extract_firecrawl_error(response: httpx.Response) -> str:
    try:
        payload = response.json()
        if isinstance(payload, dict):
            return str(payload.get("error") or payload.get("message") or response.text[:200])
    except ValueError:
        pass
    return (response.text or response.reason_phrase or "Request failed")[:200]


def _guess_image_suffix(image_bytes: bytes) -> str:
    """Detect common image file extension from magic bytes."""
    if image_bytes.startswith(b"\x89PNG\r\n\x1a\n"):
        return ".png"
    if image_bytes.startswith(b"\xff\xd8\xff"):
        return ".jpg"
    if image_bytes.startswith((b"GIF87a", b"GIF89a")):
        return ".gif"
    if image_bytes.startswith(b"RIFF") and image_bytes[8:12] == b"WEBP":
        return ".webp"
    if image_bytes.startswith(b"BM"):
        return ".bmp"
    if image_bytes.startswith((b"II*\x00", b"MM\x00*")):
        return ".tiff"
    return ".png"


def decode_base64_image(image_base64: str) -> bytes:
    """Decode a raw base64 string or data URI into image bytes."""
    if not image_base64 or not image_base64.strip():
        raise ValueError("Image data must not be empty.")

    cleaned = _DATA_URI_PREFIX.sub("", image_base64.strip())
    # Strip whitespace/newlines that often appear in wrapped base64.
    cleaned = re.sub(r"\s+", "", cleaned)
    if not cleaned:
        raise ValueError("Image base64 payload is empty.")

    try:
        decoded = base64.b64decode(cleaned, validate=True)
    except (binascii.Error, ValueError) as exc:
        raise ValueError(f"Invalid base64 image payload: {exc}") from exc

    if not decoded:
        raise ValueError("Decoded image payload is empty.")
    if len(decoded) > _MAX_IMAGE_BYTES:
        raise ValueError("Decoded image exceeds the 20 MB size limit.")

    return decoded


def detect_ocr_engines() -> list[str]:
    """Return available local OCR engine identifiers in preference order."""
    global _OCR_DETECT_CACHE_KEY, _OCR_DETECT_CACHE_VALUE  # noqa: PLW0603
    # Why: Condition cache validity on `(sys.platform, PATH, shutil.which)` so test
    # monkeypatches and runtime PATH updates take effect immediately while production
    # calls skip repeated filesystem `PATH` directory scans.
    cache_key = (sys.platform, os.environ.get("PATH", ""), shutil.which)
    with _OCR_DETECT_LOCK:
        if _OCR_DETECT_CACHE_KEY == cache_key:
            return list(_OCR_DETECT_CACHE_VALUE)

    engines: list[str] = []
    if sys.platform == "darwin" and (shutil.which("swiftc") or shutil.which("swift")):
        engines.append("macos_vision")
    if shutil.which("tesseract"):
        engines.append("tesseract")

    with _OCR_DETECT_LOCK:
        _OCR_DETECT_CACHE_KEY = cache_key
        _OCR_DETECT_CACHE_VALUE = engines
    return list(engines)


def _get_or_compile_vision_helper() -> Path | None:
    """Compile the tiny macOS Vision OCR Swift helper once for fast offline reuse."""
    global _VISION_BINARY_PATH  # noqa: PLW0603

    if _VISION_BINARY_PATH is not None and _VISION_BINARY_PATH.is_file():
        return _VISION_BINARY_PATH

    if not shutil.which("swiftc"):
        return None

    script_hash = hashlib.sha256(_MACOS_VISION_SWIFT_SCRIPT.encode("utf-8")).hexdigest()[:12]
    cache_root = Path(tempfile.gettempdir()) / "browser-reader-vision"
    binary_path = cache_root / f"vision-ocr-{script_hash}"

    with _VISION_COMPILE_LOCK:
        if binary_path.is_file():
            _VISION_BINARY_PATH = binary_path
            return binary_path

        cache_root.mkdir(parents=True, exist_ok=True)
        module_cache = cache_root / "swift-module-cache"
        module_cache.mkdir(parents=True, exist_ok=True)
        src_path = cache_root / f"vision-ocr-{script_hash}.swift"
        src_path.write_text(_MACOS_VISION_SWIFT_SCRIPT, encoding="utf-8")

        proc = subprocess.run(
            [
                "swiftc",
                "-O",
                "-module-cache-path",
                str(module_cache),
                str(src_path),
                "-o",
                str(binary_path),
            ],
            text=True,
            capture_output=True,
            timeout=60.0,
            check=False,
        )
        if proc.returncode == 0 and binary_path.is_file():
            _VISION_BINARY_PATH = binary_path
            return binary_path

    return None


def _run_macos_vision_ocr(image_path: Path, *, timeout: float = 30.0) -> list[str]:
    """Run macOS Vision VNRecognizeTextRequest 100% offline via compiled helper or Swift CLI."""
    helper_bin = _get_or_compile_vision_helper()
    if helper_bin is not None:
        proc = subprocess.run(
            [str(helper_bin), str(image_path)],
            text=True,
            capture_output=True,
            timeout=timeout,
            check=False,
        )
    else:
        module_cache = Path(tempfile.gettempdir()) / "browser-reader-vision" / "swift-module-cache"
        module_cache.mkdir(parents=True, exist_ok=True)
        proc = subprocess.run(
            ["swift", "-module-cache-path", str(module_cache), "-", str(image_path)],
            input=_MACOS_VISION_SWIFT_SCRIPT,
            text=True,
            capture_output=True,
            timeout=timeout,
            check=False,
        )

    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout or "").strip()
        raise RuntimeError(f"macOS Vision OCR exited with code {proc.returncode}: {err}")

    stdout = proc.stdout.strip()
    if not stdout:
        return []
    parsed = json.loads(stdout)
    if not isinstance(parsed, list):
        return []
    return [str(line).strip() for line in parsed if str(line).strip()]


def _run_tesseract_ocr(image_path: Path, *, timeout: float = 20.0) -> list[str]:
    """Run Tesseract CLI OCR on an image file."""
    proc = subprocess.run(
        ["tesseract", str(image_path), "stdout", "--psm", "6"],
        text=True,
        capture_output=True,
        timeout=timeout,
        check=False,
    )
    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout or "").strip()
        raise RuntimeError(f"Tesseract OCR exited with code {proc.returncode}: {err}")

    return [line.strip() for line in proc.stdout.splitlines() if line.strip()]


def ocr_image_bytes(
    image_bytes: bytes,
    *,
    max_chunk_chars: int = DEFAULT_MAX_CHARS,
) -> dict[str, Any]:
    """Run local OCR (macOS Vision or Tesseract) on raw image bytes."""
    engines = detect_ocr_engines()
    if not engines:
        return {
            "success": False,
            "available": False,
            "engine": "none",
            "text": "",
            "lines": [],
            "chunks": [],
            "message": (
                "Local OCR is unavailable: neither macOS Vision (swift) nor tesseract "
                "was found on PATH."
            ),
        }

    suffix = _guess_image_suffix(image_bytes)
    errors: list[str] = []

    with tempfile.TemporaryDirectory(prefix="browser-reader-ocr-") as tmpdir:
        image_path = Path(tmpdir) / f"capture{suffix}"
        image_path.write_bytes(image_bytes)

        for engine in engines:
            try:
                if engine == "macos_vision":
                    lines = _run_macos_vision_ocr(image_path)
                elif engine == "tesseract":
                    lines = _run_tesseract_ocr(image_path)
                else:
                    continue

                full_text = "\n".join(lines).strip()
                chunks = (
                    chunk_text_for_speech(full_text, max_chars=max_chunk_chars)
                    if full_text
                    else []
                )
                msg = (
                    f"Extracted {len(lines)} line(s) of text using {engine}."
                    if lines
                    else f"No readable text detected in the image ({engine})."
                )
                return {
                    "success": True,
                    "available": True,
                    "engine": engine,
                    "text": full_text,
                    "lines": lines,
                    "chunks": chunks,
                    "message": msg,
                }
            except Exception as exc:  # noqa: BLE001 - fall through to next OCR backend
                errors.append(f"{engine}: {exc}")

    return {
        "success": False,
        "available": True,
        "engine": "none",
        "text": "",
        "lines": [],
        "chunks": [],
        "message": "Local OCR failed across available engines: " + "; ".join(errors),
    }


def ocr_base64_image(
    image_base64: str,
    *,
    max_chunk_chars: int = DEFAULT_MAX_CHARS,
) -> dict[str, Any]:
    """Decode a base64 image (or data URI) and run local OCR on it."""
    image_bytes = decode_base64_image(image_base64)
    return ocr_image_bytes(image_bytes, max_chunk_chars=max_chunk_chars)
