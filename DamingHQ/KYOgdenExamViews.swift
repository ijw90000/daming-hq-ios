import SwiftUI
import UIKit
import AVFoundation

// Ogden 850 原版界面（对齐安卓 OgdenActivity）+ CLB 4 检查点（Exam*）。
// 原版界面顺序：猫头鹰标题+学习计划/分类胶囊/中文+例句勾选与语速/
// 连播本组+一键缓存/今日复习·词汇测试·错题本/已学进度/后台连播说明/
// TTS 说明/搜索/词卡（播放圆钮）。标题保留 850 命名，进度按实际词数报。

struct KYOgdenView: View {
  var onTodayReview: () -> Void
  var onVocabTest: () -> Void
  var onWrongBook: () -> Void
  @ObservedObject private var data = KYData.shared
  @ObservedObject private var player = KYPlayer.shared
  @AppStorage("ky-ogden-section") private var section = ""
  @AppStorage("ky-ogden-show-zh") private var showZh = true
  @AppStorage("ky-ogden-rate-idx") private var rateIdx = 2
  @AppStorage("ky-ogden-plan-per-day") private var planPerDay = 20
  @AppStorage("ky-ogden-plan-start") private var planStart = ""
  @State private var search = ""
  @State private var planMode = false
  @State private var cacheNote = ""
  @State private var learnState = KYLearn.load()
  @State private var learnedLower: Set<String> = []  // 预计算小写已学集，词卡不再逐张扫全部已学词
  @State private var sectionsCache: [String] = []
  let rateLabels = ["0.5×", "0.75×", "1×", "1.25×", "1.5×"]
  let rateValues: [Float] = [0.225, 0.34, 0.45, 0.56, 0.675]
  var rate: Float { rateValues[min(max(rateIdx, 0), rateValues.count - 1)] }

  var sections: [String] { sectionsCache }
  func refreshCaches() {
    learnedLower = Set(learnState.words.keys.map { $0.lowercased() })
    var seen: [String] = []; var set: Set<String> = []
    for w in data.ogden where set.insert(w.section).inserted { seen.append(w.section) }
    sectionsCache = seen
  }
  var planWords: [KYOgden] {
    let perDay = min(max(planPerDay, 1), 200)
    if planStart.isEmpty { return Array(data.ogden.prefix(perDay)) }
    let startDay = KY.epochDay(DateFormatter.kyDate.date(from: planStart) ?? Date())
    let dayIndex = max(0, KY.epochDay() - startDay)
    let from = dayIndex * perDay
    if from >= data.ogden.count { return [] }
    return Array(data.ogden[from..<min(from + perDay, data.ogden.count)])
  }
  var displayed: [KYOgden] {
    if !search.isEmpty {
      return data.ogden.filter {
        $0.word.localizedCaseInsensitiveContains(search)
          || $0.zh.contains(search)
          || $0.example.localizedCaseInsensitiveContains(search)
          || $0.exampleZh.contains(search)
      }
    }
    if planMode { return planWords }
    if section.isEmpty { return data.ogden }
    return data.ogden.filter { $0.section == section }
  }
  var listKey: String {
    if !search.isEmpty { return "search" }
    if planMode { return "plan:\(KY.todayStr()):\(planPerDay)" }
    return section.isEmpty ? "all" : "grp:\(section)"
  }
  /// 已学 = 学单词状态里与 Ogden 词表对得上的词（大小写不敏感）
  var learnedCount: Int {
    learnedLower.filter { data.ogdenByWord[$0] != nil }.count
  }
  func isLearned(_ w: KYOgden) -> Bool { learnedLower.contains(w.word.lowercased()) }

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          header
          categoryChips
          zhRateRow
          if planMode { planCard }
          playCacheRow
          entryRow
          progressLine
          backgroundNote
          Text("音源：系统朗读（TTS），无真人录音；本机进度与原 Ogden App 独立")
            .font(.system(size: 12)).foregroundColor(KYTheme.sub)
          searchField
          if let bp = KYPlayer.breakpoint() { breakpointRow(bp) }
          if displayed.isEmpty {
            Text(data.ogden.isEmpty ? "Ogden 数据加载中…"
                 : "没有匹配的词（计划已学完可改每日量/重设计划）")
              .foregroundColor(KYTheme.sub).kyCard()
          }
          ForEach(displayed) { w in wordCard(w) }
          KYProductNavFooter()
        }.padding(16)
      }
      playerBar
    }
    .onAppear { learnState = KYLearn.load(); refreshCaches() }
    .onChange(of: data.loaded) { _ in refreshCaches() }
  }

  var header: some View {
    HStack(alignment: .center, spacing: 12) {
      Text("🦉").font(.system(size: 44))
        .frame(width: 72, height: 72)
        .background(KYTheme.card).cornerRadius(18)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(KYTheme.line, lineWidth: 1))
      VStack(alignment: .leading, spacing: 3) {
        Text("Ogden 850 基础英语")
          .font(.system(size: 23, weight: .bold)).foregroundColor(KYTheme.ink)
        Text("跟着猫头鹰老师，每天学一点")
          .font(.system(size: 14)).foregroundColor(KYTheme.sub)
      }
      Spacer(minLength: 6)
      Button {
        planMode.toggle()
      } label: {
        Text("⭐\n学习计划")
          .font(.system(size: 15, weight: .semibold)).multilineTextAlignment(.center)
          .padding(.horizontal, 16).padding(.vertical, 10)
          .background(planMode ? KYTheme.teal : KYTheme.orange)
          .foregroundColor(.white).cornerRadius(22)
      }.buttonStyle(.plain)
    }
  }

  var categoryChips: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        chip("全部", active: section.isEmpty && !planMode) {
          section = ""; planMode = false
        }
        ForEach(sections, id: \.self) { s in
          chip(s.components(separatedBy: " · ").first ?? s,
               active: section == s && !planMode) { section = s; planMode = false }
        }
        chip("今日计划", active: planMode) { planMode = true }
      }
    }
  }
  func chip(_ label: String, active: Bool, _ action: @escaping () -> Void) -> some View {
    Button(label, action: action)
      .font(.system(size: 16, weight: active ? .semibold : .regular))
      .padding(.horizontal, 20).padding(.vertical, 12)
      .background(active ? KYTheme.teal : KYTheme.card)
      .foregroundColor(active ? .white : KYTheme.teal)
      .cornerRadius(24)
      .overlay(RoundedRectangle(cornerRadius: 24)
        .stroke(KYTheme.teal, lineWidth: active ? 0 : 1.4))
      .buttonStyle(.plain)
  }

  var zhRateRow: some View {
    HStack(spacing: 14) {
      // 中文+例句：勾上显示中文释义与例句（中英），去掉只看英文词与音标
      KYCheckRow(title: "中文+例句", isOn: $showZh).frame(maxWidth: 170)
      Text("语速").font(.system(size: 15)).foregroundColor(KYTheme.sub)
      Menu {
        ForEach(Array(rateLabels.enumerated()), id: \.offset) { i, l in
          Button { rateIdx = i } label: {
            if rateIdx == i { Label(l, systemImage: "checkmark") } else { Text(l) }
          }
        }
      } label: {
        HStack(spacing: 4) {
          Text(rateLabels[min(max(rateIdx, 0), rateLabels.count - 1)])
            .font(.system(size: 16)).foregroundColor(KYTheme.ink)
          Text("▾").font(.system(size: 11)).foregroundColor(KYTheme.sub)
        }
      }
      Spacer()
    }
  }

  var planCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("📅 学习计划").font(.system(size: 16, weight: .bold))
      Stepper("每日 \(planPerDay) 词", value: $planPerDay, in: 5...100, step: 5)
      HStack(spacing: 10) {
        KYSoftBtn(title: "计划从今天起") { planStart = KY.todayStr() }
        KYSoftBtn(title: "退出今日计划") { planMode = false }
      }
      Text(planStart.isEmpty
           ? "还没定计划起点，先按每日量从头显示；点「计划从今天起」后按天推进。"
           : "计划起点 \(planStart)，今天显示第 \(planWords.first.map { $0.id + 1 } ?? 0)–\(planWords.last.map { $0.id + 1 } ?? 0) 词。")
        .font(.system(size: 13)).foregroundColor(KYTheme.sub)
    }.kyCard()
  }

  var playCacheRow: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        KYColorBtn(title: "▶ 连播本组", color: KYTheme.orange) {
          player.start(words: displayed, from: 0, listKey: listKey, rate: rate)
        }
        Button {
          data.loadIfNeeded()
          cacheNote = data.loaded
            ? "✅ 已内置：Ogden \(data.ogden.count) 词与例句全部打包在 App 内，无需下载，断网可连播。"
            : "离线数据加载中…稍等几秒再点（首次加载词典较慢）。"
        } label: {
          Text("↓ 一键缓存（已内置）")
            .font(.system(size: 16, weight: .medium))
            .frame(maxWidth: .infinity).padding(.vertical, 15)
            .background(KYTheme.card).foregroundColor(KYTheme.teal)
            .cornerRadius(18)
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(KYTheme.teal, lineWidth: 1.4))
        }.buttonStyle(.plain)
      }
      if !cacheNote.isEmpty {
        Text(cacheNote).font(.system(size: 13)).foregroundColor(KYTheme.sub)
      }
    }
  }

  var entryRow: some View {
    HStack(spacing: 8) {
      entryBtn("🔁 今日复习（\(KYLearn.dueWords(state: learnState).count)）", onTodayReview)
      entryBtn("📝 词汇测试", onVocabTest)
      entryBtn("📖 错题本（\(KYLearn.wrongWords(state: learnState).count)）", onWrongBook)
    }
  }
  func entryBtn(_ label: String, _ action: @escaping () -> Void) -> some View {
    Button(label, action: action)
      .font(.system(size: 14, weight: .medium))
      .frame(maxWidth: .infinity).padding(.vertical, 13)
      .background(KYTheme.card).foregroundColor(KYTheme.teal)
      .cornerRadius(22)
      .overlay(RoundedRectangle(cornerRadius: 22).stroke(KYTheme.teal, lineWidth: 1.4))
      .buttonStyle(.plain)
  }

  var progressLine: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("已学 \(learnedCount) / \(data.ogden.count)")
        .font(.system(size: 15)).foregroundColor(KYTheme.sub)
      ProgressView(value: Double(learnedCount),
                   total: Double(max(data.ogden.count, 1)))
        .tint(KYTheme.teal)
    }
  }

  var backgroundNote: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("☑ 后台连播控制").font(.system(size: 15)).foregroundColor(KYTheme.ink)
      Text("iOS 版没有安卓的悬浮球，也没有灵动岛控件：连播切后台不断播，暂停/切词用锁屏播放控件（锁屏或控制中心里的播放卡）。")
        .font(.system(size: 13)).foregroundColor(KYTheme.sub)
    }
  }

  var searchField: some View {
    HStack(spacing: 8) {
      Text("🔍")
      TextField("搜索单词 / 中文意思…", text: $search)
        .font(.system(size: 16)).foregroundColor(KYTheme.ink)
      if !search.isEmpty {
        Button("✕") { search = "" }.foregroundColor(KYTheme.sub)
      }
    }
    .padding(.horizontal, 16).padding(.vertical, 14)
    .background(KYTheme.card).cornerRadius(26)
    .overlay(RoundedRectangle(cornerRadius: 26).stroke(KYTheme.line, lineWidth: 1))
  }

  func breakpointRow(_ bp: (listKey: String, word: String)) -> some View {
    HStack(spacing: 12) {
      Text("连播断点：\(bp.word)").font(.system(size: 13)).foregroundColor(KYTheme.sub)
      Button("续播") {
        if let idx = displayed.firstIndex(where: { $0.word == bp.word }) {
          player.start(words: displayed, from: idx, listKey: listKey, rate: rate)
        } else if let row = data.ogdenByWord[bp.word.lowercased()] {
          player.start(words: data.ogden, from: row.id, listKey: "all", rate: rate)
        }
      }.font(.system(size: 14, weight: .semibold)).foregroundColor(KYTheme.teal)
      Button("从头连播") {
        player.start(words: displayed, from: 0, listKey: listKey, rate: rate)
      }.font(.system(size: 14)).foregroundColor(KYTheme.teal)
      Spacer()
    }
  }

  func wordCard(_ w: KYOgden) -> some View {
    let playingThis = player.currentWord == w.word && player.playing
    return HStack(alignment: .center, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          Text(w.word)
            .font(.system(size: 21, weight: .bold))
            .foregroundColor(playingThis ? KYTheme.teal : KYTheme.ink)
          if !w.phonetic.isEmpty {
            Text("/\(w.phonetic)/").font(.system(size: 14)).foregroundColor(KYTheme.sub)
          }
          if isLearned(w) {
            Text("✓ 已学").font(.system(size: 13, weight: .semibold))
              .foregroundColor(KYTheme.teal)
          }
          Text("\(w.id + 1)").font(.system(size: 11)).foregroundColor(KYTheme.sub.opacity(0.7))
        }
        if showZh {
          Text(w.zh).font(.system(size: 17, weight: .medium)).foregroundColor(KYTheme.orange)
          if !w.example.isEmpty {
            Text(w.example).font(.system(size: 15)).foregroundColor(KYTheme.sub)
            Text(w.exampleZh).font(.system(size: 14)).foregroundColor(KYTheme.sub)
          }
        }
      }
      Spacer(minLength: 4)
      // 播放圆钮：读单词+例句
      Button {
        let text = w.example.isEmpty ? w.word : "\(w.word). \(w.example)"
        KYSpeech.shared.speak(text, language: "en-US", rate: rate)
      } label: {
        Text("▶").font(.system(size: 22, weight: .bold)).foregroundColor(.white)
          .frame(width: 54, height: 54).background(KYTheme.teal).clipShape(Circle())
      }.buttonStyle(.plain)
    }
    .kyCard()
    .overlay(RoundedRectangle(cornerRadius: 22)
      .stroke(playingThis ? KYTheme.teal : Color.clear, lineWidth: 2))
    .onTapGesture {
      KYSpeech.shared.speak(w.word, language: "en-US", rate: rate)
    }
    .contextMenu {
      Button("从这里连播") {
        if let idx = displayed.firstIndex(where: { $0.id == w.id }) {
          player.start(words: displayed, from: idx, listKey: listKey, rate: rate)
        }
      }
      Button("读例句") { KYSpeech.shared.speak(w.example, language: "en-US", rate: 0.42) }
      Button("复制单词") { UIPasteboard.general.string = w.word }
    }
  }

  var playerBar: some View {
    HStack(spacing: 14) {
      Button("⏮") { player.previous() }
      Button(player.playing ? "⏸ 暂停" : "▶ 连播") {
        if player.playing { player.pause() }
        else if player.currentIndex >= 0 && !player.currentWord.isEmpty {
          player.resume()
        } else {
          player.start(words: displayed, from: 0, listKey: listKey, rate: rate)
        }
      }.font(.system(size: 16, weight: .bold)).foregroundColor(KYTheme.teal)
      Button("⏭") { player.next() }
      Button("⏹") { player.stop() }
      Spacer()
      Text(player.currentWord.isEmpty ? "四段连播：词→中文→例句→例句中文"
                                      : "正在播：\(player.currentWord)")
        .font(.system(size: 12)).foregroundColor(KYTheme.sub).lineLimit(1)
    }
    .padding(.horizontal, 16).padding(.vertical, 10)
    .background(KYTheme.card)
    .overlay(Rectangle().fill(KYTheme.line).frame(height: 1), alignment: .top)
  }
}

extension DateFormatter {
  static let kyDate: DateFormatter = {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f
  }()
}

// ---------- CLB 4 检查点 ----------
struct KYExamView: View {
  var onBack: () -> Void = {}
  @State private var state = KYExam.load()
  @State private var taking: Int? = nil
  @State private var msg = ""
  var epochDay: Int { KY.epochDay() }
  var body: some View {
    Group {
      if let cp = taking {
        KYExamTakeView(checkpoint: cp, state: $state) { taking = nil }
      } else {
        Form {
          Section {
            Button("‹ 返回学单词") { onBack() }.foregroundColor(KYTheme.blue)
          }
          Section("🎯 CLB 4 检查点（24 周计划，当前第 \(KYExam.weekOf(epochDay: epochDay)) 周）") {
            Toggle("练习模式（提前解锁）", isOn: $state.practiceMode)
              .onChange(of: state.practiceMode) { _ in KYExam.save(state) }
            Text("题库 v\(KYExam.bankVersion()) · 内置保底，线上版本更高才换。练习题为助手自编、非官方真题，band 为粗略估算。")
              .font(.caption).foregroundColor(.gray)
            Button("更新题库") { Task { msg = await KYExam.refreshBank() } }
            if !msg.isEmpty { Text(msg).font(.caption).foregroundColor(.orange) }
          }
          ForEach(1...6, id: \.self) { cp in
            let unlocked = KYExam.isUnlocked(cp, epochDay: epochDay) || state.practiceMode
            let bank = KYExam.checkpoints().first { ($0["id"] as? Int) == cp }
            let attempts = state.attempts[String(cp)] ?? []
            let best = attempts.filter { !$0.practice }
              .max { ($0.l + $0.r) < ($1.l + $1.r) }
            Section("检查点 \(cp) · 第 \(4 * cp) 周\(bank?["title"] as? String ?? "")") {
              if bank == nil {
                Text("题库未下发这一套（点上方更新题库；内置保底只有已下发套数）")
                  .font(.caption).foregroundColor(.gray)
              }
              if !unlocked {
                Text("未解锁：还差 \(KYExam.unlockDay(cp) - epochDay) 天（开练习模式可提前做）")
                  .font(.caption).foregroundColor(.orange)
              }
              if let best = best {
                Text("最佳正式成绩：听力 \(best.l)/\(best.lTotal) · 阅读 \(best.r)/\(best.rTotal)（\(best.date)）")
                  .font(.caption)
              }
              if !attempts.isEmpty {
                Text("历次记录 \(attempts.count) 次").font(.caption).foregroundColor(.gray)
                ForEach(Array(attempts.enumerated()), id: \.offset) { _, a in
                  Text("\(a.date) \(a.practice ? "练习" : "正式") 听\(a.l)/\(a.lTotal) 读\(a.r)/\(a.rTotal) 说\(a.spk)题")
                    .font(.caption2).foregroundColor(.gray)
                }
              }
              Button(unlocked && bank != nil ? "开始检查点 \(cp)" : "开始（未解锁/无题库）") {
                if unlocked && bank != nil { taking = cp }
              }.disabled(!unlocked || bank == nil)
            }
          }
        }
        .scrollContentBackground(.hidden)
        .background(KYTheme.bg)
        .tint(KYTheme.blue)
        .onAppear { state = KYExam.load() }
      }
    }
  }
}

final class KYRecorder: NSObject, ObservableObject, AVAudioRecorderDelegate {
  @Published var recording = false
  @Published var fileName = ""
  @Published var errorText = ""
  private var recorder: AVAudioRecorder?
  func stopIfRecording() {
    if recording { recorder?.stop(); recording = false }
  }
  func toggle(checkpoint: Int, question: Int) {
    if recording {
      recorder?.stop(); recording = false
      return
    }
    errorText = ""
    AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
      DispatchQueue.main.async {
        guard let self else { return }
        if granted { self.begin(checkpoint: checkpoint, question: question) }
        else { self.errorText = "麦克风未授权：到系统设置里允许「大明总部」麦克风后再录" }
      }
    }
  }
  private func begin(checkpoint: Int, question: Int) {
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(.playAndRecord, mode: .default)
      try session.setActive(true)
    } catch { errorText = "录音启动失败"; return }
    let name = "ky-clb4-cp\(checkpoint)-q\(question).m4a"
    let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent(name)
    let settings: [String: Any] = [AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                                   AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1]
    recorder = try? AVAudioRecorder(url: url, settings: settings)
    recorder?.delegate = self
    if recorder?.record() == true { recording = true; fileName = name }
    else { errorText = "录音启动失败，检查麦克风权限后再试" }
  }
}

struct KYExamTakeView: View {
  let checkpoint: Int
  @Binding var state: KYExamState
  var onBack: () -> Void
  @StateObject private var recorder = KYRecorder()
  @State private var listenAnswers: [String: Int] = [:]   // "段-题" -> 选项
  @State private var readAnswers: [Int: Int] = [:]
  @State private var writing = ""
  @State private var speakingDone: Set<Int> = []
  @State private var report = ""
  @State private var submitted = false

  var bank: [String: Any]? {
    KYExam.checkpoints().first { ($0["id"] as? Int) == checkpoint }
  }
  var sections: [String: Any] { bank?["sections"] as? [String: Any] ?? [:] }
  var listening: [String: Any] { sections["listening"] as? [String: Any] ?? [:] }
  var reading: [String: Any] { sections["reading"] as? [String: Any] ?? [:] }
  var writingSec: [String: Any] { sections["writing"] as? [String: Any] ?? [:] }
  var speaking: [String: Any] { sections["speaking"] as? [String: Any] ?? [:] }

  var body: some View {
    Form {
      Section {
        Button("‹ 返回检查点列表") { onBack() }
        Text(bank?["title"] as? String ?? "检查点 \(checkpoint)")
          .font(.system(size: 18, weight: .bold))
        if let scope = bank?["scope"] as? String {
          Text(scope).font(.caption).foregroundColor(.gray)
        }
      }
      // 听力
      Section("听力（机器朗读，可重播）") {
        if let intro = listening["intro"] as? String {
          Text(intro).font(.caption).foregroundColor(.gray)
        }
        let items = listening["items"] as? [[String: Any]] ?? []
        ForEach(Array(items.enumerated()), id: \.offset) { segIdx, seg in
          VStack(alignment: .leading, spacing: 8) {
            Button("🔊 播放第 \(segIdx + 1) 段") {
              KYSpeech.shared.speak(seg["script"] as? String ?? "", language: "en-US", rate: 0.42)
            }
            let qs = seg["questions"] as? [[String: Any]] ?? []
            ForEach(Array(qs.enumerated()), id: \.offset) { qIdx, q in
              Text(q["q"] as? String ?? "").font(.system(size: 15, weight: .semibold))
              let opts = q["options"] as? [String] ?? []
              ForEach(Array(opts.enumerated()), id: \.offset) { oIdx, opt in
                optionButton(label: opt, selected: listenAnswers["\(segIdx)-\(qIdx)"] == oIdx,
                             correct: submitted ? (oIdx == (q["answer"] as? Int ?? -1)) : nil) {
                  if !submitted { listenAnswers["\(segIdx)-\(qIdx)"] = oIdx }
                }
              }
            }
          }
        }
      }
      // 阅读
      Section("阅读") {
        if let t = reading["passageTitle"] as? String { Text(t).font(.headline) }
        if let p = reading["passage"] as? String {
          Text(p).font(.system(size: 14)).textSelection(.enabled)
        }
        let qs = reading["questions"] as? [[String: Any]] ?? []
        ForEach(Array(qs.enumerated()), id: \.offset) { qIdx, q in
          Text(q["q"] as? String ?? "").font(.system(size: 15, weight: .semibold))
          let opts = q["options"] as? [String] ?? ["True", "False"]
          ForEach(Array(opts.enumerated()), id: \.offset) { oIdx, opt in
            optionButton(label: opt, selected: readAnswers[qIdx] == oIdx,
                         correct: submitted ? (oIdx == (q["answer"] as? Int ?? -1)) : nil) {
              if !submitted { readAnswers[qIdx] = oIdx }
            }
          }
        }
      }
      // 写作
      Section("写作（草稿自动存本机）") {
        if let prompt = writingSec["prompt"] as? String { Text(prompt).font(.caption) }
        if let points = writingSec["points"] as? [String] {
          ForEach(points, id: \.self) { Text("· " + $0).font(.caption).foregroundColor(.gray) }
        }
        TextEditor(text: $writing).frame(minHeight: 120)
          .disabled(submitted)  // 交卷后改写作成绩单不会同步，锁住防对不上
          .onChange(of: writing) { v in
            state.drafts[String(checkpoint)] = v; KYExam.save(state)
          }
        Text("词数 \(writing.split(whereSeparator: { $0.isWhitespace }).count)（目标 \(writingSec["minWords"] as? Int ?? 80)-\(writingSec["maxWords"] as? Int ?? 100)）")
          .font(.caption).foregroundColor(.gray)
      }
      // 口语
      Section("口语（读题+可选录音自练，录音只存本机）") {
        if let intro = speaking["intro"] as? String {
          Text(intro).font(.caption).foregroundColor(.gray)
        }
        let qs = speaking["questions"] as? [[String: Any]] ?? []
        ForEach(Array(qs.enumerated()), id: \.offset) { qIdx, q in
          VStack(alignment: .leading, spacing: 6) {
            Text(q["q"] as? String ?? "")
            if let hint = q["hint"] as? String {
              Text(hint).font(.caption).foregroundColor(.gray)
            }
            HStack(spacing: 14) {
              Button("🔊 读题") { KYSpeech.shared.speak(q["q"] as? String ?? "", language: "en-US", rate: 0.42) }
              Button(recorder.recording ? "■ 停录" : "🎙 录音自练") {
                recorder.toggle(checkpoint: checkpoint, question: qIdx)
              }
              Toggle("已练", isOn: Binding(
                get: { speakingDone.contains(qIdx) },
                set: { v in if v { speakingDone.insert(qIdx) } else { speakingDone.remove(qIdx) } }))
                .fixedSize()
            }
          }
        }
        if !recorder.fileName.isEmpty {
          Text("录音文件：\(recorder.fileName)（本机 Documents）").font(.caption2).foregroundColor(.gray)
        }
        if !recorder.errorText.isEmpty {
          Text(recorder.errorText).font(.caption).foregroundColor(.orange)
        }
      }
      Section {
        if !submitted {
          Button("交卷（听/读自动判分）") { submit() }
            .font(.system(size: 16, weight: .bold))
        } else {
          Text(report).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
          Button("复制成绩单给助手批改") { UIPasteboard.general.string = report }
        }
      }
    }
    .scrollContentBackground(.hidden)
    .background(KYTheme.bg)
    .tint(KYTheme.blue)
    .onAppear {
      writing = state.drafts[String(checkpoint)] ?? ""
    }
    .onDisappear { recorder.stopIfRecording() }
  }
  func optionButton(label: String, selected: Bool, correct: Bool?,
                    _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack {
        Text(label).foregroundColor(.primary)
        Spacer()
        if let correct = correct, selected {
          Text(correct ? "✓" : "✗").foregroundColor(correct ? .green : .red)
        } else if selected {
          Text("●").foregroundColor(KYTheme.blue)
        }
      }
    }
  }
  func submit() {
    var lCorrect = 0, lTotal = 0
    let items = listening["items"] as? [[String: Any]] ?? []
    for (segIdx, seg) in items.enumerated() {
      let qs = seg["questions"] as? [[String: Any]] ?? []
      for (qIdx, q) in qs.enumerated() {
        lTotal += 1
        if listenAnswers["\(segIdx)-\(qIdx)"] == (q["answer"] as? Int ?? -1) { lCorrect += 1 }
      }
    }
    var rCorrect = 0
    let rqs = reading["questions"] as? [[String: Any]] ?? []
    for (qIdx, q) in rqs.enumerated() {
      if readAnswers[qIdx] == (q["answer"] as? Int ?? -1) { rCorrect += 1 }
    }
    let practice = state.practiceMode && !KYExam.isUnlocked(checkpoint, epochDay: KY.epochDay())
    let attempt = KYExamAttempt(date: KY.todayStr(), practice: practice,
                                l: lCorrect, lTotal: lTotal, r: rCorrect, rTotal: rqs.count,
                                spk: speakingDone.count)
    state.attempts[String(checkpoint), default: []].append(attempt)
    KYExam.save(state)
    submitted = true
    report = """
    【CLB 4 检查点成绩单】
    检查点：\(checkpoint)（第 \(4 * checkpoint) 周）
    模式：\(practice ? "练习（提前解锁）" : "正式")
    日期：\(KY.todayStr())
    听力：\(lCorrect)/\(lTotal)（band 估算 \(KYExam.fmtBand(KYExam.band(correct: lCorrect, total: lTotal)))）
    阅读：\(rCorrect)/\(rqs.count)（band 估算 \(KYExam.fmtBand(KYExam.band(correct: rCorrect, total: rqs.count)))）
    写作：\(writing)
    口语：已练 \(speakingDone.count) 题
    （练习题为助手自编、非官方真题；band 为粗略估算。请助手批改写作和口语并记入目标进度。）
    """
  }
}
