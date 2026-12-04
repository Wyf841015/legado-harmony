/**
 * 缓存管理页 —— 章节缓存的总览 / 清理 / 保护名单。
 *
 * 迁移自 legado: ui/book/manage/BookManageActivity.kt（缓存部分）+ help/cache/CacheManager.kt
 * （GPL-3.0）。所有换算/钳制/名单逻辑在 viewmodel/CacheManageViewModel.ets（可被
 * .compiler 真检查 + Node 转译断言）；本文件只做绑定与转发（docs/UI-layer-verification-limits.md）。
 *
 * 结构：
 *   概览卡（总量 / 书数 / 章节数 / 配额进度条）
 *   清理卡（按天数清理 / 配额清理 / 全部清理[二次确认]）
 *   书列表（名称 / 大小 / 章节数 / 保护开关 / 单本清理）
 *
 * 危险操作约定：全部清理必须二次确认（AppDialog destructive）；单本清理受 VM 保护名单兜底。
 */

import { HIcon } from '../ui/HarmonyIcon';
import {
  OrphanCacheRow, OrphanScanResult, classifyCacheEntries, selectedUrls,
  toggleRow, toggleAllRows, confirmText, deleteSummary, formatBytes
} from '../core/CacheMaintenance';
import { ChapterCache } from '../service/ChapterCache';
import { BookDao } from '../data/dao/BookDao';
import { DbProvider } from '../data/db/DbProvider';
import { CacheManageViewModel, CacheBookRow, DefaultCacheStore,
  MemoryCacheSettingsStore } from '../viewmodel/CacheManageViewModel';
import { ToastHelper } from '../ui/ToastHelper';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { MD3_RADIUS_LARGE, MD3_TOUCH_TARGET_MIN } from '../theme/ThemeTokens';
import { router } from '@kit.ArkUI';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_SUBTITLE_L,
  HMOS_MARGIN_SIDE, HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD, HMOS_TITLE_BAR_HEIGHT,
  HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';


@Entry
@Component
struct CacheManagePage {
  @State private vm: CacheManageViewModel =
    new CacheManageViewModel(new DefaultCacheStore(), new MemoryCacheSettingsStore());

  @State private ageInput: string = '30';
  @State private quotaInput: string = '0';
  @State private searchInput: string = '';
  /** 全部清理二次确认（Stack 遮罩自绘，见 BookshelfPage 同款模式） */
  @State private showClearAllConfirm: boolean = false;
  /** 孤立缓存维护：扫描结果与忙碌态 */
  @State private orphanScan: OrphanScanResult | null = null;
  @State private orphanScanning: boolean = false;
  @State private orphanDeleting: boolean = false;
  @State private orphanTip: string = '';


  /* ═══════════ 孤立缓存维护（上游 CacheMaintenanceScreen）═══════════ */

  /**
   * 扫描孤立缓存：磁盘上的章节缓存 vs 书架里的书。
   *
   * 删书不会自动删缓存，长期下来缓存目录里会留一堆「某书_ab12cd34」的目录，
   * 而按书列表只显示书架里还在的书 —— 这些孤儿原来永远清不掉。
   */
  private async scanOrphans(): Promise<void> {
    if (this.orphanScanning) {
      return;
    }
    this.orphanScanning = true;
    this.orphanTip = '正在扫描磁盘缓存…';
    try {
      const entries = await ChapterCache.bookEntries();
      const store = await DbProvider.awaitStore();
      const shelf = await new BookDao(store).getAll();
      const urls: string[] = [];
      for (let i = 0; i < shelf.length; i++) {
        if (shelf[i].bookUrl.length > 0) {
          urls.push(shelf[i].bookUrl);
        }
      }
      const result: OrphanScanResult = classifyCacheEntries(entries, urls);
      this.orphanScan = result;
      this.orphanTip = result.summary();
    } catch (raw) {
      const err = raw as Error;
      this.orphanTip = `扫描失败：${err.message}`;
    } finally {
      this.orphanScanning = false;
    }
  }

  /** 删除前二次确认（删文件，必须让用户看清删多少） */
  private confirmDeleteOrphans(): void {
    const scan = this.orphanScan;
    if (scan === null) {
      return;
    }
    AlertDialog.show({
      title: '清理孤立缓存',
      message: confirmText(scan.orphans),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: {
        value: '清理',
        fontColor: Color.Red,
        action: (): void => {
          this.deleteSelectedOrphans();
        }
      }
    });
  }

  /** 删除勾选的孤立缓存 */
  private async deleteSelectedOrphans(): Promise<void> {
    const scan = this.orphanScan;
    if (scan === null || this.orphanDeleting) {
      return;
    }
    const urls: string[] = selectedUrls(scan.orphans);
    if (urls.length === 0) {
      this.orphanTip = '还没有勾选任何书';
      return;
    }
    this.orphanDeleting = true;
    let done: number = 0;
    let bytes: number = 0;
    let failed: number = 0;
    try {
      for (let i = 0; i < scan.orphans.length; i++) {
        const row: OrphanCacheRow = scan.orphans[i];
        if (!row.selected || row.bookUrl.length === 0) {
          continue;
        }
        try {
          const ok: boolean = await ChapterCache.removeBook(row.bookUrl);
          if (ok) {
            done += 1;
            bytes += row.bytes;
          } else {
            failed += 1;
          }
        } catch (raw) {
          failed += 1;
        }
      }
      this.orphanTip = deleteSummary(done, bytes, failed);
    } finally {
      this.orphanDeleting = false;
      // 重新扫描：删完的要从列表里消失
      this.orphanScan = null;
      await this.scanOrphans();
    }
  }

  aboutToAppear(): void {
    this.ageInput = String(this.vm.ageDays);
    this.quotaInput = String(this.vm.quotaMb);
    this.vm.refresh();
  }

  private doClearAll(): void {
    this.showClearAllConfirm = false;
    this.vm.clearAll();
    ToastHelper.short(this.vm.toastText.length > 0 ? this.vm.toastText : '清理完成');
  }

  private doClearByAge(): void {
    this.vm.ageDays = Number(this.ageInput) || this.vm.ageDays;
    this.vm.setAgeDays(this.vm.ageDays);
    this.vm.clearByAge();
    ToastHelper.short(this.vm.toastText.length > 0 ? this.vm.toastText : '清理完成');
  }

  /**
   * 自动维护：按当前「天数 + 配额」一次清完（服务层 autoTrim）。
   * 不动用户已经设好的参数，只是个「按我的设置维护一下」的快捷入口。
   */
  private doAutoTrim(): void {
    this.vm.autoTrim().then((): void => {
      ToastHelper.short(this.vm.toastText.length > 0 ? this.vm.toastText : '自动清理完成');
      if (this.vm.errorText.length > 0) {
        ToastHelper.short(this.vm.errorText);
      }
    }).catch((raw: ESObject): void => {
      ToastHelper.short('自动清理失败：' + `${raw}`);
    });
  }

  private doEnforceQuota(): void {
    this.vm.quotaMb = Number(this.quotaInput) || this.vm.quotaMb;
    this.vm.setQuotaMb(this.vm.quotaMb);
    this.vm.enforceQuota();
    ToastHelper.short(this.vm.toastText.length > 0 ? this.vm.toastText : '清理完成');
  }

  private doClearBook(row: CacheBookRow): void {
    this.vm.clearBook(row.bookUrl);
    ToastHelper.short(this.vm.toastText.length > 0 ? this.vm.toastText : '清理完成');
  }

  private doToggleProtect(row: CacheBookRow): void {
    this.vm.toggleProtect(row.bookUrl);
    ToastHelper.short(this.vm.isProtected(row.bookUrl) ? '已加入保护名单' : '已取消保护');
  }

  private doApplyAge(text: string): void {
    this.ageInput = text;
    const n: number = Number(text);
    if (Number.isFinite(n) && text.length > 0) {
      this.vm.setAgeDays(n);
    }
  }

  private doApplyQuota(text: string): void {
    this.quotaInput = text;
    const n: number = Number(text);
    if (Number.isFinite(n) && text.length > 0) {
      this.vm.setQuotaMb(n);
    }
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  /**
   * 返回键：逐层关闭自绘弹窗，都关完了才交还系统。
   *
   * 自绘 Overlay 不进系统弹窗栈，不拦截的话按返回会直接退出当前页，
   * 用户看着像「取消了」，其实页面已经退了 —— 这是 33 个有弹窗的页面共同的坑。
   */
  onBackPress(): boolean {
    if (this.showClearAllConfirm) {
      this.showClearAllConfirm = false;
      return true;
    }
    return false;
  }

  build() {
    Stack() {
      Column() {
      // ── 标题栏 ──
      Row() {
        // 返回：规范「非一级页面必须有明确返回」；热区 44vp（视觉字形更小）
        Row() {
          HIcon({ name: 'back', iconSize: 24, color: $r('app.color.font_primary') })
        }
        .width(MD3_TOUCH_TARGET_MIN).height(MD3_TOUCH_TARGET_MIN)
        .justifyContent(FlexAlign.Center)
        .accessibilityDescription('返回上一页')
        .onClick((): void => { router.back(); })

        Text('缓存管理').fontSize(20).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.font_primary'))
        Blank()
        Text(this.vm.busy ? '处理中…' : `${this.vm.bookCount} 本 · ${this.vm.sizeText}`)
          .fontSize(HMOS_FONT_BODY_M).fontColor($r('app.color.font_tertiary'))
      }
      .width('100%').height(HMOS_TITLE_BAR_HEIGHT).padding({ left: 8, right: HMOS_MARGIN_SIDE })
      // 沉浸光感（HarmonyOS 7）：顶部悬浮组件 ULTRA_THIN；不支持的设备自动回落到 backgroundColor
      .backgroundColor($r('app.color.comp_background_primary'))
      .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))

      if (this.vm.errorText.length > 0) {
        Text(this.vm.errorText).fontSize(HMOS_FONT_BODY_M).fontColor($r('app.color.danger'))
          .width('100%').padding({ left: 16, right: 16, bottom: 8 })
      }

      Scroll() {
        Column() {
          // ── 概览卡 ──
          Column() {
            Row() {
              Text('总占用').fontSize(HMOS_FONT_BODY_M).fontColor($r('app.color.text2'))
              Blank()
              Text(this.vm.sizeText).fontSize(HMOS_FONT_BODY_L).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text1'))
            }.width('100%')
            Row() {
              Text(`书籍 ${this.vm.bookCount} · 章节 ${this.vm.chapterCount}`)
                .fontSize(HMOS_FONT_BODY_M).fontColor($r('app.color.text3'))
              Blank()
              Text(`配额 ${this.vm.quotaText}`).fontSize(HMOS_FONT_BODY_M).fontColor($r('app.color.text3'))
            }.width('100%').margin({ top: 6 })
            Progress({ value: this.vm.usagePercent, total: 100, type: ProgressType.Linear })
              .width('100%').margin({ top: 10 })
              .color($r('app.color.brand'))
              .backgroundColor($r('app.color.fill'))
          }
          .width('100%').padding(16)
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(HMOS_RADIUS_CARD)

          // ── 孤立缓存维护卡（删书不会删缓存，这些只能在这里清）──
          Column() {
            Row() {
              Text('孤立缓存').fontSize(HMOS_FONT_BODY_L).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text1'))
              Blank()
              Button(this.orphanScanning ? '扫描中…' : '扫描')
                .height(36)
                .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .enabled(!this.orphanScanning && !this.orphanDeleting)
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .onClick((): void => {
                  this.scanOrphans();
                })
            }
            .width('100%')

            Text(this.orphanTip.length > 0
              ? this.orphanTip
              : '已从书架删除的书，其章节缓存不会自动清理，长期占用空间')
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor($r('app.color.text3'))
              .width('100%')
              .margin({ top: 6 })

            if (this.orphanScan !== null && this.orphanScan.hasOrphans()) {
              Row() {
                Text(`共 ${this.orphanScan.orphans.length} 本 · ${formatBytes(this.orphanScan.orphanBytes())}`)
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor($r('app.color.text2'))
                Blank()
                Text(selectedUrls(this.orphanScan.orphans).length === this.orphanScan.orphans.length
                  ? '取消全选' : '全选')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor($r('app.color.brand'))
                  .height(32)
                  .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .padding({ left: 8, right: 8 })
                  .onClick((): void => {
                    const scan = this.orphanScan;
                    if (scan === null) {
                      return;
                    }
                    const allSelected: boolean =
                      selectedUrls(scan.orphans).length === scan.orphans.length;
                    // 必须换成新对象：原地改字段 @State 不重渲染（见 core/CacheMaintenance 注释）
                    this.orphanScan = toggleAllRows(scan, !allSelected);
                  })
              }
              .width('100%')
              .margin({ top: 8 })

              ForEach(this.orphanScan.orphans, (row: OrphanCacheRow, index: number) => {
                Row() {
                  Checkbox()
                    .select(row.selected)
                    .onChange((checked: boolean): void => {
                      const scan = this.orphanScan;
                      if (scan === null) {
                        return;
                      }
                      this.orphanScan = toggleRow(scan, index, checked);
                    })
                  Column() {
                    Text(row.displayName())
                      .fontSize(HMOS_FONT_BODY_M)
                      .fontColor($r('app.color.text1'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(`${row.chapterCount} 章 · ${formatBytes(row.bytes)}`)
                      .fontSize(HMOS_FONT_BODY_S)
                      .fontColor($r('app.color.text3'))
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  .margin({ left: 6 })
                }
                .width('100%')
                .padding({ top: 6, bottom: 6 })
              }, (row: OrphanCacheRow, index: number) => `orphan-${index}-${row.dirName}`)

              Button(this.orphanDeleting ? '清理中…' : '清理所选')
                .height(38)
                .responseRegion({ x: 0, y: -3, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .width('100%')
                .enabled(!this.orphanDeleting)
                .margin({ top: 8 })
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .onClick((): void => {
                  if (selectedUrls(this.orphanScan === null ? [] : this.orphanScan.orphans).length === 0) {
                    this.orphanTip = '还没有勾选任何书';
                    return;
                  }
                  this.confirmDeleteOrphans();
                })
            }

            // meta 缺失的目录：bookUrl 判断不出来，不擅自删
            if (this.orphanScan !== null && this.orphanScan.unknown.length > 0) {
              Text(`${this.orphanScan.unknown.length} 个缓存目录缺少元数据，无法判断属于哪本书，已跳过（不自动删除）`)
                .fontSize(HMOS_FONT_BODY_S)
                .fontColor($r('app.color.text3'))
                .width('100%')
                .margin({ top: 8 })
            }
          }
          .width('100%').padding(16)
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(HMOS_RADIUS_CARD)
          .margin({ top: 12 })

          // ── 清理设置卡 ──
          Column() {
            Text('按时间清理').fontSize(HMOS_FONT_BODY_L).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text1'))
            Row() {
              TextInput({ text: this.ageInput, placeholder: '30' })
                .type(InputType.Number).width(120).height(40)
                .onChange((value: string): void => { this.doApplyAge(value); })
              Text('天前的章节缓存').fontSize(HMOS_FONT_BODY_M).fontColor($r('app.color.text2'))
                .margin({ left: 8 })
              Blank()
              Button('清理').height(40)
              .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .backgroundColor($r('app.color.brand'))
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .onClick((): void => { this.doClearByAge(); })
            }.width('100%').margin({ top: 8 })

            Divider().margin({ top: 12, bottom: 12 }).color($r('app.color.border'))

            Text('配额上限（0 = 不限制）').fontSize(HMOS_FONT_BODY_L).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text1'))
            Row() {
              TextInput({ text: this.quotaInput, placeholder: '0' })
                .type(InputType.Number).width(120).height(40)
                .onChange((value: string): void => { this.doApplyQuota(value); })
              Text('MB').fontSize(HMOS_FONT_BODY_M).fontColor($r('app.color.text2')).margin({ left: 8 })
              Blank()
              Button('执行').height(40)
              .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .backgroundColor($r('app.color.brand'))
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .onClick((): void => { this.doEnforceQuota(); })
            }.width('100%').margin({ top: 8 })

            Divider().margin({ top: 12, bottom: 12 }).color($r('app.color.border'))

            Row() {
              Text(`保护名单 ${this.vm.protectedUrls.length} 本`)
                .fontSize(HMOS_FONT_BODY_M).fontColor($r('app.color.text2'))
              Blank()
              Button('自动清理', { type: ButtonType.Normal })
                .height(40).borderRadius(HMOS_RADIUS_BUTTON)
                .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .backgroundColor($r('app.color.brand_bg'))
                .fontColor($r('app.color.brand'))
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .margin({ right: 10 })
                .onClick((): void => { this.doAutoTrim(); })
              Button('全部清理', { type: ButtonType.Normal })
                .height(40).borderRadius(HMOS_RADIUS_BUTTON)
                .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .backgroundColor($r('app.color.warn_bg'))
                .fontColor($r('app.color.warn'))
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .onClick((): void => { this.systemConfirmDialog(); })
            }.width('100%')
          }
          .width('100%').padding(16).margin({ top: 12 })
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(HMOS_RADIUS_CARD)

          // ── 搜索 + 筛选 ──
          Row() {
            TextInput({ text: this.searchInput, placeholder: '搜索书名' })
              .height(40).layoutWeight(1)
              .onChange((value: string): void => {
                this.searchInput = value;
                this.vm.setSearchText(value);
              })
            Text('仅未保护').fontSize(HMOS_FONT_BODY_M).fontColor($r('app.color.text2'))
              .margin({ left: 12 })
            Toggle({ type: ToggleType.Switch, isOn: this.vm.onlyUnprotected })
              .onChange((isOn: boolean): void => { this.vm.setOnlyUnprotected(isOn); })
          }
          .width('100%').margin({ top: 12 })

          // ── 书列表 ──
          if (this.vm.rows.length === 0) {
            Text('暂无缓存').fontSize(HMOS_FONT_BODY_M).fontColor($r('app.color.text3'))
              .width('100%').textAlign(TextAlign.Center).margin({ top: 32 })
          } else {
            ForEach(this.vm.rows, (row: CacheBookRow) => {
              Row() {
                Column() {
                  Text(row.bookName).fontSize(HMOS_FONT_BODY_L).fontColor($r('app.color.text1'))
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(`${row.sizeText} · ${row.chapterCount} 章`)
                    .fontSize(HMOS_FONT_BODY_S).fontColor($r('app.color.text3')).margin({ top: 4 })
                }.alignItems(HorizontalAlign.Start).layoutWeight(1)

                Button(row.protected ? '取消保护' : '保护')
                  .height(36).fontSize(HMOS_FONT_BODY_M)
                  .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .backgroundColor($r('app.color.fill'))
                  .fontColor(row.protected ? $r('app.color.warn') : $r('app.color.text2'))
                  .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                  .onClick((): void => { this.doToggleProtect(row); })

                Button('清理')
                  .height(36).fontSize(HMOS_FONT_BODY_M).margin({ left: 8 })
                  .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .backgroundColor($r('app.color.danger'))
                  .opacity(row.protected ? 0.4 : 1)
                  .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                  .onClick((): void => { this.doClearBook(row); })
              }
              .width('100%').padding(12)
              .margin({ top: 8 })
              .backgroundColor($r('app.color.card_bg'))
              .borderRadius(HMOS_RADIUS_CARD)
            }, (row: CacheBookRow): string => row.bookUrl)
          }
        }
        .width('100%').padding({ left: 16, right: 16, bottom: 24 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      }
      .width('100%').height('100%')
      .backgroundColor($r('app.color.page_bg'))
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })

      // ── 全部清理二次确认（遮罩层） ──
      if (this.showClearAllConfirm) {
        this.confirmClearAllOverlay();
      }
    }
    .width('100%').height('100%')
  }

  /** 确认弹窗（页面内 Stack 遮罩；真机接 SDK 后可换 AppDialog） */
  /** 二次确认：系统 AlertDialog（替代页面自绘遮罩） */
  private systemConfirmDialog(): void {
    AlertDialog.show({
      title: '清理全部缓存',
      message: `将删除 ${this.vm.rows.length} 本书未受保护的章节缓存，正文需重新联网获取。`,
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '清理',
        fontColor: Color.Red,
        action: () => { this.doClearAll(); }
      }
    });
  }


  @Builder
  confirmClearAllOverlay() {
    Column() {
      Column() {
        Text('清理全部缓存').fontSize(HMOS_FONT_SUBTITLE_L).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text1')).margin({ bottom: 8 })
        Text(`将删除 ${this.vm.rows.length} 本书未受保护的章节缓存，正文需重新联网获取。`)
          .fontSize(HMOS_FONT_BODY_M).fontColor($r('app.color.text2')).margin({ bottom: 16 })
        Row() {
          Text('取消')
            .fontSize(HMOS_FONT_BODY_L).fontColor($r('app.color.brand'))
            .height(MD3_TOUCH_TARGET_MIN).layoutWeight(1)
            .textAlign(TextAlign.Center)
            .backgroundColor($r('app.color.fill'))
            .borderRadius(MD3_TOUCH_TARGET_MIN / 2)
            .onClick((): void => { this.showClearAllConfirm = false; })
          Text('清理')
            .fontSize(HMOS_FONT_BODY_L).fontColor($r('app.color.danger'))
            .height(MD3_TOUCH_TARGET_MIN).layoutWeight(1)
            .textAlign(TextAlign.Center)
            .backgroundColor($r('app.color.warn_bg'))
            .borderRadius(MD3_TOUCH_TARGET_MIN / 2)
            .margin({ left: 12 })
            .onClick((): void => { this.doClearAll(); })
        }.width('100%')
      }
      .width('82%').padding(24)
      .backgroundColor($r('app.color.card_bg'))
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%').height('100%')
    .backgroundColor($r('app.color.scrim'))
    .justifyContent(FlexAlign.Center)
    .onClick((): void => { this.showClearAllConfirm = false; })
  }
}
