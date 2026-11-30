/**
 * 翻译设置读取（对应设置页翻译分组的 6 项）。
 *
 * 把分散在 ReaderPage 里的「翻译服务/行为」设置读取集中到一处：
 *   · endpoint / apiKey —— 自定义翻译接口（当前内置引擎用有道免费端点，
 *     endpoint 非空时作为引擎基址透传；apiKey 仅保存在本机，供未来需鉴权的引擎使用）；
 *   · targetLang —— 默认目标语言码，打开翻译面板时作为初始值；
 *   · autoTranslate —— 打开外文书籍时自动翻译；
 *   · keepOriginal —— 译文面板下方同时显示原文（正文原文始终显示，这里控制译文面板）；
 *   · mergeParagraph —— 段落合并后整段翻译，效果更自然（TranslBatcher 切块更大）。
 *
 * 全部通过 SettingsBridge 同步读取，设置页改值后下一章立即生效。
 */
import { SettingsBridge, KEY_TRANSLATE_ENDPOINT, KEY_TRANSLATE_API_KEY, KEY_TRANSLATE_TARGET_LANG,
  KEY_TRANSLATE_AUTO, KEY_TRANSLATE_KEEP_ORIGINAL, KEY_TRANSLATE_MERGE_PARAGRAPH } from '../utils/SettingsBridge';

export class TranslationSettings {
  /** 自定义接口地址；空串表示用内置引擎默认端点 */
  static endpoint(): string {
    return SettingsBridge.text(KEY_TRANSLATE_ENDPOINT, '').trim();
  }

  /** 接口密钥（仅本机保存） */
  static apiKey(): string {
    return SettingsBridge.text(KEY_TRANSLATE_API_KEY, '').trim();
  }

  /** 目标语言码（zh/en/ja…）；空串表示自动按正文语种挑选 */
  static targetLang(): string {
    return SettingsBridge.text(KEY_TRANSLATE_TARGET_LANG, 'zh').trim();
  }

  static autoTranslate(): boolean {
    return SettingsBridge.bool(KEY_TRANSLATE_AUTO, false);
  }

  static keepOriginal(): boolean {
    return SettingsBridge.bool(KEY_TRANSLATE_KEEP_ORIGINAL, true);
  }

  static mergeParagraph(): boolean {
    return SettingsBridge.bool(KEY_TRANSLATE_MERGE_PARAGRAPH, true);
  }
}
