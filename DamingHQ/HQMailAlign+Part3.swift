// HQMailAlign+Part3.swift —— 由 HQMailAlign.swift 机械拆分（原 4965 行拆 4 份，本份为原第 2676–3852 行），逻辑未改。
import SwiftUI
import Foundation
import CommonCrypto
import UniformTypeIdentifiers
import Darwin
import LocalAuthentication

// MARK: - 锁屏（只在已开启 PIN 锁时出现；PIN + 可选指纹/人脸，不可用不放行）

struct HQMailLockView: View {
  let onUnlock: () -> Void
  @State private var pin = ""
  @State private var msg = ""
  @State private var failCount = UserDefaults.standard.integer(forKey: "hq-mail-pin-fails")
  @State private var lockUntil = UserDefaults.standard.double(forKey: "hq-mail-pin-lock-until")
  @State private var now = Date()
  private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

  var body: some View {
    VStack(spacing: 16) {
      Text("🔒")
        .font(.system(size: 44 * HQ_FS()))
      Text("邮箱大师已锁定")
        .font(.system(size: 20 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.ink)
      Text("输入 PIN 解锁（4-8 位）")
        .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
      SecureField("PIN", text: $pin)
        .keyboardType(.numberPad)
        .multilineTextAlignment(.center)
        .hqMailInput()
        .frame(maxWidth: 220)
      Button("解锁") { tryPin() }
        .font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(.white)
        .padding(.horizontal, 36).padding(.vertical, 13)
        .background(HQMailSkin.blue).cornerRadius(14)
        .disabled(now.timeIntervalSince1970 < lockUntil)
      if HQMailPin.biometricEnabled {
        // PIN 锁定期生物识别一并禁用，防绕过失败锁定
        Button(now.timeIntervalSince1970 < lockUntil
               ? "指纹 / 人脸解锁（锁定中，\(Int(lockUntil - now.timeIntervalSince1970)) 秒后可用）"
               : "指纹 / 人脸解锁") {
          if Date().timeIntervalSince1970 < lockUntil {
            msg = "失败次数过多，请 \(Int(lockUntil - Date().timeIntervalSince1970)) 秒后再试"
            return
          }
          HQMailBiometric.authenticate(reason: "解锁邮箱大师") { ok, err in
            if ok {
              failCount = 0; lockUntil = 0
              UserDefaults.standard.set(0, forKey: "hq-mail-pin-fails")
              UserDefaults.standard.set(0.0, forKey: "hq-mail-pin-lock-until")
              onUnlock()
            } else { msg = err }
          }
        }
        .foregroundColor(now.timeIntervalSince1970 < lockUntil ? HQMailSkin.sub : HQMailSkin.blue)
        .font(.system(size: 15 * HQ_FS(), weight: .semibold))
        .disabled(now.timeIntervalSince1970 < lockUntil)
      }
      if !msg.isEmpty {
        Text(msg).font(.system(size: 13 * HQ_FS()))
          .foregroundColor(HQMailSkin.danger)
          .multilineTextAlignment(.center)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(24)
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
    .onReceive(timer) { now = $0 }
  }

  private func tryPin() {
    if Date().timeIntervalSince1970 < lockUntil {
      msg = "失败次数过多，请 \(Int(lockUntil - Date().timeIntervalSince1970)) 秒后再试"
      return
    }
    if HQMailPin.verify(pin) {
      failCount = 0; lockUntil = 0
      UserDefaults.standard.set(0, forKey: "hq-mail-pin-fails")
      UserDefaults.standard.set(0.0, forKey: "hq-mail-pin-lock-until")
      pin = ""; msg = ""
      onUnlock()
    } else {
      failCount += 1
      UserDefaults.standard.set(failCount, forKey: "hq-mail-pin-fails")
      pin = ""
      if failCount >= 5 {
        lockUntil = Date().timeIntervalSince1970 + 30
        UserDefaults.standard.set(lockUntil, forKey: "hq-mail-pin-lock-until")
        failCount = 0
        UserDefaults.standard.set(0, forKey: "hq-mail-pin-fails")
        msg = "PIN 连续错 5 次，锁定 30 秒"
      } else {
        msg = "PIN 不对（已错 \(failCount) 次，5 次锁 30 秒）"
      }
    }
  }
}


// MARK: - 邮件详情 + 附件保存

struct HQMailDetailView: View {
  let message: HQMailMessage
  let account: HQMailAccount?
  var accounts: [HQMailAccount] = []
  @Environment(\.dismiss) private var dismiss
  @State private var busySection = ""
  @State private var msg = ""
  @State private var composePrefill: HQMailComposePrefill? = nil
  @State private var exportDoc = HQMailExportDocument()
  @State private var exportName = "附件"
  @State private var showExporter = false

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("关闭") { dismiss() }.foregroundColor(HQMailSkin.blue)
        Spacer()
        Text("邮件详情").font(.system(size: 16 * HQ_FS(), weight: .bold))
          .foregroundColor(HQMailSkin.ink)
        Spacer()
        Color.clear.frame(width: 36, height: 1)
      }.padding(14)
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          Text(message.subject)
            .font(.system(size: 18 * HQ_FS(), weight: .bold)).foregroundColor(HQMailSkin.ink)
            .textSelection(.enabled)
          HStack(spacing: 8) {
            HQMailPlatformBadge(platform: account?.platform ?? hqMailDetectPlatform(message.accountEmail))
            Text(message.accountEmail)
              .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.blue)
          }
          Text("发件人：\(message.from)\n时间：\(Self.fullDate(message.date))")
            .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
            .textSelection(.enabled)
          if let code = HQMailCodeExtract.extract(from: message) {
            Button {
              HQMailClipboard.copyCode(code)
              msg = "验证码已复制"
            } label: {
              Text("复制验证码 \(code)")
                .font(.system(size: 14 * HQ_FS(), weight: .bold))
                .foregroundColor(.white)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(HQMailSkin.blue).cornerRadius(999)
            }
          }
          HStack(spacing: 10) {
            HQMailSecondaryButton(title: "↩ 回复") {
              composePrefill = Self.replyPrefill(message)
            }
            HQMailSecondaryButton(title: "↪ 转发") {
              composePrefill = Self.forwardPrefill(message)
            }
          }
          Divider().background(HQMailSkin.line)
          Text(message.body.isEmpty
               ? (message.snippet == "正在读取正文…"
                  ? "正文还在读取，返回列表稍等一下再点开。"
                  : "(无正文)")
               : message.body)
            .font(.system(size: 15 * HQ_FS())).foregroundColor(HQMailSkin.ink)
            .textSelection(.enabled)
          if !message.error.isEmpty {
            Text("⚠ 这封邮件正文读取失败：\(message.error)")
              .font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQMailSkin.danger)
          }
          if !message.attachments.isEmpty {
            Text(account == nil
                 ? "附件（\(message.attachments.count)）：原账号已删除，附件下不了"
                 : "附件（\(message.attachments.count)）：点一下下载保存")
              .font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(HQMailSkin.blue)
            ForEach(message.attachments) { att in
              Button {
                download(att)
              } label: {
                HStack {
                  Text("📎 \(att.name)（\(Self.formatSize(att.sizeBytes))）")
                    .font(.system(size: 14 * HQ_FS())).foregroundColor(HQMailSkin.ink)
                    .lineLimit(2)
                  Spacer()
                  if busySection == att.section { ProgressView().tint(HQMailSkin.blue) }
                }
                .hqMailCard()
              }
              .disabled(!busySection.isEmpty || account == nil)
            }
          }
          if !msg.isEmpty {
            Text(msg).font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
          }
        }
        .padding(16)
      }
    }
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
    .hqMailPrivacyCover()
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
          .sheet(item: $composePrefill) { prefill in
            HQMailComposeView(accounts: accounts.isEmpty
                                ? (account.map { [$0] } ?? []) : accounts,
                              prefill: prefill)
          }
        Color.clear.frame(width: 0, height: 0)
          .fileExporter(isPresented: $showExporter, document: exportDoc,
                        contentType: .data, defaultFilename: exportName) { result in
            switch result {
            case .success: msg = "附件已保存到所选位置"
            case .failure(let e):
              let ns = e as NSError
              msg = (ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError)
                ? "已取消保存附件" : "保存附件失败：\(e.localizedDescription)"
            }
          }
      }
    }
  }

  static func senderAddress(_ from: String) -> String {
    if let lt = from.firstIndex(of: "<"), let gt = from.lastIndex(of: ">"), lt < gt {
      return String(from[from.index(after: lt)..<gt])
        .trimmingCharacters(in: .whitespaces)
    }
    return from.trimmingCharacters(in: .whitespaces)
  }
  static func replyPrefill(_ m: HQMailMessage) -> HQMailComposePrefill {
    let subj = m.subject.lowercased().hasPrefix("re:")
      ? m.subject : "Re: " + m.subject
    let quoted = m.body.split(separator: "\n", omittingEmptySubsequences: false)
      .map { "> " + $0 }.joined(separator: "\n")
    return HQMailComposePrefill(
      fromEmail: m.accountEmail, toAddr: senderAddress(m.from), ccAddr: "",
      subject: subj,
      bodyText: "\n\n--- 原邮件 ---\n发件人：\(m.from)\n时间：\(fullDate(m.date))\n主题：\(m.subject)\n\n" + quoted)
  }
  static func forwardPrefill(_ m: HQMailMessage) -> HQMailComposePrefill {
    let subj = (m.subject.lowercased().hasPrefix("fwd:")
                || m.subject.lowercased().hasPrefix("fw:"))
      ? m.subject : "Fwd: " + m.subject
    return HQMailComposePrefill(
      fromEmail: m.accountEmail, toAddr: "", ccAddr: "",
      subject: subj,
      bodyText: "\n\n--- 转发邮件 ---\n发件人：\(m.from)\n收件账号：\(m.accountEmail)\n时间：\(fullDate(m.date))\n主题：\(m.subject)\n\n" + m.body)
  }

  static func fullDate(_ date: Date) -> String {
    let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm"
    return df.string(from: date)
  }
  static func formatSize(_ bytes: Int) -> String {
    if bytes < 0 { return "大小未知" }
    if bytes < 1024 { return "\(bytes) B" }
    if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
    return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
  }

  private func download(_ att: HQMailAttachment) {
    guard let account else { msg = "账号已删除，无法下载附件"; return }
    busySection = att.section; msg = "正在下载 \(att.name)…"
    let uid = message.uid
    let folder = message.folder
    Task.detached(priority: .userInitiated) {
      do {
        let client = HQImapClient(account: account)
        try client.connectAndLogin()
        _ = try client.examineMailbox(folder)
        let data = try client.downloadAttachment(uid: uid, section: att.section, encoding: nil,
                                                 expectedEncodedBytes: att.encodedSizeBytes)
        client.logout()
        // 文件名清洗防穿越：只取末段、去控制字符/前导点、限长，空名兜底
        var safeName = (att.name as NSString).lastPathComponent
          .components(separatedBy: CharacterSet.controlCharacters).joined()
          .replacingOccurrences(of: "/", with: "_")
          .replacingOccurrences(of: "\\", with: "_")
          .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if safeName.isEmpty || safeName == "." || safeName == ".." { safeName = "附件" }
        if safeName.count > 120 { safeName = String(safeName.prefix(120)) }
        // fileExporter 选位置保存：不落临时明文文件、不走复制内容通道
        await MainActor.run {
          busySection = ""
          msg = "已下载 \(att.name)（\(Self.formatSize(data.count))），选保存位置"
          exportDoc = HQMailExportDocument(data: data)
          exportName = safeName
          showExporter = true
        }
      } catch {
        await MainActor.run {
          busySection = ""; msg = "附件下载失败：" + error.localizedDescription
        }
      }
    }
  }
}

struct HQMailShareItem: Identifiable { let url: URL; var id: String { url.path } }

struct HQMailShareSheet: UIViewControllerRepresentable {
  let url: URL
  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: [url], applicationActivities: nil)
  }
  func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - 写邮件（选发件账号；vi.gs 走 Resend，其余 SMTP）

struct HQMailComposePrefill: Identifiable {
  let id = UUID()
  var fromEmail = ""; var toAddr = ""; var ccAddr = ""
  var subject = ""; var bodyText = ""
}

struct HQMailComposeView: View {
  let accounts: [HQMailAccount]
  var prefill: HQMailComposePrefill? = nil
  @Environment(\.dismiss) private var dismiss
  @State private var fromEmail = ""
  @State private var toAddr = ""
  @State private var ccAddr = ""
  @State private var subject = ""
  @State private var bodyText = ""
  @State private var msg = ""
  @State private var busy = false
  @State private var draftRestored = false
  @State private var outgoing: [HQMailOutgoingAttachment] = []
  @State private var showAttachPicker = false

  // 27 位姐妹邮箱（内嵌独有加分项，保留）
  private let team: [(String, String)] = [
    ("奕晗", "1@vi.gs"), ("昕儿", "2@vi.gs"), ("若杉", "3@vi.gs"),
    ("小梧", "5@vi.gs"), ("柳柳", "6@vi.gs"), ("琪琪", "7@vi.gs"),
    ("晴晴", "8@vi.gs"), ("玖棠", "9@vi.gs"), ("梓宁", "10@vi.gs"),
    ("昭萱", "11@vi.gs"), ("若华", "12@vi.gs"), ("若英", "13@vi.gs"),
    ("芷兰", "15@vi.gs"), ("栀暖", "16@vi.gs"), ("扶光", "17@vi.gs"),
    ("令仪", "18@vi.gs"), ("映棠", "19@vi.gs"), ("春晖", "20@vi.gs"),
    ("嘉卉", "21@vi.gs"), ("华年", "22@vi.gs"), ("沅芷", "23@vi.gs"),
    ("若昭", "25@vi.gs"), ("昭芷", "26@vi.gs"), ("汀兰", "27@vi.gs"),
    ("沐葵", "w@vi.gs"), ("桐曦", "m@vi.gs"), ("栖梧", "0@ij.gs"),
  ]

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("取消") { dismiss() }.foregroundColor(HQMailSkin.blue).disabled(busy)
        Spacer()
        Text("写邮件").font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(HQMailSkin.ink)
        Spacer()
        Button(busy ? "发送中…" : "发送") { send() }
          .font(.system(size: 15 * HQ_FS(), weight: .bold)).foregroundColor(HQMailSkin.blue)
          .disabled(busy)
      }.padding(14)
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text("发件账号").font(.system(size: 13 * HQ_FS(), weight: .semibold))
            .foregroundColor(HQMailSkin.sub)
          Picker("发件账号", selection: $fromEmail) {
            ForEach(accounts) { acc in
              Text("\(acc.email)（\(acc.platform.label)\(acc.isViGs ? "·Resend" : "·SMTP")）")
                .tag(acc.email)
            }
          }
          .pickerStyle(.menu)
          .hqMailCard()
          TextField("收件人，多个用逗号/分号分隔", text: $toAddr)
            .autocapitalization(.none).disableAutocorrection(true)
            .keyboardType(.emailAddress).hqMailInput()
          TextField("抄送（可选），多个用逗号/分号分隔", text: $ccAddr)
            .autocapitalization(.none).disableAutocorrection(true)
            .keyboardType(.emailAddress).hqMailInput()
          TextField("主题", text: $subject).hqMailInput()
          TextEditor(text: $bodyText)
            .frame(minHeight: 160).padding(6)
            .background(HQMailSkin.card).cornerRadius(12)
            .foregroundColor(HQMailSkin.ink).font(.system(size: 15 * HQ_FS()))
            .overlay(alignment: .topLeading) {
              if bodyText.isEmpty {
                Text("正文").foregroundColor(HQMailSkin.sub.opacity(0.7))
                  .font(.system(size: 15 * HQ_FS()))
                  .padding(.horizontal, 11).padding(.vertical, 14)
                  .allowsHitTesting(false)
              }
            }
          HStack(spacing: 10) {
            HQMailSecondaryButton(title: "📎 添加附件（总计≤15MB）") {
              showAttachPicker = true
            }
            if draftRestored {
              HQMailSecondaryButton(title: "丢弃草稿") {
                HQMailDraftStore.clear()
                toAddr = ""; ccAddr = ""; subject = ""; bodyText = ""
                draftRestored = false; msg = "草稿已丢弃"
              }
            }
          }
          ForEach(outgoing) { att in
            HStack(spacing: 8) {
              Text("📎 \(att.name)（\(HQMailDetailView.formatSize(att.data.count))）")
                .font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.ink)
                .lineLimit(1)
              Spacer()
              Button("移除") { outgoing.removeAll { $0.id == att.id } }
                .font(.system(size: 13 * HQ_FS(), weight: .semibold))
                .foregroundColor(HQMailSkin.danger)
            }.hqMailCard()
          }
          if !msg.isEmpty {
            Text(msg).font(.system(size: 13 * HQ_FS())).foregroundColor(HQMailSkin.sub)
              .textSelection(.enabled)
          }
          Text("👭 团队邮箱（点按加入收件人）")
            .font(.system(size: 15 * HQ_FS(), weight: .bold)).foregroundColor(HQMailSkin.ink)
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
            ForEach(team, id: \.1) { person in
              let added = recipientList().contains(person.1)
              Button { addRecipient(person.1) } label: {
                VStack(spacing: 2) {
                  Text((added ? "✓ " : "") + person.0)
                    .font(.system(size: 14 * HQ_FS(), weight: .semibold))
                    .foregroundColor(added ? HQMailSkin.blue : HQMailSkin.ink)
                  Text(person.1).font(.system(size: 11 * HQ_FS()))
                    .foregroundColor(HQMailSkin.sub)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(added ? HQMailSkin.blueSoft : HQMailSkin.card).cornerRadius(12)
                .overlay(RoundedRectangle(cornerRadius: 12)
                  .stroke(added ? HQMailSkin.blue : HQMailSkin.line, lineWidth: 1))
              }
            }
          }
        }
        .padding(16)
      }
      HQMailPrimaryButton(title: busy ? "发送中…" : "发送邮件", disabled: busy) {
        send()
      }
      .padding(.horizontal, 16).padding(.bottom, 12)
    }
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
    .hqMailPrivacyCover()
    .background {
      Color.clear.frame(width: 0, height: 0)
        .fileImporter(isPresented: $showAttachPicker,
                      allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
          handleAttachPick(result)
        }
    }
    .onAppear {
      if let prefill, subject.isEmpty, bodyText.isEmpty, toAddr.isEmpty {
        fromEmail = accounts.contains { $0.email == prefill.fromEmail }
          ? prefill.fromEmail : (accounts.first?.email ?? "")
        toAddr = prefill.toAddr; ccAddr = prefill.ccAddr
        subject = prefill.subject; bodyText = prefill.bodyText
      } else if fromEmail.isEmpty {
        fromEmail = accounts.first?.email ?? ""
        // 无预填时恢复本地草稿（文件保护存储）
        if toAddr.isEmpty, subject.isEmpty, bodyText.isEmpty,
           let draft = HQMailDraftStore.load() {
          if accounts.contains(where: { $0.email == draft.fromEmail }) {
            fromEmail = draft.fromEmail
          }
          toAddr = draft.toAddr; ccAddr = draft.ccAddr
          subject = draft.subject; bodyText = draft.bodyText
          draftRestored = true
          msg = "已恢复上次未发完的草稿"
        }
      }
    }
    .onChange(of: toAddr) { _ in saveDraft() }
    .onChange(of: ccAddr) { _ in saveDraft() }
    .onChange(of: subject) { _ in saveDraft() }
    .onChange(of: bodyText) { _ in saveDraft() }
    .onChange(of: fromEmail) { _ in saveDraft() }
  }

  private func saveDraft() {
    guard prefill == nil, !busy else { return }
    HQMailDraftStore.save(HQMailDraft(fromEmail: fromEmail, toAddr: toAddr,
                                      ccAddr: ccAddr, subject: subject,
                                      bodyText: bodyText))
  }
  private func handleAttachPick(_ result: Result<[URL], Error>) {
    switch result {
    case .failure(let e):
      let ns = e as NSError
      msg = (ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError)
        ? "已取消添加附件" : "选附件失败：\(e.localizedDescription)"
    case .success(let urls):
      var total = outgoing.reduce(0) { $0 + $1.data.count }
      for url in urls {
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           total + size > HQMailSender.maxOutgoingAttachmentBytes {
          msg = "附件总大小超过 15MB，\(url.lastPathComponent) 未添加"; continue
        }
        let scoped = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if scoped { url.stopAccessingSecurityScopedResource() }
        guard let data else {
          msg = "读不到附件 \(url.lastPathComponent)，请存到「文件」App 后重选"; continue
        }
        guard total + data.count <= HQMailSender.maxOutgoingAttachmentBytes else {
          msg = "附件总大小超过 15MB，\(url.lastPathComponent) 未添加"; continue
        }
        total += data.count
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
          ?? "application/octet-stream"
        outgoing.append(HQMailOutgoingAttachment(
          name: url.lastPathComponent, data: data, mimeType: mime))
      }
      if !outgoing.isEmpty {
        msg = "已添加 \(outgoing.count) 个附件（共 \(HQMailDetailView.formatSize(total))）"
      }
    }
  }

  private func recipientList(_ raw: String? = nil) -> [String] {
    (raw ?? toAddr).split(whereSeparator: { $0 == "," || $0 == "，" || $0 == ";" || $0 == "；" || $0 == " " })
      .map { String($0).trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
  }
  private func addRecipient(_ addr: String) {
    var list = recipientList()
    if !list.contains(addr) { list.append(addr) }
    toAddr = list.joined(separator: ",")
  }

  private func send() {
    guard !busy, let account = accounts.first(where: { $0.email == fromEmail }) else {
      msg = "先选发件账号"; return
    }
    let to = recipientList()
    let cc = recipientList(ccAddr)
    if to.isEmpty { msg = "发信失败：先填收件人（或点下方团队邮箱加入）"; return }
    let bad = (to + cc).filter { !HQMailSender.isValidAddress($0) }
    if !bad.isEmpty {
      msg = "发信失败：收件人/抄送地址不对（\(bad.joined(separator: "、"))），不能含空格/换行/尖括号"
      return
    }
    if !HQMailSender.isValidAddress(account.email) {
      msg = "发信失败：发件账号邮箱格式不对，请在账号页修正"
      return
    }
    if subject.trimmingCharacters(in: .whitespaces).isEmpty &&
       bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      msg = "发信失败：主题和正文不能都空"; return
    }
    busy = true; msg = "发送中…"
    let subj = subject; let body = bodyText; let atts = outgoing
    Task.detached(priority: .userInitiated) {
      do {
        try HQMailSender.send(account: account, to: to, cc: cc, subject: subj,
                              body: body, attachments: atts)
        await MainActor.run {
          // 成功关页清表单+草稿防重复发送（busy 保持到关页，不给二次点）
          HQMailDraftStore.clear()
          toAddr = ""; ccAddr = ""; subject = ""; bodyText = ""; outgoing = []; msg = ""
          dismiss()
        }
      } catch {
        await MainActor.run {
          busy = false
          msg = "发信失败：" + error.localizedDescription
        }
      }
    }
  }
}

// MARK: - 查码（状态在父页持有：切页签不丢、轮询不断；网络错误重试不终止）

final class HQMailCodeState: ObservableObject {
  // 接码域名（2027-01-01 主人要求 13 个域名，与 cha-code-worker DOMAINS 一致）
  static let domains = ["vi.gs", "shiyijun.com", "fangdazhao.vip", "fushui.wang",
    "kesong.vip", "ij.gs", "zaa.win", "xwg.win", "xsn.win", "xwm.win",
    "xuweiming.com", "xuweiming.vip", "xuweiming.cn"]
  /// 尚未接通查码的域名（菜单与选中态明示，不装能查）
  static let unconnectedDomains: Set<String> = ["ij.gs", "xuweiming.cn"]
  @Published var domain: String {
    didSet { UserDefaults.standard.set(domain, forKey: "hq-mail-code-domain") }
  }
  @Published var input = ""
  @Published var code = ""
  @Published var from = ""
  @Published var subject = ""
  @Published var expiresLeft = 0
  @Published var status = ""
  // 结果区分类（照原查码站：warning 黄框 / error 红框 / info 蓝框）
  @Published var statusKind = "warning"
  @Published var queriedEmail = ""
  @Published var querying = false
  @Published var copied = false
  // 顶部 toast（照原查码站：复制/校验提示，2.4 秒自消）
  @Published var toastText = ""
  @Published var toastWarn = false
  private var generation = 0
  private var queryTask: Task<Void, Never>? = nil
  private var countdownTask: Task<Void, Never>? = nil
  private var expiresAt: Date? = nil  // 墙钟到期时刻，倒计时按它算不靠逐秒递减
  private var toastTask: Task<Void, Never>? = nil

  func showToast(_ text: String, warn: Bool = false) {
    toastText = text; toastWarn = warn
    toastTask?.cancel()
    toastTask = Task { @MainActor in
      try? await Task.sleep(nanoseconds: 2_400_000_000)
      if !Task.isCancelled { toastText = "" }
    }
  }

  init() {
    let saved = UserDefaults.standard.string(forKey: "hq-mail-code-domain") ?? "vi.gs"
    domain = Self.domains.contains(saved) ? saved : "vi.gs"
  }

  var expired: Bool { !code.isEmpty && expiresLeft <= 0 }

  // 前缀校验：字母/数字开头，可含 . _ -，最长 64；粘整邮箱时域名须在接码域名内
  static func validate(_ raw: String, selectedDomain: String)
    -> (local: String, domain: String, error: String) {
    let text = raw.trimmingCharacters(in: .whitespaces).lowercased()
    if text.isEmpty { return ("", selectedDomain, "请先输入前缀，例如 test456") }
    var local = text
    var useDomain = domains.contains(selectedDomain) ? selectedDomain : "vi.gs"
    if text.contains("@") {
      let parts = text.split(separator: "@", omittingEmptySubsequences: false)
      guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
        return ("", useDomain, "邮箱格式不对，只填前缀或填完整的接码邮箱")
      }
      local = String(parts[0])
      let d = String(parts[1])
      guard domains.contains(d) else {
        return ("", useDomain, "@\(d) 不是接码域名，请选下面域名或只填前缀")
      }
      useDomain = d
    }
    let pattern = "^[a-z0-9][a-z0-9._-]{0,63}$"
    if local.range(of: pattern, options: .regularExpression) == nil {
      return ("", useDomain, "前缀只能用字母、数字和 . _ -，且以字母或数字开头")
    }
    if local.hasSuffix(".") || local.contains("..") {
      return ("", useDomain, "前缀不能以 . 结尾，也不能有连续的 ..")
    }
    return (local, useDomain, "")
  }

  func startQuery() {
    if querying { return }
    let checked = Self.validate(input, selectedDomain: domain)
    if !checked.error.isEmpty {
      // 照原站：校验不过只弹 toast，不冲掉结果区已有内容
      showToast(checked.error, warn: true); return
    }
    domain = checked.domain
    let displayEmail = checked.local + "@" + checked.domain
    queriedEmail = displayEmail
    querying = true; copied = false
    status = ""; statusKind = "warning"
    code = ""; from = ""; subject = ""; expiresLeft = 0; expiresAt = nil
    if Self.unconnectedDomains.contains(checked.domain) {
      showToast("@\(checked.domain) 尚未接通查码，可能查不到", warn: true)
    }
    generation += 1
    let gen = generation
    countdownTask?.cancel()
    queryTask = Task { @MainActor in
      var attempts = 0
      var found: (code: String, from: String, subject: String, expiresIn: Int)? = nil
      var lastError = ""
      var rateLimited = false
      let deadline = Date().addingTimeInterval(120)
      while attempts < 24 && gen == generation && !Task.isCancelled && Date() < deadline {
        attempts += 1
        status = lastError.isEmpty
          ? "正在查询 \(displayEmail) · 每 5 秒查一次 · 已查 \(attempts)/24 次 · 最多 2 分钟"
          : "网络不稳（\(lastError)），正在重试 · 每 5 秒查一次 · 已查 \(attempts)/24 次 · 最多 2 分钟"
        do {
          if let r = try await Self.queryOnce(email: displayEmail) { found = r; break }
          lastError = ""
        } catch {
          // 一次网络错误不终止整轮：记下原因，下一轮继续查；
          // 429 限流例外：照原站立刻停，不再连查火上浇油
          if Task.isCancelled || gen != generation { break }
          lastError = String(error.localizedDescription.prefix(80))
          if lastError.contains("返回 429") { rateLimited = true; break }
        }
        if attempts < 24 && gen == generation && !Task.isCancelled {
          let remain = deadline.timeIntervalSinceNow
          if remain <= 0 { break }
          try? await Task.sleep(nanoseconds: UInt64(min(5, remain) * 1_000_000_000))
        }
      }
      guard gen == generation, !Task.isCancelled else { return }
      querying = false
      if let found {
        code = found.code; from = found.from; subject = found.subject
        expiresAt = Date().addingTimeInterval(Double(found.expiresIn))
        expiresLeft = found.expiresIn
        status = ""
        startCountdown(gen: gen)
      } else if rateLimited {
        statusKind = "warning"
        status = "查询太频繁：这个邮箱查得太多次了，请等 10 分钟再试。"
      } else if !lastError.isEmpty {
        statusKind = "error"
        status = "2 分钟内没查到（网络多次失败：\(lastError)），请检查网络后重试。"
      } else {
        statusKind = "warning"
        status = "暂未收到登录验证码：邮件可能还没到，或者验证码已超过 10 分钟保存期。请确认对方已发送，在收到验证码邮件后立刻回来再查一次。"
      }
    }
  }

  func stop() {
    generation += 1
    queryTask?.cancel()
    queryTask = nil
    querying = false
    statusKind = "info"
    status = "已停止查询。"
  }

  private func startCountdown(gen: Int) {
    countdownTask?.cancel()
    countdownTask = Task { @MainActor in
      // 墙钟倒计时：切后台/卡顿回来按到期时刻重算，不逐秒递减漂移
      while gen == generation && !Task.isCancelled {
        let left = expiresAt.map { Int(ceil($0.timeIntervalSinceNow)) } ?? 0
        expiresLeft = max(0, left)
        if left <= 0 { copied = false; break }
        try? await Task.sleep(nanoseconds: 500_000_000)
      }
    }
  }

  // 同源接口：cha-code-worker /api/code?email=（安卓 CodeApi.kt 同址）
  static func queryOnce(email: String) async throws
    -> (code: String, from: String, subject: String, expiresIn: Int)? {
    var comps = URLComponents(string: "https://cha-code-worker.ijw90000.workers.dev/api/code")
    comps?.queryItems = [URLQueryItem(name: "email", value: email)]
    guard let url = comps?.url else { throw HQNCError(text: "查码地址无效") }
    var req = URLRequest(url: url)
    req.timeoutInterval = 15
    req.cachePolicy = .reloadIgnoringLocalCacheData
    let (data, resp) = try await URLSession.shared.data(for: req)
    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
    if status < 200 || status >= 300 {
      let raw = String(data: data, encoding: .utf8) ?? ""
      throw HQNCError(text: "查码服务返回 \(status)\(raw.isEmpty ? "" : "：\(String(raw.prefix(120)))")")
    }
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw HQNCError(text: "查码服务返回无法解析")
    }
    if !HQNC.bool(root["found"]) { return nil }
    let exp = HQNC.int(root["expiresIn"])
    return (HQNC.str(root["code"]), HQNC.str(root["from"]),
            HQNC.str(root["subject"]), exp > 0 ? exp : 600)
  }
}

// 查码页布局复刻原独立查码站（私有仓 products/chama/v1.4.1/site/index.html，
// 手机端单列）：eyebrow 胶囊 → logo → 渐变标题 → 副题 → 白卡（输入框 /
// 获取按钮 / hint / 结果区）→ 页脚。13 域名选择嵌在输入框右侧（原站只有
// @vi.gs 一域名、无选择器，此为内嵌保留项）；原站「下载安卓 App」入口不
// 复刻（单独查码下架、内嵌不跳外部）。功能仍走 cha-code-worker 同接口。
enum HQChamaSkin {
  static let ink = Color(red: 0.11, green: 0.125, blue: 0.20)          // #1c2033
  static let titleDeep = Color(red: 0.165, green: 0.13, blue: 0.40)    // #2a2166
  static let purple = Color(red: 0.427, green: 0.369, blue: 0.988)     // #6d5efc
  static let purpleMid = Color(red: 0.545, green: 0.361, blue: 0.965)  // #8b5cf6
  static let purpleEnd = Color(red: 0.659, green: 0.333, blue: 0.969)  // #a855f7
  static let sky = Color(red: 0.055, green: 0.647, blue: 0.914)        // #0ea5e9
  static let sub = Color(red: 0.404, green: 0.427, blue: 0.51)         // #676d82
  static let hint = Color(red: 0.541, green: 0.561, blue: 0.639)       // #8a8fa3
  static let inputBg = Color(red: 0.969, green: 0.969, blue: 0.988)    // #f7f7fc
  static let inputLine = Color(red: 0.902, green: 0.898, blue: 0.949)  // #e6e5f2
  static let eyebrowInk = Color(red: 0.357, green: 0.129, blue: 0.71)   // #5b21b6
  static let codeInk = Color(red: 0.298, green: 0.114, blue: 0.573)    // #4c1d95
  static let green = Color(red: 0.082, green: 0.502, blue: 0.239)      // #15803d
  static let panelLine = Color(red: 0.867, green: 0.843, blue: 0.984)  // #ddd7fb
  static let dashLine = Color(red: 0.871, green: 0.859, blue: 0.941)   // #dedbf0
  static let metaLabel = Color(red: 0.545, green: 0.561, blue: 0.651)  // #8b8fa6
  static let metaInk = Color(red: 0.227, green: 0.247, blue: 0.333)    // #3a3f55
  static let footer = Color(red: 0.576, green: 0.596, blue: 0.671)     // #9398ab
}

struct HQMailCodeView: View {
  @ObservedObject var state: HQMailCodeState
  @FocusState private var inputFocused: Bool

  var body: some View {
    ZStack(alignment: .top) {
      ScrollView {
        VStack(spacing: 0) {
          hero
          card
          Text("验证码在服务端读取，仅提取邮件主题与正文中的验证码 · 仅保存 10 分钟 · 原邮件会转发到主邮箱，不会丢失")
            .font(.system(size: 12 * HQ_FS()))
            .foregroundColor(HQChamaSkin.footer)
            .multilineTextAlignment(.center)
            .padding(.top, 18)
          Text("注意：知道这个前缀的人都能查到它的验证码，只适合一次性 / 测试邮箱，不要用来收重要账号（银行、主邮箱）的验证码。")
            .font(.system(size: 12 * HQ_FS()))
            .foregroundColor(HQChamaSkin.footer)
            .multilineTextAlignment(.center)
            .padding(.top, 8)
        }
        .padding(.horizontal, 14).padding(.top, 28).padding(.bottom, 30)
        .frame(maxWidth: 680)
        .frame(maxWidth: .infinity)
      }
      if !state.toastText.isEmpty {
        HStack(spacing: 8) {
          Circle()
            .fill(state.toastWarn ? Color(red: 0.98, green: 0.675, blue: 0.078)
                                  : Color(red: 0.322, green: 0.769, blue: 0.102))
            .frame(width: 7, height: 7)
          Text(state.toastText)
            .font(.system(size: 14 * HQ_FS()))
            .foregroundColor(HQChamaSkin.ink)
        }
        .padding(.horizontal, 18).padding(.vertical, 9)
        .background(Color.white).cornerRadius(10)
        .shadow(color: Color.black.opacity(0.16), radius: 12, y: 4)
        .padding(.top, 10).padding(.horizontal, 20)
        .transition(.move(edge: .top).combined(with: .opacity))
      }
    }
    .animation(.easeOut(duration: 0.25), value: state.toastText)
    .background(
      LinearGradient(colors: [Color(red: 0.98, green: 0.976, blue: 1.0),
                              Color(red: 0.961, green: 0.965, blue: 0.988),
                              Color(red: 0.933, green: 0.949, blue: 1.0)],
                     startPoint: .top, endPoint: .bottom)
        .ignoresSafeArea()
    )
    // 切页签不停止：状态与轮询在父页的 HQMailCodeState 里保活
  }

  // hero：eyebrow 胶囊 / logo / 渐变标题 / 副题（居中）
  private var hero: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Circle()
          .fill(LinearGradient(colors: [HQChamaSkin.purple,
                                        Color(red: 0.22, green: 0.741, blue: 0.973)],
                               startPoint: .topLeading, endPoint: .bottomTrailing))
          .frame(width: 6, height: 6)
        Text("大明查码 · 验证码助手")
          .font(.system(size: 11.5 * HQ_FS(), weight: .semibold))
          .tracking(1)
          .foregroundColor(HQChamaSkin.eyebrowInk)
      }
      .padding(.horizontal, 14).padding(.vertical, 6)
      .background(Color.white.opacity(0.72)).cornerRadius(999)
      .overlay(RoundedRectangle(cornerRadius: 999)
        .stroke(HQChamaSkin.purpleMid.opacity(0.22), lineWidth: 1))
      if let logo = UIImage(named: "logo-chama") {
        Image(uiImage: logo).resizable().scaledToFill()
          .frame(width: 56, height: 56)
          .clipShape(RoundedRectangle(cornerRadius: 18))
          .shadow(color: HQChamaSkin.purple.opacity(0.34), radius: 16, y: 8)
          .padding(.top, 16).padding(.bottom, 16)
      }
      Text("大明查码")
        .font(.system(size: 27 * HQ_FS(), weight: .heavy))
        .foregroundStyle(LinearGradient(
          colors: [HQChamaSkin.titleDeep, HQChamaSkin.purple,
                   HQChamaSkin.purpleEnd, HQChamaSkin.sky],
          startPoint: .leading, endPoint: .trailing))
      Text("输入邮箱前缀并选域名，自动识别多语言邮件主题中的登录验证码")
        .font(.system(size: 13.5 * HQ_FS()))
        .foregroundColor(HQChamaSkin.sub)
        .multilineTextAlignment(.center)
        .padding(.top, 10)
    }
    .padding(.bottom, 24)
  }

  // 白卡：输入框（含 13 域名）→ 获取按钮 → hint → 结果区
  private var card: some View {
    VStack(alignment: .leading, spacing: 0) {
      emailInput
      fetchButton.padding(.top, 12)
      Text("支持完整邮箱或前缀（自动补全所选域名），可识别 30 多种语言验证码（含本地数字）")
        .font(.system(size: 12.5 * HQ_FS()))
        .foregroundColor(HQChamaSkin.hint)
        .padding(.top, 10).padding(.horizontal, 2)
      resultArea.padding(.top, 22)
    }
    .padding(18)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.white.opacity(0.84)).cornerRadius(22)
    .shadow(color: Color(red: 0.25, green: 0.18, blue: 0.55).opacity(0.18),
            radius: 24, y: 12)
  }

  private var emailInput: some View {
    HStack(spacing: 8) {
      Image(systemName: "envelope")
        .font(.system(size: 15 * HQ_FS()))
        .foregroundColor(HQChamaSkin.metaLabel)
      TextField("请输入邮箱前缀，例如 test123", text: $state.input)
        .font(.system(size: 15 * HQ_FS()))
        .foregroundColor(HQChamaSkin.ink)
        .autocapitalization(.none).disableAutocorrection(true)
        .keyboardType(.emailAddress)
        .submitLabel(.search)
        .focused($inputFocused)
        .onSubmit { state.startQuery() }
      if !state.input.isEmpty {
        Button {
          state.input = ""; inputFocused = true
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 16 * HQ_FS()))
            .foregroundColor(Color(red: 0.749, green: 0.761, blue: 0.831))
        }
        .accessibilityLabel("清除")
      }
      // 13 域名选择保留在输入框布局内（原站单域名无此件）
      Menu {
        ForEach(HQMailCodeState.domains, id: \.self) { d in
          Button { state.domain = d } label: {
            let suffix = HQMailCodeState.unconnectedDomains.contains(d) ? "（未接通）" : ""
            if d == state.domain { Label("@\(d)\(suffix)", systemImage: "checkmark") }
            else { Text("@\(d)\(suffix)") }
          }
        }
      } label: {
        HStack(spacing: 3) {
          Text("@\(state.domain)" + (HQMailCodeState.unconnectedDomains.contains(state.domain) ? " 未接通" : ""))
            .font(.system(size: 13.5 * HQ_FS(), weight: .semibold))
            .lineLimit(1)
          Image(systemName: "chevron.up.chevron.down")
            .font(.system(size: 10 * HQ_FS(), weight: .semibold))
        }
        .foregroundColor(HQChamaSkin.eyebrowInk)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(HQChamaSkin.purple.opacity(0.08)).cornerRadius(999)
        .fixedSize(horizontal: true, vertical: false)
      }
      .accessibilityLabel("选择接码域名，当前 \(state.domain)"
        + (HQMailCodeState.unconnectedDomains.contains(state.domain) ? "，尚未接通" : ""))
    }
    .padding(.horizontal, 14)
    .frame(height: 50)
    .background(inputFocused ? Color.white : HQChamaSkin.inputBg)
    .cornerRadius(13)
    .overlay(RoundedRectangle(cornerRadius: 13)
      .stroke(inputFocused ? Color(red: 0.545, green: 0.486, blue: 0.988)
                           : HQChamaSkin.inputLine,
              lineWidth: 1))
  }

  private var fetchButton: some View {
    Button {
      inputFocused = false
      state.startQuery()
    } label: {
      HStack(spacing: 8) {
        if state.querying {
          ProgressView().tint(.white).scaleEffect(0.85)
          Text("获取中")
        } else {
          Image(systemName: "checkmark.shield.fill")
            .font(.system(size: 15 * HQ_FS()))
          Text("获取验证码")
        }
      }
      .font(.system(size: 15 * HQ_FS(), weight: .semibold))
      .foregroundColor(.white)
      .frame(maxWidth: .infinity).frame(height: 50)
      .background(LinearGradient(
        colors: [HQChamaSkin.purple, HQChamaSkin.purpleMid, HQChamaSkin.purpleEnd],
        startPoint: .topLeading, endPoint: .bottomTrailing))
      .cornerRadius(13)
      .shadow(color: HQChamaSkin.purple.opacity(0.32), radius: 11, y: 5)
      .opacity(state.querying ? 0.75 : 1)
    }
    .disabled(state.querying)
  }

  // 结果区四态（照原站）：占位 / 连接中 / 验证码面板 / 彩色提示框
  @ViewBuilder
  private var resultArea: some View {
    if !state.code.isEmpty {
      codePanel
    } else if state.querying {
      VStack(spacing: 0) {
        ProgressView()
          .tint(HQChamaSkin.purple).scaleEffect(1.4)
          .padding(.bottom, 14)
        Text("正在连接邮箱…")
          .font(.system(size: 14 * HQ_FS(), weight: .medium))
          .foregroundColor(Color(red: 0.373, green: 0.392, blue: 0.471))
        Text(state.status.isEmpty ? "通常只需要几秒钟" : state.status)
          .font(.system(size: 12.5 * HQ_FS()))
          .foregroundColor(Color(red: 0.592, green: 0.612, blue: 0.69))
          .multilineTextAlignment(.center)
          .padding(.top, 4)
        // 内嵌轮询最长 2 分钟，保留停止入口（原站单次请求无此件）
        Button("停止查询") { state.stop() }
          .font(.system(size: 13 * HQ_FS(), weight: .semibold))
          .foregroundColor(HQChamaSkin.purple)
          .padding(.top, 12)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 34).padding(.horizontal, 20)
      .background(Color(red: 0.976, green: 0.976, blue: 1.0).opacity(0.7))
      .cornerRadius(16)
      .overlay(RoundedRectangle(cornerRadius: 16)
        .stroke(HQChamaSkin.dashLine,
                style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
    } else if !state.status.isEmpty {
      alertBox
    } else {
      VStack(spacing: 0) {
        Image(systemName: "envelope")
          .font(.system(size: 24 * HQ_FS()))
          .foregroundColor(Color(red: 0.69, green: 0.663, blue: 0.91))
          .padding(.bottom, 10)
        Text("输入邮箱，获取最新验证码")
          .font(.system(size: 14 * HQ_FS(), weight: .medium))
          .foregroundColor(Color(red: 0.373, green: 0.392, blue: 0.471))
        Text("验证码会显示在这里")
          .font(.system(size: 12.5 * HQ_FS()))
          .foregroundColor(Color(red: 0.592, green: 0.612, blue: 0.69))
          .padding(.top, 4)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 34).padding(.horizontal, 20)
      .background(Color(red: 0.976, green: 0.976, blue: 1.0).opacity(0.7))
      .cornerRadius(16)
      .overlay(RoundedRectangle(cornerRadius: 16)
        .stroke(HQChamaSkin.dashLine,
                style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
    }
  }

  private var codePanel: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        HStack(spacing: 6) {
          Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 14 * HQ_FS()))
          Text("已获取验证码")
            .font(.system(size: 12.5 * HQ_FS(), weight: .semibold))
        }
        .foregroundColor(HQChamaSkin.green)
        Spacer()
        Text(state.expired ? "已过期，请重新获取"
                           : "剩余 \(state.expiresLeft / 60):\(String(format: "%02d", state.expiresLeft % 60))")
          .font(.system(size: 11.5 * HQ_FS()))
          .foregroundColor(state.expired
            ? Color(red: 0.85, green: 0.22, blue: 0.22) : HQChamaSkin.purple)
          .padding(.horizontal, 9).padding(.vertical, 2)
          .background(Color.white.opacity(0.75)).cornerRadius(999)
          .overlay(RoundedRectangle(cornerRadius: 999)
            .stroke(Color(red: 0.867, green: 0.835, blue: 0.996), lineWidth: 1))
      }
      Text(state.code)
        .font(.system(size: 44 * HQ_FS(), weight: .heavy, design: .monospaced))
        .tracking(6)
        .foregroundColor(state.expired ? HQChamaSkin.metaLabel : HQChamaSkin.codeInk)
        .lineLimit(1).minimumScaleFactor(0.6)
        .textSelection(.disabled)
        .frame(maxWidth: .infinity)
        .padding(.top, 14).padding(.bottom, 16)
      Button {
        HQMailClipboard.copyCode(state.code)
        state.copied = true
        state.showToast("验证码已复制")
      } label: {
        HStack(spacing: 7) {
          Image(systemName: state.copied ? "checkmark" : "doc.on.doc")
            .font(.system(size: 12 * HQ_FS(), weight: .medium))
          Text(state.expired ? "验证码已过期"
                             : (state.copied ? "已复制" : "复制验证码"))
            .font(.system(size: 14 * HQ_FS(), weight: .medium))
        }
        .foregroundColor(HQChamaSkin.codeInk)
        .padding(.horizontal, 16).frame(height: 36)
        .background(Color.white.opacity(0.82)).cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10)
          .stroke(Color(red: 0.863, green: 0.839, blue: 0.984), lineWidth: 1))
      }
      .disabled(state.expired)
      // meta 上方虚线分隔（照原站 margin-top 18 / border-top dashed / padding-top 16）
      GeometryReader { geo in
        Path { path in
          path.move(to: CGPoint(x: 0, y: 0.5))
          path.addLine(to: CGPoint(x: geo.size.width, y: 0.5))
        }
        .stroke(Color(red: 0.847, green: 0.824, blue: 0.949),
                style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
      }
      .frame(height: 1)
      .padding(.top, 18).padding(.bottom, 16)
      // meta 网格：收件人 / 提示（照原站），发件与主题有则续排不丢信息
      VStack(spacing: 12) {
        HStack(alignment: .top, spacing: 18) {
          metaItem("收件人", state.queriedEmail.isEmpty
                   ? "\(state.input)@\(state.domain)" : state.queriedEmail)
          metaItem("提示", "验证码读后即删，请立刻复制使用")
        }
        if !state.from.isEmpty || !state.subject.isEmpty {
          HStack(alignment: .top, spacing: 18) {
            metaItem("发件人", state.from.isEmpty ? "—" : state.from)
            metaItem("主题", state.subject.isEmpty ? "—" : state.subject)
          }
        }
      }

    }
    .padding(16)
    .background(LinearGradient(
      colors: [Color(red: 0.965, green: 0.953, blue: 1.0),
               Color(red: 0.933, green: 0.957, blue: 1.0),
               Color(red: 0.961, green: 0.941, blue: 1.0)],
      startPoint: .topLeading, endPoint: .bottomTrailing))
    .cornerRadius(18)
    .overlay(RoundedRectangle(cornerRadius: 18)
      .stroke(HQChamaSkin.panelLine, lineWidth: 1))
  }

  private func metaItem(_ label: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(label)
        .font(.system(size: 11.5 * HQ_FS()))
        .foregroundColor(HQChamaSkin.metaLabel)
      Text(value)
        .font(.system(size: 12.8 * HQ_FS()))
        .foregroundColor(HQChamaSkin.metaInk)
        .textSelection(.enabled)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var alertBox: some View {
    let style: (bg: Color, line: Color, icon: Color, ink: Color, symbol: String, title: String) =
      state.statusKind == "error"
        ? (Color(red: 1.0, green: 0.949, blue: 0.941),
           Color(red: 1.0, green: 0.8, blue: 0.78),
           Color(red: 1.0, green: 0.302, blue: 0.31),
           Color(red: 0.361, green: 0.133, blue: 0.125),
           "xmark.circle.fill", "获取失败")
        : state.statusKind == "info"
        ? (Color(red: 0.902, green: 0.961, blue: 1.0),
           Color(red: 0.569, green: 0.792, blue: 1.0),
           Color(red: 0.086, green: 0.467, blue: 1.0),
           Color(red: 0.0, green: 0.227, blue: 0.549),
           "info.circle.fill", "提示")
        : (Color(red: 1.0, green: 0.984, blue: 0.902),
           Color(red: 1.0, green: 0.898, blue: 0.561),
           Color(red: 0.98, green: 0.675, blue: 0.078),
           Color(red: 0.38, green: 0.278, blue: 0.0),
           "exclamationmark.triangle.fill", "暂未收到登录验证码")
    return HStack(alignment: .top, spacing: 10) {
      Image(systemName: style.symbol)
        .font(.system(size: 16 * HQ_FS()))
        .foregroundColor(style.icon)
        .padding(.top, 1)
      VStack(alignment: .leading, spacing: 3) {
        Text(state.statusKind == "warning" && state.status.hasPrefix("查询太频繁")
             ? "查询太频繁" : style.title)
          .font(.system(size: 14 * HQ_FS(), weight: .semibold))
        Text(state.status)
          .font(.system(size: 13 * HQ_FS()))
          .lineSpacing(3)
      }
      .foregroundColor(style.ink)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 16).padding(.vertical, 14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(style.bg).cornerRadius(14)
    .overlay(RoundedRectangle(cornerRadius: 14)
      .stroke(style.line, lineWidth: 1))
  }
}

