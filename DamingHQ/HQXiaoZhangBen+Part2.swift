// HQXiaoZhangBen+Part2.swift —— 由 HQXiaoZhangBen.swift 机械拆分（原第 1774–3010 行）：HQXiaoZhangBenPage 成员扩展，逻辑未改；跨文件引用的 private 成员已放宽为 internal。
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

  // MARK: 蓝顶栏（照安卓）+ 底栏五位中央大+
  var blueTopBar: some View {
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
  var bottomBar: some View {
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
  var pinSet: Bool { !pinHash.isEmpty }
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
  func lockNow() {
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
  var lockScreen: some View {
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
  func requireAuth(purpose: String, then: @escaping () -> Void) {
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
  func toggleHideAmount() {
    if hideAmount {
      // 显示金额要鉴权（设了隐私密码时），隐藏随时
      requireAuth(purpose: "showAmount") { hideAmount = false }
    } else {
      hideAmount = true
    }
  }
  var pinSheet: some View {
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

  func monthSwitcher(_ ym: Binding<String>) -> some View {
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
  var detailPage: some View {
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
  func weekdaySuffix(_ day: String) -> String {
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
  var calendarPage: some View {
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
  var chartPage: some View {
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
  var wageGross: Double {
    (Double(wBase) ?? 0) + wageOtPay + (Double(wBonus) ?? 0) + (Double(wOther) ?? 0)
  }
  var wageNet: Double {
    wageGross - (Double(wTax) ?? 0) - (Double(wSocial) ?? 0) - (Double(wDeduct) ?? 0)
  }
  var wagePage: some View {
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
  var wageSettingsCard: some View {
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

  var wageStatsCard: some View {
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
  var debtPage: some View {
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

}
