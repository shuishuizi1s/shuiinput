"""Compile SymSpell's English word and word-pair files for memory-mapped lookup."""
import argparse
from hashlib import sha256
from pathlib import Path
from struct import pack

OUTPUT = Path(__file__).resolve().parents[1] / "Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Resources/English.symspell"


def rows(path, digest):
    data = path.read_bytes()
    if sha256(data).hexdigest() != digest:
        raise ValueError(f"Unexpected dictionary version: {path}")
    for line in data.decode('utf-8-sig').splitlines():
        *words, count = line.split()
        if all(w.isascii() and w.isalpha() and w.islower() for w in words):
            yield words, int(count)


def deletions(word, depth):
    prefix = word[:7]
    keys = {prefix}
    for _ in range(depth):
        keys |= {k[:i] + k[i + 1:] for k in keys for i in range(len(k))}
    for key in keys:
        value = 0
        for ch in key:
            value = (value << 5) | (ord(ch) - 96)
        yield value


def build(unigrams, bigrams):
    # Records sorted by spelling allow exact/previous-word lookup without a hash table.
    frequencies = {word: count for (word,), count in rows(
        unigrams, 'c604e1121e398ae7c7fbf777f11e0a0f2fa66eda932cb9fba1321466cf3acd7b')}
    ids = {word: i for i, word in enumerate(sorted(frequencies))}
    assert len(ids) < 1 << 17
    strings, records, postings, pairs = bytearray(), bytearray(), [], []
    for word, i in ids.items():
        count = frequencies[word]
        records.extend(pack('<IIQ', len(strings), len(word), count))
        strings.extend(word.encode('ascii'))
        # Two edits only for frequent long words in enhanced mode.
        depth = 2 if len(word) >= 6 and count >= 3000000 else 1
        postings.extend((key << 17) | i for key in deletions(word, depth))
    for (first, second), count in rows(
            bigrams, 'fd892a160184101dd7ae807ac5a302d01fcea1c47304181a8ed7ed9c94545bcd'):
        if first in ids and second in ids:
            pairs.append((ids[first] << 47) | (ids[second] << 30) | min(count, (1 << 30) - 1))
    with OUTPUT.open('wb') as f:
        f.write(pack('<4sIII', b'SSE1', len(ids), len(postings), len(pairs)))
        f.write(records)
        for array in (postings, pairs):
            array.sort()
            for item in array:
                f.write(pack('<Q', item))
        f.write(strings)
    print(len(ids), 'words,', len(pairs), 'pairs,', len(postings), 'postings')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('unigrams', type=Path)
    parser.add_argument('bigrams', type=Path)
    args = parser.parse_args()
    build(args.unigrams, args.bigrams)
