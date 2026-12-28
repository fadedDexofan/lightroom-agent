# /// script
# requires-python = "==3.12.*"
# dependencies = ["torch==2.16.0", "open_clip_torch==4.3.0", "safetensors", "numpy", "onnx==1.24.0", "onnxscript==0.7.2", "onnxruntime==1.31.0"]
#
# [tool.uv]
# exclude-newer = "2026-12-28T00:00:00Z"
# ///
import sys

from conversion import convert, tower_of


def network(weights_file):
    import open_clip
    import torch
    from safetensors import safe_open

    projection = torch.nn.Linear(512, 768)
    with safe_open(weights_file, "pt") as weights:
        projection.load_state_dict({name: weights.get_tensor(f"proj.{name}").float() for name in ("weight", "bias")})

    class Species(torch.nn.Module):
        def __init__(self):
            super().__init__()
            self.tower = tower_of(weights_file, open_clip.get_model_config("ViT-B-16"), quick_gelu=False)
            self.tail = projection

        def forward(self, image):
            return torch.nn.functional.normalize(self.tail(self.tower(image)), dim=-1)

    return Species()


if __name__ == "__main__":
    convert("species", network, sys.argv[1:])
