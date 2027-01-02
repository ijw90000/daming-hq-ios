import Foundation
import CryptoKit
#if canImport(UIKit)
import UIKit
#endif

// 智仓/油管家共用登录令牌：只存 Keychain（照 HQViews HQKeychain 封装），不再明文落 zhicang.json；
// 旧文件里的明文 token 读到即迁移入 Keychain，随后重写文件清除（见 ZCStore.init / FUStore.loadSharedToken）。
enum ZCSharedToken {
  static let keychainKey = "zc-token"
  static func load() -> String { HQKeychain.get(keychainKey) }
  static func store(_ token: String) {
    if token.isEmpty { HQKeychain.delete(keychainKey) } else { HQKeychain.set(keychainKey, token) }
  }
}
// zhicang.json 受保护原子写 + .bak 轮换：写前把上一版轮换为 zhicang.json.bak；
// .bak 同样剔除旧明文 token（迁移后备份里不留明文），旧文件不是 JSON 对象时不轮换，
// 免得把可能含明文的损坏文件原样复制进备份。
enum ZCProtectedFile {
  static let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
  // 后台串行写盘（P2）：全量编码+写盘移出主线程，台账大时不再卡界面；
  // 同一文件只保留最新一份待写（合并连续 save），串行队列保证与油管家
  // 读-改-写不交错、防并发写坏。退到后台前 flush 同步落盘防丢。
  private static let queue = DispatchQueue(label: "gs.vi.daminghq.zcfile", qos: .utility)
  private static let lock = NSLock()
  private static var pendingData: [URL: Data] = [:]
  private static var pendingJSON: [URL: ZCJSONValue] = [:]
  private static var draining = false
  private static var lifecycleHooked = false
  static func write(_ data: Data, to url: URL) {
    lock.lock(); pendingData[url] = data; pendingJSON[url] = nil; lock.unlock()
    scheduleDrain()
  }
  // 编码也在后台：主线程只交值快照，连续 save 只编码最新一份。
  static func writeJSON(_ j: ZCJSONValue, to url: URL) {
    lock.lock(); pendingJSON[url] = j; pendingData[url] = nil; lock.unlock()
    scheduleDrain()
  }
  private static func scheduleDrain() {
    hookLifecycle()
    lock.lock()
    if draining { lock.unlock(); return }
    draining = true; lock.unlock()
    queue.async { drain() }
  }
  private static func drain() {
    while true {
      lock.lock()
      if pendingData.isEmpty && pendingJSON.isEmpty {
        draining = false; lock.unlock(); return
      }
      let datas = pendingData; let jsons = pendingJSON
      pendingData = [:]; pendingJSON = [:]; lock.unlock()
      for (url, j) in jsons {
        if let d = try? JSONEncoder().encode(j) { writeNow(d, to: url) }
      }
      for (url, d) in datas { writeNow(d, to: url) }
    }
  }
  // 同步落盘全部待写（退后台/油管家读-改-写前调用）：等串行队列排空。
  static func flush() { queue.sync { drain() } }
  // 读-改-写原子段：在串行队列内先落待写再执行，防读到旧文件后覆盖新数据。
  static func syncRMW<T>(_ body: () -> T) -> T {
    queue.sync { drain(); return body() }
  }
  static func writeNow(_ data: Data, to url: URL) {
    rotateBackup(of: url)
    try? data.write(to: url, options: writeOptions)
  }
  private static func hookLifecycle() {
    lock.lock()
    if lifecycleHooked { lock.unlock(); return }
    lifecycleHooked = true; lock.unlock()
    #if canImport(UIKit)
    NotificationCenter.default.addObserver(
      forName: UIApplication.willResignActiveNotification, object: nil, queue: nil) { _ in
      flush()
    }
    #endif
  }
  static func rotateBackup(of url: URL) {
    guard let old = try? Data(contentsOf: url) else { return }
    var bak = old
    if old.range(of: Data("\"token\"".utf8)) != nil {
      guard var j = (try? JSONSerialization.jsonObject(with: old)) as? [String: Any] else { return }
      j.removeValue(forKey: "token")
      guard let clean = try? JSONSerialization.data(withJSONObject: j) else { return }
      bak = clean
    }
    try? bak.write(to: url.appendingPathExtension("bak"), options: writeOptions)
  }
}

struct ZCLowSpecItem {
  var mat: ZCRow
  var spec: ZCRow?
  var specKey: String
  var stock: Double
  var warn: Double
}
// zhicang.json 解码结果快照（v1.9.16 丝滑）：后台队列读文件解码成快照，再回主线程发布；
struct ZCSnapshot: Equatable {
  var user = ""
  var role = ""
  var token = ""
  var genId = ""
  var serverSeq: Double = 0
  var lastSync: Double = 0
  var firstSyncDone = false
  var baseline: [String:String] = [:]
  var tombstones: [String:[String:Double]] = [:]
  var collections: [String:[ZCRow]] = [:]
  // 磁盘文件里是否还有旧明文 token（迁移后须重写文件清除；仅内存标记，不落盘）
  var hadPlaintextToken = false
}
// 本机回收站条目：删除时整行存本机文件（不进云同步，见 ZCStore.stashRecycle）
struct ZCRecycleEntry: Identifiable {
  var collection: String
  var uuid: String
  var deletedAt: Double
  var row: ZCRow
  var id: String { collection + "|" + uuid }
}
@MainActor final class ZCStore: ObservableObject {
  @Published var user: String = ""
  @Published var role: String = ""
  @Published var token: String = ""
  @Published var busy = false
  @Published var msg = ""
  // 同步进行中又有本地修改/再次请求同步时置位，当前同步结束自动再同步一轮，
  // 防 addRecords 等在 busy 时调 syncMerge 被静默丢弃、本地新数据长期不上云。
  private var syncPending = false
  private func finishSync() {
    busy = false
    if syncPending { syncPending = false; Task { await syncMerge() } }
  }
  // 派生数据缓存（切页卡顿修复）：collections 任何变更（含子脚本赋值 collections[k]=…、
  // apply()/applyData() 整体赋值）都经 didSet 失效全部派生缓存；数据不变时五页 body
  // 重求值直接命中缓存，不再全量重演台账。缓存只存与原计算完全相同的结果，不改口径。
  @Published var collections: [String:[ZCRow]] = [:] {
    didSet { invalidateDerivedCache() }
  }
  private(set) var dataVersion = 0
  private var cachedSpecIndex: [String:[ZCRow]]? = nil
  private var cachedMatByUuid: [String:ZCRow]? = nil
  private var cachedWhByUuid: [String:ZCRow]? = nil
  private var cachedMaterialsByName: [ZCRow]? = nil
  private var cachedWarehousesByName: [ZCRow]? = nil
  private var cachedRecordsDesc: [ZCRow]? = nil
  private var cachedRecordsAsc: [ZCRow]? = nil
  private var cachedGroupedRecords: [String:[ZCRow]]? = nil
  private var cachedSpecCells: [String:[String:[String:Double]]]? = nil
  private var cachedStockCells: [String:[String:Double]]? = nil
  private var cachedLowStock: (sc: [String:[String:[String:Double]]], items: [ZCLowSpecItem])? = nil
  private var cachedRecipientHistory: [String]? = nil
  private var cachedOperatorHistory: [String]? = nil
  private var cachedUnitHistory: [String]? = nil
  private var cachedMemos: [ZCRow]? = nil
  private var cachedMaterialSearch: [String:String]? = nil
  private var cachedHomeStats: (dayStarts: [Double], todayIn: Double, todayOut: Double,
                                trend: [(Double, Double)])? = nil
  private func invalidateDerivedCache() {
    dataVersion &+= 1
    cachedSpecIndex = nil; cachedMatByUuid = nil; cachedWhByUuid = nil
    cachedMaterialsByName = nil; cachedWarehousesByName = nil
    cachedRecordsDesc = nil; cachedRecordsAsc = nil; cachedGroupedRecords = nil
    cachedSpecCells = nil; cachedStockCells = nil; cachedLowStock = nil
    cachedRecipientHistory = nil; cachedOperatorHistory = nil; cachedUnitHistory = nil
    cachedMemos = nil; cachedHomeStats = nil; cachedMaterialSearch = nil
  }
  @Published var lastSync: Double = 0
  // 本机回收站整行备份（zhicang-recycle.json，只存本机、不进同步 payload）
  @Published var recycleEntries: [ZCRecycleEntry] = []
  // 本地数据是否已加载完成。未完成前禁止写盘与同步/登录（见 save 与各入口守卫），
  // 防止空占位覆盖原 zhicang.json 或把空集合推上云。
  @Published var loaded = false
  // 本实例自 init 后是否已保存过本地修改：后台重读完成时若已修改，不再用磁盘旧值覆盖内存。
  private var locallyModified = false
  // 本实例上次与 Keychain 对齐的令牌：save 时据此分辨「油管家在别处更新了令牌」（采纳 Keychain）
  // 与「本机刚登录/退出」（以本机 token 为准写回/删除），防旧令牌覆盖新令牌。
  private var lastKeychainToken = ""
  // 进程内最近一份已加载/已保存的快照：同进程再建 store（重进智仓、工作台/搜索临时读数）
  // 先同步用它占位显示，不等解码；随后仍后台重读磁盘校准（油管家可能刚更新过共用令牌）。
  private static var cachedSnapshot: ZCSnapshot? = nil
  var genId = ""
  var serverSeq: Double = 0
  var baseline: [String:String] = [:]
  var firstSyncDone = false
  var tombstones: [String:[String:Double]] = [:]
  let authBases = ["https://kg.vi.gs/auth", "https://auth.vi.gs", "https://daming-auth.pages.dev"]
  let syncBase = "https://daming-wms-sync.ijw90000.workers.dev"
  let colls = ["warehouses","materials","records","adjusts","memos","clearedCells","specs"]

  var fileURL: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("zhicang.json")
  }
  init() {
    if let snap = Self.cachedSnapshot {
      apply(snap)
      // 进程内快照与 Keychain 对齐：油管家可能刚更新过共用令牌，以 Keychain 为准；
      // 快照有令牌而 Keychain 空（旧版进程内残留）则补存 Keychain。
      let kc = ZCSharedToken.load()
      if !kc.isEmpty { token = kc }
      else if !token.isEmpty { ZCSharedToken.store(token) }
      lastKeychainToken = token
      loaded = true
    }
    // 读文件与 JSON 解码移后台，不阻塞打开智仓的首帧；完成后回主线程发布。
    let url = fileURL
    let keys = colls
    Task {
      let snap = await Task.detached(priority: .userInitiated) {
        ZCStore.readSnapshot(url: url, colls: keys)
      }.value
      // 文件不存在/损坏时 snap 为 nil：保留占位（空或进程内快照）并放行，与原同步加载失败行为一致。
      // 本实例已保存过修改时跳过覆盖：内存与文件都已是新值，磁盘读到的可能是修改前旧值。
      var needRewrite = false
      if var snap {
        // 令牌迁移：Keychain 已有以 Keychain 为准（油管家可能刚更新）；只有文件明文则迁入 Keychain。
        let kc = ZCSharedToken.load()
        if !kc.isEmpty { snap.token = kc }
        // 本实例已改过（含刚退出登录删了 Keychain）时磁盘明文是旧值，不迁回，防退出后令牌复活。
        else if !snap.token.isEmpty && !self.locallyModified { ZCSharedToken.store(snap.token) }
        needRewrite = snap.hadPlaintextToken
        snap.hadPlaintextToken = false
        if !self.locallyModified {
          Self.cachedSnapshot = snap
          if snap != self.makeSnapshot() { self.apply(snap) }
          self.lastKeychainToken = self.token
        }
      } else if self.token.isEmpty {
        // 文件没了但 Keychain 还有令牌：恢复登录态（账号/角色从令牌载荷取），不逼用户重登。
        let kc = ZCSharedToken.load()
        if !kc.isEmpty {
          self.token = kc
          let payload = self.tokenPayload(kc)
          if let u = payload["u"]?.s, !u.isEmpty { self.user = u }
          if let r = payload["r"]?.s { self.role = r }
          self.lastKeychainToken = kc
        }
      }
      self.loaded = true
      // 文件里还有旧明文 token：立即重写清除（save 不再写 token，.bak 轮换也剔除）。
      // 本实例已改过数据时文件已被 save 重写过，无需再写。
      if needRewrite && !self.locallyModified { self.save() }
    }
  }

  // 后台线程执行：只读文件并解码，不碰任何 @Published 状态。
  nonisolated static func readSnapshot(url: URL, colls: [String]) -> ZCSnapshot? {
    guard let d = try? Data(contentsOf: url),
          let j = try? JSONDecoder().decode(ZCJSONValue.self, from: d) else { return nil }
    let o = j.o
    var snap = ZCSnapshot()
    snap.user = o["user"]?.s ?? ""; snap.role = o["role"]?.s ?? ""; snap.token = o["token"]?.s ?? ""
    snap.hadPlaintextToken = o["token"] != nil
    snap.genId = o["genId"]?.s ?? ""; snap.serverSeq = o["serverSeq"]?.n ?? 0
    snap.lastSync = o["lastSync"]?.n ?? 0
    snap.firstSyncDone = o["firstSyncDone"] == .bool(true)
    if let b = o["baseline"]?.o { snap.baseline = b.mapValues { $0.s } }
    if let t = o["tombstones"]?.o { for (k,v) in t { snap.tombstones[k] = v.o.mapValues { $0.n } } }
    if let c = o["collections"]?.o {
      for k in colls { snap.collections[k] = (c[k]?.a ?? []).map { $0.o } }
    }
    return snap
  }
  private func apply(_ snap: ZCSnapshot) {
    user = snap.user; role = snap.role; token = snap.token
    genId = snap.genId; serverSeq = snap.serverSeq; lastSync = snap.lastSync
    firstSyncDone = snap.firstSyncDone
    baseline = snap.baseline; tombstones = snap.tombstones
    collections = snap.collections
    invalidateDerivedCache()  // 显式兜底：不单靠 didSet（init 内赋值观察器不触发）
  }
  private func makeSnapshot() -> ZCSnapshot {
    ZCSnapshot(user: user, role: role, token: token, genId: genId,
               serverSeq: serverSeq, lastSync: lastSync, firstSyncDone: firstSyncDone,
               baseline: baseline, tombstones: tombstones, collections: collections)
  }
  func save() {
    // 加载未完成禁止写盘：此刻内存是空占位，写盘会覆盖原 zhicang.json 造成数据丢失。
    // 界面在 loaded 前不开放编辑/登录/同步，正常路径不会走到这里丢弃保存。
    guard loaded else { return }
    invalidateDerivedCache()  // 显式兜底：所有本地修改路径最终都 save()，确保派生缓存不陈旧
    locallyModified = true
    // 令牌只进 Keychain：Keychain 变了而本机 token 没动 = 油管家在别处更新过，先采纳防旧令牌覆盖；
    // 本机 token 动过（登录/退出）则以本机为准写回/删除。
    let kc = ZCSharedToken.load()
    if kc != lastKeychainToken && token == lastKeychainToken {
      token = kc
      if !kc.isEmpty {
        let payload = tokenPayload(kc)
        if let u = payload["u"]?.s, !u.isEmpty { user = u }
        if let r = payload["r"]?.s { role = r }
      }
    } else if token != kc {
      ZCSharedToken.store(token)
    }
    lastKeychainToken = token
    Self.cachedSnapshot = makeSnapshot()
    var c: [String:ZCJSONValue] = [:]
    for k in colls { c[k] = .arr((collections[k] ?? []).map { .obj($0) }) }
    // 不写 token：令牌只存 Keychain，文件里不再留明文（旧文件明文在 init 迁移后由此重写清除）。
    let j: ZCJSONValue = .obj([
      "user": .str(user), "role": .str(role),
      "genId": .str(genId), "serverSeq": .num(serverSeq), "lastSync": .num(lastSync),
      "firstSyncDone": .bool(firstSyncDone),
      "baseline": .obj(baseline.mapValues { .str($0) }),
      "tombstones": .obj(tombstones.mapValues { .obj($0.mapValues { .num($0) }) }),
      "collections": .obj(c)])
    ZCProtectedFile.writeJSON(j, to: fileURL)  // 后台串行编码+写盘，主线程不卡
  }

  var warehouses: [ZCRow] { collections["warehouses"] ?? [] }
  var materials: [ZCRow] { collections["materials"] ?? [] }
  var records: [ZCRow] { collections["records"] ?? [] }
  // ---------- 派生索引/排序缓存（collections 变更即失效，见上方 didSet） ----------
  // 规格按 materialUuid 分组，组内保持 specs 原顺序（与原 filter 结果逐项一致）。
  func specIndex() -> [String:[ZCRow]] {
    if let c = cachedSpecIndex { return c }
    var idx: [String:[ZCRow]] = [:]
    for sp in collections["specs"] ?? [] { idx[sp["materialUuid"]?.s ?? "", default: []].append(sp) }
    cachedSpecIndex = idx
    return idx
  }
  // 物资/仓库按 uuid 索引：同 uuid 多行时首行胜（与原 materials.first / uniquingKeysWith 首行口径一致）。
  func materialsByUuid() -> [String:ZCRow] {
    if let c = cachedMatByUuid { return c }
    var idx: [String:ZCRow] = [:]
    for m in materials { let u = m["uuid"]?.s ?? ""; if idx[u] == nil { idx[u] = m } }
    cachedMatByUuid = idx
    return idx
  }
  func warehousesByUuid() -> [String:ZCRow] {
    if let c = cachedWhByUuid { return c }
    var idx: [String:ZCRow] = [:]
    // 无 uuid 键的行原 whName 永不命中（nil != 任意字符串），故不入索引，保持口径不变。
    for w in warehouses { if let u = w["uuid"]?.s, idx[u] == nil { idx[u] = w } }
    cachedWhByUuid = idx
    return idx
  }
  var materialsByName: [ZCRow] {
    if let c = cachedMaterialsByName { return c }
    let v = materials.sorted { ($0["name"]?.s ?? "") < ($1["name"]?.s ?? "") }
    cachedMaterialsByName = v
    return v
  }
  var warehousesByName: [ZCRow] {
    if let c = cachedWarehousesByName { return c }
    let v = warehouses.sorted { ($0["name"]?.s ?? "") < ($1["name"]?.s ?? "") }
    cachedWarehousesByName = v
    return v
  }
  // 记录按 ts 降序（台账/盘点用）：稳定排序，同 ts 保持 records 原顺序，
  // 与原「filter 后 sorted 降序」逐项一致（先排序再 filter 不改变相对顺序）。
  var recordsByTsDesc: [ZCRow] {
    if let c = cachedRecordsDesc { return c }
    let v = records.sorted { ($0["ts"]?.n ?? 0) > ($1["ts"]?.n ?? 0) }
    cachedRecordsDesc = v
    return v
  }
  // 记录按 ts 升序、次按 updatedAt 升序（库存重演用，口径同原 specCells 内排序）。
  var recordsByTsAsc: [ZCRow] {
    if let c = cachedRecordsAsc { return c }
    let v = records.sorted {
      let a = $0["ts"]?.n ?? 0, b = $1["ts"]?.n ?? 0
      if a != b { return a < b }
      return ($0["updatedAt"]?.n ?? 0) < ($1["updatedAt"]?.n ?? 0)
    }
    cachedRecordsAsc = v
    return v
  }
  // 记录按 materialUuid 分组（预测用，组内保持 records 原顺序，同原 predGroupedRecords）。
  func groupedRecordsByMaterial() -> [String:[ZCRow]] {
    if let c = cachedGroupedRecords { return c }
    var map: [String:[ZCRow]] = [:]
    for r in records { map[r["materialUuid"]?.s ?? "", default: []].append(r) }
    cachedGroupedRecords = map
    return map
  }
  // 物资泛搜索索引（预建缓存，数据变更随派生缓存失效）：每条档案一条检索串，
  // 含名称/编码/规格/类别/位置/单位/英文名/备注等全部文本字段、规格行字段、
  // 默认仓与规格仓名；斜杠别名整串与分段都在串内（搜「劳保服」命中「制服/工作服/劳保服」），
  // 汉字字段附拼音全拼+首字母（复用油管家 FUpinyinSearchText）。过滤只查缓存串，不重算。
  func materialSearchIndex() -> [String:String] {
    if let c = cachedMaterialSearch { return c }
    let skip: Set<String> = ["uuid", "materialUuid", "warehouseUuid", "defaultWarehouseUuid",
      "photo", "image", "url", "createdAt", "updatedAt"]
    func texts(_ row: ZCRow) -> [String] {
      var out: [String] = []
      for (k, v) in row where !skip.contains(k) {
        if !v.s.isEmpty && v.s.count <= 200 { out.append(v.s) }
        for item in v.a where !item.s.isEmpty && item.s.count <= 200 { out.append(item.s) }
      }
      return out
    }
    var idx: [String:String] = [:]
    for m in materials {
      var parts = texts(m)
      let dw = whName(m["defaultWarehouseUuid"]?.s ?? "")
      if !dw.isEmpty { parts.append(dw) }
      for sp in specRows(m["uuid"]?.s ?? "") {
        parts += texts(sp)
        let w = whName(sp["warehouseUuid"]?.s ?? "")
        if !w.isEmpty { parts.append(w) }
      }
      var hay: [String] = []
      for t in parts {
        hay.append(t.lowercased())
        for seg in t.split(whereSeparator: { "/／、,，;；|".contains($0) }) {
          hay.append(String(seg).lowercased())
        }
        let py = FUpinyinSearchText(t)
        if !py.isEmpty { hay.append(py) }
      }
      idx[m["uuid"]?.s ?? ""] = hay.joined(separator: " ")
    }
    cachedMaterialSearch = idx
    return idx
  }
  // 泛搜索匹配：多关键词空格分隔且关系，任意子串，大小写不敏感。
  func materialMatches(_ m: ZCRow, query: String) -> Bool {
    let tokens = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
    if tokens.isEmpty { return true }
    let hay = materialSearchIndex()[m["uuid"]?.s ?? ""] ?? ""
    return tokens.allSatisfy { hay.contains($0) }
  }
  func whName(_ uuid: String) -> String {
    warehousesByUuid()[uuid]?["name"]?.s ?? ""
  }
  // ---------- 规格级库存重演（v11.97 逐行对齐安卓 v11.95 DatabaseHelper.replayLedgerStock） ----------
  // 格键：物资 uuid -> 规格键 -> 仓库 uuid -> 数量。
  // 规格键 = specs 行 uuid；无规格行时按记录规格文本归一键（trim+小写），空规格用 ""。
  // 口径（安卓原样）：addStock 原始加减不钳位；出库/报废/调拨/工具借出 deductStock 按当时可用量
  // max(当前,0) 封顶扣；入库只认 whTo、盘点只认 whFrom 且绝对值定格不钳；非工具行 whFrom/whTo
  // 任一指向已删仓库整行跳过；工具借出瀑布扣减、超借余量记负（剩余可借再 max(0,·)）；
  // 工具归还落点：记录仓（现存）→ 同批借出主仓 → 档案默认仓（现存），无落点不加；
  // 清除标记按 (物资,规格,仓库) 归零，specUuid 空才清该仓全部规格。
  // v11.96 与安卓差 1 即源于旧口径：add 每格钳 max(0,·)、出库整笔减、无已删仓守卫、盘点钳 0。
  func specKeyOf(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespaces).lowercased()
  }
  func specRows(_ matUuid: String) -> [ZCRow] {
    specIndex()[matUuid] ?? []
  }
  func defaultSpecRow(_ matUuid: String) -> ZCRow? {
    let rows = specRows(matUuid)
    return rows.first { $0["isDefault"] == .bool(true) || $0["default"] == .bool(true) } ?? rows.first
  }
  // 记录归属规格键（与网页 resolveSpecId 同口径）：specUuid 命中 → 规格文本匹配 → 默认规格 → 文本键
  func resolveSpecKey(_ r: ZCRow) -> String {
    resolveSpecKey(r, rows: specRows(r["materialUuid"]?.s ?? ""))
  }
  // 带预建规格索引行的内部版本（specCells 重演用，避免每条记录全表 filter 规格）；口径与上完全一致。
  func resolveSpecKey(_ r: ZCRow, rows: [ZCRow]) -> String {
    if rows.isEmpty { return specKeyOf(r["materialSpec"]?.s ?? r["spec"]?.s ?? "") }
    let su = r["specUuid"]?.s ?? ""
    if !su.isEmpty, rows.contains(where: { ($0["uuid"]?.s ?? "") == su }) { return su }
    let k = specKeyOf(r["materialSpec"]?.s ?? r["spec"]?.s ?? "")
    if !k.isEmpty, let hit = rows.first(where: { specKeyOf($0["spec"]?.s ?? $0["name"]?.s ?? "") == k }) {
      return hit["uuid"]?.s ?? ""
    }
    // 等价于 defaultSpecRow(matUuid)：rows 即该物资全部规格行，顺序一致。
    let def = rows.first { $0["isDefault"] == .bool(true) || $0["default"] == .bool(true) } ?? rows.first
    return def?["uuid"]?.s ?? ""
  }
  func specRow(forKey key: String, matUuid: String) -> ZCRow? {
    specRows(matUuid).first { ($0["uuid"]?.s ?? "") == key }
  }
  func specCells() -> [String:[String:[String:Double]]] {
    if let c = cachedSpecCells { return c }
    var cells: [String:[String:[String:Double]]] = [:]
    let matByUuid = materialsByUuid()
    let specIdx = specIndex()
    let liveWh = Set(warehouses.map { $0["uuid"]?.s ?? "" }.filter { !$0.isEmpty })
    func round3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
    func get(_ mat: String, _ spec: String, _ wh: String) -> Double { cells[mat]?[spec]?[wh] ?? 0 }
    func set(_ mat: String, _ spec: String, _ wh: String, _ v: Double) {
      var bySpec = cells[mat] ?? [:]
      var byWh = bySpec[spec] ?? [:]
      byWh[wh] = round3(v)
      bySpec[spec] = byWh
      cells[mat] = bySpec
    }
    // 安卓 addStock：原始加减，不钳位（负格保留，总量含负库存）
    func add(_ mat: String, _ spec: String, _ wh: String, _ d: Double) {
      set(mat, spec, wh, get(mat, spec, wh) + d)
    }
    // 安卓 deductStock：只动用当时实际有的量 max(当前,0)，返回实际扣成数
    func deduct(_ mat: String, _ spec: String, _ wh: String, _ q: Double) -> Double {
      guard q > 0 else { return 0 }
      let cur = get(mat, spec, wh)
      let moved = min(q, max(0, cur))
      if moved > 0 { set(mat, spec, wh, cur - moved) }
      return moved
    }
    // recordsByTsAsc 为同一稳定排序的缓存，先排序后 filter 与原先 filter 后排序逐项一致。
    let recs = recordsByTsAsc.filter { matByUuid[$0["materialUuid"]?.s ?? ""] != nil }
    // 已删仓借出守卫预载（安卓 inboundWhs：物资|whTo 原始值，不含规格、不回落默认仓）
    var inbound = Set<String>()
    for r in recs where ["IN", "OPENING"].contains(r["type"]?.s ?? "") {
      let mat = r["materialUuid"]?.s ?? ""
      let w = r["whToUuid"]?.s ?? ""
      if !w.isEmpty { inbound.insert(mat + "|" + w) }
    }
    let clears = (collections["clearedCells"] ?? []).sorted { ($0["ts"]?.n ?? 0) < ($1["ts"]?.n ?? 0) }
    var ci = 0
    func applyClears(_ t: Double, _ includeEqual: Bool) {
      while ci < clears.count && ((clears[ci]["ts"]?.n ?? 0) < t
            || (includeEqual && (clears[ci]["ts"]?.n ?? 0) == t)) {
        let c = clears[ci]; ci += 1
        let mat = c["materialUuid"]?.s ?? "", wh = c["warehouseUuid"]?.s ?? ""
        let cspec = c["specUuid"]?.s ?? ""
        if var bySpec = cells[mat] {
          // 安卓 removeClearedCell：spec 非空只清该规格格，空才清全部规格
          if cspec.isEmpty {
            for k in Array(bySpec.keys) { bySpec[k]?[wh] = 0 }
          } else {
            bySpec[cspec]?[wh] = 0
          }
          cells[mat] = bySpec
        }
      }
    }
    var toolPrimary: [String:String] = [:]  // batchUuid -> 首个实际扣到量的仓库
    for r in recs {
      let t = r["ts"]?.n ?? 0
      applyClears(t, false)
      let mat = r["materialUuid"]?.s ?? ""
      let spec = resolveSpecKey(r, rows: specIdx[mat] ?? [])
      let qty = r["qty"]?.n ?? 0
      let defWhRaw = matByUuid[mat]?["defaultWarehouseUuid"]?.s ?? ""
      // 安卓 defWh 预载过滤已删仓：悬空默认仓按未设置处理
      let defWh = liveWh.contains(defWhRaw) ? defWhRaw : ""
      let fromRaw = r["whFromUuid"]?.s ?? "", toRaw = r["whToUuid"]?.s ?? ""
      let typ = r["type"]?.s ?? ""
      // 安卓已删仓库守卫：非工具行 whFrom/whTo 任一指向已删仓，整行跳过
      // （同刻清除标记随之延后到下一行前消费，与安卓 continue 同序）
      let isTool = typ == "TOOL_OUT" || typ == "TOOL_IN"
      if !isTool && ((!fromRaw.isEmpty && !liveWh.contains(fromRaw))
                      || (!toRaw.isEmpty && !liveWh.contains(toRaw))) {
        continue
      }
      switch typ {
      case "IN", "OPENING":
        if !toRaw.isEmpty { add(mat, spec, toRaw, qty) }
      case "OUT", "SCRAP":
        if !fromRaw.isEmpty { _ = deduct(mat, spec, fromRaw, qty) }
      case "TRANSFER":
        if !fromRaw.isEmpty {
          let moved = deduct(mat, spec, fromRaw, qty)
          if !toRaw.isEmpty { add(mat, spec, toRaw, moved) }
        }
      case "STOCKTAKE", "TAKE":
        if !fromRaw.isEmpty { set(mat, spec, fromRaw, qty) }
      case "TOOL_OUT":
        let deletedRecordWh = !fromRaw.isEmpty && !liveWh.contains(fromRaw)
        let skip = deletedRecordWh && inbound.contains(mat + "|" + fromRaw)
        // 安卓 start：记录仓现存才用，否则（未跳过时）回落有效默认仓，再无则全仓瀑布
        var startWh = (!fromRaw.isEmpty && liveWh.contains(fromRaw)) ? fromRaw : ""
        if startWh.isEmpty && !skip { startWh = defWh }
        var remain = qty
        var primary = ""
        if !skip {
          if !startWh.isEmpty {
            let moved0 = deduct(mat, spec, startWh, qty)
            remain -= moved0
            if moved0 > 1e-9 { primary = startWh }
          }
          if remain > 1e-9 {
            let others = (cells[mat]?[spec] ?? [:])
              .filter { $0.key != startWh && $0.value > 1e-9 }
              .map { $0.key }
              .sorted { whName($0) < whName($1) }
            for w in others {
              if remain <= 1e-9 { break }
              let moved = deduct(mat, spec, w, remain)
              remain -= moved
              if primary.isEmpty && moved > 1e-9 { primary = w }
            }
          }
          if remain > 1e-9 {
            // 超借记负：余量记到主仓；start/primary 都无时记首个现存仓（安卓 Bug D 同口径）
            var negWh = startWh.isEmpty ? primary : startWh
            if negWh.isEmpty { negWh = warehouses.first?["uuid"]?.s ?? "" }
            if !negWh.isEmpty { set(mat, spec, negWh, get(mat, spec, negWh) - remain) }
            remain = 0
          }
        }
        let batch = r["batchUuid"]?.s ?? ""
        if !batch.isEmpty && !primary.isEmpty && toolPrimary[batch] == nil { toolPrimary[batch] = primary }
      case "TOOL_IN":
        var landing = (!fromRaw.isEmpty && liveWh.contains(fromRaw)) ? fromRaw : ""
        if landing.isEmpty { landing = toolPrimary[r["batchUuid"]?.s ?? ""] ?? "" }
        if landing.isEmpty { landing = defWh }
        if !landing.isEmpty && liveWh.contains(landing) { add(mat, spec, landing, qty) }
      default:
        break
      }
      applyClears(t, true)
    }
    while ci < clears.count {
      let c = clears[ci]; ci += 1
      let mat = c["materialUuid"]?.s ?? "", wh = c["warehouseUuid"]?.s ?? ""
      let cspec = c["specUuid"]?.s ?? ""
      if var bySpec = cells[mat] {
        if cspec.isEmpty {
          for k in Array(bySpec.keys) { bySpec[k]?[wh] = 0 }
        } else {
          bySpec[cspec]?[wh] = 0
        }
        cells[mat] = bySpec
      }
    }
    cachedSpecCells = cells
    return cells
  }
  // 物资×仓库投影（物资页/盘点/首页总库存口径不变，等于各规格格之和，含工具超借负格）
  func stockCells() -> [String:[String:Double]] {
    if let c = cachedStockCells { return c }
    var out: [String:[String:Double]] = [:]
    for (mat, bySpec) in specCells() {
      var byWh: [String:Double] = [:]
      for (_, whs) in bySpec {
        for (wh, q) in whs { byWh[wh] = ((byWh[wh] ?? 0) + q) }
      }
      out[mat] = byWh.mapValues { ($0 * 1000).rounded() / 1000 }
    }
    cachedStockCells = out
    return out
  }
  // 首页今日出入库 + 近7日趋势（原首页/趋势图 16 次全表 filter 改单次遍历，窗口口径不变：
  // 今日 = ts>=今日零点（无上界）；趋势每格 = [当日零点, 当日零点+86400000)）。
  // 按数据版本（collections 变更失效）+ dayStarts 缓存，跨天 dayStarts 变化自动重算。
  func homeStats(dayStarts: [Double]) -> (todayIn: Double, todayOut: Double, trend: [(Double, Double)]) {
    if let c = cachedHomeStats, c.dayStarts == dayStarts {
      return (c.todayIn, c.todayOut, c.trend)
    }
    let today0 = dayStarts.last ?? 0
    var todayIn = 0.0, todayOut = 0.0
    var trend: [(Double, Double)] = dayStarts.map { _ in (0.0, 0.0) }
    for r in records {
      let t = r["type"]?.s ?? ""
      guard t == "IN" || t == "OUT" else { continue }
      let ts = r["ts"]?.n ?? 0
      let qty = r["qty"]?.n ?? 0
      if ts >= today0 {
        if t == "IN" { todayIn += qty } else { todayOut += qty }
      }
      for i in dayStarts.indices where ts >= dayStarts[i] && ts < dayStarts[i] + 86400000 {
        if t == "IN" { trend[i].0 += qty } else { trend[i].1 += qty }
      }
    }
    cachedHomeStats = (dayStarts, todayIn, todayOut, trend)
    return (todayIn, todayOut, trend)
  }
  func totalStock(_ matUuid: String, cells: [String:[String:Double]]) -> Double {
    (cells[matUuid] ?? [:]).values.reduce(0, +)
  }
  // 本行规格全仓库存（安卓 totalSpec）
  func specTotal(_ matUuid: String, _ specKey: String,
                 _ sc: [String:[String:[String:Double]]]) -> Double {
    ((sc[matUuid]?[specKey] ?? [:]).values.reduce(0, +) * 1000).rounded() / 1000
  }
  // 本行规格在某仓剩余（安卓 stockAtSpec）
  func specAt(_ matUuid: String, _ specKey: String, _ wh: String,
              _ sc: [String:[String:[String:Double]]]) -> Double {
    sc[matUuid]?[specKey]?[wh] ?? 0
  }
  // 本行规格剩余可借（安卓 availBorrowSpec：负数归零）
  func specAvailBorrow(_ matUuid: String, _ specKey: String,
                       _ sc: [String:[String:[String:Double]]]) -> Double {
    max(0, specTotal(matUuid, specKey, sc))
  }
  // 台账行货位（安卓 LedgerFragment：调拨优先本笔调入位置，其余规格行位置，再档案位置）
  func recordLocation(_ r: ZCRow) -> String {
    recordLocation(r, matByUuid: materialsByUuid())
  }
  // 带预建物资字典的版本（台账列表/导出逐行调用用）；口径与上完全一致。
  func recordLocation(_ r: ZCRow, matByUuid: [String:ZCRow]) -> String {
    let recLoc = (r["location"]?.s ?? "").trimmingCharacters(in: .whitespaces)
    if (r["type"]?.s ?? "") == "TRANSFER" && !recLoc.isEmpty { return recLoc }
    let matUuid = r["materialUuid"]?.s ?? ""
    if let sp = specRow(forKey: resolveSpecKey(r), matUuid: matUuid) {
      let loc = (sp["location"]?.s ?? "").trimmingCharacters(in: .whitespaces)
      if !loc.isEmpty { return loc }
    }
    if !recLoc.isEmpty { return recLoc }
    let m = matByUuid[matUuid]
    return (m?["location"]?.s ?? "").trimmingCharacters(in: .whitespaces)
  }
  // 分规格低库存（安卓 v11.76：规格 warnQty>0 且该规格库存<=预警值；无规格行回落档案预警）
  func lowStockSpecs(_ sc: [String:[String:[String:Double]]]) -> [ZCLowSpecItem] {
    // 缓存以传入 sc 为键校验：sc 与上次不同（或 collections 已变更使缓存失效）才重算。
    if let c = cachedLowStock, c.sc == sc { return c.items }
    var out: [ZCLowSpecItem] = []
    for m in materials {
      let uuid = m["uuid"]?.s ?? ""
      let rows = specRows(uuid)
      if rows.isEmpty {
        let warn = m["warnQty"]?.n ?? 0
        let stock = specTotal(uuid, specKeyOf(m["spec"]?.s ?? ""), sc)
          + ((sc[uuid] ?? [:]).filter { $0.key != specKeyOf(m["spec"]?.s ?? "") }
              .values.flatMap { $0.values }.reduce(0, +))
        if warn > 0 && stock <= warn { out.append(ZCLowSpecItem(mat: m, spec: nil, specKey: "", stock: stock, warn: warn)) }
      } else {
        for sp in rows {
          let warn = sp["warnQty"]?.n ?? sp["warn"]?.n ?? 0
          guard warn > 0 else { continue }
          let key = sp["uuid"]?.s ?? ""
          let stock = specTotal(uuid, key, sc)
          if stock <= warn { out.append(ZCLowSpecItem(mat: m, spec: sp, specKey: key, stock: stock, warn: warn)) }
        }
      }
    }
    let sorted = out.sorted { ($0.warn - $0.stock) > ($1.warn - $1.stock) }
    cachedLowStock = (sc, sorted)
    return sorted
  }
  func isMedMaterial(_ m: ZCRow?) -> Bool {
    guard let m else { return false }
    let c = m["category"]?.s ?? ""
    return c.contains("药品") || c.contains("医药") || (m["name"]?.s ?? "").hasSuffix("【药品】")
  }
  // 药品领用/归还/消耗标记行（安卓 isMedRecord）
  func isMedRecord(_ r: ZCRow) -> Bool {
    let t = r["type"]?.s ?? ""
    guard t == "IN" || t == "OUT" else { return false }
    let note = r["note"]?.s ?? ""
    return note.hasPrefix("【药品领用#") || note.hasPrefix("【药品归还#") || note.hasPrefix("【药品消耗#")
  }
  func isHiddenMedZero(_ r: ZCRow) -> Bool {
    guard (r["type"]?.s ?? "") == "IN" else { return false }
    let note = r["note"]?.s ?? ""
    if note.hasPrefix("【药品消耗#") { return true }
    return (r["qty"]?.n ?? 0) == 0 && note.hasPrefix("【药品归还#")
  }

  func hashPw(_ u: String, _ p: String) -> String {
    let d = SHA256.hash(data: Data("damingwms::\(u)::\(p)".utf8))
    return d.map { String(format: "%02x", $0) }.joined()
  }
  func deviceId() -> String {
    if let v = UserDefaults.standard.string(forKey: "deviceId") { return v }
    let v = "ios-" + UUID().uuidString.prefix(8).lowercased()
    UserDefaults.standard.set(v, forKey: "deviceId")
    return v
  }
  func request(_ url: String, method: String, body: ZCJSONValue?, tok: String?, timeout: Double = 30) async throws -> ZCJSONValue {
    guard let u = URL(string: url), let scheme = u.scheme?.lowercased(),
          scheme == "https" || (scheme == "http" && (u.host == "localhost" || u.host == "127.0.0.1")),
          u.host != nil else {
      throw NSError(domain: "ZC", code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "请求地址无效，未发出请求"])
    }
    var req = URLRequest(url: u)
    req.httpMethod = method
    req.setValue("application/json", forHTTPHeaderField: "content-type")
    if let tok, !tok.isEmpty { req.setValue(tok, forHTTPHeaderField: "x-token") }
    if let body { req.httpBody = try JSONEncoder().encode(body) }
    req.timeoutInterval = timeout
    let (d, resp) = try await URLSession.shared.data(for: req)
    if let j = try? JSONDecoder().decode(ZCJSONValue.self, from: d) { return j }
    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
    throw NSError(domain: "ZC", code: code, userInfo: [NSLocalizedDescriptionKey: "服务器返回 \(code)，响应不是数据"])
  }
  // 同步页云端计数（GET /status，只读不改数据）
  func cloudStatus() async -> String {
    if token.isEmpty { return "未登录" }
    do {
      let j = try await request(syncBase + "/status", method: "GET", body: nil, tok: token)
      if let c = j.o["counts"]?.o {
        let n = { (k: String) in Int(c[k]?.n ?? 0) }
        var t = "仓库 \(n("warehouses")) · 物资 \(n("materials")) · 台账 \(n("records")) · 调整 \(n("adjusts")) · 备忘 \(n("memos"))"
        let latest = j.o["latestUpdatedAt"]?.n ?? 0
        if latest > 0 { t += "\n云端最新：" + ZCfmtDate(latest) }
        return t
      }
      return "云端状态读取失败：" + (j.o["msg"]?.s ?? j.o["error"]?.s ?? "未知")
    } catch { return "云端状态读取失败：" + error.localizedDescription }
  }
  func localCounts() -> String {
    "仓库 \(warehouses.count) · 物资 \(materials.count) · 台账 \(records.count) · 调整 \((collections["adjusts"] ?? []).count) · 备忘 \((collections["memos"] ?? []).count)"
  }
  func login(_ u: String, _ p: String) async {
    guard loaded else { return }  // 本地数据未加载完不登录，避免新令牌与未读入的本地数据互相覆盖
    busy = true; defer { busy = false }
    let name = u.trimmingCharacters(in: .whitespaces)
    #if canImport(UIKit)
    let dn = UIDevice.current.model + " " + UIDevice.current.systemName + UIDevice.current.systemVersion
    #else
    let dn = "iOS"
    #endif
    let body: ZCJSONValue = .obj(["u": .str(name), "p": .str(hashPw(name, p)), "d": .str(deviceId()),
                                "dn": .str(dn), "dp": .str("iOS")])
    for base in authBases {
      do {
        let j = try await request(base + "/api/login", method: "POST", body: body, tok: nil)
        if j.o["ok"] == .bool(true) {
          token = j.o["data"]?.o["token"]?.s ?? ""
          let payload = tokenPayload(token)
          user = payload["u"]?.s ?? name
          role = payload["r"]?.s ?? ""
          msg = "登录成功"
          save()
          busy = false  // 先放 busy，否则 syncMerge 被自己的 busy 守卫挡掉、登录后不同步
          await syncMerge()
          return
        } else {
          msg = j.o["msg"]?.s ?? "登录失败"
          return
        }
      } catch { continue }
    }
    msg = "无法连接账号服务器"
  }
  // 打开即 admin 登录（2027-01-01 主人定）：本机配对凭据换会话 → 总部统一账号 → 配对码
  @Published var pairCode = ""
  func applyProfile(_ j: ZCJSONValue) {
    token = j.o["data"]?.o["token"]?.s ?? ""
    let payload = tokenPayload(token)
    user = payload["u"]?.s ?? "admin"
    role = payload["r"]?.s ?? ""
    if let sec = j.o["data"]?.o["deviceSecret"]?.s, !sec.isEmpty { HQKeychain.set("zc-device-secret", sec) }
    msg = "登录成功"
    save()
  }
  func autoLoginAdmin() async {
    guard loaded else { return }  // 未加载完时 token 为空占位，不能据此走配对/重新登录
    if !token.isEmpty {
      let exp = tokenPayload(token)["e"]?.n ?? 0
      if exp > Date().timeIntervalSince1970 * 1000 { return }
    }
    busy = true; defer { busy = false }
    let secret = HQKeychain.get("zc-device-secret")
    if !secret.isEmpty {
      for base in authBases {
        if let j = try? await request(base + "/api/device-session", method: "POST",
                                       body: .obj(["d": .str(deviceId()), "secret": .str(secret)]), tok: nil),
           j.o["ok"] == .bool(true) {
          applyProfile(j); busy = false; await syncMerge(); return
        }
      }
    }
    let hu = HQKeychain.get("hq-user"), hp = HQKeychain.get("hq-pass")
    if !hu.isEmpty && !hp.isEmpty {
      await login(hu, hp)
      if !token.isEmpty { return }
    }
    // 首次：生成配对码，等已登录 admin 的设备批准（数据管理→登录设备→批准配对）
    for base in authBases {
      if let j = try? await request(base + "/api/device-pair/start", method: "POST",
                                     body: .obj(["d": .str(deviceId()), "dn": .str(UIDevice.current.name), "dp": .str("iOS")]), tok: nil),
         j.o["ok"] == .bool(true), let code = j.o["data"]?.o["code"]?.s {
        pairCode = code
        msg = "首次打开需配对一次：请在已登录 admin 的设备上批准配对码"
        Task { await pollPair(code) }
        return
      }
    }
    msg = "无法连接账号服务器"
  }
  func pollPair(_ code: String) async {
    for _ in 0..<100 {
      try? await Task.sleep(nanoseconds: 6_000_000_000)
      if pairCode != code || !token.isEmpty { return }
      for base in authBases {
        if let j = try? await request(base + "/api/device-pair/poll", method: "POST",
                                       body: .obj(["code": .str(code), "d": .str(deviceId())]), tok: nil),
           j.o["ok"] == .bool(true), j.o["data"]?.o["token"]?.s != nil {
          pairCode = ""
          applyProfile(j); await syncMerge(); return
        }
      }
    }
  }
  func tokenPayload(_ t: String) -> [String:ZCJSONValue] {
    let part = t.split(separator: ".").first.map(String.init) ?? ""
    var s = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while s.count % 4 != 0 { s += "=" }
    guard let d = Data(base64Encoded: s),
          let j = try? JSONDecoder().decode(ZCJSONValue.self, from: d) else { return [:] }
    return j.o
  }
  func logout() {
    guard loaded else { return }
    user = ""; role = ""; token = ""; save()
  }

  func applyData(_ data: [String:ZCJSONValue]) {
    // 缺集合（键不存在或不是数组）保留现机数据不清零：导入/云端少给一个集合不该把本机那类数据抹掉；
    // 文件/云端明确给出空数组才清空该集合（确认弹窗已显示条数对比）。
    for k in colls {
      if case .arr(let rows)? = data[k] { collections[k] = rows.map { $0.o } }
    }
    invalidateDerivedCache()  // 显式兜底：云端/导入整体替换后派生缓存必失效
    baseline = [:]
    for k in colls where k != "clearedCells" {
      for row in collections[k] ?? [] {
        if let u = row["uuid"]?.s { baseline[u] = ZCJSONValue.obj(row).djb2() }
      }
    }
  }
  func saveLocalSnapshot() {
    // 值快照后后台编码+写盘+清理旧快照，主线程不做全量编码（P2）。
    var c: [String:ZCJSONValue] = [:]
    for k in colls { c[k] = .arr((collections[k] ?? []).map { .obj($0) }) }
    let j: ZCJSONValue = .obj(["app": .str("大明智仓管家"), "version": .str("11.97"),
                               "exportedAt": .num(Date().timeIntervalSince1970 * 1000),
                               "collections": .obj(c)])
    DispatchQueue.global(qos: .utility).async {
      let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("snapshots")
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let f = dir.appendingPathComponent("snap_\(Int(Date().timeIntervalSince1970 * 1000)).json")
      if let d = try? JSONEncoder().encode(j) {
        try? d.write(to: f, options: ZCProtectedFile.writeOptions)
      }
      let all = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.lastPathComponent.hasPrefix("snap_") }
        .sorted { $0.lastPathComponent > $1.lastPathComponent }
      for old in all.dropFirst(3) { try? FileManager.default.removeItem(at: old) }
    }
  }
  func pullDown() async {
    if !loaded { return }
    if busy { syncPending = true; msg = "正在同步中，已排队，同步后请再确认云端覆盖"; return }
    busy = true; defer { finishSync() }
    let versionAtStart = dataVersion
    do {
      let j = try await request(syncBase + "/pull", method: "GET", body: nil, tok: token)
      if dataVersion != versionAtStart {
        msg = "拉取期间本地有新修改，已取消云端覆盖（本地数据未动），请确认后再覆盖"
        return
      }
      if let data = j.o["data"]?.o {
        saveLocalSnapshot()
        applyData(data)
        genId = j.o["genId"]?.s ?? genId
        serverSeq = j.o["serverSeq"]?.n ?? serverSeq
        firstSyncDone = true
        lastSync = Date().timeIntervalSince1970 * 1000
        msg = "已用云端数据覆盖本地（覆盖前已存本地快照）"
        save()
      } else { msg = "读取云端失败：" + (j.o["msg"]?.s ?? j.o["error"]?.s ?? "") }
    } catch { msg = "同步失败：网络异常" }
  }
  func syncMerge() async {
    if !loaded { return }  // 未加载完集合为空占位，绝不能把空集合推上云合并
    if busy { syncPending = true; return }
    if token.isEmpty { msg = "请先登录"; return }
    if !firstSyncDone && materials.isEmpty && records.isEmpty { await pullDown(); return }
    busy = true; defer { finishSync() }
    let versionAtStart = dataVersion
    var c: [String:ZCJSONValue] = [:]
    for k in colls { c[k] = .arr((collections[k] ?? []).map { .obj($0) }) }
    let payload: ZCJSONValue = .obj([
      "account": .str(user), "deviceId": .str(deviceId()), "deviceLabel": .str("iOS原生版"),
      "baseSeq": .num(serverSeq), "genId": .str(genId),
      "clientTime": .num(Date().timeIntervalSince1970 * 1000),
      "collections": .obj(c),
      "deleted": .arr(tombstones.flatMap { coll, m in m.map { .obj(["collection": .str(coll), "uuid": .str($0.key), "deletedAt": .num($0.value)]) } }),
      "baseline": .obj(baseline.mapValues { .str($0) })])
    do {
      let j = try await request(syncBase + "/sync", method: "POST", body: payload, tok: token)
      if dataVersion != versionAtStart {
        // 同步期间本地又改了：不能用请求前的云端快照 applyData 覆盖新修改，
        // 保留本地并自动再同步一轮合并（defer finishSync 触发）。
        syncPending = true
        msg = "同步中本地有新修改，正在再次同步合并…"
        return
      }
      if let data = j.o["data"]?.o {
        applyData(data)
        genId = j.o["genId"]?.s ?? genId
        serverSeq = j.o["serverSeq"]?.n ?? serverSeq
        firstSyncDone = true
        lastSync = Date().timeIntervalSince1970 * 1000
        msg = "同步完成"
        save()
      } else if j.o["code"]?.s == "gen-changed" {
        msg = "云端已被其他设备覆盖，请在同步页选「云端覆盖本地」"
      } else { msg = "同步失败：" + (j.o["msg"]?.s ?? j.o["error"]?.s ?? "未知") }
    } catch { msg = "同步失败：网络异常" }
  }
  // 本地覆盖云端（安卓 SyncActivity /push-overwrite；覆盖前云端自动快照）
  func pushOverwrite() async {
    if !loaded { return }  // 未加载完禁止本地覆盖云端，防止空占位清云端
    if busy { syncPending = true; return }
    if token.isEmpty { msg = "请先登录"; return }
    busy = true; defer { finishSync() }
    let versionAtStart = dataVersion
    let snapshotCollections = collections
    var c: [String:ZCJSONValue] = [:]
    for k in colls { c[k] = .arr((collections[k] ?? []).map { .obj($0) }) }
    let payload: ZCJSONValue = .obj([
      "format": .str("wms-sync/1"),
      "account": .str(user), "deviceId": .str(deviceId()), "deviceLabel": .str("iOS原生版"),
      "baseSeq": .num(serverSeq),
      "clientTime": .num(Date().timeIntervalSince1970 * 1000),
      "collections": .obj(c),
      "deleted": .arr(tombstones.flatMap { coll, m in m.map { .obj(["collection": .str(coll), "uuid": .str($0.key), "deletedAt": .num($0.value)]) } })])
    do {
      let j = try await request(syncBase + "/push-overwrite", method: "POST", body: payload, tok: token)
      if j.o["data"] != nil || j.o["ok"] == .bool(true) || j.o["genId"] != nil {
        genId = j.o["genId"]?.s ?? genId
        serverSeq = j.o["serverSeq"]?.n ?? serverSeq
        firstSyncDone = true
        lastSync = Date().timeIntervalSince1970 * 1000
        baseline = [:]
        for k in colls where k != "clearedCells" {
          for row in snapshotCollections[k] ?? [] {
            if let u = row["uuid"]?.s { baseline[u] = ZCJSONValue.obj(row).djb2() }
          }
        }
        if dataVersion != versionAtStart { syncPending = true }
        msg = "已用本地数据覆盖云端"
        save()
      } else { msg = "覆盖失败：" + (j.o["msg"]?.s ?? j.o["error"]?.s ?? "未知") }
    } catch { msg = "覆盖失败：网络异常（云端未变更）" }
  }
  // 记录行组装（单条/批量共用，字段口径与历史完全一致；operatorName 空=当前账号，
  // ts=0 用提交时刻、非 0 为用户所选操作时间，updatedAt 恒为真实写入时刻供同步判新旧）。
  func makeRecordRow(_ d: ZCRecordDraft) -> ZCRow {
    let now = Date().timeIntervalSince1970 * 1000
    let specText = d.spec?["spec"]?.s ?? d.spec?["name"]?.s ?? d.mat["spec"]?.s ?? ""
    let unitText = (d.spec?["unit"]?.s ?? "").isEmpty
      ? (d.mat["unit"]?.s ?? "") : (d.spec?["unit"]?.s ?? "")
    let locText = d.location.isEmpty
      ? (d.spec?["location"]?.s ?? d.mat["location"]?.s ?? "") : d.location
    let op = d.operatorName.trimmingCharacters(in: .whitespaces)
    var r: ZCRow = [
      "uuid": .str(UUID().uuidString.lowercased()),
      "materialUuid": .str(d.mat["uuid"]?.s ?? ""),
      "materialName": .str(d.mat["name"]?.s ?? ""),
      "materialSpec": .str(specText),
      "materialUnit": .str(unitText),
      "specUuid": .str(d.spec?["uuid"]?.s ?? ""),
      "location": .str(locText),
      "type": .str(d.type), "qty": .num(d.qty),
      "recipient": .str(d.recipient), "recipientUnit": .str(d.recipientUnit),
      "operator": .str(op.isEmpty ? user : op),
      "reason": .str(d.reason), "note": .str(d.note),
      "ts": .num(d.ts > 0 ? d.ts : now),
      "batchUuid": .str(d.batch.isEmpty ? UUID().uuidString.lowercased() : d.batch),
      "updatedAt": .num(now),
      "whFromUuid": .str(d.type == "IN" ? "" : d.whUuid),
      "whToUuid": .str(d.type == "IN" ? d.whUuid : "")]
    if d.type == "TRANSFER" { r["whFromUuid"] = .str(d.whUuid); r["whToUuid"] = .str(d.whToUuid) }
    if d.type == "TOOL_IN" || d.type == "STOCKTAKE" || d.type == "SCRAP" || d.type == "TOOL_OUT" {
      r["whFromUuid"] = .str(d.whUuid); r["whToUuid"] = .str("")
    }
    for (k, v) in d.extra { r[k] = v }
    return r
  }
  func addRecord(type: String, mat: ZCRow, whUuid: String, qty: Double, recipient: String, reason: String, note: String, whToUuid: String = "", batch: String = "", recipientUnit: String = "", spec: ZCRow? = nil, location: String = "", operatorName: String = "", ts: Double = 0, extra: [String:ZCJSONValue] = [:]) {
    addRecords([ZCRecordDraft(type: type, mat: mat, spec: spec, whUuid: whUuid,
                              whToUuid: whToUuid, qty: qty, recipient: recipient,
                              recipientUnit: recipientUnit, operatorName: operatorName,
                              reason: reason, note: note, location: location,
                              batch: batch, ts: ts, extra: extra)])
  }
  // 批量提交：整单一次追加、一次落盘、一次云同步（现有同步口径不变，无批量接口故本地合并）。
  // 调用方须先整单校验（库存按累计扣减），本函数不做业务校验。
  @discardableResult
  func addRecords(_ drafts: [ZCRecordDraft]) -> Int {
    guard !drafts.isEmpty else { return 0 }
    var recs = records
    for d in drafts { recs.append(makeRecordRow(d)) }
    collections["records"] = recs
    save()
    Task { await syncMerge() }
    return drafts.count
  }
  // 物资照片字段（安卓档案照片；iOS 存压缩 JPEG 的 data URI，或已有 http 链接，三字段兼容读）
  func materialPhoto(_ m: ZCRow) -> String {
    for k in ["photo", "image", "imageUrl"] {
      let v = m[k]?.s ?? ""
      if !v.isEmpty { return v }
    }
    return ""
  }

  func createMaterial(name: String, spec: String, unit: String, whUuid: String) -> ZCRow {
    let now = Date().timeIntervalSince1970 * 1000
    let m: ZCRow = ["uuid": .str(UUID().uuidString.lowercased()), "name": .str(name), "spec": .str(spec),
      "unit": .str(unit), "category": .str(""), "code": .str(""), "nameEn": .str(""),
      "defaultWarehouseUuid": .str(whUuid), "location": .str(""), "warnQty": .num(0),
      "createdAt": .num(now), "updatedAt": .num(now)]
    var ms = materials; ms.append(m); collections["materials"] = ms; save()
    return m
  }
  // 物资档案新增/编辑（对齐安卓：同名+同规格查重，禁止重复新增）。返回 nil=成功，否则为提示文案。
  func saveMaterial(uuid: String?, code: String, name: String, spec: String, unit: String,
                    category: String, nameEn: String, whUuid: String, location: String,
                    warnQty: Double) -> String? {
    let n = name.trimmingCharacters(in: .whitespaces)
    let sp = spec.trimmingCharacters(in: .whitespaces)
    guard !n.isEmpty else { return "物资名称不能为空" }
    if materials.contains(where: {
      ($0["uuid"]?.s ?? "") != (uuid ?? "")
        && ($0["name"]?.s ?? "").trimmingCharacters(in: .whitespaces) == n
        && ($0["spec"]?.s ?? "").trimmingCharacters(in: .whitespaces) == sp
    }) {
      return uuid == nil
        ? "重复规格物资，禁止重复新增：\(n)（规格 \(sp.isEmpty ? "未填" : sp)）"
        : "已有同名同规格物资：\(n)（规格 \(sp.isEmpty ? "未填" : sp)），不能改成重复档案"
    }
    let now = Date().timeIntervalSince1970 * 1000
    var ms = materials
    if let uuid, let i = ms.firstIndex(where: { $0["uuid"]?.s == uuid }) {
      ms[i]["code"] = .str(code.trimmingCharacters(in: .whitespaces))
      ms[i]["name"] = .str(n)
      ms[i]["spec"] = .str(sp)
      ms[i]["unit"] = .str(unit.trimmingCharacters(in: .whitespaces))
      ms[i]["category"] = .str(category.trimmingCharacters(in: .whitespaces))
      ms[i]["nameEn"] = .str(nameEn.trimmingCharacters(in: .whitespaces))
      ms[i]["defaultWarehouseUuid"] = .str(whUuid)
      ms[i]["location"] = .str(location.trimmingCharacters(in: .whitespaces))
      ms[i]["warnQty"] = .num(warnQty)
      ms[i]["updatedAt"] = .num(now)
    } else {
      ms.append(["uuid": .str(UUID().uuidString.lowercased()),
                 "code": .str(code.trimmingCharacters(in: .whitespaces)),
                 "name": .str(n), "spec": .str(sp),
                 "unit": .str(unit.trimmingCharacters(in: .whitespaces)),
                 "category": .str(category.trimmingCharacters(in: .whitespaces)),
                 "nameEn": .str(nameEn.trimmingCharacters(in: .whitespaces)),
                 "defaultWarehouseUuid": .str(whUuid),
                 "location": .str(location.trimmingCharacters(in: .whitespaces)),
                 "warnQty": .num(warnQty),
                 "createdAt": .num(now), "updatedAt": .num(now)])
    }
    collections["materials"] = ms
    save()
    Task { await syncMerge() }
    return nil
  }
  // ---------- 本机回收站（整行备份，不进同步） ----------
  var recycleFileURL: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("zhicang-recycle.json")
  }
  func loadRecycleEntries() -> [ZCRecycleEntry] {
    guard let d = try? Data(contentsOf: recycleFileURL),
          let j = try? JSONDecoder().decode(ZCJSONValue.self, from: d) else { return [] }
    return j.a.compactMap { e in
      let o = e.o
      guard let coll = o["collection"]?.s, !coll.isEmpty,
            let uuid = o["uuid"]?.s, !uuid.isEmpty else { return nil }
      return ZCRecycleEntry(collection: coll, uuid: uuid,
                            deletedAt: o["deletedAt"]?.n ?? 0, row: o["row"]?.o ?? [:])
    }
  }
  func refreshRecycle() { recycleEntries = loadRecycleEntries() }
  private func writeRecycleEntries(_ entries: [ZCRecycleEntry]) {
    let j: ZCJSONValue = .arr(entries.map {
      .obj(["collection": .str($0.collection), "uuid": .str($0.uuid),
            "deletedAt": .num($0.deletedAt), "row": .obj($0.row)])
    })
    if let d = try? JSONEncoder().encode(j) {
      // 原子写 + 文件保护（与 zhicang.json 同口径）；只写本机文件，不进同步
      ZCProtectedFile.writeNow(d, to: recycleFileURL)
    }
    recycleEntries = entries
  }
  // 删除时整行入本机回收站：同集合+uuid 只留最新一份。须在行从 collections 移除前调用。
  func stashRecycle(collection: String, row: ZCRow, deletedAt: Double) {
    let uuid = row["uuid"]?.s ?? ""
    guard !uuid.isEmpty, colls.contains(collection) else { return }
    var entries = loadRecycleEntries()
    entries.removeAll { $0.collection == collection && $0.uuid == uuid }
    entries.append(ZCRecycleEntry(collection: collection, uuid: uuid,
                                  deletedAt: deletedAt, row: row))
    writeRecycleEntries(entries)
  }
  // 恢复：去墓碑、整行回插、updatedAt 更新为现在，随后保存并同步。
  // 返回 nil=成功，否则为提示文案（无整行备份的旧墓碑不在此列，界面标注不可恢复）。
  func restoreRecycle(collection: String, uuid: String) -> String? {
    var entries = loadRecycleEntries()
    guard let i = entries.firstIndex(where: { $0.collection == collection && $0.uuid == uuid })
    else { return "本机回收站里没有这条的整行备份，无法恢复" }
    if (collections[collection] ?? []).contains(where: { $0["uuid"]?.s == uuid }) {
      return "这条数据已存在，无需恢复"
    }
    let now = Date().timeIntervalSince1970 * 1000
    var row = entries[i].row
    row["uuid"] = .str(uuid)
    row["updatedAt"] = .num(now)
    if row["updated"] != nil { row["updated"] = .num(now) }
    var rows = collections[collection] ?? []
    rows.append(row)
    collections[collection] = rows
    var m = tombstones[collection] ?? [:]
    m.removeValue(forKey: uuid)
    tombstones[collection] = m
    entries.remove(at: i)
    writeRecycleEntries(entries)
    save()
    Task { await syncMerge() }
    return nil
  }
  // ---------- 登录令牌到期（续签提醒） ----------
  var tokenExpiryMs: Double { token.isEmpty ? 0 : (tokenPayload(token)["e"]?.n ?? 0) }
  // 剩余天数（向上取整；nil=未登录或令牌未带到期时间，负数=已过期天数）
  var tokenDaysLeft: Int? {
    let exp = tokenExpiryMs
    guard exp > 0 else { return nil }
    return Int(((exp - Date().timeIntervalSince1970 * 1000) / 86400000).rounded(.up))
  }
  // 到期前 7 天（含已到期）才提醒；其余返回 nil 不打扰
  var tokenExpiryNotice: String? {
    guard let d = tokenDaysLeft, d <= 7 else { return nil }
    if d < 0 { return "⏰ 登录令牌已到期，请重新登录续签（同步可能已停）" }
    if d == 0 { return "⏰ 登录令牌今天到期，请尽快重新登录续签" }
    return "⏰ 登录令牌还剩 \(d) 天到期，请提前重新登录续签"
  }
  var tokenStatusText: String {
    if token.isEmpty { return "未登录" }
    guard let d = tokenDaysLeft else { return "已登录（令牌未带到期时间，无法显示剩余天数）" }
    let when = ZCfmtDate(tokenExpiryMs)
    if d < 0 { return "已到期（\(when)），请重新登录续签" }
    return "还剩 \(d) 天（到期 \(when)）" + (d <= 7 ? "，请提前重新登录续签" : "")
  }

  // 删除物资：整行先入本机回收站，再走墓碑 tombstones["materials"] 并同步（台账记录保留，不连带删除）
  func deleteMaterial(uuid: String) {
    guard !uuid.isEmpty else { return }
    let now = Date().timeIntervalSince1970 * 1000
    if let row = materials.first(where: { $0["uuid"]?.s == uuid }) {
      stashRecycle(collection: "materials", row: row, deletedAt: now)
    }
    var m = tombstones["materials"] ?? [:]; m[uuid] = now; tombstones["materials"] = m
    collections["materials"] = materials.filter { $0["uuid"]?.s != uuid }
    save()
    Task { await syncMerge() }
  }
  // 领用人历史补全：从台账 recipient 去重，按出现次数倒序
  var recipientHistory: [String] {
    if let c = cachedRecipientHistory { return c }
    var counts: [String:Int] = [:]
    for r in records {
      let v = (r["recipient"]?.s ?? "").trimmingCharacters(in: .whitespaces)
      if !v.isEmpty { counts[v, default: 0] += 1 }
    }
    let v = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { $0.key }
    cachedRecipientHistory = v
    return v
  }
  // 经手人历史（表单可选经手人：当前账号打头 + 台账 operator 按次数倒序，缓存随数据失效）
  var operatorHistory: [String] {
    if let c = cachedOperatorHistory { return c }
    var counts: [String:Int] = [:]
    for r in records {
      let v = (r["operator"]?.s ?? "").trimmingCharacters(in: .whitespaces)
      if !v.isEmpty { counts[v, default: 0] += 1 }
    }
    var v = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { $0.key }
    if !user.isEmpty {
      v.removeAll { $0 == user }
      v.insert(user, at: 0)
    }
    cachedOperatorHistory = v
    return v
  }
  // 领用单位历史（同上口径，取 recipientUnit）
  var recipientUnitHistory: [String] {
    if let c = cachedUnitHistory { return c }
    var counts: [String:Int] = [:]
    for r in records {
      let v = (r["recipientUnit"]?.s ?? "").trimmingCharacters(in: .whitespaces)
      if !v.isEmpty { counts[v, default: 0] += 1 }
    }
    let v = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { $0.key }
    cachedUnitHistory = v
    return v
  }
  func cloudGet(_ path: String) async -> ZCJSONValue? {
    for base in authBases {
      if let j = try? await request(base + path, method: "GET", body: nil, tok: token), j.o["ok"] == .bool(true) { return j }
    }
    return nil
  }
  func cloudPost(_ path: String, _ body: ZCJSONValue) async -> Bool {
    for base in authBases {
      if let j = try? await request(base + path, method: "POST", body: body, tok: token) { return j.o["ok"] == .bool(true) }
    }
    return false
  }

  var memos: [ZCRow] {
    if let c = cachedMemos { return c }
    let v = (collections["memos"] ?? []).sorted { ($0["updatedAt"]?.n ?? $0["updated"]?.n ?? 0) > ($1["updatedAt"]?.n ?? $1["updated"]?.n ?? 0) }
    cachedMemos = v
    return v
  }
  func saveMemo(uuid: String?, content: String) {
    let now = Date().timeIntervalSince1970 * 1000
    var ms = collections["memos"] ?? []
    if let uuid, let i = ms.firstIndex(where: { $0["uuid"]?.s == uuid }) {
      ms[i]["content"] = .str(content); ms[i]["updatedAt"] = .num(now); ms[i]["updated"] = .num(now)
    } else {
      ms.append(["uuid": .str(UUID().uuidString.lowercased()), "content": .str(content),
                 "updatedAt": .num(now), "updated": .num(now)])
    }
    collections["memos"] = ms; save()
    Task { await syncMerge() }
  }
  func deleteMemo(uuid: String) {
    let now = Date().timeIntervalSince1970 * 1000
    if let row = (collections["memos"] ?? []).first(where: { $0["uuid"]?.s == uuid }) {
      stashRecycle(collection: "memos", row: row, deletedAt: now)
    }
    var m = tombstones["memos"] ?? [:]; m[uuid] = now; tombstones["memos"] = m
    collections["memos"] = (collections["memos"] ?? []).filter { $0["uuid"]?.s != uuid }
    save()
    Task { await syncMerge() }
  }
  func cloudPostJSON(_ path: String, _ body: ZCJSONValue) async -> ZCJSONValue? {
    for base in authBases {
      if let j = try? await request(base + path, method: "POST", body: body, tok: token) { return j }
    }
    return nil
  }
  func cloudPost2(_ path: String, _ body: ZCJSONValue) async -> (Bool, String) {
    for base in authBases {
      if let j = try? await request(base + path, method: "POST", body: body, tok: token) {
        return (j.o["ok"] == .bool(true), j.o["msg"]?.s ?? "")
      }
    }
    return (false, "无法连接账号服务器")
  }
}
