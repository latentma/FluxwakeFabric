#!/usr/bin/env python3
"""Render the 64 MiB comparison from the validated tables. Pure Python, SVG output."""
from pathlib import Path
from report import summary

root = Path(__file__).resolve().parent
rows = summary(root / 'data/master.jsonl', root / 'data/worker.jsonl')
svg = ['''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1120 484" role="img" aria-labelledby="title desc">
<title id="title">64 MiB payload throughput in decimal GB/s</title>
<desc id="desc">Two M5 Max Macs. Three application paths, one Thunderbolt link. Both tests use a full round trip.</desc>
<rect width="1120" height="484" rx="24" fill="#071422"/>
<g font-family="Helvetica Neue,Arial,sans-serif" fill="#eef6ff">
<text x="44" y="51" font-size="28" font-weight="bold">64 MiB each way</text>
<text x="1074" y="49" text-anchor="end" font-size="18" fill="#9cb7ca">Effective payload · GB/s · higher is better</text>
<path d="M44 76H1076 M560 105V412 M44 421H1076" stroke="#263949"/>''']
labels = {'tcp': ('TCP', '#92b4cd'), 'rdma': ('Direct RDMA', '#5af2bc'), 'jaccl': ('JACCL', '#ffb777')}
for x, work, section in [(44, 'echo', 'Round trip'), (594, 'affine', 'Round trip + Metal FP32')]:
    svg.append(f'<text x="{x}" y="126" font-size="23" font-weight="bold">{section}</text>')
    for i, r in enumerate(v for v in rows if v['workload'] == work and v['bytes'] == 67108864):
        name, color = labels[r['transport']]
        y = 176 + i*79
        width = r['GBps']*47
        svg.extend([f'<text x="{x}" y="{y}" font-size="20">{name}</text>',
                    f'<text x="{x+470}" y="{y}" text-anchor="end" fill="{color}" font-size="21" font-weight="bold">{r["GBps"]:.3f}</text>',
                    f'<rect x="{x}" y="{y+14}" width="470" height="16" rx="4" fill="#182c3e"/>',
                    f'<rect x="{x}" y="{y+14}" width="{width:.2f}" height="16" rx="4" fill="{color}"/>'])
    for i in (0, 5, 10):
        svg.append(f'<text x="{x+47*i}" y="392" text-anchor="{["start","middle","end"][i//5]}" font-size="16" fill="#9cb7ca">{i}</text>')
svg.append('''<text x="44" y="460" font-size="17" fill="#adc5da">2 × M5 Max · Thunderbolt 5 · 100 timed round trips per bar · full result verification</text>
</g></svg>''')
(root.parent / 'docs/assets/throughput.svg').write_text('\n'.join(svg) + '\n')
