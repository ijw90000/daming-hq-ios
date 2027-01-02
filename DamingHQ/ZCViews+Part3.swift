// ZCViews+Part3.swift —— 由 ZCViews.swift 机械拆分（原 6617 行拆 5 份，本份为原第 2683–3887 行），逻辑未改。
import SwiftUI
import UniformTypeIdentifiers
import CommonCrypto
import Security
import AVFoundation
import CryptoKit
#if canImport(Vision)
import Vision
#endif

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
            Button { note = "在线更新检查暂未接入：当前版本 11.98（出库选规格×货架、库存总量与安卓对齐）；iOS 新包由管理员发布后安装" } label: {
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
      Section("大明智仓管家 v11.98") {
        Text("物资档案、仓库档案、出入库点验、调拨、废旧处理、工具借还、药品领用、库存盘点、台账查询与多端云同步，与安卓版同一云端数据。")
          .font(.system(size: 14))
      }
      Section("更新日志") {
        Text("v11.98：出库/领用/工具借出按规格×货架拆行多选，每行带该货架库存、分别填量，超该货架库存拦下；单货架保持简单，入库不变；前台每 60 秒自动同步轮询（退后台停、回前台重新计时，未登录/同步中跳过，失败静默），与安卓 11.98 同口径。v11.97：库存总量与安卓对齐（重演去钳位、出库按可用量扣、已删仓守卫、盘点/调拨/清除逐行等价）。v11.96：规格库存对齐安卓（台账剩余/规格库存/剩余可借按本行规格、货位显示、启动自动同步、业务选规格、低库存分规格预警、登录设备与配对批准、云端任务密钥管理）。")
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

