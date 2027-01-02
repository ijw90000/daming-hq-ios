import Foundation

enum FUJSONValue: Codable, Equatable {
  case null, bool(Bool), num(Double), str(String), arr([FUJSONValue]), obj([String: FUJSONValue])
  init(from d: Decoder) throws {
    let c = try d.singleValueContainer()
    if c.decodeNil() { self = .null }
    else if let v = try? c.decode(Bool.self) { self = .bool(v) }
    else if let v = try? c.decode(Double.self) { self = .num(v) }
    else if let v = try? c.decode(String.self) { self = .str(v) }
    else if let v = try? c.decode([FUJSONValue].self) { self = .arr(v) }
    else { self = .obj(try c.decode([String: FUJSONValue].self)) }
  }
  func encode(to e: Encoder) throws {
    var c = e.singleValueContainer()
    switch self {
    case .null: try c.encodeNil()
    case .bool(let v): try c.encode(v)
    case .num(let v): try c.encode(v)
    case .str(let v): try c.encode(v)
    case .arr(let v): try c.encode(v)
    case .obj(let v): try c.encode(v)
    }
  }
  var s: String { if case .str(let v) = self { return v }; return "" }
  var n: Double? {
    if case .num(let v) = self { return v }
    if case .str(let v) = self { return Double(v) }
    return nil
  }
  var o: [String: FUJSONValue] { if case .obj(let v) = self { return v }; return [:] }
  var a: [FUJSONValue] { if case .arr(let v) = self { return v }; return [] }
  var isTrue: Bool { self == .bool(true) }
}

typealias FURow = [String: FUJSONValue]

func FUfmtL(_ v: Double) -> String {
  let f = NumberFormatter()
  f.numberStyle = .decimal
  f.maximumFractionDigits = 2
  f.minimumFractionDigits = 0
  return f.string(from: NSNumber(value: v)) ?? String(v)
}
func FUfmtTime(_ t: String) -> String { t.replacingOccurrences(of: "T", with: " ") }
func FUdayString(_ d: Date) -> String {
  let f = DateFormatter()
  f.dateFormat = "yyyy-MM-dd"
  f.locale = Locale(identifier: "en_US_POSIX")
  return f.string(from: d)
}

// MARK: - 字段口径（与云端 worker/admin.js、安卓 h5 对齐，2027-01-01 核 v1.0.24 源码）
// usage.ledgers = A4 分表标签数组（自用/监理及外部/87KM，可多选，缺省 ['自用']）
// usage.meterBefore/meterAfter = 油罐油表码前/后；equipment.aliases = 其他名称别名数组
let FULEDGERS = ["自用", "监理及外部", "87KM"]

func FUaliasesOf(_ eq: FURow) -> [String] {
  (eq["aliases"]?.a ?? []).map { $0.s.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
}

/// 别名输入框文本（、，,；; 空格分隔）-> 数组，去重保序
func FUparseAliases(_ text: String) -> [String] {
  var out: [String] = []
  for part in text.split(whereSeparator: { "、，,；; \t\n".contains($0) }) {
    let s = String(part).trimmingCharacters(in: .whitespaces)
    if !s.isEmpty && !out.contains(s) { out.append(s) }
  }
  return out
}

/// 车牌规范化（与服务端 normPlate 一致：去空格/连字符、转大写）
func FUnormPlate(_ s: String) -> String {
  s.trimmingCharacters(in: .whitespaces).uppercased()
    .replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
}

/// 一笔用油的分表标签（ledgers 优先；旧记录无 ledgers 时按文案兜底，默认自用）
func FUledgersOf(_ u: FURow) -> Set<String> {
  let tags = (u["ledgers"]?.a ?? []).map { $0.s }.filter { FULEDGERS.contains($0) }
  if !tags.isEmpty { return Set(tags) }
  var found = Set<String>()
  var texts: [String] = []
  for k in ["account", "accounts", "ledger", "book", "books", "purpose", "equipName"] {
    if let v = u[k] {
      if !v.s.isEmpty { texts.append(v.s) }
      for item in v.a where !item.s.isEmpty { texts.append(item.s) }
    }
  }
  let joined = texts.joined(separator: " ")
  if joined.contains("87KM") || joined.contains("87km") { found.insert("87KM") }
  if joined.contains("监理") || joined.contains("外部") { found.insert("监理及外部") }
  if joined.contains("自用") { found.insert("自用") }
  if found.isEmpty { found.insert("自用") }
  return found
}
