// 卡片与 App 共用的数据装配逻辑。
// VPN 扩展每 2 秒把状态写进应用级 filesDir/ts-status.json，
// 卡片进程和 App 进程读同一个文件，保证三方看到的是同一份状态。
import fs from '@ohos.file.fs';
import util from '@ohos.util';
import hilog from '@ohos.hilog';
import { readAliases, displayName } from './aliases';

// 卡片上的一行节点：名字、延迟、是否在线
export interface PeerRow {
  name: string;
  latency: string;    // "123 ms"，没测通时是 "—"
  online: boolean;
  via: string;        // "直连" / "中继"
}

export interface CardData {
  light: string;      // green / amber / red，红绿灯
  statusText: string; // 已连接 / 连接中 / 未连接
  peers: string;      // 在线/总数，例如 4/7
  latency: string;    // 最先测通的在线节点延迟，没有数据时是 —
  vpnOn: boolean;     // 卡片按钮显示"关闭"还是"开启"
  list: PeerRow[];    // 节点明细，在线在前，最多 5 行（卡片只放得下 5 行）
  updated: string;    // 状态文件最后更新时间 HH:mm，卡片上用来确认数据在动
}

// 卡片一次最多显示几个节点
export const CARD_ROWS: number = 5;

interface PeerInfo {
  Online?: boolean;
  HostName?: string;
  TailscaleIPs?: string[];
  // 有值说明是直连（对端公网端点），空则是 DERP 中继
  CurAddr?: string;
}

interface StatusInfo {
  BackendState?: string;
  Peer?: Record<string, PeerInfo>;
}

interface StatusFile {
  ip?: string;
  status?: string;
  err?: string;
  ts?: number;
  pingMs?: number;
  // 每个节点的隧道延迟：{"100.x.x.x": 377}，由 pingAll 写入
  peerLat?: Record<string, number>;
}

// 状态文件超过这个时长没更新，就认为 VPN 已断开（扩展每 2 秒写一次）
const STALE_MS: number = 15000;
// 开关请求的有效期：点下去到真实状态落定一般 3-8 秒
const PENDING_MS: number = 10000;

interface PendingInfo {
  want?: string;
  ts?: number;
}

// 读取"正在切换"标记（vpntoggle.writeTogglePending 写入）
function readPending(dir: string): PendingInfo | null {
  try {
    const f = fs.openSync(dir + '/toggle.req', fs.OpenMode.READ_ONLY);
    const buf = new ArrayBuffer(256);
    const n = fs.readSync(f.fd, buf);
    fs.closeSync(f);
    if (n <= 0) {
      return null;
    }
    const text: string = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf.slice(0, n)));
    return JSON.parse(text) as PendingInfo;
  } catch (e) {
    return null;
  }
}

function readStatusFile(path: string): StatusFile | null {
  try {
    const f = fs.openSync(path, fs.OpenMode.READ_ONLY);
    const buf = new ArrayBuffer(131072);
    const n = fs.readSync(f.fd, buf);
    fs.closeSync(f);
    if (n <= 0) {
      return null;
    }
    const decoder = util.TextDecoder.create('utf-8');
    const text: string = decoder.decodeToString(new Uint8Array(buf.slice(0, n)));
    return JSON.parse(text) as StatusFile;
  } catch (e) {
    return null;
  }
}

export function buildCardData(statusPath: string): CardData {
  const file: StatusFile | null = readStatusFile(statusPath);
  const now: number = Date.now();
  const fresh: boolean = file !== null && file.ts !== undefined && (now - file.ts) < STALE_MS;
  // 排查用：把读到的路径、文件 ts 和当前时间打出来，方便看新鲜度判断
  hilog.info(0x0000, 'CardData', 'path=%{public}s ts=%{public}s now=%{public}d age=%{public}d fresh=%{public}s',
    statusPath.replace('/data', ''), file !== null && file.ts !== undefined ? String(file.ts) : 'none',
    now, file !== null && file.ts !== undefined ? now - file.ts : -1, String(fresh));
  // 先看"正在切换"标记，再判断状态是否新鲜：
  // VPN 刚关/刚开时状态文件是旧的或已删除，这一步如果放在后面，
  // 会先返回"未连接(红)"，把卡片上刚变黄的开关打回红色。
  const pendEarly: PendingInfo | null = readPending(
    statusPath.lastIndexOf('/') >= 0 ? statusPath.substring(0, statusPath.lastIndexOf('/')) : statusPath);
  if (pendEarly !== null && pendEarly.ts !== undefined && (now - pendEarly.ts) < PENDING_MS
    && (pendEarly.want === 'on' || pendEarly.want === 'off')) {
    const goingOn: boolean = pendEarly.want === 'on';
    hilog.info(0x0000, 'CardData', 'pending override(early): %{public}s age=%{public}d', pendEarly.want, now - pendEarly.ts);
    return {
      light: 'amber',
      statusText: goingOn ? '连接中' : '断开中',
      peers: '—/—',
      latency: '—',
      vpnOn: goingOn,
      list: [],
      updated: ''
    };
  }
  if (!fresh) {
    return { light: 'red', statusText: '未连接', peers: '—/—', latency: '—', vpnOn: false, list: [], updated: '' };
  }

  let backend: string = '';
  let online: number = 0;
  let total: number = 0;
  let stPeers: Record<string, PeerInfo> = {};
  try {
    const st: StatusInfo = JSON.parse(file!.status !== undefined && file!.status !== '' ? file!.status! : '{}') as StatusInfo;
    backend = st.BackendState !== undefined ? st.BackendState : '';
    stPeers = st.Peer !== undefined ? st.Peer : {};
    const keys: string[] = Object.keys(stPeers);
    total = keys.length;
    for (let i = 0; i < keys.length; i++) {
      if (stPeers[keys[i]].Online === true) {
        online++;
      }
    }
  } catch (e) {
    // status 解析失败时按"连接中"处理，不误报成已连接
  }

  let light: string = 'amber';
  let statusText: string = '连接中';
  if (backend === 'Running') {
    if (online > 0) {
      light = 'green';
      statusText = '已连接';
    } else {
      light = 'amber';
      statusText = '无在线设备';
    }
  }

  // 节点明细：在线在前、离线在后，最多 CARD_ROWS 行。
  // 延迟来自 pingAll 写进同一个文件的 peerLat；名字优先用用户设的简称。
  const lat: Record<string, number> = (file!.peerLat !== undefined) ? file!.peerLat! : {};
  const dir: string = statusPath.lastIndexOf('/') >= 0 ? statusPath.substring(0, statusPath.lastIndexOf('/')) : statusPath;
  const aliases: Record<string, string> = readAliases(dir);
  const list: PeerRow[] = [];
  const keys: string[] = Object.keys(stPeers);
  for (let pass = 0; pass < 2; pass++) {
    const wantOnline: boolean = (pass === 0);
    for (let i = 0; i < keys.length && list.length < CARD_ROWS; i++) {
      const p: PeerInfo = stPeers[keys[i]];
      const isOnline: boolean = (p.Online === true);
      if (isOnline !== wantOnline) {
        continue;
      }
      let ip: string = '';
      if (p.TailscaleIPs !== undefined && p.TailscaleIPs!.length > 0) {
        ip = p.TailscaleIPs![0];
      }
      const ms: number = (ip !== '' && lat[ip] !== undefined) ? lat[ip] : 0;
      const rawName: string = (p.HostName !== undefined && p.HostName !== '') ? p.HostName! : ip;
      const direct: boolean = (p.CurAddr !== undefined && p.CurAddr !== '');
      list.push({
        name: displayName(aliases, ip, rawName),
        latency: (isOnline && ms > 0) ? `${ms} ms` : '—',
        online: isOnline,
        via: direct ? '直连' : '中继'
      });
    }
  }

  const ms0: number = (file!.pingMs !== undefined && file!.pingMs! > 0) ? file!.pingMs! : 0;
  // 刚点过开关：这段时间内一律按"连接中/断开中"显示，
  // 避免系统强制刷新卡片时把旧快照推过来、把开关弹回原位置
  const pend: PendingInfo | null = readPending(dir);
  if (pend !== null && pend.ts !== undefined && (now - pend.ts) < PENDING_MS && pend.want !== undefined) {
    const goingOn: boolean = pend.want === 'on';
    hilog.info(0x0000, 'CardData', 'pending override: %{public}s age=%{public}d', pend.want, now - pend.ts);
    return {
      light: 'amber',
      statusText: goingOn ? '连接中' : '断开中',
      peers: total > 0 ? `${online}/${total}` : '—/—',
      latency: ms0 > 0 ? `${ms0} ms` : '—',
      vpnOn: goingOn,
      list: list,
      updated: ''
    };
  }

  const t: Date = new Date(file!.ts !== undefined ? file!.ts! : now);
  const hh: string = t.getHours() < 10 ? '0' + t.getHours() : '' + t.getHours();
  const mm: string = t.getMinutes() < 10 ? '0' + t.getMinutes() : '' + t.getMinutes();
  const ss: string = t.getSeconds() < 10 ? '0' + t.getSeconds() : '' + t.getSeconds();
  return {
    light: light,
    statusText: statusText,
    peers: total > 0 ? `${online}/${total}` : '—/—',
    latency: ms0 > 0 ? `${ms0} ms` : '—',
    vpnOn: true,
    list: list,
    updated: `${hh}:${mm}:${ss}`
  };
}

// 卡片绑定数据的结构。ArkTS 卡片的 LocalStorage 对复杂对象不友好（实测数组/数字会转换失败），
// 所以节点明细拆成 n0..n4 / m0..m4 / o0..o4 三组扁平字段。
export interface CardBinding {
  light: string;
  statusText: string;
  peers: string;
  latency: string;
  vpnOn: boolean;
  pending: boolean;
  rev: string;
  n0: string; m0: string; o0: boolean;
  n1: string; m1: string; o1: boolean;
  n2: string; m2: string; o2: boolean;
  n3: string; m3: string; o3: boolean;
  n4: string; m4: string; o4: boolean;
  v0: string; v1: string; v2: string; v3: string; v4: string;
  upd: string;
}

export function toFormData(d: CardData): CardBinding {
  const r = (i: number): PeerRow | null => (i < d.list.length) ? d.list[i] : null;
  return {
    light: d.light,
    statusText: d.statusText,
    peers: d.peers,
    latency: d.latency,
    vpnOn: d.vpnOn,
    pending: false,
    rev: String(Date.now()),
    n0: r(0) !== null ? r(0)!.name : '',
    m0: r(0) !== null ? r(0)!.latency : '',
    o0: r(0) !== null ? r(0)!.online : false,
    n1: r(1) !== null ? r(1)!.name : '',
    m1: r(1) !== null ? r(1)!.latency : '',
    o1: r(1) !== null ? r(1)!.online : false,
    n2: r(2) !== null ? r(2)!.name : '',
    m2: r(2) !== null ? r(2)!.latency : '',
    o2: r(2) !== null ? r(2)!.online : false,
    n3: r(3) !== null ? r(3)!.name : '',
    m3: r(3) !== null ? r(3)!.latency : '',
    o3: r(3) !== null ? r(3)!.online : false,
    n4: r(4) !== null ? r(4)!.name : '',
    m4: r(4) !== null ? r(4)!.latency : '',
    o4: r(4) !== null ? r(4)!.online : false,
    v0: r(0) !== null ? r(0)!.via : '',
    v1: r(1) !== null ? r(1)!.via : '',
    v2: r(2) !== null ? r(2)!.via : '',
    v3: r(3) !== null ? r(3)!.via : '',
    v4: r(4) !== null ? r(4)!.via : '',
    upd: d.updated
  };
}

// 读注册过的卡片 id。卡片进程写，VPN 扩展和 App 读，用来主动推送刷新。
export function readFormIds(appDir: string): string[] {
  try {
    const f = fs.openSync(appDir + '/form-ids.json', fs.OpenMode.READ_ONLY);
    const buf = new ArrayBuffer(4096);
    const n = fs.readSync(f.fd, buf);
    fs.closeSync(f);
    if (n <= 0) {
      return [];
    }
    const decoder = util.TextDecoder.create('utf-8');
    const text: string = decoder.decodeToString(new Uint8Array(buf.slice(0, n)));
    return JSON.parse(text) as string[];
  } catch (e) {
    return [];
  }
}

export function writeFormIds(appDir: string, ids: string[]): void {
  try {
    const f = fs.openSync(appDir + '/form-ids.json',
      fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    fs.writeSync(f.fd, JSON.stringify(ids));
    fs.closeSync(f);
  } catch (e) {
  }
}
