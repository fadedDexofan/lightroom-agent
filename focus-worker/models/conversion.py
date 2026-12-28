import hashlib
import json
import shutil
import subprocess
import sys
import urllib.request
from pathlib import Path

from parity import TOLERANCE, mismatch

THREADS = 4
SAMPLES_APART = 48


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


def pins_of(name):
    return json.loads(Path(__file__).with_name(f"{name}.json").read_text())


def require_samples(samples, pinned, what):
    difference = mismatch(samples, pinned)
    if difference is not None:
        sys.exit(
            f"{what} differs from the reference by {difference}"
            f" (tolerance {TOLERANCE}, absolute below magnitude 1 and relative above)"
        )


def publish(made, pins, out):
    pinned = {file["asset"]: file["sha256"] for file in pins["files"]}[made.name]
    same = "the pinned file" if digest_of(made) == pinned else "other bytes than the pinned file"
    shutil.copyfile(made, out / made.name)
    print(f"{out / made.name}: {same}")


def tower_of(file, cfg, quick_gelu):
    import open_clip
    import torch
    from open_clip.model import _build_vision_tower
    from safetensors import safe_open

    with torch.device("meta"):
        vision = open_clip.CLIPVisionCfg(**cfg["vision_cfg"])
        tower = _build_vision_tower(cfg["embed_dim"], vision, quick_gelu=quick_gelu)
    prefix = "visual."
    with safe_open(file, "pt") as weights:
        names = [name for name in weights.keys() if name.startswith(prefix)]
        state = {name.removeprefix(prefix): weights.get_tensor(name).float() for name in names}
    tower.load_state_dict(state, strict=True, assign=True)
    return tower


def export_float32(network, out):
    import onnx
    import torch

    torch.set_num_threads(THREADS)
    probe = torch.zeros(1, 3, 224, 224)
    with torch.inference_mode(False), torch.no_grad():
        names = {"input_names": ["image"], "output_names": ["out"]}
        torch.onnx.export(network.eval(), (probe,), out, **names, dynamo=True, external_data=True)
    model = onnx.load(out, load_external_data=False)
    del model.graph.value_info[:]
    onnx.save(model, out)


def fold_constants(source, out):
    from onnxruntime.quantization.shape_inference import quant_pre_process

    quant_pre_process(
        source,
        out,
        skip_symbolic_shape=True,
        skip_onnx_shape=True,
        save_as_external_data=True,
        all_tensors_to_one_file=True,
        external_data_location=f"{out.name}.data",
    )


def replace_gemm(source, out):
    import onnx
    from onnxruntime.quantization.onnx_model import ONNXModel

    model = ONNXModel(onnx.load(source))
    model.replace_gemm_with_matmul()
    onnx.save_model(model.model, out, save_as_external_data=True, location=f"{out.name}.data")


def quantize(source, out):
    import onnxruntime.quantization.onnx_quantizer as quantizer
    from onnxruntime.quantization import QuantType
    from onnxruntime.quantization.quant_utils import QuantizationMode, load_model_with_shape_infer

    quantizer.save_and_reload_model_with_shape_infer = lambda model: model
    model = quantizer.ONNXQuantizer(
        load_model_with_shape_infer(source),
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


STEPS = {"folded": ("float32", fold_constants), "flat": ("folded", replace_gemm), "int8": ("flat", quantize)}


def output_samples(model):
    import numpy as np
    import onnxruntime

    options = onnxruntime.SessionOptions()
    options.intra_op_num_threads = THREADS
    session = onnxruntime.InferenceSession(model, options, providers=["CPUExecutionProvider"])
    channel, row, column = np.meshgrid(np.arange(3), np.arange(224), np.arange(224), indexing="ij")
    probes = [((channel * 7 + row * (13 + n) + column * (31 - n)) % 256) / 64 - 2 for n in range(8)]
    answers = [session.run(None, {"image": probe[None].astype(np.float32)})[0][0] for probe in probes]
    return [float(value) for answer in answers for value in answer[::SAMPLES_APART]]


def convert(name, network, arguments):
    pins = pins_of(name)
    match arguments:
        case ["--step", "float32", folder]:
            sources = [Path(folder) / source["file"] for source in pins["sources"]]
            export_float32(network(*sources), Path(folder) / f"{name}-float32.onnx")
        case ["--step", step, folder]:
            before, run = STEPS[step]
            run(Path(folder) / f"{name}-{before}.onnx", Path(folder) / f"{name}-{step}.onnx")
        case [*folders]:
            out, work = map(Path, folders)
            for folder in (out, work):
                folder.mkdir(parents=True, exist_ok=True)
            for source in pins["sources"]:
                fetch(source, work)
            for step in ("float32", *STEPS):
                subprocess.run([sys.executable, sys.argv[0], "--step", step, work], check=True)
            made = work / f"{name}-int8.onnx"
            require_samples(output_samples(made), pins["output_samples"], "the converted model on the probe inputs")
            publish(made, pins, out)
