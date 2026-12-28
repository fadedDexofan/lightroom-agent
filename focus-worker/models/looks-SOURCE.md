# Model of rank_by_looks

`looks-int8.onnx` is one network made of two published ones: the image tower of OpenAI's CLIP ViT-L/14 and, on its normalized output, the aesthetic head `sac+logos+ava1-l14-linearMSE`. It answers one number for one picture. It is a modified copy: the two were joined, exported to ONNX and quantized to 8 bits for lightroom-agent. The text tower of CLIP is not in it.

| Part | Original weights | SHA-256 of the weights | Licence |
|---|---|---|---|
| Image tower | [timm/vit_large_patch14_clip_224.openai `open_clip_model.safetensors` at 18d0535469bb561bf468d76c1d73aa35156c922b](https://huggingface.co/timm/vit_large_patch14_clip_224.openai/blob/18d0535469bb561bf468d76c1d73aa35156c922b/open_clip_model.safetensors) | `9ce2e8a8ebfff3793d7d375ad6d3c35cb9aebf3de7ace0fc7308accab7cd207e` | MIT, Copyright (c) 2021 OpenAI (`looks-clip-LICENSE-MIT.txt`, from [openai/CLIP](https://github.com/openai/CLIP/blob/b1c4b6be5871f1b94359ba55901627f29ecc9ae9/LICENSE)); timm hands this copy on under Apache-2.0 (`looks-LICENSE-APACHE-2.0.txt`) |
| Head | [christophschuhmann/improved-aesthetic-predictor `sac+logos+ava1-l14-linearMSE.pth` at 6934dd81792f086e613a121dbce43082cb8be85e](https://github.com/christophschuhmann/improved-aesthetic-predictor/blob/6934dd81792f086e613a121dbce43082cb8be85e/sac%2Blogos%2Bava1-l14-linearMSE.pth) | `21dd590f3ccdc646f0d53120778b296013b096a035a2718c9cb0d511bff0f1e0` | Apache-2.0 (`looks-LICENSE-APACHE-2.0.txt`) |

The script that made it is [`focus-worker/models/convert_looks.py`](https://github.com/fadedDexofan/lightroom-agent/blob/weights-looks-1/focus-worker/models/convert_looks.py) at the tag of this release.
