// HQNativeD.swift — 大明短剧 / 灵控 / 大明分身 三个原生页面（无自带顶栏，由总部外壳承载）
// 全局样式 HQ_TEXT/HQ_CARD/HQ_ACCENT/HQ_GOLD/HQ_FS()/HQKeychain 由 HQViews.swift 提供，此处不重复定义。
import SwiftUI
import Foundation
import AVKit
import UniformTypeIdentifiers

// MARK: - 共用小件

private func hqdCard<V: View>(_ v: V) -> some View {
  v.padding(14).frame(maxWidth: .infinity, alignment: .leading)
    .background(HQ_CARD).cornerRadius(14)
}
private func hqdTitle(_ s: String) -> some View {
  Text(s).font(.system(size: 17 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
}
private func hqdSub(_ s: String) -> some View {
  Text(s).font(.system(size: 12.5 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.65))
    .fixedSize(horizontal: false, vertical: true)
}
private func hqdBtn(_ s: String, _ act: @escaping () -> Void) -> some View {
  Button(s, action: act)
    .font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_ACCENT)
    .padding(.horizontal, 12).padding(.vertical, 8)
    .background(HQ_CARD).cornerRadius(10)
}

// MARK: - 1. 大明短剧
// 边界：只做官方入口跳转 + 个人片库（本地文件）+ 自有原创大纲。
// 不抓取任何平台内容、不剥广告、不绕付费墙；官方站点的广告与付费以官方为准。

private struct HQDEpisode: Identifiable {
  let n: Int; let title: String; let syn: String
  var id: Int { n }
}

// 自有原创 战神大明 全 80 集大纲（源：duanju v1.0 site/data.json，标题+简介全量打入）
private let HQD_EPISODES: [HQDEpisode] = [
  HQDEpisode(n: 1, title: "寿宴之辱", syn: "苏家老爷子七十大寿，丈母娘王秀兰当众羞辱上门女婿大明是吃软饭的废物，逼他签下离婚协议。赵家大少赵天宇带聘礼上门求娶苏清雪，大明被赶出家门，五岁的女儿囡囡哭着追出来。夜色里，大明的手机亮起一条龙王殿密信，他眼神变冷。"),
  HQDEpisode(n: 2, title: "断贷逼婚", syn: "苏氏集团资金链断裂，银行连夜催贷。赵家放话：只要清雪改嫁，就注资三个亿。大明暗中一个电话，银行暂缓催贷，苏家人只当是运气好，没人多看他一眼。"),
  HQDEpisode(n: 3, title: "栽赃", syn: "小舅子苏浩偷卖公司资产，亏空嫁祸给大明。王秀兰指着大明的鼻子骂他手脚不干净，大明一声不吭，默默把窟窿补上，反被骂废物还敢动账。清雪第一次觉得，这个丈夫好像没那么简单。"),
  HQDEpisode(n: 4, title: "谁动我女儿", syn: "囡囡在幼儿园被赵家孩子欺负，赵家保镖围上来。大明一招放倒四人，全场惊住，苏浩却嗤笑：练过两下散打，也配叫本事？王秀兰勒令大明以后不许再接囡囡。"),
  HQDEpisode(n: 5, title: "酒局设套", syn: "赵天宇设局灌酒，逼清雪签下股权转让协议。大明赶到，一句话吓退对方整个律师团。赵天宇盯着他的背影冷笑：装神弄鬼，我倒要看看你能装几天。"),
  HQDEpisode(n: 6, title: "百亿竞标", syn: "百亿城建项目竞标，赵家联合三家公司围剿苏氏。开标前夜，大明暗调龙王殿商脉，苏氏意外中标全场哗然。赵天宇拍桌：一个废物赘婿的公司，凭什么？"),
  HQDEpisode(n: 7, title: "单刀赴会", syn: "清雪下班途中被绑架，对方索要苏氏全部股权。大明单刀赴会，十秒放倒二十人，把清雪抱出仓库。回去的车上，清雪第一次认真问他：你到底是谁？大明只说：你丈夫。"),
  HQDEpisode(n: 8, title: "内鬼", syn: "大明查到苏浩勾结赵家吃里扒外，当众点破。苏浩反咬一口，哭诉姐夫栽赃，王秀兰护着儿子把大明赶出家门。当晚，老爷子气急攻心住进医院。"),
  HQDEpisode(n: 9, title: "你到底是谁", syn: "赵天宇设下鸿门宴，逼大明跪下认错，否则杀清雪全家。大明被逼到绝境，满桌宾客齐声追问：你到底是谁？他缓缓站起身，拿起手机，只拨了一个号码。"),
  HQDEpisode(n: 10, title: "恭迎龙王", syn: "龙王殿四大战将率千人军团破门而入，齐声跪呼：恭迎龙王！权、财、武三重碾压，赵天宇跪地求饶，清雪震惊失语，王秀兰瘫软在地。大明看着全场，一字一句：三年隐忍，今日起，不再装了。"),
  HQDEpisode(n: 11, title: "赵氏破产", syn: "大明一声令下，赵氏集团一夜之间资金链断裂，合作商集体解约。赵天宇被带走调查，赵家别墅贴上封条。苏家上下看大明的眼神，全变了。"),
  HQDEpisode(n: 12, title: "丈母娘的脸", syn: "王秀兰提着补品上门赔罪，话里话外想让大明给苏浩谋个差事。大明只回一句：妈，三年前您让我跪着擦鞋的时候，可不是这个态度。清雪夹在中间，左右为难。"),
  HQDEpisode(n: 13, title: "三年的真相", syn: "清雪追问大明隐退三年的真相。大明只说：三年前北境一战，有人出卖了龙王殿，我回来，是为了查清那件事。清雪看着他，第一次觉得这个男人深不见底。"),
  HQDEpisode(n: 14, title: "老部下归队", syn: "龙王殿旧部青龙、白虎、朱雀、玄武相继归队，单膝跪地请罪。三年前他们以为殿主战死沙场，如今见大明归来，个个红了眼眶。大明下令：查，三年前那场仗，到底是谁卖了我们。"),
  HQDEpisode(n: 15, title: "苏浩的下场", syn: "苏浩贪污的证据被摆上桌面，苏家开会清算。王秀兰哭求大明放儿子一马，大明看在清雪面子上，只废了苏浩的职务，留他一条生路。苏浩却怀恨在心，暗中联系了沈家。"),
  HQDEpisode(n: 16, title: "青龙之死", syn: "大明重回北境旧地，祭奠战死的兄弟青龙。墓碑前，一位老兵交给他一枚染血的徽章，那是当年内奸留下的唯一物证。线索，指向了沈氏集团的沈天雄。"),
  HQDEpisode(n: 17, title: "沈家来人", syn: "沈天雄派人送来请帖，邀大明赴沈家家宴。席间暗藏杀机，沈天雄笑里藏刀：龙王殿主，好久不见。大明不动声色：你认识我？沈天雄笑而不答。"),
  HQDEpisode(n: 18, title: "家宴杀局", syn: "家宴变杀局，十名杀手同时动手。大明筷子都没放下，三分钟解决战斗。沈天雄鼓掌：不愧是龙王。转身却把责任推到赵家余党头上，撇得干干净净。"),
  HQDEpisode(n: 19, title: "清雪遇险", syn: "清雪的车在高架上被人动了手刹，千钧一发之际大明破窗救人。清雪惊魂未定，终于明白：大明的敌人，远比赵家可怕。她第一次主动握住大明的手。"),
  HQDEpisode(n: 20, title: "第一块拼图", syn: "青龙的遗物里发现一封密信，写着三年前那一夜的真相：内奸用龙王殿的布防图，换了一座金矿。大明捏碎信纸：沈天雄，这笔账，我一笔一笔跟你算。"),
  HQDEpisode(n: 21, title: "商战开局", syn: "沈氏集团突然狙击苏氏股价，三天蒸发二十亿。董事会逼清雪交权，大明却让她稳住：三天后，沈氏的钱会自己吐出来。清雪半信半疑，照他说的做了。"),
  HQDEpisode(n: 22, title: "反手做空", syn: "大明调动龙王殿商脉，反手做空沈氏三家上市公司。沈天雄亏掉十个亿，气得砸了办公室。他第一次正视这个对手：大明，你到底还有多少牌？"),
  HQDEpisode(n: 23, title: "项目落袋", syn: "百亿城建项目复审，沈氏买通评审想废掉苏氏的中标。大明一个电话，评审团连夜换人。项目落袋，清雪在庆功宴上，第一次在众人面前挽住大明的胳膊。"),
  HQDEpisode(n: 24, title: "谣言", syn: "沈天雄放出风声，说苏氏靠的是见不得人的手段，合作商纷纷观望。大明不辩解，只办了一场慈善晚宴，半座城的大佬到场站台，谣言不攻自破。"),
  HQDEpisode(n: 25, title: "发布会反杀", syn: "苏氏新品发布会，沈氏派人捣乱，现场一片混乱。大明当场拿出沈氏偷工减料的铁证，全网直播。沈氏股价再跌一成，沈天雄被董事会约谈。"),
  HQDEpisode(n: 26, title: "踏平黑虎堂", syn: "地下龙头黑虎帮绑架了囡囡，开口要龙王令。大明独闯黑虎堂，一人打穿三层，抱着囡囡走出来时，整条街的大哥齐齐鞠躬。囡囡搂着爸爸的脖子：爸爸最厉害。"),
  HQDEpisode(n: 27, title: "带句话回去", syn: "黑虎帮老大跪地求饶，供出幕后主使是沈天雄。大明留他一命，让他回去带句话：让沈天雄洗干净脖子等着。黑虎帮连夜解散，地盘尽数归顺龙王殿。"),
  HQDEpisode(n: 28, title: "清雪摊牌", syn: "清雪得知囡囡被绑的真相，后怕得一夜没睡。她终于向大明摊牌：不管你是谁，我和囡囡只认你这个人。大明抱住她：有我在，没人能动你们一根头发。"),
  HQDEpisode(n: 29, title: "伪造的证据", syn: "沈天雄收买苏氏财务总监，伪造清雪挪用公款的证据，想把她送进监狱。大明连夜拿到原始账本，财务总监当场翻供，反咬沈天雄一口。"),
  HQDEpisode(n: 30, title: "间谍落网", syn: "大明设局引蛇出洞，沈氏的商业间谍在交易现场被当场抓获。警方顺藤摸瓜，查出沈氏五年来的全部黑账。沈天雄的商业帝国，开始摇摇欲坠。"),
  HQDEpisode(n: 31, title: "龙王令被冻", syn: "沈天雄勾结战部高层，以莫须有的罪名冻结了大明的龙王令。龙王殿上下群情激愤，大明却按住众人：别急，让他先得意三天。三天后，他要十倍还回来。"),
  HQDEpisode(n: 32, title: "老将军们", syn: "没有龙王令，龙王殿的产业处处受限，旧部人心浮动。大明亲自登门拜访三位退役老将，一夜之间，半个战部的老将军联名上书，为龙王正名。"),
  HQDEpisode(n: 33, title: "解冻", syn: "战部调查组进驻，沈天雄的后台高层被当场带走。龙王令解冻，大明的权限恢复。沈天雄看着新闻，第一次感到害怕：这个男人，到底有多深的根？"),
  HQDEpisode(n: 34, title: "以身挡刀", syn: "沈天雄狗急跳墙，买通杀手在清雪回家的路上设伏。大明以身挡刀，血染白衣，清雪抱着他哭喊。杀手被生擒，供出沈天雄就是当年的内奸。"),
  HQDEpisode(n: 35, title: "清雪守家", syn: "大明伤势未愈，沈氏趁机吞并苏氏三家分公司。清雪临危不乱，照大明留下的锦囊妙计反守为攻，三天收复全部失地。沈天雄这才明白，苏清雪也不是省油的灯。"),
  HQDEpisode(n: 36, title: "暗枭浮现", syn: "青龙的旧部送来最后一份情报：三年前那一夜，沈天雄不光卖了布防图，还把龙王殿的武器库位置交给了境外组织暗枭。大明的眼神彻底冷下来：原来，你不只是内奸。"),
  HQDEpisode(n: 37, title: "天台对峙", syn: "大明约沈天雄天台见面。沈天雄承认了一切，却有恃无恐：暗枭的人已经入境，你斗不过他们。大明笑了：那就让他们来，一个都别想走。"),
  HQDEpisode(n: 38, title: "老爷子被绑", syn: "境外杀手潜入本市，连夜绑走了苏老爷子。大明收到视频，老爷子却对着镜头大笑：我女婿是龙王，你们动我一下试试？大明连夜布网，只等对方现身。"),
  HQDEpisode(n: 39, title: "营救老爷子", syn: "大明假意谈判，暗中锁定对方藏身的仓库。四大战将各带一路合围，杀手团伙一网打尽，老爷子毫发无损。老爷子拍着大明的肩：好女婿，我没看错你。"),
  HQDEpisode(n: 40, title: "真正的身份", syn: "沈天雄的真实身份彻底曝光：他不只是沈氏总裁，更是暗枭组织安插在本市的头目。三年前的出卖，只是他计划的第一步。更大的局，才刚刚开始。"),
  HQDEpisode(n: 41, title: "黑枭入境", syn: "暗枭组织首领黑枭亲自入境，约大明在废弃码头见面。他开出条件：交出龙王令，饶你全家不死。大明只回四个字：你也配？"),
  HQDEpisode(n: 42, title: "二十四小时", syn: "黑枭绑架清雪母女，限大明二十四小时内交出龙王令，否则撕票。大明表面答应，暗中让四大战将布下天罗地网。清雪在镜头前对囡囡说：别怕，爸爸会来。"),
  HQDEpisode(n: 43, title: "暗中布网", syn: "暗枭在全市布下眼线，大明的每一步都被盯着。白虎假扮送货员，朱雀混进保洁，玄武黑进监控，三路人马悄悄摸清了人质的位置。"),
  HQDEpisode(n: 44, title: "调虎离山", syn: "人质关押点有三处，真真假假。大明声东击西，佯攻东郊仓库，实则奇袭西郊别墅。黑枭调兵回防时，才发现中了调虎离山。"),
  HQDEpisode(n: 45, title: "别墅营救", syn: "大明冲进别墅，十名枪手同时开火。他借着家具掩护三秒近身，全部放倒。清雪母女得救，囡囡扑进爸爸怀里：我就知道爸爸会来。"),
  HQDEpisode(n: 46, title: "假意交令", syn: "黑枭恼羞成怒，派人炸了龙王殿的一处产业。大明将计就计，假意交出龙王令，约黑枭在江心岛交易。岛上，四大战将已经埋伏了三天。"),
  HQDEpisode(n: 47, title: "江心岛", syn: "江心岛交易，黑枭带了五十名枪手。大明只带了青龙的遗像。黑枭大笑：龙王，你就带这个来？大明淡淡道：够了。话音未落，江面四方快艇齐至。"),
  HQDEpisode(n: 48, title: "瓮中捉鳖", syn: "枪声响彻江面，龙王殿旧部从四面合围。黑枭的枪手一个接一个倒下，他这才明白：大明交出的令，是假的；布下的网，是真的。"),
  HQDEpisode(n: 49, title: "最后的人质", syn: "黑枭挟持清雪做最后的人质，刀架在她脖子上。大明一步步走近：你动她一下，我让你整个组织陪葬。黑枭的手，开始发抖。"),
  HQDEpisode(n: 50, title: "黑枭落网", syn: "千钧一发，朱雀一枪打掉黑枭的刀，大明一拳将他打飞十米。清雪脱险，扑进大明怀里。黑枭被生擒，暗枭组织的境内网络，一夜瘫痪。"),
  HQDEpisode(n: 51, title: "临行前夜", syn: "黑枭被捕，供出暗枭的总部位置。大明连夜上报战部，跨境行动获批。临行前夜，清雪为他整理行装，千言万语只剩一句：活着回来。"),
  HQDEpisode(n: 52, title: "跨境出击", syn: "大明率龙王殿精锐跨境出击，直捣暗枭总部。对方早有防备，重火力封锁山谷。大明下令分三路强攻，自己带一队人翻越悬崖，直插敌后。"),
  HQDEpisode(n: 53, title: "悬崖夜战", syn: "悬崖夜战，大明小队遭遇埋伏。白虎身负重伤，仍死战不退。大明背着他杀出重围，血染征衣。白虎笑着说：殿主，这条命，三年前就该给你了。"),
  HQDEpisode(n: 54, title: "沈天雄落网", syn: "沈天雄趁大明不在国内，卷款潜逃出境，还想带走苏氏的机密文件。清雪早有准备，文件是假的，护照也被冻结。沈天雄在机场被当场扣下。"),
  HQDEpisode(n: 55, title: "夜枭之死", syn: "暗枭总部决战，大明与暗枭二号人物夜枭单挑。夜枭使出暗枭绝学，大明以伤换伤，一招锁喉。夜枭倒下前问：你到底是什么人？大明：龙王，大明。"),
  HQDEpisode(n: 56, title: "攻破总部", syn: "总部最后一道防线，暗枭首领的亲卫队负隅顽抗。四大战将各显神通，玄武破门，白虎断后，朱雀狙击，青龙之子青阳一枪定乾坤。总部，攻破了。"),
  HQDEpisode(n: 57, title: "枭王现身", syn: "暗枭首领枭王现身，竟是当年龙王殿的副殿主，当年出卖布防图的主谋。他看着大明：三年了，你还是来了。大明：三年了，我等这一天，等了三年。"),
  HQDEpisode(n: 58, title: "巅峰对决", syn: "枭王与大明巅峰对决，两人同出一门，招招致命。枭王使出禁招，大明以命相搏，一拳打碎他的护心镜。枭王倒地，笑中带泪：你赢了，龙王。"),
  HQDEpisode(n: 59, title: "更大的保护伞", syn: "枭王临死前说出最后的秘密：当年的出卖，不止他一人，国内还有一个更大的保护伞。大明记下那个名字：此事未完，回来再算。"),
  HQDEpisode(n: 60, title: "朝阳", syn: "暗枭总部被端，跨境行动大获全胜。大明站在山顶，看着朝阳升起，给清雪发去一条消息：结束了，等我回家。"),
  HQDEpisode(n: 61, title: "沈天雄受审", syn: "大明回国，沈天雄的审判开庭。法庭上，沈天雄当庭认罪，供出全部罪行。苏浩作为从犯，被判缓刑。王秀兰在法庭外哭成泪人，清雪扶着她，一言不发。"),
  HQDEpisode(n: 62, title: "苏氏重组", syn: "苏氏集团重组，清雪出任董事长，大明任名誉顾问。苏浩被发配到分公司从基层做起，他第一次低头对大明说：姐夫，对不起。"),
  HQDEpisode(n: 63, title: "青龙之碑", syn: "大明兑现承诺，为战友青龙立碑。龙王殿全体旧部列队致敬，青阳跪在父亲墓前：爸，殿主替你报仇了。清雪和囡囡献上白菊。"),
  HQDEpisode(n: 64, title: "正名", syn: "三年前的真相大白于天下，战部为龙王殿正名，追授青龙烈士称号。大明接过勋章，别在青龙的遗像前：兄弟，这份荣誉，属于你。"),
  HQDEpisode(n: 65, title: "丈母娘道歉", syn: "王秀兰搬出苏家老宅，住进清雪安排的新房。临走前，她拉着大明的手：以前是妈眼瞎，你别往心里去。大明笑了：妈，都过去了。"),
  HQDEpisode(n: 66, title: "保护伞", syn: "大明顺藤摸瓜，查到枭王口中的保护伞：竟是战部的一位高层。大明没有打草惊蛇，只把证据交给了调查组。有些账，要用规矩来算。"),
  HQDEpisode(n: 67, title: "保护伞落马", syn: "调查组雷霆出击，保护伞落马，牵出一条盘踞多年的利益链。大明作为证人出庭，一句话震动全场：龙王殿的血，不能白流。"),
  HQDEpisode(n: 68, title: "卸任殿主", syn: "龙王令正式交还，大明却在授令仪式上做出决定：卸任殿主之位。满场哗然，四大战将齐齐跪地挽留。大明摇头：我守了三年家，该守一守国了。"),
  HQDEpisode(n: 69, title: "总教官", syn: "战部特聘大明为总教官，负责组建新一代特战力量。青阳第一个报名，白虎、朱雀、玄武全部归队。龙王殿的精神，以另一种方式延续下去。"),
  HQDEpisode(n: 70, title: "苏氏登顶", syn: "清雪的苏氏集团拿下年度最大项目，成为全市龙头。庆功宴上，她把功劳都推给大明：没有他，就没有今天的苏氏。大明在台下笑：功劳是你的，我只是个赘婿。"),
  HQDEpisode(n: 71, title: "小龙王", syn: "囡囡六岁生日，龙王殿旧部齐聚，送上一枚小小的龙王令牌。囡囡举着令牌问：爸爸，我长大了也能当龙王吗？大明抱起她：当然，你是龙王的女儿。"),
  HQDEpisode(n: 72, title: "团圆饭", syn: "苏家老宅翻修，老爷子出院回家。一家人第一次齐齐整整吃顿团圆饭，老爷子举杯：这一杯，敬大明，敬我们苏家的女婿。"),
  HQDEpisode(n: 73, title: "补办登记", syn: "大明与清雪去民政局补办了一场迟到的婚礼登记。三年前是契约，三年后是真心。工作人员问要不要拍照，清雪挽着大明：拍，我们要拍一张全家福。"),
  HQDEpisode(n: 74, title: "婚礼筹备", syn: "婚礼筹备紧锣密鼓，四大战将抢着当伴郎，黑虎帮老大送来贺礼，半座城的大佬争相送祝福。王秀兰忙前忙后，比谁都上心。"),
  HQDEpisode(n: 75, title: "婚礼前夜", syn: "婚礼前夜，清雪问大明：如果再给你一次选择，你还会入赘苏家吗？大明看着她：会。因为那三年，是我这辈子最值得的三年。"),
  HQDEpisode(n: 76, title: "大婚", syn: "婚礼当天，龙王殿千人军团列队祝福，战部专机撒下花瓣。大明牵着清雪的手走过红毯，囡囡捧着花篮跟在后面。满城烟花，为他们绽放。"),
  HQDEpisode(n: 77, title: "青龙基金", syn: "婚礼上，大明当众宣布：将龙王殿一半产业捐出，成立青龙基金，专门资助烈士子女。青阳代表受助家庭上台致谢，全场起立鼓掌。"),
  HQDEpisode(n: 78, title: "家比天下重", syn: "大明站在龙王殿旧址，看着新一代队员训练。白虎问他：殿主，你后悔隐退三年吗？大明望着远方：不隐退三年，我怎么知道，家比天下更重。"),
  HQDEpisode(n: 79, title: "新的生命", syn: "清雪告诉大明一个消息：她怀孕了。大明愣了三秒，一把抱起她转了三圈。囡囡拍着手：我要当姐姐啦！一家四口的笑声，洒满整个院子。"),
  HQDEpisode(n: 80, title: "守得住家，护得了国", syn: "大结局：大明一家四口在海边看日出，龙王殿的旗帜在远处飘扬。画外音响起：有人问龙王是什么？龙王不是神，是一个男人，守得住家，才护得了国。全剧终。"),
]

private struct HQDVideo: Identifiable {
  let url: URL; let size: Int64
  var id: String { url.lastPathComponent }
  var name: String { url.lastPathComponent }
}

struct HQDramaPage: View {
  @Environment(\.openURL) private var openURL
  @State private var tab = 0                 // 0 个人片库 1 官方入口 2 战神大明
  @State private var videos: [HQDVideo] = []
  @State private var importing = false
  @State private var playing: HQDVideo?
  @State private var favs: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "hqd-drama-favs") ?? [])
  @State private var expanded: Set<Int> = []
  @State private var note = ""
  @State private var deleting: HQDVideo?

  private var dir: URL {
    let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("drama", isDirectory: true)
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
  }
  private func progress(_ name: String) -> Double {
    let all = UserDefaults.standard.dictionary(forKey: "hqd-drama-progress") as? [String: Double] ?? [:]
    return all[name] ?? 0
  }
  private func reload() {
    let fm = FileManager.default
    let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
    videos = items.filter { !$0.hasDirectoryPath }.map {
      HQDVideo(url: $0, size: Int64((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
    }.sorted { a, b in
      let fa = favs.contains(a.name), fb = favs.contains(b.name)
      return fa == fb ? a.name < b.name : fa
    }
  }
  private func fmtSize(_ b: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
  }
  private func fmtSec(_ s: Double) -> String {
    let t = Int(s); return String(format: "%d:%02d", t / 60, t % 60)
  }
  private func toggleFav(_ name: String) {
    if favs.contains(name) { favs.remove(name) } else { favs.insert(name) }
    UserDefaults.standard.set(Array(favs), forKey: "hqd-drama-favs")
    reload()
  }
  private func remove(_ v: HQDVideo) {
    try? FileManager.default.removeItem(at: v.url)
    favs.remove(v.name)
    UserDefaults.standard.set(Array(favs), forKey: "hqd-drama-favs")
    var all = UserDefaults.standard.dictionary(forKey: "hqd-drama-progress") as? [String: Double] ?? [:]
    all.removeValue(forKey: v.name)
    UserDefaults.standard.set(all, forKey: "hqd-drama-progress")
    reload()
  }
  private func importFiles(_ urls: [URL]) {
    // 大文件复制移后台，不卡界面；完成回主线程刷新
    note = "导入中…"
    DispatchQueue.global(qos: .userInitiated).async {
      self.importFilesSync(urls)
    }
  }
  private func importFilesSync(_ urls: [URL]) {
    var ok = 0, fail = 0
    for src in urls {
      let scoped = src.startAccessingSecurityScopedResource()
      defer { if scoped { src.stopAccessingSecurityScopedResource() } }
      var dst = dir.appendingPathComponent(src.lastPathComponent)
      if FileManager.default.fileExists(atPath: dst.path) {
        let base = src.deletingPathExtension().lastPathComponent
        let ext = src.pathExtension
        var i = 2
        repeat {
          dst = dir.appendingPathComponent(ext.isEmpty ? "\(base)-\(i)" : "\(base)-\(i).\(ext)")
          i += 1
        } while FileManager.default.fileExists(atPath: dst.path)
      }
      do {
        try FileManager.default.copyItem(at: src, to: dst)
        let size = (try? FileManager.default.attributesOfItem(atPath: dst.path))?[.size] as? Int ?? 0
        if size > 0 { ok += 1 }
        else { try? FileManager.default.removeItem(at: dst); fail += 1 }
      } catch { fail += 1 }
    }
    DispatchQueue.main.async {
      note = fail == 0 ? "已导入 \(ok) 个视频到个人片库" : "导入成功 \(ok) 个，失败 \(fail) 个"
      reload()
    }
  }

  var body: some View {
    VStack(spacing: 12) {
      Picker("", selection: $tab) {
        Text("个人片库").tag(0); Text("官方入口").tag(1); Text("战神大明").tag(2)
      }.pickerStyle(.segmented)
      if tab == 0 { library } else if tab == 1 { official } else { outline }
    }
    .padding(14)
    .onAppear { reload() }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.movie],
                  allowsMultipleSelection: true) { r in
      if case .success(let urls) = r { importFiles(urls) }
    }
    .sheet(item: $playing) { v in HQDPlayerSheet(video: v) { reload() } }
    .confirmationDialog("删除这个视频文件？不能恢复。",
                        isPresented: Binding(get: { deleting != nil },
                                             set: { if !$0 { deleting = nil } }),
                        titleVisibility: .visible) {
      Button("删除", role: .destructive) { if let v = deleting { remove(v) }; deleting = nil }
      Button("取消", role: .cancel) { deleting = nil }
    }
  }

  private var library: some View {
    ScrollView {
      LazyVStack(spacing: 10) {
        hqdCard(VStack(alignment: .leading, spacing: 8) {
          hqdTitle("个人片库")
          hqdSub("导入你自己设备里的视频文件，复制进本机 Documents/drama，只在本机播放，不上传。点视频原生播放，进度自动记住，下次接着看。")
          HStack(spacing: 10) {
            hqdBtn("导入视频") { importing = true }
            hqdBtn("刷新") { reload() }
          }
          if !note.isEmpty { hqdSub(note) }
        })
        if videos.isEmpty {
          hqdCard(hqdSub("片库还是空的。点上面“导入视频”，从文件里选 mp4 / mov 等视频进来。"))
        }
        ForEach(videos) { v in
          hqdCard(HStack(spacing: 10) {
            Button { playing = v } label: {
              Image(systemName: "play.circle.fill")
                .font(.system(size: 34 * HQ_FS())).foregroundColor(HQ_GOLD)
            }
            VStack(alignment: .leading, spacing: 3) {
              Text(v.name).font(.system(size: 14 * HQ_FS(), weight: .semibold))
                .foregroundColor(HQ_TEXT).lineLimit(2)
              hqdSub(fmtSize(v.size) + (progress(v.name) > 1 ? " · 已看到 \(fmtSec(progress(v.name)))" : ""))
            }
            Spacer()
            Button { toggleFav(v.name) } label: {
              Image(systemName: favs.contains(v.name) ? "star.fill" : "star")
                .foregroundColor(favs.contains(v.name) ? HQ_GOLD : HQ_TEXT.opacity(0.5))
            }
            Button { deleting = v } label: {
              Image(systemName: "trash").foregroundColor(.red.opacity(0.85))
            }
          })
        }
      }
    }
  }

  private var official: some View {
    ScrollView {
      VStack(spacing: 10) {
        hqdCard(VStack(alignment: .leading, spacing: 6) {
          hqdTitle("官方入口")
          hqdSub("这里只放官方站点入口，点开跳到官方网站或官方 App 观看。本页不抓取、不转载任何平台的剧集，也不去除广告、不绕付费墙；广告、会员与付费规则一律以官方为准。")
        })
        ForEach([
          ("红果短剧", "红果官方站点，免费短剧在官方页面内观看", "https://www.hongguoduanju.com"),
          ("抖音", "抖音官方站点，短剧在官方 App / 网页内观看", "https://www.douyin.com"),
          ("快手", "快手官方站点，短剧在官方 App / 网页内观看", "https://www.kuaishou.com"),
        ], id: \.0) { item in
          Button {
            if let u = URL(string: item.2) { openURL(u) }
          } label: {
            hqdCard(HStack(spacing: 10) {
              VStack(alignment: .leading, spacing: 3) {
                Text(item.0).font(.system(size: 15 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
                hqdSub(item.1)
                hqdSub(item.2)
              }
              Spacer()
              Image(systemName: "arrow.up.right.square").foregroundColor(HQ_ACCENT)
            })
          }.buttonStyle(.plain)
          .contextMenu {
            Button("复制链接") { UIPasteboard.general.string = item.2 }
            Button("复制名称") { UIPasteboard.general.string = item.0 }
          }
        }
        hqdCard(hqdSub("想离线看自己存的视频：切到“个人片库”导入本机文件即可，那是你自己的文件，本机播放。"))
      }
    }
  }

  private var outline: some View {
    ScrollView {
      LazyVStack(spacing: 10) {
        hqdCard(VStack(alignment: .leading, spacing: 6) {
          hqdTitle("战神大明 · 自有原创")
          hqdSub("退役龙王归来，十集亮身份，八十集封神。战神 / 身份型 / 都市 / 复仇 / 护家，共 80 集。点任意一集看简介。")
        })
        ForEach(HQD_EPISODES) { ep in
          Button {
            if expanded.contains(ep.n) { expanded.remove(ep.n) } else { expanded.insert(ep.n) }
          } label: {
            hqdCard(VStack(alignment: .leading, spacing: 5) {
              HStack(spacing: 8) {
                Text("第\(ep.n)集").font(.system(size: 12 * HQ_FS(), weight: .bold))
                  .foregroundColor(HQ_GOLD)
                Text(ep.title).font(.system(size: 14.5 * HQ_FS(), weight: .semibold))
                  .foregroundColor(HQ_TEXT)
                Spacer()
                Image(systemName: expanded.contains(ep.n) ? "chevron.up" : "chevron.down")
                  .font(.system(size: 11 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.5))
              }
              if expanded.contains(ep.n) { hqdSub(ep.syn) }
            })
          }.buttonStyle(.plain)
        }
      }
    }
  }
}

private struct HQDPlayerSheet: View {
  let video: HQDVideo
  var onClose: () -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var player: AVPlayer?
  @State private var observer: Any?

  private func save(_ sec: Double) {
    guard sec.isFinite, sec > 0 else { return }
    var all = UserDefaults.standard.dictionary(forKey: "hqd-drama-progress") as? [String: Double] ?? [:]
    all[video.name] = sec
    UserDefaults.standard.set(all, forKey: "hqd-drama-progress")
  }
  var body: some View {
    VStack(spacing: 10) {
      HStack {
        Text(video.name).font(.system(size: 14 * HQ_FS(), weight: .semibold))
          .foregroundColor(HQ_TEXT).lineLimit(1)
        Spacer()
        Button("关闭") { dismiss() }.foregroundColor(HQ_ACCENT)
      }
      if let p = player {
        VideoPlayer(player: p).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        Spacer(); ProgressView().tint(HQ_GOLD); Spacer()
      }
    }
    .padding(14)
    .onAppear {
      let p = AVPlayer(url: video.url)
      player = p
      let all = UserDefaults.standard.dictionary(forKey: "hqd-drama-progress") as? [String: Double] ?? [:]
      if let sec = all[video.name], sec > 1 {
        p.seek(to: CMTime(seconds: sec, preferredTimescale: 600))
      }
      observer = p.addPeriodicTimeObserver(
        forInterval: CMTime(seconds: 2, preferredTimescale: 600), queue: .main) { t in
        save(t.seconds)
      }
      p.play()
    }
    .onDisappear {
      if let p = player {
        save(p.currentTime().seconds)
        if let o = observer { p.removeTimeObserver(o) }
        p.pause()
      }
      observer = nil; player = nil
      onClose()
    }
  }
}

// MARK: - 2. 灵控原生控制端
// 协议依据源码（lingkong v1.44：phone/RemoteClient.kt + MainActivity.kt、pc-1.44/client.py、relay/relay_server.py）：
//   连接 wss://relay.vi.gs/ws，首条文本 JSON {type:"auth", room, role:"phone", password}
//   服务端回 paired{peer} / wait{reason} / reject{reason} / peer_left；电脑端回 hello{version,host}、pong、
//   power_ack{action,ok}、ack{of,ok,msg}、monitors_result{items[{index,name,width,height}],current}
//   二进制帧：0x00 + uint32 大端长度 + JPEG（长度头与实际不符的帧丢弃）
//   鼠标 {type:"mouse", x, y, btn, wheel}：x/y 是 0~1 比例坐标，电脑端按 left+x*width 换算，
//     所以不需要知道 PC 分辨率；btn 取 down/up/move/right_click/dblclick/wheel
//   按键 {type:"key", key, hold}（key 如 Esc/Tab/Enter/Win），组合键 {type:"key_combo", keys:[...]}
//   文本 {type:"text", text}；电源 {type:"power", action: lock/restart/shutdown}；心跳 {type:"ping"} 每 15 秒

@MainActor
private final class HQDLingKongClient: ObservableObject {
  @Published var status = "未连接"
  @Published var paired = false
  @Published var frame: UIImage?
  @Published var hostInfo = ""
  private var task: URLSessionWebSocketTask?
  private var pingTimer: Timer?
  private var deliberate = false
  private var lastMoveAt = Date.distantPast

  var connected: Bool { task != nil }

  func connect(room: String, password: String) {
    disconnect(silent: true)
    deliberate = false
    guard let url = URL(string: "wss://relay.vi.gs/ws") else { status = "地址错误"; return }
    let t = URLSession.shared.webSocketTask(with: url)
    task = t
    status = "连接中…"
    t.resume()
    send(["type": "auth", "room": room, "role": "phone", "password": password])
    status = "已连接，等待电脑端…"
    receiveLoop()
    pingTimer?.invalidate()
    pingTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.send(["type": "ping"]) }
    }
  }
  // 后台停心跳省电/省流量，回前台恢复（连接本身不断）
  func setPingActive(_ active: Bool) {
    if active {
      guard task != nil, pingTimer == nil else { return }
      pingTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
        Task { @MainActor in self?.send(["type": "ping"]) }
      }
    } else {
      pingTimer?.invalidate(); pingTimer = nil
    }
  }
  func disconnect(silent: Bool = false) {
    deliberate = true
    pingTimer?.invalidate(); pingTimer = nil
    task?.cancel(with: .normalClosure, reason: nil)
    task = nil; paired = false
    if !silent { status = "已断开" }
  }
  func send(_ obj: [String: Any]) {
    guard let t = task,
          let d = try? JSONSerialization.data(withJSONObject: obj),
          let s = String(data: d, encoding: .utf8) else { return }
    t.send(.string(s)) { [weak self] err in
      if let err = err {
        Task { @MainActor in
          if self?.deliberate == false { self?.status = "发送失败：\(err.localizedDescription)" }
        }
      }
    }
  }
  func mouse(_ x: Double, _ y: Double, _ btn: String, wheel: Int = 0) {
    if btn == "move" {
      let now = Date()
      if now.timeIntervalSince(lastMoveAt) < 0.016 { return }  // 上行限频约 60 次/秒，同安卓端
      lastMoveAt = now
    }
    send(["type": "mouse", "x": min(max(x, 0), 1), "y": min(max(y, 0), 1),
          "btn": btn, "wheel": wheel])
  }
  private func receiveLoop() {
    let current = task
    task?.receive { [weak self] result in
      Task { @MainActor in
        // 旧连接的回调不许动新连接（重连竞态会把新 task 置空）
        guard let self = self, self.task === current else { return }
        switch result {
        case .failure(let err):
          self.pingTimer?.invalidate(); self.pingTimer = nil
          self.task = nil; self.paired = false
          if !self.deliberate { self.status = "连接断开：\(err.localizedDescription)" }
        case .success(let msg):
          switch msg {
          case .string(let s): self.handleText(s)
          case .data(let d): self.handleFrame(d)
          @unknown default: break
          }
          self.receiveLoop()
        }
      }
    }
  }
  private func handleFrame(_ d: Data) {
    guard d.count >= 5, d[d.startIndex] == 0x00 else { return }
    let b = [UInt8](d.prefix(5))
    let declared = (Int(b[1]) << 24) | (Int(b[2]) << 16) | (Int(b[3]) << 8) | Int(b[4])
    guard declared == d.count - 5, declared <= 8_000_000,
          let img = UIImage(data: d.dropFirst(5)) else { return }
    frame = img
  }
  private func handleText(_ s: String) {
    guard let d = s.data(using: .utf8),
          let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
          let type = o["type"] as? String else { return }
    switch type {
    case "paired":
      paired = true; status = "已配对，正在接收画面"
      send(["type": "monitors"])  // 顺带拿显示器分辨率显示（坐标仍发比例，不依赖它）
    case "wait": status = (o["reason"] as? String) ?? "等待电脑端加入…"
    case "reject":
      status = "被拒绝：" + ((o["reason"] as? String) ?? "未知原因")
      disconnect(silent: true)
    case "peer_left": paired = false; status = "电脑端已离开，等待重新加入…"
    case "hello":
      hostInfo = "电脑 \(o["host"] as? String ?? "") · 灵控 \(o["version"] as? String ?? "")"
    case "monitors_result":
      if let items = o["items"] as? [[String: Any]] {
        let cur = o["current"] as? Int ?? 0
        let m = items.first { ($0["index"] as? Int) == cur } ?? items.first
        if let m = m, let w = m["width"] as? Int, let h = m["height"] as? Int, w > 0 {
          hostInfo += hostInfo.isEmpty ? "分辨率 \(w)×\(h)" : " · \(w)×\(h)"
        }
      }
    case "power_ack":
      status = "电源指令 \(o["action"] as? String ?? "") " + ((o["ok"] as? Bool) == true ? "已执行" : "执行失败")
    case "ack":
      if (o["ok"] as? Bool) == false { status = (o["msg"] as? String) ?? "指令失败" }
    case "pong": break
    default: break
    }
  }
}

struct HQLingKongPage: View {
  @Environment(\.scenePhase) private var scenePhase
  @StateObject private var client = HQDLingKongClient()
  @State private var room = HQKeychain.get("lk-room")
  @State private var pass = HQKeychain.get("lk-pass")
  @State private var textInput = ""
  @State private var powerConfirm: String?   // lock / restart / shutdown
  @State private var dragging = false
  @State private var lastRatio = (0.5, 0.5)   // 最近一次点按位置，右键/双击/滚轮作用于此

  private func powerLabel(_ a: String) -> String {
    a == "lock" ? "锁屏" : (a == "restart" ? "重启" : "关机")
  }
  // 画面 aspectFit 显示时，把点按位置换算成画面内的 0~1 比例坐标
  private func ratio(_ loc: CGPoint, _ size: CGSize) -> (Double, Double)? {
    guard let img = client.frame, img.size.width > 0, img.size.height > 0 else { return nil }
    let scale = min(size.width / img.size.width, size.height / img.size.height)
    let w = img.size.width * scale, h = img.size.height * scale
    let ox = (size.width - w) / 2, oy = (size.height - h) / 2
    guard w > 0, h > 0 else { return nil }
    return (Double((loc.x - ox) / w), Double((loc.y - oy) / h))
  }

  var body: some View {
    ScrollView {
      VStack(spacing: 12) {
        hqdCard(VStack(alignment: .leading, spacing: 9) {
          HStack {
            hqdTitle("灵控")
            Spacer()
            Circle().fill(client.paired ? Color.green : (client.connected ? Color.orange : Color.gray))
              .frame(width: 9, height: 9)
            Text(client.status).font(.system(size: 12.5 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.8))
              .lineLimit(2)
          }
          if !client.hostInfo.isEmpty { hqdSub(client.hostInfo) }
          HStack(spacing: 8) {
            TextField("房间号", text: $room)
              .textFieldStyle(.roundedBorder).autocorrectionDisabled()
              .textInputAutocapitalization(.never)
            SecureField("密码", text: $pass).textFieldStyle(.roundedBorder)
          }
          HStack(spacing: 10) {
            if client.connected {
              hqdBtn("断开") { client.disconnect() }
            } else {
              hqdBtn("连接") {
                HQKeychain.set("lk-room", room.trimmingCharacters(in: .whitespaces))
                HQKeychain.set("lk-pass", pass)
                client.connect(room: room.trimmingCharacters(in: .whitespaces), password: pass)
              }
            }
            hqdSub("房间号和密码与电脑端灵控填的一致，存本机钥匙串。")
          }
        })

        // 画面：点按=左键，拖动=按住拖，长按=右键；坐标发 0~1 比例，电脑端自己换算像素
        GeometryReader { geo in
          ZStack {
            RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.85))
            if let img = client.frame {
              Image(uiImage: img).resizable().scaledToFit()
            } else {
              Text(client.paired ? "等待画面…" : "连接并配对后，这里显示电脑画面")
                .font(.system(size: 13 * HQ_FS())).foregroundColor(.white.opacity(0.6))
            }
          }
          .contentShape(Rectangle())
          .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
              guard client.paired, let r = ratio(v.location, geo.size) else { return }
              lastRatio = r
              if !dragging { dragging = true; client.mouse(r.0, r.1, "down") }
              else { client.mouse(r.0, r.1, "move") }
            }
            .onEnded { v in
              guard dragging else { return }
              dragging = false
              if let r = ratio(v.location, geo.size) { client.mouse(r.0, r.1, "up") }
            })
        }
        .frame(height: 300)
        hqdSub("操作：点按画面=左键点击，按住拖动=拖拽。右键/双击/滚轮用下面按钮，作用于你最后点按的那个位置（先点一下目标，再按按钮）。")

        hqdCard(VStack(alignment: .leading, spacing: 9) {
          if !client.paired { hqdSub("未配对：先连接电脑端，配对后下面按钮才生效。") }
          HStack(spacing: 8) {
            hqdBtn("右键") { client.mouse(lastRatio.0, lastRatio.1, "right_click") }
            hqdBtn("双击") { client.mouse(lastRatio.0, lastRatio.1, "dblclick") }
            hqdBtn("滚轮↑") { client.mouse(lastRatio.0, lastRatio.1, "wheel", wheel: 3) }
            hqdBtn("滚轮↓") { client.mouse(lastRatio.0, lastRatio.1, "wheel", wheel: -3) }
          }
          HStack(spacing: 8) {
            ForEach(["Esc", "Tab", "Enter", "Win", "Backspace", "Space"], id: \.self) { k in
              hqdBtn(k == "Enter" ? "回车" : (k == "Backspace" ? "退格" : (k == "Space" ? "空格" : k))) {
                client.send(["type": "key", "key": k, "hold": false])
              }
            }
          }
          HStack(spacing: 8) {
            TextField("输入文字发到电脑（支持中文）", text: $textInput)
              .textFieldStyle(.roundedBorder)
            hqdBtn("发送") {
              guard !textInput.isEmpty else { return }
              client.send(["type": "text", "text": textInput])
              textInput = ""
            }
          }
        })

        hqdCard(VStack(alignment: .leading, spacing: 9) {
          hqdTitle("电源")
          HStack(spacing: 10) {
            hqdBtn("锁屏") { powerConfirm = "lock" }
            hqdBtn("重启") { powerConfirm = "restart" }
            hqdBtn("关机") { powerConfirm = "shutdown" }
          }
          hqdSub("重启和关机会让电脑立刻执行，点之前先保存电脑上的工作。")
        })
      }
      .padding(14)
    }
    .confirmationDialog(powerConfirm.map { "确认\(powerLabel($0))电脑？" } ?? "",
                        isPresented: Binding(get: { powerConfirm != nil },
                                             set: { if !$0 { powerConfirm = nil } }),
                        titleVisibility: .visible) {
      if let a = powerConfirm {
        Button("确认\(powerLabel(a))", role: a == "lock" ? nil : .destructive) {
          client.send(["type": "power", "action": a])
          powerConfirm = nil
        }
      }
      Button("取消", role: .cancel) { powerConfirm = nil }
    }
    .onDisappear { client.disconnect(silent: true) }
    .onChange(of: scenePhase) { phase in client.setPingActive(phase == .active) }
  }
}

// MARK: - 3. 大明分身说明页
// 如实说明：iOS 做不了任意 App 多开，只给总部内网页容器隔离槽位这一条替代路。

struct HQFenShenPage: View {
  @Environment(\.openURL) private var openURL
  @State private var versionLine = "安卓分身版本查询中…"
  @State private var changelog = ""
  @State private var apkURL = ""

  private func loadVersion() async {
    guard let url = URL(string: "https://fs.vi.gs/daming-fenshen/version.json") else { return }
    do {
      var req = URLRequest(url: url)
      req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
      req.timeoutInterval = 10
      let (data, resp) = try await URLSession.shared.data(for: req)
      guard (resp as? HTTPURLResponse)?.statusCode == 200,
            let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        versionLine = "版本信息解析失败"; return
      }
      let name = o["versionName"] as? String ?? (o["version"] as? String ?? "?")
      let code = o["versionCode"] as? Int
      let date = o["date"] as? String ?? ""
      versionLine = "安卓版大明分身最新 v\(name)" + (code.map { "（versionCode \($0)）" } ?? "")
        + (date.isEmpty ? "" : " · \(date)")
      changelog = o["changelog"] as? String ?? ""
      apkURL = o["apkUrl"] as? String ?? ""
    } catch {
      versionLine = "版本查询失败：\(error.localizedDescription)"
    }
  }

  var body: some View {
    ScrollView {
      VStack(spacing: 12) {
        hqdCard(VStack(alignment: .leading, spacing: 8) {
          hqdTitle("大明分身（iOS 说明）")
          hqdSub("实话说：iPhone 上做不了安卓那种任意 App 多开。iOS 没有工作资料、没有应用虚拟化，每个 App 都在自己的沙盒里，系统不允许一个 App 把另一个 App 克隆出第二份来跑。所以大明分身的 iOS 版不存在，硬做也过不了系统这一关。")
          hqdSub("能替代的是总部里的网页容器隔离槽位：每个槽位一份独立的网页数据（Cookie、登录态互不串），多账号切换的效果接近分身，但只限能在网页里用的服务。")
        })
        hqdCard(VStack(alignment: .leading, spacing: 8) {
          hqdTitle("替代用法（都在总部里）")
          hqdSub("1. Muse 切号：回总部首页点 Muse 切号，27 个姐妹槽位各自隔离登录，点谁切谁，不串号。")
          hqdSub("2. 其他网页服务：总部里新增自定义空间填网址，同样是隔离容器打开。")
          hqdSub("原生 App（微信、抖音这类）想双开，iOS 只能靠官方自己支持多账号切换，或再用一台安卓机装大明分身。")
        })
        hqdCard(VStack(alignment: .leading, spacing: 8) {
          hqdTitle("安卓版大明分身")
          hqdSub(versionLine)
          if !changelog.isEmpty { hqdSub(changelog) }
          HStack(spacing: 10) {
            hqdBtn("重新查询") { Task { await loadVersion() } }
            if !apkURL.isEmpty {
              hqdBtn("打开安卓下载地址") {
                // 服务端下发地址只认自家 https 域，不跳任意链接
                if let u = URL(string: apkURL), u.scheme == "https",
                   let h = u.host?.lowercased(), h == "vi.gs" || h.hasSuffix(".vi.gs") {
                  openURL(u)
                } else {
                  versionLine = "安卓下载地址不在自家域名内，已拦截不打开：\(apkURL)"
                }
              }
            }
          }
          hqdSub("安卓包只能装安卓机，iPhone 点开也装不了，这里只是给你看最新版本号。")
        })
      }
      .padding(14)
    }
    .task { await loadVersion() }
  }
}

// MARK: - 4. 沐葵遥控手（iOS 说明面板）
// 遥控手是安卓无障碍服务（鲸探切号等），iOS 无无障碍遥控能力、不能在本机
// 复刻自动切号；面板只做状态核实与入口，不嵌管理员密钥、不发遥控指令。
struct HQRemoteHandPage: View {
  @Environment(\.openURL) private var openURL
  @State private var relayText = "中继状态未查"
  @State private var checking = false
  func checkRelay() async {
    checking = true; defer { checking = false }
    guard let u = URL(string: "https://daming-remote-hand.daming-w.workers.dev/hand") else { return }
    var req = URLRequest(url: u); req.timeoutInterval = 10
    do {
      let (d, resp) = try await URLSession.shared.data(for: req)
      let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
      let body = String(data: d, encoding: .utf8) ?? ""
      relayText = (code == 200 && body.contains("\"ok\":true"))
        ? "中继在线（探活 ok）" : "中继异常（HTTP \(code)）"
    } catch {
      relayText = "中继探活失败：" + error.localizedDescription
    }
  }
  var body: some View {
    ScrollView {
      VStack(spacing: 12) {
        hqdCard(VStack(alignment: .leading, spacing: 8) {
          hqdTitle("沐葵遥控手（iOS 说明）")
          hqdSub("实话说：遥控手靠安卓无障碍服务点按/填字（鲸探账号切换等），iPhone 没有这个能力，总部 iOS 版做不了原生自动切号，也不能遥控安卓机。切号在 iOS 走总部「Muse切号」隔离槽位手动切换。")
          hqdSub("安卓端现行 v0.8（源码已入私有仓）：白名单客户端可编辑、通用 type_text（仅白名单 App 聚焦框，敏感框拒绝）。type_text 已部署线上中继（2027-01-02 管理员探针实测：假设备返回 device not claimed，类型已被接受；此前线上旧版返回 bad type，已部署 v0.8 worker 修复）。")
          hqdSub("坐标口径：指令用安卓机原图坐标；切换脚本按华为 P50 Pro 原图 1228x2700 实测校准，退出登录点位 y=1802；全仓无 2000 高口径出处，换机型须按新机原图重校，iOS 侧无坐标可改。")
          hqdSub("备注口径：账号只回报备注名+尾号，密码只存安卓机本机，不进总部、不进聊天。")
        })
        hqdCard(VStack(alignment: .leading, spacing: 8) {
          hqdTitle("中继状态")
          hqdSub(relayText)
          HStack(spacing: 10) {
            hqdBtn(checking ? "探活中…" : "探活中继") { Task { await checkRelay() } }
            hqdBtn("打开 Muse 发布页") {
              if let u = URL(string: "https://muse.vi.gs/#remote-hand") { openURL(u) }
            }
          }
          hqdSub("探活只查中继是否在线，不发遥控指令、不需要也不保存管理员密钥。")
        })
      }
      .padding(14)
    }
    .task { await checkRelay() }
  }
}
