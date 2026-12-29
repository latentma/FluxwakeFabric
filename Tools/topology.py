#!/usr/bin/env python3
"""Save a private, self-contained map of a Fabric discovery report as HTML."""
import argparse
from dataclasses import dataclass
from itertools import combinations
import json
from math import hypot
from pathlib import Path
import subprocess
import sys


# Place rank 0 inside the triangle of workers so even a full mesh has no
# crossing lines. Missing replies occupy slots, not newly invented ranks.
POSITIONS = {
    1: [(290, 90)],
    2: [(95, 90), (485, 90)],
    3: [(290, 54), (90, 250), (490, 250)],
    4: [(290, 184), (83, 52), (497, 52), (290, 316)],
}
ROUTES = {"direct": "Discovered", "silent": "No reply", "relay": "Relay via 0", "unused": "Unused"}
TRANSPORT = {"local": "Local", "tcp": "TCP", "rdma": "RDMA", None: "Undecided"}


@dataclass(frozen=True)
class Link:
    left: int
    right: int
    route: str
    rdma: tuple


def require(condition):
    if not condition:
        raise ValueError("Invalid discovery report")


def layout(report):
    """Allow only validated ranks, flags and known states into the page."""
    neighbors, edges = report["neighbors"], report["edges"]
    require(type(neighbors) is list and type(edges) is list)
    n = 1 + len(neighbors)
    require(n in POSITIONS and type(report["ready"]) is bool)
    labels = ["Rank 0"] + [f"Peer {i}" for i in range(1, n)]
    roles = ["Controller"] + ["No reply"] * (n - 1)
    links = {}
    for slot, peer in enumerate(neighbors, 1):
        rank = peer["rank"] if edges else slot
        require(type(rank) is int and 0 < rank < n and (0, rank) not in links)
        reply = peer["ready"]
        local, remote = peer["local_rdma"], peer["peer_rdma"]
        require(type(reply) is bool and type(local) is bool)
        require((type(remote) is bool if reply else remote is None) and (reply or not edges))
        if edges:
            labels[rank] = f"Rank {rank}"
        if reply:
            roles[rank] = "Worker"
        links[0, rank] = Link(0, rank, "direct" if reply else "silent", (local, remote))

    # The launcher withholds rank assignments after a missing response.
    # Show only controller observations in that case. Never infer a relay.
    if edges:
        pairs = {f"{a}-{b}": (a, b) for a, b in combinations(range(n), 2)}
        for edge in edges:
            a, b = pairs.pop(edge["edge"])
            route, flags = edge["route"], edge["rdma"]
            if route == "direct":
                require(type(flags) is list and len(flags) == 2 and all(type(x) is bool for x in flags))
            else:
                require(a > 0 and route == ("relay" if b == a+1 else "unused") and flags is None)
            link = Link(a, b, route, tuple(flags or (None, None)))
            require(a != 0 or links[a, b] == link)
            links[a, b] = link
        require(not pairs)
    replies = roles.count("Worker")
    require(type(report["nodes"]) is int and report["nodes"] == replies + 1)
    routes = [link.route for link in links.values()]
    expected = ("local" if n == 1 else "incomplete" if not edges
                else "relay" if "relay" in routes else "direct")
    require(report["topology"] == expected)
    mode = report["transport"]
    if report["ready"]:
        require(expected != "incomplete" and (mode == "local" if n == 1 else mode in ("tcp", "rdma")))
        if mode == "rdma":
            require(all(all(link.rdma) for link in links.values() if link.route == "direct"))
    return labels, roles, [links[pair] for pair in sorted(links)], TRANSPORT[mode]


def state(flag):
    return {True: "active", False: "unavailable", None: "unknown"}[flag]


def diagram(labels, roles, links):
    points = POSITIONS[len(labels)]
    height = max(y for _, y in points) + 54 if len(labels) >= 3 else 180
    svg = [f'<svg viewBox="0 0 580 {height}" role="img" aria-label="Fabric discovery map">',
           '<title>Discovered links and planned routes</title>']
    for link in links:
        if link.route == "unused":
            continue
        x, y = points[link.left]
        u, v = points[link.right]
        svg.append(f'<path class="{link.route}" d="M{x} {y}L{u} {v}"/>')
        if link.route == "relay":
            svg.append(f'<g transform="translate({(x+u)/2} {(y+v)/2})"><rect class="bridge" '
                       'x="-34" y="-14" width="68" height="28" rx="14"/>'
                       '<text class="relay" y="6">via 0</text></g>')
            continue
        # Intersect the line with each node rectangle, then clear its border.
        dx, dy = u-x, v-y
        inset = 1/max(abs(dx)/58, abs(dy)/32) + 11/hypot(dx, dy)
        for flag, t in zip(link.rdma, (inset, 1-inset)):
            svg.append(f'<circle class="{state(flag)}" cx="{x+dx*t:.1f}" cy="{y+dy*t:.1f}" r="6"/>')
    for (x, y), name, role in zip(points, labels, roles):
        svg.append(f'<g transform="translate({x} {y})">'
                   f'<rect class="{role.split()[0].lower()}" x="-58" y="-32" width="116" height="64" rx="15"/>'
                   f'<text class="name" y="-1">{name}</text><text y="20">{role}</text></g>')
    return "".join(svg) + "</svg>"


def row(link, labels):
    def endpoint(i, flag):
        detail = "No direct link" if link.route in ("relay", "unused") else f"RDMA {state(flag)}"
        return f'<div>{labels[i]}<small class="{state(flag)}">{detail}</small></div>'

    return (f'<li>{endpoint(link.left, link.rdma[0])}'
            f'<b class="{link.route}">{ROUTES[link.route]}</b>{endpoint(link.right, link.rdma[1])}</li>')


CSS = """
*{box-sizing:border-box}
:root{color-scheme:dark;--mint:#62dfcb;--blue:#8ac5ff;--orange:#ffbd80;--lilac:#cab3ff;
 --soft:#afc0d6;--line:#263b54;font:16px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;
 color:#f5f8fc;background:#080e19}
body{width:min(93%,1120px);margin:clamp(20px,6vh,76px) auto}
header,section,li,footer{display:flex;align-items:center;justify-content:space-between;gap:12px}
header,footer{flex-wrap:wrap}
header{padding-bottom:18px;border-bottom:1px solid var(--line)}
header strong{font-size:1.12rem;letter-spacing:-.035em}
header strong:before{content:"";display:inline-block;width:13px;height:13px;border:3px solid var(--mint);
 border-radius:4px;transform:rotate(45deg);margin:0 14px 0 4px;vertical-align:-1px}
header span,footer,small,figcaption,p{color:var(--soft)}
header span,footer{font-size:.86rem}
h1,h2,p,figure,ul{margin:0}
h1{font-size:clamp(1.9rem,5vw,3.4rem);line-height:1.1;letter-spacing:-.055em;margin:30px 0 12px}
h2{font-size:1.1rem;letter-spacing:-.025em}
section{margin:24px 0;align-items:stretch}
figure,article{border:1px solid var(--line);border-radius:18px;background:#0b1729}
figure{width:56%;display:grid;align-content:center;overflow:hidden;padding:10px 0 20px;
 background:radial-gradient(ellipse at 50% 20%,#13304755,transparent 72%),
 radial-gradient(circle,#30486699 1px,transparent 1px) 0 0/22px 22px,#091628}
svg{width:100%;display:block}
path{fill:none;stroke:currentColor;stroke-width:3}
path.relay,path.silent{stroke-dasharray:7 6}
circle{fill:currentColor;stroke:#091628;stroke-width:2}
rect{stroke-width:1.6}
.controller{fill:#0e363b;stroke:var(--mint)}
.worker{fill:#112e4f;stroke:var(--blue)}
.no{fill:#36251f;stroke:var(--orange);stroke-dasharray:5}
.bridge{fill:#261d43;stroke:var(--lilac)}
text{text-anchor:middle;font-size:16px;fill:var(--soft)}
text.name{font-size:22px;font-weight:650;fill:#f5f8fc}
text.relay{fill:currentColor;font-weight:600}
.active{color:var(--mint)}.direct{color:var(--blue)}.relay{color:var(--lilac)}
.unavailable,.silent{color:var(--orange)}.unknown,.unused{color:var(--soft)}
figcaption{background:#091628;width:fit-content;margin:auto;text-align:center;padding:5px 10px;
 font-size:.82rem;border-radius:10px}
figcaption span{margin:0 4px;white-space:nowrap}
article{width:44%;padding:20px clamp(12px,2vw,24px)}
ul{list-style:none;padding:0;margin-top:12px}
li{border-top:1px solid var(--line);padding:12px 0;gap:4px;font-weight:550}
li:last-child{padding-bottom:0}li div:last-child{text-align:right}
small{display:block;font-size:clamp(.73rem,1.28vw,.84rem);font-weight:400}
b{font-size:.82rem;font-weight:550}
article p{margin-top:12px;font-size:.93rem}
aside{border-left:3px solid var(--mint);padding:0 0 0 16px}
aside strong{color:#fff}
footer{margin-top:26px;padding-top:15px;border-top:1px solid var(--line)}
@media(max-width:850px){section{display:grid}figure,article{width:100%}}
@media(max-width:400px){small{max-width:92px}b{font-size:.75rem}article{padding:12px}}
"""


def render(report):
    labels, roles, links, transport = layout(report)
    replies = roles.count("Worker")
    heading = {"local": "Local controller", "relay": "Controller relay", "direct": "Direct routes",
               "incomplete": "Incomplete discovery"}[report["topology"]]
    badge = "Discovery complete" if report["ready"] else "Setup incomplete"
    status = "active" if report["ready"] else "silent"
    if links:
        summary = f'Worker replies <strong>{replies} / {len(labels)-1}</strong>'
        key = ('<figcaption>RDMA <span class="active">● Active</span>'
               '<span class="unavailable">● Unavailable</span><span>● Unknown</span></figcaption>')
        details = '<ul>' + "".join(row(link, labels) for link in links) + '</ul>'
    else:
        summary, key = "One local rank", ""
        details = '<p>No worker links were selected. The controller can run the solver locally.</p>'
    notes = []
    if report["topology"] == "incomplete":
        notes.append("Peer numbers mark discovery slots. Worker ranks have not been assigned.")
    if report["topology"] == "relay":
        notes.append("Purple dashed routes pass through rank 0. No direct worker link was found on those routes.")
    if not report["ready"]:
        notes.append("Review the local discovery diagnostics before starting a job.")
    if report.get("warnings"):
        notes.append("The local discovery report contains warnings.")
    notices = "".join(f"<p>{s}</p>" for s in notes)
    return f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Discovery map · Fluxwake Fabric</title><style>{CSS}</style></head>
<body><header><strong>Fluxwake Fabric</strong><span>Discovery map &nbsp; / &nbsp; Offline snapshot</span></header>
<main><h1>{heading}</h1>
<p>{summary} &nbsp; · &nbsp; Transport <strong>{transport}</strong> &nbsp; · &nbsp;
<span class="{status}">{badge}</span></p>
<section><figure>{diagram(labels, roles, links)}{key}</figure>
<article><h2>Link endpoints</h2>{details}{notices}</article></section>
<aside><p><strong>Discovery only.</strong> RDMA active describes one endpoint.
Discovery does not test sending or receiving payloads. Run a separate transfer test to verify the data path.</p></aside>
</main><footer><span>Rank 0 controls the session.</span><span>Addresses and identifiers omitted</span></footer>
</body></html>
"""


def discover():
    launcher = Path(__file__).resolve().with_name("fabric")
    process = subprocess.run([sys.executable, "-IB", str(launcher), "discover", "--json"],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=90)
    # The launcher also emits a usable report for an incomplete discovery.
    report = json.loads(process.stdout)
    require(process.returncode == (0 if report["ready"] else 1))
    return report


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--input", type=Path, metavar="FILE", help="Saved fabric discover --json report")
    parser.add_argument("--output", required=True, type=Path, metavar="FILE", help="Standalone HTML file")
    args = parser.parse_args(argv)
    try:
        if args.input and args.output.exists() and args.output.samefile(args.input):
            parser.error("Select an output file distinct from the discovery report.")
        report = json.loads(args.input.read_bytes()) if args.input else discover()
        page = render(report)
        args.output.write_text(page, encoding="utf-8")
    except (OSError, subprocess.SubprocessError, ValueError, TypeError, KeyError, RecursionError):
        parser.exit(1, "Cannot create the map. Check the discovery JSON and output path. "
                       "Select up to three worker links.\n")


if __name__ == "__main__":
    main()
