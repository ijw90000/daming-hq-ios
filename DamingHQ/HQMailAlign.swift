import SwiftUI
import Foundation
import CommonCrypto
import UniformTypeIdentifiers
import Darwin
import LocalAuthentication

// HQMailAlign.swift —— 邮箱大师内嵌对齐安卓 v1.12（gs.vi.damingmail）
// 四页签：📬邮箱 / 🔢查码 / 🔐验证器 / 👤账号，与安卓一致。
// 密码/授权码/Resend Key/TOTP 密钥逐账号只存本机钥匙串（HQKeychain，
// ThisDeviceOnly），账号元数据（邮箱/平台/服务器）存 UserDefaults，
// 绝不上传、绝不进源码/日志。收信 IMAP over TLS、发信 SMTP（465 隐式
// TLS / Outlook 587 STARTTLS 强制加密）用 CFStream 手写协议（iOS 无
// 系统 IMAP/SMTP 框架，零第三方依赖）；@vi.gs 发信走 Resend、收信走
// Gmail 转发并明示（照安卓）。查码同源 cha-code-worker，5 秒轮询×24。
// 备份 JSON 与安卓 Backup.kt formatVersion 1 互通（明文含凭据，导出警告）；
// 另可口令加密导出（PBKDF2-HMAC-SHA256 310000 + AES-256-GCM，复用 MXCrypto，
// 内层仍是同一份 v1 JSON），明文选项保留兼容安卓。查码页布局复刻原独立
// 查码站（私有仓 products/chama/v1.4.1/site/index.html），13 域名嵌在输入框内。

let HQ_MAIL_ALIGN_VERSION = "v1.12"

// MARK: - 邮箱大师皮肤（浅蓝灰底 / 白卡 / 蓝钮，作用域只在本模块，不动总部共享样式）

enum HQMailSkin {
  static let bg = Color(red: 0.925, green: 0.945, blue: 0.976)
  static let card = Color.white
  static let ink = Color(red: 0.125, green: 0.176, blue: 0.275)
  static let sub = Color(red: 0.42, green: 0.48, blue: 0.58)
  static let blue = Color(red: 0.098, green: 0.42, blue: 0.92)
  static let blueSoft = Color(red: 0.875, green: 0.918, blue: 1.0)
  static let line = Color(red: 0.82, green: 0.87, blue: 0.94)
  static let danger = Color(red: 0.85, green: 0.22, blue: 0.22)
  static func badgeColors(_ platform: HQMailPlatform) -> (Color, Color) {
    switch platform {
    case .qq: return (Color(red: 0.86, green: 0.93, blue: 1.0), Color(red: 0.05, green: 0.35, blue: 0.78))
    case .netease163: return (Color(red: 1.0, green: 0.89, blue: 0.89), Color(red: 0.78, green: 0.16, blue: 0.16))
    case .neteaseDomain: return (Color(red: 0.88, green: 0.95, blue: 0.90), Color(red: 0.08, green: 0.48, blue: 0.25))
    case .gmail: return (Color(red: 1.0, green: 0.92, blue: 0.84), Color(red: 0.78, green: 0.36, blue: 0.05))
    case .outlook: return (Color(red: 0.89, green: 0.92, blue: 1.0), Color(red: 0.16, green: 0.28, blue: 0.75))
    case .other: return (Color(red: 0.91, green: 0.93, blue: 0.96), sub)
    }
  }
}

extension View {
  func hqMailCard() -> some View {
    self.padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(HQMailSkin.card).cornerRadius(16)
      .overlay(RoundedRectangle(cornerRadius: 16).stroke(HQMailSkin.line, lineWidth: 1))
      .shadow(color: Color.black.opacity(0.04), radius: 4, y: 1)
  }
  func hqMailInput() -> some View {
    self.padding(11)
      .background(HQMailSkin.card).cornerRadius(12)
      .overlay(RoundedRectangle(cornerRadius: 12).stroke(HQMailSkin.line, lineWidth: 1))
      .foregroundColor(HQMailSkin.ink)
      .font(.system(size: 15 * HQ_FS()))
  }
}

struct HQMailPrimaryButton: View {
  let title: String
  var disabled = false
  let action: () -> Void
  var body: some View {
    Button(title, action: action)
      .font(.system(size: 16 * HQ_FS(), weight: .bold))
      .foregroundColor(.white)
      .frame(maxWidth: .infinity).padding(.vertical, 14)
      .background(disabled ? HQMailSkin.sub.opacity(0.45) : HQMailSkin.blue)
      .cornerRadius(14)
      .disabled(disabled)
  }
}

struct HQMailSecondaryButton: View {
  let title: String
  var disabled = false
  let action: () -> Void
  var body: some View {
    Button(title, action: action)
      .font(.system(size: 15 * HQ_FS(), weight: .semibold))
      .foregroundColor(disabled ? HQMailSkin.sub : HQMailSkin.blue)
      .frame(maxWidth: .infinity).padding(.vertical, 13)
      .background(HQMailSkin.card).cornerRadius(14)
      .overlay(RoundedRectangle(cornerRadius: 14).stroke(HQMailSkin.line, lineWidth: 1))
      .disabled(disabled)
  }
}

struct HQMailPlatformBadge: View {
  let platform: HQMailPlatform
  var body: some View {
    let colors = HQMailSkin.badgeColors(platform)
    Text(platform.label)
      .font(.system(size: 11 * HQ_FS(), weight: .bold))
      .foregroundColor(colors.1)
      .padding(.horizontal, 8).padding(.vertical, 3)
      .background(colors.0).cornerRadius(999)
  }
}

// 生物识别：不可用/失败绝不放行（不走共享 HQFaceIDThen 的兜底放行口径）
enum HQMailBiometric {
  static func authenticate(reason: String, completion: @escaping (Bool, String) -> Void) {
    let ctx = LAContext()
    ctx.localizedFallbackTitle = ""
    var err: NSError?
    guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) else {
      completion(false, "这台手机的指纹/人脸识别不可用，请输 PIN")
      return
    }
    ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                       localizedReason: reason) { ok, _ in
      DispatchQueue.main.async {
        completion(ok, ok ? "" : "指纹/人脸验证没通过，请输 PIN")
      }
    }
  }
}

// 验证码复制带过期：60 秒后系统自动清剪贴板，不常驻
enum HQMailClipboard {
  static func copyCode(_ code: String) {
    UIPasteboard.general.setItems(
      [[UIPasteboard.typeAutomatic: code]],
      options: [.expirationDate: Date().addingTimeInterval(60), .localOnly: true])
  }
}

// inactive/后台遮罩（挂根页与各 sheet 内容，防任务切换器快照露明文/凭据）
struct HQMailPrivacyCover: ViewModifier {
  @Environment(\.scenePhase) private var scenePhase
  @State private var cover = false
  func body(content: Content) -> some View {
    content
      .overlay {
        if cover {
          ZStack {
            HQMailSkin.bg.ignoresSafeArea()
            Text("🔒").font(.system(size: 44))
          }
        }
      }
      .onChange(of: scenePhase) { phase in
        cover = phase != .active
      }
  }
}
extension View {
  func hqMailPrivacyCover() -> some View { modifier(HQMailPrivacyCover()) }
}

// 列表验证码提取：只认验证码语境附近的 4-8 位数字（可带空格/连字符分组），不误抄年份/金额
enum HQMailCodeExtract {
  private static let keywords = ["验证码", "校验码", "动态码", "一次性密码", "verification code",
                "verify code", "security code", "login code", "sign-in code",
                "confirmation code", "one-time", "otp", "code is", "code:"]
  private static let regex = try? NSRegularExpression(
    pattern: "(?<![0-9])([0-9]{3,4}[ -][0-9]{3,4}|[0-9]{4,8})(?![0-9])")
  static func extract(from m: HQMailMessage) -> String? {
    let hay = m.subject + "\n" + m.snippet + "\n" + m.body
    let lower = hay.lowercased()
    // 关键词出现位置（字符偏移），候选数字必须贴近语境才算验证码
    var kwRanges: [(Int, Int)] = []
    for kw in keywords {
      var searchStart = lower.startIndex
      while let r = lower.range(of: kw, range: searchStart..<lower.endIndex) {
        kwRanges.append((lower.distance(from: lower.startIndex, to: r.lowerBound),
                         lower.distance(from: lower.startIndex, to: r.upperBound)))
        searchStart = r.upperBound
      }
    }
    guard !kwRanges.isEmpty, let re = regex else { return nil }
    let chars = Array(hay)
    var best: (digits: String, dist: Int)? = nil
    for match in re.matches(in: hay, range: NSRange(hay.startIndex..., in: hay)) {
      guard let r = Range(match.range(at: 1), in: hay) else { continue }
      let start = hay.distance(from: hay.startIndex, to: r.lowerBound)
      let end = hay.distance(from: hay.startIndex, to: r.upperBound)
      let digits = String(hay[r]).filter { $0.isNumber }
      guard (4...8).contains(digits.count) else { continue }
      // 金额/年月日语境排除：紧跟 元/块/%/年/月/日 或紧贴 ¥/$ 的不是验证码
      let after = end < chars.count ? chars[end] : " "
      let before = start > 0 ? chars[start - 1] : " "
      if "元块%年月日".contains(after) || before == "¥" || before == "$" { continue }
      // 与最近关键词的距离：关键词后 40 字内或前 16 字内才认
      var dist = Int.max
      for (ks, ke) in kwRanges {
        if start >= ke { dist = min(dist, start - ke) }
        else if end <= ks { dist = min(dist, (ks - end) + 8) }
        else { dist = 0 }
      }
      guard dist <= 40 else { continue }
      if best == nil || dist < best!.dist { best = (digits, dist) }
    }
    return best?.digits
  }
}

// MARK: - 平台与预设（照安卓 Account.kt）

enum HQMailPlatform: String, Codable, CaseIterable {
  case qq = "QQ", netease163 = "NETEASE_163", neteaseDomain = "NETEASE_DOMAIN"
  case gmail = "GMAIL", outlook = "OUTLOOK", other = "OTHER"
  var label: String {
    switch self {
    case .qq: return "QQ"
    case .netease163: return "163"
    case .neteaseDomain: return "网易域名"
    case .gmail: return "Gmail"
    case .outlook: return "Outlook"
    case .other: return "其他"
    }
  }
}

struct HQMailPreset {
  let imapHost: String; let imapPort: Int
  let smtpHost: String; let smtpPort: Int; let smtpStartTls: Bool
  let hint: String
}

func hqMailPreset(_ p: HQMailPlatform) -> HQMailPreset {
  switch p {
  case .qq: return HQMailPreset(imapHost: "imap.qq.com", imapPort: 993, smtpHost: "smtp.qq.com", smtpPort: 465, smtpStartTls: false,
    hint: "QQ邮箱请用授权码登录，不是QQ密码：QQ邮箱网页版 → 设置 → 账户 → 开启IMAP/SMTP → 生成授权码。")
  case .netease163: return HQMailPreset(imapHost: "imap.163.com", imapPort: 993, smtpHost: "smtp.163.com", smtpPort: 465, smtpStartTls: false,
    hint: "163邮箱请用授权码登录：163邮箱网页版 → 设置 → POP3/SMTP/IMAP → 开启并设置客户端授权码。")
  case .neteaseDomain: return HQMailPreset(imapHost: "imap.qiye.163.com", imapPort: 993, smtpHost: "smtp.qiye.163.com", smtpPort: 465, smtpStartTls: false,
    hint: "vi.gs 域名邮箱：发信走 Resend（网易 SMTP 已不能用，根 MX 已换 Cloudflare），请在下面填 Resend Key，只存本机；收信已改走 Cloudflare 转 Gmail，App 内收信可能为空。")
  case .gmail: return HQMailPreset(imapHost: "imap.gmail.com", imapPort: 993, smtpHost: "smtp.gmail.com", smtpPort: 465, smtpStartTls: false,
    hint: "Gmail请用应用专用密码：Google账号 → 安全性 → 两步验证 → 应用专用密码。直接用登录密码会失败。")
  case .outlook: return HQMailPreset(imapHost: "imap-mail.outlook.com", imapPort: 993, smtpHost: "smtp-mail.outlook.com", smtpPort: 587, smtpStartTls: true,
    hint: "Outlook / Hotmail / MSN：用微软账号密码登录；如开启两步验证请用应用密码。")
  case .other: return HQMailPreset(imapHost: "", imapPort: 993, smtpHost: "", smtpPort: 465, smtpStartTls: false,
    hint: "请手动填写IMAP/SMTP服务器。")
  }
}

func hqMailDetectPlatform(_ email: String) -> HQMailPlatform {
  let domain = email.split(separator: "@").last.map(String.init)?.lowercased() ?? ""
  switch domain {
  case "qq.com": return .qq
  case "163.com", "126.com": return .netease163
  case "vi.gs": return .neteaseDomain
  case "gmail.com", "googlemail.com": return .gmail
  case "outlook.com", "hotmail.com", "live.com", "msn.com": return .outlook
  default: return .other
  }
}

// 账号元数据（不含任何凭据）；密码与 Resend Key 逐账号进钥匙串
struct HQMailAccount: Codable, Identifiable, Equatable {
  var email: String
  var platform: HQMailPlatform
  var imapHost: String; var imapPort: Int
  var smtpHost: String; var smtpPort: Int; var smtpStartTls: Bool
  var id: String { email }
  var isViGs: Bool { email.split(separator: "@").last?.lowercased() == "vi.gs" }
  var password: String { HQKeychain.get("hq-mail-pass-" + email) }
  var resendKey: String { HQKeychain.get("hq-mail-resend-" + email) }
}

struct HQMailAttachment: Identifiable, Equatable {
  let name: String; let sizeBytes: Int; let mimeType: String; let section: String
  var encodedSizeBytes: Int = 0  // BODYSTRUCTURE 声明的编码后字节数（截断校验）
  var id: String { section + "|" + name }
}

struct HQMailMessage: Identifiable, Equatable {
  let from: String; let subject: String; let date: Date
  let snippet: String; let body: String; let accountEmail: String
  let uid: Int; let attachments: [HQMailAttachment]; let error: String
  var folder: String = "INBOX"
  var id: String { accountEmail + "|" + folder + "|" + String(uid) + "|" + subject }
}

struct HQMailTotpEntry: Codable, Identifiable, Equatable {
  var label: String; var secret: String
  var digits: Int = 6; var period: Int = 30; var algorithm: String = "SHA-1"
  var issuer: String = ""; var account: String = ""
  var entryId: String = UUID().uuidString
  var id: String { entryId }  // 重复标签也各自唯一 id，不靠 label 当 id
  init(label: String, secret: String, digits: Int = 6, period: Int = 30,
       algorithm: String = "SHA-1", issuer: String = "", account: String = "",
       entryId: String = UUID().uuidString) {
    self.label = label; self.secret = secret; self.digits = digits
    self.period = period; self.algorithm = algorithm
    self.issuer = issuer; self.account = account; self.entryId = entryId
  }
  enum CodingKeys: String, CodingKey {
    case label, secret, digits, period, algorithm, issuer, account, entryId
  }
  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(label, forKey: .label)
    try c.encode(secret, forKey: .secret)
    try c.encode(digits, forKey: .digits)
    try c.encode(period, forKey: .period)
    try c.encode(algorithm, forKey: .algorithm)
    try c.encode(issuer, forKey: .issuer)
    try c.encode(account, forKey: .account)
    try c.encode(entryId, forKey: .entryId)
  }
  // 旧存档只有 label/secret，缺字段给默认，不丢条目
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    label = try c.decode(String.self, forKey: .label)
    secret = try c.decode(String.self, forKey: .secret)
    digits = try c.decodeIfPresent(Int.self, forKey: .digits) ?? 6
    period = try c.decodeIfPresent(Int.self, forKey: .period) ?? 30
    algorithm = try c.decodeIfPresent(String.self, forKey: .algorithm) ?? "SHA-1"
    issuer = try c.decodeIfPresent(String.self, forKey: .issuer) ?? ""
    account = try c.decodeIfPresent(String.self, forKey: .account) ?? ""
    entryId = try c.decodeIfPresent(String.self, forKey: .entryId) ?? UUID().uuidString
  }
}

// MARK: - 本机存储（元数据 UserDefaults / 凭据钥匙串）

enum HQMailStore {
  private static let accountsKey = "hq-mail-accounts-v1"
  static func loadAccounts() -> [HQMailAccount] {
    if let d = UserDefaults.standard.data(forKey: accountsKey),
       let v = try? JSONDecoder().decode([HQMailAccount].self, from: d) { return v }
    // 旧内嵌版迁移：全局 Resend Key + 发件人 → 一个 vi.gs 账号（凭据搬进逐账号钥匙串）
    let from = (UserDefaults.standard.string(forKey: "hq-mail-from") ?? "")
      .trimmingCharacters(in: .whitespaces).lowercased()
    let key = HQKeychain.get("resend-key")
    if from.contains("@"), !key.isEmpty {
      let p = hqMailPreset(hqMailDetectPlatform(from))
      let acc = HQMailAccount(email: from, platform: hqMailDetectPlatform(from),
        imapHost: p.imapHost, imapPort: p.imapPort, smtpHost: p.smtpHost,
        smtpPort: p.smtpPort, smtpStartTls: p.smtpStartTls)
      HQKeychain.set("hq-mail-resend-" + from, key)
      saveAccounts([acc])
      return [acc]
    }
    return []
  }
  static func saveAccounts(_ list: [HQMailAccount]) {
    if let d = try? JSONEncoder().encode(list) {
      UserDefaults.standard.set(d, forKey: accountsKey)
    }
  }
  @discardableResult static func setPassword(_ email: String, _ v: String) -> Bool { HQKeychain.set("hq-mail-pass-" + email, v) }
  @discardableResult static func setResendKey(_ email: String, _ v: String) -> Bool { HQKeychain.set("hq-mail-resend-" + email, v) }
  static func deleteCredentials(_ email: String) {
    HQKeychain.set("hq-mail-pass-" + email, "")
    HQKeychain.set("hq-mail-resend-" + email, "")
  }
  // TOTP 全量（含密钥）只存钥匙串一条，不落 UserDefaults
  static func loadTotp() -> [HQMailTotpEntry] {
    let raw = HQKeychain.get("hq-mail-totp-entries")
    guard let d = raw.data(using: .utf8),
          let v = try? JSONDecoder().decode([HQMailTotpEntry].self, from: d) else { return [] }
    return v
  }
  @discardableResult
  static func saveTotp(_ list: [HQMailTotpEntry]) -> Bool {
    guard let d = try? JSONEncoder().encode(list),
          let text = String(data: d, encoding: .utf8) else { return false }
    return HQKeychain.set("hq-mail-totp-entries", text)
  }
}

// MARK: - 分类与本地搜索（照安卓 MailSearch.kt）

enum HQMailCategory: String, CaseIterable {
  case all = "全部分类", code = "验证码", bill = "账单发票"
  case notice = "通知提醒", attachment = "带附件", other = "其他"
}

enum HQMailSearch {
  private static let codeWords = ["验证码", "校验码", "动态码", "一次性密码", "verification code",
    "verify code", "one-time", "one time code", "otp", "security code",
    "login code", "sign-in code", "confirmation code"]
  private static let billWords = ["账单", "发票", "收据", "付款", "支付成功", "订单", "invoice",
    "receipt", "billing", "payment", "order confirm", "your order", "statement"]
  private static let noticeWords = ["通知", "提醒", "警告", "安全提醒", "notification", "alert",
    "reminder", "security alert", "welcome", "欢迎"]
  // 分类/搜索 hay 缓存（主线程调用；条目内容变了键也变，不串旧结果）
  private static var classifyCache: [String: HQMailCategory] = [:]
  private static var hayCache: [String: String] = [:]
  private static func cacheKey(_ m: HQMailMessage) -> String {
    var h = Hasher()
    h.combine(m.id); h.combine(m.subject); h.combine(m.snippet); h.combine(m.body)
    return String(h.finalize())
  }
  static func classify(_ m: HQMailMessage) -> HQMailCategory {
    let key = cacheKey(m)
    if let hit = classifyCache[key] { return hit }
    let hay = (m.from + "\n" + m.subject + "\n" + m.snippet).lowercased()
    let cat: HQMailCategory
    if codeWords.contains(where: { hay.contains($0) }) { cat = .code }
    else if billWords.contains(where: { hay.contains($0) }) { cat = .bill }
    else if noticeWords.contains(where: { hay.contains($0) }) { cat = .notice }
    else { cat = .other }
    if classifyCache.count > 600 { classifyCache.removeAll() }
    classifyCache[key] = cat
    return cat
  }
  static func matchesCategory(_ m: HQMailMessage, _ cat: HQMailCategory) -> Bool {
    switch cat {
    case .all: return true
    case .attachment: return !m.attachments.isEmpty
    default: return classify(m) == cat
    }
  }
  static func matchesQuery(_ m: HQMailMessage, _ query: String) -> Bool {
    let terms = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
    if terms.isEmpty { return true }
    let key = cacheKey(m)
    let hay: String
    if let hit = hayCache[key] { hay = hit } else {
      hay = (m.from + "\n" + m.subject + "\n" + m.snippet + "\n" + m.body + "\n" + m.accountEmail).lowercased()
      if hayCache.count > 600 { hayCache.removeAll() }
      hayCache[key] = hay
    }
    return terms.allSatisfy { hay.contains($0) }
  }
  /// platformOf 按账号实际 platform 判（自定义服务器账号不按域名猜）；
  /// 不传时回退域名识别。计数单次遍历，不再每类全表 filter。
  static func filter(_ list: [HQMailMessage], platform: HQMailPlatform?,
                     category: HQMailCategory, query: String,
                     platformOf: ((HQMailMessage) -> HQMailPlatform)? = nil) -> [HQMailMessage] {
    list.filter {
      (platform == nil || (platformOf?($0) ?? hqMailDetectPlatform($0.accountEmail)) == platform) &&
      matchesCategory($0, category) && matchesQuery($0, query)
    }
  }
  static func categoryCounts(_ list: [HQMailMessage], platform: HQMailPlatform?,
                             query: String,
                             platformOf: ((HQMailMessage) -> HQMailPlatform)? = nil) -> [HQMailCategory: Int] {
    var out: [HQMailCategory: Int] = [:]
    for m in list {
      if let platform,
         (platformOf?(m) ?? hqMailDetectPlatform(m.accountEmail)) != platform { continue }
      if !matchesQuery(m, query) { continue }
      out[.all, default: 0] += 1
      out[classify(m), default: 0] += 1
      if !m.attachments.isEmpty { out[.attachment, default: 0] += 1 }
    }
    return out
  }
  static func platformCounts(_ list: [HQMailMessage],
                             platformOf: (HQMailMessage) -> HQMailPlatform) -> [HQMailPlatform: Int] {
    var out: [HQMailPlatform: Int] = [:]
    for m in list { out[platformOf(m), default: 0] += 1 }
    return out
  }
}

// MARK: - TOTP（照安卓 Totp.kt，RFC 6238）

enum HQMailTotp {
  static func normalizeSecret(_ input: String) -> String {
    var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.lowercased().hasPrefix("otpauth://") {
      let query = s.split(separator: "?", maxSplits: 1).last.map(String.init) ?? ""
      for pair in query.split(separator: "&") {
        let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
        if kv.count == 2 && kv[0].lowercased() == "secret" { s = kv[1]; break }
      }
    }
    s = s.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
      .replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\t", with: "")
      .uppercased()
    s = s.replacingOccurrences(of: "%3D", with: "").replacingOccurrences(of: "%20", with: "")
      .replacingOccurrences(of: "=", with: "")
    return s
  }
  static func base32Decode(_ input: String) -> Data? {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
    let s = input.trimmingCharacters(in: .whitespaces).uppercased()
      .replacingOccurrences(of: "=", with: "")
    if s.isEmpty { return nil }
    var out = Data(); var buffer = 0; var bitsLeft = 0
    for c in s {
      guard let v = alphabet.firstIndex(of: c) else { return nil }
      buffer = (buffer << 5) | v; bitsLeft += 5
      if bitsLeft >= 8 {
        out.append(UInt8((buffer >> (bitsLeft - 8)) & 0xFF)); bitsLeft -= 8
      }
    }
    return out
  }
  static func isValidSecret(_ input: String) -> Bool {
    guard let k = base32Decode(normalizeSecret(input)) else { return false }
    return !k.isEmpty
  }
  static func generate(_ input: String, at date: Date = Date(),
                       digits: Int = 6, period: Int = 30,
                       algorithm: String = "SHA-1") -> String? {
    guard let key = base32Decode(normalizeSecret(input)), !key.isEmpty else { return nil }
    let p = (10...120).contains(period) ? period : 30
    let d = (6...8).contains(digits) ? digits : 6
    var counter = UInt64(date.timeIntervalSince1970) / UInt64(p)
    var msg = Data(count: 8)
    for i in stride(from: 7, through: 0, by: -1) {
      msg[i] = UInt8(counter & 0xFF); counter >>= 8
    }
    let algoName = algorithm.uppercased().replacingOccurrences(of: "-", with: "")
    let (algo, digestLen): (CCHmacAlgorithm, Int) =
      algoName == "SHA256" ? (CCHmacAlgorithm(kCCHmacAlgSHA256), Int(CC_SHA256_DIGEST_LENGTH))
      : algoName == "SHA512" ? (CCHmacAlgorithm(kCCHmacAlgSHA512), Int(CC_SHA512_DIGEST_LENGTH))
      : (CCHmacAlgorithm(kCCHmacAlgSHA1), Int(CC_SHA1_DIGEST_LENGTH))
    var digest = [UInt8](repeating: 0, count: digestLen)
    key.withUnsafeBytes { kb in
      msg.withUnsafeBytes { mb in
        CCHmac(algo, kb.baseAddress, key.count, mb.baseAddress, msg.count, &digest)
      }
    }
    let offset = Int(digest[digest.count - 1] & 0x0F)
    let code = ((Int(digest[offset]) & 0x7F) << 24) | ((Int(digest[offset + 1]) & 0xFF) << 16) |
      ((Int(digest[offset + 2]) & 0xFF) << 8) | (Int(digest[offset + 3]) & 0xFF)
    var mod = 1; for _ in 0..<d { mod *= 10 }
    return String(format: "%0\(d)d", code % mod)
  }
  static func secondsRemaining(at date: Date = Date(), period: Int = 30) -> Int {
    let p = (10...120).contains(period) ? period : 30
    return p - Int(date.timeIntervalSince1970) % p
  }
  /// 解析 otpauth:// 全参数（digits/period/algorithm/issuer/账号名），不只抽 secret
  static func parseOtpAuth(_ text: String) -> HQMailTotpEntry? {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard t.lowercased().hasPrefix("otpauth://"),
          let comps = URLComponents(string: t),
          (comps.host?.lowercased() == "totp" || comps.host?.lowercased() == "hotp")
    else { return nil }
    let params = Dictionary((comps.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") },
                            uniquingKeysWith: { first, _ in first })
    guard let secret = params["secret"], isValidSecret(secret) else { return nil }
    let label = comps.path.hasPrefix("/") ? String(comps.path.dropFirst()) : comps.path
    var labelIssuer = ""; var account = label
    if let colon = label.firstIndex(of: ":") {
      labelIssuer = String(label[..<colon])
      account = String(label[label.index(after: colon)...])
    }
    let issuer = params["issuer"] ?? labelIssuer
    let digits = Int(params["digits"] ?? "") ?? 6
    let period = Int(params["period"] ?? "") ?? 30
    let algoRaw = (params["algorithm"] ?? "SHA1").uppercased()
      .replacingOccurrences(of: "-", with: "")
    let algorithm = algoRaw == "SHA256" ? "SHA-256"
      : algoRaw == "SHA512" ? "SHA-512" : "SHA-1"
    let name = !issuer.isEmpty && !account.isEmpty ? issuer + " " + account
      : (!issuer.isEmpty ? issuer : account)
    return HQMailTotpEntry(label: name, secret: normalizeSecret(secret),
      digits: (6...8).contains(digits) ? digits : 6,
      period: (10...120).contains(period) ? period : 30,
      algorithm: algorithm, issuer: issuer, account: account)
  }
}

// MARK: - PIN 锁（照安卓 SecureStore.kt PinHash/LockPolicy：PBKDF2 12 万次）

enum HQMailPin {
  static let iterations = 120_000
  static var enabled: Bool {
    get { UserDefaults.standard.bool(forKey: "hq-mail-lock-enabled") }
    set { UserDefaults.standard.set(newValue, forKey: "hq-mail-lock-enabled") }
  }
  static var biometricEnabled: Bool {
    get { UserDefaults.standard.object(forKey: "hq-mail-lock-biometric") as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: "hq-mail-lock-biometric") }
  }
  static var timeoutSec: Int {
    get { UserDefaults.standard.object(forKey: "hq-mail-lock-timeout") as? Int ?? 60 }
    set { UserDefaults.standard.set(newValue, forKey: "hq-mail-lock-timeout") }
  }
  static var hasPin: Bool {
    !HQKeychain.get("hq-mail-pin-salt").isEmpty && !HQKeychain.get("hq-mail-pin-hash").isEmpty
  }
  static func isValidPin(_ pin: String) -> Bool {
    (4...8).contains(pin.count) && pin.allSatisfy { $0.isNumber }
  }
  private static func derive(_ pin: String, salt: Data, iterations: Int) -> Data? {
    var out = Data(count: 32)
    let ok = out.withUnsafeMutableBytes { ob in
      salt.withUnsafeBytes { sb in
        CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pin, pin.utf8.count,
          sb.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
          ob.baseAddress?.assumingMemoryBound(to: UInt8.self), 32)
      }
    }
    return ok == kCCSuccess ? out : nil
  }
  @discardableResult
  static func setPin(_ pin: String) -> Bool {
    var salt = Data(count: 16)
    let rc = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
    guard rc == errSecSuccess, let hash = derive(pin, salt: salt, iterations: iterations) else { return false }
    let ok = HQKeychain.set("hq-mail-pin-salt", salt.base64EncodedString())
      && HQKeychain.set("hq-mail-pin-hash", hash.base64EncodedString())
      && HQKeychain.set("hq-mail-pin-iterations", String(iterations))
    if !ok { clearPin() }  // 任一写失败回滚，不留半套 PIN 假成功
    return ok
  }
  static func verify(_ pin: String) -> Bool {
    guard let salt = Data(base64Encoded: HQKeychain.get("hq-mail-pin-salt")),
          let expected = Data(base64Encoded: HQKeychain.get("hq-mail-pin-hash")),
          let actual = derive(pin, salt: salt,
            iterations: Int(HQKeychain.get("hq-mail-pin-iterations")) ?? iterations)
    else { return false }
    // 常量时间比较
    guard actual.count == expected.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<actual.count { diff |= actual[i] ^ expected[i] }
    return diff == 0
  }
  static func clearPin() {
    HQKeychain.set("hq-mail-pin-salt", ""); HQKeychain.set("hq-mail-pin-hash", "")
    HQKeychain.set("hq-mail-pin-iterations", ""); enabled = false
  }
  static func shouldLock(coldStart: Bool, pausedAt: Date?, now: Date = Date()) -> Bool {
    guard enabled, hasPin else { return false }
    if coldStart { return true }
    guard let pausedAt else { return false }
    if now < pausedAt { return true }
    return now.timeIntervalSince(pausedAt) >= Double(max(0, timeoutSec))
  }
  // 本次 App 运行内的解锁会话：离开模块/切后台记时刻，超时口径统一；
  // 冷启动（会话为空）必锁，超时内重进模块不重锁。静态量随进程消亡，不落盘。
  static var sessionLeftAt: Date? = nil
  static var sessionUnlocked = false
  static func markUnlocked() { sessionUnlocked = true; sessionLeftAt = nil }
  static func markLeft() {
    if sessionUnlocked && sessionLeftAt == nil { sessionLeftAt = Date() }
  }
  static func entryNeedsLock(now: Date = Date()) -> Bool {
    guard enabled, hasPin else { return false }
    guard sessionUnlocked else { return true }
    guard let left = sessionLeftAt else { return false }
    if now < left { return true }
    return now.timeIntervalSince(left) >= Double(max(0, timeoutSec))
  }
}

// MARK: - 阻塞式 TLS 套接字（CFStream；调用方放后台队列）
// 证书链与主机名校验默认开（kCFStreamSSLPeerName），不许关。

final class HQMailSocket {
  private var readStream: CFReadStream?
  private var writeStream: CFWriteStream?
  private var buffer = Data()
  let host: String
  init(host: String) { self.host = host }

  func connect(port: Int, implicitTLS: Bool) throws {
    // 主机名拒空白/CRLF/控制字符与 URL 残渣，端口界校验（防注入与误连）
    guard HQMailSender.isValidHost(host), (1...65535).contains(port) else {
      throw HQNCError(text: "服务器地址不对（不能含空格/换行），请在账号页修正后再试。")
    }
    var r: Unmanaged<CFReadStream>?; var w: Unmanaged<CFWriteStream>?
    CFStreamCreatePairWithSocketToHost(nil, host as CFString, UInt32(port), &r, &w)
    guard let rs = r?.takeRetainedValue(), let ws = w?.takeRetainedValue() else {
      throw HQNCError(text: "无法连接 \(host):\(port)")
    }
    readStream = rs; writeStream = ws
    if implicitTLS { try startTLS() }
    guard CFReadStreamOpen(rs), CFWriteStreamOpen(ws) else {
      throw HQNCError(text: "连接 \(host):\(port) 失败（网络或 TLS）")
    }
    // 原生句柄设收发超时，避免协议卡死拖住刷新
    if let handle = CFReadStreamCopyProperty(rs, CFStreamPropertyKey.socketNativeHandle) as? NSNumber {
      var tv = timeval(tv_sec: 30, tv_usec: 0)
      setsockopt(handle.int32Value, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
      setsockopt(handle.int32Value, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }
  }

  func startTLS() throws {
    guard let rs = readStream, let ws = writeStream else { throw HQNCError(text: "连接未建立") }
    let settings: [CFString: Any] = [
      kCFStreamSSLLevel: kCFStreamSocketSecurityLevelNegotiatedSSL,
      kCFStreamSSLPeerName: host,
      kCFStreamSSLValidatesCertificateChain: true,
    ]
    let okR = CFReadStreamSetProperty(rs, CFStreamPropertyKey(rawValue: kCFStreamPropertySSLSettings), settings as CFDictionary)
    let okW = CFWriteStreamSetProperty(ws, CFStreamPropertyKey(rawValue: kCFStreamPropertySSLSettings), settings as CFDictionary)
    if !okR || !okW { throw HQNCError(text: "TLS 升级失败（\(host)）") }
  }

  func close() {
    if let rs = readStream { CFReadStreamClose(rs) }
    if let ws = writeStream { CFWriteStreamClose(ws) }
    readStream = nil; writeStream = nil
  }

  func send(_ text: String) throws { try send(Data(text.utf8)) }
  func send(_ data: Data) throws {
    guard let ws = writeStream else { throw HQNCError(text: "连接已断开") }
    var sent = 0
    while sent < data.count {
      let n = data.withUnsafeBytes { raw -> Int in
        let ptr = raw.baseAddress!.advanced(by: sent).assumingMemoryBound(to: UInt8.self)
        return CFWriteStreamWrite(ws, ptr, data.count - sent)
      }
      if n <= 0 { throw HQNCError(text: "发送失败（连接中断）") }
      sent += n
    }
  }

  private func fill() throws -> Bool {
    guard let rs = readStream else { return false }
    var chunk = [UInt8](repeating: 0, count: 65536)
    let n = CFReadStreamRead(rs, &chunk, chunk.count)
    if n > 0 { buffer.append(contentsOf: chunk[0..<n]); return true }
    if n == 0 { return false }
    let err = CFReadStreamGetError(rs)
    throw HQNCError(text: "读取失败（\(host)，错误域 \(err.domain) 代码 \(err.error)）")
  }

  // 读一行（含 CRLF 去除）；EOF 返回 nil。单行上限 1MB，超限抛错防恶意服务器撑爆内存。
  static let maxLineBytes = 1024 * 1024
  func readLine() throws -> String? {
    while true {
      if buffer.count > Self.maxLineBytes,
         buffer.firstIndex(of: 0x0A).map({ $0 - buffer.startIndex > Self.maxLineBytes }) ?? true {
        throw HQNCError(text: "服务器回复单行过长（超过 1MB），已断开")
      }
      if let idx = buffer.firstIndex(of: 0x0A) {
        var line = buffer[buffer.startIndex...idx]
        buffer.removeSubrange(buffer.startIndex...idx)
        if line.last == 0x0A { line = line.dropLast() }
        if line.last == 0x0D { line = line.dropLast() }
        return String(data: Data(line), encoding: .utf8)
          ?? String(data: Data(line), encoding: .isoLatin1) ?? ""
      }
      if try !fill() {
        if buffer.isEmpty { return nil }
        let rest = buffer; buffer.removeAll()
        return String(data: rest, encoding: .utf8) ?? ""
      }
    }
  }

  // 精确读 count 字节：literal 声明长度只认 0–1MB，负数/超限拒；
  // 短读（EOF 未凑满声明长度）抛错，绝不把截断数据当完整返回。
  func readExact(_ count: Int) throws -> Data {
    guard (0...(1024 * 1024)).contains(count) else {
      throw HQNCError(text: "IMAP literal 长度异常（\(count)），已断开")
    }
    while buffer.count < count {
      if try !fill() { break }
    }
    guard buffer.count >= count else {
      throw HQNCError(text: "IMAP 数据截断：声明 \(count) 字节，只收到 \(buffer.count) 字节")
    }
    let out = Data(buffer.prefix(count))
    buffer.removeFirst(count)
    return out
  }
}

// MARK: - IMAP 响应 S 表达式解析（ENVELOPE / BODYSTRUCTURE，含 literal）

indirect enum HQImapNode {
  case atom(String)
  case string(Data)
  case list([HQImapNode])
  var text: String {
    switch self {
    case .atom(let s): return s
    case .string(let d):
      return String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) ?? ""
    case .list: return ""
    }
  }
  var isNil: Bool { if case .atom(let s) = self { return s.uppercased() == "NIL" }; return false }
  var items: [HQImapNode] { if case .list(let a) = self { return a }; return [] }
}

struct HQImapParser {
  let bytes: [UInt8]; var pos = 0
  init(_ data: Data) { bytes = [UInt8](data) }
  mutating func skipSpaces() { while pos < bytes.count && bytes[pos] == 0x20 { pos += 1 } }
  mutating func parse() -> HQImapNode? {
    skipSpaces()
    guard pos < bytes.count else { return nil }
    let c = bytes[pos]
    if c == 0x28 { // (
      pos += 1; var items: [HQImapNode] = []
      while pos < bytes.count {
        skipSpaces()
        if pos < bytes.count && bytes[pos] == 0x29 { pos += 1; break }
        if let node = parse() { items.append(node) } else { break }
      }
      return .list(items)
    }
    if c == 0x22 { // quoted string
      pos += 1; var out = Data()
      while pos < bytes.count {
        let b = bytes[pos]; pos += 1
        if b == 0x5C && pos < bytes.count { out.append(bytes[pos]); pos += 1 }
        else if b == 0x22 { break }
        else { out.append(b) }
      }
      return .string(out)
    }
    if c == 0x7B { // {n}\r\n<literal>
      var end = pos + 1; var num = ""
      while end < bytes.count && bytes[end] != 0x7D {
        num.append(Character(UnicodeScalar(bytes[end]))); end += 1
      }
      let count = Int(num) ?? -1
      pos = end + 1
      if pos < bytes.count && bytes[pos] == 0x0D { pos += 1 }
      if pos < bytes.count && bytes[pos] == 0x0A { pos += 1 }
      // literal 声明长度界 0–1MB；负数/超限/超出实际字节按空串处理不崩、不越界
      guard (0...(1024 * 1024)).contains(count), pos + count <= bytes.count else {
        return .string(Data())
      }
      let slice = Array(bytes[pos..<(pos + count)])
      pos += slice.count
      return .string(Data(slice))
    }
    var atom = ""
    while pos < bytes.count {
      let b = bytes[pos]
      if b == 0x20 || b == 0x28 || b == 0x29 || b == 0x0D || b == 0x0A { break }
      atom.append(Character(UnicodeScalar(b))); pos += 1
    }
    if atom.isEmpty { pos += 1; return parse() }
    return .atom(atom)
  }
}

// MARK: - MIME 文本工具（encoded-word / 传输解码 / charset / HTML 转文本）

enum HQMailMime {
  static func decodeHeader(_ raw: String) -> String {
    // RFC 2047 encoded-word：=?charset?B/Q?...?=
    var result = raw
    let pattern = "=\\?([^?]+)\\?([BbQq])\\?([^?]*)\\?="
    guard let re = try? NSRegularExpression(pattern: pattern) else { return raw }
    var guardCount = 0
    while guardCount < 20 {
      guardCount += 1
      let range = NSRange(result.startIndex..., in: result)
      guard let m = re.firstMatch(in: result, range: range),
            let full = Range(m.range, in: result),
            let csR = Range(m.range(at: 1), in: result),
            let encR = Range(m.range(at: 2), in: result),
            let bodyR = Range(m.range(at: 3), in: result) else { break }
      let charset = String(result[csR]); let enc = String(result[encR]).uppercased()
      let body = String(result[bodyR])
      let data: Data?
      if enc == "B" { data = Data(base64Encoded: body) }
      else { data = decodeQuotedPrintable(Data(body.replacingOccurrences(of: "_", with: " ").utf8)) }
      let decoded = data.map { decodeCharset($0, charset: charset) } ?? body
      result.replaceSubrange(full, with: decoded)
    }
    // 相邻 encoded-word 间的空白按 RFC 忽略（简化：折叠多余空格不动正文）
    return result.trimmingCharacters(in: .whitespaces)
  }

  static func decodeCharset(_ data: Data, charset: String?) -> String {
    let name = (charset ?? "utf-8").trimmingCharacters(in: CharacterSet(charactersIn: "\" ")).lowercased()
    let normalized: String
    switch name {
    case "gb2312", "gbk", "x-gbk", "gb_2312-80", "chinese", "csiso58gb231280": normalized = "GB18030"
    case "utf8", "unicode-1-1-utf-8": normalized = "UTF-8"
    case "iso8859-1", "iso88591", "latin1": normalized = "ISO-8859-1"
    default: normalized = name
    }
    let cfEnc = CFStringConvertIANACharSetNameToEncoding(normalized as CFString)
    if cfEnc != kCFStringEncodingInvalidId {
      let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
      if let s = String(data: data, encoding: String.Encoding(rawValue: nsEnc)) { return s }
    }
    return String(data: data, encoding: .utf8)
      ?? String(data: data, encoding: .isoLatin1) ?? ""
  }

  static func decodeTransfer(_ data: Data, encoding: String?) -> Data {
    switch (encoding ?? "7bit").uppercased() {
    case "BASE64":
      let cleaned = String(data: data, encoding: .isoLatin1)?
        .filter { !$0.isWhitespace } ?? ""
      return Data(base64Encoded: cleaned) ?? data
    case "QUOTED-PRINTABLE":
      return decodeQuotedPrintable(data)
    default:
      return data
    }
  }

  static func decodeQuotedPrintable(_ data: Data) -> Data {
    var out = Data(); var i = 0
    let bytes = [UInt8](data)
    func hexVal(_ b: UInt8) -> UInt8? {
      switch b {
      case 48...57: return b - 48
      case 65...70: return b - 55
      case 97...102: return b - 87
      default: return nil
      }
    }
    while i < bytes.count {
      if bytes[i] == 0x3D { // =
        if i + 2 < bytes.count, let hi = hexVal(bytes[i + 1]), let lo = hexVal(bytes[i + 2]) {
          out.append(hi << 4 | lo); i += 3; continue
        }
        // 软换行 =\r\n 或 =\n
        var j = i + 1
        if j < bytes.count && bytes[j] == 0x0D { j += 1 }
        if j < bytes.count && bytes[j] == 0x0A { i = j + 1; continue }
        out.append(bytes[i]); i += 1
      } else {
        out.append(bytes[i]); i += 1
      }
    }
    return out
  }

  // 正文清洗：HTML 部分与 text 部分同一口径。text 部分常混样式表/注释/
  // 条件注释/实体/标签残渣，一并清掉，只留人读的正文。
  static func stripHtml(_ html: String) -> String { cleanBodyText(html) }

  static func cleanBodyText(_ raw: String) -> String {
    var s = raw
    func sub(_ pattern: String, _ replacement: String) {
      s = s.replacingOccurrences(of: pattern, with: replacement,
                                 options: [.regularExpression, .caseInsensitive])
    }
    // 注释与条件注释（含 Outlook mso 条件块）
    sub("(?s)<!--\\[if[^\\]]*\\]>.*?<!\\[endif\\]-->", " ")
    sub("(?s)<!--.*?-->", " ")
    sub("(?s)<!\\[if[^\\]]*\\]>.*?<!\\[endif\\]>", " ")
    // 不显示的块：脚本/样式/头部/标题/表单控件/SVG/VML
    sub("(?s)<(script|style|head|title|noscript|svg|form|select|textarea|button)[^>]*>.*?</\\1>", " ")
    sub("<(script|style|link|meta|base)[^>]*/?>", " ")
    sub("<\\?xml[^>]*\\?>", " ")
    sub("(?s)<![^>]*>", " ")
    // 块级标签转换行，其余标签剥掉
    sub("<br[^>]*>|</(p|div|tr|li|h[1-6]|table|blockquote|section|article|header|footer)>", "\n")
    sub("<li[^>]*>", "\n· ")
    sub("<[^>]+>", " ")
    // 残留属性碎片（style="..." / class=... 等标签剥完剩下的）
    sub("\\b(style|class|id|width|height|align|valign|bgcolor|cellpadding|cellspacing|border|href|src|alt|title)\\s*=\\s*\"[^\"]*\"", " ")
    sub("\\b(style|class|id)\\s*=\\s*'[^']*'", " ")
    // 实体解码（命名 + 十进制/十六进制数字实体），&amp; 放最后避免二次解码
    s = decodeEntities(s)
    // 实体转义藏着的标签再剥一遍（只认已知标签名，不动正文里的 < 比较符）
    sub("(?s)<(script|style|head|title|noscript)[^>]*>.*?</\\1>", " ")
    sub("</?(html|body|div|span|p|a|table|thead|tbody|tr|td|th|ul|ol|li|h[1-6]|img|br|hr|blockquote|pre|code|strong|em|b|i|u|font|center|section|article|header|footer)(\\s[^>]*)?/?>", " ")
    // CSS 规则残渣：选择器 { 声明 }（类/ID/元素/媒体查询），反复清嵌套
    for _ in 0..<4 {
      let before = s
      sub("(?m)^[ \\t]*[.#@][^{}\\n]{0,160}\\{[^{}]*\\}", " ")
      sub("(?m)^[ \\t]*(html|body|div|span|p|a|table|thead|tbody|tr|td|th|ul|ol|li|h[1-6]|img|blockquote|pre|code|strong|em|font|center|hr)([ ,>+~:.#\\[\\][^\\n{}]{0,100})?\\{[^{}]*:[^{}]*\\}", " ")
      if s == before { break }
    }
    // 纯 CSS 声明行与 mso-* / 厂商前缀行
    let cssProps = "color|background|background-color|font|font-family|font-size|font-weight|font-style|line-height|letter-spacing|text-align|text-decoration|text-transform|vertical-align|margin|margin-top|margin-bottom|margin-left|margin-right|padding|padding-top|padding-bottom|padding-left|padding-right|border|border-top|border-bottom|border-left|border-right|border-radius|border-collapse|width|height|max-width|min-width|max-height|min-height|display|position|top|left|right|bottom|float|clear|overflow|visibility|opacity|white-space|word-break|word-wrap|box-sizing|list-style|outline|cursor|src|mso-[a-z-]+|-webkit-[a-z-]+|-ms-[a-z-]+"
    sub("(?m)^[ \\t]*(" + cssProps + ")\\s*:\\s*[^;\\n{}]{1,160};[ \\t]*$", " ")
    sub("(?m)^[ \\t]*(" + cssProps + ")\\s*:\\s*[^;\\n{}]*([0-9](px|pt|em|rem|%)|#[0-9a-fA-F]{3,8}|rgb\\(|!important)[^;\\n{}]*[ \\t]*$", " ")
    sub("(?m)^[ \\t]*[{}][ \\t]*$", " ")
    sub("(?m)^[ \\t]*@import[^;\\n]*;?[ \\t]*$", " ")
    // 零宽字符与软连字符
    s = s.replacingOccurrences(of: "\u{200B}", with: "")
      .replacingOccurrences(of: "\u{200C}", with: "")
      .replacingOccurrences(of: "\u{200D}", with: "")
      .replacingOccurrences(of: "\u{FEFF}", with: "")
      .replacingOccurrences(of: "\u{00AD}", with: "")
    s = s.replacingOccurrences(of: "[ \\t\u{00A0}]+", with: " ",
                               options: .regularExpression)
    s = s.replacingOccurrences(of: " *\n *", with: "\n", options: .regularExpression)
    s = s.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
    return s.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func decodeEntities(_ raw: String) -> String {
    var s = raw
    // 数字实体 &#123; / &#x1F600;
    if let re = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|[0-9]+);") {
      var guardCount = 0
      while guardCount < 500 {
        guardCount += 1
        let range = NSRange(s.startIndex..., in: s)
        guard let m = re.firstMatch(in: s, range: range),
              let full = Range(m.range, in: s),
              let numR = Range(m.range(at: 1), in: s) else { break }
        let token = String(s[numR])
        let value: UInt32? = token.hasPrefix("x")
          ? UInt32(token.dropFirst(), radix: 16) : UInt32(token)
        let replacement = value.flatMap { UnicodeScalar($0) }.map { String($0) } ?? " "
        s.replaceSubrange(full, with: replacement)
      }
    }
    let named: [(String, String)] = [
      ("&nbsp;", " "), ("&ensp;", " "), ("&emsp;", " "), ("&thinsp;", " "),
      ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"),
      ("&#39;", "'"), ("&rsquo;", "'"), ("&lsquo;", "'"),
      ("&rdquo;", "\""), ("&ldquo;", "\""), ("&mdash;", "—"), ("&ndash;", "–"),
      ("&hellip;", "…"), ("&middot;", "·"), ("&bull;", "·"), ("&copy;", "©"),
      ("&reg;", "®"), ("&trade;", "™"), ("&deg;", "°"), ("&plusmn;", "±"),
      ("&times;", "×"), ("&divide;", "÷"), ("&euro;", "€"), ("&pound;", "£"),
      ("&yen;", "¥"), ("&cent;", "¢"), ("&sect;", "§"), ("&para;", "¶"),
      ("&laquo;", "«"), ("&raquo;", "»"), ("&larr;", "←"), ("&rarr;", "→"),
      ("&uarr;", "↑"), ("&darr;", "↓"), ("&check;", "✓"), ("&cross;", "✗"),
      ("&star;", "★"), ("&heart;", "♥"),
    ]
    for (entity, ch) in named {
      s = s.replacingOccurrences(of: entity, with: ch,
                                 options: .caseInsensitive)
    }
    // 未知命名实体清掉，不留 &xxx; 残渣（&amp; 最后单独处理）
    s = s.replacingOccurrences(of: "&(?!amp;)[a-zA-Z][a-zA-Z0-9]{1,10};",
                               with: " ", options: .regularExpression)
    s = s.replacingOccurrences(of: "&amp;", with: "&", options: .caseInsensitive)
    return s
  }

  // RFC 2231 参数：filename*=utf-8''%E4%B8%AD... 与 filename*0/*1 分段
  static func paramValue(_ params: HQImapNode?, _ key: String) -> String? {
    let items = params?.items ?? []
    var plain: String? = nil
    var segments: [(Int, String)] = []
    var encodedSingle: String? = nil
    var i = 0
    while i + 1 < items.count {
      let k = items[i].text.lowercased(); let v = items[i + 1].text
      if k == key { plain = v }
      else if k == key + "*" { encodedSingle = v }
      else if k.hasPrefix(key + "*") {
        let suffix = String(k.dropFirst(key.count + 1)).replacingOccurrences(of: "*", with: "")
        if let n = Int(suffix) { segments.append((n, v)) }
      }
      i += 2
    }
    if let encodedSingle { return decodeRfc2231(encodedSingle) }
    if !segments.isEmpty {
      let joined = segments.sorted { $0.0 < $1.0 }.map { $0.1 }.joined()
      return decodeRfc2231(joined)
    }
    return plain
  }

  static func decodeRfc2231(_ value: String) -> String {
    // charset'lang'percent-encoded
    let parts = value.split(separator: "'", maxSplits: 2).map(String.init)
    guard parts.count == 3 else { return decodeHeader(value) }
    let charset = parts[0]; let encoded = parts[2]
    var data = Data(); var idx = encoded.startIndex
    while idx < encoded.endIndex {
      let c = encoded[idx]
      if c == "%", let next = encoded.index(idx, offsetBy: 3, limitedBy: encoded.endIndex),
         let byte = UInt8(encoded[encoded.index(after: idx)..<next], radix: 16) {
        data.append(byte); idx = next
      } else {
        data.append(contentsOf: String(c).utf8); idx = encoded.index(after: idx)
      }
    }
    return decodeCharset(data, charset: charset)
  }
}

// MARK: - IMAP 客户端（993 隐式 TLS，EXAMINE 只读，BODY.PEEK 不标已读）

final class HQImapClient {
  private let account: HQMailAccount
  private let socket: HQMailSocket
  private let passwordOverride: String?
  private var tagSeq = 0
  init(account: HQMailAccount, passwordOverride: String? = nil) {
    self.account = account
    self.socket = HQMailSocket(host: account.imapHost)
    self.passwordOverride = passwordOverride
  }

  private func quoted(_ s: String) -> String {
    "\"" + s.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"") + "\""
  }

  // 服务器错误文本脱敏：绝不把本机密码带进界面/日志/崩溃报告
  private func redact(_ text: String) -> String {
    var out = text
    let pw = passwordOverride ?? account.password
    if pw.count >= 4 { out = out.replacingOccurrences(of: pw, with: "•••") }
    return String(out.prefix(180))
  }

  // 读到 tagged 行为止，返回 untagged 原始行（含 literal 原始字节拼接）。
  // 命令本身拒 CRLF（防密码/文件夹名注入第二条命令）；回复行数/总字节设上限。
  private func command(_ cmd: String) throws -> [Data] {
    guard !cmd.contains("\r"), !cmd.contains("\n"), !cmd.contains("\0") else {
      throw HQNCError(text: "命令含换行，已拒绝发送（请检查邮箱/密码/文件夹名）")
    }
    tagSeq += 1
    let tag = "A\(tagSeq)"
    try socket.send("\(tag) \(cmd)\r\n")
    var untagged: [Data] = []
    var totalBytes = 0
    while true {
      if untagged.count > 10_000 || totalBytes > 32 * 1024 * 1024 {
        throw HQNCError(text: "IMAP 回复过多/过大，已断开")
      }
      guard let line = try socket.readLine() else {
        throw HQNCError(text: "IMAP 连接被服务器关闭（\(account.imapHost)）")
      }
      if line.hasPrefix(tag + " ") {
        let rest = String(line.dropFirst(tag.count + 1))
        if rest.uppercased().hasPrefix("OK") { return untagged }
        throw HQNCError(text: "IMAP 失败：\(redact(rest))")
      }
      // literal：行尾 {n} 后跟 n 字节原始数据，拼回同一逻辑行供解析器吃
      var logical = Data(line.utf8)
      var current = line
      while let literalCount = try Self.trailingLiteral(current) {
        let raw = try socket.readExact(literalCount)
        logical.append(Data("\r\n".utf8)); logical.append(raw)
        guard let next = try socket.readLine() else {
          throw HQNCError(text: "IMAP literal 读取中断")
        }
        logical.append(Data(next.utf8))
        current = next
        if current.hasPrefix(tag + " ") {
          let rest = String(current.dropFirst(tag.count + 1))
          if rest.uppercased().hasPrefix("OK") { return untagged }
          throw HQNCError(text: "IMAP 失败：\(redact(rest))")
        }
      }
      totalBytes += logical.count
      untagged.append(logical)
    }
  }

  // 行尾 {n}/{n+} literal 声明：只认 0–1MB，负数/超限直接抛错拒收；
  // 花括号里不是数字的（主题等）不当 literal。
  static func trailingLiteral(_ line: String) throws -> Int? {
    guard line.hasSuffix("}"), let open = line.lastIndex(of: "{") else { return nil }
    var inside = String(line[line.index(after: open)..<line.index(before: line.endIndex)])
    if inside.hasSuffix("+") { inside = String(inside.dropLast()) }
    guard !inside.isEmpty,
          inside.allSatisfy({ $0.isNumber || $0 == "-" }),
          let count = Int(inside) else { return nil }
    guard (0...(1024 * 1024)).contains(count) else {
      throw HQNCError(text: "IMAP literal 长度异常（\(count)），已断开")
    }
    return count
  }

  func connectAndLogin() throws {
    let pw = passwordOverride ?? account.password
    guard HQMailSender.isValidAddress(account.email),
          HQMailSender.isValidHost(account.imapHost),
          !pw.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }) else {
      throw HQNCError(text: "邮箱/服务器/密码含换行等非法字符，请在账号页修正后再试。")
    }
    try socket.connect(port: account.imapPort, implicitTLS: true)
    // greeting
    guard let greeting = try socket.readLine() else {
      throw HQNCError(text: "IMAP 服务器无响应（\(account.imapHost)）")
    }
    if greeting.uppercased().hasPrefix("* BYE") {
      throw HQNCError(text: "IMAP 服务器拒绝连接：\(redact(greeting))")
    }
    _ = try command("LOGIN \(quoted(account.email)) \(quoted(passwordOverride ?? account.password))")
  }

  func logout() {
    _ = try? command("LOGOUT")
    socket.close()
  }

  private(set) var lastTotal = 0
  private(set) var currentFolder = "INBOX"
  // 返回文件夹邮件总数（EXAMINE 只读，不标已读）
  func examineInbox() throws -> Int { try examineMailbox("INBOX") }
  func examineMailbox(_ folder: String) throws -> Int {
    guard !folder.isEmpty, folder.count <= 255,
          !folder.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }) else {
      throw HQNCError(text: "文件夹名不对，已拒绝打开")
    }
    currentFolder = folder
    let rows = try command("EXAMINE \(quoted(folder))")
    for row in rows {
      let line = String(data: row, encoding: .utf8) ?? ""
      // * 123 EXISTS
      let parts = line.split(separator: " ").map(String.init)
      if parts.count >= 3, parts[0] == "*", parts[2].uppercased() == "EXISTS" {
        lastTotal = Int(parts[1]) ?? 0
        return lastTotal
      }
    }
    lastTotal = 0
    return 0
  }

  // 文件夹列表：LIST "" "*"（上限 200 个，INBOX 排第一）
  func listFolders() throws -> [String] {
    let rows = try command("LIST \"\" \"*\"")
    var names: [String] = []
    for row in rows {
      var parser = HQImapParser(row)
      _ = parser.parse() // *
      guard parser.parse()?.text.uppercased() == "LIST" else { continue }
      _ = parser.parse() // flags
      _ = parser.parse() // delimiter
      let name = parser.parse()?.text ?? ""
      let clean = name.trimmingCharacters(in: .whitespaces)
      if !clean.isEmpty, clean.count <= 255,
         !clean.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }),
         !names.contains(clean) {
        names.append(clean)
      }
      if names.count >= 200 { break }
    }
    names.sort { a, b in
      if a.uppercased() == "INBOX" { return true }
      if b.uppercased() == "INBOX" { return false }
      return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
    }
    return names.isEmpty ? ["INBOX"] : names
  }

  struct StructureInfo {
    var textSection: String?; var textEncoding: String?; var textCharset: String?
    var htmlSection: String?; var htmlEncoding: String?; var htmlCharset: String?
    var attachments: [HQMailAttachment] = []
    var sectionEncoding: [String: String] = [:]
  }

  // BODYSTRUCTURE 树走查（照安卓 MailClient.walkStructure）
  static func walkStructure(_ node: HQImapNode, section: String,
                            info: inout StructureInfo, nestedSingle: Bool = false) {
    let items = node.items
    guard !items.isEmpty else { return }
    if let first = items.first, case .list = first {
      // multipart：子部分列表 + subtype + params...
      var index = 0
      for child in items {
        if case .list = child {
          index += 1
          let childSection = section.isEmpty ? "\(index)" : "\(section).\(index)"
          walkStructure(child, section: childSection, info: &info)
        } else { break }
      }
      return
    }
    let type = items.count > 0 ? items[0].text.uppercased() : ""
    let subtype = items.count > 1 ? items[1].text.uppercased() : ""
    if type == "MESSAGE" && subtype == "RFC822" {
      // items: type subtype params id desc encoding size envelope bodystructure lines...
      if items.count > 8 {
        let inner = items[8]
        let innerIsMulti = inner.items.first.map { if case .list = $0 { return true }; return false } ?? false
        walkStructure(inner, section: section, info: &info, nestedSingle: !innerIsMulti)
      }
      return
    }
    // leaf: type subtype params id desc encoding size [lines] [md5] [disposition] ...
    let params: HQImapNode? = items.count > 2 ? items[2] : nil
    let encoding = items.count > 5 && !items[5].isNil ? items[5].text : nil
    let size = items.count > 6 ? Int(items[6].text) ?? 0 : 0
    var disposition: String? = nil
    var dispositionParams: HQImapNode? = nil
    // disposition 在 size 之后：text/* 多一个 lines 字段，位置不定，扫描找 ("ATTACHMENT"/"INLINE" params)
    for i in 7..<items.count {
      let sub = items[i].items
      if sub.count >= 1 {
        let head = sub[0].text.uppercased()
        if head == "ATTACHMENT" || head == "INLINE" {
          disposition = head
          dispositionParams = sub.count > 1 ? sub[1] : nil
          break
        }
      }
    }
    let rawName = HQMailMime.paramValue(dispositionParams, "filename")
      ?? HQMailMime.paramValue(params, "name")
    let name = rawName.map { HQMailMime.decodeHeader($0.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))) }
      .flatMap { $0.isEmpty ? nil : $0 }
    let sec: String
    if section.isEmpty { sec = "TEXT" }
    else if nestedSingle && type == "TEXT" { sec = section + ".TEXT" }
    else { sec = section }
    if type == "TEXT" && (subtype == "PLAIN" || subtype == "HTML") && name == nil {
      let charset = HQMailMime.paramValue(params, "charset")
      if subtype == "PLAIN" && info.textSection == nil {
        info.textSection = sec; info.textEncoding = encoding; info.textCharset = charset
      } else if subtype == "HTML" && info.htmlSection == nil {
        info.htmlSection = sec; info.htmlEncoding = encoding; info.htmlCharset = charset
      }
      return
    }
    let isAttachment = disposition == "ATTACHMENT" ||
      (disposition == "INLINE" && name != nil) ||
      (name != nil && type != "TEXT")
    if isAttachment, let name {
      let mime = (type.isEmpty || subtype.isEmpty)
        ? "application/octet-stream" : "\(type.lowercased())/\(subtype.lowercased())"
      let approx = (encoding ?? "").uppercased() == "BASE64" ? size * 3 / 4 : size
      info.attachments.append(HQMailAttachment(name: name, sizeBytes: approx,
                                               mimeType: mime, section: sec,
                                               encodedSizeBytes: max(0, size)))
      info.sectionEncoding[sec] = encoding ?? "7BIT"
    }
  }

  // ENVELOPE: (date subject from sender reply-to to cc bcc in-reply-to message-id)
  static func parseEnvelope(_ node: HQImapNode) -> (date: Date, subject: String, from: String) {
    let items = node.items
    var date = Date(); var subject = "(无主题)"; var from = ""
    if items.count > 0, !items[0].isNil {
      date = parseMailDate(items[0].text) ?? Date()
    }
    if items.count > 1, !items[1].isNil {
      let s = HQMailMime.decodeEntities(HQMailMime.decodeHeader(items[1].text))
      if !s.isEmpty { subject = s }
    }
    if items.count > 2 {
      // from: ((name route mailbox host) ...)
      if let first = items[2].items.first {
        let parts = first.items
        let name = parts.count > 0 && !parts[0].isNil
          ? HQMailMime.decodeEntities(HQMailMime.decodeHeader(parts[0].text)) : ""
        let mailbox = parts.count > 2 && !parts[2].isNil ? parts[2].text : ""
        let host = parts.count > 3 && !parts[3].isNil ? parts[3].text : ""
        let addr = mailbox.isEmpty ? "" : (host.isEmpty ? mailbox : mailbox + "@" + host)
        from = name.isEmpty ? addr : (addr.isEmpty ? name : "\(name) <\(addr)>")
      }
    }
    return (date, subject, from)
  }

  static func parseMailDate(_ raw: String) -> Date? {
    let cleaned = raw.replacingOccurrences(of: "\\s*\\([^)]*\\)\\s*$", with: "",
                                           options: .regularExpression)
      .trimmingCharacters(in: .whitespaces)
    let formats = ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z",
                   "EEE, d MMM yyyy HH:mm Z", "EEE, d MMM yy HH:mm:ss Z"]
    for f in formats {
      let df = DateFormatter()
      df.locale = Locale(identifier: "en_US_POSIX")
      df.dateFormat = f
      if let d = df.date(from: cleaned) { return d }
    }
    return nil
  }

  // 一封待补正文的信封（先信封后正文：信封先上屏，正文逐封补）
  struct EnvelopeItem {
    var message: HQMailMessage
    var info: StructureInfo
  }

  // 信封：FETCH ENVELOPE+BODYSTRUCTURE+UID，不拉正文。
  // skipNewest>0 时取更早一页（分页加载更早，不重拉已加载的）。
  func fetchEnvelopes(limit: Int = 30, folder: String = "INBOX",
                      skipNewest: Int = 0) throws -> [EnvelopeItem] {
    let total = try examineMailbox(folder)
    let end = total - max(0, skipNewest)
    if total <= 0 || end <= 0 { return [] }
    let start = max(1, end - max(1, limit) + 1)
    let rows = try command("FETCH \(start):\(end) (UID ENVELOPE BODYSTRUCTURE)")
    struct Partial { var uid = 0; var envelope: HQImapNode?; var structure: HQImapNode? }
    var partials: [Partial] = []
    for row in rows {
      var parser = HQImapParser(row)
      _ = parser.parse() // *
      _ = parser.parse() // seq
      _ = parser.parse() // FETCH
      guard let list = parser.parse(), case .list(let items) = list else { continue }
      var partial = Partial()
      var i = 0
      while i + 1 < items.count {
        let key = items[i].text.uppercased()
        if key == "UID" { partial.uid = Int(items[i + 1].text) ?? 0 }
        else if key == "ENVELOPE" { partial.envelope = items[i + 1] }
        else if key == "BODYSTRUCTURE" { partial.structure = items[i + 1] }
        i += 2
      }
      if partial.uid > 0 { partials.append(partial) }
    }
    var out: [EnvelopeItem] = []
    for partial in partials.reversed() {
      let env = partial.envelope.map { Self.parseEnvelope($0) }
        ?? (date: Date(), subject: "(无主题)", from: "")
      var info = StructureInfo()
      var error = ""
      if let structure = partial.structure {
        Self.walkStructure(structure, section: "", info: &info)
      } else {
        error = "服务器没有返回邮件结构"
      }
      let snippet = !info.attachments.isEmpty && info.textSection == nil && info.htmlSection == nil
        ? "附件：" + info.attachments.map { $0.name }.joined(separator: "、")
        : "正在读取正文…"
      let msg = HQMailMessage(from: env.from, subject: env.subject, date: env.date,
        snippet: snippet, body: "", accountEmail: account.email, uid: partial.uid,
        attachments: info.attachments, error: error, folder: folder)
      out.append(EnvelopeItem(message: msg, info: info))
    }
    return out
  }

  // 补一封正文（512KB 上限）：text 与 HTML 同一清洗口径；
  // text 清洗后为空/过短且有 HTML 时改用 HTML 清洗结果（text 常整段样式残渣）
  func fetchBody(_ item: EnvelopeItem) -> HQMailMessage {
    let base = item.message
    let info = item.info
    var body = ""
    var error = base.error
    func loadSection(_ section: String, encoding: String?, charset: String?) throws -> String {
      let raw = try fetchSection(uid: base.uid, section: section,
                                 offset: 0, length: 512 * 1024)
      let decoded = HQMailMime.decodeTransfer(raw.data, encoding: encoding)
      var text = HQMailMime.cleanBodyText(
        HQMailMime.decodeCharset(decoded, charset: charset))
      if raw.truncated { text += "\n\n…（正文过长，只显示前一部分）" }
      return text
    }
    do {
      if let section = info.textSection {
        body = try loadSection(section, encoding: info.textEncoding,
                               charset: info.textCharset)
      }
      if body.count < 20, let section = info.htmlSection {
        let htmlBody = try loadSection(section, encoding: info.htmlEncoding,
                                       charset: info.htmlCharset)
        if htmlBody.count > body.count { body = htmlBody }
      }
    } catch let e {
      error = String(e.localizedDescription.prefix(200))
    }
    let snippet: String
    if !body.isEmpty {
      snippet = String(body.replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
        .trimmingCharacters(in: .whitespaces).prefix(120))
    } else if !info.attachments.isEmpty {
      snippet = "附件：" + info.attachments.map { $0.name }.joined(separator: "、")
    } else if !error.isEmpty {
      snippet = "⚠ " + error
    } else { snippet = "" }
    return HQMailMessage(from: base.from, subject: base.subject, date: base.date,
      snippet: snippet, body: body, accountEmail: base.accountEmail, uid: base.uid,
      attachments: info.attachments, error: error, folder: base.folder)
  }

  // 信封 + 逐封正文（整取，供不需要分段上屏的调用方）
  func fetchInbox(limit: Int = 30) throws -> [HQMailMessage] {
    try fetchEnvelopes(limit: limit).map { fetchBody($0) }
  }

  // BODY.PEEK[section]<offset.length>，返回原始（未解码）字节
  func fetchSection(uid: Int, section: String, offset: Int, length: Int) throws
    -> (data: Data, truncated: Bool) {
    guard uid > 0, offset >= 0, (1...(1024 * 1024)).contains(length),
          section.allSatisfy({ $0.isNumber || $0 == "." || $0.isLetter }) else {
      throw HQNCError(text: "邮件部分参数不对，已拒绝读取")
    }
    let rows = try command("UID FETCH \(uid) (BODY.PEEK[\(section)]<\(offset).\(length)>)")
    for row in rows {
      if let data = try Self.extractBodyLiteral(row) {
        return (data, data.count >= length)
      }
    }
    throw HQNCError(text: "正文部分读取失败（section \(section)）")
  }

  // 附件整段下载：64KB 分片 BODY.PEEK[n]<off.len>，拼齐后一次解码（防分片切坏 base64）。
  // 64MB 上限拼入前判（不先拼爆内存再报）；声明编码长度已知时短读抛截断错。
  func downloadAttachment(uid: Int, section: String, encoding: String?,
                          expectedEncodedBytes: Int = 0) throws -> Data {
    let maxRaw = 64 * 1024 * 1024
    if expectedEncodedBytes > maxRaw {
      throw HQNCError(text: "附件过大（声明超过 64MB），已停止下载")
    }
    var raw = Data(); var offset = 0
    while true {
      let chunk = try fetchSection(uid: uid, section: section, offset: offset, length: 65536)
      if chunk.data.isEmpty { break }
      guard chunk.data.count <= maxRaw - raw.count else {
        throw HQNCError(text: "附件过大（超过 64MB），已停止下载")
      }
      raw.append(chunk.data)
      offset += chunk.data.count
      if chunk.data.count < 65536 { break }
    }
    if expectedEncodedBytes > 0, raw.count < expectedEncodedBytes {
      throw HQNCError(text: "附件下载截断：声明 \(expectedEncodedBytes) 字节，只收到 \(raw.count) 字节，请重试")
    }
    // encoding 未知时先按结构重查一遍
    var enc = encoding
    if enc == nil {
      let rows = try command("UID FETCH \(uid) (BODYSTRUCTURE)")
      for row in rows {
        var parser = HQImapParser(row)
        _ = parser.parse(); _ = parser.parse(); _ = parser.parse()
        if let list = parser.parse(), case .list(let items) = list {
          var i = 0
          while i + 1 < items.count {
            if items[i].text.uppercased() == "BODYSTRUCTURE" {
              var info = StructureInfo()
              Self.walkStructure(items[i + 1], section: "", info: &info)
              enc = info.sectionEncoding[section]
            }
            i += 2
          }
        }
      }
    }
    let decoded = HQMailMime.decodeTransfer(raw, encoding: enc)
    if decoded.count > 64 * 1024 * 1024 {
      throw HQNCError(text: "附件过大（解码后超过 64MB），已停止下载")
    }
    return decoded
  }

  // 从 "* n FETCH (UID x BODY[1]<0> {n}\r\n<bytes>)" 提取 literal 字节。
  // 声明长度界 0–1MB 且实际字节不足声明数即抛截断错，不返回短数据冒充完整。
  static func extractBodyLiteral(_ row: Data) throws -> Data? {
    let bytes = [UInt8](row)
    // 找 BODY[ 或 BODY.PEEK[ 后的 {n}
    var i = 0
    while i < bytes.count {
      if bytes[i] == 0x7B { // {
        var j = i + 1; var num = ""
        while j < bytes.count && bytes[j] != 0x7D {
          num.append(Character(UnicodeScalar(bytes[j]))); j += 1
        }
        if let count = Int(num), j < bytes.count {
          guard (0...(1024 * 1024)).contains(count) else {
            throw HQNCError(text: "IMAP literal 长度异常（\(count)），已断开")
          }
          var start = j + 1
          if start < bytes.count && bytes[start] == 0x0D { start += 1 }
          if start < bytes.count && bytes[start] == 0x0A { start += 1 }
          guard start + count <= bytes.count else {
            throw HQNCError(text: "IMAP 数据截断：声明 \(count) 字节，只收到 \(max(0, bytes.count - start)) 字节")
          }
          return Data(bytes[start..<(start + count)])
        }
      }
      i += 1
    }
    // 无 literal：BODY[...] "quoted" 形式
    var parser = HQImapParser(row)
    _ = parser.parse(); _ = parser.parse(); _ = parser.parse()
    if let list = parser.parse(), case .list(let items) = list {
      var k = 0
      while k + 1 < items.count {
        if items[k].text.uppercased().hasPrefix("BODY") {
          if case .string(let d) = items[k + 1] { return d }
          if items[k + 1].isNil { return Data() }
        }
        k += 2
      }
    }
    return nil
  }
}

// MARK: - SMTP 发信（465 隐式 TLS / 587 STARTTLS 强制，AUTH LOGIN）

struct HQMailOutgoingAttachment: Identifiable, Equatable {
  var id = UUID()
  let name: String; let data: Data; let mimeType: String
}

enum HQMailSender {
  /// 主机名校验：拒空白/CRLF/控制字符/URL 残渣，只认域名或 IP 形态
  static func isValidHost(_ raw: String) -> Bool {
    let s = raw.trimmingCharacters(in: .whitespaces)
    guard s == raw, !s.isEmpty, s.count <= 253,
          !s.contains(where: { $0.isWhitespace || $0 == "/" || $0 == ":" || $0 == "@"
            || $0 == "?" || $0 == "#" || $0 == "<" || $0 == ">" || $0 == "\"" || $0 == "'" })
    else { return false }
    let labels = s.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2 else { return false }
    return labels.allSatisfy { label in
      !label.isEmpty && label.count <= 63
        && !label.hasPrefix("-") && !label.hasSuffix("-")
        && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }
  }
  static func hasCRLFOrControl(_ s: String) -> Bool {
    s.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" })
  }
  static let maxOutgoingAttachmentBytes = 15 * 1024 * 1024
  /// 地址校验：拒 CRLF/空白/尖括号注入（SMTP 命令与邮件头都拼地址）
  static func isValidAddress(_ raw: String) -> Bool {
    let s = raw.trimmingCharacters(in: .whitespaces)
    guard s == raw, !s.isEmpty, s.count <= 254,
          !s.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" || $0 == "," || $0 == ";" })
    else { return false }
    let parts = s.split(separator: "@", omittingEmptySubsequences: false)
    guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
          !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") else { return false }
    return true
  }
  static func send(account: HQMailAccount, to: [String], cc: [String] = [],
                   subject: String, body: String,
                   attachments: [HQMailOutgoingAttachment] = []) throws {
    guard isValidAddress(account.email), !hasCRLFOrControl(account.password),
          !hasCRLFOrControl(account.resendKey) else {
      throw HQNCError(text: "发件账号邮箱/密码/Key 含换行等非法字符，请在账号页修正后再发。")
    }
    let bad = (to + cc).filter { !isValidAddress($0) }
    guard !to.isEmpty, bad.isEmpty else {
      throw HQNCError(text: "收件人/抄送地址不对：\(bad.joined(separator: "、"))（不能含空格/换行/尖括号）")
    }
    let attachTotal = attachments.reduce(0) { $0 + $1.data.count }
    guard attachTotal <= maxOutgoingAttachmentBytes else {
      throw HQNCError(text: "附件总大小超过 15MB，已停止发送，请删减附件。")
    }
    let subject = subject.replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
    if account.isViGs {
      if account.resendKey.isEmpty {
        throw HQNCError(text: "请先在“账号”页点一下 \(account.email)，填写 Resend Key（只存本机）再发信。")
      }
      _ = try sendViaResend(from: account.email, key: account.resendKey,
                            to: to, cc: cc, subject: subject, body: body,
                            attachments: attachments)
      return
    }
    guard isValidHost(account.smtpHost) else {
      throw HQNCError(text: "发信服务器地址不对（不能含空格/换行），请在账号页修正后再发。")
    }
    let socket = HQMailSocket(host: account.smtpHost)
    defer { socket.close() }
    try socket.connect(port: account.smtpPort, implicitTLS: !account.smtpStartTls)
    try expect(socket, codes: [220])
    try smtpCommand(socket, "EHLO daminghq.local", codes: [250])
    if account.smtpStartTls {
      // 强制 STARTTLS，不许明文回退（照安卓 v1.9）
      try smtpCommand(socket, "STARTTLS", codes: [220])
      try socket.startTLS()
      try smtpCommand(socket, "EHLO daminghq.local", codes: [250])
    }
    try smtpCommand(socket, "AUTH LOGIN", codes: [334])
    try smtpCommand(socket, Data(account.email.utf8).base64EncodedString(), codes: [334])
    try smtpCommand(socket, Data(account.password.utf8).base64EncodedString(), codes: [235])
    try smtpCommand(socket, "MAIL FROM:<\(account.email)>", codes: [250])
    for rcpt in to + cc {
      try smtpCommand(socket, "RCPT TO:<\(rcpt)>", codes: [250, 251])
    }
    try smtpCommand(socket, "DATA", codes: [354])
    let dateFmt = DateFormatter()
    dateFmt.locale = Locale(identifier: "en_US_POSIX")
    dateFmt.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
    let subjectEncoded = "=?UTF-8?B?\(Data(subject.utf8).base64EncodedString())?="
    var payload = "From: <\(account.email)>\r\n"
    payload += "To: \(to.joined(separator: ", "))\r\n"
    if !cc.isEmpty { payload += "Cc: \(cc.joined(separator: ", "))\r\n" }
    payload += "Subject: \(subjectEncoded)\r\n"
    payload += "Date: \(dateFmt.string(from: Date()))\r\n"
    payload += "MIME-Version: 1.0\r\n"
    func b64Lines(_ data: Data) -> String {
      let b64 = data.base64EncodedString()
      var out = ""; var idx = b64.startIndex
      while idx < b64.endIndex {
        let next = b64.index(idx, offsetBy: 76, limitedBy: b64.endIndex) ?? b64.endIndex
        out += String(b64[idx..<next]) + "\r\n"
        idx = next
      }
      return out
    }
    if attachments.isEmpty {
      payload += "Content-Type: text/plain; charset=UTF-8\r\n"
      payload += "Content-Transfer-Encoding: base64\r\n\r\n"
      payload += b64Lines(Data(body.utf8))
    } else {
      let boundary = "hqmail-" + UUID().uuidString
      payload += "Content-Type: multipart/mixed; boundary=\"\(boundary)\"\r\n\r\n"
      payload += "--\(boundary)\r\n"
      payload += "Content-Type: text/plain; charset=UTF-8\r\n"
      payload += "Content-Transfer-Encoding: base64\r\n\r\n"
      payload += b64Lines(Data(body.utf8))
      for att in attachments {
        // 文件名拒 CRLF/引号注入；非 ASCII 走 RFC 2231 filename*
        let safeName = att.name
          .components(separatedBy: CharacterSet.controlCharacters).joined()
          .replacingOccurrences(of: "\"", with: "_")
          .replacingOccurrences(of: "\\", with: "_")
        let mime = att.mimeType.contains("/") && !hasCRLFOrControl(att.mimeType)
          ? att.mimeType : "application/octet-stream"
        let encodedName = safeName.addingPercentEncoding(
          withAllowedCharacters: CharacterSet.alphanumerics.union(
            CharacterSet(charactersIn: "!#$&+-.^_`|~"))) ?? "attachment"
        payload += "--\(boundary)\r\n"
        payload += "Content-Type: \(mime); name*=UTF-8''\(encodedName)\r\n"
        payload += "Content-Transfer-Encoding: base64\r\n"
        payload += "Content-Disposition: attachment; filename*=UTF-8''\(encodedName)\r\n\r\n"
        payload += b64Lines(att.data)
      }
      payload += "--\(boundary)--\r\n"
    }
    payload += ".\r\n"
    try socket.send(payload)
    try expect(socket, codes: [250])
    _ = try? smtpCommand(socket, "QUIT", codes: [221])
  }

  private static func smtpCommand(_ socket: HQMailSocket, _ cmd: String, codes: [Int]) throws {
    guard !hasCRLFOrControl(cmd) else {
      throw HQNCError(text: "发信命令含换行，已拒绝发送（请检查邮箱/密码）")
    }
    try socket.send(cmd + "\r\n")
    try expect(socket, codes: codes)
  }

  private static func expect(_ socket: HQMailSocket, codes: [Int]) throws {
    var lastLine = ""
    while true {
      guard let line = try socket.readLine() else {
        throw HQNCError(text: "SMTP 连接被服务器关闭")
      }
      lastLine = line
      // 多行回复：250-... 直到 250<space>
      if line.count >= 4, let code = Int(line.prefix(3)) {
        let sep = line[line.index(line.startIndex, offsetBy: 3)]
        if sep == "-" { continue }
        if codes.contains(code) { return }
        throw HQNCError(text: "SMTP 失败：\(String(line.prefix(180)))")  // 服务器回复不含本机密码（AUTH 只发 base64）
      }
      if !line.isEmpty { continue }
      throw HQNCError(text: "SMTP 回复无法解析：\(String(lastLine.prefix(120)))")
    }
  }

  // Resend HTTPS API（照安卓 ResendApi.kt），返回 Resend id
  static func sendViaResend(from: String, key: String, to: [String], cc: [String] = [],
                            subject: String, body: String,
                            attachments: [HQMailOutgoingAttachment] = []) throws -> String {
    guard !to.isEmpty, isValidAddress(from),
          (to + cc).allSatisfy({ isValidAddress($0) }) else {
      throw HQNCError(text: "请填写正确的收件人/抄送邮箱")
    }
    let cleanKey = key.trimmingCharacters(in: .whitespaces)
    guard !cleanKey.isEmpty, !cleanKey.contains(where: { $0.isWhitespace }),
          !hasCRLFOrControl(cleanKey) else {
      throw HQNCError(text: "Resend Key 格式不对（含空格/换行），请在账号页修正。")
    }
    guard let url = URL(string: "https://api.resend.com/emails") else {
      throw HQNCError(text: "Resend 地址无效")
    }
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.timeoutInterval = 30
    req.setValue("Bearer " + cleanKey, forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    var obj: [String: Any] = ["from": from, "to": to, "subject": subject, "text": body]
    if !cc.isEmpty { obj["cc"] = cc }
    if !attachments.isEmpty {
      obj["attachments"] = attachments.map { att in
        ["filename": att.name
           .components(separatedBy: CharacterSet.controlCharacters).joined(),
         "content": att.data.base64EncodedString()] as [String: Any]
      }
    }
    req.httpBody = try JSONSerialization.data(withJSONObject: obj)
    let sem = DispatchSemaphore(value: 0)
    var resultData: Data?; var status = 0; var resultError: Error?
    URLSession.shared.dataTask(with: req) { data, resp, error in
      resultData = data; resultError = error
      status = (resp as? HTTPURLResponse)?.statusCode ?? 0
      sem.signal()
    }.resume()
    sem.wait()
    if let resultError { throw resultError }
    let root: Any = resultData.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? ""
    if status >= 200 && status < 300 {
      let d = HQNC.dict(root, ["data"])
      return HQNC.firstStr(d, ["id", "messageId"])
    }
    let msg = HQNC.errText(root, status: status)
    throw HQNCError(text: "Resend 发信失败（\(status)）：\(msg.isEmpty ? "请检查 Resend Key 是否正确、vi.gs 是否已验证" : msg)")
  }

  // 测试登录：vi.gs 测 Resend Key 是否已填；其余 IMAP LOGIN（照安卓）
  static func testLogin(account: HQMailAccount, password: String? = nil,
                        resendKey: String? = nil) throws -> String {
    guard isValidAddress(account.email),
          !hasCRLFOrControl(password ?? account.password),
          !hasCRLFOrControl(resendKey ?? account.resendKey),
          account.isViGs || isValidHost(account.imapHost) else {
      throw HQNCError(text: "邮箱/服务器/密码/Key 含换行等非法字符，请修正后再试。")
    }
    if account.isViGs {
      if (resendKey ?? account.resendKey).isEmpty {
        throw HQNCError(text: "vi.gs 不走网易登录：请先填 Resend Key（发信走 Resend），收信走 Gmail 转发。")
      }
      return "Resend Key 已填（发信走 Resend，收信走 Gmail 转发）"
    }
    let client = HQImapClient(account: account, passwordOverride: password)
    try client.connectAndLogin()
    client.logout()
    return "登录成功"
  }
}

// MARK: - 备份导入/导出（兼容安卓 Backup.kt formatVersion 1）

enum HQMailBackup {
  static let formatVersion = 1
  static let maxImportBytes = 5 * 1024 * 1024

  static func exportData(accounts: [HQMailAccount], totp: [HQMailTotpEntry]) throws -> Data {
    let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let obj: [String: Any] = [
      "app": "daming-mail",
      "formatVersion": formatVersion,
      "exportedAt": df.string(from: Date()),
      "accounts": accounts.map { acc in
        [
          "email": acc.email, "password": acc.password, "platform": acc.platform.rawValue,
          "imapHost": acc.imapHost, "imapPort": acc.imapPort,
          "smtpHost": acc.smtpHost, "smtpPort": acc.smtpPort,
          "smtpStartTls": acc.smtpStartTls, "resendApiKey": acc.resendKey,
        ] as [String: Any]
      },
      "totp": totp.map { ["label": $0.label, "secret": $0.secret,
                          "digits": $0.digits, "period": $0.period,
                          "algorithm": $0.algorithm, "issuer": $0.issuer,
                          "account": $0.account] as [String: Any] },
    ]
    return try JSONSerialization.data(withJSONObject: obj,
                                      options: [.prettyPrinted, .sortedKeys])
  }

  // 加密导出：口令 -> PBKDF2-HMAC-SHA256（310000 次，与密匣同参）-> AES-256-GCM
  // 封内层 v1 明文 JSON；外层只留盐/参数/密文。安卓旧版读不了加密包（无 accounts
  // 会报错拒绝，不会误导入），要与安卓互通仍选明文导出。
  static let encAad = "daming-mail/backup/v1"
  static let encIterations = 310_000

  static func exportEncryptedData(accounts: [HQMailAccount],
                                  totp: [HQMailTotpEntry],
                                  passphrase: String) throws -> Data {
    guard passphrase.count >= 8 else {
      throw HQNCError(text: "备份口令至少 8 位")
    }
    let plain = try exportData(accounts: accounts, totp: totp)
    let salt = MXCrypto.newSaltB64()
    guard let key = MXCrypto.deriveKey(password: passphrase, saltB64: salt,
                                       iterations: encIterations),
          let packed = MXCrypto.encryptBytes(key: key, plaintext: plain, aad: encAad)
    else { throw HQNCError(text: "加密失败，请重试") }
    let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let obj: [String: Any] = [
      "app": "daming-mail",
      "formatVersion": formatVersion,
      "encrypted": true,
      "encVersion": 1,
      "kdf": "PBKDF2-HMAC-SHA256",
      "iterations": encIterations,
      "salt": salt,
      "cipher": "AES-256-GCM",
      "exportedAt": df.string(from: Date()),
      "data": packed,
    ]
    return try JSONSerialization.data(withJSONObject: obj,
                                      options: [.prettyPrinted, .sortedKeys])
  }

  // 是否加密备份包（导入时先判，加密包要先问口令再走 parseImport）
  static func isEncrypted(_ data: Data) -> Bool {
    guard data.count <= maxImportBytes,
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return false }
    return HQNC.bool(root["encrypted"]) && !HQNC.str(root["data"]).isEmpty
  }

  // 口令解密加密包 -> 内层 v1 明文 JSON；口令错/包被改动 GCM 校验必失败
  static func decryptImport(_ data: Data, passphrase: String) throws -> Data {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          HQNC.bool(root["encrypted"]) else {
      throw HQNCError(text: "这不是加密备份文件")
    }
    if HQNC.int(root["encVersion"] ?? 1) > 1 {
      throw HQNCError(text: "这份加密备份是新版 App 导出的，请先升级大明总部再导入")
    }
    let iterations = HQNC.int(root["iterations"] ?? encIterations)
    // 迭代次数界 100k–2M 防弱化/拖死；盐长 16–64 字节校验
    guard (100_000...2_000_000).contains(iterations),
          let saltData = Data(base64Encoded: HQNC.str(root["salt"])),
          (16...64).contains(saltData.count),
          let key = MXCrypto.deriveKey(password: passphrase,
                                       saltB64: HQNC.str(root["salt"]),
                                       iterations: iterations) else {
      throw HQNCError(text: "加密备份参数不对，无法解密")
    }
    do {
      return try MXCrypto.decryptBytes(key: key, packedB64: HQNC.str(root["data"]),
                                       aad: encAad)
    } catch {
      throw HQNCError(text: "口令不对，或备份文件已损坏")
    }
  }

  struct Imported {
    var account: HQMailAccount; var password: String; var resendKey: String
  }
  struct ImportResult {
    var imported: [Imported] = []
    var totpImported: [HQMailTotpEntry] = []
    var skipped = 0
    var skippedReasons: [String] = []  // 空凭据/格式不对逐条报因，不只报数
    var hostReset = 0
  }

  static func parseImport(_ data: Data) throws -> ImportResult {
    if data.count > maxImportBytes {
      throw HQNCError(text: "备份文件太大（超过 5MB），这不像大明邮箱大师导出的备份，已拒绝导入")
    }
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw HQNCError(text: "这不是大明邮箱大师的备份文件（JSON 无法解析）")
    }
    let version = HQNC.int(root["formatVersion"] ?? formatVersion)
    if version > formatVersion {
      throw HQNCError(text: "这份备份是新版 App 导出的（格式 v\(version)），请先把大明邮箱大师升级到最新版再导入")
    }
    guard let arr = root["accounts"] as? [[String: Any]] else {
      throw HQNCError(text: "这不是大明邮箱大师的备份文件（里面没有 accounts）")
    }
    var result = ImportResult()
    var byEmail: [String: Imported] = [:]
    var order: [String] = []
    for jo in arr {
      let email = HQNC.str(jo["email"]).trimmingCharacters(in: .whitespaces).lowercased()
      guard HQMailSender.isValidAddress(email) else {
        result.skipped += 1
        result.skippedReasons.append("账号「\(email.isEmpty ? "（空）" : email)」邮箱格式不对，已跳过")
        continue
      }
      let platform = HQMailPlatform(rawValue: HQNC.str(jo["platform"])) ?? .other
      let preset = hqMailPreset(platform)
      func port(_ key: String, _ fallback: Int) -> Int {
        let v = HQNC.int(jo[key] ?? fallback)
        return (1...65535).contains(v) ? v : fallback
      }
      var acc = HQMailAccount(email: email, platform: platform,
        imapHost: HQNC.str(jo["imapHost"]).isEmpty ? preset.imapHost : HQNC.str(jo["imapHost"]),
        imapPort: port("imapPort", preset.imapPort),
        smtpHost: HQNC.str(jo["smtpHost"]).isEmpty ? preset.smtpHost : HQNC.str(jo["smtpHost"]),
        smtpPort: port("smtpPort", preset.smtpPort),
        smtpStartTls: jo["smtpStartTls"] == nil ? preset.smtpStartTls : HQNC.bool(jo["smtpStartTls"]))
      let password = HQNC.str(jo["password"])
      let resendKey = HQNC.str(jo["resendApiKey"])
      // 主机/密码/Key 拒 CRLF 与非法主机名，防伪造备份注入
      if HQMailSender.hasCRLFOrControl(password) || HQMailSender.hasCRLFOrControl(resendKey)
          || (!acc.imapHost.isEmpty && !HQMailSender.isValidHost(acc.imapHost))
          || (!acc.smtpHost.isEmpty && !HQMailSender.isValidHost(acc.smtpHost)) {
        result.skipped += 1
        result.skippedReasons.append("账号 \(email) 服务器/密码含非法字符，已跳过")
        continue
      }
      if password.isEmpty && resendKey.isEmpty {
        result.skipped += 1
        result.skippedReasons.append("账号 \(email) 备份里密码和 Resend Key 都为空，已跳过（本机原有凭据不受影响）")
        continue
      }
      // 手改服务器不被预设覆盖：备份里写了什么服务器就保留什么；
      // 与官方预设不一致的，导入前在确认清单里逐条列明、主人确认才导入
      // （serverChanges 负责列明，防伪造备份把密码引到攻击者服务器）。
      if platform != .other,
         acc.imapHost != preset.imapHost || acc.smtpHost != preset.smtpHost ||
         acc.imapPort != preset.imapPort || acc.smtpPort != preset.smtpPort ||
         acc.smtpStartTls != preset.smtpStartTls {
        result.hostReset += 1  // 计数=非预设服务器账号数（确认清单列明）
      }
      if byEmail[email] == nil { order.append(email) }
      var imp = Imported(account: acc, password: password, resendKey: resendKey)
      // 同一邮箱在备份里重复出现时，后一条缺失/为空的密码或 Key 不抹掉前一条的非空值
      if let prev = byEmail[email] {
        if imp.password.isEmpty { imp.password = prev.password }
        if imp.resendKey.isEmpty { imp.resendKey = prev.resendKey }
      }
      byEmail[email] = imp
    }
    result.imported = order.compactMap { byEmail[$0] }
    if let totpArr = root["totp"] as? [[String: Any]] {
      for jo in totpArr {
        let label = HQNC.str(jo["label"]).trimmingCharacters(in: .whitespaces)
        let secret = HQNC.str(jo["secret"])
        if !label.isEmpty && HQMailTotp.isValidSecret(secret) {
          let digits = HQNC.int(jo["digits"] ?? 6)
          let period = HQNC.int(jo["period"] ?? 30)
          let algoRaw = HQNC.str(jo["algorithm"]).uppercased()
            .replacingOccurrences(of: "-", with: "")
          result.totpImported.append(HQMailTotpEntry(
            label: label, secret: HQMailTotp.normalizeSecret(secret),
            digits: (6...8).contains(digits) ? digits : 6,
            period: (10...120).contains(period) ? period : 30,
            algorithm: algoRaw == "SHA256" ? "SHA-256"
              : algoRaw == "SHA512" ? "SHA-512" : "SHA-1",
            issuer: HQNC.str(jo["issuer"]), account: HQNC.str(jo["account"])))
        } else {
          result.skipped += 1
          result.skippedReasons.append("验证器「\(label.isEmpty ? "（无名）" : label)」密钥为空或无效，已跳过")
        }
      }
    }
    return result
  }

  // 导入会改动的服务器地址清单（照安卓 YX-04，改动先给主人确认）
  static func serverChanges(existing: [HQMailAccount], imported: [Imported]) -> [String] {
    var lines: [String] = []
    for item in imported {
      let acc = item.account
      guard let old = existing.first(where: { $0.email == acc.email }) else {
        let preset = hqMailPreset(acc.platform)
        if acc.platform == .other || acc.imapHost != preset.imapHost
            || acc.smtpHost != preset.smtpHost || acc.imapPort != preset.imapPort
            || acc.smtpPort != preset.smtpPort || acc.smtpStartTls != preset.smtpStartTls {
          lines.append("\(acc.email)（新增账号，非官方预设服务器）：收信 \(acc.imapHost):\(acc.imapPort)，发信 \(acc.smtpHost):\(acc.smtpPort)，请确认是你的服务器")
        }
        continue
      }
      // 本机手改过服务器的账号：导入只更新凭据，服务器保留本机手改值不覆盖
      let oldPreset = hqMailPreset(old.platform)
      let handEdited = old.platform == .other || old.imapHost != oldPreset.imapHost
        || old.smtpHost != oldPreset.smtpHost || old.imapPort != oldPreset.imapPort
        || old.smtpPort != oldPreset.smtpPort || old.smtpStartTls != oldPreset.smtpStartTls
      if handEdited {
        if old.imapHost != acc.imapHost || old.smtpHost != acc.smtpHost
            || old.imapPort != acc.imapPort || old.smtpPort != acc.smtpPort {
          lines.append("\(acc.email) 本机手改服务器将保留（收信 \(old.imapHost):\(old.imapPort)，发信 \(old.smtpHost):\(old.smtpPort)），导入不覆盖服务器、只更新凭据")
        }
        continue
      }
      if old.platform != acc.platform {
        lines.append("\(acc.email) 平台：\(old.platform.label) → \(acc.platform.label)")
      }
      if old.imapHost != acc.imapHost || old.imapPort != acc.imapPort {
        lines.append("\(acc.email) 收信服务器：\(old.imapHost):\(old.imapPort) → \(acc.imapHost):\(acc.imapPort)")
      }
      if old.smtpHost != acc.smtpHost || old.smtpPort != acc.smtpPort {
        lines.append("\(acc.email) 发信服务器：\(old.smtpHost):\(old.smtpPort) → \(acc.smtpHost):\(acc.smtpPort)")
      }
      if old.smtpStartTls != acc.smtpStartTls {
        lines.append("\(acc.email) 发信加密（STARTTLS）：\(old.smtpStartTls ? "开" : "关") → \(acc.smtpStartTls ? "开" : "关")")
      }
    }
    return lines
  }
}

// MARK: - 草稿（本机文件 + 文件保护，发送成功即清）

struct HQMailDraft: Codable {
  var fromEmail = ""; var toAddr = ""; var ccAddr = ""
  var subject = ""; var bodyText = ""
}
enum HQMailDraftStore {
  private static func url() -> URL {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory,
                                       in: .userDomainMask)[0]
      .appendingPathComponent("hq-mail", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("compose-draft.json")
  }
  static func load() -> HQMailDraft? {
    guard let d = try? Data(contentsOf: url()) else { return nil }
    return try? JSONDecoder().decode(HQMailDraft.self, from: d)
  }
  static func save(_ draft: HQMailDraft) {
    if draft.toAddr.isEmpty && draft.ccAddr.isEmpty
        && draft.subject.isEmpty && draft.bodyText.isEmpty {
      clear(); return
    }
    if let d = try? JSONEncoder().encode(draft) {
      try? d.write(to: url(), options: [.atomic, .completeFileProtection])
    }
  }
  static func clear() { try? FileManager.default.removeItem(at: url()) }
}

// fileExporter 文档（附件/备份选位置保存，不落临时明文文件、不走复制内容通道）
struct HQMailExportDocument: FileDocument {
  static var readableContentTypes: [UTType] { [.data] }
  static var writableContentTypes: [UTType] { [.data, .json] }
  var data: Data
  init(data: Data = Data()) { self.data = data }
  init(configuration: ReadConfiguration) throws {
    data = configuration.file.regularFileContents ?? Data()
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

// MARK: - 邮箱大师页面（四页签胶囊，浅蓝灰白卡蓝钮）

struct HQMailNativePage: View {
  @Environment(\.scenePhase) private var scenePhase
  // 未设 PIN / 未开启应用锁：直接进，不强制生物识别门；
  // 已开启：冷启动必锁，离开/切后台超时后重锁，超时内重进不重锁
  @State private var unlocked = !HQMailPin.entryNeedsLock()
  @State private var tab = 0 // 0邮箱 1查码 2验证器 3账号
  @StateObject private var codeState = HQMailCodeState()

  @State private var accounts: [HQMailAccount] = []
  @State private var messages: [HQMailMessage] = []
  @State private var statusText = ""
  @State private var loading = false
  @State private var refreshGen = 0
  @State private var platformFilter: HQMailPlatform? = nil
  @State private var category: HQMailCategory = .all
  @State private var query = ""
  @State private var detail: HQMailMessage? = nil
  @State private var showCompose = false
  @State private var copiedCodeId = ""
  @State private var pendingRefresh = false  // 刷新中又收到 onChanged：排队补刷，不吞
  @State private var selectedFolder = "INBOX"
  @State private var availableFolders: [String] = ["INBOX"]
  @State private var showFolderSheet = false
  @State private var loadedCounts: [String: Int] = [:]  // 每账号已加载封数（分页）
  @State private var folderTotals: [String: Int] = [:]
  @State private var loadingEarlier = false
  private let pageSize = 30

  var body: some View {
    Group {
      if !unlocked {
        HQMailLockView(onUnlock: {
          HQMailPin.markUnlocked()
          unlocked = true
        })
      } else {
        VStack(spacing: 0) {
          topBar
          tabCapsules
          // 四页保活：切页签不销毁，查码轮询/输入/结果、验证器、账号状态都不丢
          ZStack {
            inboxView
              .opacity(tab == 0 ? 1 : 0)
              .allowsHitTesting(tab == 0)
            HQMailCodeView(state: codeState)
              .opacity(tab == 1 ? 1 : 0)
              .allowsHitTesting(tab == 1)
            HQMailTotpView(isVisible: tab == 2)
              .opacity(tab == 2 ? 1 : 0)
              .allowsHitTesting(tab == 2)
            HQMailAccountsView(accounts: $accounts, isVisible: tab == 3,
                               onChanged: { refreshAll() })
              .opacity(tab == 3 ? 1 : 0)
              .allowsHitTesting(tab == 3)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
        .hqMailPrivacyCover()
        .onAppear {
          HQMailPin.sessionLeftAt = nil
          if accounts.isEmpty { accounts = HQMailStore.loadAccounts() }
          if messages.isEmpty && !accounts.isEmpty && !loading { refreshAll() }
          if accounts.isEmpty { statusText = "还没有账号，先去“账号”页添加一个。" }
        }
        // 呈现锚点：同视图挂多个 sheet/alert/fileImporter 时 SwiftUI 只可靠
        // 呈现一个、其余静默哑火（见 ZCViews DMExport 注释）；每个呈现挂
        // 独立 0 尺寸锚点，互不抢名额。邮箱模块各页同法。
        .background {
          ZStack {
            Color.clear.frame(width: 0, height: 0)
              .sheet(isPresented: $showCompose) {
                HQMailComposeView(accounts: accounts)
              }
            Color.clear.frame(width: 0, height: 0)
              .sheet(isPresented: $showFolderSheet) { folderSheet }
            Color.clear.frame(width: 0, height: 0)
              .sheet(item: $detail) { m in
                // 详情跟随列表更新（正文补齐/刷新后不看旧快照）
                HQMailDetailView(
                  message: messages.first { $0.id == m.id } ?? m,
                  account: accounts.first { $0.email == m.accountEmail },
                  accounts: accounts)
              }
          }
        }
      }
    }
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
    .onDisappear {
      // 离开模块记时刻：超时口径与切后台一致，超时内回来不重锁
      if unlocked { HQMailPin.markLeft() }
    }
    .onChange(of: scenePhase) { phase in
      if phase == .background {
        if unlocked { HQMailPin.markLeft() }
      } else if phase == .active {
        if unlocked && HQMailPin.entryNeedsLock() {
          // 上锁先关详情/写邮件 sheet，锁屏不被 sheet 盖住、明文不留在 sheet 里
          detail = nil; showCompose = false
          unlocked = false
          HQMailPin.sessionUnlocked = false
          HQMailPin.sessionLeftAt = nil
        } else if unlocked {
          HQMailPin.sessionLeftAt = nil
        }
      }
    }
  }

  // 顶栏：标题 + 版本副题 + 刷新（邮箱页）
  private var topBar: some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 1) {
        Text("邮箱大师")
          .font(.system(size: 20 * HQ_FS(), weight: .bold))
          .foregroundColor(HQMailSkin.ink)
        Text("\(HQ_MAIL_ALIGN_VERSION) · 不限账号 · 凭据加密存本机")
          .font(.system(size: 11 * HQ_FS()))
          .foregroundColor(HQMailSkin.sub)
      }
      Spacer()
      if tab == 0 {
        Button {
          if loading { cancelRefresh() } else { refreshAll() }
        } label: {
          HStack(spacing: 5) {
            if loading {
              ProgressView().tint(.white).scaleEffect(0.8)
              Text("停止").font(.system(size: 13 * HQ_FS(), weight: .bold))
            } else {
              Image(systemName: "arrow.clockwise")
                .font(.system(size: 13 * HQ_FS(), weight: .bold))
              Text("刷新").font(.system(size: 13 * HQ_FS(), weight: .bold))
            }
          }
          .foregroundColor(.white)
          .padding(.horizontal, 14).padding(.vertical, 9)
          .background(HQMailSkin.blue).cornerRadius(999)
        }
      }
    }
    .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 4)
  }

  // 四页签胶囊：邮箱 / 查码 / 验证器 / 账号
  private var tabCapsules: some View {
    HStack(spacing: 8) {
      ForEach(0..<4, id: \.self) { index in
        let titles = ["邮箱", "查码", "验证器", "账号"]
        Button(titles[index]) { tab = index }
          .font(.system(size: 15 * HQ_FS(),
                        weight: tab == index ? .bold : .regular))
          .foregroundColor(tab == index ? .white : HQMailSkin.ink)
          .frame(maxWidth: .infinity).padding(.vertical, 10)
          .background(tab == index ? HQMailSkin.blue : HQMailSkin.card)
          .cornerRadius(999)
          .overlay(RoundedRectangle(cornerRadius: 999)
            .stroke(tab == index ? HQMailSkin.blue : HQMailSkin.line, lineWidth: 1))
      }
    }
    .padding(.horizontal, 16).padding(.vertical, 8)
  }

  // MARK: 收件箱

  private func actualPlatform(_ m: HQMailMessage) -> HQMailPlatform {
    accounts.first { $0.email == m.accountEmail }?.platform
      ?? hqMailDetectPlatform(m.accountEmail)
  }
  private var filtered: [HQMailMessage] {
    HQMailSearch.filter(messages, platform: platformFilter, category: category,
                        query: query, platformOf: actualPlatform)
  }
  private var hasFilter: Bool {
    platformFilter != nil || category != .all ||
      !query.trimmingCharacters(in: .whitespaces).isEmpty
  }

  private var inboxView: some View {
    VStack(spacing: 8) {
      TextField("搜索已收邮件（发件人/主题/正文，空格分词）", text: $query)
        .autocapitalization(.none).disableAutocorrection(true)
        .hqMailInput()
        .padding(.horizontal, 16)
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          let pCounts = HQMailSearch.platformCounts(messages, platformOf: actualPlatform)
          chip("全部 \(messages.count)", selected: platformFilter == nil) { platformFilter = nil }
          ForEach(HQMailPlatform.allCases, id: \.self) { p in
            chip("\(p.label) \(pCounts[p] ?? 0)", selected: platformFilter == p) { platformFilter = p }
          }
        }.padding(.horizontal, 16)
      }
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          let counts = HQMailSearch.categoryCounts(messages, platform: platformFilter, query: query, platformOf: actualPlatform)
          ForEach(HQMailCategory.allCases, id: \.self) { cat in
            chip("\(cat.rawValue) \(counts[cat] ?? 0)", selected: category == cat) { category = cat }
          }
        }.padding(.horizontal, 16)
      }
      if !statusText.isEmpty {
        Text(statusText)
          .font(.system(size: 12 * HQ_FS()))
          .foregroundColor(HQMailSkin.sub)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 16)
          .textSelection(.enabled)
      }
      HStack(spacing: 8) {
        Button {
          showFolderSheet = true
          loadFolderList()
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "folder").font(.system(size: 12 * HQ_FS(), weight: .bold))
            Text("文件夹：\(selectedFolder)").font(.system(size: 13 * HQ_FS(), weight: .semibold))
            Image(systemName: "chevron.down").font(.system(size: 10 * HQ_FS(), weight: .bold))
          }
          .foregroundColor(HQMailSkin.blue)
          .padding(.horizontal, 12).padding(.vertical, 7)
          .background(HQMailSkin.blueSoft).cornerRadius(999)
        }.buttonStyle(.plain)
        Spacer()
        Text("已加载 \(messages.count) 封")
          .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.sub)
      }.padding(.horizontal, 16)
      ScrollView {
        LazyVStack(spacing: 8) {
          if filtered.isEmpty && !loading {
            emptyState
          }
          ForEach(filtered) { m in
            messageRow(m)
          }
          if !messages.isEmpty && hasEarlier {
            HQMailSecondaryButton(
              title: loadingEarlier ? "加载中…" : "加载更早邮件（每账号再 30 封）",
              disabled: loadingEarlier || loading) { loadEarlier() }
          }
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
      }
      .refreshable { await refreshAndWait() }
      // 底部写邮件大按钮
      HQMailPrimaryButton(title: "✉️ 写邮件", disabled: accounts.isEmpty) {
        showCompose = true
      }
      .padding(.horizontal, 16).padding(.bottom, 12)
    }
  }

  private var hasEarlier: Bool {
    accounts.filter { !$0.isViGs }.contains {
      (loadedCounts[$0.email] ?? 0) < (folderTotals[$0.email] ?? 0)
    }
  }
  private var folderSheet: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("选择文件夹").font(.system(size: 18 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.ink)
      Text("列表来自第一个可收信账号；切换后各账号按同名文件夹收信，没有该文件夹的账号会报失败。")
        .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.sub)
      ScrollView {
        VStack(spacing: 8) {
          ForEach(availableFolders, id: \.self) { folder in
            Button {
              selectedFolder = folder
              showFolderSheet = false
              refreshAll()
            } label: {
              HStack {
                Text(folder).foregroundColor(HQMailSkin.ink)
                  .font(.system(size: 15 * HQ_FS(),
                                weight: folder == selectedFolder ? .bold : .regular))
                Spacer()
                if folder == selectedFolder {
                  Image(systemName: "checkmark").foregroundColor(HQMailSkin.blue)
                }
              }.hqMailCard()
            }.buttonStyle(.plain)
          }
        }
      }
      HQMailSecondaryButton(title: "关闭") { showFolderSheet = false }
    }
    .padding(20)
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
  }
  private func loadFolderList() {
    guard let acc = accounts.first(where: { !$0.isViGs }) else { return }
    Task.detached(priority: .userInitiated) {
      let client = HQImapClient(account: acc)
      var folders = ["INBOX"]
      do {
        try client.connectAndLogin()
        folders = try client.listFolders()
        client.logout()
      } catch { client.logout() }
      await MainActor.run { availableFolders = folders }
    }
  }
  private func loadEarlier() {
    guard !loading, !loadingEarlier else { return }
    loadingEarlier = true
    let gen = refreshGen
    let folder = selectedFolder
    let targets = accounts.filter { !$0.isViGs }
    Task { @MainActor in
      var errors: [String] = []
      await withTaskGroup(of: (String, String?, Int, Int).self) { group in
        for acc in targets {
          let skip = loadedCounts[acc.email] ?? 0
          group.addTask {
            let r = await self.fetchAccount(acc, gen: gen, folder: folder, skipNewest: skip)
            return (acc.email, r.error, r.loaded, r.total)
          }
        }
        for await (email, err, loaded, total) in group {
          if let err { errors.append(err) }
          if loaded > 0 { loadedCounts[email] = (loadedCounts[email] ?? 0) + loaded }
          if total > 0 { folderTotals[email] = total }
        }
      }
      loadingEarlier = false
      if gen == refreshGen {
        statusText = errors.isEmpty
          ? "已加载共 \(messages.count) 封（\(folder)）"
          : "加载更早部分失败：\(errors.joined(separator: "；"))"
      }
    }
  }

  @ViewBuilder
  private var emptyState: some View {
    VStack(spacing: 10) {
      if accounts.isEmpty {
        Text("还没有账号，先去“账号”页添加一个。")
          .foregroundColor(HQMailSkin.sub)
          .font(.system(size: 14 * HQ_FS()))
        Button("去添加账号") { tab = 3 }
          .font(.system(size: 14 * HQ_FS(), weight: .bold))
          .foregroundColor(HQMailSkin.blue)
      } else if messages.isEmpty {
        Text("还没有收到邮件，点右上角刷新收信。")
          .foregroundColor(HQMailSkin.sub)
          .font(.system(size: 14 * HQ_FS()))
      } else if hasFilter {
        Text("没有符合当前筛选的邮件。")
          .foregroundColor(HQMailSkin.sub)
          .font(.system(size: 14 * HQ_FS()))
        Button("清除筛选") {
          platformFilter = nil; category = .all; query = ""
        }
        .font(.system(size: 14 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.blue)
      } else {
        Text("没有邮件。")
          .foregroundColor(HQMailSkin.sub)
          .font(.system(size: 14 * HQ_FS()))
      }
      Text("搜索范围：当前文件夹已加载的邮件（点「加载更早」可往前翻）。")
        .font(.system(size: 11 * HQ_FS()))
        .foregroundColor(HQMailSkin.sub.opacity(0.8))
    }
    .frame(maxWidth: .infinity)
    .padding(.top, 36)
  }

  private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
    Button(title, action: action)
      .font(.system(size: 13 * HQ_FS(), weight: selected ? .bold : .regular))
      .foregroundColor(selected ? .white : HQMailSkin.ink)
      .padding(.horizontal, 13).padding(.vertical, 7)
      .background(selected ? HQMailSkin.blue : HQMailSkin.card).cornerRadius(999)
      .overlay(RoundedRectangle(cornerRadius: 999)
        .stroke(selected ? HQMailSkin.blue : HQMailSkin.line, lineWidth: 1))
  }

  private func messageRow(_ m: HQMailMessage) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Button { detail = m } label: {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 8) {
            Text(m.from.isEmpty ? "(未知发件人)" : m.from)
              .font(.system(size: 14 * HQ_FS(), weight: .semibold))
              .foregroundColor(HQMailSkin.ink).lineLimit(1)
            Spacer()
            Text(Self.dateText(m.date))
              .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.sub)
          }
          Text(m.subject)
            .font(.system(size: 14 * HQ_FS())).foregroundColor(HQMailSkin.ink).lineLimit(1)
          if !m.snippet.isEmpty {
            Text(m.snippet)
              .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.sub)
              .lineLimit(2)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          HStack(spacing: 8) {
            HQMailPlatformBadge(platform: actualPlatform(m))
            Text(m.accountEmail)
              .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.blue)
              .lineLimit(1)
            if !m.attachments.isEmpty {
              Text("📎 \(m.attachments.count) 个附件")
                .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.sub)
            }
            Text(HQMailSearch.classify(m).rawValue)
              .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.sub)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .buttonStyle(.plain)
      // 验证码一键复制（列表内，不用点开）
      if let code = HQMailCodeExtract.extract(from: m) {
        Button {
          HQMailClipboard.copyCode(code)
          copiedCodeId = m.id
        } label: {
          HStack(spacing: 6) {
            Image(systemName: copiedCodeId == m.id ? "checkmark" : "doc.on.doc")
              .font(.system(size: 12 * HQ_FS(), weight: .bold))
            Text(copiedCodeId == m.id ? "验证码已复制" : "复制验证码 \(code)")
              .font(.system(size: 13 * HQ_FS(), weight: .bold))
          }
          .foregroundColor(HQMailSkin.blue)
          .padding(.horizontal, 12).padding(.vertical, 7)
          .background(HQMailSkin.blueSoft).cornerRadius(999)
        }
        .buttonStyle(.plain)
      }
    }
    .hqMailCard()
  }

  static func dateText(_ date: Date) -> String {
    let df = DateFormatter()
    if Calendar.current.isDateInToday(date) {
      df.dateFormat = "HH:mm"
    } else if Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) {
      df.dateFormat = "MM-dd HH:mm"
    } else {
      df.dateFormat = "yyyy-MM-dd HH:mm"
    }
    return df.string(from: date)
  }

  // MARK: 刷新（多账号并行、先信封后正文、可取消、下拉刷新）

  private func cancelRefresh() {
    refreshGen += 1
    pendingRefresh = false
    loading = false
    messages = messages.map { m in
      guard m.snippet == "正在读取正文…" else { return m }
      return HQMailMessage(from: m.from, subject: m.subject, date: m.date,
        snippet: m.attachments.isEmpty ? "" :
          "附件：" + m.attachments.map { $0.name }.joined(separator: "、"),
        body: m.body, accountEmail: m.accountEmail, uid: m.uid,
        attachments: m.attachments, error: m.error, folder: m.folder)
    }
    statusText = "已停止刷新（已收到的邮件保留）"
  }

  private func refreshAll() {
    Task { await refreshAndWait() }
  }

  @MainActor
  private func refreshAndWait() async {
    if loading { pendingRefresh = true; return }  // 不吞 onChanged，刷完补一轮
    accounts = HQMailStore.loadAccounts()
    if accounts.isEmpty {
      statusText = "还没有账号，先去“账号”页添加一个。"
      return
    }
    loading = true
    refreshGen += 1
    let gen = refreshGen
    let folder = selectedFolder
    statusText = "正在收信…（\(folder) 每账号最新 \(pageSize) 封）"
    let snapshot = accounts
    let receivable = snapshot.filter { !$0.isViGs }
    let skippedViGs = snapshot.filter { $0.isViGs }.map { $0.email }
    // 先清掉已删账号的旧邮件，其余保留到新信封到达再逐账号替换，避免闪空
    let currentEmails = Set(snapshot.map { $0.email })
    messages = messages.filter { currentEmails.contains($0.accountEmail) }
    var errors: [String] = []
    loadedCounts = [:]; folderTotals = [:]
    await withTaskGroup(of: (String, String?, Int, Int).self) { group in
      for acc in receivable {
        group.addTask {
          let r = await self.fetchAccount(acc, gen: gen, folder: folder, skipNewest: 0)
          return (acc.email, r.error, r.loaded, r.total)
        }
      }
      for await (email, err, loaded, total) in group {
        if let err { errors.append(err) }
        loadedCounts[email] = loaded
        folderTotals[email] = total
      }
    }
    guard gen == refreshGen else { return }
    loading = false
    if pendingRefresh {
      pendingRefresh = false
      await refreshAndWait()
      return
    }
    let viGsNote = skippedViGs.isEmpty ? ""
      : "；\(skippedViGs.joined(separator: "、")) 收信走 Gmail 转发"
    let failed = messages.filter { !$0.error.isEmpty }.count
    let failNote = failed > 0 ? "；\(failed) 封读取失败（点开看原因）" : ""
    statusText = errors.isEmpty
      ? "已更新，共 \(messages.count) 封（\(folder) 每账号最新 \(pageSize) 封，可加载更早）\(viGsNote)\(failNote)"
      : "部分账号失败：\(errors.joined(separator: "；"))\(viGsNote)\(failNote)"
  }

  // 单账号：后台队列阻塞收信；信封先回主线程上屏，正文逐封补、逐封替换。
  // 取消靠代次校验：已发出的网络请求等它返回后丢弃，不再写屏。
  private func fetchAccount(_ acc: HQMailAccount, gen: Int, folder: String,
                            skipNewest: Int) async -> (error: String?, loaded: Int, total: Int) {
    await withCheckedContinuation {
      (cont: CheckedContinuation<(error: String?, loaded: Int, total: Int), Never>) in
      DispatchQueue.global(qos: .userInitiated).async {
        let client = HQImapClient(account: acc)
        do {
          // 已取消就别再连（阻塞 socket 本身取消不了，靠代次在各步前拦截+丢弃结果）
          if DispatchQueue.main.sync(execute: { gen != refreshGen }) {
            cont.resume(returning: (nil, 0, 0)); return
          }
          try client.connectAndLogin()
          let envelopes = try client.fetchEnvelopes(limit: self.pageSize, folder: folder,
                                                    skipNewest: skipNewest)
          let total = client.lastTotal
          DispatchQueue.main.async {
            guard gen == refreshGen else { return }
            var list = skipNewest == 0
              ? messages.filter { $0.accountEmail != acc.email || $0.folder != folder }
              : messages
            let known = Set(list.map { $0.id })
            list.append(contentsOf: envelopes.map { $0.message }.filter { !known.contains($0.id) })
            list.sort { $0.date > $1.date }
            messages = list
          }
          for item in envelopes {
            // 代次变了（已取消/新一轮刷新）就停补正文
            let cancelled = DispatchQueue.main.sync { gen != refreshGen }
            if cancelled { break }
            let full = client.fetchBody(item)
            DispatchQueue.main.async {
              guard gen == refreshGen else { return }
              var list = messages
              if let idx = list.firstIndex(where: { $0.id == full.id }) {
                list[idx] = full
                messages = list
              }
            }
          }
          client.logout()
          cont.resume(returning: (nil, envelopes.count, total))
        } catch {
          client.logout()
          var msg = String(error.localizedDescription.prefix(160))
          if acc.platform == .gmail &&
             (msg.contains("Invalid credentials") || msg.contains("AUTHENTICATIONFAILED")) {
            msg += "（Gmail 请用应用专用密码，不是登录密码；见账号页提示）"
          }
          cont.resume(returning: ("\(acc.email)：\(msg)", 0, 0))
        }
      }
    }
  }
}

// MARK: - 锁屏（只在已开启 PIN 锁时出现；PIN + 可选指纹/人脸，不可用不放行）

struct HQMailLockView: View {
  let onUnlock: () -> Void
  @State private var pin = ""
  @State private var msg = ""
  @State private var failCount = UserDefaults.standard.integer(forKey: "hq-mail-pin-fails")
  @State private var lockUntil = UserDefaults.standard.double(forKey: "hq-mail-pin-lock-until")
  @State private var now = Date()
  private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

  var body: some View {
    VStack(spacing: 16) {
      Text("🔒")
        .font(.system(size: 44 * HQ_FS()))
      Text("邮箱大师已锁定")
        .font(.system(size: 20 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.ink)
      Text("输入 PIN 解锁（4-8 位）")
        .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
      SecureField("PIN", text: $pin)
        .keyboardType(.numberPad)
        .multilineTextAlignment(.center)
        .hqMailInput()
        .frame(maxWidth: 220)
      Button("解锁") { tryPin() }
        .font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(.white)
        .padding(.horizontal, 36).padding(.vertical, 13)
        .background(HQMailSkin.blue).cornerRadius(14)
        .disabled(now.timeIntervalSince1970 < lockUntil)
      if HQMailPin.biometricEnabled {
        // PIN 锁定期生物识别一并禁用，防绕过失败锁定
        Button(now.timeIntervalSince1970 < lockUntil
               ? "指纹 / 人脸解锁（锁定中，\(Int(lockUntil - now.timeIntervalSince1970)) 秒后可用）"
               : "指纹 / 人脸解锁") {
          if Date().timeIntervalSince1970 < lockUntil {
            msg = "失败次数过多，请 \(Int(lockUntil - Date().timeIntervalSince1970)) 秒后再试"
            return
          }
          HQMailBiometric.authenticate(reason: "解锁邮箱大师") { ok, err in
            if ok {
              failCount = 0; lockUntil = 0
              UserDefaults.standard.set(0, forKey: "hq-mail-pin-fails")
              UserDefaults.standard.set(0.0, forKey: "hq-mail-pin-lock-until")
              onUnlock()
            } else { msg = err }
          }
        }
        .foregroundColor(now.timeIntervalSince1970 < lockUntil ? HQMailSkin.sub : HQMailSkin.blue)
        .font(.system(size: 15 * HQ_FS(), weight: .semibold))
        .disabled(now.timeIntervalSince1970 < lockUntil)
      }
      if !msg.isEmpty {
        Text(msg).font(.system(size: 13 * HQ_FS()))
          .foregroundColor(HQMailSkin.danger)
          .multilineTextAlignment(.center)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(24)
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
    .onReceive(timer) { now = $0 }
  }

  private func tryPin() {
    if Date().timeIntervalSince1970 < lockUntil {
      msg = "失败次数过多，请 \(Int(lockUntil - Date().timeIntervalSince1970)) 秒后再试"
      return
    }
    if HQMailPin.verify(pin) {
      failCount = 0; lockUntil = 0
      UserDefaults.standard.set(0, forKey: "hq-mail-pin-fails")
      UserDefaults.standard.set(0.0, forKey: "hq-mail-pin-lock-until")
      pin = ""; msg = ""
      onUnlock()
    } else {
      failCount += 1
      UserDefaults.standard.set(failCount, forKey: "hq-mail-pin-fails")
      pin = ""
      if failCount >= 5 {
        lockUntil = Date().timeIntervalSince1970 + 30
        UserDefaults.standard.set(lockUntil, forKey: "hq-mail-pin-lock-until")
        failCount = 0
        UserDefaults.standard.set(0, forKey: "hq-mail-pin-fails")
        msg = "PIN 连续错 5 次，锁定 30 秒"
      } else {
        msg = "PIN 不对（已错 \(failCount) 次，5 次锁 30 秒）"
      }
    }
  }
}


// MARK: - 邮件详情 + 附件保存

struct HQMailDetailView: View {
  let message: HQMailMessage
  let account: HQMailAccount?
  var accounts: [HQMailAccount] = []
  @Environment(\.dismiss) private var dismiss
  @State private var busySection = ""
  @State private var msg = ""
  @State private var composePrefill: HQMailComposePrefill? = nil
  @State private var exportDoc = HQMailExportDocument()
  @State private var exportName = "附件"
  @State private var showExporter = false

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("关闭") { dismiss() }.foregroundColor(HQMailSkin.blue)
        Spacer()
        Text("邮件详情").font(.system(size: 16 * HQ_FS(), weight: .bold))
          .foregroundColor(HQMailSkin.ink)
        Spacer()
        Color.clear.frame(width: 36, height: 1)
      }.padding(14)
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          Text(message.subject)
            .font(.system(size: 18 * HQ_FS(), weight: .bold)).foregroundColor(HQMailSkin.ink)
            .textSelection(.enabled)
          HStack(spacing: 8) {
            HQMailPlatformBadge(platform: account?.platform ?? hqMailDetectPlatform(message.accountEmail))
            Text(message.accountEmail)
              .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.blue)
          }
          Text("发件人：\(message.from)\n时间：\(Self.fullDate(message.date))")
            .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
            .textSelection(.enabled)
          if let code = HQMailCodeExtract.extract(from: message) {
            Button {
              HQMailClipboard.copyCode(code)
              msg = "验证码已复制"
            } label: {
              Text("复制验证码 \(code)")
                .font(.system(size: 14 * HQ_FS(), weight: .bold))
                .foregroundColor(.white)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(HQMailSkin.blue).cornerRadius(999)
            }
          }
          HStack(spacing: 10) {
            HQMailSecondaryButton(title: "↩ 回复") {
              composePrefill = Self.replyPrefill(message)
            }
            HQMailSecondaryButton(title: "↪ 转发") {
              composePrefill = Self.forwardPrefill(message)
            }
          }
          Divider().background(HQMailSkin.line)
          Text(message.body.isEmpty
               ? (message.snippet == "正在读取正文…"
                  ? "正文还在读取，返回列表稍等一下再点开。"
                  : "(无正文)")
               : message.body)
            .font(.system(size: 15 * HQ_FS())).foregroundColor(HQMailSkin.ink)
            .textSelection(.enabled)
          if !message.error.isEmpty {
            Text("⚠ 这封邮件正文读取失败：\(message.error)")
              .font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQMailSkin.danger)
          }
          if !message.attachments.isEmpty {
            Text(account == nil
                 ? "附件（\(message.attachments.count)）：原账号已删除，附件下不了"
                 : "附件（\(message.attachments.count)）：点一下下载保存")
              .font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(HQMailSkin.blue)
            ForEach(message.attachments) { att in
              Button {
                download(att)
              } label: {
                HStack {
                  Text("📎 \(att.name)（\(Self.formatSize(att.sizeBytes))）")
                    .font(.system(size: 14 * HQ_FS())).foregroundColor(HQMailSkin.ink)
                    .lineLimit(2)
                  Spacer()
                  if busySection == att.section { ProgressView().tint(HQMailSkin.blue) }
                }
                .hqMailCard()
              }
              .disabled(!busySection.isEmpty || account == nil)
            }
          }
          if !msg.isEmpty {
            Text(msg).font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
          }
        }
        .padding(16)
      }
    }
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
    .hqMailPrivacyCover()
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
          .sheet(item: $composePrefill) { prefill in
            HQMailComposeView(accounts: accounts.isEmpty
                                ? (account.map { [$0] } ?? []) : accounts,
                              prefill: prefill)
          }
        Color.clear.frame(width: 0, height: 0)
          .fileExporter(isPresented: $showExporter, document: exportDoc,
                        contentType: .data, defaultFilename: exportName) { result in
            switch result {
            case .success: msg = "附件已保存到所选位置"
            case .failure(let e):
              let ns = e as NSError
              msg = (ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError)
                ? "已取消保存附件" : "保存附件失败：\(e.localizedDescription)"
            }
          }
      }
    }
  }

  static func senderAddress(_ from: String) -> String {
    if let lt = from.firstIndex(of: "<"), let gt = from.lastIndex(of: ">"), lt < gt {
      return String(from[from.index(after: lt)..<gt])
        .trimmingCharacters(in: .whitespaces)
    }
    return from.trimmingCharacters(in: .whitespaces)
  }
  static func replyPrefill(_ m: HQMailMessage) -> HQMailComposePrefill {
    let subj = m.subject.lowercased().hasPrefix("re:")
      ? m.subject : "Re: " + m.subject
    let quoted = m.body.split(separator: "\n", omittingEmptySubsequences: false)
      .map { "> " + $0 }.joined(separator: "\n")
    return HQMailComposePrefill(
      fromEmail: m.accountEmail, toAddr: senderAddress(m.from), ccAddr: "",
      subject: subj,
      bodyText: "\n\n--- 原邮件 ---\n发件人：\(m.from)\n时间：\(fullDate(m.date))\n主题：\(m.subject)\n\n" + quoted)
  }
  static func forwardPrefill(_ m: HQMailMessage) -> HQMailComposePrefill {
    let subj = (m.subject.lowercased().hasPrefix("fwd:")
                || m.subject.lowercased().hasPrefix("fw:"))
      ? m.subject : "Fwd: " + m.subject
    return HQMailComposePrefill(
      fromEmail: m.accountEmail, toAddr: "", ccAddr: "",
      subject: subj,
      bodyText: "\n\n--- 转发邮件 ---\n发件人：\(m.from)\n收件账号：\(m.accountEmail)\n时间：\(fullDate(m.date))\n主题：\(m.subject)\n\n" + m.body)
  }

  static func fullDate(_ date: Date) -> String {
    let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm"
    return df.string(from: date)
  }
  static func formatSize(_ bytes: Int) -> String {
    if bytes < 0 { return "大小未知" }
    if bytes < 1024 { return "\(bytes) B" }
    if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
    return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
  }

  private func download(_ att: HQMailAttachment) {
    guard let account else { msg = "账号已删除，无法下载附件"; return }
    busySection = att.section; msg = "正在下载 \(att.name)…"
    let uid = message.uid
    let folder = message.folder
    Task.detached(priority: .userInitiated) {
      do {
        let client = HQImapClient(account: account)
        try client.connectAndLogin()
        _ = try client.examineMailbox(folder)
        let data = try client.downloadAttachment(uid: uid, section: att.section, encoding: nil,
                                                 expectedEncodedBytes: att.encodedSizeBytes)
        client.logout()
        // 文件名清洗防穿越：只取末段、去控制字符/前导点、限长，空名兜底
        var safeName = (att.name as NSString).lastPathComponent
          .components(separatedBy: CharacterSet.controlCharacters).joined()
          .replacingOccurrences(of: "/", with: "_")
          .replacingOccurrences(of: "\\", with: "_")
          .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if safeName.isEmpty || safeName == "." || safeName == ".." { safeName = "附件" }
        if safeName.count > 120 { safeName = String(safeName.prefix(120)) }
        // fileExporter 选位置保存：不落临时明文文件、不走复制内容通道
        await MainActor.run {
          busySection = ""
          msg = "已下载 \(att.name)（\(Self.formatSize(data.count))），选保存位置"
          exportDoc = HQMailExportDocument(data: data)
          exportName = safeName
          showExporter = true
        }
      } catch {
        await MainActor.run {
          busySection = ""; msg = "附件下载失败：" + error.localizedDescription
        }
      }
    }
  }
}

struct HQMailShareItem: Identifiable { let url: URL; var id: String { url.path } }

struct HQMailShareSheet: UIViewControllerRepresentable {
  let url: URL
  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: [url], applicationActivities: nil)
  }
  func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - 写邮件（选发件账号；vi.gs 走 Resend，其余 SMTP）

struct HQMailComposePrefill: Identifiable {
  let id = UUID()
  var fromEmail = ""; var toAddr = ""; var ccAddr = ""
  var subject = ""; var bodyText = ""
}

struct HQMailComposeView: View {
  let accounts: [HQMailAccount]
  var prefill: HQMailComposePrefill? = nil
  @Environment(\.dismiss) private var dismiss
  @State private var fromEmail = ""
  @State private var toAddr = ""
  @State private var ccAddr = ""
  @State private var subject = ""
  @State private var bodyText = ""
  @State private var msg = ""
  @State private var busy = false
  @State private var draftRestored = false
  @State private var outgoing: [HQMailOutgoingAttachment] = []
  @State private var showAttachPicker = false

  // 27 位姐妹邮箱（内嵌独有加分项，保留）
  private let team: [(String, String)] = [
    ("奕晗", "1@vi.gs"), ("昕儿", "2@vi.gs"), ("若杉", "3@vi.gs"),
    ("小梧", "5@vi.gs"), ("柳柳", "6@vi.gs"), ("琪琪", "7@vi.gs"),
    ("晴晴", "8@vi.gs"), ("玖棠", "9@vi.gs"), ("梓宁", "10@vi.gs"),
    ("昭萱", "11@vi.gs"), ("若华", "12@vi.gs"), ("若英", "13@vi.gs"),
    ("芷兰", "15@vi.gs"), ("栀暖", "16@vi.gs"), ("扶光", "17@vi.gs"),
    ("令仪", "18@vi.gs"), ("映棠", "19@vi.gs"), ("春晖", "20@vi.gs"),
    ("嘉卉", "21@vi.gs"), ("华年", "22@vi.gs"), ("沅芷", "23@vi.gs"),
    ("若昭", "25@vi.gs"), ("昭芷", "26@vi.gs"), ("汀兰", "27@vi.gs"),
    ("沐葵", "w@vi.gs"), ("桐曦", "m@vi.gs"), ("栖梧", "0@ij.gs"),
  ]

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("取消") { dismiss() }.foregroundColor(HQMailSkin.blue).disabled(busy)
        Spacer()
        Text("写邮件").font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(HQMailSkin.ink)
        Spacer()
        Button(busy ? "发送中…" : "发送") { send() }
          .font(.system(size: 15 * HQ_FS(), weight: .bold)).foregroundColor(HQMailSkin.blue)
          .disabled(busy)
      }.padding(14)
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text("发件账号").font(.system(size: 13 * HQ_FS(), weight: .semibold))
            .foregroundColor(HQMailSkin.sub)
          Picker("发件账号", selection: $fromEmail) {
            ForEach(accounts) { acc in
              Text("\(acc.email)（\(acc.platform.label)\(acc.isViGs ? "·Resend" : "·SMTP")）")
                .tag(acc.email)
            }
          }
          .pickerStyle(.menu)
          .hqMailCard()
          TextField("收件人，多个用逗号/分号分隔", text: $toAddr)
            .autocapitalization(.none).disableAutocorrection(true)
            .keyboardType(.emailAddress).hqMailInput()
          TextField("抄送（可选），多个用逗号/分号分隔", text: $ccAddr)
            .autocapitalization(.none).disableAutocorrection(true)
            .keyboardType(.emailAddress).hqMailInput()
          TextField("主题", text: $subject).hqMailInput()
          TextEditor(text: $bodyText)
            .frame(minHeight: 160).padding(6)
            .background(HQMailSkin.card).cornerRadius(12)
            .foregroundColor(HQMailSkin.ink).font(.system(size: 15 * HQ_FS()))
            .overlay(alignment: .topLeading) {
              if bodyText.isEmpty {
                Text("正文").foregroundColor(HQMailSkin.sub.opacity(0.7))
                  .font(.system(size: 15 * HQ_FS()))
                  .padding(.horizontal, 11).padding(.vertical, 14)
                  .allowsHitTesting(false)
              }
            }
          HStack(spacing: 10) {
            HQMailSecondaryButton(title: "📎 添加附件（总计≤15MB）") {
              showAttachPicker = true
            }
            if draftRestored {
              HQMailSecondaryButton(title: "丢弃草稿") {
                HQMailDraftStore.clear()
                toAddr = ""; ccAddr = ""; subject = ""; bodyText = ""
                draftRestored = false; msg = "草稿已丢弃"
              }
            }
          }
          ForEach(outgoing) { att in
            HStack(spacing: 8) {
              Text("📎 \(att.name)（\(HQMailDetailView.formatSize(att.data.count))）")
                .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.ink)
                .lineLimit(1)
              Spacer()
              Button("移除") { outgoing.removeAll { $0.id == att.id } }
                .font(.system(size: 13 * HQ_FS(), weight: .semibold))
                .foregroundColor(HQMailSkin.danger)
            }.hqMailCard()
          }
          if !msg.isEmpty {
            Text(msg).font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
              .textSelection(.enabled)
          }
          Text("👭 团队邮箱（点按加入收件人）")
            .font(.system(size: 15 * HQ_FS(), weight: .bold)).foregroundColor(HQMailSkin.ink)
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
            ForEach(team, id: \.1) { person in
              let added = recipientList().contains(person.1)
              Button { addRecipient(person.1) } label: {
                VStack(spacing: 2) {
                  Text((added ? "✓ " : "") + person.0)
                    .font(.system(size: 14 * HQ_FS(), weight: .semibold))
                    .foregroundColor(added ? HQMailSkin.blue : HQMailSkin.ink)
                  Text(person.1).font(.system(size: 11 * HQ_FS()))
                    .foregroundColor(HQMailSkin.sub)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(added ? HQMailSkin.blueSoft : HQMailSkin.card).cornerRadius(12)
                .overlay(RoundedRectangle(cornerRadius: 12)
                  .stroke(added ? HQMailSkin.blue : HQMailSkin.line, lineWidth: 1))
              }
            }
          }
        }
        .padding(16)
      }
      HQMailPrimaryButton(title: busy ? "发送中…" : "发送邮件", disabled: busy) {
        send()
      }
      .padding(.horizontal, 16).padding(.bottom, 12)
    }
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
    .hqMailPrivacyCover()
    .background {
      Color.clear.frame(width: 0, height: 0)
        .fileImporter(isPresented: $showAttachPicker,
                      allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
          handleAttachPick(result)
        }
    }
    .onAppear {
      if let prefill, subject.isEmpty, bodyText.isEmpty, toAddr.isEmpty {
        fromEmail = accounts.contains { $0.email == prefill.fromEmail }
          ? prefill.fromEmail : (accounts.first?.email ?? "")
        toAddr = prefill.toAddr; ccAddr = prefill.ccAddr
        subject = prefill.subject; bodyText = prefill.bodyText
      } else if fromEmail.isEmpty {
        fromEmail = accounts.first?.email ?? ""
        // 无预填时恢复本地草稿（文件保护存储）
        if toAddr.isEmpty, subject.isEmpty, bodyText.isEmpty,
           let draft = HQMailDraftStore.load() {
          if accounts.contains(where: { $0.email == draft.fromEmail }) {
            fromEmail = draft.fromEmail
          }
          toAddr = draft.toAddr; ccAddr = draft.ccAddr
          subject = draft.subject; bodyText = draft.bodyText
          draftRestored = true
          msg = "已恢复上次未发完的草稿"
        }
      }
    }
    .onChange(of: toAddr) { _ in saveDraft() }
    .onChange(of: ccAddr) { _ in saveDraft() }
    .onChange(of: subject) { _ in saveDraft() }
    .onChange(of: bodyText) { _ in saveDraft() }
    .onChange(of: fromEmail) { _ in saveDraft() }
  }

  private func saveDraft() {
    guard prefill == nil, !busy else { return }
    HQMailDraftStore.save(HQMailDraft(fromEmail: fromEmail, toAddr: toAddr,
                                      ccAddr: ccAddr, subject: subject,
                                      bodyText: bodyText))
  }
  private func handleAttachPick(_ result: Result<[URL], Error>) {
    switch result {
    case .failure(let e):
      let ns = e as NSError
      msg = (ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError)
        ? "已取消添加附件" : "选附件失败：\(e.localizedDescription)"
    case .success(let urls):
      var total = outgoing.reduce(0) { $0 + $1.data.count }
      for url in urls {
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           total + size > HQMailSender.maxOutgoingAttachmentBytes {
          msg = "附件总大小超过 15MB，\(url.lastPathComponent) 未添加"; continue
        }
        let scoped = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if scoped { url.stopAccessingSecurityScopedResource() }
        guard let data else {
          msg = "读不到附件 \(url.lastPathComponent)，请存到「文件」App 后重选"; continue
        }
        guard total + data.count <= HQMailSender.maxOutgoingAttachmentBytes else {
          msg = "附件总大小超过 15MB，\(url.lastPathComponent) 未添加"; continue
        }
        total += data.count
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
          ?? "application/octet-stream"
        outgoing.append(HQMailOutgoingAttachment(
          name: url.lastPathComponent, data: data, mimeType: mime))
      }
      if !outgoing.isEmpty {
        msg = "已添加 \(outgoing.count) 个附件（共 \(HQMailDetailView.formatSize(total))）"
      }
    }
  }

  private func recipientList(_ raw: String? = nil) -> [String] {
    (raw ?? toAddr).split(whereSeparator: { $0 == "," || $0 == "，" || $0 == ";" || $0 == "；" || $0 == " " })
      .map { String($0).trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
  }
  private func addRecipient(_ addr: String) {
    var list = recipientList()
    if !list.contains(addr) { list.append(addr) }
    toAddr = list.joined(separator: ",")
  }

  private func send() {
    guard !busy, let account = accounts.first(where: { $0.email == fromEmail }) else {
      msg = "先选发件账号"; return
    }
    let to = recipientList()
    let cc = recipientList(ccAddr)
    if to.isEmpty { msg = "发信失败：先填收件人（或点下方团队邮箱加入）"; return }
    let bad = (to + cc).filter { !HQMailSender.isValidAddress($0) }
    if !bad.isEmpty {
      msg = "发信失败：收件人/抄送地址不对（\(bad.joined(separator: "、"))），不能含空格/换行/尖括号"
      return
    }
    if !HQMailSender.isValidAddress(account.email) {
      msg = "发信失败：发件账号邮箱格式不对，请在账号页修正"
      return
    }
    if subject.trimmingCharacters(in: .whitespaces).isEmpty &&
       bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      msg = "发信失败：主题和正文不能都空"; return
    }
    busy = true; msg = "发送中…"
    let subj = subject; let body = bodyText; let atts = outgoing
    Task.detached(priority: .userInitiated) {
      do {
        try HQMailSender.send(account: account, to: to, cc: cc, subject: subj,
                              body: body, attachments: atts)
        await MainActor.run {
          // 成功关页清表单+草稿防重复发送（busy 保持到关页，不给二次点）
          HQMailDraftStore.clear()
          toAddr = ""; ccAddr = ""; subject = ""; bodyText = ""; outgoing = []; msg = ""
          dismiss()
        }
      } catch {
        await MainActor.run {
          busy = false
          msg = "发信失败：" + error.localizedDescription
        }
      }
    }
  }
}

// MARK: - 查码（状态在父页持有：切页签不丢、轮询不断；网络错误重试不终止）

final class HQMailCodeState: ObservableObject {
  // 接码域名（2027-01-01 主人要求 13 个域名，与 cha-code-worker DOMAINS 一致）
  static let domains = ["vi.gs", "shiyijun.com", "fangdazhao.vip", "fushui.wang",
    "kesong.vip", "ij.gs", "zaa.win", "xwg.win", "xsn.win", "xwm.win",
    "xuweiming.com", "xuweiming.vip", "xuweiming.cn"]
  /// 尚未接通查码的域名（菜单与选中态明示，不装能查）
  static let unconnectedDomains: Set<String> = ["ij.gs", "xuweiming.cn"]
  @Published var domain: String {
    didSet { UserDefaults.standard.set(domain, forKey: "hq-mail-code-domain") }
  }
  @Published var input = ""
  @Published var code = ""
  @Published var from = ""
  @Published var subject = ""
  @Published var expiresLeft = 0
  @Published var status = ""
  // 结果区分类（照原查码站：warning 黄框 / error 红框 / info 蓝框）
  @Published var statusKind = "warning"
  @Published var queriedEmail = ""
  @Published var querying = false
  @Published var copied = false
  // 顶部 toast（照原查码站：复制/校验提示，2.4 秒自消）
  @Published var toastText = ""
  @Published var toastWarn = false
  private var generation = 0
  private var queryTask: Task<Void, Never>? = nil
  private var countdownTask: Task<Void, Never>? = nil
  private var expiresAt: Date? = nil  // 墙钟到期时刻，倒计时按它算不靠逐秒递减
  private var toastTask: Task<Void, Never>? = nil

  func showToast(_ text: String, warn: Bool = false) {
    toastText = text; toastWarn = warn
    toastTask?.cancel()
    toastTask = Task { @MainActor in
      try? await Task.sleep(nanoseconds: 2_400_000_000)
      if !Task.isCancelled { toastText = "" }
    }
  }

  init() {
    let saved = UserDefaults.standard.string(forKey: "hq-mail-code-domain") ?? "vi.gs"
    domain = Self.domains.contains(saved) ? saved : "vi.gs"
  }

  var expired: Bool { !code.isEmpty && expiresLeft <= 0 }

  // 前缀校验：字母/数字开头，可含 . _ -，最长 64；粘整邮箱时域名须在接码域名内
  static func validate(_ raw: String, selectedDomain: String)
    -> (local: String, domain: String, error: String) {
    let text = raw.trimmingCharacters(in: .whitespaces).lowercased()
    if text.isEmpty { return ("", selectedDomain, "请先输入前缀，例如 test456") }
    var local = text
    var useDomain = domains.contains(selectedDomain) ? selectedDomain : "vi.gs"
    if text.contains("@") {
      let parts = text.split(separator: "@", omittingEmptySubsequences: false)
      guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
        return ("", useDomain, "邮箱格式不对，只填前缀或填完整的接码邮箱")
      }
      local = String(parts[0])
      let d = String(parts[1])
      guard domains.contains(d) else {
        return ("", useDomain, "@\(d) 不是接码域名，请选下面域名或只填前缀")
      }
      useDomain = d
    }
    let pattern = "^[a-z0-9][a-z0-9._-]{0,63}$"
    if local.range(of: pattern, options: .regularExpression) == nil {
      return ("", useDomain, "前缀只能用字母、数字和 . _ -，且以字母或数字开头")
    }
    if local.hasSuffix(".") || local.contains("..") {
      return ("", useDomain, "前缀不能以 . 结尾，也不能有连续的 ..")
    }
    return (local, useDomain, "")
  }

  func startQuery() {
    if querying { return }
    let checked = Self.validate(input, selectedDomain: domain)
    if !checked.error.isEmpty {
      // 照原站：校验不过只弹 toast，不冲掉结果区已有内容
      showToast(checked.error, warn: true); return
    }
    domain = checked.domain
    let displayEmail = checked.local + "@" + checked.domain
    queriedEmail = displayEmail
    querying = true; copied = false
    status = ""; statusKind = "warning"
    code = ""; from = ""; subject = ""; expiresLeft = 0; expiresAt = nil
    if Self.unconnectedDomains.contains(checked.domain) {
      showToast("@\(checked.domain) 尚未接通查码，可能查不到", warn: true)
    }
    generation += 1
    let gen = generation
    countdownTask?.cancel()
    queryTask = Task { @MainActor in
      var attempts = 0
      var found: (code: String, from: String, subject: String, expiresIn: Int)? = nil
      var lastError = ""
      var rateLimited = false
      let deadline = Date().addingTimeInterval(120)
      while attempts < 24 && gen == generation && !Task.isCancelled && Date() < deadline {
        attempts += 1
        status = lastError.isEmpty
          ? "正在查询 \(displayEmail) · 每 5 秒查一次 · 已查 \(attempts)/24 次 · 最多 2 分钟"
          : "网络不稳（\(lastError)），正在重试 · 每 5 秒查一次 · 已查 \(attempts)/24 次 · 最多 2 分钟"
        do {
          if let r = try await Self.queryOnce(email: displayEmail) { found = r; break }
          lastError = ""
        } catch {
          // 一次网络错误不终止整轮：记下原因，下一轮继续查；
          // 429 限流例外：照原站立刻停，不再连查火上浇油
          if Task.isCancelled || gen != generation { break }
          lastError = String(error.localizedDescription.prefix(80))
          if lastError.contains("返回 429") { rateLimited = true; break }
        }
        if attempts < 24 && gen == generation && !Task.isCancelled {
          let remain = deadline.timeIntervalSinceNow
          if remain <= 0 { break }
          try? await Task.sleep(nanoseconds: UInt64(min(5, remain) * 1_000_000_000))
        }
      }
      guard gen == generation, !Task.isCancelled else { return }
      querying = false
      if let found {
        code = found.code; from = found.from; subject = found.subject
        expiresAt = Date().addingTimeInterval(Double(found.expiresIn))
        expiresLeft = found.expiresIn
        status = ""
        startCountdown(gen: gen)
      } else if rateLimited {
        statusKind = "warning"
        status = "查询太频繁：这个邮箱查得太多次了，请等 10 分钟再试。"
      } else if !lastError.isEmpty {
        statusKind = "error"
        status = "2 分钟内没查到（网络多次失败：\(lastError)），请检查网络后重试。"
      } else {
        statusKind = "warning"
        status = "暂未收到登录验证码：邮件可能还没到，或者验证码已超过 10 分钟保存期。请确认对方已发送，在收到验证码邮件后立刻回来再查一次。"
      }
    }
  }

  func stop() {
    generation += 1
    queryTask?.cancel()
    queryTask = nil
    querying = false
    statusKind = "info"
    status = "已停止查询。"
  }

  private func startCountdown(gen: Int) {
    countdownTask?.cancel()
    countdownTask = Task { @MainActor in
      // 墙钟倒计时：切后台/卡顿回来按到期时刻重算，不逐秒递减漂移
      while gen == generation && !Task.isCancelled {
        let left = expiresAt.map { Int(ceil($0.timeIntervalSinceNow)) } ?? 0
        expiresLeft = max(0, left)
        if left <= 0 { copied = false; break }
        try? await Task.sleep(nanoseconds: 500_000_000)
      }
    }
  }

  // 同源接口：cha-code-worker /api/code?email=（安卓 CodeApi.kt 同址）
  static func queryOnce(email: String) async throws
    -> (code: String, from: String, subject: String, expiresIn: Int)? {
    var comps = URLComponents(string: "https://cha-code-worker.ijw90000.workers.dev/api/code")
    comps?.queryItems = [URLQueryItem(name: "email", value: email)]
    guard let url = comps?.url else { throw HQNCError(text: "查码地址无效") }
    var req = URLRequest(url: url)
    req.timeoutInterval = 15
    req.cachePolicy = .reloadIgnoringLocalCacheData
    let (data, resp) = try await URLSession.shared.data(for: req)
    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
    if status < 200 || status >= 300 {
      let raw = String(data: data, encoding: .utf8) ?? ""
      throw HQNCError(text: "查码服务返回 \(status)\(raw.isEmpty ? "" : "：\(String(raw.prefix(120)))")")
    }
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw HQNCError(text: "查码服务返回无法解析")
    }
    if !HQNC.bool(root["found"]) { return nil }
    let exp = HQNC.int(root["expiresIn"])
    return (HQNC.str(root["code"]), HQNC.str(root["from"]),
            HQNC.str(root["subject"]), exp > 0 ? exp : 600)
  }
}

// 查码页布局复刻原独立查码站（私有仓 products/chama/v1.4.1/site/index.html，
// 手机端单列）：eyebrow 胶囊 → logo → 渐变标题 → 副题 → 白卡（输入框 /
// 获取按钮 / hint / 结果区）→ 页脚。13 域名选择嵌在输入框右侧（原站只有
// @vi.gs 一域名、无选择器，此为内嵌保留项）；原站「下载安卓 App」入口不
// 复刻（单独查码下架、内嵌不跳外部）。功能仍走 cha-code-worker 同接口。
enum HQChamaSkin {
  static let ink = Color(red: 0.11, green: 0.125, blue: 0.20)          // #1c2033
  static let titleDeep = Color(red: 0.165, green: 0.13, blue: 0.40)    // #2a2166
  static let purple = Color(red: 0.427, green: 0.369, blue: 0.988)     // #6d5efc
  static let purpleMid = Color(red: 0.545, green: 0.361, blue: 0.965)  // #8b5cf6
  static let purpleEnd = Color(red: 0.659, green: 0.333, blue: 0.969)  // #a855f7
  static let sky = Color(red: 0.055, green: 0.647, blue: 0.914)        // #0ea5e9
  static let sub = Color(red: 0.404, green: 0.427, blue: 0.51)         // #676d82
  static let hint = Color(red: 0.541, green: 0.561, blue: 0.639)       // #8a8fa3
  static let inputBg = Color(red: 0.969, green: 0.969, blue: 0.988)    // #f7f7fc
  static let inputLine = Color(red: 0.902, green: 0.898, blue: 0.949)  // #e6e5f2
  static let eyebrowInk = Color(red: 0.357, green: 0.129, blue: 0.71)   // #5b21b6
  static let codeInk = Color(red: 0.298, green: 0.114, blue: 0.573)    // #4c1d95
  static let green = Color(red: 0.082, green: 0.502, blue: 0.239)      // #15803d
  static let panelLine = Color(red: 0.867, green: 0.843, blue: 0.984)  // #ddd7fb
  static let dashLine = Color(red: 0.871, green: 0.859, blue: 0.941)   // #dedbf0
  static let metaLabel = Color(red: 0.545, green: 0.561, blue: 0.651)  // #8b8fa6
  static let metaInk = Color(red: 0.227, green: 0.247, blue: 0.333)    // #3a3f55
  static let footer = Color(red: 0.576, green: 0.596, blue: 0.671)     // #9398ab
}

struct HQMailCodeView: View {
  @ObservedObject var state: HQMailCodeState
  @FocusState private var inputFocused: Bool

  var body: some View {
    ZStack(alignment: .top) {
      ScrollView {
        VStack(spacing: 0) {
          hero
          card
          Text("验证码在服务端读取，仅提取邮件主题与正文中的验证码 · 仅保存 10 分钟 · 原邮件会转发到主邮箱，不会丢失")
            .font(.system(size: 12 * HQ_FS()))
            .foregroundColor(HQChamaSkin.footer)
            .multilineTextAlignment(.center)
            .padding(.top, 18)
          Text("注意：知道这个前缀的人都能查到它的验证码，只适合一次性 / 测试邮箱，不要用来收重要账号（银行、主邮箱）的验证码。")
            .font(.system(size: 12 * HQ_FS()))
            .foregroundColor(HQChamaSkin.footer)
            .multilineTextAlignment(.center)
            .padding(.top, 8)
        }
        .padding(.horizontal, 14).padding(.top, 28).padding(.bottom, 30)
        .frame(maxWidth: 680)
        .frame(maxWidth: .infinity)
      }
      if !state.toastText.isEmpty {
        HStack(spacing: 8) {
          Circle()
            .fill(state.toastWarn ? Color(red: 0.98, green: 0.675, blue: 0.078)
                                  : Color(red: 0.322, green: 0.769, blue: 0.102))
            .frame(width: 7, height: 7)
          Text(state.toastText)
            .font(.system(size: 14 * HQ_FS()))
            .foregroundColor(HQChamaSkin.ink)
        }
        .padding(.horizontal, 18).padding(.vertical, 9)
        .background(Color.white).cornerRadius(10)
        .shadow(color: Color.black.opacity(0.16), radius: 12, y: 4)
        .padding(.top, 10).padding(.horizontal, 20)
        .transition(.move(edge: .top).combined(with: .opacity))
      }
    }
    .animation(.easeOut(duration: 0.25), value: state.toastText)
    .background(
      LinearGradient(colors: [Color(red: 0.98, green: 0.976, blue: 1.0),
                              Color(red: 0.961, green: 0.965, blue: 0.988),
                              Color(red: 0.933, green: 0.949, blue: 1.0)],
                     startPoint: .top, endPoint: .bottom)
        .ignoresSafeArea()
    )
    // 切页签不停止：状态与轮询在父页的 HQMailCodeState 里保活
  }

  // hero：eyebrow 胶囊 / logo / 渐变标题 / 副题（居中）
  private var hero: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Circle()
          .fill(LinearGradient(colors: [HQChamaSkin.purple,
                                        Color(red: 0.22, green: 0.741, blue: 0.973)],
                               startPoint: .topLeading, endPoint: .bottomTrailing))
          .frame(width: 6, height: 6)
        Text("大明查码 · 验证码助手")
          .font(.system(size: 11.5 * HQ_FS(), weight: .semibold))
          .tracking(1)
          .foregroundColor(HQChamaSkin.eyebrowInk)
      }
      .padding(.horizontal, 14).padding(.vertical, 6)
      .background(Color.white.opacity(0.72)).cornerRadius(999)
      .overlay(RoundedRectangle(cornerRadius: 999)
        .stroke(HQChamaSkin.purpleMid.opacity(0.22), lineWidth: 1))
      if let logo = UIImage(named: "logo-chama") {
        Image(uiImage: logo).resizable().scaledToFill()
          .frame(width: 56, height: 56)
          .clipShape(RoundedRectangle(cornerRadius: 18))
          .shadow(color: HQChamaSkin.purple.opacity(0.34), radius: 16, y: 8)
          .padding(.top, 16).padding(.bottom, 16)
      }
      Text("大明查码")
        .font(.system(size: 27 * HQ_FS(), weight: .heavy))
        .foregroundStyle(LinearGradient(
          colors: [HQChamaSkin.titleDeep, HQChamaSkin.purple,
                   HQChamaSkin.purpleEnd, HQChamaSkin.sky],
          startPoint: .leading, endPoint: .trailing))
      Text("输入邮箱前缀并选域名，自动识别多语言邮件主题中的登录验证码")
        .font(.system(size: 13.5 * HQ_FS()))
        .foregroundColor(HQChamaSkin.sub)
        .multilineTextAlignment(.center)
        .padding(.top, 10)
    }
    .padding(.bottom, 24)
  }

  // 白卡：输入框（含 13 域名）→ 获取按钮 → hint → 结果区
  private var card: some View {
    VStack(alignment: .leading, spacing: 0) {
      emailInput
      fetchButton.padding(.top, 12)
      Text("支持完整邮箱或前缀（自动补全所选域名），可识别 30 多种语言验证码（含本地数字）")
        .font(.system(size: 12.5 * HQ_FS()))
        .foregroundColor(HQChamaSkin.hint)
        .padding(.top, 10).padding(.horizontal, 2)
      resultArea.padding(.top, 22)
    }
    .padding(18)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.white.opacity(0.84)).cornerRadius(22)
    .shadow(color: Color(red: 0.25, green: 0.18, blue: 0.55).opacity(0.18),
            radius: 24, y: 12)
  }

  private var emailInput: some View {
    HStack(spacing: 8) {
      Image(systemName: "envelope")
        .font(.system(size: 15 * HQ_FS()))
        .foregroundColor(HQChamaSkin.metaLabel)
      TextField("请输入邮箱前缀，例如 test123", text: $state.input)
        .font(.system(size: 15 * HQ_FS()))
        .foregroundColor(HQChamaSkin.ink)
        .autocapitalization(.none).disableAutocorrection(true)
        .keyboardType(.emailAddress)
        .submitLabel(.search)
        .focused($inputFocused)
        .onSubmit { state.startQuery() }
      if !state.input.isEmpty {
        Button {
          state.input = ""; inputFocused = true
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 16 * HQ_FS()))
            .foregroundColor(Color(red: 0.749, green: 0.761, blue: 0.831))
        }
        .accessibilityLabel("清除")
      }
      // 13 域名选择保留在输入框布局内（原站单域名无此件）
      Menu {
        ForEach(HQMailCodeState.domains, id: \.self) { d in
          Button { state.domain = d } label: {
            let suffix = HQMailCodeState.unconnectedDomains.contains(d) ? "（未接通）" : ""
            if d == state.domain { Label("@\(d)\(suffix)", systemImage: "checkmark") }
            else { Text("@\(d)\(suffix)") }
          }
        }
      } label: {
        HStack(spacing: 3) {
          Text("@\(state.domain)" + (HQMailCodeState.unconnectedDomains.contains(state.domain) ? " 未接通" : ""))
            .font(.system(size: 13.5 * HQ_FS(), weight: .semibold))
            .lineLimit(1)
          Image(systemName: "chevron.up.chevron.down")
            .font(.system(size: 10 * HQ_FS(), weight: .semibold))
        }
        .foregroundColor(HQChamaSkin.eyebrowInk)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(HQChamaSkin.purple.opacity(0.08)).cornerRadius(999)
        .fixedSize(horizontal: true, vertical: false)
      }
      .accessibilityLabel("选择接码域名，当前 \(state.domain)"
        + (HQMailCodeState.unconnectedDomains.contains(state.domain) ? "，尚未接通" : ""))
    }
    .padding(.horizontal, 14)
    .frame(height: 50)
    .background(inputFocused ? Color.white : HQChamaSkin.inputBg)
    .cornerRadius(13)
    .overlay(RoundedRectangle(cornerRadius: 13)
      .stroke(inputFocused ? Color(red: 0.545, green: 0.486, blue: 0.988)
                           : HQChamaSkin.inputLine,
              lineWidth: 1))
  }

  private var fetchButton: some View {
    Button {
      inputFocused = false
      state.startQuery()
    } label: {
      HStack(spacing: 8) {
        if state.querying {
          ProgressView().tint(.white).scaleEffect(0.85)
          Text("获取中")
        } else {
          Image(systemName: "checkmark.shield.fill")
            .font(.system(size: 15 * HQ_FS()))
          Text("获取验证码")
        }
      }
      .font(.system(size: 15 * HQ_FS(), weight: .semibold))
      .foregroundColor(.white)
      .frame(maxWidth: .infinity).frame(height: 50)
      .background(LinearGradient(
        colors: [HQChamaSkin.purple, HQChamaSkin.purpleMid, HQChamaSkin.purpleEnd],
        startPoint: .topLeading, endPoint: .bottomTrailing))
      .cornerRadius(13)
      .shadow(color: HQChamaSkin.purple.opacity(0.32), radius: 11, y: 5)
      .opacity(state.querying ? 0.75 : 1)
    }
    .disabled(state.querying)
  }

  // 结果区四态（照原站）：占位 / 连接中 / 验证码面板 / 彩色提示框
  @ViewBuilder
  private var resultArea: some View {
    if !state.code.isEmpty {
      codePanel
    } else if state.querying {
      VStack(spacing: 0) {
        ProgressView()
          .tint(HQChamaSkin.purple).scaleEffect(1.4)
          .padding(.bottom, 14)
        Text("正在连接邮箱…")
          .font(.system(size: 14 * HQ_FS(), weight: .medium))
          .foregroundColor(Color(red: 0.373, green: 0.392, blue: 0.471))
        Text(state.status.isEmpty ? "通常只需要几秒钟" : state.status)
          .font(.system(size: 12.5 * HQ_FS()))
          .foregroundColor(Color(red: 0.592, green: 0.612, blue: 0.69))
          .multilineTextAlignment(.center)
          .padding(.top, 4)
        // 内嵌轮询最长 2 分钟，保留停止入口（原站单次请求无此件）
        Button("停止查询") { state.stop() }
          .font(.system(size: 13 * HQ_FS(), weight: .semibold))
          .foregroundColor(HQChamaSkin.purple)
          .padding(.top, 12)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 34).padding(.horizontal, 20)
      .background(Color(red: 0.976, green: 0.976, blue: 1.0).opacity(0.7))
      .cornerRadius(16)
      .overlay(RoundedRectangle(cornerRadius: 16)
        .stroke(HQChamaSkin.dashLine,
                style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
    } else if !state.status.isEmpty {
      alertBox
    } else {
      VStack(spacing: 0) {
        Image(systemName: "envelope")
          .font(.system(size: 24 * HQ_FS()))
          .foregroundColor(Color(red: 0.69, green: 0.663, blue: 0.91))
          .padding(.bottom, 10)
        Text("输入邮箱，获取最新验证码")
          .font(.system(size: 14 * HQ_FS(), weight: .medium))
          .foregroundColor(Color(red: 0.373, green: 0.392, blue: 0.471))
        Text("验证码会显示在这里")
          .font(.system(size: 12.5 * HQ_FS()))
          .foregroundColor(Color(red: 0.592, green: 0.612, blue: 0.69))
          .padding(.top, 4)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 34).padding(.horizontal, 20)
      .background(Color(red: 0.976, green: 0.976, blue: 1.0).opacity(0.7))
      .cornerRadius(16)
      .overlay(RoundedRectangle(cornerRadius: 16)
        .stroke(HQChamaSkin.dashLine,
                style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
    }
  }

  private var codePanel: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        HStack(spacing: 6) {
          Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 14 * HQ_FS()))
          Text("已获取验证码")
            .font(.system(size: 12.5 * HQ_FS(), weight: .semibold))
        }
        .foregroundColor(HQChamaSkin.green)
        Spacer()
        Text(state.expired ? "已过期，请重新获取"
                           : "剩余 \(state.expiresLeft / 60):\(String(format: "%02d", state.expiresLeft % 60))")
          .font(.system(size: 11.5 * HQ_FS()))
          .foregroundColor(state.expired
            ? Color(red: 0.85, green: 0.22, blue: 0.22) : HQChamaSkin.purple)
          .padding(.horizontal, 9).padding(.vertical, 2)
          .background(Color.white.opacity(0.75)).cornerRadius(999)
          .overlay(RoundedRectangle(cornerRadius: 999)
            .stroke(Color(red: 0.867, green: 0.835, blue: 0.996), lineWidth: 1))
      }
      Text(state.code)
        .font(.system(size: 44 * HQ_FS(), weight: .heavy, design: .monospaced))
        .tracking(6)
        .foregroundColor(state.expired ? HQChamaSkin.metaLabel : HQChamaSkin.codeInk)
        .lineLimit(1).minimumScaleFactor(0.6)
        .textSelection(.disabled)
        .frame(maxWidth: .infinity)
        .padding(.top, 14).padding(.bottom, 16)
      Button {
        HQMailClipboard.copyCode(state.code)
        state.copied = true
        state.showToast("验证码已复制")
      } label: {
        HStack(spacing: 7) {
          Image(systemName: state.copied ? "checkmark" : "doc.on.doc")
            .font(.system(size: 12 * HQ_FS(), weight: .medium))
          Text(state.expired ? "验证码已过期"
                             : (state.copied ? "已复制" : "复制验证码"))
            .font(.system(size: 14 * HQ_FS(), weight: .medium))
        }
        .foregroundColor(HQChamaSkin.codeInk)
        .padding(.horizontal, 16).frame(height: 36)
        .background(Color.white.opacity(0.82)).cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10)
          .stroke(Color(red: 0.863, green: 0.839, blue: 0.984), lineWidth: 1))
      }
      .disabled(state.expired)
      // meta 上方虚线分隔（照原站 margin-top 18 / border-top dashed / padding-top 16）
      GeometryReader { geo in
        Path { path in
          path.move(to: CGPoint(x: 0, y: 0.5))
          path.addLine(to: CGPoint(x: geo.size.width, y: 0.5))
        }
        .stroke(Color(red: 0.847, green: 0.824, blue: 0.949),
                style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
      }
      .frame(height: 1)
      .padding(.top, 18).padding(.bottom, 16)
      // meta 网格：收件人 / 提示（照原站），发件与主题有则续排不丢信息
      VStack(spacing: 12) {
        HStack(alignment: .top, spacing: 18) {
          metaItem("收件人", state.queriedEmail.isEmpty
                   ? "\(state.input)@\(state.domain)" : state.queriedEmail)
          metaItem("提示", "验证码读后即删，请立刻复制使用")
        }
        if !state.from.isEmpty || !state.subject.isEmpty {
          HStack(alignment: .top, spacing: 18) {
            metaItem("发件人", state.from.isEmpty ? "—" : state.from)
            metaItem("主题", state.subject.isEmpty ? "—" : state.subject)
          }
        }
      }

    }
    .padding(16)
    .background(LinearGradient(
      colors: [Color(red: 0.965, green: 0.953, blue: 1.0),
               Color(red: 0.933, green: 0.957, blue: 1.0),
               Color(red: 0.961, green: 0.941, blue: 1.0)],
      startPoint: .topLeading, endPoint: .bottomTrailing))
    .cornerRadius(18)
    .overlay(RoundedRectangle(cornerRadius: 18)
      .stroke(HQChamaSkin.panelLine, lineWidth: 1))
  }

  private func metaItem(_ label: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(label)
        .font(.system(size: 11.5 * HQ_FS()))
        .foregroundColor(HQChamaSkin.metaLabel)
      Text(value)
        .font(.system(size: 12.8 * HQ_FS()))
        .foregroundColor(HQChamaSkin.metaInk)
        .textSelection(.enabled)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var alertBox: some View {
    let style: (bg: Color, line: Color, icon: Color, ink: Color, symbol: String, title: String) =
      state.statusKind == "error"
        ? (Color(red: 1.0, green: 0.949, blue: 0.941),
           Color(red: 1.0, green: 0.8, blue: 0.78),
           Color(red: 1.0, green: 0.302, blue: 0.31),
           Color(red: 0.361, green: 0.133, blue: 0.125),
           "xmark.circle.fill", "获取失败")
        : state.statusKind == "info"
        ? (Color(red: 0.902, green: 0.961, blue: 1.0),
           Color(red: 0.569, green: 0.792, blue: 1.0),
           Color(red: 0.086, green: 0.467, blue: 1.0),
           Color(red: 0.0, green: 0.227, blue: 0.549),
           "info.circle.fill", "提示")
        : (Color(red: 1.0, green: 0.984, blue: 0.902),
           Color(red: 1.0, green: 0.898, blue: 0.561),
           Color(red: 0.98, green: 0.675, blue: 0.078),
           Color(red: 0.38, green: 0.278, blue: 0.0),
           "exclamationmark.triangle.fill", "暂未收到登录验证码")
    return HStack(alignment: .top, spacing: 10) {
      Image(systemName: style.symbol)
        .font(.system(size: 16 * HQ_FS()))
        .foregroundColor(style.icon)
        .padding(.top, 1)
      VStack(alignment: .leading, spacing: 3) {
        Text(state.statusKind == "warning" && state.status.hasPrefix("查询太频繁")
             ? "查询太频繁" : style.title)
          .font(.system(size: 14 * HQ_FS(), weight: .semibold))
        Text(state.status)
          .font(.system(size: 13 * HQ_FS()))
          .lineSpacing(3)
      }
      .foregroundColor(style.ink)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 16).padding(.vertical, 14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(style.bg).cornerRadius(14)
    .overlay(RoundedRectangle(cornerRadius: 14)
      .stroke(style.line, lineWidth: 1))
  }
}

// MARK: - 验证器 TOTP

struct HQMailTotpView: View {
  let isVisible: Bool
  @State private var entries: [HQMailTotpEntry] = []
  @State private var now = Date()
  @State private var showAdd = false
  @State private var newLabel = ""
  @State private var newSecret = ""
  @State private var showSecret = false
  @State private var msg = ""
  @State private var sheetMsg = ""
  @State private var copiedLabel = ""
  @State private var pendingDelete: HQMailTotpEntry? = nil
  @State private var pendingOverwrite = false
  private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text("验证器：动态码按条目参数生成（默认 6 位/30 秒，otpauth 链接的位数/周期/算法会保留）。密钥只存在这台手机里，不会上传。")
            .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
          if entries.isEmpty {
            Text("还没有验证器条目，点下方添加。")
              .foregroundColor(HQMailSkin.sub).font(.system(size: 13 * HQ_FS()))
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.top, 24)
          }
          ForEach(entries) { entry in
            HStack(spacing: 12) {
              VStack(alignment: .leading, spacing: 2) {
                Text(entry.label)
                  .font(.system(size: 15 * HQ_FS(), weight: .semibold))
                  .foregroundColor(HQMailSkin.ink)
                Text("剩余 \(HQMailTotp.secondsRemaining(at: now, period: entry.period)) 秒 · \(entry.digits) 位/\(entry.period) 秒/\(entry.algorithm)")
                  .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.sub)
              }
              Spacer()
              Text(HQMailTotp.generate(entry.secret, at: now, digits: entry.digits, period: entry.period, algorithm: entry.algorithm) ?? "------")
                .font(.system(size: 30 * HQ_FS(), weight: .bold, design: .monospaced))
                .foregroundColor(HQMailSkin.blue)
              Button(copiedLabel == entry.label ? "已复制" : "复制") {
                if let c = HQMailTotp.generate(entry.secret, digits: entry.digits,
                                               period: entry.period, algorithm: entry.algorithm) {
                  HQMailClipboard.copyCode(c); copiedLabel = entry.label
                }
              }
              .font(.system(size: 13 * HQ_FS(), weight: .semibold))
              .foregroundColor(HQMailSkin.blue)
              Button("删除") { pendingDelete = entry }
                .font(.system(size: 13 * HQ_FS()))
                .foregroundColor(HQMailSkin.danger)
            }
            .hqMailCard()
          }
          if !msg.isEmpty {
            Text(msg).font(.system(size: 13 * HQ_FS()))
              .foregroundColor(HQMailSkin.sub)
          }
        }
        .padding(16)
      }
      HQMailPrimaryButton(title: "＋ 添加验证器") {
        sheetMsg = ""; showSecret = false; showAdd = true
      }
      .padding(.horizontal, 16).padding(.bottom, 12)
    }
    .onAppear { entries = HQMailStore.loadTotp() }
    .onChange(of: isVisible) { visible in
      // 账号页导入备份后切回来能看到新条目
      if visible { entries = HQMailStore.loadTotp() }
    }
    .onReceive(timer) { if isVisible { now = $0 } }
    // 呈现锚点：删除 alert 与添加 sheet 分挂独立锚点，防同视图多呈现哑火
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
              .alert("删除验证器？", isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } })) {
                Button("取消", role: .cancel) { pendingDelete = nil }
                Button("删除", role: .destructive) {
                  if let entry = pendingDelete {
                    entries.removeAll { $0.id == entry.id }
                    msg = HQMailStore.saveTotp(entries)
                      ? "已删除「\(entry.label)」"
                      : "删除没存进钥匙串，请重试（条目可能还在）"
                    if msg.hasPrefix("删除没") { entries = HQMailStore.loadTotp() }
                  }
                  pendingDelete = nil
                }
              } message: {
                Text("「\(pendingDelete?.label ?? "")」的密钥会从这台手机删掉，删了找不回来。确认你还有别处备份或已不需要。")
              }
        Color.clear.frame(width: 0, height: 0)
              .sheet(isPresented: $showAdd) {
                VStack(alignment: .leading, spacing: 14) {
                  Text("添加验证器")
                    .font(.system(size: 18 * HQ_FS(), weight: .bold))
                    .foregroundColor(HQMailSkin.ink)
                  Text("把密钥或 otpauth:// 链接粘进来，再起个名字。密钥只存这台手机。")
                    .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
                  HStack(spacing: 8) {
                    Group {
                      if showSecret {
                        TextField("密钥（大小写/空格/otpauth:// 都可粘）", text: $newSecret)
                      } else {
                        SecureField("密钥（大小写/空格/otpauth:// 都可粘）", text: $newSecret)
                      }
                    }
                    .autocapitalization(.none).disableAutocorrection(true).hqMailInput()
                    Button(showSecret ? "隐藏" : "显示") { showSecret.toggle() }
                      .font(.system(size: 13 * HQ_FS(), weight: .semibold))
                      .foregroundColor(HQMailSkin.blue)
                  }
                  TextField("名称，如 GitHub", text: $newLabel).hqMailInput()
                  if !sheetMsg.isEmpty {
                    Text(sheetMsg).font(.system(size: 13 * HQ_FS()))
                      .foregroundColor(HQMailSkin.danger)
                  }
                  HStack(spacing: 12) {
                    HQMailSecondaryButton(title: "取消") { showAdd = false }
                    HQMailPrimaryButton(title: "保存") { tryAddEntry() }
                  }
                  Spacer()
                }
                .padding(20)
                .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
                .alert("已有同名验证器", isPresented: $pendingOverwrite) {
                  Button("取消", role: .cancel) { pendingOverwrite = false }
                  Button("覆盖旧的") {
                    pendingOverwrite = false
                    saveEntry()
                  }
                } message: {
                  Text("已经有一个叫「\(newLabel.trimmingCharacters(in: .whitespaces))」的验证器，保存会覆盖它的密钥。确认这是同一个账号的新密钥再覆盖。")
                }
              }
      }
    }
  }

  private func tryAddEntry() {
    // otpauth 链接自动带出名称/参数，名称留空时用链接里的
    if let parsed = HQMailTotp.parseOtpAuth(newSecret),
       newLabel.trimmingCharacters(in: .whitespaces).isEmpty {
      newLabel = parsed.label
    }
    let label = newLabel.trimmingCharacters(in: .whitespaces)
    if label.isEmpty { sheetMsg = "先填名称（粘 otpauth 链接可自动带出）"; return }
    if !HQMailTotp.isValidSecret(newSecret) {
      sheetMsg = "密钥无效，检查一下粘贴内容"; return
    }
    if entries.contains(where: { $0.label == label }) {
      pendingOverwrite = true
      return
    }
    saveEntry()
  }

  private func saveEntry() {
    let label = newLabel.trimmingCharacters(in: .whitespaces)
    let parsed = HQMailTotp.parseOtpAuth(newSecret)
    var entry = parsed ?? HQMailTotpEntry(
      label: label, secret: HQMailTotp.normalizeSecret(newSecret))
    entry.label = label
    entries.removeAll { $0.label == label }
    entries.append(entry)
    guard HQMailStore.saveTotp(entries) else {
      entries = HQMailStore.loadTotp()
      sheetMsg = "没存进钥匙串，请重试（未保存）"
      return
    }
    newLabel = ""; newSecret = ""; sheetMsg = ""; showSecret = false
    msg = "已添加「\(label)」"
    showAdd = false
  }
}


// MARK: - 账号管理（顺序：说明 → 安全卡 → 导出/导入/检查更新 → 账号卡 → 底部添加大按钮）

struct HQMailAccountsView: View {
  @Binding var accounts: [HQMailAccount]
  let isVisible: Bool
  let onChanged: () -> Void
  @State private var showAdd = false
  @State private var editing: HQMailAccount? = nil
  @State private var msg = ""
  @State private var showImporter = false
  @State private var pendingImport: HQMailBackup.ImportResult? = nil
  @State private var importChanges: [String] = []
  @State private var showPlainConfirm = false
  @State private var plainConfirmText = ""
  @State private var exportDoc = HQMailExportDocument()
  @State private var exportName = "daming-mail-backup.json"
  @State private var showExporter = false
  @State private var updateAvailable = false
  @Environment(\.openURL) private var openURL
  // 加密备份：导出设口令 / 导入输口令（明文导出保留兼容安卓）
  @State private var showExportPass = false
  @State private var exportPass = ""
  @State private var exportPass2 = ""
  @State private var exportPassMsg = ""
  @State private var pendingEncrypted: Data? = nil
  @State private var showImportPass = false
  @State private var importPass = ""
  @State private var importPassMsg = ""
  @State private var checkingUpdate = false
  // 应用锁
  @State private var pinEnabled = HQMailPin.enabled && HQMailPin.hasPin
  @State private var pinBiometric = HQMailPin.biometricEnabled
  @State private var pinTimeout = HQMailPin.timeoutSec
  @State private var showSetPin = false
  @State private var setPinIsChange = false
  @State private var oldPin = ""
  @State private var newPin = ""
  @State private var newPin2 = ""
  @State private var pinSheetMsg = ""
  @State private var showDisableLock = false
  @State private var disablePin = ""
  @State private var disableMsg = ""
  @State private var ignorePinToggle = false

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text("账号只存这台手机：密码、授权码与发信 Key 加密保存在本机，不会上传。不限账号数量。")
            .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)

          securityCard
          backupRow
          accountCards

          if !msg.isEmpty {
            Text(msg).font(.system(size: 13 * HQ_FS()))
              .foregroundColor(HQMailSkin.sub)
              .textSelection(.enabled)
          }
        }
        .padding(16)
      }
      // 底部添加账号大按钮
      HQMailPrimaryButton(title: "＋ 添加账号") { showAdd = true }
        .padding(.horizontal, 16).padding(.bottom, 12)
    }
    .onAppear {
      accounts = HQMailStore.loadAccounts()
      setPinEnabled(HQMailPin.enabled && HQMailPin.hasPin)
      pinBiometric = HQMailPin.biometricEnabled
      pinTimeout = HQMailPin.timeoutSec
    }
    .onChange(of: isVisible) { visible in
      if visible {
        accounts = HQMailStore.loadAccounts()
        setPinEnabled(HQMailPin.enabled && HQMailPin.hasPin)
      }
    }
    // 呈现锚点：本页原有 4 sheet + 2 alert + fileImporter 同挂一视图，
    // SwiftUI 只可靠呈现一个、其余静默哑火（添加/编辑账号、导出警告、
    // 导入、设 PIN 都可能点了没反应）；现每个呈现挂独立 0 尺寸锚点。
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $showAdd) {
            HQMailAccountFormView(existing: nil) { saved in
              accounts = HQMailStore.loadAccounts()
              msg = saved; onChanged()
            }
          }
        Color.clear.frame(width: 0, height: 0)
          .sheet(item: $editing) { acc in
            HQMailAccountFormView(existing: acc) { saved in
              accounts = HQMailStore.loadAccounts()
              msg = saved; onChanged()
            }
          }
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $showExportPass) { exportPassSheet }
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $showPlainConfirm) { plainConfirmSheet }
        Color.clear.frame(width: 0, height: 0)
          .fileExporter(isPresented: $showExporter, document: exportDoc,
                        contentType: .json, defaultFilename: exportName) { result in
            switch result {
            case .success: msg = "备份已保存到所选位置"
            case .failure(let e):
              let ns = e as NSError
              msg = (ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError)
                ? "已取消保存备份" : "保存备份失败：\(e.localizedDescription)"
            }
          }
        Color.clear.frame(width: 0, height: 0)
          .fileImporter(isPresented: $showImporter,
                        allowedContentTypes: [.json, .data]) { result in
            handleImport(result)
          }
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $showImportPass) { importPassSheet }
        Color.clear.frame(width: 0, height: 0)
          .alert("导入前请确认", isPresented: Binding(
            get: { pendingImport != nil && !importChanges.isEmpty },
            set: { if !$0 { pendingImport = nil; importChanges = [] } })) {
            Button("取消", role: .cancel) { pendingImport = nil; importChanges = [] }
            Button("确认导入") {
              if let pending = pendingImport { applyImport(pending) }
              pendingImport = nil; importChanges = []
            }
          } message: {
            Text(importChanges.joined(separator: "\n") + "\n\n确认这些服务器地址是你自己的再导入。")
          }
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $showSetPin) { setPinSheet }
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $showDisableLock) { disableLockSheet }
      }
    }
  }

  private func setPinEnabled(_ value: Bool) {
    if pinEnabled != value {
      ignorePinToggle = true
      pinEnabled = value
    }
  }

  // 安全卡：凭据加密存本机 + 应用锁状态 + 开启/修改 PIN/超时/指纹人脸
  private var securityCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("安全")
        .font(.system(size: 16 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.ink)
      Text("密码与密钥加密保存在本机。应用锁\(pinEnabled ? "已开启：冷启动要解锁，离开超时后重锁" : "未开启：打开邮箱大师不用解锁")。")
        .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.sub)
      Toggle("开启应用锁（PIN 4-8 位，5 次失败锁 30 秒）", isOn: $pinEnabled)
        .foregroundColor(HQMailSkin.ink).font(.system(size: 14 * HQ_FS()))
        .tint(HQMailSkin.blue)
        .onChange(of: pinEnabled) { on in
          if ignorePinToggle { ignorePinToggle = false; return }
          if on {
            if HQMailPin.hasPin {
              HQMailPin.enabled = true
              HQMailPin.markUnlocked()
              msg = "应用锁已开启"
            } else {
              // 先设 PIN 再开启，开关先弹回
              setPinEnabled(false)
              setPinIsChange = false
              oldPin = ""; newPin = ""; newPin2 = ""; pinSheetMsg = ""
              showSetPin = true
            }
          } else if HQMailPin.enabled && HQMailPin.hasPin {
            // 关锁要先验身份，开关先弹回，验过才真关
            setPinEnabled(true)
            disablePin = ""; disableMsg = ""
            showDisableLock = true
          }
        }
      if HQMailPin.hasPin {
        Button("修改 PIN") {
          setPinIsChange = true
          oldPin = ""; newPin = ""; newPin2 = ""; pinSheetMsg = ""
          showSetPin = true
        }
        .foregroundColor(HQMailSkin.blue)
        .font(.system(size: 14 * HQ_FS(), weight: .semibold))
      }
      Toggle("允许指纹 / 人脸解锁", isOn: $pinBiometric)
        .foregroundColor(HQMailSkin.ink).font(.system(size: 14 * HQ_FS()))
        .tint(HQMailSkin.blue)
        .onChange(of: pinBiometric) { HQMailPin.biometricEnabled = $0 }
      HStack {
        Text("超时锁定").foregroundColor(HQMailSkin.ink)
          .font(.system(size: 14 * HQ_FS()))
        Spacer()
        Picker("", selection: $pinTimeout) {
          Text("立即").tag(0); Text("1 分钟").tag(60); Text("5 分钟").tag(300)
        }
        .pickerStyle(.segmented).frame(maxWidth: 220)
        .onChange(of: pinTimeout) { HQMailPin.timeoutSec = $0 }
      }
      Text("离开邮箱大师或切到后台超过这个时间，回来要重新解锁；没超时不重复锁。")
        .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.sub)
    }.hqMailCard()
  }

  // 导出 / 导入 / 检查更新 一行
  private var backupRow: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        HQMailSecondaryButton(title: "导出备份（加密）") {
          exportPass = ""; exportPass2 = ""; exportPassMsg = ""
          showExportPass = true
        }
        HQMailSecondaryButton(title: "导入备份") { showImporter = true }
        HQMailSecondaryButton(title: checkingUpdate ? "检查中…" : "检查更新",
                              disabled: checkingUpdate) { checkUpdate() }
      }
      if updateAvailable {
        HQMailPrimaryButton(title: "去更新（打开 m.vi.gs）") {
          if let url = URL(string: "https://m.vi.gs") { openURL(url) }
        }
      }
      Text("导出默认加密（口令至少 8 位封存）；明文导出只为兼容安卓，须在加密页二次强确认。导入按邮箱合并，备份里没有的密码/Key 不会覆盖本机已有的，同邮箱覆盖与服务器改动导入前先确认；加密备份导入时输导出时设的口令。")
        .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.sub)
    }
  }

  @ViewBuilder
  private var accountCards: some View {
    if accounts.isEmpty {
      Text("还没有账号，点下方按钮添加。")
        .foregroundColor(HQMailSkin.sub).font(.system(size: 13 * HQ_FS()))
    }
    ForEach(accounts) { acc in
      Button { editing = acc } label: {
        VStack(alignment: .leading, spacing: 5) {
          HStack(spacing: 8) {
            HQMailPlatformBadge(platform: acc.platform)
            Text(acc.email)
              .font(.system(size: 15 * HQ_FS(), weight: .semibold))
              .foregroundColor(HQMailSkin.ink).lineLimit(1)
            Spacer()
            Image(systemName: "chevron.right")
              .font(.system(size: 12 * HQ_FS(), weight: .semibold))
              .foregroundColor(HQMailSkin.sub)
          }
          Text("收信 \(acc.imapHost):\(acc.imapPort) · 发信 \(acc.smtpHost):\(acc.smtpPort)\(acc.smtpStartTls ? "（STARTTLS）" : "（TLS）")")
            .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.sub)
          Text(acc.isViGs
               ? "发信方式 Resend · Key \(acc.resendKey.isEmpty ? "未填" : "已加密存本机") · 收信走 Gmail 转发"
               : "发信方式 SMTP · 密码/授权码 \(acc.password.isEmpty ? "未填" : "已加密存本机")\(acc.resendKey.isEmpty ? "" : " · Resend Key 已存")")
            .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.sub)
          Text("点按改密码、改 Key、测试登录或删除")
            .font(.system(size: 11 * HQ_FS()))
            .foregroundColor(HQMailSkin.sub.opacity(0.75))
        }
        .hqMailCard()
      }
      .buttonStyle(.plain)
    }
  }

  // 设置/修改 PIN：修改时先验旧 PIN
  private var setPinSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(setPinIsChange ? "修改 PIN" : "设置 PIN 并开启应用锁")
        .font(.system(size: 18 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.ink)
      if setPinIsChange {
        SecureField("当前 PIN", text: $oldPin).keyboardType(.numberPad).hqMailInput()
      }
      SecureField("新 PIN（4-8 位数字）", text: $newPin)
        .keyboardType(.numberPad).hqMailInput()
      SecureField("再输一次新 PIN", text: $newPin2)
        .keyboardType(.numberPad).hqMailInput()
      if !pinSheetMsg.isEmpty {
        Text(pinSheetMsg).font(.system(size: 13 * HQ_FS()))
          .foregroundColor(HQMailSkin.danger)
      }
      HStack(spacing: 12) {
        HQMailSecondaryButton(title: "取消") {
          showSetPin = false; oldPin = ""; newPin = ""; newPin2 = ""
        }
        HQMailPrimaryButton(title: "保存 PIN") { savePin() }
      }
      Spacer()
    }
    .padding(20)
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
  }

  private func savePin() {
    if setPinIsChange && !HQMailPin.verify(oldPin) {
      pinSheetMsg = "当前 PIN 不对，改不了"; return
    }
    if !HQMailPin.isValidPin(newPin) { pinSheetMsg = "新 PIN 必须是 4-8 位数字"; return }
    if newPin != newPin2 { pinSheetMsg = "两次新 PIN 不一致"; return }
    guard HQMailPin.setPin(newPin) else {
      pinSheetMsg = "PIN 保存失败，请重试"; return
    }
    HQMailPin.enabled = true
    HQMailPin.markUnlocked()
    setPinEnabled(true)
    msg = setPinIsChange ? "PIN 已修改" : "PIN 已设置，应用锁已开启"
    showSetPin = false; oldPin = ""; newPin = ""; newPin2 = ""; pinSheetMsg = ""
  }

  // 关闭应用锁：先验 PIN 或指纹/人脸
  private var disableLockSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("关闭应用锁")
        .font(.system(size: 18 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.ink)
      Text("先确认是你本人：输当前 PIN，或用指纹/人脸验证。关掉后打开邮箱大师不用解锁。")
        .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
      SecureField("当前 PIN", text: $disablePin)
        .keyboardType(.numberPad).hqMailInput()
      if !disableMsg.isEmpty {
        Text(disableMsg).font(.system(size: 13 * HQ_FS()))
          .foregroundColor(HQMailSkin.danger)
      }
      HStack(spacing: 12) {
        HQMailSecondaryButton(title: "取消") {
          showDisableLock = false; disablePin = ""
        }
        HQMailPrimaryButton(title: "验证并关闭") {
          if HQMailPin.verify(disablePin) {
            finishDisableLock()
          } else {
            disableMsg = "PIN 不对，应用锁没关"
          }
        }
      }
      if HQMailPin.biometricEnabled {
        Button("用指纹 / 人脸验证") {
          HQMailBiometric.authenticate(reason: "关闭邮箱大师应用锁") { ok, err in
            if ok { finishDisableLock() } else { disableMsg = err }
          }
        }
        .foregroundColor(HQMailSkin.blue)
        .font(.system(size: 15 * HQ_FS(), weight: .semibold))
        .frame(maxWidth: .infinity)
      }
      Spacer()
    }
    .padding(20)
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
  }

  private func finishDisableLock() {
    HQMailPin.enabled = false
    setPinEnabled(false)
    HQMailPin.sessionUnlocked = false
    HQMailPin.sessionLeftAt = nil
    msg = "应用锁已关闭（PIN 还留着，重新开启不用重设）"
    showDisableLock = false; disablePin = ""; disableMsg = ""
  }

  private func checkUpdate() {
    checkingUpdate = true
    msg = "正在检查更新…"
    Task {
      var text = "检查更新失败：网络不通，稍后再点一次。当前邮箱大师 \(HQ_MAIL_ALIGN_VERSION)，随大明总部更新。"
      if let url = URL(string: "https://m.vi.gs/version.json") {
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let (data, resp) = try? await URLSession.shared.data(for: req),
           let status = (resp as? HTTPURLResponse)?.statusCode,
           (200..<300).contains(status),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
          let remote = HQNC.firstStr(obj, ["versionName", "version"])
          if !remote.isEmpty {
            let remoteClean = remote.hasPrefix("v") ? String(remote.dropFirst()) : remote
            let localClean = String(HQ_MAIL_ALIGN_VERSION.dropFirst())
                        let newer = Self.isNewer(remoteClean, than: localClean)
            text = newer
              ? "邮箱大师有新版 v\(remoteClean)（当前 \(HQ_MAIL_ALIGN_VERSION)），点下方「去更新」打开 m.vi.gs 更新大明总部。"
              : "邮箱大师已是最新版 \(HQ_MAIL_ALIGN_VERSION)。"
            await MainActor.run { updateAvailable = newer }
          }
        }
      }
      await MainActor.run {
        checkingUpdate = false
        msg = text
      }
    }
  }

  static func isNewer(_ a: String, than b: String) -> Bool {
    let pa = a.split(separator: ".").map { Int($0) ?? 0 }
    let pb = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(pa.count, pb.count) {
      let x = i < pa.count ? pa[i] : 0
      let y = i < pb.count ? pb[i] : 0
      if x != y { return x > y }
    }
    return false
  }

  // 加密导出设口令（口令不存本机、不进备份文件，忘了打不开）
  private var exportPassSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("加密导出备份")
        .font(.system(size: 18 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.ink)
      Text("给备份设一个口令（至少 8 位）：文件用口令加密封存，导入时要输同一个口令。口令不会存在手机里，忘了这份备份就打不开，请记牢或另行记下。")
        .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
      SecureField("备份口令（至少 8 位）", text: $exportPass).hqMailInput()
      SecureField("再输一次口令", text: $exportPass2).hqMailInput()
      if !exportPassMsg.isEmpty {
        Text(exportPassMsg).font(.system(size: 13 * HQ_FS()))
          .foregroundColor(HQMailSkin.danger)
      }
      HStack(spacing: 12) {
        HQMailSecondaryButton(title: "取消") {
          showExportPass = false; exportPass = ""; exportPass2 = ""
        }
        HQMailPrimaryButton(title: "加密导出") {
          if exportPass.count < 8 {
            exportPassMsg = "口令至少 8 位"; return
          }
          if exportPass != exportPass2 {
            exportPassMsg = "两次口令不一致"; return
          }
          let pass = exportPass
          showExportPass = false; exportPass = ""; exportPass2 = ""
          exportBackup(passphrase: pass)
        }
      }
      Button("改用明文导出（兼容安卓，含明文密码与密钥）") {
        showExportPass = false; exportPass = ""; exportPass2 = ""
        plainConfirmText = ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
          showPlainConfirm = true
        }
      }
      .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.danger)
      Spacer()
    }
    .padding(20)
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
  }

  // 明文导出二次强确认：警告 + 手输确认词才放行，不再一点即出
  private var plainConfirmSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("⚠️ 明文导出风险确认")
        .font(.system(size: 18 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.danger)
      Text("明文备份含全部账号密码、发信 Key 与验证器密钥明文。拿到文件的人就能登录你的邮箱和验证器。只能自己保存，绝不要发给任何人、不要存网盘/聊天记录。\n\n默认请用加密导出。只有确实要与安卓版互通时才继续。\n\n在下方输入「明文导出」四个字确认：")
        .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
      TextField("输入：明文导出", text: $plainConfirmText).hqMailInput()
        .autocapitalization(.none).disableAutocorrection(true)
      HStack(spacing: 12) {
        HQMailSecondaryButton(title: "取消，用加密导出") {
          showPlainConfirm = false; plainConfirmText = ""
        }
        HQMailPrimaryButton(title: "我知道风险，仍明文导出",
                            disabled: plainConfirmText != "明文导出") {
          showPlainConfirm = false; plainConfirmText = ""
          exportBackup()
        }
      }
      Spacer()
    }
    .padding(20)
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
  }

  // 加密备份导入输口令（口令错留在本页重试，不丢已选文件）
  private var importPassSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("这是加密备份")
        .font(.system(size: 18 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.ink)
      Text("输导出时设的口令解锁导入。口令不对不会改动本机任何账号。")
        .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
      SecureField("备份口令", text: $importPass).hqMailInput()
      if !importPassMsg.isEmpty {
        Text(importPassMsg).font(.system(size: 13 * HQ_FS()))
          .foregroundColor(HQMailSkin.danger)
      }
      HStack(spacing: 12) {
        HQMailSecondaryButton(title: "取消") {
          showImportPass = false; importPass = ""; pendingEncrypted = nil
          msg = "已取消导入加密备份"
        }
        HQMailPrimaryButton(title: "解锁并导入") { unlockEncryptedImport() }
      }
      Spacer()
    }
    .padding(20)
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
  }

  private func unlockEncryptedImport() {
    guard let data = pendingEncrypted else {
      showImportPass = false; return
    }
    do {
      let plain = try HQMailBackup.decryptImport(data, passphrase: importPass)
      let parsed = try HQMailBackup.parseImport(plain)
      showImportPass = false; importPass = ""; pendingEncrypted = nil
      let changes = importChangesFor(parsed)
      if changes.isEmpty {
        applyImport(parsed)
      } else {
        pendingImport = parsed; importChanges = changes
      }
    } catch {
      importPassMsg = error.localizedDescription
    }
  }

  // passphrase 非空走加密导出；nil 明文导出（兼容安卓）
  private func exportBackup(passphrase: String? = nil) {
    do {
      let data: Data
      if let passphrase {
        data = try HQMailBackup.exportEncryptedData(
          accounts: accounts, totp: HQMailStore.loadTotp(),
          passphrase: passphrase)
      } else {
        data = try HQMailBackup.exportData(accounts: accounts,
                                           totp: HQMailStore.loadTotp())
      }
      let df = DateFormatter(); df.dateFormat = "yyyyMMdd-HHmm"
      exportName = "daming-mail-backup-\(df.string(from: Date()))"
        + (passphrase == nil ? ".json" : "-encrypted.json")
      // fileExporter 选位置：不落临时明文文件、不走复制内容通道
      exportDoc = HQMailExportDocument(data: data)
      showExporter = true
      msg = passphrase == nil
        ? "明文备份已生成（含明文凭据，自己保存好），选保存位置"
        : "加密备份已生成（导入时输刚设的口令），选保存位置"
    } catch {
      msg = "导出失败：" + error.localizedDescription
    }
  }

  private func handleImport(_ result: Result<URL, Error>) {
    switch result {
    case .failure(let error):
      msg = "导入失败：" + error.localizedDescription
    case .success(let url):
      if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
         size > HQMailBackup.maxImportBytes {
        msg = "导入失败：备份文件太大（超过 5MB），已拒绝导入"; return
      }
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      do {
        let data = try Data(contentsOf: url)
        guard data.count <= HQMailBackup.maxImportBytes else {
          msg = "导入失败：备份文件太大（超过 5MB），已拒绝导入"; return
        }
        if HQMailBackup.isEncrypted(data) {
          // 加密包先问口令，解锁后走同一套合并/服务器改动确认
          pendingEncrypted = data
          importPass = ""; importPassMsg = ""
          showImportPass = true
          return
        }
        let parsed = try HQMailBackup.parseImport(data)
        let changes = importChangesFor(parsed)
        if changes.isEmpty {
          applyImport(parsed)
        } else {
          pendingImport = parsed; importChanges = changes
        }
      } catch {
        msg = "导入失败：" + error.localizedDescription
      }
    }
  }

  /// 服务器改动 + 验证器同名覆盖都要先确认，不静默覆盖
  private func importChangesFor(_ parsed: HQMailBackup.ImportResult) -> [String] {
    var lines = HQMailBackup.serverChanges(existing: accounts, imported: parsed.imported)
    let existingEmails = Set(accounts.map { $0.email })
    for item in parsed.imported where existingEmails.contains(item.account.email) {
      lines.append("账号 \(item.account.email) 已存在，导入会覆盖它的密码/Key（备份里为空的项保留本机原值）")
    }
    let existingLabels = Set(HQMailStore.loadTotp().map { $0.label })
    for entry in parsed.totpImported where existingLabels.contains(entry.label) {
      lines.append("验证器「\(entry.label)」已存在，导入会覆盖它的密钥")
    }
    return lines
  }

  private func applyImport(_ parsed: HQMailBackup.ImportResult) {
    var list = accounts
    var added = 0; var updated = 0; var kept = 0; var keychainFailed = 0
    var keptServers = 0
    for item in parsed.imported {
      // 备份里缺失/为空的密码或 Key 不覆盖本机已有值；有非空值才覆盖
      if !item.password.isEmpty {
        if !HQMailStore.setPassword(item.account.email, item.password) { keychainFailed += 1 }
      } else if !item.account.password.isEmpty { kept += 1 }
      if !item.resendKey.isEmpty {
        if !HQMailStore.setResendKey(item.account.email, item.resendKey) { keychainFailed += 1 }
      } else if !item.account.resendKey.isEmpty { kept += 1 }
      if let idx = list.firstIndex(where: { $0.email == item.account.email }) {
        let old = list[idx]
        let oldPreset = hqMailPreset(old.platform)
        let handEdited = old.platform == .other || old.imapHost != oldPreset.imapHost
          || old.smtpHost != oldPreset.smtpHost || old.imapPort != oldPreset.imapPort
          || old.smtpPort != oldPreset.smtpPort || old.smtpStartTls != oldPreset.smtpStartTls
        if handEdited {
          // 本机手改服务器不被导入覆盖，只更新凭据（上面已写钥匙串）
          keptServers += 1
        } else {
          list[idx] = item.account
        }
        updated += 1
      } else {
        list.append(item.account); added += 1
      }
    }
    HQMailStore.saveAccounts(list)
    accounts = list
    if !parsed.totpImported.isEmpty {
      var totp = HQMailStore.loadTotp()
      for entry in parsed.totpImported {
        totp.removeAll { $0.label == entry.label }
        totp.append(entry)
      }
      if !HQMailStore.saveTotp(totp) { keychainFailed += 1 }
    }
    msg = "导入完成：新增 \(added) 个、更新 \(updated) 个账号"
      + (parsed.totpImported.isEmpty ? "" : "、验证器 \(parsed.totpImported.count) 条")
      + (parsed.skipped > 0 ? "、跳过 \(parsed.skipped) 条无效" : "")
      + (keptServers > 0 ? "、\(keptServers) 个账号保留本机手改服务器" : "")
      + (kept > 0 ? "、备份缺失的密码/Key 已保留本机原值 \(kept) 处" : "")
      + (keychainFailed > 0 ? "；⚠️ \(keychainFailed) 处凭据没存进钥匙串，请重新导入或在账号页重填" : "")
      + (parsed.skippedReasons.isEmpty ? ""
         : "。跳过原因：" + parsed.skippedReasons.prefix(5).joined(separator: "；"))
    onChanged()
  }
}


// 添加/编辑账号表单（平台自动识别、自定义服务器、测试登录）
struct HQMailAccountFormView: View {
  let existing: HQMailAccount?
  let onSaved: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var email = ""
  @State private var password = ""
  @State private var resendKey = ""
  @State private var platform: HQMailPlatform = .other
  @State private var imapHost = ""; @State private var imapPort = "993"
  @State private var smtpHost = ""; @State private var smtpPort = "465"
  @State private var smtpStartTls = false
  @State private var msg = ""
  @State private var testing = false
  @State private var confirmDelete = false
  @State private var serverEdited = false  // 手改过服务器：预设/自动识别不再覆盖
  @State private var applyingPreset = false
  @State private var showOverwriteConfirm = false

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("取消") { dismiss() }.foregroundColor(HQMailSkin.blue)
        Spacer()
        Text(existing == nil ? "添加账号" : "账号设置")
          .font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(HQMailSkin.ink)
        Spacer()
        Color.clear.frame(width: 36, height: 1)
      }.padding(14)
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          TextField("邮箱", text: $email)
            .autocapitalization(.none).disableAutocorrection(true)
            .keyboardType(.emailAddress).hqMailInput()
            .disabled(existing != nil)
            .onChange(of: email) { v in
              if existing == nil { applyPreset(hqMailDetectPlatform(v.trimmingCharacters(in: .whitespaces).lowercased())) }
            }
          HStack {
            Text("平台：\(platform.label)")
              .font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(HQMailSkin.blue)
            Spacer()
            Picker("", selection: $platform) {
              ForEach(HQMailPlatform.allCases, id: \.self) { p in Text(p.label).tag(p) }
            }
            .pickerStyle(.menu)
            .onChange(of: platform) { applyPreset($0) }
          }.hqMailCard()
          Text(hqMailPreset(platform).hint)
            .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.sub)
          SecureField(existing == nil ? "密码 / 授权码（加密存本机）"
                                      : "新密码 / 授权码（留空不改）", text: $password)
            .autocapitalization(.none).disableAutocorrection(true).hqMailInput()
          if platform == .neteaseDomain || email.lowercased().hasSuffix("@vi.gs") {
            SecureField(existing == nil ? "Resend Key（加密存本机）"
                                        : "Resend Key（留空不改，填空格清空）", text: $resendKey)
              .autocapitalization(.none).disableAutocorrection(true).hqMailInput()
          }
          if platform == .other || serverEdited {
            Text(serverEdited && platform != .other
                 ? "服务器（已手改，切换平台/自动识别不会覆盖）" : "自定义服务器")
              .font(.system(size: 14 * HQ_FS(), weight: .bold))
              .foregroundColor(HQMailSkin.ink)
            HStack(spacing: 8) {
              TextField("IMAP 服务器", text: $imapHost)
                .autocapitalization(.none).disableAutocorrection(true).hqMailInput()
                .onChange(of: imapHost) { _ in if !applyingPreset { serverEdited = true } }
              TextField("端口", text: $imapPort).keyboardType(.numberPad)
                .frame(width: 84).hqMailInput()
                .onChange(of: imapPort) { _ in if !applyingPreset { serverEdited = true } }
            }
            HStack(spacing: 8) {
              TextField("SMTP 服务器", text: $smtpHost)
                .autocapitalization(.none).disableAutocorrection(true).hqMailInput()
                .onChange(of: smtpHost) { _ in if !applyingPreset { serverEdited = true } }
              TextField("端口", text: $smtpPort).keyboardType(.numberPad)
                .frame(width: 84).hqMailInput()
                .onChange(of: smtpPort) { _ in if !applyingPreset { serverEdited = true } }
            }
            if serverEdited && platform != .other {
              Button("恢复官方预设服务器") {
                serverEdited = false
                applyPreset(platform)
              }
              .font(.system(size: 13 * HQ_FS(), weight: .semibold))
              .foregroundColor(HQMailSkin.blue)
            }
            Toggle("SMTP 用 STARTTLS（587，如 Outlook）", isOn: $smtpStartTls)
              .foregroundColor(HQMailSkin.ink).font(.system(size: 14 * HQ_FS()))
              .tint(HQMailSkin.blue)
            Text("收信固定 IMAP over TLS（993 类隐式加密）；发信关 STARTTLS 时走隐式 TLS（465 类）。")
              .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.sub)
          } else {
            HStack(spacing: 8) {
              Text("收信 \(imapHost):\(imapPort) · 发信 \(smtpHost):\(smtpPort)\(smtpStartTls ? " STARTTLS" : " TLS")")
                .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.sub)
              Spacer()
              Button("手改服务器") { serverEdited = true }
                .font(.system(size: 13 * HQ_FS(), weight: .semibold))
                .foregroundColor(HQMailSkin.blue)
            }
          }
          if !msg.isEmpty {
            Text(msg).font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.ink)
              .textSelection(.enabled)
          }
          HStack(spacing: 12) {
            Button(testing ? "测试中…" : "测试登录") { testLogin() }
              .font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(HQMailSkin.blue)
              .frame(maxWidth: .infinity).padding(.vertical, 12)
              .background(HQMailSkin.card).cornerRadius(12)
              .disabled(testing)
            Button("保存") { save() }
              .font(.system(size: 15 * HQ_FS(), weight: .bold)).foregroundColor(.white)
              .frame(maxWidth: .infinity).padding(.vertical, 12)
              .background(HQMailSkin.blue).cornerRadius(12)
          }
          if existing != nil {
            if confirmDelete {
              HStack(spacing: 12) {
                Button("确认删除账号") { deleteAccount() }
                  .font(.system(size: 14 * HQ_FS(), weight: .bold)).foregroundColor(.white)
                  .frame(maxWidth: .infinity).padding(.vertical, 12)
                  .background(HQMailSkin.danger).cornerRadius(12)
                Button("取消") { confirmDelete = false }
                  .foregroundColor(HQMailSkin.ink).frame(maxWidth: .infinity).padding(.vertical, 12)
                  .background(HQMailSkin.card).cornerRadius(12)
              }
              Text("删除只删这台手机上的账号记录与凭据，不动邮箱服务器上的邮件。")
                .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.sub)
            } else {
              Button("删除账号") { confirmDelete = true }
                .foregroundColor(HQMailSkin.danger).font(.system(size: 14 * HQ_FS(), weight: .semibold))
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(HQMailSkin.card).cornerRadius(12)
            }
          }
        }
        .padding(16)
      }
    }
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
    .background {
      Color.clear.frame(width: 0, height: 0)
        .alert("同邮箱账号已存在", isPresented: $showOverwriteConfirm) {
          Button("取消", role: .cancel) {}
          Button("覆盖原账号", role: .destructive) { performSave() }
        } message: {
          Text("本机已有 \(email.trimmingCharacters(in: .whitespaces).lowercased())，保存会覆盖它的服务器设置与凭据。确认覆盖？")
        }
    }
    .onAppear {
      if let existing {
        applyingPreset = true
        email = existing.email; platform = existing.platform
        imapHost = existing.imapHost; imapPort = String(existing.imapPort)
        smtpHost = existing.smtpHost; smtpPort = String(existing.smtpPort)
        smtpStartTls = existing.smtpStartTls
        let preset = hqMailPreset(existing.platform)
        serverEdited = existing.platform == .other
          || existing.imapHost != preset.imapHost || existing.smtpHost != preset.smtpHost
          || existing.imapPort != preset.imapPort || existing.smtpPort != preset.smtpPort
          || existing.smtpStartTls != preset.smtpStartTls
        DispatchQueue.main.async { applyingPreset = false }
      }
    }
  }

  private func applyPreset(_ p: HQMailPlatform) {
    platform = p
    // 手改过的服务器不被预设/自动识别覆盖（点「恢复官方预设」才重置）
    if serverEdited { return }
    let preset = hqMailPreset(p)
    applyingPreset = true
    if p != .other {
      imapHost = preset.imapHost; imapPort = String(preset.imapPort)
      smtpHost = preset.smtpHost; smtpPort = String(preset.smtpPort)
      smtpStartTls = preset.smtpStartTls
    } else if imapHost.isEmpty {
      imapPort = "993"; smtpPort = "465"; smtpStartTls = false
    }
    DispatchQueue.main.async { applyingPreset = false }
  }

  private func buildAccount() -> HQMailAccount? {
    let mail = email.trimmingCharacters(in: .whitespaces).lowercased()
    guard HQMailSender.isValidAddress(mail) else {
      msg = "邮箱格式不对（不能含空格/换行，域名要带点）"; return nil
    }
    for host in [imapHost, smtpHost]
    where !host.trimmingCharacters(in: .whitespaces).isEmpty
        && !HQMailSender.isValidHost(host.trimmingCharacters(in: .whitespaces)) {
      msg = "服务器地址不对（不能含空格/换行，应为域名）"; return nil
    }
    if HQMailSender.hasCRLFOrControl(password)
        || HQMailSender.hasCRLFOrControl(resendKey) {
      msg = "密码/Key 不能含换行"; return nil
    }
    let iPort = Int(imapPort) ?? 993
    let sPort = Int(smtpPort) ?? 465
    guard (1...65535).contains(iPort), (1...65535).contains(sPort) else {
      msg = "端口不对（1-65535）"; return nil
    }
    if (platform == .other || serverEdited)
        && (imapHost.trimmingCharacters(in: .whitespaces).isEmpty ||
            smtpHost.trimmingCharacters(in: .whitespaces).isEmpty) {
      msg = "请手动填写 IMAP/SMTP 服务器"; return nil
    }
    return HQMailAccount(email: mail, platform: platform,
      imapHost: imapHost.trimmingCharacters(in: .whitespaces), imapPort: iPort,
      smtpHost: smtpHost.trimmingCharacters(in: .whitespaces), smtpPort: sPort,
      smtpStartTls: smtpStartTls)
  }

  private func testLogin() {
    guard let acc = buildAccount() else { return }
    // 测试用表单里刚填的凭据（不预存）；编辑时留空则用本机现值
    let passOverride = password.isEmpty ? nil : password
    let keyOverride = resendKey.trimmingCharacters(in: .whitespaces).isEmpty
      ? nil : resendKey.trimmingCharacters(in: .whitespaces)
    testing = true; msg = "正在测试登录…"
    Task.detached(priority: .userInitiated) {
      do {
        let ok = try HQMailSender.testLogin(account: acc, password: passOverride,
                                            resendKey: keyOverride)
        await MainActor.run { testing = false; msg = "✅ " + ok }
      } catch {
        await MainActor.run {
          testing = false; msg = "测试失败：" + error.localizedDescription
        }
      }
    }
  }

  private func save() {
    guard let acc = buildAccount() else { return }
    // 新增时同邮箱已存在：先确认覆盖，不静默盖掉原账号凭据
    if existing == nil,
       HQMailStore.loadAccounts().contains(where: { $0.email == acc.email }) {
      showOverwriteConfirm = true
      return
    }
    performSave()
  }
  private func performSave() {
    guard let acc = buildAccount() else { return }
    var list = HQMailStore.loadAccounts()
    let isNew = !list.contains { $0.email == acc.email }
    if isNew && password.isEmpty && resendKey.trimmingCharacters(in: .whitespaces).isEmpty {
      msg = acc.isViGs ? "先填 Resend Key（vi.gs 发信要用，只存本机）"
                       : "先填密码/授权码（加密存本机）"
      return
    }
    var keychainOk = true
    if !password.isEmpty { keychainOk = HQMailStore.setPassword(acc.email, password) && keychainOk }
    if resendKey == " " {
      keychainOk = HQMailStore.setResendKey(acc.email, "") && keychainOk
    } else if !resendKey.trimmingCharacters(in: .whitespaces).isEmpty {
      keychainOk = HQMailStore.setResendKey(
        acc.email, resendKey.trimmingCharacters(in: .whitespaces)) && keychainOk
    }
    guard keychainOk else {
      msg = "凭据没存进钥匙串，未保存，请重试"
      return
    }
    if let idx = list.firstIndex(where: { $0.email == acc.email }) {
      list[idx] = acc
    } else {
      list.append(acc)
    }
    HQMailStore.saveAccounts(list)
    onSaved(isNew ? "账号 \(acc.email) 已添加，凭据已加密存本机"
                  : "账号 \(acc.email) 已更新")
    dismiss()
  }

  private func deleteAccount() {
    guard let existing else { return }
    var list = HQMailStore.loadAccounts()
    list.removeAll { $0.email == existing.email }
    HQMailStore.saveAccounts(list)
    HQMailStore.deleteCredentials(existing.email)
    onSaved("账号 \(existing.email) 已删除（只删本机记录）")
    dismiss()
  }
}
