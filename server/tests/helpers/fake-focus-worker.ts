import { writeFileSync } from 'node:fs';
import path from 'node:path';
import { createInterface } from 'node:readline';

const ORIENTATIONS = new Set(['AB', 'BC', 'CD', 'DA', 'BA', 'CB', 'DC', 'AD']);
const [version, pidFile] = process.argv.slice(2);
const send = (message: object) => process.stdout.write(`${JSON.stringify(message)}\n`);

if (pidFile) writeFileSync(pidFile, String(process.pid));
if (version === 'startup_failed') {
  send({ kind: 'startup_failed', version: '0.0.0', message: 'the model detector.onnx cannot be loaded' });
  process.exit(1);
}
send({ kind: 'ready', version });

for await (const line of createInterface({ input: process.stdin })) {
  const request = JSON.parse(line) as { path: string; orientation: string };
  const name = path.basename(request.path, path.extname(request.path));
  const blur = /^blur-([\d.]+)$/.exec(name);
  if (!ORIENTATIONS.has(request.orientation)) {
    send({ kind: 'failed', error: 'bad_request', message: `unknown orientation ${request.orientation}` });
  } else if (name === 'r7') {
    send({
      kind: 'assessed',
      subject: 'bird',
      reading: 'eye',
      blur_on_edges: 0.375,
      eye: { x: 2088, y: 1624 },
      stored: {
        frame_size: [6960, 4640],
        bounds: [0.2, 0.25, 0.6, 0.55],
        eye: [0.30007183908045976, 0.35010775862068966],
      },
    });
  } else if (name === 'face' || name === 'bird_box') {
    send({
      kind: 'assessed',
      subject: name === 'face' ? 'person' : 'bird',
      reading: 'subject',
      blur_on_edges: name === 'face' ? 0.85 : 0.2,
      stored: { frame_size: [6960, 4640], bounds: [0.2, 0.25, 0.6, 0.55] },
    });
  } else if (name === 'portrait') {
    send({
      kind: 'assessed',
      subject: 'person',
      reading: 'eye',
      blur_on_edges: 0.35,
      eye: { x: 3, y: 4 },
      absent: 'unregistered_crop',
    });
  } else if (blur) {
    send({
      kind: 'assessed',
      subject: 'bird',
      reading: 'eye',
      blur_on_edges: Number(blur[1]),
      eye: { x: 10, y: 20 },
      absent: 'unregistered_crop',
    });
  } else if (name === 'no_subject') {
    send({ kind: 'not_assessed', reason: name });
  } else if (name === 'undecodable') {
    send({ kind: 'not_assessed', reason: 'undecodable', detail: 'rawler cannot decode this file' });
  } else if (name === 'unreadable') {
    send({ kind: 'failed', error: 'unreadable', message: `cannot read ${request.path}` });
  } else if (name === 'hang') {
    setInterval(() => {}, 1000);
  } else if (name === 'crash') {
    process.stderr.write("thread 'main' panicked at decode.rs\n");
    process.exit(101);
  }
}
