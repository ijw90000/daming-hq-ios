import Foundation
import SwiftUI
import UIKit
import AVFoundation
import Speech
import UserNotifications
import MediaPlayer

// 大明快译内嵌模块（对齐安卓 v1.0.16）引擎层。
// 无自有服务端：Google/MyMemory 公开接口竞速；词典/短语/Ogden 数据打包进 App 离线查；
// 题库 fy.vi.gs/exam/clb4.json 线上更新、内置保底；全部数据本机存，无账号。

enum KY {
  static let moduleVersion = "1.0.16"
  static let langNames = ["自动检测","简体中文","English","Tok Pisin 皮钦语","日本語","한국어",
    "Español","Français","Deutsch","Русский","Bahasa Indonesia","ภาษาไทย","Tiếng Việt",
    "Português","Italiano","العربية"]
  static let langCodes = ["auto","zh-CN","en","tpi","ja","ko","es","fr","de","ru","id","th","vi","pt","it","ar"]
  static var toNames: [String] { Array(langNames.dropFirst()) }
  static var toCodes: [String] { Array(langCodes.dropFirst()) }
  static func ttsLanguage(_ code: String) -> String {
    switch code {
    case "zh-CN": return "zh-CN"; case "tpi": return "en-US"  // 皮钦用英语音色近似（与安卓一致）
    case "en": return "en-US"; case "ja": return "ja-JP"; case "ko": return "ko-KR"
    case "es": return "es-ES"; case "fr": return "fr-FR"; case "de": return "de-DE"
    case "ru": return "ru-RU"; case "id": return "id-ID"; case "th": return "th-TH"
    case "vi": return "vi-VN"; case "pt": return "pt-BR"; case "it": return "it-IT"
    case "ar": return "ar-SA"; default: return "en-US"
    }
  }
  static func containsCJK(_ s: String) -> Bool {
    s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
  }
  static func todayStr(_ date: Date = Date()) -> String {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: date)
  }
  static func epochDay(_ date: Date = Date()) -> Int {
    Int(floor((date.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: date))) / 86400))
  }
}

// ---------- 数据行 ----------
struct KYPhrase: Identifiable { var id: Int; var scene: String; var en: String; var zh: String }
struct KYTpiPhrase { var zh: String; var en: String; var tpi: String }
struct KYOgden: Identifiable {
  var id: Int; var word: String; var phonetic: String; var zh: String
  var example: String; var exampleZh: String; var section: String
}
struct KYECEntry { var word: String; var phonetic: String; var pos: String
                   var translation: String; var definition: String; var exchange: String
  var shortGloss: String {
    var t = translation
    for sep in [" / ", ",", "，"] {
      if let r = t.range(of: sep) { t = String(t[..<r.lowerBound]) }
    }
    t = t.trimmingCharacters(in: .whitespaces)
    for p in ["n.","vt.","vi.","adj.","adv.","prep.","conj.","pron.","aux.","art.","num.","int.","v."] {
      if t.lowercased().hasPrefix(p) { t = String(t.dropFirst(p.count)).trimmingCharacters(in: .whitespaces); break }
    }
    return t.count > 24 ? String(t.prefix(24)) : t
  }
}

final class KYData: ObservableObject {
  static let shared = KYData()
  @Published var loaded = false
  @Published var loadNote = "词典未加载"
  /// 打包缺失/为空的离线资源（ky-*.tsv），非空时界面红字明示，不再静默报「离线就绪」
  @Published var missingResources: [String] = []
  var zhIndex: [String: (pinyin: String, sense: String)] = [:]
  var enTop: [String: [String]] = [:]           // 英文词 -> 汉字候选（最多3）
  var ec: [String: KYECEntry] = [:]
  var tiers: [String: Int] = [:]
  var ogden: [KYOgden] = []
  var ogdenByWord: [String: KYOgden] = [:]  // 小写词 -> Ogden 行（免线性扫）
  private var cachedTierPool: [String]? = nil
  private var cachedSitePool: [String]? = nil
  var phrases: [KYPhrase] = []
  var tpiPhrases: [KYTpiPhrase] = []
  var tpiToEn: [String: String] = [:]
  var enToTpi: [String: String] = [:]
  private var loading = false

  func loadIfNeeded() {
    if loaded || loading { return }
    loading = true; loadNote = "离线词典加载中（首次稍慢）…"
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      self?.loadAll()
      DispatchQueue.main.async {
        guard let self else { return }
        self.loaded = true; self.loading = false
        if self.missingResources.isEmpty {
          self.loadNote = "离线就绪：CC-CEDICT \(self.zhIndex.count) 条 · ECDICT \(self.ec.count) 词 · Ogden \(self.ogden.count) 词"
        } else {
          self.loadNote = "⚠️ 离线词典缺失 \(self.missingResources.count) 个文件（\(self.missingResources.joined(separator: "、"))），离线翻译/背词受影响，请更新或重装总部 App"
        }
      }
    }
  }
  /// 全部离线资源名（与工程打包清单一致），缺一即警告
  static let resourceNames = ["ky-dict", "ky-ecdict", "ky-ecdict-tiers", "ky-ogden",
                              "ky-phrases", "ky-tpi-phrases", "ky-tokpisin"]
  private func lines(_ resource: String, missing: inout [String]) -> [String] {
    guard let url = Bundle.main.url(forResource: resource, withExtension: "tsv"),
          let text = try? String(contentsOf: url, encoding: .utf8) else {
      missing.append(resource + ".tsv"); return []
    }
    let rows = text.components(separatedBy: "\n").filter { !$0.isEmpty }
    if rows.isEmpty { missing.append(resource + ".tsv（空文件）") }
    return rows
  }
  private func loadAll() {
    // 全部先建本地集合，最后在主线程一次性赋值：
    // 后台线程边 append 边被主线程读（短语/Ogden 页）是数据竞态，可能崩。
    var zh: [String: (pinyin: String, sense: String)] = [:]
    var en: [String: [String]] = [:]
    var ecL: [String: KYECEntry] = [:]
    var tiersL: [String: Int] = [:]
    var ogdenL: [KYOgden] = []
    var ogdenBy: [String: KYOgden] = [:]
    var phrasesL: [KYPhrase] = []
    var tpiP: [KYTpiPhrase] = []
    var tpiToEnL: [String: String] = [:]
    var enToTpiL: [String: String] = [:]
    var missing: [String] = []
    for line in lines("ky-dict", missing: &missing) {
      let p = line.components(separatedBy: "\t")
      guard p.count >= 5 else { continue }
      zh[p[0]] = (p[1], p[2])
      let gloss = (p[2] + " " + p[3]).lowercased()
      for tok in gloss.split(whereSeparator: { !$0.isLetter && $0 != "'" }) {
        let w = String(tok)
        if w.count < 2 { continue }
        var arr = en[w] ?? []
        if arr.count < 3 && !arr.contains(p[0]) { arr.append(p[0]); en[w] = arr }
      }
    }
    for line in lines("ky-ecdict", missing: &missing) {
      let p = line.components(separatedBy: "\t")
      guard p.count >= 6 else { continue }
      ecL[p[0].lowercased()] = KYECEntry(word: p[0], phonetic: p[1], pos: p[2],
                                        translation: p[3], definition: p[4], exchange: p[5])
    }
    for line in lines("ky-ecdict-tiers", missing: &missing) {
      let p = line.components(separatedBy: "\t")
      if p.count >= 2, let t = Int(p[1].trimmingCharacters(in: .whitespaces)) { tiersL[p[0]] = t }
    }
    var idx = 0
    for line in lines("ky-ogden", missing: &missing) {
      let p = line.components(separatedBy: "\t")
      guard p.count >= 6 else { continue }
      let row = KYOgden(id: idx, word: p[0], phonetic: p[1], zh: p[2],
                        example: p[3], exampleZh: p[4], section: p[5])
      ogdenL.append(row)
      ogdenBy[row.word.lowercased()] = row
      idx += 1
    }
    idx = 0
    for line in lines("ky-phrases", missing: &missing) {
      let p = line.components(separatedBy: "\t")
      guard p.count >= 3 else { continue }
      phrasesL.append(KYPhrase(id: idx, scene: p[0], en: p[1], zh: p[2])); idx += 1
    }
    for line in lines("ky-tpi-phrases", missing: &missing) {
      let p = line.components(separatedBy: "\t")
      guard p.count >= 3 else { continue }
      tpiP.append(KYTpiPhrase(zh: p[0], en: p[1], tpi: p[2]))
    }
    for line in lines("ky-tokpisin", missing: &missing) {
      let p = line.components(separatedBy: "\t")
      guard p.count >= 2 else { continue }
      let tpi = p[0].lowercased(); let enText = p[1]
      if tpiToEnL[tpi] == nil { tpiToEnL[tpi] = enText }
      if let first = enText.lowercased().split(whereSeparator: { !$0.isLetter }).first {
        let w = String(first)
        if enToTpiL[w] == nil { enToTpiL[w] = tpi }
      }
    }
    DispatchQueue.main.sync { [weak self] in
      guard let self else { return }
      zhIndex = zh; enTop = en; ec = ecL; tiers = tiersL
      ogden = ogdenL; ogdenByWord = ogdenBy
      phrases = phrasesL; tpiPhrases = tpiP
      tpiToEn = tpiToEnL; enToTpi = enToTpiL
      missingResources = missing
    }
  }
  func tierOf(_ word: String) -> Int { tiers[word.lowercased()] ?? 3 }
  /// ECDICT 高频词池（tier 1-2）：加载完成后缓存，学单词首页每次渲染不再重排全表
  func tierPool() -> [String] {
    if let c = cachedTierPool { return c }
    guard loaded else { return [] }
    let pool = tiers.filter { $0.value <= 2 }.map { $0.key }.sorted()
    cachedTierPool = pool
    return pool
  }
  /// 工地常用词池（只留词典里有的）：同上缓存
  func sitePool() -> [String] {
    if let c = cachedSitePool { return c }
    guard loaded else { return [] }
    let pool = KYLearn.siteWords.filter { ecLookup($0) != nil }
    cachedSitePool = pool
    return pool
  }
  /// 检查离线状态文案（学单词页「检查 OGDEN 850 离线状态」/ Ogden 一键缓存共用）
  func offlineStatusText() -> String {
    if !loaded { return "离线数据加载中…稍等几秒再查（首次加载词典较慢）。" }
    if !missingResources.isEmpty {
      return "⚠️ 离线词典缺失 \(missingResources.count) 个文件（\(missingResources.joined(separator: "、"))），离线翻译/背词/Ogden 受影响，请更新或重装总部 App；已加载部分：Ogden \(ogden.count) 词 · CC-CEDICT \(zhIndex.count) 条 · ECDICT \(ec.count) 词。"
    }
    return "✅ 离线就绪：Ogden \(ogden.count) 词 · 工地短语 \(phrases.count) 句 · "
      + "CC-CEDICT \(zhIndex.count) 条 · ECDICT \(ec.count) 词，全部已内置、无需下载，断网可用。"
  }

  // 词形还原候选（复数/-ing/-ed/-ly/比较级）
  static func lemmaCandidates(_ w: String) -> [String] {
    var out = [w]
    if w.hasSuffix("ies") && w.count > 3 { out.append(String(w.dropLast(3)) + "y") }
    if w.hasSuffix("es") { out.append(String(w.dropLast(2))) }
    if w.hasSuffix("s") { out.append(String(w.dropLast())) }
    if w.hasSuffix("ing") {
      let stem = String(w.dropLast(3)); out.append(stem); out.append(stem + "e")
      if stem.count >= 2, stem.last == stem.dropLast().last { out.append(String(stem.dropLast())) }
    }
    if w.hasSuffix("ed") {
      let stem = String(w.dropLast(2)); out.append(stem); out.append(stem + "e")
      if stem.count >= 2, stem.last == stem.dropLast().last { out.append(String(stem.dropLast())) }
    }
    if w.hasSuffix("ly") { out.append(String(w.dropLast(2))) }
    if w.hasSuffix("er") { out.append(String(w.dropLast(2))) }
    if w.hasSuffix("est") { out.append(String(w.dropLast(3))) }
    return out
  }
  func ecLookup(_ word: String) -> KYECEntry? {
    let w = word.lowercased().trimmingCharacters(in: .whitespaces)
    for cand in Self.lemmaCandidates(w) { if let e = ec[cand] { return e } }
    return nil
  }

  // 汉->英：最长匹配分词 + 逐词「汉字（拼音）释义」
  func zhToEn(_ text: String) -> String {
    let chars = Array(text)
    var sentence: [String] = []; var details: [String] = []
    var i = 0
    while i < chars.count {
      var matched: (String, (pinyin: String, sense: String))? = nil
      let maxLen = min(8, chars.count - i)
      if maxLen >= 1 {
        for len in stride(from: maxLen, through: 1, by: -1) {
          let sub = String(chars[i..<(i + len)])
          if let e = zhIndex[sub] { matched = (sub, e); break }
        }
      }
      if let (word, e) = matched {
        let firstSense = e.sense.components(separatedBy: "/").first?
          .trimmingCharacters(in: .whitespaces) ?? e.sense
        sentence.append(firstSense)
        details.append("\(word)（\(e.pinyin)）\(e.sense)")
        i += word.count
      } else {
        let c = chars[i]
        if !"，。！？、；：,.!?;: \t\n".contains(c) { sentence.append(String(c)) }
        i += 1
      }
    }
    let head = sentence.joined(separator: " ")
    return details.isEmpty ? head : head + "\n\n" + details.joined(separator: "\n")
  }
  // 英->汉：逐词词形还原，每词 3 候选
  func enToZh(_ text: String) -> String {
    var sentence: [String] = []; var details: [String] = []
    for raw in text.split(whereSeparator: { $0.isWhitespace }) {
      let w = raw.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters)
      if w.isEmpty { continue }
      var cands: [String] = []
      for cand in Self.lemmaCandidates(w) {
        if let top = enTop[cand] { cands = top; break }
      }
      if let first = cands.first { sentence.append(first) } else { sentence.append(String(raw)) }
      if !cands.isEmpty {
        let disp = cands.map { hz in
          zhIndex[hz].map { "\(hz) (\($0.pinyin))" } ?? hz
        }.joined(separator: "；")
        details.append("\(w)：\(disp)")
      }
    }
    let head = sentence.joined()
    return details.isEmpty ? head : head + "\n\n" + details.joined(separator: "\n")
  }
  func enToTpiSentence(_ text: String) -> String {
    var out: [String] = []
    for raw in text.split(whereSeparator: { $0.isWhitespace }) {
      let w = raw.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters)
      if w.isEmpty { continue }
      var hit: String? = nil
      for cand in Self.lemmaCandidates(w) { if let t = enToTpi[cand] { hit = t; break } }
      out.append(hit ?? String(raw))
    }
    return out.joined(separator: " ")
  }
  func tpiToEnSentence(_ text: String) -> String {
    var out: [String] = []
    for raw in text.split(whereSeparator: { $0.isWhitespace }) {
      let w = raw.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters)
      if w.isEmpty { continue }
      out.append(tpiToEn[w] ?? String(raw))
    }
    return out.joined(separator: " ")
  }
  // 工地短语整句三向匹配（中/英/皮）
  func matchPhrase(_ text: String, srcCol: Int) -> KYTpiPhrase? {
    func norm(_ s: String) -> String {
      s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: CharacterSet(charactersIn: "。.!?！？"))
    }
    let target = norm(text)
    for row in tpiPhrases {
      let col = srcCol == 0 ? row.zh : (srcCol == 2 ? row.tpi : row.en)
      if norm(col) == target { return row }
    }
    return nil
  }
  // 离线翻译总入口（与安卓 offlineTranslate 同口径）
  func offlineTranslate(text: String, from: String, to: String) -> (String, String)? {
    let inputZh = KY.containsCJK(text)
    let srcCol = inputZh ? 0 : (from == "tpi" ? 2 : 1)
    let dstCol = to == "zh-CN" ? 0 : (to == "tpi" ? 2 : 1)
    if srcCol != dstCol, let row = matchPhrase(text, srcCol: srcCol) {
      return (dstCol == 0 ? row.zh : (dstCol == 2 ? row.tpi : row.en), "离线 · 工地短语库")
    }
    if to == "tpi" {
      if inputZh || from == "zh-CN" {
        let enSent = zhToEn(text).components(separatedBy: "\n\n").first ?? ""
        let tpi = enToTpiSentence(enSent)
        return tpi.isEmpty ? nil : (tpi, "离线逐词枢轴翻译（中→英→皮钦），整句请联网")
      }
      let tpi = enToTpiSentence(text)
      return tpi.isEmpty ? nil : (tpi, "离线皮钦词典逐词翻译")
    }
    if from == "tpi" {
      let en = tpiToEnSentence(text)
      if en.isEmpty { return nil }
      if to == "zh-CN" { return (enToZh(en), "离线逐词枢轴翻译（皮钦→英→中）") }
      return (en, "离线皮钦词典逐词翻译")
    }
    if inputZh { return (zhToEn(text), "离线词典（CC-CEDICT）") }
    return (enToZh(text),
            (to == "en" || to == "zh-CN") ? "离线词典（CC-CEDICT）"
                                          : "离线词典（仅支持中英互译，已按中英给出）")
  }
}


// ---------- NumberGuard 数字保护（移植私有仓 kuaiyi v1.0.17-wip NumberGuard.java） ----------
// 翻译前把金额/数量/规格/日期/时间等数字串换成占位符 XQ0QX、XQ1QX……再送引擎，
// 译文回来按占位符原样填回；占位符被吞时缺失数字补在译文末尾并报告，界面亮红，
// 绝不静默丢数。口语数字（两百基那 / fifty bags）先归一成阿拉伯数字再保护。
enum KYNumberGuard {
  enum Kind { case money, date, time, spec, quantity, percent, ratio, number }
  struct Token {
    var index: Int; var kind: Kind; var original: String
    var displayZh: String; var displayEn: String
    func displayFor(_ lang: String) -> String {
      if lang.hasPrefix("zh") { return displayZh }
      if lang == "en" || lang == "tpi" { return displayEn }
      return original
    }
  }
  struct ProtectedText {
    var source: String; var masked: String; var tokens: [Token]
    var hasTokens: Bool { !tokens.isEmpty }
  }
  struct RestoreResult { var text: String; var missing: [Token]; var duplicated: Bool }
  struct Cand {
    var start: Int; var end: Int; var prio: Int; var kind: Kind
    var displayZh: String; var displayEn: String
  }
  static func placeholder(_ index: Int) -> String { "XQ\(index)QX" }

  static func protect(_ input: String) -> ProtectedText {
    let norm = normalize(input)
    let ns = norm as NSString
    var cands = collect(norm)
    cands.sort {
      if $0.start != $1.start { return $0.start < $1.start }
      let la = $0.end - $0.start, lb = $1.end - $1.start
      if la != lb { return la > lb }
      return $0.prio < $1.prio
    }
    var picked: [Cand] = []
    var coveredUntil = -1
    for c in cands {
      if c.start < coveredUntil { continue }
      picked.append(c); coveredUntil = c.end
    }
    var masked = ""
    var tokens: [Token] = []
    var pos = 0
    for c in picked {
      masked += ns.substring(with: NSRange(location: pos, length: c.start - pos))
      if !masked.isEmpty && !masked.hasSuffix(" ") { masked += " " }
      masked += placeholder(tokens.count) + " "
      tokens.append(Token(index: tokens.count, kind: c.kind,
                          original: ns.substring(with: NSRange(location: c.start, length: c.end - c.start)),
                          displayZh: c.displayZh, displayEn: c.displayEn))
      pos = c.end
    }
    masked += ns.substring(from: pos)
    return ProtectedText(source: input,
                         masked: masked.trimmingCharacters(in: .whitespaces),
                         tokens: tokens)
  }

  static func restore(_ translated: String, _ p: ProtectedText, targetLang: String) -> RestoreResult {
    guard p.hasTokens else {
      return RestoreResult(text: translated.trimmingCharacters(in: .whitespacesAndNewlines),
                           missing: [], duplicated: false)
    }
    var seen = [Int](repeating: 0, count: p.tokens.count)
    var out = ""
    var last = 0
    let ns = translated as NSString
    if let re = try? NSRegularExpression(pattern: #"(?i)X\s*Q\s*(\d+)\s*Q\s*X"#) {
      for m in re.matches(in: translated, range: NSRange(location: 0, length: ns.length)) {
        out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
        let idx = Int(ns.substring(with: m.range(at: 1))) ?? -1
        if idx >= 0 && idx < p.tokens.count {
          seen[idx] += 1
          out += p.tokens[idx].displayFor(targetLang)
        } // 越界占位符（引擎臆造）直接剔除
        last = m.range.location + m.range.length
      }
    }
    out += ns.substring(from: last)
    out = out.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ",
                                   options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    var missing: [Token] = []
    var duplicated = false
    for t in p.tokens {
      if seen[t.index] == 0 { missing.append(t) }
      if seen[t.index] > 1 { duplicated = true }
    }
    if !missing.isEmpty {
      let tail = missing.map { $0.displayFor(targetLang) }.joined(separator: ", ")
      let label = targetLang.hasPrefix("zh") ? "[数字: " : "[numbers: "
      out = out.isEmpty ? label + tail + "]" : out + " " + label + tail + "]"
    }
    return RestoreResult(text: out, missing: missing, duplicated: duplicated)
  }

  // ---------- 候选收集 ----------
  private static let num = #"(?:\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d+(?:\.\d+)?|\.\d+)"#
  private static let months = ["Jan","Feb","Mar","Apr","May","Jun",
                               "Jul","Aug","Sep","Oct","Nov","Dec"]

  private final class Collector {
    let s: String; let ns: NSString; var out: [Cand] = []
    init(_ s: String) { self.s = s; self.ns = s as NSString }
    func scan(_ pattern: String, _ handler: (NSTextCheckingResult) -> Void) {
      guard let re = try? NSRegularExpression(pattern: pattern) else { return }
      for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) { handler(m) }
    }
    func g(_ m: NSTextCheckingResult, _ i: Int) -> String? {
      guard i < m.numberOfRanges, m.range(at: i).location != NSNotFound else { return nil }
      return ns.substring(with: m.range(at: i))
    }
    func add(_ m: NSTextCheckingResult, _ prio: Int, _ kind: Kind, _ zh: String, _ en: String) {
      out.append(Cand(start: m.range.location, end: m.range.location + m.range.length,
                      prio: prio, kind: kind, displayZh: zh, displayEn: en))
    }
  }

  private static func collect(_ s: String) -> [Cand] {
    let c = Collector(s)
    func pi(_ v: String?) -> Int { Int(v ?? "") ?? -1 }
    func validDate(_ mo: Int, _ d: Int) -> Bool { (1...12).contains(mo) && (1...31).contains(d) }
    func dateCand(_ m: NSTextCheckingResult, _ y: Int, _ mo: Int, _ d: Int) {
      c.add(m, 10, .date,
            (y > 0 ? "\(y)年" : "") + "\(mo)月\(d)日",
            "\(d) \(months[mo - 1])" + (y > 0 ? " \(y)" : ""))
    }
    func monthOf(_ mon: String) -> Int {
      let p = String(mon.prefix(3)).lowercased()
      return (months.firstIndex { $0.lowercased() == p } ?? -1) + 1
    }
    func ratioContext(_ start: Int) -> Bool {
      let from = max(0, start - 8)
      let ctx = (s as NSString).substring(with: NSRange(location: from, length: start - from))
      return ctx.contains("配比") || ctx.contains("比例") || ctx.lowercased().contains("ratio")
    }
    func timeCand(_ m: NSTextCheckingResult, _ h: Int, _ mi: Int,
                  _ zhAp: String?, _ enAp: String?, _ prio: Int) {
      var ap: String? = enAp?.lowercased()
      if ap == nil, let zhAp {
        ap = (zhAp == "下午" || zhAp == "晚上" || zhAp == "中午") ? "pm" : "am"
      }
      var h24 = h
      if ap == "pm" && h < 12 { h24 = h + 12 }
      if ap == "am" && h == 12 { h24 = 0 }
      let mm = mi < 10 ? "0\(mi)" : "\(mi)"
      var zh = (zhAp ?? "") + "\(h):\(mm)"
      let en: String
      if let ap {
        let h12 = h % 12 == 0 ? 12 : h % 12
        en = "\(h12):\(mm) \(ap)"
        if zhAp == nil { zh = (h24 < 10 ? "0" : "") + "\(h24):\(mm)" }
      } else { en = "\(h):\(mm)" }
      c.add(m, prio, .time, zh, en)
    }
    func moneyCand(_ m: NSTextCheckingResult, _ cur: String, _ numStr: String, prio: Int = 10) {
      let cl = cur.lowercased()
      let zh: String, en: String
      if cl == "k" || cl == "pgk" || cl == "kina" || cur == "基那" {
        zh = numStr + "基那"; en = numStr + " kina"
      } else if cl == "usd" || cl == "$" || cur == "美元" || cl.hasPrefix("dollar") {
        zh = numStr + "美元"; en = "$" + numStr
      } else { zh = numStr + "元"; en = numStr + " yuan" }
      c.add(m, prio, .money, zh, en)
    }
    func quantityCand(_ m: NSTextCheckingResult, _ numStr: String, _ unit: String,
                      _ zhUnit: Bool, prio: Int = 30) {
      let zh: String, en: String
      if zhUnit {
        zh = numStr + unit
        if unit == "年" && isYearLike(numStr) { en = numStr }
        else if unit == "号" { en = ordinalEn(numStr) }
        else if unit == "楼" { en = "floor " + numStr }
        else {
          let e = zhUnitEn[unit]
          en = (e == nil || e!.isEmpty) ? numStr : numStr + " " + e!
        }
      } else {
        en = numStr + " " + unit.lowercased()
        let z = enUnitZh[singular(unit.lowercased())]
        zh = z == nil ? numStr + unit : numStr + z!
      }
      c.add(m, prio, .quantity, zh, en)
    }

    // 日期
    c.scan(#"(?<!\d)(\d{4})[-/](\d{1,2})[-/](\d{1,2})(?!\d)"#) { m in
      let y = pi(c.g(m, 1)), mo = pi(c.g(m, 2)), d = pi(c.g(m, 3))
      if validDate(mo, d) { dateCand(m, y, mo, d) }
    }
    c.scan(#"(?<!\d)(\d{1,2})/(\d{1,2})/(\d{4})(?!\d)"#) { m in
      let a = pi(c.g(m, 1)), b = pi(c.g(m, 2)), y = pi(c.g(m, 3))
      var d = a, mo = b
      if a <= 12 && b > 12 { mo = a; d = b }
      if validDate(mo, d) { dateCand(m, y, mo, d) }
    }
    c.scan(#"(?:(\d{4})年)?(\d{1,2})月(\d{1,2})[日号]"#) { m in
      let mo = pi(c.g(m, 2)), d = pi(c.g(m, 3)), y = pi(c.g(m, 1))
      if validDate(mo, d) { dateCand(m, max(y, 0), mo, d) }
    }
    let mon = #"(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec)"#
    c.scan("(?i)\\b(" + mon + #")[a-z]*\.?\s+(\d{1,2})(?:st|nd|rd|th)?(?:,?\s+(\d{4}))?"#) { m in
      let mo = monthOf(c.g(m, 1) ?? ""), d = pi(c.g(m, 2)), y = pi(c.g(m, 3))
      if validDate(mo, d) { dateCand(m, max(y, 0), mo, d) }
    }
    c.scan("(?i)\\b(\\d{1,2})(?:st|nd|rd|th)?\\s+(" + mon + #")[a-z]*\.?(?:,?\s+(\d{4}))?"#) { m in
      let d = pi(c.g(m, 1)), mo = monthOf(c.g(m, 2) ?? ""), y = pi(c.g(m, 3))
      if validDate(mo, d) { dateCand(m, max(y, 0), mo, d) }
    }
    // 时间
    c.scan(#"(上午|下午|早上|晚上|中午)?\s*(?<!\d)(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(am|pm|AM|PM)?(?!\d)"#) { m in
      let h = pi(c.g(m, 2)), mi = pi(c.g(m, 3))
      guard h <= 23, mi <= 59 else { return }
      timeCand(m, h, mi, c.g(m, 1), c.g(m, 5), ratioContext(m.range.location) ? 60 : 10)
    }
    c.scan(#"(上午|下午|早上|晚上|中午)?\s*(?<!\d)(\d{1,2})点(?:(\d{1,2})分?|(半)|(一刻|三刻))?"#) { m in
      let ns = s as NSString
      let hStart = m.range(at: 2).location
      if hStart > 0 && ns.substring(with: NSRange(location: hStart - 1, length: 1)) == "第" { return }
      let h = pi(c.g(m, 2))
      guard h <= 23 else { return }
      var mi = 0
      if c.g(m, 4) != nil { mi = 30 }
      else if let q = c.g(m, 5) { mi = q == "一刻" ? 15 : 45 }
      else if let mins = c.g(m, 3) {
        let whole = ns.substring(with: m.range)
        if mins.count == 1 && c.g(m, 1) == nil && !whole.hasSuffix("分") { return }
        mi = pi(mins)
        guard mi <= 59 else { return }
      }
      timeCand(m, h, mi, c.g(m, 1), nil, 10)
    }
    c.scan(#"(?i)(?<!\d)(\d{1,2})\s*o'clock"#) { m in
      let h = pi(c.g(m, 1))
      if h <= 23 { timeCand(m, h, 0, nil, nil, 10) }
    }
    // 金额
    c.scan(#"(?<![A-Za-z])(PGK|USD|CNY|RMB|K|\$|¥|￥)\s*("# + num + ")") { m in
      moneyCand(m, c.g(m, 1) ?? "", c.g(m, 2) ?? "")
    }
    c.scan("(?i)(" + num + #")\s*(kina|基那|块钱|美元|dollars?|yuan|元)(?![A-Za-z])"#) { m in
      moneyCand(m, c.g(m, 2) ?? "", c.g(m, 1) ?? "")
    }
    // 规格
    c.scan(#"(?<![A-Za-z0-9])(DN|PN|IP|HRB|Φ|φ|Ø)\s?(\d+(?:\.\d+)?)(?![0-9])"#) { m in
      let disp = (c.g(m, 1) ?? "") + (c.g(m, 2) ?? "")
      c.add(m, 20, .spec, disp, disp)
    }
    c.scan(#"(?<![A-Za-z0-9])([CM])(\d{1,3})(?![0-9A-Za-z])"#) { m in
      let disp = (c.g(m, 1) ?? "") + (c.g(m, 2) ?? "")
      c.add(m, 20, .spec, disp, disp)
    }
    c.scan(#"(\d+\s+)?(\d+)\s*/\s*(\d+)\s*(英寸|寸|inches|inch|in|"|″)"#) { m in
      guard pi(c.g(m, 3)) != 0 else { return }
      let frac = ((c.g(m, 1)?.trimmingCharacters(in: .whitespaces)).map { $0 + " " } ?? "")
        + (c.g(m, 2) ?? "") + "/" + (c.g(m, 3) ?? "")
      c.add(m, 20, .spec, frac + "寸", frac + " inch")
    }
    c.scan("(" + num + #")\s*[×xX*]\s*("# + num + #")(?:\s*(mm|cm|毫米|厘米|米|m))?(?![0-9])"#) { m in
      let base = (c.g(m, 1) ?? "") + "×" + (c.g(m, 2) ?? "")
      let u = c.g(m, 3)
      c.add(m, 20, .spec, base + (u.map { specZh($0) } ?? ""),
            base + (u.map { specEn($0) } ?? ""))
    }
    c.scan("(?i)(" + num + #")\s*(mm|cm|km|kg|mg|ml|kw|hz|℃|°c|m²|m³|m2|m3|毫米|厘米|千米|公里|平方米|立方米|千克|公斤|毫升|千瓦|赫兹|英寸|寸|inches|inch|feet|ft|伏|安|瓦|度)(?![A-Za-z])"#) { m in
      let n = c.g(m, 1) ?? "", u = c.g(m, 2) ?? ""
      c.add(m, 20, .spec, n + specZh(u), n + specEn(u))
    }
    c.scan("(" + num + #")([mgLtVAW])(?![A-Za-z0-9])"#) { m in
      let n = c.g(m, 1) ?? "", u = c.g(m, 2) ?? ""
      c.add(m, 20, .spec, n + specZh(u), n + specEn(u))
    }
    // 区间带单位
    c.scan("(?i)(" + num + #")\s*[-~～]\s*("# + num + #")\s*(基那|kina|块钱|元|袋|箱|件|个|天|小时|分钟|米|mm|cm|kg|吨|人)"#) { m in
      let range = (c.g(m, 1) ?? "") + "-" + (c.g(m, 2) ?? "")
      let u = c.g(m, 3) ?? ""
      if ["基那", "块钱", "元"].contains(u) || u.lowercased() == "kina" {
        moneyCand(m, u, range, prio: 15)
      } else { quantityCand(m, range, u, true, prio: 15) }
    }
    // 百分比 / 序数
    c.scan("(" + num + #")\s*%|百分之("# + num + ")") { m in
      let n = c.g(m, 1) ?? c.g(m, 2) ?? ""
      c.add(m, 25, .percent, n + "%", n + "%")
    }
    c.scan("第(" + num + ")(个|天|次|层|楼|批|组|号)?") { m in
      let n = c.g(m, 1) ?? ""
      c.add(m, 25, .number, "第" + n + (c.g(m, 2) ?? ""), ordinalEn(n))
    }
    // 数量
    c.scan("(" + num + #")\s*(小时|分钟|平方米|立方米|袋|包|箱|件|个|只|条|根|块|吨|车|人|天|秒|台|套|卷|捆|桶|瓶|罐|张|片|双|对|组|批|次|层|楼|步|亩|斤|升|米|倍|年|月|日|号)"#) { m in
      quantityCand(m, c.g(m, 1) ?? "", c.g(m, 2) ?? "", true)
    }
    c.scan("(?i)(" + num + #")\s+(bags?|boxes|pieces?|pcs|workers?|people|days?|hours?|minutes?|seconds?|tonnes?|tons?|metres?|meters?|litres?|liters?|rolls?|sheets?|pairs?|sets?|trucks?|loads?|bricks?|blocks?|months?|years?|times)\b"#) { m in
      quantityCand(m, c.g(m, 1) ?? "", c.g(m, 2) ?? "", false)
    }
    // 比例 / 裸分数 / 裸数字
    c.scan("(" + num + #")\s*:\s*("# + num + ")") { m in
      let disp = (c.g(m, 1) ?? "") + ":" + (c.g(m, 2) ?? "")
      c.add(m, ratioContext(m.range.location) ? 10 : 35, .ratio, disp, disp)
    }
    c.scan(#"(?<!\d)(\d+)\s*/\s*(\d+)(?!\d)"#) { m in
      guard pi(c.g(m, 2)) != 0 else { return }
      let disp = (c.g(m, 1) ?? "") + "/" + (c.g(m, 2) ?? "")
      c.add(m, 35, .ratio, disp, disp)
    }
    c.scan("([+\\-±])?(" + num + ")") { m in
      let ns = s as NSString
      var start = m.range.location
      if c.g(m, 1) != nil && start > 0 {
        let prev = ns.substring(with: NSRange(location: start - 1, length: 1))
        if prev.rangeOfCharacter(from: .alphanumerics) != nil {
          start = m.range(at: 2).location
        }
      }
      let disp = ns.substring(with: NSRange(location: start,
                                            length: m.range.location + m.range.length - start))
      c.out.append(Cand(start: start, end: m.range.location + m.range.length,
                        prio: 90, kind: .number, displayZh: disp, displayEn: disp))
    }
    return c.out
  }

  private static func isYearLike(_ numStr: String) -> Bool {
    guard let v = Double(numStr.replacingOccurrences(of: ",", with: "")) else { return false }
    return v >= 1000 && v <= 2999 && !numStr.contains(".")
  }
  private static func ordinalEn(_ numStr: String) -> String {
    guard let v = Int(numStr.replacingOccurrences(of: ",", with: "")) else { return numStr }
    let mod100 = v % 100, mod10 = v % 10
    var suf = "th"
    if mod100 < 11 || mod100 > 13 {
      if mod10 == 1 { suf = "st" } else if mod10 == 2 { suf = "nd" }
      else if mod10 == 3 { suf = "rd" }
    }
    return numStr + suf
  }
  private static func singular(_ u: String) -> String {
    if u == "boxes" { return "box" }
    if u == "people" { return "people" }
    return u.hasSuffix("s") ? String(u.dropLast()) : u
  }
  private static let zhUnitEn: [String: String] = [
    "袋": "bags", "包": "packs", "箱": "boxes", "件": "pieces", "个": "", "只": "",
    "条": "", "根": "", "块": "", "吨": "tonnes", "车": "truckloads", "人": "people",
    "天": "days", "小时": "hours", "分钟": "minutes", "秒": "seconds", "台": "units",
    "套": "sets", "卷": "rolls", "捆": "bundles", "桶": "barrels", "瓶": "bottles",
    "罐": "cans", "张": "sheets", "片": "pieces", "双": "pairs", "对": "pairs",
    "组": "groups", "批": "batches", "次": "times", "层": "floors", "步": "steps",
    "亩": "mu", "斤": "jin", "升": "litres", "米": "metres", "倍": "times",
    "年": "years", "月": "months", "日": "days", "平方米": "m²", "立方米": "m³",
  ]
  private static let enUnitZh: [String: String] = [
    "bag": "袋", "box": "箱", "piece": "件", "pc": "件", "worker": "工人",
    "people": "人", "day": "天", "hour": "小时", "minute": "分钟", "second": "秒",
    "tonne": "吨", "ton": "吨", "metre": "米", "meter": "米", "litre": "升",
    "liter": "升", "roll": "卷", "sheet": "张", "pair": "双", "set": "套",
    "truck": "车", "load": "车", "brick": "块砖", "block": "块", "month": "个月",
    "year": "年", "time": "次",
  ]
  private static func specZh(_ u: String) -> String {
    switch u.lowercased() {
    case "mm": return "毫米"; case "cm": return "厘米"; case "km": return "公里"
    case "kg": return "千克"; case "mg": return "毫克"; case "ml": return "毫升"
    case "kw": return "千瓦"; case "hz": return "赫兹"
    case "℃", "°c": return "℃"
    case "m²", "m2": return "平方米"; case "m³", "m3": return "立方米"
    case "inch", "inches", "in", "\"", "″": return "寸"
    case "feet", "ft": return "英尺"
    case "m": return "米"; case "g": return "克"; case "l": return "升"
    case "t": return "吨"; case "v": return "伏"; case "a": return "安"
    case "w": return "瓦"
    default: return u
    }
  }
  private static func specEn(_ u: String) -> String {
    switch u {
    case "毫米": return "mm"; case "厘米": return "cm"
    case "千米", "公里": return "km"; case "千克", "公斤": return "kg"
    case "毫升": return "ml"; case "千瓦": return "kW"; case "赫兹": return "Hz"
    case "平方米": return "m²"; case "立方米": return "m³"
    case "英寸", "寸": return " inch"; case "伏": return "V"
    case "安": return "A"; case "瓦": return "W"; case "度": return " degrees"
    case "米": return "m"
    default: break
    }
    switch u.lowercased() {
    case "inch", "inches", "in", "\"", "″": return " inch"
    case "feet", "ft": return " ft"
    case "℃", "°c": return "°C"
    case "m2": return "m²"; case "m3": return "m³"
    case "kw": return "kW"; case "hz": return "Hz"; case "l": return "L"
    default: return u.lowercased()
    }
  }

  // ---------- 口语数字归一 ----------
  private static func normalize(_ input: String) -> String {
    var chars = Array(input)
    for i in chars.indices {
      let c = chars[i]
      if let v = c.unicodeScalars.first?.value, (0xFF10...0xFF19).contains(v) {
        chars[i] = Character(UnicodeScalar(UInt8(0x30 + v - 0xFF10)))
      } else if c == "．" { chars[i] = "." }
      else if c == "：" { chars[i] = ":" }
      else if c == "／" { chars[i] = "/" }
      else if c == "％" { chars[i] = "%" }
      else if c == "，" && i > 0 && i + 1 < chars.count
                && chars[i - 1].isNumber && chars[i + 1].isNumber { chars[i] = "," }
    }
    return normalizeEnSpoken(normalizeZhSpoken(String(chars)))
  }
  private static let zhNumChars = "零一二两三四五六七八九十百千万亿"
  private static let zhUnits = [
    "基那", "块钱", "美元", "小时", "分钟", "平方米", "立方米", "厘米", "毫米",
    "公里", "千米", "千克", "公斤", "毫升", "千瓦", "赫兹", "英寸",
    "元", "块", "角", "毛", "袋", "包", "箱", "件", "个", "只", "条", "根",
    "吨", "车", "人", "天", "日", "月", "年", "号", "点", "分", "秒", "米",
    "斤", "升", "寸", "倍", "度", "层", "楼", "台", "套", "卷", "捆", "桶",
    "瓶", "罐", "张", "片", "双", "对", "组", "批", "次", "步", "亩", "瓦",
    "伏", "安", "里", "路", "室",
  ]
  private static func regexReplace(_ s: String, _ pattern: String,
                                   _ body: (NSTextCheckingResult, NSString) -> String) -> String {
    guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
    let ns = s as NSString
    var out = ""
    var last = 0
    for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
      out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
      out += body(m, ns)
      last = m.range.location + m.range.length
    }
    out += ns.substring(from: last)
    return out
  }
  private static func grp(_ m: NSTextCheckingResult, _ ns: NSString, _ i: Int) -> String {
    guard i < m.numberOfRanges, m.range(at: i).location != NSNotFound else { return "" }
    return ns.substring(with: m.range(at: i))
  }
  private static func normalizeZhSpoken(_ input: String) -> String {
    var s = regexReplace(input, "百分之([" + zhNumChars + "]+)") { m, ns in
      parseZhNumber(grp(m, ns, 1)).map { $0 + "%" } ?? grp(m, ns, 0)
    }
    s = regexReplace(s, "([" + zhNumChars + "]+)点(半|一刻|三刻)") { m, ns in
      guard let v = parseZhNumber(grp(m, ns, 1)) else { return grp(m, ns, 0) }
      return v + String(grp(m, ns, 0).dropFirst(grp(m, ns, 1).count))
    }
    s = regexReplace(s, "([" + zhNumChars + "]+)点([" + zhNumChars + "]+)分") { m, ns in
      if let h = parseZhNumber(grp(m, ns, 1)), let mi = parseZhNumber(grp(m, ns, 2)) {
        return h + "点" + mi + "分"
      }
      return grp(m, ns, 0)
    }
    s = regexReplace(s, "([" + zhNumChars + "]+(?:点[零一二三四五六七八九]+)?)") { m, ns in
      let seq = grp(m, ns, 1)
      let rest = ns.substring(from: m.range.location + m.range.length)
      var unitAfter = zhUnits.contains { rest.hasPrefix($0) } || rest.hasPrefix("%")
      if unitAfter && seq == "一" && rest.hasPrefix("点") && rest.count > 1 {
        let second = rest[rest.index(rest.startIndex, offsetBy: 1)]
        let tail = String(rest.dropFirst())
        if !"半刻钟整分".contains(second)
            && !["开会", "集合", "出发", "上班", "下班", "到", "去", "来", "回"]
              .contains(where: { tail.hasPrefix($0) }) {
          unitAfter = false
        }
      }
      if seq == "万一" { unitAfter = false }
      let prev: String? = m.range.location > 0
        ? ns.substring(with: NSRange(location: m.range.location - 1, length: 1)) : nil
      let ordinal = prev == "第"
      let bigAtEnd = seq.contains(where: { "百千万亿".contains($0) }) && seq != "万一"
        && (rest.isEmpty || "。！？!?.,，、；; ".contains(rest.first!)
            || rest.hasPrefix("钱"))
      let afterDigit = prev?.rangeOfCharacter(from: .decimalDigits) != nil
      if !afterDigit && (unitAfter || ordinal || bigAtEnd),
         let v = parseZhNumber(seq) { return v }
      return seq
    }
    return s
  }
  private static func zhDigit(_ c: Character) -> Int {
    switch c {
    case "零": return 0; case "一": return 1; case "二", "两": return 2
    case "三": return 3; case "四": return 4; case "五": return 5
    case "六": return 6; case "七": return 7; case "八": return 8; case "九": return 9
    default: return -1
    }
  }
  private static func parseZhNumber(_ seq: String) -> String? {
    if seq.isEmpty { return nil }
    if let dot = seq.firstIndex(of: "点") {
      guard let intPart = parseZhInt(String(seq[..<dot])) else { return nil }
      let frac = String(seq[seq.index(after: dot)...])
      if frac.isEmpty { return nil }
      var f = ""
      for ch in frac {
        let d = zhDigit(ch)
        if d < 0 { return nil }
        f += "\(d)"
      }
      return intPart + "." + f
    }
    return parseZhInt(seq)
  }
  private static func parseZhInt(_ seq: String) -> String? {
    if seq.isEmpty { return nil }
    let chars = Array(seq)
    if chars.allSatisfy({ zhDigit($0) >= 0 }) {
      if chars.count == 1 { return "\(zhDigit(chars[0]))" }
      if chars.count >= 4 || seq.contains("零") {
        return chars.map { "\(zhDigit($0))" }.joined()
      }
      return nil
    }
    var total: Int64 = 0, section: Int64 = 0, pending = -1
    var lastUnit: Int64 = 0
    for ch in chars {
      let d = zhDigit(ch)
      if d >= 0 {
        if pending > 0 { return nil }
        pending = d
        continue
      }
      let unit: Int64
      switch ch {
      case "十": unit = 10; case "百": unit = 100; case "千": unit = 1000
      case "万": unit = 10000; case "亿": unit = 100000000
      default: return nil
      }
      if unit >= 10000 {
        var seg = section + (pending > 0 ? Int64(pending) : 0)
        if seg == 0 { seg = 1 }
        total += seg * unit; section = 0; pending = -1; lastUnit = unit
      } else {
        if pending < 0 { pending = 1 }
        section += Int64(pending) * unit; pending = -1; lastUnit = unit
      }
    }
    if pending > 0 {
      let afterZero = chars.count >= 2 && chars[chars.count - 2] == "零"
      if !afterZero && lastUnit >= 100 {
        section += Int64(pending) * (lastUnit / 10)
      } else { section += Int64(pending) }
    }
    return "\(total + section)"
  }
  private static let enOnes: [String: Int] = {
    let words = ["zero","one","two","three","four","five","six","seven","eight",
                 "nine","ten","eleven","twelve","thirteen","fourteen","fifteen",
                 "sixteen","seventeen","eighteen","nineteen"]
    return Dictionary(uniqueKeysWithValues: words.enumerated().map { ($0.element, $0.offset) })
  }()
  private static let enTens: [String: Int] = {
    let words = ["twenty","thirty","forty","fifty","sixty","seventy","eighty","ninety"]
    return Dictionary(uniqueKeysWithValues: words.enumerated().map { ($0.element, ($0.offset + 2) * 10) })
  }()
  private static let tpNum = ["wan": 1, "tu": 2, "tri": 3, "foa": 4,
                              "faiv": 5, "sikis": 6, "et": 8, "nain": 9]
  private static let enUnitWords: Set<String> = [
    "kina","bag","bags","box","boxes","piece","pieces","worker","workers","day",
    "days","hour","hours","minute","minutes","metre","metres","meter","meters",
    "tonne","tonnes","ton","tons","percent","times","roll","rolls","sheet",
    "sheets","load","loads","brick","bricks","block","blocks","inch","inches",
    "foot","feet","litre","litres","liter","liters","month","months","year",
    "years","people","men","dollar","dollars","o'clock",
  ]
  private struct EnPhrase { var value: String; var next: Int; var hasScale: Bool; var tpOnly: Bool }
  private static func parseEnPhrase(_ w: [String], _ i: Int) -> EnPhrase? {
    let n = w.count
    var j = i
    var tp = false
    if (w[j] == "a" || w[j] == "an") && j + 1 < n
        && ["hundred", "thousand", "handet", "tausen"].contains(w[j + 1]) { j += 1 }
    var total: Int64 = 0, current: Int64 = 0
    var any = false, hasScale = false, lastKind = 0
    while j < n {
      let word = w[j]
      if let one = enOnes[word] ?? tpNum[word] {
        if lastKind == 1 { break }
        current += Int64(one)
        if tpNum[word] != nil && enOnes[word] == nil { tp = true }
        any = true; lastKind = 1; j += 1
      } else if let ten = enTens[word] {
        if lastKind == 1 || lastKind == 2 { break }
        current += Int64(ten); any = true; lastKind = 2; j += 1
      } else if word == "hundred" || word == "handet" {
        if lastKind == 3 { break }
        lastKind = 3
        if word == "handet" { tp = true }
        current = (current == 0 ? 1 : current) * 100
        any = true; hasScale = true; j += 1
      } else if word == "thousand" || word == "tausen" || word == "million" {
        if word == "tausen" { tp = true }
        let mult: Int64 = word == "million" ? 1000000 : 1000
        total += (current == 0 ? 1 : current) * mult
        current = 0; any = true; hasScale = true; lastKind = 0; j += 1
      } else if word == "and" && any && j + 1 < n
                  && (enOnes[w[j + 1]] != nil || enTens[w[j + 1]] != nil) {
        j += 1
      } else { break }
    }
    guard any else { return nil }
    let intVal = total + current
    var value = "\(intVal)"
    if j < n && w[j] == "point" && j + 1 < n,
       let first = enOnes[w[j + 1]], first < 10 {
      var frac = ""
      var k = j + 1
      while k < n, let d = enOnes[w[k]], d < 10 { frac += "\(d)"; k += 1 }
      value = "\(intVal)." + frac
      j = k
    }
    return EnPhrase(value: value, next: j, hasScale: hasScale, tpOnly: tp)
  }
  private static func normalizeEnSpoken(_ s: String) -> String {
    guard let re = try? NSRegularExpression(pattern: #"[A-Za-z']+"#) else { return s }
    let ns = s as NSString
    var words: [String] = []
    var spans: [NSRange] = []
    for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
      words.append(ns.substring(with: m.range).lowercased())
      spans.append(m.range)
    }
    var out = ""
    var pos = 0
    var i = 0
    while i < words.count {
      let ph = parseEnPhrase(words, i)
      var before = spans[i].location - 1
      while before >= 0 && ns.substring(with: NSRange(location: before, length: 1)) == " " {
        before -= 1
      }
      let afterDigit = before >= 0
        && ns.substring(with: NSRange(location: before, length: 1))
          .rangeOfCharacter(from: .decimalDigits) != nil
      var convert = false
      if !afterDigit, let ph {
        let next = ph.next < words.count ? words[ph.next] : nil
        if let next, enUnitWords.contains(next) { convert = true }
        else if ph.hasScale { convert = true }
        else if ph.next - i >= 2 { convert = true }
        else if ph.tpOnly { convert = false }
        else if words[i] != "one" {
          let end = spans[ph.next - 1].location + spans[ph.next - 1].length
          let rest = ns.substring(from: end).trimmingCharacters(in: .whitespaces)
          if rest.isEmpty || rest.hasPrefix(".") || rest.hasPrefix("!")
              || rest.hasPrefix("?") { convert = true }
        }
      }
      if convert, let ph {
        out += ns.substring(with: NSRange(location: pos, length: spans[i].location - pos))
        out += ph.value
        pos = spans[ph.next - 1].location + spans[ph.next - 1].length
        i = ph.next
      } else { i += 1 }
    }
    out += ns.substring(from: pos)
    return out
  }
}

// ---------- 在线双引擎竞速 + 长文分块 ----------
enum KYEngine {
  static func chunk(_ text: String, maxLen: Int) -> [String] {
    if text.count <= maxLen { return [text] }
    var out: [String] = []; var cur = ""
    for part in text.components(separatedBy: CharacterSet(charactersIn: "。！？.!?\n")) {
      let piece = part
      if cur.count + piece.count + 1 > maxLen && !cur.isEmpty {
        out.append(cur); cur = piece
      } else {
        cur = cur.isEmpty ? piece : cur + "。" + piece
      }
      while cur.count > maxLen {
        out.append(String(cur.prefix(maxLen))); cur = String(cur.dropFirst(maxLen))
      }
    }
    if !cur.isEmpty { out.append(cur) }
    return out.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
  }
  static func google(text: String, from: String, to: String) async throws -> (String, String?) {
    var results: [String] = []; var detected: String? = nil
    for part in chunk(text, maxLen: 1200) {
      var comps = URLComponents(string: "https://translate.googleapis.com/translate_a/single")!
      comps.queryItems = [URLQueryItem(name: "client", value: "gtx"),
                          URLQueryItem(name: "sl", value: from == "auto" ? "auto" : from),
                          URLQueryItem(name: "tl", value: to),
                          URLQueryItem(name: "dt", value: "t"),
                          URLQueryItem(name: "q", value: part)]
      var req = URLRequest(url: comps.url!, timeoutInterval: 14)
      req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
      let (data, _) = try await URLSession.shared.data(for: req)
      guard let arr = try JSONSerialization.jsonObject(with: data) as? [Any],
            let segs = arr.first as? [Any] else { throw NSError(domain: "KY", code: 1) }
      var joined = ""
      for seg in segs {
        if let s = seg as? [Any], let t = s.first as? String { joined += t }
      }
      if arr.count > 2, let d = arr[2] as? String { detected = d }
      if joined.isEmpty { throw NSError(domain: "KY", code: 2) }
      results.append(joined)
    }
    return (results.joined(separator: "\n"), detected)
  }
  static func myMemory(text: String, from: String, to: String) async throws -> String {
    let src = from == "auto" ? (KY.containsCJK(text) ? "zh-CN" : "en") : from
    var results: [String] = []
    for part in chunk(text, maxLen: 400) {
      var comps = URLComponents(string: "https://api.mymemory.translated.net/get")!
      comps.queryItems = [URLQueryItem(name: "q", value: part),
                          URLQueryItem(name: "langpair", value: "\(src)|\(to)")]
      var req = URLRequest(url: comps.url!, timeoutInterval: 14)
      req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
      let (data, _) = try await URLSession.shared.data(for: req)
      guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let rd = obj["responseData"] as? [String: Any],
            let t = rd["translatedText"] as? String, !t.isEmpty,
            !t.uppercased().contains("QUERY LENGTH LIMIT"),
            !t.uppercased().contains("INVALID") else { throw NSError(domain: "KY", code: 3) }
      results.append(t)
    }
    return results.joined(separator: "\n")
  }
  /// 双引擎并行竞速，先成功者胜，14 秒超时
  static func race(text: String, from: String, to: String) async -> (text: String, engine: String, detected: String?)? {
    await withTaskGroup(of: (String, String, String?)?.self) { group in
      group.addTask {
        if let r = try? await google(text: text, from: from, to: to) { return (r.0, "Google", r.1) }
        return nil
      }
      group.addTask {
        if let r = try? await myMemory(text: text, from: from, to: to) { return (r, "MyMemory", nil) }
        return nil
      }
      group.addTask {
        try? await Task.sleep(nanoseconds: 14_000_000_000)
        return nil
      }
      for await result in group {
        if let result = result {
          group.cancelAll()
          return (result.0, result.1, result.2)
        }
      }
      return nil
    }
  }
}

// ---------- TTS / 语音识别 ----------
final class KYSpeech: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
  static let shared = KYSpeech()
  private let synth = AVSpeechSynthesizer()
  @Published var speaking = false
  override init() { super.init(); synth.delegate = self }
  func speak(_ text: String, language: String, rate: Float = 0.45) {
    if text.isEmpty { return }
    synth.stopSpeaking(at: .immediate)
    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio,
                                                     options: [.duckOthers])
    try? AVAudioSession.sharedInstance().setActive(true)
    let u = AVSpeechUtterance(string: text)
    u.voice = AVSpeechSynthesisVoice(language: language)
    u.rate = rate
    synth.speak(u)
  }
  func stop() { synth.stopSpeaking(at: .immediate) }
  func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
    DispatchQueue.main.async { self.speaking = true }
  }
  func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
    DispatchQueue.main.async { self.speaking = false }
  }
  func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
    DispatchQueue.main.async { self.speaking = false }
  }
}

final class KYRecognizer: ObservableObject {
  @Published var listening = false
  @Published var transcript = ""
  @Published var errorText = ""
  private var engine: AVAudioEngine?
  private var task: SFSpeechRecognitionTask?
  deinit { engine?.stop(); task?.cancel() }
  func start(language: String) {
    if listening { return }
    errorText = ""; transcript = ""
    SFSpeechRecognizer.requestAuthorization { [weak self] status in
      DispatchQueue.main.async {
        guard status == .authorized else {
          self?.errorText = "语音识别未授权：到系统设置里允许麦克风和语音识别后重试"
          return
        }
        self?.begin(language: language)
      }
    }
  }
  private func begin(language: String) {
    guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)),
          recognizer.isAvailable else {
      errorText = "当前语言语音识别不可用（无谷歌/系统服务时请打字输入）"
      return
    }
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(.record, mode: .measurement, options: .duckOthers)
      try session.setActive(true, options: .notifyOthersOnDeactivation)
    } catch { errorText = "麦克风启动失败"; return }
    let engine = AVAudioEngine(); self.engine = engine
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { buf, _ in request.append(buf) }
    engine.prepare()
    do { try engine.start() } catch {
      input.removeTap(onBus: 0); self.engine = nil
      errorText = "麦克风启动失败"; return
    }
    listening = true
    task = recognizer.recognitionTask(with: request) { [weak self] result, error in
      DispatchQueue.main.async {
        if let result = result { self?.transcript = result.bestTranscription.formattedString }
        if error != nil || (result?.isFinal ?? false) { self?.stop() }
      }
    }
  }
  func stop() {
    engine?.stop(); engine?.inputNode.removeTap(onBus: 0)
    task?.cancel(); engine = nil; task = nil; listening = false
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
}

// ---------- 每日提醒（本地通知，早06:40背词/晚19:30主课，可改） ----------
// 晚提醒按星期几拆成 7 条每周重复的通知（ky-remind-pm-1…7，1=周日），
// 每条的星期名与主题在排程时按它自己的触发日写死、到那天自然轮换，
// 不再像旧版单条 ky-remind-pm 那样把排程当天的主题天天重复。
enum KYReminders {
  /// 全部提醒标识（含旧版单条晚提醒，重排时一并清掉做迁移）
  static var allIdentifiers: [String] {
    ["ky-remind-am", "ky-remind-pm"] + (1...7).map { "ky-remind-pm-\($0)" }
  }

  static func currentStatus(completion: @escaping (UNAuthorizationStatus) -> Void) {
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      DispatchQueue.main.async { completion(settings.authorizationStatus) }
    }
  }

  /// 重排提醒。completion 在主线程回调排程后的授权状态：
  /// 已授权（含 provisional/ephemeral）才真排上；未决定会先弹窗申请；
  /// 被拒绝时不排、回调 .denied，由界面明示并引导去系统设置。
  /// 早晚都关时只清掉已排通知，回调当前授权状态（不弹窗）。
  static func schedule(morningOn: Bool, morningH: Int, morningM: Int,
                       eveningOn: Bool, eveningH: Int, eveningM: Int,
                       progressNote: String,
                       completion: ((UNAuthorizationStatus) -> Void)? = nil) {
    let center = UNUserNotificationCenter.current()
    center.removePendingNotificationRequests(withIdentifiers: allIdentifiers)
    guard morningOn || eveningOn else {
      if let completion = completion { currentStatus(completion: completion) }
      return
    }
    center.getNotificationSettings { settings in
      switch settings.authorizationStatus {
      case .authorized, .provisional, .ephemeral:
        addRequests(center: center, morningOn: morningOn, morningH: morningH, morningM: morningM,
                    eveningOn: eveningOn, eveningH: eveningH, eveningM: eveningM,
                    progressNote: progressNote)
        if let completion = completion {
          let status = settings.authorizationStatus
          DispatchQueue.main.async { completion(status) }
        }
      case .notDetermined:
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
          if granted {
            addRequests(center: center, morningOn: morningOn, morningH: morningH, morningM: morningM,
                        eveningOn: eveningOn, eveningH: eveningH, eveningM: eveningM,
                        progressNote: progressNote)
          }
          if let completion = completion {
            DispatchQueue.main.async { completion(granted ? .authorized : .denied) }
          }
        }
      default:  // .denied：不排，界面负责明示+引导系统设置
        if let completion = completion {
          DispatchQueue.main.async { completion(.denied) }
        }
      }
    }
  }

  private static func addRequests(center: UNUserNotificationCenter,
                                  morningOn: Bool, morningH: Int, morningM: Int,
                                  eveningOn: Bool, eveningH: Int, eveningM: Int,
                                  progressNote: String) {
    // 下标与 Calendar weekday 对齐：1=周日 … 7=周六，主题沿用旧版按星期映射
    let weekdayNames = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
    let eveningTopics = ["Ogden 连播复习", "翻卡复习到期词", "工地短语跟读", "词汇量小测",
                         "听写练习", "CLB 4 检查点练习", "错题本清零"]
    if morningOn {
      let c = UNMutableNotificationContent()
      c.title = "快译 · 早上背词"
      c.body = "Ogden 新词 + 到期复习，约 10 分钟。" + progressNote
      c.sound = .default
      var dc = DateComponents(); dc.hour = morningH; dc.minute = morningM
      center.add(UNNotificationRequest(identifier: "ky-remind-am", content: c,
        trigger: UNCalendarNotificationTrigger(dateMatching: dc, repeats: true)))
    }
    if eveningOn {
      for wd in 1...7 {
        let c = UNMutableNotificationContent()
        c.title = "快译 · 晚上主课（\(weekdayNames[wd])）"
        c.body = "25 分钟：" + eveningTopics[(wd - 1) % eveningTopics.count] + "。" + progressNote
        c.sound = .default
        var dc = DateComponents()
        dc.weekday = wd; dc.hour = eveningH; dc.minute = eveningM
        center.add(UNNotificationRequest(identifier: "ky-remind-pm-\(wd)", content: c,
          trigger: UNCalendarNotificationTrigger(dateMatching: dc, repeats: true)))
      }
    }
  }
}

// ---------- Ogden 连播（后台播放+锁屏控制+断点+中断礼让） ----------
final class KYPlayer: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
  static let shared = KYPlayer()
  @Published var playing = false
  @Published var currentWord = ""
  @Published var currentIndex = -1
  private let synth = AVSpeechSynthesizer()
  private var queue: [KYOgden] = []
  private var pos = 0
  private var stage = 0  // 0词 1中文 2例句 3例句中文（四段连播）
  var rate: Float = 0.45
  var listKey = "all"
  private var remoteConfigured = false

  override init() {
    super.init(); synth.delegate = self
    NotificationCenter.default.addObserver(self, selector: #selector(handleInterruption(_:)),
      name: AVAudioSession.interruptionNotification, object: nil)
  }
  @objc private func handleInterruption(_ n: Notification) {
    guard let info = n.userInfo,
          let type = info[AVAudioSessionInterruptionTypeKey] as? UInt,
          AVAudioSession.InterruptionType(rawValue: type) == .began else { return }
    pause()  // 来电/他 App 出声自动暂停（音频焦点礼让）
  }
  private func configureRemote() {
    if remoteConfigured { return }
    remoteConfigured = true
    let center = MPRemoteCommandCenter.shared()
    center.playCommand.addTarget { [weak self] _ in self?.resume(); return .success }
    center.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
    center.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
    center.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
    center.stopCommand.addTarget { [weak self] _ in self?.stop(); return .success }
  }
  private func updateNowPlaying() {
    guard pos < queue.count else { return }
    let w = queue[pos]
    MPNowPlayingInfoCenter.default().nowPlayingInfo = [
      MPMediaItemPropertyTitle: "\(w.word) \(w.zh)",
      MPMediaItemPropertyArtist: "快译 Ogden 850 连播",
      MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
    ]
  }
  func start(words: [KYOgden], from index: Int, listKey: String, rate: Float) {
    guard !words.isEmpty else { playing = false; return }
    queue = words; pos = max(0, min(index, words.count - 1)); stage = 0
    self.listKey = listKey; self.rate = rate
    configureRemote()
    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio,
                                                     options: [.duckOthers])
    try? AVAudioSession.sharedInstance().setActive(true)
    playing = true
    speakStage()
  }
  private func speakStage() {
    guard playing, pos >= 0, pos < queue.count else { playing = false; return }
    let w = queue[pos]
    currentWord = w.word; currentIndex = w.id
    saveBreakpoint()
    updateNowPlaying()
    let (text, lang): (String, String)
    switch stage {
    case 0: (text, lang) = (w.word, "en-US")
    case 1: (text, lang) = (w.zh, "zh-CN")
    case 2: (text, lang) = (w.example, "en-US")
    default: (text, lang) = (w.exampleZh, "zh-CN")
    }
    if text.isEmpty { advance(); return }
    let u = AVSpeechUtterance(string: text)
    u.voice = AVSpeechSynthesisVoice(language: lang)
    u.rate = rate
    synth.speak(u)
  }
  private func advance() {
    stage += 1
    if stage > 3 { stage = 0; pos += 1 }
    if pos >= queue.count { stop(); return }
    speakStage()
  }
  func pause() {
    playing = false; synth.stopSpeaking(at: .immediate); updateNowPlaying(); saveBreakpoint()
  }
  func resume() {
    if queue.isEmpty { return }
    playing = true; speakStage()
  }
  func next() {
    guard !queue.isEmpty else { return }
    synth.stopSpeaking(at: .immediate); stage = 0
    pos = min(pos + 1, queue.count - 1); playing = true; speakStage()
  }
  func previous() {
    guard !queue.isEmpty else { return }
    synth.stopSpeaking(at: .immediate); stage = 0
    pos = max(pos - 1, 0); playing = true; speakStage()
  }
  func stop() {
    playing = false; synth.stopSpeaking(at: .immediate)
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    saveBreakpoint()
    currentWord = ""; currentIndex = -1  // 停了就不再显示「正在播」
  }
  private func saveBreakpoint() {
    guard pos < queue.count else { return }
    let bp: [String: Any] = ["listKey": listKey, "word": queue[pos].word, "stage": stage]
    UserDefaults.standard.set(bp, forKey: "ky-ogden-breakpoint")
  }
  static func breakpoint() -> (listKey: String, word: String)? {
    guard let bp = UserDefaults.standard.dictionary(forKey: "ky-ogden-breakpoint"),
          let k = bp["listKey"] as? String, let w = bp["word"] as? String else { return nil }
    return (k, w)
  }
  func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
    DispatchQueue.main.async { if self.playing { self.advance() } }
  }
}

// ---------- 学单词状态（与安卓 kuaiyi_learn 同构） ----------
struct KYWordState: Codable {
  var lvl = 0; var due = ""; var wt = 0; var streak = 0; var star = false
  init() {}
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    lvl = try c.decodeIfPresent(Int.self, forKey: .lvl) ?? 0
    due = try c.decodeIfPresent(String.self, forKey: .due) ?? ""
    wt = try c.decodeIfPresent(Int.self, forKey: .wt) ?? 0
    streak = try c.decodeIfPresent(Int.self, forKey: .streak) ?? 0
    star = try c.decodeIfPresent(Bool.self, forKey: .star) ?? false
  }
}
struct KYLearnState: Codable {
  var words: [String: KYWordState] = [:]
  var group = "tier"           // tier/site/ogden/star/wrong
  var dailyGoal = 20
  var checkins: [String: Int] = [:]   // 日期 -> 当日完成数
  var combo = 0; var bestCombo = 0
  var sessionWord = ""; var sessionGroup = ""  // 继续学习断点
  var vocabBest = 0; var ogdenTestBest = 0
  init() {}
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    words = try c.decodeIfPresent([String: KYWordState].self, forKey: .words) ?? [:]
    group = try c.decodeIfPresent(String.self, forKey: .group) ?? "tier"
    dailyGoal = try c.decodeIfPresent(Int.self, forKey: .dailyGoal) ?? 20
    checkins = try c.decodeIfPresent([String: Int].self, forKey: .checkins) ?? [:]
    combo = try c.decodeIfPresent(Int.self, forKey: .combo) ?? 0
    bestCombo = try c.decodeIfPresent(Int.self, forKey: .bestCombo) ?? 0
    sessionWord = try c.decodeIfPresent(String.self, forKey: .sessionWord) ?? ""
    sessionGroup = try c.decodeIfPresent(String.self, forKey: .sessionGroup) ?? ""
    vocabBest = try c.decodeIfPresent(Int.self, forKey: .vocabBest) ?? 0
    ogdenTestBest = try c.decodeIfPresent(Int.self, forKey: .ogdenTestBest) ?? 0
  }
}
enum KYLearn {
  static let ladder = [0, 1, 2, 4, 7, 15, 30, 60]
  static let siteWords = ["construction","warehouse","scaffold","safety","helmet","concrete","cement",
    "steel","crane","forklift","container","unload","load","cargo","delivery","invoice","quantity",
    "quality","inspect","check","count","sign","tool","hammer","wrench","drill","ladder","rope",
    "gloves","boots","vest","danger","warning","careful","heavy","lift","carry","move","stack",
    "store","damage","broken","repair","machine","engine","fuel","diesel","oil","water","pipe"]
  static func load() -> KYLearnState {
    guard let d = UserDefaults.standard.data(forKey: "ky-learn"),
          let s = try? JSONDecoder().decode(KYLearnState.self, from: d) else { return KYLearnState() }
    return s
  }
  static func save(_ s: KYLearnState) {
    if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: "ky-learn") }
  }
  /// grade: 2认识 1模糊 0不认识（与安卓 LearnEngine.applyGrade 一致）
  static func applyGrade(state: inout KYLearnState, word: String, grade: Int) {
    var w = state.words[word] ?? KYWordState()
    let today = KY.todayStr()
    let cal = Calendar.current
    func dueStr(_ offset: Int) -> String {
      KY.todayStr(cal.date(byAdding: .day, value: offset, to: Date()) ?? Date())
    }
    switch grade {
    case 2:
      w.lvl = min(7, w.lvl + 1); w.due = dueStr(ladder[w.lvl]); w.streak += 1
      state.combo += 1; state.bestCombo = max(state.bestCombo, state.combo)
    case 1:
      w.lvl = max(0, w.lvl - 1); w.due = dueStr(1); w.streak = 0; state.combo = 0
    default:
      w.lvl = 0; w.due = today; w.streak = 0; w.wt += 1; state.combo = 0
    }
    state.words[word] = w
    state.checkins[today, default: 0] += 1
    state.sessionWord = word
  }
  static func inWrongBook(_ w: KYWordState) -> Bool { w.wt >= 2 && w.streak < 2 }
  /// 到期词（due 非空且 <= 今天；只星标未学过的词 due 为空，不算到期）
  static func dueWords(state: KYLearnState) -> [String] {
    let today = KY.todayStr()
    return state.words.filter { !$0.value.due.isEmpty && $0.value.due <= today }
      .sorted { ($0.value.due, $0.key) < ($1.value.due, $1.key) }
      .map { $0.key }
  }
  static func wrongWords(state: KYLearnState) -> [String] {
    state.words.filter { inWrongBook($0.value) }
      .sorted { a, b in
        a.value.wt != b.value.wt ? a.value.wt > b.value.wt : a.key < b.key
      }
      .map { $0.key }
  }
  /// 未来 7 天复习量：今天一格含全部逾期（due <= 今天），其后按日精确计
  static func forecastDue(state: KYLearnState) -> [Int] {
    var out = [Int](repeating: 0, count: 7)
    let cal = Calendar.current
    let today = KY.todayStr()
    out[0] = state.words.values.filter { !$0.due.isEmpty && $0.due <= today }.count
    for i in 1..<7 {
      let day = KY.todayStr(cal.date(byAdding: .day, value: i, to: Date()) ?? Date())
      out[i] = state.words.values.filter { $0.due == day }.count
    }
    return out
  }
  static func retention(state: KYLearnState) -> (total: Int, stable: Int, pct: Int, shaky: Int) {
    let lvls = state.words.values.map { $0.lvl }
    let stable = lvls.filter { $0 >= 4 }.count
    let pct = lvls.isEmpty ? 0 : Int((Double(stable) / Double(lvls.count) * 100).rounded())
    return (lvls.count, stable, pct, lvls.count - stable)
  }
  static func streakDays(state: KYLearnState) -> Int {
    var days = 0; let cal = Calendar.current
    for i in 0..<365 {
      let day = KY.todayStr(cal.date(byAdding: .day, value: -i, to: Date()) ?? Date())
      if (state.checkins[day] ?? 0) > 0 { days += 1 }
      else if i > 0 { break }
    }
    return days
  }
}

// ---------- CLB 4 检查点 ----------
struct KYExamAttempt: Codable {
  var date: String; var practice: Bool
  var l: Int; var lTotal: Int; var r: Int; var rTotal: Int; var spk: Int
  init(date: String, practice: Bool, l: Int, lTotal: Int, r: Int, rTotal: Int, spk: Int) {
    self.date = date; self.practice = practice; self.l = l; self.lTotal = lTotal
    self.r = r; self.rTotal = rTotal; self.spk = spk
  }
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    date = try c.decodeIfPresent(String.self, forKey: .date) ?? ""
    practice = try c.decodeIfPresent(Bool.self, forKey: .practice) ?? false
    l = try c.decodeIfPresent(Int.self, forKey: .l) ?? 0
    lTotal = try c.decodeIfPresent(Int.self, forKey: .lTotal) ?? 0
    r = try c.decodeIfPresent(Int.self, forKey: .r) ?? 0
    rTotal = try c.decodeIfPresent(Int.self, forKey: .rTotal) ?? 0
    spk = try c.decodeIfPresent(Int.self, forKey: .spk) ?? 0
  }
}
struct KYExamState: Codable {
  var practiceMode = false
  var attempts: [String: [KYExamAttempt]] = [:]
  var drafts: [String: String] = [:]
  init() {}
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    practiceMode = try c.decodeIfPresent(Bool.self, forKey: .practiceMode) ?? false
    attempts = try c.decodeIfPresent([String: [KYExamAttempt]].self, forKey: .attempts) ?? [:]
    drafts = try c.decodeIfPresent([String: String].self, forKey: .drafts) ?? [:]
  }
}
enum KYExam {
  static let planStartEpochDay = 20763  // 2026-11-06
  static func load() -> KYExamState {
    guard let d = UserDefaults.standard.data(forKey: "ky-exam"),
          let s = try? JSONDecoder().decode(KYExamState.self, from: d) else { return KYExamState() }
    return s
  }
  static func save(_ s: KYExamState) {
    if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: "ky-exam") }
  }
  static func weekOf(epochDay: Int) -> Int {
    let diff = epochDay - planStartEpochDay
    return diff < 0 ? 0 : diff / 7 + 1
  }
  static func unlockDay(_ checkpoint: Int) -> Int { planStartEpochDay + 4 * checkpoint * 7 - 1 }
  static func isUnlocked(_ checkpoint: Int, epochDay: Int) -> Bool { epochDay >= unlockDay(checkpoint) }
  static func band(correct: Int, total: Int) -> Double {
    if total <= 0 { return 0 }
    let r = Double(correct) / Double(total)
    if r >= 0.93 { return 5.0 }; if r >= 0.79 { return 4.5 }
    if r >= 0.64 { return 4.0 }; if r >= 0.50 { return 3.5 }
    if r >= 0.36 { return 3.0 }; return 2.5
  }
  static func fmtBand(_ b: Double) -> String {
    b == b.rounded() ? "\(Int(b)).0" : "\(b)"
  }
  /// 题库：内置保底 + 线上版本更高才换
  static func bankJSON() -> [String: Any]? {
    if let d = UserDefaults.standard.data(forKey: "ky-clb4-bank"),
       let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { return obj }
    guard let url = Bundle.main.url(forResource: "ky-clb4", withExtension: "json"),
          let d = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
    return obj
  }
  static func bankVersion() -> Int { bankJSON()?["version"] as? Int ?? 0 }
  static func refreshBank() async -> String {
    guard let url = URL(string: "https://fy.vi.gs/exam/clb4.json"),
          let (data, _) = try? await URLSession.shared.data(from: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let cps = obj["checkpoints"] as? [[String: Any]], !cps.isEmpty,
          cps.allSatisfy({ ($0["id"] as? Int) != nil && $0["sections"] as? [String: Any] != nil }),
          let v = obj["version"] as? Int else {
      return "题库更新失败（离线或新题库格式不对），继续用现有题库 v\(bankVersion())"
    }
    if v > bankVersion() {
      UserDefaults.standard.set(data, forKey: "ky-clb4-bank")
      return "题库已更新到 v\(v)"
    }
    return "题库已是最新 v\(bankVersion())"
  }
  static func checkpoints() -> [[String: Any]] {
    (bankJSON()?["checkpoints"] as? [[String: Any]]) ?? []
  }
}
