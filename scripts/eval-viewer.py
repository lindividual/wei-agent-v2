#!/usr/bin/env python3
"""eval 查看器：读 eval/live-last + eval/last + _usage.jsonl，生成 eval/viewer.html 并打开。"""
import json, os, sys, html, glob, subprocess

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EV = os.path.join(ROOT, "eval")

def esc(t):
    return html.escape(str(t or ""))

def load_json(p):
    try: return json.load(open(p))
    except Exception: return None

def render_check(k, v):
    color = "#2da44e" if v else "#cf222e"
    mark = "✓" if v else "✗"
    return f'<tr><td style="color:{color};width:2em">{mark}</td><td>{esc(k)}</td></tr>'

def render_scenario(name, d, live):
    parts = [f'<div class="card"><h2>{"🔴 " if live else "⚪ "}{esc(name)}</h2>']
    checks = d.get("checks") or {}
    if isinstance(checks, dict):
        rows = "".join(render_check(k, v) for k, v in checks.items())
        parts.append(f'<table class="checks">{rows}</table>')
    elif isinstance(checks, list):
        rows = "".join(render_check(c.get("name", "?"), c.get("passed")) for c in checks)
        parts.append(f'<table class="checks">{rows}</table>')
    for key, label in (("answer", "回答"), ("resultPreview", "RESULT.md 预览"),
                       ("taskOutcome", "任务 outcome"), ("turn1-answer", "回合 1"),
                       ("turn2-answer", "回合 2"), ("turn3-answer", "回合 3")):
        if d.get(key):
            parts.append(f'<details open><summary>{label}</summary><pre>{esc(d[key])}</pre></details>')
    if d.get("outcome"):
        parts.append(f'<details><summary>outcome</summary><pre>{esc(d["outcome"])}</pre></details>')
    for key, label in (("toolCalls", "工具调用"), ("turn3-toolCalls", "回合3 工具"),
                       ("taskToolCalls", "任务工具调用")):
        if d.get(key):
            lines = []
            for c in d[key]:
                if isinstance(c, dict):
                    lines.append(f'{c.get("name","?")}  {str(c.get("arguments",""))[:200]}')
                else:
                    lines.append(str(c))
            parts.append(f'<details><summary>{label}（{len(lines)}）</summary><pre>{esc(chr(10).join(lines))}</pre></details>')
    if d.get("contents"):
        body = "\n\n".join(f"### {k}\n{v}" for k, v in d["contents"].items())
        parts.append(f'<details><summary>wiki 页面全文</summary><pre>{esc(body)}</pre></details>')
    for key, label in (("transcript", "完整 transcript（模型看到的消息）"),):
        if d.get(key):
            lines = []
            for m in d[key]:
                role = m.get("role", "?")
                tc = f' [tools: {m["toolCalls"]}]' if m.get("toolCalls") else ""
                lines.append(f'── {role}{tc} ──\n{m.get("content","")}')
            parts.append(f'<details><summary>{label}</summary><pre>{esc(chr(10)+chr(10).join(lines))}</pre></details>')
    for key in ("window", "memoryAnchor", "systemPrompt"):
        if d.get(key):
            val = d[key] if isinstance(d[key], str) else json.dumps(d[key], ensure_ascii=False, indent=1)
            parts.append(f'<details><summary>{key}</summary><pre>{esc(val)}</pre></details>')
    parts.append("</div>")
    return "\n".join(parts)

def usage_section():
    path = os.path.join(EV, "live-last", "_usage.jsonl")
    if not os.path.exists(path): return ""

    # Mirrors Sources/WeiKernel/ModelPricing.swift. Values are USD per million tokens.
    def pricing(model):
        m = str(model or "deepseek-chat").strip().lower()
        if m in {"deepseek-flash", "deepseek-v4-flash", "deepseek-v4-flash-vision-exp",
                 "deepseek-chat", "deepseek-reasoner"}:
            return 0.30, 0.006, 1.20
        if m == "deepseek-v4-pro":
            return 1.32, 0.044, 3.96
        return None

    def cost(u):
        price = pricing(u.get("model"))
        if not price: return None
        input_price, cached_price, output_price = price
        prompt = max(0, u.get("prompt", 0))
        cached = min(max(0, u.get("cached", 0)), prompt)
        fresh = prompt - cached
        output = max(0, u.get("completion", 0))
        return (fresh * input_price + cached * cached_price + output * output_price) / 1_000_000

    def usd(value):
        if value is None: return "-"
        if value <= 0: return "$0.00"
        return f"${value:.4f}" if value < 0.01 else f"${value:.2f}"

    rows, tp, tc, tcomp, total_elapsed, total_cost = [], 0, 0, 0, 0, 0.0
    unknown_pricing = False
    for line in open(path):
        line = line.strip()
        if not line: continue
        try: u = json.loads(line)
        except Exception: continue
        p, c, comp = u.get("prompt",0), u.get("cached",0), u.get("completion",0)
        elapsed = u.get("elapsed_ms")
        item_cost = cost(u)
        if item_cost is None:
            unknown_pricing = True
        else:
            total_cost += item_cost
        if isinstance(elapsed, (int, float)):
            total_elapsed += elapsed
            elapsed_text = f"{elapsed/1000:.1f}s"
        else:
            elapsed_text = "-"
        tp += p; tc += c; tcomp += comp
        rate = f"{100*c/p:.0f}%" if p else "-"
        rows.append(f"<tr><td>{len(rows)+1}</td><td>{p:,}</td><td>{c:,}</td><td>{comp:,}</td>"
                    f"<td>{rate}</td><td>{elapsed_text}</td><td>{usd(item_cost)}</td></tr>")
    overall = f"{100*tc/tp:.1f}%" if tp else "-"
    cost_note = "（含未知模型的未计价调用）" if unknown_pricing else ""
    return f'''<div class="card"><h2>🧊 成本、耗时与缓存（本轮全部模型调用）</h2>
<p class="big">估算成本：<b>{usd(total_cost)}</b>{cost_note} · 模型耗时：<b>{total_elapsed/1000:.1f}s</b> · 缓存命中：<b>{overall}</b>（{tc:,} / {tp:,} prompt tokens，completion 共 {tcomp:,}）</p>
<details open><summary>逐次调用</summary><table class="usage">
<tr><th>#</th><th>prompt</th><th>其中命中缓存</th><th>completion</th><th>命中率</th><th>耗时</th><th>估算成本</th></tr>{"".join(rows)}
</table></details></div>'''

def main():
    cards = []
    us = usage_section()
    if us: cards.append(us)
    live_dir = os.path.join(EV, "live-last")
    for p in sorted(glob.glob(os.path.join(live_dir, "*.json"))):
        if os.path.basename(p).startswith("_"): continue
        d = load_json(p)
        if d: cards.append(render_scenario(os.path.basename(p)[:-5], d, True))
    off_dir = os.path.join(EV, "last")
    for p in sorted(glob.glob(os.path.join(off_dir, "*.json"))):
        d = load_json(p)
        if d: cards.append(render_scenario(os.path.basename(p)[:-5], d, False))
    page = f"""<!DOCTYPE html><html lang="zh"><head><meta charset="utf-8">
<title>Wei eval 查看器</title><style>
body{{font-family:-apple-system,sans-serif;max-width:960px;margin:2em auto;padding:0 1em;background:#f6f8fa;color:#1f2328}}
.card{{background:#fff;border:1px solid #d1d9e0;border-radius:8px;padding:1em 1.2em;margin:1em 0}}
h2{{font-size:1.1em;margin:.2em 0 .6em}} pre{{white-space:pre-wrap;font-size:12px;background:#f6f8fa;padding:.6em;border-radius:6px;overflow-x:auto}}
summary{{cursor:pointer;font-weight:600;margin:.4em 0}} table.checks td{{padding:.1em .4em;font-size:13px}}
table.usage{{border-collapse:collapse;font-size:12px}} table.usage td,th{{border:1px solid #d1d9e0;padding:.2em .6em}}
.big{{font-size:1.05em}}</style></head><body>
<h1>Wei eval 查看器</h1>
<p>live = eval/live-last（真实模型，每轮覆盖）· 离线 = eval/last（确定性 trace）。生成时间：{__import__("datetime").datetime.now():%Y-%m-%d %H:%M}</p>
{"".join(cards) if cards else "<p>没有找到 eval 数据，先跑 ./scripts/eval.sh 或 ./scripts/eval-live.sh</p>"}
</body></html>"""
    out = os.path.join(EV, "viewer.html")
    open(out, "w").write(page)
    print("written:", out)
    if "--no-open" not in sys.argv:
        subprocess.run(["open", out], check=False)

if __name__ == "__main__":
    main()
