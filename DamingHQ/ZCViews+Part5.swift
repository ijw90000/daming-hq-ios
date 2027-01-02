// ZCViews+Part5.swift —— 由 ZCViews.swift 机械拆分（原 6617 行拆 5 份，本份为原第 5285–6617 行），逻辑未改。
import SwiftUI
import UniformTypeIdentifiers
import CommonCrypto
import Security
import AVFoundation
import CryptoKit
#if canImport(Vision)
import Vision
#endif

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
