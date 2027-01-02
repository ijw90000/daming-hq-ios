import WidgetKit
import SwiftUI
import AppIntents

@available(iOS 17.0, *)
struct HQCompleteTaskIntent: AppIntent {
  static var title: LocalizedStringResource = "标记完成"
  @Parameter(title: "任务ID") var taskId: String
  init() { taskId = "" }
  init(taskId: String) { self.taskId = taskId }
  func perform() async throws -> some IntentResult {
    HQTaskStore.complete(id: taskId)
    WidgetCenter.shared.reloadAllTimelines()
    return .result()
  }
}

struct HQTaskEntry: TimelineEntry {
  let date: Date
  let tasks: [HQTaskItem]
}

struct HQTaskProvider: TimelineProvider {
  func placeholder(in context: Context) -> HQTaskEntry {
    HQTaskEntry(date: Date(), tasks: [])  // 占位不露真实任务
  }
  func getSnapshot(in context: Context, completion: @escaping (HQTaskEntry) -> Void) {
    completion(HQTaskEntry(date: Date(), tasks: HQTaskStore.pending(ensure: false)))
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<HQTaskEntry>) -> Void) {
    // 每小时刷新一次：先查韦瓦克天气，下雨才生成降雨量任务并排通知，没下雨不生成
    HQRainWeather.refreshAll {
      let now = Date()
      let entry = HQTaskEntry(date: now, tasks: HQTaskStore.pending(ensure: false))
      let next = Calendar.current.date(byAdding: .hour, value: 1, to: now) ?? now.addingTimeInterval(3600)
      completion(Timeline(entries: [entry], policy: .after(next)))
    }
  }
}

struct HQTaskWidgetView: View {
  var entry: HQTaskEntry
  @Environment(\.widgetFamily) var family
  var maxRows: Int { family == .systemMedium ? 3 : 6 }
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("提醒任务")
        .font(.system(size: 17, weight: .bold)).foregroundColor(.white)
      if entry.tasks.isEmpty {
        Text("没有待办任务 🎉").foregroundColor(.white.opacity(0.7)).font(.system(size: 14))
        Spacer()
      } else {
        ForEach(Array(entry.tasks.prefix(maxRows))) { t in
          HStack(spacing: 8) {
            Link(destination: URL(string: t.isRain ? "daminghq://rain" : "daminghq://tasks")!) {
              HStack(spacing: 8) {
                Text(t.isRain ? "🌧️" : "📌").font(.system(size: 14))
                Text(t.name).font(.system(size: 15, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                Spacer()
                let label = HQTaskStore.daysLabel(t.date, now: entry.date)
                Text("\(HQTaskStore.shortDate(t.date)) \(label.text)")
                  .font(.system(size: 13, weight: label.overdue ? .bold : .regular))
                  .foregroundColor(label.overdue ? .red : (label.text == "今天" ? .orange : .white.opacity(0.75)))
              }
            }
            if #available(iOS 17.0, *) {
              Button(intent: HQCompleteTaskIntent(taskId: t.id)) {
                Text("完成").font(.system(size: 13, weight: .bold)).foregroundColor(.black)
                  .padding(.horizontal, 10).padding(.vertical, 5)
                  .background(Color(red: 0.831, green: 0.686, blue: 0.216)).cornerRadius(10)
              }.buttonStyle(.plain)
            }
          }
          .padding(.vertical, 7).padding(.horizontal, 10)
          .background(Color.white.opacity(0.10)).cornerRadius(12)
        }
        if entry.tasks.count > maxRows {
          Text("还有\(entry.tasks.count - maxRows)条，点开总部看全部")
            .font(.system(size: 12)).foregroundColor(.white.opacity(0.6))
        }
        Spacer(minLength: 0)
      }
      Text("点任务进总部 · 点「完成」才算结束")
        .font(.system(size: 12)).foregroundColor(.white.opacity(0.55))
    }
    .padding(14)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(LinearGradient(colors: [Color(red: 0.10, green: 0.13, blue: 0.22), Color(red: 0.03, green: 0.05, blue: 0.11)],
                               startPoint: .top, endPoint: .bottom))
  }
}

struct HQTaskWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "HQTaskWidget", provider: HQTaskProvider()) { entry in
      if #available(iOS 17.0, *) {
        HQTaskWidgetView(entry: entry).containerBackground(for: .widget) { Color.clear }
      } else {
        HQTaskWidgetView(entry: entry)
      }
    }
    .configurationDisplayName("提醒任务")
    .description("大明总部提醒任务，点了完成才消失，降雨量下雨才提醒。")
    .supportedFamilies([.systemMedium, .systemLarge])
  }
}

// ===== 额度小组件（dmteam 同源，只显异常+最近重置）=====
struct HQQuotaEntry: TimelineEntry { let date: Date; let lines: [String] }
struct HQQuotaProvider: TimelineProvider {
  func placeholder(in context: Context) -> HQQuotaEntry { HQQuotaEntry(date: Date(), lines: ["额度加载中…"]) }
  func getSnapshot(in context: Context, completion: @escaping (HQQuotaEntry) -> Void) {
    completion(HQQuotaEntry(date: Date(), lines: ["额度加载中…"]))
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<HQQuotaEntry>) -> Void) {
    let url = URL(string: "https://dmteam.vi.gs/quotas-live")!
    URLSession.shared.dataTask(with: url) { data, _, _ in
      var lines: [String] = []
      if let data,
         let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
         let rows = obj["rows"] as? [[String: Any]] {
        func rem(_ r: [String: Any]) -> Double {
          if let n = r["remaining"] as? NSNumber { return n.doubleValue }
          if let t = r["remaining"] as? String { return Double(t) ?? 100 }
          return 100
        }
        let low = rows.filter { rem($0) <= 20 }.sorted { rem($0) < rem($1) }
        if low.isEmpty { lines.append("额度无异常 ✅") }
        var shown = Set<String>()
        for r in low.prefix(5) {
          let name = r["name"] as? String ?? ""
          shown.insert(name)
          lines.append("⚠️ \(name) 剩 \(Int(rem(r).rounded()))%")
        }
        // 最近重置行与低额度行去重，不重复占位
        for r in rows where !shown.contains(r["name"] as? String ?? "") {
          if lines.count >= 7 { break }
          lines.append("\(r["name"] as? String ?? "") 重置 \(r["reset_label"] as? String ?? "")")
        }
      } else { lines = ["额度拉取失败"] }
      let next = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date()
      completion(Timeline(entries: [HQQuotaEntry(date: Date(), lines: lines)], policy: .after(next)))
    }.resume()
  }
}
struct HQQuotaWidgetView: View {
  var entry: HQQuotaEntry
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("团队额度").font(.system(size: 17, weight: .bold)).foregroundColor(.white)
      ForEach(Array(entry.lines.prefix(7).enumerated()), id: \.offset) { _, l in
        Text(l).font(.system(size: 14)).foregroundColor(l.hasPrefix("⚠️") ? .orange : .white.opacity(0.85)).lineLimit(1)
      }
      Spacer(minLength: 0)
    }
    .padding(14)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(LinearGradient(colors: [Color(red: 0.10, green: 0.13, blue: 0.22), Color(red: 0.03, green: 0.05, blue: 0.11)],
                               startPoint: .top, endPoint: .bottom))
  }
}
struct HQQuotaWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "HQQuotaWidget", provider: HQQuotaProvider()) { entry in
      if #available(iOS 17.0, *) {
        HQQuotaWidgetView(entry: entry).containerBackground(for: .widget) { Color.clear }
      } else { HQQuotaWidgetView(entry: entry) }
    }
    .configurationDisplayName("团队额度")
    .description("额度异常与最近重置，30分钟刷新。")
    .supportedFamilies([.systemMedium, .systemLarge])
  }
}

// ===== 小账本/家康摘要小组件（App Group 隐私遮罩摘要，深链进对应模块）=====
// 主 App 只写计数/状态（金额、姓名、健康数值一律遮罩），小组件只读不写。
struct HQSummaryEntry: TimelineEntry {
  let date: Date
  let xzbLines: [String]
  let jkLines: [String]
}
struct HQSummaryProvider: TimelineProvider {
  private func lines(_ key: String, fallback: [String]) -> [String] {
    guard let defaults = UserDefaults(suiteName: "group.gs.vi.daminghq"),
          let data = defaults.data(forKey: key),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let lines = obj["lines"] as? [String], !lines.isEmpty else { return fallback }
    return lines
  }
  private func entry() -> HQSummaryEntry {
    HQSummaryEntry(
      date: Date(),
      xzbLines: lines("xzb-widget-summary",
                      fallback: ["打开小账本后生成摘要", "金额 •••"]),
      jkLines: lines("jk-widget-summary",
                     fallback: ["打开家康记后生成摘要", "数值 •••"]))
  }
  func placeholder(in context: Context) -> HQSummaryEntry {
    // 占位不露真实摘要
    HQSummaryEntry(date: Date(),
                   xzbLines: ["本月明细 ••• 笔 · 金额 •••"],
                   jkLines: ["近7天异常 ••• 条"])
  }
  func getSnapshot(in context: Context, completion: @escaping (HQSummaryEntry) -> Void) {
    completion(context.isPreview ? placeholder(in: context) : entry())
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<HQSummaryEntry>) -> Void) {
    let next = Calendar.current.date(byAdding: .hour, value: 1, to: Date()) ?? Date()
    completion(Timeline(entries: [entry()], policy: .after(next)))
  }
}
struct HQSummaryWidgetView: View {
  var entry: HQSummaryEntry
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Link(destination: URL(string: "daminghq://xiaozhangben")!) {
        VStack(alignment: .leading, spacing: 3) {
          Text("📒 小账本")
            .font(.system(size: 16, weight: .bold)).foregroundColor(.white)
          ForEach(Array(entry.xzbLines.prefix(3).enumerated()), id: \.offset) { _, l in
            Text(l).font(.system(size: 13)).foregroundColor(.white.opacity(0.85)).lineLimit(1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      Divider().background(Color.white.opacity(0.25))
      Link(destination: URL(string: "daminghq://jiakang")!) {
        VStack(alignment: .leading, spacing: 3) {
          Text("🏥 家康记")
            .font(.system(size: 16, weight: .bold)).foregroundColor(.white)
          ForEach(Array(entry.jkLines.prefix(3).enumerated()), id: \.offset) { _, l in
            Text(l).font(.system(size: 13)).foregroundColor(.white.opacity(0.85)).lineLimit(1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      Spacer(minLength: 0)
      Text("摘要已隐私遮罩 · 点按进对应模块")
        .font(.system(size: 11)).foregroundColor(.white.opacity(0.55))
    }
    .padding(14)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(LinearGradient(colors: [Color(red: 0.10, green: 0.13, blue: 0.22), Color(red: 0.03, green: 0.05, blue: 0.11)],
                               startPoint: .top, endPoint: .bottom))
  }
}
struct HQSummaryWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "HQSummaryWidget", provider: HQSummaryProvider()) { entry in
      if #available(iOS 17.0, *) {
        HQSummaryWidgetView(entry: entry).containerBackground(for: .widget) { Color.clear }
      } else {
        HQSummaryWidgetView(entry: entry)
      }
    }
    .configurationDisplayName("小账本 · 家康摘要")
    .description("小账本与家康记隐私遮罩摘要，点按进对应模块。")
    .supportedFamilies([.systemMedium, .systemLarge])
  }
}

@main
struct DamingHQWidgetBundle: WidgetBundle {
  var body: some Widget { HQTaskWidget(); HQQuotaWidget(); HQSummaryWidget() }
}
