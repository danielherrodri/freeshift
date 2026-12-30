from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]


def links(text):
    return [p.split('#')[0] for p in re.findall(r'\]\(([^) ]+)\)', text)
            if '://' not in p and not p.startswith(('#', 'mailto:'))]


class TestF21(unittest.TestCase):

    def test_links(self):
        self.assertEqual(links('[Guide](docs/guide.md)'), ['docs/guide.md'])
        self.assertEqual(links('[Site](https://example.org)'), [])

    def test_repository_markdown_links_resolve(self):
        targets = []
        for name in ("README.md", "README.es.md", "SECURITY.md", "CONTRIBUTING.md"):
            doc = ROOT / name
            if doc.is_file():
                targets.append(doc)
        docs_dir = ROOT / "docs"
        if docs_dir.is_dir():
            targets.extend(sorted(docs_dir.rglob("*.md")))
        broken = []
        for doc in targets:
            text = doc.read_text(encoding="utf-8")
            # Ignore links inside fenced code blocks.
            cleaned = re.sub(r"```[\s\S]*?```", "", text)
            for rel in links(cleaned):
                if not rel or rel.startswith("<"):
                    continue
                resolved = (doc.parent / rel).resolve()
                if not resolved.exists():
                    broken.append(f"{doc.relative_to(ROOT)} -> {rel}")
        self.assertEqual(broken, [], "Broken local links:\n" + "\n".join(broken))
