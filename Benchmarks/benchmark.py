#!/usr/bin/env python3
"""离线中文输入法评测，直接运行 python3 benchmark.py 即可。"""
import argparse
import csv
import math
import os
from datetime import datetime
from pathlib import Path
import sqlite3
import statistics
import subprocess
import sys

from corpus import HERE, SCENARIOS, read, write, sha, check, generate

ROOT = HERE.parent
CACHE = Path.home()/"Library/Caches/ShuiBlindBench"
CONFIG = read(HERE/"paths.local.json") if (HERE/"paths.local.json").exists() else {}
HARNESS = Path(os.environ.get("IME_HARNESS", CONFIG.get("harness", HERE/"ios")))
ONEBOARD = Path(os.environ.get("ONEBOARD_ENGINE", CONFIG.get("oneboard",ROOT.parent/"OneBoard/InputEngine")))
LABELS = dict(zip(SCENARIOS, "标准全拼 全简混输 纯首字母 邻键或换位 漏字母 简拼加错漏 标准九键 九键简拼 九键错漏".split()))


def reveal(path):
    if os.environ.get("IME_SHOW_RESULT") == "1" and path.exists():
        subprocess.run(["open", "-R", str(path)] if path.is_file() else ["open", str(path)], check=False)


def batches():
    return sorted(p.parent for p in (HERE/"runs").glob("*/metadata.json"))


def load_batch(name):
    choices = batches()
    if name == "latest" and choices:
        return choices[-1]
    for directory in choices:
        if directory.name == name:
            return directory
    raise ValueError("没有找到该批次，请先生成一批语料。")


def build():
    for path in ["Resources/Mandarin_full.t9", "Resources/RimeData/wanxiang-lts-zh-hans.gram"]:
        if not (ROOT/path).is_file():
            raise ValueError(f"缺少 {path}，生成语料可单独用 --generate-only。")
    print("正在检查 Swift Release 评测程序，首次编译需要一些时间…", flush=True)
    cmd = ["swift","build","--scratch-path",str(CACHE/"spm"),"-c","release","--product","T9Benchmark"]
    subprocess.run(cmd, cwd=ROOT, check=True)
    return CACHE/"spm/release/T9Benchmark"


def make_csv(path, rows, recs):
    with path.open("w", encoding="utf-8-sig", newline="") as f:
        w = csv.writer(f)
        w.writerow(["ID","场景","领域","句长","目标","拼音","标准键","实际键","正确排名（0为前20未见）","首选","候选前五","耗时毫秒"])
        for r in recs:
            x = rows[r["id"]]
            w.writerow([r["id"],LABELS[x["scenario"]],x["domain"],len(x["text"]),x["text"],x["pinyin"],
                        x["standardKeys"],x["keys"],r["rank"],r["top1"]," | ".join(r["top5"]),round(r["elapsedMs"],3)])


def pairing(a,b):
    if not a or a.keys() != b.keys():
        raise ValueError("两组评测 ID 不匹配，停止比较")
    diffs = [int(a[i])-int(b[i]) for i in a]
    mean = statistics.mean(diffs)*100
    margin = statistics.stdev(diffs)*196/math.sqrt(len(diffs)) if len(diffs)>1 else 0
    return (f"首选净差 {mean:+.2f} 个百分点，近似 95% 区间 [{mean-margin:+.2f}, {mean+margin:+.2f}]。"
            f"仅前者命中 {diffs.count(1)} 句，仅后者命中 {diffs.count(-1)} 句，"
            f"双方命中 {sum(a[i] and b[i] for i in a)} 句，双方未命中 {sum(not a[i] and not b[i] for i in a)} 句。")


def rate(s):
    return " | ".join(f"{s[k]*100/s['count']:.2f}%" for k in ("top1","top3","top5"))


def mac_test(binary, folder, rows, out, args):
    old = sorted(folder.glob("mac_*/records.json"))
    selected = rows
    if args.failures:
        if not old:
            raise ValueError("当前批次尚未完成 Mac 整批评测，请先复测上一次语料。")
        failed = {r["id"] for r in read(old[-1]) if r["rank"] != 1}
        selected = [x for x in rows if x["id"] in failed]
    if args.scenario:
        selected = [x for x in selected if x["scenario"] == args.scenario]
    if not selected:
        raise ValueError("筛选后没有样本。")
    corpus = folder/"corpus_1000.json"
    if len(selected) < len(rows):
        corpus = out/"subset.json"
        write(corpus,selected)
    cmd = [str(binary),"--json-corpus",str(corpus),"--desktop-wanxiang","--jobs",str(args.jobs),
           "--label",folder.name,"--dump-json",str(out/"summary.json"),
           "--dump-records",str(out/"raw.json"),"--t9-strength",args.t9_strength,
           "--decoding-profile",args.decoding_profile]
    print(f"正在测评 {len(selected)} 句，Mac 引擎整串解码…",flush=True)
    subprocess.run(cmd,cwd=ROOT,check=True,env={**os.environ,"SWIFT_DETERMINISTIC_HASHING":"1"})
    summary = read(out/"summary.json")
    recs = read(out/"raw.json")
    if [r["id"] for r in recs] != [r["id"] for r in selected] or any(
            r["expected"] != x["text"] or r["keys"] != x["keys"] for r,x in zip(recs,selected)):
        raise ValueError("评测逐句数据与输入不符，请检查评测程序版本")
    make_csv(out/"comparison.csv",rows,recs)
    make_csv(out/"failures.csv",rows,[r for r in recs if r["rank"]!=1])
    lines = ["# 睡睡 · Mac 离线评测","",f"批次 `{folder.name}`，共 {len(recs)} 句。全量词库与万象语法，26 键标准纠错，九键纠错 `{args.t9_strength}`，候选偏好 `{args.decoding_profile}`。",
             "", "本轮测量整串输入的引擎候选，不含 iPhone 界面、端侧异步重排及逐键延迟。","",
             "| 场景 | 句数 | Top-1 | Top-3 | Top-5 | 字级 |","|---|---:|---:|---:|---:|---:|",
             f"| 合计 | {len(recs)} | "+" | ".join(f"{summary[k+'Pct']:.2f}%" for k in ("top1","top3","top5","charAcc"))+" |"]
    for s in summary["scenarios"]:
        lines.append(f"| {LABELS[s['scenario']]} | {s['count']} | {rate(s)} | {s['charHits']*100/s['charTotal']:.2f}% |")
    if old and len(selected)==len(rows):
        lines.extend(["","## 本轮与上次同题 Mac 结果","",f"前者为本轮，后者为 `{old[-1].parent.name}`。",
                      "",pairing(*[{r["id"]: r["rank"]==1 for r in rs} for rs in (recs,read(old[-1]))])])
    lines += ["","[逐句对照](comparison.csv) · [首选未命中](failures.csv) · [完整统计](summary.json)"]
    (out/"report.md").write_text("\n".join(lines)+"\n",encoding="utf-8")
    write(out/"config.json",dict(corpus=sha(corpus),engine=sha(binary),t9=args.t9_strength,decodingProfile=args.decoding_profile,jobs=args.jobs,deterministicHash=True,
          lexicon=sha(ROOT/"Resources/Mandarin_full.t9"),grammar=sha(ROOT/"Resources/RimeData/wanxiang-lts-zh-hans.gram")))
    (out/"raw.json").rename(out/"records.json")


def history():
    groups = {}
    for folder in batches():
        for path in sorted(folder.glob("mac_*/records.json")):
            config = read(path.parent/"config.json")
            key = tuple(config[k] for k in ("engine","lexicon","grammar","t9"))
            groups.setdefault(key,{})[folder.name] = read(path.parent/"summary.json")["top1Pct"]
    if not groups:
        print("暂无已完成的 Mac 整批成绩。")
    for key, values in groups.items():
        print(f"引擎 {key[0][:8]}，词库 {key[1][:8]}，语法 {key[2][:8]}，九键纠错 {key[3]}，共 {len(values)} 批")
        for batch, score in list(values.items())[-10:]:
            print(f"  {batch}  首选 {score:.2f}%")
        for n in (3,5,10):
            if len(values)>=n:
                vals=list(values.values())[-n:]
                print(f"近 {n} 批均值 {statistics.mean(vals):.2f}%，最低 {min(vals):.2f}%，最高 {max(vals):.2f}%，标准差 {statistics.stdev(vals):.2f}")
    print("历史文件夹", HERE/"runs")
    reveal(HERE/"runs")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    mode = p.add_mutually_exclusive_group()
    mode.add_argument("--replay",metavar="批次或latest")
    mode.add_argument("--new",action="store_true",help="新题（默认）")
    mode.add_argument("--history",action="store_true")
    p.add_argument("--generate-only",action="store_true",help="只生成语料或校验回放")
    p.add_argument("--seed",type=int,help="指定随机种子，仍排除历史题；精确复现请用 --replay")
    p.add_argument("--pool",type=Path,help="指定外部带注音 TSV，严格只抽样该文件")
    p.add_argument("--jobs",type=int,choices=range(1,9),default=4)
    p.add_argument("--t9-strength",choices=["off","standard","enhanced","conservative"],default="off")
    p.add_argument("--decoding-profile",choices=["daily","sentence"],default="daily",help="候选偏好：daily(日常均衡) 或 sentence(整句优先)")
    p.add_argument("--rounds",type=int,default=1)
    p.add_argument("--count",type=int,choices=[1000],default=1000)
    p.add_argument("--scenario",choices=SCENARIOS)
    p.add_argument("--failures",action="store_true")
    p.add_argument("--compare",action="store_true",help="iPhone 真机同题比较两款输入法")
    p.add_argument("--device",help="指定已配对的 iPhone UDID")
    args=p.parse_args()
    if args.history:
        return history()
    if args.failures:
        if args.new:
            p.error("失败样本需要历史批次")
        args.replay = args.replay or "latest"
    if args.replay and (args.seed is not None or args.pool or args.rounds!=1):
        p.error("回放时不使用新种子、语料源或多轮选项")
    if args.rounds<1 or args.rounds>100:
        p.error("轮次范围为 1–100")
    if (args.compare or args.generate_only) and (args.failures or args.scenario or args.t9_strength!="off"):
        p.error("筛选和纠错选项仅适用于 Mac 评测")
    if args.compare and args.generate_only:
        p.error("请选择生成或真机对比")
    if args.compare:
        from ios_compare import compare, preflight
        device = preflight(HARNESS, ONEBOARD, args.device)
    elif not args.generate_only:
        binary=build()
    for i in range(args.rounds):
        folder=load_batch(args.replay) if args.replay else generate(
            HERE,None if args.seed is None else args.seed+i,HARNESS/"corpus_10k.json",args.pool)
        corpus=folder/"corpus_1000.json"
        if sha(corpus)!=read(folder/"metadata.json")["sha256"]:
            raise ValueError("语料校验失败，原文件已改变。")
        rows=read(corpus)
        check(rows)
        print(f"第 {i+1}/{args.rounds} 批，校验通过，26 键与九键各 500 句。\n{corpus}",flush=True)
        if args.generate_only:
            if i == args.rounds-1:
                reveal(corpus)
            continue
        prefix = "ios" if args.compare else "subset" if args.failures or args.scenario else "mac"
        out = folder/(prefix+"_"+datetime.now().strftime("%Y%m%d_%H%M%S_%f"))
        out.mkdir()
        if args.compare:
            compare(HARNESS, ONEBOARD, device, corpus, rows, out, pairing)
        else:
            mac_test(binary,folder,rows,out,args)
        print("评测报告",out/"report.md",flush=True)
        if i == args.rounds-1:
            reveal(out/"report.md")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, sqlite3.Error, subprocess.CalledProcessError) as e:
        sys.exit(f"未完成：{e}")
