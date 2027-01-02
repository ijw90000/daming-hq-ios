import SwiftUI
import Foundation
import UniformTypeIdentifiers
import PhotosUI
import UIKit
import UserNotifications
import AVFoundation
import Speech
import SQLite3
import CryptoKit
import LocalAuthentication
import CommonCrypto
import WidgetKit

// 大明小账本（内嵌版，对齐安卓 v1.81 / 网页 v1.81.1）
// 无账号、无云同步，数据只存本机 Documents/xzb-native.json；
// JSON 整库备份与安卓/网页同 schema 互通（包裹格式 + repayments/recurrences/photos/giftPhotos）。

let XZB_VERSION = "1.81"
let XZB_VERSION_CODE = 28


// MARK: - 共享：联系方式配置 / 加密备份信封 / 小组件摘要 / 次级鉴权
// （小账本、家康、快译同模块共用；小组件 target 只读 App Group 摘要）

/// 微信号不硬编码：优先用户自设，其次服务端配置 dm.vi.gs/contact.json 的 wechat 字段；
/// 两边都没有则返回空串，界面隐藏复制项。服务端值做格式校验，防配置被篡改塞垃圾串。
enum DMContactConfig {
  private static let userKey = "dm-contact-wechat-user"
  private static let serverKey = "dm-contact-wechat-server"
  static func valid(_ s: String) -> Bool {
    s.range(of: #"^[A-Za-z][A-Za-z0-9_-]{5,19}$"#, options: .regularExpression) != nil
  }
  static func current() -> String {
    let user = UserDefaults.standard.string(forKey: userKey) ?? ""
    if valid(user) { return user }
    let server = UserDefaults.standard.string(forKey: serverKey) ?? ""
    return valid(server) ? server : ""
  }
  static func userSet() -> String {
    let user = UserDefaults.standard.string(forKey: userKey) ?? ""
    return valid(user) ? user : ""
  }
  /// 用户自设（传空串清除，回到服务端配置）；格式不对返回 false 不保存
  @discardableResult
  static func setUser(_ s: String) -> Bool {
    let v = s.trimmingCharacters(in: .whitespaces)
    if v.isEmpty {
      UserDefaults.standard.removeObject(forKey: userKey)
      return true
    }
    guard valid(v) else { return false }
    UserDefaults.standard.set(v, forKey: userKey)
    return true
  }
  /// 拉服务端配置并缓存；拉不到/格式不对保留旧缓存，返回当前生效值
  static func refresh() async -> String {
    if let url = URL(string: "https://dm.vi.gs/contact.json") {
      var req = URLRequest(url: url)
      req.timeoutInterval = 8
      if let (data, resp) = try? await URLSession.shared.data(for: req),
         (resp as? HTTPURLResponse)?.statusCode == 200,
         let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
         let wechat = obj["wechat"] as? String, valid(wechat) {
        UserDefaults.standard.set(wechat, forKey: serverKey)
      }
    }
    return current()
  }
}

/// 加密备份信封：PBKDF2-HMAC-SHA256 派生 256 位密钥 + AES-256-GCM。
/// 默认导出走信封；旧明文 JSON 仍可导入（界面明示未加密警告）。
/// 取舍：信封只有新版总部能导入，安卓/网页版打不开；明文可互通但任何人拿到文件都能读。
enum DMEnvelope {
  static let format = "daming-encrypted-backup"
  static let iterations = 210_000

  static func isEnvelope(_ data: Data) -> Bool {
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return false }
    return (obj["format"] as? String) == format
  }
  static func appName(_ data: Data) -> String {
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return "" }
    return obj["app"] as? String ?? ""
  }
  private static func deriveKey(password: String, salt: Data, rounds: Int) -> SymmetricKey? {
    var derived = Data(count: 32)
    let pw = Array(password.utf8)
    let ok: Int32 = derived.withUnsafeMutableBytes { out in
      salt.withUnsafeBytes { saltPtr in
        CCKeyDerivationPBKDF(
          CCPBKDFAlgorithm(kCCPBKDF2), pw, pw.count,
          saltPtr.bindMemory(to: UInt8.self).baseAddress, salt.count,
          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds),
          out.bindMemory(to: UInt8.self).baseAddress, 32)
      }
    }
    guard ok == kCCSuccess else { return nil }
    return SymmetricKey(data: derived)
  }
  /// 明文备份 Data -> 信封 JSON Data；密码至少 6 位（调用方先校验并提示）
  static func seal(plaintext: Data, password: String, app: String) -> Data? {
    var salt = Data(count: 16)
    let rc = salt.withUnsafeMutableBytes {
      SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!)
    }
    guard rc == errSecSuccess,
          let key = deriveKey(password: password, salt: salt, rounds: iterations),
          let sealed = try? AES.GCM.seal(plaintext, using: key) else { return nil }
    let obj: [String: Any] = [
      "format": format, "version": 1, "app": app,
      "kdf": "PBKDF2-HMAC-SHA256", "iterations": iterations,
      "salt": salt.base64EncodedString(),
      "cipher": "AES-256-GCM",
      "nonce": Data(sealed.nonce).base64EncodedString(),
      "ciphertext": sealed.ciphertext.base64EncodedString(),
      "tag": sealed.tag.base64EncodedString(),
      "exportedAt": Int64(Date().timeIntervalSince1970 * 1000),
    ]
    return try? JSONSerialization.data(withJSONObject: obj,
                                       options: [.prettyPrinted, .sortedKeys])
  }
  /// 信封 -> 明文备份 Data；密码错/文件损坏返回 nil
  static func open(_ data: Data, password: String) -> Data? {
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          (obj["format"] as? String) == format,
          let saltB64 = obj["salt"] as? String, let salt = Data(base64Encoded: saltB64),
          let nonceB64 = obj["nonce"] as? String, let nonceData = Data(base64Encoded: nonceB64),
          let ctB64 = obj["ciphertext"] as? String, let ct = Data(base64Encoded: ctB64),
          let tagB64 = obj["tag"] as? String, let tag = Data(base64Encoded: tagB64)
    else { return nil }
    let rounds = (obj["iterations"] as? NSNumber)?.intValue ?? iterations
    guard rounds >= 10_000, rounds <= 2_000_000,
          let key = deriveKey(password: password, salt: salt, rounds: rounds),
          let nonce = try? AES.GCM.Nonce(data: nonceData),
          let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ct, tag: tag)
    else { return nil }
    return try? AES.GCM.open(box, using: key)
  }
}

/// 小组件摘要写 App Group：只写隐私遮罩后的计数/状态，不写金额、姓名、健康数值；
/// 小组件点按深链 daminghq://xiaozhangben / daminghq://jiakang（路由在总部壳）。
enum DMWidgetSummary {
  static let suiteName = "group.gs.vi.daminghq"
  static func write(key: String, title: String, lines: [String], deepLink: String) {
    guard let defaults = UserDefaults(suiteName: suiteName) else { return }
    let obj: [String: Any] = [
      "title": title, "lines": lines, "deepLink": deepLink,
      "updatedAt": Int64(Date().timeIntervalSince1970 * 1000),
    ]
    if let data = try? JSONSerialization.data(withJSONObject: obj) {
      defaults.set(data, forKey: key)
    }
    WidgetCenter.shared.reloadAllTimelines()
  }
}

/// 明文导出（CSV/Excel/.db/报告/明文 JSON）前的次级鉴权：
/// 设备生物识别或设备密码；设备没设密码时返回 true 交给明文确认弹窗兜底。
enum DMSecondaryAuth {
  static func authenticate(reason: String, done: @escaping (Bool) -> Void) {
    let ctx = LAContext()
    var err: NSError?
    guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
      done(true)  // 设备无密码/无生物识别：不假装鉴权过，靠明文确认明示
      return
    }
    ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
      DispatchQueue.main.async { done(ok) }
    }
  }
}

/// 联系方式自设行（关于页共用）：未配置时只显示自设入口，不显示复制项
struct DMContactSettingsRow: View {
  @State private var wechat = DMContactConfig.current()
  @State private var draft = DMContactConfig.userSet()
  @State private var note = ""
  var onCopy: (String) -> Void = { _ in }
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if !wechat.isEmpty {
        Button {
          UIPasteboard.general.string = wechat
          onCopy(wechat)
        } label: {
          Text("💬 微信：\(wechat)（点按复制）")
            .font(.system(size: 14, weight: .semibold))
        }
      }
      HStack(spacing: 8) {
        TextField("自设微信号（留空用服务端配置）", text: $draft)
          .autocorrectionDisabled(true)
          .font(.system(size: 14))
          .padding(9).background(Color.gray.opacity(0.10)).cornerRadius(10)
        Button("保存") {
          if DMContactConfig.setUser(draft) {
            wechat = DMContactConfig.current()
            note = draft.trimmingCharacters(in: .whitespaces).isEmpty
              ? "已清除自设，回到服务端配置" : "✅ 微信号已保存"
          } else {
            note = "格式不对：字母开头，6–20 位字母/数字/下划线/连字符"
          }
        }.font(.system(size: 14, weight: .semibold))
      }
      if !note.isEmpty {
        Text(note).font(.system(size: 12)).foregroundColor(.secondary)
      }
    }
    .task { wechat = await DMContactConfig.refresh() }
  }
}



// MARK: - 小账本皮肤（模块内作用域，照安卓：蓝顶栏/浅灰底/白圆角卡/蓝主按钮/支出红收入绿）
// 只在本文件生效，不改 HQNativeB 共享组件与总部壳配色。

enum XZBStyle {
  static let blue = Color(red: 0.10, green: 0.42, blue: 0.85)
  static let blueDark = Color(red: 0.06, green: 0.30, blue: 0.68)
  static let bg = Color(red: 0.94, green: 0.95, blue: 0.97)
  static let card = Color.white
  static let text = Color(red: 0.12, green: 0.14, blue: 0.18)
  static let sub = Color(red: 0.45, green: 0.48, blue: 0.54)
  static let field = Color(red: 0.94, green: 0.95, blue: 0.97)
  static let line = Color(red: 0.88, green: 0.90, blue: 0.93)
  static let red = Color(red: 0.90, green: 0.25, blue: 0.22)
  static let green = Color(red: 0.13, green: 0.62, blue: 0.32)
  static let orange = Color(red: 0.95, green: 0.55, blue: 0.15)
  static let catPalette: [Color] = [
    Color(red: 0.96, green: 0.55, blue: 0.25), Color(red: 0.20, green: 0.55, blue: 0.90),
    Color(red: 0.85, green: 0.35, blue: 0.60), Color(red: 0.30, green: 0.70, blue: 0.45),
    Color(red: 0.55, green: 0.45, blue: 0.85), Color(red: 0.95, green: 0.75, blue: 0.25),
    Color(red: 0.25, green: 0.75, blue: 0.75), Color(red: 0.90, green: 0.40, blue: 0.35),
    Color(red: 0.45, green: 0.60, blue: 0.30), Color(red: 0.70, green: 0.45, blue: 0.25),
  ]
  /// 分类圆标色：同名恒定同色（按名哈希取色板），与安卓彩色圆标口径一致
  static func catColor(_ name: String) -> Color {
    var h = 0
    for u in name.unicodeScalars { h = (h &* 31) &+ Int(u.value) }
    return catPalette[abs(h) % catPalette.count]
  }
}

struct XZBCard<Content: View>: View {
  @ViewBuilder var content: () -> Content
  var body: some View {
    VStack(alignment: .leading, spacing: 10) { content() }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(14).background(XZBStyle.card).cornerRadius(16)
      .shadow(color: Color.black.opacity(0.05), radius: 4, y: 1)
  }
}
struct XZBTitle: View {
  let t: String
  var body: some View {
    Text(t).font(.system(size: 16 * HQ_FS(), weight: .bold))
      .foregroundColor(XZBStyle.text).padding(.top, 2)
  }
}
struct XZBField: View {
  let title: String
  @Binding var text: String
  var keyboard: UIKeyboardType = .default
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.system(size: 12 * HQ_FS())).foregroundColor(XZBStyle.sub)
      TextField(title, text: $text)
        .font(.system(size: 15 * HQ_FS())).foregroundColor(XZBStyle.text)
        .padding(10).background(XZBStyle.field).cornerRadius(10)
        .autocorrectionDisabled(true).keyboardType(keyboard)
    }
  }
}
struct XZBBtn: View {
  let title: String
  var filled: Bool = true
  var color: Color = XZBStyle.blue
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      Text(title).font(.system(size: 14 * HQ_FS(), weight: .semibold))
        .foregroundColor(filled ? .white : color)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(filled ? color : XZBStyle.field).cornerRadius(12)
    }
  }
}
func xzbSmall(_ s: String, _ opacity: Double = 0.85) -> some View {
  Text(s).font(.system(size: 12 * HQ_FS())).foregroundColor(XZBStyle.sub.opacity(opacity))
}
/// 表单错误条：必须在 sheet 内可见（旧版写父页 msg 被弹窗遮住）
struct XZBErrorBar: View {
  let text: String
  var body: some View {
    if !text.isEmpty {
      HStack(spacing: 6) {
        Image(systemName: "exclamationmark.circle.fill")
        Text(text).font(.system(size: 13 * HQ_FS(), weight: .semibold))
        Spacer()
      }
      .foregroundColor(XZBStyle.red)
      .padding(10).background(XZBStyle.red.opacity(0.10)).cornerRadius(10)
    }
  }
}
/// 红绿双选切换（支出红/收入绿、应收绿/应付红、送礼红/收礼绿照安卓着色）
struct XZBDuoToggle: View {
  let options: [(label: String, tag: String, color: Color)]
  @Binding var sel: String
  var body: some View {
    HStack(spacing: 0) {
      ForEach(Array(options.enumerated()), id: \.offset) { pair in
        Button { sel = pair.element.tag } label: {
          Text(pair.element.label)
            .font(.system(size: 14 * HQ_FS(),
                          weight: sel == pair.element.tag ? .bold : .regular))
            .foregroundColor(sel == pair.element.tag ? .white : XZBStyle.sub)
            .frame(maxWidth: .infinity).padding(.vertical, 9)
            .background(sel == pair.element.tag ? pair.element.color : XZBStyle.field)
        }
      }
    }.cornerRadius(12).clipped()
  }
}
/// 分类圆标（首字 + 色块）
struct XZBCatBadge: View {
  let name: String
  var size: CGFloat = 38
  var body: some View {
    Text(String(name.prefix(1)))
      .font(.system(size: size * 0.42, weight: .bold)).foregroundColor(.white)
      .frame(width: size, height: size)
      .background(XZBStyle.catColor(name)).clipShape(Circle())
  }
}
/// 系统分享面板（导出按需生成后弹出，不再每次保存预写三份导出）
struct XZBShareItem: Identifiable { let url: URL; var id: String { url.path } }
struct XZBShareSheet: UIViewControllerRepresentable {
  let url: URL
  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: [url], applicationActivities: nil)
  }
  func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
/// 数据文件保护：完整保护到首次解锁（锁屏后他人读不到账本文件）
func xzbProtect(_ url: URL) {
  try? FileManager.default.setAttributes(
    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
    ofItemAtPath: url.path)
}
/// 串行后台写盘队列：保存不卡主线程、不重写导出文件（增量保存口径）
enum XZBWriter {
  static let queue = DispatchQueue(label: "xzb.writer", qos: .utility)
  private static func writeNow(_ name: String, _ state: [String: Any]) -> Bool {
    guard JSONSerialization.isValidJSONObject(state),
          let data = try? JSONSerialization.data(withJSONObject: state,
                                                 options: [.sortedKeys]) else { return false }
    let url = hqnDocURL(name)
    do {
      try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      xzbProtect(url)
      return true
    } catch { return false }
  }
  /// 异步写：失败回调主线程明示，不假成功
  static func save(_ name: String, _ state: [String: Any],
                   onError: (() -> Void)? = nil) {
    let snapshot = state
    queue.async {
      if !writeNow(name, snapshot), let onError {
        DispatchQueue.main.async { onError() }
      }
    }
  }
  /// 导入/恢复等必须落盘后才继续的场景同步写，返回是否真落盘
  @discardableResult
  static func saveSync(_ name: String, _ state: [String: Any]) -> Bool {
    queue.sync { writeNow(name, state) }
  }
}

// MARK: - 纯逻辑：ID 归一 / 导入导出 / CSV / 工资公式（自测脚本镜像同一口径）

enum XZBLogic {
  static let sections = ["ledgers", "records", "categories", "debts", "repayments",
                         "gifts", "budgets", "recurrences", "photos", "giftPhotos"]

  /// 任意旧 id（字符串/整数）映射为整数 id，保引用一致；已是唯一正整数则保留
  static func normalizeIDs(_ input: [String: Any]) -> [String: Any] {
    var s = input
    func remap(_ section: String) -> [String: Int] {
      var map: [String: Int] = [:]  // 旧 id -> 新 id（引用指向首个同 id 条目）
      var used = Set<Int>()
      var arr = hqnArr(s, section)
      var next = (arr.compactMap { ($0["id"] as? NSNumber)?.intValue }.max() ?? 0) + 1
      if next < 1 { next = 1 }
      for i in arr.indices {
        let key = hqnStr(arr[i], "id")
        if let n = arr[i]["id"] as? NSNumber,
           n.doubleValue == Double(n.intValue), n.intValue > 0,
           !used.contains(n.intValue) {
          used.insert(n.intValue)
          if map[key] == nil { map[key] = n.intValue }
          arr[i]["id"] = n.intValue
        } else if !key.isEmpty, map[key] != nil,
                  (arr[i]["id"] as? NSNumber) == nil {
          // 字符串 id 重复出现：拆新 id（引用仍指首个），不合并两条数据
          while used.contains(next) { next += 1 }
          arr[i]["id"] = next; used.insert(next); next += 1
        } else {
          // 重复整数 id / 非法 id：拆新 id
          while used.contains(next) { next += 1 }
          arr[i]["id"] = next; used.insert(next)
          if !key.isEmpty, map[key] == nil { map[key] = next }
          next += 1
        }
      }
      s[section] = arr
      return map
    }
    let ledgerMap = remap("ledgers")
    _ = remap("categories")
    let debtMap = remap("debts")
    let giftMap = remap("gifts")
    _ = remap("records")
    _ = remap("repayments")
    _ = remap("recurrences")
    let defaultLedger = hqnArr(s, "ledgers").first.map { Int(hqnNum($0, "id")) } ?? 1
    func fixRef(_ section: String, _ key: String, _ map: [String: Int], fallback: Int?) {
      var arr = hqnArr(s, section)
      for i in arr.indices {
        let raw = hqnStr(arr[i], key)
        if let mapped = map[raw] { arr[i][key] = mapped }
        else if let n = Int(raw), map.values.contains(n) { arr[i][key] = n }
        else if let fb = fallback { arr[i][key] = fb }
      }
      s[section] = arr
    }
    fixRef("records", "ledgerId", ledgerMap, fallback: defaultLedger)
    fixRef("gifts", "ledgerId", ledgerMap, fallback: defaultLedger)
    fixRef("budgets", "ledgerId", ledgerMap, fallback: defaultLedger)
    fixRef("recurrences", "ledgerId", ledgerMap, fallback: defaultLedger)
    fixRef("repayments", "debtId", debtMap, fallback: nil)
    fixRef("photos", "debtId", debtMap, fallback: nil)
    fixRef("giftPhotos", "giftId", giftMap, fallback: nil)
    // 孤儿还款/照片（引用不到债务/人情）不静默删：原样保留，靠 orphanCount 明示
    return s
  }

  /// 孤儿数据计数（还款/照片引用不到债务/人情），导入/启动时明示不静默丢
  static func orphanCount(_ s: [String: Any]) -> Int {
    let debtIds = Set(hqnArr(s, "debts").map { Int(hqnNum($0, "id")) })
    let giftIds = Set(hqnArr(s, "gifts").map { Int(hqnNum($0, "id")) })
    return hqnArr(s, "repayments").filter { !debtIds.contains(Int(hqnNum($0, "debtId"))) }.count
      + hqnArr(s, "photos").filter { !debtIds.contains(Int(hqnNum($0, "debtId"))) }.count
      + hqnArr(s, "giftPhotos").filter { !giftIds.contains(Int(hqnNum($0, "giftId"))) }.count
  }

  /// 组装安卓包裹格式导出对象；photoDataUrl 把内部文件名换成 dataUrl（读不到返回 nil 计失败）
  static func exportObject(state: [String: Any],
                           photoDataUrl: (String) -> String?) -> (obj: [String: Any], missedPhotos: Int) {
    let s = normalizeIDs(state)
    var missed = 0
    func pick(_ section: String, _ keys: [String]) -> [[String: Any]] {
      hqnArr(s, section).map { item in
        var o: [String: Any] = [:]
        for k in keys { o[k] = item[k] ?? NSNull() }
        return o
      }
    }
    var data: [String: Any] = [:]
    data["ledgers"] = pick("ledgers", ["id", "name", "sort"])
    data["months"] = hqnArr(s, "months").map { m -> [String: Any] in
      var o: [String: Any] = [:]
      for k in ["yearMonth", "base", "otHours", "otRate", "bonus", "other", "deduct", "note",
                "updatedAt", "fullDays", "attendDays", "baseSalary", "otDays", "otDayHours",
                "otNightHours", "otPay", "perfScore", "perfUnit", "tax", "social", "source"] {
        o[k] = m[k] ?? (k == "note" || k == "source" ? "" : (k == "otPay" ? -1 : (k == "perfUnit" ? 2000 : 0)))
      }
      return o
    }
    data["records"] = pick("records", ["id", "ledgerId", "type", "category", "amount", "day", "note"])
    data["categories"] = pick("categories", ["id", "name", "type", "sort"])
    data["debts"] = hqnArr(s, "debts").map { d -> [String: Any] in
      ["id": d["id"] ?? 0, "type": hqnStr(d, "type"), "party": hqnStr(d, "party"),
       "amount": hqnNum(d, "amount"), "repaid": hqnNum(d, "repaid"), "note": hqnStr(d, "note"),
       "startDate": hqnStr(d, "startDate"), "dueDate": hqnStr(d, "dueDate"),
       "createdAt": hqnNum(d, "createdAt"), "closed": hqnBool(d, "closed"), "images": ""]
    }
    data["repayments"] = pick("repayments", ["id", "debtId", "amount", "date", "note", "createdAt"])
    data["gifts"] = hqnArr(s, "gifts").map { g -> [String: Any] in
      ["id": g["id"] ?? 0, "name": hqnStr(g, "name"), "amount": hqnNum(g, "amount"),
       "type": hqnStr(g, "type"), "day": hqnStr(g, "day"), "reason": hqnStr(g, "reason"),
       "relation": hqnStr(g, "relation"), "ledgerId": g["ledgerId"] ?? 1,
       "note": hqnStr(g, "note"), "createdAt": hqnNum(g, "createdAt"), "images": ""]
    }
    data["budgets"] = pick("budgets", ["ledgerId", "yearMonth", "amount"])
    data["recurrences"] = hqnArr(s, "recurrences").map { r -> [String: Any] in
      ["id": r["id"] ?? 0, "ledgerId": r["ledgerId"] ?? 1, "type": hqnStr(r, "type"),
       "category": hqnStr(r, "category"), "amount": hqnNum(r, "amount"),
       "dayOfMonth": Int(hqnNum(r, "dayOfMonth")), "note": hqnStr(r, "note"),
       "active": hqnBool(r, "active") ? 1 : 0, "lastMonth": hqnStr(r, "lastMonth")]
    }
    func photos(_ section: String, _ refKey: String) -> [[String: Any]] {
      var out: [[String: Any]] = []
      for p in hqnArr(s, section) {
        let file = hqnStr(p, "file")
        let du = hqnStr(p, "dataUrl").isEmpty ? photoDataUrl(file) : hqnStr(p, "dataUrl")
        if let du, !du.isEmpty {
          out.append([refKey: p[refKey] ?? 0, "name": hqnStr(p, "name"),
                      "createdAt": hqnNum(p, "createdAt"), "dataUrl": du])
        } else { missed += 1 }
      }
      return out
    }
    data["photos"] = photos("photos", "debtId")
    data["giftPhotos"] = photos("giftPhotos", "giftId")
    if let prefs = s["prefs"] as? [String: Any] { data["prefs"] = prefs }
    let root: [String: Any] = [
      "app": "大明小账本", "platform": "ios", "version": XZB_VERSION,
      "versionCode": XZB_VERSION_CODE, "exportedAt": hqnNowMs(), "data": data,
    ]
    return (root, missed)
  }

  /// 解析导入：认安卓包裹格式与旧内嵌扁平格式；savePhoto 把 dataUrl 落盘返回文件名
  /// 返回 (新 state, 照片成功, 照片总数)；budgets/recurrences 缺段时保留现机（照安卓旧备份兼容）
  /// 返回另带 missingSections：备份缺哪段就保留现机哪段（残缺 JSON 不清空其余数据）
  static func importObject(root: [String: Any], current: [String: Any],
                           savePhoto: (String) -> String?)
    -> (state: [String: Any], okPhotos: Int, totalPhotos: Int, missingSections: [String])? {
    let data = (root["data"] as? [String: Any]) ?? root
    func isArr(_ k: String) -> Bool { data[k] is [Any] }
    guard sections.contains(where: { isArr($0) }) || isArr("months") else { return nil }
    var s: [String: Any] = [:]
    var missing: [String] = []
    for k in ["ledgers", "months", "records", "categories", "debts", "repayments", "gifts",
              "budgets", "recurrences", "photos", "giftPhotos"] {
      // 空数组段不清现机（残缺/空备份防整段清空），按缺段保留并明示
      if isArr(k), !(hqnArr(data, k).isEmpty && !hqnArr(current, k).isEmpty) {
        s[k] = hqnArr(data, k)
      } else { s[k] = hqnArr(current, k); missing.append(k) }
    }
    if let prefs = data["prefs"] as? [String: Any] { s["prefs"] = prefs }
    else if let prefs = current["prefs"] as? [String: Any] { s["prefs"] = prefs }
    var ok = 0, total = 0
    func photos(_ section: String, _ refKey: String) -> [[String: Any]] {
      var out: [[String: Any]] = []
      for p in hqnArr(data, section) {
        total += 1
        let du = hqnStr(p, "dataUrl")
        if !du.isEmpty, let file = savePhoto(du) {
          ok += 1
          out.append([refKey: p[refKey] ?? 0, "name": hqnStr(p, "name"),
                      "createdAt": hqnNum(p, "createdAt"), "file": file])
        } else if let safe = XZBPhotoStore.safeFileName(hqnStr(p, "file")) {
          ok += 1
          var q = p; q["file"] = safe
          out.append(q)
        }
      }
      return out
    }
    if isArr("photos") { s["photos"] = photos("photos", "debtId") }
    if isArr("giftPhotos") { s["giftPhotos"] = photos("giftPhotos", "giftId") }
    // months 缺字段补安卓默认（otPay -1 哨兵 / perfUnit 2000），已有字段原样保留不抹
    s["months"] = hqnArr(s, "months").map { m -> [String: Any] in
      var o = m
      if o["otPay"] == nil { o["otPay"] = -1 }
      if o["perfUnit"] == nil || hqnNum(o, "perfUnit") <= 0 { o["perfUnit"] = 2000 }
      return o
    }
    return (normalizeIDs(s), ok, total, missing)
  }

  // MARK: 工资公式（Db.java MonthRecord 口径）
  static func calcOtPay(otDays: Double, dayHours: Double, nightHours: Double) -> Double {
    otDays * 375 + dayHours * 37.5 + nightHours * 41.25
  }
  static func calcPerf(score: Double, unit: Double) -> Double { score / 10 * unit }
  /// 加班工资额：otPay>=0 用存值（手填/试算落库），-1 哨兵按旧口径 otHours*otRate
  static func otPay(_ m: [String: Any]) -> Double {
    let v = hqnHas(m, "otPay") ? hqnNum(m, "otPay") : -1
    return v >= 0 ? v : hqnNum(m, "otHours") * hqnNum(m, "otRate")
  }
  static func gross(_ m: [String: Any]) -> Double {
    hqnNum(m, "base") + otPay(m) + hqnNum(m, "bonus") + hqnNum(m, "other")
  }
  static func net(_ m: [String: Any]) -> Double {
    gross(m) - hqnNum(m, "tax") - hqnNum(m, "social") - hqnNum(m, "deduct")
  }

  // MARK: CSV（列序照安卓：账本,分类,类型,金额,日期,备注；UTF-8 BOM）
  static func csvText(state: [String: Any]) -> String {
    let ledgers = hqnArr(state, "ledgers")
    func nameOf(_ id: Int) -> String {
      ledgers.first { Int(hqnNum($0, "id")) == id }.map { hqnStr($0, "name") } ?? ""
    }
    var lines = ["\u{FEFF}账本,分类,类型,金额,日期,备注"]
    let recs = hqnArr(state, "records").sorted {
      (hqnStr($0, "day"), hqnNum($0, "createdAt")) < (hqnStr($1, "day"), hqnNum($1, "createdAt"))
    }
    for r in recs {
      lines.append([hqnCSVField(nameOf(Int(hqnNum(r, "ledgerId")))),
                    hqnCSVField(hqnStr(r, "category")),
                    hqnStr(r, "type") == "in" ? "收入" : "支出",
                    hqnJSNum(hqnNum(r, "amount")), hqnStr(r, "day"),
                    hqnCSVField(hqnStr(r, "note"))].joined(separator: ","))
    }
    return lines.joined(separator: "\n") + "\n"
  }
  /// 真实日期校验（2027-02-30 这类假日期拒收）
  static func isRealDay(_ day: String) -> Bool {
    guard day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
          let d = hqnParseDate(day) else { return false }
    return hqnFmtDate(d, "yyyy-MM-dd") == day
  }

  /// CSV 导入追加：表头识别（无表头首行不丢）/ 列名映射 / 类型严格校验 /
  /// 真实日期校验 / 与现库+文件内去重 / 新分类入分类表 / 按账本名归入没有新建
  static func importCSV(text: String, state: [String: Any], nextId: (String, [String: Any]) -> Int)
    -> (state: [String: Any], added: Int, skipped: Int, dup: Int, newCats: Int) {
    var s = state
    var ledgers = hqnArr(s, "ledgers")
    var byName: [String: Int] = [:]
    for l in ledgers { byName[hqnStr(l, "name")] = Int(hqnNum(l, "id")) }
    let fallback = ledgers.first.map { Int(hqnNum($0, "id")) } ?? 1
    var records = hqnArr(s, "records")
    var categories = hqnArr(s, "categories")
    func recordKey(_ lid: Int, _ cat: String, _ type: String, _ amt: Double,
                   _ day: String, _ note: String) -> String {
      "\(lid)|\(cat)|\(type)|\(String(format: "%.2f", amt))|\(day)|\(note)"
    }
    func trim(_ v: String) -> String { v.trimmingCharacters(in: .whitespacesAndNewlines) }
    var seen = Set(records.map {
      recordKey(Int(hqnNum($0, "ledgerId")), trim(hqnStr($0, "category")), hqnStr($0, "type"),
                hqnNum($0, "amount"), trim(hqnStr($0, "day")), trim(hqnStr($0, "note")))
    })
    var added = 0, skipped = 0, dup = 0, newCats = 0
    // 列映射：默认 账本,分类,类型,金额,日期,备注；有表头按列名找
    var col = ["ledger": 0, "category": 1, "type": 2, "amount": 3, "day": 4, "note": 5]
    var headerChecked = false
    // 引号内多行备注正确解析：整文按 CSV 规则切行，不按 \n 硬切
    for row in parseCSVRows(text) {
      let p = row.map { $0.trimmingCharacters(in: .whitespaces) }
      if p.allSatisfy({ $0.isEmpty }) { continue }
      if !headerChecked {
        headerChecked = true
        let joined = p.joined(separator: ",")
        if joined.contains("分类") && (joined.contains("金额") || joined.contains("日期")) {
          func find(_ names: [String], _ def: Int) -> Int {
            p.firstIndex { names.contains($0) } ?? def
          }
          col = ["ledger": find(["账本", "账簿"], 0), "category": find(["分类", "类别"], 1),
                 "type": find(["类型", "收支"], 2), "amount": find(["金额", "钱"], 3),
                 "day": find(["日期", "时间"], 4), "note": find(["备注", "说明"], 5)]
          continue // 是表头才跳过；不是表头首行照常导入
        }
      }
      func field(_ k: String) -> String {
        let i = col[k] ?? -1
        return (i >= 0 && i < p.count) ? p[i] : ""
      }
      let category = field("category")
      let typeRaw = field("type")
      let type: String
      switch typeRaw {
      case "收入", "in", "IN", "+": type = "in"
      case "支出", "out", "OUT", "-": type = "out"
      default: skipped += 1; continue // 类型不明不猜成支出
      }
      let amount = Double(field("amount")
        .replacingOccurrences(of: "¥", with: "").replacingOccurrences(of: ",", with: "")
        .replacingOccurrences(of: "元", with: "")) ?? 0
      let day = field("day")
      let note = field("note")
      guard amount.isFinite, amount > 0, amount <= 1e9, !category.isEmpty, isRealDay(day) else {
        skipped += 1; continue
      }
      let ledgerName = field("ledger")
      var lid = byName[ledgerName]
      if lid == nil {
        if ledgerName.isEmpty { lid = fallback }
        else {
          s["ledgers"] = ledgers
          let nid = nextId("ledgers", s)
          ledgers.append(["id": nid, "name": ledgerName, "sort": ledgers.count])
          byName[ledgerName] = nid
          lid = nid
        }
      }
      let key = recordKey(lid ?? fallback, category, type, amount, day, note)
      if seen.contains(key) { dup += 1; continue }
      seen.insert(key)
      // 新分类入分类表（同名同类型没有才加），记一笔宫格里能选到
      if !categories.contains(where: {
        hqnStr($0, "name") == category && hqnStr($0, "type") == type
      }) {
        s["categories"] = categories
        let sort = (categories.filter { hqnStr($0, "type") == type }
          .map { Int(hqnNum($0, "sort")) }.max() ?? -1) + 1
        categories.append(["id": nextId("categories", s), "name": category,
                           "type": type, "sort": sort])
        newCats += 1
      }
      s["records"] = records
      records.append(["id": nextId("records", s), "ledgerId": lid ?? fallback, "type": type,
                      "category": category, "amount": amount, "day": day, "note": note,
                      "createdAt": hqnNowMs()])
      added += 1
    }
    s["ledgers"] = ledgers
    s["records"] = records
    s["categories"] = categories
    return (s, added, skipped, dup, newCats)
  }

  /// CSV 整文解析（引号/双引号转义/引号内换行与逗号）
  static func parseCSVRows(_ textIn: String) -> [[String]] {
    var text = textIn
    if text.hasPrefix("\u{FEFF}") { text = String(text.dropFirst()) }
    var rows: [[String]] = []; var row: [String] = []; var cell = ""
    var inQuotes = false
    let chars = Array(text); var i = 0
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
    return rows
  }

  /// 定时记账补记（照安卓 AppTasks：跨月补、当前月等记账日、短月收敛、脏 lastMonth 只看当月）
  static func runRecurrences(state: [String: Any], today: Date = Date(),
                             nextRecordId: ([String: Any]) -> Int) -> (state: [String: Any], added: Int) {
    var s = state
    var records = hqnArr(s, "records")
    var recs = hqnArr(s, "recurrences")
    let curYm = hqnFmtDate(today, "yyyy-MM")
    let curDay = Calendar.current.component(.day, from: today)
    var added = 0
    func validYm(_ ym: String) -> Bool {
      guard ym.range(of: #"^\d{4}-\d{2}$"#, options: .regularExpression) != nil else { return false }
      let p = ym.split(separator: "-").compactMap { Int($0) }
      return p.count == 2 && p[0] >= 2000 && (1...12).contains(p[1])
    }
    func monthsBetween(_ last: String, _ cur: String) -> [String] {
      var out: [String] = []
      var ym = last
      for _ in 0..<120 {
        ym = hqnAddMonth(ym, 1)
        if ym > cur { break }
        out.append(ym)
        if ym == cur { break }
      }
      return out
    }
    for i in recs.indices {
      guard hqnBool(recs[i], "active") else { continue }
      let last = hqnStr(recs[i], "lastMonth")
      let months = validYm(last) ? monthsBetween(last, curYm) : [curYm]
      var newLast = last
      for ym in months {
        let p = ym.split(separator: "-").compactMap { Int($0) }
        guard p.count == 2 else { continue }
        var comps = DateComponents(); comps.year = p[0]; comps.month = p[1]; comps.day = 1
        let first = Calendar.current.date(from: comps) ?? today
        let dim = Calendar.current.range(of: .day, in: .month, for: first)?.count ?? 30
        let target = max(1, min(Int(hqnNum(recs[i], "dayOfMonth")), dim))
        if ym == curYm && curDay < target { break }
        s["records"] = records
        records.append([
          "id": nextRecordId(s), "ledgerId": Int(hqnNum(recs[i], "ledgerId")),
          "type": hqnStr(recs[i], "type"), "category": hqnStr(recs[i], "category"),
          "amount": hqnNum(recs[i], "amount"),
          "day": String(format: "%@-%02d", ym, target),
          "note": hqnStr(recs[i], "note") + "（定时）", "createdAt": hqnNowMs(),
        ])
        added += 1
        newLast = ym
      }
      if newLast != last { recs[i]["lastMonth"] = newLast }
    }
    s["records"] = records
    s["recurrences"] = recs
    return (s, added)
  }

  // MARK: 语音金额解析（中文数字 + 多数字择优）
  /// 从识别文本抽金额：认阿拉伯数字与中文数字（五十八/一百二/三千五/十二块五），
  /// 多个数字时优先带 元/块 的，其次 花了/付了/收入/工资 后的，最后取最后一个
  /// （“买3斤花了58”取 58 不取 3）。
  static func voiceAmount(_ text: String) -> Double? {
    struct Cand { var value: Double; var score: Int; var pos: Int }
    var cands: [Cand] = []
    let chars = Array(text)
    func scoreAt(_ end: Int, _ start: Int) -> Int {
      var sc = 0
      let after = String(chars[end..<min(chars.count, end + 2)])
      if after.hasPrefix("元") || after.hasPrefix("块") || after.hasPrefix("¥") { sc += 10 }
      let before = String(chars[max(0, start - 4)..<start])
      for kw in ["花了", "付了", "花", "付", "收入", "工资", "收到", "赚了", "支出", "用了", "给了"]
      where before.contains(kw) { sc += 6 }
      return sc
    }
    // 阿拉伯数字
    var i = 0
    while i < chars.count {
      if chars[i].isNumber || (chars[i] == "." && i + 1 < chars.count && chars[i + 1].isNumber) {
        var j = i; var seenDot = false
        while j < chars.count && (chars[j].isNumber || (chars[j] == "." && !seenDot)) {
          if chars[j] == "." { seenDot = true }
          j += 1
        }
        if let v = Double(String(chars[i..<j])), v > 0 {
          cands.append(Cand(value: v, score: scoreAt(j, i), pos: i))
        }
        i = j
      } else { i += 1 }
    }
    // 中文数字
    let digitMap: [Character: Double] = ["零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
                                         "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
    let unitMap: [Character: Double] = ["十": 10, "百": 100, "千": 1000, "万": 10000, "亿": 100000000]
    func parseChinese(_ seg: [Character]) -> Double? {
      // 形如 一百二十三 / 三千五 / 十二 / 二十 / 五十八点五 / 十二块五
      // 口语省略位：一百二=120、三千五=3500、一万二=12000（末位数字紧跟百/千/万且只一位）
      var total = 0.0, section = 0.0, number = -1.0
      var idx = 0
      var sawAny = false
      var lastUnit = 0.0; var digitsAfterUnit = 0
      while idx < seg.count {
        let c = seg[idx]
        if let d = digitMap[c] { number = d; sawAny = true; digitsAfterUnit += 1 }
        else if let u = unitMap[c] {
          sawAny = true
          if u >= 10000 {
            section += (number < 0 ? 0 : number)
            total += (section == 0 ? 1 : section) * u
            section = 0; number = -1
          } else {
            section += (number < 0 ? 1 : number) * u
            number = -1
          }
          lastUnit = u; digitsAfterUnit = 0
        } else if c == "点" || c == "块" || c == "元" {
          // 小数部分：点五=0.5，块五/元五=0.5（毛），块五毛二 亦可
          var frac = 0.0, place = 0.1
          idx += 1
          while idx < seg.count {
            if let d = digitMap[seg[idx]] { frac += d * place; place /= 10 }
            else if seg[idx] == "毛" || seg[idx] == "角" || seg[idx] == "分" { }
            else { break }
            idx += 1
          }
          let base = total + section + (number < 0 ? 0 : number)
          return sawAny || base > 0 ? base + frac : nil
        } else { break }
        idx += 1
      }
      var tail = number < 0 ? 0 : number
      if number > 0, lastUnit >= 100, digitsAfterUnit == 1 {
        tail = number * (lastUnit / 10)  // 省略位：一百二 -> 20
      }
      let v = total + section + tail
      return sawAny && v > 0 ? v : nil
    }
    i = 0
    while i < chars.count {
      if digitMap[chars[i]] != nil || unitMap[chars[i]] != nil {
        var j = i
        while j < chars.count && (digitMap[chars[j]] != nil || unitMap[chars[j]] != nil
                                  || chars[j] == "点" || chars[j] == "块" || chars[j] == "元"
                                  || chars[j] == "毛" || chars[j] == "角") { j += 1 }
        // 纯单个“一/两”等量词（一个/两斤）不当金额，除非带元/块
        let seg = Array(chars[i..<j])
        let hasUnit = seg.contains { unitMap[$0] != nil || $0 == "块" || $0 == "元" }
        if seg.count > 1 || hasUnit, let v = parseChinese(seg), v > 0 {
          cands.append(Cand(value: v, score: scoreAt(j, i) + (hasUnit ? 4 : 0), pos: i))
        }
        i = j
      } else { i += 1 }
    }
    guard !cands.isEmpty else { return nil }
    cands.sort { ($0.score, $0.pos) < ($1.score, $1.pos) }
    return cands.last?.value
  }
}


// MARK: - 照片落盘（Documents/xzb-photos，state 只存文件名，导出拼 dataUrl）

enum XZBPhotoStore {
  /// 照片文件名清洗防穿越：只认末段安全字符名，../ 等一律拒绝
  static func safeFileName(_ raw: String) -> String? {
    let base = (raw as NSString).lastPathComponent
    guard !base.isEmpty, base != ".", base != "..",
          base.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil,
          !base.hasPrefix(".") else { return nil }
    return base
  }
  static var dir: URL {
    let d = hqnDocURL("xzb-photos")
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
  }
  static func save(data: Data) -> String? {
    let name = "p_\(hqnNowMs())_\(UUID().uuidString.prefix(8)).jpg"
    do { let u = dir.appendingPathComponent(name)
      try data.write(to: u, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      xzbProtect(u); return name }
    catch { return nil }
  }
  static func saveDataUrl(_ du: String) -> String? {
    guard let comma = du.firstIndex(of: ",") else { return nil }
    let b64 = String(du[du.index(after: comma)...])
    guard let data = Data(base64Encoded: b64) else { return nil }
    return save(data: data)
  }
  static func dataUrl(file: String) -> String? {
    guard let safe = safeFileName(file),
          let data = try? Data(contentsOf: dir.appendingPathComponent(safe)) else { return nil }
    return "data:image/jpeg;base64," + data.base64EncodedString()
  }
  static func image(file: String) -> UIImage? {
    guard let safe = safeFileName(file) else { return nil }
    return UIImage(contentsOfFile: dir.appendingPathComponent(safe).path)
  }
  static func remove(file: String) {
    guard let safe = safeFileName(file) else { return }
    try? FileManager.default.removeItem(at: dir.appendingPathComponent(safe))
  }
  static func clearAll() { clearExcept([]) }
  /// 清掉旧照片但保留本次导入刚落盘的新照片
  static func clearExcept(_ keep: Set<String>) {
    let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    for f in files where !keep.contains(f) {
      try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
    }
  }
}

// MARK: - 整库 .db 备份（SQLite，表结构照安卓 Db.java，可发邮箱留存）

enum XZBDbBackup {
  static func write(state: [String: Any], to url: URL) -> Bool {
    try? FileManager.default.removeItem(at: url)
    var db: OpaquePointer?
    guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else { return false }
    defer { sqlite3_close(db) }
    func exec(_ sql: String) -> Bool {
      sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }
    let schema = """
    CREATE TABLE ledgers (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, sort INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE months (year_month TEXT PRIMARY KEY, base REAL NOT NULL DEFAULT 0, ot_hours REAL NOT NULL DEFAULT 0, ot_rate REAL NOT NULL DEFAULT 0, bonus REAL NOT NULL DEFAULT 0, other REAL NOT NULL DEFAULT 0, deduct REAL NOT NULL DEFAULT 0, note TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0, full_days REAL NOT NULL DEFAULT 0, attend_days REAL NOT NULL DEFAULT 0, base_salary REAL NOT NULL DEFAULT 0, ot_days REAL NOT NULL DEFAULT 0, ot_day_hours REAL NOT NULL DEFAULT 0, ot_night_hours REAL NOT NULL DEFAULT 0, ot_pay REAL NOT NULL DEFAULT -1, perf_score REAL NOT NULL DEFAULT 0, perf_unit REAL NOT NULL DEFAULT 2000, tax REAL NOT NULL DEFAULT 0, social REAL NOT NULL DEFAULT 0, source TEXT NOT NULL DEFAULT '');
    CREATE TABLE records (id INTEGER PRIMARY KEY AUTOINCREMENT, ledger_id INTEGER NOT NULL DEFAULT 1, type TEXT NOT NULL, category TEXT NOT NULL, amount REAL NOT NULL DEFAULT 0, day TEXT NOT NULL, note TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE categories (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, type TEXT NOT NULL, sort INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE budgets (ledger_id INTEGER NOT NULL DEFAULT 1, year_month TEXT NOT NULL, amount REAL NOT NULL DEFAULT 0, PRIMARY KEY(ledger_id, year_month));
    CREATE TABLE recurrences (id INTEGER PRIMARY KEY AUTOINCREMENT, ledger_id INTEGER NOT NULL DEFAULT 1, type TEXT NOT NULL, category TEXT NOT NULL, amount REAL NOT NULL DEFAULT 0, day_of_month INTEGER NOT NULL DEFAULT 1, note TEXT NOT NULL DEFAULT '', active INTEGER NOT NULL DEFAULT 1, last_month TEXT NOT NULL DEFAULT '');
    CREATE TABLE debts (id INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT NOT NULL, party TEXT NOT NULL DEFAULT '', amount REAL NOT NULL DEFAULT 0, repaid REAL NOT NULL DEFAULT 0, note TEXT NOT NULL DEFAULT '', start_date TEXT NOT NULL DEFAULT '', due_date TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL DEFAULT 0, closed INTEGER NOT NULL DEFAULT 0, images TEXT NOT NULL DEFAULT '');
    CREATE TABLE debt_repayments (id INTEGER PRIMARY KEY AUTOINCREMENT, debt_id INTEGER NOT NULL, amount REAL NOT NULL DEFAULT 0, date TEXT NOT NULL DEFAULT '', note TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE gifts (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL DEFAULT '', amount REAL NOT NULL DEFAULT 0, type TEXT NOT NULL DEFAULT '', day TEXT NOT NULL DEFAULT '', reason TEXT NOT NULL DEFAULT '', relation TEXT NOT NULL DEFAULT '', ledger_id INTEGER NOT NULL DEFAULT 1, note TEXT NOT NULL DEFAULT '', images TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL DEFAULT 0);
    PRAGMA user_version = 8;
    """
    guard exec("BEGIN TRANSACTION;"), exec(schema) else { return false }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    var allOk = true
    func insert(_ sql: String, _ values: [Any]) {
      var stmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
        allOk = false; return
      }
      defer { sqlite3_finalize(stmt) }
      for (i, v) in values.enumerated() {
        let idx = Int32(i + 1)
        if let n = v as? NSNumber {
          if n.doubleValue == Double(n.int64Value) && abs(n.doubleValue) < 9e15 {
            sqlite3_bind_int64(stmt, idx, n.int64Value)
          } else { sqlite3_bind_double(stmt, idx, n.doubleValue) }
        } else if let s = v as? String {
          sqlite3_bind_text(stmt, idx, s, -1, transient)
        } else if let d = v as? Double {
          sqlite3_bind_double(stmt, idx, d)
        } else if let n = v as? Int {
          sqlite3_bind_int64(stmt, idx, Int64(n))
        } else {
          sqlite3_bind_text(stmt, idx, "\(v)", -1, transient)
        }
      }
      if sqlite3_step(stmt) != SQLITE_DONE { allOk = false }
    }
    let s = XZBLogic.normalizeIDs(state)
    for l in hqnArr(s, "ledgers") {
      insert("INSERT INTO ledgers(id,name,sort) VALUES(?,?,?)",
             [Int(hqnNum(l, "id")), hqnStr(l, "name"), Int(hqnNum(l, "sort"))])
    }
    for m in hqnArr(s, "months") {
      insert("INSERT INTO months(year_month,base,ot_hours,ot_rate,bonus,other,deduct,note,updated_at,full_days,attend_days,base_salary,ot_days,ot_day_hours,ot_night_hours,ot_pay,perf_score,perf_unit,tax,social,source) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
             [hqnStr(m, "yearMonth"), hqnNum(m, "base"), hqnNum(m, "otHours"), hqnNum(m, "otRate"),
              hqnNum(m, "bonus"), hqnNum(m, "other"), hqnNum(m, "deduct"), hqnStr(m, "note"),
              Int64(hqnNum(m, "updatedAt")), hqnNum(m, "fullDays"), hqnNum(m, "attendDays"),
              hqnNum(m, "baseSalary"), hqnNum(m, "otDays"), hqnNum(m, "otDayHours"),
              hqnNum(m, "otNightHours"), hqnHas(m, "otPay") ? hqnNum(m, "otPay") : -1,
              hqnNum(m, "perfScore"), hqnNum(m, "perfUnit") > 0 ? hqnNum(m, "perfUnit") : 2000,
              hqnNum(m, "tax"), hqnNum(m, "social"), hqnStr(m, "source")])
    }
    for r in hqnArr(s, "records") {
      insert("INSERT INTO records(id,ledger_id,type,category,amount,day,note,created_at) VALUES(?,?,?,?,?,?,?,?)",
             [Int(hqnNum(r, "id")), Int(hqnNum(r, "ledgerId")), hqnStr(r, "type"),
              hqnStr(r, "category"), hqnNum(r, "amount"), hqnStr(r, "day"), hqnStr(r, "note"),
              Int64(hqnNum(r, "createdAt"))])
    }
    for c in hqnArr(s, "categories") {
      insert("INSERT INTO categories(id,name,type,sort) VALUES(?,?,?,?)",
             [Int(hqnNum(c, "id")), hqnStr(c, "name"), hqnStr(c, "type"), Int(hqnNum(c, "sort"))])
    }
    for b in hqnArr(s, "budgets") {
      insert("INSERT INTO budgets(ledger_id,year_month,amount) VALUES(?,?,?)",
             [Int(hqnNum(b, "ledgerId")), hqnStr(b, "yearMonth"), hqnNum(b, "amount")])
    }
    for r in hqnArr(s, "recurrences") {
      insert("INSERT INTO recurrences(id,ledger_id,type,category,amount,day_of_month,note,active,last_month) VALUES(?,?,?,?,?,?,?,?,?)",
             [Int(hqnNum(r, "id")), Int(hqnNum(r, "ledgerId")), hqnStr(r, "type"),
              hqnStr(r, "category"), hqnNum(r, "amount"), Int(hqnNum(r, "dayOfMonth")),
              hqnStr(r, "note"), hqnBool(r, "active") ? 1 : 0, hqnStr(r, "lastMonth")])
    }
    func imageNames(_ section: String, _ refKey: String, _ refId: Int) -> String {
      hqnArr(s, section).filter { Int(hqnNum($0, refKey)) == refId }
        .map { hqnStr($0, "file") }.filter { !$0.isEmpty }.joined(separator: ",")
    }
    for d in hqnArr(s, "debts") {
      insert("INSERT INTO debts(id,type,party,amount,repaid,note,start_date,due_date,created_at,closed,images) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
             [Int(hqnNum(d, "id")), hqnStr(d, "type"), hqnStr(d, "party"), hqnNum(d, "amount"),
              hqnNum(d, "repaid"), hqnStr(d, "note"), hqnStr(d, "startDate"), hqnStr(d, "dueDate"),
              Int64(hqnNum(d, "createdAt")), hqnBool(d, "closed") ? 1 : 0,
              imageNames("photos", "debtId", Int(hqnNum(d, "id")))])
    }
    for r in hqnArr(s, "repayments") {
      insert("INSERT INTO debt_repayments(id,debt_id,amount,date,note,created_at) VALUES(?,?,?,?,?,?)",
             [Int(hqnNum(r, "id")), Int(hqnNum(r, "debtId")), hqnNum(r, "amount"),
              hqnStr(r, "date"), hqnStr(r, "note"), Int64(hqnNum(r, "createdAt"))])
    }
    for g in hqnArr(s, "gifts") {
      insert("INSERT INTO gifts(id,name,amount,type,day,reason,relation,ledger_id,note,images,created_at) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
             [Int(hqnNum(g, "id")), hqnStr(g, "name"), hqnNum(g, "amount"), hqnStr(g, "type"),
              hqnStr(g, "day"), hqnStr(g, "reason"), hqnStr(g, "relation"),
              Int(hqnNum(g, "ledgerId")), hqnStr(g, "note"),
              imageNames("giftPhotos", "giftId", Int(hqnNum(g, "id"))),
              Int64(hqnNum(g, "createdAt"))])
    }
    let ok = allOk && exec("COMMIT;")
    if !ok { _ = exec("ROLLBACK;") }
    return ok
  }

  /// 从 .db 整库备份恢复（表结构同 write；照片文件不在 .db 内，只恢复文字数据）
  static func read(url: URL) -> [String: Any]? {
    var db: OpaquePointer?
    guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
          let db else { return nil }
    defer { sqlite3_close(db) }
    func query(_ sql: String) -> [[String: Any]]? {
      var stmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
      defer { sqlite3_finalize(stmt) }
      var rows: [[String: Any]] = []
      while sqlite3_step(stmt) == SQLITE_ROW {
        var row: [String: Any] = [:]
        for c in 0..<sqlite3_column_count(stmt) {
          guard let namePtr = sqlite3_column_name(stmt, c) else { continue }
          let name = String(cString: namePtr)
          switch sqlite3_column_type(stmt, c) {
          case SQLITE_INTEGER: row[name] = sqlite3_column_int64(stmt, c)
          case SQLITE_FLOAT: row[name] = sqlite3_column_double(stmt, c)
          case SQLITE_NULL: row[name] = NSNull()
          default:
            if let t = sqlite3_column_text(stmt, c) { row[name] = String(cString: t) }
            else { row[name] = "" }
          }
        }
        rows.append(row)
      }
      return rows
    }
    // 缺任何核心表都拒绝，不拿空段覆盖现机数据
    guard let ledgers = query("SELECT id,name,sort FROM ledgers"),
          let records = query("SELECT id,ledger_id,type,category,amount,day,note,created_at FROM records"),
          query("SELECT id,name,type,sort FROM categories") != nil,
          query("SELECT year_month FROM months") != nil,
          query("SELECT ledger_id,year_month,amount FROM budgets") != nil,
          query("SELECT id FROM recurrences") != nil,
          query("SELECT id FROM debts") != nil,
          query("SELECT id FROM debt_repayments") != nil,
          query("SELECT id FROM gifts") != nil
    else { return nil }
    func mapRows(_ rows: [[String: Any]]?, _ pairs: [(String, String)]) -> [[String: Any]] {
      (rows ?? []).map { r in
        var o: [String: Any] = [:]
        for (from, to) in pairs { o[to] = r[from] ?? NSNull() }
        return o
      }
    }
    var s: [String: Any] = [:]
    s["ledgers"] = ledgers
    s["records"] = mapRows(records, [("id", "id"), ("ledger_id", "ledgerId"), ("type", "type"),
                                     ("category", "category"), ("amount", "amount"),
                                     ("day", "day"), ("note", "note"), ("created_at", "createdAt")])
    s["categories"] = mapRows(query("SELECT id,name,type,sort FROM categories"),
                              [("id", "id"), ("name", "name"), ("type", "type"), ("sort", "sort")])
    s["months"] = mapRows(
      query("SELECT year_month,base,ot_hours,ot_rate,bonus,other,deduct,note,updated_at,full_days,attend_days,base_salary,ot_days,ot_day_hours,ot_night_hours,ot_pay,perf_score,perf_unit,tax,social,source FROM months"),
      [("year_month", "yearMonth"), ("base", "base"), ("ot_hours", "otHours"), ("ot_rate", "otRate"),
       ("bonus", "bonus"), ("other", "other"), ("deduct", "deduct"), ("note", "note"),
       ("updated_at", "updatedAt"), ("full_days", "fullDays"), ("attend_days", "attendDays"),
       ("base_salary", "baseSalary"), ("ot_days", "otDays"), ("ot_day_hours", "otDayHours"),
       ("ot_night_hours", "otNightHours"), ("ot_pay", "otPay"), ("perf_score", "perfScore"),
       ("perf_unit", "perfUnit"), ("tax", "tax"), ("social", "social"), ("source", "source")])
    s["budgets"] = mapRows(query("SELECT ledger_id,year_month,amount FROM budgets"),
                           [("ledger_id", "ledgerId"), ("year_month", "yearMonth"), ("amount", "amount")])
    s["recurrences"] = mapRows(
      query("SELECT id,ledger_id,type,category,amount,day_of_month,note,active,last_month FROM recurrences"),
      [("id", "id"), ("ledger_id", "ledgerId"), ("type", "type"), ("category", "category"),
       ("amount", "amount"), ("day_of_month", "dayOfMonth"), ("note", "note"),
       ("active", "active"), ("last_month", "lastMonth")])
    s["debts"] = mapRows(
      query("SELECT id,type,party,amount,repaid,note,start_date,due_date,created_at,closed,images FROM debts"),
      [("id", "id"), ("type", "type"), ("party", "party"), ("amount", "amount"),
       ("repaid", "repaid"), ("note", "note"), ("start_date", "startDate"), ("due_date", "dueDate"),
       ("created_at", "createdAt"), ("closed", "closed"), ("images", "images")])
    s["repayments"] = mapRows(
      query("SELECT id,debt_id,amount,date,note,created_at FROM debt_repayments"),
      [("id", "id"), ("debt_id", "debtId"), ("amount", "amount"), ("date", "date"),
       ("note", "note"), ("created_at", "createdAt")])
    s["gifts"] = mapRows(
      query("SELECT id,name,amount,type,day,reason,relation,ledger_id,note,images,created_at FROM gifts"),
      [("id", "id"), ("name", "name"), ("amount", "amount"), ("type", "type"), ("day", "day"),
       ("reason", "reason"), ("relation", "relation"), ("ledger_id", "ledgerId"),
       ("note", "note"), ("images", "images"), ("created_at", "createdAt")])
    return s
  }
}


// MARK: - 相机拍照（借条/人情凭证）

struct XZBCameraPicker: UIViewControllerRepresentable {
  var onImage: (UIImage) -> Void
  @Environment(\.dismiss) private var dismiss
  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
    picker.delegate = context.coordinator
    return picker
  }
  func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {
    context.coordinator.parent = self  // 回调闭包随最新视图刷新，不串旧 onImage
  }
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    var parent: XZBCameraPicker
    init(_ parent: XZBCameraPicker) { self.parent = parent }
    func imagePickerController(_ picker: UIImagePickerController,
                               didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
      if let img = info[.originalImage] as? UIImage { parent.onImage(img) }
      parent.dismiss()
    }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
  }
}

// MARK: - 语音记账（Speech 识别后抽金额/收支/分类，照安卓口径）

final class XZBVoiceRecognizer: ObservableObject {
  @Published var text = ""
  @Published var listening = false
  @Published var note = ""  // 端侧/云端明示、超时/权限说明
  private var timeoutItem: DispatchWorkItem?
  private var doneCallback: ((String) -> Void)?
  private var finished = true
  private let engine = AVAudioEngine()
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))

  func start(onDone: @escaping (String) -> Void) {
    SFSpeechRecognizer.requestAuthorization { [weak self] status in
      guard status == .authorized else {
        DispatchQueue.main.async {
          self?.note = "语音识别权限未开，请到系统设置开启或手动输入"
          onDone("")
        }
        return
      }
      AVAudioSession.sharedInstance().requestRecordPermission { granted in
        DispatchQueue.main.async {
          guard granted, let self else {
            self?.note = "麦克风权限未开，请到系统设置开启或手动输入"
            onDone(""); return
          }
          self.begin(onDone: onDone)
        }
      }
    }
  }
  private func finishOnce(_ t: String) {
    guard !finished else { return }
    finished = true
    timeoutItem?.cancel(); timeoutItem = nil
    let cb = doneCallback; doneCallback = nil
    cb?(t)
  }
  private func begin(onDone: @escaping (String) -> Void) {
    guard let recognizer, recognizer.isAvailable else {
      note = "语音识别暂不可用，请手动输入"
      onDone(""); return
    }
    stop()
    doneCallback = onDone; finished = false
    note = recognizer.supportsOnDeviceRecognition
      ? "本机端侧识别，语音不上传"
      : "本机不支持端侧识别，将用苹果在线识别（语音会发到苹果服务器）"
    let item = DispatchWorkItem { [weak self] in
      guard let self, self.listening else { return }
      self.note = "语音识别超时（15 秒），已停止，请重试或手动输入"
      let t = self.text
      self.stop()
      self.finishOnce(t)
    }
    timeoutItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: item)
    let session = AVAudioSession.sharedInstance()
    try? session.setCategory(.record, mode: .measurement, options: .duckOthers)
    try? session.setActive(true, options: .notifyOthersOnDeactivation)
    let req = SFSpeechAudioBufferRecognitionRequest()
    req.shouldReportPartialResults = true
    if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
    request = req
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
      req.append(buffer)
    }
    engine.prepare()
    do { try engine.start() } catch {
      note = "录音启动失败，请手动输入"
      finishOnce(""); return
    }
    listening = true
    task = recognizer.recognitionTask(with: req) { [weak self] result, error in
      if let result {
        DispatchQueue.main.async { self?.text = result.bestTranscription.formattedString }
        if result.isFinal {
          let finalText = result.bestTranscription.formattedString
          DispatchQueue.main.async { self?.stop(); self?.finishOnce(finalText) }
        }
      }
      if error != nil {
        DispatchQueue.main.async {
          let t = self?.text ?? ""
          self?.stop(); self?.finishOnce(t)
        }
      }
    }
  }
  func stop() {
    timeoutItem?.cancel(); timeoutItem = nil
    if engine.isRunning {
      engine.stop()
      engine.inputNode.removeTap(onBus: 0)
    }
    request?.endAudio()
    task?.cancel()
    request = nil; task = nil
    listening = false
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
}

/// 隐私遮罩：inactive/后台快照时盖住（含 sheet 内容），回前台撤下
struct XZBPrivacyCover: ViewModifier {
  @Environment(\.scenePhase) private var scenePhase
  func body(content: Content) -> some View {
    content.overlay {
      if scenePhase != .active {
        ZStack {
          XZBStyle.bg.ignoresSafeArea()
          Image(systemName: "lock.shield.fill")
            .font(.system(size: 44)).foregroundColor(XZBStyle.blue)
        }
      }
    }
  }
}
extension View {
  func xzbPrivacyCover() -> some View { modifier(XZBPrivacyCover()) }
}

/// 页面性能缓存（主线程访问，stateVersion 失效）
enum XZBViewCache {
  static var ledgerVersion = -1
  static var ledgerNames: [Int: String] = [:]
  static var monthRecords: [String: [[String: Any]]] = [:]
}

// MARK: - 小账本页面

struct HQXiaoZhangBenPage: View {
  let fileName = "xzb-native.json"

  @State var state: [String: Any] = [:]
  @State var loaded = false
  @State var tab = 0 // 底栏：0明细 1图表（中央+记一笔）2工资 3我的
  @State var mySub = "" // 我的子页：ledgers/recurrence/reminder/budget/debts/gifts/combined/categories/wageSettings/privacy/backup/wageStats/about/calendar
  @AppStorage("xzb-hide-amount") var hideAmount = true
  @AppStorage("xzb-current-ledger") var currentLedgerId = 0 // 多账本「当前使用」
  @Environment(\.scenePhase) private var scenePhase
  // 隐私密码：PIN 哈希存钥匙串（HQKeychain），Face ID 开关存本机
  @State var unlocked = false
  @State var pinInput = ""
  @State var pinPurpose = "" // unlock/showAmount/setPin/disablePin
  @State var showPinSheet = false
  @State var newPin = ""; @State var newPin2 = ""
  @AppStorage("xzb-faceid-on") var faceIdOn = true
  @State var sheetError = "" // 表单错误（sheet 内显示）
  @State var combinedKw = ""
  @State var updateMsg = ""
  @State var checkingUpdate = false
  // 通用删除/结清确认
  @State var showDeleteConfirm = false
  @State var deleteKind = ""; @State var deleteId = 0
  @State var deleteLabel = ""; @State var deleteExtra = ""
  @State private var shareURL: URL? = nil
  @State var pendingPhotoFiles: [String] = [] // 新增债务/人情当场加的照片（保存时挂上）
  @State var showCameraInSheet = false
  @State var pendingAuthAction: (() -> Void)? = nil
  @State var deleteExtraKind = ""
  @State var deleteFile = ""
  @State var showCatQuickAdd = false
  @State var month = hqnThisMonth()
  @State var ledgerFilter = 0 // 0=全部账本
  @State var msg = ""
  @State var stateVersion = 0  // 性能缓存失效键
  @State var viewingPhotoInSheet = ""
  @State var photoDeleteInSheet = false
  @State var budgetError = ""
  @State var wageSnapshot = ""
  @State var wageLoadedMonth = ""
  @State var pendingWageMonth = ""
  @State var showWageSwitchConfirm = false
  @State var searchKw = ""

  @State var exportURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("xiaozhangben_backup.json")
  @State var csvURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("xiaozhangben_records.csv")
  @State var dbURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("xiaozhangben_backup.db")
  @State var importerKind = "" // json / csv / db
  @State var showImporter = false
  @State var pendingImport: Data? = nil
  @State var pendingImportKind = "" // json / db / autobackup
  @State var pendingImportInfo = ""
  @State var showImportConfirm = false
  @State var pendingCSV: Data? = nil
  @State var pendingCSVInfo = ""
  @State var showCSVConfirm = false
  // 加密信封导出 / 明文导出确认 / 加密备份导入密码
  @State var showExportPasswordSheet = false
  @State var exportPassword = ""; @State var exportPassword2 = ""
  @State var pendingPlainExport = ""  // csv/excel/db/json-plain
  @State var showPlainExportConfirm = false
  @State var pendingEnvelope: Data? = nil
  @State var importPassword = ""
  @State var showImportPasswordSheet = false

  // 记一笔 / 编辑账单
  @State var showRecordSheet = false
  @State var editingRecordId = 0
  @State var xrType = "out"; @State var xrCategory = "餐饮"
  @State var xrAmount = ""; @State var xrDate = Date()
  @State var xrNote = ""; @State var xrLedgerId = 0
  @State var showCalculator = false
  @StateObject var voice = XZBVoiceRecognizer()

  // 日历
  @State var calMonth = hqnThisMonth()
  @State var calSelectedDay = hqnToday()

  // 图表
  @State var chartPeriod = "month" // week/month/year
  @State var chartType = "out"
  @State var chartWeekOffset = 0 // 周视图前后翻周

  // 预算
  @State var budgetTexts: [String: String] = [:] // 键=月份-账本id，防残留存错月

  // 工资
  @State var wageMonth = hqnThisMonth()
  @State var wFullDays = ""; @State var wAttendDays = ""
  @State var wBaseSalary = ""; @State var wBase = ""
  @State var wOtDays = ""; @State var wOtDay = ""; @State var wOtNight = ""
  @State var wOtPay = ""; @State var wPerfScore = ""; @State var wPerfUnit = "2000"
  @State var wBonus = ""; @State var wOther = ""; @State var wDeduct = ""
  @State var wTax = ""; @State var wSocial = ""; @State var wNote = ""
  @State var wSource = "试算"
  @State var wOtHours = ""; @State var wOtRate = ""
  @State var wBaseManual = false; @State var wOtManual = false
  @State var wPerfManual = false
  @State var wAutoFilling = false
  @State var wageYear = Calendar.current.component(.year, from: Date())
  @AppStorage("xzb-wage-base-salary") var prefBaseSalary = 0.0
  @AppStorage("xzb-wage-ot-rate") var prefOtRate = 0.0
  @State var prefBaseText = ""; @State var prefRateText = ""
  @State var showDeleteWageConfirm = false
  @State var showWageForm = false // 工资页：先看本月卡，点记录才展开表单（照安卓）

  // 债务
  @State var debtFilter = "all"
  @State var showDebtSheet = false
  @State var editingDebtId = 0
  @State var dType = "receivable"; @State var dParty = ""; @State var dAmount = ""
  @State var dRepaid = ""; @State var dNote = ""
  @State var dStart = Date(); @State var dDueText = ""
  @State var repayDebtId = 0; @State var repayAmount = ""; @State var repayNote = ""
  @State var showRepaySheet = false
  @State var detailDebtId = 0

  // 人情
  @State var giftFilter = "all"; @State var giftKw = ""
  @State var giftSubTab = 0 // 0首页 1统计 2联系人 3设置
  @State var showGiftSheet = false
  @State var editingGiftId = 0
  @State var gName = ""; @State var gAmount = ""; @State var gType = "gift_out"
  @State var gDate = Date(); @State var gReason = ""; @State var gRelation = ""
  @State var gLedgerId = 0; @State var gNote = ""
  @State private var newGiftOption = ""
  @State var giftOptionTexts: [String: String] = [:] // 三个设置编辑器各自输入，不共用

  // 照片（债务/人情共用）
  @State var photoTargetKind = "" // debt / gift
  @State var photoTargetId = 0
  @State var photoPick: PhotosPickerItem? = nil
  @State var showCamera = false
  @State var viewingPhotoFile = ""

  // 更多：分类/账本/定时/提醒
  @State var newCategoryName = ""; @State var newCategoryType = "out"
  @State var newLedgerName = ""
  @State var renameLedgerId = 0; @State var renameLedgerText = ""
  @State var showRecurrenceSheet = false
  @State var editingRecurrenceId = 0
  @State var rcType = "out"; @State var rcCategory = "餐饮"
  @State var rcAmount = ""; @State var rcDay = "1"; @State var rcNote = ""
  @State var rcLedgerId = 0; @State var rcActive = true
  @AppStorage("xzb-reminder-on") var reminderOn = false
  @AppStorage("xzb-reminder-hour") var reminderHour = 21
  @AppStorage("xzb-reminder-min") var reminderMin = 0

  // MARK: 数据访问
  var ledgers: [[String: Any]] {
    hqnArr(state, "ledgers").sorted { hqnNum($0, "sort") < hqnNum($1, "sort") }
  }
  var records: [[String: Any]] { hqnArr(state, "records") }
  var categories: [[String: Any]] {
    hqnArr(state, "categories").sorted { hqnNum($0, "sort") < hqnNum($1, "sort") }
  }
  var months: [[String: Any]] { hqnArr(state, "months") }
  var budgets: [[String: Any]] { hqnArr(state, "budgets") }
  var recurrences: [[String: Any]] { hqnArr(state, "recurrences") }
  var debts: [[String: Any]] { hqnArr(state, "debts") }
  var repayments: [[String: Any]] { hqnArr(state, "repayments") }
  var gifts: [[String: Any]] { hqnArr(state, "gifts") }
  var prefs: [String: Any] { state["prefs"] as? [String: Any] ?? [:] }
  func prefList(_ k: String) -> [String] { hqnStrArr(prefs, k) }

  func money(_ v: Double) -> String { hideAmount ? "•••" : "¥" + hqnMoney(v) }
  func ledgerName(_ id: Int) -> String {
    // 账本名查表缓存（stateVersion 失效），不再逐行线性找
    if XZBViewCache.ledgerVersion != stateVersion {
      XZBViewCache.ledgerVersion = stateVersion
      XZBViewCache.ledgerNames = Dictionary(
        ledgers.map { (Int(hqnNum($0, "id")), hqnStr($0, "name")) },
        uniquingKeysWith: { a, _ in a })
    }
    return XZBViewCache.ledgerNames[id] ?? "默认账本"
  }
  func filteredRecords(_ arr: [[String: Any]]) -> [[String: Any]] {
    ledgerFilter == 0 ? arr : arr.filter { Int(hqnNum($0, "ledgerId")) == ledgerFilter }
  }
  func monthRecords(_ ym: String) -> [[String: Any]] {
    // 月记录缓存：同版本+同月+同账本筛选只全表扫一次
    let key = "\(stateVersion)|\(ym)|\(ledgerFilter)"
    if let hit = XZBViewCache.monthRecords[key] { return hit }
    let arr = filteredRecords(records.filter { hqnStr($0, "day").hasPrefix(ym) })
    if XZBViewCache.monthRecords.count > 24 { XZBViewCache.monthRecords = [:] }
    XZBViewCache.monthRecords[key] = arr
    return arr
  }
  func sum(_ arr: [[String: Any]], _ type: String) -> Double {
    arr.filter { hqnStr($0, "type") == type }.reduce(0) { $0 + hqnNum($1, "amount") }
  }
  func nextId(_ section: String, in s: [String: Any]) -> Int {
    (hqnArr(s, section).map { Int(hqnNum($0, "id")) }.max() ?? 0) + 1
  }
  func photosOf(kind: String, refId: Int) -> [[String: Any]] {
    let section = kind == "debt" ? "photos" : "giftPhotos"
    let key = kind == "debt" ? "debtId" : "giftId"
    return hqnArr(state, section).filter { Int(hqnNum($0, key)) == refId }
  }

  var body: some View {
    ZStack {
      XZBStyle.bg.ignoresSafeArea()
      VStack(spacing: 0) {
        blueTopBar
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 14) {
            if !msg.isEmpty {
              Text(msg).font(.system(size: 13 * HQ_FS(), weight: .semibold))
                .foregroundColor(XZBStyle.blueDark)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(XZBStyle.blue.opacity(0.10)).cornerRadius(10)
            }
            switch tab {
            case 1: chartPage
            case 2: wagePage
            case 3: myPage
            default: detailPage
            }
          }
          .padding(14)
          .padding(.bottom, 76) // 给底栏留位
        }
      }
      VStack {
        Spacer()
        bottomBar
      }
      if pinSet && !unlocked { lockScreen }
    }
    .xzbPrivacyCover()
    .onAppear { loadOnce() }
    .onChange(of: scenePhase) { phase in
      if phase == .background {
        // 切后台即上锁 + 金额隐藏（隐私密码联动）
        if pinSet { lockNow() } else { hideAmount = true; voice.stop() }
      } else if phase == .active {
        checkRecurrencesNow() // 回前台也查定时记账，不只进模块时
      }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
        .sheet(isPresented: $showRecordSheet) { recordSheet.xzbPrivacyCover() }
      }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
        .sheet(isPresented: $showDebtSheet) { debtSheet.xzbPrivacyCover() }
      }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
        .sheet(isPresented: $showGiftSheet) { giftSheet.xzbPrivacyCover() }
      }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
        .sheet(isPresented: $showRepaySheet) { repaySheet.xzbPrivacyCover() }
      }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
        .sheet(isPresented: $showRecurrenceSheet) { recurrenceSheet.xzbPrivacyCover() }
      }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
        .sheet(isPresented: $showPinSheet) { pinSheet.xzbPrivacyCover() }
      }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
        .sheet(isPresented: $showExportPasswordSheet) {
          exportPasswordSheet.xzbPrivacyCover()
        }
      }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
        .sheet(isPresented: $showImportPasswordSheet) {
          importPasswordSheet.xzbPrivacyCover()
        }
      }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
        .alert("明文导出确认", isPresented: $showPlainExportConfirm) {
          Button("取消", role: .cancel) { pendingPlainExport = "" }
          Button("确认明文导出", role: .destructive) { doPlainExport() }
        } message: {
          Text("这份文件是明文（未加密），任何拿到文件的人都能直接读到账本金额与备注。只发给可信的人/邮箱。整库备份建议用默认的加密备份。确定继续？")
        }
      }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
        .sheet(isPresented: $showCamera) {
          XZBCameraPicker { img in addPhoto(image: img) }.xzbPrivacyCover()
        }
      }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
        .sheet(isPresented: Binding(get: { !viewingPhotoFile.isEmpty },
                                     set: { if !$0 { viewingPhotoFile = "" } })) {
          VStack(spacing: 12) {
            if let img = XZBPhotoStore.image(file: viewingPhotoFile) {
              Image(uiImage: img).resizable().scaledToFit()
            } else {
              Text("照片文件不存在（备份缺照片时会出现，可重新添加）")
                .foregroundColor(XZBStyle.text)
            }
            XZBBtn(title: "关闭", filled: false) { viewingPhotoFile = "" }
          }.padding(18).background(XZBStyle.bg).xzbPrivacyCover()
        }
      }
    }
    .onChange(of: photoPick) { item in
      guard let item else { return }
      Task {
        if let data = try? await item.loadTransferable(type: Data.self),
           let img = UIImage(data: data) {
          await MainActor.run { addPhoto(image: img) }
        }
        await MainActor.run { photoPick = nil }
      }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: importerKind == "csv"
                        ? [.commaSeparatedText, .plainText]
                        : (importerKind == "db" ? [.data] : [.json]),
                      allowsMultipleSelection: false) { result in
          switch result {
          case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            let data = try? Data(contentsOf: url)
            if scoped { url.stopAccessingSecurityScopedResource() }
            guard let data, !data.isEmpty else { msg = "导入失败：读不到所选文件"; return }
        let limitMB = importerKind == "csv" ? 20 : (importerKind == "db" ? 50 : 100)
        guard data.count <= limitMB * 1024 * 1024 else {
          msg = "导入失败：文件超过 \(limitMB)MB 上限，未覆盖现有数据"
          return
        }
            // 等 fileImporter 退完再弹确认 alert，同 tick 双呈现必丢一个
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
              if importerKind == "csv" {
                prepareCSVImport(data) // 先预检计数，确认后才追加
              } else if importerKind == "json" && DMEnvelope.isEnvelope(data) {
                // 加密信封：先输密码解密，再走原整库覆盖确认
                pendingEnvelope = data
                importPassword = ""; sheetError = ""
                showImportPasswordSheet = true
              } else {
                pendingImport = data
                pendingImportKind = importerKind
                pendingImportInfo = importPreview(data, kind: importerKind)
                showImportConfirm = true
              }
            }
          case .failure(let e):
            msg = "导入取消/失败：\(e.localizedDescription)"
          }
        }
      }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
        .alert("导入备份将整库覆盖", isPresented: $showImportConfirm) {
          Button("取消", role: .cancel) { pendingImport = nil; pendingImportInfo = "" }
          Button("确认整库覆盖", role: .destructive) { doImport() }
        } message: {
          Text(pendingImportInfo + "\n覆盖前会自动备份当前库到本机（可在备份页一键恢复）。确定继续？")
        }
      }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
        .alert("从 CSV 恢复（追加）", isPresented: $showCSVConfirm) {
          Button("取消", role: .cancel) { pendingCSV = nil }
          Button("确认追加") { doCSVImport() }
        } message: {
          Text(pendingCSVInfo + "\n按账本列归入各自账本，重复账单自动跳过不会翻倍。")
        }
      }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
        .alert(deleteLabel.isEmpty ? "确认删除？" : deleteLabel, isPresented: $showDeleteConfirm) {
          Button("取消", role: .cancel) {}
          Button(deleteKind == "closeDebt" ? "确认结清" : "删除", role: .destructive) {
            performDelete()
          }
        } message: {
          Text(deleteExtra.isEmpty ? "删除后不可恢复（有备份可从备份恢复）。" : deleteExtra)
        }
      }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
        .alert("删除这个月工资？", isPresented: $showDeleteWageConfirm) {
          Button("取消", role: .cancel) {}
          Button("删除", role: .destructive) { deleteWage() }
        } message: {
          Text("删除 \(wageMonth) 的工资记录后不可恢复。")
        }
      }
    }
    .onChange(of: showDebtSheet) { open in
      if !open && !pendingPhotoFiles.isEmpty { cancelPendingPhotos() }
    }
    .onChange(of: showGiftSheet) { open in
      if !open && !pendingPhotoFiles.isEmpty { cancelPendingPhotos() }
    }
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
          .alert("工资有未保存修改", isPresented: $showWageSwitchConfirm) {
            Button("放弃修改并切换", role: .destructive) {
              wageMonth = pendingWageMonth; pendingWageMonth = ""
              loadWage(force: true); showWageForm = true
            }
            Button("取消", role: .cancel) { pendingWageMonth = "" }
          } message: {
            Text("当前工资表单改了还没保存，切到 \(pendingWageMonth) 会丢掉这些修改。先取消回去点保存，或放弃修改切换。")
          }
      }
    }
  }
}
