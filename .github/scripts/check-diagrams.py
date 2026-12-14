"""Render guide diagrams from local ExDoc files with a clean browser profile."""

import os
import re
import shutil
import subprocess
import tempfile
from html.parser import HTMLParser
from pathlib import Path


class Diagrams(HTMLParser):
    """Match each diagram's ARIA references to its SVG title and description."""

    def __init__(self):
        super().__init__()
        self.references = []
        self.labels = {}
        self.label = None

    def handle_starttag(self, tag, attrs):
        """Record the title and description references for each diagram."""
        attrs = dict(attrs)
        if tag == "svg" and "aria-roledescription" in attrs:
            self.references.append((attrs.get("aria-labelledby"), attrs.get("aria-describedby")))
        elif tag in ("title", "desc"):
            self.label = attrs.get("id")

    def handle_data(self, data):
        """Ignore whitespace when checking titles and descriptions."""
        if self.label and data.strip():
            self.labels[self.label] = data.strip()

    def handle_endtag(self, tag):
        """Finish collecting a title or description."""
        if tag in ("title", "desc"):
            self.label = None

    def check(self, source, count):
        """Fail if any diagram is missing or lacks accessible text."""
        if len(self.references) != count:
            raise ValueError(f"{source}: rendered {len(self.references)} of {count} diagrams")
        for title, description in self.references:
            if title not in self.labels or description not in self.labels:
                raise ValueError(f"{source}: a diagram needs accTitle and accDescr")


chrome = (
    os.environ.get("CHROME_BIN")
    or shutil.which("google-chrome")
    or shutil.which("chromium")
    or "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
)
if not shutil.which(chrome):
    raise SystemExit("Set CHROME_BIN to a Chrome or Chromium executable to check diagrams.")

total = 0
with tempfile.TemporaryDirectory() as profile:
    for guide in sorted(Path("guides").glob("*.md")):
        count = len(re.findall(r"^```mermaid\s*$", guide.read_text(encoding="utf-8"), re.M))
        if not count:
            continue
        page = Path("doc", guide.stem + ".html").resolve(strict=True)
        result = subprocess.run([
            chrome, "--headless", "--no-first-run", "--disable-background-networking",
            "--host-resolver-rules=MAP * ~NOTFOUND", f"--user-data-dir={profile}",
            "--virtual-time-budget=5000", "--dump-dom", page.as_uri(),
        ], capture_output=True, text=True, timeout=30)
        if result.returncode:
            raise SystemExit(result.stderr or f"Browser failed on {page}")
        diagrams = Diagrams()
        diagrams.feed(result.stdout)
        diagrams.close()
        diagrams.check(guide, count)
        total += count

if not total:
    raise SystemExit("No guide diagrams found")
print(f"Rendered {total} guide diagrams with accessible titles and descriptions.")
