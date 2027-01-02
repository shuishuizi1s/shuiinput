import base64
import json
import sqlite3
import tempfile
import unittest
from pathlib import Path

from corpus import generate, read, check, pronounce, sha
from ios_compare import parse


class BenchmarkTests(unittest.TestCase):
    def test_three_batches(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            seen, sounds = set(), set()
            for seed in (42, 42, 43):
                folder = generate(home,seed)
                file = folder/"corpus_1000.json"
                self.assertEqual(sha(file),read(folder/"metadata.json")["sha256"])
                rows = read(file)
                check(rows)
                self.assertEqual(len({r["keys"] for r in rows}), 1000)
                for r in rows:
                    self.assertNotIn(r["text"],seen)
                    self.assertNotIn(r["pinyin"],sounds)
                    self.assertEqual(pronounce(r["text"]),r["pinyin"].split())
                    seen.add(r["text"])
                    sounds.add(r["pinyin"])
            pool = home/"empty.tsv"
            pool.write_text("")
            with self.assertRaises(ValueError):
                generate(home,pool=pool)
            self.assertEqual(len(list((home/"runs").iterdir())),3)
            db=sqlite3.connect(home/"history.sqlite")
            self.assertEqual(db.execute("SELECT count(*) FROM used").fetchone()[0],3000)
            db.close()

    def test_syllables(self):
        self.assertEqual(pronounce("重庆银行音乐还书我得记得"),
                         "chong qing yin hang yin yue huan shu wo dei ji de".split())

    def test_device_log(self):
        with tempfile.TemporaryDirectory() as tmp:
            log = Path(tmp)/"device.log"
            data = json.dumps([0,"你好","nihao",["你好","你号"]]).encode()
            log.write_text('===BENCH_JSON_BEGIN===\n{"totalSentences":1}\n===BENCH_JSON_END===\nIME_ROW '+
                           base64.b64encode(data).decode())
            _,output = parse(log,[dict(text="你好",keys="nihao")])
            self.assertEqual(output[0][0],"你好")
            with self.assertRaises(ValueError):
                parse(log,[dict(text="你好",keys="nh")])


if __name__ == "__main__":
    unittest.main()
