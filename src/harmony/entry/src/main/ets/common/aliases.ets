// 节点简称：卡片上一次要显示 5 个节点，主机名太长会撑爆布局，
// 所以允许在 App 的设置里给每个节点起个短名字。
// 存成 filesDir/peer-aliases.json，key 是节点的 tailnet IP（比主机名稳定）。
import fs from '@ohos.file.fs';
import util from '@ohos.util';
import hilog from '@ohos.hilog';

const FILE: string = '/peer-aliases.json';

export function readAliases(appDir: string): Record<string, string> {
  try {
    const f = fs.openSync(appDir + FILE, fs.OpenMode.READ_ONLY);
    const buf = new ArrayBuffer(16384);
    const n = fs.readSync(f.fd, buf);
    fs.closeSync(f);
    if (n <= 0) {
      return {};
    }
    const text: string = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf.slice(0, n)));
    const map = JSON.parse(text) as Record<string, string>;
    hilog.info(0x0000, 'Aliases', 'read %{public}d bytes, %{public}d keys', n, Object.keys(map).length);
    return map;
  } catch (e) {
    hilog.error(0x0000, 'Aliases', 'read failed: %{public}s', (e as Error).message);
    return {};
  }
}

export function writeAliases(appDir: string, map: Record<string, string>): void {
  try {
    const f = fs.openSync(appDir + FILE, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    fs.writeSync(f.fd, JSON.stringify(map));
    fs.closeSync(f);
  } catch (e) {
  }
}

// 取显示名：有简称用简称，没有就用原名
export function displayName(aliases: Record<string, string>, ip: string, fallback: string): string {
  const a: string | undefined = aliases[ip];
  return (a !== undefined && a !== '') ? a : fallback;
}
