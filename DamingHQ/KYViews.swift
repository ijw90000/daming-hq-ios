import SwiftUI
import UIKit

// 大明快译内嵌模块（对齐安卓 v1.0.16）：底栏四胶囊 翻译/学单词/850/检查更新。
// 皮肤作用域只在本模块内：浅蓝灰底、白圆角卡、蓝色主按钮、彩色功能按钮，
// 不动总部壳深蓝金。短语包/CLB4 按安卓形态收进学单词页内（每日一句/短语包
// 按钮、CLB 4 检查点卡），不再占顶部分段。完整网页版入口在总部壳右上角。

enum KYTheme {
  static let bg = Color(red: 0.929, green: 0.945, blue: 0.969)       // 浅蓝灰
  static let card = Color.white
  static let ink = Color(red: 0.086, green: 0.157, blue: 0.247)      // 深蓝黑字
  static let sub = Color(red: 0.357, green: 0.420, blue: 0.498)      // 灰蓝副字
  static let blue = Color(red: 0.122, green: 0.388, blue: 0.910)     // 主蓝
  static let soft = Color(red: 0.890, green: 0.922, blue: 0.984)     // 浅蓝按钮底
  static let teal = Color(red: 0.043, green: 0.596, blue: 0.612)     // Ogden 青
  static let orange = Color(red: 1.0, green: 0.541, blue: 0.0)
  static let green = Color(red: 0.133, green: 0.710, blue: 0.451)
  static let red = Color(red: 0.941, green: 0.322, blue: 0.306)
  static let purple = Color(red: 0.486, green: 0.361, blue: 0.988)
  static let amber = Color(red: 1.0, green: 0.647, blue: 0.0)
  static let line = Color(red: 0.855, green: 0.890, blue: 0.933)
}

extension View {
  /// 快译白卡：白底、大圆角、细描边（安卓卡片形态）
  func kyCard(padding: CGFloat = 16) -> some View {
    self.padding(padding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(KYTheme.card)
      .cornerRadius(22)
      .overlay(RoundedRectangle(cornerRadius: 22).stroke(KYTheme.line, lineWidth: 1))
  }
  /// 快译页面底：浅蓝灰铺满（只作用于本模块）
  func kyPageBg() -> some View {
    self.frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(KYTheme.bg)
      .foregroundColor(KYTheme.ink)
  }
}

/// 彩色功能大按钮（开始学习绿/复习到期蓝/错题本红/Ogden 青…）
struct KYColorBtn: View {
  let title: String
  var color: Color = KYTheme.blue
  var fg: Color = .white
  var action: () -> Void
  var body: some View {
    Button(action: action) {
      Text(title).font(.system(size: 17, weight: .semibold))
        .frame(maxWidth: .infinity).padding(.vertical, 15)
        .background(color).foregroundColor(fg).cornerRadius(18)
    }.buttonStyle(.plain)
  }
}

/// 浅蓝软按钮（语音/粘贴/清空、复制/朗读、听一句/打开短语包…）
struct KYSoftBtn: View {
  let title: String
  var disabled = false
  var action: () -> Void
  var body: some View {
    Button(action: action) {
      Text(title).font(.system(size: 16, weight: .medium))
        .frame(maxWidth: .infinity).padding(.vertical, 13)
        .background(KYTheme.soft)
        .foregroundColor(disabled ? KYTheme.sub.opacity(0.55) : KYTheme.blue)
        .cornerRadius(16)
    }.buttonStyle(.plain).disabled(disabled)
  }
}

/// 安卓式勾选行（离线词典模式/中文+例句）：方框勾选，不用系统开关形态
struct KYCheckRow: View {
  let title: String
  @Binding var isOn: Bool
  var body: some View {
    Button { isOn.toggle() } label: {
      HStack(spacing: 10) {
        ZStack {
          RoundedRectangle(cornerRadius: 4)
            .fill(isOn ? KYTheme.blue : Color.clear)
            .overlay(RoundedRectangle(cornerRadius: 4)
              .stroke(isOn ? KYTheme.blue : KYTheme.sub, lineWidth: 1.6))
            .frame(width: 24, height: 24)
          if isOn {
            Text("✓").font(.system(size: 16, weight: .bold)).foregroundColor(.white)
          }
        }
        Text(title).font(.system(size: 15)).foregroundColor(KYTheme.sub)
          .multilineTextAlignment(.leading)
        Spacer(minLength: 0)
      }
    }.buttonStyle(.plain)
  }
}

/// 产品导航页脚（安卓翻译页底：大明产品导航 · 微信点按复制）
/// 微信号不硬编码：服务端配置（dm.vi.gs/contact.json）或用户自设，未配置则隐藏该项。
struct KYProductNavFooter: View {
  @State private var copied = false
  @State private var wechat = DMContactConfig.current()
  var body: some View {
    HStack(spacing: 6) {
      Spacer()
      Button("🧭 大明产品导航") {
        if let u = URL(string: "https://dh.vi.gs") { UIApplication.shared.open(u) }
      }
      if !wechat.isEmpty {
        Text("·").foregroundColor(KYTheme.sub)
        Button(copied ? "💬 微信已复制 ✓" : "💬 微信：\(wechat)（点按复制）") {
          UIPasteboard.general.string = wechat; copied = true
        }
      }
      Spacer()
    }
    .font(.system(size: 14)).foregroundColor(KYTheme.blue)
    .padding(.vertical, 6)
    .task { wechat = await DMContactConfig.refresh() }
  }
}

struct KYPage: View {
  @State private var tab = 0  // 0翻译 1学单词 2 Ogden850 3检查更新
  @State private var learnIntent = "home"  // Ogden 页跳学单词时的目标模式
  @ObservedObject private var data = KYData.shared
  var body: some View {
    VStack(spacing: 0) {
      Group {
        if tab == 0 { KYTranslateView() }
        else if tab == 1 {
          KYLearnView(intent: $learnIntent, onOpenOgden: { tab = 2 })
        } else if tab == 2 {
          KYOgdenView(
            onTodayReview: { learnIntent = "due"; tab = 1 },
            onVocabTest: { learnIntent = "ogdentest"; tab = 1 },
            onWrongBook: { learnIntent = "wrong"; tab = 1 })
        } else { KYUpdateView() }
      }
      bottomBar
    }
    .kyPageBg()
    .onAppear {
      data.loadIfNeeded()
      // 分享扩展/深链待翻译文本
      if let pending = UserDefaults(suiteName: "group.gs.vi.daminghq")?.string(forKey: "ky-pending-text"),
         !pending.isEmpty {
        UserDefaults(suiteName: "group.gs.vi.daminghq")?.removeObject(forKey: "ky-pending-text")
        UserDefaults.standard.set(pending, forKey: "ky-pending-input")
        tab = 0
      }
    }
  }
  /// 底栏四胶囊：翻译 / 学单词 / 850 / 检查更新（与安卓顺序一致）
  var bottomBar: some View {
    HStack(spacing: 6) {
      capsule("🌐 翻译", 0)
      capsule("📚 学单词", 1)
      capsule("🦉 850", 2)
      capsule("⬆ 检查更新", 3)
    }
    .padding(6)
    .background(KYTheme.card)
    .cornerRadius(26)
    .overlay(RoundedRectangle(cornerRadius: 26).stroke(KYTheme.line, lineWidth: 1))
    .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8)
  }
  func capsule(_ label: String, _ value: Int) -> some View {
    Button {
      if value == 1 && tab != 1 { learnIntent = "home" }
      tab = value
    } label: {
      Text(label)
        .font(.system(size: 15, weight: tab == value ? .bold : .medium))
        .frame(maxWidth: .infinity).padding(.vertical, 11)
        .background(tab == value ? KYTheme.blue : Color.clear)
        .foregroundColor(tab == value ? .white : KYTheme.blue)
        .cornerRadius(20)
    }.buttonStyle(.plain)
  }
}

// ---------- 检查更新（报 iOS 总部版本口径，不再只报安卓版） ----------
struct KYUpdateView: View {
  @State private var info: HQUpdateInfo?
  @State private var checking = false
  @State private var msg = ""
  @State private var jumpMsg = ""
  @State private var copied = false
  @State private var androidNote = ""
  var hasNew: Bool { info.map { HQUpdate.isNewer($0) } ?? false }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 12) {
          Image("logo-fy").resizable().scaledToFit()
            .frame(width: 48, height: 48).cornerRadius(12)
          VStack(alignment: .leading, spacing: 2) {
            Text("大明快译 v\(KY.moduleVersion)")
              .font(.system(size: 22, weight: .bold)).foregroundColor(KYTheme.ink)
            Text("中英 · 皮钦语 · 离线词典").font(.system(size: 14)).foregroundColor(KYTheme.sub)
          }
        }
        VStack(alignment: .leading, spacing: 8) {
          Text("⬆ 检查更新").font(.system(size: 18, weight: .bold))
          Text("当前大明总部 iOS v\(HQ_VERSION)，快译模块对齐安卓 v\(KY.moduleVersion)，随总部 App 一起升版（iOS 不能应用内装 APK）。")
            .font(.system(size: 15)).foregroundColor(KYTheme.sub)
          if hasNew, let i = info {
            Text("有新版大明总部 v\(i.version)\(i.publishedAt.map { "（\($0)）" } ?? "")")
              .font(.system(size: 16, weight: .bold)).foregroundColor(KYTheme.blue)
            if !i.notes.isEmpty {
              Text(i.notes).font(.system(size: 14)).foregroundColor(KYTheme.sub)
            }
          } else if !msg.isEmpty {
            Text(msg).font(.system(size: 15)).foregroundColor(KYTheme.sub)
          }
          KYColorBtn(title: checking ? "检查中…" : "检查更新") {
            Task { await check() }
          }
          if hasNew, let i = info {
            KYSoftBtn(title: "用 SideStore 一键安装（不用电脑）") {
              jumpMsg = "正在跳 SideStore…"
              HQUpdate.openSideStore(ipaUrl: i.ipaUrl) { ok, m in
                jumpMsg = (ok ? "✅ " : "⚠️ ") + m
                if !ok { UIPasteboard.general.string = i.ipaUrl; copied = true }
              }
            }
            if !jumpMsg.isEmpty {
              Text(jumpMsg).font(.system(size: 14))
                .foregroundColor(jumpMsg.hasPrefix("✅") ? KYTheme.green : KYTheme.orange)
            }
            HStack(spacing: 10) {
              KYSoftBtn(title: copied ? "✅ 已复制 IPA 链接" : "复制 IPA 链接") {
                UIPasteboard.general.string = i.ipaUrl; copied = true
              }
              KYSoftBtn(title: "打开 IPA 下载链接") {
                if let u = URL(string: i.ipaUrl) { UIApplication.shared.open(u) }
              }
            }
            Text("iPhone 免费签名下 App 本体不能在 App 内自己换掉自己（苹果限制），用 SideStore 安装/续签；SideStore 没装好时复制 IPA 链接借电脑 Sideloadly 装一次。")
              .font(.system(size: 13)).foregroundColor(KYTheme.sub)
          }
        }.kyCard()
        VStack(alignment: .leading, spacing: 8) {
          Text("安卓版（参考）").font(.system(size: 16, weight: .bold))
          Text(androidNote.isEmpty
               ? "安卓快译独立发版，只作对照；iOS 这边看上面总部版本。"
               : androidNote)
            .font(.system(size: 14)).foregroundColor(KYTheme.sub)
          KYSoftBtn(title: "查安卓最新版（参考）") { Task { await checkAndroid() } }
        }.kyCard()
        KYProductNavFooter()
      }.padding(16)
    }
  }
  func check() async {
    if checking { return }
    checking = true; defer { checking = false }
    do {
      let i = try await HQUpdate.fetch()
      info = i
      if !HQUpdate.isNewer(i) {
        msg = "已是最新版：大明总部 iOS v\(HQ_VERSION)（快译模块 v\(KY.moduleVersion)）"
      } else { msg = "" }
    } catch {
      msg = "检查更新失败：网络不通，稍后再点一次（当前大明总部 iOS v\(HQ_VERSION)）"
    }
  }
  func checkAndroid() async {
    var req = URLRequest(url: URL(string: "https://fy.vi.gs/version.json")!)
    req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    req.timeoutInterval = 10
    if let (d, resp) = try? await URLSession.shared.data(for: req),
       (resp as? HTTPURLResponse)?.statusCode == 200,
       let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
       let v = (obj["versionName"] as? String) ?? (obj["version"] as? String),
       !v.isEmpty {
      androidNote = HQUpdate.compare(v, KY.moduleVersion) > 0
        ? "安卓已有新版 v\(v)；iOS 内嵌模块对齐 v\(KY.moduleVersion)，待随大明总部 iOS 升版跟进。"
        : "已对齐安卓最新 v\(KY.moduleVersion)，随大明总部 iOS v\(HQ_VERSION) 升版。"
    } else {
      androidNote = "查不到安卓版本（离线）；iOS 当前大明总部 v\(HQ_VERSION)。"
    }
  }
}

struct KYHistoryItem: Codable, Identifiable {
  var id: String; var input: String; var result: String; var from: String; var to: String
}

// ---------- 翻译页（元素顺序照安卓：图标副题/语言行/输入卡/翻译大钮/
// 离线勾选与在线离线说明/译文卡/历史/产品导航页脚） ----------
struct KYTranslateView: View {
  @ObservedObject private var data = KYData.shared
  @StateObject private var recognizer = KYRecognizer()  // ObservedObject 会被重建，听写中途丢引擎
  @AppStorage("ky-from-idx") private var fromIdx = 0
  @AppStorage("ky-to-idx") private var toIdx = 1  // toCodes 下标，1=English
  @AppStorage("ky-offline-only") private var offlineOnly = false  // 离线开关持久化
  @AppStorage("ky-input-draft") private var input = ""  // 切底栏回来输入不丢
  @State private var output = ""
  @State private var status = ""
  @State private var statusIsError = false  // 数字缺失等警告红字
  @State private var busy = false
  @State private var card: KYECEntry?
  @State private var history: [KYHistoryItem] = []
  @State private var seq = 0
  @State private var confirmClearHistory = false

  var fromCode: String { KY.langCodes[min(max(fromIdx, 0), KY.langCodes.count - 1)] }
  var toCode: String { KY.toCodes[min(max(toIdx, 0), KY.toCodes.count - 1)] }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        // 图标 + 应用名版本 + 副题
        HStack(spacing: 12) {
          Image("logo-fy").resizable().scaledToFit()
            .frame(width: 52, height: 52).cornerRadius(14)
          VStack(alignment: .leading, spacing: 2) {
            Text("大明快译 v\(KY.moduleVersion)")
              .font(.system(size: 24, weight: .bold)).foregroundColor(KYTheme.ink)
            Text("中英 · 皮钦语 · 离线词典")
              .font(.system(size: 14)).foregroundColor(KYTheme.sub)
          }
        }
        // 语言选择：源胶囊 + 蓝色圆交换钮 + 目标胶囊
        HStack(spacing: 10) {
          langMenu(names: KY.langNames, selection: $fromIdx)
          Button { swapLanguages() } label: {
            Text("⇄").font(.system(size: 22, weight: .bold)).foregroundColor(.white)
              .frame(width: 56, height: 56).background(KYTheme.blue).clipShape(Circle())
          }.buttonStyle(.plain)
          langMenu(names: KY.toNames, selection: $toIdx)
        }
        // 输入卡：输入区 + 语音/粘贴/清空
        VStack(alignment: .leading, spacing: 10) {
          ZStack(alignment: .topLeading) {
            if input.isEmpty {
              Text("输入或粘贴要翻译的文字（长文自动分块）")
                .foregroundColor(KYTheme.sub.opacity(0.8))
                .padding(.top, 8).padding(.leading, 5).allowsHitTesting(false)
            }
            TextEditor(text: $input).frame(minHeight: 96)
              .scrollContentBackground(.hidden)
              .font(.system(size: 17)).foregroundColor(KYTheme.ink)
          }
          if recognizer.listening {
            Text("听写中：\(recognizer.transcript)")
              .font(.system(size: 13)).foregroundColor(KYTheme.blue)
          }
          if !recognizer.errorText.isEmpty {
            Text(recognizer.errorText).font(.system(size: 13)).foregroundColor(KYTheme.orange)
          }
          Divider().background(KYTheme.line)
          HStack(spacing: 10) {
            KYSoftBtn(title: recognizer.listening ? "■ 停" : "🎤 语音") {
              if recognizer.listening { recognizer.stop(); input = recognizer.transcript }
              else {
                let lang = fromCode == "auto" ? "zh-CN" : KY.ttsLanguage(fromCode)
                if fromCode == "tpi" { status = "皮钦语音识别按英语进行" }
                recognizer.start(language: lang)
              }
            }
            KYSoftBtn(title: "📋 粘贴") {
              if let t = UIPasteboard.general.string, !t.isEmpty { input = t }
              else { status = "剪贴板是空的，先复制文字再粘贴" }
            }
            KYSoftBtn(title: "✕ 清空") { input = ""; output = ""; card = nil; status = ""; statusIsError = false }
          }
        }.kyCard()
        // 翻译大按钮
        KYColorBtn(title: busy ? "翻译中…" : "翻 译") { Task { await translate() } }
        // 离线词典模式勾选 + 在线/离线说明（紧跟翻译钮，照安卓位置）
        KYCheckRow(title: "离线词典模式（无网可用：中英 / 皮钦逐词 + 学生词典）",
                   isOn: $offlineOnly)
        Text("在线：Google/MyMemory 整句翻译（含皮钦语）；离线：中英词典 + 学生词典 + 皮钦词库。在线翻译会把输入文字发往 Google / MyMemory 公开接口（双引擎竞速），离线词典不联网。译文请核对数字人名。")
          .font(.system(size: 13)).foregroundColor(KYTheme.sub)
        Text(data.loadNote)
          .font(.system(size: 12, weight: data.missingResources.isEmpty ? .regular : .bold))
          .foregroundColor(data.missingResources.isEmpty ? KYTheme.sub.opacity(0.85) : .red)
        // 译文卡（常显，空状态有占位；按钮顺序 复制/朗读 照安卓）
        VStack(alignment: .leading, spacing: 10) {
          Text("译文").font(.system(size: 15, weight: .semibold)).foregroundColor(KYTheme.blue)
          if output.isEmpty {
            Text("译文会显示在这里").foregroundColor(KYTheme.sub.opacity(0.8))
              .frame(minHeight: 44, alignment: .topLeading)
          } else {
            Text(output).font(.system(size: 17)).foregroundColor(KYTheme.ink)
              .textSelection(.enabled).frame(minHeight: 44, alignment: .topLeading)
          }
          if !status.isEmpty {
            Text(status)
              .font(.system(size: 13, weight: statusIsError ? .bold : .regular))
              .foregroundColor(statusIsError ? .red : KYTheme.sub)
          }
          HStack(spacing: 10) {
            KYSoftBtn(title: "⧉ 复制", disabled: output.isEmpty) {
              UIPasteboard.general.string = output; status = "✅ 译文已复制"; statusIsError = false
            }
            KYSoftBtn(title: "🔊 朗读", disabled: output.isEmpty) {
              KYSpeech.shared.speak(output, language: KY.ttsLanguage(toCode))
            }
          }
          if !output.isEmpty {
            HStack {
              Spacer()
              Button("译文带回输入") { input = output }
                .font(.system(size: 13)).foregroundColor(KYTheme.blue)
            }
          }
        }.kyCard()
        // 词典卡（ECDICT，单英文词时）
        if let card = card {
          VStack(alignment: .leading, spacing: 6) {
            Text("词典卡（ECDICT）").font(.system(size: 13, weight: .semibold))
              .foregroundColor(KYTheme.blue)
            HStack(spacing: 10) {
              Text(card.word).font(.system(size: 22, weight: .bold))
              if !card.phonetic.isEmpty {
                Text("/\(card.phonetic)/").foregroundColor(KYTheme.sub)
              }
              Spacer()
              Button("🔊 读单词") { KYSpeech.shared.speak(card.word, language: "en-US") }
                .font(.system(size: 14)).foregroundColor(KYTheme.blue)
            }
            if !card.pos.isEmpty {
              Text(card.pos).font(.system(size: 13)).foregroundColor(KYTheme.sub)
            }
            if !card.translation.isEmpty { Text(card.translation) }
            if !card.definition.isEmpty {
              Text(card.definition).font(.system(size: 13)).foregroundColor(KYTheme.sub)
            }
            if !card.exchange.isEmpty {
              Text("词形变化：\(card.exchange)")
                .font(.system(size: 13)).foregroundColor(KYTheme.sub)
            }
          }.kyCard()
        }
        // 历史记录（点一条可恢复）
        if !history.isEmpty {
          Text("历史记录（点一条可恢复）")
            .font(.system(size: 16, weight: .semibold)).foregroundColor(KYTheme.ink)
          VStack(spacing: 0) {
            ForEach(Array(history.enumerated()), id: \.element.id) { i, h in
              Button {
                input = h.input; output = h.result
                if let fi = KY.langCodes.firstIndex(of: h.from) { fromIdx = fi }
                if let ti = KY.toCodes.firstIndex(of: h.to) { toIdx = ti }
                updateCard()
              } label: {
                Text("\(h.input) → \(h.result)")
                  .font(.system(size: 15)).foregroundColor(KYTheme.ink)
                  .lineLimit(2).multilineTextAlignment(.leading)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .padding(.vertical, 12)
              }.buttonStyle(.plain)
              if i < history.count - 1 { Divider().background(KYTheme.line) }
            }
          }.kyCard(padding: 14)
          HStack {
            Spacer()
            if confirmClearHistory {
              Button("确认清空") {
                history = []; saveHistory(); confirmClearHistory = false
              }.font(.system(size: 13, weight: .bold)).foregroundColor(KYTheme.red)
              Button("取消") { confirmClearHistory = false }
                .font(.system(size: 13)).foregroundColor(KYTheme.sub)
            } else {
              Button("清空历史") { confirmClearHistory = true }
                .font(.system(size: 13)).foregroundColor(KYTheme.red)
            }
          }
        }
        KYProductNavFooter()
      }.padding(16)
    }
    .onAppear {
      loadHistory()
      if let pending = UserDefaults.standard.string(forKey: "ky-pending-input"), !pending.isEmpty {
        UserDefaults.standard.removeObject(forKey: "ky-pending-input")
        input = pending
        Task { await translate() }
      }
    }
    .onChange(of: recognizer.transcript) { t in
      if recognizer.listening && !t.isEmpty { input = t }
    }
  }
  func langMenu(names: [String], selection: Binding<Int>) -> some View {
    Menu {
      ForEach(Array(names.enumerated()), id: \.offset) { i, n in
        Button {
          selection.wrappedValue = i
        } label: {
          if selection.wrappedValue == i { Label(n, systemImage: "checkmark") }
          else { Text(n) }
        }
      }
    } label: {
      HStack {
        Text(names[min(max(selection.wrappedValue, 0), names.count - 1)])
          .font(.system(size: 17)).foregroundColor(KYTheme.ink).lineLimit(1)
        Spacer(minLength: 2)
        Text("▾").font(.system(size: 12)).foregroundColor(KYTheme.blue)
      }
      .padding(.horizontal, 16).padding(.vertical, 16)
      .frame(maxWidth: .infinity)
      .background(KYTheme.soft).cornerRadius(28)
      .overlay(RoundedRectangle(cornerRadius: 28).stroke(KYTheme.line, lineWidth: 1))
    }
  }
  func swapLanguages() {
    let curFrom = fromCode; let curTo = toCode
    if let ti = KY.toCodes.firstIndex(of: curFrom == "auto" ? "zh-CN" : curFrom) { toIdx = ti }
    if let fi = KY.langCodes.firstIndex(of: curTo) { fromIdx = fi }
    if !output.isEmpty { input = output; output = "" }
  }
  func updateCard() {
    let w = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if w.split(separator: " ").count == 1, w.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "-" }) {
      card = data.ecLookup(w)
    } else { card = nil }
  }
  func translate() async {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { status = "先输入或粘贴要翻译的文字"; statusIsError = false; return }
    data.loadIfNeeded()
    seq += 1; let mySeq = seq
    busy = true; status = ""; statusIsError = false
    updateCard()
    // NumberGuard：数字/金额/规格先换占位符再送离线词典与在线引擎，回来原样填回；
    // 占位符被吞时缺失数字补在译文末尾，状态行红字报 N 处缺失。
    let guarded = KYNumberGuard.protect(text)
    func restored(_ raw: String, _ baseStatus: String) -> (String, String, Bool) {
      let r = KYNumberGuard.restore(raw, guarded, targetLang: toCode)
      if r.missing.isEmpty { return (r.text, baseStatus, false) }
      let list = r.missing.map { $0.displayFor(toCode) }.joined(separator: "、")
      return (r.text,
              "⚠️ 数字缺失 \(r.missing.count) 处（\(list)）已补在译文末尾，请核对后再用 · " + baseStatus,
              true)
    }
    // 离线占位先显
    let offline = data.loaded
      ? data.offlineTranslate(text: guarded.masked, from: fromCode, to: toCode) : nil
    if offlineOnly {
      if let offline = offline {
        let (out, st, err) = restored(offline.0, offline.1)
        output = out; status = st; statusIsError = err
        pushHistory(input: text, result: out)
      } else {
        status = data.missingResources.isEmpty
          ? "离线词典还没加载完或无结果，稍等再试"
          : "⚠️ 离线词典缺失（\(data.missingResources.joined(separator: "、"))），无法离线翻译，请更新或重装总部 App"
        statusIsError = !data.missingResources.isEmpty
      }
      busy = false; return
    }
    if let offline = offline {
      let (out, st, err) = restored(offline.0, offline.1 + "（在线结果回来自动替换）")
      output = out; status = st; statusIsError = err
    }
    if let win = await KYEngine.race(text: guarded.masked, from: fromCode, to: toCode) {
      if mySeq != seq { return }  // 旧请求不关新请求的「翻译中」
      let base = "来源：\(win.engine)" + (win.detected.map { " · 检测到源语言 \($0)" } ?? "")
      let (out, st, err) = restored(win.text, base)
      output = out; status = st; statusIsError = err
      pushHistory(input: text, result: out)
    } else {
      if mySeq != seq { return }
      // 网络失败自动切离线兜底
      if let offline = offline {
        let (out, st, err) = restored(offline.0, "在线失败，已切离线兜底 · " + offline.1)
        output = out; status = st; statusIsError = err
        pushHistory(input: text, result: out)
      } else {
        status = "翻译失败：检查网络，或勾选离线词典模式用词典"
        statusIsError = false
      }
    }
    busy = false
  }
  func loadHistory() {
    if let d = UserDefaults.standard.data(forKey: "ky-history"),
       let v = try? JSONDecoder().decode([KYHistoryItem].self, from: d) { history = v }
  }
  func saveHistory() {
    if let d = try? JSONEncoder().encode(history) {
      UserDefaults.standard.set(d, forKey: "ky-history")
    }
  }
  func pushHistory(input: String, result: String) {
    history.removeAll { $0.input == input && $0.from == fromCode && $0.to == toCode }
    history.insert(KYHistoryItem(id: UUID().uuidString, input: input, result: result,
                                 from: fromCode, to: toCode), at: 0)
    if history.count > 20 { history = Array(history.prefix(20)) }
    saveHistory()
  }
}

// ---------- 工地场景短语包（学单词页内打开；无全部页签、无常驻每日一句，
// 卡内英文在上中文在下 + 朗读跟读按钮，底部返回主页） ----------
struct KYPhrasesView: View {
  var onBack: () -> Void = {}
  @ObservedObject private var data = KYData.shared
  @AppStorage("ky-phrase-big") private var big = true
  @State private var scene = ""
  var scenes: [String] {
    var seen: [String] = []; var set: Set<String> = []
    for p in data.phrases where set.insert(p.scene).inserted { seen.append(p.scene) }
    return seen
  }
  var activeScene: String {
    scenes.contains(scene) ? scene : (scenes.first ?? "")
  }
  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .top) {
          Text("🏗 工地场景短语包（点 🔊 朗读，跟读一遍记得更牢）")
            .font(.system(size: 17, weight: .semibold)).foregroundColor(KYTheme.ink)
          Spacer(minLength: 8)
          Toggle("大字", isOn: $big).fixedSize()
            .font(.system(size: 13)).tint(KYTheme.blue)
        }
        // 场景页签横滑（选中蓝底白字，未选浅蓝底蓝字）
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 4) {
            ForEach(scenes, id: \.self) { s in
              Button(s) { scene = s }
                .font(.system(size: 16, weight: activeScene == s ? .semibold : .regular))
                .padding(.horizontal, 18).padding(.vertical, 14)
                .background(activeScene == s ? KYTheme.blue : KYTheme.soft)
                .foregroundColor(activeScene == s ? .white : KYTheme.blue)
                .cornerRadius(6)
            }
          }
        }
        if data.phrases.isEmpty {
          Text("短语包加载中…").foregroundColor(KYTheme.sub).kyCard()
        } else {
          ForEach(data.phrases.filter { $0.scene == activeScene }) { p in
            phraseCard(p)
          }
        }
        KYSoftBtn(title: "返回主页") { onBack() }
        Text("共 \(data.phrases.count) 句 · \(scenes.count) 个场景 · 离线可用")
          .font(.system(size: 12)).foregroundColor(KYTheme.sub)
      }.padding(16)
    }
  }
  func phraseCard(_ p: KYPhrase) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(p.en).font(.system(size: big ? 21 : 17, weight: .medium))
        .foregroundColor(KYTheme.ink)
      Text(p.zh).font(.system(size: big ? 16 : 14)).foregroundColor(KYTheme.sub)
      HStack(spacing: 10) {
        KYSoftBtn(title: "🔊 朗读跟读") {
          KYSpeech.shared.speak(p.en, language: "en-US", rate: 0.42)
        }
        KYSoftBtn(title: "🐢 慢速") {
          KYSpeech.shared.speak(p.en, language: "en-US", rate: 0.32)
        }
      }.frame(maxWidth: 340)
    }
    .kyCard()
    .contextMenu {
      Button("复制英文") { UIPasteboard.general.string = p.en }
      Button("复制中文") { UIPasteboard.general.string = p.zh }
    }
  }
}
