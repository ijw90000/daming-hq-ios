import SwiftUI
import UIKit
import CryptoKit

// 总部本体与安卓 v1.8.1 对齐（完美版）：六页签 大楼/成员/任务/产品/额度/设置，
// 顶栏数据源卡 + 成员/产品/任务三统计卡常驻；大楼夜景楼层（4F成员/3F任务/2F产品/1F实际额度%）；
// 成员卡/任务卡/产品卡/额度卡按安卓字段顺序，公告置额度页顶部，产品点卡直达原生模块。
// 数据源与安卓同一份 dm.vi.gs/team.json + /api/products 署名覆盖；缓存首显、后台刷新、弱网保留缓存。
// 接口令牌存本机钥匙串（设置页），有令牌时随请求带 Authorization，留空为只读拉取。

struct HQAlignMember: Decodable, Identifiable {
  var id: String { name }
  let name: String; let role: String?; let email: String?; let space: String?
  let quota_remaining: Double?; let quota_used: Double?; let reset_at: String?
  let extra: String?; let updated_at: String?; let source: String?; let avatar: String?
}
struct HQAlignTask: Decodable, Identifiable {
  let id: String; let title: String; let owner: String?; let status: String?
  let updated_at: String?; let source: String?
}
struct HQAlignProduct: Decodable, Identifiable {
  var id: String { slug }
  let name: String; let slug: String; let version: String?; let domain: String?
  let source: String?; let updatedBy: String?; let logo: String?; let note: String?
  let checkedAt: String?; let status: String?
}
struct HQAlignSpace: Decodable, Identifiable {
  var id: String { slug }
  let slug: String; let spaceName: String?; let product: String?
  let owner: String?; let spaceUrl: String?; let note: String?
}
struct HQAlignAnnouncement: Decodable { let text: String; let at: String?; let source: String? }
struct HQAlignTeam: Decodable {
  let schema: String?
  let generated_at: String?; let source: String?; let note: String?
  let members: [HQAlignMember]; let tasks: [HQAlignTask]?; let products: [HQAlignProduct]?
  let announcements: [HQAlignAnnouncement]; let productSpaces: [HQAlignSpace]?
  let extraSpaces: [HQAlignSpace]?
  // 解码容错（2027-01-01 团队页整页失败修复）：字段缺失/类型漂移不整页失败。
  // 服务端兜底曾返回 productSpaces:{} 字典与正常数组交替，旧模型整页解码抛错。
  enum CodingKeys: String, CodingKey { case schema, generated_at, source, note, members, tasks, products, announcements, productSpaces, extraSpaces }
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    schema = try? c.decodeIfPresent(String.self, forKey: .schema) ?? nil
    generated_at = try? c.decodeIfPresent(String.self, forKey: .generated_at) ?? nil
    source = try? c.decodeIfPresent(String.self, forKey: .source) ?? nil
    note = try? c.decodeIfPresent(String.self, forKey: .note) ?? nil
    members = (try? c.decodeIfPresent([HQAlignMember].self, forKey: .members) ?? nil) ?? []
    tasks = try? c.decodeIfPresent([HQAlignTask].self, forKey: .tasks) ?? nil
    products = try? c.decodeIfPresent([HQAlignProduct].self, forKey: .products) ?? nil
    announcements = (try? c.decodeIfPresent([HQAlignAnnouncement].self, forKey: .announcements) ?? nil) ?? []
    if let arr = try? c.decodeIfPresent([HQAlignSpace].self, forKey: .productSpaces) ?? nil {
      productSpaces = arr
    } else if let dict = try? c.decodeIfPresent([String: HQAlignSpace].self, forKey: .productSpaces) ?? nil {
      productSpaces = Array(dict.values)
    } else { productSpaces = [] }
    extraSpaces = (try? c.decodeIfPresent([HQAlignSpace].self, forKey: .extraSpaces) ?? nil) ?? []
  }
}
struct HQAlignSigner: Decodable { let version: String?; let note: String?; let status: String?; let updatedAt: String? }
struct HQAlignOverride: Decodable {
  let updatedBy: String?; let version: String?; let note: String?; let status: String?
  let releaseUrl: String?; let checkedAt: String?; let signers: [String: HQAlignSigner]?
  let updatedAt: String?
}
struct HQAlignHistory: Decodable, Identifiable {
  var id: String { slug + "|" + (at ?? "") + "|" + (updatedBy ?? "") + "|" + (version ?? "") }
  let slug: String; let updatedBy: String?; let prevVersion: String?; let version: String?
  let via: String?; let at: String?
}
struct HQAlignOverrides: Decodable {
  let overrides: [String: HQAlignOverride]; let history: [HQAlignHistory]?
  enum CodingKeys: String, CodingKey { case overrides, history }
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    overrides = (try? c.decodeIfPresent([String: HQAlignOverride].self, forKey: .overrides) ?? nil) ?? [:]
    history = try? c.decodeIfPresent([HQAlignHistory].self, forKey: .history) ?? nil
  }
}
// 个人空间/产品空间登记覆盖层（与安卓同口径：/api/spaces、/api/product-spaces，
// 接口登记优先于 team.json；头像 avatarUrl 只在这层登记，team.json avatar 兜底）
struct HQSpaceOverride: Decodable {
  let slug: String?; let member: String?; let owner: String?; let spaceName: String?
  let product: String?; let spaceUrl: String?; let avatarUrl: String?
  let note: String?; let updatedAt: String?
}
struct HQSpacesResp: Decodable { let spaces: [String: HQSpaceOverride] }
struct HQProductSpacesResp: Decodable { let productSpaces: [String: HQSpaceOverride] }

enum HQAlignData {
  static let cacheKey = "hq-align-team-cache"
  static let overridesCacheKey = "hq-align-overrides-cache"
  static let spacesCacheKey = "hq-align-spaces-cache"
  static let pspacesCacheKey = "hq-align-pspaces-cache"
  // schema/毒缓存校验（与安卓 validateTeam 同口径）：不合格的远程数据不覆盖
  // 现有显示、不写缓存；缓存本身不合格直接清掉，防毒缓存每次启动复活。
  static func validate(_ t: HQAlignTeam) -> String? {
    if let sc = t.schema, !sc.isEmpty, sc != "daming-team/1" { return "schema 不是 daming-team/1（实际：" + sc + "）" }
    if t.members.isEmpty { return "members 为空" }
    if (t.products ?? []).isEmpty { return "products 为空" }
    var seen = Set<String>()
    for m in t.members {
      let n = m.name.trimmingCharacters(in: .whitespaces)
      if n.isEmpty || n.count > 40 { return "成员名异常" }
      if seen.contains(n) { return "成员重名：" + n }
      seen.insert(n)
      if let q = m.quota_remaining, q.isNaN || q < 0 || q > 100 { return "额度数值异常：" + n }
    }
    for pr in t.products ?? [] where pr.slug.isEmpty || pr.name.isEmpty { return "产品 slug/名称为空" }
    return nil
  }
  static func cached() -> (HQAlignTeam?, [String: HQAlignOverride]) {
    var team: HQAlignTeam? = nil
    if let d = UserDefaults.standard.data(forKey: cacheKey) {
      if let t = try? JSONDecoder().decode(HQAlignTeam.self, from: d), validate(t) == nil { team = t }
      else { UserDefaults.standard.removeObject(forKey: cacheKey) } // 毒缓存自清
    }
    var ov: [String: HQAlignOverride] = [:]
    if let d = UserDefaults.standard.data(forKey: overridesCacheKey),
       let o = try? JSONDecoder().decode(HQAlignOverrides.self, from: d) { ov = o.overrides }
    return (team, ov)
  }
  static func cachedHistory() -> [HQAlignHistory] {
    guard let d = UserDefaults.standard.data(forKey: overridesCacheKey),
          let o = try? JSONDecoder().decode(HQAlignOverrides.self, from: d) else { return [] }
    return o.history ?? []
  }
  static func cachedSpaces() -> ([String: HQSpaceOverride], [String: HQSpaceOverride]) {
    var sp: [String: HQSpaceOverride] = [:], ps: [String: HQSpaceOverride] = [:]
    if let d = UserDefaults.standard.data(forKey: spacesCacheKey),
       let r = try? JSONDecoder().decode(HQSpacesResp.self, from: d) { sp = r.spaces }
    if let d = UserDefaults.standard.data(forKey: pspacesCacheKey),
       let r = try? JSONDecoder().decode(HQProductSpacesResp.self, from: d) { ps = r.productSpaces }
    return (sp, ps)
  }
  struct FetchResult {
    var team: HQAlignTeam?; var overrides: [String: HQAlignOverride]?
    var history: [HQAlignHistory]?; var spaces: [String: HQSpaceOverride]?
    var pspaces: [String: HQSpaceOverride]?; var error: String = ""
  }
  // 后台刷新：各路并行，成功才更新对应缓存；失败保留现有显示并把原因带回明示。
  static func fetch(force: Bool = false) async -> FetchResult {
    async let team = fetchTeam(force: force)
    async let ov = fetchOverrides(force: force)
    async let sp = fetchSpaces(force: force)
    var r = FetchResult()
    let (t, terr) = await team; r.team = t; r.error = terr
    if let o = await ov { r.overrides = o.overrides; r.history = o.history ?? [] }
    let (a, b) = await sp; r.spaces = a; r.pspaces = b
    return r
  }
  private static func request(_ url: String, force: Bool) -> URLRequest? {
    guard let u = URL(string: url) else { return nil }
    var req = URLRequest(url: u); req.timeoutInterval = 20
    if force { req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData }
    else if let etag = UserDefaults.standard.string(forKey: "hq-etag-" + url) {
      req.setValue(etag, forHTTPHeaderField: "If-None-Match") // ETag 条件请求，304 不重下
    }
    let token = HQKeychain.get("hq-api-token")
    if !token.isEmpty { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
    return req
  }
  // 单路拉取：网络/5xx 自动重试一次（弱网），304 返回 .notModified 用缓存
  enum RawResult { case ok(Data); case notModified; case fail(String) }
  private static func raw(_ url: String, force: Bool) async -> RawResult {
    for attempt in 0...1 {
      guard let req = request(url, force: force) else { return .fail("地址错误") }
      do {
        let (d, r) = try await URLSession.shared.data(for: req)
        let http = r as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        if code == 304 { return .notModified }
        if code == 200 {
          if let etag = http?.value(forHTTPHeaderField: "ETag") {
            UserDefaults.standard.set(etag, forKey: "hq-etag-" + url)
          }
          return .ok(d)
        }
        if code >= 500 && attempt == 0 { try? await Task.sleep(nanoseconds: 800_000_000); continue }
        return .fail("HTTP \(code)")
      } catch {
        if attempt == 0 { try? await Task.sleep(nanoseconds: 800_000_000); continue }
        return .fail(error.localizedDescription)
      }
    }
    return .fail("拉取失败")
  }
  private static func fetchTeam(force: Bool) async -> (HQAlignTeam?, String) {
    switch await raw("https://dm.vi.gs/team.json", force: force) {
    case .notModified: return (cached().0, "")
    case .fail(let e): return (nil, e)
    case .ok(let d):
      guard let t = try? JSONDecoder().decode(HQAlignTeam.self, from: d) else {
        return (nil, "team.json 解析失败，已保留旧数据")
      }
      if let err = validate(t) { return (nil, "team.json 校验不合格（" + err + "），已保留旧数据") }
      UserDefaults.standard.set(d, forKey: cacheKey)
      return (t, "")
    }
  }
  private static func fetchOverrides(force: Bool) async -> HQAlignOverrides? {
    switch await raw("https://dm.vi.gs/api/products", force: force) {
    case .notModified:
      guard let d = UserDefaults.standard.data(forKey: overridesCacheKey) else { return nil }
      return try? JSONDecoder().decode(HQAlignOverrides.self, from: d)
    case .fail: return nil
    case .ok(let d):
      guard let o = try? JSONDecoder().decode(HQAlignOverrides.self, from: d),
            !o.overrides.isEmpty else { return nil } // 空覆盖层不毒化缓存
      UserDefaults.standard.set(d, forKey: overridesCacheKey)
      return o
    }
  }
  private static func fetchSpaces(force: Bool) async -> ([String: HQSpaceOverride]?, [String: HQSpaceOverride]?) {
    async let a = raw("https://dm.vi.gs/api/spaces", force: force)
    async let b = raw("https://dm.vi.gs/api/product-spaces", force: force)
    var sp: [String: HQSpaceOverride]? = nil, ps: [String: HQSpaceOverride]? = nil
    if case .ok(let d) = await a, let r = try? JSONDecoder().decode(HQSpacesResp.self, from: d),
       !r.spaces.isEmpty { sp = r.spaces; UserDefaults.standard.set(d, forKey: spacesCacheKey) }
    if case .ok(let d) = await b, let r = try? JSONDecoder().decode(HQProductSpacesResp.self, from: d) {
      ps = r.productSpaces; UserDefaults.standard.set(d, forKey: pspacesCacheKey)
    }
    return (sp, ps)
  }
}

// 六页签共享数据：HQHome 持有一份，各页签读同一份，切换不重拉、不丢状态。
@MainActor
final class HQAlignStore: ObservableObject {
  @Published var team: HQAlignTeam?
  @Published var overrides: [String: HQAlignOverride] = [:]
  @Published var history: [HQAlignHistory] = []
  @Published var spaces: [String: HQSpaceOverride] = [:]
  @Published var pspaces: [String: HQSpaceOverride] = [:]
  @Published var fromCache = false
  @Published var failed = false
  @Published var refreshing = false
  @Published var lastError = ""
  var lastFetchAt: Date? = nil
  init() {
    let (ct, cov) = HQAlignData.cached()
    team = ct; overrides = cov; fromCache = ct != nil
    history = HQAlignData.cachedHistory()
    let (sp, ps) = HQAlignData.cachedSpaces(); spaces = sp; pspaces = ps
  }
  @discardableResult
  func load(force: Bool = false) async -> Bool {
    guard !refreshing else { return team != nil }
    // 降频：非强制且 5 分钟内拉过直接用现有（回前台/切页签不反复打接口）
    if !force, let at = lastFetchAt, Date().timeIntervalSince(at) < 300, team != nil { return true }
    refreshing = true; failed = false
    let r = await HQAlignData.fetch(force: force)
    refreshing = false
    if let ov = r.overrides { overrides = ov }
    if let h = r.history { history = h }
    if let sp = r.spaces { spaces = sp }
    if let ps = r.pspaces { pspaces = ps }
    if let t = r.team {
      team = t; fromCache = false; failed = false; lastError = ""; lastFetchAt = Date()
      return true
    }
    lastError = r.error
    if team == nil { failed = true } else { fromCache = true }
    return false
  }
  // 头像/空间有效值（与安卓同口径）：接口登记覆盖层优先，team.json 兜底。
  // 覆盖层按 member 字段对成员名（安卓 spaceSlug 只覆盖 17 人，此处全员可对）。
  func spaceOverride(_ member: String) -> HQSpaceOverride? {
    let hits = spaces.values.filter { $0.member == member }
    return hits.first { !($0.avatarUrl ?? "").isEmpty } ?? hits.first
  }
  func effAvatar(_ m: HQAlignMember) -> String? {
    if let a = spaceOverride(m.name)?.avatarUrl, !a.isEmpty { return a }
    return m.avatar
  }
  func effSpace(_ m: HQAlignMember) -> String? {
    if let u = spaceOverride(m.name)?.spaceUrl, u.hasPrefix("http") { return u }
    return m.space
  }
  var lowQuota: [HQAlignMember] { (team?.members ?? []).filter { ($0.quota_remaining ?? 100) <= HQQuotaLevel.low } }
  var quotaAvg: Double? {
    let qs = (team?.members ?? []).compactMap { $0.quota_remaining }
    return qs.isEmpty ? nil : qs.reduce(0, +) / Double(qs.count)
  }
  var quotaMin: Double? { (team?.members ?? []).compactMap { $0.quota_remaining }.min() }
  // 与产品页同口径：已删入口（查码/分身等）不计入顶栏/大楼产品数，防两处数字对不上
  var visibleProductCount: Int {
    (team?.products ?? []).filter { !HQProductsTab.removedSlugs.contains($0.slug.lowercased()) }.count
  }
}

// 额度阈值单一口径：≤20 低额度、≤5 停接线（额度页/成员页/工作台/额度墙共用）
enum HQQuotaLevel { static let low: Double = 20; static let critical: Double = 5 }
// 时间解析单一口径（额度重置/更新年龄/超7天确认共用）
enum HQTimeParse {
  static func date(_ s: String?) -> Date? {
    guard let s, !s.isEmpty else { return nil }
    let fmts = ["yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX",
                "yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mmXXXXX",
                "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm:ss",
                "yyyy-MM-dd'T'HH:mm", "yyyy/MM/dd HH:mm", "yyyy-MM-dd"]
    for f in fmts {
      let df = DateFormatter(); df.dateFormat = f; df.locale = Locale(identifier: "en_US_POSIX")
      df.timeZone = TimeZone(identifier: "Pacific/Port_Moresby") ?? .current
      if let d = df.date(from: s) { return d }
    }
    return nil
  }
  static func ageBadge(_ s: String?) -> (String, Color)? {
    guard let d = date(s) else { return nil }
    let h = Date().timeIntervalSince(d) / 3600
    if h < 1 { return ("刚更新", .green) }
    if h < 24 { return ("\(Int(h))小时前", HQ_TEXT.opacity(0.55)) }
    return ("超24小时未更新", .orange)
  }
  static func countdown(_ s: String?) -> String {
    guard let d = date(s) else { return "" }
    let secs = d.timeIntervalSinceNow
    if secs < 0 { return "已到重置点" }
    if secs < 3600 { return "约\(max(1, Int(secs / 60)))分钟后重置" }
    if secs < 86400 { return "约\(Int(secs / 3600))小时后重置" }
    return "约\(Int(secs / 86400))天后重置"
  }
}

// ---------- 共用小件 ----------
func hqQuotaColor(_ q: Double?) -> Color {
  guard let q else { return HQ_TEXT.opacity(0.5) }
  return q <= HQQuotaLevel.critical ? .red : (q <= HQQuotaLevel.low ? .orange : HQ_GOLD)
}
func hqStale(_ s: String?) -> Bool {
  guard let s, !s.isEmpty else { return true }
  guard let d = HQTimeParse.date(s) else { return false }
  return Date().timeIntervalSince(d) > 86400
}
struct HQBadge: View {
  let text: String; var color: Color = HQ_GOLD
  var body: some View {
    Text(text).font(.system(size: 11 * HQ_FS(), weight: .bold)).foregroundColor(color)
      .padding(.horizontal, 8).padding(.vertical, 3)
      .background(color.opacity(0.16))
      .overlay(RoundedRectangle(cornerRadius: 8).stroke(color.opacity(0.55), lineWidth: 1))
      .cornerRadius(8)
  }
}
struct HQQuotaBar: View {
  let q: Double
  var body: some View {
    GeometryReader { g in
      ZStack(alignment: .leading) {
        RoundedRectangle(cornerRadius: 4).fill(HQ_TEXT.opacity(0.15)).frame(height: 7)
        RoundedRectangle(cornerRadius: 4).fill(hqQuotaColor(q))
          .frame(width: g.size.width * CGFloat(min(max(q, 0), 100)) / 100, height: 7)
      }
    }.frame(height: 7)
  }
}
// 头像/图标：内存缓存 + 降采样，长列表滚动不重下重解码（超过安卓机会项）
enum HQAvatarCache {
  static let cache = NSCache<NSString, UIImage>()
  // 地址归一：相对路径补 dm.vi.gs，纯文件名按 /avatars/ 口径；只认 https
  static func resolve(_ s: String) -> String? {
    let t = s.trimmingCharacters(in: .whitespaces)
    if t.hasPrefix("https://") { return t }
    if t.hasPrefix("http://") { return "https://" + String(t.dropFirst(7)) }
    if t.hasPrefix("/") { return "https://dm.vi.gs" + t }
    if !t.isEmpty && !t.contains(" ") { return "https://dm.vi.gs/avatars/" + t }
    return nil
  }
  private static func diskURL(_ s: String) -> URL? {
    guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
    let d = dir.appendingPathComponent("hq-avatars", isDirectory: true)
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    let hash = SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    return d.appendingPathComponent(hash + ".img")
  }
  static func load(_ s: String) async -> UIImage? {
    guard let resolved = resolve(s) else { return nil }
    if let c = cache.object(forKey: resolved as NSString) { return c }
    // 磁盘缓存（与安卓同口径：离线可用），坏文件删掉不毒化
    if let f = diskURL(resolved), let d = try? Data(contentsOf: f) {
      if let img = UIImage(data: d) { cache.setObject(img, forKey: resolved as NSString); return img }
      try? FileManager.default.removeItem(at: f)
    }
    guard let u = URL(string: resolved) else { return nil }
    var req = URLRequest(url: u); req.timeoutInterval = 15
    guard let (d, r) = try? await URLSession.shared.data(for: req),
          (r as? HTTPURLResponse)?.statusCode == 200,
          let img = UIImage(data: d) else { return nil } // SPA 兜底 HTML 解不出图，首字占位不假图
    let maxSide: CGFloat = 144
    var out = img
    if img.size.width > maxSide || img.size.height > maxSide {
      let scale = maxSide / max(img.size.width, img.size.height)
      let size = CGSize(width: img.size.width * scale, height: img.size.height * scale)
      out = UIGraphicsImageRenderer(size: size).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
    }
    cache.setObject(out, forKey: resolved as NSString)
    if let f = diskURL(resolved), let png = out.pngData() { try? png.write(to: f, options: .atomic) }
    return out
  }
}
struct HQAvatarView: View {
  let name: String; let urlString: String?
  var size: CGFloat = 46; var round: Bool = true
  @State private var img: UIImage?
  var body: some View {
    Group {
      if let img {
        Image(uiImage: img).resizable().scaledToFill()
      } else {
        Text(String(name.prefix(1))).font(.system(size: size * 0.42, weight: .bold))
          .foregroundColor(HQ_BG2).frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(LinearGradient(colors: [HQ_GOLD, Color(red: 0.65, green: 0.48, blue: 0.05)],
                                     startPoint: .top, endPoint: .bottom))
      }
    }
    .frame(width: size, height: size)
    .clipShape(round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: size * 0.24)))
    .task(id: urlString) {
      img = nil
      if let s = urlString, !s.isEmpty { img = await HQAvatarCache.load(s) }
    }
  }
}
extension View {
  func hqCard() -> some View {
    padding(14).frame(maxWidth: .infinity, alignment: .leading)
      .background(HQ_CARD).cornerRadius(14)
  }
}
func hqTitle(_ s: String) -> some View {
  Text(s).font(.system(size: 19 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT).padding(.top, 6)
}
func hqSmall(_ s: String, _ o: Double = 0.65) -> some View {
  Text(s).foregroundColor(HQ_TEXT.opacity(o)).font(.system(size: 12 * HQ_FS()))
}
// 各页签统一外壳：懒加载长列表 + 下拉刷新 + 无缓存失败重试
struct HQAlignTabShell<Content: View>: View {
  @ObservedObject var store: HQAlignStore
  @ViewBuilder var content: (HQAlignTeam) -> Content
  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        if let t = store.team {
          content(t)
        } else if store.failed {
          Text("数据拉取失败" + (store.lastError.isEmpty ? "" : "：" + store.lastError)).foregroundColor(.orange)
          hqSmall("检查网络后下拉或点重试；有缓存时会自动显示缓存，不会空白。")
          Button("重试") { Task { await store.load(force: true) } }.foregroundColor(HQ_ACCENT)
        } else {
          // 首装无缓存骨架屏：不空白、不假数据
          ForEach(0..<4, id: \.self) { _ in
            RoundedRectangle(cornerRadius: 14).fill(HQ_CARD).frame(height: 72)
          }
          HStack { Spacer(); ProgressView().tint(HQ_GOLD); Spacer() }.padding(.top, 8)
          hqSmall("首次打开正在拉取 team.json…")
        }
      }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(LinearGradient(colors: [HQ_BG1, HQ_BG2], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    .refreshable { await store.load(force: true) }
  }
}

// ---------- 顶栏：数据源卡 + 成员/产品/任务三统计卡（常驻） ----------
struct HQAlignHeader: View {
  @ObservedObject var store: HQAlignStore
  @Binding var tab: Int
  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 10) {
        if let icon = UIImage(named: "AppIcon") {
          Image(uiImage: icon).resizable().frame(width: 40, height: 40).cornerRadius(10)
        }
        VStack(alignment: .leading, spacing: 0) {
          Text("大明总部").font(.system(size: 21 * HQ_FS(), weight: .bold))
            .foregroundColor(Color(red: 0.965, green: 0.863, blue: 0.541))
          Text("DAMING HEADQUARTERS").font(.system(size: 9 * HQ_FS(), weight: .semibold))
            .foregroundColor(HQ_TEXT.opacity(0.55)).tracking(1.5)
        }
        Spacer()
        Text("v" + HQ_VERSION).font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.6))
        Button { Task { await store.load(force: true) } } label: {
          if store.refreshing { ProgressView().tint(HQ_ACCENT) }
          else { Text("⟳").font(.system(size: 20 * HQ_FS(), weight: .bold)).foregroundColor(HQ_ACCENT) }
        }.disabled(store.refreshing)
      }
      HStack(spacing: 6) {
        Circle().fill(store.team == nil ? Color.orange : (store.fromCache ? Color.orange : Color.green))
          .frame(width: 8, height: 8)
        Text(dataSourceText).font(.system(size: 12 * HQ_FS()))
          .foregroundColor(store.fromCache && store.team != nil ? .orange : HQ_TEXT.opacity(0.75))
          .lineLimit(1)
        Spacer()
      }
      .padding(.horizontal, 12).padding(.vertical, 7)
      .background(HQ_CARD).cornerRadius(10)
      HStack(spacing: 10) {
        statCard("成员", store.team.map { "\($0.members.count)" } ?? "—",
                 store.lowQuota.isEmpty ? "位姐妹" : "低额度 \(store.lowQuota.count) 人",
                 store.lowQuota.isEmpty ? HQ_TEXT.opacity(0.55) : .orange, 1)
        statCard("产品", store.team == nil ? "—" : "\(store.visibleProductCount)", "个产品",
                 HQ_TEXT.opacity(0.55), 3)
        statCard("任务", store.team.map { "\(($0.tasks ?? []).count)" } ?? "—", "件任务",
                 HQ_TEXT.opacity(0.55), 2)
      }
    }
    .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 10)
    .background(HQ_BG1)
  }
  var dataSourceText: String {
    guard let t = store.team else { return store.failed ? "数据源拉取失败" + (store.lastError.isEmpty ? "" : "：" + store.lastError) : "数据源 team.json 拉取中…" }
    let gen = t.generated_at.map { " · 生成 " + $0 } ?? ""
    if store.refreshing { return "数据源 team.json" + gen + " · 正在更新…" }
    return store.fromCache ? "⚠️ 弱网显示缓存 team.json" + gen : "在线 team.json" + gen
  }
  func statCard(_ label: String, _ value: String, _ sub: String, _ subColor: Color, _ target: Int) -> some View {
    Button { tab = target } label: {
      VStack(spacing: 1) {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
          Text(value).font(.system(size: 20 * HQ_FS(), weight: .bold)).foregroundColor(HQ_ACCENT)
          Text(label).font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
        }
        Text(sub).font(.system(size: 11 * HQ_FS())).foregroundColor(subColor)
      }.frame(maxWidth: .infinity).padding(.vertical, 8)
       .background(tab == target ? HQ_GOLD.opacity(0.22) : HQ_CARD)
       .overlay(RoundedRectangle(cornerRadius: 12).stroke(HQ_GOLD.opacity(tab == target ? 0.8 : 0.3), lineWidth: 1))
       .cornerRadius(12)
    }.buttonStyle(.plain)
  }
}

// ---------- 大楼页：夜景大楼 + 楼层标签（点楼层进对应页签） ----------
struct HQBuildingView: View {
  @ObservedObject var store: HQAlignStore
  @Binding var tab: Int
  @AppStorage("hq-3d-building") private var use3D = true
  @State private var rot: Double = -16
  @State private var showOwner = false
  var floors: [(Int, String, String, Int)] {
    let t = store.team
    let quotaSub: String
    if let avg = store.quotaAvg, let min = store.quotaMin {
      quotaSub = String(format: "平均 %.0f%% · 最低 %.0f%%", avg, min)
    } else { quotaSub = "额度未报" }
    return [(4, "4F 成员", t.map { "\($0.members.count) 位姐妹" } ?? "—", 1),
            (3, "3F 任务", t.map { "\(($0.tasks ?? []).count) 件" } ?? "—", 2),
            (2, "2F 产品", t == nil ? "—" : "\(store.visibleProductCount) 个产品", 3),
            (1, "1F 额度", quotaSub, 4)]
  }
  var body: some View {
    VStack(spacing: 10) {
      if use3D { scene } else { flatFloors }
      Button { showOwner = true } label: {
        HStack {
          Text("👑 主人办公室").font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(HQ_BG2)
          Spacer()
          Text("点进").font(.system(size: 13 * HQ_FS())).foregroundColor(HQ_BG2)
        }.padding(.horizontal, 16).padding(.vertical, 12)
         .background(LinearGradient(colors: [HQ_GOLD, Color(red: 0.65, green: 0.48, blue: 0.05)],
                                    startPoint: .leading, endPoint: .trailing))
         .cornerRadius(14)
      }
    }
    .sheet(isPresented: $showOwner) { ownerOffice() }
  }
  var scene: some View {
    HStack(spacing: 10) {
      ZStack {
        LinearGradient(colors: [Color(red: 0.05, green: 0.10, blue: 0.28), HQ_DARK],
                       startPoint: .top, endPoint: .bottom)
        stars
        moon
        skyline
        buildingBody
          .rotation3DEffect(.degrees(rot), axis: (x: 0.18, y: 1, z: 0), perspective: 0.55)
      }
      .frame(maxWidth: .infinity).frame(height: 296)
      .cornerRadius(16)
      .overlay(RoundedRectangle(cornerRadius: 16).stroke(HQ_GOLD.opacity(0.4), lineWidth: 1))
      .gesture(DragGesture(minimumDistance: 14).onChanged { v in
        rot = min(8, max(-38, -16 + Double(v.translation.width) / 4))
      })
      VStack(spacing: 8) {
        ForEach(floors, id: \.0) { f in
          Button { tab = f.3 } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(f.1).font(.system(size: 15 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
              Text(f.2).font(.system(size: 11 * HQ_FS()))
                .foregroundColor(f.0 == 1 && (store.quotaMin ?? 100) <= HQQuotaLevel.low ? .orange : HQ_TEXT.opacity(0.65))
                .lineLimit(2)
            }.frame(maxWidth: .infinity, alignment: .leading)
             .padding(.horizontal, 10).padding(.vertical, 9)
             .background(HQ_CARD)
             .overlay(RoundedRectangle(cornerRadius: 10).stroke(HQ_GOLD.opacity(0.45), lineWidth: 1))
             .cornerRadius(10)
          }.buttonStyle(.plain)
        }
        hqSmall("拖动旋转 · 点楼层进入", 0.45)
      }.frame(width: 112)
    }
  }
  static let starPoints: [(Double, Double)] = (0..<70).map { i in
    ((sin(Double(i) * 12.9898) * 43758.5453).truncatingRemainder(dividingBy: 1),
     (sin(Double(i) * 78.233) * 12543.21).truncatingRemainder(dividingBy: 1))
  }
  var stars: some View {
    GeometryReader { g in
      ForEach(0..<70, id: \.self) { i in
        let x = Self.starPoints[i].0
        let y = Self.starPoints[i].1
        Circle().fill(Color.white.opacity(0.35 + 0.6 * abs(x)))
          .frame(width: i % 7 == 0 ? 2.4 : 1.4, height: i % 7 == 0 ? 2.4 : 1.4)
          .position(x: CGFloat(abs(x)) * g.size.width, y: CGFloat(abs(y)) * g.size.height * 0.72)
      }
    }
  }
  var moon: some View {
    ZStack {
      Circle().fill(Color(red: 0.98, green: 0.93, blue: 0.72)).frame(width: 34, height: 34)
        .shadow(color: Color.yellow.opacity(0.55), radius: 12)
      Circle().fill(Color(red: 0.06, green: 0.11, blue: 0.29)).frame(width: 30, height: 30)
        .offset(x: 11, y: -5)
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(16)
  }
  var skyline: some View {
    GeometryReader { g in
      HStack(alignment: .bottom, spacing: 6) {
        ForEach(0..<9, id: \.self) { i in
          Rectangle().fill(Color.black.opacity(0.45))
            .frame(width: g.size.width / 11, height: 34 + CGFloat((i * 37) % 52))
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
  }
  var buildingBody: some View {
    VStack(spacing: 0) {
      // 红旗 + 金顶
      ZStack(alignment: .bottomLeading) {
        Rectangle().fill(Color.white.opacity(0.85)).frame(width: 2, height: 34)
        Path { p in
          p.move(to: CGPoint(x: 2, y: 2)); p.addLine(to: CGPoint(x: 26, y: 8)); p.addLine(to: CGPoint(x: 2, y: 15)); p.closeSubpath()
        }.fill(Color.red)
      }.frame(width: 28, height: 34)
      Path { p in
        p.move(to: CGPoint(x: 0, y: 16)); p.addLine(to: CGPoint(x: 26, y: 0))
        p.addLine(to: CGPoint(x: 128, y: 0)); p.addLine(to: CGPoint(x: 104, y: 16)); p.closeSubpath()
      }.fill(LinearGradient(colors: [HQ_GOLD, Color(red: 0.65, green: 0.48, blue: 0.05)],
                            startPoint: .leading, endPoint: .trailing))
        .frame(width: 128, height: 16)
      HStack(spacing: 0) {
        // 正面
        VStack(spacing: 7) {
          ForEach(0..<8, id: \.self) { r in
            HStack(spacing: 7) {
              ForEach(0..<4, id: \.self) { c in
                RoundedRectangle(cornerRadius: 2)
                  .fill((r * 4 + c) % 5 == 2 ? Color.white.opacity(0.14)
                        : Color(red: 1, green: 0.85, blue: 0.45).opacity(0.95))
                  .frame(width: 15, height: 11)
              }
            }
          }
          RoundedRectangle(cornerRadius: 3).fill(HQ_GOLD.opacity(0.9)).frame(width: 30, height: 22)
        }
        .padding(.vertical, 12).frame(width: 104)
        .background(LinearGradient(colors: [Color(red: 0.13, green: 0.24, blue: 0.52), HQ_DARK],
                                   startPoint: .top, endPoint: .bottom))
        // 侧面（等距斜面）
        VStack(spacing: 7) {
          ForEach(0..<8, id: \.self) { r in
            HStack(spacing: 6) {
              ForEach(0..<2, id: \.self) { c in
                RoundedRectangle(cornerRadius: 2)
                  .fill((r * 2 + c) % 4 == 1 ? Color.white.opacity(0.10)
                        : Color(red: 1, green: 0.80, blue: 0.38).opacity(0.75))
                  .frame(width: 11, height: 11)
              }
            }
          }
          Spacer().frame(height: 22)
        }
        .padding(.vertical, 12).frame(width: 24)
        .background(LinearGradient(colors: [Color(red: 0.07, green: 0.14, blue: 0.34), Color.black.opacity(0.6)],
                                   startPoint: .top, endPoint: .bottom))
      }
      .overlay(RoundedRectangle(cornerRadius: 4).stroke(HQ_GOLD.opacity(0.5), lineWidth: 1))
      Text("🏢 大明总部大楼").font(.system(size: 12 * HQ_FS(), weight: .semibold))
        .foregroundColor(HQ_ACCENT).padding(.top, 7)
    }.padding(.top, 26)
  }
  var flatFloors: some View {
    VStack(spacing: 8) {
      ForEach(floors, id: \.0) { f in
        Button { tab = f.3 } label: {
          HStack {
            Text(f.1).font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
            Spacer()
            Text(f.2).font(.system(size: 13 * HQ_FS()))
              .foregroundColor(f.0 == 1 && (store.quotaMin ?? 100) <= HQQuotaLevel.low ? .orange : HQ_TEXT.opacity(0.65))
            Text("›").foregroundColor(HQ_ACCENT)
          }.padding(.horizontal, 16).frame(height: 52)
           .background(LinearGradient(colors: [HQ_NAVY, HQ_DARK], startPoint: .top, endPoint: .bottom))
           .overlay(RoundedRectangle(cornerRadius: 10).stroke(HQ_GOLD.opacity(0.5), lineWidth: 1))
           .cornerRadius(10)
        }.buttonStyle(.plain)
      }
    }
  }
  func ownerOffice() -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Text("👑 主人办公室").font(.system(size: 26 * HQ_FS(), weight: .bold))
        Text("徐维明（大明 · Peter）· 巴布亚新几内亚韦瓦克").foregroundColor(.secondary)
        if let img = HQPhotoCache.thumb("group5-wide", maxWidth: 900) {
          Image(uiImage: img).resizable().scaledToFill().frame(height: 190).clipped().cornerRadius(16)
        }
        Text("办公室概览").font(.system(size: 18 * HQ_FS(), weight: .bold))
        if let t = store.team {
          Text("姐妹 \(t.members.count) 位 · 产品 \(store.visibleProductCount) 个 · 任务 \((t.tasks ?? []).count) 件")
          let low = store.lowQuota
          Text(low.isEmpty ? "额度：全员高于\(Int(HQQuotaLevel.low))%"
               : "额度告警：" + low.map { "\($0.name) \(Int($0.quota_remaining ?? 0))%" }.joined(separator: "、"))
            .foregroundColor(low.isEmpty ? .primary : .orange)
          ForEach(Array(t.announcements.prefix(2).enumerated()), id: \.offset) { _, a in
            Text("📣 " + a.text).font(.system(size: 14 * HQ_FS()))
          }
        }
        Text("快捷入口").font(.system(size: 18 * HQ_FS(), weight: .bold))
        Text("智仓管家 · 油管家 · 降雨量 · 提醒任务 · 集装箱到货 · 今日工作台都在大楼页下方，点产品直达。")
          .foregroundColor(.secondary)
        Button("关闭") { showOwner = false }.font(.system(size: 16 * HQ_FS(), weight: .semibold))
        Spacer()
      }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
    }
  }
}

// ---------- 姐妹互联：dm.vi.gs 发布页下方 4 张姐妹大合照（远程 webp） ----------
// 来源（2027-01-01 线上实查发布页引用）：https://dm.vi.gs/group/group3-team.webp
// /group5-wide.webp /group1-horizontal.webp /group2-vertical.webp（页内顺序）。
// 远程图内存缓存+降采样（缩略 720 / 大图 1600），弱网先显包内同名 jpg 占位
// 不卡列表，远程到图后替换（发布页换图 App 跟着换）；点击看大图可双指缩放。
enum HQRemoteImageCache {
  static let cache = NSCache<NSString, UIImage>()
  static func load(_ s: String, maxSide: CGFloat) async -> UIImage? {
    let key = "\(s)@\(Int(maxSide))" as NSString
    if let c = cache.object(forKey: key) { return c }
    guard let u = URL(string: s), u.scheme == "https" else { return nil }
    var req = URLRequest(url: u); req.timeoutInterval = 20
    req.cachePolicy = .returnCacheDataElseLoad
    guard let (d, r) = try? await URLSession.shared.data(for: req),
          (r as? HTTPURLResponse)?.statusCode == 200,
          let img = UIImage(data: d) else { return nil }
    var out = img
    if img.size.width > maxSide || img.size.height > maxSide {
      let scale = maxSide / max(img.size.width, img.size.height)
      let size = CGSize(width: img.size.width * scale, height: img.size.height * scale)
      out = UIGraphicsImageRenderer(size: size).image { _ in
        img.draw(in: CGRect(origin: .zero, size: size))
      }
    }
    cache.setObject(out, forKey: key)
    return out
  }
}
struct HQGroupPhoto: Identifiable {
  let id: String; let suffix: String
  var remoteURL: String? = nil
  var url: String { remoteURL ?? "https://dm.vi.gs/group/\(id).webp" }
  // 标题人数按 team.json 成员数动态生成，不写死（现 27 人，照片为早期合照）
  func title(memberCount: Int) -> String {
    (memberCount > 0 ? "\(memberCount)姐妹合照" : "姐妹合照") + suffix
  }
}

// ---------- 27 姐妹大合照两版横屏（首页显眼位，点开大图）----------
// 原图待晴晴直链到位后上传 dm.vi.gs/group/group27-wide-a.webp 与
// group27-wide-b.webp 即自动显示；到位前回退现有横屏合照占位不空白。

// 合照远程清单：换图/加图只换 dm.vi.gs 服务端文件与 manifest，App 免发版。
// 清单 https://dm.vi.gs/group/manifest.json 格式：
// {"version":1,"photos":[{"id":"group27-wide-a","title":"横屏一","url":"https://dm.vi.gs/group/group27-wide-a.webp","hero":true}]}
// hero=true 的前两张进首页显眼位，全部进姐妹互联横滑；拉取失败/清单缺失回退包内默认清单。
enum HQGroupPhotoManifest {
  static let manifestURL = "https://dm.vi.gs/group/manifest.json"
  struct Item: Decodable { let id: String; let title: String?; let url: String?; let hero: Bool? }
  struct Doc: Decodable { let version: Int?; let photos: [Item] }
  static func load() async -> [HQGroupPhoto]? {
    guard let u = URL(string: manifestURL) else { return nil }
    var req = URLRequest(url: u); req.timeoutInterval = 15
    req.cachePolicy = .reloadIgnoringLocalCacheData
    guard let (d, r) = try? await URLSession.shared.data(for: req),
          (r as? HTTPURLResponse)?.statusCode == 200,
          let doc = try? JSONDecoder().decode(Doc.self, from: d),
          !doc.photos.isEmpty else { return nil }
    let photos = doc.photos.compactMap { it -> HQGroupPhoto? in
      guard !it.id.isEmpty else { return nil }
      if let url = it.url, !(url.hasPrefix("https://dm.vi.gs/")) { return nil }
      return HQGroupPhoto(id: it.id, suffix: it.title ?? "", remoteURL: it.url)
    }
    return photos.isEmpty ? nil : photos
  }
}
struct HQGroupPhotoHeroSection: View {
  var memberCount: Int = 0
  static let photos = [
    HQGroupPhoto(id: "group27-wide-a", suffix: "横屏一"),
    HQGroupPhoto(id: "group27-wide-b", suffix: "横屏二"),
  ]
  static let fallbacks = ["group5-wide", "group1-horizontal"]
  @State private var viewing: HQGroupPhoto?
  @State private var photos: [HQGroupPhoto] = HQGroupPhotoHeroSection.photos
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      hqTitle((memberCount > 0 ? "\(memberCount)姐妹大合照" : "姐妹大合照"))
      hqSmall("两版横屏合照，点图看大图", 0.55)
      ForEach(Array(photos.enumerated()), id: \.element.id) { idx, ph in
        Button { viewing = ph } label: {
          HQGroupPhotoHeroThumb(photo: ph, fallbackId: Self.fallbacks[min(idx, Self.fallbacks.count - 1)], memberCount: memberCount)
        }.buttonStyle(.plain)
      }
    }
    .fullScreenCover(item: $viewing) { ph in HQGroupPhotoViewer(photo: ph, memberCount: memberCount) }
    .task { if let m = await HQGroupPhotoManifest.load() { photos = Array(m.prefix(2)) } }
  }
}
struct HQGroupPhotoHeroThumb: View {
  let photo: HQGroupPhoto; let fallbackId: String; var memberCount: Int = 0
  @State private var img: UIImage?
  var body: some View {
    ZStack {
      if let img {
        Image(uiImage: img).resizable().scaledToFill()
      } else if let local = HQPhotoCache.thumb(fallbackId, maxWidth: 960) {
        Image(uiImage: local).resizable().scaledToFill()
      } else {
        HQ_CARD; ProgressView().tint(HQ_GOLD)
      }
    }
    .frame(maxWidth: .infinity).frame(height: 210).clipped().cornerRadius(18)
    .overlay(alignment: .bottomLeading) {
      Text(photo.title(memberCount: memberCount)).font(.system(size: 13 * HQ_FS(), weight: .semibold))
        .foregroundColor(.white).padding(.horizontal, 10).padding(.vertical, 5)
        .background(Color.black.opacity(0.45)).cornerRadius(10).padding(10)
    }
    .task(id: photo.id) {
      img = await HQRemoteImageCache.load(photo.url, maxSide: 1280)
      if img == nil { img = await HQRemoteImageCache.load("https://dm.vi.gs/group/\(fallbackId).webp", maxSide: 1280) }
    }
  }
}
struct HQGroupPhotosSection: View {
  var memberCount: Int = 0
  static let photos = [
    HQGroupPhoto(id: "group3-team", suffix: "一"),
    HQGroupPhoto(id: "group5-wide", suffix: "二"),
    HQGroupPhoto(id: "group1-horizontal", suffix: "三"),
    HQGroupPhoto(id: "group2-vertical", suffix: "四"),
  ]
  @State private var viewing: HQGroupPhoto?
  @State private var photos: [HQGroupPhoto] = HQGroupPhotosSection.photos
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      hqTitle("姐妹互联")
      hqSmall("姐妹大合照（与 dm.vi.gs 发布页同源，点图看大图）", 0.55)
      ScrollView(.horizontal, showsIndicators: false) {
        LazyHStack(spacing: 12) {
          ForEach(photos) { ph in
            Button { viewing = ph } label: { HQGroupPhotoThumb(photo: ph, memberCount: memberCount) }
              .buttonStyle(.plain)
          }
        }
      }
    }
    .fullScreenCover(item: $viewing) { ph in HQGroupPhotoViewer(photo: ph, memberCount: memberCount) }
    .task { if let m = await HQGroupPhotoManifest.load() { photos = m } }
  }
}
struct HQGroupPhotoThumb: View {
  let photo: HQGroupPhoto; var memberCount: Int = 0
  @State private var img: UIImage?
  var body: some View {
    ZStack {
      if let img {
        Image(uiImage: img).resizable().scaledToFill()
      } else if let local = HQPhotoCache.thumb(photo.id, maxWidth: 640) {
        // 弱网占位：包内同名图先显，远程 webp 到图后替换
        Image(uiImage: local).resizable().scaledToFill()
      } else {
        HQ_CARD
        ProgressView().tint(HQ_GOLD)
      }
    }
    .frame(width: 300, height: 190).clipped().cornerRadius(16)
    .overlay(alignment: .bottomLeading) {
      Text(photo.title(memberCount: memberCount)).font(.system(size: 12 * HQ_FS(), weight: .semibold))
        .foregroundColor(.white).padding(.horizontal, 10).padding(.vertical, 5)
        .background(Color.black.opacity(0.45)).cornerRadius(10).padding(10)
    }
    .task(id: photo.id) { img = await HQRemoteImageCache.load(photo.url, maxSide: 720) }
  }
}
struct HQGroupPhotoViewer: View {
  let photo: HQGroupPhoto; var memberCount: Int = 0
  @Environment(\.dismiss) var dismiss
  @State private var img: UIImage?
  @State private var scale: CGFloat = 1
  @State private var lastScale: CGFloat = 1
  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()
      Group {
        if let img {
          Image(uiImage: img).resizable().scaledToFit()
        } else if let local = HQPhotoCache.thumb(photo.id, maxWidth: 1200) {
          Image(uiImage: local).resizable().scaledToFit()
        } else {
          ProgressView().tint(.white)
        }
      }
      .scaleEffect(scale)
      .gesture(MagnificationGesture()
        .onChanged { scale = min(4, max(1, lastScale * $0)) }
        .onEnded { _ in lastScale = scale })
      .onTapGesture(count: 2) {
        withAnimation { scale = scale > 1 ? 1 : 2; lastScale = scale }
      }
      VStack {
        HStack {
          Button("‹ 返回") { dismiss() }.foregroundColor(.white)
            .font(.system(size: 16 * HQ_FS(), weight: .semibold))
          Spacer()
          Text(photo.title(memberCount: memberCount)).foregroundColor(.white)
            .font(.system(size: 15 * HQ_FS(), weight: .semibold))
          Spacer()
          Text("双指缩放").foregroundColor(.white.opacity(0.6))
            .font(.system(size: 12 * HQ_FS()))
        }.padding(16)
        Spacer()
      }
    }
    .task(id: photo.id) { img = await HQRemoteImageCache.load(photo.url, maxSide: 1600) }
  }
}

// ---------- 成员页：成员墙（字段顺序照安卓，无工位网格重复） ----------
struct HQMembersTab: View {
  @ObservedObject var store: HQAlignStore
  var onOpen: (HQProduct) -> Void
  @State private var query = ""
  var body: some View {
    HQAlignTabShell(store: store) { t in
      HQGroupPhotosSection(memberCount: t.members.count)
      hqTitle("成员（\(t.members.count) 位）")
      hqSmall("头像已登记 \(t.members.filter { !(store.effAvatar($0) ?? "").isEmpty }.count) 位 · 接口登记优先，team.json 兜底", 0.5)
      TextField("搜索成员/角色", text: $query)
        .padding(12).background(Color.white.opacity(0.1)).cornerRadius(12).foregroundColor(HQ_TEXT)
      let list = t.members.filter {
        query.isEmpty || $0.name.contains(query) || ($0.role ?? "").contains(query)
      }
      if list.isEmpty { hqSmall("没有匹配的成员") }
      ForEach(list) { m in memberCard(m) }
    }
  }
  func memberCard(_ m: HQAlignMember) -> some View {
    Button {
      if let s = store.effSpace(m), s.hasPrefix("http") {
        onOpen(HQProduct(id: m.name, name: m.name + "空间", icon: "🌸", kind: "web", url: s, note: ""))
      }
    } label: {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 12) {
          HQAvatarView(name: m.name, urlString: store.effAvatar(m))
          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
              Text(m.name).foregroundColor(HQ_TEXT).font(.system(size: 16 * HQ_FS(), weight: .semibold))
              if let r = m.role, !r.isEmpty { HQBadge(text: r) }
            }
            if let s = store.effSpace(m), !s.isEmpty {
              hqSmall(s.hasPrefix("http") ? s : "空间 " + s)
            } else { hqSmall("空间待登记", 0.45) }
            // 成员卡照安卓字段不显邮箱（防截图外泄，邮箱在切号槽位里）
          }
          Spacer()
          VStack(alignment: .trailing, spacing: 2) {
            Text(m.quota_remaining.map { String(format: "剩 %.0f%%", $0) } ?? "未报")
              .foregroundColor(hqQuotaColor(m.quota_remaining))
              .font(.system(size: 17 * HQ_FS(), weight: .bold))
            if let r = m.reset_at { hqSmall("重置 " + r) }
          }
        }
        if let q = m.quota_remaining { HQQuotaBar(q: q) }
        HStack(spacing: 10) {
          if let x = m.extra, !x.isEmpty { hqSmall("额外池 " + x) }
          if let u = m.updated_at {
            hqSmall("更新 " + u, hqStale(u) ? 0.4 : 0.6)
            if let b = HQTimeParse.ageBadge(u) { HQBadge(text: b.0, color: b.1) }
          }
          Spacer()
          if (store.effSpace(m) ?? "").hasPrefix("http") { hqSmall("点进空间 ›", 0.5) }
        }
      }.hqCard()
    }.buttonStyle(.plain)
    .disabled(!((store.effSpace(m) ?? "").hasPrefix("http")))
  }
}

// ---------- 任务页：状态徽章 + 超24小时标注 ----------
struct HQTasksTab: View {
  @ObservedObject var store: HQAlignStore
  @State private var filter = "全部"
  // 任务占用锁（与安卓同口径：长按标记/取消，带时间戳，只存本机 lock:<id>）
  @State private var locks: [String: String] = [:]
  func loadLocks() {
    var out: [String: String] = [:]
    for (k, v) in UserDefaults.standard.dictionaryRepresentation() where k.hasPrefix("hq-task-lock-") {
      if let t = v as? String { out[String(k.dropFirst("hq-task-lock-".count))] = t }
    }
    locks = out
  }
  func toggleLock(_ tk: HQAlignTask) {
    let key = "hq-task-lock-" + tk.id
    if locks[tk.id] != nil {
      UserDefaults.standard.removeObject(forKey: key); locks[tk.id] = nil
    } else {
      let df = DateFormatter(); df.dateFormat = "MM-dd HH:mm"
      let label = df.string(from: Date())
      UserDefaults.standard.set(label, forKey: key); locks[tk.id] = label
    }
  }
  func statusColor(_ s: String?) -> Color {
    let v = s ?? ""
    if v.contains("完成") || v.contains("已交") { return .green }
    if v.contains("阻塞") || v.contains("暂停") || v.contains("异常") { return .red }
    if v.contains("进行") { return HQ_GOLD }
    return .orange
  }
  func match(_ tk: HQAlignTask) -> Bool {
    let v = tk.status ?? ""
    switch filter {
    case "进行中": return v.contains("进行")
    case "待办": return !v.contains("进行") && !v.contains("完成") && !v.contains("已交")
    case "已完成": return v.contains("完成") || v.contains("已交")
    default: return true
    }
  }
  var body: some View {
    HQAlignTabShell(store: store) { t in
      let all = t.tasks ?? []
      hqTitle("任务（\(all.count) 件）")
      hqSmall("长按任务标记/取消本机占用锁（带时间戳，只存本机）", 0.5)
      HStack(spacing: 8) {
        ForEach(["全部", "进行中", "待办", "已完成"], id: \.self) { f in
          Button(f) { filter = f }
            .font(.system(size: 13 * HQ_FS(), weight: filter == f ? .bold : .regular))
            .foregroundColor(filter == f ? HQ_BG2 : HQ_TEXT)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(filter == f ? HQ_GOLD : HQ_CARD).cornerRadius(16)
        }
      }
      let list = all.filter { match($0) }
      if list.isEmpty { hqSmall(all.isEmpty ? "暂无任务" : "这个状态下暂无任务") }
      ForEach(list) { tk in
        let stale = hqStale(tk.updated_at)
        VStack(alignment: .leading, spacing: 6) {
          HStack(alignment: .top, spacing: 8) {
            Text(tk.title).foregroundColor(HQ_TEXT.opacity(stale ? 0.75 : 1))
              .font(.system(size: 15 * HQ_FS(), weight: .semibold))
            Spacer()
            HQBadge(text: (tk.status?.isEmpty == false) ? tk.status! : "待办",
                    color: statusColor(tk.status))
          }
          hqSmall("负责人 \(tk.owner ?? "-")")
          HStack(spacing: 8) {
            hqSmall("来源 \(tk.source ?? "-") · 更新 \(tk.updated_at ?? "-")", stale ? 0.45 : 0.65)
            if stale { HQBadge(text: "超24小时未更新", color: .orange) }
          }
          if let lock = locks[tk.id] {
            Text("🔒 本机占用标记：" + lock).foregroundColor(HQ_ACCENT)
              .font(.system(size: 12 * HQ_FS(), weight: .semibold))
          }
        }.hqCard()
        .contextMenu {
          Button(locks[tk.id] != nil ? "取消占用标记" : "标记占用（本机）") { toggleLock(tk) }
        }
      }
    }
    .onAppear { loadLocks() }
  }
}

// ---------- 产品页：状态统计卡 + 图标/版本/状态徽章 + 点卡直达原生模块 ----------
struct HQProductsTab: View {
  @ObservedObject var store: HQAlignStore
  var onOpen: (HQProduct) -> Void
  @State private var query = ""
  @State private var filter = "全部"
  @State private var favs: [String] = UserDefaults.standard.stringArray(forKey: "hq-align-favs") ?? []
  @State private var detail: HQAlignProduct?
  // 署名 PIN 编辑（与安卓同口径）：字段/状态/乐观锁基准
  @State private var editName = ""; @State private var editVer = ""
  @State private var editNote = ""; @State private var editStatus = ""
  @State private var editUrl = ""; @State private var editPin = ""
  @State private var editMsg = ""; @State private var editBusy = false
  @State private var editConflict = false; @State private var editExpected = ""

  // 有效值单一口径（与安卓 effField 一致）：覆盖层非空优先，team.json 兜底；
  // 备注/状态/版本不再双口径（覆盖层空字符串不遮住 team.json 的值）
  func eff(_ p: HQAlignProduct, _ ov: String?, _ base: String?) -> String {
    if let ov, !ov.trimmingCharacters(in: .whitespaces).isEmpty { return ov }
    return base ?? ""
  }
  func versionOf(_ p: HQAlignProduct) -> String {
    let v = eff(p, store.overrides[p.slug]?.version, p.version)
    return v.isEmpty ? "-" : v
  }
  // 版本显示与安卓 fmtVersion 一致：纯数字点分加 v，日期/文字原样，已带 v 不重复
  func fmtVersion(_ v: String) -> String {
    let t = v.trimmingCharacters(in: .whitespaces)
    if t.isEmpty || t == "-" { return "—" }
    if (t.hasPrefix("v") || t.hasPrefix("V")), t.count > 1, t.dropFirst().first?.isNumber == true { return t }
    if t.range(of: "^[0-9]+(\\.[0-9]+)+$", options: .regularExpression) != nil { return "v" + t }
    return t
  }
  func statusOf(_ p: HQAlignProduct) -> String { eff(p, store.overrides[p.slug]?.status, p.status) }
  func noteOf(_ p: HQAlignProduct) -> String { eff(p, store.overrides[p.slug]?.note, p.note) }
  func releaseOf(_ p: HQAlignProduct) -> String { eff(p, store.overrides[p.slug]?.releaseUrl, nil) }
  func confirmTime(_ p: HQAlignProduct) -> String {
    let c = eff(p, store.overrides[p.slug]?.checkedAt, p.checkedAt)
    return c.isEmpty ? (store.overrides[p.slug]?.updatedAt ?? "") : c
  }
  func isUnconfirmed(_ p: HQAlignProduct) -> Bool {
    guard let d = HQTimeParse.date(confirmTime(p)) else { return true }
    return Date().timeIntervalSince(d) > 7 * 86400
  }
  // logo 本地兜底：team.json logo 是文件名（如 zhicang.png），远程无此真地址
  // （dm.vi.gs/logos/* 实查回 SPA HTML），按 slug 对本地包内图，与安卓打包 logo 同口径
  static let slugLogo = ["zhicang": "ZCIcon", "fuel": "FUIcon", "zhicang-sales": "logo-ku",
    "search-station": "logo-so", "jiakangji": "logo-jk", "ai-companion": "logo-bl",
    "lingkong": "logo-lk", "daming-fenshen": "logo-fs", "xiaozhangben": "logo-zb",
    "mixia": "logo-mx", "daming-hq": "logo-dh", "duanju": "logo-dj", "daming-mail": "logo-m",
    "daming-tools": "logo-tools", "personal-records": "logo-records", "chama": "logo-chama",
    "daming-muse": "logo-muse", "kuaiyi": "logo-fy", "damingnav": "logo-dh"]
  func localLogo(_ p: HQAlignProduct) -> UIImage? {
    if let n = Self.slugLogo[p.slug.lowercased()], let img = UIImage(named: n) { return img }
    if let native = nativeProduct(p), let img = UIImage(named: HQ_LOGO[native.id] ?? "") { return img }
    return nil
  }
  func hasLogo(_ p: HQAlignProduct) -> Bool {
    localLogo(p) != nil || (p.logo?.hasPrefix("https://") ?? false)
  }
  func signerText(_ p: HQAlignProduct) -> String {
    if let s = store.overrides[p.slug]?.signers, !s.isEmpty {
      return s.sorted { ($0.value.updatedAt ?? "") > ($1.value.updatedAt ?? "") }
        .map { "\($0.key) \(fmtVersion($0.value.version ?? ""))" }.joined(separator: "、")
    }
    let by = eff(p, store.overrides[p.slug]?.updatedBy, p.updatedBy)
    return by.isEmpty ? "待补" : by
  }
  // team.json 产品 → 本机原生模块匹配：slug / 名称 / 域名三路，命中点卡直达原生（超过安卓先详情再网页）
  // 原生匹配结果缓存：长列表重绘不反复全表扫描
  static var nativeCache: [String: HQProduct?] = [:]
  func nativeProduct(_ p: HQAlignProduct) -> HQProduct? {
    let cacheKey = p.slug + "|" + p.name + "|" + (p.domain ?? "")
    if let hit = Self.nativeCache[cacheKey] { return hit }
    let result = nativeProductUncached(p)
    Self.nativeCache[cacheKey] = result
    return result
  }
  func nativeProductUncached(_ p: HQAlignProduct) -> HQProduct? {
    let all = HQ_SECTIONS.flatMap { $0.items }
    if let hit = all.first(where: { $0.id == p.slug.lowercased() }) { return hit }
    if let hit = all.first(where: { $0.name == p.name }) { return hit }
    if let d = p.domain, !d.isEmpty {
      let host = URL(string: d.contains("://") ? d : "https://" + d)?.host ?? d
      if let hit = all.first(where: { URL(string: $0.url)?.host == host }) { return hit }
    }
    return all.filter { p.name.contains($0.name) || $0.name.contains(p.name) }
      .sorted { $0.name.count > $1.name.count }.first
  }
  func openProduct(_ p: HQAlignProduct) {
    if let n = nativeProduct(p) { onOpen(n); return }
    if let d = p.domain, d.contains(".") {
      onOpen(HQProduct(id: p.slug, name: p.name, icon: "🌐", kind: "web",
                       url: d.contains("://") ? d : "https://" + d, note: ""))
      return
    }
    detail = p
  }
  // 已删入口不从服务端清单复活：大明分身/独立查码（查码在邮箱大师内）
  static let removedSlugs: Set<String> = ["chama", "daming-fenshen", "fs", "wa"]
  func filtered(_ t: HQAlignTeam) -> [HQAlignProduct] {
    (t.products ?? []).filter { p in
      if Self.removedSlugs.contains(p.slug.lowercased()) { return false }
      let q = query.isEmpty || p.name.contains(query) || p.slug.contains(query.lowercased())
        || signerText(p).contains(query)
      let f: Bool
      switch filter {
      case "收藏": f = favs.contains(p.slug)
      case "待补更新人": f = signerText(p).contains("待补") || signerText(p).contains("待署名")
      case "缺logo": f = !hasLogo(p)
      case "超7天未确认": f = isUnconfirmed(p)
      case "待确认": f = statusOf(p).contains("待")
      default: f = true
      }
      return q && f
    }.sorted { a, b in
      let fa = favs.contains(a.slug), fb = favs.contains(b.slug)
      return fa == fb ? a.name < b.name : fa
    }
  }
  var body: some View {
    HQAlignTabShell(store: store) { t in
      let all = (t.products ?? []).filter { !Self.removedSlugs.contains($0.slug.lowercased()) }
      hqTitle("产品（\(all.count) 个）")
      // 状态统计卡（点统计直接切筛选）
      HStack(spacing: 10) {
        statMini("总数", "\(all.count)", "全部")
        statMini("待补更新人", "\(all.filter { signerText($0).contains("待补") || signerText($0).contains("待署名") }.count)", "待补更新人")
        statMini("缺logo", "\(all.filter { !hasLogo($0) }.count)", "缺logo")
        statMini("超7天未确认", "\(all.filter { isUnconfirmed($0) }.count)", "超7天未确认")
        statMini("收藏", "\(all.filter { favs.contains($0.slug) }.count)", "收藏")
      }
      TextField("搜索名称/slug/更新人", text: $query)
        .padding(12).background(Color.white.opacity(0.1)).cornerRadius(12).foregroundColor(HQ_TEXT)
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(["全部", "待补更新人", "缺logo", "收藏", "超7天未确认", "待确认"], id: \.self) { f in
            Button(f) { filter = f }
              .font(.system(size: 13 * HQ_FS(), weight: filter == f ? .bold : .regular))
              .foregroundColor(filter == f ? HQ_BG2 : HQ_TEXT)
              .padding(.horizontal, 12).padding(.vertical, 7)
              .background(filter == f ? HQ_GOLD : HQ_CARD).cornerRadius(16)
          }
        }
      }
      let list = filtered(t)
      hqSmall("共 \(list.count) 个 · 收藏置顶 · 点卡直达模块，长按看详情 · 数据截至 \(t.generated_at ?? "-")")
      ForEach(list) { p in productCard(p) }
      spaces(t)
    }
    .sheet(item: $detail) { p in productDetail(p) }
  }
  func statMini(_ label: String, _ value: String, _ target: String) -> some View {
    Button { filter = target } label: {
      VStack(spacing: 1) {
        Text(value).font(.system(size: 18 * HQ_FS(), weight: .bold)).foregroundColor(HQ_ACCENT)
        Text(label).font(.system(size: 11 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.65))
      }.frame(maxWidth: .infinity).padding(.vertical, 8)
       .background(filter == target ? HQ_GOLD.opacity(0.22) : HQ_CARD).cornerRadius(12)
    }.buttonStyle(.plain)
  }
  func productCard(_ p: HQAlignProduct) -> some View {
    let native = nativeProduct(p)
    let status = statusOf(p)
    return Button { openProduct(p) } label: {
      HStack(spacing: 12) {
        if let img = localLogo(p) {
          Image(uiImage: img).resizable().scaledToFit().frame(width: 46, height: 46).cornerRadius(11)
        } else if let logo = p.logo, logo.hasPrefix("https://") {
          HQAvatarView(name: p.name, urlString: logo, size: 46, round: false)
        } else {
          Text(native?.icon ?? "📦").font(.system(size: 26 * HQ_FS()))
            .frame(width: 46, height: 46).background(HQ_CARD).cornerRadius(11)
        }
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 7) {
            Text(p.name).foregroundColor(HQ_TEXT).font(.system(size: 16 * HQ_FS(), weight: .semibold))
              .lineLimit(1)
            HQBadge(text: fmtVersion(versionOf(p)))
            if !status.isEmpty {
              HQBadge(text: status, color: status.contains("待") ? .orange : .green)
            }
            if isUnconfirmed(p) {
              HQBadge(text: confirmTime(p).isEmpty ? "未确认" : "超7天未确认", color: .orange)
            }
          }
          hqSmall("负责人 " + signerText(p))
          if !noteOf(p).isEmpty {
            hqSmall(noteOf(p)).lineLimit(2)
          } else if let d = p.domain, !d.isEmpty { hqSmall(d, 0.5) }
        }
        Spacer()
        VStack(spacing: 8) {
          // 星标用手势不用内嵌 Button，避免与整卡点按冲突
          Text(favs.contains(p.slug) ? "⭐" : "☆").font(.system(size: 17 * HQ_FS()))
            .foregroundColor(HQ_ACCENT).frame(width: 34, height: 30).contentShape(Rectangle())
            .onTapGesture {
              if favs.contains(p.slug) { favs.removeAll { $0 == p.slug } } else { favs.append(p.slug) }
              UserDefaults.standard.set(favs, forKey: "hq-align-favs")
            }
          Text(native != nil ? "打开 ›" : "›").foregroundColor(HQ_ACCENT)
            .font(.system(size: 13 * HQ_FS(), weight: .semibold))
        }
      }.hqCard()
    }
    .buttonStyle(.plain)
    .contextMenu {
      Button("详情") { detail = p }
      if let d = p.domain, d.contains(".") {
        Button("打开网页版") {
          onOpen(HQProduct(id: p.slug, name: p.name, icon: "🌐", kind: "web",
                           url: d.contains("://") ? d : "https://" + d, note: ""))
        }
      }
      Button("复制链接") { UIPasteboard.general.string = productLink(p) }
      Button("复制名称") { UIPasteboard.general.string = p.name }
    }
  }
  /// 复制链接统一口径：发布直达优先，其次域名（已带协议不重复拼 https://，
  /// 旧版复制出 https://https://... 打不开），都没有才给 slug
  func productLink(_ p: HQAlignProduct) -> String {
    if !releaseOf(p).isEmpty { return releaseOf(p) }
    if let d = p.domain, d.contains(".") {
      return d.contains("://") ? d : "https://" + d
    }
    return p.slug
  }
  func productDetail(_ p: HQAlignProduct) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 12) {
          if let img = localLogo(p) {
            Image(uiImage: img).resizable().scaledToFit().frame(width: 56, height: 56).cornerRadius(13)
          }
          VStack(alignment: .leading, spacing: 3) {
            Text(p.name).font(.system(size: 22 * HQ_FS(), weight: .bold))
            Text("现行版本 " + fmtVersion(versionOf(p)))
            Text("最近署名：" + signerText(p))
          }
        }
        Text("状态：" + (statusOf(p).isEmpty ? "-" : statusOf(p)))
        Text("最后确认：" + (confirmTime(p).isEmpty ? "无确认记录" : confirmTime(p))
             + (isUnconfirmed(p) ? "（超7天未确认）" : ""))
          .foregroundColor(isUnconfirmed(p) ? .orange : .primary)
        if !noteOf(p).isEmpty { Text("更新说明：" + noteOf(p)) }
        if let d = p.domain, !d.isEmpty { Text("域名：" + d) }
        if !releaseOf(p).isEmpty { Text("下载/发布直达：" + releaseOf(p)).font(.system(size: 13 * HQ_FS())) }
        HStack(spacing: 14) {
          Button("打开") {
            detail = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { openProduct(p) }
          }
          if releaseOf(p).hasPrefix("https://") {
            Button("下载/发布页") {
              let r = releaseOf(p); detail = nil
              DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                onOpen(HQProduct(id: p.slug + "-rel", name: p.name + "发布", icon: "⬇️",
                                 kind: "web", url: r, note: ""))
              }
            }
          }
          Button(favs.contains(p.slug) ? "取消收藏" : "收藏置顶") {
            if favs.contains(p.slug) { favs.removeAll { $0 == p.slug } } else { favs.append(p.slug) }
            UserDefaults.standard.set(favs, forKey: "hq-align-favs")
          }
          Button("复制链接") { UIPasteboard.general.string = productLink(p) }
        }.font(.system(size: 15 * HQ_FS(), weight: .semibold))
        Divider()
        Text("版本署名").font(.system(size: 17 * HQ_FS(), weight: .bold))
        if let s = store.overrides[p.slug]?.signers, !s.isEmpty {
          ForEach(s.sorted { ($0.value.updatedAt ?? "") > ($1.value.updatedAt ?? "") }, id: \.key) { k, v in
            VStack(alignment: .leading, spacing: 2) {
              Text("\(k) · \(fmtVersion(v.version ?? ""))").font(.system(size: 15 * HQ_FS(), weight: .semibold))
              if let at = v.updatedAt, !at.isEmpty { Text("署名时间：" + at).font(.system(size: 13 * HQ_FS())).foregroundColor(.secondary) }
              if let n = v.note, !n.isEmpty { Text("说明：" + n).font(.system(size: 13 * HQ_FS())) }
              if let st = v.status, !st.isEmpty { Text("核对状态：" + st).font(.system(size: 13 * HQ_FS())) }
            }
          }
        } else {
          Text("暂无署名记录（姐妹用自己一人一令牌 POST dm.vi.gs/api/product 署名）")
            .foregroundColor(.secondary).font(.system(size: 13 * HQ_FS()))
        }
        Divider()
        Text("变更历史").font(.system(size: 17 * HQ_FS(), weight: .bold))
        let hist = store.history.filter { $0.slug == p.slug }.prefix(10)
        if hist.isEmpty { Text("暂无变更记录").foregroundColor(.secondary) }
        ForEach(Array(hist)) { h in
          VStack(alignment: .leading, spacing: 2) {
            Text("\(h.at ?? "") · \(h.updatedBy ?? "-")（\((h.via ?? "").contains("pin") ? "PIN 编辑" : "接口自补")）")
              .font(.system(size: 13 * HQ_FS(), weight: .semibold))
            Text("版本 \(fmtVersion(h.prevVersion ?? "")) → \(fmtVersion(h.version ?? ""))")
              .font(.system(size: 13 * HQ_FS())).foregroundColor(.secondary)
          }
        }
        Divider()
        Text("编辑署名").font(.system(size: 17 * HQ_FS(), weight: .bold))
        Text("PIN 代改指定署名人那条，不影响其他署名人；姐妹署名请用自己一人一令牌走接口。保存会自动记确认时间，带乐观锁防覆盖。")
          .font(.system(size: 12 * HQ_FS())).foregroundColor(.secondary)
        Group {
          TextField("署名人名字（例如：桐曦）", text: $editName)
          TextField("当前最新版本（例如：11.86）", text: $editVer)
          TextField("一句更新说明（可空）", text: $editNote)
          TextField("核对状态（可空，如 已确认/待确认/异常）", text: $editStatus)
          TextField("下载/发布直达链接（可空，只许 https://）", text: $editUrl)
            .autocapitalization(.none)
          SecureField("编辑 PIN（第一次自设，以后同一个；存本机钥匙串）", text: $editPin)
        }.textFieldStyle(.roundedBorder).autocorrectionDisabled()
        if !editMsg.isEmpty {
          Text(editMsg).foregroundColor(editMsg.hasPrefix("已保存") ? .green : .orange)
            .font(.system(size: 13 * HQ_FS()))
        }
        if editConflict {
          Button("刷新数据（看最新值再改）") {
            editConflict = false; editMsg = "正在刷新…"
            Task {
              await store.load(force: true)
              initEdit(p); editMsg = "已刷新，核对最新值后再保存"
            }
          }
        }
        Button(editBusy ? "保存中…" : "保存并同步") { Task { await saveEdit(p) } }
          .disabled(editBusy).font(.system(size: 16 * HQ_FS(), weight: .bold))
        Spacer()
      }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
    }
    .onAppear { initEdit(p) }
  }
  func initEdit(_ p: HQAlignProduct) {
    let by = signerText(p)
    editName = (by.contains("待补") || by.contains("、")) ? (eff(p, store.overrides[p.slug]?.updatedBy, p.updatedBy)) : by
    editVer = versionOf(p) == "-" ? "" : versionOf(p)
    editNote = noteOf(p); editStatus = statusOf(p); editUrl = releaseOf(p)
    editPin = HQKeychain.get("hq-edit-pin")
    editExpected = store.overrides[p.slug]?.updatedAt ?? ""
    editConflict = false
  }
  // 保存编辑：PIN + expectedUpdatedAt 乐观锁；401 pin_not_set 首次设定后重试；
  // 409 明说已被人更新绝不覆盖；其余失败明说服务端原因，输入保留。
  func saveEdit(_ p: HQAlignProduct) async {
    let name = editName.trimmingCharacters(in: .whitespaces)
    let pin = editPin.trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty else { editMsg = "名字不能为空"; return }
    guard pin.count >= 4 else { editMsg = "PIN 至少 4 位"; return }
    if !editUrl.isEmpty && !editUrl.hasPrefix("https://") { editMsg = "直达链接只许 https://"; return }
    guard await HQFaceAuth.auth("保存产品署名编辑") else { editMsg = "Face ID 未通过，未保存"; return }
    editBusy = true; defer { editBusy = false }
    let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"
    df.locale = Locale(identifier: "en_US_POSIX")
    let body: [String: Any] = ["slug": p.slug, "updatedBy": name, "version": editVer,
      "note": editNote, "status": editStatus, "releaseUrl": editUrl,
      "checkedAt": df.string(from: Date()), "expectedUpdatedAt": editExpected]
    func post(_ url: String, _ b: [String: Any], pinHeader: Bool) async -> (Int, String) {
      guard let u = URL(string: url), let d = try? JSONSerialization.data(withJSONObject: b) else { return (0, "") }
      var req = URLRequest(url: u); req.httpMethod = "POST"; req.timeoutInterval = 15
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      if pinHeader { req.setValue(pin, forHTTPHeaderField: "x-hq-pin") }
      else {
        let tk = HQKeychain.get("hq-api-token")
        if !tk.isEmpty { req.setValue(tk, forHTTPHeaderField: "x-hq-token") }
      }
      req.httpBody = d
      guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return (0, "") }
      return ((resp as? HTTPURLResponse)?.statusCode ?? 0, String(data: data, encoding: .utf8) ?? "")
    }
    func serverErr(_ body: String, _ code: Int) -> String {
      if let d = body.data(using: .utf8),
         let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
         let e = o["error"] as? String, !e.isEmpty { return e }
      return "服务器 HTTP \(code)"
    }
    var (code, respBody) = await post("https://dm.vi.gs/api/product", body, pinHeader: true)
    if code == 401 && respBody.contains("pin_not_set") {
      let (cc, cb) = await post("https://dm.vi.gs/api/claim-pin", ["pin": pin], pinHeader: false)
      if cc == 200 { (code, respBody) = await post("https://dm.vi.gs/api/product", body, pinHeader: true) }
      else if cc == 409 { editMsg = "保存失败：PIN 不对（已设过 PIN，请输入原 PIN 再保存）"; return }
      else { editMsg = "保存失败：" + serverErr(cb, cc); return }
    }
    switch code {
    case 200:
      _ = HQKeychain.set("hq-edit-pin", pin)
      editMsg = "已保存并同步：" + name + (editVer.isEmpty ? "" : " · " + fmtVersion(editVer))
      await store.load(force: true); initEdit(p)
    case 409:
      editConflict = true
      editMsg = "保存失败：已被人更新，请刷新再改（你的输入未覆盖对方数据）"
      await store.load(force: true)
    case 0:
      editMsg = "保存失败：无网络或连接超时，输入已保留，点保存重试"
    default:
      editMsg = "保存失败：" + serverErr(respBody, code) + "，检查后点保存重试"
    }
  }
  // 独立产品空间区 + 个人空间区（照安卓产品页下半）
  // 产品空间合并表（与安卓同口径）：team.json 打底 + /api/product-spaces
  // 接口登记覆盖层同 slug 覆盖、独有追加；已删入口不复活
  func mergedSpaces(_ t: HQAlignTeam) -> [HQAlignSpace] {
    var merged: [String: HQAlignSpace] = [:]
    var order: [String] = []
    for e in t.productSpaces ?? [] where !e.slug.isEmpty {
      if merged[e.slug] == nil { order.append(e.slug) }
      merged[e.slug] = e
    }
    for (slug, ov) in store.pspaces {
      let base = merged[slug]
      if base == nil { order.append(slug) }
      merged[slug] = HQAlignSpace(
        slug: slug,
        spaceName: (ov.spaceName?.isEmpty == false ? ov.spaceName : base?.spaceName),
        product: (ov.product?.isEmpty == false ? ov.product : base?.product),
        owner: (ov.owner?.isEmpty == false ? ov.owner : (ov.member?.isEmpty == false ? ov.member : base?.owner)),
        spaceUrl: (ov.spaceUrl?.isEmpty == false ? ov.spaceUrl : base?.spaceUrl),
        note: (ov.note?.isEmpty == false ? ov.note : base?.note))
    }
    return order.compactMap { merged[$0] }
      .filter { !["daming-fenshen", "chama-space"].contains($0.slug.lowercased()) }
  }
  func spaces(_ t: HQAlignTeam) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      hqTitle("独立产品空间")
      hqSmall("共 \(mergedSpaces(t).count) 个 · 接口登记覆盖层优先", 0.5)
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
        Button {
          onOpen(HQ_SECTIONS.flatMap { $0.items }.first { $0.id == "yy" } ?? HQProduct(id: "yy", name: "Peter影音", icon: "🎞️", kind: "native-module", url: "", note: ""))
        } label: {
          VStack(spacing: 6) {
            Text("🎵").font(.system(size: 24 * HQ_FS()))
            Text("Peter影音").font(.system(size: 12 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
          }.frame(maxWidth: .infinity).padding(.vertical, 12).background(HQ_CARD).cornerRadius(16)
        }.buttonStyle(.plain)
        ForEach(mergedSpaces(t)) { s in
          Button {
            if let u = s.spaceUrl, u.hasPrefix("http") {
              onOpen(HQProduct(id: s.slug, name: s.spaceName ?? s.slug, icon: "🌸",
                               kind: "web", url: u, note: ""))
            }
          } label: {
            VStack(spacing: 6) {
              Text("🌸").font(.system(size: 24 * HQ_FS()))
              Text(s.spaceName ?? s.slug).font(.system(size: 12 * HQ_FS(), weight: .semibold))
                .foregroundColor(HQ_TEXT).lineLimit(2).multilineTextAlignment(.center)
              Text((s.spaceUrl ?? "").hasPrefix("http") ? (s.owner ?? "") : "链接待登记")
                .font(.system(size: 10 * HQ_FS()))
                .foregroundColor((s.spaceUrl ?? "").hasPrefix("http") ? HQ_ACCENT : .orange)
            }.frame(maxWidth: .infinity).padding(.vertical, 12).background(HQ_CARD).cornerRadius(16)
          }.buttonStyle(.plain)
          .disabled(!((s.spaceUrl ?? "").hasPrefix("http")))
        }
      }
      if let extra = t.extraSpaces, !extra.isEmpty {
        hqTitle("额外空间")
        ForEach(extra) { s in
          Button {
            if let u = s.spaceUrl, u.hasPrefix("http") {
              onOpen(HQProduct(id: s.slug, name: s.spaceName ?? s.slug, icon: "🌸",
                               kind: "web", url: u, note: ""))
            }
          } label: {
            Text((s.spaceName ?? s.slug) + " · " + (s.owner ?? "")).foregroundColor(HQ_TEXT).hqCard()
          }.buttonStyle(.plain)
          .disabled(!((s.spaceUrl ?? "").hasPrefix("http")))
        }
      }
      hqTitle("个人空间")
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
        ForEach(t.members.filter { (store.effSpace($0) ?? "").hasPrefix("http") }) { m in
          Button {
            onOpen(HQProduct(id: m.name, name: m.name + "空间", icon: "🌸", kind: "web",
                             url: store.effSpace(m) ?? "", note: ""))
          } label: {
            VStack(spacing: 6) {
              HQAvatarView(name: m.name, urlString: store.effAvatar(m), size: 44)
              Text(m.name).font(.system(size: 12 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
              HQBadge(text: "空间")
            }.frame(maxWidth: .infinity).padding(.vertical, 12).background(HQ_CARD).cornerRadius(16)
          }.buttonStyle(.plain)
        }
      }
      HQCustomSpaces()
    }
  }
}

// ---------- 额度页：公告置顶 + 额度卡（头像/额外池/进度条/更新时间/低额度徽章） ----------
struct HQQuotaTab: View {
  @ObservedObject var store: HQAlignStore
  var onOpen: (HQProduct) -> Void
  @State private var sortMode = 0 // 0按重置时间 1按剩余低优先
  @State private var jumpMsg = ""
  @State private var pressedName = ""
  var body: some View {
    HQAlignTabShell(store: store) { t in
      hqTitle("公告")
      if t.announcements.isEmpty {
        Text("暂无公告").foregroundColor(HQ_TEXT.opacity(0.6)).hqCard()
      }
      ForEach(Array(t.announcements.enumerated()), id: \.offset) { _, a in
        VStack(alignment: .leading, spacing: 4) {
          Text("📣 " + a.text).foregroundColor(HQ_TEXT.opacity(0.92))
            .font(.system(size: 14 * HQ_FS()))
          hqSmall("\(a.at ?? "") \(a.source ?? "")", 0.45)
        }.hqCard()
      }
      HStack {
        hqTitle("额度")
        Spacer()
        Picker("排序", selection: $sortMode) {
          Text("按重置").tag(0); Text("低优先").tag(1)
        }.pickerStyle(.segmented).frame(width: 170)
      }
      let low = store.lowQuota
      if !low.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("⚠️ 低于\(Int(HQQuotaLevel.low))%：" + low.map { "\($0.name) \(Int($0.quota_remaining ?? 0))%" }
                .joined(separator: "、") + "（\(Int(HQQuotaLevel.critical))%停接线）")
            .foregroundColor(.orange).font(.system(size: 14 * HQ_FS()))
          Button("复制低额度名单") {
            UIPasteboard.general.string = "低额度（≤\(Int(HQQuotaLevel.low))%）："
              + low.map { "\($0.name) 剩\(Int($0.quota_remaining ?? 0))% 重置\($0.reset_at ?? "未报")" }
                .joined(separator: "；")
            jumpMsg = "低额度名单已复制"
          }.foregroundColor(HQ_ACCENT).font(.system(size: 13 * HQ_FS(), weight: .semibold))
        }.hqCard()
      }
      // 重置排序按时间戳（空值/解析不了沉底），不按字符串比
      let sorted = sortMode == 0
        ? t.members.sorted {
            let a = HQTimeParse.date($0.reset_at), b = HQTimeParse.date($1.reset_at)
            if a == nil && b == nil { return $0.name < $1.name }
            if a == nil { return false }
            if b == nil { return true }
            return a! < b!
          }
        : t.members.sorted { ($0.quota_remaining ?? 101) < ($1.quota_remaining ?? 101) }
      if sortMode == 0 {
        // 倒计时分组：24小时内 / 1-3天 / 3天以上 / 未报
        ForEach(resetGroups(sorted), id: \.0) { g in
          if !g.1.isEmpty {
            hqTitle(g.0 + "（\(g.1.count)）")
            ForEach(g.1) { m in quotaCard(m) }
          }
        }
      } else {
        ForEach(sorted) { m in quotaCard(m) }
      }
      hqSmall("点姐妹卡直达 Muse切号对应槽位（已登录进主聊，未登录进登录页）；空间入口在成员页。", 0.5)
    }
    .alert("没有对应切号槽位", isPresented: Binding(get: { !jumpMsg.isEmpty }, set: { if !$0 { jumpMsg = "" } })) {
      Button("好") { jumpMsg = "" }
    } message: { Text(jumpMsg) }
  }
  func resetGroups(_ members: [HQAlignMember]) -> [(String, [HQAlignMember])] {
    var soon: [HQAlignMember] = [], mid: [HQAlignMember] = []
    var far: [HQAlignMember] = [], unknown: [HQAlignMember] = []
    for m in members {
      guard let d = HQTimeParse.date(m.reset_at) else { unknown.append(m); continue }
      let secs = d.timeIntervalSinceNow
      if secs < 86400 { soon.append(m) }
      else if secs < 3 * 86400 { mid.append(m) }
      else { far.append(m) }
    }
    return [("24小时内重置", soon), ("1-3天重置", mid), ("3天以上重置", far), ("重置未报", unknown)]
  }
  func quotaCard(_ m: HQAlignMember) -> some View {
    let slot = HQSwitchTarget.slot(forMember: m.name)  // body 内只查一次槽位映射
    return Button {
      guard pressedName.isEmpty else { return }  // 防连点重复跳转
      // 跳切号对应姐妹号：映射与切号头像共用 HQSwitchTarget（成员名↔槽位名
      // 精确唯一同名），对不上不猜防串号；点击先震动+压下反馈再跳转
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      pressedName = m.name
      if let slot,
         let p = HQ_SECTIONS.flatMap({ $0.items }).first(where: { $0.id == "switch" }) {
        HQSwitchTarget.pendingSlot = slot
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
          pressedName = ""; onOpen(p)
        }
      } else {
        pressedName = ""
        jumpMsg = "切号里没有与「\(m.name)」同名的唯一槽位（可能改过名或有重名）。到 Muse切号 长按槽位改名与成员名一致后再点，不会猜着跳以防串号。"
      }
    } label: {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 12) {
          HQAvatarView(name: m.name, urlString: store.effAvatar(m))
          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
              Text(m.name).foregroundColor(HQ_TEXT).font(.system(size: 16 * HQ_FS(), weight: .semibold))
              if let q = m.quota_remaining, q <= HQQuotaLevel.critical {
                HQBadge(text: "⚠️ 低于5%停接线", color: .red)
              } else if let q = m.quota_remaining, q <= HQQuotaLevel.low {
                HQBadge(text: "⚠️ 低额度", color: .orange)
              }
            }
            if let r = m.reset_at {
              hqSmall("重置 " + r + (HQTimeParse.countdown(r).isEmpty ? "" : " · " + HQTimeParse.countdown(r)))
            }
            if let x = m.extra, !x.isEmpty { hqSmall("额外池 " + x) }
          }
          Spacer()
          Text(m.quota_remaining.map { String(format: "%.0f%%", $0) } ?? "未报")
            .foregroundColor(hqQuotaColor(m.quota_remaining))
            .font(.system(size: 26 * HQ_FS(), weight: .bold))
        }
        if let q = m.quota_remaining { HQQuotaBar(q: q) }
        HStack(spacing: 10) {
          if let u = m.updated_at {
            hqSmall("更新 " + u, hqStale(u) ? 0.4 : 0.6)
            if let b = HQTimeParse.ageBadge(u) { HQBadge(text: b.0, color: b.1) }
          }
          if let s = m.source, !s.isEmpty { hqSmall("来源 " + s, 0.45) }
          Spacer()
          hqSmall(slot != nil ? "点进切号 ›" : "无对应槽位", 0.5)
        }
      }.hqCard()
      .scaleEffect(pressedName == m.name ? 0.97 : 1)
      .animation(.easeOut(duration: 0.12), value: pressedName)
    }.buttonStyle(.plain)
  }
}

// ---------- 办公室空间（原生模块，远程清单更新免发版）----------
// 空间 slug ban-gong-shi-kong-jian 未共享昭萱、无公开地址（2027-01-02 查
// artifact 目录/team.json/私有仓均无），按主人原话原生融入：3D 办公室工位
// 额度（team.json members）、派活看板（team.json tasks）、免费台账/定时任务
// （远程清单 https://dm.vi.gs/office/manifest.json，格式见私有仓
// ai-team/hq-office-manifest.md；清单未上线时明示空态不编造）、27 人合照区
// （合照远程清单）。内容更新只换服务端清单，App 免发版。
struct HQOfficeManifest: Decodable {
  struct Row: Decodable, Identifiable {
    var id: String { title + (detail ?? "") }
    let title: String; let detail: String?; let status: String?
  }
  let version: Int?
  let ledger: [Row]?
  let crons: [Row]?
  let note: String?
  static func load() async -> HQOfficeManifest? {
    guard let u = URL(string: "https://dm.vi.gs/office/manifest.json") else { return nil }
    var req = URLRequest(url: u); req.timeoutInterval = 15
    req.cachePolicy = .reloadIgnoringLocalCacheData
    guard let (d, r) = try? await URLSession.shared.data(for: req),
          (r as? HTTPURLResponse)?.statusCode == 200,
          let doc = try? JSONDecoder().decode(HQOfficeManifest.self, from: d) else { return nil }
    return doc
  }
}
struct HQOfficeSection: View {
  @ObservedObject var store: HQAlignStore
  @State private var showFull = false
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        hqTitle("办公室")
        Spacer()
        Button("进入办公室 ›") { showFull = true }
          .font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_GOLD)
      }
      HQOfficeDesks(members: store.team?.members ?? [], compact: true)
    }
    .sheet(isPresented: $showFull) { HQOfficePage(store: store) }
  }
}
struct HQOfficeDesks: View {
  let members: [HQAlignMember]
  var compact: Bool = false
  var body: some View {
    let shown = compact ? Array(members.prefix(12)) : members
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 12) {
      ForEach(shown) { m in
        VStack(spacing: 4) {
          // 等距工位：桌面菱形 + 头像 + 额度条
          ZStack {
            RoundedRectangle(cornerRadius: 6).fill(HQ_CARD)
              .frame(width: 52, height: 34)
              .rotation3DEffect(.degrees(45), axis: (x: 1, y: 0, z: 0))
              .overlay(RoundedRectangle(cornerRadius: 6).stroke(HQ_GOLD.opacity(0.35), lineWidth: 1)
                .frame(width: 52, height: 34)
                .rotation3DEffect(.degrees(45), axis: (x: 1, y: 0, z: 0)))
            Text(String(m.name.prefix(1)))
              .font(.system(size: 15 * HQ_FS(), weight: .bold)).foregroundColor(HQ_GOLD)
              .offset(y: -6)
          }.frame(height: 40)
          Text(m.name).font(.system(size: 11 * HQ_FS(), weight: .semibold))
            .foregroundColor(HQ_TEXT).lineLimit(1)
          if let q = m.quota_remaining {
            Text("\(Int(q.rounded()))%")
              .font(.system(size: 10 * HQ_FS()))
              .foregroundColor(q < 20 ? .red : HQ_TEXT.opacity(0.65))
            ProgressView(value: min(max(q, 0), 100), total: 100)
              .tint(q < 20 ? .red : HQ_GOLD).scaleEffect(y: 0.6)
          } else {
            Text("额度未知").font(.system(size: 10 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.45))
          }
        }
        .padding(8).background(HQ_CARD.opacity(0.55)).cornerRadius(12)
      }
    }
    if members.isEmpty {
      hqSmall("工位数据拉取中（team.json），弱网显示缓存", 0.55)
    } else if compact && members.count > 12 {
      hqSmall("共 \(members.count) 个工位，点「进入办公室」看全部", 0.55)
    }
  }
}
struct HQOfficePage: View {
  @ObservedObject var store: HQAlignStore
  @Environment(\.dismiss) var dismiss
  @State private var manifest: HQOfficeManifest?
  @State private var manifestLoaded = false
  var body: some View {
    NavigationView {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 18) {
          hqTitle("3D 办公室 · 工位额度")
          HQOfficeDesks(members: store.team?.members ?? [])
          hqTitle("派活看板")
          if let tasks = store.team?.tasks, !tasks.isEmpty {
            ForEach(tasks) { t in
              VStack(alignment: .leading, spacing: 4) {
                Text(t.title).font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
                hqSmall([t.owner, t.status, t.updated_at].compactMap { $0 }.joined(separator: " · "), 0.55)
              }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(HQ_CARD).cornerRadius(12)
            }
          } else { hqSmall("暂无派活（team.json tasks）", 0.55) }
          hqTitle("免费台账")
          officeRows(manifest?.ledger, empty: manifestLoaded ? "远程清单未上线（dm.vi.gs/office/manifest.json），上线后自动显示，免发版" : "拉取远程清单中…")
          hqTitle("定时任务")
          officeRows(manifest?.crons, empty: manifestLoaded ? "远程清单未上线，上线后自动显示，免发版" : "拉取远程清单中…")
          if let note = manifest?.note { hqSmall(note, 0.55) }
          HQGroupPhotoHeroSection(memberCount: store.team?.members.count ?? 0)
        }.padding(16)
      }
      .background(HQ_BG2.ignoresSafeArea())
      .navigationTitle("办公室空间")
      .toolbar { ToolbarItem(placement: .navigationBarTrailing) {
        Button("关闭") { dismiss() }.foregroundColor(HQ_GOLD) } }
    }
    .task { manifest = await HQOfficeManifest.load(); manifestLoaded = true }
  }
  @ViewBuilder func officeRows(_ rows: [HQOfficeManifest.Row]?, empty: String) -> some View {
    if let rows, !rows.isEmpty {
      ForEach(rows) { r in
        VStack(alignment: .leading, spacing: 4) {
          Text(r.title).font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
          if let d = r.detail { hqSmall(d, 0.6) }
          if let s = r.status { hqSmall(s, 0.5) }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
          .background(HQ_CARD).cornerRadius(12)
      }
    } else { hqSmall(empty, 0.55) }
  }
}
