import Foundation
enum ZCJSONValue: Codable, Equatable {
  case null, bool(Bool), num(Double), str(String), arr([ZCJSONValue]), obj([String:ZCJSONValue])
  init(from d: Decoder) throws {
    let c = try d.singleValueContainer()
    if c.decodeNil() { self = .null }
    else if let v = try? c.decode(Bool.self) { self = .bool(v) }
    else if let v = try? c.decode(Double.self) { self = .num(v) }
    else if let v = try? c.decode(String.self) { self = .str(v) }
    else if let v = try? c.decode([ZCJSONValue].self) { self = .arr(v) }
    else { self = .obj(try c.decode([String:ZCJSONValue].self)) }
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
  var s: String { if case .str(let v)=self { return v }; return "" }
  var n: Double { if case .num(let v)=self { return v }; if case .str(let v)=self { return Double(v) ?? 0 }; return 0 }
  var o: [String:ZCJSONValue] { if case .obj(let v)=self { return v }; return [:] }
  var a: [ZCJSONValue] { if case .arr(let v)=self { return v }; return [] }
  func stable() -> String {
    switch self {
    case .null: return "null"
    case .bool(let v): return v ? "true" : "false"
    case .num(let v):
      if v == v.rounded() && abs(v) < 1e15 { return String(Int64(v)) }
      return String(v)
    case .str(let v):
      guard let d = try? JSONSerialization.data(withJSONObject: [v]),
            let t = String(data: d, encoding: .utf8), t.count >= 2 else { return "\"\"" }
      return String(t.dropFirst().dropLast())
    case .arr(let v): return "[" + v.map{$0.stable()}.joined(separator:",") + "]"
    case .obj(let v): return "{" + v.keys.sorted().map{ ZCJSONValue.str($0).stable() + ":" + v[$0]!.stable() }.joined(separator:",") + "}"
    }
  }
  func djb2() -> String {
    var h: UInt32 = 5381
    for u in stable().utf16 { h = ((h << 5) &+ h) &+ UInt32(u) }
    return String(h, radix: 16)
  }
}
typealias ZCRow = [String:ZCJSONValue]
func ZCfmtQ(_ v: Double) -> String {
  guard v.isFinite else { return "0" }
  if v == v.rounded() && abs(v) < 9e15 { return String(Int64(v)) }
  var t = String(format: "%.3f", v)
  while t.hasSuffix("0") { t.removeLast() }
  if t.hasSuffix(".") { t.removeLast() }
  return t
}
func ZCfmtDate(_ ms: Double) -> String {
  guard ms > 0 else { return "" }
  let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
  return f.string(from: Date(timeIntervalSince1970: ms/1000))
}
func ZCfmtDateOnly(_ ms: Double) -> String {
  guard ms > 0 else { return "" }
  let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
  return f.string(from: Date(timeIntervalSince1970: ms/1000))
}
// 单号短显：批次 uuid 前 8 位（安卓卡片「单号」列；iOS 台账以 batchUuid 为单据号）
func ZCshortBatch(_ batch: String) -> String {
  batch.isEmpty ? "-" : String(batch.prefix(8)).uppercased()
}
// 批量提交草稿：整单多条记录一次落盘、一次同步（数据格式与单条 addRecord 完全一致，
// 只是合并写入，避免逐条 save+syncMerge 互相覆盖/多次全量同步）。
struct ZCRecordDraft {
  var type: String
  var mat: ZCRow
  var spec: ZCRow? = nil
  var whUuid: String = ""
  var whToUuid: String = ""
  var qty: Double = 0
  var recipient: String = ""
  var recipientUnit: String = ""
  var operatorName: String = ""   // 空 = 当前账号
  var reason: String = ""
  var note: String = ""
  var location: String = ""
  var batch: String = ""          // 空 = 每条自生成；整单传同一 batch 即同一单号
  var ts: Double = 0              // 毫秒；0 = 提交时刻（操作时间可改时传所选时间）
  var extra: [String:ZCJSONValue] = [:]  // 附加字段（如药品用途/开封日期），原样入行随云同步
}
