#!/usr/bin/env python3
"""Build the standalone, offline HTML. Uses only Python's standard library."""
from pathlib import Path
import argparse

root = Path(__file__).resolve().parent
parser = argparse.ArgumentParser()
parser.add_argument('--output', type=Path, default=root / 'AudioRate-demo.html')
args = parser.parse_args()
html = (root / 'src/index.html').read_text()
for token, filename in {
    'CSS': 'src/styles.css',
    'ZIP': 'vendor/jszip.min.js',
    'CORE': 'src/core.js',
    'HASH': 'vendor/sha256.js',
    'WAV_STREAM': 'src/wav-stream.js',
    'M4A': 'src/m4a.js',
    'IO': 'src/io.js',
    'WATCH': 'src/watch.js',
    'APP': 'src/app.js',
}.items():
    content = (root / filename).read_text()
    if token != 'CSS':
        content = content.replace('</script', '<\\/script')
    html = html.replace(f'/*__{token}__*/', content)
args.output.write_text(html)
print(f'Built {args.output.resolve()} ({len(html.encode()):,} bytes)')
