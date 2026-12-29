"""CPU-only launcher checks. Only the loopback tests open IP sockets."""
import contextlib
import io
import json
from dataclasses import replace
from pathlib import Path
import runpy
import socket
from concurrent.futures import ThreadPoolExecutor
import threading
import unittest
from unittest.mock import patch

F = runpy.run_path(str(Path(__file__).with_name("fabric")))
ARGS = F["parser"]()


def cli(line):
    return ARGS.parse_args(line.split())


def endpoint(n):
    return f"169.254.40.{n}"


def triangle(rank):
    # Three distinct synthetic /30s. The worker-to-controller edge comes first.
    ordered = (((1, 2), (5, 6)), ((2, 1), (9, 10)), ((6, 5), (10, 9)))
    return [F["Link"](f"en{i}", endpoint(a), endpoint(b), rdma=True) for i, (a, b) in enumerate(ordered[rank])]


MAP = ";".join(f"{a}-{b}={endpoint(x)},{endpoint(y)}"
               for a, b, x, y in [(0, 1, 1, 2), (0, 2, 5, 6), (1, 2, 9, 10)])


class SelectionTests(unittest.TestCase):
    def setUp(self):
        lines = [
            (1, 1, "0xfffffffc", "active"),
            (2, 4, "0xfffffffe", "active"),
            (3, 9, "0xffffff00", "active"),
            (4, 17, "0xfffffffc", "inactive"),
        ]
        self.raw = "".join(f"en{i}: flags=8863<UP,RUNNING> mtu 1500\n"
                           f"    inet {endpoint(n)} netmask {mask}\n    status: {state}\n"
                           for i, n, mask, state in lines)
        self.available = F["inventory"](self.raw)

    def test_infer_only_unique_direct_peers(self):
        self.assertEqual(len(self.available), 3)
        links = F["select_links"](["en1", endpoint(4)], False, self.available)
        self.assertEqual([link.peer for link in links], [endpoint(2), endpoint(5)])
        pinned = f"{endpoint(9)},{endpoint(10)}"
        self.assertEqual(F["select_links"]([pinned], False, self.available)[0].peer, endpoint(10))

    def test_reject_ambiguous_and_unsafe_endpoints(self):
        for trust in (["en3"], ["en4"], ["en1", "en1"], ["en1,en2"],
                      ["en1,"+endpoint(3)], ["en3,"+endpoint(1)], ["en3,"+endpoint(255)],
                      ["en3,0.0.0.0"], ["en3,224.0.0.1"], ["en3,example.org"]):
            with self.subTest(trust=trust), self.assertRaises(ValueError):
                F["select_links"](trust, False, self.available)
        with self.assertRaises(ValueError):
            F["select_links"](["en1"], True, self.available)

    def test_only_active_physical_thunderbolt_ports_and_matching_gids(self):
        fixture = {
            "networksetup": "Hardware Port: Thunderbolt 1\nDevice: en1\n\n"
                            "Hardware Port: Thunderbolt 2\nDevice: en2\n\n"
                            "Hardware Port: Wi-Fi\nDevice: en3\n\n"
                            "Hardware Port: Thunderbolt 3\nDevice: en4\n\n"
                            "Hardware Port: Thunderbolt Bridge\nDevice: bridge0\n",
            "ibv_devices": "device\nrdma_en1\nrdma_en2\nrdma_en3\nrdma_en4\n",
            "ibv_devinfo": ("hca_id: rdma_en1\n state: PORT_ACTIVE (4)\n GID[ 0]: ::ffff:"+endpoint(1)+
                            "\nhca_id: rdma_en2\n state: PORT_DOWN (1)\n GID[ 1]: ::ffff:"+endpoint(4)+
                            "\nhca_id: rdma_en3\n state: PORT_ACTIVE (4)\n GID[ 2]: ::ffff:"+endpoint(9)),
            "ifconfig": self.raw,
        }
        def commands(*args):
            return fixture[Path(args[0]).name]
        with patch.dict(F["hardware"].__globals__, local_output=commands):
            links = F["select_links"]([], False)
            self.assertEqual([(v.name, v.rdma) for v in links], [("en1", True), ("en2", False)])
            fixture["ibv_devinfo"] = fixture["ibv_devinfo"].replace(endpoint(1), endpoint(77))
            self.assertFalse(any(v.rdma for v in F["select_links"]([], False)))
            fixture["networksetup"] = ""
            self.assertEqual(F["select_links"]([], False), [])

    def test_wide_subnets_accept_only_cable_peers(self):
        for mask in ("0xffffff00", "0xffff0000"):
            entries = F["inventory"](self.raw.replace("0xffffff00", mask))
            wide = [(replace(link, thunderbolt=link.name == "en3"), net) for link, net in entries]
            link, = F["select_links"]([], False, wide)
            self.assertFalse(link.peer)
            self.assertTrue(link.accepts(endpoint(12)))
            for bad in (link.local, "172.31.0.1", "224.0.0.1", "169.254.255.255"):
                self.assertFalse(link.accepts(bad))
            self.assertFalse(replace(link, thunderbolt=False).accepts(endpoint(12)))

    def test_doctor_redacts_addresses_by_default(self):
        out = io.StringIO()
        def commands(*cmd):
            return self.raw if cmd[0].endswith("ifconfig") else ""
        with patch.dict(F["doctor"].__globals__, local_output=commands), contextlib.redirect_stdout(out):
            F["doctor"](False)
        self.assertIn("en1 /30", out.getvalue())
        self.assertNotIn(endpoint(1), out.getvalue())


def graph(n=4, cross=()):
    links = [F["Link"](f"en{i}", endpoint(4*i+1), endpoint(4*i+2), rdma=True) for i in range(n-1)]
    workers = [dict(id=str(i+1)*32, ticket=chr(97+i)*32, rank=0, mode="auto", rdma=True,
                    peer=link.peer, cross=[]) for i, link in enumerate(links)]
    for i, (a, b) in enumerate(cross):
        x, y = endpoint(4*i+13), endpoint(4*i+14)
        workers[a-1]["cross"].append([workers[b-1]["id"], x, y, True])
        workers[b-1]["cross"].append([workers[a-1]["id"], y, x, True])
    return links, workers


class TopologyTests(unittest.TestCase):
    def test_every_supported_topology(self):
        from itertools import combinations
        for n in (1, 2, 3, 4):
            possible = list(combinations(range(1, n), 2))
            for count in range(len(possible)+1):
                for extra in combinations(possible, count):
                    with self.subTest(n=n, extra=extra):
                        links, offers = graph(n, extra)
                        report, ordered, encoded, tickets = F["arrange"](links, offers)
                        self.assertTrue(report["ready"])
                        self.assertEqual(report["nodes"], n)
                        self.assertEqual(report["topology"], "local" if n == 1 else
                                         "direct" if count >= n-2 else "relay")
                        self.assertEqual(len(ordered), n-1)
                        self.assertEqual(len(tickets), n-1)
                        self.assertNotIn("169.254.", json.dumps(report))
                        if n > 1:
                            self.assertEqual(report["transport"], "rdma")
                            self.assertEqual(len(F["mesh"](n, encoded)), n-1+count)
                            self.assertEqual(sum(e["route"] == "relay" for e in report["edges"]), max(0, n-count-2))
                            self.assertIn("169.254.", json.dumps(F["arrange"](links, offers, show=True)[0]))
                            for rank in range(n):
                                endpoints = F["mesh"](n, encoded)
                                cables = [F["Link"](f"en{i}", *(p if a == rank else p[::-1]), rdma=True)
                                          for i, ((a,b),p) in enumerate(endpoints.items()) if rank in (a,b)]
                                cmd = f"worker --rank {rank}" if rank else "demo fluid"
                                args = cli(f"{cmd} --nodes {n} --transport rdma --session 17 --links {encoded} --trust en0")
                                self.assertEqual(F["plan"](args, cables)["rank"], rank)

    def test_rank_order_and_reciprocity(self):
        links, offers = graph(4, [(1, 2), (1, 3)])
        report, _, _, _ = F["arrange"](links, offers)
        self.assertEqual(report["neighbors"][0]["rank"], 2)
        self.assertEqual(report["missing"], ["1-3"])
        offers[0]["rank"] = 1
        self.assertEqual(F["arrange"](links, offers)[0]["topology"], "relay")
        offers[1]["rank"] = 1
        self.assertFalse(F["arrange"](links, offers)[0]["ready"])
        links, offers = graph(3, [(1, 2)])
        offers[0]["cross"][0][1] = endpoint(89)
        report = F["arrange"](links, offers)[0]
        self.assertEqual(report["topology"], "relay")
        self.assertTrue(report["warnings"])

    def test_missing_and_extra_workers_never_shrink_a_run(self):
        self.assertFalse(F["arrange"](*graph(5))[0]["ready"])
        self.assertFalse(F["arrange"](*graph(2), requested=4)[0]["ready"])
        links, offers = graph()
        offers[0] = None
        report = F["arrange"](links, offers)[0]
        self.assertFalse(report["ready"])
        self.assertEqual(report["missing"], ["en0"])
        self.assertEqual(report["nodes"], 3)
        self.assertIsNone(report["neighbors"][0]["peer_rdma"])
        offers[0] = offers[1]
        self.assertFalse(F["arrange"](links, offers)[0]["ready"])

    def test_explicit_count_can_select_only_the_unique_reply_set(self):
        for count in (2, 3, 4):
            links, offers = graph(count+1)
            quiet = links[0]
            offers[0] = None
            report, selected, encoded, tickets = F["arrange"](links, offers, requested=count)
            self.assertTrue(report["ready"])
            self.assertEqual(report["nodes"], count)
            self.assertEqual(report["unanswered"], [quiet.name])
            self.assertIn(quiet.name, report["missing"])
            self.assertTrue(any(quiet.name in text for text in report["warnings"]))
            self.assertEqual(selected, links[1:])
            self.assertEqual(tickets, [o["ticket"] for o in offers[1:]])
            self.assertNotIn(quiet.local+",", encoded)
            self.assertEqual(len(report["neighbors"]), count-1)
            self.assertFalse(F["arrange"](links, offers)[0]["ready"])
            self.assertFalse(F["arrange"](links, offers, requested=count, explicit_links=True)[0]["ready"])
        links, offers = graph(4)
        self.assertFalse(F["arrange"](links, offers, requested=2)[0]["ready"])
        self.assertFalse(F["arrange"](links, offers, requested=3)[0]["ready"])
        offers[0] = None
        offers[1] = offers[2]
        self.assertFalse(F["arrange"](links, offers, requested=3)[0]["ready"])

    def test_context_controls_partial_response_policy(self):
        links, offers = graph(3)
        offers[1] = None
        launches = []
        def start(job, selected, tickets):
            launches.append((job, selected, tickets))
        with patch.dict(F["plan"].__globals__, survey=lambda *x: offers, coordinate=start), \
             contextlib.redirect_stderr(io.StringIO()):
            F["plan"](cli("probe --nodes 2"), links)
            F["plan"](cli("demo fluid --nodes 2"), links)
            for mode in ("", "--nodes auto", "--nodes 2 --trust en0 --trust en1", "--nodes 3"):
                with self.subTest(mode=mode), self.assertRaises(ValueError):
                    F["plan"](cli("demo fluid "+mode), links)
        self.assertEqual(len(launches), 2)
        for job, selected, tickets in launches:
            self.assertEqual(job["nodes"], 2)
            self.assertEqual(selected, links[:1])
            self.assertEqual(tickets, [offers[0]["ticket"]])

    def test_transport_requires_all_endpoints(self):
        for blocked in ("local", "remote", "adjacent", "policy"):
            links, offers = graph(3, [(1, 2)])
            if blocked == "local":
                links[1] = replace(links[1], rdma=False)
            if blocked == "remote":
                offers[0]["rdma"] = False
            if blocked == "adjacent":
                offers[0]["cross"][0][3] = False
            if blocked == "policy":
                offers[1]["mode"] = "tcp"
            report = F["arrange"](links, offers)[0]
            self.assertEqual(report["transport"], "tcp")
            self.assertTrue(report["warnings"])
            self.assertFalse(F["arrange"](links, offers, mode="rdma")[0]["ready"])
            offers[0]["mode"] = "rdma"
            self.assertFalse(F["arrange"](links, offers)[0]["ready"])

    def test_strict_advertisement_schema(self):
        _, offers = graph(3, [(1, 2)])
        msg = dict(offers[0], v=F["PROTO"], nonce="a"*32)
        del msg["peer"]
        def decode(x):
            return F["decode_offer"](json.dumps(x).encode(), msg["nonce"])
        self.assertEqual(decode(msg), msg)
        for extra in (dict(ticket="x"), dict(nonce="0"*32), dict(cmd="extra"), dict(rank=True),
                      dict(mode="other"), dict(rdma=1), dict(cross=[["", "name", "", True]])):
            with self.subTest(extra=extra), self.assertRaises(ValueError):
                decode({**msg, **extra})

    def test_probe_is_a_fixed_cpu_only_workload(self):
        links, offers = graph(3, [(1, 2)])
        a = cli("probe --nodes auto")
        with patch.dict(F["plan"].__globals__, survey=lambda *x: offers, coordinate=lambda *x: None):
            job = F["plan"](a, links)
        self.assertEqual((job["size"], job["steps"], job["probe"]), (48, 8, True))
        argv = F["native_args"](job, a)
        self.assertIn("--probe", argv)
        self.assertIn("--headless", argv)
        self.assertNotIn("--output", argv)


class LaunchTests(unittest.TestCase):
    def test_single_machine_has_no_network_setup(self):
        args = cli("demo fluid --nodes 1 --interactive --steps 0 --size 96")
        job = F["plan"](args, [])
        argv = F["native_args"](job, args)
        self.assertIn("--interactive", argv)
        self.assertNotIn("--links", argv)
        self.assertGreater(job["session"], 0)
        with self.assertRaises(ValueError):
            F["plan"](cli("demo fluid --nodes 1 --steps 0"), [])

    def test_local_rate_and_checkpoints(self):
        args = cli("demo fluid --nodes 1 --hz 0 --checkpoint-every 20 --output new --resume prior")
        job = F["plan"](args, [])
        argv = F["native_args"](job, args)
        for switch, value in (("--hz", "0"), ("--checkpoint-every", "20"),
                              ("--resume", str(Path("prior").absolute())), ("--output", str(Path("new").absolute()))):
            self.assertEqual(argv[argv.index(switch)+1], value)
        for option in ("hz", "checkpoint_every", "resume", "output"):
            self.assertNotIn(option, job)
        for options in ("--hz -1", "--hz 241", "--checkpoint-every 3", "--checkpoint-every 0 --output dir"):
            with self.subTest(options=options), self.assertRaises(ValueError):
                F["plan"](cli("demo fluid "+options), [])

    def test_export_frames_requires_local_headless_output(self):
        a = cli("demo fluid --export-frames --headless --steps 6 --output frame --nodes 1")
        job = F["plan"](a, [])
        self.assertNotIn("export_frames", job)
        self.assertIn("--export-frames", F["native_args"](job, a))
        for params in ("--output dir", "--headless", "--headless --output dir --steps 5"):
            with self.subTest(params=params), self.assertRaises(ValueError):
                F["plan"](cli("demo fluid --nodes 1 --export-frames "+params), [])

    def test_trace_stays_local_and_requires_headless_output(self):
        a = cli("demo fluid --trace --headless --steps 1 --output trace --nodes 1")
        job = F["plan"](a, [])
        self.assertNotIn("trace", job)
        self.assertIn("--trace", F["native_args"](job, a))
        self.assertNotIn("--trace", F["native_args"]({**job, "rank": 1}, cli("worker")))
        for options in ("", "--output x", "--headless"):
            with self.subTest(options=options), self.assertRaises(ValueError):
                F["plan"](cli("demo fluid --nodes 1 --trace "+options), [])
        for command in ("worker --trace", "probe --trace", "demo fluid --trace --export-frames"):
            with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                cli(command)

    def test_manual_triangle_with_no_rendezvous(self):
        for rank in range(3):
            base = f"worker --rank {rank}" if rank else "demo fluid --scripted"
            args = cli(f"{base} --nodes 3 --trust en0 --trust en1 --links {MAP} --session 9 --transport rdma --verify")
            job = F["plan"](args, triangle(rank))
            self.assertEqual(job["rank"], rank)
            argv = F["native_args"](job, args)
            self.assertIn("--verify", argv)
            self.assertEqual("--headless" in argv, rank != 0)
            self.assertEqual("--scripted" in argv, rank == 0)
            self.assertEqual(argv[argv.index("--links")+1], MAP)

    def test_worker_accepts_only_fixed_schema_and_trusted_edges(self):
        good = dict(rank=1, nodes=3, port=9000, session=9, size=192, steps=600, verify=True,
                    transport="rdma", links=MAP, probe=False)
        args = cli("worker --transport rdma --verify")
        F["approve"](good, args, triangle(1))
        for changes in (dict(output="somewhere"), dict(cmd="anything"), dict(binary="other"),
                        dict(probe=True), dict(probe=0), dict(export_frames=True), dict(trace=True), dict(hz=60), dict(resume="other"), dict(checkpoint_every=100),
                        dict(verify=1), dict(rank=True), dict(rank=2), dict(session=0),
                        dict(session=2**64), dict(nodes=4), dict(port=9001), dict(steps=5_400_001),
                        dict(steps=0), dict(size=193), dict(size=432), dict(transport="tcp"),
                        dict(verify=False), dict(links=MAP.replace(endpoint(9), endpoint(13))),
                        dict(links=MAP+";--output=other"), dict(links=MAP[::-1])):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                F["approve"]({**good, **changes}, args, triangle(1))

    def test_worker_locally_limits_size_duration_and_output(self):
        args = cli("worker --size 96 --steps 0 --output local")
        job = dict(rank=2, nodes=3, port=9000, session=42, size=96, steps=0,
                   verify=False, transport="tcp", links=MAP, probe=False)
        F["approve"](job, args, triangle(2))
        argv = F["native_args"](job, args)
        self.assertIn("--headless", argv)
        self.assertNotIn("--interactive", argv)
        self.assertEqual(argv[-1], str(Path("local").absolute()))
        for changes in (dict(size=192), dict(steps=600)):
            with self.assertRaises(ValueError):
                F["approve"]({**job, **changes}, args, triangle(2))

    def test_reject_long_or_truncated_frames(self):
        for text in (b"x"*768+b"\n", b"partial"):
            a, b = socket.socketpair()
            with a, b:
                a.sendall(text)
                a.shutdown(socket.SHUT_WR)
                with self.assertRaises(ValueError):
                    F["receive"](b)

    def test_udp_discovery_and_tcp_start_on_loopback(self):
        # A real control round trip. Never load a GPU device or run a child process.
        links = F["select_links"]([], True)
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as reserve:
            reserve.bind(("127.0.0.1", 0))
            port = reserve.getsockname()[1]
        if port > 65529:
            port -= 10
        ready = threading.Event()
        args = cli(f"worker --loopback --timeout 5 --port {port} --output local")
        host = cli(f"demo fluid --loopback --nodes 2 --timeout 3 --port {port} --steps 7 --verify --scripted")
        with ThreadPoolExecutor(max_workers=1) as pool:
            task = pool.submit(F["wait_job"], args, links, ready.set)
            self.assertTrue(ready.wait(timeout=2))
            offers = F["survey"](links, port, 2)
            report, _, encoded, _ = F["arrange"](links, offers)
            self.assertEqual(encoded, "0-1=127.0.0.1,127.0.0.1")
            self.assertEqual(report["transport"], "tcp")
            self.assertFalse(F["arrange"](links, offers, mode="rdma")[0]["ready"])
            self.assertFalse(task.done())
            root = F["plan"](host, links)
            worker = task.result(timeout=2)
        self.assertEqual(worker, {**root, "rank": 1})
        self.assertEqual(root["steps"], 7)
        self.assertTrue(worker["verify"])
        self.assertIn("--headless", F["native_args"](worker, args))
        self.assertNotIn("--scripted", F["native_args"](worker, args))


if __name__ == "__main__":
    unittest.main()
