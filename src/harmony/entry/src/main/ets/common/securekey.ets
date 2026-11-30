// Auth Key 的安全存储：使用 Asset Store Kit（系统凭据库）。
//
// 为什么不用手搓 HUKS：实测 HUKS 别名在应用更新后解密报 "parameter does not exist"，
// 密文还在、密钥没了。Asset Store 是鸿蒙给应用存凭据的标准组件，
// 由系统服务托管加密密钥，跨进程、跨应用更新都稳定。
//
// 迁移：
//   - 旧的明文 authKey（Preferences）→ 写入 Asset 后删除
//   - 旧的 HUKS 信封 authKeyEnc → 已无法解密，直接清掉，等用户重新绑定
import asset from '@ohos.security.asset';
import preferences from '@ohos.data.preferences';
import util from '@ohos.util';
import common from '@ohos.app.ability.common';
import hilog from '@ohos.hilog';
import { BusinessError } from '@ohos.base';

const TAG: string = 'SecureKey';
const ALIAS: string = 'tailscale_auth_key';
const PREF_NAME: string = 'tailscale';
const ENC_KEY: string = 'authKeyEnc';   // 2.1.x 的 HUKS 信封，仅用于清理
const LEGACY_KEY: string = 'authKey';   // 2.0.x 的明文

function toBytes(s: string): Uint8Array {
  return new util.TextEncoder().encodeInto(s);
}

function toStr(b: Uint8Array): string {
  return util.TextDecoder.create('utf-8').decodeToString(b);
}

async function store(key: string): Promise<void> {
  const attrs: asset.AssetMap = new Map();
  attrs.set(asset.Tag.ALIAS, toBytes(ALIAS));
  attrs.set(asset.Tag.SECRET, toBytes(key));
  // 设备首次解锁后可读：VPN 需要在后台/重启后读取
  attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
  try {
    await asset.add(attrs);
    hilog.info(0x0000, TAG, 'asset added');
  } catch (e) {
    const err = e as BusinessError;
    if (err.code === asset.ErrorCode.DUPLICATED) {
      const query: asset.AssetMap = new Map();
      query.set(asset.Tag.ALIAS, toBytes(ALIAS));
      const update: asset.AssetMap = new Map();
      update.set(asset.Tag.SECRET, toBytes(key));
      await asset.update(query, update);
      hilog.info(0x0000, TAG, 'asset updated');
    } else {
      throw e as Error;
    }
  }
}

async function fetchKey(): Promise<string> {
  const query: asset.AssetMap = new Map();
  query.set(asset.Tag.ALIAS, toBytes(ALIAS));
  query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
  try {
    const result: Array<asset.AssetMap> = await asset.query(query);
    if (result.length === 0) {
      return '';
    }
    const secret = result[0].get(asset.Tag.SECRET) as Uint8Array;
    return secret !== undefined ? toStr(secret) : '';
  } catch (e) {
    const err = e as BusinessError;
    if (err.code === asset.ErrorCode.NOT_FOUND) {
      return '';
    }
    throw err as Error;
  }
}

export async function loadAuthKey(ctx: common.Context): Promise<string> {
  try {
    const key = await fetchKey();
    if (key !== '') {
      return key;
    }
  } catch (e) {
    hilog.error(0x0000, TAG, 'asset query failed: %{public}s', (e as Error).message);
  }

  // 迁移旧数据
  try {
    const pref = await preferences.getPreferences(ctx, PREF_NAME);
    const legacy = await pref.get(LEGACY_KEY, '') as string;
    const oldEnc = await pref.get(ENC_KEY, '') as string;
    if (oldEnc !== '') {
      // 2.1.x 的 HUKS 信封：密钥已不可用，清掉
      await pref.delete(ENC_KEY);
      await pref.flush();
      hilog.info(0x0000, TAG, 'dropped legacy HUKS envelope');
    }
    if (legacy !== '') {
      await store(legacy);
      await pref.delete(LEGACY_KEY);
      await pref.flush();
      hilog.info(0x0000, TAG, 'legacy plaintext key migrated to asset');
      return legacy;
    }
  } catch (e) {
    hilog.error(0x0000, TAG, 'migration failed: %{public}s', (e as Error).message);
  }
  return '';
}

export async function saveAuthKey(ctx: common.Context, key: string): Promise<void> {
  if (key === '') {
    // 空值不写、不删，避免任何"读到空 → 写回空"的路径把 Key 抹掉
    hilog.info(0x0000, TAG, 'saveAuthKey skipped: empty key');
    return;
  }
  await store(key);
  try {
    const pref = await preferences.getPreferences(ctx, PREF_NAME);
    await pref.delete(ENC_KEY);
    await pref.delete(LEGACY_KEY);
    await pref.flush();
  } catch (e) {
  }
}
