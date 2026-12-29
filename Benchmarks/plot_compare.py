#!/usr/bin/env python3
"""Rebuild the EN/ZH comparison diagrams from the published data and the Fluid Lab layout."""
import argparse
from html import escape
import json
import math
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "docs" / "assets"
DATA = ROOT / "Benchmarks" / "data"
FG, MUTED, LINE, PANEL = "#f2f7ff", "#adc3da", "#2d425b", "#122237"
MINT, PURPLE, GOLD, SKY = "#66e7ce", "#c5aaff", "#ffc384", "#76baff"
DARK = "#09131f"


class Art:
    def __init__(self, zh, number, title, description, height):
        self.zh = zh
        self.parts = []
        self.add(f'<svg xmlns="http://www.w3.org/2000/svg" width="1120" height="{height}" '
                 f'viewBox="0 0 1120 {height}" role="img" aria-labelledby="title desc" '
                 f'lang="{"zh-CN" if zh else "en"}">')
        self.add(f'<title id="title">{escape(self.t(*title))}</title>')
        self.add(f'<desc id="desc">{escape(self.t(*description))}</desc>')
        self.add('''<defs>
<linearGradient id="bg" x2="1" y2="1"><stop stop-color="#0e1c2c"/><stop offset="1" stop-color="#09111d"/></linearGradient>
<linearGradient id="wave"><stop stop-color="#e9ab79"/><stop offset=".48" stop-color="#b996ea"/><stop offset="1" stop-color="#5fdac6"/></linearGradient>
<radialGradient id="light"><stop stop-color="#f8fffd"/><stop offset=".4" stop-color="#8cf8e4"/><stop offset="1" stop-color="#4c9eab" stop-opacity="0"/></radialGradient>
<style>text{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI","PingFang SC","Noto Sans CJK SC",Arial,sans-serif;font-variant-numeric:tabular-nums}</style>
</defs>''')
        self.rect(1, 1, 1118, height-2, 'url(#bg)', LINE, 23)
        self.text(42, 46, "FLUXWAKE   /   FABRIC", 17, MINT, 700, spacing=2)
        self.text(1077, 46, f"0{number}    /    04", 17, MUTED, 650, "end", 1)
        self.text(40, 103, self.t(*title), 40, FG, 690)

    def t(self, en, cn):
        return cn if self.zh else en

    def add(self, s):
        self.parts.append(s)

    def text(self, x, y, txt, size=21, color=FG, weight=500, anchor="start", spacing=0):
        self.add(f'<text x="{x}" y="{y}" font-size="{size}" font-weight="{weight}" '
                 f'fill="{color}" text-anchor="{anchor}" letter-spacing="{spacing}">{escape(str(txt))}</text>')

    def rect(self, x, y, w, h, fill, stroke="none", radius=8, alpha=1):
        self.add(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{radius}" '
                 f'fill="{fill}" stroke="{stroke}" opacity="{alpha}"/>')

    def path(self, d, color, width=2, fill="none", alpha=1):
        self.add(f'<path d="{d}" stroke="{color}" stroke-width="{width}" fill="{fill}" '
                 f'opacity="{alpha}" stroke-linecap="round" stroke-linejoin="round"/>')

    def arrow(self, x, y, end, color, width=2.6):
        k = 1 if end > x else -1
        self.path(f'M{x} {y}H{end}m{-9*k} -6l{9*k} 6l{-9*k} 6', color, width)

    def label(self, x, y, text, tint, size=19):
        self.text(x, y, text, size, tint, 650, "middle")

    def finish(self):
        return "\n".join([*self.parts, "</svg>", ""])


def workloads(zh):
    a = Art(zh, 1, ("Three Macs. What do they share?", "同样三台 Mac，协作方式有什么不同？"),
            ("Independent tasks return separate results. EXO splits a model. An MLX sum combines arrays. Fluid Lab exchanges the faces of a grid.",
             "独立任务分别返回结果。EXO 拆分模型。MLX 可汇总数组。Fluid Lab 交换网格边界。"), 712)
    t = a.t
    for i, x in enumerate([380, 539, 698]):
        a.label(x, 153, f"MAC   {i+1}", MUTED, 17)
    a.text(43, 153, t("EXAMPLE", "示例"), 17, MUTED, 660, spacing=1)
    a.text(846, 153, t("RESULT", "共同得到"), 17, MUTED, 660, spacing=1)
    rows = [
        (GOLD, t("Task queue", "任务队列"), t("Independent jobs", "彼此独立的作业"),
         t("Three outputs", "三份结果"), t("Finish separately", "各自完成即可")),
        (PURPLE, "EXO", t("Tensor parallelism", "张量并行示例"),
         t("One response", "一次模型回答"), t("Combine partials", "协作完成推理")),
        (SKY, "MLX + JACCL", t("An all-sum", "数组集体求和"),
         t("6 on each Mac", "每台都得到 6"), t("1 + 2 + 3", "1 + 2 + 3")),
        (MINT, "Fluxwake Fabric", t("Fluid Lab", "三维声场示例"),
         t("One field", "同一个物理场"), t("Exchange faces", "逐步交换边界"))
    ]
    for i, (color, tool, sub, out, hint) in enumerate(rows):
        y = 222 + i*125
        a.rect(24, y-51, 1072, 111, "#112e34" if i == 3 else PANEL, "#246056" if i == 3 else LINE, 15)
        a.rect(42, y-21, 4, 53, color, radius=2)
        a.text(61, y, tool, 26, color, 680)
        a.text(61, y+31, sub, 20, MUTED)
        a.arrow(773, y+5, 816, MUTED)
        a.text(846, y, out, 24, FG, 660)
        a.text(846, y+31, hint, 20, MUTED)
        for j, x in enumerate([380, 539, 698]):
            a.rect(x-57, y-31, 114, 73, DARK, "#435873", 10)
            if i == 0:
                a.path(f'M{x-37} {y-15}h22l9 9v32h-31z', color, 1.8, "#362c29")
                a.path(f'M{x-15} {y-15}v10h9M{x-30} {y+6}h16m-16 8h12', color, 1.8)
                a.label(x+21, y+15, "ABC"[j], color, 27)
            if i == 1:
                for r in range(3):
                    for c in range(6):
                        a.rect(x-43+c*15, y-16+r*15, 12, 12, color if c//2 == j else "#334059", radius=2)
            if i == 2:
                a.label(x, y+16, str(j+1), SKY, 33)
            if i == 3:
                a.rect(x-50, y-23, 100, 56, "#143240", radius=4)
                for k in range(1, 10):
                    a.path(f'M{x-50+k*10} {y-23}v56', "#305262", 1)
                for k in range(1, 6):
                    a.path(f'M{x-50} {y-23+k*9}h100', "#305262", 1)
                for line in range(4):
                    pts = [(x-50+k, round(y-3+6*line+13*math.sin((j*100+k)*math.pi/94+.35), 1))
                           for k in range(0,101,4)]
                    a.path('M'+' '.join(f'{u} {v}' for u,v in pts), MINT, 2.4, alpha=1-line*.18)
                for k in [-50,46]:
                    a.rect(x+k, y-23, 4, 56, MINT, radius=1, alpha=.84)
        for x in [459,618]:
            if i == 1:
                a.arrow(x-15, y-2, x+15, color, 2)
                a.arrow(x+15, y+13, x-15, color, 2)
            if i == 2:
                a.label(x, y+15, "+", color, 30)
            if i == 3:
                a.arrow(x+16, y-4, x-16, MINT, 2.5)
                a.arrow(x-16, y+16, x+16, GOLD, 2.5)
    a.text(42, 688, t("One pattern per row. The same tools can support other patterns.", "每行选一种典型用法。同一工具还可以支持其他协作方式。"), 19, MUTED)
    return a.finish()


def stacks(zh):
    a = Art(zh, 2, ("Two paths to the same Thunderbolt cable", "同一条雷电线，两种开发路径"),
            ("Example stacks for distributed model inference and a custom Metal simulation on Apple silicon.",
             "Apple 芯片上，分布式模型推理和自定义 Metal 仿真的两种软件组合。"), 666)
    t = a.t
    for x, color, heading, rows in [
        (42, PURPLE, t("INFERENCE", "模型推理"), [
            ("EXO", t("Place model shards and serve requests", "放置模型分片，处理推理请求")),
            ("MLX", t("Compute with arrays", "以数组为单位计算")),
            ("JACCL", t("Send, receive or reduce arrays", "收发数据，执行集合通信"))]),
        (574, MINT, t("SIMULATION", "数值仿真"), [
            ("Fluid Lab", t("Partition and update a pressure field", "划分并推进同一个三维声场")),
            ("MetalCore", t("Allocate shared buffers and run kernels", "管理共享缓冲，调度 Metal 内核")),
            ("ClusterMemoryBus", t("Transfer slices and check completion", "按片传输，确认接收完成"))])
    ]:
        a.text(x+4, 154, heading, 18, color, 700, spacing=1.5)
        for j,(name,caption) in enumerate(rows):
            y = 175 + j*108
            a.rect(x, y, 504, 87, "#1b2039" if x == 42 else "#102d34", LINE, 13)
            a.text(x+24, y+35, name, 26, color, 680)
            a.text(x+24, y+65, caption, 20, FG)
            a.path(f'M{x+252} {y+87}v19m-6 -7l6 7l6 -7',color,2)
    a.rect(42,499,1036,93,PANEL, "#465775",14)
    a.path("M560 518V574",LINE,2)
    for x,h,d in [(300,"Metal",t("GPU compute on each Mac","每台 Mac 上的 GPU 计算")),
                  (820,t("Thunderbolt 5 RDMA","雷电 5 RDMA"),t("macOS verbs between Macs","macOS 提供跨机通信接口"))]:
        a.label(x,536,h,FG,24)
        a.label(x,566,d,MUTED,19)
    a.text(44,635,t("Example RDMA configurations. Fluid Lab also supports TCP. JACCL can run independently of MLX.",
                    "图示为使用 RDMA 时的典型组合。Fluid Lab 也能走 TCP。JACCL 可脱离 MLX 独立使用。"),19,MUTED)
    return a.finish()


def faces(zh):
    a = Art(zh, 3, ("What leaves the middle Mac in one step?", "每推进一步，中间这台 Mac 发出多少边界数据？"),
            ("Three equal slabs. Rank 1 sends one pressure plane to rank 0 and one velocity plane to rank 2.",
             "三等分网格。节点 1 给节点 0 发一层压力，给节点 2 发一层法向速度。"), 692)
    t = a.t
    n = 384
    plane = n*n*4
    state = plane*(n//2)*4
    a.text(43, 146, t("Fluid Lab   /   384 × 384 × 576 cells   /   3 equal partitions   /   Direct links",
                      "Fluid Lab   /   384 × 384 × 576 个网格单元   /   三等分   /   三机直连"), 21, MUTED)
    for i,x in enumerate((54,421,788)):
        y = 249
        edge = "#6691ae" if i == 1 else "#405b76"
        a.path(f"M{x} {y}l58 -33h214v130l-58 33h-214Z",edge,2,"#122b40")
        a.path(f"M{x} {y}l58 -33h214l-58 33Z",edge,1.5,"#23445a")
        a.path(f"M{x} {y}h214v130h-214Z",edge,1.5,"#1b374d")
        for k in range(1,9):
            a.path(f"M{x+k*23} {y+130}v-130l58 -33",edge,1,alpha=.5)
        for k in range(1,6):
            a.path(f"M{x} {y+k*22}h214l58 -33",edge,1,alpha=.55)
        for k in range(4):
            pts = [(x+j, round(y+47+k*12+21*math.sin((i*214+j)*math.pi/114),1)) for j in range(0,215,2)]
            a.path('M'+' '.join(f'{u} {v}' for u,v in pts), SKY, 2.5, alpha=.84-k*.13)
        a.label(x+115,414, f"MAC   {i+1}",FG if i == 1 else MUTED,20)
    for x,c,dx,kind,dirn in [(421,MINT,355,t("1   Pressure","1   压力"),-1),
                              (635,GOLD,759,t("2   Normal velocity","2   法向速度"),1)]:
        a.path(f'M{x} 249l58 -33v130l-58 33Z', c,2.5,c,.62)
        for k in range(1,6):
            a.path(f'M{x} {249+k*22}l58 -33',c,1.5)
        a.label(dx,199,kind,c,20)
        a.arrow(dx-53*dirn,302,dx+53*dirn,c,4)
        a.label(dx,343,f"{plane//1024} KiB",c,18)
    for i, (value, title, hint) in enumerate([
        (f"{state//2**20} MiB",t("State on Mac 2","中间节点的物理量"),"384 × 384 × 192 × 16 B"),
        (f"{plane*2/2**20:.3f} MiB",t("Outgoing halos","发出的两层边界"),"2 × 384 × 384 × 4 B"),
        (f"{200*plane/state:.2f}%",t("Halos / state","边界占本地数据的比例"), t("Two sends per step","每步各向一侧发送一次"))]):
        x = 40 + 350*i
        a.rect(x,442,338,139,PANEL,LINE,14)
        a.text(x+20,475,title,20,MUTED,600)
        a.text(x+20,525,value,39,MINT if i else FG,670)
        a.text(x+20,559,hint,19,FG)
    a.text(43,624,t("Logical FP32 state per cell = pressure + three velocity components. Faces travel in two phases.",
                    "每个单元保存 FP32 压力和三个速度分量。压力和法向速度分两个阶段发送。"),20,FG)
    a.text(43,657,t("Outgoing halo bytes only. Excludes receives, preview, commands, framing and snapshots.",
                    "只统计该节点发出的边界数据。接收、预览、指令、协议开销与快照另计。"),19,MUTED)
    return a.finish()


def evidence(zh):
    a = Art(zh, 4, ("Two Macs. Three transport paths.", "两台 Mac，三种传输路径的实测"),
            ("JACCL has the lowest 4 KiB echo median and the highest 64 MiB echo and affine throughput.",
             "JACCL 在 4 KiB 回显中的往返中位耗时最短，64 MiB 回显和仿射变换吞吐也最高。"), 625)
    t = a.t
    data = json.loads((DATA/"summary.json").read_text())
    samples = {(d["workload"],d["bytes"],d["transport"]):d for d in data}
    a.text(42,146,t("Two M5 Max Mac Studios   /   Thunderbolt 5   /   100 timed round trips per bar",
                    "两台 M5 Max Mac Studio   /   同一条雷电 5 链路   /   每条柱形汇总 100 次往返"),21,MUTED)
    for j,(op,size,title,metric,limit) in enumerate([
        ("echo",4096,t("4 KiB echo","4 KiB 回显"),t("P50 RTT · µs   ↓","往返中位数 · µs   ↓"),500),
        ("echo",2**26,t("64 MiB echo","64 MiB 回显"),t("Payload · GB/s   ↑","有效吞吐 · GB/s   ↑"),10),
        ("affine",2**26,t("64 MiB affine","64 MiB 仿射变换"),t("Payload · GB/s   ↑","有效吞吐 · GB/s   ↑"),10)]):
        x = 34 + 355*j
        a.rect(x,178,340,316,PANEL,LINE,16)
        a.text(x+20,218,title,26,FG,650)
        a.text(x+20,250,metric,20,MUTED)
        for i,(key,label,color) in enumerate([
            ("tcp","Fabric TCP",SKY),("rdma","Fabric RDMA",MINT),("jaccl","JACCL",PURPLE)]):
            row = samples[op,size,key]
            v = row["GBps"] if j else row["p50_ms"]*1000
            if row["count"] != 100 or not 0 < v <= limit:
                raise ValueError("Recheck transport caption or chart scale")
            y = 298 + i*67
            a.text(x+20,y,label,20,FG,550)
            a.text(x+320,y,f"{v:.3f}",22,color,680,"end")
            a.rect(x+20,y+12,300,14,DARK,radius=5)
            a.rect(x+20,y+12,round(300*v/limit,3),14,color,radius=5)
    a.text(42,536,t("Echo sends bytes back unchanged. Affine adds a Metal pass on the remote GPU.",
                    "回显原样返回数据。仿射变换在对端多执行一次 Metal 计算。"),20,FG)
    a.text(42,573,t("Each bar measures one point-to-point path. EXO and model inference were outside this test.",
                    "这里只测点对点往返。测试没有运行 EXO 或任何模型推理。"),19,MUTED)
    return a.finish()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check",action="store_true")
    check = parser.parse_args().check
    for make in (workloads, stacks, faces, evidence):
        for zh in (False,True):
            path = ASSETS / ("compare-" + make.__name__ + (".zh-CN" if zh else "") + ".svg")
            image = make(zh)
            if check:
                if path.read_text() != image:
                    raise SystemExit(f"Stale image: {path.name}")
            else:
                path.write_text(image)
