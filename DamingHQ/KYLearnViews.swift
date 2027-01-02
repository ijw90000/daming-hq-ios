import SwiftUI
import UIKit
import UserNotifications

// 学单词整套（对齐安卓 LearnActivity/LearnEngine）：首页顺序照安卓长图——
// 统计卡/继续学习/每日一句/每日提醒/CLB4卡/今日目标+日期条/未来7天/
// 稳固摇晃/分组每日量/彩色功能按钮/检查离线/OGDEN入口/词汇量测试。
// 翻卡 SRS、错题/星标、配对、拼写、听写、短语包、CLB4 检查点都在本页内切换。

struct KYLearnWord: Identifiable {
  var id: String { word }
  var word: String; var phonetic: String; var gloss: String; var example: String; var exampleZh: String
}

struct KYLearnView: View {
  @Binding var intent: String  // Ogden 页跳入目标：home/due/wrong/ogdentest
  var onOpenOgden: () -> Void
  @ObservedObject private var data = KYData.shared
  @State private var state = KYLearn.load()
  @State private var mode = "home"  // home/flash/test/pair/spell/dictation/phrases/exam
  @State private var queue: [KYLearnWord] = []
  @State private var queueGroup = "tier"
  @State private var qIndex = 0
  @State private var flipped = false
  @State private var sessionDone = 0; @State private var sessionGood = 0
  @State private var sessionVague = 0; @State private var sessionBad = 0
  @State private var offlineNote = ""
  @State private var testSource = "mixed"
  @State private var testCount = 10
  @AppStorage("ky-vocab-source") private var vocabSource = "mixed"

  func wordInfo(_ word: String) -> KYLearnWord {
    if let o = data.ogdenByWord[word.lowercased()] {
      return KYLearnWord(word: o.word, phonetic: o.phonetic, gloss: o.zh,
                         example: o.example, exampleZh: o.exampleZh)
    }
    let e = data.ecLookup(word)
    let fallback = data.enTop[word.lowercased()]?.joined(separator: "；") ?? ""
    return KYLearnWord(word: word, phonetic: e?.phonetic ?? "",
                       gloss: e?.shortGloss ?? fallback,
                       example: "", exampleZh: "")
  }
  func pool(group: String) -> [String] {
    switch group {
    case "site": return data.sitePool()
    case "ogden": return data.ogden.map { $0.word }
    case "star": return state.words.filter { $0.value.star }.map { $0.key }.sorted()
    case "wrong": return KYLearn.wrongWords(state: state)
    default: return data.tierPool()  // ECDICT 高频 tier 1-2（已缓存）
    }
  }
  /// 今日队列：到期优先（按到期日）+ 新词日期轮换补齐，每日量封顶；
  /// 星标/错题同样受每日量约束（到期在前），不再整池全上。
  func queueWords(group: String) -> [String] {
    let today = KY.todayStr()
    let all = pool(group: group)
    let due = all.filter { w in
      guard let s = state.words[w] else { return false }
      return !s.due.isEmpty && s.due <= today
    }.sorted { (state.words[$0]?.due ?? "") < (state.words[$1]?.due ?? "") }
    if group == "star" || group == "wrong" {
      let rest = all.filter { !due.contains($0) }
      return Array((due + rest).prefix(state.dailyGoal))
    }
    let fresh = all.filter { state.words[$0] == nil }
    var picked: [String] = Array(due.prefix(state.dailyGoal))
    if picked.count < state.dailyGoal && !fresh.isEmpty {
      let start = (KY.epochDay() * state.dailyGoal) % fresh.count
      let rotated = Array(fresh[start...]) + Array(fresh[..<start])
      picked.append(contentsOf: rotated.prefix(state.dailyGoal - picked.count))
    }
    return picked
  }
  func persist() { KYLearn.save(state) }
  var todayDone: Int { state.checkins[KY.todayStr()] ?? 0 }
  var dueCount: Int { KYLearn.dueWords(state: state).count }
  var wrongCount: Int { KYLearn.wrongWords(state: state).count }
  var starCount: Int { state.words.values.filter { $0.star }.count }
  func groupLabel(_ g: String) -> String {
    switch g {
    case "site": return "工地常用"
    case "ogden": return "Ogden 850 基础词"
    case "star": return "只学星标"
    case "wrong": return "错题本"
    case "due": return "复习到期"
    default: return "ECDICT 高频"
    }
  }

  var body: some View {
    Group {
      if mode == "flash" { flashView }
      else if mode == "test" {
        KYVocabTestView(data: data, state: $state, source: testSource,
                        initialCount: testCount) { mode = "home"; persist() }
      } else if mode == "pair" {
        KYPairGameView(words: Array(queueWords(group: state.group).prefix(8)).map { wordInfo($0) },
                       wrongWords: pool(group: "wrong").prefix(8).map { wordInfo($0) }) { mode = "home" }
      } else if mode == "spell" {
        KYSpellView(words: queueWords(group: state.group).map { wordInfo($0) }, dictation: false,
                    onGrade: { w, ok in grade(word: w, grade: ok ? 2 : 0) }) { mode = "home" }
      } else if mode == "dictation" {
        KYSpellView(words: queueWords(group: state.group).map { wordInfo($0) }, dictation: true,
                    onGrade: { w, ok in grade(word: w, grade: ok ? 2 : 0) }) { mode = "home" }
      } else if mode == "phrases" {
        KYPhrasesView { mode = "home" }
      } else if mode == "exam" {
        KYExamView { mode = "home" }
      } else { homeView }
    }
    .onAppear {
      state = KYLearn.load()
      // Ogden 页「今日复习/词汇测试/错题本」跳入：直接进对应模式，消费后清意图
      if intent != "home" {
        let target = intent
        intent = "home"
        if target == "due" { startFlash(words: Array(KYLearn.dueWords(state: state).prefix(state.dailyGoal)), group: "due") }
        else if target == "wrong" { startFlash(words: queueWords(group: "wrong"), group: "wrong") }
        else if target == "ogdentest" { testSource = "ogden"; testCount = 10; mode = "test" }
      }
    }
  }

  // ---------- 学单词首页（顺序照安卓） ----------
  var homeView: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        Text("📚 学单词").font(.system(size: 26, weight: .bold)).foregroundColor(KYTheme.ink)
        statsCard
        continueCard
        dailySentenceCard
        KYRemindCard(progressNote: "今日已完成 \(todayDone)/\(state.dailyGoal)。")
        clbCard
        todayGoalSection
        forecastCard
        retentionLine
        groupDailyRow
        KYColorBtn(title: "开始今日学习", color: KYTheme.green) {
          startFlash(words: queueWords(group: state.group), group: state.group)
        }
        HStack(spacing: 10) {
          KYColorBtn(title: "复习到期", color: KYTheme.blue) {
            startFlash(words: Array(KYLearn.dueWords(state: state).prefix(state.dailyGoal)), group: "due")
          }
          KYColorBtn(title: "错题本", color: KYTheme.red) {
            startFlash(words: queueWords(group: "wrong"), group: "wrong")
          }
        }
        HStack(spacing: 10) {
          KYColorBtn(title: "⭐ 只学星标", color: KYTheme.amber, fg: KYTheme.ink) {
            startFlash(words: queueWords(group: "star"), group: "star")
          }
          KYColorBtn(title: "🧩 配对游戏", color: KYTheme.purple) { mode = "pair" }
          KYColorBtn(title: "✍️ 拼写挑战", color: KYTheme.teal) { queueGroup = state.group; mode = "spell" }
        }
        HStack(spacing: 10) {
          KYColorBtn(title: "🎧 听写模式", color: KYTheme.teal) { queueGroup = state.group; mode = "dictation" }
          KYColorBtn(title: "🏗 工地短语包", color: KYTheme.amber, fg: KYTheme.ink) { mode = "phrases" }
        }
        KYSoftBtn(title: "检查 OGDEN 850 离线状态") {
          data.loadIfNeeded()
          offlineNote = data.offlineStatusText()
        }
        if !offlineNote.isEmpty {
          Text(offlineNote).font(.system(size: 13)).foregroundColor(KYTheme.sub)
        }
        KYColorBtn(title: "🦉 OGDEN 850（原版界面）", color: KYTheme.teal) { onOpenOgden() }
        vocabSection
        KYProductNavFooter()
      }.padding(16)
    }
  }

  var statsCard: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("累计已学 \(state.words.count) 词 · 连续学习 \(KYLearn.streakDays(state: state)) 天 · 今日已学 \(todayDone)/\(state.dailyGoal)")
      Text("到期复习 \(dueCount) 词 · 错题本 \(wrongCount) 词 · 星标 \(starCount) 词 · 连对 \(state.combo)（最佳 \(state.bestCombo)）")
    }
    .font(.system(size: 15)).foregroundColor(KYTheme.sub)
    .kyCard()
  }

  @ViewBuilder
  var continueCard: some View {
    let bp = KYPlayer.breakpoint()
    if !state.sessionWord.isEmpty || bp != nil {
      VStack(alignment: .leading, spacing: 8) {
        Text("▶ 继续学习").font(.system(size: 17, weight: .bold)).foregroundColor(KYTheme.blue)
        if !state.sessionWord.isEmpty {
          Text("上次学到：\(groupLabel(state.sessionGroup.isEmpty ? state.group : state.sessionGroup)) · \(state.sessionWord)（翻卡）")
            .font(.system(size: 14)).foregroundColor(KYTheme.sub)
        }
        if let bp = bp {
          let idx = data.ogdenByWord[bp.word.lowercased()]?.id
          Text("上次学到：\(bp.listKey == "all" ? "全部" : bp.listKey)\(idx.map { " · 第 \($0 + 1) 个词" } ?? "") \(bp.word)（850 连播）")
            .font(.system(size: 14)).foregroundColor(KYTheme.sub)
        }
        HStack(spacing: 10) {
          if !state.sessionWord.isEmpty {
            KYSoftBtn(title: "继续翻卡") { resumeFlash() }
          }
          if let bp = bp {
            KYSoftBtn(title: "续播 850") {
              // 按断点所在的组续播，不一律从全部词表播
              let list: [KYOgden]
              if bp.listKey.hasPrefix("grp:") {
                let sec = String(bp.listKey.dropFirst(4))
                list = data.ogden.filter { $0.section == sec }
              } else { list = data.ogden }
              if let idx = list.firstIndex(where: { $0.word == bp.word }) {
                KYPlayer.shared.start(words: list, from: idx,
                                      listKey: bp.listKey, rate: 0.45)
              } else if let row = data.ogdenByWord[bp.word.lowercased()] {
                KYPlayer.shared.start(words: data.ogden, from: row.id,
                                      listKey: "all", rate: 0.45)
              }
              onOpenOgden()
            }
          }
        }
      }.kyCard()
    }
  }

  @ViewBuilder
  var dailySentenceCard: some View {
    if let d = data.phrases.isEmpty ? nil : data.phrases[KY.epochDay() % data.phrases.count] {
      VStack(alignment: .leading, spacing: 8) {
        Text("🌟 每日一句 · 工地场景").font(.system(size: 17, weight: .semibold))
        Text(d.en).font(.system(size: 20, weight: .medium)).foregroundColor(KYTheme.ink)
        Text("\(d.zh)（\(d.scene)）").font(.system(size: 15)).foregroundColor(KYTheme.sub)
        HStack(spacing: 10) {
          KYSoftBtn(title: "🔊 听一句") {
            KYSpeech.shared.speak(d.en, language: "en-US", rate: 0.42)
          }
          KYSoftBtn(title: "🏗 打开短语包") { mode = "phrases" }
        }
      }.kyCard()
    }
  }

  var clbCard: some View {
    let today = KY.epochDay()
    let week = KYExam.weekOf(epochDay: today)
    let next = (1...6).first { !KYExam.isUnlocked($0, epochDay: today) }
    return Button { mode = "exam" } label: {
      VStack(alignment: .leading, spacing: 6) {
        Text("🎯 CLB 4 检查点").font(.system(size: 18, weight: .bold)).foregroundColor(KYTheme.ink)
        Text("计划第 \(week) 周（共 24 周）\(next.map { " · 下一个检查点 \($0)：\(KYExam.unlockDay($0) - today) 天后解锁" } ?? " · 6 个检查点已全部解锁")")
          .font(.system(size: 14)).foregroundColor(KYTheme.sub)
        ForEach(1...6, id: \.self) { cp in
          HStack(spacing: 8) {
            Text("检查点 \(cp)（第 \(4 * cp) 周）").foregroundColor(KYTheme.ink)
            if KYExam.isUnlocked(cp, epochDay: today) {
              Text("🟢 可考").foregroundColor(KYTheme.green)
            } else {
              Text("🔒 \(Self.epochDayStr(KYExam.unlockDay(cp))) 解锁")
                .foregroundColor(KYTheme.sub)
            }
          }.font(.system(size: 14))
        }
        Text("点这张卡进检查点页：听力/阅读自动判分，写作/口语导出成绩单发给助手批改。练习题为助手自编、非官方真题。")
          .font(.system(size: 13)).foregroundColor(KYTheme.sub)
      }
      .kyCard()
    }.buttonStyle(.plain)
  }
  static func epochDayStr(_ day: Int) -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd"
    f.timeZone = TimeZone(secondsFromGMT: 0)
    return f.string(from: Date(timeIntervalSince1970: Double(day) * 86400))
  }

  var todayGoalSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("今日目标 \(todayDone)/\(state.dailyGoal)")
        .font(.system(size: 17, weight: .semibold)).foregroundColor(KYTheme.ink)
      ProgressView(value: Double(min(todayDone, state.dailyGoal)),
                   total: Double(max(state.dailyGoal, 1)))
        .tint(KYTheme.blue)
      // 日期条：最近 14 天，打卡日绿底、今天蓝圈
      HStack(spacing: 4) {
        ForEach((0..<14).reversed(), id: \.self) { i in
          let date = Calendar.current.date(byAdding: .day, value: -i, to: Date()) ?? Date()
          let dayStr = KY.todayStr(date)
          let done = (state.checkins[dayStr] ?? 0) > 0
          Text("\(Calendar.current.component(.day, from: date))")
            .font(.system(size: 13, weight: i == 0 ? .bold : .regular))
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .background(done ? KYTheme.green : KYTheme.card)
            .foregroundColor(done ? .white : KYTheme.sub)
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8)
              .stroke(i == 0 ? KYTheme.blue : KYTheme.line, lineWidth: i == 0 ? 1.6 : 1))
        }
      }
    }
  }

  var forecastCard: some View {
    let forecast = KYLearn.forecastDue(state: state)
    let maxVal = max(forecast.max() ?? 0, 1)
    let weekdayNames = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
    return VStack(alignment: .leading, spacing: 6) {
      Text("未来 7 天复习量").font(.system(size: 15, weight: .semibold))
      ForEach(0..<7, id: \.self) { i in
        let date = Calendar.current.date(byAdding: .day, value: i, to: Date()) ?? Date()
        let label = i == 0 ? "今天"
          : String(format: "%02d-%02d %@",
                   Calendar.current.component(.month, from: date),
                   Calendar.current.component(.day, from: date),
                   weekdayNames[Calendar.current.component(.weekday, from: date)])
        HStack(spacing: 8) {
          Text(label).font(.system(size: 13)).foregroundColor(KYTheme.sub)
            .frame(width: 92, alignment: .leading)
          Text("\(forecast[i])").font(.system(size: 13, weight: .semibold))
            .frame(width: 34, alignment: .leading)
          if forecast[i] > 0 {
            RoundedRectangle(cornerRadius: 3)
              .fill(KYTheme.sub)
              .frame(width: max(6, 150 * CGFloat(forecast[i]) / CGFloat(maxVal)), height: 14)
          }
          Spacer(minLength: 0)
        }
      }
      Text("今天一格含全部逾期词。").font(.system(size: 12)).foregroundColor(KYTheme.sub)
    }.kyCard()
  }

  var retentionLine: some View {
    let ret = KYLearn.retention(state: state)
    return VStack(alignment: .leading, spacing: 3) {
      Text("已学 \(ret.total) 词 · 稳固（等级≥4）\(ret.stable) 词（\(ret.pct)%）· 摇晃中 \(ret.shaky) 词")
        .font(.system(size: 15)).foregroundColor(KYTheme.ink)
      Text("口径：等级 ≥4 视为稳固，其余已学词为摇晃中 · 词汇量最佳估算 \(state.vocabBest) · Ogden 专项最佳 \(state.ogdenTestBest)")
        .font(.system(size: 12)).foregroundColor(KYTheme.sub)
    }
  }

  var groupDailyRow: some View {
    HStack(spacing: 10) {
      Text("分组").font(.system(size: 14)).foregroundColor(KYTheme.sub)
      Menu {
        ForEach(Array([("tier", "ECDICT 高频"), ("site", "工地常用"), ("ogden", "Ogden 850 基础词"),
                 ("star", "⭐ 只学星标"), ("wrong", "错题本")].enumerated()), id: \.offset) { _, g in
          Button {
            state.group = g.0; persist()
          } label: {
            if state.group == g.0 { Label(g.1, systemImage: "checkmark") } else { Text(g.1) }
          }
        }
      } label: {
        HStack(spacing: 4) {
          Text(groupLabel(state.group)).font(.system(size: 16)).foregroundColor(KYTheme.ink)
          Text("▾").font(.system(size: 11)).foregroundColor(KYTheme.sub)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(KYTheme.card).cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(KYTheme.line, lineWidth: 1))
      }
      Spacer()
      Menu {
        ForEach([10, 20, 30, 50], id: \.self) { n in
          Button {
            state.dailyGoal = n; persist()
          } label: {
            if state.dailyGoal == n { Label("每天 \(n) 个", systemImage: "checkmark") }
            else { Text("每天 \(n) 个") }
          }
        }
      } label: {
        HStack(spacing: 4) {
          Text("每天 \(state.dailyGoal) 个").font(.system(size: 16)).foregroundColor(KYTheme.ink)
          Text("▾").font(.system(size: 11)).foregroundColor(KYTheme.sub)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(KYTheme.card).cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(KYTheme.line, lineWidth: 1))
      }
    }
  }

  var vocabSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("词汇量测试").font(.system(size: 17, weight: .semibold)).foregroundColor(KYTheme.ink)
      HStack(spacing: 10) {
        Text("词源").font(.system(size: 14)).foregroundColor(KYTheme.sub)
        Menu {
          ForEach(Array([("mixed", "综合测试"), ("ogden", "Ogden 850"),
                   ("site", "工地常用"), ("tier", "ECDICT 高频")].enumerated()), id: \.offset) { _, s in
            Button { vocabSource = s.0 } label: {
              if vocabSource == s.0 { Label(s.1, systemImage: "checkmark") } else { Text(s.1) }
            }
          }
        } label: {
          HStack(spacing: 4) {
            Text(vocabSourceLabel(vocabSource)).font(.system(size: 16)).foregroundColor(KYTheme.ink)
            Text("▾").font(.system(size: 11)).foregroundColor(KYTheme.sub)
          }
          .padding(.horizontal, 12).padding(.vertical, 12)
          .background(KYTheme.card).cornerRadius(14)
          .overlay(RoundedRectangle(cornerRadius: 14).stroke(KYTheme.line, lineWidth: 1))
        }
        KYSoftBtn(title: "测 10 题") { testSource = vocabSource; testCount = 10; mode = "test" }
        KYSoftBtn(title: "测 20 题") { testSource = vocabSource; testCount = 20; mode = "test" }
      }
    }
  }
  func vocabSourceLabel(_ s: String) -> String {
    switch s {
    case "ogden": return "Ogden 850"
    case "site": return "工地常用"
    case "tier": return "ECDICT 高频"
    default: return "综合测试"
    }
  }

  // ---------- 翻卡 ----------
  func startFlash(words: [String], group: String) {
    queue = words.map { wordInfo($0) }
    queueGroup = group
    qIndex = 0; flipped = false
    sessionDone = 0; sessionGood = 0; sessionVague = 0; sessionBad = 0
    mode = "flash"
  }
  func resumeFlash() {
    let group = state.sessionGroup.isEmpty ? state.group : state.sessionGroup
    var words = queueWords(group: group)
    if !words.contains(state.sessionWord) { words.insert(state.sessionWord, at: 0) }
    startFlash(words: words, group: group)
    if let idx = queue.firstIndex(where: { $0.word == state.sessionWord }) { qIndex = idx }
  }
  func grade(word: String, grade: Int) {
    KYLearn.applyGrade(state: &state, word: word, grade: grade)
    state.sessionGroup = queueGroup  // 继续学习断点存分组
    persist()
  }

  var flashView: some View {
    VStack(spacing: 14) {
      HStack {
        Button("‹ 返回") { mode = "home" }.foregroundColor(KYTheme.blue)
        Spacer()
        Text("\(groupLabel(queueGroup)) · \(min(qIndex + 1, queue.count))/\(queue.count) · 连对 \(state.combo)")
          .font(.system(size: 13)).foregroundColor(KYTheme.sub)
      }.padding(.horizontal, 16).padding(.top, 10)
      if queue.isEmpty {
        VStack(spacing: 10) {
          Text("这个分组暂时没有词（星标/错题为空、今天没有到期词，或词典加载中）")
            .foregroundColor(KYTheme.sub).multilineTextAlignment(.center)
          KYSoftBtn(title: "回学单词首页") { mode = "home" }.frame(maxWidth: 220)
        }.padding(20).frame(maxHeight: .infinity)
      } else if qIndex >= queue.count {
        VStack(spacing: 12) {
          Text("本轮完成 🎉").font(.system(size: 24, weight: .bold)).foregroundColor(KYTheme.ink)
          Text("认识 \(sessionGood) · 模糊 \(sessionVague) · 不认识 \(sessionBad)")
            .foregroundColor(KYTheme.sub)
          KYColorBtn(title: "回学单词首页") { mode = "home" }.frame(maxWidth: 240)
        }.frame(maxHeight: .infinity)
      } else {
        let w = queue[qIndex]
        let starred = state.words[w.word]?.star ?? false
        ScrollView {
          VStack(spacing: 12) {
            HStack {
              Spacer()
              Button(starred ? "⭐" : "☆") {
                var s = state.words[w.word] ?? KYWordState()
                s.star.toggle(); state.words[w.word] = s; persist()
              }.font(.system(size: 26))
            }
            Text(w.word).font(.system(size: 40, weight: .bold)).foregroundColor(KYTheme.ink)
            if !w.phonetic.isEmpty {
              Text("/\(w.phonetic)/").foregroundColor(KYTheme.sub)
            }
            HStack(spacing: 10) {
              KYSoftBtn(title: "🔊 读单词") { KYSpeech.shared.speak(w.word, language: "en-US") }
              if !w.example.isEmpty {
                KYSoftBtn(title: "🔊 读例句") {
                  KYSpeech.shared.speak(w.example, language: "en-US", rate: 0.42)
                }
              }
            }
            if flipped {
              Divider().background(KYTheme.line)
              Text(w.gloss).font(.system(size: 22, weight: .semibold)).foregroundColor(KYTheme.ink)
              if !w.example.isEmpty {
                Text(w.example).foregroundColor(KYTheme.ink.opacity(0.85))
                Text(w.exampleZh).font(.system(size: 14)).foregroundColor(KYTheme.sub)
              }
            } else {
              KYSoftBtn(title: "翻卡看释义") { flipped = true }
            }
          }.kyCard(padding: 20)
        }.padding(.horizontal, 16)
        HStack(spacing: 12) {
          gradeButton("不认识", KYTheme.red) { submitGrade(0) }
          gradeButton("模糊", KYTheme.orange) { submitGrade(1) }
          gradeButton("认识", KYTheme.green) { submitGrade(2) }
        }.padding(.horizontal, 16).padding(.bottom, 14)
      }
    }
  }
  func gradeButton(_ label: String, _ color: Color, _ action: @escaping () -> Void) -> some View {
    Button(label, action: action)
      .frame(maxWidth: .infinity).padding(.vertical, 15)
      .background(color).foregroundColor(.white).cornerRadius(16)
      .font(.system(size: 17, weight: .bold)).buttonStyle(.plain)
  }
  func submitGrade(_ g: Int) {
    guard qIndex < queue.count else { return }
    grade(word: queue[qIndex].word, grade: g)
    sessionDone += 1
    if g == 2 { sessionGood += 1 } else if g == 1 { sessionVague += 1 } else { sessionBad += 1 }
    qIndex += 1; flipped = false
    // 断点指向下一个未学的词（本轮学完则清空），继续学习不重复刚判分的词
    state.sessionWord = qIndex < queue.count ? queue[qIndex].word : ""
    persist()
  }
}

// ---------- 每日学习提醒卡（学单词首页内嵌，照安卓位置；
// 改开关/时间自动重排 + 权限被拒明示引导，已修逻辑勿回退） ----------
struct KYRemindCard: View {
  let progressNote: String
  @AppStorage("ky-remind-am-on") private var amOn = true
  @AppStorage("ky-remind-pm-on") private var pmOn = true
  @AppStorage("ky-remind-am-h") private var amH = 6
  @AppStorage("ky-remind-am-m") private var amM = 40
  @AppStorage("ky-remind-pm-h") private var pmH = 19
  @AppStorage("ky-remind-pm-m") private var pmM = 30
  @State private var msg = ""
  @State private var authStatus: UNAuthorizationStatus? = nil  // nil=检查中
  @Environment(\.scenePhase) private var scenePhase
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("⏰ 每日学习提醒").font(.system(size: 18, weight: .bold)).foregroundColor(KYTheme.ink)
      Text("到点由 App 发通知提醒（本地闹钟，不用联网）")
        .font(.system(size: 14)).foregroundColor(KYTheme.sub)
      remindRow(icon: "🌅", label: "早提醒 · 背词", isOn: $amOn,
                time: timeBinding(h: $amH, m: $amM))
      remindRow(icon: "🌙", label: "晚提醒 · 主课", isOn: $pmOn,
                time: timeBinding(h: $pmH, m: $pmM))
      // 通知权限状态明示：被拒时提醒根本弹不出来，必须让主人看得见、能去开
      if amOn || pmOn {
        if authStatus == nil {
          Text("正在检查通知权限…").font(.system(size: 13)).foregroundColor(KYTheme.sub)
        } else if authStatus == .denied {
          Text("⚠️ 通知权限被拒绝，早晚提醒都不会弹出。去系统设置里把「大明总部」的通知打开，回来会自动重排。")
            .font(.system(size: 13)).foregroundColor(KYTheme.red)
          KYSoftBtn(title: "去系统设置开启通知") {
            if let u = URL(string: UIApplication.openSettingsURLString) {
              UIApplication.shared.open(u)
            }
          }
        } else if authStatus == .notDetermined {
          Text("通知还没授权：点下面「申请通知权限」弹窗里选允许，提醒才能弹出。")
            .font(.system(size: 13)).foregroundColor(KYTheme.orange)
          KYSoftBtn(title: "申请通知权限") { reschedule(showMsg: true) }
        } else {
          Text("通知权限：已开启 ✓ 改开关或改时间会自动重排，不用再点保存。")
            .font(.system(size: 13)).foregroundColor(KYTheme.sub)
        }
      }
      KYSoftBtn(title: "保存并重排提醒") { reschedule(showMsg: true) }
      if !msg.isEmpty { Text(msg).font(.system(size: 13)).foregroundColor(KYTheme.orange) }
      Text("默认早 06:40 背词、晚 19:30 主课，与安卓一致。晚提醒按星期几分别排，主题随触发日轮换。iOS 提醒走系统本地通知，不需要安卓那套自启动/电池设置，通知权限开着即可。")
        .font(.system(size: 12)).foregroundColor(KYTheme.sub)
    }
    .kyCard()
    // 改开关/改时间即自动重排（与界面文案一致，不再等点保存）
    .onChange(of: amOn) { _ in reschedule(showMsg: true) }
    .onChange(of: pmOn) { _ in reschedule(showMsg: true) }
    .onChange(of: amH) { _ in reschedule(showMsg: true) }
    .onChange(of: amM) { _ in reschedule(showMsg: true) }
    .onChange(of: pmH) { _ in reschedule(showMsg: true) }
    .onChange(of: pmM) { _ in reschedule(showMsg: true) }
    .onAppear { refreshAuthAndMaybeReschedule() }
    // 从系统设置授权回来（App 回前台）时刷新状态并补排
    .onChange(of: scenePhase) { phase in
      if phase == .active { refreshAuthAndMaybeReschedule() }
    }
  }
  func remindRow(icon: String, label: String, isOn: Binding<Bool>,
                 time: Binding<Date>) -> some View {
    HStack(spacing: 10) {
      Text("\(icon) \(label)").font(.system(size: 16)).foregroundColor(KYTheme.ink)
      Spacer()
      if isOn.wrappedValue {
        DatePicker("", selection: time, displayedComponents: .hourAndMinute)
          .labelsHidden()
          .padding(.horizontal, 8).padding(.vertical, 4)
          .background(KYTheme.soft).cornerRadius(14)
      }
      Toggle("", isOn: isOn).labelsHidden().tint(KYTheme.blue)
    }
  }
  func refreshAuthAndMaybeReschedule() {
    KYReminders.currentStatus { status in
      authStatus = status
      // 已授权才静默重排：把旧版单条晚提醒迁到按星期 7 条、刷新进度文案；
      // 未决定/被拒不在进页面时弹窗或假装排上，只靠上面状态行明示。
      if (status == .authorized || status == .provisional || status == .ephemeral) && (amOn || pmOn) {
        reschedule(showMsg: false)
      }
    }
  }
  func reschedule(showMsg: Bool) {
    KYReminders.schedule(morningOn: amOn, morningH: amH, morningM: amM,
                         eveningOn: pmOn, eveningH: pmH, eveningM: pmM,
                         progressNote: progressNote) { status in
      authStatus = status
      guard showMsg else { return }
      if !amOn && !pmOn {
        msg = "早晚提醒都已关闭，已取消已排的通知。"
      } else if status == .denied {
        msg = "⚠️ 没排上：通知权限被拒绝。去系统设置开启「大明总部」通知后回来会自动重排。"
      } else {
        let am = amOn ? "早 \(amH):\(String(format: "%02d", amM))" : "早关"
        let pm = pmOn ? "晚 \(pmH):\(String(format: "%02d", pmM))（按星期轮换主题）" : "晚关"
        msg = "已重排：\(am) / \(pm)。"
      }
    }
  }
  func timeBinding(h: Binding<Int>, m: Binding<Int>) -> Binding<Date> {
    Binding(get: {
      Calendar.current.date(bySettingHour: h.wrappedValue, minute: m.wrappedValue, second: 0, of: Date()) ?? Date()
    }, set: { d in
      h.wrappedValue = Calendar.current.component(.hour, from: d)
      m.wrappedValue = Calendar.current.component(.minute, from: d)
    })
  }
}

// ---------- 词汇量测试（词源可选：综合/Ogden/工地常用/ECDICT高频） ----------
struct KYVocabTestView: View {
  @ObservedObject var data: KYData
  @Binding var state: KYLearnState
  let source: String  // mixed/ogden/site/tier
  let initialCount: Int
  var onBack: () -> Void
  struct Q: Identifiable { var id: Int; var word: String; var tier: Int
    var enToZh: Bool; var options: [String]; var answer: Int }
  @State private var questions: [Q] = []
  @State private var idx = 0; @State private var picked: Int? = nil
  @State private var correctByTier: [Int: (Int, Int)] = [:]
  @State private var wrongWords: [String] = []
  @State private var finished = false; @State private var estimate = 0
  @State private var count = 10; @State private var started = false
  @State private var retryMode = false
  @State private var autoStarted = false

  var sourceLabel: String {
    switch source {
    case "ogden": return "Ogden 850 专项测试"
    case "site": return "工地常用词汇测试"
    case "tier": return "ECDICT 高频词汇测试"
    default: return "词汇量测试（综合）"
    }
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          Button("‹ 返回") { onBack() }.foregroundColor(KYTheme.blue)
          Spacer()
          Text(sourceLabel).font(.system(size: 16, weight: .bold)).foregroundColor(KYTheme.ink)
        }
        if !started {
          VStack(alignment: .leading, spacing: 12) {
            Picker("题数", selection: $count) { Text("10 题").tag(10); Text("20 题").tag(20) }
              .pickerStyle(.segmented)
            Text("英选中/中选英交替，按频段分层抽题估算词汇量。答错的词进错题本。")
              .font(.system(size: 13)).foregroundColor(KYTheme.sub)
            KYColorBtn(title: "开始") { start() }
          }.kyCard()
        } else if finished {
          VStack(alignment: .leading, spacing: 12) {
            let totalCorrect = correctByTier.values.reduce(0) { $0 + $1.0 }
            Text("答对 \(totalCorrect)/\(questions.count)\(retryMode ? "（错题重考）" : "")")
              .font(.system(size: 17, weight: .semibold))
            Text(source == "ogden"
                 ? "Ogden 掌握估算 \(estimate) 词（最佳 \(state.ogdenTestBest)）"
                 : "词汇量估算约 \(estimate) 词（最佳 \(state.vocabBest)）")
              .font(.system(size: 18, weight: .bold)).foregroundColor(KYTheme.blue)
            if retryMode {
              Text("重考只练错词，不改上面的估算与最佳纪录。")
                .font(.system(size: 13)).foregroundColor(KYTheme.sub)
            }
            if !wrongWords.isEmpty {
              Text("错词：\(wrongWords.joined(separator: "、"))")
                .font(.system(size: 13)).foregroundColor(KYTheme.sub)
              KYSoftBtn(title: "错题重考（第二阶段）") { startRetry() }
            }
            KYSoftBtn(title: "再测一次") { started = false; finished = false }
          }.kyCard()
        } else if questions.isEmpty {
          VStack(alignment: .leading, spacing: 12) {
            Text("题还没出出来：词典可能还在加载，稍等几秒再开始。")
              .foregroundColor(KYTheme.sub)
            KYColorBtn(title: "重新开始") { start() }
          }.kyCard()
        } else if idx < questions.count {
          let q = questions[idx]
          VStack(alignment: .leading, spacing: 12) {
            Text("第 \(idx + 1)/\(questions.count) 题\(retryMode ? "（错题重考）" : "")")
              .font(.system(size: 13)).foregroundColor(KYTheme.sub)
            Text(q.enToZh ? q.word : glossOf(q.word))
              .font(.system(size: 28, weight: .bold)).foregroundColor(KYTheme.ink)
            ForEach(Array(q.options.enumerated()), id: \.offset) { i, opt in
              Button {
                if picked != nil { return }
                picked = i
                let ok = i == q.answer
                var cur = correctByTier[q.tier] ?? (0, 0)
                cur.1 += 1; if ok { cur.0 += 1 } else if !wrongWords.contains(q.word) { wrongWords.append(q.word) }
                correctByTier[q.tier] = cur
                // 答错进错题本
                if !ok {
                  var s = state.words[q.word] ?? KYWordState()
                  s.wt += 1; s.streak = 0; state.words[q.word] = s
                  KYLearn.save(state)
                }
              } label: {
                HStack {
                  Text(opt).foregroundColor(KYTheme.ink)
                    .multilineTextAlignment(.leading)
                  Spacer()
                  if let p = picked {
                    if i == q.answer { Text("✓").foregroundColor(KYTheme.green).font(.system(size: 18, weight: .bold)) }
                    else if i == p { Text("✗").foregroundColor(KYTheme.red).font(.system(size: 18, weight: .bold)) }
                  }
                }
                .padding(.horizontal, 14).padding(.vertical, 13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(picked != nil && i == q.answer ? KYTheme.green.opacity(0.15)
                            : (picked == i ? KYTheme.red.opacity(0.12) : KYTheme.soft))
                .cornerRadius(14)
              }.buttonStyle(.plain)
            }
            if picked != nil {
              KYColorBtn(title: idx + 1 >= questions.count ? "看结果" : "下一题") {
                picked = nil
                if idx + 1 >= questions.count { finish() } else { idx += 1 }
              }
            }
          }.kyCard()
        }
      }.padding(16)
    }
    .onAppear {
      // 首页点「测 10/20 题」直接开测，不再多一层确认页
      if !autoStarted {
        autoStarted = true
        count = initialCount
        start()
      }
    }
  }
  func glossOf(_ word: String) -> String {
    if let o = data.ogdenByWord[word.lowercased()] { return o.zh }
    return data.ecLookup(word)?.shortGloss ?? word
  }
  func poolByTier() -> [Int: [String]] {
    var out: [Int: [String]] = [:]
    switch source {
    case "ogden":
      out[1] = data.ogden.map { $0.word }
    case "site":
      out[1] = data.sitePool()
    case "tier":
      for (w, t) in data.tiers where t <= 2 && data.ec[w] != nil {
        out[t, default: []].append(w)
      }
    default:
      for (w, t) in data.tiers where data.ec[w] != nil {
        out[min(max(t, 1), 5), default: []].append(w)
      }
    }
    return out
  }
  func start() {
    retryMode = false
    questions = build(words: nil)
    idx = 0; picked = nil; correctByTier = [:]; wrongWords = []; finished = false; started = true
  }
  func startRetry() {
    retryMode = true
    questions = build(words: wrongWords)
    idx = 0; picked = nil; correctByTier = [:]; wrongWords = []; finished = false
  }
  func build(words: [String]?) -> [Q] {
    let pool = poolByTier()
    var pickedWords: [(String, Int)] = []
    if let words = words {
      pickedWords = words.map { ($0, data.tierOf($0)) }
    } else {
      // 各频段均匀分配，余数从低频段起补（综合 5 段与安卓一致）
      let tiers = pool.keys.sorted()
      var quotas: [Int: Int] = [:]
      for t in tiers { quotas[t] = tiers.isEmpty ? 0 : count / tiers.count }
      var rem = tiers.isEmpty ? 0 : count % tiers.count
      for t in tiers where rem > 0 { quotas[t, default: 0] += 1; rem -= 1 }
      for t in tiers {
        pickedWords.append(contentsOf: (pool[t] ?? []).shuffled().prefix(quotas[t] ?? 0).map { ($0, t) })
      }
      pickedWords.shuffle()
    }
    return pickedWords.enumerated().map { i, pair in
      let (word, tier) = pair
      let enToZh = i % 2 == 0
      let answerText = enToZh ? glossOf(word) : word
      var distractors: [String] = []
      // 随机抽样不全表 shuffle（频段池几万词，每题全洗太慢）；
      // 干扰项文本不能与正确答案相同，否则两个一模一样的选项只有一个算对
      let sameTier = pool[tier] ?? []
      var tries = 0
      while distractors.count < 3, tries < 60, !sameTier.isEmpty {
        tries += 1
        let cand = sameTier[Int.random(in: 0..<sameTier.count)]
        if cand == word { continue }
        let text = enToZh ? glossOf(cand) : cand
        if !text.isEmpty && text != answerText && !distractors.contains(text) {
          distractors.append(text)
        }
      }
      tries = 0
      while distractors.count < 3, tries < 60, !data.ogden.isEmpty {
        tries += 1
        let cand = data.ogden[Int.random(in: 0..<data.ogden.count)]
        let text = enToZh ? cand.zh : cand.word
        if cand.word != word && text != answerText && !distractors.contains(text) {
          distractors.append(text)
        }
      }
      var options = distractors + [answerText]
      options.shuffle()
      return Q(id: i, word: word, tier: tier, enToZh: enToZh,
               options: options, answer: options.firstIndex(of: answerText) ?? 0)
    }
  }
  func finish() {
    finished = true
    if retryMode { return }  // 重考保留原估算，不再写死 0
    let pool = poolByTier()
    var est = 0.0
    for (tier, words) in pool {
      let (correct, total) = correctByTier[tier] ?? (0, 0)
      if total > 0 { est += Double(words.count) * Double(correct) / Double(total) }
    }
    estimate = Int(est.rounded())
    if source == "ogden" { state.ogdenTestBest = max(state.ogdenTestBest, estimate) }
    else if source == "mixed" { state.vocabBest = max(state.vocabBest, estimate) }
    KYLearn.save(state)
  }
}

// ---------- 配对游戏 ----------
struct KYPairGameView: View {
  let words: [KYLearnWord]
  let wrongWords: [KYLearnWord]
  var onBack: () -> Void
  @State private var useWrong = false
  @State private var left: [KYLearnWord] = []
  @State private var right: [KYLearnWord] = []
  @State private var selLeft: String?; @State private var selRight: String?
  @State private var matched: Set<String> = []
  @State private var startAt = Date(); @State private var elapsed = 0
  @State private var timerOn = false
  let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
  var active: [KYLearnWord] { useWrong && !wrongWords.isEmpty ? wrongWords : words }
  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Button("‹ 返回") { onBack() }.foregroundColor(KYTheme.blue)
        Spacer()
        Picker("", selection: $useWrong) {
          Text("当前分组").tag(false); Text("错题本").tag(true)
        }.pickerStyle(.segmented).frame(width: 180)
        Text("\(elapsed)s").font(.system(size: 13)).foregroundColor(KYTheme.sub)
      }.padding(.horizontal, 16).padding(.top, 10)
      if active.isEmpty {
        VStack(spacing: 10) {
          Text(useWrong ? "错题本为空，先去翻卡/测试攒错题" : "词池为空，词典加载中")
            .foregroundColor(KYTheme.sub)
          KYSoftBtn(title: "回学单词首页") { onBack() }.frame(maxWidth: 220)
        }.padding(20).frame(maxHeight: .infinity)
      } else if !left.isEmpty && matched.count >= left.count {
        VStack(spacing: 12) {
          Text("配对完成 🎉 用时 \(elapsed) 秒")
            .font(.system(size: 20, weight: .bold)).foregroundColor(KYTheme.ink)
          Text("配对不影响 SRS 进度").font(.system(size: 13)).foregroundColor(KYTheme.sub)
          KYColorBtn(title: "再来一局", color: KYTheme.purple) { restart() }
            .frame(maxWidth: 220)
        }.frame(maxHeight: .infinity)
      } else {
        ScrollView {
          HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 8) {
              ForEach(left) { w in pairButton(w.word, selected: selLeft == w.word,
                                              done: matched.contains(w.word)) { tapLeft(w.word) } }
            }
            VStack(spacing: 8) {
              ForEach(right) { w in pairButton(w.gloss, selected: selRight == w.word,
                                               done: matched.contains(w.word)) { tapRight(w.word) } }
            }
          }.padding(.horizontal, 16)
        }
      }
    }
    .onAppear { restart() }
    .onChange(of: useWrong) { _ in restart() }
    .onReceive(timer) { _ in if timerOn { elapsed = Int(Date().timeIntervalSince(startAt)) } }
  }
  func pairButton(_ label: String, selected: Bool, done: Bool, _ action: @escaping () -> Void) -> some View {
    Button(label, action: action)
      .frame(maxWidth: .infinity).padding(.vertical, 13).padding(.horizontal, 6)
      .background(done ? KYTheme.green.opacity(0.25)
                  : (selected ? KYTheme.amber : KYTheme.card))
      .foregroundColor(done ? KYTheme.sub : KYTheme.ink)
      .cornerRadius(14)
      .overlay(RoundedRectangle(cornerRadius: 14).stroke(KYTheme.line, lineWidth: 1))
      .disabled(done).buttonStyle(.plain)
  }
  func restart() {
    // 同释义的词只留一个：两个一模一样的释义按钮只有一个能配对成功不公平
    var seenGloss: Set<String> = []
    let deduped = active.filter { seenGloss.insert($0.gloss).inserted }
    left = deduped; right = deduped.shuffled()
    matched = []; selLeft = nil; selRight = nil
    startAt = Date(); elapsed = 0; timerOn = true
  }
  func tapLeft(_ w: String) { selLeft = w; check() }
  func tapRight(_ w: String) { selRight = w; check() }
  func check() {
    guard let l = selLeft, let r = selRight else { return }
    if l == r {
      matched.insert(l)
      if matched.count >= left.count { timerOn = false }
    }
    selLeft = nil; selRight = nil
  }
}

// ---------- 拼写 / 听写 ----------
struct KYSpellView: View {
  let words: [KYLearnWord]
  let dictation: Bool
  var onGrade: (String, Bool) -> Void
  var onBack: () -> Void
  @State private var idx = 0; @State private var input = ""
  @State private var result = ""; @State private var sentenceMode = false
  @State private var correctCount = 0
  @State private var judged = false  // 本题已判分（防重复点判分重复计数/重复进错题本）
  /// 本题实际要听/要拼的文本。非 Ogden 分组（高频/工地/星标/错题）wordInfo
  /// 例句为空，整句档若直接播例句就是无声、判分目标为空还会把空输入判对；
  /// 例句为空时回退到单词本身，播放、判分、界面提示三处口径一致。
  func targetText(_ w: KYLearnWord) -> String {
    if dictation && sentenceMode {
      let ex = w.example.trimmingCharacters(in: .whitespacesAndNewlines)
      if !ex.isEmpty { return ex }
    }
    return w.word.trimmingCharacters(in: .whitespacesAndNewlines)
  }
  func exampleMissing(_ w: KYLearnWord) -> Bool {
    dictation && sentenceMode
      && w.example.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          Button("‹ 返回") { onBack() }.foregroundColor(KYTheme.blue)
          Spacer()
          Text(dictation ? "🎧 听写模式（只听声音拼写）" : "✍️ 拼写挑战（中文+音标提示）")
            .font(.system(size: 16, weight: .bold)).foregroundColor(KYTheme.ink)
        }
        VStack(alignment: .leading, spacing: 12) {
          if dictation {
            Picker("档位", selection: $sentenceMode) {
              Text("拼单词").tag(false); Text("拼整句").tag(true)
            }.pickerStyle(.segmented)
            .disabled(judged)  // 判分后换档会重置本题导致重复判分计数
          }
          if words.isEmpty {
            Text("词池为空，词典加载中或分组无词").foregroundColor(KYTheme.sub)
          } else if idx >= words.count {
            Text("本轮完成：答对 \(correctCount)/\(words.count)")
              .font(.system(size: 17, weight: .semibold))
            KYSoftBtn(title: "再来一轮") {
              idx = 0; correctCount = 0; input = ""; result = ""; judged = false
            }
          } else {
            let w = words[idx]
            Text("第 \(idx + 1)/\(words.count) 题")
              .font(.system(size: 13)).foregroundColor(KYTheme.sub)
            if dictation {
              HStack(spacing: 10) {
                KYSoftBtn(title: "🔊 播放") { speakCurrent(w) }
                KYSoftBtn(title: "慢速重播") {
                  KYSpeech.shared.speak(targetText(w), language: "en-US", rate: 0.30)
                }
              }
              if exampleMissing(w) {
                Text("这词没有例句（非 Ogden 分组），本题改听单词拼写。")
                  .font(.system(size: 13)).foregroundColor(KYTheme.orange)
              }
              if !sentenceMode || exampleMissing(w) {
                Text("中文提示：\(w.gloss)")
                  .font(.system(size: 14)).foregroundColor(KYTheme.sub)
              }
            } else {
              Text(w.gloss).font(.system(size: 24, weight: .bold)).foregroundColor(KYTheme.ink)
              if !w.phonetic.isEmpty {
                Text("/\(w.phonetic)/").foregroundColor(KYTheme.sub)
              }
            }
            TextField(sentenceMode && dictation && !exampleMissing(w) ? "听到的整句" : "拼写英文单词",
                      text: $input)
              .autocapitalization(.none).autocorrectionDisabled()
              .padding(.horizontal, 14).padding(.vertical, 13)
              .background(KYTheme.bg).cornerRadius(14)
              .overlay(RoundedRectangle(cornerRadius: 14).stroke(KYTheme.line, lineWidth: 1))
            if !judged {
              KYColorBtn(title: "判分", color: KYTheme.teal) { judge(w) }
            }
            if !result.isEmpty {
              Text(result).foregroundColor(result.hasPrefix("✓") ? KYTheme.green : KYTheme.red)
            }
            if judged {
              KYColorBtn(title: "下一题") {
                idx += 1; input = ""; result = ""; judged = false
                if dictation && idx < words.count { speakCurrent(words[idx]) }
              }
            }
          }
        }.kyCard()
      }.padding(16)
    }
    .onAppear { if dictation, let w = words.first { speakCurrent(w) } }
    .onChange(of: sentenceMode) { _ in
      input = ""; result = ""; judged = false
      if dictation && idx < words.count { speakCurrent(words[idx]) }
    }
  }
  func speakCurrent(_ w: KYLearnWord) {
    let text = targetText(w)
    if text.isEmpty { return }  // 无可用文本不播（界面另有提示），不假装播了
    KYSpeech.shared.speak(text, language: "en-US", rate: 0.42)
  }
  /// 判分规范化：小写、弯引号归一、去标点（保留词内撇号与数字）、
  /// 常见缩略展开（don't = do not），再按词序逐词比对。
  func normTokens(_ s: String) -> [String] {
    let contractions: [String: [String]] = [
      "don't": ["do", "not"], "doesn't": ["does", "not"], "didn't": ["did", "not"],
      "can't": ["can", "not"], "cannot": ["can", "not"], "won't": ["will", "not"],
      "isn't": ["is", "not"], "aren't": ["are", "not"], "wasn't": ["was", "not"],
      "weren't": ["were", "not"], "haven't": ["have", "not"], "hasn't": ["has", "not"],
      "couldn't": ["could", "not"], "wouldn't": ["would", "not"], "shouldn't": ["should", "not"],
      "i'm": ["i", "am"], "you're": ["you", "are"], "we're": ["we", "are"],
      "they're": ["they", "are"], "he's": ["he", "is"], "she's": ["she", "is"],
      "it's": ["it", "is"], "that's": ["that", "is"], "there's": ["there", "is"],
      "what's": ["what", "is"], "let's": ["let", "us"],
      "i've": ["i", "have"], "we've": ["we", "have"], "they've": ["they", "have"],
      "i'll": ["i", "will"], "you'll": ["you", "will"], "he'll": ["he", "will"],
      "she'll": ["she", "will"], "we'll": ["we", "will"], "they'll": ["they", "will"],
      "i'd": ["i", "would"], "you'd": ["you", "would"], "we'd": ["we", "would"],
    ]
    let cleaned = s.lowercased()
      .replacingOccurrences(of: "\u{2019}", with: "'")
      .replacingOccurrences(of: "\u{2018}", with: "'")
    var out: [String] = []
    for raw in cleaned.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }) {
      let tok = String(raw).trimmingCharacters(in: CharacterSet(charactersIn: "'"))
      if tok.isEmpty { continue }
      if let expanded = contractions[tok] { out.append(contentsOf: expanded) }
      else { out.append(tok) }
    }
    return out
  }
  func judge(_ w: KYLearnWord) {
    if judged { return }
    let target = targetText(w)
    let mine = normTokens(input); let answer = normTokens(target)
    if answer.isEmpty {
      // 数据本身无可用文本：不判对也不记错，让主人能下一题跳过
      result = "✗ 这题没有可用文本（例句和单词都为空），不计分，点下一题跳过。"
      judged = true
      return
    }
    if mine.isEmpty {
      // 空输入绝不判对、也不记错题：提示先听再拼，可改完再判
      result = "✗ 还没输入：先点播放听一遍，拼出来再判分（空输入不计分）。"
      return
    }
    judged = true
    if mine == answer {
      result = "✓ 正确：\(target)"; correctCount += 1; onGrade(w.word, true)
    } else {
      // 漏词/多词按个数算（重复词不合并），顺序错也判错
      var pool = mine; var missing: [String] = []
      for a in answer {
        if let i = pool.firstIndex(of: a) { pool.remove(at: i) } else { missing.append(a) }
      }
      let extra = pool  // 漏/多都为空却判错 = 词全对只是顺序错，下面单独说明
      result = "✗ 正确答案：\(target)"
        + (missing.isEmpty ? "" : " · 漏词：\(missing.joined(separator: "、"))")
        + (extra.isEmpty ? "" : " · 多词：\(extra.joined(separator: "、"))")
        + ((missing.isEmpty && extra.isEmpty) ? " · 词都对，顺序不对" : "")
        + "（错词已进错题本）"
      onGrade(w.word, false)
    }
  }
}
