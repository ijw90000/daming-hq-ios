import SwiftUI
import UIKit
import UniformTypeIdentifiers
import LocalAuthentication

// 大明密匣内嵌模块（对齐安卓 v2.0.15 口径/vc21）界面。
// 无网页版（app.mx.vi.gs 已下线）：不再放误导的「完整网页版」入口，页内如实说明。

// 密匣皮肤（对齐安卓：深蓝黑底、金字描边、黄色主按钮、红字危险操作）
enum MXTheme {
  static let bg = Color(red: 0.027, green: 0.043, blue: 0.075)        // 深蓝黑
  static let panel = Color(red: 0.063, green: 0.090, blue: 0.145)     // 卡片/行底
  static let panel2 = Color(red: 0.090, green: 0.125, blue: 0.196)
  static let gold = Color(red: 0.788, green: 0.635, blue: 0.153)      // #C9A227
  static let yellow = Color(red: 0.961, green: 0.773, blue: 0.094)    // 主按钮黄
  static let danger = Color(red: 0.937, green: 0.325, blue: 0.314)
  static let text = Color(red: 0.957, green: 0.937, blue: 0.878)
  static let muted = Color(red: 0.957, green: 0.937, blue: 0.878).opacity(0.62)
  static let line = Color(red: 0.788, green: 0.635, blue: 0.153).opacity(0.35)
}
extension View {
  /// 密匣整页底（Form/List/ScrollView 通用）
  func mxScreen() -> some View {
    self.scrollContentBackground(.hidden).background(MXTheme.bg)
      .environment(\.colorScheme, .dark)
  }
  func mxRow() -> some View { self.listRowBackground(MXTheme.panel) }
  /// inactive/后台遮罩：盖住明文防任务切换器快照闪现（根页与各 sheet 内都挂）
  func mxPrivacyCover(_ store: MXStore) -> some View {
    self.overlay {
      if store.privacyCover {
        ZStack { MXTheme.bg.ignoresSafeArea(); MXBadge() }
      }
    }
  }
  /// 黄色主按钮标签（新增/新建/保存/解锁/导出）
  func mxYellowLabel() -> some View {
    self.font(.system(size: 16, weight: .bold)).foregroundColor(.black)
      .frame(maxWidth: .infinity).padding(.vertical, 11)
      .background(MXTheme.yellow).cornerRadius(10)
  }
  /// 金描边次按钮标签
  func mxOutlineLabel() -> some View {
    self.font(.system(size: 15, weight: .semibold)).foregroundColor(MXTheme.gold)
      .frame(maxWidth: .infinity).padding(.vertical, 10)
      .overlay(RoundedRectangle(cornerRadius: 10).stroke(MXTheme.gold, lineWidth: 1))
  }
}
/// 锁屏密字圆标
struct MXBadge: View {
  var size: CGFloat = 92
  var body: some View {
    ZStack {
      Circle().fill(MXTheme.panel)
      Circle().stroke(MXTheme.gold, lineWidth: 2)
      Circle().stroke(MXTheme.line, lineWidth: 1).padding(6)
      Text("密").font(.system(size: size * 0.44, weight: .bold)).foregroundColor(MXTheme.gold)
    }.frame(width: size, height: size)
  }
}
/// 动态码倒计时环（剩余秒数居中，环随周期平滑收缩）
struct MXCountdownRing: View {
  let remaining: Int; let progress: Double; var size: CGFloat = 40
  var body: some View {
    ZStack {
      Circle().stroke(MXTheme.line, lineWidth: 3)
      Circle().trim(from: 0, to: max(0.02, min(1, progress)))
        .stroke(remaining <= 5 ? MXTheme.danger : MXTheme.gold,
                style: StrokeStyle(lineWidth: 3, lineCap: .round))
        .rotationEffect(.degrees(-90))
        .animation(.linear(duration: 1), value: progress)
      Text("\(remaining)").font(.system(size: size * 0.36, weight: .bold, design: .monospaced))
        .foregroundColor(remaining <= 5 ? MXTheme.danger : MXTheme.text)
    }.frame(width: size, height: size)
  }
}
/// 密码类输入框：默认掩码，眼睛切换显示（编辑页专用字段共用）
struct MXSecretField: View {
  let title: String
  @Binding var text: String
  var generate: (() -> Void)? = nil
  @State private var shown = false
  var body: some View {
    HStack(spacing: 8) {
      if shown {
        TextField(title, text: $text).autocapitalization(.none).autocorrectionDisabled()
      } else {
        SecureField(title, text: $text).autocapitalization(.none)
      }
      Button { shown.toggle() } label: {
        Image(systemName: shown ? "eye.slash" : "eye").foregroundColor(MXTheme.gold)
      }.buttonStyle(.plain)
      if let generate = generate {
        Button("生成") { generate(); shown = true }
          .font(.caption).foregroundColor(MXTheme.gold).buttonStyle(.plain)
      }
    }
  }
}

struct MXPage: View {
  @StateObject private var store = MXStore()
  @Environment(\.scenePhase) private var scenePhase
  var body: some View {
    Group {
      if store.phase == .boot {
        VStack(spacing: 12) {
          MXBadge(size: 72)
          ProgressView("密匣启动中…").tint(MXTheme.gold).foregroundColor(MXTheme.muted)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      else if store.phase == .needsSetup { MXSetupView(store: store) }
      else if store.phase == .locked { MXLockView(store: store) }
      else if store.phase == .twoFactor { MXTwoFactorView(store: store) }
      else {
        if store.softLocked {
          VStack(spacing: 16) {
            MXBadge()
            Text("密匣已上锁").font(.system(size: 22, weight: .bold)).foregroundColor(MXTheme.gold)
            Text("切后台自动上锁 · 宽限期内 Face ID / 指纹快速回到密匣")
              .font(.caption).foregroundColor(MXTheme.muted).multilineTextAlignment(.center)
            if !store.softLockNotice.isEmpty {
              Text(store.softLockNotice).font(.caption).foregroundColor(.orange)
                .multilineTextAlignment(.center).padding(.horizontal, 24)
            }
            Button { store.softUnlock() } label: { Text("Face ID / 指纹回到密匣").mxYellowLabel() }
              .buttonStyle(.plain).padding(.horizontal, 32)
            Button { store.lockNow() } label: { Text("立即全锁（改用主密码解锁）").mxOutlineLabel() }
              .buttonStyle(.plain).padding(.horizontal, 32)
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else { MXOpenView(store: store) }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(MXTheme.bg.ignoresSafeArea())
    .environment(\.colorScheme, .dark)
    .onAppear { if store.phase == .boot { store.boot() } }
    .mxPrivacyCover(store)
    .onChange(of: scenePhase) { p in
      if p == .inactive || p == .background { store.privacyCover = true }
      if p == .background { store.onBackground() }
      if p == .active { store.onForeground(); store.privacyCover = false }
    }
  }
}

struct MXHeader: View {
  let store: MXStore
  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text("大明密匣")
          .font(.system(size: 21, weight: .bold)).foregroundColor(MXTheme.gold)
        Text(store.syncStatus + (store.quarantined.isEmpty ? "" : " · 隔离行 \(store.quarantined.count)（原样保留不丢）"))
          .font(.caption).foregroundColor(MXTheme.muted)
        if !store.notice.isEmpty {
          Text(store.notice).font(.caption).foregroundColor(.orange)
        }
      }
      Spacer()
      Button { store.lockNow() } label: {
        HStack(spacing: 4) {
          Image(systemName: "lock.fill").font(.system(size: 13, weight: .bold))
          Text("锁定").font(.system(size: 14, weight: .bold))
        }
        .foregroundColor(MXTheme.gold)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(MXTheme.gold, lineWidth: 1))
      }.buttonStyle(.plain)
    }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 6)
  }
}

struct MXSetupView: View {
  @ObservedObject var store: MXStore
  @State private var mode = 0  // 0新建 1配对/从安卓搬家（双通道）
  @State private var pw = ""; @State private var pw2 = ""; @State private var ack = false
  @State private var pairText = ""; @State private var msg = ""
  @State private var backupPw = ""; @State private var showBackupPicker = false
  @State private var importing = false
  // 配对页皮肤对齐安卓密匣（colors.xml）：墨黑底 #07090C、金 #C9A227；只限本页配对态
  private let mxBg = MXTheme.bg
  private let mxGold = MXTheme.gold
  var body: some View {
    Form {
      Section {
        VStack(spacing: 8) {
          MXBadge(size: 72)
          Text("大明密匣").font(.system(size: 22, weight: .bold)).foregroundColor(MXTheme.gold)
        }.frame(maxWidth: .infinity)
        Text("内嵌密匣对齐安卓 v\(MXCrypto.moduleVersion)：主密码端到端加密，云端只存密文。没有网页版（已下线），完整功能就在本页。")
          .font(.caption).foregroundColor(MXTheme.muted)
        Picker("", selection: $mode) { Text("新建密匣").tag(0); Text("配对已有密匣").tag(1) }
          .pickerStyle(.segmented)
        if mode == 1 {
          Text("从安卓搬过来有两条通道：安卓密匣 v\(MXCrypto.moduleVersion) 已有查看 vaultId 入口（设置→工具→查看本机 vaultId），走通道一配对可两台自动同步；不方便配对时走通道二加密备份导入。")
            .font(.caption).foregroundColor(MXTheme.muted)
        }
      }
      if mode == 0 {
        Section("设置主密码（至少 8 位）") {
          SecureField("主密码", text: $pw)
          SecureField("再输一次", text: $pw2)
          Toggle("我知道：忘记主密码，数据无法找回（云端只有密文）", isOn: $ack)
          Button {
            Task {
              if pw.count < 8 { msg = "主密码至少 8 位"; return }
              if pw != pw2 { msg = "两次主密码不一致"; return }
              if !ack { msg = "请先勾选忘密警告"; return }
              msg = await store.createVault(password: pw) ?? ""
            }
          } label: {
            Text(store.busy ? "建匣中…" : "建匣").mxYellowLabel()
          }.buttonStyle(.plain).disabled(store.busy)
        }
      } else {
        Section {
          Text("安卓密匣 v\(MXCrypto.moduleVersion) 已有查看/复制 vaultId 入口（安卓「设置」→「工具」→「查看本机 vaultId」），iPhone/iPad 同样在开匣后「设置」→「工具」→「查看本机 vaultId」；把另一台的 vaultId 粘到这里配对，两台共用同一份云端库、自动同步。vaultId 是读库令牌，只存本机钥匙串，不要发给别人。")
            .font(.caption).foregroundColor(MXTheme.muted)
          TextField("vaultId（32 位十六进制）", text: $pairText).autocapitalization(.none)
          Button {
            if let s = UIPasteboard.general.string, pairText.isEmpty { pairText = s }
            Task { msg = await store.pairVaultId(pairText) ?? ""; pairText = "" }
          } label: {
            Text("粘贴并配对").font(.system(size: 16, weight: .bold))
              .frame(maxWidth: .infinity).padding(.vertical, 10)
              .background(mxGold).foregroundColor(.black).cornerRadius(10)
          }.buttonStyle(.plain).disabled(store.busy || importing)
        } header: {
          Text("通道一 · 粘贴 vaultId 配对同一份库").foregroundColor(mxGold)
        }
        Section {
          Text("1）安卓手机：打开密匣解锁 → 底部「设置」→ 下滑到「数据导入 / 导出」→ 点「导出加密备份」（首次可能让你授权导出文件夹，选好后继续；也可以点「直接导出」）。\n2）导出完成后在弹窗里点「分享」（若没有分享按钮，按弹窗显示的路径在文件管理里找到它），把「大明密匣备份-日期.json」传到这台 iPhone（存到「文件」App 或微信文件传输都可以）。\n3）回到本页填好下面三项，点黄按钮选刚传过来的备份文件——本机会先验备份密码，验对了才自动新建匣并导入，不用你先建匣再去「设置」里找导入。")
            .font(.caption).foregroundColor(MXTheme.muted)
          SecureField("新匣主密码（至少 8 位，建议与安卓相同）", text: $pw)
          SecureField("再输一次新匣主密码", text: $pw2)
          SecureField("备份的主密码（留空 = 与上面新匣主密码相同）", text: $backupPw)
          Toggle("我知道：忘记主密码，数据无法找回（云端只有密文）", isOn: $ack)
          Button {
            if pw.count < 8 { msg = "新匣主密码至少 8 位"; return }
            if pw != pw2 { msg = "两次新匣主密码不一致"; return }
            if !ack { msg = "请先勾选忘密警告"; return }
            msg = ""; showBackupPicker = true
          } label: {
            Text(importing ? "校验并导入中…" : "选择加密备份文件并导入")
              .font(.system(size: 16, weight: .bold))
              .frame(maxWidth: .infinity).padding(.vertical, 10)
              .background(mxGold).foregroundColor(.black).cornerRadius(10)
          }.buttonStyle(.plain).disabled(store.busy || importing)
          Text("注意：通道二是在 iPhone 新建一个独立匣导入副本，之后安卓和 iPhone 不会自动同步；以后以哪台为准就用哪台改，另一台要再导出备份导入合并（按更新时间合并）。备份不含设置，二次验证/生物解锁等要在 iPhone 重新开启。")
            .font(.caption).foregroundColor(MXTheme.muted)
        } header: {
          Text("通道二 · 加密备份导入（从安卓搬，推荐走这条）").foregroundColor(mxGold)
        }
      }
      if !msg.isEmpty { Section { Text(msg).foregroundColor(.orange) } }
    }
    .scrollContentBackground(.hidden)
    .background(mxBg)
    .fileImporter(isPresented: $showBackupPicker,
                  allowedContentTypes: [.json, .plainText, .data]) { result in
      switch result {
      case .failure(let e):
        let ns = e as NSError
        msg = (ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError)
          ? "已取消选择备份文件（还没建匣），需要时再点黄按钮。"
          : "选文件失败：\(e.localizedDescription)。若是权限问题，请把备份先存到「文件」App 再选。"
      case .success(let url):
        if MXModel.importFileTooLarge(url) {
          msg = "备份文件太大（超过 16MB），这不像大明密匣加密备份，已拒绝导入（还没建匣）。"
          return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        let text = try? String(contentsOf: url, encoding: .utf8)
        if scoped { url.stopAccessingSecurityScopedResource() }
        if text == nil || (text?.utf8.count ?? 0) > MXModel.maxImportBytes {
          msg = "读不到所选文件（可能没权限、文件已移走或超过 16MB），请把备份存到「文件」App 后重新选择。"
          return
        }
        guard let text, let backup = try? MXModel.parseBackup(text) else {
          msg = "备份文件不对（不是大明密匣加密备份），请确认选的是安卓导出的「大明密匣备份-日期.json」。"
          return
        }
        let newPw = pw
        let bpw = backupPw.isEmpty ? pw : backupPw
        importing = true; msg = "正在校验备份密码…"
        Task { @MainActor in
          // 先验备份密码（复用 importBackup 同一套派生/校验）再建匣：
          // 密码不对时不建空匣，人还留在本页改好密码重选文件即可。
          guard let backupKey = MXCrypto.deriveKey(password: bpw, saltB64: backup.salt,
                                                    iterations: Int(backup.iterations)),
                let verifier = backup.verifier,
                MXCrypto.keyIsCorrect(key: backupKey, verifierB64: verifier) else {
            importing = false
            msg = "备份密码不对（还没建匣）。请确认填的是安卓导出时用的主密码，改好后重新点黄按钮选文件导入。"
            return
          }
          if let err = await store.createVault(password: newPw) {
            importing = false; msg = err; return
          }
          // 建匣成功后页面已切到开匣界面，结果写 store.notice 在密匣页头显示
          let res = await store.importBackup(backup, password: bpw)
          store.notice = res ?? "加密备份导入完成。"
          importing = false
        }
      }
    }
  }
}

struct MXLockView: View {
  @ObservedObject var store: MXStore
  @State private var pw = ""; @State private var code = ""; @State private var msg = ""
  @State private var useCode = false
  var body: some View {
    ScrollView {
      VStack(spacing: 16) {
        MXBadge().padding(.top, 36)
        Text("密匣已上锁").font(.system(size: 24, weight: .bold)).foregroundColor(MXTheme.gold)
        Text("切后台自动上锁 · 宽限期内 Face ID / 指纹快速回，超时全锁清密钥\n云端只存密文，主密码不上传")
          .font(.caption).foregroundColor(MXTheme.muted).multilineTextAlignment(.center)
        if store.passwordlessLocal && useCode {
          Text("去除密码已开启：输入验证器 6 位动态码解锁")
            .font(.caption).foregroundColor(MXTheme.muted)
          TextField("6 位动态码", text: $code).keyboardType(.numberPad)
            .multilineTextAlignment(.center)
            .font(.system(size: 24, weight: .bold, design: .monospaced))
            .padding(.vertical, 12).background(MXTheme.panel).cornerRadius(10)
            .foregroundColor(MXTheme.text)
          Button { Task { msg = await store.unlockWithPasswordless(code: code) ?? "" } } label: {
            Text(store.busy ? "解锁中…" : "解锁").mxYellowLabel()
          }.buttonStyle(.plain).disabled(store.busy)
          if store.biometricEnabled {
            Button { Task { msg = await store.unlockWithBiometric() ?? "" } } label: {
              Text("Face ID / 指纹解锁").mxOutlineLabel()
            }.buttonStyle(.plain)
          }
          Button { useCode = false } label: { Text("改用主密码解锁").mxOutlineLabel() }
            .buttonStyle(.plain)
        } else {
          SecureField("主密码", text: $pw)
            .padding(.vertical, 12).padding(.horizontal, 14)
            .background(MXTheme.panel).cornerRadius(10).foregroundColor(MXTheme.text)
          Button {
            Task { msg = await store.unlockWithPassword(pw) ?? ""; if msg.isEmpty { pw = "" } }
          } label: {
            Text(store.busy ? "解锁中…" : "解锁").mxYellowLabel()
          }.buttonStyle(.plain).disabled(store.busy)
          if store.biometricEnabled {
            Button { Task { msg = await store.unlockWithBiometric() ?? "" } } label: {
              Text("Face ID / 指纹解锁").mxOutlineLabel()
            }.buttonStyle(.plain)
          }
          if store.passwordlessLocal {
            Button { useCode = true } label: { Text("改用验证码解锁（去除密码）").mxOutlineLabel() }
              .buttonStyle(.plain)
          }
        }
        if !msg.isEmpty { Text(msg).font(.caption).foregroundColor(.orange).multilineTextAlignment(.center) }
        Text("忘记主密码无法找回（云端只有密文）。有加密备份可在开匣后导入恢复。")
          .font(.caption).foregroundColor(MXTheme.muted).multilineTextAlignment(.center)
      }.padding(.horizontal, 28).padding(.bottom, 32)
    }.mxScreen().mxPrivacyCover(store)
    .onAppear { if store.passwordlessLocal { useCode = true } }
  }
}

struct MXTwoFactorView: View {
  @ObservedObject var store: MXStore
  @State private var code = ""; @State private var recovery = false; @State private var msg = ""
  var body: some View {
    ScrollView {
      VStack(spacing: 16) {
        MXBadge(size: 76).padding(.top, 36)
        Text("登录二次验证").font(.system(size: 22, weight: .bold)).foregroundColor(MXTheme.gold)
        Text(recovery ? "输入恢复码（剩余 \(store.recoveryLeft) 个，用掉一个少一个）" : "输入验证器 6 位动态码")
          .font(.caption).foregroundColor(MXTheme.muted)
        TextField(recovery ? "恢复码 XXXX-XXXX" : "6 位动态码", text: $code)
          .autocapitalization(.allCharacters).autocorrectionDisabled()
          .multilineTextAlignment(.center)
          .font(.system(size: 22, weight: .bold, design: .monospaced))
          .padding(.vertical, 12).background(MXTheme.panel).cornerRadius(10)
          .foregroundColor(MXTheme.text)
        Button { Task { msg = await store.passTwoFactor(code: code, recovery: recovery) ?? "" } } label: {
          Text("验证并开匣").mxYellowLabel()
        }.buttonStyle(.plain)
        Button { recovery.toggle(); code = "" } label: {
          Text(recovery ? "改用动态码" : "改用恢复码").mxOutlineLabel()
        }.buttonStyle(.plain)
        Button { store.cancelTwoFactor() } label: { Text("取消").mxOutlineLabel() }
          .buttonStyle(.plain)
        if !msg.isEmpty { Text(msg).font(.caption).foregroundColor(.orange) }
      }.padding(.horizontal, 28).padding(.bottom, 32)
    }.mxScreen().mxPrivacyCover(store)
  }
}

struct MXOpenView: View {
  @ObservedObject var store: MXStore
  @State private var tab = 0
  var body: some View {
    VStack(spacing: 0) {
      MXHeader(store: store)
      Group {
        switch tab {
        case 0: MXAccountsView(store: store)
        case 1: MXMemosView(store: store)
        default: MXMoreView(store: store)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
      Divider().background(MXTheme.line)
      HStack(spacing: 8) {
        tabButton(0, "账号", "key.fill")
        tabButton(1, "备忘录", "note.text")
        tabButton(2, "设置", "gearshape.fill")
      }
      .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)
      .background(MXTheme.panel)
    }.background(MXTheme.bg)
  }
  func tabButton(_ index: Int, _ title: String, _ icon: String) -> some View {
    Button { tab = index } label: {
      VStack(spacing: 3) {
        Image(systemName: icon).font(.system(size: 19, weight: .semibold))
        Text(title).font(.system(size: 12, weight: .bold))
      }
      .frame(maxWidth: .infinity).padding(.vertical, 7)
      .background(tab == index ? MXTheme.yellow : Color.clear).cornerRadius(12)
      .foregroundColor(tab == index ? .black : MXTheme.gold)
    }.buttonStyle(.plain)
  }
}


// ---------- 账号 ----------
struct MXAccountsView: View {
  @ObservedObject var store: MXStore
  @State private var search = ""; @State private var category = ""
  @State private var editing: MXPlainItem?; @State private var creating = false
  @State private var detail: MXPlainItem?
  @State private var selecting = false; @State private var selected: Set<String> = []
  @State private var showRecent = false; @State private var showCatMgr = false
  @State private var batchCategory = ""
  @State private var pendingBatchDelete = false
  @State private var pendingBatchCategory = false
  // 账号列表动态码默认隐藏，点眼睛才显（选择记住）
  @AppStorage("mx-list-totp-shown") private var showTotp = false

  var categories: [String] {
    var seen: [String] = []; var seenSet = Set<String>()
    for c in MXModel.categoryPresets + store.settings.extraCategories
        + store.liveItems.map({ $0.record.category })
        where !c.isEmpty && seenSet.insert(c).inserted { seen.append(c) }
    return seen
  }
  /// 分类计数一次遍历预计算（含父级路径），chip 不再逐个全表 filter
  var categoryCounts: [String: Int] {
    var counts: [String: Int] = [:]
    for it in store.liveItems {
      let parts = MXModel.splitPath(it.record.category)
      if let first = parts.first {
        counts[first, default: 0] += 1
        if parts.count >= 2 { counts[first + "/" + parts[1], default: 0] += 1 }
      }
    }
    return counts
  }
  var displayed: [MXPlainItem] {
    var v = store.liveItems.filter { MXModel.matchPath(value: $0.record.category, selected: category) }
    if !search.isEmpty {
      v = v.filter { [$0.record.platform, $0.record.username, $0.record.phone, $0.record.email, $0.record.notes]
        .contains { $0.localizedCaseInsensitiveContains(search) } }
    }
    let orderIndex = Dictionary(store.settings.accountOrder.enumerated().map { ($0.element, $0.offset) },
                                uniquingKeysWith: { first, _ in first })
    v.sort { a, b in
      if a.record.pinned != b.record.pinned { return a.record.pinned }
      let ia = orderIndex[a.id] ?? Int.max
      let ib = orderIndex[b.id] ?? Int.max
      if ia != ib { return ia < ib }
      return a.updatedAt > b.updatedAt
    }
    return v
  }
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        TextField("搜索平台、账号、手机、邮箱", text: $search)
          .padding(.horizontal, 12).padding(.vertical, 10)
          .background(MXTheme.panel).cornerRadius(10).foregroundColor(MXTheme.text)
        Button { creating = true } label: {
          Text("＋ 新增").font(.system(size: 15, weight: .bold)).foregroundColor(.black)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(MXTheme.yellow).cornerRadius(10)
        }.buttonStyle(.plain)
        Menu {
          Button(selecting ? "完成多选" : "多选") { selecting.toggle(); selected = [] }
          Button("最近打开") { showRecent = true }
          Button("管理分类") { showCatMgr = true }
          Button(showTotp ? "隐藏列表动态码" : "显示列表动态码") { showTotp.toggle() }
        } label: {
          Text("更多").font(.system(size: 14, weight: .semibold)).foregroundColor(MXTheme.gold)
            .padding(.horizontal, 10).padding(.vertical, 10)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(MXTheme.gold, lineWidth: 1))
        }
      }.padding(.horizontal, 16).padding(.bottom, 8)
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          catChip("全部(\(store.liveItems.count))", "")
          let counts = categoryCounts
          ForEach(categories, id: \.self) { c in catChip("\(c)(\(counts[c] ?? 0))", c) }
          Button("管理分类") { showCatMgr = true }
            .font(.caption).foregroundColor(MXTheme.gold)
        }.padding(.horizontal, 16)
      }.padding(.bottom, 6)
      HStack {
        Text("共 \(displayed.count) 条").font(.caption).foregroundColor(MXTheme.muted)
        Spacer()
        Button { showTotp.toggle() } label: {
          HStack(spacing: 3) {
            Image(systemName: showTotp ? "eye" : "eye.slash")
            Text(showTotp ? "动态码显示中" : "动态码已隐藏")
          }.font(.caption).foregroundColor(MXTheme.gold)
        }.buttonStyle(.plain)
      }.padding(.horizontal, 16).padding(.bottom, 6)
      if selecting {
        HStack(spacing: 8) {
          TextField("批量改分类（可二级：工作/邮箱）", text: $batchCategory)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(MXTheme.panel).cornerRadius(8).foregroundColor(MXTheme.text)
          Button("改分类") { pendingBatchCategory = true }
            .foregroundColor(MXTheme.gold).disabled(selected.isEmpty)
          Button("批量删除", role: .destructive) { pendingBatchDelete = true }
            .foregroundColor(MXTheme.danger).disabled(selected.isEmpty)
        }.padding(.horizontal, 16).padding(.bottom, 6)
      }
      List {
        ForEach(displayed) { item in
          HStack(spacing: 10) {
            if selecting {
              Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                .foregroundColor(MXTheme.gold)
            }
            VStack(alignment: .leading, spacing: 3) {
              HStack(spacing: 5) {
                if item.record.pinned {
                  Image(systemName: "pin.fill").font(.caption2).foregroundColor(MXTheme.gold)
                }
                if item.record.favorite {
                  Image(systemName: "star.fill").font(.caption2).foregroundColor(MXTheme.yellow)
                }
                Text(item.record.platform.isEmpty ? "（未命名）" : item.record.platform)
                  .font(.system(size: 16, weight: .semibold)).foregroundColor(MXTheme.text)
              }
              if !item.record.username.isEmpty {
                Text(item.record.username).font(.caption).foregroundColor(MXTheme.muted)
              }
              if !item.record.category.isEmpty {
                Text(item.record.category).font(.caption2).foregroundColor(MXTheme.gold)
                  .padding(.horizontal, 7).padding(.vertical, 2)
                  .overlay(RoundedRectangle(cornerRadius: 7).stroke(MXTheme.line, lineWidth: 1))
              }
            }
            Spacer()
            if !item.record.totpSecret.isEmpty {
              if showTotp {
                // 仅本行秒级刷新（TimelineView 随行可见而启停）：
                // 当前码 + 下一组 + 倒计时环，跨周期重算，不显过期码
                TimelineView(.periodic(from: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)), by: 1)) { context in
                  let ms = Int64(context.date.timeIntervalSince1970 * 1000)
                  let digits = Int(item.record.totpDigits ?? 6)
                  let period = Int(item.record.totpPeriod ?? 30)
                  HStack(spacing: 8) {
                    VStack(alignment: .trailing, spacing: 2) {
                      Text(MXCrypto.totpCode(secret: item.record.totpSecret, atMs: ms,
                           digitsIn: digits, periodIn: period,
                           algorithm: item.record.totpAlgorithm) ?? "------")
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .foregroundColor(MXTheme.text)
                      Text("下一组 " + (MXCrypto.totpCode(secret: item.record.totpSecret,
                           atMs: ms + Int64(period) * 1000, digitsIn: digits, periodIn: period,
                           algorithm: item.record.totpAlgorithm) ?? "------"))
                        .font(.caption2).foregroundColor(MXTheme.muted)
                    }
                    MXCountdownRing(remaining: MXCrypto.totpRemaining(period: period, atMs: ms),
                                    progress: MXCrypto.totpProgress(period: period, atMs: ms),
                                    size: 34)
                  }
                }
              } else {
                Button { showTotp = true } label: {
                  HStack(spacing: 4) {
                    Text("••••••").font(.system(size: 15, weight: .bold, design: .monospaced))
                    Image(systemName: "eye.slash")
                  }.foregroundColor(MXTheme.muted)
                }.buttonStyle(.plain)
              }
            }
          }
          .padding(.vertical, 3)
          .contentShape(Rectangle())
          .onTapGesture {
            if selecting {
              if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
            } else { store.touchOpened(id: item.id); detail = item }
          }
          .contextMenu {
            Button(item.record.pinned ? "取消置顶" : "置顶") { store.setFlags(id: item.id, pinned: !item.record.pinned) }
            Button(item.record.favorite ? "取消收藏" : "收藏") { store.setFlags(id: item.id, favorite: !item.record.favorite) }
            Button("编辑") { editing = item }
            Button("移到回收站", role: .destructive) { store.trashAccounts(ids: [item.id]) }
          }
          .listRowBackground(MXTheme.panel)
          .listRowSeparatorTint(MXTheme.line)
        }
        .onMove { from, to in
          var ids = displayed.map { $0.id }
          ids.move(fromOffsets: from, toOffset: to)
          store.reorderAccounts(idsInOrder: ids)
        }
        if displayed.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            if store.liveItems.isEmpty {
              Text("还没有账号").foregroundColor(MXTheme.text)
              Text("点上方黄色「＋ 新增」添加第一条。").font(.caption).foregroundColor(MXTheme.muted)
            } else {
              Text("没有找到符合条件的账号").foregroundColor(MXTheme.text)
              Text("库里共 \(store.liveItems.count) 条，是搜索或分类筛选挡住了。")
                .font(.caption).foregroundColor(MXTheme.muted)
              Button("清除搜索与筛选") { search = ""; category = "" }
                .foregroundColor(MXTheme.gold)
            }
          }.listRowBackground(MXTheme.panel)
        }
      }
      .listStyle(.plain).mxScreen().mxPrivacyCover(store)
      .refreshable { await store.refresh() }
      Text("长按拖动排序（顺序随库同步）· 下拉刷新同步")
        .font(.caption2).foregroundColor(MXTheme.muted).padding(.vertical, 4)
    }
    .background(MXTheme.bg)
    // 多呈现锚点：每 sheet/dialog 挂独立 0 尺寸锚点，防同视图多呈现哑火
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
          .sheet(item: $detail) { item in MXAccountDetailView(store: store, itemId: item.id) }
        Color.clear.frame(width: 0, height: 0)
          .sheet(item: $editing) { item in MXAccountEditView(store: store, existing: item) }
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $creating) { MXAccountEditView(store: store, existing: nil) }
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $showCatMgr) { MXCategoryManagerView(store: store, memoMode: false) }
        Color.clear.frame(width: 0, height: 0)
          .confirmationDialog("批量删除 \(selected.count) 条账号？", isPresented: $pendingBatchDelete,
                              titleVisibility: .visible) {
            Button("移到回收站", role: .destructive) {
              store.trashAccounts(ids: Array(selected)); selected = []; selecting = false
            }
            Button("取消", role: .cancel) {}
          } message: { Text("删后进回收站，可在设置里恢复。") }
        Color.clear.frame(width: 0, height: 0)
          .confirmationDialog("把选中的 \(selected.count) 条改到分类「\(batchCategory.isEmpty ? "未分类" : batchCategory)」？",
                              isPresented: $pendingBatchCategory, titleVisibility: .visible) {
            Button("确认改分类") {
              store.batchSetCategory(ids: Array(selected), category: batchCategory)
              selected = []; selecting = false
            }
            Button("取消", role: .cancel) {}
          } message: { Text("分类最多二级（父/子），填错会在页头提示且不执行。") }
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $showRecent) {
      NavigationView {
        List(MXModel.recentItems(items: store.items)) { item in
          Button(item.record.platform + " · " + item.record.username) { showRecent = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { detail = item } } // sheet 换 sheet 串行，防同 tick 丢呈现
            .foregroundColor(MXTheme.text).listRowBackground(MXTheme.panel)
        }.listStyle(.plain).mxScreen().mxPrivacyCover(store).navigationTitle("最近打开（10条）")
          .toolbarBackground(MXTheme.bg, for: .navigationBar)
          .toolbarColorScheme(.dark, for: .navigationBar)
      }
          }
      }
    }
  }
  func catChip(_ label: String, _ value: String) -> some View {
    Button(label) { category = value }
      .font(.caption).padding(.horizontal, 10).padding(.vertical, 5)
      .background(category == value ? MXTheme.yellow : MXTheme.panel).cornerRadius(12)
      .foregroundColor(category == value ? .black : MXTheme.gold)
      .overlay(RoundedRectangle(cornerRadius: 12).stroke(MXTheme.line, lineWidth: 1))
  }
}


struct MXAccountDetailView: View {
  @ObservedObject var store: MXStore
  let itemId: String
  @Environment(\.dismiss) var dismiss
  @State private var revealed: Set<String> = []
  @State private var editing = false
  var item: MXPlainItem? { store.items.first { $0.id == itemId } }
  var body: some View {
    NavigationView {
      Form {
        if let item = item {
          let r = item.record
          Section {
            Text("密码类、备注与自定义项默认打码，点眼睛才显示；点复制图标复制（剪贴板 60 秒自动清除）")
              .font(.caption).foregroundColor(MXTheme.muted)
          }.listRowBackground(MXTheme.panel)
          // 字段顺序与新增/编辑表单一致（对齐安卓长表单）
          Section(r.platform.isEmpty ? "账号详情" : r.platform) {
            field("用户名", r.username, secret: false, key: "username")
            field("密码", r.password, secret: true, key: "password")
            field("二级密码", r.password2, secret: true, key: "password2")
            field("三级密码", r.password3, secret: true, key: "password3")
            field("支付密码", r.payPassword, secret: true, key: "payPassword")
            field("实名姓名", r.realName, secret: false, key: "realName")
            field("身份证号码", r.idNumber, secret: true, key: "idNumber")
            field("绑定手机号", r.phone, secret: false, key: "phone")
            field("绑定邮箱", r.email, secret: false, key: "email")
            field("备用邮箱", r.recoveryEmail, secret: false, key: "recoveryEmail")
            field("网址", r.url, secret: false, key: "url")
            field("密保问题1", r.secQ1, secret: false, key: "secQ1")
            field("密保答案1", r.secA1, secret: true, key: "secA1")
            field("密保问题2", r.secQ2, secret: false, key: "secQ2")
            field("密保答案2", r.secA2, secret: true, key: "secA2")
            field("密保问题3", r.secQ3, secret: false, key: "secQ3")
            field("密保答案3", r.secA3, secret: true, key: "secA3")
            field("银行卡号", r.bankCard, secret: true, key: "bankCard")
            field("助记词", r.mnemonic, secret: true, key: "mnemonic")
            field("私钥", r.privateKey, secret: true, key: "privateKey")
            field("API密钥", r.apiKey, secret: true, key: "apiKey")
            field("分类", r.category, secret: false, key: "category")
          }.listRowBackground(MXTheme.panel)
          if !r.totpSecret.isEmpty {
            Section("动态码") {
              TimelineView(.periodic(from: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)), by: 1)) { context in
                let ms = Int64(context.date.timeIntervalSince1970 * 1000)
                let digits = Int(r.totpDigits ?? 6); let period = Int(r.totpPeriod ?? 30)
                HStack(spacing: 12) {
                  VStack(alignment: .leading, spacing: 2) {
                    Text(MXCrypto.totpCode(secret: r.totpSecret, atMs: ms, digitsIn: digits,
                         periodIn: period, algorithm: r.totpAlgorithm) ?? "密钥不对")
                      .font(.system(size: 30, weight: .bold, design: .monospaced))
                      .foregroundColor(MXTheme.text)
                    Text("下一组 " + (MXCrypto.totpCode(secret: r.totpSecret,
                         atMs: ms + Int64(period) * 1000, digitsIn: digits, periodIn: period,
                         algorithm: r.totpAlgorithm) ?? "------"))
                      .font(.caption).foregroundColor(MXTheme.muted)
                  }
                  Spacer()
                  MXCountdownRing(remaining: MXCrypto.totpRemaining(period: period, atMs: ms),
                                  progress: MXCrypto.totpProgress(period: period, atMs: ms))
                  Button {
                    if let c = MXCrypto.totpCode(secret: r.totpSecret, atMs: ms, digitsIn: digits,
                                                 periodIn: period, algorithm: r.totpAlgorithm) {
                      MXStore.copyWithExpiry(c)
                    }
                  } label: {
                    Image(systemName: "doc.on.doc").foregroundColor(MXTheme.gold)
                  }.buttonStyle(.plain)
                }
              }
            }.listRowBackground(MXTheme.panel)
          }
          if !r.notes.isEmpty {
            Section("备注") {
              field("备注", r.notes, secret: true, key: "notes")  // 备注可能写密码，默认打码点眼睛显示
            }.listRowBackground(MXTheme.panel)
          }
          if !r.custom.isEmpty {
            Section("自定义项（默认打码，点眼睛显示）") {
              ForEach(Array(r.custom.enumerated()), id: \.offset) { idx, f in
                field(f.label.isEmpty ? "自定义项" : f.label, f.value, secret: true,
                      key: "custom-\(idx)")
              }
            }.listRowBackground(MXTheme.panel)
          }
          let related = MXModel.related(items: store.items, to: item)
          if !related.isEmpty {
            Section("关联账号") {
              ForEach(Array(related.enumerated()), id: \.offset) { _, pair in
                Text("\(pair.item.record.platform) · \(pair.item.record.username)（\(pair.reason)）")
                  .foregroundColor(MXTheme.text)
              }
            }.listRowBackground(MXTheme.panel)
          }
          Section {
            Button(r.pinned ? "取消置顶" : "置顶") { store.setFlags(id: item.id, pinned: !r.pinned) }
              .foregroundColor(MXTheme.gold)
            Button(r.favorite ? "取消收藏" : "收藏") { store.setFlags(id: item.id, favorite: !r.favorite) }
              .foregroundColor(MXTheme.gold)
            Button("编辑") { editing = true }.foregroundColor(MXTheme.gold)
            Button("移到回收站", role: .destructive) { store.trashAccounts(ids: [item.id]); dismiss() }
              .foregroundColor(MXTheme.danger)
          }.listRowBackground(MXTheme.panel)
        } else {
          Text("账号不存在（可能已删除）").foregroundColor(MXTheme.muted)
            .listRowBackground(MXTheme.panel)
        }
      }
      .mxScreen().mxPrivacyCover(store)
      .navigationTitle("账号详情")
      .toolbarBackground(MXTheme.bg, for: .navigationBar)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .toolbar { ToolbarItem(placement: .navigationBarTrailing) {
        Button("关闭") { dismiss() }.foregroundColor(MXTheme.gold) } }
      .sheet(isPresented: $editing) {
        if let item = item { MXAccountEditView(store: store, existing: item) }
      }
    }
  }
  @ViewBuilder func field(_ name: String, _ value: String, secret: Bool, key: String) -> some View {
    if !value.isEmpty {
      HStack(spacing: 10) {
        Text(name).foregroundColor(MXTheme.muted)
        Spacer()
        Text(secret && !revealed.contains(key) ? "••••••••" : value)
          .foregroundColor(MXTheme.text).multilineTextAlignment(.trailing)
          // 字段禁长按复制（复制只走 60 秒过期+本机剪贴板按钮）
          .textSelection(.disabled)
        if secret {
          Button {
            if revealed.contains(key) { revealed.remove(key) } else { revealed.insert(key) }
          } label: {
            Image(systemName: revealed.contains(key) ? "eye.slash" : "eye")
              .foregroundColor(MXTheme.gold)
          }.buttonStyle(.plain)
        }
        Button { MXStore.copyWithExpiry(value) } label: {
          Image(systemName: "doc.on.doc").foregroundColor(MXTheme.gold)
        }.buttonStyle(.plain)
      }
    }
  }
}


struct MXAccountEditView: View {
  @ObservedObject var store: MXStore
  let existing: MXPlainItem?
  @Environment(\.dismiss) var dismiss
  @State private var r = MXRecord()
  @State private var otpText = ""; @State private var msg = ""
  @State private var loaded = false
  @State private var catPrimary = ""; @State private var catSecondary = ""
  @State private var newPrimary = ""; @State private var newSecondary = ""
  @State private var pendingDeleteCustom: Int? = nil  // 自定义项删除先确认，防误删

  var categoryPaths: [String] {
    var seen: [String] = []
    for c in MXModel.categoryPresets + store.settings.extraCategories
        + store.liveItems.map({ $0.record.category }) + [r.category]
        where !c.isEmpty && !seen.contains(c) { seen.append(c) }
    return seen
  }
  var primaryOptions: [String] { MXModel.primaryCategories(paths: categoryPaths) }
  var secondaryOptions: [String] {
    MXModel.secondaryCategories(paths: categoryPaths, primary: catPrimary)
  }
  func save() {
    let platform = r.platform.trimmingCharacters(in: .whitespacesAndNewlines)
    if platform.isEmpty { msg = "平台/网站名必填，请先填好再保存。"; return }
    r.platform = platform
    let primary = newPrimary.trimmingCharacters(in: .whitespaces)
    let secondary = newSecondary.trimmingCharacters(in: .whitespaces)
    let p = primary.isEmpty ? catPrimary : primary
    let sec = secondary.isEmpty ? catSecondary : secondary
    if (!p.isEmpty && !MXModel.validLevelName(p)) || (!sec.isEmpty && !MXModel.validLevelName(sec)) {
      msg = "分类名称不对（单级不能带 /）。"; return
    }
    if p.isEmpty && !sec.isEmpty { msg = "先选或新建一级分类，再选二级。"; return }
    r.category = sec.isEmpty ? p : p + "/" + sec
    r.totpSecret = MXCrypto.normalizeTotpSecret(r.totpSecret)
    r.custom = r.custom.filter { !$0.label.isEmpty || !$0.value.isEmpty }
    store.upsertAccount(r, id: existing?.id)
    if !r.category.isEmpty && !MXModel.categoryPresets.contains(r.category)
        && !store.settings.extraCategories.contains(r.category) {
      var s = store.settings; s.extraCategories.append(r.category); store.updateSettings(s)
    }
    dismiss()
  }
  var body: some View {
    NavigationView {
      Form {
        // 字段顺序对齐安卓长表单：平台→用户名→密码→二级/三级/支付→实名/身份证→
        // 手机→邮箱→备用邮箱→网址→密保1-3→银行卡/助记词/私钥/API→分类→TOTP→备注→自定义
        Section {
          TextField("平台/网站名（必填）", text: $r.platform)
          TextField("用户名", text: $r.username).autocapitalization(.none).autocorrectionDisabled()
          MXSecretField(title: "密码", text: $r.password) {
            r.password = MXCrypto.generatePassword(length: 16)
          }
          MXSecretField(title: "二级密码", text: $r.password2)
          MXSecretField(title: "三级密码", text: $r.password3)
          MXSecretField(title: "支付密码", text: $r.payPassword)
          TextField("实名姓名", text: $r.realName)
          MXSecretField(title: "身份证号码", text: $r.idNumber)
          TextField("绑定手机号", text: $r.phone).keyboardType(.phonePad)
          TextField("绑定邮箱", text: $r.email).autocapitalization(.none).autocorrectionDisabled()
          TextField("备用邮箱", text: $r.recoveryEmail).autocapitalization(.none).autocorrectionDisabled()
          TextField("网址", text: $r.url).autocapitalization(.none).autocorrectionDisabled()
          TextField("密保问题1", text: $r.secQ1)
          MXSecretField(title: "密保答案1", text: $r.secA1)
          TextField("密保问题2", text: $r.secQ2)
          MXSecretField(title: "密保答案2", text: $r.secA2)
          TextField("密保问题3", text: $r.secQ3)
          MXSecretField(title: "密保答案3", text: $r.secA3)
          MXSecretField(title: "银行卡号", text: $r.bankCard)
          MXSecretField(title: "助记词", text: $r.mnemonic)
          MXSecretField(title: "私钥", text: $r.privateKey)
          MXSecretField(title: "API密钥", text: $r.apiKey)
        } header: {
          Text("账号").foregroundColor(MXTheme.gold)
        }.listRowBackground(MXTheme.panel)
        Section {
          Picker("一级分类", selection: $catPrimary) {
            Text("未分类").tag("")
            ForEach(primaryOptions, id: \.self) { Text($0).tag($0) }
          }.onChange(of: catPrimary) { _ in
            if !secondaryOptions.contains(catSecondary) { catSecondary = "" }
          }
          Picker("二级分类", selection: $catSecondary) {
            Text("无二级").tag("")
            ForEach(secondaryOptions, id: \.self) { Text($0).tag($0) }
          }.disabled(catPrimary.isEmpty && newPrimary.isEmpty)
          TextField("新建一级分类（可选，填了优先）", text: $newPrimary)
          TextField("新建二级分类（可选，填了优先）", text: $newSecondary)
        } header: {
          Text("分类（一级 / 二级）").foregroundColor(MXTheme.gold)
        }.listRowBackground(MXTheme.panel)
        Section {
          TextField("粘贴 otpauth:// 链接自动解析", text: $otpText)
            .autocapitalization(.none).autocorrectionDisabled()
          Button("解析 otpauth") {
            if let o = MXCrypto.parseOtpAuth(otpText) {
              r.totpSecret = o.secret
              r.totpDigits = o.digits.map { Int64($0) }; r.totpPeriod = o.period.map { Int64($0) }
              r.totpAlgorithm = o.algorithm
              if r.platform.isEmpty { r.platform = o.issuer }
              if r.username.isEmpty { r.username = o.account }
              msg = "已解析：\(o.issuer) / \(o.account)"
            } else { msg = "otpauth 链接不对" }
          }.foregroundColor(MXTheme.gold)
          MXSecretField(title: "二次验证密钥 TOTP（Base32）", text: $r.totpSecret)
          Picker("位数", selection: Binding(get: { Int(r.totpDigits ?? 6) },
                                           set: { r.totpDigits = Int64($0) })) {
            Text("6").tag(6); Text("7").tag(7); Text("8").tag(8)
          }
          Picker("周期（秒）", selection: Binding(get: { Int(r.totpPeriod ?? 30) },
                                                 set: { r.totpPeriod = Int64($0) })) {
            Text("30").tag(30); Text("60").tag(60)
          }
          Picker("算法", selection: Binding(get: { r.totpAlgorithm ?? "SHA-1" },
                                            set: { r.totpAlgorithm = $0 })) {
            Text("SHA-1").tag("SHA-1"); Text("SHA-256").tag("SHA-256"); Text("SHA-512").tag("SHA-512")
          }
        } header: {
          Text("二次验证 TOTP").foregroundColor(MXTheme.gold)
        }.listRowBackground(MXTheme.panel)
        Section {
          TextField("备注", text: $r.notes)
        } header: {
          Text("备注").foregroundColor(MXTheme.gold)
        }.listRowBackground(MXTheme.panel)
        Section {
          ForEach(Array(r.custom.enumerated()), id: \.offset) { idx, _ in
            HStack(spacing: 8) {
              TextField("名称", text: $r.custom[idx].label)
              MXSecretField(title: "内容", text: $r.custom[idx].value)
              Button("删", role: .destructive) { pendingDeleteCustom = idx }
                .foregroundColor(MXTheme.danger)
            }
          }
          Button("＋ 添加自定义项") { r.custom.append(MXCustomField(label: "", value: "")) }
            .foregroundColor(MXTheme.gold)
        } header: {
          Text("自定义项（不限量）").foregroundColor(MXTheme.gold)
        }.listRowBackground(MXTheme.panel)
        if !msg.isEmpty {
          Section { Text(msg).foregroundColor(.orange) }.listRowBackground(MXTheme.panel)
        }
        Section {
          Button { save() } label: { Text("保存").mxYellowLabel() }.buttonStyle(.plain)
          Button { dismiss() } label: { Text("取消返回").mxOutlineLabel() }.buttonStyle(.plain)
        }.listRowBackground(MXTheme.bg)
      }
      .mxScreen().mxPrivacyCover(store)
      .foregroundColor(MXTheme.text)
      .navigationTitle(existing == nil ? "新增账号" : "编辑账号")
      .toolbarBackground(MXTheme.bg, for: .navigationBar)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .toolbar {
        ToolbarItem(placement: .navigationBarLeading) {
          Button("取消") { dismiss() }.foregroundColor(MXTheme.gold) }
        ToolbarItem(placement: .navigationBarTrailing) {
          Button("保存") { save() }.foregroundColor(MXTheme.gold) }
      }
      .confirmationDialog("删除这个自定义项？", isPresented: Binding(
          get: { pendingDeleteCustom != nil },
          set: { if !$0 { pendingDeleteCustom = nil } }), titleVisibility: .visible) {
        Button("删除", role: .destructive) {
          if let i = pendingDeleteCustom, r.custom.indices.contains(i) { r.custom.remove(at: i) }
          pendingDeleteCustom = nil
        }
        Button("取消", role: .cancel) { pendingDeleteCustom = nil }
      } message: {
        Text("删掉后保存即生效，内容无法恢复。")
      }
      .onAppear {
        if !loaded {
          loaded = true
          if let e = existing { r = e.record }
          let parts = MXModel.splitPath(r.category)
          catPrimary = parts.first ?? ""
          catSecondary = parts.count >= 2 ? parts[1] : ""
        }
      }
    }
  }
}


struct MXCategoryManagerView: View {
  @ObservedObject var store: MXStore
  let memoMode: Bool
  @Environment(\.dismiss) var dismiss
  @State private var newName = ""; @State private var msg = ""
  @State private var pendingRename: String? = nil
  @State private var pendingDeletePath: String? = nil
  var paths: [String] {
    var seen: [String] = []
    let base = memoMode ? store.settings.extraMemoFolders
      : MXModel.categoryPresets + store.settings.extraCategories
    let used = memoMode ? store.memos.map { $0.folder } : store.liveItems.map { $0.record.category }
    for c in base + used where !c.isEmpty && !seen.contains(c) { seen.append(c) }
    return seen
  }
  func countOf(_ p: String) -> Int {
    memoMode ? store.liveMemos.filter { MXModel.matchPath(value: $0.folder, selected: p) }.count
             : store.liveItems.filter { MXModel.matchPath(value: $0.record.category, selected: p) }.count
  }
  var body: some View {
    NavigationView {
      Form {
        Section(memoMode ? "备忘文件夹（支持二级：生活/证件）" : "账号分类（支持二级：工作/邮箱）") {
          ForEach(paths, id: \.self) { p in
            HStack {
              Text(p); Spacer(); Text("\(countOf(p))").foregroundColor(MXTheme.muted)
              Button("改名") {
                let parts = MXModel.splitPath(newName)
                if parts.isEmpty || parts.count > 2 || !parts.allSatisfy({ MXModel.validLevelName($0) }) {
                  msg = "先在下方输入新名称（最多二级，单级不能带 /），再点「改名」"
                } else if parts.joined(separator: "/") == p {
                  msg = "新名称和原来一样，没改"
                } else { pendingRename = p }
              }.font(.caption)
              Button("删除", role: .destructive) { pendingDeletePath = p }.font(.caption)
            }
          }
        }
        Section("新建") {
          TextField(memoMode ? "文件夹名或 父/子" : "分类名或 父/子", text: $newName)
          Button("添加") {
            let parts = MXModel.splitPath(newName)
            guard !parts.isEmpty, parts.count <= 2, parts.allSatisfy({ MXModel.validLevelName($0) }) else {
              msg = "名称不对（最多二级，单级不能带 /）"; return
            }
            var s = store.settings
            let path = parts.joined(separator: "/")
            if memoMode { if !s.extraMemoFolders.contains(path) { s.extraMemoFolders.append(path) } }
            else if !s.extraCategories.contains(path) { s.extraCategories.append(path) }
            store.updateSettings(s); newName = ""; msg = ""
          }
        }
        if !msg.isEmpty { Section { Text(msg).foregroundColor(.orange) } }
        Section { Text("改名/删除会同步改掉已归入的条目（删除后条目变未分类，不删数据）。")
          .font(.caption).foregroundColor(MXTheme.muted) }
      }
      .mxScreen().mxPrivacyCover(store)
      .foregroundColor(MXTheme.text)
      .navigationTitle(memoMode ? "文件夹管理" : "分类管理")
      .toolbarBackground(MXTheme.bg, for: .navigationBar)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("关闭") { dismiss() } } }
      .background {
        ZStack {
          Color.clear.frame(width: 0, height: 0)
            .confirmationDialog("把「\(pendingRename ?? "")」改名为「\(MXModel.splitPath(newName).joined(separator: "/"))」？",
                                isPresented: Binding(get: { pendingRename != nil },
                                                     set: { if !$0 { pendingRename = nil } }),
                                titleVisibility: .visible) {
              Button("确认改名") {
                if let old = pendingRename { rename(old) }
                pendingRename = nil
              }
              Button("取消", role: .cancel) { pendingRename = nil }
            } message: {
              Text(paths.contains(MXModel.splitPath(newName).joined(separator: "/"))
                   ? "新名称已存在，两个分类会合并，已归入条目一并改过去。"
                   : "已归入的条目会一并改到新名称。")
            }
          Color.clear.frame(width: 0, height: 0)
            .confirmationDialog("删除「\(pendingDeletePath ?? "")」？",
                                isPresented: Binding(get: { pendingDeletePath != nil },
                                                     set: { if !$0 { pendingDeletePath = nil } }),
                                titleVisibility: .visible) {
              Button("删除分类", role: .destructive) {
                if let old = pendingDeletePath { deletePath(old) }
                pendingDeletePath = nil
              }
              Button("取消", role: .cancel) { pendingDeletePath = nil }
            } message: { Text("已归入条目变未分类，不删数据。") }
        }
      }
    }
  }
  func rename(_ old: String) {
    let parts = MXModel.splitPath(newName)
    guard !parts.isEmpty, parts.count <= 2,
          parts.allSatisfy({ MXModel.validLevelName($0) }) else {
      msg = "先在下方输入新名称（最多二级，单级不能带 /），再点「改名」"; return
    }
    store.renameCategoryPath(old: old, new: parts.joined(separator: "/"), memoMode: memoMode)
    newName = ""; msg = "已改名"
  }
  func deletePath(_ old: String) {
    store.renameCategoryPath(old: old, new: "", memoMode: memoMode)
    msg = "已删除分类，条目变未分类"
  }
}

// ---------- 备忘 ----------
struct MXMemosView: View {
  @ObservedObject var store: MXStore
  @State private var search = ""; @State private var folder = ""
  @State private var editing: MXMemo?; @State private var creating = false
  @State private var showFolderMgr = false; @State private var showTrash = false
  var folders: [String] {
    var seen: [String] = []
    for c in store.settings.extraMemoFolders + store.liveMemos.map({ $0.folder })
        where !c.isEmpty && !seen.contains(c) { seen.append(c) }
    return seen
  }
  var displayed: [MXMemo] {
    var v = store.liveMemos.filter { MXModel.matchPath(value: $0.folder, selected: folder) }
    if !search.isEmpty {
      v = v.filter { $0.title.localizedCaseInsensitiveContains(search)
        || $0.content.localizedCaseInsensitiveContains(search)
        || $0.folder.localizedCaseInsensitiveContains(search)
        || $0.tags.contains { $0.localizedCaseInsensitiveContains(search) } }
    }
    let orderIndex = Dictionary(store.settings.memoOrder.enumerated().map { ($0.element, $0.offset) },
                                uniquingKeysWith: { first, _ in first })
    v.sort { a, b in
      if a.pinned != b.pinned { return a.pinned }
      let ia = orderIndex[a.id] ?? Int.max
      let ib = orderIndex[b.id] ?? Int.max
      if ia != ib { return ia < ib }
      return a.updatedAt > b.updatedAt
    }
    return v
  }
  var pinnedMemos: [MXMemo] { displayed.filter { $0.pinned } }
  var normalMemos: [MXMemo] { displayed.filter { !$0.pinned } }
  static func relative(_ ms: Int64) -> String {
    let diff = Date().timeIntervalSince1970 - Double(ms) / 1000
    if diff < 60 { return "刚刚" }
    if diff < 3600 { return "\(Int(diff / 60))分钟前" }
    if diff < 86400 { return "\(Int(diff / 3600))小时前" }
    if diff < 86400 * 30 { return "\(Int(diff / 86400))天前" }
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
    return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
  }
  static func absolute(_ ms: Int64) -> String {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
  }
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        TextField("搜索标题、正文、标签", text: $search)
          .padding(.horizontal, 12).padding(.vertical, 10)
          .background(MXTheme.panel).cornerRadius(10).foregroundColor(MXTheme.text)
        Button { creating = true } label: {
          Text("＋ 新建").font(.system(size: 15, weight: .bold)).foregroundColor(.black)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(MXTheme.yellow).cornerRadius(10)
        }.buttonStyle(.plain)
      }.padding(.horizontal, 16).padding(.bottom, 8)
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          chip("全部文件夹(\(store.liveMemos.count))", "")
          let folderCounts: [String: Int] = {
            var c: [String: Int] = [:]
            for m in store.liveMemos {
              let parts = MXModel.splitPath(m.folder)
              if let first = parts.first {
                c[first, default: 0] += 1
                if parts.count >= 2 { c[first + "/" + parts[1], default: 0] += 1 }
              }
            }
            return c
          }()
          ForEach(folders, id: \.self) { f in
            chip("\(f)(\(folderCounts[f] ?? 0))", f)
          }
          Button { showTrash = true } label: {
            HStack(spacing: 3) {
              Image(systemName: "trash")
              Text("回收站(\(store.trashedMemos.count))")
            }.font(.caption).padding(.horizontal, 10).padding(.vertical, 5)
              .foregroundColor(MXTheme.danger)
              .overlay(RoundedRectangle(cornerRadius: 12).stroke(MXTheme.danger.opacity(0.6), lineWidth: 1))
          }.buttonStyle(.plain)
          Button("文件夹管理") { showFolderMgr = true }
            .font(.caption).foregroundColor(MXTheme.gold)
        }.padding(.horizontal, 16)
      }.padding(.bottom, 6)
      List {
        if !pinnedMemos.isEmpty {
          Section {
            ForEach(pinnedMemos) { memo in memoRow(memo) }
              .onMove { from, to in reorder(pinned: true, from: from, to: to) }
          } header: {
            Text("置顶").foregroundColor(MXTheme.gold)
          }
        }
        Section {
          ForEach(normalMemos) { memo in memoRow(memo) }
            .onMove { from, to in reorder(pinned: false, from: from, to: to) }
          if displayed.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
              if store.liveMemos.isEmpty {
                Text("还没有备忘").foregroundColor(MXTheme.text)
                Text("点上方黄色「＋ 新建」写第一条。").font(.caption).foregroundColor(MXTheme.muted)
              } else {
                Text("没有找到符合条件的备忘").foregroundColor(MXTheme.text)
                Text("库里共 \(store.liveMemos.count) 条，是搜索或文件夹筛选挡住了。")
                  .font(.caption).foregroundColor(MXTheme.muted)
                Button("清除搜索与筛选") { search = ""; folder = "" }
                  .foregroundColor(MXTheme.gold)
              }
            }.listRowBackground(MXTheme.panel)
          }
        } header: {
          Text("全部备忘").foregroundColor(MXTheme.gold)
        }
      }.listStyle(.plain).mxScreen().mxPrivacyCover(store)
    }
    .background(MXTheme.bg)
    .background {
      ZStack {
        Color.clear.frame(width: 0, height: 0)
          .sheet(item: $editing) { memo in MXMemoEditView(store: store, existing: memo) }
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $creating) { MXMemoEditView(store: store, existing: nil) }
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $showFolderMgr) { MXCategoryManagerView(store: store, memoMode: true) }
        Color.clear.frame(width: 0, height: 0)
          .sheet(isPresented: $showTrash) { MXTrashView(store: store, memoMode: true) }
      }
    }
  }
  func reorder(pinned: Bool, from: IndexSet, to: Int) {
    var pIds = pinnedMemos.map { $0.id }
    var nIds = normalMemos.map { $0.id }
    if pinned { pIds.move(fromOffsets: from, toOffset: to) }
    else { nIds.move(fromOffsets: from, toOffset: to) }
    store.reorderMemos(idsInOrder: pIds + nIds)
  }
  @ViewBuilder func memoRow(_ memo: MXMemo) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 5) {
        if memo.pinned {
          Image(systemName: "pin.fill").font(.caption2).foregroundColor(MXTheme.gold)
        }
        if memo.favorite {
          Image(systemName: "star.fill").font(.caption2).foregroundColor(MXTheme.yellow)
        }
        Text(memo.title.isEmpty ? "（无标题）" : memo.title)
          .font(.system(size: 16, weight: .semibold)).foregroundColor(MXTheme.text)
      }
      if !memo.content.isEmpty {
        // 列表不露正文：固定掩码，点击进编辑页才看明文（标题/日期/标签照旧）
        Text("•••••• 已加密，点击查看").font(.caption).foregroundColor(MXTheme.muted).lineLimit(1)
      }
      HStack(spacing: 8) {
        Text(Self.absolute(memo.updatedAt) + " · " + Self.relative(memo.updatedAt))
          .font(.caption2).foregroundColor(MXTheme.muted)
        if !memo.folder.isEmpty { Text(memo.folder).font(.caption2).foregroundColor(MXTheme.gold) }
        if !memo.tags.isEmpty {
          Text(memo.tags.map { "#" + $0 }.joined(separator: " "))
            .font(.caption2).foregroundColor(MXTheme.gold)
        }
        if !memo.checklist.isEmpty {
          Text("待办 \(memo.checklist.filter { $0.done }.count)/\(memo.checklist.count)")
            .font(.caption2).foregroundColor(MXTheme.muted)
        }
        if let r = memo.reminderAt {
          Text("提醒 " + Self.absolute(r)).font(.caption2).foregroundColor(.orange)
        }
      }
    }
    .padding(.vertical, 3)
    .contentShape(Rectangle())
    .onTapGesture { editing = memo }
    .contextMenu {
      Button(memo.pinned ? "取消置顶" : "置顶") {
        var m = memo; m.pinned.toggle(); store.upsertMemo(m)
      }
      Button(memo.favorite ? "取消收藏" : "收藏") {
        var m = memo; m.favorite.toggle(); store.upsertMemo(m)
      }
      Button("移到回收站", role: .destructive) { store.trashMemo(id: memo.id) }
    }
    .listRowBackground(MXTheme.panel)
    .listRowSeparatorTint(MXTheme.line)
  }
  func chip(_ label: String, _ value: String) -> some View {
    Button(label) { folder = value }
      .font(.caption).padding(.horizontal, 10).padding(.vertical, 5)
      .background(folder == value ? MXTheme.yellow : MXTheme.panel).cornerRadius(12)
      .foregroundColor(folder == value ? .black : MXTheme.gold)
      .overlay(RoundedRectangle(cornerRadius: 12).stroke(MXTheme.line, lineWidth: 1))
  }
}


struct MXMemoEditView: View {
  @ObservedObject var store: MXStore
  let existing: MXMemo?
  @Environment(\.dismiss) var dismiss
  @State private var m = MXMemo()
  @State private var tagsText = ""; @State private var hasReminder = false
  @State private var reminderDate = Date(); @State private var loaded = false
  var body: some View {
    NavigationView {
      Form {
        Section("备忘") {
          TextField("标题", text: $m.title)
          TextEditor(text: $m.content).frame(minHeight: 120)
          TextField("文件夹（可二级：生活/证件）", text: $m.folder)
          TextField("标签（逗号分隔）", text: $tagsText)
          Toggle("置顶", isOn: $m.pinned)
          Toggle("收藏", isOn: $m.favorite)
          Toggle("提醒时间（仅显示，不发通知，与安卓一致）", isOn: $hasReminder)
          if hasReminder { DatePicker("提醒", selection: $reminderDate) }
        }
        Section("待办清单") {
          ForEach(Array(m.checklist.enumerated()), id: \.offset) { idx, _ in
            HStack {
              Button {
                m.checklist[idx].done.toggle()
              } label: {
                Image(systemName: m.checklist[idx].done ? "checkmark.square.fill" : "square")
              }
              TextField("待办", text: $m.checklist[idx].text)
              Button("删", role: .destructive) { m.checklist.remove(at: idx) }
            }
          }
          Button("＋ 添加待办") {
            m.checklist.append(MXCheckItem(id: MXCrypto.newId(), text: "", done: false))
          }
          if !m.checklist.isEmpty {
            Text("进度 \(m.checklist.filter { $0.done }.count)/\(m.checklist.count)")
              .font(.caption).foregroundColor(MXTheme.muted)
          }
        }
        if existing != nil {
          Section {
            Button("移到回收站", role: .destructive) { store.trashMemo(id: m.id); dismiss() }
              .foregroundColor(MXTheme.danger)
          }.listRowBackground(MXTheme.panel)
        }
        Section {
          Button { saveMemo() } label: { Text("保存").mxYellowLabel() }.buttonStyle(.plain)
          Button { dismiss() } label: { Text("取消返回").mxOutlineLabel() }.buttonStyle(.plain)
        }.listRowBackground(MXTheme.bg)
      }
      .mxScreen().mxPrivacyCover(store)
      .foregroundColor(MXTheme.text)
      .navigationTitle(existing == nil ? "新建备忘" : "编辑备忘")
      .toolbarBackground(MXTheme.bg, for: .navigationBar)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .toolbar {
        ToolbarItem(placement: .navigationBarLeading) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .navigationBarTrailing) {
          Button("保存") { saveMemo() }.foregroundColor(MXTheme.gold)
        }
      }
      .onAppear {
        if !loaded {
          loaded = true
          if let e = existing {
            m = e; tagsText = e.tags.joined(separator: ",")
            if let r = e.reminderAt { hasReminder = true; reminderDate = Date(timeIntervalSince1970: Double(r) / 1000) }
          } else {
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            m.id = MXCrypto.newId(); m.createdAt = now; m.updatedAt = now
          }
        }
      }
    }
  }
}

// ---------- 动态码集中页（设置 → 工具进入） ----------
struct MXTotpCenterView: View {
  @ObservedObject var store: MXStore
  @Environment(\.dismiss) var dismiss
  @State private var search = ""
  @State private var hidden = false
  var totpItems: [MXPlainItem] {
    store.liveItems.filter { !$0.record.totpSecret.isEmpty }
      .filter { search.isEmpty || $0.record.platform.localizedCaseInsensitiveContains(search)
        || $0.record.username.localizedCaseInsensitiveContains(search) }
  }
  var totalTotp: Int { store.liveItems.reduce(0) { $0 + ($1.record.totpSecret.isEmpty ? 0 : 1) } }
  var body: some View {
    NavigationView {
      VStack(spacing: 0) {
        HStack(spacing: 8) {
          TextField("搜索平台、账号", text: $search)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(MXTheme.panel).cornerRadius(10).foregroundColor(MXTheme.text)
          Button { hidden.toggle() } label: {
            Image(systemName: hidden ? "eye.slash" : "eye").foregroundColor(MXTheme.gold)
              .padding(10).overlay(RoundedRectangle(cornerRadius: 10).stroke(MXTheme.gold, lineWidth: 1))
          }.buttonStyle(.plain)
        }.padding(.horizontal, 16).padding(.vertical, 8)
        List {
          if totpItems.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
              if totalTotp == 0 {
                Text("库里还没有带动态码的账号").foregroundColor(MXTheme.text)
                Text("在账号编辑里填 TOTP 密钥或粘 otpauth 链接后，这里集中显示。")
                  .font(.caption).foregroundColor(MXTheme.muted)
              } else {
                Text("没有找到符合条件的动态码").foregroundColor(MXTheme.text)
                Text("共 \(totalTotp) 条带动态码，是搜索挡住了。")
                  .font(.caption).foregroundColor(MXTheme.muted)
                Button("清除搜索") { search = "" }.foregroundColor(MXTheme.gold)
              }
            }.listRowBackground(MXTheme.panel)
          }
          ForEach(totpItems) { item in
            let r = item.record
            TimelineView(.periodic(from: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)), by: 1)) { context in
              let ms = Int64(context.date.timeIntervalSince1970 * 1000)
              let digits = Int(r.totpDigits ?? 6); let period = Int(r.totpPeriod ?? 30)
              HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                  Text(r.platform.isEmpty ? r.username : r.platform)
                    .font(.system(size: 16, weight: .semibold)).foregroundColor(MXTheme.text)
                  if !r.username.isEmpty {
                    Text(r.username).font(.caption).foregroundColor(MXTheme.muted)
                  }
                  Text(hidden ? "••••••" : (MXCrypto.totpCode(secret: r.totpSecret, atMs: ms,
                       digitsIn: digits, periodIn: period, algorithm: r.totpAlgorithm) ?? "密钥不对"))
                    .font(.system(size: 28, weight: .bold, design: .monospaced))
                    .foregroundColor(MXTheme.text)
                  Text("下一组 " + (hidden ? "••••••" : (MXCrypto.totpCode(secret: r.totpSecret,
                       atMs: ms + Int64(period) * 1000, digitsIn: digits, periodIn: period,
                       algorithm: r.totpAlgorithm) ?? "------")))
                    .font(.caption).foregroundColor(MXTheme.muted)
                }
                Spacer()
                MXCountdownRing(remaining: MXCrypto.totpRemaining(period: period, atMs: ms),
                                progress: MXCrypto.totpProgress(period: period, atMs: ms))
                Button {
                  if let c = MXCrypto.totpCode(secret: r.totpSecret, atMs: ms, digitsIn: digits,
                                               periodIn: period, algorithm: r.totpAlgorithm) {
                    MXStore.copyWithExpiry(c)
                  }
                } label: {
                  Image(systemName: "doc.on.doc").foregroundColor(MXTheme.gold)
                }.buttonStyle(.plain)
              }.padding(.vertical, 3)
            }
            .listRowBackground(MXTheme.panel)
            .listRowSeparatorTint(MXTheme.line)
          }
        }.listStyle(.plain).mxScreen().mxPrivacyCover(store)
        Text("动态码与账号库同库加密同步 · 复制后 60 秒自动清剪贴板")
          .font(.caption2).foregroundColor(MXTheme.muted).padding(.vertical, 4)
      }
      .background(MXTheme.bg)
      .navigationTitle("动态码")
      .toolbarBackground(MXTheme.bg, for: .navigationBar)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .toolbar { ToolbarItem(placement: .navigationBarTrailing) {
        Button("关闭") { dismiss() }.foregroundColor(MXTheme.gold) } }
    }
  }
}


extension MXMemoEditView {
  func saveMemo() {
    // 与原保存口径一致：标签逗号拆、提醒/待办落盘、新文件夹登记进设置
    var memo = m
    memo.tags = tagsText.split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    memo.reminderAt = hasReminder ? Int64(reminderDate.timeIntervalSince1970 * 1000) : nil
    memo.checklist = memo.checklist.filter { !$0.text.isEmpty }
    store.upsertMemo(memo)
    if !memo.folder.isEmpty && !store.settings.extraMemoFolders.contains(memo.folder) {
      var s = store.settings; s.extraMemoFolders.append(memo.folder); store.updateSettings(s)
    }
    dismiss()
  }
}
