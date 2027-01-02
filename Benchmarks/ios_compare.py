"""Prepare private copies of both existing XCTest hosts, never overwrite the old corpus."""
import base64
import csv
import json
import re
import shutil
import subprocess
import tempfile
from pathlib import Path
from corpus import HERE, sha, write

TARGETS = {"ShuiShuiBench":"testBenchmarkShuiShuiFullGram","OneBoardBench":"testBenchmarkOneBoard"}


def preflight(harness, oneboard, device):
    for path in [harness/name for name in TARGETS]+[oneboard/"Packages/ShuiShuiKit",
                  oneboard/"Resources/LibIMEData", HERE.parent/"Resources/Mandarin_full.t9",
                  HERE.parent/"Resources/RimeData/wanxiang-lts-zh-hans.gram"]:
        if not path.exists():
            raise ValueError(f"真机评测缺少 {path}，请检查 Benchmarks/paths.local.json。Mac 评测和出题不需要 OneBoard。")
    if device:
        return device
    result = subprocess.run(["xcrun","xctrace","list","devices"],capture_output=True,text=True,check=True)
    lines = (result.stdout+result.stderr).split("== Devices ==")[-1].split("==")[0]
    ids = re.findall(r"\(([A-Fa-f0-9]{8}-[A-Fa-f0-9]{16})\)", lines)
    if len(ids)!=1:
        raise ValueError("请连接并解锁一台已配对的 iPhone。多台设备时使用 --device 设备UDID。")
    return ids[0]


def prepare(name, harness, oneboard, corpus, work):
    copy = work/name
    shutil.copytree(harness/name,copy,ignore=shutil.ignore_patterns('xcuserdata','project.xcworkspace','._*'))
    root = HERE.parent if name=="ShuiShuiBench" else oneboard
    project = copy/(name+".xcodeproj")
    pbx = project/"project.pbxproj"
    source = pbx.read_text()
    # Keep the resource basename expected by the original XCTest code.
    staged = copy/"corpus_10k.json"
    shutil.copyfile(corpus,staged)
    for key, path in {"corpus_10k.json":staged,"Packages/ShuiShuiKit":root/"Packages/ShuiShuiKit",
                     "Packages/ShuiShuiLogic":root/"Packages/ShuiShuiLogic",
                     "Resources/LibIMEData":root/"Resources/LibIMEData",
                     "Resources/Mandarin_full.t9":root/"Resources/Mandarin_full.t9",
                     "Resources/RimeData/wanxiang-lts-zh-hans.gram":root/"Resources/RimeData/wanxiang-lts-zh-hans.gram"}.items():
        source=re.sub(r'"[^"\n]*/'+re.escape(key)+r'"',lambda _: '"'+str(path)+'"',source)
    if str(staged) not in source:
        raise ValueError("工程的语料资源路径已变化，未启动真机评测。")
    pbx.write_text(source)
    test=copy/(name+"Tests.swift")
    src=test.read_text()
    src=re.sub(r'XCTAssert\w+\(corpus.count, [^\n]+\)', 'XCTAssertEqual(corpus.count, 1000)',src)
    src=src.replace("let dirs = RimeDataProvisioner.directories()", "").replace(
        "try? FileManager.default.removeItem(at: dirs.userDataDir)", "")
    if "removeItem(" in src or "XCTAssertEqual(corpus.count, 1000)" not in src:
        raise ValueError("XCTest 入口已经改变，请先检查数据隔离。")
    src=src.replace("/5000 phys","/500 phys").replace("idx + 1) % 1000", "idx + 1) % 100")
    test.write_text(src)
    core=copy/"BenchCore.swift"
    src=core.read_text().replace("final class BenchRecorder {", """final class BenchRecorder {
    private var samples: [(Int, String, String, [String])] = []""").replace(
        "let sentenceMs = keyLatenciesMs.reduce", """samples.append((item.id, item.text, item.keys, candidates))
        let sentenceMs = keyLatenciesMs.reduce""").replace('print("===BENCH_JSON_END===")', '''print("===BENCH_JSON_END===")
            for (id, text, keys, candidates) in samples {
                if let row = try? JSONSerialization.data(withJSONObject: [id, text, keys, candidates] as [Any]) {
                    print("IME_ROW " + row.base64EncodedString())
                }
            }''')
    if "IME_ROW" not in src or "samples.append" not in src:
        raise ValueError("XCTest 统计程序不匹配")
    core.write_text(src)
    return project


def parse(log,rows):
    text=log.read_text(errors="replace")
    match=re.search("===BENCH_JSON_BEGIN===\\s*(.*?)\\s*===BENCH_JSON_END===",text,re.S)
    if not match:
        raise ValueError(f"未收到真机完整结果，请看 {log}")
    metrics=json.loads(match[1])
    by_id={}
    for data in re.findall(r"IME_ROW ([a-zA-Z0-9+/=]+)",text):
        i,target,keys,cs=json.loads(base64.b64decode(data))
        if not 0<=i<len(rows) or (target,keys)!=(rows[i]["text"],rows[i]["keys"]):
            raise ValueError("真机返回的语料与本批不符")
        by_id[i]=cs
    if len(by_id)!=len(rows) or metrics["totalSentences"]!=len(rows):
        raise ValueError(f"真机只收到 {len(by_id)} 条逐句结果，请检查 {log}")
    return metrics,by_id


def compare(harness,oneboard,device,corpus,rows,out,pairing):
    results={}
    for name,method in TARGETS.items():
        print(f"{name} 正在构建并串行跑真机，测试期间请保持连接。",flush=True)
        with tempfile.TemporaryDirectory() as tmp:
            project=prepare(name,harness,oneboard,corpus,Path(tmp))
            args=["xcodebuild","-project",str(project),"-scheme",name,"-configuration","Release",
                  "-destination",f"platform=iOS,id={device}","-derivedDataPath",str(Path(tmp)/"dd"),
                  "-parallel-testing-enabled","NO"]
            for stage,extra in [("build",["ENABLE_TESTABILITY=YES","build-for-testing"]),
                                ("run",[f"-only-testing:{name}Tests/{name}Tests/{method}","test-without-building"])]:
                log=out/f"{name}_{stage}.log"
                print(log,flush=True)
                with log.open("w") as f:
                    if subprocess.run(args+extra,stdout=f,stderr=subprocess.STDOUT).returncode:
                        raise RuntimeError(f"{name} 真机{stage}失败，请检查签名、连接和日志 {log}")
            results[name]=parse(log,rows)
            write(out/(name+".json"),dict(corpus=sha(corpus),metrics=results[name][0],candidates=results[name][1]))
    hits=[]
    report=["# iPhone 同题对比","","两组均取末键即时显示的候选。未删除任何已有用户词库。","",
            "| 引擎 | Top-1 | Top-3 | Top-5 | 字级 | 逐键 P99 |","|---|---:|---:|---:|---:|---:|"]
    for name,(metrics,cands) in results.items():
        hits.append({i:bool(cs) and cs[0]==rows[i]["text"] for i,cs in cands.items()})
        report.append(f"| {name} | "+" | ".join(f"{metrics['overall'][k]:.2%}" for k in ("top1","top3","top5","charAcc"))
                      +f" | {metrics['keystrokeLatencyMs']['all']['p99']:.3f} ms |")
    report.extend(["",pairing(*hits),"","[逐句结果](comparison.csv)"])
    with (out/"comparison.csv").open("w",encoding="utf-8-sig",newline="") as f:
        w=csv.writer(f)
        w.writerow(["ID","目标","按键","场景","睡睡前五","OneBoard前五"])
        for x in rows:
            w.writerow([x["id"],x["text"],x["keys"],x["scenario"]]+[" | ".join(cs[x["id"]]) for _,cs in results.values()])
    (out/"report.md").write_text("\n".join(report)+"\n")
