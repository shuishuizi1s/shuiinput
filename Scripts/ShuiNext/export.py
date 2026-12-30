"""Convert on macOS. Validate all three shapes against the original PyTorch model."""
import argparse
from pathlib import Path

import coremltools as ct
import coremltools.optimize.coreml as opt
import numpy as np
import torch

from model import BOS, V, SHAPES, Inference, load_checkpoint

@torch.no_grad()
def convert(model, vocab, mode, dest, verify=True):
    model = Inference(model).eval()
    torch.set_num_threads(2)
    torch.manual_seed(17)
    sample = torch.randint(4, V, SHAPES[0], dtype=torch.int32)
    traced = torch.jit.trace(model, sample, check_trace=False)
    inputs = [ct.TensorType(name="packed", shape=ct.EnumeratedShapes(shapes=SHAPES, default=SHAPES[0]),
                            dtype=np.int32)]
    outputs = [ct.TensorType(name=name, dtype=np.float32) for name in ("tokenScores", "nextLogits")]
    ml = ct.convert(traced, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS17,
                    inputs=inputs, outputs=outputs, compute_precision=ct.precision.FLOAT16,
                    compute_units=ct.ComputeUnit.CPU_ONLY, skip_model_load=True)
    if mode != "fp16":
        cfg = (opt.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", weight_threshold=4096)
               if mode == "int8" else opt.OpPalettizerConfig(mode="kmeans", nbits=6, weight_threshold=4096))
        compress = opt.linear_quantize_weights if mode == "int8" else opt.palettize_weights
        ml = compress(ml, config=opt.OptimizationConfig(global_config=cfg))
    ml.user_defined_metadata.update({"contract": "ShuiNext.v2", "characters": vocab, "compression": mode})
    dest.parent.mkdir(parents=True, exist_ok=True)
    ml.save(str(dest))
    print("Package:", dest, sum(f.stat().st_size for f in dest.rglob("*") if f.is_file()), "bytes")
    if not verify:
        return
    runnable = ct.models.MLModel(str(dest), compute_units=ct.ComputeUnit.CPU_ONLY)
    for shape in SHAPES:
        x = torch.randint(4, V, shape, dtype=torch.int32)
        x[:, 0, 0] = BOS
        x[:, :, 2] = 0
        x[0, 5, 2] = 1
        ref = model(x)
        result = runnable.predict({"packed": x.numpy()})
        for name, expected in zip(("tokenScores", "nextLogits"), ref):
            actual = result[name]
            if actual.shape != tuple(expected.shape) or not np.isfinite(actual).all():
                raise ValueError((name, shape, actual.shape))
            mae = np.abs(actual - expected.numpy()).mean()
            print(shape, name, "MAE", float(mae))
            if mae > {"fp16": .05, "int8": .25, "lut6": .6}[mode]:
                raise ValueError("Large conversion drift. Do not ship this package.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("--mode", choices=["fp16", "int8", "lut6"], default="int8")
    parser.add_argument("--out", type=Path, default=Path("work/ShuiNextV2.mlpackage"))
    args = parser.parse_args()
    convert(*load_checkpoint(args.checkpoint), args.mode, args.out)
