/**
 * 备份恢复页 —— 本地备份（快照→JSON 落盘）+ 恢复（解析→预览→确认→落库）。
 *
 * 迁移自 legado: ui/backup/BackupActivity.kt + ui/backup/RestoreActivity.kt
 * （GPL-3.0）。预览校验/文件名/汇总聚合在 viewmodel/BackupViewModel.ets（可被
 * .compiler 真检查 + Node 转译断言）；本文件只做绑定与转发。
 *
 * 流程（同 legado Restore 的三段式）：
 *   备份：一键采集四类数据 → 序列化 → filesDir/backup/legado_backup_<ts>.json
 *   恢复：选/粘贴备份文本 → 预览（版本/条数/时间 + 校验错误）→ 选书源冲突策略
 *         → 二次确认 → 落库（书源三种合并模式 / 书籍覆盖 bookUrl / 规则按 id）
 *
 * 危险操作约定：恢复落库必须二次确认（Stack 遮罩 @Builder，同 BookshelfPage 模式）。
 * WebDAV 云备份：本页已含「WebDAV 云备份」卡片（连接检查 / 上传快照 / 远端列表 /
 * 拉取恢复），端口在 aboutToAppear 里注入 DefaultWebDavPort。凭据只存在本进程内。
 */

import { HIcon } from '../ui/HarmonyIcon';
import { common } from '@kit.AbilityKit';
import { BackupViewModel, DefaultBackupDataPort, MemoryBackupFilePort,
  DefaultWebDavPort, RestoreSummary, formatBackupTime } from '../viewmodel/BackupViewModel';
import { WebDavEntry } from '../backup/BackupManager';
import { BookSourceMergeMode } from '../backup/BookSourceIO';
import { ToastHelper } from '../ui/ToastHelper';
import { MD3_RADIUS_LARGE, MD3_TOUCH_TARGET_MIN } from '../theme/ThemeTokens';
import { router } from '@kit.ArkUI';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT,
  HMOS_MARGIN_SIDE,
  HMOS_TOUCH_TARGET_MIN
} from '../theme/HmosTokens';


@Entry
@Component
struct BackupPage {
  @State private vm: BackupViewModel =
    new BackupViewModel(new DefaultBackupDataPort(), new MemoryBackupFilePort());

  @State private backupPathInput: string = '';
  @State private showRestoreConfirm: boolean = false;
  /** WebDAV 密码是否明文显示（默认遮住） */
  @State private wdPasswordVisible: boolean = false;
  /** 三个冲突策略的选中下标（0 覆盖 / 1 跳过 / 2 副本） */
  @State private mergeModeIndex: number = 0;

  aboutToAppear(): void {
    this.vm.setSourceMergeMode(BookSourceMergeMode.OVERWRITE);
    // 注入 context：云备份成功后把时间戳写进 preferences，供首页 WebDAV 卡片展示
    this.vm.setPrefsContext(getContext(this) as common.UIAbilityContext);
    // 装配 WebDAV 端口：之前只在测试里注入过，生产链路恒提示「WebDAV 未装配」（P1）
    this.vm.setWebDavPort(new DefaultWebDavPort());
  }

  private doBackup(): void {
    this.vm.createBackup(Date.now());
    ToastHelper.short(this.vm.toastText.length > 0 ? this.vm.toastText : '备份中…');
  }

  private doPreview(): void {
    this.vm.previewBackup(this.backupPathInput);
    ToastHelper.short(this.vm.previewOk ? '解析成功，请确认后恢复' : '解析失败');
  }

  private doPickMode(index: number): void {
    this.mergeModeIndex = index;
    if (index === 0) {
      this.vm.setSourceMergeMode(BookSourceMergeMode.OVERWRITE);
    } else if (index === 1) {
      this.vm.setSourceMergeMode(BookSourceMergeMode.SKIP);
    } else {
      this.vm.setSourceMergeMode(BookSourceMergeMode.DUPLICATE);
    }
  }

  private doRestore(): void {
    this.showRestoreConfirm = false;
    this.vm.restore();
    ToastHelper.short(this.vm.toastText.length > 0 ? this.vm.toastText : '恢复中…');
  }

  private modeLabel(index: number): string {
    if (index === 0) {
      return '覆盖';
    }
    if (index === 1) {
      return '跳过';
    }
    return '副本';
  }

  build() {
    Stack() {
      Column() {
        // ── 标题栏 ──
        Row() {
          // 返回：规范「非一级页面必须有明确返回」；热区 44vp
          Row() {
            HIcon({ name: 'back', iconSize: 24, color: $r('app.color.font_primary') })
          }
          .width(MD3_TOUCH_TARGET_MIN).height(MD3_TOUCH_TARGET_MIN)
          .justifyContent(FlexAlign.Center)
          .accessibilityDescription('返回上一页')
          .onClick((): void => { router.back(); })

          Text('备份与恢复').fontSize(20).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.font_primary'))
          Blank()
          Text(this.vm.busy ? '处理中…' : '')
            .fontSize(14).fontColor($r('app.color.font_tertiary'))
        }
        .width('100%').height(HMOS_TITLE_BAR_HEIGHT).padding({ left: 8, right: HMOS_MARGIN_SIDE })
        // 沉浸光感（HarmonyOS 7）：顶部悬浮 ULTRA_THIN + 兜底底色
        .backgroundColor($r('app.color.comp_background_primary'))
        .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))

        if (this.vm.errorText.length > 0) {
          Text(this.vm.errorText).fontSize(14).fontColor($r('app.color.danger'))
            .width('100%').padding({ left: 16, right: 16, bottom: 8 })
        }

        Scroll() {
          Column() {
            // ── 备份卡 ──
            Column() {
              Text('备份').fontSize(16).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text1'))
              Text('采集书源 / 书架 / 分组 / 替换规则，序列化为 JSON 存到应用目录 backup/。')
                .fontSize(12).fontColor($r('app.color.text3'))
                .margin({ top: 4 }).lineHeight(17)
              Button('立即备份', { type: ButtonType.Normal })
                .height(44).borderRadius(20).width('100%')
                .backgroundColor($r('app.color.brand'))
                .fontColor($r('app.color.scrim'))
                .margin({ top: 12 })
                .enabled(!this.vm.busy)
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .onClick((): void => { this.doBackup(); })
              if (this.vm.lastSavedName.length > 0) {
                Text(`最近备份：${this.vm.lastSavedName}`).fontSize(12)
                  .fontColor($r('app.color.text2')).margin({ top: 8 })
                Text(this.vm.lastSavedPath).fontSize(12)
                  .fontColor($r('app.color.text3'))
                  .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .margin({ top: 2 })
              }
            }
            .width('100%').padding(16)
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(16)

            // ── 恢复卡 ──
            Column() {
              Text('恢复').fontSize(16).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text1'))
              Text('输入备份文件路径（应用 backup/ 目录内），先解析预览再恢复。')
                .fontSize(12).fontColor($r('app.color.text3'))
                .margin({ top: 4 }).lineHeight(17)
              Row() {
                TextInput({ text: this.backupPathInput, placeholder: 'backup/legado_backup_….json' })
                  .height(40).layoutWeight(1)
                  .onChange((value: string): void => { this.backupPathInput = value; })
                Button('解析')
                  .height(40).margin({ left: 8 })
                  .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .backgroundColor($r('app.color.brand'))
                  .enabled(this.backupPathInput.length > 0 && !this.vm.busy)
                  .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                  .onClick((): void => { this.doPreview(); })
              }.width('100%').margin({ top: 12 })

              // 预览结果
              if (this.vm.previewOk) {
                Column() {
                  Row() {
                    Text(`版本 ${this.vm.previewVersion}`).fontSize(14)
                      .fontColor($r('app.color.text2'))
                    Blank()
                    Text(this.vm.previewTime).fontSize(14).fontColor($r('app.color.text2'))
                  }.width('100%')
                  Text(this.vm.previewDescribe).fontSize(14)
                    .fontColor($r('app.color.text1')).margin({ top: 6 })
                  if (this.vm.previewError.length > 0) {
                    Text(this.vm.previewError).fontSize(12)
                      .fontColor($r('app.color.warn')).margin({ top: 6 })
                  }
                }
                .width('100%').padding(12).margin({ top: 10 })
                .backgroundColor($r('app.color.fill'))
                .borderRadius(8)
              } else if (this.vm.previewError.length > 0) {
                Text(this.vm.previewError).fontSize(12)
                  .fontColor($r('app.color.danger')).margin({ top: 8 })
              }

              // 冲突策略
              Text('书源冲突策略').fontSize(14).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text1')).margin({ top: 14 })
              Row({ space: 8 }) {
                ForEach([0, 1, 2], (index: number) => {
                  Button(this.modeLabel(index), { type: ButtonType.Normal })
                    .height(36).layoutWeight(1).borderRadius(20)
                    .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                    .backgroundColor(index === this.mergeModeIndex
                      ? $r('app.color.brand') : $r('app.color.fill'))
                    .fontColor(index === this.mergeModeIndex
                      ? $r('app.color.scrim') : $r('app.color.text2'))
                    .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                    .onClick((): void => { this.doPickMode(index); })
                }, (index: number): string => String(index))
              }.width('100%').margin({ top: 8 })
              Text(this.vm.sourceMergeModeLabel() + '；书籍按 bookUrl 覆盖；规则按 id 恢复。')
                .fontSize(12).fontColor($r('app.color.text3')).margin({ top: 6 })

              Button('恢复到设备', { type: ButtonType.Normal })
                .height(44).borderRadius(20).width('100%')
                .backgroundColor($r('app.color.warn_bg'))
                .fontColor($r('app.color.warn'))
                .margin({ top: 12 })
                .enabled(this.vm.canRestore() && !this.vm.busy)
                .opacity(this.vm.canRestore() && !this.vm.busy ? 1 : 0.4)
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .onClick((): void => { this.showRestoreConfirm = true; })
            }
            .width('100%').padding(16).margin({ top: 12 })
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(16)

            // ── 恢复结果 ──
            if (this.vm.summary !== null) {
              Column() {
                Text('恢复结果').fontSize(16).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text1'))
                Text(this.vm.summary.text()).fontSize(14)
                  .fontColor(this.vm.summary.isEmpty()
                    ? $r('app.color.text3') : $r('app.color.success'))
                  .margin({ top: 6 })
              }
              .width('100%').padding(16).margin({ top: 12 })
              .alignItems(HorizontalAlign.Start)
              .backgroundColor($r('app.color.card_bg'))
              .borderRadius(16)
            }

            // ── WebDAV 云备份卡 ──
            Column() {
              Text('WebDAV 云备份').fontSize(16).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text1'))
              if (this.vm.wdLastError.length > 0) {
                Text(this.vm.wdLastError).fontSize(12).fontColor($r('app.color.danger'))
                  .margin({ top: 4 })
              }
              TextInput({ text: this.vm.wdBaseUrl, placeholder: 'https://dav.example.com/dav' })
                .height(40).margin({ top: 8 })
                .onChange((value: string): void => { this.vm.wdBaseUrl = value; })
              Row({ space: 8 }) {
                TextInput({ text: this.vm.wdUsername, placeholder: '账号' })
                  .height(40).layoutWeight(1)
                  .onChange((value: string): void => { this.vm.wdUsername = value; })
                TextInput({ text: this.vm.wdPassword, placeholder: '密码' })
                  .type(this.wdPasswordVisible ? InputType.Normal : InputType.Password)
                  .height(40).layoutWeight(1)
                  .onChange((value: string): void => { this.vm.wdPassword = value; })
                // 密码可见切换：坚果云等会生成一长串应用密码，看不见根本没法核对
                Text(this.wdPasswordVisible ? '隐藏' : '显示')
                  .fontSize(12)
                  .fontColor($r('app.color.brand'))
                  .height(40)
                  .padding({ left: 10, right: 10 })
                  .textAlign(TextAlign.Center)
                  .onClick((): void => { this.wdPasswordVisible = !this.wdPasswordVisible; })
              }.width('100%').margin({ top: 8 })
              TextInput({ text: this.vm.wdRemoteDir, placeholder: '远端目录（默认 backup）' })
                .height(40).margin({ top: 8 })
                .onChange((value: string): void => { this.vm.wdRemoteDir = value; })
              TextInput({ text: this.vm.wdDeviceName, placeholder: '设备名（可选，多设备同目录时区分）' })
                .height(40).margin({ top: 8 })
                .onChange((value: string): void => { this.vm.wdDeviceName = value; })

              Row({ space: 8 }) {
                Button('测试连接', { type: ButtonType.Normal })
                  .height(40).layoutWeight(1).borderRadius(20)
                  .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .backgroundColor($r('app.color.fill'))
                  .fontColor($r('app.color.text1'))
                  .enabled(!this.vm.busy)
                  .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                  .onClick((): void => {
                    this.vm.webDavCheck();
                    ToastHelper.short(this.vm.wdCheckMessage.length > 0
                      ? this.vm.wdCheckMessage : '连接中…');
                  })
                Button('上传备份', { type: ButtonType.Normal })
                  .height(40).layoutWeight(1).borderRadius(20)
                  .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .backgroundColor($r('app.color.brand'))
                  .fontColor($r('app.color.scrim'))
                  .enabled(!this.vm.busy)
                  .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                  .onClick((): void => {
                    this.vm.webDavBackup(Date.now());
                    ToastHelper.short(this.vm.toastText.length > 0
                      ? this.vm.toastText : '上传中…');
                  })
              }
              .width('100%').margin({ top: 10 })

              if (this.vm.wdCheckMessage.length > 0) {
                Text(this.vm.wdCheckMessage).fontSize(12)
                  .fontColor(this.vm.wdChecked ? $r('app.color.success') : $r('app.color.warn'))
                  .margin({ top: 6 })
              }

              if (this.vm.wdBackups.length > 0) {
                Text('远端备份（点击拉取预览，确认后在上面的恢复卡里执行）')
                  .fontSize(12).fontColor($r('app.color.text3')).margin({ top: 8 })
                ForEach(this.vm.wdBackups, (entry: WebDavEntry) => {
                  Row() {
                    Text(entry.name).fontSize(14).fontColor($r('app.color.text1'))
                      .layoutWeight(1).maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(formatBackupTime(entry.lastModified)).fontSize(12)
                      .fontColor($r('app.color.text3'))
                  }
                  .width('100%').padding({ top: 8, bottom: 8 })
                  .onClick((): void => {
                    this.vm.webDavPullPreview(entry.name);
                    ToastHelper.short(this.vm.previewOk ? '已拉取预览' : '拉取中…');
                  })
                }, (entry: WebDavEntry): string => entry.name)
              }
            }
            .width('100%').padding(16).margin({ top: 12 })
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(16)

            // ── 说明 ──
            Text('分组恢复一期不落库（无分组表 DAO），数量会在预览与结果中如实标注。WebDAV 凭据只保存在本进程内，重启需重新填写。')
              .fontSize(12).fontColor($r('app.color.text3'))
              .width('100%').margin({ top: 16 }).lineHeight(18)
          }
          .width('100%').padding({ left: 16, right: 16, bottom: 24 })
        }
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
      }
      .width('100%').height('100%')
      .backgroundColor($r('app.color.page_bg'))

      // ── 恢复二次确认（遮罩层） ──
      if (this.showRestoreConfirm) {
        this.confirmRestoreOverlay();
      }
    }
    .width('100%').height('100%')
  }

  /** 恢复确认弹窗（页面内 Stack 遮罩） */
  @Builder
  confirmRestoreOverlay() {
    Column() {
      Column() {
        Text('确认恢复').fontSize(18).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text1')).margin({ bottom: 8 })
        Text(`${this.vm.previewDescribe}\n书源冲突策略：${this.vm.sourceMergeModeLabel()}。`
          + '同名书源/书籍将被覆盖，此操作不可撤销。')
          .fontSize(14).fontColor($r('app.color.text2'))
          .margin({ bottom: 16 }).lineHeight(20)
        Row() {
          Text('取消')
            .fontSize(16).fontColor($r('app.color.brand'))
            .height(MD3_TOUCH_TARGET_MIN).layoutWeight(1)
            .textAlign(TextAlign.Center)
            .backgroundColor($r('app.color.fill'))
            .borderRadius(MD3_TOUCH_TARGET_MIN / 2)
            .onClick((): void => { this.showRestoreConfirm = false; })
          Text('恢复')
            .fontSize(16).fontColor($r('app.color.scrim'))
            .height(MD3_TOUCH_TARGET_MIN).layoutWeight(1)
            .textAlign(TextAlign.Center)
            .backgroundColor($r('app.color.warn'))
            .borderRadius(MD3_TOUCH_TARGET_MIN / 2)
            .margin({ left: 12 })
            .onClick((): void => { this.doRestore(); })
        }.width('100%')
      }
      .width('82%').padding(24)
      .backgroundColor($r('app.color.card_bg'))
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%').height('100%')
    .backgroundColor($r('app.color.scrim'))
    .justifyContent(FlexAlign.Center)
    .onClick((): void => { this.showRestoreConfirm = false; })
    }
    }
