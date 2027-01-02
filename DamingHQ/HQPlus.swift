import SwiftUI
import AVFoundation
import AVKit
import AppIntents
import CryptoKit
import LocalAuthentication
import PhotosUI
import UniformTypeIdentifiers
import UserNotifications
import Vision

// ===== v1.9.0 P0/P1 合并版新增模块（晴晴定版派活）=====
// 今日工作台/全局搜索/统一扫码/通知分级+消息盒/待同步队列/FaceID敏感页/
// 剪贴板识别/拍照录票/加密备份/快译大字朗读/NAS/赚钱待办/快捷指令
// 平台限制如实标注：真远程推送需付费开发者账号+APNs证书，未做，替代=本地通知分级+消息盒

// ---------- 待同步队列（离线明示） ----------
struct HQPendingItem: Codable, Identifiable {
  var id: String; var source: String; var text: String; var at: String
}
enum HQSyncQueue {
  static let key = "hq-pending-sync-v1"
  static func load() -> [HQPendingItem] {
    guard let d = UserDefaults.standard.data(forKey: key),
          let v = try? JSONDecoder().decode([HQPendingItem].self, from: d) else { return [] }
    return v
  }
  static func save(_ v: [HQPendingItem]) {
    if let d = try? JSONEncoder().encode(v) { UserDefaults.standard.set(d, forKey: key) }
  }
  static func add(source: String, text: String) {
    var v = load()
    v.insert(HQPendingItem(id: UUID().uuidString, source: source, text: text, at: Date().formatted()), at: 0)
    save(Array(v.prefix(500)))  // 上限防无限膨胀
  }
  static func remove(id: String) { save(load().filter { $0.id != id }) }
}
struct HQPendingPage: View {
  @Environment(\.dismiss) var dismiss
  @State private var items: [HQPendingItem] = HQSyncQueue.load()
  var body: some View {
    NavigationView {
      List {
        Section("待同步队列（本机记录未上云，明示不假装已同步）") {
          if items.isEmpty { Text("队列为空，全部已处理 🎉") }
          ForEach(items) { it in
            VStack(alignment: .leading, spacing: 3) {
              Text(it.source + "：" + it.text)
              Text(it.at).font(.caption).foregroundColor(.gray)
            }
          }.onDelete { idx in
            for i in idx { if let it = items[hqSafe: i] { HQSyncQueue.remove(id: it.id) } }
            items = HQSyncQueue.load()
          }
        }
        Text("说明：小账本/家康记/生活记录等本机记录保存在手机里，云端完整版在各产品网页版；在这里左滑删除=已人工核对处理。智仓/油管家走各自云同步，不进此队列。")
          .font(.caption).foregroundColor(.gray)
      }
      .navigationTitle("待同步队列")
      .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button("‹ 总部") { dismiss() } } }
    }
  }
}

// ---------- 通知分级 + 消息盒（只有 P0 响） ----------
struct HQMsg: Codable, Identifiable {
  var id: String; var level: String; var title: String; var body: String; var at: String; var read: Bool
}
enum HQMsgBox {
  static let key = "hq-msgbox-v1"
  static func load() -> [HQMsg] {
    guard let d = UserDefaults.standard.data(forKey: key),
          let v = try? JSONDecoder().decode([HQMsg].self, from: d) else { return [] }
    return v
  }
  static func save(_ v: [HQMsg]) {
    if let d = try? JSONEncoder().encode(v) { UserDefaults.standard.set(d, forKey: key) }
    unreadCache = v.filter { !$0.read }.count
  }
  // 未读数内存缓存：首页重绘不再每次读盘解码；save 时同步更新
  static var unreadCache: Int? = nil
  static var unread: Int {
    if let c = unreadCache { return c }
    let n = load().filter { !$0.read }.count
    unreadCache = n
    return n
  }
  // level: P0 响铃通知+进盒；P1/P2 只进盒不打扰
  static func post(level: String, title: String, body: String, openHost: String = "") {
    var v = load()
    v.insert(HQMsg(id: UUID().uuidString, level: level, title: title, body: body, at: Date().formatted(), read: false), at: 0)
    save(Array(v.prefix(200)))
    guard level == "P0" else { return }
    let c = UNMutableNotificationContent()
    c.title = title; c.body = body; c.sound = .default
    if !openHost.isEmpty { c.userInfo = ["openHost": openHost] }
    let req = UNNotificationRequest(identifier: "hq-p0-" + UUID().uuidString, content: c,
                                    trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
    UNUserNotificationCenter.current().add(req)
  }
  static func markAllRead() { save(load().map { var m = $0; m.read = true; return m }) }
}
struct HQMsgBoxPage: View {
  @Environment(\.dismiss) var dismiss
  @State private var items: [HQMsg] = HQMsgBox.load()
  var body: some View {
    NavigationView {
      List {
        Section("消息盒（只有 P0 响铃，P1/P2 静默进盒）") {
          if items.isEmpty { Text("没有消息") }
          ForEach(items) { m in
            VStack(alignment: .leading, spacing: 3) {
              HStack {
                Text(m.level).font(.caption.bold())
                  .foregroundColor(m.level == "P0" ? .red : (m.level == "P1" ? .orange : .gray))
                Text(m.title).fontWeight(m.read ? .regular : .bold)
              }
              Text(m.body).font(.subheadline).foregroundColor(.secondary)
              Text(m.at).font(.caption).foregroundColor(.gray)
            }
          }
        }
        Button("全部标已读") { HQMsgBox.markAllRead(); items = HQMsgBox.load() }
        Text("真远程推送需付费开发者账号+APNs证书+服务端，未做；现为本地通知分级+打开App拉取进盒。")
          .font(.caption).foregroundColor(.gray)
      }
      .navigationTitle("消息盒")
      .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button("‹ 总部") { dismiss() } } }
    }
  }
}

// ---------- Face ID 敏感页统一锁 ----------
struct HQFaceGate<Content: View>: View {
  let title: String
  @ViewBuilder var content: () -> Content
  @Environment(\.dismiss) var dismiss
  @State private var ok = false
  @State private var msg = ""
  @State private var unlocking = false
  var body: some View {
    if ok { content() } else {
      VStack(spacing: 16) {
        Text("🔐 " + title).font(.system(size: 20, weight: .bold)).foregroundColor(HQ_TEXT)
        Text("敏感页需 Face ID 验证").foregroundColor(HQ_TEXT.opacity(0.7))
        if !msg.isEmpty {
          Text(msg).foregroundColor(.orange).font(.system(size: 14 * HQ_FS()))
            .multilineTextAlignment(.center).padding(.horizontal, 28)
        }
        Button(msg.isEmpty ? "Face ID 解锁" : "重试解锁") { unlock() }
          .padding(.horizontal, 22).padding(.vertical, 12)
          .background(HQ_GOLD).foregroundColor(.black).cornerRadius(14)
        Button("‹ 回总部") { dismiss() }.foregroundColor(HQ_ACCENT)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(LinearGradient(colors: [HQ_BG1, HQ_BG2], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
      .onAppear { unlock() }
    }
  }
  func unlock() {
    guard !unlocking else { return }
    unlocking = true
    // fail-closed：验证不可用/没通过绝不放行（照邮箱 HQMailBiometric 口径），
    // 明确提示 + 重试，并给回总部出口不困死在门禁页
    let ctx = LAContext(); var err: NSError?
    guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
      unlocking = false
      msg = "这台手机的 Face ID / 设备密码验证不可用，未放行。请先在系统设置里开启 Face ID 或设备密码，再点重试。"
      return
    }
    ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: title + "解锁") { success, _ in
      DispatchQueue.main.async {
        unlocking = false
        if success { ok = true; msg = "" }
        else { msg = "验证没通过，未放行。点下面按钮重试。" }
      }
    }
  }
}

// ---------- 额度数据（dmteam 公开接口，与小组件同源） ----------
struct HQQuotaRow: Decodable, Identifiable {
  var id: String { name }
  let name: String; let remaining: Double?; let reset_label: String?; let updated_at: String?
}
struct HQQuotaResp: Decodable { let rows: [HQQuotaRow] }
enum HQQuota {
  // 校验：名字非空、剩余 0-100、去重；坏数据不毒化显示，失败原因带回明示
  static func fetch() async -> (rows: [HQQuotaRow], error: String) {
    guard let u = URL(string: "https://dmteam.vi.gs/quotas-live") else { return ([], "地址错误") }
    var req = URLRequest(url: u); req.timeoutInterval = 20
    do {
      let (d, resp) = try await URLSession.shared.data(for: req)
      let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
      guard code == 200 else { return ([], "额度接口 HTTP \(code)") }
      let r = try JSONDecoder().decode(HQQuotaResp.self, from: d)
      var seen = Set<String>()
      let rows = r.rows.filter { row in
        let n = row.name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !seen.contains(n) else { return false }
        if let rem = row.remaining, rem.isNaN || rem < 0 || rem > 100 { return false }
        seen.insert(n); return true
      }
      return rows.isEmpty ? ([], "额度数据为空或校验不合格") : (rows, "")
    } catch {
      return ([], "额度拉取失败：" + error.localizedDescription)
    }
  }
}

// ---------- 今日工作台 ----------
struct HQWorkbenchPage: View {
  var onOpen: (HQProduct) -> Void
  @Environment(\.dismiss) var dismiss
  @StateObject private var fu = FUStore()
  @State private var quotas: [HQQuotaRow] = []
  @State private var quotaError = ""
  @State private var taskItems: [HQTaskItem] = []
  @State private var loading = true
  @State private var weatherText = HQRainWeather.lastCheckText()
  @State private var rainVerdict = ""
  @State private var containerText = ""
  @State private var lowStock: [String] = []
  @State private var backupDue = false
  var tasks: [HQTaskItem] { taskItems } // 进页读一次，不在 body 反复读盘
  var lowQuota: [HQQuotaRow] { quotas.filter { ($0.remaining ?? 100) <= HQQuotaLevel.low }.sorted { ($0.remaining ?? 0) < ($1.remaining ?? 0) } }
  var signDays: Int {
    let install = UserDefaults.standard.object(forKey: "hq-install-date") as? Date ?? Date()
    return 7 - (Calendar.current.dateComponents([.day], from: install, to: Date()).day ?? 0)
  }
  func prod(_ id: String) -> HQProduct? { HQ_SECTIONS.flatMap { $0.items }.first { $0.id == id } }
  var body: some View {
    NavigationView {
      List {
        if quotas.contains(where: { ($0.remaining ?? 100) <= HQQuotaLevel.critical }) {
          Section("🚨 额度硬提示") {
            ForEach(quotas.filter { ($0.remaining ?? 100) <= HQQuotaLevel.critical }) { q in
              Text("🚨 \(q.name) 剩 \(String(format: "%.0f%%", q.remaining ?? 0))，低于5%停一切消耗任务，重置 \(q.reset_label ?? "")")
                .foregroundColor(.red).bold()
            }
          }
        }
        Section("待拍板 / 待办（\(tasks.count)）") {
          if tasks.isEmpty { Text("没有待办 🎉") }
          ForEach(tasks.prefix(6)) { t in
            Button { if let p = prod(t.isRain ? "rain" : "tasks") { dismiss(); onOpen(p) } } label: {
              HStack { Text(t.isRain ? "🌧️" : "📌"); Text(t.name); Spacer(); Text(t.date).foregroundColor(.gray) }
            }
          }
        }
        Section("异常") {
          if fu.hasKey && fu.lastRefresh != nil {
            Button { if let p = prod("fu") { dismiss(); onOpen(p) } } label: {
              HStack {
                Text(fu.isLow ? "⚠️ 油量低" : "⛽ 油量")
                Spacer()
                Text(String(format: "剩 %.0f L / 预警 %.0f L", fu.remaining, fu.threshold))
                  .foregroundColor(fu.isLow ? .red : .green).bold()
              }
            }
          } else {
            Text(fu.hasKey ? "油量拉取中…" : "油管家未登录统一账号，进油管家设置登录一次后这里显示油量")
              .foregroundColor(.gray)
          }
          if !quotaError.isEmpty { Text("⚠️ " + quotaError).foregroundColor(.orange) }
          if lowQuota.isEmpty && !loading && quotaError.isEmpty { Text("额度无异常（无人 ≤\(Int(HQQuotaLevel.low))%）") }
          ForEach(lowQuota) { q in
            HStack {
              Text("⚠️ " + q.name + " 额度低")
              Spacer()
              Text(String(format: "剩 %.0f%%", q.remaining ?? 0)).foregroundColor(.red).bold()
              if let r = q.reset_label { Text("重置 " + r).font(.caption).foregroundColor(.gray) }
            }
          }
          let pend = HQSyncQueue.load().count
          HStack { Text(pend > 0 ? "🕐 待同步 \(pend) 条" : "✅ 待同步队列空"); Spacer() }
          let unread = HQMsgBox.unread
          HStack { Text(unread > 0 ? "📬 消息盒未读 \(unread) 条" : "📬 消息盒无未读"); Spacer() }
        }
        Section("额度重置最近") {
          ForEach(Array(quotas.prefix(5))) { q in
            HStack {
              Text(q.name); Spacer()
              Text(String(format: "剩 %.0f%%", q.remaining ?? 0))
              VStack(alignment: .trailing) {
                Text(q.reset_label ?? "").font(.caption).foregroundColor(.gray)
                if let u = q.updated_at { Text("回数 " + u).font(.caption2).foregroundColor(.gray) }
              }
            }
          }
          if loading { Text("额度拉取中…").foregroundColor(.gray) }
        }
        Section("天气 / 仓库") {
          Button { if let p = prod("rain") { dismiss(); onOpen(p) } } label: {
            HStack { Text("🌧️ 韦瓦克降雨"); Spacer(); Text(rainVerdict.isEmpty ? weatherText : rainVerdict).font(.caption).foregroundColor(.gray) }
          }
          Button { if let p = prod("containers") { dismiss(); onOpen(p) } } label: {
            HStack { Text("🚢 集装箱到货"); Spacer(); Text(containerText).font(.caption).foregroundColor(.gray) }
          }
          Button { if let p = prod("zc") { dismiss(); onOpen(p) } } label: {
            HStack {
              Text(lowStock.isEmpty ? "📦 仓库低库存" : "⚠️ 仓库低库存 \(lowStock.count) 项")
              Spacer()
              Text(lowStock.isEmpty ? "本地缓存无低库存（进智仓同步后刷新）" : lowStock.prefix(3).joined(separator: "、"))
                .font(.caption).foregroundColor(lowStock.isEmpty ? .gray : .orange).lineLimit(1)
            }
          }
        }
        Section("快捷录入") {
          Button { if let p = prod("switch") { dismiss(); onOpen(p) } } label: {
            HStack { Text("💬 对话录入"); Spacer(); Text("进切号对姐妹说一句就记").font(.caption).foregroundColor(.gray) }
          }
          Button { if let p = prod("zc") { dismiss(); onOpen(p) } } label: {
            HStack { Text("📦 智仓盘点"); Spacer(); Text("长按首页智仓也可直达").font(.caption).foregroundColor(.gray) }
          }
          Button { if let p = prod("fu") { dismiss(); onOpen(p) } } label: {
            HStack { Text("⛽ 油管家记加油"); Spacer(); Text("长按首页油管家也可直达").font(.caption).foregroundColor(.gray) }
          }
        }
        Section("每周加密备份") {
          HStack {
            Text(backupDue ? "💾 该做每周加密备份了" : "💾 本周备份已打勾")
              .foregroundColor(backupDue ? .orange : .green)
            Spacer()
            if backupDue {
              Text("首页「备份」入口生成").font(.caption).foregroundColor(.gray)
              Button("已备份✓") {
                UserDefaults.standard.set(Date(), forKey: "hq-backup-week-done")
                backupDue = false
              }
            }
          }
          Text("备份文件生成后在备份页分享保存，再回来打勾；7天后自动再提醒。").font(.caption).foregroundColor(.gray)
        }
        Section("续签倒计时") {
          HStack {
            Text(signDays > 0 ? "✍️ 签名约剩 \(signDays) 天（App 内不能自装，SideStore 或借电脑续签）" : "✍️ 签名已到期，SideStore 或借电脑重签")
              .foregroundColor(signDays <= 1 ? .red : .primary)
            Spacer()
            Button("已续签") { UserDefaults.standard.set(Date(), forKey: "hq-install-date") }
          }
        }
      }
      .navigationTitle("今日工作台")
      .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button("‹ 总部") { dismiss() } } }
      .task {
        // 天气降雨判定（Open-Meteo 缓存口径）
        HQRainWeather.refreshAll { DispatchQueue.main.async {
          weatherText = HQRainWeather.lastCheckText()
          let day = HQRainWeather.rained(period: 0, day: Date())
          let night = HQRainWeather.rained(period: 1, day: Date())
          rainVerdict = "今天白天" + (day == nil ? "天气未查到" : (day! ? "下雨🌧️" : "没下雨")) + " · 今晚" + (night == nil ? "未查到" : (night! ? "下雨🌧️" : "没下雨"))
        } }
        // 集装箱到货（本地记录）
        if let d = UserDefaults.standard.data(forKey: "hq-containers"),
           let v = try? JSONDecoder().decode([HQContainer].self, from: d), !v.isEmpty {
          if let last = v.sorted(by: { $0.date > $1.date }).first {
            containerText = "共\(v.count)个 · 最近 \(last.number)（\(last.date)）"
          }
        } else { containerText = "还没有到货记录，点开录入" }
        // 仓库低库存（智仓本地缓存重演，总量≤5；无缓存如实显示无）
        let zc = ZCStore()
        if !zc.materials.isEmpty {
          let cells = zc.stockCells()
          var lows: [(String, Double)] = []
          for m in zc.materials {
            let uuid = m["uuid"]?.s ?? ""
            let total = (cells[uuid] ?? [:]).values.reduce(0, +)
            if total <= 5 { lows.append((m["name"]?.s ?? "物资", total)) }
          }
          lowStock = lows.sorted { $0.1 < $1.1 }.prefix(10).map { "\($0.0) 剩\(Int($0.1))" }
        }
        // 每周备份到期判定
        let done = UserDefaults.standard.object(forKey: "hq-backup-week-done") as? Date
        backupDue = done == nil || Date().timeIntervalSince(done!) > 7 * 86400
        taskItems = HQTaskStore.pending(ensure: false)
        let q = await HQQuota.fetch()
        quotas = q.rows; quotaError = q.error
        loading = false
        if fu.hasKey { await fu.refresh() }
        if fu.hasKey && fu.isLow {
          HQMsgBox.post(level: "P0", title: "油量低预警",
                        body: String(format: "剩余 %.0f L，已不高于预警 %.0f L，请安排送油", fu.remaining, fu.threshold),
                        openHost: "fu")
        }
        for q in lowQuota where (q.remaining ?? 100) <= 5 {
          HQMsgBox.post(level: "P1", title: q.name + " 额度告急",
                        body: String(format: "剩 %.0f%%，重置 %@", q.remaining ?? 0, q.reset_label ?? ""))
        }
      }
    }
  }
}

// ---------- 全局搜索（产品/空间/仓/业务数据） ----------
struct HQSearchHit: Identifiable { var id: String; var title: String; var sub: String; var product: HQProduct?; var search: String = "" }
// 共享只读索引：进搜索页时建一次（新建 ZC/FU Store 读缓存、解码只此一次），
// body 只读 @State hits；输入防抖 250ms 后在内存索引里过滤，不再每次 body 新建 Store。
enum HQSearchIndex {
  // ZC/FU Store 为 MainActor：进页建一次，不在 body 反复建
  @MainActor static func build() -> [HQSearchHit] {
    var out: [HQSearchHit] = []
    let sections = HQ_SECTIONS.flatMap { $0.items }
    for p in sections {
      out.append(HQSearchHit(id: "p-" + p.id, title: p.icon + " " + p.name, sub: p.note,
                             product: p, search: (p.name + p.note).lowercased()))
    }
    for s in HQCustomStore.load() {
      out.append(HQSearchHit(id: "s-" + s.id, title: "🌸 " + s.name, sub: s.url,
                             product: HQProduct(id: s.id, name: s.name, icon: "🌸", kind: "web", url: s.url, note: "自定义空间"),
                             search: (s.name + s.url).lowercased()))
    }
    let zc = ZCStore()
    for m in zc.materials {
      let name = m["name"]?.s ?? ""
      out.append(HQSearchHit(id: "m-" + (m["uuid"]?.s ?? UUID().uuidString),
                             title: "📦 " + name, sub: "智仓物资 · " + (m["spec"]?.s ?? ""),
                             product: sections.first { $0.id == "zc" }, search: name.lowercased()))
    }
    for t in HQTaskStore.load() {
      out.append(HQSearchHit(id: "t-" + t.id, title: "📌 " + t.name, sub: "提醒任务 " + t.date,
                             product: sections.first { $0.id == "tasks" }, search: t.name.lowercased()))
    }
    for key in ["hq-zb", "hq-jk"] {
      if let d = UserDefaults.standard.data(forKey: key),
         let v = try? JSONDecoder().decode([HQLocalItem].self, from: d) {
        for it in v {
          out.append(HQSearchHit(id: key + it.id, title: "📒 " + it.kind + "：" + it.value, sub: it.at,
                                 product: nil, search: (it.value + it.kind).lowercased()))
        }
      }
    }
    if let d = UserDefaults.standard.data(forKey: "hq-containers"),
       let v = try? JSONDecoder().decode([HQContainer].self, from: d) {
      for c in v {
        out.append(HQSearchHit(id: "c-" + c.id, title: "🚢 " + c.number, sub: "集装箱到货 " + c.date,
                               product: sections.first { $0.id == "containers" },
                               search: (c.number + c.note).lowercased()))
      }
    }
    let fu = FUStore()
    for e in fu.equipments {
      let plate = e["plate"]?.s ?? ""; let name = e["name"]?.s ?? ""
      out.append(HQSearchHit(id: "e-" + (plate.isEmpty ? UUID().uuidString : plate),
                             title: "🚛 " + plate + " " + name, sub: "油管家设备",
                             product: sections.first { $0.id == "fu" },
                             search: (plate + name).lowercased()))
    }
    return out
  }
}
struct HQGlobalSearchPage: View {
  var onOpen: (HQProduct) -> Void
  @Environment(\.dismiss) var dismiss
  @State private var q = ""
  @State private var index: [HQSearchHit] = []
  @State private var hits: [HQSearchHit] = []
  @State private var searchGen = 0
  func runSearch() {
    searchGen += 1; let gen = searchGen; let query = q
    Task {
      try? await Task.sleep(nanoseconds: 250_000_000) // 防抖
      guard gen == searchGen else { return }
      if query.isEmpty { hits = []; return }
      let needle = query.lowercased()
      hits = Array(index.filter { $0.search.contains(needle) }.prefix(60))
    }
  }
  var body: some View {
    NavigationView {
      List {
        TextField("搜产品/空间/代码仓/物资/任务/账本", text: $q)
        if q.isEmpty { Text("输入关键词，跨产品、姐妹空间、代码仓、智仓物资、任务、账本一起搜").foregroundColor(.gray) }
        ForEach(hits) { h in
          Button {
            if let p = h.product { dismiss(); onOpen(p) }
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(h.title).foregroundColor(.primary)
              Text(h.sub).font(.caption).foregroundColor(.gray)
            }
          }
        }
        if !q.isEmpty && hits.isEmpty { Text(index.isEmpty ? "索引加载中…" : "没搜到").foregroundColor(.gray) }
      }
      .navigationTitle("全局搜索")
      .task {
        if index.isEmpty {
          index = await HQSearchIndex.build()
          runSearch()
        }
      }
      .onChange(of: q) { _ in runSearch() }
      .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button("‹ 总部") { dismiss() } } }
    }
  }
}

// ---------- 统一扫码 ----------
struct HQScannerView: UIViewControllerRepresentable {
  var onCode: (String) -> Void
  func makeUIViewController(context: Context) -> UIViewController {
    let vc = HQScannerVC(); vc.onCode = onCode; return vc
  }
  func updateUIViewController(_ vc: UIViewController, context: Context) {}
  static func dismantleUIViewController(_ vc: UIViewController, coordinator: ()) {
    (vc as? HQScannerVC)?.stop()
  }
}
final class HQScannerVC: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
  var onCode: (String) -> Void = { _ in }
  private let session = AVCaptureSession()
  private var done = false
  private var preview: AVCaptureVideoPreviewLayer?
  func stop() { session.stopRunning() }
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    preview?.frame = view.bounds
  }
  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    guard let device = AVCaptureDevice.default(for: .video),
          let input = try? AVCaptureDeviceInput(device: device),
          session.canAddInput(input) else {
      let l = UILabel(); l.text = "相机不可用（模拟器/未授权）"; l.textColor = .white
      l.frame = view.bounds; l.textAlignment = .center; view.addSubview(l); return
    }
    session.addInput(input)
    let out = AVCaptureMetadataOutput()
    if session.canAddOutput(out) {
      session.addOutput(out)
      out.setMetadataObjectsDelegate(self, queue: .main)
      out.metadataObjectTypes = [.qr, .ean13, .ean8, .code128, .code39, .pdf417, .aztec]
    }
    let preview = AVCaptureVideoPreviewLayer(session: session)
    preview.frame = view.bounds; preview.videoGravity = .resizeAspectFill
    self.preview = preview
    view.layer.addSublayer(preview)
    DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning() }
  }
  func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
    guard !done, let o = objects.first as? AVMetadataMachineReadableCodeObject, let s = o.stringValue else { return }
    done = true; session.stopRunning(); onCode(s)
  }
}
struct HQScanPage: View {
  var onOpen: (HQProduct) -> Void
  @Environment(\.dismiss) var dismiss
  @State private var code = ""
  @State private var msg = ""
  var body: some View {
    NavigationView {
      VStack(spacing: 14) {
        if code.isEmpty {
          HQScannerView { s in code = s }
            .frame(height: 360).cornerRadius(16)
          Text("对准二维码/条码自动识别").foregroundColor(.gray)
        } else {
          Text("扫到：").font(.headline)
          Text(code).textSelection(.enabled).padding().background(Color.gray.opacity(0.12)).cornerRadius(12)
          Button("复制") { UIPasteboard.general.string = code; msg = "已复制" }
          Button("当集装箱编号记录") {
            HQSyncQueue.add(source: "扫码集装箱", text: code)
            msg = "已记入待同步队列，进集装箱到货核对"
          }
          Button("去智仓搜这个码") {
            UIPasteboard.general.string = code
            if let p = HQ_SECTIONS.flatMap({ $0.items }).first(where: { $0.id == "zc" }) { dismiss(); onOpen(p) }
          }
          Button("再扫一个") { code = ""; msg = "" }
        }
        if !msg.isEmpty { Text(msg).foregroundColor(.green) }
        Spacer()
      }
      .padding()
      .navigationTitle("统一扫码")
      .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button("‹ 总部") { dismiss() } } }
    }
  }
}

// ---------- 剪贴板识别跳转 ----------
struct HQClipboardPage: View {
  var onOpen: (HQProduct) -> Void
  @Environment(\.dismiss) var dismiss
  @State private var text = ""
  @State private var found: [(String, String)] = []
  func scan() {
    text = UIPasteboard.general.string ?? ""
    found = []
    let patterns: [(String, String)] = [
      ("车牌", "[A-Z]{3}[0-9]{3}"),
      ("验证码", "(?<![0-9])[0-9]{6}(?![0-9])"),
      ("单号/编号", "[A-Z]{2,4}[0-9]{6,}"),
      ("集装箱号", "[A-Z]{4}[0-9]{7}"),
      ("金额", "[0-9]+(\\.[0-9]{1,2})?\\s*(元|基那|K|PGK)"),
    ]
    for (label, pat) in patterns {
      if let re = try? NSRegularExpression(pattern: pat) {
        let ns = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)).prefix(5) {
          found.append((label, ns.substring(with: m.range)))
        }
      }
    }
  }
  var body: some View {
    NavigationView {
      List {
        Button("读取剪贴板并识别") { scan() }
        if !text.isEmpty {
          Section("剪贴板内容") { Text(text).textSelection(.enabled) }
        }
        Section("识别结果（点按跳转）") {
          if found.isEmpty { Text("还没识别，先复制单号/车牌/验证码再点上面").foregroundColor(.gray) }
          ForEach(Array(found.enumerated()), id: \.offset) { _, f in
            Button {
              HQSecurity.copyAutoClear(f.1)
              let target = f.0 == "车牌" ? "fu" : (f.0 == "验证码" ? "m" : "zc") // 验证码去邮箱大师内查码页（独立查码入口已删）
              if let p = HQ_SECTIONS.flatMap({ $0.items }).first(where: { $0.id == target }) { dismiss(); onOpen(p) }
            } label: {
              HStack { Text(f.0).foregroundColor(.gray); Text(f.1).bold(); Spacer(); Text("跳转 ›").foregroundColor(.blue) }
            }
          }
        }
      }
      .navigationTitle("剪贴板识别")
      .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button("‹ 总部") { dismiss() } } }
      .onAppear { scan() }
    }
  }
}

// ---------- 拍照录票（只确认异常项，重复票标红） ----------
struct HQTicketPage: View {
  @Environment(\.dismiss) var dismiss
  @State private var pick: PhotosPickerItem?
  @State private var lines: [String] = []
  @State private var msg = ""
  @State private var busy = false
  var seenHashes: [String] { UserDefaults.standard.stringArray(forKey: "hq-ticket-hashes") ?? [] }
  var anomalies: [String] {
    lines.filter { l in
      let hasNum = l.range(of: "[0-9]", options: .regularExpression) != nil
      return hasNum && (l.contains("?") || l.count < 3)
    }
  }
  var body: some View {
    NavigationView {
      List {
        Section("拍照/选图识别票据") {
          PhotosPicker(selection: $pick, matching: .images) { Text("📷 选择票据照片") }
          if busy { Text("识别中…") }
          if !msg.isEmpty { Text(msg).foregroundColor(msg.contains("重复") ? .red : .green) }
        }
        if !lines.isEmpty {
          Section("识别结果（\(lines.count) 行）") {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
              Text(l).foregroundColor(anomalies.contains(l) ? .red : .primary)
            }
          }
          Section("只需确认异常项（\(anomalies.count)）") {
            if anomalies.isEmpty { Text("无异常，可直接入账") }
            ForEach(Array(anomalies.enumerated()), id: \.offset) { _, l in Text("⚠️ " + l).foregroundColor(.red) }
            Button("确认无误，记入待同步队列") {
              HQSyncQueue.add(source: "拍照录票", text: lines.joined(separator: " / ").prefix(200).description)
              msg = "已记入待同步队列"
            }
          }
        }
      }
      .navigationTitle("拍照录票")
      .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button("‹ 总部") { dismiss() } } }
      .onChange(of: pick) { item in
        guard let item else { return }
        busy = true
        Task {
          if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d),
             let cg = img.cgImage {
            let hash = SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
            let dup = seenHashes.contains(hash)
            let req = VNRecognizeTextRequest()
            req.recognitionLanguages = ["zh-Hans", "en-US"]
            req.recognitionLevel = .accurate
            try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
            let got = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            await MainActor.run {
              lines = got; busy = false
              if dup { msg = "⚠️ 重复票：这张照片以前录过" }
              else {
                var h = seenHashes; h.append(hash)
                UserDefaults.standard.set(Array(h.suffix(500)), forKey: "hq-ticket-hashes")
                msg = "识别完成，重复票检查通过"
              }
            }
          } else { await MainActor.run { busy = false; msg = "图片读取失败" } }
        }
      }
    }
  }
}

// ---------- 一键全量加密备份/恢复 ----------
// 新格式 v2：文件头 "DMHQBK2\n" + 随机盐16 + PBKDF2迭代数(UInt32大端) +
// AES-256-GCM combined，密钥 PBKDF2-HMAC-SHA256（复用密匣 MXCrypto.deriveKey，
// 310000 次），文件头作 AAD 防篡改盐/迭代数；新备份密码下限 8 位。
// 旧格式（单次 SHA256 派生、无文件头）仍可恢复：无魔数即按旧格式识别，
// 旧密码可能只有 4-7 位，恢复下限保留 4 位。
struct HQBackupPage: View {
  @Environment(\.dismiss) var dismiss
  @State private var pass = ""
  @State private var msg = ""
  @State private var shareURL: URL?
  @State private var preRestoreURL: URL?
  @State private var showImporter = false
  @State private var pendingRestore: [String: String]? = nil
  @State private var pendingLegacy = false
  static let magic = Data("DMHQBK2\n".utf8)
  static let scopeText = "备份范围：总部本机设置（hq- 开头的主题/字号/收藏/切号槽位名·邮箱·排序·置顶/本地记录等）+ 提醒任务。不含：钥匙串里的统一账号密码、接口令牌、2FA 密钥；不含切号各槽位登录态（Cookie）；不含密匣/小账本/家康记等各模块自己的数据（各自云同步或模块内备份）；不含照片文件。恢复只覆盖上述范围，云端数据不受影响。"
  func collect() -> Data {
    var dict: [String: String] = [:]
    for (k, v) in UserDefaults.standard.dictionaryRepresentation() where k.hasPrefix("hq-") {
      // Bool 与 NSNumber 分开记类型，恢复不漂移（旧版 bool 变 1.0）
      if CFGetTypeID(v as CFTypeRef) == CFBooleanGetTypeID(), let b = v as? Bool {
        dict[k] = "bool:" + (b ? "1" : "0")
      }
      else if let d = v as? Data { dict[k] = "data:" + d.base64EncodedString() }
      else if let s = v as? String { dict[k] = "str:" + s }
      else if let dt = v as? Date { dict[k] = "date:" + String(dt.timeIntervalSince1970) }
      else if let a = v as? [String] { dict[k] = "arr:" + a.joined(separator: "\u{1}") }
      // 切号槽位 ID/置顶是 [Int]、最近使用是 [String:Double]：旧版漏备，恢复后槽序全丢
      else if let a = v as? [Int] { dict[k] = "arrInt:" + a.map(String.init).joined(separator: ",") }
      else if let a = v as? [NSNumber] { dict[k] = "arrInt:" + a.map { String($0.intValue) }.joined(separator: ",") }
      else if let m = v as? [String: Double],
              let d = try? JSONSerialization.data(withJSONObject: m),
              let t = String(data: d, encoding: .utf8) { dict[k] = "dict:" + t }
      else if let n = v as? NSNumber { dict[k] = "num:" + n.stringValue }
    }
    if let d = try? JSONEncoder().encode(HQTaskStore.load()) {
      dict["__tasks"] = "data:" + d.base64EncodedString()
    }
    // manifest：键清单+数量+校验和，恢复前演练核对，坏/被改的备份不落地
    let keys = dict.keys.sorted()
    let digest = SHA256.hash(data: Data(keys.joined(separator: "\n").utf8))
      .map { String(format: "%02x", $0) }.joined()
    let manifest: [String: Any] = ["version": 2, "createdAt": Date().timeIntervalSince1970,
                                   "keyCount": keys.count, "keys": keys, "sha256": digest]
    if let md = try? JSONSerialization.data(withJSONObject: manifest),
       let mt = String(data: md, encoding: .utf8) { dict["__manifest"] = "str:" + mt }
    return (try? JSONSerialization.data(withJSONObject: dict)) ?? Data()
  }
  // v2 加密：随机盐 + PBKDF2 + AES-GCM（文件头作 AAD）
  func encryptV2(_ plain: Data, password: String) throws -> Data {
    let salt = MXCrypto.randomBytes(16)
    let iterations = MXCrypto.kdfIterations
    guard let keyData = MXCrypto.deriveKey(password: password,
                                           saltB64: salt.base64EncodedString(),
                                           iterations: iterations) else {
      throw NSError(domain: "HQBackup", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "密钥派生失败"])
    }
    var header = Self.magic + salt
    var it = UInt32(iterations).bigEndian
    header += Data(bytes: &it, count: 4)
    let sealed = try AES.GCM.seal(plain, using: SymmetricKey(data: keyData),
                                  authenticating: header)
    guard let combined = sealed.combined else {
      throw NSError(domain: "HQBackup", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "加密失败"])
    }
    return header + combined
  }
  // 解密：有魔数走 v2（校验盐/迭代数范围防恶意文件拖死），无魔数走旧格式
  func decrypt(_ raw: Data, password: String) throws -> (plain: Data, legacy: Bool) {
    if raw.starts(with: Self.magic) {
      let headLen = Self.magic.count + 16 + 4
      guard raw.count > headLen + 12 + 16 else {
        throw NSError(domain: "HQBackup", code: 3,
                      userInfo: [NSLocalizedDescriptionKey: "备份文件损坏"])
      }
      let header = raw.prefix(headLen)
      let salt = raw[Self.magic.count..<(Self.magic.count + 16)]
      let itBytes = raw[(Self.magic.count + 16)..<headLen]
      let iterations = itBytes.reduce(0) { ($0 << 8) | Int($1) }
      guard iterations >= 100_000 && iterations <= 2_000_000,
            let keyData = MXCrypto.deriveKey(password: password,
                                             saltB64: Data(salt).base64EncodedString(),
                                             iterations: iterations) else {
        throw NSError(domain: "HQBackup", code: 4,
                      userInfo: [NSLocalizedDescriptionKey: "备份文件损坏"])
      }
      let box = try AES.GCM.SealedBox(combined: raw.dropFirst(headLen))
      let plain = try AES.GCM.open(box, using: SymmetricKey(data: keyData),
                                   authenticating: Data(header))
      return (plain, false)
    }
    // 旧格式兼容：单次 SHA256(password) 作 AES-GCM 密钥、无文件头
    let legacyKey = SymmetricKey(data: SHA256.hash(data: Data(password.utf8)))
    let box = try AES.GCM.SealedBox(combined: raw)
    return (try AES.GCM.open(box, using: legacyKey), true)
  }
  // 恢复演练：先算清将覆盖/删除/跳过什么，确认框明示后再落地
  func restorePreview(_ dict: [String: String]) -> String {
    let backupKeys = Set(dict.keys.filter { $0.hasPrefix("hq-") })
    let localKeys = Set(UserDefaults.standard.dictionaryRepresentation().keys
      .filter { $0.hasPrefix("hq-") })
    let stale = localKeys.subtracting(backupKeys)
    var taskCount = 0
    if let v = dict["__tasks"], let d = Data(base64Encoded: String(v.dropFirst(5))),
       let tasks = try? JSONDecoder().decode([HQTaskItem].self, from: d) { taskCount = tasks.count }
    var manifestNote = "无 manifest（旧备份）"
    if let mv = dict["__manifest"], mv.hasPrefix("str:"),
       let md = String(mv.dropFirst(4)).data(using: .utf8),
       let m = (try? JSONSerialization.jsonObject(with: md)) as? [String: Any],
       let keys = m["keys"] as? [String] {
      let digest = SHA256.hash(data: Data(keys.sorted().joined(separator: "\n").utf8))
        .map { String(format: "%02x", $0) }.joined()
      manifestNote = (digest == (m["sha256"] as? String) && keys.count == (m["keyCount"] as? Int))
        ? "manifest 校验通过（\(keys.count) 键）" : "⚠️ manifest 校验不通过，备份可能损坏"
    }
    return "将覆盖 \(backupKeys.count) 个本机设置键、提醒任务 \(taskCount) 条；"
      + "备份里没有的 \(stale.count) 个残留旧键会一并清掉；"
      + "本机较新的数据会被这份备份覆盖（恢复前自动备份可回滚）。" + manifestNote
  }
  @discardableResult
  func applyRestore(_ dict: [String: String]) -> (applied: Int, skipped: Int, removed: Int, tasksOK: Bool) {
    var applied = 0, skipped = 0, tasksOK = true
    let intKeys: Set<String> = ["hq-slot-next", "hq-theme", "hq-slot-sort"]
    for (k, v) in dict {
      if k == "__manifest" { continue }
      if k == "__tasks" {
        if let d = Data(base64Encoded: String(v.dropFirst(5))),
           let tasks = try? JSONDecoder().decode([HQTaskItem].self, from: d) {
          HQTaskStore.save(tasks); applied += 1
        } else { tasksOK = false; skipped += 1 }
      } else if k.hasPrefix("hq-") {
        // 只写回备份范围内的键，伪造备份塞的其他键一律忽略；类型逐项校验，
        // 解析不了的明示跳过计数，不静默吞
        var ok = true
        if v.hasPrefix("bool:") {
          UserDefaults.standard.set(v == "bool:1", forKey: k)
        } else if v.hasPrefix("data:"), let d = Data(base64Encoded: String(v.dropFirst(5))) {
          UserDefaults.standard.set(d, forKey: k)
        } else if v.hasPrefix("str:") {
          UserDefaults.standard.set(String(v.dropFirst(4)), forKey: k)
        } else if v.hasPrefix("num:"), let n = Double(v.dropFirst(4)) {
          // 整数键恢复成 Int，不漂移成 Double
          if intKeys.contains(k) { UserDefaults.standard.set(Int(n), forKey: k) }
          else { UserDefaults.standard.set(n, forKey: k) }
        } else if v.hasPrefix("arrInt:") {
          let body = String(v.dropFirst(7))
          let parts = body.isEmpty ? [] : body.split(separator: ",")
          let ints = parts.compactMap { Int($0) }
          if ints.count == parts.count { UserDefaults.standard.set(ints, forKey: k) } else { ok = false }
        } else if v.hasPrefix("dict:") {
          if let d = String(v.dropFirst(5)).data(using: .utf8),
             let m = (try? JSONSerialization.jsonObject(with: d)) as? [String: Double] {
            UserDefaults.standard.set(m, forKey: k)
          } else { ok = false }
        } else if v.hasPrefix("date:") {
          if let t = Double(v.dropFirst(5)) {
            UserDefaults.standard.set(Date(timeIntervalSince1970: t), forKey: k)
          } else { ok = false }
        } else if v.hasPrefix("arr:") {
          let body = String(v.dropFirst(4))
          UserDefaults.standard.set(body.isEmpty ? [] : body.components(separatedBy: "\u{1}"), forKey: k)
        } else { ok = false }
        if ok { applied += 1 } else { skipped += 1 }
      } else { skipped += 1 }
    }
    // 残留旧键清理：备份里没有的 hq- 键删掉（签名安装日保留，防续签倒计时归零）
    let backupKeys = Set(dict.keys.filter { $0.hasPrefix("hq-") })
    var removed = 0
    for k in UserDefaults.standard.dictionaryRepresentation().keys
    where k.hasPrefix("hq-") && !backupKeys.contains(k) && k != "hq-install-date" {
      UserDefaults.standard.removeObject(forKey: k); removed += 1
    }
    return (applied, skipped, removed, tasksOK)
  }
  // 恢复前自动备份当前状态（同密码 v2 加密存 Documents），失败则中止恢复
  func autoBackupCurrent() throws -> URL {
    let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let fmt = DateFormatter(); fmt.dateFormat = "yyyyMMdd-HHmmss"
    let url = dir.appendingPathComponent("daminghq-pre-restore-\(fmt.string(from: Date())).bin")
    let data = try encryptV2(collect(), password: pass)
    guard DMExport.writeVerified(data, to: url) else {
      throw NSError(domain: "HQBackup", code: 5,
                    userInfo: [NSLocalizedDescriptionKey: "自动备份文件没写成"])
    }
    return url
  }
  var body: some View {
    NavigationView {
      Form {
        Section("备份范围") {
          Text(Self.scopeText).font(.caption).foregroundColor(.gray)
        }
        Section("加密备份（AES-GCM + PBKDF2，密码自设至少8位）") {
          SecureField("备份密码（至少8位，记住，丢了打不开）", text: $pass)
          Button("生成加密备份文件") {
            guard pass.count >= 8 else { msg = "新备份密码至少8位（旧备份恢复不受此限）"; return }
            msg = "正在加密生成…"
            let password = pass
            // PBKDF2 310000 次是重活，移后台不卡界面
            Task.detached(priority: .userInitiated) {
              do {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("daminghq-backup.bin")
                let data = try encryptV2(collect(), password: password)
                guard DMExport.writeVerified(data, to: url) else {
                  await MainActor.run { shareURL = nil; msg = "⚠️ 备份失败：文件没写成，请重试" }
                  return
                }
                await MainActor.run {
                  shareURL = url; DMExport.deliver(url) { msg = $0 }
                  UserDefaults.standard.set(Date(), forKey: "hq-backup-week-done")
                }
              } catch {
                await MainActor.run { msg = "备份失败：" + error.localizedDescription }
              }
            }
          }
          if let u = shareURL, DMExport.fileOK(u) { ShareLink(item: u) { Text("分享/保存备份文件") } }
        }
        Section("恢复") {
          Button("选择备份文件恢复") { showImporter = true }
          Text("恢复前会先自动加密备份当前状态到本机 Documents，再二次确认才覆盖。旧版备份（4位以上密码）仍可恢复。")
            .font(.caption).foregroundColor(.gray)
          if let u = preRestoreURL, DMExport.fileOK(u) {
            ShareLink(item: u) { Text("分享/保存恢复前自动备份（\(u.lastPathComponent)）") }
          }
        }
        if !msg.isEmpty { Text(msg).foregroundColor(.blue) }
      }
      .navigationTitle("加密备份")
      .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button("‹ 总部") { dismiss() } } }
      .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data]) { res in
        guard case .success(let url) = res else { return }
        guard pass.count >= 4 else { msg = "先填备份密码再恢复（旧备份至少4位）"; return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
          let raw = try Data(contentsOf: url)
          let (plain, legacy) = try decrypt(raw, password: pass)
          guard let dict = try JSONSerialization.jsonObject(with: plain) as? [String: String] else {
            msg = "备份格式不对"; return
          }
          // 先解密校验、暂存，二次确认后才动本机数据
          pendingRestore = dict; pendingLegacy = legacy
        } catch { msg = "恢复失败：密码不对或文件损坏" }
      }
      .confirmationDialog(
        "确认恢复这份备份？\(pendingRestore.map { restorePreview($0) } ?? "")云端数据不受影响。\(pendingLegacy ? "这是旧格式备份，恢复后建议重新生成一份新备份。" : "")",
        isPresented: Binding(get: { pendingRestore != nil },
                             set: { if !$0 { pendingRestore = nil } }),
        titleVisibility: .visible) {
        Button("先自动备份当前状态，再恢复", role: .destructive) {
          guard let dict = pendingRestore else { return }
          pendingRestore = nil
          do {
            preRestoreURL = try autoBackupCurrent()
          } catch {
            msg = "恢复前自动备份失败，已中止恢复：" + error.localizedDescription
            return
          }
          let r = applyRestore(dict)
          msg = "恢复完成：写入 \(r.applied) 项、跳过 \(r.skipped) 项、清残留旧键 \(r.removed) 个"
            + (r.tasksOK ? "" : "；⚠️ 提醒任务数据损坏未恢复")
            + "。重启总部生效，恢复前状态已自动备份为 \(preRestoreURL?.lastPathComponent ?? "")（同一密码可回滚）"
        }
        Button("取消", role: .cancel) { pendingRestore = nil }
      }
    }
  }
}

// ---------- NAS 入口（异常才推） ----------
// 预置六服务真探活（群晖常用端口，按填的主机派生）；状态口径不假绿：
// 2xx/3xx=在线，401/403=在线需登录，404/5xx=服务异常，超时/拒连=不在线，
// ATS 拦截（http 内网）单独明示。snapshot：主机根 /snapshot.json 若有
// JSON 状态一并显示，没有就明示未接通，不编数。
struct HQNASPage: View {
  @Environment(\.dismiss) var dismiss
  @AppStorage("hq-nas-url") private var nasURL = ""
  @State private var status = "未检查"
  @State private var services: [(String, String, Color)] = []
  @State private var snapshotText = ""
  @State private var checking = false
  @State private var openWeb: HQProduct?
  static let preset: [(String, Int, String)] = [
    ("DSM 管理", 5001, "https"), ("DSM 管理(HTTP)", 5000, "http"),
    ("File Station", 7001, "https"), ("WebDAV", 5006, "https"),
    ("Drive", 6690, "https"), ("Surveillance Station", 9901, "https"),
  ]
  var isInsecureLocal: Bool {
    guard let u = URL(string: nasURL), u.scheme == "http", let h = u.host else { return false }
    return h.hasPrefix("100.") || h.hasPrefix("192.168.") || h.hasPrefix("10.")
      || h.hasPrefix("172.") || h.hasSuffix(".local")
  }
  var body: some View {
    NavigationView {
      Form {
        Section("NAS 地址（Tailscale 内网地址，如 https://100.x.x.x:5001）") {
          TextField("https://…", text: $nasURL).autocapitalization(.none)
          if isInsecureLocal {
            Text("⚠️ 这是 http 内网地址：iOS ATS 会拦截明文 http（本地网络例外需在 App 的 Info.plist 开 NSAllowsLocalNetworking，本版未开）。优先用 https 地址（如 DSM 5001 端口，自签证书需在 Safari 先信任）；http 检查会被系统拦下并在下面明示，不会假报在线。")
              .font(.caption).foregroundColor(.orange)
          }
          Button(checking ? "检查中…" : "检查在线状态（六服务探活）") { Task { await check() } }
            .disabled(checking)
          Text(status).foregroundColor(status.hasPrefix("在线") ? .green : .orange)
          ForEach(services, id: \.0) { svc in
            HStack {
              Text(svc.0)
              Spacer()
              Text(svc.1).foregroundColor(svc.2).font(.caption.bold())
            }
          }
          if !snapshotText.isEmpty {
            Text(snapshotText).font(.caption).foregroundColor(.gray)
          }
          Button("打开 NAS 网页") {
            if nasURL.hasPrefix("https://") {
              openWeb = HQProduct(id: "nas", name: "NAS", icon: "🗄️", kind: "web", url: nasURL, note: "")
            } else if nasURL.hasPrefix("http://") {
              status = "http 地址会被 iOS ATS 拦截打不开，请改 https 地址再打开"
            } else { status = "先填 NAS 地址" }
          }
        }
        Text("异常才推：检查不在线时进消息盒 P1，不打扰；在线不发消息。地址只存本机。")
          .font(.caption).foregroundColor(.gray)
      }
      .navigationTitle("NAS")
      .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button("‹ 总部") { dismiss() } } }
      .fullScreenCover(item: $openWeb) { p in HQWebPage(product: p) }
    }
  }
  func probe(_ url: URL) async -> (String, Color) {
    var req = URLRequest(url: url); req.timeoutInterval = 5
    req.httpMethod = "HEAD"
    do {
      let (_, resp) = try await URLSession.shared.data(for: req)
      let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
      switch code {
      case 200...399: return ("在线（HTTP \(code)）", .green)
      case 401, 403: return ("在线·需登录（HTTP \(code)）", .green)
      case 404: return ("服务未开（HTTP 404）", .orange)
      default: return ("异常（HTTP \(code)）", .orange)
      }
    } catch let e as URLError {
      if e.code == .appTransportSecurityRequiresSecureConnection {
        return ("被 ATS 拦截（http 明文）", .red)
      }
      if e.code == .serverCertificateUntrusted || e.code == .secureConnectionFailed {
        return ("证书未信任（服务在，先在 Safari 信任）", .orange)
      }
      return ("不在线（\(e.localizedDescription)）", .red)
    } catch {
      return ("不在线（\(error.localizedDescription)）", .red)
    }
  }
  func check() async {
    guard let base = URL(string: nasURL), nasURL.hasPrefix("http"),
          let host = base.host else { status = "地址不对"; return }
    checking = true; defer { checking = false }
    status = "探活中…"; services = []
    var results: [(String, String, Color)] = []
    await withTaskGroup(of: (Int, String, String, Color).self) { group in
      for (i, svc) in Self.preset.enumerated() {
        group.addTask {
          var c = URLComponents()
          c.scheme = svc.2; c.host = host; c.port = svc.1; c.path = "/"
          guard let u = c.url else { return (i, svc.0, "地址错误", .red) }
          let r = await probe(u)
          return (i, svc.0, r.0, r.1)
        }
      }
      for await r in group { results.append((r.1, r.2, r.3)) }
      // 保持预置顺序
      results.sort { a, b in
        (Self.preset.firstIndex { $0.0 == a.0 } ?? 0) < (Self.preset.firstIndex { $0.0 == b.0 } ?? 0)
      }
    }
    services = results
    let online = results.filter { $0.2 == .green }.count
    status = online > 0 ? "在线（\(online)/\(results.count) 个服务可达）"
                         : "不在线（六服务均不可达，见下）"
    if online == 0 {
      HQMsgBox.post(level: "P1", title: "NAS 异常", body: "NAS 六服务探活均不可达，点总部 NAS 入口查看")
    }
    // snapshot 接入：根目录 snapshot.json 有就显示摘要，没有明示未接通
    var sc = URLComponents(url: base, resolvingAgainstBaseURL: false)
    sc?.path = "/snapshot.json"; sc?.query = nil
    if let su = sc?.url {
      var req = URLRequest(url: su); req.timeoutInterval = 5
      if let (d, resp) = try? await URLSession.shared.data(for: req),
         (resp as? HTTPURLResponse)?.statusCode == 200,
         let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
        let keys = obj.keys.sorted().prefix(8).joined(separator: "、")
        snapshotText = "snapshot 已接通：含 \(keys)"
      } else {
        snapshotText = "snapshot 未接通（主机无 /snapshot.json 或不可达），以上为端口探活结果"
      }
    }
  }
}

// ---------- 赚钱线待回复待办卡 ----------
struct HQMoneyTodo: Codable, Identifiable { var id: String; var text: String; var at: String; var done: Bool }
struct HQMoneyPage: View {
  @Environment(\.dismiss) var dismiss
  @State private var items: [HQMoneyTodo] = {
    guard let d = UserDefaults.standard.data(forKey: "hq-money-todos"),
          let v = try? JSONDecoder().decode([HQMoneyTodo].self, from: d) else { return [] }
    return v
  }()
  @State private var input = ""
  func save() {
    if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: "hq-money-todos") }
  }
  var body: some View {
    NavigationView {
      List {
        Section("待回复（闲鱼/客户消息等）") {
          HStack {
            TextField("记一条待回复", text: $input)
            Button("添加") {
              guard !input.isEmpty else { return }
              items.insert(HQMoneyTodo(id: UUID().uuidString, text: input, at: Date().formatted(), done: false), at: 0)
              input = ""; save()
            }
          }
          if items.filter({ !$0.done }).isEmpty { Text("没有待回复 🎉") }
          ForEach(items) { it in
            HStack {
              Button { if let i = items.firstIndex(where: { $0.id == it.id }) { items[i].done.toggle(); save() } } label: {
                Text(it.done ? "✅" : "⬜️")
              }
              VStack(alignment: .leading) {
                Text(it.text).strikethrough(it.done)
                Text(it.at).font(.caption).foregroundColor(.gray)
              }
            }
          }.onDelete { items.remove(atOffsets: $0); save() }
        }
      }
      .navigationTitle("赚钱线待办")
      .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button("‹ 总部") { dismiss() } } }
    }
  }
}

// ---------- 快捷指令 AppIntent ----------
struct HQFuelIntent: AppIntent {
  static var title: LocalizedStringResource = "查油量"
  static var openAppWhenRun: Bool = true
  func perform() async throws -> some IntentResult {
    UserDefaults.standard.set("fu", forKey: "hq-pending-open")
    return .result()
  }
}
struct HQStockIntent: AppIntent {
  static var title: LocalizedStringResource = "查库存"
  static var openAppWhenRun: Bool = true
  func perform() async throws -> some IntentResult {
    UserDefaults.standard.set("zc", forKey: "hq-pending-open")
    return .result()
  }
}
struct HQAddFuelIntent: AppIntent {
  static var title: LocalizedStringResource = "记加油"
  static var openAppWhenRun: Bool = true
  func perform() async throws -> some IntentResult {
    UserDefaults.standard.set("fu", forKey: "hq-pending-open")
    return .result()
  }
}
struct HQShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(intent: HQFuelIntent(), phrases: ["用\(.applicationName)查油量"], shortTitle: "查油量", systemImageName: "fuelpump")
    AppShortcut(intent: HQStockIntent(), phrases: ["用\(.applicationName)查库存"], shortTitle: "查库存", systemImageName: "shippingbox")
    AppShortcut(intent: HQAddFuelIntent(), phrases: ["用\(.applicationName)记加油"], shortTitle: "记加油", systemImageName: "plus.circle")
  }
}

// ---------- 首页工作台入口卡 ----------
struct HQPlusCard: View {
  var onOpen: (HQProduct) -> Void
  @State private var sheet = ""
  @State private var pendingOpen: HQProduct?
  // 未读数缓存为状态，不在 body 里每次重绘读盘解码消息盒
  @State private var unread = HQMsgBox.unread
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("🧭 今日工作台").font(.system(size: 17 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
        Spacer()
        if unread > 0 {
          Text("消息盒未读 \(unread)").font(.system(size: 12 * HQ_FS())).foregroundColor(.orange)
        }
      }
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
        ForEach([("work", "🧭", "工作台"), ("search", "🔎", "全局搜"), ("scan", "📷", "扫码"),
                 ("clip", "📋", "剪贴板"), ("ticket", "🧾", "录票"), ("msg", "📬", "消息盒"),
                 ("pending", "🕐", "待同步"), ("backup", "💾", "备份"), ("nas", "🗄️", "NAS"),
                 ("money", "💰", "赚钱待办"), ("inbox", "📥", "收件箱"), ("net", "📶", "弱网"),
                 ("accept", "✅", "验收页")], id: \.0) { it in
          Button { sheet = it.0 } label: {
            VStack(spacing: 4) {
              Text(it.1).font(.system(size: 22 * HQ_FS()))
              Text(it.2).font(.system(size: 12 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
            }.frame(maxWidth: .infinity).padding(.vertical, 10)
              .background(Color.white.opacity(0.08)).cornerRadius(12)
          }
        }
      }
    }
    .padding(14).background(HQ_CARD).cornerRadius(16)
    .onAppear { unread = HQMsgBox.unread }
    .onChange(of: sheet) { if $0.isEmpty { unread = HQMsgBox.unread } }
    .fullScreenCover(isPresented: Binding(get: { !sheet.isEmpty }, set: { if !$0 { sheet = "" } }),
                     onDismiss: {
                       // 子页 dismiss+onOpen 同 tick 会与本盖呈现冲突哑火：
                       // 先等本盖退完再打开目标模块
                       if let p = pendingOpen {
                         pendingOpen = nil
                         DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { onOpen(p) }
                       }
                     }) {
      switch sheet {
      case "work": HQWorkbenchPage(onOpen: { pendingOpen = $0 })
      case "search": HQGlobalSearchPage(onOpen: { pendingOpen = $0 })
      case "scan": HQScanPage(onOpen: { pendingOpen = $0 })
      case "clip": HQClipboardPage(onOpen: { pendingOpen = $0 })
      case "ticket": HQTicketPage()
      case "msg": HQMsgBoxPage()
      case "pending": HQPendingPage()
      case "backup": HQFaceGate(title: "加密备份") { HQBackupPage() }
      case "nas": HQFaceGate(title: "NAS") { HQNASPage() }
      case "inbox": HQInboxPage(onOpen: { pendingOpen = $0 })
      case "net": HQNetPage()
      case "accept": HQAcceptPage()
      default: HQFaceGate(title: "赚钱线待办") { HQMoneyPage() }
      }
    }
  }
}

// MARK: - 真 xlsx 生成（与安卓手写 OOXML 同口径：ZIP store + inlineStr，数字列写数值）
// sheets: [(表名, 行)]，首行表头。数字字符串（可解析且无前导零）写数值单元格，可直接求和筛选。
func HQxlsxEscape(_ s: String) -> String {
  // 去 XML 1.0 非法控制字符（备注混入 \u{0} 等会让整表打不开/要修复），
  // 单元格封顶 32767 字（Excel 上限，超了整表损坏）
  let clean = String(s.unicodeScalars.filter {
    $0.value == 0x9 || $0.value == 0xA || $0.value == 0xD || $0.value >= 0x20
  }.map(Character.init))
  return String(clean.prefix(32767))
    .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
    .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
}
func HQcrc32(_ data: Data) -> UInt32 {
  var table = [UInt32](repeating: 0, count: 256)
  for i in 0..<256 { var c = UInt32(i); for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }; table[i] = c }
  var crc: UInt32 = 0xFFFFFFFF
  for b in data { crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
  return crc ^ 0xFFFFFFFF
}
func HQzipStore(_ files: [(String, Data)]) -> Data {
  var out = Data(); var central = Data()
  func u16(_ v: Int) -> Data { var x = UInt16(v).littleEndian; return Data(bytes: &x, count: 2) }
  func u32(_ v: UInt32) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 4) }
  for (name, data) in files {
    let nameData = Data(name.utf8); let crc = HQcrc32(data); let offset = out.count
    out += u32(0x04034b50); out += u16(20); out += u16(0x0800); out += u16(0)
    out += u16(0); out += u16(0x21); out += u32(crc)
    out += u32(UInt32(data.count)); out += u32(UInt32(data.count))
    out += u16(nameData.count); out += u16(0); out += nameData; out += data
    central += u32(0x02014b50); central += u16(20); central += u16(20); central += u16(0x0800)
    central += u16(0); central += u16(0); central += u16(0x21); central += u32(crc)
    central += u32(UInt32(data.count)); central += u32(UInt32(data.count))
    central += u16(nameData.count); central += u16(0); central += u16(0); central += u16(0)
    central += u16(0); central += u32(0); central += u32(UInt32(offset)); central += nameData
  }
  let cdOffset = out.count; out += central
  out += u32(0x06054b50); out += u16(0); out += u16(0)
  out += u16(files.count); out += u16(files.count)
  out += u32(UInt32(central.count)); out += u32(UInt32(cdOffset)); out += u16(0)
  return out
}
func HQcolName(_ i: Int) -> String {
  var n = i + 1; var s = ""
  while n > 0 { let r = (n - 1) % 26; s = String(Character(UnicodeScalar(65 + r)!)) + s; n = (n - 1) / 26 }
  return s
}
struct HQSheet { var name: String; var rows: [[String]]; var merges: [String] = []; var widths: [Double] = [] }
func HQxlsxData(sheets: [(String, [[String]])]) -> Data {
  HQxlsxData(sheets: sheets.map { HQSheet(name: $0.0, rows: $0.1) })
}
func HQxlsxData(sheets: [HQSheet]) -> Data {
  let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
  var files: [(String, Data)] = []
  var ct = head + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
    + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
    + "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
    + "<Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>"
  for i in sheets.indices {
    ct += "<Override PartName=\"/xl/worksheets/sheet\(i + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
  }
  ct += "</Types>"
  files.append(("[Content_Types].xml", Data(ct.utf8)))
  files.append(("_rels/.rels", Data((head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>").utf8)))
  var wb = head + "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheets>"
  var usedNames = Set<String>()
  for (i, s) in sheets.enumerated() {
    var nm = String(s.name.prefix(31)).trimmingCharacters(in: CharacterSet(charactersIn: " '"))
    for ch in ["/", "\\", "?", "*", "[", "]", ":"] { nm = nm.replacingOccurrences(of: ch, with: "-") }
    if nm.trimmingCharacters(in: .whitespaces).isEmpty { nm = "Sheet\(i + 1)" }
    var uniq = nm; var k = 2
    while usedNames.contains(uniq) { uniq = String(nm.prefix(28)) + "-\(k)"; k += 1 }
    usedNames.insert(uniq)
    wb += "<sheet name=\"\(HQxlsxEscape(uniq))\" sheetId=\"\(i + 1)\" r:id=\"rId\(i + 1)\"/>"
  }
  wb += "</sheets></workbook>"
  files.append(("xl/workbook.xml", Data(wb.utf8)))
  var rels = head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
  for i in sheets.indices {
    rels += "<Relationship Id=\"rId\(i + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\(i + 1).xml\"/>"
  }
  rels += "</Relationships>"
  files.append(("xl/_rels/workbook.xml.rels", Data(rels.utf8)))
  for (si, s) in sheets.enumerated() {
    var body = ""
    for (ri, row) in s.rows.enumerated() {
      body += "<row r=\"\(ri + 1)\">"
      for (ci, cell) in row.enumerated() {
        if cell.isEmpty { continue }
        let ref = "\(HQcolName(ci))\(ri + 1)"
        let isNum = cell.range(of: "^-?(0|[1-9][0-9]*)(\\.[0-9]+)?$", options: .regularExpression) != nil && cell.count <= 15
        if isNum, let v = Double(cell) {
          body += "<c r=\"\(ref)\"><v>\(v == v.rounded() && abs(v) < 9e15 ? String(Int64(v)) : String(v))</v></c>"
        } else {
          body += "<c r=\"\(ref)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(HQxlsxEscape(cell))</t></is></c>"
        }
      }
      body += "</row>"
    }
    var cols = ""
    if !s.widths.isEmpty {
      cols = "<cols>" + s.widths.enumerated().map { "<col min=\"\($0.offset + 1)\" max=\"\($0.offset + 1)\" width=\"\($0.element)\" customWidth=\"1\"/>" }.joined() + "</cols>"
    }
    var mergeXml = ""
    if !s.merges.isEmpty {
      mergeXml = "<mergeCells count=\"\(s.merges.count)\">" + s.merges.map { "<mergeCell ref=\"\($0)\"/>" }.joined() + "</mergeCells>"
    }
    let xml = head + "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">" + cols + "<sheetData>" + body + "</sheetData>" + mergeXml + "</worksheet>"
    files.append(("xl/worksheets/sheet\(si + 1).xml", Data(xml.utf8)))
  }
  return HQzipStore(files)
}
