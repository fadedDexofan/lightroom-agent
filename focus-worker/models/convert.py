# /// script
# requires-python = "==3.12.*"
# dependencies = ["ultralytics==8.4.228", "torch==2.15.0", "huggingface_hub", "onnx", "onnxslim", "onnxruntime"]
#
# [tool.uv]
# exclude-newer = "2026-12-07T00:00:00Z"
# ///
import hashlib
import json
import os
import shutil
import sys
import tempfile
from pathlib import Path

os.environ["YOLO_OFFLINE"] = "1"
os.environ["YOLO_AUTOINSTALL"] = "0"

import numpy as np
import onnx
from onnx import TensorProto, helper
import onnxruntime
from huggingface_hub import hf_hub_download
from parity import TOLERANCE, mismatch

PINS = Path(__file__).with_name("models.json")


def output_samples(model):
    c, h, w = np.meshgrid(np.arange(3), np.arange(480), np.arange(640), indexing="ij")
    probe = (((c * 7 + h * 13 + w * 31) % 256) / 255).astype(np.float32)[None]
    session = onnxruntime.InferenceSession(model, providers=["CPUExecutionProvider"])
    output = session.run(None, {"images": probe})[0].ravel()
    return output[:: output.size // 128][:128].tolist()


def convert_yunet(weights, exported):
    model = onnx.load(weights)
    graph = model.graph
    original = list(graph.node)
    del graph.node[:]
    del graph.value_info[:]
    del graph.output[:]
    graph.input[0].CopyFrom(helper.make_tensor_value_info("images", TensorProto.FLOAT, [1, 3, "height", "width"]))

    def constant(name, value):
        graph.initializer.append(onnx.numpy_helper.from_array(np.asarray(value), name))
        return name

    def op(kind, *inputs, name=None, **attrs):
        output = name or f"yunet_{len(graph.node)}"
        graph.node.append(helper.make_node(kind, list(inputs), [output], **attrs))
        return output

    bgr = op("Gather", "images", constant("bgr", [2, 1, 0]), axis=1)
    op("Mul", bgr, constant("scale", np.float32(255)), name="input")
    graph.node.extend(original)
    width = op("Gather", op("Shape", "images"), constant("width_axis", 3))
    zero, one = constant("zero", 0), constant("one", 1)
    xy = constant("xy", [0, 1])
    wh = constant("wh", [2, 3])
    predictions = []
    for stride in (8, 16, 32):
        boxes, landmarks = f"bbox_{stride}", f"kps_{stride}"
        step = constant(f"stride_{stride}", stride)
        scale = op("Cast", step, to=TensorProto.FLOAT)
        columns = op("Div", width, step)
        count = op("Gather", op("Shape", boxes), one)
        index = op("Range", zero, count, one)
        grid = op("Concat", *(op("Unsqueeze", op(axis, index, columns), axes=[1]) for axis in ("Mod", "Div")), axis=1)
        offsets = op("Cast", grid, to=TensorProto.FLOAT)

        def point(values, axes):
            return op("Add", op("Gather", values, axes, axis=2), offsets)

        centre = point(boxes, xy)
        size = op("Exp", op("Gather", boxes, wh, axis=2))
        eyes = op("Concat", point(landmarks, xy), point(landmarks, wh), axis=2)
        score = op("Sqrt", op("Mul", f"cls_{stride}", f"obj_{stride}"))
        box = op("Mul", op("Concat", centre, size, axis=2), scale)
        predictions.append(op("Concat", box, score, op("Mul", eyes, scale), axis=2))
    op("Transpose", op("Concat", *predictions, axis=1), name="output0", perm=[0, 2, 1])
    graph.output.append(helper.make_tensor_value_info("output0", TensorProto.FLOAT, [1, 9, "anchors"]))
    onnx.checker.check_model(model)
    onnx.save(model, exported)
    return exported


def convert(model, work, out):
    weights = Path(hf_hub_download(model["repository"], model["file"], revision=model["revision"], local_dir=work))
    digest = hashlib.sha256(weights.read_bytes()).hexdigest()
    if digest != model["sha256"]:
        sys.exit(f"{model['repository']}/{model['file']} at {model['revision']} has SHA-256 {digest}, not {model['sha256']}")
    if weights.suffix == ".onnx":
        exported = convert_yunet(weights, work / model["asset"])
    else:
        from ultralytics import YOLO

        exported = YOLO(weights).export(format="onnx", dynamic=True, imgsz=640)
    difference = mismatch(output_samples(exported), model["output_samples"])
    if difference is not None:
        sys.exit(
            f"{model['asset']} differs from the reference conversion by {difference} on the probe input"
            f" (tolerance {TOLERANCE}, absolute below magnitude 1 and relative above)"
        )
    shutil.move(exported, out / model["asset"])


if __name__ == "__main__":
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as work:
        for model in json.loads(PINS.read_text())["models"]:
            convert(model, Path(work), out)
