"""Check links and page structure in ExDoc, then check the links in the Markdown files."""

import re
import subprocess
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urlsplit


class Page(HTMLParser):
    """Collect links and anchors and check the headings, images and tables on one page."""

    def __init__(self, path):
        super().__init__()
        self.path = path
        self.ids = set()
        self.links = []
        self.headings = []
        self.extra = False
        self.lang = None
        self.header = False
        self.text = None
        self.feed(path.read_text(encoding="utf-8"))
        self.close()
        if not self.lang or not self.headings:
            raise ValueError(f"{path} needs a language and heading")
        if self.extra and self.headings.count(1) != 1:
            raise ValueError(f"{path} needs one main heading")

    def handle_starttag(self, tag, attrs):
        """Record local anchors, links and headings from a start tag."""
        attrs = dict(attrs)
        if "id" in attrs:
            self.ids.add(attrs["id"])
        if tag == "html":
            self.lang = attrs.get("lang")
        elif tag == "main":
            self.extra = attrs.get("data-type") == "extras"
        elif tag == "a" and "href" in attrs:
            self.links.append(attrs["href"])
            if self.extra and "class" not in attrs:
                self.text = attrs.get("aria-label", "")
        elif tag == "img":
            if not attrs.get("alt", "").strip():
                raise ValueError(f"{self.path} needs image alternative text")
            if self.text is not None:
                self.text += attrs["alt"]
        elif re.fullmatch("h[1-6]", tag):
            level = int(tag[1])
            previous = self.headings[-1] if self.headings else 0
            if self.extra and level > previous + 1:
                raise ValueError(f"{self.path} skips a heading level at {tag}")
            self.headings.append(level)
        elif tag == "table":
            self.header = False
        elif tag == "th":
            self.header = True

    def handle_data(self, data):
        """Accumulate link text across nested formatting tags."""
        if self.text is not None:
            self.text += data

    def handle_endtag(self, tag):
        """Reject unnamed links and tables missing headers."""
        if tag == "a" and self.text is not None:
            if self.text.strip().lower() in ("", "here", "click here"):
                raise ValueError(f"{self.path} needs descriptive link text")
            self.text = None
        if tag == "table" and self.extra and not self.header:
            raise ValueError(f"{self.path} needs table headers")


def check_local(source, href, pages):
    """Resolve relative links within the checkout, including ExDoc fragments."""
    url = urlsplit(href)
    path = (source.parent / unquote(url.path)).resolve() if url.path else source
    if Path.cwd() not in path.parents or not path.is_file():
        raise ValueError(f"{source} has a broken link to {href}")
    if url.fragment and path in pages and unquote(url.fragment) not in pages[path].ids:
        raise ValueError(f"{source} has a missing anchor in {href}")


def check_references(pages):
    """Check Markdown links locally or on approved hosts without following redirects."""
    hosts = {
        "github.com", "doi.org", "gsd.di.uminho.pt", "elixir.hexdocs.pm",
        "creativecommons.org", "www.contributor-covenant.org", "www.w3.org",
    }
    repo = "https://github.com/beardedeagle/itc_ex/blob/main/"
    external = set()
    for folder in (".", ".github", "bench", "guides"):
        for path in Path(folder).glob("*.md"):
            text = path.read_text(encoding="utf-8")
            for href in re.findall(r"(?:\]\(|^\[[^\]]+\]: +|<(?=https?://))([^\s)>]+)", text, re.M):
                url = urlsplit(href)
                if href.startswith(repo):
                    check_local(Path.cwd() / "README.md", href[len(repo):], pages)
                elif not url.scheme and not url.netloc:
                    check_local(path.resolve(), href, pages)
                elif url.scheme == "https" and url.netloc in hosts:
                    external.add(href)
                else:
                    raise ValueError(f"{path} has an unreviewed destination {href}")
    for href in sorted(external):
        subprocess.run([
            "curl", "--disable", "--globoff", "--proto", "=https",
            "--max-time", "20", "--retry", "2",
            "-fsS", "-o", "/dev/null", href,
        ], check=True)
    print(f"Checked {len(external)} external destinations (first response only).")


pages = {path.resolve(): Page(path) for path in Path("doc").glob("*.html")
         if path.name != "index.html"}
if not pages:
    raise SystemExit("No ExDoc pages found")
for source, page in pages.items():
    for href in page.links:
        if not href.startswith(("https://", "mailto:")):
            check_local(source, href, pages)
print(f"Checked local links and basic structure on {len(pages)} ExDoc pages.")
check_references(pages)
