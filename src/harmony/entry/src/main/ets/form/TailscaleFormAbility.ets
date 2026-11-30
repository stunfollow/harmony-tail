// 卡片提供方：负责卡片的创建、刷新，以及"点开关直接开关 VPN"这条链路。
//
// 关键点：
//   1. 卡片数字区用的是 router 事件，直接拉起 EntryAbility，App 本体不变；
//   2. 开关用的是 message 事件，回调到本扩展的 onFormEvent，不打开 App；
//   3. 本扩展和 VPN 扩展同属一个应用沙箱，能读同一个 ts-status.json 和 preferences；
//   4. 万一卡片进程里启动 VPN 被系统拒绝，退回"拉起 App 自动执行"。
import FormExtensionAbility from '@ohos.app.form.FormExtensionAbility';
import formBindingData from '@ohos.app.form.formBindingData';
import formProvider from '@ohos.app.form.formProvider';
import Want from '@ohos.app.ability.Want';
import preferences from '@ohos.data.preferences';
import vpnExtension from '@ohos.net.vpnExtension';
import hilog from '@ohos.hilog';
import fs from '@ohos.file.fs';
import { buildCardData, readFormIds, writeFormIds, CardData, toFormData } from '../common/carddata';
import { loadAuthKey } from '../common/securekey';

const TAG: string = 'TailscaleForm';
const BUNDLE: string = 'com.ronnie.harmonytailscale';
const STATUS_FILE: string = '/ts-status.json';

export default class TailscaleFormAbility extends FormExtensionAbility {
  private appDir(): string {
    return this.context.getApplicationContext().filesDir;
  }

  private data(): CardData {
    return buildCardData(this.appDir() + STATUS_FILE);
  }

  private toBinding(d: CardData): formBindingData.FormBindingData {
    return formBindingData.createFormBindingData(toFormData(d));
  }

  onAddForm(want: Want): formBindingData.FormBindingData {
    // 记住卡片 id，VPN 扩展和 App 靠它主动推刷新
    const id: string = want.parameters !== undefined ? String(want.parameters['ohos.extra.param.key.form_identity']) : '';
    if (id !== '' && id !== 'undefined') {
      const ids: string[] = readFormIds(this.appDir());
      if (ids.indexOf(id) < 0) {
        ids.push(id);
        writeFormIds(this.appDir(), ids);
      }
    }
    hilog.info(0x0000, TAG, 'onAddForm id=%{public}s', id);
    return this.toBinding(this.data());
  }

  // 系统要求卡片更新（用户触碰、周期刷新）。可以推：
  // buildCardData 第一步就检查 toggle.req，切换期间返回的是"连接中"，
  // 不会再把刚变黄的开关推成红色；同时这条路径是 VPN 扩展死掉后
  // 卡片唯一能自愈（刷成未连接）的机会。
  onUpdateForm(formId: string): void {
    formProvider.updateForm(formId, this.toBinding(this.data())).catch(() => {});
  }

  onRemoveForm(formId: string): void {
    const ids: string[] = readFormIds(this.appDir()).filter((v: string) => v !== formId);
    writeFormIds(this.appDir(), ids);
  }

  // message 事件回调：卡片上只有开关会走到这里
  onFormEvent(formId: string, message: string): void {
    hilog.info(0x0000, TAG, 'onFormEvent %{public}s', message);
    let method: string = '';
    try {
      const m = JSON.parse(message) as Record<string, string>;
      method = (m['method'] !== undefined) ? m['method'] : '';
    } catch (e) {
      method = message;
    }
    if (method === 'intent') {
      // 卡片点开关会同时发 message(intent) 和 call(toggle)：
      // "正在切换"的标记只由真正执行开关的 EntryAbility（toggleVpnOnce）写。
      // 这里不能再写：message 往往比 call 晚几百毫秒，等它到时 call 可能已经
      // 关完 VPN 并清掉标记，再写一次就会让后续推送重新读到"断开中"，
      // 卡片永远停在过渡态（2026-11-29 真机日志确认）。这里只推一次卡片。
      let want: string = 'on';
      try {
        const m = JSON.parse(message) as Record<string, string>;
        if (m['want'] === 'off') { want = 'off'; }
      } catch (e) {
      }
      this.refresh(formId);
      hilog.info(0x0000, TAG, 'intent %{public}s', want);
      return;
    }
    if (method === 'refresh') {
      // 卡片上的手动刷新：让 VPN 扩展立刻补测一轮延迟，再把新数据推回卡片。
      // 扩展每 2 秒轮询一次，看到 refresh.req 就会执行 pingOnce。
      try {
        const f = fs.openSync(this.appDir() + '/refresh.req', fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
        fs.closeSync(f);
      } catch (e) {
      }
      // 留 2.8 秒给 VPN 扩展测延迟、写状态，再把数据推回卡片（转圈也能转够一圈）
      setTimeout(() => { this.refresh(formId); }, 2800);
      hilog.info(0x0000, TAG, 'manual refresh');
      return;
    }
    if (method !== 'toggle') {
      return;
    }
    this.toggle(formId);
  }

  private async toggle(formId: string): Promise<void> {
    const on: boolean = this.data().vpnOn;
    const want: Want = await this.vpnWant();
    try {
      if (on) {
        await vpnExtension.stopVpnExtensionAbility(want);
      } else {
        await vpnExtension.startVpnExtensionAbility(want);
      }
      // 建链要几秒，分三次刷新，卡片上能看到 红 → 黄 → 绿
      setTimeout(() => { this.refresh(formId); }, 800);
      setTimeout(() => { this.refresh(formId); }, 3000);
      setTimeout(() => { this.refresh(formId); }, 6500);
    } catch (e) {
      hilog.error(0x0000, TAG, 'toggle failed: %{public}s', (e as Error).message);
      // FormExtensionContext 没有 startAbility，无法在这里拉起 App；
      // 失败就只刷新卡片，用户点数字区进 App 再开关。
      this.refresh(formId);
    }
  }

  private refresh(formId: string): void {
    formProvider.updateForm(formId, this.toBinding(this.data())).catch(() => {});
  }

  // 复用 App 的 want 结构：地址留空，让 VPN 扩展用自己缓存的 tailnet IP
  private async vpnWant(): Promise<Want> {
    let authKey: string = '';
    let hostname: string = '';
    try {
      const pref = await preferences.getPreferences(this.context, 'tailscale');
      authKey = await loadAuthKey(this.context);
      hostname = await pref.get('hostname', '') as string;
    } catch (e) {
      hilog.error(0x0000, TAG, 'read prefs failed: %{public}s', (e as Error).message);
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
}
