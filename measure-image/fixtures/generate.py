# /// script
# requires-python = ">=3.12"
# dependencies = ["pillow==11.3.0"]
# ///
import io
import math
import sys
from pathlib import Path

from PIL import Image

WIDTH, HEIGHT = 1088, 816


def grain(x: int, y: int) -> int:
    return ((x * 73856093) ^ (y * 19349663)) % 17 - 8


def scene(width: int, height: int, blown: bool) -> Image.Image:
    box, square = ((300, -40), (300, -40)) if blown else ((210, 0), (200, 50))
    image = Image.new("RGB", (width, height))
    pixels = image.load()
    for y in range(height):
        for x in range(width):
            u, v = x / width, y / height
            ripple = 14 * math.sin(x / 9.0) * math.cos(y / 13.0) + grain(x, y)
            if v < 1 / 3:
                rgb = (80 + 60 * u, 130 + 50 * v, 200 - 40 * u)
            elif v >= 2 / 3:
                rgb = (60 + 50 * u, 110 - 40 * v, 40 + 20 * u)
            else:
                rgb = (110 + 50 * u, 108 + 50 * u, 102 + 50 * u)
            if 0.25 <= u < 0.75 and 0.375 <= v < 0.625:
                rgb = (box[0], 110 + 40 * u, 30 + 20 * v)
            if x < 128 and y < 96:
                rgb = (square[0], square[1], square[1])
            pixels[x, y] = tuple(max(0, min(255, round(c + ripple))) for c in rgb)
    return image


def lines(width: int, height: int) -> Image.Image:
    image = Image.new("RGB", (width, height), (255, 255, 255))
    pixels = image.load()
    for y in range(height):
        for x in range(width):
            if x % 9 == 0 or y % 11 == 0:
                pixels[x, y] = (20, 20, 20)
            elif width // 4 <= x < width // 2 and height // 4 <= y < height // 2:
                pixels[x, y] = (200, 120, 60)
    return image


def exif_orientation(value: int) -> bytes:
    exif = Image.Exif()
    exif[0x0112] = value
    return exif.tobytes()


def save(image: Image.Image, path: Path, quality: int = 90, **options) -> None:
    out = io.BytesIO()
    image.save(out, "JPEG", quality=quality, **options)
    path.write_bytes(out.getvalue())


def main(folder: Path) -> None:
    upright = scene(WIDTH, HEIGHT, blown=False)
    save(upright, folder / "restart-rows-420.jpg", subsampling=2, restart_marker_rows=1)
    save(upright, folder / "restart-rows-444.jpg", subsampling=0, restart_marker_rows=1)
    save(upright, folder / "restart-blocks-unaligned.jpg", subsampling=2, restart_marker_blocks=7)
    save(upright, folder / "no-restart.jpg", subsampling=2)
    save(upright, folder / "progressive.jpg", subsampling=2, progressive=True)
    stored = upright.transpose(Image.Transpose.ROTATE_90)
    save(stored, folder / "rotated-6.jpg", subsampling=2, restart_marker_rows=1, exif=exif_orientation(6))
    blown = scene(WIDTH, HEIGHT, blown=True)
    save(blown, folder / "saturated.jpg", subsampling=2, restart_marker_rows=1)
    save(blown, folder / "saturated-444.jpg", subsampling=0, restart_marker_rows=1)
    save(blown, folder / "saturated-no-restart.jpg", subsampling=2)
    save(blown, folder / "saturated-progressive.jpg", subsampling=2, progressive=True)
    save(upright.resize((64, 48)).convert("CMYK"), folder / "cmyk.jpg")
    for width, height, rows in [(2048, 241, 1), (1600, 962, 4), (3000, 1921, 8)]:
        save(
            scene(width, height, blown=False),
            folder / f"short-strip-{width}x{height}.jpg",
            quality=60,
            subsampling=2,
            restart_marker_rows=rows,
        )
    save(scene(2048, 2, blown=False), folder / "two-rows.jpg", subsampling=2)
    save(lines(1024, 768), folder / "lines.jpg", quality=60, subsampling=2, restart_marker_rows=1)
    save(lines(1024, 768), folder / "lines-444.jpg", quality=60, subsampling=0, restart_marker_rows=1)


if __name__ == "__main__":
    main(Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).parent)
