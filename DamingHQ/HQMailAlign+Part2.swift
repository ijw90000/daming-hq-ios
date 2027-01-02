// HQMailAlign+Part2.swift —— 由 HQMailAlign.swift 机械拆分（原 4965 行拆 4 份，本份为原第 1564–2675 行），逻辑未改。
import SwiftUI
import Foundation
import CommonCrypto
import UniformTypeIdentifiers
import Darwin
import LocalAuthentication

// MARK: - SMTP 发信（465 隐式 TLS / 587 STARTTLS 强制，AUTH LOGIN）

struct HQMailOutgoingAttachment: Identifiable, Equatable {
  var id = UUID()
  let name: String; let data: Data; let mimeType: String
}

enum HQMailSender {
  /// 主机名校验：拒空白/CRLF/控制字符/URL 残渣，只认域名或 IP 形态
  static func isValidHost(_ raw: String) -> Bool {
    let s = raw.trimmingCharacters(in: .whitespaces)
    guard s == raw, !s.isEmpty, s.count <= 253,
          !s.contains(where: { $0.isWhitespace || $0 == "/" || $0 == ":" || $0 == "@"
            || $0 == "?" || $0 == "#" || $0 == "<" || $0 == ">" || $0 == "\"" || $0 == "'" })
    else { return false }
    let labels = s.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2 else { return false }
    return labels.allSatisfy { label in
      !label.isEmpty && label.count <= 63
        && !label.hasPrefix("-") && !label.hasSuffix("-")
        && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }
  }
  static func hasCRLFOrControl(_ s: String) -> Bool {
    s.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" })
  }
  static let maxOutgoingAttachmentBytes = 15 * 1024 * 1024
  /// 地址校验：拒 CRLF/空白/尖括号注入（SMTP 命令与邮件头都拼地址）
  static func isValidAddress(_ raw: String) -> Bool {
    let s = raw.trimmingCharacters(in: .whitespaces)
    guard s == raw, !s.isEmpty, s.count <= 254,
          !s.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" || $0 == "," || $0 == ";" })
    else { return false }
    let parts = s.split(separator: "@", omittingEmptySubsequences: false)
    guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
          !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") else { return false }
    return true
  }
  static func send(account: HQMailAccount, to: [String], cc: [String] = [],
                   subject: String, body: String,
                   attachments: [HQMailOutgoingAttachment] = []) throws {
    guard isValidAddress(account.email), !hasCRLFOrControl(account.password),
          !hasCRLFOrControl(account.resendKey) else {
      throw HQNCError(text: "发件账号邮箱/密码/Key 含换行等非法字符，请在账号页修正后再发。")
    }
    let bad = (to + cc).filter { !isValidAddress($0) }
    guard !to.isEmpty, bad.isEmpty else {
      throw HQNCError(text: "收件人/抄送地址不对：\(bad.joined(separator: "、"))（不能含空格/换行/尖括号）")
    }
    let attachTotal = attachments.reduce(0) { $0 + $1.data.count }
    guard attachTotal <= maxOutgoingAttachmentBytes else {
      throw HQNCError(text: "附件总大小超过 15MB，已停止发送，请删减附件。")
    }
    let subject = subject.replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
    if account.isViGs {
      if account.resendKey.isEmpty {
        throw HQNCError(text: "请先在“账号”页点一下 \(account.email)，填写 Resend Key（只存本机）再发信。")
      }
      _ = try sendViaResend(from: account.email, key: account.resendKey,
                            to: to, cc: cc, subject: subject, body: body,
                            attachments: attachments)
      return
    }
    guard isValidHost(account.smtpHost) else {
      throw HQNCError(text: "发信服务器地址不对（不能含空格/换行），请在账号页修正后再发。")
    }
    let socket = HQMailSocket(host: account.smtpHost)
    defer { socket.close() }
    try socket.connect(port: account.smtpPort, implicitTLS: !account.smtpStartTls)
    try expect(socket, codes: [220])
    try smtpCommand(socket, "EHLO daminghq.local", codes: [250])
    if account.smtpStartTls {
      // 强制 STARTTLS，不许明文回退（照安卓 v1.9）
      try smtpCommand(socket, "STARTTLS", codes: [220])
      try socket.startTLS()
      try smtpCommand(socket, "EHLO daminghq.local", codes: [250])
    }
    try smtpCommand(socket, "AUTH LOGIN", codes: [334])
    try smtpCommand(socket, Data(account.email.utf8).base64EncodedString(), codes: [334])
    try smtpCommand(socket, Data(account.password.utf8).base64EncodedString(), codes: [235])
    try smtpCommand(socket, "MAIL FROM:<\(account.email)>", codes: [250])
    for rcpt in to + cc {
      try smtpCommand(socket, "RCPT TO:<\(rcpt)>", codes: [250, 251])
    }
    try smtpCommand(socket, "DATA", codes: [354])
    let dateFmt = DateFormatter()
    dateFmt.locale = Locale(identifier: "en_US_POSIX")
    dateFmt.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
    let subjectEncoded = "=?UTF-8?B?\(Data(subject.utf8).base64EncodedString())?="
    var payload = "From: <\(account.email)>\r\n"
    payload += "To: \(to.joined(separator: ", "))\r\n"
    if !cc.isEmpty { payload += "Cc: \(cc.joined(separator: ", "))\r\n" }
    payload += "Subject: \(subjectEncoded)\r\n"
    payload += "Date: \(dateFmt.string(from: Date()))\r\n"
    payload += "MIME-Version: 1.0\r\n"
    func b64Lines(_ data: Data) -> String {
      let b64 = data.base64EncodedString()
      var out = ""; var idx = b64.startIndex
      while idx < b64.endIndex {
        let next = b64.index(idx, offsetBy: 76, limitedBy: b64.endIndex) ?? b64.endIndex
        out += String(b64[idx..<next]) + "\r\n"
        idx = next
      }
      return out
    }
    if attachments.isEmpty {
      payload += "Content-Type: text/plain; charset=UTF-8\r\n"
      payload += "Content-Transfer-Encoding: base64\r\n\r\n"
      payload += b64Lines(Data(body.utf8))
    } else {
      let boundary = "hqmail-" + UUID().uuidString
      payload += "Content-Type: multipart/mixed; boundary=\"\(boundary)\"\r\n\r\n"
      payload += "--\(boundary)\r\n"
      payload += "Content-Type: text/plain; charset=UTF-8\r\n"
      payload += "Content-Transfer-Encoding: base64\r\n\r\n"
      payload += b64Lines(Data(body.utf8))
      for att in attachments {
        // 文件名拒 CRLF/引号注入；非 ASCII 走 RFC 2231 filename*
        let safeName = att.name
          .components(separatedBy: CharacterSet.controlCharacters).joined()
          .replacingOccurrences(of: "\"", with: "_")
          .replacingOccurrences(of: "\\", with: "_")
        let mime = att.mimeType.contains("/") && !hasCRLFOrControl(att.mimeType)
          ? att.mimeType : "application/octet-stream"
        let encodedName = safeName.addingPercentEncoding(
          withAllowedCharacters: CharacterSet.alphanumerics.union(
            CharacterSet(charactersIn: "!#$&+-.^_`|~"))) ?? "attachment"
        payload += "--\(boundary)\r\n"
        payload += "Content-Type: \(mime); name*=UTF-8''\(encodedName)\r\n"
        payload += "Content-Transfer-Encoding: base64\r\n"
        payload += "Content-Disposition: attachment; filename*=UTF-8''\(encodedName)\r\n\r\n"
        payload += b64Lines(att.data)
      }
      payload += "--\(boundary)--\r\n"
    }
    payload += ".\r\n"
    try socket.send(payload)
    try expect(socket, codes: [250])
    _ = try? smtpCommand(socket, "QUIT", codes: [221])
  }

  private static func smtpCommand(_ socket: HQMailSocket, _ cmd: String, codes: [Int]) throws {
    guard !hasCRLFOrControl(cmd) else {
      throw HQNCError(text: "发信命令含换行，已拒绝发送（请检查邮箱/密码）")
    }
    try socket.send(cmd + "\r\n")
    try expect(socket, codes: codes)
  }

  private static func expect(_ socket: HQMailSocket, codes: [Int]) throws {
    var lastLine = ""
    while true {
      guard let line = try socket.readLine() else {
        throw HQNCError(text: "SMTP 连接被服务器关闭")
      }
      lastLine = line
      // 多行回复：250-... 直到 250<space>
      if line.count >= 4, let code = Int(line.prefix(3)) {
        let sep = line[line.index(line.startIndex, offsetBy: 3)]
        if sep == "-" { continue }
        if codes.contains(code) { return }
        throw HQNCError(text: "SMTP 失败：\(String(line.prefix(180)))")  // 服务器回复不含本机密码（AUTH 只发 base64）
      }
      if !line.isEmpty { continue }
      throw HQNCError(text: "SMTP 回复无法解析：\(String(lastLine.prefix(120)))")
    }
  }

  // Resend HTTPS API（照安卓 ResendApi.kt），返回 Resend id
  static func sendViaResend(from: String, key: String, to: [String], cc: [String] = [],
                            subject: String, body: String,
                            attachments: [HQMailOutgoingAttachment] = []) throws -> String {
    guard !to.isEmpty, isValidAddress(from),
          (to + cc).allSatisfy({ isValidAddress($0) }) else {
      throw HQNCError(text: "请填写正确的收件人/抄送邮箱")
    }
    let cleanKey = key.trimmingCharacters(in: .whitespaces)
    guard !cleanKey.isEmpty, !cleanKey.contains(where: { $0.isWhitespace }),
          !hasCRLFOrControl(cleanKey) else {
      throw HQNCError(text: "Resend Key 格式不对（含空格/换行），请在账号页修正。")
    }
    guard let url = URL(string: "https://api.resend.com/emails") else {
      throw HQNCError(text: "Resend 地址无效")
    }
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.timeoutInterval = 30
    req.setValue("Bearer " + cleanKey, forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    var obj: [String: Any] = ["from": from, "to": to, "subject": subject, "text": body]
    if !cc.isEmpty { obj["cc"] = cc }
    if !attachments.isEmpty {
      obj["attachments"] = attachments.map { att in
        ["filename": att.name
           .components(separatedBy: CharacterSet.controlCharacters).joined(),
         "content": att.data.base64EncodedString()] as [String: Any]
      }
    }
    req.httpBody = try JSONSerialization.data(withJSONObject: obj)
    let sem = DispatchSemaphore(value: 0)
    var resultData: Data?; var status = 0; var resultError: Error?
    URLSession.shared.dataTask(with: req) { data, resp, error in
      resultData = data; resultError = error
      status = (resp as? HTTPURLResponse)?.statusCode ?? 0
      sem.signal()
    }.resume()
    sem.wait()
    if let resultError { throw resultError }
    let root: Any = resultData.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? ""
    if status >= 200 && status < 300 {
      let d = HQNC.dict(root, ["data"])
      return HQNC.firstStr(d, ["id", "messageId"])
    }
    let msg = HQNC.errText(root, status: status)
    throw HQNCError(text: "Resend 发信失败（\(status)）：\(msg.isEmpty ? "请检查 Resend Key 是否正确、vi.gs 是否已验证" : msg)")
  }

  // 测试登录：vi.gs 测 Resend Key 是否已填；其余 IMAP LOGIN（照安卓）
  static func testLogin(account: HQMailAccount, password: String? = nil,
                        resendKey: String? = nil) throws -> String {
    guard isValidAddress(account.email),
          !hasCRLFOrControl(password ?? account.password),
          !hasCRLFOrControl(resendKey ?? account.resendKey),
          account.isViGs || isValidHost(account.imapHost) else {
      throw HQNCError(text: "邮箱/服务器/密码/Key 含换行等非法字符，请修正后再试。")
    }
    if account.isViGs {
      if (resendKey ?? account.resendKey).isEmpty {
        throw HQNCError(text: "vi.gs 不走网易登录：请先填 Resend Key（发信走 Resend），收信走 Gmail 转发。")
      }
      return "Resend Key 已填（发信走 Resend，收信走 Gmail 转发）"
    }
    let client = HQImapClient(account: account, passwordOverride: password)
    try client.connectAndLogin()
    client.logout()
    return "登录成功"
  }
}

// MARK: - 备份导入/导出（兼容安卓 Backup.kt formatVersion 1）

enum HQMailBackup {
  static let formatVersion = 1
  static let maxImportBytes = 5 * 1024 * 1024

  static func exportData(accounts: [HQMailAccount], totp: [HQMailTotpEntry]) throws -> Data {
    let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let obj: [String: Any] = [
      "app": "daming-mail",
      "formatVersion": formatVersion,
      "exportedAt": df.string(from: Date()),
      "accounts": accounts.map { acc in
        [
          "email": acc.email, "password": acc.password, "platform": acc.platform.rawValue,
          "imapHost": acc.imapHost, "imapPort": acc.imapPort,
          "smtpHost": acc.smtpHost, "smtpPort": acc.smtpPort,
          "smtpStartTls": acc.smtpStartTls, "resendApiKey": acc.resendKey,
        ] as [String: Any]
      },
      "totp": totp.map { ["label": $0.label, "secret": $0.secret,
                          "digits": $0.digits, "period": $0.period,
                          "algorithm": $0.algorithm, "issuer": $0.issuer,
                          "account": $0.account] as [String: Any] },
    ]
    return try JSONSerialization.data(withJSONObject: obj,
                                      options: [.prettyPrinted, .sortedKeys])
  }

  // 加密导出：口令 -> PBKDF2-HMAC-SHA256（310000 次，与密匣同参）-> AES-256-GCM
  // 封内层 v1 明文 JSON；外层只留盐/参数/密文。安卓旧版读不了加密包（无 accounts
  // 会报错拒绝，不会误导入），要与安卓互通仍选明文导出。
  static let encAad = "daming-mail/backup/v1"
  static let encIterations = 310_000

  static func exportEncryptedData(accounts: [HQMailAccount],
                                  totp: [HQMailTotpEntry],
                                  passphrase: String) throws -> Data {
    guard passphrase.count >= 8 else {
      throw HQNCError(text: "备份口令至少 8 位")
    }
    let plain = try exportData(accounts: accounts, totp: totp)
    let salt = MXCrypto.newSaltB64()
    guard let key = MXCrypto.deriveKey(password: passphrase, saltB64: salt,
                                       iterations: encIterations),
          let packed = MXCrypto.encryptBytes(key: key, plaintext: plain, aad: encAad)
    else { throw HQNCError(text: "加密失败，请重试") }
    let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let obj: [String: Any] = [
      "app": "daming-mail",
      "formatVersion": formatVersion,
      "encrypted": true,
      "encVersion": 1,
      "kdf": "PBKDF2-HMAC-SHA256",
      "iterations": encIterations,
      "salt": salt,
      "cipher": "AES-256-GCM",
      "exportedAt": df.string(from: Date()),
      "data": packed,
    ]
    return try JSONSerialization.data(withJSONObject: obj,
                                      options: [.prettyPrinted, .sortedKeys])
  }

  // 是否加密备份包（导入时先判，加密包要先问口令再走 parseImport）
  static func isEncrypted(_ data: Data) -> Bool {
    guard data.count <= maxImportBytes,
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return false }
    return HQNC.bool(root["encrypted"]) && !HQNC.str(root["data"]).isEmpty
  }

  // 口令解密加密包 -> 内层 v1 明文 JSON；口令错/包被改动 GCM 校验必失败
  static func decryptImport(_ data: Data, passphrase: String) throws -> Data {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          HQNC.bool(root["encrypted"]) else {
      throw HQNCError(text: "这不是加密备份文件")
    }
    if HQNC.int(root["encVersion"] ?? 1) > 1 {
      throw HQNCError(text: "这份加密备份是新版 App 导出的，请先升级大明总部再导入")
    }
    let iterations = HQNC.int(root["iterations"] ?? encIterations)
    // 迭代次数界 100k–2M 防弱化/拖死；盐长 16–64 字节校验
    guard (100_000...2_000_000).contains(iterations),
          let saltData = Data(base64Encoded: HQNC.str(root["salt"])),
          (16...64).contains(saltData.count),
          let key = MXCrypto.deriveKey(password: passphrase,
                                       saltB64: HQNC.str(root["salt"]),
                                       iterations: iterations) else {
      throw HQNCError(text: "加密备份参数不对，无法解密")
    }
    do {
      return try MXCrypto.decryptBytes(key: key, packedB64: HQNC.str(root["data"]),
                                       aad: encAad)
    } catch {
      throw HQNCError(text: "口令不对，或备份文件已损坏")
    }
  }

  struct Imported {
    var account: HQMailAccount; var password: String; var resendKey: String
  }
  struct ImportResult {
    var imported: [Imported] = []
    var totpImported: [HQMailTotpEntry] = []
    var skipped = 0
    var skippedReasons: [String] = []  // 空凭据/格式不对逐条报因，不只报数
    var hostReset = 0
  }

  static func parseImport(_ data: Data) throws -> ImportResult {
    if data.count > maxImportBytes {
      throw HQNCError(text: "备份文件太大（超过 5MB），这不像大明邮箱大师导出的备份，已拒绝导入")
    }
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw HQNCError(text: "这不是大明邮箱大师的备份文件（JSON 无法解析）")
    }
    let version = HQNC.int(root["formatVersion"] ?? formatVersion)
    if version > formatVersion {
      throw HQNCError(text: "这份备份是新版 App 导出的（格式 v\(version)），请先把大明邮箱大师升级到最新版再导入")
    }
    guard let arr = root["accounts"] as? [[String: Any]] else {
      throw HQNCError(text: "这不是大明邮箱大师的备份文件（里面没有 accounts）")
    }
    var result = ImportResult()
    var byEmail: [String: Imported] = [:]
    var order: [String] = []
    for jo in arr {
      let email = HQNC.str(jo["email"]).trimmingCharacters(in: .whitespaces).lowercased()
      guard HQMailSender.isValidAddress(email) else {
        result.skipped += 1
        result.skippedReasons.append("账号「\(email.isEmpty ? "（空）" : email)」邮箱格式不对，已跳过")
        continue
      }
      let platform = HQMailPlatform(rawValue: HQNC.str(jo["platform"])) ?? .other
      let preset = hqMailPreset(platform)
      func port(_ key: String, _ fallback: Int) -> Int {
        let v = HQNC.int(jo[key] ?? fallback)
        return (1...65535).contains(v) ? v : fallback
      }
      var acc = HQMailAccount(email: email, platform: platform,
        imapHost: HQNC.str(jo["imapHost"]).isEmpty ? preset.imapHost : HQNC.str(jo["imapHost"]),
        imapPort: port("imapPort", preset.imapPort),
        smtpHost: HQNC.str(jo["smtpHost"]).isEmpty ? preset.smtpHost : HQNC.str(jo["smtpHost"]),
        smtpPort: port("smtpPort", preset.smtpPort),
        smtpStartTls: jo["smtpStartTls"] == nil ? preset.smtpStartTls : HQNC.bool(jo["smtpStartTls"]))
      let password = HQNC.str(jo["password"])
      let resendKey = HQNC.str(jo["resendApiKey"])
      // 主机/密码/Key 拒 CRLF 与非法主机名，防伪造备份注入
      if HQMailSender.hasCRLFOrControl(password) || HQMailSender.hasCRLFOrControl(resendKey)
          || (!acc.imapHost.isEmpty && !HQMailSender.isValidHost(acc.imapHost))
          || (!acc.smtpHost.isEmpty && !HQMailSender.isValidHost(acc.smtpHost)) {
        result.skipped += 1
        result.skippedReasons.append("账号 \(email) 服务器/密码含非法字符，已跳过")
        continue
      }
      if password.isEmpty && resendKey.isEmpty {
        result.skipped += 1
        result.skippedReasons.append("账号 \(email) 备份里密码和 Resend Key 都为空，已跳过（本机原有凭据不受影响）")
        continue
      }
      // 手改服务器不被预设覆盖：备份里写了什么服务器就保留什么；
      // 与官方预设不一致的，导入前在确认清单里逐条列明、主人确认才导入
      // （serverChanges 负责列明，防伪造备份把密码引到攻击者服务器）。
      if platform != .other,
         acc.imapHost != preset.imapHost || acc.smtpHost != preset.smtpHost ||
         acc.imapPort != preset.imapPort || acc.smtpPort != preset.smtpPort ||
         acc.smtpStartTls != preset.smtpStartTls {
        result.hostReset += 1  // 计数=非预设服务器账号数（确认清单列明）
      }
      if byEmail[email] == nil { order.append(email) }
      var imp = Imported(account: acc, password: password, resendKey: resendKey)
      // 同一邮箱在备份里重复出现时，后一条缺失/为空的密码或 Key 不抹掉前一条的非空值
      if let prev = byEmail[email] {
        if imp.password.isEmpty { imp.password = prev.password }
        if imp.resendKey.isEmpty { imp.resendKey = prev.resendKey }
      }
      byEmail[email] = imp
    }
    result.imported = order.compactMap { byEmail[$0] }
    if let totpArr = root["totp"] as? [[String: Any]] {
      for jo in totpArr {
        let label = HQNC.str(jo["label"]).trimmingCharacters(in: .whitespaces)
        let secret = HQNC.str(jo["secret"])
        if !label.isEmpty && HQMailTotp.isValidSecret(secret) {
          let digits = HQNC.int(jo["digits"] ?? 6)
          let period = HQNC.int(jo["period"] ?? 30)
          let algoRaw = HQNC.str(jo["algorithm"]).uppercased()
            .replacingOccurrences(of: "-", with: "")
          result.totpImported.append(HQMailTotpEntry(
            label: label, secret: HQMailTotp.normalizeSecret(secret),
            digits: (6...8).contains(digits) ? digits : 6,
            period: (10...120).contains(period) ? period : 30,
            algorithm: algoRaw == "SHA256" ? "SHA-256"
              : algoRaw == "SHA512" ? "SHA-512" : "SHA-1",
            issuer: HQNC.str(jo["issuer"]), account: HQNC.str(jo["account"])))
        } else {
          result.skipped += 1
          result.skippedReasons.append("验证器「\(label.isEmpty ? "（无名）" : label)」密钥为空或无效，已跳过")
        }
      }
    }
    return result
  }

  // 导入会改动的服务器地址清单（照安卓 YX-04，改动先给主人确认）
  static func serverChanges(existing: [HQMailAccount], imported: [Imported]) -> [String] {
    var lines: [String] = []
    for item in imported {
      let acc = item.account
      guard let old = existing.first(where: { $0.email == acc.email }) else {
        let preset = hqMailPreset(acc.platform)
        if acc.platform == .other || acc.imapHost != preset.imapHost
            || acc.smtpHost != preset.smtpHost || acc.imapPort != preset.imapPort
            || acc.smtpPort != preset.smtpPort || acc.smtpStartTls != preset.smtpStartTls {
          lines.append("\(acc.email)（新增账号，非官方预设服务器）：收信 \(acc.imapHost):\(acc.imapPort)，发信 \(acc.smtpHost):\(acc.smtpPort)，请确认是你的服务器")
        }
        continue
      }
      // 本机手改过服务器的账号：导入只更新凭据，服务器保留本机手改值不覆盖
      let oldPreset = hqMailPreset(old.platform)
      let handEdited = old.platform == .other || old.imapHost != oldPreset.imapHost
        || old.smtpHost != oldPreset.smtpHost || old.imapPort != oldPreset.imapPort
        || old.smtpPort != oldPreset.smtpPort || old.smtpStartTls != oldPreset.smtpStartTls
      if handEdited {
        if old.imapHost != acc.imapHost || old.smtpHost != acc.smtpHost
            || old.imapPort != acc.imapPort || old.smtpPort != acc.smtpPort {
          lines.append("\(acc.email) 本机手改服务器将保留（收信 \(old.imapHost):\(old.imapPort)，发信 \(old.smtpHost):\(old.smtpPort)），导入不覆盖服务器、只更新凭据")
        }
        continue
      }
      if old.platform != acc.platform {
        lines.append("\(acc.email) 平台：\(old.platform.label) → \(acc.platform.label)")
      }
      if old.imapHost != acc.imapHost || old.imapPort != acc.imapPort {
        lines.append("\(acc.email) 收信服务器：\(old.imapHost):\(old.imapPort) → \(acc.imapHost):\(acc.imapPort)")
      }
      if old.smtpHost != acc.smtpHost || old.smtpPort != acc.smtpPort {
        lines.append("\(acc.email) 发信服务器：\(old.smtpHost):\(old.smtpPort) → \(acc.smtpHost):\(acc.smtpPort)")
      }
      if old.smtpStartTls != acc.smtpStartTls {
        lines.append("\(acc.email) 发信加密（STARTTLS）：\(old.smtpStartTls ? "开" : "关") → \(acc.smtpStartTls ? "开" : "关")")
      }
    }
    return lines
  }
}

// MARK: - 草稿（本机文件 + 文件保护，发送成功即清）

struct HQMailDraft: Codable {
  var fromEmail = ""; var toAddr = ""; var ccAddr = ""
  var subject = ""; var bodyText = ""
}
enum HQMailDraftStore {
  private static func url() -> URL {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory,
                                       in: .userDomainMask)[0]
      .appendingPathComponent("hq-mail", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("compose-draft.json")
  }
  static func load() -> HQMailDraft? {
    guard let d = try? Data(contentsOf: url()) else { return nil }
    return try? JSONDecoder().decode(HQMailDraft.self, from: d)
  }
  static func save(_ draft: HQMailDraft) {
    if draft.toAddr.isEmpty && draft.ccAddr.isEmpty
        && draft.subject.isEmpty && draft.bodyText.isEmpty {
      clear(); return
    }
    if let d = try? JSONEncoder().encode(draft) {
      try? d.write(to: url(), options: [.atomic, .completeFileProtection])
    }
  }
  static func clear() { try? FileManager.default.removeItem(at: url()) }
}

// fileExporter 文档（附件/备份选位置保存，不落临时明文文件、不走复制内容通道）
struct HQMailExportDocument: FileDocument {
  static var readableContentTypes: [UTType] { [.data] }
  static var writableContentTypes: [UTType] { [.data, .json] }
  var data: Data
  init(data: Data = Data()) { self.data = data }
  init(configuration: ReadConfiguration) throws {
    data = configuration.file.regularFileContents ?? Data()
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

// MARK: - 邮箱大师页面（四页签胶囊，浅蓝灰白卡蓝钮）

struct HQMailNativePage: View {
  @Environment(\.scenePhase) private var scenePhase
  // 未设 PIN / 未开启应用锁：直接进，不强制生物识别门；
  // 已开启：冷启动必锁，离开/切后台超时后重锁，超时内重进不重锁
  @State private var unlocked = !HQMailPin.entryNeedsLock()
  @State private var tab = 0 // 0邮箱 1查码 2验证器 3账号
  @StateObject private var codeState = HQMailCodeState()

  @State private var accounts: [HQMailAccount] = []
  @State private var messages: [HQMailMessage] = []
  @State private var statusText = ""
  @State private var loading = false
  @State private var refreshGen = 0
  @State private var platformFilter: HQMailPlatform? = nil
  @State private var category: HQMailCategory = .all
  @State private var query = ""
  @State private var detail: HQMailMessage? = nil
  @State private var showCompose = false
  @State private var copiedCodeId = ""
  @State private var pendingRefresh = false  // 刷新中又收到 onChanged：排队补刷，不吞
  @State private var selectedFolder = "INBOX"
  @State private var availableFolders: [String] = ["INBOX"]
  @State private var showFolderSheet = false
  @State private var loadedCounts: [String: Int] = [:]  // 每账号已加载封数（分页）
  @State private var folderTotals: [String: Int] = [:]
  @State private var loadingEarlier = false
  private let pageSize = 30

  var body: some View {
    Group {
      if !unlocked {
        HQMailLockView(onUnlock: {
          HQMailPin.markUnlocked()
          unlocked = true
        })
      } else {
        VStack(spacing: 0) {
          topBar
          tabCapsules
          // 四页保活：切页签不销毁，查码轮询/输入/结果、验证器、账号状态都不丢
          ZStack {
            inboxView
              .opacity(tab == 0 ? 1 : 0)
              .allowsHitTesting(tab == 0)
            HQMailCodeView(state: codeState)
              .opacity(tab == 1 ? 1 : 0)
              .allowsHitTesting(tab == 1)
            HQMailTotpView(isVisible: tab == 2)
              .opacity(tab == 2 ? 1 : 0)
              .allowsHitTesting(tab == 2)
            HQMailAccountsView(accounts: $accounts, isVisible: tab == 3,
                               onChanged: { refreshAll() })
              .opacity(tab == 3 ? 1 : 0)
              .allowsHitTesting(tab == 3)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
        .hqMailPrivacyCover()
        .onAppear {
          HQMailPin.sessionLeftAt = nil
          if accounts.isEmpty { accounts = HQMailStore.loadAccounts() }
          if messages.isEmpty && !accounts.isEmpty && !loading { refreshAll() }
          if accounts.isEmpty { statusText = "还没有账号，先去“账号”页添加一个。" }
        }
        // 呈现锚点：同视图挂多个 sheet/alert/fileImporter 时 SwiftUI 只可靠
        // 呈现一个、其余静默哑火（见 ZCViews DMExport 注释）；每个呈现挂
        // 独立 0 尺寸锚点，互不抢名额。邮箱模块各页同法。
        .background {
          ZStack {
            Color.clear.frame(width: 0, height: 0)
              .sheet(isPresented: $showCompose) {
                HQMailComposeView(accounts: accounts)
              }
            Color.clear.frame(width: 0, height: 0)
              .sheet(isPresented: $showFolderSheet) { folderSheet }
            Color.clear.frame(width: 0, height: 0)
              .sheet(item: $detail) { m in
                // 详情跟随列表更新（正文补齐/刷新后不看旧快照）
                HQMailDetailView(
                  message: messages.first { $0.id == m.id } ?? m,
                  account: accounts.first { $0.email == m.accountEmail },
                  accounts: accounts)
              }
          }
        }
      }
    }
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
    .onDisappear {
      // 离开模块记时刻：超时口径与切后台一致，超时内回来不重锁
      if unlocked { HQMailPin.markLeft() }
    }
    .onChange(of: scenePhase) { phase in
      if phase == .background {
        if unlocked { HQMailPin.markLeft() }
      } else if phase == .active {
        if unlocked && HQMailPin.entryNeedsLock() {
          // 上锁先关详情/写邮件 sheet，锁屏不被 sheet 盖住、明文不留在 sheet 里
          detail = nil; showCompose = false
          unlocked = false
          HQMailPin.sessionUnlocked = false
          HQMailPin.sessionLeftAt = nil
        } else if unlocked {
          HQMailPin.sessionLeftAt = nil
        }
      }
    }
  }

  // 顶栏：标题 + 版本副题 + 刷新（邮箱页）
  private var topBar: some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 1) {
        Text("邮箱大师")
          .font(.system(size: 20 * HQ_FS(), weight: .bold))
          .foregroundColor(HQMailSkin.ink)
        Text("\(HQ_MAIL_ALIGN_VERSION) · 不限账号 · 凭据加密存本机")
          .font(.system(size: 11 * HQ_FS()))
          .foregroundColor(HQMailSkin.sub)
      }
      Spacer()
      if tab == 0 {
        Button {
          if loading { cancelRefresh() } else { refreshAll() }
        } label: {
          HStack(spacing: 5) {
            if loading {
              ProgressView().tint(.white).scaleEffect(0.8)
              Text("停止").font(.system(size: 13 * HQ_FS(), weight: .bold))
            } else {
              Image(systemName: "arrow.clockwise")
                .font(.system(size: 13 * HQ_FS(), weight: .bold))
              Text("刷新").font(.system(size: 13 * HQ_FS(), weight: .bold))
            }
          }
          .foregroundColor(.white)
          .padding(.horizontal, 14).padding(.vertical, 9)
          .background(HQMailSkin.blue).cornerRadius(999)
        }
      }
    }
    .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 4)
  }

  // 四页签胶囊：邮箱 / 查码 / 验证器 / 账号
  private var tabCapsules: some View {
    HStack(spacing: 8) {
      ForEach(0..<4, id: \.self) { index in
        let titles = ["邮箱", "查码", "验证器", "账号"]
        Button(titles[index]) { tab = index }
          .font(.system(size: 15 * HQ_FS(),
                        weight: tab == index ? .bold : .regular))
          .foregroundColor(tab == index ? .white : HQMailSkin.ink)
          .frame(maxWidth: .infinity).padding(.vertical, 10)
          .background(tab == index ? HQMailSkin.blue : HQMailSkin.card)
          .cornerRadius(999)
          .overlay(RoundedRectangle(cornerRadius: 999)
            .stroke(tab == index ? HQMailSkin.blue : HQMailSkin.line, lineWidth: 1))
      }
    }
    .padding(.horizontal, 16).padding(.vertical, 8)
  }

  // MARK: 收件箱

  private func actualPlatform(_ m: HQMailMessage) -> HQMailPlatform {
    accounts.first { $0.email == m.accountEmail }?.platform
      ?? hqMailDetectPlatform(m.accountEmail)
  }
  private var filtered: [HQMailMessage] {
    HQMailSearch.filter(messages, platform: platformFilter, category: category,
                        query: query, platformOf: actualPlatform)
  }
  private var hasFilter: Bool {
    platformFilter != nil || category != .all ||
      !query.trimmingCharacters(in: .whitespaces).isEmpty
  }

  private var inboxView: some View {
    VStack(spacing: 8) {
      TextField("搜索已收邮件（发件人/主题/正文，空格分词）", text: $query)
        .autocapitalization(.none).disableAutocorrection(true)
        .hqMailInput()
        .padding(.horizontal, 16)
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          let pCounts = HQMailSearch.platformCounts(messages, platformOf: actualPlatform)
          chip("全部 \(messages.count)", selected: platformFilter == nil) { platformFilter = nil }
          ForEach(HQMailPlatform.allCases, id: \.self) { p in
            chip("\(p.label) \(pCounts[p] ?? 0)", selected: platformFilter == p) { platformFilter = p }
          }
        }.padding(.horizontal, 16)
      }
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          let counts = HQMailSearch.categoryCounts(messages, platform: platformFilter, query: query, platformOf: actualPlatform)
          ForEach(HQMailCategory.allCases, id: \.self) { cat in
            chip("\(cat.rawValue) \(counts[cat] ?? 0)", selected: category == cat) { category = cat }
          }
        }.padding(.horizontal, 16)
      }
      if !statusText.isEmpty {
        Text(statusText)
          .font(.system(size: 12 * HQ_FS()))
          .foregroundColor(HQMailSkin.sub)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 16)
          .textSelection(.enabled)
      }
      HStack(spacing: 8) {
        Button {
          showFolderSheet = true
          loadFolderList()
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "folder").font(.system(size: 12 * HQ_FS(), weight: .bold))
            Text("文件夹：\(selectedFolder)").font(.system(size: 13 * HQ_FS(), weight: .semibold))
            Image(systemName: "chevron.down").font(.system(size: 10 * HQ_FS(), weight: .bold))
          }
          .foregroundColor(HQMailSkin.blue)
          .padding(.horizontal, 12).padding(.vertical, 7)
          .background(HQMailSkin.blueSoft).cornerRadius(999)
        }.buttonStyle(.plain)
        Spacer()
        Text("已加载 \(messages.count) 封")
          .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.sub)
      }.padding(.horizontal, 16)
      ScrollView {
        LazyVStack(spacing: 8) {
          if filtered.isEmpty && !loading {
            emptyState
          }
          ForEach(filtered) { m in
            messageRow(m)
          }
          if !messages.isEmpty && hasEarlier {
            HQMailSecondaryButton(
              title: loadingEarlier ? "加载中…" : "加载更早邮件（每账号再 30 封）",
              disabled: loadingEarlier || loading) { loadEarlier() }
          }
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
      }
      .refreshable { await refreshAndWait() }
      // 底部写邮件大按钮
      HQMailPrimaryButton(title: "✉️ 写邮件", disabled: accounts.isEmpty) {
        showCompose = true
      }
      .padding(.horizontal, 16).padding(.bottom, 12)
    }
  }

  private var hasEarlier: Bool {
    accounts.filter { !$0.isViGs }.contains {
      (loadedCounts[$0.email] ?? 0) < (folderTotals[$0.email] ?? 0)
    }
  }
  private var folderSheet: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("选择文件夹").font(.system(size: 18 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.ink)
      Text("列表来自第一个可收信账号；切换后各账号按同名文件夹收信，没有该文件夹的账号会报失败。")
        .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.sub)
      ScrollView {
        VStack(spacing: 8) {
          ForEach(availableFolders, id: \.self) { folder in
            Button {
              selectedFolder = folder
              showFolderSheet = false
              refreshAll()
            } label: {
              HStack {
                Text(folder).foregroundColor(HQMailSkin.ink)
                  .font(.system(size: 15 * HQ_FS(),
                                weight: folder == selectedFolder ? .bold : .regular))
                Spacer()
                if folder == selectedFolder {
                  Image(systemName: "checkmark").foregroundColor(HQMailSkin.blue)
                }
              }.hqMailCard()
            }.buttonStyle(.plain)
          }
        }
      }
      HQMailSecondaryButton(title: "关闭") { showFolderSheet = false }
    }
    .padding(20)
    .background(HQMailSkin.bg.ignoresSafeArea()).hqMailPrivacyCover()
  }
  private func loadFolderList() {
    guard let acc = accounts.first(where: { !$0.isViGs }) else { return }
    Task.detached(priority: .userInitiated) {
      let client = HQImapClient(account: acc)
      var folders = ["INBOX"]
      do {
        try client.connectAndLogin()
        folders = try client.listFolders()
        client.logout()
      } catch { client.logout() }
      await MainActor.run { availableFolders = folders }
    }
  }
  private func loadEarlier() {
    guard !loading, !loadingEarlier else { return }
    loadingEarlier = true
    let gen = refreshGen
    let folder = selectedFolder
    let targets = accounts.filter { !$0.isViGs }
    Task { @MainActor in
      var errors: [String] = []
      await withTaskGroup(of: (String, String?, Int, Int).self) { group in
        for acc in targets {
          let skip = loadedCounts[acc.email] ?? 0
          group.addTask {
            let r = await self.fetchAccount(acc, gen: gen, folder: folder, skipNewest: skip)
            return (acc.email, r.error, r.loaded, r.total)
          }
        }
        for await (email, err, loaded, total) in group {
          if let err { errors.append(err) }
          if loaded > 0 { loadedCounts[email] = (loadedCounts[email] ?? 0) + loaded }
          if total > 0 { folderTotals[email] = total }
        }
      }
      loadingEarlier = false
      if gen == refreshGen {
        statusText = errors.isEmpty
          ? "已加载共 \(messages.count) 封（\(folder)）"
          : "加载更早部分失败：\(errors.joined(separator: "；"))"
      }
    }
  }

  @ViewBuilder
  private var emptyState: some View {
    VStack(spacing: 10) {
      if accounts.isEmpty {
        Text("还没有账号，先去“账号”页添加一个。")
          .foregroundColor(HQMailSkin.sub)
          .font(.system(size: 14 * HQ_FS()))
        Button("去添加账号") { tab = 3 }
          .font(.system(size: 14 * HQ_FS(), weight: .bold))
          .foregroundColor(HQMailSkin.blue)
      } else if messages.isEmpty {
        Text("还没有收到邮件，点右上角刷新收信。")
          .foregroundColor(HQMailSkin.sub)
          .font(.system(size: 14 * HQ_FS()))
      } else if hasFilter {
        Text("没有符合当前筛选的邮件。")
          .foregroundColor(HQMailSkin.sub)
          .font(.system(size: 14 * HQ_FS()))
        Button("清除筛选") {
          platformFilter = nil; category = .all; query = ""
        }
        .font(.system(size: 14 * HQ_FS(), weight: .bold))
        .foregroundColor(HQMailSkin.blue)
      } else {
        Text("没有邮件。")
          .foregroundColor(HQMailSkin.sub)
          .font(.system(size: 14 * HQ_FS()))
      }
      Text("搜索范围：当前文件夹已加载的邮件（点「加载更早」可往前翻）。")
        .font(.system(size: 11 * HQ_FS()))
        .foregroundColor(HQMailSkin.sub.opacity(0.8))
    }
    .frame(maxWidth: .infinity)
    .padding(.top, 36)
  }

  private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
    Button(title, action: action)
      .font(.system(size: 13 * HQ_FS(), weight: selected ? .bold : .regular))
      .foregroundColor(selected ? .white : HQMailSkin.ink)
      .padding(.horizontal, 13).padding(.vertical, 7)
      .background(selected ? HQMailSkin.blue : HQMailSkin.card).cornerRadius(999)
      .overlay(RoundedRectangle(cornerRadius: 999)
        .stroke(selected ? HQMailSkin.blue : HQMailSkin.line, lineWidth: 1))
  }

  private func messageRow(_ m: HQMailMessage) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Button { detail = m } label: {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 8) {
            Text(m.from.isEmpty ? "(未知发件人)" : m.from)
              .font(.system(size: 14 * HQ_FS(), weight: .semibold))
              .foregroundColor(HQMailSkin.ink).lineLimit(1)
            Spacer()
            Text(Self.dateText(m.date))
              .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.sub)
          }
          Text(m.subject)
            .font(.system(size: 14 * HQ_FS())).foregroundColor(HQMailSkin.ink).lineLimit(1)
          if !m.snippet.isEmpty {
            Text(m.snippet)
              .font(.system(size: 12 * HQ_FS())).foregroundColor(HQMailSkin.sub)
              .lineLimit(2)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          HStack(spacing: 8) {
            HQMailPlatformBadge(platform: actualPlatform(m))
            Text(m.accountEmail)
              .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.blue)
              .lineLimit(1)
            if !m.attachments.isEmpty {
              Text("📎 \(m.attachments.count) 个附件")
                .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.sub)
            }
            Text(HQMailSearch.classify(m).rawValue)
              .font(.system(size: 11 * HQ_FS())).foregroundColor(HQMailSkin.sub)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .buttonStyle(.plain)
      // 验证码一键复制（列表内，不用点开）
      if let code = HQMailCodeExtract.extract(from: m) {
        Button {
          HQMailClipboard.copyCode(code)
          copiedCodeId = m.id
        } label: {
          HStack(spacing: 6) {
            Image(systemName: copiedCodeId == m.id ? "checkmark" : "doc.on.doc")
              .font(.system(size: 12 * HQ_FS(), weight: .bold))
            Text(copiedCodeId == m.id ? "验证码已复制" : "复制验证码 \(code)")
              .font(.system(size: 13 * HQ_FS(), weight: .bold))
          }
          .foregroundColor(HQMailSkin.blue)
          .padding(.horizontal, 12).padding(.vertical, 7)
          .background(HQMailSkin.blueSoft).cornerRadius(999)
        }
        .buttonStyle(.plain)
      }
    }
    .hqMailCard()
  }

  static func dateText(_ date: Date) -> String {
    let df = DateFormatter()
    if Calendar.current.isDateInToday(date) {
      df.dateFormat = "HH:mm"
    } else if Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) {
      df.dateFormat = "MM-dd HH:mm"
    } else {
      df.dateFormat = "yyyy-MM-dd HH:mm"
    }
    return df.string(from: date)
  }

  // MARK: 刷新（多账号并行、先信封后正文、可取消、下拉刷新）

  private func cancelRefresh() {
    refreshGen += 1
    pendingRefresh = false
    loading = false
    messages = messages.map { m in
      guard m.snippet == "正在读取正文…" else { return m }
      return HQMailMessage(from: m.from, subject: m.subject, date: m.date,
        snippet: m.attachments.isEmpty ? "" :
          "附件：" + m.attachments.map { $0.name }.joined(separator: "、"),
        body: m.body, accountEmail: m.accountEmail, uid: m.uid,
        attachments: m.attachments, error: m.error, folder: m.folder)
    }
    statusText = "已停止刷新（已收到的邮件保留）"
  }

  private func refreshAll() {
    Task { await refreshAndWait() }
  }

  @MainActor
  private func refreshAndWait() async {
    if loading { pendingRefresh = true; return }  // 不吞 onChanged，刷完补一轮
    accounts = HQMailStore.loadAccounts()
    if accounts.isEmpty {
      statusText = "还没有账号，先去“账号”页添加一个。"
      return
    }
    loading = true
    refreshGen += 1
    let gen = refreshGen
    let folder = selectedFolder
    statusText = "正在收信…（\(folder) 每账号最新 \(pageSize) 封）"
    let snapshot = accounts
    let receivable = snapshot.filter { !$0.isViGs }
    let skippedViGs = snapshot.filter { $0.isViGs }.map { $0.email }
    // 先清掉已删账号的旧邮件，其余保留到新信封到达再逐账号替换，避免闪空
    let currentEmails = Set(snapshot.map { $0.email })
    messages = messages.filter { currentEmails.contains($0.accountEmail) }
    var errors: [String] = []
    loadedCounts = [:]; folderTotals = [:]
    await withTaskGroup(of: (String, String?, Int, Int).self) { group in
      for acc in receivable {
        group.addTask {
          let r = await self.fetchAccount(acc, gen: gen, folder: folder, skipNewest: 0)
          return (acc.email, r.error, r.loaded, r.total)
        }
      }
      for await (email, err, loaded, total) in group {
        if let err { errors.append(err) }
        loadedCounts[email] = loaded
        folderTotals[email] = total
      }
    }
    guard gen == refreshGen else { return }
    loading = false
    if pendingRefresh {
      pendingRefresh = false
      await refreshAndWait()
      return
    }
    let viGsNote = skippedViGs.isEmpty ? ""
      : "；\(skippedViGs.joined(separator: "、")) 收信走 Gmail 转发"
    let failed = messages.filter { !$0.error.isEmpty }.count
    let failNote = failed > 0 ? "；\(failed) 封读取失败（点开看原因）" : ""
    statusText = errors.isEmpty
      ? "已更新，共 \(messages.count) 封（\(folder) 每账号最新 \(pageSize) 封，可加载更早）\(viGsNote)\(failNote)"
      : "部分账号失败：\(errors.joined(separator: "；"))\(viGsNote)\(failNote)"
  }

  // 单账号：后台队列阻塞收信；信封先回主线程上屏，正文逐封补、逐封替换。
  // 取消靠代次校验：已发出的网络请求等它返回后丢弃，不再写屏。
  private func fetchAccount(_ acc: HQMailAccount, gen: Int, folder: String,
                            skipNewest: Int) async -> (error: String?, loaded: Int, total: Int) {
    await withCheckedContinuation {
      (cont: CheckedContinuation<(error: String?, loaded: Int, total: Int), Never>) in
      DispatchQueue.global(qos: .userInitiated).async {
        let client = HQImapClient(account: acc)
        do {
          // 已取消就别再连（阻塞 socket 本身取消不了，靠代次在各步前拦截+丢弃结果）
          if DispatchQueue.main.sync(execute: { gen != refreshGen }) {
            cont.resume(returning: (nil, 0, 0)); return
          }
          try client.connectAndLogin()
          let envelopes = try client.fetchEnvelopes(limit: self.pageSize, folder: folder,
                                                    skipNewest: skipNewest)
          let total = client.lastTotal
          DispatchQueue.main.async {
            guard gen == refreshGen else { return }
            var list = skipNewest == 0
              ? messages.filter { $0.accountEmail != acc.email || $0.folder != folder }
              : messages
            let known = Set(list.map { $0.id })
            list.append(contentsOf: envelopes.map { $0.message }.filter { !known.contains($0.id) })
            list.sort { $0.date > $1.date }
            messages = list
          }
          for item in envelopes {
            // 代次变了（已取消/新一轮刷新）就停补正文
            let cancelled = DispatchQueue.main.sync { gen != refreshGen }
            if cancelled { break }
            let full = client.fetchBody(item)
            DispatchQueue.main.async {
              guard gen == refreshGen else { return }
              var list = messages
              if let idx = list.firstIndex(where: { $0.id == full.id }) {
                list[idx] = full
                messages = list
              }
            }
          }
          client.logout()
          cont.resume(returning: (nil, envelopes.count, total))
        } catch {
          client.logout()
          var msg = String(error.localizedDescription.prefix(160))
          if acc.platform == .gmail &&
             (msg.contains("Invalid credentials") || msg.contains("AUTHENTICATIONFAILED")) {
            msg += "（Gmail 请用应用专用密码，不是登录密码；见账号页提示）"
          }
          cont.resume(returning: ("\(acc.email)：\(msg)", 0, 0))
        }
      }
    }
  }
}

