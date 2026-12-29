"""CPU-only map checks using the launcher's real report builder and synthetic inputs."""
from contextlib import redirect_stderr
from io import StringIO
from itertools import combinations
import json
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from xml.etree import ElementTree

HERE = Path(__file__).resolve().parent
launcher = runpy.run_path(str(HERE / "fabric"))
tool = runpy.run_path(str(HERE / "topology.py"))


def fixture(n, *, mesh=True, silent=None, tcp_peer=None, mode="auto"):
    def ip(i):
        return f"169.254.40.{i}"

    links, offers = [], []
    for r in range(1, n):
        links.append(launcher["Link"](f"en{50+r}", ip(4*r+1), ip(4*r+2), rdma=True))
        offers.append(dict(id=f"{r:032x}", rank=r, ticket="private", mode="auto",
                           peer=links[-1].peer, rdma=r != tcp_peer, cross=[]))
    if mesh:
        for i, (a, b) in enumerate(combinations(offers, 2), 5):
            a["cross"].append((b["id"], ip(i*4+1), ip(i*4+2), True))
            b["cross"].append((a["id"], ip(i*4+2), ip(i*4+1), True))
    if silent:
        offers[silent-1] = None
    # Reverse interface order. Worker rank may not match discovery order.
    return launcher["arrange"](links[::-1], offers[::-1], mode=mode, show=True)[0]


class DiscoveryMapTests(unittest.TestCase):
    def test_one_to_four_ranks(self):
        for n in range(1, 5):
            with self.subTest(nodes=n):
                page = tool["render"](fixture(n))
                svg = ElementTree.fromstring(page[page.index("<svg"):page.index("</svg>")+6])
                self.assertEqual([t.text for t in svg.findall(".//text[@class='name']")],
                                 [f"Rank {i}" for i in range(n)])
                self.assertEqual(len(svg.findall("path")), n*(n-1)//2)
                self.assertEqual(len(svg.findall("circle")), n*(n-1))
                self.assertIn("does not test sending or receiving", page)
                self.assertIn("No worker links" if n == 1 else "Discovered", page)

    def test_asymmetric_rdma_and_out_of_order_ranks(self):
        report = fixture(3, tcp_peer=1)
        self.assertEqual(report["neighbors"][0]["rank"], 2)
        labels, _, links, mode = tool["layout"](report)
        self.assertEqual(mode, "TCP")
        self.assertEqual(links[0].rdma, (True, False))
        html = tool["row"](links[0], labels)
        self.assertLess(html.index("RDMA active"), html.index("Rank 1"))
        self.assertIn("RDMA unavailable", html)
        self.assertIn("Setup incomplete", tool["render"](fixture(3, tcp_peer=1, mode="rdma")))

    def test_no_reply_is_not_a_rank_or_a_relay(self):
        page = tool["render"](fixture(4, silent=2))
        for word in ("Peer 2", "RDMA unknown", "No reply", "Incomplete discovery"):
            self.assertIn(word, page)
        self.assertNotIn("Rank 2", page)
        self.assertNotIn("Relay via 0", page)
        self.assertEqual(page.count("<li>"), 3)

    def test_only_required_worker_edges_use_the_relay(self):
        for n in (3, 4):
            page = tool["render"](fixture(n, mesh=False))
            self.assertEqual(page.count("Relay via 0"), n-2)
            self.assertEqual(page.count("Unused"), n-3)
            self.assertEqual(page.count("<circle "), 2*(n-1))
            self.assertEqual(page.count('<path class="direct"'), n-1)

    def test_no_untrusted_text_identifiers_or_active_content(self):
        report = fixture(4)
        hidden = "private-host</p><script>private</script>"
        report.update(id="c"*32, warnings=[hidden], missing=[hidden], errors=[hidden])
        report["neighbors"][0]["interface"] = hidden
        page = tool["render"](report)
        for word in ("169.254.", "en52", "private", "c"*32, "<script", "href=", "src=", "://"):
            self.assertNotIn(word, page)

    def test_malformed_edges_and_fields_fail_closed(self):
        for bad in ({"edge": "0-1<script>"}, {"rdma": [1, False]}, {"route": "missing"},
                    {"rdma": [False, True]}, {"edge": "0-2"}):
            report = fixture(3)
            report["edges"][0].update(bad)
            with self.assertRaises((KeyError, ValueError)):
                tool["render"](report)

    def test_saved_report_is_offline_and_distinct_from_output(self):
        with tempfile.TemporaryDirectory() as folder, patch("subprocess.run") as runner:
            source, target = Path(folder)/"discovery.json", Path(folder)/"map.html"
            raw = json.dumps(fixture(4))
            source.write_text(raw, encoding="utf-8")
            tool["main"](["--input", str(source), "--output", str(target)])
            self.assertIn("Rank 3", target.read_text(encoding="utf-8"))
            with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
                tool["main"](["--input", str(source), "--output", str(source)])
            runner.assert_not_called()
            self.assertEqual(source.read_text(encoding="utf-8"), raw)

    def test_sibling_launcher_complete_and_incomplete_reports(self):
        with tempfile.TemporaryDirectory() as folder, patch("subprocess.run") as runner:
            target = Path(folder)/"map.html"
            for status in (0, 1):
                report = fixture(2, silent=status)
                runner.return_value = subprocess.CompletedProcess([], status, json.dumps(report).encode())
                tool["main"](["--output", str(target)])
                self.assertEqual(runner.call_args.args[0][-3:], [str(HERE/"fabric"), "discover", "--json"])
                self.assertEqual(target.read_text(encoding="utf-8"), tool["render"](report))


if __name__ == "__main__":
    unittest.main()
