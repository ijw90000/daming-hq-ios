// HQMailAlign+Part4.swift —— 由 HQMailAlign.swift 机械拆分（原 4965 行拆 4 份，本份为原第 3853–4965 行），逻辑未改。
import SwiftUI
import Foundation
import CommonCrypto
import UniformTypeIdentifiers
import Darwin
import LocalAuthentication

// MARK: - 验证器 TOTP

struct HQMailTotpView: View {
  let isVisible: Bool
  @State private var entries: [HQMailTotpEntry] = []
  @State private var now = Date()
  @State private var showAdd = false
  @State private var newLabel = ""
  @State private var newSecret = ""
  @State private var showSecret = false
  @State private var msg = ""
  @State private var sheetMsg = ""
  @State private var copiedLabel = ""
  @State private var pendingDelete: HQMailTotpEntry? = nil
  @State private var pendingOverwrite = false
  private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text("验证器：动态码按条目参数生成（默认 6 位/30 秒，otpauth 链接的位数/周期/算法会保留）。密钥只存在这台手机里，不会上传。")
            .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
          if entries.isEmpty {
            Text("还没有验证器条目，点下方添加。")
              .foregroundColor(HQMailSkin.sub).font(.system(size: 13 * HQ_FS()))
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.top, 24)
          }
          ForEach(entries) { entry in
            HStack(spacing: 12) {
              VStack(alignment: .leading, spacing: 2) {
                Text(entry.label)
                  .font(.system(size: 15 * HQ_FS(), weight: .semibold))
                  .foregroundColor(HQMailSkin.ink)
                Text("剩余 \(HQMailTotp.secondsRemaining(at: now, period: entry.period)) 秒 · \(entry.digits) 位/\(entry.period) 秒/\(entry.algorithm)")
                  .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.sub)
              }
              Spacer()
              Text(HQMailTotp.generate(entry.secret, at: now, digits: entry.digits, period: entry.period, algorithm: entry.algorithm) ?? "------")
                .font(.system(size: 30 * HQ_FS(), weight: .bold, design: .monospaced))
                .foregroundColor(HQMailSkin.blue)
              Button(copiedLabel == entry.label ? "已复制" : "复制") {
                if let c = HQMailTotp.generate(entry.secret, digits: entry.digits,
                                               period: entry.period, algorithm: entry.algorithm) {
                  HQMailClipboard.copyCode(c); copiedLabel = entry.label
                }
              }
              .font(.system(size: 13 * HQ_FS(), weight: .semibold))
              .foregroundColor(HQMailSkin.blue)
              Button("删除") { pendingDelete = entry }
                .font(.system(size: 13 * HQ_FS()))
                .foregroundColor(HQMailSkin.danger)
            }
            .hqMailCard()
          }
          if !msg.isEmpty {
            Text(msg).font(.system(size: 13 * HQ_FS()))
              .foregroundColor(HQMailSkin.sub)
          }
        }
        .padding(16)
      }
      HQMailPrimaryButton(title: "＋ 添加验证器") {
        sheetMsg = ""; showSecret = false; showAdd = true
      }
      .padding(.horizontal, 16).padding(.bottom, 12)
    }
    .onAppear { entries = HQMailStore.loadTotp() }
    .onChange(of: isVisible) { visible in
      // 账号页导入备份后切回来能看到新条目
      if visible { entries = HQMailStore.loadTotp() }
    }
    .onReceive(timer) { if isVisible { now = $0 } }
    // 呈现锚点：删除 alert 与添加 sheet 分挂独立锚点，防同视图多呈现哑火
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
              .alert("删除验证器？", isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } })) {
                Button("取消", role: .cancel) { pendingDelete = nil }
                Button("删除", role: .destructive) {
                  if let entry = pendingDelete {
                    entries.removeAll { $0.id == entry.id }
                    msg = HQMailStore.saveTotp(entries)
                      ? "已删除「\(entry.label)」"
                      : "删除没存进钥匙串，请重试（条目可能还在）"
                    if msg.hasPrefix("删除没") { entries = HQMailStore.loadTotp() }
                  }
                  pendingDelete = nil
                }
              } message: {
                Text("「\(pendingDelete?.label ?? "")」的密钥会从这台手机删掉，删了找不回来。确认你还有别处备份或已不需要。")
              }
        Color.clear.frame(width: 0, height: 0)
              .sheet(isPresented: $showAdd) {
                VStack(alignment: .leading, spacing: 14) {
                  Text("添加验证器")
                    .font(.system(size: 18 * HQ_FS(), weight: .bold))
                    .foregroundColor(HQMailSkin.ink)
                  Text("把密钥或 otpauth:// 链接粘进来，再起个名字。密钥只存这台手机。")
                    .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
                  HStack(spacing: 8) {
                    Group {
                      if showSecret {
                        TextField("密钥（大小写/空格/otpauth:// 都可粘）", text: $newSecret)
                      } else {
                        SecureField("密钥（大小写/空格/otpauth:// 都可粘）", text: $newSecret)
                      }
                    }
                    .autocapitalization(.none).disableAutocorrection(true).hqMailInput()
                    Button(showSecret ? "隐藏" : "显示") { showSecret.toggle() }
                      .font(.system(size: 13 * HQ_FS(), weight: .semibold))
                      .foregroundColor(HQMailSkin.blue)
                  }
                  TextField("名称，如 GitHub", text: $newLabel).hqMailInput()
                  if !sheetMsg.isEmpty {
                    Text(sheetMsg).font(.system(size: 13 * HQ_FS()))
                      .foregroundColor(HQMailSkin.danger)
                  }
                  HStack(spacing: 12) {
                    HQMailSecondaryButton(title: "取消") { showAdd = false }
                    HQMailPrimaryButton(title: "保存") { tryAddEntry() }
                  }
                  Spacer()
                }
                .padding(20)
                .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
                .alert("已有同名验证器", isPresented: $pendingOverwrite) {
                  Button("取消", role: .cancel) { pendingOverwrite = false }
                  Button("覆盖旧的") {
                    pendingOverwrite = false
                    saveEntry()
                  }
                } message: {
                  Text("已经有一个叫「\(newLabel.trimmingCharacters(in: .whitespaces))」的验证器，保存会覆盖它的密钥。确认这是同一个账号的新密钥再覆盖。")
                }
              }
      }
    }
  }

  private func tryAddEntry() {
    // otpauth 链接自动带出名称/参数，名称留空时用链接里的
    if let parsed = HQMailTotp.parseOtpAuth(newSecret),
       newLabel.trimmingCharacters(in: .whitespaces).isEmpty {
      newLabel = parsed.label
    }
    let label = newLabel.trimmingCharacters(in: .whitespaces)
    if label.isEmpty { sheetMsg = "先填名称（粘 otpauth 链接可自动带出）"; return }
    if !HQMailTotp.isValidSecret(newSecret) {
      sheetMsg = "密钥无效，检查一下粘贴内容"; return
    }
    if entries.contains(where: { $0.label == label }) {
      pendingOverwrite = true
      return
    }
    saveEntry()
  }

  private func saveEntry() {
    let label = newLabel.trimmingCharacters(in: .whitespaces)
    let parsed = HQMailTotp.parseOtpAuth(newSecret)
    var entry = parsed ?? HQMailTotpEntry(
      label: label, secret: HQMailTotp.normalizeSecret(newSecret))
    entry.label = label
    entries.removeAll { $0.label == label }
    entries.append(entry)
    guard HQMailStore.saveTotp(entries) else {
      entries = HQMailStore.loadTotp()
      sheetMsg = "没存进钥匙串，请重试（未保存）"
      return
    }
    newLabel = ""; newSecret = ""; sheetMsg = ""; showSecret = false
    msg = "已添加「\(label)」"
    showAdd = false
  }
}


// MARK: - 账号管理（顺序：说明 → 安全卡 → 导出/导入/检查更新 → 账号卡 → 底部添加大按钮）

struct HQMailAccountsView: View {
  @Binding var accounts: [HQMailAccount]
  let isVisible: Bool
  let onChanged: () -> Void
  @State private var showAdd = false
  @State private var editing: HQMailAccount? = nil
  @State private var msg = ""
  @State private var showImporter = false
  @State private var pendingImport: HQMailBackup.ImportResult? = nil
  @State private var importChanges: [String] = []
  @State private var showPlainConfirm = false
  @State private var plainConfirmText = ""
  @State private var exportDoc = HQMailExportDocument()
  @State private var exportName = "daming-mail-backup.json"
  @State private var showExporter = false
  @State private var updateAvailable = false
  @Environment(\.openURL) private var openURL
  // 加密备份：导出设口令 / 导入输口令（明文导出保留兼容安卓）
  @State private var showExportPass = false
  @State private var exportPass = ""
  @State private var exportPass2 = ""
  @State private var exportPassMsg = ""
  @State private var pendingEncrypted: Data? = nil
  @State private var showImportPass = false
  @State private var importPass = ""
  @State private var importPassMsg = ""
  @State private var checkingUpdate = false
  // 应用锁
  @State private var pinEnabled = HQMailPin.enabled && HQMailPin.hasPin
  @State private var pinBiometric = HQMailPin.biometricEnabled
  @State private var pinTimeout = HQMailPin.timeoutSec
  @State private var showSetPin = false
  @State private var setPinIsChange = false
  @State private var oldPin = ""
  @State private var newPin = ""
  @State private var newPin2 = ""
  @State private var pinSheetMsg = ""
  @State private var showDisableLock = false
  @State private var disablePin = ""
  @State private var disableMsg = ""
  @State private var ignorePinToggle = false

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text("账号只存这台手机：密码、授权码与发信 Key 加密保存在本机，不会上传。不限账号数量。")
            .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)

          securityCard
          backupRow
          accountCards

          if !msg.isEmpty {
            Text(msg).font(.system(size: 13 * HQ_FS()))
              .foregroundColor(HQMailSkin.sub)
              .textSelection(.enabled)
          }
        }
        .padding(16)
      }
      // 底部添加账号大按钮
      HQMailPrimaryButton(title: "＋ 添加账号") { showAdd = true }
        .padding(.horizontal, 16).padding(.bottom, 12)
    }
    .onAppear {
      accounts = HQMailStore.loadAccounts()
      setPinEnabled(HQMailPin.enabled && HQMailPin.hasPin)
      pinBiometric = HQMailPin.biometricEnabled
      pinTimeout = HQMailPin.timeoutSec
    }
    .onChange(of: isVisible) { visible in
      if visible {
        accounts = HQMailStore.loadAccounts()
        setPinEnabled(HQMailPin.enabled && HQMailPin.hasPin)
      }
    }
    // 呈现锚点：本页原有 4 sheet + 2 alert + fileImporter 同挂一视图，
    // SwiftUI 只可靠呈现一个、其余静默哑火（添加/编辑账号、导出警告、
    // 导入、设 PIN 都可能点了没反应）；现每个呈现挂独立 0 尺寸锚点。
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $showAdd) {
            HQMailAccountFormView(existing: nil) { saved in
              accounts = HQMailStore.loadAccounts()
              msg = saved; onChanged()
            }
          }
        Color.clear.frame(width: 0, height: 0)
          .sheet(item: $editing) { acc in
            HQMailAccountFormView(existing: acc) { saved in
              accounts = HQMailStore.loadAccounts()
              msg = saved; onChanged()
            }
          }
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $showExportPass) { exportPassSheet }
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $showPlainConfirm) { plainConfirmSheet }
        Color.clear.frame(width: 0, height: 0)
          .fileExporter(isPresented: $showExporter, document: exportDoc,
                        contentType: .json, defaultFilename: exportName) { result in
            switch result {
            case .success: msg = "备份已保存到所选位置"
            case .failure(let e):
              let ns = e as NSError
              msg = (ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError)
                ? "已取消保存备份" : "保存备份失败：\(e.localizedDescription)"
            }
          }
        Color.clear.frame(width: 0, height: 0)
          .fileImporter(isPresented: $showImporter,
                        allowedContentTypes: [.json, .data]) { result in
            handleImport(result)
          }
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $showImportPass) { importPassSheet }
        Color.clear.frame(width: 0, height: 0)
          .alert("导入前请确认", isPresented: Binding(
            get: { pendingImport != nil && !importChanges.isEmpty },
            set: { if !$0 { pendingImport = nil; importChanges = [] } })) {
            Button("取消", role: .cancel) { pendingImport = nil; importChanges = [] }
            Button("确认导入") {
              if let pending = pendingImport { applyImport(pending) }
              pendingImport = nil; importChanges = []
            }
          } message: {
            Text(importChanges.joined(separator: "\n") + "\n\n确认这些服务器地址是你自己的再导入。")
          }
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $showSetPin) { setPinSheet }
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $showDisableLock) { disableLockSheet }
      }
    }
  }

  private func setPinEnabled(_ value: Bool) {
    if pinEnabled != value {
      ignorePinToggle = true
      pinEnabled = value
    }
  }

  // 安全卡：凭据加密存本机 + 应用锁状态 + 开启/修改 PIN/超时/指纹人脸
  private var securityCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("安全")
        .font(.system(size: 16 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.ink)
      Text("密码与密钥加密保存在本机。应用锁\(pinEnabled ? "已开启：冷启动要解锁，离开超时后重锁" : "未开启：打开邮箱大师不用解锁")。")
        .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.sub)
      Toggle("开启应用锁（PIN 4-8 位，5 次失败锁 30 秒）", isOn: $pinEnabled)
        .foregroundColor(HQMailSkin.ink).font(.system(size: 14 * HQ_FS()))
        .tint(HQMailSkin.blue)
        .onChange(of: pinEnabled) { on in
          if ignorePinToggle { ignorePinToggle = false; return }
          if on {
            if HQMailPin.hasPin {
              HQMailPin.enabled = true
              HQMailPin.markUnlocked()
              msg = "应用锁已开启"
            } else {
              // 先设 PIN 再开启，开关先弹回
              setPinEnabled(false)
              setPinIsChange = false
              oldPin = ""; newPin = ""; newPin2 = ""; pinSheetMsg = ""
              showSetPin = true
            }
          } else if HQMailPin.enabled && HQMailPin.hasPin {
            // 关锁要先验身份，开关先弹回，验过才真关
            setPinEnabled(true)
            disablePin = ""; disableMsg = ""
            showDisableLock = true
          }
        }
      if HQMailPin.hasPin {
        Button("修改 PIN") {
          setPinIsChange = true
          oldPin = ""; newPin = ""; newPin2 = ""; pinSheetMsg = ""
          showSetPin = true
        }
        .foregroundColor(HQMailSkin.blue)
        .font(.system(size: 14 * HQ_FS(), weight: .semibold))
      }
      Toggle("允许指纹 / 人脸解锁", isOn: $pinBiometric)
        .foregroundColor(HQMailSkin.ink).font(.system(size: 14 * HQ_FS()))
        .tint(HQMailSkin.blue)
        .onChange(of: pinBiometric) { HQMailPin.biometricEnabled = $0 }
      HStack {
        Text("超时锁定").foregroundColor(HQMailSkin.ink)
          .font(.system(size: 14 * HQ_FS()))
        Spacer()
        Picker("", selection: $pinTimeout) {
          Text("立即").tag(0); Text("1 分钟").tag(60); Text("5 分钟").tag(300)
        }
        .pickerStyle(.segmented).frame(maxWidth: 220)
        .onChange(of: pinTimeout) { HQMailPin.timeoutSec = $0 }
      }
      Text("离开邮箱大师或切到后台超过这个时间，回来要重新解锁；没超时不重复锁。")
        .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.sub)
    }.hqMailCard()
  }

  // 导出 / 导入 / 检查更新 一行
  private var backupRow: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        HQMailSecondaryButton(title: "导出备份（加密）") {
          exportPass = ""; exportPass2 = ""; exportPassMsg = ""
          showExportPass = true
        }
        HQMailSecondaryButton(title: "导入备份") { showImporter = true }
        HQMailSecondaryButton(title: checkingUpdate ? "检查中…" : "检查更新",
                              disabled: checkingUpdate) { checkUpdate() }
      }
      if updateAvailable {
        HQMailPrimaryButton(title: "去更新（打开 m.vi.gs）") {
          if let url = URL(string: "https://m.vi.gs") { openURL(url) }
        }
      }
      Text("导出默认加密（口令至少 8 位封存）；明文导出只为兼容安卓，须在加密页二次强确认。导入按邮箱合并，备份里没有的密码/Key 不会覆盖本机已有的，同邮箱覆盖与服务器改动导入前先确认；加密备份导入时输导出时设的口令。")
        .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.sub)
    }
  }

  @ViewBuilder
  private var accountCards: some View {
    if accounts.isEmpty {
      Text("还没有账号，点下方按钮添加。")
        .foregroundColor(HQMailSkin.sub).font(.system(size: 13 * HQ_FS()))
    }
    ForEach(accounts) { acc in
      Button { editing = acc } label: {
        VStack(alignment: .leading, spacing: 5) {
          HStack(spacing: 8) {
            HQMailPlatformBadge(platform: acc.platform)
            Text(acc.email)
              .font(.system(size: 15 * HQ_FS(), weight: .semibold))
              .foregroundColor(HQMailSkin.ink).lineLimit(1)
            Spacer()
            Image(systemName: "chevron.right")
              .font(.system(size: 12 * HQ_FS(), weight: .semibold))
              .foregroundColor(HQMailSkin.sub)
          }
          Text("收信 \(acc.imapHost):\(acc.imapPort) · 发信 \(acc.smtpHost):\(acc.smtpPort)\(acc.smtpStartTls ? "（STARTTLS）" : "（TLS）")")
            .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.sub)
          Text(acc.isViGs
               ? "发信方式 Resend · Key \(acc.resendKey.isEmpty ? "未填" : "已加密存本机") · 收信走 Gmail 转发"
               : "发信方式 SMTP · 密码/授权码 \(acc.password.isEmpty ? "未填" : "已加密存本机")\(acc.resendKey.isEmpty ? "" : " · Resend Key 已存")")
            .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.sub)
          Text("点按改密码、改 Key、测试登录或删除")
            .font(.system(size: 11 * HQ_FS()))
            .foregroundColor(HQMailSkin.sub.opacity(0.75))
        }
        .hqMailCard()
      }
      .buttonStyle(.plain)
    }
  }

  // 设置/修改 PIN：修改时先验旧 PIN
  private var setPinSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(setPinIsChange ? "修改 PIN" : "设置 PIN 并开启应用锁")
        .font(.system(size: 18 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.ink)
      if setPinIsChange {
        SecureField("当前 PIN", text: $oldPin).keyboardType(.numberPad).hqMailInput()
      }
      SecureField("新 PIN（4-8 位数字）", text: $newPin)
        .keyboardType(.numberPad).hqMailInput()
      SecureField("再输一次新 PIN", text: $newPin2)
        .keyboardType(.numberPad).hqMailInput()
      if !pinSheetMsg.isEmpty {
        Text(pinSheetMsg).font(.system(size: 13 * HQ_FS()))
          .foregroundColor(HQMailSkin.danger)
      }
      HStack(spacing: 12) {
        HQMailSecondaryButton(title: "取消") {
          showSetPin = false; oldPin = ""; newPin = ""; newPin2 = ""
        }
        HQMailPrimaryButton(title: "保存 PIN") { savePin() }
      }
      Spacer()
    }
    .padding(20)
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
  }

  private func savePin() {
    if setPinIsChange && !HQMailPin.verify(oldPin) {
      pinSheetMsg = "当前 PIN 不对，改不了"; return
    }
    if !HQMailPin.isValidPin(newPin) { pinSheetMsg = "新 PIN 必须是 4-8 位数字"; return }
    if newPin != newPin2 { pinSheetMsg = "两次新 PIN 不一致"; return }
    guard HQMailPin.setPin(newPin) else {
      pinSheetMsg = "PIN 保存失败，请重试"; return
    }
    HQMailPin.enabled = true
    HQMailPin.markUnlocked()
    setPinEnabled(true)
    msg = setPinIsChange ? "PIN 已修改" : "PIN 已设置，应用锁已开启"
    showSetPin = false; oldPin = ""; newPin = ""; newPin2 = ""; pinSheetMsg = ""
  }

  // 关闭应用锁：先验 PIN 或指纹/人脸
  private var disableLockSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("关闭应用锁")
        .font(.system(size: 18 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.ink)
      Text("先确认是你本人：输当前 PIN，或用指纹/人脸验证。关掉后打开邮箱大师不用解锁。")
        .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
      SecureField("当前 PIN", text: $disablePin)
        .keyboardType(.numberPad).hqMailInput()
      if !disableMsg.isEmpty {
        Text(disableMsg).font(.system(size: 13 * HQ_FS()))
          .foregroundColor(HQMailSkin.danger)
      }
      HStack(spacing: 12) {
        HQMailSecondaryButton(title: "取消") {
          showDisableLock = false; disablePin = ""
        }
        HQMailPrimaryButton(title: "验证并关闭") {
          if HQMailPin.verify(disablePin) {
            finishDisableLock()
          } else {
            disableMsg = "PIN 不对，应用锁没关"
          }
        }
      }
      if HQMailPin.biometricEnabled {
        Button("用指纹 / 人脸验证") {
          HQMailBiometric.authenticate(reason: "关闭邮箱大师应用锁") { ok, err in
            if ok { finishDisableLock() } else { disableMsg = err }
          }
        }
        .foregroundColor(HQMailSkin.blue)
        .font(.system(size: 15 * HQ_FS(), weight: .semibold))
        .frame(maxWidth: .infinity)
      }
      Spacer()
    }
    .padding(20)
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
  }

  private func finishDisableLock() {
    HQMailPin.enabled = false
    setPinEnabled(false)
    HQMailPin.sessionUnlocked = false
    HQMailPin.sessionLeftAt = nil
    msg = "应用锁已关闭（PIN 还留着，重新开启不用重设）"
    showDisableLock = false; disablePin = ""; disableMsg = ""
  }

  private func checkUpdate() {
    checkingUpdate = true
    msg = "正在检查更新…"
    Task {
      var text = "检查更新失败：网络不通，稍后再点一次。当前邮箱大师 \(HQ_MAIL_ALIGN_VERSION)，随大明总部更新。"
      if let url = URL(string: "https://m.vi.gs/version.json") {
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let (data, resp) = try? await URLSession.shared.data(for: req),
           let status = (resp as? HTTPURLResponse)?.statusCode,
           (200..<300).contains(status),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
          let remote = HQNC.firstStr(obj, ["versionName", "version"])
          if !remote.isEmpty {
            let remoteClean = remote.hasPrefix("v") ? String(remote.dropFirst()) : remote
            let localClean = String(HQ_MAIL_ALIGN_VERSION.dropFirst())
                        let newer = Self.isNewer(remoteClean, than: localClean)
            text = newer
              ? "邮箱大师有新版 v\(remoteClean)（当前 \(HQ_MAIL_ALIGN_VERSION)），点下方「去更新」打开 m.vi.gs 更新大明总部。"
              : "邮箱大师已是最新版 \(HQ_MAIL_ALIGN_VERSION)。"
            await MainActor.run { updateAvailable = newer }
          }
        }
      }
      await MainActor.run {
        checkingUpdate = false
        msg = text
      }
    }
  }

  static func isNewer(_ a: String, than b: String) -> Bool {
    let pa = a.split(separator: ".").map { Int($0) ?? 0 }
    let pb = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(pa.count, pb.count) {
      let x = i < pa.count ? pa[i] : 0
      let y = i < pb.count ? pb[i] : 0
      if x != y { return x > y }
    }
    return false
  }

  // 加密导出设口令（口令不存本机、不进备份文件，忘了打不开）
  private var exportPassSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("加密导出备份")
        .font(.system(size: 18 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.ink)
      Text("给备份设一个口令（至少 8 位）：文件用口令加密封存，导入时要输同一个口令。口令不会存在手机里，忘了这份备份就打不开，请记牢或另行记下。")
        .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
      SecureField("备份口令（至少 8 位）", text: $exportPass).hqMailInput()
      SecureField("再输一次口令", text: $exportPass2).hqMailInput()
      if !exportPassMsg.isEmpty {
        Text(exportPassMsg).font(.system(size: 13 * HQ_FS()))
          .foregroundColor(HQMailSkin.danger)
      }
      HStack(spacing: 12) {
        HQMailSecondaryButton(title: "取消") {
          showExportPass = false; exportPass = ""; exportPass2 = ""
        }
        HQMailPrimaryButton(title: "加密导出") {
          if exportPass.count < 8 {
            exportPassMsg = "口令至少 8 位"; return
          }
          if exportPass != exportPass2 {
            exportPassMsg = "两次口令不一致"; return
          }
          let pass = exportPass
          showExportPass = false; exportPass = ""; exportPass2 = ""
          exportBackup(passphrase: pass)
        }
      }
      Button("改用明文导出（兼容安卓，含明文密码与密钥）") {
        showExportPass = false; exportPass = ""; exportPass2 = ""
        plainConfirmText = ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
          showPlainConfirm = true
        }
      }
      .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.danger)
      Spacer()
    }
    .padding(20)
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
  }

  // 明文导出二次强确认：警告 + 手输确认词才放行，不再一点即出
  private var plainConfirmSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("⚠️ 明文导出风险确认")
        .font(.system(size: 18 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.danger)
      Text("明文备份含全部账号密码、发信 Key 与验证器密钥明文。拿到文件的人就能登录你的邮箱和验证器。只能自己保存，绝不要发给任何人、不要存网盘/聊天记录。\n\n默认请用加密导出。只有确实要与安卓版互通时才继续。\n\n在下方输入「明文导出」四个字确认：")
        .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
      TextField("输入：明文导出", text: $plainConfirmText).hqMailInput()
        .autocapitalization(.none).disableAutocorrection(true)
      HStack(spacing: 12) {
        HQMailSecondaryButton(title: "取消，用加密导出") {
          showPlainConfirm = false; plainConfirmText = ""
        }
        HQMailPrimaryButton(title: "我知道风险，仍明文导出",
                            disabled: plainConfirmText != "明文导出") {
          showPlainConfirm = false; plainConfirmText = ""
          exportBackup()
        }
      }
      Spacer()
    }
    .padding(20)
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
  }

  // 加密备份导入输口令（口令错留在本页重试，不丢已选文件）
  private var importPassSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("这是加密备份")
        .font(.system(size: 18 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.ink)
      Text("输导出时设的口令解锁导入。口令不对不会改动本机任何账号。")
        .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
      SecureField("备份口令", text: $importPass).hqMailInput()
      if !importPassMsg.isEmpty {
        Text(importPassMsg).font(.system(size: 13 * HQ_FS()))
          .foregroundColor(HQMailSkin.danger)
      }
      HStack(spacing: 12) {
        HQMailSecondaryButton(title: "取消") {
          showImportPass = false; importPass = ""; pendingEncrypted = nil
          msg = "已取消导入加密备份"
        }
        HQMailPrimaryButton(title: "解锁并导入") { unlockEncryptedImport() }
      }
      Spacer()
    }
    .padding(20)
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
  }

  private func unlockEncryptedImport() {
    guard let data = pendingEncrypted else {
      showImportPass = false; return
    }
    do {
      let plain = try HQMailBackup.decryptImport(data, passphrase: importPass)
      let parsed = try HQMailBackup.parseImport(plain)
      showImportPass = false; importPass = ""; pendingEncrypted = nil
      let changes = importChangesFor(parsed)
      if changes.isEmpty {
        applyImport(parsed)
      } else {
        pendingImport = parsed; importChanges = changes
      }
    } catch {
      importPassMsg = error.localizedDescription
    }
  }

  // passphrase 非空走加密导出；nil 明文导出（兼容安卓）
  private func exportBackup(passphrase: String? = nil) {
    do {
      let data: Data
      if let passphrase {
        data = try HQMailBackup.exportEncryptedData(
          accounts: accounts, totp: HQMailStore.loadTotp(),
          passphrase: passphrase)
      } else {
        data = try HQMailBackup.exportData(accounts: accounts,
                                           totp: HQMailStore.loadTotp())
      }
      let df = DateFormatter(); df.dateFormat = "yyyyMMdd-HHmm"
      exportName = "daming-mail-backup-\(df.string(from: Date()))"
        + (passphrase == nil ? ".json" : "-encrypted.json")
      // fileExporter 选位置：不落临时明文文件、不走复制内容通道
      exportDoc = HQMailExportDocument(data: data)
      showExporter = true
      msg = passphrase == nil
        ? "明文备份已生成（含明文凭据，自己保存好），选保存位置"
        : "加密备份已生成（导入时输刚设的口令），选保存位置"
    } catch {
      msg = "导出失败：" + error.localizedDescription
    }
  }

  private func handleImport(_ result: Result<URL, Error>) {
    switch result {
    case .failure(let error):
      msg = "导入失败：" + error.localizedDescription
    case .success(let url):
      if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
         size > HQMailBackup.maxImportBytes {
        msg = "导入失败：备份文件太大（超过 5MB），已拒绝导入"; return
      }
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      do {
        let data = try Data(contentsOf: url)
        guard data.count <= HQMailBackup.maxImportBytes else {
          msg = "导入失败：备份文件太大（超过 5MB），已拒绝导入"; return
        }
        if HQMailBackup.isEncrypted(data) {
          // 加密包先问口令，解锁后走同一套合并/服务器改动确认
          pendingEncrypted = data
          importPass = ""; importPassMsg = ""
          showImportPass = true
          return
        }
        let parsed = try HQMailBackup.parseImport(data)
        let changes = importChangesFor(parsed)
        if changes.isEmpty {
          applyImport(parsed)
        } else {
          pendingImport = parsed; importChanges = changes
        }
      } catch {
        msg = "导入失败：" + error.localizedDescription
      }
    }
  }

  /// 服务器改动 + 验证器同名覆盖都要先确认，不静默覆盖
  private func importChangesFor(_ parsed: HQMailBackup.ImportResult) -> [String] {
    var lines = HQMailBackup.serverChanges(existing: accounts, imported: parsed.imported)
    let existingEmails = Set(accounts.map { $0.email })
    for item in parsed.imported where existingEmails.contains(item.account.email) {
      lines.append("账号 \(item.account.email) 已存在，导入会覆盖它的密码/Key（备份里为空的项保留本机原值）")
    }
    let existingLabels = Set(HQMailStore.loadTotp().map { $0.label })
    for entry in parsed.totpImported where existingLabels.contains(entry.label) {
      lines.append("验证器「\(entry.label)」已存在，导入会覆盖它的密钥")
    }
    return lines
  }

  private func applyImport(_ parsed: HQMailBackup.ImportResult) {
    var list = accounts
    var added = 0; var updated = 0; var kept = 0; var keychainFailed = 0
    var keptServers = 0
    for item in parsed.imported {
      // 备份里缺失/为空的密码或 Key 不覆盖本机已有值；有非空值才覆盖
      if !item.password.isEmpty {
        if !HQMailStore.setPassword(item.account.email, item.password) { keychainFailed += 1 }
      } else if !item.account.password.isEmpty { kept += 1 }
      if !item.resendKey.isEmpty {
        if !HQMailStore.setResendKey(item.account.email, item.resendKey) { keychainFailed += 1 }
      } else if !item.account.resendKey.isEmpty { kept += 1 }
      if let idx = list.firstIndex(where: { $0.email == item.account.email }) {
        let old = list[idx]
        let oldPreset = hqMailPreset(old.platform)
        let handEdited = old.platform == .other || old.imapHost != oldPreset.imapHost
          || old.smtpHost != oldPreset.smtpHost || old.imapPort != oldPreset.imapPort
          || old.smtpPort != oldPreset.smtpPort || old.smtpStartTls != oldPreset.smtpStartTls
        if handEdited {
          // 本机手改服务器不被导入覆盖，只更新凭据（上面已写钥匙串）
          keptServers += 1
        } else {
          list[idx] = item.account
        }
        updated += 1
      } else {
        list.append(item.account); added += 1
      }
    }
    HQMailStore.saveAccounts(list)
    accounts = list
    if !parsed.totpImported.isEmpty {
      var totp = HQMailStore.loadTotp()
      for entry in parsed.totpImported {
        totp.removeAll { $0.label == entry.label }
        totp.append(entry)
      }
      if !HQMailStore.saveTotp(totp) { keychainFailed += 1 }
    }
    msg = "导入完成：新增 \(added) 个、更新 \(updated) 个账号"
      + (parsed.totpImported.isEmpty ? "" : "、验证器 \(parsed.totpImported.count) 条")
      + (parsed.skipped > 0 ? "、跳过 \(parsed.skipped) 条无效" : "")
      + (keptServers > 0 ? "、\(keptServers) 个账号保留本机手改服务器" : "")
      + (kept > 0 ? "、备份缺失的密码/Key 已保留本机原值 \(kept) 处" : "")
      + (keychainFailed > 0 ? "；⚠️ \(keychainFailed) 处凭据没存进钥匙串，请重新导入或在账号页重填" : "")
      + (parsed.skippedReasons.isEmpty ? ""
         : "。跳过原因：" + parsed.skippedReasons.prefix(5).joined(separator: "；"))
    onChanged()
  }
}


// 添加/编辑账号表单（平台自动识别、自定义服务器、测试登录）
struct HQMailAccountFormView: View {
  let existing: HQMailAccount?
  let onSaved: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var email = ""
  @State private var password = ""
  @State private var resendKey = ""
  @State private var platform: HQMailPlatform = .other
  @State private var imapHost = ""; @State private var imapPort = "993"
  @State private var smtpHost = ""; @State private var smtpPort = "465"
  @State private var smtpStartTls = false
  @State private var msg = ""
  @State private var testing = false
  @State private var confirmDelete = false
  @State private var serverEdited = false  // 手改过服务器：预设/自动识别不再覆盖
  @State private var applyingPreset = false
  @State private var showOverwriteConfirm = false

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("取消") { dismiss() }.foregroundColor(HQMailSkin.blue)
        Spacer()
        Text(existing == nil ? "添加账号" : "账号设置")
          .font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(HQMailSkin.ink)
        Spacer()
        Color.clear.frame(width: 36, height: 1)
      }.padding(14)
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          TextField("邮箱", text: $email)
            .autocapitalization(.none).disableAutocorrection(true)
            .keyboardType(.emailAddress).hqMailInput()
            .disabled(existing != nil)
            .onChange(of: email) { v in
              if existing == nil { applyPreset(hqMailDetectPlatform(v.trimmingCharacters(in: .whitespaces).lowercased())) }
            }
          HStack {
            Text("平台：\(platform.label)")
              .font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(HQMailSkin.blue)
            Spacer()
            Picker("", selection: $platform) {
              ForEach(HQMailPlatform.allCases, id: \.self) { p in Text(p.label).tag(p) }
            }
            .pickerStyle(.menu)
            .onChange(of: platform) { applyPreset($0) }
          }.hqMailCard()
          Text(hqMailPreset(platform).hint)
            .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.sub)
          SecureField(existing == nil ? "密码 / 授权码（加密存本机）"
                                      : "新密码 / 授权码（留空不改）", text: $password)
            .autocapitalization(.none).disableAutocorrection(true).hqMailInput()
          if platform == .neteaseDomain || email.lowercased().hasSuffix("@vi.gs") {
            SecureField(existing == nil ? "Resend Key（加密存本机）"
                                        : "Resend Key（留空不改，填空格清空）", text: $resendKey)
              .autocapitalization(.none).disableAutocorrection(true).hqMailInput()
          }
          if platform == .other || serverEdited {
            Text(serverEdited && platform != .other
                 ? "服务器（已手改，切换平台/自动识别不会覆盖）" : "自定义服务器")
              .font(.system(size: 14 * HQ_FS(), weight: .bold))
              .foregroundColor(HQMailSkin.ink)
            HStack(spacing: 8) {
              TextField("IMAP 服务器", text: $imapHost)
                .autocapitalization(.none).disableAutocorrection(true).hqMailInput()
                .onChange(of: imapHost) { _ in if !applyingPreset { serverEdited = true } }
              TextField("端口", text: $imapPort).keyboardType(.numberPad)
                .frame(width: 84).hqMailInput()
                .onChange(of: imapPort) { _ in if !applyingPreset { serverEdited = true } }
            }
            HStack(spacing: 8) {
              TextField("SMTP 服务器", text: $smtpHost)
                .autocapitalization(.none).disableAutocorrection(true).hqMailInput()
                .onChange(of: smtpHost) { _ in if !applyingPreset { serverEdited = true } }
              TextField("端口", text: $smtpPort).keyboardType(.numberPad)
                .frame(width: 84).hqMailInput()
                .onChange(of: smtpPort) { _ in if !applyingPreset { serverEdited = true } }
            }
            if serverEdited && platform != .other {
              Button("恢复官方预设服务器") {
                serverEdited = false
                applyPreset(platform)
              }
              .font(.system(size: 13 * HQ_FS(), weight: .semibold))
              .foregroundColor(HQMailSkin.blue)
            }
            Toggle("SMTP 用 STARTTLS（587，如 Outlook）", isOn: $smtpStartTls)
              .foregroundColor(HQMailSkin.ink).font(.system(size: 14 * HQ_FS()))
              .tint(HQMailSkin.blue)
            Text("收信固定 IMAP over TLS（993 类隐式加密）；发信关 STARTTLS 时走隐式 TLS（465 类）。")
              .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.sub)
          } else {
            HStack(spacing: 8) {
              Text("收信 \(imapHost):\(imapPort) · 发信 \(smtpHost):\(smtpPort)\(smtpStartTls ? " STARTTLS" : " TLS")")
                .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.sub)
              Spacer()
              Button("手改服务器") { serverEdited = true }
                .font(.system(size: 13 * HQ_FS(), weight: .semibold))
                .foregroundColor(HQMailSkin.blue)
            }
          }
          if !msg.isEmpty {
            Text(msg).font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.ink)
              .textSelection(.enabled)
          }
          HStack(spacing: 12) {
            Button(testing ? "测试中…" : "测试登录") { testLogin() }
              .font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(HQMailSkin.blue)
              .frame(maxWidth: .infinity).padding(.vertical, 12)
              .background(HQMailSkin.card).cornerRadius(12)
              .disabled(testing)
            Button("保存") { save() }
              .font(.system(size: 15 * HQ_FS(), weight: .bold)).foregroundColor(.white)
              .frame(maxWidth: .infinity).padding(.vertical, 12)
              .background(HQMailSkin.blue).cornerRadius(12)
          }
          if existing != nil {
            if confirmDelete {
              HStack(spacing: 12) {
                Button("确认删除账号") { deleteAccount() }
                  .font(.system(size: 14 * HQ_FS(), weight: .bold)).foregroundColor(.white)
                  .frame(maxWidth: .infinity).padding(.vertical, 12)
                  .background(HQMailSkin.danger).cornerRadius(12)
                Button("取消") { confirmDelete = false }
                  .foregroundColor(HQMailSkin.ink).frame(maxWidth: .infinity).padding(.vertical, 12)
                  .background(HQMailSkin.card).cornerRadius(12)
              }
              Text("删除只删这台手机上的账号记录与凭据，不动邮箱服务器上的邮件。")
                .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.sub)
            } else {
              Button("删除账号") { confirmDelete = true }
                .foregroundColor(HQMailSkin.danger).font(.system(size: 14 * HQ_FS(), weight: .semibold))
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(HQMailSkin.card).cornerRadius(12)
            }
          }
        }
        .padding(16)
      }
    }
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
    .background {
      Color.clear.frame(width: 0, height: 0)
        .alert("同邮箱账号已存在", isPresented: $showOverwriteConfirm) {
          Button("取消", role: .cancel) {}
          Button("覆盖原账号", role: .destructive) { performSave() }
        } message: {
          Text("本机已有 \(email.trimmingCharacters(in: .whitespaces).lowercased())，保存会覆盖它的服务器设置与凭据。确认覆盖？")
        }
    }
    .onAppear {
      if let existing {
        applyingPreset = true
        email = existing.email; platform = existing.platform
        imapHost = existing.imapHost; imapPort = String(existing.imapPort)
        smtpHost = existing.smtpHost; smtpPort = String(existing.smtpPort)
        smtpStartTls = existing.smtpStartTls
        let preset = hqMailPreset(existing.platform)
        serverEdited = existing.platform == .other
          || existing.imapHost != preset.imapHost || existing.smtpHost != preset.smtpHost
          || existing.imapPort != preset.imapPort || existing.smtpPort != preset.smtpPort
          || existing.smtpStartTls != preset.smtpStartTls
        DispatchQueue.main.async { applyingPreset = false }
      }
    }
  }

  private func applyPreset(_ p: HQMailPlatform) {
    platform = p
    // 手改过的服务器不被预设/自动识别覆盖（点「恢复官方预设」才重置）
    if serverEdited { return }
    let preset = hqMailPreset(p)
    applyingPreset = true
    if p != .other {
      imapHost = preset.imapHost; imapPort = String(preset.imapPort)
      smtpHost = preset.smtpHost; smtpPort = String(preset.smtpPort)
      smtpStartTls = preset.smtpStartTls
    } else if imapHost.isEmpty {
      imapPort = "993"; smtpPort = "465"; smtpStartTls = false
    }
    DispatchQueue.main.async { applyingPreset = false }
  }

  private func buildAccount() -> HQMailAccount? {
    let mail = email.trimmingCharacters(in: .whitespaces).lowercased()
    guard HQMailSender.isValidAddress(mail) else {
      msg = "邮箱格式不对（不能含空格/换行，域名要带点）"; return nil
    }
    for host in [imapHost, smtpHost]
    where !host.trimmingCharacters(in: .whitespaces).isEmpty
        && !HQMailSender.isValidHost(host.trimmingCharacters(in: .whitespaces)) {
      msg = "服务器地址不对（不能含空格/换行，应为域名）"; return nil
    }
    if HQMailSender.hasCRLFOrControl(password)
        || HQMailSender.hasCRLFOrControl(resendKey) {
      msg = "密码/Key 不能含换行"; return nil
    }
    let iPort = Int(imapPort) ?? 993
    let sPort = Int(smtpPort) ?? 465
    guard (1...65535).contains(iPort), (1...65535).contains(sPort) else {
      msg = "端口不对（1-65535）"; return nil
    }
    if (platform == .other || serverEdited)
        && (imapHost.trimmingCharacters(in: .whitespaces).isEmpty ||
            smtpHost.trimmingCharacters(in: .whitespaces).isEmpty) {
      msg = "请手动填写 IMAP/SMTP 服务器"; return nil
    }
    return HQMailAccount(email: mail, platform: platform,
      imapHost: imapHost.trimmingCharacters(in: .whitespaces), imapPort: iPort,
      smtpHost: smtpHost.trimmingCharacters(in: .whitespaces), smtpPort: sPort,
      smtpStartTls: smtpStartTls)
  }

  private func testLogin() {
    guard let acc = buildAccount() else { return }
    // 测试用表单里刚填的凭据（不预存）；编辑时留空则用本机现值
    let passOverride = password.isEmpty ? nil : password
    let keyOverride = resendKey.trimmingCharacters(in: .whitespaces).isEmpty
      ? nil : resendKey.trimmingCharacters(in: .whitespaces)
    testing = true; msg = "正在测试登录…"
    Task.detached(priority: .userInitiated) {
      do {
        let ok = try HQMailSender.testLogin(account: acc, password: passOverride,
                                            resendKey: keyOverride)
        await MainActor.run { testing = false; msg = "✅ " + ok }
      } catch {
        await MainActor.run {
          testing = false; msg = "测试失败：" + error.localizedDescription
        }
      }
    }
  }

  private func save() {
    guard let acc = buildAccount() else { return }
    // 新增时同邮箱已存在：先确认覆盖，不静默盖掉原账号凭据
    if existing == nil,
       HQMailStore.loadAccounts().contains(where: { $0.email == acc.email }) {
      showOverwriteConfirm = true
      return
    }
    performSave()
  }
  private func performSave() {
    guard let acc = buildAccount() else { return }
    var list = HQMailStore.loadAccounts()
    let isNew = !list.contains { $0.email == acc.email }
    if isNew && password.isEmpty && resendKey.trimmingCharacters(in: .whitespaces).isEmpty {
      msg = acc.isViGs ? "先填 Resend Key（vi.gs 发信要用，只存本机）"
                       : "先填密码/授权码（加密存本机）"
      return
    }
    var keychainOk = true
    if !password.isEmpty { keychainOk = HQMailStore.setPassword(acc.email, password) && keychainOk }
    if resendKey == " " {
      keychainOk = HQMailStore.setResendKey(acc.email, "") && keychainOk
    } else if !resendKey.trimmingCharacters(in: .whitespaces).isEmpty {
      keychainOk = HQMailStore.setResendKey(
        acc.email, resendKey.trimmingCharacters(in: .whitespaces)) && keychainOk
    }
    guard keychainOk else {
      msg = "凭据没存进钥匙串，未保存，请重试"
      return
    }
    if let idx = list.firstIndex(where: { $0.email == acc.email }) {
      list[idx] = acc
    } else {
      list.append(acc)
    }
    HQMailStore.saveAccounts(list)
    onSaved(isNew ? "账号 \(acc.email) 已添加，凭据已加密存本机"
                  : "账号 \(acc.email) 已更新")
    dismiss()
  }

  private func deleteAccount() {
    guard let existing else { return }
    var list = HQMailStore.loadAccounts()
    list.removeAll { $0.email == existing.email }
    HQMailStore.saveAccounts(list)
    HQMailStore.deleteCredentials(existing.email)
    onSaved("账号 \(existing.email) 已删除（只删本机记录）")
    dismiss()
  }
}
