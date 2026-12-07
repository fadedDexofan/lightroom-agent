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
import onnxruntime
from huggingface_hub import hf_hub_download
from parity import TOLERANCE, mismatch
from ultralytics import YOLO

PINS = Path(__file__).with_name("models.json")


def output_samples(model):
    c, h, w = np.meshgrid(np.arange(3), np.arange(480), np.arange(640), indexing="ij")
    probe = (((c * 7 + h * 13 + w * 31) % 256) / 255).astype(np.float32)[None]
    session = onnxruntime.InferenceSession(model, providers=["CPUExecutionProvider"])
    output = session.run(None, {"images": probe})[0].ravel()
    return output[:: output.size // 128][:128].tolist()


def convert(model, work, out):
    weights = Path(hf_hub_download(model["repository"], model["file"], revision=model["revision"], local_dir=work))
    digest = hashlib.sha256(weights.read_bytes()).hexdigest()
    if digest != model["sha256"]:
        sys.exit(f"{model['repository']}/{model['file']} at {model['revision']} has SHA-256 {digest}, not {model['sha256']}")
    exported = YOLO(weights).export(format="onnx", dynamic=True, imgsz=640)
    difference = mismatch(output_samples(exported), model["output_samples"])
    if difference is not None:
        sys.exit(
            f"{model['asset']} differs from the reference conversion by {difference} on the probe input"
            f" (tolerance {TOLERANCE}, absolute below magnitude 1 and relative above)"
        )
    shutil.move(exported, out / model["asset"])


out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)
with tempfile.TemporaryDirectory() as work:
    for model in json.loads(PINS.read_text())["models"]:
        convert(model, Path(work), out)
