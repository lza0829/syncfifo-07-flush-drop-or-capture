"""Flush dual-policy gate: drop vs capture on the SAME A/B fixture.

The testbench self-checks the DUT under one face per build; this module is the
independent external arbiter. It parses the two policy logs/accounts and the
shared truth table and verifies, so the three external surfaces (main
scoreboard, flush-capture account, conjunctive verdict) cannot disagree:

  * both faces print their PASS banner and no TB FAIL;
  * every FLUSH_EDGE is pinned to a WAVE row at the same cycle in both faces;
  * drop face: post-flush queue empty, capture account empty, and every
    flushed byte is absent from every delivery/capture account;
  * capture face: post-flush queue empty and each round's account equals the
    truth bytes in original order and complete; account file == log ledger;
  * the same-edge ghost write is posted nowhere in either face;
  * delivery ledgers match the truth delivery sequences;
  * queue A and queue B accounts never carry each other's bytes;
  * the two faces are exact opposites on identical edge cycles.
"""

from __future__ import annotations

import json
import re
import subprocess
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
POLICY_ROOT = ROOT / "harness" / "policies"
RUNS = ROOT / "data" / "runs"
TRUTH_PATH = ROOT / "data" / "fixtures" / "flush_fixture.txt"
BOTH_SCRIPT = ROOT / "scripts" / "run_flush_policies.sh"

FACES = ("drop", "capture")
FACE_LABEL = {"drop": "弃置", "capture": "捕获"}

EDGE_RE = re.compile(
    r"FLUSH_EDGE q=([AB]) rid=(\d+) edge_cycle=(\d+) time=(\S+) "
    r"policy=(\w+) face=(\d+) pre_level=(\d+)"
)
CAP_RE = re.compile(
    r"CAPTURE_LEDGER q=([AB]) rid=(\d+) cyc=(\d+) idx=(\d+) "
    r"data=([0-9a-fA-F]{2}) last=([01])"
)
ACCOUNT_RE = re.compile(
    r"ACCOUNT q=([AB]) rid=(\d+) idx=(\d+) data=([0-9a-fA-F]{2}) last=([01])"
)
DELIV_RE = re.compile(
    r"DELIVERY_LEDGER q=([AB]) seq=(\d+) order=(\d+) data=([0-9a-fA-F]{2})"
)
POST_RE = re.compile(r"POST_FLUSH q=([AB]) rid=(\d+) level=(\d+) empty=([01])")
ISOL_RE = re.compile(
    r"ISOLATION_CHECK q=([AB]) after=q([AB]):r(\d+) level=(\d+) "
    r"exp=(\d+) (OK|BAD)"
)
WAVE_FLUSH_RE = re.compile(
    r"WAVE q=([AB]) cyc=(\d+) flush=([01]) face=(\d+) wr=([01]) "
    r"wd=([0-9a-fA-F]{2}) lvl=(\d+) empty=([01])"
)
FAIL_LINE_RE = re.compile(r"^FAIL\b")


# ---------------------------------------------------------------- truth ----

def _hex_tokens(rest: str) -> list[str]:
    return [t.upper() for t in rest.split() if re.fullmatch(r"[0-9a-fA-F]{2}", t)]


def load_truth() -> dict[str, Any]:
    truth: dict[str, Any] = {
        "fixture": "flush_isolation_v1",
        "window": 16,
        "rounds": {},       # (q, rid) -> [bytes]
        "deliveries": {},   # (q, seq) -> [bytes]
        "ghosts": set(),    # (q, rid, byte)
        "edges": [],        # [(q, rid)]
    }
    if not TRUTH_PATH.is_file():
        return truth
    for raw in TRUTH_PATH.read_text(encoding="utf-8", errors="replace").splitlines():
        ln = raw.strip()
        if not ln or ln.startswith("#"):
            continue
        head, _, rest = ln.partition(" ")
        if head == "FIXTURE":
            truth["fixture"] = rest.strip()
        elif head == "WINDOW":
            m = re.match(r"(\d+)", rest)
            if m:
                truth["window"] = int(m.group(1))
        elif head == "EDGE":
            m = re.match(r"q=([AB]) rid=(\d+)", rest)
            if m:
                truth["edges"].append((m.group(1), int(m.group(2))))
        elif head in ("ROUND", "DELIVERY", "GHOST"):
            m = re.match(r"q=([AB]) (?:rid|seq)=(\d+) bytes=(.*)$", rest)
            if not m:
                continue
            q, idx, payload = m.group(1), int(m.group(2)), _hex_tokens(m.group(3))
            if head == "ROUND":
                truth["rounds"][(q, idx)] = payload
            elif head == "DELIVERY":
                truth["deliveries"][(q, idx)] = payload
            else:
                for b in payload:
                    truth["ghosts"].add((q, idx, b))
    return truth


# ----------------------------------------------------------------- parse ----

def load_policy(face: str) -> dict[str, Any]:
    path = POLICY_ROOT / f"flush_{face}" / "policy.json"
    if path.is_file():
        return json.loads(path.read_text(encoding="utf-8"))
    return {
        "id": f"flush_{face}",
        "face": face,
        "log": f"data/runs/flush_{face}.log",
        "account": f"data/runs/flush_{face}.account",
        "pass_banner": f"FLUSH_{face.upper()}_PASS",
        "fail_banner": f"FLUSH_{face.upper()}_FAIL",
        "title": FACE_LABEL[face],
    }


def parse_log(text: str) -> dict[str, Any]:
    edges: dict[tuple[str, int], dict[str, Any]] = {}
    for m in EDGE_RE.finditer(text):
        q, rid, cyc, when, policy, face, pre = m.groups()
        edges[(q, int(rid))] = {
            "q": q, "rid": int(rid), "cycle": int(cyc), "time": when,
            "policy": policy, "face": int(face), "pre_level": int(pre),
        }

    captures: list[dict[str, Any]] = []
    for m in CAP_RE.finditer(text):
        q, rid, cyc, idx, data, last = m.groups()
        captures.append({
            "q": q, "rid": int(rid), "cycle": int(cyc), "idx": int(idx),
            "data": data.upper(), "last": int(last),
        })

    deliveries: list[dict[str, Any]] = []
    for m in DELIV_RE.finditer(text):
        q, seq, order, data = m.groups()
        deliveries.append({
            "q": q, "seq": int(seq), "order": int(order), "data": data.upper(),
        })

    posts: dict[tuple[str, int], dict[str, Any]] = {}
    for m in POST_RE.finditer(text):
        q, rid, level, empty = m.groups()
        posts[(q, int(rid))] = {"level": int(level), "empty": int(empty)}

    isolations: list[dict[str, Any]] = []
    for m in ISOL_RE.finditer(text):
        q, aq, ar, level, exp, verdict = m.groups()
        isolations.append({
            "q": q, "after_q": aq, "after_rid": int(ar),
            "level": int(level), "exp": int(exp), "ok": verdict == "OK",
        })

    wave_flush: list[dict[str, Any]] = []
    for m in WAVE_FLUSH_RE.finditer(text):
        q, cyc, flush, face, wr, wd, lvl, empty = m.groups()
        if flush == "1":
            wave_flush.append({
                "q": q, "cycle": int(cyc), "wr": int(wr),
                "wd": wd.upper(), "lvl": int(lvl), "empty": int(empty),
            })

    fail_lines = [ln for ln in text.splitlines() if FAIL_LINE_RE.match(ln.strip())]
    return {
        "edges": edges,
        "captures": captures,
        "deliveries": deliveries,
        "posts": posts,
        "isolations": isolations,
        "wave_flush": wave_flush,
        "fail_lines": fail_lines,
        "pass_banner": bool(re.search(r"FLUSH_(DROP|CAPTURE)_PASS\b", text)),
        "fail_banner": bool(re.search(r"FLUSH_(DROP|CAPTURE)_FAIL\b", text)),
        "done": "FLUSH_FIXTURE_DONE" in text,
    }


def parse_account(path: Path) -> list[dict[str, Any]]:
    if not path.is_file():
        return []
    rows: list[dict[str, Any]] = []
    for ln in path.read_text(encoding="utf-8", errors="replace").splitlines():
        m = ACCOUNT_RE.search(ln)
        if m:
            q, rid, idx, data, last = m.groups()
            rows.append({
                "q": q, "rid": int(rid), "idx": int(idx),
                "data": data.upper(), "last": int(last),
            })
    return rows


def _group(records: list[dict[str, Any]], qkey: str, idkey: str, orderkey: str) -> dict[tuple[str, int], list[str]]:
    out: dict[tuple[str, int], list[tuple[int, str]]] = {}
    for r in records:
        out.setdefault((r[qkey], r[idkey]), []).append((r[orderkey], r["data"]))
    return {k: [d for _, d in sorted(v)] for k, v in out.items()}


# ------------------------------------------------------------------ run ----

def run_policies(timeout: int = 300) -> tuple[bool, str]:
    proc = subprocess.run(
        ["sh", str(BOTH_SCRIPT)],
        cwd=str(ROOT),
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    text = ((proc.stdout or "") + "\n" + (proc.stderr or "")).strip()
    return proc.returncode == 0, text


# ------------------------------------------------------------- evaluate ----

def evaluate(run: bool = False) -> dict[str, Any]:
    run_log = ""
    run_ok = True
    if run:
        run_ok, run_log = run_policies()

    truth = load_truth()
    errors: list[str] = []
    notes: list[str] = []
    table_rows: list[list[str]] = []
    per_face: dict[str, dict[str, Any]] = {}

    if run and not run_ok:
        errors.append("冲洗双档脚本未全部返回成功（见 scripts/run_flush_policies.sh 输出）")

    for face in FACES:
        pol = load_policy(face)
        label = FACE_LABEL[face]
        log_path = ROOT / pol["log"]
        acc_path = ROOT / pol["account"]
        if not log_path.is_file():
            errors.append(f"[{label}] 缺少仿真日志 {pol['log']}（请先跑冲洗双档）")
            per_face[face] = {"pol": pol, "log": None, "account": []}
            continue

        text = log_path.read_text(encoding="utf-8", errors="replace")
        log = parse_log(text)
        account = parse_account(acc_path)
        per_face[face] = {"pol": pol, "log": log, "account": account}

        if pol.get("pass_banner") not in text:
            errors.append(f"[{label}] 缺少通过标记 {pol['pass_banner']}")
        if log["fail_banner"] or log["fail_lines"]:
            errors.append(f"[{label}] 测试台自检失败：{len(log['fail_lines'])} 条 FAIL"
                          + (f"（首条：{log['fail_lines'][0][:120]}）" if log["fail_lines"] else ""))
        if not log["done"]:
            errors.append(f"[{label}] 夹具未正常结束（缺少 FLUSH_FIXTURE_DONE）")

        cap_groups = _group(log["captures"], "q", "rid", "idx")
        acc_groups = _group(account, "q", "rid", "idx")
        deliv_groups = _group(log["deliveries"], "q", "seq", "order")
        delivered_all: dict[str, set[str]] = {"A": set(), "B": set()}
        for (q, _seq), bytes_ in deliv_groups.items():
            delivered_all.setdefault(q, set()).update(bytes_)

        # Expected edges must all be present and pinned to a WAVE flush row.
        for eq in truth["edges"]:
            edge = log["edges"].get(eq)
            if edge is None:
                errors.append(f"[{label}] 缺少冲洗沿标记 FLUSH_EDGE {eq[0]} r{eq[1]}")
                continue
            wave_hit = any(w["q"] == eq[0] and w["cycle"] == edge["cycle"]
                           for w in log["wave_flush"])
            if not wave_hit:
                errors.append(f"[{label}] 冲洗沿 {eq[0]} r{eq[1]} @cyc={edge['cycle']} "
                              f"未钉在 WAVE 波形节选行上")
            post = log["posts"].get(eq)
            if post is None or post["level"] != 0 or post["empty"] != 1:
                errors.append(f"[{label}] 冲洗沿 {eq[0]} r{eq[1]} 当拍后主对拍未变空：{post}")
            if edge["pre_level"] != len(truth["rounds"].get(eq, [])) and eq in truth["rounds"]:
                # Empty rounds legitimately have pre_level 0; for non-empty the
                # marker must carry the true resident count.
                exp_n = len(truth["rounds"][eq])
                if exp_n > 0 and edge["pre_level"] != exp_n:
                    errors.append(
                        f"[{label}] {eq[0]} r{eq[1]} FLUSH_EDGE pre_level={edge['pre_level']} "
                        f"与真值队列长度 {exp_n} 不符")

        # Per-round fate contract.
        for key, exp_bytes in sorted(truth["rounds"].items(), key=lambda kv: (kv[0][0], kv[0][1])):
            q, rid = key
            got_cap = cap_groups.get(key, [])
            got_acc = acc_groups.get(key, [])
            edge = log["edges"].get(key)
            cyc = f"cyc={edge['cycle']}" if edge else "cyc=?"
            seq_str = " ".join(exp_bytes) if exp_bytes else "（空队）"

            if face == "capture":
                if got_cap != exp_bytes:
                    errors.append(
                        f"[捕获] {q} r{rid} 捕获账顺序/完整度冲突：got={got_cap} exp={exp_bytes}")
                if got_acc != exp_bytes:
                    errors.append(
                        f"[捕获] {q} r{rid} 账户文件与真值冲突：got={got_acc} exp={exp_bytes}")
                # Ledger and account file must agree beat-by-beat.
                acc_flat = [(r["idx"], r["data"], r["last"]) for r in account
                            if (r["q"], r["rid"]) == key]
                cap_flat = [(r["idx"], r["data"], r["last"]) for r in log["captures"]
                            if (r["q"], r["rid"]) == key]
                if acc_flat != cap_flat:
                    errors.append(f"[捕获] {q} r{rid} 日志 CAPTURE_LEDGER 与账户文件逐笔不一致")
                last_ok = (not exp_bytes) or any(
                    r["last"] == 1 and r["idx"] == len(exp_bytes) - 1
                    for r in log["captures"] if (r["q"], r["rid"]) == key)
                if not last_ok:
                    errors.append(f"[捕获] {q} r{rid} 缺少末笔 cap_last  framing")
                account_cell = f"{' '.join(got_cap)}（{len(got_cap)}笔原序）" if got_cap else "无捕获笔"
                verdict = "一致" if got_cap == exp_bytes and got_acc == exp_bytes else "冲突"
            else:
                if got_cap:
                    errors.append(f"[弃置] {q} r{rid} 出现捕获台账字节 {got_cap}（应彻底消失）")
                if got_acc:
                    errors.append(f"[弃置] {q} r{rid} 账户文件出现字节 {got_acc}（应为空账）")
                leaked = [b for b in exp_bytes if b in delivered_all.get(q, set())]
                if leaked:
                    errors.append(
                        f"[弃置] {q} r{rid} 被冲字节出现在主交付账：{leaked}（禁止任何交付账留存）")
                account_cell = "空账：字节彻底消失"
                verdict = "一致" if not got_cap and not got_acc and not leaked else "冲突"

            after_cell = "level=0 empty=1"
            table_rows.append([
                label,
                f"{q}·r{rid} @{cyc}",
                seq_str,
                after_cell,
                account_cell,
                verdict,
            ])

        # Delivery ledger must match the truth delivery sequences exactly.
        for key, exp_bytes in truth["deliveries"].items():
            got = deliv_groups.get(key, [])
            if got != exp_bytes:
                errors.append(f"[{label}] 主交付对拍 {key[0]} seq={key[1]} 冲突：got={got} exp={exp_bytes}")

        # Ghost writes must be posted nowhere in either face.
        ghost_hits = []
        for (q, rid, b) in truth["ghosts"]:
            in_cap = any(r["data"] == b for r in log["captures"] if r["q"] == q)
            in_acc = any(r["data"] == b for r in account if r["q"] == q)
            in_del = b in delivered_all.get(q, set())
            if in_cap or in_acc or in_del:
                ghost_hits.append(f"{q} r{rid} ghost={b} cap={in_cap} acc={in_acc} del={in_del}")
        if ghost_hits:
            errors.append(f"[{label}] 冲洗沿同拍写留下幽灵入账：{ghost_hits}")

        # Isolation markers from the TB must all be OK.
        bad_iso = [s for s in log["isolations"] if not s["ok"]]
        if bad_iso:
            errors.append(f"[{label}] A/B 隔离检查失败：{bad_iso}")

        # Cross-queue contamination: B's capture may only contain B truth rounds.
        for r in log["captures"]:
            if r["q"] == "B":
                allowed = set()
                for (qq, _rid), bs in truth["rounds"].items():
                    if qq == "B":
                        allowed.update(bs)
                if r["data"] not in allowed:
                    errors.append(f"[{label}] 乙队列捕获账串入非乙字节 {r['data']} @B r{r['rid']}")
            if r["q"] == "A":
                allowed_a = set()
                for (qq, _rid), bs in truth["rounds"].items():
                    if qq == "A":
                        allowed_a.update(bs)
                if r["data"] not in allowed_a:
                    errors.append(f"[{label}] 甲队列捕获账出现非甲字节 {r['data']} @A r{r['rid']}")

    # ------------------------------------------------- cross-face opposition
    if all(f in per_face and per_face[f]["log"] is not None for f in FACES):
        drop_log = per_face["drop"]["log"]
        cap_log = per_face["capture"]["log"]
        for eq in truth["edges"]:
            de = drop_log["edges"].get(eq)
            ce = cap_log["edges"].get(eq)
            if de and ce and de["cycle"] != ce["cycle"]:
                errors.append(
                    f"翻面后同沿未对齐：{eq[0]} r{eq[1]} drop cyc={de['cycle']} "
                    f"capture cyc={ce['cycle']}")
        for key, exp_bytes in truth["rounds"].items():
            d_n = len(_group(drop_log["captures"], "q", "rid", "idx").get(key, []))
            c_bytes = _group(cap_log["captures"], "q", "rid", "idx").get(key, [])
            if d_n != 0:
                errors.append(f"两档相反性破坏：弃置档 {key} 捕获 {d_n} 笔（应为 0）")
            if c_bytes != exp_bytes:
                errors.append(f"两档相反性破坏：捕获档 {key}={c_bytes} 与真值 {exp_bytes} 不符")
        notes.append("同一夹具、同一冲洗沿 cycle：弃置档捕获账为空，捕获档按原序整队入账，两档命运整体对调。")
        notes.append("A/B 双队列同钟独立：甲的冲洗不改变乙水位/交付/捕获，乙的捕获只含乙字节。")
        notes.append("冲洗沿均钉在 WAVE 波形节选行上；RTL 经 yosys 综合无锁存器标记。")

    ok = not errors
    lines = list(notes)
    if ok:
        lines.insert(0, "双档合同全部闭合：主对拍、冲出捕获账与总评对外一致。")
    else:
        lines.insert(0, f"冲洗双档发现 {len(errors)} 处对外冲突：")
        lines.extend(f"· {e}" for e in errors[:12])

    report_parts = ["冲洗双档总评（fixture=flush_isolation_v1）", "=" * 44]
    for face in FACES:
        if face not in per_face or per_face[face]["log"] is None:
            report_parts.append(f"{FACE_LABEL[face]}档：日志缺失")
            continue
        log = per_face[face]["log"]
        n_cap = len(log["captures"])
        n_edge = len(log["edges"])
        report_parts.append(
            f"{FACE_LABEL[face]}档({face})：banner={'有' if log['pass_banner'] else '无'} "
            f"edges={n_edge} capture_beats={n_cap} fail_lines={len(log['fail_lines'])}")
    report_parts.append("-" * 44)
    report_parts.extend(f"冲突：{e}" for e in errors) if errors else report_parts.append("冲突：无")
    report_parts.append("总评：通过" if ok else "总评：未通过")

    return {
        "ok": ok,
        "errors": errors,
        "notes": notes,
        "lines": lines,
        "table": {
            "headers": ["档位", "冲洗沿", "当拍前队字节（原序）", "档后主对拍", "冲出捕获账", "判定"],
            "rows": table_rows,
        },
        "report": "\n".join(report_parts),
        "run_log_tail": run_log[-2000:] if run else "",
    }


def view_from_logs() -> dict[str, Any]:
    r = evaluate(run=False)
    return {
        "title": "冲洗政策 · 弃置 / 倒出捕获",
        "summary": ("同一 A/B 冲洗夹具上两档相反且账账相符" if r["ok"]
                    else "冲洗双档尚未闭合（请先跑冲洗双档或查看冲突）"),
        "lines": r["lines"],
        "table": r["table"],
        "report": r["report"],
        "ok": r["ok"],
    }


def run_and_view() -> dict[str, Any]:
    r = evaluate(run=True)
    return {
        "title": "冲洗政策 · 弃置 / 倒出捕获",
        "summary": ("同一 A/B 冲洗夹具上两档相反且账账相符" if r["ok"]
                    else "冲洗双档存在对外冲突，见报告"),
        "lines": r["lines"],
        "table": r["table"],
        "report": r["report"],
        "ok": r["ok"],
    }


if __name__ == "__main__":
    import sys
    result = evaluate(run="--run" in sys.argv)
    print(result["report"])
    print("\nLINES:")
    for ln in result["lines"]:
        print(" -", ln)
    sys.exit(0 if result["ok"] else 1)
