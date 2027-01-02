// HQXiaoZhangBen+Part4.swift —— 由 HQXiaoZhangBen.swift 机械拆分（原第 4216–5375 行）：HQXiaoZhangBenPage 成员扩展，逻辑未改；跨文件引用的 private 成员已放宽为 internal。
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

extension HQXiaoZhangBenPage {
  var recurrenceSheet: some View {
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
  func loadOnce() {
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
  func checkRecurrencesNow() {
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
  func commit(_ mutate: (inout [String: Any]) -> Void) {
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
  var exportPasswordSheet: some View {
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
  var importPasswordSheet: some View {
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
  func confirmPlainExport(_ kind: String) {
    requireAuth(purpose: "export") {
      DMSecondaryAuth.authenticate(reason: "明文导出账本前验证") { ok in
        guard ok else { msg = "⚠️ 鉴权未通过，未导出"; return }
        pendingPlainExport = kind
        showPlainExportConfirm = true
      }
    }
  }
  func doPlainExport() {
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
  func importPreview(_ data: Data, kind: String, fromEnvelope: Bool = false) -> String {
    if kind == "db" {
      let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xzb-import.db")
      defer { try? FileManager.default.removeItem(at: tmp) }  // 明文账本 db 用后即删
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
  func doImport() {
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
      defer { try? FileManager.default.removeItem(at: tmp) }  // 明文账本 db 用后即删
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
  func restoreAutoBackup() {
    let u = hqnDocURL("xzb-restore-autobackup.json")
    guard let data = try? Data(contentsOf: u), !data.isEmpty else {
      msg = "没有找到自动备份文件"; return
    }
    pendingImport = data
    pendingImportKind = "json"
    pendingImportInfo = "恢复上次自动备份：\n" + importPreview(data, kind: "json")
    showImportConfirm = true
  }
  func prepareCSVImport(_ data: Data) {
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
  func doCSVImport() {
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
  func askDelete(kind: String, id: Int, label: String, extra: String = "") {
    deleteKind = kind; deleteId = id; deleteLabel = label; deleteExtra = extra
    showDeleteConfirm = true
  }
  func performDelete() {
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
  func cancelPendingPhotos() {
    for f in pendingPhotoFiles { XZBPhotoStore.remove(file: f) }
    pendingPhotoFiles = []
  }

  // MARK: 明细增删改 / 预算
  func openNewRecord(day: String?) {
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
  func openEditRecord(_ r: [String: Any]) {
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
  func saveRecord() {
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
  func saveBudget(ledgerId: Int) {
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
  func addCategory() {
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
  func addLedger() {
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
  func renameLedger(_ id: Int) {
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
  func openNewRecurrence() {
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
  func openEditRecurrence(_ r: [String: Any]) {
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
  func toggleRecurrence(_ id: Int, _ on: Bool) {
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
  func scheduleDailyReminder() {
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
  func switchWageMonth(to ym: String) {
    if wageDirty && ym != wageLoadedMonth {
      pendingWageMonth = ym
      showWageSwitchConfirm = true
      return
    }
    wageMonth = ym
    loadWage(force: true)
    showWageForm = true
  }
  func loadWage(force: Bool = false) {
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
  func saveWage() {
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
  func deleteWage() {
    commit { s in
      s["months"] = hqnArr(s, "months").filter { hqnStr($0, "yearMonth") != wageMonth }
    }
    loadWage(force: true)
    msg = "✅ \(wageMonth) 工资已删除"
  }

  // MARK: 债务 / 还款 / 人情 / 照片
  func openNewDebt() {
    editingDebtId = 0
    dType = "receivable"; dParty = ""; dAmount = ""; dRepaid = ""; dNote = ""
    dStart = Date(); dDueText = ""
    cancelPendingPhotos(); sheetError = ""
    showDebtSheet = true
  }
  func openEditDebt(_ d: [String: Any]) {
    editingDebtId = Int(hqnNum(d, "id"))
    dType = hqnStr(d, "type"); dParty = hqnStr(d, "party")
    dAmount = hqnMoney(hqnNum(d, "amount")); dRepaid = hqnMoney(hqnNum(d, "repaid"))
    dNote = hqnStr(d, "note")
    dStart = hqnParseDate(hqnStr(d, "startDate")) ?? Date()
    dDueText = hqnStr(d, "dueDate")
    sheetError = ""
    showDebtSheet = true
  }
  func saveDebt() {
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
  func saveRepayment() {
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
  func openNewGift() {
    editingGiftId = 0
    gName = ""; gAmount = ""; gType = "gift_out"; gDate = Date()
    gReason = ""; gRelation = ""; gLedgerId = 0; gNote = ""
    cancelPendingPhotos(); sheetError = ""
    showGiftSheet = true
  }
  func openEditGift(_ g: [String: Any]) {
    editingGiftId = Int(hqnNum(g, "id"))
    gName = hqnStr(g, "name"); gAmount = hqnMoney(hqnNum(g, "amount"))
    gType = hqnStr(g, "type")
    gDate = hqnParseDate(hqnStr(g, "day")) ?? Date()
    gReason = hqnStr(g, "reason"); gRelation = hqnStr(g, "relation")
    gLedgerId = Int(hqnNum(g, "ledgerId")); gNote = hqnStr(g, "note")
    sheetError = ""
    showGiftSheet = true
  }
  func saveGift() {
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
  func addGiftOption(key: String) {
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
  func removeGiftOption(key: String, value: String) {
    commit { s in
      var p = s["prefs"] as? [String: Any] ?? [:]
      p[key] = hqnStrArr(p, key).filter { $0 != value }
      s["prefs"] = p
    }
  }
  func addPhoto(image: UIImage) {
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
