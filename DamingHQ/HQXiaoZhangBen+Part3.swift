// HQXiaoZhangBen+Part3.swift —— 由 HQXiaoZhangBen.swift 机械拆分（原第 3011–4215 行）：HQXiaoZhangBenPage 成员扩展，逻辑未改；跨文件引用的 private 成员已放宽为 internal。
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
  /// 照片条：缩略图点开大图、可删、相册/相机追加
  func photoStrip(kind: String, refId: Int, inSheet: Bool = false) -> some View {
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
  var mySubTitle: String {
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
  var myPage: some View {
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
  var recordSheet: some View {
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

  var debtSheet: some View {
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

  var repaySheet: some View {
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

  var giftSheet: some View {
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

}
