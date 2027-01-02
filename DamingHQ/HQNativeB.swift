import SwiftUI
import Foundation
import UniformTypeIdentifiers

// HQNativeB：家康记（原生云同步）+ 小账本（原生本地）
// 数据一律 [String: Any] 字典 + JSONSerialization，保服务端/安卓字段不丢。
// 全局 HQ_TEXT/HQ_CARD/HQ_ACCENT/HQ_GOLD/HQ_FS()/HQKeychain 在 HQViews.swift，本文件不重复定义。
// 两页均无自带顶栏，由总部壳提供返回。

// MARK: - 通用字典/文件小工具（hqn 前缀防撞名）

func hqnStr(_ d: [String: Any], _ k: String) -> String {
  if let s = d[k] as? String { return s }
  if let n = d[k] as? NSNumber { return n.stringValue }
  return ""
}
func hqnNum(_ d: [String: Any], _ k: String) -> Double {
  if let n = d[k] as? NSNumber { return n.doubleValue }
  if let s = d[k] as? String { return Double(s) ?? 0 }
  return 0
}
func hqnBool(_ d: [String: Any], _ k: String) -> Bool {
  if let b = d[k] as? Bool { return b }
  if let n = d[k] as? NSNumber { return n.boolValue }
  if let s = d[k] as? String { return s == "true" || s == "1" }
  return false
}
func hqnArr(_ state: [String: Any], _ k: String) -> [[String: Any]] {
  guard let a = state[k] as? [Any] else { return [] }
  return a.compactMap { $0 as? [String: Any] }
}
func hqnNowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
func hqnFmtDate(_ date: Date, _ fmt: String) -> String {
  let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = fmt
  return f.string(from: date)
}
func hqnToday() -> String { hqnFmtDate(Date(), "yyyy-MM-dd") }
func hqnNowTime() -> String { hqnFmtDate(Date(), "HH:mm") }
func hqnThisMonth() -> String { hqnFmtDate(Date(), "yyyy-MM") }
func hqnAddMonth(_ ym: String, _ delta: Int) -> String {
  let p = ym.split(separator: "-").compactMap { Int($0) }
  guard p.count == 2 else { return ym }
  var y = p[0], m = p[1] + delta
  while m < 1 { m += 12; y -= 1 }
  while m > 12 { m -= 12; y += 1 }
  return String(format: "%04d-%02d", y, m)
}
func hqnDocURL(_ name: String) -> URL {
  let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    ?? FileManager.default.temporaryDirectory
  return dir.appendingPathComponent(name)
}
func hqnLoad(_ name: String) -> [String: Any] {
  guard let data = try? Data(contentsOf: hqnDocURL(name)),
        let obj = try? JSONSerialization.jsonObject(with: data),
        let dict = obj as? [String: Any] else { return [:] }
  return dict
}
func hqnSave(_ name: String, _ state: [String: Any]) {
  guard JSONSerialization.isValidJSONObject(state),
        let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) else { return }
  try? data.write(to: hqnDocURL(name), options: [.atomic])
}
func hqnMoney(_ v: Double) -> String {
  if v == v.rounded() { return String(format: "%.0f", v) }
  return String(format: "%.2f", v)
}
func hqnTrimNum(_ v: Double) -> String {
  if v == v.rounded() { return String(format: "%.0f", v) }
  return String(format: "%.1f", v)
}

struct HQNItem: Identifiable { let id: String; let d: [String: Any] }
func hqnItems(_ arr: [[String: Any]]) -> [HQNItem] {
  arr.enumerated().map { pair in
    let raw = hqnStr(pair.element, "id")
    return HQNItem(id: raw.isEmpty ? "idx_\(pair.offset)" : raw, d: pair.element)
  }
}

struct HQNTitle: View {
  let t: String
  var body: some View {
    Text(t).font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT).padding(.top, 4)
  }
}
struct HQNCard<Content: View>: View {
  @ViewBuilder var content: () -> Content
  var body: some View {
    VStack(alignment: .leading, spacing: 10) { content() }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(14).background(HQ_CARD).cornerRadius(16)
  }
}
struct HQNField: View {
  let title: String
  @Binding var text: String
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.65))
      TextField(title, text: $text)
        .font(.system(size: 15 * HQ_FS())).foregroundColor(HQ_TEXT)
        .padding(10).background(Color.white.opacity(0.08)).cornerRadius(10)
        .autocorrectionDisabled(true)
    }
  }
}
struct HQNBtn: View {
  let title: String
  var filled: Bool = true
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      Text(title).font(.system(size: 14 * HQ_FS(), weight: .semibold))
        .foregroundColor(filled ? .black : HQ_ACCENT)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(filled ? HQ_GOLD : Color.white.opacity(0.08)).cornerRadius(12)
    }
  }
}
func hqnSmall(_ s: String, _ opacity: Double = 0.7) -> some View {
  Text(s).font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(opacity))
}

// MARK: - 对齐版共享工具（小账本 v1.81 / 家康记 v1.10）
// 两模块实现分别在 HQXiaoZhangBen.swift / HQJiaKang.swift，本文件只放通用小工具。

/// 字典里是否有该键且非 NSNull
func hqnHas(_ d: [String: Any], _ k: String) -> Bool {
  guard let v = d[k] else { return false }
  return !(v is NSNull)
}
/// 可空数字：键不存在 / NSNull / 空串 -> nil（家康记 age/height/指标空值口径）
func hqnNumOrNil(_ d: [String: Any], _ k: String) -> Double? {
  guard hqnHas(d, k) else { return nil }
  if let n = d[k] as? NSNumber { return n.doubleValue }
  if let s = d[k] as? String {
    let t = s.trimmingCharacters(in: .whitespaces)
    return t.isEmpty ? nil : Double(t)
  }
  return nil
}
/// 字符串数组字段（兼容数组 / 逗号顿号分隔字符串）
func hqnStrArr(_ d: [String: Any], _ k: String) -> [String] {
  if let a = d[k] as? [Any] { return a.compactMap { $0 as? String } }
  if let s = d[k] as? String {
    return s.replacingOccurrences(of: "，", with: ",")
      .replacingOccurrences(of: "、", with: ",")
      .split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }
  return []
}
func hqnParseDate(_ s: String) -> Date? {
  let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
  f.dateFormat = "yyyy-MM-dd"
  return f.date(from: s)
}
func hqnDateTime(_ day: String, _ time: String) -> Date {
  let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
  f.dateFormat = "yyyy-MM-dd HH:mm"
  return f.date(from: day + " " + (time.isEmpty ? "00:00" : time)) ?? Date()
}
func hqnDaysAgoStr(_ n: Int) -> String {
  let d = Calendar.current.date(byAdding: .day, value: -n, to: Date()) ?? Date()
  return hqnFmtDate(d, "yyyy-MM-dd")
}
func hqnRound1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
/// JS JSON.stringify 数字口径：整数不带小数点
func hqnJSNum(_ v: Double) -> String {
  if v == v.rounded() && abs(v) < 1e15 { return String(Int64(v)) }
  return "\(v)"
}
/// 与家康记 sync.js / merge.js 逐字一致的 stableStringify + djb2 哈希（baseline 用）
func hqnStableStringify(_ v: Any) -> String {
  if v is NSNull { return "null" }
  if let n = v as? NSNumber {
    // JSONSerialization 把 Bool 也读成 NSNumber，用 objCType 区分
    if String(cString: n.objCType) == "c" { return n.boolValue ? "true" : "false" }
    return hqnJSNum(n.doubleValue)
  }
  if let b = v as? Bool { return b ? "true" : "false" }
  if let s = v as? String {
    // 照 JS JSON.stringify 转义（不转义 /）
    var out = "\""
    for scalar in s.unicodeScalars {
      switch scalar {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\u{08}": out += "\\b"
      case "\u{0C}": out += "\\f"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\t": out += "\\t"
      default:
        if scalar.value < 0x20 {
          out += String(format: "\\u%04x", scalar.value)
        } else {
          out.unicodeScalars.append(scalar)
        }
      }
    }
    return out + "\""
  }
  if let a = v as? [Any] {
    return "[" + a.map { hqnStableStringify($0) }.joined(separator: ",") + "]"
  }
  if let d = v as? [String: Any] {
    let keys = d.keys.sorted()
    return "{" + keys.map { hqnStableStringify($0) + ":" + hqnStableStringify(d[$0] ?? NSNull()) }
      .joined(separator: ",") + "}"
  }
  return "null"
}
func hqnItemHash(_ item: [String: Any]) -> String {
  let s = hqnStableStringify(item)
  var h: UInt32 = 5381
  for u in s.utf16 { h = (h << 5) &+ h &+ UInt32(u) }
  return String(h, radix: 16)
}
/// 文件排除系统备份（家康记健康数据对齐安卓 allowBackup=false）
func hqnExcludeFromBackup(_ url: URL) {
  var u = url
  var values = URLResourceValues()
  values.isExcludedFromBackup = true
  try? u.setResourceValues(values)
}
func hqnSaveExcluded(_ name: String, _ state: [String: Any]) {
  hqnSave(name, state)
  hqnExcludeFromBackup(hqnDocURL(name))
}
/// 简易四则表达式求值（+ - * / ( ) 小数），照安卓 AddRecordActivity.evalExpr
func hqnEvalExpr(_ raw: String) -> Double? {
  let s = raw.replacingOccurrences(of: " ", with: "")
    .replacingOccurrences(of: "×", with: "*")
    .replacingOccurrences(of: "÷", with: "/")
    .replacingOccurrences(of: "－", with: "-")
  guard !s.isEmpty else { return nil }
  let chars = Array(s)
  var pos = 0
  func parseExpr() -> Double? {
    guard var a = parseTerm() else { return nil }
    while pos < chars.count && (chars[pos] == "+" || chars[pos] == "-") {
      let op = chars[pos]; pos += 1
      guard let b = parseTerm() else { return nil }
      a = op == "+" ? a + b : a - b
    }
    return a
  }
  func parseTerm() -> Double? {
    guard var a = parseFactor() else { return nil }
    while pos < chars.count && (chars[pos] == "*" || chars[pos] == "/") {
      let op = chars[pos]; pos += 1
      guard let b = parseFactor() else { return nil }
      if op == "*" { a *= b } else { if b == 0 { return nil }; a /= b }
    }
    return a
  }
  func parseFactor() -> Double? {
    if pos < chars.count && chars[pos] == "-" { pos += 1; return parseFactor().map { -$0 } }
    if pos < chars.count && chars[pos] == "(" {
      pos += 1
      guard let v = parseExpr(), pos < chars.count, chars[pos] == ")" else { return nil }
      pos += 1; return v
    }
    let start = pos
    while pos < chars.count && (chars[pos].isNumber || chars[pos] == ".") { pos += 1 }
    guard start < pos else { return nil }
    return Double(String(chars[start..<pos]))
  }
  guard let v = parseExpr(), pos >= chars.count, v.isFinite else { return nil }
  return v
}
/// CSV 单行拆分（照安卓 DataActivity.splitCsv，支持引号转义）
func hqnSplitCSV(_ line: String) -> [String] {
  var out: [String] = []
  var cur = ""
  var quoted = false
  let chars = Array(line)
  var i = 0
  while i < chars.count {
    let c = chars[i]
    if c == "\"" {
      if quoted && i + 1 < chars.count && chars[i + 1] == "\"" { cur.append("\""); i += 1 }
      else { quoted.toggle() }
    } else if c == "," && !quoted {
      out.append(cur); cur = ""
    } else { cur.append(c) }
    i += 1
  }
  out.append(cur)
  return out
}
func hqnCSVField(_ s: String) -> String {
  if s.contains(",") || s.contains("\"") || s.contains("\n") {
    return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
  }
  return s
}
/// 分段页签条（横向滚动，模块内多页签用）
struct HQNTabs: View {
  let titles: [String]
  @Binding var sel: Int
  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(Array(titles.enumerated()), id: \.offset) { pair in
          Button { sel = pair.offset } label: {
            Text(pair.element)
              .font(.system(size: 13 * HQ_FS(), weight: sel == pair.offset ? .bold : .regular))
              .foregroundColor(sel == pair.offset ? .black : HQ_TEXT.opacity(0.85))
              .padding(.horizontal, 13).padding(.vertical, 7)
              .background(sel == pair.offset ? HQ_GOLD : Color.white.opacity(0.08))
              .cornerRadius(999)
          }
        }
      }
    }
  }
}
/// 星期多选 chip（JS 约定 0=周日…6=周六，显示周一到周日）
struct HQNWeekdayPicker: View {
  @Binding var days: [Int]
  private let order: [(Int, String)] = [(1, "一"), (2, "二"), (3, "三"), (4, "四"),
                                        (5, "五"), (6, "六"), (0, "日")]
  var body: some View {
    HStack(spacing: 6) {
      Text("星期").font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.65))
      ForEach(order, id: \.0) { pair in
        Button {
          if days.contains(pair.0) { days.removeAll { $0 == pair.0 } }
          else { days.append(pair.0); days.sort() }
        } label: {
          Text(pair.1)
            .font(.system(size: 13 * HQ_FS(), weight: days.contains(pair.0) ? .bold : .regular))
            .foregroundColor(days.contains(pair.0) ? .black : HQ_TEXT.opacity(0.8))
            .frame(width: 32, height: 32)
            .background(days.contains(pair.0) ? HQ_GOLD : Color.white.opacity(0.08))
            .clipShape(Circle())
        }
      }
    }
  }
}
func hqnWeekdayText(_ days: [Int]) -> String {
  if days.count >= 7 { return "每天" }
  let names = ["日", "一", "二", "三", "四", "五", "六"]
  let order = [1, 2, 3, 4, 5, 6, 0].filter { days.contains($0) }
  return order.map { "周" + names[$0] }.joined(separator: " ")
}
