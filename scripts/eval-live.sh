#!/bin/bash
# 真实模型 eval：跑 Tests/WeiTests/LiveEvalTests.swift，走真实端点（要 API key 和网络）。
#
# 用法：
#   scripts/eval-live.sh            跑一轮，checks 对比 eval/live-baseline/
#   scripts/eval-live.sh --update   用本次 checks 刷新 baseline（确认变化后再跑）
#   WEI_EVAL_MODEL=deepseek-reasoner scripts/eval-live.sh   换模型对比
#
# 与 scripts/eval.sh 的分工：eval.sh 是离线确定性装配逻辑（必过）；
# 这里评的是模型在真实 prompt/工具面下的行为 —— 有抖动，
# 单个 check 偶发失败不一定是回归，连续失败或大片变红才是。
#
# key 来源：环境变量 WEI_API_KEY / DEEPSEEK_API_KEY，
# 或 ~/Library/Application Support/wei/credentials.json（App 已配置时直接用）。
set -euo pipefail
cd "$(dirname "$0")/.."

MODE="${1:-check}"
LAST="eval/live-last"
BASE="eval/live-baseline"
mkdir -p "$LAST" "$BASE"
rm -f "$LAST"/*.json

echo "== 跑 LiveEvalTests（真实模型，可能需要几分钟）=="
WEI_LIVE_EVAL=1 WEI_LIVE_EVAL_DIR="$PWD/$LAST" swift test --filter LiveEvalTests 2>&1 \
  | grep -E "Test Case|Executed|error:" | tail -20 || true

if ! ls "$LAST"/*.json >/dev/null 2>&1; then
  echo "没有产出任何 trace —— 测试可能整套被跳过（缺 WEI_LIVE_EVAL=1 或 API key）。"
  exit 1
fi

echo
echo "== checks 对比 =="
python3 - "$BASE" "$LAST" "$MODE" <<'PY'
import json, sys, pathlib

base_dir, last_dir, mode = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
baseline = {p.stem: p for p in base_dir.glob("*.json")}
latest = {p.stem: p for p in last_dir.glob("*.json")}

regressed = improved = 0
for name in sorted(set(baseline) | set(latest)):
    if name not in latest:
        print(f"  MISSING   {name}")
        regressed += 1
        continue
    new = json.loads(latest[name].read_text())
    new_checks = new.get("checks", {})
    if name not in baseline:
        marks = " ".join(("✓" if v else "✗") + k for k, v in sorted(new_checks.items()))
        print(f"  NEW       {name}: {marks}")
        continue
    old_checks = json.loads(baseline[name].read_text()).get("checks", {})
    parts = []
    for check in sorted(set(old_checks) | set(new_checks)):
        before, after = old_checks.get(check), new_checks.get(check)
        if before == after:
            parts.append(("✓" if after else "✗") + check)
        elif after:
            parts.append("↑" + check)   # 变好
            improved += 1
        else:
            parts.append("↓" + check)   # 变差
            regressed += 1
    print(f"  {'SAME ' if old_checks == new_checks else 'DIFF '}     {name}: {' '.join(parts)}")

print()
for name in sorted(latest):
    data = json.loads(latest[name].read_text())
    preview = data.get("answer") or data.get("resultPreview") or ""
    if preview:
        print(f"--- {name} 输出预览 ---")
        print(preview[:400])
        print()

if mode == "--update":
    for p in latest.values():
        # baseline 只存 checks：答案原文每次运行都变，存下来只会制造噪音。
        data = json.loads(p.read_text())
        (base_dir / p.name).write_text(json.dumps(
            {"checks": data.get("checks", {})}, ensure_ascii=False, indent=2) + "\n")
    for stale in baseline:
        if stale not in latest:
            (base_dir / f"{stale}.json").unlink(missing_ok=True)
    print(f"baseline 已更新（{len(latest)} 个场景）")
    sys.exit(0)

if not baseline:
    print("baseline 是空的：确认本轮结果合理后跑 --update 建立基线。")
if regressed:
    print(f"{regressed} 个 check 变差/缺失。真实模型有抖动：单点偶发可复跑确认，成片变红才是回归。")
    sys.exit(1)
print("checks 与 baseline 一致或更好。")
PY
