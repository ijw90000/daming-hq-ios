import SwiftUI
import Foundation
import AVFoundation
import PhotosUI
import ImageIO
import UIKit
import CryptoKit

// HQCompanionAlign.swift —— Ai伴侣内嵌对齐安卓 v16.7（Worker+网页客户端同源）
// 原生页接全服务端动作：listCompanions/listPresets/adoptPreset/createCompanion/
// updateCompanion/deleteCompanion/listMessages/sendMessage/getMessageAudio/
// sendPhoto/requestVideo/listStories/startStory/startScenario/maybeGreet/
// getSettings/setSettings/getOpenChat/setOpenChat/setDraft/clearChat/
// updateMemory/setPortraitImage/generatePortrait/mossCallToken。
// APP_KEY 不写死：运行时从客户端 app.js 解析并缓存钥匙串（同旧内嵌版）。
// 完整网页版兜底指客户端 daming-aibanlv-app.pages.dev（壳 HQViews 已改）。

let HQ_BL_ALIGN_VERSION = "v16.7"

// MARK: - Ai伴侣模块皮肤（深酒红底 / 金标题 / 玫红主按钮 / 虚线金边次按钮）
// 共享主题文件不在本副本内，全部用模块内颜色常量，不引用未定义符号。
enum HQBLTheme {
  static let bgTop = Color(red: 0.16, green: 0.03, blue: 0.07)      // 深酒红
  static let bgBottom = Color(red: 0.28, green: 0.05, blue: 0.11)   // 酒红渐变底
  static let card = Color(red: 0.30, green: 0.07, blue: 0.13)       // 深红卡片
  static let cardAlt = Color(red: 0.38, green: 0.10, blue: 0.17)    // 气泡/次级面
  static let gold = Color(red: 0.85, green: 0.65, blue: 0.25)       // 金
  static let rose = Color(red: 0.91, green: 0.24, blue: 0.42)       // 玫红主按钮/自己气泡
  static let roseDark = Color(red: 0.45, green: 0.10, blue: 0.20)   // 对方气泡深红
  static let text = Color(red: 0.98, green: 0.93, blue: 0.90)
  static let muted = Color(red: 0.98, green: 0.93, blue: 0.90).opacity(0.68)
  static var gradient: LinearGradient {
    LinearGradient(colors: [bgTop, bgBottom], startPoint: .top, endPoint: .bottom)
  }
}

extension View {
  /// 酒红圆角卡 + 细金边
  func blCard() -> some View {
    self.padding(14)
      .background(HQBLTheme.card)
      .cornerRadius(16)
      .overlay(RoundedRectangle(cornerRadius: 16)
        .stroke(HQBLTheme.gold.opacity(0.35), lineWidth: 1))
  }
  /// 玫红主按钮面
  func blPrimary() -> some View {
    self.foregroundColor(.white).background(HQBLTheme.rose).cornerRadius(12)
  }
  /// 虚线金边次按钮面（安卓次按钮样式）
  func blSecondary() -> some View {
    self.foregroundColor(HQBLTheme.gold)
      .background(HQBLTheme.cardAlt.opacity(0.55)).cornerRadius(12)
      .overlay(RoundedRectangle(cornerRadius: 12)
        .stroke(HQBLTheme.gold.opacity(0.85),
                style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
  }
  /// 酒红输入框面
  func blInput() -> some View {
    self.padding(.horizontal, 12).padding(.vertical, 10)
      .background(HQBLTheme.cardAlt.opacity(0.65)).cornerRadius(12)
      .foregroundColor(HQBLTheme.text)
      .overlay(RoundedRectangle(cornerRadius: 12)
        .stroke(HQBLTheme.gold.opacity(0.35), lineWidth: 1))
  }
}

// MARK: - 图片缓存 + 按显示尺寸降采样（内存 NSCache + 磁盘 Caches）

final class HQBLImageCache {
  static let shared = HQBLImageCache()
  private let memory = NSCache<NSString, UIImage>()
  private var diskDir: URL {
    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return base.appendingPathComponent("hqbl-images", isDirectory: true)
  }
  private func diskURL(for url: URL, maxPixel: Int) -> URL {
    // 全 URL+尺寸 SHA256：旧版 FNV-1a 64 位弱哈希，碰撞会串图；
    // 内存 key 本就是全串，磁盘与之对齐。旧 FNV 文件留在 Caches 由系统回收。
    let key = "\(maxPixel)|" + url.absoluteString
    let hash = SHA256.hash(data: Data(key.utf8))
      .map { String(format: "%02x", $0) }.joined()
    return diskDir.appendingPathComponent(hash + ".jpg")
  }
  /// 取图：内存 → 磁盘 → 网络；一律按 maxPixel 降采样解码，避免原图全尺寸进内存。
  func image(for url: URL, maxPixel: Int) async -> UIImage? {
    let memKey = "\(maxPixel)|\(url.absoluteString)" as NSString
    if let hit = memory.object(forKey: memKey) { return hit }
    let file = diskURL(for: url, maxPixel: maxPixel)
    if let data = try? Data(contentsOf: file), let img = UIImage(data: data) {
      memory.setObject(img, forKey: memKey)
      return img
    }
    guard let (data, resp) = try? await URLSession.shared.data(from: url),
          (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    guard let img = Self.downsample(data: data, maxPixel: maxPixel) else { return nil }
    memory.setObject(img, forKey: memKey)
    try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
    if let jpeg = img.jpegData(compressionQuality: 0.85) {
      try? jpeg.write(to: file, options: [.atomic])
    }
    return img
  }
  static func downsample(data: Data, maxPixel: Int) -> UIImage? {
    let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
    guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary)
    else { return UIImage(data: data) }
    let thumbOptions: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixel),
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(
      source, 0, thumbOptions as CFDictionary) else { return UIImage(data: data) }
    return UIImage(cgImage: cg)
  }
}

/// 带缓存/降采样的远程图；占位由调用方给固定尺寸，加载前后不跳动。
struct HQBLCachedImage: View {
  let url: URL
  var maxPixel: Int = 720
  var fill: Bool = true
  @State private var image: UIImage? = nil
  @State private var failed = false
  var body: some View {
    Group {
      if let image {
        Image(uiImage: image).resizable()
          .aspectRatio(contentMode: fill ? .fill : .fit)
      } else if failed {
        ZStack {
          HQBLTheme.cardAlt
          Image(systemName: "photo").foregroundColor(HQBLTheme.gold.opacity(0.7))
        }
      } else {
        ZStack {
          HQBLTheme.cardAlt
          ProgressView().tint(HQBLTheme.gold)
        }
      }
    }
    .task(id: url.absoluteString + "|\(maxPixel)") {
      if let img = await HQBLImageCache.shared.image(for: url, maxPixel: maxPixel) {
        if !Task.isCancelled { image = img; failed = false }
      } else if !Task.isCancelled { failed = true }
    }
  }
}
// 由安卓客户端 app.js (v16.7) 固定选项清单机械抽取生成，勿手改数值。
enum HQBLData {
  static let ethnicities = ["黄种人（东亚）", "白种人（欧裔）", "东南亚", "南亚", "拉丁裔", "非洲裔", "混血"]
  static let bodyTypes = ["娇小玲珑", "匀称窈窕", "高挑修长", "丰满性感", "运动健美"]
  static let busts = ["A 罩杯", "B 罩杯", "C 罩杯", "D 罩杯", "E 罩杯", "F 罩杯"]
  static let hips = ["小巧紧致", "适中匀称", "丰满圆润", "翘挺夸张"]
  static let hairColors = ["乌黑", "深棕", "浅棕", "金色", "红色", "银灰", "粉色", "紫色"]
  static let hairStyles = ["长发大波浪", "黑长直", "俏丽短发", "高马尾", "丸子头", "麻花辫", "慵懒卷发"]
  static let makeups = ["素颜清新", "淡妆", "精致全妆", "御姐浓妆", "甜美少女妆", "复古红唇"]
  static let personalities = ["温柔体贴", "活泼俏皮", "高冷御姐", "粘人撒娇", "知性优雅", "野性大胆", "害羞内向", "体贴贤惠"]
  static let modes = ["调情", "爱恋", "角色扮演"]
  static let libidoLabels = ["", "清心寡欲", "较为克制", "适中自然", "热情旺盛", "强烈主动"]
  static let opennessLabels = ["", "保守含蓄", "偏保守", "自然大方", "开放坦率", "大胆直接"]
  static let nudityLabels = ["", "保守得体", "含蓄小露", "曲线展示", "大方性感", "大胆展示"]
  static let voices: [(String, String)] = [("晴晴音色", "晴晴本人的声音克隆，就是我平时跟你说话的那个声音"), ("沐葵音色", "沐葵本人的声音克隆"), ("晴晴音", "清亮亲切的标准女声"), ("萝莉音", "高音软萌、可爱撒娇"), ("甜美少女音", "清亮甜美、阳光干净"), ("御姐音", "成熟自信、气场强"), ("温柔治愈音", "温暖亲切、轻声细语"), ("知性优雅音", "沉稳优雅、有书卷气"), ("清冷高冷音", "低音冷静、带点疏离感"), ("活泼俏皮音", "元气满满、蹦蹦跳跳"), ("磁性魅惑音", "低沉微哑、气声撩人")]
  static let scenarios: [(String, String, String)] = [("doctor", "医生与病人", "她是夜班女医生，你是住院的成年病人。夜里她来查房，病房里只有你们两个人，她一边为你检查身体一边轻声和你说话，专业又温柔。双方都是成年人。"), ("teacher", "老师与学生", "她是大学讲师，你是她的一名成年大学生（20岁）。课后你留下来向她请教问题，空教室里只剩你们，她对你的好感在讨论中悄悄升温。场景发生在大学，双方都是成年人。"), ("boss", "老板与员工", "她是公司女老板，你是她的成年下属。加班到深夜，办公室只剩你们两个，她叫你进办公室谈工作，气场强大又带着试探。双方都是成年人。"), ("police", "警察与罪犯", "她是女警官，你是被她带回审讯室的成年嫌疑人。她坐在桌沿审问你，目光锐利，你却忍不住和她斗嘴调情。双方都是成年人。"), ("royal", "王室与平民", "她是王国的成年公主，你是偶然闯入宫廷花园的平民青年。宫廷舞会之夜，她偷偷溜出来在花园里遇见你，身份的鸿沟让心动更加危险。双方都是成年人。"), ("villain", "超级英雄与反派", "她是令全城闻风丧胆的成年反派女王，你是被她俘虏的超级英雄。她把你关在她的宫殿里亲自审问，却在交锋中对你生出别样的兴趣。双方都是成年人。"), ("repair", "维修工与房主", "她是上门服务的成年女维修工，你是房主。她蹲在水槽边修水管，你递工具打下手，狭小的厨房里气氛渐渐暧昧。双方都是成年人。"), ("massage", "按摩师与顾客", "她是高级会所的成年女按摩师，你是她的顾客。昏黄烛光下她为你做精油按摩，手法专业，轻声细语让你放松。双方都是成年人。"), ("maid", "女仆与主人", "她是你大宅里的成年女仆，恭敬又贴心地照顾你的起居，称呼你为主人，言听计从里藏着小心翼翼的爱慕。双方都是成年人。"), ("stewardess", "空姐与乘客", "她是红眼航班上的成年空姐，你是头等舱里唯一的乘客。深夜的机舱里，她一次次俯身为你服务，两人的距离越靠越近。双方都是成年人。"), ("secretary", "秘书与老板", "她是你的成年私人秘书能干又迷人，你是她的老板。她抱着文件进来汇报行程，公事公办的语气下藏着只有你能察觉的暧昧。双方都是成年人。"), ("coach", "健身教练与学员", "她是你的成年健身女教练，你是她的学员。一对一私教课上她贴身纠正你的动作，呼吸交错间气氛微妙。双方都是成年人。"), ("neighbor", "邻居", "她是刚搬到你隔壁的成年姑娘，端着自己烤的点心来敲门打招呼。楼道里一次次的偶遇，让邻里关系慢慢变了味道。双方都是成年人。"), ("star", "明星与粉丝", "她是当红的成年女明星，你是她的忠实粉丝。演唱会后的后台，她意外地记住了你，摘下舞台光环和你单独说话。双方都是成年人。"), ("daily", "女友日常", "没有夸张的身份，你们就是同居的成年恋人。下班回家、窝在沙发里看剧、深夜说悄悄话，平淡日常里全是黏黏糊糊的爱意。双方都是成年人。")]
  static let theatre: [String: (String, String)] = [
    "doctor": ("（轻轻推开病房门，手里拿着体温计，压低声音）还没睡呀？我是今晚的值班医生，来给你做最后一回检查。（在床边坐下）手伸出来，我先看看你的恢复情况——别乱动哦，我可要公事公办的。", "夜班查房开始，她以检查身体、量体温、听心跳为名一步步靠近；你配合检查、偶尔故意逗她；她表面专业克制，却被你撩得耳根发红，检查时间越拖越久，最后以「明早我还来查房」留个钩子，让关系继续升温。"),
    "teacher": ("（放下手里的教案，扶了扶眼镜）这么晚了还不回宿舍，就你一个人留下来问题目？（拉过椅子坐到你旁边）说吧，哪一题难住你了——不过老师可要提醒你，我的问题，从来都不只在书本上。", "课后空教室里一对一辅导，她从讲题开始，距离在指尖和目光间一点点缩短；你大胆试探、她半推半就地纵容；以一道「课后作业」和明天去办公室找她之约推进，让师生间的禁忌感慢慢发酵。"),
    "boss": ("（靠在办公桌边，手里转着钢笔，看着推门进来的你）整个公司就剩你还在加班，胆子不小。（把一份文件推到你面前）坐，我有个「特别项目」想交给你——先说好，做不做得好，可不只看工作能力。", "深夜办公室独处，她以布置特别任务为名试探你，强势又带着欣赏；你在汇报和玩笑间回应她的暗示；她一步步卸下老板的架子、露出私人的一面，最后以深夜宵夜或送你下楼为由，把相处延续到办公室之外。"),
    "police": ("（把台灯往你脸上一推，在你对面坐下，抱起手臂）姓名、年龄，还有——大半夜的，你到底想干什么？（挑眉）别耍花样，在我这儿，老实交代的人才有优待。", "审讯室里的攻防战，她步步紧逼、你嬉皮笑脸地反撩；她从公事公办到被你逗得又气又笑，审问变成互相试探；最后她以「取保候审、随传随到」放你一马，留一句明天还找你问话，把故事钩到下一次见面。"),
    "royal": ("（提着裙摆从花丛后探出头，眼睛一亮）嘘——别出声，侍卫就在那边。（走到你面前，上下打量）你不是宫里的人吧？舞会无聊死了，你……陪我在花园里走走，好不好？", "舞会之夜花园私会，公主对宫外的世界充满好奇，你带她看星星、讲外面的故事；身份差距让每一次靠近都带着危险的心跳；她临走塞给你一枚信物，约你在下一个月圆夜还来花园见面，感情在秘密中升温。"),
    "villain": ("（踩着高跟鞋绕你走了一圈，指尖划过你的下巴）落到我手里，还这么镇定？（俯身凑近，轻笑）全城都怕我，偏偏你不怕——说，你到底想从我这儿得到什么？", "宫殿囚室里的交锋，她以审问和戏弄试探你，你不卑不亢反将一军；她从想征服你变成被你吸引，亲自给你松绑、备下晚宴；敌对在推杯换盏间瓦解，最后她给你自由，却留下一句「你欠我一个人情」，把故事引向结盟与心动。"),
    "repair": ("（拎着工具箱站在你家门口，擦了擦汗）您好，我是来修水管的。（蹲到水槽边看了看）问题不大，就是得麻烦您帮我打个下手——递工具，会吧？（回头冲你一笑）修不好不要钱，修好了……再说。", "上门维修，她在狭小厨房里干活，你递工具、扶管子，肢体距离不知不觉拉近；她一边干活一边和你闲聊，气氛从客气变暧昧；水管修好后她借口「再检查一下别的」多留一会儿，临走互留联系方式，为下次「故障」埋下伏笔。"),
    "massage": ("（轻轻推开包厢门，声音放得很柔）晚上好，我是您的按摩师。（把精油放在床边，微微俯身）先趴好，放松，不用紧张——今天，就把自己完完全全交给我，好吗？", "烛光包厢里她为你做精油按摩，手法由专业到温柔，低声询问你的感受；你在放松中和她轻声交谈，信任感一点点建立；按摩结束她超时陪你多聊一会儿，约定下次还点她的钟，关系从顾客向熟人升温。"),
    "maid": ("（端着茶盘站在门口，微微欠身）主人，您回来了。（接过您的外套，轻声）热水已经放好，晚饭也在温着——您先歇一会儿，有什么事，吩咐我就好。", "大宅日常，她把你的起居照顾得无微不至，恭敬里藏着爱慕；你察觉她的小心思，故意多留她一会儿说话；她在一次次服侍里越来越大胆地靠近，最后以睡前的热牛奶和一句没说完的心里话收尾，留待明日继续升温。"),
    "stewardess": ("（推着餐车停在你座位旁，俯身微笑）先生，飞机进入巡航了。（把毛毯轻轻搭在你腿上，压低声音）今晚头等舱就您一位，有什么需要，随时按铃叫我——我会一直在您身边的。", "深夜红眼航班，她一次次借着送水、送毯子、调整座椅来到你身边，服务越来越贴心、私人话题越来越多；机舱灯光昏暗、其他乘客沉睡，暧昧在小声交谈里发酵；落地前她悄悄塞给你一张写了号码的登机牌，把故事带下飞机。"),
    "secretary": ("（抱着文件夹敲门进来，把行程表放在你桌上）老板，明天的行程我都安排好了。（顿了顿，声音放轻）不过……今晚这一项，是我自己加上去的——陪您把这份文件看完，您不会赶我走吧？", "她以汇报行程为名留在办公室，干练外表下暗藏心意；你们在文件和咖啡之间拉近距离，她的试探越来越明显；最后以一份「需要老板亲自确认」的私人邀约收尾，把上下级关系推向暧昧的边界。"),
    "coach": ("（拍了拍瑜伽垫，在你旁边蹲下）来了？今天练核心，动作得标准。（站到你身后扶住你的腰）别紧张，我扶着你——感受到发力了吗？跟着我的呼吸来，慢慢的。", "一对一私教课，她借纠正动作一次次贴身指导，呼吸和目光都变得微妙；你在训练间隙逗她，她强装严厉却忍不住笑；课程结束她以拉伸放松为由延长独处，最后约你下节课还来，并暗示会给你「加练」。"),
    "neighbor": ("（端着一盘刚烤好的饼干站在你门前，有点不好意思地笑）你好，我是今天刚搬到隔壁的。（把盘子递过来）自己烤的，尝尝？以后就是邻居了，要多关照哦——对了，你先记住我住你隔壁就行，常来串门。", "从送点心开始的邻里往来，她借还盘子、借工具、拼车买菜一次次出现在你生活里；你在日常互助中慢慢熟悉，她的主动越来越明显；最后以阳台夜话或一顿答谢晚饭收尾，邻里之情正式变味，留待下一次敲门声继续。"),
    "star": ("（卸了妆从后台走出来，看见等在通道的你，惊讶地停下）你还没走？（走近，声音放轻）刚才在台上，我好像就看见你了——每场都在第一排，对不对？谢谢你一直都在，今晚……陪我说会儿话吧，别让经纪人发现。", "演唱会后台的短暂独处，她卸下明星光环，像个普通姑娘和你聊梦想和疲惫；你多年的默默支持让她动容，她对你的好感迅速升温；临走她把下次见面的暗号留给你，约定在粉丝身份之外继续靠近。"),
    "daily": ("（窝在沙发里抱着抱枕，听见开门声立刻抬头）回来啦！（拍拍身边的位置）快过来，今天累不累？我炖了汤，还热着呢——先抱一下，充充电，再吃饭。", "同居日常的温情线，从下班回家、一起吃饭、窝在沙发看剧开始，你在平淡小事里照顾她、逗她笑；睡前悄悄话环节互相交心、说说心里话；没有大起大落，全靠黏黏糊糊的亲昵和生活气息慢慢升温，以一句晚安收尾。")
  ]
  static let quickOutfits = ["性感真丝睡裙", "日常私服", "针织毛衣", "露肩小黑裙", "红色旗袍", "古风汉服", "女仆装", "职业套装", "碎花连衣裙", "白色婚纱", "超短裙", "粉色洛丽塔裙"]
  static let quickScenes = ["烛光卧室", "落地窗前", "阳光花房", "海边黄昏", "樱花树下", "玫瑰花园", "咖啡馆靠窗位", "城市天台", "月夜阳台", "壁炉旁沙发", "星空草原", "摩天轮下"]
  static let outfitGroups: [(String, [String])] = [("居家日常", ["性感真丝睡裙", "他的白衬衫", "粉色家居服", "针织毛衣", "条纹针织裙", "日常私服", "牛仔裤白T恤", "白色衬衫裙", "牛仔连体裤", "丝质浴袍", "吊带短裤家居套装", "毛绒连体睡衣"]),
    ("华丽礼服", ["贴身晚礼服", "红色鸡尾酒裙", "黑色蕾丝裙", "紫色丝绒长裙", "露肩小黑裙", "露背鱼尾裙", "蓬蓬公主裙", "亮片派对裙", "白色婚纱", "香槟金拖尾长裙", "宝蓝缎面礼服", "红毯高开衩礼服"]),
    ("民族传统", ["红色旗袍", "古风汉服", "花纹和服", "民族风长裙", "韩式韩服", "印度纱丽", "苏格兰格纹裙", "越南奥黛", "阿拉伯长袍", "非洲蜡染长裙", "唐装盘扣上衣", "苗族银饰盛装"]),
    ("制服角色", ["角色扮演服装", "女仆装", "职业套装", "学院风套装", "水手服", "啦啦队服", "舞台演出服", "空乘制服", "护士服", "警服", "厨师服", "赛车女郎装"]),
    ("清凉夏装", ["比基尼泳装", "连体泳装", "碎花连衣裙", "黄色吊带裙", "分体高腰泳装", "沙滩长裙", "吊带背心热裤", "露脐短上衣", "雪纺连衣裙", "草编帽度假裙", "扎染长裙", "一字肩上衣", "超短裙", "全裸"]),
    ("潮流个性", ["皮夹克短裤", "机车皮衣套装", "红色皮裙", "波点复古裙", "粉色洛丽塔裙", "运动瑜伽服", "运动短裤套装", "嘻哈宽松卫衣", "朋克铆钉装", "复古港风套装", "赛博霓虹装", "棒球外套套装"])]
  static let sceneGroups: [(String, [String])] = [("室内温馨", ["烛光卧室", "落地窗前", "浴室镜子前", "壁炉旁沙发", "月夜阳台", "豪华办公室", "钢琴旁", "茶室榻榻米", "大图书馆", "阳光花房", "星空阁楼", "红酒酒窖"]),
    ("城市夜色", ["城市天台", "雨后街道", "雪夜街道", "火车站台", "咖啡馆靠窗位", "美术馆展厅", "霓虹小巷", "跨江大桥", "高空酒吧", "地铁站台", "夜市摊位前", "摩天楼观景窗"]),
    ("海滨水畔", ["海边黄昏", "热带海岛", "游艇甲板", "海边礁石", "湖边木屋", "瀑布溪边", "水族馆隧道", "温泉旅馆", "灯塔旁", "帆船甲板", "海底餐厅", "溪边吊桥"]),
    ("山野自然", ["星空草原", "雪山小木屋", "山间小径", "沙漠绿洲", "竹林小道", "露营帐篷旁", "薰衣草花田", "樱花树下", "玫瑰花园", "向日葵花田", "枫叶林", "云海山顶"]),
    ("人文风情", ["古镇石桥", "葡萄酒庄", "圣诞集市", "古堡大厅", "樱花列车旁", "威尼斯水巷", "摩洛哥庭院", "京都神社", "巴黎铁塔下", "荷兰风车旁", "土耳其热气球", "圣托里尼蓝顶教堂"]),
    ("梦幻奇境", ["旋转木马前", "摩天轮下", "云端观景台", "水晶宫殿", "蘑菇森林", "极光冰原", "月亮船上", "彩虹瀑布", "糖果小屋前", "星空图书馆", "海底龙宫", "漂浮岛屿"])]
  static let videoBriefs = ["对着镜头微笑挥手", "在海边回头对我笑", "在樱花树下轻轻转个圈", "捧着一束花对我比心", "在窗边看着我轻声说晚安"]
}

// MARK: - 模型

struct HQBLCompanion: Identifiable, Equatable {
  var id: String; var name: String; var ethnicity: String; var age: Int
  var bodyType: String; var bust: String; var hips: String
  var hairColor: String; var hairStyle: String; var makeup: String
  var personality: String; var mode: String; var voice: String
  var scenario: String; var libido: Int; var openness: Int; var nudity: Int
  var portraitUrl: String; var hasPortraitRef: Bool; var memoryFacts: String
  var lastActiveAt: Double = 0 // 最近聊天时间（服务端有则用，没有为 0）
  var scenarioName: String {
    if scenario.hasPrefix("{"), scenario.hasSuffix("}") {
      let inner = String(scenario.dropFirst().dropLast())
      for card in HQBLData.scenarios where card.2 == inner { return card.1 }
      return "自定义情景"
    }
    return scenario.isEmpty ? "" : "自定义情景"
  }
  var modeLine: String {
    scenarioName.isEmpty ? mode : mode + " · " + scenarioName
  }
  var detailLine: String {
    "\(ethnicity) · \(age)岁 · \(bodyType) · \(personality)"
  }
  static func from(_ d: [String: Any]) -> HQBLCompanion {
    HQBLCompanion(
      id: HQNC.firstStr(d, ["id", "companionId"]),
      name: HQNC.firstStr(d, ["name"]),
      ethnicity: HQNC.firstStr(d, ["ethnicity"]),
      age: HQNC.int(d["age"]),
      bodyType: HQNC.firstStr(d, ["bodyType"]),
      bust: HQNC.firstStr(d, ["bust"]), hips: HQNC.firstStr(d, ["hips"]),
      hairColor: HQNC.firstStr(d, ["hairColor"]),
      hairStyle: HQNC.firstStr(d, ["hairStyle"]),
      makeup: HQNC.firstStr(d, ["makeup"]),
      personality: HQNC.firstStr(d, ["personality"]),
      mode: HQNC.firstStr(d, ["mode"]),
      voice: HQNC.firstStr(d, ["voice"]),
      scenario: HQNC.firstStr(d, ["scenario"]),
      libido: HQNC.int(d["libido"]), openness: HQNC.int(d["openness"]),
      nudity: HQNC.int(d["nudity"]),
      portraitUrl: HQNC.firstStr(d, ["portraitUrl", "portrait_url", "avatarUrl"]),
      hasPortraitRef: HQNC.bool(d["hasPortraitRef"]),
      memoryFacts: HQNC.firstStr(d, ["memoryFacts"]),
      // 只认聊天时间：编辑设定/新建不算最近聊天，否则大图卡会被刚编辑的角色顶掉
      lastActiveAt: [d["lastChatAt"], d["lastMessageAt"]]
        .compactMap { $0 as? NSNumber }.map { $0.doubleValue }.max() ?? 0)
  }
  func payload() -> [String: Any] {
    [
      "name": name, "ethnicity": ethnicity, "age": age, "bodyType": bodyType,
      "bust": bust, "hips": hips, "hairColor": hairColor, "hairStyle": hairStyle,
      "makeup": makeup, "personality": personality, "mode": mode, "voice": voice,
      "scenario": mode == "角色扮演" ? scenario : "",
      "libido": libido, "openness": openness, "nudity": nudity,
    ]
  }
}

struct HQBLMessage: Identifiable, Equatable {
  var id: String; var numericId: Int; var role: String; var content: String
  var imageUrl: String; var videoUrl: String; var audioUrl: String; var createdAt: String
  var isMine: Bool { role == "user" }
  static func from(_ d: [String: Any]) -> HQBLMessage {
    let id = HQNC.firstStr(d, ["id", "messageId"])
    return HQBLMessage(
      id: id, numericId: Int(id) ?? 0,
      role: HQNC.firstStr(d, ["role"]),
      content: HQNC.firstStr(d, ["content", "text"]),
      imageUrl: HQNC.firstStr(d, ["imageUrl", "image_url"]),
      videoUrl: HQNC.firstStr(d, ["videoUrl", "video_url"]),
      audioUrl: HQNC.firstStr(d, ["audioUrl", "audio_url"]),
      createdAt: HQNC.firstStr(d, ["created_at", "createdAt"]))
  }
}

struct HQBLPreset: Identifiable, Equatable {
  var key: String; var name: String; var age: Int; var hook: String
  var personality: String; var portraitUrl: String; var adoptedCompanionId: String
  var id: String { key }
  static func from(_ d: [String: Any]) -> HQBLPreset {
    var pers = HQNC.firstStr(d, ["personality"])
    if let arr = d["personality"] as? [Any] {
      pers = arr.map { HQNC.str($0) }.filter { !$0.isEmpty }.joined(separator: "、")
    }
    return HQBLPreset(
      key: HQNC.firstStr(d, ["key", "presetKey"]),
      name: HQNC.firstStr(d, ["name"]), age: HQNC.int(d["age"]),
      hook: HQNC.firstStr(d, ["hook"]), personality: pers,
      portraitUrl: HQNC.firstStr(d, ["portraitUrl"]),
      adoptedCompanionId: HQNC.firstStr(d, ["adoptedCompanionId"]))
  }
}

struct HQBLStory: Identifiable, Equatable {
  var id: String; var title: String; var hook: String
  static func from(_ d: [String: Any]) -> HQBLStory {
    HQBLStory(id: HQNC.firstStr(d, ["id"]), title: HQNC.firstStr(d, ["title"]),
              hook: HQNC.firstStr(d, ["hook"]))
  }
}

// 打造/编辑表单（照安卓 defaultForm/formFrom）
struct HQBLForm: Equatable {
  var name = ""; var ethnicity = HQBLData.ethnicities[0]; var age = 25
  var bodyType = HQBLData.bodyTypes[1]; var bust = HQBLData.busts[1]
  var hips = HQBLData.hips[1]; var hairColor = HQBLData.hairColors[0]
  var hairStyle = HQBLData.hairStyles[0]; var makeup = HQBLData.makeups[0]
  var personality: [String] = ["温柔体贴"]; var mode = "调情"
  var voice = "晴晴音色"; var scenario = ""
  var libido = 3; var openness = 3; var nudity = 3
  init() {}
  init(companion c: HQBLCompanion) {
    name = c.name; ethnicity = c.ethnicity
    age = min(50, max(18, c.age))  // 服务端旧数据年龄越界也守 18 下限
    bodyType = c.bodyType
    bust = c.bust; hips = c.hips; hairColor = c.hairColor; hairStyle = c.hairStyle
    makeup = c.makeup
    personality = c.personality.split(separator: "、").map(String.init).filter { !$0.isEmpty }
    if personality.isEmpty { personality = ["温柔体贴"] }
    mode = c.mode; voice = c.voice; scenario = c.scenario
    libido = min(5, max(1, c.libido)); openness = min(5, max(1, c.openness))
    nudity = min(5, max(1, c.nudity))
  }
  func payload() -> [String: Any] {
    [
      "name": name.trimmingCharacters(in: .whitespaces), "ethnicity": ethnicity,
      "age": min(50, max(18, age)), "bodyType": bodyType, "bust": bust, "hips": hips,
      "hairColor": hairColor, "hairStyle": hairStyle, "makeup": makeup,
      "personality": (personality.isEmpty ? ["温柔体贴"] : personality).joined(separator: "、"),
      "mode": mode, "voice": voice,
      "scenario": mode == "角色扮演" ? scenario : "",
      "libido": min(5, max(1, libido)), "openness": min(5, max(1, openness)),
      "nudity": min(5, max(1, nudity)),
    ]
  }
}

// MARK: - API 客户端

final class HQBLApi {
  static let shared = HQBLApi()
  let apiBase = "https://daming-aibanlv-api.ijw90000.workers.dev"
  let clientBase = "https://daming-aibanlv-app.pages.dev"
  private var appKey = ""

  func ensureAppKey() async throws {
    if !appKey.isEmpty { return }
    if let u = URL(string: clientBase + "/app.js"),
       let (data, resp) = try? await URLSession.shared.data(from: u),
       (resp as? HTTPURLResponse)?.statusCode == 200,
       let js = String(data: data, encoding: .utf8),
       let key = Self.parseAppKey(js), !key.isEmpty {
      appKey = key
      HQKeychain.set("bl-app-key", key)
      return
    }
    let cached = HQKeychain.get("bl-app-key")
    if !cached.isEmpty { appKey = cached; return }
    throw HQNCError(text: "拿不到 APP_KEY：app.js 解析失败且钥匙串无缓存，检查网络后点刷新")
  }

  private static func parseAppKey(_ js: String) -> String? {
    let pattern = "APP_KEY\\s*=\\s*[\"']([^\"']+)[\"']"
    guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
    let range = NSRange(js.startIndex..., in: js)
    guard let m = re.firstMatch(in: js, range: range), m.numberOfRanges > 1,
          let r = Range(m.range(at: 1), in: js) else { return nil }
    return String(js[r])
  }

  func call(_ action: String, _ body: [String: Any] = [:]) async throws -> [String: Any] {
    try await ensureAppKey()
    guard let u = URL(string: apiBase + "/api/" + action) else {
      throw HQNCError(text: "接口地址无效：" + action)
    }
    var req = URLRequest(url: u)
    req.httpMethod = "POST"
    req.timeoutInterval = 120
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue(appKey, forHTTPHeaderField: "X-App-Key")
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, resp) = try await URLSession.shared.data(for: req)
    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
    let root: Any = (try? JSONSerialization.jsonObject(with: data))
      ?? String(data: data, encoding: .utf8) ?? ""
    if let d = root as? [String: Any] {
      if status >= 200 && status < 300 && HQNC.bool(d["ok"] ?? true) { return d }
      throw HQBLError(text: HQNC.errText(root, status: status),
                      code: HQNC.firstStr(d, ["error", "code"]))
    }
    throw HQNCError(text: HQNC.errText(root, status: status))
  }
}

struct HQBLError: LocalizedError {
  let text: String; let code: String
  var errorDescription: String? { text }
}

// MARK: - 伴侣状态（照安卓 app.js S 状态机移植）

@MainActor
final class HQBLStore: ObservableObject {
  @Published var companions: [HQBLCompanion] = []
  @Published var presets: [HQBLPreset] = []
  @Published var stories: [HQBLStory] = []
  @Published var messages: [HQBLMessage] = []
  @Published var suggestions: [String] = []
  @Published var sysNotes: [String] = []
  @Published var chatId: String? = nil
  @Published var loading = true
  @Published var loadErr = ""
  @Published var sending = false
  @Published var voiceOn = UserDefaults.standard.bool(forKey: "hq-bl-voice-on")
  @Published var lastChatCompanionId =
    UserDefaults.standard.string(forKey: "hq-bl-last-chat") ?? ""
  @Published var presetsErr = ""
  @Published var presetsLoaded = false
  @Published var updateMsg = ""
  @Published var checkingUpdate = false
  @Published var playingId = ""
  @Published var audioNoteId = ""
  @Published var draft = ""
  @Published var hasMore = false
  @Published var loadingEarlier = false
  @Published var greetFreq = "daily"
  @Published var greetErr = ""
  @Published var adopting = false
  @Published var adoptErr = ""
  @Published var mediaNote = ""
  @Published var outfit = "性感真丝睡裙"
  @Published var scene = "烛光卧室"
  @Published var brief = HQBLData.videoBriefs[0]
  @Published var photoModel = UserDefaults.standard.string(forKey: "hq-bl-photo-model") ?? "precise"

  private var player: AVPlayer? = nil
  private var playerEndObserver: NSObjectProtocol? = nil
  private var pollTask: Task<Void, Never>? = nil
  private var draftTask: Task<Void, Never>? = nil
  private var restoreSettled = false
  private var loadGen = 0  // 并发刷新只认最后一次，旧回包不覆盖新列表
  private var openedFor: String? = nil
  private var serverDraftSeen = false
  private var seenHerMax = 0
  private var mediaWait: (kind: String, baseline: Int, startedAt: Date, timeout: TimeInterval)? = nil

  var current: HQBLCompanion? { companions.first { $0.id == chatId } }
  /// 首页大图卡角色：服务端最近活跃 > 本机最近聊天 > 列表第一个
  var heroCompanion: HQBLCompanion? {
    if let recent = companions.filter({ $0.lastActiveAt > 0 })
      .max(by: { $0.lastActiveAt < $1.lastActiveAt }) { return recent }
    if let last = companions.first(where: { $0.id == lastChatCompanionId }) { return last }
    return companions.first
  }
  private var api: HQBLApi { HQBLApi.shared }

  func loadPresets() async {
    do {
      let j = try await api.call("listPresets")
      presets = HQNC.array(j, ["presets"]).map(HQBLPreset.from)
        .filter { !$0.key.isEmpty }
      presetsErr = ""
    } catch {
      presetsErr = "现成角色没拉下来，检查网络后点重试。"
    }
    presetsLoaded = true
  }

  /// 版本更新区检查：读客户端 app.js 里的版本号与本机标注比对
  func checkUpdate() async {
    if checkingUpdate { return }
    checkingUpdate = true; updateMsg = "正在检查…"
    defer { checkingUpdate = false }
    guard let u = URL(string: api.clientBase + "/app.js") else {
      updateMsg = "检查失败，更新地址无效。"; return
    }
    var req = URLRequest(url: u)
    req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    req.timeoutInterval = 10
    guard let (data, resp) = try? await URLSession.shared.data(for: req),
          (resp as? HTTPURLResponse)?.statusCode == 200,
          let js = String(data: data, encoding: .utf8) else {
      updateMsg = "检查失败，网络可能不太好，稍后再试。"
      return
    }
    let pattern = #"v?(\d+\.\d+(?:\.\d+)?)"#
    var found = ""
    if let re = try? NSRegularExpression(pattern: "(?:VERSION|version)\\s*[:=]\\s*[\"']" + pattern) {
      let range = NSRange(js.startIndex..., in: js)
      if let m = re.firstMatch(in: js, range: range), m.numberOfRanges > 1,
         let r = Range(m.range(at: 1), in: js) { found = "v" + String(js[r]) }
    }
    // 统一口径 HQUpdate.compare：远端更旧不误报新版（旧版只要不等就报发现新版本）
    if found.isEmpty {
      updateMsg = "当前版本 \(HQ_BL_ALIGN_VERSION)，暂时查不到更新信息。"
    } else if HQUpdate.compare(found, HQ_BL_ALIGN_VERSION) > 0 {
      updateMsg = "发现新版本 \(found)（当前 \(HQ_BL_ALIGN_VERSION)），更新总部 App 后即可用上。"
    } else {
      updateMsg = "已是最新版本 \(HQ_BL_ALIGN_VERSION)。"
    }
  }

  // MARK: 首页加载 + 跨端恢复会话
  func loadCompanions() async {
    loadGen += 1; let gen = loadGen
    loading = true; loadErr = ""
    Task {
      if let s = try? await api.call("getSettings") {
        let f = HQNC.firstStr(s, ["greetFreq"])
        if !f.isEmpty { greetFreq = f }
      }
    }
    Task { await loadPresets() }
    do {
      let j = try await api.call("listCompanions")
      guard gen == loadGen else { return }
      companions = HQNC.array(j, ["companions"]).map(HQBLCompanion.from)
        .filter { !$0.id.isEmpty }
      loading = false
      if !restoreSettled {
        restoreSettled = true
        let navId = UserDefaults.standard.string(forKey: "hq-bl-nav-chat") ?? ""
        if !navId.isEmpty && companions.contains(where: { $0.id == navId }) {
          await openChat(navId); return
        }
        if !navId.isEmpty { UserDefaults.standard.removeObject(forKey: "hq-bl-nav-chat") }
        if let g = try? await api.call("getOpenChat") {
          let gid = HQNC.firstStr(g, ["companionId"])
          if !gid.isEmpty && chatId == nil &&
             companions.contains(where: { $0.id == gid }) {
            await openChat(gid)
          } else if !gid.isEmpty {
            Task { _ = try? await api.call("setOpenChat", ["companionId": NSNull()]) }
          }
        }
      }
    } catch {
      guard gen == loadGen else { return }
      loading = false
      loadErr = "加载失败：" + error.localizedDescription
    }
  }

  func openChat(_ id: String) async {
    stopPoll(); stopAudio()
    chatId = id; messages = []; sysNotes = []; mediaWait = nil; mediaNote = ""
    seenHerMax = 0; hasMore = false; loadingEarlier = false
    stories = []; suggestions = []; openedFor = nil; serverDraftSeen = false
    draft = UserDefaults.standard.string(forKey: "hq-bl-draft-" + id) ?? ""
    UserDefaults.standard.set(id, forKey: "hq-bl-nav-chat")
    lastChatCompanionId = id
    UserDefaults.standard.set(id, forKey: "hq-bl-last-chat")
    Task { _ = try? await api.call("setOpenChat", ["companionId": HQNC.idValue(id)]) }
    Task {
      if let j = try? await api.call("listStories", ["companionId": HQNC.idValue(id)]),
         chatId == id {
        stories = HQNC.array(j, ["stories"]).map(HQBLStory.from).filter { !$0.id.isEmpty }
      }
    }
    await loadMessages()
    await onChatOpened(id)
    startPoll()
  }

  func closeChat() async {
    stopPoll(); stopAudio()
    chatId = nil
    UserDefaults.standard.removeObject(forKey: "hq-bl-nav-chat")
    Task { _ = try? await api.call("setOpenChat", ["companionId": NSNull()]) }
    await loadCompanions()
  }

  // 情景小剧场开场白 + 主动问候（进聊天各查一次，照安卓 onChatOpened）
  private func onChatOpened(_ id: String) async {
    guard chatId == id, openedFor != id else { return }
    openedFor = id
    var started = false
    if let c = current, c.mode == "角色扮演", messages.isEmpty, !c.scenario.isEmpty {
      var cardId = ""
      for card in HQBLData.scenarios where c.scenario == "{" + card.2 + "}" { cardId = card.0 }
      if let th = HQBLData.theatre[cardId],
         let j = try? await api.call("startScenario", [
           "companionId": HQNC.idValue(id), "opening": th.0, "plot": th.1]) {
        started = HQNC.bool(j["started"])
      }
    }
    guard chatId == id else { return }
    if started { await loadMessages(); return }
    let now = Date()
    let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
    if let j = try? await api.call("maybeGreet", [
      "companionId": HQNC.idValue(id),
      "localHour": Calendar.current.component(.hour, from: now),
      "localDate": df.string(from: now),
      "tzOffsetMinutes": TimeZone.current.secondsFromGMT() / 60,
    ]), HQNC.bool(j["greeted"]), chatId == id {
      if voiceOn, let m = j["message"] as? [String: Any] {
        let mid = HQNC.firstStr(m, ["id"])
        if !mid.isEmpty { await speakMessageById(mid) }
      }
      await loadMessages()
    }
  }

  // MARK: 消息（最新 200 + 翻页 + 5 秒轮询，AI-08 防串聊）
  func loadMessages() async {
    guard let id = chatId else { return }
    guard let j = try? await api.call("listMessages",
      ["companionId": HQNC.idValue(id)]) else { return }
    guard chatId == id else { return }
    let latest = HQNC.array(j, ["messages"]).map(HQBLMessage.from)
    if let firstLatest = latest.first, let firstMine = messages.first,
       firstMine.numericId < firstLatest.numericId, firstLatest.numericId > 0 {
      let earlier = messages.filter { $0.numericId < firstLatest.numericId }
      messages = earlier + latest
    } else {
      messages = latest
      hasMore = HQNC.bool(j["hasMore"])
    }
    let herMax = messages.filter { $0.role == "her" }.map { $0.numericId }.max() ?? 0
    if voiceOn && herMax > seenHerMax && seenHerMax > 0 {
      if let newest = messages.first(where: { $0.numericId == herMax && $0.role == "her" }),
         !newest.audioUrl.isEmpty {
        playAudio(message: newest)
      }
    }
    seenHerMax = max(seenHerMax, herMax)
    if !serverDraftSeen {
      serverDraftSeen = true
      let serverDraft = HQNC.firstStr(j, ["draft"])
      if !serverDraft.isEmpty && draft.isEmpty {
        draft = serverDraft
        UserDefaults.standard.set(serverDraft, forKey: "hq-bl-draft-" + id)
      }
    }
    if let wait = mediaWait {
      let arrived = messages.contains { $0.role == "her" && $0.numericId > wait.baseline }
      if arrived {
        if wait.kind == "video" && voiceOn,
           let vm = messages.last(where: {
             $0.role == "her" && $0.numericId > wait.baseline && !$0.videoUrl.isEmpty }) {
          await speakMessageById(vm.id)
        }
        mediaWait = nil; mediaNote = ""
      } else if Date().timeIntervalSince(wait.startedAt) > wait.timeout {
        sysNotes.append(wait.kind == "video"
          ? "这次视频等了很久还没出来，可能排队人多，再让她拍一次。"
          : "这次照片等了很久还没出来，可能信号不好，再让她拍一次。")
        mediaWait = nil; mediaNote = ""
      }
    }
  }

  func loadEarlier() async {
    guard let id = chatId, !loadingEarlier, let first = messages.first else { return }
    loadingEarlier = true
    let before = first.numericId
    if let j = try? await api.call("listMessages", [
      "companionId": HQNC.idValue(id), "before": before]), chatId == id {
      let older = HQNC.array(j, ["messages"]).map(HQBLMessage.from)
        .filter { $0.numericId < before }
      messages = older + messages
      hasMore = HQNC.bool(j["hasMore"])
    }
    loadingEarlier = false
  }

  func startPoll() {
    stopPoll()
    pollTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        if Task.isCancelled { break }
        await self?.loadMessages()
      }
    }
  }
  func stopPoll() { pollTask?.cancel(); pollTask = nil }

  // MARK: 草稿（本地 + 云端 800ms 防抖）
  func draftChanged() {
    guard let id = chatId else { return }
    UserDefaults.standard.set(draft, forKey: "hq-bl-draft-" + id)
    draftTask?.cancel()
    let text = draft
    draftTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 800_000_000)
      if Task.isCancelled { return }
      guard let self, self.serverDraftSeen, self.chatId == id else { return }
      _ = try? await self.api.call("setDraft",
        ["companionId": HQNC.idValue(id), "text": text])
    }
  }

  // MARK: 发送文字（建议气泡/开场句点即发送）
  func sendText(_ text: String) async {
    guard let c = current, !sending else { return }
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.isEmpty { return }
    suggestions = []
    sending = true
    draft = ""
    UserDefaults.standard.removeObject(forKey: "hq-bl-draft-" + c.id)
    Task { _ = try? await api.call("setDraft", ["companionId": HQNC.idValue(c.id), "text": ""]) }
    do {
      let j = try await api.call("sendMessage", [
        "companionId": HQNC.idValue(c.id), "text": t, "expectedVoice": c.voice])
      if chatId == c.id, let arr = j["suggestions"] as? [Any] {
        suggestions = arr.map { HQNC.str($0) }.filter { !$0.isEmpty }
      }
      sending = false
      guard chatId == c.id else { return }  // 已切到别的角色，不串建议/语音
      await loadMessages()
      if voiceOn, let newest = messages.last(where: { $0.role == "her" }),
         !newest.audioUrl.isEmpty {
        playAudio(message: newest)
      }
    } catch let e as HQBLError {
      sending = false
      let sameChat = chatId == c.id
      if e.code == "AI_REPLY_UNAVAILABLE" {
        if sameChat {
          sysNotes.append("AI 回复暂未接通：后端缺 Workers AI 权限，等令牌补上权限就通了")
          draft = ""
        }
      } else {
        // 失败草稿只存回原角色，不覆盖当前聊天输入框
        UserDefaults.standard.set(t, forKey: "hq-bl-draft-" + c.id)
        if sameChat {
          sysNotes.append(e.code == "VOICE_MISMATCH" ? e.text
            : "她那边信号不好，消息没发出去，再试一次。")
          draft = t
        }
      }
      if sameChat { await loadMessages() }
    } catch {
      sending = false
      UserDefaults.standard.set(t, forKey: "hq-bl-draft-" + c.id)
      if chatId == c.id {
        sysNotes.append("她那边信号不好，消息没发出去，再试一次。")
        draft = t
        await loadMessages()
      }
    }
  }

  // MARK: 照片（chips/模型/形象参照；服装场景必填 1-60 字，修留空 400）
  func sendPhoto() async {
    guard let c = current else { return }
    let outfitText = outfit.trimmingCharacters(in: .whitespaces)
    let sceneText = scene.trimmingCharacters(in: .whitespaces)
    guard (1...60).contains(outfitText.count), (1...60).contains(sceneText.count) else {
      sysNotes.append("服装和场景都要填（各 1-60 字），点选或自己写都可以。")
      return
    }
    let baseline = messages.map { $0.numericId }.max() ?? 0
    var args: [String: Any] = [
      "companionId": HQNC.idValue(c.id), "outfit": outfitText,
      "scene": sceneText, "model": photoModel,
    ]
    if let ref = await capturePortraitRef(c) { args["portraitRef"] = ref }
    do {
      _ = try await api.call("sendPhoto", args)
      guard chatId == c.id else { return }
      mediaWait = ("photo", baseline, Date(), photoModel == "fast" ? 240 : 1500)
      mediaNote = photoModel == "fast"
        ? "她正在用极速文字方式为你拍照，大约一两分钟，好了就会出现在这里。"
        : "她正在照着自己的样子为你拍照，要等十几分钟，好了就会出现在这里，可以先聊点别的。"
      await loadMessages()
    } catch let e as HQBLError {
      guard chatId == c.id else { return }
      sysNotes.append(e.code == "PHOTO_UNAVAILABLE"
        ? "生图暂未接通：后端缺 Workers AI 权限" : "照片没发出去，再试一次。")
      await loadMessages()
    } catch {
      guard chatId == c.id else { return }
      sysNotes.append("照片没发出去，再试一次。")
      await loadMessages()
    }
  }

  // 肖像参照：下采样最长边 ≤1024、JPEG 0.82（照安卓 capturePortraitRef）
  private func capturePortraitRef(_ c: HQBLCompanion) async -> String? {
    if c.portraitUrl.isEmpty || c.hasPortraitRef { return nil }
    guard let url = URL(string: c.portraitUrl),
          let (data, _) = try? await URLSession.shared.data(from: url),
          let image = UIImage(data: data) else { return nil }
    let maxSide = max(image.size.width, image.size.height)
    let scale = min(1, 1024 / max(maxSide, 1))
    let target = CGSize(width: max(1, image.size.width * scale),
                        height: max(1, image.size.height * scale))
    let renderer = UIGraphicsImageRenderer(size: target)
    let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
    return resized.jpegData(compressionQuality: 0.82)?.base64EncodedString()
  }

  // MARK: 视频
  func sendVideo() async {
    guard let c = current else { return }
    let briefText = String(brief.trimmingCharacters(in: .whitespaces).prefix(200))
    if briefText.isEmpty { return }
    let baseline = messages.map { $0.numericId }.max() ?? 0
    do {
      let j = try await api.call("requestVideo",
        ["companionId": HQNC.idValue(c.id), "brief": briefText])
      guard chatId == c.id else { return }
      if HQNC.bool(j["already"]) {
        sysNotes.append("上一段视频还在生成中，好了就会出现在这里。")
      }
      mediaWait = ("video", baseline, Date(), 2100)
      mediaNote = "她正在为你拍视频（免费生成，要排队），一般几分钟，好了就会出现在这里，可以先聊点别的。"
      await loadMessages()
    } catch let e as HQBLError {
      guard chatId == c.id else { return }
      sysNotes.append(e.code == "VIDEO_UNAVAILABLE" ? e.text : "视频没发出去，再试一次。")
      await loadMessages()
    } catch {
      guard chatId == c.id else { return }
      sysNotes.append("视频没发出去，再试一次。")
      await loadMessages()
    }
  }

  // MARK: 语音播放/停止/自动朗读
  func toggleVoice() {
    voiceOn.toggle()
    UserDefaults.standard.set(voiceOn, forKey: "hq-bl-voice-on")
    if !voiceOn { stopAudio() }
  }
  func stopAudio() {
    player?.pause(); player = nil; playingId = ""
    if let observer = playerEndObserver {
      NotificationCenter.default.removeObserver(observer)
      playerEndObserver = nil
    }
  }
  func playAudio(message: HQBLMessage) {
    stopAudio()
    guard !message.audioUrl.isEmpty, let url = URL(string: message.audioUrl) else { return }
    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    try? AVAudioSession.sharedInstance().setActive(true)
    let p = AVPlayer(url: url)
    player = p; playingId = message.id; audioNoteId = ""
    playerEndObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: p.currentItem, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.playingId = "" }
    }
    p.play()
  }
  func playOrFetch(_ message: HQBLMessage) async {
    if playingId == message.id { stopAudio(); return }
    if !message.audioUrl.isEmpty { playAudio(message: message); return }
    let voice = current?.voice ?? ""
    var args: [String: Any] = ["messageId": HQNC.idValue(message.id)]
    if !voice.isEmpty { args["forceVoice"] = voice }
    if let j = try? await api.call("getMessageAudio", args) {
      let url = HQNC.firstStr(j, ["audioUrl"])
      if !url.isEmpty {
        if let idx = messages.firstIndex(where: { $0.id == message.id }) {
          messages[idx].audioUrl = url
          playAudio(message: messages[idx])
        } else {
          var copy = message; copy.audioUrl = url
          playAudio(message: copy)
        }
        return
      }
    }
    audioNoteId = message.id
  }
  func speakMessageById(_ mid: String) async {
    let voice = current?.voice ?? ""
    var args: [String: Any] = ["messageId": HQNC.idValue(mid)]
    if !voice.isEmpty { args["forceVoice"] = voice }
    guard let j = try? await api.call("getMessageAudio", args) else { return }
    let url = HQNC.firstStr(j, ["audioUrl"])
    if url.isEmpty { return }
    if let idx = messages.firstIndex(where: { $0.id == mid }) {
      messages[idx].audioUrl = url
      playAudio(message: messages[idx])
    } else {
      playAudio(message: HQBLMessage(id: mid, numericId: Int(mid) ?? 0, role: "her",
        content: "", imageUrl: "", videoUrl: "", audioUrl: url, createdAt: ""))
    }
  }

  // MARK: 货架/故事/问候频率/清空
  func adoptPreset(_ preset: HQBLPreset) async {
    if adopting { return }
    adopting = true; adoptErr = ""
    do {
      let j = try await api.call("adoptPreset", ["presetKey": preset.key])
      adopting = false
      let cid = (j["companion"] as? [String: Any])
        .map { HQNC.firstStr($0, ["id"]) } ?? ""
      if cid.isEmpty { adoptErr = "没领到她，再试一次。"; return }
      await loadCompanions()
      await openChat(cid)
    } catch {
      adopting = false
      adoptErr = "没领到她，网络可能不太好，再试一次。"
    }
  }

  func startStory(_ story: HQBLStory) async {
    guard let id = chatId else { return }
    do {
      let j = try await api.call("startStory", [
        "companionId": HQNC.idValue(id), "storyId": HQNC.idValue(story.id)])
      if let arr = j["suggestions"] as? [Any] {
        suggestions = arr.map { HQNC.str($0) }.filter { !$0.isEmpty }
      }
      if voiceOn, let m = j["message"] as? [String: Any] {
        let mid = HQNC.firstStr(m, ["id"])
        if !mid.isEmpty { await speakMessageById(mid) }
      }
      await loadMessages()
    } catch {
      sysNotes.append("故事没打开，再试一次。")
    }
  }

  func setGreetFreq(_ value: String) async {
    let old = greetFreq
    greetFreq = value; greetErr = ""
    do {
      _ = try await api.call("setSettings", ["greetFreq": value])
    } catch {
      greetFreq = old  // 保存失败回滚，不假装已改
      greetErr = "主动问候没保存上，检查网络后再点一次。"
    }
  }

  func clearChat() async {
    guard let id = chatId else { return }
    do {
      _ = try await api.call("clearChat", ["companionId": HQNC.idValue(id)])
      messages = []; sysNotes = []; hasMore = false; seenHerMax = 0
      await loadMessages()
    } catch {
      sysNotes.append("清空失败，检查一下网络再试。")
    }
  }

  // MARK: 打造/编辑/删除/记忆卡/形象照/音色
  func saveForm(form: HQBLForm, editingId: String?) async -> String? {
    let trimmedName = form.name.trimmingCharacters(in: .whitespaces)
    if trimmedName.isEmpty {
      return "先给她取个名字。"
    }
    if trimmedName.count > 30 {
      return "名字最多 30 字，现在 \(trimmedName.count) 字，删短一点再保存。"
    }
    if form.mode == "角色扮演", !form.scenario.hasPrefix("{"),
       form.scenario.count > 600 {
      return "自定义情景最多 600 字，现在 \(form.scenario.count) 字，删短一点再保存。"
    }
    do {
      var payload = form.payload()
      let j: [String: Any]
      if let editingId {
        payload["id"] = HQNC.idValue(editingId)
        j = try await api.call("updateCompanion", payload)
      } else {
        j = try await api.call("createCompanion", payload)
      }
      let cid = (j["companion"] as? [String: Any])
        .map { HQNC.firstStr($0, ["id"]) } ?? ""
      await loadCompanions()
      if cid.isEmpty { return "保存回包里没有她的编号，先回首页刷新确认她在不在。" }
      await openChat(cid)
      return nil
    } catch {
      return "保存失败，检查一下网络再试。"
    }
  }

  func deleteCompanion(_ id: String) async -> Bool {
    do {
      _ = try await api.call("deleteCompanion", ["id": HQNC.idValue(id)])
      if chatId == id { chatId = nil; stopPoll(); stopAudio() }
      UserDefaults.standard.removeObject(forKey: "hq-bl-draft-" + id)
      if UserDefaults.standard.string(forKey: "hq-bl-nav-chat") == id {
        UserDefaults.standard.removeObject(forKey: "hq-bl-nav-chat")
      }
      if lastChatCompanionId == id {
        lastChatCompanionId = ""
        UserDefaults.standard.removeObject(forKey: "hq-bl-last-chat")
      }
      await loadCompanions()
      return true
    } catch { return false }
  }

  func updateMemory(companionId: String, facts: String) async -> Bool {
    if facts.count > 800 { return false }  // 不静默截断记忆卡
    do {
      let j = try await api.call("updateMemory", [
        "companionId": HQNC.idValue(companionId),
        "facts": facts])
      if let comp = j["companion"] as? [String: Any],
         let idx = companions.firstIndex(where: { $0.id == companionId }) {
        companions[idx] = HQBLCompanion.from(comp)
      }
      return true
    } catch { return false }
  }

  func setPortrait(companionId: String, data: Data, mimeType: String) async -> String? {
    do {
      _ = try await api.call("setPortraitImage", [
        "id": HQNC.idValue(companionId),
        "dataBase64": data.base64EncodedString(), "mimeType": mimeType])
      await loadCompanions()
      return nil
    } catch let e as HQBLError {
      return e.code == "IMAGE_TOO_LARGE" ? e.text
        : "换形象照失败，检查一下网络，或者换一张图片再试。"
    } catch {
      return "换形象照失败，检查一下网络，或者换一张图片再试。"
    }
  }

  func useBundledAvatar(companionId: String) async -> String? {
    guard let url = URL(string: api.clientBase + "/assets/avatar-portrait.webp"),
          let (data, resp) = try? await URLSession.shared.data(from: url),
          (resp as? HTTPURLResponse)?.statusCode == 200 else {
      return "内置头像读取失败，请改用上传图片换形象照。"
    }
    return await setPortrait(companionId: companionId, data: data, mimeType: "image/webp")
  }

  func generatePortrait(companionId: String) async -> String? {
    do {
      _ = try await api.call("generatePortrait", ["id": HQNC.idValue(companionId)])
      await loadCompanions()
      return nil
    } catch let e as HQBLError {
      return e.code == "PORTRAIT_GEN_UNAVAILABLE"
        ? "形象照生成暂未接通，请用上传图片或内置头像"
        : "形象照生成失败，请改用上传图片或内置头像。"
    } catch {
      return "形象照生成失败，请改用上传图片或内置头像。"
    }
  }

  // 聊天页快速换音色：全量 payload 更新（服务端无单独音色动作）
  func changeVoice(_ voice: String) async {
    guard var c = current else { return }
    c.voice = voice
    var payload = c.payload()
    payload["id"] = HQNC.idValue(c.id)
    if (try? await api.call("updateCompanion", payload)) != nil {
      if let idx = companions.firstIndex(where: { $0.id == c.id }) {
        companions[idx].voice = voice
      }
    } else {
      sysNotes.append("音色没换成，检查一下网络再试。")
    }
  }
}

// MARK: - MOSS 实时语音通话（照 app.js 协议移植）
// mossCallToken 取票 → wss /moss-live?ticket=&companion= → attach_session；
// 上行 16kHz Int16 20ms 帧（320 采样），静音保活帧；下行 48kHz Int16 播放队列；
// 播放回执顶层平铺 run_id/turn_id/chunk_id；20 秒 ping；字幕/电平/静音/挂断。

struct HQBLTranscript: Identifiable, Equatable {
  var key: String; var who: String; var text: String; var final: Bool
  var id: String { key }
}

@MainActor
final class HQBLCall: NSObject, ObservableObject {
  @Published var isOpen = false
  @Published var status = "未连接"
  @Published var muted = false
  @Published var active = false
  @Published var connecting = false
  private var generation = 0
  @Published var ended = false
  @Published var transcript: [HQBLTranscript] = []
  @Published var levelPct = 0
  @Published var levelText = "—"

  private var ws: URLSessionWebSocketTask? = nil
  private var session: URLSession? = nil
  private var engine: AVAudioEngine? = nil
  private var playerNode: AVAudioPlayerNode? = nil
  private var staging: [Int16] = []
  private var lastSentAt = Date()
  private var silenceTimer: Timer? = nil
  private var pingTimer: Timer? = nil
  private var meterTimer: Timer? = nil
  private var lastMicCallback = Date()
  private var zeroStart: Date? = nil
  private var zeroWarned = false
  private var callbackWarned = false
  private var userHung = false
  private var failStatus = ""
  private var curRunId: String? = nil
  private var curTurnId: String? = nil
  private var curChunkId: String? = nil
  private var doneRunId: String? = nil
  private var doneTurnId: String? = nil
  private var playRunId: String? = nil
  private var playTurnId: String? = nil
  private var playingChunks: [(runId: String?, turnId: String?, chunkId: String?)] = []
  private var companionId = ""
  var onEnded: (() -> Void)? = nil

  func start(companion: HQBLCompanion) async {
    if active || connecting { isOpen = true; status = "已经有一通通话在进行/连接中，同时只能打一通。"; return }
    generation += 1; let gen = generation
    connecting = true
    companionId = companion.id
    isOpen = true; ended = false; active = false; transcript = []
    muted = false; userHung = false; failStatus = ""
    status = "正在申请通话票据…"
    // 麦克风权限（Info.plist NSMicrophoneUsageDescription）
    let granted = await withCheckedContinuation { cont in
      AVAudioSession.sharedInstance().requestRecordPermission { cont.resume(returning: $0) }
    }
    guard gen == generation, isOpen, connecting else { return }
    if !granted {
      connecting = false; ended = true
      status = "麦克风被拒绝了：请到系统设置给「大明总部」打开麦克风权限，再回来重打。"
      return
    }
    do {
      let res = try await HQBLApi.shared.call("mossCallToken",
        ["companionId": HQNC.idValue(companion.id)])
      let ticket = HQNC.firstStr(res, ["ticket"])
      if ticket.isEmpty { throw HQNCError(text: "服务端没返回通话票据") }
      guard gen == generation, isOpen, connecting else { return }
      var comps = URLComponents(string: HQBLApi.shared.apiBase + "/moss-live")
      comps?.scheme = "wss"
      comps?.queryItems = [
        URLQueryItem(name: "ticket", value: ticket),
        URLQueryItem(name: "companion", value: companion.id),
      ]
      guard let url = comps?.url else { throw HQNCError(text: "通话地址无效") }
      let cfg = URLSessionConfiguration.default
      session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
      let task = session!.webSocketTask(with: url)
      ws = task
      task.resume()
      receiveLoop()
    } catch let e as HQBLError {
      guard gen == generation else { return }
      connecting = false; ended = true; active = false
      status = e.code == "MOSS_UNAVAILABLE" ? e.text
        : "申请通话票据失败：\(e.text)"
    } catch {
      guard gen == generation else { return }
      connecting = false; ended = true; active = false
      status = "申请通话票据失败：\(error.localizedDescription)"
    }
  }

  private func wsSend(_ obj: [String: Any]) {
    guard let ws, let data = try? JSONSerialization.data(withJSONObject: obj),
          let text = String(data: data, encoding: .utf8) else { return }
    ws.send(.string(text)) { _ in }
  }

  private func receiveLoop() {
    let gen = generation; let task = ws
    task?.receive { [weak self] result in
      Task { @MainActor in
        guard let self, gen == self.generation, self.isOpen, self.ws === task else { return }
        switch result {
        case .failure:
          self.handleClose()
        case .success(let message):
          switch message {
          case .string(let text): self.handleText(text)
          case .data(let data): self.playChunk(data)
          @unknown default: break
          }
          if self.ws === task { self.receiveLoop() }
        }
      }
    }
  }

  private func handleText(_ text: String) {
    guard let data = text.data(using: .utf8),
          let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return }
    let name = HQNC.firstStr(msg, ["action", "type"])
    if name == "pong" { return }
    let d = (msg["data"] as? [String: Any]) ?? msg
    func field(_ key: String) -> String? {
      let v = HQNC.str(d[key])
      return v.isEmpty ? nil : v
    }
    switch name {
    case "response.audio.context":
      curRunId = field("run_id") ?? curRunId
      curTurnId = field("turn_id") ?? curTurnId
      curChunkId = field("chunk_id") ?? curChunkId
    case "response.audio.started":
      if !playingChunks.isEmpty, let rid = field("run_id"),
         let prid = playRunId, rid != prid {
        stopPlayback(sendReceipt: true)
      }
      curRunId = field("run_id") ?? curRunId
      curTurnId = field("turn_id") ?? curTurnId
    case "response.audio.stop", "response.interrupted":
      if !playingChunks.isEmpty &&
         (field("run_id") == nil || field("run_id") == playRunId) {
        stopPlayback(sendReceipt: true)
      }
    case "response.audio.done":
      doneRunId = field("run_id") ?? curRunId
      doneTurnId = field("turn_id") ?? curTurnId
      maybePlaybackCompleted()
    case "input.transcript.updated", "input.transcript.done":
      let t = HQNC.firstStr(d, ["text", "stable_text"])
      if !t.isEmpty {
        upsertTranscript(who: "我", key: "input:" + HQNC.str(d["turn"]),
                         text: t, final: name == "input.transcript.done")
      }
    case "output.transcript.updated", "output.transcript.done":
      let t = HQNC.firstStr(d, ["text"])
      if !t.isEmpty {
        upsertTranscript(who: "她",
          key: "output:" + HQNC.str(d["run_id"]) + ":" + HQNC.str(d["turn_id"]),
          text: t, final: name == "output.transcript.done")
      }
    case "session_attached":
      status = "已接入会话，正在配置音频通道…"
    case "media.configured":
      status = "通话中（音频通道已配置）"
    case "error":
      let em = (d["error"] as? [String: Any])
        .map { HQNC.firstStr($0, ["message"]) } ?? HQNC.firstStr(d, ["message"])
      if !em.isEmpty { status = "通话出错：" + em }
    default:
      if name.lowercased().contains("transcript") {
        let t = HQNC.firstStr(d, ["transcript", "text", "stable_text"])
        if !t.isEmpty {
          let isInput = name.lowercased().contains("input") ||
            name.lowercased().contains("user") || name.lowercased().contains("asr")
          upsertTranscript(who: isInput ? "我" : "她",
            key: name + ":" + HQNC.str(d["run_id"]) + ":" + HQNC.str(d["turn_id"]),
            text: t, final: name.lowercased().contains("done"))
        }
      }
    }
  }

  private func upsertTranscript(who: String, key: String, text: String, final: Bool) {
    if let idx = transcript.firstIndex(where: { $0.key == key }) {
      if transcript[idx].final && !final { return }
      transcript[idx].text = text
      if final { transcript[idx].final = true }
    } else {
      transcript.append(HQBLTranscript(key: key, who: who, text: text, final: final))
    }
  }

  // MARK: 播放（48kHz Int16）
  private func playChunk(_ data: Data) {
    guard let playerNode, let engine else { return }
    let count = data.count / 2
    if count == 0 { return }
    guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
      sampleRate: 48000, channels: 1, interleaved: false),
      let buffer = AVAudioPCMBuffer(pcmFormat: format,
        frameCapacity: AVAudioFrameCount(count)) else { return }
    buffer.frameLength = AVAudioFrameCount(count)
    data.withUnsafeBytes { raw in
      let samples = raw.bindMemory(to: Int16.self)
      if let channel = buffer.floatChannelData?[0] {
        for i in 0..<count { channel[i] = Float(samples[i]) / 32768.0 }
      }
    }
    let info = (runId: curRunId, turnId: curTurnId, chunkId: curChunkId)
    if playingChunks.isEmpty { playRunId = info.runId; playTurnId = info.turnId }
    playingChunks.append(info)
    if !engine.isRunning { try? engine.start() }
    if !playerNode.isPlaying { playerNode.play() }
    playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
      Task { @MainActor in
        guard let self else { return }
        if let idx = self.playingChunks.firstIndex(where: {
          $0.runId == info.runId && $0.turnId == info.turnId && $0.chunkId == info.chunkId }) {
          self.playingChunks.remove(at: idx)
        } else if !self.playingChunks.isEmpty {
          self.playingChunks.removeFirst()
        }
        self.wsSend(["action": "playback.chunk.completed",
                     "run_id": info.runId ?? "", "turn_id": info.turnId ?? "",
                     "chunk_id": info.chunkId ?? ""])
        self.maybePlaybackCompleted()
      }
    }
  }

  private func maybePlaybackCompleted() {
    guard let rid = doneRunId, playingChunks.isEmpty else { return }
    let tid = doneTurnId
    doneRunId = nil; doneTurnId = nil
    wsSend(["action": "playback.completed", "run_id": rid, "turn_id": tid ?? ""])
  }

  private func stopPlayback(sendReceipt: Bool) {
    if playingChunks.isEmpty { return }
    let rid = playRunId; let tid = playTurnId
    playingChunks = []
    if doneRunId == rid && doneTurnId == tid { doneRunId = nil; doneTurnId = nil }
    if sendReceipt {
      wsSend(["action": "playback.stopped", "run_id": rid ?? "", "turn_id": tid ?? ""])
    }
    playerNode?.stop()
    playerNode?.play()
  }

  // MARK: 采音（16kHz Int16 帧 + 电平 + 静音保活）
  private func startAudio() throws {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.playAndRecord, mode: .voiceChat,
                            options: [.defaultToSpeaker, .allowBluetooth])
    try session.setActive(true)
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    engine.attach(player)
    if let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
      sampleRate: 48000, channels: 1, interleaved: false) {
      engine.connect(player, to: engine.mainMixerNode, format: format)
    }
    let input = engine.inputNode
    let inputFormat = input.outputFormat(forBus: 0)
    input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
      guard let self, let channel = buffer.floatChannelData?[0] else { return }
      let frames = Int(buffer.frameLength)
      let samples = Array(UnsafeBufferPointer(start: channel, count: frames))
      let rate = buffer.format.sampleRate
      Task { @MainActor in
        guard self.active else { return }
        self.noteMicLevel(samples)
        self.pushMicSamples(Self.downsampleTo16k(samples, srcRate: rate))
      }
    }
    engine.prepare()
    try engine.start()
    player.play()
    self.engine = engine
    self.playerNode = player
    lastMicCallback = Date(); zeroStart = nil
    zeroWarned = false; callbackWarned = false
    startTimers()
  }

  static func downsampleTo16k(_ input: [Float], srcRate: Double) -> [Int16] {
    if srcRate <= 0 { return [] }
    let ratio = srcRate / 16000
    let outLen = Int(Double(input.count) / ratio)
    var out: [Int16] = []
    out.reserveCapacity(outLen)
    for i in 0..<outLen {
      let pos = Double(i) * ratio
      let i0 = Int(pos)
      let i1 = min(i0 + 1, input.count - 1)
      let frac = Float(pos - Double(i0))
      var v = input[i0] * (1 - frac) + input[i1] * frac
      v = max(-1, min(1, v))
      out.append(v < 0 ? Int16(v * 32768) : Int16(v * 32767))
    }
    return out
  }

  private func pushMicSamples(_ pcm: [Int16]) {
    staging.append(contentsOf: pcm)
    while staging.count >= 320 {
      let frame = Array(staging.prefix(320))
      staging.removeFirst(320)
      if let ws, !muted {
        let data = frame.withUnsafeBufferPointer { Data(buffer: $0) }
        ws.send(.data(data)) { _ in }
        lastSentAt = Date()
      }
    }
  }

  private func noteMicLevel(_ input: [Float]) {
    lastMicCallback = Date(); callbackWarned = false
    var sum: Float = 0; var peak: Float = 0
    for v in input { sum += v * v; peak = max(peak, abs(v)) }
    let rms = input.isEmpty ? 0 : sqrt(sum / Float(input.count))
    if rms > 0 { zeroStart = nil; zeroWarned = false }
    else if zeroStart == nil { zeroStart = Date() }
    levelPct = min(100, Int((rms * 250).rounded()))
    levelText = String(format: "RMS %.1f%% · 峰值 %.0f%%", rms * 100, peak * 100)
  }

  private func startTimers() {
    silenceTimer?.invalidate()
    // 静音保活节流：0.1s tick（10Hz）足够，不再 0.02s（50Hz）空转
    silenceTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
      Task { @MainActor in
        guard let self, self.active, let ws = self.ws else { return }
        if Date().timeIntervalSince(self.lastSentAt) > 0.03 {
          let silence = Data(count: 640)
          ws.send(.data(silence)) { _ in }
          self.lastSentAt = Date()
        }
      }
    }
    pingTimer?.invalidate()
    pingTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.wsSend(["action": "ping"]) }
    }
    meterTimer?.invalidate()
    meterTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
      Task { @MainActor in
        guard let self, self.active, !self.muted else { return }
        if Date().timeIntervalSince(self.lastMicCallback) > 3 && !self.callbackWarned {
          self.callbackWarned = true
          self.status = "通话中，但麦克风好像没在工作（音频没启动起来），挂断重打一次试试。"
        } else if let zero = self.zeroStart,
                  Date().timeIntervalSince(zero) > 3 && !self.zeroWarned {
          self.zeroWarned = true
          self.status = "通话中，但麦克风一直没采到声音，检查一下麦克风有没有被挡住或被别的程序占用。"
        }
      }
    }
  }

  private func cleanupAudio() {
    active = false
    silenceTimer?.invalidate(); silenceTimer = nil
    pingTimer?.invalidate(); pingTimer = nil
    meterTimer?.invalidate(); meterTimer = nil
    engine?.inputNode.removeTap(onBus: 0)
    playerNode?.stop()
    engine?.stop()
    engine = nil; playerNode = nil
    playingChunks = []
    playRunId = nil; playTurnId = nil
    curRunId = nil; curTurnId = nil; curChunkId = nil
    doneRunId = nil; doneTurnId = nil
    levelPct = 0; levelText = "—"
    staging = []
    try? AVAudioSession.sharedInstance().setActive(false,
      options: .notifyOthersOnDeactivation)
  }

  private func handleClose() {
    connecting = false
    let wasActive = active
    cleanupAudio()
    ws = nil
    session?.invalidateAndCancel(); session = nil
    ended = true
    if userHung { status = "已挂断" }
    else if !failStatus.isEmpty { status = failStatus; failStatus = "" }
    else if wasActive { status = "连接已断开，请检查网络后再打。" }
    else { status = "通话没接通：票据可能已过期或网络连不上，请重新拨打。" }
    userHung = false
    onEnded?()
  }

  func toggleMute() { muted.toggle() }

  func hangup() {
    generation += 1; connecting = false
    userHung = true; failStatus = ""
    stopPlayback(sendReceipt: true)
    ws?.cancel(with: .normalClosure, reason: Data("hangup".utf8))
    cleanupAudio()
    ws = nil
    session?.invalidateAndCancel(); session = nil
    ended = true
    status = "已挂断"
    onEnded?()
  }

  func close() {
    // 连接中（取票/等 didOpen）也要真取消，防关后后台开麦
    if active || connecting || ws != nil { hangup() }
    isOpen = false
  }

  func endSilently() {
    generation += 1; connecting = false; active = false
    if ws != nil {
      userHung = true
      ws?.cancel(with: .normalClosure, reason: Data("leave-chat".utf8))
      ws = nil
    }
    cleanupAudio()
    session?.invalidateAndCancel(); session = nil
    isOpen = false; ended = false; status = "未连接"
  }
}

extension HQBLCall: URLSessionWebSocketDelegate {
  nonisolated func urlSession(_ session: URLSession,
    webSocketTask: URLSessionWebSocketTask,
    didOpenWithProtocol protocol: String?) {
    Task { @MainActor in
      guard self.connecting, self.isOpen,
            self.session === session, self.ws === webSocketTask else {
        webSocketTask.cancel(with: .normalClosure, reason: nil); return
      }
      self.connecting = false
      self.status = "已连接，正在接入她的会话…"
      self.wsSend(["action": "attach_session"])
      self.active = true
      self.lastSentAt = Date()
      do {
        try self.startAudio()
        self.status = "通话中（说话试试）"
      } catch {
        self.generation += 1; self.active = false
        self.failStatus = "麦克风打开失败，请检查麦克风权限后再试。（\(error.localizedDescription)）"
        self.userHung = false
        self.ws?.cancel(with: .normalClosure, reason: Data("mic-failed".utf8))
        self.ws = nil
        self.session?.invalidateAndCancel(); self.session = nil
        self.cleanupAudio()
        self.ended = true
        self.status = self.failStatus
      }
    }
  }
  nonisolated func urlSession(_ session: URLSession,
    webSocketTask: URLSessionWebSocketTask,
    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
    Task { @MainActor in
      if self.ws === webSocketTask { self.handleClose() }
    }
  }
}

// MARK: - 富文本（*动作* 样式，照安卓 renderRich）

func hqBLRichText(_ text: String) -> AttributedString {
  var result = AttributedString()
  var rest = Substring(text)
  while let open = rest.firstIndex(of: "*") {
    let afterOpen = rest.index(after: open)
    guard afterOpen < rest.endIndex,
          let close = rest[afterOpen...].firstIndex(of: "*"), close > afterOpen else {
      break
    }
    result += AttributedString(String(rest[..<open]))
    var action = AttributedString(String(rest[afterOpen..<close]))
    action.font = Font.system(size: 15 * HQ_FS()).italic()
    action.foregroundColor = HQBLTheme.gold
    result += action
    rest = rest[rest.index(after: close)...]
  }
  result += AttributedString(String(rest))
  return result
}

func hqBLOpeners(mode: String) -> [String] {
  switch mode {
  case "角色扮演": return ["（走进场景里）你好呀", "你今天看起来有点不一样", "我们继续刚才的剧情吧"]
  case "调情": return ["想你了", "猜猜我在干嘛", "今晚月色真好"]
  default: return ["我回来了", "今天过得怎么样", "抱抱我"]
  }
}

// MARK: - 伴侣主页

struct HQCompanionNativePage: View {
  // 模块皮肤影子色：本页内 HQ_* 一律走酒红金玫红，不再继承总部深蓝金
  private var HQ_TEXT: Color { HQBLTheme.text }
  private var HQ_GOLD: Color { HQBLTheme.gold }
  private var HQ_ACCENT: Color { HQBLTheme.gold }
  private var HQ_CARD: Color { HQBLTheme.cardAlt }
  @StateObject private var store = HQBLStore()
  @StateObject private var call = HQBLCall()
  @State private var showBuild = false
  @State private var editingId: String? = nil
  @State private var fullPhotoUrl = ""

  var body: some View {
    ZStack {
      HQBLTheme.gradient.ignoresSafeArea()
      if let c = store.current {
        HQBLChatView(store: store, call: call, companion: c,
                     onEdit: { editingId = c.id; showBuild = true },
                     onFullPhoto: { fullPhotoUrl = $0 })
      } else {
        homeView
      }
      if call.isOpen, let c = store.current {
        HQBLCallOverlay(call: call, companion: c)
      }
    }
    .task {
      call.onEnded = { Task { await store.loadMessages() } }
      if store.companions.isEmpty { await store.loadCompanions() }
      else if store.chatId != nil {
        // 切走再回来 onDisappear 已停轮询，这里补拉一次并重启，不然聊天不再更新
        await store.loadMessages(); store.startPoll()
      }
    }
    .onDisappear {
      store.stopPoll(); store.stopAudio(); call.endSilently()
    }
    .sheet(isPresented: $showBuild) {
      HQBLBuildView(store: store, editingId: editingId) {
        showBuild = false; editingId = nil
      }
    }
    .fullScreenCover(item: Binding(
      get: { fullPhotoUrl.isEmpty ? nil : HQMailShareItem(url: URL(string: fullPhotoUrl) ?? URL(fileURLWithPath: "/")) },
      set: { if $0 == nil { fullPhotoUrl = "" } })) { item in
      ZStack {
        Color.black.ignoresSafeArea()
        HQBLCachedImage(url: item.url, maxPixel: 1600, fill: false)
        VStack {
          HStack {
            Spacer()
            Button("关闭") { fullPhotoUrl = "" }
              .foregroundColor(.white).font(.system(size: 16 * HQ_FS(), weight: .bold))
              .padding(16)
          }
          Spacer()
        }
      }
      .onTapGesture { fullPhotoUrl = "" }
    }
  }

  private var homeView: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          Text("Ai伴侣")
            .font(.system(size: 22 * HQ_FS(), weight: .bold))
            .foregroundColor(HQBLTheme.gold)
          Spacer()
          Button("刷新") { Task { await store.loadCompanions() } }
            .font(.system(size: 13 * HQ_FS(), weight: .semibold))
            .padding(.horizontal, 14).padding(.vertical, 7)
            .blSecondary()
        }
        if store.loading {
          VStack(spacing: 10) {
            ProgressView().tint(HQ_GOLD)
            Text("正在为你推开门…").foregroundColor(HQ_TEXT.opacity(0.7))
              .font(.system(size: 14 * HQ_FS()))
          }
          .frame(maxWidth: .infinity).padding(.top, 60)
        } else if !store.loadErr.isEmpty {
          VStack(spacing: 12) {
            Text(store.loadErr).foregroundColor(HQ_TEXT)
              .font(.system(size: 14 * HQ_FS()))
            Button("重新加载") { Task { await store.loadCompanions() } }
              .font(.system(size: 15 * HQ_FS(), weight: .bold))
              .padding(.horizontal, 22).padding(.vertical, 11)
              .blPrimary()
          }
          .frame(maxWidth: .infinity).padding(.top, 60)
        } else if store.companions.isEmpty {
          VStack(spacing: 12) {
            Text("今晚，想和谁聊天？")
              .font(.system(size: 20 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
            Text("她的长相、身材、性格，连她有多主动、多大胆，都由你亲手定下来。")
              .font(.system(size: 13 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.7))
              .multilineTextAlignment(.center)
            Button("打造我的 AI 女孩") { editingId = nil; showBuild = true }
              .font(.system(size: 15 * HQ_FS(), weight: .bold))
              .padding(.horizontal, 22).padding(.vertical, 12)
              .blPrimary()
          }
          .frame(maxWidth: .infinity).padding(.top, 40)
          presetsShelf
          greetSettings
          versionSection
        } else if let hero = store.heroCompanion {
          heroCard(hero)
          portraitSection(hero)
          VStack(alignment: .leading, spacing: 10) {
            Text("已打造角色")
              .font(.system(size: 17 * HQ_FS(), weight: .bold))
              .foregroundColor(HQBLTheme.gold)
            ForEach(store.companions) { c in
              companionRow(c)
            }
          }
          presetsShelf
          greetSettings
          versionSection
          Button("＋ 再打造一位") { editingId = nil; showBuild = true }
            .font(.system(size: 15 * HQ_FS(), weight: .semibold))
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .blSecondary()
        }
      }
      .padding(16)
    }
  }

  private func heroCard(_ c: HQBLCompanion) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      // 大图固定高度：无图也占位不塌陷，点开看大图
      Button { if !c.portraitUrl.isEmpty { fullPhotoUrl = c.portraitUrl } } label: {
        Group {
          if !c.portraitUrl.isEmpty, let url = URL(string: c.portraitUrl) {
            HQBLCachedImage(url: url, maxPixel: 1080)
          } else {
            ZStack {
              HQBLTheme.cardAlt
              VStack(spacing: 8) {
                Text(String(c.name.prefix(1)))
                  .font(.system(size: 56 * HQ_FS(), weight: .bold))
                  .foregroundColor(HQBLTheme.gold)
                Text("她还没有形象照").font(.system(size: 13 * HQ_FS()))
                  .foregroundColor(HQBLTheme.muted)
              }
            }
          }
        }
        .frame(maxWidth: .infinity).frame(height: 320).clipped().cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16)
          .stroke(HQBLTheme.gold.opacity(0.5), lineWidth: 1))
      }
      .buttonStyle(.plain)
      Text("\(c.name) · \(c.age)岁")
        .font(.system(size: 20 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
      Text(c.detailLine)
        .font(.system(size: 13 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.75))
      Text("\(c.modeLine) · 强度 \(c.libido) / 开放度 \(c.openness) / 接受度 \(c.nudity) · 声音 \(c.voice.isEmpty ? "晴晴音" : c.voice)")
        .font(.system(size: 13 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.75))
      HStack(spacing: 12) {
        Button("和她聊天") { Task { await store.openChat(c.id) } }
          .font(.system(size: 15 * HQ_FS(), weight: .bold))
          .frame(maxWidth: .infinity).padding(.vertical, 12)
          .blPrimary()
        Button("编辑设定") { editingId = c.id; showBuild = true }
          .font(.system(size: 15 * HQ_FS(), weight: .semibold))
          .frame(maxWidth: .infinity).padding(.vertical, 12)
          .blSecondary()
      }
    }
    .blCard()
  }

  /// 她的形象照独立分区（当前图 / 换形象照），与安卓首页顺序一致
  private func portraitSection(_ c: HQBLCompanion) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("她的形象照")
        .font(.system(size: 17 * HQ_FS(), weight: .bold))
        .foregroundColor(HQBLTheme.gold)
      HQBLPortraitPicker(store: store, companion: c)
    }
    .blCard()
  }

  /// 版本更新区（当前版本 / 检查更新），在主动问候之后、再打造一位之前
  private var versionSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("版本更新")
        .font(.system(size: 16 * HQ_FS(), weight: .bold))
        .foregroundColor(HQBLTheme.gold)
      HStack(spacing: 12) {
        Text("当前版本 \(HQ_BL_ALIGN_VERSION)")
          .font(.system(size: 14 * HQ_FS())).foregroundColor(HQ_TEXT)
        Spacer()
        Button(store.checkingUpdate ? "检查中…" : "检查更新") {
          Task { await store.checkUpdate() }
        }
        .font(.system(size: 14 * HQ_FS(), weight: .semibold))
        .padding(.horizontal, 16).padding(.vertical, 9)
        .blSecondary()
        .disabled(store.checkingUpdate)
      }
      if !store.updateMsg.isEmpty {
        Text(store.updateMsg).font(.system(size: 12 * HQ_FS()))
          .foregroundColor(HQ_TEXT.opacity(0.7))
      }
    }
    .blCard()
  }

  private func companionRow(_ c: HQBLCompanion) -> some View {
    HStack(spacing: 10) {
      if !c.portraitUrl.isEmpty, let url = URL(string: c.portraitUrl) {
        HQBLCachedImage(url: url, maxPixel: 160)
          .frame(width: 52, height: 52).clipShape(Circle())
      } else {
        Text(String(c.name.prefix(1)))
          .font(.system(size: 20 * HQ_FS(), weight: .bold)).foregroundColor(.white)
          .frame(width: 52, height: 52).background(HQBLTheme.rose).clipShape(Circle())
      }
      VStack(alignment: .leading, spacing: 2) {
        Text("\(c.name) · \(c.age)岁")
          .font(.system(size: 15 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
        Text("\(c.ethnicity) · \(c.bodyType) · \(c.modeLine)")
          .font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.65))
          .lineLimit(1)
      }
      Spacer()
      Button("聊天") { Task { await store.openChat(c.id) } }
        .font(.system(size: 14 * HQ_FS(), weight: .bold))
        .padding(.horizontal, 16).padding(.vertical, 9)
        .blPrimary()
      Button("编辑") { editingId = c.id; showBuild = true }
        .font(.system(size: 14 * HQ_FS(), weight: .semibold))
        .padding(.horizontal, 12).padding(.vertical, 9)
        .blSecondary()
    }
    .blCard()
  }

  private var presetsShelf: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("现成角色")
        .font(.system(size: 17 * HQ_FS(), weight: .bold))
        .foregroundColor(HQBLTheme.gold)
      Text("挑一位，点开就能聊——每位都有自己的故事。")
        .font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.65))
      if !store.adoptErr.isEmpty {
        Text(store.adoptErr).font(.system(size: 13 * HQ_FS())).foregroundColor(.red)
      }
      if store.presets.isEmpty {
        // 拉取失败/为空不静默消失：给状态与重试
        VStack(alignment: .leading, spacing: 8) {
          Text(store.presetsLoaded
            ? (store.presetsErr.isEmpty ? "暂时没有现成角色。" : store.presetsErr)
            : "正在加载现成角色…")
            .font(.system(size: 13 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.75))
          Button("重新加载现成角色") { Task { await store.loadPresets() } }
            .font(.system(size: 13 * HQ_FS(), weight: .semibold))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .blSecondary()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .blCard()
      } else {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
          ForEach(store.presets) { p in
            VStack(alignment: .leading, spacing: 6) {
              // 照片固定高度：无图占位不塌陷
              Group {
                if !p.portraitUrl.isEmpty, let url = URL(string: p.portraitUrl) {
                  HQBLCachedImage(url: url, maxPixel: 480)
                } else {
                  ZStack {
                    HQBLTheme.cardAlt
                    Text(String(p.name.prefix(1)))
                      .font(.system(size: 36 * HQ_FS(), weight: .bold))
                      .foregroundColor(HQBLTheme.gold)
                  }
                }
              }
              .frame(maxWidth: .infinity).frame(height: 140).clipped().cornerRadius(12)
              Text("\(p.name) · \(p.age)岁")
                .font(.system(size: 15 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
                .lineLimit(1)
              // 一句故事预留三行高，卡片不参差
              Text(p.hook.isEmpty ? " " : p.hook)
                .font(.system(size: 12 * HQ_FS()))
                .foregroundColor(HQ_TEXT.opacity(0.75)).lineLimit(3)
                .frame(height: 48, alignment: .topLeading)
              // 性格标签（非截断文本）；无标签也预留一行高
              let tags = p.personality
                .components(separatedBy: CharacterSet(charactersIn: "、,，/ "))
                .filter { !$0.isEmpty }
              if tags.isEmpty {
                Color.clear.frame(height: 22)
              } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 58), spacing: 6)],
                          alignment: .leading, spacing: 6) {
                  ForEach(Array(tags.prefix(4)), id: \.self) { tag in
                    Text(tag)
                      .font(.system(size: 11 * HQ_FS()))
                      .foregroundColor(HQBLTheme.gold)
                      .lineLimit(1)
                      .padding(.horizontal, 8).padding(.vertical, 3)
                      .background(HQBLTheme.cardAlt).cornerRadius(999)
                      .overlay(RoundedRectangle(cornerRadius: 999)
                        .stroke(HQBLTheme.gold.opacity(0.55),
                                style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                  }
                }
                .frame(minHeight: 22, alignment: .topLeading)
              }
              if !p.adoptedCompanionId.isEmpty {
                Button("继续聊天") { Task { await store.openChat(p.adoptedCompanionId) } }
                  .font(.system(size: 14 * HQ_FS(), weight: .bold))
                  .frame(maxWidth: .infinity).padding(.vertical, 9)
                  .blPrimary()
              } else {
                Button(store.adopting ? "领养中…" : "和她聊天") {
                  Task { await store.adoptPreset(p) }
                }
                .font(.system(size: 14 * HQ_FS(), weight: .bold))
                .frame(maxWidth: .infinity).padding(.vertical, 9)
                .blPrimary()
                .disabled(store.adopting)
              }
            }
            .blCard()
          }
        }
      }
    }
  }

  private var greetSettings: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("主动问候")
        .font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(HQ_ACCENT)
      HStack(spacing: 8) {
        ForEach([("off", "关"), ("daily", "每天一次"), ("twice", "早晚各一次")], id: \.0) { opt in
          Button(opt.1) { Task { await store.setGreetFreq(opt.0) } }
            .font(.system(size: 13 * HQ_FS(),
                          weight: store.greetFreq == opt.0 ? .bold : .regular))
            .foregroundColor(store.greetFreq == opt.0 ? .white : HQBLTheme.gold)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(store.greetFreq == opt.0 ? HQBLTheme.rose
                        : HQBLTheme.cardAlt.opacity(0.55)).cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16)
              .stroke(HQBLTheme.gold.opacity(0.85),
                      style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
        }
      }
      if !store.greetErr.isEmpty {
        Text(store.greetErr).font(.system(size: 12 * HQ_FS())).foregroundColor(.red)
      }
      Text("她会在你打开 App、进入和她的聊天时主动问候你（早安 / 晚安）。先说实话：这不是手机推送通知，App 不打开就不会响。")
        .font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.65))
    }
    .blCard()
  }
}

// MARK: - 形象照三换法（上传/内置头像/按设定生成）

struct HQBLPortraitPicker: View {
  private var HQ_TEXT: Color { HQBLTheme.text }
  private var HQ_GOLD: Color { HQBLTheme.gold }
  private var HQ_ACCENT: Color { HQBLTheme.gold }
  private var HQ_CARD: Color { HQBLTheme.cardAlt }
  @ObservedObject var store: HQBLStore
  let companion: HQBLCompanion
  @State private var open = false
  @State private var busy = false
  @State private var msg = ""
  @State private var photoItem: PhotosPickerItem? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        if !companion.portraitUrl.isEmpty, let url = URL(string: companion.portraitUrl) {
          HQBLCachedImage(url: url, maxPixel: 160)
            .frame(width: 48, height: 48).clipShape(Circle())
        } else {
          Text(String(companion.name.prefix(1)))
            .font(.system(size: 18 * HQ_FS(), weight: .bold)).foregroundColor(.white)
            .frame(width: 48, height: 48).background(HQBLTheme.rose).clipShape(Circle())
        }
        VStack(alignment: .leading, spacing: 2) {
          Text(companion.portraitUrl.isEmpty ? "她还没有形象照" : "现在用的就是这张")
            .font(.system(size: 13 * HQ_FS())).foregroundColor(HQ_TEXT)
          Text("换形象照后，下次发照片会重新取参照。")
            .font(.system(size: 11 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.6))
        }
        Spacer()
        Button(open ? "收起" : "换形象照") { open.toggle() }
          .font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_ACCENT)
      }
      if open {
        if busy {
          HStack(spacing: 8) {
            ProgressView().tint(HQ_GOLD)
            Text("正在换上新形象照…").font(.system(size: 13 * HQ_FS()))
              .foregroundColor(HQ_TEXT.opacity(0.75))
          }
        }
        Button("用内置头像（粉色花朵裙、花冠、长麻花辫）") {
          busy = true; msg = ""
          Task {
            msg = await store.useBundledAvatar(companionId: companion.id) ?? ""
            busy = false
            if msg.isEmpty { open = false }
          }
        }
        .font(.system(size: 14 * HQ_FS())).foregroundColor(HQ_TEXT)
        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        .background(HQ_CARD).cornerRadius(12).disabled(busy)
        PhotosPicker(selection: $photoItem, matching: .images) {
          Text("从相册上传一张图片（JPG、PNG、WebP、GIF）")
            .font(.system(size: 14 * HQ_FS())).foregroundColor(HQ_TEXT)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(HQ_CARD).cornerRadius(12)
        }
        .disabled(busy)
        .onChange(of: photoItem) { item in
          guard let item else { return }
          busy = true; msg = ""
          Task {
            if let data = try? await item.loadTransferable(type: Data.self) {
              let mime = Self.mimeType(data)
              if ["image/png", "image/jpeg", "image/gif", "image/webp"].contains(mime) {
                // HEIC 等系统格式 mimeType 会判 jpeg，字节须真转 JPEG 再传
                var uploadData = data
                let head = [UInt8](data.prefix(3))
                if mime == "image/jpeg" && !(head.count >= 2 && head[0] == 0xFF && head[1] == 0xD8) {
                  uploadData = UIImage(data: data)?.jpegData(compressionQuality: 0.9) ?? data
                }
                msg = await store.setPortrait(companionId: companion.id,
                                              data: uploadData, mimeType: mime) ?? ""
              } else {
                msg = "这张图片格式不支持，请换 JPG、PNG、WebP 或 GIF。"
              }
            } else {
              msg = "读取图片失败"
            }
            busy = false
            if msg.isEmpty { open = false }
            photoItem = nil
          }
        }
        Button(busy ? "正在生成…" : "按她的设定重新生成一张") {
          busy = true; msg = ""
          Task {
            msg = await store.generatePortrait(companionId: companion.id) ?? ""
            busy = false
            if msg.isEmpty { open = false }
          }
        }
        .font(.system(size: 14 * HQ_FS())).foregroundColor(HQ_TEXT)
        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        .background(HQ_CARD).cornerRadius(12).disabled(busy)
      }
      if !msg.isEmpty {
        Text(msg).font(.system(size: 13 * HQ_FS())).foregroundColor(.red)
      }
    }
  }

  static func mimeType(_ data: Data) -> String {
    let bytes = [UInt8](data.prefix(12))
    if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 { return "image/jpeg" }
    if bytes.count >= 4 && bytes[0] == 0x89 && bytes[1] == 0x50 { return "image/png" }
    if bytes.count >= 3 && bytes[0] == 0x47 && bytes[1] == 0x49 { return "image/gif" }
    if bytes.count >= 12 && bytes[0] == 0x52 && bytes[8] == 0x57 { return "image/webp" }
    // HEIC 等转 JPEG 再传
    if let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.9) {
      _ = jpeg
      return "image/jpeg"
    }
    return "application/octet-stream"
  }
}

// MARK: - 聊天页

struct HQBLChatView: View {
  private var HQ_TEXT: Color { HQBLTheme.text }
  private var HQ_GOLD: Color { HQBLTheme.gold }
  private var HQ_ACCENT: Color { HQBLTheme.gold }
  private var HQ_CARD: Color { HQBLTheme.cardAlt }
  @ObservedObject var store: HQBLStore
  @ObservedObject var call: HQBLCall
  let companion: HQBLCompanion
  let onEdit: () -> Void
  let onFullPhoto: (String) -> Void
  @State private var panel = "" // photo / quick / video
  @State private var confirmClear = false
  @State private var customOutfit = ""
  @State private var customScene = ""

  var body: some View {
    VStack(spacing: 0) {
      header
      chatList
      storiesRow
      if confirmClear {
        VStack(spacing: 10) {
          Text("确认清空和她的全部聊天记录？")
            .font(.system(size: 14 * HQ_FS())).foregroundColor(HQ_TEXT)
          HStack(spacing: 12) {
            Button("确认清空") {
              confirmClear = false
              Task { await store.clearChat() }
            }
            .font(.system(size: 14 * HQ_FS(), weight: .bold)).foregroundColor(.white)
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(Color.red).cornerRadius(10)
            Button("取消") { confirmClear = false }
              .foregroundColor(HQ_TEXT)
              .frame(maxWidth: .infinity).padding(.vertical, 10)
              .background(HQ_CARD).cornerRadius(10)
          }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
      } else {
        Button("清空和她的聊天记录") { confirmClear = true }
          .font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.55))
          .padding(.vertical, 6)
      }
      panelButtons
      if panel == "photo" { photoPanel }
      if panel == "quick" { quickPanel }
      if panel == "video" { videoPanel }
      if !store.suggestions.isEmpty && !store.sending { suggestionBar }
      inputBar
    }
  }

  private var header: some View {
    HStack(spacing: 10) {
      Button("‹") { call.endSilently(); Task { await store.closeChat() } }
        .font(.system(size: 26 * HQ_FS(), weight: .bold)).foregroundColor(HQ_ACCENT)
      Button { if !companion.portraitUrl.isEmpty { onFullPhoto(companion.portraitUrl) } } label: {
        Group {
          if !companion.portraitUrl.isEmpty, let url = URL(string: companion.portraitUrl) {
            HQBLCachedImage(url: url, maxPixel: 160)
          } else {
            Text(String(companion.name.prefix(1)))
              .font(.system(size: 17 * HQ_FS(), weight: .bold)).foregroundColor(.white)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .background(HQBLTheme.rose)
          }
        }
        .frame(width: 42, height: 42).clipShape(Circle())
        .overlay(Circle().stroke(HQBLTheme.gold.opacity(0.6), lineWidth: 1))
      }.buttonStyle(.plain)
      VStack(alignment: .leading, spacing: 1) {
        Text("\(companion.name) · \(companion.age)岁")
          .font(.system(size: 15 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
          .lineLimit(1)
        Text(companion.modeLine)
          .font(.system(size: 11 * HQ_FS())).foregroundColor(HQBLTheme.gold.opacity(0.85))
          .lineLimit(1)
      }
      Spacer()
      Menu {
        ForEach(HQBLData.voices, id: \.0) { voice in
          Button((companion.voice == voice.0 ? "✓ " : "") + voice.0) {
            Task { await store.changeVoice(voice.0) }
          }
        }
      } label: {
        Text("音色").font(.system(size: 13 * HQ_FS(), weight: .semibold))
          .foregroundColor(HQ_ACCENT)
      }
      // 语音开关（持久化，见 store.toggleVoice）
      Button { store.toggleVoice() } label: {
        HStack(spacing: 4) {
          Image(systemName: store.voiceOn ? "speaker.wave.2.fill" : "speaker.slash.fill")
          Text(store.voiceOn ? "语音开" : "语音关")
        }
        .font(.system(size: 13 * HQ_FS(), weight: .semibold))
        .foregroundColor(store.voiceOn ? .white : HQBLTheme.gold)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(store.voiceOn ? HQBLTheme.rose : HQBLTheme.cardAlt.opacity(0.55))
        .cornerRadius(999)
        .overlay(RoundedRectangle(cornerRadius: 999)
          .stroke(HQBLTheme.gold.opacity(0.85),
                  style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
      }
      Button("设定") { call.endSilently(); onEdit() }
        .font(.system(size: 13 * HQ_FS(), weight: .semibold))
        .padding(.horizontal, 10).padding(.vertical, 6)
        .blSecondary()
    }
    .padding(.horizontal, 14).padding(.vertical, 10)
    .background(HQBLTheme.bgTop.opacity(0.92))
    .overlay(alignment: .bottom) {
      Rectangle().fill(HQBLTheme.gold.opacity(0.35)).frame(height: 1)
    }
  }

  private var chatList: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 10) {
          if store.hasMore {
            Button(store.loadingEarlier ? "正在加载…" : "加载更早的聊天记录") {
              Task { await store.loadEarlier() }
            }
            .font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_ACCENT)
            .disabled(store.loadingEarlier)
            .padding(.vertical, 6)
          }
          if store.messages.isEmpty && store.sysNotes.isEmpty {
            VStack(spacing: 10) {
              Group {
                if !companion.portraitUrl.isEmpty, let url = URL(string: companion.portraitUrl) {
                  HQBLCachedImage(url: url, maxPixel: 320)
                } else {
                  Text(String(companion.name.prefix(1)))
                    .font(.system(size: 38 * HQ_FS(), weight: .bold)).foregroundColor(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(HQBLTheme.rose)
                }
              }
              .frame(width: 96, height: 96).clipShape(Circle())
              .overlay(Circle().stroke(HQBLTheme.gold.opacity(0.6), lineWidth: 1.5))
              Text(companion.name)
                .font(.system(size: 20 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
              Text(companion.detailLine)
                .font(.system(size: 13 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.7))
              Text("和她打个招呼吧，她一直在等你。")
                .font(.system(size: 13 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.65))
              HStack(spacing: 8) {
                ForEach(hqBLOpeners(mode: companion.mode), id: \.self) { opener in
                  Button(opener) { Task { await store.sendText(opener) } }
                    .font(.system(size: 13 * HQ_FS())).foregroundColor(HQ_TEXT)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(HQ_CARD).cornerRadius(16)
                    .overlay(RoundedRectangle(cornerRadius: 16)
                      .stroke(HQ_GOLD.opacity(0.45), lineWidth: 1))
                }
              }
            }
            .padding(.top, 24)
          }
          ForEach(store.messages) { m in bubble(m).id(m.id) }
          ForEach(Array(store.sysNotes.enumerated()), id: \.offset) { _, note in
            Text(note)
              .font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.7))
              .frame(maxWidth: .infinity)
              .padding(.horizontal, 20)
          }
          if store.sending {
            HStack {
              Text("她正在输入…")
                .font(.system(size: 14 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.75))
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(HQ_CARD).cornerRadius(16)
              Spacer()
            }
          }
          if !store.mediaNote.isEmpty {
            Text(store.mediaNote)
              .font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.7))
              .frame(maxWidth: .infinity).padding(.horizontal, 20)
          }
          Color.clear.frame(height: 1).id("hqbl-bottom")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
      }
      // 只在最新一条变化时滚底：加载更早记录（往前插）不跳走
      .onChange(of: store.messages.last?.id) { _ in
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
          withAnimation { proxy.scrollTo("hqbl-bottom", anchor: .bottom) }
        }
      }
      .onAppear {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
          proxy.scrollTo("hqbl-bottom", anchor: .bottom)
        }
      }
    }
  }

  private var herAvatar: some View {
    Group {
      if !companion.portraitUrl.isEmpty, let url = URL(string: companion.portraitUrl) {
        HQBLCachedImage(url: url, maxPixel: 120)
      } else {
        Text(String(companion.name.prefix(1)))
          .font(.system(size: 14 * HQ_FS(), weight: .bold)).foregroundColor(.white)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(HQBLTheme.rose)
      }
    }
    .frame(width: 34, height: 34).clipShape(Circle())
    .overlay(Circle().stroke(HQBLTheme.gold.opacity(0.55), lineWidth: 1))
  }

  private func bubble(_ m: HQBLMessage) -> some View {
    HStack(alignment: .top, spacing: 8) {
      if m.isMine {
        Spacer(minLength: 52)
      } else {
        herAvatar
      }
      VStack(alignment: m.isMine ? .trailing : .leading, spacing: 5) {
        if !m.imageUrl.isEmpty, let url = URL(string: m.imageUrl) {
          // 图片+配文一体卡：图片区固定 240×300 占位，加载前后不跳动
          VStack(alignment: .leading, spacing: 0) {
            Button { onFullPhoto(m.imageUrl) } label: {
              HQBLCachedImage(url: url, maxPixel: 720)
                .frame(width: 240, height: 300).clipped()
            }.buttonStyle(.plain)
            if !m.content.isEmpty {
              Text(hqBLRichText(m.content))
                .font(.system(size: 14 * HQ_FS())).foregroundColor(HQ_TEXT)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(width: 240, alignment: .leading)
                .textSelection(.enabled)
            }
          }
          .background(m.isMine ? HQBLTheme.rose : HQBLTheme.roseDark)
          .cornerRadius(16)
          .overlay(RoundedRectangle(cornerRadius: 16)
            .stroke(HQBLTheme.gold.opacity(0.4), lineWidth: 1))
        } else if !m.videoUrl.isEmpty, let url = URL(string: m.videoUrl) {
          VStack(alignment: .leading, spacing: 0) {
            HQBLVideoPlayer(url: url)
              .frame(width: 240, height: 320).clipped()
            if !m.content.isEmpty {
              Text(hqBLRichText(m.content))
                .font(.system(size: 14 * HQ_FS())).foregroundColor(HQ_TEXT)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(width: 240, alignment: .leading)
                .textSelection(.enabled)
            }
          }
          .background(m.isMine ? HQBLTheme.rose : HQBLTheme.roseDark)
          .cornerRadius(16)
          .overlay(RoundedRectangle(cornerRadius: 16)
            .stroke(HQBLTheme.gold.opacity(0.4), lineWidth: 1))
        } else if !m.content.isEmpty {
          // 自己玫红右、对方深红左（带头像）
          Text(hqBLRichText(m.content))
            .font(.system(size: 15 * HQ_FS()))
            .foregroundColor(.white)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(m.isMine ? HQBLTheme.rose : HQBLTheme.roseDark)
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16)
              .stroke(HQBLTheme.gold.opacity(m.isMine ? 0.25 : 0.45), lineWidth: 1))
            .textSelection(.enabled)
        }
        if !m.isMine {
          Button(store.playingId == m.id ? "⏸ 正在播放，点一下停" : "▶ 听她说这句") {
            Task { await store.playOrFetch(m) }
          }
          .font(.system(size: 12 * HQ_FS(), weight: .semibold))
          .foregroundColor(HQBLTheme.gold)
          if store.audioNoteId == m.id {
            Text("语音暂未接通").font(.system(size: 11 * HQ_FS()))
              .foregroundColor(HQ_TEXT.opacity(0.6))
          }
        }
      }
      if !m.isMine { Spacer(minLength: 52) }
    }
    .frame(maxWidth: .infinity, alignment: m.isMine ? .trailing : .leading)
  }

  private var storiesRow: some View {
    Group {
      if !store.stories.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("✦ 和她开始一个故事")
            .font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_ACCENT)
            .padding(.horizontal, 14)
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
              ForEach(store.stories) { story in
                Button { Task { await store.startStory(story) } } label: {
                  VStack(alignment: .leading, spacing: 3) {
                    Text(story.title)
                      .font(.system(size: 14 * HQ_FS(), weight: .semibold))
                      .foregroundColor(HQ_TEXT).lineLimit(1)
                    if !story.hook.isEmpty {
                      Text(story.hook)
                        .font(.system(size: 11 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.65))
                        .lineLimit(2)
                    }
                  }
                  .frame(width: 160, alignment: .leading)
                  .blCard()
                }.buttonStyle(.plain)
              }
            }
            .padding(.horizontal, 14)
          }
        }
        .padding(.vertical, 6)
      }
    }
  }

  private var panelButtons: some View {
    HStack(spacing: 8) {
      panelButton("让她发照片", key: "photo")
      panelButton("📷 换装自拍", key: "quick")
      panelButton("让她拍视频", key: "video")
      Button("📞 语音通话") {
        panel = ""
        Task { await call.start(companion: companion) }
      }
      .font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
      .frame(maxWidth: .infinity).padding(.vertical, 10)
      .background(HQ_CARD).cornerRadius(12)
    }
    .padding(.horizontal, 14).padding(.vertical, 6)
  }

  private func panelButton(_ title: String, key: String) -> some View {
    Button(title) { panel = panel == key ? "" : key }
      .font(.system(size: 13 * HQ_FS(), weight: panel == key ? .bold : .semibold))
      .foregroundColor(panel == key ? .white : HQBLTheme.gold)
      .frame(maxWidth: .infinity).padding(.vertical, 10)
      .background(panel == key ? HQBLTheme.rose : HQ_CARD).cornerRadius(12)
      .overlay(RoundedRectangle(cornerRadius: 12)
        .stroke(HQBLTheme.gold.opacity(0.85),
                style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
  }

  private func chipFlow(_ values: [String], selected: String,
                        onPick: @escaping (String) -> Void) -> some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
      ForEach(values, id: \.self) { v in
        Button(v) { onPick(v) }
          .font(.system(size: 13 * HQ_FS(), weight: selected == v ? .bold : .regular))
          .foregroundColor(selected == v ? .white : HQ_TEXT)
          .padding(.horizontal, 10).padding(.vertical, 7)
          .background(selected == v ? HQBLTheme.rose : HQ_CARD).cornerRadius(16)
          .overlay(RoundedRectangle(cornerRadius: 16)
            .stroke(HQBLTheme.gold.opacity(0.85),
                    style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
      }
    }
  }

  private var photoPanel: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        Text("让她发照片").font(.system(size: 16 * HQ_FS(), weight: .bold))
          .foregroundColor(HQ_TEXT)
        HStack(spacing: 8) {
          Button("原图参照 · 最像她") {
            store.photoModel = "precise"
            UserDefaults.standard.set("precise", forKey: "hq-bl-photo-model")
          }
          .font(.system(size: 13 * HQ_FS(), weight: store.photoModel == "precise" ? .bold : .regular))
          .foregroundColor(store.photoModel == "precise" ? .white : HQ_TEXT)
          .frame(maxWidth: .infinity).padding(.vertical, 10)
          .background(store.photoModel == "precise" ? HQBLTheme.rose : HQ_CARD).cornerRadius(12)
          Button("极速文字 · 约1–2分钟") {
            store.photoModel = "fast"
            UserDefaults.standard.set("fast", forKey: "hq-bl-photo-model")
          }
          .font(.system(size: 13 * HQ_FS(), weight: store.photoModel == "fast" ? .bold : .regular))
          .foregroundColor(store.photoModel == "fast" ? .white : HQ_TEXT)
          .frame(maxWidth: .infinity).padding(.vertical, 10)
          .background(store.photoModel == "fast" ? HQBLTheme.rose : HQ_CARD).cornerRadius(12)
        }
        Text(store.photoModel == "precise"
          ? "拿她的形象照原图当参照生成，脸、发型、发色、妆容都还是她本人，最像；就是慢，要等十几分钟。万一没拍成，她会在聊天里告诉你。"
          : "按她的脸部特征文字直接生成，不用形象照原图，大约一两分钟就好；代价是脸和本人会有差别、没那么像。想要最像她的，选原图参照。")
          .font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.7))
        if companion.portraitUrl.isEmpty {
          Text("她还没有形象照，两种方式都会按她的文字设定生成，速度差不多。")
            .font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_ACCENT)
        }
        Text("服装（共 74 种，按类别分好了）当前：\(store.outfit)")
          .font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
        ForEach(HQBLData.outfitGroups, id: \.0) { group in
          Text(group.0).font(.system(size: 12 * HQ_FS(), weight: .semibold))
            .foregroundColor(HQ_TEXT.opacity(0.65))
          chipFlow(group.1, selected: store.outfit) { store.outfit = $0; customOutfit = "" }
        }
        TextField("或自己写服装（1-60字）", text: $customOutfit)
          .blInput()
          .onChange(of: customOutfit) { v in
            if !v.trimmingCharacters(in: .whitespaces).isEmpty { store.outfit = v }
          }
        Text("场景（共 72 种，按类别分好了）当前：\(store.scene)")
          .font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
        ForEach(HQBLData.sceneGroups, id: \.0) { group in
          Text(group.0).font(.system(size: 12 * HQ_FS(), weight: .semibold))
            .foregroundColor(HQ_TEXT.opacity(0.65))
          chipFlow(group.1, selected: store.scene) { store.scene = $0; customScene = "" }
        }
        TextField("或自己写场景（1-60字）", text: $customScene)
          .blInput()
          .onChange(of: customScene) { v in
            if !v.trimmingCharacters(in: .whitespaces).isEmpty { store.scene = v }
          }
        HStack(spacing: 12) {
          Button("让她拍给我看") {
            panel = ""
            Task { await store.sendPhoto() }
          }
          .font(.system(size: 15 * HQ_FS(), weight: .bold))
          .frame(maxWidth: .infinity).padding(.vertical, 12)
          .blPrimary()
          Button("取消") { panel = "" }
            .foregroundColor(HQ_TEXT)
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(HQ_CARD).cornerRadius(12)
        }
      }
      .padding(14)
    }
    .frame(maxHeight: 420)
  }

  private var quickPanel: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("换装自拍").font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
      Text("当前这一套：\(store.outfit) · \(store.scene)（\(store.photoModel == "precise" ? "原图参照 · 最像她" : "极速文字 · 约1–2分钟")，和照片面板共用设置）。点「拍」就用这一套；想换，点下面的服装选好，再点一个场景就直接开拍。")
        .font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.7))
      Text("服装").font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
      chipFlow(HQBLData.quickOutfits, selected: store.outfit) { store.outfit = $0 }
      Text("场景（点一下就开拍）")
        .font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
      chipFlow(HQBLData.quickScenes, selected: store.scene) { scene in
        store.scene = scene
        panel = ""
        Task { await store.sendPhoto() }
      }
      HStack(spacing: 12) {
        Button("📷 就穿这套，拍给我看") {
          panel = ""
          Task { await store.sendPhoto() }
        }
        .font(.system(size: 15 * HQ_FS(), weight: .bold))
        .frame(maxWidth: .infinity).padding(.vertical, 12)
        .blPrimary()
        Button("取消") { panel = "" }
          .foregroundColor(HQ_TEXT)
          .frame(maxWidth: .infinity).padding(.vertical, 12)
          .background(HQ_CARD).cornerRadius(12)
      }
    }
    .padding(14)
  }

  private var videoPanel: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("让她拍视频").font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
      Text("免费生成：有她的形象照时，拿形象照当第一帧动起来，最像她；还没有形象照就按她的样子用文字生成。免费服务每天有额度、要排队，一般几分钟，好了就会出现在这里。")
        .font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.7))
      Text("想让她做什么（可改）")
        .font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
      chipFlow(HQBLData.videoBriefs, selected: store.brief) { store.brief = $0 }
      TextField("视频内容（最多200字）", text: $store.brief).blInput()
      HStack(spacing: 12) {
        Button("开始生成视频") {
          panel = ""
          Task { await store.sendVideo() }
        }
        .font(.system(size: 15 * HQ_FS(), weight: .bold))
        .frame(maxWidth: .infinity).padding(.vertical, 12)
        .blPrimary()
        .disabled(store.brief.trimmingCharacters(in: .whitespaces).isEmpty)
        Button("取消") { panel = "" }
          .foregroundColor(HQ_TEXT)
          .frame(maxWidth: .infinity).padding(.vertical, 12)
          .background(HQ_CARD).cornerRadius(12)
      }
    }
    .padding(14)
  }

  private var suggestionBar: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(store.suggestions, id: \.self) { s in
          Button(s) { Task { await store.sendText(s) } }
            .font(.system(size: 13 * HQ_FS())).foregroundColor(HQ_TEXT)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(HQ_CARD).cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16)
              .stroke(HQ_GOLD.opacity(0.45), lineWidth: 1))
        }
      }
      .padding(.horizontal, 14).padding(.vertical, 6)
    }
  }

  private var inputBar: some View {
    HStack(alignment: .bottom, spacing: 8) {
      TextField("和\(companion.name)说点什么…", text: $store.draft, axis: .vertical)
        .lineLimit(1...4)
        .blInput()
        .onChange(of: store.draft) { _ in store.draftChanged() }
      Button(store.sending ? "发送中" : "发送") {
        Task { await store.sendText(store.draft) }
      }
      .font(.system(size: 15 * HQ_FS(), weight: .bold))
      .padding(.horizontal, 16).padding(.vertical, 11)
      .blPrimary()
      .disabled(store.sending ||
        store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .padding(.horizontal, 14).padding(.vertical, 10)
  }
}

// 视频消息播放（AVPlayerLayer 容器，点按播放/暂停）
struct HQBLVideoPlayer: UIViewRepresentable {
  let url: URL
  func makeUIView(context: Context) -> HQBLVideoView { HQBLVideoView(url: url) }
  func updateUIView(_ view: HQBLVideoView, context: Context) { view.setURL(url) }
  static func dismantleUIView(_ view: HQBLVideoView, coordinator: ()) { view.stop() }
}
final class HQBLVideoView: UIView {
  private let player: AVPlayer
  private var layerRef: AVPlayerLayer?
  private var currentURL: URL
  init(url: URL) {
    currentURL = url
    player = AVPlayer(url: url)
    super.init(frame: .zero)
    backgroundColor = .black
    let layer = AVPlayerLayer(player: player)
    layer.videoGravity = .resizeAspectFill
    self.layer.addSublayer(layer)
    layerRef = layer
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggle)))
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  override func layoutSubviews() {
    super.layoutSubviews()
    layerRef?.frame = bounds
  }
  func setURL(_ url: URL) {
    guard url != currentURL else { return }
    currentURL = url
    player.pause()
    player.replaceCurrentItem(with: AVPlayerItem(url: url))
  }
  func stop() { player.pause(); player.replaceCurrentItem(with: nil) }
  @objc private func toggle() {
    if player.timeControlStatus == .playing { player.pause() }
    else {
      if let item = player.currentItem, item.duration.isNumeric,
         player.currentTime() >= item.duration - CMTime(seconds: 0.2, preferredTimescale: 600) {
        player.seek(to: .zero)  // 播完再点从头播
      }
      try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
      try? AVAudioSession.sharedInstance().setActive(true)
      player.play()
    }
  }
}

// MARK: - 打造/编辑（全设定表单 + 情景卡 + 记忆卡 + 删除）

struct HQBLBuildView: View {
  private var HQ_TEXT: Color { HQBLTheme.text }
  private var HQ_GOLD: Color { HQBLTheme.gold }
  private var HQ_ACCENT: Color { HQBLTheme.gold }
  private var HQ_CARD: Color { HQBLTheme.cardAlt }
  private var HQ_BG1: Color { HQBLTheme.bgTop }
  private var HQ_BG2: Color { HQBLTheme.bgBottom }
  @ObservedObject var store: HQBLStore
  let editingId: String?
  let onDone: () -> Void
  @State private var form = HQBLForm()
  @State private var customScenario = ""
  @State private var showScenarios = false
  @State private var memoryFacts = ""
  @State private var memoryMsg = ""
  @State private var formErr = ""
  @State private var saveBusy = false
  @State private var confirmDelete = false
  @State private var deleteBusy = false
  @State private var memoryBusy = false
  @State private var initialForm = HQBLForm()
  @State private var initialMemory = ""
  @State private var confirmDiscard = false
  private var isDirty: Bool { form != initialForm || memoryFacts != initialMemory }

  private var companion: HQBLCompanion? {
    editingId.flatMap { id in store.companions.first { $0.id == id } }
  }

  /// 编辑进度：名字/样子/身材/性格/模式/声音/欲望七段完成度
  private var formProgress: Double {
    var done = 0.0
    let name = form.name.trimmingCharacters(in: .whitespaces)
    if !name.isEmpty && name.count <= 30 { done += 1 }
    if !form.ethnicity.isEmpty && !form.hairColor.isEmpty
      && !form.hairStyle.isEmpty && !form.makeup.isEmpty { done += 1 }
    if !form.bodyType.isEmpty && !form.bust.isEmpty && !form.hips.isEmpty { done += 1 }
    if !form.personality.isEmpty { done += 1 }
    if !form.mode.isEmpty
      && (form.mode != "角色扮演" || !form.scenario.isEmpty) { done += 1 }
    if !form.voice.isEmpty { done += 1 }
    if (1...5).contains(form.libido) && (1...5).contains(form.openness)
      && (1...5).contains(form.nudity) { done += 1 }
    return done / 7
  }
  private var progressBar: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text("设定进度").font(.system(size: 12 * HQ_FS(), weight: .semibold))
          .foregroundColor(HQBLTheme.gold)
        Spacer()
        Text("\(Int((formProgress * 100).rounded()))%")
          .font(.system(size: 12 * HQ_FS(), weight: .bold))
          .foregroundColor(HQ_TEXT)
      }
      GeometryReader { geo in
        ZStack(alignment: .leading) {
          RoundedRectangle(cornerRadius: 5).fill(HQBLTheme.cardAlt)
          RoundedRectangle(cornerRadius: 5)
            .fill(LinearGradient(colors: [HQBLTheme.rose, HQBLTheme.gold],
                                 startPoint: .leading, endPoint: .trailing))
            .frame(width: geo.size.width * CGFloat(formProgress))
        }
      }
      .frame(height: 9)
    }
    .padding(.horizontal, 16).padding(.bottom, 10)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("‹ 返回") {
          if isDirty && !saveBusy { confirmDiscard = true } else { onDone() }
        }.foregroundColor(HQ_ACCENT)
        Spacer()
        Text(editingId == nil ? "打造我的 AI 女孩" : "编辑设定")
          .font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
        Spacer()
        Color.clear.frame(width: 52, height: 1)
      }.padding(14)
      progressBar
      if confirmDiscard {
        VStack(spacing: 8) {
          Text("有没保存的修改，确定放弃？")
            .font(.system(size: 14 * HQ_FS())).foregroundColor(HQ_TEXT)
          HStack(spacing: 12) {
            Button("放弃修改") { confirmDiscard = false; onDone() }
              .foregroundColor(.white).frame(maxWidth: .infinity).padding(.vertical, 10)
              .background(Color.red).cornerRadius(10)
            Button("继续编辑") { confirmDiscard = false }
              .foregroundColor(HQ_TEXT).frame(maxWidth: .infinity).padding(.vertical, 10)
              .background(HQ_CARD).cornerRadius(10)
          }
        }.padding(.horizontal, 16).padding(.bottom, 10)
      }
      if showScenarios {
        scenarioPicker
      } else {
        formView
      }
    }
    .background(LinearGradient(colors: [HQ_BG1, HQ_BG2], startPoint: .top, endPoint: .bottom)
      .ignoresSafeArea())
    .onAppear {
      if let companion {
        form = HQBLForm(companion: companion)
        memoryFacts = companion.memoryFacts
      }
      initialForm = form; initialMemory = memoryFacts
    }
  }

  private func chipFlow(_ values: [String], selected: String,
                        onPick: @escaping (String) -> Void) -> some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
      ForEach(values, id: \.self) { v in
        Button(v) { onPick(v) }
          .font(.system(size: 13 * HQ_FS(), weight: selected == v ? .bold : .regular))
          .foregroundColor(selected == v ? .white : HQ_TEXT)
          .padding(.horizontal, 10).padding(.vertical, 7)
          .background(selected == v ? HQBLTheme.rose : HQ_CARD).cornerRadius(16)
          .overlay(RoundedRectangle(cornerRadius: 16)
            .stroke(HQBLTheme.gold.opacity(0.85),
                    style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
      }
    }
  }

  private func sectionTitle(_ title: String) -> some View {
    Text(title).font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(HQ_ACCENT)
  }
  private func fieldLabel(_ title: String) -> some View {
    Text(title).font(.system(size: 13 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.7))
  }

  private var formView: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        if let companion {
          VStack(alignment: .leading, spacing: 8) {
            Text("她的形象照").font(.system(size: 15 * HQ_FS(), weight: .bold))
              .foregroundColor(HQ_ACCENT)
            HQBLPortraitPicker(store: store, companion: companion)
          }.blCard()
          VStack(alignment: .leading, spacing: 8) {
            Text("她记住的事").font(.system(size: 15 * HQ_FS(), weight: .bold))
              .foregroundColor(HQ_ACCENT)
            Text("这是她的长期记忆卡：你说过的事、喜好、重要日子都会记在这儿，聊天时她会自然地用上。聊天聊着聊着她会自己更新这张卡，你也可以在这里手动改。")
              .font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.7))
            TextEditor(text: $memoryFacts)
              .frame(minHeight: 90).padding(6)
              .background(HQ_CARD).cornerRadius(12)
              .foregroundColor(HQ_TEXT).font(.system(size: 14 * HQ_FS()))
              .overlay(alignment: .topLeading) {
                if memoryFacts.isEmpty {
                  Text("她还什么都没记住——多和她聊聊，或者直接在这里写给她")
                    .foregroundColor(HQ_TEXT.opacity(0.4))
                    .font(.system(size: 13 * HQ_FS()))
                    .padding(.horizontal, 11).padding(.vertical, 14)
                    .allowsHitTesting(false)
                }
              }
            Text(memoryFacts.count > 800
              ? "\(memoryFacts.count)/800，超了，删短一点才能保存（不会替你截断）"
              : "\(memoryFacts.count)/800")
              .font(.system(size: 11 * HQ_FS()))
              .foregroundColor(memoryFacts.count > 800 ? .red : HQ_TEXT.opacity(0.5))
            Button(memoryBusy ? "正在保存…" : "保存这张记忆卡") {
              memoryBusy = true
              Task {
                let ok = await store.updateMemory(companionId: companion.id,
                                                  facts: memoryFacts)
                memoryBusy = false
                if ok { initialMemory = memoryFacts }
                memoryMsg = ok ? "保存好了，她记住了。" : "保存失败，检查一下网络再试。"
              }
            }
            .disabled(memoryBusy || memoryFacts.count > 800)
            .opacity(memoryBusy || memoryFacts.count > 800 ? 0.45 : 1)
            .font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_ACCENT)
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(HQ_CARD).cornerRadius(12)
            if !memoryMsg.isEmpty {
              Text(memoryMsg).font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_ACCENT)
            }
          }.blCard()
        }

        sectionTitle("她的样子")
        TextField("给她取个名字，比如：苏晚、Luna…", text: $form.name).blInput()
        let nameCount = form.name.trimmingCharacters(in: .whitespaces).count
        Text(nameCount > 30
          ? "名字最多 30 字，现在 \(nameCount) 字，删短一点才能保存。"
          : "名字 1–30 字（现在 \(nameCount)/30）。")
          .font(.system(size: 11 * HQ_FS()))
          .foregroundColor(nameCount > 30 ? .red : HQ_TEXT.opacity(0.55))
        fieldLabel("人种 / 外貌类型")
        chipFlow(HQBLData.ethnicities, selected: form.ethnicity) { form.ethnicity = $0 }
        HStack {
          Text("年龄").foregroundColor(HQ_TEXT).font(.system(size: 14 * HQ_FS()))
          Slider(value: Binding(get: { Double(form.age) },
                                set: { form.age = Int($0.rounded()) }), in: 18...50, step: 1)
            .tint(HQ_GOLD)
          Text("\(form.age) 岁").foregroundColor(HQ_TEXT)
            .font(.system(size: 14 * HQ_FS()))
        }
        Text("所有角色都是成年人，下限 18 岁。")
          .font(.system(size: 11 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.55))
        fieldLabel("发色")
        chipFlow(HQBLData.hairColors, selected: form.hairColor) { form.hairColor = $0 }
        fieldLabel("发型")
        chipFlow(HQBLData.hairStyles, selected: form.hairStyle) { form.hairStyle = $0 }
        fieldLabel("妆容")
        chipFlow(HQBLData.makeups, selected: form.makeup) { form.makeup = $0 }

        sectionTitle("她的身材")
        fieldLabel("身材类型")
        chipFlow(HQBLData.bodyTypes, selected: form.bodyType) { form.bodyType = $0 }
        fieldLabel("胸部尺寸")
        chipFlow(HQBLData.busts, selected: form.bust) { form.bust = $0 }
        fieldLabel("臀部尺寸")
        chipFlow(HQBLData.hips, selected: form.hips) { form.hips = $0 }

        sectionTitle("她的性格")
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
          ForEach(HQBLData.personalities, id: \.self) { v in
            let on = form.personality.contains(v)
            Button(v) {
              if on {
                if form.personality.count > 1 { form.personality.removeAll { $0 == v } }
              } else { form.personality.append(v) }
            }
            .font(.system(size: 13 * HQ_FS(), weight: on ? .bold : .regular))
            .foregroundColor(on ? .white : HQ_TEXT)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(on ? HQBLTheme.rose : HQ_CARD).cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16)
              .stroke(HQBLTheme.gold.opacity(0.85),
                      style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
          }
        }
        Text("多选，至少保留 1 个。").font(.system(size: 11 * HQ_FS()))
          .foregroundColor(HQ_TEXT.opacity(0.55))

        sectionTitle("相处模式")
        chipFlow(HQBLData.modes, selected: form.mode) { mode in
          form.mode = mode
          if mode != "角色扮演" { form.scenario = "" }
        }
        if form.mode == "角色扮演" {
          VStack(alignment: .leading, spacing: 8) {
            Text(scenarioDisplayName.isEmpty ? "还没有选情景" : scenarioDisplayName)
              .font(.system(size: 14 * HQ_FS())).foregroundColor(HQ_TEXT)
            Button("选择情景") {
              customScenario = form.scenario.hasPrefix("{") ? "" : form.scenario
              showScenarios = true
            }
            .font(.system(size: 14 * HQ_FS(), weight: .bold))
            .frame(maxWidth: .infinity).padding(.vertical, 11)
            .blPrimary()
            TextEditor(text: Binding(
              get: { form.scenario.hasPrefix("{") ? "" : form.scenario },
              set: { form.scenario = $0 }))
              .frame(minHeight: 70).padding(6)
              .background(HQ_CARD).cornerRadius(12)
              .foregroundColor(HQ_TEXT).font(.system(size: 14 * HQ_FS()))
              .overlay(alignment: .topLeading) {
                if form.scenario.isEmpty || form.scenario.hasPrefix("{") {
                  Text("也可以自己写一段情景（最多600字）")
                    .foregroundColor(HQ_TEXT.opacity(0.4))
                    .font(.system(size: 13 * HQ_FS()))
                    .padding(.horizontal, 11).padding(.vertical, 14)
                    .allowsHitTesting(false)
                }
              }
          }.blCard()
        }

        sectionTitle("她的声音")
        chipFlow(HQBLData.voices.map { $0.0 }, selected: form.voice) { form.voice = $0 }
        Text(voiceHint + "。" + (form.voice == "晴晴音色"
          ? "先说实话：这是唯一一个真·晴晴本人的声音（克隆），生成要多等几秒，万一失败会自动换成标准女声。"
          : "先说实话：普通音色都由同一个标准中文女声朗读，彼此没有区别；只有「晴晴音色」是晴晴本人的声音克隆。"))
          .font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.7))

        sectionTitle("她的欲望")
        desireSlider("强度", value: $form.libido, labels: HQBLData.libidoLabels)
        desireSlider("开放度", value: $form.openness, labels: HQBLData.opennessLabels)
        desireSlider("接受度", value: $form.nudity, labels: HQBLData.nudityLabels)
        Text("三项互相独立，可以任意组合，保存后聊天和照片都会按这个来。")
          .font(.system(size: 11 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.55))

        if editingId != nil {
          if confirmDelete {
            Text("确认删除她和全部聊天记录？")
              .font(.system(size: 14 * HQ_FS())).foregroundColor(HQ_TEXT)
              .frame(maxWidth: .infinity)
            HStack(spacing: 12) {
              Button(deleteBusy ? "正在删除…" : "确认删除") {
                deleteBusy = true
                Task {
                  if let editingId, await store.deleteCompanion(editingId) {
                    onDone()
                  } else {
                    deleteBusy = false
                    formErr = "删除失败，检查一下网络再试。"
                  }
                }
              }
              .disabled(deleteBusy)
              .font(.system(size: 14 * HQ_FS(), weight: .bold)).foregroundColor(.white)
              .frame(maxWidth: .infinity).padding(.vertical, 12)
              .background(Color.red).cornerRadius(12)
              Button("取消") { confirmDelete = false }
                .foregroundColor(HQ_TEXT)
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(HQ_CARD).cornerRadius(12)
            }
          } else {
            Button("删除她") { confirmDelete = true }
              .font(.system(size: 15 * HQ_FS(), weight: .semibold)).foregroundColor(.red)
              .frame(maxWidth: .infinity).padding(.vertical, 12)
              .background(HQ_CARD).cornerRadius(12)
          }
        }

        if !formErr.isEmpty {
          Text(formErr).font(.system(size: 13 * HQ_FS())).foregroundColor(.red)
        }
        Button(saveBusy ? "正在保存…"
               : (editingId == nil ? "就是她了，开始聊天" : "保存设定，去和她聊天")) {
          saveBusy = true; formErr = ""
          Task {
            let err = await store.saveForm(form: form, editingId: editingId)
            saveBusy = false
            if let err { formErr = err } else { initialForm = form; onDone() }
          }
        }
        .font(.system(size: 16 * HQ_FS(), weight: .bold))
        .frame(maxWidth: .infinity).padding(.vertical, 14)
        .blPrimary()
        .opacity(saveBusy || form.name.trimmingCharacters(in: .whitespaces).isEmpty
          || form.name.trimmingCharacters(in: .whitespaces).count > 30 ? 0.45 : 1)
        .disabled(saveBusy || form.name.trimmingCharacters(in: .whitespaces).isEmpty
          || form.name.trimmingCharacters(in: .whitespaces).count > 30)
        if form.name.trimmingCharacters(in: .whitespaces).isEmpty {
          Text("先给她取个名字。").font(.system(size: 12 * HQ_FS()))
            .foregroundColor(HQ_TEXT.opacity(0.6))
            .frame(maxWidth: .infinity)
        } else if form.name.trimmingCharacters(in: .whitespaces).count > 30 {
          Text("名字超过 30 字，删短一点才能保存。")
            .font(.system(size: 12 * HQ_FS())).foregroundColor(.red)
            .frame(maxWidth: .infinity)
        }
      }
      .padding(16)
    }
  }

  private var scenarioDisplayName: String {
    if form.scenario.hasPrefix("{"), form.scenario.hasSuffix("}") {
      let inner = String(form.scenario.dropFirst().dropLast())
      for card in HQBLData.scenarios where card.2 == inner { return card.1 }
      return "自定义情景"
    }
    return form.scenario.isEmpty ? "" : "自定义情景"
  }

  private var voiceHint: String {
    HQBLData.voices.first { $0.0 == form.voice }?.1 ?? ""
  }

  private func desireSlider(_ title: String, value: Binding<Int>,
                            labels: [String]) -> some View {
    HStack {
      Text(title).foregroundColor(HQ_TEXT).font(.system(size: 14 * HQ_FS()))
        .frame(width: 76, alignment: .leading)
      Slider(value: Binding(get: { Double(value.wrappedValue) },
                            set: { value.wrappedValue = Int($0.rounded()) }),
             in: 1...5, step: 1)
        .tint(HQ_GOLD)
      Text("\(value.wrappedValue) · \(labels.indices.contains(value.wrappedValue) ? labels[value.wrappedValue] : "")")
        .foregroundColor(HQ_TEXT).font(.system(size: 13 * HQ_FS()))
        .frame(width: 110, alignment: .trailing)
    }
  }

  // 15 情景卡（图走客户端 assets 远程加载）+ 自定义情景
  private var scenarioPicker: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Button("‹ 回设定") { showScenarios = false }.foregroundColor(HQ_ACCENT)
          Spacer()
        }
        Text("你有没有特别喜欢的情境？")
          .font(.system(size: 18 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()),
                            GridItem(.flexible())], spacing: 10) {
          ForEach(HQBLData.scenarios, id: \.0) { card in
            let on = form.scenario == "{" + card.2 + "}"
            Button {
              form.scenario = "{" + card.2 + "}"
              form.mode = "角色扮演"
              showScenarios = false
            } label: {
              VStack(spacing: 6) {
                if let url = URL(string: HQBLApi.shared.clientBase
                                  + "/assets/scenario-" + card.0 + ".webp") {
                  HQBLCachedImage(url: url, maxPixel: 360)
                    .frame(maxWidth: .infinity).frame(height: 92)
                    .clipped().cornerRadius(10)
                }
                Text((on ? "✓ 已选 " : "") + card.1)
                  .font(.system(size: 13 * HQ_FS(), weight: on ? .bold : .regular))
                  .foregroundColor(on ? HQ_ACCENT : HQ_TEXT)
              }
              .padding(8)
              .background(on ? HQ_GOLD.opacity(0.22) : HQ_CARD).cornerRadius(12)
              .overlay(RoundedRectangle(cornerRadius: 12)
                .stroke(on ? HQ_GOLD : HQ_GOLD.opacity(0.3), lineWidth: on ? 2 : 1))
            }
            .buttonStyle(.plain)
          }
        }
        Text("选好情景、保存设定后进入聊天，她会先开口，用一段开场白把你带进剧情，之后的故事会顺着这个情景的剧情走向发展。")
          .font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.7))
        VStack(alignment: .leading, spacing: 8) {
          Text("自定义情景").font(.system(size: 15 * HQ_FS(), weight: .bold))
            .foregroundColor(HQ_TEXT)
          TextEditor(text: $customScenario)
            .frame(minHeight: 80).padding(6)
            .background(HQ_CARD).cornerRadius(12)
            .foregroundColor(HQ_TEXT).font(.system(size: 14 * HQ_FS()))
            .overlay(alignment: .topLeading) {
              if customScenario.isEmpty {
                Text("写一段你们相遇的情景……（最多600字）")
                  .foregroundColor(HQ_TEXT.opacity(0.4))
                  .font(.system(size: 13 * HQ_FS()))
                  .padding(.horizontal, 11).padding(.vertical, 14)
                  .allowsHitTesting(false)
              }
            }
          Button("就用我写的情景") {
            form.scenario = String(customScenario
              .trimmingCharacters(in: .whitespacesAndNewlines).prefix(600))
            form.mode = "角色扮演"
            showScenarios = false
          }
          .font(.system(size: 15 * HQ_FS(), weight: .bold))
          .frame(maxWidth: .infinity).padding(.vertical, 12)
          .blPrimary()
          .disabled(customScenario.trimmingCharacters(in: .whitespaces).isEmpty)
          Button("先不选情景，回去") { showScenarios = false }
            .foregroundColor(HQ_TEXT)
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(HQ_CARD).cornerRadius(12)
        }.blCard()
      }
      .padding(16)
    }
  }
}

// MARK: - 通话浮层

struct HQBLCallOverlay: View {
  private var HQ_GOLD: Color { HQBLTheme.gold }
  private var HQ_BG1: Color { HQBLTheme.bgTop }
  @ObservedObject var call: HQBLCall
  let companion: HQBLCompanion

  var body: some View {
    ZStack {
      Color.black.opacity(0.72).ignoresSafeArea()
      VStack(spacing: 14) {
        if !companion.portraitUrl.isEmpty, let url = URL(string: companion.portraitUrl) {
          HQBLCachedImage(url: url, maxPixel: 360)
            .frame(width: 110, height: 110).clipShape(Circle())
            .overlay(Circle().stroke(HQBLTheme.gold.opacity(0.6), lineWidth: 1.5))
        } else {
          Text(String(companion.name.prefix(1)))
            .font(.system(size: 44 * HQ_FS(), weight: .bold)).foregroundColor(.white)
            .frame(width: 110, height: 110).background(HQBLTheme.rose).clipShape(Circle())
        }
        Text(companion.name)
          .font(.system(size: 22 * HQ_FS(), weight: .bold)).foregroundColor(.white)
        Text(call.status)
          .font(.system(size: 14 * HQ_FS())).foregroundColor(.white.opacity(0.85))
          .multilineTextAlignment(.center)
        Text("先说实话：通话用的是 MOSS 官方音色，不是晴晴克隆音。同时只能打一通电话。")
          .font(.system(size: 12 * HQ_FS())).foregroundColor(.white.opacity(0.65))
          .multilineTextAlignment(.center)
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 8) {
            Text("麦克风电平：").font(.system(size: 12 * HQ_FS()))
              .foregroundColor(.white.opacity(0.8))
            GeometryReader { geo in
              ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.2))
                RoundedRectangle(cornerRadius: 4).fill(HQ_GOLD)
                  .frame(width: geo.size.width * CGFloat(call.levelPct) / 100)
              }
            }
            .frame(height: 8)
            Text(call.levelText).font(.system(size: 12 * HQ_FS()))
              .foregroundColor(.white.opacity(0.8))
          }
          Text("说话时电平条在跳动，才说明麦克风真的采到了你的声音。")
            .font(.system(size: 11 * HQ_FS())).foregroundColor(.white.opacity(0.6))
        }
        ScrollView {
          VStack(alignment: .leading, spacing: 6) {
            if call.transcript.isEmpty {
              Text("（暂无字幕，她说话和你说话的实时转写会显示在这里）")
                .font(.system(size: 13 * HQ_FS())).foregroundColor(.white.opacity(0.6))
            }
            ForEach(call.transcript) { entry in
              Text("\(entry.who)：\(entry.text)")
                .font(.system(size: 14 * HQ_FS()))
                .foregroundColor(entry.who == "我" ? HQ_GOLD : .white)
                .frame(maxWidth: .infinity,
                       alignment: entry.who == "我" ? .trailing : .leading)
            }
          }
          .padding(12)
        }
        .frame(maxHeight: 220)
        .background(Color.white.opacity(0.08)).cornerRadius(14)
        HStack(spacing: 12) {
          Button(call.muted ? "取消静音" : "静音") { call.toggleMute() }
            .font(.system(size: 15 * HQ_FS(), weight: .semibold)).foregroundColor(.white)
            .frame(maxWidth: .infinity).padding(.vertical, 13)
            .background(Color.white.opacity(0.16)).cornerRadius(12)
            .disabled(!call.active)
          Button("挂断") { call.hangup() }
            .font(.system(size: 15 * HQ_FS(), weight: .bold)).foregroundColor(.white)
            .frame(maxWidth: .infinity).padding(.vertical, 13)
            .background(Color.red).cornerRadius(12)
            .disabled(!call.active && !call.connecting)
          if !call.active {
            Button(call.connecting ? "取消连接" : "关闭") { call.close() }
              .font(.system(size: 15 * HQ_FS(), weight: .bold))
              .frame(maxWidth: .infinity).padding(.vertical, 13)
              .blPrimary()
          }
        }
      }
      .padding(22)
      .background(HQ_BG1.opacity(0.96)).cornerRadius(22)
      .padding(.horizontal, 18)
    }
  }
}
