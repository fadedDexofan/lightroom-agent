import type { RgbaImage } from '../../src/export/rendered-image.js';

function overlaps(size: number, cells: number): { first: number; weights: number[] }[] {
  return Array.from({ length: cells }, (_, cell) => {
    const low = cell * size,
      high = (cell + 1) * size;
    const first = Math.floor(low / cells);
    const weights: number[] = [];
    for (let source = first; source * cells < high; source++) {
      weights.push(Math.min((source + 1) * cells, high) - Math.max(source * cells, low));
    }
    return { first, weights };
  });
}

export function resampledToEdge(image: RgbaImage, edge: number): RgbaImage {
  const long = Math.max(image.width, image.height);
  const scale = Math.min(edge, long) / long;
  const width = Math.max(1, Math.round(image.width * scale));
  const height = Math.max(1, Math.round(image.height * scale));
  const columns = overlaps(image.width, width),
    rows = overlaps(image.height, height);
  const area = image.width * image.height;
  const data = new Uint8Array(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      for (let channel = 0; channel < 3; channel++) {
        let total = 0;
        rows[y].weights.forEach((wy, dy) => {
          columns[x].weights.forEach((wx, dx) => {
            total += image.data[((rows[y].first + dy) * image.width + columns[x].first + dx) * 4 + channel] * wx * wy;
          });
        });
        data[(y * width + x) * 4 + channel] = Math.floor((2 * total + area) / (2 * area));
      }
      data[(y * width + x) * 4 + 3] = 255;
    }
  }
  return { width, height, data };
}
