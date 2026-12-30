"""Export the distilled 23M Qwen2 student with a matching standalone 12,288-token tokenizer.

Outputs a self-contained HuggingFace directory ready for:
1. GGUF conversion via llama.cpp (`convert_hf_to_gguf.py` + `llama-quantize Q4_K_M` -> ~14 MB)
2. Core ML conversion on macOS via coremltools (`--coreml`, optional)
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path

from tokenizers import Tokenizer, decoders, models, pre_tokenizers
from transformers import PreTrainedTokenizerFast, Qwen2ForCausalLM


def build_student_tokenizer(subvocab: dict) -> PreTrainedTokenizerFast:
    pieces: list[str] = subvocab["id_to_piece"]
    eos_sid: int = int(subvocab["eos_student_id"])
    unk_sid: int = int(subvocab["unk_student_id"])

    # Build a clean WordPiece/Unigram-free exact piece vocabulary for fast GGUF & runtime compatibility
    vocab_dict = {}
    for sid, piece in enumerate(pieces):
        key = piece
        if key in vocab_dict:
            key = f"<unused_{sid}>"
        vocab_dict[key] = sid

    eos_token = pieces[eos_sid] if pieces[eos_sid] in vocab_dict else "<|endoftext|>"
    unk_token = pieces[unk_sid] if pieces[unk_sid] in vocab_dict else eos_token

    tok = Tokenizer(models.BPE(vocab=vocab_dict, merges=[], unk_token=unk_token))
    tok.pre_tokenizer = pre_tokenizers.ByteLevel(add_prefix_space=False)
    tok.decoder = decoders.ByteLevel()

    fast_tok = PreTrainedTokenizerFast(
        tokenizer_object=tok,
        bos_token=eos_token,
        eos_token=eos_token,
        unk_token=unk_token,
        pad_token=unk_token,
    )
    return fast_tok


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--ckpt", default=str(Path(__file__).resolve().parent / "work/checkpoints/shuishui-t9-23m/best"))
    parser.add_argument("--out-dir", default=str(Path(__file__).resolve().parent / "work/exported/shuishui-t9-23m-hf"))
    args = parser.parse_args()

    ckpt = Path(args.ckpt)
    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    subvocab = json.loads((ckpt / "subvocab.json").read_text(encoding="utf-8"))
    model = Qwen2ForCausalLM.from_pretrained(ckpt, use_kernels=False)
    model.save_pretrained(out_dir, safe_serialization=True)

    tok = build_student_tokenizer(subvocab)
    tok.save_pretrained(out_dir)
    (out_dir / "subvocab.json").write_text(json.dumps(subvocab, ensure_ascii=False), encoding="utf-8")

    # Also emit plain TSV token map (student_id -> piece) for T9 Trie builder
    with (out_dir / "student_vocab.tsv").open("w", encoding="utf-8") as f:
        for sid, piece in enumerate(subvocab["id_to_piece"]):
            if "\t" not in piece and "\n" not in piece and "\r" not in piece:
                f.write(f"{sid}\t{piece}\n")

    print(f"Exported standalone HF model -> {out_dir}")
    print("Next step (to convert to ~14 MB Q4_K_M GGUF):")
    print(f"  python convert_hf_to_gguf.py {out_dir} --outfile shuishui-t9-23m-f16.gguf --outtype f16")
    print("  llama-quantize shuishui-t9-23m-f16.gguf shuishui-t9-23m-q4_k_m.gguf Q4_K_M")


if __name__ == "__main__":
    main()
