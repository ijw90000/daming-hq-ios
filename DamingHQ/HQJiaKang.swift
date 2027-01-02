import SwiftUI
import Foundation
import UniformTypeIdentifiers
import UIKit
import Network
import WebKit
import UserNotifications
import WidgetKit

// 大明家康记（总部内嵌版 v1.10，与安卓/网页 v1.09 分开标注、互不冒充；
 // 数据格式与同步协议对齐安卓，版号不对齐）
// 数据与安卓同源：同一同步 Worker、同一口令、四集合 members/records/reminders/medLogs + 墓碑。
// 字段口径按安卓写入：慢病 tags 数组、提醒 days JS 约定 0=周日、measureKind 中文、性别只男/女。

let JK_VERSION = "1.10"
let JK_VERSION_CODE = 11
let JK_RELATIONS = ["本人", "父亲", "母亲", "配偶", "儿子", "女儿", "祖父", "祖母", "外公", "外婆", "其他"]
let JK_COND_TAGS = ["高血压", "2型糖尿病", "高血脂", "冠心病", "痛风", "慢性肾病", "脑卒中"]
let JK_COLORS = ["#2AA9A0", "#3B82F6", "#F59E0B", "#8B5CF6", "#EC4899", "#14B8A6", "#EF4444", "#0EA5E9"]

// MARK: - 家康记模块皮肤（青绿→蓝渐变顶栏/主按钮、白卡、浅灰底）
// 共享主题文件不在本副本内，全部用模块内颜色常量，不引用未定义符号。
enum JKTheme {
  static let teal = Color(red: 0.165, green: 0.663, blue: 0.627)   // #2AA9A0
  static let blue = Color(red: 0.231, green: 0.510, blue: 0.965)   // #3B82F6
  static let bg = Color(red: 0.945, green: 0.961, blue: 0.976)     // 浅灰底
  static let card = Color.white
  static let text = Color(red: 0.110, green: 0.153, blue: 0.200)
  static let muted = Color(red: 0.110, green: 0.153, blue: 0.200).opacity(0.62)
  static let border = Color(red: 0.110, green: 0.153, blue: 0.200).opacity(0.10)
  static let chipBg = Color(red: 0.925, green: 0.953, blue: 0.973)
  static var gradient: LinearGradient {
    LinearGradient(colors: [teal, blue], startPoint: .leading, endPoint: .trailing)
  }
}

// MARK: - 纯逻辑：分级 / 评分 / 趋势 / 统计 / 归一（照安卓 db.js）

struct JKGrade { let level: String; let label: String
  var color: Color {
    switch level {
    case "good": return Color(red: 0.086, green: 0.639, blue: 0.290)
    case "warn": return Color(red: 0.910, green: 0.569, blue: 0.043)
    case "bad": return Color(red: 0.898, green: 0.282, blue: 0.302)
    default: return .gray
    }
  }
}

enum JKLogic {
  static func bmiOf(weight: Double?, heightCm: Double?) -> Double? {
    guard let w = weight, let h = heightCm, w > 0, h > 0 else { return nil }
    let m = h / 100
    return hqnRound1(w / (m * m))
  }
  static func gradeBMI(_ bmi: Double?) -> JKGrade {
    guard let bmi else { return JKGrade(level: "none", label: "—") }
    if bmi < 18.5 { return JKGrade(level: "warn", label: "偏瘦") }
    if bmi < 24 { return JKGrade(level: "good", label: "正常") }
    if bmi < 28 { return JKGrade(level: "warn", label: "超重") }
    return JKGrade(level: "bad", label: "肥胖")
  }
  static func gradeBP(sys: Double?, dia: Double?) -> JKGrade {
    guard let sys, let dia, sys > 0, dia > 0 else { return JKGrade(level: "none", label: "—") }
    if sys < 90 || dia < 60 { return JKGrade(level: "warn", label: "偏低") }
    if sys < 120 && dia < 80 { return JKGrade(level: "good", label: "正常") }
    if sys < 140 && dia < 90 { return JKGrade(level: "warn", label: "正常高值") }
    if sys < 160 && dia < 100 { return JKGrade(level: "bad", label: "1级高血压") }
    if sys < 180 && dia < 110 { return JKGrade(level: "bad", label: "2级高血压") }
    return JKGrade(level: "bad", label: "3级高血压")
  }
  static func gradeBS(value: Double?, measureType: String) -> JKGrade {
    guard let value, value > 0 else { return JKGrade(level: "none", label: "—") }
    let t = measureType.isEmpty ? "空腹" : measureType
    if t == "空腹" {
      if value < 3.9 { return JKGrade(level: "warn", label: "偏低") }
      if value <= 6.1 { return JKGrade(level: "good", label: "正常") }
      if value < 7.0 { return JKGrade(level: "warn", label: "空腹受损") }
      return JKGrade(level: "bad", label: "偏高")
    }
    if t == "餐后2h" {
      if value < 3.9 { return JKGrade(level: "warn", label: "偏低") }
      if value < 7.8 { return JKGrade(level: "good", label: "正常") }
      if value < 11.1 { return JKGrade(level: "warn", label: "偏高") }
      return JKGrade(level: "bad", label: "过高")
    }
    if value < 3.9 { return JKGrade(level: "warn", label: "偏低") }
    if value < 7.8 { return JKGrade(level: "good", label: "正常") }
    if value < 11.1 { return JKGrade(level: "warn", label: "偏高") }
    return JKGrade(level: "bad", label: "过高")
  }
  static func avg(_ arr: [Double]) -> Double? {
    let vals = arr.filter { $0.isFinite }
    guard !vals.isEmpty else { return nil }
    return hqnRound1(vals.reduce(0, +) / Double(vals.count))
  }
  static func sortedRecords(_ records: [[String: Any]], memberId: String,
                            type: String?, desc: Bool = true) -> [[String: Any]] {
    let list = records.filter {
      hqnStr($0, "memberId") == memberId && (type == nil || hqnStr($0, "type") == type)
    }
    return list.sorted {
      let ka = hqnStr($0, "date") + " " + hqnStr($0, "time")
      let kb = hqnStr($1, "date") + " " + hqnStr($1, "time")
      return desc ? ka > kb : ka < kb
    }
  }
  static func latest(_ records: [[String: Any]], memberId: String, type: String) -> [String: Any]? {
    sortedRecords(records, memberId: memberId, type: type).first
  }
  static func inRange(_ records: [[String: Any]], memberId: String, type: String,
                      days: Int) -> [[String: Any]] {
    let from = hqnDaysAgoStr(days - 1)
    return sortedRecords(records, memberId: memberId, type: type, desc: false)
      .filter { hqnStr($0, "date") >= from }
  }
  /// 健康评分 0-100（db.js healthScore 扣分表）
  static func healthScore(member: [String: Any], records: [[String: Any]])
    -> (score: Int, hasData: Bool, parts: [(String, JKGrade, String)]) {
    let mid = hqnStr(member, "id")
    let bp = latest(records, memberId: mid, type: "bp")
    let bs = latest(records, memberId: mid, type: "bs")
    let wt = latest(records, memberId: mid, type: "weight")
    var parts: [(String, JKGrade, String)] = []
    var sc = 100.0
    if let bp {
      let g = gradeBP(sys: hqnNumOrNil(bp, "systolic"), dia: hqnNumOrNil(bp, "diastolic"))
      let cut: Double = g.label == "3级高血压" ? 36
        : g.label == "2级高血压" ? 28
        : g.label == "1级高血压" ? 18
        : (g.level == "warn" ? 8 : (g.level == "bad" ? 20 : 0))
      sc -= cut
      parts.append(("血压", g, "\(Int(hqnNum(bp, "systolic")))/\(Int(hqnNum(bp, "diastolic")))"))
    }
    if let bs {
      let g = gradeBS(value: hqnNumOrNil(bs, "value"), measureType: hqnStr(bs, "measureType"))
      sc -= g.level == "bad" ? 18 : (g.level == "warn" ? 9 : 0)
      parts.append(("血糖", g, "\(hqnTrimNum(hqnNum(bs, "value"))) mmol/L"))
    }
    if let wt {
      let bmi = hqnNumOrNil(wt, "bmi")
        ?? bmiOf(weight: hqnNumOrNil(wt, "weight"), heightCm: hqnNumOrNil(member, "height"))
      let g = gradeBMI(bmi)
      sc -= g.label == "肥胖" ? 20 : (g.level == "warn" ? 9 : 0)
      parts.append(("体重", g, bmi.map { "BMI \(hqnTrimNum($0))" }
        ?? "\(hqnTrimNum(hqnNum(wt, "weight"))) kg"))
    }
    return (max(0, min(100, Int(sc.rounded()))), bp != nil || bs != nil || wt != nil, parts)
  }
  static func scoreLabel(_ s: Int) -> (String, Color) {
    if s >= 90 { return ("优秀", Color(red: 0.086, green: 0.639, blue: 0.290)) }
    if s >= 80 { return ("良好", Color(red: 0.165, green: 0.635, blue: 0.627)) }
    if s >= 60 { return ("一般", Color(red: 0.910, green: 0.569, blue: 0.043)) }
    return ("需关注", Color(red: 0.898, green: 0.282, blue: 0.302))
  }
  /// 近7天 vs 上一周（db.js trend，两段不重不漏）
  static func trend(records: [[String: Any]], memberId: String, type: String)
    -> (delta: Double?, dir: String, cur: Double?) {
    let cur = inRange(records, memberId: memberId, type: type, days: 7)
    let prevFrom = hqnDaysAgoStr(13), prevTo = hqnDaysAgoStr(7)
    let prev = sortedRecords(records, memberId: memberId, type: type, desc: false)
      .filter { hqnStr($0, "date") >= prevFrom && hqnStr($0, "date") <= prevTo }
    func key(_ list: [[String: Any]]) -> Double? {
      if list.isEmpty { return nil }
      let field = type == "bp" ? "systolic" : (type == "bs" ? "value" : "weight")
      return avg(list.compactMap { hqnNumOrNil($0, field) })
    }
    guard let a = key(cur), let b = key(prev) else { return (nil, "flat", key(cur)) }
    let d = hqnRound1(a - b)
    return (d, d > 0.4 ? "up" : (d < -0.4 ? "down" : "flat"), a)
  }
  /// 近30天服药依从性（db.js adherence）
  static func adherence(reminders: [[String: Any]], medLogs: [[String: Any]],
                        memberId: String, days: Int = 30) -> (pct: Int?, expected: Int, taken: Int) {
    let meds = reminders.filter {
      hqnStr($0, "type") == "med" && hqnBool($0, "enabled") && hqnStr($0, "memberId") == memberId
    }
    guard !meds.isEmpty else { return (nil, 0, 0) }
    var expected = 0, taken = 0
    for i in 0..<days {
      let day = Calendar.current.date(byAdding: .day, value: -i, to: Date()) ?? Date()
      let ds = hqnFmtDate(day, "yyyy-MM-dd")
      let jsDow = Calendar.current.component(.weekday, from: day) - 1 // 0=周日
      for m in meds {
        let daysArr = normalizedDays(m)
        if daysArr.contains(jsDow) {
          expected += 1
          if medLogs.contains(where: {
            hqnStr($0, "reminderId") == hqnStr(m, "id") && hqnStr($0, "date") == ds
          }) { taken += 1 }
        }
      }
    }
    return (expected > 0 ? Int((Double(taken) / Double(expected) * 100).rounded()) : nil,
            expected, taken)
  }
  /// 提醒星期双兼容读：7 按周日(0)，其余按 JS 约定
  static func normalizedDays(_ r: [String: Any]) -> [Int] {
    let raw = (r["days"] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue } ?? []
    var out: [Int] = []
    for d in raw {
      let v = d == 7 ? 0 : d
      if (0...6).contains(v) && !out.contains(v) { out.append(v) }
    }
    return out.sorted()
  }
  /// 测量项目双兼容读：bp/bs/weight -> 中文
  static func measureKindCN(_ k: String) -> String {
    switch k {
    case "bp": return "血压"
    case "bs": return "血糖"
    case "weight": return "体重"
    case "血压", "血糖", "体重": return k
    default: return k.isEmpty ? "血压" : k
    }
  }
  static func measureTypeCode(_ cn: String) -> String {
    switch cn { case "血糖": return "bs"; case "体重": return "weight"; default: return "bp" }
  }
  /// 成员慢病标签双兼容读：tags 数组 + conditions 数组/字符串合并去重
  static func memberTags(_ m: [String: Any]) -> [String] {
    var out: [String] = []
    for t in hqnStrArr(m, "tags") + hqnStrArr(m, "conditions") {
      if !out.contains(t) { out.append(t) }
    }
    return out
  }
  static func pickColor(_ i: Int) -> String { JK_COLORS[abs(i) % JK_COLORS.count] }
  static func safeColor(_ c: String, fallback: String) -> String {
    let pattern = #"^#[0-9a-fA-F]{6}$"#
    return c.range(of: pattern, options: .regularExpression) != nil ? c : fallback
  }
  static func colorFromHex(_ hex: String) -> Color {
    var s = hex.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix("#") { s = String(s.dropFirst()) }
    guard s.count == 6, let v = UInt64(s, radix: 16) else { return JKTheme.teal }
    return Color(red: Double((v >> 16) & 0xFF) / 255,
                 green: Double((v >> 8) & 0xFF) / 255,
                 blue: Double(v & 0xFF) / 255)
  }

  /// 全量归一（照 db.js normalize + sanitize + 字段口径统一，读存量双兼容、写出安卓口径）
  static func normalize(_ input: [String: Any]) -> [String: Any] {
    var s = input
    for k in ["members", "records", "reminders", "medLogs", "deleted"] where s[k] == nil {
      s[k] = [[String: Any]]()
    }
    if s["prefs"] as? [String: Any] == nil {
      s["prefs"] = ["currentMemberId": NSNull(), "seeded": false]
    }
    if s["version"] == nil { s["version"] = 1 }
    var members = hqnArr(s, "members")
    for i in members.indices {
      var m = members[i]
      if hqnStr(m, "id").isEmpty { m["id"] = "mb_" + UUID().uuidString }
      m["color"] = safeColor(hqnStr(m, "color"), fallback: pickColor(i))
      if hqnStr(m, "relation").isEmpty { m["relation"] = "本人" }
      m["gender"] = hqnStr(m, "gender") == "女" ? "女" : "男"
      let tags = memberTags(m)
      m["tags"] = tags
      m["conditions"] = tags.joined(separator: "、")
      m["age"] = hqnNumOrNil(m, "age").map { $0 as Any } ?? NSNull()
      if let age = hqnNumOrNil(m, "age"), age == 0 { m["age"] = NSNull() }
      m["height"] = hqnNumOrNil(m, "height").map { $0 as Any } ?? NSNull()
      if let h = hqnNumOrNil(m, "height"), h == 0 { m["height"] = NSNull() }
      if m["updatedAt"] == nil { m["updatedAt"] = hqnNum(m, "createdAt") }
      members[i] = m
    }
    s["members"] = members
    var records = hqnArr(s, "records")
    for i in records.indices {
      var r = records[i]
      if hqnStr(r, "id").isEmpty { r["id"] = "rc_" + UUID().uuidString }
      if !["bp", "bs", "weight"].contains(hqnStr(r, "type")) { r["type"] = "bp" }
      for k in ["systolic", "diastolic", "pulse", "value", "weight", "waist", "bmi"] where r[k] != nil {
        r[k] = hqnNumOrNil(r, k).map { $0 as Any } ?? NSNull()
      }
      if hqnStr(r, "date").isEmpty { r["date"] = hqnToday() }
      if hqnStr(r, "time").isEmpty { r["time"] = hqnNowTime() }
      if r["updatedAt"] == nil { r["updatedAt"] = hqnNum(r, "createdAt") }
      records[i] = r
    }
    // BMI 按成员当前身高重算（bmiForRecords）
    let heightById = Dictionary(members.map {
      (hqnStr($0, "id"), hqnNumOrNil($0, "height"))
    }, uniquingKeysWith: { first, _ in first })
    for i in records.indices where hqnStr(records[i], "type") == "weight" {
      let bmi = bmiOf(weight: hqnNumOrNil(records[i], "weight"),
                      heightCm: heightById[hqnStr(records[i], "memberId")] ?? nil)
      records[i]["bmi"] = bmi.map { $0 as Any } ?? NSNull()
    }
    s["records"] = records
    var reminders = hqnArr(s, "reminders")
    for i in reminders.indices {
      var r = reminders[i]
      if hqnStr(r, "id").isEmpty { r["id"] = "rm_" + UUID().uuidString }
      r["days"] = normalizedDays(r)
      if r["enabled"] == nil { r["enabled"] = true }
      if hqnStr(r, "time").range(of: #"^\d{1,2}:\d{2}$"#, options: .regularExpression) == nil {
        r["time"] = "08:00"
      }
      if hqnStr(r, "type") == "measure" {
        r["measureKind"] = measureKindCN(hqnStr(r, "measureKind"))
      }
      if r["updatedAt"] == nil { r["updatedAt"] = hqnNum(r, "createdAt") }
      reminders[i] = r
    }
    s["reminders"] = reminders
    var logs = hqnArr(s, "medLogs")
    for i in logs.indices {
      if hqnStr(logs[i], "id").isEmpty { logs[i]["id"] = "lg_" + UUID().uuidString }
      if logs[i]["updatedAt"] == nil { logs[i]["updatedAt"] = hqnNum(logs[i], "createdAt") }
    }
    s["medLogs"] = logs
    return s
  }

  /// 导出对象（照 db.js exportJson：normalize 后整包，含 prefs）
  static func exportObject(state: [String: Any]) -> [String: Any] {
    let s = normalize(state)
    return [
      "version": 1,
      "members": hqnArr(s, "members"), "records": hqnArr(s, "records"),
      "reminders": hqnArr(s, "reminders"), "medLogs": hqnArr(s, "medLogs"),
      "prefs": s["prefs"] as? [String: Any] ?? ["currentMemberId": NSNull(), "seeded": false],
    ]
  }
}

// MARK: - 健康报告单 HTML（照安卓 buildReport 口径）

enum JKReport {
  static func esc(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
      .replacingOccurrences(of: "\"", with: "&quot;")
  }
  static func num(_ v: Double?) -> String { v.map { hqnTrimNum($0) } ?? "—" }

  static func build(member: [String: Any], records: [[String: Any]],
                    type: String, days: Int) -> String? {
    let mid = hqnStr(member, "id")
    let bpList = type == "bs" ? [] : JKLogic.inRange(records, memberId: mid, type: "bp", days: days)
    let bsList = type == "bp" ? [] : JKLogic.inRange(records, memberId: mid, type: "bs", days: days)
    let wtList = type == "all" ? JKLogic.inRange(records, memberId: mid, type: "weight", days: days) : []
    guard !bpList.isEmpty || !bsList.isEmpty || !wtList.isEmpty else { return nil }
    let typeName = type == "bp" ? "血压报告" : (type == "bs" ? "血糖报告" : "综合报告")
    let from = hqnDaysAgoStr(days - 1), to = hqnToday()
    let tags = JKLogic.memberTags(member)
    var h = """
    <html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <style>body{font-family:-apple-system,'PingFang SC',sans-serif;color:#1c2733;padding:20px;line-height:1.6}
    h1{font-size:22px;margin:0}h2{font-size:16px;margin:22px 0 8px;border-left:4px solid #2AA9A0;padding-left:8px}
    table{border-collapse:collapse;width:100%;margin:8px 0}th,td{border:1px solid #dfe6ee;padding:7px 9px;font-size:13px;text-align:left}
    th{background:#f2f6fa}.sub{color:#667}.foot{margin-top:26px;font-size:12px;color:#667;border-top:1px solid #dfe6ee;padding-top:10px}
    .bar-row{display:flex;align-items:center;gap:8px;font-size:13px;margin:3px 0}.bar{flex:1;background:#eef2f7;height:12px;border-radius:6px;overflow:hidden}
    .bar i{display:block;height:100%;background:#2AA9A0}</style></head><body>
    <h1>❤ 大明家康记 · \(typeName)</h1>
    <div class="sub">\(esc(hqnStr(member, "name"))) · \(esc(hqnStr(member, "relation")))\(hqnNumOrNil(member, "age").map { " · \(Int($0))岁" } ?? "") · \(esc(hqnStr(member, "gender")))</div>
    <table><tr><td>统计周期</td><td>\(from) 至 \(to)（近 \(days) 天）</td></tr>
    <tr><td>健康状况</td><td>\(esc(tags.isEmpty ? "未标注" : tags.joined(separator: "、")))</td></tr>
    <tr><td>身高</td><td>\(hqnNumOrNil(member, "height").map { "\(hqnTrimNum($0)) cm" } ?? "未填写")</td></tr>
    <tr><td>生成时间</td><td>\(to) \(hqnNowTime())</td></tr></table>
    """
    func row4(_ name: String, _ n: Int, _ avg: Double?, _ min: Double?, _ max: Double?) -> String {
      "<tr><td>\(name)</td><td>\(n)</td><td>\(num(avg))</td><td>\(num(min))</td><td>\(num(max))</td></tr>"
    }
    // 一、统计摘要
    h += "<h2>一、统计摘要</h2><table><thead><tr><th>指标</th><th>记录数</th><th>平均</th><th>最低</th><th>最高</th></tr></thead><tbody>"
    if !bpList.isEmpty {
      let sys = bpList.compactMap { hqnNumOrNil($0, "systolic") }
      let dia = bpList.compactMap { hqnNumOrNil($0, "diastolic") }
      let pul = bpList.compactMap { hqnNumOrNil($0, "pulse") }
      h += row4("收缩压 (mmHg)", bpList.count, JKLogic.avg(sys), sys.min(), sys.max())
      h += row4("舒张压 (mmHg)", bpList.count, JKLogic.avg(dia), dia.min(), dia.max())
      h += row4("脉搏 (次/分)", pul.count, JKLogic.avg(pul), pul.min(), pul.max())
    }
    if !bsList.isEmpty {
      let vals = bsList.compactMap { hqnNumOrNil($0, "value") }
      h += row4("血糖 (mmol/L)", bsList.count, JKLogic.avg(vals), vals.min(), vals.max())
      let fasting = bsList.filter { hqnStr($0, "measureType") == "空腹" }
      let pp = bsList.filter { hqnStr($0, "measureType") == "餐后2h" }
      if !fasting.isEmpty {
        h += row4("　其中空腹", fasting.count,
                  JKLogic.avg(fasting.compactMap { hqnNumOrNil($0, "value") }), nil, nil)
      }
      if !pp.isEmpty {
        h += row4("　其中餐后2h", pp.count,
                  JKLogic.avg(pp.compactMap { hqnNumOrNil($0, "value") }), nil, nil)
      }
    }
    if !wtList.isEmpty {
      let w = wtList.compactMap { hqnNumOrNil($0, "weight") }
      let b = wtList.compactMap { hqnNumOrNil($0, "bmi") }
      let wa = wtList.compactMap { hqnNumOrNil($0, "waist") }
      h += row4("体重 (kg)", wtList.count, JKLogic.avg(w), w.min(), w.max())
      if !b.isEmpty { h += row4("BMI", b.count, JKLogic.avg(b), b.min(), b.max()) }
      if !wa.isEmpty { h += row4("腰围 (cm)", wa.count, JKLogic.avg(wa), wa.min(), wa.max()) }
    }
    h += "</tbody></table>"
    // 二、分级评估
    h += "<h2>二、分级评估</h2>"
    if !bpList.isEmpty {
      var dist: [String: Int] = [:]
      for r in bpList {
        let g = JKLogic.gradeBP(sys: hqnNumOrNil(r, "systolic"), dia: hqnNumOrNil(r, "diastolic"))
        dist[g.label, default: 0] += 1
      }
      let last = bpList[bpList.count - 1]
      let gl = JKLogic.gradeBP(sys: hqnNumOrNil(last, "systolic"), dia: hqnNumOrNil(last, "diastolic"))
      h += "<p>血压共 <b>\(bpList.count)</b> 次记录，最近一次为 <b>\(Int(hqnNum(last, "systolic")))/\(Int(hqnNum(last, "diastolic"))) mmHg</b>，评估为 <b>\(gl.label)</b>。分布："
        + dist.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value) 次" }.joined(separator: "，") + "。</p>"
      for (label, count) in dist.sorted(by: { $0.value > $1.value }) {
        let pct = Int((Double(count) / Double(bpList.count) * 100).rounded())
        h += "<div class=\"bar-row\"><span>\(label)</span><span class=\"bar\"><i style=\"width:\(pct)%\"></i></span><span>\(count) 次 · \(pct)%</span></div>"
      }
    }
    if !bsList.isEmpty {
      var dist: [String: Int] = [:]
      for r in bsList {
        let g = JKLogic.gradeBS(value: hqnNumOrNil(r, "value"), measureType: hqnStr(r, "measureType"))
        dist[g.label, default: 0] += 1
      }
      let last = bsList[bsList.count - 1]
      let gl = JKLogic.gradeBS(value: hqnNumOrNil(last, "value"), measureType: hqnStr(last, "measureType"))
      h += "<p>血糖共 <b>\(bsList.count)</b> 次记录，最近一次（\(esc(hqnStr(last, "measureType")))）为 <b>\(hqnTrimNum(hqnNum(last, "value"))) mmol/L</b>，评估为 <b>\(gl.label)</b>。分布："
        + dist.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value) 次" }.joined(separator: "，") + "。</p>"
    }
    if !wtList.isEmpty {
      let last = wtList[wtList.count - 1]
      let bmi = hqnNumOrNil(last, "bmi")
        ?? JKLogic.bmiOf(weight: hqnNumOrNil(last, "weight"), heightCm: hqnNumOrNil(member, "height"))
      let gw = JKLogic.gradeBMI(bmi)
      h += "<p>体重共 <b>\(wtList.count)</b> 次记录，最近一次 <b>\(hqnTrimNum(hqnNum(last, "weight"))) kg</b>"
        + (bmi.map { "，BMI <b>\(hqnTrimNum($0))</b>，评估为 <b>\(gw.label)</b>" }
           ?? "（未填写身高，无法计算 BMI）")
        + (hqnNumOrNil(last, "waist").map { "，腰围 \(hqnTrimNum($0)) cm" } ?? "") + "。</p>"
    }
    // 三、趋势评估
    h += "<h2>三、趋势评估</h2><ul>"
    for (t, label) in [("bp", "血压（收缩压）"), ("bs", "血糖"), ("weight", "体重")] {
      if type != "all" && t != type { continue }
      let tr = JKLogic.trend(records: records, memberId: mid, type: t)
      if let delta = tr.delta {
        let word = tr.dir == "up" ? "较上一周上升" : (tr.dir == "down" ? "较上一周下降" : "与上一周基本持平")
        h += "<li>\(label)：\(word) \(hqnTrimNum(abs(delta)))（本周均值 \(num(tr.cur))）。</li>"
      } else {
        h += "<li>\(label)：近期数据不足，暂无法比较。</li>"
      }
    }
    h += "</ul>"
    // 四、异常事件明细
    h += "<h2>四、异常事件明细</h2>"
    var abn: [(String, String, String, String)] = []
    for r in bpList {
      let g = JKLogic.gradeBP(sys: hqnNumOrNil(r, "systolic"), dia: hqnNumOrNil(r, "diastolic"))
      if g.level != "good" && g.label != "正常高值" {
        abn.append((hqnStr(r, "date") + " " + hqnStr(r, "time"), "血压",
                    "\(Int(hqnNum(r, "systolic")))/\(Int(hqnNum(r, "diastolic"))) mmHg", g.label))
      }
    }
    for r in bsList {
      let g = JKLogic.gradeBS(value: hqnNumOrNil(r, "value"), measureType: hqnStr(r, "measureType"))
      if g.level != "good" {
        abn.append((hqnStr(r, "date") + " " + hqnStr(r, "time"),
                    "血糖(\(hqnStr(r, "measureType")))",
                    "\(hqnTrimNum(hqnNum(r, "value"))) mmol/L", g.label))
      }
    }
    for r in wtList {
      let bmi = hqnNumOrNil(r, "bmi")
        ?? JKLogic.bmiOf(weight: hqnNumOrNil(r, "weight"), heightCm: hqnNumOrNil(member, "height"))
      let g = JKLogic.gradeBMI(bmi)
      if g.level != "good" {
        abn.append((hqnStr(r, "date") + " " + hqnStr(r, "time"), "体重",
                    "\(hqnTrimNum(hqnNum(r, "weight"))) kg / BMI \(num(bmi))", g.label))
      }
    }
    if abn.isEmpty {
      h += "<p>本周期内未发现明显异常记录，请继续保持。</p>"
    } else {
      h += "<table><thead><tr><th>时间</th><th>项目</th><th>数值</th><th>评估</th></tr></thead><tbody>"
      // 异常按时间排序后再取最近 40（原先按血压/血糖/体重分组拼，最近口径不对）
      for a in abn.sorted(by: { $0.0 < $1.0 }).suffix(40) {
        h += "<tr><td>\(esc(a.0))</td><td>\(esc(a.1))</td><td>\(esc(a.2))</td><td>\(esc(a.3))</td></tr>"
      }
      h += "</tbody></table>"
      if abn.count > 40 {
        h += "<p class=\"sub\">仅列出最近 40 条异常记录，共 \(abn.count) 条。</p>"
      }
    }
    // 五、健康处方建议（照安卓 advice）
    h += "<h2>五、个性化健康处方</h2><ul>"
    for a in advice(member: member, bpList: bpList, bsList: bsList, wtList: wtList) {
      h += "<li>\(a)</li>"
    }
    h += "</ul>"
    h += """
    <div class="foot"><p><b>数据来源</b>：本机记录，共 \(bpList.count + bsList.count + wtList.count) 条，未上传任何服务器。</p>
    <p><b>医学声明</b>：本报告的分析结论均为健康管理参考，不构成医疗诊断。用药方案调整必须遵医嘱。</p>
    <p>大明家康记（总部内嵌版 v\(JK_VERSION)，与安卓/网页 v1.09 分开标注） · 生成于 \(to) \(hqnNowTime())</p></div>
    </body></html>
    """
    return h
  }

  static func advice(member: [String: Any], bpList: [[String: Any]],
                     bsList: [[String: Any]], wtList: [[String: Any]]) -> [String] {
    var out: [String] = []
    let tags = JKLogic.memberTags(member).joined(separator: "、")
    if !bpList.isEmpty {
      let sysAvg = JKLogic.avg(bpList.compactMap { hqnNumOrNil($0, "systolic") }) ?? 0
      let diaAvg = JKLogic.avg(bpList.compactMap { hqnNumOrNil($0, "diastolic") }) ?? 0
      let sysMax = bpList.compactMap { hqnNumOrNil($0, "systolic") }.max() ?? 0
      let diaMax = bpList.compactMap { hqnNumOrNil($0, "diastolic") }.max() ?? 0
      if sysAvg >= 140 || diaAvg >= 90 {
        out.append("血压平均处于高血压区间，建议<b>每天固定时间测量并记录</b>，低盐饮食（每日食盐 &lt; 5 g），限制饮酒、规律作息，尽快到心内科评估是否需要调整用药。")
      } else if sysAvg >= 130 || diaAvg >= 85 {
        out.append("血压处于正常高值区，建议坚持<b>限盐、控制体重、每周 150 分钟中等强度运动</b>，并保持每日早晚两次测量。")
      } else {
        out.append("血压控制良好，请继续保持规律作息与低盐饮食，坚持每日测量以掌握波动情况。")
      }
      if sysMax >= 180 || diaMax >= 110 {
        out.append("监测中出现过 3 级高血压读数（\(Int(sysMax))/\(Int(diaMax))），如伴头痛、胸闷、视物模糊等症状，请<b>立即就医</b>。")
      }
    }
    if !bsList.isEmpty {
      let fasting = bsList.filter { hqnStr($0, "measureType") == "空腹" }
      let pp = bsList.filter { hqnStr($0, "measureType") == "餐后2h" }
      let fa = JKLogic.avg(fasting.compactMap { hqnNumOrNil($0, "value") })
      let pa = JKLogic.avg(pp.compactMap { hqnNumOrNil($0, "value") })
      if let fa, fa >= 7.0 {
        out.append("空腹血糖平均 \(hqnTrimNum(fa)) mmol/L 偏高，建议<b>控制主食总量、粗细搭配</b>，餐后适度活动 20–30 分钟，并复诊评估降糖方案。")
      } else if let fa, fa > 6.1 {
        out.append("空腹血糖处于受损区间（平均 \(hqnTrimNum(fa))），建议减少精制碳水、增加蔬菜与优质蛋白，定期复查。")
      }
      if let pa, pa >= 11.1 {
        out.append("餐后 2h 血糖平均 \(hqnTrimNum(pa)) mmol/L 明显偏高，需重点关注餐后血糖管理并遵医嘱调整用药。")
      }
      if let fa, fa < 3.9 {
        out.append("存在空腹低血糖读数，注意按时进食、避免空腹运动，随身携带糖果应急。")
      }
    }
    if !wtList.isEmpty {
      let bmiAvg = JKLogic.avg(wtList.compactMap { hqnNumOrNil($0, "bmi") })
      let waistAvg = JKLogic.avg(wtList.compactMap { hqnNumOrNil($0, "waist") })
      if let bmiAvg, bmiAvg >= 28 {
        out.append("BMI 平均 \(hqnTrimNum(bmiAvg))，属肥胖，建议在医生或营养师指导下<b>减重 5%–10%</b>，可显著改善血压与血糖。")
      } else if let bmiAvg, bmiAvg >= 24 {
        out.append("BMI 平均 \(hqnTrimNum(bmiAvg))，属超重，建议控制总热量、增加有氧运动，目标 BMI 控制在 18.5–23.9。")
      }
      if let waistAvg, hqnStr(member, "gender") == "女", waistAvg >= 85 {
        out.append("腰围平均 \(hqnTrimNum(waistAvg)) cm，提示中心性肥胖，建议加强腹部与全身有氧运动。")
      }
      if let waistAvg, hqnStr(member, "gender") != "女", waistAvg >= 90 {
        out.append("腰围平均 \(hqnTrimNum(waistAvg)) cm，提示中心性肥胖，建议加强腹部与全身有氧运动。")
      }
    }
    if !tags.isEmpty {
      out.append("已标注健康状况：\(esc(tags))，请按专科医嘱<b>定期复诊</b>，不要自行停药或改药。")
    }
    out.append("建议保持每日固定时段测量并录入，数据越连续，趋势判断与就诊参考价值越高；若出现明显不适请及时就医。")
    return out
  }
}

// MARK: - 家康记页面（首页/数据/提醒/报告/我的，照安卓五页签）

struct HQJiaKangPage: View {
  private let fileName = "jk-native.json"
  private let syncStateFile = "jk-sync-state.json"
  private let backupFile = "jk-backup-before-sync.json"
  private let importBackupFile = "jk-backup-before-import.json"
  private let defaultEndpoint = "https://daming-jk-sync.ijw90000.workers.dev"

  // 模块皮肤影子色/组件：本页内 HQ_*/HQN* 一律走青蓝白卡，不再继承总部深蓝金
  private var HQ_TEXT: Color { JKTheme.text }
  private var HQ_GOLD: Color { JKTheme.teal }
  private var HQ_ACCENT: Color { JKTheme.blue }
  private var HQ_CARD: Color { JKTheme.card }

  private func HQNCard<Content: View>(
    @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 10) { content() }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(14)
      .background(JKTheme.card)
      .cornerRadius(16)
      .overlay(RoundedRectangle(cornerRadius: 16).stroke(JKTheme.border, lineWidth: 1))
      .shadow(color: Color.black.opacity(0.05), radius: 6, x: 0, y: 2)
  }
  private func HQNTitle(t: String) -> some View {
    Text(t).font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(JKTheme.text)
  }
  private func hqnSmall(_ text: String) -> some View {
    Text(text).font(.system(size: 12 * HQ_FS())).foregroundColor(JKTheme.muted)
  }
  private func HQNBtn(title: String, filled: Bool = true,
                      action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title)
        .font(.system(size: 13 * HQ_FS(), weight: .semibold))
        .foregroundColor(filled ? .white : JKTheme.blue)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(filled ? AnyShapeStyle(JKTheme.gradient)
                    : AnyShapeStyle(JKTheme.chipBg))
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12)
          .stroke(filled ? Color.clear : JKTheme.blue.opacity(0.45), lineWidth: 1))
    }
  }
  private func HQNField(title: String, text: Binding<String>) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.system(size: 12 * HQ_FS())).foregroundColor(JKTheme.muted)
      TextField(title, text: text)
        .font(.system(size: 15 * HQ_FS())).foregroundColor(JKTheme.text)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(JKTheme.chipBg).cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(JKTheme.border, lineWidth: 1))
    }
  }
  private func HQNWeekdayPicker(days: Binding<[Int]>) -> some View {
    // JS 约定 0=周日；展示周一到周日
    let order: [(Int, String)] = [(1, "一"), (2, "二"), (3, "三"), (4, "四"),
                                  (5, "五"), (6, "六"), (0, "日")]
    return VStack(alignment: .leading, spacing: 6) {
      Text("星期").font(.system(size: 12 * HQ_FS())).foregroundColor(JKTheme.muted)
      HStack(spacing: 6) {
        ForEach(order, id: \.0) { pair in
          let on = days.wrappedValue.contains(pair.0)
          Button {
            if on { days.wrappedValue.removeAll { $0 == pair.0 } }
            else { days.wrappedValue = (days.wrappedValue + [pair.0]).sorted() }
          } label: {
            Text(pair.1)
              .font(.system(size: 13 * HQ_FS(), weight: on ? .bold : .regular))
              .foregroundColor(on ? .white : JKTheme.text)
              .frame(maxWidth: .infinity).padding(.vertical, 8)
              .background(on ? AnyShapeStyle(JKTheme.gradient)
                          : AnyShapeStyle(JKTheme.chipBg))
              .cornerRadius(10)
          }
        }
      }
    }
  }

  @State private var state: [String: Any] = [:]
  @State private var loaded = false
  @State private var tab = 0 // 0首页 1数据 2提醒 3报告 4我的
  @State private var selectedMemberId = ""
  @State private var msg = ""
  @Environment(\.scenePhase) private var scenePhase

  // 同步
  @State private var syncKey = HQKeychain.get("jk-sync-key")
  @State private var syncEnabled = false
  @State private var endpointText = ""
  @State private var syncing = false
  @State private var syncMsg = ""
  @State private var conflictCount = 0
  @State private var serverSeqText = ""
  @State private var lastSyncAt: Int64 = 0
  @State private var debounceToken = 0
  @State private var pendingResync = false
  @State private var showSyncLog = false
  @State private var hasFirstBackup = false

  // 成员表单
  @State private var showMemberSheet = false
  @State private var editingMemberId = ""
  @State private var mName = ""; @State private var mRelation = "本人"; @State private var mAge = ""
  @State private var mGender = "男"; @State private var mTags: [String] = []
  @State private var mHeight = ""; @State private var mNote = ""
  @State private var deleteMemberConfirmId = ""

  // 记录表单/详情
  @State private var showRecordSheet = false
  @State private var editingRecordId = ""
  @State private var rType = "bp"; @State private var rDateTime = Date()
  @State private var rSystolic = ""; @State private var rDiastolic = ""; @State private var rPulse = ""
  @State private var rValue = ""; @State private var rMeasureType = "空腹"
  @State private var rWeight = ""; @State private var rWaist = ""; @State private var rNote = ""
  @State private var deleteRecordConfirmId = ""
  @State private var deleteReminderConfirmId = ""
  @State private var notifMsg = ""
  @State private var sheetMsg = ""  // 表单校验提示必须显示在 sheet 内，写父页 msg 会被弹窗遮住像哑火
  @State private var notifTruncated = false
  @State private var pathMonitor: NWPathMonitor? = nil
  @State private var showRestoreFirstConfirm = false
  @State private var showRestoreImportConfirm = false
  @State private var hasImportBackup = false

  // 数据页
  @State private var dataType = "bp"
  @State private var dataRange = 30
  @State private var chartSel: Int? = nil

  // 提醒表单
  @State private var showReminderSheet = false
  @State private var editingReminderId = ""
  @State private var rmType = "med"; @State private var rmTitle = ""
  @State private var rmTimeDate = Date()
  @State private var rmMedicine = ""; @State private var rmDosage = ""
  @State private var rmMeasureKind = "血压"
  @State private var rmDays: [Int] = [0, 1, 2, 3, 4, 5, 6]

  // 报告
  @State private var rptType = "bp"
  @State private var rptRange = 30
  @State private var rptMemberId = ""
  @State private var reportHTML = ""
  @State private var reportFilesOK = false
  @State private var reportFileURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("jiakangji-report.html")
  @State private var reportPDFURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("jiakangji-report.pdf")

  // 我的：导出导入/清空/演示/关于
  @State private var exportURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("jiakangji-backup.json")
  @State private var showImporter = false
  @State private var pendingImport: Data? = nil
  @State private var pendingImportPlain = false  // 旧明文备份导入警告
  @State private var showImportConfirm = false
  // 加密信封导出 / 明文导出确认 / 加密导入密码 / 报告明文确认
  @State private var showExportPasswordSheet = false
  @State private var exportPassword = ""; @State private var exportPassword2 = ""
  @State private var pendingPlainExport = ""  // json-plain
  @State private var showPlainExportConfirm = false
  @State private var pendingEnvelope: Data? = nil
  @State private var importPassword = ""
  @State private var showImportPasswordSheet = false
  @State private var pendingReportExport = ""  // pdf/html
  @State private var showReportPlainConfirm = false
  @State private var conflictCopyStamp = 0  // 冲突副本列表刷新键
  @State private var showClearConfirm = false
  @State private var showDemoConfirm = false
  @State private var updateMsg = ""

  private var members: [[String: Any]] { hqnArr(state, "members") }
  private var records: [[String: Any]] { hqnArr(state, "records") }
  private var reminders: [[String: Any]] { hqnArr(state, "reminders") }
  private var medLogs: [[String: Any]] { hqnArr(state, "medLogs") }
  private var currentMember: [String: Any]? {
    members.first { hqnStr($0, "id") == selectedMemberId } ?? members.first
  }
  private func memberRecords(type: String? = nil) -> [[String: Any]] {
    guard let m = currentMember else { return [] }
    return JKLogic.sortedRecords(records, memberId: hqnStr(m, "id"), type: type)
  }
  private func memberReminders(_ memberId: String? = nil) -> [[String: Any]] {
    let mid = memberId ?? currentMember.map { hqnStr($0, "id") } ?? ""
    return reminders.filter { hqnStr($0, "memberId") == mid }
      .sorted { hqnStr($0, "time") < hqnStr($1, "time") }
  }
  private var todayReminders: [[String: Any]] {
    let jsDow = Calendar.current.component(.weekday, from: Date()) - 1
    return memberReminders().filter {
      hqnBool($0, "enabled") && JKLogic.normalizedDays($0).contains(jsDow)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      topBar
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 14) {
          if !msg.isEmpty {
            Text(msg).font(.system(size: 13 * HQ_FS()))
              .foregroundColor(JKTheme.text)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(12).background(JKTheme.chipBg).cornerRadius(12)
          }
          if currentMember == nil && tab != 4 {
            HQNCard {
              hqnSmall("还没有成员，先点右上角铃铛旁的成员菜单新增成员，或到「我的」填同步口令拉安卓端数据。")
              HQNBtn(title: "＋ 新增成员") { openNewMember() }
            }
          } else {
            switch tab {
            case 1: dataPage
            case 2: remindPage
            case 3: reportPage
            case 4: mePage
            default: homePage
            }
          }
        }
        .padding(16)
      }
      bottomBar
    }
    .background(JKTheme.bg.ignoresSafeArea())
    .onAppear { loadOnce() }
    .onChange(of: scenePhase) { phase in
      if phase == .active && loaded { scheduleAutoSync(delay: 1) }
    }
    .sheet(isPresented: $showMemberSheet) { memberSheet.background(JKTheme.bg) }
    .sheet(isPresented: $showRecordSheet) { recordSheet.background(JKTheme.bg) }
    .sheet(isPresented: $showReminderSheet) { reminderSheet.background(JKTheme.bg) }
    .sheet(isPresented: $showSyncLog) { syncLogSheet.background(JKTheme.bg) }
    .sheet(isPresented: $showExportPasswordSheet) {
      exportPasswordSheet.background(JKTheme.bg)
    }
    .sheet(isPresented: $showImportPasswordSheet) {
      importPasswordSheet.background(JKTheme.bg)
    }
    .alert("明文导出确认", isPresented: $showPlainExportConfirm) {
      Button("取消", role: .cancel) { pendingPlainExport = "" }
      Button("确认明文导出", role: .destructive) { doPlainExport() }
    } message: {
      Text("这份 JSON 是明文（未加密），任何拿到文件的人都能直接读到全部健康记录。只发给可信的人/邮箱。整库备份建议用默认的加密备份。确定继续？")
    }
    .sheet(isPresented: Binding(get: { !reportHTML.isEmpty },
                                 set: { if !$0 { reportHTML = "" } })) {
      reportSheet
    }
    .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json],
                  allowsMultipleSelection: false) { result in
      switch result {
      case .success(let urls):
        guard let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if scoped { url.stopAccessingSecurityScopedResource() }
        if let data, !data.isEmpty {
          // 等 fileImporter 退完再弹确认 alert，同 tick 双呈现必丢一个
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            if DMEnvelope.isEnvelope(data) {
              pendingEnvelope = data
              importPassword = ""; sheetMsg = ""
              showImportPasswordSheet = true
            } else {
              pendingImport = data
              pendingImportPlain = true
              showImportConfirm = true
            }
          }
        } else { msg = "导入失败：读不到所选文件" }
      case .failure(let e):
        msg = "导入取消/失败：\(e.localizedDescription)"
      }
    }
    .alert("导入备份将覆盖", isPresented: $showImportConfirm) {
      Button("取消", role: .cancel) { pendingImport = nil; pendingImportPlain = false }
      Button("确认覆盖导入", role: .destructive) { doImport() }
    } message: {
      Text((pendingImportPlain
              ? "⚠️ 这是旧明文备份（未加密），任何拿到文件的人都能读；导入后建议重新导出一份加密备份。\n"
              : "🔒 加密信封已解密。\n")
        + (syncEnabled
        ? "导入会用备份文件覆盖本机全部成员/记录/提醒/打卡；云同步开着，导入后还会与云端合并，云端有而备份里没有的数据可能回来。导入前会自动留一份本机备份。确定继续？"
        : "导入会用备份文件覆盖当前家康记全部成员/记录/提醒/打卡。导入前会自动留一份本机备份，可在数据管理里恢复。确定继续？"))
    }
    .alert("清空全部数据？", isPresented: $showClearConfirm) {
      Button("取消", role: .cancel) {}
      Button("确认清空", role: .destructive) { clearAll() }
    } message: {
      Text("清空本机全部成员与健康记录（不记墓碑，云端数据仍可同步恢复）。建议先导出备份。")
    }
    .alert("载入演示数据？", isPresented: $showDemoConfirm) {
      Button("取消", role: .cancel) {}
      Button("载入演示", role: .destructive) { seedDemo() }
    } message: {
      Text("将清空当前数据并载入一份 30 天演示数据（张建国一家），随时可一键清空。")
    }
    .alert("恢复首次同步前数据？", isPresented: $showRestoreFirstConfirm) {
      Button("取消", role: .cancel) {}
      Button("确认恢复", role: .destructive) { restoreFirstBackup() }
    } message: {
      Text("会用首次同步前的备份覆盖当前全部成员/记录/提醒/打卡，同步基线作废、下次同步重新合并。确定继续？")
    }
    .alert("恢复导入前备份？", isPresented: $showRestoreImportConfirm) {
      Button("取消", role: .cancel) {}
      Button("确认恢复", role: .destructive) { restoreImportBackup() }
    } message: {
      Text("会用上次导入前自动留的本机备份覆盖当前全部数据。确定继续？")
    }
    .alert("删除成员？", isPresented: Binding(
      get: { !deleteMemberConfirmId.isEmpty },
      set: { if !$0 { deleteMemberConfirmId = "" } })) {
      Button("取消", role: .cancel) { deleteMemberConfirmId = "" }
      Button("确认删除", role: .destructive) { deleteMember(deleteMemberConfirmId) }
    } message: {
      Text("删除该成员及其全部记录/提醒/打卡，并同步删除到其他设备。")
    }
    .alert("删除这条记录？", isPresented: Binding(
      get: { !deleteRecordConfirmId.isEmpty },
      set: { if !$0 { deleteRecordConfirmId = "" } })) {
      Button("取消", role: .cancel) { deleteRecordConfirmId = "" }
      Button("确认删除", role: .destructive) {
        deleteRecord(deleteRecordConfirmId); deleteRecordConfirmId = ""
      }
    } message: {
      Text("删除后会同步到其他设备，不能恢复。")
    }
    .alert("删除这条提醒？", isPresented: Binding(
      get: { !deleteReminderConfirmId.isEmpty },
      set: { if !$0 { deleteReminderConfirmId = "" } })) {
      Button("取消", role: .cancel) { deleteReminderConfirmId = "" }
      Button("确认删除", role: .destructive) {
        deleteReminder(deleteReminderConfirmId); deleteReminderConfirmId = ""
      }
    } message: {
      Text("提醒及其打卡记录会一并删除，并同步到其他设备。")
    }
  }

  // MARK: 顶栏（青蓝渐变：头像首字圆 / 名字下拉 / 年龄病症行 / 铃铛）
  private var topBar: some View {
    HStack(spacing: 10) {
      if let m = currentMember {
        Text(String(hqnStr(m, "name").prefix(1)))
          .font(.system(size: 17 * HQ_FS(), weight: .bold)).foregroundColor(.white)
          .frame(width: 44, height: 44)
          .background(JKLogic.colorFromHex(
            JKLogic.safeColor(hqnStr(m, "color"), fallback: JKLogic.pickColor(0))))
          .clipShape(Circle())
          .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 2))
        Menu {
          ForEach(hqnItems(members)) { item in
            Button {
              selectMember(item.id)
            } label: {
              Text((hqnStr(m, "id") == item.id ? "✓ " : "") + hqnStr(item.d, "name")
                + "（" + hqnStr(item.d, "relation") + "）")
            }
          }
          Divider()
          Button("＋ 新增成员") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { openNewMember() }
          }
          Button("编辑当前成员") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { openEditMember(m) }
          }
        } label: {
          VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
              Text(hqnStr(m, "name"))
                .font(.system(size: 17 * HQ_FS(), weight: .bold)).foregroundColor(.white)
              Image(systemName: "chevron.down")
                .font(.system(size: 11 * HQ_FS(), weight: .bold))
                .foregroundColor(.white.opacity(0.9))
            }
            let sub = [hqnStr(m, "relation"),
                       hqnNumOrNil(m, "age").map { "\(Int($0))岁" } ?? "",
                       JKLogic.memberTags(m).joined(separator: "、")]
              .filter { !$0.isEmpty }.joined(separator: " · ")
            if !sub.isEmpty {
              Text(sub).font(.system(size: 11 * HQ_FS()))
                .foregroundColor(.white.opacity(0.88)).lineLimit(1)
            }
          }
        }
      } else {
        VStack(alignment: .leading, spacing: 1) {
          Text("家康记").font(.system(size: 17 * HQ_FS(), weight: .bold))
            .foregroundColor(.white)
          Text("还没有成员").font(.system(size: 11 * HQ_FS()))
            .foregroundColor(.white.opacity(0.88))
        }
        Button("＋ 新增成员") { openNewMember() }
          .font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(.white)
          .padding(.horizontal, 12).padding(.vertical, 7)
          .background(Color.white.opacity(0.22)).cornerRadius(999)
      }
      Spacer()
      Button { tab = 2 } label: {
        ZStack(alignment: .topTrailing) {
          Image(systemName: "bell.fill")
            .font(.system(size: 19 * HQ_FS())).foregroundColor(.white)
            .frame(width: 40, height: 40)
          let pendingCount = todayReminders.filter { r in
            !(hqnStr(r, "type") == "med" && medLogs.contains {
              hqnStr($0, "reminderId") == hqnStr(r, "id") && hqnStr($0, "date") == hqnToday()
            })
          }.count
          if pendingCount > 0 {
            Text("\(pendingCount)")
              .font(.system(size: 10 * HQ_FS(), weight: .bold)).foregroundColor(.white)
              .padding(.horizontal, 5).padding(.vertical, 1)
              .background(Color.red).cornerRadius(999)
          }
        }
      }
    }
    .padding(.horizontal, 16).padding(.vertical, 12)
    .background(JKTheme.gradient)
  }

  // MARK: 底栏六位（首页 / 数据 / 中间大＋ / 提醒 / 报告 / 我的）
  private var bottomBar: some View {
    HStack(spacing: 0) {
      bottomItem(tab: 0, title: "首页", icon: "house.fill")
      bottomItem(tab: 1, title: "数据", icon: "chart.line.uptrend.xyaxis")
      Button { openNewRecord(type: "bp") } label: {
        Image(systemName: "plus")
          .font(.system(size: 24 * HQ_FS(), weight: .bold)).foregroundColor(.white)
          .frame(width: 54, height: 54)
          .background(JKTheme.gradient).clipShape(Circle())
          .overlay(Circle().stroke(Color.white, lineWidth: 3))
          .shadow(color: JKTheme.blue.opacity(0.4), radius: 8, x: 0, y: 3)
          .offset(y: -12)
      }
      .frame(maxWidth: .infinity)
      .disabled(currentMember == nil)
      .opacity(currentMember == nil ? 0.45 : 1)
      bottomItem(tab: 2, title: "提醒", icon: "bell.fill")
      bottomItem(tab: 3, title: "报告", icon: "doc.text.fill")
      bottomItem(tab: 4, title: "我的", icon: "person.fill")
    }
    .padding(.horizontal, 6).padding(.top, 8).padding(.bottom, 6)
    .background(JKTheme.card)
    .overlay(alignment: .top) {
      Rectangle().fill(JKTheme.border).frame(height: 1)
    }
  }
  private func bottomItem(tab target: Int, title: String, icon: String) -> some View {
    Button { tab = target } label: {
      VStack(spacing: 2) {
        Image(systemName: icon).font(.system(size: 19 * HQ_FS()))
        Text(title).font(.system(size: 11 * HQ_FS(),
                                 weight: tab == target ? .bold : .regular))
      }
      .foregroundColor(tab == target ? JKTheme.blue : JKTheme.muted)
      .frame(maxWidth: .infinity).padding(.vertical, 4)
    }
  }

  // MARK: 家庭档案（「我的」页首区：添加 / 成员卡当前徽章·记录数·病症标签）
  private var familyArchiveSection: some View {
    HQNCard {
      HStack {
        HQNTitle(t: "👨‍👩‍👧 家庭档案")
        Spacer()
        HQNBtn(title: "＋ 添加成员", filled: false) { openNewMember() }
      }
      if members.isEmpty {
        hqnSmall("暂无成员，点「添加成员」建立家庭档案。")
      } else {
        ForEach(hqnItems(members)) { item in
          let isSel = currentMember.map { hqnStr($0, "id") } == item.id
          let recCount = records.filter { hqnStr($0, "memberId") == item.id }.count
          let tags = JKLogic.memberTags(item.d)
          VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
              Text(String(hqnStr(item.d, "name").prefix(1)))
                .font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(.white)
                .frame(width: 42, height: 42)
                .background(JKLogic.colorFromHex(
                  JKLogic.safeColor(hqnStr(item.d, "color"), fallback: JKLogic.pickColor(0))))
                .clipShape(Circle())
              VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                  Text(hqnStr(item.d, "name"))
                    .font(.system(size: 15 * HQ_FS(), weight: .semibold))
                    .foregroundColor(JKTheme.text)
                  if isSel {
                    Text("当前")
                      .font(.system(size: 10 * HQ_FS(), weight: .bold))
                      .foregroundColor(.white)
                      .padding(.horizontal, 7).padding(.vertical, 2)
                      .background(JKTheme.gradient).cornerRadius(999)
                  }
                }
                let info = [hqnStr(item.d, "relation"), hqnStr(item.d, "gender"),
                            hqnNumOrNil(item.d, "age").map { "\(Int($0))岁" } ?? "",
                            hqnNumOrNil(item.d, "height")
                              .map { "身高\(hqnTrimNum($0))cm" } ?? "",
                            "记录 \(recCount) 条"]
                  .filter { !$0.isEmpty }.joined(separator: " · ")
                hqnSmall(info)
              }
              Spacer()
              if !isSel {
                HQNBtn(title: "切换", filled: false) { selectMember(item.id) }
              }
            }
            if !tags.isEmpty {
              HStack(spacing: 6) {
                ForEach(tags, id: \.self) { tag in
                  Text(tag).font(.system(size: 11 * HQ_FS(), weight: .semibold))
                    .foregroundColor(JKTheme.blue)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(JKTheme.chipBg).cornerRadius(999)
                }
              }
            }
            if !hqnStr(item.d, "note").isEmpty { hqnSmall(hqnStr(item.d, "note")) }
            HStack(spacing: 10) {
              HQNBtn(title: "编辑成员", filled: false) { openEditMember(item.d) }
              HQNBtn(title: "删除成员", filled: false) {
                deleteMemberConfirmId = item.id
              }
            }
          }
          Divider().background(JKTheme.border)
        }
      }
    }
  }

  // MARK: 首页（评分 + 最新指标卡 + 今日待办 + 近7天趋势）
  private var homePage: some View {
    guard let m = currentMember else { return AnyView(EmptyView()) }
    let score = JKLogic.healthScore(member: m, records: records)
    let (scoreText, scoreColor) = JKLogic.scoreLabel(score.score)
    let bp = JKLogic.latest(records, memberId: hqnStr(m, "id"), type: "bp")
    let bs = JKLogic.latest(records, memberId: hqnStr(m, "id"), type: "bs")
    let wt = JKLogic.latest(records, memberId: hqnStr(m, "id"), type: "weight")
    return AnyView(LazyVStack(alignment: .leading, spacing: 14) {
      HQNCard {
        HStack(spacing: 16) {
          ZStack {
            Circle().stroke(JKTheme.chipBg, lineWidth: 8)
            Circle().trim(from: 0, to: CGFloat(score.score) / 100)
              .stroke(scoreColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
              .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
              Text("\(score.score)").font(.system(size: 26 * HQ_FS(), weight: .bold))
                .foregroundColor(HQ_TEXT)
              Text("健康评分").font(.system(size: 10 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.6))
            }
          }.frame(width: 96, height: 96)
          VStack(alignment: .leading, spacing: 6) {
            Text("健康评分 \(scoreText)")
              .font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(scoreColor)
            hqnSmall(score.hasData ? "基于最近一次血压 / 血糖 / 体重综合评估"
              : "记录一次血压、血糖或体重即可生成评分")
            ForEach(Array(score.parts.enumerated()), id: \.offset) { pair in
              HStack(spacing: 6) {
                Text(pair.element.0).font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT)
                Text(pair.element.2).font(.system(size: 12 * HQ_FS(), weight: .semibold))
                  .foregroundColor(HQ_TEXT)
                gradeTag(pair.element.1)
              }
            }
          }
          Spacer()
        }
      }
      // 三项最新指标卡，点卡跳数据页
      HStack(spacing: 10) {
        latestCard(title: "🩸 血压", type: "bp",
                   value: bp.map { "\(Int(hqnNum($0, "systolic")))/\(Int(hqnNum($0, "diastolic")))" } ?? "—",
                   sub: bp.map { "脉搏 \(Int(hqnNum($0, "pulse"))) · \(hqnStr($0, "date"))" } ?? "暂无记录",
                   grade: bp.map { JKLogic.gradeBP(sys: hqnNumOrNil($0, "systolic"),
                                                   dia: hqnNumOrNil($0, "diastolic")) })
        latestCard(title: "🍬 血糖", type: "bs",
                   value: bs.map { hqnTrimNum(hqnNum($0, "value")) } ?? "—",
                   sub: bs.map { "\(hqnStr($0, "measureType")) · \(hqnStr($0, "date"))" } ?? "暂无记录",
                   grade: bs.map { JKLogic.gradeBS(value: hqnNumOrNil($0, "value"),
                                                   measureType: hqnStr($0, "measureType")) })
        latestCard(title: "⚖️ 体重", type: "weight",
                   value: wt.map { hqnTrimNum(hqnNum($0, "weight")) + " kg" } ?? "—",
                   sub: wt.map {
                     let bmi = hqnNumOrNil($0, "bmi")
                       ?? JKLogic.bmiOf(weight: hqnNumOrNil($0, "weight"),
                                        heightCm: hqnNumOrNil(m, "height"))
                     return (bmi.map { "BMI \(hqnTrimNum($0)) · " } ?? "") + hqnStr($0, "date")
                   } ?? "暂无记录",
                   grade: wt.map {
                     JKLogic.gradeBMI(hqnNumOrNil($0, "bmi")
                       ?? JKLogic.bmiOf(weight: hqnNumOrNil($0, "weight"),
                                        heightCm: hqnNumOrNil(m, "height")))
                   })
      }
      anomalySummaryCard(m)
      todayTodoCard(title: "📋 今日待办")
      HQNCard {
        HStack {
          HQNTitle(t: "📈 近 7 天趋势")
          Spacer()
          HQNBtn(title: "查看数据", filled: false) { tab = 1 }
        }
        hqnSmall("最近 7 天均值 vs 上一周")
        // 血压收缩压+舒张压都比，不只比收缩压
        trendRow(label: "血压（收缩压）", memberId: hqnStr(m, "id"),
                 type: "bp", field: "systolic")
        trendRow(label: "血压（舒张压）", memberId: hqnStr(m, "id"),
                 type: "bp", field: "diastolic")
        trendRow(label: "血糖", memberId: hqnStr(m, "id"), type: "bs", field: "value")
        trendRow(label: "体重", memberId: hqnStr(m, "id"), type: "weight", field: "weight")
      }
    })
  }

  /// 近7天 vs 上一周单字段趋势行；涨=橙红、降=绿、平=灰（不再一律橙）
  private func trendRow(label: String, memberId: String,
                        type: String, field: String) -> some View {
    let cur = JKLogic.inRange(records, memberId: memberId, type: type, days: 7)
    let prevFrom = hqnDaysAgoStr(13), prevTo = hqnDaysAgoStr(7)
    let prev = JKLogic.sortedRecords(records, memberId: memberId, type: type, desc: false)
      .filter { hqnStr($0, "date") >= prevFrom && hqnStr($0, "date") <= prevTo }
    let curAvg = JKLogic.avg(cur.compactMap { hqnNumOrNil($0, field) })
    let prevAvg = JKLogic.avg(prev.compactMap { hqnNumOrNil($0, field) })
    return HStack(spacing: 8) {
      Text(label).font(.system(size: 13 * HQ_FS())).foregroundColor(HQ_TEXT)
      Spacer()
      if let curAvg, let prevAvg {
        let delta = hqnRound1(curAvg - prevAvg)
        let dir = delta > 0.4 ? "up" : (delta < -0.4 ? "down" : "flat")
        Text((dir == "up" ? "↑ " : (dir == "down" ? "↓ " : "→ "))
          + hqnTrimNum(abs(delta)) + "（本周均值 \(hqnTrimNum(curAvg))）")
          .font(.system(size: 13 * HQ_FS(), weight: .semibold))
          .foregroundColor(dir == "up" ? Color(red: 0.898, green: 0.282, blue: 0.302)
            : (dir == "down" ? Color(red: 0.086, green: 0.639, blue: 0.290)
               : JKTheme.muted))
          .padding(.horizontal, 8).padding(.vertical, 3)
          .background((dir == "up" ? Color.red : (dir == "down" ? Color.green : Color.gray))
            .opacity(0.12)).cornerRadius(999)
      } else if let curAvg {
        hqnSmall("本周均值 \(hqnTrimNum(curAvg))，上周数据不足")
      } else {
        hqnSmall("数据不足")
      }
    }
  }

  private func gradeTag(_ g: JKGrade) -> some View {
    Text(g.label)
      .font(.system(size: 11 * HQ_FS(), weight: .semibold))
      .foregroundColor(g.color)
      .padding(.horizontal, 7).padding(.vertical, 2)
      .background(g.color.opacity(0.15)).cornerRadius(999)
  }
  private func latestCard(title: String, type: String, value: String,
                          sub: String, grade: JKGrade?) -> some View {
    Button {
      dataType = type; tab = 1
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.system(size: 12 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
        Text(value).font(.system(size: 17 * HQ_FS(), weight: .bold)).foregroundColor(HQ_ACCENT)
          .lineLimit(1).minimumScaleFactor(0.7)
        Text(sub).font(.system(size: 10 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.6))
          .lineLimit(2)
        if let grade { gradeTag(grade) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(11).background(JKTheme.card).cornerRadius(14)
      .overlay(RoundedRectangle(cornerRadius: 14).stroke(JKTheme.border, lineWidth: 1))
      .shadow(color: Color.black.opacity(0.05), radius: 6, x: 0, y: 2)
    }
  }

  /// 今日待办/今日安排：测量 + 服药（打卡可撤销、去测量预填类型、加提醒入口）
  private func todayTodoCard(title: String) -> some View {
    HQNCard {
      HStack {
        HQNTitle(t: title)
        Spacer()
        HQNBtn(title: "＋ 加提醒", filled: false) { openNewReminder(type: "med") }
      }
      if todayReminders.isEmpty {
        hqnSmall("今日没有启用的提醒，到「提醒」页添加")
      } else {
        ForEach(hqnItems(todayReminders)) { item in
          let isMed = hqnStr(item.d, "type") == "med"
          let done = medLogs.contains {
            hqnStr($0, "reminderId") == item.id && hqnStr($0, "date") == hqnToday()
          }
          HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
              Text((isMed ? "💊 " : "🩺 ") + hqnStr(item.d, "time") + "  " + reminderTitle(item.d))
                .font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
              let sub = [hqnStr(item.d, "medicine"), hqnStr(item.d, "dosage"),
                         isMed ? "" : JKLogic.measureKindCN(hqnStr(item.d, "measureKind"))]
                .filter { !$0.isEmpty }.joined(separator: " ")
              if !sub.isEmpty { hqnSmall(sub) }
            }
            Spacer()
            if isMed {
              if done {
                Button("✅ 已打卡（点撤销）") { toggleTaken(item.d) }
                  .font(.system(size: 12 * HQ_FS(), weight: .bold)).foregroundColor(.green)
              } else {
                HQNBtn(title: "打卡") { toggleTaken(item.d) }
              }
            } else {
              HQNBtn(title: "去测量", filled: false) {
                openNewRecord(type: JKLogic.measureTypeCode(
                  JKLogic.measureKindCN(hqnStr(item.d, "measureKind"))))
              }
            }
          }
          Divider().background(JKTheme.border)
        }
      }
    }
  }

  // MARK: 数据页（三页签趋势折线 + 周期 + 区间统计 + 历史明细）
  private var dataPage: some View {
    guard let m = currentMember else { return AnyView(EmptyView()) }
    let list = JKLogic.inRange(records, memberId: hqnStr(m, "id"), type: dataType, days: dataRange)
    return AnyView(LazyVStack(alignment: .leading, spacing: 14) {
      HQNCard {
        Picker("类型", selection: $dataType) {
          Text("血压").tag("bp"); Text("血糖").tag("bs"); Text("体重").tag("weight")
        }.pickerStyle(.segmented).tint(JKTheme.teal)
          .onChange(of: dataType) { _ in chartSel = nil }
        HStack(spacing: 6) {
          ForEach([7, 14, 30, 90, 180], id: \.self) { d in
            Button("近\(d)天") { dataRange = d; chartSel = nil }
              .font(.system(size: 12 * HQ_FS(), weight: dataRange == d ? .bold : .regular))
              .foregroundColor(dataRange == d ? .white : JKTheme.text)
              .padding(.horizontal, 10).padding(.vertical, 6)
              .background(dataRange == d ? AnyShapeStyle(JKTheme.gradient)
                          : AnyShapeStyle(JKTheme.chipBg)).cornerRadius(999)
          }
          Spacer()
          hqnSmall("\(list.count) 条")
        }
        if list.isEmpty {
          hqnSmall("该周期内还没有记录")
          HQNBtn(title: "立即记录", filled: false) { openNewRecord(type: dataType) }
        } else {
          trendChart(list: list, type: dataType)
          statRow(list: list, type: dataType)
        }
      }
      HQNCard {
        HQNTitle(t: "🗂️ 历史记录（点记录可编辑）")
        let history = Array(list.reversed())
        if history.isEmpty {
          hqnSmall("暂无记录")
        } else {
          // 长历史懒加载、不截断：LazyVStack 按需构建全部行
          LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(hqnItems(history)) { item in
              recordRow(item.d)
            }
          }
        }
      }
    })
  }

  private func statRow(list: [[String: Any]], type: String) -> some View {
    func cell(_ k: String, _ text: String) -> some View {
      VStack(alignment: .leading, spacing: 2) {
        hqnSmall(k)
        Text(text).font(.system(size: 15 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
          .lineLimit(1).minimumScaleFactor(0.7)
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
    func avgText(_ vals: [Double], _ unit: String) -> String {
      JKLogic.avg(vals).map { hqnTrimNum($0) + (unit.isEmpty ? "" : " " + unit) } ?? "—"
    }
    return HStack(spacing: 10) {
      if type == "bp" {
        cell("平均收缩压", avgText(list.compactMap { hqnNumOrNil($0, "systolic") }, "mmHg"))
        cell("平均舒张压", avgText(list.compactMap { hqnNumOrNil($0, "diastolic") }, "mmHg"))
        cell("平均脉搏", avgText(list.compactMap { hqnNumOrNil($0, "pulse") }, "次/分"))
      } else if type == "bs" {
        let vals = list.compactMap { hqnNumOrNil($0, "value") }
        cell("平均值", avgText(vals, "mmol/L"))
        cell("最低", vals.min().map { hqnTrimNum($0) } ?? "—")
        cell("最高", vals.max().map { hqnTrimNum($0) } ?? "—")
      } else {
        let w = list.compactMap { hqnNumOrNil($0, "weight") }
        cell("平均体重", avgText(w, "kg"))
        cell("平均BMI", avgText(list.compactMap { hqnNumOrNil($0, "bmi") }, ""))
        cell("平均腰围", avgText(list.compactMap { hqnNumOrNil($0, "waist") }, "cm"))
      }
    }
  }

  /// 趋势折线（血压双线+140/90参考线；体重/BMI 双轴：体重左轴、BMI 右轴各自刻度；
  /// 点按/滑动读数：选中点竖线+读数条）
  private func trendChart(list: [[String: Any]], type: String) -> some View {
    // (名称, 颜色, 数据, 是否右轴)
    var series: [(String, Color, [Double?], Bool)] = []
    if type == "bp" {
      series = [("收缩压", .red, list.map { hqnNumOrNil($0, "systolic") }, false),
                ("舒张压", .blue, list.map { hqnNumOrNil($0, "diastolic") }, false)]
    } else if type == "bs" {
      series = [("血糖", .purple, list.map { hqnNumOrNil($0, "value") }, false)]
    } else {
      series = [("体重", JKTheme.teal, list.map { hqnNumOrNil($0, "weight") }, false)]
      if list.contains(where: { hqnNumOrNil($0, "bmi") != nil }) {
        series.append(("BMI", .blue, list.map { hqnNumOrNil($0, "bmi") }, true))
      }
    }
    func scale(_ right: Bool) -> (Double, Double) {
      let vals = series.filter { $0.3 == right }.flatMap { $0.2.compactMap { $0 } }
      let rawMin = vals.min() ?? 0, rawMax = vals.max() ?? 1
      let span = rawMax - rawMin == 0 ? 10 : rawMax - rawMin
      return (max(0, rawMin - span * 0.18), rawMax + span * 0.18)
    }
    let (minV, maxV) = scale(false)
    let (minR, maxR) = scale(true)
    let hasRight = series.contains { $0.3 }
    let sel = chartSel.flatMap { list.indices.contains($0) ? $0 : nil }
    return VStack(alignment: .leading, spacing: 4) {
      // 点按读数条（未选时提示可点按）
      if let sel {
        let parts = series.compactMap { s -> String? in
          guard s.2.indices.contains(sel), let v = s.2[sel] else { return nil }
          return "\(s.0) \(hqnTrimNum(v))"
        }
        Text("\(hqnStr(list[sel], "date")) \(hqnStr(list[sel], "time")) · "
          + parts.joined(separator: " · "))
          .font(.system(size: 12 * HQ_FS(), weight: .semibold))
          .foregroundColor(JKTheme.text)
          .padding(.horizontal, 10).padding(.vertical, 6)
          .background(JKTheme.chipBg).cornerRadius(10)
      } else {
        hqnSmall("点按或滑动图表查看每条读数")
      }
      GeometryReader { geo in
        let w = geo.size.width, h: CGFloat = 170
        let padL: CGFloat = 34, padR: CGFloat = hasRight ? 34 : 8
        let padT: CGFloat = 10, padB: CGFloat = 18
        let cw = w - padL - padR, ch = h - padT - padB
        let px: (Int, Int) -> CGFloat = { i, n in
          padL + (n == 1 ? cw / 2 : cw * CGFloat(i) / CGFloat(n - 1))
        }
        let py: (Double, Bool) -> CGFloat = { v, right in
          let lo = right ? minR : minV, hi = right ? maxR : maxV
          return padT + ch - CGFloat((v - lo) / max(hi - lo, 0.01)) * ch
        }
        ZStack(alignment: .topLeading) {
          // 网格 + Y 轴
          ForEach(0...4, id: \.self) { i in
            let y = padT + ch * CGFloat(i) / 4
            let v = maxV - (maxV - minV) * Double(i) / 4
            Path { p in
              p.move(to: CGPoint(x: padL, y: y)); p.addLine(to: CGPoint(x: w - padR, y: y))
            }.stroke(JKTheme.border, lineWidth: 1)
            Text("\(Int(v.rounded()))").font(.system(size: 9 * HQ_FS()))
              .foregroundColor(JKTheme.muted)
              .position(x: padL - 14, y: y)
            if hasRight {
              let vr = maxR - (maxR - minR) * Double(i) / 4
              Text(hqnTrimNum(hqnRound1(vr))).font(.system(size: 9 * HQ_FS()))
                .foregroundColor(Color.blue.opacity(0.75))
                .position(x: w - padR + 16, y: y)
            }
          }
          // 血压参考线 140/90
          if type == "bp" {
            ForEach([140.0, 90.0], id: \.self) { rv in
              if rv >= minV && rv <= maxV {
                Path { p in
                  p.move(to: CGPoint(x: padL, y: py(rv, false)))
                  p.addLine(to: CGPoint(x: w - padR, y: py(rv, false)))
                }.stroke(Color.red.opacity(0.35),
                         style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
              }
            }
          }
          // 选中竖线
          if let sel {
            Path { p in
              p.move(to: CGPoint(x: px(sel, list.count), y: padT))
              p.addLine(to: CGPoint(x: px(sel, list.count), y: padT + ch))
            }.stroke(JKTheme.blue.opacity(0.55),
                     style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
          }
          ForEach(Array(series.enumerated()), id: \.offset) { sPair in
            let data = sPair.element.2
            let right = sPair.element.3
            Path { p in
              var started = false
              for (i, v) in data.enumerated() {
                guard let v else { started = false; continue }
                let pt = CGPoint(x: px(i, data.count), y: py(v, right))
                if !started { p.move(to: pt); started = true } else { p.addLine(to: pt) }
              }
            }.stroke(sPair.element.1, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            // 点太多时只画选中点，避免 180 天几百个圆点拖慢渲染
            ForEach(Array(data.enumerated()), id: \.offset) { dPair in
              if let v = dPair.element, data.count <= 80 || sel == dPair.offset {
                let isSel = sel == dPair.offset
                Circle().fill(isSel ? sPair.element.1 : Color.white)
                  .overlay(Circle().stroke(sPair.element.1, lineWidth: 1.8))
                  .frame(width: isSel ? 10 : 5, height: isSel ? 10 : 5)
                  .position(x: px(dPair.offset, data.count), y: py(v, right))
              }
            }
          }
          // X 轴日期标签（首/中/尾）
          ForEach(Array(Set([0, list.count / 2, list.count - 1])).sorted(), id: \.self) { i in
            if list.indices.contains(i) {
              Text(String(hqnStr(list[i], "date").suffix(5)))
                .font(.system(size: 9 * HQ_FS())).foregroundColor(JKTheme.muted)
                .position(x: px(i, list.count), y: h - 6)
            }
          }
        }
        .contentShape(Rectangle())
        // simultaneous：点按/滑动读数与页面纵向滚动共存，不把滚动手势吃掉
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { value in
          guard list.count > 1 else { chartSel = 0; return }
          let ratio = (value.location.x - padL) / max(cw, 1)
          let idx = Int((ratio * CGFloat(list.count - 1)).rounded())
          chartSel = min(max(idx, 0), list.count - 1)
        })
      }.frame(height: 170)
      if series.count > 1 {
        HStack(spacing: 14) {
          ForEach(Array(series.enumerated()), id: \.offset) { pair in
            HStack(spacing: 4) {
              Circle().fill(pair.element.1).frame(width: 8, height: 8)
              Text(pair.element.0 + (pair.element.3 ? "（右轴）" : ""))
                .font(.system(size: 11 * HQ_FS()))
                .foregroundColor(JKTheme.muted)
            }
          }
          if type == "bp" { hqnSmall("虚线=140/90 参考") }
        }
      }
    }
  }

  private func recordRow(_ r: [String: Any]) -> some View {
    let rid = hqnStr(r, "id")
    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        Button { openEditRecord(r) } label: {
          VStack(alignment: .leading, spacing: 2) {
            Text(recordText(r)).font(.system(size: 14 * HQ_FS(), weight: .semibold))
              .foregroundColor(HQ_TEXT).multilineTextAlignment(.leading)
            hqnSmall(hqnStr(r, "date") + " " + hqnStr(r, "time")
              + (hqnStr(r, "note").isEmpty ? "" : " · " + hqnStr(r, "note")))
          }
        }
        Spacer()
        gradeTag(recordGrade(r))
        Button { openEditRecord(r) } label: {
          Image(systemName: "pencil").foregroundColor(HQ_ACCENT)
        }
        Button { deleteRecordConfirmId = rid } label: {
          Image(systemName: "trash").foregroundColor(.red.opacity(0.85))
        }
      }
      Divider().background(JKTheme.border)
    }
  }
  private func recordGrade(_ r: [String: Any]) -> JKGrade {
    switch hqnStr(r, "type") {
    case "bp":
      return JKLogic.gradeBP(sys: hqnNumOrNil(r, "systolic"), dia: hqnNumOrNil(r, "diastolic"))
    case "bs":
      return JKLogic.gradeBS(value: hqnNumOrNil(r, "value"), measureType: hqnStr(r, "measureType"))
    default:
      return JKLogic.gradeBMI(hqnNumOrNil(r, "bmi")
        ?? JKLogic.bmiOf(weight: hqnNumOrNil(r, "weight"),
                         heightCm: currentMember.flatMap { hqnNumOrNil($0, "height") }))
    }
  }
  private func recordText(_ r: [String: Any]) -> String {
    switch hqnStr(r, "type") {
    case "bp":
      var s = "🩸 血压 \(Int(hqnNum(r, "systolic")))/\(Int(hqnNum(r, "diastolic"))) mmHg"
      if hqnNum(r, "pulse") > 0 { s += " · 脉搏 \(Int(hqnNum(r, "pulse"))) 次/分" }
      return s
    case "bs":
      return "🍬 血糖 \(hqnTrimNum(hqnNum(r, "value"))) mmol/L"
        + (hqnStr(r, "measureType").isEmpty ? "" : "（\(hqnStr(r, "measureType"))）")
    default:
      var s = "⚖️ 体重 \(hqnTrimNum(hqnNum(r, "weight"))) kg"
      if hqnNum(r, "waist") > 0 { s += " · 腰围 \(hqnTrimNum(hqnNum(r, "waist"))) cm" }
      if let bmi = hqnNumOrNil(r, "bmi") { s += " · BMI \(hqnTrimNum(bmi))" }
      return s
    }
  }
  private func reminderTitle(_ r: [String: Any]) -> String {
    let t = hqnStr(r, "title")
    if !t.isEmpty { return t }
    return hqnStr(r, "type") == "med" ? hqnStr(r, "medicine")
      : "测" + JKLogic.measureKindCN(hqnStr(r, "measureKind"))
  }

  private func reminderRowDict(_ d: [String: Any]) -> some View {
    let rid = hqnStr(d, "id")
    let enabled = hqnBool(d, "enabled")
    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        Button { openEditReminder(d) } label: {
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
              Text((hqnStr(d, "type") == "med" ? "💊 " : "🩺 ")
                + hqnStr(d, "time") + "  " + reminderTitle(d))
                .font(.system(size: 14 * HQ_FS(), weight: .semibold))
                .foregroundColor(enabled ? JKTheme.text : JKTheme.muted)
              if !enabled {
                Text("已停用").font(.system(size: 10 * HQ_FS(), weight: .bold))
                  .foregroundColor(.white)
                  .padding(.horizontal, 7).padding(.vertical, 2)
                  .background(Color.gray).cornerRadius(999)
              }
            }
            let sub = [hqnStr(d, "medicine"), hqnStr(d, "dosage"),
                       hqnStr(d, "type") == "measure"
                         ? JKLogic.measureKindCN(hqnStr(d, "measureKind")) : "",
                       hqnWeekdayText(JKLogic.normalizedDays(d)), "点按编辑"]
              .filter { !$0.isEmpty }.joined(separator: " · ")
            hqnSmall(sub)
          }
        }
        Spacer()
        Toggle("", isOn: Binding(
          get: { enabled },
          set: { toggleReminder(rid, $0) }
        )).labelsHidden().tint(JKTheme.teal)
        Button { deleteReminderConfirmId = rid } label: {
          Image(systemName: "trash").foregroundColor(.red.opacity(0.85))
        }
      }
      Divider().background(JKTheme.border)
    }
    .opacity(enabled ? 1 : 0.75)
  }

  // MARK: 提醒页（今日安排日期星期 + 依从性 + 吃药/测量分开添加 + 其他成员 + 关于提醒）
  private var remindPage: some View {
    guard let m = currentMember else { return AnyView(EmptyView()) }
    let adh = JKLogic.adherence(reminders: reminders, medLogs: medLogs,
                                memberId: hqnStr(m, "id"), days: 30)
    let others = members.filter { hqnStr($0, "id") != hqnStr(m, "id") }
    let weekdayNames = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"]
    let jsDow = Calendar.current.component(.weekday, from: Date()) - 1
    let todayTitle = "📋 今日安排 · " + hqnFmtDate(Date(), "M月d日")
      + " " + weekdayNames[min(max(jsDow, 0), 6)]
    return AnyView(LazyVStack(alignment: .leading, spacing: 14) {
      todayTodoCard(title: todayTitle)
      HQNCard {
        HStack(spacing: 16) {
          ZStack {
            Circle().stroke(JKTheme.chipBg, lineWidth: 8)
            Circle().trim(from: 0, to: CGFloat(adh.pct ?? 0) / 100)
              .stroke(Color.green, style: StrokeStyle(lineWidth: 8, lineCap: .round))
              .rotationEffect(.degrees(-90))
            Text(adh.pct.map { "\($0)%" } ?? "—")
              .font(.system(size: 18 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
          }.frame(width: 84, height: 84)
          VStack(alignment: .leading, spacing: 4) {
            HQNTitle(t: "💊 近 30 天服药依从性")
            if adh.expected > 0 {
              hqnSmall("应服 \(adh.expected) 次 · 已打卡 \(adh.taken) 次")
            } else {
              hqnSmall("暂无启用的吃药提醒")
            }
          }
          Spacer()
        }
      }
      // 吃药提醒（分开添加；停用的也显示并标已停用）
      HQNCard {
        HStack {
          HQNTitle(t: "💊 吃药提醒（\(hqnStr(m, "name"))）")
          Spacer()
          HQNBtn(title: "＋ 添加吃药提醒", filled: false) { openNewReminder(type: "med") }
        }
        let medList = memberReminders().filter { hqnStr($0, "type") == "med" }
        if medList.isEmpty {
          hqnSmall("暂无吃药提醒，点右上角添加。")
        } else {
          LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(hqnItems(medList)) { item in reminderRowDict(item.d) }
          }
        }
      }
      // 测量提醒（分开添加 + 测量建议）
      HQNCard {
        HStack {
          HQNTitle(t: "🩺 测量提醒（\(hqnStr(m, "name"))）")
          Spacer()
          HQNBtn(title: "＋ 添加测量提醒", filled: false) {
            openNewReminder(type: "measure")
          }
        }
        let measureList = memberReminders().filter { hqnStr($0, "type") == "measure" }
        if measureList.isEmpty {
          hqnSmall("暂无测量提醒，点右上角添加。")
        } else {
          LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(hqnItems(measureList)) { item in reminderRowDict(item.d) }
          }
        }
        Divider().background(JKTheme.border)
        HQNTitle(t: "📌 测量建议")
        hqnSmall("血压：每天早晚各测 1 次（起床后、睡前），每次测 2 遍取平均，连续记录 7 天以上再看趋势。")
        hqnSmall("血糖：空腹与餐后 2 小时配对监测，每周至少 2–4 次；不适时随时加测并备注。")
        hqnSmall("体重：固定在清晨起床后、进食前测量，每周 2–3 次即可，腰围每月量 1 次。")
      }
      if !others.isEmpty {
        HQNCard {
          HQNTitle(t: "👨‍👩‍👧 其他成员提醒概览")
          ForEach(hqnItems(others)) { item in
            let list = memberReminders(item.id).filter { hqnBool($0, "enabled") }
            VStack(alignment: .leading, spacing: 3) {
              Text(hqnStr(item.d, "name"))
                .font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
              if list.isEmpty {
                hqnSmall("无启用提醒")
              } else {
                ForEach(hqnItems(list)) { r in
                  hqnSmall((hqnStr(r.d, "type") == "med" ? "💊 " : "🩺 ")
                    + hqnStr(r.d, "time") + " " + reminderTitle(r.d)
                    + " · " + hqnWeekdayText(JKLogic.normalizedDays(r.d)))
                }
              }
            }
            Divider().background(JKTheme.border)
          }
        }
      }
      // 关于提醒说明 + 本地通知真推送
      HQNCard {
        HQNTitle(t: "ℹ️ 关于提醒")
        hqnSmall("提醒按星期与时间在本机排程：开启通知后，到点会以 iOS 本地通知推送，不用打开 App；停用的提醒不会推送。吃药提醒可在今日安排里打卡，依从性按近 30 天应服/已打卡计算。")
        hqnSmall("通知会显示成员名、提醒名称与时间（锁屏上也能看见），不上传任何健康数据；如未收到，请检查系统设置里本 App 的通知权限与专注模式。")
        if notifTruncated {
          Text("⚠️ 提醒太多，超过 iOS 待发通知上限（60 条），排在后面的提醒不会推送。删掉或停用一些不常用的提醒。")
            .font(.system(size: 12 * HQ_FS())).foregroundColor(.orange)
        }
        HStack(spacing: 10) {
          HQNBtn(title: "开启提醒通知", filled: false) { requestReminderNotifications() }
          if !notifMsg.isEmpty { hqnSmall(notifMsg) }
        }
      }
    })
  }

  // MARK: 报告页
  private var reportPage: some View {
    // 防错位：报告成员以 rptMemberId 为准且必须仍在成员表内，否则回落当前成员
    let rptMember = members.first { hqnStr($0, "id") == rptMemberId } ?? currentMember
    func countInRange(_ type: String) -> Int {
      guard let rptMember else { return 0 }
      return JKLogic.inRange(records, memberId: hqnStr(rptMember, "id"),
                             type: type, days: rptRange).count
    }
    let bpN = countInRange("bp"), bsN = countInRange("bs"), wtN = countInRange("weight")
    return LazyVStack(alignment: .leading, spacing: 14) {
      HQNCard {
        HQNTitle(t: "📄 生成健康报告单")
        if let rptMember {
          hqnSmall("为 \(hqnStr(rptMember, "name")) 生成专业分析报告，包含统计摘要、分级分布、趋势评估、异常事件明细与健康处方，可打印/导出 PDF 就诊携带。")
        }
        // 报告类型带条数（按所选成员+所选周期实时数）
        Picker("报告类型", selection: $rptType) {
          Text("血压（\(bpN)条）").tag("bp")
          Text("血糖（\(bsN)条）").tag("bs")
          Text("综合（\(bpN + bsN + wtN)条）").tag("all")
        }.pickerStyle(.segmented).tint(JKTheme.teal)
        HStack(spacing: 6) {
          ForEach([7, 14, 30, 60, 90, 180], id: \.self) { d in
            Button("近\(d)天") { rptRange = d }
              .font(.system(size: 12 * HQ_FS(), weight: rptRange == d ? .bold : .regular))
              .foregroundColor(rptRange == d ? .white : JKTheme.text)
              .padding(.horizontal, 10).padding(.vertical, 6)
              .background(rptRange == d ? AnyShapeStyle(JKTheme.gradient)
                          : AnyShapeStyle(JKTheme.chipBg)).cornerRadius(999)
          }
        }
        HQNBtn(title: "生成报告单") { generateReport() }
        hqnSmall("数据全程留在本机，报告不会上传任何服务器")
      }
      if let rptMember {
        HQNCard {
          HQNTitle(t: "📊 近 30 天数据量（\(hqnStr(rptMember, "name"))）")
          HStack(spacing: 18) {
            ForEach([("bp", "血压"), ("bs", "血糖"), ("weight", "体重")], id: \.0) { pair in
              VStack(spacing: 2) {
                Text("\(JKLogic.inRange(records, memberId: hqnStr(rptMember, "id"), type: pair.0, days: 30).count)")
                  .font(.system(size: 20 * HQ_FS(), weight: .bold)).foregroundColor(HQ_ACCENT)
                hqnSmall(pair.1)
              }
            }
            Spacer()
          }
          hqnSmall("建议血压每天早晚各测 1 次、连续 7 天以上，血糖每周至少 2–4 次配对监测（空腹 + 餐后 2h），数据越充分，报告结论越可靠。")
        }
        HQNCard {
          HQNTitle(t: "👨‍👩‍👧 为其他成员生成")
          hqnSmall("当前为 \(hqnStr(rptMember, "name")) 生成；点下面成员切换生成对象（不改变首页当前成员）。")
          let others = members.filter { hqnStr($0, "id") != hqnStr(rptMember, "id") }
          if others.isEmpty {
            hqnSmall("暂无其他成员。")
          }
          ForEach(hqnItems(others)) { item in
            Button {
              rptMemberId = item.id
              msg = "报告生成对象已切换为 \(hqnStr(item.d, "name"))"
            } label: {
              HStack(spacing: 10) {
                Text(String(hqnStr(item.d, "name").prefix(1)))
                  .font(.system(size: 15 * HQ_FS(), weight: .bold)).foregroundColor(.white)
                  .frame(width: 38, height: 38)
                  .background(JKLogic.colorFromHex(
                    JKLogic.safeColor(hqnStr(item.d, "color"), fallback: JKLogic.pickColor(0))))
                  .clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                  Text(hqnStr(item.d, "name"))
                    .font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
                  hqnSmall(hqnStr(item.d, "relation")
                    + (hqnNumOrNil(item.d, "age").map { " · \(Int($0))岁" } ?? ""))
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundColor(HQ_TEXT.opacity(0.5))
              }
            }
            Divider().background(JKTheme.border)
          }
        }
      }
    }
  }

  private var reportSheet: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 10) {
        HQNTitle(t: "健康报告单")
        Spacer()
        HQNBtn(title: "🖨 打印", filled: false) { printReport() }
        Button { confirmReportExport("pdf") } label: {
          Text("导出PDF（明文）").font(.system(size: 13 * HQ_FS(), weight: .semibold))
            .foregroundColor(JKTheme.blue).padding(.horizontal, 12).padding(.vertical, 8)
            .background(JKTheme.chipBg).cornerRadius(10)
        }
        Button { confirmReportExport("html") } label: {
          Text("保存HTML（明文）").font(.system(size: 13 * HQ_FS(), weight: .semibold))
            .foregroundColor(JKTheme.blue).padding(.horizontal, 12).padding(.vertical, 8)
            .background(JKTheme.chipBg).cornerRadius(10)
        }
        HQNBtn(title: "关闭", filled: false) { reportHTML = "" }
      }
      if !msg.isEmpty { Text(msg).font(.system(size: 13 * HQ_FS())).foregroundColor(.orange) }
      hqnSmall("报告 PDF/HTML 恒为明文（未加密），导出前要次级鉴权+明文确认，只发给可信的人。")
      JKWebPreview(html: reportHTML)
    }.padding(16)
    .confirmationDialog("明文导出确认", isPresented: $showReportPlainConfirm,
                        titleVisibility: .visible) {
      Button("确认明文导出", role: .destructive) { doReportExport() }
      Button("取消", role: .cancel) { pendingReportExport = "" }
    } message: {
      Text("报告文件未加密，任何拿到文件的人都能读到健康记录。确定继续？")
    }
  }

  // MARK: 我的页（家庭档案 / 数据管理 / 云同步 / 关于我们 / 介绍隐私声明 / 演示 / 页脚）
  private var mePage: some View {
    LazyVStack(alignment: .leading, spacing: 14) {
      familyArchiveSection
      HQNCard {
        HQNTitle(t: "🗄 数据管理")
        let bpCount = records.filter { hqnStr($0, "type") == "bp" }.count
        let bsCount = records.filter { hqnStr($0, "type") == "bs" }.count
        let wtCount = records.filter { hqnStr($0, "type") == "weight" }.count
        // 计数口径与安卓一致：成员 / 血压 / 血糖为主行
        hqnSmall("成员 \(members.count) · 血压 \(bpCount) 条 · 血糖 \(bsCount) 条")
        hqnSmall("体重 \(wtCount) 条 · 提醒 \(reminders.count) 条 · 打卡 \(medLogs.count) 条")
        HQNBtn(title: "🔒 加密整库备份（默认）") {
          exportPassword = ""; exportPassword2 = ""; sheetMsg = ""
          showExportPasswordSheet = true
        }
        HStack(spacing: 10) {
          HQNBtn(title: "明文 JSON（互通安卓）", filled: false) {
            confirmPlainExport("json-plain")
          }
          HQNBtn(title: "⬇️ 导入恢复", filled: false) { showImporter = true }
          HQNBtn(title: "清空全部", filled: false) { showClearConfirm = true }
        }
        hqnSmall("默认加密信封（PBKDF2+AES-GCM，自设密码），只有新版总部能导入，安卓/网页打不开；明文 JSON 与安卓同格式可互通但未加密，导出前要次级鉴权+明文确认。旧明文备份仍可导入，导入时明示未加密警告。导入为覆盖恢复（导入前自动留本机备份）。健康数据文件已排除系统备份。")
        if hasImportBackup {
          HQNBtn(title: "恢复导入前备份", filled: false) { showRestoreImportConfirm = true }
        }
        if !msg.isEmpty { hqnSmall(msg) }
      }
      syncCard
      HQNCard {
        HQNTitle(t: "ℹ️ 关于我们")
        Link("🌐 产品导航 dh.vi.gs", destination: URL(string: "https://dh.vi.gs/")!)
          .font(.system(size: 13 * HQ_FS())).foregroundColor(JKTheme.blue)
        DMContactSettingsRow { wechat in
          msg = "✅ 微信号已复制：\(wechat)，去微信搜索添加"
        }
        Link("🌐 网页版 jk.vi.gs/App/", destination: URL(string: "https://jk.vi.gs/App/")!)
          .font(.system(size: 13 * HQ_FS())).foregroundColor(JKTheme.blue)
        HStack(spacing: 10) {
          HQNBtn(title: "检查新版本", filled: false) { Task { await checkUpdate() } }
          if !updateMsg.isEmpty { hqnSmall(updateMsg) }
        }
      }
      HQNCard {
        HQNTitle(t: "📖 应用介绍")
        hqnSmall("大明家康记：为全家记录血压、血糖、体重，含趋势分析、吃药/测量提醒、服药依从性与健康报告单，多成员档案一机管理。")
        HQNTitle(t: "🔒 隐私说明")
        hqnSmall("健康数据默认仅保存在本机，不联网、不上传、无账号体系。只有你在云同步里输入口令并开启后，才会传输到你自己的同步服务器（两台手机输同一口令即同一账号）；关闭后即恢复纯本机模式。卸载 APP 或清除数据将永久丢失，请定期导出备份。")
        HQNTitle(t: "⚕️ 医学声明")
        hqnSmall("本应用的所有分析结论均为健康管理参考，不构成医疗诊断。用药方案调整必须遵医嘱。")
      }
      HQNCard {
        HQNTitle(t: "🧪 演示数据")
        hqnSmall("载入一份 30 天演示数据体验全部功能（会清空当前数据，请先导出备份）。")
        HQNBtn(title: "载入30天演示数据", filled: false) { showDemoConfirm = true }
      }
      Text("大明家康记 · 总部内嵌版 v\(JK_VERSION)（versionCode \(JK_VERSION_CODE)），与安卓/网页 v1.09 分开标注")
        .font(.system(size: 12 * HQ_FS())).foregroundColor(JKTheme.muted)
        .frame(maxWidth: .infinity)
    }
  }

  private var syncCard: some View {
    HQNCard {
      HQNTitle(t: "☁️ 云同步")
      hqnSmall("离线优先：数据先记在本机，没网也能记；开启同步后联网自动与安卓互相同步（进入模块/回前台/变更后 5 秒防抖/联网恢复）。")
      if syncKey.isEmpty {
        Text("未填同步口令：请输入与安卓端相同的同步口令，才能和安卓互相同步；不填也能离线记在本机。")
          .font(.system(size: 13 * HQ_FS())).foregroundColor(.orange)
      }
      HStack(spacing: 10) {
        SecureField("同步口令（与安卓同源）", text: $syncKey)
          .font(.system(size: 15 * HQ_FS())).foregroundColor(JKTheme.text)
          .padding(10).background(JKTheme.chipBg).cornerRadius(10)
          .overlay(RoundedRectangle(cornerRadius: 10).stroke(JKTheme.border, lineWidth: 1))
          .autocorrectionDisabled(true)
        HQNBtn(title: "保存口令", filled: false) {
          syncKey = syncKey.trimmingCharacters(in: .whitespaces)
          HQKeychain.set("jk-sync-key", syncKey)
          syncMsg = syncKey.isEmpty ? "口令已清空" : "口令已保存"
          if !syncKey.isEmpty && !syncEnabled {
            syncEnabled = true
            saveSyncStateField("enabled", true)
          }
          scheduleAutoSync(delay: 0.5)
        }
      }
      HQNField(title: "同步服务器（可改，留空恢复默认）", text: $endpointText)
      HQNBtn(title: "保存服务器地址", filled: false) {
        let v = endpointText.trimmingCharacters(in: .whitespaces)
        let target = v.isEmpty ? defaultEndpoint : v
        if target.lowercased().hasPrefix("https://") {
          endpointText = target
          saveSyncStateField("endpoint", endpointText)
          syncMsg = "服务器地址已保存"
        } else {
          syncMsg = "服务器地址必须是 https:// 开头（同步口令不能明文发出去），没保存"
        }
      }
      // 同步状态 / 关闭同步
      Toggle(syncEnabled ? "云同步已开启（自动同步）" : "云同步已关闭",
             isOn: $syncEnabled).tint(JKTheme.teal)
        .font(.system(size: 14 * HQ_FS())).foregroundColor(JKTheme.text)
        .onChange(of: syncEnabled) { on in
          saveSyncStateField("enabled", on)
          if on { scheduleAutoSync(delay: 0.5) }
        }
      if conflictCount > 0 {
        Text("冲突 \(conflictCount) 条（败者版本已存独立副本文件，可在同步记录里复制/恢复）")
          .font(.system(size: 12 * HQ_FS())).foregroundColor(.orange)
      }
      if lastSyncAt > 0 {
        hqnSmall("上次同步 " + hqnFmtDate(
          Date(timeIntervalSince1970: Double(lastSyncAt) / 1000), "yyyy-MM-dd HH:mm")
          + (serverSeqText.isEmpty ? "" : " · serverSeq \(serverSeqText)"))
      }
      if !syncMsg.isEmpty {
        Text(syncMsg).font(.system(size: 13 * HQ_FS())).foregroundColor(JKTheme.text)
      }
      HStack(spacing: 10) {
        HQNBtn(title: syncing ? "同步中…" : "立即同步") { Task { await sync(manual: true) } }
          .disabled(syncing)
        HQNBtn(title: "同步记录", filled: false) { showSyncLog = true }
      }
      if hasFirstBackup {
        HQNBtn(title: "恢复首次同步前数据", filled: false) { showRestoreFirstConfirm = true }
      }
    }
  }

  private var syncLogSheet: some View {
    let log = hqnArr(loadSyncState(), "log").reversed()
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 10) {
        HStack {
          HQNTitle(t: "同步记录（含冲突败者）")
          Spacer()
          HQNBtn(title: "清空日志", filled: false) {
            saveSyncStateField("log", [[String: Any]]())
            showSyncLog = false
            msg = "同步日志已清空"
          }
          HQNBtn(title: "关闭", filled: false) { showSyncLog = false }
        }
        let _ = conflictCopyStamp  // 副本增删后刷新列表
        let copyFiles = conflictCopyFiles()
        if !copyFiles.isEmpty {
          HQNTitle(t: "冲突副本文件（独立保存，清空日志不删）")
          ForEach(copyFiles, id: \.path) { url in
            VStack(alignment: .leading, spacing: 4) {
              hqnSmall(url.lastPathComponent)
              HStack(spacing: 10) {
                HQNBtn(title: "复制副本", filled: false) { copyConflictCopy(url) }
                HQNBtn(title: "恢复败者版本", filled: false) {
                  restoreConflictCopy(url)
                  showSyncLog = false
                }
              }
            }
            Divider().background(JKTheme.border)
          }
        }
        let logConflicts = log.filter { hqnStr($0, "kind") == "conflict" }
        if !logConflicts.isEmpty {
          HQNBtn(title: "把日志冲突存为独立副本文件", filled: false) {
            if let name = saveConflictCopy(conflicts: Array(logConflicts)) {
              msg = "✅ 冲突副本已保存：\(name)"
            } else {
              msg = "⚠️ 冲突副本保存失败"
            }
          }
        }
        if log.isEmpty {
          hqnSmall("暂无同步记录")
        } else {
          ForEach(hqnItems(Array(log.prefix(100)))) { item in
            VStack(alignment: .leading, spacing: 3) {
              let at = hqnNum(item.d, "at")
              Text(hqnFmtDate(Date(timeIntervalSince1970: at / 1000), "yyyy-MM-dd HH:mm")
                + " · " + (hqnStr(item.d, "kind") == "conflict" ? "冲突" : "同步"))
                .font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
              if hqnStr(item.d, "kind") == "conflict" {
                hqnSmall("\(hqnStr(item.d, "collection")) / \(hqnStr(item.d, "id"))"
                  + (hqnStr(item.d, "reason").isEmpty ? "" : " · " + hqnStr(item.d, "reason")))
                if let loser = item.d["loser"] as? [String: Any],
                   let data = try? JSONSerialization.data(withJSONObject: loser),
                   let text = String(data: data, encoding: .utf8) {
                  Text("败者版本：" + text)
                    .font(.system(size: 11 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.65))
                    .lineLimit(4)
                }
              } else {
                hqnSmall("serverSeq \(hqnStr(item.d, "serverSeq")) · 冲突 \(Int(hqnNum(item.d, "conflicts"))) · 保留本地修改 \(Int(hqnNum(item.d, "preservedLocal")))")
              }
            }
            Divider().background(JKTheme.border)
          }
        }
      }.padding(18)
    }
  }

  // MARK: 表单 sheets
  private var memberSheet: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        HQNTitle(t: editingMemberId.isEmpty ? "新增成员" : "编辑成员")
        HQNField(title: "姓名 *", text: $mName)
        Text("关系").font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.65))
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
          ForEach(JK_RELATIONS, id: \.self) { r in
            Button { mRelation = r } label: {
              Text(r)
                .font(.system(size: 13 * HQ_FS(), weight: mRelation == r ? .bold : .regular))
                .foregroundColor(mRelation == r ? .white : JKTheme.text)
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                .background(mRelation == r ? AnyShapeStyle(JKTheme.gradient)
                            : AnyShapeStyle(JKTheme.chipBg)).cornerRadius(10)
            }
          }
        }
        HStack(spacing: 10) {
          HQNField(title: "年龄", text: $mAge)
          HQNField(title: "身高 cm（算 BMI 用）", text: $mHeight)
        }
        Picker("性别", selection: $mGender) {
          Text("男").tag("男"); Text("女").tag("女")
        }.pickerStyle(.segmented)
        Text("慢病标签（可多选）").font(.system(size: 12 * HQ_FS()))
          .foregroundColor(HQ_TEXT.opacity(0.65))
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
          ForEach(JK_COND_TAGS, id: \.self) { t in
            Button {
              if mTags.contains(t) { mTags.removeAll { $0 == t } } else { mTags.append(t) }
            } label: {
              Text(t)
                .font(.system(size: 13 * HQ_FS(), weight: mTags.contains(t) ? .bold : .regular))
                .foregroundColor(mTags.contains(t) ? .white : JKTheme.text)
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                .background(mTags.contains(t) ? AnyShapeStyle(JKTheme.gradient)
                            : AnyShapeStyle(JKTheme.chipBg)).cornerRadius(10)
            }
          }
        }
        HQNField(title: "备注", text: $mNote)
        if !sheetMsg.isEmpty {
          Text(sheetMsg).font(.system(size: 13 * HQ_FS())).foregroundColor(.red)
        }
        HStack(spacing: 10) {
          HQNBtn(title: "保存成员") { saveMember() }
          HQNBtn(title: "取消", filled: false) { showMemberSheet = false }
        }
      }.padding(18)
    }
  }

  private var recordSheet: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        HQNTitle(t: (editingRecordId.isEmpty ? "记数据" : "编辑记录")
          + (currentMember.map { " · " + hqnStr($0, "name") } ?? ""))
        // 字段顺序与安卓一致：类型三选 → 数值字段 → 日期/时间 → 备注 → 保存
        Picker("类型", selection: $rType) {
          Text("血压").tag("bp"); Text("血糖").tag("bs"); Text("体重").tag("weight")
        }.pickerStyle(.segmented).tint(JKTheme.teal)
        .disabled(!editingRecordId.isEmpty)
        if rType == "bp" {
          HStack(spacing: 10) {
            HQNField(title: "收缩压 mmHg（40-300）", text: $rSystolic)
            HQNField(title: "舒张压 mmHg（20-200）", text: $rDiastolic)
          }
          HQNField(title: "脉搏 次/分（可选）", text: $rPulse)
          gradeTag(JKLogic.gradeBP(sys: Double(rSystolic), dia: Double(rDiastolic)))
        } else if rType == "bs" {
          HQNField(title: "血糖 mmol/L（1-40）", text: $rValue)
          Text("测量时段").font(.system(size: 12 * HQ_FS())).foregroundColor(JKTheme.muted)
          Picker("测量时段", selection: $rMeasureType) {
            Text("空腹").tag("空腹"); Text("餐后2h").tag("餐后2h")
            Text("随机").tag("随机"); Text("睡前").tag("睡前")
          }.pickerStyle(.segmented).tint(JKTheme.teal)
          gradeTag(JKLogic.gradeBS(value: Double(rValue), measureType: rMeasureType))
        } else {
          HQNField(title: "体重 kg（10-400）", text: $rWeight)
          HQNField(title: "腰围 cm（可选）", text: $rWaist)
          let height = currentMember.flatMap { hqnNumOrNil($0, "height") }
          let bmi = JKLogic.bmiOf(weight: Double(rWeight), heightCm: height)
          if let bmi {
            HStack(spacing: 8) {
              hqnSmall("自动计算 BMI 约 \(hqnTrimNum(bmi))（按成员身高算）")
              gradeTag(JKLogic.gradeBMI(bmi))
            }
          } else if height == nil {
            // 无身高时 BMI 行不消失：明示原因与补法
            hqnSmall("BMI：未填写身高，暂无法自动计算。到「我的 → 家庭档案」编辑成员补上身高后即可计算。")
          } else {
            hqnSmall("BMI：填入体重后自动计算。")
          }
        }
        DatePicker("日期", selection: $rDateTime, displayedComponents: [.date])
          .font(.system(size: 14 * HQ_FS())).foregroundColor(JKTheme.text).tint(JKTheme.teal)
        DatePicker("时间", selection: $rDateTime, displayedComponents: [.hourAndMinute])
          .font(.system(size: 14 * HQ_FS())).foregroundColor(JKTheme.text).tint(JKTheme.teal)
        HQNField(title: "备注", text: $rNote)
        if !sheetMsg.isEmpty {
          Text(sheetMsg).font(.system(size: 13 * HQ_FS())).foregroundColor(.red)
        }
        HStack(spacing: 10) {
          HQNBtn(title: "保存记录") { saveRecord() }
          HQNBtn(title: "取消", filled: false) { showRecordSheet = false }
        }
      }.padding(18)
    }
  }

  private var reminderSheet: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        HQNTitle(t: (editingReminderId.isEmpty
          ? (rmType == "med" ? "添加吃药提醒" : "添加测量提醒")
          : "编辑提醒")
          + (currentMember.map { " · " + hqnStr($0, "name") } ?? ""))
        Picker("类型", selection: $rmType) {
          Text("吃药").tag("med"); Text("测量").tag("measure")
        }.pickerStyle(.segmented).tint(JKTheme.teal)
        if rmType == "med" {
          HQNField(title: "药品", text: $rmMedicine)
          HQNField(title: "剂量（如 1片）", text: $rmDosage)
        } else {
          Text("测量项目").font(.system(size: 12 * HQ_FS())).foregroundColor(JKTheme.muted)
          Picker("测量项目", selection: $rmMeasureKind) {
            Text("血压").tag("血压"); Text("血糖").tag("血糖"); Text("体重").tag("体重")
          }.pickerStyle(.segmented).tint(JKTheme.teal)
        }
        HQNField(title: "标题（可空，默认用药名/测量项目）", text: $rmTitle)
        DatePicker("时间", selection: $rmTimeDate, displayedComponents: .hourAndMinute)
          .font(.system(size: 14 * HQ_FS())).foregroundColor(JKTheme.text).tint(JKTheme.teal)
        HQNWeekdayPicker(days: $rmDays)
        if !sheetMsg.isEmpty {
          Text(sheetMsg).font(.system(size: 13 * HQ_FS())).foregroundColor(.red)
        }
        HStack(spacing: 10) {
          HQNBtn(title: "保存提醒") { saveReminder() }
          HQNBtn(title: "取消", filled: false) { showReminderSheet = false }
        }
      }.padding(18)
    }
  }

  // MARK: 异常摘要（近30天，可复制；含健康数值，粘贴前确认接收方）
  private func anomalyLines(_ member: [String: Any], days: Int = 30) -> [String] {
    let mid = hqnStr(member, "id")
    let from = hqnDaysAgoStr(days - 1)
    var out: [(String, String)] = []
    for r in records where hqnStr(r, "memberId") == mid && hqnStr(r, "date") >= from {
      let when = hqnStr(r, "date") + " " + hqnStr(r, "time")
      switch hqnStr(r, "type") {
      case "bp":
        let g = JKLogic.gradeBP(sys: hqnNumOrNil(r, "systolic"),
                                dia: hqnNumOrNil(r, "diastolic"))
        if g.level == "warn" || g.level == "bad" {
          out.append((when, "\(when) 血压 \(Int(hqnNum(r, "systolic")))/\(Int(hqnNum(r, "diastolic")))（\(g.label)）"))
        }
      case "bs":
        let g = JKLogic.gradeBS(value: hqnNumOrNil(r, "value"),
                                measureType: hqnStr(r, "measureType"))
        if g.level == "warn" || g.level == "bad" {
          out.append((when, "\(when) 血糖 \(hqnTrimNum(hqnNum(r, "value"))) mmol/L（\(hqnStr(r, "measureType"))，\(g.label)）"))
        }
      case "weight":
        let bmi = hqnNumOrNil(r, "bmi")
          ?? JKLogic.bmiOf(weight: hqnNumOrNil(r, "weight"),
                           heightCm: hqnNumOrNil(member, "height"))
        let g = JKLogic.gradeBMI(bmi)
        if g.level == "warn" || g.level == "bad" {
          out.append((when, "\(when) 体重 \(hqnTrimNum(hqnNum(r, "weight"))) kg"
            + (bmi.map { " BMI \(hqnTrimNum($0))" } ?? "") + "（\(g.label)）"))
        }
      default: break
      }
    }
    return out.sorted { $0.0 > $1.0 }.map { $0.1 }
  }
  private func anomalySummaryText(_ member: [String: Any]) -> String {
    let lines = anomalyLines(member)
    let head = "家康记异常摘要 · \(hqnStr(member, "name"))（\(hqnStr(member, "relation"))）· 近30天共 \(lines.count) 条 · 生成于 \(hqnToday()) \(hqnNowTime())"
    if lines.isEmpty { return head + "\n近30天未发现明显异常记录。" }
    return head + "\n" + lines.prefix(20).joined(separator: "\n")
      + (lines.count > 20 ? "\n（仅列最近20条，共 \(lines.count) 条）" : "")
      + "\n注：健康管理参考，不构成医疗诊断。"
  }
  private func anomalySummaryCard(_ member: [String: Any]) -> some View {
    let lines = anomalyLines(member)
    return HQNCard {
      HStack {
        HQNTitle(t: "⚠️ 异常摘要（近30天）")
        Spacer()
        HQNBtn(title: "复制异常摘要", filled: false) {
          UIPasteboard.general.string = anomalySummaryText(member)
          msg = "✅ 异常摘要已复制（\(lines.count) 条），粘贴前确认接收方"
        }
      }
      if lines.isEmpty {
        hqnSmall("近30天未发现明显异常记录。")
      } else {
        hqnSmall("共 \(lines.count) 条异常，最近一条：\(lines[0])")
        ForEach(Array(lines.prefix(3).enumerated()), id: \.offset) { pair in
          hqnSmall(pair.element)
        }
      }
      hqnSmall("摘要含健康数值，复制后粘贴给谁先确认；仅供健康管理参考，不构成医疗诊断。")
    }
  }

  // MARK: 小组件摘要（App Group，隐私遮罩：只报计数，不报姓名/数值）
  private func writeWidgetSummary() {
    let anomalyCount = members.reduce(0) { $0 + anomalyLines($1, days: 7).count }
    let jsDow = Calendar.current.component(.weekday, from: Date()) - 1
    let todayCount = reminders.filter {
      hqnBool($0, "enabled") && JKLogic.normalizedDays($0).contains(jsDow)
    }.count
    DMWidgetSummary.write(
      key: "jk-widget-summary", title: "家康记",
      lines: ["成员 \(members.count) 人 · 数值 •••",
              "近7天异常 \(anomalyCount) 条",
              "今日提醒 \(todayCount) 条"],
      deepLink: "daminghq://jiakang")
  }

  // MARK: 加密信封导出 / 明文次级鉴权+确认 / 加密导入
  private var exportPasswordSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      HQNTitle(t: "🔒 设置备份密码")
      if !sheetMsg.isEmpty {
        Text(sheetMsg).font(.system(size: 13 * HQ_FS())).foregroundColor(.red)
      }
      hqnSmall("加密整库备份（PBKDF2+AES-GCM）。密码至少 6 位，导入时要输同一密码；忘了密码备份打不开，没有找回。信封只有新版总部能导入，安卓/网页版打不开。")
      SecureField("备份密码（至少 6 位）", text: $exportPassword)
        .padding(12).background(JKTheme.chipBg).cornerRadius(10)
      SecureField("再输一次", text: $exportPassword2)
        .padding(12).background(JKTheme.chipBg).cornerRadius(10)
      HStack(spacing: 10) {
        HQNBtn(title: "生成加密备份") {
          guard exportPassword.count >= 6 else {
            sheetMsg = "备份密码至少 6 位"; return
          }
          guard exportPassword == exportPassword2 else {
            sheetMsg = "两次输入不一致"; return
          }
          let pw = exportPassword
          exportPassword = ""; exportPassword2 = ""; sheetMsg = ""
          showExportPasswordSheet = false
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            exportEncryptedJSON(password: pw)
          }
        }
        HQNBtn(title: "取消", filled: false) {
          exportPassword = ""; exportPassword2 = ""; showExportPasswordSheet = false
        }
      }
      Spacer()
    }.padding(18)
  }
  private var importPasswordSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      HQNTitle(t: "🔒 输入备份密码")
      if !sheetMsg.isEmpty {
        Text(sheetMsg).font(.system(size: 13 * HQ_FS())).foregroundColor(.red)
      }
      hqnSmall("这是加密备份信封，输导出时设的密码解密后再确认整库覆盖。")
      SecureField("备份密码", text: $importPassword)
        .padding(12).background(JKTheme.chipBg).cornerRadius(10)
      HStack(spacing: 10) {
        HQNBtn(title: "解密") {
          guard let envelope = pendingEnvelope else {
            showImportPasswordSheet = false; return
          }
          guard let plain = DMEnvelope.open(envelope, password: importPassword) else {
            sheetMsg = "密码不对或文件损坏，未导入"; return
          }
          pendingEnvelope = nil; importPassword = ""; sheetMsg = ""
          showImportPasswordSheet = false
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            pendingImport = plain
            pendingImportPlain = false
            showImportConfirm = true
          }
        }
        HQNBtn(title: "取消", filled: false) {
          pendingEnvelope = nil; importPassword = ""; showImportPasswordSheet = false
        }
      }
      Spacer()
    }.padding(18)
  }
  private func exportEncryptedJSON(password: String) {
    let obj = JKLogic.exportObject(state: state)
    guard let plain = try? JSONSerialization.data(withJSONObject: obj,
                                                  options: [.prettyPrinted, .sortedKeys]),
          let sealed = DMEnvelope.seal(plaintext: plain, password: password, app: "大明家康记")
    else {
      msg = "⚠️ 加密备份生成失败，请重试"; return
    }
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("jiakangji-backup-encrypted.json")
    guard DMExport.writeVerified(sealed, to: url) else {
      msg = "⚠️ 导出失败：加密备份文件没写成，请重试"; return
    }
    DMExport.deliver(url) { msg = $0 }
    msg = "✅ 加密整库备份已生成，分享到邮箱/文件留存，密码另行记牢"
  }
  /// 明文导出：先次级鉴权（设备生物识别/密码），再明文确认弹窗
  private func confirmPlainExport(_ kind: String) {
    DMSecondaryAuth.authenticate(reason: "明文导出健康记录前验证") { ok in
      guard ok else { msg = "⚠️ 鉴权未通过，未导出"; return }
      pendingPlainExport = kind
      showPlainExportConfirm = true
    }
  }
  private func doPlainExport() {
    pendingPlainExport = ""
    if refreshExport() {
      DMExport.deliver(exportURL) { msg = $0 }
      msg = "✅ 明文 JSON 已生成（与安卓互通，未加密，只发可信的人）"
    } else {
      msg = "⚠️ 导出失败：JSON 文件没写成，请重试"
    }
  }
  private func confirmReportExport(_ kind: String) {
    guard reportFilesOK else {
      msg = kind == "pdf" ? "⚠️ PDF 没生成好，关掉预览重新生成报告再导出"
                          : "⚠️ HTML 没生成好，关掉预览重新生成报告再保存"
      return
    }
    DMSecondaryAuth.authenticate(reason: "明文导出健康报告前验证") { ok in
      guard ok else { msg = "⚠️ 鉴权未通过，未导出"; return }
      pendingReportExport = kind
      showReportPlainConfirm = true
    }
  }
  private func doReportExport() {
    let kind = pendingReportExport
    pendingReportExport = ""
    DMExport.deliver(kind == "pdf" ? reportPDFURL : reportFileURL) { msg = $0 }
  }

  // MARK: 同步冲突独立副本文件（可复制 / 可恢复败者，不随日志清空消失）
  private var conflictCopyDir: URL {
    hqnDocURL("jk-conflict-copies")
  }
  private func conflictCopyFiles() -> [URL] {
    let files = (try? FileManager.default.contentsOfDirectory(
      at: conflictCopyDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    return files.filter { $0.pathExtension == "json" }
      .sorted { $0.lastPathComponent > $1.lastPathComponent }
  }
  /// 冲突败者整批存独立副本文件，返回文件名（失败 nil）
  @discardableResult
  private func saveConflictCopy(conflicts: [[String: Any]]) -> String? {
    guard !conflicts.isEmpty else { return nil }
    try? FileManager.default.createDirectory(at: conflictCopyDir,
                                             withIntermediateDirectories: true)
    let stamp = hqnFmtDate(Date(), "yyyyMMdd-HHmmss")
    let name = "jk-conflict-\(stamp)-\(UUID().uuidString.prefix(6)).json"
    let obj: [String: Any] = [
      "format": "daming-jiakang-conflict-copy", "version": 1,
      "exportedAt": hqnNowMs(), "conflicts": conflicts,
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: obj,
                                                 options: [.prettyPrinted, .sortedKeys])
    else { return nil }
    let url = conflictCopyDir.appendingPathComponent(name)
    do {
      try data.write(to: url, options: [.atomic,
                                        .completeFileProtectionUntilFirstUserAuthentication])
      hqnExcludeFromBackup(url)
      conflictCopyStamp += 1
      return name
    } catch { return nil }
  }
  private func copyConflictCopy(_ url: URL) {
    // 复制上限 5MB：先查大小再读，大文件不整读进内存/剪贴板
    let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int ?? 0
    guard size <= 5 * 1024 * 1024 else {
      msg = "⚠️ 冲突副本 \(HQFileSize.format(size)) 超过复制上限 5MB，未复制；请用恢复副本或导出备份处理"
      return
    }
    guard let data = try? Data(contentsOf: url),
          let text = String(data: data, encoding: .utf8) else {
      msg = "⚠️ 冲突副本读不到，未复制"; return
    }
    UIPasteboard.general.string = text
    msg = "✅ 冲突副本已复制（\(url.lastPathComponent)），含健康记录，粘贴前确认接收方"
  }
  /// 恢复副本里的败者版本：按集合+id 覆盖回本机并清对应墓碑，随后自动同步
  private func restoreConflictCopy(_ url: URL) {
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      msg = "⚠️ 冲突副本损坏，未恢复"; return
    }
    let conflicts = hqnArr(obj, "conflicts")
    var restored = 0
    commit { s in
      for cf in conflicts {
        let collection = hqnStr(cf, "collection")
        let id = hqnStr(cf, "id")
        guard ["members", "records", "reminders", "medLogs"].contains(collection),
              !id.isEmpty, var loser = cf["loser"] as? [String: Any] else { continue }
        loser["updatedAt"] = hqnNowMs()
        var arr = hqnArr(s, collection)
        if let i = arr.firstIndex(where: { hqnStr($0, "id") == id }) {
          arr[i] = loser
        } else {
          arr.append(loser)
        }
        s[collection] = arr
        s["deleted"] = hqnArr(s, "deleted").filter {
          !(hqnStr($0, "collection") == collection && hqnStr($0, "id") == id)
        }
        restored += 1
      }
    }
    msg = restored > 0
      ? "✅ 已从冲突副本恢复 \(restored) 条败者版本，将自动同步"
      : "⚠️ 冲突副本里没有可恢复的败者版本"
  }

  // MARK: 本地读写
  private func loadOnce() {
    guard !loaded else { return }
    loaded = true
    let raw = hqnLoad(fileName)
    state = JKLogic.normalize(raw)
    // 存量口径迁移（tags/days/measureKind/性别）落盘一次
    hqnSaveExcluded(fileName, state)
    let prefs = state["prefs"] as? [String: Any] ?? [:]
    selectedMemberId = hqnStr(prefs, "currentMemberId")
    if !members.contains(where: { hqnStr($0, "id") == selectedMemberId }) {
      selectedMemberId = members.first.map { hqnStr($0, "id") } ?? ""
    }
    rptMemberId = selectedMemberId
    let hadSyncState = FileManager.default.fileExists(atPath: hqnDocURL(syncStateFile).path)
    let syncState = loadSyncState()
    // 存量用户旧版“填口令即开启”：无同步状态文件且已有口令时迁移为开启，避免升级后静默停同步
    syncEnabled = hqnBool(syncState, "enabled")
      || (!hadSyncState && !syncKey.trimmingCharacters(in: .whitespaces).isEmpty)
    if syncEnabled && !hqnBool(syncState, "enabled") {
      saveSyncStateField("enabled", true)
    }
    endpointText = hqnStr(syncState, "endpoint").isEmpty
      ? defaultEndpoint : hqnStr(syncState, "endpoint")
    lastSyncAt = Int64(hqnNum(syncState, "lastSyncAt"))
    serverSeqText = hqnStr(syncState, "lastServerSeq")
    hasFirstBackup = FileManager.default.fileExists(atPath: hqnDocURL(backupFile).path)
    hqnExcludeFromBackup(hqnDocURL(fileName))
    hqnExcludeFromBackup(hqnDocURL(syncStateFile))
    writeWidgetSummary()
    scheduleReminderNotifications()
    // 自动同步：进入模块 3 秒后（照安卓 initAuto）
    scheduleAutoSync(delay: 3)
    // 联网恢复触发
    // 必须持有 monitor：局部变量出作用域就释放，联网恢复触发会静默失效
    let monitor = NWPathMonitor()
    pathMonitor = monitor
    monitor.pathUpdateHandler = { path in
      if path.status == .satisfied {
        DispatchQueue.main.async { scheduleAutoSync(delay: 1) }
      }
    }
    monitor.start(queue: DispatchQueue(label: "jk-network-monitor"))
    hasImportBackup = FileManager.default.fileExists(
      atPath: hqnDocURL(importBackupFile).path)
    // 静默检查更新（2.5 秒，照安卓）
    Task {
      try? await Task.sleep(nanoseconds: 2_500_000_000)
      await checkUpdate(silent: true)
    }
  }
  private func commit(_ mutate: (inout [String: Any]) -> Void, markDirty: Bool = true) {
    // 导出文件只在点导出时刷新（按钮已 refreshExport），不在每次提交全量写一遍；
    // 本地通知只在成员/提醒真变了才重排，记一条血压不用重排全部通知。
    func reminderFingerprint(_ st: [String: Any]) -> Data? {
      try? JSONSerialization.data(
        withJSONObject: [hqnArr(st, "members"), hqnArr(st, "reminders")],
        options: [.sortedKeys])
    }
    let before = reminderFingerprint(state)
    var s = state
    mutate(&s)
    state = JKLogic.normalize(s)
    hqnSaveExcluded(fileName, state)
    if reminderFingerprint(state) != before { scheduleReminderNotifications() }
    writeWidgetSummary()
    if markDirty { scheduleAutoSync(delay: 5) } // 变更防抖 5 秒
  }

  // MARK: 本地通知真推送（UNUserNotificationCenter，按星期+时间周重复）
  private func requestReminderNotifications() {
    let center = UNUserNotificationCenter.current()
    center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
      DispatchQueue.main.async {
        notifMsg = granted ? "通知已开启，到点会推送提醒。"
          : "通知未开启，请到系统设置里允许本 App 通知。"
        if granted { scheduleReminderNotifications() }
      }
    }
  }
  private func scheduleReminderNotifications() {
    let center = UNUserNotificationCenter.current()
    let enabled = reminders.filter { hqnBool($0, "enabled") }
    center.getNotificationSettings { settings in
      guard settings.authorizationStatus == .authorized
        || settings.authorizationStatus == .provisional else { return }
      center.getPendingNotificationRequests { pending in
        let stale = pending.map { $0.identifier }.filter { $0.hasPrefix("jk-rem-") }
        center.removePendingNotificationRequests(withIdentifiers: stale)
        var count = 0
        var truncated = false
        for r in enabled {
          let parts = hqnStr(r, "time").split(separator: ":").compactMap { Int($0) }
          let hour = parts.first ?? 8, minute = parts.count > 1 ? parts[1] : 0
          let memberName = members.first {
            hqnStr($0, "id") == hqnStr(r, "memberId")
          }.map { hqnStr($0, "name") } ?? ""
          for jsDow in JKLogic.normalizedDays(r) {
            if count >= 60 { truncated = true; break } // iOS 待发通知上限保护
            count += 1
            let content = UNMutableNotificationContent()
            content.title = "家康记提醒"
            content.body = (memberName.isEmpty ? "" : memberName + " · ")
              + reminderTitle(r) + "（" + hqnStr(r, "time") + "）"
            content.sound = .default
            var comps = DateComponents()
            comps.weekday = jsDow + 1 // JS 0=周日 → iOS 1=周日
            comps.hour = hour; comps.minute = minute
            let trigger = UNCalendarNotificationTrigger(
              dateMatching: comps, repeats: true)
            let req = UNNotificationRequest(
              identifier: "jk-rem-\(hqnStr(r, "id"))-\(jsDow)",
              content: content, trigger: trigger)
            center.add(req)
          }
        }
        DispatchQueue.main.async { notifTruncated = truncated }
      }
    }
  }
  private func tombstone(_ s: inout [String: Any], _ collection: String, _ id: String) {
    var del = hqnArr(s, "deleted")
    if let i = del.firstIndex(where: {
      hqnStr($0, "collection") == collection && hqnStr($0, "id") == id
    }) {
      del[i]["deletedAt"] = max(hqnNum(del[i], "deletedAt"), Double(hqnNowMs()))
    } else {
      del.append(["collection": collection, "id": id, "deletedAt": hqnNowMs()])
    }
    s["deleted"] = del
  }
  @discardableResult
  private func refreshExport() -> Bool {
    let obj = JKLogic.exportObject(state: state)
    guard let data = try? JSONSerialization.data(withJSONObject: obj,
                                              options: [.prettyPrinted, .sortedKeys]) else { return false }
    return DMExport.writeVerified(data, to: exportURL)
  }
  private func selectMember(_ id: String) {
    selectedMemberId = id
    rptMemberId = id
    commit({ s in
      var prefs = s["prefs"] as? [String: Any] ?? [:]
      prefs["currentMemberId"] = id
      s["prefs"] = prefs
    }, markDirty: false)
  }

  // MARK: 成员增删改
  private func openNewMember() {
    editingMemberId = ""
    mName = ""; mRelation = "本人"; mAge = ""; mGender = "男"
    mTags = []; mHeight = ""; mNote = ""
    sheetMsg = ""; showMemberSheet = true
  }
  private func openEditMember(_ m: [String: Any]) {
    editingMemberId = hqnStr(m, "id")
    mName = hqnStr(m, "name"); mRelation = hqnStr(m, "relation")
    mAge = hqnNumOrNil(m, "age").map { "\(Int($0))" } ?? ""
    mGender = hqnStr(m, "gender") == "女" ? "女" : "男"
    mTags = JKLogic.memberTags(m)
    mHeight = hqnNumOrNil(m, "height").map { hqnTrimNum($0) } ?? ""
    mNote = hqnStr(m, "note")
    sheetMsg = ""; showMemberSheet = true
  }
  private func saveMember() {
    let name = mName.trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty else { sheetMsg = "成员姓名不能为空"; return }
    // 年龄/身高填了就必须合法，不静默清成空（编辑时误填会丢原值）
    if !mAge.trimmingCharacters(in: .whitespaces).isEmpty {
      guard let a = Double(mAge), (0...150).contains(a) else {
        sheetMsg = "年龄要填 0–150 的数字，或留空"; return
      }
    }
    if !mHeight.trimmingCharacters(in: .whitespaces).isEmpty {
      guard let h = Double(mHeight), (50...250).contains(h) else {
        sheetMsg = "身高要填 50–250 cm，或留空"; return
      }
    }
    let now = hqnNowMs()
    if editingMemberId.isEmpty {
      let id = "mb_" + UUID().uuidString
      let color = JKLogic.pickColor(members.count)
      commit { s in
        var a = hqnArr(s, "members")
        a.append([
          "id": id, "name": name, "relation": mRelation,
          "age": Double(mAge).map { $0 as Any } ?? NSNull(),
          "gender": mGender, "tags": mTags, "conditions": mTags.joined(separator: "、"),
          "height": Double(mHeight).map { $0 as Any } ?? NSNull(),
          "color": color, "note": mNote, "createdAt": now, "updatedAt": now,
        ])
        s["members"] = a
        var prefs = s["prefs"] as? [String: Any] ?? [:]
        if hqnStr(prefs, "currentMemberId").isEmpty { prefs["currentMemberId"] = id }
        s["prefs"] = prefs
      }
      selectedMemberId = id
      rptMemberId = id
    } else {
      let eid = editingMemberId
      commit { s in
        s["members"] = hqnArr(s, "members").map { m in
          guard hqnStr(m, "id") == eid else { return m }
          var x = m
          x["name"] = name; x["relation"] = mRelation
          x["age"] = Double(mAge).map { $0 as Any } ?? NSNull()
          x["gender"] = mGender; x["tags"] = mTags
          x["conditions"] = mTags.joined(separator: "、")
          x["height"] = Double(mHeight).map { $0 as Any } ?? NSNull()
          x["note"] = mNote; x["updatedAt"] = now
          return x
        }
        // 身高变更后历史 BMI 在 normalize 里统一重算（recomputeBmi）
      }
    }
    showMemberSheet = false
    msg = "✅ 成员已保存"
  }
  private func deleteMember(_ id: String) {
    deleteMemberConfirmId = ""
    guard !id.isEmpty else { return }
    commit { s in
      for r in hqnArr(s, "records") where hqnStr(r, "memberId") == id {
        tombstone(&s, "records", hqnStr(r, "id"))
      }
      for r in hqnArr(s, "reminders") where hqnStr(r, "memberId") == id {
        tombstone(&s, "reminders", hqnStr(r, "id"))
      }
      for r in hqnArr(s, "medLogs") where hqnStr(r, "memberId") == id {
        tombstone(&s, "medLogs", hqnStr(r, "id"))
      }
      tombstone(&s, "members", id)
      s["members"] = hqnArr(s, "members").filter { hqnStr($0, "id") != id }
      s["records"] = hqnArr(s, "records").filter { hqnStr($0, "memberId") != id }
      s["reminders"] = hqnArr(s, "reminders").filter { hqnStr($0, "memberId") != id }
      s["medLogs"] = hqnArr(s, "medLogs").filter { hqnStr($0, "memberId") != id }
      var prefs = s["prefs"] as? [String: Any] ?? [:]
      if hqnStr(prefs, "currentMemberId") == id {
        prefs["currentMemberId"] = hqnArr(s, "members").first
          .map { hqnStr($0, "id") as Any } ?? NSNull()
      }
      s["prefs"] = prefs
    }
    selectedMemberId = members.first.map { hqnStr($0, "id") } ?? ""
    rptMemberId = selectedMemberId
    msg = "✅ 成员已删除（级联墓碑同步）"
  }

  // MARK: 记录增删改（范围校验照安卓）
  private func openNewRecord(type: String) {
    editingRecordId = ""
    rType = type; rDateTime = Date()
    rSystolic = ""; rDiastolic = ""; rPulse = ""; rValue = ""
    rMeasureType = "空腹"; rWeight = ""; rWaist = ""; rNote = ""
    sheetMsg = ""; showRecordSheet = true
  }
  private func openEditRecord(_ r: [String: Any]) {
    editingRecordId = hqnStr(r, "id")
    rType = hqnStr(r, "type")
    rDateTime = hqnDateTime(hqnStr(r, "date"), hqnStr(r, "time"))
    rSystolic = hqnNumOrNil(r, "systolic").map { "\(Int($0))" } ?? ""
    rDiastolic = hqnNumOrNil(r, "diastolic").map { "\(Int($0))" } ?? ""
    rPulse = hqnNumOrNil(r, "pulse").map { "\(Int($0))" } ?? ""
    rValue = hqnNumOrNil(r, "value").map { hqnTrimNum($0) } ?? ""
    rMeasureType = hqnStr(r, "measureType").isEmpty ? "空腹" : hqnStr(r, "measureType")
    rWeight = hqnNumOrNil(r, "weight").map { hqnTrimNum($0) } ?? ""
    rWaist = hqnNumOrNil(r, "waist").map { hqnTrimNum($0) } ?? ""
    rNote = hqnStr(r, "note")
    sheetMsg = ""; showRecordSheet = true
  }
  private func saveRecord() {
    guard let m = currentMember else { return }
    // 合理范围校验（血压 40–300/20–200、血糖 1–40、体重 10–400）
    if rType == "bp" {
      guard let sys = Double(rSystolic), (40...300).contains(sys) else {
        sheetMsg = "收缩压要在 40–300 之间"; return
      }
      guard let dia = Double(rDiastolic), (20...200).contains(dia) else {
        sheetMsg = "舒张压要在 20–200 之间"; return
      }
      guard sys > dia else { sheetMsg = "收缩压应大于舒张压，检查一下是不是填反了"; return }
      if !rPulse.trimmingCharacters(in: .whitespaces).isEmpty {
        guard let pu = Double(rPulse), (20...250).contains(pu) else {
          sheetMsg = "脉搏要填 20–250，或留空"; return
        }
      }
    } else if rType == "bs" {
      guard let v = Double(rValue), (1...40).contains(v) else {
        sheetMsg = "血糖要在 1–40 mmol/L 之间"; return
      }
    } else {
      guard let w = Double(rWeight), (10...400).contains(w) else {
        sheetMsg = "体重要在 10–400 kg 之间"; return
      }
      if !rWaist.trimmingCharacters(in: .whitespaces).isEmpty {
        guard let wa = Double(rWaist), (30...300).contains(wa) else {
          sheetMsg = "腰围要填 30–300 cm，或留空"; return
        }
      }
    }
    let now = hqnNowMs()
    let date = hqnFmtDate(rDateTime, "yyyy-MM-dd")
    let time = hqnFmtDate(rDateTime, "HH:mm")
    func fill(_ rec: inout [String: Any]) {
      rec["date"] = date; rec["time"] = time; rec["note"] = rNote; rec["updatedAt"] = now
      if rType == "bp" {
        rec["systolic"] = Double(rSystolic) ?? NSNull()
        rec["diastolic"] = Double(rDiastolic) ?? NSNull()
        rec["pulse"] = Double(rPulse).map { $0 as Any } ?? NSNull()
      } else if rType == "bs" {
        rec["value"] = Double(rValue) ?? NSNull()
        rec["measureType"] = rMeasureType
      } else {
        rec["weight"] = Double(rWeight) ?? NSNull()
        rec["waist"] = Double(rWaist).map { $0 as Any } ?? NSNull()
        rec["bmi"] = JKLogic.bmiOf(weight: Double(rWeight),
                                   heightCm: hqnNumOrNil(m, "height"))
          .map { $0 as Any } ?? NSNull()
      }
    }
    if editingRecordId.isEmpty {
      var rec: [String: Any] = [
        "id": "rc_" + UUID().uuidString, "memberId": hqnStr(m, "id"), "type": rType,
        "createdAt": now,
      ]
      fill(&rec)
      commit { s in var a = hqnArr(s, "records"); a.append(rec); s["records"] = a }
    } else {
      let eid = editingRecordId
      commit { s in
        s["records"] = hqnArr(s, "records").map { r in
          guard hqnStr(r, "id") == eid else { return r }
          var x = r; fill(&x); return x
        }
      }
    }
    showRecordSheet = false
    msg = "✅ 记录已保存"
  }
  private func deleteRecord(_ id: String) {
    commit { s in
      s["records"] = hqnArr(s, "records").filter { hqnStr($0, "id") != id }
      tombstone(&s, "records", id)
    }
  }

  // MARK: 提醒增删改 / 打卡撤销
  private func openNewReminder(type: String = "med") {
    editingReminderId = ""
    rmType = type; rmTitle = ""; rmMedicine = ""; rmDosage = ""
    rmMeasureKind = "血压"; rmDays = [0, 1, 2, 3, 4, 5, 6]
    var comps = DateComponents(); comps.hour = 8; comps.minute = 0
    rmTimeDate = Calendar.current.date(from: comps) ?? Date()
    sheetMsg = ""; showReminderSheet = true
  }
  private func openEditReminder(_ r: [String: Any]) {
    editingReminderId = hqnStr(r, "id")
    rmType = hqnStr(r, "type"); rmTitle = hqnStr(r, "title")
    rmMedicine = hqnStr(r, "medicine"); rmDosage = hqnStr(r, "dosage")
    rmMeasureKind = JKLogic.measureKindCN(hqnStr(r, "measureKind"))
    rmDays = JKLogic.normalizedDays(r)
    let parts = hqnStr(r, "time").split(separator: ":").compactMap { Int($0) }
    var comps = DateComponents()
    comps.hour = parts.first ?? 8; comps.minute = parts.count > 1 ? parts[1] : 0
    rmTimeDate = Calendar.current.date(from: comps) ?? Date()
    sheetMsg = ""; showReminderSheet = true
  }
  private func saveReminder() {
    guard let m = currentMember else { return }
    guard !rmDays.isEmpty else { sheetMsg = "至少选一个星期几"; return }
    if rmType == "med",
       rmMedicine.trimmingCharacters(in: .whitespaces).isEmpty,
       rmTitle.trimmingCharacters(in: .whitespaces).isEmpty {
      sheetMsg = "药品和标题至少填一个，不然提醒不知道提醒什么"; return
    }
    let now = hqnNowMs()
    let time = hqnFmtDate(rmTimeDate, "HH:mm")
    func fill(_ rem: inout [String: Any]) {
      rem["type"] = rmType; rem["title"] = rmTitle.trimmingCharacters(in: .whitespaces)
      rem["time"] = time
      rem["medicine"] = rmType == "med" ? rmMedicine : ""
      rem["dosage"] = rmType == "med" ? rmDosage : ""
      rem["measureKind"] = rmType == "measure" ? rmMeasureKind : "血压"
      rem["days"] = rmDays.sorted()
      rem["updatedAt"] = now
    }
    if editingReminderId.isEmpty {
      var rem: [String: Any] = [
        "id": "rm_" + UUID().uuidString, "memberId": hqnStr(m, "id"),
        "enabled": true, "createdAt": now,
      ]
      fill(&rem)
      commit { s in var a = hqnArr(s, "reminders"); a.append(rem); s["reminders"] = a }
    } else {
      let eid = editingReminderId
      commit { s in
        s["reminders"] = hqnArr(s, "reminders").map { r in
          guard hqnStr(r, "id") == eid else { return r }
          var x = r; fill(&x); return x
        }
      }
    }
    showReminderSheet = false
    msg = "✅ 提醒已保存"
    // 首次加提醒时若通知还没授权，主动申请一次，不然提醒排不上还以为排上了
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      if settings.authorizationStatus == .notDetermined {
        DispatchQueue.main.async { requestReminderNotifications() }
      }
    }
  }
  private func toggleReminder(_ id: String, _ on: Bool) {
    commit { s in
      s["reminders"] = hqnArr(s, "reminders").map { r in
        guard hqnStr(r, "id") == id else { return r }
        var x = r; x["enabled"] = on; x["updatedAt"] = hqnNowMs(); return x
      }
    }
  }
  private func deleteReminder(_ id: String) {
    commit { s in
      for l in hqnArr(s, "medLogs") where hqnStr(l, "reminderId") == id {
        tombstone(&s, "medLogs", hqnStr(l, "id"))
      }
      tombstone(&s, "reminders", id)
      s["reminders"] = hqnArr(s, "reminders").filter { hqnStr($0, "id") != id }
      s["medLogs"] = hqnArr(s, "medLogs").filter { hqnStr($0, "reminderId") != id }
    }
  }
  /// 打卡切换式（照 db.js markTaken：已打卡再点撤销并打墓碑）
  private func toggleTaken(_ reminder: [String: Any]) {
    let rid = hqnStr(reminder, "id")
    let today = hqnToday()
    let exist = medLogs.filter {
      hqnStr($0, "reminderId") == rid && hqnStr($0, "date") == today
    }
    commit { s in
      if !exist.isEmpty {
        for l in exist { tombstone(&s, "medLogs", hqnStr(l, "id")) }
        s["medLogs"] = hqnArr(s, "medLogs").filter {
          !(hqnStr($0, "reminderId") == rid && hqnStr($0, "date") == today)
        }
      } else {
        var a = hqnArr(s, "medLogs")
        let now = hqnNowMs()
        a.append(["id": "lg_" + UUID().uuidString, "reminderId": rid,
                  "memberId": hqnStr(reminder, "memberId"), "date": today,
                  "time": hqnNowTime(), "createdAt": now, "updatedAt": now])
        s["medLogs"] = a
      }
    }
    msg = exist.isEmpty ? "✅ 已打卡" : "已撤销打卡"
  }

  // MARK: 报告生成 / 打印 / PDF
  private func generateReport() {
    // 先作废上一份报告文件状态：本次生成失败时不拿旧成员/旧周期报告冒充新报告导出
    reportFilesOK = false
    // 防错位：生成对象必须与页面所选一致；所选已不在成员表才回落并同步回页面状态
    guard let m = members.first(where: { hqnStr($0, "id") == rptMemberId })
      ?? currentMember else {
      msg = "先添加成员"; return
    }
    if rptMemberId != hqnStr(m, "id") { rptMemberId = hqnStr(m, "id") }
    guard let html = JKReport.build(member: m, records: records, type: rptType, days: rptRange) else {
      msg = "该周期内没有可分析的数据"; return
    }
    reportHTML = html
    reportFilesOK = false
    let htmlOK = DMExport.writeVerified(Data(html.utf8), to: reportFileURL)
    // HTML -> PDF（打印渲染器）
    let formatter = UIMarkupTextPrintFormatter(markupText: html)
    let renderer = UIPrintPageRenderer()
    renderer.addPrintFormatter(formatter, startingAtPageAt: 0)
    let pageRect = CGRect(x: 0, y: 0, width: 595.2, height: 841.8) // A4
    renderer.setValue(pageRect, forKey: "paperRect")
    renderer.setValue(pageRect.insetBy(dx: 36, dy: 36), forKey: "printableRect")
    let pdfData = NSMutableData()
    UIGraphicsBeginPDFContextToData(pdfData, pageRect, nil)
    for i in 0..<renderer.numberOfPages {
      UIGraphicsBeginPDFPage()
      renderer.drawPage(at: i, in: UIGraphicsGetPDFContextBounds())
    }
    UIGraphicsEndPDFContext()
    let pdfOK = DMExport.writeVerified(pdfData as Data, to: reportPDFURL)
    reportFilesOK = htmlOK && pdfOK
    if !reportFilesOK { msg = "⚠️ 报告文件没写成（HTML \(htmlOK ? "好" : "失败")/PDF \(pdfOK ? "好" : "失败")），预览可看，导出请重试生成" }
  }
  private func printReport() {
    let controller = UIPrintInteractionController.shared
    let info = UIPrintInfo(dictionary: nil)
    info.outputType = .general
    info.jobName = "家康记健康报告单"
    controller.printInfo = info
    controller.printFormatter = UIMarkupTextPrintFormatter(markupText: reportHTML)
    controller.present(animated: true, completionHandler: nil)
  }

  // MARK: 导入 / 清空 / 演示
  private func doImport() {
    guard let data = pendingImport else { return }
    pendingImport = nil
    pendingImportPlain = false
    guard let obj = try? JSONSerialization.jsonObject(with: data),
          let root = obj as? [String: Any],
          root["members"] as? [Any] != nil,
          root["records"] as? [Any] != nil,
          root["reminders"] as? [Any] != nil,
          root["medLogs"] as? [Any] != nil else {
      // 四集合缺一即拒：残缺备份导入会把缺的那类数据清零
      msg = "导入失败：备份文件不完整（成员/记录/提醒/打卡缺一类），未覆盖现有数据"
      return
    }
    // 导入前自动快照，导错了能一键回来
    if let snap = try? JSONSerialization.data(
      withJSONObject: JKLogic.exportObject(state: state),
      options: [.prettyPrinted, .sortedKeys]) {
      let url = hqnDocURL(importBackupFile)
      try? snap.write(to: url, options: [.atomic])
      hqnExcludeFromBackup(url)
      hasImportBackup = true
    }
    var s = JKLogic.normalize(root)
    // 墓碑保留本机（照安卓 importJson 不动 sync 墓碑口径）
    s["deleted"] = hqnArr(state, "deleted")
    state = s
    hqnSaveExcluded(fileName, state)
    let prefId = hqnStr(s["prefs"] as? [String: Any] ?? [:], "currentMemberId")
    selectedMemberId = members.contains { hqnStr($0, "id") == prefId }
      ? prefId : (members.first.map { hqnStr($0, "id") } ?? "")
    rptMemberId = selectedMemberId
    writeWidgetSummary()
    scheduleAutoSync(delay: 5)
    scheduleReminderNotifications()
    msg = "✅ 导入完成（成员 \(members.count) · 记录 \(records.count) · 提醒 \(reminders.count)）"
  }
  private func clearAll() {
    state = JKLogic.normalize([
      "version": 1, "members": [[String: Any]](), "records": [[String: Any]](),
      "reminders": [[String: Any]](), "medLogs": [[String: Any]](),
      "deleted": hqnArr(state, "deleted"),
      "prefs": ["currentMemberId": NSNull(), "seeded": false],
    ])
    hqnSaveExcluded(fileName, state)
    selectedMemberId = ""; rptMemberId = ""
    writeWidgetSummary()
    scheduleReminderNotifications()
    if syncEnabled {
      // 不关同步的话下次自动同步会把云端数据合并回来，清空等于没清
      syncEnabled = false; saveSyncStateField("enabled", false)
      msg = "已清空本机全部数据，并已关闭云同步（云端数据还在，重新开启同步即可恢复）"
    } else {
      msg = "已清空全部数据（云端仍可同步恢复）"
    }
  }
  /// 30 天演示数据（照 db.js seedDemo 结构，随机生成）
  private func seedDemo() {
    let now = hqnNowMs()
    func member(_ name: String, _ relation: String, _ age: Int, _ gender: String,
                _ tags: [String], _ height: Double, _ color: String) -> [String: Any] {
      ["id": "mb_" + UUID().uuidString, "name": name, "relation": relation, "age": age,
       "gender": gender, "tags": tags, "conditions": tags.joined(separator: "、"),
       "height": height, "color": color, "note": "", "createdAt": now, "updatedAt": now]
    }
    let dad = member("张建国", "父亲", 68, "男", ["高血压", "2型糖尿病"], 172, "#3B82F6")
    let mom = member("李秀兰", "母亲", 64, "女", ["高血压"], 158, "#2AA9A0")
    let me = member("张小明", "本人", 36, "男", [], 176, "#F59E0B")
    var recs: [[String: Any]] = []
    func addRec(_ memberId: String, _ type: String, _ daysAgo: Int, _ time: String,
                _ fields: [String: Any]) {
      var r: [String: Any] = [
        "id": "rc_" + UUID().uuidString, "memberId": memberId, "type": type,
        "date": hqnDaysAgoStr(daysAgo), "time": time, "note": "",
        "createdAt": now, "updatedAt": now,
      ]
      for (k, v) in fields { r[k] = v }
      recs.append(r)
    }
    func rnd(_ a: Double, _ b: Double) -> Double {
      hqnRound1(a + Double.random(in: 0...(b - a)))
    }
    func rint(_ a: Int, _ b: Int) -> Int { Int.random(in: a...b) }
    let dadId = hqnStr(dad, "id"), momId = hqnStr(mom, "id"), meId = hqnStr(me, "id")
    for i in stride(from: 29, through: 0, by: -1) {
      if Double.random(in: 0...1) > 0.15 {
        addRec(dadId, "bp", i, "07:20",
               ["systolic": rint(128, 152), "diastolic": rint(80, 94), "pulse": rint(68, 82)])
      }
      if Double.random(in: 0...1) > 0.35 {
        addRec(dadId, "bp", i, "19:40",
               ["systolic": rint(130, 158), "diastolic": rint(82, 96), "pulse": rint(70, 86)])
      }
      if i % 2 == 0 {
        addRec(dadId, "bs", i, "06:50", ["value": rnd(6.2, 8.4), "measureType": "空腹"])
      }
      if i % 2 == 1 {
        addRec(dadId, "bs", i, "20:30", ["value": rnd(8.0, 12.5), "measureType": "餐后2h"])
      }
      if i % 3 == 0 {
        addRec(dadId, "weight", i, "07:00", ["weight": rnd(71.5, 74.5), "waist": rnd(92, 96)])
      }
    }
    for j in stride(from: 29, through: 0, by: -1) {
      if j % 2 == 0 {
        addRec(momId, "bp", j, "08:00",
               ["systolic": rint(124, 142), "diastolic": rint(78, 90), "pulse": rint(66, 80)])
      }
      if j % 5 == 0 {
        addRec(momId, "weight", j, "08:10", ["weight": rnd(57, 60), "waist": rnd(78, 82)])
      }
    }
    for k in stride(from: 29, through: 0, by: -2) {
      addRec(meId, "weight", k, "07:10", ["weight": rnd(73, 77), "waist": rnd(84, 88)])
      if k % 4 == 0 {
        addRec(meId, "bs", k, "07:15", ["value": rnd(4.6, 6.0), "measureType": "空腹"])
      }
    }
    func reminder(_ memberId: String, _ type: String, _ title: String, _ time: String,
                  _ extra: [String: Any], _ days: [Int] = [0, 1, 2, 3, 4, 5, 6]) -> [String: Any] {
      var r: [String: Any] = [
        "id": "rm_" + UUID().uuidString, "memberId": memberId, "type": type,
        "title": title, "time": time, "medicine": "", "dosage": "",
        "measureKind": "血压", "days": days, "enabled": true,
        "createdAt": now, "updatedAt": now,
      ]
      for (k, v) in extra { r[k] = v }
      return r
    }
    let rems = [
      reminder(dadId, "med", "氨氯地平", "07:00", ["medicine": "氨氯地平片", "dosage": "5mg · 1片"]),
      reminder(dadId, "med", "二甲双胍", "07:30", ["medicine": "二甲双胍片", "dosage": "0.5g · 1片"]),
      reminder(dadId, "med", "二甲双胍", "19:30", ["medicine": "二甲双胍片", "dosage": "0.5g · 1片"]),
      reminder(dadId, "measure", "晨起血压", "07:20", ["measureKind": "血压"]),
      reminder(dadId, "measure", "睡前血压", "21:30", ["measureKind": "血压"]),
      reminder(momId, "measure", "晨起血压", "08:00", ["measureKind": "血压"]),
      reminder(meId, "measure", "每周称重", "07:10", ["measureKind": "体重"], [1, 4]),
    ]
    var logs: [[String: Any]] = []
    for rem in rems where hqnStr(rem, "type") == "med" {
      for n in stride(from: 25, through: 1, by: -1) where Double.random(in: 0...1) < 0.88 {
        logs.append(["id": "lg_" + UUID().uuidString, "reminderId": hqnStr(rem, "id"),
                     "memberId": dadId, "date": hqnDaysAgoStr(n),
                     "time": hqnStr(rem, "time"), "createdAt": now, "updatedAt": now])
      }
    }
    state = JKLogic.normalize([
      "version": 1, "members": [dad, mom, me], "records": recs, "reminders": rems,
      "medLogs": logs, "deleted": hqnArr(state, "deleted"),
      "prefs": ["currentMemberId": dadId, "seeded": true],
    ])
    hqnSaveExcluded(fileName, state)
    selectedMemberId = dadId; rptMemberId = dadId
    writeWidgetSummary()
    scheduleReminderNotifications()
    if syncEnabled {
      // 演示数据不能同步上云污染安卓端，真数据也不能被合并回来混在一起
      syncEnabled = false; saveSyncStateField("enabled", false)
      msg = "✅ 演示数据已载入（30 天），已自动关闭云同步防演示数据上云；看完清空后重新开启同步拉真数据"
    } else {
      msg = "✅ 演示数据已载入（30 天），随时可在「我的」清空"
    }
  }

  // MARK: 检查更新（公开 version.json，只读）
  private func checkUpdate(silent: Bool = false) async {
    guard let url = URL(string: "https://jk.vi.gs/App/version.json") else { return }
    do {
      var req = URLRequest(url: url)
      req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
      req.timeoutInterval = 8
      let (data, resp) = try await URLSession.shared.data(for: req)
      guard (resp as? HTTPURLResponse)?.statusCode == 200,
            let obj = try? JSONSerialization.jsonObject(with: data),
            let root = obj as? [String: Any] else { throw URLError(.badServerResponse) }
      let remote = hqnStr(root, "version")
      let remoteCode = Int(hqnNum(root, "versionCode"))
      // 清单缺版本号/versionCode 不报「已是最新」假成功，按检查失败处理
      guard remoteCode > 0, !remote.isEmpty else { throw URLError(.badServerResponse) }
      if remoteCode > JK_VERSION_CODE {
        updateMsg = "发现新版本 v\(remote)，请更新总部 App 或用网页版"
        if !silent { msg = updateMsg }
      } else {
        updateMsg = "内嵌版已是最新 v\(JK_VERSION)（与安卓/网页 v1.09 分开标注）"
        if !silent { msg = updateMsg }
      }
    } catch {
      if !silent { updateMsg = "检查更新失败（网络）" }
    }
  }

  // MARK: 云同步（baseline + 竞态保护 + 日志 + 冲突副本 + 首次备份，协议照安卓 sync.js）
  private func loadSyncState() -> [String: Any] {
    var s = hqnLoad(syncStateFile)
    if s["enabled"] == nil { s["enabled"] = false }
    if hqnStr(s, "endpoint").isEmpty { s["endpoint"] = defaultEndpoint }
    if s["baseline"] as? [String: Any] == nil { s["baseline"] = [String: Any]() }
    if s["log"] == nil { s["log"] = [[String: Any]]() }
    if s["lastSyncAt"] == nil { s["lastSyncAt"] = 0 }
    if s["lastServerSeq"] == nil { s["lastServerSeq"] = 0 }
    if s["firstSyncDone"] == nil { s["firstSyncDone"] = false }
    return s
  }
  private func saveSyncState(_ s: [String: Any]) {
    hqnSaveExcluded(syncStateFile, s)
  }
  private func saveSyncStateField(_ key: String, _ value: Any) {
    var s = loadSyncState()
    s[key] = value
    saveSyncState(s)
  }
  private func scheduleAutoSync(delay: Double) {
    guard syncEnabled, !syncKey.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    debounceToken += 1
    let token = debounceToken
    Task {
      try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      guard token == debounceToken else { return }
      await sync(manual: false)
    }
  }
  private func saveFirstBackupIfNeeded() {
    // 只在首次同步前写一次，之后覆盖就失去「回到同步前」的意义
    let url = hqnDocURL(backupFile)
    guard !FileManager.default.fileExists(atPath: url.path) else { return }
    let obj = JKLogic.exportObject(state: state)
    if let data = try? JSONSerialization.data(withJSONObject: obj,
                                              options: [.prettyPrinted, .sortedKeys]) {
      try? data.write(to: url, options: [.atomic])
      hqnExcludeFromBackup(url)
      hasFirstBackup = true
    }
  }
  private func restoreFirstBackup() {
    let url = hqnDocURL(backupFile)
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data),
          let root = obj as? [String: Any] else {
      msg = "首次同步前备份不存在或损坏"; return
    }
    var s = JKLogic.normalize(root)
    s["deleted"] = hqnArr(state, "deleted")
    state = s
    hqnSaveExcluded(fileName, state)
    // 恢复后基线作废，下次同步重新合并（不删云端，防误删优于防复活）
    var syncState = loadSyncState()
    syncState["baseline"] = [String: Any]()
    syncState["firstSyncDone"] = false
    saveSyncState(syncState)
    selectedMemberId = members.first.map { hqnStr($0, "id") } ?? ""
    rptMemberId = selectedMemberId
    writeWidgetSummary()
    scheduleReminderNotifications()
    scheduleAutoSync(delay: 5)
    msg = "✅ 已恢复首次同步前备份"
  }

  private func restoreImportBackup() {
    let url = hqnDocURL(importBackupFile)
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data),
          let root = obj as? [String: Any],
          root["members"] as? [Any] != nil else {
      msg = "导入前备份不存在或损坏"; return
    }
    var s = JKLogic.normalize(root)
    s["deleted"] = hqnArr(state, "deleted")
    state = s
    hqnSaveExcluded(fileName, state)
    selectedMemberId = members.first.map { hqnStr($0, "id") } ?? ""
    rptMemberId = selectedMemberId
    writeWidgetSummary()
    scheduleReminderNotifications()
    scheduleAutoSync(delay: 5)
    msg = "✅ 已恢复导入前备份"
  }

  /// 同步竞态保护：应用合并结果前比对快照与当前本地（照 sync.js preserveLocalEdits）
  private func preserveLocalEdits(merged: [String: Any], snapshot: [String: Any],
                                  startedAt: Int64)
    -> (data: [String: Any], preserved: Int, extraConflicts: [[String: Any]]) {
    var tombAt: [String: Double] = [:]
    for t in hqnArr(state, "deleted") {
      tombAt[hqnStr(t, "collection") + "|" + hqnStr(t, "id")] = hqnNum(t, "deletedAt")
    }
    var finalData: [String: Any] = [:]
    var preserved = 0
    var extraConflicts: [[String: Any]] = []
    for c in ["members", "records", "reminders", "medLogs"] {
      var snapMap: [String: [String: Any]] = [:]
      var curMap: [String: [String: Any]] = [:]
      var finalMap: [String: [String: Any]] = [:]
      var order: [String] = []
      for it in hqnArr(snapshot, c) { snapMap[hqnStr(it, "id")] = it }
      for it in hqnArr(state, c) { curMap[hqnStr(it, "id")] = it }
      for it in hqnArr(merged, c) {
        finalMap[hqnStr(it, "id")] = it
        order.append(hqnStr(it, "id"))
      }
      for (id, curItem) in curMap {
        if let snapItem = snapMap[id] {
          if hqnItemHash(curItem) != hqnItemHash(snapItem) {
            // 同步期间修改：本地新版胜出，云端同条也变了则云端版进日志
            if let mergedItem = finalMap[id],
               hqnItemHash(mergedItem) != hqnItemHash(snapItem),
               hqnItemHash(mergedItem) != hqnItemHash(curItem) {
              extraConflicts.append([
                "at": hqnNowMs(), "kind": "conflict", "collection": c, "id": id,
                "loser": mergedItem,
                "winnerUpdatedAt": hqnNum(curItem, "updatedAt") > 0
                  ? hqnNum(curItem, "updatedAt") : Double(hqnNowMs()),
                "reason": "local-edit-during-sync",
              ])
            }
            if finalMap[id] == nil { order.append(id) }
            finalMap[id] = curItem
            preserved += 1
          }
        } else {
          // 同步期间新增
          if finalMap[id] == nil { order.append(id) }
          finalMap[id] = curItem
          preserved += 1
        }
      }
      for id in snapMap.keys where curMap[id] == nil {
        if let at = tombAt[c + "|" + id], at >= Double(startedAt), finalMap[id] != nil {
          // 同步期间删除（有墓碑为证）：不让合并结果复活
          finalMap.removeValue(forKey: id)
          preserved += 1
        }
      }
      finalData[c] = order.compactMap { finalMap[$0] }
    }
    return (finalData, preserved, extraConflicts)
  }

  @MainActor
  private func sync(manual: Bool) async {
    let key = syncKey.trimmingCharacters(in: .whitespaces)
    if syncing {
      pendingResync = true // 进行中的同步不丢弃，成功后补同步
      return
    }
    guard syncEnabled || manual else { return }
    guard !key.isEmpty else {
      if manual { syncMsg = "请先输入与安卓端相同的同步口令，再点立即同步。" }
      return
    }
    HQKeychain.set("jk-sync-key", key)
    if manual && !syncEnabled {
      syncEnabled = true
      saveSyncStateField("enabled", true)
    }
    syncing = true
    defer { syncing = false }
    let syncState = loadSyncState()
    let baseline = syncState["baseline"] as? [String: Any] ?? [:]
    let snapshot: [String: Any] = [
      "members": hqnArr(state, "members"), "records": hqnArr(state, "records"),
      "reminders": hqnArr(state, "reminders"), "medLogs": hqnArr(state, "medLogs"),
      "deleted": hqnArr(state, "deleted"),
    ]
    let startedAt = hqnNowMs()
    var endpoint = endpointText.trimmingCharacters(in: .whitespaces)
    while endpoint.hasSuffix("/") { endpoint = String(endpoint.dropLast()) }
    guard endpoint.isEmpty || endpoint.lowercased().hasPrefix("https://") else {
      syncMsg = "同步失败：服务器地址不是 https，口令不能明文发送，请改回 https 地址"
      return
    }
    let body: [String: Any] = ["clientData": snapshot, "baseline": baseline]
    guard let url = URL(string: (endpoint.isEmpty ? defaultEndpoint : endpoint) + "/sync"),
          let payload = try? JSONSerialization.data(withJSONObject: body) else {
      syncMsg = "同步失败：请求构造出错"
      return
    }
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue(key, forHTTPHeaderField: "x-api-key")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = payload
    req.timeoutInterval = 60
    do {
      let (data, resp) = try await URLSession.shared.data(for: req)
      let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
      guard let obj = try? JSONSerialization.jsonObject(with: data),
            let root = obj as? [String: Any] else {
        syncMsg = "同步失败：服务端返回无法解析（HTTP \(code)），本地数据未丢"
        return
      }
      guard hqnBool(root, "ok"), let merged = root["data"] as? [String: Any] else {
        let err = hqnStr(root, "error")
        syncMsg = "同步失败（HTTP \(code)）" + (err.isEmpty ? "" : "：\(err)")
          + (code == 401 || code == 403 ? "，请核对口令是否与安卓一致" : "")
          + "，本地数据未丢"
        return
      }
      // 首次同步前先备份，再应用合并结果（顺序不可颠倒）
      saveFirstBackupIfNeeded()
      let conflicts = hqnArr(root, "conflicts")
      let kept = preserveLocalEdits(merged: merged, snapshot: snapshot, startedAt: startedAt)
      var newState = state
      for c in ["members", "records", "reminders", "medLogs"] {
        newState[c] = hqnArr(kept.data, c)
      }
      // 墓碑取并集（不删减，防复活）
      var seen: [String: Double] = [:]
      for t in hqnArr(state, "deleted") {
        seen[hqnStr(t, "collection") + "|" + hqnStr(t, "id")] = hqnNum(t, "deletedAt")
      }
      for t in hqnArr(merged, "deleted") {
        let k = hqnStr(t, "collection") + "|" + hqnStr(t, "id")
        seen[k] = max(seen[k] ?? 0, hqnNum(t, "deletedAt"))
      }
      newState["deleted"] = seen.map { pair -> [String: Any] in
        let parts = pair.key.split(separator: "|", maxSplits: 1).map(String.init)
        return ["collection": parts.first ?? "", "id": parts.count > 1 ? parts[1] : "",
                "deletedAt": pair.value]
      }
      state = JKLogic.normalize(newState)
      hqnSaveExcluded(fileName, state)
      scheduleReminderNotifications()
      // baseline = 云端合并结果哈希（不含同步期间保留的本地修改）
      var base: [String: Any] = [:]
      for c in ["members", "records", "reminders", "medLogs"] {
        for it in hqnArr(merged, c) { base[hqnStr(it, "id")] = hqnItemHash(it) }
      }
      var newSyncState = loadSyncState()
      newSyncState["baseline"] = base
      var log = hqnArr(newSyncState, "log")
      for cf in conflicts + kept.extraConflicts {
        log.append([
          "at": hqnNum(cf, "at") > 0 ? hqnNum(cf, "at") : Double(hqnNowMs()),
          "kind": "conflict", "collection": hqnStr(cf, "collection"),
          "id": hqnStr(cf, "id"), "loser": cf["loser"] ?? NSNull(),
          "winnerUpdatedAt": hqnNum(cf, "winnerUpdatedAt"),
          "reason": hqnStr(cf, "reason"),
        ])
      }
      let serverSeq = hqnNum(root, "serverSeq")
      log.append([
        "at": hqnNowMs(), "kind": "sync", "serverSeq": serverSeq,
        "conflicts": conflicts.count + kept.extraConflicts.count,
        "preservedLocal": kept.preserved,
      ])
      if log.count > 100 { log = Array(log.suffix(100)) }
      newSyncState["log"] = log
      newSyncState["lastSyncAt"] = hqnNowMs()
      newSyncState["lastServerSeq"] = serverSeq
      newSyncState["firstSyncDone"] = true
      saveSyncState(newSyncState)
      lastSyncAt = hqnNowMs()
      serverSeqText = hqnStr(root, "serverSeq")
      conflictCount = conflicts.count + kept.extraConflicts.count
      let conflictCopyName = conflictCount > 0
        ? saveConflictCopy(conflicts: conflicts + kept.extraConflicts) : nil
      if !members.contains(where: { hqnStr($0, "id") == selectedMemberId }) {
        selectedMemberId = members.first.map { hqnStr($0, "id") } ?? ""
        rptMemberId = selectedMemberId
      }
      writeWidgetSummary()
      var text = conflictCount > 0
        ? "同步完成，\(conflictCount) 条冲突已记入同步记录"
          + (conflictCopyName.map { "，败者副本文件 \($0) 可在同步记录里复制/恢复" }
             ?? "（⚠️ 冲突副本文件保存失败）")
        : "✅ 同步成功 \(hqnNowTime())（成员 \(members.count) · 记录 \(records.count) · 提醒 \(reminders.count)）"
      if kept.preserved > 0 {
        text += "；同步期间的 \(kept.preserved) 条本地修改已保留，正在自动再次同步"
        pendingResync = true
      }
      syncMsg = text
      if pendingResync {
        pendingResync = false
        syncing = false
        scheduleAutoSync(delay: 0.5)
      }
    } catch {
      syncMsg = "同步失败：\(error.localizedDescription)（本地数据未丢，联网后自动重试）"
    }
  }
}

// MARK: - 报告 HTML 预览

struct JKWebPreview: UIViewRepresentable {
  let html: String
  // 本地报告预览：禁 JS、禁一切外跳（旧版无代理，报告内链接可把预览带去外站）
  final class Coordinator: NSObject, WKNavigationDelegate {
    var lastHTML = ""
    func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
      let scheme = action.request.url?.scheme ?? ""
      decisionHandler(scheme == "about" || scheme == "data" ? .allow : .cancel)
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeUIView(context: Context) -> WKWebView {
    let cfg = WKWebViewConfiguration()
    cfg.defaultWebpagePreferences.allowsContentJavaScript = false
    let web = WKWebView(frame: .zero, configuration: cfg)
    web.navigationDelegate = context.coordinator
    web.isOpaque = false
    web.backgroundColor = .white
    return web
  }
  func updateUIView(_ web: WKWebView, context: Context) {
    // 内容没变不重载：父页 msg 变化触发重绘时不把报告滚动位置打回顶部
    guard context.coordinator.lastHTML != html else { return }
    context.coordinator.lastHTML = html
    web.loadHTMLString(html, baseURL: nil)
  }
}
