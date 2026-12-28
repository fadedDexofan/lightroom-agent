# Model, names and lists of suggest_species

**No commercial use:** the model and the vectors of the bird names are under CC BY-NC 4.0 (`species-LICENSE-CC-BY-NC-4.0.txt`).

- `species-int8.onnx` is WingCLIP-0.1 by John Lian: an image tower and its projection, which answer 768 numbers for one picture of a bird. It is a modified copy: exported to ONNX and quantized to 8 bits for lightroom-agent.
- `species-vectors.f32` holds a vector of 768 numbers for each name, in 32-bit little-endian floats: the 11,167 birds as WingCLIP publishes them, then 6,904 mammals. The mammals' vectors were made for lightroom-agent with the text tower of BioCLIP 2 from the names in the Mammal Diversity Database.
- `species-names.json` holds the scale of BioCLIP 2, the birds in the order of the vectors, each with its scientific and its English name, and for each of 195 countries the rows of the birds recorded there. A bird is on a country's list when the eBird Observation Dataset has 20 records or more of it there under that same scientific name; a country with fewer than 100 such birds has no list. `XK` stands for Kosovo.

| Part | Source | SHA-256 | Licence |
|---|---|---|---|
| Model | [johnlian/WingCLIP-0.1 `wingclip-0.1.safetensors` at 982bf912](https://huggingface.co/johnlian/WingCLIP-0.1/blob/982bf9123b4938a51b153c3e5ede13e48d75f2cb/wingclip-0.1.safetensors); it credits the photographers of its training pictures in [`ATTRIBUTIONS.md`](https://huggingface.co/johnlian/WingCLIP-0.1/blob/982bf9123b4938a51b153c3e5ede13e48d75f2cb/ATTRIBUTIONS.md) | `28240304ad73c04a016c096cd77a7f1e6e6c173b36a74bf724017a1c3a0c6af0` | CC BY-NC 4.0 |
| Names of the birds | `labels.json`, same place | `ef7de9d34e49e3c7e567910c279a2ff7f5908049a3c67835282abb872673b774` | CC BY-NC 4.0 |
| Vectors of the birds | `text_classifier_fp32.npy`, same place | `c0e14f8cac7c81cd8315870bb643f762f688d81781c920e71e400573df5e559d` | CC BY-NC 4.0 |
| Text tower for the mammals | [imageomics/bioclip-2 `open_clip_model.safetensors` at 2957b322](https://huggingface.co/imageomics/bioclip-2/blob/2957b322090f9cb17ae72c71981c7218a28d81e0/open_clip_model.safetensors) | `b7b2bf6fbc95799e42630e394cf95803892ab447c1a8ab629dbc82fbeaf7dfef` | MIT (`species-bioclip-2-LICENSE-MIT.txt`, from [Imageomics/bioclip-2](https://github.com/Imageomics/bioclip-2/blob/821063d4fb0594baadf65e65e8c59d2c8476fec9/LICENSE)) |
| Names of the mammals | [Mammal Diversity Database v2.5](https://doi.org/10.5281/zenodo.21654811) | `0d07a7e9409712fa86c1e3afadcf4c67bf4f9e16d5693a878e11ec1bf6860493` | CC BY 4.0 (`species-LICENSE-CC-BY-4.0.txt`) |
| Records of birds in a country | [EOD – eBird Observation Dataset](https://doi.org/10.15468/aomfnb), Cornell Lab of Ornithology, read through GBIF.org on 2026-12-28 by the names the dataset itself gives (`verbatimScientificName`). The answers are kept as `species-ebird-countries-2026-12-28.json` in this release, with the citation | `200659bd29721badeee37b495f02bbf57641f33bdd60f24e88e834d71b5af644` | CC BY 4.0 |

The scripts that made the files are [`convert_species.py`](https://github.com/fadedDexofan/lightroom-agent/blob/weights-species-1/focus-worker/models/convert_species.py) and [`species_names.py`](https://github.com/fadedDexofan/lightroom-agent/blob/weights-species-1/focus-worker/models/species_names.py) in `focus-worker/models/` at the tag of this release.
