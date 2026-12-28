# /// script
# requires-python = "==3.12.*"
# dependencies = ["torch==2.16.0", "open_clip_torch==4.3.0", "safetensors", "numpy"]
#
# [tool.uv]
# exclude-newer = "2026-12-28T00:00:00Z"
# ///
import csv
import json
import sys
from pathlib import Path

from conversion import THREADS, fetch, pins_of, publish, require_samples

PINS = pins_of("species")
VECTORS, NAMES = "species-vectors.f32", "species-names.json"
SAMPLES_APART = 108_421
LEAST_SPECIES, UNKNOWN_COUNTRY = 100, "ZZ"
AT_ONCE = 32


def rows_of_countries(answers, birds):
    rows = {scientific.lower(): row for row, (scientific, _) in enumerate(birds)}
    lists = {}
    for country, records in sorted(answers["countries"].items()):
        species = [name for name, _ in records]
        if unknown := [name for name in species if name not in rows]:
            sys.exit(f"{country} has birds without a row: {', '.join(unknown)}")
        if country != UNKNOWN_COUNTRY and len(species) >= LEAST_SPECIES:
            lists[country] = sorted(rows[name] for name in species)
    return lists


def mammal_sentence(row):
    sentence = f"a photo of {row['order']} {row['family']} {row['sciName'].replace('_', ' ')}"
    common = row["mainCommonName"]
    return f"{sentence} with common name {common}." if common else f"{sentence}."


def text_vectors(config, weights_file, sentences):
    import numpy as np
    import open_clip
    import torch
    from open_clip.model import _build_text_tower
    from safetensors import safe_open

    torch.set_num_threads(THREADS)
    cfg = json.loads(config.read_text())["model_cfg"]
    with torch.device("meta"):
        tower = _build_text_tower(cfg["embed_dim"], open_clip.CLIPTextCfg(**cfg["text_cfg"]))
    with safe_open(weights_file, "pt") as weights:
        scale = float(weights.get_tensor("logit_scale").exp())
        state = {name: weights.get_tensor(name).float() for name in tower.state_dict()}
    tower.load_state_dict(state, strict=True, assign=True)
    tower.attn_mask = tower.build_causal_mask()
    tokens = open_clip.get_tokenizer("ViT-L-14")(sentences)
    with torch.inference_mode():
        ends = tokens.argmax(dim=-1) + 1
        parts = [
            torch.nn.functional.normalize(tower.eval()(part[:, : int(end.max())]), dim=-1)
            for part, end in zip(tokens.split(AT_ONCE), ends.split(AT_ONCE), strict=True)
        ]
    return np.concatenate([part.numpy() for part in parts]), scale


def main(out, work):
    import numpy as np

    for folder in (out, work):
        folder.mkdir(parents=True, exist_ok=True)
    sources = [fetch(source, work) for source in PINS["name_sources"]]
    labels, bird_vectors, config, weights_file, mammals, answers = sources
    birds = [[scientific, common] for common, scientific, _ in json.loads(labels.read_text())]
    countries = rows_of_countries(json.loads(answers.read_text()), birds)
    with mammals.open(encoding="utf-8") as opened:
        sentences = [mammal_sentence(row) for row in csv.DictReader(opened)]
    mammal_vectors, scale = text_vectors(config, weights_file, sentences)
    vectors = np.concatenate([np.load(bird_vectors), mammal_vectors]).astype("<f4")
    print(f"{len(birds)} birds, {len(sentences)} mammals, {len(countries)} countries")
    require_samples(vectors.ravel()[::SAMPLES_APART].tolist(), PINS["vector_samples"], "the table of vectors")
    vectors.tofile(work / VECTORS)
    names = {"scale": scale, "birds": birds, "countries": countries}
    (work / NAMES).write_text(json.dumps(names, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")
    for made in (VECTORS, NAMES):
        publish(work / made, PINS, out)


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]))
