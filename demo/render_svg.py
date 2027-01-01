#!/usr/bin/env python3
"""Turn the output of demo/run.sh into docs/demo.svg.

    bash demo/run.sh > /tmp/demo.txt
    python3 demo/render_svg.py /tmp/demo.txt docs/demo.svg

The SVG types the transcript line by line (CSS only, no script), holds the
last frame, then starts again. Standard library only.
"""
import sys
from html import escape

STEP = 0.45   # seconds between lines
HOLD = 6.0    # seconds the full transcript stays on screen
LINE_H = 19
PAD_X, PAD_TOP = 18, 44
CHAR_W = 7.8

def color(line):
    if line.startswith("$"):
        return "#7dd3fc"
    if "out of quota" in line:
        return "#fbbf24"
    if "verify failed" in line:
        return "#f87171"
    if ": done with" in line or line.startswith("watchdog stopped"):
        return "#4ade80"
    if line.startswith("=="):
        return "#e5e7eb"
    return "#a1a1aa"

def main(src, dst):
    lines = open(src, encoding="utf-8").read().rstrip("\n").split("\n")
    n = len(lines)
    total = n * STEP + HOLD
    width = int(PAD_X * 2 + CHAR_W * max(len(l) for l in lines)) + 10
    height = PAD_TOP + LINE_H * n + 18
    css = [
        "text{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:13px;white-space:pre}",
        ".l{opacity:0;animation-duration:%.2fs;animation-iteration-count:infinite;animation-timing-function:steps(1,end)}" % total,
        "@media (prefers-reduced-motion:reduce){.l{animation:none;opacity:1}}",
    ]
    body = []
    for i, line in enumerate(lines):
        start = i * STEP / total * 100
        css.append("@keyframes k%d{0%%{opacity:0}%.2f%%{opacity:1}99.5%%{opacity:1}100%%{opacity:0}}" % (i, start))
        css.append(".l%d{animation-name:k%d}" % (i, i))
        y = PAD_TOP + LINE_H * i
        body.append('<text class="l l%d" x="%d" y="%d" fill="%s">%s</text>' % (i, PAD_X, y, color(line), escape(line)))
    svg = f'''<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}" role="img" aria-label="freeshift demo: a task queue runs overnight; an out-of-quota model is skipped without spending an attempt, a change that fails the tests is thrown away, and each passing task becomes one commit.">
<title>freeshift demo (recorded from demo/run.sh with a stand-in agent)</title>
<style>{"".join(css)}</style>
<rect width="{width}" height="{height}" rx="10" fill="#0b0f19"/>
<circle cx="20" cy="18" r="5.5" fill="#f87171"/><circle cx="38" cy="18" r="5.5" fill="#fbbf24"/><circle cx="56" cy="18" r="5.5" fill="#4ade80"/>
<text x="{width // 2}" y="22" fill="#71717a" text-anchor="middle" style="font-size:12px">freeshift · one night in 20 seconds</text>
{chr(10).join(body)}
</svg>
'''
    open(dst, "w", encoding="utf-8").write(svg)

if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
