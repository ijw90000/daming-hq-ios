// ZCViews+Part4.swift —— 由 ZCViews.swift 机械拆分（原 6617 行拆 5 份，本份为原第 3888–5284 行），逻辑未改。
import SwiftUI
import UniformTypeIdentifiers
import CommonCrypto
import Security
import AVFoundation
import CryptoKit
#if canImport(Vision)
import Vision
#endif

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
    let j: ZCJSONValue = .obj(["app": .str("大明智仓管家"), "version": .str("11.98"),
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
             + (dir == "OUT" ? "出库按规格×货架拆行：选物资后勾选货架（可多选），每行填该货架出多少，超该货架库存整单不提交。" : "入库仓库逐项可选。"))
          .font(.system(size: 14)).foregroundColor(.secondary)
      }
      Section("已选物资（\(items.count) 项）") {
        if items.isEmpty {
          Text("还没添加物资，点下方「添加物资」或「以图搜物资」")
            .foregroundColor(.secondary)
        }
        ForEach($items) { $item in
          ZCPickItemRow(item: $item, sc: sc, showLocation: dir == "IN",
                        outbound: dir == "OUT",
                        onAddShelf: dir == "OUT" ? {
                          let e = ZCaddAnotherShelf(s, items: &items, like: item)
                          if !e.isEmpty { msg = e }
                        } : nil) {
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
          ZCMaterialPickerView(title: "添加物资", hideZeroStock: dir == "OUT",
                               shelfOut: dir == "OUT",
                               existingKeys: ZCpickShelfKeys(s, items),
                               onPickShelf: { m, sp, wh in addItem(m, sp, wh: wh) }) { m, sp in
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
  func addItem(_ m: ZCRow, _ sp: ZCRow?, wh: String = "") {
    let cells = s.stockCells()
    items.append(ZCPickItem(
      matUuid: m["uuid"]?.s ?? "", specUuid: sp?["uuid"]?.s ?? "",
      wh: wh.isEmpty ? ZCdefaultWh(s, m, sp, outbound: dir == "OUT", cells: cells) : wh,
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
        need[ZCshelfNeedKey(mat: item.matUuid, spec: key, wh: item.wh), default: 0] += item.qty
      }
    }
    if dir == "OUT" {
      for (k, qty) in need {
        let parts = k.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { continue }
        let cur = s.specAt(parts[0], parts[1], parts[2], sc)
        if ZCshelfOverQty(need: qty, stock: cur) {
          let m = s.materialsByUuid()[parts[0]]
          let sp = s.specRow(forKey: parts[1], matUuid: parts[0])
          msg = "库存不足：「\(m?["name"]?.s ?? "")」规格 \(m.map { ZCspecDisplayName(sp, $0) } ?? "")"
            + " 在货架 \(s.whName(parts[2])) 现有 \(ZCfmtQ(cur))\(m?["unit"]?.s ?? "")，"
            + "整单要从该货架出 \(ZCfmtQ(qty))，未提交"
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
          ZCMaterialPickerView(title: "添加工具", hideZeroStock: true,
                               shelfOut: true,
                               existingKeys: ZCpickShelfKeys(s, items),
                               onPickShelf: { m, sp, wh in addItem(m, sp, wh: wh) }) { m, sp in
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
          ZCPickItemRow(item: $item, sc: sc, outbound: true,
                        onAddShelf: {
                          let e = ZCaddAnotherShelf(s, items: &items, like: item)
                          if !e.isEmpty { msg = e }
                        }) {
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
  func addItem(_ m: ZCRow, _ sp: ZCRow?, wh: String = "") {
    items.append(ZCPickItem(
      matUuid: m["uuid"]?.s ?? "", specUuid: sp?["uuid"]?.s ?? "",
      wh: wh.isEmpty ? ZCdefaultWh(s, m, sp, outbound: true, cells: s.stockCells()) : wh))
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
      need[ZCshelfNeedKey(mat: item.matUuid, spec: key, wh: item.wh), default: 0] += item.qty
    }
    for (k, qty) in need {
      let parts = k.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
      guard parts.count == 3 else { continue }
      let cur = s.specAt(parts[0], parts[1], parts[2], sc)
      if ZCshelfOverQty(need: qty, stock: cur) {
        let m = s.materialsByUuid()[parts[0]]
        msg = "超过该货架可借：「\(m?["name"]?.s ?? "")」在货架 \(s.whName(parts[2])) 现有 "
          + "\(ZCfmtQ(cur))\(m?["unit"]?.s ?? "")，整单要借 \(ZCfmtQ(qty))，未提交"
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
          ZCMaterialPickerView(title: "添加药品", medOnly: true, hideZeroStock: true,
                               shelfOut: true,
                               existingKeys: ZCpickShelfKeys(s, items),
                               onPickShelf: { m, sp, wh in addItem(m, sp, wh: wh) }) { m, sp in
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
          ZCPickItemRow(item: $item, sc: sc, outbound: true,
                        onAddShelf: {
                          let e = ZCaddAnotherShelf(s, items: &items, like: item)
                          if !e.isEmpty { msg = e }
                        }) {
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
  func addItem(_ m: ZCRow, _ sp: ZCRow?, wh: String = "") {
    items.append(ZCPickItem(
      matUuid: m["uuid"]?.s ?? "", specUuid: sp?["uuid"]?.s ?? "",
      wh: wh.isEmpty ? ZCdefaultWh(s, m, sp, outbound: true, cells: s.stockCells()) : wh))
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
      need[ZCshelfNeedKey(mat: item.matUuid, spec: key, wh: item.wh), default: 0] += item.qty
    }
    for (k, qty) in need {
      let parts = k.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
      guard parts.count == 3 else { continue }
      let cur = s.specAt(parts[0], parts[1], parts[2], sc)
      if ZCshelfOverQty(need: qty, stock: cur) {
        let m = s.materialsByUuid()[parts[0]]
        msg = "库存不足：「\(m?["name"]?.s ?? "")」在货架 \(s.whName(parts[2])) 现有 \(ZCfmtQ(cur))\(m?["unit"]?.s ?? "")，整单要领 \(ZCfmtQ(qty))，未提交"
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

