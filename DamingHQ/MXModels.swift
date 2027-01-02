import Foundation

// 大明密匣内嵌模块（对齐安卓 v2.0.15 口径）数据模型。
// 语义照 MxModel.java：record/settings/memo 形状、未知字段透传（extra）、
// quarantined 行原样带回、二级分类路径、体检/查重/关联、CSV/JSON 明文导入、加密备份格式。

/// 任意 JSON 值（未知字段透传用，数字保持 Double/Int 语义）
enum MXJSON: Codable, Equatable {
  case null, bool(Bool), number(Double), string(String), array([MXJSON]), object([String: MXJSON])
  init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() { self = .null }
    else if let v = try? c.decode(Bool.self) { self = .bool(v) }
    else if let v = try? c.decode(Double.self) { self = .number(v) }
    else if let v = try? c.decode(String.self) { self = .string(v) }
    else if let v = try? c.decode([MXJSON].self) { self = .array(v) }
    else if let v = try? c.decode([String: MXJSON].self) { self = .object(v) }
    else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "bad json") }
  }
  func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .null: try c.encodeNil()
    case .bool(let v): try c.encode(v)
    case .number(let v):
      if v == v.rounded() && abs(v) < 9.007199254740992e15 { try c.encode(Int64(v)) } else { try c.encode(v) }
    case .string(let v): try c.encode(v)
    case .array(let v): try c.encode(v)
    case .object(let v): try c.encode(v)
    }
  }
  var stringValue: String { if case .string(let s) = self { return s }; return "" }
  var boolValue: Bool { if case .bool(let b) = self { return b }; return false }
  var longValue: Int64? { if case .number(let n) = self { return Int64(n) }; return nil }
  static func from(any: Any) -> MXJSON {
    switch any {
    case is NSNull: return .null
    case let b as Bool: return .bool(b)
    case let n as NSNumber: return .number(n.doubleValue)
    case let s as String: return .string(s)
    case let a as [Any]: return .array(a.map { from(any: $0) })
    case let o as [String: Any]: return .object(o.mapValues { from(any: $0) })
    default: return .null
    }
  }
  var anyValue: Any {
    switch self {
    case .null: return NSNull()
    case .bool(let v): return v
    case .number(let v): return v == v.rounded() && abs(v) < 9e15 ? NSNumber(value: Int64(v)) : NSNumber(value: v)
    case .string(let v): return v
    case .array(let v): return v.map { $0.anyValue }
    case .object(let v): return v.mapValues { $0.anyValue }
    }
  }
}

struct MXCustomField: Codable, Equatable { var label: String; var value: String }

struct MXRecord: Equatable {
  var platform = ""; var username = ""; var password = ""
  var password2 = ""; var password3 = ""; var payPassword = ""
  var realName = ""; var idNumber = ""; var phone = ""; var email = ""
  var recoveryEmail = ""; var totpSecret = ""
  var totpDigits: Int64?; var totpPeriod: Int64?; var totpAlgorithm: String?
  var url = ""; var category = ""; var notes = ""
  var secQ1 = ""; var secA1 = ""; var secQ2 = ""; var secA2 = ""
  var secQ3 = ""; var secA3 = ""; var bankCard = ""; var mnemonic = ""
  var privateKey = ""; var apiKey = ""
  var pinned = false; var favorite = false
  var lastOpenedAt: Int64?; var deletedAt: Int64?
  var custom: [MXCustomField] = []
  var extra: [String: MXJSON] = [:]

  static let knownKeys: Set<String> = ["platform","username","password","password2","password3","payPassword",
    "realName","idNumber","phone","email","recoveryEmail","totpSecret","totpDigits","totpPeriod",
    "totpAlgorithm","url","category","notes","secQ1","secA1","secQ2","secA2","secQ3","secA3",
    "bankCard","mnemonic","privateKey","apiKey","pinned","favorite","lastOpenedAt","deletedAt","custom"]

  // 16 专用字段（UI 顺序与安卓一致）；secret 组默认掩码
  static let dedicated: [(key: String, name: String, secret: Bool)] = [
    ("password2","二级密码",true),("password3","三级密码",true),("payPassword","支付密码",true),
    ("realName","实名姓名",false),("idNumber","身份证号码",true),("recoveryEmail","备用邮箱",false),
    ("secQ1","密保问题1",false),("secA1","密保答案1",true),("secQ2","密保问题2",false),
    ("secA2","密保答案2",true),("secQ3","密保问题3",false),("secA3","密保答案3",true),
    ("bankCard","银行卡号",true),("mnemonic","助记词",true),("privateKey","私钥",true),("apiKey","API密钥",true),
  ]
  func dedicatedValue(_ key: String) -> String {
    switch key {
    case "password2": return password2; case "password3": return password3
    case "payPassword": return payPassword; case "realName": return realName
    case "idNumber": return idNumber; case "recoveryEmail": return recoveryEmail
    case "secQ1": return secQ1; case "secA1": return secA1; case "secQ2": return secQ2
    case "secA2": return secA2; case "secQ3": return secQ3; case "secA3": return secA3
    case "bankCard": return bankCard; case "mnemonic": return mnemonic
    case "privateKey": return privateKey; case "apiKey": return apiKey
    default: return ""
    }
  }
  mutating func setDedicated(_ key: String, _ v: String) {
    switch key {
    case "password2": password2 = v; case "password3": password3 = v
    case "payPassword": payPassword = v; case "realName": realName = v
    case "idNumber": idNumber = v; case "recoveryEmail": recoveryEmail = v
    case "secQ1": secQ1 = v; case "secA1": secA1 = v; case "secQ2": secQ2 = v
    case "secA2": secA2 = v; case "secQ3": secQ3 = v; case "secA3": secA3 = v
    case "bankCard": bankCard = v; case "mnemonic": mnemonic = v
    case "privateKey": privateKey = v; case "apiKey": apiKey = v
    default: break
    }
  }

  func toJSON() -> [String: MXJSON] {
    var m: [String: MXJSON] = [
      "platform": .string(platform), "username": .string(username), "password": .string(password),
      "password2": .string(password2), "password3": .string(password3), "payPassword": .string(payPassword),
      "realName": .string(realName), "idNumber": .string(idNumber), "phone": .string(phone),
      "email": .string(email), "recoveryEmail": .string(recoveryEmail), "totpSecret": .string(totpSecret),
      "url": .string(url), "category": .string(category), "notes": .string(notes),
      "secQ1": .string(secQ1), "secA1": .string(secA1), "secQ2": .string(secQ2), "secA2": .string(secA2),
      "secQ3": .string(secQ3), "secA3": .string(secA3), "bankCard": .string(bankCard),
      "mnemonic": .string(mnemonic), "privateKey": .string(privateKey), "apiKey": .string(apiKey),
      "pinned": .bool(pinned), "favorite": .bool(favorite),
      "lastOpenedAt": lastOpenedAt.map { .number(Double($0)) } ?? .null,
      "deletedAt": deletedAt.map { .number(Double($0)) } ?? .null,
      "custom": .array(custom.map { .object(["label": .string($0.label), "value": .string($0.value)]) }),
    ]
    if let v = totpDigits { m["totpDigits"] = .number(Double(v)) }
    if let v = totpPeriod { m["totpPeriod"] = .number(Double(v)) }
    if let v = totpAlgorithm { m["totpAlgorithm"] = .string(v) }
    for (k, v) in extra where m[k] == nil { m[k] = v }
    return m
  }
  static func fromJSON(_ m: [String: MXJSON]) -> MXRecord {
    var r = MXRecord()
    func s(_ k: String) -> String { m[k]?.stringValue ?? "" }
    r.platform = s("platform"); r.username = s("username"); r.password = s("password")
    r.password2 = s("password2"); r.password3 = s("password3"); r.payPassword = s("payPassword")
    r.realName = s("realName"); r.idNumber = s("idNumber"); r.phone = s("phone")
    r.email = s("email"); r.recoveryEmail = s("recoveryEmail"); r.totpSecret = s("totpSecret")
    r.totpDigits = m["totpDigits"]?.longValue; r.totpPeriod = m["totpPeriod"]?.longValue
    if let a = m["totpAlgorithm"]?.stringValue, ["SHA-1","SHA-256","SHA-512"].contains(a) { r.totpAlgorithm = a }
    r.url = s("url"); r.category = s("category"); r.notes = s("notes")
    r.secQ1 = s("secQ1"); r.secA1 = s("secA1"); r.secQ2 = s("secQ2"); r.secA2 = s("secA2")
    r.secQ3 = s("secQ3"); r.secA3 = s("secA3"); r.bankCard = s("bankCard")
    r.mnemonic = s("mnemonic"); r.privateKey = s("privateKey"); r.apiKey = s("apiKey")
    r.pinned = m["pinned"]?.boolValue ?? false; r.favorite = m["favorite"]?.boolValue ?? false
    r.lastOpenedAt = m["lastOpenedAt"]?.longValue; r.deletedAt = m["deletedAt"]?.longValue
    if case .array(let arr) = m["custom"] ?? .null {
      for el in arr { if case .object(let fm) = el,
        case .string(let l) = fm["label"] ?? .null, case .string(let v) = fm["value"] ?? .null {
        r.custom.append(MXCustomField(label: l, value: v)) } }
    }
    for (k, v) in m where !knownKeys.contains(k) { r.extra[k] = v }
    return r
  }
}

struct MXSettings: Equatable {
  var login2faEnabled = false; var login2faSecret = ""
  var passwordlessEnabled = false; var recoveryHashes: [String] = []
  var unlockGraceMinutes = 30; var graceExplicit = false
  var extraCategories: [String] = []; var extraMemoFolders: [String] = []
  var dedicatedFieldsMigrated = false
  var accountOrder: [String] = []; var memoOrder: [String] = []
  var extra: [String: MXJSON] = [:]
  static let knownKeys: Set<String> = ["login2faEnabled","login2faSecret","passwordlessEnabled",
    "recoveryHashes","unlockGraceMinutes","graceExplicit","extraCategories","extraMemoFolders",
    "dedicatedFieldsMigrated","accountOrder","memoOrder"]
  func toJSON() -> [String: MXJSON] {
    var m: [String: MXJSON] = [
      "login2faEnabled": .bool(login2faEnabled), "login2faSecret": .string(login2faSecret),
      "passwordlessEnabled": .bool(passwordlessEnabled),
      "recoveryHashes": .array(recoveryHashes.map { .string($0) }),
      "unlockGraceMinutes": .number(Double(unlockGraceMinutes)), "graceExplicit": .bool(graceExplicit),
      "extraCategories": .array(extraCategories.map { .string($0) }),
      "extraMemoFolders": .array(extraMemoFolders.map { .string($0) }),
      "dedicatedFieldsMigrated": .bool(dedicatedFieldsMigrated),
      "accountOrder": .array(accountOrder.map { .string($0) }),
      "memoOrder": .array(memoOrder.map { .string($0) }),
    ]
    for (k, v) in extra where m[k] == nil { m[k] = v }
    return m
  }
  static func fromJSON(_ m: [String: MXJSON]) -> MXSettings {
    var s = MXSettings()
    func list(_ k: String) -> [String] {
      if case .array(let a) = m[k] ?? .null { return a.compactMap { if case .string(let v) = $0 { return v }; return nil } }
      return []
    }
    s.login2faEnabled = m["login2faEnabled"]?.boolValue ?? false
    s.login2faSecret = m["login2faSecret"]?.stringValue ?? ""
    s.passwordlessEnabled = m["passwordlessEnabled"]?.boolValue ?? false
    s.recoveryHashes = list("recoveryHashes")
    if let g = m["unlockGraceMinutes"]?.longValue { s.unlockGraceMinutes = Int(g) }
    s.graceExplicit = m["graceExplicit"]?.boolValue ?? false
    s.extraCategories = list("extraCategories"); s.extraMemoFolders = list("extraMemoFolders")
    s.dedicatedFieldsMigrated = m["dedicatedFieldsMigrated"]?.boolValue ?? false
    s.accountOrder = list("accountOrder"); s.memoOrder = list("memoOrder")
    for (k, v) in m where !knownKeys.contains(k) { s.extra[k] = v }
    return s
  }
  // 宽限白名单 {0,5,10,30,60}；默认 30 分钟（对齐安卓设置页）。
  // 已显式选过的值（graceExplicit）原样保留，不被默认值覆盖；
  // 非法值与未标记的 0 回到默认 30。
  func sanitized() -> MXSettings {
    var out = self
    let valid = [0,5,10,30,60].contains(out.unlockGraceMinutes)
    var minutes = valid ? out.unlockGraceMinutes : 30
    if !out.graceExplicit && minutes == 0 { minutes = 30 }
    out.unlockGraceMinutes = minutes; out.graceExplicit = true
    out.extraCategories = out.extraCategories.filter { !$0.isEmpty }
    out.extraMemoFolders = out.extraMemoFolders.filter { !$0.isEmpty }
    out.accountOrder = out.accountOrder.filter { !$0.isEmpty }
    out.memoOrder = out.memoOrder.filter { !$0.isEmpty }
    return out
  }
}

struct MXCheckItem: Equatable, Identifiable { var id: String; var text: String; var done: Bool }
struct MXMemo: Equatable, Identifiable {
  var id = ""; var title = ""; var content = ""; var folder = ""
  var tags: [String] = []; var pinned = false; var favorite = false
  var checklist: [MXCheckItem] = []; var reminderAt: Int64?; var deletedAt: Int64?
  var createdAt: Int64 = 0; var updatedAt: Int64 = 0
  var extra: [String: MXJSON] = [:]
  static let knownKeys: Set<String> = ["id","title","content","folder","tags","pinned","favorite",
    "checklist","reminderAt","deletedAt","createdAt","updatedAt"]
  func toJSON() -> [String: MXJSON] {
    var m: [String: MXJSON] = [
      "id": .string(id), "title": .string(title), "content": .string(content), "folder": .string(folder),
      "tags": .array(tags.map { .string($0) }), "pinned": .bool(pinned), "favorite": .bool(favorite),
      "checklist": .array(checklist.map { .object(["id": .string($0.id), "text": .string($0.text), "done": .bool($0.done)]) }),
      "reminderAt": reminderAt.map { .number(Double($0)) } ?? .null,
      "deletedAt": deletedAt.map { .number(Double($0)) } ?? .null,
      "createdAt": .number(Double(createdAt)), "updatedAt": .number(Double(updatedAt)),
    ]
    for (k, v) in extra where m[k] == nil { m[k] = v }
    return m
  }
  static func fromJSON(_ m: [String: MXJSON]) -> MXMemo? {
    guard case .string(let id) = m["id"] ?? .null, !id.isEmpty else { return nil }
    var memo = MXMemo(); memo.id = id
    memo.title = m["title"]?.stringValue ?? ""; memo.content = m["content"]?.stringValue ?? ""
    memo.folder = m["folder"]?.stringValue ?? ""
    if case .array(let a) = m["tags"] ?? .null {
      memo.tags = a.compactMap { if case .string(let v) = $0 { return v }; return nil }
    }
    memo.pinned = m["pinned"]?.boolValue ?? false; memo.favorite = m["favorite"]?.boolValue ?? false
    if case .array(let a) = m["checklist"] ?? .null {
      for el in a { if case .object(let cm) = el,
        case .string(let cid) = cm["id"] ?? .null, case .string(let t) = cm["text"] ?? .null {
        memo.checklist.append(MXCheckItem(id: cid, text: t, done: cm["done"]?.boolValue ?? false)) } }
    }
    memo.reminderAt = m["reminderAt"]?.longValue; memo.deletedAt = m["deletedAt"]?.longValue
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    memo.createdAt = m["createdAt"]?.longValue ?? now
    memo.updatedAt = m["updatedAt"]?.longValue ?? now
    for (k, v) in m where !knownKeys.contains(k) { memo.extra[k] = v }
    return memo
  }
}

struct MXPlainItem: Equatable, Identifiable { var id: String; var updatedAt: Int64; var record: MXRecord }
struct MXCipherItem: Equatable, Codable {
  var id: String; var ciphertext: String; var updatedAt: Int64
  func toJSON() -> [String: MXJSON] {
    ["id": .string(id), "ciphertext": .string(ciphertext), "updatedAt": .number(Double(updatedAt))]
  }
}

enum MXModel {
  static let settingsId = "__app_settings__"
  static let memosId = "__memos__"
  static let categoryPresets = ["社交","邮箱","金融","购物","工作","游戏","政务","其他"]

  struct VaultData {
    var items: [MXPlainItem] = []
    var settings = MXSettings()
    var memos: [MXMemo] = []
    var quarantined: [MXCipherItem] = []
    var settingsQuarantined = false
    var legacyRows = 0
  }

  static func decryptVault(key: Data, cipherItems: [MXCipherItem]) -> VaultData {
    var out = VaultData()
    for ci in cipherItems {
      do {
        let dec = try MXCrypto.decryptTextAad(key: key, packedB64: ci.ciphertext, aad: MXCrypto.itemAad(ci.id))
        if dec.legacy { out.legacyRows += 1 }
        let parsed = try JSONDecoder().decode(MXJSON.self, from: Data(dec.text.utf8))
        if ci.id == settingsId {
          guard case .object(let m) = parsed else { throw NSError(domain: "MX", code: 3) }
          out.settings = MXSettings.fromJSON(m).sanitized()
        } else if ci.id == memosId {
          guard case .array(let arr) = parsed else { throw NSError(domain: "MX", code: 4) }
          for el in arr { if case .object(let m) = el, let memo = MXMemo.fromJSON(m) { out.memos.append(memo) } }
        } else {
          guard case .object(let m) = parsed else { throw NSError(domain: "MX", code: 5) }
          out.items.append(MXPlainItem(id: ci.id, updatedAt: ci.updatedAt, record: MXRecord.fromJSON(m)))
        }
      } catch {
        out.quarantined.append(ci)
        if ci.id == settingsId { out.settingsQuarantined = true }
      }
    }
    // 同 id 多行（投毒/重复推送）只留 updatedAt 最新一条，隔离行同 id 去重
    var byId: [String: MXPlainItem] = [:]
    for it in out.items {
      if let e = byId[it.id], e.updatedAt >= it.updatedAt { continue }
      byId[it.id] = it
    }
    out.items = Array(byId.values).sorted { $0.updatedAt > $1.updatedAt }
    var qSeen = Set<String>()
    out.quarantined = out.quarantined.filter { qSeen.insert($0.id).inserted }
    return out
  }

  // 整库加密：quarantined 原样带回（密文/updatedAt 不动）；设置/备忘行被隔离时不写新行防覆盖。
  // 任一行编码/加密失败即抛错中止，绝不写空密文行或 "{}" 空行覆盖云端好数据。
  static func encryptAll(key: Data, items: [MXPlainItem], settings: MXSettings,
                         memos: [MXMemo], quarantined: [MXCipherItem]) throws -> [MXCipherItem] {
    let settingsHeld = quarantined.contains { $0.id == settingsId }
    let memosHeld = quarantined.contains { $0.id == memosId }
    var out: [MXCipherItem] = []
    let enc = JSONEncoder()
    func encRow(_ id: String, _ value: MXJSON, _ updatedAt: Int64) throws -> MXCipherItem {
      let data = try enc.encode(value)
      guard let plain = String(data: data, encoding: .utf8),
            let cipher = MXCrypto.encryptText(key: key, plaintext: plain,
                                              aad: MXCrypto.itemAad(id)),
            !cipher.isEmpty else {
        throw NSError(domain: "MX", code: 20,
                      userInfo: [NSLocalizedDescriptionKey: "encrypt-failed"])
      }
      return MXCipherItem(id: id, ciphertext: cipher, updatedAt: updatedAt)
    }
    for item in items {
      out.append(try encRow(item.id, .object(item.record.toJSON()), item.updatedAt))
    }
    // 隔离行与现存条目同 id 时以现存为准，绝不输出重复 id 行投毒云端
    let liveIds = Set(items.map { $0.id })
    var qSeen = Set<String>()
    for ci in quarantined where ci.id != settingsId && ci.id != memosId
        && !liveIds.contains(ci.id) && qSeen.insert(ci.id).inserted { out.append(ci) }
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    if settingsHeld {
      out.append(contentsOf: quarantined.filter { $0.id == settingsId })
    } else {
      out.append(try encRow(settingsId, .object(settings.toJSON()), now))
    }
    if memosHeld {
      out.append(contentsOf: quarantined.filter { $0.id == memosId })
    } else {
      out.append(try encRow(memosId, .array(memos.map { .object($0.toJSON()) }), now))
    }
    return out
  }

  // ---------- 二级分类路径 ----------
  static func splitPath(_ path: String) -> [String] {
    path.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }
  static func validLevelName(_ name: String) -> Bool {
    let t = name.trimmingCharacters(in: .whitespaces)
    return !t.isEmpty && !t.contains("/")
  }
  static func matchPath(value: String, selected: String) -> Bool {
    if selected.isEmpty { return true }
    return value == selected || value.hasPrefix(selected + "/")
  }
  static func mapPathRename(path: String, old: String, new: String) -> String {
    if path == old { return new }
    if path.hasPrefix(old + "/") { return new + String(path.dropFirst(old.count)) }
    return path
  }
  /// 分类一二级选择器：一级列表 / 某一级下的二级列表（保序去重）
  static func primaryCategories(paths: [String]) -> [String] {
    var out: [String] = []
    for p in paths {
      if let first = splitPath(p).first, !out.contains(first) { out.append(first) }
    }
    return out
  }
  static func secondaryCategories(paths: [String], primary: String) -> [String] {
    var out: [String] = []
    for p in paths {
      let parts = splitPath(p)
      if parts.count >= 2, parts[0] == primary, !out.contains(parts[1]) { out.append(parts[1]) }
    }
    return out
  }

  // ---------- 体检 / 查重 / 最近 / 关联 ----------
  static func passwordKinds(_ pw: String) -> Int {
    var lower = false, upper = false, digit = false, symbol = false
    for c in pw {
      if c.isLowercase { lower = true } else if c.isUppercase { upper = true }
      else if c.isNumber { digit = true } else { symbol = true }
    }
    return [lower, upper, digit, symbol].filter { $0 }.count
  }
  static func passwordWeak(_ pw: String) -> Bool {
    if pw.isEmpty { return false }
    let kinds = passwordKinds(pw)
    return pw.count < 8 || kinds <= 1 || (pw.count <= 10 && kinds <= 2)
  }
  /// 一条账号里偏弱的密码类字段名（主/二级/三级/支付密码都查，不只主密码）
  static func weakPasswordFields(_ r: MXRecord) -> [String] {
    var out: [String] = []
    if passwordWeak(r.password) { out.append("密码") }
    if passwordWeak(r.password2) { out.append("二级密码") }
    if passwordWeak(r.password3) { out.append("三级密码") }
    if passwordWeak(r.payPassword) { out.append("支付密码") }
    return out
  }
  struct HealthReport { var weak: [MXPlainItem] = []; var reusedGroups: [[MXPlainItem]] = []; var old: [MXPlainItem] = [] }
  static func healthScan(items: [MXPlainItem], nowMs: Int64) -> HealthReport {
    var rep = HealthReport(); var byPw: [String: [MXPlainItem]] = [:]; var order: [String] = []
    for it in items where it.record.deletedAt == nil {
      if !weakPasswordFields(it.record).isEmpty { rep.weak.append(it) }
      // 超 2 年按条目更新时间算（数据形状无单独的改密时间字段，与安卓同口径，界面明示）；
      // 无任何密码字段的条目不算「未换密码」
      let hasPassword = !it.record.password.isEmpty || !it.record.password2.isEmpty
        || !it.record.password3.isEmpty || !it.record.payPassword.isEmpty
      if hasPassword && nowMs - it.updatedAt > 730 * 24 * 3600 * 1000 { rep.old.append(it) }
      guard !it.record.password.isEmpty else { continue }
      if byPw[it.record.password] == nil { order.append(it.record.password) }
      byPw[it.record.password, default: []].append(it)
    }
    for k in order { if let g = byPw[k], g.count >= 2 { rep.reusedGroups.append(g) } }
    return rep
  }
  static func duplicateGroups(items: [MXPlainItem]) -> [[MXPlainItem]] {
    var byKey: [String: [MXPlainItem]] = [:]; var order: [String] = []
    for it in items where it.record.deletedAt == nil {
      let key = it.record.platform.trimmingCharacters(in: .whitespaces).lowercased()
        + "\u{1}" + it.record.username.trimmingCharacters(in: .whitespaces).lowercased()
      if byKey[key] == nil { order.append(key) }
      byKey[key, default: []].append(it)
    }
    return order.compactMap { k in (byKey[k]?.count ?? 0) >= 2 ? byKey[k] : nil }
  }
  static func recentItems(items: [MXPlainItem], n: Int = 10) -> [MXPlainItem] {
    items.filter { $0.record.deletedAt == nil && $0.record.lastOpenedAt != nil }
      .sorted { ($0.record.lastOpenedAt ?? 0) > ($1.record.lastOpenedAt ?? 0) }.prefix(n).map { $0 }
  }
  static func normPhone(_ v: String) -> String { v.filter { !" \t-()（）".contains($0) } }
  static func normEmail(_ v: String) -> String { v.trimmingCharacters(in: .whitespaces).lowercased() }
  static func related(items: [MXPlainItem], to target: MXPlainItem) -> [(reason: String, item: MXPlainItem)] {
    var out: [(String, MXPlainItem)] = []
    let r = target.record
    for it in items where it.id != target.id && it.record.deletedAt == nil {
      var reasons: [String] = []
      if !r.username.isEmpty && it.record.username == r.username { reasons.append("同用户名") }
      if !normPhone(r.phone).isEmpty && normPhone(it.record.phone) == normPhone(r.phone) { reasons.append("同手机") }
      if !normEmail(r.email).isEmpty && normEmail(it.record.email) == normEmail(r.email) { reasons.append("同邮箱") }
      if !r.password.isEmpty && it.record.password == r.password { reasons.append("同密码") }
      if !reasons.isEmpty { out.append((reasons.joined(separator: "/"), it)) }
    }
    return out
  }

  // ---------- 明文 CSV/JSON 导入 ----------
  /// 判重键：覆盖全部实质字段（旧键只有平台/用户名/密码/自定义，
  /// 同平台同账号同密码但手机/邮箱/动态码/备注不同会被误跳过丢数据）。
  /// 平台/用户名/邮箱大小写与首尾空白不敏感；置顶/收藏/删除标记不参与判重。
  static func importDedupeKey(_ r: MXRecord) -> String {
    func t(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    func l(_ s: String) -> String { t(s).lowercased() }
    let parts = [l(r.platform), l(r.username), r.password, r.password2, r.password3, r.payPassword,
                 t(r.realName), t(r.idNumber), normPhone(r.phone), l(r.email), l(r.recoveryEmail),
                 MXCrypto.normalizeTotpSecret(r.totpSecret), t(r.url), t(r.category), t(r.notes),
                 t(r.secQ1), r.secA1, t(r.secQ2), r.secA2, t(r.secQ3), r.secA3,
                 t(r.bankCard), t(r.mnemonic), t(r.privateKey), t(r.apiKey),
                 r.custom.map { t($0.label) + "=" + $0.value }.sorted().joined(separator: "\u{2}")]
    return parts.joined(separator: "\u{1}")
  }
  /// 导入预分类：与库内重复、文件内部重复分别计数，预览与真导入共用同一口径。
  static func classifyImport(records: [MXRecord], existing: [MXRecord])
      -> (added: Int, skippedExisting: Int, skippedInFile: Int) {
    var seen = Set(existing.map { importDedupeKey($0) })
    let existingKeys = seen
    var added = 0, skippedExisting = 0, skippedInFile = 0
    for r in records {
      if r.platform.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        skippedInFile += 1; continue  // 平台必填，无平台行不导入
      }
      let k = importDedupeKey(r)
      if existingKeys.contains(k) { skippedExisting += 1 }
      else if seen.contains(k) { skippedInFile += 1 }
      else { seen.insert(k); added += 1 }
    }
    return (added, skippedExisting, skippedInFile)
  }
  /// 加密备份文件名带日期（与安卓「大明密匣备份-日期.json」同名式）
  static func backupFileName(date: Date = Date()) -> String {
    let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmm"
    return "大明密匣备份-" + f.string(from: date) + ".json"
  }
  static func parsePlainImportJSON(_ text: String) throws -> [MXRecord] {
    let parsed = try JSONDecoder().decode(MXJSON.self, from: Data(text.utf8))
    var list: [MXJSON] = []
    if case .array(let a) = parsed { list = a }
    else if case .object(let o) = parsed {
      if case .array(let a) = o["items"] ?? .null { list = a }
      else if case .array(let a) = o["records"] ?? .null { list = a }
      else { list = [parsed] }
    }
    let out = list.compactMap { el -> MXRecord? in
      if case .object(let m) = el {
        let r = MXRecord.fromJSON(m)
        return r.platform.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : r
      }
      return nil
    }
    if out.isEmpty { throw NSError(domain: "MX", code: 6, userInfo: [NSLocalizedDescriptionKey: "bad-json"]) }
    return out
  }
  static func splitCSV(_ textIn: String) -> [[String]] {
    var text = textIn
    if text.hasPrefix("\u{FEFF}") { text = String(text.dropFirst()) }
    var rows: [[String]] = []; var row: [String] = []; var cell = ""; var inQuotes = false
    var chars = Array(text); var i = 0
    while i < chars.count {
      let c = chars[i]
      if inQuotes {
        if c == "\"" {
          if i + 1 < chars.count && chars[i + 1] == "\"" { cell.append("\""); i += 1 }
          else { inQuotes = false }
        } else { cell.append(c) }
      } else if c == "\"" { inQuotes = true }
      else if c == "," { row.append(cell); cell = "" }
      else if c == "\n" || c == "\r" {
        if c == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" { i += 1 }
        row.append(cell); cell = ""; rows.append(row); row = []
      } else { cell.append(c) }
      i += 1
    }
    if !cell.isEmpty || !row.isEmpty { row.append(cell); rows.append(row) }
    return rows.filter { !($0.count == 1 && $0[0].trimmingCharacters(in: .whitespaces).isEmpty) }
  }
  static let csvHeaderMap: [String: String] = [
    "平台":"platform","名称":"platform","platform":"platform","name":"platform","title":"platform",
    "用户名":"username","账号":"username","username":"username","user":"username","login":"username",
    "密码":"password","password":"password",
    "手机":"phone","手机号":"phone","phone":"phone","邮箱":"email","email":"email",
    "网址":"url","url":"url","website":"url","分类":"category","category":"category",
    "备注":"notes","notes":"notes","note":"notes",
    "二级密码":"password2","交易密码":"password2","三级密码":"password3","支付密码":"payPassword","付款密码":"payPassword",
    "实名":"realName","实名姓名":"realName","身份证":"idNumber","身份证号码":"idNumber",
    "备用邮箱":"recoveryEmail","银行卡":"bankCard","银行卡号":"bankCard",
    "助记词":"mnemonic","私钥":"privateKey","api密钥":"apiKey","动态码密钥":"totpSecret","totp":"totpSecret",
  ]
  static func parsePlainImportCSV(_ text: String) throws -> [MXRecord] {
    let rows = splitCSV(text)
    guard rows.count >= 2 else { throw NSError(domain: "MX", code: 7, userInfo: [NSLocalizedDescriptionKey: "bad-csv"]) }
    let headers = rows[0].map { $0.trimmingCharacters(in: .whitespaces) }
    var out: [MXRecord] = []
    for row in rows.dropFirst() {
      var r = MXRecord()
      for (idx, h) in headers.enumerated() where idx < row.count {
        let v = row[idx]
        if let target = csvHeaderMap[h.lowercased()] ?? csvHeaderMap[h] {
          switch target {
          case "platform": r.platform = v; case "username": r.username = v; case "password": r.password = v
          case "phone": r.phone = v; case "email": r.email = v; case "url": r.url = v
          case "category": r.category = v; case "notes": r.notes = v; case "totpSecret": r.totpSecret = v
          default: r.setDedicated(target, v)
          }
        } else if !h.isEmpty && !v.isEmpty {
          r.custom.append(MXCustomField(label: h, value: v))
        }
      }
      if !r.platform.trimmingCharacters(in: .whitespaces).isEmpty { out.append(r) }  // 平台必填
    }
    if out.isEmpty { throw NSError(domain: "MX", code: 7, userInfo: [NSLocalizedDescriptionKey: "bad-csv"]) }
    return out
  }

  // ---------- 加密备份文件（与安卓同格式） ----------
  struct BackupFile { var salt = ""; var iterations: Int64 = 0; var verifier: String?; var items: [MXCipherItem] = [] }
  static func buildBackupJSON(salt: String, iterations: Int64, verifier: String,
                              cipherItems: [MXCipherItem], exportedAtISO: String) -> String {
    let data: [String: MXJSON] = [
      "app": .string("daming-mixia"), "kind": .string("encrypted-backup"), "version": .number(1),
      "exportedAt": .string(exportedAtISO),
      "meta": .object(["salt": .string(salt), "iterations": .number(Double(iterations)), "verifier": .string(verifier)]),
      "items": .array(cipherItems.filter { $0.id != settingsId }.map { .object($0.toJSON()) }),
    ]
    let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    // 编码失败返回空串由调用方报错，绝不把 "{}" 当备份交出去
    return (try? enc.encode(MXJSON.object(data))).flatMap { String(data: $0, encoding: .utf8) } ?? ""
  }
  /// 导入文件大小上限（先查大小再读入，防超大文件拖死/撑爆内存）
  static let maxImportBytes = 16 * 1024 * 1024
  static func importFileTooLarge(_ url: URL) -> Bool {
    if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
      return size > maxImportBytes
    }
    return false  // 大小取不到时读入后再按字节数复查（调用方）
  }
  static func parseBackup(_ textIn: String) throws -> BackupFile {
    var text = textIn
    if text.hasPrefix("\u{FEFF}") { text = String(text.dropFirst()) }
    let parsed = try JSONDecoder().decode(MXJSON.self, from: Data(text.utf8))
    guard case .object(let root) = parsed,
          root["app"]?.stringValue == "daming-mixia",
          case .object(let meta) = root["meta"] ?? .null,
          case .string(let salt) = meta["salt"] ?? .null,
          case .array(let items) = root["items"] ?? .null
    else { throw NSError(domain: "MX", code: 8, userInfo: [NSLocalizedDescriptionKey: "bad-file"]) }
    var bf = BackupFile(); bf.salt = salt
    bf.iterations = meta["iterations"]?.longValue ?? 0
    // 参数界与 deriveKey 同口径：迭代 100k–2M、盐 16–64 字节、行数设上限
    guard (100_000...2_000_000).contains(bf.iterations),
          let saltData = Data(base64Encoded: salt), (16...64).contains(saltData.count),
          items.count <= 20_000
    else { throw NSError(domain: "MX", code: 9, userInfo: [NSLocalizedDescriptionKey: "bad-params"]) }
    if case .string(let v) = meta["verifier"] ?? .null { bf.verifier = v }
    for el in items {
      if case .object(let m) = el {
        let rowId = m["id"]?.stringValue ?? ""
        let rowCipher = m["ciphertext"]?.stringValue ?? ""
        // 空 id/空密文/超长密文行直接拒整包，不让坏行进合并
        guard !rowId.isEmpty, rowId.count <= 128,
              !rowCipher.isEmpty, rowCipher.count <= 4 * 1024 * 1024
        else { throw NSError(domain: "MX", code: 10, userInfo: [NSLocalizedDescriptionKey: "bad-row"]) }
        bf.items.append(MXCipherItem(id: rowId, ciphertext: rowCipher,
                                     updatedAt: m["updatedAt"]?.longValue ?? 0))
      }
    }
    return bf
  }
}
