// 卡片开关的共享实现：EntryAbility 被 call 事件在后台拉起后调用这里。
//
// 为什么不在 FormExtensionAbility 里直接开关：
// 卡片扩展空闲 10 秒会被系统回收，它拉起的 VPN 扩展会跟着一起销毁
// （真机日志：10:19:16 起 VPN，10:19:26 onDestroy）。
// 改用 call 事件把 UIAbility 拉到后台执行，VPN 才能长期存活。
//
// 卡片和 App 用同一个判断：ts-status.json 15 秒内有更新 = VPN 在跑。
import common from '@ohos.app.ability.common';
import Want from '@ohos.app.ability.Want';
import vpnExtension from '@ohos.net.vpnExtension';
import connection from '@ohos.net.connection';
import hilog from '@ohos.hilog';
import preferences from '@ohos.data.preferences';
import fs from '@ohos.file.fs';
import util from '@ohos.util';
import formProvider from '@ohos.app.form.formProvider';
import formBindingData from '@ohos.app.form.formBindingData';
import { buildCardData, readFormIds, CardData, toFormData } from './carddata';
import { loadAuthKey } from './securekey';

const BUNDLE: string = 'com.ronnie.harmonytailscale';
const STATUS_FILE: string = '/ts-status.json';
const FRESH_MS: number = 15000;
// 开关请求标记：从点击到真实状态落定的这段时间里，
// 所有推给卡片的数据都带上"连接中/断开中"，避免被旧快照打回
const PENDING_FILE: string = '/toggle.req';

export function writeTogglePending(appDir: string, wantOn: boolean): void {
  try {
    const f = fs.openSync(appDir + PENDING_FILE, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    fs.writeSync(f.fd, JSON.stringify({ want: wantOn ? 'on' : 'off', ts: Date.now() }));
    fs.closeSync(f);
  } catch (e) {
  }
}

interface TogglePending {
  want?: string;
  ts?: number;
}

export function readTogglePending(appDir: string): TogglePending | null {
  try {
    const f = fs.openSync(appDir + PENDING_FILE, fs.OpenMode.READ_ONLY);
    const buf = new ArrayBuffer(256);
    const n = fs.readSync(f.fd, buf);
    fs.closeSync(f);
    if (n <= 0) {
      return null;
    }
    const text: string = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf.slice(0, n)));
    return JSON.parse(text) as TogglePending;
  } catch (e) {
    return null;
  }
}

export function clearTogglePending(appDir: string): void {
  try {
    fs.unlinkSync(appDir + PENDING_FILE);
  } catch (e) {
  }
}

// 状态文件在 FRESH_MS 内更新过就认为 VPN 在跑。卡片和 App 共用这一个判断。
export function vpnRunning(appDir: string): boolean {
  try {
    const f = fs.openSync(appDir + STATUS_FILE, fs.OpenMode.READ_ONLY);
    const buf = new ArrayBuffer(131072);
    const n = fs.readSync(f.fd, buf);
    fs.closeSync(f);
    if (n <= 0) {
      return false;
    }
    const text: string = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf.slice(0, n)));
    const d = JSON.parse(text) as Record<string, Object>;
    const ts: number = (d['ts'] !== undefined) ? Number(d['ts']) : 0;
    return ts > 0 && (Date.now() - ts) < FRESH_MS;
  } catch (e) {
    return false;
  }
}

function pushState(appDir: string, d: CardData): void {
  try {
    const ids: string[] = readFormIds(appDir);
    hilog.info(0x0000, 'Tailscale', 'pushState %{public}s/%{public}s ids=%{public}d',
      d.light, d.statusText, ids.length);
    for (let i = 0; i < ids.length; i++) {
      formProvider.updateForm(ids[i], formBindingData.createFormBindingData(toFormData(d))).then(() => {
        hilog.info(0x0000, 'Tailscale', 'updateForm ok %{public}s', ids[i]);
      }).catch((e: Error) => {
        hilog.error(0x0000, 'Tailscale', 'updateForm failed %{public}s: %{public}s', ids[i], e.message);
      });
    }
  } catch (e) {
  }
}

// 连接中这类合成状态：没有节点明细
function connectingData(): CardData {
  return { light: 'amber', statusText: '连接中', peers: '—/—', latency: '—', vpnOn: true, list: [], updated: '' };
}

// 主动把最新状态推给桌面卡片
export function pushCards(appDir: string): void {
  try {
    const d: CardData = buildCardData(appDir + STATUS_FILE);
    pushState(appDir, d);
  } catch (e) {
  }
}

// 系统里是否真的存在 VPN 网卡。false 是权威结论，null 表示查询失败、需要兜底。
async function systemVpnOn(): Promise<boolean | null> {
  try {
    const nets: connection.NetHandle[] = await connection.getAllNets();
    for (let i = 0; i < nets.length; i++) {
      try {
        const caps: connection.NetCapabilities = await connection.getNetCapabilities(nets[i]);
        const types = caps.bearerTypes;
        if (types !== undefined && types.indexOf(connection.NetBearType.BEARER_VPN) >= 0) {
          return true;
        }
      } catch (e) {
      }
    }
    return false;
  } catch (e) {
    return null;
  }
}

// 和 App 首页用完全相同的 want 结构，Key 也读同一份 Preferences
async function buildVpnWant(ctx: common.Context): Promise<Want> {
  let authKey: string = '';
  let hostname: string = '';
  try {
    const pref = await preferences.getPreferences(ctx, 'tailscale');
    authKey = await loadAuthKey(ctx);
    hostname = await pref.get('hostname', '') as string;
  } catch (e) {
  }
  return {
    bundleName: BUNDLE,
    abilityName: 'VpnExtAbility',
    parameters: {
      address: '',
      mtu: '1280',
      hostname: hostname !== '' ? hostname : 'harmony-phone',
      authKey: authKey,
      controlURL: ''
    }
  };
}

// 开关一次。target='on' 表示"我要开启"，'off' 表示"我要关闭"，
// 空字符串是兼容老卡片的"取反"模式。返回操作后的真实状态（true=已开启）。
//
// 为什么必须带目标状态：卡片上的状态是最后一次推送的快照，可能比真实状态旧
// （进程被杀、安装新包之后尤其明显）。如果后台再按真实状态取反，用户点"关闭"
// 反而会把 VPN 打开 —— 这就是"开启关闭搞错"的来源。
export async function toggleVpnOnce(ctx: common.Context, target: string = ''): Promise<boolean> {
  const appDir: string = ctx.getApplicationContext().filesDir;
  // 同一次点击可能被投递两次（want + callee，实测间隔 1.7 秒）。
  // 上一次还没落定又收到同方向的请求，直接忽略，避免重复启动 VPN 扩展。
  if (target === 'on' || target === 'off') {
    const existing: TogglePending | null = readTogglePending(appDir);
    if (existing !== null && existing.want === target && existing.ts !== undefined
      && (Date.now() - existing.ts) < 8000) {
      hilog.info(0x0000, 'Tailscale', 'toggle in-flight, ignored target=%{public}s', target);
      return target === 'on';
    }
  }
  // 先把"正在切换"的意图落成文件：卡片那边的每次推送都会读到它，
  // 即使卡片组件被重建、被系统强制刷新，也不会把开关打回旧状态
  if (target === 'on' || target === 'off') {
    writeTogglePending(appDir, target === 'on');
    // 立刻推一次：卡片马上从"未连接"变成"连接中/断开中"，不用等下一次轮询
    pushCards(appDir);
  }
  // 以系统 VPN 网卡为准：状态文件可能残留（扩展刚被杀时文件还在），只看文件会误判
  const sys: boolean | null = await systemVpnOn();
  const fileUp: boolean = vpnRunning(appDir);
  const wasOn: boolean = (sys === null) ? fileUp : sys;
  const want: Want = await buildVpnWant(ctx);

  if (target === 'on' || target === 'off') {
    const wantOn: boolean = target === 'on';
    hilog.info(0x0000, 'Tailscale', 'toggle target=%{public}s systemVpn=%{public}s file=%{public}s',
      target, String(sys), String(fileUp));
    // 判断"已经是目标状态"不能只看系统网卡：
    //   - 刚关掉的几秒里系统 VPN 网卡还在（sys=true），但状态文件已经删了；
    //   - 刚开始的几秒里网卡在、状态文件还没写（fileUp=false）。
    // 前者要点"开启"必须真的去开，后者要忽略，否则会重复启动。
    // 区分依据是状态文件的存活时间：文件还在且 30 秒内写过 = 正在连接。
    let connecting: boolean = false;
    if (wantOn && sys === true && !fileUp) {
      try {
        const st = fs.statSync(appDir + STATUS_FILE);
        connecting = (Date.now() - st.mtime * 1000) < 30000;
      } catch (e) {
        connecting = false;
      }
    }
    const running: boolean = wantOn ? (sys === true && (fileUp || connecting)) : (sys === false && !fileUp);
    if (running) {
      // 真的已经是目标状态：不动网卡，只把真实状态推回卡片纠正显示
      pushCards(appDir);
      hilog.info(0x0000, 'Tailscale', 'toggle no-op: already %{public}s', target);
      // 可能是"刚关掉、系统网卡还没销毁"的窗口期误判：1.8 秒后复核一次，
      // 那时扩展要是还活着状态文件就有了（会走 no-op），没活就真的去启动。
      if (wantOn && sys === true && !fileUp) {
        setTimeout(() => {
          toggleVpnOnce(ctx, 'on').catch(() => {});
        }, 1800);
        return wasOn;   // 标记留给复核那次清理
      }
      clearTogglePending(appDir);
      return wasOn;
    }
    try {
      if (wantOn) {
        // 点下去立刻给反馈，别让用户以为没点上；真实状态随后覆盖
        pushState(appDir, connectingData());
        await vpnExtension.startVpnExtensionAbility(want);
      } else {
        await vpnExtension.stopVpnExtensionAbility(want);
        try {
          fs.unlinkSync(appDir + STATUS_FILE);
        } catch (e) {
        }
        // 关停已经落定：先清"切换中"标记，再推最终状态。
        // 反过来会把"断开中"推给卡片，而 EntryAbility 是后台拉起的进程，
        // 经常等不到 3 秒补推就被系统回收 —— 卡片就永远停在"断开中"
        // （2026-11-29 真机日志：关闭只用了 99ms，是显示没落定）。
        clearTogglePending(appDir);
        pushCards(appDir);
        hilog.info(0x0000, 'Tailscale', 'toggle settled off');
        return false;
      }
    } catch (e) {
      // 启动/停止失败（权限、已被系统拒绝等）：必须清掉"正在切换"，
      // 否则卡片会一直停在黄色"连接中"，没有任何路径能恢复。
      hilog.error(0x0000, 'Tailscale', 'toggle failed: %{public}s', (e as Error).message);
      clearTogglePending(appDir);
      pushCards(appDir);
      return wasOn;
    }
    pushCards(appDir);
    // 建链要几秒，补两次刷新，卡片上能看到 红 → 黄 → 绿
    setTimeout(() => { pushCards(appDir); }, 3000);
    setTimeout(() => { pushCards(appDir); }, 8000);
    clearTogglePending(appDir);
    return wantOn;
  }

  // 兼容：没有目标状态时按真实状态取反
  if (sys === true && !fileUp) {
    let staleMs: number = -1;
    try {
      const st = fs.statSync(appDir + STATUS_FILE);
      staleMs = Date.now() - st.mtime * 1000;
    } catch (e) {
      staleMs = -1;
    }
    if (staleMs < 30000) {
      hilog.info(0x0000, 'Tailscale', 'toggle ignored: connecting (staleMs=%{public}d)', staleMs);
      return true;
    }
  }
  hilog.info(0x0000, 'Tailscale', 'toggle decision: systemVpn=%{public}s file=%{public}s',
    String(sys), String(fileUp));
  if (wasOn) {
    await vpnExtension.stopVpnExtensionAbility(want);
    try {
      fs.unlinkSync(appDir + STATUS_FILE);
    } catch (e) {
    }
  } else {
    pushState(appDir, connectingData());
    await vpnExtension.startVpnExtensionAbility(want);
  }
  pushCards(appDir);
  setTimeout(() => { pushCards(appDir); }, 3000);
  setTimeout(() => { pushCards(appDir); }, 8000);
  return !wasOn;
}
