import Foundation
import Security
import CryptoKit
import UIKit
import UserNotifications

// 大明油管家 iOS 原生核心版
// 云端接口（核对私有仓 products/fuel/v1.0.24 worker + ADMIN-API.md，2027-01-01 复核源码）：
//   基址 https://daming-fuel-sync.ijw90000.workers.dev
//   鉴权：统一账号令牌 x-token（与智仓共用，服务端验签，认 /admin/*）；
//   管理员密钥 x-admin-key 兜底（成员管理 /auth/members 只认它或管理员用户令牌，统一令牌不认）；
//   密钥不硬编码、不进包
//   GET  /admin/records?collection=refuels|usages|adjusts|equipments&limit=2000
//   GET  /admin/status
//   POST /admin/usage  {plate|name, liters, operator, time?, km?, hours?, meterBefore?, meterAfter?,
//                       ledgers?, handler?, purpose?, note?, category?} -> {ok, duplicate, record, equipment?}
//                       name 报别名也能对上档案、记录归一主名（服务端 findEquipment 认 aliases）
//   POST /admin/refuel {operator, liters, time?, supplier?, note?, bol?, fuelType?, meterBefore?, meterAfter?, handler?}
//   POST /admin/adjust {time(须带时刻，如 2026-12-01T23:59), measured, system?, note?, dedupeKey?, operator}
//   POST /admin/equipment-model {plate?, name, newName?, category, aliases?, aliasesReplace?, operator}
//                       新增/改名/改类别/别名整表替换，同步该车全部台账；无档案自动建档
//   POST /admin/merge-equipment {fromPlate|fromName, toPlate|toName, operator} 改车牌时并档移台账
//   GET/POST /auth/members、POST /auth/members/{email,disable,reset,role}（x-admin-key 或管理员 PIN）
//   PIN 登录（/auth/login，x-user-token 存 Keychain）后走 /sync ping 全量读：
//   不受 records 2000 上限、带 meta.lowThreshold 与服务端提醒统一口径；
//   管理员 PIN 还可经 /sync 只推 meta 改提醒值、编辑单条记录，操作密码走
//   /auth/op-verify 服务端校验（未配置/断网回落本机自设哈希，见设置页）。
//   邮件备份 /backup 只认同步口令/管理员用户令牌，iOS 走系统邮件带附件发送。
// 离线优先：记录缓存落盘打开即显；写入遇网络失败进本机队列，联网/同步时按序补发，
//   服务端 duplicate 判重兜底不重复记。剩余油量按 H5 computeStock 同口径走账。
@MainActor final class FUStore: ObservableObject {
  @Published var hasKey = false  // 已连接（统一账号令牌或兜底管理员密钥任一可用）
  @Published var hasAdminKey = false  // 已存管理员密钥（成员管理需要）
  @Published var accountName = ""
  var authToken = ""
  @Published var busy = false
  @Published var msg = ""
  // 数据版本：任一台账数组变更即 +1，remaining/filtered/设备汇总按版本缓存，
  // body 反复读不再全量排序走账（弱机滚动卡顿根因之一）。
  private(set) var dataVersion = 0
  @Published var usages: [FURow] = [] { didSet { dataVersion += 1 } }
  @Published var refuels: [FURow] = [] { didSet { dataVersion += 1 } }
  @Published var adjusts: [FURow] = [] { didSet { dataVersion += 1 } }
  @Published var equipments: [FURow] = [] { didSet { dataVersion += 1 } }
  private var remainingCache: (version: Int, value: Double)? = nil
  private var filterCache: [String: (version: Int, rows: [FURow])] = [:]
  private var equipSubCache: [String: (version: Int, text: String)] = [:]
  func cachedFiltered(_ kind: String, rows: [FURow], query: String, keys: [String],
                      sorted: Bool = true) -> [FURow] {
    let key = kind + "|" + query + "|" + keys.joined(separator: ",") + "|" + (sorted ? "d" : "r")
    if let c = filterCache[key], c.version == dataVersion { return c.rows }
    let base = sorted ? sortedDesc(rows) : rows
    let out = base.filter { FUrowMatches($0, query: query, keys: keys) }
    if filterCache.count > 40 { filterCache.removeAll() }
    filterCache[key] = (dataVersion, out)
    return out
  }
  func cachedEquipSub(_ eq: FURow, compute: () -> String) -> String {
    let key = (eq["id"]?.s ?? "") + "|" + (eq["name"]?.s ?? "") + "|" + (eq["plate"]?.s ?? "") + "|" + FUdayString(Date())
    if let c = equipSubCache[key], c.version == dataVersion { return c.text }
    let text = compute()
    equipSubCache[key] = (dataVersion, text)
    return text
  }
  @Published var lastRefresh: Date? = nil
  @Published var threshold: Double = 5000
  @Published var truncated = false
  @Published var pendingCount = 0
  @Published var members: [FURow] = []
  @Published var membersLoaded = false
  // PIN 登录态（同事名字+PIN，令牌只存 Keychain；与统一账号并存，/sync 全量读靠它）
  @Published var pinName = ""
  @Published var pinRole = ""
  var pinToken = ""
  var hasPIN: Bool { !pinToken.isEmpty }
  var isPINAdmin: Bool { hasPIN && pinRole == "admin" }
  // 服务端提醒值（meta.lowThreshold，PIN 全量读时取得；nil=尚未取得，本地值仅本机口径）
  @Published var serverThreshold: Double? = nil
  var serverMeta: [String: FUJSONValue]? = nil
  // 本机数据文件损坏/抢救提示（队列/缓存/overlay 损坏时明示，不静默清零）
  @Published var dataWarning = ""
  // 退出标记：退出后禁止用钥匙串统一凭据自动登回（手动登录成功才清除）
  var loggedOut: Bool { UserDefaults.standard.bool(forKey: "fuLoggedOut") }
  // 会话代次：退出时 +1，在途的自动登录/刷新/补发完成后不得把旧会话数据写回
  private var sessionGeneration = 0

  static let defaultBase = "https://daming-fuel-sync.ijw90000.workers.dev"
  // 同步地址校验：须是完整 https 地址（令牌走 x-token 头，明文 http 只许本机调试地址），
  // 带查询/片段/空格一律拒收，防手填错地址后请求拼 URL 强解包崩溃或令牌走明文。
  static func validatedBase(_ v: String) -> String? {
    var t = v.trimmingCharacters(in: .whitespacesAndNewlines)
    while t.hasSuffix("/") { t.removeLast() }
    guard !t.isEmpty, t.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
          let u = URL(string: t), let scheme = u.scheme?.lowercased(),
          let host = u.host, !host.isEmpty, u.query == nil, u.fragment == nil,
          scheme == "https" || (scheme == "http" && (host == "localhost" || host == "127.0.0.1"))
    else { return nil }
    return t
  }
  // 旧存值若已不合规（手填错过），回落默认地址，不拿坏地址拼请求。
  @Published var base: String = FUStore.validatedBase(UserDefaults.standard.string(forKey: "syncBase") ?? "")
    ?? FUStore.defaultBase

  @discardableResult
  func setBase(_ v: String) -> Bool {
    guard let ok = Self.validatedBase(v) else {
      msg = "同步服务地址无效：须是 https:// 开头的完整地址，未保存（仍用原地址）"
      return false
    }
    base = ok
    UserDefaults.standard.set(base, forKey: "syncBase")
    return true
  }
  let tankCapacity: Double = 29000
  let operatorName = "沐葵"

  init() {
    loadSharedToken()
    hasAdminKey = FUKeychain.load() != nil
    pinToken = FUKeychain.load(account: "user-token") ?? ""
    pinName = UserDefaults.standard.string(forKey: "fuPinName") ?? ""
    pinRole = UserDefaults.standard.string(forKey: "fuPinRole") ?? ""
    if pinToken.isEmpty { pinName = ""; pinRole = "" }
    hasKey = !authToken.isEmpty || hasAdminKey || hasPIN
    let t = UserDefaults.standard.double(forKey: "lowThreshold")
    if t > 0 { threshold = t }
    if !loggedOut { loadCache() }  // 离线优先：先显本机缓存，后台再同步
    pendingCount = loadQueue().count
    if loggedOut {
      // 已主动退出：不自动登回、不补发、不显旧缓存；队列/overlay 保留待下次登录
      authToken = ""; pinToken = ""; pinName = ""; pinRole = ""
      hasKey = false; hasAdminKey = false
    } else if authToken.isEmpty && !hasPIN { Task { await autoLoginUnified() } }
    else if hasKey { Task { await flushQueue() } }
  }

  // MARK: - 本机缓存 / 离线队列 / 档案本机补充字段
  var docsDir: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
  var cacheURL: URL { docsDir.appendingPathComponent("fuel-cache.json") }
  var queueURL: URL { docsDir.appendingPathComponent("fuel-pending.json") }
  var overlayURL: URL { docsDir.appendingPathComponent("fuel-equip-overlay.json") }

  // 本机数据文件损坏抢救：原文件先隔离留档（.corrupt-<时间>，不删不覆盖），
  // 再试上一份好备份 .bak；都失败返回 nil 并明示，绝不把损坏当空数据静默清零。
  func quarantineCorrupt(_ url: URL, label: String) {
    let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
    let dst = url.deletingPathExtension()
      .appendingPathExtension("corrupt-\(f.string(from: Date())).json")
    if !FileManager.default.fileExists(atPath: dst.path) {
      try? FileManager.default.copyItem(at: url, to: dst)
    }
    dataWarning = "\(label)文件损坏：原件已隔离留档（\(dst.lastPathComponent)），未清零；"
      + "已尝试用上一份备份恢复，联网同步后以云端为准"
    msg = dataWarning
  }
  func readableJSONData(_ url: URL, label: String) -> Data? {
    guard let d = try? Data(contentsOf: url) else { return nil }
    if (try? JSONDecoder().decode(FUJSONValue.self, from: d)) != nil { return d }
    quarantineCorrupt(url, label: label)
    let bak = url.appendingPathExtension("bak")
    if let bd = try? Data(contentsOf: bak),
       (try? JSONDecoder().decode(FUJSONValue.self, from: bd)) != nil { return bd }
    return nil
  }
  // 写前把当前好文件轮换成 .bak（损坏时可回退上一份）；只轮换能解析的文件
  func rotateBackup(_ url: URL) {
    guard let d = try? Data(contentsOf: url),
          (try? JSONDecoder().decode(FUJSONValue.self, from: d)) != nil else { return }
    try? d.write(to: url.appendingPathExtension("bak"),
                 options: ZCProtectedFile.writeOptions)
  }

  func loadCache() {
    guard let d = readableJSONData(cacheURL, label: "本机缓存"),
          let j = try? JSONDecoder().decode(FUJSONValue.self, from: d) else { return }
    let o = j.o
    // 逐行抢救：混入坏行只丢坏行，不整表清零
    func rows(_ k: String) -> [FURow] {
      (o[k]?.a ?? []).compactMap { if case .obj(let r) = $0 { return r }; return nil }
    }
    usages = rows("usages")
    refuels = rows("refuels")
    adjusts = rows("adjusts")
    equipments = applyOverlay(rows("equipments"))
    if let ts = o["cachedAt"]?.n, ts > 0 { lastRefresh = Date(timeIntervalSince1970: ts) }
  }
  private static let cacheQueue = DispatchQueue(label: "gs.vi.daminghq.fucache", qos: .utility)
  private var cacheGeneration = 0
  // 后台写盘代次盒（退出后旧快照不写回已清缓存）
  private final class CacheGenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func set(_ v: Int) { lock.lock(); value = v; lock.unlock() }
    func get() -> Int { lock.lock(); defer { lock.unlock() }; return value }
  }
  private static let cacheGenBox = CacheGenBox()
  func saveCache() {
    // 值快照后后台编码+写盘，主线程不做全量编码（刷新/切页不卡）
    let snap: [String: FUJSONValue] = [
      "cachedAt": .num((lastRefresh ?? Date()).timeIntervalSince1970),
      "usages": .arr(usages.map { .obj($0) }),
      "refuels": .arr(refuels.map { .obj($0) }),
      "adjusts": .arr(adjusts.map { .obj($0) }),
      "equipments": .arr(equipments.map { .obj($0) }),
    ]
    let url = cacheURL
    let gen = cacheGeneration
    Self.cacheGenBox.set(gen)
    Self.cacheQueue.async {
      // 退出登录后代次已变：旧快照不许把已清缓存写回来
      guard Self.cacheGenBox.get() == gen else { return }
      if let d = try? JSONEncoder().encode(FUJSONValue.obj(snap)) {
        // 轮换上一份好缓存为 .bak 再原子写（后台队列，不卡主线程）
        if let old = try? Data(contentsOf: url),
           (try? JSONDecoder().decode(FUJSONValue.self, from: old)) != nil {
          try? old.write(to: url.appendingPathExtension("bak"),
                         options: ZCProtectedFile.writeOptions)
        }
        try? d.write(to: url, options: ZCProtectedFile.writeOptions)
      }
    }
  }

  // 初始公里/小时/档案备注：云端 equipment-model 接口不收，只存本机并合并显示/导出
  func loadOverlay() -> [String: FURow] {
    guard let d = readableJSONData(overlayURL, label: "设备本机补充字段"),
          let j = try? JSONDecoder().decode(FUJSONValue.self, from: d) else { return [:] }
    // 只保留对象型条目，坏条目不连累整表
    return j.o.compactMapValues { if case .obj(let r) = $0 { return r }; return nil }
  }
  func overlayKey(name: String, plate: String) -> String {
    let p = FUnormPlate(plate)
    return p.isEmpty ? "name:" + name : "plate:" + p
  }
  func saveOverlay(name: String, plate: String, initialKm: Double?, initialHours: Double?, note: String) {
    var all = loadOverlay()
    var row: FURow = [:]
    if let initialKm { row["initialKm"] = .num(initialKm) }
    if let initialHours { row["initialHours"] = .num(initialHours) }
    if !note.isEmpty { row["note"] = .str(note) }
    // 改名/改牌迁移：同名或同牌的旧键一并清掉，只留当前身份一键，防孤儿键日后串台/丢失
    let p = FUnormPlate(plate)
    for k in Array(all.keys)
    where k == "name:\(name)" || (!p.isEmpty && k == "plate:\(p)") {
      all.removeValue(forKey: k)
    }
    if !row.isEmpty { all[overlayKey(name: name, plate: plate)] = row }
    let obj = FUJSONValue.obj(all.mapValues { FUJSONValue.obj($0) })
    if let d = try? JSONEncoder().encode(obj) {
      rotateBackup(overlayURL)
      try? d.write(to: overlayURL, options: ZCProtectedFile.writeOptions)
    }
  }
  func applyOverlay(_ rows: [FURow]) -> [FURow] {
    let all = loadOverlay()
    if all.isEmpty { return rows }
    return rows.map { eq in
      let name = eq["name"]?.s ?? ""
      let plate = eq["plate"]?.s ?? ""
      // 精确键优先；档案在别端改名/改牌后按同牌或同名兜底找回，不因键漂移丢本机字段
      let extra = all[overlayKey(name: name, plate: plate)]
        ?? (FUnormPlate(plate).isEmpty ? nil : all["plate:\(FUnormPlate(plate))"])
        ?? all["name:\(name)"]
      guard let extra else { return eq }
      var out = eq
      for (k, v) in extra where out[k] == nil || out[k]?.s.isEmpty == true { out[k] = v }
      return out
    }
  }

  struct PendingOp: Codable {
    var id: String
    var path: String
    var body: FUJSONValue
    var label: String
    var createdAt: Double
  }
  func loadQueue() -> [PendingOp] {
    guard FileManager.default.fileExists(atPath: queueURL.path) else { return [] }
    if let d = try? Data(contentsOf: queueURL),
       let q = try? JSONDecoder().decode([PendingOp].self, from: d) { return q }
    // 队列文件损坏：原件隔离留档，逐条抢救能解的待同步操作，再试 .bak；
    // 抢救结果回写队列文件（原件已留档），绝不静默清零待补发记录。
    quarantineCorrupt(queueURL, label: "离线待同步队列")
    func salvage(_ url: URL) -> [PendingOp] {
      guard let d = try? Data(contentsOf: url),
            let arr = (try? JSONDecoder().decode(FUJSONValue.self, from: d))?.a
      else { return [] }
      return arr.compactMap { item in
        guard let itemData = try? JSONEncoder().encode(item) else { return nil }
        return try? JSONDecoder().decode(PendingOp.self, from: itemData)
      }
    }
    var rescued = salvage(queueURL)
    if rescued.isEmpty { rescued = salvage(queueURL.appendingPathExtension("bak")) }
    if !rescued.isEmpty {
      dataWarning += "；已抢救回 \(rescued.count) 笔待同步"
      msg = dataWarning
    }
    if let d = try? JSONEncoder().encode(rescued) {
      try? d.write(to: queueURL, options: ZCProtectedFile.writeOptions)
    }
    return rescued
  }
  func saveQueue(_ q: [PendingOp]) {
    if let d = try? JSONEncoder().encode(q) {
      rotateBackup(queueURL)
      try? d.write(to: queueURL, options: ZCProtectedFile.writeOptions)
    }
    pendingCount = q.count
  }
  func enqueue(path: String, body: [String: FUJSONValue], label: String) {
    var q = loadQueue()
    // 同一写操作已在队列（连点/重试）不重复入队，防补发时重复记
    if q.contains(where: { $0.path == path && $0.body == .obj(body) }) {
      pendingCount = q.count
      return
    }
    q.append(PendingOp(id: UUID().uuidString, path: path, body: .obj(body),
                       label: label, createdAt: Date().timeIntervalSince1970))
    saveQueue(q)
  }

  // MARK: - 统一账号自动登录（与智仓共用令牌，打开即已登录）
  var zcFileURL: URL { docsDir.appendingPathComponent("zhicang.json") }
  func loadSharedToken() {
    // 令牌只认 Keychain（与智仓共用 zc-token）；文件里的旧明文 token 读到即迁移并清除。
    var fileUser = ""
    // 读-改-写在智仓串行写队列内原子执行：先落待写再读，防后台写盘后读旧覆盖新（P2）。
    let fileInfo: (user: String, legacy: String)? = ZCProtectedFile.syncRMW {
      guard let d = try? Data(contentsOf: zcFileURL),
            let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
      else { return nil }
      if j["token"] != nil {
        // 清除文件明文 token：保留其余字段原子重写（.bak 同样剔除）。
        var clean = j; clean.removeValue(forKey: "token")
        if let cd = try? JSONSerialization.data(withJSONObject: clean) {
          ZCProtectedFile.writeNow(cd, to: zcFileURL)
        }
      }
      return (j["user"] as? String ?? "", j["token"] as? String ?? "")
    }
    if let fileInfo {
      fileUser = fileInfo.user
      let kc = ZCSharedToken.load()
      if !kc.isEmpty { authToken = kc }
      else if !fileInfo.legacy.isEmpty {
        authToken = fileInfo.legacy; ZCSharedToken.store(fileInfo.legacy)
      }
    } else {
      authToken = ZCSharedToken.load()
    }
    accountName = fileUser
    if accountName.isEmpty { accountName = HQKeychain.get("hq-user") }
  }
  func saveSharedToken(user: String, role: String, token: String) {
    // 令牌进 Keychain（空=退出删除），文件只更新 user/role 且绝不写回明文 token。
    ZCSharedToken.store(token)
    // 同上：串行队列内读-改-写，与智仓后台写盘不交错（P2）。
    ZCProtectedFile.syncRMW {
      var j: [String: Any] = [:]
      if let d = try? Data(contentsOf: zcFileURL) {
        guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
          // 文件存在但解析不了：不覆盖，免得把智仓整库文件抹成只剩账号字段；令牌已存 Keychain。
          return
        }
        j = o
      }
      j["user"] = user; j["role"] = role; j.removeValue(forKey: "token")
      if let d = try? JSONSerialization.data(withJSONObject: j) {
        ZCProtectedFile.writeNow(d, to: zcFileURL)
      }
    }
  }
  func hashPw(_ u: String, _ p: String) -> String {
    SHA256.hash(data: Data("damingwms::\(u)::\(p)".utf8)).map { String(format: "%02x", $0) }.joined()
  }
  func autoLoginUnified() async {
    // 主动退出后绝不自动登回（钥匙串里统一凭据还在也不用）
    guard !loggedOut else { return }
    let u = HQKeychain.get("hq-user"), p = HQKeychain.get("hq-pass")
    guard !u.isEmpty, !p.isEmpty else { return }
    _ = await loginUnified(u, p, quiet: true)
  }
  @discardableResult
  func loginUnified(_ u: String, _ p: String, quiet: Bool = false) async -> Bool {
    let name = u.trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty, !p.isEmpty else { if !quiet { msg = "账号密码不能为空" }; return false }
    let gen = sessionGeneration
    let dev = UserDefaults.standard.string(forKey: "deviceId") ?? "ios-hq"
    let body: [String: String] = ["u": name, "p": hashPw(name, p), "d": dev, "dn": UIDevice.current.name, "dp": "iOS"]
    for authBase in ["https://kg.vi.gs/auth", "https://auth.vi.gs", "https://daming-auth.pages.dev"] {
      guard let loginURL = URL(string: authBase + "/api/login") else { continue }
      var req = URLRequest(url: loginURL)
      req.httpMethod = "POST"; req.timeoutInterval = 20
      req.setValue("application/json", forHTTPHeaderField: "content-type")
      req.httpBody = try? JSONSerialization.data(withJSONObject: body)
      guard let (d, _) = try? await URLSession.shared.data(for: req),
            let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
      if (j["ok"] as? Bool) == true, let data = j["data"] as? [String: Any],
         let tok = data["token"] as? String, !tok.isEmpty {
        // 登录在途时用户已退出：旧会话结果作废，不登回、不写令牌
        guard gen == sessionGeneration else { return false }
        UserDefaults.standard.set(false, forKey: "fuLoggedOut")
        authToken = tok; accountName = name; hasKey = true
        saveSharedToken(user: name, role: data["role"] as? String ?? "", token: tok)
        HQKeychain.set("hq-user", name); HQKeychain.set("hq-pass", p)
        msg = "已用统一账号 \(name) 登录"
        await refresh()
        return true
      }
      if !quiet { msg = j["msg"] as? String ?? "登录失败" }
      return false
    }
    if !quiet { msg = "无法连接账号服务器" }
    return false
  }

  func setThreshold(_ v: Double) {
    threshold = max(0, v)
    UserDefaults.standard.set(threshold, forKey: "lowThreshold")
    checkLowNotification()
  }
  /// 保存提醒值并尽量与服务端统一：PIN 管理员经 /sync 只推 meta（保留备份邮箱/开关，
  /// 不带台账集合，合并不会删数据）；无 PIN 管理员时只存本机并明示双口径未统一。
  func applyThreshold(_ v: Double) async {
    setThreshold(v)
    guard isPINAdmin else {
      msg = hasPIN
        ? "提醒值已保存（本机口径；成员 PIN 不能改服务端提醒值，服务端仍按 \(serverThreshold.map { FUfmtL($0) } ?? "缺省 5000") L 预警，两边未统一）"
        : "提醒值已保存（只存本机；用管理员名字+PIN 登录后保存可同步到服务端统一口径，服务端现按 \(serverThreshold.map { FUfmtL($0) } ?? "缺省 5000") L 预警）"
      return
    }
    if serverMeta == nil, let data = try? await fetchSyncPing() {
      serverMeta = data["meta"]?.o
      if let t = serverMeta?["lowThreshold"]?.n { serverThreshold = t }
    }
    var meta = serverMeta ?? [:]
    meta["lowThreshold"] = .num(threshold)
    meta["updatedAt"] = .num(Date().timeIntervalSince1970 * 1000)
    if meta["backupEmail"] == nil { meta["backupEmail"] = .str("") }
    if meta["backupEnabled"] == nil { meta["backupEnabled"] = .bool(false) }
    do {
      let j = try await pinRequest("/sync", method: "POST",
        body: .obj(["clientData": .obj(["meta": .obj(meta)])]))
      let got = j["data"]?.o["meta"]?.o["lowThreshold"]?.n
      if let got, abs(got - threshold) < 0.001 {
        serverThreshold = got
        serverMeta = j["data"]?.o["meta"]?.o ?? meta
        msg = "提醒值已保存并同步服务端（本机与服务端统一按 \(FUfmtL(threshold)) L 预警）"
      } else {
        msg = "提醒值已存本机，但服务端未确认生效（回读 \(got.map { FUfmtL($0) } ?? "无") L），两边可能未统一，请刷新后核对"
      }
    } catch let e as ApiError {
      msg = "提醒值已存本机，同步服务端失败：\(e.text)（两边未统一）"
    } catch {
      msg = "提醒值已存本机，同步服务端失败：网络异常（两边未统一，联网后重新保存）"
    }
  }

  // MARK: - 网络
  struct ApiError: Error { var text: String; var code: Int = 0 }

  func request(_ path: String, method: String, body: FUJSONValue?, retried: Bool = false) async throws -> [String: FUJSONValue] {
    if authToken.isEmpty && !loggedOut { loadSharedToken() }
    let adminKey = FUKeychain.load() ?? ""
    guard !authToken.isEmpty || !adminKey.isEmpty || hasPIN else {
      throw ApiError(text: "未登录：请在设置页用统一账号或名字+PIN 登录一次")
    }
    guard let u = URL(string: base + path), u.host != nil else {
      throw ApiError(text: "同步服务地址无效，请在设置页检查同步服务地址")
    }
    var req = URLRequest(url: u)
    req.httpMethod = method
    req.setValue("application/json", forHTTPHeaderField: "content-type")
    if !authToken.isEmpty { req.setValue(authToken, forHTTPHeaderField: "x-token") }
    if !adminKey.isEmpty { req.setValue(adminKey, forHTTPHeaderField: "x-admin-key") }
    if hasPIN { req.setValue(pinToken, forHTTPHeaderField: "x-user-token") }
    if let body { req.httpBody = try JSONEncoder().encode(body) }
    req.timeoutInterval = 30
    let (d, resp) = try await URLSession.shared.data(for: req)
    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
    let j = (try? JSONDecoder().decode(FUJSONValue.self, from: d))?.o ?? [:]
    if code == 401 {
      // 成员管理只认管理员密钥/管理员 PIN：统一令牌 401 不是过期，别误导重登
      if path.hasPrefix("/auth/members") {
        throw ApiError(text: "成员管理需管理员密钥或管理员 PIN 登录：请在「云同步」卡填管理员密钥，或用管理员名字+PIN 登录后再操作（统一账号令牌服务端不认此接口）", code: 401)
      }
      if path.hasPrefix("/sync") || path.hasPrefix("/auth/") {
        // PIN 会话过期/被停用：清本机 PIN 令牌明示重登，不拿统一账号冒充
        if hasPIN { clearPINToken() }
        throw ApiError(text: "PIN 登录已过期或被停用，请在设置页重新用名字+PIN 登录", code: 401)
      }
      // 统一账号令牌过期：用钥匙串凭据自动重登后重试一次（主动退出后不自动登回）
      if !retried, !authToken.isEmpty, !loggedOut {
        authToken = ""
        await autoLoginUnified()
        if !authToken.isEmpty { return try await request(path, method: method, body: body, retried: true) }
      }
      throw ApiError(text: "登录已过期，请在设置页用统一账号重新登录", code: 401)
    }
    if code == 503 { throw ApiError(text: "服务端鉴权未配置（503）", code: 503) }
    if j["ok"]?.isTrue != true {
      let m = j["msg"]?.s ?? ""
      throw ApiError(text: m.isEmpty ? "请求失败（HTTP \(code)）" : m, code: code)
    }
    return j
  }

  /// 只带 PIN 会话令牌的请求（/sync、/auth/op-verify 等只认 x-user-token 的接口，
  /// 不顺带发统一令牌/管理员密钥，最小暴露）
  func pinRequest(_ path: String, method: String, body: FUJSONValue?) async throws -> [String: FUJSONValue] {
    guard hasPIN else { throw ApiError(text: "未用名字+PIN 登录", code: 401) }
    guard let u = URL(string: base + path), u.host != nil else {
      throw ApiError(text: "同步服务地址无效，请在设置页检查同步服务地址")
    }
    var req = URLRequest(url: u)
    req.httpMethod = method
    req.setValue("application/json", forHTTPHeaderField: "content-type")
    req.setValue(pinToken, forHTTPHeaderField: "x-user-token")
    if let body { req.httpBody = try JSONEncoder().encode(body) }
    req.timeoutInterval = 30
    let (d, resp) = try await URLSession.shared.data(for: req)
    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
    let j = (try? JSONDecoder().decode(FUJSONValue.self, from: d))?.o ?? [:]
    if code == 401 || code == 403 {
      if code == 401 { clearPINToken() }
      throw ApiError(text: code == 401 ? "PIN 登录已过期或被停用，请重新用名字+PIN 登录"
                                       : "当前 PIN 账号无此权限（需管理员）", code: code)
    }
    if j["ok"]?.isTrue != true {
      let m = j["msg"]?.s ?? ""
      throw ApiError(text: m.isEmpty ? "请求失败（HTTP \(code)）" : m, code: code)
    }
    return j
  }

  func clearPINToken() {
    pinToken = ""; pinName = ""; pinRole = ""
    FUKeychain.delete(account: "user-token")
    UserDefaults.standard.removeObject(forKey: "fuPinName")
    UserDefaults.standard.removeObject(forKey: "fuPinRole")
    hasKey = !authToken.isEmpty || hasAdminKey
  }

  /// 名字+PIN 登录（同事账号）：令牌只存 Keychain，PIN 本身不落盘不进日志
  func loginPIN(name: String, pin: String) async -> Bool {
    let n = name.trimmingCharacters(in: .whitespaces)
    let p = pin.trimmingCharacters(in: .whitespaces)
    guard !n.isEmpty, !p.isEmpty else { msg = "名字和 PIN 不能为空"; return false }
    guard let u = URL(string: base + "/auth/login"), u.host != nil else {
      msg = "同步服务地址无效，请在设置页检查"; return false
    }
    let gen = sessionGeneration
    busy = true; defer { busy = false }
    var req = URLRequest(url: u)
    req.httpMethod = "POST"; req.timeoutInterval = 20
    req.setValue("application/json", forHTTPHeaderField: "content-type")
    req.httpBody = try? JSONEncoder().encode(
      FUJSONValue.obj(["name": .str(n), "pin": .str(p)]))
    do {
      let (d, resp) = try await URLSession.shared.data(for: req)
      let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
      let j = (try? JSONDecoder().decode(FUJSONValue.self, from: d))?.o ?? [:]
      guard j["ok"]?.isTrue == true, let tok = j["token"]?.s, !tok.isEmpty else {
        msg = code == 429 ? "PIN 连续输错已被临时锁定，请稍后再试"
          : "PIN 登录失败：名字或 PIN 不对（或账号已停用）"
        return false
      }
      guard gen == sessionGeneration else { return false }
      pinToken = tok
      pinName = j["user"]?.o["name"]?.s ?? n
      pinRole = j["user"]?.o["role"]?.s ?? "member"
      FUKeychain.save(tok, account: "user-token")
      UserDefaults.standard.set(pinName, forKey: "fuPinName")
      UserDefaults.standard.set(pinRole, forKey: "fuPinRole")
      UserDefaults.standard.set(false, forKey: "fuLoggedOut")
      hasKey = true
      msg = "已用 \(pinName)（\(pinRole == "admin" ? "管理员" : "成员")）PIN 登录"
      busy = false
      await refresh()
      return true
    } catch {
      msg = "PIN 登录失败：网络异常"
      return false
    }
  }

  func logoutPIN() async {
    if hasPIN { _ = try? await pinRequest("/auth/logout", method: "POST", body: .obj([:])) }
    clearPINToken()
    msg = "已退出 PIN 登录"
  }

  func verifyAndSaveKey(_ key: String) async -> Bool {
    let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !k.isEmpty else { msg = "密钥不能为空"; return false }
    let oldKey = FUKeychain.load()
    FUKeychain.save(k)
    busy = true; defer { busy = false }
    do {
      _ = try await request("/admin/status", method: "GET", body: nil)
      UserDefaults.standard.set(false, forKey: "fuLoggedOut")
      hasKey = true; hasAdminKey = true
      msg = "密钥验证通过，已存入 FUKeychain"
      busy = false
      await refresh()
      return true
    } catch let e as ApiError {
      // 验证失败恢复原密钥，不把原来能用的管理员密钥误删
      if let oldKey { FUKeychain.save(oldKey) } else { FUKeychain.delete() }
      hasAdminKey = oldKey != nil; hasKey = !authToken.isEmpty || oldKey != nil
      msg = e.text; return false
    } catch {
      if let oldKey { FUKeychain.save(oldKey) } else { FUKeychain.delete() }
      hasAdminKey = oldKey != nil; hasKey = !authToken.isEmpty || oldKey != nil
      msg = "无法连接云端，请检查网络（原密钥已保留）"; return false
    }
  }

  func clearKey() {
    // 先立退出标记+推进会话代次：在途自动登录/刷新/补发完成也不得登回或写回旧数据
    UserDefaults.standard.set(true, forKey: "fuLoggedOut")
    sessionGeneration += 1
    FUKeychain.delete()
    FUKeychain.delete(account: "user-token")
    FUKeychain.delete(account: "op-token")
    pinToken = ""; pinName = ""; pinRole = ""
    UserDefaults.standard.removeObject(forKey: "fuPinName")
    UserDefaults.standard.removeObject(forKey: "fuPinRole")
    authToken = ""; accountName = ""
    saveSharedToken(user: "", role: "", token: "")
    hasKey = false; hasAdminKey = false
    usages = []; refuels = []; adjusts = []; equipments = []; members = []; membersLoaded = false
    lastRefresh = nil
    serverThreshold = nil; serverMeta = nil
    cacheGeneration += 1
    Self.cacheGenBox.set(cacheGeneration)
    try? FileManager.default.removeItem(at: cacheURL)
    try? FileManager.default.removeItem(at: cacheURL.appendingPathExtension("bak"))
    // 数据安全优先：离线待同步队列与设备本机补充字段（初始读数/备注）不随退出删除，
    // 下次登录后继续补发/显示；确认弹窗已明示。队列只含待记台账、不含凭据。
    pendingCount = loadQueue().count
    msg = pendingCount > 0
      ? "已退出登录（本机缓存已清；\(pendingCount) 笔待同步与设备补充字段已保留，下次登录自动补发）"
      : "已退出登录（本机缓存已清；设备补充字段已保留）"
  }

  /// PIN 全量读：/sync ping sinceSeq=0 回全量 data（含 meta），不受 records 2000 上限。
  /// 成功返回 data 对象；失败抛错由调用方决定回落 records 还是明示缓存。
  func fetchSyncPing() async throws -> [String: FUJSONValue] {
    let j = try await pinRequest("/sync", method: "POST",
      body: .obj(["ping": .bool(true), "sinceSeq": .num(0)]))
    guard let data = j["data"]?.o else {
      throw ApiError(text: "服务端未返回全量数据", code: 0)
    }
    return data
  }

  func refresh(silent: Bool = false) async {
    guard hasKey else { if !silent { msg = "未登录，请在设置页用统一账号或名字+PIN 登录一次" }; return }
    guard !busy else { return }  // 写操作进行中不并发刷新，防旧快照盖新数据
    let gen = sessionGeneration
    await flushQueue()
    guard gen == sessionGeneration else { return }  // 补发中途退出：不再刷新写回
    let flushMsg = msg
    busy = true; defer { busy = false }
    // PIN 登录优先全量读（解 2000 截断 + 提醒值与服务端统一）
    if hasPIN {
      do {
        let data = try await fetchSyncPing()
        guard gen == sessionGeneration else { return }
        saveFirstSyncSnapshotIfNeeded()
        func rows(_ k: String) -> [FURow] {
          (data[k]?.a ?? []).compactMap { if case .obj(let r) = $0 { return r }; return nil }
        }
        refuels = rows("refuels")
        usages = rows("usages")
        adjusts = rows("adjusts")
        equipments = applyOverlay(rows("equipments"))
        truncated = false
        var thresholdNote = ""
        if let meta = data["meta"]?.o {
          serverMeta = meta
          let serverT = meta["lowThreshold"]?.n ?? 5000
          serverThreshold = serverT
          if abs(serverT - threshold) >= 0.001 {
            thresholdNote = "提醒值已与服务端统一为 \(FUfmtL(serverT)) L"
            threshold = serverT
            UserDefaults.standard.set(threshold, forKey: "lowThreshold")
          }
        } else {
          serverMeta = nil
          serverThreshold = 5000
        }
        lastRefresh = Date()
        saveCache()
        checkLowNotification()
        if !silent {
          let baseMsg = pendingCount > 0 ? "已全量同步云端数据（还有 \(pendingCount) 笔待同步）"
            : "已全量同步云端数据"
          let joined = [flushMsg.contains("补发") || flushMsg.contains("被服务端拒绝") ? flushMsg : "",
                        baseMsg, thresholdNote].filter { !$0.isEmpty }
          msg = joined.joined(separator: "；")
        }
        return
      } catch let e as ApiError where e.code == 401 || e.code == 403 {
        // PIN 已失效（pinRequest 已清令牌）：有统一账号/管理员密钥才回落 records，否则明示
        if authToken.isEmpty && !hasAdminKey {
          hasKey = false
          if !silent { msg = e.text + "（当前显示本机缓存）" }
          return
        }
        if !silent { msg = e.text + "，已回落统一账号同步" }
      } catch {
        if authToken.isEmpty && !hasAdminKey {
          if !silent {
            msg = usages.isEmpty && equipments.isEmpty ? "刷新失败：网络异常"
              : "网络异常，当前显示本机缓存" + (pendingCount > 0 ? "，\(pendingCount) 笔待同步" : "")
          }
          return
        }
        // 有其他凭据时继续走 records 回落
      }
    }
    do {
      var got: [String: [FURow]] = [:]
      var serverCounts: [String: Int] = [:]
      if let st = try? await request("/admin/status", method: "GET", body: nil) {
        for c in ["refuels", "usages", "adjusts", "equipments"] {
          if let n = st["counts"]?.o[c]?.n { serverCounts[c] = Int(n) }
        }
      }
      var trunc = false
      var missing: [String] = []
      let names = ["refuels": "加油", "usages": "用油", "adjusts": "校准", "equipments": "设备"]
      for c in ["refuels", "usages", "adjusts", "equipments"] {
        let j = try await request("/admin/records?collection=\(c)&limit=2000", method: "GET", body: nil)
        var rows = (j["records"]?.a ?? []).map { $0.o }
        let total = serverCounts[c]
        let isTrunc = total.map { $0 > rows.count } ?? (rows.count >= 2000)
        if isTrunc {
          trunc = true
          // 服务端只回最近 2000 条且无分页：与本机已缓存的更早记录按 id 合并保留，
          // 不让已见过的历史在刷新后消失（剩余量/排行不因截断回退）；
          // 本机从未见过的更早记录仍缺失，下方明示条数并引导 PIN 全量读。
          let old: [FURow]
          switch c {
          case "refuels": old = refuels
          case "usages": old = usages
          case "adjusts": old = adjusts
          default: old = equipments
          }
          func rowId(_ r: FURow) -> String {
            r["id"]?.s ?? r["id"]?.n.map { String(Int($0)) } ?? ""
          }
          let fetchedIds = Set(rows.map(rowId).filter { !$0.isEmpty })
          let retained = old.filter { let i = rowId($0); return !i.isEmpty && !fetchedIds.contains(i) }
          rows = retained + rows
          if let total, total > rows.count {
            missing.append("\(names[c] ?? c)还差 \(total - rows.count) 条")
          } else if total == nil {
            missing.append("\(names[c] ?? c)已达 2000 条上限")
          }
        }
        got[c] = rows
      }
      guard gen == sessionGeneration else { return }
      saveFirstSyncSnapshotIfNeeded()
      refuels = got["refuels"] ?? []
      usages = got["usages"] ?? []
      adjusts = got["adjusts"] ?? []
      equipments = applyOverlay(got["equipments"] ?? [])
      truncated = trunc
      lastRefresh = Date()
      saveCache()
      checkLowNotification()
      if !silent {
        let baseMsg = trunc
          ? "已刷新（服务端单集合上限 2000 条：\(missing.joined(separator: "、"))，剩余量可能不完整；用名字+PIN 登录可全量同步）"
          : (pendingCount > 0 ? "已刷新云端数据（还有 \(pendingCount) 笔待同步）" : "已刷新云端数据")
        msg = flushMsg.contains("补发") || flushMsg.contains("被服务端拒绝")
          ? flushMsg + "；" + baseMsg : baseMsg
      }
    } catch let e as ApiError {
      if !silent {
        msg = usages.isEmpty && equipments.isEmpty ? e.text
          : e.text + "（当前显示本机缓存）"
      }
    } catch {
      if !silent {
        msg = usages.isEmpty && equipments.isEmpty ? "刷新失败：网络异常"
          : "网络异常，当前显示本机缓存" + (pendingCount > 0 ? "，\(pendingCount) 笔待同步" : "")
      }
    }
  }

  // MARK: - 低油本地通知（剩余 ≤ 提醒值时每天最多提醒一次，回升后重新武装）
  var lowNotifyEnabled: Bool {
    get { UserDefaults.standard.object(forKey: "fuLowNotify") as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: "fuLowNotify") }
  }
  func requestLowNotificationAuthorization() async -> Bool {
    let center = UNUserNotificationCenter.current()
    let settings = await center.notificationSettings()
    switch settings.authorizationStatus {
    case .authorized, .provisional, .ephemeral: return true
    case .notDetermined:
      return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    default: return false
    }
  }
  func checkLowNotification() {
    guard hasKey, lowNotifyEnabled else { return }
    let defaults = UserDefaults.standard
    if !isLow {
      defaults.removeObject(forKey: "fuLowNotifyDay")  // 回升重新武装
      return
    }
    let today = FUdayString(Date())
    guard defaults.string(forKey: "fuLowNotifyDay") != today else { return }
    let remainingNow = remaining
    let thresholdNow = threshold
    Task {
      let center = UNUserNotificationCenter.current()
      let settings = await center.notificationSettings()
      guard settings.authorizationStatus == .authorized
        || settings.authorizationStatus == .provisional else { return }
      let content = UNMutableNotificationContent()
      content.title = "大明油管家低油预警"
      content.body = "当前剩余 \(FUfmtL(remainingNow)) L，已不高于提醒值 \(FUfmtL(thresholdNow)) L，请尽快安排送油"
      content.sound = .default
      let req = UNNotificationRequest(identifier: "fu-low-oil-\(today)",
                                      content: content, trigger: nil)
      do {
        try await center.add(req)
        defaults.set(today, forKey: "fuLowNotifyDay")
      } catch { /* 通知发送失败不影响台账，首页横幅仍在 */ }
    }
  }

  // 首次同步前备份（设置页「恢复首次同步前备份」用；只存本机）
  func saveFirstSyncSnapshotIfNeeded() {
    let dir = docsDir.appendingPathComponent("backups", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("before_first_sync.json")
    guard !FileManager.default.fileExists(atPath: url.path) else { return }
    let snap: [String: FUJSONValue] = [
      "app": .str("大明油管家"), "version": .str(FUAPP_VERSION),
      "exportedAt": .str(FUdayString(Date())),
      "usages": .arr(usages.map { .obj($0) }),
      "refuels": .arr(refuels.map { .obj($0) }),
      "adjusts": .arr(adjusts.map { .obj($0) }),
      "equipments": .arr(equipments.map { .obj($0) }),
    ]
    if let data = try? JSONEncoder().encode(FUJSONValue.obj(snap)) {
      try? data.write(to: url, options: ZCProtectedFile.writeOptions)
    }
  }

  // MARK: - 剩余油量（与 H5 computeStock 同口径）
  var remaining: Double {
    if let c = remainingCache, c.version == dataVersion { return c.value }
    let v = computeRemaining()
    remainingCache = (dataVersion, v)
    return v
  }
  private func computeRemaining() -> Double {
    struct Ev { var t: String; var ord: Int; var seq: Double; var kind: String; var liters: Double; var measured: Double }
    var evs: [Ev] = []
    for r in refuels { evs.append(Ev(t: r["time"]?.s ?? "", ord: 0, seq: r["updatedAt"]?.n ?? r["createdAt"]?.n ?? 0, kind: "refuel", liters: r["liters"]?.n ?? 0, measured: 0)) }
    for a in adjusts { evs.append(Ev(t: a["time"]?.s ?? "", ord: 1, seq: a["updatedAt"]?.n ?? a["createdAt"]?.n ?? 0, kind: "adjust", liters: 0, measured: a["measured"]?.n ?? 0)) }
    for u in usages { evs.append(Ev(t: u["time"]?.s ?? "", ord: 2, seq: u["updatedAt"]?.n ?? u["createdAt"]?.n ?? 0, kind: "usage", liters: u["liters"]?.n ?? 0, measured: 0)) }
    evs.sort {
      if $0.t != $1.t { return $0.t < $1.t }
      if $0.ord != $1.ord { return $0.ord < $1.ord }
      return $0.seq < $1.seq
    }
    var stock = 0.0
    for e in evs {
      switch e.kind {
      case "refuel": stock += e.liters
      case "usage": stock -= e.liters
      default: stock = e.measured
      }
    }
    return (stock * 100).rounded() / 100
  }
  var isLow: Bool { remaining <= threshold }

  func sortedDesc(_ rows: [FURow]) -> [FURow] {
    rows.sorted {
      let a = $0["time"]?.s ?? "", b = $1["time"]?.s ?? ""
      if a != b { return a > b }
      return ($0["updatedAt"]?.n ?? 0) > ($1["updatedAt"]?.n ?? 0)
    }
  }

  /// 某设备最近一次公里/小时读数（表单自动带出；按车牌优先、其次设备名/别名）
  func lastReadings(plate: String, name: String) -> (km: Double?, hours: Double?) {
    let p = FUnormPlate(plate)
    // 别名 -> 档案主名（报别名也能带上次读数）
    var names = Set<String>()
    if !name.isEmpty { names.insert(name) }
    for eq in equipments where FUaliasesOf(eq).contains(name) {
      names.insert(eq["name"]?.s ?? "")
    }
    var rows = sortedDesc(usages.filter { u in
      if !p.isEmpty { return FUnormPlate(u["plate"]?.s ?? "") == p }
      return names.contains(u["equipName"]?.s ?? "")
    })
    if rows.isEmpty && !p.isEmpty && !names.isEmpty {
      rows = sortedDesc(usages.filter { names.contains($0["equipName"]?.s ?? "") })
    }
    return (rows.first(where: { $0["km"]?.n != nil })?["km"]?.n,
            rows.first(where: { $0["hours"]?.n != nil })?["hours"]?.n)
  }

  // MARK: - 写入（调用方已做确认弹窗；duplicate 不重发；网络失败进离线队列）
  enum WriteOutcome { case done(duplicate: Bool), queued, failed }

  /// 单个写操作：成功/判重 -> done；网络异常 -> 入队 queued；服务端拒绝 -> failed（不入队防毒丸）
  func performWrite(path: String, body: [String: FUJSONValue], label: String,
                    queueOnNetwork: Bool = true) async -> WriteOutcome {
    do {
      let j = try await request(path, method: "POST", body: .obj(body))
      return .done(duplicate: j["duplicate"]?.isTrue == true)
    } catch let e as ApiError {
      msg = e.text
      return .failed
    } catch {
      if queueOnNetwork {
        enqueue(path: path, body: body, label: label)
        return .queued
      }
      msg = "写入失败：网络异常，未确认是否记入，请先刷新核对再决定是否重填"
      return .failed
    }
  }

  /// 一组有序写操作（如用油+别名、改牌建档+并档）：中途断网时剩余全部入队保序
  func performWrites(_ ops: [(path: String, body: [String: FUJSONValue], label: String)],
                     doneMsg: String) async -> Bool {
    guard !busy else { msg = "正在同步/写入中，请稍候再提交"; return false }
    busy = true; defer { busy = false }
    let gen = sessionGeneration
    var sawDuplicate = false
    for (i, op) in ops.enumerated() {
      switch await performWrite(path: op.path, body: op.body, label: op.label) {
      case .done(let dup):
        if dup { sawDuplicate = true }
        if gen != sessionGeneration {
          // 写入中途退出：剩余操作入队保留待下次登录补发，不刷新不覆盖退出提示
          for rest in ops.dropFirst(i + 1) { enqueue(path: rest.path, body: rest.body, label: rest.label) }
          return true
        }
      case .queued:
        for rest in ops.dropFirst(i + 1) { enqueue(path: rest.path, body: rest.body, label: rest.label) }
        msg = "无网络，已存本机待同步队列（共 \(pendingCount) 笔），联网点「立即同步」自动补发，不会重复记"
        return true
      case .failed:
        return false
      }
    }
    msg = sawDuplicate ? "这笔已记过（duplicate），没有重复记" : doneMsg
    busy = false
    await refresh()
    return true
  }

  /// 补发离线队列：按序发送，成功/判重出队；断网停下保序；服务端拒绝的出队并汇报防卡死
  func flushQueue() async {
    var q = loadQueue()
    pendingCount = q.count
    guard hasKey, !q.isEmpty, !busy, !loggedOut else { return }
    let gen = sessionGeneration
    busy = true; defer { busy = false }
    var sent = 0, dropped: [String] = []
    while let op = q.first {
      do {
        _ = try await request(op.path, method: "POST", body: op.body)
        q.removeFirst(); sent += 1
      } catch let e as ApiError {
        // 只有明确的业务拒绝（400/404/409/422）才出队；401 过期/403/408/429/5xx
        // 是暂时问题，保序留在队列下次补发，绝不把待同步记录丢掉
        if [400, 404, 409, 422].contains(e.code) {
          q.removeFirst(); dropped.append("\(op.label)：\(e.text)")
        } else {
          msg = "待同步补发暂停：\(e.text)（还剩 \(q.count) 笔在队列，未丢）"
          break
        }
      } catch {
        break  // 仍无网络，保序下次再发
      }
      if gen != sessionGeneration { break }  // 补发中途退出：剩余保序留队
    }
    saveQueue(q)
    guard gen == sessionGeneration else { return }
    if sent > 0 || !dropped.isEmpty {
      var parts: [String] = []
      if sent > 0 { parts.append("待同步已补发 \(sent) 笔") }
      if !dropped.isEmpty { parts.append("有 \(dropped.count) 笔被服务端拒绝未记入（\(dropped.joined(separator: "；"))）") }
      if !q.isEmpty { parts.append("还剩 \(q.count) 笔待同步") }
      msg = parts.joined(separator: "；")
    }
  }

  func addUsage(plate: String, name: String, category: String, km: Double?, hours: Double?,
                liters: Double, date: Date, handler: String, purpose: String, note: String,
                meterBefore: Double? = nil, meterAfter: Double? = nil,
                ledgers: [String] = ["自用"], aliases: [String] = [],
                aliasesReplace: Bool = false) async -> Bool {
    var body: [String: FUJSONValue] = [
      "liters": .num(liters), "operator": .str(operatorName), "time": .str(FUdayString(date)),
      "ledgers": .arr((ledgers.isEmpty ? ["自用"] : ledgers).map { .str($0) }),
    ]
    let p = FUnormPlate(plate)
    let n = name.trimmingCharacters(in: .whitespaces)
    if !p.isEmpty { body["plate"] = .str(p) }
    if !n.isEmpty { body["name"] = .str(n) }
    if !category.isEmpty { body["category"] = .str(category) }
    if let km { body["km"] = .num(km) }
    if let hours { body["hours"] = .num(hours) }
    if let meterBefore { body["meterBefore"] = .num(meterBefore) }
    if let meterAfter { body["meterAfter"] = .num(meterAfter) }
    if !handler.isEmpty { body["handler"] = .str(handler) }
    if !purpose.isEmpty { body["purpose"] = .str(purpose) }
    if !note.isEmpty { body["note"] = .str(note) }
    var ops: [(path: String, body: [String: FUJSONValue], label: String)] =
      [("/admin/usage", body, "用油")]
    // 别名增删走 equipment-model（整表替换或并入），排在用油之后保序
    if aliasesReplace || !aliases.isEmpty {
      var model: [String: FUJSONValue] = [
        "category": .str(category.isEmpty ? "其他" : category),
        "operator": .str(operatorName),
        "aliases": .arr(aliases.map { .str($0) }),
      ]
      if aliasesReplace { model["aliasesReplace"] = .bool(true) }
      if !p.isEmpty {
        model["plate"] = .str(p)
        model["name"] = .str(n.isEmpty ? p : n)
      } else if !n.isEmpty {
        model["name"] = .str(n)
      }
      if model["name"] != nil { ops.append(("/admin/equipment-model", model, "设备别名")) }
    }
    return await performWrites(ops, doneMsg: "用油已记入云端")
  }

  func addRefuel(liters: Double, date: Date, supplier: String, note: String,
                 bol: String = "",
                 meterBefore: Double?, meterAfter: Double?) async -> Bool {
    var body: [String: FUJSONValue] = [
      "liters": .num(liters), "operator": .str(operatorName), "time": .str(FUdayString(date)),
    ]
    if !supplier.isEmpty { body["supplier"] = .str(supplier) }
    if !bol.isEmpty { body["bol"] = .str(bol) }
    if !note.isEmpty { body["note"] = .str(note) }
    if let meterBefore { body["meterBefore"] = .num(meterBefore) }
    if let meterAfter { body["meterAfter"] = .num(meterAfter) }
    return await performWrites([("/admin/refuel", body, "进油")], doneMsg: "进油已记入云端")
  }

  /// 盘点校准提交：时刻取当日 23:59（晚于该日全部用油，日终库存=实测），dedupeKey 防重复
  func addAdjust(date: Date, measured: Double, note: String) async -> Bool {
    let day = FUdayString(date)
    var body: [String: FUJSONValue] = [
      "time": .str(day + "T23:59"), "measured": .num(measured),
      "system": .num(remaining), "operator": .str(operatorName),
      "dedupeKey": .str("stock-\(day.replacingOccurrences(of: "-", with: ""))-" + String(format: "%.2f", measured)),
    ]
    if !note.isEmpty { body["note"] = .str(note) }
    return await performWrites([("/admin/adjust", body, "盘点校准")],
                               doneMsg: "盘点校准已提交，库存已对齐实测 \(FUfmtL(measured)) L")
  }

  /// 新增/编辑设备档案：改名/改类别/别名走 equipment-model 同步全部台账；
  /// 改车牌（含无牌↔有牌）先按新身份建档再 merge-equipment 并档移台账（不可撤销，调用方已确认）。
  /// 初始公里/小时/备注云端接口不收，存本机 overlay 合并显示。
  func saveEquipment(original: FURow?, name: String, category: String, plate: String,
                     aliases: [String], initialKm: Double?, initialHours: Double?,
                     note: String) async -> Bool {
    let n = name.trimmingCharacters(in: .whitespaces)
    let p = FUnormPlate(plate)
    let cat = category.isEmpty ? "其他" : category
    guard !n.isEmpty else { msg = "设备名称不能为空"; return false }
    let oldName = original?["name"]?.s ?? ""
    let oldPlate = FUnormPlate(original?["plate"]?.s ?? "")
    var ops: [(path: String, body: [String: FUJSONValue], label: String)] = []
    func modelOp(plate: String, name: String, newName: String?) -> [String: FUJSONValue] {
      var b: [String: FUJSONValue] = [
        "name": .str(name), "category": .str(cat), "operator": .str(operatorName),
        "aliases": .arr(aliases.map { .str($0) }), "aliasesReplace": .bool(true),
      ]
      if !plate.isEmpty { b["plate"] = .str(plate) }
      if let newName { b["newName"] = .str(newName) }
      return b
    }
    if original == nil || oldPlate == p {
      // 新增，或车牌不变的改名/改类/改别名
      if !p.isEmpty {
        ops.append(("/admin/equipment-model", modelOp(plate: p, name: n, newName: nil), "设备档案"))
      } else {
        let identity = oldName.isEmpty ? n : oldName
        ops.append(("/admin/equipment-model",
                    modelOp(plate: "", name: identity, newName: identity == n ? nil : n), "设备档案"))
      }
    } else {
      // 改车牌：新身份建档（带新名/类别/别名）→ 旧档并入新档（台账/照片/别名一并迁移）
      if !p.isEmpty {
        ops.append(("/admin/equipment-model", modelOp(plate: p, name: n, newName: nil), "设备档案"))
      } else {
        ops.append(("/admin/equipment-model", modelOp(plate: "", name: n, newName: nil), "设备档案"))
      }
      var merge: [String: FUJSONValue] = ["operator": .str(operatorName)]
      if !oldPlate.isEmpty { merge["fromPlate"] = .str(oldPlate) } else { merge["fromName"] = .str(oldName) }
      if !p.isEmpty { merge["toPlate"] = .str(p) } else { merge["toName"] = .str(n) }
      ops.append(("/admin/merge-equipment", merge, "设备并档"))
    }
    let ok = await performWrites(ops, doneMsg: original == nil
      ? "设备档案已新增并同步云端" : "设备档案已保存，台账已同步")
    if ok {
      // 云端保存成功/已入队才落本机补充字段，失败不留孤儿 overlay
      saveOverlay(name: n, plate: p, initialKm: initialKm, initialHours: initialHours, note: note)
      equipments = applyOverlay(equipments); saveCache()
    }
    return ok
  }

  // MARK: - 记录编辑 / 删除（安卓同口径：编辑走 /sync 单条合并，删除走墓碑）
  /// 编辑单条记录。PIN 登录走 /sync 只推这一条（updatedAt 推进，服务端合并；
  /// 成员只能改自己记录、校准仅管理员，服务端中和/冲突时回读校验不假成功）。
  /// 无 PIN 时用油升数更正可走 /admin/correct-usage，其余字段明示需 PIN 登录。
  /// 断网入离线队列保序补发，本机先乐观更新显示。
  func editRecord(collection: String, original: FURow, edited: FURow) async -> Bool {
    let id = original["id"]?.s ?? original["id"]?.n.map { String(Int($0)) } ?? ""
    guard !id.isEmpty else { msg = "这条记录没有 id，无法编辑，请刷新后重试"; return false }
    guard !busy else { msg = "正在同步/写入中，请稍候再编辑"; return false }
    if hasPIN {
      var row = edited
      row["id"] = original["id"]
      row["updatedAt"] = .num(Date().timeIntervalSince1970 * 1000)
      let body: [String: FUJSONValue] = ["clientData": .obj([collection: .arr([.obj(row)])])]
      busy = true; defer { busy = false }
      do {
        let j = try await pinRequest("/sync", method: "POST", body: .obj(body))
        let conflicts = j["conflicts"]?.a ?? []
        let conflicted = conflicts.contains { ($0.o["id"]?.s ?? "") == id }
        // 回读校验：服务端返回行升数与提交不一致 = 被中和/冲突保留，不报成功
        let serverRow = (j["data"]?.o[collection]?.a ?? [])
          .first { ($0.o["id"]?.s ?? "") == id }?.o
        let litersMismatch = serverRow != nil && row["liters"]?.n != nil
          && abs((serverRow?["liters"]?.n ?? -1) - (row["liters"]?.n ?? 0)) > 0.001
        busy = false
        await refresh()
        if conflicted || litersMismatch {
          msg = "编辑未生效：服务端保留了云端版本（可能他人已改或无权改这条），已刷新为云端数据"
          return false
        }
        msg = "记录已编辑并同步云端"
        return true
      } catch let e as ApiError {
        msg = "编辑失败：\(e.text)"
        return false
      } catch {
        enqueue(path: "/sync", body: body, label: "编辑记录")
        applyLocalEdit(collection: collection, row: row)
        msg = "无网络，编辑已存本机待同步队列（共 \(pendingCount) 笔），联网自动补发"
        return true
      }
    }
    // 无 PIN 回落：用油仅升数变化走更正规则接口（纸质为准口径，幂等）
    let editableKeys = ["liters", "km", "hours", "handler", "purpose", "note",
                        "supplier", "bol", "meterBefore", "meterAfter", "time", "ledgers"]
    let changed = editableKeys.filter { original[$0] != edited[$0] }
    if collection == "usages", changed == ["liters"],
       let from = original["liters"]?.n, let to = edited["liters"]?.n {
      var body: [String: FUJSONValue] = [
        "time": .str(String((original["time"]?.s ?? "").prefix(10))),
        "fromLiters": .num(from), "toLiters": .num(to),
        "operator": .str(operatorName),
      ]
      let plate = FUnormPlate(original["plate"]?.s ?? "")
      if !plate.isEmpty { body["plate"] = .str(plate) }
      else { body["name"] = .str(original["equipName"]?.s ?? "") }
      return await performWrites([("/admin/correct-usage", body, "用油升数更正")],
                                 doneMsg: "升数已更正并同步云端")
    }
    msg = "编辑这条记录需先用名字+PIN 登录（设置页「PIN 登录」）；未登录时只能更正用油升数"
    return false
  }

  func applyLocalEdit(collection: String, row: FURow) {
    let id = row["id"]?.s ?? ""
    func swap(_ rows: [FURow]) -> [FURow] {
      rows.map { ($0["id"]?.s ?? "") == id ? row : $0 }
    }
    switch collection {
    case "usages": usages = swap(usages)
    case "refuels": refuels = swap(refuels)
    case "adjusts": adjusts = swap(adjusts)
    case "equipments": equipments = applyOverlay(swap(equipments))
    default: break
    }
    saveCache()
  }

  /// 删除单条记录/设备档案：/admin/delete 写墓碑同步删除（断网入队保序）。
  /// 调用方已过操作密码门+确认弹窗。删设备档案不删其用油台账（与服务端一致）。
  func deleteRecord(collection: String, row: FURow, label: String) async -> Bool {
    let id = row["id"]?.s ?? row["id"]?.n.map { String(Int($0)) } ?? ""
    guard !id.isEmpty else { msg = "这条记录没有 id，无法删除，请刷新后重试"; return false }
    let body: [String: FUJSONValue] = [
      "collection": .str(collection), "id": .str(id), "operator": .str(operatorName),
    ]
    let ok = await performWrites([("/admin/delete", body, label)],
                                 doneMsg: "\(label)已删除并同步云端")
    if ok {
      // 已入队待补发时本机先移除显示；服务端若拒绝，补发汇报后刷新恢复
      func drop(_ rows: [FURow]) -> [FURow] { rows.filter { ($0["id"]?.s ?? "") != id } }
      switch collection {
      case "usages": usages = drop(usages)
      case "refuels": refuels = drop(refuels)
      case "adjusts": adjusts = drop(adjusts)
      case "equipments":
        equipments = drop(equipments)
        saveOverlay(name: row["name"]?.s ?? "", plate: row["plate"]?.s ?? "",
                    initialKm: nil, initialHours: nil, note: "")
      default: break
      }
      saveCache()
    }
    return ok
  }

  // MARK: - 操作密码（用户自设 / 服务端校验，零硬编码）
  // 旧版固定口令已停用：首次使用引导自设，台账/缓存/队列等旧数据不受影响。
  // 本机只存加盐迭代哈希于 Keychain；PIN 管理员优先走服务端 /auth/op-verify，
  // 服务端未配置/断网/成员账号回落本机自设校验。密码与令牌不进日志/剪贴板。
  var hasLocalOpPassword: Bool { FUKeychain.load(account: "op-pass-hash") != nil }
  private func opHash(_ password: String, salt: Data, iterations: Int) -> Data {
    var digest = Data(SHA256.hash(data: salt + Data(password.utf8)))
    for _ in 1..<max(1, iterations) {
      digest = Data(SHA256.hash(data: digest + salt))
    }
    return digest
  }
  @discardableResult
  func setLocalOpPassword(_ password: String) -> Bool {
    guard password.count >= 6 else { msg = "操作密码至少 6 位"; return false }
    var salt = Data(count: 16)
    let status = salt.withUnsafeMutableBytes {
      SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!)
    }
    guard status == errSecSuccess else { msg = "设置操作密码失败，请重试"; return false }
    let iterations = 60000
    let hash = opHash(password, salt: salt, iterations: iterations)
    let stored = "v1$\(iterations)$\(salt.base64EncodedString())$\(hash.base64EncodedString())"
    FUKeychain.save(stored, account: "op-pass-hash")
    UserDefaults.standard.removeObject(forKey: "fuOpFailCount")
    UserDefaults.standard.removeObject(forKey: "fuOpLockUntil")
    return true
  }
  func clearLocalOpPassword() {
    FUKeychain.delete(account: "op-pass-hash")
    FUKeychain.delete(account: "op-token")
  }
  private func verifyLocalOpPassword(_ password: String) -> (Bool, String) {
    guard let stored = FUKeychain.load(account: "op-pass-hash") else {
      return (false, "尚未自设操作密码，请先在设置页「操作密码」里设置")
    }
    let defaults = UserDefaults.standard
    let lockUntil = defaults.double(forKey: "fuOpLockUntil")
    if lockUntil > Date().timeIntervalSince1970 {
      let mins = Int(ceil((lockUntil - Date().timeIntervalSince1970) / 60))
      return (false, "操作密码连续输错已锁定，请约 \(mins) 分钟后再试")
    }
    let parts = stored.split(separator: "$").map(String.init)
    guard parts.count == 4, parts[0] == "v1", let iterations = Int(parts[1]),
          let salt = Data(base64Encoded: parts[2]),
          let expected = Data(base64Encoded: parts[3]) else {
      return (false, "本机操作密码记录损坏，请在设置页重置（旧台账数据不受影响）")
    }
    let got = opHash(password, salt: salt, iterations: iterations)
    var diff: UInt8 = 0
    for i in 0..<min(got.count, expected.count) { diff |= got[i] ^ expected[i] }
    if diff == 0 && got.count == expected.count {
      defaults.removeObject(forKey: "fuOpFailCount")
      return (true, "")
    }
    let fails = defaults.integer(forKey: "fuOpFailCount") + 1
    if fails >= 5 {
      defaults.set(Date().timeIntervalSince1970 + 15 * 60, forKey: "fuOpLockUntil")
      defaults.removeObject(forKey: "fuOpFailCount")
      return (false, "操作密码不对，连续输错已锁定 15 分钟")
    }
    defaults.set(fails, forKey: "fuOpFailCount")
    return (false, "操作密码不对")
  }
  /// 操作密码校验：PIN 管理员先服务端验（/auth/op-verify，令牌存 Keychain）；
  /// 服务端明确拒绝（401/429）不回落；未配置（503）/成员（403）/断网回落本机自设。
  func verifyOpPassword(_ password: String) async -> (Bool, String) {
    guard !password.isEmpty else { return (false, "请输入操作密码") }
    if isPINAdmin, let u = URL(string: base + "/auth/op-verify"), u.host != nil {
      var req = URLRequest(url: u)
      req.httpMethod = "POST"; req.timeoutInterval = 15
      req.setValue("application/json", forHTTPHeaderField: "content-type")
      req.setValue(pinToken, forHTTPHeaderField: "x-user-token")
      req.httpBody = try? JSONEncoder().encode(
        FUJSONValue.obj(["password": .str(password)]))
      if let (d, resp) = try? await URLSession.shared.data(for: req) {
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let j = (try? JSONDecoder().decode(FUJSONValue.self, from: d))?.o ?? [:]
        if code == 200, j["ok"]?.isTrue == true {
          if let tok = j["opToken"]?.s, !tok.isEmpty {
            FUKeychain.save(tok, account: "op-token")
          }
          return (true, "")
        }
        if code == 401 { return (false, "操作密码不对（服务端校验）") }
        if code == 429 { return (false, "操作密码连续输错，服务端已临时锁定，请稍后再试") }
        // 403/503 等：服务端校验不可用，回落本机自设
      }
      // 断网：回落本机自设（已设置时）
      if hasLocalOpPassword { return verifyLocalOpPassword(password) }
      return (false, "无法连接服务端校验操作密码，且本机尚未自设；联网后重试或先在设置页自设")
    }
    return verifyLocalOpPassword(password)
  }

  // MARK: - 成员管理（/auth/members，管理员密钥或管理员 PIN）
  func loadMembers() async {
    guard !busy else { msg = "正在同步/写入中，请稍候再刷新成员"; return }
    busy = true; defer { busy = false }
    do {
      let j = try await request("/auth/members", method: "GET", body: nil)
      members = (j["members"]?.a ?? []).map { $0.o }
      membersLoaded = true
      msg = "成员列表已刷新（\(members.count) 人）"
    } catch let e as ApiError {
      msg = e.text
    } catch {
      msg = "成员列表刷新失败：网络异常"
    }
  }
  /// 加成员：服务端生成 6 位 PIN 只返回一次，返回给界面当场显示
  func addMember(name: String, email: String, isAdmin: Bool) async -> String? {
    let n = name.trimmingCharacters(in: .whitespaces)
    guard !n.isEmpty else { msg = "成员名字不能为空"; return nil }
    var body: [String: FUJSONValue] = ["name": .str(n), "role": .str(isAdmin ? "admin" : "member")]
    let em = email.trimmingCharacters(in: .whitespaces)
    if !em.isEmpty { body["email"] = .str(em) }
    guard !busy else { msg = "正在同步/写入中，请稍候再加成员"; return nil }
    busy = true; defer { busy = false }
    do {
      let j = try await request("/auth/members", method: "POST", body: .obj(body))
      let pin = j["pin"]?.s ?? (j["pin"]?.n.map { String(Int($0)) } ?? "")
      msg = "成员 \(n) 已添加"
      busy = false
      await loadMembers()
      return pin  // 空串=已添加但服务端未回 PIN，界面须明说防重复添加
    } catch let e as ApiError {
      msg = e.text; return nil
    } catch {
      msg = "加成员失败：网络异常"; return nil
    }
  }
  func memberAction(_ path: String, body: [String: FUJSONValue], doneMsg: String) async -> [String: FUJSONValue]? {
    guard !busy else { msg = "正在同步/写入中，请稍候再操作成员"; return nil }
    busy = true; defer { busy = false }
    do {
      let j = try await request(path, method: "POST", body: .obj(body))
      msg = doneMsg
      busy = false
      await loadMembers()
      return j
    } catch let e as ApiError {
      msg = e.text; return nil
    } catch {
      msg = "操作失败：网络异常"; return nil
    }
  }
  func setMemberEmail(name: String, email: String) async -> Bool {
    await memberAction("/auth/members/email",
                       body: ["name": .str(name), "email": .str(email.trimmingCharacters(in: .whitespaces))],
                       doneMsg: "成员 \(name) 邮箱已保存") != nil
  }
  func setMemberDisabled(name: String, disabled: Bool) async -> Bool {
    await memberAction("/auth/members/disable",
                       body: ["name": .str(name), "disabled": .bool(disabled)],
                       doneMsg: disabled ? "成员 \(name) 已停用（会话已撤销）" : "成员 \(name) 已启用") != nil
  }
  func resetMemberPin(name: String) async -> String? {
    guard let j = await memberAction("/auth/members/reset", body: ["name": .str(name)],
                                     doneMsg: "成员 \(name) PIN 已重置（旧会话已撤销）") else { return nil }
    let pin = j["pin"]?.s ?? (j["pin"]?.n.map { String(Int($0)) } ?? "")
    return pin  // 空串=已重置但服务端未回 PIN
  }
}

enum FUKeychain {
  static let service = "gs.vi.fuel"
  static let account = "admin-key"
  static func save(_ v: String, account: String = FUKeychain.account) {
    delete(account: account)
    let q: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecValueData as String: Data(v.utf8),
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    SecItemAdd(q as CFDictionary, nil)
  }
  static func load(account: String = FUKeychain.account) -> String? {
    let q: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var out: AnyObject?
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
          let d = out as? Data else { return nil }
    return String(data: d, encoding: .utf8)
  }
  static func delete(account: String = FUKeychain.account) {
    let q: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    SecItemDelete(q as CFDictionary)
  }
}
