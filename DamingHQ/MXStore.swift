import Foundation
import SwiftUI
import UIKit
import Security
import LocalAuthentication

// 大明密匣内嵌模块（对齐安卓 v2.0.15 口径）存储/同步层。
// 服务端 api.mx.vi.gs 现有 11 个 action 直连，无新服务端。
// 本地优先：密文缓存开匣、离线可用；pending 待推、冲突 retained 快照不丢；
// vaultId/ session / bundle / 生物托管密钥只存钥匙串，绝不打印。

enum MXKeychain {
  static let service = "daminghq-mixia"
  static func set(_ account: String, _ value: String) {
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                            kSecAttrService as String: service, kSecAttrAccount as String: account]
    SecItemDelete(q as CFDictionary)
    if value.isEmpty { return }
    var add = q; add[kSecValueData as String] = Data(value.utf8)
    add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    SecItemAdd(add as CFDictionary, nil)
  }
  static func get(_ account: String) -> String {
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                            kSecAttrService as String: service, kSecAttrAccount as String: account,
                            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
    var out: AnyObject?
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
    return String(data: d, encoding: .utf8) ?? ""
  }
  // 生物识别托管库密钥：SecAccessControl .biometryCurrentSet，读取即弹 Face ID
  static func setBiometricKey(_ key: Data) -> Bool {
    let account = "mx-bio-key"
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                            kSecAttrService as String: service, kSecAttrAccount as String: account]
    SecItemDelete(q as CFDictionary)
    var err: Unmanaged<CFError>?
    guard let access = SecAccessControlCreateWithFlags(
      nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .biometryCurrentSet, &err) else { return false }
    var add = q
    add[kSecValueData as String] = key
    add[kSecAttrAccessControl as String] = access
    return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
  }
  static func getBiometricKey(reason: String) -> Data? {
    let ctx = LAContext(); ctx.localizedReason = reason
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                            kSecAttrService as String: service, kSecAttrAccount as String: "mx-bio-key",
                            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
                            kSecUseAuthenticationContext as String: ctx]
    var out: AnyObject?
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
    return out as? Data
  }
  static func hasBiometricKey() -> Bool {
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                            kSecAttrService as String: service, kSecAttrAccount as String: "mx-bio-key",
                            kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
                            kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
    var out: AnyObject?
    let st = SecItemCopyMatching(q as CFDictionary, &out)
    return st == errSecSuccess || st == errSecInteractionNotAllowed
  }
  static func clearBiometricKey() { set("mx-bio-key", "") }
}

struct MXMeta: Codable, Equatable {
  var initialized = false; var salt: String?; var iterations: Int64?
  var verifier: String?; var authMigrated = false; var itemsVersion: Int64?
}
struct MXPending: Codable { var items: [MXCipherItem]; var baseFingerprint: String }

enum MXPhase { case boot, needsSetup, locked, twoFactor, open }

final class MXStore: ObservableObject {
  @Published var phase: MXPhase = .boot
  @Published var items: [MXPlainItem] = []          // 含回收站（deletedAt）
  @Published var settings = MXSettings()
  @Published var memos: [MXMemo] = []
  @Published var quarantined: [MXCipherItem] = []
  @Published var notice = ""
  @Published var syncStatus = "未同步"
  @Published var busy = false
  @Published var softLocked = false
  @Published var softLockNotice = ""  // 软锁验证失败/设备无法验证时的提示（软锁页显示）
  @Published var hasRetained = false
  @Published var passwordlessLocal = false
  @Published var biometricEnabled = false
  @Published var recoveryLeft = 0
  @Published var privacyCover = false  // inactive/后台遮罩，防任务切换器闪现明文

  private var key: Data?
  private var meta = MXMeta()
  private var baseVersion: Int64?
  private var baseFingerprint = ""
  private var pendingData: MXModel.VaultData?
  private var pendingKey: Data?
  private var backgroundAt: Date?
  private var pushTask: Task<Void, Never>?
  private var pushChain: Task<Void, Never>?  // 推送串行链：后一次等前一次落完，防并发覆盖 baseVersion/pending
  private var pushDirty = false  // 防抖窗口内有未推改动（刷新前先 flush）

  var vaultId: String { MXKeychain.get("mx-vault-id") }
  var liveItems: [MXPlainItem] { items.filter { $0.record.deletedAt == nil } }
  var trashedItems: [MXPlainItem] { items.filter { $0.record.deletedAt != nil } }
  var liveMemos: [MXMemo] { memos.filter { $0.deletedAt == nil } }
  var trashedMemos: [MXMemo] { memos.filter { $0.deletedAt != nil } }

  // ---------- 本地文件（只存密文） ----------
  private func dir() -> URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("mixia", isDirectory: true)
    try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    return base
  }
  private func writeJSON<T: Encodable>(_ v: T, _ name: String) {
    if let d = try? JSONEncoder().encode(v) {
      try? d.write(to: dir().appendingPathComponent(name), options: [.atomic, .completeFileProtection])
    }
  }
  private func readJSON<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
    guard let d = try? Data(contentsOf: dir().appendingPathComponent(name)) else { return nil }
    return try? JSONDecoder().decode(type, from: d)
  }
  private func removeFile(_ name: String) { try? FileManager.default.removeItem(at: dir().appendingPathComponent(name)) }
  private func persistMeta() { writeJSON(meta, "meta.json") }
  private func persistCache(_ cipher: [MXCipherItem]) { writeJSON(cipher, "cache.json") }
  private func loadCache() -> [MXCipherItem] { readJSON([MXCipherItem].self, "cache.json") ?? [] }

  static func fingerprint(_ cipher: [MXCipherItem]) -> String {
    let s = cipher.sorted { $0.id < $1.id }
      .map { "\($0.id):\($0.ciphertext):\($0.updatedAt)" }.joined(separator: "\n")
    return MXCrypto.sha256Hex(s)
  }

  // ---------- API ----------
  struct ApiError: Error { var message: String; var code: String? }
  private func apiCall(_ action: String, _ args: [String: MXJSON]) async throws -> [String: MXJSON] {
    let bases = ["https://api.mx.vi.gs/api", "https://daming-mixia-api.ijw90000.workers.dev/api"]
    var lastError: Error = ApiError(message: "网络不可用")
    for base in bases {
      do { return try await apiCallOnce(base: base, action: action, args: args) }
      catch let e as ApiError {
        lastError = e
        // 业务错误（码错/冲突等）不换备用域名重试
        if e.code != nil || e.message.contains("session") || e.message.contains("验证码")
            || e.message.contains("恢复") || e.message.contains("密码") { throw e }
      } catch { lastError = error }
    }
    throw lastError
  }
  private func apiCallOnce(base: String, action: String, args: [String: MXJSON]) async throws -> [String: MXJSON] {
    guard let url = URL(string: base) else { throw ApiError(message: "地址错误") }
    var req = URLRequest(url: url, timeoutInterval: 20)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue(vaultId, forHTTPHeaderField: "x-mixia-vault")
    let session = MXKeychain.get("mx-session")
    if !session.isEmpty { req.setValue(session, forHTTPHeaderField: "x-mixia-session") }
    let payload: [String: MXJSON] = ["action": .string(action), "args": .object(args)]
    req.httpBody = try JSONEncoder().encode(MXJSON.object(payload))
    let (data, resp) = try await URLSession.shared.data(for: req)
    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
    let parsed = try? JSONDecoder().decode(MXJSON.self, from: data)
    guard case .object(let root) = parsed ?? .null else {
      throw ApiError(message: "服务器响应异常（\(status)）")
    }
    // getVault 成功响应无 ok 字段；只有显式 ok:false 或 HTTP 错误才算失败
    if status >= 400 || (root["ok"] != nil && root["ok"]?.boolValue == false) {
      let msg = root["error"]?.stringValue ?? "请求失败（\(status)）"
      throw ApiError(message: msg, code: root["code"]?.stringValue)
    }
    if case .object(let d) = root["data"] ?? .null { return d }
    return root
  }
  private func ensureSession(rawKey: Data) async throws {
    // 挑战应答：challenge -> sha256(authKey:nonce:vaultId) -> session
    let authKey = MXCrypto.authKeyHex(rawKey: rawKey)
    do {
      let ch = try await apiCall("challenge", [:])
      guard let nonce = ch["nonce"]?.stringValue, !nonce.isEmpty else { throw ApiError(message: "session required") }
      let response = MXCrypto.sha256Hex(authKey + ":" + nonce + ":" + vaultId)
      let res = try await apiCall("session", ["response": .string(response)])
      if let s = res["session"]?.stringValue { MXKeychain.set("mx-session", s) }
    } catch {
      // 未迁移旧库：verifier 换 session 后 registerAuth
      guard let verifier = meta.verifier else { throw error }
      let res = try await apiCall("session", ["verifier": .string(verifier)])
      if let s = res["session"]?.stringValue { MXKeychain.set("mx-session", s) }
      _ = try? await apiCall("registerAuth", ["authKey": .string(authKey)])
    }
  }
  private func fetchVault() async throws -> (meta: MXMeta, items: [MXCipherItem]) {
    let data = try await apiCall("getVault", [:])
    var m = MXMeta()
    if case .object(let mm) = data["meta"] ?? .null {
      m.initialized = mm["initialized"]?.boolValue ?? false
      if case .string(let s) = mm["salt"] ?? .null { m.salt = s }
      m.iterations = mm["iterations"]?.longValue
      if case .string(let s) = mm["verifier"] ?? .null { m.verifier = s }
      m.authMigrated = mm["authMigrated"]?.boolValue ?? false
      m.itemsVersion = mm["itemsVersion"]?.longValue
    }
    var cipher: [MXCipherItem] = []
    if case .array(let arr) = data["items"] ?? .null {
      for el in arr { if case .object(let im) = el {
        cipher.append(MXCipherItem(id: im["id"]?.stringValue ?? "",
                                   ciphertext: im["ciphertext"]?.stringValue ?? "",
                                   updatedAt: im["updatedAt"]?.longValue ?? 0)) } }
    }
    return (m, cipher)
  }
  private func saveItemsRemote(_ cipher: [MXCipherItem], metaOverride: MXMeta? = nil) async throws {
    guard let rawKey = key else { throw ApiError(message: "还没解锁") }
    var args: [String: MXJSON] = ["items": .array(cipher.map { .object($0.toJSON()) })]
    if let bv = baseVersion { args["baseVersion"] = .number(Double(bv)) }
    if let mo = metaOverride {
      if let it = mo.iterations, it < Int64(MXCrypto.kdfMinIterations) {
        throw ApiError(message: "加密迭代次数低于安全下限，本次保存已拒绝、本地改动未丢。")
      }
      args["verifier"] = .string(mo.verifier ?? ""); args["salt"] = .string(mo.salt ?? "")
      args["iterations"] = .number(Double(mo.iterations ?? 0))
      args["authKey"] = .string(MXCrypto.authKeyHex(rawKey: rawKey))
    }
    do {
      let res = try await apiCall("saveItems", args)
      if let v = res["version"]?.longValue { baseVersion = v }
    } catch let e as ApiError where e.message.contains("session") {
      try await ensureSession(rawKey: rawKey)
      let res = try await apiCall("saveItems", args)
      if let v = res["version"]?.longValue { baseVersion = v }
    }
  }

  // ---------- 启动 ----------
  @MainActor func boot() {
    Self.purgeLegacyPlaintextSecrets()  // 旧版明文 TOTP 密钥登记：开机即转哈希并删旧键，不等解锁
    Self.cleanupOldBackupTemps()
    meta = readJSON(MXMeta.self, "meta.json") ?? MXMeta()
    hasRetained = readJSON([MXCipherItem].self, "retained.json") != nil
    passwordlessLocal = !MXKeychain.get("mx-pwless-bundle").isEmpty
    biometricEnabled = MXKeychain.hasBiometricKey()
    if vaultId.isEmpty || !meta.initialized {
      phase = .needsSetup
      // 已有 vaultId（配对过/建过）时后台探一次云端 meta，回来切锁定页
      if !vaultId.isEmpty { Task { await probeRemote() } }
    } else {
      phase = .locked
    }
  }
  @MainActor private func probeRemote() async {
    if let (m, cipher) = try? await fetchVault(), m.initialized {
      meta = m; persistMeta()
      // 已迁移库无 session 时服务端只给 salt、不下发密文，不能拿空数组覆盖本地缓存
      if m.verifier != nil || !cipher.isEmpty { persistCache(cipher) }
      baseVersion = m.itemsVersion; baseFingerprint = Self.fingerprint(cipher)
      if phase == .needsSetup { phase = .locked }
    }
  }

  // ---------- 建匣 / 配对 ----------
  @MainActor func createVault(password: String) async -> String? {
    busy = true; defer { busy = false }
    if vaultId.isEmpty { MXKeychain.set("mx-vault-id", MXCrypto.newVaultId()) }
    let salt = MXCrypto.newSaltB64()
    guard let rawKey = MXCrypto.deriveKey(password: password, saltB64: salt, iterations: MXCrypto.kdfIterations)
    else { return "密钥派生失败" }
    key = rawKey
    let verifier = MXCrypto.makeVerifier(key: rawKey)
    meta = MXMeta(initialized: true, salt: salt, iterations: Int64(MXCrypto.kdfIterations),
                  verifier: verifier, authMigrated: true, itemsVersion: 0)
    do {
      let args: [String: MXJSON] = ["salt": .string(salt),
        "iterations": .number(Double(MXCrypto.kdfIterations)), "verifier": .string(verifier),
        "authKey": .string(MXCrypto.authKeyHex(rawKey: rawKey))]
      let res = try await apiCall("initVault", args)
      if let s = res["session"]?.stringValue { MXKeychain.set("mx-session", s) }
    } catch let e as ApiError {
      // 云端已有匣（配对错位）或离线：离线先本地建，pending 待推；已初始化则报错引导配对解锁
      if e.message.contains("exist") || e.message.contains("已") {
        key = nil; return "这个 vaultId 云端已有密匣，请用主密码解锁（不要重复建匣）。"
      }
      notice = "离线建匣：已存本机，联网后自动同步。"
    } catch { notice = "离线建匣：已存本机，联网后自动同步。" }
    items = []; memos = []; settings = MXSettings().sanitized(); quarantined = []
    persistMeta(); baseVersion = 0
    commitOpen(rawKey: rawKey, data: nil)
    await persistAndPush()
    return nil
  }
  /// 粘贴已有 vaultId 配对（敏感凭据：只存钥匙串，不打印、不进剪贴板常驻）
  @MainActor func pairVaultId(_ pasted: String) async -> String? {
    let v = pasted.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard v.count == 32, v.allSatisfy({ $0.isHexDigit }) else {
      return "vaultId 格式不对（应为 32 位十六进制）"
    }
    busy = true; defer { busy = false }
    MXKeychain.set("mx-vault-id", v)
    MXKeychain.set("mx-session", "")
    do {
      let (m, cipher) = try await fetchVault()
      guard m.initialized else { return "云端这个 vaultId 还没有建匣，请先在原设备建匣，或在本机新建。" }
      meta = m; persistMeta()
      if m.verifier != nil || !cipher.isEmpty { persistCache(cipher) }
      baseVersion = m.itemsVersion
      if m.verifier != nil { baseFingerprint = Self.fingerprint(cipher) }
      phase = .locked
      return nil
    } catch let e as ApiError { return "配对失败：\(e.message)（检查网络后重试）" }
    catch { return "配对失败：检查网络后重试" }
  }
  /// 显示本机 vaultId（供配对另一台；UI 须 Face ID 后才调用）
  func revealVaultId() -> String { vaultId }

  // ---------- 解锁 ----------
  @MainActor func unlockWithPassword(_ password: String) async -> String? {
    busy = true; defer { busy = false }
    if !meta.initialized { await probeRemote() }
    guard meta.initialized, let salt = meta.salt else {
      return "本机还没有密匣信息，请先建匣或配对 vaultId。"
    }
    let iterations = Int(meta.iterations ?? Int64(MXCrypto.kdfIterations))
    guard let rawKey = MXCrypto.deriveKey(password: password, saltB64: salt, iterations: iterations) else {
      return "密钥派生失败"
    }
    if let verifier = meta.verifier {
      guard MXCrypto.keyIsCorrect(key: rawKey, verifierB64: verifier) else { return "主密码不对" }
    } else {
      // 配对已迁移库：服务端未下发 verifier，先挑战应答换 session 再拉完整库验钥
      do {
        try await ensureSession(rawKey: rawKey)
        let (m, cipher) = try await fetchVault()
        guard let verifier = m.verifier, MXCrypto.keyIsCorrect(key: rawKey, verifierB64: verifier) else {
          return "主密码不对"
        }
        meta = m; persistMeta(); persistCache(cipher)
        baseVersion = m.itemsVersion; baseFingerprint = Self.fingerprint(cipher)
      } catch let e as ApiError {
        return e.message.contains("session") || e.message.contains("challenge")
          ? "主密码不对（挑战应答未通过）" : "解锁失败：\(e.message)（检查网络）"
      } catch { return "解锁失败：检查网络后重试" }
    }
    return await finishUnlock(rawKey: rawKey)
  }
  @MainActor func unlockWithBiometric() async -> String? {
    busy = true; defer { busy = false }
    guard let rawKey = MXKeychain.getBiometricKey(reason: "解锁密匣") else {
      return "生物识别未通过或未开启，请用主密码解锁"
    }
    guard let verifier = meta.verifier, MXCrypto.keyIsCorrect(key: rawKey, verifierB64: verifier) else {
      MXKeychain.clearBiometricKey(); biometricEnabled = false
      return "托管密钥已失效（可能改过主密码），请用主密码解锁后重新开启"
    }
    return await finishUnlock(rawKey: rawKey)
  }
  @MainActor func unlockWithPasswordless(code: String) async -> String? {
    busy = true; defer { busy = false }
    let bundleRaw = MXKeychain.get("mx-pwless-bundle")
    guard let bd = bundleRaw.data(using: .utf8),
          let bundle = try? JSONDecoder().decode([String: String].self, from: bd),
          let wrapped = bundle["wrappedKey"], let localShareB64 = bundle["localShare"] else {
      return "本机没有去除密码的解锁凭证，请用主密码解锁。"
    }
    MXKeychain.set("mx-session", "")
    do {
      let res = try await apiCall("passwordlessUnlock", ["code": .string(code.trimmingCharacters(in: .whitespaces))])
      guard let shareB64 = res["share"]?.stringValue,
            let serverShare = Data(base64Encoded: shareB64),
            let localShare = Data(base64Encoded: localShareB64),
            serverShare.count == 32, localShare.count == 32 else {
        return "服务器没有返回解锁分片，请改用主密码解锁。"
      }
      if let s = res["session"]?.stringValue { MXKeychain.set("mx-session", s) }
      let wrapKey = Data(zip(localShare, serverShare).map { $0 ^ $1 })
      let rawKey = try MXCrypto.decryptBytes(key: wrapKey, packedB64: wrapped)
      guard let verifier = meta.verifier, MXCrypto.keyIsCorrect(key: rawKey, verifierB64: verifier) else {
        return "解锁凭证已失效，请用主密码解锁。"
      }
      // 验证码已在服务器验过，不再进二次验证门
      return await finishUnlock(rawKey: rawKey, skipTwoFactor: true)
    } catch let e as ApiError { return e.message }
    catch { return "验证码解锁失败，检查网络或改用主密码" }
  }
  @MainActor private func finishUnlock(rawKey: Data, skipTwoFactor: Bool = false) async -> String? {
    var cipher = loadCache()
    if cipher.isEmpty {
      try? await ensureSession(rawKey: rawKey)
      if let (m, remote) = try? await fetchVault(), m.verifier != nil || !remote.isEmpty {
        meta = m; persistMeta(); cipher = remote; persistCache(cipher)
        baseVersion = m.itemsVersion
      }
    }
    let data = MXModel.decryptVault(key: rawKey, cipherItems: cipher)
    if data.settingsQuarantined {
      return "设置行解不开，已隔离保护（不会覆盖）。请用加密备份恢复或联系维护。"
    }
    if !skipTwoFactor && data.settings.login2faEnabled && !data.settings.login2faSecret.isEmpty {
      pendingKey = rawKey; pendingData = data; phase = .twoFactor
      recoveryLeft = data.settings.recoveryHashes.count
      return nil
    }
    commitOpen(rawKey: rawKey, data: data)
    Task { await postUnlockSync() }
    return nil
  }
  @MainActor func passTwoFactor(code: String, recovery: Bool) async -> String? {
    guard let rawKey = pendingKey, var data = pendingData else { return "状态已变化，请重新解锁" }
    if recovery {
      let hash = MXCrypto.recoveryCodeHash(code)
      guard let idx = data.settings.recoveryHashes.firstIndex(of: hash) else { return "恢复码不对或已用过" }
      data.settings.recoveryHashes.remove(at: idx)
      commitOpen(rawKey: rawKey, data: data)
      await persistAndPush()  // 立即烧掉已用恢复码
    } else {
      guard MXCrypto.totpVerify(secret: data.settings.login2faSecret, code: code) else { return "验证码不对" }
      commitOpen(rawKey: rawKey, data: data)
    }
    pendingKey = nil; pendingData = nil
    Task { await postUnlockSync() }
    return nil
  }
  @MainActor func cancelTwoFactor() { pendingKey = nil; pendingData = nil; phase = .locked }

  @MainActor private func commitOpen(rawKey: Data, data: MXModel.VaultData?) {
    key = rawKey
    if let data = data {
      items = data.items; settings = data.settings; memos = data.memos; quarantined = data.quarantined
      if data.legacyRows > 0 { notice = "有 \(data.legacyRows) 行旧格式已自动升级重加密。" }
    }
    recoveryLeft = settings.recoveryHashes.count
    phase = .open; softLocked = false
    migrateLegacyTotpIfNeeded()
    syncTotpBackToLegacy()
  }
  /// 旧迁移条目标记只存哈希，绝不把 TOTP 密钥明文落 UserDefaults。
  static func legacySecretHash(_ secret: String) -> String {
    MXCrypto.sha256Hex("daming-mixia/legacy-totp/" + MXCrypto.normalizeTotpSecret(secret))
  }
  /// 旧版曾把密钥明文存 UD（mx-hqtotp-legacy-secrets）：读到即转哈希登记并删旧键。
  @discardableResult
  static func purgeLegacyPlaintextSecrets() -> Set<String> {
    let ud = UserDefaults.standard
    var hashes = Set(ud.stringArray(forKey: "mx-hqtotp-legacy-secret-hashes") ?? [])
    if let plain = ud.stringArray(forKey: "mx-hqtotp-legacy-secrets") {
      for s in plain where !s.isEmpty { hashes.insert(legacySecretHash(s)) }
      ud.removeObject(forKey: "mx-hqtotp-legacy-secrets")
    }
    ud.set(Array(hashes), forKey: "mx-hqtotp-legacy-secret-hashes")
    return hashes
  }
  /// 密匣备份临时子目录过期清理（>10 分钟）
  static func cleanupOldBackupTemps() {
    let fm = FileManager.default
    let parent = fm.temporaryDirectory.appendingPathComponent("mx-backup-export", isDirectory: true)
    guard let olds = try? fm.contentsOfDirectory(
      at: parent, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
    for old in olds {
      let mod = (try? old.resourceValues(forKeys: [.contentModificationDateKey]))?
        .contentModificationDate ?? Date()
      if Date().timeIntervalSince(mod) > 600 { try? fm.removeItem(at: old) }
    }
  }
  /// 现有 hq-totp 条目一次性导入库（不删原条目，切号绑定不丢）
  @MainActor private func migrateLegacyTotpIfNeeded() {
    let flag = "mx-hqtotp-migrated"
    if UserDefaults.standard.bool(forKey: flag) { return }
    let raw = HQKeychain.get("hq-totp")
    guard let d = raw.data(using: .utf8),
          let legacy = try? JSONDecoder().decode([HQTOTPItem].self, from: d), !legacy.isEmpty else {
      UserDefaults.standard.set(true, forKey: flag); return
    }
    UserDefaults.standard.set(legacy.map { $0.id }, forKey: "mx-hqtotp-legacy-ids")
    var hashes = Self.purgeLegacyPlaintextSecrets()
    for it in legacy { hashes.insert(Self.legacySecretHash(it.secret)) }
    UserDefaults.standard.set(Array(hashes), forKey: "mx-hqtotp-legacy-secret-hashes")
    var added = 0
    for it in legacy {
      let secret = MXCrypto.normalizeTotpSecret(it.secret)
      if items.contains(where: { MXCrypto.normalizeTotpSecret($0.record.totpSecret) == secret && !$0.record.totpSecret.isEmpty }) { continue }
      var r = MXRecord(); r.platform = it.name; r.totpSecret = secret; r.category = "其他"
      r.notes = "由总部旧版 2FA 条目迁移"
      items.append(MXPlainItem(id: MXCrypto.newId(),
        updatedAt: Int64(Date().timeIntervalSince1970 * 1000), record: r))
      added += 1
    }
    UserDefaults.standard.set(true, forKey: flag)
    if added > 0 {
      notice = "已把旧版 2FA 条目 \(added) 条迁入密匣库（原条目保留，切号绑定不受影响）。"
      Task { await persistAndPush() }
    }
  }
  /// 库内 TOTP 同步回 hq-totp，Muse 切号槽位绑定继续可用。
  /// 只动本模块迁入/回写的条目（id 命中库内条目、或旧迁移同密钥条目）：
  /// 库内删光时清掉这些回写条目防旧码复活；他模块自加条目原样保留不覆盖。
  private func syncTotpBackToLegacy() {
    let totps = liveItems.filter { !$0.record.totpSecret.isEmpty }
    let raw = HQKeychain.get("hq-totp")
    let existing = (raw.data(using: .utf8)).flatMap {
      try? JSONDecoder().decode([HQTOTPItem].self, from: $0) } ?? []
    let vaultIds = Set(items.map { $0.id })
    let vaultSecrets = Set(totps.map { MXCrypto.normalizeTotpSecret($0.record.totpSecret) })
    // 旧迁移条目标记（id/密钥）：迁移时登记；老安装没登记的，首次回写时
    // 把「密钥与库内相同、id 非库内」的旧条目补登记，之后库内删光也能清掉。
    var legacyIds = Set(UserDefaults.standard.stringArray(forKey: "mx-hqtotp-legacy-ids") ?? [])
    var legacyHashes = Self.purgeLegacyPlaintextSecrets()
    for e in existing where !vaultIds.contains(e.id)
        && vaultSecrets.contains(MXCrypto.normalizeTotpSecret(e.secret)) {
      legacyIds.insert(e.id); legacyHashes.insert(Self.legacySecretHash(e.secret))
    }
    UserDefaults.standard.set(Array(legacyIds), forKey: "mx-hqtotp-legacy-ids")
    UserDefaults.standard.set(Array(legacyHashes), forKey: "mx-hqtotp-legacy-secret-hashes")
    // 他模块条目原样保留；只剔本模块回写（库内 id）与旧迁移条目（哈希比对）
    var merged = existing.filter {
      !vaultIds.contains($0.id) && !legacyIds.contains($0.id)
        && !legacyHashes.contains(Self.legacySecretHash($0.secret))
    }
    merged.append(contentsOf: totps.map {
      HQTOTPItem(id: $0.id,
                 name: $0.record.platform.isEmpty ? $0.record.username : $0.record.platform,
                 secret: MXCrypto.normalizeTotpSecret($0.record.totpSecret)) })
    if merged.isEmpty {
      HQKeychain.set("hq-totp", "")
    } else if let d = try? JSONEncoder().encode(merged) {
      HQKeychain.set("hq-totp", String(data: d, encoding: .utf8) ?? "")
    }
  }

  // ---------- 同步对账 ----------
  @MainActor private func postUnlockSync() async {
    guard let rawKey = key, phase == .open else { return }
    syncStatus = "同步中…"
    do {
      try? await ensureSession(rawKey: rawKey)
      let (m, remote) = try await fetchVault()
      if m.initialized { meta = m; persistMeta() }
      let remoteFp = Self.fingerprint(remote)
      let pending = readJSON(MXPending.self, "pending.json")
      if let pending = pending, remoteFp != pending.baseFingerprint {
        // 服务器已动 + 本地待推：服务器胜，待推快照进 retained 不丢
        writeJSON(pending.items, "retained.json"); hasRetained = true
        removeFile("pending.json")
        notice = "检测到另一台设备已更新：已采用云端最新版，你离线改的版本已保留在「冲突保留快照」，不会丢。"
        applyRemote(remote, meta: m)
      } else if pending != nil {
        await persistAndPush()
      } else if remoteFp != baseFingerprint && !remote.isEmpty {
        applyRemote(remote, meta: m)
      } else {
        baseVersion = m.itemsVersion ?? baseVersion
        baseFingerprint = remoteFp
      }
      syncStatus = "已同步 " + Self.timeText()
    } catch {
      syncStatus = "离线（本地可用，联网后自动同步）"
    }
  }
  @MainActor private func applyRemote(_ cipher: [MXCipherItem], meta m: MXMeta) {
    guard let rawKey = key else { return }
    let data = MXModel.decryptVault(key: rawKey, cipherItems: cipher)
    if data.settingsQuarantined { notice = "云端设置行解不开，已隔离，未覆盖本地。"; return }
    items = data.items; settings = data.settings; memos = data.memos; quarantined = data.quarantined
    recoveryLeft = settings.recoveryHashes.count
    persistCache(cipher)
    baseVersion = m.itemsVersion; baseFingerprint = Self.fingerprint(cipher)
    syncTotpBackToLegacy()
  }
  static func timeText() -> String {
    let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: Date())
  }

  /// 本地落盘（密文缓存）+ 待推登记 + 后台推送；失败留 pending
  /// 串行入口：并发调用排队执行，后一次读到的 baseVersion/pending 是前一次落完后的
  @MainActor func persistAndPush() async {
    let prev = pushChain
    let task = Task { @MainActor [weak self] in
      await prev?.value
      await self?.persistAndPushNow()
    }
    pushChain = task
    await task.value
  }
  @MainActor private func persistAndPushNow() async {
    guard let rawKey = key else { return }
    pushDirty = false
    let cipher: [MXCipherItem]
    do {
      cipher = try MXModel.encryptAll(key: rawKey, items: items, settings: settings,
                                      memos: memos, quarantined: quarantined)
    } catch {
      // 加密失败中止：不写本地缓存、不推云端，旧好数据原样保留
      syncStatus = "加密失败，本次改动未保存（旧数据未动），请重试"
      notice = "加密失败，本次改动未保存、未同步，旧数据原样保留。请重试，仍失败先导出加密备份。"
      return
    }
    persistCache(cipher)
    writeJSON(MXPending(items: cipher, baseFingerprint: baseFingerprint), "pending.json")
    syncTotpBackToLegacy()
    do {
      try await saveItemsRemote(cipher)
      removeFile("pending.json")
      baseFingerprint = Self.fingerprint(cipher)
      syncStatus = "已同步 " + Self.timeText()
    } catch let e as ApiError where e.message.contains("not initialized") {
      // 离线建匣：联网后先 initVault 再推 pending
      do {
        let args: [String: MXJSON] = ["salt": .string(meta.salt ?? ""),
          "iterations": .number(Double(meta.iterations ?? Int64(MXCrypto.kdfIterations))),
          "verifier": .string(meta.verifier ?? ""),
          "authKey": .string(MXCrypto.authKeyHex(rawKey: rawKey))]
        let res = try await apiCall("initVault", args)
        if let sess = res["session"]?.stringValue { MXKeychain.set("mx-session", sess) }
        baseVersion = 0
        try await saveItemsRemote(cipher)
        removeFile("pending.json")
        baseFingerprint = Self.fingerprint(cipher)
        syncStatus = "已同步 " + Self.timeText()
      } catch { syncStatus = "待同步（离线改动已存本机）" }
    } catch let e as ApiError where (e.code ?? "").contains("VERSION_CONFLICT") || e.message.contains("VERSION_CONFLICT") {
      writeJSON(cipher, "retained.json"); hasRetained = true
      removeFile("pending.json")
      notice = "保存冲突：云端已被另一台更新，已采用云端版，你的版本保留在「冲突保留快照」。"
      if let (m, remote) = try? await fetchVault() { applyRemote(remote, meta: m) }
      syncStatus = "冲突已处理 " + Self.timeText()
    } catch {
      syncStatus = "待同步（离线改动已存本机）"
    }
  }
  @MainActor func schedulePush() {
    pushDirty = true
    pushTask?.cancel()
    pushTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 600_000_000)
      if Task.isCancelled { return }
      await self?.persistAndPush()
    }
  }
  @MainActor func refresh() async {
    // 刷新前先 flush 防抖窗口内的本地改动，防拉云端把刚改的冲掉/误判冲突
    if pushDirty {
      pushTask?.cancel(); pushTask = nil
      await persistAndPush()
    }
    await postUnlockSync()
  }
  @MainActor func clearRetained() { removeFile("retained.json"); hasRetained = false }
  func retainedCount() -> Int { readJSON([MXCipherItem].self, "retained.json")?.count ?? 0 }

  // ---------- 账号/备忘操作 ----------
  @MainActor func upsertAccount(_ record: MXRecord, id: String?) {
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    if let id = id, let idx = items.firstIndex(where: { $0.id == id }) {
      items[idx].record = record; items[idx].updatedAt = now
    } else {
      items.insert(MXPlainItem(id: MXCrypto.newId(), updatedAt: now, record: record), at: 0)
      if !settings.accountOrder.isEmpty { settings.accountOrder.insert(items[0].id, at: 0) }
    }
    schedulePush()
  }
  @MainActor func trashAccounts(ids: [String]) {
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    for i in items.indices where ids.contains(items[i].id) { items[i].record.deletedAt = now; items[i].updatedAt = now }
    schedulePush()
  }
  @MainActor func restoreAccount(id: String) {
    for i in items.indices where items[i].id == id {
      items[i].record.deletedAt = nil; items[i].updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
    }
    schedulePush()
  }
  @MainActor func purgeAccounts(ids: [String]) {
    items.removeAll { ids.contains($0.id) }
    settings.accountOrder.removeAll { ids.contains($0) }
    schedulePush()
  }
  @MainActor func emptyAccountBin() { purgeAccounts(ids: trashedItems.map { $0.id }) }
  @MainActor func setFlags(id: String, pinned: Bool? = nil, favorite: Bool? = nil) {
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    for i in items.indices where items[i].id == id {
      if let p = pinned { items[i].record.pinned = p }
      if let f = favorite { items[i].record.favorite = f }
      items[i].updatedAt = now  // 置顶/收藏也是改动，刷时间防合并时被旧版盖回
    }
    schedulePush()
  }
  @MainActor func touchOpened(id: String) {
    for i in items.indices where items[i].id == id {
      items[i].record.lastOpenedAt = Int64(Date().timeIntervalSince1970 * 1000)
    }
    schedulePush()
  }
  /// 筛选态拖动只传子集：子集内部顺序落到全序对应位置，其余条目相对顺序不动，
  /// 不拿子集覆盖全序（否则筛选外条目顺序全丢）。备忘同法。
  static func mergeSubsetOrder(full: [String], subset: [String], allIds: [String]) -> [String] {
    var base = full.filter { allIds.contains($0) }
    for id in allIds where !base.contains(id) { base.append(id) }
    let sub = subset.filter { base.contains($0) }
    var it = sub.makeIterator()
    let subSet = Set(sub)
    return base.map { subSet.contains($0) ? (it.next() ?? $0) : $0 }
  }
  @MainActor func reorderAccounts(idsInOrder: [String]) {
    settings.accountOrder = Self.mergeSubsetOrder(
      full: settings.accountOrder, subset: idsInOrder, allIds: liveItems.map { $0.id })
    schedulePush()
  }
  @MainActor func batchSetCategory(ids: [String], category: String) {
    let parts = MXModel.splitPath(category)
    guard category.isEmpty || (parts.count <= 2 && parts.allSatisfy({ MXModel.validLevelName($0) }))
    else { notice = "批量改分类未执行：分类最多二级、单级不能带 /。"; return }
    let category = parts.joined(separator: "/")
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    for i in items.indices where ids.contains(items[i].id) {
      items[i].record.category = category; items[i].updatedAt = now
    }
    if !category.isEmpty && !MXModel.categoryPresets.contains(category)
        && !settings.extraCategories.contains(category) {
      settings.extraCategories.append(category)
    }
    schedulePush()
  }
  /// 分类/文件夹改名或删除（new 为空=删除变未分类）：受影响条目刷 updatedAt，
  /// 防合并时被另一台旧版盖回；设置里的分类登记同步改。UI 先确认后调用。
  @MainActor func renameCategoryPath(old: String, new: String, memoMode: Bool) {
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    if memoMode {
      for i in memos.indices where MXModel.matchPath(value: memos[i].folder, selected: old) {
        memos[i].folder = new.isEmpty ? ""
          : MXModel.mapPathRename(path: memos[i].folder, old: old, new: new)
        memos[i].updatedAt = now
      }
      settings.extraMemoFolders = settings.extraMemoFolders.compactMap {
        MXModel.matchPath(value: $0, selected: old)
          ? (new.isEmpty ? nil : MXModel.mapPathRename(path: $0, old: old, new: new)) : $0
      }
      if !new.isEmpty && !settings.extraMemoFolders.contains(new) {
        settings.extraMemoFolders.append(new)
      }
    } else {
      for i in items.indices where MXModel.matchPath(value: items[i].record.category, selected: old) {
        items[i].record.category = new.isEmpty ? ""
          : MXModel.mapPathRename(path: items[i].record.category, old: old, new: new)
        items[i].updatedAt = now
      }
      settings.extraCategories = settings.extraCategories.compactMap {
        MXModel.matchPath(value: $0, selected: old)
          ? (new.isEmpty ? nil : MXModel.mapPathRename(path: $0, old: old, new: new)) : $0
      }
      if !new.isEmpty && !MXModel.categoryPresets.contains(new)
          && !settings.extraCategories.contains(new) {
        settings.extraCategories.append(new)
      }
    }
    schedulePush()
  }
  @MainActor func upsertMemo(_ memoIn: MXMemo) {
    var memo = memoIn; memo.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
    if let idx = memos.firstIndex(where: { $0.id == memo.id }) { memos[idx] = memo }
    else { memos.insert(memo, at: 0); if !settings.memoOrder.isEmpty { settings.memoOrder.insert(memo.id, at: 0) } }
    schedulePush()
  }
  @MainActor func trashMemo(id: String) {
    for i in memos.indices where memos[i].id == id {
      memos[i].deletedAt = Int64(Date().timeIntervalSince1970 * 1000); memos[i].updatedAt = memos[i].deletedAt!
    }
    schedulePush()
  }
  @MainActor func restoreMemo(id: String) {
    for i in memos.indices where memos[i].id == id {
      memos[i].deletedAt = nil; memos[i].updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
    }
    schedulePush()
  }
  @MainActor func purgeMemos(ids: [String]) {
    memos.removeAll { ids.contains($0.id) }
    settings.memoOrder.removeAll { ids.contains($0) }
    schedulePush()
  }
  @MainActor func reorderMemos(idsInOrder: [String]) {
    settings.memoOrder = Self.mergeSubsetOrder(
      full: settings.memoOrder, subset: idsInOrder, allIds: liveMemos.map { $0.id })
    schedulePush()
  }
  @MainActor func updateSettings(_ next: MXSettings) {
    settings = next.sanitized(); recoveryLeft = settings.recoveryHashes.count; schedulePush()
  }

  // ---------- 安全设置 ----------
  @MainActor func enableBiometric() -> String? {
    guard let rawKey = key else { return "还没解锁" }
    if MXKeychain.setBiometricKey(rawKey) { biometricEnabled = true; return nil }
    return "开启失败：设备未设置 Face ID/指纹，或生物识别不可用"
  }
  @MainActor func disableBiometric() { MXKeychain.clearBiometricKey(); biometricEnabled = false }

  @MainActor func enableTwoFactor(secret: String, confirmCode: String) -> (error: String?, recovery: [String]) {
    guard MXCrypto.totpVerify(secret: secret, code: confirmCode) else { return ("验证码不对，未开启", []) }
    let codes = MXCrypto.generateRecoveryCodes(count: 10)
    settings.login2faEnabled = true; settings.login2faSecret = secret
    settings.recoveryHashes = codes.map { MXCrypto.recoveryCodeHash($0) }
    recoveryLeft = codes.count; schedulePush()
    return (nil, codes)
  }
  @MainActor func regenerateRecovery() -> [String] {
    let codes = MXCrypto.generateRecoveryCodes(count: 10)
    settings.recoveryHashes = codes.map { MXCrypto.recoveryCodeHash($0) }
    recoveryLeft = codes.count; schedulePush()
    return codes
  }
  @MainActor func disableTwoFactor() async -> String? {
    if settings.passwordlessEnabled {
      if let e = await disablePasswordless() { return e }
    }
    settings.login2faEnabled = false; settings.login2faSecret = ""; settings.recoveryHashes = []
    recoveryLeft = 0; schedulePush()
    return nil
  }
  @MainActor func enablePasswordless() async -> String? {
    guard let rawKey = key else { return "还没解锁" }
    guard settings.login2faEnabled && !settings.login2faSecret.isEmpty else { return "先开启登录二次验证" }
    let wrapKey = MXCrypto.randomBytes(32); let localShare = MXCrypto.randomBytes(32)
    let serverShare = Data(zip(wrapKey, localShare).map { $0 ^ $1 })
    guard let wrapped = MXCrypto.encryptBytes(key: wrapKey, plaintext: rawKey) else { return "开启失败" }
    do {
      _ = try await apiCall("enablePasswordless",
        ["secret": .string(settings.login2faSecret), "share": .string(serverShare.base64EncodedString())])
    } catch let e as ApiError { return "开启失败，检查网络后重试。（\(e.message)）" }
    catch { return "开启失败，检查网络后重试。" }
    let bundle = ["wrappedKey": wrapped, "localShare": localShare.base64EncodedString()]
    if let d = try? JSONEncoder().encode(bundle) {
      MXKeychain.set("mx-pwless-bundle", String(data: d, encoding: .utf8) ?? "")
    }
    passwordlessLocal = true; settings.passwordlessEnabled = true; schedulePush()
    return nil
  }
  @MainActor func disablePasswordless() async -> String? {
    do { _ = try await apiCall("disablePasswordless", [:]) }
    catch let e as ApiError { return "关闭失败，检查网络后重试。（\(e.message)）" }
    catch { return "关闭失败，检查网络后重试。" }
    MXKeychain.set("mx-pwless-bundle", ""); passwordlessLocal = false
    settings.passwordlessEnabled = false; schedulePush()
    return nil
  }
  @MainActor func changePassword(current: String, new: String) async -> String? {
    guard let oldKey = key, let salt = meta.salt, let verifier = meta.verifier else { return "还没解锁" }
    guard quarantined.isEmpty else {
      return "库里有 \(quarantined.count) 行隔离数据，改密会让它们永久解不开，已阻止。先处理隔离行/用备份恢复。"
    }
    let iterations = Int(meta.iterations ?? Int64(MXCrypto.kdfIterations))
    guard let check = MXCrypto.deriveKey(password: current, saltB64: salt, iterations: iterations),
          MXCrypto.keyIsCorrect(key: check, verifierB64: verifier) else { return "当前主密码不对" }
    _ = oldKey
    let newSalt = MXCrypto.newSaltB64()
    guard let newKey = MXCrypto.deriveKey(password: new, saltB64: newSalt, iterations: MXCrypto.kdfIterations)
    else { return "密钥派生失败" }
    let hadPasswordless = settings.passwordlessEnabled
    key = newKey
    settings.passwordlessEnabled = false
    settings.unlockGraceMinutes = 30; settings.graceExplicit = true
    let cipher: [MXCipherItem]
    do {
      cipher = try MXModel.encryptAll(key: newKey, items: items, settings: settings, memos: memos, quarantined: [])
    } catch {
      key = oldKey; settings.passwordlessEnabled = hadPasswordless
      return "改密时加密失败，已中止，旧密码仍有效、数据未动。"
    }
    let newVerifier = MXCrypto.makeVerifier(key: newKey)
    if newVerifier.isEmpty {
      key = oldKey; settings.passwordlessEnabled = hadPasswordless
      return "改密时校验行生成失败，已中止，旧密码仍有效。"
    }
    let newMeta = MXMeta(initialized: true, salt: newSalt, iterations: Int64(MXCrypto.kdfIterations),
                         verifier: newVerifier, authMigrated: true,
                         itemsVersion: baseVersion)
    do {
      try await saveItemsRemote(cipher, metaOverride: newMeta)
    } catch let e as ApiError {
      key = oldKey; settings.passwordlessEnabled = hadPasswordless
      return "改密保存失败，旧密码仍有效：\(e.message)"
    } catch {
      key = oldKey; settings.passwordlessEnabled = hadPasswordless
      return "改密保存失败（离线），旧密码仍有效，联网后重试。"
    }
    meta = newMeta; persistMeta(); persistCache(cipher)
    baseFingerprint = Self.fingerprint(cipher); removeFile("pending.json")
    disableBiometric()
    MXKeychain.set("mx-pwless-bundle", ""); passwordlessLocal = false
    if hadPasswordless { _ = try? await apiCall("disablePasswordless", [:]) }
    notice = "主密码已改。生物识别/去除密码/宽限期已清除，需重新开启。"
    return nil
  }
  @MainActor func resetVault() async -> String? {
    do {
      if let rawKey = key { try? await ensureSession(rawKey: rawKey) }
      _ = try await apiCall("resetVault", [:])
    } catch let e as ApiError { return "清空失败：\(e.message)" }
    catch { return "清空失败：检查网络后重试" }
    MXKeychain.set("mx-session", ""); MXKeychain.set("mx-vault-id", "")
    MXKeychain.set("mx-pwless-bundle", ""); disableBiometric()
    for f in ["meta.json","cache.json","pending.json","retained.json","import-quarantine.json"] { removeFile(f) }
    meta = MXMeta(); key = nil; items = []; memos = []; settings = MXSettings(); quarantined = []
    hasRetained = false; passwordlessLocal = false; phase = .needsSetup
    return nil
  }
  @MainActor func revokeSession() async {
    _ = try? await apiCall("revokeSession", [:])
    MXKeychain.set("mx-session", "")
  }
  func checkForUpdate() async -> String {
    // 平台差异：内嵌随总部升版；比对安卓最新版号并明示是否已对齐（统一 HQUpdate.compare）
    guard let url = URL(string: "https://mx.vi.gs/version.json") else {
      return "查不到安卓最新版。内嵌模块对齐安卓 v\(MXCrypto.moduleVersion)，随总部 App 升版更新。"
    }
    var req = URLRequest(url: url)
    req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    req.timeoutInterval = 10
    guard let (data, resp) = try? await URLSession.shared.data(for: req),
          (resp as? HTTPURLResponse)?.statusCode == 200,
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let v = obj["versionName"] as? String ?? obj["version"] as? String,
          !v.isEmpty else {
      return "查不到安卓最新版（离线）。内嵌模块对齐安卓 v\(MXCrypto.moduleVersion)，随总部 App 升版更新。"
    }
    if HQUpdate.compare(v, MXCrypto.moduleVersion) > 0 {
      return "安卓已有新版 v\(v)；内嵌模块对齐 v\(MXCrypto.moduleVersion)，待总部 App 升版跟进（iOS 不能应用内装 APK）。"
    }
    return "已对齐安卓最新 v\(MXCrypto.moduleVersion)，随总部 App 升版更新。"
  }

  // ---------- 导入导出 ----------
  func buildBackup() -> String? {
    guard let rawKey = key, let salt = meta.salt, let verifier = meta.verifier,
          !verifier.isEmpty else { return nil }
    guard let cipher = try? MXModel.encryptAll(key: rawKey, items: items, settings: settings,
                                               memos: memos, quarantined: quarantined)
    else { return nil }
    let iso = ISO8601DateFormatter().string(from: Date())
    let json = MXModel.buildBackupJSON(salt: salt, iterations: meta.iterations ?? Int64(MXCrypto.kdfIterations),
                                       verifier: verifier, cipherItems: cipher, exportedAtISO: iso)
    return json.isEmpty ? nil : json
  }
  @MainActor func importBackup(_ backup: MXModel.BackupFile, password: String) async -> String? {
    guard (100_000...2_000_000).contains(backup.iterations),
          let saltData = Data(base64Encoded: backup.salt), (16...64).contains(saltData.count)
    else { return "备份文件参数不对（迭代次数或盐长异常），已拒绝导入" }
    guard let backupKey = MXCrypto.deriveKey(password: password, saltB64: backup.salt,
                                              iterations: Int(backup.iterations)),
          let verifier = backup.verifier, MXCrypto.keyIsCorrect(key: backupKey, verifierB64: verifier) else {
      return "备份密码不对或备份文件损坏"
    }
    let inc = MXModel.decryptVault(key: backupKey, cipherItems: backup.items)
    var byId: [String: MXPlainItem] = [:]
    for it in items { byId[it.id] = it }
    var merged = 0
    for it in inc.items {
      if let existing = byId[it.id] {
        if it.updatedAt > existing.updatedAt { byId[it.id] = it; merged += 1 }
      } else { byId[it.id] = it; merged += 1 }
    }
    items = Array(byId.values).sorted { $0.updatedAt > $1.updatedAt }
    // 备忘按 id+updatedAt 合并；设置不导入（与安卓一致）
    var memoById: [String: MXMemo] = [:]
    for m in memos { memoById[m.id] = m }
    for m in inc.memos {
      if let e = memoById[m.id] { if m.updatedAt > e.updatedAt { memoById[m.id] = m } }
      else { memoById[m.id] = m }
    }
    memos = Array(memoById.values)
    // 备份里解不开的行是备份密钥的密文，绝不并入当前库隔离区：
    // 并入后 encryptAll 会原样带回推云端（投毒：同 id 覆盖/备忘行被隔离挡住
    // 当前备忘写入）。单独存本机 import-quarantine.json 留档，不参与同步。
    if !inc.quarantined.isEmpty {
      let old = readJSON([MXCipherItem].self, "import-quarantine.json") ?? []
      var keep = old
      for q in inc.quarantined where !keep.contains(where: { $0.id == q.id && $0.ciphertext == q.ciphertext }) {
        keep.append(q)
      }
      writeJSON(keep, "import-quarantine.json")
    }
    await persistAndPush()
    let qNote = inc.quarantined.isEmpty ? ""
      : "备份里有 \(inc.quarantined.count) 行解不开，已单独留档本机（未并入当前库、不参与同步）。"
    return "导入完成：合并账号 \(merged) 条，备忘共 \(memos.count) 条（设置未导入）。" + qNote
  }
  /// 明文导入预览计数（与真导入同一判重口径，含文件内部重复）
  func previewImport(records: [MXRecord]) -> (added: Int, skippedExisting: Int, skippedInFile: Int) {
    MXModel.classifyImport(records: records, existing: liveItems.map { $0.record })
  }
  @MainActor func importPlain(records: [MXRecord]) -> (added: Int, skipped: Int) {
    // 判重集合随导入推进：文件内部重复只进第一条；只对未删除条目判重
    // （回收站里的同条不挡导入，导入后是活条目，回收站原样保留）
    var seen = Set(liveItems.map { MXModel.importDedupeKey($0.record) })
    var added = 0, skipped = 0
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    for r in records {
      // 平台必填（与编辑保存同口径）：无平台行跳过计数，不进库成无名条目
      if r.platform.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        skipped += 1; continue
      }
      let k = MXModel.importDedupeKey(r)
      if seen.contains(k) { skipped += 1; continue }
      seen.insert(k)
      items.append(MXPlainItem(id: MXCrypto.newId(), updatedAt: now, record: r)); added += 1
    }
    if added > 0 { schedulePush() }
    return (added, skipped)
  }

  // ---------- 冲突快照（可看、可单条恢复） ----------
  /// 解密冲突保留快照供查看（只读；解不开的行仍在 quarantined 里计数）
  func retainedSnapshot() -> MXModel.VaultData? {
    guard let rawKey = key, let cipher = readJSON([MXCipherItem].self, "retained.json") else { return nil }
    return MXModel.decryptVault(key: rawKey, cipherItems: cipher)
  }
  /// 把快照里一条账号恢复进当前库（同 id 覆盖当前版，更新时间刷新；快照本身保留）
  @MainActor func restoreRetainedAccount(id: String) -> Bool {
    guard let snap = retainedSnapshot(),
          let found = snap.items.first(where: { $0.id == id }) else { return false }
    var record = found.record; record.deletedAt = nil
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    if let idx = items.firstIndex(where: { $0.id == id }) {
      items[idx].record = record; items[idx].updatedAt = now
    } else {
      items.insert(MXPlainItem(id: id, updatedAt: now, record: record), at: 0)
    }
    schedulePush()
    return true
  }
  @MainActor func restoreRetainedMemo(id: String) -> Bool {
    guard let snap = retainedSnapshot(),
          var found = snap.memos.first(where: { $0.id == id }) else { return false }
    found.deletedAt = nil
    found.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
    if let idx = memos.firstIndex(where: { $0.id == id }) { memos[idx] = found }
    else { memos.insert(found, at: 0) }
    schedulePush()
    return true
  }
  /// 敏感操作二次验证的主密码校验（不改变解锁状态）
  func verifyMasterPassword(_ password: String) -> Bool {
    guard let salt = meta.salt, let verifier = meta.verifier else { return false }
    let iterations = Int(meta.iterations ?? Int64(MXCrypto.kdfIterations))
    guard let check = MXCrypto.deriveKey(password: password, saltB64: salt, iterations: iterations)
    else { return false }
    return MXCrypto.keyIsCorrect(key: check, verifierB64: verifier)
  }

  // ---------- 上锁 / 宽限 / 剪贴板 ----------
  @MainActor func lockNow() {
    key = nil; pendingKey = nil; pendingData = nil
    // settings 含 2FA 密钥/恢复码哈希，上锁一并清内存，不只清条目
    items = []; memos = []; quarantined = []; settings = MXSettings()
    recoveryLeft = 0; notice = ""
    pushTask?.cancel(); pushTask = nil; pushDirty = false
    softLocked = false; softLockNotice = ""
    phase = meta.initialized ? .locked : .needsSetup
  }
  @MainActor func onBackground() {
    if phase == .open { backgroundAt = Date() }
  }
  @MainActor func onForeground() {
    guard phase == .open, let at = backgroundAt else { return }
    backgroundAt = nil
    let grace = settings.unlockGraceMinutes
    if grace <= 0 || Date().timeIntervalSince(at) > Double(grace * 60) {
      lockNow()
    } else {
      softLocked = true  // 宽限内软锁：Face ID 快速回（密钥保留内存）
    }
  }
  @MainActor func softUnlock() {
    // 软锁只认生物识别（Face ID / 指纹），不用设备密码兜底；
    // 无法验证或验证失败一律不放行、保持软锁。
    // 软锁不是唯一路径：点「立即全锁」进锁屏页可用主密码（或验证码）解锁，不会锁死。
    let ctx = LAContext(); var err: NSError?
    if ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) {
      ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "回到密匣") { ok, _ in
        DispatchQueue.main.async {
          if ok { self.softLocked = false; self.softLockNotice = "" }
          else {
            self.softLockNotice = "验证未通过，密匣保持锁定。可重试，或点「立即全锁」后用主密码（或验证码）解锁。"
          }
        }
      }
    } else {
      softLockNotice = "这台设备现在无法用 Face ID / 指纹验证（可能未设置或已被停用），密匣保持锁定。点「立即全锁」后用主密码（或验证码）解锁。"
    }
  }
  static func copyWithExpiry(_ text: String) {
    // 系统级过期 + 只在本机：60 秒自动清、不进通用剪贴板跨设备同步
    UIPasteboard.general.setItems(
      [[UIPasteboard.typeAutomatic: text]],
      options: [.expirationDate: Date().addingTimeInterval(60), .localOnly: true])
  }
}
