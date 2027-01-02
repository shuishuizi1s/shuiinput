"""Offline, stratified Chinese IME input generation. Python 3.9+, standard library."""
import hashlib
import json
import random
import re
import secrets
import sqlite3
from collections import Counter, defaultdict
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCENARIOS = dict(p26_std=84, p26_jianpin=84, p26_initials=83, p26_typo=83,
                 p26_omit=83, p26_mixed=83, t9_std=167, t9_jianpin=167, t9_noisy=166)
SIZES = [(2, 5, 200), (6, 8, 250), (9, 13, 300), (14, 20, 200), (21, 30, 50)]
T9 = str.maketrans({ch: str(i) for i, group in enumerate(
    "abc def ghi jkl mno pqrs tuv wxyz".split(), 2) for ch in group})
ADJ = {}
for rows in (["qwertyuiop", "asdfghjkl", "zxcvbnm"], [" 23", "456", "789"]):
    pos = {ch: (i + ([0, .25, .75][j] if ch.isalpha() else 0), j)
           for j, row in enumerate(rows) for i, ch in enumerate(row) if ch != " "}
    for ch, (x, y) in pos.items():
        ADJ[ch] = [c for c, (u, v) in pos.items() if c != ch and abs(u-x) <= 1 and abs(v-y) <= 1
                   and (ch.isalpha() or x == u or y == v)]


def write(path, obj):
    path.write_text(json.dumps(obj, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def sha(path):
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1024*1024), b""):
            digest.update(block)
    return digest.hexdigest()


def lines(name):
    for line in (HERE / name).read_text(encoding="utf-8").splitlines():
        if line.strip() and not line.startswith("#"):
            yield line.strip()


PATTERNS = {key: choices for key, *choices in map(str.split, lines("patterns.txt"))}
READINGS = {key: py for key, *py in map(str.split, lines("readings.txt"))}
ACTIONS = defaultdict(list)
for rule in lines("phrases.txt"):
    domain, verbs, objects = rule.split("|")
    ACTIONS[domain].extend(v + (o if o != "-" else "") for v in verbs.split() for o in objects.split())


def pronounce(text):
    result = []
    i = 0
    while i < len(text):
        word = text[i:i+2]
        if word not in READINGS:
            word = text[i]
        if word not in READINGS or len(READINGS[word]) != len(word):
            raise ValueError(f"缺少或错误的读音标注 {word}（{text}）")
        result.extend(READINGS[word])
        i += len(word)
    return result


def schedule(rng):
    # Exact global counts. Each scenario gets the same length mix up to rounding.
    buckets = [[] for _ in SIZES]
    for name, n in SCENARIOS.items():
        for j, (_, _, size) in enumerate(SIZES):
            buckets[j].extend([name] * (size*n//1000))
    left = [k for k, n in SCENARIOS.items() for _ in range(n-sum(b.count(k) for b in buckets))]
    rng.shuffle(left)
    for j, (lo, hi, size) in enumerate(SIZES):
        b = buckets[j]
        while len(b) < size:
            b.append(left.pop())
        # Rotate through all domains inside each scenario, and balance each bucket exactly.
        domains = list(ACTIONS)
        rng.shuffle(domains)
        names = list(SCENARIOS)
        rng.shuffle(names)
        offset = 0
        for name in names:
            for _ in range(b.count(name)):
                yield name, domains[offset % len(domains)], lo, hi
                offset += 1


def phrase(rng, domain, lo, hi):
    action = rng.choice(ACTIONS[domain])
    key = rng.choice({2: "短", 6: "短中中", 9: "中长长", 14: "长超", 21: "超"}[lo])
    pattern = rng.choice(PATTERNS[key])
    text = pattern.replace("@", action)
    text = re.sub(r"{(.)}", lambda m: rng.choice(PATTERNS[m[1]]), text)
    if not lo <= len(text) <= hi:
        return None
    if (text.startswith(("我刚才问我","我问我","我让我","我刚才给我","我本来想我","我说我")) or
            any(text.count(person)>1 for person in PATTERNS["人"] if len(person)>1)):
        return None
    if "去@" in pattern and action.startswith(("到","去","回","先","问问","等","看看","打给","约","开车","出发","逛逛")):
        return None
    if any(w in text for w in ("去去", "去到", "去回", "一起一起", "去出去", "去一起",
                                "去叫上", "你你", "我我", "给他打给", "先先", "等等等",
                                "一起去一起", "了了", "还要还", "再再", "去不", "去先")):
        return None
    return text, pattern, action


def make_input(syls, scenario, rng):
    t9 = scenario.startswith("t9_")
    units = [s.translate(T9) if t9 else s for s in syls]
    original = "".join(units)
    changes = []
    def edit(i, kind, new):
        changes.append(dict(index=i, kind=kind, before=units[i], after=new))
        units[i] = new

    abbrev = scenario.endswith(("jianpin", "mixed", "initials"))
    if abbrev:
        choices = [i for i, u in enumerate(units) if len(u) > 1]
        if scenario.endswith("initials"):
            k = len(choices)
        else:
            ratio = rng.uniform(.25, .35) if scenario.endswith("mixed") else rng.uniform(.35, .50)
            k = min(len(choices)-1, max(1, round(len(units)*ratio)))
        if k < 1:
            return None
        for i in rng.sample(choices, k):
            edit(i, "initial", units[i][0])
    if scenario.endswith(("typo", "omit", "mixed", "noisy")):
        eligible = [i for i, u in enumerate(units) if len(u) >= 3]
        if not eligible:
            eligible = [i for i, u in enumerate(units) if len(u) >= 2]
        if not eligible:
            return None
        n = 2 if len(units) > 10 and len(eligible) >= 2 and rng.random() < .5 else 1
        for i in rng.sample(eligible, n):
            u = units[i]
            kind = rng.choice({"p26_typo": ["neighbor", "swap"], "p26_omit": ["omit"],
                               "p26_mixed": ["omit", "swap", "neighbor", "repeat"],
                               "t9_noisy": ["neighbor", "omit", "neighbor", "omit", "swap", "repeat"]}[scenario])
            swaps = [j for j in range(len(u)-1) if u[j] != u[j+1]]
            if kind == "swap" and not swaps:
                kind = "neighbor"
            j = rng.randrange(len(u))
            if kind == "omit":
                j = rng.randrange(1, len(u))
                new = u[:j]+u[j+1:]
            elif kind == "swap":
                j = rng.choice(swaps)
                new = u[:j]+u[j+1]+u[j]+u[j+2:]
            elif kind == "repeat":
                new = u[:j]+u[j]+u[j:]
            else:
                new = u[:j]+rng.choice(ADJ[u[j]])+u[j+1:]
            edit(i, kind, new)
    keys = "".join(units)
    if (keys == original) != scenario.endswith("_std") or len(keys) > 72:
        return None
    return dict(keys=keys, standardKeys=original, edits=changes, mode="t9" if t9 else "pinyin26")


def check(rows):
    assert len(rows) == len({r["text"] for r in rows}) == len({r["pinyin"] for r in rows}) == 1000
    assert Counter(x["scenario"] for x in rows) == SCENARIOS
    for lo, hi, size in SIZES:
        subset = [x for x in rows if lo <= len(x["text"]) <= hi]
        assert Counter(x["domain"] for x in subset) == {d: size//len(ACTIONS) for d in ACTIONS}
    for i, x in enumerate(rows):
        sy = x["pinyin"].split()
        assert x["id"] == i and len(sy) == len(x["text"]) and all(re.fullmatch("[a-z]+", s) for s in sy)
        digit = x["mode"] == "t9"
        parts = [s.translate(T9) if digit else s for s in sy]
        assert "".join(parts) == x["standardKeys"]
        for e in x["edits"]:
            assert parts[e["index"]] == e["before"] != e["after"]
            parts[e["index"]] = e["after"]
        assert "".join(parts) == x["keys"] and 0 < len(x["keys"]) <= 72
        assert (x["keys"] == x["standardKeys"]) == x["scenario"].endswith("_std")


def near_key(text):
    # Collapse long variants which only replace the opening subject or time.
    if len(text) < 12:
        return text
    for group in ("时", "人"):
        for prefix in sorted(PATTERNS[group], key=len, reverse=True):
            if text.startswith(prefix):
                text = text[len(prefix):]
                break
    return text


def generate(home, seed=None, excluded=None, pool=None):
    home.mkdir(parents=True, exist_ok=True)
    seed = seed if seed is not None else secrets.randbits(63)
    rng = random.Random(seed)
    batch = datetime.now().strftime("%Y%m%d_%H%M%S_%f") + f"_{seed:x}"
    dest = home/"runs"/batch
    db = sqlite3.connect(home/"history.sqlite", timeout=30)
    try:
        db.execute("CREATE TABLE IF NOT EXISTS used (text TEXT PRIMARY KEY,py TEXT UNIQUE,batch TEXT)")
        db.execute("BEGIN IMMEDIATE")
        seen, sounds = set(), set()
        for t, p in db.execute("SELECT text,py FROM used"):
            seen.add(t)
            sounds.add(p)
        if excluded and excluded.is_file():
            for x in read(excluded):
                seen.add(x["text"])
                sounds.add(x["pinyin"])
        similar = {near_key(t) for t in seen}
        bank = defaultdict(list)
        if pool:
            for line in pool.read_text(encoding="utf-8-sig").splitlines():
                if not line.strip() or line.startswith("#"):
                    continue
                d, t, p = line.strip().split("\t")
                if d not in ACTIONS or not re.fullmatch("[一-龥]{2,30}", t) or len(p.split()) != len(t) or not re.fullmatch("[a-z]+( [a-z]+)*", p):
                    raise ValueError("外部语料格式不合要求：" + line)
                for lo, hi, _ in SIZES:
                    if lo <= len(t) <= hi and t not in seen and p not in sounds:
                        bank[d,lo].append((t,p.split()))
            for group in bank.values():
                rng.shuffle(group)
        rows, forms, actions = [], Counter(), Counter()
        typed = set()
        for name, domain, lo, hi in schedule(rng):
            before = len(rows)
            for attempt in range(8000):
                if pool:
                    candidates = bank[domain,lo]
                    if not candidates:
                        break
                    t, sy = rng.choice(candidates)
                    form, action = t, t
                else:
                    value = phrase(rng, domain, lo, hi)
                    if not value:
                        continue
                    t, form, action = value
                    if forms[form] >= 35 or actions[action] >= 4:
                        continue
                    sy = pronounce(t)
                p = " ".join(sy)
                if t in seen or p in sounds or near_key(t) in similar:
                    continue
                inp = make_input(sy, name, rng)
                if not inp or inp["keys"] in typed:
                    continue
                typed.add(inp["keys"])
                seen.add(t)
                similar.add(near_key(t))
                sounds.add(p)
                forms[form] += 1
                actions[action] += 1
                rows.append(dict(text=t,pinyin=p,scenario=name,domain=domain,bucket=f"len_{lo}_{hi}",**inp))
                break
            if len(rows) == before:
                raise ValueError(f"{domain} {lo}–{hi} 字 {name} 的可用新句不足，请扩充语料。本批未写入历史。")
        rng.shuffle(rows)
        rows.sort(key=lambda r:r["mode"])
        for i, row in enumerate(rows):
            row["id"] = i
        check(rows)
        temp = home/(".pending_" + batch)
        temp.mkdir()
        dest.parent.mkdir(exist_ok=True)
        corpus = temp/"corpus_1000.json"
        write(corpus,rows)
        write(temp/"metadata.json",dict(batch=batch, seed=seed, sha256=sha(corpus), count=len(rows),
              scenarios=SCENARIOS, source=str(pool) if pool else "内置组合语料", historyExcluded=len(seen)-len(rows),
              domainCounts=Counter(r["domain"] for r in rows),lengthCounts=Counter(r["bucket"] for r in rows),
              totalKeys=sum(len(r["keys"]) for r in rows),
              inputs={f.name:sha(f) for f in [Path(__file__),HERE/"readings.txt",HERE/"phrases.txt",HERE/"patterns.txt"]+([pool] if pool else [])}))
        db.executemany("INSERT INTO used VALUES (?,?,?)",((r["text"],r["pinyin"],batch) for r in rows))
        db.commit()
        temp.rename(dest)
        return dest
    finally:
        db.close()
