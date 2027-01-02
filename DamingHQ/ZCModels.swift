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

// ---------- 规格×货架（仓库）出库逻辑（v11.98，与安卓同一口径） ----------
// 货架即仓库：库存格键 = 物资×规格×仓库（specCells），如 Φ16 规格总 37
// = 6#货架 12 + 9#货架 25。出库按规格×货架拆行、逐行填量、逐货架校验，
// 提交每行一条 OUT 记录（whFromUuid=所选货架、specUuid=所选规格、
// location=档案货位），与安卓台账字段完全一致，旧数据无需迁移；
// 总库存恒为各货架之和（specTotal），单货架时不拆行、保持原简单流程。
struct ZCShelfStock: Identifiable, Equatable {
  var wh: String
  var qty: Double
  var id: String { wh }
}
// 某规格各货架有量库存（>0.0005），按货架名排序；无量货架不列（出不了货）
func ZCshelfStocks(byWh: [String:Double], whNames: [String:String]) -> [ZCShelfStock] {
  byWh.filter { $0.value > 0.0005 }
    .map { ZCShelfStock(wh: $0.key, qty: ($0.value * 1000).rounded() / 1000) }
    .sorted { (whNames[$0.wh] ?? $0.wh) < (whNames[$1.wh] ?? $1.wh) }
}
// 出库累计校验键（物资|规格|货架）：同规格不同货架分别累计、分别封顶
func ZCshelfNeedKey(mat: String, spec: String, wh: String) -> String {
  mat + "|" + spec + "|" + wh
}
// 超该货架库存判定（0.0005 容差与整单校验一致）
func ZCshelfOverQty(need: Double, stock: Double) -> Bool {
  need > stock + 0.0005
}
