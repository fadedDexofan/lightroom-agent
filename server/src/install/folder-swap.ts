import fs from "node:fs";
import path from "node:path";

export interface LiveLeftover {
  folder: string;
  pid: number;
}

function asideOf(destination: string): string {
  return `${destination}.replaced-${process.pid}`;
}

export function stagingFolderOf(destination: string): string {
  return `${destination}.installing-${process.pid}-${Date.now()}`;
}

interface Leftover {
  aside: boolean;
  pid?: number;
}

function leftoverOf(destination: string, entry: string): Leftover | undefined {
  const name = path.basename(destination);
  if (!entry.startsWith(`${name}.`)) return undefined;
  const owner = /^(?:installing-(\d+)-\d+|replaced(?:-(\d+))?)$/.exec(entry.slice(name.length + 1));
  if (!owner) return undefined;
  const pid = owner[1] ?? owner[2];
  return { aside: owner[1] === undefined, ...(pid === undefined ? {} : { pid: Number(pid) }) };
}

function running(pid: number): boolean {
  if (pid === process.pid) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    return (error as NodeJS.ErrnoException).code === "EPERM";
  }
}

export function recoverInterruptedSwap(destination: string, restorable: (aside: string) => boolean): LiveLeftover[] {
  const dir = path.dirname(destination);
  if (!fs.existsSync(dir)) return [];
  const live: LiveLeftover[] = [];
  for (const entry of fs.readdirSync(dir)) {
    const leftover = leftoverOf(destination, entry);
    if (leftover === undefined) continue;
    const folder = path.join(dir, entry);
    const { pid } = leftover;
    if (pid !== undefined && running(pid)) {
      live.push({ folder, pid });
    } else if (leftover.aside && !fs.existsSync(destination) && restorable(folder)) {
      fs.renameSync(folder, destination);
    } else {
      fs.rmSync(folder, { recursive: true, force: true });
    }
  }
  return live;
}

export function swapIntoPlace(staging: string, destination: string): void {
  const aside = asideOf(destination);
  fs.renameSync(destination, aside);
  try {
    fs.renameSync(staging, destination);
  } catch (err) {
    try {
      fs.renameSync(aside, destination);
    } catch {
      throw new Error(`${(err as Error).message}; the previous bundle stays at ${aside}`);
    }
    throw err;
  }
  fs.rmSync(aside, { recursive: true, force: true });
}
