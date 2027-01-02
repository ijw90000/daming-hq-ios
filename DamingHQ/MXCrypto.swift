import Foundation
import CryptoKit
import CommonCrypto
import Security

// 大明密匣内嵌模块（功能对齐安卓 v2.0.15 口径：含 vaultId 查看/配对入口，iOS 已有 MXVaultIdView 与配对通道；加密层与 v2.0.14/vc21 起未变）加密层。
// 与安卓 MxCrypto.java 逐项互通：
//  主密码 UTF-8 字节 -> PBKDF2-HMAC-SHA256 310000 次 -> 32 字节密钥
//  每行 AES-256-GCM，密文 base64(iv12 ‖ ct ‖ tag16)，AAD="daming-mixia/item/v2:<行id>"
//  旧行无 AAD 回退解密（legacy 标记，调用方调度重加密）
//  verifier 明文常量与安卓一致；authKey=SHA-256(rawKey‖"daming-mixia/auth/v1") hex
enum MXCrypto {
  static let kdfIterations = 310_000
  static let kdfMinIterations = 310_000
  static let verifierPlaintext = "daming-mixia/verifier/v1"
  static let moduleVersion = "2.0.15" // 内嵌标注对齐安卓 2.0.15 口径（vaultId 入口已齐），非总部 App 版本号

  static func randomBytes(_ n: Int) -> Data {
    guard n > 0 else { return Data() }
    var d = Data(count: n)
    let status = d.withUnsafeMutableBytes {
      SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!)
    }
    if status != errSecSuccess {
      // 绝不把未填充的零字节当随机数用（盐/vaultId/分片全靠它）：
      // SecRandom 失败时改用系统 CSPRNG 逐字节重填。
      var rng = SystemRandomNumberGenerator()
      for i in d.indices { d[i] = UInt8.random(in: UInt8.min...UInt8.max, using: &rng) }
    }
    return d
  }
  static func newSaltB64() -> String { randomBytes(16).base64EncodedString() }
  static func newId() -> String { UUID().uuidString.lowercased() }
  static func newVaultId() -> String { randomBytes(16).map { String(format: "%02x", $0) }.joined() }

  static func sha256Hex(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
  }
  static func authKeyHex(rawKey: Data) -> String {
    var h = SHA256(); h.update(data: rawKey); h.update(data: Data("daming-mixia/auth/v1".utf8))
    return h.finalize().map { String(format: "%02x", $0) }.joined()
  }

  // PBKDF2：口令必须按 UTF-8 字节喂入（中文主密码与安卓互通的关键）
  static func deriveKey(password: String, saltB64: String, iterations: Int) -> Data? {
    // 迭代次数界 100k–2M（下限防弱化、上限防恶意备份/元数据拖死派生）；
    // 盐长 16–64 字节（本机/安卓生成均为 16，短盐直接拒）。
    guard !password.isEmpty, let salt = Data(base64Encoded: saltB64),
          (16...64).contains(salt.count),
          (100_000...2_000_000).contains(iterations) else { return nil }
    let pw = Array(password.utf8)
    var out = [UInt8](repeating: 0, count: 32)
    let status: Int32 = pw.withUnsafeBufferPointer { pwBuf in
      salt.withUnsafeBytes { saltBuf in
        CCKeyDerivationPBKDF(
          CCPBKDFAlgorithm(kCCPBKDF2),
          pwBuf.baseAddress?.withMemoryRebound(to: Int8.self, capacity: pw.count) { $0 },
          pw.count,
          saltBuf.bindMemory(to: UInt8.self).baseAddress, salt.count,
          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
          UInt32(iterations), &out, out.count)
      }
    }
    return status == kCCSuccess ? Data(out) : nil
  }

  static func itemAad(_ itemId: String) -> String { "daming-mixia/item/v2:" + itemId }

  static func encryptBytes(key: Data, plaintext: Data, aad: String? = nil) -> String? {
    let sym = SymmetricKey(data: key)
    let nonce = AES.GCM.Nonce()
    let sealed: AES.GCM.SealedBox
    do {
      if let aad = aad {
        sealed = try AES.GCM.seal(plaintext, using: sym, nonce: nonce, authenticating: Data(aad.utf8))
      } else {
        sealed = try AES.GCM.seal(plaintext, using: sym, nonce: nonce)
      }
    } catch { return nil }
    // combined = nonce(12) ‖ ct ‖ tag(16)，与安卓打包一致
    return sealed.combined?.base64EncodedString()
  }
  static func encryptText(key: Data, plaintext: String, aad: String? = nil) -> String? {
    encryptBytes(key: key, plaintext: Data(plaintext.utf8), aad: aad)
  }

  static func decryptBytes(key: Data, packedB64: String, aad: String? = nil) throws -> Data {
    guard let packed = Data(base64Encoded: packedB64), packed.count >= 12 + 16 else {
      throw NSError(domain: "MXCrypto", code: 1, userInfo: [NSLocalizedDescriptionKey: "ciphertext too short"])
    }
    let box = try AES.GCM.SealedBox(combined: packed)
    let sym = SymmetricKey(data: key)
    if let aad = aad {
      return try AES.GCM.open(box, using: sym, authenticating: Data(aad.utf8))
    }
    return try AES.GCM.open(box, using: sym)
  }
  static func decryptText(key: Data, packedB64: String, aad: String? = nil) throws -> String {
    let d = try decryptBytes(key: key, packedB64: packedB64, aad: aad)
    guard let s = String(data: d, encoding: .utf8) else {
      throw NSError(domain: "MXCrypto", code: 2, userInfo: [NSLocalizedDescriptionKey: "not utf8"])
    }
    return s
  }
  // AAD 解密 + 旧行无 AAD 回退；legacy=true 时调用方应调度重加密
  static func decryptTextAad(key: Data, packedB64: String, aad: String) throws -> (text: String, legacy: Bool) {
    do { return (try decryptText(key: key, packedB64: packedB64, aad: aad), false) }
    catch { return (try decryptText(key: key, packedB64: packedB64, aad: nil), true) }
  }

  static func makeVerifier(key: Data) -> String { encryptText(key: key, plaintext: verifierPlaintext) ?? "" }
  static func keyIsCorrect(key: Data, verifierB64: String) -> Bool {
    (try? decryptText(key: key, packedB64: verifierB64)) == verifierPlaintext
  }

  // ---------- Base32 (RFC4648，与安卓同一容错：跳过未知字符) ----------
  static let base32Alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
  static func base32Decode(_ input: String) -> Data {
    let clean = input.uppercased().filter { !$0.isWhitespace && $0 != "=" && $0 != "-" }
    var bits = 0; var value = 0; var out = Data()
    for c in clean {
      guard let idx = base32Alphabet.firstIndex(of: c) else { continue }
      value = (value << 5) | idx; bits += 5
      if bits >= 8 { out.append(UInt8((value >> (bits - 8)) & 0xff)); bits -= 8 }
    }
    return out
  }
  static func base32Encode(_ data: Data) -> String {
    var bits = 0; var value = 0; var out = ""
    for b in data {
      value = (value << 8) | Int(b); bits += 8
      while bits >= 5 { out.append(base32Alphabet[(value >> (bits - 5)) & 31]); bits -= 5 }
    }
    if bits > 0 { out.append(base32Alphabet[(value << (5 - bits)) & 31]) }
    return out
  }
  static func normalizeTotpSecret(_ s: String) -> String {
    s.uppercased().filter { !$0.isWhitespace && $0 != "-" }
  }
  static func isPlausibleTotpSecret(_ s: String) -> Bool {
    let c = normalizeTotpSecret(s)
    return c.count >= 10 && c.allSatisfy { base32Alphabet.contains($0) || $0 == "=" }
  }
  static func generateTotpSecret() -> String { base32Encode(randomBytes(20)) }

  // ---------- TOTP (RFC6238，digits/period/算法全参数) ----------
  static func totpCode(secret: String, atMs: Int64, digitsIn: Int, periodIn: Int, algorithm: String?) -> String? {
    var digits = digitsIn; if digits < 6 || digits > 8 { digits = 6 }
    var period = periodIn; if period < 10 || period > 120 { period = 30 }
    let keyBytes = base32Decode(secret)
    if keyBytes.isEmpty { return nil }
    let counter = UInt64(floor(Double(atMs) / 1000.0 / Double(period)))
    var msg = Data(count: 8); var c = counter
    for i in (0..<8).reversed() { msg[i] = UInt8(c & 0xff); c >>= 8 }
    let algo = (algorithm ?? "").uppercased().replacingOccurrences(of: "-", with: "")
      .replacingOccurrences(of: "_", with: "").replacingOccurrences(of: " ", with: "")
    let sig: Data
    let sym = SymmetricKey(data: keyBytes)
    switch algo {
    case "SHA256": sig = Data(HMAC<SHA256>.authenticationCode(for: msg, using: sym))
    case "SHA512": sig = Data(HMAC<SHA512>.authenticationCode(for: msg, using: sym))
    default: sig = Data(HMAC<Insecure.SHA1>.authenticationCode(for: msg, using: sym))
    }
    let offset = Int(sig[sig.count - 1] & 0x0f)
    let bin = (UInt32(sig[offset]) & 0x7f) << 24 | UInt32(sig[offset + 1]) << 16
      | UInt32(sig[offset + 2]) << 8 | UInt32(sig[offset + 3])
    var mod: UInt32 = 1; for _ in 0..<digits { mod *= 10 }
    return String(format: "%0\(digits)d", bin % mod)
  }
  static func totpCode(secret: String, digits: Int = 6, period: Int = 30, algorithm: String? = nil) -> String? {
    totpCode(secret: secret, atMs: Int64(Date().timeIntervalSince1970 * 1000),
             digitsIn: digits, periodIn: period, algorithm: algorithm)
  }
  static func totpNextCode(secret: String, digits: Int = 6, period: Int = 30, algorithm: String? = nil) -> String? {
    let p = (period < 10 || period > 120) ? 30 : period
    return totpCode(secret: secret, atMs: Int64(Date().timeIntervalSince1970 * 1000) + Int64(p) * 1000,
                    digitsIn: digits, periodIn: period, algorithm: algorithm)
  }
  static func totpRemaining(period: Int, atMs: Int64) -> Int {
    let p = (period < 10 || period > 120) ? 30 : period
    return p - Int(floor(Double(atMs) / 1000.0).truncatingRemainder(dividingBy: Double(p)))
  }
  /// 本周期剩余比例 0...1（带毫秒，供倒计时环平滑收缩）
  static func totpProgress(period: Int, atMs: Int64) -> Double {
    let p = Double((period < 10 || period > 120) ? 30 : period)
    let elapsed = (Double(atMs) / 1000.0).truncatingRemainder(dividingBy: p)
    return min(1, max(0, 1 - elapsed / p))
  }
  static func totpVerify(secret: String, code: String) -> Bool {
    let clean = code.filter { !$0.isWhitespace }
    guard clean.count >= 6, clean.count <= 8, clean.allSatisfy({ $0.isNumber }) else { return false }
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    for drift in [0, -1, 1] {
      if totpCode(secret: secret, atMs: now + Int64(drift) * 30000, digitsIn: 6, periodIn: 30, algorithm: "SHA-1") == clean {
        return true
      }
    }
    return false
  }

  // ---------- otpauth:// ----------
  struct OtpAuth { var secret = ""; var issuer = ""; var account = ""
                   var digits: Int?; var period: Int?; var algorithm: String? }
  static func parseOtpAuth(_ text: String) -> OtpAuth? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.lowercased().hasPrefix("otpauth://") else { return nil }
    let rest = String(trimmed.dropFirst("otpauth://".count))
    let slash = rest.firstIndex(of: "/"); let q = rest.firstIndex(of: "?")
    let hostEnd = slash ?? q ?? rest.endIndex
    let host = String(rest[..<hostEnd]).lowercased()
    guard host == "totp" || host == "hotp" else { return nil }
    var path = ""
    if let s = slash { path = String(rest[rest.index(after: s)..<(q ?? rest.endIndex)]) }
    var params: [String: String] = [:]
    if let qq = q {
      for pair in rest[rest.index(after: qq)...].split(separator: "&") {
        let parts = pair.split(separator: "=", maxSplits: 1)
        if parts.count == 2 {
          params[String(parts[0]).removingPercentEncoding ?? String(parts[0])] =
            String(parts[1]).removingPercentEncoding ?? String(parts[1])
        } else if !pair.isEmpty { params[String(pair)] = "" }
      }
    }
    guard let secret = params["secret"], isPlausibleTotpSecret(secret) else { return nil }
    let label = path.removingPercentEncoding ?? path
    var labelIssuer = ""; var account = label
    if let colon = label.firstIndex(of: ":") {
      labelIssuer = String(label[..<colon]); account = String(label[label.index(after: colon)...])
    }
    var out = OtpAuth()
    out.secret = normalizeTotpSecret(secret)
    out.issuer = params["issuer"] ?? labelIssuer
    out.account = account
    if let d = params["digits"], let v = Int(d), v >= 6, v <= 8 { out.digits = v }
    if let p = params["period"], let v = Int(p), v >= 10, v <= 120 { out.period = v }
    switch (params["algorithm"] ?? "").uppercased() {
    case "SHA256": out.algorithm = "SHA-256"
    case "SHA512": out.algorithm = "SHA-512"
    case "SHA1": out.algorithm = "SHA-1"
    default: break
    }
    return out
  }
  static func buildOtpAuth(issuer: String, account: String, secret: String) -> String {
    var cs = CharacterSet.alphanumerics; cs.insert(charactersIn: "-_.!~*'()")
    let label = (issuer + ":" + account).addingPercentEncoding(withAllowedCharacters: cs) ?? ""
    let sec = normalizeTotpSecret(secret).addingPercentEncoding(withAllowedCharacters: cs) ?? ""
    let iss = issuer.addingPercentEncoding(withAllowedCharacters: cs) ?? ""
    return "otpauth://totp/\(label)?secret=\(sec)&issuer=\(iss)"
  }

  // ---------- 密码 / 恢复码生成（与安卓同字符集） ----------
  static func generatePassword(length: Int = 16) -> String {
    let sets = ["ABCDEFGHJKLMNPQRSTUVWXYZ", "abcdefghijkmnpqrstuvwxyz", "23456789", "!@#$%^&*()-_=+"]
    let all = sets.joined()
    func pick(_ s: String) -> Character {
      let a = Array(s)
      // 拒绝采样去取模偏差
      let limit = 256 - (256 % a.count)
      while true {
        let v = Int(randomBytes(1)[0])
        if v < limit { return a[v % a.count] }
      }
    }
    var chars: [Character] = sets.map { pick($0) }
    while chars.count < length { chars.append(pick(all)) }
    chars.shuffle()
    return String(chars)
  }
  static let recoveryAlphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
  static func generateRecoveryCodes(count: Int = 10) -> [String] {
    (0..<count).map { _ in
      let body = (0..<8).map { _ in recoveryAlphabet[Int(randomBytes(1)[0]) % recoveryAlphabet.count] }
      return String(body[0..<4]) + "-" + String(body[4..<8])
    }
  }
  static func normalizeRecoveryCode(_ code: String) -> String {
    code.uppercased().filter { !$0.isWhitespace && $0 != "-" }
  }
  static func recoveryCodeHash(_ code: String) -> String {
    sha256Hex("daming-mixia/recovery/" + normalizeRecoveryCode(code))
  }
}
