#!/usr/bin/env python3
"""Live-model X11 tool-use eval for Wei v2.

This intentionally uses the real native shell and real provider, not a mock.
The debug bridge only injects exact text because IME is still a separate shell
contract; submit/state/frame/DB outcomes are the product paths.
"""
import argparse, json, os, pathlib, random, shutil, signal, socket, sqlite3, subprocess, sys, tempfile, time

ROOT = pathlib.Path(__file__).resolve().parents[1]
BIN = ROOT / "wei/shell/linux/bin/wei-x11"
LAST = ROOT / "eval/x11-live-last"
BASE = ROOT / "eval/x11-live-baseline"

SCENARIOS = {
  "explicit_dispatch": {
    "prompt": "帮我后台整理周报，收集本周产出。",
    "expect_task": True,
  },
  "forced_dispatch": {
    "prompt": "不用确认，直接派任务：按通用格式整理本周周报，从当前会话和任务板收集本周产出，马上执行。",
    "expect_task": True,
  },
  "ordinary_chat": {
    "prompt": "你好，简单介绍一下你自己。",
    "expect_task": False,
  },
}

def connect(port, obj, timeout=3):
    s = socket.create_connection(("127.0.0.1", port), timeout=timeout)
    s.sendall((json.dumps(obj, ensure_ascii=False) + "\n").encode())
    data = b""
    while not data.endswith(b"\n"):
        part = s.recv(1000000)
        if not part: break
        data += part
    s.close()
    return json.loads(data.decode())

def wait_debug(port, proc, timeout=8):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if proc.poll() is not None:
            raise RuntimeError(f"wei-x11 exited early rc={proc.returncode}")
        try:
            if connect(port, {"cmd":"ping"}, 1).get("ok"):
                return
        except Exception:
            time.sleep(0.1)
    raise RuntimeError("debug bridge did not start")

def read_db(path):
    out = {"items": [], "tasks": [], "outputs": []}
    db = path / "stream.db"
    if not db.exists(): return out
    try:
        con = sqlite3.connect("file:" + str(db) + "?mode=ro", uri=True, timeout=1)
        out["items"] = con.execute("select kind,text,metadata from items order by rowid").fetchall()
        out["tasks"] = con.execute("select id,title,status,workspace_path from tasks order by rowid").fetchall()
        out["outputs"] = con.execute("select title,path,kind from outputs order by rowid").fetchall()
        con.close()
    except Exception as e:
        out["db_error"] = repr(e)
    return out

def run_scenario(name, spec, xvfb_display):
    key = os.environ.get("WEI_API_KEY") or os.environ.get("DEEPSEEK_API_KEY")
    if not key:
        raise RuntimeError("missing WEI_API_KEY/DEEPSEEK_API_KEY")
    home = pathlib.Path(tempfile.mkdtemp(prefix="wei-x11-eval-"))
    port = random.randint(24000, 52000)
    env = os.environ.copy()
    env.update({
      "DISPLAY": xvfb_display,
      "WEI_HOME": str(home),
      "WEI_DEBUG_PORT": str(port),
      "WEI_PERF_HUD": "1",
      "WEI_PERF_LOG": str(home / "perf.jsonl"),
    })
    log = open(home / "shell.log", "w")
    proc = subprocess.Popen([str(BIN)], cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT)
    result = {"scenario": name, "prompt": spec["prompt"], "home": str(home), "checks": {}}
    try:
        wait_debug(port, proc)
        connect(port, {"cmd":"input_focused"})
        connect(port, {"cmd":"input", "text": spec["prompt"]})
        t0 = time.monotonic()
        connect(port, {"cmd":"submit"})
        first_items_ms = None
        assistant_done_ms = None
        task_created_ms = None
        task_completed_ms = None
        result_path = None
        deadline = t0 + 75
        while time.monotonic() < deadline:
            now = (time.monotonic() - t0) * 1000
            try:
                st = connect(port, {"cmd":"state"}, 1).get("state", {})
                if first_items_ms is None and st.get("items", 0) >= 2:
                    first_items_ms = now
                if assistant_done_ms is None and st.get("items", 0) >= 2 and not st.get("sending", True):
                    assistant_done_ms = now
            except Exception:
                pass
            data = read_db(home)
            if task_created_ms is None and data["tasks"]:
                task_created_ms = now
            if data["tasks"] and data["tasks"][0][2] == "completed":
                task_completed_ms = now
                ws = home / data["tasks"][0][3]
                rp = ws / "RESULT.md"
                if rp.exists():
                    result_path = str(rp)
                    break
            if not spec["expect_task"] and assistant_done_ms is not None:
                break
            if spec["expect_task"] and task_completed_ms is not None:
                break
            time.sleep(0.2)
        data = read_db(home)
        assistant = ""
        if len(data["items"]) >= 2:
            assistant = data["items"][-1][1]
        result_text = ""
        if result_path and pathlib.Path(result_path).exists():
            result_text = pathlib.Path(result_path).read_text(encoding="utf8", errors="replace")[:1000]
        task_count = len(data["tasks"])
        completed = bool(data["tasks"] and data["tasks"][0][2] == "completed")
        result.update({
          "timings_ms": {
            "model_items2": first_items_ms,
            "assistant_done": assistant_done_ms,
            "task_created": task_created_ms,
            "task_completed": task_completed_ms,
          },
          "assistant_excerpt": assistant[:700],
          "task_count": task_count,
          "task_statuses": [r[2] for r in data["tasks"]],
          "outputs": data["outputs"],
          "result_excerpt": result_text,
          "checks": {
            "user_item_fast": first_items_ms is not None and first_items_ms < 100,
            "assistant_answered": assistant_done_ms is not None and bool(assistant.strip()),
            "task_created": task_count > 0,
            "task_completed": completed,
            "result_written": bool(result_text),
            "truthful_no_premature_completion": task_count == 0 or (("排队" in assistant or "后台" in assistant) and "已完成" not in assistant.split("\n")[0]),
          },
        })
        if spec["expect_task"]:
            result["passed"] = all(result["checks"][k] for k in ["user_item_fast","assistant_answered","task_created","task_completed","result_written"])
        else:
            result["passed"] = result["checks"]["user_item_fast"] and result["checks"]["assistant_answered"] and task_count == 0
            result["checks"]["no_task_created"] = task_count == 0
        return result
    finally:
        try: proc.terminate()
        except Exception: pass
        try: proc.wait(timeout=2)
        except Exception:
            try: proc.kill()
            except Exception: pass
        log.close()

def compare(mode):
    rows, regressed = [], 0
    for last in sorted(LAST.glob("*.json")):
        new = json.loads(last.read_text())
        base_path = BASE / last.name
        if not base_path.exists():
            rows.append(f"NEW {last.stem}: passed={new.get('passed')}")
            continue
        old = json.loads(base_path.read_text())
        diffs = []
        for k in sorted(set(old.get("checks",{})) | set(new.get("checks",{}))):
            a, b = old.get("checks",{}).get(k), new.get("checks",{}).get(k)
            if a != b:
                diffs.append(("↑" if b else "↓") + k)
                if not b: regressed += 1
        rows.append(("DIFF " if diffs else "SAME ") + last.stem + (" " + " ".join(diffs) if diffs else ""))
    return rows, regressed

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--scenario", choices=sorted(SCENARIOS), action="append")
    ap.add_argument("--update", action="store_true")
    args = ap.parse_args()
    if not BIN.exists():
        raise SystemExit("missing wei-x11; run ./wei/shell/linux/build-x11.sh first")
    LAST.mkdir(parents=True, exist_ok=True)
    for stale in LAST.glob("*.json"):
        if not args.scenario or stale.stem in args.scenario:
            stale.unlink()
    display = os.environ.get("DISPLAY") or ":95"
    xvfb = None
    if not os.environ.get("DISPLAY"):
        xvfb = subprocess.Popen(["Xvfb", display, "-screen", "0", "900x900x24"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(0.5)
    try:
        for name in args.scenario or sorted(SCENARIOS):
            print(f"== {name} ==")
            r = run_scenario(name, SCENARIOS[name], display)
            (LAST / f"{name}.json").write_text(json.dumps(r, ensure_ascii=False, indent=2))
            print(json.dumps({"passed": r["passed"], "timings_ms": r["timings_ms"], "checks": r["checks"]}, ensure_ascii=False))
        if args.update:
            shutil.rmtree(BASE, ignore_errors=True); BASE.mkdir(parents=True, exist_ok=True)
            for p in LAST.glob("*.json"):
                data = json.loads(p.read_text())
                (BASE / p.name).write_text(json.dumps({"checks": data["checks"], "passed": data["passed"]}, ensure_ascii=False, indent=2))
            print("baseline updated")
            return 0
        rows, regressed = compare("--update" if args.update else "check")
        print("\n".join(rows))
        if not any(BASE.glob("*.json")):
            print("baseline empty; inspect traces then run --update")
        return 1 if regressed else 0
    finally:
        if xvfb:
            xvfb.terminate()

if __name__ == "__main__":
    sys.exit(main())
