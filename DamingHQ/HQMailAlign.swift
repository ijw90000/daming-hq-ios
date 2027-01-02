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

