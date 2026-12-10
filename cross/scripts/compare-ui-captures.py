#!/usr/bin/env python3
"""Compare exact capture pixels; never align, mask, normalize or alter inputs."""
import argparse
import hashlib
import json
import statistics
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--reference", type=Path, required=True)
parser.add_argument("--candidate", type=Path, required=True)
parser.add_argument("--out", type=Path, required=True)
parser.add_argument("--workers", type=int, default=3)
parser.add_argument("--montages", action="store_true")
args = parser.parse_args()
args.out.mkdir(parents=True, exist_ok=True)
files = sorted(args.candidate.glob("*@2x.png"))
if not files:
    raise SystemExit("No 2x PNG captures found")


def sha256(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()


def compare(file):
    reference = args.reference / file.name
    if not reference.is_file():
        return {"file": file.name, "error": "missing reference"}
    with Image.open(reference) as src, Image.open(file) as dst:
        a, b = src.convert("RGB"), dst.convert("RGB")
    if a.size != b.size:
        return {"file": file.name, "error": "size mismatch", "sizes": [a.size, b.size]}
    delta = np.abs(np.asarray(a, dtype=np.int16) - np.asarray(b, dtype=np.int16))
    maximum = delta.max(axis=2)
    return {
        "file": file.name, "size": a.size, "mae": float(delta.mean()),
        "identicalPixelsPercent": float((maximum == 0).mean() * 100),
        "pixelsOver8Percent": float((maximum > 8).mean() * 100),
        "referenceSHA256": sha256(reference), "candidateSHA256": sha256(file),
    }


with ThreadPoolExecutor(max_workers=max(1, args.workers)) as pool:
    rows = list(pool.map(compare, files))
valid = [row for row in rows if "mae" in row]
errors = [row for row in rows if "error" in row]
themes = sorted({row["file"].rsplit("__", 1)[1].split("@", 1)[0] for row in valid})
summary = {
    "measurement": "All raw RGB pixels, without alignment, masking or normalization. MAE is not a similarity percentage.",
    "pairs": len(rows), "compared": len(valid), "errors": errors,
    "zeroDifference": sum(row["mae"] == 0 for row in valid),
    "meanMAE": statistics.mean(row["mae"] for row in valid) if valid else None,
    "medianMAE": statistics.median(row["mae"] for row in valid) if valid else None,
    "themes": {theme: statistics.mean(row["mae"] for row in valid if "__" + theme + "@" in row["file"]) for theme in themes},
    "worst": sorted(valid, key=lambda row: -row["mae"])[:20],
}
(args.out / "metrics.json").write_text(json.dumps(rows, indent=2) + "\n")
(args.out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")

if args.montages:
    for theme in themes:
        selected = [row for row in valid if "__" + theme + "@" in row["file"]]
        for start in range(0, len(selected), 6):
            batch = selected[start:start + 6]
            sheet = Image.new("RGB", (1440, 475 * len(batch)), "white")
            draw = ImageDraw.Draw(sheet)
            for i, row in enumerate(batch):
                y = i * 475
                draw.text((8, y + 5), f'{row["file"]} | reference left / candidate right | raw MAE {row["mae"]:.4f}', fill="black")
                for col, directory in enumerate([args.reference, args.candidate]):
                    with Image.open(directory / row["file"]) as original:
                        preview = original.convert("RGB")
                    preview.thumbnail((720, 450))
                    sheet.paste(preview, (col * 720, y + 25))
            sheet.save(args.out / f"{theme}-{start // 6 + 1:02d}.png")
print(json.dumps({key: value for key, value in summary.items() if key != "worst"}, indent=2))
raise SystemExit(1 if errors else 0)
