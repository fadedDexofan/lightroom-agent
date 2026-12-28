# /// script
# requires-python = "==3.12.*"
# dependencies = ["torch==2.16.0", "open_clip_torch==4.3.0", "safetensors", "numpy", "onnx==1.24.0", "onnxscript==0.7.2", "onnxruntime==1.31.0"]
#
# [tool.uv]
# exclude-newer = "2026-12-28T00:00:00Z"
# ///
import hashlib
import json
import shutil
import subprocess
import sys
import urllib.request
from pathlib import Path

from parity import TOLERANCE, mismatch

LOOKS = json.loads(Path(__file__).with_name("looks.json").read_text())
STEPS = ("float32", "folded", "flat", "int8")
THREADS = 4


def digest_of(file):
    with file.open("rb") as opened:
        return hashlib.file_digest(opened, "sha256").hexdigest()


def fetch(source, work):
    file = work / source["file"]
    if not file.exists() or digest_of(file) != source["sha256"]:
        with urllib.request.urlopen(source["url"]) as answer, file.open("wb") as out:
            shutil.copyfileobj(answer, out)
        digest = digest_of(file)
        if digest != source["sha256"]:
            sys.exit(f"{source['url']} has SHA-256 {digest}, not {source['sha256']}")
    return file


def network(work):
    import open_clip
    import torch
    from open_clip.model import _build_vision_tower
    from safetensors import safe_open

    config, tower_file, head_file = (work / source["file"] for source in LOOKS["sources"])
    cfg = json.loads(config.read_text())["model_cfg"]
    with torch.device("meta"):
        vision = open_clip.CLIPVisionCfg(**cfg["vision_cfg"])
        tower = _build_vision_tower(cfg["embed_dim"], vision, quick_gelu=cfg["quick_gelu"])
    prefix = "visual."
    with safe_open(tower_file, "pt") as weights:
        names = [name for name in weights.keys() if name.startswith(prefix)]
        state = {name.removeprefix(prefix): weights.get_tensor(name).float() for name in names}
    tower.load_state_dict(state, strict=True, assign=True)
    values = list(torch.load(head_file, map_location="cpu", weights_only=True).values())
    layers = [torch.nn.Linear(weight.shape[1], weight.shape[0]) for weight in values[::2]]
    for layer, weight, bias in zip(layers, values[::2], values[1::2], strict=True):
        layer.load_state_dict({"weight": weight.float(), "bias": bias.float()})

    class Looks(torch.nn.Module):
        def __init__(self):
            super().__init__()
            self.tower, self.tail = tower, torch.nn.Sequential(*layers)

        def forward(self, image):
            return self.tail(torch.nn.functional.normalize(self.tower(image), dim=-1))

    return Looks().eval()


def export_float32(work, out):
    import onnx
    import torch

    torch.set_num_threads(THREADS)
    probe = torch.zeros(1, 3, 224, 224)
    with torch.inference_mode(False), torch.no_grad():
        names = {"input_names": ["image"], "output_names": ["out"]}
        torch.onnx.export(network(work), (probe,), out, **names, dynamo=True, external_data=True)
    model = onnx.load(out, load_external_data=False)
    del model.graph.value_info[:]
    onnx.save(model, out)


def fold_constants(work, out):
    from onnxruntime.quantization.shape_inference import quant_pre_process

    quant_pre_process(
        work / "looks-float32.onnx",
        out,
        skip_symbolic_shape=True,
        skip_onnx_shape=True,
        save_as_external_data=True,
        all_tensors_to_one_file=True,
        external_data_location=f"{out.name}.data",
    )


def replace_gemm(work, out):
    import onnx
    from onnxruntime.quantization.onnx_model import ONNXModel

    model = ONNXModel(onnx.load(work / "looks-folded.onnx"))
    model.replace_gemm_with_matmul()
    onnx.save_model(model.model, out, save_as_external_data=True, location=f"{out.name}.data")


def quantize(work, out):
    import onnxruntime.quantization.onnx_quantizer as quantizer
    from onnxruntime.quantization import QuantType
    from onnxruntime.quantization.quant_utils import QuantizationMode, load_model_with_shape_infer

    quantizer.save_and_reload_model_with_shape_infer = lambda model: model
    model = quantizer.ONNXQuantizer(
        load_model_with_shape_infer(work / "looks-flat.onnx"),
        per_channel=True,
        reduce_range=False,
        mode=QuantizationMode.IntegerOps,
        static=False,
        weight_qType=QuantType.QInt8,
        activation_qType=QuantType.QUInt8,
        tensors_range=None,
        nodes_to_quantize=[],
        nodes_to_exclude=[],
        op_types_to_quantize=["MatMul", "Gemm"],
        extra_options={"MatMulConstBOnly": True},
    )
    model.quantize_model()
    model.model.save_model_to_file(out, False)


def output_samples(model):
    import numpy as np
    import onnxruntime

    options = onnxruntime.SessionOptions()
    options.intra_op_num_threads = THREADS
    session = onnxruntime.InferenceSession(model, options, providers=["CPUExecutionProvider"])
    channel, row, column = np.meshgrid(np.arange(3), np.arange(224), np.arange(224), indexing="ij")
    probes = [((channel * 7 + row * (13 + n) + column * (31 - n)) % 256) / 64 - 2 for n in range(8)]
    return [float(session.run(None, {"image": probe[None].astype(np.float32)})[0][0][0]) for probe in probes]


def main(out, work):
    for folder in (out, work):
        folder.mkdir(parents=True, exist_ok=True)
    for source in LOOKS["sources"]:
        fetch(source, work)
    for step in STEPS:
        subprocess.run([sys.executable, __file__, "--step", step, work], check=True)
    made = work / "looks-int8.onnx"
    difference = mismatch(output_samples(made), LOOKS["output_samples"])
    if difference is not None:
        sys.exit(
            f"the conversion differs from the reference by {difference} on the probe inputs"
            f" (tolerance {TOLERANCE}, absolute below magnitude 1 and relative above)"
        )
    model = LOOKS["files"][0]
    same = "the pinned file" if digest_of(made) == model["sha256"] else "other bytes than the pinned file"
    shutil.copyfile(made, out / model["asset"])
    print(f"{out / model['asset']}: {same}, the same answers on the probe inputs")


if __name__ == "__main__":
    if sys.argv[1] == "--step":
        name, folder = sys.argv[2], Path(sys.argv[3])
        run = dict(zip(STEPS, (export_float32, fold_constants, replace_gemm, quantize), strict=True))[name]
        run(folder, folder / f"looks-{name}.onnx")
    else:
        main(Path(sys.argv[1]), Path(sys.argv[2]))
