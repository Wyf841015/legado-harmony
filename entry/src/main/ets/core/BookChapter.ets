/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/BookChapter.kt（6612 B）
 * 差异：
 *   · Kotlin data class + Parcelable → 普通 class（ArkTS 无 parcelize；跨页传参走 JSON）
 *   · Room @Entity("chapters") 复合主键 (url, bookUrl) → 注释标注「主键」；索引 bookUrl、
 *     唯一索引 (bookUrl, index)、外键 bookUrl → books.bookUrl ON DELETE CASCADE，
 *     relationalStore 建表时按这些约束手写 DDL（见 data/db）
 *   · String? → string 默认 ''（null ≡ ''）；Long? → number 默认 0。
 *     注意 start/end 在 Kotlin 里 null 表示「未定位」，这里 0 也当未定位用（EPUB 偏移从 0 起，
 *     故用 startFragmentId/endFragmentId 非空来细分，见 hasLocation()）
 *   · `by lazy variableMap` → 覆写 variableMap() 带惰性缓存，缓存随 variable 变化失效
 *   · RuleDataInterface 的 putVariable / putBigVariable / getBigVariable → 基类 + 章节级覆写
 *   · @Ignore 的 titleMD5 → 普通字段（不入库），ensureTitleMd5() 惰性算
 *   · ChineseUtils.t2s/s2t → 本文件内置繁简对照表（1513 对，覆盖章节标题与书名高频字）；
 *     完整 hanzi 表落地 utils/ChineseUtils 后可替换实现，签名不变
 *   · getDisplayTitle 的 ReplaceRule 依赖 → 用 ChapterReplaceRule 接口解耦（rule 层实现它即可），
 *     正则超时在 legado 是靠可中断线程实现的，同步执行无法中断，故失败一律停用该规则并把原因
 *     收进 ReplaceApplyResult，由调用方决定回写 DB / 提示
 *   · MD5Utils.md5Encode16 → 本文件内置 md5Hex / md5Encode16（无三方依赖，已与 node crypto 对拍）
 *   · AnalyzeUrl.paramPattern → findUrlParamSeparator()；NetworkUtils.getAbsoluteURL →
 *     resolveAbsoluteUrl()（纯字符串解析，不引 @ohos.url）
 */
import {
  RuleVariableEntity,
  BigVariableHub,
  parseVariableMap,
  serializeVariableMap
} from './BaseBook';

/** 章节标题里的换行清洗，对应 AppPattern.rnRegex */
export const CHAPTER_TITLE_RN_REGEX: RegExp = /\s*[\r\n]+\s*/g;

/** 繁简转换开关，对应 getDisplayTitle 的 chineseConverterType 入参（legado 里就是裸 int） */
export const CHINESE_CONVERT_NONE: number = 0;
export const CHINESE_CONVERT_T2S: number = 1;
export const CHINESE_CONVERT_S2T: number = 2;

/* ═══════════ 替换规则（ReplaceRule 的依赖倒置） ═══════════ */

/**
 * getDisplayTitle 只用到 ReplaceRule 的这五个成员。
 * rule 层的 ReplaceRule 实体实现本接口即可，避免 core → rule 的反向依赖。
 */
export interface ChapterReplaceRule {
  name: string;
  pattern: string;
  replacement: string;
  /** true=按正则替换，false=纯文本替换 */
  isRegex: boolean;
  /** 执行出错时会被置 false（对应 Kotlin 里 item.isEnabled = false + dao 更新） */
  isEnabled: boolean;
}

/** getDisplayTitle 的完整结果：标题 + 被停用的规则 + 出错信息 */
export class ReplaceApplyResult {
  title: string = '';
  /** 被自动停用的规则名 */
  disabledRules: string[] = [];
  /** 出错信息，形如「规则名: 原因」 */
  errors: string[] = [];

  constructor(title: string) {
    this.title = title;
  }
}

/* ═══════════ 繁简转换（ChineseUtils 的等价物） ═══════════ */

/**
 * 繁 → 简 对照表，两字符一组（奇=繁体，偶=简体），共 1513 对：常用字 + 常见异体字，
 * 覆盖章节标题/书名/书源文本。一次一字直查，不做词组消歧（「皇后/後來」这类歧义需要词组
 * 级词典，留给 utils/ChineseUtils 落地时替换本常量，对外签名不变）。
 */
const CHINESE_T2S_TABLE: string = '傳传統统學学習习書书網网頁页點点擊击開开關关讀读寫写這这麼么個个們们來来時时後后會会對对於于說说話话實实現现過过還还進进種种樣样發发動动員员隊队長长門门間间問问題题難难應应該该認认識识記记憶忆歸归師师導导場场級级劍剑戰战鬥斗爭争奪夺殺杀敵敌軍军國国際际線线絡络機机構构權权錢钱銀银鐵铁銅铜鋼钢車车馬马鳥鸟魚鱼龍龙鳳凤獸兽蟲虫華华麗丽豔艳顏颜體体質质變变邊边遠远運运達达遺遗遙遥選选遲迟鄉乡醫医藥药觀观覺觉視视聽听聲声響响語语詞词詩诗誰谁請请讓让許许論论談谈議议護护讚赞豐丰貴贵買买賣卖費费資资賽赛贏赢輸输趕赶趙赵週周陽阳陰阴隨随雙双雜杂雞鸡離离雲云電电靈灵靜静韓韩頂顶項项順顺須须頭头額额風风飛飞飯饭養养館馆驚惊髮发鬆松齊齐齡龄萬万與与專专業业東东絲丝兩两嚴严喪丧僅仅從从倉仓儀仪優优偉伟側侧偵侦傷伤價价億亿儘尽兒儿內内冊册凍冻準准幾几劃划創创別别劇剧勸劝辦办務务勞劳勢势勳勋區区協协單单盧卢衛卫廠厂廳厅曆历歷历壓压厭厌縣县參参叢丛佔占卻却厲厉敘叙葉叶號号嘆叹嗎吗啟启吳吴啞哑喚唤喬乔嘗尝噴喷壇坛壞坏壯壮備备複复復复夠够夢梦夾夹奮奋獎奖奧奥婦妇嬰婴孫孙寧宁寶宝審审憲宪寬宽賓宾寵宠將将尋寻屆届島岛峽峡崗岗幣币幫帮廣广莊庄慶庆廢废張张彈弹強强當当療疗盡尽監监盤盘碼码礎础禮礼禍祸禪禅稱称積积窮穷竊窃競竞筆笔節节範范築筑簡简籤签籃篮類类糧粮紀纪約约紅红純纯紙纸紛纷終终組组結结絕绝給给綠绿維维緣缘練练縮缩織织繼继續续罷罢羅罗翹翘職职聯联聰聪膽胆臉脸臨临舉举艱艰蒼苍蕩荡蘇苏蘭兰處处虛虚蝦虾蠻蛮補补裝装製制褲裤襲袭見见規规親亲觸触訂订計计訓训討讨訊讯託托註注評评試试詢询詳详誌志誤误誦诵課课調调諾诺謀谋謂谓講讲證证譯译譜谱豎竖貓猫賊贼趨趋踐践蹤踪軀躯轟轰辯辩農农迴回遊游遞递遜逊適适遼辽邁迈醜丑釋释鈴铃鉛铅銳锐錯错鍵键鐘钟鑄铸閲阅闊阔闖闯陣阵階阶隱隐雖虽霧雾靂雳頃顷預预領领頗颇顆颗頻频顫颤飄飘飢饥饑饥駐驻騎骑驅驱驕骄驗验驟骤鬍胡麥麦鹹咸黨党齋斋齒齿龜龟臺台隻只並并傑杰盜盗艦舰燈灯烏乌爾尔牆墙猶犹獨独獲获獄狱獻献環环產产畢毕異异疊叠瘋疯睜睁礦矿祕秘稅税穩稳穀谷竄窜筍笋篩筛糾纠納纳紋纹紐纽紗纱綁绑綱纲緒绪締缔緯纬緻致縫缝繩绳繫系繡绣繳缴罰罚罵骂義义聳耸肅肃脅胁脈脉腸肠腫肿腦脑膚肤膠胶艙舱藝艺蘊蕴蛻蜕蠟蜡蠶蚕衊蔑襖袄訴诉診诊詐诈誇夸誕诞誘诱誠诚賄贿賤贱賦赋賬账賭赌購购贖赎跡迹躍跃輛辆輝辉輩辈輪轮輯辑轄辖轉转連连鄰邻釀酿鋒锋錘锤鍊炼鍋锅鎮镇鐮镰閉闭閑闲闆板隸隶頌颂頒颁頓顿頸颈頹颓飆飙飼饲餅饼餓饿餘余饅馒饒饶駝驼騙骗髒脏鬢鬓鬧闹黴霉齣出鸞鸾喫吃測测汙污兇凶傭佣鬱郁燦灿爛烂犧牺鵰雕歎叹慾欲贈赠銜衔僑侨倆俩儈侩凜凛剎刹勁劲匯汇嗆呛嘯啸嘩哗嘮唠圍围圇囵塗涂墊垫墳坟墾垦妝妆嫵妩孃娘寢寝屜屉嶗崂巔巅幀帧弒弑徑径悽凄惱恼愜惬慄栗憫悯懇恳懲惩挾挟捨舍掃扫掛挂揀拣揹背搗捣搶抢摑掴摯挚撈捞撓挠撐撑撻挞擁拥撥拨撫抚擋挡擔担據据擄掳擱搁攏拢攔拦攙搀攣挛斂敛斷断昇升暉晖暢畅曖暧朧胧條条蔭荫樞枢橢椭橫横檔档檯台櫥橱欄栏欽钦殲歼毆殴氣气氫氢氬氩彙汇漢汉湯汤溝沟滅灭滄沧滷卤滾滚漲涨漬渍潑泼潔洁澀涩澆浇澗涧澱淀濁浊濃浓濕湿濱滨濺溅濾滤瀉泻瀟潇灘滩灤滦烴烃煥焕煩烦燒烧燙烫燭烛燼烬爐炉爺爷犖荦狹狭獅狮獷犷玀猡璣玑瑤瑶甌瓯甕瓮畝亩瘓痪瘡疮瘧疟癆痨癒愈癡痴癢痒癬癣皺皱盞盏矚瞩砲炮硯砚碩硕礙碍禦御穌稣窯窑窪洼竅窍筧笕箋笺箏筝籌筹籠笼籲吁粵粤糞粪糰团絀绌絞绞絨绒綏绥綢绸綴缀緞缎緬缅縈萦縛缚縝缜縷缕繃绷繚缭繞绕繹绎繪绘繽缤纏缠纓缨纖纤纔才罌罂羥羟膩腻膾脍芻刍苧苎茲兹荊荆萊莱萵莴葷荤蒔莳蓀荪蓮莲蔥葱蕁荨蕆蒇蕎荞蕒荬薈荟薊蓟薑姜薔蔷薦荐薩萨藍蓝藎荩藪薮藹蔼蘄蕲蘆芦虜虏蝕蚀螞蚂螢萤螻蝼蟄蛰蟬蝉蠍蝎蠔蚝蠱蛊衚胡衝冲裡里覓觅覘觇覬觊覲觐覷觑觴觞訁讠訃讣訌讧訐讦訕讪訛讹訝讶訟讼訣诀訪访設设訶诃詁诂詆诋詎讵詒诒詔诏詘诎詛诅詠咏詡诩詣诣詫诧詬诟詭诡詮诠詰诘詵诜詼诙詿诖誆诓誄诔誅诛誑诳誒诶誚诮誡诫誣诬誥诰誨诲説说誶谇誹诽誼谊諂谄諄谆諉诿諍诤諏诹諑诼諒谅諗谂諛谀諜谍諝谞諞谝諢诨諤谔諦谛諧谐諫谏諭谕諮谘諱讳諳谙諶谌諷讽諸诸諺谚諼谖謁谒謄誊謅诌謊谎謎谜謐谧謔谑謖谡謗谤謙谦謚谥謝谢謠谣謨谟謫谪謬谬謳讴謹谨謾谩譎谲譏讥譖谮譙谯譚谭譫谵譴谴譽誉讎雠讒谗讕谰讖谶豈岂豬猪貝贝貞贞負负財财貢贡貧贫貨货販贩貪贪貫贯責责貯贮貼贴貶贬貸贷貿贸賀贺賁贲賂赂賃赁賈贾賅赅賜赐賞赏賠赔賢贤賴赖賺赚贊赞贍赡贛赣贓赃躂跶蹌跄蹕跸蹣蹒蹺跷躉趸躊踌躋跻躑踯躡蹑躪躏軋轧軌轨軒轩軟软軲轱軸轴軹轵軺轺輕轻軾轼較较輅辂載载軻轲輊轾輒辄輔辅輜辎輟辍輥辊輦辇輻辐輾辗轂毂轅辕輿舆轆辘轍辙轎轿轔辚轡辔轢轹轤轳辭辞辮辫逕迳遷迁邇迩邏逻邐逦鄧邓鄭郑鄲郸鄴邺鄶郐鄺邝酈郦醞酝醬酱釁衅釃酾釐厘釓钆釔钇釕钌釗钊釘钉釙钋針针釣钓釤钐釧钏釩钒釵钗釷钍釹钕釺钎鈀钯鈁钫鈃钘鈄钭鈈钚鈉钠鈍钝鈔钞鈕钮鈞钧鈣钙鈥钬鈦钛鈧钪鈮铌鈰铈鈳钶鈷钴鈸钹鈹铍鈺钲鈾铀鈿钿鉀钾鉅巨鉆钻鉈铊鉉铉鉋刨鉍铋鉑铂鉗钳鉚铆鉞钺鉤钩鉦钲鉬钼鉭钽鉸铰鉺铒鉻铬鉿铪銃铳銑铣銓铨銖铢銘铭銚铫銠铑銣铷銥铱銦铟銨铵銩铥銪铕銬铐銲焊銼锉銷销銹锈銻锑鋁铝鋃锒鋅锌鋇钡鋤锄鋦锔鋨锇鋪铺鋮铖鋯锆鋰锂鋸锯鋻鉴錐锥錒锕錙锱錚铮錛锛錟锬錠锭錦锦錨锚錫锡錮锢錳锰錶表鍍镀鍔锷鍘铡鍚钖鍛锻鍤锸鍥锲鍬锹鍰锾鍶锶鍺锗鍾钟鎂镁鎊镑鎔熔鎖锁鎘镉鎢钨鎣蓥鎧铠鎬镐鎰镒鎳镍鎵镓鎿镎鏃镞鏈链鏌镆鏍镙鏑镝鏗铿鏘锵鏜镗鏝镘鏞镛鏟铲鏡镜鏢镖鏤镂鏨錾鏰镚鏵铧鏷镤鏽锈鐐镣鐓镦鐔镡鐙镫鐦锎鐨镄鐲镯鐳镭鐸铎鐺铛鐿镱鑊镬鑌镔鑑鉴鑒鉴鑔镲鑠铄鑣镳鑥镥鑭镧鑰钥鑲镶鑷镊鑹镩鑼锣鑽钻鑾銮鑿凿閂闩閃闪閆闫閈闬閌闶閎闳閏闰閔闵閘闸閙闹閡阂閣阁閤合閥阀閨闺閩闽閫阃閬阆閭闾閱阅閻阎閼阏閽阍閾阈閿阌闃阒闈闱闋阕闌阑闍阇闐阗闔阖闕阙闞阚闠阓闡阐闢辟闤阛闥闼陘陉陝陕陞升陳陈陸陆陿狭隉陧隕陨險险隴陇雋隽雛雏霽霁靄霭靉叆靚靓靦腼鞏巩鞦秋鞽鞒韁缰韃鞑韆千韋韦韌韧韍韨韙韪韜韬韞韫頊顼頏颃頑顽頜颌頡颉頤颐頦颏頰颊頷颔頽颓顎颚顓颛顛颠顙颡顢颟顥颢顧顾顬颥顯显顰颦顱颅顳颞顴颧颭飐颮飑颯飒颱台颳刮颶飓颸飔颺飏颻飖颼飕飀飗飩饨飪饪飫饫飭饬飴饴飽饱飾饰餃饺餉饷餌饵餎饹餏饻餑饽餒馁餔哺餚肴餛馄餞饯餡馅餱糇餳饧餵喂餷馇餺馎餼饩餽馈餾馏餿馊饃馍饈馐饉馑饋馈饌馔饗飨饜餍饞馋饢馕馭驭馮冯馱驮馳驰馴驯駁驳駑驽駒驹駔驵駕驾駙驸駛驶駟驷駭骇駱骆駿骏騁骋騅骓騍骒騏骐騖骛騫骞騷骚騾骡驀蓦驁骜驃骠驄骢驌骕驛驿驢驴驤骧驥骥驪骊骯肮髏髅髕髌髖髋鬚须鬨哄鬩阋鬮阄魘魇魛鱽魯鲁魴鲂鮁鲅鮃鲆鮐鲐鮑鲍鮒鲋鮓鲊鮚鲒鮞鲕鮪鲔鮫鲛鮭鲑鮮鲜鯀鲧鯁鲠鯉鲤鯊鲨鯔鲻鯖鲭鯗鲞鯛鲷鯨鲸鯪鲮鯰鲶鯽鲫鯿鳊鰈鲽鰉鳇鰍鳅鰒鳆鰓鳃鰣鲥鰥鳏鰭鳍鰲鳌鰳鳓鰵鳘鰷鲦鰻鳗鰼鳛鰾鳔鱅鳙鱈鳕鱉鳖鱒鳟鱔鳝鱖鳜鱗鳞鱘鲟鱟鲎鱠鲙鱣鳣鱧鳢鱸鲈鱺鲡鳩鸠鳴鸣鳶鸢鴆鸩鴇鸨鴉鸦鴒鸰鴕鸵鴛鸳鴝鸲鴞鸮鴟鸱鴣鸪鴦鸯鴨鸭鴯鸸鴰鸹鴻鸿鴿鸽鵂鸺鵑鹃鵒鹆鵓鹁鵝鹅鵠鹄鵡鹉鵪鹌鵬鹏鵲鹊鵷鹓鶇鸫鶉鹑鶊鹒鶓鹋鶘鹕鶚鹗鶡鹖鶥鹛鶩鹜鶬鸧鶯莺鶻鹘鶼鹣鷂鹞鷄鸡鷓鹧鷗鸥鷙鸷鷥鸶鷦鹪鷯鹩鷲鹫鷸鹬鷹鹰鷺鹭鸇鹯鸌鹱鸕鸬鸚鹦鸛鹳鸝鹂鹵卤鹺鹾麩麸麯曲麴曲麵面黃黄黌黉黲黪黷黩黽黾黿鼋鼉鼍鼴鼹齎赍齏齑齔龀齙龅齜龇齟龃齠龆齦龈齧啮齪龊齬龉齲龋齶腭齷龌龎庞龐庞龔龚龕龛為为歲岁腳脚沒没徵征捲卷彆别嶽岳蘿萝蔔卜唸念傢家燄焰嚮向睏困妳你祂他剷铲乾干麽么甦苏瞭了瀋沈祇只絃弦硃朱甯宁蔘参嚐尝崑昆痲麻麪面腌醃';

const CHINESE_T2S_MAP: Map<string, string> = new Map<string, string>();
const CHINESE_S2T_MAP: Map<string, string> = new Map<string, string>();

function ensureChineseMaps(): void {
  if (CHINESE_T2S_MAP.size > 0) {
    return;
  }
  for (let i = 0; i + 1 < CHINESE_T2S_TABLE.length; i += 2) {
    const t = CHINESE_T2S_TABLE.charAt(i);
    const s = CHINESE_T2S_TABLE.charAt(i + 1);
    if (!CHINESE_T2S_MAP.has(t)) {
      CHINESE_T2S_MAP.set(t, s);
    }
    if (!CHINESE_S2T_MAP.has(s)) {
      CHINESE_S2T_MAP.set(s, t);
    }
  }
}

/** 繁体 → 简体；表里没有的字原样保留 */
export function chineseToSimplified(text: string): string {
  if (text.length === 0) {
    return text;
  }
  ensureChineseMaps();
  let out: string = '';
  for (let i = 0; i < text.length; i++) {
    const ch = text.charAt(i);
    const mapped = CHINESE_T2S_MAP.get(ch);
    out += mapped === undefined ? ch : mapped;
  }
  return out;
}

/** 简体 → 繁体；表里没有的字原样保留 */
export function chineseToTraditional(text: string): string {
  if (text.length === 0) {
    return text;
  }
  ensureChineseMaps();
  let out: string = '';
  for (let i = 0; i < text.length; i++) {
    const ch = text.charAt(i);
    const mapped = CHINESE_S2T_MAP.get(ch);
    out += mapped === undefined ? ch : mapped;
  }
  return out;
}

/** 对照表收录的汉字对数（测试用） */
export function chineseTableSize(): number {
  return Math.floor(CHINESE_T2S_TABLE.length / 2);
}

/* ═══════════ MD5（MD5Utils 的等价物） ═══════════ */

/** 按 UTF-8 编码成字节数组（不引 TextEncoder，保持纯函数、可在任意 ArkTS 运行时跑） */
function utf8Bytes(text: string): number[] {
  const out: number[] = [];
  for (let i = 0; i < text.length; i++) {
    const cp = text.codePointAt(i);
    const code: number = cp === undefined ? 0 : cp;
    if (code > 0xFFFF) {
      i += 1; // 代理对占两个 code unit
    }
    if (code < 0x80) {
      out.push(code);
    } else if (code < 0x800) {
      out.push(0xC0 | (code >> 6));
      out.push(0x80 | (code & 0x3F));
    } else if (code < 0x10000) {
      out.push(0xE0 | (code >> 12));
      out.push(0x80 | ((code >> 6) & 0x3F));
      out.push(0x80 | (code & 0x3F));
    } else {
      out.push(0xF0 | (code >> 18));
      out.push(0x80 | ((code >> 12) & 0x3F));
      out.push(0x80 | ((code >> 6) & 0x3F));
      out.push(0x80 | (code & 0x3F));
    }
  }
  return out;
}

/** MD5 每轮左移位数 */
const MD5_SHIFT: number[] = [
  7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
  5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
  4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
  6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
];

/** MD5 常量表 K[i] = floor(|sin(i+1)| * 2^32) */
const MD5_K: number[] = [
  3614090360, 3905402710, 606105819, 3250441966, 4118548399, 1200080426, 2821735955,
  4249261313, 1770035416, 2336552879, 4294925233, 2304563134, 1804603682, 4254626195,
  2792965006, 1236535329, 4129170786, 3225465664, 643717713, 3921069994, 3593408605, 38016083,
  3634488961, 3889429448, 568446438, 3275163606, 4107603335, 1163531501, 2850285829,
  4243563512, 1735328473, 2368359562, 4294588738, 2272392833, 1839030562, 4259657740,
  2763975236, 1272893353, 4139469664, 3200236656, 681279174, 3936430074, 3572445317, 76029189,
  3654602809, 3873151461, 530742520, 3299628645, 4096336452, 1126891415, 2878612391,
  4237533241, 1700485571, 2399980690, 4293915773, 2240044497, 1873313359, 4264355552,
  2734768916, 1309151649, 4149444226, 3174756917, 718787259, 3951481745
];

/** 32 位小写十六进制 MD5 */
export function md5Hex(text: string): string {
  const msg = utf8Bytes(text);
  const bitLen = msg.length * 8;
  const buf: number[] = [];
  for (let i = 0; i < msg.length; i++) {
    buf.push(msg[i]);
  }
  buf.push(0x80);
  while (buf.length % 64 !== 56) {
    buf.push(0);
  }
  const lo = bitLen % 4294967296;
  const hi = Math.floor(bitLen / 4294967296);
  for (let i = 0; i < 4; i++) {
    buf.push((lo >>> (8 * i)) & 0xFF);
  }
  for (let i = 0; i < 4; i++) {
    buf.push((hi >>> (8 * i)) & 0xFF);
  }

  let a0 = 0x67452301;
  let b0 = 0xEFCDAB89;
  let c0 = 0x98BADCFE;
  let d0 = 0x10325476;
  const m: number[] = new Array<number>(16);

  for (let off = 0; off < buf.length; off += 64) {
    for (let j = 0; j < 16; j++) {
      const p = off + j * 4;
      m[j] = (buf[p] | (buf[p + 1] << 8) | (buf[p + 2] << 16) | (buf[p + 3] << 24)) | 0;
    }
    let a = a0;
    let b = b0;
    let c = c0;
    let d = d0;
    for (let i = 0; i < 64; i++) {
      let f = 0;
      let g = 0;
      if (i < 16) {
        f = (b & c) | (~b & d);
        g = i;
      } else if (i < 32) {
        f = (d & b) | (~d & c);
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        f = b ^ c ^ d;
        g = (3 * i + 5) % 16;
      } else {
        f = c ^ (b | ~d);
        g = (7 * i) % 16;
      }
      const tmp = d;
      d = c;
      c = b;
      const sum = (a + f + MD5_K[i] + m[g]) | 0;
      const rot = (sum << MD5_SHIFT[i]) | (sum >>> (32 - MD5_SHIFT[i]));
      b = (b + rot) | 0;
      a = tmp;
    }
    a0 = (a0 + a) | 0;
    b0 = (b0 + b) | 0;
    c0 = (c0 + c) | 0;
    d0 = (d0 + d) | 0;
  }

  let hex: string = '';
  const words: number[] = [a0, b0, c0, d0];
  for (let w = 0; w < words.length; w++) {
    for (let i = 0; i < 4; i++) {
      const byteVal = (words[w] >>> (8 * i)) & 0xFF;
      hex += (byteVal < 16 ? '0' : '') + byteVal.toString(16);
    }
  }
  return hex;
}

/** 对应 MD5Utils.md5Encode16：32 位 MD5 取第 8~23 位 */
export function md5Encode16(text: string): string {
  return md5Hex(text).substring(8, 24);
}

/* ═══════════ 绝对 URL 解析（NetworkUtils.getAbsoluteURL 的等价物） ═══════════ */

/** baseUrl 的 scheme:// 前缀；无 scheme 返回 '' */
function splitScheme(url: string): string {
  const idx = url.indexOf('://');
  if (idx <= 0) {
    return '';
  }
  return url.substring(0, idx + 3);
}

/** 消掉路径里的 "." / ".." 段（RFC 3986 remove_dot_segments 的简化实现） */
function removeDotSegments(path: string): string {
  const leading = path.startsWith('/');
  const trailing = path.endsWith('/');
  const segs = path.split('/');
  const out: string[] = [];
  for (let i = 0; i < segs.length; i++) {
    const s = segs[i];
    if (s === '..') {
      if (out.length > 0) {
        out.pop();
      }
    } else if (s !== '.' && s.length > 0) {
      out.push(s);
    }
  }
  let res: string = out.join('/');
  if (leading) {
    res = '/' + res;
  }
  if (trailing && res.length > 0) {
    res += '/';
  }
  return res;
}

/**
 * 把 url 相对 baseUrl 解析成绝对地址，等价于 `java.net.URL(URL(baseUrl), url)`。
 * 覆盖：已有 scheme、协议相对 //host、根路径 /x、相对路径 a/b、./ ../、query、fragment。
 */
export function resolveAbsoluteUrl(baseUrl: string, url: string): string {
  const rel = url.trim();
  const base = baseUrl.trim();
  if (rel.length === 0) {
    return base;
  }
  if (splitScheme(rel).length > 0) {
    return rel;
  }
  const baseScheme = splitScheme(base);
  if (baseScheme.length === 0) {
    return rel;
  }
  if (rel.startsWith('//')) {
    // 协议相对：沿用 base 的 scheme
    return baseScheme.substring(0, baseScheme.length - 2) + rel;
  }
  const restOfBase = base.substring(baseScheme.length);
  const slashInRest = restOfBase.indexOf('/');
  const authority = slashInRest < 0 ? restOfBase : restOfBase.substring(0, slashInRest);
  const basePath = slashInRest < 0 ? '' : restOfBase.substring(slashInRest);
  const qPos = basePath.search(/[?#]/);
  const basePathOnly = qPos < 0 ? basePath : basePath.substring(0, qPos);

  if (rel.startsWith('/') || rel.startsWith('?') || rel.startsWith('#')) {
    if (rel.startsWith('/')) {
      return baseScheme + authority + removeDotSegments(rel);
    }
    return baseScheme + authority + basePathOnly + rel;
  }
  const lastSlash = basePathOnly.lastIndexOf('/');
  const dir = lastSlash <= 0 ? '/' : basePathOnly.substring(0, lastSlash + 1);
  const merged = dir + rel;
  const mergedQ = merged.search(/[?#]/);
  if (mergedQ < 0) {
    return baseScheme + authority + removeDotSegments(merged);
  }
  return baseScheme + authority + removeDotSegments(merged.substring(0, mergedQ)) + merged.substring(mergedQ);
}

/** 找出 URL 里「后接 {」的那个逗号（AnalyzeUrl.paramPattern = Regex(",(?=\\{)"）的下标 */
export function findUrlParamSeparator(url: string): number {
  for (let i = 0; i < url.length; i++) {
    if (url.charAt(i) === ',' && url.charAt(i + 1) === '{') {
      return i;
    }
  }
  return -1;
}

/** 纯文本全量替换（String.replace(pattern, replacement) 的等价物，不走正则） */
function replaceAllLiteral(text: string, pattern: string, replacement: string): string {
  if (pattern.length === 0) {
    return text;
  }
  return text.split(pattern).join(replacement);
}

/** 数字左补零，等价于 printf 的 %0Nd */
function padNumber(value: number, width: number): string {
  let s: string = Math.trunc(value).toString();
  while (s.length < width) {
    s = '0' + s;
  }
  return s;
}

/* ═══════════ BookChapter ═══════════ */

export class BookChapter extends RuleVariableEntity {
  /** 章节地址。**主键**（与 bookUrl 组成复合主键） */
  url: string = '';

  /** 章节标题 */
  title: string = '';

  /** 是否是卷名 */
  isVolume: boolean = false;

  /** 目录层级，0 为顶层。入库列，默认 0 */
  tocLevel: number = 0;

  /** 用来拼接相对 url */
  baseUrl: string = '';

  /** 书籍地址。**主键**；外键 → books.bookUrl，级联删除 */
  bookUrl: string = '';

  /** 章节序号；唯一索引 (bookUrl, index) */
  index: number = 0;

  /** 是否 VIP */
  isVip: boolean = false;

  /** 是否已购买 */
  isPay: boolean = false;

  /** 音频真实 URL（Kotlin 侧 String?） */
  resourceUrl: string = '';

  /** 更新时间或其他章节附加信息（Kotlin 侧 String?） */
  tag: string = '';

  /** 本章节字数描述（Kotlin 侧 String?，是字符串） */
  wordCount: string = '';

  /** 章节起始位置（EPUB 字符偏移，Kotlin 侧 Long?） */
  start: number = 0;

  /** 章节终止位置（Kotlin 侧 Long?） */
  end: number = 0;

  /** EPUB 书籍当前章节的 fragmentId */
  startFragmentId: string = '';

  /** EPUB 书籍下一章节的 fragmentId */
  endFragmentId: string = '';

  /** 段评图标 */
  reviewImg: string = '';

  /** 标题 MD5（@Ignore，不入库） */
  titleMD5: string = '';

  private variableCache: Map<string, string> = new Map<string, string>();
  private variableCacheSource: string = '';
  private variableCacheValid: boolean = false;

  /**
   * 变量表。对应 Kotlin `by lazy { GSON.fromJsonObject(...) ?: hashMapOf() }`：
   * 惰性解析并缓存，与当前 variable 字符串绑定，variable 一变就重算。
   */
  variableMap(): Map<string, string> {
    if (!this.variableCacheValid || this.variableCacheSource !== this.variable) {
      this.variableCache = parseVariableMap(this.variable);
      this.variableCacheSource = this.variable;
      this.variableCacheValid = true;
    }
    return this.variableCache;
  }

  /** 写变量并同步缓存（Kotlin：super 写 map，然后 variable = toJson(map)） */
  putVariable(key: string, value: string): boolean {
    if (key.length === 0) {
      return false;
    }
    const map = this.variableMap();
    if (value.length > 0) {
      map.set(key, value);
    }
    this.variable = serializeVariableMap(map);
    this.variableCacheSource = this.variable;
    this.variableCacheValid = true;
    return true;
  }

  /** 章节级大变量（RuleBigDataHelp.putChapterVariable） */
  putBigVariable(key: string, value: string): void {
    BigVariableHub.putChapterVariable(this.bookUrl, this.url, key, value);
  }

  /** 章节级大变量（RuleBigDataHelp.getChapterVariable） */
  getBigVariable(key: string): string {
    return BigVariableHub.getChapterVariable(this.bookUrl, this.url, key);
  }

  /** 对应 Kotlin equals：只比 url */
  equals(other: BookChapter): boolean {
    return other.url === this.url;
  }

  /** 对应 Kotlin hashCode() = url.hashCode()（Java String 的 31 进制实现） */
  hashCode(): number {
    let h = 0;
    for (let i = 0; i < this.url.length; i++) {
      h = (h * 31 + this.url.charCodeAt(i)) | 0;
    }
    return h;
  }

  /** 复合主键拼串，对应 Kotlin primaryStr() */
  primaryStr(): string {
    return this.bookUrl + this.url;
  }

  /** 是否已有正文定位信息（区分 Kotlin 里 start == null 的语义） */
  hasLocation(): boolean {
    return this.start > 0 || this.end > 0
      || this.startFragmentId.length > 0 || this.endFragmentId.length > 0;
  }

  /**
   * 展示用标题。顺序与 legado 一致：去换行 → 繁简转换 → 逐条替换规则。
   * 规则执行失败时停用该规则（isEnabled = false），调用方拿 disabledRules 回写 DB。
   */
  getDisplayTitle(
    replaceRules: ChapterReplaceRule[] = [],
    useReplace: boolean = true,
    chineseConvert: boolean = true,
    chineseConverterType: number = CHINESE_CONVERT_NONE
  ): string {
    return this.displayTitleResult(replaceRules, useReplace, chineseConvert, chineseConverterType).title;
  }

  /** 与 getDisplayTitle 同流程，但把停用规则与出错原因一并返回 */
  displayTitleResult(
    replaceRules: ChapterReplaceRule[] = [],
    useReplace: boolean = true,
    chineseConvert: boolean = true,
    chineseConverterType: number = CHINESE_CONVERT_NONE
  ): ReplaceApplyResult {
    let displayTitle: string = this.title.replace(CHAPTER_TITLE_RN_REGEX, '');
    if (chineseConvert) {
      if (chineseConverterType === CHINESE_CONVERT_T2S) {
        displayTitle = chineseToSimplified(displayTitle);
      } else if (chineseConverterType === CHINESE_CONVERT_S2T) {
        displayTitle = chineseToTraditional(displayTitle);
      }
    }
    const result = new ReplaceApplyResult(displayTitle);
    if (!useReplace || replaceRules.length === 0) {
      return result;
    }
    for (let i = 0; i < replaceRules.length; i++) {
      const rule = replaceRules[i];
      if (rule.pattern.length === 0) {
        continue;
      }
      // legado 侧不判 isEnabled（调用方传的是已过滤的列表）；这里显式跳过，
      // 免得规则被自动停用后下一轮还生效
      if (!rule.isEnabled) {
        continue;
      }
      try {
        const replaced: string = rule.isRegex
          ? displayTitle.replace(new RegExp(rule.pattern, 'g'), rule.replacement)
          : replaceAllLiteral(displayTitle, rule.pattern, rule.replacement);
        // 替换成空白的规则不采用（legado: if (mDisplayTitle.isNotBlank()) displayTitle = it）
        if (replaced.trim().length > 0) {
          displayTitle = replaced;
        }
      } catch (e) {
        const err = e as Error;
        rule.isEnabled = false;
        result.disabledRules.push(rule.name);
        result.errors.push(rule.name + ': ' + err.message);
      }
    }
    result.title = displayTitle;
    return result;
  }

  /**
   * 章节的绝对 URL。卷名为空链接时回落到目录页 baseUrl；
   * URL 里可能带 `,{...}` 的请求参数尾巴（AnalyzeUrl.paramPattern），只解析逗号前的部分。
   */
  getAbsoluteURL(): string {
    if (this.url.startsWith(this.title) && this.isVolume) {
      return this.baseUrl;
    }
    const sep = findUrlParamSeparator(this.url);
    if (sep < 0) {
      return resolveAbsoluteUrl(this.baseUrl, this.url);
    }
    const before = this.url.substring(0, sep);
    const after = this.url.substring(sep + 1);
    return resolveAbsoluteUrl(this.baseUrl, before) + ',' + after;
  }

  /** 缓存导出文件名用的 16 位 MD5 */
  private ensureTitleMd5(): void {
    if (this.titleMD5.length === 0) {
      this.titleMD5 = md5Encode16(this.title);
    }
  }

  /** 导出文件的基本名，对应 Kotlin getFileName()：`%05d-<md5_16>.<suffix>` */
  getFileName(suffix: string = 'nb'): string {
    this.ensureTitleMd5();
    return padNumber(this.index, 5) + '-' + this.titleMD5 + '.' + suffix;
  }

  /** 导出字体文件名，对应 Kotlin getFontName()：`%05d-<md5_16>.ttf` */
  getFontName(): string {
    this.ensureTitleMd5();
    return padNumber(this.index, 5) + '-' + this.titleMD5 + '.ttf';
  }
}
