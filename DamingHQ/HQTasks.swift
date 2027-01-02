import Foundation
import UserNotifications

// 提醒任务共享存储：App 与小组件共用 App Group，未点完成一直挂着不消失
struct HQTaskItem: Codable, Identifiable {
  var id: String
  var name: String
  var date: String // yyyy-MM-dd
  var done: Bool
  var doneAt: String?
  var isRain: Bool { id.hasPrefix("rain-") }
}

// ===== 韦瓦克天气判定：下雨才提醒（v1.8.2，主人2027-01-01定）=====
// Open-Meteo 免费接口查韦瓦克逐小时降水，时段合计 >=0.1mm 算下雨。
// 白天时段 6:00-18:00（取06~17时共12个小时），夜间 18:00-次日6:00（18~23+00~05）。
// 查不到天气时宁可提醒不可漏：生成任务并标注「未查到天气」，之后查到没下雨自动撤掉。
enum HQRainWeather {
  static let urlString = "https://api.open-meteo.com/v1/forecast?latitude=-3.55&longitude=143.63&hourly=precipitation&past_days=3&forecast_days=2&timezone=Pacific%2FPort_Moresby"
  static let cacheKey = "hq-rain-weather-cache-v1" // [String: Double] "yyyy-MM-dd'T'HH" -> mm
  static let cacheAtKey = "hq-rain-weather-at-v1"
  static let freshSecs: TimeInterval = 45 * 60
  static let staleSecs: TimeInterval = 12 * 3600

  static var defaults: UserDefaults { HQTaskStore.defaults }

  static func cached() -> (map: [String: Double], at: Date)? {
    guard let map = defaults.dictionary(forKey: cacheKey) as? [String: Double],
          let at = defaults.object(forKey: cacheAtKey) as? Date else { return nil }
    return (map, at)
  }

  // 拉天气并更新缓存；成功或有可用旧缓存时 completion(true)，彻底查不到 completion(false)
  static func refresh(completion: @escaping (Bool) -> Void) {
    if let c = cached(), Date().timeIntervalSince(c.at) < freshSecs {
      completion(true); return
    }
    guard let url = URL(string: urlString) else { completion(cached() != nil); return }
    var req = URLRequest(url: url); req.timeoutInterval = 8
    URLSession.shared.dataTask(with: req) { data, _, _ in
      var ok = false
      if let data,
         let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
         let hourly = obj["hourly"] as? [String: Any],
         let times = hourly["time"] as? [String],
         let prec = hourly["precipitation"] as? [Any] {
        var map: [String: Double] = [:]
        for (i, t) in times.enumerated() where i < prec.count {
          if let v = prec[i] as? Double { map[String(t.prefix(13))] = v }
          else if let v = prec[i] as? NSNumber { map[String(t.prefix(13))] = v.doubleValue }
        }
        if !map.isEmpty {
          defaults.set(map, forKey: cacheKey)
          defaults.set(Date(), forKey: cacheAtKey)
          ok = true
        }
      }
      if !ok, let c = cached(), Date().timeIntervalSince(c.at) < staleSecs { ok = true }
      completion(ok)
    }.resume()
  }

  // 某时段降水合计 mm；数据缺小时返回 nil（算查不到）
  // period: 0=白天6-18（day当天），1=夜间18-次日6（day为18:00那天）
  static func periodMM(period: Int, day: Date) -> Double? {
    guard let c = cached() else { return nil }
    // 韦瓦克时区判定，手机时区变了也不错位
    var cal = Calendar.current
    cal.timeZone = TimeZone(identifier: "Pacific/Port_Moresby") ?? .current
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = cal.timeZone; f.dateFormat = "yyyy-MM-dd'T'HH"
    var hours: [Date] = []
    if period == 0 {
      for h in 6...17 { if let d = cal.date(bySettingHour: h, minute: 0, second: 0, of: day) { hours.append(d) } }
    } else {
      for h in 18...23 { if let d = cal.date(bySettingHour: h, minute: 0, second: 0, of: day) { hours.append(d) } }
      let next = cal.date(byAdding: .day, value: 1, to: day) ?? day
      for h in 0...5 { if let d = cal.date(bySettingHour: h, minute: 0, second: 0, of: next) { hours.append(d) } }
    }
    var sum = 0.0
    for d in hours {
      guard let v = c.map[f.string(from: d)] else { return nil }
      sum += v
    }
    return sum
  }

  // true=下雨 false=没下雨 nil=查不到
  static func rained(period: Int, day: Date) -> Bool? {
    guard let mm = periodMM(period: period, day: day) else { return nil }
    return mm >= 0.1
  }

  static func lastCheckText() -> String {
    guard let c = cached() else { return "还没查到天气（查不到时照常提醒，不漏记）" }
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "MM-dd HH:mm"
    return "天气上次查到：\(f.string(from: c.at))（Open-Meteo 韦瓦克）"
  }

  // 查天气 -> 按判定生成/撤掉降雨量任务 -> 按判定排/取消接下来两天通知
  static func refreshAll(completion: (() -> Void)? = nil) {
    refresh { _ in
      HQTaskStore.ensureRainTasks()
      scheduleNotifications()
      completion?()
    }
  }

  // 本地通知是预排的，没法到点查天气再决定弹不弹：
  // App打开/小组件刷新时查天气，只给判定下雨（或查不到）的时段排一次性通知，没下雨不排。
  // 排接下来约2天的06:05/18:05共4个时段，旧的降雨量通知先全清再按新判定排。
  static func scheduleNotifications(now: Date = Date()) {
    let center = UNUserNotificationCenter.current()
    center.getNotificationSettings { settings in
      guard [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else { return }
      center.getPendingNotificationRequests { pending in
        let old = pending.map(\.identifier).filter { $0.hasPrefix("hq-rain-") }
        center.removePendingNotificationRequests(withIdentifiers: old)
        let cal = Calendar.current
        let idf = DateFormatter(); idf.locale = Locale(identifier: "en_US_POSIX"); idf.dateFormat = "yyyyMMdd"
        // 候选：今天和明天的 06:05（夜间时段，开始日为前一天18:00）与 18:05（白天时段）
        for back in 0...1 {
          guard let d = cal.date(byAdding: .day, value: back, to: now) else { continue }
          let slots: [(fire: Date?, period: Int, periodDay: Date, tag: String, label: String)] = [
            (cal.date(bySettingHour: 6, minute: 5, second: 0, of: d), 1,
             cal.date(byAdding: .day, value: -1, to: d) ?? d, "morning", "昨晚18:00到今早6:00"),
            (cal.date(bySettingHour: 18, minute: 5, second: 0, of: d), 0, d, "evening", "今天6:00到18:00"),
          ]
          for s in slots {
            guard let fire = s.fire, fire > now else { continue }
            let mm = periodMM(period: s.period, day: s.periodDay)
            if let mm, mm < 0.1 { continue } // 没下雨，不提醒
            let c = UNMutableNotificationContent()
            c.title = "主人，记降雨量"
            if let mm {
              c.body = "\(s.label)韦瓦克下雨了（天气约\(String(format: "%.1f", mm))mm，以雨量计为准），点开记录降雨量并发日报。"
            } else {
              c.body = "\(s.label)没查到天气，怕漏记先提醒主人：下雨了就点开记录降雨量并发日报。"
            }
            c.sound = .default
            c.userInfo = ["hq-target": "rain"]
            let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            center.add(UNNotificationRequest(
              identifier: "hq-rain-\(idf.string(from: fire))-\(s.tag)",
              content: c,
              trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
          }
        }
      }
    }
  }
}

enum HQTaskStore {
  static let suiteName = "group.gs.vi.daminghq"
  static var defaults: UserDefaults { UserDefaults(suiteName: suiteName) ?? .standard }
  static let key = "hq-tasks-v1"
  // 进程内串行锁：ensureRainTasks/complete 的读-改-写不互相覆盖丢任务
  static let lock = NSRecursiveLock()

  static func load() -> [HQTaskItem] {
    if let d = defaults.data(forKey: key) {
      if let v = try? JSONDecoder().decode([HQTaskItem].self, from: d) { return v }
      // 数据损坏：留一份坏数据备份再播种，不静默整表覆盖丢任务
      if defaults.data(forKey: key + "-corrupt-backup") == nil {
        defaults.set(d, forKey: key + "-corrupt-backup")
      }
    }
    // 首次预置主人截图四条（可删改）
    let seed = [
      HQTaskItem(id: "preset-1", name: "油表分家", date: "2027-01-01", done: false, doneAt: nil),
      HQTaskItem(id: "preset-2", name: "安排工人割草", date: "2027-01-06", done: false, doneAt: nil),
      HQTaskItem(id: "preset-3", name: "安排工人打药", date: "2027-01-07", done: false, doneAt: nil),
      HQTaskItem(id: "preset-4", name: "厨房加油", date: "2027-01-07", done: false, doneAt: nil),
    ]
    save(seed)
    return seed
  }
  static func save(_ v: [HQTaskItem]) {
    lock.lock(); defer { lock.unlock() }
    if let d = try? JSONEncoder().encode(v) { defaults.set(d, forKey: key) }
  }
  static func pending(ensure: Bool = true) -> [HQTaskItem] {
    if ensure { ensureRainTasks() }
    return load().filter { !$0.done }.sorted { $0.date < $1.date }
  }
  static func complete(id: String) {
    lock.lock(); defer { lock.unlock() }
    var v = load()
    if let i = v.firstIndex(where: { $0.id == id }) {
      v[i].done = true
      v[i].doneAt = Date().formatted()
      save(v)
    }
  }
  static func completeRain(period: Int, day: Date) {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    complete(id: "rain-\(f.string(from: day))-\(period == 0 ? "day" : "night")")
  }

  // 降雨量任务下雨才生成（v1.8.2）：06:05后判昨晚18-6、18:05后判当天6-18，
  // 时段降水>=0.1mm才生成，未点完成一直挂着；没下雨不生成，已生成但判定没下雨的自动撤掉；
  // 查不到天气生成并标注「未查到天气」，之后查清再修正。只补最近3天。
  static func ensureRainTasks(now: Date = Date()) {
    lock.lock(); defer { lock.unlock() }
    var v = load()
    let cal = Calendar.current
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    for back in 0...2 {
      guard let d = cal.date(byAdding: .day, value: -back, to: now) else { continue }
      let slots: [(period: Int, end: Date, id: String, name: String, taskDate: Date)] = [
        (0, cal.date(bySettingHour: 18, minute: 5, second: 0, of: d) ?? d,
         "rain-\(f.string(from: d))-day", "记录降雨量（6:00-18:00）", d),
        (1, cal.date(bySettingHour: 6, minute: 5, second: 0, of: cal.date(byAdding: .day, value: 1, to: d) ?? d) ?? d,
         "rain-\(f.string(from: d))-night", "记录降雨量（18:00-6:00）",
         cal.date(byAdding: .day, value: 1, to: d) ?? d),
      ]
      for s in slots where now >= s.end {
        let verdict = HQRainWeather.rained(period: s.period, day: d)
        if let i = v.firstIndex(where: { $0.id == s.id }) {
          if v[i].done { continue }
          if verdict == false {
            v.remove(at: i) // 判定没下雨，撤掉（含v1.8.1无条件生成的）
          } else if verdict == true {
            v[i].name = s.name // 查清下雨，去掉未查到标注
          }
        } else if verdict != false {
          let name = verdict == nil ? s.name + "（未查到天气）" : s.name
          v.append(HQTaskItem(id: s.id, name: name, date: f.string(from: s.taskDate), done: false, doneAt: nil))
        }
      }
    }
    save(v)
  }

  static func daysLabel(_ dateStr: String, now: Date = Date()) -> (text: String, overdue: Bool) {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    guard let d = f.date(from: dateStr) else { return (dateStr, false) }
    let cal = Calendar.current
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: d)).day ?? 0
    if days == 0 { return ("今天", false) }
    if days > 0 { return ("还有\(days)天", false) }
    return ("逾期\(-days)天", true)
  }
  static func shortDate(_ dateStr: String) -> String {
    let parts = dateStr.split(separator: "-")
    return parts.count == 3 ? "\(parts[1])-\(parts[2])" : dateStr
  }
}
