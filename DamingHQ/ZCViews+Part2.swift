// ZCViews+Part2.swift —— 由 ZCViews.swift 机械拆分（原 6617 行拆 5 份，本份为原第 1355–2682 行），逻辑未改。
import SwiftUI
import UniformTypeIdentifiers
import CommonCrypto
import Security
import AVFoundation
import CryptoKit
#if canImport(Vision)
import Vision
#endif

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

