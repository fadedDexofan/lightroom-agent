import sys
from pathlib import Path

import onnx
from onnx import TensorProto, helper

DETECTION = [320.0, 200.0, 64.0, 40.0, 0.9]
POSE = [320.0, 240.0, 100.0, 100.0, 0.8]
POSE_KEYPOINTS = [(10.0, 10.0, 0.9), (320.0, 240.0, 0.9), (320.0, 240.0, 0.5), (10.0, 10.0, 0.9), (10.0, 10.0, 0.9), (10.0, 10.0, 0.9)]


def constant_model(values):
    image = helper.make_tensor_value_info("images", TensorProto.FLOAT, [1, 3, "height", "width"])
    output = helper.make_tensor_value_info("output0", TensorProto.FLOAT, [1, len(values), 1])
    constant = helper.make_node(
        "Constant",
        inputs=[],
        outputs=["answer"],
        value=helper.make_tensor("answer", TensorProto.FLOAT, [1, len(values), 1], values),
    )
    identity = helper.make_node("Identity", inputs=["answer"], outputs=["output0"])
    looked_at = helper.make_node("Identity", inputs=["images"], outputs=["unused"])
    graph = helper.make_graph([constant, identity, looked_at], "constant", [image], [output])
    model = helper.make_model(graph, opset_imports=[helper.make_opsetid("", 17)], ir_version=8)
    onnx.checker.check_model(model)
    return model


folder = Path(sys.argv[1])
onnx.save(constant_model(DETECTION), folder / "constant-detector.onnx")
onnx.save(constant_model(POSE + [v for point in POSE_KEYPOINTS for v in point]), folder / "constant-keypoints.onnx")
onnx.save(constant_model([320.0, 200.0, 64.0, 40.0, 0.9, 310.0, 200.0, 330.0, 200.0]), folder / "constant-faces.onnx")
