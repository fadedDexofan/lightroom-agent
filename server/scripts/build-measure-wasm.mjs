import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { copyFile, mkdir, readdir, readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const TARGET = 'wasm32-wasip1';
const crate = fileURLToPath(new URL('../../measure-image/', import.meta.url));
const dist = new URL('../dist/', import.meta.url);
const LICENCE_FILE = /^(licen[cs]e|copying|notice)/i;

const cargo = (args, stdio = ['ignore', 'pipe', 'inherit']) =>
  execFileSync('cargo', args, { cwd: crate, encoding: 'utf8', stdio, maxBuffer: 1 << 28 });

const artifacts = cargo([
  'build',
  '--release',
  '--locked',
  '--target',
  TARGET,
  '--message-format=json-render-diagnostics',
])
  .split('\n')
  .filter((line) => line.startsWith('{'))
  .map((line) => JSON.parse(line))
  .filter(
    ({ reason, target }) =>
      reason === 'compiler-artifact' && target.name === 'measure-image' && target.kind.includes('bin'),
  );
const wasm = artifacts.at(-1)?.executable;
if (!wasm) throw new Error('cargo build reported no measure-image executable');

const metadata = JSON.parse(cargo(['metadata', '--format-version', '1', '--locked', '--filter-platform', TARGET]));
const packages = new Map(metadata.packages.map((pkg) => [pkg.id, pkg]));
const nodes = new Map(metadata.resolve.nodes.map((node) => [node.id, node]));
const isProcMacro = (pkg) => pkg.targets.every(({ kind }) => kind.includes('proc-macro'));
const linked = new Set();
const pending = [metadata.resolve.root];
while (pending.length > 0) {
  const id = pending.pop();
  if (linked.has(id)) continue;
  linked.add(id);
  for (const dep of nodes.get(id).deps) {
    const normal = dep.dep_kinds.some(({ kind }) => kind === null);
    if (normal && !isProcMacro(packages.get(dep.pkg))) pending.push(dep.pkg);
  }
}
linked.delete(metadata.resolve.root);

const texts = new Map();
const addText = (text, owner) => {
  const key = createHash('sha256').update(text).digest('hex');
  const entry = texts.get(key) ?? { text, owners: [] };
  entry.owners.push(owner);
  texts.set(key, entry);
};
const crates = [...linked].map((id) => packages.get(id)).sort((a, b) => a.name.localeCompare(b.name));
const listing = [];
for (const pkg of crates) {
  const folder = path.dirname(pkg.manifest_path);
  const files = (await readdir(folder, { withFileTypes: true }))
    .filter((entry) => entry.isFile() && LICENCE_FILE.test(entry.name))
    .map((entry) => entry.name)
    .sort();
  if (files.length === 0) throw new Error(`${pkg.name} ${pkg.version} ships no licence file to reproduce`);
  for (const file of files)
    addText(await readFile(path.join(folder, file), 'utf8'), `${pkg.name} ${pkg.version} ${file}`);
  listing.push(`${pkg.name} ${pkg.version}: ${pkg.license}`);
}

const rustc = (args) => execFileSync('rustc', args, { cwd: crate, encoding: 'utf8' }).trim();
const [, rustVersion] = /^rustc (\S+)/.exec(rustc(['--version'])) ?? [];
const rustCopyright = path.join(rustc(['--print', 'sysroot']), 'share', 'doc', 'rust', 'COPYRIGHT-library.html');
listing.push(
  `Rust standard library ${rustVersion}: Apache-2.0 OR MIT; its copyright notices and those of its dependencies are in measure-image-rust-library.html, the toolchain's COPYRIGHT-library.html`,
  'wasi-libc, which the standard library links: Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT, with portions under their own licences; its notices are in measure-image-wasi-libc.txt',
);

const notices = [
  "measure-image.wasm is compiled from the crates below and the Rust standard library, each under the licence named beside it. The crates' licence texts follow.",
  '',
  ...listing,
  ...[...texts.values()].flatMap(({ text, owners }) => ['', `---- ${owners.join(', ')} ----`, '', text.trimEnd()]),
  '',
].join('\n');

await mkdir(dist, { recursive: true });
await copyFile(wasm, new URL('measure-image.wasm', dist));
await writeFile(new URL('measure-image-licenses.txt', dist), notices);
await copyFile(rustCopyright, new URL('measure-image-rust-library.html', dist));
await copyFile(path.join(crate, 'wasi-libc-notices.txt'), new URL('measure-image-wasi-libc.txt', dist));
