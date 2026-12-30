"""Build the portable Windows kit after running verify.sh or generating pool TSVs."""
from zipfile import ZipFile, ZIP_DEFLATED
import json
from prepare import HERE, ROOT, seed_data

if __name__ == "__main__":
    output = HERE / "work/ShuiNext-5060Ti-OneClick.zip"
    output.parent.mkdir(exist_ok=True)
    folder = "ShuiNext-OneClick/"
    seed = seed_data()
    benchmark = (ROOT / "Scripts/T9Benchmark/corpus_default.tsv").read_text(encoding="utf8")
    cases = [r.split("\t") for r in benchmark.splitlines() if r and not r.startswith("#")]
    with ZipFile(output.with_suffix(".tmp"), "w", compression=ZIP_DEFLATED) as z:
        for name in ("一键训练.cmd", "run_windows.cmd"):
            z.writestr(folder + name, (HERE / name).read_text(encoding="ascii").replace("\n", "\r\n"))
        for name in ("lccc.py", "prepare.py", "model.py", "pipeline.py", "evaluate.py", "train.py",
                     "test_model.py", "test_lccc.py", "README.md"):
            z.write(HERE / name, folder + name)
        for name in ("LICENSE", "THIRD_PARTY_LICENSES.md", "Licenses/Cassotis-CC-BY-SA-4.0.txt", "Licenses/LCCC.txt"):
            z.write(ROOT / name, folder + name)
        z.writestr(folder + "seed.json", json.dumps(seed, ensure_ascii=False, separators=(",", ":")))
        z.writestr(folder + "data/", "")
        for name in ("t9.tsv", "pinyin.tsv"):
            path = HERE / "work/replay" / name
            expected = [r[1] for r in cases if name == "t9.tsv" or
                        ("简拼" not in r[0] and "abbrev" not in r[0].lower())]
            if [r.split("\t")[1] for r in path.read_text(encoding="utf8").splitlines()] != expected:
                raise ValueError("Regenerate the benchmark pool " + name)
            z.write(path, folder + "evaluation/" + name)
    output.with_suffix(".tmp").replace(output)
    print(output)
