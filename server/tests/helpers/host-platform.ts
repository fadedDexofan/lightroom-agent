const HOST = {
  platform: Object.getOwnPropertyDescriptor(process, 'platform')!,
  arch: Object.getOwnPropertyDescriptor(process, 'arch')!,
};

export function onHost(platform: string, arch: string): void {
  Object.defineProperty(process, 'platform', { ...HOST.platform, value: platform });
  Object.defineProperty(process, 'arch', { ...HOST.arch, value: arch });
}

export function restoreHost(): void {
  Object.defineProperty(process, 'platform', HOST.platform);
  Object.defineProperty(process, 'arch', HOST.arch);
}
