#!/bin/bash
# Eval 回测：跑 Tests/WeiTests/EvalTests.swift 的场景用例，
# 把每个场景的确定性 trace 写到 eval/last/，和 eval/baseline/ 对比。
#
# 用法：
#   scripts/eval.sh            对比 baseline；有断言失败或 trace 变化时退出码非 0
#   scripts/eval.sh --update   用本次结果刷新 baseline（确认变化是有意的再跑）
#
# 场景断言失败 = 行为坏了；trace diff = 行为变了（prompt/窗口/记忆规则调整会显形）。
set -euo pipefail
cd "$(dirname "$0")/.."

MODE="${1:-check}"
LAST="eval/last"
BASE="eval/baseline"
mkdir -p "$LAST" "$BASE"
rm -f "$LAST"/*.json

echo "== 跑 EvalTests（WEI_EVAL_DIR=${LAST}）=="
WEI_EVAL_DIR="$PWD/$LAST" swift test --filter EvalTests 2>&1 | tail -8

echo
echo "== 对比 baseline =="
python3 - "$BASE" "$LAST" "$MODE" <<'PY'
import json, sys, difflib, pathlib

base_dir, last_dir, mode = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
baseline = {p.stem: p for p in base_dir.glob("*.json")}
latest = {p.stem: p for p in last_dir.glob("*.json")}

changed = missing = 0
for name in sorted(set(baseline) | set(latest)):
    if name not in latest:
        print(f"  MISSING  {name}（baseline 有，本次没跑出来）")
        missing += 1
        continue
    if name not in baseline:
        print(f"  NEW      {name}（baseline 没有，跑 --update 收编）")
        continue
    old = json.loads(baseline[name].read_text())
    new = json.loads(latest[name].read_text())
    if old == new:
        print(f"  SAME     {name}")
    else:
        changed += 1
        print(f"  CHANGED  {name}")
        old_text = json.dumps(old, ensure_ascii=False, indent=2, sort_keys=True).splitlines()
        new_text = json.dumps(new, ensure_ascii=False, indent=2, sort_keys=True).splitlines()
        for line in list(difflib.unified_diff(old_text, new_text, "baseline", "last", lineterm=""))[:60]:
            print("    " + line)

if not baseline:
    print("\n  baseline 是空的：先跑 scripts/eval.sh --update 建立基线。")

if mode == "--update":
    for p in latest.values():
        (base_dir / p.name).write_text(p.read_text())
    # 删掉 baseline 里本次没再出现的场景
    for stale in baseline:
        if stale not in latest:
            (base_dir / f"{stale}.json").unlink(missing_ok=True)
    print(f"\nbaseline 已更新（{len(latest)} 个场景）")
    sys.exit(0)

if changed or missing:
    print(f"\n{changed} 个场景 trace 变化，{missing} 个缺失。确认是有意改动后跑 --update。")
    sys.exit(1)
print("\n全部场景与 baseline 一致。")
PY
