import SwiftUI
import Foundation

// 大明总部原生页 A 组：团队额度墙 / 大明导航 / 模型群聊
// 无自带顶栏（壳会加）。全局色与 HQ_FS()、HQKeychain 由 HQViews.swift 提供，此处不重复定义。
// 接口字段一律宽容解析（数字/字符串混写都吃），避免服务端微调就整页空白。

// MARK: - 宽容解析小工具

private func hqnaString(_ v: Any?) -> String {
  guard let v = v else { return "" }
  if let s = v as? String { return s }
  if let n = v as? NSNumber {
    // 整数不带小数点显示
    if n.doubleValue == Double(n.int64Value) { return String(n.int64Value) }
    return String(n.doubleValue)
  }
  return String(describing: v)
}

private func hqnaDouble(_ v: Any?) -> Double? {
  if let n = v as? NSNumber { return n.doubleValue }
  if let s = v as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
  return nil
}

private func hqnaBool(_ v: Any?, fallback: Bool) -> Bool {
  if let b = v as? Bool { return b }
  if let n = v as? NSNumber { return n.boolValue }
  if let s = v as? String {
    let t = s.lowercased()
    if t == "true" || t == "1" || t == "yes" { return true }
    if t == "false" || t == "0" || t == "no" { return false }
  }
  return fallback
}

// updated_at 可能是 ISO 字符串、"2027-01-01 10:00" 或 epoch 秒/毫秒，统一成短显示
private func hqnaTimeText(_ v: Any?) -> String {
  if let n = hqnaDouble(v), n > 1_000_000_000 {
    let sec = n > 10_000_000_000 ? n / 1000 : n
    let f = DateFormatter()
    f.dateFormat = "MM-dd HH:mm"
    f.timeZone = TimeZone(identifier: "Pacific/Port_Moresby") ?? .current
    return f.string(from: Date(timeIntervalSince1970: sec))
  }
  let s = hqnaString(v).trimmingCharacters(in: .whitespaces)
  if s.isEmpty { return "" }
  let t = s.replacingOccurrences(of: "T", with: " ")
  return String(t.prefix(16))
}

private func hqnaJSON(_ data: Data) -> [String: Any]? {
  (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

// 从各种错误体里抠一句人话：{error:...} / {message:...} / {detail:...}
private func hqnaErrText(_ data: Data) -> String {
  guard let j = hqnaJSON(data) else { return "" }
  for k in ["error", "message", "detail", "msg"] {
    let s = hqnaString(j[k]).trimmingCharacters(in: .whitespaces)
    if !s.isEmpty { return s }
  }
  return ""
}

// MARK: - 1. 团队额度墙

private struct HQNAQuotaRow: Identifiable {
  let id: String          // name（重名时拼序号，见 load）
  let name: String
  let remaining: Double   // 剩余 %
  let used: Double?       // 已用 %
  let resetLabel: String
  let extra: String
  let updatedAt: String
  var color: Color { remaining <= HQQuotaLevel.critical ? .red : (remaining <= HQQuotaLevel.low ? .orange : .green) }
}

struct HQQuotaWallPage: View {
  @Environment(\.scenePhase) private var scenePhase
  @State private var rows: [HQNAQuotaRow] = HQQuotaWallPage.cachedRows()
  @State private var sortMode = 0 // 0剩余高优先 1重置近优先 2低优先
  @State private var fromCache = true
  fileprivate static func cachedRows() -> [HQNAQuotaRow] {
    guard let d = UserDefaults.standard.data(forKey: "hq-quota-wall-cache"),
          let arr = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] else { return [] }
    return parse(arr).sorted { $0.remaining > $1.remaining }
  }
  fileprivate static func parse(_ arr: [[String: Any]]) -> [HQNAQuotaRow] {
    var seen: [String: Int] = [:]
    return arr.compactMap { r in
      let name = hqnaString(r["name"]).trimmingCharacters(in: .whitespaces)
      guard !name.isEmpty, name.count <= 40, let rem = hqnaDouble(r["remaining"]),
            !rem.isNaN, rem >= 0, rem <= 100 else { return nil } // 毒数据行丢弃不毒化整墙
      let n = (seen[name] ?? 0) + 1; seen[name] = n
      let extraRaw = hqnaString(r["extra"]).trimmingCharacters(in: .whitespaces)
      return HQNAQuotaRow(
        id: n == 1 ? name : name + "#\(n)", name: name, remaining: rem,
        used: hqnaDouble(r["used"]),
        resetLabel: hqnaString(r["reset_label"]).trimmingCharacters(in: .whitespaces),
        extra: (extraRaw == "0" || extraRaw.lowercased() == "null") ? "" : extraRaw,
        updatedAt: hqnaTimeText(r["updated_at"]))
    }
  }
  @State private var loading = false
  @State private var triggering = false
  @State private var errorText = ""
  @State private var notice = ""
  @State private var loadedOnce = false

  private var minRow: HQNAQuotaRow? { rows.min(by: { $0.remaining < $1.remaining }) }
  private var sortedRows: [HQNAQuotaRow] {
    switch sortMode {
    case 2: return rows.sorted { $0.remaining < $1.remaining }
    case 1: return rows.sorted { $0.resetLabel < $1.resetLabel }
    default: return rows.sorted { $0.remaining > $1.remaining }
    }
  }
  private var avg: Double {
    rows.isEmpty ? 0 : rows.reduce(0) { $0 + $1.remaining } / Double(rows.count)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        summaryCard
        actionRow
        if !notice.isEmpty {
          Text(notice)
            .font(.system(size: 13 * HQ_FS(), weight: .semibold))
            .foregroundColor(HQ_ACCENT)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if !errorText.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            Text("⚠️ " + errorText)
              .font(.system(size: 14 * HQ_FS()))
              .foregroundColor(.orange)
            Button("重试") { Task { await load() } }
              .font(.system(size: 14 * HQ_FS(), weight: .bold))
              .foregroundColor(HQ_ACCENT)
          }
          .padding(14)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(HQ_CARD)
          .cornerRadius(14)
        }
        if loading && rows.isEmpty {
          HStack(spacing: 10) {
            ProgressView().tint(HQ_ACCENT)
            Text("加载额度中…")
              .font(.system(size: 14 * HQ_FS()))
              .foregroundColor(HQ_TEXT.opacity(0.7))
          }
          .padding(.vertical, 24)
          .frame(maxWidth: .infinity)
        } else if rows.isEmpty && loadedOnce && errorText.isEmpty {
          Text("暂无额度数据，点刷新数据再试。")
            .font(.system(size: 14 * HQ_FS()))
            .foregroundColor(HQ_TEXT.opacity(0.7))
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
        if fromCache && !rows.isEmpty {
          Text("显示上次缓存，正在后台刷新…").font(.system(size: 12 * HQ_FS()))
            .foregroundColor(HQ_TEXT.opacity(0.55))
        }
        if !rows.isEmpty {
          HStack(spacing: 8) {
            Picker("排序", selection: $sortMode) {
              Text("剩余高").tag(0); Text("重置近").tag(1); Text("低优先").tag(2)
            }.pickerStyle(.segmented)
            Button("复制低额度") {
              let low = rows.filter { $0.remaining <= HQQuotaLevel.low }
              UIPasteboard.general.string = low.isEmpty ? "无人低额度"
                : "低额度（≤\(Int(HQQuotaLevel.low))%）：" + low.map {
                    "\($0.name) 剩\(Int($0.remaining.rounded()))% 重置\($0.resetLabel)"
                  }.joined(separator: "；")
              notice = "低额度名单已复制"
            }.font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_ACCENT)
          }
          LazyVStack(spacing: 0) {
            quotaHeader
            ForEach(sortedRows) { row in rowCard(row) }
          }
          .background(HQ_CARD)
          .cornerRadius(14)
        }
      }
      .padding(16)
    }
    .background(LinearGradient(colors: [HQ_BG1, HQ_BG2], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    .refreshable { await load() }
    .task { if !loadedOnce { await load() } }
    .onChange(of: scenePhase) { phase in
      if phase == .active && loadedOnce { Task { await load() } } // 回前台刷新
    }
  }

  private var summaryCard: some View {
    HStack(spacing: 0) {
      summaryItem(title: "人数", value: rows.isEmpty ? "—" : "\(rows.count)")
      summaryItem(title: "最低剩余",
                  value: minRow.map { "\($0.name) \(Int($0.remaining.rounded()))%" } ?? "—")
      summaryItem(title: "平均剩余",
                  value: rows.isEmpty ? "—" : "\(Int(avg.rounded()))%")
    }
    .padding(.vertical, 12)
    .background(HQ_CARD)
    .cornerRadius(14)
    .overlay(RoundedRectangle(cornerRadius: 14).stroke(HQ_GOLD.opacity(0.35), lineWidth: 1))
  }

  private func summaryItem(title: String, value: String) -> some View {
    VStack(spacing: 4) {
      Text(value)
        .font(.system(size: 16 * HQ_FS(), weight: .bold))
        .foregroundColor(HQ_TEXT)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
      Text(title)
        .font(.system(size: 11 * HQ_FS()))
        .foregroundColor(HQ_TEXT.opacity(0.6))
    }
    .frame(maxWidth: .infinity)
  }

  private var actionRow: some View {
    HStack(spacing: 10) {
      Button {
        Task { await load() }
      } label: {
        HStack(spacing: 6) {
          if loading { ProgressView().tint(HQ_ACCENT) }
          Text(loading ? "刷新中…" : "刷新数据")
        }
        .font(.system(size: 14 * HQ_FS(), weight: .semibold))
        .foregroundColor(HQ_ACCENT)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(HQ_CARD).cornerRadius(12)
      }
      .disabled(loading)
      Button {
        Task { await triggerRefresh() }
      } label: {
        HStack(spacing: 6) {
          if triggering { ProgressView().tint(HQ_BG2) }
          Text(triggering ? "触发中…" : "触发全员实查")
        }
        .font(.system(size: 14 * HQ_FS(), weight: .bold))
        .foregroundColor(HQ_BG2)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(HQ_GOLD).cornerRadius(12)
      }
      .disabled(triggering)
      Spacer()
    }
  }

  // 五列表格：名字横排不换行，额外池独立列（主人2027-01-01指出缺额外池+名字竖排）
  private var quotaHeader: some View {
    GeometryReader { geo in
      HStack(spacing: 4) {
        Text("名字").frame(width: geo.size.width * 0.13, alignment: .leading)
        Text("剩余").frame(width: geo.size.width * 0.13, alignment: .leading)
        Text("重置").frame(width: geo.size.width * 0.20, alignment: .leading)
        Text("额外池").frame(width: geo.size.width * 0.34, alignment: .leading)
        Text("更新").frame(width: geo.size.width * 0.20 - 16, alignment: .leading)
      }
      .font(.system(size: 12 * HQ_FS(), weight: .semibold))
      .foregroundColor(HQ_TEXT.opacity(0.6))
      .lineLimit(1)
    }
    .frame(height: 18)
    .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 6)
  }

  private func shortExtra(_ s: String) -> String {
    if s.isEmpty { return "—" }
    var t = s
    if let i = t.firstIndex(of: "（") { t = String(t[..<i]) }
    if let i = t.firstIndex(of: "(") { t = String(t[..<i]) }
    return t.replacingOccurrences(of: " tokens", with: "").trimmingCharacters(in: .whitespaces)
  }
  private func shortReset(_ s: String) -> String {
    var t = s
    if t.count > 10, t.hasPrefix("202") { t = String(t.dropFirst(5)) }
    return t.isEmpty ? "—" : t
  }
  private func shortUpdated(_ s: String) -> String {
    var t = s
    if t.count > 10, t.hasPrefix("202") { t = String(t.dropFirst(5)) }
    return t.isEmpty ? "—" : t
  }

  private func rowCard(_ row: HQNAQuotaRow) -> some View {
    VStack(spacing: 5) {
      GeometryReader { geo in
        HStack(spacing: 4) {
          Text(row.name)
            .font(.system(size: 14 * HQ_FS(), weight: .semibold))
            .foregroundColor(HQ_TEXT)
            .lineLimit(1).minimumScaleFactor(0.75)
            .frame(width: geo.size.width * 0.13, alignment: .leading)
          Text("\(Int(row.remaining.rounded()))%")
            .font(.system(size: 14 * HQ_FS(), weight: .bold))
            .foregroundColor(row.color)
            .lineLimit(1)
            .frame(width: geo.size.width * 0.13, alignment: .leading)
          Text(shortReset(row.resetLabel))
            .font(.system(size: 11 * HQ_FS()))
            .foregroundColor(HQ_TEXT.opacity(0.75))
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(width: geo.size.width * 0.20, alignment: .leading)
          Text(shortExtra(row.extra))
            .font(.system(size: 12 * HQ_FS(), weight: .semibold))
            .foregroundColor(HQ_GOLD)
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(width: geo.size.width * 0.34, alignment: .leading)
          Text(shortUpdated(row.updatedAt) + (hqStale(row.updatedAt) ? " ⚠️" : ""))
            .font(.system(size: 11 * HQ_FS()))
            .foregroundColor(hqStale(row.updatedAt) ? .orange : HQ_TEXT.opacity(0.6))
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(width: geo.size.width * 0.20 - 16, alignment: .leading)
        }
      }
      .frame(height: 20)
      GeometryReader { geo in
        ZStack(alignment: .leading) {
          RoundedRectangle(cornerRadius: 3).fill(HQ_TEXT.opacity(0.15))
          RoundedRectangle(cornerRadius: 3).fill(row.color)
            .frame(width: geo.size.width * CGFloat(min(max(row.remaining, 0), 100)) / 100)
        }
      }
      .frame(height: 5)
    }
    .padding(.horizontal, 12).padding(.vertical, 8)
    .overlay(alignment: .bottom) { Divider().opacity(0.35) }
  }

  @MainActor
  private func load() async {
    if loading { return }
    loading = true
    defer { loading = false; loadedOnce = true }
    guard let url = URL(string: "https://dmteam.vi.gs/quotas-live") else { return }
    var req = URLRequest(url: url)
    req.cachePolicy = .reloadIgnoringLocalCacheData
    req.timeoutInterval = 30
    do {
      let (data, resp) = try await URLSession.shared.data(for: req)
      let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
      guard code == 200, let j = hqnaJSON(data), let arr = j["rows"] as? [[String: Any]] else {
        let detail = hqnaErrText(data)
        errorText = "额度加载失败（HTTP \(code)）" + (detail.isEmpty ? "" : "：" + detail) + "，下拉或点重试。"
        return
      }
      let parsed = Self.parse(arr)
      guard !parsed.isEmpty else {
        errorText = "额度数据校验不合格（空或数值异常），已保留旧数据，下拉重试。"
        return
      }
      rows = parsed.sorted { $0.remaining > $1.remaining }
      fromCache = false
      if let d = try? JSONSerialization.data(withJSONObject: arr) {
        UserDefaults.standard.set(d, forKey: "hq-quota-wall-cache")
      }
      errorText = ""
    } catch {
      errorText = "网络不通，额度没拉下来（" + error.localizedDescription + "），下拉或点重试。"
    }
  }

  @MainActor
  private func triggerRefresh() async {
    if triggering { return }
    triggering = true
    notice = ""
    defer { triggering = false }
    guard let url = URL(string: "https://dmteam.vi.gs/quotas/refresh") else { return }
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = Data("{}".utf8)
    req.timeoutInterval = 30
    do {
      let (data, resp) = try await URLSession.shared.data(for: req)
      let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
      let detail = hqnaErrText(data)
      if code == 429 {
        var wait = ""
        if let j = hqnaJSON(data) {
          let secs = hqnaDouble(j["retry_after"]) ?? hqnaDouble(j["retryAfter"]) ?? hqnaDouble(j["cooldown"])
          if let secs = secs, secs > 0 { wait = "，约 \(Int(secs.rounded())) 秒后再试" }
        }
        notice = "⏳ 全员实查冷却中，刚触发过" + wait + "。" + (detail.isEmpty ? "" : detail)
      } else if (200...299).contains(code) {
        notice = "✅ 已触发全员实查，各人回推后自动刷新（稍等十几秒）。"
        // 回推需要时间：先拉一次，隔 8 秒再拉一次
        await load()
        try? await Task.sleep(nanoseconds: 8_000_000_000)
        await load()
      } else {
        notice = "⚠️ 触发失败（HTTP \(code)）" + (detail.isEmpty ? "" : "：" + detail) + "，稍后再试。"
      }
    } catch {
      notice = "⚠️ 触发失败，网络不通（" + error.localizedDescription + "），稍后再试。"
    }
  }
}

// MARK: - 2. 大明导航（原生目录）

private struct HQNavItem: Identifiable {
  let id: String
  let name: String
  let icon: String
  let section: String   // work / life / study / ai
  let desc: String
  let url: String       // 空 = 总部内模块，无外链
  let keywords: String  // 搜索关键词（空格分隔）
  let versionURL: String // 空 = 不拉版本徽标
}

private let HQNA_NAV_ITEMS: [HQNavItem] = [
  // 工作
  HQNavItem(id: "zc", name: "智仓管家", icon: "📦", section: "work",
            desc: "仓库库存、出入库、AI 库存预测", url: "https://kg.vi.gs",
            keywords: "仓库 库存 物资 出入库 智仓 kg", versionURL: "https://kg.vi.gs/version.json"),
  HQNavItem(id: "fu", name: "油管家", icon: "⛽", section: "work",
            desc: "柴油加油记录、油罐库存预警", url: "https://you.vi.gs",
            keywords: "柴油 加油 油罐 you", versionURL: "https://you.vi.gs/version.json"),
  HQNavItem(id: "lk", name: "灵控", icon: "🖥️", section: "work",
            desc: "远程控制电脑", url: "https://lk.vi.gs",
            keywords: "远程 电脑 控制 lk", versionURL: ""),
  HQNavItem(id: "so", name: "物资搜索", icon: "🔍", section: "work",
            desc: "搜物资在哪个仓、还有多少", url: "https://so.vi.gs",
            keywords: "搜索 物资 查找 so", versionURL: "https://so.vi.gs/"),
  HQNavItem(id: "ku", name: "智仓销售版", icon: "🏪", section: "work",
            desc: "智仓对外销售版", url: "https://ku.vi.gs",
            keywords: "销售 智仓 ku", versionURL: ""),
  HQNavItem(id: "tools", name: "工具箱", icon: "🧰", section: "work",
            desc: "计算器、换算、时间戳等常用工具", url: "",
            keywords: "工具 计算 换算 时间戳", versionURL: ""),
  // 独立查码入口已删：查码在邮箱大师内（下方邮箱大师）
  HQNavItem(id: "mail", name: "邮箱大师", icon: "✉️", section: "work",
            desc: "多邮箱收发管理", url: "https://m.vi.gs",
            keywords: "邮箱 邮件 收发 m", versionURL: ""),
  // 生活
  HQNavItem(id: "zb", name: "小账本", icon: "📒", section: "life",
            desc: "日常记账、收支统计（内嵌对齐安卓v1.81）", url: "https://zb.vi.gs/app/",
            keywords: "记账 账本 钱 zb", versionURL: "https://zb.vi.gs/version.json"),
  HQNavItem(id: "jk", name: "家康记", icon: "🏥", section: "life",
            desc: "家人健康记录（内嵌对齐安卓v1.10）", url: "https://jk.vi.gs/App/",
            keywords: "健康 家人 jk", versionURL: "https://jk.vi.gs/App/version.json"),
  HQNavItem(id: "fitness", name: "健身", icon: "💪", section: "life",
            desc: "健身打卡与记录", url: "",
            keywords: "健身 锻炼 运动 打卡", versionURL: ""),
  HQNavItem(id: "mx", name: "密匣", icon: "🔐", section: "life",
            desc: "2FA 验证器与密保", url: "https://mx.vi.gs",
            keywords: "密匣 2fa 验证器 密码 mx", versionURL: ""),
  HQNavItem(id: "dj", name: "短剧", icon: "🎬", section: "life",
            desc: "大明短剧，竖屏追剧", url: "https://dj.vi.gs",
            keywords: "短剧 视频 追剧 dj", versionURL: ""),
  // 学习
  HQNavItem(id: "fy", name: "快译", icon: "🌐", section: "study",
            desc: "工地中英快译、短语库", url: "https://fy.vi.gs",
            keywords: "翻译 英文 工地 fy", versionURL: "https://fy.vi.gs/version.json"),
  HQNavItem(id: "study", name: "学习", icon: "📚", section: "study",
            desc: "学习资料与进度", url: "",
            keywords: "学习 资料 课程", versionURL: ""),
  HQNavItem(id: "study-park", name: "学习乐园", icon: "🎓", section: "study",
            desc: "边玩边学的学习乐园", url: "",
            keywords: "学习乐园 乐园 练习", versionURL: ""),
  // AI
  HQNavItem(id: "bl", name: "Ai伴侣", icon: "💬", section: "ai",
            desc: "AI 伴侣聊天", url: "https://bl.vi.gs",
            keywords: "伴侣 ai 聊天 bl", versionURL: ""),
  HQNavItem(id: "muse", name: "Muse安卓版", icon: "✨", section: "ai",
            desc: "Muse 安卓版与切号下载", url: "https://muse.vi.gs",
            keywords: "muse 安卓 切号 下载", versionURL: ""),
]

struct HQNavPage: View {
  @State private var query = ""
  @State private var openItem: HQProduct?
  @State private var section = "all"   // all / work / life / study / ai
  @State private var versions: [String: String] = [:]  // item.id -> 版本号
  @State private var hint = ""

  private let sections: [(String, String)] = [
    ("all", "全部"), ("work", "工作"), ("life", "生活"), ("study", "学习"), ("ai", "AI"),
  ]

  private func sectionLabel(_ s: String) -> String {
    switch s {
    case "work": return "工作"
    case "life": return "生活"
    case "study": return "学习"
    case "ai": return "AI"
    default: return s
    }
  }

  private var filtered: [HQNavItem] {
    let q = query.trimmingCharacters(in: .whitespaces).lowercased()
    return HQNA_NAV_ITEMS.filter { item in
      if section != "all" && item.section != section { return false }
      if q.isEmpty { return true }
      let hay = (item.name + " " + item.desc + " " + item.keywords + " " + item.url).lowercased()
      return q.split(separator: " ").allSatisfy { hay.contains($0) }
    }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        searchBox
        chipRow
        if !hint.isEmpty {
          Text(hint)
            .font(.system(size: 13 * HQ_FS()))
            .foregroundColor(HQ_ACCENT)
        }
        if filtered.isEmpty {
          Text("没有匹配的产品，换个关键词或分区试试。")
            .font(.system(size: 14 * HQ_FS()))
            .foregroundColor(HQ_TEXT.opacity(0.7))
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        } else {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 152), spacing: 12)], spacing: 12) {
            ForEach(filtered) { item in card(item) }
          }
        }
      }
      .padding(16)
    }
    .background(LinearGradient(colors: [HQ_BG1, HQ_BG2], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    .task { await loadVersions() }
    .fullScreenCover(item: $openItem) { p in HQWebPage(product: p) }
  }

  private var searchBox: some View {
    HStack(spacing: 8) {
      Text("🔍").font(.system(size: 15 * HQ_FS()))
      TextField("搜产品：名字 / 关键词 / 域名", text: $query)
        .font(.system(size: 15 * HQ_FS()))
        .foregroundColor(HQ_TEXT)
        .autocorrectionDisabled(true)
        .textInputAutocapitalization(.never)
      if !query.isEmpty {
        Button("✕") { query = "" }
          .foregroundColor(HQ_TEXT.opacity(0.6))
          .font(.system(size: 14 * HQ_FS(), weight: .bold))
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 10)
    .background(HQ_CARD)
    .cornerRadius(12)
  }

  private var chipRow: some View {
    HStack(spacing: 8) {
      ForEach(sections, id: \.0) { s in
        Button(s.1) { section = s.0 }
          .font(.system(size: 13 * HQ_FS(), weight: section == s.0 ? .bold : .regular))
          .foregroundColor(section == s.0 ? HQ_BG2 : HQ_TEXT)
          .padding(.horizontal, 14).padding(.vertical, 7)
          .background(section == s.0 ? HQ_GOLD : HQ_CARD)
          .cornerRadius(16)
      }
      Spacer()
      Text("\(filtered.count) 个")
        .font(.system(size: 12 * HQ_FS()))
        .foregroundColor(HQ_TEXT.opacity(0.55))
    }
  }

  private func card(_ item: HQNavItem) -> some View {
    Button {
      if !item.url.isEmpty {
        hint = ""
        // 总部内嵌打开，不跳 Safari 丢上下文
        openItem = HQProduct(id: "nav-" + item.id, name: item.name, icon: item.icon,
                             kind: "web", url: item.url, note: "")
      } else {
        hint = "「" + item.name + "」在总部内打开（壳内模块），这里没有外链，回总部首页点它。"
      }
    } label: {
      VStack(alignment: .leading, spacing: 6) {
        HStack(alignment: .top) {
          Text(item.icon).font(.system(size: 26 * HQ_FS()))
          Spacer()
          if let v = versions[item.id], !v.isEmpty {
            Text("v" + v)
              .font(.system(size: 10 * HQ_FS(), weight: .bold))
              .foregroundColor(HQ_BG2)
              .padding(.horizontal, 6).padding(.vertical, 2)
              .background(HQ_GOLD)
              .cornerRadius(8)
          }
        }
        Text(item.name)
          .font(.system(size: 16 * HQ_FS(), weight: .bold))
          .foregroundColor(HQ_TEXT)
          .lineLimit(1)
        Text(item.desc)
          .font(.system(size: 12 * HQ_FS()))
          .foregroundColor(HQ_TEXT.opacity(0.65))
          .lineLimit(2)
          .multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: 6) {
          Text(sectionLabel(item.section))
            .font(.system(size: 10 * HQ_FS(), weight: .semibold))
            .foregroundColor(HQ_ACCENT)
          Text(item.url.isEmpty ? "总部内模块" : item.url.replacingOccurrences(of: "https://", with: ""))
            .font(.system(size: 10 * HQ_FS()))
            .foregroundColor(HQ_TEXT.opacity(0.5))
            .lineLimit(1)
        }
      }
      .padding(14)
      .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
      .background(HQ_CARD)
      .cornerRadius(16)
      .overlay(RoundedRectangle(cornerRadius: 16).stroke(HQ_GOLD.opacity(0.30), lineWidth: 1))
    }
    .buttonStyle(.plain)
  }

  // 异步拉 kg/fy/you 的 version.json 显示版本徽标，失败就不显示，不打扰
  @MainActor
  private func loadVersions() async {
    let targets = HQNA_NAV_ITEMS.filter { !$0.versionURL.isEmpty }
    await withTaskGroup(of: (String, String?).self) { group in
      for item in targets {
        group.addTask {
          guard let url = URL(string: item.versionURL) else { return (item.id, nil) }
          var req = URLRequest(url: url)
          req.cachePolicy = .reloadIgnoringLocalCacheData
          req.timeoutInterval = 15
          guard let (data, resp) = try? await URLSession.shared.data(for: req),
                (resp as? HTTPURLResponse)?.statusCode == 200 else { return (item.id, nil) }
          if let j = hqnaJSON(data) {
            let v = hqnaString(j["versionName"]).trimmingCharacters(in: .whitespaces)
            let v2 = v.isEmpty ? hqnaString(j["version"]).trimmingCharacters(in: .whitespaces) : v
            return (item.id, v2.isEmpty ? nil : v2)
          }
          // 搜索站无 version.json（SPA 兜底回首页），版本在首页 app.js?v=x.y.z
          let html = String(data: data, encoding: .utf8) ?? ""
          if let r = html.range(of: "app\\.js\\?v=([0-9]+\\.[0-9]+\\.[0-9]+)",
                                options: .regularExpression) {
            let hit = String(html[r])
            return (item.id, hit.components(separatedBy: "=v").last)
          }
          return (item.id, nil)
        }
      }
      for await (id, v) in group {
        if let v = v { versions[id] = v }
      }
    }
  }
}

// MARK: - 3. 模型群聊（原生）

private struct HQGroupMember: Identifiable {
  let id: String
  let name: String
  let role: String
  let model: String
  let configured: Bool
  var isTokenHub: Bool {
    (name + " " + role + " " + model).lowercased().contains("tokenhub")
  }
  var isDefaultOnKind: Bool {
    let t = (name + " " + role + " " + model).lowercased()
    return t.contains("gemini") || t.contains("groq") || t.contains("glm")
  }
}

private struct HQGroupMsg: Identifiable, Codable {
  var id: String = UUID().uuidString
  var role: String     // user / assistant / system
  var sender: String   // 显示名（主人 / 成员名 / 系统）
  var content: String
  var ts: Double = Date().timeIntervalSince1970
}

struct HQModelGroupPage: View {
  @State private var members: [HQGroupMember] = []
  @State private var enabled: Set<String> = []
  @State private var password = ""
  @State private var passwordInput = ""
  @State private var passwordRequired = true
  @State private var showPassForm = false
  @State private var statusLoading = false
  @State private var statusError = ""
  @State private var history: [HQGroupMsg] = []
  @State private var input = ""
  @State private var sending = false
  @State private var waitingName = ""
  @State private var notice = ""
  @State private var showMembers = true
  @State private var loadedOnce = false
  @State private var confirmClear = false

  private let historyKey = "hq-qun-history-v1"
  private let enabledKey = "hq-qun-enabled-v1"
  private let enabledInitKey = "hq-qun-enabled-init-v1"

  private var enabledMembers: [HQGroupMember] {
    members.filter { enabled.contains($0.id) && $0.configured }
  }
  private var needPassword: Bool { passwordRequired && password.isEmpty }

  var body: some View {
    VStack(spacing: 0) {
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            memberCard
            if showPassForm || needPassword { passwordCard }
            if !notice.isEmpty {
              Text(notice)
                .font(.system(size: 13 * HQ_FS(), weight: .semibold))
                .foregroundColor(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if history.isEmpty {
              Text("还没有聊天记录。打开上面的成员开关发一句，或用 @成员名 精确点名某一位回复。")
                .font(.system(size: 13 * HQ_FS()))
                .foregroundColor(HQ_TEXT.opacity(0.6))
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity)
            }
            LazyVStack(alignment: .leading, spacing: 12) {
              ForEach(history) { msg in bubble(msg) }
            }
            if !waitingName.isEmpty {
              HStack(spacing: 8) {
                ProgressView().tint(HQ_ACCENT)
                Text(waitingName + " 思考中…")
                  .font(.system(size: 13 * HQ_FS()))
                  .foregroundColor(HQ_TEXT.opacity(0.7))
              }
              .padding(.vertical, 4)
            }
            Color.clear.frame(height: 1).id("hq-qun-bottom")
          }
          .padding(16)
        }
        .onChange(of: history.count) { _ in
          withAnimation { proxy.scrollTo("hq-qun-bottom", anchor: .bottom) }
        }
        .onChange(of: waitingName) { _ in
          withAnimation { proxy.scrollTo("hq-qun-bottom", anchor: .bottom) }
        }
      }
      inputBar
    }
    .background(LinearGradient(colors: [HQ_BG1, HQ_BG2], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    .confirmationDialog("清空全部聊天记录？不能恢复。", isPresented: $confirmClear,
                        titleVisibility: .visible) {
      Button("清空", role: .destructive) { history = []; saveHistory(); notice = "" }
      Button("取消", role: .cancel) {}
    }
    .task {
      if !loadedOnce {
        loadedOnce = true
        password = HQKeychain.get("qun-pass")
        loadHistory()
        await loadStatus()
      }
    }
  }

  // MARK: 成员区

  private var memberCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        Text("🤖 群成员")
          .font(.system(size: 16 * HQ_FS(), weight: .bold))
          .foregroundColor(HQ_TEXT)
        Text(members.isEmpty ? "" : "已开 \(enabledMembers.count)/\(members.count)")
          .font(.system(size: 12 * HQ_FS()))
          .foregroundColor(HQ_TEXT.opacity(0.6))
        Spacer()
        Button(showMembers ? "收起" : "展开") { showMembers.toggle() }
          .font(.system(size: 13 * HQ_FS(), weight: .semibold))
          .foregroundColor(HQ_ACCENT)
        Button("刷新") { Task { await loadStatus() } }
          .font(.system(size: 13 * HQ_FS(), weight: .semibold))
          .foregroundColor(HQ_ACCENT)
          .disabled(statusLoading)
        Button("改口令") {
          passwordInput = password
          showPassForm.toggle()
        }
        .font(.system(size: 13 * HQ_FS(), weight: .semibold))
        .foregroundColor(HQ_ACCENT)
      }
      if statusLoading && members.isEmpty {
        HStack(spacing: 8) {
          ProgressView().tint(HQ_ACCENT)
          Text("加载成员中…")
            .font(.system(size: 13 * HQ_FS()))
            .foregroundColor(HQ_TEXT.opacity(0.7))
        }
      }
      if !statusError.isEmpty {
        HStack(spacing: 10) {
          Text("⚠️ " + statusError)
            .font(.system(size: 13 * HQ_FS()))
            .foregroundColor(.orange)
          Button("重试") { Task { await loadStatus() } }
            .font(.system(size: 13 * HQ_FS(), weight: .bold))
            .foregroundColor(HQ_ACCENT)
        }
      }
      if showMembers {
        ForEach(members) { m in memberRow(m) }
        if !members.isEmpty {
          Text("开关开着的成员会依次回复；TokenHub 类默认关，用 @名字 点名才回。")
            .font(.system(size: 11 * HQ_FS()))
            .foregroundColor(HQ_TEXT.opacity(0.5))
        }
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(HQ_CARD)
    .cornerRadius(14)
  }

  private func memberRow(_ m: HQGroupMember) -> some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(m.name)
            .font(.system(size: 14 * HQ_FS(), weight: .semibold))
            .foregroundColor(HQ_TEXT)
            .lineLimit(1)
          if !m.configured {
            Text("未配置")
              .font(.system(size: 10 * HQ_FS(), weight: .bold))
              .foregroundColor(.orange)
          }
        }
        let sub = [m.role, m.model].filter { !$0.isEmpty }.joined(separator: " · ")
        if !sub.isEmpty {
          Text(sub)
            .font(.system(size: 11 * HQ_FS()))
            .foregroundColor(HQ_TEXT.opacity(0.55))
            .lineLimit(1)
        }
      }
      Spacer()
      Toggle("", isOn: Binding(
        get: { enabled.contains(m.id) },
        set: { on in
          if on { enabled.insert(m.id) } else { enabled.remove(m.id) }
          saveEnabled()
        }
      ))
      .labelsHidden()
      .tint(HQ_GOLD)
      .disabled(!m.configured)
    }
  }

  private var passwordCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(needPassword ? "🔑 先输入群口令" : "🔑 修改群口令")
        .font(.system(size: 15 * HQ_FS(), weight: .bold))
        .foregroundColor(HQ_TEXT)
      Text("口令只存本机钥匙串，不上传别处。")
        .font(.system(size: 12 * HQ_FS()))
        .foregroundColor(HQ_TEXT.opacity(0.6))
      HStack(spacing: 10) {
        SecureField("群口令", text: $passwordInput)
          .font(.system(size: 15 * HQ_FS()))
          .foregroundColor(HQ_TEXT)
          .autocorrectionDisabled(true)
          .textInputAutocapitalization(.never)
          .padding(.horizontal, 12).padding(.vertical, 10)
          .background(HQ_TEXT.opacity(0.08))
          .cornerRadius(10)
        Button("保存") {
          let v = passwordInput.trimmingCharacters(in: .whitespaces)
          password = v
          HQKeychain.set("qun-pass", v)
          showPassForm = false
          notice = v.isEmpty ? "口令已清空。" : "✅ 口令已保存，可以聊天了。"
        }
        .font(.system(size: 14 * HQ_FS(), weight: .bold))
        .foregroundColor(HQ_BG2)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(HQ_GOLD)
        .cornerRadius(10)
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(HQ_CARD)
    .cornerRadius(14)
    .overlay(RoundedRectangle(cornerRadius: 14).stroke(HQ_GOLD.opacity(0.45), lineWidth: 1))
  }

  // MARK: 聊天区

  private func bubble(_ msg: HQGroupMsg) -> some View {
    HStack {
      if msg.role == "user" { Spacer(minLength: 40) }
      VStack(alignment: msg.role == "user" ? .trailing : .leading, spacing: 4) {
        Text(msg.sender)
          .font(.system(size: 11 * HQ_FS(), weight: .semibold))
          .foregroundColor(msg.role == "system" ? .orange : HQ_ACCENT)
        Text(msg.content)
          .font(.system(size: 15 * HQ_FS()))
          .foregroundColor(msg.role == "user" ? HQ_BG2 : HQ_TEXT)
          .textSelection(.enabled)
          .padding(.horizontal, 12).padding(.vertical, 9)
          .background(msg.role == "user" ? HQ_GOLD : HQ_CARD)
          .cornerRadius(14)
      }
      if msg.role != "user" { Spacer(minLength: 40) }
    }
    .frame(maxWidth: .infinity, alignment: msg.role == "user" ? .trailing : .leading)
  }

  private var inputBar: some View {
    VStack(spacing: 8) {
      HStack(alignment: .bottom, spacing: 10) {
        TextField(needPassword ? "先在上方输入群口令" : "发消息，@成员名 可点名", text: $input, axis: .vertical)
          .font(.system(size: 15 * HQ_FS()))
          .foregroundColor(HQ_TEXT)
          .lineLimit(1...4)
          .padding(.horizontal, 12).padding(.vertical, 10)
          .background(HQ_CARD)
          .cornerRadius(12)
          .disabled(sending || needPassword)
        Button {
          Task { await send() }
        } label: {
          Text(sending ? "回复中" : "发送")
            .font(.system(size: 15 * HQ_FS(), weight: .bold))
            .foregroundColor(HQ_BG2)
            .padding(.horizontal, 18).padding(.vertical, 11)
            .background(HQ_GOLD)
            .cornerRadius(12)
        }
        .disabled(sending || needPassword || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      HStack {
        Text(enabledMembers.isEmpty ? "当前没有已开启成员，用 @名字 点名" : "将回复：" + enabledMembers.map { $0.name }.joined(separator: "、"))
          .font(.system(size: 11 * HQ_FS()))
          .foregroundColor(HQ_TEXT.opacity(0.55))
          .lineLimit(1)
        Spacer()
        if !history.isEmpty {
          Button("清空记录") { confirmClear = true }
          .font(.system(size: 12 * HQ_FS(), weight: .semibold))
          .foregroundColor(.orange)
          .disabled(sending)
        }
      }
    }
    .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12)
    .background(HQ_BG2.opacity(0.92))
  }

  // MARK: 数据

  @MainActor
  private func loadStatus() async {
    if statusLoading { return }
    statusLoading = true
    defer { statusLoading = false }
    guard let url = URL(string: "https://qun.vi.gs/api/status") else { return }
    var req = URLRequest(url: url)
    req.cachePolicy = .reloadIgnoringLocalCacheData
    req.timeoutInterval = 30
    do {
      let (data, resp) = try await URLSession.shared.data(for: req)
      let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
      guard code == 200, let j = hqnaJSON(data), let dict = j["members"] as? [String: Any] else {
        let detail = hqnaErrText(data)
        statusError = "成员加载失败（HTTP \(code)）" + (detail.isEmpty ? "" : "：" + detail)
        return
      }
      passwordRequired = hqnaBool(j["passwordRequired"], fallback: true)
      var list: [HQGroupMember] = dict.compactMap { (id, v) in
        guard let m = v as? [String: Any] else { return nil }
        let name = hqnaString(m["name"]).trimmingCharacters(in: .whitespaces)
        return HQGroupMember(
          id: id,
          name: name.isEmpty ? id : name,
          role: hqnaString(m["role"]).trimmingCharacters(in: .whitespaces),
          model: hqnaString(m["model"]).trimmingCharacters(in: .whitespaces),
          configured: hqnaBool(m["configured"], fallback: true)
        )
      }
      list.sort {
        if $0.configured != $1.configured { return $0.configured && !$1.configured }
        return $0.name.localizedCompare($1.name) == .orderedAscending
      }
      members = list
      statusError = ""
      applyDefaultEnabledIfNeeded()
    } catch {
      statusError = "网络不通，成员没拉下来（" + error.localizedDescription + "）"
    }
  }

  // 首次默认开关：开 Gemini/Groq/GLM 类，TokenHub 类默认关靠 @ 触发；
  // 一类标记都没有时，全默认关、只开前 3 个已配置成员。之后以用户开关为准并持久化。
  private func applyDefaultEnabledIfNeeded() {
    let ud = UserDefaults.standard
    if ud.bool(forKey: enabledInitKey) {
      enabled = Set(ud.stringArray(forKey: enabledKey) ?? [])
      return
    }
    let marked = members.filter { $0.configured && $0.isDefaultOnKind && !$0.isTokenHub }
    if !marked.isEmpty {
      enabled = Set(marked.map { $0.id })
    } else {
      enabled = Set(members.filter { $0.configured }.prefix(3).map { $0.id })
    }
    saveEnabled()
  }

  private func saveEnabled() {
    let ud = UserDefaults.standard
    ud.set(Array(enabled), forKey: enabledKey)
    ud.set(true, forKey: enabledInitKey)
  }

  private func loadHistory() {
    guard let data = UserDefaults.standard.data(forKey: historyKey),
          let list = try? JSONDecoder().decode([HQGroupMsg].self, from: data) else { return }
    history = list
  }

  private func saveHistory() {
    // 只留最近 200 条，防无限膨胀
    if history.count > 200 { history = Array(history.suffix(200)) }
    if let data = try? JSONEncoder().encode(history) {
      UserDefaults.standard.set(data, forKey: historyKey)
    }
  }

  // @成员名 精确触发：按在文中出现顺序，长名字优先防短名抢匹配
  private func mentionedMembers(in text: String) -> [HQGroupMember] {
    var hits: [(Int, HQGroupMember)] = []
    for m in members where m.configured {
      if let r = text.range(of: "@" + m.name) {
        hits.append((text.distance(from: text.startIndex, to: r.lowerBound), m))
      }
    }
    return hits.sorted { $0.0 < $1.0 }.map { $0.1 }
  }

  @MainActor
  private func send() async {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !sending else { return }
    if needPassword {
      notice = "先输入群口令再发。"
      showPassForm = true
      return
    }
    let mentioned = mentionedMembers(in: text)
    let targets = mentioned.isEmpty ? enabledMembers : mentioned
    guard !targets.isEmpty else {
      notice = "没有可回复的成员：先打开至少一个成员开关，或用 @成员名 点名（成员未加载时点刷新）。"
      return
    }
    notice = ""
    input = ""
    sending = true
    history.append(HQGroupMsg(role: "user", sender: "主人", content: text))
    saveHistory()
    // 本轮上下文：最近 20 条 user/assistant（含刚发的），本轮新回复逐个追加进去
    var context: [[String: String]] = history
      .filter { $0.role == "user" || $0.role == "assistant" }
      .suffix(20)
      .map { ["role": $0.role, "content": $0.content] }
    for member in targets {
      waitingName = member.name
      let result = await chat(member: member, messages: context)
      waitingName = ""
      switch result {
      case .success(let reply):
        history.append(HQGroupMsg(role: "assistant", sender: member.name, content: reply))
        context.append(["role": "assistant", "content": reply])
        saveHistory()
      case .failure(let code, let message):
        history.append(HQGroupMsg(role: "system", sender: "系统", content: message))
        saveHistory()
        if code == 401 {
          notice = "群口令不对，重新输入口令后再发。"
          passwordInput = ""
          password = ""
          HQKeychain.delete("qun-pass")  // 错口令不留钥匙串，下次进页不重复失败
          showPassForm = true
          sending = false
          return
        }
        if code == 429 {
          notice = "被限流了（429），等一会儿再发。"
          sending = false
          return
        }
        // 502 等单成员故障：明示后继续下一位
      }
    }
    sending = false
  }

  private enum HQChatResult {
    case success(String)
    case failure(Int, String)
  }

  private func chat(member: HQGroupMember, messages: [[String: String]]) async -> HQChatResult {
    guard let url = URL(string: "https://qun.vi.gs/api/chat") else {
      return .failure(0, member.name + "：地址错误")
    }
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if !password.isEmpty {
      req.setValue(password, forHTTPHeaderField: "x-group-password")
    }
    req.timeoutInterval = 120
    let body: [String: Any] = ["member": member.id, "messages": messages]
    req.httpBody = try? JSONSerialization.data(withJSONObject: body)
    do {
      let (data, resp) = try await URLSession.shared.data(for: req)
      let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
      let detail = hqnaErrText(data)
      switch code {
      case 200...299:
        if let reply = parseReply(data), !reply.isEmpty {
          return .success(reply)
        }
        return .failure(code, member.name + "：回复为空或格式看不懂，稍后再试。")
      case 401:
        return .failure(401, member.name + "：口令不对（401）" + (detail.isEmpty ? "" : "，" + detail))
      case 429:
        return .failure(429, member.name + "：请求太频繁被限流（429）" + (detail.isEmpty ? "" : "，" + detail) + "，等一会儿再发。")
      case 502:
        return .failure(502, member.name + "：上游模型服务暂时不可用（502）" + (detail.isEmpty ? "" : "，" + detail) + "，稍后重试。")
      default:
        return .failure(code, member.name + "：请求失败（HTTP \(code)）" + (detail.isEmpty ? "" : "：" + detail))
      }
    } catch {
      return .failure(0, member.name + "：网络不通（" + error.localizedDescription + "）")
    }
  }

  // 回复体宽容解析：reply/content/text/answer/message.content/choices[0].message.content
  private func parseReply(_ data: Data) -> String? {
    guard let j = hqnaJSON(data) else {
      let s = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
      return (s?.isEmpty == false) ? s : nil
    }
    for k in ["reply", "content", "text", "answer"] {
      let s = hqnaString(j[k]).trimmingCharacters(in: .whitespacesAndNewlines)
      if !s.isEmpty { return s }
    }
    if let m = j["message"] as? [String: Any] {
      let s = hqnaString(m["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
      if !s.isEmpty { return s }
    }
    if let choices = j["choices"] as? [[String: Any]], let first = choices.first {
      if let m = first["message"] as? [String: Any] {
        let s = hqnaString(m["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.isEmpty { return s }
      }
      let s = hqnaString(first["text"]).trimmingCharacters(in: .whitespacesAndNewlines)
      if !s.isEmpty { return s }
    }
    return nil
  }
}
