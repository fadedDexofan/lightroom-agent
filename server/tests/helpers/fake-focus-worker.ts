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
  } else if (blur) {
    send({ kind: 'assessed', blur_on_edges: Number(blur[1]), eye: { x: 10, y: 20 } });
  } else if (name === 'no_bird' || name === 'no_confident_eye') {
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
