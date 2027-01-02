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
  func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    let parent: XZBCameraPicker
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
  private let fileName = "xzb-native.json"

  @State private var state: [String: Any] = [:]
  @State private var loaded = false
  @State private var tab = 0 // 底栏：0明细 1图表（中央+记一笔）2工资 3我的
  @State private var mySub = "" // 我的子页：ledgers/recurrence/reminder/budget/debts/gifts/combined/categories/wageSettings/privacy/backup/wageStats/about/calendar
  @AppStorage("xzb-hide-amount") private var hideAmount = true
  @AppStorage("xzb-current-ledger") private var currentLedgerId = 0 // 多账本「当前使用」
  @Environment(\.scenePhase) private var scenePhase
  // 隐私密码：PIN 哈希存钥匙串（HQKeychain），Face ID 开关存本机
  @State private var unlocked = false
  @State private var pinInput = ""
  @State private var pinPurpose = "" // unlock/showAmount/setPin/disablePin
  @State private var showPinSheet = false
  @State private var newPin = ""; @State private var newPin2 = ""
  @AppStorage("xzb-faceid-on") private var faceIdOn = true
  @State private var sheetError = "" // 表单错误（sheet 内显示）
  @State private var combinedKw = ""
  @State private var updateMsg = ""
  @State private var checkingUpdate = false
  // 通用删除/结清确认
  @State private var showDeleteConfirm = false
  @State private var deleteKind = ""; @State private var deleteId = 0
  @State private var deleteLabel = ""; @State private var deleteExtra = ""
  @State private var shareURL: URL? = nil
  @State private var pendingPhotoFiles: [String] = [] // 新增债务/人情当场加的照片（保存时挂上）
  @State private var showCameraInSheet = false
  @State private var pendingAuthAction: (() -> Void)? = nil
  @State private var deleteExtraKind = ""
  @State private var deleteFile = ""
  @State private var showCatQuickAdd = false
  @State private var month = hqnThisMonth()
  @State private var ledgerFilter = 0 // 0=全部账本
  @State private var msg = ""
  @State private var stateVersion = 0  // 性能缓存失效键
  @State private var viewingPhotoInSheet = ""
  @State private var photoDeleteInSheet = false
  @State private var budgetError = ""
  @State private var wageSnapshot = ""
  @State private var wageLoadedMonth = ""
  @State private var pendingWageMonth = ""
  @State private var showWageSwitchConfirm = false
  @State private var searchKw = ""

  @State private var exportURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("xiaozhangben_backup.json")
  @State private var csvURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("xiaozhangben_records.csv")
  @State private var dbURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("xiaozhangben_backup.db")
  @State private var importerKind = "" // json / csv / db
  @State private var showImporter = false
  @State private var pendingImport: Data? = nil
  @State private var pendingImportKind = "" // json / db / autobackup
  @State private var pendingImportInfo = ""
  @State private var showImportConfirm = false
  @State private var pendingCSV: Data? = nil
  @State private var pendingCSVInfo = ""
  @State private var showCSVConfirm = false
  // 加密信封导出 / 明文导出确认 / 加密备份导入密码
  @State private var showExportPasswordSheet = false
  @State private var exportPassword = ""; @State private var exportPassword2 = ""
  @State private var pendingPlainExport = ""  // csv/excel/db/json-plain
  @State private var showPlainExportConfirm = false
  @State private var pendingEnvelope: Data? = nil
  @State private var importPassword = ""
  @State private var showImportPasswordSheet = false

  // 记一笔 / 编辑账单
  @State private var showRecordSheet = false
  @State private var editingRecordId = 0
  @State private var xrType = "out"; @State private var xrCategory = "餐饮"
  @State private var xrAmount = ""; @State private var xrDate = Date()
  @State private var xrNote = ""; @State private var xrLedgerId = 0
  @State private var showCalculator = false
  @StateObject private var voice = XZBVoiceRecognizer()

  // 日历
  @State private var calMonth = hqnThisMonth()
  @State private var calSelectedDay = hqnToday()

  // 图表
  @State private var chartPeriod = "month" // week/month/year
  @State private var chartType = "out"
  @State private var chartWeekOffset = 0 // 周视图前后翻周

  // 预算
  @State private var budgetTexts: [String: String] = [:] // 键=月份-账本id，防残留存错月

  // 工资
  @State private var wageMonth = hqnThisMonth()
  @State private var wFullDays = ""; @State private var wAttendDays = ""
  @State private var wBaseSalary = ""; @State private var wBase = ""
  @State private var wOtDays = ""; @State private var wOtDay = ""; @State private var wOtNight = ""
  @State private var wOtPay = ""; @State private var wPerfScore = ""; @State private var wPerfUnit = "2000"
  @State private var wBonus = ""; @State private var wOther = ""; @State private var wDeduct = ""
  @State private var wTax = ""; @State private var wSocial = ""; @State private var wNote = ""
  @State private var wSource = "试算"
  @State private var wOtHours = ""; @State private var wOtRate = ""
  @State private var wBaseManual = false; @State private var wOtManual = false
  @State private var wPerfManual = false
  @State private var wAutoFilling = false
  @State private var wageYear = Calendar.current.component(.year, from: Date())
  @AppStorage("xzb-wage-base-salary") private var prefBaseSalary = 0.0
  @AppStorage("xzb-wage-ot-rate") private var prefOtRate = 0.0
  @State private var prefBaseText = ""; @State private var prefRateText = ""
  @State private var showDeleteWageConfirm = false
  @State private var showWageForm = false // 工资页：先看本月卡，点记录才展开表单（照安卓）

  // 债务
  @State private var debtFilter = "all"
  @State private var showDebtSheet = false
  @State private var editingDebtId = 0
  @State private var dType = "receivable"; @State private var dParty = ""; @State private var dAmount = ""
  @State private var dRepaid = ""; @State private var dNote = ""
  @State private var dStart = Date(); @State private var dDueText = ""
  @State private var repayDebtId = 0; @State private var repayAmount = ""; @State private var repayNote = ""
  @State private var showRepaySheet = false
  @State private var detailDebtId = 0

  // 人情
  @State private var giftFilter = "all"; @State private var giftKw = ""
  @State private var giftSubTab = 0 // 0首页 1统计 2联系人 3设置
  @State private var showGiftSheet = false
  @State private var editingGiftId = 0
  @State private var gName = ""; @State private var gAmount = ""; @State private var gType = "gift_out"
  @State private var gDate = Date(); @State private var gReason = ""; @State private var gRelation = ""
  @State private var gLedgerId = 0; @State private var gNote = ""
  @State private var newGiftOption = ""
  @State private var giftOptionTexts: [String: String] = [:] // 三个设置编辑器各自输入，不共用

  // 照片（债务/人情共用）
  @State private var photoTargetKind = "" // debt / gift
  @State private var photoTargetId = 0
  @State private var photoPick: PhotosPickerItem? = nil
  @State private var showCamera = false
  @State private var viewingPhotoFile = ""

  // 更多：分类/账本/定时/提醒
  @State private var newCategoryName = ""; @State private var newCategoryType = "out"
  @State private var newLedgerName = ""
  @State private var renameLedgerId = 0; @State private var renameLedgerText = ""
  @State private var showRecurrenceSheet = false
  @State private var editingRecurrenceId = 0
  @State private var rcType = "out"; @State private var rcCategory = "餐饮"
  @State private var rcAmount = ""; @State private var rcDay = "1"; @State private var rcNote = ""
  @State private var rcLedgerId = 0; @State private var rcActive = true
  @AppStorage("xzb-reminder-on") private var reminderOn = false
  @AppStorage("xzb-reminder-hour") private var reminderHour = 21
  @AppStorage("xzb-reminder-min") private var reminderMin = 0

  // MARK: 数据访问
  private var ledgers: [[String: Any]] {
    hqnArr(state, "ledgers").sorted { hqnNum($0, "sort") < hqnNum($1, "sort") }
  }
  private var records: [[String: Any]] { hqnArr(state, "records") }
  private var categories: [[String: Any]] {
    hqnArr(state, "categories").sorted { hqnNum($0, "sort") < hqnNum($1, "sort") }
  }
  private var months: [[String: Any]] { hqnArr(state, "months") }
  private var budgets: [[String: Any]] { hqnArr(state, "budgets") }
  private var recurrences: [[String: Any]] { hqnArr(state, "recurrences") }
  private var debts: [[String: Any]] { hqnArr(state, "debts") }
  private var repayments: [[String: Any]] { hqnArr(state, "repayments") }
  private var gifts: [[String: Any]] { hqnArr(state, "gifts") }
  private var prefs: [String: Any] { state["prefs"] as? [String: Any] ?? [:] }
  private func prefList(_ k: String) -> [String] { hqnStrArr(prefs, k) }

  private func money(_ v: Double) -> String { hideAmount ? "•••" : "¥" + hqnMoney(v) }
  private func ledgerName(_ id: Int) -> String {
    // 账本名查表缓存（stateVersion 失效），不再逐行线性找
    if XZBViewCache.ledgerVersion != stateVersion {
      XZBViewCache.ledgerVersion = stateVersion
      XZBViewCache.ledgerNames = Dictionary(
        ledgers.map { (Int(hqnNum($0, "id")), hqnStr($0, "name")) },
        uniquingKeysWith: { a, _ in a })
    }
    return XZBViewCache.ledgerNames[id] ?? "默认账本"
  }
  private func filteredRecords(_ arr: [[String: Any]]) -> [[String: Any]] {
    ledgerFilter == 0 ? arr : arr.filter { Int(hqnNum($0, "ledgerId")) == ledgerFilter }
  }
  private func monthRecords(_ ym: String) -> [[String: Any]] {
    // 月记录缓存：同版本+同月+同账本筛选只全表扫一次
    let key = "\(stateVersion)|\(ym)|\(ledgerFilter)"
    if let hit = XZBViewCache.monthRecords[key] { return hit }
    let arr = filteredRecords(records.filter { hqnStr($0, "day").hasPrefix(ym) })
    if XZBViewCache.monthRecords.count > 24 { XZBViewCache.monthRecords = [:] }
    XZBViewCache.monthRecords[key] = arr
    return arr
  }
  private func sum(_ arr: [[String: Any]], _ type: String) -> Double {
    arr.filter { hqnStr($0, "type") == type }.reduce(0) { $0 + hqnNum($1, "amount") }
  }
  private func nextId(_ section: String, in s: [String: Any]) -> Int {
    (hqnArr(s, section).map { Int(hqnNum($0, "id")) }.max() ?? 0) + 1
  }
  private func photosOf(kind: String, refId: Int) -> [[String: Any]] {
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

  // MARK: 蓝顶栏（照安卓）+ 底栏五位中央大+
  private var blueTopBar: some View {
    HStack(spacing: 10) {
      Image(systemName: "book.closed.fill").foregroundColor(.white)
      VStack(alignment: .leading, spacing: 0) {
        Text(tabTitle).font(.system(size: 17 * HQ_FS(), weight: .bold)).foregroundColor(.white)
        Text("大明小账本 v\(XZB_VERSION) · 数据只存本机")
          .font(.system(size: 11 * HQ_FS())).foregroundColor(.white.opacity(0.85))
      }
      Spacer()
      Button { toggleHideAmount() } label: {
        HStack(spacing: 4) {
          Image(systemName: hideAmount ? "eye.slash.fill" : "eye.fill")
          Text(hideAmount ? "金额隐藏" : "金额显示")
            .font(.system(size: 12 * HQ_FS(), weight: .semibold))
        }.foregroundColor(.white)
      }
      if pinSet {
        Button { lockNow() } label: {
          Image(systemName: "lock.fill").foregroundColor(.white)
        }
      }
    }
    .padding(.horizontal, 16).padding(.vertical, 12)
    .background(LinearGradient(colors: [XZBStyle.blue, XZBStyle.blueDark],
                               startPoint: .leading, endPoint: .trailing))
  }
  private var tabTitle: String {
    switch tab {
    case 1: return "图表"
    case 2: return "工资"
    case 3: return mySubTitle
    default: return "明细"
    }
  }
  private var bottomBar: some View {
    HStack(spacing: 0) {
      bottomItem(tab: 0, icon: "list.bullet.rectangle", label: "明细")
      bottomItem(tab: 1, icon: "chart.pie.fill", label: "图表")
      Button { openNewRecord(day: nil) } label: {
        Image(systemName: "plus")
          .font(.system(size: 26, weight: .bold)).foregroundColor(.white)
          .frame(width: 56, height: 56)
          .background(XZBStyle.blue).clipShape(Circle())
          .shadow(color: XZBStyle.blue.opacity(0.45), radius: 8, y: 3)
          .offset(y: -14)
      }.frame(maxWidth: .infinity)
      bottomItem(tab: 2, icon: "banknote.fill", label: "工资")
      bottomItem(tab: 3, icon: "person.crop.circle.fill", label: "我的")
    }
    .padding(.top, 8).padding(.bottom, 6)
    .background(XZBStyle.card.shadow(color: Color.black.opacity(0.10), radius: 8, y: -2))
  }
  private func bottomItem(tab t: Int, icon: String, label: String) -> some View {
    Button {
      tab = t
      if t != 3 { mySub = "" }
    } label: {
      VStack(spacing: 2) {
        Image(systemName: icon).font(.system(size: 20))
        Text(label).font(.system(size: 11 * HQ_FS(),
                                weight: tab == t ? .bold : .regular))
      }
      .foregroundColor(tab == t ? XZBStyle.blue : XZBStyle.sub)
      .frame(maxWidth: .infinity)
    }
  }

  // MARK: 隐私密码（PIN + Face ID）
  private var pinHash: String { HQKeychain.get("xzb-pin-hash") }
  private var pinSet: Bool { !pinHash.isEmpty }
  private func hashPin(_ pin: String) -> String {
    SHA256.hash(data: Data("daming-xzb-pin::\(pin)".utf8))
      .map { String(format: "%02x", $0) }.joined()
  }
  // PBKDF2-HMAC-SHA256 加盐（12 万轮），存 "pbkdf2$轮数$salt$hash"；旧无盐哈希验过即迁移
  private func pbkdf2Pin(_ pin: String, salt: Data, rounds: Int) -> Data {
    var derived = Data(count: 32)
    let pinBytes = Array(pin.utf8)
    derived.withUnsafeMutableBytes { out in
      salt.withUnsafeBytes { saltPtr in
        _ = CCKeyDerivationPBKDF(
          CCPBKDFAlgorithm(kCCPBKDF2), pinBytes, pinBytes.count,
          saltPtr.bindMemory(to: UInt8.self).baseAddress, salt.count,
          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds),
          out.bindMemory(to: UInt8.self).baseAddress, 32)
      }
    }
    return derived
  }
  @discardableResult
  private func storePin(_ pin: String) -> Bool {
    var salt = Data(count: 16)
    _ = salt.withUnsafeMutableBytes {
      SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!)
    }
    let hash = pbkdf2Pin(pin, salt: salt, rounds: 120_000)
    let stored = "pbkdf2$120000$\(salt.base64EncodedString())$\(hash.base64EncodedString())"
    return HQKeychain.set("xzb-pin-hash", stored)
  }
  private var pinLockLeft: Int {
    max(0, Int(UserDefaults.standard.double(forKey: "xzb-pin-lock-until")
               - Date().timeIntervalSince1970))
  }
  private func pinFailed() -> String {
    let fails = UserDefaults.standard.integer(forKey: "xzb-pin-fails") + 1
    UserDefaults.standard.set(fails, forKey: "xzb-pin-fails")
    if fails >= 5 {
      UserDefaults.standard.set(Date().timeIntervalSince1970 + 30,
                                forKey: "xzb-pin-lock-until")
      UserDefaults.standard.set(0, forKey: "xzb-pin-fails")
      return "密码不对次数过多，锁定 30 秒"
    }
    return "密码不对，再试一次（连续错 5 次锁定 30 秒）"
  }
  private func pinSucceeded() {
    UserDefaults.standard.set(0, forKey: "xzb-pin-fails")
    UserDefaults.standard.set(0.0, forKey: "xzb-pin-lock-until")
  }
  /// 验 PIN：锁定期直接拒；旧格式验过迁移新格式；成功清失败计数
  private func verifyPin(_ pin: String) -> Bool {
    if pinLockLeft > 0 { return false }
    let stored = pinHash
    if stored.hasPrefix("pbkdf2$") {
      let parts = stored.split(separator: "$")
      guard parts.count == 4, let rounds = Int(parts[1]),
            let salt = Data(base64Encoded: String(parts[2])),
            let expect = Data(base64Encoded: String(parts[3])) else { return false }
      let ok = pbkdf2Pin(pin, salt: salt, rounds: rounds) == expect
      if ok { pinSucceeded() }
      return ok
    }
    let ok = !stored.isEmpty && hashPin(pin) == stored
    if ok { storePin(pin); pinSucceeded() }  // 旧无盐哈希迁移
    return ok
  }
  /// 上锁：关全部 sheet/alert/导入器，锁屏不被 sheet 盖住明文不外露
  private func lockNow() {
    showRecordSheet = false; showDebtSheet = false; showGiftSheet = false
    showRepaySheet = false; showRecurrenceSheet = false; showPinSheet = false
    showCamera = false; showCameraInSheet = false; viewingPhotoFile = ""
    viewingPhotoInSheet = ""; showImporter = false
    showImportConfirm = false; showCSVConfirm = false
    showExportPasswordSheet = false; showImportPasswordSheet = false
    showPlainExportConfirm = false; exportPassword = ""; exportPassword2 = ""; importPassword = ""
    showDeleteConfirm = false; showDeleteWageConfirm = false
    cancelPendingPhotos()
    voice.stop()
    unlocked = false; hideAmount = true; sheetError = ""; pinInput = ""
  }
  private var lockScreen: some View {
    VStack(spacing: 18) {
      Spacer()
      Image(systemName: "lock.shield.fill")
        .font(.system(size: 54)).foregroundColor(.white)
      Text("小账本已上锁").font(.system(size: 20 * HQ_FS(), weight: .bold))
        .foregroundColor(.white)
      Text("输入隐私密码，或用 Face ID 解锁")
        .font(.system(size: 13 * HQ_FS())).foregroundColor(.white.opacity(0.85))
      SecureField("隐私密码", text: $pinInput)
        .keyboardType(.numberPad).multilineTextAlignment(.center)
        .font(.system(size: 20, weight: .bold)).foregroundColor(XZBStyle.text)
        .padding(12).background(Color.white).cornerRadius(12)
        .padding(.horizontal, 60)
      XZBErrorBar(text: sheetError).padding(.horizontal, 40)
      Button("解锁") { tryUnlockWithPin() }
        .font(.system(size: 16, weight: .bold)).foregroundColor(XZBStyle.blueDark)
        .padding(.horizontal, 44).padding(.vertical, 12)
        .background(Color.white).cornerRadius(12)
      if faceIdOn {
        Button {
          if pinLockLeft > 0 {
            sheetError = "锁定中，\(pinLockLeft) 秒后再试"; return
          }
          authenticateBiometric(reason: "解锁小账本") { ok in
            if ok { pinSucceeded(); unlocked = true; pinInput = ""; sheetError = "" }
          }
        } label: {
          Label(pinLockLeft > 0 ? "Face ID 解锁（锁定中）" : "Face ID 解锁", systemImage: "faceid")
            .font(.system(size: 15, weight: .semibold)).foregroundColor(.white)
        }
      }
      Spacer()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(LinearGradient(colors: [XZBStyle.blue, XZBStyle.blueDark],
                               startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    .onAppear {
      if faceIdOn && pinLockLeft <= 0 {
        authenticateBiometric(reason: "解锁小账本") { ok in
          if ok { pinSucceeded(); unlocked = true }
        }
      }
    }
  }
  private func tryUnlockWithPin() {
    if pinLockLeft > 0 {
      sheetError = "锁定中，\(pinLockLeft) 秒后再试"
      pinInput = ""; return
    }
    if verifyPin(pinInput) {
      unlocked = true; pinInput = ""; sheetError = ""
    } else {
      sheetError = pinFailed()
      pinInput = ""
    }
  }
  /// Face ID（纯生物识别，不回退设备密码冒充）；不可用返回 false 走 PIN
  private func authenticateBiometric(reason: String, done: @escaping (Bool) -> Void) {
    let ctx = LAContext()
    var err: NSError?
    guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) else {
      done(false); return
    }
    ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                       localizedReason: reason) { ok, _ in
      DispatchQueue.main.async { done(ok) }
    }
  }
  /// 敏感动作鉴权：没设 PIN 直接过；设了先 Face ID，失败弹 PIN
  private func requireAuth(purpose: String, then: @escaping () -> Void) {
    guard pinSet else { then(); return }
    if faceIdOn && pinLockLeft <= 0 {
      authenticateBiometric(reason: "验证后继续") { ok in
        if ok { pinSucceeded(); then() } else { pinPurpose = purpose; pinInput = ""; sheetError = ""; showPinSheet = true; pendingAuthAction = then }
      }
    } else {
      pinPurpose = purpose; pinInput = ""; sheetError = ""; showPinSheet = true
      pendingAuthAction = then
    }
  }
  private func toggleHideAmount() {
    if hideAmount {
      // 显示金额要鉴权（设了隐私密码时），隐藏随时
      requireAuth(purpose: "showAmount") { hideAmount = false }
    } else {
      hideAmount = true
    }
  }
  private var pinSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      XZBTitle(t: pinPurpose == "setPin" ? "设置隐私密码"
        : (pinPurpose == "disablePin" ? "关闭隐私密码" : "验证隐私密码"))
      XZBErrorBar(text: sheetError)
      if pinPurpose == "setPin" {
        xzbSmall("4–6 位数字。进小账本、显示金额、导出备份前都要验证；可同时开 Face ID。忘密码只能删 App 数据重来，请记牢（备份 JSON 不含密码）。")
        SecureField("新密码（4–6 位数字）", text: $newPin)
          .keyboardType(.numberPad).padding(12).background(XZBStyle.field).cornerRadius(10)
        SecureField("再输一次", text: $newPin2)
          .keyboardType(.numberPad).padding(12).background(XZBStyle.field).cornerRadius(10)
        HStack(spacing: 10) {
          XZBBtn(title: "保存密码") {
            guard newPin.count >= 4, newPin.count <= 6, newPin.allSatisfy({ $0.isNumber }) else {
              sheetError = "密码要 4–6 位纯数字"; return
            }
            guard newPin == newPin2 else { sheetError = "两次输入不一致"; return }
            guard storePin(newPin) else {
              sheetError = "密码没存进钥匙串，未设置，请重试"; return
            }
            pinSucceeded()
            unlocked = true; newPin = ""; newPin2 = ""; sheetError = ""
            showPinSheet = false
            msg = "✅ 隐私密码已设置，切后台自动上锁"
          }
          XZBBtn(title: "取消", filled: false) { showPinSheet = false }
        }
      } else {
        SecureField("输入隐私密码", text: $pinInput)
          .keyboardType(.numberPad).padding(12).background(XZBStyle.field).cornerRadius(10)
        HStack(spacing: 10) {
          XZBBtn(title: "验证") {
            if pinLockLeft > 0 {
              sheetError = "锁定中，\(pinLockLeft) 秒后再试"; pinInput = ""; return
            }
            guard verifyPin(pinInput) else {
              sheetError = pinFailed(); pinInput = ""; return
            }
            pinInput = ""; sheetError = ""; showPinSheet = false
            if pinPurpose == "disablePin" {
              HQKeychain.set("xzb-pin-hash", "")
              pinSucceeded()
              unlocked = true
              msg = "✅ 隐私密码已关闭"
            } else {
              let act = pendingAuthAction; pendingAuthAction = nil; act?()
            }
          }
          XZBBtn(title: "取消", filled: false) { showPinSheet = false; pendingAuthAction = nil }
        }
      }
      Spacer()
    }.padding(18).background(XZBStyle.bg)
  }

  private func monthSwitcher(_ ym: Binding<String>) -> some View {
    HStack(spacing: 12) {
      Button { ym.wrappedValue = hqnAddMonth(ym.wrappedValue, -1) } label: {
        Image(systemName: "chevron.left").foregroundColor(XZBStyle.blue)
      }
      Text(ym.wrappedValue).font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(XZBStyle.text)
      Button { ym.wrappedValue = hqnAddMonth(ym.wrappedValue, 1) } label: {
        Image(systemName: "chevron.right").foregroundColor(XZBStyle.blue)
      }
      if ym.wrappedValue != hqnThisMonth() {
        Button("回本月") { ym.wrappedValue = hqnThisMonth() }
          .font(.system(size: 12 * HQ_FS())).foregroundColor(XZBStyle.blue)
      }
      Spacer()
    }
  }

  /// 账本切换下拉（照安卓：笔记本图标 + 账本名下拉；选具体账本即设为当前使用）
  private var ledgerPicker: some View {
    Menu {
      Button {
        ledgerFilter = 0
      } label: {
        Label("全部账本", systemImage: ledgerFilter == 0 ? "checkmark" : "books.vertical")
      }
      ForEach(hqnItems(ledgers)) { item in
        let lid = Int(hqnNum(item.d, "id"))
        Button {
          ledgerFilter = lid
          currentLedgerId = lid
        } label: {
          Label(hqnStr(item.d, "name") + (lid == currentLedgerId ? "（当前）" : ""),
                systemImage: ledgerFilter == lid ? "checkmark" : "book.closed")
        }
      }
    } label: {
      HStack(spacing: 6) {
        Image(systemName: "book.closed.fill")
        Text(ledgerFilter == 0 ? "全部账本" : ledgerName(ledgerFilter))
          .font(.system(size: 14 * HQ_FS(), weight: .bold))
        Image(systemName: "chevron.down").font(.system(size: 11))
      }.foregroundColor(XZBStyle.blue)
    }
  }
  private func ledgerChip(id: Int, name: String) -> some View {
    Button { ledgerFilter = id } label: {
      Text(name)
        .font(.system(size: 12 * HQ_FS(), weight: ledgerFilter == id ? .bold : .regular))
        .foregroundColor(ledgerFilter == id ? .white : XZBStyle.sub)
        .padding(.horizontal, 11).padding(.vertical, 6)
        .background(ledgerFilter == id ? XZBStyle.blue : XZBStyle.field).cornerRadius(999)
    }
  }

  // MARK: 明细页（照安卓顺序：账本切换→搜索→月份→汇总卡→按日分组）
  private var detailPage: some View {
    let kw = searchKw.trimmingCharacters(in: .whitespaces)
    let arr = monthRecords(month)
    let inSum = sum(arr, "in"), outSum = sum(arr, "out")
    let searchArr = kw.isEmpty ? [] : filteredRecords(records.filter {
      hqnStr($0, "category").localizedCaseInsensitiveContains(kw)
        || hqnStr($0, "note").localizedCaseInsensitiveContains(kw)
    }).sorted { (hqnStr($0, "day"), hqnNum($0, "createdAt"))
      > (hqnStr($1, "day"), hqnNum($1, "createdAt")) }
    let sIn = sum(searchArr, "in"), sOut = sum(searchArr, "out")
    return LazyVStack(alignment: .leading, spacing: 14) {
      XZBCard {
        HStack {
          ledgerPicker
          Spacer()
          xzbSmall("长按账单可编辑/删除")
        }
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass").foregroundColor(XZBStyle.sub)
          TextField("搜索分类或备注（跨月）", text: $searchKw)
            .font(.system(size: 14 * HQ_FS())).foregroundColor(XZBStyle.text)
            .autocorrectionDisabled(true)
          if !searchKw.isEmpty {
            Button { searchKw = "" } label: {
              Image(systemName: "xmark.circle.fill").foregroundColor(XZBStyle.sub)
            }
          }
        }
        .padding(10).background(XZBStyle.field).cornerRadius(10)
        monthSwitcher($month)
        HStack(spacing: 16) {
          VStack(alignment: .leading, spacing: 2) {
            xzbSmall("收入"); Text(money(inSum)).foregroundColor(XZBStyle.green)
              .font(.system(size: 17 * HQ_FS(), weight: .bold))
          }
          VStack(alignment: .leading, spacing: 2) {
            xzbSmall("支出"); Text(money(outSum)).foregroundColor(XZBStyle.red)
              .font(.system(size: 17 * HQ_FS(), weight: .bold))
          }
          VStack(alignment: .leading, spacing: 2) {
            xzbSmall("结余"); Text(money(inSum - outSum)).foregroundColor(XZBStyle.blue)
              .font(.system(size: 17 * HQ_FS(), weight: .bold))
          }
          Spacer()
        }
        budgetSection
      }
      if !kw.isEmpty {
        XZBCard {
          XZBTitle(t: "搜索「\(kw)」共 \(searchArr.count) 笔")
          // 汇总随搜索变（旧版汇总不随动）
          HStack(spacing: 16) {
            xzbSmall("收入 \(money(sIn))")
            xzbSmall("支出 \(money(sOut))")
            xzbSmall("结余 \(money(sIn - sOut))")
          }
          if searchArr.isEmpty {
            xzbSmall("没有匹配的账单，换个关键词或清掉搜索看看")
            XZBBtn(title: "清除搜索", filled: false) { searchKw = "" }
          } else {
            LazyVStack(alignment: .leading, spacing: 10) {
              ForEach(hqnItems(searchArr)) { item in
                recordRow(item.d, showDay: true)
              }
            }
          }
        }
      } else if arr.isEmpty {
        XZBCard {
          xzbSmall("\(month) 还没有账单。点底部中间大 + 记第一笔，或切到有账的月份看看。")
          XZBBtn(title: "＋ 记一笔") { openNewRecord(day: nil) }
        }
      } else {
        ForEach(Array(Set(arr.map { hqnStr($0, "day") })).sorted(by: >), id: \.self) { day in
          let dayArr = arr.filter { hqnStr($0, "day") == day }
            .sorted { hqnNum($0, "createdAt") > hqnNum($1, "createdAt") }
          XZBCard {
            HStack {
              Text(day + weekdaySuffix(day))
                .font(.system(size: 13 * HQ_FS(), weight: .bold)).foregroundColor(XZBStyle.text)
              Spacer()
              xzbSmall("当日支 \(money(sum(dayArr, "out")))"
                + (sum(dayArr, "in") > 0 ? " · 收 \(money(sum(dayArr, "in")))" : ""))
            }
            ForEach(hqnItems(dayArr)) { item in recordRow(item.d, showDay: false) }
          }
        }
      }
    }
  }
  private func weekdaySuffix(_ day: String) -> String {
    guard let d = hqnParseDate(day) else { return "" }
    let names = ["日", "一", "二", "三", "四", "五", "六"]
    return " 周" + names[Calendar.current.component(.weekday, from: d) - 1]
  }

  private func recordRow(_ r: [String: Any], showDay: Bool) -> some View {
    let isIn = hqnStr(r, "type") == "in"
    return HStack(spacing: 10) {
      XZBCatBadge(name: hqnStr(r, "category"))
      Button { openEditRecord(r) } label: {
        VStack(alignment: .leading, spacing: 2) {
          Text(hqnStr(r, "category"))
            .font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(XZBStyle.text)
          xzbSmall([showDay ? hqnStr(r, "day") + weekdaySuffix(hqnStr(r, "day")) : "",
                    hqnStr(r, "note"), ledgerName(Int(hqnNum(r, "ledgerId")))]
            .filter { !$0.isEmpty }.joined(separator: " · "))
        }
      }
      Spacer()
      Text((isIn ? "+" : "-") + money(hqnNum(r, "amount")))
        .font(.system(size: 15 * HQ_FS(), weight: .bold))
        .foregroundColor(isIn ? XZBStyle.green : XZBStyle.red)
    }
    .contentShape(Rectangle())
    .contextMenu {
      Button { openEditRecord(r) } label: { Label("编辑", systemImage: "pencil") }
      Button(role: .destructive) {
        askDelete(kind: "record", id: Int(hqnNum(r, "id")),
                  label: "删除这笔账？",
                  extra: "\(hqnStr(r, "day")) \(hqnStr(r, "category")) \(money(hqnNum(r, "amount")))，删除后不可恢复。")
      } label: { Label("删除", systemImage: "trash") }
    }
  }

  /// 预算进度（明细页只看进度，设置在「我的-预算设置」；按账本逐行比同账本支出）
  private var budgetSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(hqnItems(ledgers.filter {
        ledgerFilter == 0 || Int(hqnNum($0, "id")) == ledgerFilter
      })) { item in
        let lid = Int(hqnNum(item.d, "id"))
        let budgetAmt = budgets.first {
          Int(hqnNum($0, "ledgerId")) == lid && hqnStr($0, "yearMonth") == month
        }.map { hqnNum($0, "amount") } ?? 0
        if budgetAmt > 0 {
          let spent = records.filter {
            Int(hqnNum($0, "ledgerId")) == lid && hqnStr($0, "day").hasPrefix(month)
              && hqnStr($0, "type") == "out"
          }.reduce(0) { $0 + hqnNum($1, "amount") }
          VStack(alignment: .leading, spacing: 4) {
            xzbSmall("预算（\(hqnStr(item.d, "name"))）\(money(budgetAmt)) · 已支 \(money(spent))"
              + (spent > budgetAmt ? " · ⚠️ 已超支 \(money(spent - budgetAmt))"
                 : " · 还剩 \(money(budgetAmt - spent))"))
            GeometryReader { geo in
              ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4).fill(XZBStyle.field).frame(height: 8)
                RoundedRectangle(cornerRadius: 4)
                  .fill(spent > budgetAmt ? XZBStyle.red : XZBStyle.blue)
                  .frame(width: geo.size.width * CGFloat(min(1, spent / budgetAmt)), height: 8)
              }
            }.frame(height: 8)
          }
        }
      }
    }
  }

  // MARK: 日历页
  private var calendarPage: some View {
    let p = calMonth.split(separator: "-").compactMap { Int($0) }
    let year = p.first ?? 2027, mon = p.count > 1 ? p[1] : 1
    var comps = DateComponents(); comps.year = year; comps.month = mon; comps.day = 1
    let first = Calendar.current.date(from: comps) ?? Date()
    let dim = Calendar.current.range(of: .day, in: .month, for: first)?.count ?? 30
    // 周一为一周首日：weekday 1=周日 -> 前置空格
    let firstWeekday = Calendar.current.component(.weekday, from: first)
    let leading = (firstWeekday + 5) % 7
    let cells: [Int] = Array(repeating: 0, count: leading) + Array(1...dim)
    let dayArr = filteredRecords(records.filter { hqnStr($0, "day") == calSelectedDay })
      .sorted { hqnNum($0, "createdAt") > hqnNum($1, "createdAt") }
    return LazyVStack(alignment: .leading, spacing: 14) {
      XZBCard {
        monthSwitcher($calMonth)
        ledgerPicker
        HStack(spacing: 0) {
          ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { w in
            Text(w).font(.system(size: 12 * HQ_FS(), weight: .bold))
              .foregroundColor(XZBStyle.text.opacity(0.6))
              .frame(maxWidth: .infinity)
          }
        }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
          ForEach(Array(cells.enumerated()), id: \.offset) { pair in
            if pair.element == 0 {
              Color.clear.frame(height: 46)
            } else {
              let dayStr = String(format: "%@-%02d", calMonth, pair.element)
              let dayRecs = filteredRecords(records.filter { hqnStr($0, "day") == dayStr })
              let outSum = sum(dayRecs, "out"), inSum = sum(dayRecs, "in")
              Button { calSelectedDay = dayStr } label: {
                VStack(spacing: 1) {
                  Text("\(pair.element)")
                    .font(.system(size: 13 * HQ_FS(),
                                  weight: dayStr == hqnToday() ? .bold : .regular))
                    .foregroundColor(calSelectedDay == dayStr ? .white : XZBStyle.text)
                  if outSum > 0 {
                    Text("-" + (hideAmount ? "••" : hqnMoney(outSum)))
                      .font(.system(size: 9 * HQ_FS()))
                      .foregroundColor(calSelectedDay == dayStr ? .white : XZBStyle.red)
                      .lineLimit(1).minimumScaleFactor(0.6)
                  }
                  if inSum > 0 {
                    Text("+" + (hideAmount ? "••" : hqnMoney(inSum)))
                      .font(.system(size: 9 * HQ_FS()))
                      .foregroundColor(calSelectedDay == dayStr ? .white : XZBStyle.green)
                      .lineLimit(1).minimumScaleFactor(0.6)
                  }
                }
                .frame(maxWidth: .infinity).frame(height: 46)
                .background(calSelectedDay == dayStr ? XZBStyle.blue : XZBStyle.field)
                .cornerRadius(8)
              }
            }
          }
        }
      }
      XZBCard {
        HStack {
          XZBTitle(t: "📅 \(calSelectedDay) 明细")
          Spacer()
          XZBBtn(title: "＋ 这天记一笔", filled: false) { openNewRecord(day: calSelectedDay) }
        }
        if dayArr.isEmpty {
          xzbSmall("这天暂无账单")
        } else {
          xzbSmall("收 \(money(sum(dayArr, "in"))) · 支 \(money(sum(dayArr, "out")))")
          ForEach(hqnItems(dayArr)) { item in recordRow(item.d, showDay: false) }
        }
      }
    }
  }

  // MARK: 图表页（支出红/收入绿切换、周月年可翻页、分类占比随周期、分类金额条）
  private var chartPage: some View {
    let cal = Calendar.current
    var points: [(String, Double)] = []
    var totalLabel = ""
    var periodRecords: [[String: Any]] = []
    var elapsed = 0 // 日均/月均分母：只算已过去的天/月，不含未来
    if chartPeriod == "week" {
      let today = cal.startOfDay(for: Date())
      let weekday = cal.component(.weekday, from: today)
      let monday0 = cal.date(byAdding: .day, value: -((weekday + 5) % 7), to: today) ?? today
      let monday = cal.date(byAdding: .day, value: chartWeekOffset * 7, to: monday0) ?? monday0
      let names = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
      for i in 0..<7 {
        let d = cal.date(byAdding: .day, value: i, to: monday) ?? today
        let ds = hqnFmtDate(d, "yyyy-MM-dd")
        let dayRecs = filteredRecords(records.filter { hqnStr($0, "day") == ds })
        periodRecords += dayRecs
        points.append((names[i], sum(dayRecs, chartType)))
        if d <= today { elapsed += 1 }
      }
      totalLabel = chartWeekOffset == 0 ? "本周" : "\(hqnFmtDate(monday, "MM-dd")) 那周"
    } else if chartPeriod == "year" {
      let year = String(month.prefix(4))
      for m in 1...12 {
        let ym = String(format: "%@-%02d", year, m)
        let mRecs = monthRecords(ym)
        periodRecords += mRecs
        points.append(("\(m)月", sum(mRecs, chartType)))
        if ym <= hqnThisMonth() { elapsed += 1 }
      }
      totalLabel = "\(year)年"
    } else {
      let p = month.split(separator: "-").compactMap { Int($0) }
      var comps = DateComponents(); comps.year = p.first ?? 2027
      comps.month = p.count > 1 ? p[1] : 1; comps.day = 1
      let first = cal.date(from: comps) ?? Date()
      let dim = cal.range(of: .day, in: .month, for: first)?.count ?? 30
      periodRecords = monthRecords(month)
      for d in 1...dim {
        let ds = String(format: "%@-%02d", month, d)
        points.append(("\(d)", sum(periodRecords.filter { hqnStr($0, "day") == ds }, chartType)))
        if ds <= hqnToday() { elapsed += 1 }
      }
      totalLabel = month == hqnThisMonth() ? "本月" : month
    }
    let total = points.reduce(0) { $0 + $1.1 }
    let avgDivisor = Double(max(elapsed, 1))
    // 分类占比随当前周期（旧版恒本月）
    let rankArr = periodRecords.filter { hqnStr($0, "type") == chartType }
    var byCat: [(String, Double)] = []
    for r in rankArr {
      let c = hqnStr(r, "category")
      if let i = byCat.firstIndex(where: { $0.0 == c }) { byCat[i].1 += hqnNum(r, "amount") }
      else { byCat.append((c, hqnNum(r, "amount"))) }
    }
    byCat.sort { $0.1 > $1.1 }
    let rankTotal = byCat.reduce(0) { $0 + $1.1 }
    let maxPoint = max(points.map { $0.1 }.max() ?? 1, 1)
    let typeColor = chartType == "out" ? XZBStyle.red : XZBStyle.green
    return LazyVStack(alignment: .leading, spacing: 14) {
      XZBCard {
        HStack {
          ledgerPicker
          Spacer()
        }
        XZBDuoToggle(options: [("支出", "out", XZBStyle.red), ("收入", "in", XZBStyle.green)],
                     sel: $chartType)
        HStack(spacing: 8) {
          ForEach(Array([("周", "week"), ("月", "month"), ("年", "year")].enumerated()),
                  id: \.offset) { item in
            let pair = item.element
            Button { chartPeriod = pair.1 } label: {
              Text(pair.0)
                .font(.system(size: 13 * HQ_FS(),
                              weight: chartPeriod == pair.1 ? .bold : .regular))
                .foregroundColor(chartPeriod == pair.1 ? .white : XZBStyle.sub)
                .frame(maxWidth: .infinity).padding(.vertical, 7)
                .background(chartPeriod == pair.1 ? XZBStyle.blue : XZBStyle.field)
                .cornerRadius(10)
            }
          }
        }
        // 周期翻页：周翻周、月翻月、年翻年
        HStack(spacing: 12) {
          Button { chartNav(-1) } label: {
            Image(systemName: "chevron.left").foregroundColor(XZBStyle.blue)
          }
          Text(totalLabel).font(.system(size: 15 * HQ_FS(), weight: .bold))
            .foregroundColor(XZBStyle.text)
          Button { chartNav(1) } label: {
            Image(systemName: "chevron.right").foregroundColor(XZBStyle.blue)
          }
          if chartWeekOffset != 0 || month != hqnThisMonth() {
            Button("回当前") { chartWeekOffset = 0; month = hqnThisMonth() }
              .font(.system(size: 12 * HQ_FS())).foregroundColor(XZBStyle.blue)
          }
          Spacer()
        }
        HStack(spacing: 24) {
          VStack(alignment: .leading, spacing: 2) {
            xzbSmall("\(totalLabel)\(chartType == "out" ? "支出" : "收入")")
            Text(money(total)).font(.system(size: 18 * HQ_FS(), weight: .bold))
              .foregroundColor(typeColor)
          }
          VStack(alignment: .leading, spacing: 2) {
            xzbSmall(chartPeriod == "year" ? "月均" : "日均")
            Text(total > 0 ? money(total / avgDivisor) : "-")
              .font(.system(size: 18 * HQ_FS(), weight: .bold)).foregroundColor(XZBStyle.text)
          }
          Spacer()
        }
        XZBTitle(t: chartPeriod == "year" ? "每月走势" : "每日走势")
        if total <= 0 {
          xzbSmall("该周期暂无\(chartType == "out" ? "支出" : "收入")，点底部大 + 记一笔后这里就有走势了")
        } else {
          HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(points.enumerated()), id: \.offset) { pair in
              VStack(spacing: 2) {
                RoundedRectangle(cornerRadius: 2)
                  .fill(typeColor.opacity(0.85))
                  .frame(height: max(2, 90 * CGFloat(pair.element.1 / maxPoint)))
                if chartPeriod != "month" || pair.offset % 5 == 0 {
                  Text(pair.element.0).font(.system(size: 8 * HQ_FS()))
                    .foregroundColor(XZBStyle.sub).lineLimit(1)
                }
              }
              .frame(maxWidth: .infinity)
            }
          }.frame(height: 112)
        }
      }
      XZBCard {
        XZBTitle(t: "分类占比（\(totalLabel)）")
        if byCat.isEmpty {
          xzbSmall("该周期暂无\(chartType == "out" ? "支出" : "收入")分类")
        } else {
          HStack(alignment: .center, spacing: 16) {
            ZStack {
              ForEach(Array(byCat.enumerated()), id: \.offset) { pair in
                let start = byCat.prefix(pair.offset).reduce(0) { $0 + $1.1 } / max(rankTotal, 0.01)
                let frac = pair.element.1 / max(rankTotal, 0.01)
                Circle()
                  .trim(from: CGFloat(start), to: CGFloat(start + frac))
                  .stroke(XZBStyle.catColor(pair.element.0),
                          style: StrokeStyle(lineWidth: 26, lineCap: .butt))
                  .rotationEffect(.degrees(-90))
              }
              VStack(spacing: 0) {
                xzbSmall("合计")
                Text(money(rankTotal)).font(.system(size: 13 * HQ_FS(), weight: .bold))
                  .foregroundColor(XZBStyle.text)
              }
            }.frame(width: 120, height: 120)
            VStack(alignment: .leading, spacing: 5) {
              ForEach(Array(byCat.enumerated()), id: \.offset) { pair in
                HStack(spacing: 6) {
                  RoundedRectangle(cornerRadius: 2)
                    .fill(XZBStyle.catColor(pair.element.0))
                    .frame(width: 10, height: 10)
                  Text(pair.element.0).font(.system(size: 12 * HQ_FS()))
                    .foregroundColor(XZBStyle.text)
                  Spacer()
                  xzbSmall("\(money(pair.element.1)) · \(String(format: "%.1f", rankTotal > 0 ? pair.element.1 / rankTotal * 100 : 0))%")
                }
              }
            }
          }
          // 分类金额条（照安卓）
          ForEach(Array(byCat.enumerated()), id: \.offset) { pair in
            VStack(alignment: .leading, spacing: 3) {
              HStack {
                XZBCatBadge(name: pair.element.0, size: 24)
                Text(pair.element.0).font(.system(size: 13 * HQ_FS(), weight: .semibold))
                  .foregroundColor(XZBStyle.text)
                Spacer()
                xzbSmall(money(pair.element.1))
              }
              GeometryReader { geo in
                ZStack(alignment: .leading) {
                  RoundedRectangle(cornerRadius: 3).fill(XZBStyle.field).frame(height: 7)
                  RoundedRectangle(cornerRadius: 3)
                    .fill(XZBStyle.catColor(pair.element.0))
                    .frame(width: max(2, geo.size.width
                      * CGFloat(pair.element.1 / max(byCat.first?.1 ?? 1, 0.01))), height: 7)
                }
              }.frame(height: 7)
            }
          }
        }
      }
      XZBCard {
        XZBTitle(t: "📈 近6月收支")
        let six = (0..<6).map { hqnAddMonth(month, $0 - 5) }
        let sixData: [(String, Double, Double)] = six.map { ym in
          let a = monthRecords(ym); return (ym, sum(a, "in"), sum(a, "out"))
        }
        let maxSix = max(sixData.map { max($0.1, $0.2) }.max() ?? 1, 1)
        ForEach(Array(sixData.enumerated()), id: \.offset) { pair in
          VStack(alignment: .leading, spacing: 3) {
            HStack {
              Text(pair.element.0).font(.system(size: 13 * HQ_FS(), weight: .semibold))
                .foregroundColor(XZBStyle.text)
              Spacer()
              xzbSmall("收 \(money(pair.element.1)) · 支 \(money(pair.element.2))")
            }
            GeometryReader { geo in
              VStack(alignment: .leading, spacing: 2) {
                RoundedRectangle(cornerRadius: 3).fill(XZBStyle.green.opacity(0.85))
                  .frame(width: max(2, geo.size.width * CGFloat(pair.element.1 / maxSix)), height: 7)
                RoundedRectangle(cornerRadius: 3).fill(XZBStyle.red.opacity(0.85))
                  .frame(width: max(2, geo.size.width * CGFloat(pair.element.2 / maxSix)), height: 7)
              }
            }.frame(height: 16)
          }
        }
        xzbSmall("绿=收入 红=支出（按当前账本筛选）")
      }
    }
  }
  private func chartNav(_ delta: Int) {
    switch chartPeriod {
    case "week": chartWeekOffset += delta
    case "year":
      let y = (Int(month.prefix(4)) ?? 2027) + delta
      month = String(format: "%04d-%@", y, String(month.suffix(2)))
    default: month = hqnAddMonth(month, delta)
    }
  }

  // MARK: 工资页
  private var wageOtCalc: Double {
    XZBLogic.calcOtPay(otDays: Double(wOtDays) ?? 0, dayHours: Double(wOtDay) ?? 0,
                       nightHours: Double(wOtNight) ?? 0)
  }
  private var wageOtPay: Double {
    if let v = Double(wOtPay), !wOtPay.trimmingCharacters(in: .whitespaces).isEmpty { return v }
    if (Double(wOtHours) ?? 0) > 0 {
      return (Double(wOtHours) ?? 0) * (Double(wOtRate) ?? 0)
    }
    return wageOtCalc
  }
  private var wageGross: Double {
    (Double(wBase) ?? 0) + wageOtPay + (Double(wBonus) ?? 0) + (Double(wOther) ?? 0)
  }
  private var wageNet: Double {
    wageGross - (Double(wTax) ?? 0) - (Double(wSocial) ?? 0) - (Double(wDeduct) ?? 0)
  }
  private var wagePage: some View {
    let cur = months.first { hqnStr($0, "yearMonth") == wageMonth }
    return LazyVStack(alignment: .leading, spacing: 14) {
      // 照安卓：年度统计入口 → 本月实发卡 → 记录本月工资按钮 → 历史
      XZBCard {
        HStack {
          XZBTitle(t: "📊 工资年度统计")
          Spacer()
          XZBBtn(title: "查看 ›", filled: false) { tab = 3; mySub = "wageStats" }
        }
      }
      XZBCard {
        HStack(spacing: 12) {
          Button { switchWageMonth(to: hqnAddMonth(wageMonth, -1)) } label: {
            Image(systemName: "chevron.left").foregroundColor(XZBStyle.blue)
          }
          Text(wageMonth).font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(XZBStyle.text)
          Button { switchWageMonth(to: hqnAddMonth(wageMonth, 1)) } label: {
            Image(systemName: "chevron.right").foregroundColor(XZBStyle.blue)
          }
          Spacer()
          XZBTitle(t: "🧾 本月工资")
        }
        if let cur {
          HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 2) {
              xzbSmall("实发")
              Text(money(XZBLogic.net(cur))).foregroundColor(XZBStyle.blue)
                .font(.system(size: 22 * HQ_FS(), weight: .bold))
            }
            VStack(alignment: .leading, spacing: 2) {
              xzbSmall("应发")
              Text(money(XZBLogic.gross(cur))).foregroundColor(XZBStyle.text)
                .font(.system(size: 17 * HQ_FS(), weight: .bold))
            }
            Spacer()
          }
          xzbSmall("基本 \(money(hqnNum(cur, "base"))) · 加班 \(money(XZBLogic.otPay(cur))) · 绩效 \(money(hqnNum(cur, "bonus")))"
            + (hqnStr(cur, "source").isEmpty ? "" : " · " + hqnStr(cur, "source")))
          wagePrevMonthCompare(cur)
        } else {
          xzbSmall("\(wageMonth) 还未记录工资")
        }
        XZBBtn(title: showWageForm ? "收起表单" : (cur == nil ? "记录本月工资" : "修改本月工资")) {
          showWageForm.toggle()
        }
        if showWageForm {
        XZBErrorBar(text: sheetError)
        HStack(spacing: 10) {
          XZBField(title: "满勤天数", text: $wFullDays, keyboard: .decimalPad)
          XZBField(title: "出勤天数", text: $wAttendDays, keyboard: .decimalPad)
          XZBField(title: "月基本工资", text: $wBaseSalary, keyboard: .decimalPad)
        }
        XZBField(title: "基本工资额（按出勤折算，可改）", text: $wBase, keyboard: .decimalPad)
        HStack(spacing: 10) {
          XZBField(title: "加班工日（×375）", text: $wOtDays, keyboard: .decimalPad)
          XZBField(title: "白天加班 h（×37.5）", text: $wOtDay, keyboard: .decimalPad)
          XZBField(title: "夜间加班 h（×41.25）", text: $wOtNight, keyboard: .decimalPad)
        }
        XZBField(title: "加班工资额（试算自动填，可手填覆盖；留空按旧口径）", text: $wOtPay, keyboard: .decimalPad)
        xzbSmall("加班试算：工日 \(wOtDays.isEmpty ? "0" : wOtDays)×375 + 白天 \(wOtDay.isEmpty ? "0" : wOtDay)h×37.5 + 夜间 \(wOtNight.isEmpty ? "0" : wOtNight)h×41.25 = \(money(wageOtCalc))")
        HStack(spacing: 10) {
          XZBField(title: "绩效分（10分制）", text: $wPerfScore, keyboard: .decimalPad)
          XZBField(title: "绩效单价", text: $wPerfUnit, keyboard: .decimalPad)
          XZBField(title: "绩效工资额（自动算，可改）", text: $wBonus, keyboard: .decimalPad)
        }
        HStack(spacing: 10) {
          XZBField(title: "其他补贴", text: $wOther, keyboard: .decimalPad)
          XZBField(title: "个税", text: $wTax, keyboard: .decimalPad)
          XZBField(title: "社保", text: $wSocial, keyboard: .decimalPad)
          XZBField(title: "扣款", text: $wDeduct, keyboard: .decimalPad)
        }
        if (Double(wOtHours) ?? 0) > 0 {
          HStack(spacing: 10) {
            XZBField(title: "旧版加班时长 h", text: $wOtHours, keyboard: .decimalPad)
            XZBField(title: "旧版加班时薪", text: $wOtRate, keyboard: .decimalPad)
          }
          xzbSmall("旧版记录：加班工资额留空时按时长×时薪计，保存不丢旧字段")
        }
        HStack(spacing: 10) {
          Picker("来源", selection: $wSource) {
            Text("未标注").tag(""); Text("原件").tag("原件")
            Text("试算").tag("试算"); Text("推算").tag("推算")
          }.pickerStyle(.menu).tint(XZBStyle.blue)
          XZBField(title: "备注", text: $wNote)
        }
        HStack(spacing: 16) {
          VStack(alignment: .leading, spacing: 2) {
            xzbSmall("应发"); Text(money(wageGross)).foregroundColor(XZBStyle.text)
              .font(.system(size: 17 * HQ_FS(), weight: .bold))
          }
          VStack(alignment: .leading, spacing: 2) {
            xzbSmall("实发"); Text(money(wageNet)).foregroundColor(XZBStyle.blue)
              .font(.system(size: 17 * HQ_FS(), weight: .bold))
          }
          Spacer()
          if months.contains(where: { hqnStr($0, "yearMonth") == wageMonth }) {
            XZBBtn(title: "删除本月", filled: false) { showDeleteWageConfirm = true }
          }
          XZBBtn(title: "保存本月工资") { saveWage() }
        }
        xzbSmall("应发 = 基本工资额 + 加班工资额 + 绩效工资额 + 其他补贴；实发 = 应发 − 个税 − 社保 − 扣款")
        }
      }
      .onChange(of: wFullDays) { _ in wageAutoCalc() }
      .onChange(of: wAttendDays) { _ in wageAutoCalc() }
      .onChange(of: wBaseSalary) { _ in wageAutoCalc() }
      .onChange(of: wOtDays) { _ in wageAutoCalc() }
      .onChange(of: wOtDay) { _ in wageAutoCalc() }
      .onChange(of: wOtNight) { _ in wageAutoCalc() }
      .onChange(of: wPerfScore) { _ in wageAutoCalc() }
      .onChange(of: wPerfUnit) { _ in wageAutoCalc() }
      .onChange(of: wBase) { _ in if !wAutoFilling { wBaseManual = true } }
      .onChange(of: wOtPay) { _ in if !wAutoFilling { wOtManual = true } }
      .onChange(of: wBonus) { _ in if !wAutoFilling { wPerfManual = true } }
      XZBCard {
        XZBTitle(t: "🗂 历史记录")
        if months.isEmpty {
          xzbSmall("暂无工资记录，点上面「记录本月工资」记第一条")
        } else {
          LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(hqnItems(months.sorted { hqnStr($0, "yearMonth") > hqnStr($1, "yearMonth") })) { item in
              Button {
                switchWageMonth(to: hqnStr(item.d, "yearMonth"))
              } label: {
                HStack(spacing: 10) {
                  VStack(alignment: .leading, spacing: 2) {
                    Text(hqnStr(item.d, "yearMonth")
                      + (hqnStr(item.d, "source").isEmpty ? "" : " · " + hqnStr(item.d, "source")))
                      .font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(XZBStyle.text)
                    xzbSmall("基本 \(money(hqnNum(item.d, "base"))) · 加班 \(money(XZBLogic.otPay(item.d))) · 绩效 \(money(hqnNum(item.d, "bonus")))"
                      + (hqnNum(item.d, "perfScore") > 0 ? "（\(hqnTrimNum(hqnNum(item.d, "perfScore")))分）" : ""))
                  }
                  Spacer()
                  VStack(alignment: .trailing, spacing: 2) {
                    Text("实发 " + money(XZBLogic.net(item.d)))
                      .font(.system(size: 14 * HQ_FS(), weight: .bold)).foregroundColor(XZBStyle.blue)
                    xzbSmall("应发 " + money(XZBLogic.gross(item.d)))
                  }
                }
              }
              Divider().background(XZBStyle.line)
            }
          }
          xzbSmall("点一行展开表单修改该月")
        }
      }
    }
  }

  private func wageSigned(_ v: Double) -> String {
    hideAmount ? "•••" : (v >= 0 ? "+" : "−") + "¥" + hqnMoney(abs(v))
  }
  /// 工资上月对比：实发/应发差额与涨幅 + 基本/加班/绩效分项差（金额隐藏时同样遮罩）
  @ViewBuilder
  private func wagePrevMonthCompare(_ cur: [String: Any]) -> some View {
    let prevYm = hqnAddMonth(wageMonth, -1)
    if let prev = months.first(where: { hqnStr($0, "yearMonth") == prevYm }) {
      let netDiff = XZBLogic.net(cur) - XZBLogic.net(prev)
      let grossDiff = XZBLogic.gross(cur) - XZBLogic.gross(prev)
      let pct = XZBLogic.net(prev) != 0
        ? String(format: "%+.1f%%", netDiff / abs(XZBLogic.net(prev)) * 100) : "—"
      VStack(alignment: .leading, spacing: 2) {
        Text("较上月（\(prevYm)）：实发 \(wageSigned(netDiff))（\(hideAmount ? "•••" : pct)）· 应发 \(wageSigned(grossDiff))")
          .font(.system(size: 13 * HQ_FS(), weight: .semibold))
          .foregroundColor(netDiff >= 0 ? XZBStyle.green : XZBStyle.red)
        xzbSmall("分项差：基本 \(wageSigned(hqnNum(cur, "base") - hqnNum(prev, "base"))) · 加班 \(wageSigned(XZBLogic.otPay(cur) - XZBLogic.otPay(prev))) · 绩效 \(wageSigned(hqnNum(cur, "bonus") - hqnNum(prev, "bonus"))) · 上月实发 \(money(XZBLogic.net(prev)))")
      }
    } else {
      xzbSmall("上月（\(prevYm)）无工资记录，暂无法对比")
    }
  }

  /// 工资设置（我的子页；默认值同时写入 prefs 段随 JSON 备份，旧版只存本机不进备份）
  private var wageSettingsCard: some View {
      XZBCard {
        XZBTitle(t: "⚙️ 工资设置")
        xzbSmall("工资条公式：基本工资额按出勤折算；加班 = 工日×375 + 白天 h×37.5 + 夜间 h×41.25；绩效 = 分÷10×单价；实发 = 应发 − 个税 − 社保 − 扣款。")
        HStack(spacing: 10) {
          XZBField(title: "月基本工资（¥）", text: $prefBaseText, keyboard: .decimalPad)
          XZBField(title: "加班时薪（旧月份用，留空=37.5）", text: $prefRateText, keyboard: .decimalPad)
        }
        XZBBtn(title: "保存工资设置", filled: false) {
          prefBaseSalary = Double(prefBaseText) ?? 0
          prefOtRate = Double(prefRateText) ?? 0
          commit { s in
            var pr = s["prefs"] as? [String: Any] ?? [:]
            pr["wageBaseSalary"] = prefBaseSalary
            pr["wageOtRate"] = prefOtRate
            s["prefs"] = pr
          }
          msg = "✅ 工资设置已保存（随 JSON 备份）"
          loadWage()
        }
        xzbSmall("参考时薪：加班工日 375 元/天、白天 37.5 元/小时、夜间 41.25 元/小时")
      }
  }

  private var wageStatsCard: some View {
    let list = months.filter {
      hqnStr($0, "yearMonth").hasPrefix("\(wageYear)-")
        && hqnStr($0, "yearMonth").range(of: #"^\d{4}-\d{2}$"#, options: .regularExpression) != nil
    }.sorted { hqnStr($0, "yearMonth") < hqnStr($1, "yearMonth") }
    let nets = list.map { XZBLogic.net($0) }
    let total = nets.reduce(0, +)
    let maxItem = list.max { XZBLogic.net($0) < XZBLogic.net($1) }
    let minItem = list.min { XZBLogic.net($0) < XZBLogic.net($1) }
    let maxNet = max(nets.max() ?? 1, 1)
    return XZBCard {
      HStack(spacing: 12) {
        Button { wageYear -= 1 } label: {
          Image(systemName: "chevron.left").foregroundColor(XZBStyle.blue)
        }
        Text("\(wageYear) 年").font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(XZBStyle.text)
        Button { wageYear += 1 } label: {
          Image(systemName: "chevron.right").foregroundColor(XZBStyle.blue)
        }
        Spacer()
        XZBTitle(t: "📊 工资年度统计")
      }
      if list.isEmpty {
        xzbSmall("\(wageYear) 年暂无工资记录")
      } else {
        xzbSmall("已记录 \(list.count) 个月 · 年累计实发 \(money(total)) · 月均 \(money(total / Double(list.count)))")
        if let mx = maxItem, let mn = minItem {
          xzbSmall("最高 \(hqnStr(mx, "yearMonth")) \(money(XZBLogic.net(mx))) · 最低 \(hqnStr(mn, "yearMonth")) \(money(XZBLogic.net(mn)))")
        }
        HStack(alignment: .bottom, spacing: 3) {
          ForEach(1...12, id: \.self) { m in
            let ym = String(format: "%d-%02d", wageYear, m)
            let v = list.first { hqnStr($0, "yearMonth") == ym }.map { XZBLogic.net($0) } ?? 0
            VStack(spacing: 2) {
              RoundedRectangle(cornerRadius: 2).fill(XZBStyle.blue)
                .frame(height: max(2, 80 * CGFloat(v / maxNet)))
              Text("\(m)月").font(.system(size: 8 * HQ_FS())).foregroundColor(XZBStyle.text.opacity(0.55))
            }.frame(maxWidth: .infinity)
          }
        }.frame(height: 100)
        let otDays = list.reduce(0) { $0 + hqnNum($1, "otDays") }
        let otDay = list.reduce(0) { $0 + hqnNum($1, "otDayHours") }
        let otNight = list.reduce(0) { $0 + hqnNum($1, "otNightHours") }
        let otHours = list.reduce(0) { $0 + hqnNum($1, "otHours") }
        if otDays > 0 { xzbSmall("年加班工日 \(hqnTrimNum(otDays)) 天") }
        if otDay > 0 { xzbSmall("年白天加班 \(hqnTrimNum(otDay)) 小时") }
        if otNight > 0 { xzbSmall("年夜间加班 \(hqnTrimNum(otNight)) 小时") }
        if otDay > 0 || otNight > 0 { xzbSmall("年加班工时合计（白天+夜间）\(hqnTrimNum(otDay + otNight)) 小时") }
        if otHours > 0 { xzbSmall("年加班总时长（旧版）\(hqnTrimNum(otHours)) 小时") }
        xzbSmall("年加班工资合计 \(money(list.reduce(0) { $0 + XZBLogic.otPay($1) })) · 年绩效工资合计 \(money(list.reduce(0) { $0 + hqnNum($1, "bonus") }))")
      }
    }
  }

  /// 自动试算：基本工资额按出勤折算、加班额、绩效额；手填覆盖过的项不动（照安卓 autoCalc）
  private func wageAutoCalc() {
    wAutoFilling = true
    defer { wAutoFilling = false }
    if !wBaseManual {
      let sal = Double(wBaseSalary) ?? 0
      let full = Double(wFullDays) ?? 0, attend = Double(wAttendDays) ?? 0
      if sal > 0 {
        let v = (full > 0 && attend > 0) ? sal * attend / full : sal
        wBase = hqnMoney(v)
      }
    }
    if !wOtManual {
      let d = Double(wOtDays) ?? 0, day = Double(wOtDay) ?? 0, n = Double(wOtNight) ?? 0
      if d > 0 || day > 0 || n > 0 { wOtPay = hqnMoney(wageOtCalc) }
    }
    if !wPerfManual {
      let sc = Double(wPerfScore) ?? 0
      if sc > 0 {
        let unit = Double(wPerfUnit) ?? 0
        wBonus = hqnMoney(XZBLogic.calcPerf(score: sc, unit: unit > 0 ? unit : 2000))
      }
    }
  }

  // MARK: 债务子页（我的-债务应收应付）
  private var debtPage: some View {
    let recvLeft = debts.filter { hqnStr($0, "type") == "receivable" && !hqnBool($0, "closed") }
      .reduce(0) { $0 + hqnNum($1, "amount") - hqnNum($1, "repaid") }
    let payLeft = debts.filter { hqnStr($0, "type") == "payable" && !hqnBool($0, "closed") }
      .reduce(0) { $0 + hqnNum($1, "amount") - hqnNum($1, "repaid") }
    let shownDebts = debts.filter { debtFilter == "all" || hqnStr($0, "type") == debtFilter }
      .sorted { hqnNum($0, "createdAt") > hqnNum($1, "createdAt") }
    return LazyVStack(alignment: .leading, spacing: 14) {
      XZBCard {
        HStack {
          XZBTitle(t: "🤝 债务应收应付")
          Spacer()
          XZBBtn(title: "＋ 记一笔") { openNewDebt() }
        }
        HStack(spacing: 18) {
          VStack(alignment: .leading, spacing: 2) {
            xzbSmall("应收未收"); Text(money(recvLeft)).foregroundColor(XZBStyle.green)
              .font(.system(size: 16 * HQ_FS(), weight: .bold))
          }
          VStack(alignment: .leading, spacing: 2) {
            xzbSmall("应付未付"); Text(money(payLeft)).foregroundColor(XZBStyle.red)
              .font(.system(size: 16 * HQ_FS(), weight: .bold))
          }
          VStack(alignment: .leading, spacing: 2) {
            xzbSmall("净额"); Text(money(recvLeft - payLeft)).foregroundColor(XZBStyle.blue)
              .font(.system(size: 16 * HQ_FS(), weight: .bold))
          }
          Spacer()
        }
        Picker("筛选", selection: $debtFilter) {
          Text("全部").tag("all"); Text("应收").tag("receivable"); Text("应付").tag("payable")
        }.pickerStyle(.segmented)
        if shownDebts.isEmpty {
          xzbSmall("暂无债务。借出/借入都记在这里，借条照片可当场拍。")
          XZBBtn(title: "＋ 记一笔债务", filled: false) { openNewDebt() }
        } else {
          LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(hqnItems(shownDebts)) { item in debtRow(item.d) }
          }
        }
      }
    }
  }

  private func debtRow(_ d: [String: Any]) -> some View {
    let did = Int(hqnNum(d, "id"))
    let left = hqnNum(d, "amount") - hqnNum(d, "repaid")
    let photoCount = photosOf(kind: "debt", refId: did).count
    let history = repayments.filter { Int(hqnNum($0, "debtId")) == did }
      .sorted { hqnStr($0, "date") > hqnStr($1, "date") }
    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        Button { openEditDebt(d) } label: {
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
              Text((hqnStr(d, "type") == "receivable" ? "应收 · " : "应付 · ")
                + hqnStr(d, "party")
                + (photoCount > 0 ? " 📷\(photoCount)" : ""))
                .font(.system(size: 14 * HQ_FS(), weight: .semibold))
                .foregroundColor(hqnStr(d, "type") == "receivable"
                  ? XZBStyle.green : XZBStyle.red)
              Text(hqnBool(d, "closed") ? "已结清"
                : (!hqnStr(d, "dueDate").isEmpty && hqnStr(d, "dueDate") < hqnToday()
                   ? "已逾期" : "进行中"))
                .font(.system(size: 10 * HQ_FS(), weight: .bold)).foregroundColor(.white)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(hqnBool(d, "closed") ? XZBStyle.sub
                  : (!hqnStr(d, "dueDate").isEmpty && hqnStr(d, "dueDate") < hqnToday()
                     ? XZBStyle.red : XZBStyle.orange))
                .cornerRadius(6)
            }
            xzbSmall("总额 \(money(hqnNum(d, "amount"))) · 已还 \(money(hqnNum(d, "repaid"))) · 剩 \(money(left))"
              + (hqnStr(d, "startDate").isEmpty ? "" : " · 起 " + hqnStr(d, "startDate"))
              + (hqnStr(d, "dueDate").isEmpty ? "" : " · 到期 " + hqnStr(d, "dueDate"))
              + (hqnStr(d, "note").isEmpty ? "" : " · " + hqnStr(d, "note")) + " · 点按编辑")
          }
        }
        Spacer()
        if !hqnBool(d, "closed") {
          XZBBtn(title: "还款", filled: false) {
            repayDebtId = did; repayAmount = ""; repayNote = ""; sheetError = ""
            showRepaySheet = true
          }
          XZBBtn(title: "结清", filled: false) {
            askDelete(kind: "closeDebt", id: did, label: "确认结清？",
                      extra: "把「\(hqnStr(d, "party"))」剩余 \(money(left)) 标为已还清。")
          }
        }
        Button { detailDebtId = detailDebtId == did ? 0 : did } label: {
          Image(systemName: detailDebtId == did ? "chevron.up" : "chevron.down")
            .foregroundColor(XZBStyle.blue)
        }
        Button {
          askDelete(kind: "debt", id: did, label: "删除这条债务？",
                    extra: "「\(hqnStr(d, "party"))」总额 \(money(hqnNum(d, "amount"))) 及还款历史、借条照片一并删除，不可恢复。")
        } label: {
          Image(systemName: "trash").foregroundColor(XZBStyle.red.opacity(0.85))
        }
      }
      if detailDebtId == did {
        photoStrip(kind: "debt", refId: did)
        if history.isEmpty {
          xzbSmall("暂无还款历史")
        } else {
          xzbSmall("还款历史（\(history.count) 次）")
          LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(hqnItems(history)) { item in
              HStack(spacing: 8) {
                xzbSmall("\(hqnStr(item.d, "date")) 还 \(money(hqnNum(item.d, "amount")))"
                  + (hqnStr(item.d, "note").isEmpty ? "" : " · " + hqnStr(item.d, "note")))
                Spacer()
                Button {
                  askDelete(kind: "repayment", id: Int(hqnNum(item.d, "id")),
                            label: "删除这条还款？",
                            extra: "删除后剩余待还金额会相应增加。")
                } label: {
                  Image(systemName: "trash").font(.system(size: 12 * HQ_FS()))
                    .foregroundColor(.red.opacity(0.8))
                }
              }
            }
          }
        }
      }
      Divider().background(XZBStyle.line)
    }
  }

  /// 照片条：缩略图点开大图、可删、相册/相机追加
  private func photoStrip(kind: String, refId: Int, inSheet: Bool = false) -> some View {
    let photos = photosOf(kind: kind, refId: refId)
    return VStack(alignment: .leading, spacing: 6) {
      if !photos.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            ForEach(hqnItems(photos)) { item in
              VStack(spacing: 3) {
                Button {
                  if inSheet { viewingPhotoInSheet = hqnStr(item.d, "file") }
                  else { viewingPhotoFile = hqnStr(item.d, "file") }
                } label: {
                  if let img = XZBPhotoStore.image(file: hqnStr(item.d, "file")) {
                    Image(uiImage: img).resizable().scaledToFill()
                      .frame(width: 64, height: 64).clipped().cornerRadius(8)
                  } else {
                    RoundedRectangle(cornerRadius: 8).fill(XZBStyle.field)
                      .frame(width: 64, height: 64)
                      .overlay(Text("图丢").font(.system(size: 11 * HQ_FS()))
                        .foregroundColor(XZBStyle.text.opacity(0.6)))
                  }
                }
                Button("删除") {
                  deleteExtraKind = kind
                  deleteFile = hqnStr(item.d, "file")
                  if inSheet {
                    photoDeleteInSheet = true  // sheet 内确认，根 alert 在 sheet 下看不见
                  } else {
                    askDelete(kind: "photo", id: 0, label: "删除这张照片？",
                              extra: "删除后备份里也不再有这张照片。")
                  }
                }
                  .font(.system(size: 11 * HQ_FS())).foregroundColor(.red.opacity(0.85))
              }
            }
          }
        }
      }
      HStack(spacing: 10) {
        PhotosPicker(selection: $photoPick, matching: .images) {
          Text("🖼 相册加照片").font(.system(size: 12 * HQ_FS(), weight: .semibold))
            .foregroundColor(XZBStyle.blue)
        }
        .simultaneousGesture(TapGesture().onEnded {
          photoTargetKind = kind; photoTargetId = refId
        })
        Button("📷 拍照") {
          photoTargetKind = kind; photoTargetId = refId
          if inSheet { showCameraInSheet = true } else { showCamera = true }
        }.font(.system(size: 12 * HQ_FS(), weight: .semibold)).foregroundColor(XZBStyle.blue)
      }
    }
  }


  /// 新增债务/人情当场加照片：先落盘暂存，保存时挂到新记录，取消则删文件
  private var pendingPhotoStrip: some View {
    VStack(alignment: .leading, spacing: 6) {
      if !pendingPhotoFiles.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            ForEach(pendingPhotoFiles, id: \.self) { file in
              VStack(spacing: 3) {
                if let img = XZBPhotoStore.image(file: file) {
                  Image(uiImage: img).resizable().scaledToFill()
                    .frame(width: 64, height: 64).clipped().cornerRadius(8)
                }
                Button("删除") {
                  XZBPhotoStore.remove(file: file)
                  pendingPhotoFiles.removeAll { $0 == file }
                }.font(.system(size: 11 * HQ_FS())).foregroundColor(XZBStyle.red)
              }
            }
          }
        }
      }
      HStack(spacing: 14) {
        PhotosPicker(selection: $photoPick, matching: .images) {
          Text("🖼 相册加照片").font(.system(size: 12 * HQ_FS(), weight: .semibold))
            .foregroundColor(XZBStyle.blue)
        }
        .simultaneousGesture(TapGesture().onEnded {
          photoTargetKind = "pending"; photoTargetId = -1
        })
        Button("📷 拍照") {
          photoTargetKind = "pending"; photoTargetId = -1; showCameraInSheet = true
        }.font(.system(size: 12 * HQ_FS(), weight: .semibold)).foregroundColor(XZBStyle.blue)
      }
    }
  }

  private var giftCard: some View {
    let kw = giftKw.trimmingCharacters(in: .whitespaces)
    var shown = gifts.filter { giftFilter == "all" || hqnStr($0, "type") == giftFilter }
    if !kw.isEmpty {
      shown = shown.filter {
        hqnStr($0, "name").localizedCaseInsensitiveContains(kw)
          || hqnStr($0, "note").localizedCaseInsensitiveContains(kw)
          || hqnStr($0, "reason").localizedCaseInsensitiveContains(kw)
          || hqnStr($0, "relation").localizedCaseInsensitiveContains(kw)
      }
    }
    shown.sort { hqnStr($0, "day") > hqnStr($1, "day") }
    let inSum = shown.filter { hqnStr($0, "type") == "gift_in" }.reduce(0) { $0 + hqnNum($1, "amount") }
    let outSum = shown.filter { hqnStr($0, "type") == "gift_out" }.reduce(0) { $0 + hqnNum($1, "amount") }
    return XZBCard {
      HStack {
        XZBTitle(t: "🧧 人情记账")
        Spacer()
        XZBBtn(title: "＋ 新增") { openNewGift() }
      }
      HStack(spacing: 0) {
        ForEach(Array([("首页", "house.fill"), ("统计", "chart.bar.fill"),
                       ("联系人", "person.2.fill"), ("设置", "gearshape.fill")].enumerated()),
                id: \.offset) { pair in
          Button { giftSubTab = pair.offset } label: {
            VStack(spacing: 2) {
              Image(systemName: pair.element.1).font(.system(size: 17))
              Text(pair.element.0).font(.system(size: 11 * HQ_FS(),
                weight: giftSubTab == pair.offset ? .bold : .regular))
            }
            .foregroundColor(giftSubTab == pair.offset ? XZBStyle.blue : XZBStyle.sub)
            .frame(maxWidth: .infinity).padding(.vertical, 7)
            .background(giftSubTab == pair.offset ? XZBStyle.blue.opacity(0.10) : XZBStyle.field)
          }
        }
      }.cornerRadius(12).clipped()
      if giftSubTab == 1 {
        giftStats
      } else if giftSubTab == 2 {
        giftContacts
      } else if giftSubTab == 3 {
        giftSettings
      } else {
        Picker("筛选", selection: $giftFilter) {
          Text("全部").tag("all"); Text("收礼").tag("gift_in"); Text("送礼").tag("gift_out")
        }.pickerStyle(.segmented)
        TextField("🔍 输入名字、备注、事由、关系搜索", text: $giftKw)
          .font(.system(size: 14 * HQ_FS())).foregroundColor(XZBStyle.text)
          .padding(10).background(XZBStyle.field).cornerRadius(10)
          .autocorrectionDisabled(true)
        xzbSmall("收礼 \(money(inSum)) · 送礼 \(money(outSum)) · 净 \(money(inSum - outSum))（当前筛选）")
        if shown.isEmpty {
          xzbSmall("暂无人情记录。婚礼满月随礼、收到红包都记这里，往来对账会自动按人合并。")
          XZBBtn(title: "＋ 新增人情", filled: false) { openNewGift() }
        } else {
          ForEach(Array(Set(shown.map { String(hqnStr($0, "day").prefix(4)) })).sorted(by: >),
                  id: \.self) { year in
            let yearGifts = shown.filter { hqnStr($0, "day").hasPrefix(year) }
            let yIn = yearGifts.filter { hqnStr($0, "type") == "gift_in" }
              .reduce(0) { $0 + hqnNum($1, "amount") }
            let yOut = yearGifts.filter { hqnStr($0, "type") == "gift_out" }
              .reduce(0) { $0 + hqnNum($1, "amount") }
            Text("\(year) 年 · 收 \(money(yIn)) · 送 \(money(yOut))")
              .font(.system(size: 13 * HQ_FS(), weight: .bold)).foregroundColor(XZBStyle.blue)
            LazyVStack(alignment: .leading, spacing: 10) {
              ForEach(hqnItems(yearGifts)) { item in giftRow(item.d) }
            }
          }
        }
      }
    }
  }

  private func giftRow(_ g: [String: Any]) -> some View {
    let gid = Int(hqnNum(g, "id"))
    let photoCount = photosOf(kind: "gift", refId: gid).count
    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        Text(hqnStr(g, "type") == "gift_in" ? "收" : "送")
          .font(.system(size: 15, weight: .bold)).foregroundColor(.white)
          .frame(width: 38, height: 38)
          .background(hqnStr(g, "type") == "gift_in" ? XZBStyle.green : XZBStyle.red)
          .clipShape(Circle())
        Button { openEditGift(g) } label: {
          VStack(alignment: .leading, spacing: 2) {
            Text(hqnStr(g, "name")
              + (photoCount > 0 ? " 📷\(photoCount)" : ""))
              .font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(XZBStyle.text)
            xzbSmall([hqnStr(g, "day"), hqnStr(g, "reason"), hqnStr(g, "relation"),
                      hqnStr(g, "note"), "点按编辑"]
              .filter { !$0.isEmpty }.joined(separator: " · "))
          }
        }
        Spacer()
        Text(money(hqnNum(g, "amount")))
          .font(.system(size: 15 * HQ_FS(), weight: .bold))
          .foregroundColor(hqnStr(g, "type") == "gift_in" ? XZBStyle.green : XZBStyle.red)
        Button { detailDebtId = detailDebtId == -gid ? 0 : -gid } label: {
          Image(systemName: "photo").foregroundColor(XZBStyle.blue)
        }
        Button {
          askDelete(kind: "gift", id: gid, label: "删除这条人情？",
                    extra: "「\(hqnStr(g, "name"))」\(money(hqnNum(g, "amount"))) 及凭证照片一并删除，不可恢复。")
        } label: {
          Image(systemName: "trash").foregroundColor(XZBStyle.red.opacity(0.85))
        }
      }
      if detailDebtId == -gid {
        photoStrip(kind: "gift", refId: gid)
      }
      Divider().background(XZBStyle.line)
    }
  }

  private var giftStats: some View {
    let years = Array(Set(gifts.map { String(hqnStr($0, "day").prefix(4)) })).sorted(by: >)
    return VStack(alignment: .leading, spacing: 8) {
      if years.isEmpty { xzbSmall("暂无数据") }
      ForEach(years, id: \.self) { year in
        let yg = gifts.filter { hqnStr($0, "day").hasPrefix(year) }
        let yIn = yg.filter { hqnStr($0, "type") == "gift_in" }.reduce(0) { $0 + hqnNum($1, "amount") }
        let yOut = yg.filter { hqnStr($0, "type") == "gift_out" }.reduce(0) { $0 + hqnNum($1, "amount") }
        VStack(alignment: .leading, spacing: 3) {
          Text("\(year) 年（\(yg.count) 笔）")
            .font(.system(size: 14 * HQ_FS(), weight: .bold)).foregroundColor(XZBStyle.text)
          xzbSmall("收礼 \(money(yIn)) · 送礼 \(money(yOut)) · 净 \(money(yIn - yOut))")
          GeometryReader { geo in
            HStack(spacing: 2) {
              RoundedRectangle(cornerRadius: 3).fill(XZBStyle.green.opacity(0.85))
                .frame(width: max(2, geo.size.width * CGFloat(yIn / max(yIn + yOut, 1))), height: 8)
              RoundedRectangle(cornerRadius: 3).fill(XZBStyle.red.opacity(0.85))
                .frame(width: max(2, geo.size.width * CGFloat(yOut / max(yIn + yOut, 1))), height: 8)
            }
          }.frame(height: 8)
        }
      }
    }
  }

  private var giftContacts: some View {
    var byName: [(String, Double, Double, Int)] = []
    for g in gifts {
      let name = hqnStr(g, "name").trimmingCharacters(in: .whitespaces)
      if name.isEmpty { continue }
      if let i = byName.firstIndex(where: { $0.0 == name }) {
        if hqnStr(g, "type") == "gift_in" { byName[i].1 += hqnNum(g, "amount") }
        else { byName[i].2 += hqnNum(g, "amount") }
        byName[i].3 += 1
      } else {
        byName.append((name,
                       hqnStr(g, "type") == "gift_in" ? hqnNum(g, "amount") : 0,
                       hqnStr(g, "type") == "gift_out" ? hqnNum(g, "amount") : 0, 1))
      }
    }
    byName.sort { ($0.1 + $0.2) > ($1.1 + $1.2) }
    return LazyVStack(alignment: .leading, spacing: 6) {
      if byName.isEmpty { xzbSmall("还没有联系人，去首页添加一笔人情后这里按人汇总") }
      ForEach(Array(byName.enumerated()), id: \.offset) { pair in
        HStack(spacing: 10) {
          VStack(alignment: .leading, spacing: 2) {
            Text(pair.element.0).font(.system(size: 14 * HQ_FS(), weight: .semibold))
              .foregroundColor(XZBStyle.text)
            xzbSmall("\(pair.element.3) 笔 · 收 \(money(pair.element.1)) · 送 \(money(pair.element.2))")
          }
          Spacer()
          Text(money(pair.element.1 - pair.element.2))
            .font(.system(size: 14 * HQ_FS(), weight: .bold))
            .foregroundColor(pair.element.1 - pair.element.2 >= 0 ? XZBStyle.green : XZBStyle.red)
        }
        Divider().background(XZBStyle.line)
      }
    }
  }

  private var giftSettings: some View {
    VStack(alignment: .leading, spacing: 10) {
      giftOptionEditor(title: "自定义关系", key: "giftRelations")
      giftOptionEditor(title: "自定义事由", key: "giftReasons")
      giftOptionEditor(title: "快捷金额", key: "giftAmounts")
      xzbSmall("没自定义时记人情自动带常用事由/关系/金额快捷钮；自定义项随 JSON 备份（prefs 段）导出，安卓端忽略该段不影响主数据互通。")
    }
  }
  private func giftOptionEditor(title: String, key: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.system(size: 13 * HQ_FS(), weight: .bold)).foregroundColor(XZBStyle.text)
      let items = prefList(key)
      if items.isEmpty { xzbSmall("暂无，添加后记人情时可点选") }
      ForEach(items, id: \.self) { item in
        HStack {
          Text(item).font(.system(size: 13 * HQ_FS())).foregroundColor(XZBStyle.text)
          Spacer()
          Button("删除") { removeGiftOption(key: key, value: item) }
            .font(.system(size: 12 * HQ_FS())).foregroundColor(XZBStyle.red.opacity(0.85))
        }
      }
      HStack(spacing: 8) {
        TextField("新增\(title)", text: Binding(
          get: { giftOptionTexts[key] ?? "" },
          set: { giftOptionTexts[key] = $0 }))
          .font(.system(size: 13 * HQ_FS())).foregroundColor(XZBStyle.text)
          .padding(8).background(XZBStyle.field).cornerRadius(9)
        XZBBtn(title: "添加", filled: false) { addGiftOption(key: key) }
      }
    }
  }

  /// 往来对账：搜索姓名 + 四项汇总 + 按人卡四列；同名归一（去首尾/合并空格）防拆行
  private var combinedCard: some View {
    struct Contact { var recv = 0.0; var pay = 0.0; var giftIn = 0.0; var giftOut = 0.0; var count = 0 }
    func normName(_ raw: String) -> String {
      raw.trimmingCharacters(in: .whitespaces)
        .components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        .joined(separator: " ")
    }
    var map: [String: Contact] = [:]
    for d in debts {
      let name = normName(hqnStr(d, "party"))
      if name.isEmpty { continue }
      var c = map[name] ?? Contact()
      let remain = hqnNum(d, "amount") - hqnNum(d, "repaid")
      if hqnStr(d, "type") == "receivable" { c.recv += remain } else { c.pay += remain }
      c.count += 1
      map[name] = c
    }
    for g in gifts {
      let name = normName(hqnStr(g, "name"))
      if name.isEmpty { continue }
      var c = map[name] ?? Contact()
      if hqnStr(g, "type") == "gift_in" { c.giftIn += hqnNum(g, "amount") }
      else { c.giftOut += hqnNum(g, "amount") }
      c.count += 1
      map[name] = c
    }
    let kw = combinedKw.trimmingCharacters(in: .whitespaces)
    let list = map.filter { kw.isEmpty || $0.key.localizedCaseInsensitiveContains(kw) }
      .sorted { abs($0.value.recv + $0.value.giftIn - $0.value.pay - $0.value.giftOut)
        > abs($1.value.recv + $1.value.giftIn - $1.value.pay - $1.value.giftOut) }
    let tRecv = list.reduce(0) { $0 + $1.value.recv }
    let tPay = list.reduce(0) { $0 + $1.value.pay }
    let tIn = list.reduce(0) { $0 + $1.value.giftIn }
    let tOut = list.reduce(0) { $0 + $1.value.giftOut }
    return XZBCard {
      XZBTitle(t: "🧾 往来对账")
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").foregroundColor(XZBStyle.sub)
        TextField("搜索姓名", text: $combinedKw)
          .font(.system(size: 14 * HQ_FS())).foregroundColor(XZBStyle.text)
          .autocorrectionDisabled(true)
        if !combinedKw.isEmpty {
          Button { combinedKw = "" } label: {
            Image(systemName: "xmark.circle.fill").foregroundColor(XZBStyle.sub)
          }
        }
      }.padding(10).background(XZBStyle.field).cornerRadius(10)
      HStack(spacing: 0) {
        ForEach(Array([("应收未收", tRecv, XZBStyle.green), ("应付未付", tPay, XZBStyle.red),
                       ("收礼", tIn, XZBStyle.green), ("送礼", tOut, XZBStyle.red)].enumerated()),
                id: \.offset) { pair in
          VStack(spacing: 2) {
            xzbSmall(pair.element.0)
            Text(money(pair.element.1))
              .font(.system(size: 14 * HQ_FS(), weight: .bold))
              .foregroundColor(pair.element.2)
          }.frame(maxWidth: .infinity)
        }
      }
      if list.isEmpty {
        xzbSmall(kw.isEmpty ? "还没有债务或人情记录，先去记一笔再来对账"
                  : "没搜到「\(kw)」，换个名字试试")
      } else {
        LazyVStack(alignment: .leading, spacing: 10) {
          ForEach(Array(list.enumerated()), id: \.offset) { pair in
            let c = pair.element.value
            let net = c.recv + c.giftIn - c.pay - c.giftOut
            VStack(alignment: .leading, spacing: 4) {
              HStack {
                Text(pair.element.key).font(.system(size: 14 * HQ_FS(), weight: .semibold))
                  .foregroundColor(XZBStyle.text)
                xzbSmall("\(c.count) 笔")
                Spacer()
                Text("净额 " + (net >= 0 ? "+" : "") + money(net))
                  .font(.system(size: 14 * HQ_FS(), weight: .bold))
                  .foregroundColor(net >= 0 ? XZBStyle.green : XZBStyle.red)
              }
              HStack(spacing: 0) {
                ForEach(Array([("应收", c.recv), ("应付", c.pay),
                               ("收礼", c.giftIn), ("送礼", c.giftOut)].enumerated()),
                        id: \.offset) { col in
                  VStack(spacing: 1) {
                    xzbSmall(col.element.0)
                    Text(money(col.element.1))
                      .font(.system(size: 12 * HQ_FS(), weight: .semibold))
                      .foregroundColor(XZBStyle.text)
                  }.frame(maxWidth: .infinity)
                }
              }
            }
            Divider().background(XZBStyle.line)
          }
        }
        xzbSmall("净额 = 应收未收 + 收礼 − 应付未付 − 送礼；同名（去空格后相同）自动合并一行")
      }
    }
  }

  // MARK: 我的（菜单顺序照安卓）+ 子页
  private var mySubTitle: String {
    switch mySub {
    case "ledgers": return "多账本"
    case "recurrence": return "定时记账"
    case "reminder": return "记账提醒"
    case "budget": return "预算设置"
    case "debts": return "债务应收应付"
    case "gifts": return "人情记账"
    case "combined": return "往来对账"
    case "categories": return "分类管理"
    case "wageSettings": return "工资设置"
    case "privacy": return "隐私密码"
    case "backup": return "数据备份导出恢复"
    case "wageStats": return "工资年度统计"
    case "about": return "关于我们"
    case "calendar": return "日历视图"
    default: return "我的"
    }
  }
  private var myPage: some View {
    LazyVStack(alignment: .leading, spacing: 14) {
      if !mySub.isEmpty {
        Button { mySub = "" } label: {
          HStack(spacing: 4) {
            Image(systemName: "chevron.left")
            Text("返回我的").font(.system(size: 14 * HQ_FS(), weight: .semibold))
          }.foregroundColor(XZBStyle.blue)
        }
      }
      switch mySub {
      case "ledgers": ledgersCard
      case "recurrence": recurrenceCard
      case "reminder": reminderCard
      case "budget": budgetCard
      case "debts": debtPage
      case "gifts": giftCard
      case "combined": combinedCard
      case "categories": categoriesCard
      case "wageSettings": wageSettingsCard
      case "privacy": privacyCard
      case "backup": backupCard
      case "wageStats": wageStatsCard
      case "about": aboutCard
      case "calendar": calendarPage
      default: myMenu
      }
    }
  }
  private func menuRow(icon: String, title: String, sub: String = "",
                       action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        Image(systemName: icon).foregroundColor(XZBStyle.blue)
          .frame(width: 30, height: 30).background(XZBStyle.blue.opacity(0.10))
          .cornerRadius(8)
        VStack(alignment: .leading, spacing: 1) {
          Text(title).font(.system(size: 15 * HQ_FS())).foregroundColor(XZBStyle.text)
          if !sub.isEmpty { xzbSmall(sub) }
        }
        Spacer()
        Image(systemName: "chevron.right").foregroundColor(XZBStyle.sub)
          .font(.system(size: 12))
      }.padding(.vertical, 4).contentShape(Rectangle())
    }
  }
  private var myMenu: some View {
    XZBCard {
      menuRow(icon: "books.vertical.fill", title: "多账本",
              sub: "当前：\(currentLedgerId == 0 ? "全部账本" : ledgerName(currentLedgerId))") { mySub = "ledgers" }
      Divider().background(XZBStyle.line)
      menuRow(icon: "clock.arrow.circlepath", title: "定时记账") { mySub = "recurrence" }
      Divider().background(XZBStyle.line)
      menuRow(icon: "bell.fill", title: "记账提醒",
              sub: reminderOn ? "每天 \(String(format: "%02d:%02d", reminderHour, reminderMin))" : "未开启") { mySub = "reminder" }
      Divider().background(XZBStyle.line)
      menuRow(icon: "chart.bar.doc.horizontal", title: "预算设置") { mySub = "budget" }
      Divider().background(XZBStyle.line)
      menuRow(icon: "arrow.left.arrow.right.circle.fill", title: "债务应收应付") { mySub = "debts" }
      Divider().background(XZBStyle.line)
      menuRow(icon: "envelope.fill", title: "人情记账") { mySub = "gifts" }
      Divider().background(XZBStyle.line)
      menuRow(icon: "doc.text.magnifyingglass", title: "往来对账") { mySub = "combined" }
      Divider().background(XZBStyle.line)
      menuRow(icon: "tag.fill", title: "分类管理") { mySub = "categories" }
      Divider().background(XZBStyle.line)
      menuRow(icon: "banknote.fill", title: "工资设置") { mySub = "wageSettings" }
      Divider().background(XZBStyle.line)
      menuRow(icon: "lock.shield.fill", title: "隐私密码",
              sub: pinSet ? "已开启\(faceIdOn ? " · Face ID 开" : "")" : "未开启") { mySub = "privacy" }
      Divider().background(XZBStyle.line)
      menuRow(icon: "externaldrive.fill.badge.timemachine", title: "数据备份导出恢复") { mySub = "backup" }
      Divider().background(XZBStyle.line)
      menuRow(icon: "chart.bar.fill", title: "工资年度统计") { mySub = "wageStats" }
      Divider().background(XZBStyle.line)
      menuRow(icon: "calendar", title: "日历视图") { mySub = "calendar" }
      Divider().background(XZBStyle.line)
      menuRow(icon: "info.circle.fill", title: "关于我们") { mySub = "about" }
      Divider().background(XZBStyle.line)
      menuRow(icon: "arrow.triangle.2.circlepath", title: "检查新版本",
              sub: updateMsg) { Task { await checkUpdate() } }
      Divider().background(XZBStyle.line)
      HStack(spacing: 12) {
        Image(systemName: "book.closed.fill").foregroundColor(XZBStyle.blue)
          .frame(width: 30, height: 30).background(XZBStyle.blue.opacity(0.10)).cornerRadius(8)
        VStack(alignment: .leading, spacing: 1) {
          Text("大明小账本 v\(XZB_VERSION)").font(.system(size: 15 * HQ_FS(), weight: .semibold))
            .foregroundColor(XZBStyle.text)
          xzbSmall("账本 \(ledgers.count) 个 · 明细 \(records.count) 笔 · 工资 \(months.count) 个月 · 债务 \(debts.count) 条 · 人情 \(gifts.count) 条")
        }
        Spacer()
      }.padding(.vertical, 4)
    }
  }

  private var categoriesCard: some View {
    XZBCard {
      XZBTitle(t: "🏷 分类管理")
      XZBDuoToggle(options: [("支出分类", "out", XZBStyle.red), ("收入分类", "in", XZBStyle.green)],
                   sel: $newCategoryType)
      ForEach(hqnItems(categories.filter { hqnStr($0, "type") == newCategoryType })) { item in
        HStack(spacing: 10) {
          XZBCatBadge(name: hqnStr(item.d, "name"), size: 32)
          Text(hqnStr(item.d, "name")).font(.system(size: 14 * HQ_FS())).foregroundColor(XZBStyle.text)
          Spacer()
          Button("删除") {
            askDelete(kind: "category", id: Int(hqnNum(item.d, "id")),
                      label: "删除分类「\(hqnStr(item.d, "name"))」？",
                      extra: "已有账单保留原分类名，不会删账。")
          }.font(.system(size: 12 * HQ_FS())).foregroundColor(XZBStyle.red)
        }
        Divider().background(XZBStyle.line)
      }
      HStack(spacing: 8) {
        TextField("新分类名", text: $newCategoryName)
          .font(.system(size: 14 * HQ_FS())).foregroundColor(XZBStyle.text)
          .padding(9).background(XZBStyle.field).cornerRadius(10)
        XZBBtn(title: "新增分类", filled: false) { addCategory() }
      }
      xzbSmall("删分类不删已有账单（账单保留原分类名）")
    }
  }

  private var ledgersCard: some View {
    XZBCard {
      XZBTitle(t: "📒 多账本")
      xzbSmall("点「使用」把账本设为当前使用，明细/图表默认看它；记一笔也默认记进当前账本。")
      ForEach(hqnItems(ledgers)) { item in
        let lid = Int(hqnNum(item.d, "id"))
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 8) {
            Image(systemName: lid == currentLedgerId ? "checkmark.circle.fill" : "book.closed")
              .foregroundColor(lid == currentLedgerId ? XZBStyle.green : XZBStyle.sub)
            VStack(alignment: .leading, spacing: 1) {
              Text(hqnStr(item.d, "name") + (lid == currentLedgerId ? "（当前）" : ""))
                .font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(XZBStyle.text)
              xzbSmall("\(records.filter { Int(hqnNum($0, "ledgerId")) == lid }.count) 笔")
            }
            Spacer()
            if lid != currentLedgerId {
              XZBBtn(title: "使用", filled: false) {
                currentLedgerId = lid; ledgerFilter = lid
                msg = "✅ 当前账本已切到「\(hqnStr(item.d, "name"))」"
              }
            }
            Button("重命名") { renameLedgerId = lid; renameLedgerText = hqnStr(item.d, "name") }
              .font(.system(size: 12 * HQ_FS())).foregroundColor(XZBStyle.blue)
            if ledgers.count > 1 {
              Button("删除") {
                askDelete(kind: "ledger", id: lid,
                          label: "删除账本「\(hqnStr(item.d, "name"))」？",
                          extra: "其账单/人情/预算/定时记账并入另一个账本，不丢数据。")
              }.font(.system(size: 12 * HQ_FS())).foregroundColor(XZBStyle.red)
            }
          }
          if renameLedgerId == lid {
            HStack(spacing: 8) {
              TextField("账本名", text: $renameLedgerText)
                .font(.system(size: 14 * HQ_FS())).foregroundColor(XZBStyle.text)
                .padding(9).background(XZBStyle.field).cornerRadius(10)
              XZBBtn(title: "保存", filled: false) { renameLedger(lid) }
            }
          }
        }
        Divider().background(XZBStyle.line)
      }
      HStack(spacing: 8) {
        TextField("新账本名", text: $newLedgerName)
          .font(.system(size: 14 * HQ_FS())).foregroundColor(XZBStyle.text)
          .padding(9).background(XZBStyle.field).cornerRadius(10)
        XZBBtn(title: "新建账本", filled: false) { addLedger() }
      }
      xzbSmall("删账本时其账单/人情/预算/定时记账并入默认账本，不丢数据")
    }
  }

  private var budgetCard: some View {
    XZBCard {
      XZBTitle(t: "🎯 预算设置")
      monthSwitcher($month)
      ForEach(hqnItems(ledgers)) { item in
        let lid = Int(hqnNum(item.d, "id"))
        let key = "\(month)-\(lid)"
        let budgetAmt = budgets.first {
          Int(hqnNum($0, "ledgerId")) == lid && hqnStr($0, "yearMonth") == month
        }.map { hqnNum($0, "amount") } ?? 0
        let spent = records.filter {
          Int(hqnNum($0, "ledgerId")) == lid && hqnStr($0, "day").hasPrefix(month)
            && hqnStr($0, "type") == "out"
        }.reduce(0) { $0 + hqnNum($1, "amount") }
        VStack(alignment: .leading, spacing: 5) {
          Text(hqnStr(item.d, "name")).font(.system(size: 14 * HQ_FS(), weight: .semibold))
            .foregroundColor(XZBStyle.text)
          xzbSmall(budgetAmt > 0
            ? "\(month) 预算 \(money(budgetAmt)) · 已支 \(money(spent))"
              + (spent > budgetAmt ? " · ⚠️ 已超支 \(money(spent - budgetAmt))"
                 : " · 还剩 \(money(budgetAmt - spent))")
            : "\(month) 未设置预算 · 本月已支 \(money(spent))")
          if budgetAmt > 0 {
            GeometryReader { geo in
              ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4).fill(XZBStyle.field).frame(height: 8)
                RoundedRectangle(cornerRadius: 4)
                  .fill(spent > budgetAmt ? XZBStyle.red : XZBStyle.blue)
                  .frame(width: geo.size.width * CGFloat(min(1, spent / budgetAmt)), height: 8)
              }
            }.frame(height: 8)
          }
          HStack(spacing: 8) {
            TextField("预算金额", text: Binding(
              get: { budgetTexts[key] ?? "" },
              set: { budgetTexts[key] = $0 }))
              .font(.system(size: 13 * HQ_FS())).foregroundColor(XZBStyle.text)
              .padding(8).background(XZBStyle.field).cornerRadius(9)
              .keyboardType(.decimalPad)
            XZBBtn(title: "保存预算", filled: false) { saveBudget(ledgerId: lid) }
            if !budgetError.isEmpty {
              Text(budgetError).font(.system(size: 13 * HQ_FS(), weight: .semibold))
                .foregroundColor(.red)
            }
          }
        }
        Divider().background(XZBStyle.line)
      }
      xzbSmall("预算按账本按月设置，输入框按月份分开记，切月不会把上月数字存错月。")
    }
  }

  private var recurrenceCard: some View {
    XZBCard {
      HStack {
        XZBTitle(t: "⏱ 定时记账（每月固定收支）")
        Spacer()
        XZBBtn(title: "＋ 新增", filled: false) { openNewRecurrence() }
      }
      if recurrences.isEmpty {
        xzbSmall("暂无定时记账，如每月房租/工资可设一条，到期自动入账")
        XZBBtn(title: "＋ 新增定时记账", filled: false) { openNewRecurrence() }
      } else {
        ForEach(hqnItems(recurrences)) { item in
          let rid = Int(hqnNum(item.d, "id"))
          HStack(spacing: 10) {
            XZBCatBadge(name: hqnStr(item.d, "category"), size: 34)
            Button { openEditRecurrence(item.d) } label: {
              VStack(alignment: .leading, spacing: 2) {
                Text((hqnStr(item.d, "type") == "in" ? "收入 · " : "支出 · ")
                  + hqnStr(item.d, "category") + " " + money(hqnNum(item.d, "amount")))
                  .font(.system(size: 14 * HQ_FS(), weight: .semibold))
                  .foregroundColor(hqnStr(item.d, "type") == "in" ? XZBStyle.green : XZBStyle.red)
                xzbSmall("每月 \(Int(hqnNum(item.d, "dayOfMonth"))) 日 · \(ledgerName(Int(hqnNum(item.d, "ledgerId"))))"
                  + (hqnStr(item.d, "note").isEmpty ? "" : " · " + hqnStr(item.d, "note"))
                  + (hqnStr(item.d, "lastMonth").isEmpty ? "" : " · 上次 " + hqnStr(item.d, "lastMonth"))
                  + " · 点按编辑")
              }
            }
            Spacer()
            Toggle("", isOn: Binding(
              get: { hqnBool(item.d, "active") },
              set: { toggleRecurrence(rid, $0) }
            )).labelsHidden().tint(XZBStyle.blue)
            Button {
              askDelete(kind: "recurrence", id: rid, label: "删除这条定时记账？",
                        extra: "已补记入账的账单不受影响。")
            } label: {
              Image(systemName: "trash").foregroundColor(XZBStyle.red.opacity(0.85))
            }
          }
          Divider().background(XZBStyle.line)
        }
      }
      xzbSmall("进小账本、回前台、保存定时记账时自动检查补记（含跨月漏记），防重复口径同安卓")
    }
  }

  private var reminderCard: some View {
    XZBCard {
      XZBTitle(t: "🔔 每日记账提醒")
      Toggle("开启每日提醒", isOn: $reminderOn).tint(XZBStyle.blue)
        .font(.system(size: 14 * HQ_FS())).foregroundColor(XZBStyle.text)
        .onChange(of: reminderOn) { _ in scheduleDailyReminder() }
      HStack(spacing: 10) {
        Stepper("时 \(reminderHour)", value: $reminderHour, in: 0...23)
          .font(.system(size: 13 * HQ_FS())).foregroundColor(XZBStyle.text)
          .onChange(of: reminderHour) { _ in scheduleDailyReminder() }
        Stepper("分 \(reminderMin)", value: $reminderMin, in: 0...59, step: 5)
          .font(.system(size: 13 * HQ_FS())).foregroundColor(XZBStyle.text)
          .onChange(of: reminderMin) { _ in scheduleDailyReminder() }
      }
      xzbSmall("本地通知，每天 \(String(format: "%02d:%02d", reminderHour, reminderMin)) 提醒记账")
    }
  }

  private var privacyCard: some View {
    XZBCard {
      XZBTitle(t: "🔐 隐私密码")
      if pinSet {
        xzbSmall("已开启：进小账本要验证，切后台自动上锁并隐藏金额；显示金额、导出备份前也要验证。")
        Toggle("Face ID 解锁", isOn: $faceIdOn).tint(XZBStyle.blue)
          .font(.system(size: 14 * HQ_FS())).foregroundColor(XZBStyle.text)
        HStack(spacing: 10) {
          XZBBtn(title: "修改密码", filled: false) {
            requireAuth(purpose: "changePin") {
              pinPurpose = "setPin"; newPin = ""; newPin2 = ""; sheetError = ""
              showPinSheet = true
            }
          }
          XZBBtn(title: "关闭密码", filled: false, color: XZBStyle.red) {
            pinPurpose = "disablePin"; pinInput = ""; sheetError = ""; showPinSheet = true
          }
          XZBBtn(title: "立即上锁", filled: false) { lockNow() }
        }
      } else {
        xzbSmall("未开启。设置后进小账本、显示金额、导出备份都要验证，可用 Face ID。密码只存本机钥匙串（哈希），不进备份。")
        XZBBtn(title: "设置隐私密码") {
          pinPurpose = "setPin"; newPin = ""; newPin2 = ""; sheetError = ""
          showPinSheet = true
        }
      }
      Toggle("金额隐藏", isOn: Binding(
        get: { hideAmount },
        set: { v in if v { hideAmount = true } else { toggleHideAmount() } }
      )).tint(XZBStyle.blue)
        .font(.system(size: 14 * HQ_FS())).foregroundColor(XZBStyle.text)
      xzbSmall("账本数据文件已设系统文件保护（锁屏后不可读）；金额隐藏与隐私密码联动，显示金额先验证。")
    }
  }

  private var backupCard: some View {
    let autoBackupExists = FileManager.default.fileExists(
      atPath: hqnDocURL("xzb-restore-autobackup.json").path)
    return XZBCard {
      XZBTitle(t: "💾 数据备份导出恢复")
      xzbSmall("数据只存本机。换手机/重装前先导出一份整库备份（含照片）发到邮箱或文件里留存。默认加密备份（PBKDF2+AES-GCM 信封，自设密码）；明文 JSON 与安卓/网页互通但任何人拿到都能读，CSV/Excel/.db 恒为明文，导出前要次级鉴权+明文确认。")
      XZBBtn(title: "🔒 加密整库备份（默认，含照片）") {
        requireAuth(purpose: "export") {
          exportPassword = ""; exportPassword2 = ""; sheetError = ""
          showExportPasswordSheet = true
        }
      }
      HStack(spacing: 10) {
        XZBBtn(title: "明文 JSON（互通安卓/网页）", filled: false) {
          confirmPlainExport("json-plain")
        }
        XZBBtn(title: "导出账单 Excel（明文）", filled: false) {
          confirmPlainExport("excel")
        }
      }
      HStack(spacing: 10) {
        XZBBtn(title: "导出 CSV（明文）", filled: false) { confirmPlainExport("csv") }
        XZBBtn(title: "整库备份 .db（明文）", filled: false) { confirmPlainExport("db") }
      }
      HStack(spacing: 10) {
        XZBBtn(title: "从 CSV 恢复", filled: false) { importerKind = "csv"; showImporter = true }
        Spacer()
      }
      HStack(spacing: 10) {
        XZBBtn(title: "从 JSON 恢复（含照片）", filled: false) {
          importerKind = "json"; showImporter = true
        }
        XZBBtn(title: "从 .db 恢复", filled: false) { importerKind = "db"; showImporter = true }
      }
      if autoBackupExists {
        XZBBtn(title: "恢复上次自动备份", filled: false) { restoreAutoBackup() }
        xzbSmall("上次整库恢复前自动备份的当前库还在本机，点上面可一键恢复回去（恢复前会再自动备份一次）。")
      }
      Divider().background(XZBStyle.line)
      XZBTitle(t: "恢复规则")
      xzbSmall("· CSV 按账本追加：按账本列归入各自账本，没有的账本/分类自动新建，重复账单自动跳过，类型/日期不对的行跳过并报数。")
      xzbSmall("· JSON 整库覆盖（含照片）：恢复前自动备份当前库；备份缺哪段就保留现机哪段，不会残缺文件清空其余数据；照片缺失会报成功/总数。")
      xzbSmall("· .db 整库覆盖（文字数据）：照片文件不在 .db 里，照片要靠 JSON 备份。")
      xzbSmall("· 互通取舍：加密信封只有新版总部能导入（安卓/网页打不开），换来文件丢了也读不了；明文 JSON 包裹格式与安卓/网页同 schema 可互相导入，但未加密。旧明文备份仍可导入，导入时会明示未加密警告。")
      xzbSmall("本地文件 Documents/\(fileName)（已设文件保护），无账号无云同步。")
    }
  }

  private var aboutCard: some View {
    XZBCard {
      XZBTitle(t: "ℹ️ 关于我们")
      xzbSmall("大明小账本：账本 + 记薪 + 多账本，数据只存本机，无账号无云同步。")
      xzbSmall("功能：明细/图表/记一笔（计算器+语音）、工资条试算与年度统计、多账本、定时记账、预算、债务借条照片、人情往来对账、CSV/Excel/JSON/.db 备份恢复、隐私密码 Face ID。")
      xzbSmall("内嵌版对齐安卓 v\(XZB_VERSION)（versionCode \(XZB_VERSION_CODE)）/ 网页 v1.81.1，完整网页版在 zb.vi.gs/app/，网页数据与原生本地数据靠 JSON 搬运互通。")
      if let url = URL(string: "https://dm.vi.gs") {
        Link("大明产品入口 dm.vi.gs ›", destination: url)
          .font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(XZBStyle.blue)
      }
      DMContactSettingsRow { wechat in
        msg = "✅ 微信号已复制：\(wechat)，去微信搜索添加"
      }
      HStack(spacing: 10) {
        XZBBtn(title: checkingUpdate ? "检查中…" : "检查新版本", filled: false) {
          Task { await checkUpdate() }
        }
        if !updateMsg.isEmpty { xzbSmall(updateMsg) }
      }
      xzbSmall("当前版本 v\(XZB_VERSION)")
    }
  }

  /// 检查新版本（zb.vi.gs 公开 version.json，只读）
  private func checkUpdate() async {
    checkingUpdate = true
    defer { checkingUpdate = false }
    guard let url = URL(string: "https://zb.vi.gs/version.json") else { return }
    do {
      var req = URLRequest(url: url)
      req.timeoutInterval = 8
      let (data, _) = try await URLSession.shared.data(for: req)
      guard let obj = try? JSONSerialization.jsonObject(with: data),
            let root = obj as? [String: Any] else { throw URLError(.badServerResponse) }
      let remote = hqnStr(root, "version")
      let remoteCode = Int(hqnNum(root, "versionCode"))
      updateMsg = remoteCode > XZB_VERSION_CODE
        ? "发现新版本 v\(remote)，请更新总部 App"
        : "已是最新 v\(XZB_VERSION)"
      msg = updateMsg
    } catch {
      updateMsg = "检查更新失败（网络），稍后再试"
      msg = updateMsg
    }
  }

  // MARK: 表单 sheets（错误一律 sheet 内显示）
  private var recordSheet: some View {
    let cats = categories.filter { hqnStr($0, "type") == xrType }
    return ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        XZBTitle(t: editingRecordId == 0 ? "记一笔" : "编辑账单")
        XZBErrorBar(text: sheetError)
        // 支出红 / 收入绿（照安卓）
        XZBDuoToggle(options: [("支出", "out", XZBStyle.red), ("收入", "in", XZBStyle.green)],
                     sel: $xrType)
        .onChange(of: xrType) { newType in
          if !categories.contains(where: {
            hqnStr($0, "type") == newType && hqnStr($0, "name") == xrCategory
          }) {
            xrCategory = categories.first { hqnStr($0, "type") == newType }
              .map { hqnStr($0, "name") } ?? "其他"
          }
        }
        // 日期左右切换 + 任选
        HStack(spacing: 10) {
          Button {
            xrDate = Calendar.current.date(byAdding: .day, value: -1, to: xrDate) ?? xrDate
          } label: { Image(systemName: "chevron.left").foregroundColor(XZBStyle.blue) }
          DatePicker("", selection: $xrDate, displayedComponents: .date)
            .labelsHidden().tint(XZBStyle.blue)
          Text(weekdaySuffix(hqnFmtDate(xrDate, "yyyy-MM-dd"))
            .trimmingCharacters(in: .whitespaces))
            .font(.system(size: 13 * HQ_FS())).foregroundColor(XZBStyle.sub)
          Button {
            xrDate = Calendar.current.date(byAdding: .day, value: 1, to: xrDate) ?? xrDate
          } label: { Image(systemName: "chevron.right").foregroundColor(XZBStyle.blue) }
          Spacer()
          Picker("账本", selection: $xrLedgerId) {
            ForEach(hqnItems(ledgers)) { item in
              Text(hqnStr(item.d, "name")).tag(Int(hqnNum(item.d, "id")))
            }
          }.pickerStyle(.menu).tint(XZBStyle.blue)
        }
        // 金额 + 计算器合一（键盘数字 + 算式，= 一步出金额直接保存）
        HStack(spacing: 8) {
          Text("¥").font(.system(size: 20, weight: .bold))
            .foregroundColor(xrType == "out" ? XZBStyle.red : XZBStyle.green)
          TextField("金额（可填算式如 12+8*2）", text: $xrAmount)
            .font(.system(size: 22 * HQ_FS(), weight: .bold)).foregroundColor(XZBStyle.text)
            .keyboardType(.decimalPad).autocorrectionDisabled(true)
          XZBBtn(title: showCalculator ? "收起计算器" : "🧮 计算器", filled: false) {
            showCalculator.toggle()
          }
        }
        .padding(10).background(XZBStyle.field).cornerRadius(12)
        if showCalculator {
          let keys = ["7", "8", "9", "/", "4", "5", "6", "*", "1", "2", "3", "-",
                      "C", "0", ".", "+", "⌫", "(", ")", "="]
          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
            ForEach(keys, id: \.self) { k in
              Button { calcKey(k) } label: {
                Text(k).font(.system(size: 18 * HQ_FS(), weight: .semibold))
                  .foregroundColor(["/", "*", "-", "+", "="].contains(k) ? .white : XZBStyle.text)
                  .frame(maxWidth: .infinity).padding(.vertical, 10)
                  .background(k == "=" ? XZBStyle.blue
                    : (["/", "*", "-", "+"].contains(k) ? XZBStyle.orange : XZBStyle.field))
                  .cornerRadius(10)
              }
            }
          }
          xzbSmall("计算器直接改上面金额，点 = 一步算好，不用再确认")
        }
        // 语音记账
        HStack(spacing: 10) {
          XZBBtn(title: voice.listening ? "🎤 聆听中…点停" : "🎤 语音记账", filled: false) {
            if voice.listening {
              voice.stop()
              applyVoiceText(voice.text)
            } else {
              voice.text = ""
              voice.start { text in applyVoiceText(text) }
            }
          }
          if voice.listening || !voice.text.isEmpty {
            xzbSmall(voice.text.isEmpty ? "说：餐饮五十八，或 工资到账五千" : voice.text)
          }
        }
        if !voice.note.isEmpty { xzbSmall(voice.note) }
        // 分类圆标网格 + 设置格
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 10) {
          ForEach(hqnItems(cats)) { item in
            let name = hqnStr(item.d, "name")
            Button { xrCategory = name } label: {
              VStack(spacing: 4) {
                Text(String(name.prefix(1)))
                  .font(.system(size: 17, weight: .bold)).foregroundColor(.white)
                  .frame(width: 44, height: 44)
                  .background(XZBStyle.catColor(name)).clipShape(Circle())
                  .overlay(Circle().stroke(
                    xrCategory == name ? XZBStyle.blue : Color.clear, lineWidth: 3))
                Text(name).font(.system(size: 11 * HQ_FS(),
                  weight: xrCategory == name ? .bold : .regular))
                  .foregroundColor(xrCategory == name ? XZBStyle.blue : XZBStyle.sub)
                  .lineLimit(1)
              }
            }
          }
          Button { showCatQuickAdd.toggle() } label: {
            VStack(spacing: 4) {
              Image(systemName: "gearshape.fill")
                .font(.system(size: 17)).foregroundColor(XZBStyle.sub)
                .frame(width: 44, height: 44)
                .background(XZBStyle.field).clipShape(Circle())
              Text("设置").font(.system(size: 11 * HQ_FS())).foregroundColor(XZBStyle.sub)
            }
          }
        }
        if showCatQuickAdd {
          HStack(spacing: 8) {
            TextField("新\(xrType == "out" ? "支出" : "收入")分类名", text: $newCategoryName)
              .font(.system(size: 14 * HQ_FS())).foregroundColor(XZBStyle.text)
              .padding(9).background(XZBStyle.field).cornerRadius(10)
            XZBBtn(title: "添加并选中", filled: false) {
              newCategoryType = xrType
              let name = newCategoryName.trimmingCharacters(in: .whitespaces)
              addCategory()
              if !name.isEmpty, categories.contains(where: {
                hqnStr($0, "type") == xrType && hqnStr($0, "name") == name
              }) || sheetError.isEmpty && !name.isEmpty {
                xrCategory = name
              }
            }
          }
          xzbSmall("更多分类增删在「我的-分类管理」")
        }
        XZBField(title: "备注（可语音填入）", text: $xrNote)
        HStack(spacing: 10) {
          XZBBtn(title: editingRecordId == 0 ? "保存" : "保存修改",
                 color: xrType == "out" ? XZBStyle.red : XZBStyle.green) { saveRecord() }
          XZBBtn(title: "取消", filled: false) { voice.stop(); showRecordSheet = false }
        }
      }.padding(18)
    }.background(XZBStyle.bg)
  }
  private func calcKey(_ k: String) {
    switch k {
    case "C": xrAmount = ""
    case "⌫": if !xrAmount.isEmpty { xrAmount.removeLast() }
    case "=":
      if let v = hqnEvalExpr(xrAmount), v > 0 {
        xrAmount = hqnMoney(v); sheetError = ""
      } else { sheetError = "算式有误或金额不大于 0" }
    default: xrAmount += k
    }
  }
  /// 语音结果抽金额/收支/分类：中文数字、多个数字择优、收入词组判（防“收据”误判）
  private func applyVoiceText(_ text: String) {
    let t = text.trimmingCharacters(in: .whitespaces)
    guard !t.isEmpty else { sheetError = "语音没识别到，请重试或手填"; return }
    xrNote = t
    if let v = XZBLogic.voiceAmount(t) { xrAmount = hqnMoney(v) }
    let inWords = ["收入", "收到", "工资", "提现", "赚了", "到账", "报销", "卖了", "利息"]
    let outWords = ["花了", "付了", "买了", "支出", "交了", "给了"]
    if inWords.contains(where: { t.contains($0) })
        && !outWords.contains(where: { t.contains($0) }) {
      xrType = "in"
    } else if outWords.contains(where: { t.contains($0) }) {
      xrType = "out"
    }
    // 分类名最长命中优先（防“其他”抢先）
    let matched = categories
      .filter { hqnStr($0, "type") == xrType && t.contains(hqnStr($0, "name")) }
      .sorted { hqnStr($0, "name").count > hqnStr($1, "name").count }
      .first
    if let matched {
      xrCategory = hqnStr(matched, "name")
    } else if !categories.contains(where: {
      hqnStr($0, "type") == xrType && hqnStr($0, "name") == xrCategory
    }) {
      xrCategory = categories.first { hqnStr($0, "type") == xrType }
        .map { hqnStr($0, "name") } ?? "其他"
    }
    sheetError = ""
    msg = "已识别：\(t)，核对后点保存"
  }

  private var debtSheet: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        XZBTitle(t: editingDebtId == 0 ? "新增债务" : "编辑债务")
        XZBErrorBar(text: sheetError)
        XZBDuoToggle(options: [("应收（别人欠我）", "receivable", XZBStyle.green),
                               ("应付（我欠别人）", "payable", XZBStyle.red)],
                     sel: $dType)
        XZBField(title: "对方 *", text: $dParty)
        HStack(spacing: 10) {
          XZBField(title: "金额 *", text: $dAmount, keyboard: .decimalPad)
          XZBField(title: "已还", text: $dRepaid, keyboard: .decimalPad)
        }
        DatePicker("发生日期", selection: $dStart, displayedComponents: .date)
          .font(.system(size: 14 * HQ_FS())).foregroundColor(XZBStyle.text).tint(XZBStyle.blue)
        XZBField(title: "约定期限 yyyy-MM-dd（可空）", text: $dDueText)
        XZBField(title: "事由备注", text: $dNote)
        Text("借条/欠条照片").font(.system(size: 13 * HQ_FS(), weight: .bold))
          .foregroundColor(XZBStyle.text)
        if editingDebtId != 0 {
          photoStrip(kind: "debt", refId: editingDebtId, inSheet: true)
        } else {
          pendingPhotoStrip // 新增当场就能加，不用保存后回列表
        }
        HStack(spacing: 10) {
          XZBBtn(title: "保存", color: dType == "receivable" ? XZBStyle.green : XZBStyle.red) {
            saveDebt()
          }
          XZBBtn(title: "取消", filled: false) { cancelPendingPhotos(); showDebtSheet = false }
        }
      }.padding(18)
    }
    .background(XZBStyle.bg)
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: Binding(get: { !viewingPhotoInSheet.isEmpty },
                                       set: { if !$0 { viewingPhotoInSheet = "" } })) {
            VStack(spacing: 12) {
              if let img = XZBPhotoStore.image(file: viewingPhotoInSheet) {
                Image(uiImage: img).resizable().scaledToFit()
              } else {
                Text("照片文件不存在（备份缺照片时会出现，可重新添加）")
                  .foregroundColor(XZBStyle.text)
              }
              XZBBtn(title: "关闭", filled: false) { viewingPhotoInSheet = "" }
            }.padding(18).background(XZBStyle.bg).xzbPrivacyCover()
          }
        Color.clear.frame(width: 0, height: 0)
          .alert("删除这张照片？", isPresented: $photoDeleteInSheet) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
              deleteKind = "photo"; deleteId = 0
              performDelete()
            }
          } message: {
            Text("删除后备份里也不再有这张照片。")
          }
      }
    }
    .sheet(isPresented: $showCameraInSheet) {
      XZBCameraPicker { img in addPhoto(image: img) }
    }
  }

  private var repaySheet: some View {
    let debt = debts.first { Int(hqnNum($0, "id")) == repayDebtId }
    let remain = debt.map { hqnNum($0, "amount") - hqnNum($0, "repaid") } ?? 0
    return VStack(alignment: .leading, spacing: 12) {
      XZBTitle(t: "还款 · \(debt.map { hqnStr($0, "party") } ?? "")")
      XZBErrorBar(text: sheetError)
      xzbSmall("剩余待还 \(money(remain))")
      XZBField(title: "本次还款金额 *", text: $repayAmount, keyboard: .decimalPad)
      XZBField(title: "备注", text: $repayNote)
      HStack(spacing: 10) {
        XZBBtn(title: "确认还款") { saveRepayment() }
        XZBBtn(title: "取消", filled: false) { showRepaySheet = false }
      }
      Spacer()
    }.padding(18).background(XZBStyle.bg)
  }

  private var giftSheet: some View {
    let reasons = prefList("giftReasons").isEmpty
      ? ["婚礼", "满月", "生日", "乔迁", "升学", "探望", "丧事"] : prefList("giftReasons")
    let relations = prefList("giftRelations").isEmpty
      ? ["亲戚", "朋友", "同事", "同学", "邻居"] : prefList("giftRelations")
    let amounts = prefList("giftAmounts").isEmpty
      ? ["100", "200", "500", "1000"] : prefList("giftAmounts")
    return ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        XZBTitle(t: editingGiftId == 0 ? "新增人情" : "编辑人情")
        XZBErrorBar(text: sheetError)
        XZBDuoToggle(options: [("送礼", "gift_out", XZBStyle.red),
                               ("收礼", "gift_in", XZBStyle.green)],
                     sel: $gType)
        XZBField(title: "姓名 *", text: $gName)
        XZBField(title: "金额 *", text: $gAmount, keyboard: .decimalPad)
        HStack(spacing: 8) {
          ForEach(amounts, id: \.self) { amt in
            Button(amt) { gAmount = amt }
              .font(.system(size: 12 * HQ_FS(), weight: .semibold))
              .foregroundColor(gType == "gift_out" ? XZBStyle.red : XZBStyle.green)
              .padding(.horizontal, 12).padding(.vertical, 6)
              .background(XZBStyle.field).cornerRadius(999)
          }
        }
        DatePicker("日期", selection: $gDate, displayedComponents: .date)
          .font(.system(size: 14 * HQ_FS())).foregroundColor(XZBStyle.text).tint(XZBStyle.blue)
        XZBField(title: "事由（如 婚礼/满月）", text: $gReason)
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            ForEach(reasons, id: \.self) { r in
              Button(r) { gReason = r }
                .font(.system(size: 12 * HQ_FS())).foregroundColor(XZBStyle.blue)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(XZBStyle.field).cornerRadius(999)
            }
          }
        }
        XZBField(title: "关系", text: $gRelation)
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            ForEach(relations, id: \.self) { r in
              Button(r) { gRelation = r }
                .font(.system(size: 12 * HQ_FS())).foregroundColor(XZBStyle.blue)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(XZBStyle.field).cornerRadius(999)
            }
          }
        }
        Picker("账簿", selection: $gLedgerId) {
          Text("当前账本").tag(0)
          ForEach(hqnItems(ledgers)) { item in
            Text(hqnStr(item.d, "name")).tag(Int(hqnNum(item.d, "id")))
          }
        }.pickerStyle(.menu).tint(XZBStyle.blue)
        XZBField(title: "备注", text: $gNote)
        Text("凭证照片").font(.system(size: 13 * HQ_FS(), weight: .bold))
          .foregroundColor(XZBStyle.text)
        if editingGiftId != 0 {
          photoStrip(kind: "gift", refId: editingGiftId, inSheet: true)
        } else {
          pendingPhotoStrip
        }
        HStack(spacing: 10) {
          XZBBtn(title: "保存", color: gType == "gift_out" ? XZBStyle.red : XZBStyle.green) {
            saveGift()
          }
          XZBBtn(title: "取消", filled: false) { cancelPendingPhotos(); showGiftSheet = false }
        }
      }.padding(18)
    }
    .background(XZBStyle.bg)
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: Binding(get: { !viewingPhotoInSheet.isEmpty },
                                       set: { if !$0 { viewingPhotoInSheet = "" } })) {
            VStack(spacing: 12) {
              if let img = XZBPhotoStore.image(file: viewingPhotoInSheet) {
                Image(uiImage: img).resizable().scaledToFit()
              } else {
                Text("照片文件不存在（备份缺照片时会出现，可重新添加）")
                  .foregroundColor(XZBStyle.text)
              }
              XZBBtn(title: "关闭", filled: false) { viewingPhotoInSheet = "" }
            }.padding(18).background(XZBStyle.bg).xzbPrivacyCover()
          }
        Color.clear.frame(width: 0, height: 0)
          .alert("删除这张照片？", isPresented: $photoDeleteInSheet) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
              deleteKind = "photo"; deleteId = 0
              performDelete()
            }
          } message: {
            Text("删除后备份里也不再有这张照片。")
          }
      }
    }
    .sheet(isPresented: $showCameraInSheet) {
      XZBCameraPicker { img in addPhoto(image: img) }
    }
  }

  private var recurrenceSheet: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        XZBTitle(t: editingRecurrenceId == 0 ? "新增定时记账" : "编辑定时记账")
        XZBErrorBar(text: sheetError)
        XZBDuoToggle(options: [("支出", "out", XZBStyle.red), ("收入", "in", XZBStyle.green)],
                     sel: $rcType)
        .onChange(of: rcType) { newType in
          rcCategory = categories.first { hqnStr($0, "type") == newType }
            .map { hqnStr($0, "name") } ?? "其他"
        }
        Picker("分类", selection: $rcCategory) {
          ForEach(hqnItems(categories.filter { hqnStr($0, "type") == rcType })) { item in
            Text(hqnStr(item.d, "name")).tag(hqnStr(item.d, "name"))
          }
        }.pickerStyle(.menu).tint(XZBStyle.blue)
        Picker("账本", selection: $rcLedgerId) {
          ForEach(hqnItems(ledgers)) { item in
            Text(hqnStr(item.d, "name")).tag(Int(hqnNum(item.d, "id")))
          }
        }.pickerStyle(.menu).tint(XZBStyle.blue)
        XZBField(title: "金额 *", text: $rcAmount, keyboard: .decimalPad)
        XZBField(title: "每月几日（1-31，短月自动收敛）", text: $rcDay, keyboard: .numberPad)
        XZBField(title: "备注", text: $rcNote)
        Toggle("启用", isOn: $rcActive).tint(XZBStyle.blue)
          .font(.system(size: 14 * HQ_FS())).foregroundColor(XZBStyle.text)
        HStack(spacing: 10) {
          XZBBtn(title: "保存") { saveRecurrence() }
          XZBBtn(title: "取消", filled: false) { showRecurrenceSheet = false }
        }
      }.padding(18)
    }.background(XZBStyle.bg)
  }

  // MARK: 本地读写 / 默认数据 / 备份导入导出
  private func loadOnce() {
    guard !loaded else { return }
    loaded = true
    state = XZBLogic.normalizeIDs(hqnLoad(fileName))
    ensureDefaults()
    xzbProtect(hqnDocURL(fileName))
    // 当前账本：存的 id 还在就用它看明细，否则全部
    if currentLedgerId != 0,
       ledgers.contains(where: { Int(hqnNum($0, "id")) == currentLedgerId }) {
      ledgerFilter = currentLedgerId
    } else {
      currentLedgerId = 0
    }
    unlocked = !pinSet // 设了隐私密码进模块先上锁（Face ID 自动尝试）
    // 工资设置从备份 prefs 恢复（旧版只存本机）
    if hqnNum(prefs, "wageBaseSalary") > 0 { prefBaseSalary = hqnNum(prefs, "wageBaseSalary") }
    if hqnNum(prefs, "wageOtRate") > 0 { prefOtRate = hqnNum(prefs, "wageOtRate") }
    checkRecurrencesNow()
    prefBaseText = prefBaseSalary > 0 ? hqnMoney(prefBaseSalary) : ""
    prefRateText = prefOtRate > 0 ? hqnMoney(prefOtRate) : ""
    loadWage()
    scheduleDailyReminder()
    writeWidgetSummary()
  }
  /// 定时记账检查：进模块/回前台/保存后都查（旧版只进模块与保存时）
  private func checkRecurrencesNow() {
    guard loaded, !state.isEmpty else { return }
    let result = XZBLogic.runRecurrences(state: state) { s in nextId("records", in: s) }
    if result.added > 0 {
      state = result.state
      stateVersion += 1
      XZBWriter.save(fileName, state) {
        msg = "⚠️ 定时记账补记没写进本机存储，请导出备份后重试"
      }
      msg = "⏱ 定时记账已自动补记 \(result.added) 笔"
    }
  }
  private func commit(_ mutate: (inout [String: Any]) -> Void) {
    var s = state
    mutate(&s)
    state = XZBLogic.normalizeIDs(s)
    stateVersion += 1
    // 增量保存：只后台写账本 JSON；写失败明示，不假成功
    XZBWriter.save(fileName, state) {
      msg = "⚠️ 保存失败：刚才的修改可能没落盘，请先导出备份再重试"
    }
    writeWidgetSummary()
  }
  /// 导出临时文件清理（>1 小时旧导出删掉，明文账本不长期躺 temp）
  private func cleanupExportTemps() {
    let fm = FileManager.default
    guard let files = try? fm.contentsOfDirectory(
      at: fm.temporaryDirectory, includingPropertiesForKeys: [.contentModificationDateKey])
    else { return }
    for url in files where url.lastPathComponent.hasPrefix("xiaozhangben_") {
      let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
        .contentModificationDate ?? Date()
      if Date().timeIntervalSince(mod) > 3600 { try? fm.removeItem(at: url) }
    }
  }
  private func ensureDefaults() {
    var s = state
    var changed = false
    // 已初始化过就不再复活默认：用户删光分类/账本是他的决定
    let seeded = UserDefaults.standard.bool(forKey: "xzb-defaults-seeded")
      || !hqnArr(s, "records").isEmpty || !hqnArr(s, "categories").isEmpty
    if seeded { UserDefaults.standard.set(true, forKey: "xzb-defaults-seeded") }
    if hqnArr(s, "ledgers").isEmpty && !seeded {
      s["ledgers"] = [["id": 1, "name": "默认账本", "sort": 0]]
      changed = true
    }
    if hqnArr(s, "categories").isEmpty && !seeded {
      // 照安卓默认分类：支出含学校补习/流量卡
      let outNames = ["餐饮", "交通", "购物", "日用", "居家", "娱乐", "医疗", "其他",
                      "学校补习", "流量卡"]
      let inNames = ["工资", "XM提现", "闲鱼", "鲸探", "微信", "银行卡", "其他"]
      var cats: [[String: Any]] = []
      for (i, n) in outNames.enumerated() {
        cats.append(["id": i + 1, "name": n, "type": "out", "sort": i])
      }
      for (i, n) in inNames.enumerated() {
        cats.append(["id": outNames.count + i + 1, "name": n, "type": "in", "sort": i])
      }
      s["categories"] = cats
      changed = true
    } else if !seeded {
      // 首次初始化补默认分类（已初始化后删掉的不复活）
      var cats = hqnArr(s, "categories")
      for name in ["学校补习", "流量卡"] where !cats.contains(where: {
        hqnStr($0, "type") == "out" && hqnStr($0, "name") == name
      }) {
        let sort = (cats.filter { hqnStr($0, "type") == "out" }
          .map { Int(hqnNum($0, "sort")) }.max() ?? -1) + 1
        let nid = (cats.map { Int(hqnNum($0, "id")) }.max() ?? 0) + 1
        cats.append(["id": nid, "name": name, "type": "out", "sort": sort])
        changed = true
      }
      if changed { s["categories"] = cats }
    }
    for k in XZBLogic.sections + ["months"] where s[k] == nil {
      s[k] = [[String: Any]]()
      changed = true
    }
    if changed {
      state = XZBLogic.normalizeIDs(s)
      stateVersion += 1
      if !XZBWriter.saveSync(fileName, state) {
        msg = "⚠️ 初始化数据没写进本机存储，请重试"
      }
    }
  }

  // MARK: 小组件摘要（App Group，隐私遮罩：只报笔数/状态，不报金额）
  private func writeWidgetSummary() {
    let ym = hqnThisMonth()
    let monthCount = records.filter { hqnStr($0, "day").hasPrefix(ym) }.count
    let wageDone = months.contains { hqnStr($0, "yearMonth") == ym }
    DMWidgetSummary.write(
      key: "xzb-widget-summary", title: "小账本",
      lines: ["本月明细 \(monthCount) 笔 · 金额 •••",
              wageDone ? "本月工资已记 · 实发 •••" : "本月工资未记",
              "债务 \(debts.count) 条 · 人情 \(gifts.count) 条"],
      deepLink: "daminghq://xiaozhangben")
  }

  // MARK: 加密信封导出 / 明文导出次级鉴权+确认 / 加密导入
  private var exportPasswordSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      XZBTitle(t: "🔒 设置备份密码")
      XZBErrorBar(text: sheetError)
      xzbSmall("加密整库备份（PBKDF2+AES-GCM）。密码至少 6 位，导入时要输同一密码；忘了密码备份打不开，没有找回。信封只有新版总部能导入，安卓/网页版打不开。")
      SecureField("备份密码（至少 6 位）", text: $exportPassword)
        .padding(12).background(XZBStyle.field).cornerRadius(10)
      SecureField("再输一次", text: $exportPassword2)
        .padding(12).background(XZBStyle.field).cornerRadius(10)
      HStack(spacing: 10) {
        XZBBtn(title: "生成加密备份") {
          guard exportPassword.count >= 6 else {
            sheetError = "备份密码至少 6 位"; return
          }
          guard exportPassword == exportPassword2 else {
            sheetError = "两次输入不一致"; return
          }
          let pw = exportPassword
          exportPassword = ""; exportPassword2 = ""; sheetError = ""
          showExportPasswordSheet = false
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            exportEncryptedJSON(password: pw)
          }
        }
        XZBBtn(title: "取消", filled: false) {
          exportPassword = ""; exportPassword2 = ""; showExportPasswordSheet = false
        }
      }
      Spacer()
    }.padding(18).background(XZBStyle.bg)
  }
  private var importPasswordSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      XZBTitle(t: "🔒 输入备份密码")
      XZBErrorBar(text: sheetError)
      xzbSmall("这是加密备份信封，输导出时设的密码解密后再确认整库覆盖。")
      SecureField("备份密码", text: $importPassword)
        .padding(12).background(XZBStyle.field).cornerRadius(10)
      HStack(spacing: 10) {
        XZBBtn(title: "解密") {
          guard let envelope = pendingEnvelope else {
            showImportPasswordSheet = false; return
          }
          guard let plain = DMEnvelope.open(envelope, password: importPassword) else {
            sheetError = "密码不对或文件损坏，未导入"; return
          }
          pendingEnvelope = nil; importPassword = ""; sheetError = ""
          showImportPasswordSheet = false
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            pendingImport = plain
            pendingImportKind = "json"
            pendingImportInfo = "🔒 加密信封已解密。\n" + importPreview(plain, kind: "json", fromEnvelope: true)
            showImportConfirm = true
          }
        }
        XZBBtn(title: "取消", filled: false) {
          pendingEnvelope = nil; importPassword = ""; showImportPasswordSheet = false
        }
      }
      Spacer()
    }.padding(18).background(XZBStyle.bg)
  }
  /// 明文导出：先次级鉴权（PIN/Face ID 或设备鉴权），再明文确认弹窗
  private func confirmPlainExport(_ kind: String) {
    requireAuth(purpose: "export") {
      DMSecondaryAuth.authenticate(reason: "明文导出账本前验证") { ok in
        guard ok else { msg = "⚠️ 鉴权未通过，未导出"; return }
        pendingPlainExport = kind
        showPlainExportConfirm = true
      }
    }
  }
  private func doPlainExport() {
    let kind = pendingPlainExport
    pendingPlainExport = ""
    switch kind {
    case "csv": exportCSV()
    case "excel": exportExcel()
    case "db": exportDb()
    default: exportJSON()
    }
  }
  private func exportEncryptedJSON(password: String) {
    cleanupExportTemps()
    let (obj, missed) = XZBLogic.exportObject(state: state) { XZBPhotoStore.dataUrl(file: $0) }
    guard let plain = try? JSONSerialization.data(withJSONObject: obj,
                                                  options: [.prettyPrinted, .sortedKeys]),
          let sealed = DMEnvelope.seal(plaintext: plain, password: password, app: "大明小账本")
    else {
      msg = "⚠️ 加密备份生成失败，请重试"; return
    }
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("xiaozhangben_backup_encrypted.json")
    guard DMExport.writeVerified(sealed, to: url) else {
      msg = "⚠️ 导出失败：加密备份文件没写成，请重试"; return
    }
    DMExport.deliver(url) { msg = $0 }
    msg = missed > 0
      ? "⚠️ 加密备份已生成，但 \(missed) 张照片文件缺失未打包（文字数据完整）"
      : "✅ 加密整库备份已生成（含照片），分享到邮箱/文件留存，密码另行记牢"
  }

  // MARK: 导出按需生成（点导出才生成文件弹分享，不预写）
  private func exportJSON() {
    cleanupExportTemps()
    let (obj, missed) = XZBLogic.exportObject(state: state) { XZBPhotoStore.dataUrl(file: $0) }
    guard let data = try? JSONSerialization.data(withJSONObject: obj,
                                                 options: [.prettyPrinted, .sortedKeys]) else {
      msg = "导出失败：数据组装出错"; return
    }
    guard DMExport.writeVerified(data, to: exportURL) else {
      msg = "⚠️ 导出失败：JSON 文件没写成，请重试"; return
    }
    DMExport.deliver(exportURL) { msg = $0 }
    msg = missed > 0
      ? "⚠️ JSON 已生成，但 \(missed) 张照片文件缺失未打包（文字数据完整）"
      : "✅ JSON 整库备份已生成（含照片），分享到邮箱/文件留存"
  }
  private func exportCSV() {
    cleanupExportTemps()
    guard DMExport.writeVerified(Data(XZBLogic.csvText(state: state).utf8), to: csvURL) else {
      msg = "⚠️ 导出失败：CSV 文件没写成，请重试"; return
    }
    DMExport.deliver(csvURL) { msg = $0 }
    msg = "✅ CSV 已生成（账本,分类,类型,金额,日期,备注）"
  }
  private func exportDb() {
    cleanupExportTemps()
    if XZBDbBackup.write(state: state, to: dbURL) {
      DMExport.deliver(dbURL) { msg = $0 }
      msg = "✅ .db 整库已生成，分享到邮箱留存（照片不在 .db 内，照片靠 JSON 备份）"
    } else {
      msg = "导出 .db 失败"
    }
  }
  /// Excel 导出（真 xlsx 四表：明细/工资/债务/人情，复用总部 HQxlsxData）
  private func exportExcel() {
    let ledgerNames = Dictionary(uniqueKeysWithValues: ledgers.map {
      (Int(hqnNum($0, "id")), hqnStr($0, "name"))
    })
    var recRows = [["账本", "分类", "类型", "金额", "日期", "备注"]]
    for r in records.sorted(by: { hqnStr($0, "day") < hqnStr($1, "day") }) {
      recRows.append([ledgerNames[Int(hqnNum(r, "ledgerId"))] ?? "",
                      hqnStr(r, "category"),
                      hqnStr(r, "type") == "in" ? "收入" : "支出",
                      hqnJSNum(hqnNum(r, "amount")), hqnStr(r, "day"), hqnStr(r, "note")])
    }
    var wageRows = [["月份", "基本工资额", "加班工资额", "绩效工资额", "其他补贴",
                     "个税", "社保", "扣款", "应发", "实发", "来源", "备注"]]
    for m in months.sorted(by: { hqnStr($0, "yearMonth") < hqnStr($1, "yearMonth") }) {
      wageRows.append([hqnStr(m, "yearMonth"), hqnJSNum(hqnNum(m, "base")),
                       hqnJSNum(XZBLogic.otPay(m)), hqnJSNum(hqnNum(m, "bonus")),
                       hqnJSNum(hqnNum(m, "other")), hqnJSNum(hqnNum(m, "tax")),
                       hqnJSNum(hqnNum(m, "social")), hqnJSNum(hqnNum(m, "deduct")),
                       hqnJSNum(XZBLogic.gross(m)), hqnJSNum(XZBLogic.net(m)),
                       hqnStr(m, "source"), hqnStr(m, "note")])
    }
    var debtRows = [["类型", "对方", "总额", "已还", "剩余", "开始日期", "到期日期", "状态", "备注"]]
    for d in debts {
      debtRows.append([hqnStr(d, "type") == "receivable" ? "应收" : "应付",
                       hqnStr(d, "party"), hqnJSNum(hqnNum(d, "amount")),
                       hqnJSNum(hqnNum(d, "repaid")),
                       hqnJSNum(hqnNum(d, "amount") - hqnNum(d, "repaid")),
                       hqnStr(d, "startDate"), hqnStr(d, "dueDate"),
                       hqnBool(d, "closed") ? "已结清" : "进行中", hqnStr(d, "note")])
    }
    var giftRows = [["类型", "姓名", "金额", "日期", "事由", "关系", "备注"]]
    for g in gifts.sorted(by: { hqnStr($0, "day") < hqnStr($1, "day") }) {
      giftRows.append([hqnStr(g, "type") == "gift_in" ? "收礼" : "送礼",
                       hqnStr(g, "name"), hqnJSNum(hqnNum(g, "amount")),
                       hqnStr(g, "day"), hqnStr(g, "reason"), hqnStr(g, "relation"),
                       hqnStr(g, "note")])
    }
    cleanupExportTemps()
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("xiaozhangben_\(hqnToday())_\(UUID().uuidString.prefix(8)).xlsx")
    let data = HQxlsxData(sheets: [("明细", recRows), ("工资", wageRows),
                                   ("债务", debtRows), ("人情", giftRows)])
    guard DMExport.writeVerified(data, to: url) else {
      msg = "⚠️ 导出失败：Excel 文件没写成，未分享旧文件，请重试"
      return
    }
    DMExport.deliver(url) { msg = $0 }
    msg = "✅ Excel 已生成（明细/工资/债务/人情四表）"
  }

  // MARK: 导入/恢复（预检→确认→覆盖前自动备份）
  private func importPreview(_ data: Data, kind: String, fromEnvelope: Bool = false) -> String {
    if kind == "db" {
      let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xzb-import.db")
      try? data.write(to: tmp, options: [.atomic])
      if let s = XZBDbBackup.read(url: tmp) {
        return "这是 .db 整库备份：明细 \(hqnArr(s, "records").count) 笔 · 工资 \(hqnArr(s, "months").count) 个月 · 债务 \(hqnArr(s, "debts").count) 条 · 人情 \(hqnArr(s, "gifts").count) 条。照片不在 .db 内，恢复后现有照片会清掉。"
      }
      return "⚠️ 没读出 .db 里的小账本表，确认后可能导入失败（不会覆盖现有数据）。"
    }
    guard let obj = try? JSONSerialization.jsonObject(with: data),
          let root = obj as? [String: Any] else {
      return "⚠️ 这不是小账本备份 JSON，确认后会导入失败（不会覆盖现有数据）。"
    }
    if let app = root["app"] as? String, app != "大明小账本" {
      return "⚠️ 这是「\(app)」的备份，不是小账本备份，确认后会导入失败（不会覆盖现有数据）。"
    }
    let d = (root["data"] as? [String: Any]) ?? root
    var lines: [String] = []
    if !fromEnvelope && !DMEnvelope.isEnvelope(data) {
      lines.append("⚠️ 这是旧明文备份（未加密），任何拿到文件的人都能读；导入后建议重新导出一份加密备份。")
    }
    if Int(hqnNum(root, "versionCode")) > XZB_VERSION_CODE {
      lines.append("⚠️ 备份版本（code \(Int(hqnNum(root, "versionCode")))）比本机新（code \(XZB_VERSION_CODE)），新字段可能读不全，建议先升级总部 App。")
    }
    lines.append("备份内容：明细 \(hqnArr(d, "records").count) 笔 · 工资 \(hqnArr(d, "months").count) 个月 · 债务 \(hqnArr(d, "debts").count) 条 · 人情 \(hqnArr(d, "gifts").count) 条 · 照片 \(hqnArr(d, "photos").count + hqnArr(d, "giftPhotos").count) 张。")
    let missing = (XZBLogic.sections + ["months"]).filter { !(d[$0] is [Any]) }
    if !missing.isEmpty {
      lines.append("备份缺段（\(missing.joined(separator: "/"))），这些段保留现机数据不清空。")
    }
    let orphans = XZBLogic.orphanCount(d)
    if orphans > 0 {
      lines.append("备份里有 \(orphans) 条孤儿还款/照片（引用不到债务/人情），会原样保留不删除。")
    }
    return lines.joined(separator: "\n")
  }
  private func doImport() {
    guard let data = pendingImport else { return }
    let kind = pendingImportKind
    pendingImport = nil; pendingImportInfo = ""
    // 覆盖前自动备份当前库（照安卓 restore_autobackup），备份页可一键恢复
    let (backupObj, _) = XZBLogic.exportObject(state: state) { XZBPhotoStore.dataUrl(file: $0) }
    var autoBackupOk = false
    if let backupData = try? JSONSerialization.data(withJSONObject: backupObj,
                                                    options: [.prettyPrinted, .sortedKeys]) {
      let u = hqnDocURL("xzb-restore-autobackup.json")
      autoBackupOk = (try? backupData.write(
        to: u, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
      if autoBackupOk { xzbProtect(u) }
    }
    guard autoBackupOk else {
      msg = "⚠️ 导入已中止：覆盖前自动备份没写成，为防丢数据没有覆盖现有库。请先手动导出 JSON 备份再导入。"
      return
    }
    if kind == "db" {  // doImport
      let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xzb-import.db")
      try? data.write(to: tmp, options: [.atomic])
      guard let imported = XZBDbBackup.read(url: tmp) else {
        msg = "导入失败：.db 里没有小账本表，未覆盖现有数据"
        return
      }
      // .db 无照片：清旧照片，文字段整库覆盖，prefs 保留现机
      var s = imported
      if let pr = state["prefs"] { s["prefs"] = pr }
      s["photos"] = [[String: Any]](); s["giftPhotos"] = [[String: Any]]()
      XZBPhotoStore.clearAll()
      state = XZBLogic.normalizeIDs(s)
      stateVersion += 1
      guard XZBWriter.saveSync(fileName, state) else {
        msg = "⚠️ .db 恢复没写进本机存储，重启可能回到旧数据；自动备份在备份页"
        return
      }
      resetLedgerPointers()
      ensureDefaults(); loadWage(force: true)
      msg = "✅ .db 恢复完成（明细 \(records.count) 笔 · 债务 \(debts.count) · 人情 \(gifts.count)）；照片不在 .db 内已清掉"
        + (autoBackupOk ? "；恢复前自动备份在备份页可一键恢复" : "")
      return
    }
    guard let obj = try? JSONSerialization.jsonObject(with: data),
          let root = obj as? [String: Any] else {
      msg = "导入失败：不是小账本备份 JSON，未覆盖现有数据"
      return
    }
    if let app = root["app"] as? String, app != "大明小账本" {
      msg = "导入失败：这是「\(app)」的备份，不是小账本备份，未覆盖现有数据"
      return
    }
    // 先解析校验并把新照片落盘，成功后再清旧照片；残缺段保留现机
    guard let result = XZBLogic.importObject(
      root: root, current: state,
      savePhoto: { XZBPhotoStore.saveDataUrl($0) }) else {
      msg = "导入失败：备份里没有小账本数据段，未覆盖现有数据"
      return
    }
    let keepFiles = Set((hqnArr(result.state, "photos") + hqnArr(result.state, "giftPhotos"))
      .map { hqnStr($0, "file") }.filter { !$0.isEmpty })
    // 备份带照片段才清旧照片；缺照片段时现机照片保留
    if !result.missingSections.contains("photos") || !result.missingSections.contains("giftPhotos") {
      XZBPhotoStore.clearExcept(keepFiles)
    }
    state = result.state
    stateVersion += 1
    guard XZBWriter.saveSync(fileName, state) else {
      msg = "⚠️ 导入没写进本机存储，重启可能回到旧数据；自动备份在备份页可恢复"
      return
    }
    resetLedgerPointers()
    ensureDefaults()
    if hqnNum(prefs, "wageBaseSalary") > 0 { prefBaseSalary = hqnNum(prefs, "wageBaseSalary") }
    if hqnNum(prefs, "wageOtRate") > 0 { prefOtRate = hqnNum(prefs, "wageOtRate") }
    loadWage(force: true)
    var text = "✅ 导入完成，已整库覆盖（明细 \(records.count) 笔 · 债务 \(debts.count) · 人情 \(gifts.count)）"
    if !result.missingSections.isEmpty {
      text += "；备份缺段 \(result.missingSections.joined(separator: "/")) 已保留现机数据"
    }
    if result.totalPhotos > 0 {
      text += "；照片成功 \(result.okPhotos)/共 \(result.totalPhotos) 张"
      if result.okPhotos < result.totalPhotos {
        text += "（缺失照片未恢复，文字数据不受影响，列表里标「图丢」可重加）"
      }
    }
    if autoBackupOk { text += "；恢复前自动备份在备份页可一键恢复" }
    let orphans = XZBLogic.orphanCount(state)
    if orphans > 0 { text += "；含 \(orphans) 条孤儿还款/照片已原样保留" }
    msg = text
  }
  /// 导入后账本指针复位（旧 id 可能不存在，防筛到空/记错账本）
  private func resetLedgerPointers() {
    writeWidgetSummary()
    ledgerFilter = 0
    currentLedgerId = 0
    detailDebtId = 0
    editingRecordId = 0; editingDebtId = 0; editingGiftId = 0
  }
  private func restoreAutoBackup() {
    let u = hqnDocURL("xzb-restore-autobackup.json")
    guard let data = try? Data(contentsOf: u), !data.isEmpty else {
      msg = "没有找到自动备份文件"; return
    }
    pendingImport = data
    pendingImportKind = "json"
    pendingImportInfo = "恢复上次自动备份：\n" + importPreview(data, kind: "json")
    showImportConfirm = true
  }
  private func prepareCSVImport(_ data: Data) {
    guard let text = String(data: data, encoding: .utf8) else {
      msg = "CSV 导入失败：文件不是 UTF-8 文本"
      return
    }
    // 干跑预检计数，确认后才真追加（防重复导入翻倍）
    let preview = XZBLogic.importCSV(text: text, state: state) { section, s in
      nextId(section, in: s)
    }
    pendingCSV = data
    pendingCSVInfo = "将追加 \(preview.added) 笔"
      + (preview.dup > 0 ? "；重复 \(preview.dup) 笔自动跳过" : "")
      + (preview.skipped > 0 ? "；无效 \(preview.skipped) 笔跳过（类型/日期/金额不对）" : "")
      + (preview.newCats > 0 ? "；新建分类 \(preview.newCats) 个" : "") + "。"
    showCSVConfirm = true
  }
  private func doCSVImport() {
    guard let data = pendingCSV,
          let text = String(data: data, encoding: .utf8) else { return }
    pendingCSV = nil
    let result = XZBLogic.importCSV(text: text, state: state) { section, s in
      nextId(section, in: s)
    }
    state = XZBLogic.normalizeIDs(result.state)
    stateVersion += 1
    guard XZBWriter.saveSync(fileName, state) else {
      msg = "⚠️ CSV 恢复没写进本机存储，重启可能回到旧数据"
      return
    }
    writeWidgetSummary()
    msg = "✅ CSV 已恢复 \(result.added) 笔（按账本列归入各自账本）"
      + (result.dup > 0 ? "；重复跳过 \(result.dup) 笔" : "")
      + (result.skipped > 0 ? "；无效跳过 \(result.skipped) 笔" : "")
      + (result.newCats > 0 ? "；新建分类 \(result.newCats) 个" : "")
  }

  // MARK: 通用删除确认
  private func askDelete(kind: String, id: Int, label: String, extra: String = "") {
    deleteKind = kind; deleteId = id; deleteLabel = label; deleteExtra = extra
    showDeleteConfirm = true
  }
  private func performDelete() {
    switch deleteKind {
    case "record": deleteRecord(deleteId); msg = "✅ 已删除这笔账"
    case "debt": deleteDebt(deleteId); msg = "✅ 债务已删除"
    case "gift": deleteGift(deleteId); msg = "✅ 人情已删除"
    case "closeDebt": closeDebt(deleteId); msg = "✅ 已结清"
    case "repayment": deleteRepayment(deleteId); msg = "✅ 还款记录已删除"
    case "category": deleteCategory(deleteId); msg = "✅ 分类已删除"
    case "ledger": deleteLedger(deleteId)
    case "recurrence": deleteRecurrence(deleteId); msg = "✅ 定时记账已删除"
    case "photo":
      deletePhoto(kind: deleteExtraKind, file: deleteFile)
      msg = "✅ 照片已删除"
    default: break
    }
    deleteKind = ""; deleteId = 0; deleteLabel = ""; deleteExtra = ""; deleteExtraKind = ""; deleteFile = ""
  }
  private func cancelPendingPhotos() {
    for f in pendingPhotoFiles { XZBPhotoStore.remove(file: f) }
    pendingPhotoFiles = []
  }

  // MARK: 明细增删改 / 预算
  private func openNewRecord(day: String?) {
    editingRecordId = 0
    xrType = "out"
    xrCategory = categories.first { hqnStr($0, "type") == "out" }
      .map { hqnStr($0, "name") } ?? "餐饮"
    xrAmount = ""; xrNote = ""
    xrDate = day.flatMap { hqnParseDate($0) }
      ?? (month == hqnThisMonth() ? Date() : (hqnParseDate(month + "-01") ?? Date()))
    xrLedgerId = ledgerFilter != 0 ? ledgerFilter
      : (currentLedgerId != 0 ? currentLedgerId
         : (ledgers.first.map { Int(hqnNum($0, "id")) } ?? 1))
    showCalculator = false; showCatQuickAdd = false; sheetError = ""; voice.text = ""
    showRecordSheet = true
  }
  private func openEditRecord(_ r: [String: Any]) {
    editingRecordId = Int(hqnNum(r, "id"))
    xrType = hqnStr(r, "type")
    xrCategory = hqnStr(r, "category")
    xrAmount = hqnMoney(hqnNum(r, "amount"))
    xrDate = hqnParseDate(hqnStr(r, "day")) ?? Date()
    xrNote = hqnStr(r, "note")
    xrLedgerId = Int(hqnNum(r, "ledgerId"))
    showCalculator = false; showCatQuickAdd = false; sheetError = ""
    showRecordSheet = true
  }
  private func saveRecord() {
    guard let amt = hqnEvalExpr(xrAmount), amt > 0, amt.isFinite, amt <= 1e9 else {
      sheetError = "金额要填大于 0 的数字或算式"; return
    }
    guard !xrCategory.isEmpty else { sheetError = "选一个分类"; return }
    let day = hqnFmtDate(xrDate, "yyyy-MM-dd")
    let ledgerId = xrLedgerId == 0 ? (ledgers.first.map { Int(hqnNum($0, "id")) } ?? 1) : xrLedgerId
    commit { s in
      var a = hqnArr(s, "records")
      if editingRecordId != 0, let i = a.firstIndex(where: { Int(hqnNum($0, "id")) == editingRecordId }) {
        a[i]["ledgerId"] = ledgerId; a[i]["type"] = xrType; a[i]["category"] = xrCategory
        a[i]["amount"] = amt; a[i]["day"] = day; a[i]["note"] = xrNote
      } else {
        a.append(["id": nextId("records", in: s), "ledgerId": ledgerId, "type": xrType,
                  "category": xrCategory, "amount": amt, "day": day, "note": xrNote,
                  "createdAt": hqnNowMs()])
      }
      s["records"] = a
    }
    month = String(day.prefix(7))
    calMonth = month; calSelectedDay = day
    voice.stop(); sheetError = ""
    showRecordSheet = false
    msg = editingRecordId == 0 ? "✅ 已记一笔" : "✅ 已修改账单"
  }
  private func deleteRecord(_ id: Int) {
    commit { s in
      s["records"] = hqnArr(s, "records").filter { Int(hqnNum($0, "id")) != id }
    }
  }
  private func saveBudget(ledgerId: Int) {
    guard let amt = Double(budgetTexts["\(month)-\(ledgerId)"] ?? ""),
          amt.isFinite, amt >= 0, amt <= 1e8 else {
      budgetError = "预算金额要填 0 以上的数字，改好再保存"
      msg = budgetError; return
    }
    budgetError = ""
    commit { s in
      var a = hqnArr(s, "budgets").filter {
        !(Int(hqnNum($0, "ledgerId")) == ledgerId && hqnStr($0, "yearMonth") == month)
      }
      a.append(["ledgerId": ledgerId, "yearMonth": month, "amount": amt])
      s["budgets"] = a
    }
    budgetTexts["\(month)-\(ledgerId)"] = ""
    msg = "✅ \(month) 预算已保存"
  }

  // MARK: 分类 / 账本管理
  private func addCategory() {
    let name = newCategoryName.trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty else { sheetError = "分类名不能为空"; msg = sheetError; return }
    guard !categories.contains(where: {
      hqnStr($0, "type") == newCategoryType && hqnStr($0, "name") == name
    }) else { sheetError = "已有同名分类"; msg = sheetError; return }
    commit { s in
      var a = hqnArr(s, "categories")
      let sort = (a.filter { hqnStr($0, "type") == newCategoryType }
        .map { Int(hqnNum($0, "sort")) }.max() ?? -1) + 1
      a.append(["id": nextId("categories", in: s), "name": name,
                "type": newCategoryType, "sort": sort])
      s["categories"] = a
    }
    newCategoryName = ""; sheetError = ""
    msg = "✅ 分类「\(name)」已添加"
  }
  private func deleteCategory(_ id: Int) {
    commit { s in
      s["categories"] = hqnArr(s, "categories").filter { Int(hqnNum($0, "id")) != id }
    }
  }
  private func addLedger() {
    let name = newLedgerName.trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty else { msg = "账本名不能为空"; return }
    guard !ledgers.contains(where: {
      hqnStr($0, "name").trimmingCharacters(in: .whitespaces) == name
    }) else { msg = "已有同名账本「\(name)」，换个名字"; return }
    commit { s in
      var a = hqnArr(s, "ledgers")
      a.append(["id": nextId("ledgers", in: s), "name": name, "sort": a.count])
      s["ledgers"] = a
    }
    newLedgerName = ""
  }
  private func renameLedger(_ id: Int) {
    let name = renameLedgerText.trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty else { msg = "账本名不能为空"; return }
    guard !ledgers.contains(where: {
      Int(hqnNum($0, "id")) != id
        && hqnStr($0, "name").trimmingCharacters(in: .whitespaces) == name
    }) else { msg = "已有同名账本「\(name)」，换个名字"; return }
    commit { s in
      s["ledgers"] = hqnArr(s, "ledgers").map { l in
        guard Int(hqnNum(l, "id")) == id else { return l }
        var x = l; x["name"] = name; return x
      }
    }
    renameLedgerId = 0
  }
  private func deleteLedger(_ id: Int) {
    guard ledgers.count > 1 else { msg = "至少保留一个账本"; return }
    let fallback = ledgers.first { Int(hqnNum($0, "id")) != id }
      .map { Int(hqnNum($0, "id")) } ?? 1
    commit { s in
      s["ledgers"] = hqnArr(s, "ledgers").filter { Int(hqnNum($0, "id")) != id }
      for section in ["records", "gifts", "budgets", "recurrences"] {
        s[section] = hqnArr(s, section).map { item in
          guard Int(hqnNum(item, "ledgerId")) == id else { return item }
          var x = item; x["ledgerId"] = fallback; return x
        }
      }
    }
    if ledgerFilter == id { ledgerFilter = fallback }
    if currentLedgerId == id { currentLedgerId = fallback }
    msg = "✅ 账本已删除，其账单已并入\(ledgerName(fallback))"
  }

  // MARK: 定时记账 / 每日提醒
  private func openNewRecurrence() {
    editingRecurrenceId = 0
    rcType = "out"
    rcCategory = categories.first { hqnStr($0, "type") == "out" }
      .map { hqnStr($0, "name") } ?? "餐饮"
    rcAmount = ""; rcDay = "1"; rcNote = ""; rcActive = true
    rcLedgerId = currentLedgerId != 0 ? currentLedgerId
      : (ledgers.first.map { Int(hqnNum($0, "id")) } ?? 1)
    sheetError = ""
    showRecurrenceSheet = true
  }
  private func openEditRecurrence(_ r: [String: Any]) {
    editingRecurrenceId = Int(hqnNum(r, "id"))
    rcType = hqnStr(r, "type"); rcCategory = hqnStr(r, "category")
    rcAmount = hqnMoney(hqnNum(r, "amount"))
    rcDay = "\(Int(hqnNum(r, "dayOfMonth")))"
    rcNote = hqnStr(r, "note"); rcActive = hqnBool(r, "active")
    rcLedgerId = Int(hqnNum(r, "ledgerId"))
    sheetError = ""
    showRecurrenceSheet = true
  }
  private func saveRecurrence() {
    guard let amt = Double(rcAmount), amt > 0 else { sheetError = "定时记账金额要大于 0"; return }
    let day = min(31, max(1, Int(rcDay) ?? 1))
    commit { s in
      var a = hqnArr(s, "recurrences")
      if editingRecurrenceId != 0,
         let i = a.firstIndex(where: { Int(hqnNum($0, "id")) == editingRecurrenceId }) {
        a[i]["ledgerId"] = rcLedgerId; a[i]["type"] = rcType; a[i]["category"] = rcCategory
        a[i]["amount"] = amt; a[i]["dayOfMonth"] = day; a[i]["note"] = rcNote
        a[i]["active"] = rcActive
      } else {
        a.append(["id": nextId("recurrences", in: s), "ledgerId": rcLedgerId, "type": rcType,
                  "category": rcCategory, "amount": amt, "dayOfMonth": day, "note": rcNote,
                  "active": rcActive, "lastMonth": ""])
      }
      s["recurrences"] = a
    }
    sheetError = ""
    showRecurrenceSheet = false
    msg = "✅ 定时记账已保存"
    checkRecurrencesNow()
  }
  private func toggleRecurrence(_ id: Int, _ on: Bool) {
    commit { s in
      s["recurrences"] = hqnArr(s, "recurrences").map { r in
        guard Int(hqnNum(r, "id")) == id else { return r }
        var x = r; x["active"] = on; return x
      }
    }
  }
  private func deleteRecurrence(_ id: Int) {
    commit { s in
      s["recurrences"] = hqnArr(s, "recurrences").filter { Int(hqnNum($0, "id")) != id }
    }
  }
  private func scheduleDailyReminder() {
    let center = UNUserNotificationCenter.current()
    center.removePendingNotificationRequests(withIdentifiers: ["xzb-daily-reminder"])
    guard reminderOn else { return }
    center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
      guard granted else {
        DispatchQueue.main.async {
          if reminderOn {
            reminderOn = false  // 权限被拒开关回滚，不假装已开
            msg = "通知权限未开，每日提醒没开启；去系统设置允许通知后再开"
          }
        }
        return
      }
      let content = UNMutableNotificationContent()
      content.title = "小账本记账提醒"
      content.body = "今天的账记了吗？打开大明总部小账本记一笔。"
      content.sound = .default
      var comps = DateComponents()
      comps.hour = reminderHour; comps.minute = reminderMin
      let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
      center.add(UNNotificationRequest(identifier: "xzb-daily-reminder",
                                       content: content, trigger: trigger))
    }
  }

  // MARK: 工资读写（在原字典上改字段，禁止整条替换抹字段）
  private func wageFieldText(_ v: Double) -> String { v == 0 ? "" : hqnMoney(v) }
  private var wageFormText: String {
    [wFullDays, wAttendDays, wBaseSalary, wBase, wOtDays, wOtDay, wOtNight, wOtPay,
     wPerfScore, wPerfUnit, wBonus, wOther, wTax, wSocial, wDeduct, wNote, wSource,
     wOtHours, wOtRate].joined(separator: "|")
  }
  private var wageDirty: Bool {
    !wageSnapshot.isEmpty && wageFormText != wageSnapshot
  }
  /// 切月：有未保存手填先确认，不静默覆盖
  private func switchWageMonth(to ym: String) {
    if wageDirty && ym != wageLoadedMonth {
      pendingWageMonth = ym
      showWageSwitchConfirm = true
      return
    }
    wageMonth = ym
    loadWage(force: true)
    showWageForm = true
  }
  private func loadWage(force: Bool = false) {
    if !force && wageDirty {
      sheetError = "工资表单有未保存修改，未自动覆盖；保存或切月确认放弃后再加载"
      return
    }
    let m = months.first { hqnStr($0, "yearMonth") == wageMonth }
    wBaseManual = false; wOtManual = false; wPerfManual = false
    if let m {
      wFullDays = wageFieldText(hqnNum(m, "fullDays"))
      wAttendDays = wageFieldText(hqnNum(m, "attendDays"))
      wBaseSalary = hqnNum(m, "baseSalary") > 0 ? hqnMoney(hqnNum(m, "baseSalary"))
        : (prefBaseSalary > 0 ? hqnMoney(prefBaseSalary) : "")
      wBase = hqnMoney(hqnNum(m, "base"))
      wOtDays = wageFieldText(hqnNum(m, "otDays"))
      wOtDay = wageFieldText(hqnNum(m, "otDayHours"))
      wOtNight = wageFieldText(hqnNum(m, "otNightHours"))
      let otPayVal = hqnHas(m, "otPay") ? hqnNum(m, "otPay") : -1
      wOtPay = otPayVal >= 0 ? hqnMoney(otPayVal) : ""
      wPerfScore = wageFieldText(hqnNum(m, "perfScore"))
      wPerfUnit = hqnMoney(hqnNum(m, "perfUnit") > 0 ? hqnNum(m, "perfUnit") : 2000)
      wBonus = hqnMoney(hqnNum(m, "bonus"))
      wOther = hqnMoney(hqnNum(m, "other"))
      wTax = hqnMoney(hqnNum(m, "tax"))
      wSocial = hqnMoney(hqnNum(m, "social"))
      wDeduct = hqnMoney(hqnNum(m, "deduct"))
      wNote = hqnStr(m, "note")
      wSource = hqnStr(m, "source")
      wOtHours = wageFieldText(hqnNum(m, "otHours"))
      wOtRate = wageFieldText(hqnNum(m, "otRate"))
    } else {
      wFullDays = "28"; wAttendDays = "28"
      wBaseSalary = prefBaseSalary > 0 ? hqnMoney(prefBaseSalary) : ""
      wBase = wBaseSalary
      wOtDays = ""; wOtDay = ""; wOtNight = ""; wOtPay = ""
      wPerfScore = ""; wPerfUnit = "2000"; wBonus = "0"; wOther = "0"
      wTax = "0"; wSocial = "0"; wDeduct = "0"; wNote = ""; wSource = "试算"
      wOtHours = ""; wOtRate = prefOtRate > 0 ? hqnMoney(prefOtRate) : ""
    }
    // 已有记录的试算额是手填/已存值，自动试算不覆盖
    if m != nil { wBaseManual = true; wOtManual = true; wPerfManual = true }
    wageLoadedMonth = wageMonth
    wageSnapshot = wageFormText
  }
  private func saveWage() {
    // 非法数字校验：非空必须是合法非负有限数字，不静默变 0
    let fields: [(String, String, Double)] = [
      ("满勤天数", wFullDays, 31), ("出勤天数", wAttendDays, 31),
      ("月基本工资", wBaseSalary, 1e7), ("基本工资额", wBase, 1e7),
      ("加班工日", wOtDays, 31), ("加班白天小时", wOtDay, 744),
      ("加班夜间小时", wOtNight, 744), ("加班工资额", wOtPay, 1e7),
      ("绩效分", wPerfScore, 1000), ("绩效单价", wPerfUnit, 1e7),
      ("绩效额", wBonus, 1e7), ("其他补贴", wOther, 1e7),
      ("个税", wTax, 1e7), ("社保", wSocial, 1e7), ("扣款", wDeduct, 1e7),
      ("旧版加班时长", wOtHours, 744), ("旧版时薪", wOtRate, 1e5)]
    for (name, text, maxV) in fields {
      let t = text.trimmingCharacters(in: .whitespaces)
      if t.isEmpty { continue }
      guard let v = Double(t), v.isFinite, v >= 0, v <= maxV else {
        sheetError = "「\(name)」填得不对：要 0–\(Int(maxV)) 的数字，改好再保存"
        msg = sheetError
        return
      }
    }
    if let full = Double(wFullDays), let attend = Double(wAttendDays),
       full > 0, attend > full {
      sheetError = "出勤天数不能大于满勤天数，改好再保存"
      msg = sheetError
      return
    }
    // 零填写不生成零工资记录（旧版点保存就多一条 0 元月份）
    let anyValue = [wBase, wOtPay, wBonus, wOther, wTax, wSocial, wDeduct,
                    wOtDays, wOtDay, wOtNight, wPerfScore]
      .contains { (Double($0) ?? 0) != 0 }
    guard anyValue || wageGross != 0 else {
      sheetError = "还没填任何工资数字，先填基本工资/加班/绩效再保存"
      msg = sheetError
      return
    }
    sheetError = ""
    commit { s in
      var a = hqnArr(s, "months")
      var entry = a.first { hqnStr($0, "yearMonth") == wageMonth } ?? [:]
      entry["yearMonth"] = wageMonth
      entry["fullDays"] = Double(wFullDays) ?? 0
      entry["attendDays"] = Double(wAttendDays) ?? 0
      entry["baseSalary"] = Double(wBaseSalary) ?? 0
      entry["base"] = Double(wBase) ?? 0
      entry["otDays"] = Double(wOtDays) ?? 0
      entry["otDayHours"] = Double(wOtDay) ?? 0
      entry["otNightHours"] = Double(wOtNight) ?? 0
      // 加班工资额留空 = -1 哨兵，继续按旧口径/试算口径取值，旧记录实发不被清零
      entry["otPay"] = wOtPay.trimmingCharacters(in: .whitespaces).isEmpty
        ? -1 : (Double(wOtPay) ?? -1)
      entry["perfScore"] = Double(wPerfScore) ?? 0
      let unit = Double(wPerfUnit) ?? 0
      entry["perfUnit"] = unit > 0 ? unit : 2000
      entry["bonus"] = Double(wBonus) ?? 0
      entry["other"] = Double(wOther) ?? 0
      entry["tax"] = Double(wTax) ?? 0
      entry["social"] = Double(wSocial) ?? 0
      entry["deduct"] = Double(wDeduct) ?? 0
      entry["note"] = wNote
      entry["source"] = wSource
      entry["otHours"] = Double(wOtHours) ?? hqnNum(entry, "otHours")
      entry["otRate"] = Double(wOtRate) ?? hqnNum(entry, "otRate")
      entry["updatedAt"] = hqnNowMs()
      a.removeAll { hqnStr($0, "yearMonth") == wageMonth }
      a.append(entry)
      s["months"] = a
    }
    wageSnapshot = wageFormText
    wageLoadedMonth = wageMonth
    showWageForm = false
    msg = "✅ \(wageMonth) 工资已保存（应发 \(money(wageGross)) · 实发 \(money(wageNet))）"
  }
  private func deleteWage() {
    commit { s in
      s["months"] = hqnArr(s, "months").filter { hqnStr($0, "yearMonth") != wageMonth }
    }
    loadWage(force: true)
    msg = "✅ \(wageMonth) 工资已删除"
  }

  // MARK: 债务 / 还款 / 人情 / 照片
  private func openNewDebt() {
    editingDebtId = 0
    dType = "receivable"; dParty = ""; dAmount = ""; dRepaid = ""; dNote = ""
    dStart = Date(); dDueText = ""
    cancelPendingPhotos(); sheetError = ""
    showDebtSheet = true
  }
  private func openEditDebt(_ d: [String: Any]) {
    editingDebtId = Int(hqnNum(d, "id"))
    dType = hqnStr(d, "type"); dParty = hqnStr(d, "party")
    dAmount = hqnMoney(hqnNum(d, "amount")); dRepaid = hqnMoney(hqnNum(d, "repaid"))
    dNote = hqnStr(d, "note")
    dStart = hqnParseDate(hqnStr(d, "startDate")) ?? Date()
    dDueText = hqnStr(d, "dueDate")
    sheetError = ""
    showDebtSheet = true
  }
  private func saveDebt() {
    let party = dParty.trimmingCharacters(in: .whitespaces)
    guard !party.isEmpty else { sheetError = "对方不能为空"; return }
    guard let amt = Double(dAmount), amt > 0 else {
      sheetError = "金额要填大于 0 的数字"; return
    }
    let due = dDueText.trimmingCharacters(in: .whitespaces)
    guard due.isEmpty || XZBLogic.isRealDay(due) else {
      sheetError = "约定期限要填真实日期 yyyy-MM-dd，或留空"; return
    }
    if !due.isEmpty, due < hqnFmtDate(dStart, "yyyy-MM-dd") {
      sheetError = "约定期限不能早于发生日期"; return
    }
    let repaid = min(max(Double(dRepaid) ?? 0, 0), amt)
    let pending = pendingPhotoFiles
    commit { s in
      var a = hqnArr(s, "debts")
      var debtId = editingDebtId
      if editingDebtId != 0, let i = a.firstIndex(where: { Int(hqnNum($0, "id")) == editingDebtId }) {
        a[i]["type"] = dType; a[i]["party"] = party; a[i]["amount"] = amt
        a[i]["repaid"] = repaid; a[i]["note"] = dNote
        a[i]["startDate"] = hqnFmtDate(dStart, "yyyy-MM-dd"); a[i]["dueDate"] = due
        a[i]["closed"] = repaid >= amt
      } else {
        debtId = nextId("debts", in: s)
        a.append(["id": debtId, "type": dType, "party": party, "amount": amt,
                  "repaid": repaid, "note": dNote,
                  "startDate": hqnFmtDate(dStart, "yyyy-MM-dd"), "dueDate": due,
                  "createdAt": hqnNowMs(), "closed": repaid >= amt, "images": ""])
      }
      s["debts"] = a
      // 新增当场加的借条照片挂到新债务
      if !pending.isEmpty {
        var photos = hqnArr(s, "photos")
        for f in pending {
          photos.append(["debtId": debtId, "name": "", "createdAt": hqnNowMs(), "file": f])
        }
        s["photos"] = photos
      }
    }
    pendingPhotoFiles = []; sheetError = ""
    showDebtSheet = false
    msg = "✅ 债务已保存" + (pending.isEmpty ? "" : "（含借条照片 \(pending.count) 张）")
  }
  private func closeDebt(_ id: Int) {
    commit { s in
      s["debts"] = hqnArr(s, "debts").map { d in
        guard Int(hqnNum(d, "id")) == id else { return d }
        var x = d; x["repaid"] = hqnNum(d, "amount"); x["closed"] = true; return x
      }
    }
  }
  private func deleteDebt(_ id: Int) {
    for p in photosOf(kind: "debt", refId: id) { XZBPhotoStore.remove(file: hqnStr(p, "file")) }
    commit { s in
      s["debts"] = hqnArr(s, "debts").filter { Int(hqnNum($0, "id")) != id }
      s["repayments"] = hqnArr(s, "repayments").filter { Int(hqnNum($0, "debtId")) != id }
      s["photos"] = hqnArr(s, "photos").filter { Int(hqnNum($0, "debtId")) != id }
    }
  }
  private func saveRepayment() {
    guard let debt = debts.first(where: { Int(hqnNum($0, "id")) == repayDebtId }) else { return }
    let remain = hqnNum(debt, "amount") - hqnNum(debt, "repaid")
    guard let v = Double(repayAmount), v > 0 else { sheetError = "还款金额要大于 0"; return }
    guard v <= remain + 0.001 else { sheetError = "还款不能超过剩余待还 \(money(remain))"; return }
    commit { s in
      var reps = hqnArr(s, "repayments")
      reps.append(["id": nextId("repayments", in: s), "debtId": repayDebtId, "amount": v,
                   "date": hqnToday(), "note": repayNote, "createdAt": hqnNowMs()])
      s["repayments"] = reps
      s["debts"] = hqnArr(s, "debts").map { d in
        guard Int(hqnNum(d, "id")) == repayDebtId else { return d }
        var x = d
        let newRepaid = min(hqnNum(d, "repaid") + v, hqnNum(d, "amount"))
        x["repaid"] = newRepaid
        x["closed"] = newRepaid >= hqnNum(d, "amount")
        return x
      }
    }
    sheetError = ""
    showRepaySheet = false
    msg = "✅ 已记录还款 \(money(v))"
  }
  private func deleteRepayment(_ id: Int) {
    guard let rep = repayments.first(where: { Int(hqnNum($0, "id")) == id }) else { return }
    let debtId = Int(hqnNum(rep, "debtId"))
    let amt = hqnNum(rep, "amount")
    commit { s in
      s["repayments"] = hqnArr(s, "repayments").filter { Int(hqnNum($0, "id")) != id }
      s["debts"] = hqnArr(s, "debts").map { d in
        guard Int(hqnNum(d, "id")) == debtId else { return d }
        var x = d
        let newRepaid = max(0, hqnNum(d, "repaid") - amt)
        x["repaid"] = newRepaid
        x["closed"] = newRepaid >= hqnNum(d, "amount")
        return x
      }
    }
  }
  private func openNewGift() {
    editingGiftId = 0
    gName = ""; gAmount = ""; gType = "gift_out"; gDate = Date()
    gReason = ""; gRelation = ""; gLedgerId = 0; gNote = ""
    cancelPendingPhotos(); sheetError = ""
    showGiftSheet = true
  }
  private func openEditGift(_ g: [String: Any]) {
    editingGiftId = Int(hqnNum(g, "id"))
    gName = hqnStr(g, "name"); gAmount = hqnMoney(hqnNum(g, "amount"))
    gType = hqnStr(g, "type")
    gDate = hqnParseDate(hqnStr(g, "day")) ?? Date()
    gReason = hqnStr(g, "reason"); gRelation = hqnStr(g, "relation")
    gLedgerId = Int(hqnNum(g, "ledgerId")); gNote = hqnStr(g, "note")
    sheetError = ""
    showGiftSheet = true
  }
  private func saveGift() {
    let name = gName.trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty else { sheetError = "姓名不能为空"; return }
    guard let amt = Double(gAmount), amt > 0 else {
      sheetError = "金额要填大于 0 的数字"; return
    }
    let ledgerId = gLedgerId != 0 ? gLedgerId
      : (currentLedgerId != 0 ? currentLedgerId
         : (ledgers.first.map { Int(hqnNum($0, "id")) } ?? 1))
    let pending = pendingPhotoFiles
    commit { s in
      var a = hqnArr(s, "gifts")
      var giftId = editingGiftId
      if editingGiftId != 0, let i = a.firstIndex(where: { Int(hqnNum($0, "id")) == editingGiftId }) {
        a[i]["name"] = name; a[i]["amount"] = amt; a[i]["type"] = gType
        a[i]["day"] = hqnFmtDate(gDate, "yyyy-MM-dd"); a[i]["reason"] = gReason
        a[i]["relation"] = gRelation; a[i]["ledgerId"] = ledgerId; a[i]["note"] = gNote
      } else {
        giftId = nextId("gifts", in: s)
        a.append(["id": giftId, "name": name, "amount": amt, "type": gType,
                  "day": hqnFmtDate(gDate, "yyyy-MM-dd"), "reason": gReason,
                  "relation": gRelation, "ledgerId": ledgerId, "note": gNote,
                  "createdAt": hqnNowMs(), "images": ""])
      }
      s["gifts"] = a
      if !pending.isEmpty {
        var photos = hqnArr(s, "giftPhotos")
        for f in pending {
          photos.append(["giftId": giftId, "name": "", "createdAt": hqnNowMs(), "file": f])
        }
        s["giftPhotos"] = photos
      }
    }
    pendingPhotoFiles = []; sheetError = ""
    showGiftSheet = false
    msg = "✅ 人情已保存" + (pending.isEmpty ? "" : "（含凭证照片 \(pending.count) 张）")
  }
  private func deleteGift(_ id: Int) {
    for p in photosOf(kind: "gift", refId: id) { XZBPhotoStore.remove(file: hqnStr(p, "file")) }
    commit { s in
      s["gifts"] = hqnArr(s, "gifts").filter { Int(hqnNum($0, "id")) != id }
      s["giftPhotos"] = hqnArr(s, "giftPhotos").filter { Int(hqnNum($0, "giftId")) != id }
    }
  }
  private func addGiftOption(key: String) {
    let v = (giftOptionTexts[key] ?? "").trimmingCharacters(in: .whitespaces)
    guard !v.isEmpty else { return }
    commit { s in
      var p = s["prefs"] as? [String: Any] ?? [:]
      var list = hqnStrArr(p, key)
      if !list.contains(v) { list.append(v) }
      p[key] = list
      s["prefs"] = p
    }
    giftOptionTexts[key] = ""
  }
  private func removeGiftOption(key: String, value: String) {
    commit { s in
      var p = s["prefs"] as? [String: Any] ?? [:]
      p[key] = hqnStrArr(p, key).filter { $0 != value }
      s["prefs"] = p
    }
  }
  private func addPhoto(image: UIImage) {
    guard photoTargetId != 0, !photoTargetKind.isEmpty else { return }
    let isPending = photoTargetKind == "pending"
    // 压缩到最长边 1600，JPEG 0.8，控制备份体积
    let maxSide: CGFloat = 1600
    let scale = min(1, maxSide / max(image.size.width, image.size.height))
    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
    let renderer = UIGraphicsImageRenderer(size: size)
    let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    guard let data = resized.jpegData(compressionQuality: 0.8),
          let file = XZBPhotoStore.save(data: data) else {
      sheetError = "照片保存失败"; msg = sheetError; return
    }
    if isPending {
      pendingPhotoFiles.append(file)
      msg = "✅ 照片已添加，保存后挂到这条记录"
      return
    }
    let kind = photoTargetKind, refId = photoTargetId
    commit { s in
      if kind == "debt" {
        var a = hqnArr(s, "photos")
        a.append(["debtId": refId, "name": "", "createdAt": hqnNowMs(), "file": file])
        s["photos"] = a
      } else {
        var a = hqnArr(s, "giftPhotos")
        a.append(["giftId": refId, "name": "", "createdAt": hqnNowMs(), "file": file])
        s["giftPhotos"] = a
      }
    }
    msg = "✅ 照片已添加（随 JSON 备份）"
  }
  private func deletePhoto(kind: String, file: String) {
    XZBPhotoStore.remove(file: file)
    commit { s in
      let section = kind == "debt" ? "photos" : "giftPhotos"
      s[section] = hqnArr(s, section).filter { hqnStr($0, "file") != file }
    }
  }
}
