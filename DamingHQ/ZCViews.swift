import SwiftUI
import UniformTypeIdentifiers
import CommonCrypto
import Security
import AVFoundation
import CryptoKit

// ---------- DMExport：导出交付（UIKit 直呈，绕开 SwiftUI 同视图多 sheet 冲突） ----------
// 根因：同一视图挂多个 .sheet/confirmationDialog/fileImporter 时 SwiftUI 只可靠呈现其中一个，
// 其余静默丢弃——点导出/输完密码后分享面板不弹、毫无反馈。导出一律走 UIKit 从最顶层 VC 直呈：
// 先弹「导出已生成」多通道菜单（系统分享 / 存到「文件」/ 复制内容），任何一步失败都回提示，不哑火。
// 文件大小统一格式（全仓唯一口径）：B/KB/MB/GB/TB 自适应，1024 进制。
// 旧版各处手写只到 KB（大文件显 102400.0 KB）或只到 MB，现统一走这里。
enum HQFileSize {
  static func format(_ bytes: Int64) -> String {
    if bytes < 0 { return "大小未知" }
    if bytes < 1024 { return "\(bytes) B" }
    let units = ["KB", "MB", "GB", "TB"]
    var v = Double(bytes) / 1024
    var i = 0
    while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
    return String(format: "%.1f %@", v, units[i])
  }
  static func format(_ bytes: Int) -> String { format(Int64(bytes)) }
}
// 导出/下载临时文件清理：交付后 1 小时删（分享/存文件窗口足够，过期可再点导出
// 重新生成）；启动时清 >24 小时旧临时文件（含上次没删成的）。只动本 App
// temporaryDirectory 顶层普通文件与 mx-backup-export 子目录，不碰 Documents
// 里的下载成品与业务数据。
enum HQTempCleanup {
  static func scheduleDelete(_ url: URL, after seconds: TimeInterval = 3600) {
    let tmp = FileManager.default.temporaryDirectory.standardizedFileURL.path
    guard url.standardizedFileURL.path.hasPrefix(tmp + "/") else { return }
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
      try? FileManager.default.removeItem(at: url)
    }
  }
  static func cleanupExpired(maxAge: TimeInterval = 24 * 3600) {
    let fm = FileManager.default
    guard let items = try? fm.contentsOfDirectory(
      at: fm.temporaryDirectory,
      includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])
    else { return }
    for url in items {
      let vals = try? url.resourceValues(
        forKeys: [.contentModificationDateKey, .isRegularFileKey])
      let age = Date().timeIntervalSince(vals?.contentModificationDate ?? Date())
      if vals?.isRegularFile == true {
        if age > maxAge { try? fm.removeItem(at: url) }
      } else if url.lastPathComponent == "mx-backup-export" {
        // 密匣备份临时子目录：>10 分钟清（与 MXStore.cleanupOldBackupTemps 同口径）
        for sub in (try? fm.contentsOfDirectory(
          at: url, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
          let mod = (try? sub.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate ?? Date()
          if Date().timeIntervalSince(mod) > 600 { try? fm.removeItem(at: sub) }
        }
      }
    }
  }
}
// picker delegate 保活登记表：旧版单例槽 current，第二个 picker 打开会覆盖
// 第一个 delegate（UIDocumentPicker.delegate 是弱引用）→ 第一个回调丢失/串话。
// 改按实例登记、各自回调后只摘自己，多个 picker 并存互不干扰。
final class DMExportPickerDelegate: NSObject, UIDocumentPickerDelegate {
  static var active: [ObjectIdentifier: DMExportPickerDelegate] = [:]
  var onMsg: (String) -> Void = { _ in }
  func register() { Self.active[ObjectIdentifier(self)] = self }
  private func unregister() { Self.active[ObjectIdentifier(self)] = nil }
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    onMsg("✅ 已保存到「文件」App"); unregister()
  }
  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    onMsg("已取消保存，文件还在，可再点导出"); unregister()
  }
}
enum DMExport {
  static func topVC() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let win = scenes.flatMap { $0.windows }.first { $0.isKeyWindow } ?? scenes.first?.windows.first
    var vc = win?.rootViewController
    while let presented = vc?.presentedViewController { vc = presented }
    if let nav = vc as? UINavigationController { vc = nav.visibleViewController ?? vc }
    if let tab = vc as? UITabBarController { vc = tab.selectedViewController ?? vc }
    while let presented = vc?.presentedViewController { vc = presented }
    return vc
  }
  static func present(_ vc: UIViewController, _ onMsg: @escaping (String) -> Void, attempt: Int = 0) {
    DispatchQueue.main.async {
      guard let top = topVC() else { onMsg("⚠️ 面板没打开，请再点一次"); return }
      // 顶层 VC 正在关闭/打开、或已在呈现别的面板（如文件选择器刚关、密码门刚退、
      // alert/sheet 未退完）时直接 present 会被系统吞掉哑火：稍等重试；重试耗尽
      // 也不硬 present（必被吞），回显失败让用户再点。
      if top.isBeingDismissed || top.isBeingPresented || top.presentedViewController != nil {
        if attempt < 12 {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            present(vc, onMsg, attempt: attempt + 1)
          }
        } else {
          onMsg("⚠️ 面板没打开（上一个弹窗还没退完），请再点一次")
        }
        return
      }
      if let pop = vc.popoverPresentationController {
        pop.sourceView = top.view
        pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
        pop.permittedArrowDirections = []
      }
      top.present(vc, animated: true)
    }
  }
  /// 写文件并校验存在且 >0 字节才算成功（防 ShareLink/导出假成功：旧文件残留冒充新文件）
  static func writeVerified(_ data: Data, to url: URL) -> Bool {
    do {
      try data.write(to: url, options: [.atomic])
      let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
      return size > 0 && size == data.count
    } catch { return false }
  }
  static func fileOK(_ url: URL?) -> Bool {
    guard let url, FileManager.default.fileExists(atPath: url.path) else { return false }
    return ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0) > 0
  }
  /// 多通道交付已生成文件：系统分享 / 存到「文件」/ 复制内容（文本类）
  static func deliver(_ url: URL?, _ onMsg: @escaping (String) -> Void) {
    guard let url, fileOK(url) else {
      onMsg("⚠️ 导出失败：文件没生成或为空，请重试"); return
    }
    let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
    let sizeText = bytes.map { HQFileSize.format($0) } ?? "大小未知"
    HQTempCleanup.scheduleDelete(url)  // 临时导出 1 小时后删，不长期躺 temp
    onMsg("✅ 已生成 \(url.lastPathComponent)（\(sizeText)），选分享或存到「文件」")
    let alert = UIAlertController(title: "导出已生成",
      message: "\(url.lastPathComponent)（\(sizeText)）\n选一种方式拿走文件",
      preferredStyle: .actionSheet)
    alert.addAction(UIAlertAction(title: "系统分享（微信/邮件/AirDrop）", style: .default) { _ in
      let act = UIActivityViewController(activityItems: [url], applicationActivities: nil)
      act.completionWithItemsHandler = { _, done, _, _ in
        onMsg(done ? "✅ 已分享 \(url.lastPathComponent)" : "已取消分享，文件还在，可再点导出")
      }
      present(act, onMsg)
    })
    alert.addAction(UIAlertAction(title: "存到「文件」App", style: .default) { _ in
      let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
      let delegate = DMExportPickerDelegate(); delegate.onMsg = onMsg
      delegate.register()
      picker.delegate = delegate
      present(picker, onMsg)
    })
    let ext = url.pathExtension.lowercased()
    if ["csv", "tsv", "txt", "json", "html"].contains(ext) {
      // 复制上限保护：先按文件字节数闸门（≤1MB 才读），大文件不整读进内存；
      // 旧版先 String(contentsOf:) 整读再判字数，几十 MB 导出点开菜单就吃满内存。
      if let bytes, bytes <= 1_000_000,
         let text = try? String(contentsOf: url, encoding: .utf8), text.count < 200000 {
        alert.addAction(UIAlertAction(title: "复制文件内容", style: .default) { _ in
          UIPasteboard.general.string = text
          onMsg("✅ 内容已复制，可粘贴到微信/备忘录")
        })
      } else {
        alert.addAction(UIAlertAction(title: "复制文件内容（超上限）", style: .default) { _ in
          onMsg("⚠️ 文件 \(sizeText) 超过复制上限（1MB / 20 万字），未整读复制；请用系统分享或存到「文件」")
        })
      }
    }
    alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
      onMsg("已取消，文件已生成，可再点导出拿走")
    })
    present(alert, onMsg)
  }
  /// 操作密码门（UIKit 直呈，不占 SwiftUI sheet 名额）：校验统一走
  /// ZCOpPassword.verifyOpPassword（用户自设加盐哈希存 Keychain）。
  /// 尚未设置时走首次迁移：输旧口令验证后必须设置新操作密码，设置成功才继续原操作。
  static func gate(title: String,
                   onPass: @escaping () -> Void, onMsg: @escaping (String) -> Void) {
    let setup = !ZCOpPassword.hasOpPassword
    let alert = UIAlertController(title: title,
      message: setup
        ? "尚未设置操作密码。请输入旧口令验证身份，随后必须设置新的操作密码（4–12 位数字，设置后旧口令失效）。"
        : "需验证操作密码，防止误触",
      preferredStyle: .alert)
    alert.addTextField { tf in
      tf.placeholder = setup ? "旧口令" : "操作密码"
      tf.isSecureTextEntry = true; tf.keyboardType = .numberPad
    }
    if setup {
      alert.addTextField { tf in tf.placeholder = "新操作密码（4–12 位数字）"; tf.isSecureTextEntry = true; tf.keyboardType = .numberPad }
      alert.addTextField { tf in tf.placeholder = "再输一次新密码"; tf.isSecureTextEntry = true; tf.keyboardType = .numberPad }
    }
    alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in onMsg("已取消\(title)") })
    alert.addAction(UIAlertAction(title: setup ? "设置新密码并继续" : "验证", style: .default) { _ in
      let fields = alert.textFields ?? []
      let input = fields.first?.text ?? ""
      switch ZCOpPassword.verifyOpPassword(input) {
      case .ok:
        onMsg("正在处理…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { onPass() } // 等密码门 alert 退完再 present 分享面板
      case .legacy:
        // 旧口令只作一次性迁移验证：必须当场设置新密码，设置成功才继续
        let new = fields.count > 1 ? (fields[1].text ?? "") : ""
        let again = fields.count > 2 ? (fields[2].text ?? "") : ""
        guard ZCOpPassword.isValidOpPassword(new) else {
          onMsg("⚠️ 新操作密码须为 4–12 位数字，\(title)未执行，请重试设置"); return
        }
        guard new == again else {
          onMsg("⚠️ 两次新密码不一致，\(title)未执行，请重试设置"); return
        }
        guard ZCOpPassword.setOpPassword(new) else {
          onMsg("⚠️ 操作密码保存失败，\(title)未执行"); return
        }
        onMsg("✅ 操作密码已设置（旧口令已失效），正在处理…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { onPass() }
      case .fail:
        onMsg(setup ? "⚠️ 旧口令不对，\(title)未执行" : "⚠️ 密码不对，\(title)未执行")
      }
    })
    present(alert, onMsg)
  }
  /// 兼容旧调用签名（油管家等）：verify 参数不再使用，校验一律收敛到 verifyOpPassword。
  static func gate(title: String, verify: @escaping (String) -> Bool,
                   onPass: @escaping () -> Void, onMsg: @escaping (String) -> Void) {
    _ = verify
    gate(title: title, onPass: onPass, onMsg: onMsg)
  }
  static func confirm(title: String, message: String, destructive: Bool = true,
                      onYes: @escaping () -> Void, onMsg: @escaping (String) -> Void) {
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in onMsg("已取消") })
    alert.addAction(UIAlertAction(title: "确定", style: destructive ? .destructive : .default) { _ in onYes() })
    present(alert, onMsg)
  }
  /// 选导入文件（UIKit 直呈，不占 SwiftUI fileImporter 名额，避免同视图多呈现叠挂哑火）
  static func pickJSON(_ onPick: @escaping (URL) -> Void, _ onMsg: @escaping (String) -> Void) {
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json, .data])
    let delegate = DMImportPickerDelegate(); delegate.onPick = onPick; delegate.onMsg = onMsg
    delegate.register()
    picker.delegate = delegate
    present(picker, onMsg)
  }
}
final class DMImportPickerDelegate: NSObject, UIDocumentPickerDelegate {
  static var active: [ObjectIdentifier: DMImportPickerDelegate] = [:]
  var onPick: (URL) -> Void = { _ in }
  var onMsg: (String) -> Void = { _ in }
  func register() { Self.active[ObjectIdentifier(self)] = self }
  private func unregister() { Self.active[ObjectIdentifier(self)] = nil }
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    if let u = urls.first { onPick(u) } else { onMsg("已取消导入") }
    unregister()
  }
  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    onMsg("已取消导入"); unregister()
  }
}
// 同视图双 sheet 合并为单 sheet(item:) 用的标识（多 .sheet 叠挂会静默哑火）
enum ZCPhotoSheet: Identifiable {
  case camera, library
  var id: Int { self == .camera ? 0 : 1 }
}
enum ZCPickSheet: Identifiable {
  case picker, imageSearch
  var id: Int { self == .picker ? 0 : 1 }
}
#if canImport(Vision)
import Vision
#endif

// 安卓版 11.95 配色：主色 #2563eb / 背景 #f6f7f9 / 文字 #1f2937 / 红 #dc2626 / 绿 #16a34a / 橙 #f59e0b
// 深色适配（P1）：背景/卡片/文字/浅蓝底改语义动态色，浅色下与安卓原色一致、深色下自动翻转不破版。
extension Color {
  static let dmBlue = Color(red: 37/255, green: 99/255, blue: 235/255)
  static let dmBg = Color(UIColor { tc in
    tc.userInterfaceStyle == .dark
      ? UIColor(red: 16/255, green: 18/255, blue: 24/255, alpha: 1)
      : UIColor(red: 246/255, green: 247/255, blue: 249/255, alpha: 1)
  })
  static let dmCardBg = Color(UIColor { tc in
    tc.userInterfaceStyle == .dark
      ? UIColor(red: 30/255, green: 33/255, blue: 42/255, alpha: 1)
      : UIColor.white
  })
  static let dmText = Color(UIColor { tc in
    tc.userInterfaceStyle == .dark
      ? UIColor(red: 235/255, green: 238/255, blue: 245/255, alpha: 1)
      : UIColor(red: 31/255, green: 41/255, blue: 55/255, alpha: 1)
  })
  static let dmRed = Color(red: 220/255, green: 38/255, blue: 38/255)
  static let dmGreen = Color(red: 22/255, green: 163/255, blue: 74/255)
  static let dmOrange = Color(red: 245/255, green: 158/255, blue: 11/255)
  static let dmLight = Color(UIColor { tc in
    tc.userInterfaceStyle == .dark
      ? UIColor(red: 30/255, green: 45/255, blue: 80/255, alpha: 1)
      : UIColor(red: 238/255, green: 244/255, blue: 255/255, alpha: 1)
  })
  static let dmGrayBtn = Color(UIColor { tc in
    tc.userInterfaceStyle == .dark
      ? UIColor(red: 52/255, green: 56/255, blue: 66/255, alpha: 1)
      : UIColor(red: 229/255, green: 231/255, blue: 235/255, alpha: 1)
  })
}
func ZCthemeColor() -> Color {
  switch UserDefaults.standard.string(forKey: "dmTheme") ?? "现版蓝" {
  case "工地橙": return Color(red: 234/255, green: 88/255, blue: 12/255)
  case "深海军": return Color(red: 30/255, green: 58/255, blue: 138/255)
  default: return Color.dmBlue
  }
}
extension View {
  func dmCard() -> some View {
    self.padding(14).frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.dmCardBg).cornerRadius(14)
  }
}
func ZCblueBtn(_ t: String) -> some View {
  Text(t).font(.headline).foregroundColor(.white)
    .frame(maxWidth: .infinity).padding(.vertical, 14)
    .background(Color.dmBlue).cornerRadius(10)
}
func ZCgrayBtn(_ t: String) -> some View {
  Text(t).foregroundColor(Color.dmText)
    .frame(maxWidth: .infinity).padding(.vertical, 13)
    .background(Color.dmGrayBtn).cornerRadius(6)
}
func ZCoutlineBtn(_ t: String) -> some View {
  Text(t).foregroundColor(Color.dmBlue)
    .frame(maxWidth: .infinity).padding(.vertical, 12)
    .background(Color.dmLight).cornerRadius(10)
    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.dmBlue.opacity(0.6)))
}

// ---------- 共享组件（批量/三段签/字段对齐） ----------
func ZCbadge(_ t: String, _ c: Color) -> some View {
  Text(t).font(.system(size: 12, weight: .semibold)).foregroundColor(c)
    .padding(.horizontal, 9).padding(.vertical, 3)
    .background(c.opacity(0.13)).cornerRadius(12)
}
// 导出单元格净化：去分隔符/换行，公式开头加单引号防表格公式注入
func ZCexportCell(_ v: String, sep: String) -> String {
  var t = v.replacingOccurrences(of: sep, with: " ")
    .replacingOccurrences(of: "\r", with: " ")
    .replacingOccurrences(of: "\n", with: " ")
  if let f = t.first, "=+-@".contains(f) { t = "'" + t }
  return t
}
// 历史值 chips：点选填入（经手人/领用人/单位可选，不必手打）
struct ZCHistoryChips: View {
  var values: [String]
  @Binding var text: String
  var body: some View {
    if !values.isEmpty {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(values, id: \.self) { v in
            Button(v) { text = v }
              .font(.system(size: 13))
              .foregroundColor(text == v ? .white : Color.dmBlue)
              .padding(.horizontal, 11).padding(.vertical, 5)
              .background(text == v ? Color.dmBlue : Color.dmLight).cornerRadius(14)
          }
        }.padding(.vertical, 2)
      }
    }
  }
}
// 三段签（工具借还/药品领用/预测四类共用形态：选中蓝底白字）
struct ZCSegTabs: View {
  var titles: [String]
  @Binding var sel: Int
  var body: some View {
    HStack(spacing: 0) {
      ForEach(Array(titles.enumerated()), id: \.offset) { i, t in
        Button { sel = i } label: {
          Text(t).font(.system(size: 15, weight: sel == i ? .semibold : .regular))
            .foregroundColor(sel == i ? .white : Color.dmText)
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(sel == i ? Color.dmBlue : Color.dmGrayBtn)
        }.buttonStyle(.plain)
      }
    }.cornerRadius(10)
  }
}
// 档案位置：规格行位置优先，其次档案位置（调拨/废旧「档案位置」列）
func ZCarchiveLocation(_ s: ZCStore, _ mat: ZCRow, _ spec: ZCRow?) -> String {
  let a = (spec?["location"]?.s ?? "").trimmingCharacters(in: .whitespaces)
  if !a.isEmpty { return a }
  let b = (mat["location"]?.s ?? "").trimmingCharacters(in: .whitespaces)
  return b.isEmpty ? "未填" : b
}
// 各仓库存一行：只列有量仓（含未分仓），无量明说
@MainActor func ZCwhStockText(_ s: ZCStore, _ matUuid: String, _ specKey: String,
                   _ sc: [String:[String:[String:Double]]], _ unit: String) -> String {
  let byWh = sc[matUuid]?[specKey] ?? [:]
  let parts = byWh.filter { abs($0.value) > 0.0005 }
    .sorted { s.whName($0.key) < s.whName($1.key) }
    .map { (s.whName($0.key).isEmpty ? "未分仓" : s.whName($0.key)) + " " + ZCfmtQ($0.value) + unit }
  return parts.isEmpty ? "各仓均无库存" : "各仓库存：" + parts.joined(separator: " · ")
}
func ZCspecDisplayName(_ spec: ZCRow?, _ mat: ZCRow) -> String {
  let n = (spec?["spec"]?.s ?? spec?["name"]?.s ?? mat["spec"]?.s ?? "")
    .trimmingCharacters(in: .whitespaces)
  return n.isEmpty ? "未填规格" : n
}
func ZCisDefaultSpec(_ spec: ZCRow?) -> Bool {
  spec?["isDefault"] == .bool(true) || spec?["default"] == .bool(true)
}
func ZCunitOf(_ spec: ZCRow?, _ mat: ZCRow) -> String {
  let u = spec?["unit"]?.s ?? ""
  return u.isEmpty ? (mat["unit"]?.s ?? "") : u
}
// 默认仓选择：出库类首个有量仓，入库规格仓→档案默认仓（与原单条表单口径一致）
@MainActor func ZCdefaultWh(_ s: ZCStore, _ mat: ZCRow, _ spec: ZCRow?, outbound: Bool,
                 cells: [String:[String:Double]]) -> String {
  if outbound {
    if let w = s.warehousesByName.first(where: {
      (cells[mat["uuid"]?.s ?? ""]?[$0["uuid"]?.s ?? ""] ?? 0) > 0
    }) { return w["uuid"]?.s ?? "" }
  }
  let spWh = spec?["warehouseUuid"]?.s ?? ""
  if !spWh.isEmpty { return spWh }
  let def = mat["defaultWarehouseUuid"]?.s ?? ""
  if !def.isEmpty { return def }
  return s.warehousesByName.first?["uuid"]?.s ?? ""
}

// 已选清单一行（出入库/工具/药品批量共用）
struct ZCPickItem: Identifiable {
  var id = UUID()
  var matUuid: String
  var specUuid: String = ""
  var wh: String = ""
  var qtyText: String = ""
  var location: String = ""
  var qty: Double { let v = Double(qtyText) ?? 0; return v.isFinite ? v : 0 }
}
// 已选清单的规格×货架键集合（选择器标「已在清单」、防同格重复加行）
@MainActor func ZCpickShelfKeys(_ s: ZCStore, _ items: [ZCPickItem]) -> Set<String> {
  Set(items.map { item in
    let m = s.materialsByUuid()[item.matUuid]
    let key = item.specUuid.isEmpty ? s.specKeyOf(m?["spec"]?.s ?? "") : item.specUuid
    return ZCshelfNeedKey(mat: item.matUuid, spec: key, wh: item.wh)
  })
}
// 同规格另一货架：找该规格下一个有量且未在清单的货架，拆一行加入；没有则提示
@MainActor func ZCaddAnotherShelf(_ s: ZCStore, items: inout [ZCPickItem], like item: ZCPickItem) -> String {
  let m = s.materialsByUuid()[item.matUuid]
  let key = item.specUuid.isEmpty ? s.specKeyOf(m?["spec"]?.s ?? "") : item.specUuid
  let whNames = Dictionary(uniqueKeysWithValues:
    s.warehouses.map { ($0["uuid"]?.s ?? "", $0["name"]?.s ?? "") })
  let shelves = ZCshelfStocks(byWh: s.specCells()[item.matUuid]?[key] ?? [:], whNames: whNames)
  let taken = ZCpickShelfKeys(s, items)
  guard let next = shelves.first(where: {
    !taken.contains(ZCshelfNeedKey(mat: item.matUuid, spec: key, wh: $0.wh))
  }) else { return "该规格没有其他有库存的货架了" }
  var copy = item
  copy.id = UUID(); copy.wh = next.wh; copy.qtyText = ""
  items.append(copy)
  return ""
}
// 已选行编辑器：名称/规格★/档案位置/各仓库存/仓库/数量/删除
struct ZCPickItemRow: View {
  @EnvironmentObject var s: ZCStore
  @Binding var item: ZCPickItem
  var sc: [String:[String:[String:Double]]]
  var showLocation: Bool = false
  var outbound: Bool = false        // 出库/领用/借出：行带货架+该货架库存，超量即时拦提示
  var onAddShelf: (() -> Void)? = nil  // 同规格再加一个货架行（多货架拆行）
  var onDelete: () -> Void
  var body: some View {
    let mat = s.materialsByUuid()[item.matUuid]
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 2) {
          Text(mat?["name"]?.s ?? "（档案已删）").font(.system(size: 16, weight: .semibold))
            .foregroundColor(Color.dmText)
          if let m = mat {
            let spec = s.specRow(forKey: item.specUuid, matUuid: item.matUuid)
            Text("规格 \(ZCspecDisplayName(spec, m))\(ZCisDefaultSpec(spec) ? " ★默认" : "")"
                 + " · 档案位置 \(ZCarchiveLocation(s, m, spec))")
              .font(.system(size: 13)).foregroundColor(.secondary)
            Text(ZCwhStockText(s, item.matUuid,
                               item.specUuid.isEmpty ? s.specKeyOf(m["spec"]?.s ?? "") : item.specUuid,
                               sc, ZCunitOf(spec, m)))
              .font(.system(size: 13)).foregroundColor(Color.dmBlue)
            if outbound {
              let key = item.specUuid.isEmpty ? s.specKeyOf(m["spec"]?.s ?? "") : item.specUuid
              let shelfQty = s.specAt(item.matUuid, key, item.wh, sc)
              Text("货架 \(s.whName(item.wh).isEmpty ? "未选" : s.whName(item.wh))"
                   + " · 该货架库存 \(ZCfmtQ(shelfQty))\(ZCunitOf(spec, m))"
                   + " · 规格总库存 \(ZCfmtQ(s.specTotal(item.matUuid, key, sc)))\(ZCunitOf(spec, m))")
                .font(.system(size: 13, weight: .semibold)).foregroundColor(Color.dmText)
              if item.qty > 0 && ZCshelfOverQty(need: item.qty, stock: shelfQty) {
                Text("⚠ 超过该货架库存 \(ZCfmtQ(shelfQty))\(ZCunitOf(spec, m))，最多出 \(ZCfmtQ(max(0, shelfQty)))\(ZCunitOf(spec, m))，提交会被拦下")
                  .font(.system(size: 13, weight: .semibold)).foregroundColor(Color.dmRed)
              }
            }
          }
        }
        Spacer()
        Button { onDelete() } label: {
          Text("删除").font(.system(size: 13)).foregroundColor(Color.dmRed)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Color.dmRed.opacity(0.12)).cornerRadius(8)
        }.buttonStyle(.plain)
      }
      HStack(spacing: 10) {
        Picker(outbound ? "货架" : "仓库", selection: $item.wh) {
          Text(outbound ? "请选择货架" : "请选择仓库").tag("")
          ForEach(Array(s.warehousesByName.enumerated()), id: \.offset) { _, w in
            if outbound, let m = mat {
              let key = item.specUuid.isEmpty ? s.specKeyOf(m["spec"]?.s ?? "") : item.specUuid
              let q = s.specAt(item.matUuid, key, w["uuid"]?.s ?? "", sc)
              Text("\(w["name"]?.s ?? "")（库存 \(ZCfmtQ(q))）").tag(w["uuid"]?.s ?? "")
            } else {
              Text(w["name"]?.s ?? "").tag(w["uuid"]?.s ?? "")
            }
          }
        }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: 4) {
          TextField("数量", text: $item.qtyText).keyboardType(.decimalPad)
            .textFieldStyle(.roundedBorder).frame(width: 92)
          Text(mat.map { ZCunitOf(s.specRow(forKey: item.specUuid, matUuid: item.matUuid), $0) } ?? "")
            .font(.system(size: 14)).foregroundColor(.secondary)
        }
      }
      if showLocation {
        TextField("位置（货位，可空随档案）", text: $item.location)
          .textFieldStyle(.roundedBorder)
      }
      if outbound, let onAddShelf {
        Button { onAddShelf() } label: {
          Text("+ 同规格从另一货架出（拆一行分别填数量）")
            .font(.system(size: 13)).foregroundColor(Color.dmBlue)
        }.buttonStyle(.plain)
      }
    }.padding(.vertical, 4)
  }
}

// 物资选择器（泛搜索索引即时过滤；多规格再选规格，默认规格★标示）
struct ZCMaterialPickerView: View {
  @EnvironmentObject var s: ZCStore
  var title: String = "添加物资"
  var medOnly: Bool = false
  var hideZeroStock: Bool = false
  var shelfOut: Bool = false   // 出库/领用：按规格×货架拆开多选（单货架直达不拆）
  var existingKeys: Set<String> = []  // 已在清单的 物资|规格|货架，防重复加行
  var onPickShelf: ((ZCRow, ZCRow?, String) -> Void)? = nil
  var onPick: (ZCRow, ZCRow?) -> Void
  @Environment(\.dismiss) var dismiss
  @State var q = ""
  @State var pendingMat: ZCRow? = nil
  @State var checkedShelf: Set<String> = []  // 规格键|货架uuid
  @State var scanMsg = ""
  var body: some View {
    let cells = s.stockCells()
    let sc = s.specCells()
    NavigationView {
      List {
        Section {
          HStack(spacing: 10) {
            ZCScanButton(label: "📷 扫码找物资（按编码匹配）") { code in handleScan(code) }
            Spacer()
          }.listRowInsets(EdgeInsets())
          if !scanMsg.isEmpty {
            Text(scanMsg).font(.footnote).foregroundColor(Color.dmBlue)
          }
        }
        if let m = pendingMat, shelfOut {
          Section("选规格 × 货架（可多选）：\(m["name"]?.s ?? "")") {
            Text("勾选要从哪些货架出，每个货架在清单里单独一行填数量；超该货架库存会被拦下。")
              .font(.system(size: 13)).foregroundColor(.secondary)
            ForEach(Array(shelfGroups(m, sc).enumerated()), id: \.offset) { _, g in
              Text("规格 \(ZCspecDisplayName(g.spec, m))\(ZCisDefaultSpec(g.spec) ? " ★默认" : "")"
                   + " · 总库存 \(ZCfmtQ(g.total))\(ZCunitOf(g.spec, m))")
                .font(.system(size: 14, weight: .semibold)).foregroundColor(Color.dmText)
              ForEach(g.shelves) { sh in
                let ck = g.key + "|" + sh.wh
                let inList = existingKeys.contains(
                  ZCshelfNeedKey(mat: m["uuid"]?.s ?? "", spec: g.key, wh: sh.wh))
                Button {
                  if checkedShelf.contains(ck) { checkedShelf.remove(ck) }
                  else { checkedShelf.insert(ck) }
                } label: {
                  HStack {
                    Text(inList ? "✓" : (checkedShelf.contains(ck) ? "☑" : "☐"))
                      .foregroundColor(inList ? Color.dmBlue : Color.dmText)
                    Text("\(s.whName(sh.wh).isEmpty ? "未分仓" : s.whName(sh.wh))")
                      .foregroundColor(Color.dmText)
                    Spacer()
                    Text(inList ? "已在清单" : "该货架库存 \(ZCfmtQ(sh.qty))\(ZCunitOf(g.spec, m))")
                      .font(.system(size: 13)).foregroundColor(.secondary)
                  }
                }.disabled(inList)
              }
              if g.shelves.isEmpty {
                Text("该规格各货架均无库存").font(.system(size: 13)).foregroundColor(.secondary)
              }
            }
            Button {
              confirmShelf(m, sc)
            } label: {
              Text("加入所选货架（\(checkedShelf.count) 行）")
                .font(.system(size: 15, weight: .semibold)).foregroundColor(Color.dmBlue)
            }.disabled(checkedShelf.isEmpty)
            Button("← 返回重选物资") { pendingMat = nil; checkedShelf = [] }
          }
        } else if let m = pendingMat {
          Section("选规格：\(m["name"]?.s ?? "")") {
            ForEach(Array(s.specRows(m["uuid"]?.s ?? "").enumerated()), id: \.offset) { _, sp in
              Button {
                onPick(m, sp); dismiss()
              } label: {
                HStack {
                  Text(ZCspecDisplayName(sp, m)).foregroundColor(Color.dmText)
                  if ZCisDefaultSpec(sp) { ZCbadge("★默认", Color.dmBlue) }
                  Spacer()
                  Text("库存 \(ZCfmtQ(s.specTotal(m["uuid"]?.s ?? "", sp["uuid"]?.s ?? "", sc)))\(ZCunitOf(sp, m))")
                    .font(.system(size: 13)).foregroundColor(.secondary)
                }
              }
            }
            Button("← 返回重选物资") { pendingMat = nil }
          }
        } else {
          let list = s.materialsByName.filter { m in
            if medOnly && !s.isMedMaterial(m) { return false }
            if hideZeroStock && s.totalStock(m["uuid"]?.s ?? "", cells: cells) <= 0 { return false }
            return q.trimmingCharacters(in: .whitespaces).isEmpty
              || s.materialMatches(m, query: q)
          }
          ForEach(Array(list.prefix(100).enumerated()), id: \.offset) { _, m in
            Button {
              if shelfOut { pickMaterialShelf(m, sc) }
              else {
                let rows = s.specRows(m["uuid"]?.s ?? "")
                if rows.count > 1 { pendingMat = m }
                else { onPick(m, rows.first); dismiss() }
              }
            } label: {
              HStack(spacing: 10) {
                ZCPhotoThumb(photo: s.materialPhoto(m), size: 40)
                VStack(alignment: .leading, spacing: 2) {
                  Text(m["name"]?.s ?? "").font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Color.dmText)
                  Text([ZCspecDisplayName(s.defaultSpecRow(m["uuid"]?.s ?? ""), m),
                        s.whName(m["defaultWarehouseUuid"]?.s ?? ""),
                        (m["location"]?.s ?? "").isEmpty ? "" : "📍" + (m["location"]?.s ?? "")]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 13)).foregroundColor(.secondary)
                }
                Spacer()
                Text("\(ZCfmtQ(s.totalStock(m["uuid"]?.s ?? "", cells: cells)))\(m["unit"]?.s ?? "")")
                  .font(.system(size: 14)).foregroundColor(Color.dmBlue)
              }
            }
          }
          if list.count > 100 {
            Text("仅显示前 100 项，共 \(list.count) 项，请搜索缩小范围")
              .font(.caption).foregroundColor(.secondary)
          }
          if list.isEmpty { Text("暂无符合条件的物资").foregroundColor(.secondary) }
        }
      }
      .navigationTitle(title)
      .searchable(text: $q, prompt: "名称/编码/规格/类别/位置（支持拼音、多词）")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
      }
    }.navigationViewStyle(.stack)
  }
  // 规格×货架分组：每规格一行组（总库存=各货架之和），组内列有量货架
  func shelfGroups(_ m: ZCRow, _ sc: [String:[String:[String:Double]]])
    -> [(spec: ZCRow?, key: String, total: Double, shelves: [ZCShelfStock])] {
    let matUuid = m["uuid"]?.s ?? ""
    let whNames = Dictionary(uniqueKeysWithValues:
      s.warehouses.map { ($0["uuid"]?.s ?? "", $0["name"]?.s ?? "") })
    let rows = s.specRows(matUuid)
    if rows.isEmpty {
      let key = s.specKeyOf(m["spec"]?.s ?? "")
      // 无规格行旧数据：库存可能落在文本键或空键，两键合并按货架相加
      var byWh: [String:Double] = [:]
      for (k, whs) in sc[matUuid] ?? [:] where k == key || k.isEmpty {
        for (w, q) in whs { byWh[w, default: 0] += q }
      }
      let shelves = ZCshelfStocks(byWh: byWh, whNames: whNames)
      return [(nil, key, shelves.reduce(0) { $0 + $1.qty }, shelves)]
    }
    return rows.map { sp in
      let key = sp["uuid"]?.s ?? ""
      let shelves = ZCshelfStocks(byWh: sc[matUuid]?[key] ?? [:], whNames: whNames)
      return (sp, key, s.specTotal(matUuid, key, sc), shelves)
    }
  }
  // 点物资（出库）：全物资只有一个有量规格×货架格时直达加入（单货架保持简单），
  // 多规格/多货架进多选页拆行；全零库存也进页明说，不假装能出。
  func pickMaterialShelf(_ m: ZCRow, _ sc: [String:[String:[String:Double]]]) {
    let groups = shelfGroups(m, sc).filter { !$0.shelves.isEmpty }
    let cells = groups.flatMap { g in g.shelves.map { (g, $0) } }
    if cells.count == 1, let only = cells.first {
      let inList = existingKeys.contains(ZCshelfNeedKey(
        mat: m["uuid"]?.s ?? "", spec: only.0.key, wh: only.1.wh))
      if !inList {
        if let onPickShelf { onPickShelf(m, only.0.spec, only.1.wh) }
        else { onPick(m, only.0.spec) }
        dismiss(); return
      }
    }
    checkedShelf = []
    pendingMat = m
  }
  func confirmShelf(_ m: ZCRow, _ sc: [String:[String:[String:Double]]]) {
    var added = 0
    for g in shelfGroups(m, sc) {
      for sh in g.shelves where checkedShelf.contains(g.key + "|" + sh.wh) {
        if let onPickShelf { onPickShelf(m, g.spec, sh.wh) } else { onPick(m, g.spec) }
        added += 1
      }
    }
    if added > 0 { dismiss() }
  }
  // 扫码编码匹配：先按物资/规格编码精确匹配直接选中；匹配不到把编码填入搜索框回落文字搜索
  func handleScan(_ code: String) {
    let cells = s.stockCells()
    if let hit = s.materialByCode(code) {
      let m = hit.mat
      if medOnly && !s.isMedMaterial(m) {
        scanMsg = "扫到编码 \(code)，对应「\(m["name"]?.s ?? "")」不是药品，已填入搜索框。"
        q = code; return
      }
      if hideZeroStock && s.totalStock(m["uuid"]?.s ?? "", cells: cells) <= 0 {
        scanMsg = "扫到编码 \(code)，对应「\(m["name"]?.s ?? "")」当前无库存，已填入搜索框。"
        q = code; return
      }
      if shelfOut {
        scanMsg = "已按编码匹配「\(m["name"]?.s ?? "")」，请选择规格与货架。"
        pickMaterialShelf(m, s.specCells()); return
      }
      if let sp = hit.spec {
        onPick(m, sp); dismiss(); return
      }
      let rows = s.specRows(m["uuid"]?.s ?? "")
      if rows.count > 1 { pendingMat = m; scanMsg = "已按编码匹配「\(m["name"]?.s ?? "")」，请选择规格。" }
      else { onPick(m, rows.first); dismiss() }
    } else {
      q = code
      scanMsg = "未找到编码 \(code) 对应的物资档案，已填入搜索框，可改用文字搜索名称。"
    }
  }
}

// 物资照片缩略图：data URI 本地解码（缓存），http 链接 AsyncImage，无图占位
final class ZCPhotoCache {
  static let shared = NSCache<NSString, UIImage>()
}
func ZCdecodePhoto(_ photo: String) -> UIImage? {
  guard !photo.isEmpty else { return nil }
  // key 用全串 SHA256：旧版 长度+前48+后48，同头同尾同长不同中间的照片会
  // 碰撞串图（data URI 头尾多为固定格式，风险真实存在）
  let key = SHA256.hash(data: Data(photo.utf8))
    .map { String(format: "%02x", $0) }.joined() as NSString
  if let hit = ZCPhotoCache.shared.object(forKey: key) { return hit }
  var b64 = photo
  if let r = photo.range(of: "base64,") { b64 = String(photo[r.upperBound...]) }
  guard let d = Data(base64Encoded: b64), let img = UIImage(data: d) else { return nil }
  ZCPhotoCache.shared.setObject(img, forKey: key)
  return img
}
struct ZCPhotoThumb: View {
  var photo: String
  var size: CGFloat = 44
  var body: some View {
    Group {
      if photo.hasPrefix("http"), let url = URL(string: photo) {
        AsyncImage(url: url) { img in
          img.resizable().scaledToFill()
        } placeholder: { Color.dmGrayBtn }
      } else if let img = ZCdecodePhoto(photo) {
        Image(uiImage: img).resizable().scaledToFill()
      } else {
        ZStack {
          Color.dmLight
          Text("📦").font(.system(size: size * 0.42))
        }
      }
    }.frame(width: size, height: size).cornerRadius(8).clipped()
  }
}
// 拍照/选图（系统相机或相册）
struct ZCImagePicker: UIViewControllerRepresentable {
  var source: UIImagePickerController.SourceType
  var onPick: (UIImage) -> Void
  @Environment(\.dismiss) var dismiss
  func makeUIViewController(context: Context) -> UIImagePickerController {
    let p = UIImagePickerController()
    p.sourceType = UIImagePickerController.isSourceTypeAvailable(source) ? source : .photoLibrary
    p.delegate = context.coordinator
    return p
  }
  func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {
    context.coordinator.parent = self  // 回调闭包随最新视图刷新，不串旧 onPick
  }
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    var parent: ZCImagePicker
    init(_ p: ZCImagePicker) { parent = p }
    func imagePickerController(_ picker: UIImagePickerController,
                               didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
      if let img = info[.originalImage] as? UIImage { parent.onPick(img) }
      parent.dismiss()
    }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
  }
}
// 照片压缩存档：最长边 900、JPEG 0.55，data URI 入档案 photo 字段随云同步（单张约几十 KB）
func ZCcompressPhoto(_ img: UIImage) -> String {
  let maxSide: CGFloat = 900
  let scale = min(1, maxSide / max(img.size.width, img.size.height))
  let size = CGSize(width: img.size.width * scale, height: img.size.height * scale)
  let renderer = UIGraphicsImageRenderer(size: size)
  let small = renderer.image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
  guard let d = small.jpegData(compressionQuality: 0.55) else { return "" }
  return "data:image/jpeg;base64," + d.base64EncodedString()
}

// ---------- 扫码统一入口（物资选择器/搜索框共用） ----------
// 拍照后用 Vision 条码识别取编码，再按编码匹配物资/规格档案（见 ZCStore.materialByCode）。
// 无相机权限明说并回落文字搜索，不假装能扫。
struct ZCBarcodeScanView: View {
  var onCode: (String) -> Void
  @Environment(\.dismiss) var dismiss
  @State var status = "对准物资条码/二维码拍照，识别编码后自动匹配档案。"
  @State var showCamera = false
  @State var denied = false
  var body: some View {
    NavigationView {
      VStack(spacing: 14) {
        Text(status).font(.system(size: 15)).foregroundColor(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
        if denied {
          Text("没有相机权限，扫码用不了。请到 iPhone「设置 → 大明总部 → 相机」开启权限；或关闭本页，改用文字搜索物资名称/编码。")
            .font(.system(size: 15)).foregroundColor(Color.dmRed)
            .frame(maxWidth: .infinity, alignment: .leading)
          Button { dismiss() } label: { ZCblueBtn("关闭，改用文字搜索") }
        } else {
          Button { openCamera() } label: { ZCblueBtn("📷 打开相机拍照扫码") }
          Button { dismiss() } label: { ZCgrayBtn("取消，改用文字搜索") }
        }
        Spacer()
      }.padding(16)
      .navigationTitle("扫码找物资")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
      .sheet(isPresented: $showCamera) {
        ZCImagePicker(source: .camera) { img in recognize(img) }
      }
      .onAppear { openCamera() }
    }.navigationViewStyle(.stack)
  }
  func openCamera() {
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      denied = false; showCamera = true
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { granted in
        DispatchQueue.main.async {
          if granted { denied = false; showCamera = true }
          else { denied = true; status = "相机权限未开启。" }
        }
      }
    default:
      denied = true; status = "相机权限未开启。"
    }
  }
  func recognize(_ img: UIImage) {
    status = "识别条码中…"
    Task {
      let code = await Task.detached(priority: .userInitiated) { ZCdetectBarcode(img) }.value
      if let code, !code.isEmpty {
        onCode(code); dismiss()
      } else {
        status = "没识别到条码/二维码。请对准、光线足一点重拍；或关闭本页改用文字搜索。"
      }
    }
  }
}
// Vision 条码识别（后台线程调用；识别不到返回 nil，不编结果）
func ZCdetectBarcode(_ img: UIImage) -> String? {
  #if canImport(Vision)
  guard let cg = img.cgImage else { return nil }
  let req = VNDetectBarcodesRequest()
  let handler = VNImageRequestHandler(cgImage: cg, options: [:])
  do {
    try handler.perform([req])
    return (req.results as? [VNBarcodeObservation])?
      .compactMap { $0.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first { !$0.isEmpty }
  } catch { return nil }
  #else
  return nil
  #endif
}
// 扫码按钮（统一入口）：点开扫码页，识别到编码回调 onCode
struct ZCScanButton: View {
  var label: String = "📷 扫码"
  var onCode: (String) -> Void
  @State var showScan = false
  var body: some View {
    Button { showScan = true } label: {
      Text(label).font(.system(size: 15)).foregroundColor(Color.dmBlue)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.dmLight).cornerRadius(10)
    }.buttonStyle(.plain)
    .sheet(isPresented: $showScan) { ZCBarcodeScanView(onCode: onCode) }
  }
}

// 以图搜物资：选图/拍照后用 Vision 特征向量与有照片的物资档案本地比对（不联网、不上传）。
// 无照片档案时如实说明并引导先给物资加照片；结果按相似度排序，点选加入已选清单。
struct ZCImageSearchView: View {
  @EnvironmentObject var s: ZCStore
  var medOnly: Bool = false
  var onPick: (ZCRow, ZCRow?) -> Void
  @Environment(\.dismiss) var dismiss
  @State var photoSheet: ZCPhotoSheet? = nil
  @State var queryImg: UIImage? = nil
  @State var results: [(mat: ZCRow, dist: Float)] = []
  @State var status = "拍一张或选一张物资照片，与档案照片本地比对找相似物资。"
  @State var busy = false
  @State var photoCount = 0
  var photoMats: [ZCRow] {
    s.materials.filter { m in
      (!medOnly || s.isMedMaterial(m)) && ZCdecodePhoto(s.materialPhoto(m)) != nil
    }
  }
  var body: some View {
    NavigationView {
      List {
        Section {
          Text(status).font(.system(size: 14)).foregroundColor(.secondary)
          if let img = queryImg {
            Image(uiImage: img).resizable().scaledToFit()
              .frame(maxHeight: 180).cornerRadius(10)
          }
          HStack(spacing: 10) {
            Button { photoSheet = .camera } label: { ZCoutlineBtn("📷 拍照") }
            Button { photoSheet = .library } label: { ZCoutlineBtn("🖼 选图") }
          }.listRowInsets(EdgeInsets())
          if busy { HStack { ProgressView(); Text("本地比对中…").foregroundColor(.secondary) } }
          Text("可比对档案：\(photoCount) 种物资有本地照片（共 \(s.materials.count) 种）。"
               + (photoCount == 0 ? "先在物资档案里给物资加照片，以图搜才能比对；也可先用文字搜索添加。" : ""))
            .font(.caption).foregroundColor(.secondary)
        }
        if !results.isEmpty {
          Section("相似物资（越靠前越像，点选加入）") {
            ForEach(Array(results.enumerated()), id: \.offset) { _, r in
              Button {
                onPick(r.mat, s.defaultSpecRow(r.mat["uuid"]?.s ?? ""))
                dismiss()
              } label: {
                HStack(spacing: 10) {
                  ZCPhotoThumb(photo: s.materialPhoto(r.mat), size: 44)
                  VStack(alignment: .leading, spacing: 2) {
                    Text(r.mat["name"]?.s ?? "").font(.system(size: 16, weight: .semibold))
                      .foregroundColor(Color.dmText)
                    Text(ZCspecDisplayName(s.defaultSpecRow(r.mat["uuid"]?.s ?? ""), r.mat))
                      .font(.system(size: 13)).foregroundColor(.secondary)
                  }
                  Spacer()
                  Text(String(format: "距离 %.2f", r.dist))
                    .font(.system(size: 13)).foregroundColor(Color.dmBlue)
                }
              }
            }
          }
        }
      }
      .navigationTitle("以图搜物资")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
      }
      .sheet(item: $photoSheet) { sh in
        ZCImagePicker(source: sh == .camera ? .camera : .photoLibrary) { img in startSearch(img) }
      }
    }.navigationViewStyle(.stack)
    .onAppear { photoCount = photoMats.count }
  }
  func startSearch(_ img: UIImage) {
    queryImg = img
    results = []
    let mats = photoMats
    guard !mats.isEmpty else {
      status = "暂无带本地照片的物资档案可比对。先在「物资档案 → 编辑」给物资加照片，或用文字搜索添加。"
      return
    }
    busy = true
    status = "本地比对中…"
    let candidates: [(ZCRow, UIImage)] = mats.compactMap { m in
      ZCdecodePhoto(s.materialPhoto(m)).map { (m, $0) }
    }
    Task {
      let found = await Task.detached(priority: .userInitiated) {
        ZCimageSearchRank(query: img, candidates: candidates)
      }.value
      busy = false
      results = found
      status = found.isEmpty
        ? "没找到可比对的相似物资（照片特征提取失败或档案照片不可读），请换一张清晰照片或用文字搜索。"
        : "找到 \(found.count) 种相似物资，点选加入已选清单（规格取默认规格，可在清单里改数量/仓库）。"
    }
  }
}
// Vision 特征向量距离排序（后台线程调用；失败项跳过，不编结果）
func ZCimageSearchRank(query: UIImage, candidates: [(ZCRow, UIImage)]) -> [(mat: ZCRow, dist: Float)] {
  #if canImport(Vision)
  func featurePrint(_ img: UIImage) -> VNFeaturePrintObservation? {
    guard let cg = img.cgImage else { return nil }
    let req = VNGenerateImageFeaturePrintRequest()
    let handler = VNImageRequestHandler(cgImage: cg, options: [:])
    do {
      try handler.perform([req])
      return req.results?.first as? VNFeaturePrintObservation
    } catch { return nil }
  }
  guard let q = featurePrint(query) else { return [] }
  var out: [(ZCRow, Float)] = []
  for (m, img) in candidates {
    guard let f = featurePrint(img) else { continue }
    var d: Float = 0
    do { try q.computeDistance(&d, to: f) } catch { continue }
    out.append((m, d))
  }
  return out.sorted { $0.1 < $1.1 }.prefix(20).map { (mat: $0.0, dist: $0.1) }
  #else
  return []
  #endif
}

// 顶栏：蓝底「页面名 v11.98 账号（管理员） 退出 ⚙」
struct ZCPasswordGateView: View {
  var title: String
  var onPass: () -> Void
  @Environment(\.dismiss) var dismiss
  var body: some View {
    Form {
      Text("\(title)需验证操作密码，防止误触。").font(.footnote).foregroundColor(.secondary)
      ZCOpPasswordSection(buttonTitle: "验证") { dismiss(); onPass() }
    }.navigationTitle("操作密码")
  }
}
struct ZCTopBar: View {
  @EnvironmentObject var s: ZCStore
  var title: String
  var body: some View {
    HStack(spacing: 8) {
      Text(title).font(.system(size: 19, weight: .bold)).foregroundColor(.white).lineLimit(1)
      Spacer(minLength: 2)
      Text("v11.98").font(.system(size: 12)).foregroundColor(.white.opacity(0.75))
      Text(s.user + (s.role == "admin" ? "（管理员）" : "")).font(.system(size: 12)).foregroundColor(.white).lineLimit(1)
      Button("退出") { s.logout() }.font(.system(size: 14)).foregroundColor(.white)
      NavigationLink(destination: ZCSettingsView()) { Text("⚙️").font(.system(size: 17)) }
    }
    .padding(.horizontal, 14).padding(.vertical, 12)
    .background(ZCthemeColor())
  }
}
struct ZCSubBar: View {
  var title: String
  @Environment(\.dismiss) var dismiss
  var body: some View {
    HStack(spacing: 14) {
      Button("← 返回") { dismiss() }.foregroundColor(.white).font(.system(size: 15))
      Text(title).font(.system(size: 18, weight: .bold)).foregroundColor(.white)
      Spacer()
    }.padding(.horizontal, 14).padding(.vertical, 12).background(ZCthemeColor())
  }
}
struct ZCPage<Content: View>: View {
  var title: String
  @ViewBuilder var content: Content
  var body: some View {
    NavigationView {
      VStack(spacing: 0) {
        ZCTopBar(title: title)
        content
      }.background(Color.dmBg).navigationBarHidden(true)
    }.navigationViewStyle(.stack)
  }
}

struct ZCRootView: View {
  @EnvironmentObject var s: ZCStore
  @Environment(\.scenePhase) var scenePhase
  @State var tab = 0
  // 按需构建（v1.9.16 丝滑）：只构建当前页与已访问过的页，未访问页不提前做库存计算与列表构建；
  // 已访问页继续 opacity 保活，页内状态（搜索词/筛选/导航栈）不丢，切回不重触发 onAppear，与原全保活等价。
  @State var visited: Set<Int> = [0]
  @State var unlocked = false
  // 进智仓先迁移旧明文 PIN 再判锁：未设 PIN（含旧空 PIN）不开锁、不绕过、不锁死；初值定死防内容闪现。
  // （迁移/哈希存在性都有进程内缓存，视图重建时重复求值只是读开关。）
  @State var lockActive: Bool = {
    ZCPrivacyPin.migrateLegacyIfNeeded()
    return ZCPrivacyPin.enabled && ZCPrivacyPin.hasPin
  }()
  @State var didAutoSync = false
  @State var lastAutoTry: Double = 0
  var body: some View {
    if !s.loaded {
      // 本地数据后台解码未完成：先占位，不进登录页（避免误判未登录触发自动登录/配对），也不开放编辑。
      VStack(spacing: 14) {
        ProgressView().tint(Color.dmBlue)
        Text("智仓数据加载中…").foregroundColor(.secondary).font(.system(size: 15))
      }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.dmBg)
    }
    else if s.token.isEmpty { ZCLoginView() }
    else if lockActive && !unlocked {
      ZCPrivacyUnlockView(unlocked: $unlocked)
    } else {
      VStack(spacing: 0) {
        ZStack {
          if tab == 0 || visited.contains(0) {
            ZCHomeView(tab: $tab).opacity(tab == 0 ? 1 : 0).allowsHitTesting(tab == 0)
              .accessibilityHidden(tab != 0)
          }
          if tab == 1 || visited.contains(1) {
            ZCBizMenuView(tab: $tab).opacity(tab == 1 ? 1 : 0).allowsHitTesting(tab == 1)
              .accessibilityHidden(tab != 1)
          }
          if tab == 2 || visited.contains(2) {
            ZCStocktakeView().opacity(tab == 2 ? 1 : 0).allowsHitTesting(tab == 2)
              .accessibilityHidden(tab != 2)
          }
          if tab == 3 || visited.contains(3) {
            ZCLedgerView().opacity(tab == 3 ? 1 : 0).allowsHitTesting(tab == 3)
              .accessibilityHidden(tab != 3)
          }
          if tab == 4 || visited.contains(4) {
            ZCMaterialsView().opacity(tab == 4 ? 1 : 0).allowsHitTesting(tab == 4)
              .accessibilityHidden(tab != 4)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        HStack(spacing: 0) {
          tabBtn(0, "🏠", "首页"); tabBtn(1, "📦", "业务"); tabBtn(2, "🔍", "盘点")
          tabBtn(3, "📒", "台账"); tabBtn(4, "🗂️", "物资")
        }.padding(.top, 6).padding(.bottom, 4).background(Color.dmCardBg)
          .overlay(Divider(), alignment: .top)
      }.tint(Color.dmBlue)
      .onAppear { lockActive = ZCPrivacyPin.enabled && ZCPrivacyPin.hasPin }
      .onChange(of: tab) { visited.insert($0) }
      .task {
        // 启动自动同步一次（对齐安卓启动+3秒自动同步；失败静默，不弹窗）
        guard !didAutoSync else { return }
        didAutoSync = true
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        lastAutoTry = Date().timeIntervalSince1970
        await s.syncMerge()
      }
      .task(id: scenePhase) {
        // 前台 60 秒自动同步轮询（对齐安卓 WmsSync v11.98 poll60：App 开着不动也能拉到
        // 另一端新台账）。scenePhase 非 active 时本 task 被取消/直接返回，退后台即停、
        // 回前台重新计时；未登录 token 空跳过，busy 时跳过本轮不排队（syncPending
        // 防重入在 syncMerge 内），失败只写 s.msg 静默不弹窗。
        guard scenePhase == .active else { return }
        while !Task.isCancelled {
          try? await Task.sleep(nanoseconds: 60_000_000_000)
          if Task.isCancelled || scenePhase != .active { break }
          guard !s.token.isEmpty, !s.busy else { continue }
          lastAutoTry = Date().timeIntervalSince1970
          await s.syncMerge()
        }
      }
      .onChange(of: s.token) { tok in
        if tok.isEmpty { unlocked = false }  // 退出后重登须重新过隐私锁
      }
      .onChange(of: scenePhase) { phase in
        if phase == .background {
          // 退到后台即重锁（设置页刚启用隐私锁也在此生效），回前台须再输 PIN
          lockActive = ZCPrivacyPin.enabled && ZCPrivacyPin.hasPin
          if lockActive { unlocked = false }
        }
        // 回到前台且距上次尝试超过 2 分钟再同步（对齐安卓网络恢复自动同步）
        guard phase == .active, didAutoSync else { return }
        let now = Date().timeIntervalSince1970
        guard now - lastAutoTry > 120 else { return }
        lastAutoTry = now
        Task { await s.syncMerge() }
      }
    }
  }
  func tabBtn(_ i: Int, _ icon: String, _ name: String) -> some View {
    Button { tab = i } label: {
      VStack(spacing: 1) {
        Text(icon).font(.system(size: 21))
        Text(name).font(.system(size: 12)).foregroundColor(tab == i ? Color.dmBlue : .secondary)
      }.frame(maxWidth: .infinity)
    }
  }
}

// 智仓隐私 PIN：照邮箱锁 HQMailPin（PBKDF2-HMAC-SHA256 12 万次加盐哈希存 Keychain），
// 不再明文存 UserDefaults；旧明文 dmPrivacyPin 读到即迁移并删除，空 PIN 绝不放行，
// 连续失败计数锁定（5 次锁 60 秒，之后每次翻倍、上限 15 分钟，成功清零）。
// ---------- 操作密码（用户自设，加盐哈希存 Keychain，照隐私 PIN 实现） ----------
// 旧版硬编码口令已移除：源码只留其 SHA256 摘要作一次性迁移校验，界面文案不写出口令；
// 首次验证旧口令后强制设置新密码，设置成功后旧口令不再接受。全部调用点收敛 verifyOpPassword。
enum ZCOpVerify { case ok, legacy, fail }
enum ZCOpPassword {
  static let iterations = 120_000
  private static let legacyDigest = "0b35b06a22779418f775a804f36485f7bc978071d1709ad263a68f4f18117b11"
  private static var cachedHas: Bool? = nil
  static var hasOpPassword: Bool {
    if let c = cachedHas { return c }
    let v = !HQKeychain.get("zc-op-pwd-salt").isEmpty
      && !HQKeychain.get("zc-op-pwd-hash").isEmpty
    cachedHas = v
    return v
  }
  static func isValidOpPassword(_ pwd: String) -> Bool {
    (4...12).contains(pwd.count) && pwd.allSatisfy { $0.isNumber }
  }
  private static func derive(_ pwd: String, salt: Data, iterations: Int) -> Data? {
    var out = Data(count: 32)
    let ok = out.withUnsafeMutableBytes { ob in
      salt.withUnsafeBytes { sb in
        CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pwd, pwd.utf8.count,
          sb.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
          ob.baseAddress?.assumingMemoryBound(to: UInt8.self), 32)
      }
    }
    return ok == kCCSuccess ? out : nil
  }
  @discardableResult
  static func setOpPassword(_ pwd: String) -> Bool {
    guard isValidOpPassword(pwd) else { return false }
    var salt = Data(count: 16)
    let rc = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
    guard rc == errSecSuccess, let hash = derive(pwd, salt: salt, iterations: iterations) else { return false }
    HQKeychain.set("zc-op-pwd-salt", salt.base64EncodedString())
    HQKeychain.set("zc-op-pwd-hash", hash.base64EncodedString())
    HQKeychain.set("zc-op-pwd-iterations", String(iterations))
    cachedHas = true
    return true
  }
  /// 唯一校验入口：已设新密码只认新密码；未设时旧口令返回 .legacy（调用方须强制设新后才放行）
  static func verifyOpPassword(_ pwd: String) -> ZCOpVerify {
    guard !pwd.isEmpty else { return .fail }
    if hasOpPassword {
      guard let salt = Data(base64Encoded: HQKeychain.get("zc-op-pwd-salt")),
            let expected = Data(base64Encoded: HQKeychain.get("zc-op-pwd-hash")),
            let actual = derive(pwd, salt: salt,
              iterations: Int(HQKeychain.get("zc-op-pwd-iterations")) ?? iterations)
      else { return .fail }
      guard actual.count == expected.count else { return .fail }
      var diff: UInt8 = 0
      for i in 0..<actual.count { diff |= actual[i] ^ expected[i] }
      return diff == 0 ? .ok : .fail
    }
    let hex = SHA256.hash(data: Data(pwd.utf8)).map { String(format: "%02x", $0) }.joined()
    return hex == legacyDigest ? .legacy : .fail
  }
}
// 内嵌式操作密码区（导出页/删备忘/删用户等 Form 内调用点共用）：
// 未设置时显示旧口令+新密码迁移设置，设置成功才执行 onPass；已设置只验新密码。
struct ZCOpPasswordSection: View {
  var buttonTitle: String
  var destructive: Bool = false
  var onPass: () -> Void
  @State var pwd = ""
  @State var newPwd = ""
  @State var againPwd = ""
  @State var msg = ""
  var body: some View {
    if ZCOpPassword.hasOpPassword {
      SecureField("操作密码", text: $pwd).keyboardType(.numberPad)
    } else {
      Text("尚未设置操作密码：请输入旧口令验证身份，随后必须设置新的操作密码（4–12 位数字，设置后旧口令失效）。")
        .font(.footnote).foregroundColor(.secondary)
      SecureField("旧口令", text: $pwd).keyboardType(.numberPad)
      SecureField("新操作密码（4–12 位数字）", text: $newPwd).keyboardType(.numberPad)
      SecureField("再输一次新密码", text: $againPwd).keyboardType(.numberPad)
    }
    Button(buttonTitle, role: destructive ? .destructive : nil) { attempt() }
    if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(Color.dmRed) }
  }
  func attempt() {
    switch ZCOpPassword.verifyOpPassword(pwd) {
    case .ok:
      pwd = ""; msg = ""; onPass()
    case .legacy:
      guard ZCOpPassword.isValidOpPassword(newPwd) else { msg = "新操作密码须为 4–12 位数字"; return }
      guard newPwd == againPwd else { msg = "两次新密码不一致"; return }
      guard ZCOpPassword.setOpPassword(newPwd) else { msg = "操作密码保存失败，请重试"; return }
      pwd = ""; newPwd = ""; againPwd = ""; msg = ""
      onPass()
    case .fail:
      msg = ZCOpPassword.hasOpPassword ? "密码不对" : "旧口令不对"
    }
  }
}
// 设置/修改操作密码页（设置入口；首次引导与旧口令迁移明示）
struct ZCOpPasswordView: View {
  @State var current = ""
  @State var newPwd = ""
  @State var againPwd = ""
  @State var msg = ""
  @State var done = false
  var body: some View {
    Form {
      if done {
        Text("✅ 操作密码已设置，旧口令已失效。以后导出、清理、删除等操作输新密码。")
          .foregroundColor(Color.dmGreen)
      } else if ZCOpPassword.hasOpPassword {
        Section("修改操作密码") {
          SecureField("当前操作密码", text: $current).keyboardType(.numberPad)
          SecureField("新操作密码（4–12 位数字）", text: $newPwd).keyboardType(.numberPad)
          SecureField("再输一次新密码", text: $againPwd).keyboardType(.numberPad)
          Button("保存新密码") { save() }
        }
      } else {
        Section("首次设置操作密码") {
          Text("旧版固定口令已停用：请输入旧口令验证身份，随后设置你自己的操作密码（4–12 位数字，加盐哈希存本机钥匙串，不存明文）。设置后旧口令失效。")
            .font(.footnote).foregroundColor(.secondary)
          SecureField("旧口令", text: $current).keyboardType(.numberPad)
          SecureField("新操作密码（4–12 位数字）", text: $newPwd).keyboardType(.numberPad)
          SecureField("再输一次新密码", text: $againPwd).keyboardType(.numberPad)
          Button("设置操作密码") { save() }
        }
      }
      if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(Color.dmRed) }
    }.navigationTitle("操作密码")
  }
  func save() {
    switch ZCOpPassword.verifyOpPassword(current) {
    case .ok, .legacy:
      guard ZCOpPassword.isValidOpPassword(newPwd) else { msg = "新操作密码须为 4–12 位数字"; return }
      guard newPwd == againPwd else { msg = "两次新密码不一致"; return }
      guard ZCOpPassword.setOpPassword(newPwd) else { msg = "保存失败，请重试"; return }
      current = ""; newPwd = ""; againPwd = ""; msg = ""; done = true
    case .fail:
      msg = ZCOpPassword.hasOpPassword ? "当前操作密码不对" : "旧口令不对"
    }
  }
}

enum ZCPrivacyPin {
  static let iterations = 120_000
  static var enabled: Bool {
    get { UserDefaults.standard.bool(forKey: "dmPrivacyLock") }
    set { UserDefaults.standard.set(newValue, forKey: "dmPrivacyLock") }
  }
  private static var cachedHasPin: Bool? = nil
  static var hasPin: Bool {
    if let c = cachedHasPin { return c }
    let v = !HQKeychain.get("zc-privacy-pin-salt").isEmpty
      && !HQKeychain.get("zc-privacy-pin-hash").isEmpty
    cachedHasPin = v
    return v
  }
  static func isValidPin(_ pin: String) -> Bool {
    (4...12).contains(pin.count) && pin.allSatisfy { $0.isNumber }
  }
  private static func derive(_ pin: String, salt: Data, iterations: Int) -> Data? {
    var out = Data(count: 32)
    let ok = out.withUnsafeMutableBytes { ob in
      salt.withUnsafeBytes { sb in
        CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pin, pin.utf8.count,
          sb.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
          ob.baseAddress?.assumingMemoryBound(to: UInt8.self), 32)
      }
    }
    return ok == kCCSuccess ? out : nil
  }
  @discardableResult
  static func setPin(_ pin: String) -> Bool {
    guard isValidPin(pin) else { return false }
    var salt = Data(count: 16)
    let rc = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
    guard rc == errSecSuccess, let hash = derive(pin, salt: salt, iterations: iterations) else { return false }
    HQKeychain.set("zc-privacy-pin-salt", salt.base64EncodedString())
    HQKeychain.set("zc-privacy-pin-hash", hash.base64EncodedString())
    HQKeychain.set("zc-privacy-pin-iterations", String(iterations))
    cachedHasPin = true
    return true
  }
  static func verify(_ pin: String) -> Bool {
    guard !pin.isEmpty,
          let salt = Data(base64Encoded: HQKeychain.get("zc-privacy-pin-salt")),
          let expected = Data(base64Encoded: HQKeychain.get("zc-privacy-pin-hash")),
          let actual = derive(pin, salt: salt,
            iterations: Int(HQKeychain.get("zc-privacy-pin-iterations")) ?? iterations)
    else { return false }
    guard actual.count == expected.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<actual.count { diff |= actual[i] ^ expected[i] }
    return diff == 0
  }
  static func clearPin() {
    HQKeychain.delete("zc-privacy-pin-salt")
    HQKeychain.delete("zc-privacy-pin-hash")
    HQKeychain.delete("zc-privacy-pin-iterations")
    cachedHasPin = false
    enabled = false
    recordSuccess()
  }
  private static var migrationDone = false
  /// 旧明文 PIN 迁移（进程内只跑一次）：非空旧 PIN 加盐哈希入 Keychain 后删明文；
  /// 旧 PIN 为空/缺失却开着锁 = 旧空 PIN 绕过漏洞，直接关锁，须重新设 PIN 才能再启用。
  /// 返回是否迁移了旧 PIN（供设置页提示）。
  @discardableResult
  static func migrateLegacyIfNeeded() -> Bool {
    guard !migrationDone else { return false }
    migrationDone = true
    var migrated = false
    if let legacy = UserDefaults.standard.string(forKey: "dmPrivacyPin") {
      if !hasPin && !legacy.isEmpty && isValidPin(legacy) {
        migrated = setPin(legacy)
      }
      UserDefaults.standard.removeObject(forKey: "dmPrivacyPin")
    }
    if enabled && !hasPin { enabled = false }
    return migrated
  }
  // 失败计数/锁定截止（非敏感，存 UserDefaults；重启 App 不清零）
  static var failCount: Int {
    get { UserDefaults.standard.integer(forKey: "zc-privacy-pin-fails") }
    set { UserDefaults.standard.set(newValue, forKey: "zc-privacy-pin-fails") }
  }
  static var lockUntil: Double {
    get { UserDefaults.standard.double(forKey: "zc-privacy-pin-lock-until") }
    set { UserDefaults.standard.set(newValue, forKey: "zc-privacy-pin-lock-until") }
  }
  static func lockRemaining(now: Date = Date()) -> Int {
    max(0, Int((lockUntil - now.timeIntervalSince1970).rounded(.up)))
  }
  /// 记一次失败，返回本次锁定时长（秒，0=未锁）
  @discardableResult
  static func recordFailure(now: Date = Date()) -> Int {
    failCount += 1
    guard failCount >= 5 else { return 0 }
    let secs = min(900, 60 * (1 << min(failCount - 5, 4)))
    lockUntil = now.timeIntervalSince1970 + Double(secs)
    return secs
  }
  static func recordSuccess() { failCount = 0; lockUntil = 0 }
}

struct ZCPrivacyUnlockView: View {
  @Binding var unlocked: Bool
  @State var pin = ""
  @State var msg = ""
  var body: some View {
    VStack(spacing: 16) {
      Spacer()
      Text("🔒").font(.system(size: 48))
      Text("隐私锁").font(.title2.bold())
      SecureField("数字密码", text: $pin).keyboardType(.numberPad)
        .textFieldStyle(.roundedBorder).frame(maxWidth: 240)
      Button("解锁") { attempt() }
        .buttonStyle(.borderedProminent).tint(Color.dmBlue)
      TimelineView(.periodic(from: .now, by: 1)) { _ in
        let remain = ZCPrivacyPin.lockRemaining()
        if remain > 0 {
          Text("尝试次数过多，请 \(remain) 秒后再试")
            .foregroundColor(Color.dmRed).font(.footnote)
        }
      }
      if !msg.isEmpty { Text(msg).foregroundColor(Color.dmRed).font(.footnote) }
      Spacer()
    }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.dmBg)
    .onAppear { ZCPrivacyPin.migrateLegacyIfNeeded() }
  }
  func attempt() {
    let remain = ZCPrivacyPin.lockRemaining()
    if remain > 0 { msg = "已锁定，请 \(remain) 秒后再试"; return }
    guard !pin.isEmpty else { msg = "请输入密码"; return }
    if ZCPrivacyPin.verify(pin) {
      ZCPrivacyPin.recordSuccess()
      pin = ""; msg = ""; unlocked = true
    } else {
      pin = ""
      let locked = ZCPrivacyPin.recordFailure()
      msg = locked > 0 ? "密码不对，已锁定 \(locked) 秒"
        : "密码不对（连续错 5 次将锁定）"
    }
  }
}

// ---------- 登录（照安卓截图，密码不预填） ----------
struct ZCLoginView: View {
  @EnvironmentObject var s: ZCStore
  @State var u = ""
  @State var p = ""
  @State var connected: Bool? = nil
  var body: some View {
    NavigationView {
      ScrollView {
        VStack(spacing: 0) {
          Spacer().frame(height: 36)
          if let icon = UIImage(named: "ZCIcon") {
            Image(uiImage: icon).resizable().scaledToFit().frame(width: 92, height: 92).cornerRadius(18)
          } else {
            Text("📦").font(.system(size: 64))
          }
          Text("大明智仓管家").font(.system(size: 27, weight: .bold)).foregroundColor(Color.dmText).padding(.top, 14)
          Text("账号登录（全系统统一账号）").foregroundColor(.secondary).padding(.top, 6)
          if !s.pairCode.isEmpty {
            VStack(spacing: 6) {
              Text("配对码").foregroundColor(.secondary)
              Text(s.pairCode).font(.system(size: 40, weight: .bold)).foregroundColor(Color.dmBlue)
              Text("请在已登录 admin 的设备打开「数据管理 → 登录设备 → 批准配对」输入此码，批准后本机自动登录，以后打开即登录。")
                .font(.footnote).foregroundColor(.secondary).multilineTextAlignment(.center)
            }.padding(.top, 18)
          }
          VStack(spacing: 22) {
            VStack(spacing: 4) {
              TextField("账号", text: $u).autocapitalization(.none).disableAutocorrection(true)
              Divider().background(Color.dmBlue)
            }
            VStack(spacing: 4) {
              SecureField("密码", text: $p)
              Divider()
            }
          }.padding(.top, 26)
          Button { Task { await s.login(u, p) } } label: {
            Text(s.busy ? "登 录 中…" : "登 录").font(.headline).foregroundColor(.white)
              .frame(maxWidth: .infinity).padding(.vertical, 15)
              .background(Color.dmBlue).cornerRadius(6)
          }.padding(.top, 30).disabled(s.busy || u.isEmpty || p.isEmpty)
          if !s.msg.isEmpty && s.msg != "登录成功" {
            Text(s.msg).foregroundColor(Color.dmRed).font(.footnote).padding(.top, 10)
          }
          NavigationLink(destination: ZCRegisterView()) {
            Text("📝 注册新账号").foregroundColor(Color.dmBlue)
              .frame(maxWidth: .infinity).padding(.vertical, 14)
              .background(Color.dmCardBg).cornerRadius(6)
              .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
          }.padding(.top, 22)
          Text(connected == true ? "✅ 账号服务已连接" : connected == false ? "⚠️ 账号服务未连接（检查网络）" : "账号服务连接中…")
            .foregroundColor(.secondary).font(.system(size: 14)).padding(.top, 20)
          VStack(spacing: 6) {
            Text("账号统一管理：新注册的账号需授权后才能登录；没有账号请联系下方联系人")
              .font(.system(size: 14)).foregroundColor(.secondary).multilineTextAlignment(.center)
            Text("📞 18571090000　微信：nftscj").font(.system(size: 16)).foregroundColor(Color.dmText)
          }.padding(16).frame(maxWidth: .infinity)
            .background(Color.dmLight).padding(.top, 18)
          Text("版本 11.98").foregroundColor(.secondary).font(.system(size: 14)).padding(.top, 26)
          Spacer().frame(height: 30)
        }.padding(.horizontal, 30)
      }.background(Color.dmCardBg).navigationBarHidden(true)
      .task {
        await s.autoLoginAdmin()
        var req = URLRequest(url: URL(string: "https://auth.vi.gs")!)
        req.httpMethod = "HEAD"; req.timeoutInterval = 8
        connected = (try? await URLSession.shared.data(for: req)) != nil
      }
    }.navigationViewStyle(.stack)
  }
}

struct ZCRegisterView: View {
  @EnvironmentObject var s: ZCStore
  @State var u = ""
  @State var p = ""
  @State var p2 = ""
  @State var msg = ""
  @State var busy = false
  var body: some View {
    Form {
      Section("注册新账号") {
        TextField("账号", text: $u).autocapitalization(.none)
        SecureField("密码（至少4位）", text: $p)
        SecureField("再输一次密码", text: $p2)
      }
      Button(busy ? "注册中…" : "注册") { Task { await register() } }.disabled(busy)
      Text("新注册的账号需管理员授权后才能登录；没有账号请联系 18571090000（微信 nftscj）。")
        .font(.footnote).foregroundColor(.secondary)
      if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(Color.dmRed) }
    }.navigationTitle("注册新账号")
  }
  func register() async {
    let name = u.trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty, p.count >= 4 else { msg = "账号不能为空，密码至少4位"; return }
    guard p == p2 else { msg = "两次密码不一致"; return }
    busy = true; defer { busy = false }
    let (ok, m) = await s.cloudPost2("/api/register", .obj(["u": .str(name), "p": .str(s.hashPw(name, p))]))
    msg = ok ? "注册成功，请联系管理员授权后登录" : "注册失败：" + (m.isEmpty ? "请联系管理员开通账号" : m)
  }
}

