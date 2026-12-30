import hashlib
import io
import json
import os
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import pyarrow as pa
import pyarrow.parquet as pq

import lccc
import pipeline


class Response(io.BytesIO):
    def __init__(self, data, status=200, span=""):
        super().__init__(data)
        self.status = status
        self.headers = {"Content-Range": span}


class CorpusTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.data = b"PAR1abcdPAR1"
        self.spec = ("test.parquet", len(self.data), hashlib.sha256(self.data).hexdigest())
        self.part = self.root / "test.parquet.part"
        env = patch.dict(os.environ, {"HF_ENDPOINT": "https://example.invalid"})
        env.start()
        self.addCleanup(env.stop)

    def test_partial_and_cache(self):
        responses = [Response(self.data[:5]), Response(self.data[5:], 206, "bytes 5-11/12")]
        with patch("lccc.urlopen", side_effect=responses) as download, patch("lccc.time.sleep"):
            path = lccc.fetch(self.root, self.spec, attempts=2)
            self.assertEqual(download.call_args.args[0].get_header("Range"), "bytes=5-")
            self.assertEqual(path.read_bytes(), self.data)
            self.assertFalse(self.part.exists())
            self.assertEqual(lccc.fetch(self.root, self.spec), path)
            self.assertEqual(download.call_count, 2)

    def test_bad_range_and_full_restart(self):
        self.part.write_bytes(self.data[:4])
        with patch("lccc.urlopen", return_value=Response(self.data[5:], 206, "bytes 5-11/12")):
            with self.assertRaises(RuntimeError):
                lccc.fetch(self.root, self.spec, attempts=1)
        with patch("lccc.urlopen", return_value=Response(self.data)):
            self.assertEqual(lccc.fetch(self.root, self.spec).read_bytes(), self.data)

    def test_hash_mismatch_stops(self):
        with patch("lccc.urlopen", return_value=Response(b"PAR1xxxxPAR1")):
            with self.assertRaises(RuntimeError):
                lccc.fetch(self.root, self.spec, attempts=1)
        self.assertFalse((self.root / self.spec[0]).exists())
        self.assertFalse(self.part.exists())

    def test_clean_real_parquet_format_and_repair(self):
        table = pa.table({"dialog": [["晚 上 好，早点睡！", "我去[笑脸]吃饭", "晚 上 好"],
                                     ["哈 哈 哈 哈 哈", "这是测试语句呢", "打 １ ３ ８ １ ２ ３ ４ ５ ６ ７ ８",
                                      "查 http : //t.cn/xx", "泄漏", "好"] ]})
        file = self.root / "rows.parquet"
        pq.write_table(table, file)
        specs = [(file.name, file.stat().st_size, lccc.digest(file))]
        with patch("lccc.FILES", specs), patch("prepare.seed_data", return_value={"exclude": ["测试语句", "泄漏"]}):
            path = lccc.ensure_lccc(self.root)
            original = path.read_bytes()
            self.assertEqual(sorted(original.decode().splitlines()), sorted(["晚上好", "早点睡", "我去", "吃饭"]))
            info = json.loads((self.root / "clean.json").read_text(encoding="utf8"))
            self.assertEqual(info["stats"]["duplicates"], 1)
            self.assertEqual(info["stats"]["excluded"], 2)
            with patch("lccc.fetch", side_effect=AssertionError):
                lccc.ensure_lccc(self.root)
            path.write_bytes(b"broken")
            self.assertEqual(lccc.ensure_lccc(self.root).read_bytes(), original)

    def test_auto_resume_checks_before_reuse(self):
        args = SimpleNamespace(work=self.root, batch=128, accum=4, tokens=100, max_pairs=20)
        def run(script, *unused):
            if script == "prepare.py":
                for name in pipeline.PREPARED:
                    (self.root / name).write_bytes(b"original")
        with patch("pipeline.run", side_effect=run) as launch:
            self.assertIsNone(pipeline.automatic(args))
            for stage in (1, 2):
                for kind in ("stage", "resume"):
                    (self.root / f"{kind}{stage}.pt").touch()
                self.assertEqual(pipeline.automatic(args), stage)
            self.assertEqual(launch.call_count, 2)
            args.tokens = 200
            with self.assertRaises(SystemExit):
                pipeline.automatic(args)
            args.tokens = 100
            (self.root / "train.bin").write_bytes(b"modified")
            with self.assertRaises(SystemExit):
                pipeline.automatic(args)


if __name__ == "__main__":
    unittest.main()
