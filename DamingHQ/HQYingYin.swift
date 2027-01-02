// HQYingYin.swift — Peter影音原生嵌入（对齐影音 v2.7.16）
// 数据直连 v2.7.15 同源公开接口：黄果官网 huangguoai.com、黄色仓库 hsck.cc 镜像、
// MacCMS 公开采集接口（老色逼/大奶子/星夜/量子/非凡/无尽MV）、图片公开接口。
// 2027-01-01 四项整改：①播放横屏全屏铺满（aspectFill+方向锁+刘海安全区）
// ②播完自动连播下一集/目录下一条（可开关，默认开）
// ③分类照搬官网/数据源：MacCMS 读接口 class[] 原样层级、选类传 t=type_id；
//   黄果读官网导航频道原样分频道，不再两频道合并
// ④不过滤官网内容：目录条目、全部线路集数、图片链接全显示，不去重不删减
// v1.11 分组F：音频会话（静音键下有声）/播放状态监听（黑屏假播明示）/
// 复制分享原站/位置恢复（集+秒）/封面磁盘缓存/直链文件离线下载/http 白名单分层
import SwiftUI
import Foundation
import AVKit
import AVFoundation
import CryptoKit
import UIKit

// MARK: - 模型与源

struct YYItem: Identifiable {
  var id: String
  let title: String
  let cover: String
  let meta: String
  let episodes: [(name: String, url: String)]  // MacCMS 源直接带集（全部线路）
  let dramaId: Int                              // 黄果源 >0，点播时取流
  let dramaEps: Int
}

// 官网/数据源分类原样：MacCMS type_id/type_pid/type_name；黄果 id=频道路由
struct YYCategory: Identifiable {
  let id: String
  let name: String
  let pid: Int
}

struct YYSource {
  let key: String; let label: String; let api: String
}

let YY_TABS = ["黄果短剧", "黄色仓库", "老色逼", "大奶子", "星夜", "影视", "高清音乐MV", "图片"]
let YY_MACCMS: [String: YYSource] = [
  "老色逼": YYSource(key: "lsb", label: "老色逼", api: "https://apilsbzy.com/api.php/provide/vod/"),
  "大奶子": YYSource(key: "dnz", label: "大奶子", api: "https://apidanaizi.com/api.php/provide/vod/"),
  "星夜": YYSource(key: "xye", label: "星夜", api: "https://xyezy.com/api.php/provide/vod/"),
  "量子": YYSource(key: "lz", label: "量子", api: "http://cj.lziapi.com/api.php/provide/vod/"),
  "非凡": YYSource(key: "ff", label: "非凡", api: "http://cj.ffzyapi.com/api.php/provide/vod/"),
  "高清音乐MV": YYSource(key: "mv", label: "高清音乐MV", api: "https://api.wujinapi.com/api.php/provide/vod/"),
]
let YY_PHOTO_TAGS: [(tag: String, label: String)] = [
  ("asian", "亚洲"), ("japanese", "日本"), ("korean", "韩国"), ("chinese", "中国"),
  ("thai", "泰国"), ("indian", "印度"), ("amateur", "素人"), ("milf", "熟女"),
  ("cosplay", "角色扮演"), ("lingerie", "内衣"), ("stockings", "丝袜"), ("office", "办公室"),
  ("uniform", "制服"), ("maid", "女仆"), ("nurse", "护士"), ("bikini", "比基尼"),
  ("shower", "淋浴"), ("outdoor", "户外"), ("selfie", "自拍"),
]
let YY_UA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

func yyHash(_ s: String) -> String {
  SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
}

// MARK: - http 白名单（分层，不误伤官网内容）
// 接口/目录层严格：https 全放行；http 只放行已知采集源例外域
// （与 Info.plist NSExceptionDomains 一致）+ 已验证的黄色仓库镜像单主机。
// 媒体/封面层：源站 CDN 主机不可枚举且 Info.plist 已开
// NSAllowsArbitraryLoadsInMedia，http 放行但拦内网/本机与非 http(s) 协议，
// 避免目录数据把播放器/图片加载指向本机或局域网地址。
func yyIsPrivateHost(_ host: String) -> Bool {
  let h = host.lowercased()
  if h == "localhost" || h.hasSuffix(".local") || h == "::1"
      || h.hasPrefix("fe80:") || h.hasPrefix("fc") && h.contains(":")
      || h.hasPrefix("fd") && h.contains(":") { return true }
  let parts = h.split(separator: ".").compactMap { Int($0) }
  guard parts.count == 4, h.split(separator: ".").count == 4 else { return false }
  let (a, b) = (parts[0], parts[1])
  return a == 0 || a == 10 || a == 127
    || (a == 169 && b == 254) || (a == 192 && b == 168)
    || (a == 172 && (16...31).contains(b))
    || (a == 100 && (64...127).contains(b))
}

let YY_HTTP_API_HOSTS: Set<String> = ["cj.lziapi.com", "cj.ffzyapi.com"]
func yyAPIURLAllowed(_ u: URL, extraHTTPHost: String? = nil) -> Bool {
  guard let scheme = u.scheme?.lowercased(), let host = u.host?.lowercased(),
        !yyIsPrivateHost(host) else { return false }
  if scheme == "https" { return true }
  guard scheme == "http" else { return false }
  if YY_HTTP_API_HOSTS.contains(host)
      || host.hasSuffix(".lziapi.com") || host.hasSuffix(".ffzyapi.com") { return true }
  if let extra = extraHTTPHost?.lowercased(), host == extra { return true }
  if let mirror = UserDefaults.standard.string(forKey: "yy-hsck-mirror-host"),
     host == mirror.lowercased() { return true }
  return false
}
func yyMediaURLAllowed(_ u: URL) -> Bool {
  if u.isFileURL { return true }  // 本机离线下载文件
  guard let scheme = u.scheme?.lowercased(), scheme == "https" || scheme == "http",
        let host = u.host, !yyIsPrivateHost(host) else { return false }
  return true
}

// MARK: - 音频会话（静音键拨下也要有声；退出播放页交还系统）

enum YYAudio {
  static func activate() {
    let s = AVAudioSession.sharedInstance()
    try? s.setCategory(.playback, mode: .moviePlayback, options: [])
    try? s.setActive(true)
  }
  static func deactivate() {
    try? AVAudioSession.sharedInstance()
      .setActive(false, options: .notifyOthersOnDeactivation)
  }
}

// MARK: - 复制/分享原站

// 黄果给官网原站页（不给 hg-play 转发流，转发链会过期）；
// MacCMS 目录数据不带详情页地址，给该集播放链接并在文案上如实标注。
func yyOriginalURL(item: YYItem, epIndex: Int) -> String {
  if item.dramaId > 0 {
    return epIndex > 0
      ? "https://huangguoai.com/video/\(item.dramaId)/ep-\(epIndex + 1)/"
      : "https://huangguoai.com/video/\(item.dramaId)/"
  }
  if item.episodes.indices.contains(epIndex) { return item.episodes[epIndex].url }
  return item.episodes.first?.url ?? ""
}
func yyOriginalLabel(item: YYItem) -> String {
  item.dramaId > 0 ? "原站链接" : "播放链接"
}

struct YYActivityView: UIViewControllerRepresentable {
  let items: [Any]
  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: items, applicationActivities: nil)
  }
  func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - 封面/图片缓存（内存 + 磁盘，AsyncImage 无磁盘缓存保证）

struct YYCachedImage: View {
  let urlString: String
  var contentMode: ContentMode = .fill
  @State private var image: UIImage?
  private static let mem = NSCache<NSString, UIImage>()

  var body: some View {
    Group {
      if let image {
        Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
      } else {
        Color.clear
      }
    }
    .task(id: urlString) { await load() }
  }

  private var diskURL: URL? {
    guard let caches = FileManager.default
      .urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
    let dir = caches.appendingPathComponent("yy-image-cache", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent(yyHash(urlString))
  }

  @MainActor
  private func load() async {
    let key = urlString as NSString
    if let hit = Self.mem.object(forKey: key) { image = hit; return }
    if let disk = diskURL, let data = try? Data(contentsOf: disk),
       let img = UIImage(data: data) {
      Self.mem.setObject(img, forKey: key); image = img; return
    }
    guard let u = URL(string: urlString), yyMediaURLAllowed(u) else { return }
    var req = URLRequest(url: u, timeoutInterval: 20)
    req.cachePolicy = .returnCacheDataElseLoad
    req.setValue(YY_UA, forHTTPHeaderField: "User-Agent")
    guard let (data, resp) = try? await URLSession.shared.data(for: req),
          (resp as? HTTPURLResponse).map({ $0.statusCode < 400 }) ?? true,
          let img = UIImage(data: data) else { return }
    Self.mem.setObject(img, forKey: key)
    if let disk = diskURL { try? data.write(to: disk, options: .atomic) }
    image = img
  }
}

// MARK: - 离线下载（仅直链文件；m3u8 流媒体如实提示不支持，不假装下载）
// 下载扩展名路由：只收 mp4/mov/m4v 直链，其余（含 m3u8 清单）不落盘。

enum YYDownloads {
  static let exts: Set<String> = ["mp4", "mov", "m4v"]
  static func isDownloadable(_ remote: String) -> Bool {
    guard let u = URL(string: remote) else { return false }
    return exts.contains(u.pathExtension.lowercased())
  }
  static func fileURL(for remote: String) -> URL? {
    guard let u = URL(string: remote), isDownloadable(remote),
          let docs = FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
    let dir = docs.appendingPathComponent("yy-downloads", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent(yyHash(remote))
      .appendingPathExtension(u.pathExtension.lowercased())
  }
  static func localURL(for remote: String) -> URL? {
    guard let f = fileURL(for: remote),
          let size = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.size]
            as? NSNumber, size.intValue > 0 else { return nil }
    return f
  }
  static func download(_ remote: String) async throws -> URL {
    guard let u = URL(string: remote), yyMediaURLAllowed(u),
          let dest = fileURL(for: remote) else { throw URLError(.badURL) }
    var req = URLRequest(url: u, timeoutInterval: 120)
    req.setValue(YY_UA, forHTTPHeaderField: "User-Agent")
    let (tmp, resp) = try await URLSession.shared.download(for: req)
    if let h = resp as? HTTPURLResponse, h.statusCode >= 400 {
      throw URLError(.badServerResponse)
    }
    // 200 回 HTML 错误页/空文件不冒充下载成功（旧版照单落盘成 .mp4 打不开）
    let mime = (resp.mimeType ?? "").lowercased()
    let size = (try? FileManager.default.attributesOfItem(atPath: tmp.path))?[.size] as? Int ?? 0
    guard size > 0, !mime.hasPrefix("text/html") else {
      throw URLError(.cannotDecodeContentData)
    }
    try? FileManager.default.removeItem(at: dest)
    try FileManager.default.moveItem(at: tmp, to: dest)
    return dest
  }
  static func delete(_ remote: String) {
    if let f = fileURL(for: remote) { try? FileManager.default.removeItem(at: f) }
  }
}

// MARK: - 方向锁（全 App 默认竖屏，播放页横屏全屏，退出恢复）

enum YYOrientation {
  static var mask: UIInterfaceOrientationMask = .portrait
  static func lock(_ m: UIInterfaceOrientationMask) {
    mask = m
    DispatchQueue.main.async {
      if let scene = UIApplication.shared.connectedScenes
          .compactMap({ $0 as? UIWindowScene }).first {
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: m)) { _ in }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
      }
    }
  }
}

final class HQAppDelegate: NSObject, UIApplicationDelegate {
  func application(_ application: UIApplication,
                   supportedInterfaceOrientationsFor window: UIWindow?)
    -> UIInterfaceOrientationMask { YYOrientation.mask }
}

// MARK: - 网络

enum YYNet {
  static func get(_ url: String, timeout: TimeInterval = 20,
                  allowHTTPHost: String? = nil) async throws -> Data {
    guard let u = URL(string: url), yyAPIURLAllowed(u, extraHTTPHost: allowHTTPHost)
    else { throw URLError(.badURL) }
    var req = URLRequest(url: u, timeoutInterval: timeout)
    req.setValue(YY_UA, forHTTPHeaderField: "User-Agent")
    let (data, resp) = try await URLSession.shared.data(for: req)
    if let h = resp as? HTTPURLResponse, h.statusCode >= 400 { throw URLError(.badServerResponse) }
    return data
  }

  // MacCMS 分类照搬：ac=list 返回 class[]（type_id/type_pid/type_name），顺序层级原样
  static func maccmsCategories(api: String) async throws -> [YYCategory] {
    let data = try await get("\(api)?ac=list&pg=1")
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let cls = obj["class"] as? [[String: Any]] else { return [] }
    var seen = Set<String>()
    return cls.compactMap { c in
      let id = "\(c["type_id"] ?? "")"
      let name = (c["type_name"] as? String) ?? ""
      guard !id.isEmpty, !name.isEmpty, !seen.contains(id) else { return nil }
      seen.insert(id)
      return YYCategory(id: id, name: name,
                        pid: (c["type_pid"] as? NSNumber)?.intValue ?? 0)
    }
  }

  // MacCMS ac=detail 分页/搜索/分类（t=type_id）；条目与全部线路集数全保留，不过滤
  static func maccms(api: String, page: Int, keyword: String, typeId: String?) async throws -> [YYItem] {
    var url = "\(api)?ac=detail&pg=\(page)"
    var strict = CharacterSet.alphanumerics; strict.insert(charactersIn: "-._~")
    if let t = typeId, !t.isEmpty {
      url += "&t=" + (t.addingPercentEncoding(withAllowedCharacters: strict) ?? "")
    }
    if !keyword.isEmpty {
      // 严格编码：关键词里的 & = + 不串参数
      url += "&wd=" + (keyword.addingPercentEncoding(withAllowedCharacters: strict) ?? "")
    }
    let data = try await get(url)
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let list = obj["list"] as? [[String: Any]] else { return [] }
    return list.enumerated().map { idx, v in
      let title = (v["vod_name"] as? String) ?? ""
      let play = (v["vod_play_url"] as? String) ?? ""
      let groups = play.components(separatedBy: "$$$")
      var eps: [(name: String, url: String)] = []
      for (gi, group) in groups.enumerated() {
        for ep in group.components(separatedBy: "#") where !ep.isEmpty {
          let parts = ep.components(separatedBy: "$")
          if parts.count >= 2 {
            let name = parts[0].isEmpty ? "播放" : parts[0]
            let label = groups.count > 1 ? "线路\(gi + 1)·\(name)" : name
            eps.append((name: label, url: parts.dropFirst().joined(separator: "$")))
          } else {
            eps.append((name: "播放", url: ep))
          }
        }
      }
      let meta = [v["type_name"] as? String, v["vod_remarks"] as? String]
        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
      return YYItem(id: "\(v["vod_id"] ?? idx)-\(page)-\(idx)",
                    title: title.isEmpty ? "（无标题）" : title,
                    cover: (v["vod_pic"] as? String) ?? "", meta: meta,
                    episodes: eps, dramaId: 0, dramaEps: 0)
    }
  }

  // 黄色仓库：hsck.cc 落地页动态解析当前镜像（缓存本机，失败退缓存）
  static func hsckMirror() async -> String? {
    if let cached = UserDefaults.standard.string(forKey: "yy-hsck-mirror"), !cached.isEmpty {
      let host = URL(string: cached)?.host
      if (try? await get(cached + "/api.php/provide/vod/?ac=list&pg=1", timeout: 8,
                         allowHTTPHost: host)) != nil { return cached }
    }
    guard let data = try? await get("https://hsck.cc/", timeout: 15),
          let html = String(data: data, encoding: .utf8) else {
      return UserDefaults.standard.string(forKey: "yy-hsck-mirror")
    }
    let re = try? NSRegularExpression(pattern: "https?://[A-Za-z0-9.\\-:_/]+")
    let range = NSRange(html.startIndex..., in: html)
    var candidates: [String] = []
    re?.enumerateMatches(in: html, range: range) { m, _, _ in
      if let m = m, let r = Range(m.range, in: html) {
        var u = String(html[r])
        while u.hasSuffix("/") { u.removeLast() }
        if !u.contains("hsck.cc"), !candidates.contains(u) { candidates.append(u) }
      }
    }
    for c in candidates.prefix(8) {
      // 落地页解析出的候选不探内网/本机地址；验证通过的单主机进 http 白名单
      let host = URL(string: c)?.host?.lowercased() ?? ""
      if host.isEmpty || yyIsPrivateHost(host) { continue }
      if (try? await get(c + "/api.php/provide/vod/?ac=list&pg=1", timeout: 8,
                         allowHTTPHost: host)) != nil {
        UserDefaults.standard.set(c, forKey: "yy-hsck-mirror")
        UserDefaults.standard.set(host, forKey: "yy-hsck-mirror-host")
        return c
      }
    }
    return UserDefaults.standard.string(forKey: "yy-hsck-mirror")
  }

  // 黄果分类照搬官网导航：解析首页频道链接（路由+名称原样），解析不到退已知两频道
  static func huangguoCategories() async -> [YYCategory] {
    let fallback = [YYCategory(id: "ai-duanju", name: "AI短剧", pid: 0),
                    YYCategory(id: "ai-manju", name: "AI漫剧", pid: 0)]
    guard let data = try? await get("https://huangguoai.com/", timeout: 15),
          let html = String(data: data, encoding: .utf8),
          let re = try? NSRegularExpression(
            pattern: "<a[^>]+href=\"/([A-Za-z0-9\\-]+)/\"[^>]*>(.*?)</a>",
            options: [.dotMatchesLineSeparators]) else { return fallback }
    var cats: [YYCategory] = []
    var seen = Set<String>()
    re.enumerateMatches(in: html, range: NSRange(html.startIndex..., in: html)) { m, _, _ in
      guard let m = m, m.numberOfRanges > 2,
            let r1 = Range(m.range(at: 1), in: html),
            let r2 = Range(m.range(at: 2), in: html) else { return }
      let slug = String(html[r1])
      let label = decodeEntities(String(html[r2])
        .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
      let channelWords = ["短剧", "漫剧", "换脸", "魔改", "原创"]
      guard !seen.contains(slug), label.count >= 2, label.count <= 12,
            channelWords.contains(where: { label.contains($0) }) else { return }
      seen.insert(slug)
      cats.append(YYCategory(id: slug, name: label, pid: 0))
    }
    return cats.count >= 2 ? cats : fallback
  }

  // 黄果单频道目录：官网频道页卡片解析，条目全保留不去重
  static func huangguo(route: String, channelName: String, page: Int) async throws -> [YYItem] {
    let url = page == 1 ? "https://huangguoai.com/\(route)/"
                        : "https://huangguoai.com/\(route)/\(page)/"
    let data = try await get(url, timeout: 15)
    guard let html = String(data: data, encoding: .utf8) else { return [] }
    var items: [YYItem] = []
    for (idx, chunk) in html.components(separatedBy: "<div class=\"hg-drama-card\"")
        .dropFirst().enumerated() {
      guard let id = firstMatch(chunk, "data-track-item-id=\"(\\d+)\"")
              ?? firstMatch(chunk, "href=\"/video/(\\d+)/\""),
            let sid = Int(id) else { continue }
      let title = decodeEntities(firstMatch(chunk, "data-track-item-name=\"([^\"]*)\"") ?? "")
      let cover = firstMatch(chunk, "data-src=\"([^\"]+)\"")
        ?? firstMatch(chunk, "<img[^>]+src=\"([^\"]+)\"") ?? ""
      let epText = firstMatch(chunk, "hg-drama-card__episode\">([^<]*)</span>") ?? ""
      let epNum = Int(firstMatch(epText, "(\\d+)集") ?? "0") ?? 0
      let score = firstMatch(chunk, "hg-drama-card__score\">([\\d.]+)分") ?? ""
      let meta = [channelName, score.isEmpty ? "" : "\(score)分", epText]
        .filter { !$0.isEmpty }.joined(separator: " · ")
      items.append(YYItem(id: "hg-\(route)-\(sid)-\(page)-\(idx)",
                          title: title.isEmpty ? "（无标题）" : title,
                          cover: cover, meta: meta,
                          episodes: [], dramaId: sid, dramaEps: max(epNum, 1)))
    }
    return items
  }

  // 黄果取流：官网公开访客播放接口 + hg-play 转发层修清单类型（同 v2.7.15）
  static func huangguoStream(dramaId: Int, episode: Int) async throws -> String {
    let official = episode > 1
      ? "https://huangguoai.com/video/\(dramaId)/ep-\(episode)/"
      : "https://huangguoai.com/video/\(dramaId)/"
    guard let u = URL(string: "https://huangguoai.com/api/videos/\(dramaId)/episodes/\(episode)/playback")
    else { throw URLError(.badURL) }
    var req = URLRequest(url: u, timeoutInterval: 15)
    req.httpMethod = "POST"
    req.httpBody = Data("{}".utf8)
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue(YY_UA, forHTTPHeaderField: "User-Agent")
    req.setValue(official, forHTTPHeaderField: "Referer")
    let (data, _) = try await URLSession.shared.data(for: req)
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let d = obj["data"] as? [String: Any],
          let streams = d["streams"] as? [String: Any],
          let main = streams["main"] as? String, !main.isEmpty else {
      throw URLError(.badServerResponse)
    }
    let enc = main.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? main
    return "https://hg-play.ijw90000.workers.dev/p?u=" + enc
  }

  // 图片：接口返回链接全保留，不按域名过滤
  static func photos(tag: String) async throws -> [String] {
    let data = try await get("https://nsfw-api-p302.onrender.com/r/image/\(tag)", timeout: 30)
    guard let arr = try JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
    return arr.compactMap { $0 as? String }
  }

  static func firstMatch(_ s: String, _ pattern: String) -> String? {
    guard let re = try? NSRegularExpression(pattern: pattern),
          let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
          m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: s) else { return nil }
    return String(s[r])
  }
  static func decodeEntities(_ s: String) -> String {
    s.replacingOccurrences(of: "&amp;", with: "&")
      .replacingOccurrences(of: "&lt;", with: "<")
      .replacingOccurrences(of: "&gt;", with: ">")
      .replacingOccurrences(of: "&quot;", with: "\"")
      .replacingOccurrences(of: "&#39;", with: "'")
      .trimmingCharacters(in: .whitespaces)
  }
}

// MARK: - 全屏播放层（AVPlayerLayer aspectFill 铺满）

struct YYPlayerLayerView: UIViewRepresentable {
  let player: AVPlayer?
  let fill: Bool
  final class LayerView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
  }
  func makeUIView(context: Context) -> LayerView {
    let v = LayerView()
    v.backgroundColor = .black
    v.playerLayer.player = player
    v.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    return v
  }
  func updateUIView(_ v: LayerView, context: Context) {
    if v.playerLayer.player !== player { v.playerLayer.player = player }
    v.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
  }
}

// MARK: - 共用播放器（横屏全屏铺满 + 自动连播）

struct YYPlayerView: View {
  let queue: [YYItem]              // 目录顺序，连播按此推进
  @Environment(\.dismiss) var dismiss
  @AppStorage("yy-auto-next") private var autoNext = true
  @State private var queueIndex: Int
  @State private var player: AVPlayer?
  @State private var epIndex = 0
  @State private var started = false
  @State private var loading = false
  @State private var errMsg = ""
  @State private var fillScreen = true
  @State private var showControls = true
  @State private var showEpisodes = false
  @State private var isPlaying = false
  @State private var curTime: Double = 0
  @State private var duration: Double = 0
  @State private var timeObserver: Any?
  @State private var hideTask: Task<Void, Never>?
  @State private var playGen = 0
  @State private var exited = false
  @State private var buffering = false        // 真实缓冲状态，不黑屏假播
  @State private var notice = ""
  @State private var noticeTask: Task<Void, Never>?
  @State private var showShare = false
  @State private var observations: [NSKeyValueObservation] = []
  @State private var currentURLStr = ""
  @State private var downloading = false
  @State private var downloaded = false
  @State private var pendingRestore: Double = 0
  @State private var lastSavedAt: Double = -1
  @State private var wasPlayingBeforeInterruption = false
  @State private var watchdogTask: Task<Void, Never>?

  init(queue: [YYItem], startIndex: Int) {
    self.queue = queue
    _queueIndex = State(initialValue: min(max(startIndex, 0), max(queue.count - 1, 0)))
  }

  var item: YYItem {
    queue[min(max(queueIndex, 0), max(queue.count - 1, 0))]
  }
  var epCount: Int { item.dramaId > 0 ? item.dramaEps : item.episodes.count }
  func epName(_ i: Int) -> String {
    if item.dramaId > 0 { return "第\(i + 1)集" }
    guard item.episodes.indices.contains(i) else { return "" }  // 连播切条瞬间不越界
    return item.episodes[i].name
  }
  var hasNext: Bool { epIndex + 1 < epCount || queueIndex + 1 < queue.count }

  var body: some View {
    GeometryReader { geo in
      ZStack {
        Color.black
        YYPlayerLayerView(player: player, fill: fillScreen)
        // 点画面显隐控制条
        Color.clear.contentShape(Rectangle())
          .onTapGesture { toggleControls() }
        if loading {
          ProgressView(buffering ? "缓冲中…" : "取流中…")
            .foregroundColor(.white).tint(.white)
        } else if started && buffering && !isPlaying {
          ProgressView("缓冲中…").foregroundColor(.white).tint(.white)
        } else if !started {
          Button { Task { await play(epIndex) } } label: {
            VStack(spacing: 12) {
              Image(systemName: "play.circle.fill")
                .font(.system(size: 84)).foregroundColor(.white).shadow(radius: 8)
              Text("点击播放").font(.system(size: 20, weight: .bold)).foregroundColor(.white)
              if !errMsg.isEmpty {
                Text(errMsg).font(.system(size: 13)).foregroundColor(.red)
                  .multilineTextAlignment(.center).padding(.horizontal, 24)
              }
            }
          }
        }
        if showControls { controlOverlay(geo: geo) }
        if showEpisodes { episodePanel(geo: geo) }
        if !notice.isEmpty {
          VStack {
            Spacer()
            Text(notice).font(.system(size: 13, weight: .semibold))
              .foregroundColor(.white)
              .padding(.horizontal, 14).padding(.vertical, 8)
              .background(Color.black.opacity(0.75)).cornerRadius(10)
              .padding(.bottom, geo.safeAreaInsets.bottom + 64)
          }
        }
      }
      .frame(width: geo.size.width, height: geo.size.height)
    }
    .ignoresSafeArea()
    .background(Color.black.ignoresSafeArea())
    .statusBarHidden(!showControls)
    .sheet(isPresented: $showShare) {
      if let u = URL(string: yyOriginalURL(item: item, epIndex: epIndex)) {
        YYActivityView(items: [item.title, u])
      }
    }
    .onAppear {
      YYOrientation.lock(.landscape)
      YYAudio.activate()  // 静音键下也要有声
      if player == nil && !started {
        Task { await play(savedEpisode()) }  // 位置恢复：上次集+秒
      }
      scheduleHide()
    }
    .onDisappear {
      savePosition()
      exited = true; playGen += 1
      hideTask?.cancel(); noticeTask?.cancel(); watchdogTask?.cancel()
      player?.pause()
      removeTimeObserver()
      observations.forEach { $0.invalidate() }; observations = []
      YYAudio.deactivate()
      YYOrientation.lock(.portrait)
    }
    .onReceive(NotificationCenter.default.publisher(
        for: AVAudioSession.interruptionNotification)) { note in
      // 来电等打断：暂停并记住状态，打断结束且系统允许才续播
      guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
      if type == .began {
        wasPlayingBeforeInterruption = isPlaying
        player?.pause(); isPlaying = false
      } else if type == .ended {
        let opts = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
          .map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? []
        if wasPlayingBeforeInterruption && opts.contains(.shouldResume) && !exited {
          YYAudio.activate(); player?.play()
        }
        wasPlayingBeforeInterruption = false
      }
    }
    .onReceive(NotificationCenter.default.publisher(
        for: .AVPlayerItemPlaybackStalled)) { note in
      guard let stalled = note.object as? AVPlayerItem,
            stalled === player?.currentItem else { return }
      buffering = true; showControls = true  // 卡住明示缓冲，不假装在播
    }
    .onReceive(NotificationCenter.default.publisher(
        for: .AVPlayerItemDidPlayToEndTime)) { note in
      guard let ended = note.object as? AVPlayerItem,
            ended === player?.currentItem else { return }
      isPlaying = false; buffering = false
      clearPosition(item: item, ep: epIndex)  // 播完清位置，下次从头
      if autoNext { playNext() } else { started = false }
    }
    .onReceive(NotificationCenter.default.publisher(
        for: .AVPlayerItemFailedToPlayToEndTime)) { note in
      guard let failed = note.object as? AVPlayerItem,
            failed === player?.currentItem else { return }
      // 流坏了明示重试，不黑屏假装在播
      isPlaying = false; started = false; loading = false; buffering = false
      errMsg = "这一集播放失败（源站流不可用），点大按钮重试或选下一集"
      showControls = true
    }
  }

  // 控制条避开刘海/底部横条安全区，画面本身铺满全屏
  func controlOverlay(geo: GeometryProxy) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 14) {
        Button("‹ 返回") { exit() }
          .foregroundColor(.white).font(.system(size: 16, weight: .semibold))
        Text(item.title).lineLimit(1).foregroundColor(.white)
          .font(.system(size: 15, weight: .bold))
        Text(epCount > 0 ? epName(epIndex) : "")
          .foregroundColor(.white.opacity(0.7)).font(.system(size: 13))
        Spacer()
        Toggle("连播", isOn: $autoNext)
          .toggleStyle(.switch).tint(HQ_ACCENT)
          .foregroundColor(.white).font(.system(size: 13))
          .fixedSize()
        Button(fillScreen ? "铺满" : "完整") { fillScreen.toggle() }
          .foregroundColor(.white).font(.system(size: 13, weight: .semibold))
        Button("复制") { copyOriginal() }
          .foregroundColor(.white).font(.system(size: 13, weight: .semibold))
        Button("分享") { showShare = true }
          .foregroundColor(.white).font(.system(size: 13, weight: .semibold))
        Button(downloading ? "下载中" : (downloaded ? "已下载" : "下载")) {
          toggleDownload()
        }
        .foregroundColor(.white).font(.system(size: 13, weight: .semibold))
        .disabled(downloading)
      }
      .padding(.horizontal, 16)
      .padding(.top, geo.safeAreaInsets.top + 8)
      .padding(.bottom, 10)
      .background(LinearGradient(colors: [.black.opacity(0.65), .clear],
                                 startPoint: .top, endPoint: .bottom))
      Spacer()
      HStack(spacing: 14) {
        Button {
          // 以播放器真实状态为准，不盲目翻转 isPlaying 造成假播显示
          if player?.timeControlStatus == .playing {
            player?.pause(); isPlaying = false; savePosition()
          } else {
            YYAudio.activate(); player?.play()
          }
          scheduleHide()
        } label: {
          Image(systemName: isPlaying ? "pause.fill" : "play.fill")
            .font(.system(size: 22)).foregroundColor(.white)
        }
        Text(timeText(curTime)).foregroundColor(.white).font(.system(size: 12))
        Slider(value: Binding(get: { curTime },
                              set: { v in
                                curTime = v
                                player?.seek(to: CMTime(seconds: v, preferredTimescale: 600))
                              }),
               in: 0...max(duration, 1))
          .tint(HQ_ACCENT)
        Text(timeText(duration)).foregroundColor(.white).font(.system(size: 12))
        if epCount > 1 {
          Button("选集") { showEpisodes.toggle() }
            .foregroundColor(.white).font(.system(size: 14, weight: .semibold))
        }
        Button("下一条") { playNext() }
          .foregroundColor(hasNext ? .white : .white.opacity(0.35))
          .font(.system(size: 14, weight: .semibold)).disabled(!hasNext)
      }
      .padding(.horizontal, 16)
      .padding(.top, 10)
      .padding(.bottom, geo.safeAreaInsets.bottom + 10)
      .background(LinearGradient(colors: [.clear, .black.opacity(0.65)],
                                 startPoint: .top, endPoint: .bottom))
    }
    .padding(.leading, geo.safeAreaInsets.leading)
    .padding(.trailing, geo.safeAreaInsets.trailing)
  }

  func episodePanel(geo: GeometryProxy) -> some View {
    HStack {
      Spacer()
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], spacing: 8) {
          ForEach(0..<epCount, id: \.self) { i in
            Button(epName(i)) {
              showEpisodes = false
              Task { await play(i) }
            }
            .font(.system(size: 13, weight: i == epIndex && started ? .bold : .regular))
            .foregroundColor(i == epIndex && started ? HQ_BG1 : .white)
            .padding(.vertical, 8).frame(maxWidth: .infinity)
            .background(i == epIndex && started ? HQ_ACCENT : Color.white.opacity(0.15))
            .cornerRadius(8)
          }
        }.padding(12)
      }
      .frame(width: min(geo.size.width * 0.45, 380))
      .background(Color.black.opacity(0.8))
      .padding(.trailing, geo.safeAreaInsets.trailing)
    }
  }

  func timeText(_ s: Double) -> String {
    guard s.isFinite, s > 0 else { return "00:00" }
    let t = Int(s)
    return String(format: "%02d:%02d", t / 60, t % 60)
  }

  func toggleControls() {
    showControls.toggle()
    if showControls { scheduleHide() }
  }
  func scheduleHide() {
    hideTask?.cancel()
    hideTask = Task {
      try? await Task.sleep(nanoseconds: 4_000_000_000)
      if !Task.isCancelled { showControls = false; showEpisodes = false }
    }
  }

  func exit() {
    savePosition()
    exited = true; playGen += 1
    player?.pause()
    YYOrientation.lock(.portrait)
    dismiss()
  }

  func showNotice(_ s: String) {
    notice = s
    noticeTask?.cancel()
    noticeTask = Task {
      try? await Task.sleep(nanoseconds: 2_800_000_000)
      if !Task.isCancelled && notice == s { notice = "" }
    }
  }

  func copyOriginal() {
    let s = yyOriginalURL(item: item, epIndex: epIndex)
    guard !s.isEmpty else { showNotice("这一集没有可复制的链接"); return }
    UIPasteboard.general.string = s
    showNotice("已复制\(yyOriginalLabel(item: item))")
    scheduleHide()
  }

  func toggleDownload() {
    scheduleHide()
    if downloaded {
      YYDownloads.delete(currentURLStr)
      downloaded = false
      showNotice("已删除离线文件")
      return
    }
    guard !currentURLStr.isEmpty else { showNotice("取流完成后再下载"); return }
    guard YYDownloads.isDownloadable(currentURLStr) else {
      showNotice("该源是流媒体（m3u8），暂不支持离线下载")
      return
    }
    downloading = true
    let remote = currentURLStr
    Task {
      do {
        _ = try await YYDownloads.download(remote)
        if remote == currentURLStr { downloaded = true }
        showNotice("下载完成，下次播放自动用离线文件")
      } catch {
        showNotice("下载失败，检查网络后重试")
      }
      downloading = false
    }
  }

  // MARK: 位置恢复（集号 + 秒数，本机 UserDefaults）

  func itemKey(_ it: YYItem) -> String {
    it.dramaId > 0 ? "hg-\(it.dramaId)" : "t-\(yyHash(it.title))"
  }
  func savedEpisode() -> Int {
    let v = UserDefaults.standard.integer(forKey: "yy-last-ep-\(itemKey(item))")
    return min(max(v, 0), max(epCount - 1, 0))
  }
  func savedPosition(item it: YYItem, ep: Int) -> Double {
    UserDefaults.standard.double(forKey: "yy-pos-\(itemKey(it))-\(ep)")
  }
  func savePosition() {
    guard started, curTime > 5 else { return }
    let key = "yy-pos-\(itemKey(item))-\(epIndex)"
    if duration > 0 && curTime > duration - 10 {
      UserDefaults.standard.removeObject(forKey: key)
    } else {
      UserDefaults.standard.set(curTime, forKey: key)
    }
  }
  func clearPosition(item it: YYItem, ep: Int) {
    UserDefaults.standard.removeObject(forKey: "yy-pos-\(itemKey(it))-\(ep)")
  }

  // 连播：先下一集，集播完按目录顺序下一条
  func playNext() {
    if epIndex + 1 < epCount {
      Task { await play(epIndex + 1) }
    } else if queueIndex + 1 < queue.count {
      savePosition()  // 先存旧条位置，再切条，防存到下一条头上
      queueIndex += 1
      epIndex = 0  // 同步归零，渲染下一条时不拿旧集号
      curTime = 0; duration = 0
      Task { await play(0) }
    } else {
      started = false
    }
  }

  func play(_ i: Int) async {
    guard epCount > 0, i >= 0, i < epCount else {
      errMsg = "这一条没有可播地址"
      started = false
      return
    }
    savePosition()  // 切集/连播前存旧位置
    epIndex = i; loading = true; buffering = true; errMsg = ""
    isPlaying = false
    playGen += 1; let gen = playGen
    let target = item
    UserDefaults.standard.set(i, forKey: "yy-last-ep-\(itemKey(target))")
    do {
      let urlStr: String
      if target.dramaId > 0 {
        urlStr = try await YYNet.huangguoStream(dramaId: target.dramaId, episode: i + 1)
      } else {
        urlStr = target.episodes[i].url
      }
      // 取流期间已退出/切集：旧结果不许覆盖新播放（防退出后后台出声、串集）
      guard !exited, gen == playGen else { return }
      guard let remote = URL(string: urlStr), yyMediaURLAllowed(remote)
      else { throw URLError(.badURL) }
      currentURLStr = urlStr
      downloaded = YYDownloads.localURL(for: urlStr) != nil
      let playURL = YYDownloads.localURL(for: urlStr) ?? remote  // 有离线文件优先离线
      removeTimeObserver()
      observations.forEach { $0.invalidate() }; observations = []
      watchdogTask?.cancel()
      let playerItem = AVPlayerItem(url: playURL)
      let p = AVPlayer(playerItem: playerItem)
      player = p
      started = true
      curTime = 0; duration = 0; lastSavedAt = -1
      pendingRestore = savedPosition(item: target, ep: i)
      if pendingRestore > 10 {
        showNotice("已恢复到\(epName(i)) \(timeText(pendingRestore))")
      }
      // 播放状态监听：状态/缓冲/真实播放三路，黑屏假播改为明示
      observations.append(playerItem.observe(\.status, options: [.new]) { it, _ in
        DispatchQueue.main.async {
          guard gen == playGen, !exited else { return }
          if it.status == .failed {
            isPlaying = false; started = false; loading = false; buffering = false
            errMsg = "这一集播放失败（\(it.error?.localizedDescription ?? "源站流不可用")），点大按钮重试或选下一集"
            showControls = true
          } else if it.status == .readyToPlay {
            loading = false
            let d = it.duration.seconds
            if d.isFinite { duration = d }
            if pendingRestore > 10,
               duration == 0 || pendingRestore < duration - 15 {
              let to = pendingRestore
              p.seek(to: CMTime(seconds: to, preferredTimescale: 600))
              curTime = to
            }
            pendingRestore = 0
          }
        }
      })
      observations.append(p.observe(\.timeControlStatus, options: [.new]) { pl, _ in
        DispatchQueue.main.async {
          guard gen == playGen, !exited else { return }
          switch pl.timeControlStatus {
          case .playing:
            isPlaying = true; buffering = false; loading = false
          case .waitingToPlayAtSpecifiedRate:
            isPlaying = false; buffering = true
          case .paused:
            isPlaying = false; buffering = false
          @unknown default:
            break
          }
        }
      })
      observations.append(playerItem.observe(\.isPlaybackBufferEmpty,
                                             options: [.new]) { it, _ in
        DispatchQueue.main.async {
          guard gen == playGen, !exited else { return }
          if it.isPlaybackBufferEmpty && p.timeControlStatus != .paused {
            buffering = true
          }
        }
      })
      timeObserver = p.addPeriodicTimeObserver(
        forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { t in
        guard gen == playGen else { return }
        curTime = t.seconds
        if let d = p.currentItem?.duration.seconds, d.isFinite { duration = d }
        if curTime - lastSavedAt >= 5 { lastSavedAt = curTime; savePosition() }
      }
      YYAudio.activate()
      p.play()
      // 看门狗：25 秒仍在等数据且一帧未播，明示失败不无限黑屏转圈
      watchdogTask = Task {
        try? await Task.sleep(nanoseconds: 25_000_000_000)
        guard !Task.isCancelled, gen == playGen, !exited, started,
              curTime < 1,
              player?.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
        player?.pause()
        isPlaying = false; started = false; loading = false; buffering = false
        errMsg = "加载超时（源站无响应或网络太慢），点大按钮重试或选下一集"
        showControls = true
      }
      scheduleHide()
    } catch {
      guard !exited, gen == playGen else { return }
      errMsg = "取流失败，点大按钮重试"
      started = false
      isPlaying = false
      buffering = false
      if gen == playGen { loading = false }
    }
  }

  func removeTimeObserver() {
    if let o = timeObserver { player?.removeTimeObserver(o); timeObserver = nil }
  }
}

// MARK: - 主页面

struct HQYingYinPage: View {
  @State private var tab = "黄果短剧"
  @State private var items: [YYItem] = []
  @State private var page = 1
  @State private var loading = false
  @State private var errMsg = ""
  @State private var keyword = ""
  @State private var filmSource = "量子"
  @State private var photoTag = YY_PHOTO_TAGS[0].tag
  @State private var photoUrls: [String] = []
  @State private var playing: YYItem?
  @State private var bigPhoto: String?
  @State private var shareBox: YYPhotoBox?
  @State private var categories: [YYCategory] = []
  @State private var selectedCat: String?      // MacCMS type_id；黄果频道路由；nil=全部
  @State private var catCache: [String: [YYCategory]] = [:]
  @State private var loadGen = 0               // 切页签/分类/搜索竞态守卫，旧请求不覆盖新页

  var body: some View {
    VStack(spacing: 0) {
      // 8 页签 4 列两行全显，不用横滑
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
        ForEach(YY_TABS, id: \.self) { t in
          Button(t) { switchTab(t) }
            .font(.system(size: 14 * HQ_FS(), weight: .bold))
            .foregroundColor(tab == t ? HQ_BG1 : HQ_TEXT)
            .padding(.vertical, 9).frame(maxWidth: .infinity)
            .background(tab == t ? HQ_ACCENT : HQ_CARD)
            .cornerRadius(10)
        }
      }.padding(.horizontal, 12).padding(.top, 10)

      if tab == "影视" {
        HStack(spacing: 8) {
          ForEach(["量子", "非凡"], id: \.self) { s in
            Button(s + "源") { filmSource = s; selectedCat = nil; reload() }
              .font(.system(size: 13 * HQ_FS(), weight: .semibold))
              .foregroundColor(filmSource == s ? HQ_BG1 : HQ_TEXT)
              .padding(.horizontal, 14).padding(.vertical, 6)
              .background(filmSource == s ? HQ_ACCENT : HQ_CARD).cornerRadius(8)
          }
          Spacer()
        }.padding(.horizontal, 12).padding(.top, 8)
      }

      // 官网/数据源分类原样横排（层级子分类带 └），全显示不删减
      if tab != "图片", !categories.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            if tab != "黄果短剧" {
              catChip(name: "全部", id: nil)
            }
            ForEach(categories) { c in
              catChip(name: (c.pid != 0 ? "└ " : "") + c.name, id: c.id)
            }
          }.padding(.horizontal, 12).padding(.vertical, 8)
        }
      }

      if tab != "图片" {
        HStack(spacing: 8) {
          TextField("搜索标题", text: $keyword)
            .textFieldStyle(.roundedBorder)
            .onSubmit { reload() }
          Button("搜索") { reload() }.foregroundColor(HQ_ACCENT)
          Button("刷新") { keyword = ""; reload() }.foregroundColor(HQ_ACCENT)
        }.padding(.horizontal, 12).padding(.top, 8)
      }

      if tab == "图片" {
        photoGrid
      } else {
        itemGrid
      }
    }
    .onAppear { if items.isEmpty { reload() } }
    .fullScreenCover(item: $playing) { item in
      YYPlayerView(queue: items,
                   startIndex: items.firstIndex(where: { $0.id == item.id }) ?? 0)
    }
    .fullScreenCover(item: Binding(get: { bigPhoto.map { YYPhotoBox(url: $0) } },
                                   set: { bigPhoto = $0?.url })) { box in
      ZStack {
        Color.black.ignoresSafeArea()
        YYCachedImage(
          urlString: box.url.replacingOccurrences(of: "/460/", with: "/1280/"),
          contentMode: .fit)
        VStack {
          HStack(spacing: 16) {
            Button("‹ 返回") { bigPhoto = nil }
              .foregroundColor(.white).font(.system(size: 16, weight: .semibold))
            Spacer()
            Button("复制链接") { UIPasteboard.general.string = box.url }
              .foregroundColor(.white).font(.system(size: 14, weight: .semibold))
            Button("分享") { shareBox = YYPhotoBox(url: box.url) }
              .foregroundColor(.white).font(.system(size: 14, weight: .semibold))
          }.padding()
          Spacer()
        }
      }
      .sheet(item: $shareBox) { box in
        if let u = URL(string: box.url) { YYActivityView(items: [u]) }
      }
    }
  }

  func catChip(name: String, id: String?) -> some View {
    Button(name) {
      selectedCat = id
      reload()
    }
    .font(.system(size: 13 * HQ_FS(), weight: .semibold))
    .foregroundColor(selectedCat == id ? HQ_BG1 : HQ_TEXT)
    .padding(.horizontal, 12).padding(.vertical, 6)
    .background(selectedCat == id ? HQ_ACCENT : HQ_CARD).cornerRadius(8)
  }

  var itemGrid: some View {
    ScrollView {
      if loading && items.isEmpty {
        ProgressView("加载中…").padding(.top, 60)
      } else if items.isEmpty {
        VStack(spacing: 10) {
          Text(errMsg.isEmpty ? "暂无内容" : errMsg).foregroundColor(HQ_TEXT.opacity(0.7))
          Button("重试") { reload() }.foregroundColor(HQ_ACCENT)
        }.padding(.top, 60)
      } else {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10)], spacing: 12) {
          ForEach(items) { item in
            Button { playing = item } label: {
              VStack(alignment: .leading, spacing: 5) {
                ZStack {
                  RoundedRectangle(cornerRadius: 10).fill(HQ_CARD)
                    .frame(height: 130)
                  if !item.cover.isEmpty {
                    YYCachedImage(urlString: item.cover)
                      .frame(height: 130).clipped().cornerRadius(10)
                  } else {
                    Text(item.title).font(.system(size: 14, weight: .bold))
                      .foregroundColor(HQ_ACCENT).multilineTextAlignment(.center)
                      .padding(8).lineLimit(4)
                  }
                  Image(systemName: "play.circle.fill")
                    .font(.system(size: 30)).foregroundColor(.white.opacity(0.9))
                    .shadow(radius: 4)
                }
                Text(item.title).font(.system(size: 13 * HQ_FS(), weight: .semibold))
                  .foregroundColor(HQ_TEXT).lineLimit(2)
                  .multilineTextAlignment(.leading)
                if !item.meta.isEmpty {
                  Text(item.meta).font(.system(size: 11 * HQ_FS()))
                    .foregroundColor(HQ_TEXT.opacity(0.6)).lineLimit(1)
                }
              }
            }
            // 长按复制与播放页口径一致：黄果原站链接 / MacCMS 播放链接
            .contextMenu {
              Button("复制\(yyOriginalLabel(item: item))") {
                UIPasteboard.general.string = yyOriginalURL(item: item, epIndex: 0)
              }
              Button("复制标题") { UIPasteboard.general.string = item.title }
              if !item.cover.isEmpty {
                Button("复制封面链接") { UIPasteboard.general.string = item.cover }
              }
            }
          }
        }.padding(12)
        Button(loading ? "加载中…" : "加载更多") { loadMore() }
          .foregroundColor(HQ_ACCENT).padding(.bottom, 20).disabled(loading)
      }
    }
  }

  var photoGrid: some View {
    VStack(spacing: 0) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(YY_PHOTO_TAGS, id: \.tag) { t in
            Button(t.label) { photoTag = t.tag; loadPhotos() }
              .font(.system(size: 13 * HQ_FS(), weight: .semibold))
              .foregroundColor(photoTag == t.tag ? HQ_BG1 : HQ_TEXT)
              .padding(.horizontal, 12).padding(.vertical, 6)
              .background(photoTag == t.tag ? HQ_ACCENT : HQ_CARD).cornerRadius(8)
          }
        }.padding(.horizontal, 12).padding(.vertical, 8)
      }
      ScrollView {
        if loading && photoUrls.isEmpty {
          ProgressView("加载中…").padding(.top, 60)
        } else if photoUrls.isEmpty {
          VStack(spacing: 10) {
            Text(errMsg.isEmpty ? "暂无图片" : errMsg).foregroundColor(HQ_TEXT.opacity(0.7))
            Button("重试") { loadPhotos() }.foregroundColor(HQ_ACCENT)
          }.padding(.top, 60)
        } else {
          LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8),
                              GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(Array(photoUrls.enumerated()), id: \.offset) { _, u in
              Button { bigPhoto = u } label: {
                ZStack {
                  HQ_CARD
                  YYCachedImage(urlString: u)
                }
                .frame(height: 150).clipped().cornerRadius(8)
              }
              .contextMenu {
                Button("复制图片链接") { UIPasteboard.general.string = u }
              }
            }
          }.padding(12)
        }
      }
    }
  }

  func switchTab(_ t: String) {
    tab = t; keyword = ""; selectedCat = nil; categories = []
    if t == "图片" {
      loadGen += 1; loading = false  // 作废在途的视频列表请求
      if photoUrls.isEmpty { loadPhotos() }
    } else { reload() }
  }

  func reload() {
    loadGen += 1; let gen = loadGen
    page = 1; items = []; loading = true
    Task {
      await loadCategories(gen: gen)
      guard gen == loadGen else { return }
      await load(page: 1, append: false, gen: gen)
    }
  }
  func loadMore() {
    guard !loading else { return }
    loading = true
    let gen = loadGen; let next = page + 1
    Task {
      // 成功才推进页码，失败重试还是同一页不跳页丢内容
      if await load(page: next, append: true, gen: gen) { page = next }
    }
  }

  // 当前源的 API 地址（黄色仓库先解析镜像）
  func currentApi() async -> String? {
    switch tab {
    case "黄色仓库":
      guard let mirror = await YYNet.hsckMirror() else { return nil }
      return mirror + "/api.php/provide/vod/"
    case "影视":
      return YY_MACCMS[filmSource]?.api
    default:
      return YY_MACCMS[tab]?.api
    }
  }

  func loadCategories(gen: Int) async {
    let tabSnap = tab; let filmSnap = filmSource
    let cacheKey = tabSnap == "影视" ? "影视-\(filmSnap)" : tabSnap
    if let cached = catCache[cacheKey] {
      if gen == loadGen { categories = cached }
    } else if tabSnap == "黄果短剧" {
      let cats = await YYNet.huangguoCategories()
      catCache[cacheKey] = cats
      if gen == loadGen { categories = cats }
    } else if let api = await currentApi(),
              let cats = try? await YYNet.maccmsCategories(api: api) {
      catCache[cacheKey] = cats
      if gen == loadGen { categories = cats }
    }
    guard gen == loadGen else { return }
    // 黄果默认进官网第一个频道；MacCMS 默认「全部」
    if tab == "黄果短剧", selectedCat == nil {
      selectedCat = categories.first?.id
    }
  }

  @discardableResult
  func load(page p: Int, append: Bool, gen: Int) async -> Bool {
    loading = true; errMsg = ""
    // 入参快照：等待期间切页签/改搜索不串源
    let tabSnap = tab; let catSnap = selectedCat; let kwSnap = keyword
    let catsSnap = categories
    do {
      let got: [YYItem]
      if tabSnap == "黄果短剧" {
        let route = catSnap ?? catsSnap.first?.id ?? "ai-duanju"
        let name = catsSnap.first(where: { $0.id == route })?.name ?? "AI短剧"
        got = try await YYNet.huangguo(route: route, channelName: name, page: p)
      } else {
        guard let api = await currentApi() else {
          throw NSError(domain: "yy", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "黄色仓库镜像解析失败，稍后重试"])
        }
        got = try await YYNet.maccms(api: api, page: p, keyword: kwSnap, typeId: catSnap)
      }
      guard gen == loadGen else { return false }
      // 不过滤不去重：接口返回多少显示多少，id 加页内序号防重复键
      let stamped = got.enumerated().map { i, it -> YYItem in
        var c = it
        c.id = "\(it.id)-p\(p)-\(i)-\(items.count + i)"
        return c
      }
      if append { items += stamped } else { items = stamped }
      if got.isEmpty && !append { errMsg = "这个源暂时没返回内容，点刷新重试" }
      loading = false
      return true
    } catch {
      guard gen == loadGen else { return false }
      if !append { errMsg = "加载失败：\((error as NSError).localizedDescription)" }
      else { errMsg = "加载更多失败，再点一次重试" }
      loading = false
      return false
    }
  }

  func loadPhotos() {
    loadGen += 1; let gen = loadGen; let tagSnap = photoTag
    loading = true; errMsg = ""
    Task {
      do {
        let urls = try await YYNet.photos(tag: tagSnap)
        if gen == loadGen { photoUrls = urls }
      } catch {
        if gen == loadGen { errMsg = "图片接口加载失败，点重试" }
      }
      if gen == loadGen { loading = false }
    }
  }
}

struct YYPhotoBox: Identifiable { let url: String; var id: String { url } }
