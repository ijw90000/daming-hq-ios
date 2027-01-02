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
final class DMExportPickerDelegate: NSObject, UIDocumentPickerDelegate {
  static var current: DMExportPickerDelegate?
  var onMsg: (String) -> Void = { _ in }
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    onMsg("✅ 已保存到「文件」App"); DMExportPickerDelegate.current = nil
  }
  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    onMsg("已取消保存，文件还在，可再点导出"); DMExportPickerDelegate.current = nil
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
    let sizeText = bytes.map { $0 < 1024 ? "\($0) B" : String(format: "%.1f KB", Double($0) / 1024) } ?? "大小未知"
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
      DMExportPickerDelegate.current = delegate
      picker.delegate = delegate
      present(picker, onMsg)
    })
    let ext = url.pathExtension.lowercased()
    if ["csv", "tsv", "txt", "json", "html"].contains(ext),
       let text = try? String(contentsOf: url, encoding: .utf8), text.count < 200000 {
      alert.addAction(UIAlertAction(title: "复制文件内容", style: .default) { _ in
        UIPasteboard.general.string = text
        onMsg("✅ 内容已复制，可粘贴到微信/备忘录")
      })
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
    DMImportPickerDelegate.current = delegate
    picker.delegate = delegate
    present(picker, onMsg)
  }
}
final class DMImportPickerDelegate: NSObject, UIDocumentPickerDelegate {
  static var current: DMImportPickerDelegate?
  var onPick: (URL) -> Void = { _ in }
  var onMsg: (String) -> Void = { _ in }
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    if let u = urls.first { onPick(u) } else { onMsg("已取消导入") }
    DMImportPickerDelegate.current = nil
  }
  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    onMsg("已取消导入"); DMImportPickerDelegate.current = nil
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
// 已选行编辑器：名称/规格★/档案位置/各仓库存/仓库/数量/删除
struct ZCPickItemRow: View {
  @EnvironmentObject var s: ZCStore
  @Binding var item: ZCPickItem
  var sc: [String:[String:[String:Double]]]
  var showLocation: Bool = false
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
        Picker("仓库", selection: $item.wh) {
          Text("请选择仓库").tag("")
          ForEach(Array(s.warehousesByName.enumerated()), id: \.offset) { _, w in
            Text(w["name"]?.s ?? "").tag(w["uuid"]?.s ?? "")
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
    }.padding(.vertical, 4)
  }
}

// 物资选择器（泛搜索索引即时过滤；多规格再选规格，默认规格★标示）
struct ZCMaterialPickerView: View {
  @EnvironmentObject var s: ZCStore
  var title: String = "添加物资"
  var medOnly: Bool = false
  var hideZeroStock: Bool = false
  var onPick: (ZCRow, ZCRow?) -> Void
  @Environment(\.dismiss) var dismiss
  @State var q = ""
  @State var pendingMat: ZCRow? = nil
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
        if let m = pendingMat {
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
              let rows = s.specRows(m["uuid"]?.s ?? "")
              if rows.count > 1 { pendingMat = m }
              else { onPick(m, rows.first); dismiss() }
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
  let key = NSString(string: "\(photo.count)|\(photo.prefix(48))|\(photo.suffix(48))")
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
  func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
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

// 顶栏：蓝底「页面名 v11.97 账号（管理员） 退出 ⚙」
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
      Text("v11.97").font(.system(size: 12)).foregroundColor(.white.opacity(0.75))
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
          Text("版本 11.97").foregroundColor(.secondary).font(.system(size: 14)).padding(.top, 26)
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

// ---------- 首页 ----------
struct ZCHomeView: View {
  @EnvironmentObject var s: ZCStore
  @Binding var tab: Int
  @AppStorage("dmProject") var project = "Wwk Boram Airport"
  @AppStorage("dmPerson") var person = "徐维明"
  var body: some View {
    let cells = s.stockCells()
    let total = s.materials.reduce(0.0) { $0 + s.totalStock($1["uuid"]?.s ?? "", cells: cells) }
    // 今日出入库 + 近7日趋势：store 内单次遍历并按数据版本+日期缓存（口径不变，见 homeStats）。
    let cal = Calendar.current
    let todayStart = cal.startOfDay(for: Date())
    let trendDays: [Date] = (0..<7).reversed().map {
      cal.date(byAdding: .day, value: -$0, to: todayStart)!
    }
    let stats = s.homeStats(dayStarts: trendDays.map { $0.timeIntervalSince1970 * 1000 })
    let todayIn = stats.todayIn
    let todayOut = stats.todayOut
    let dayFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MM-dd"; return f }()
    let trend: [(String, Double, Double)] = zip(trendDays, stats.trend).map {
      (dayFmt.string(from: $0.0), $0.1.0, $0.1.1)
    }
    ZCPage(title: "大明智仓管家") {
      ScrollView {
        LazyVStack(spacing: 12) {
          HStack(spacing: 12) {
            if let icon = UIImage(named: "ZCIcon") {
              Image(uiImage: icon).resizable().scaledToFit().frame(width: 46, height: 46).cornerRadius(10)
            } else { Text("📦").font(.system(size: 34)) }
            VStack(alignment: .leading, spacing: 3) {
              Text("\(project) · \(person)").font(.system(size: 16, weight: .semibold)).foregroundColor(Color.dmText)
              Text("全部仓库").font(.system(size: 13)).foregroundColor(.secondary)
            }
            Spacer()
          }.dmCard()
          if let notice = s.tokenExpiryNotice {
            Text(notice).font(.system(size: 15, weight: .semibold)).foregroundColor(Color.dmOrange)
              .frame(maxWidth: .infinity, alignment: .leading).padding(14)
              .background(Color.dmOrange.opacity(0.12)).cornerRadius(14)
          }
          if !ZCOpPassword.hasOpPassword {
            NavigationLink(destination: ZCOpPasswordView()) {
              Text("🔐 尚未设置操作密码，点此首次设置（旧口令验证后设新密码）›")
                .font(.system(size: 15, weight: .semibold)).foregroundColor(Color.dmBlue)
                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                .background(Color.dmLight).cornerRadius(14)
            }
          }
          VStack(alignment: .leading, spacing: 6) {
            Text(ZCfmtQ(total)).font(.system(size: 40, weight: .bold)).foregroundColor(.white)
            Text("当前库存总量（按件/单位汇总）").font(.system(size: 13)).foregroundColor(.white.opacity(0.9))
          }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: [Color(red: 59/255, green: 130/255, blue: 246/255), Color.dmBlue],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            .cornerRadius(14)
          HStack(spacing: 12) {
            statCard("\(s.materials.count)", "物资种类")
            statCard(ZCfmtQ(todayIn), "今日入库")
            statCard(ZCfmtQ(todayOut), "今日出库")
          }
          VStack(alignment: .leading, spacing: 10) {
            HStack {
              Text("近7日出入库趋势").font(.headline).foregroundColor(Color.dmText)
              Spacer()
              NavigationLink(destination: ZCDashboardView()) {
                Text("完整趋势 ›").font(.system(size: 13)).foregroundColor(Color.dmBlue)
              }
            }
            ZCTrendChart(days: trend)
            HStack(spacing: 22) {
              Spacer()
              HStack(spacing: 5) { Rectangle().fill(Color.dmGreen).frame(width: 12, height: 12); Text("入库").font(.caption).foregroundColor(.secondary) }
              HStack(spacing: 5) { Rectangle().fill(Color.dmRed).frame(width: 12, height: 12); Text("出库").font(.caption).foregroundColor(.secondary) }
              Spacer()
            }
          }.dmCard()
          VStack(alignment: .leading, spacing: 6) {
            Text("📊 数据自检").font(.headline).foregroundColor(Color.dmText)
            Text("物资 \(s.materials.count) 种 · 仓库 \(s.warehouses.count) 个 · 台账 \(s.records.count) 条")
              .font(.system(size: 14)).foregroundColor(.secondary)
            Text("若台账为 0：请先「新增物资」→「新增仓库」→「入库点验」，数据才会进入台账。")
              .font(.system(size: 13)).foregroundColor(.secondary)
            if !s.msg.isEmpty { Text(s.msg).font(.caption).foregroundColor(Color.dmBlue) }
          }.dmCard()
          NavigationLink(destination: ZCMemoListView()) { ZCblueBtn("📝 备忘录（新建 / 编辑 / 删除）") }
          VStack(alignment: .leading, spacing: 14) {
            Text("⚡ 快捷办理").font(.headline).foregroundColor(Color.dmText)
            HStack(spacing: 0) {
              quickLink("⬇️", "入库点验", ZCBizFormView("IN"))
              quickLink("⬆️", "出库点验", ZCBizFormView("OUT"))
              quickLink("🔄", "物资调拨", ZCBizFormView("TRANSFER"))
            }
            HStack(spacing: 0) {
              quickLink("♻️", "废旧处理", ZCBizFormView("SCRAP"))
              Button { tab = 2 } label: { quickCell("🔍", "库存盘点") }
              Button { tab = 3 } label: { quickCell("📒", "台账查询") }
            }
            Divider()
            NavigationLink(destination: ZCDashboardView()) {
              ZCmenuRow("📊", "仪表盘", "库存总值 · 低库存提醒 · 本月出入库")
            }
            NavigationLink(destination: ZCLifeBoardView()) {
              ZCmenuRow("🧻", "生活用品看板", "领用频率 · 到期提醒 · 标准周期")
            }
            NavigationLink(destination: ZCPredictHomeView()) {
              ZCmenuRow("🤖", "AI库存预测", "还能用多久 · 补货清单 · 异常/呆滞预警")
            }
          }.dmCard()
        }.padding(12)
      }.refreshable { await s.syncMerge() }
    }
  }
  func statCard(_ v: String, _ label: String) -> some View {
    VStack(spacing: 4) {
      Text(v).font(.system(size: 24, weight: .semibold)).foregroundColor(Color.dmBlue)
      Text(label).font(.system(size: 13)).foregroundColor(.secondary)
    }.padding(.vertical, 14).frame(maxWidth: .infinity).background(Color.dmCardBg).cornerRadius(14)
  }
  func quickCell(_ icon: String, _ name: String) -> some View {
    VStack(spacing: 6) {
      Text(icon).font(.system(size: 30))
      Text(name).font(.system(size: 14)).foregroundColor(Color.dmText)
    }.frame(maxWidth: .infinity).padding(.vertical, 8)
  }
  func quickLink<D: View>(_ icon: String, _ name: String, _ dest: D) -> some View {
    NavigationLink(destination: dest) { quickCell(icon, name) }
  }
}
func ZCmenuRow(_ icon: String, _ title: String, _ sub: String) -> some View {
  HStack(spacing: 12) {
    Text(icon).font(.system(size: 22))
      .frame(width: 46, height: 46).background(Color.dmLight).clipShape(Circle())
    VStack(alignment: .leading, spacing: 3) {
      Text(title).font(.system(size: 16, weight: .semibold)).foregroundColor(Color.dmText)
      Text(sub).font(.system(size: 13)).foregroundColor(.secondary)
    }
    Spacer()
    Text("›").foregroundColor(.secondary)
  }.padding(.vertical, 4)
}

func ZClowSpecTitle(_ item: ZCLowSpecItem) -> String {
  let specName: String = item.spec?["spec"]?.s ?? ""
  let matName: String = item.mat["name"]?.s ?? ""
  if specName.isEmpty { return matName }
  return matName + "（" + specName + "）"
}
func ZClowSpecUnit(_ item: ZCLowSpecItem) -> String {
  let u: String = item.spec?["unit"]?.s ?? ""
  if !u.isEmpty { return u }
  return item.mat["unit"]?.s ?? ""
}
func ZClowSpecLoc(_ item: ZCLowSpecItem) -> String {
  let loc: String = item.spec?["location"]?.s ?? ""
  if !loc.isEmpty { return loc }
  return item.mat["location"]?.s ?? ""
}
struct ZCTrendChart: View {
  // 数据由首页经 s.homeStats（单次遍历+缓存）算好传入，本视图不再观察 store、不再全表 filter。
  var days: [(String, Double, Double)]
  var body: some View {
    let maxV = max(1, days.map { max($0.1, $0.2) }.max() ?? 1)
    HStack(alignment: .bottom, spacing: 6) {
      ForEach(Array(days.enumerated()), id: \.offset) { _, d in
        VStack(spacing: 4) {
          HStack(alignment: .bottom, spacing: 2) {
            Rectangle().fill(Color.dmGreen).frame(width: 9, height: max(1, 110 * d.1 / maxV))
            Rectangle().fill(Color.dmRed).frame(width: 9, height: max(1, 110 * d.2 / maxV))
          }.frame(height: 112, alignment: .bottom)
          Text(d.0).font(.system(size: 10)).foregroundColor(.secondary)
        }.frame(maxWidth: .infinity)
      }
    }
  }
}

struct ZCLifeBoardView: View {
  @EnvironmentObject var s: ZCStore
  var body: some View {
    let cells = s.stockCells()
    let since = Date().timeIntervalSince1970 * 1000 - 30 * 86400000
    let list = s.materials.filter {
      ($0["category"]?.s ?? "").contains("生活") || ($0["name"]?.s ?? "").contains("生活")
    }.sorted { ($0["name"]?.s ?? "") < ($1["name"]?.s ?? "") }
    List {
      Section("🧻 生活用品看板（领用频率 · 到期提醒 · 标准周期）") {
        ForEach(Array(list.enumerated()), id: \.offset) { _, m in
          let uuid = m["uuid"]?.s ?? ""
          let outs = (s.groupedRecordsByMaterial()[uuid] ?? []).filter { ($0["type"]?.s ?? "") == "OUT" }
          let recent = outs.filter { ($0["ts"]?.n ?? 0) >= since }
          let last = outs.map { $0["ts"]?.n ?? 0 }.max() ?? 0
          let stock = s.totalStock(uuid, cells: cells)
          let warn = m["warnQty"]?.n ?? 0
          NavigationLink(destination: ZCMaterialDetail(mat: m, cells: cells[uuid] ?? [:])) {
            VStack(alignment: .leading, spacing: 3) {
              HStack {
                Text(m["name"]?.s ?? "").font(.headline)
                Spacer()
                Text(ZCfmtQ(stock) + (m["unit"]?.s ?? ""))
                  .foregroundColor(warn > 0 && stock <= warn ? Color.dmRed : Color.dmGreen)
              }
              Text("近30日领用 \(recent.count) 笔 · 共 \(ZCfmtQ(recent.reduce(0.0) { $0 + ($1["qty"]?.n ?? 0) }))\(m["unit"]?.s ?? "") · 上次领用 \(last > 0 ? ZCfmtDate(last) : "无")\(warn > 0 && stock <= warn ? " · ⚠ 到期/低库存提醒" : "")")
                .font(.caption).foregroundColor(.secondary)
            }
          }
        }
        if list.isEmpty { Text("暂无生活类物资（分类含「生活」）").foregroundColor(.secondary) }
      }
    }.navigationTitle("生活用品看板")
  }
}


// ---------- 业务 ----------
struct ZCBizMenuView: View {
  @Binding var tab: Int
  var body: some View {
    ZCPage(title: "业务办理") {
      ScrollView {
        LazyVStack(spacing: 12) {
          Text("选择业务类型进行办理。所有单据自动登记入账，可在「台账」中查询追溯。工具借还只登记借还台账，不占用库存。")
            .font(.system(size: 14)).foregroundColor(.secondary).dmCard()
          navCard("⬇️", "入库点验", "到货签收 · 数量核验", ZCBizFormView("IN"))
          navCard("⬆️", "出库点验", "发货核验 · 库存扣减", ZCBizFormView("OUT"))
          navCard("🔄", "物资调拨", "库间调拨转移", ZCBizFormView("TRANSFER"))
          navCard("♻️", "废旧物资处理", "报废审批 · 处置", ZCBizFormView("SCRAP"))
          navCard("🔧", "工具借还", "借用登记 · 归还销账（不占用库存）", ZCToolHomeView())
          navCard("💊", "药品领用", "领用登记 · 归还销账（领用扣库存）", ZCMedicineView())
          navCard("📊", "仪表盘", "库存总值 · 预警 · 本月出入库", ZCDashboardView())
          navCard("🧻", "生活用品看板", "领用频率 · 到期提醒 · 标准周期", ZCLifeBoardView())
          navCard("🤖", "AI库存预测", "还能用多久 · 补货清单 · 异常/呆滞预警", ZCPredictHomeView())
          HStack { Text("🔍 查询与统计").font(.headline).foregroundColor(Color.dmText); Spacer() }
            .padding(.top, 6)
          navCard("📦", "物资查询", "按名称/编码/规格", ZCQueryView(mode: "material"))
          navCard("📊", "库存查询", "按物资/仓库/规格", ZCQueryView(mode: "stock"))
          navCard("🙋", "领用人查询", "按领用人姓名", ZCQueryView(mode: "recipient"))
          navCard("🏢", "领用单位查询", "按领用单位", ZCQueryView(mode: "unit"))
          Button { tab = 3 } label: { ZCmenuRow("📒", "台账查询", "出入库/调拨/盘点全记录").dmCard() }
          navCard("⚠️", "库存预警物资查询", "实时库存≤预警值的物资高亮汇总", ZCQueryView(mode: "warn"))
          navCard("📈", "领用统计", "按领用人汇总领用数量与笔数", ZCQueryView(mode: "stats"))
        }.padding(12)
      }
    }
  }
  func navCard<D: View>(_ icon: String, _ t: String, _ sub: String, _ dest: D) -> some View {
    NavigationLink(destination: dest) { ZCmenuRow(icon, t, sub).dmCard() }
  }
}
struct ZCToolHomeView: View {
  var body: some View { ZCToolCenterView() }
}

struct ZCQueryView: View {
  @EnvironmentObject var s: ZCStore
  var mode: String
  @State var q = ""
  @State var whFilter = ""
  @State var locFilter = ""
  @State var statsByUnit = false
  @State var locOptions: [String] = []
  var title: String {
    ["material":"物资查询","stock":"库存查询","recipient":"领用人查询",
     "unit":"领用单位查询","warn":"库存预警物资查询","stats":"领用统计"][mode] ?? "查询"
  }
  var body: some View {
    let cells = s.stockCells()
    let sc = s.specCells()
    List {
      if mode == "warn" {
        let lows: [ZCLowSpecItem] = s.lowStockSpecs(sc).filter { item in
          q.isEmpty || s.materialMatches(item.mat, query: q)
        }
        ForEach(Array(lows.enumerated()), id: \.offset) { _, item in
          NavigationLink(destination: ZCMaterialDetail(mat: item.mat,
                                                     cells: cells[item.mat["uuid"]?.s ?? ""] ?? [:])) {
            VStack(alignment: .leading, spacing: 3) {
              HStack {
                Text(ZClowSpecTitle(item)).font(.headline).foregroundColor(Color.dmRed)
                Spacer()
                Text(ZCfmtQ(item.stock) + ZClowSpecUnit(item)).foregroundColor(Color.dmRed)
              }
              Text("预警值 \(ZCfmtQ(item.warn)) · 缺口 \(ZCfmtQ(max(0, item.warn - item.stock)))"
                   + (ZClowSpecLoc(item).isEmpty ? "" : " · 📍" + ZClowSpecLoc(item)))
                .font(.caption).foregroundColor(.secondary)
            }
          }.listRowBackground(Color.dmRed.opacity(0.10))
        }
        if lows.isEmpty { Text("暂无低库存规格").foregroundColor(Color.dmGreen) }
      } else if mode == "stats" {
        // 领用统计：名次 / 领用人（或单位）/ 累计领用 / 笔数，关键字筛选
        Section {
          Picker("统计口径", selection: $statsByUnit) {
            Text("按领用人").tag(false)
            Text("按领用单位").tag(true)
          }.pickerStyle(.segmented)
          HStack {
            Text("名次").frame(width: 44, alignment: .leading)
            Text(statsByUnit ? "领用单位" : "领用人").frame(maxWidth: .infinity, alignment: .leading)
            Text("累计领用").frame(width: 92, alignment: .trailing)
            Text("笔数").frame(width: 52, alignment: .trailing)
          }.font(.system(size: 13, weight: .semibold)).foregroundColor(.secondary)
          let groups = groupOut(key: statsByUnit ? "recipientUnit" : "recipient")
          ForEach(Array(groups.enumerated()), id: \.offset) { i, g in
            HStack {
              Text("\(i + 1)").frame(width: 44, alignment: .leading)
                .foregroundColor(i < 3 ? Color.dmOrange : .secondary).bold()
              Text(g.0.isEmpty ? "（未填）" : g.0)
                .frame(maxWidth: .infinity, alignment: .leading).lineLimit(1)
              Text(ZCfmtQ(g.1)).frame(width: 92, alignment: .trailing).foregroundColor(Color.dmBlue)
              Text("\(g.2)").frame(width: 52, alignment: .trailing).foregroundColor(.secondary)
            }.font(.system(size: 15))
          }
          if groups.isEmpty { Text("暂无领用记录").foregroundColor(.secondary) }
        }
      } else if mode == "recipient" || mode == "unit" {
        let groups = groupOut(key: mode == "unit" ? "recipientUnit" : "recipient")
        ForEach(Array(groups.enumerated()), id: \.offset) { _, g in
          VStack(alignment: .leading, spacing: 3) {
            HStack {
              Text(g.0.isEmpty ? "（未填）" : g.0).font(.headline)
              Spacer()
              Text("\(g.2) 笔 · 共 \(ZCfmtQ(g.1))").foregroundColor(Color.dmBlue)
            }
            ForEach(Array(g.3.prefix(5).enumerated()), id: \.offset) { _, r in
              Text("\(ZCfmtDate(r["ts"]?.n ?? 0)) · \(r["materialName"]?.s ?? "") \(ZCfmtQ(r["qty"]?.n ?? 0))\(r["materialUnit"]?.s ?? "")")
                .font(.caption).foregroundColor(.secondary)
            }
          }
        }
        if groups.isEmpty { Text("暂无领用记录").foregroundColor(.secondary) }
      } else if mode == "material" {
        // 物资查询：仓库下拉 + 位置筛选，结果行按规格展开（规格/总库存/各仓库存/规格仓）
        filterSection
        let rows = materialRows(sc: sc)
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
          NavigationLink(destination: ZCMaterialDetail(mat: row.mat,
                                                     cells: cells[row.mat["uuid"]?.s ?? ""] ?? [:])) {
            HStack(spacing: 10) {
              ZCPhotoThumb(photo: s.materialPhoto(row.mat), size: 40)
              VStack(alignment: .leading, spacing: 3) {
                HStack {
                  Text(row.mat["name"]?.s ?? "").font(.headline).foregroundColor(Color.dmText)
                  if ZCisDefaultSpec(row.spec) { ZCbadge("★默认", Color.dmBlue) }
                  Spacer()
                  Text("总库存 \(ZCfmtQ(row.total))\(row.unit)").foregroundColor(Color.dmBlue)
                }
                Text("规格 \(ZCspecDisplayName(row.spec, row.mat)) · 规格仓 \(s.whName(row.specWh).isEmpty ? "未设置" : s.whName(row.specWh))"
                     + (row.loc.isEmpty ? "" : " · 📍" + row.loc))
                  .font(.caption).foregroundColor(.secondary)
                Text(ZCwhStockText(s, row.mat["uuid"]?.s ?? "", row.specKey, sc, row.unit))
                  .font(.caption).foregroundColor(.secondary)
              }
            }
          }
        }
        if rows.count >= 200 { Text("仅显示前 200 行，请用搜索/仓库/位置缩小范围").font(.caption).foregroundColor(.secondary) }
        if rows.isEmpty { Text("暂无符合条件的物资").foregroundColor(.secondary) }
      } else {
        // 库存查询：物资@仓库行（每规格每仓一行），仓库下拉 + 位置筛选，预警高亮
        filterSection
        let rows = stockRows(sc: sc)
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
          NavigationLink(destination: ZCMaterialDetail(mat: row.mat,
                                                     cells: cells[row.mat["uuid"]?.s ?? ""] ?? [:])) {
            VStack(alignment: .leading, spacing: 3) {
              HStack {
                Text("\(row.mat["name"]?.s ?? "") @ \(s.whName(row.wh).isEmpty ? "未分仓" : s.whName(row.wh))")
                  .font(.headline).foregroundColor(row.warnHit ? Color.dmRed : Color.dmText)
                Spacer()
                Text(ZCfmtQ(row.qty) + row.unit)
                  .foregroundColor(row.warnHit ? Color.dmRed : Color.dmGreen)
              }
              Text("规格 \(ZCspecDisplayName(row.spec, row.mat))\(ZCisDefaultSpec(row.spec) ? " ★默认" : "")"
                   + (row.loc.isEmpty ? "" : " · 📍" + row.loc)
                   + (row.warnHit ? " · ⚠ 库存预警（规格总 \(ZCfmtQ(row.specTotal))\(row.unit) ≤ 预警 \(ZCfmtQ(row.warn))）" : ""))
                .font(.caption).foregroundColor(row.warnHit ? Color.dmRed : .secondary)
            }
          }.listRowBackground(row.warnHit ? Color.dmRed.opacity(0.10) : Color.dmCardBg)
        }
        if rows.count >= 200 { Text("仅显示前 200 行，请用搜索/仓库/位置缩小范围").font(.caption).foregroundColor(.secondary) }
        if rows.isEmpty { Text("暂无符合条件的库存行").foregroundColor(.secondary) }
      }
    }.navigationTitle(title)
    .searchable(text: $q, prompt: searchPrompt)
    .toolbar {
      if ["material", "stock", "warn"].contains(mode) {
        ToolbarItem(placement: .navigationBarTrailing) {
          ZCScanButton { code in q = code }
        }
      }
    }
    .onAppear { refreshLocOptions() }
    .onChange(of: s.dataVersion) { _ in refreshLocOptions() }
  }
  var searchPrompt: String {
    switch mode {
    case "stock": return "物资/仓库/规格"
    case "material", "warn": return "名称/编码/规格"
    case "stats": return "关键字筛选领用人/单位"
    case "unit": return "领用单位"
    default: return "领用人姓名"
    }
  }
  var filterSection: some View {
    Section("筛选") {
      Picker("仓库", selection: $whFilter) {
        Text("全部仓库").tag("")
        ForEach(Array(s.warehousesByName.enumerated()), id: \.offset) { _, w in
          Text(w["name"]?.s ?? "").tag(w["uuid"]?.s ?? "")
        }
      }
      Picker("位置", selection: $locFilter) {
        Text("全部位置").tag("")
        ForEach(locOptions, id: \.self) { loc in Text(loc).tag(loc) }
      }
    }
  }
  func refreshLocOptions() {
    var set = Set<String>()
    for m in s.materials {
      let loc = (m["location"]?.s ?? "").trimmingCharacters(in: .whitespaces)
      if !loc.isEmpty { set.insert(loc) }
    }
    for sp in s.collections["specs"] ?? [] {
      let loc = (sp["location"]?.s ?? "").trimmingCharacters(in: .whitespaces)
      if !loc.isEmpty { set.insert(loc) }
    }
    locOptions = set.sorted()
  }
  struct MatRow {
    var mat: ZCRow; var spec: ZCRow?; var specKey: String
    var total: Double; var unit: String; var specWh: String; var loc: String
  }
  func materialRows(sc: [String:[String:[String:Double]]]) -> [MatRow] {
    var out: [MatRow] = []
    for m in s.materialsByName {
      if out.count >= 200 { break }
      if !q.trimmingCharacters(in: .whitespaces).isEmpty && !s.materialMatches(m, query: q) { continue }
      let uuid = m["uuid"]?.s ?? ""
      let rows = s.specRows(uuid)
      let specs: [ZCRow?] = rows.isEmpty ? [nil] : rows.map { $0 }
      for sp in specs {
        if out.count >= 200 { break }
        let key = sp?["uuid"]?.s ?? s.specKeyOf(m["spec"]?.s ?? "")
        let specWh = (sp?["warehouseUuid"]?.s ?? "").isEmpty
          ? (m["defaultWarehouseUuid"]?.s ?? "") : (sp?["warehouseUuid"]?.s ?? "")
        if !whFilter.isEmpty && specWh != whFilter
            && abs(s.specAt(uuid, key, whFilter, sc)) <= 0.0005 { continue }
        let loc = ZCarchiveLocation(s, m, sp)
        if !locFilter.isEmpty && loc != locFilter { continue }
        out.append(MatRow(mat: m, spec: sp, specKey: key,
                          total: s.specTotal(uuid, key, sc),
                          unit: ZCunitOf(sp, m), specWh: specWh,
                          loc: loc == "未填" ? "" : loc))
      }
    }
    return out
  }
  struct StockRow {
    var mat: ZCRow; var spec: ZCRow?; var wh: String; var qty: Double
    var unit: String; var loc: String; var warn: Double; var specTotal: Double
    var warnHit: Bool { warn > 0 && specTotal <= warn }
  }
  func stockRows(sc: [String:[String:[String:Double]]]) -> [StockRow] {
    var out: [StockRow] = []
    let query = q.trimmingCharacters(in: .whitespaces)
    for m in s.materialsByName {
      if out.count >= 200 { break }
      let uuid = m["uuid"]?.s ?? ""
      let rows = s.specRows(uuid)
      let specs: [ZCRow?] = rows.isEmpty ? [nil] : rows.map { $0 }
      for sp in specs {
        if out.count >= 200 { break }
        let key = sp?["uuid"]?.s ?? s.specKeyOf(m["spec"]?.s ?? "")
        let byWh = sc[uuid]?[key] ?? [:]
        let loc = ZCarchiveLocation(s, m, sp)
        if !locFilter.isEmpty && loc != locFilter { continue }
        let warn = sp?["warnQty"]?.n ?? sp?["warn"]?.n ?? (sp == nil ? (m["warnQty"]?.n ?? 0) : 0)
        let total = s.specTotal(uuid, key, sc)
        for (wh, qty) in byWh.sorted(by: { s.whName($0.key) < s.whName($1.key) }) {
          if out.count >= 200 { break }
          if abs(qty) <= 0.0005 { continue }
          if !whFilter.isEmpty && wh != whFilter { continue }
          if !query.isEmpty {
            let hay = [m["name"]?.s ?? "", ZCspecDisplayName(sp, m), s.whName(wh),
                       m["code"]?.s ?? "", loc].joined(separator: " ")
            if !hay.localizedCaseInsensitiveContains(query)
                && !s.materialMatches(m, query: query) { continue }
          }
          out.append(StockRow(mat: m, spec: sp, wh: wh, qty: qty,
                              unit: ZCunitOf(sp, m), loc: loc == "未填" ? "" : loc,
                              warn: warn, specTotal: total))
        }
      }
    }
    return out
  }
  func groupOut(key: String) -> [(String, Double, Int, [ZCRow])] {
    var map: [String:[ZCRow]] = [:]
    for r in s.recordsByTsDesc where (r["type"]?.s ?? "") == "OUT" {
      let k = (r[key]?.s ?? "").trimmingCharacters(in: .whitespaces)
      if !q.isEmpty && !k.localizedCaseInsensitiveContains(q) { continue }
      map[k, default: []].append(r)
    }
    return map.map { k, v in
      (k, v.reduce(0.0) { $0 + ($1["qty"]?.n ?? 0) }, v.count, v)
    }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 > $1.2 }
  }
}

// ---------- 盘点 ----------
struct ZCStocktakeView: View {
  @EnvironmentObject var s: ZCStore
  struct TakeGroup: Identifiable {
    var id: String
    var rows: [ZCRow]
    var ts: Double { rows.map { $0["ts"]?.n ?? 0 }.max() ?? 0 }
    var person: String {
      let r = rows.first { !(($0["recipient"]?.s ?? "").isEmpty) }
      return r?["recipient"]?.s ?? rows.first?["operator"]?.s ?? ""
    }
    var whNames: [String] {
      var seen: [String] = []
      for r in rows {
        let n = r["whFromUuid"]?.s ?? ""
        if !seen.contains(n) { seen.append(n) }
      }
      return seen
    }
    var gain: Int { rows.filter { ($0["stocktakeDiff"]?.n ?? 0) > 0.0005 }.count }
    var loss: Int { rows.filter { ($0["stocktakeDiff"]?.n ?? 0) < -0.0005 }.count }
  }
  @State var groups: [TakeGroup] = []
  @MainActor func takeGroupLine(_ g: TakeGroup) -> String {
    let names: [String] = g.whNames.map { id in
      let n = s.whName(id)
      return n.isEmpty ? "未分仓" : n
    }
    let person = g.person.isEmpty ? "-" : g.person
    return ZCfmtDate(g.ts) + " · 盘点人 " + person + " · " + names.joined(separator: "、")
  }
  func refreshGroups() {
    var map: [String:[ZCRow]] = [:]
    var order: [String] = []
    for r in s.recordsByTsDesc where ["STOCKTAKE", "TAKE"].contains(r["type"]?.s ?? "") {
      let batch = r["batchUuid"]?.s ?? ""
      let k = batch.isEmpty
        ? "single|\(Int(r["ts"]?.n ?? 0))|\(r["operator"]?.s ?? "")" : batch
      if map[k] == nil { order.append(k) }
      map[k, default: []].append(r)
    }
    groups = order.map { TakeGroup(id: $0, rows: map[$0] ?? []) }
  }
  var body: some View {
    let list = groups
    ZCPage(title: "库存盘点") {
      ScrollView {
        LazyVStack(spacing: 12) {
          Text("盘点结果以「实点数 - 系统数」计算差异，保存后自动生成盘盈/盘亏调整入账。")
            .font(.system(size: 14)).foregroundColor(.secondary).dmCard()
          NavigationLink(destination: ZCStocktakeNewView()) { ZCblueBtn("+ 新建盘点单") }
          HStack { Text("历史盘点记录（按盘点单）").font(.headline).foregroundColor(Color.dmText); Spacer() }
            .padding(.top, 4)
          if list.isEmpty {
            VStack(spacing: 6) {
              Text("暂无盘点记录").foregroundColor(.secondary)
              Text("点击上方按钮新建盘点单").foregroundColor(.secondary).font(.system(size: 14))
            }.padding(.top, 30)
          } else {
            ForEach(Array(list.prefix(100))) { g in
              NavigationLink(destination: ZCStocktakeDetailView(rows: g.rows)) {
                VStack(alignment: .leading, spacing: 4) {
                  HStack {
                    Text("盘点单 \(ZCshortBatch(g.id))").font(.headline).foregroundColor(Color.dmText)
                    Spacer()
                    Text("\(g.rows.count) 项").foregroundColor(Color.dmBlue)
                  }
                  Text(takeGroupLine(g))
                    .font(.caption).foregroundColor(.secondary)
                  Text("盘盈 \(g.gain) 项 · 盘亏 \(g.loss) 项 · 盘平 \(g.rows.count - g.gain - g.loss) 项")
                    .font(.caption)
                    .foregroundColor(g.loss > 0 ? Color.dmRed : Color.dmGreen)
                }.dmCard()
              }
            }
          }
        }.padding(12)
      }.refreshable { await s.syncMerge() }
    }
    .onAppear { refreshGroups() }
    .onChange(of: s.dataVersion) { _ in refreshGroups() }
  }
}
struct ZCStocktakeDetailView: View {
  @EnvironmentObject var s: ZCStore
  var rows: [ZCRow]
  var body: some View {
    List {
      ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
        let diff = r["stocktakeDiff"]?.n
        VStack(alignment: .leading, spacing: 3) {
          HStack {
            Text("\(r["materialName"]?.s ?? "")\((r["materialSpec"]?.s ?? "").isEmpty ? "" : "（\(r["materialSpec"]?.s ?? "")）")")
              .font(.headline)
            Spacer()
            if let d = diff {
              ZCbadge(d > 0.0005 ? "盘盈 +\(ZCfmtQ(d))" : d < -0.0005 ? "盘亏 \(ZCfmtQ(d))" : "盘平",
                      d > 0.0005 ? Color.dmGreen : d < -0.0005 ? Color.dmRed : .secondary)
            }
          }
          Text("\(s.whName(r["whFromUuid"]?.s ?? "").isEmpty ? "未分仓" : s.whName(r["whFromUuid"]?.s ?? ""))"
               + (r["stocktakeSystem"] != nil
                  ? " · 系统数 \(ZCfmtQ(r["stocktakeSystem"]?.n ?? 0))\(r["materialUnit"]?.s ?? "")" : "")
               + " · 实点数 \(ZCfmtQ(r["qty"]?.n ?? 0))\(r["materialUnit"]?.s ?? "")")
            .font(.caption).foregroundColor(.secondary)
          if !(r["note"]?.s ?? "").isEmpty {
            Text(r["note"]?.s ?? "").font(.caption).foregroundColor(.secondary)
          }
        }
      }
    }.navigationTitle("盘点单明细 (\(rows.count))")
  }
}
struct ZCStocktakeNewView: View {
  @EnvironmentObject var s: ZCStore
  @Environment(\.dismiss) var dismiss
  @State var mode = 0  // 0 单仓库 1 全仓库 2 多仓库
  @State var selWh: Set<String> = []
  @State var person = ""
  @State var opDate = Date()
  @State var q = ""
  @State var showZero = false
  @State var inputs: [String:String] = [:]
  @State var touched: Set<String> = []
  @State var rowsCache: [TakeRow] = []
  @State var msg = ""
  struct TakeRow: Identifiable {
    var id: String
    var mat: ZCRow
    var spec: ZCRow?
    var wh: String
    var system: Double
    var unit: String
  }
  var effectiveWh: [String] {
    if mode == 1 { return s.warehousesByName.map { $0["uuid"]?.s ?? "" } }
    return s.warehousesByName.map { $0["uuid"]?.s ?? "" }.filter { selWh.contains($0) }
  }
  func buildRows() -> [TakeRow] {
    let sc = s.specCells()
    let whs = effectiveWh
    guard !whs.isEmpty else { return [] }
    var out: [TakeRow] = []
    for m in s.materialsByName {
      let uuid = m["uuid"]?.s ?? ""
      let rows = s.specRows(uuid)
      let specs: [ZCRow?] = rows.isEmpty ? [nil] : rows.map { $0 }
      for sp in specs {
        let key = sp?["uuid"]?.s ?? s.specKeyOf(m["spec"]?.s ?? "")
        for wh in whs {
          let sys = s.specAt(uuid, key, wh, sc)
          if !showZero && abs(sys) <= 0.0005 { continue }
          out.append(TakeRow(id: uuid + "|" + key + "|" + wh, mat: m, spec: sp,
                             wh: wh, system: sys, unit: ZCunitOf(sp, m)))
        }
      }
    }
    return out
  }
  var body: some View {
    let rows = rowsCache
    let shown = rows.filter { r in
      q.trimmingCharacters(in: .whitespaces).isEmpty
        || s.materialMatches(r.mat, query: q)
        || s.whName(r.wh).localizedCaseInsensitiveContains(q)
    }
    let diffCount = rows.filter { r in
      guard touched.contains(r.id), let v = Double(inputs[r.id] ?? "") else { return false }
      return abs(v - r.system) > 0.0005
    }.count
    ScrollView {
      LazyVStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 10) {
          HStack {
            Text("仓库盘点").font(.headline).foregroundColor(Color.dmText)
            ZCbadge("进行中", Color.dmOrange)
            Spacer()
          }
          Text("盘点模式").font(.system(size: 14)).foregroundColor(.secondary)
          ZCSegTabs(titles: ["单仓库", "全仓库", "多仓库"], sel: $mode)
            .onChange(of: mode) { m in
              if m == 0, selWh.count > 1, let first = effectiveWh.first { selWh = [first] }
            }
          if mode != 1 {
            Text(mode == 0 ? "选择仓库（单选）" : "选择仓库（可多选）")
              .font(.system(size: 14)).foregroundColor(.secondary)
            ForEach(Array(s.warehousesByName.enumerated()), id: \.offset) { _, w in
              let wid = w["uuid"]?.s ?? ""
              Button {
                if mode == 0 { selWh = [wid] }
                else if selWh.contains(wid) { selWh.remove(wid) } else { selWh.insert(wid) }
              } label: {
                HStack {
                  Text(selWh.contains(wid) ? "☑" : "☐")
                    .foregroundColor(selWh.contains(wid) ? Color.dmBlue : .secondary)
                  Text(w["name"]?.s ?? "").foregroundColor(Color.dmText)
                  Spacer()
                }.padding(.vertical, 4)
              }.buttonStyle(.plain)
            }
          } else {
            Text("全部 \(s.warehouses.count) 个仓库一并盘点")
              .font(.system(size: 14)).foregroundColor(.secondary)
          }
          TextField("盘点人（必填）", text: $person).textFieldStyle(.roundedBorder)
          ZCHistoryChips(values: Array(s.operatorHistory.prefix(8)), text: $person)
          DatePicker("盘点时间", selection: $opDate,
                     displayedComponents: [.date, .hourAndMinute])
        }.dmCard()
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 8) {
            Text("🔍")
            TextField("搜索物资/规格/仓库", text: $q)
              .autocapitalization(.none).disableAutocorrection(true)
          }.padding(10).background(Color.dmLight).cornerRadius(10)
          Toggle("显示系统数为 0 的行", isOn: $showZero).font(.system(size: 14))
          Text("整表 \(rows.count) 行 · 已改 \(touched.count) 行 · 有差异 \(diffCount) 行"
               + "（实点数预填系统数，只改对不上的行；保存只入账改过的行）")
            .font(.caption).foregroundColor(.secondary)
          HStack {
            Text("物资 / 规格").frame(maxWidth: .infinity, alignment: .leading)
            Text("系统数").frame(width: 70, alignment: .trailing)
            Text("实点数").frame(width: 92, alignment: .center)
            Text("差异").frame(width: 70, alignment: .trailing)
          }.font(.system(size: 13, weight: .semibold)).foregroundColor(.secondary)
        }.dmCard()
        if effectiveWh.isEmpty {
          Text("先选择要盘点的仓库").foregroundColor(.secondary).padding(.top, 16)
        } else if shown.isEmpty {
          Text("该范围暂无物资行（可打开「显示系统数为 0 的行」）")
            .foregroundColor(.secondary).padding(.top, 16)
        }
        ForEach(shown) { r in
          takeRow(r)
        }
        if !msg.isEmpty {
          Text(msg).font(.footnote).foregroundColor(Color.dmRed)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        Button { save(rows: rows) } label: { ZCblueBtn("保存盘点（生成盘盈/盘亏）") }
          .disabled(effectiveWh.isEmpty)
      }.padding(12)
    }.background(Color.dmBg)
    .navigationTitle("新建盘点单")
    .onAppear {
      if person.isEmpty { person = s.user }
      if selWh.isEmpty, let first = s.warehousesByName.first {
        selWh = [first["uuid"]?.s ?? ""]
      }
      rowsCache = buildRows()
    }
    .onChange(of: mode) { _ in rowsCache = buildRows() }
    .onChange(of: selWh) { _ in rowsCache = buildRows() }
    .onChange(of: showZero) { _ in rowsCache = buildRows() }
    .onChange(of: s.dataVersion) { _ in rowsCache = buildRows() }
  }
  func takeRow(_ r: TakeRow) -> some View {
    let text = inputs[r.id] ?? ZCfmtQ(r.system)
    let val = Double(text)
    let diff = val.map { $0 - r.system }
    return VStack(alignment: .leading, spacing: 5) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 2) {
          Text(r.mat["name"]?.s ?? "").font(.system(size: 15, weight: .semibold))
            .foregroundColor(Color.dmText)
          Text("规格 \(ZCspecDisplayName(r.spec, r.mat))\(ZCisDefaultSpec(r.spec) ? " ★默认" : "")"
               + " · \(s.whName(r.wh).isEmpty ? "未分仓" : s.whName(r.wh))"
               + " · 📍\(ZCarchiveLocation(s, r.mat, r.spec))")
            .font(.caption).foregroundColor(.secondary)
        }
        Spacer()
        if touched.contains(r.id) { ZCbadge("已改", Color.dmOrange) }
      }
      HStack {
        Text("系统数 \(ZCfmtQ(r.system))\(r.unit)")
          .font(.system(size: 14)).foregroundColor(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
        TextField("实点数", text: Binding(
          get: { inputs[r.id] ?? ZCfmtQ(r.system) },
          set: { inputs[r.id] = $0; touched.insert(r.id) }))
          .keyboardType(.decimalPad).textFieldStyle(.roundedBorder).frame(width: 92)
        Text(diff.map { ($0 > 0 ? "+" : "") + ZCfmtQ($0) } ?? "—")
          .font(.system(size: 14, weight: .semibold))
          .foregroundColor(diff == nil ? Color.dmRed
                           : abs(diff ?? 0) <= 0.0005 ? .secondary
                           : (diff ?? 0) > 0 ? Color.dmGreen : Color.dmRed)
          .frame(width: 70, alignment: .trailing)
      }
    }.dmCard()
  }
  func save(rows: [TakeRow]) {
    let who = person.trimmingCharacters(in: .whitespaces)
    guard !who.isEmpty else { msg = "请填盘点人"; return }
    guard !effectiveWh.isEmpty else { msg = "请选择仓库"; return }
    let changed = rows.filter { touched.contains($0.id) }
    guard !changed.isEmpty else {
      msg = "还没有改任何实点数：把对不上的行改成实点数再保存（全对上时改一行再改回即可留单）"
      return
    }
    for r in changed {
      guard let v = Double(inputs[r.id] ?? ""), v.isFinite, v >= 0 else {
        msg = "「\(r.mat["name"]?.s ?? "")」实点数须填不小于 0 的数字"
        return
      }
    }
    let batch = UUID().uuidString.lowercased()
    let ts = opDate.timeIntervalSince1970 * 1000
    let modeName = ["单仓库", "全仓库", "多仓库"][mode]
    let drafts: [ZCRecordDraft] = changed.map { r in
      let v = Double(inputs[r.id] ?? "") ?? r.system
      let d = v - r.system
      let tag = d > 0.0005 ? "盘盈" : d < -0.0005 ? "盘亏" : "盘平"
      return ZCRecordDraft(
        type: "STOCKTAKE", mat: r.mat, spec: r.spec, whUuid: r.wh, qty: v,
        recipient: who, operatorName: who, reason: "库存盘点",
        note: "\(tag) \(ZCfmtQ(d))\(r.unit)（系统数 \(ZCfmtQ(r.system)) → 实点数 \(ZCfmtQ(v))，\(modeName)盘点）",
        batch: batch, ts: ts,
        extra: ["stocktakeSystem": .num(r.system), "stocktakeDiff": .num(d)])
    }
    s.addRecords(drafts)
    msg = ""
    dismiss()
  }
}

// ---------- 台账 ----------
struct ZCLedgerView: View {
  @EnvironmentObject var s: ZCStore
  @State var q = ""
  @State var filter = "全部"
  @State var shareURL: URL? = nil
  @State var msg = ""
  @State var gateTitle = ""
  @State var gateAction: (() -> Void)? = nil
  func gated(_ title: String, _ act: @escaping () -> Void) {
    msg = "已点\(title)，请输操作密码"
    DMExport.gate(title: title, onPass: act) { msg = $0 }
  }
  var body: some View {
    let matByUuid = s.materialsByUuid()
    let recs = filtered(matByUuid: matByUuid)
    let sc = s.specCells()
    ZCPage(title: "台账查询") {
      ScrollView {
        LazyVStack(spacing: 12) {
          HStack(spacing: 4) {
            ForEach(["全部", "入库", "出库", "报废", "工具", "药品"], id: \.self) { f in
              Button(f) { filter = f }
                .font(.system(size: 15))
                .foregroundColor(filter == f ? Color.dmBlue : .secondary)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(filter == f ? Color.dmLight : Color.clear).cornerRadius(16)
            }
            Spacer()
          }.padding(8).background(Color.dmCardBg).cornerRadius(14)
          HStack(spacing: 8) {
            Text("🔍")
            TextField("搜索物资/领用人/单位/事由/工具借还", text: $q)
            ZCScanButton { code in
              if let hit = s.materialByCode(code) {
                q = hit.mat["name"]?.s ?? code
                msg = "已按扫码编码 \(code) 筛选「\(hit.mat["name"]?.s ?? "")」台账"
              } else {
                q = code
                msg = "未找到编码 \(code) 对应的物资档案，已填入搜索框，可改用文字搜索"
              }
            }
          }.padding(13).background(Color.dmCardBg).cornerRadius(14)
          HStack(spacing: 10) {
            smallBtn("导出\nCSV") { gated("导出台账 CSV") { DMExport.deliver(exportLedgerFile(recs, ext: "csv", sep: ",")) { msg = $0 } } }
            smallBtn("导出\nTSV表格") { gated("导出台账 TSV表格") { DMExport.deliver(exportLedgerFile(recs, ext: "tsv", sep: "\t")) { msg = $0 } } }
            smallBtn("备份数\n据") { gated("备份数据") { DMExport.deliver(s.writeTemp("zhicang-backup.json", s.exportJSON())) { msg = $0 } } }
            smallBtn("还原数\n据") { gated("还原数据") { DMExport.pickJSON({ url in s.importJSONFile(url) { msg = $0 } }) { msg = $0 } } }
          }
          HStack(spacing: 10) {
            NavigationLink(destination: ZCAdjustHistoryView()) {
              Text("调整历史").foregroundColor(Color.dmBlue)
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(Color.dmLight).cornerRadius(10)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.dmBlue.opacity(0.6)))
            }
            Button { gated("导入数据") { DMExport.pickJSON({ url in s.importJSONFile(url) { msg = $0 } }) { msg = $0 } } } label: {
              Text("导入数据").foregroundColor(Color.dmBlue)
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(Color.dmLight).cornerRadius(10)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.dmBlue.opacity(0.6)))
            }
          }
          Button { gated("导出物资档案") { DMExport.deliver(exportArchiveFile()) { msg = $0 } } } label: {
            Text("📦 导出物资档案 TSV表格（含实时库存与预警）").font(.headline).foregroundColor(.white)
              .frame(maxWidth: .infinity).padding(.vertical, 14)
              .background(Color.dmOrange).cornerRadius(10)
          }
          if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(Color.dmBlue) }
          Text("共 \(recs.count) 条\(recs.count > 200 ? "（显示最新 200 条）" : "")")
            .font(.caption).foregroundColor(.secondary).frame(maxWidth: .infinity, alignment: .leading)
          ForEach(Array(recs.prefix(200).enumerated()), id: \.offset) { _, r in
            ledgerCard(r, sc: sc, matByUuid: matByUuid)
          }
          if recs.isEmpty { Text("暂无台账记录").foregroundColor(.secondary).padding(.top, 20) }
        }.padding(12)
      }.refreshable { await s.syncMerge() }
    }
  }
  func smallBtn(_ t: String, _ act: @escaping () -> Void) -> some View {
    Button(action: act) {
      Text(t).font(.system(size: 15)).foregroundColor(Color.dmBlue)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity).padding(.vertical, 10)
        .background(Color.dmLight).cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.dmBlue.opacity(0.6)))
    }
  }
  func filtered(matByUuid: [String:ZCRow]) -> [ZCRow] {
    // recordsByTsDesc 为缓存降序表：先排序后 filter 与原 filter 后 sorted 逐项一致，省每次全量排序。
    s.recordsByTsDesc.filter { r in
      let t = r["type"]?.s ?? ""
      switch filter {
      case "入库": if t != "IN" { return false }
      case "出库": if t != "OUT" { return false }
      case "报废": if t != "SCRAP" { return false }
      case "工具": if t != "TOOL_OUT" && t != "TOOL_IN" { return false }
      case "药品":
        let m = matByUuid[r["materialUuid"]?.s ?? ""]
        if !((t == "IN" || t == "OUT") && s.isMedMaterial(m)) && !s.isMedRecord(r) { return false }
        if s.isHiddenMedZero(r) { return false }
      default: break
      }
      if q.isEmpty { return true }
      let hay = [r["materialName"]?.s ?? "", r["materialSpec"]?.s ?? "", r["recipient"]?.s ?? "",
                 r["recipientUnit"]?.s ?? "", r["reason"]?.s ?? "", r["note"]?.s ?? "",
                 r["operator"]?.s ?? "", s.recordLocation(r, matByUuid: matByUuid),
                 s.whName(r["whFromUuid"]?.s ?? ""), s.whName(r["whToUuid"]?.s ?? "")]
        .joined(separator: " ")
      return hay.localizedCaseInsensitiveContains(q)
    }
  }
  func ledgerCard(_ r: ZCRow, sc: [String:[String:[String:Double]]],
                  matByUuid: [String:ZCRow]) -> some View {
    // 对齐安卓 LedgerFragment：出库行「剩余」=本行规格在来源仓；工具借还「剩余可借」=max(0,本行规格总)；
    // 其余「规格库存」=本行规格全仓。信息行：类型 · 仓库 · 货位 · 经手人（工具/药品行显示借用人/领用人）。
    let t = r["type"]?.s ?? ""
    let matUuid = r["materialUuid"]?.s ?? ""
    let specKey = s.resolveSpecKey(r)
    let unit = r["materialUnit"]?.s ?? ""
    let qtyText: String
    let qtyColor: Color
    switch t {
    case "TRANSFER": qtyText = "调拨 " + ZCfmtQ(r["qty"]?.n ?? 0) + unit; qtyColor = Color.dmBlue
    case "STOCKTAKE", "TAKE": qtyText = "盘点 " + ZCfmtQ(r["qty"]?.n ?? 0) + unit; qtyColor = Color.dmOrange
    case "TOOL_OUT": qtyText = "借出 " + ZCfmtQ(r["qty"]?.n ?? 0) + unit; qtyColor = Color.dmOrange
    case "TOOL_IN": qtyText = "归还 " + ZCfmtQ(r["qty"]?.n ?? 0) + unit; qtyColor = Color.dmGreen
    case "IN", "OPENING": qtyText = "+" + ZCfmtQ(r["qty"]?.n ?? 0) + unit; qtyColor = Color.dmGreen
    default: qtyText = "-" + ZCfmtQ(r["qty"]?.n ?? 0) + unit; qtyColor = Color.dmRed
    }
    let remainText: String
    if t == "OUT" {
      remainText = "剩余 " + ZCfmtQ(s.specAt(matUuid, specKey, r["whFromUuid"]?.s ?? "", sc)) + unit
    } else if t == "TOOL_OUT" || t == "TOOL_IN" {
      remainText = "剩余可借 " + ZCfmtQ(s.specAvailBorrow(matUuid, specKey, sc)) + unit
    } else {
      remainText = "规格库存 " + ZCfmtQ(s.specTotal(matUuid, specKey, sc)) + unit
    }
    let mat = matByUuid[matUuid]
    let defWhName = s.whName(mat?["defaultWarehouseUuid"]?.s ?? "")
    let wh: String
    if t == "TRANSFER" {
      wh = s.whName(r["whFromUuid"]?.s ?? "") + " → " + s.whName(r["whToUuid"]?.s ?? "")
    } else if t == "IN" || t == "OPENING" {
      let n = s.whName(r["whToUuid"]?.s ?? ""); wh = n.isEmpty ? defWhName : n
    } else {
      let n = s.whName(r["whFromUuid"]?.s ?? ""); wh = n.isEmpty ? defWhName : n
    }
    let op = r["operator"]?.s ?? ""
    let loc = s.recordLocation(r, matByUuid: matByUuid)
    let infoLine: String
    if t == "TOOL_OUT" || t == "TOOL_IN" {
      let borrower = (r["recipient"]?.s ?? "").isEmpty ? "-" : (r["recipient"]?.s ?? "")
      infoLine = "\(ZCtypeName(t)) · \(wh.isEmpty ? "-" : wh) · 借用人 \(borrower) · \(op.isEmpty ? "-" : op)"
    } else if s.isMedRecord(r) {
      let borrower = (r["recipient"]?.s ?? "").isEmpty ? "-" : (r["recipient"]?.s ?? "")
      infoLine = "\(ZCtypeName(t)) · \(wh.isEmpty ? "-" : wh) · 领用人 \(borrower) · \(op.isEmpty ? "-" : op)"
    } else {
      infoLine = "\(ZCtypeName(t)) · \(wh.isEmpty ? "-" : wh) · \(loc.isEmpty ? "-" : loc) · \(op.isEmpty ? "-" : op)"
    }
    let bottom = [r["recipient"]?.s ?? "", r["recipientUnit"]?.s ?? "",
                  ["库存盘点", "物资调拨", "工具借出", "工具归还"].contains(r["reason"]?.s ?? "")
                    ? "" : (r["reason"]?.s ?? ""),
                  r["note"]?.s ?? ""]
      .filter { !$0.isEmpty }.joined(separator: " · ")
    return VStack(alignment: .leading, spacing: 7) {
      HStack(alignment: .top) {
        Text("\(r["materialName"]?.s ?? "")\((r["materialSpec"]?.s ?? "").isEmpty ? "" : "（\(r["materialSpec"]?.s ?? "")）")")
          .font(.system(size: 16, weight: .semibold)).foregroundColor(Color.dmText)
        Spacer()
        Text(qtyText)
          .font(.system(size: 15, weight: .semibold))
          .foregroundColor(qtyColor)
          .padding(.horizontal, 12).padding(.vertical, 5)
          .background(qtyColor.opacity(0.12)).cornerRadius(16)
      }
      Text(remainText)
        .font(.system(size: 13)).foregroundColor(.secondary)
        .frame(maxWidth: .infinity, alignment: .trailing)
      Text(infoLine)
        .font(.system(size: 14)).foregroundColor(.secondary)
      HStack(spacing: 8) {
        Text(ZCfmtDate(r["ts"]?.n ?? 0)).font(.system(size: 13)).foregroundColor(Color.dmBlue)
          .padding(.horizontal, 10).padding(.vertical, 4)
          .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.dmBlue.opacity(0.5)))
        Text(bottom.isEmpty ? "-" : bottom)
          .font(.system(size: 13)).foregroundColor(.secondary).lineLimit(1)
      }
    }.dmCard()
  }
  func exportLedgerFile(_ recs: [ZCRow], ext: String, sep: String) -> URL {
    let sc = s.specCells()
    let matByUuid = s.materialsByUuid()
    let alive = Set(s.materials.map { $0["uuid"]?.s ?? "" })
    var lines = [["类型", "物资", "规格", "单位", "仓库", "位置", "数量", "当前库存",
                  "经手人", "领用人", "领用单位", "时间", "备注"].joined(separator: sep)]
    for r in recs {
      // 安卓口径：已删档案的台账不导出；药品消耗/还0记录不导出
      if !alive.contains(r["materialUuid"]?.s ?? "") { continue }
      if s.isHiddenMedZero(r) { continue }
      let t = r["type"]?.s ?? ""
      let matUuid = r["materialUuid"]?.s ?? ""
      let specKey = s.resolveSpecKey(r)
      let mat = matByUuid[matUuid]
      var wh: String
      if t == "TRANSFER" {
        wh = s.whName(r["whFromUuid"]?.s ?? "") + " → " + s.whName(r["whToUuid"]?.s ?? "")
      } else if t == "IN" || t == "OPENING" {
        wh = s.whName(r["whToUuid"]?.s ?? "")
      } else {
        wh = s.whName(r["whFromUuid"]?.s ?? "")
      }
      if wh.isEmpty { wh = s.whName(mat?["defaultWarehouseUuid"]?.s ?? "") }
      let remain = t == "OUT"
        ? s.specAt(matUuid, specKey, r["whFromUuid"]?.s ?? "", sc)
        : s.specTotal(matUuid, specKey, sc)
      lines.append([ZCtypeName(t), r["materialName"]?.s ?? "", r["materialSpec"]?.s ?? "",
                    r["materialUnit"]?.s ?? "", wh, s.recordLocation(r, matByUuid: matByUuid),
                    ZCfmtQ(r["qty"]?.n ?? 0), ZCfmtQ(remain),
                    r["operator"]?.s ?? "", r["recipient"]?.s ?? "",
                    r["recipientUnit"]?.s ?? "", ZCfmtDate(r["ts"]?.n ?? 0), r["note"]?.s ?? ""]
        .map { ZCexportCell($0, sep: sep) }.joined(separator: sep))
    }
    return s.writeTemp(ext == "tsv" ? "台账TSV表格.tsv" : "ledger.\(ext)", lines.joined(separator: "\r\n"))
  }
  func exportArchiveFile() -> URL {
    let sc = s.specCells()
    let cellsAll = s.stockCells()
    var lines = [["物资", "规格", "单位", "编码", "分类", "默认仓", "位置", "实时库存", "预警值", "预警状态", "单价"].joined(separator: "\t")]
    for m in s.materialsByName {
      let uuid = m["uuid"]?.s ?? ""
      let rows = s.specRows(uuid)
      if rows.isEmpty {
        let stock = s.totalStock(uuid, cells: cellsAll)
        let warn = m["warnQty"]?.n ?? 0
        lines.append([m["name"]?.s ?? "", m["spec"]?.s ?? "", m["unit"]?.s ?? "", m["code"]?.s ?? "",
                      m["category"]?.s ?? "", s.whName(m["defaultWarehouseUuid"]?.s ?? ""),
                      m["location"]?.s ?? "", ZCfmtQ(stock), ZCfmtQ(warn),
                      warn > 0 && stock <= warn ? "⚠ 库存预警" : "正常",
                      ZCfmtQ(m["price"]?.n ?? m["unitPrice"]?.n ?? 0)]
          .map { ZCexportCell($0, sep: "\t") }.joined(separator: "\t"))
      } else {
        for sp in rows {
          let key = sp["uuid"]?.s ?? ""
          let stock = s.specTotal(uuid, key, sc)
          let warn = sp["warnQty"]?.n ?? sp["warn"]?.n ?? 0
          let whUuid = (sp["warehouseUuid"]?.s ?? "").isEmpty
            ? (m["defaultWarehouseUuid"]?.s ?? "") : (sp["warehouseUuid"]?.s ?? "")
          lines.append([m["name"]?.s ?? "", sp["spec"]?.s ?? sp["name"]?.s ?? "",
                        (sp["unit"]?.s ?? "").isEmpty ? (m["unit"]?.s ?? "") : (sp["unit"]?.s ?? ""),
                        sp["code"]?.s ?? "", m["category"]?.s ?? "", s.whName(whUuid),
                        sp["location"]?.s ?? "", ZCfmtQ(stock), ZCfmtQ(warn),
                        warn > 0 && stock <= warn ? "⚠ 库存预警" : "正常",
                        ZCfmtQ(sp["price"]?.n ?? sp["unitPrice"]?.n ?? 0)]
            .map { ZCexportCell($0, sep: "\t") }.joined(separator: "\t"))
        }
      }
    }
    return s.writeTemp("物资档案含库存预警TSV表格.tsv", lines.joined(separator: "\r\n"))
  }
}
struct ZCAdjustHistoryView: View {
  @EnvironmentObject var s: ZCStore
  var body: some View {
    let list = (s.collections["adjusts"] ?? []).sorted { ($0["ts"]?.n ?? $0["updatedAt"]?.n ?? 0) > ($1["ts"]?.n ?? $1["updatedAt"]?.n ?? 0) }
    List {
      ForEach(Array(list.prefix(200).enumerated()), id: \.offset) { _, r in
        VStack(alignment: .leading, spacing: 2) {
          Text([r["materialName"]?.s ?? "", r["type"]?.s ?? "", ZCfmtQ(r["qty"]?.n ?? 0)]
            .filter { !$0.isEmpty }.joined(separator: " · ")).font(.headline)
          Text([ZCfmtDate(r["ts"]?.n ?? r["updatedAt"]?.n ?? 0), r["reason"]?.s ?? "", r["note"]?.s ?? "", r["operator"]?.s ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · "))
            .font(.caption).foregroundColor(.secondary)
        }
      }
      if list.isEmpty { Text("暂无调整历史").foregroundColor(.secondary) }
    }.navigationTitle("调整历史 (\(list.count))")
  }
}


// ---------- 物资主数据（物资档案 / 仓库档案） ----------
struct ZCMaterialsView: View {
  @EnvironmentObject var s: ZCStore
  @State var mode = "material"
  @State var q = ""
  // 单 sheet(item:) 承载新增/编辑（原 4 个 .sheet + 3 个 confirmationDialog 叠挂同视图会哑火；
  // 删除/清理确认改 DMExport UIKit 直呈）
  enum ZCMatSheet: Identifiable {
    case addMat, editMat(ZCRow), addWh, editWh(ZCRow)
    var id: String {
      switch self {
      case .addMat: return "addMat"
      case .editMat(let m): return "editMat-" + (m["uuid"]?.s ?? "")
      case .addWh: return "addWh"
      case .editWh(let w): return "editWh-" + (w["uuid"]?.s ?? "")
      }
    }
  }
  @State var sheet: ZCMatSheet? = nil
  @State var limit = 100
  @State var msg = ""
  @AppStorage("dmShowSearch") var showSearch = true
  var body: some View {
    let cells = s.stockCells()
    let sc = s.specCells()
    let grouped = predGroupedRecords(s)
    // materialsByName 为缓存的按名排序表：先排序后 filter 与原 filter 后 sorted 逐项一致。
    // 泛搜索走预建索引缓存（名称/编码/规格/类别/位置/仓库/拼音/斜杠别名），输入即时过滤
    let list = q.trimmingCharacters(in: .whitespaces).isEmpty
      ? s.materialsByName
      : s.materialsByName.filter { s.materialMatches($0, query: q) }
    ZCPage(title: "物资主数据") {
      ScrollView {
        LazyVStack(spacing: 12) {
          HStack(spacing: 12) {
            Button { mode = "material" } label: {
              Text("📦 物资档案").font(.headline)
                .foregroundColor(mode == "material" ? .white : Color.dmBlue)
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(mode == "material" ? Color.dmBlue : Color.dmLight).cornerRadius(12)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.dmBlue.opacity(mode == "material" ? 0 : 0.6)))
            }
            Button { mode = "warehouse" } label: {
              Text("🏭 仓库档案").font(.headline)
                .foregroundColor(mode == "warehouse" ? .white : Color.dmBlue)
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(mode == "warehouse" ? Color.dmBlue : Color.dmLight).cornerRadius(12)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.dmBlue.opacity(mode == "warehouse" ? 0 : 0.6)))
            }
          }
          if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(Color.dmBlue) }
          if mode == "material" {
            if showSearch {
            HStack(spacing: 8) {
              Text("🔍")
              TextField("搜索物资：名称/编码/规格/类别（支持拼音、多词）", text: $q)
                .autocapitalization(.none).disableAutocorrection(true)
              if !q.isEmpty {
                Button { q = "" } label: { Text("✕").foregroundColor(.secondary) }
              }
              ZCScanButton { code in
                q = code
                msg = s.materialByCode(code) != nil
                  ? "已按扫码编码 \(code) 筛选"
                  : "未找到编码 \(code) 对应的物资档案，已填入搜索框，可改用文字搜索名称"
              }
            }
            .padding(13).background(Color.dmCardBg).cornerRadius(14)
            }
            NavigationLink(destination: ZCMergeView(auto: true)) { ZCgrayBtn("🧬 重复档案归并（同名档案合并）") }
            NavigationLink(destination: ZCMergeView(auto: false)) { ZCgrayBtn("🔀 手动档案合并（自选档案合并）") }
            Button {
              let n = s.codeCount()
              if n == 0 { msg = "当前没有可清理的编码（物资档案与规格行编码均为空）"; return }
              DMExport.gate(title: "清理编码（共 \(n) 条）", onPass: {
                DMExport.confirm(title: "清理全部 \(n) 条编码（供应商货号）？",
                  message: "含物资档案与规格行编码，清理前自动存本地快照，清理后同步到云端。确定？",
                  onYes: { msg = "已清理 \(s.clearCodes()) 条编码（清理前已存本地快照），正在同步…" }) { msg = $0 }
              }) { msg = $0 }
            } label: { ZCgrayBtn("🧹 清理送货单编码（清供应商货号）") }
            VStack(alignment: .leading, spacing: 12) {
              Text("📦 物资档案（\(list.count)）").font(.headline).foregroundColor(Color.dmText)
              Button { sheet = .addMat } label: {
                Text("+ 新增物资").font(.headline).foregroundColor(.white)
                  .padding(.horizontal, 22).padding(.vertical, 12)
                  .background(Color.dmBlue).cornerRadius(10)
              }
            }.dmCard()
            ForEach(Array(list.prefix(limit).enumerated()), id: \.offset) { _, m in
              materialCard(m, cells: cells, grouped: grouped, sc: sc)
            }
            if list.count > limit {
              Button("显示更多（已显示 \(limit) / \(list.count)）") { limit += 100 }
                .foregroundColor(Color.dmBlue).padding(.vertical, 8)
            }
          } else {
            VStack(alignment: .leading, spacing: 12) {
              Text("🏭 仓库档案（\(s.warehouses.count)）").font(.headline).foregroundColor(Color.dmText)
              Button { sheet = .addWh } label: {
                Text("+ 新增仓库").font(.headline).foregroundColor(.white)
                  .padding(.horizontal, 22).padding(.vertical, 12)
                  .background(Color.dmBlue).cornerRadius(10)
              }
            }.dmCard()
            ForEach(Array(s.warehousesByName.enumerated()), id: \.offset) { _, w in
              VStack(alignment: .leading, spacing: 6) {
                NavigationLink(destination: ZCWarehouseDetail(wh: w)) {
                  VStack(alignment: .leading, spacing: 4) {
                    Text(w["name"]?.s ?? "").font(.system(size: 17, weight: .semibold)).foregroundColor(Color.dmText)
                    Text(whNote(w)).font(.system(size: 14)).foregroundColor(.secondary)
                  }.frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 12) {
                  Button("编辑") { sheet = .editWh(w) }.buttonStyle(.plain).foregroundColor(Color.dmBlue)
                    .padding(.horizontal, 22).padding(.vertical, 9)
                    .background(Color.dmLight).cornerRadius(8)
                  Button("删除") {
                    DMExport.confirm(title: "删除仓库「\(w["name"]?.s ?? "")」？",
                      message: "删除会同步到云端，整行存本机回收站可恢复；该仓台账行将不再计入库存（与安卓已删仓口径一致）。确定？",
                      onYes: { s.deleteWarehouse(uuid: w["uuid"]?.s ?? ""); msg = "已删除，正在同步…" }) { msg = $0 }
                  }.buttonStyle(.plain).foregroundColor(Color.dmRed)
                    .padding(.horizontal, 22).padding(.vertical, 9)
                    .background(Color.dmRed.opacity(0.12)).cornerRadius(8)
                }
              }.dmCard()
            }
          }
        }.padding(12)
      }.refreshable { await s.syncMerge() }
    }
    .sheet(item: $sheet) { sh in
      Group {
        if case .addMat = sh {
          NavigationView { ZCMaterialEditView(mat: nil) }
        } else if case .editMat(let m) = sh {
          NavigationView { ZCMaterialEditView(mat: m) }
        } else if case .addWh = sh {
          NavigationView { ZCWarehouseEditView(wh: nil) }
        } else if case .editWh(let w) = sh {
          NavigationView { ZCWarehouseEditView(wh: w) }
        } else {
          EmptyView()
        }
      }
    }
  }
  func specSummaryText(_ m: ZCRow, sc: [String:[String:[String:Double]]]) -> String {
    let rows = s.specRows(m["uuid"]?.s ?? "")
    guard rows.count > 1 else { return "" }
    return rows.map { sp in
      let unit = (sp["unit"]?.s ?? "").isEmpty ? (m["unit"]?.s ?? "") : (sp["unit"]?.s ?? "")
      return "\(sp["spec"]?.s ?? "未填") \(ZCfmtQ(s.specTotal(m["uuid"]?.s ?? "", sp["uuid"]?.s ?? "", sc)))\(unit)"
    }.joined(separator: " · ")
  }
  func whNote(_ w: ZCRow) -> String {
    let n = w["note"]?.s ?? ""
    if !n.isEmpty { return n }
    let r = w["remark"]?.s ?? ""
    return r.isEmpty ? (w["description"]?.s ?? "") : r
  }
  func materialCard(_ m: ZCRow, cells: [String:[String:Double]], grouped: [String:[ZCRow]],
                    sc: [String:[String:[String:Double]]]) -> some View {
    let total = s.totalStock(m["uuid"]?.s ?? "", cells: cells)
    let price = m["price"]?.n ?? m["unitPrice"]?.n ?? 0
    return VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .top) {
        ZCPhotoThumb(photo: s.materialPhoto(m), size: 44)
        NavigationLink(destination: ZCMaterialDetail(mat: m, cells: cells[m["uuid"]?.s ?? ""] ?? [:])) {
          Text(m["name"]?.s ?? "").font(.system(size: 17, weight: .semibold))
            .foregroundColor(Color.dmText).multilineTextAlignment(.leading)
        }
        Spacer()
        VStack(alignment: .trailing, spacing: 1) {
          Text("单价").font(.system(size: 12)).foregroundColor(.secondary)
          Text(String(format: "¥%.2f", price)).font(.system(size: 16, weight: .semibold)).foregroundColor(Color.dmText)
          Text(m["unit"]?.s ?? "").font(.system(size: 12)).foregroundColor(.secondary)
        }
      }
      if !(m["spec"]?.s ?? "").isEmpty {
        Text(m["spec"]?.s ?? "").font(.system(size: 14)).foregroundColor(.secondary)
      }
      Text("默认仓：\(s.whName(m["defaultWarehouseUuid"]?.s ?? "")) · 总库存：\(ZCfmtQ(total))\(m["unit"]?.s ?? "")")
        .font(.system(size: 14)).foregroundColor(.secondary)
      let specSummary = specSummaryText(m, sc: sc)
      if !specSummary.isEmpty {
        Text(specSummary).font(.system(size: 13)).foregroundColor(Color.dmBlue)
      }
      if !(m["location"]?.s ?? "").isEmpty {
        Text("位置：\(m["location"]?.s ?? "")").font(.system(size: 14)).foregroundColor(.secondary)
      }
      ZCPredictSummaryLine(mat: m, grouped: grouped, cells: cells)
      HStack(spacing: 12) {
        NavigationLink(destination: ZCBizFormView("OUT", presetMat: m)) {
          Text("办理").foregroundColor(Color.dmBlue)
            .padding(.horizontal, 22).padding(.vertical, 9)
            .background(Color.dmLight).cornerRadius(8)
        }
        Button("编辑") { sheet = .editMat(m) }.buttonStyle(.plain).foregroundColor(Color.dmBlue)
          .padding(.horizontal, 22).padding(.vertical, 9)
          .background(Color.dmLight).cornerRadius(8)
        Button("删除") {
          DMExport.confirm(title: "删除物资「\(m["name"]?.s ?? "")」？",
            message: "删除会同步到云端，整行存本机回收站可恢复，台账记录保留。确定？",
            onYes: { s.deleteMaterial(uuid: m["uuid"]?.s ?? ""); msg = "已删除，正在同步…" }) { msg = $0 }
        }.buttonStyle(.plain).foregroundColor(Color.dmRed)
          .padding(.horizontal, 22).padding(.vertical, 9)
          .background(Color.dmRed.opacity(0.12)).cornerRadius(8)
      }.padding(.top, 2)
    }.dmCard()
  }
}

struct ZCWarehouseEditView: View {
  @EnvironmentObject var s: ZCStore
  var wh: ZCRow?
  @Environment(\.dismiss) var dismiss
  @State var name = ""
  @State var note = ""
  @State var msg = ""
  var body: some View {
    Form {
      TextField("仓库名称（必填）", text: $name)
      TextField("备注", text: $note)
      Button(wh == nil ? "新增仓库" : "保存修改") {
        if let e = s.saveWarehouse(uuid: wh?["uuid"]?.s, name: name, note: note) { msg = e }
        else { dismiss() }
      }.foregroundColor(Color.dmBlue)
      if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(Color.dmRed) }
    }.navigationTitle(wh == nil ? "新增仓库" : "编辑仓库")
    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
    .onAppear {
      if name.isEmpty, let w = wh {
        name = w["name"]?.s ?? ""
        note = w["note"]?.s ?? w["remark"]?.s ?? ""
      }
    }
  }
}

struct ZCMergeView: View {
  @EnvironmentObject var s: ZCStore
  var auto: Bool
  @State var sourceQ = ""
  @State var targetQ = ""
  @State var source: ZCRow? = nil
  @State var target: ZCRow? = nil
  @State var msg = ""
  @State var confirmMerge = false
  var canMerge: Bool {
    guard let a = source, let b = target else { return false }
    return (a["uuid"]?.s ?? "") != (b["uuid"]?.s ?? "")
      && !(a["uuid"]?.s ?? "").isEmpty && !(b["uuid"]?.s ?? "").isEmpty
  }
  var body: some View {
    List {
      Section("合并规则") {
        Text("源档案的台账记录与规格行全部转移到目标档案，源档案删除并同步云端（整行存本机回收站）；目标档案的名称/规格/默认仓不变。合并前自动存本地快照，选错先「重选」。两个档案都选好且不是同一条时，下方按钮才可点。")
          .font(.system(size: 14)).foregroundColor(.secondary)
      }
      if auto {
        let groups = dupGroups()
        Section("同名档案（\(groups.count) 组）") {
          ForEach(Array(groups.enumerated()), id: \.offset) { _, g in
            VStack(alignment: .leading, spacing: 4) {
              Text(g.0).font(.headline)
              ForEach(Array(g.1.enumerated()), id: \.offset) { _, m in
                Text("· 规格 \(m["spec"]?.s ?? "未填") · 编码 \(m["code"]?.s ?? "")")
                  .font(.caption).foregroundColor(.secondary)
              }
              Button("归并到第一条（台账一并转移）") {
                let group = g
                DMExport.confirm(title: "归并同名档案「\(group.0)」？",
                  message: "其余 \(group.1.count - 1) 条档案的台账与规格将转移到第一条并删除源档案，归并前自动存本地快照。确定？",
                  onYes: {
                    var n = 0
                    // 自动归并整组只在首条合并前存一份本地快照，后续条目不再重复存
                    for m in group.1.dropFirst() {
                      s.mergeMaterial(from: m, into: group.1[0], snapshotBefore: n == 0); n += 1
                    }
                    msg = "已归并 \(n) 条档案（归并前已存本地快照），正在同步…"
                  }) { msg = $0 }
              }.font(.footnote).foregroundColor(Color.dmBlue)
            }
          }
          if groups.isEmpty { Text("暂无同名重复档案").foregroundColor(.secondary) }
        }
      } else {
        Section("源档案（将被合并删除）") { picker(q: $sourceQ, sel: $source) }
        Section("目标档案（保留）") { picker(q: $targetQ, sel: $target) }
        Section {
          Button {
            confirmMerge = true
          } label: {
            Text("合并所选档案（台账一并转移）")
              .font(.headline)
              .foregroundColor(canMerge ? .white : .secondary)
              .frame(maxWidth: .infinity).padding(.vertical, 12)
              .background(canMerge ? Color.dmBlue : Color.dmGrayBtn).cornerRadius(10)
          }
          .buttonStyle(.plain)
          .disabled(!canMerge)
          .listRowInsets(EdgeInsets())
          if !canMerge {
            Text(source == nil || target == nil
                 ? "先分别选好源档案和目标档案，按钮才会启用。"
                 : "源档案和目标档案不能是同一条。")
              .font(.caption).foregroundColor(.secondary)
          }
        }
      }
      if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(Color.dmBlue) }
    }.navigationTitle(auto ? "重复档案归并" : "手动档案合并")
    .confirmationDialog("把「\(source?["name"]?.s ?? "")」合并进「\(target?["name"]?.s ?? "")」？源档案将删除，台账与规格转移到目标档案，不可撤销。",
                        isPresented: $confirmMerge, titleVisibility: .visible) {
      Button("确认合并", role: .destructive) {
        guard let a = source, let b = target else { return }
        s.mergeMaterial(from: a, into: b)
        msg = "已合并（合并前已存本地快照），正在同步…"; source = nil
      }
      Button("取消", role: .cancel) {}
    }
  }
  func dupGroups() -> [(String, [ZCRow])] {
    var map: [String:[ZCRow]] = [:]
    for m in s.materials { map[(m["name"]?.s ?? "").trimmingCharacters(in: .whitespaces), default: []].append(m) }
    return map.filter { $0.value.count > 1 }.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
  }
  func picker(q: Binding<String>, sel: Binding<ZCRow?>) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      TextField("搜索名称/规格/编码（支持拼音）", text: q)
        .autocapitalization(.none).disableAutocorrection(true)
      if let m = sel.wrappedValue {
        HStack {
          Text("已选：\(m["name"]?.s ?? "")（\(m["spec"]?.s ?? "")）").bold()
          Spacer(); Button("重选") { sel.wrappedValue = nil }
        }
      } else if !q.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty {
        ForEach(Array(s.materialsByName.filter { s.materialMatches($0, query: q.wrappedValue) }
          .prefix(15).enumerated()), id: \.offset) { _, m in
          Button("\(m["name"]?.s ?? "")（\(m["spec"]?.s ?? "")）") { sel.wrappedValue = m }
        }
      }
    }
  }
}

// ---------- 编辑物资（多规格行，照安卓弹窗） ----------
struct ZCSpecRow: Identifiable {
  var id = UUID()
  var uuid = ""
  var spec = ""
  var unit = ""
  var code = ""
  var price = ""
  var location = ""
  var isDefault = false
  var warn = ""
  var wh = ""
}
struct ZCMaterialEditView: View {
  @EnvironmentObject var s: ZCStore
  var mat: ZCRow?
  @Environment(\.dismiss) var dismiss
  @State var name = ""
  @State var category = ""
  @State var nameEn = ""
  @State var defaultWh = ""
  @State var photo = ""
  @State var photoChanged = false
  @State var photoSheet: ZCPhotoSheet? = nil
  @State var rows: [ZCSpecRow] = []
  @State var msg = ""
  @State var loaded = false
  @MainActor func sameNameLine(_ m: ZCRow) -> String {
    let spec = m["spec"]?.s ?? ""
    let wh = s.whName(m["defaultWarehouseUuid"]?.s ?? "")
    let loc = m["location"]?.s ?? ""
    var line = "· 规格 " + (spec.isEmpty ? "未填" : spec)
    line += " · 默认仓 " + (wh.isEmpty ? "未设置" : wh)
    if !loc.isEmpty { line += " · 📍" + loc }
    return line
  }
  var sameName: [ZCRow] {
    let n = name.trimmingCharacters(in: .whitespaces)
    guard !n.isEmpty else { return [] }
    return s.materials.filter {
      ($0["uuid"]?.s ?? "") != (mat?["uuid"]?.s ?? "")
        && ($0["name"]?.s ?? "").trimmingCharacters(in: .whitespaces) == n
    }
  }
  var body: some View {
    let sc = s.specCells()
    Form {
      Section("物资档案") {
        TextField("名称（必填）", text: $name)
        if !sameName.isEmpty {
          VStack(alignment: .leading, spacing: 3) {
            Text("⚠ 已有同名物资 \(sameName.count) 条，确认不是重复建档（同名同规格会被拦截）：")
              .font(.caption).foregroundColor(Color.dmOrange)
            ForEach(Array(sameName.prefix(5).enumerated()), id: \.offset) { _, m in
              Text(sameNameLine(m))
                .font(.caption).foregroundColor(.secondary)
            }
          }
        }
        TextField("英文名", text: $nameEn).autocapitalization(.none)
        TextField("类别", text: $category)
      }
      ForEach($rows) { $row in
        Section {
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text("规格").font(.caption).foregroundColor(.secondary)
              TextField("规格", text: $row.spec)
            }
            VStack(alignment: .leading, spacing: 2) {
              Text("单位").font(.caption).foregroundColor(.secondary)
              TextField("单位", text: $row.unit)
            }.frame(width: 90)
            Button { if rows.count > 1 { rows.removeAll { $0.id == row.id } } } label: {
              Text("✕").font(.title3).foregroundColor(Color.dmRed)
            }.buttonStyle(.plain)
          }
          HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
              Text("编码").font(.caption).foregroundColor(.secondary)
              TextField("可空", text: $row.code).autocapitalization(.none)
            }
            VStack(alignment: .leading, spacing: 2) {
              Text("单价").font(.caption).foregroundColor(.secondary)
              TextField("0.0", text: $row.price).keyboardType(.decimalPad)
            }
            VStack(alignment: .leading, spacing: 2) {
              Text("位置").font(.caption).foregroundColor(.secondary)
              TextField("位置", text: $row.location)
            }
          }
          HStack(spacing: 10) {
            Button {
              for i in rows.indices { rows[i].isDefault = (rows[i].id == row.id) }
            } label: {
              HStack(spacing: 4) {
                Text(row.isDefault ? "◉" : "○").foregroundColor(row.isDefault ? Color.dmBlue : .secondary)
                Text("★默认").foregroundColor(Color.dmText)
              }
            }.buttonStyle(.plain)
            Text("规格库存 \(ZCfmtQ(mat.map { s.specTotal($0["uuid"]?.s ?? "", row.uuid, sc) } ?? 0)) \(row.unit)")
              .font(.caption).foregroundColor(.secondary)
            Text("预警值").font(.caption).foregroundColor(.secondary)
            TextField("0=不预警", text: $row.warn).keyboardType(.decimalPad).frame(width: 90)
          }
          Picker("规格仓", selection: $row.wh) {
            Text("未设置（随档案默认仓）").tag("")
            ForEach(Array(s.warehousesByName.enumerated()), id: \.offset) { _, w in
              Text(w["name"]?.s ?? "").tag(w["uuid"]?.s ?? "")
            }
          }
        }
      }
      Button("+ 添加规格") {
        rows.append(ZCSpecRow(unit: rows.first?.unit ?? "", wh: rows.first?.wh ?? ""))
      }.foregroundColor(Color.dmBlue)
      Section("默认仓库与照片") {
        Picker("默认仓库", selection: $defaultWh) {
          Text("未设置").tag("")
          ForEach(Array(s.warehousesByName.enumerated()), id: \.offset) { _, w in
            Text(w["name"]?.s ?? "").tag(w["uuid"]?.s ?? "")
          }
        }
        HStack(spacing: 12) {
          ZCPhotoThumb(photo: photo, size: 64)
          VStack(alignment: .leading, spacing: 6) {
            Text(photo.isEmpty ? "物资照片：未设置" : "物资照片：已设置")
              .font(.system(size: 14)).foregroundColor(.secondary)
            HStack(spacing: 14) {
              Button("📷 拍照") { photoSheet = .camera }
              Button("🖼 选图") { photoSheet = .library }
              if !photo.isEmpty {
                Button("清除") { photo = ""; photoChanged = true }
                  .foregroundColor(Color.dmRed)
              }
            }.font(.system(size: 15))
          }
        }
        Text("照片压缩后存入档案并随云同步，以图搜物资靠它比对。")
          .font(.caption).foregroundColor(.secondary)
      }
      if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(Color.dmRed) }
    }
    .navigationTitle(mat == nil ? "新增物资" : "编辑物资")
    .toolbar {
      ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
      ToolbarItem(placement: .confirmationAction) { Button("保存") { save() } }
    }
    .sheet(item: $photoSheet) { sh in
      ZCImagePicker(source: sh == .camera ? .camera : .photoLibrary) { img in
        photo = ZCcompressPhoto(img); photoChanged = true
      }
    }
    .onAppear { load() }
  }
  func load() {
    guard !loaded else { return }
    loaded = true
    guard let m = mat else {
      rows = [ZCSpecRow(isDefault: true)]
      defaultWh = s.warehousesByName.first?["uuid"]?.s ?? ""
      return
    }
    name = m["name"]?.s ?? ""; category = m["category"]?.s ?? ""; nameEn = m["nameEn"]?.s ?? ""
    defaultWh = m["defaultWarehouseUuid"]?.s ?? ""
    photo = s.materialPhoto(m)
    let specs = s.specRows(m["uuid"]?.s ?? "")
    if specs.isEmpty {
      rows = [ZCSpecRow(spec: m["spec"]?.s ?? "", unit: m["unit"]?.s ?? "", code: m["code"]?.s ?? "",
                      price: ZCfmtQ(m["price"]?.n ?? m["unitPrice"]?.n ?? 0),
                      location: m["location"]?.s ?? "", isDefault: true,
                      warn: ZCfmtQ(m["warnQty"]?.n ?? 0), wh: "")]
    } else {
      rows = specs.map { sp in
        ZCSpecRow(uuid: sp["uuid"]?.s ?? "", spec: sp["spec"]?.s ?? sp["name"]?.s ?? "",
                unit: sp["unit"]?.s ?? m["unit"]?.s ?? "", code: sp["code"]?.s ?? "",
                price: ZCfmtQ(sp["price"]?.n ?? sp["unitPrice"]?.n ?? 0),
                location: sp["location"]?.s ?? "",
                isDefault: sp["isDefault"] == .bool(true) || sp["default"] == .bool(true),
                warn: ZCfmtQ(sp["warnQty"]?.n ?? sp["warn"]?.n ?? 0),
                wh: sp["warehouseUuid"]?.s ?? sp["defaultWarehouseUuid"]?.s ?? "")
      }
      if !rows.contains(where: { $0.isDefault }) { rows[0].isDefault = true }
    }
  }
  func save() {
    if let e = s.saveMaterialFull(uuid: mat?["uuid"]?.s, name: name, category: category,
                                  nameEn: nameEn, rows: rows, defaultWh: defaultWh,
                                  photo: photoChanged ? photo : nil) {
      msg = e
    } else { dismiss() }
  }
}

// ---------- 设置（照安卓截图顺序文案） ----------
struct ZCSettingsView: View {
  @EnvironmentObject var s: ZCStore
  @AppStorage("dmProject") var project = "Wwk Boram Airport"
  @AppStorage("dmPerson") var person = "徐维明"
  @AppStorage("dmShowSearch") var showSearch = true
  @AppStorage("dmTheme") var theme = "现版蓝"
  @AppStorage("dmPushApp") var pushApp = true
  @AppStorage("dmPushMail") var pushMail = true
  @State var note = ""
  @State var saved = ""
  let langs = ["繁體中文", "English", "日本語", "한국어", "Tiếng Việt", "ไทย", "Français", "Deutsch", "Русский"]
  var body: some View {
    VStack(spacing: 0) {
      ZCSubBar(title: "设置")
      ScrollView {
        VStack(spacing: 12) {
          VStack(alignment: .leading, spacing: 10) {
            Text("🌐 语言 / Language").font(.headline).foregroundColor(Color.dmText)
            Text("切换语言后即时生效；非内置语言包将从服务器在线下载并缓存到本机。")
              .font(.system(size: 13)).foregroundColor(.secondary)
            Text("简体中文（内置）").foregroundColor(.white)
              .frame(maxWidth: .infinity).padding(.vertical, 12)
              .background(Color.dmBlue).cornerRadius(10)
            ForEach(langs, id: \.self) { l in
              Button { note = "「\(l)」语言包 iOS 版暂未接入，当前为简体中文（内置）" } label: {
                ZCoutlineBtn("\(l)（在线下载）")
              }
            }
          }.dmCard()
          VStack(alignment: .leading, spacing: 10) {
            Text("🎨 外观").font(.headline).foregroundColor(Color.dmText)
            NavigationLink(destination: ZCThemeView(theme: $theme)) {
              ZCoutlineBtn("🎨 界面主题（当前：\(theme)）›")
            }
            Text("四套内置主题（现版蓝 / 工地橙 / 深海军 / 阳光大字）随时切换；还可下载更多主题包（樱花粉 / 森林绿 / 夜班深色 / 卡其沙漠），只存本机。")
              .font(.system(size: 13)).foregroundColor(.secondary)
          }.dmCard()
          VStack(alignment: .leading, spacing: 10) {
            Text("🔒 隐私与安全").font(.headline).foregroundColor(Color.dmText)
            NavigationLink(destination: ZCPrivacyLockView()) {
              ZCoutlineBtn("🔒 隐私锁（数字密码 / 手势 / 人脸）›")
            }
            NavigationLink(destination: ZCOpPasswordView()) {
              ZCoutlineBtn(ZCOpPassword.hasOpPassword
                ? "🔑 修改操作密码（导出/清理/删除验证）›"
                : "🔑 设置操作密码（首次使用请先设置）›")
            }
            Text("登录令牌：\(s.tokenStatusText)")
              .font(.system(size: 14))
              .foregroundColor(s.tokenExpiryNotice != nil ? Color.dmOrange : .secondary)
          }.dmCard()
          VStack(alignment: .leading, spacing: 10) {
            Text("☁️ 数据安全").font(.headline).foregroundColor(Color.dmText)
            NavigationLink(destination: ZCDataMgmtView()) {
              ZCoutlineBtn("🗂️ 数据管理（导出 / 导入 / 备份还原）›")
            }
            Button { note = "在线更新检查暂未接入：当前版本 11.97（库存总量与安卓对齐）；iOS 新包由管理员发布后安装" } label: {
              ZCoutlineBtn("🔄 检查新版本（暂未接入）")
            }
            NavigationLink(destination: ZCDevicesView()) { ZCoutlineBtn("📱 登录设备（多设备同时在线）›") }
            NavigationLink(destination: ZCMailBackupView()) { ZCoutlineBtn("✉️ 邮件备份设置（发信暂未接入）") }
            NavigationLink(destination: ZCRecipientUnitView()) { ZCoutlineBtn("👤 领用人单位对照") }
          }.dmCard()
          VStack(alignment: .leading, spacing: 10) {
            Text("☁️ 云端任务密钥（API Key）").font(.headline).foregroundColor(Color.dmText)
            Text("给云端任务发一把独立密钥：它把送货单识别好后投递到云端，你在「入库 → 云端待入库」里过一眼确认再入库。密钥与登录状态互不干扰，可随时停用；明文只在生成时显示一次。")
              .font(.system(size: 13)).foregroundColor(.secondary)
            NavigationLink(destination: ZCIntakeKeyView()) {
              ZCoutlineBtn("🔑 管理密钥（给送货单自动入库用）›")
            }
            NavigationLink(destination: ZCIntakeGuideView()) {
              ZCoutlineBtn("📖 第三方接入教程（可复制发给对方）›")
            }
            NavigationLink(destination: ZCIntakeView()) {
              ZCoutlineBtn("☁️ 云端待入库")
            }
          }.dmCard()
          VStack(alignment: .leading, spacing: 10) {
            Text("🔔 库存预警推送（暂未接入）").font(.headline).foregroundColor(Color.dmText)
            Text("每日体检重扫发现低库存/缺货时推送（不再经助手对话提醒）。两通道各自按天去重，无预警不推；开关只存本机。")
              .font(.system(size: 13)).foregroundColor(.secondary)
            Toggle("App 通知推送", isOn: $pushApp)
            Toggle("邮件推送（发到邮件备份的收件邮箱，默认 x@vi.gs）", isOn: $pushMail)
            Text("iOS 版推送通道暂未接入，开关只存本机；低库存可在仪表盘/库存预警物资查询中查看。")
              .font(.system(size: 12)).foregroundColor(.secondary)
          }.dmCard()
          VStack(alignment: .leading, spacing: 10) {
            Text("ℹ️ 关于我们").font(.headline).foregroundColor(Color.dmText)
            NavigationLink(destination: ZCAboutView()) {
              ZCoutlineBtn("产品介绍 / 大明产品 / 微信 ›")
            }
          }.dmCard()
          VStack(alignment: .leading, spacing: 12) {
            Text("⚙️ 基础设置").font(.headline).foregroundColor(Color.dmText)
            TextField("项目", text: $project).textFieldStyle(.roundedBorder)
            TextField("姓名", text: $person).textFieldStyle(.roundedBorder)
            Toggle("物资档案显示搜索/扫码框", isOn: $showSearch)
            HStack {
              Button("保存") { saved = "已保存（只存本机）" }
                .foregroundColor(.white).padding(.horizontal, 26).padding(.vertical, 10)
                .background(Color.dmBlue).cornerRadius(8)
              if !saved.isEmpty { Text(saved).font(.footnote).foregroundColor(Color.dmGreen) }
            }
          }.dmCard()
          if !note.isEmpty {
            Text(note).font(.footnote).foregroundColor(Color.dmBlue).dmCard()
          }
        }.padding(12)
      }.background(Color.dmBg)
    }.navigationBarHidden(true)
  }
}
struct ZCThemeView: View {
  @Binding var theme: String
  var body: some View {
    List {
      ForEach(["现版蓝", "工地橙", "深海军", "阳光大字"], id: \.self) { t in
        Button { theme = t } label: {
          HStack {
            Text(t).foregroundColor(Color.dmText)
            Spacer()
            if theme == t { Text("✓ 当前").foregroundColor(Color.dmBlue) }
          }
        }
      }
      Section {
        Text("更多主题包（樱花粉 / 森林绿 / 夜班深色 / 卡其沙漠）iOS 版暂未接入下载；已选主题只存本机，顶栏配色即时生效。")
          .font(.footnote).foregroundColor(.secondary)
      }
    }.navigationTitle("界面主题")
  }
}
struct ZCPrivacyLockView: View {
  @AppStorage("dmPrivacyLock") var enabled = false
  @State var pin = ""
  @State var currentPin = ""
  @State var msg = ""
  var body: some View {
    Form {
      Toggle("启用隐私锁（数字密码）", isOn: $enabled)
        .onChange(of: enabled) { on in
          guard on else { return }
          // 未设 PIN 禁启用（防空 PIN 绕过/锁死）：已填合格新 PIN 则先保存再启用。
          if !ZCPrivacyPin.hasPin {
            if ZCPrivacyPin.setPin(pin) {
              pin = ""; msg = "密码已保存并启用隐私锁，下次打开智仓需输入密码解锁"
            } else {
              enabled = false
              msg = "请先设置 4–12 位数字密码并保存，再启用隐私锁"
            }
          }
        }
      if ZCPrivacyPin.hasPin {
        SecureField("当前密码（改/清密码须先验证）", text: $currentPin).keyboardType(.numberPad)
      }
      SecureField("设置数字密码（4–12 位）", text: $pin).keyboardType(.numberPad)
      Button("保存密码") {
        if ZCPrivacyPin.hasPin && !ZCPrivacyPin.verify(currentPin) {
          msg = "当前密码不对，未保存"; return
        }
        guard ZCPrivacyPin.isValidPin(pin) else { msg = "密码须为 4–12 位数字"; return }
        if ZCPrivacyPin.setPin(pin) {
          pin = ""; currentPin = ""
          msg = enabled ? "已保存，下次打开智仓需输入密码解锁"
            : "已保存，打开上方开关启用隐私锁"
        } else { msg = "保存失败，请重试" }
      }
      if ZCPrivacyPin.hasPin {
        Button("关闭隐私锁并清除密码", role: .destructive) {
          guard ZCPrivacyPin.verify(currentPin) else { msg = "当前密码不对，未清除"; return }
          DMExport.confirm(title: "关闭隐私锁？",
            message: "将清除本机保存的数字密码并关闭隐私锁。确定？",
            onYes: { ZCPrivacyPin.clearPin(); enabled = false; msg = "隐私锁已关闭，密码已清除" }) { msg = $0 }
        }
      }
      Text("手势 / 人脸 iOS 版暂未接入；数字密码加盐哈希存本机钥匙串，不存明文。连续输错 5 次锁定，忘记密码需联系管理员处理。")
        .font(.footnote).foregroundColor(.secondary)
      if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(Color.dmBlue) }
    }.navigationTitle("隐私锁")
    .onAppear {
      if ZCPrivacyPin.migrateLegacyIfNeeded() {
        msg = "旧密码已迁移为钥匙串加密保存（明文已删除）"
      }
      if enabled && !ZCPrivacyPin.hasPin { enabled = false }
    }
  }
}
struct ZCMailBackupView: View {
  @AppStorage("dmMailBackup") var mail = "x@vi.gs"
  @State var saved = ""
  var body: some View {
    Form {
      TextField("收件邮箱", text: $mail).autocapitalization(.none).keyboardType(.emailAddress)
      Button("保存") { saved = "已保存（只存本机）" }
      Text("iOS 版邮件发信通道暂未接入；备份文件请在数据管理中导出后用系统分享发送。")
        .font(.footnote).foregroundColor(.secondary)
      if !saved.isEmpty { Text(saved).font(.footnote).foregroundColor(Color.dmGreen) }
    }.navigationTitle("邮件备份设置")
  }
}
struct ZCDevicesView: View {
  @EnvironmentObject var s: ZCStore
  @State var devices: [ZCRow] = []
  @State var msg = "正在读取登录设备…"
  @State var pairCode = ""
  var body: some View {
    List {
      Section("登录设备 · 多设备同时在线") {
        ForEach(Array(devices.enumerated()), id: \.offset) { _, d in
          VStack(alignment: .leading, spacing: 3) {
            Text(deviceTitle(d)).font(.headline)
            Text("最近活跃：" + ((d["last"]?.n ?? 0) > 0 ? ZCfmtDate(d["last"]?.n ?? 0) : "未知"))
              .font(.caption).foregroundColor(.secondary)
            if d["current"] != .bool(true) {
              Button("下线这台") {
                DMExport.confirm(title: "下线这台设备？",
                  message: "「\(deviceTitle(d))」将退出登录，须重新登录/配对。确定？",
                  onYes: { Task { await revoke(dev: d["dev"]?.s ?? "") } }) { msg = $0 }
              }
                .font(.footnote).foregroundColor(Color.dmRed)
            }
          }
        }
        if devices.isEmpty { Text(msg).font(.footnote).foregroundColor(.secondary) }
        Text("同一账号可在多台设备同时登录，互不踢下线。最多 10 台，超限自动下线最久未活跃的。")
          .font(.footnote).foregroundColor(.secondary)
        Button("刷新") { Task { await load() } }
        Button("下线其他所有设备", role: .destructive) {
          DMExport.confirm(title: "下线其他所有设备？",
            message: "除本机外所有已登录设备将退出登录，须重新登录/配对。确定？",
            onYes: { Task { await revokeOthers() } }) { msg = $0 }
        }
      }
      Section("批准新设备配对") {
        TextField("新设备上的 6 位配对码", text: $pairCode).keyboardType(.numberPad)
        Button("批准配对") { Task { await approve() } }
      }
      if !msg.isEmpty && !devices.isEmpty {
        Text(msg).font(.footnote).foregroundColor(Color.dmBlue)
      }
    }.navigationTitle("登录设备")
    .task { await load() }
  }
  func deviceTitle(_ d: ZCRow) -> String {
    var t: String = d["name"]?.s ?? ""
    if t.isEmpty { t = d["dev"]?.s ?? "未知设备" }
    let plat: String = d["plat"]?.s ?? ""
    if !plat.isEmpty { t += " · " + plat }
    if d["current"] == .bool(true) { t += "（本机）" }
    return t
  }
  func load() async {
    if let j = await s.cloudGet("/api/devices") {
      devices = (j.o["data"]?.o["devices"]?.a ?? []).map { $0.o }
      msg = devices.isEmpty ? "暂无设备记录" : ""
    } else { msg = "读取失败，请检查登录/网络" }
  }
  func revoke(dev: String) async {
    guard !dev.isEmpty else { return }
    if let j = await s.cloudPostJSON("/api/devices/revoke", .obj(["dev": .str(dev)])),
       j.o["ok"] == .bool(true) {
      msg = "已下线 \(Int(j.o["data"]?.o["removed"]?.n ?? 0)) 台设备"
      await load()
    } else { msg = "下线失败" }
  }
  func revokeOthers() async {
    if let j = await s.cloudPostJSON("/api/devices/revoke", .obj(["others": .bool(true)])),
       j.o["ok"] == .bool(true) {
      msg = "已下线 \(Int(j.o["data"]?.o["removed"]?.n ?? 0)) 台设备"
      await load()
    } else { msg = "下线失败" }
  }
  func approve() async {
    let code = pairCode.trimmingCharacters(in: .whitespaces)
    guard !code.isEmpty else { msg = "请输入配对码"; return }
    if let j = await s.cloudPostJSON("/api/device-pair/approve", .obj(["code": .str(code)])),
       j.o["ok"] == .bool(true) {
      msg = "已批准，新设备将自动登录"
      pairCode = ""
    } else { msg = "批准失败：配对码不对或已过期" }
  }
}
struct ZCRecipientUnitView: View {
  @EnvironmentObject var s: ZCStore
  @State var saved: [String:String] =
    (UserDefaults.standard.dictionary(forKey: "dmRecipientUnits") as? [String:String]) ?? [:]
  @State var newName = ""
  @State var newUnit = ""
  @State var msg = ""
  var history: [(key: String, value: Set<String>)] {
    var map: [String:Set<String>] = [:]
    for r in s.records {
      let who = (r["recipient"]?.s ?? "").trimmingCharacters(in: .whitespaces)
      let unit = (r["recipientUnit"]?.s ?? "").trimmingCharacters(in: .whitespaces)
      if !who.isEmpty && !unit.isEmpty { map[who, default: []].insert(unit) }
    }
    return map.sorted { $0.key < $1.key }
  }
  var body: some View {
    List {
      Section("新增 / 修改对照") {
        Text("录入「姓名 → 单位」后，出库/借出输入该姓名会自动带出单位（只存本机）。")
          .font(.footnote).foregroundColor(.secondary)
        TextField("领用人姓名（如：陈龙）", text: $newName)
        TextField("对应单位（如：木工）", text: $newUnit)
        Button("保存（同姓名则覆盖）") {
          let n = newName.trimmingCharacters(in: .whitespaces)
          let u = newUnit.trimmingCharacters(in: .whitespaces)
          guard !n.isEmpty, !u.isEmpty else { msg = "请填写姓名和单位"; return }
          saved[n] = u
          UserDefaults.standard.set(saved, forKey: "dmRecipientUnits")
          newName = ""; newUnit = ""; msg = "已保存"
        }
        if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(Color.dmBlue) }
      }
      Section("已录入对照 (\(saved.count))") {
        ForEach(saved.sorted { $0.key < $1.key }, id: \.key) { name, unit in
          HStack {
            Text(name).font(.headline)
            Spacer()
            Text(unit).foregroundColor(.secondary)
            Button("删除") {
              saved.removeValue(forKey: name)
              UserDefaults.standard.set(saved, forKey: "dmRecipientUnits")
            }.font(.footnote).foregroundColor(Color.dmRed)
          }
        }
        if saved.isEmpty { Text("还没有录入对照").foregroundColor(.secondary) }
      }
      Section("台账历史（自动汇总）") {
        ForEach(Array(history.enumerated()), id: \.offset) { _, pair in
          HStack {
            Text(pair.key).font(.headline)
            Spacer()
            Text(pair.value.sorted().joined(separator: "、")).foregroundColor(.secondary)
          }
        }
        if history.isEmpty { Text("暂无领用人记录").foregroundColor(.secondary) }
      }
    }.navigationTitle("领用人单位对照")
  }
}
struct ZCIntakeKeyView: View {
  @EnvironmentObject var s: ZCStore
  @State var keys: [ZCRow] = []
  @State var msg = "正在从云端读取密钥…"
  @State var newKey = ""
  @State var busy = false
  var body: some View {
    List {
      Section {
        Text("给云端任务发一把独立密钥：它把送货单识别好后投递到云端，你在「入库 → 云端待入库」里过一眼确认再入库。密钥与登录状态互不干扰，可随时停用；明文只在生成时显示一次。")
          .font(.footnote).foregroundColor(.secondary)
        Button(busy ? "生成中…" : "＋ 生成新密钥") { Task { await generate() } }.disabled(busy)
        if !newKey.isEmpty {
          Text("⚠️ 密钥明文只显示这一次，请立即复制保存。库里只存哈希，丢失只能重新生成。")
            .font(.footnote).foregroundColor(Color.dmOrange)
          Text(newKey).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
          Button("复制密钥") { UIPasteboard.general.string = newKey; msg = "已复制" }
        }
      }
      Section("现有密钥（停用后即时失效）") {
        ForEach(Array(keys.enumerated()), id: \.offset) { _, k in
          VStack(alignment: .leading, spacing: 3) {
            Text("\(k["name"]?.s ?? "")（\(k["kid"]?.s ?? "")）").font(.headline)
            Text(((k["active"]?.n ?? 1) == 1 ? "启用中" : "已停用")
                 + ((k["lastUsed"]?.n ?? 0) > 0 ? " · 最近使用 " + ZCfmtDate(k["lastUsed"]?.n ?? 0) : ""))
              .font(.caption).foregroundColor(.secondary)
            if (k["active"]?.n ?? 1) == 1 {
              Button("停用") {
                DMExport.confirm(title: "停用这把密钥？",
                  message: "停用后即时失效，正在用它的云端任务将无法投递。确定？",
                  onYes: { Task { await revoke(kid: k["kid"]?.s ?? "") } }) { msg = $0 }
              }
                .font(.footnote).foregroundColor(Color.dmRed)
            }
          }
        }
        if keys.isEmpty { Text(msg).font(.footnote).foregroundColor(.secondary) }
      }
      Section {
        NavigationLink("☁️ 云端待入库") { ZCIntakeView() }
        if !msg.isEmpty && !keys.isEmpty {
          Text(msg).font(.footnote).foregroundColor(Color.dmBlue)
        }
      }
    }.navigationTitle("管理密钥")
    .task { await load() }
  }
  func load() async {
    if let j = await s.cloudGet("/api/apikey") {
      keys = (j.o["data"]?.o["keys"]?.a ?? []).map { $0.o }
        .filter { ($0["active"]?.n ?? 1) == 1 }
      msg = keys.isEmpty ? "当前没有启用中的密钥。" : ""
    } else { msg = "云端密钥读取失败（接口未开放或网络异常）" }
  }
  func generate() async {
    busy = true; defer { busy = false }
    if let j = await s.cloudPostJSON("/api/apikey", .obj(["name": .str("WorkBuddy 云端任务")])),
       j.o["ok"] == .bool(true) {
      newKey = j.o["data"]?.o["key"]?.s ?? ""
      msg = newKey.isEmpty ? "生成失败" : "已生成，请立即复制保存"
      await load()
    } else { msg = "生成失败，请检查登录/网络" }
  }
  func revoke(kid: String) async {
    guard !kid.isEmpty else { return }
    if let j = await s.cloudPostJSON("/api/apikey/revoke", .obj(["kid": .str(kid)])),
       j.o["ok"] == .bool(true) {
      msg = "已停用"
      await load()
    } else { msg = "停用失败" }
  }
}
struct ZCIntakeGuideView: View {
  @State var copied = false
  let text = """
  大明智仓管家 · 第三方接入教程
  1. 管理员在「设置 → 云端任务密钥」生成一把密钥（明文只显示一次）。
  2. 第三方把送货单识别结果按约定格式投递到云端待入库接口，并带上该密钥。
  3. 管理员在 App「入库 → 云端待入库」核对单据，确认后再入库。
  密钥与登录状态互不干扰，可随时停用；请勿把密钥发到公开渠道。
  """
  var body: some View {
    Form {
      Text(text).font(.system(size: 14))
      Button(copied ? "已复制" : "复制教程（发给对方）") {
        UIPasteboard.general.string = text
        copied = true
      }
    }.navigationTitle("第三方接入教程")
  }
}
struct ZCAboutView: View {
  var body: some View {
    List {
      Section("大明智仓管家 v11.97") {
        Text("物资档案、仓库档案、出入库点验、调拨、废旧处理、工具借还、药品领用、库存盘点、台账查询与多端云同步，与安卓版同一云端数据。")
          .font(.system(size: 14))
      }
      Section("更新日志") {
        Text("v11.97：库存总量与安卓对齐（重演去钳位、出库按可用量扣、已删仓守卫、盘点/调拨/清除逐行等价）。v11.96：规格库存对齐安卓（台账剩余/规格库存/剩余可借按本行规格、货位显示、启动自动同步、业务选规格、低库存分规格预警、登录设备与配对批准、云端任务密钥管理）。")
          .font(.system(size: 14))
        Text("v11.94：AI 库存预测。v11.93：与安卓同云端数据、用户管理与备忘录。")
          .font(.system(size: 14)).foregroundColor(.secondary)
      }
      Section("联系我们") {
        Text("📞 18571090000")
        Text("微信：nftscj")
      }
    }.navigationTitle("关于我们")
  }
}

// ---------- 数据同步（多端）页：照安卓同步页，点击进页、进度与结果明示 ----------
struct ZCSyncView: View {
  @EnvironmentObject var s: ZCStore
  @State var cloud = "正在读取云端状态…"
  @State var result = ""
  var body: some View {
    VStack(spacing: 0) {
      ZCSubBar(title: "数据同步（多端）")
      ScrollView {
        VStack(spacing: 12) {
          VStack(alignment: .leading, spacing: 6) {
            Text("账号：" + (s.user.isEmpty ? "未登录" : s.user))
            Text("上次同步：" + (s.lastSync > 0 ? ZCfmtDate(s.lastSync) : "从未"))
            Text("本地：" + s.localCounts())
            Text("云端：" + cloud)
          }.font(.system(size: 15)).frame(maxWidth: .infinity, alignment: .leading)
          if s.busy {
            HStack(spacing: 10) { ProgressView(); Text("同步中，请稍候…") }
              .frame(maxWidth: .infinity).padding(.vertical, 14)
              .background(Color.dmLight).cornerRadius(10)
          }
          if !result.isEmpty {
            Text(result).font(.system(size: 15, weight: .semibold))
              .foregroundColor(result.hasPrefix("同步完成") || result.hasPrefix("已用") ? Color.green : Color.red)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(12).background(Color.dmLight).cornerRadius(10)
          }
          Button { run { await s.syncMerge() } } label: { ZCgrayBtn("立即同步（双向合并）") }
            .disabled(s.busy)
          Button {
            DMExport.confirm(title: "本地覆盖云端？",
              message: "云端数据将被本地整批替换（服务端先留快照）。确定？",
              onYes: { run { await s.pushOverwrite() } }) { result = $0 }
          } label: { ZCgrayBtn("本地覆盖云端") }
            .disabled(s.busy)
          Button {
            DMExport.confirm(title: "云端覆盖本地？",
              message: "本地数据将被云端整批替换（替换前自动存本地快照）。确定？",
              onYes: { run { await s.pullDown() } }) { result = $0 }
          } label: { ZCgrayBtn("云端覆盖本地") }
            .disabled(s.busy)
          Text("平时用「立即同步（双向合并）」，两边数据并集合并、不丢数据。覆盖会整批替换另一边，只在确认另一边数据不要时才用，覆盖前服务端会留快照。")
            .font(.system(size: 13)).foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }.padding(12)
      }.background(Color.dmBg)
    }.navigationBarHidden(true)
    .task { cloud = await s.cloudStatus() }
  }
  func run(_ op: @escaping () async -> Void) {
    result = ""
    Task {
      await op()
      result = s.msg.isEmpty ? "同步完成" : s.msg
      cloud = await s.cloudStatus()
    }
  }
}

// ---------- 数据管理（照安卓截图按钮清单） ----------
struct ZCDataMgmtView: View {
  @EnvironmentObject var s: ZCStore
  @State var shareURL: URL? = nil
  @State var msg = ""
  @State var gateTitle = ""
  @State var gateAction: (() -> Void)? = nil
  func gated(_ title: String, _ act: @escaping () -> Void) {
    msg = "已点\(title)，请输操作密码"
    DMExport.gate(title: title, onPass: act) { msg = $0 }
  }
  var body: some View {
    VStack(spacing: 0) {
      ZCSubBar(title: "数据管理")
      ScrollView {
        VStack(spacing: 10) {
          Text("数据 · 导出导入 / 备份还原").foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
          btn("导出数据（JSON，可导入IOS）") { gated("导出数据") { DMExport.deliver(s.writeTemp("zhicang-data.json", s.exportJSON())) { msg = $0 } } }
          btn("导出表格（TSV表格 · 含库存预警）") { gated("导出表格") { DMExport.deliver(stockFile()) { msg = $0 } } }
          navBtn("🔄 数据同步（多端）", ZCSyncView())
          btn("导出全部数据（TSV表格 · 6 表）") { gated("导出全部数据") { DMExport.deliver(allTablesFile()) { msg = $0 } } }
          Text("账号：\(s.user.isEmpty ? "未登录" : s.user) · 本地：仓库 \(s.warehouses.count) · 物资 \(s.materials.count) · 台账 \(s.records.count)"
               + (s.lastSync > 0 ? " · 上次同步 \(ZCfmtDate(s.lastSync))" : " · 未同步"))
            .font(.footnote).foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
          btn("🔄 立即同步（双向合并）") {
            Task { await s.syncMerge(); msg = s.msg }
          }
          btn("☁️ 云端覆盖本地") { gated("云端覆盖本地") { DMExport.confirm(title: "云端覆盖本地？", message: "将以云端数据整体替换本机（替换前自动存本地快照，保留最近 3 份）。确定？", onYes: { Task { await s.pullDown(); msg = s.msg } }) { msg = $0 } } }
          btn("⬆️ 本地覆盖云端") { gated("本地覆盖云端") { DMExport.confirm(title: "本地覆盖云端？", message: "将以本机数据整体覆盖云端（覆盖前云端自动快照）。其他设备下次同步会收到新数据。确定？", onYes: { Task { await s.pushOverwrite(); msg = s.msg } }) { msg = $0 } } }
          btn("导入数据（JSON，覆盖）") { gated("导入数据") { DMExport.pickJSON({ url in s.importJSONFile(url) { msg = $0 } }) { msg = $0 } } }
          btn("备份数据（JSON，仅本机）") { gated("备份数据 JSON") { DMExport.deliver(s.writeTemp("zhicang-backup.json", s.exportJSON())) { msg = $0 } } }
          btn("还原备份（JSON）") { gated("还原备份 JSON") { DMExport.pickJSON({ url in s.importJSONFile(url) { msg = $0 } }) { msg = $0 } } }
          btn("生成日报（台账 TSV表格）") { gated("生成日报") { DMExport.deliver(reportFile(days: 1, name: "日报")) { msg = $0 } } }
          btn("生成周报（台账 TSV表格）") { gated("生成周报") { DMExport.deliver(reportFile(days: 7, name: "周报")) { msg = $0 } } }
          btn("生成月报（台账 TSV表格）") { gated("生成月报") { DMExport.deliver(reportFile(days: 30, name: "月报")) { msg = $0 } } }
          btn("导出报废数据（CSV）") { gated("导出报废数据") { DMExport.deliver(scrapFile()) { msg = $0 } } }
          btn("📄 导出盘点表（PDF · 可打印）") { gated("导出盘点表") { DMExport.deliver(stocktakePDF()) { msg = $0 } } }
          btn("导出可视化报表（HTML 图表）") { gated("导出可视化报表") { DMExport.deliver(htmlReport()) { msg = $0 } } }
          navBtn("回收站", ZCRecycleView())
          navBtn("操作日志", ZCOpLogView())
          navBtn("📊 库存分析（呆滞物资 / 报废率）", ZCStockAnalysisView())
          btn("🔧 按台账重建库存（校正错位）") {
            let cells = s.stockCells()
            let total = s.materials.reduce(0.0) { $0 + s.totalStock($1["uuid"]?.s ?? "", cells: cells) }
            msg = "已按台账重演库存：物资 \(s.materials.count) 种，库存总量 \(ZCfmtQ(total))（库存本就由台账实时推导）"
          }
          navBtn("🔍 库存对账（台账 ↔ 库存核验）", ZCStockCheckView())
          navBtn("🩺 数据体检（每日9点自动）", ZCDataHealthView())
          navBtn("👤 用户管理（新增 / 授权 / 封禁 / 权限）", ZCUserAdminView())
          btn("📤 同步物资档案到搜索站（SO.VI.GS）") {
            Task {
              let (ok, m) = await s.cloudPost2("/api/catalog/sync", .obj([:]))
              msg = ok ? "已同步到搜索站" : "同步失败：" + (m.isEmpty ? "接口未开放，请在安卓/网页版执行" : m)
            }
          }
          navBtn("🗝 修改我的密码（云端账号）", ZCResetPwView(name: s.user))
          btn("↩️ 退出登录（当前：\(s.user.uppercased())）") {
            DMExport.confirm(title: "退出登录？",
              message: "将清除本机登录令牌（智仓与油管家共用，两边都要重新登录）；本机数据保留。确定？",
              onYes: { s.logout(); msg = "已退出登录" }) { msg = $0 }
          }
          if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(Color.dmBlue) }
          Text("说明：iOS 版导出/备份文件通过系统分享保存到「文件」App 或发送给电脑/微信；导入请选择此前导出的 JSON/备份文件，导入会覆盖本机数据并同步到云端。")
            .font(.system(size: 13)).foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
        }.padding(12)
      }.background(Color.dmBg)
    }.navigationBarHidden(true)
  }
  func btn(_ t: String, _ act: @escaping () -> Void) -> some View {
    Button(action: act) { ZCgrayBtn(t) }
  }
  func navBtn<D: View>(_ t: String, _ dest: D) -> some View {
    NavigationLink(destination: dest) { ZCgrayBtn(t) }
  }
  func tsv(_ rows: [[String]]) -> String {
    rows.map { $0.map { ZCexportCell($0, sep: "\t") }.joined(separator: "\t") }
      .joined(separator: "\r\n")
  }
  func stockFile() -> URL {
    let sc = s.specCells()
    let cells = s.stockCells()
    var rows = [["物资", "规格", "单位", "编码", "分类", "默认仓", "位置", "实时库存", "预警值", "预警状态", "单价"]]
    for m in s.materials.sorted(by: { ($0["name"]?.s ?? "") < ($1["name"]?.s ?? "") }) {
      let uuid = m["uuid"]?.s ?? ""
      let specRows = s.specRows(uuid)
      if specRows.isEmpty {
        let stock = s.totalStock(uuid, cells: cells)
        let warn = m["warnQty"]?.n ?? 0
        rows.append([m["name"]?.s ?? "", m["spec"]?.s ?? "", m["unit"]?.s ?? "", m["code"]?.s ?? "",
                     m["category"]?.s ?? "", s.whName(m["defaultWarehouseUuid"]?.s ?? ""),
                     m["location"]?.s ?? "", ZCfmtQ(stock), ZCfmtQ(warn),
                     warn > 0 && stock <= warn ? "⚠ 库存预警" : "正常",
                     ZCfmtQ(m["price"]?.n ?? m["unitPrice"]?.n ?? 0)])
      } else {
        for sp in specRows {
          let stock = s.specTotal(uuid, sp["uuid"]?.s ?? "", sc)
          let warn = sp["warnQty"]?.n ?? sp["warn"]?.n ?? 0
          let whUuid = (sp["warehouseUuid"]?.s ?? "").isEmpty
            ? (m["defaultWarehouseUuid"]?.s ?? "") : (sp["warehouseUuid"]?.s ?? "")
          rows.append([m["name"]?.s ?? "", sp["spec"]?.s ?? sp["name"]?.s ?? "",
                       (sp["unit"]?.s ?? "").isEmpty ? (m["unit"]?.s ?? "") : (sp["unit"]?.s ?? ""),
                       sp["code"]?.s ?? "", m["category"]?.s ?? "", s.whName(whUuid),
                       sp["location"]?.s ?? "", ZCfmtQ(stock), ZCfmtQ(warn),
                       warn > 0 && stock <= warn ? "⚠ 库存预警" : "正常",
                       ZCfmtQ(sp["price"]?.n ?? sp["unitPrice"]?.n ?? 0)])
        }
      }
    }
    return s.writeTemp("库存表含预警TSV表格.tsv", tsv(rows))
  }
  func ledgerRows(since: Double) -> [[String]] {
    var rows = [["类型", "物资", "规格", "单位", "数量", "领用人", "领用单位", "经手人", "事由", "备注", "时间"]]
    for r in s.records.filter({ ($0["ts"]?.n ?? 0) >= since }).sorted(by: { ($0["ts"]?.n ?? 0) > ($1["ts"]?.n ?? 0) }) {
      rows.append([ZCtypeName(r["type"]?.s ?? ""), r["materialName"]?.s ?? "", r["materialSpec"]?.s ?? "",
                   r["materialUnit"]?.s ?? "", ZCfmtQ(r["qty"]?.n ?? 0), r["recipient"]?.s ?? "",
                   r["recipientUnit"]?.s ?? "", r["operator"]?.s ?? "", r["reason"]?.s ?? "",
                   r["note"]?.s ?? "", ZCfmtDate(r["ts"]?.n ?? 0)])
    }
    return rows
  }
  func reportFile(days: Double, name: String) -> URL {
    s.writeTemp("\(name)台账TSV表格.tsv", tsv(ledgerRows(since: Date().timeIntervalSince1970 * 1000 - days * 86400000)))
  }
  func scrapFile() -> URL {
    var rows = [["物资", "规格", "单位", "报废数量", "经手人", "事由", "时间"]]
    for r in s.records.filter({ ($0["type"]?.s ?? "") == "SCRAP" }).sorted(by: { ($0["ts"]?.n ?? 0) > ($1["ts"]?.n ?? 0) }) {
      rows.append([r["materialName"]?.s ?? "", r["materialSpec"]?.s ?? "", r["materialUnit"]?.s ?? "",
                   ZCfmtQ(r["qty"]?.n ?? 0), r["operator"]?.s ?? "", r["reason"]?.s ?? "", ZCfmtDate(r["ts"]?.n ?? 0)])
    }
    return s.writeTemp("报废数据.csv", rows.map { $0.map { ZCexportCell($0, sep: ",") }.joined(separator: ",") }.joined(separator: "\r\n"))
  }
  func allTablesFile() -> URL {
    var parts: [String] = []
    parts.append("【物资档案】\r\n" + tsv([["名称", "规格", "单位", "编码", "分类", "位置", "预警值"]] +
      s.materials.map { [$0["name"]?.s ?? "", $0["spec"]?.s ?? "", $0["unit"]?.s ?? "", $0["code"]?.s ?? "",
                         $0["category"]?.s ?? "", $0["location"]?.s ?? "", ZCfmtQ($0["warnQty"]?.n ?? 0)] }))
    parts.append("【仓库档案】\r\n" + tsv([["名称", "备注"]] +
      s.warehouses.map { [$0["name"]?.s ?? "", $0["note"]?.s ?? $0["remark"]?.s ?? ""] }))
    parts.append("【台账】\r\n" + tsv(ledgerRows(since: 0)))
    parts.append("【库存】\r\n" + ((try? String(contentsOf: stockFile(), encoding: .utf8)) ?? ""))
    parts.append("【备忘录】\r\n" + tsv([["内容", "更新时间"]] +
      s.memos.map { [ZCmemoPlain($0["content"]?.s ?? ""), ZCfmtDate($0["updatedAt"]?.n ?? 0)] }))
    parts.append("【调整历史】\r\n" + tsv([["物资", "类型", "数量", "事由", "时间"]] +
      (s.collections["adjusts"] ?? []).map { [$0["materialName"]?.s ?? "", $0["type"]?.s ?? "",
        ZCfmtQ($0["qty"]?.n ?? 0), $0["reason"]?.s ?? "", ZCfmtDate($0["ts"]?.n ?? 0)] }))
    return s.writeTemp("全部数据6表TSV表格.tsv", parts.joined(separator: "\r\n\r\n"))
  }
  func stocktakePDF() -> URL {
    let cells = s.stockCells()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("盘点表.pdf")
    try? FileManager.default.removeItem(at: url)  // 防旧 PDF 冒充本次导出
    let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
    try? renderer.writePDF(to: url) { ctx in
      var y: CGFloat = 40
      ctx.beginPage()
      let title = "大明智仓管家 · 盘点表（\(ZCfmtDate(Date().timeIntervalSince1970 * 1000))）"
      title.draw(at: CGPoint(x: 40, y: y), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 16)])
      y += 30
      if s.materials.count > 400 {
        "（物资共 \(s.materials.count) 种，本表只列前 400 种，其余请分仓盘点）"
          .draw(at: CGPoint(x: 40, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: 11)])
        y += 18
      }
      for m in s.materials.sorted(by: { ($0["name"]?.s ?? "") < ($1["name"]?.s ?? "") }).prefix(400) {
        if y > 800 { ctx.beginPage(); y = 40 }
        let line = "\(m["name"]?.s ?? "")  \(m["spec"]?.s ?? "")  系统数 \(ZCfmtQ(s.totalStock(m["uuid"]?.s ?? "", cells: cells)))\(m["unit"]?.s ?? "")  实点数 ______"
        line.draw(at: CGPoint(x: 40, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: 11)])
        y += 18
      }
    }
    return url
  }
  func htmlReport() -> URL {
    let cells = s.stockCells()
    let total = s.materials.reduce(0.0) { $0 + s.totalStock($1["uuid"]?.s ?? "", cells: cells) }
    let low = s.lowStockSpecs(s.specCells()).count
    let html = """
    <!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8">
    <title>大明智仓管家可视化报表</title></head>
    <body style="font-family:sans-serif;padding:20px">
    <h2>大明智仓管家 · 可视化报表</h2>
    <p>生成时间：\(ZCfmtDate(Date().timeIntervalSince1970 * 1000))</p>
    <p>物资种类：\(s.materials.count)　仓库：\(s.warehouses.count)　台账：\(s.records.count) 条</p>
    <p>库存总量：\(ZCfmtQ(total))　低库存预警：\(low) 个规格</p>
    </body></html>
    """
    return s.writeTemp("可视化报表.html", html)
  }
}
struct ZCRecycleView: View {
  @EnvironmentObject var s: ZCStore
  @State var msg = ""
  var collName: [String:String] {
    ["warehouses": "仓库", "materials": "物资", "records": "台账",
     "adjusts": "调整", "memos": "备忘", "clearedCells": "清除标记", "specs": "规格"]
  }
  func entryTitle(_ e: ZCRecycleEntry) -> String {
    let name = e.row["name"]?.s ?? ""
    if !name.isEmpty { return name }
    let spec = e.row["spec"]?.s ?? ""
    if !spec.isEmpty { return "规格 " + spec }
    let content = ZCmemoPlain(e.row["content"]?.s ?? "")
    if !content.isEmpty { return String(content.prefix(40)) }
    return e.uuid
  }
  var body: some View {
    // 本机整行备份可恢复；只有墓碑、无整行备份的旧删除标注不可恢复
    let entries = s.recycleEntries.sorted { $0.deletedAt > $1.deletedAt }
    let entryKeys = Set(entries.map { $0.collection + "|" + $0.uuid })
    let legacy = s.tombstones.flatMap { coll, m in m.map { (coll, $0.key, $0.value) } }
      .filter { !entryKeys.contains($0.0 + "|" + $0.1) }
      .sorted { $0.2 > $1.2 }
    List {
      Section {
        Text("删除时整行存本机回收站（不进云同步）；恢复时去掉删除墓碑、整行回插并同步到云端。换机或重装后本机备份不在，旧删除记录无法恢复。")
          .font(.footnote).foregroundColor(.secondary)
        if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(Color.dmBlue) }
      }
      Section("可恢复（本机整行备份，\(entries.count) 条）") {
        ForEach(Array(entries.prefix(200).enumerated()), id: \.offset) { _, e in
          HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
              Text("\(collName[e.collection] ?? e.collection) · \(entryTitle(e))").font(.headline)
              Text("删除于 \(ZCfmtDate(e.deletedAt))").font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            Button("恢复") {
              DMExport.confirm(title: "恢复「\(entryTitle(e))」？",
                message: "整行回插并同步到云端。确定？", destructive: false,
                onYes: {
                  if let err = s.restoreRecycle(collection: e.collection, uuid: e.uuid) {
                    msg = "⚠️ " + err
                  } else {
                    msg = "✅ 已恢复「\(entryTitle(e))」，正在同步…"
                  }
                }) { msg = $0 }
            }.font(.footnote).foregroundColor(Color.dmBlue)
          }
        }
        if entries.isEmpty { Text("暂无可恢复记录").foregroundColor(.secondary) }
      }
      if !legacy.isEmpty {
        Section("旧删除记录（\(legacy.count) 条，不可恢复）") {
          ForEach(Array(legacy.prefix(200).enumerated()), id: \.offset) { _, it in
            VStack(alignment: .leading, spacing: 2) {
              Text("\(collName[it.0] ?? it.0) · \(it.1)").font(.caption)
              Text("删除于 \(ZCfmtDate(it.2)) · 旧墓碑无整行备份，不可恢复")
                .font(.caption).foregroundColor(.secondary)
            }
          }
        }
      }
    }.navigationTitle("回收站 (\(entries.count + legacy.count))")
    .onAppear { s.refreshRecycle() }
  }
}
struct ZCOpLogView: View {
  @EnvironmentObject var s: ZCStore
  var body: some View {
    let list = s.recordsByTsDesc
    List {
      ForEach(Array(list.prefix(200).enumerated()), id: \.offset) { _, r in
        VStack(alignment: .leading, spacing: 2) {
          Text("\(ZCtypeName(r["type"]?.s ?? "")) · \(r["materialName"]?.s ?? "") \(ZCfmtQ(r["qty"]?.n ?? 0))\(r["materialUnit"]?.s ?? "")")
            .font(.headline)
          Text("\(ZCfmtDate(r["ts"]?.n ?? 0)) · 经手人 \(r["operator"]?.s ?? "") · \(r["reason"]?.s ?? "")")
            .font(.caption).foregroundColor(.secondary)
        }
      }
      if list.isEmpty { Text("暂无操作日志").foregroundColor(.secondary) }
    }.navigationTitle("操作日志")
  }
}
struct ZCStockAnalysisView: View {
  @EnvironmentObject var s: ZCStore
  var body: some View {
    let cells = s.stockCells()
    let since = Date().timeIntervalSince1970 * 1000 - 90 * 86400000
    let recentIds = Set(s.records.filter { ($0["ts"]?.n ?? 0) >= since }.map { $0["materialUuid"]?.s ?? "" })
    let stale = s.materials.filter { m in
      s.totalStock(m["uuid"]?.s ?? "", cells: cells) > 0 && !recentIds.contains(m["uuid"]?.s ?? "")
    }.sorted { ($0["name"]?.s ?? "") < ($1["name"]?.s ?? "") }
    let scrapQty = s.records.filter { ($0["type"]?.s ?? "") == "SCRAP" }.reduce(0.0) { $0 + ($1["qty"]?.n ?? 0) }
    let inQty = s.records.filter { ($0["type"]?.s ?? "") == "IN" }.reduce(0.0) { $0 + ($1["qty"]?.n ?? 0) }
    List {
      Section("报废率") {
        HStack { Text("报废总量"); Spacer(); Text(ZCfmtQ(scrapQty)) }
        HStack { Text("入库总量"); Spacer(); Text(ZCfmtQ(inQty)) }
        HStack { Text("报废率"); Spacer()
          Text(inQty > 0 ? String(format: "%.2f%%", scrapQty / inQty * 100) : "—") }
      }
      Section("呆滞物资（90天无出入库且有库存，\(stale.count) 种）") {
        ForEach(Array(stale.prefix(100).enumerated()), id: \.offset) { _, m in
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text(m["name"]?.s ?? "").font(.headline)
              Text(m["spec"]?.s ?? "").font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            Text(ZCfmtQ(s.totalStock(m["uuid"]?.s ?? "", cells: cells)) + (m["unit"]?.s ?? ""))
          }
        }
        if stale.isEmpty { Text("暂无呆滞物资").foregroundColor(Color.dmGreen) }
      }
    }.navigationTitle("库存分析")
  }
}
struct ZCStockCheckView: View {
  @EnvironmentObject var s: ZCStore
  var body: some View {
    let cells = s.stockCells()
    List {
      Section("库存对账（台账 ↔ 库存核验）") {
        Text("库存由台账实时重演推导（入库加、出库/报废减、调拨转移、盘点定格），下表为重演结果与档案预警对照。")
          .font(.footnote).foregroundColor(.secondary)
        HStack { Text("物资种类"); Spacer(); Text("\(s.materials.count)") }
        HStack { Text("台账条数"); Spacer(); Text("\(s.records.count)") }
        HStack { Text("库存总量"); Spacer()
          Text(ZCfmtQ(s.materials.reduce(0.0) { $0 + s.totalStock($1["uuid"]?.s ?? "", cells: cells) })) }
        HStack { Text("零库存"); Spacer()
          Text("\(s.materials.filter { s.totalStock($0["uuid"]?.s ?? "", cells: cells) <= 0 }.count) 种") }
      }
    }.navigationTitle("库存对账")
  }
}
struct ZCDataHealthView: View {
  @EnvironmentObject var s: ZCStore
  var dupCount: Int {
    var seen: [String:Int] = [:]
    for m in s.materials {
      seen[(m["name"]?.s ?? "") + "|" + (m["spec"]?.s ?? ""), default: 0] += 1
    }
    return seen.filter { $0.value > 1 }.count
  }
  var body: some View {
    let cells = s.stockCells()
    let dup = dupCount
    let noWh = s.materials.filter { ($0["defaultWarehouseUuid"]?.s ?? "").isEmpty }.count
    let low = s.lowStockSpecs(s.specCells()).count
    List {
      Section("🩺 数据体检") {
        row("物资档案", "\(s.materials.count) 种")
        row("仓库档案", "\(s.warehouses.count) 个")
        row("台账记录", "\(s.records.count) 条")
        row("同名同规格重复", "\(dup) 组", dup > 0)
        row("未设默认仓", "\(noWh) 种", noWh > 0)
        row("低库存预警", "\(low) 个规格", low > 0)
        row("上次同步", s.lastSync > 0 ? ZCfmtDate(s.lastSync) : "未同步")
      }
      Section {
        Text("安卓版每日9点自动体检；iOS 版打开本页即时体检，口径一致。")
          .font(.footnote).foregroundColor(.secondary)
      }
    }.navigationTitle("数据体检")
  }
  func row(_ k: String, _ v: String, _ bad: Bool = false) -> some View {
    HStack { Text(k); Spacer(); Text(v).foregroundColor(bad ? Color.dmRed : Color.dmText) }
  }
}

// ---------- ZCStore 扩展：仓库/规格/合并/导入导出 ----------
extension ZCStore {
  // 按编码精确匹配物资（物资档案 code 优先，其次规格行 code；不分大小写、去首尾空格）
  func materialByCode(_ code: String) -> (mat: ZCRow, spec: ZCRow?)? {
    let c = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !c.isEmpty else { return nil }
    if let m = materials.first(where: {
      ($0["code"]?.s ?? "").trimmingCharacters(in: .whitespaces).lowercased() == c
    }) { return (m, nil) }
    let byUuid = materialsByUuid()
    for sp in collections["specs"] ?? []
    where (sp["code"]?.s ?? "").trimmingCharacters(in: .whitespaces).lowercased() == c {
      if let m = byUuid[sp["materialUuid"]?.s ?? ""] { return (m, sp) }
    }
    return nil
  }
  // 现有编码条数（物资档案 + 规格行），清理前报数用
  func codeCount() -> Int {
    materials.filter { !($0["code"]?.s ?? "").isEmpty }.count
      + (collections["specs"] ?? []).filter { !($0["code"]?.s ?? "").isEmpty }.count
  }
  func saveWarehouse(uuid: String?, name: String, note: String) -> String? {
    let n = name.trimmingCharacters(in: .whitespaces)
    guard !n.isEmpty else { return "仓库名称不能为空" }
    let now = Date().timeIntervalSince1970 * 1000
    var ws = warehouses
    if let uuid, let i = ws.firstIndex(where: { $0["uuid"]?.s == uuid }) {
      ws[i]["name"] = .str(n); ws[i]["note"] = .str(note); ws[i]["remark"] = .str(note)
      ws[i]["updatedAt"] = .num(now)
    } else {
      ws.append(["uuid": .str(UUID().uuidString.lowercased()), "name": .str(n),
                 "note": .str(note), "remark": .str(note),
                 "createdAt": .num(now), "updatedAt": .num(now)])
    }
    collections["warehouses"] = ws
    save()
    Task { await syncMerge() }
    return nil
  }
  func deleteWarehouse(uuid: String) {
    guard !uuid.isEmpty else { return }
    let now = Date().timeIntervalSince1970 * 1000
    if let row = warehouses.first(where: { $0["uuid"]?.s == uuid }) {
      stashRecycle(collection: "warehouses", row: row, deletedAt: now)
    }
    var m = tombstones["warehouses"] ?? [:]; m[uuid] = now; tombstones["warehouses"] = m
    collections["warehouses"] = warehouses.filter { $0["uuid"]?.s != uuid }
    save()
    Task { await syncMerge() }
  }
  func clearCodes() -> Int {
    // 清理前先存本地快照（无编码可清时不存，免得挤掉有用快照）
    if codeCount() > 0 { saveLocalSnapshot() }
    var ms = materials
    var n = 0
    let now = Date().timeIntervalSince1970 * 1000
    for i in ms.indices where !(ms[i]["code"]?.s ?? "").isEmpty {
      ms[i]["code"] = .str(""); ms[i]["updatedAt"] = .num(now); n += 1
    }
    collections["materials"] = ms
    var specs = collections["specs"] ?? []
    for i in specs.indices where !(specs[i]["code"]?.s ?? "").isEmpty {
      specs[i]["code"] = .str(""); specs[i]["updatedAt"] = .num(now); n += 1
    }
    collections["specs"] = specs
    save()
    Task { await syncMerge() }
    return n
  }
  // snapshotBefore：合并前存本地快照；自动归并整组只首条传 true（只存一份）
  func mergeMaterial(from src: ZCRow, into dst: ZCRow, snapshotBefore: Bool = true) {
    let srcId = src["uuid"]?.s ?? "", dstId = dst["uuid"]?.s ?? ""
    guard !srcId.isEmpty, !dstId.isEmpty, srcId != dstId else { return }
    if snapshotBefore { saveLocalSnapshot() }
    let now = Date().timeIntervalSince1970 * 1000
    if let row = materials.first(where: { $0["uuid"]?.s == srcId }) {
      stashRecycle(collection: "materials", row: row, deletedAt: now)
    }
    var recs = records
    for i in recs.indices where recs[i]["materialUuid"]?.s == srcId {
      recs[i]["materialUuid"] = .str(dstId)
      recs[i]["materialName"] = .str(dst["name"]?.s ?? "")
      recs[i]["updatedAt"] = .num(now)
    }
    collections["records"] = recs
    var specs = collections["specs"] ?? []
    for i in specs.indices where specs[i]["materialUuid"]?.s == srcId {
      specs[i]["materialUuid"] = .str(dstId); specs[i]["updatedAt"] = .num(now)
    }
    collections["specs"] = specs
    for coll in ["adjusts", "clearedCells"] {
      var rows = collections[coll] ?? []
      for i in rows.indices where rows[i]["materialUuid"]?.s == srcId {
        rows[i]["materialUuid"] = .str(dstId); rows[i]["updatedAt"] = .num(now)
      }
      collections[coll] = rows
    }
    var m = tombstones["materials"] ?? [:]; m[srcId] = now; tombstones["materials"] = m
    collections["materials"] = materials.filter { $0["uuid"]?.s != srcId }
    save()
    Task { await syncMerge() }
  }
  // defaultWh：档案级默认仓库（nil=沿用默认规格仓，旧口径）；photo：nil=不变、""=清除、非空=新照片
  func saveMaterialFull(uuid: String?, name: String, category: String, nameEn: String,
                        rows: [ZCSpecRow], defaultWh: String? = nil,
                        photo: String? = nil) -> String? {
    let n = name.trimmingCharacters(in: .whitespaces)
    guard !n.isEmpty else { return "物资名称不能为空" }
    guard !rows.isEmpty else { return "至少保留一行规格" }
    var seenSpecs = Set<String>()
    for r in rows {
      let key = r.spec.trimmingCharacters(in: .whitespaces).lowercased()
      if !key.isEmpty && !seenSpecs.insert(key).inserted {
        return "规格行重复：「\(r.spec)」出现多次，请合并成一行"
      }
      for (label, v) in [("单价", r.price), ("预警值", r.warn)] {
        let txt = v.trimmingCharacters(in: .whitespaces)
        if !txt.isEmpty, let d = Double(txt), !(d.isFinite && d >= 0) {
          return "\(label)须填不小于 0 的数字"
        } else if !txt.isEmpty && Double(txt) == nil {
          return "\(label)须填不小于 0 的数字"
        }
      }
    }
    let def = rows.first { $0.isDefault } ?? rows[0]
    let sp = def.spec.trimmingCharacters(in: .whitespaces)
    if materials.contains(where: {
      ($0["uuid"]?.s ?? "") != (uuid ?? "")
        && ($0["name"]?.s ?? "").trimmingCharacters(in: .whitespaces) == n
        && ($0["spec"]?.s ?? "").trimmingCharacters(in: .whitespaces) == sp
    }) {
      return "已有同名同规格物资：\(n)（规格 \(sp.isEmpty ? "未填" : sp)），不能重复建档"
    }
    let now = Date().timeIntervalSince1970 * 1000
    var ms = materials
    let matId: String
    if let uuid, let i = ms.firstIndex(where: { $0["uuid"]?.s == uuid }) {
      matId = uuid
      ms[i]["name"] = .str(n); ms[i]["spec"] = .str(sp)
      ms[i]["unit"] = .str(def.unit.trimmingCharacters(in: .whitespaces))
      ms[i]["code"] = .str(def.code.trimmingCharacters(in: .whitespaces))
      ms[i]["category"] = .str(category.trimmingCharacters(in: .whitespaces))
      ms[i]["nameEn"] = .str(nameEn.trimmingCharacters(in: .whitespaces))
      ms[i]["defaultWarehouseUuid"] = .str(defaultWh ?? def.wh)
      ms[i]["location"] = .str(def.location.trimmingCharacters(in: .whitespaces))
      ms[i]["warnQty"] = .num(Double(def.warn) ?? 0)
      ms[i]["price"] = .num(Double(def.price) ?? 0)
      ms[i]["unitPrice"] = .num(Double(def.price) ?? 0)
      if let photo { ms[i]["photo"] = .str(photo) }
      ms[i]["updatedAt"] = .num(now)
    } else {
      matId = UUID().uuidString.lowercased()
      ms.append(["uuid": .str(matId), "name": .str(n), "spec": .str(sp),
                 "unit": .str(def.unit.trimmingCharacters(in: .whitespaces)),
                 "code": .str(def.code.trimmingCharacters(in: .whitespaces)),
                 "category": .str(category.trimmingCharacters(in: .whitespaces)),
                 "nameEn": .str(nameEn.trimmingCharacters(in: .whitespaces)),
                 "defaultWarehouseUuid": .str(defaultWh ?? def.wh),
                 "location": .str(def.location.trimmingCharacters(in: .whitespaces)),
                 "warnQty": .num(Double(def.warn) ?? 0),
                 "price": .num(Double(def.price) ?? 0),
                 "unitPrice": .num(Double(def.price) ?? 0),
                 "photo": .str(photo ?? ""),
                 "createdAt": .num(now), "updatedAt": .num(now)])
    }
    collections["materials"] = ms
    // 规格行整组替换（保留原行 uuid，删掉的行走墓碑）
    let oldSpecs = (collections["specs"] ?? []).filter { $0["materialUuid"]?.s == matId }
    let keepIds = Set(rows.map { $0.uuid }.filter { !$0.isEmpty })
    var tomb = tombstones["specs"] ?? [:]
    for o in oldSpecs where !keepIds.contains(o["uuid"]?.s ?? "") {
      stashRecycle(collection: "specs", row: o, deletedAt: now)
      tomb[o["uuid"]?.s ?? ""] = now
    }
    tombstones["specs"] = tomb
    var specs = (collections["specs"] ?? []).filter { $0["materialUuid"]?.s != matId }
    for r in rows {
      let base = oldSpecs.first { $0["uuid"]?.s == r.uuid } ?? [:]
      var row = base
      row["uuid"] = .str(r.uuid.isEmpty ? UUID().uuidString.lowercased() : r.uuid)
      row["materialUuid"] = .str(matId)
      row["spec"] = .str(r.spec.trimmingCharacters(in: .whitespaces))
      row["unit"] = .str(r.unit.trimmingCharacters(in: .whitespaces))
      row["code"] = .str(r.code.trimmingCharacters(in: .whitespaces))
      row["price"] = .num(Double(r.price) ?? 0)
      row["unitPrice"] = .num(Double(r.price) ?? 0)
      row["location"] = .str(r.location.trimmingCharacters(in: .whitespaces))
      row["isDefault"] = .bool(r.isDefault)
      row["warnQty"] = .num(Double(r.warn) ?? 0)
      row["warehouseUuid"] = .str(r.wh)
      row["updatedAt"] = .num(now)
      if row["createdAt"] == nil { row["createdAt"] = .num(now) }
      specs.append(row)
    }
    collections["specs"] = specs
    save()
    Task { await syncMerge() }
    return nil
  }
  func exportJSON() -> String {
    var c: [String:ZCJSONValue] = [:]
    for k in colls { c[k] = .arr((collections[k] ?? []).map { .obj($0) }) }
    let j: ZCJSONValue = .obj(["app": .str("大明智仓管家"), "version": .str("11.97"),
                             "exportedAt": .num(Date().timeIntervalSince1970 * 1000),
                             "collections": .obj(c)])
    if let d = try? JSONEncoder().encode(j), let t = String(data: d, encoding: .utf8) { return t }
    return ""  // 编码失败交空串，writeTemp 写 0 字节、deliver 如实报失败，不拿 {} 冒充备份
  }
  func writeTemp(_ name: String, _ text: String) -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    let ext = (name as NSString).pathExtension.lowercased()
    let bom = ["csv", "tsv", "txt"].contains(ext) ? "\u{FEFF}" : ""
    // 先删旧文件再校验写入：写失败时不留旧文件冒充本次导出（假成功）
    try? FileManager.default.removeItem(at: url)
    _ = DMExport.writeVerified(Data((bom + text).utf8), to: url)
    return url
  }
  // 导入整库覆盖：先弹确认显示各集合条数对比（UIKit 直呈，避同视图多呈现冲突），
  // 确认后先存本地快照再覆盖；文件缺的集合保留本机不清零（见 applyData）。
  func importJSONFile(_ url: URL, onMsg: @escaping (String) -> Void) {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    guard let d = try? Data(contentsOf: url),
          let j = try? JSONDecoder().decode(ZCJSONValue.self, from: d) else {
      onMsg("导入失败：文件不是有效的 JSON")
      return
    }
    let data = j.o["collections"]?.o ?? j.o["data"]?.o ?? j.o
    func rows(_ k: String) -> [ZCJSONValue]? {
      if case .arr(let r)? = data[k] { return r }
      return nil
    }
    guard rows("materials") != nil || rows("records") != nil else {
      onMsg("导入失败：文件里没有物资/台账数据")
      return
    }
    for k in colls {
      if let r = rows(k), r.contains(where: { if case .obj = $0 { return false }; return true }) {
        onMsg("导入失败：\(k) 集合里有非对象行，文件已损坏，未覆盖本机")
        return
      }
    }
    let names = ["warehouses": "仓库", "materials": "物资", "records": "台账",
                 "adjusts": "调整", "memos": "备忘", "clearedCells": "清除标记", "specs": "规格"]
    var lines: [String] = []
    for k in colls {
      let local = (collections[k] ?? []).count
      if let r = rows(k) {
        lines.append("\(names[k] ?? k)：本机 \(local) → 导入 \(r.count)")
      } else {
        lines.append("\(names[k] ?? k)：本机 \(local) → 文件缺此集合，保留本机不清零")
      }
    }
    DMExport.confirm(title: "导入覆盖本机数据？",
      message: lines.joined(separator: "\n")
        + "\n\n导入前会自动存本地快照（保留最近 3 份）；导入后将同步到云端。确定导入？",
      onYes: {
        Task { @MainActor in
          self.saveLocalSnapshot()
          self.applyData(data)
          self.firstSyncDone = true
          self.save()
          onMsg("导入成功，正在同步…")
          await self.syncMerge()
          if !self.msg.isEmpty { onMsg(self.msg) }
        }
      }) { onMsg($0) }
  }
}

struct ZCMaterialDetail: View {
  @EnvironmentObject var s: ZCStore
  var mat: ZCRow
  var cells: [String:Double]
  @State var confirmDelete = false
  @Environment(\.dismiss) var dismiss
  var m: ZCRow { s.materialsByUuid()[mat["uuid"]?.s ?? ""] ?? mat }
  var body: some View {
    let recs = (s.groupedRecordsByMaterial()[mat["uuid"]?.s ?? ""] ?? [])
      .sorted { ($0["ts"]?.n ?? 0) > ($1["ts"]?.n ?? 0) }
    List {
      Section("档案") {
        if !s.materialPhoto(m).isEmpty {
          HStack { Text("照片").foregroundColor(.secondary); Spacer()
            ZCPhotoThumb(photo: s.materialPhoto(m), size: 72) }
        }
        row("名称", m["name"]?.s ?? "")
        row("规格", m["spec"]?.s ?? "")
        row("编码", m["code"]?.s ?? "")
        row("单位", m["unit"]?.s ?? "")
        row("分类", m["category"]?.s ?? "")
        row("英文名", m["nameEn"]?.s ?? "")
        row("默认仓", s.whName(m["defaultWarehouseUuid"]?.s ?? ""))
        row("位置", m["location"]?.s ?? "")
        row("预警值", ZCfmtQ(m["warnQty"]?.n ?? 0))
        row("总库存", ZCfmtQ(cells.values.reduce(0, +)) + (m["unit"]?.s ?? ""))
      }
      Section("分规格库存") {
        let sc = s.specCells()
        let rows = s.specRows(mat["uuid"]?.s ?? "")
        if rows.isEmpty {
          row((m["spec"]?.s ?? "").isEmpty ? "默认规格" : (m["spec"]?.s ?? ""),
              ZCfmtQ(cells.values.reduce(0, +)) + (m["unit"]?.s ?? ""))
        } else {
          ForEach(Array(rows.enumerated()), id: \.offset) { _, sp in
            let key = sp["uuid"]?.s ?? ""
            let unit = (sp["unit"]?.s ?? "").isEmpty ? (m["unit"]?.s ?? "") : (sp["unit"]?.s ?? "")
            let warn = sp["warnQty"]?.n ?? sp["warn"]?.n ?? 0
            let stock = s.specTotal(mat["uuid"]?.s ?? "", key, sc)
            VStack(alignment: .leading, spacing: 2) {
              HStack {
                Text((sp["spec"]?.s ?? sp["name"]?.s ?? "").isEmpty
                     ? "未填规格" : (sp["spec"]?.s ?? sp["name"]?.s ?? ""))
                if sp["isDefault"] == .bool(true) {
                  Text("★默认").font(.caption).foregroundColor(Color.dmBlue)
                }
                Spacer()
                Text(ZCfmtQ(stock) + unit)
                  .foregroundColor(warn > 0 && stock <= warn ? Color.dmRed : Color.dmText)
              }
              Text([s.whName(sp["warehouseUuid"]?.s ?? ""),
                    (sp["location"]?.s ?? "").isEmpty ? "" : "📍" + (sp["location"]?.s ?? ""),
                    warn > 0 ? "预警 \(ZCfmtQ(warn))" : ""]
                .filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundColor(.secondary)
            }
          }
        }
      }
      Section("分仓库存") {
        ForEach(cells.filter { $0.value != 0 }.sorted { s.whName($0.key) < s.whName($1.key) }, id: \.key) { k, v in
          row(s.whName(k).isEmpty ? "未分仓" : s.whName(k), ZCfmtQ(v) + (m["unit"]?.s ?? ""))
        }
      }
      Section("台账 (\(recs.count))") {
        ForEach(Array(recs.prefix(100).enumerated()), id: \.offset) { _, r in
          VStack(alignment: .leading, spacing: 2) {
            Text("\(ZCtypeName(r["type"]?.s ?? "")) \(ZCfmtQ(r["qty"]?.n ?? 0))\(r["materialUnit"]?.s ?? "") · \(ZCfmtDate(r["ts"]?.n ?? 0))")
            Text([r["recipient"]?.s ?? "", r["reason"]?.s ?? "", r["note"]?.s ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
              .font(.caption).foregroundColor(.secondary)
          }
        }
      }
      Section("🤖 AI库存预测") {
        ZCPredictSummaryLine(mat: m, grouped: predGroupedRecords(s),
                           cells: [m["uuid"]?.s ?? "": cells])
        NavigationLink("查看预测详情（趋势/保质期/换算）") { ZCPredictDetailView(mat: m) }
      }
      Section("档案维护") {
        NavigationLink("✏️ 编辑物资") { ZCMaterialEditView(mat: m) }
        Button("🗑 删除物资", role: .destructive) { confirmDelete = true }
      }
    }.navigationTitle(m["name"]?.s ?? "物资")
    .confirmationDialog("删除物资「\(m["name"]?.s ?? "")」？删除会同步到云端，台账记录保留。",
                        isPresented: $confirmDelete, titleVisibility: .visible) {
      Button("删除", role: .destructive) { s.deleteMaterial(uuid: m["uuid"]?.s ?? ""); dismiss() }
      Button("取消", role: .cancel) {}
    }
  }
  func row(_ k: String, _ v: String) -> some View {
    HStack { Text(k).foregroundColor(.secondary); Spacer(); Text(v) }
  }
}

func ZCtypeName(_ t: String) -> String {
  ["IN":"入库","OUT":"出库","TRANSFER":"调拨","SCRAP":"报废","STOCKTAKE":"盘点","TOOL_OUT":"工具借出","TOOL_IN":"工具归还","OPENING":"期初"][t] ?? t
}


struct ZCBizFormView: View {
  var preset: String
  var presetMat: ZCRow? = nil
  init(_ preset: String = "IN", presetMat: ZCRow? = nil) {
    self.preset = preset
    self.presetMat = presetMat
  }
  var body: some View {
    switch preset {
    case "IN", "OUT":
      ZCBatchInOutView(initialDir: preset, presetMat: presetMat)
    case "TOOL_OUT":
      ZCToolCenterView(initialTab: 0, presetMat: presetMat)
    case "STOCKTAKE":
      ZCStocktakeNewView()
    default:
      ZCBizSingleView(type: preset, presetMat: presetMat)
    }
  }
}

// 出入库点验（批量）：已选清单 + 添加多项 + 以图搜 + 批量说明，整单一次提交
struct ZCBatchInOutView: View {
  @EnvironmentObject var s: ZCStore
  var initialDir: String
  var presetMat: ZCRow? = nil
  @State var dir = "IN"
  @State var operatorName = ""
  @State var recipients: [String] = [""]
  @State var recipientUnit = ""
  @State var reason = ""
  @State var note = ""
  @State var opDate = Date()
  @State var items: [ZCPickItem] = []
  @State var pickSheet: ZCPickSheet? = nil
  @State var msg = ""
  @State var loaded = false
  var body: some View {
    let sc = s.specCells()
    Form {
      Section {
        Picker("类型", selection: $dir) {
          Text("入库").tag("IN")
          Text("出库/领用").tag("OUT")
        }.pickerStyle(.segmented)
        .onChange(of: dir) { d in
          if reason.isEmpty || ["入库记录", "工作自用", "生活自用"].contains(reason) {
            reason = d == "IN" ? "入库记录" : "工作自用"
          }
        }
      }
      Section("单据信息") {
        TextField("经手人（必填）", text: $operatorName)
        ZCHistoryChips(values: Array(s.operatorHistory.prefix(8)), text: $operatorName)
        if dir == "OUT" {
          ForEach(Array(recipients.enumerated()), id: \.offset) { i, _ in
            HStack {
              TextField(i == 0 ? "领用人（必填，可多加）" : "领用人 \(i + 1)",
                        text: $recipients[i])
              if recipients.count > 1 {
                Button { recipients.remove(at: i) } label: {
                  Text("✕").foregroundColor(Color.dmRed)
                }.buttonStyle(.plain)
              }
            }
          }
          Button("+ 添加领用人") { recipients.append("") }
            .font(.system(size: 14)).foregroundColor(Color.dmBlue)
          ZCHistoryChips(values: Array(s.recipientHistory.prefix(8)),
                         text: $recipients[0])
          TextField("领用单位", text: $recipientUnit)
          ZCHistoryChips(values: Array(s.recipientUnitHistory.prefix(6)),
                         text: $recipientUnit)
        }
        TextField("事由", text: $reason)
        TextField("备注", text: $note)
        DatePicker("操作时间", selection: $opDate,
                   displayedComponents: [.date, .hourAndMinute])
      }
      if dir == "IN" {
        Section {
          NavigationLink("☁️ 云端待入库（送货单确认入库）") { ZCIntakeView() }
        }
      }
      Section("批量说明") {
        Text("一次可添加多项物资，整单一起提交、共用同一单号；数量逐项填写。"
             + (dir == "OUT" ? "出库按各规格各仓库存累计校验，任一项超库存整单不提交。" : "入库仓库逐项可选。"))
          .font(.system(size: 14)).foregroundColor(.secondary)
      }
      Section("已选物资（\(items.count) 项）") {
        if items.isEmpty {
          Text("还没添加物资，点下方「添加物资」或「以图搜物资」")
            .foregroundColor(.secondary)
        }
        ForEach($items) { $item in
          ZCPickItemRow(item: $item, sc: sc, showLocation: dir == "IN") {
            items.removeAll { $0.id == item.id }
          }
        }
        HStack(spacing: 10) {
          Button { pickSheet = .picker } label: { ZCoutlineBtn("+ 添加物资") }
          Button { pickSheet = .imageSearch } label: { ZCoutlineBtn("📷 以图搜物资") }
        }.listRowInsets(EdgeInsets())
      }
      Section {
        Button { submit(sc: sc) } label: {
          ZCblueBtn(dir == "IN" ? "提交全部入库（\(items.count) 项）"
                                : "提交全部出库（\(items.count) 项）")
        }.buttonStyle(.plain).listRowInsets(EdgeInsets())
        .disabled(items.isEmpty)
        if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(.secondary) }
        if !s.msg.isEmpty { Text(s.msg).font(.footnote).foregroundColor(.secondary) }
      }
    }
    .navigationTitle("出入库点验")
    .sheet(item: $pickSheet) { sh in
      Group {
        if sh == .picker {
          ZCMaterialPickerView(title: "添加物资", hideZeroStock: dir == "OUT") { m, sp in
            addItem(m, sp)
          }.environmentObject(s)
        } else {
          ZCImageSearchView { m, sp in addItem(m, sp) }.environmentObject(s)
        }
      }
    }
    .onAppear {
      guard !loaded else { return }
      loaded = true
      dir = initialDir
      operatorName = s.user
      reason = initialDir == "IN" ? "入库记录" : "工作自用"
      if let pm = presetMat {
        addItem(pm, s.defaultSpecRow(pm["uuid"]?.s ?? ""))
      }
    }
  }
  func addItem(_ m: ZCRow, _ sp: ZCRow?) {
    let cells = s.stockCells()
    items.append(ZCPickItem(
      matUuid: m["uuid"]?.s ?? "", specUuid: sp?["uuid"]?.s ?? "",
      wh: ZCdefaultWh(s, m, sp, outbound: dir == "OUT", cells: cells),
      qtyText: "", location: ZCarchiveLocation(s, m, sp) == "未填"
        ? "" : ZCarchiveLocation(s, m, sp)))
    msg = ""
  }
  func submit(sc: [String:[String:[String:Double]]]) {
    let op = operatorName.trimmingCharacters(in: .whitespaces)
    guard !op.isEmpty else { msg = "请填经手人"; return }
    guard !items.isEmpty else { msg = "先添加物资"; return }
    let names = recipients.map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    if dir == "OUT" && names.isEmpty { msg = "出库请填至少一位领用人"; return }
    // 整单校验：数量/仓库齐全，出库按规格+仓库累计不超库存
    var need: [String:Double] = [:]
    for item in items {
      guard let m = s.materialsByUuid()[item.matUuid] else {
        msg = "有物资档案已删除，请移除该行"; return
      }
      guard item.qty > 0 else { msg = "「\(m["name"]?.s ?? "")」数量须大于 0"; return }
      guard !item.wh.isEmpty else { msg = "「\(m["name"]?.s ?? "")」请选择仓库"; return }
      if dir == "OUT" {
        let key = item.specUuid.isEmpty ? s.specKeyOf(m["spec"]?.s ?? "") : item.specUuid
        need[item.matUuid + "|" + key + "|" + item.wh, default: 0] += item.qty
      }
    }
    if dir == "OUT" {
      for (k, qty) in need {
        let parts = k.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { continue }
        let cur = s.specAt(parts[0], parts[1], parts[2], sc)
        if qty > cur + 0.0005 {
          let m = s.materialsByUuid()[parts[0]]
          msg = "库存不足：「\(m?["name"]?.s ?? "")」在 \(s.whName(parts[2])) 现有 "
            + "\(ZCfmtQ(cur))\(m?["unit"]?.s ?? "")，整单要出 \(ZCfmtQ(qty))，未提交"
          return
        }
      }
    }
    let batch = UUID().uuidString.lowercased()
    let finalReason = reason.trimmingCharacters(in: .whitespaces).isEmpty
      ? (dir == "IN" ? "入库记录" : "工作自用") : reason
    let drafts: [ZCRecordDraft] = items.compactMap { item in
      guard let m = s.materialsByUuid()[item.matUuid] else { return nil }
      return ZCRecordDraft(
        type: dir, mat: m,
        spec: s.specRow(forKey: item.specUuid, matUuid: item.matUuid),
        whUuid: item.wh, qty: item.qty,
        recipient: dir == "OUT" ? names.joined(separator: "、") : "",
        recipientUnit: dir == "OUT" ? recipientUnit : "",
        operatorName: op, reason: finalReason, note: note,
        location: item.location, batch: batch,
        ts: opDate.timeIntervalSince1970 * 1000)
    }
    s.addRecords(drafts)
    msg = "已提交 \(drafts.count) 项（单号 \(ZCshortBatch(batch))），正在同步…"
    items = []
    note = ""
  }
}

// 调拨 / 废旧 / 工具归还单条表单（字段顺序与提示对齐安卓）
struct ZCBizSingleView: View {
  @EnvironmentObject var s: ZCStore
  var type: String
  var presetMat: ZCRow? = nil
  @State var mat: ZCRow? = nil
  @State var specUuid = ""
  @State var wh = ""
  @State var whTo = ""
  @State var location = ""
  @State var qty = ""
  @State var operatorName = ""
  @State var recipient = ""
  @State var disposeReason = ""
  @State var note = ""
  @State var opDate = Date()
  @State var showPicker = false
  @State var msg = ""
  @State var loaded = false
  var spec: ZCRow? { mat.flatMap { s.specRow(forKey: specUuid, matUuid: $0["uuid"]?.s ?? "") } }
  var unit: String { mat.map { ZCunitOf(spec, $0) } ?? "" }
  var specKey: String {
    if !specUuid.isEmpty { return specUuid }
    return s.specKeyOf(mat?["spec"]?.s ?? "")
  }
  var title: String {
    ["TRANSFER":"物资调拨","SCRAP":"废旧物资处理","TOOL_IN":"工具归还"][type] ?? "业务办理"
  }
  var body: some View {
    let sc = s.specCells()
    let cur = mat.map { s.specAt($0["uuid"]?.s ?? "", specKey, wh, sc) } ?? 0
    let qtyVal = Double(qty) ?? 0
    Form {
      Section(type == "SCRAP" ? "物资（搜索选择）" : "物资") {
        if let m = mat {
          HStack(spacing: 10) {
            ZCPhotoThumb(photo: s.materialPhoto(m), size: 40)
            VStack(alignment: .leading, spacing: 2) {
              Text(m["name"]?.s ?? "").font(.headline)
              Text("档案位置 \(ZCarchiveLocation(s, m, spec))")
                .font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            Button("重选") { mat = nil; specUuid = "" }
          }
          let rows = s.specRows(m["uuid"]?.s ?? "")
          if rows.count > 1 {
            Picker("规格", selection: $specUuid) {
              ForEach(Array(rows.enumerated()), id: \.offset) { _, sp in
                Text("\(ZCspecDisplayName(sp, m))\(ZCisDefaultSpec(sp) ? " ★默认" : "")"
                     + "（库存 \(ZCfmtQ(s.specTotal(m["uuid"]?.s ?? "", sp["uuid"]?.s ?? "", sc)))\(ZCunitOf(sp, m))）")
                  .tag(sp["uuid"]?.s ?? "")
              }
            }
          } else {
            Text("规格 \(ZCspecDisplayName(spec, m))\(ZCisDefaultSpec(spec) ? " ★默认" : "")")
              .font(.subheadline).foregroundColor(.secondary)
          }
          Text(ZCwhStockText(s, m["uuid"]?.s ?? "", specKey, sc, unit))
            .font(.system(size: 14)).foregroundColor(Color.dmBlue)
        } else {
          Button { showPicker = true } label: { ZCoutlineBtn("🔍 搜索选择物资") }
            .buttonStyle(.plain).listRowInsets(EdgeInsets())
        }
      }
      Section("办理") {
        Picker(type == "TRANSFER" ? "调出仓库" : "仓库", selection: $wh) {
          Text("请选择").tag("")
          ForEach(Array(s.warehousesByName.enumerated()), id: \.offset) { _, w in
            Text(w["name"]?.s ?? "").tag(w["uuid"]?.s ?? "")
          }
        }
        if type == "TRANSFER" {
          Picker("调入仓库", selection: $whTo) {
            Text("请选择").tag("")
            ForEach(Array(s.warehousesByName.enumerated()), id: \.offset) { _, w in
              Text(w["name"]?.s ?? "").tag(w["uuid"]?.s ?? "")
            }
          }
          TextField("调入位置（货位）", text: $location)
        }
        if mat != nil && !wh.isEmpty {
          Text("\(type == "TRANSFER" ? "本仓库存" : "当前库存（本仓）") \(ZCfmtQ(cur))\(unit)")
            .font(.system(size: 15, weight: .semibold)).foregroundColor(Color.dmRed)
        }
        TextField("数量", text: $qty).keyboardType(.decimalPad)
        if type == "TRANSFER" && cur > 0 && qtyVal > 0 {
          if qtyVal >= cur - 0.0005 && qtyVal <= cur + 0.0005 {
            Text("⚠ 全部调走：调出后该仓此规格库存将清零")
              .font(.footnote).foregroundColor(Color.dmOrange)
          } else if qtyVal > cur {
            Text("⚠ 超过本仓库存 \(ZCfmtQ(cur))\(unit)，不能调拨")
              .font(.footnote).foregroundColor(Color.dmRed)
          }
        }
        if type == "TOOL_IN" {
          TextField("借用人", text: $recipient)
        }
        TextField("经手人（必填）", text: $operatorName)
        ZCHistoryChips(values: Array(s.operatorHistory.prefix(8)), text: $operatorName)
        if type == "SCRAP" {
          TextField("处置原因（必填，如损坏/过期/淘汰）", text: $disposeReason)
          ZCHistoryChips(values: ["损坏", "过期", "淘汰", "锈蚀", "其他"],
                         text: $disposeReason)
        }
        TextField("备注", text: $note)
        DatePicker("操作时间", selection: $opDate,
                   displayedComponents: [.date, .hourAndMinute])
      }
      Section {
        Button { submit(sc: sc, cur: cur) } label: {
          ZCblueBtn(type == "TRANSFER" ? "提交调拨"
                    : type == "SCRAP" ? "提交废旧处理" : "提交\(title)")
        }.buttonStyle(.plain).listRowInsets(EdgeInsets())
        .disabled(mat == nil)
        if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(.secondary) }
      }
    }
    .navigationTitle(title)
    .sheet(isPresented: $showPicker) {
      ZCMaterialPickerView(title: "选择物资", hideZeroStock: true) { m, sp in
        select(m, sp)
      }.environmentObject(s)
    }
    .onAppear {
      guard !loaded else { return }
      loaded = true
      operatorName = s.user
      if let pm = presetMat { select(pm, s.defaultSpecRow(pm["uuid"]?.s ?? "")) }
    }
  }
  func select(_ m: ZCRow, _ sp: ZCRow?) {
    mat = m
    specUuid = sp?["uuid"]?.s ?? ""
    wh = ZCdefaultWh(s, m, sp, outbound: true, cells: s.stockCells())
    location = ZCarchiveLocation(s, m, sp) == "未填" ? "" : ZCarchiveLocation(s, m, sp)
    msg = ""
  }
  func submit(sc: [String:[String:[String:Double]]], cur: Double) {
    guard let m = mat else { msg = "请先选择物资"; return }
    guard let n = Double(qty), n.isFinite, n > 0 else { msg = "数量须大于 0"; return }
    guard !wh.isEmpty else { msg = "请选择仓库"; return }
    let op = operatorName.trimmingCharacters(in: .whitespaces)
    guard !op.isEmpty else { msg = "请填经手人"; return }
    if type == "TRANSFER" {
      guard !whTo.isEmpty, whTo != wh else { msg = "请选择不同的调入仓库"; return }
      guard n <= cur + 0.0005 else {
        msg = "库存不足：本仓现有 \(ZCfmtQ(cur))\(unit)"; return
      }
    }
    if type == "SCRAP" {
      guard disposeReason.trimmingCharacters(in: .whitespaces).isEmpty == false else {
        msg = "请填处置原因"; return
      }
      guard n <= cur + 0.0005 else {
        msg = "库存不足：本仓现有 \(ZCfmtQ(cur))\(unit)"; return
      }
    }
    s.addRecord(type: type, mat: m, whUuid: wh, qty: n, recipient: recipient,
                reason: type == "SCRAP" ? disposeReason : title,
                note: note, whToUuid: whTo, spec: spec, location: location,
                operatorName: op, ts: opDate.timeIntervalSince1970 * 1000)
    msg = "已提交，正在同步…"
    qty = ""; note = ""
    if type == "SCRAP" { disposeReason = "" }
  }
}

// 借还单聚合（工具/药品共用）：按 batch+物资+规格归组
struct ZCLoanGroup: Identifiable {
  var id: String
  var batch: String
  var matUuid: String
  var name: String
  var spec: String
  var unit: String
  var borrower: String = ""
  var unitName: String = ""
  var wh: String = ""
  var firstTs: Double = 0
  var lastReturnTs: Double = 0
  var outQty: Double = 0
  var returnQty: Double = 0
  var consumeQty: Double = 0
  var consumed = false
  var note: String = ""
  var purpose: String = ""
  var openDate: String = ""
  var mat: ZCRow? = nil
  var specRow: ZCRow? = nil
  var rows: [ZCRow] = []
  var remain: Double { outQty - returnQty - consumeQty }
}
@MainActor func ZCloanSearchHit(_ g: ZCLoanGroup, _ s: ZCStore, _ q: String) -> Bool {
  let query = q.trimmingCharacters(in: .whitespaces)
  if query.isEmpty { return true }
  let hay = [g.name, g.spec, g.borrower, g.unitName, s.whName(g.wh),
             ZCshortBatch(g.batch), g.note, g.purpose].joined(separator: " ")
  return hay.localizedCaseInsensitiveContains(query)
}
struct ZCLoanDetailView: View {
  var title: String
  var rows: [ZCRow]
  var body: some View {
    List {
      ForEach(Array(rows.sorted { ($0["ts"]?.n ?? 0) < ($1["ts"]?.n ?? 0) }.enumerated()),
              id: \.offset) { _, r in
        VStack(alignment: .leading, spacing: 3) {
          HStack {
            Text(ZCtypeName(r["type"]?.s ?? "")).font(.headline)
            Spacer()
            Text("\(ZCfmtQ(r["qty"]?.n ?? 0))\(r["materialUnit"]?.s ?? "")")
              .foregroundColor(Color.dmBlue)
          }
          Text([ZCfmtDate(r["ts"]?.n ?? 0), r["recipient"]?.s ?? "",
                r["recipientUnit"]?.s ?? "", r["operator"]?.s ?? "",
                r["reason"]?.s ?? "", r["note"]?.s ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · "))
            .font(.caption).foregroundColor(.secondary)
        }
      }
      if rows.isEmpty { Text("暂无明细").foregroundColor(.secondary) }
    }.navigationTitle(title)
  }
}
func ZCloanQtyCols(_ cols: [(String, Double, String)]) -> some View {
  HStack(spacing: 0) {
    ForEach(Array(cols.enumerated()), id: \.offset) { _, c in
      VStack(spacing: 2) {
        Text(c.0).font(.system(size: 12)).foregroundColor(.secondary)
        Text(ZCfmtQ(c.1) + c.2).font(.system(size: 15, weight: .semibold))
          .foregroundColor(Color.dmText)
      }.frame(maxWidth: .infinity)
    }
  }.padding(.vertical, 8).background(Color.dmLight).cornerRadius(10)
}

// 工具借还：借出登记 / 未归还 / 已归还 三段签
struct ZCToolCenterView: View {
  @EnvironmentObject var s: ZCStore
  var initialTab: Int = 0
  var presetMat: ZCRow? = nil
  @State var tab = 0
  @State var borrower = ""
  @State var borrowerUnit = ""
  @State var operatorName = ""
  @State var opDate = Date()
  @State var note = ""
  @State var items: [ZCPickItem] = []
  @State var pickSheet: ZCPickSheet? = nil
  @State var q = ""
  @State var msg = ""
  @State var groups: [ZCLoanGroup] = []
  @State var loaded = false
  var body: some View {
    let sc = s.specCells()
    VStack(spacing: 0) {
      ZCSegTabs(titles: ["借出登记", "未归还", "已归还"], sel: $tab)
        .padding(.horizontal, 12).padding(.top, 10)
      if tab == 0 {
        registerForm(sc: sc)
      } else {
        loanList(returned: tab == 2, sc: sc)
      }
    }.background(Color.dmBg)
    .navigationTitle("工具借还")
    .sheet(item: $pickSheet) { sh in
      Group {
        if sh == .picker {
          ZCMaterialPickerView(title: "添加工具", hideZeroStock: true) { m, sp in
            addItem(m, sp)
          }.environmentObject(s)
        } else {
          ZCImageSearchView { m, sp in addItem(m, sp) }.environmentObject(s)
        }
      }
    }
    .onAppear {
      if !loaded {
        loaded = true
        tab = initialTab
        operatorName = s.user
        if let pm = presetMat { addItem(pm, s.defaultSpecRow(pm["uuid"]?.s ?? "")) }
      }
      refreshGroups()
    }
    .onChange(of: s.dataVersion) { _ in refreshGroups() }
  }
  func registerForm(sc: [String:[String:[String:Double]]]) -> some View {
    Form {
      Section("批量说明") {
        Text("一次可添加多件工具，整单一起借出、共用同一单号；借出量不得超过该规格剩余可借，超借整单不提交。归还在「未归还」页办理。")
          .font(.system(size: 14)).foregroundColor(.secondary)
      }
      Section("借出信息") {
        TextField("借用人（必填）", text: $borrower)
        ZCHistoryChips(values: Array(s.recipientHistory.prefix(8)), text: $borrower)
        TextField("借用单位", text: $borrowerUnit)
        ZCHistoryChips(values: Array(s.recipientUnitHistory.prefix(6)), text: $borrowerUnit)
        TextField("经手人（必填）", text: $operatorName)
        ZCHistoryChips(values: Array(s.operatorHistory.prefix(8)), text: $operatorName)
        DatePicker("借出时间", selection: $opDate,
                   displayedComponents: [.date, .hourAndMinute])
        TextField("备注", text: $note)
      }
      Section("已选工具（\(items.count) 项）") {
        if items.isEmpty { Text("还没添加工具").foregroundColor(.secondary) }
        ForEach($items) { $item in
          ZCPickItemRow(item: $item, sc: sc) {
            items.removeAll { $0.id == item.id }
          }
        }
        HStack(spacing: 10) {
          Button { pickSheet = .picker } label: { ZCoutlineBtn("+ 添加工具") }
          Button { pickSheet = .imageSearch } label: { ZCoutlineBtn("📷 以图搜") }
        }.listRowInsets(EdgeInsets())
      }
      Section {
        Button { submit(sc: sc) } label: {
          ZCblueBtn("提交全部借出（\(items.count) 项）")
        }.buttonStyle(.plain).listRowInsets(EdgeInsets())
        .disabled(items.isEmpty)
        if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(.secondary) }
      }
    }
  }
  func loanList(returned: Bool, sc: [String:[String:[String:Double]]]) -> some View {
    let list = groups.filter {
      (returned ? $0.remain <= 0.0005 && $0.outQty > 0 : $0.remain > 0.0005)
        && ZCloanSearchHit($0, s, q)
    }
    return List {
      Section {
        HStack(spacing: 8) {
          Text("🔍")
          TextField("搜索物资/规格/借用人/单位/仓库/单号", text: $q)
            .autocapitalization(.none).disableAutocorrection(true)
        }
      }
      if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(.secondary) }
      ForEach(list) { g in
        VStack(alignment: .leading, spacing: 7) {
          HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
              Text(g.name + (g.spec.isEmpty ? "" : "（" + g.spec + "）"))
                .font(.headline).foregroundColor(Color.dmText)
              Text("仓库 \(s.whName(g.wh).isEmpty ? "-" : s.whName(g.wh))"
                   + " · 借用人 \(g.borrower.isEmpty ? "-" : g.borrower)"
                   + " · 单位 \(g.unitName.isEmpty ? "-" : g.unitName)"
                   + " · 单号 \(ZCshortBatch(g.batch))")
                .font(.caption).foregroundColor(.secondary)
              Text(returned
                   ? "借出 \(ZCfmtDate(g.firstTs)) · 最近归还 \(g.lastReturnTs > 0 ? ZCfmtDate(g.lastReturnTs) : "-")"
                   : "借出时间 \(ZCfmtDate(g.firstTs))")
                .font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            ZCbadge(returned ? "已归还" : "未归还",
                    returned ? Color.dmGreen : Color.dmRed)
          }
          ZCloanQtyCols([("借出", g.outQty, g.unit), ("已归还", g.returnQty, g.unit),
                         ("未还", max(0, g.remain), g.unit),
                         ("剩余可借", g.mat.map {
                           s.specAvailBorrow(g.matUuid,
                                             g.specRow?["uuid"]?.s ?? s.specKeyOf($0["spec"]?.s ?? ""),
                                             sc)
                         } ?? 0, g.unit)])
          HStack(spacing: 12) {
            if !returned {
              Button("归还全部") { returnQty(g, g.remain) }.buttonStyle(.bordered)
              NavigationLink("部分归还") {
                ZCPartialReturnView(title: "工具部分归还", name: g.name, spec: g.spec,
                                    unit: g.unit, remain: g.remain) { n in
                  returnQty(g, n)
                }
              }.font(.footnote)
            }
            NavigationLink("明细") {
              ZCLoanDetailView(title: "借还明细", rows: g.rows)
            }.font(.footnote)
          }
        }.padding(.vertical, 4)
      }
      if list.isEmpty {
        Text(returned ? "暂无已归还工具" : "暂无未还工具").foregroundColor(.secondary)
      }
    }
  }
  func addItem(_ m: ZCRow, _ sp: ZCRow?) {
    items.append(ZCPickItem(
      matUuid: m["uuid"]?.s ?? "", specUuid: sp?["uuid"]?.s ?? "",
      wh: ZCdefaultWh(s, m, sp, outbound: true, cells: s.stockCells())))
    msg = ""
  }
  func submit(sc: [String:[String:[String:Double]]]) {
    let who = borrower.trimmingCharacters(in: .whitespaces)
    let op = operatorName.trimmingCharacters(in: .whitespaces)
    guard !who.isEmpty else { msg = "请填借用人"; return }
    guard !op.isEmpty else { msg = "请填经手人"; return }
    guard !items.isEmpty else { msg = "先添加工具"; return }
    var need: [String:Double] = [:]
    for item in items {
      guard let m = s.materialsByUuid()[item.matUuid] else {
        msg = "有工具档案已删除，请移除该行"; return
      }
      guard item.qty > 0 else { msg = "「\(m["name"]?.s ?? "")」数量须大于 0"; return }
      guard !item.wh.isEmpty else { msg = "「\(m["name"]?.s ?? "")」请选择仓库"; return }
      let key = item.specUuid.isEmpty ? s.specKeyOf(m["spec"]?.s ?? "") : item.specUuid
      need[item.matUuid + "|" + key, default: 0] += item.qty
    }
    for (k, qty) in need {
      let parts = k.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
      guard parts.count == 2 else { continue }
      let avail = s.specAvailBorrow(parts[0], parts[1], sc)
      if qty > avail + 0.0005 {
        let m = s.materialsByUuid()[parts[0]]
        msg = "超过剩余可借：「\(m?["name"]?.s ?? "")」可借 \(ZCfmtQ(avail))\(m?["unit"]?.s ?? "")，整单未提交"
        return
      }
    }
    let batch = UUID().uuidString.lowercased()
    let drafts: [ZCRecordDraft] = items.compactMap { item in
      guard let m = s.materialsByUuid()[item.matUuid] else { return nil }
      return ZCRecordDraft(
        type: "TOOL_OUT", mat: m,
        spec: s.specRow(forKey: item.specUuid, matUuid: item.matUuid),
        whUuid: item.wh, qty: item.qty, recipient: who,
        recipientUnit: borrowerUnit, operatorName: op,
        reason: "工具借出", note: note, batch: batch,
        ts: opDate.timeIntervalSince1970 * 1000)
    }
    s.addRecords(drafts)
    msg = "已借出 \(drafts.count) 项（单号 \(ZCshortBatch(batch))），正在同步…"
    items = []; note = ""
  }
  func refreshGroups() {
    var map: [String:ZCLoanGroup] = [:]
    for r in s.recordsByTsAsc {
      let t = r["type"]?.s ?? ""
      guard t == "TOOL_OUT" || t == "TOOL_IN" else { continue }
      let batch = r["batchUuid"]?.s ?? ""
      let matUuid = r["materialUuid"]?.s ?? ""
      let k = batch + "|" + matUuid + "|" + s.resolveSpecKey(r)
      var g = map[k] ?? ZCLoanGroup(
        id: k, batch: batch, matUuid: matUuid,
        name: r["materialName"]?.s ?? "", spec: r["materialSpec"]?.s ?? "",
        unit: r["materialUnit"]?.s ?? "",
        mat: s.materialsByUuid()[matUuid],
        specRow: s.specRow(forKey: s.resolveSpecKey(r), matUuid: matUuid))
      g.rows.append(r)
      if t == "TOOL_OUT" {
        g.outQty += r["qty"]?.n ?? 0
        if g.firstTs == 0 { g.firstTs = r["ts"]?.n ?? 0 }
        if g.borrower.isEmpty { g.borrower = r["recipient"]?.s ?? "" }
        if g.unitName.isEmpty { g.unitName = r["recipientUnit"]?.s ?? "" }
        if g.wh.isEmpty { g.wh = r["whFromUuid"]?.s ?? "" }
        if g.note.isEmpty { g.note = r["note"]?.s ?? "" }
      } else {
        g.returnQty += r["qty"]?.n ?? 0
        g.lastReturnTs = max(g.lastReturnTs, r["ts"]?.n ?? 0)
      }
      map[k] = g
    }
    groups = map.values.sorted { $0.firstTs > $1.firstTs }
  }
  func returnQty(_ g: ZCLoanGroup, _ n: Double) {
    guard let m = g.mat else { msg = "物资档案不存在"; return }
    // 按最新台账重算未还（部分归还页停留期间可能已被别处归还，防超还）
    var out = 0.0, back = 0.0
    for r in s.records where (r["batchUuid"]?.s ?? "") == g.batch
        && (r["materialUuid"]?.s ?? "") == g.matUuid {
      if (r["type"]?.s ?? "") == "TOOL_OUT" { out += r["qty"]?.n ?? 0 }
      if (r["type"]?.s ?? "") == "TOOL_IN" { back += r["qty"]?.n ?? 0 }
    }
    let freshRemain = g.batch.isEmpty ? g.remain : out - back
    guard n > 0, n.isFinite, n <= freshRemain + 0.0005 else {
      msg = "归还数量不能超过最新未还量 \(ZCfmtQ(max(0, freshRemain)))\(g.unit)"; return
    }
    s.addRecord(type: "TOOL_IN", mat: m,
                whUuid: g.wh.isEmpty ? (m["defaultWarehouseUuid"]?.s ?? "") : g.wh,
                qty: n, recipient: g.borrower, reason: "工具归还", note: "",
                batch: g.batch, recipientUnit: g.unitName, spec: g.specRow)
    msg = "已归还 \(ZCfmtQ(n))\(g.unit)，正在同步…"
  }
}
struct ZCToolLoansView: View {
  var body: some View { ZCToolCenterView(initialTab: 1) }
}
struct ZCPartialReturnView: View {
  var title: String; var name: String; var spec: String; var unit: String; var remain: Double
  var onReturn: (Double) -> Void
  @State var qty = ""
  @State var msg = ""
  @Environment(\.dismiss) var dismiss
  var body: some View {
    Form {
      Text("\(name)\(spec.isEmpty ? "" : "（" + spec + "）") · 未还 \(ZCfmtQ(remain))\(unit)")
      TextField("归还数量", text: $qty).keyboardType(.decimalPad)
      Button("确认归还") {
        guard let n = Double(qty), n.isFinite, n > 0, n <= remain + 0.0005 else {
          msg = "数量须大于 0 且不超过未还量"; return
        }
        onReturn(n); dismiss()
      }
      if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(Color.dmRed) }
    }.navigationTitle(title)
  }
}

// 药品领用：领用登记 / 未归还 / 已归还·已消耗完 三段签
struct ZCMedicineView: View {
  @EnvironmentObject var s: ZCStore
  @State var tab = 0
  @State var borrower = ""
  @State var borrowerUnit = ""
  @State var purpose = ""
  @State var openDate = Date()
  @State var operatorName = ""
  @State var opDate = Date()
  @State var note = ""
  @State var items: [ZCPickItem] = []
  @State var pickSheet: ZCPickSheet? = nil
  @State var q = ""
  @State var msg = ""
  @State var groups: [ZCLoanGroup] = []
  @State var loaded = false
  var body: some View {
    let sc = s.specCells()
    VStack(spacing: 0) {
      ZCSegTabs(titles: ["领用登记", "未归还", "已归还"], sel: $tab)
        .padding(.horizontal, 12).padding(.top, 10)
      if tab == 0 {
        registerForm(sc: sc)
      } else {
        loanList(returned: tab == 2, sc: sc)
      }
    }.background(Color.dmBg)
    .navigationTitle("药品领用")
    .sheet(item: $pickSheet) { sh in
      Group {
        if sh == .picker {
          ZCMaterialPickerView(title: "添加药品", medOnly: true, hideZeroStock: true) { m, sp in
            addItem(m, sp)
          }.environmentObject(s)
        } else {
          ZCImageSearchView(medOnly: true) { m, sp in addItem(m, sp) }.environmentObject(s)
        }
      }
    }
    .onAppear {
      if !loaded { loaded = true; operatorName = s.user }
      refreshGroups()
    }
    .onChange(of: s.dataVersion) { _ in refreshGroups() }
  }
  func registerForm(sc: [String:[String:[String:Double]]]) -> some View {
    Form {
      Section("规则说明") {
        Text("药品领用扣库存；用剩的在「未归还」页归还加回库存，全部用完点「消耗完」结账（不加回）。一次可添加多种药品，整单一起提交、共用同一单号。")
          .font(.system(size: 14)).foregroundColor(.secondary)
      }
      Section("领用信息") {
        TextField("领用人（必填）", text: $borrower)
        ZCHistoryChips(values: Array(s.recipientHistory.prefix(8)), text: $borrower)
        TextField("领用单位", text: $borrowerUnit)
        ZCHistoryChips(values: Array(s.recipientUnitHistory.prefix(6)), text: $borrowerUnit)
        TextField("用途", text: $purpose)
        DatePicker("开封日期", selection: $openDate, displayedComponents: [.date])
        TextField("经手人（必填）", text: $operatorName)
        ZCHistoryChips(values: Array(s.operatorHistory.prefix(8)), text: $operatorName)
        DatePicker("领用时间", selection: $opDate,
                   displayedComponents: [.date, .hourAndMinute])
        TextField("备注", text: $note)
      }
      Section("已选药品（\(items.count) 项）") {
        if items.isEmpty { Text("还没添加药品（分类含药品/医药的物资）").foregroundColor(.secondary) }
        ForEach($items) { $item in
          ZCPickItemRow(item: $item, sc: sc) {
            items.removeAll { $0.id == item.id }
          }
        }
        HStack(spacing: 10) {
          Button { pickSheet = .picker } label: { ZCoutlineBtn("+ 添加药品") }
          Button { pickSheet = .imageSearch } label: { ZCoutlineBtn("📷 以图搜") }
        }.listRowInsets(EdgeInsets())
      }
      Section {
        Button { submit(sc: sc) } label: {
          ZCblueBtn("提交全部领用（\(items.count) 项）")
        }.buttonStyle(.plain).listRowInsets(EdgeInsets())
        .disabled(items.isEmpty)
        if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(.secondary) }
      }
    }
  }
  func loanList(returned: Bool, sc: [String:[String:[String:Double]]]) -> some View {
    let list = groups.filter { g in
      let done = g.consumed || g.remain <= 0.0005
      return (returned ? done && g.outQty > 0 : !done && g.remain > 0.0005)
        && ZCloanSearchHit(g, s, q)
    }
    return List {
      Section {
        HStack(spacing: 8) {
          Text("🔍")
          TextField("搜索药品/规格/领用人/单位/仓库/单号", text: $q)
            .autocapitalization(.none).disableAutocorrection(true)
        }
      }
      if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(.secondary) }
      ForEach(list) { g in
        VStack(alignment: .leading, spacing: 7) {
          HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
              Text(g.name + (g.spec.isEmpty ? "" : "（" + g.spec + "）")
                   + (g.name.contains("【药品】") ? "" : "【药品】"))
                .font(.headline).foregroundColor(Color.dmText)
              Text("仓库 \(s.whName(g.wh).isEmpty ? "-" : s.whName(g.wh))"
                   + " · 领用人 \(g.borrower.isEmpty ? "-" : g.borrower)"
                   + " · 单位 \(g.unitName.isEmpty ? "-" : g.unitName)"
                   + " · 单号 \(ZCshortBatch(g.batch))")
                .font(.caption).foregroundColor(.secondary)
              Text("领用 \(ZCfmtDate(g.firstTs))"
                   + (g.openDate.isEmpty ? "" : " · 开封 \(g.openDate)")
                   + (g.purpose.isEmpty ? "" : " · 用途 \(g.purpose)"))
                .font(.caption).foregroundColor(.secondary)
              if !g.note.isEmpty {
                Text("备注 \(g.note)").font(.caption).foregroundColor(.secondary)
              }
            }
            Spacer()
            ZCbadge(returned ? (g.consumed ? "已消耗完" : "已归还") : "未归还",
                    returned ? Color.dmGreen : Color.dmRed)
          }
          if returned {
            ZCloanQtyCols([("已领用", g.outQty, g.unit), ("已归还", g.returnQty, g.unit),
                           ("消耗", g.consumeQty, g.unit),
                           ("当前库存", g.mat.map {
                             s.specTotal(g.matUuid,
                                         g.specRow?["uuid"]?.s ?? s.specKeyOf($0["spec"]?.s ?? ""),
                                         sc)
                           } ?? 0, g.unit)])
          } else {
            ZCloanQtyCols([("已领用", g.outQty, g.unit), ("已归还", g.returnQty, g.unit),
                           ("未还", max(0, g.remain), g.unit),
                           ("当前库存", g.mat.map {
                             s.specTotal(g.matUuid,
                                         g.specRow?["uuid"]?.s ?? s.specKeyOf($0["spec"]?.s ?? ""),
                                         sc)
                           } ?? 0, g.unit)])
          }
          HStack(spacing: 12) {
            if !returned {
              Button("归还全部") { returnQty(g, g.remain) }.buttonStyle(.bordered)
              NavigationLink("部分归还") {
                ZCPartialReturnView(title: "药品部分归还", name: g.name, spec: g.spec,
                                    unit: g.unit, remain: g.remain) { n in
                  returnQty(g, n)
                }
              }.font(.footnote)
              Button("消耗完") {
                DMExport.confirm(title: "确认消耗完？",
                  message: "确认这 \(ZCfmtQ(g.remain))\(g.unit) 已全部用完？归还 0，消耗 = 领用 − 已归还，不加回库存，领用单结账。",
                  onYes: { consumeAll(g) }) { msg = $0 }
              }
                .font(.footnote).foregroundColor(Color.dmOrange)
            }
            NavigationLink("明细") {
              ZCLoanDetailView(title: "药品明细", rows: g.rows)
            }.font(.footnote)
          }
        }.padding(.vertical, 4)
      }
      if list.isEmpty {
        Text(returned ? "暂无已归还/已消耗完药品" : "暂无未还药品")
          .foregroundColor(.secondary)
      }
    }
  }
  func addItem(_ m: ZCRow, _ sp: ZCRow?) {
    items.append(ZCPickItem(
      matUuid: m["uuid"]?.s ?? "", specUuid: sp?["uuid"]?.s ?? "",
      wh: ZCdefaultWh(s, m, sp, outbound: true, cells: s.stockCells())))
    msg = ""
  }
  func submit(sc: [String:[String:[String:Double]]]) {
    let who = borrower.trimmingCharacters(in: .whitespaces)
    let op = operatorName.trimmingCharacters(in: .whitespaces)
    guard !who.isEmpty else { msg = "请填领用人"; return }
    guard !op.isEmpty else { msg = "请填经手人"; return }
    guard !items.isEmpty else { msg = "先添加药品"; return }
    var need: [String:Double] = [:]
    for item in items {
      guard let m = s.materialsByUuid()[item.matUuid] else {
        msg = "有药品档案已删除，请移除该行"; return
      }
      guard item.qty > 0 else { msg = "「\(m["name"]?.s ?? "")」数量须大于 0"; return }
      guard !item.wh.isEmpty else { msg = "「\(m["name"]?.s ?? "")」请选择仓库"; return }
      let key = item.specUuid.isEmpty ? s.specKeyOf(m["spec"]?.s ?? "") : item.specUuid
      need[item.matUuid + "|" + key + "|" + item.wh, default: 0] += item.qty
    }
    for (k, qty) in need {
      let parts = k.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
      guard parts.count == 3 else { continue }
      let cur = s.specAt(parts[0], parts[1], parts[2], sc)
      if qty > cur + 0.0005 {
        let m = s.materialsByUuid()[parts[0]]
        msg = "库存不足：「\(m?["name"]?.s ?? "")」在 \(s.whName(parts[2])) 现有 \(ZCfmtQ(cur))\(m?["unit"]?.s ?? "")，整单未提交"
        return
      }
    }
    let batch = UUID().uuidString.lowercased()
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
    let openText = f.string(from: openDate)
    let tagNote = "【药品领用#\(batch)】"
      + (purpose.isEmpty ? "" : "用途：\(purpose)；")
      + "开封日期：\(openText)"
      + (note.isEmpty ? "" : "；" + note)
    let drafts: [ZCRecordDraft] = items.compactMap { item in
      guard let m = s.materialsByUuid()[item.matUuid] else { return nil }
      return ZCRecordDraft(
        type: "OUT", mat: m,
        spec: s.specRow(forKey: item.specUuid, matUuid: item.matUuid),
        whUuid: item.wh, qty: item.qty, recipient: who,
        recipientUnit: borrowerUnit, operatorName: op,
        reason: "药品领用", note: tagNote, batch: batch,
        ts: opDate.timeIntervalSince1970 * 1000,
        extra: ["purpose": .str(purpose), "openDate": .str(openText)])
    }
    s.addRecords(drafts)
    msg = "已领用 \(drafts.count) 项（单号 \(ZCshortBatch(batch))），正在同步…"
    items = []; note = ""
  }
  func refreshGroups() {
    var map: [String:ZCLoanGroup] = [:]
    for r in s.recordsByTsAsc where s.isMedRecord(r) {
      let noteText = r["note"]?.s ?? ""
      var batch = r["batchUuid"]?.s ?? ""
      if batch.isEmpty, let h = noteText.firstIndex(of: "#"),
         let e = noteText.firstIndex(of: "】"), h < e {
        batch = String(noteText[noteText.index(after: h)..<e])
      }
      let matUuid = r["materialUuid"]?.s ?? ""
      let k = batch + "|" + matUuid + "|" + s.resolveSpecKey(r)
      var g = map[k] ?? ZCLoanGroup(
        id: k, batch: batch, matUuid: matUuid,
        name: r["materialName"]?.s ?? "", spec: r["materialSpec"]?.s ?? "",
        unit: r["materialUnit"]?.s ?? "",
        mat: s.materialsByUuid()[matUuid],
        specRow: s.specRow(forKey: s.resolveSpecKey(r), matUuid: matUuid))
      g.rows.append(r)
      if noteText.hasPrefix("【药品消耗#") {
        g.consumed = true
        // 消耗量 = 领用 − 已归还（结账时 remain）；旧数据 note 里亦有记载，口径一致
        g.consumeQty = max(0, g.outQty - g.returnQty)
        g.lastReturnTs = max(g.lastReturnTs, r["ts"]?.n ?? 0)
      } else if (r["type"]?.s ?? "") == "OUT" {
        g.outQty += r["qty"]?.n ?? 0
        if g.firstTs == 0 { g.firstTs = r["ts"]?.n ?? 0 }
        if g.borrower.isEmpty { g.borrower = r["recipient"]?.s ?? "" }
        if g.unitName.isEmpty { g.unitName = r["recipientUnit"]?.s ?? "" }
        if g.wh.isEmpty { g.wh = r["whFromUuid"]?.s ?? "" }
        if g.purpose.isEmpty { g.purpose = r["purpose"]?.s ?? "" }
        if g.openDate.isEmpty { g.openDate = r["openDate"]?.s ?? "" }
        if g.note.isEmpty {
          // 备注去掉领用标记与用途/开封段，只留用户备注；用途/开封无附加字段时从备注解析（旧数据）
          var t = noteText
          if let e = t.firstIndex(of: "】") { t = String(t[t.index(after: e)...]) }
          var rest: [String] = []
          for seg in t.split(separator: "；").map(String.init) {
            if seg.hasPrefix("用途：") {
              if g.purpose.isEmpty { g.purpose = String(seg.dropFirst(3)) }
            } else if seg.hasPrefix("开封日期：") {
              if g.openDate.isEmpty { g.openDate = String(seg.dropFirst(5)) }
            } else if !seg.isEmpty { rest.append(seg) }
          }
          g.note = rest.joined(separator: "；")
        }
      } else {
        g.returnQty += r["qty"]?.n ?? 0
        g.lastReturnTs = max(g.lastReturnTs, r["ts"]?.n ?? 0)
        if g.wh.isEmpty { g.wh = r["whToUuid"]?.s ?? "" }
      }
      map[k] = g
    }
    groups = map.values.sorted { $0.firstTs > $1.firstTs }
  }
  func freshRemain(_ g: ZCLoanGroup) -> Double {
    var out = 0.0, back = 0.0
    for r in s.records where s.isMedRecord(r)
        && (r["materialUuid"]?.s ?? "") == g.matUuid
        && ((r["batchUuid"]?.s ?? "") == g.batch
            || (r["note"]?.s ?? "").contains("#\(g.batch)】")) {
      if (r["note"]?.s ?? "").hasPrefix("【药品消耗#") { return 0 }
      if (r["type"]?.s ?? "") == "OUT" { out += r["qty"]?.n ?? 0 }
      else { back += r["qty"]?.n ?? 0 }
    }
    return g.batch.isEmpty ? g.remain : out - back
  }
  func returnQty(_ g: ZCLoanGroup, _ n: Double) {
    guard let m = g.mat else { msg = "物资档案不存在"; return }
    let remain = freshRemain(g)
    guard n > 0, n.isFinite, n <= remain + 0.0005 else {
      msg = "归还数量不能超过最新未还量 \(ZCfmtQ(max(0, remain)))\(g.unit)"; return
    }
    s.addRecord(type: "IN", mat: m,
                whUuid: g.wh.isEmpty ? (m["defaultWarehouseUuid"]?.s ?? "") : g.wh,
                qty: n, recipient: g.borrower, reason: "药品归还",
                note: "【药品归还#\(g.batch)】", batch: g.batch,
                recipientUnit: g.unitName, spec: g.specRow)
    msg = "已归还 \(ZCfmtQ(n))\(g.unit)，正在同步…"
  }
  func consumeAll(_ g: ZCLoanGroup) {
    guard let m = g.mat else { msg = "物资档案不存在"; return }
    let remain = freshRemain(g)
    guard remain > 0.0005 else { msg = "该单最新未还量为 0，无需消耗结账"; return }
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
    let noteText = "【药品消耗#\(g.batch)】已用完；消耗 \(ZCfmtQ(remain))\(g.unit)；开封日期：\(g.openDate.isEmpty ? f.string(from: Date()) : g.openDate)"
    s.addRecord(type: "IN", mat: m,
                whUuid: g.wh.isEmpty ? (m["defaultWarehouseUuid"]?.s ?? "") : g.wh,
                qty: 0, recipient: g.borrower, reason: "药品消耗",
                note: noteText, batch: g.batch,
                recipientUnit: g.unitName, spec: g.specRow)
    msg = "已结账：消耗 \(ZCfmtQ(remain))\(g.unit)，未加回库存"
  }
}

struct ZCIntakeView: View {
  @EnvironmentObject var s: ZCStore
  @State var list: [ZCRow] = []
  @State var msg = "点刷新拉取云端待入库单"
  @State var busy = false
  var body: some View {
    List {
      Button(busy ? "拉取中…" : "刷新待入库") { Task { await refresh() } }.disabled(busy)
      Text(msg).font(.footnote).foregroundColor(.secondary)
      ForEach(Array(list.enumerated()), id: \.offset) { _, d in
        NavigationLink(destination: ZCIntakeDetailView(doc: d)) {
          VStack(alignment: .leading) {
            Text("\(d["supplier"]?.s ?? "未填供应商") · \(d["billNo"]?.s ?? "")").font(.headline)
            Text("\((d["items"]?.a ?? []).count) 项 · \(ZCfmtDate(d["ts"]?.n ?? 0))").font(.caption).foregroundColor(.secondary)
          }
        }
      }
    }.navigationTitle("云端待入库 (\(list.count))")
    .task { await refresh() }
  }
  func refresh() async {
    busy = true; defer { busy = false }
    if let j = await s.cloudGet("/api/intake?status=pending&limit=50") {
      list = (j.o["data"]?.o["list"]?.a ?? []).map { $0.o }
      msg = list.isEmpty ? "暂无待入库单" : "点单据核对后确认入库"
    } else { msg = "拉取失败，请检查登录/网络" }
  }
}

struct ZCIntakeDetailView: View {
  @EnvironmentObject var s: ZCStore
  var doc: ZCRow
  @State var wh = ""
  @State var msg = ""
  @State var busy = false
  @State var done = false
  @Environment(\.dismiss) var dismiss
  var items: [ZCRow] { (doc["items"]?.a ?? []).map { $0.o } }
  var body: some View {
    Form {
      Section("单据") {
        Text("供应商：\(doc["supplier"]?.s ?? "")")
        Text("单号：\(doc["billNo"]?.s ?? "")  日期：\(doc["billDate"]?.s ?? "")")
      }
      Section("明细 (\(items.count))") {
        ForEach(Array(items.enumerated()), id: \.offset) { _, it in
          HStack {
            VStack(alignment: .leading) {
              Text(it["name"]?.s ?? "").font(.headline)
              Text(it["spec"]?.s ?? "").font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            Text("\(ZCfmtQ(it["qty"]?.n ?? 0))\(it["unit"]?.s ?? "")")
          }
        }
      }
      Section("确认") {
        Picker("入库仓库", selection: $wh) {
          Text("请选择").tag("")
          ForEach(Array(s.warehouses.enumerated()), id: \.offset) { _, w in Text(w["name"]?.s ?? "").tag(w["uuid"]?.s ?? "") }
        }
        Button(done ? "已入库（防重复，已锁定）" : "确认入库") { Task { await confirm() } }
          .disabled(wh.isEmpty || busy || done)
        Button("关掉这张单（忽略）", role: .destructive) { Task { await ack("ignored") } }
          .disabled(busy || done)
        if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(.secondary) }
      }
    }.navigationTitle("核对入库")
  }
  func confirm() async {
    guard !busy, !done else { return }
    busy = true; defer { busy = false }
    let batch = UUID().uuidString.lowercased()
    var drafts: [ZCRecordDraft] = []
    for it in items {
      let n = it["qty"]?.n ?? 0
      guard n > 0, n.isFinite else { continue }
      let name = it["name"]?.s ?? "", spec = it["spec"]?.s ?? ""
      let mat = s.materials.first { ($0["name"]?.s ?? "") == name && ($0["spec"]?.s ?? "") == spec }
        ?? s.createMaterial(name: name, spec: spec, unit: it["unit"]?.s ?? "", whUuid: wh)
      drafts.append(ZCRecordDraft(
        type: "IN", mat: mat,
        spec: s.specRows(mat["uuid"]?.s ?? "").first {
          ($0["spec"]?.s ?? $0["name"]?.s ?? "") == spec
        } ?? s.defaultSpecRow(mat["uuid"]?.s ?? ""),
        whUuid: wh, qty: n, reason: "云端待入库",
        note: "送货单 \(doc["billNo"]?.s ?? "") \(doc["supplier"]?.s ?? "")", batch: batch))
    }
    guard !drafts.isEmpty else { msg = "明细数量都为空，未入库"; return }
    s.addRecords(drafts)
    done = true  // 已入账即锁定，防连点/回执失败后重确认重复入库
    msg = "已入库 \(drafts.count) 项，正在同步…"
    await ack("done")
  }
  func ack(_ status: String) async {
    let id = doc["id"]?.s ?? ""
    if id.isEmpty { dismiss(); return }
    let ok = await s.cloudPost("/api/intake/\(id)/ack", .obj(["status": .str(status)]))
    if ok {
      msg += " 回执成功"
      dismiss()
    } else {
      // 回执失败不关页：让用户看见；已入库的 done 锁定防重复确认
      msg += " 回执失败（本机已入账不要重复确认；请返回列表刷新核对该单状态）"
    }
  }
}

struct ZCExportView: View {
  @EnvironmentObject var s: ZCStore
  @State var unlocked = false
  @State var shareURL: URL? = nil
  @State var msg = ""
  var body: some View {
    Form {
      if !unlocked {
        ZCOpPasswordSection(buttonTitle: "验证") { unlocked = true; msg = "" }
      } else {
        Button("导出库存 CSV") { exportStock() }
        Button("导出台账 CSV") { exportLedger() }
      }
      if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(.secondary) }
    }.navigationTitle("导出 CSV")
  }
  func csv(_ rows: [[String]]) -> String {
    rows.map { $0.map { v in
      var t = v
      if let f = t.first, "=+-@".contains(f) { t = "'" + t }
      return (t.contains(",") || t.contains("\"") || t.contains("\n")) ? "\"" + t.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : t
    }.joined(separator: ",") }.joined(separator: "\r\n")
  }
  func write(_ name: String, _ text: String) {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    let ext = (name as NSString).pathExtension.lowercased()
    let bom = ["csv", "tsv", "txt"].contains(ext) ? "\u{FEFF}" : ""
    try? (bom + text).write(to: url, atomically: true, encoding: .utf8)
    DMExport.deliver(url) { msg = $0 }
  }
  func exportStock() {
    let sc = s.specCells()
    let cells = s.stockCells()
    var rows = [["物资","规格","单位","分类","仓库","位置","库存","预警值","预警状态"]]
    for m in s.materials.sorted(by: { ($0["name"]?.s ?? "") < ($1["name"]?.s ?? "") }) {
      let uuid = m["uuid"]?.s ?? ""
      let specRows = s.specRows(uuid)
      if specRows.isEmpty {
        let stock = s.totalStock(uuid, cells: cells)
        let warn = m["warnQty"]?.n ?? 0
        rows.append([m["name"]?.s ?? "", m["spec"]?.s ?? "", m["unit"]?.s ?? "", m["category"]?.s ?? "",
                     s.whName(m["defaultWarehouseUuid"]?.s ?? ""), m["location"]?.s ?? "",
                     ZCfmtQ(stock), ZCfmtQ(warn), warn > 0 && stock <= warn ? "⚠ 库存预警" : "正常"])
      } else {
        for sp in specRows {
          let stock = s.specTotal(uuid, sp["uuid"]?.s ?? "", sc)
          let warn = sp["warnQty"]?.n ?? sp["warn"]?.n ?? 0
          let whUuid = (sp["warehouseUuid"]?.s ?? "").isEmpty
            ? (m["defaultWarehouseUuid"]?.s ?? "") : (sp["warehouseUuid"]?.s ?? "")
          rows.append([m["name"]?.s ?? "", sp["spec"]?.s ?? "",
                       (sp["unit"]?.s ?? "").isEmpty ? (m["unit"]?.s ?? "") : (sp["unit"]?.s ?? ""),
                       m["category"]?.s ?? "", s.whName(whUuid), sp["location"]?.s ?? "",
                       ZCfmtQ(stock), ZCfmtQ(warn), warn > 0 && stock <= warn ? "⚠ 库存预警" : "正常"])
        }
      }
    }
    write("stock.csv", csv(rows)); msg = "已生成库存 CSV"
  }
  func exportLedger() {
    var rows = [["类型","物资","规格","单位","数量","领用人","经手人","事由","备注","时间"]]
    for r in s.records.sorted(by: { ($0["ts"]?.n ?? 0) > ($1["ts"]?.n ?? 0) }) {
      rows.append([ZCtypeName(r["type"]?.s ?? ""), r["materialName"]?.s ?? "", r["materialSpec"]?.s ?? "",
                   r["materialUnit"]?.s ?? "", ZCfmtQ(r["qty"]?.n ?? 0), r["recipient"]?.s ?? "",
                   r["operator"]?.s ?? "", r["reason"]?.s ?? "", r["note"]?.s ?? "", ZCfmtDate(r["ts"]?.n ?? 0)])
    }
    write("ledger.csv", csv(rows)); msg = "已生成台账 CSV"
  }
}

extension URL: Identifiable { public var id: String { absoluteString } }
struct ZCShareSheet: UIViewControllerRepresentable {
  var url: URL
  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: [url], applicationActivities: nil)
  }
  func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// ---------- 备忘录（与安卓/网页 memos 同步集合一致，删除走墓碑） ----------
func ZCmemoPlain(_ html: String) -> String {
  var t = html.replacingOccurrences(of: "(?i)<br[^>]*>", with: "\n", options: .regularExpression)
  t = t.replacingOccurrences(of: "(?i)</(p|div|li|h[1-6])>", with: "\n", options: .regularExpression)
  t = t.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
  for (a,b) in [("&nbsp;"," "),("&lt;","<"),("&gt;",">"),("&quot;","\""),("&#39;","'"),("&amp;","&")] {
    t = t.replacingOccurrences(of: a, with: b)
  }
  return t.trimmingCharacters(in: .whitespacesAndNewlines)
}
func ZCmemoHtml(_ plain: String, keepImgsFrom old: String) -> String {
  var esc = plain.replacingOccurrences(of: "&", with: "&amp;")
    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
  esc = esc.replacingOccurrences(of: "\n", with: "<br>")
  // 原备忘里的内嵌图片原样保留（仅 data:image，与网页净化口径一致）
  if let re = try? NSRegularExpression(pattern: "<img[^>]+src=\"(data:image/[^\"]+)\"[^>]*>", options: .caseInsensitive) {
    let ns = old as NSString
    for m in re.matches(in: old, range: NSRange(location: 0, length: ns.length)) {
      esc += "<img src=\"" + ns.substring(with: m.range(at: 1)) + "\" style=\"max-width:100%;border-radius:8px;display:block;margin:6px 0\">"
    }
  }
  return esc
}

struct ZCMemoListView: View {
  @EnvironmentObject var s: ZCStore
  var body: some View {
    List {
      NavigationLink("➕ 新增备忘") { ZCMemoEditView(memo: nil) }
      ForEach(Array(s.memos.enumerated()), id: \.offset) { _, m in
        NavigationLink(destination: ZCMemoEditView(memo: m)) {
          VStack(alignment: .leading, spacing: 2) {
            Text((m["content"]?.s ?? "").localizedCaseInsensitiveContains("<img") ? "📷 " + ZCmemoPlain(m["content"]?.s ?? "") : ZCmemoPlain(m["content"]?.s ?? ""))
              .lineLimit(2)
            Text("更新于 " + ZCfmtDate(m["updatedAt"]?.n ?? m["updated"]?.n ?? 0))
              .font(.caption).foregroundColor(.secondary)
          }
        }
      }
      if s.memos.isEmpty { Text("还没有备忘").foregroundColor(.secondary) }
    }.navigationTitle("备忘录 (\(s.memos.count))")
    .refreshable { await s.syncMerge() }
  }
}

struct ZCMemoEditView: View {
  @EnvironmentObject var s: ZCStore
  var memo: ZCRow?
  @State var text = ""
  @State var msg = ""
  @State var loaded = false
  @Environment(\.dismiss) var dismiss
  var body: some View {
    Form {
      Section("内容") {
        TextEditor(text: $text).frame(minHeight: 200)
        if (memo?["content"]?.s ?? "").localizedCaseInsensitiveContains("<img") {
          Text("含图片，保存时图片原样保留").font(.caption).foregroundColor(.secondary)
        }
      }
      Button("保存") {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { msg = "内容不能为空"; return }
        s.saveMemo(uuid: memo?["uuid"]?.s, content: ZCmemoHtml(text, keepImgsFrom: memo?["content"]?.s ?? ""))
        dismiss()
      }
      if memo != nil {
        Section("删除（需操作密码，整行存本机回收站可恢复）") {
          ZCOpPasswordSection(buttonTitle: "删除备忘", destructive: true) {
            s.deleteMemo(uuid: memo?["uuid"]?.s ?? "")
            dismiss()
          }
        }
      }
      if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(.red) }
    }.navigationTitle(memo == nil ? "新增备忘" : "编辑备忘")
    .onAppear { if !loaded { loaded = true; text = ZCmemoPlain(memo?["content"]?.s ?? "") } }
  }
}

// ---------- 用户管理（仅管理员，云端账号 /api/users*，与安卓一致） ----------
let ZCPERMS: [(String,String)] = [("biz","业务办理"),("take","库存盘点"),("tool","工具借还"),
  ("ledger","台账查询"),("material","物资主数据"),("data","数据管理"),("catalog","同步物资档案到搜索站")]

struct ZCUserAdminView: View {
  @EnvironmentObject var s: ZCStore
  @State var users: [ZCRow] = []
  @State var msg = "正在从云端读取账号…"
  var body: some View {
    List {
      Section {
        Text("权限校验在服务端执行：本页只展示与提交权限设置，是否放行以服务端校验为准，本机不做权限判定、不假装已校验。")
          .font(.footnote).foregroundColor(.secondary)
      }
      if s.role != "admin" {
        Text("仅管理员可管理用户（管理员身份由服务端校验）").foregroundColor(.secondary)
      } else {
        NavigationLink("➕ 新增用户") { ZCUserEditView(user: nil, reload: { Task { await load() } }) }
        Button("🔄 刷新账号列表") { Task { await load() } }
        if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(.secondary) }
        ForEach(Array(users.enumerated()), id: \.offset) { _, u in
          VStack(alignment: .leading, spacing: 4) {
            Text((u["role"]?.s == "admin" ? "👑 " : u["pending"] == .bool(true) ? "⏳ " : u["active"] == .bool(false) ? "🚫 " : "👤 ")
                 + (u["username"]?.s ?? "")
                 + (u["role"]?.s == "admin" ? "（管理员·唯一）" : u["pending"] == .bool(true) ? " · 待授权" : u["active"] == .bool(false) ? " · 已停用" : "")
                 + (u["canEditTime"] == .bool(true) && u["role"]?.s != "admin" ? " · 可改时间" : "")).font(.headline)
            Text(u["role"]?.s == "admin" ? "全部权限" :
                 ZCPERMS.filter { p in (u["perms"]?.a ?? []).contains { $0.s == p.0 } }.map { $0.1 }.joined(separator: "、"))
              .font(.caption).foregroundColor(.secondary)
            if u["role"]?.s != "admin" {
              HStack(spacing: 10) {
                if u["pending"] == .bool(true) {
                  Button("✅ 授权") { Task { await act("/api/users/update", .obj(["u": .str(u["username"]?.s ?? ""), "active": .bool(true), "pending": .bool(false)])) } }
                }
                NavigationLink("✏️ 编辑") { ZCUserEditView(user: u, reload: { Task { await load() } }) }
                if u["pending"] != .bool(true) {
                  Button(u["active"] == .bool(false) ? "✅ 启用" : "🚫 封禁") {
                    Task { await act("/api/users/update", .obj(["u": .str(u["username"]?.s ?? ""), "active": .bool(u["active"] == .bool(false))])) }
                  }
                }
                NavigationLink("🗑 删除") { ZCUserDeleteView(name: u["username"]?.s ?? "", reload: { Task { await load() } }) }
              }.font(.footnote)
            } else {
              NavigationLink("🗝 改管理员密码") { ZCResetPwView(name: "admin") }
            }
          }
        }
      }
    }.navigationTitle("用户管理")
    .task { await load() }
  }
  func load() async {
    guard s.role == "admin" else { return }
    if let j = await s.cloudGet("/api/users") {
      users = (j.o["data"]?.o["users"]?.a ?? []).map { $0.o }
      msg = users.isEmpty ? "云端暂无账号" : ""
    } else { msg = "账号列表加载失败" }
  }
  func act(_ path: String, _ body: ZCJSONValue) async {
    let (ok, m) = await s.cloudPost2(path, body)
    msg = ok ? "已保存到云端" : "失败：" + m
    await load()
  }
}

struct ZCUserEditView: View {
  @EnvironmentObject var s: ZCStore
  var user: ZCRow?
  var reload: () -> Void
  @State var name = ""
  @State var pw = ""
  @State var perms: Set<String> = []
  @State var canEditTime = false
  @State var msg = ""
  @Environment(\.dismiss) var dismiss
  var editing: Bool { user != nil }
  var body: some View {
    Form {
      if editing { HStack { Text("用户名"); Spacer(); Text(name) } }
      else { TextField("用户名", text: $name).autocapitalization(.none) }
      SecureField(editing ? "新密码（留空不改）" : "初始密码（至少4位）", text: $pw)
      Section("权限（保存到服务端，校验在服务端执行）") {
        ForEach(ZCPERMS, id: \.0) { p in
          Toggle(p.1, isOn: Binding(get: { perms.contains(p.0) },
            set: { if $0 { perms.insert(p.0) } else { perms.remove(p.0) } }))
        }
        Toggle("允许修改台账记录上的时间", isOn: $canEditTime)
      }
      if editing {
        NavigationLink("🗝 重置密码") { ZCResetPwView(name: name) }
      }
      Button("保存到云端") { Task { await save() } }
      if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(.red) }
    }.navigationTitle(editing ? "编辑用户" : "新增用户")
    .onAppear {
      if name.isEmpty, let u = user {
        name = u["username"]?.s ?? ""
        perms = Set((u["perms"]?.a ?? []).map { $0.s })
        canEditTime = u["canEditTime"] == .bool(true)
      }
    }
  }
  func save() async {
    let n = name.trimmingCharacters(in: .whitespaces)
    guard !n.isEmpty else { msg = "请输入用户名"; return }
    if !editing && pw.count < 4 { msg = "密码至少 4 位"; return }
    let permArr = ZCJSONValue.arr(ZCPERMS.filter { perms.contains($0.0) }.map { .str($0.0) })
    let (ok, m): (Bool, String)
    if editing {
      (ok, m) = await s.cloudPost2("/api/users/update", .obj([
        "u": .str(n), "perms": permArr, "canEditTime": .bool(canEditTime),
        "newPass": .str(pw.isEmpty ? "" : s.hashPw(n, pw))]))
    } else {
      (ok, m) = await s.cloudPost2("/api/users/create", .obj([
        "u": .str(n), "p": .str(s.hashPw(n, pw)), "perms": permArr, "canEditTime": .bool(canEditTime)]))
    }
    if ok { reload(); dismiss() } else { msg = "失败：" + m }
  }
}

struct ZCResetPwView: View {
  @EnvironmentObject var s: ZCStore
  var name: String
  @State var pw = ""
  @State var msg = ""
  @Environment(\.dismiss) var dismiss
  var body: some View {
    Form {
      SecureField("新密码（至少4位）", text: $pw)
      Button("确认重置") {
        guard pw.count >= 4 else { msg = "密码至少 4 位"; return }
        Task {
          let (ok, m) = await s.cloudPost2("/api/users/update",
            .obj(["u": .str(name), "newPass": .str(s.hashPw(name, pw))]))
          if ok { dismiss() } else { msg = "失败：" + m }
        }
      }
      if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(.red) }
    }.navigationTitle("重置密码 · " + name)
  }
}

struct ZCUserDeleteView: View {
  @EnvironmentObject var s: ZCStore
  var name: String
  var reload: () -> Void
  @State var msg = ""
  @Environment(\.dismiss) var dismiss
  var body: some View {
    Form {
      Text("删除后该账号在任何设备都无法登录（云端账号，全局生效）。业务数据不受影响。")
        .font(.footnote).foregroundColor(.secondary)
      ZCOpPasswordSection(buttonTitle: "删除账号「\(name)」", destructive: true) {
        Task {
          let (ok, m) = await s.cloudPost2("/api/users/delete", .obj(["u": .str(name)]))
          if ok { reload(); dismiss() } else { msg = "失败：" + m }
        }
      }
      if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(.red) }
    }.navigationTitle("删除用户")
  }
}

// ---------- 领用人历史补全（台账 recipient 去重，点选填入） ----------
struct ZCRecipientHistory: View {
  @EnvironmentObject var s: ZCStore
  @Binding var text: String
  var body: some View {
    let list = Array(s.recipientHistory
      .filter { text.isEmpty || $0.localizedCaseInsensitiveContains(text) }
      .filter { $0 != text }.prefix(8))
    if !list.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        Text("历史领用人（点选）").font(.caption).foregroundColor(.secondary)
        ForEach(list, id: \.self) { name in
          Button(name) { text = name }.font(.footnote).foregroundColor(Color.dmBlue)
        }
      }
    }
  }
}


struct ZCWarehouseDetail: View {
  @EnvironmentObject var s: ZCStore
  var wh: ZCRow
  var body: some View {
    let cells = s.stockCells()
    let wid = wh["uuid"]?.s ?? ""
    let lowIds = Set(s.lowStockSpecs(s.specCells()).map { $0.mat["uuid"]?.s ?? "" })
    let list = s.materials
      .filter { (cells[$0["uuid"]?.s ?? ""]?[wid] ?? 0) > 0 }
      .sorted { ($0["name"]?.s ?? "") < ($1["name"]?.s ?? "") }
    List {
      ForEach(Array(list.enumerated()), id: \.offset) { _, m in
        let qty = cells[m["uuid"]?.s ?? ""]?[wid] ?? 0
        let low = lowIds.contains(m["uuid"]?.s ?? "")
        NavigationLink(destination: ZCMaterialDetail(mat: m, cells: cells[m["uuid"]?.s ?? ""] ?? [:])) {
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text(m["name"]?.s ?? "").font(.headline)
                .foregroundColor(low ? Color.dmRed : Color.dmText)
              Text([m["spec"]?.s ?? "",
                    (m["location"]?.s ?? "").isEmpty ? "" : "📍" + (m["location"]?.s ?? "")]
                .filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            Text(ZCfmtQ(qty) + (m["unit"]?.s ?? ""))
              .foregroundColor(low ? Color.dmRed : Color.dmGreen)
          }
        }
        .listRowBackground(low ? Color.dmRed.opacity(0.12) : Color(.systemBackground))
      }
      if list.isEmpty { Text("该仓暂无有库存物资").foregroundColor(.secondary) }
    }.navigationTitle("🏭 " + (wh["name"]?.s ?? "仓库") + " (\(list.count))")
  }
}

// ---------- 仪表盘 / 库存健康（对齐安卓 📊 仪表盘） ----------
struct ZCDashboardView: View {
  @EnvironmentObject var s: ZCStore
  func price(_ m: ZCRow) -> Double {
    let p = m["price"]?.n ?? 0
    return p != 0 ? p : (m["unitPrice"]?.n ?? 0)
  }
  func statRow(_ k: String, _ v: String, _ color: Color = Color.dmText) -> some View {
    HStack { Text(k).foregroundColor(.secondary); Spacer(); Text(v).bold().foregroundColor(color) }
  }
  var body: some View {
    let cells = s.stockCells()
    let totals: [(ZCRow, Double)] = s.materials.map { ($0, s.totalStock($0["uuid"]?.s ?? "", cells: cells)) }
    let low = s.lowStockSpecs(s.specCells())
    let zeroCount = totals.filter { $0.1 <= 0 }.count
    let value = totals.reduce(0.0) { $0 + $1.1 * price($1.0) }
    List {
      Section("📊 仪表盘") {
        statRow("物资总数", "\(s.materials.count)")
        statRow("台账总条数", "\(s.records.count)")
        statRow("仓库数", "\(s.warehouses.count)")
        statRow("低库存预警", "\(low.count) 个规格", low.isEmpty ? Color.dmGreen : Color.dmRed)
        statRow("零库存", "\(zeroCount) 种", zeroCount == 0 ? Color.dmGreen : Color.dmRed)
        statRow("库存总值", value > 0 ? ZCfmtQ((value * 100).rounded() / 100) : "单价未填，暂无法计算")
      }
      Section("库存健康 · 低库存预警 (\(low.count) 个规格)") {
        ForEach(Array(low.prefix(50).enumerated()), id: \.offset) { _, item in
          NavigationLink(destination: ZCMaterialDetail(mat: item.mat,
                                                     cells: cells[item.mat["uuid"]?.s ?? ""] ?? [:])) {
            HStack {
              VStack(alignment: .leading, spacing: 2) {
                Text(ZClowSpecTitle(item)).font(.headline).foregroundColor(Color.dmRed)
                if !ZClowSpecLoc(item).isEmpty {
                  Text("📍" + ZClowSpecLoc(item)).font(.caption).foregroundColor(.secondary)
                }
              }
              Spacer()
              VStack(alignment: .trailing, spacing: 2) {
                Text(ZCfmtQ(item.stock) + ZClowSpecUnit(item)).foregroundColor(Color.dmRed)
                Text(item.warn > item.stock ? "缺口 \(ZCfmtQ(item.warn - item.stock))"
                                             : "预警 \(ZCfmtQ(item.warn))")
                  .font(.caption).foregroundColor(.secondary)
              }
            }
          }
          .listRowBackground(Color.dmRed.opacity(0.12))
        }
        if low.isEmpty { Text("暂无低库存物资").foregroundColor(Color.dmGreen) }
        if low.count > 50 { Text("仅显示前 50 项，共 \(low.count) 项").font(.caption).foregroundColor(.secondary) }
      }
    }.navigationTitle("📊 仪表盘")
    .refreshable { await s.syncMerge() }
  }
}

// ---------- AI库存预测（确定性计算，与安卓/网页 predict-core 同口径；数字来自台账，模板只解释） ----------
// 口径：只算 type=OUT 普通消耗；调拨/报废/盘点/工具/药品领用单列不混入。
// 规格：台账与库存按物资档案 materialUuid 记（无规格级库存），同名多规格是多条档案，分别列、分别算，不盲目相加；
//       specs 子规格行在详情单列展示，不拆分库存冒充规格级预测。
struct ZCPredWindow {
  var days: Double = 0
  var qty: Double = 0
  var count: Int = 0
  var daily: Double { days > 0 ? qty / days : 0 }
  var weekly: Double { daily * 7 }
}
struct ZCPrediction: Identifiable {
  var id: String { mat["uuid"]?.s ?? "" }
  var mat: ZCRow = [:]
  var stock: Double = 0
  var unit: String = ""
  var leadDays: Double = 7
  var w7 = ZCPredWindow()
  var w30 = ZCPredWindow()
  var w90 = ZCPredWindow()
  var wAll = ZCPredWindow()
  var outCount: Int = 0
  var firstTs: Double = 0
  var lastTs: Double = 0
  var spanDays: Double = 0
  var anomalies: [(Double, Double)] = []
  var sideScrap: Double = 0
  var sideTransfer: Double = 0
  var sideToolOut: Double = 0
  var sideMedicine: Double = 0
  var sideStocktake: Int = 0
  var expiryTs: Double = 0
  var expiryFromLocal: Bool = false
  var stockByWh: [String:Double] = [:]
  var status: String = "no-data"
  var confidence: String = "low"
  var rate: Double = 0
  var daysLeft: Double? = nil
  var runoutTs: Double? = nil
  var reorderTs: Double? = nil
  var reason: String = ""
  var anomalyWarn: Bool = false
  var stale180: Bool = false
  var needReorder: Bool = false
  var expiryDaysLeft: Double? = nil
  var expiryFirst: Bool? = nil
  var summary: String = ""
  var name: String { mat["name"]?.s ?? "" }
  var spec: String { mat["spec"]?.s ?? "" }
  var statusColor: Color {
    switch status {
    case "empty", "critical": return Color.dmRed
    case "warn": return Color.dmOrange
    case "ok": return Color.dmGreen
    default: return .secondary
    }
  }
  var statusText: String {
    switch status {
    case "empty": return "已用完"
    case "critical": return "7天内用完"
    case "warn": return "30天内用完"
    case "ok": return "库存充足"
    case "stale": return "长期呆滞"
    case "insufficient": return "样本太少"
    default: return "无出库记录"
    }
  }
  var confidenceText: String {
    confidence == "high" ? "高" : (confidence == "medium" ? "中" : "低")
  }
}
func ZCpredIsMedicine(_ r: ZCRow) -> Bool {
  let t = (r["reason"]?.s ?? "") + " " + (r["note"]?.s ?? "")
  return t.contains("药品领用") || t.contains("药品归还")
}
func ZCpredMedian(_ arr: [Double]) -> Double {
  if arr.isEmpty { return 0 }
  let s = arr.sorted()
  let m = s.count / 2
  return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
}
func ZCpredWindow(_ outs: [ZCRow], _ now: Double, _ days: Double) -> ZCPredWindow {
  var w = ZCPredWindow(days: days)
  let from = now - days * 86400000
  for r in outs {
    let ts = r["ts"]?.n ?? 0
    if ts > from && ts <= now { w.qty += r["qty"]?.n ?? 0; w.count += 1 }
  }
  return w
}
func ZCpredWeightedRate(_ w7: ZCPredWindow, _ w30: ZCPredWindow, _ w90: ZCPredWindow) -> Double {
  if w30.count >= 3 { return 0.6 * w30.daily + 0.25 * w7.daily + 0.15 * w90.daily }
  if w90.count >= 3 { return 0.7 * w90.daily + 0.3 * w30.daily }
  return w90.daily
}
func ZCpredParseExpiry(_ m: ZCRow) -> Double {
  for k in ["expiryDate", "expireDate", "expiry", "validUntil", "expirationDate"] {
    guard let v = m[k] else { continue }
    if case .num(let n) = v, n > 0 { return n < 1e12 ? n * 1000 : n }
    let t = v.s.trimmingCharacters(in: .whitespaces)
    if t.isEmpty { continue }
    for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd", "yyyy/MM/dd"] {
      let f = DateFormatter(); f.dateFormat = fmt
      if let d = f.date(from: t) { return d.timeIntervalSince1970 * 1000 }
    }
    if let n = Double(t), n > 0 { return n < 1e12 ? n * 1000 : n }
  }
  return 0
}
func ZCpredDateStr(_ ms: Double) -> String {
  guard ms > 0 else { return "" }
  let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
  return f.string(from: Date(timeIntervalSince1970: ms / 1000))
}
func ZCpredFmt(_ v: Double) -> String {
  guard v.isFinite else { return "0" }
  return ZCfmtQ((v * 100).rounded() / 100)
}
// matRecords：该物资的全部台账（调用方按 materialUuid 预分组）；now/leadDays 单位：毫秒/天
func ZCpredictMaterial(_ mat: ZCRow, stockTotal: Double, matRecords: [ZCRow],
                     now: Double, leadDays: Double, excludeAnomaly: Bool,
                     stockByWh: [String:Double]) -> ZCPrediction {
  var p = ZCPrediction()
  p.mat = mat
  p.stock = max(0, stockTotal)
  p.unit = mat["unit"]?.s ?? ""
  p.leadDays = max(0, leadDays)
  p.stockByWh = stockByWh
  let outsAll = matRecords.filter {
    ($0["type"]?.s ?? "") == "OUT" && ($0["qty"]?.n ?? 0) > 0 && !ZCpredIsMedicine($0)
  }.sorted { ($0["ts"]?.n ?? 0) < ($1["ts"]?.n ?? 0) }
  let outs90 = outsAll.filter {
    let ts = $0["ts"]?.n ?? 0
    return ts > now - 90 * 86400000 && ts <= now
  }
  let med = ZCpredMedian(outs90.map { $0["qty"]?.n ?? 0 })
  let total90 = outs90.reduce(0.0) { $0 + ($1["qty"]?.n ?? 0) }
  var anomalyRows: [ZCRow] = []
  if outs90.count >= 5 && med > 0 {
    anomalyRows = outs90.filter {
      let q = $0["qty"]?.n ?? 0
      return q >= 4 * med && q >= 0.3 * total90
    }
  }
  p.anomalies = anomalyRows.map { ($0["ts"]?.n ?? 0, $0["qty"]?.n ?? 0) }
  let anomalyIds = Set(anomalyRows.map { ($0["uuid"]?.s ?? "") + "|" + ZCfmtQ($0["ts"]?.n ?? 0) + "|" + ZCfmtQ($0["qty"]?.n ?? 0) })
  let outs = excludeAnomaly
    ? outsAll.filter { !anomalyIds.contains(($0["uuid"]?.s ?? "") + "|" + ZCfmtQ($0["ts"]?.n ?? 0) + "|" + ZCfmtQ($0["qty"]?.n ?? 0)) }
    : outsAll
  p.w7 = ZCpredWindow(outs, now, 7)
  p.w30 = ZCpredWindow(outs, now, 30)
  p.w90 = ZCpredWindow(outs, now, 90)
  let totalQty = outs.reduce(0.0) { $0 + ($1["qty"]?.n ?? 0) }
  p.outCount = outs.count
  p.firstTs = outs.first?["ts"]?.n ?? 0
  p.lastTs = outs.last?["ts"]?.n ?? 0
  p.spanDays = p.firstTs > 0 ? max(1, (now - p.firstTs) / 86400000) : 0
  p.wAll = ZCPredWindow(days: p.spanDays.rounded(), qty: totalQty, count: outs.count)
  for r in matRecords {
    let q = r["qty"]?.n ?? 0
    switch r["type"]?.s ?? "" {
    case "SCRAP": p.sideScrap += q
    case "TRANSFER": p.sideTransfer += q
    case "TOOL_OUT": p.sideToolOut += q
    case "STOCKTAKE", "TAKE": p.sideStocktake += 1
    case "OUT": if ZCpredIsMedicine(r) { p.sideMedicine += q }
    default: break
    }
  }
  p.expiryTs = ZCpredParseExpiry(mat)
  if p.expiryTs <= 0 {
    let local = UserDefaults.standard.double(forKey: "ZCpredExpiry_" + (mat["uuid"]?.s ?? ""))
    if local > 0 { p.expiryTs = local; p.expiryFromLocal = true }
  }
  if p.stock <= 0 {
    p.status = "empty"; p.daysLeft = 0; p.runoutTs = now; p.reorderTs = now
    p.confidence = "high"; p.rate = ZCpredWeightedRate(p.w7, p.w30, p.w90)
    p.reason = "当前库存为0，已用完"
  } else if outs.isEmpty {
    p.status = "no-data"; p.confidence = "low"; p.rate = 0
    p.reason = "无出库/领用记录，无法可靠预测"
  } else if outs.count < 3 {
    p.status = "insufficient"; p.confidence = "low"
    p.rate = ZCpredWeightedRate(p.w7, p.w30, p.w90)
    p.reason = "出库记录仅\(outs.count)笔，样本太少，无法可靠预测"
  } else {
    let rate = ZCpredWeightedRate(p.w7, p.w30, p.w90)
    if !(rate > 0) {
      p.status = "stale"; p.confidence = "low"; p.rate = 0
      p.reason = "近90天无消耗，上次出库已久，长期呆滞，无法按近期速度预测"
    } else {
      p.rate = rate
      p.daysLeft = p.stock / rate
      p.runoutTs = now + (p.daysLeft ?? 0) * 86400000
      p.reorderTs = (p.runoutTs ?? now) - p.leadDays * 86400000
      p.status = (p.daysLeft ?? 999) <= 7 ? "critical" : ((p.daysLeft ?? 999) <= 30 ? "warn" : "ok")
      let lastAgeDays = (now - p.lastTs) / 86400000
      if p.w30.count >= 8 && p.spanDays >= 21 && lastAgeDays <= 14 { p.confidence = "high" }
      else if p.w90.count >= 4 && lastAgeDays <= 45 { p.confidence = "medium" }
      else { p.confidence = "low" }
    }
  }
  p.anomalyWarn = p.w7.count >= 3 && p.w90.count >= 8 && p.w90.daily > 0 && p.w7.daily >= 2 * p.w90.daily
  p.stale180 = ((p.daysLeft ?? 0) > 180 && p.daysLeft != nil) || p.status == "stale"
    || (p.status == "no-data" && p.stock > 0)
  p.needReorder = (p.daysLeft != nil && (p.daysLeft ?? 999) <= p.leadDays) || p.status == "empty"
  if p.expiryTs > 0 {
    p.expiryDaysLeft = (p.expiryTs - now) / 86400000
    if let run = p.runoutTs { p.expiryFirst = p.expiryTs < run }
  }
  p.summary = ZCpredSummary(p, now: now)
  return p
}
func ZCpredSummary(_ p: ZCPrediction, now: Double) -> String {
  let name = p.name + (p.spec.isEmpty ? "" : "（" + p.spec + "）")
  if p.status == "empty" { return name + "现存0" + p.unit + "，已用完，请立即补货。" }
  if p.status == "no-data" || p.status == "insufficient" || p.status == "stale" {
    return name + "现存" + ZCpredFmt(p.stock) + p.unit + "，" + p.reason + "。"
  }
  var s = name + "现存" + ZCpredFmt(p.stock) + p.unit + "，按近期加权日均" + ZCpredFmt(p.rate) + p.unit
    + "（近30天日均" + ZCpredFmt(p.w30.daily) + p.unit + "），预计坚持到" + ZCpredDateStr(p.runoutTs ?? now)
    + "，约\(Int((p.daysLeft ?? 0).rounded(.down)))天；建议" + ZCpredDateStr(max(p.reorderTs ?? now, now))
    + "前补货（提前量\(ZCfmtQ(p.leadDays))天），置信度" + p.confidenceText + "。"
  if !p.anomalies.isEmpty {
    s += "含\(p.anomalies.count)笔一次性大额领用，可能拉高消耗速度，可切换不含异常查看。"
  }
  if p.anomalyWarn { s += "近7天消耗明显高于历史日均，请留意浪费、重复领用或工程量变化。" }
  if p.expiryTs > 0 {
    s += (p.expiryFirst == true)
      ? "保质期先到期（" + ZCpredDateStr(p.expiryTs) + "），请先用临期批次。"
      : "预计先用完后到期（保质期至" + ZCpredDateStr(p.expiryTs) + "）。"
  }
  return s
}
func ZCpredSearchMatch(_ m: ZCRow, _ q: String) -> Bool {
  let t = q.trimmingCharacters(in: .whitespaces).lowercased()
  if t.isEmpty { return true }
  for k in ["name", "spec", "category", "code", "nameEn", "brand"] {
    if (m[k]?.s ?? "").lowercased().contains(t) { return true }
  }
  return false
}
@MainActor func predGroupedRecords(_ s: ZCStore) -> [String:[ZCRow]] {
  // 走 store 缓存（collections 变更失效），分组口径与原逐条 append 一致。
  s.groupedRecordsByMaterial()
}
@MainActor func predAll(_ s: ZCStore, leadDays: Double, excludeAnomaly: Bool) -> [ZCPrediction] {
  let cells = s.stockCells()
  let grouped = predGroupedRecords(s)
  let now = Date().timeIntervalSince1970 * 1000
  return s.materials.map { m in
    let uuid = m["uuid"]?.s ?? ""
    return ZCpredictMaterial(m, stockTotal: s.totalStock(uuid, cells: cells),
                           matRecords: grouped[uuid] ?? [], now: now,
                           leadDays: leadDays, excludeAnomaly: excludeAnomaly,
                           stockByWh: cells[uuid] ?? [:])
  }
}
func ZCpredSortKey(_ p: ZCPrediction) -> (Int, Double) {
  switch p.status {
  case "empty": return (0, 0)
  case "critical": return (1, p.daysLeft ?? 999)
  case "warn": return (2, p.daysLeft ?? 999)
  case "ok": return (3, p.daysLeft ?? 999)
  case "insufficient": return (4, 0)
  case "stale": return (5, 0)
  default: return (6, 0)
  }
}
struct ZCPredReplenishItem: Identifiable {
  var id: String { name + "|" + spec + "|" + unit }
  var name = ""
  var spec = ""
  var unit = ""
  var stock: Double = 0
  var rate: Double = 0
  var daysLeft: Double? = nil
  var runoutTs: Double? = nil
  var suggestQty: Double = 0
  var price: Double = 0
  var budget: Double = 0
}
struct ZCPredReplenishGroup: Identifiable {
  var id: String { supplier }
  var supplier = ""
  var items: [ZCPredReplenishItem] = []
  var budget: Double = 0
}
func ZCpredReplenishList(_ preds: [ZCPrediction], coverDays: Double) -> [ZCPredReplenishGroup] {
  var groups: [String:[ZCPredReplenishItem]] = [:]
  for p in preds where p.needReorder && p.rate > 0 {
    let supplier = (p.mat["supplier"]?.s ?? "").isEmpty ? "未填供应商" : (p.mat["supplier"]?.s ?? "")
    let suggest = max(0, (p.rate * coverDays - p.stock).rounded(.up))
    if suggest <= 0 && p.status != "empty" { continue }
    let price = p.mat["price"]?.n ?? p.mat["unitPrice"]?.n ?? 0
    var item = ZCPredReplenishItem()
    item.name = p.name; item.spec = p.spec; item.unit = p.unit
    item.stock = p.stock; item.rate = p.rate; item.daysLeft = p.daysLeft
    item.runoutTs = p.runoutTs; item.suggestQty = suggest
    item.price = price; item.budget = suggest * price
    groups[supplier, default: []].append(item)
  }
  return groups.keys.sorted().map { supplier in
    let items = (groups[supplier] ?? []).sorted { ($0.daysLeft ?? 0) < ($1.daysLeft ?? 0) }
    return ZCPredReplenishGroup(supplier: supplier, items: items,
                              budget: items.reduce(0.0) { $0 + $1.budget })
  }
}
func ZCpredTrendPoints(_ p: ZCPrediction, matRecords: [ZCRow], now: Double) -> [(Double, Double, Bool)] {
  var pts: [(Double, Double, Bool)] = []
  var w = 12
  while w >= 0 {
    let t = now - Double(w) * 7 * 86400000
    var netAfter: Double = 0
    for r in matRecords {
      let ts = r["ts"]?.n ?? 0
      if ts <= t || ts > now { continue }
      switch r["type"]?.s ?? "" {
      case "IN", "OPENING", "TOOL_IN": netAfter += r["qty"]?.n ?? 0
      case "OUT", "SCRAP", "TOOL_OUT": netAfter -= r["qty"]?.n ?? 0
      default: break
      }
    }
    pts.append((t, max(0, p.stock - netAfter), false))
    w -= 1
  }
  if let run = p.runoutTs, p.rate > 0, run > now {
    pts.append((run, 0, true))
  }
  return pts
}

// 预测摘要行（搜索结果/物资卡直接带，点进详情）
struct ZCPredictSummaryLine: View {
  @EnvironmentObject var s: ZCStore
  var mat: ZCRow
  var grouped: [String:[ZCRow]]
  var cells: [String:[String:Double]]
  var link: Bool = true
  @AppStorage("predLeadDays") var leadDays = 7
  @AppStorage("predExcludeAnomaly") var excludeAnomaly = false
  @State var cached: ZCPrediction? = nil
  var body: some View {
    // 每卡预测只算一次并缓存（物资列表滚动不再逐卡重演台账），数据/参数变才重算
    Group {
      if let p = cached {
        if link {
          NavigationLink(destination: ZCPredictDetailView(mat: mat)) { line(p) }
        } else {
          line(p)
        }
      } else {
        Text("🤖 预测计算中…").font(.system(size: 13)).foregroundColor(.secondary)
      }
    }
    .onAppear { recompute() }
    .onChange(of: s.dataVersion) { _ in recompute() }
    .onChange(of: leadDays) { _ in recompute() }
    .onChange(of: excludeAnomaly) { _ in recompute() }
  }
  func recompute() {
    let uuid = mat["uuid"]?.s ?? ""
    cached = ZCpredictMaterial(mat, stockTotal: s.totalStock(uuid, cells: cells),
                            matRecords: grouped[uuid] ?? [],
                            now: Date().timeIntervalSince1970 * 1000,
                            leadDays: Double(leadDays), excludeAnomaly: excludeAnomaly,
                            stockByWh: cells[uuid] ?? [:])
  }
  func line(_ p: ZCPrediction) -> some View {
    HStack(alignment: .top, spacing: 6) {
      Text("🤖").font(.system(size: 13))
      Text(p.summary).font(.system(size: 13)).foregroundColor(p.statusColor)
        .multilineTextAlignment(.leading)
      Spacer(minLength: 0)
      if link { Text("›").foregroundColor(.secondary) }
    }
  }
}
struct ZCPredictCard: View {
  var p: ZCPrediction
  var body: some View {
    NavigationLink(destination: ZCPredictDetailView(mat: p.mat)) {
      VStack(alignment: .leading, spacing: 5) {
        HStack {
          Text(p.name).font(.headline).foregroundColor(Color.dmText)
          if !p.spec.isEmpty {
            Text(p.spec).font(.caption).foregroundColor(.secondary)
          }
          Spacer()
          Text(p.statusText).font(.system(size: 13, weight: .semibold))
            .foregroundColor(.white).padding(.horizontal, 10).padding(.vertical, 3)
            .background(p.statusColor).cornerRadius(10)
        }
        Text(p.summary).font(.system(size: 14)).foregroundColor(Color.dmText)
          .multilineTextAlignment(.leading)
        HStack(spacing: 12) {
          Text("现存 " + ZCpredFmt(p.stock) + p.unit)
          if p.rate > 0 { Text("日均 " + ZCpredFmt(p.rate) + p.unit) }
          if let d = p.daysLeft, p.status != "empty" { Text("约\(Int(d.rounded(.down)))天") }
          Text("置信度" + p.confidenceText)
          if p.anomalyWarn { Text("⚠ 异常消耗").foregroundColor(Color.dmRed) }
        }.font(.caption).foregroundColor(.secondary)
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
struct ZCPredictTrendChart: View {
  var points: [(Double, Double, Bool)]
  var unit: String
  var body: some View {
    let maxStock = max(1, points.map { $0.1 }.max() ?? 1)
    let minTs = points.first?.0 ?? 0
    let maxTs = max(points.last?.0 ?? 1, minTs + 1)
    VStack(alignment: .leading, spacing: 4) {
      GeometryReader { geo in
        let w = geo.size.width
        let h = geo.size.height
        ZStack {
          Path { path in
            var started = false
            for pt in points where !pt.2 {
              let x = w * CGFloat((pt.0 - minTs) / (maxTs - minTs))
              let y = h - h * CGFloat(pt.1 / maxStock)
              if started { path.addLine(to: CGPoint(x: x, y: y)) }
              else { path.move(to: CGPoint(x: x, y: y)); started = true }
            }
          }.stroke(Color.dmBlue, lineWidth: 2)
          Path { path in
            let hist = points.filter { !$0.2 }
            if let last = hist.last, let fc = points.last, fc.2 {
              path.move(to: CGPoint(x: w * CGFloat((last.0 - minTs) / (maxTs - minTs)),
                                    y: h - h * CGFloat(last.1 / maxStock)))
              path.addLine(to: CGPoint(x: w * CGFloat((fc.0 - minTs) / (maxTs - minTs)),
                                       y: h - h * CGFloat(fc.1 / maxStock)))
            }
          }.stroke(Color.dmOrange, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
        }
      }.frame(height: 120)
      HStack {
        Text(ZCpredDateStr(minTs))
        Spacer()
        Text("最高 " + ZCpredFmt(maxStock) + unit)
        Spacer()
        Text(ZCpredDateStr(maxTs) + ((points.last?.2 ?? false) ? " 用完" : ""))
      }.font(.caption2).foregroundColor(.secondary)
      Text("蓝线：近90天库存（由当前库存按台账反推）；橙虚线：按加权日均预测延伸到用完点。")
        .font(.caption2).foregroundColor(.secondary)
    }
  }
}
struct ZCPredictDetailView: View {
  @EnvironmentObject var s: ZCStore
  var mat: ZCRow
  @AppStorage("predLeadDays") var leadDays = 7
  @AppStorage("predExcludeAnomaly") var excludeAnomaly = false
  @State var expiryDate = Date()
  @State var convUnit = ""
  @State var convFactor = ""
  @State var localMsg = ""
  var m: ZCRow { s.materialsByUuid()[mat["uuid"]?.s ?? ""] ?? mat }
  var body: some View {
    let cells = s.stockCells()
    let uuid = m["uuid"]?.s ?? ""
    let grouped = predGroupedRecords(s)
    let now = Date().timeIntervalSince1970 * 1000
    let p = ZCpredictMaterial(m, stockTotal: s.totalStock(uuid, cells: cells),
                            matRecords: grouped[uuid] ?? [], now: now,
                            leadDays: Double(leadDays), excludeAnomaly: excludeAnomaly,
                            stockByWh: cells[uuid] ?? [:])
    let specs = s.specRows(uuid)
    List {
      Section("🤖 AI库存预测") {
        Text(p.summary).font(.system(size: 15)).foregroundColor(p.statusColor)
        row("状态", p.statusText)
        row("现存", ZCpredFmt(p.stock) + p.unit)
        if p.rate > 0 { row("加权日均", ZCpredFmt(p.rate) + p.unit + "/天") }
        if let d = p.daysLeft, p.status != "empty" {
          row("预计还能用", "约\(Int(d.rounded(.down)))天")
        }
        if let run = p.runoutTs, p.status != "no-data", p.status != "insufficient", p.status != "stale" {
          row("预计用完日期", ZCpredDateStr(run))
        }
        if let re = p.reorderTs, p.status != "no-data", p.status != "insufficient", p.status != "stale" {
          row("建议补货日期", ZCpredDateStr(max(re, now)) + " 前（提前量\(leadDays)天）")
        }
        row("置信度", ZCpredConfidenceLine(p))
        if p.anomalyWarn {
          Text(ZCpredAnomalyWarnLine(p)).font(.footnote).foregroundColor(Color.dmRed)
        }
        if !p.anomalies.isEmpty {
          Text(ZCpredAnomaliesLine(p, excludeAnomaly)).font(.footnote).foregroundColor(.secondary)
          Toggle("预测时不含异常大额", isOn: $excludeAnomaly)
        }
        Stepper("补货提前量：\(leadDays) 天", value: $leadDays, in: 0...90)
      }
      Section("消耗速度（只算普通出库）") {
        windowRow("近7天", p.w7, p.unit)
        windowRow("近30天", p.w30, p.unit)
        windowRow("近90天", p.w90, p.unit)
        windowRow("全部（\(ZCfmtQ(p.wAll.days))天）", p.wAll, p.unit)
        Text("加权日均口径：近30天笔数≥3 时 0.6×30天日均＋0.25×7天＋0.15×90天；否则近90天笔数≥3 时 0.7×90天＋0.3×30天。")
          .font(.caption2).foregroundColor(.secondary)
      }
      Section("单列（不混入消耗）") {
        row("报废", ZCpredFmt(p.sideScrap) + p.unit)
        row("调拨", ZCpredFmt(p.sideTransfer) + p.unit)
        row("工具借出", ZCpredFmt(p.sideToolOut) + p.unit)
        row("药品领用", ZCpredFmt(p.sideMedicine) + p.unit)
        row("盘点", "\(p.sideStocktake) 次")
      }
      Section("分仓库存") {
        let whs = p.stockByWh.filter { $0.value != 0 }
          .sorted { s.whName($0.key) < s.whName($1.key) }
        if whs.isEmpty { Text("各仓均为0").foregroundColor(.secondary) }
        ForEach(whs, id: \.key) { k, v in
          row(s.whName(k).isEmpty ? "未分仓" : s.whName(k), ZCpredFmt(v) + p.unit)
        }
      }
      Section("趋势（近90天＋预测）") {
        ZCPredictTrendChart(points: ZCpredTrendPoints(p, matRecords: grouped[uuid] ?? [], now: now),
                          unit: p.unit)
      }
      if specs.count > 1 {
        Section("规格子行（\(specs.count)）") {
          ForEach(Array(specs.enumerated()), id: \.offset) { _, sp in
            HStack {
              Text(sp["spec"]?.s ?? sp["name"]?.s ?? "")
              Spacer()
              Text((sp["unit"]?.s ?? "") + " · ¥" + ZCpredFmt(sp["price"]?.n ?? sp["unitPrice"]?.n ?? 0))
                .foregroundColor(.secondary)
            }
          }
          Text("台账与库存按物资档案记录、无规格级库存，上方预测按本档案整体计算；同名其他规格档案在搜索里分别列、分别算，不合并相加。")
            .font(.caption2).foregroundColor(.secondary)
        }
      }
      Section("保质期") {
        if p.expiryTs > 0 {
          row("到期日期", ZCpredDateStr(p.expiryTs) + (p.expiryFromLocal ? "（本机设置）" : ""))
          if let dl = p.expiryDaysLeft {
            row("距到期", dl < 0 ? "已过期\(Int((-dl).rounded(.down)))天" : "约\(Int(dl.rounded(.down)))天")
          }
          if let first = p.expiryFirst {
            Text(first ? "保质期先到期，请先用临期批次。" : "预计先用完后到期。")
              .foregroundColor(first ? Color.dmRed : Color.dmGreen)
          }
          if p.expiryFromLocal {
            Button("清除本机保质期设置", role: .destructive) {
              UserDefaults.standard.removeObject(forKey: "ZCpredExpiry_" + uuid)
              localMsg = "已清除"
            }
          }
        } else {
          Text("档案无保质期字段，可在本机设置（只存本机，不改同步数据）。")
            .font(.footnote).foregroundColor(.secondary)
          DatePicker("到期日期", selection: $expiryDate, displayedComponents: .date)
          Button("保存保质期（本机）") {
            UserDefaults.standard.set(expiryDate.timeIntervalSince1970 * 1000,
                                      forKey: "ZCpredExpiry_" + uuid)
            localMsg = "已保存到本机"
          }
        }
        if !localMsg.isEmpty { Text(localMsg).font(.footnote).foregroundColor(Color.dmBlue) }
      }
      Section("单位换算（本机设置）") {
        let savedUnit = UserDefaults.standard.string(forKey: "ZCpredConvUnit_" + uuid) ?? ""
        let savedFactor = UserDefaults.standard.double(forKey: "ZCpredConvFactor_" + uuid)
        if !savedUnit.isEmpty && savedFactor > 0 {
          row("折算现存", ZCpredFmt(p.stock * savedFactor) + savedUnit
            + "（1" + p.unit + "＝" + ZCpredFmt(savedFactor) + savedUnit + "）")
          if p.rate > 0 {
            row("折算日均", ZCpredFmt(p.rate * savedFactor) + savedUnit + "/天")
          }
          Button("清除换算设置", role: .destructive) {
            UserDefaults.standard.removeObject(forKey: "ZCpredConvUnit_" + uuid)
            UserDefaults.standard.removeObject(forKey: "ZCpredConvFactor_" + uuid)
            localMsg = "已清除换算"
          }
        }
        HStack {
          TextField("换算单位（如：卷）", text: $convUnit)
          TextField("系数", text: $convFactor).keyboardType(.decimalPad).frame(width: 90)
        }
        Button("保存换算（本机）") {
          let f = Double(convFactor) ?? 0
          let u = convUnit.trimmingCharacters(in: .whitespaces)
          if f > 0 && !u.isEmpty {
            UserDefaults.standard.set(u, forKey: "ZCpredConvUnit_" + uuid)
            UserDefaults.standard.set(f, forKey: "ZCpredConvFactor_" + uuid)
            localMsg = "已保存换算到本机"
          } else {
            localMsg = "请填换算单位和大于0的系数"
          }
        }
        Text("换算只影响本机显示折算，不改变库存与预测天数。")
          .font(.caption2).foregroundColor(.secondary)
      }
    }.navigationTitle("AI库存预测")
  }
  func row(_ k: String, _ v: String) -> some View {
    HStack(alignment: .top) {
      Text(k).foregroundColor(.secondary)
      Spacer()
      Text(v).multilineTextAlignment(.trailing)
    }
  }
  func windowRow(_ label: String, _ w: ZCPredWindow, _ unit: String) -> some View {
    HStack {
      Text(label).foregroundColor(.secondary)
      Spacer()
      Text("\(w.count)笔 · 共" + ZCpredFmt(w.qty) + unit + " · 日均" + ZCpredFmt(w.daily)
        + " · 周均" + ZCpredFmt(w.weekly)).font(.system(size: 13))
    }
  }
}
struct ZCPredictHomeView: View {
  @EnvironmentObject var s: ZCStore
  @State var q = ""
  @AppStorage("predLeadDays") var leadDays = 7
  @AppStorage("predExcludeAnomaly") var excludeAnomaly = false
  @State var coverDays = 30
  @State var predTab = 0  // 0 全部预测 1 一键补货清单 2 异常消耗预警 3 呆滞占用
  @State var shareURL: URL? = nil
  @State var msg = ""
  @State var predsCache: [ZCPrediction] = []
  var body: some View {
    // 全量预测缓存：搜索打字/切页签不再重算全部物资（数据/参数变才重算）
    let preds = predsCache
    let shown = preds.filter {
      q.trimmingCharacters(in: .whitespaces).isEmpty || s.materialMatches($0.mat, query: q)
    }
      .sorted {
        let a = ZCpredSortKey($0), b = ZCpredSortKey($1)
        if a.0 != b.0 { return a.0 < b.0 }
        if a.1 != b.1 { return a.1 < b.1 }
        return $0.name < $1.name
      }
    let replenish = ZCpredReplenishList(preds, coverDays: Double(coverDays))
    let warnList = preds.filter { $0.anomalyWarn }
      .sorted { $0.w7.daily > $1.w7.daily }
    let staleList = preds.filter { $0.stale180 && $0.stock > 0 }
      .sorted { $0.stock * ($0.mat["price"]?.n ?? $0.mat["unitPrice"]?.n ?? 0)
        > $1.stock * ($1.mat["price"]?.n ?? $1.mat["unitPrice"]?.n ?? 0) }
    List {
      Section("规则说明") {
        Text("按普通出库消耗速度预计用完时间（调拨/报废/盘点/工具/药品领用单列不计）；样本不足如实说无法可靠预测，不编日期。列表按预计用完排序，红/黄分级，已用完单独提示。")
          .font(.system(size: 14)).foregroundColor(.secondary)
        ZCSegTabs(titles: ["全部预测", "一键补货清单", "异常消耗预警", "呆滞占用"],
                  sel: $predTab)
          .listRowInsets(EdgeInsets())
      }
      Section("参数") {
        Stepper("采购提前量：\(leadDays) 天（进入提前量自动进补货清单）",
                value: $leadDays, in: 0...90)
        Picker("补货覆盖", selection: $coverDays) {
          Text("覆盖30天").tag(30)
          Text("覆盖60天").tag(60)
        }
        Toggle("含大额异常", isOn: Binding(
          get: { !excludeAnomaly }, set: { excludeAnomaly = !$0 }))
      }
      if predTab == 0 {
      Section(q.isEmpty ? "全部物资预测（\(shown.count)，按预计用完排序）" : "搜索结果（\(shown.count)）") {
        if shown.isEmpty {
          Text("暂无符合条件的物资").foregroundColor(.secondary)
        }
        ForEach(Array(shown.prefix(200))) { p in ZCPredictCard(p: p) }
        if shown.count > 200 {
          Text("仅显示前200项，共\(shown.count)项，请搜索缩小范围")
            .font(.caption).foregroundColor(.secondary)
        }
      }
      }
      if predTab == 1 {
      Section("🧾 一键补货清单（进入提前量 \(leadDays) 天）") {
        if replenish.isEmpty {
          Text("暂无进入提前量的物资").foregroundColor(.secondary)
        }
        ForEach(replenish) { g in
          VStack(alignment: .leading, spacing: 4) {
            HStack {
              Text(g.supplier).font(.headline)
              Spacer()
              Text("预算 ¥" + ZCpredFmt(g.budget)).foregroundColor(Color.dmBlue)
            }
            ForEach(g.items) { it in
              Text(ZCpredReplenishLine(it)).font(.system(size: 13))
            }
          }
        }
        if !replenish.isEmpty {
          let totalBudget = replenish.reduce(0.0) { $0 + $1.budget }
          HStack {
            Text("合计预算（按历史单价估）")
            Spacer()
            Text("¥" + ZCpredFmt(totalBudget)).bold().foregroundColor(Color.dmBlue)
          }
          Button("📤 导出/分享补货清单") {
            DMExport.deliver(s.writeTemp("补货清单.csv", replenishCSV(replenish))) { msg = $0 }
            msg = "已生成补货清单"
          }
        }
        if !msg.isEmpty { Text(msg).font(.footnote).foregroundColor(.secondary) }
      }
      }
      if predTab == 2 {
      Section("⚠ 异常消耗预警（\(warnList.count)）") {
        if warnList.isEmpty {
          Text("暂无异常消耗（近7天日均未达近90天日均2倍）").foregroundColor(.secondary)
        }
        ForEach(Array(warnList.prefix(50))) { p in
          VStack(alignment: .leading, spacing: 3) {
            ZCPredictCard(p: p)
            Text(ZCpredWarnCompareLine(p)).font(.caption).foregroundColor(Color.dmRed)
          }
        }
      }
      }
      if predTab == 3 {
      Section("🐌 呆滞占用（\(staleList.count)，预计超180天用不完/长期未动）") {
        if staleList.isEmpty {
          Text("暂无呆滞物资").foregroundColor(.secondary)
        }
        ForEach(Array(staleList.prefix(50))) { p in
          VStack(alignment: .leading, spacing: 3) {
            ZCPredictCard(p: p)
            let price = p.mat["price"]?.n ?? p.mat["unitPrice"]?.n ?? 0
            Text((p.daysLeft != nil ? "预计约\(Int((p.daysLeft ?? 0).rounded(.down)))天用完" : p.reason)
              + (price > 0 ? " · 占用约 ¥" + ZCpredFmt(p.stock * price) : " · 单价未填"))
              .font(.caption).foregroundColor(.secondary)
          }
        }
      }
      }
    }
    .navigationTitle("AI库存预测")
    .searchable(text: $q, prompt: "搜索名称/规格/分类/编码（支持拼音、多词）")
    .refreshable { await s.syncMerge() }
    .onAppear { recomputePreds() }
    .onChange(of: s.dataVersion) { _ in recomputePreds() }
    .onChange(of: leadDays) { _ in recomputePreds() }
    .onChange(of: excludeAnomaly) { _ in recomputePreds() }
  }
  func recomputePreds() {
    predsCache = predAll(s, leadDays: Double(leadDays), excludeAnomaly: excludeAnomaly)
  }
  func replenishCSV(_ groups: [ZCPredReplenishGroup]) -> String {
    var lines = ["供应商,物资,规格,单位,现存,日均,预计用完,建议补货量,单价,预算"]
    for g in groups {
      for it in g.items {
        let cells = [g.supplier, it.name, it.spec, it.unit, ZCpredFmt(it.stock),
                     ZCpredFmt(it.rate), ZCpredDateStr(it.runoutTs ?? 0),
                     ZCpredFmt(it.suggestQty), ZCpredFmt(it.price), ZCpredFmt(it.budget)]
        lines.append(cells.map { ZCexportCell($0, sep: ",") }
          .joined(separator: ","))
      }
    }
    return lines.joined(separator: "\r\n")
  }
}

func ZCpredConfidenceLine(_ p: ZCPrediction) -> String {
  var t = p.confidenceText + "（出库\(p.outCount)笔，近30天\(p.w30.count)笔，近90天\(p.w90.count)笔"
  if p.lastTs > 0 { t += "，上次出库 " + ZCpredDateStr(p.lastTs) }
  return t + "）"
}
func ZCpredReplenishLine(_ it: ZCPredReplenishItem) -> String {
  var t = it.name
  if !it.spec.isEmpty { t += "（" + it.spec + "）" }
  t += " 现存" + ZCpredFmt(it.stock) + it.unit
  t += " · 日均" + ZCpredFmt(it.rate)
  t += " · 建议补 " + ZCpredFmt(it.suggestQty) + it.unit
  t += it.price > 0 ? " · ¥" + ZCpredFmt(it.budget) : " · 单价未填"
  return t
}

func ZCpredAnomalyWarnLine(_ p: ZCPrediction) -> String {
  var t = "⚠ 异常消耗预警：近7天日均 " + ZCpredFmt(p.w7.daily) + p.unit
  t += "，已达近90天日均 " + ZCpredFmt(p.w90.daily) + p.unit
  t += " 的2倍以上，请留意浪费、重复领用或工程量变化。"
  return t
}
func ZCpredAnomaliesLine(_ p: ZCPrediction, _ exclude: Bool) -> String {
  var t = "一次性大额领用 \(p.anomalies.count) 笔："
  t += p.anomalies.map { ZCpredDateStr($0.0) + " " + ZCpredFmt($0.1) + p.unit }.joined(separator: "；")
  t += "。当前" + (exclude ? "已排除" : "已计入") + "消耗速度。"
  return t
}
func ZCpredWarnCompareLine(_ p: ZCPrediction) -> String {
  var t = "近7天日均 " + ZCpredFmt(p.w7.daily) + p.unit + "（\(p.w7.count)笔）"
  t += " vs 近90天日均 " + ZCpredFmt(p.w90.daily) + p.unit + "（\(p.w90.count)笔）"
  return t
}
