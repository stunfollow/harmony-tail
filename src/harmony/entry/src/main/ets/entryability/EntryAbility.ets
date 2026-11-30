// 应用主 Ability：加载首页；另外承接卡片开关的 call 事件。
//
// 卡片上的开关用 call 事件拉起本 Ability（后台），由它去启动/停止 VPN。
// 不在 FormExtensionAbility 里直接开关，因为卡片扩展 10 秒就被回收，
// 它拉起的 VPN 会跟着销毁（真机验证过）。
//
// call 事件有两种到达方式：
//   1. Ability 尚未启动：参数在 onCreate 的 want.parameters 里；
//   2. Ability 已在后台：走 callee 回调（方法名 = params.method）。
// 两条都处理，并用 1.5 秒去重，避免同一次点击触发两次。
import UIAbility from '@ohos.app.ability.UIAbility';
import window from '@ohos.window';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import Want from '@ohos.app.ability.Want';
import hilog from '@ohos.hilog';
import rpc from '@ohos.rpc';
import fs from '@ohos.file.fs';
import { toggleVpnOnce } from '../common/vpntoggle';

const TAG: string = 'Tailscale';
const TOGGLE_METHOD: string = 'toggle';

// callee 回调必须返回一个 Parcelable，否则调用会失败
class OkParcel implements rpc.Parcelable {
  code: number = 0;
  text: string = 'ok';

  marshalling(dataOut: rpc.MessageSequence): boolean {
    dataOut.writeInt(this.code);
    dataOut.writeString(this.text);
    return true;
  }

  unmarshalling(dataIn: rpc.MessageSequence): boolean {
    this.code = dataIn.readInt();
    this.text = dataIn.readString();
    return true;
  }
}

export default class EntryAbility extends UIAbility {
  private stage: window.WindowStage | null = null;
  private contentLoaded: boolean = false;
  private fromCard: boolean = false;
  private lastToggle: number = 0;
  private toggling: boolean = false;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(0x0000, TAG, 'EntryAbility onCreate');
    // 监听后续 call 事件（Ability 已在后台时走这里）
    try {
      this.callee.on('refresh', (data: rpc.MessageSequence) => {
        hilog.info(0x0000, TAG, 'callee refresh');
        this.requestRefresh();
        return new OkParcel();
      });
      this.callee.on(TOGGLE_METHOD, (data: rpc.MessageSequence) => {
        let method: string = TOGGLE_METHOD;
        let target: string = '';
        try {
          const params = JSON.parse(data.readString()) as Record<string, string>;
          if (params['method'] !== undefined) {
            method = params['method'];
          }
          // 卡片会带明确目标：on=要开，off=要关
          const w: string = params['want'] !== undefined ? params['want'] : '';
          if (w === 'on' || w === 'off') {
            target = w;
          }
        } catch (e) {
        }
        hilog.info(0x0000, TAG, 'callee %{public}s target=%{public}s', method, target);
        if (method === 'refresh') {
          this.requestRefresh();
        } else {
          this.requestToggle(target);
        }
        return new OkParcel();
      });
    } catch (e) {
      hilog.error(0x0000, TAG, 'callee register failed: %{public}s', (e as Error).message);
    }
    // 首次从卡片启动时，参数在 want 里
    if (this.isRefreshWant(want)) {
      this.requestRefresh();
    } else if (this.isToggleWant(want)) {
      this.fromCard = true;
      this.requestToggle(this.targetOf(want));
    }
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    if (this.isRefreshWant(want)) {
      this.requestRefresh();
      return;
    }
    if (this.isToggleWant(want)) {
      this.fromCard = true;
      this.requestToggle(this.targetOf(want));
      return;
    }
    // 普通启动：如果之前是卡片后台启动、没加载过页面，这时补上
    if (!this.contentLoaded) {
      this.fromCard = false;
      this.loadUi();
    }
  }

  // 卡片带过来的目标状态：on=要开，off=要关；老版本卡片没有这个参数时为空
  private targetOf(want: Want): string {
    const p = want.parameters;
    if (p === undefined) {
      return '';
    }
    const w: Object | undefined = p['want'];
    return (w === 'on' || w === 'off') ? String(w) : '';
  }

  private isRefreshWant(want: Want): boolean {
    const p = want.parameters;
    return p !== undefined && p['method'] === 'refresh';
  }

  // 卡片点刷新：写一个 refresh.req，VPN 扩展每 2 秒轮询看到就立刻补测一轮延迟
  private requestRefresh(): void {
    try {
      const dir: string = this.context.getApplicationContext().filesDir;
      const f = fs.openSync(dir + '/refresh.req', fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      fs.closeSync(f);
      hilog.info(0x0000, TAG, 'refresh requested');
    } catch (e) {
      hilog.error(0x0000, TAG, 'refresh request failed: %{public}s', (e as Error).message);
    }
  }

  private isToggleWant(want: Want): boolean {
    const p = want.parameters;
    if (p === undefined) {
      return false;
    }
    return p['method'] === TOGGLE_METHOD || p['autoToggle'] !== undefined;
  }

  // 同一次点击可能同时走 want 和 callee（实测间隔 1.7 秒）。
  // 窗口必须大于这个间隔，否则第二次会再启动一次 VPN 扩展（双实例）。
  private requestToggle(target: string): void {
    const now: number = Date.now();
    if (this.toggling || now - this.lastToggle < 3000) {
      hilog.info(0x0000, TAG, 'toggle ignored (duplicate within 3s)');
      return;
    }
    this.lastToggle = now;
    this.toggling = true;
    toggleVpnOnce(this.context, target).then((on: boolean) => {
      this.toggling = false;
      hilog.info(0x0000, TAG, 'card toggle done, now on=%{public}s', String(on));
    }).catch((e: Error) => {
      this.toggling = false;
      hilog.error(0x0000, TAG, 'card toggle failed: %{public}s', e.message);
    });
  }

  private loadUi(): void {
    if (this.stage === null || this.contentLoaded) {
      return;
    }
    this.contentLoaded = true;
    this.stage.loadContent('pages/Index', (err) => {
      if (err.code) {
        this.contentLoaded = false;
        hilog.error(0x0000, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
      }
    });
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.stage = windowStage;
    // 先把窗口底色设成页面底色，避免冷启动时闪一下黑/白框
    try {
      windowStage.getMainWindowSync().setWindowBackgroundColor('#F7F8FA');
    } catch (e) {
    }
    // 卡片拉起的后台启动也把页面加载好：内容加载不等于把窗口提到前台，
    // 这样用户之后点卡片/图标进来是秒开，不会先看到空页面再等渲染。
    this.loadUi();
    if (this.fromCard) {
      hilog.info(0x0000, TAG, 'background launch from card, UI preloaded');
    }
  }

  onDestroy(): void {
    try {
      this.callee.off(TOGGLE_METHOD);
      this.callee.off('refresh');
    } catch (e) {
    }
    hilog.info(0x0000, TAG, 'EntryAbility onDestroy');
  }
}
