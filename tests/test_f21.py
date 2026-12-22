import re
import unittest


def links(text):
    return [p.split('#')[0] for p in re.findall(r'\]\(([^) ]+)\)', text)
            if '://' not in p and not p.startswith(('#', 'mailto:'))]


class TestF21(unittest.TestCase):

    def test_links(self):
        self.assertEqual(links('[Guide](docs/guide.md)'), ['docs/guide.md'])
        self.assertEqual(links('[Site](https://example.org)'), [])
