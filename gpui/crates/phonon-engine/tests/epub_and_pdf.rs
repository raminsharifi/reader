use std::io::Write;
use std::path::Path;

use image::{ImageEncoder, Rgba, RgbaImage};
use lopdf::content::{Content, Operation};
use lopdf::{Dictionary, Document, Object, Stream, StringFormat, dictionary};
use phonon_engine::{
    BlockKind, DocumentFormat, detect_ocr_engines, ocr_epub_section_images, parse_epub, parse_pdf,
    render_pdf_page_png,
};
use zip::ZipWriter;
use zip::write::SimpleFileOptions;

fn tiny_png_bytes(color: [u8; 4]) -> Vec<u8> {
    let img = RgbaImage::from_pixel(16, 16, Rgba(color));
    let mut bytes = Vec::new();
    image::codecs::png::PngEncoder::new(&mut bytes)
        .write_image(img.as_raw(), 16, 16, image::ExtendedColorType::Rgba8)
        .expect("encode test png");
    bytes
}

fn write_epub2_fixture(path: &Path) -> Vec<u8> {
    let cover_png = tiny_png_bytes([30, 90, 200, 255]);
    let diagram_png = tiny_png_bytes([200, 80, 40, 255]);

    let file = std::fs::File::create(path).expect("create epub2 file");
    let mut zip = ZipWriter::new(file);
    let opts = SimpleFileOptions::default();

    zip.start_file("mimetype", SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored))
        .expect("mimetype");
    zip.write_all(b"application/epub+zip").expect("write mimetype");

    zip.start_file("META-INF/container.xml", opts)
        .expect("container");
    zip.write_all(
        br#"<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>"#,
    )
    .expect("write container");

    zip.start_file("OEBPS/content.opf", opts).expect("opf");
    zip.write_all(
        br#"<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="BookId" version="2.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Acoustic Foundations &amp; Signal Theory</dc:title>
    <dc:creator>Ada Lovelace</dc:creator>
    <dc:creator> Jean-Baptiste Fourier </dc:creator>
    <dc:language>en-US</dc:language>
    <dc:publisher>Phonon Press</dc:publisher>
    <dc:description>&lt;p&gt;A deep dive into harmonic synthesis.&lt;/p&gt;</dc:description>
    <meta name="cover" content="cover-img"/>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="cover-img" href="images/cover.png" media-type="image/png"/>
    <item id="fig1" href="images/diagram.png" media-type="image/png"/>
    <item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="text/ch2%20part.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
  </spine>
</package>"#,
    )
    .expect("write opf");

    zip.start_file("OEBPS/toc.ncx", opts).expect("ncx");
    zip.write_all(
        br#"<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <navMap>
    <navPoint id="np-1" playOrder="1">
      <navLabel><text>1. Harmonic Waves</text></navLabel>
      <content src="text/ch1.xhtml"/>
      <navPoint id="np-1a" playOrder="2">
        <navLabel><text>1.1 Fourier Series</text></navLabel>
        <content src="text/ch1.xhtml#fourier"/>
      </navPoint>
    </navPoint>
    <navPoint id="np-2" playOrder="3">
      <navLabel><text>2. Time Stretching</text></navLabel>
      <content src="text/ch2%20part.xhtml#top"/>
    </navPoint>
  </navMap>
</ncx>"#,
    )
    .expect("write ncx");

    zip.start_file("OEBPS/images/cover.png", opts)
        .expect("cover");
    zip.write_all(&cover_png).expect("write cover");

    zip.start_file("OEBPS/images/diagram.png", opts)
        .expect("diagram");
    zip.write_all(&diagram_png).expect("write diagram");

    zip.start_file("OEBPS/text/ch1.xhtml", opts).expect("ch1");
    zip.write_all(
        br#"<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head>
  <title>Ignored Head Title</title>
  <style>body { color: black; }</style>
  <script>console.log("never spoken");</script>
</head>
<body>
  <nav epub:type="toc"><ol><li><a href="ch1.xhtml">Inline Nav</a></li></ol></nav>
  <h1>Harmonic Waves</h1>
  <p>Sound travels as a longitudinal pressure wave.<span epub:type="noteref">[1]</span></p>
  <span epub:type="pagebreak" title="42">Page 42</span>
  <p hidden="hidden">Hidden secret text.</p>
  <p aria-hidden="true">Aria hidden text.</p>
  <p style="display: none">CSS hidden text.</p>
  <blockquote>Music is arithmetic of sounds.</blockquote>
  <ul>
    <li>Fundamental frequency</li>
    <li>Overtones &amp; partials</li>
  </ul>
  <figure>
    <img src="../images/diagram.png" alt="Waveform envelope across 20 milliseconds"/>
    <figcaption>Figure 1: Hann window envelope.</figcaption>
  </figure>
</body>
</html>"#,
    )
    .expect("write ch1");

    zip.start_file("OEBPS/text/ch2 part.xhtml", opts)
        .expect("ch2");
    zip.write_all(
        br#"<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:xlink="http://www.w3.org/1999/xlink">
<head><title>Chapter Two Fallback</title></head>
<body>
  <h2 id="top">WSOLA Overlap-Add</h2>
  <p>Cross-correlation aligns pitch periods smoothly.</p>
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">
    <text>SVG coordinate noise 0 0 100 100</text>
    <image xlink:href="../images/diagram.png"/>
  </svg>
</body>
</html>"#,
    )
    .expect("write ch2");

    zip.finish().expect("finish epub2 zip");
    cover_png
}

fn write_epub3_fixture(path: &Path) -> Vec<u8> {
    let cover_png = tiny_png_bytes([12, 160, 90, 255]);
    let file = std::fs::File::create(path).expect("create epub3 file");
    let mut zip = ZipWriter::new(file);
    let opts = SimpleFileOptions::default();

    zip.start_file("META-INF/container.xml", opts)
        .expect("container");
    zip.write_all(
        br#"<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="EPUB/package.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>"#,
    )
    .expect("write container");

    zip.start_file("EPUB/package.opf", opts).expect("opf");
    zip.write_all(
        br#"<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Modern EPUB 3 Reader Test</dc:title>
    <dc:creator>Grace Hopper</dc:creator>
    <dc:language>en</dc:language>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="cov" href="cover.png" media-type="image/png" properties="cover-image"/>
    <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
    <item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="nav"/>
    <itemref idref="c1"/>
    <itemref idref="c2"/>
  </spine>
</package>"#,
    )
    .expect("write opf");

    zip.start_file("EPUB/cover.png", opts).expect("cover");
    zip.write_all(&cover_png).expect("write cover");

    // Nav document only lists c1; c2 must receive a synthetic fallback TOC entry!
    zip.start_file("EPUB/nav.xhtml", opts).expect("nav");
    zip.write_all(
        br#"<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<body>
  <nav epub:type="toc">
    <h1>Contents</h1>
    <ol>
      <li><a href="c1.xhtml">Compiler Architecture</a></li>
    </ol>
  </nav>
</body>
</html>"#,
    )
    .expect("write nav");

    zip.start_file("EPUB/c1.xhtml", opts).expect("c1");
    zip.write_all(
        br#"<html><body><h1>Compiler Architecture</h1><p>First chapter body prose.</p></body></html>"#,
    )
    .expect("write c1");

    zip.start_file("EPUB/c2.xhtml", opts).expect("c2");
    zip.write_all(
        br#"<html><body><h1>Bonus Epilogue</h1><p>Unlisted chapter still reachable in TOC.</p></body></html>"#,
    )
    .expect("write c2");

    zip.finish().expect("finish epub3");
    cover_png
}

#[test]
fn test_parse_epub2_metadata_cover_ncx_pruning_and_figures() {
    let dir = tempfile::tempdir().expect("tempdir");
    let epub_path = dir.path().join("acoustics.epub");
    let expected_cover = write_epub2_fixture(&epub_path);

    let doc = parse_epub(&epub_path).expect("parse epub2");
    assert_eq!(doc.metadata.format, DocumentFormat::Epub);
    assert_eq!(doc.metadata.title, "Acoustic Foundations & Signal Theory");
    assert_eq!(doc.metadata.author, "Ada Lovelace, Jean-Baptiste Fourier");
    assert_eq!(doc.metadata.language, "en-US");
    assert_eq!(doc.metadata.publisher, "Phonon Press");
    assert_eq!(doc.metadata.description, "A deep dive into harmonic synthesis.");
    assert_eq!(doc.metadata.cover_image.as_deref(), Some(expected_cover.as_slice()));
    assert_eq!(doc.sections.len(), 2);

    // Hierarchical NCX TOC with fragment resolution
    assert_eq!(doc.toc.len(), 2);
    assert_eq!(doc.toc[0].title, "1. Harmonic Waves");
    assert_eq!(doc.toc[0].section_index, 0);
    assert_eq!(doc.toc[0].children.len(), 1);
    assert_eq!(doc.toc[0].children[0].title, "1.1 Fourier Series");
    assert_eq!(doc.toc[0].children[0].section_index, 0);
    assert_eq!(doc.toc[1].title, "2. Time Stretching");
    assert_eq!(doc.toc[1].section_index, 1);

    let sec0 = &doc.sections[0];
    let sec0_text = sec0.plain_text();
    assert!(!sec0_text.contains("never spoken"));
    assert!(!sec0_text.contains("Inline Nav"));
    assert!(!sec0_text.contains("[1]"));
    assert!(!sec0_text.contains("Page 42"));
    assert!(!sec0_text.contains("Hidden secret text"));
    assert!(!sec0_text.contains("Aria hidden text"));
    assert!(!sec0_text.contains("CSS hidden text"));

    assert!(sec0.paragraphs.iter().any(|p| p.kind == BlockKind::Heading && p.heading_level == 1));
    assert!(sec0.paragraphs.iter().any(|p| p.kind == BlockKind::Quote && p.text.contains("arithmetic of sounds")));
    assert!(sec0.paragraphs.iter().any(|p| p.kind == BlockKind::ListItem && p.text.starts_with("• ")));
    assert!(sec0.paragraphs.iter().any(|p| p.kind == BlockKind::Caption && p.text.contains("Figure: Waveform envelope")));
    assert_eq!(sec0.images.len(), 1);
    assert!(!sec0.needs_ocr, "Descriptive alt on ch1 image should set needs_ocr=false");

    // Chapter 2 has an unlabeled SVG `<image>` wrapper -> `needs_ocr = true` while stripping `<svg><text>`
    let sec1 = &doc.sections[1];
    assert!(!sec1.plain_text().contains("SVG coordinate noise"));
    assert_eq!(sec1.images.len(), 1);
    assert!(sec1.images[0].data.is_some());
    assert!(sec1.needs_ocr);
}

#[test]
fn test_parse_epub3_nav_wrapper_filtering_and_fallback_toc() {
    let dir = tempfile::tempdir().expect("tempdir");
    let epub_path = dir.path().join("modern.epub");
    let expected_cover = write_epub3_fixture(&epub_path);

    let doc = parse_epub(&epub_path).expect("parse epub3");
    assert_eq!(doc.metadata.title, "Modern EPUB 3 Reader Test");
    assert_eq!(doc.metadata.cover_image.as_deref(), Some(expected_cover.as_slice()));
    // Nav-only wrapper spine item must be filtered out, leaving c1 and c2!
    assert_eq!(doc.sections.len(), 2);
    assert_eq!(doc.sections[0].title, "Compiler Architecture");
    assert_eq!(doc.sections[1].title, "Bonus Epilogue");

    // Synthetic fallback TOC entry added for c2
    assert_eq!(doc.toc.len(), 2);
    assert_eq!(doc.toc[0].section_index, 0);
    assert_eq!(doc.toc[1].section_index, 1);
    assert_eq!(doc.toc[1].title, "Bonus Epilogue");
}

fn build_multi_page_test_pdf(path: &Path) {
    let mut doc = Document::with_version("1.5");
    let pages_id = doc.new_object_id();

    let font_id = doc.add_object(dictionary! {
        "Type" => "Font",
        "Subtype" => "Type1",
        "BaseFont" => "Helvetica",
        "Encoding" => "WinAnsiEncoding",
    });

    // Font with explicit `/ToUnicode` CMap to verify CMap decoding!
    let cmap_bytes = b"/CIDInit /ProcSet findresource begin
12 dict begin
begincmap
1 begincodespacerange
<01> <04>
endcodespacerange
4 beginbfchar
<01> <004F>
<02> <004B>
<03> <0021>
<04> <0020>
endbfchar
endcmap
";
    let cmap_id = doc.add_object(Stream::new(dictionary! {}, cmap_bytes.to_vec()));
    let custom_font_id = doc.add_object(dictionary! {
        "Type" => "Font",
        "Subtype" => "Type1",
        "BaseFont" => "Helvetica",
        "ToUnicode" => cmap_id,
    });

    let resources_id = doc.add_object(dictionary! {
        "Font" => dictionary! {
            "F1" => font_id,
            "F2" => custom_font_id,
        },
    });

    // Page 1: Running header + Heading + Hyphenated paragraph + TJ kerning + ToUnicode + Page footer
    let p1_content = Content {
        operations: vec![
            Operation::new("BT", vec![]),
            Operation::new("Tf", vec!["F1".into(), 10.into()]),
            Operation::new("Tm", vec![1.into(), 0.into(), 0.into(), 1.into(), 72.into(), 760.into()]),
            Operation::new("Tj", vec![Object::string_literal("PHONON HANDBOOK | 1")]),
            Operation::new("Tf", vec!["F1".into(), 16.into()]),
            Operation::new("Tm", vec![1.into(), 0.into(), 0.into(), 1.into(), 72.into(), 680.into()]),
            Operation::new("Tj", vec![Object::string_literal("1. Introduction")]),
            Operation::new("Tf", vec!["F1".into(), 12.into()]),
            Operation::new("Tm", vec![1.into(), 0.into(), 0.into(), 1.into(), 72.into(), 640.into()]),
            Operation::new("Tj", vec![Object::string_literal("This paragraph tests hyphen-")]),
            Operation::new("Td", vec![0.into(), (-16).into()]),
            Operation::new(
                "TJ",
                vec![Object::Array(vec![
                    Object::string_literal("ated"),
                    Object::Integer(-260),
                    Object::string_literal("reflow"),
                    Object::Integer(-260),
                    Object::string_literal("across"),
                    Object::Integer(-260),
                    Object::string_literal("lines."),
                ])],
            ),
            Operation::new("Tf", vec!["F2".into(), 12.into()]),
            Operation::new("Td", vec![0.into(), (-36).into()]),
            Operation::new("Tj", vec![Object::String(vec![1, 2, 3], StringFormat::Hexadecimal)]),
            Operation::new("Tf", vec!["F1".into(), 10.into()]),
            Operation::new("Tm", vec![1.into(), 0.into(), 0.into(), 1.into(), 280.into(), 32.into()]),
            Operation::new("Tj", vec![Object::string_literal("Page 1 of 3")]),
            Operation::new("ET", vec![]),
        ],
    };
    let p1_stream = doc.add_object(Stream::new(dictionary! {}, p1_content.encode().expect("encode p1")));
    let page1_id = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => vec![0.into(), 0.into(), 612.into(), 792.into()],
        "Resources" => resources_id,
        "Contents" => p1_stream,
    });

    // Page 2: Same running header ("PHONON HANDBOOK | 2") so margin stripper removes it on both pages!
    let p2_content = Content {
        operations: vec![
            Operation::new("BT", vec![]),
            Operation::new("Tf", vec!["F1".into(), 10.into()]),
            Operation::new("Tm", vec![1.into(), 0.into(), 0.into(), 1.into(), 72.into(), 760.into()]),
            Operation::new("Tj", vec![Object::string_literal("PHONON HANDBOOK | 2")]),
            Operation::new("Tf", vec!["F1".into(), 12.into()]),
            Operation::new("Tm", vec![1.into(), 0.into(), 0.into(), 1.into(), 72.into(), 640.into()]),
            Operation::new("Tj", vec![Object::string_literal("Second page discusses spectral analysis in detail.")]),
            Operation::new("Tf", vec!["F1".into(), 10.into()]),
            Operation::new("Tm", vec![1.into(), 0.into(), 0.into(), 1.into(), 280.into(), 32.into()]),
            Operation::new("Tj", vec![Object::string_literal("- 2 -")]),
            Operation::new("ET", vec![]),
        ],
    };
    let p2_stream = doc.add_object(Stream::new(dictionary! {}, p2_content.encode().expect("encode p2")));
    let page2_id = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => vec![0.into(), 0.into(), 612.into(), 792.into()],
        "Resources" => resources_id,
        "Contents" => p2_stream,
    });

    // Page 3: Scanned / image-only blank text stream -> must set `needs_ocr = true`!
    let p3_content = Content {
        operations: vec![
            Operation::new("q", vec![]),
            Operation::new("Q", vec![]),
        ],
    };
    let p3_stream = doc.add_object(Stream::new(dictionary! {}, p3_content.encode().expect("encode p3")));
    let page3_id = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => vec![0.into(), 0.into(), 612.into(), 792.into()],
        "Resources" => resources_id,
        "Contents" => p3_stream,
    });

    doc.objects.insert(
        pages_id,
        Object::Dictionary(dictionary! {
            "Type" => "Pages",
            "Kids" => vec![page1_id.into(), page2_id.into(), page3_id.into()],
            "Count" => 3,
        }),
    );

    // Hierarchical PDF Outlines pointing to page1_id and page2_id
    let outlines_id = doc.new_object_id();
    let item1_id = doc.new_object_id();
    let item2_id = doc.new_object_id();
    doc.objects.insert(
        item1_id,
        Object::Dictionary(dictionary! {
            "Title" => Object::string_literal("Introduction"),
            "Parent" => outlines_id,
            "Next" => item2_id,
            "Dest" => vec![page1_id.into(), "XYZ".into(), Object::Null, Object::Null, Object::Null],
        }),
    );
    doc.objects.insert(
        item2_id,
        Object::Dictionary(dictionary! {
            "Title" => Object::string_literal("Spectral Analysis"),
            "Parent" => outlines_id,
            "Prev" => item1_id,
            "Dest" => vec![page2_id.into(), "XYZ".into(), Object::Null, Object::Null, Object::Null],
        }),
    );
    doc.objects.insert(
        outlines_id,
        Object::Dictionary(dictionary! {
            "Type" => "Outlines",
            "First" => item1_id,
            "Last" => item2_id,
            "Count" => 2,
        }),
    );

    // UTF-16BE BOM encoded `/Title` ("Phonon PDF Guide")
    let mut utf16_title = vec![0xFE, 0xFF];
    for unit in "Phonon PDF Guide".encode_utf16() {
        utf16_title.extend_from_slice(&unit.to_be_bytes());
    }
    let info_id = doc.add_object(Dictionary::from_iter(vec![
        ("Title", Object::String(utf16_title, StringFormat::Hexadecimal)),
        ("Author", Object::string_literal("Claude Shannon")),
    ]));

    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
        "Outlines" => outlines_id,
    });

    doc.trailer.set("Root", catalog_id);
    doc.trailer.set("Info", info_id);
    doc.save(path).expect("save test pdf");
}

#[test]
fn test_parse_pdf_reflow_margins_outlines_render_and_search() {
    let dir = tempfile::tempdir().expect("tempdir");
    let pdf_path = dir.path().join("guide.pdf");
    build_multi_page_test_pdf(&pdf_path);

    let doc = parse_pdf(&pdf_path).expect("parse pdf");
    assert_eq!(doc.metadata.format, DocumentFormat::Pdf);
    assert_eq!(doc.metadata.title, "Phonon PDF Guide");
    assert_eq!(doc.metadata.author, "Claude Shannon");
    assert_eq!(doc.metadata.page_count, Some(3));
    assert!(
        doc.metadata
            .cover_image
            .as_deref()
            .is_some_and(|b| b.starts_with(b"\x89PNG\r\n\x1a\n")),
        "PDF cover image should be a valid rendered PNG thumbnail"
    );

    // Outlines mapped to 0-based section indices
    assert_eq!(doc.toc.len(), 2);
    assert_eq!(doc.toc[0].title, "Introduction");
    assert_eq!(doc.toc[0].section_index, 0);
    assert_eq!(doc.toc[1].title, "Spectral Analysis");
    assert_eq!(doc.toc[1].section_index, 1);

    // Page 1 checks: running header & edge page number stripped, hyphenation joined, CMap decoded!
    let p1 = &doc.sections[0];
    assert_eq!(p1.title, "Page 1 — Introduction");
    let p1_text = p1.plain_text();
    assert!(
        !p1_text.contains("PHONON HANDBOOK"),
        "Running header should be stripped across pages 1 & 2, got: {p1_text:?}"
    );
    assert!(
        !p1_text.contains("Page 1 of 3"),
        "Standalone edge page number should be stripped, got: {p1_text:?}"
    );
    assert!(
        p1_text.contains("hyphenated reflow across lines."),
        "Hyphenated line wrap and TJ negative kerning spaces must reflow cleanly, got: {p1_text:?}"
    );
    assert!(
        p1_text.contains("OK!"),
        "Custom /ToUnicode CMap glyph stream must decode to 'OK!', got: {p1_text:?}"
    );
    assert!(!p1.needs_ocr);

    // Page 2 checks: running header & `- 2 -` footer stripped
    let p2 = &doc.sections[1];
    assert_eq!(p2.title, "Page 2 — Spectral Analysis");
    assert!(!p2.plain_text().contains("PHONON HANDBOOK"));
    assert!(!p2.plain_text().contains("- 2 -"));
    assert!(p2.plain_text().contains("spectral analysis"));
    assert!(!p2.needs_ocr);

    // Page 3 checks: blank/scanned page flagged `needs_ocr = true`
    let p3 = &doc.sections[2];
    assert!(p3.chunks.is_empty());
    assert!(p3.needs_ocr);

    // Full-text search across PDF pages
    let hits = doc.search("SPECTRAL ANALYSIS", 10);
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0].section_index, 1);

    // High-DPI visual PNG page renderer verification
    let png_1x = render_pdf_page_png(&pdf_path, 0, 1.0).expect("render 1x");
    assert!(png_1x.starts_with(b"\x89PNG\r\n\x1a\n"));
    let decoded_1x = image::load_from_memory(&png_1x).expect("decode 1x png");
    assert_eq!(decoded_1x.width(), 612);
    assert_eq!(decoded_1x.height(), 792);

    let png_2x = render_pdf_page_png(&pdf_path, 0, 2.0).expect("render 2x");
    assert!(png_2x.starts_with(b"\x89PNG\r\n\x1a\n"));
    let decoded_2x = image::load_from_memory(&png_2x).expect("decode 2x png");
    assert_eq!(decoded_2x.width(), 1224);
    assert_eq!(decoded_2x.height(), 1584);

    // Out-of-bounds page index must return a clean error without panicking
    assert!(render_pdf_page_png(&pdf_path, 99, 1.0).is_err());
}

#[test]
fn test_ocr_engine_detection_and_section_update() {
    let engines = detect_ocr_engines();
    #[cfg(target_os = "macos")]
    assert!(
        engines.contains(&"vision".to_string()),
        "Expected 'vision' OCR engine on macOS, got: {engines:?}"
    );

    if !engines.is_empty() {
        // Render a crisp high-contrast PNG via `render_pdf_page_png` on page 1 and run EPUB image OCR!
        let dir = tempfile::tempdir().expect("tempdir");
        let pdf_path = dir.path().join("ocr_source.pdf");
        build_multi_page_test_pdf(&pdf_path);
        let page_png = render_pdf_page_png(&pdf_path, 1, 2.0).expect("render page for ocr");

        let mut epub_sec = phonon_engine::DocumentSection::new(0, "Illustrated Chapter");
        epub_sec.needs_ocr = true;
        epub_sec.images.push(phonon_engine::EmbeddedImage {
            index: 0,
            name: "scan.png".into(),
            alt: String::new(),
            media_type: "image/png".into(),
            data: Some(page_png),
            ocr_text: None,
        });

        ocr_epub_section_images(&mut epub_sec).expect("run offline OCR");
        assert!(epub_sec.ocr_applied);
        assert!(!epub_sec.needs_ocr);
        assert!(epub_sec.images[0].ocr_text.is_some());
        assert!(epub_sec.chunks.iter().any(|c| c.is_ocr));
        assert!(!epub_sec.search("spectral").is_empty());

        // Also test `ocr_pdf_page_section` directly on page 2 of our PDF!
        let mut pdf_doc = parse_pdf(&pdf_path).expect("parse pdf for page ocr");
        phonon_engine::ocr_pdf_page_section(&pdf_path, &mut pdf_doc.sections[1])
            .expect("ocr pdf page section");
        assert!(pdf_doc.sections[1].ocr_applied);
        assert!(!pdf_doc.sections[1].needs_ocr);
        assert!(
            pdf_doc.sections[1]
                .paragraphs
                .iter()
                .all(|p| p.kind == BlockKind::Ocr)
        );
        assert!(pdf_doc.sections[1].chunks.iter().all(|c| c.is_ocr));
    }
}

#[test]
fn test_pdf_alternating_even_odd_running_headers_stripped() {
    let dir = tempfile::tempdir().expect("tempdir");
    let pdf_path = dir.path().join("alternating_heads.pdf");

    let mut doc = Document::with_version("1.5");
    let pages_id = doc.new_object_id();
    let font_id = doc.add_object(dictionary! {
        "Type" => "Font",
        "Subtype" => "Type1",
        "BaseFont" => "Helvetica",
        "Encoding" => "WinAnsiEncoding",
    });
    let resources_id = doc.add_object(dictionary! {
        "Font" => dictionary! { "F1" => font_id },
    });

    let mut kids = Vec::new();
    for idx in 0..4usize {
        // Odd pages (1, 3): AUTHOR RUNNING HEAD; Even pages (2, 4): BOOK TITLE RUNNING HEAD
        let header = if idx % 2 == 0 {
            format!("ADA LOVELACE | {}", idx + 1)
        } else {
            format!("{} | ANALYTICAL ENGINE NOTES", idx + 1)
        };
        let body = format!("Unique body content on page number {}.", idx + 1);
        let content = Content {
            operations: vec![
                Operation::new("BT", vec![]),
                Operation::new("Tf", vec!["F1".into(), 10.into()]),
                Operation::new("Tm", vec![1.into(), 0.into(), 0.into(), 1.into(), 72.into(), 765.into()]),
                Operation::new("Tj", vec![Object::string_literal(header)]),
                Operation::new("Tf", vec!["F1".into(), 12.into()]),
                Operation::new("Tm", vec![1.into(), 0.into(), 0.into(), 1.into(), 72.into(), 620.into()]),
                Operation::new("Tj", vec![Object::string_literal(body)]),
                Operation::new("ET", vec![]),
            ],
        };
        let stream_id = doc.add_object(Stream::new(dictionary! {}, content.encode().expect("enc")));
        let page_id = doc.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "MediaBox" => vec![0.into(), 0.into(), 612.into(), 792.into()],
            "Resources" => resources_id,
            "Contents" => stream_id,
        });
        kids.push(page_id.into());
    }

    doc.objects.insert(
        pages_id,
        Object::Dictionary(dictionary! {
            "Type" => "Pages",
            "Kids" => kids,
            "Count" => 4,
        }),
    );
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
    });
    doc.trailer.set("Root", catalog_id);
    doc.save(&pdf_path).expect("save alternating pdf");

    let parsed = parse_pdf(&pdf_path).expect("parse alternating pdf");
    assert_eq!(parsed.sections.len(), 4);
    for (i, sec) in parsed.sections.iter().enumerate() {
        let text = sec.plain_text();
        assert!(
            !text.contains("ADA LOVELACE") && !text.contains("ANALYTICAL ENGINE NOTES"),
            "Alternating running head leaked into page {}: {text:?}",
            i + 1
        );
        assert!(text.contains(&format!("Unique body content on page number {}.", i + 1)));
    }
}
