/**
 * 赞助浮层改造 + 反馈入口测试（2026-12-08）。
 *
 * 需求：「学习 tvbox-harmony 项目，修改赞助作者按钮弹窗，并增加反馈按钮」。
 *
 * 从 tvbox-harmony（entry/src/main/ets/pages/SettingsPage.ets 的 SponsorPanel）学到的三点：
 *   ① 渠道用**分段 Tab 就地切换**，不要「二选一 → 换一个渠道」两步向导
 *   ② 二维码必须放在**恒白底**容器里（扫码器依赖白底黑码，深色主题下会掉识别率）
 *   ③ 赞助区旁边就该有**反馈渠道**，且点一行直接复制，不让用户自己找地址
 *
 * 本工程的差异（写进测试防止以后被改回去）：
 *   · 渠道不用 QQ 群 / 邮箱 —— 没有对外公开的群号和邮箱，硬编码假地址等于把用户
 *     引到无人应答的地方；换成真实可用的三条：GitHub Issues / 环境信息 / 导出日志
 *   · 环境信息实时读（bundleManager + deviceInfo），不硬编码版本号
 */
const fs = require('node:fs');
const path = require('node:path');

const E = path.join(__dirname, '../entry/src/main/ets');
const my = fs.readFileSync(path.join(E, 'pages/MyPage.ets'), 'utf8');
const fb = fs.readFileSync(path.join(E, 'ui/FeedbackDialog.ets'), 'utf8');
const main = fs.readFileSync(path.join(E, 'pages/MainTabsPage.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name); }
}

console.log('== 1. 赞助浮层：分段 Tab 就地切换 ==');
ok('新增 sponsorTab 分段按钮（@Builder，按 channel 字符串判选中）',
  /sponsorTab\(label: string, channel: string\)/.test(my));
ok('两个渠道并排渲染', /this\.sponsorTab\('支付宝', 'alipay'\)[\s\S]{0,120}?this\.sponsorTab\('微信', 'wechat'\)/.test(my));
ok('旧版「二选一」分支已删除（sponsorQr.length === 0 不再决定 UI）',
  !/if \(this\.sponsorQr\.length === 0\)/.test(my));
ok('旧版「换一个渠道」按钮已删除', !/Text\('换一个渠道'\)/.test(my));
ok('打开时默认支付宝（进窗即可扫码，不用先点一下）',
  /this\.sponsorQr = channel\.length > 0 \? channel : 'alipay'/.test(my));
ok('切渠道直接改 sponsorQr（不重开浮层）', /this\.sponsorQr = channel;/.test(my));

console.log('== 2. 二维码恒白底（扫码器依赖白底黑码） ==');
ok('二维码外层容器背景为 SemanticColors.qrBackgroundHex()（恒白）',
  /\.backgroundColor\(SemanticColors\.qrBackgroundHex\(\)\)/.test(my));
ok('容器有内边距 + 圆角（码不贴边）',
  /\.padding\(10\)[\s\S]{0,80}?\.backgroundColor\(SemanticColors\.qrBackgroundHex\(\)\)[\s\S]{0,80}?\.borderRadius\(HMOS_RADIUS_CARD\)/.test(my));
ok('提示写清可长按保存', /扫一扫 · 长按图片可保存/.test(my));

console.log('== 3. 反馈入口（我的 → 反馈与建议） ==');
ok('菜单项存在且带说明', /this\.mk\('反馈与建议', '问题反馈 • 环境信息 • 导出日志', 'info', ROUTE_FEEDBACK/.test(my));
ok('伪路由 ROUTE_FEEDBACK 已定义', /const ROUTE_FEEDBACK: string = 'FEEDBACK';/.test(my));
ok('点击分派打开反馈浮层（不是 notPorted 提示）',
  /it\.route === ROUTE_FEEDBACK\) \{\s*\n\s*this\.openFeedback\(\);/.test(my));
ok('反馈浮层渲染在 Stack 最外层',
  /if \(this\.feedbackVisible\) \{\s*\n\s*FeedbackDialog\(\{/.test(my));
ok('赞助项与反馈项相邻（都在「其它」分区末尾）',
  /'赞助作者'[\s\S]{0,200}?'反馈与建议'/.test(my));

console.log('== 3b. 返回键：@Component 拿不到 onBackPress，改由 MainTabsPage 代转 ==');
ok('本页把「有浮层开着」写进 dcb:backGuard',
  /@StorageLink\('dcb:backGuard'\) private backGuard: number = 0;/.test(my)
  && /this\.backGuard = open \? 1 : 0;/.test(my));
ok('本页监听 dcb:backRequest 并关最上层浮层',
  /@StorageLink\('dcb:backRequest'\) @Watch\('onBackRequest'\)/.test(my)
  && /private onBackRequest\(\): void \{/.test(my));
ok('三个浮层都纳入守卫（退出确认 / 赞助 / 反馈）',
  /const open: boolean = this\.showExitConfirm \|\| this\.sponsorVisible \|\| this\.feedbackVisible;/.test(my));
ok('MainTabsPage 看到 guard=1 就吃掉返回键并自增请求',
  /BACK_GUARD_KEY\) === 1\)[\s\S]{0,240}?BACK_REQUEST_KEY, \(cur === undefined \? 0 : cur\) \+ 1\)[\s\S]{0,80}?return true;/
    .test(main));

console.log('== 4. 反馈浮层的五条渠道都接真实能力 ==');
ok('QQ 群号与 tvbox 项目一致（同一作者，同一联系方式）',
  /export const QQ_GROUP: string = '745565752';/.test(fb));
ok('邮箱与 tvbox 项目一致', /export const MAIL: string = 'wyf1015@qq\.com';/.test(fb));
ok('QQ / 邮箱两行都在渠道列表里（含复制动作）',
  /this\.channelRow\(CH_QQ, 'person', 'QQ 群'/.test(fb)
  && /this\.channelRow\(CH_MAIL, 'mail', '邮箱', MAIL/.test(fb));
ok('点 QQ / 邮箱复制对应值（不是复制别的）',
  /id === CH_QQ\) \{\s*\n\s*this\.copy\(QQ_GROUP/.test(fb)
  && /id === CH_MAIL\) \{\s*\n\s*this\.copy\(MAIL/.test(fb));
ok('GitHub Issues 地址是真实仓库',
  /export const ISSUES_URL: string = 'https:\/\/github\.com\/Wyf841015\/legado-harmony\/issues';/.test(fb));
ok('复制走系统剪贴板', /pasteboard\.getSystemPasteboard\(\)/.test(fb));
ok('环境信息实时读版本（不硬编码）',
  /bundleManager\.getBundleInfoForSelfSync\(/.test(fb) && /info\.versionName/.test(fb));
ok('环境信息含机型与系统版本', /deviceInfo\.productModel/.test(fb) && /deviceInfo\.osFullName/.test(fb));
ok('导出日志：flush + logDir + 四个滚动日志',
  /await flush\(\)/.test(fb) && /logDir\(\)/.test(fb)
  && /'app\.log', 'app\.1\.log', 'app\.2\.log', 'app\.3\.log'/.test(fb));
ok('日志文件头带上环境信息（省得用户手填）',
  /const head: string = `===== 环境信息 =====\\n\$\{this\.envText\}/.test(fb));
ok('用 DocumentViewPicker 让用户选保存位置', /new picker\.DocumentViewPicker\(getContext\(this\)\)/.test(fb));
ok('没有日志时明确提示先开详细日志', /还没有日志：请先在设置里打开「详细日志」/.test(fb));

console.log('== 5. 浮层基本规范 ==');
ok('遮罩点击可关闭（onClose 回调，组件不自持可见性）',
  /onClose: \(\) => void = \(\) => \{\s*\n\s*\};/.test(fb)
  && /\.onClick\(\(\): void => \{\s*\n\s*this\.onClose\(\);\s*\n\s*\}\)/.test(fb));
ok('主题色板用 @Prop（切换主题要跟着重建）', /@Prop colors: Md3ColorScheme = defaultColors\(\);/.test(fb));
ok('渠道行触控高度 ≥ 44vp', /minHeight: HMOS_TOUCH_TARGET_MIN \+ 8/.test(fb));
ok('不硬编码颜色（除二维码白底那条必需的特例）',
  !/#[0-9A-Fa-f]{6}/.test(fb) || (fb.match(/#[0-9A-Fa-f]{6}/g) || []).length === 0);

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
