import SwiftUI
import UIKit
import UniformTypeIdentifiers
import LocalAuthentication

// 密匣「设置」（底栏第三页，分组顺序对齐安卓）：
// 同步 / 工具 / 解锁与宽限 / 指纹人脸 / 修改主密码 / 登录二次验证 /
// 去除密码 / 数据导入导出 / 危险区 / 检查更新与版本。
// 敏感操作（导出备份、清冲突快照、重生成恢复码、关闭二次验证、
// 开关去除密码、清空重建）先二次验证：Face ID/设备密码，
// 设备无法验证时改输主密码；验证不过不执行。
struct MXMoreView: View {
  @ObservedObject var store: MXStore
  @State private var sheet = ""
  @State private var msg = ""
  @State private var exportURL: URL?
  @State private var showBackupImport = false
  @State private var showPlainImport = false
  @State private var pendingBackup: MXModel.BackupFile?
  @State private var backupPw = ""
  @State private var plainPreview: [MXRecord] = []
  @State private var showPlainPreview = false
  // 二次验证 / 去除密码（原二级弹层，现按安卓顺序直接排在设置页）
  @State private var newSecret = ""; @State private var confirmCode = ""
  @State private var recoveryShown: [String] = []
  // 敏感操作二次验证
  @State private var pendingAction: (() -> Void)? = nil
  @State private var pendingLabel = ""
  @State private var showReauthPw = false
  @State private var reauthPw = ""
  @State private var reauthMsg = ""

  func requireAuth(_ label: String, _ action: @escaping () -> Void) {
    let ctx = LAContext(); var err: NSError?
    if ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) {
      ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: label) { ok, _ in
        DispatchQueue.main.async {
          if ok { action() }
          else { msg = "验证未通过，「\(label)」未执行。" }
        }
      }
    } else {
      // 设备无法用 Face ID/设备密码验证时，改输主密码验证，不直接放行
      pendingAction = action; pendingLabel = label; reauthPw = ""; reauthMsg = ""; showReauthPw = true
    }
  }

  var body: some View {
    Form {
      // 1 同步（首位）
      Section {
        Text("在线解锁拉取、改动推送，云端只存密文（端到端加密）。")
          .font(.caption).foregroundColor(MXTheme.muted)
        Text(store.syncStatus).foregroundColor(MXTheme.text)
        Button { Task { await store.refresh(); msg = store.syncStatus } } label: {
          Text("立即同步").mxYellowLabel()
        }.buttonStyle(.plain)
        if store.hasRetained {
          Text("冲突保留快照：\(store.retainedCount()) 行（离线版本未丢，可查看、单条恢复；确认云端无误后可清）")
            .font(.caption).foregroundColor(.orange)
          Button("查看冲突快照") { sheet = "retained" }.foregroundColor(MXTheme.gold)
          Button("清除冲突保留快照", role: .destructive) {
            requireAuth("清除冲突保留快照") { store.clearRetained(); msg = "冲突保留快照已清除" }
          }.foregroundColor(MXTheme.danger)
        }
        if !store.quarantined.isEmpty {
          Text("隔离行 \(store.quarantined.count) 行：解不开的行原样保留随每次保存带回，绝不丢。")
            .font(.caption).foregroundColor(.orange)
        }
      } header: {
        Text("同步").foregroundColor(MXTheme.gold)
      }.listRowBackground(MXTheme.panel)

      // 2 工具
      Section {
        Button("密码体检（太弱 / 重复 / 超两年未换）") { sheet = "health" }
          .foregroundColor(MXTheme.text)
        Button("动态码集中页") { sheet = "totp" }.foregroundColor(MXTheme.text)
        Button("重复账号查重") { sheet = "dup" }.foregroundColor(MXTheme.text)
        Button("账号回收站（\(store.trashedItems.count)）") { sheet = "trashAccounts" }
          .foregroundColor(MXTheme.text)
        Button("备忘回收站（\(store.trashedMemos.count)）") { sheet = "trashMemos" }
          .foregroundColor(MXTheme.text)
        Button("查看本机 vaultId（配对另一台）") { sheet = "vaultId" }
          .foregroundColor(MXTheme.text)
        Text("防窥：切后台全 App 模糊遮罩已开。iOS 没有安卓 FLAG_SECURE 等价物，截屏无法阻止（平台限制）；复制内容 60 秒自动清剪贴板。")
          .font(.caption).foregroundColor(MXTheme.muted)
        Button("注销本机会话（revokeSession）") {
          Task { await store.revokeSession(); msg = "会话已注销，下次同步自动重新换取" }
        }.foregroundColor(MXTheme.gold)
      } header: {
        Text("工具").foregroundColor(MXTheme.gold)
      }.listRowBackground(MXTheme.panel)

      // 3 解锁与宽限
      Section {
        Picker("宽限期", selection: Binding(
          get: { store.settings.unlockGraceMinutes },
          set: { v in var s = store.settings; s.unlockGraceMinutes = v; s.graceExplicit = true; store.updateSettings(s) })) {
          Text("立即锁").tag(0); Text("5分钟").tag(5); Text("10分钟").tag(10)
          Text("30分钟").tag(30); Text("60分钟").tag(60)
        }.foregroundColor(MXTheme.text)
        Text("切后台自动上锁：宽限期（默认 30 分钟）内回前台是软锁，只认 Face ID / 指纹快速回；超时全锁清密钥，改用主密码（或验证码）解锁。")
          .font(.caption).foregroundColor(MXTheme.muted)
      } header: {
        Text("解锁与宽限").foregroundColor(MXTheme.gold)
      }.listRowBackground(MXTheme.panel)

      // 4 指纹 / 人脸解锁
      Section {
        if store.biometricEnabled {
          Text("已开启（钥匙串托管库密钥）").foregroundColor(MXTheme.text)
          Button("关闭 Face ID / 指纹解锁", role: .destructive) {
            store.disableBiometric(); msg = "已关闭"
          }.foregroundColor(MXTheme.danger)
        } else {
          Text("未开启").foregroundColor(MXTheme.muted)
          Button("开启 Face ID / 指纹解锁") {
            msg = store.enableBiometric() ?? "已开启，下次锁定页可用"
          }.foregroundColor(MXTheme.gold)
        }
      } header: {
        Text("指纹 / 人脸解锁").foregroundColor(MXTheme.gold)
      }.listRowBackground(MXTheme.panel)

      // 5 修改主密码
      Section {
        Button("修改主密码") { sheet = "changePw" }.foregroundColor(MXTheme.text)
        Text("改密会全库重加密；生物识别、去除密码会被清除，宽限期回到默认 30 分钟，需重新开启/调整。")
          .font(.caption).foregroundColor(MXTheme.muted)
      } header: {
        Text("主密码").foregroundColor(MXTheme.gold)
      }.listRowBackground(MXTheme.panel)

      // 6 登录二次验证
      Section {
        if store.settings.login2faEnabled {
          Text("已开启 · 恢复码剩余 \(store.recoveryLeft) 个").foregroundColor(MXTheme.text)
          Button("重新生成恢复码（旧的作废）") {
            requireAuth("重新生成恢复码") {
              recoveryShown = store.regenerateRecovery()
              msg = "恢复码已整批重生成，记下下方新码"
            }
          }.foregroundColor(MXTheme.gold)
          Button("关闭二次验证", role: .destructive) {
            requireAuth("关闭二次验证") {
              Task { msg = await store.disableTwoFactor() ?? "已关闭" }
            }
          }.foregroundColor(MXTheme.danger)
        } else {
          Text("未开启").foregroundColor(MXTheme.muted)
          Button("生成二次验证密钥") { newSecret = MXCrypto.generateTotpSecret() }
            .foregroundColor(MXTheme.gold)
          if !newSecret.isEmpty {
            Text("把密钥加到验证器 App，或复制 otpauth 链接：")
              .font(.caption).foregroundColor(MXTheme.muted)
            Text(newSecret).font(.system(.caption, design: .monospaced))
              .foregroundColor(MXTheme.text).textSelection(.disabled)
            Button("复制 otpauth 链接（60秒自动清）") {
              MXStore.copyWithExpiry(MXCrypto.buildOtpAuth(issuer: "大明密匣", account: "login", secret: newSecret))
            }.foregroundColor(MXTheme.gold)
            TextField("输入验证器 6 位码确认", text: $confirmCode)
              .keyboardType(.numberPad).foregroundColor(MXTheme.text)
            Button("确认开启") {
              let res = store.enableTwoFactor(secret: newSecret, confirmCode: confirmCode)
              if let e = res.error { msg = e } else {
                recoveryShown = res.recovery; newSecret = ""; confirmCode = ""
                msg = "二次验证已开启，记下下方恢复码"
              }
            }.foregroundColor(MXTheme.gold)
          }
        }
        if !recoveryShown.isEmpty {
          Text("恢复码（只显示这一次，抄下来放好）：").font(.caption).foregroundColor(.orange)
          ForEach(recoveryShown, id: \.self) { c in
            Text(c).font(.system(.body, design: .monospaced))
              .foregroundColor(MXTheme.text).textSelection(.disabled)
          }
        }
      } header: {
        Text("登录二次验证").foregroundColor(MXTheme.gold)
      }.listRowBackground(MXTheme.panel)

      // 7 去除密码
      Section {
        if store.settings.passwordlessEnabled || store.passwordlessLocal {
          Text("已开启：锁定页只需验证器动态码（本机分片+服务器分片拼出解锁密钥），也可 Face ID / 改用主密码。主密码仍保留作找回。")
            .font(.caption).foregroundColor(MXTheme.muted)
          Button("重新启用密码（关闭去除密码）", role: .destructive) {
            requireAuth("关闭去除密码") {
              Task { msg = await store.disablePasswordless() ?? "已关闭，恢复主密码解锁" }
            }
          }.foregroundColor(MXTheme.danger)
        } else {
          Text("未开启。开启后锁定页只需动态码：本机分片+服务器分片拼出解锁密钥，主密码仍保留作找回。须先开启二次验证。切后台仍自动上锁。")
            .font(.caption).foregroundColor(MXTheme.muted)
          Button("开启去除密码") {
            requireAuth("开启去除密码") {
              Task { msg = await store.enablePasswordless() ?? "已开启，下次锁定页用验证码解锁" }
            }
          }.foregroundColor(MXTheme.gold)
        }
      } header: {
        Text("去除密码").foregroundColor(MXTheme.gold)
      }.listRowBackground(MXTheme.panel)

      // 8 数据导入导出
      Section {
        Text("iOS 用分享面板/文件 App 保存（替代安卓导出文件夹授权）。备份用主密码加密，设置不含在内；文件名带日期。")
          .font(.caption).foregroundColor(MXTheme.muted)
        Button {
          requireAuth("导出加密备份") {
            if let json = store.buildBackup() {
              // 独立临时子目录 + 文件保护；旧子目录 >10 分钟清、本次 10 分钟后删
              MXStore.cleanupOldBackupTemps()
              let fm = FileManager.default
              let dir = fm.temporaryDirectory
                .appendingPathComponent("mx-backup-export", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
              let url = dir.appendingPathComponent(MXModel.backupFileName())
              do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                try Data(json.utf8).write(to: url, options: [.atomic, .completeFileProtection])
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 600) {
                  try? FileManager.default.removeItem(at: dir)
                }
                exportURL = url; msg = "✅ 加密备份已生成，点下方分享保存（临时文件 10 分钟后自动删）"
              } catch { exportURL = nil; msg = "⚠️ 导出失败：备份文件没写成，请重试" }
            } else { msg = "导出失败（未解锁或加密失败）" }
          }
        } label: {
          Text("导出加密备份").mxYellowLabel()
        }.buttonStyle(.plain)
        if let url = exportURL, FileManager.default.fileExists(atPath: url.path) {
          ShareLink(item: url) { Text("分享加密备份文件（\(url.lastPathComponent)）") }
            .foregroundColor(MXTheme.gold)
        }
        Button("导入加密备份") { showBackupImport = true }.foregroundColor(MXTheme.text)
        if pendingBackup != nil {
          SecureField("备份的主密码", text: $backupPw).foregroundColor(MXTheme.text)
          Button("确认导入（按更新时间合并，设置不导入）") {
            Task {
              if let b = pendingBackup {
                msg = await store.importBackup(b, password: backupPw) ?? ""
                pendingBackup = nil; backupPw = ""
              }
            }
          }.foregroundColor(MXTheme.gold)
        }
        Button("明文导入 CSV/JSON（先预览判重）") { showPlainImport = true }
          .foregroundColor(MXTheme.text)
        Text("明文判重：与库内完全相同者跳过，文件内部重复只进第一条、无平台的行跳过；预览会先报将新增/跳过条数。")
          .font(.caption).foregroundColor(MXTheme.muted)
      } header: {
        Text("数据导入 / 导出").foregroundColor(MXTheme.gold)
      }.listRowBackground(MXTheme.panel)

      // 9 危险区（独立）
      Section {
        Text("清空会删云端密文和本机缓存、vaultId、会话与解锁凭证，不可恢复。先导出加密备份再清空。")
          .font(.caption).foregroundColor(MXTheme.danger)
        Button("清空密匣并重建", role: .destructive) {
          requireAuth("清空密匣并重建") { sheet = "reset" }
        }.foregroundColor(MXTheme.danger)
      } header: {
        Text("危险区").foregroundColor(MXTheme.danger)
      }.listRowBackground(MXTheme.panel)

      // 10 检查更新与版本
      Section {
        Text("原生版 v\(MXCrypto.moduleVersion)（内嵌模块对齐安卓，随总部 App 升版更新）。端到端加密：云端只存密文。没有网页版（app.mx.vi.gs 已下线），完整功能就在本模块。")
          .font(.caption).foregroundColor(MXTheme.muted)
        Button("检查更新") { Task { msg = await store.checkForUpdate() } }
          .foregroundColor(MXTheme.gold)
      } header: {
        Text("检查更新与版本").foregroundColor(MXTheme.gold)
      }.listRowBackground(MXTheme.panel)

      if !msg.isEmpty {
        Section { Text(msg).foregroundColor(.orange) }.listRowBackground(MXTheme.panel)
      }
    }
    .mxScreen().mxPrivacyCover(store)
    // 多呈现锚点：sheet/fileImporter 各挂独立锚点，防同视图多呈现哑火
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
    .sheet(isPresented: Binding(get: { !sheet.isEmpty }, set: { if !$0 { sheet = "" } })) {
      if sheet == "health" { MXHealthView(store: store) }
      else if sheet == "totp" { MXTotpCenterView(store: store) }
      else if sheet == "dup" { MXDuplicatesView(store: store) }
      else if sheet == "trashAccounts" { MXTrashView(store: store, memoMode: false) }
      else if sheet == "trashMemos" { MXTrashView(store: store, memoMode: true) }
      else if sheet == "retained" { MXRetainedView(store: store) }
      else if sheet == "changePw" { MXChangePwView(store: store) }
      else if sheet == "vaultId" { MXVaultIdView(store: store) }
      else if sheet == "reset" { MXResetView(store: store) }
      else { Text("") }
    }
        Color.clear.frame(width: 0, height: 0)
    .sheet(isPresented: $showReauthPw) {
      NavigationView {
        Form {
          Section("二次验证：\(pendingLabel)") {
            Text("这台设备无法用 Face ID / 设备密码验证，请输入主密码确认。验证不过不执行。")
              .font(.caption).foregroundColor(MXTheme.muted)
            SecureField("主密码", text: $reauthPw).foregroundColor(MXTheme.text)
            if !reauthMsg.isEmpty { Text(reauthMsg).foregroundColor(.orange) }
            Button { 
              if store.verifyMasterPassword(reauthPw) {
                let action = pendingAction
                pendingAction = nil; reauthPw = ""; reauthMsg = ""; showReauthPw = false
                // 等 reauth sheet 退完再执行（动作可能再弹 sheet/alert，如清空/导出）
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { action?() }
              } else { reauthMsg = "主密码不对，「\(pendingLabel)」未执行，请重试。" }
            } label: {
              Text("验证并继续").mxYellowLabel()
            }.buttonStyle(.plain)
            Button("取消") {
              pendingAction = nil; reauthPw = ""; showReauthPw = false
              msg = "已取消，「\(pendingLabel)」未执行。"
            }.foregroundColor(MXTheme.gold)
          }.listRowBackground(MXTheme.panel)
        }
        .mxScreen().mxPrivacyCover(store)
        .navigationTitle("二次验证")
        .toolbarBackground(MXTheme.bg, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
      }
    }
        Color.clear.frame(width: 0, height: 0)
    .fileImporter(isPresented: $showBackupImport,
                  allowedContentTypes: [.json, .plainText, .data]) { result in
      switch result {
      case .failure(let e):
        let ns = e as NSError
        msg = (ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError)
          ? "已取消选择备份文件，未导入。"
          : "选文件失败：\(e.localizedDescription)。若是权限问题，请把备份先存到「文件」App 再选。"
      case .success(let url):
        if MXModel.importFileTooLarge(url) {
          msg = "备份文件太大（超过 16MB），这不像大明密匣加密备份，已拒绝导入。"; return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        let text = try? String(contentsOf: url, encoding: .utf8)
        if scoped { url.stopAccessingSecurityScopedResource() }
        guard let text, text.utf8.count <= MXModel.maxImportBytes else {
          msg = "读不到所选备份文件（可能没权限、文件已移走或超过 16MB），请存到「文件」App 后重新选择。"
          return
        }
        do { pendingBackup = try MXModel.parseBackup(text); msg = "备份已读取，输入备份主密码后确认导入" }
        catch { msg = "备份文件不对（不是大明密匣加密备份）" }
      }
    }
        Color.clear.frame(width: 0, height: 0)
    .fileImporter(isPresented: $showPlainImport,
                  allowedContentTypes: [.json, .commaSeparatedText, .plainText, .data]) { result in
      switch result {
      case .failure(let e):
        let ns = e as NSError
        msg = (ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError)
          ? "已取消选择导入文件，未导入。"
          : "选文件失败：\(e.localizedDescription)。若是权限问题，请把文件先存到「文件」App 再选。"
      case .success(let url):
        if MXModel.importFileTooLarge(url) {
          msg = "导入文件太大（超过 16MB），已拒绝导入。"; return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        let text = try? String(contentsOf: url, encoding: .utf8)
        if scoped { url.stopAccessingSecurityScopedResource() }
        guard let text, text.utf8.count <= MXModel.maxImportBytes else {
          msg = "读不到所选导入文件（可能没权限、文件已移走或超过 16MB），请存到「文件」App 后重新选择。"
          return
        }
        let isCSV = url.pathExtension.lowercased() == "csv"
        do {
          plainPreview = isCSV ? try MXModel.parsePlainImportCSV(text)
                               : try MXModel.parsePlainImportJSON(text)
          // 等 fileImporter 退完再弹预览 sheet
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { showPlainPreview = true }
        } catch { msg = "导入文件解析失败（CSV 需表头行且平台必填，JSON 需账号数组且平台必填）" }
      }
    }
        Color.clear.frame(width: 0, height: 0)
    .sheet(isPresented: $showPlainPreview) {
      NavigationView {
        let counts = store.previewImport(records: plainPreview)
        List {
          Section {
            Text("文件共 \(plainPreview.count) 条：将新增 \(counts.added) 条，"
                 + "跳过 \(counts.skippedExisting + counts.skippedInFile) 条"
                 + "（与库内重复 \(counts.skippedExisting)，文件内部重复/无平台 \(counts.skippedInFile)）")
              .foregroundColor(MXTheme.text)
          } header: {
            Text("导入预览").foregroundColor(MXTheme.gold)
          }.listRowBackground(MXTheme.panel)
          Section {
            ForEach(Array(plainPreview.enumerated()), id: \.offset) { _, r in
              Text("\(r.platform) · \(r.username)").foregroundColor(MXTheme.text)
            }
          }.listRowBackground(MXTheme.panel)
          Section {
            Button {
              let res = store.importPlain(records: plainPreview)
              msg = "明文导入完成：新增 \(res.added) 条，判重跳过 \(res.skipped) 条"
              showPlainPreview = false
            } label: {
              Text("确认导入 \(counts.added) 条").mxYellowLabel()
            }.buttonStyle(.plain).disabled(counts.added == 0)
            Button("取消") { showPlainPreview = false }.foregroundColor(MXTheme.gold)
          }.listRowBackground(MXTheme.bg)
        }
        .listStyle(.plain).mxScreen().mxPrivacyCover(store)
        .navigationTitle("明文导入预览")
        .toolbarBackground(MXTheme.bg, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
      }
    }
      }
    }
  }
}

struct MXHealthView: View {
  @ObservedObject var store: MXStore
  @Environment(\.dismiss) var dismiss
  @State private var editing: MXPlainItem?
  var body: some View {
    let rep = MXModel.healthScan(items: store.items,
                                 nowMs: Int64(Date().timeIntervalSince1970 * 1000))
    NavigationView {
      Form {
        Section("太弱（\(rep.weak.count)）") {
          if rep.weak.isEmpty { Text("没有弱密码").foregroundColor(.green) }
          ForEach(rep.weak) { item in
            Button {
              editing = item
            } label: {
              HStack {
                VStack(alignment: .leading, spacing: 2) {
                  Text("\(item.record.platform) · \(item.record.username)")
                    .foregroundColor(MXTheme.text)
                  Text("弱字段：" + MXModel.weakPasswordFields(item.record).joined(separator: "、"))
                    .font(.caption).foregroundColor(.orange)
                }
                Spacer()
                Text("去改").font(.caption).foregroundColor(MXTheme.gold)
              }
            }
          }
        }.listRowBackground(MXTheme.panel)
        Section("重复使用同一密码（\(rep.reusedGroups.count) 组）") {
          if rep.reusedGroups.isEmpty { Text("没有重复密码").foregroundColor(.green) }
          ForEach(Array(rep.reusedGroups.enumerated()), id: \.offset) { _, g in
            ForEach(g) { item in
              Button {
                editing = item
              } label: {
                HStack {
                  Text("\(item.record.platform) · \(item.record.username)")
                    .foregroundColor(MXTheme.text)
                  Spacer()
                  Text("去改").font(.caption).foregroundColor(MXTheme.gold)
                }
              }
            }
          }
        }.listRowBackground(MXTheme.panel)
        Section("超两年未更新（\(rep.old.count)）") {
          if rep.old.isEmpty { Text("没有超期未换的").foregroundColor(.green) }
          ForEach(rep.old) { item in
            Button {
              editing = item
            } label: {
              HStack {
                VStack(alignment: .leading, spacing: 2) {
                  Text("\(item.record.platform) · \(item.record.username)")
                    .foregroundColor(MXTheme.text)
                  Text("更新于 " + MXMemosView.absolute(item.updatedAt))
                    .font(.caption).foregroundColor(MXTheme.muted)
                }
                Spacer()
                Text("去改").font(.caption).foregroundColor(MXTheme.gold)
              }
            }
          }
        }.listRowBackground(MXTheme.panel)
        Section {
          Text("体检只在本机算，不上传。弱：短于8位，或字符类≤1，或≤10位且字符类≤2（主/二级/三级/支付密码都查）。超两年按条目更新时间算（改任何字段都会刷新该时间）。点任意一条直达编辑，密码框旁「生成」可一键生成新密码。")
            .font(.caption).foregroundColor(MXTheme.muted)
        }.listRowBackground(MXTheme.panel)
      }
      .mxScreen().mxPrivacyCover(store)
      .navigationTitle("密码体检")
      .toolbarBackground(MXTheme.bg, for: .navigationBar)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .toolbar { ToolbarItem(placement: .navigationBarTrailing) {
        Button("关闭") { dismiss() }.foregroundColor(MXTheme.gold) } }
      .sheet(item: $editing) { item in MXAccountEditView(store: store, existing: item) }
    }
  }
}

struct MXDuplicatesView: View {
  @ObservedObject var store: MXStore
  @Environment(\.dismiss) var dismiss
  @State private var editing: MXPlainItem?
  var body: some View {
    let groups = MXModel.duplicateGroups(items: store.items)
    NavigationView {
      Form {
        if groups.isEmpty {
          Section { Text("没有重复账号（同平台+同用户名）").foregroundColor(.green) }
            .listRowBackground(MXTheme.panel)
        }
        ForEach(Array(groups.enumerated()), id: \.offset) { _, g in
          Section("\(g.first?.record.platform ?? "") · \(g.first?.record.username ?? "")（\(g.count) 条）") {
            ForEach(g) { item in
              HStack {
                Text("更新于 " + MXMemosView.absolute(item.updatedAt))
                  .font(.caption).foregroundColor(MXTheme.muted)
                Spacer()
                Button("编辑") { editing = item }.font(.caption).foregroundColor(MXTheme.gold)
                Button("移到回收站", role: .destructive) { store.trashAccounts(ids: [item.id]) }
                  .font(.caption).foregroundColor(MXTheme.danger)
              }
            }
          }.listRowBackground(MXTheme.panel)
        }
      }
      .mxScreen().mxPrivacyCover(store)
      .navigationTitle("重复账号查重")
      .toolbarBackground(MXTheme.bg, for: .navigationBar)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .toolbar { ToolbarItem(placement: .navigationBarTrailing) {
        Button("关闭") { dismiss() }.foregroundColor(MXTheme.gold) } }
      .sheet(item: $editing) { item in MXAccountEditView(store: store, existing: item) }
    }
  }
}

struct MXTrashView: View {
  @ObservedObject var store: MXStore
  let memoMode: Bool
  @Environment(\.dismiss) var dismiss
  @State private var confirmPurgeId = ""
  @State private var confirmEmpty = false
  var body: some View {
    NavigationView {
      Form {
        if memoMode {
          if store.trashedMemos.isEmpty {
            Section { Text("备忘回收站是空的").foregroundColor(MXTheme.muted) }
              .listRowBackground(MXTheme.panel)
          }
          ForEach(store.trashedMemos) { memo in
            HStack {
              VStack(alignment: .leading, spacing: 2) {
                Text(memo.title.isEmpty ? "（无标题）" : memo.title)
                  .foregroundColor(MXTheme.text)
                Text("删除于 " + MXMemosView.absolute(memo.deletedAt ?? memo.updatedAt))
                  .font(.caption2).foregroundColor(MXTheme.muted)
              }
              Spacer()
              Button("恢复") { store.restoreMemo(id: memo.id) }
                .font(.caption).foregroundColor(MXTheme.gold)
              Button("彻底删", role: .destructive) { confirmPurgeId = memo.id }
                .font(.caption).foregroundColor(MXTheme.danger)
            }.listRowBackground(MXTheme.panel)
          }
          if !store.trashedMemos.isEmpty {
            Button("清空备忘回收站", role: .destructive) { confirmEmpty = true }
              .foregroundColor(MXTheme.danger).listRowBackground(MXTheme.panel)
          }
        } else {
          if store.trashedItems.isEmpty {
            Section { Text("账号回收站是空的").foregroundColor(MXTheme.muted) }
              .listRowBackground(MXTheme.panel)
          }
          ForEach(store.trashedItems) { item in
            HStack {
              VStack(alignment: .leading, spacing: 2) {
                Text("\(item.record.platform) · \(item.record.username)")
                  .foregroundColor(MXTheme.text)
                Text("删除于 " + MXMemosView.absolute(item.record.deletedAt ?? item.updatedAt))
                  .font(.caption2).foregroundColor(MXTheme.muted)
              }
              Spacer()
              Button("恢复") { store.restoreAccount(id: item.id) }
                .font(.caption).foregroundColor(MXTheme.gold)
              Button("彻底删", role: .destructive) { confirmPurgeId = item.id }
                .font(.caption).foregroundColor(MXTheme.danger)
            }.listRowBackground(MXTheme.panel)
          }
          if !store.trashedItems.isEmpty {
            Button("清空账号回收站", role: .destructive) { confirmEmpty = true }
              .foregroundColor(MXTheme.danger).listRowBackground(MXTheme.panel)
          }
        }
      }
      .mxScreen().mxPrivacyCover(store)
      .navigationTitle(memoMode ? "备忘回收站" : "账号回收站")
      .toolbarBackground(MXTheme.bg, for: .navigationBar)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .toolbar { ToolbarItem(placement: .navigationBarTrailing) {
        Button("关闭") { dismiss() }.foregroundColor(MXTheme.gold) } }
      .confirmationDialog("彻底删除后不可恢复，确认？", isPresented: Binding(
        get: { !confirmPurgeId.isEmpty }, set: { if !$0 { confirmPurgeId = "" } }),
        titleVisibility: .visible) {
        Button("彻底删除", role: .destructive) {
          if memoMode { store.purgeMemos(ids: [confirmPurgeId]) }
          else { store.purgeAccounts(ids: [confirmPurgeId]) }
          confirmPurgeId = ""
        }
        Button("取消", role: .cancel) { confirmPurgeId = "" }
      }
      .confirmationDialog("清空回收站后全部不可恢复，确认？", isPresented: $confirmEmpty,
                          titleVisibility: .visible) {
        Button("清空回收站", role: .destructive) {
          if memoMode { store.purgeMemos(ids: store.trashedMemos.map { $0.id }) }
          else { store.emptyAccountBin() }
        }
        Button("取消", role: .cancel) {}
      }
    }
  }
}

/// 冲突保留快照：可看（账号/备忘清单，正文与密码不显示）、可单条恢复
struct MXRetainedView: View {
  @ObservedObject var store: MXStore
  @Environment(\.dismiss) var dismiss
  @State private var snap: MXModel.VaultData?
  @State private var msg = ""
  @State private var confirmAccountId = ""
  @State private var confirmMemoId = ""
  var body: some View {
    NavigationView {
      Form {
        Section {
          Text("这是同步冲突时保留下来的离线版本。恢复单条会覆盖当前库里同条内容（更新时间刷新），快照本身保留；确认无误后回设置「同步」区清除快照。")
            .font(.caption).foregroundColor(MXTheme.muted)
          if !msg.isEmpty { Text(msg).font(.caption).foregroundColor(.orange) }
        }.listRowBackground(MXTheme.panel)
        if let snap = snap {
          Section("快照账号（\(snap.items.count)）") {
            if snap.items.isEmpty { Text("快照里没有账号").foregroundColor(MXTheme.muted) }
            ForEach(snap.items) { item in
              HStack {
                VStack(alignment: .leading, spacing: 2) {
                  Text("\(item.record.platform) · \(item.record.username)")
                    .foregroundColor(MXTheme.text)
                  Text("更新于 " + MXMemosView.absolute(item.updatedAt)
                       + (item.record.deletedAt != nil ? " · 快照中已删除" : ""))
                    .font(.caption2).foregroundColor(MXTheme.muted)
                }
                Spacer()
                Button("恢复此条") { confirmAccountId = item.id }
                  .font(.caption).foregroundColor(MXTheme.gold)
              }
            }
          }.listRowBackground(MXTheme.panel)
          Section("快照备忘（\(snap.memos.count)）") {
            if snap.memos.isEmpty { Text("快照里没有备忘").foregroundColor(MXTheme.muted) }
            ForEach(snap.memos) { memo in
              HStack {
                VStack(alignment: .leading, spacing: 2) {
                  Text(memo.title.isEmpty ? "（无标题）" : memo.title)
                    .foregroundColor(MXTheme.text)
                  Text("更新于 " + MXMemosView.absolute(memo.updatedAt))
                    .font(.caption2).foregroundColor(MXTheme.muted)
                }
                Spacer()
                Button("恢复此条") { confirmMemoId = memo.id }
                  .font(.caption).foregroundColor(MXTheme.gold)
              }
            }
          }.listRowBackground(MXTheme.panel)
          if !snap.quarantined.isEmpty {
            Section {
              Text("快照里还有 \(snap.quarantined.count) 行解不开（隔离保留，不在此显示）。")
                .font(.caption).foregroundColor(.orange)
            }.listRowBackground(MXTheme.panel)
          }
        } else {
          Section { Text("快照读取中…").foregroundColor(MXTheme.muted) }
            .listRowBackground(MXTheme.panel)
        }
      }
      .mxScreen().mxPrivacyCover(store)
      .navigationTitle("冲突保留快照")
      .toolbarBackground(MXTheme.bg, for: .navigationBar)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .toolbar { ToolbarItem(placement: .navigationBarTrailing) {
        Button("关闭") { dismiss() }.foregroundColor(MXTheme.gold) } }
      .onAppear { snap = store.retainedSnapshot() }
      .confirmationDialog("恢复此条将覆盖当前库同条内容，确认？", isPresented: Binding(
        get: { !confirmAccountId.isEmpty }, set: { if !$0 { confirmAccountId = "" } }),
        titleVisibility: .visible) {
        Button("恢复此条") {
          msg = store.restoreRetainedAccount(id: confirmAccountId)
            ? "已恢复该账号到当前库（快照仍保留）" : "恢复失败：快照里找不到该条"
          confirmAccountId = ""
        }
        Button("取消", role: .cancel) { confirmAccountId = "" }
      }
      .confirmationDialog("恢复此条将覆盖当前库同条备忘，确认？", isPresented: Binding(
        get: { !confirmMemoId.isEmpty }, set: { if !$0 { confirmMemoId = "" } }),
        titleVisibility: .visible) {
        Button("恢复此条") {
          msg = store.restoreRetainedMemo(id: confirmMemoId)
            ? "已恢复该备忘到当前库（快照仍保留）" : "恢复失败：快照里找不到该条"
          confirmMemoId = ""
        }
        Button("取消", role: .cancel) { confirmMemoId = "" }
      }
    }
  }
}

struct MXChangePwView: View {
  @ObservedObject var store: MXStore
  @Environment(\.dismiss) var dismiss
  @State private var cur = ""; @State private var new = ""; @State private var new2 = ""
  @State private var msg = ""
  var body: some View {
    NavigationView {
      Form {
        Section("改主密码（全库重加密）") {
          SecureField("当前主密码", text: $cur).foregroundColor(MXTheme.text)
          SecureField("新主密码（至少 8 位）", text: $new).foregroundColor(MXTheme.text)
          SecureField("再输一次新密码", text: $new2).foregroundColor(MXTheme.text)
          Text("改密后生物识别、去除密码会被清除，宽限期回到默认 30 分钟，需重新开启/调整。")
            .font(.caption).foregroundColor(MXTheme.muted)
          Button {
            Task {
              if new.count < 8 { msg = "新主密码至少 8 位"; return }
              if new != new2 { msg = "两次新密码不一致"; return }
              msg = await store.changePassword(current: cur, new: new) ?? "改密完成"
            }
          } label: {
            Text("确认改密").mxYellowLabel()
          }.buttonStyle(.plain)
        }.listRowBackground(MXTheme.panel)
        if !msg.isEmpty {
          Section { Text(msg).foregroundColor(.orange) }.listRowBackground(MXTheme.panel)
        }
      }
      .mxScreen().mxPrivacyCover(store)
      .navigationTitle("改主密码")
      .toolbarBackground(MXTheme.bg, for: .navigationBar)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .toolbar { ToolbarItem(placement: .navigationBarTrailing) {
        Button("关闭") { dismiss() }.foregroundColor(MXTheme.gold) } }
    }
  }
}

struct MXVaultIdView: View {
  @ObservedObject var store: MXStore
  @Environment(\.dismiss) var dismiss
  @State private var shown = ""
  @State private var msg = ""
  var body: some View {
    NavigationView {
      Form {
        Section("本机 vaultId") {
          Text("vaultId 是读库令牌：在另一台设备粘贴它即可配对同一份库。不要发给别人、不要截图外传。")
            .font(.caption).foregroundColor(.orange)
          if shown.isEmpty {
            Button("Face ID 后显示") {
              let ctx = LAContext(); var err: NSError?
              if ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) {
                ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "显示 vaultId") { ok, _ in
                  DispatchQueue.main.async {
                    if ok { shown = store.revealVaultId(); msg = "" }
                    else { msg = "验证未通过，vaultId 未显示。可重试。" }
                  }
                }
              } else {
                // 设备无法验证时不直接显示 vaultId（读库令牌），保持隐藏并说明原因
                msg = "这台设备现在无法用 Face ID / 设备密码验证（可能未设置或已被停用），vaultId 未显示。请先在系统设置里开启 Face ID 或设备密码，再回来查看。"
              }
            }.foregroundColor(MXTheme.gold)
            if !msg.isEmpty { Text(msg).font(.caption).foregroundColor(.orange) }
          } else {
            Text(shown).font(.system(.body, design: .monospaced))
              .foregroundColor(MXTheme.text).textSelection(.disabled)
            Button("复制（60秒自动清）") { MXStore.copyWithExpiry(shown) }
              .foregroundColor(MXTheme.gold)
          }
        }.listRowBackground(MXTheme.panel)
      }
      .mxScreen().mxPrivacyCover(store)
      .navigationTitle("vaultId 配对")
      .toolbarBackground(MXTheme.bg, for: .navigationBar)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .toolbar { ToolbarItem(placement: .navigationBarTrailing) {
        Button("关闭") { dismiss() }.foregroundColor(MXTheme.gold) } }
    }
  }
}

struct MXResetView: View {
  @ObservedObject var store: MXStore
  @Environment(\.dismiss) var dismiss
  @State private var confirm = ""; @State private var msg = ""
  var body: some View {
    NavigationView {
      Form {
        Section("清空密匣并重建") {
          Text("会删云端密文和本机缓存、vaultId、会话与解锁凭证，不可恢复。先导出加密备份再清空。")
            .font(.caption).foregroundColor(MXTheme.danger)
          TextField("输入「清空」确认", text: $confirm).foregroundColor(MXTheme.text)
          Button(role: .destructive) {
            Task {
              if confirm != "清空" { msg = "请输入「清空」确认"; return }
              msg = await store.resetVault() ?? "已清空，回到建匣/配对页"
              if msg.hasPrefix("已清空") { dismiss() }
            }
          } label: {
            Text("清空云端+本机").font(.system(size: 16, weight: .bold)).foregroundColor(.white)
              .frame(maxWidth: .infinity).padding(.vertical, 11)
              .background(MXTheme.danger).cornerRadius(10)
          }.buttonStyle(.plain)
        }.listRowBackground(MXTheme.panel)
        if !msg.isEmpty {
          Section { Text(msg).foregroundColor(.orange) }.listRowBackground(MXTheme.panel)
        }
      }
      .mxScreen().mxPrivacyCover(store)
      .navigationTitle("清空重建")
      .toolbarBackground(MXTheme.bg, for: .navigationBar)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .toolbar { ToolbarItem(placement: .navigationBarTrailing) {
        Button("关闭") { dismiss() }.foregroundColor(MXTheme.gold) } }
    }
  }
}
