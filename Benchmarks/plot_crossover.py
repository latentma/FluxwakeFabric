#!/usr/bin/env python3
"""Check paired GPU and transport observations, then render an offline explorer."""
import argparse
import csv
import json
import math
from pathlib import Path
from statistics import median

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / "Examples/Crossover/data/pairs.csv"
PAGE = ROOT / "docs/crossover.html"
SIZES = (64, 1024, 4096, 16384)  # KiB per direction
STEPS = (16, 128, 512, 2048, 8192)
ORDERS = ("str", "rts", "str", "srt", "tsr", "trs", "rst", "rts")
FIELD_NAMES = ("bytes_each_way,steps,trial,order,cases,single_ns,tcp_ns,rdma_ns,"
               "single_gpu_ns,tcp_host_gpu_ns,rdma_host_gpu_ns,checked_bytes,max_abs_error")


def require(ok, message):
    if not ok:
        raise ValueError(message)


def read(path):
    with path.open(encoding="utf-8", newline="") as f:
        reader = csv.DictReader(f)
        require(reader.fieldnames == FIELD_NAMES.split(","), "unexpected CSV columns")
        rows = list(reader)
    matrix = [(k, s, i-2, order) for k in SIZES for s in STEPS for i, order in enumerate(ORDERS)]
    require(len(rows) == len(matrix), "need all 160 triples, including both warmups per case")
    cells = {}
    for i, (r, (k, step, trial, order)) in enumerate(zip(rows, matrix), 2):
        err = f"invalid row {i}"
        require(None not in r, err)
        n = 1024*k
        require((int(r["bytes_each_way"]), int(r["steps"]), int(r["trial"]), r["order"]) ==
                (n, step, trial, order), f"{err} or unexpected order")
        require(int(r["cases"]) == n//8 and int(r["checked_bytes"]) == 4*n, f"{err} counts")
        diff = float(r["max_abs_error"])
        require(0 <= diff < .001, f"{err} Double check")
        times = [int(r[name + "_ns"]) for name in ("single", "tcp", "rdma")]
        gpu = [int(r[name + "_gpu_ns"]) for name in ("single", "tcp_host", "rdma_host")]
        require(all(0 < a <= b for a, b in zip(gpu, times)), f"{err} times")
        if trial >= 0:
            cells.setdefault((k, step), []).append(times)
    result = []
    for (k, step), triples in cells.items():
        require(len(triples) == 6, "missing trial")
        times = [median(column)/1e6 for column in zip(*triples)]
        ratios = [[t[0]/t[p] for t in triples] for p in (1, 2)]
        result.append(dict(k=k, s=step, ms=times, speed=[median(v) for v in ratios],
                           wins=[sum(x > 1 for x in v) for v in ratios], trials=triples))
    return result, max(float(r["max_abs_error"]) for r in rows)


def paint(ratio):
    """Symmetric in log space, saturated at 0.5× and 2×."""
    v = min(1, abs(math.log2(ratio)))
    neutral = (30, 53, 77)
    edge = (255, 178, 117) if ratio < 1 else (89, 238, 189)
    rgb = [round(a*(1-v) + b*v) for a, b in zip(neutral, edge)]
    lum = sum((u/255/12.92 if u/255 <= 0.04045 else ((u/255+0.055)/1.055)**2.4)*weight
              for u, weight in zip(rgb, (0.2126, 0.7152, 0.0722)))
    fg = "#020810" if lum > .185 else "#ffffff"
    return "background:#%02x%02x%02x;color:%s" % (*rgb, fg)


def matrix(points, transport, col):
    wins = sum(p["speed"][col] > 1 for p in points)
    rows = [f'<section class="panel"><div class="title"><h2>{transport}</h2>'
            f'<span>{wins} / 20 <span data-zh="高于 1×">above 1×</span></span></div>',
            f'<table aria-label="{transport} speedup over one Mac"><thead><tr>'
            '<th scope="col" data-zh="单程">Each way</th>']
    rows.extend(f'<th scope="col">{s:,}</th>' for s in STEPS)
    rows.append('</tr></thead><tbody>')
    for i, k in enumerate(SIZES):
        payload = f"{k} KiB" if k < 1024 else f"{k//1024} MiB"
        rows.append(f'<tr><th scope="row">{payload}</th>')
        for j, step in enumerate(STEPS):
            ix = i*len(STEPS) + j
            r = points[ix]["speed"][col]
            value = f"{r:.2f}×" if not .995 <= r < 1.005 else f"{r:.3f}×"
            rows.append(f'<td><button class="cell" data-ix="{ix}" style="{paint(r)}" '
                        f'aria-label="{transport}, {payload}, {step} steps, {r:.4f}×" '
                        f'aria-pressed="false">{value}</button></td>')
        rows.append('</tr>')
    rows.append('</tbody></table></section>')
    return "\n".join(rows)


def render(points, error, *, original):
    payload = dict(points=points, orders=ORDERS[2:])
    html = TEMPLATE.replace("@@TCP@@", matrix(points, "TCP", 0))
    html = html.replace("@@RDMA@@", matrix(points, "Direct RDMA", 1))
    html = html.replace("@@DATA@@", json.dumps(payload, allow_nan=False, separators=(",", ":")))
    html = html.replace("@@ERROR@@", f"{error:.4g}")
    english = ("An M5 Max MacBook Pro and an M5 Max Mac Studio ran macOS 27.3.1 over one "
               "direct Thunderbolt 5 link." if original else "This view uses a separate local dataset.")
    chinese = ("一台 M5 Max MacBook Pro 和一台 M5 Max Mac Studio 通过雷雳 5 直连，均为 macOS 27.3.1。"
               if original else "本页使用用户提供的本地数据。")
    html = html.replace("@@HARDWARE@@", english).replace("@@HARDWARE_ZH@@", chinese)
    require(html.count('class="cell"') == 40 and "@@" not in html, "broken page")
    return html.encode("utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--csv", type=Path, default=DATA)
    parser.add_argument("--output", type=Path, default=PAGE)
    parser.add_argument("--check", action="store_true", help="fail if the generated page has changed")
    args = parser.parse_args()
    points, error = read(args.csv)
    page = render(points, error, original=args.csv.resolve() == DATA.resolve())
    if args.check:
        require(args.output.is_file() and args.output.read_bytes() == page,
                "stale explorer. Rebuild with python3 Benchmarks/plot_crossover.py")
    else:
        args.output.write_bytes(page)
    print(f"20 cases, 120 measured triples, 40 warmups. Maximum CPU error {error:.7g}")
    for r in points:
        print(f"{r['k']:5} KiB {r['s']:4} steps   "
              f"TCP {r['speed'][0]:.4f}x   RDMA {r['speed'][1]:.4f}x")


TEMPLATE = r'''<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>One Mac vs two Macs · TCP and RDMA crossover | Fluxwake Fabric</title>
<meta name="description" content="Explore 120 paired single and dual Apple silicon GPU runs. Compare TCP and direct Thunderbolt 5 RDMA across 20 measured combinations of payload and FP32 Metal work.">
<meta name="theme-color" content="#07101e">
<link rel="canonical" href="https://latentma.github.io/FluxwakeFabric/crossover.html">
<meta property="og:title" content="When is a second Mac faster?">
<meta property="og:image" content="https://latentma.github.io/FluxwakeFabric/assets/fabric.jpg">
<link rel="icon" href="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 32 32'%3E%3Crect width='32' height='32' rx='8' fill='%2307101e'/%3E%3Cpath stroke='%2366ebc7' stroke-width='3' d='M6 13v12M11 7v18M16 11v14M21 16v9M26 10v15'/%3E%3C/svg%3E">
<style>
:root{color-scheme:dark;--bg:#07101e;--panel:#0d1c2d;--ink:#f2f7ff;--muted:#a9bfd5;--rule:#263b51;--mint:#66ebc7;--orange:#ffb275;--mono:ui-monospace,SFMono-Regular,Menlo,monospace}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;font-variant-numeric:tabular-nums}
a{color:var(--mint);text-underline-offset:4px}a:hover{color:white}button,input,select{font:inherit;color:inherit}
button,select{cursor:pointer}button:focus-visible,a:focus-visible,select:focus-visible,input:focus-visible{outline:3px solid white;outline-offset:3px}
main,header,footer{width:min(1152px,94vw);margin:auto}header,footer,.title,.line,.methods,.legend{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:12px}
header,footer{padding:18px 0;border-bottom:1px solid var(--rule)}header a{text-decoration:none;color:var(--ink);font-weight:650}.brand{display:flex;align-items:center;gap:12px;font-size:19px;letter-spacing:-.6px}
#lang{font-size:14px;border:1px solid var(--rule);border-radius:22px;background:var(--panel);padding:6px 14px}
h1,h2,p{margin:0}h1{font-size:clamp(34px,5.6vw,62px);line-height:1.08;letter-spacing:-.055em;margin:10px 0 14px}h2{font-size:22px;letter-spacing:-.033em}html[lang=zh] h1,html[lang=zh] h2{letter-spacing:-.012em}
.intro{padding:32px 0 24px}.tag,.eyebrow{font:13px/1.45 var(--mono);letter-spacing:.09em;color:var(--mint)}.intro p,.note,.title span,footer,.methods p,#status{color:var(--muted)}.intro p{max-width:850px;font-size:18px}
.line{margin:10px 0 14px}.legend{font-size:13px;color:var(--muted);gap:9px}.legend i{display:block;width:67px;height:10px;border-radius:2px;background:linear-gradient(to right,var(--a),var(--b))}
.duo,.trio{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:16px}.panel,.controls{background:var(--panel);border:1px solid var(--rule);padding:17px;border-radius:15px}.title{margin:0 4px 10px}.title span,.note,#status,footer{font-size:14px}
table{width:100%;border-spacing:4px;table-layout:fixed}th,td{padding:0;text-align:center}th{font-size:14px;font-weight:540;color:#bfd2e7}th:first-child{text-align:left;width:17%}thead th{height:30px}
.cell{border:0;border-radius:5px;width:100%;padding:0;height:51px;font-size:clamp(14px,1.56vw,20px);font-weight:700;letter-spacing:-.03em;font-variant-numeric:tabular-nums}
.cell:hover{box-shadow:inset 0 0 0 2px #fff8}.cell[aria-pressed=true]{outline:2px solid white;outline-offset:0;box-shadow:inset 0 0 0 2px #0c1521}
.note{margin-top:11px}.controls{margin-top:28px}form{display:flex;align-items:end;gap:10px;flex-wrap:wrap}label{display:block;font-size:13px;color:var(--muted);font-weight:560}
input,select,.go{height:42px;border:1px solid #38516d;border-radius:8px;background:var(--bg);padding:0 10px;color:var(--ink);font-size:16px}
input{width:118px}.go{color:#061a1e;font-weight:650;background:var(--mint);border-color:var(--mint);padding:0 16px}.fields{display:flex;gap:6px;margin-top:5px}
#status{margin:10px 0 17px}#point{border-top:1px solid var(--rule);padding-top:18px;margin:0 0 14px}.trio{grid-template-columns:repeat(3,minmax(0,1fr));gap:20px}.metric{min-width:0}
.metric h3{font-size:16px;margin:0 0 3px}.stat{font-size:clamp(20px,3.4vw,32px);font-weight:640;letter-spacing:-.04em}.strip{background:#1d3349;height:8px;border-radius:6px;overflow:hidden;margin:8px 0}.strip i{display:block;height:100%;border-radius:inherit}
small{font-size:14px;color:var(--muted)}details{margin-top:20px;border-top:1px solid var(--rule);padding-top:14px}summary{cursor:pointer;font-weight:560}
.raw td,.raw th{text-align:right;font-size:14px;height:27px}.raw th:first-child,.raw td:first-child{text-align:left}.raw td{font-family:var(--mono)}
.methods{align-items:start;margin:32px 0;gap:36px}.methods section{flex:1;min-width:min(330px,100%)}.methods p{margin:10px 0}footer{border-top:1px solid var(--rule);border-bottom:0;padding:20px 0 44px}
@media(max-width:940px){.duo{grid-template-columns:1fr}.cell{font-size:19px}.panel{padding:12px}}
@media(max-width:600px){.intro{padding:22px 0 12px}.intro p{font-size:16px}.trio{grid-template-columns:1fr;gap:14px}.stat{font-size:23px}.metric h3{display:inline-block;min-width:108px}.panel{padding:10px 6px}.controls{padding:15px}.cell{font-size:clamp(11px,3.45vw,16px);height:43px;letter-spacing:-.055em}th{font-size:clamp(11px,3.2vw,14px)}table{border-spacing:3px}.raw td,.raw th{font-size:11px}.raw th:first-child{width:15%}.legend i{width:38px}.line{gap:6px}input{width:88px}select{padding:0 6px;font-size:14px}.go{width:100%}.tag{font-size:11px}.fields{flex-wrap:wrap}#lang{font-size:13px}header .brand{font-size:16px}header{gap:5px}header .line{margin:0}}
</style>
</head>
<body>
<header><a href="index.html" class="brand"><svg width="29" height="28" viewBox="0 0 32 32" stroke="#66ebc7" stroke-width="4" aria-hidden="true"><path d="M2 12v16M9 4v24M16 9v19M23 17v11M30 8v20"/></svg>Fluxwake Fabric</a><div class="line"><a href="https://github.com/latentma/FluxwakeFabric">GitHub ↗</a><button id="lang">中文</button></div></header>
<main>
<section class="intro">
<div class="tag">CROSSOVER &nbsp; / &nbsp; 2 MACS &nbsp; / &nbsp; THUNDERBOLT 5</div>
<h1 data-zh="加一台 Mac，什么时候更快？">When is a second Mac faster?</h1>
<p data-zh="同一组 FP32 任务，一台 Mac 全算，或两台各算一半。数字大于 1× 时，双机即使算上数据往返也更快。">One Mac runs every FP32 trajectory, or two Macs split the work evenly. Above 1×, the second Mac saves time even after sending the inputs and returning the results.</p>
</section>
<div class="line"><strong data-zh="每条轨迹的 RK4 步数 →">RK4 steps per trajectory →</strong>
<div class="legend"><span>≤ 0.5×</span><i style="--a:#ffb275;--b:#1e354d"></i><span data-zh="1× 持平">1× parity</span><i style="--a:#1e354d;--b:#59eebd"></i><span>≥ 2×</span></div></div>
<div class="duo">@@TCP@@
@@RDMA@@</div>
<p class="note" data-zh="每格为 6 个配对速度比的中位数。纵轴是交给另一台 Mac 的单程字节数，返回量相同。选任意格子，在下方查看同一任务的三组用时。">Each cell is the median of six paired speedups. Rows show the payload sent to the second Mac, with the same amount returned. Choose a cell to inspect all three timings below.</p>
<section class="controls" id="inspect">
<h2 data-zh="查找最近的实测档位">Find a nearby measurement</h2>
<form id="lookup">
<div><label for="payload" data-zh="单程传输量">Payload each way</label><div class="fields"><input id="payload" type="number" value="16" min="0.000000001" step="any" required><select id="unit" aria-label="Payload unit"><option value="1024">MiB</option><option value="1">KiB</option></select></div></div>
<div><label for="amount" data-zh="工作量">Work</label><div class="fields"><input id="amount" type="number" value="2048" min="0.000000001" step="any" required><select id="kind" aria-label="Work unit"><option value="steps" data-zh="RK4 步数">RK4 steps</option><option value="ms" data-zh="单机用时 (ms)">One Mac (ms)</option></select></div></div>
<button class="go" data-zh="查找实测点">Find nearest</button>
</form>
<p id="status" role="status"></p>
<h2 id="point"></h2>
<div id="times" class="trio"></div>
<p class="note" data-zh="条形表示墙钟耗时的中位数，短者更快。上表逐次求比值再取中位数，因此与两根条形的长度之比可能略有差别。">Shorter bars mean less median wall time. The heatmaps take ratios before the median, so the ratio of two bars can differ.</p>
<details><summary data-zh="查看六次配对及执行顺序">Inspect six paired trials and their execution order</summary>
<p class="note" data-zh="S 为单机，T 为双机 TCP，R 为双机 RDMA。所有时间均以毫秒为单位。">S is one Mac, T is TCP, R is RDMA. Times are in milliseconds.</p>
<table class="raw"><thead><tr><th data-zh="顺序">Order</th><th data-zh="单机">Solo</th><th>TCP</th><th>RDMA</th><th>S / T</th><th>S / R</th></tr></thead><tbody id="trials"></tbody></table>
</details>
</section>
<noscript>The full heatmaps above are static. Enable JavaScript to explore individual trials.</noscript>
<div class="methods">
<section><h2 data-zh="测量的是什么？">What did the clock include?</h2>
<p data-zh="@@HARDWARE_ZH@@主机把一半输入发送给工作机，同时在本机计算另一半。计时从主机编码计算任务之前开始，到本机和远端结果全部就绪才停止。">@@HARDWARE@@ The host submitted half the work locally and sent half to the worker. Timing started before encoding and ended when both outputs were ready on the host.</p>
<p data-zh="每个输入和输出各 16 字节，算法是非线性振子的 FP32 四阶龙格–库塔积分，固定步长 1/1024。增加步数会延长模拟时段。连接、注册、预热、生成输入和校验在计时之外。">Each input and output is 16 bytes. The Metal kernel integrates nonlinear oscillators with FP32 RK4 at a fixed step of 1/1024. More steps extend the simulated interval. Timers exclude setup, registration, warmups, input generation and checks.</p>
</section>
<section><h2 data-zh="如何解读？">How far do the results travel?</h2>
<p data-zh="每档预热两次，随后同一输入跑三种路径，六轮覆盖所有执行顺序。两条双机路径的完整结果均逐位对照单机，并对照 CPU 双精度抽样。最大绝对误差为 @@ERROR@@。">Two warmups preceded six measured trials per cell, covering every execution order. Each trial used identical inputs for all paths. Both complete results matched the single GPU bit for bit. The maximum absolute error across CPU Double spot checks was @@ERROR@@.</p>
<p data-zh="先按传输量，再按工作量，在对数尺度选取最近的实测值。不插值，不外推。六次配对只描述这对设备和这个内核。不同带宽、并发方式和算法都可能改变结果。">The lookup chooses the closest measured payload, then the closest work value by ratio. It never interpolates. These six pairs per cell describe this kernel on this hardware. Link traffic, scheduling and other kernels can change the outcome.</p>
</section>
</div>
</main>
<footer><a href="https://github.com/latentma/FluxwakeFabric/tree/main/Examples/Crossover" data-zh="运行 Swift 示例">Run the Swift example</a>
<a href="https://github.com/latentma/FluxwakeFabric/blob/main/Examples/Crossover/data/pairs.csv" data-zh="全部 160 条记录 · CSV">All 160 triples · CSV</a>
<a href="https://github.com/latentma/FluxwakeFabric/blob/main/Benchmarks/plot_crossover.py" data-zh="复算数据">Recompute the page</a>
<a href="index.html">Fluxwake Fabric ↗</a></footer>
<script>
"use strict";
const {points,orders}=@@DATA@@;
const $=id=>document.getElementById(id);
const cells=[...document.querySelectorAll(".cell")];
const translated=[...document.querySelectorAll("[data-zh]")];
for(const el of translated)el.dataset.en=el.textContent;
let lang="en";
const tr=(en,zh)=>lang==="zh"?zh:en;
const form=$("lookup"),payload=$("payload"),unit=$("unit"),amount=$("amount"),kind=$("kind");
const fmt=n=>n.toLocaleString("en-US",{maximumFractionDigits:4});
const size=k=>k>=1024?fmt(k/1024)+" MiB":fmt(k)+" KiB";
const delay=ms=>ms.toFixed(3)+" ms";
const work=p=>kind.value==="steps"?p.s:p.ms[0];
const positive=x=>Number.isFinite(x)&&x>0;
const nearest=(a,val,f)=>a.reduce((best,p)=>
    Math.abs(Math.log2(f(p))-Math.log2(val))<Math.abs(Math.log2(f(best))-Math.log2(val))?p:best);
function display(){
    const k=payload.valueAsNumber*Number(unit.value), w=amount.valueAsNumber;
    if(!positive(k)||!positive(w))return;
    const foundK=nearest(points,k,p=>p.k).k;
    const row=points.filter(p=>p.k===foundK);
    const p=nearest(row,w,work),ix=points.indexOf(p);
    const domain=row.map(work),outside=k<points[0].k||k>points[points.length-1].k||
        w<Math.min(...domain)||w>Math.max(...domain);
    const exact=k===p.k&&w===work(p);
    for(const c of cells)c.setAttribute("aria-pressed",String(Number(c.dataset.ix)===ix));
    $("status").textContent=outside?tr("Outside the tested range. Showing the closest measured case.",
        "输入超出测试范围，显示最近实测点。"):exact?tr("Exact measured setting.","已匹配实测档位。"):
        tr("Showing the closest observed case by ratio.","按倍数差距匹配最近实测点，仅展示实测结果。");
    $("point").textContent=size(p.k)+tr(" each way"," 单程")+"  ·  "+fmt(p.s)+tr(" steps"," 步")+
        "  ·  "+fmt(p.k*128)+tr(" trajectories"," 条轨迹");
    $("times").replaceChildren();
    const labels=[tr("One Mac","单机"),"TCP","Direct RDMA"];
    const colors=["#a9bfd5","#abbaff","#66ebc7"];
    p.ms.forEach((v,i)=>{
        const box=document.createElement("div");box.className="metric";
        const detail=i===0?tr("One GPU, all trajectories","单个 GPU 计算全部轨迹"):
            p.speed[i-1].toFixed(3)+"×   ·   "+p.wins[i-1]+tr("/6 faster than solo","/6 次快于单机");
        box.innerHTML='<h3>'+labels[i]+'</h3><span class="stat">'+delay(v)+'</span>'+
            '<div class="strip"><i style="width:'+(v/Math.max(...p.ms)*100)+'%;background:'+colors[i]+
            '"></i></div><small>'+detail+'</small>';
        $("times").appendChild(box);
    });
    $("trials").replaceChildren();
    p.trials.forEach(([s,t,r],i)=>{
        const line=$("trials").insertRow();
        for(const value of [orders[i].toUpperCase(),...[s,t,r].map(ns=>(ns/1e6).toFixed(3)),
            (s/t).toFixed(3)+"×",(s/r).toFixed(3)+"×"])line.insertCell().textContent=value;
    });
}
function pick(p){
    unit.value=p.k>=1024?"1024":"1";
    payload.value=p.k/Number(unit.value);
    kind.value="steps";amount.value=p.s;display();
}
for(const cell of cells)cell.addEventListener("click",()=>pick(points[Number(cell.dataset.ix)]));
form.addEventListener("submit",event=>{event.preventDefault();display()});
kind.addEventListener("change",()=>{
    const active=cells.find(c=>c.getAttribute("aria-pressed")==="true");
    if(!active)return;
    const match=points[Number(active.dataset.ix)];
    amount.value=work(match);display();
});
function language(next){
    lang=next;document.documentElement.lang=lang;
    for(const el of translated)el.textContent=el.dataset[lang];
    $("lang").textContent=tr("中文","English");
    display();
}
$("lang").onclick=()=>language(tr("zh","en"));
const query=new URLSearchParams(location.search);
if(positive(Number(query.get("kib")))){unit.value="1";payload.value=Number(query.get("kib"))}
if(positive(Number(query.get("steps"))))amount.value=Number(query.get("steps"));
if(positive(Number(query.get("ms")))){kind.value="ms";amount.value=Number(query.get("ms"))}
language(query.get("lang")==="zh"?"zh":"en");
</script>
</body>
</html>
'''

if __name__ == "__main__":
    main()
