import SwiftUI
import UIKit
import CoreSpotlight
import Network
import UniformTypeIdentifiers

// ===== v1.9.0 第二批并入（姐妹审查第一/二批，主人令值得做的一起做）=====
// 待办拍板收件箱+留痕/弱网可视化+报障包/版本验收页+审查灯/模块远程开关/
// 安全小件/Spotlight。不做：灵动岛/分享扩展/远程推送/人工判定卡/无管线摘要。

// 数组安全取：下标越界返回 nil 不崩（服务端数据/删除回调下标都走这里）
extension Array {
  subscript(hqSafe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// ---------- 崩溃日志（本地记录，不带敏感） ----------
// 未捕获异常落盘 Documents/hq-crash.log（只留时间/异常名/原因/调用栈前 20 行，
// 原因文本先脱敏：长串令牌/邮箱/带参链接一律抹掉）；下次启动进消息盒提醒，
// 设置页可查看/分享/清空。信号级崩溃（野指针等）进程内抓不到，如实不假装。
enum HQCrashLog {
  static var fileURL: URL? {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
      .appendingPathComponent("hq-crash.log")
  }
  static func sanitize(_ t: String) -> String {
    var out = t
    let patterns = ["[A-Za-z0-9_\\-]{24,}", "[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+",
                    "https?://[^\\s?]+\\?[^\\s]+"]
    for pat in patterns {
      out = out.replacingOccurrences(of: pat, with: "[已脱敏]", options: .regularExpression)
    }
    return out
  }
  static var installed = false
  static func install() {
    guard !installed else { return }; installed = true
    NSSetUncaughtExceptionHandler { ex in
      let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm:ss"
      var text = "[\(df.string(from: Date()))] \(ex.name.rawValue)\n"
      text += HQCrashLog.sanitize(ex.reason ?? "") + "\n"
      text += ex.callStackSymbols.prefix(20).joined(separator: "\n") + "\n---\n"
      if let url = HQCrashLog.fileURL {
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? String((old + text).suffix(60_000)).write(to: url, atomically: true, encoding: .utf8)
      }
    }
    // 上次崩溃提醒一次（标记已提醒，不反复弹）
    if let url = fileURL, let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty {
      let stamp = String(text.suffix(80).hashValue)
      if UserDefaults.standard.string(forKey: "hq-crash-notified") != stamp {
        UserDefaults.standard.set(stamp, forKey: "hq-crash-notified")
        HQMsgBox.post(level: "P1", title: "上次运行有崩溃记录",
                      body: "设置页「崩溃日志」可查看/分享给姐妹排查（已脱敏，不含密码令牌）")
      }
    }
  }
  static func text() -> String {
    guard let url = fileURL else { return "" }
    return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
  }
  static func clear() {
    if let url = fileURL { try? FileManager.default.removeItem(at: url) }
    UserDefaults.standard.removeObject(forKey: "hq-crash-notified")
  }
}
struct HQCrashLogCard: View {
  @State private var text = HQCrashLog.text()
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("崩溃日志").font(.system(size: 16 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
      if text.isEmpty {
        Text("暂无崩溃记录。未捕获异常会自动记在这里（脱敏，不含密码/令牌/邮箱），下次打开提醒。")
          .foregroundColor(HQ_TEXT.opacity(0.65)).font(.system(size: 13 * HQ_FS()))
      } else {
        Text(String(text.suffix(1500))).font(.system(size: 11 * HQ_FS(), design: .monospaced))
          .foregroundColor(HQ_TEXT.opacity(0.8)).lineLimit(12)
        HStack(spacing: 14) {
          ShareLink(item: text) { Text("分享崩溃日志") }
          Button("清空") { HQCrashLog.clear(); text = "" }.foregroundColor(.red)
        }.font(.system(size: 14 * HQ_FS(), weight: .semibold))
      }
    }.hqCard()
    .onAppear { text = HQCrashLog.text() }
  }
}

// ---------- 拍板留痕 ----------
struct HQDecision: Codable, Identifiable {
  var id: String; var title: String; var verdict: String; var at: String
}
enum HQDecisionLog {
  static let key = "hq-decisions-v1"
  static func load() -> [HQDecision] {
    guard let d = UserDefaults.standard.data(forKey: key),
          let v = try? JSONDecoder().decode([HQDecision].self, from: d) else { return [] }
    return v
  }
  static func add(title: String, verdict: String) {
    var v = load()
    v.insert(HQDecision(id: UUID().uuidString, title: title, verdict: verdict, at: Date().formatted()), at: 0)
    if let d = try? JSONEncoder().encode(v) { UserDefaults.standard.set(d, forKey: key) }
  }
}

// ---------- 待办/拍板收件箱 ----------
struct HQInboxPage: View {
  var onOpen: (HQProduct) -> Void
  @Environment(\.dismiss) var dismiss
  @State private var refresh = 0
  @State private var query = ""
  @State private var tasks: [HQTaskItem] = []
  @State private var pend: [HQPendingItem] = []
  @State private var unread: [HQMsg] = []
  @State private var allLogs: [HQDecision] = []
  func reload() { // 读文件/解码移出 body：进页与操作后各取一次
    tasks = HQTaskStore.pending(ensure: false)
    pend = HQSyncQueue.load()
    unread = HQMsgBox.load().filter { !$0.read }
    allLogs = HQDecisionLog.load()
  }
  func prod(_ id: String) -> HQProduct? { HQ_SECTIONS.flatMap { $0.items }.first { $0.id == id } }
  var body: some View {
    NavigationView {
      List {
        Section("待拍板/待办（点开直达，批了留痕）") {
          if tasks.isEmpty { Text("没有待办 🎉") }
          ForEach(tasks) { t in
            VStack(alignment: .leading, spacing: 6) {
              HStack { Text(t.isRain ? "🌧️" : "📌"); Text(t.name); Spacer(); Text(t.date).foregroundColor(.gray) }
              HStack(spacing: 14) {
                Button("打开") { if let p = prod(t.isRain ? "rain" : "tasks") { dismiss(); onOpen(p) } }
                Button("批准") {
                  HQDecisionLog.add(title: t.name, verdict: "批准")
                  HQTaskStore.complete(id: t.id); reload(); refresh += 1
                }.foregroundColor(.green)
                Button("驳回") {
                  HQDecisionLog.add(title: t.name, verdict: "驳回")
                  HQTaskStore.complete(id: t.id); reload(); refresh += 1
                }.foregroundColor(.red)
              }.font(.subheadline)
            }
          }
          ForEach(pend.prefix(5)) { it in
            HStack { Text("🕐 待同步"); Text(it.source + "：" + it.text).lineLimit(1) }
          }
          ForEach(unread.prefix(5)) { m in
            HStack { Text(m.level).foregroundColor(m.level == "P0" ? .red : .orange); Text(m.title).lineLimit(1) }
          }
        }
        Section("拍板留痕（可搜索，解决当时定没定）") {
          TextField("搜留痕", text: $query)
          let logs = allLogs.filter { query.isEmpty || $0.title.contains(query) || $0.verdict.contains(query) }
          if logs.isEmpty { Text("还没有留痕").foregroundColor(.gray) }
          ForEach(logs) { d in
            HStack {
              Text(d.verdict).foregroundColor(d.verdict == "批准" ? .green : .red).bold()
              VStack(alignment: .leading) { Text(d.title); Text(d.at).font(.caption).foregroundColor(.gray) }
            }
          }
          if !logs.isEmpty {
            ShareLink(item: logs.map { "\($0.at) \($0.verdict) \($0.title)" }.joined(separator: "\n")) {
              Text("导出留痕")
            }
          }
        }
      }
      .id(refresh)
      .task { reload() }
      .navigationTitle("待办收件箱")
      .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button("‹ 总部") { dismiss() } } }
    }
  }
}

// ---------- 弱网可视化 + 一键报障包 ----------
struct HQNetPage: View {
  @Environment(\.dismiss) var dismiss
  @State private var netText = "检查中…"
  @State private var quotaAt = ""
  @State private var refresh = 0
  @State private var zcSyncText = "未同步"
  @State private var syncItems: [HQPendingItem] = []
  @State private var report = ""
  @StateObject private var fu = FUStore()
  func reloadLocal() {
    let zc = ZCStore()
    zcSyncText = zc.lastSync > 0 ? Date(timeIntervalSince1970: zc.lastSync / 1000).formatted() : "未同步"
    syncItems = HQSyncQueue.load()
    report = reportText()
  }
  var body: some View {
    NavigationView {
      List {
        Section("网络与数据时间戳") {
          Text("网络：" + netText)
          Text("额度数据回数：" + (quotaAt.isEmpty ? "拉取中…" : quotaAt))
          Text("油管家上次刷新：" + (fu.lastRefresh?.formatted() ?? "未刷新（进工作台/油管家拉取）"))
          Text("智仓上次同步：" + zcSyncText)
          Button("重新检查") { Task { await check() } }
        }
        Section("待同步列表（失败重试=重新核对后清除）") {
          if syncItems.isEmpty { Text("队列为空 ✅") }
          ForEach(syncItems) { it in
            VStack(alignment: .leading, spacing: 3) {
              Text(it.source + "：" + it.text)
              Text("录入 " + it.at + " · 状态：待人工核对上云").font(.caption).foregroundColor(.orange)
            }
          }.onDelete { idx in
            for i in idx { if let it = syncItems[hqSafe: i] { HQSyncQueue.remove(id: it.id) } }
            reloadLocal(); refresh += 1
          }
        }
        Section("一键报障包") {
          ShareLink(item: report.isEmpty ? "报障包生成中…" : report) { Text("📤 分享报障包（版本/网络/队列/时间戳）") }
          Text("报障包不含密码密钥，主人一键发群里姐妹就能查。").font(.caption).foregroundColor(.gray)
        }
      }
      .id(refresh)
      .navigationTitle("弱网与同步")
      .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button("‹ 总部") { dismiss() } } }
      .task { reloadLocal(); await check(); reloadLocal() }
    }
  }
  func reportText() -> String {
    let pend = HQSyncQueue.load()
    return """
    大明总部报障包
    版本 v\(HQ_VERSION) 时间 \(Date().formatted())
    网络 \(netText)
    额度回数 \(quotaAt)
    待同步 \(pend.count) 条：\(pend.prefix(10).map { $0.source + ":" + $0.text }.joined(separator: "；"))
    消息盒未读 \(HQMsgBox.unread)
    崩溃日志 \(HQCrashLog.text().isEmpty ? "无" : "有（设置页查看，已脱敏）")
    签名安装日 \(UserDefaults.standard.object(forKey: "hq-install-date") as? Date ?? Date())
    """
  }
  func check() async {
    let mon = NWPathMonitor()
    netText = await withCheckedContinuation { cont in
      mon.pathUpdateHandler = { p in
        cont.resume(returning: p.status == .satisfied ? "在线" : "离线/弱网")
        mon.cancel()
      }
      mon.start(queue: DispatchQueue(label: "hq-net"))
    }
    if let u = URL(string: "https://dmteam.vi.gs/quotas-live"),
       let (d, _) = try? await URLSession.shared.data(from: u),
       let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
       let rows = obj["rows"] as? [[String: Any]] {
      quotaAt = rows.compactMap { $0["updated_at"] as? String }.max() ?? "未知"
    } else { quotaAt = "拉取失败（弱网）" }
  }
}

// ---------- 模块远程开关（网页模块） ----------
enum HQModuleSwitch {
  static let key = "hq-module-off"
  static func offIds() -> [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
  static func isOff(_ id: String) -> Bool { offIds().contains(id) }
  static func setOff(_ id: String, _ off: Bool) {
    var v = offIds()
    if off && !v.contains(id) { v.append(id) }
    if !off { v.removeAll { $0 == id } }
    UserDefaults.standard.set(v, forKey: key)
  }
  // 远程配置：dm.vi.gs/hq-modules.json {"off":["id"]}，拉不到用本地
  static func refreshRemote() async {
    guard let u = URL(string: "https://dm.vi.gs/hq-modules.json"),
          let (d, r) = try? await URLSession.shared.data(from: u),
          (r as? HTTPURLResponse)?.statusCode == 200,
          let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
          let off = obj["off"] as? [String] else { return }
    // 校验：只认已知模块 id、限量，伪造/毒化配置不关停任意模块
    let known = Set(HQ_SECTIONS.flatMap { $0.items }.map { $0.id })
    UserDefaults.standard.set(Array(off.filter { known.contains($0) }.prefix(50)), forKey: key)
  }
}

// ---------- 版本验收页 + 嵌入标准 + 审查灯 ----------
struct HQAcceptPage: View {
  @Environment(\.dismiss) var dismiss
  @State private var reachable: [String: Bool] = [:]
  @State private var checking = false
  @State private var offRefresh = 0
  @State private var p0Count = 0
  @State private var syncCount = 0
  func reloadCounts() {
    p0Count = HQMsgBox.load().filter { $0.level == "P0" && !$0.read }.count
    syncCount = HQSyncQueue.load().count
  }
  var products: [HQProduct] { HQ_SECTIONS.flatMap { $0.items } }
  var body: some View {
    NavigationView {
      List {
        Section("审查灯") {
          HStack { Text("总部版本"); Spacer(); Text("v" + HQ_VERSION).bold() }
          HStack { Text("P0 未读"); Spacer()
            Text("\(p0Count)")
              .foregroundColor(p0Count > 0 ? .red : .green).bold() }
          HStack { Text("待同步"); Spacer(); Text("\(syncCount)") }
          HStack { Text("真机验收"); Spacer(); Text("待主人真机确认").foregroundColor(.orange) }
          Text("源码入仓：daming-hq-ios（公开仓）+ 私有归档仓；署名见总部App。没入仓不算完成。")
            .font(.caption).foregroundColor(.gray)
        }
        Section("嵌入标准（图标/入口/深链/离线，缺项标黄）") {
          Button(checking ? "检查中…" : "检查网页入口可达性") { Task { await checkAll() } }
          ForEach(products) { p in
            HStack(spacing: 8) {
              Text(light(p))
              VStack(alignment: .leading, spacing: 2) {
                Text(p.name)
                Text(detail(p)).font(.caption).foregroundColor(.gray)
              }
              Spacer()
              if p.kind == "web" {
                Toggle("", isOn: Binding(
                  get: { !HQModuleSwitch.isOff(p.id) },
                  set: { HQModuleSwitch.setOff(p.id, !$0); offRefresh += 1 }))
                  .labelsHidden()
              }
            }
          }
          Text("开关=模块远程开关本地档（网页模块可关停，原生模块关停需重打包）；远程配置 dm.vi.gs/hq-modules.json 拉到后覆盖。")
            .font(.caption).foregroundColor(.gray)
        }
      }
      .id(offRefresh)
      .navigationTitle("版本验收")
      .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button("‹ 总部") { dismiss() } } }
      .task { reloadCounts(); await HQModuleSwitch.refreshRemote(); reloadCounts(); offRefresh += 1 }
    }
  }
  func light(_ p: HQProduct) -> String {
    if HQModuleSwitch.isOff(p.id) { return "⚫️" }
    if p.kind == "web", let ok = reachable[p.id] { return ok ? "🟢" : "🔴" }
    if UIImage(named: HQ_LOGO[p.id] ?? "") == nil && p.kind == "web" { return "🟡" }
    return "🟢"
  }
  func detail(_ p: HQProduct) -> String {
    var parts = [p.kind, p.note]
    if p.kind == "web" { parts.append(p.url) }
    if UIImage(named: HQ_LOGO[p.id] ?? "") == nil { parts.append("无logo图用emoji") }
    return parts.filter { !$0.isEmpty }.joined(separator: " · ")
  }
  func checkAll() async {
    checking = true
    // 并行探活（原串行逐个等超时，弱网一页等半分钟）
    let targets = products.filter { $0.kind == "web" }
    await withTaskGroup(of: (String, Bool).self) { group in
      for p in targets {
        group.addTask {
          guard let u = URL(string: p.url) else { return (p.id, false) }
          var req = URLRequest(url: u); req.httpMethod = "HEAD"; req.timeoutInterval = 6
          let resp = try? await URLSession.shared.data(for: req)
          let code = (resp?.1 as? HTTPURLResponse)?.statusCode ?? 0
          return (p.id, resp != nil && code > 0 && code < 400)
        }
      }
      for await (id, ok) in group { reachable[id] = ok }
    }
    checking = false
  }
}

// ---------- Spotlight 索引 ----------
enum HQSpotlight {
  static func indexAll() {
    var items: [CSSearchableItem] = []
    for p in HQ_SECTIONS.flatMap({ $0.items }) {
      let attr = CSSearchableItemAttributeSet(contentType: .text)
      attr.title = "大明总部 · " + p.name
      attr.contentDescription = p.note
      items.append(CSSearchableItem(uniqueIdentifier: "hq-" + p.id,
                                    domainIdentifier: "gs.vi.daminghq", attributeSet: attr))
    }
    // 先清旧索引（已删入口如查码/分身不留在系统搜索里）再建新
    CSSearchableIndex.default().deleteSearchableItems(
      withDomainIdentifiers: ["gs.vi.daminghq"]) { _ in
      CSSearchableIndex.default().indexSearchableItems(items) { _ in }
    }
  }
}

// ---------- 安全小件 ----------
enum HQSecurity {
  // 导航白名单单一数据源：通用网页/切号/一键登录/媒体权限全走这里，
  // 不再各处自维护一份（死条目/口径漂移的根源）。精确域或子域，
  // 防 evilgithub.com 这类后缀仿冒；白名单外 http(s) 弹确认显 host，
  // 非 http(s) 只放行 tel/mailto 且先确认，其余拦截明示。
  static let webDomains = ["vi.gs", "github.com", "githubusercontent.com",
                           "claude.ai", "anthropic.com", "muse.ai"]
  static let webExactHosts = ["daming-aibanlv-app.pages.dev"] // 伴侣完整网页版客户端
  static let switchDomains = ["muse.ai", "claude.ai", "anthropic.com",
                              "facebook.com", "meta.com", "accounts.google.com"]
  static func hostAllowed(_ host: String, domains: [String], exact: [String] = []) -> Bool {
    let h = host.lowercased()
    if exact.contains(h) { return true }
    return domains.contains { h == $0 || h.hasSuffix("." + $0) }
  }
  static func allowed(_ url: URL) -> Bool {
    guard url.scheme == "https" || url.scheme == "http",
          let host = url.host else { return false }
    return hostAllowed(host, domains: webDomains, exact: webExactHosts)
  }
  static func switchAllowed(_ url: URL) -> Bool {
    guard url.scheme == "https" || url.scheme == "http",
          let host = url.host else { return false }
    return hostAllowed(host, domains: switchDomains)
  }
  static func isOwnDomain(_ host: String) -> Bool {
    hostAllowed(host, domains: ["vi.gs"], exact: webExactHosts)
  }
  // 媒体权限只给精确主机，不给整个子域树
  static func mediaAllowed(_ host: String) -> Bool {
    ["claude.ai", "muse.ai", "daming-aibanlv-app.pages.dev"].contains(host.lowercased())
      || host.lowercased() == "vi.gs" || host.lowercased().hasSuffix(".vi.gs")
  }
  // 剪贴板自动清：复制后 60 秒若内容未变则清空
  static func copyAutoClear(_ s: String) {
    UIPasteboard.general.string = s
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
      if UIPasteboard.general.string == s { UIPasteboard.general.string = "" }
    }
  }
}

// ---------- v1.9.3 更新中心（主人令：在线更新入口，别总找电脑）----------
// 清单与 IPA 同仓：raw.githubusercontent.com/ijw90000/daming-hq-ios/main/version.json
// 发版流程：升版本号→云构建→dist IPA 入仓→同步改 version.json（version/notes/publishedAt）→推远端。
// iOS 本体免费签名不能在 App 内自更新（苹果签名限制），入口做：查新版+说明+一键跳
// SideStore 安装/续签+IPA 直达链接；网页模块内容服务器下发，打开即新版免重装。
struct HQUpdateInfo: Codable {
  var version: String; var build: Int?; var notes: String
  var ipaUrl: String; var publishedAt: String?
  // 上一版（发版时在 version.json 填上一版号与 IPA 直链，设置页「下载上一版」直达；
  // 未填时设置页打开仓内 dist 历史页手动选上一版，不给假链接）
  var prevVersion: String?; var prevIpaUrl: String?
}
enum HQUpdate {
  static let manifest = "https://raw.githubusercontent.com/ijw90000/daming-hq-ios/main/version.json"
  static let ipa = "https://raw.githubusercontent.com/ijw90000/daming-hq-ios/main/dist/DamingHQ-unsigned.ipa"
  /// 版本号统一比较口径（全 App 共用）：容忍 v 前缀/空格，逐段数值比，
  /// 缺段按 0；返回 1=remote 更新 / 0=相同 / -1=remote 更旧。
  /// 各模块查更新一律走这里，禁止再用字符串相等/不等判新版
  /// （远端更旧会被误报「发现新版本」、v 前缀差异会误判）。
  static func compare(_ remote: String, _ local: String) -> Int {
    func parts(_ v: String) -> [Int] {
      v.trimmingCharacters(in: .whitespaces)
        .drop(while: { $0 == "v" || $0 == "V" })
        .split(separator: ".").map { Int($0.filter { $0.isNumber }) ?? 0 }
    }
    let r = parts(remote), l = parts(local)
    for i in 0..<max(r.count, l.count) {
      let a = i < r.count ? r[i] : 0, b = i < l.count ? l[i] : 0
      if a != b { return a > b ? 1 : -1 }
    }
    return 0
  }
  static func newer(_ remote: String, than local: String) -> Bool {
    compare(remote, local) > 0
  }
  /// 本机 build 号（与 version.json 的 build 同口径；同版本号热修靠它判新）
  static let localBuild = 218
  /// 清单是否比本机新：先比版本号，相同再比 build（清单没填 build 按不新处理，
  /// 不拿缺失字段误报更新）。旧口径只比版本号，同版 build+1 永远报「已是最新」。
  static func isNewer(_ info: HQUpdateInfo) -> Bool {
    let c = compare(info.version, HQ_VERSION)
    if c != 0 { return c > 0 }
    return (info.build ?? 0) > localBuild
  }
  static func fetch() async throws -> HQUpdateInfo {
    var req = URLRequest(url: URL(string: manifest + "?t=\(Int(Date().timeIntervalSince1970))")!)
    req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    req.timeoutInterval = 15
    let (data, resp) = try await URLSession.shared.data(for: req)
    guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    let info = try JSONDecoder().decode(HQUpdateInfo.self, from: data)
    // 清单校验演练：版本格式/IPA 直链/说明缺一不可，坏清单明示失败不误导更新
    guard info.version.range(of: "^[0-9]+(\\.[0-9]+)+$", options: .regularExpression) != nil,
          validIpa(info.ipaUrl), !info.notes.isEmpty,
          (info.build ?? 0) >= 0,
          info.prevIpaUrl.map({ validIpa($0) }) ?? true else {
      throw NSError(domain: "HQUpdate", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "更新清单校验不合格"])
    }
    return info
  }
  // IPA 直链只认自家仓的 https 地址，清单被篡改也不跳任意链接安装
  static func validIpa(_ s: String) -> Bool {
    guard let u = URL(string: s), u.scheme == "https" else { return false }
    let host = u.host?.lowercased() ?? ""
    return (host == "raw.githubusercontent.com" || host == "github.com")
      && u.path.contains("/ijw90000/daming-hq-ios/")
  }
  // 跳 SideStore 安装：先 canOpenURL 检测 sidestore/altstore scheme，open 带回调，
  // 跳不过去回调 false，界面明示原因+手动路径，绝不点完没反应（2027-01-01 主人真机反馈）
  @MainActor static func openSideStore(ipaUrl: String, done: @escaping (Bool, String) -> Void) {
    var cs = CharacterSet.alphanumerics; cs.insert(charactersIn: "-._~")
    let enc = ipaUrl.addingPercentEncoding(withAllowedCharacters: cs) ?? ipaUrl
    let candidates = ["sidestore://install?url=" + enc, "altstore://install?url=" + enc,
                      "sidestore://", "altstore://"]
    let app = UIApplication.shared
    func tryNext(_ i: Int) {
      if i >= candidates.count {
        done(false, "没跳过去：手机上没检测到能打开的 SideStore（可能没装、没信任，或登录已失效）。手动装：打开 SideStore → My Apps → 左上角 + → 粘贴下面复制的 IPA 链接安装；SideStore 打不开就借电脑 Sideloadly 装一次。")
        return
      }
      guard let u = URL(string: candidates[i]) else { tryNext(i + 1); return }
      if !app.canOpenURL(u) { tryNext(i + 1); return }
      app.open(u, options: [:]) { ok in
        if ok { done(true, candidates[i].contains("install") ? "已跳到 SideStore 安装页" : "已打开 SideStore：在 My Apps 点 + 粘贴 IPA 链接安装") }
        else { tryNext(i + 1) }
      }
    }
    tryNext(0)
  }
}
struct HQUpdateCard: View {
  @State private var info: HQUpdateInfo?
  @State private var checking = false
  @State private var msg = ""
  @State private var showSheet = false
  @State private var jumpMsg = ""
  @State private var copied = false
  var hasNew: Bool { info.map { HQUpdate.isNewer($0) } ?? false }
  var ipaLink: String {
    if let u = info?.ipaUrl, HQUpdate.validIpa(u) { return u }
    return HQUpdate.ipa
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("🔄 更新中心").font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
        Spacer()
        Text("当前 v" + HQ_VERSION).font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.6))
      }
      if hasNew, let i = info {
        Text("有新版 v\(i.version)（\(i.publishedAt ?? "")）").foregroundColor(HQ_ACCENT)
          .font(.system(size: 14 * HQ_FS(), weight: .semibold))
        Text(i.notes).foregroundColor(HQ_TEXT.opacity(0.85)).font(.system(size: 13 * HQ_FS()))
      } else if !msg.isEmpty {
        Text(msg).foregroundColor(HQ_TEXT.opacity(0.8)).font(.system(size: 13 * HQ_FS()))
      } else {
        Text("点检查更新看有没有新版；网页模块打开即最新，免重装。")
          .foregroundColor(HQ_TEXT.opacity(0.65)).font(.system(size: 13 * HQ_FS()))
      }
      HStack(spacing: 10) {
        Button(checking ? "检查中…" : "检查更新") { Task { await check(manual: true) } }
          .disabled(checking).foregroundColor(HQ_ACCENT)
          .font(.system(size: 14 * HQ_FS(), weight: .semibold))
        if hasNew {
          Button("立即更新") { showSheet = true }.foregroundColor(HQ_ACCENT)
            .font(.system(size: 14 * HQ_FS(), weight: .bold))
        }
      }
    }
    .padding(14).background(HQ_CARD).cornerRadius(16)
    .overlay(RoundedRectangle(cornerRadius: 16).stroke(hasNew ? HQ_GOLD : HQ_GOLD.opacity(0.35), lineWidth: hasNew ? 2 : 1))
    .task {
      // 自动查更新延后到首帧后数秒，不与首页构建抢资源；手动点按不受影响
      try? await Task.sleep(nanoseconds: 3_000_000_000)
      await check(manual: false)
    }
    .sheet(isPresented: $showSheet) {
      VStack(alignment: .leading, spacing: 14) {
        Text("更新到 v\(info?.version ?? "")").font(.system(size: 20, weight: .bold))
        Text(info?.notes ?? "").font(.system(size: 15))
        Text("iPhone 免费签名下 App 本体不能在 App 内自己换掉自己（苹果限制）。点下面用 SideStore 一键安装/续签，不用电脑；SideStore 没装好时用 IPA 链接借电脑 Sideloadly 装一次。")
          .font(.system(size: 13)).foregroundColor(.gray)
        Button("用 SideStore 一键安装（不用电脑）") {
          jumpMsg = "正在跳 SideStore…"
          HQUpdate.openSideStore(ipaUrl: ipaLink) { ok, m in
            jumpMsg = (ok ? "✅ " : "⚠️ ") + m
            if !ok { UIPasteboard.general.string = ipaLink; copied = true }
          }
        }.font(.system(size: 16, weight: .bold))
        if !jumpMsg.isEmpty {
          Text(jumpMsg).font(.system(size: 14)).foregroundColor(jumpMsg.hasPrefix("✅") ? .green : .orange)
        }
        Button("打开 IPA 下载链接") {
          if let u = URL(string: ipaLink) { UIApplication.shared.open(u) }
        }
        Button(copied ? "✅ 已复制 IPA 链接" : "复制 IPA 链接") {
          UIPasteboard.general.string = ipaLink; copied = true
          jumpMsg = "✅ IPA 链接已复制，去 SideStore 粘贴安装"
        }
        Spacer()
        Button("稍后再说") { showSheet = false }
      }.padding(22)
    }
  }
  func check(manual: Bool) async {
    if checking { return }
    checking = true; defer { checking = false }
    do {
      let i = try await HQUpdate.fetch()
      info = i
      if HQUpdate.isNewer(i) {
        if manual { showSheet = true }
      } else {
        msg = "已是最新版 v" + HQ_VERSION
      }
    } catch {
      if manual { msg = "检查更新失败：网络不通，稍后再点一次" }
    }
  }
}

// 设置页「下载上一版」（对齐安卓设置）：清单填了 prevIpaUrl 就 SideStore 直达上一版；
// 没填就打开公开仓 dist 文件历史页，点上一条提交即可下载那一版 IPA。
struct HQPrevVersionButton: View {
  @State private var msg = ""
  @State private var busy = false
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button(busy ? "查询上一版…" : "下载上一版") { Task { await go() } }
        .disabled(busy).foregroundColor(HQ_ACCENT)
        .font(.system(size: 15 * HQ_FS(), weight: .semibold))
      if !msg.isEmpty {
        Text(msg).foregroundColor(HQ_TEXT.opacity(0.8)).font(.system(size: 13 * HQ_FS()))
      }
    }
  }
  func go() async {
    busy = true; defer { busy = false }
    if let info = try? await HQUpdate.fetch(),
       let prev = info.prevIpaUrl, HQUpdate.validIpa(prev) {
      UIPasteboard.general.string = prev
      msg = "上一版 v\(info.prevVersion ?? "") IPA 链接已复制，正在跳 SideStore…"
      HQUpdate.openSideStore(ipaUrl: prev) { ok, m in
        msg = (ok ? "✅ " : "⚠️ ") + m + "（链接已复制，可手动粘贴安装）"
      }
      return
    }
    if let u = URL(string: "https://github.com/ijw90000/daming-hq-ios/commits/main/dist/DamingHQ-unsigned.ipa") {
      _ = await UIApplication.shared.open(u)
      msg = "清单未登记上一版直链，已打开公开仓 IPA 历史页：点上一条提交 → dist/DamingHQ-unsigned.ipa 下载那一版，再用 SideStore 安装。"
    }
  }
}
