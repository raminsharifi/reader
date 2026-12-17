"""Generate an original two-chapter book for simulator smoke tests."""
import sys
from zipfile import ZIP_DEFLATED, ZipFile

files = {
    "META-INF/container.xml": '<container><rootfiles><rootfile full-path="OEBPS/package.opf"/></rootfiles></container>',
    "OEBPS/package.opf": """<package xmlns:dc="http://purl.org/dc/elements/1.1/">
      <metadata><dc:title>Editorial Fixture</dc:title><dc:creator>Phonon</dc:creator></metadata>
      <manifest><item id="nav" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/>
      <item id="one" href="one.xhtml" media-type="application/xhtml+xml"/>
      <item id="two" href="two.xhtml" media-type="application/xhtml+xml"/></manifest>
      <spine><itemref idref="one"/><itemref idref="two"/></spine></package>""",
    "OEBPS/nav.xhtml": """<html xmlns:epub="http://www.idpf.org/2007/ops"><body><nav epub:type="toc">
      <ol><li><a href="one.xhtml">First</a><ol><li><a href="two.xhtml#later">Later</a></li></ol></li></ol>
      </nav></body></html>""",
    "OEBPS/one.xhtml": "<html><body><p>The first chapter starts here.</p></body></html>",
    "OEBPS/two.xhtml": '<html><body><p>Another chapter begins.</p><p id="later">Find this anchor.</p></body></html>',
}

with ZipFile(sys.argv[1], "w") as archive:
    archive.writestr("mimetype", "application/epub+zip")
    for name, data in files.items():
        archive.writestr(name, data, compress_type=ZIP_DEFLATED)
