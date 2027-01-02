import SwiftUI
import WebKit
import PhotosUI
import LocalAuthentication
import UserNotifications
import WidgetKit
import Vision
import UIKit
import UniformTypeIdentifiers

// 大明总部 iOS 设计：深蓝金（照 dm.vi.gs 总部配色 #1b3573→#060d22 + 金 #d4af37）
// 六页签(大楼/成员/任务/产品/额度/设置)对齐安卓：顶栏数据源卡+三统计常驻，大楼页夜景楼层+原首页功能
// 产品进入：原生模块(智仓/油管家)全屏进入、左上角悬浮「⌂总部」返回；网页产品内嵌 WKWebView 带顶栏返回+刷新
// 各产品保持原色原布局，总部壳只做入口，不改产品内部

let HQ_NAVY = Color(red: 0.106, green: 0.208, blue: 0.451)
let HQ_DARK = Color(red: 0.024, green: 0.051, blue: 0.133)
let HQ_GOLD = Color(red: 0.831, green: 0.686, blue: 0.216)
let HQ_VERSION = "1.11.2"
let HQ_LOGO = ["zc":"ZCIcon","fu":"FUIcon","ku":"logo-ku","so":"logo-so","jk":"logo-jk","bl":"logo-bl","fy":"logo-fy","lk":"logo-lk","fs":"logo-fs","zb":"logo-zb","mx":"logo-mx","dh":"logo-dh","dj":"logo-dj","m":"logo-m","tools":"logo-tools","records":"logo-records","chama":"logo-chama","switch":"logo-muse"]
// 主题：0深蓝金 1浅色 2深色；字体缩放存本机
// 主题/字号内存缓存：body 里九百处调用不再每次读 UserDefaults；设置变更经通知刷新缓存即时生效
enum HQStyleCache {
  static var theme = UserDefaults.standard.integer(forKey: "hq-theme")
  static var fs: CGFloat = { let v = UserDefaults.standard.double(forKey: "hq-font-scale"); return v == 0 ? 1 : CGFloat(v) }()
  static func refresh() {
    theme = UserDefaults.standard.integer(forKey: "hq-theme")
    let v = UserDefaults.standard.double(forKey: "hq-font-scale"); fs = v == 0 ? 1 : CGFloat(v)
  }
  static let observer: NSObjectProtocol = NotificationCenter.default.addObserver(
    forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { _ in HQStyleCache.refresh() }
}
func HQ_THEME() -> Int { _ = HQStyleCache.observer; return HQStyleCache.theme }
func HQ_FS() -> CGFloat { _ = HQStyleCache.observer; return HQStyleCache.fs }
var HQ_BG1: Color { HQ_THEME()==1 ? Color(red:0.96,green:0.97,blue:1) : (HQ_THEME()==2 ? Color.black : HQ_NAVY) }
var HQ_BG2: Color { HQ_THEME()==1 ? Color(red:0.90,green:0.93,blue:0.98) : (HQ_THEME()==2 ? Color(red:0.08,green:0.08,blue:0.10) : HQ_DARK) }
var HQ_TEXT: Color { HQ_THEME()==1 ? Color(red:0.08,green:0.12,blue:0.25) : .white }
var HQ_CARD: Color { HQ_THEME()==1 ? Color.white.opacity(0.85) : (HQ_THEME()==2 ? Color.white.opacity(0.10) : Color.white.opacity(0.12)) }
var HQ_ACCENT: Color { HQ_THEME()==1 ? Color(red:0.65,green:0.48,blue:0.05) : HQ_GOLD }

// 启动/解锁背景：姐妹合照（竖版 group2-vertical，正式锁脸版到位后换同名图即可）；图缺失时深蓝兜底不崩
// 合照降采样缓存：解锁背景与首页横滑共用，避免原图解码与实时模糊
enum HQPhotoCache {
  private static var cache: [String: UIImage] = [:]
  static func thumb(_ name: String, maxWidth: CGFloat) -> UIImage? {
    let key = name + "@" + String(Int(maxWidth))
    if let c = cache[key] { return c }
    guard let img = UIImage(named: name), img.size.width > maxWidth else {
      if let img = UIImage(named: name) { cache[key] = img; return img }
      return nil
    }
    let scale = maxWidth / img.size.width
    let size = CGSize(width: maxWidth, height: img.size.height * scale)
    let out = UIGraphicsImageRenderer(size: size).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
    cache[key] = out
    return out
  }
}
struct HQLaunchBackground: View {
  var body: some View {
    GeometryReader { geo in
      ZStack {
        HQ_DARK
        if let bg = HQPhotoCache.thumb("group2-vertical", maxWidth: 72),
           let fg = HQPhotoCache.thumb("group2-vertical", maxWidth: 900) {
          // 预降采样小图放大铺满打底（观感同模糊，无实时 blur 成本）+ 合照完整居中，不裁脸
          Image(uiImage: bg).resizable().interpolation(.high).scaledToFill()
            .frame(width: geo.size.width, height: geo.size.height).clipped()
            .overlay(Color.black.opacity(0.25))
          Image(uiImage: fg).resizable().scaledToFit()
            .frame(width: geo.size.width)
        }
        LinearGradient(colors: [.clear, .clear, Color.black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
      }
    }.ignoresSafeArea()
  }
}

struct HQProduct: Identifiable {
  let id: String; let name: String; let icon: String; let kind: String // native-zc native-fu web soon
  let url: String; let note: String
}
struct HQSection: Identifiable { let id: String; let title: String; let items: [HQProduct] }

let HQ_SECTIONS: [HQSection] = [
  HQSection(id: "work", title: "工地业务", items: [
    HQProduct(id: "zc", name: "智仓管家", icon: "📦", kind: "native-zc", url: "", note: "原生"),
    HQProduct(id: "fu", name: "油管家", icon: "⛽", kind: "native-fu", url: "", note: "原生"),
    HQProduct(id: "so", name: "物资搜索", icon: "🔍", kind: "web", url: "https://so.vi.gs", note: "网页版"),
    HQProduct(id: "ku", name: "智仓销售版", icon: "🏪", kind: "web", url: "https://ku.vi.gs", note: "网页版"),
    HQProduct(id: "rain", name: "降雨量", icon: "🌧️", kind: "rain", url: "", note: "下雨才提醒"),
    HQProduct(id: "tasks", name: "提醒任务", icon: "📌", kind: "tasks", url: "", note: "小组件同步"),
    HQProduct(id: "containers", name: "集装箱到货", icon: "🚢", kind: "containers", url: "", note: "编号记录"),
    HQProduct(id: "nas", name: "NAS", icon: "🗄️", kind: "nas", url: "", note: "异常才推"),
  ]),
  HQSection(id: "life", title: "生活财务", items: [
    HQProduct(id: "zb", name: "小账本", icon: "📒", kind: "native-module", url: "https://zb.vi.gs/app/", note: "原生·本地账本·对齐v1.81"),
    HQProduct(id: "jk", name: "家康记", icon: "🏥", kind: "native-module", url: "https://jk.vi.gs/App/", note: "原生·云同步·对齐v1.10"),
    HQProduct(id: "mx", name: "密匣", icon: "🔐", kind: "native-module", url: "", note: "原生·对齐安卓v2.0.15"),
    HQProduct(id: "bl", name: "Ai伴侣", icon: "💬", kind: "native-module", url: "https://daming-aibanlv-app.pages.dev/", note: "原生·对齐v16.7"),
  ]),
  HQSection(id: "tools", title: "工具效率", items: [
    HQProduct(id: "fy", name: "快译", icon: "🌐", kind: "native-module", url: "https://fy.vi.gs/h5/", note: "原生·对齐安卓v1.0.16"),
    HQProduct(id: "m", name: "邮箱大师", icon: "✉️", kind: "native-module", url: "", note: "原生·对齐v1.11"),
    HQProduct(id: "lk", name: "灵控", icon: "🖥️", kind: "native-module", url: "https://lk.vi.gs", note: "原生控制端"),
    HQProduct(id: "dh", name: "大明导航", icon: "🧭", kind: "native-module", url: "https://dh.vi.gs", note: "原生目录"),
    HQProduct(id: "yy", name: "Peter影音", icon: "🎞️", kind: "native-module", url: "", note: "原生·黄果/仓库/影视/MV/图片·对齐v2.7.16"),
    HQProduct(id: "dj", name: "大明短剧", icon: "🎬", kind: "native-module", url: "https://dj.vi.gs", note: "原生·个人片库"),
    HQProduct(id: "switch", name: "Muse切号", icon: "🔀", kind: "switch", url: "", note: "网页容器·隔离槽位"),
    HQProduct(id: "qun", name: "模型群聊", icon: "🤖", kind: "native-module", url: "https://qun.vi.gs", note: "原生群聊"),
    HQProduct(id: "tools", name: "大明工具箱", icon: "🧰", kind: "tools", url: "", note: "原生常用工具"),
    HQProduct(id: "records", name: "生活记录", icon: "📓", kind: "records", url: "", note: "原生本地记录"),
    HQProduct(id: "musepage", name: "Muse发布页", icon: "✨", kind: "web", url: "https://muse.vi.gs", note: "网页发布页"),
    HQProduct(id: "dmteam", name: "团队额度墙", icon: "📊", kind: "native-module", url: "https://dmteam.vi.gs", note: "原生额度墙"),
    HQProduct(id: "remotehand", name: "沐葵遥控手", icon: "🖐️", kind: "native-module", url: "https://muse.vi.gs/#remote-hand", note: "iOS说明·安卓遥控"),
  ]),
  HQSection(id: "repos", title: "代码仓（App内登录GitHub）", items: [
    HQProduct(id: "repo-priv", name: "私有源码仓", icon: "🔒", kind: "repo", url: "https://github.com/ijw90000/daming-source-archive", note: "需登录"),
    HQProduct(id: "repo-rel", name: "公开仓", icon: "📂", kind: "repo", url: "https://github.com/ijw90000/daming-releases", note: "公开"),
    HQProduct(id: "repo-hq", name: "总部iOS仓", icon: "🏛️", kind: "repo", url: "https://github.com/ijw90000/daming-hq-ios", note: "公开"),
    HQProduct(id: "repo-zc", name: "智仓iOS仓", icon: "📦", kind: "repo", url: "https://github.com/ijw90000/zhicang-ios", note: "公开"),
    HQProduct(id: "repo-fu", name: "油管家iOS仓", icon: "⛽", kind: "repo", url: "https://github.com/ijw90000/fuel-ios", note: "公开"),
  ]),
]

// 网页视图池：保活最近打开的几个 WKWebView（同一默认数据仓，登录态不变），重开秒显
enum HQWebPool {
  static var views: [String: WKWebView] = [:]
  static var origins: [String: String] = [:]  // poolKey -> 首次加载地址，地址变了不复用旧页
  static var order: [String] = []
  static func take(_ key: String) -> WKWebView? {
    guard let w = views[key] else { return nil }
    order.removeAll { $0 == key }; order.append(key)
    return w
  }
  static func keep(_ key: String, _ w: WKWebView, origin: String = "") {
    views[key] = w; if !origin.isEmpty { origins[key] = origin }
    order.removeAll { $0 == key }; order.append(key)
    while order.count > 3 {
      let old = order.removeFirst(); views[old]?.stopLoading(); views[old] = nil; origins[old] = nil
    }
  }
  // 启动后预热 WebContent 进程，首个网页模块打开更快（不预载任何产品页，不耗流量）
  static var warmed = false
  static func prewarm() {
    guard !warmed else { return }; warmed = true
    let w = WKWebView(frame: .zero)
    w.loadHTMLString("<html></html>", baseURL: nil)
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { _ = w }
  }
}

// blob/data 下载桥：页面点 a[download]/blob 链接时把内容交原生确认保存
// （WKWebView 本身不处理 blob 下载，旧版点了没反应）。上限 20MB。
// http(s) 的 a[download] 同样拦截交原生 startDownload：旧版只认 blob/data，
// 普通链接带 download 属性时 WKWebView 忽略该属性、直接导航离开当前页。
enum HQDownloadBridge {
  static let script = """
  (function(){
    if(window.__hqDownloadBridge) return; window.__hqDownloadBridge = true;
    document.addEventListener('click', function(e){
      var a = e.target && e.target.closest ? e.target.closest('a') : null;
      if(!a || !a.href) return;
      var isBlob = a.href.indexOf('blob:') === 0 || a.href.indexOf('data:') === 0;
      var isHttpDownload = a.hasAttribute('download') &&
        (a.href.indexOf('https://') === 0 || a.href.indexOf('http://') === 0);
      if(!isBlob && !isHttpDownload) return;
      e.preventDefault();
      var name = a.download || 'download.bin';
      if(isHttpDownload){
        window.webkit.messageHandlers.hqDownload.postMessage({url:a.href, name:name});
        return;
      }
      fetch(a.href).then(function(r){ return r.blob(); }).then(function(b){
        if(b.size > 20*1024*1024){ window.webkit.messageHandlers.hqDownload.postMessage({error:'文件超过20MB，未保存'}); return; }
        if(b.size === 0){ window.webkit.messageHandlers.hqDownload.postMessage({error:'下载内容为空，未保存'}); return; }
        var fr = new FileReader();
        fr.onload = function(){
          var s = String(fr.result || '');
          window.webkit.messageHandlers.hqDownload.postMessage({name:name, b64:s.split(',')[1] || ''});
        };
        fr.onerror = function(){ window.webkit.messageHandlers.hqDownload.postMessage({error:'下载内容读取失败'}); };
        fr.readAsDataURL(b);
      }).catch(function(){ window.webkit.messageHandlers.hqDownload.postMessage({error:'下载内容读取失败'}); });
    }, true);
  })();
  """
  /// 文件名净化（防穿越/隐藏文件/超长）：只取最后一段，去控制字符与路径分隔符，
  /// 去首尾点与空格（".."、".ssh" 这类不落盘），总长封顶 120 字保扩展名。
  static func safeFilename(_ raw: String, fallback: String = "download.bin") -> String {
    var name = raw.components(separatedBy: CharacterSet(charactersIn: "/\\:")).last ?? ""
    name = name.components(separatedBy: .controlCharacters).joined()
      .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
    if name.isEmpty { return fallback }
    if name.count > 120 {
      let ext = (name as NSString).pathExtension
      let stem = (name as NSString).deletingPathExtension
      name = String(stem.prefix(ext.isEmpty ? 120 : 119 - ext.count))
        + (ext.isEmpty ? "" : "." + ext)
    }
    return name.isEmpty ? fallback : name
  }
  static var downloadsDir: URL {
    let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Downloads", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }
  /// 同名不覆盖：a.pdf 已存在则落 a (1).pdf（旧版同名下载静默覆盖旧文件）
  static func uniqueDestination(_ rawName: String) -> URL {
    let safe = safeFilename(rawName)
    let dir = downloadsDir
    var url = dir.appendingPathComponent(safe)
    guard FileManager.default.fileExists(atPath: url.path) else { return url }
    let ext = (safe as NSString).pathExtension
    let stem = (safe as NSString).deletingPathExtension
    var i = 1
    repeat {
      url = dir.appendingPathComponent(ext.isEmpty ? "\(stem) (\(i))" : "\(stem) (\(i)).\(ext)")
      i += 1
    } while FileManager.default.fileExists(atPath: url.path)
    return url
  }
  static func save(name: String, data: Data) -> String {
    guard !data.isEmpty, data.count <= 20 * 1024 * 1024 else {
      return "保存失败：文件为空或超过20MB，未保存"
    }
    let url = uniqueDestination(name)
    do {
      try data.write(to: url, options: .atomic)
      let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
      guard size == data.count else { return "保存失败：写入不完整，未保存" }
      return "✅ 已保存到总部 Documents/Downloads/" + url.lastPathComponent
    } catch { return "保存失败：" + error.localizedDescription }
  }
}

// 下载扩展名路由 + 外域下载确认（总部网页/切号/代码仓三处 WebView 共用同一口径）：
// 旧版只看 canShowMIMEType 与附件头——服务器把 xlsx/apk 标成可显示类型时
// 点了直接导航白屏/乱码，不走下载；且白名单外附件经重定向可静默落盘、无确认。
enum HQDownloadRoute {
  /// 命中即走 WKDownload（不导航）。pdf/txt/html/图片保留内嵌预览，
  /// 带附件头的仍由 disposition 规则下载，不受此表影响。
  // 补全口径：文档/压缩/安装/音视频/图片原图与设计源文件/字体/证书密钥/
  // 数据与模型包/脚本。pdf/txt/html/json/xml 与 jpg/png/gif/webp/svg/bmp
  // 保留内嵌预览不入表（带附件头的仍按 disposition 规则下载）。
  static let exts: Set<String> = [
    // 安装包/可执行/脚本
    "apk", "aab", "xapk", "apks", "ipa", "dmg", "pkg", "exe", "msi", "deb",
    "rpm", "appimage", "flatpak", "snap", "cab", "jar", "war", "ear",
    "vsix", "nupkg", "whl", "gem", "crx", "xpi", "bat", "cmd", "sh", "ps1",
    // 压缩/镜像
    "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "lz4",
    "lzma", "arj", "lzh", "ace", "iso", "img", "bin", "cue", "nrg", "dsk",
    "vmdk", "vdi", "qcow2", "toast",
    // 文档/电子书/办公
    "xlsx", "xls", "xlsm", "xlsb", "xltx", "xlt", "docx", "doc", "docm",
    "pptx", "ppt", "pptm", "potx", "odt", "ods", "odp", "ott", "ots", "otp",
    "rtf", "pages", "numbers", "key", "csv", "tsv", "epub", "mobi", "azw",
    "azw3", "fb2", "chm", "djvu", "vsd", "vsdx", "pub", "wps", "et", "dps",
    "ofd", "xps", "oxps", "tex", "db", "sqlite", "sqlite3", "mdb", "accdb",
    "bak", "ipynb",
    // 音视频/字幕
    "mp4", "mov", "m4v", "mkv", "avi", "webm", "wmv", "flv", "f4v", "mpg",
    "mpeg", "ts", "m2ts", "vob", "3gp", "rm", "rmvb", "asf", "ogv",
    "mp3", "m4a", "wav", "flac", "aac", "ogg", "opus", "wma", "aiff",
    "alac", "mid", "midi", "amr", "srt", "ass", "vtt",
    // 图片原图/设计源文件/三维（可预览的 jpg/png 等不入表）
    "heic", "heif", "tiff", "tif", "raw", "dng", "cr2", "cr3", "nef",
    "arw", "orf", "rw2", "jxl", "psd", "ai", "eps", "sketch", "fig", "xd",
    "indd", "cdr", "dwg", "dxf", "step", "stp", "iges", "igs", "stl",
    "obj", "fbx", "blend", "ico", "cur", "icns",
    // 字体
    "ttf", "otf", "woff", "woff2", "eot", "fon",
    // 证书/密钥/描述文件
    "pem", "crt", "cer", "der", "p12", "pfx", "keystore", "jks", "key",
    "pub", "asc", "gpg", "pgp", "mobileprovision", "provisionprofile",
    "csr", "crl", "p7b", "p7c",
    // 数据/模型包
    "parquet", "feather", "pkl", "pickle", "mat", "h5", "hdf5", "npz",
    "npy", "onnx", "pt", "pth", "safetensors", "gguf", "torrent",
  ]
  static func isDownloadExtension(_ url: URL?) -> Bool {
    guard let url else { return false }
    return exts.contains(url.pathExtension.lowercased())
  }
  static func dispositionFilename(_ disp: String) -> String? {
    // filename*=UTF-8''%E4%B8%AD... 优先，其次 filename="..."
    if let r = disp.range(of: "filename\\*\\s*=\\s*[^']*'[^']*'([^;]+)",
                          options: [.regularExpression, .caseInsensitive]) {
      let v = String(disp[r]).split(separator: "'", maxSplits: 2).last.map(String.init) ?? ""
      return v.removingPercentEncoding ?? v
    }
    if let r = disp.range(of: "filename\\s*=\\s*\"?([^\";]+)\"?",
                          options: [.regularExpression, .caseInsensitive]) {
      var v = String(disp[r])
      if let eq = v.firstIndex(of: "=") { v = String(v[v.index(after: eq)...]) }
      return v.trimmingCharacters(in: CharacterSet(charactersIn: " \""))
    }
    return nil
  }
  static func shouldDownload(response: WKNavigationResponse) -> Bool {
    let http = response.response as? HTTPURLResponse
    let disp = http?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
    if disp.lowercased().contains("attachment") { return true }
    if !response.canShowMIMEType { return true }
    if isDownloadExtension(response.response.url) { return true }
    if let fn = dispositionFilename(disp),
       exts.contains((fn as NSString).pathExtension.lowercased()) { return true }
    return false
  }
  /// 响应策略统一入口：该下载的走下载；白名单外先弹确认显 host+文件名，
  /// 取消/弹窗失败都回 cancel 并明示，绝不静默落盘也不哑火。
  /// allowed 按所在容器白名单传（总部 HQSecurity.allowed / 切号 switchAllowed）。
  static func decide(response: WKNavigationResponse, allowed: (URL) -> Bool,
                     onNotice: ((String) -> Void)?,
                     handler: @escaping (WKNavigationResponsePolicy) -> Void) {
    guard shouldDownload(response: response) else { handler(.allow); return }
    guard let u = response.response.url, !allowed(u) else { handler(.download); return }
    let http = response.response as? HTTPURLResponse
    let disp = http?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
    let name = HQDownloadBridge.safeFilename(
      dispositionFilename(disp) ?? u.lastPathComponent)
    var decided = false
    func decideOnce(_ p: WKNavigationResponsePolicy) {
      if decided { return }; decided = true; handler(p)
    }
    DMExport.confirm(
      title: "下载白名单外文件？",
      message: "\(u.host ?? "") 不在白名单内，要下载「\(name)」到总部 Documents/Downloads。确认是你要点的文件再继续，防钓鱼/误下。",
      destructive: false,
      onYes: { decideOnce(.download) }) { msg in
        decideOnce(.cancel)
        onNotice?(msg == "已取消" ? "已取消下载（白名单外：\(u.host ?? "")）" : msg)
      }
  }
  // 下载落点登记：完成时回读校验大小>0 并报文件名（旧版只报「下载完成」，
  // 0 字节/截断也报成功，且不知道存成了哪个文件）
  private static var destinations: [ObjectIdentifier: URL] = [:]
  static func destination(for download: WKDownload, response: URLResponse,
                          suggestedFilename: String) -> URL {
    var name = suggestedFilename
    if (name as NSString).pathExtension.isEmpty {
      // 服务器没给扩展名：先按地址补，再按 MIME 补，免得下成无后缀打不开
      let mimeExt: [String: String] = [
        "application/pdf": "pdf", "application/zip": "zip",
        "application/x-apple-diskimage": "dmg",
        "application/vnd.android.package-archive": "apk",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": "xlsx",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document": "docx",
        "application/vnd.openxmlformats-officedocument.presentationml.presentation": "pptx",
        "application/msword": "doc", "application/vnd.ms-excel": "xls",
        "application/vnd.ms-powerpoint": "ppt", "text/csv": "csv",
        "image/jpeg": "jpg", "image/png": "png", "image/heic": "heic",
        "video/mp4": "mp4", "audio/mpeg": "mp3",
      ]
      if let ext = response.url?.pathExtension, !ext.isEmpty {
        name += "." + ext
      } else if let mime = response.mimeType?.lowercased(),
                let ext = mimeExt[mime] {
        name += "." + ext
      }
    }
    let url = HQDownloadBridge.uniqueDestination(name)
    destinations[ObjectIdentifier(download)] = url
    return url
  }
  static func finished(_ download: WKDownload) -> String {
    let url = destinations.removeValue(forKey: ObjectIdentifier(download))
    guard let url,
          let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int,
          size > 0 else {
      return "⚠️ 下载结束但文件为空或没落盘，请重试"
    }
    return "✅ 下载完成：\(url.lastPathComponent)（\(HQFileSize.format(size))），已保存到总部 Documents/Downloads/"
  }
  static func failed(_ download: WKDownload, _ error: Error) -> String {
    // 失败/取消删残片，不留半截文件冒充下载成品占空间
    let url = destinations.removeValue(forKey: ObjectIdentifier(download))
    if let url { try? FileManager.default.removeItem(at: url) }
    if (error as NSError).code == NSURLErrorCancelled {
      return "已取消下载" + (url.map { "：\($0.lastPathComponent)" } ?? "")
    }
    return "⚠️ 下载失败：" + error.localizedDescription
  }
  /// 接管一个 WKDownload：进度中心作 delegate（页面关掉下载与进度不丢，
  /// 完成/失败仍回调原页面提示），三处 WebView 共用。
  static func track(_ download: WKDownload, onNotice: ((String) -> Void)?) {
    HQDownloadProgressCenter.shared.begin(download, onNotice: onNotice)
  }
  /// blob/data 与 http a[download] 的统一处理（含外域确认）。
  /// startHTTP 由所在容器提供（用自己的 WKWebView startDownload，保登录态/隔离仓）。
  static func handleBridgeMessage(_ message: WKScriptMessage, allowed: (URL) -> Bool,
                                  onNotice: ((String) -> Void)?,
                                  startHTTP: @escaping (URL) -> Void) {
    guard message.name == "hqDownload",
          let o = message.body as? [String: Any] else { return }
    if let err = o["error"] as? String { onNotice?(err); return }
    let pageURL = message.frameInfo.request.url
    let pageAllowed = pageURL.map(allowed) ?? false
    func confirmExternal(host: String, name: String, _ run: @escaping () -> Void) {
      DMExport.confirm(
        title: "下载白名单外文件？",
        message: "\(host) 不在白名单内，要下载「\(HQDownloadBridge.safeFilename(name))」到总部 Documents/Downloads。确认是你要点的文件再继续。",
        destructive: false, onYes: run) { msg in
          onNotice?(msg == "已取消" ? "已取消下载（白名单外：\(host)）" : msg)
        }
    }
    if let urlStr = o["url"] as? String {
      guard let u = URL(string: urlStr),
            u.scheme == "https" || u.scheme == "http" else {
        onNotice?("⚠️ 下载链接无效，未下载"); return
      }
      if allowed(u) { startHTTP(u) }
      else { confirmExternal(host: u.host ?? "", name: (o["name"] as? String) ?? u.lastPathComponent) { startHTTP(u) } }
      return
    }
    guard let b64 = o["b64"] as? String, !b64.isEmpty,
          b64.count <= 28 * 1024 * 1024,
          let data = Data(base64Encoded: b64), !data.isEmpty else {
      onNotice?("⚠️ 下载内容损坏或为空，未保存"); return
    }
    let name = (o["name"] as? String) ?? "download.bin"
    if pageAllowed {
      onNotice?(HQDownloadBridge.save(name: name, data: data))
    } else {
      confirmExternal(host: pageURL?.host ?? "未知来源", name: name) {
        onNotice?(HQDownloadBridge.save(name: name, data: data))
      }
    }
  }
}
// 下载进度中心：WKDownload.progress KVO 实时进度 + 取消。旧版下载全程无
// 进度无取消，大文件点了只能干等、不知道死活。中心持有 download 与
// observation 直到结束，页面关闭不丢下载；进度条悬浮在三处网页容器底部。
final class HQDownloadProgressCenter: NSObject, ObservableObject, WKDownloadDelegate {
  static let shared = HQDownloadProgressCenter()
  struct Item: Identifiable {
    let id: ObjectIdentifier
    var name: String
    var done: Int64 = 0
    var total: Int64 = 0  // ≤0 为总量未知，只显已下载量
    var fraction: Double? { total > 0 ? min(1, Double(done) / Double(total)) : nil }
  }
  @Published private(set) var items: [Item] = []
  private var downloads: [ObjectIdentifier: WKDownload] = [:]
  private var observations: [ObjectIdentifier: NSKeyValueObservation] = [:]
  private var notices: [ObjectIdentifier: ((String) -> Void)?] = [:]

  func begin(_ download: WKDownload, onNotice: ((String) -> Void)?) {
    let id = ObjectIdentifier(download)
    download.delegate = self
    downloads[id] = download
    notices[id] = onNotice
    let name = download.originalRequest?.url?.lastPathComponent ?? "下载文件"
    items.append(Item(id: id, name: name.isEmpty ? "下载文件" : name))
    observations[id] = download.progress.observe(
      \.fractionCompleted, options: [.initial, .new]) { [weak self] progress, _ in
      let done = progress.completedUnitCount
      let total = progress.totalUnitCount
      DispatchQueue.main.async { self?.update(id: id, done: done, total: total) }
    }
  }
  private func update(id: ObjectIdentifier, done: Int64, total: Int64) {
    guard let i = items.firstIndex(where: { $0.id == id }) else { return }
    // 只在百分比或已下载量（≥64KB 步进）变化时刷 UI，防高频 KVO 抖动
    let old = items[i]
    let pctChanged = old.fraction.map { Int($0 * 100) }
      != (total > 0 ? Int(min(1, Double(done) / Double(total)) * 100) : nil)
    guard pctChanged || abs(done - old.done) >= 64 * 1024 || total != old.total
    else { return }
    items[i].done = done; items[i].total = total
  }
  func cancel(_ id: ObjectIdentifier) {
    downloads[id]?.cancel { _ in }  // 残片删除与取消文案走 didFailWithError
  }
  private func end(_ download: WKDownload) -> ((String) -> Void)? {
    let id = ObjectIdentifier(download)
    observations[id]?.invalidate(); observations[id] = nil
    downloads[id] = nil
    items.removeAll { $0.id == id }
    return notices.removeValue(forKey: id) ?? nil
  }
  func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                suggestedFilename: String,
                completionHandler: @escaping (URL?) -> Void) {
    let url = HQDownloadRoute.destination(
      for: download, response: response, suggestedFilename: suggestedFilename)
    if let i = items.firstIndex(where: { $0.id == ObjectIdentifier(download) }) {
      items[i].name = url.lastPathComponent
    }
    completionHandler(url)
  }
  func downloadDidFinish(_ download: WKDownload) {
    end(download)?(HQDownloadRoute.finished(download))
  }
  func download(_ download: WKDownload, didFailWithError error: Error,
                resumeData: Data?) {
    end(download)?(HQDownloadRoute.failed(download, error))
  }
}
struct HQDownloadProgressOverlay: View {
  @ObservedObject private var center = HQDownloadProgressCenter.shared
  var body: some View {
    if !center.items.isEmpty {
      VStack(spacing: 8) {
        ForEach(center.items) { item in
          HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
              Text("正在下载 \(item.name)")
                .font(.system(size: 13 * HQ_FS(), weight: .semibold))
                .foregroundColor(HQ_TEXT).lineLimit(1)
              if let f = item.fraction {
                ProgressView(value: f).tint(HQ_ACCENT)
                Text("\(Int(f * 100))% · \(HQFileSize.format(item.done)) / \(HQFileSize.format(item.total))")
                  .font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.7))
              } else {
                ProgressView().tint(HQ_ACCENT)
                Text("已下载 \(HQFileSize.format(item.done))（总量未知）")
                  .font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.7))
              }
            }
            Spacer()
            Button("取消") { center.cancel(item.id) }
              .foregroundColor(HQ_ACCENT)
              .font(.system(size: 14 * HQ_FS(), weight: .semibold))
          }
        }
      }
      .padding(14).background(HQ_BG1.opacity(0.96)).cornerRadius(16)
      .overlay(RoundedRectangle(cornerRadius: 16).stroke(HQ_GOLD.opacity(0.4), lineWidth: 1))
      .padding(.horizontal, 14).padding(.bottom, 14)
      .shadow(radius: 8)
    }
  }
}
struct HQWebView: UIViewRepresentable {
  let url: URL
  var poolKey: String = ""
  var onLoaded: (() -> Void)? = nil
  var onWebView: ((WKWebView) -> Void)? = nil // 本页自持引用，填码/刷新不经全局指针
  var onExternal: ((URL) -> Void)? = nil // 白名单外链接：上层弹确认显 host
  var onNavState: ((Bool, Bool) -> Void)? = nil // 后退/前进可用态
  var onNotice: ((String) -> Void)? = nil
  func makeUIView(context: Context) -> WKWebView {
    let key = poolKey.isEmpty ? url.absoluteString : poolKey
    context.coordinator.onLoaded = onLoaded
    context.coordinator.onExternal = onExternal
    context.coordinator.onNavState = onNavState
    context.coordinator.onNotice = onNotice
    if let w = HQWebPool.take(key) {
      context.coordinator.webView = w
      w.navigationDelegate = context.coordinator
      w.uiDelegate = context.coordinator
      HQCurrentWeb.claim(w, owner: key)
      DispatchQueue.main.async { onWebView?(w) }
      if let origin = HQWebPool.origins[key], origin != url.absoluteString {
        // 同 poolKey 地址已变（成员空间/产品域名/自定义空间改址）：加载新地址，不显旧页串页
        HQWebPool.origins[key] = url.absoluteString
        var req = URLRequest(url: url); req.cachePolicy = .returnCacheDataElseLoad
        w.load(req)
      } else if w.url == nil {
        var req = URLRequest(url: url); req.cachePolicy = .returnCacheDataElseLoad
        w.load(req)
      } else {
        // 已保活且有内容：立即撤遮罩、原样显示（不自动刷新，保住滚动位置/表单/登录态，
        // 只能比现版更好不能更差）；要最新内容点右上角刷新
        DispatchQueue.main.async { onLoaded?() }
      }
      return w
    }
    let cfg = WKWebViewConfiguration()
    cfg.preferences.javaScriptCanOpenWindowsAutomatically = false // 页面不能自动开窗
    // 头像大图守卫常驻注入（documentEnd），SPA 内切菜单回主聊也生效
    cfg.userContentController.addUserScript(WKUserScript(
      source: HQViewerGuard.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    cfg.userContentController.addUserScript(WKUserScript(
      source: HQDownloadBridge.script, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
    cfg.userContentController.add(context.coordinator, name: "hqDownload")
    cfg.allowsInlineMediaPlayback = true
    cfg.allowsPictureInPictureMediaPlayback = true
    let w = WKWebView(frame: .zero, configuration: cfg)
    context.coordinator.webView = w
    w.navigationDelegate = context.coordinator
    w.uiDelegate = context.coordinator
    HQCurrentWeb.claim(w, owner: key)
    DispatchQueue.main.async { onWebView?(w) }
    HQWebPool.keep(key, w, origin: url.absoluteString)
    var req = URLRequest(url: url); req.cachePolicy = .returnCacheDataElseLoad
    w.load(req)
    return w
  }
  func updateUIView(_ w: WKWebView, context: Context) {
    context.coordinator.webView = w
    context.coordinator.onLoaded = onLoaded
    context.coordinator.onExternal = onExternal
    context.coordinator.onNavState = onNavState
    context.coordinator.onNotice = onNotice
  }
  static func dismantleUIView(_ w: WKWebView, coordinator: Coord) { HQCurrentWeb.release(w) }
  func makeCoordinator() -> Coord { Coord() }
  class Coord: NSObject, WKNavigationDelegate, WKUIDelegate,
               WKScriptMessageHandler, UIDocumentPickerDelegate {
    var onLoaded: (() -> Void)?
    var onExternal: ((URL) -> Void)?
    var onNavState: ((Bool, Bool) -> Void)?
    var onNotice: ((String) -> Void)?
    var lastURL: URL?
    var pendingUpload: (([URL]?) -> Void)?
    weak var webView: WKWebView?
    // 白名单外下载扩展名链接先放行到响应层做一次下载确认（免双弹）；
    // 若服务器回的不是文件而是网页，响应层再拦回外链确认，不静默导航
    var pendingExternalDownload: URL?
    func reportNav(_ w: WKWebView) { onNavState?(w.canGoBack, w.canGoForward) }
    func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) {
      onLoaded?(); reportNav(w)
    }
    func webView(_ w: WKWebView, didCommit navigation: WKNavigation!) { reportNav(w) }
    func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
      guard let u = action.request.url else { decisionHandler(.cancel); return }
      if u.scheme == "hq-retry" { // 错误页重试按钮
        decisionHandler(.cancel)
        if let last = lastURL { w.load(URLRequest(url: last)) }
        return
      }
      if u.scheme == "http" || u.scheme == "https" {
        lastURL = u
        // 白名单外：点链接/表单提交都先确认显 host（防钓鱼），程序跳转放行不断登录流。
        // 例外：下载扩展名链接放行到响应层，由下载确认统一弹一次（免先弹外链再弹下载）
        if !HQSecurity.allowed(u), action.navigationType == .linkActivated,
           HQDownloadRoute.isDownloadExtension(u), action.targetFrame?.isMainFrame ?? true {
          pendingExternalDownload = u
          decisionHandler(.allow)
          return
        }
        if !HQSecurity.allowed(u),
           action.navigationType == .linkActivated || action.navigationType == .formSubmitted {
          decisionHandler(.cancel)
          if let ext = onExternal { ext(u) }
          else { onNotice?("外链已拦截：" + (u.host ?? "") + " 不在总部白名单内") }
          return
        }
        if u.scheme == "https" {
          UserDefaults.standard.set(u.absoluteString, forKey: "hq-last-url")
        }
        decisionHandler(.allow)
        return
      }
      // 非 http(s)：tel/mailto 交上层确认，其余拦截明示（不静默跳系统）
      decisionHandler(.cancel)
      if u.scheme == "tel" || u.scheme == "mailto" { onExternal?(u) }
      else { onNotice?("已拦截非网页链接（\(u.scheme ?? "未知")://），防误跳其他 App") }
    }
    func webView(_ w: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
      // 扩展名路由+附件头+不可显示类型统一走下载；白名单外先确认（HQDownloadRoute）
      if pendingExternalDownload != nil {
        pendingExternalDownload = nil
        if !HQDownloadRoute.shouldDownload(response: response),
           let u = response.response.url, !HQSecurity.allowed(u) {
          // 下载扩展名链接实际回网页：拦回外链确认，不静默打开白名单外页面
          decisionHandler(.cancel)
          if let ext = onExternal { ext(u) }
          else { onNotice?("外链已拦截：" + (u.host ?? "") + " 不在总部白名单内") }
          return
        }
      }
      HQDownloadRoute.decide(response: response, allowed: HQSecurity.allowed,
                             onNotice: onNotice, handler: decisionHandler)
    }
    func webView(_ w: WKWebView, navigationAction: WKNavigationAction,
                 didBecome download: WKDownload) {
      HQDownloadRoute.track(download, onNotice: onNotice)
    }
    func webView(_ w: WKWebView, navigationResponse: WKNavigationResponse,
                 didBecome download: WKDownload) {
      HQDownloadRoute.track(download, onNotice: onNotice)
    }
    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) {
      HQDownloadRoute.handleBridgeMessage(message, allowed: HQSecurity.allowed,
                                          onNotice: onNotice) { [weak self] u in
        guard let w = self?.webView else {
          self?.onNotice?("⚠️ 页面已关闭，下载未开始，请重新点一次"); return
        }
        // 进度走底部悬浮条，不再弹「正在下载」alert 挡页面
        let notice = self?.onNotice
        w.startDownload(using: URLRequest(url: u)) { dl in
          HQDownloadRoute.track(dl, onNotice: notice)
        }
      }
    }
    // 上传：系统文件面板，选完回填页面（绑当前页，不串页）
    @available(iOS 18.4, *)
    func webView(_ w: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping ([URL]?) -> Void) {
      // 上一次上传回调还没回就来了新请求：先回 nil 结掉旧的，不覆盖丢失
      // （旧 completionHandler 永不调用会让页面上传控件挂死）
      pendingUpload?(nil)
      pendingUpload = completionHandler
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item],
                                                  asCopy: true)
      picker.allowsMultipleSelection = parameters.allowsMultipleSelection
      picker.delegate = self
      let root = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }.first?.windows.first?.rootViewController
      var top = root
      while let presented = top?.presentedViewController { top = presented }
      if let top {
        top.present(picker, animated: true)
      } else {
        pendingUpload?(nil); pendingUpload = nil
        onNotice?("⚠️ 文件选择面板没打开，请再点一次上传")
      }
    }
    func documentPicker(_ controller: UIDocumentPickerViewController,
                        didPickDocumentsAt urls: [URL]) {
      pendingUpload?(urls); pendingUpload = nil
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      pendingUpload?(nil); pendingUpload = nil
    }
    // 新窗口：只响应用户点按（手势），白名单内本页加载，白名单外确认；
    // 页面自动开窗（无手势）拒绝并明示，不静默
    func webView(_ w: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
      if let u = action.request.url {
        if action.navigationType != .linkActivated {
          onNotice?("已拦截页面自动弹窗：" + (u.host ?? u.scheme ?? ""))
          return nil
        }
        if u.scheme == "http" || u.scheme == "https" {
          if HQSecurity.allowed(u) { w.load(action.request) }
          else { onExternal?(u) }
        } else if u.scheme == "tel" || u.scheme == "mailto" {
          onExternal?(u)
        } else {
          onNotice?("已拦截非网页链接（\(u.scheme ?? "未知")://）")
        }
      }
      return nil
    }
    // 媒体捕获：只给精确白名单主机，其余走系统询问不默认放行
    func webView(_ w: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
      decisionHandler(HQSecurity.mediaAllowed(origin.host) ? .grant : .prompt)
    }
    func webView(_ w: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
      // SSL 校验失败明确取消并明示，不静默放行也不白屏
      if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
         let trust = challenge.protectionSpace.serverTrust {
        var err: CFError?
        if SecTrustEvaluateWithError(trust, &err) {
          completionHandler(.performDefaultHandling, nil)
        } else {
          completionHandler(.cancelAuthenticationChallenge, nil)
          onNotice?("证书校验失败，已拦截：" + challenge.protectionSpace.host)
        }
        return
      }
      completionHandler(.performDefaultHandling, nil)
    }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
      onLoaded?(); reportNav(w)
      if (e as NSError).code != NSURLErrorCancelled { showError(w, e) }
    }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) {
      onLoaded?(); reportNav(w)
      if (e as NSError).code != NSURLErrorCancelled { showError(w, e) }
    }
    func showError(_ w: WKWebView, _ e: Error) {
      let host = lastURL?.host ?? ""
      w.loadHTMLString("<meta name=viewport content='width=device-width'><body style='font-family:-apple-system;padding:40px;text-align:center'><h2>打开失败</h2><p>\(host) 打不开：\(e.localizedDescription)</p><p><a href='hq-retry://retry' style='font-size:18px'>点这里重试</a></p><p>或点右上角刷新回产品页。</p></body>", baseURL: nil)
    }
  }
}

struct HQWebPage: View {
  let product: HQProduct
  @Environment(\.dismiss) var dismiss
  @State private var loading = true
  @State private var authMsg = ""
  @State private var webView: WKWebView? = nil
  @State private var canBack = false
  @State private var canForward = false
  @State private var externalURL: URL? = nil
  // 搜索站深链：pending 的 ?q=&view= 拼到入口地址（消费后清掉），
  // poolKey 不变保活同一 WebView，origin 变了池子自动加载新地址
  var effectiveURL: URL? {
    guard var comps = URLComponents(string: product.url) else { return nil }
    if product.id == "so" {
      var items = comps.queryItems ?? []
      if let q = UserDefaults.standard.string(forKey: "hq-search-q"), !q.isEmpty {
        items.append(URLQueryItem(name: "q", value: q))
      }
      if let v = UserDefaults.standard.string(forKey: "hq-search-view"), !v.isEmpty {
        items.append(URLQueryItem(name: "view", value: v))
      }
      if !items.isEmpty { comps.queryItems = items }
    }
    return comps.url
  }
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("‹ 总部") { dismiss() }.foregroundColor(HQ_ACCENT).font(.system(size: 16 * HQ_FS(), weight: .semibold))
        Button("‹") { webView?.goBack() }.disabled(!canBack)
          .foregroundColor(canBack ? HQ_ACCENT : HQ_TEXT.opacity(0.3))
          .font(.system(size: 20 * HQ_FS(), weight: .bold))
        Button("›") { webView?.goForward() }.disabled(!canForward)
          .foregroundColor(canForward ? HQ_ACCENT : HQ_TEXT.opacity(0.3))
          .font(.system(size: 20 * HQ_FS(), weight: .bold))
        Spacer()
        HStack(spacing:6){ if let img=UIImage(named: HQ_LOGO[product.id] ?? "") { Image(uiImage: img).resizable().scaledToFit().frame(width:26,height:26).cornerRadius(6) }; Text(product.name).foregroundColor(HQ_TEXT) }.font(.system(size: 17 * HQ_FS(), weight: .bold))
        Spacer()
        Button("一键登录") { HQFaceIDThen({ if !HQCurrentWeb.fillLogin(target: webView) { authMsg = "还没保存统一账号（或页面还没加载完）：到设置页「统一账号」填好保存，再回来一键登录" } }, onFail: { authMsg = $0 }) }.foregroundColor(HQ_ACCENT).font(.system(size: 14 * HQ_FS()))
        Button("刷新") { loading = true; (webView ?? HQCurrentWeb.view)?.reload() }.foregroundColor(HQ_ACCENT).font(.system(size: 15 * HQ_FS()))
      }
      .padding(.horizontal, 16).padding(.vertical, 12).background(HQ_BG1)
      if let u = effectiveURL {
        ZStack {
          HQWebView(url: u, poolKey: product.id, onLoaded: { loading = false },
                    onWebView: { webView = $0 },
                    onExternal: { externalURL = $0 },
                    onNavState: { b, f in canBack = b; canForward = f },
                    onNotice: { authMsg = $0 })
          if loading {
            VStack(spacing: 14) {
              ProgressView().tint(HQ_ACCENT)
              ForEach(0..<4, id: \.self) { _ in RoundedRectangle(cornerRadius: 8).fill(HQ_CARD).frame(height: 54) }
              Text("加载中…（离线时显示缓存）").foregroundColor(HQ_TEXT.opacity(0.6)).font(.system(size: 13 * HQ_FS()))
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).background(HQ_BG2)
          }
        }
        .onAppear {
          loading = true
          DispatchQueue.main.asyncAfter(deadline: .now() + 10) { loading = false }
          if product.id == "so" {
            UserDefaults.standard.removeObject(forKey: "hq-search-q")
            UserDefaults.standard.removeObject(forKey: "hq-search-view")
          }
        }
      } else {
        Spacer(); Text("地址无效").foregroundColor(.gray); Spacer()
      }
    }
    .overlay(alignment: .bottom) { HQDownloadProgressOverlay() }
    .alert("提示", isPresented: Binding(get: { !authMsg.isEmpty }, set: { if !$0 { authMsg = "" } })) {
      Button("好") { authMsg = "" }
    } message: { Text(authMsg) }
    .alert("打开白名单外链接？", isPresented: Binding(get: { externalURL != nil },
                                                     set: { if !$0 { externalURL = nil } })) {
      Button("在总部内打开") {
        if let u = externalURL { webView?.load(URLRequest(url: u)) }
        externalURL = nil
      }
      Button("用系统打开") {
        if let u = externalURL { UIApplication.shared.open(u) }
        externalURL = nil
      }
      Button("取消", role: .cancel) { externalURL = nil }
    } message: {
      Text("这个链接不在总部白名单内：\(externalURL?.host ?? externalURL?.absoluteString ?? "")。确认是你要点开的再继续，防钓鱼。")
    }
  }
}

struct HQZCPage: View {
  @StateObject var store = ZCStore()
  var body: some View { ZCRootView().environmentObject(store) }
}
struct HQFUPage: View {
  @StateObject var store = FUStore()
  var body: some View { FURootView().environmentObject(store) }
}
struct HQNativePage: View {
  let product: HQProduct
  @Environment(\.dismiss) var dismiss
  var body: some View {
    ZStack(alignment: .topLeading) {
      // 只构造当前打开模块的 store，不再双初始化
      if product.kind == "native-zc" { HQZCPage() } else { HQFUPage() }
      Button("⌂ 总部") { dismiss() }
        .font(.system(size: 15 * HQ_FS(), weight: .bold)).foregroundColor(.white)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color.black.opacity(0.45)).cornerRadius(14)
        .padding(.leading, 10).padding(.top, 54)
    }
  }
}

struct HQMember: Decodable, Identifiable {
  var id: String { name }
  let name: String; let role: String?
  let quota_remaining: Double?; let reset_at: String?; let space: String?; let email: String?; let avatar: String?
}
struct HQAnnouncement: Decodable { let text: String; let at: String? }
struct HQTeam: Decodable { let members: [HQMember]; let announcements: [HQAnnouncement] }

struct HQHome: View {
  @Environment(\.scenePhase) private var scenePhase
  @State private var open: HQProduct?
  // 六页签与安卓一致：大楼/成员/任务/产品/额度/设置，选中金底；已访问页签保活，
  // 各自滚动位置与筛选状态不丢，未访问页签不提前构建（冷启动只建大楼页）。
  @State private var tab = 0
  @State private var visited: Set<Int> = [0]
  @StateObject private var align = HQAlignStore()
  @State private var query = ""
  @AppStorage("hq-theme") private var themeWatch = 0
  @AppStorage("hq-font-scale") private var fontWatch = 1.0
  @State private var favs: [String] = UserDefaults.standard.stringArray(forKey: "hq-favs") ?? []
  @State private var moduleOffMsg = ""
  var body: some View {
    VStack(spacing: 0) {
      HQAlignHeader(store: align, tab: $tab)
      ZStack {
        ForEach(Array(visited).sorted(), id: \.self) { t in
          tabView(t)
            .opacity(tab == t ? 1 : 0)
            .allowsHitTesting(tab == t)
            .accessibilityHidden(tab != t)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      HStack(spacing: 4) {
        ForEach([(0, "🏢", "大楼"), (1, "👥", "成员"), (2, "📌", "任务"),
                 (3, "📦", "产品"), (4, "📊", "额度"), (5, "⚙️", "设置")], id: \.0) { t in
          Button { tab = t.0 } label: {
            VStack(spacing: 2) {
              Text(t.1).font(.system(size: 19 * HQ_FS()))
              Text(t.2).font(.system(size: 12 * HQ_FS(), weight: tab == t.0 ? .bold : .regular))
                .foregroundColor(tab == t.0 ? HQ_BG2 : .white.opacity(0.65))
            }.frame(maxWidth: .infinity).padding(.vertical, 7)
             .background(tab == t.0 ? HQ_GOLD : Color.clear).cornerRadius(12)
          }.buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 8).padding(.vertical, 8).background(HQ_BG2)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(HQ_BG2.ignoresSafeArea())
    .onChange(of: tab) { visited.insert($0) }
    .onChange(of: open?.id) { id in
      // 模块远程开关真生效：被关停的网页模块不打开（验收页开关/远程配置）
      if let id, HQModuleSwitch.isOff(id) {
        open = nil
        // 等全屏盖退完再弹提示，不与呈现冲突
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
          moduleOffMsg = "这个模块已被远程开关关停，恢复后才能打开。"
        }
      }
    }
    .alert("模块已关停", isPresented: Binding(get: { !moduleOffMsg.isEmpty },
                                             set: { if !$0 { moduleOffMsg = "" } })) {
      Button("好") { moduleOffMsg = "" }
    } message: { Text(moduleOffMsg) }
    .task { HQCrashLog.install(); await align.load() }
    .onChange(of: scenePhase) { phase in
      // 回前台刷新（store 内 5 分钟降频，后台不轮询）
      if phase == .active { Task { await align.load() } }
    }
    .onAppear {
      // 已删入口（分身/查码/WhatsApp）的旧收藏一并清掉，不留死收藏
      let valid = Set(HQ_SECTIONS.flatMap { $0.items }.map { $0.id })
      let pruned = favs.filter { valid.contains($0) }
      if pruned != favs { favs = pruned; UserDefaults.standard.set(pruned, forKey: "hq-favs") }
      if let pid = UserDefaults.standard.string(forKey: "hq-pending-open") {
        UserDefaults.standard.removeObject(forKey: "hq-pending-open")
        open = HQ_SECTIONS.flatMap { $0.items }.first { $0.id == pid }
      }
      if UserDefaults.standard.bool(forKey: "hq-pending-rain") {
        UserDefaults.standard.set(false, forKey: "hq-pending-rain")
        open = HQ_SECTIONS.flatMap { $0.items }.first { $0.id == "rain" }
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: Notification.Name("hq-open-rain"))) { _ in
      tab = 0
      open = HQ_SECTIONS.flatMap { $0.items }.first { $0.id == "rain" }
    }
    .onOpenURL { url in
      tab = 0
      if url.host == "translate" {
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let text = comps.queryItems?.first(where: { $0.name == "text" })?.value, !text.isEmpty {
          UserDefaults.standard.set(text, forKey: "ky-pending-input")
        }
        open = HQ_SECTIONS.flatMap { $0.items }.first { $0.id == "fy" }
      }
      else if url.host == "search" || url.host == "so" {
        // 搜索站深链 daminghq://search?q=柴油&view=stock
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
          for item in comps.queryItems ?? [] {
            if item.name == "q", let v = item.value, !v.isEmpty {
              UserDefaults.standard.set(String(v.prefix(100)), forKey: "hq-search-q")
            }
            if item.name == "view", let v = item.value,
               v.range(of: "^[A-Za-z0-9_-]{1,30}$", options: .regularExpression) != nil {
              UserDefaults.standard.set(v, forKey: "hq-search-view")
            }
          }
        }
        open = HQ_SECTIONS.flatMap { $0.items }.first { $0.id == "so" }
      }
      else if url.host == "rain" { open = HQ_SECTIONS.flatMap { $0.items }.first { $0.id == "rain" } }
      else if url.host == "tasks" { open = HQ_SECTIONS.flatMap { $0.items }.first { $0.id == "tasks" } }
      else if url.host == "xiaozhangben" { open = HQ_SECTIONS.flatMap { $0.items }.first { $0.id == "zb" } }
      else if url.host == "jiakang" { open = HQ_SECTIONS.flatMap { $0.items }.first { $0.id == "jk" } }
    }
    .fullScreenCover(item: $open, onDismiss: { HQSwitchTarget.pendingSlot = nil }) { p in
      if p.kind == "switch" { HQFaceGate(title: "Muse切号") { HQSwitchPage() } }
      else if p.kind == "repo" { HQFaceGate(title: p.name) { HQRepoPage(product: p) } }
      else if p.kind == "native-module" { HQNativeModulePage(product: p) }
      else if p.kind == "tools" { HQToolsPage() }
      else if p.kind == "records" { HQRecordsPage() }
      else if p.kind == "rain" { HQRainPage() }
      else if p.kind == "tasks" { HQTasksPage() }
      else if p.kind == "containers" { HQContainersPage() }
      else if p.kind == "nas" { HQNASPage() }
      else if p.kind == "web" { HQWebPage(product: p) }
      else if p.kind.hasPrefix("native") { HQNativePage(product: p) }
      else {
        VStack(spacing: 16) {
          Text(p.icon).font(.system(size: 56 * HQ_FS()))
          Text(p.name + " 待接入").font(.system(size: 20 * HQ_FS(), weight: .bold))
          Text("这个产品还没有 iOS/网页入口，接入后在这里打开。").foregroundColor(.gray)
          Button("回总部") { open = nil }
        }.padding(30)
      }
    }
  }
  @ViewBuilder
  func tabView(_ t: Int) -> some View {
    switch t {
    case 1: HQMembersTab(store: align) { p in open = p }
    case 2: HQTasksTab(store: align)
    case 3: HQProductsTab(store: align) { p in open = p }
    case 4: HQQuotaTab(store: align) { p in open = p }
    case 5: settings
    default: home
    }
  }
  // 大楼页：夜景大楼在上，原有首页功能全保留在下（合照/搜索/工作台·消息盒/签名/更新/收藏/产品宫格）
  var home: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 18) {
        HQBuildingView(store: align, tab: $tab)
        // 27 姐妹大合照两版横屏显眼位（点看大图，原图到位自动替换占位）
        HQGroupPhotoHeroSection(memberCount: align.team?.members.count ?? 0)
        // 办公室空间原生模块（工位额度/派活看板/台账/定时/合照，远程清单更新）
        HQOfficeSection(store: align)
        // 姐妹互联 4 张合照（点看大图，与成员页同组件同源）
        HQGroupPhotosSection(memberCount: align.team?.members.count ?? 0)
        // 远程模块：入口/页面/数据服务端清单控制，新增修改模块免更新 App（主人新规）
        HQRemoteModulesSection(store: align)
        TextField("搜索产品/空间/仓", text: $query)
          .padding(12).background(Color.white.opacity(0.1)).cornerRadius(12).foregroundColor(HQ_TEXT)
        HQPlusCard { p in open = p }
        HQSignCard()
        HQUpdateCard()
        if !favs.isEmpty && query.isEmpty {
          Text("⭐ 我的收藏").font(.system(size: 17 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            ForEach(HQ_SECTIONS.flatMap { $0.items }.filter { favs.contains($0.id) }) { p in
              Button { open = p } label: {
                VStack(spacing: 6) {
                  if let img = UIImage(named: HQ_LOGO[p.id] ?? "") { Image(uiImage: img).resizable().scaledToFit().frame(width: 44, height: 44).cornerRadius(10) }
                  else { Text(p.icon).font(.system(size: 30 * HQ_FS())).frame(height: 44) }
                  Text(p.name).font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT).lineLimit(1)
                }.frame(maxWidth: .infinity).padding(.vertical, 14).background(HQ_CARD).cornerRadius(16)
              }
            }
          }
        }
        ForEach(HQ_SECTIONS) { sec in
          Text(sec.title).font(.system(size: 17 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            ForEach(sec.items.filter { query.isEmpty || $0.name.contains(query) }) { p in
              Button { open = p } label: {
                VStack(spacing: 6) {
                  if let img = UIImage(named: HQ_LOGO[p.id] ?? "") {
                    Image(uiImage: img).resizable().scaledToFit().frame(width: 44, height: 44).cornerRadius(10)
                  } else { Text(p.icon).font(.system(size: 30 * HQ_FS())).frame(height: 44) }
                  Text(p.name).font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT).lineLimit(1)
                  Text(p.note).font(.system(size: 10 * HQ_FS())).foregroundColor(HQ_ACCENT)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(HQ_CARD)
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(HQ_GOLD.opacity(0.35), lineWidth: 1))
                .cornerRadius(16)
              }
              .contextMenu {
                if p.id == "zc" { Button("📦 打开智仓") { open = p } }
                if p.id == "fu" { Button("⛽ 打开油管家") { open = p } }
                if p.id == "switch" { Button("💬 对话录入（进切号对姐妹说）") { open = p } }
                Button("收藏/取消收藏") {
                  if favs.contains(p.id) { favs.removeAll { $0 == p.id } } else { favs.append(p.id) }
                  UserDefaults.standard.set(favs, forKey: "hq-favs")
                }
                if p.url.hasPrefix("http") {
                  Button("复制链接") { UIPasteboard.general.string = p.url }
                }
                Button("复制名称") { UIPasteboard.general.string = p.name }
              }
            }
          }
        }
        Text("标「原生」的为原生模块；切号/发布页为网页容器（本质网页），完整网页版在各模块右上角。")
          .foregroundColor(HQ_TEXT.opacity(0.5)).font(.system(size: 12 * HQ_FS()))
      }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(LinearGradient(colors: [HQ_BG1, HQ_BG2], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    .refreshable { await align.load(force: true) }
  }
  // 设置页：安卓项在前（令牌/3D大楼/重新拉取/检查更新/下载上一版/数据源说明），
  // iOS 原有项保留在后（主题/字号/统一账号/Face ID 解锁/续签提醒）
  @AppStorage("hq-theme") private var theme = 0
  @AppStorage("hq-font-scale") private var fontScale = 1.0
  @AppStorage("hq-faceid-lock") private var faceLock = false
  @AppStorage("hq-3d-building") private var use3D = true
  @State private var tokenInput = ""
  @State private var tokenSet = !HQKeychain.get("hq-api-token").isEmpty
  @State private var tokenMsg = ""
  @State private var refetchMsg = ""
  var settings: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 16) {
        Text("设置").font(.system(size: 22 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
        VStack(alignment: .leading, spacing: 10) {
          Text("接口令牌").font(.system(size: 16 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
          Text("令牌只存本机钥匙串（加密存储，不上传、不显示）。留空保存 = 只读模式，只拉取 team.json 公开数据；填了令牌，拉取时随请求带上。")
            .foregroundColor(HQ_TEXT.opacity(0.65)).font(.system(size: 13 * HQ_FS()))
          Text(tokenSet ? "当前：已保存令牌" : "当前：未保存令牌（只读）")
            .foregroundColor(tokenSet ? HQ_ACCENT : HQ_TEXT.opacity(0.6))
            .font(.system(size: 13 * HQ_FS(), weight: .semibold))
          SecureField("粘贴接口令牌（留空只读）", text: $tokenInput)
            .padding(12).background(HQ_CARD).cornerRadius(12).foregroundColor(HQ_TEXT)
            .autocapitalization(.none).disableAutocorrection(true)
          Button {
            let v = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if v.isEmpty { HQKeychain.delete("hq-api-token") }
            else if !HQKeychain.set("hq-api-token", v) {
              tokenMsg = "⚠️ 令牌没存进钥匙串（系统拒绝），仍是只读，解锁手机后再试"
              return
            }
            tokenSet = !v.isEmpty; tokenInput = ""
            tokenMsg = v.isEmpty ? "已清空令牌，切回只读，正在刷新…" : "令牌已存本机钥匙串，正在刷新…"
            Task {
              let ok = await align.load(force: true)
              tokenMsg = (v.isEmpty ? "只读模式" : "令牌已保存") + (ok
                ? "，数据已刷新（生成 \(align.team?.generated_at ?? "-")）"
                : "，但这次拉取失败，显示缓存，下拉重试")
            }
          } label: {
            Text("保存令牌并刷新").font(.system(size: 15 * HQ_FS(), weight: .bold)).foregroundColor(HQ_BG2)
              .frame(maxWidth: .infinity).padding(.vertical, 12)
              .background(LinearGradient(colors: [HQ_GOLD, Color(red: 0.65, green: 0.48, blue: 0.05)],
                                         startPoint: .leading, endPoint: .trailing))
              .cornerRadius(12)
          }.buttonStyle(.plain)
          if !tokenMsg.isEmpty {
            Text(tokenMsg).foregroundColor(HQ_TEXT.opacity(0.8)).font(.system(size: 13 * HQ_FS()))
          }
        }.hqCard()
        Toggle("3D 大楼首页（夜景大楼可拖动旋转）", isOn: $use3D).foregroundColor(HQ_TEXT)
        Text("关掉后大楼页改平铺楼层列表，老机型更省电。")
          .foregroundColor(HQ_TEXT.opacity(0.6)).font(.system(size: 12 * HQ_FS()))
        Button {
          refetchMsg = "正在重新拉取 team.json…"
          Task {
            let ok = await align.load(force: true)
            refetchMsg = ok ? "已更新（生成 \(align.team?.generated_at ?? "-")）"
                            : "拉取失败，继续显示缓存，检查网络再试"
          }
        } label: {
          Text(align.refreshing ? "拉取中…" : "重新拉取 team.json")
            .font(.system(size: 15 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_ACCENT)
        }.disabled(align.refreshing)
        if !refetchMsg.isEmpty {
          Text(refetchMsg).foregroundColor(HQ_TEXT.opacity(0.8)).font(.system(size: 13 * HQ_FS()))
        }
        HQUpdateCard()
        HQPrevVersionButton()
        VStack(alignment: .leading, spacing: 8) {
          Text("版本与数据源").font(.system(size: 16 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
          Text("大明总部 iOS v" + HQ_VERSION)
            .foregroundColor(HQ_TEXT.opacity(0.85)).font(.system(size: 14 * HQ_FS()))
          Text("数据源：dm.vi.gs/team.json 由 Worker 动态生成，合并成员额度、任务、产品、公告与空间；产品署名覆盖来自 dm.vi.gs/api/products。打开先显上次缓存再后台刷新，弱网不白屏；下拉或点顶栏 ⟳ 可强制刷新。")
            .foregroundColor(HQ_TEXT.opacity(0.65)).font(.system(size: 13 * HQ_FS()))
          if let t = align.team {
            Text("当前数据生成：\(t.generated_at ?? "-")\(align.fromCache ? "（缓存）" : "（在线）")")
              .foregroundColor(HQ_TEXT.opacity(0.65)).font(.system(size: 13 * HQ_FS()))
            if let s = t.source, !s.isEmpty {
              Text(s).foregroundColor(HQ_TEXT.opacity(0.5)).font(.system(size: 12 * HQ_FS()))
            }
            if let n = t.note, !n.isEmpty {
              Text(n).foregroundColor(HQ_TEXT.opacity(0.5)).font(.system(size: 12 * HQ_FS()))
            }
          }
        }.hqCard()
        Text("主题").font(.system(size: 16 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
        Picker("主题", selection: $theme) {
          Text("深蓝金").tag(0); Text("浅色").tag(1); Text("深色").tag(2)
        }.pickerStyle(.segmented)
        Text("字体大小").font(.system(size: 16 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT)
        Picker("字体", selection: $fontScale) {
          Text("小").tag(0.9); Text("标准").tag(1.0); Text("大").tag(1.15); Text("特大").tag(1.3)
        }.pickerStyle(.segmented)
        HQAccountPage()
        Toggle("打开总部时 Face ID 解锁", isOn: $faceLock).foregroundColor(HQ_TEXT)
        Button("开启续签提醒（到期前1天通知）") { HQNotify.request() }.foregroundColor(HQ_ACCENT)
        HQSignCard()
        HQCrashLogCard()
        Text("免费自签 7 天续一次，只需签这一个 App。App 本体不能在 App 内自装/自更新（苹果签名限制）：用 SideStore 一键安装续签，或借电脑 Sideloadly 装；上面显示签名约剩天数。智仓/油管家原生嵌入，其余产品网页嵌入，账号数据云端同步。远程推送需付费开发者账号，小组件需单独签名占名额，均未做；本地续签提醒已做。")
          .foregroundColor(HQ_TEXT.opacity(0.65)).font(.system(size: 14 * HQ_FS()))
      }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(LinearGradient(colors: [HQ_BG1, HQ_BG2], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
  }
}


// Muse 切号：网页容器槽位（27 只是首次预置，可无限新增不封顶），每账号独立 WKWebsiteDataStore(forIdentifier:) 隔离，不串号
// v1.9.1：名字/邮箱/排序/置顶/最近使用按槽 ID 落盘；ID 单调递增永不复用；删除确认并清网页数据；
// 每槽可绑定密匣 2FA 条目，验证码页自动预填动态码（填前 Face ID，码不进剪贴板、列表不显示）；
// 槽位搜索/置顶/最近使用/额度低优先排序/重名提醒/配置导出导入（不含登录数据与 2FA 密钥）
struct HQSlot: Identifiable { let id: Int; var name: String }
extension HQCurrentWeb {
  @discardableResult
  static func fillLogin(target: WKWebView? = nil) -> Bool {
    let u0 = HQKeychain.get("hq-user"); let p0 = HQKeychain.get("hq-pass")
    guard !u0.isEmpty, let v = target ?? view else { return false }
    // 统一密码只填自家域：页面跳到外站/自定义空间时不填，防钓鱼页套密码
    let host = v.url?.host?.lowercased() ?? ""
    guard HQSecurity.isOwnDomain(host) else { return false }
    func esc(_ v: String) -> String {
      let d = (try? JSONSerialization.data(withJSONObject: [v])) ?? Data()
      let t = String(data: d, encoding: .utf8) ?? "[\"\"]"
      return String(t.dropFirst().dropLast())
    }
    let u = esc(u0); let p = esc(p0)
    let js = """
    (function(){function set(e,v){if(!e)return;e.focus();var s=Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype,'value').set;s.call(e,v);e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}));}
    var inputs=[...document.querySelectorAll('input')].filter(e=>e.offsetParent!==null);
    set(inputs.find(e=>['email','text','tel'].includes(e.type)),\(u));
    set(inputs.find(e=>e.type=='password'),\(p));})()
    """
    v.evaluateJavaScript(js, completionHandler: nil)
    return true
  }
}
// 头像大图查看层守卫（深修）：旧版只在进槽位时 0.8 秒触摸屏障 + 一次性 JS 关
// [role=dialog]/lightbox 类名层，主人路径是 SPA 内切菜单回主聊（pushState 路由
// 切换、无整页加载、didFinish 不触发），查看层由 SPA 恢复状态/路由残留晚于
// 屏障窗口才挂载，且类名多为工具类哈希、旧选择器根本选不中，所以复发。
// 本守卫常驻页面：监听路由切换与 DOM 变化，查看层一出现就关；但主人主动点
// 头像/图片打开的放行（记录最近一次点按目标），不误关正常看图。
enum HQViewerGuard {
  static let script = """
  (function(){
    if(window.__hqViewerGuard) { window.__hqCloseViewers && window.__hqCloseViewers('reinstall'); return; }
    window.__hqViewerGuard = true;
    var lastAvatarTap = 0;
    var suppressUntil = Date.now() + 6000; // 首载恢复状态窗口
    function isViewer(el){
      if(!el || el.nodeType !== 1) return false;
      var r = el.getBoundingClientRect();
      if(r.width < innerWidth*0.8 || r.height < innerHeight*0.6) return false;
      var cs = getComputedStyle(el);
      if(cs.display === 'none' || cs.visibility === 'hidden') return false;
      if(cs.position !== 'fixed' && cs.position !== 'absolute') return false;
      if(el.querySelector('textarea, input, [contenteditable="true"]')) return false;
      var imgs = el.querySelectorAll('img');
      for(var i=0;i<imgs.length;i++){
        var ir = imgs[i].getBoundingClientRect();
        if(ir.width > innerWidth*0.5 && ir.height > innerHeight*0.3) return true;
      }
      return false;
    }
    function candidates(){
      var out = [];
      var sel = '[role=dialog], [aria-modal="true"], body > div, body > section';
      document.querySelectorAll(sel).forEach(function(el){ if(isViewer(el)) out.push(el); });
      if(!out.length){
        document.querySelectorAll('div, section').forEach(function(el){
          if(out.length < 4 && isViewer(el)) out.push(el);
        });
      }
      // 只留最外层，避免父子重复处理
      return out.filter(function(el){ return !out.some(function(o){ return o !== el && o.contains(el); }); });
    }
    function clearRestoreState(){
      try{
        [sessionStorage, localStorage].forEach(function(st){
          var kill = [];
          for(var i=0;i<st.length;i++){
            var k = st.key(i) || '';
            if(/viewer|lightbox|photo[-_]?preview|image[-_]?preview|avatar[-_]?preview/i.test(k)) kill.push(k);
          }
          kill.forEach(function(k){ st.removeItem(k); });
        });
      }catch(e){}
    }
    function closeOne(el){
      var btn = el.querySelector('button[aria-label*=close i], button[aria-label*=关闭], [class*=close i]');
      if(btn) btn.click();
      ['keydown','keyup'].forEach(function(t){
        document.dispatchEvent(new KeyboardEvent(t,{key:'Escape',code:'Escape',bubbles:true}));
        if(document.activeElement) document.activeElement.dispatchEvent(
          new KeyboardEvent(t,{key:'Escape',code:'Escape',bubbles:true}));
      });
      setTimeout(function(){
        if(isViewer(el)){
          // SPA 忽略合成 Escape/关闭钮时兜底：只隐藏不删节点（删 React 节点会
          // 让其对账崩溃），并解掉查看层锁的 body 滚动
          el.style.setProperty('display','none','important');
          el.setAttribute('aria-hidden','true');
          document.body.style.overflow = '';
          document.documentElement.style.overflow = '';
        }
      }, 350);
    }
    window.__hqCloseViewers = function(reason){
      var now = Date.now();
      if(now - lastAvatarTap < 2000) return 'allowed-user-tap';
      if(now > suppressUntil && reason !== 'native') return 'outside-window';
      var list = candidates();
      list.forEach(closeOne);
      if(list.length) clearRestoreState();
      return list.length ? 'closed' : 'none';
    };
    document.addEventListener('pointerdown', function(e){
      var t = e.target;
      if(t && t.closest && t.closest('img, [class*=avatar i]')) lastAvatarTap = Date.now();
    }, true);
    function onRoute(){
      suppressUntil = Date.now() + 4000;
      clearRestoreState();
      var ae = document.activeElement;
      if(ae && ae.closest && ae.closest('[class*=avatar i], img')) ae.blur();
      [0,150,400,900,1800,3200].forEach(function(ms){
        setTimeout(function(){ window.__hqCloseViewers('route'); }, ms);
      });
    }
    ['pushState','replaceState'].forEach(function(m){
      var orig = history[m];
      history[m] = function(){ var r = orig.apply(this, arguments); onRoute(); return r; };
    });
    window.addEventListener('popstate', onRoute);
    window.addEventListener('hashchange', onRoute);
    new MutationObserver(function(){
      if(Date.now() <= suppressUntil) window.__hqCloseViewers('mutation');
    }).observe(document.documentElement, {childList:true, subtree:true});
    [300,900,2000,4000,5800].forEach(function(ms){
      setTimeout(function(){ window.__hqCloseViewers('load'); }, ms);
    });
  })();
  """
}

enum HQCurrentWeb {
  static weak var view: WKWebView?
  static var owner = ""
  // 全局指针只作兜底：各页自持引用优先；claim 记录归属，dismantle 只释放自己的，
  // 查码 sheet 关闭时 restore 回原页，防验证码/一键登录填错页。
  static func claim(_ w: WKWebView, owner: String) { view = w; self.owner = owner }
  static func release(_ w: WKWebView) { if view === w { view = nil; owner = "" } }
  static func restore(_ w: WKWebView?, owner: String) { view = w; self.owner = owner }
  static let otpJS = """
  var inputs=[...document.querySelectorAll('input')].filter(e=>e.offsetParent!==null&&!['hidden','password','email'].includes(e.type));
  var otp=inputs.filter(e=>(e.maxLength==1)||/code|otp|verif|token/i.test(e.name+e.id+e.placeholder+e.autocomplete));
  """
  // 探测验证码框：返回 totp / email / none（按页面文案区分验证器码与邮箱码，框里已有内容不打扰）
  static func probeCode(target: WKWebView? = nil) async -> String {
    guard let v = target ?? view else { return "none" }
    let js = "(function(){\(otpJS) if(!otp.length) return 'none'; if(otp.some(e=>e.value)) return 'none'; var t=(document.body?document.body.innerText:'').toLowerCase(); if(/authenticator|two-factor|two factor|2fa|验证器|动态码/.test(t)) return 'totp'; return 'email';})()"
    return await withCheckedContinuation { c in
      v.evaluateJavaScript(js) { r, _ in c.resume(returning: (r as? String) ?? "none") }
    }
  }
  // 关掉网页端残留的头像大图查看层：常驻守卫（HQViewerGuard）负责 SPA 内
  // 路由切换/恢复状态时自动关，这里是原生侧补触发（进槽位/加载完成时）。
  // 主动点头像打开的查看层由守卫按最近点按放行，不误关。
  static func closeImageViewer(target: WKWebView? = nil) {
    let js = HQViewerGuard.script + "\nwindow.__hqCloseViewers && window.__hqCloseViewers('native');"
    (target ?? view)?.evaluateJavaScript(js, completionHandler: nil)
  }
  // 预填验证码，默认不进剪贴板；返回是否填进框
  @discardableResult
  static func fill(_ code: String, copy: Bool = false, target: WKWebView? = nil) async -> Bool {
    if copy { UIPasteboard.general.string = code }
    guard let v = target ?? view else { return false }
    let js = """
    (function(){var code='\(code)';\(otpJS)
    function set(e,val){e.focus();var s=Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype,'value').set;s.call(e,val);e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}));}
    if(otp.length>=code.length&&otp.length>1){otp.slice(0,code.length).forEach((e,i)=>set(e,code[i]));return 'filled';}
    var t=otp[0]; if(t){set(t,code);return 'filled';} return 'no-input';})()
    """
    return await withCheckedContinuation { c in
      v.evaluateJavaScript(js) { r, _ in c.resume(returning: (r as? String) == "filled") }
    }
  }
}
extension HQCurrentWeb {
  // 登录态健康检查：只看当前页本地特征（登录页/验证码框/扫码页），不发探活请求不耗额度
  static func health(target: WKWebView? = nil) async -> String {
    guard let v = target ?? view else { return "" }
    let js = """
    (function(){var u=location.href.toLowerCase();var t=(document.body?document.body.innerText:'').toLowerCase();
    if(/login|signin|sign-in|auth/.test(u)) return 'out';
    var inputs=[...document.querySelectorAll('input')].filter(e=>e.offsetParent!==null);
    if(inputs.some(e=>e.type=='password'||e.type=='email')) return 'out';
    if(/scan the qr|link a device|扫码登录|log in|sign in|登录/.test(t)&&inputs.length) return 'out';
    return 'in';})()
    """
    return await withCheckedContinuation { c in
      v.evaluateJavaScript(js) { r, _ in c.resume(returning: (r as? String) ?? "") }
    }
  }
}
enum HQFaceAuth {
  static func auth(_ reason: String) async -> Bool {
    let ctx = LAContext(); var err: NSError?
    guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else { return false }
    return await withCheckedContinuation { c in
      ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in c.resume(returning: ok) }
    }
  }
}
class HQSwitchNav: NSObject, WKNavigationDelegate, WKUIDelegate,
                   WKScriptMessageHandler {
  var onFinish: ((URL?) -> Void)?
  var onExternal: ((URL) -> Void)?
  var onNotice: ((String) -> Void)?
  var lastURL: URL?
  weak var webView: WKWebView?
  var pendingExternalDownload: URL?
  func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) { onFinish?(w.url) }
  // 导航白名单（单一数据源 HQSecurity.switchDomains）：槽内只留 Muse/
  // Anthropic/Meta/Google 登录域；白名单外点链接弹确认显 host，
  // 程序跳转（登录重定向链）放行不断流；非 http(s) 只 tel/mailto 确认。
  func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    guard let u = action.request.url else { decisionHandler(.cancel); return }
    if u.scheme == "hq-retry" {
      decisionHandler(.cancel)
      if let last = lastURL { w.load(URLRequest(url: last)) }
      return
    }
    if u.scheme == "http" || u.scheme == "https" {
      lastURL = u
      // 下载扩展名外链放行到响应层统一弹下载确认（与总部网页同口径，免双弹）
      if !HQSecurity.switchAllowed(u), action.navigationType == .linkActivated,
         HQDownloadRoute.isDownloadExtension(u), action.targetFrame?.isMainFrame ?? true {
        pendingExternalDownload = u
        decisionHandler(.allow)
        return
      }
      if !HQSecurity.switchAllowed(u),
         action.navigationType == .linkActivated || action.navigationType == .formSubmitted {
        decisionHandler(.cancel)
        if let ext = onExternal { ext(u) }
        else { onNotice?("外链已拦截：" + (u.host ?? "") + " 不在切号白名单内") }
        return
      }
      decisionHandler(.allow)
      return
    }
    decisionHandler(.cancel)
    if u.scheme == "tel" || u.scheme == "mailto" { onExternal?(u) }
    else { onNotice?("已拦截非网页链接（\(u.scheme ?? "未知")://）") }
  }
  func webView(_ w: WKWebView, decidePolicyFor response: WKNavigationResponse,
               decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
    if pendingExternalDownload != nil {
      pendingExternalDownload = nil
      if !HQDownloadRoute.shouldDownload(response: response),
         let u = response.response.url, !HQSecurity.switchAllowed(u) {
        decisionHandler(.cancel)
        if let ext = onExternal { ext(u) }
        else { onNotice?("外链已拦截：" + (u.host ?? "") + " 不在切号白名单内") }
        return
      }
    }
    HQDownloadRoute.decide(response: response, allowed: HQSecurity.switchAllowed,
                           onNotice: onNotice, handler: decisionHandler)
  }
  func webView(_ w: WKWebView, navigationAction: WKNavigationAction,
               didBecome download: WKDownload) {
    HQDownloadRoute.track(download, onNotice: onNotice)
  }
  func webView(_ w: WKWebView, navigationResponse: WKNavigationResponse,
               didBecome download: WKDownload) {
    HQDownloadRoute.track(download, onNotice: onNotice)
  }
  // blob/data/a[download] 下载桥（旧版切号容器没注入，点了静默没反应）
  func userContentController(_ controller: WKUserContentController,
                             didReceive message: WKScriptMessage) {
    HQDownloadRoute.handleBridgeMessage(message, allowed: HQSecurity.switchAllowed,
                                        onNotice: onNotice) { [weak self] u in
      guard let w = self?.webView else {
        self?.onNotice?("⚠️ 页面已关闭，下载未开始，请重新点一次"); return
      }
      let notice = self?.onNotice
      w.startDownload(using: URLRequest(url: u)) { dl in
        HQDownloadRoute.track(dl, onNotice: notice)
      }
    }
  }
  // 新窗口：只响应用户点按，白名单内本槽加载（登录态仍在该槽隔离仓），
  // 白名单外确认，自动弹窗拒绝明示
  func webView(_ w: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
               for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let u = action.request.url {
      if action.navigationType != .linkActivated {
        onNotice?("已拦截页面自动弹窗：" + (u.host ?? u.scheme ?? ""))
        return nil
      }
      if u.scheme == "http" || u.scheme == "https" {
        if HQSecurity.switchAllowed(u) { w.load(action.request) }
        else { onExternal?(u) }
      } else if u.scheme == "tel" || u.scheme == "mailto" {
        onExternal?(u)
      } else {
        onNotice?("已拦截非网页链接（\(u.scheme ?? "未知")://）")
      }
    }
    return nil
  }
  func webView(_ w: WKWebView, didReceive challenge: URLAuthenticationChallenge,
               completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
       let trust = challenge.protectionSpace.serverTrust {
      var err: CFError?
      if SecTrustEvaluateWithError(trust, &err) {
        completionHandler(.performDefaultHandling, nil)
      } else {
        completionHandler(.cancelAuthenticationChallenge, nil)
        onNotice?("证书校验失败，已拦截：" + challenge.protectionSpace.host)
      }
      return
    }
    completionHandler(.performDefaultHandling, nil)
  }
  func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
    if (e as NSError).code != NSURLErrorCancelled { showError(w, e) }
  }
  func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) {
    if (e as NSError).code != NSURLErrorCancelled { showError(w, e) }
  }
  func showError(_ w: WKWebView, _ e: Error) {
    let host = lastURL?.host ?? ""
    w.loadHTMLString("<meta name=viewport content='width=device-width'><body style='font-family:-apple-system;padding:40px;text-align:center'><h2>打开失败</h2><p>\(host) 打不开：\(e.localizedDescription)</p><p><a href='hq-retry://retry' style='font-size:18px'>点这里原地重试</a></p><p>或点「换号」重新进这个槽位。</p></body>", baseURL: nil)
  }
  // 媒体权限只给精确主机 claude.ai/muse.ai，不给整个子域树
  func webView(_ w: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
               initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
               decisionHandler: @escaping (WKPermissionDecision) -> Void) {
    let host = origin.host.lowercased()
    decisionHandler(host == "claude.ai" || host == "muse.ai" ? .grant : .prompt)
  }
}
struct HQSwitchWeb: UIViewRepresentable {
  let slot: Int
  var onExternal: ((URL) -> Void)? = nil
  var onNotice: ((String) -> Void)? = nil
  var onLoaded: ((URL?) -> Void)? = nil
  var onWebView: ((WKWebView) -> Void)? = nil
  func makeCoordinator() -> HQSwitchNav {
    let n = HQSwitchNav(); n.onFinish = onLoaded
    n.onExternal = onExternal; n.onNotice = onNotice; return n
  }
  func makeUIView(context: Context) -> WKWebView {
    let cfg = WKWebViewConfiguration()
    cfg.preferences.javaScriptCanOpenWindowsAutomatically = false // 页面不能自动开窗
    // 头像大图守卫随文档注入（与通用网页一致），不只靠加载后补触发
    cfg.userContentController.addUserScript(WKUserScript(
      source: HQViewerGuard.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    cfg.userContentController.addUserScript(WKUserScript(
      source: HQDownloadBridge.script, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
    cfg.userContentController.add(context.coordinator, name: "hqDownload")
    if #available(iOS 17.0, *) {
      cfg.websiteDataStore = WKWebsiteDataStore(forIdentifier: HQSlotStore.uuid(slot))
    } else {
      cfg.websiteDataStore = .nonPersistent()
    }
    let w = WKWebView(frame: .zero, configuration: cfg)
    context.coordinator.webView = w
    w.navigationDelegate = context.coordinator
    w.uiDelegate = context.coordinator
    HQCurrentWeb.claim(w, owner: "switch-\(slot)")
    DispatchQueue.main.async { onWebView?(w) }
    w.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    w.load(URLRequest(url: URL(string: "https://muse.ai")!))
    return w
  }
  func updateUIView(_ w: WKWebView, context: Context) {
    context.coordinator.webView = w
    context.coordinator.onFinish = onLoaded
    context.coordinator.onExternal = onExternal
    context.coordinator.onNotice = onNotice
  }
  static func dismantleUIView(_ w: WKWebView, coordinator: HQSwitchNav) { HQCurrentWeb.release(w) }
}
enum HQSlotStore {
  static let preset = ["奕晗","昕儿","若杉","小梧","柳柳","琪琪","晴晴","玖棠","梓宁","昭萱","若华","若英","芷兰","栀暖","扶光","令仪","映棠","春晖","嘉卉","华年","沅芷","若昭","昭芷","汀兰","沐葵","桐曦","栖梧"]
  // 首次播种并落盘：预置 27 人名（已有改名不覆盖）
  static func ids() -> [Int] {
    let d = UserDefaults.standard
    if let v = d.array(forKey: "hq-slot-ids") as? [Int] { return v }
    let v = Array(0..<27)
    for (i, id) in v.enumerated() where d.string(forKey: "hq-slot-name-\(id)") == nil {
      d.set(preset[i], forKey: "hq-slot-name-\(id)")
    }
    d.set(v, forKey: "hq-slot-ids")
    return v
  }
  static func saveIds(_ v: [Int]) { UserDefaults.standard.set(v, forKey: "hq-slot-ids") }
  // ID 单调递增永不复用，删掉最大号再新增也不会继承旧槽登录数据
  static func addId() -> Int {
    let d = UserDefaults.standard
    var v = ids()
    var n = d.integer(forKey: "hq-slot-next")
    if n <= (v.max() ?? -1) { n = (v.max() ?? -1) + 1 }
    d.set(n + 1, forKey: "hq-slot-next")
    v.append(n); saveIds(v)
    return n
  }
  static func removeId(_ id: Int) { saveIds(ids().filter { $0 != id }) }
  static func uuid(_ slot: Int) -> UUID {
    let k = "hq-slot-uuid-\(slot)"
    if let s = UserDefaults.standard.string(forKey: k), let u = UUID(uuidString: s) { return u }
    let u = UUID(); UserDefaults.standard.set(u.uuidString, forKey: k); return u
  }
  static func name(_ slot: Int) -> String { UserDefaults.standard.string(forKey: "hq-slot-name-\(slot)") ?? "账号\(slot + 1)" }
  static func setName(_ slot: Int, _ n: String) { UserDefaults.standard.set(n, forKey: "hq-slot-name-\(slot)") }
  static func email(_ slot: Int) -> String { UserDefaults.standard.string(forKey: "hq-slot-email-\(slot)") ?? "" }
  static func setEmail(_ slot: Int, _ e: String) { UserDefaults.standard.set(e, forKey: "hq-slot-email-\(slot)") }
  // 绑定成员（额度/头像按绑定成员取，改名不断匹配；未绑回退同名唯一匹配）
  static func member(_ slot: Int) -> String { UserDefaults.standard.string(forKey: "hq-slot-member-\(slot)") ?? "" }
  static func setMember(_ slot: Int, _ v: String) { UserDefaults.standard.set(v, forKey: "hq-slot-member-\(slot)") }
  // 手动额度兜底（team.json 对不上时手动填，标注来源与时间，绝不编数）
  static func manualQuota(_ slot: Int) -> (Double, String)? {
    let d = UserDefaults.standard
    guard d.object(forKey: "hq-slot-quota-\(slot)") != nil else { return nil }
    return (d.double(forKey: "hq-slot-quota-\(slot)"),
            d.string(forKey: "hq-slot-quota-at-\(slot)") ?? "")
  }
  static func setManualQuota(_ slot: Int, _ v: Double?) {
    let d = UserDefaults.standard
    if let v {
      d.set(v, forKey: "hq-slot-quota-\(slot)")
      let df = DateFormatter(); df.dateFormat = "MM-dd HH:mm"
      d.set(df.string(from: Date()), forKey: "hq-slot-quota-at-\(slot)")
    } else {
      d.removeObject(forKey: "hq-slot-quota-\(slot)")
      d.removeObject(forKey: "hq-slot-quota-at-\(slot)")
    }
  }
  static func totpId(_ slot: Int) -> String { UserDefaults.standard.string(forKey: "hq-slot-totp-\(slot)") ?? "" }
  static func setTotpId(_ slot: Int, _ v: String) { UserDefaults.standard.set(v, forKey: "hq-slot-totp-\(slot)") }
  static func pinned() -> [Int] { UserDefaults.standard.array(forKey: "hq-slot-pinned") as? [Int] ?? [] }
  static func savePinned(_ v: [Int]) { UserDefaults.standard.set(v, forKey: "hq-slot-pinned") }
  static func lastUsed() -> [Int: Double] {
    let raw = UserDefaults.standard.dictionary(forKey: "hq-slot-last") as? [String: Double] ?? [:]
    var out: [Int: Double] = [:]
    for (k, v) in raw { if let i = Int(k) { out[i] = v } }
    return out
  }
  static func touch(_ slot: Int) {
    var m = lastUsed(); m[slot] = Date().timeIntervalSince1970
    var raw: [String: Double] = [:]
    for (k, v) in m { raw[String(k)] = v }
    UserDefaults.standard.set(raw, forKey: "hq-slot-last")
  }
  // 删除槽位：等网页数据真删完（completion）再删元数据并回读校验，
  // 强杀/异步未完成不残留数据仓；完成回调报结果
  static func wipe(_ slot: Int, done: @escaping (Bool) -> Void) {
    let finish = {
      let d = UserDefaults.standard
      for k in ["hq-slot-name-\(slot)", "hq-slot-email-\(slot)", "hq-slot-totp-\(slot)",
                "hq-slot-uuid-\(slot)", "hq-slot-health-\(slot)", "hq-slot-health-at-\(slot)",
                "hq-slot-member-\(slot)", "hq-slot-quota-\(slot)", "hq-slot-quota-at-\(slot)"] {
        d.removeObject(forKey: k)
      }
      savePinned(pinned().filter { $0 != slot })
      var m = lastUsed(); m[slot] = nil
      var raw: [String: Double] = [:]
      for (k, v) in m { raw[String(k)] = v }
      d.set(raw, forKey: "hq-slot-last")
      removeId(slot)
      done(!ids().contains(slot) && d.string(forKey: "hq-slot-uuid-\(slot)") == nil)
    }
    if #available(iOS 17.0, *) {
      let store = WKWebsiteDataStore(forIdentifier: uuid(slot))
      store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                       modifiedSince: .distantPast) { finish() }
    } else { finish() }
  }
  // 槽位残留清理：不在槽位表里的 hq-slot-* 元数据/置顶/最近使用一并清
  @discardableResult
  static func cleanupOrphans() -> Int {
    let valid = Set(ids())
    let d = UserDefaults.standard
    var removed = 0
    for k in d.dictionaryRepresentation().keys where k.hasPrefix("hq-slot-") {
      if ["hq-slot-ids", "hq-slot-next", "hq-slot-pinned", "hq-slot-last", "hq-slot-sort"].contains(k) { continue }
      if let id = Int(k.split(separator: "-").last ?? ""), !valid.contains(id) {
        d.removeObject(forKey: k); removed += 1
      }
    }
    let pin = pinned().filter { valid.contains($0) }
    if pin != pinned() { savePinned(pin); removed += 1 }
    var m = lastUsed(); let before = m.count
    m = m.filter { valid.contains($0.key) }
    if m.count != before {
      var raw: [String: Double] = [:]
      for (k, v) in m { raw[String(k)] = v }
      d.set(raw, forKey: "hq-slot-last"); removed += 1
    }
    return removed
  }
  static func totpItems() -> [HQTOTPItem] {
    let raw = HQKeychain.get("hq-totp")
    guard let d = raw.data(using: .utf8), let v = try? JSONDecoder().decode([HQTOTPItem].self, from: d) else { return [] }
    return v
  }
}
// 额度页跳转与切号头像共用映射：team.json 成员名 ↔ 切号槽位名精确同名且
// 唯一才算对应（预置 27 槽位名与 team.json 27 成员名同集）；重名/改名对不上
// 返回 nil，宁可提示也不猜，防串号串头像。
enum HQSwitchTarget {
  static var pendingSlot: Int? = nil
  static func slot(forMember name: String) -> Int? {
    // 绑定成员优先（改名不断），未绑回退同名唯一匹配，重名不猜防串号
    let bound = HQSlotStore.ids().filter { HQSlotStore.member($0) == name }
    if bound.count == 1 { return bound[0] }
    if bound.count > 1 { return nil }
    let matches = HQSlotStore.ids().filter {
      HQSlotStore.member($0).isEmpty && HQSlotStore.name($0) == name
    }
    return matches.count == 1 ? matches[0] : nil
  }
}
struct HQSwitchPage: View {
  @Environment(\.dismiss) var dismiss
  @State private var current: Int? = nil
  @State private var slotIds: [Int] = []
  @State private var names: [Int: String] = [:]
  @State private var emails: [Int: String] = [:]
  @State private var pinned: [Int] = []
  @State private var lastUsed: [Int: Double] = [:]
  @State private var search = ""
  @State private var sortMode = 0 // 0手动 1最近使用 2额度低优先
  @State private var editing: Int? = nil
  @State private var editText = ""
  @State private var emailEditing: Int? = nil
  @State private var emailText = ""
  @State private var deleting: Int? = nil
  @State private var binding: Int? = nil
  @State private var dupPending: (Int, String)? = nil
  @State private var importPending = false
  @State private var showChama = false
  @State private var switchWeb: WKWebView? = nil
  @State private var savedWeb: WKWebView? = nil
  @State private var savedOwner = ""
  @State private var members: [String: HQAlignMember] = [:]
  @State private var avatarOverrides: [String: String] = [:] // /api/spaces 登记头像优先
  @State private var fillMsg = ""
  @State private var touchShield = false // 切号进入后短暂挡触摸，防槽位卡点按穿透误触头像
  @State private var attempted: Set<String> = []
  @State private var externalURL: URL? = nil
  @State private var memberBinding: Int? = nil
  @State private var quotaEditing: Int? = nil
  @State private var quotaText = ""
  @State private var importPreview: String? = nil
  @State private var pendingImport: [[String: Any]]? = nil
  // 有效成员：绑定优先，未绑同名唯一（重名不猜）
  func effMember(_ i: Int) -> HQAlignMember? {
    let bound = HQSlotStore.member(i)
    if !bound.isEmpty { return members[bound] }
    let name = names[i] ?? ""
    guard names.values.filter({ $0 == name }).count == 1 else { return nil }
    return members[name]
  }
  func effQuota(_ i: Int) -> (Double, String)? {
    if let q = effMember(i)?.quota_remaining { return (q, "team.json") }
    if let mq = HQSlotStore.manualQuota(i) { return (mq.0, "手动 " + mq.1) }
    return nil
  }

  var displayed: [Int] {
    var v = slotIds
    if !search.isEmpty {
      v = v.filter { (names[$0] ?? "").localizedCaseInsensitiveContains(search) || (emails[$0] ?? "").localizedCaseInsensitiveContains(search) }
    }
    let pin = Set(pinned)
    switch sortMode {
    case 1: v.sort { (lastUsed[$0] ?? 0) > (lastUsed[$1] ?? 0) }
    case 2: v.sort { (effQuota($0)?.0 ?? 101) < (effQuota($1)?.0 ?? 101) }
    default: break
    }
    return v.filter { pin.contains($0) } + v.filter { !pin.contains($0) }
  }
  func lastLabel(_ i: Int) -> String? {
    guard let t = lastUsed[i] else { return nil }
    let s = Date().timeIntervalSince1970 - t
    if s < 3600 { return "刚用过" }
    if s < 86400 { return "\(Int(s / 3600))小时前用" }
    return "\(Int(s / 86400))天前用"
  }
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("‹ 总部") { dismiss() }.foregroundColor(HQ_ACCENT).font(.system(size: 16 * HQ_FS(), weight: .semibold))
        Spacer()
        Text(current.map { names[$0] ?? "账号" } ?? "Muse切号").foregroundColor(HQ_TEXT).font(.system(size: 17 * HQ_FS(), weight: .bold))
        Spacer()
        if current != nil {
          Button("自检") { if let c = current { Task { await checkHealth(slot: c, announce: true) } } }
            .foregroundColor(HQ_ACCENT)
          Button("填2FA") { Task { await fillTOTP(manual: true) } }.foregroundColor(HQ_ACCENT)
          Button("填邮箱码") { Task { await fillEmailCode(manual: true) } }.foregroundColor(HQ_ACCENT)
          Button("粘贴填码") { pasteFill() }.foregroundColor(HQ_ACCENT)
        }
        if current != nil { Button("换号") { current = nil }.foregroundColor(HQ_ACCENT) }
      }.padding(.horizontal, 16).padding(.vertical, 12).background(HQ_BG1)
      if let c = current {
        ZStack {
          HQSwitchWeb(slot: c, onExternal: { externalURL = $0 }, onNotice: { fillMsg = $0 }, onLoaded: { url in
            Task {
              try? await Task.sleep(nanoseconds: 400_000_000)
              HQCurrentWeb.closeImageViewer(target: switchWeb)
              await checkHealth(slot: c); await autoFill(slot: c, url: url)
            }
          }, onWebView: { switchWeb = $0 }).id(c)
          if touchShield {
            Color.clear.contentShape(Rectangle())
              .onTapGesture {}
          }
        }
        .onAppear {
          touchShield = true
          HQCurrentWeb.closeImageViewer(target: switchWeb)
          Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            touchShield = false
            HQCurrentWeb.closeImageViewer(target: switchWeb)
          }
        }
        .onChange(of: current) { _ in
          touchShield = true
          Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            touchShield = false
          }
        }
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            HStack {
              Text("网页容器 · 每账号独立隔离不串号 · 主号用官方App").foregroundColor(HQ_TEXT.opacity(0.65)).font(.system(size: 13 * HQ_FS()))
              Spacer()
              Button("＋ 新增槽位") { addSlot() }.foregroundColor(HQ_ACCENT).font(.system(size: 14 * HQ_FS(), weight: .semibold))
            }
            HStack(spacing: 8) {
              TextField("搜索名字/邮箱", text: $search)
                .padding(8).background(HQ_CARD).cornerRadius(10).foregroundColor(HQ_TEXT)
              Picker("排序", selection: $sortMode) {
                Text("手动").tag(0); Text("最近使用").tag(1); Text("额度低优先").tag(2)
              }.pickerStyle(.menu).foregroundColor(HQ_ACCENT)
            }
            HStack(spacing: 14) {
              Button("导出配置") { exportConfig() }.foregroundColor(HQ_ACCENT).font(.system(size: 13 * HQ_FS()))
              Button("导入配置") { importPending = true }.foregroundColor(HQ_ACCENT).font(.system(size: 13 * HQ_FS()))
              Button("槽位清理") {
                let n = HQSlotStore.cleanupOrphans(); reload()
                fillMsg = n > 0 ? "已清理 \(n) 项槽位残留记录" : "没有槽位残留"
              }.foregroundColor(HQ_ACCENT).font(.system(size: 13 * HQ_FS()))
              Button("检查更新") { Task { await checkUpdate() } }.foregroundColor(HQ_ACCENT).font(.system(size: 13 * HQ_FS()))
            }
            Text("只名字/邮箱/排序，不含登录与2FA密钥 · 当前总部 v\(HQ_VERSION)").foregroundColor(HQ_TEXT.opacity(0.5)).font(.system(size: 11 * HQ_FS()))
            if #unavailable(iOS 17.0) {
              Text("⚠️ 这台手机系统低于 iOS 17：槽位登录态无法隔离保存，每次进槽都要重新登录。升级系统或用官方 App 登录主号。")
                .foregroundColor(.red).font(.system(size: 13 * HQ_FS(), weight: .semibold))
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
              ForEach(displayed, id: \.self) { i in slotCard(i) }
            }
            if displayed.isEmpty { Text("没有匹配的槽位").foregroundColor(HQ_TEXT.opacity(0.6)) }
            Text("预置27人只是初始名单，可无限新增不封顶；长按改名/邮箱/绑2FA/置顶/排序/删除").foregroundColor(HQ_TEXT.opacity(0.5)).font(.system(size: 12 * HQ_FS()))
          }.padding(18)
        }.background(LinearGradient(colors: [HQ_BG1, HQ_BG2], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
      }
    }
    .onAppear {
      reload()
      // 额度页点姐妹卡直达对应槽位：已登录显主聊、未登录显登录页（槽位
      // WebView 打开 muse.ai 的既有行为），不经槽位列表再点一次
      if let target = HQSwitchTarget.pendingSlot {
        HQSwitchTarget.pendingSlot = nil
        if slotIds.contains(target) {
          current = target; attempted = []
          HQSlotStore.touch(target); lastUsed = HQSlotStore.lastUsed()
        }
      }
    }
    .onChange(of: sortMode) { UserDefaults.standard.set($0, forKey: "hq-slot-sort") }
    .task {
      // 头像/额度与总部六页签同源：先显 team.json 缓存（弱网也有头像），再后台刷新
      if let cached = HQAlignData.cached().0 {
        members = Dictionary(cached.members.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
      }
      let (cachedSpaces, _) = HQAlignData.cachedSpaces()
      avatarOverrides = Dictionary(cachedSpaces.values.compactMap { ov in
        (ov.member != nil && !(ov.avatarUrl ?? "").isEmpty) ? (ov.member!, ov.avatarUrl!) : nil
      }, uniquingKeysWith: { a, _ in a })
      let r = await HQAlignData.fetch()
      if let t = r.team {
        members = Dictionary(t.members.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
      }
      if let sp = r.spaces {
        avatarOverrides = Dictionary(sp.values.compactMap { ov in
          (ov.member != nil && !(ov.avatarUrl ?? "").isEmpty) ? (ov.member!, ov.avatarUrl!) : nil
        }, uniquingKeysWith: { a, _ in a })
      }
    }
    .overlay(alignment: .bottom) { HQDownloadProgressOverlay() }
    .alert("提示", isPresented: Binding(get: { !fillMsg.isEmpty }, set: { if !$0 { fillMsg = "" } })) { Button("好") { fillMsg = "" } } message: { Text(fillMsg) }
    .sheet(isPresented: $showChama, onDismiss: {
      // 查码页关后恢复切号页指针，防后续填码落到查码页
      HQCurrentWeb.restore(savedWeb ?? switchWeb, owner: savedOwner)
    }) { HQWebPage(product: HQProduct(id: "chama", name: "查码（复制验证码回填）", icon: "🔢", kind: "web", url: "https://c.vi.gs", note: "")) }
    .sheet(item: Binding(get: { binding.map { HQSlot(id: $0, name: names[$0] ?? "") } }, set: { binding = $0?.id })) { s in bindSheet(s.id) }
    .alert("槽位改名", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
      TextField("名字", text: $editText)
      Button("保存") { if let e = editing { saveName(e, editText) }; editing = nil }
      Button("取消", role: .cancel) { editing = nil }
    }
    .alert("编辑邮箱", isPresented: Binding(get: { emailEditing != nil }, set: { if !$0 { emailEditing = nil } })) {
      TextField("邮箱", text: $emailText).autocapitalization(.none)
      Button("保存") {
        if let e = emailEditing { emails[e] = emailText; HQSlotStore.setEmail(e, emailText.trimmingCharacters(in: .whitespaces)) }
        emailEditing = nil
      }
      Button("取消", role: .cancel) { emailEditing = nil }
    }
    .alert("重名提醒", isPresented: Binding(get: { dupPending != nil }, set: { if !$0 { dupPending = nil } })) {
      Button("仍保存") { if let p = dupPending { names[p.0] = p.1; HQSlotStore.setName(p.0, p.1) }; dupPending = nil }
      Button("取消", role: .cancel) { dupPending = nil }
    } message: { Text("已有同名槽位「\(dupPending?.1 ?? "")」，额度与邮箱匹配可能串。确定仍保存？") }
    .confirmationDialog("删除槽位「\(deleting.map { names[$0] ?? "" } ?? "")」？该槽登录数据、名字、邮箱、2FA绑定都会清掉，不能恢复。",
                        isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
      Button("删除并清数据", role: .destructive) { if let d = deleting { deleteSlot(d) }; deleting = nil }
      Button("取消", role: .cancel) { deleting = nil }
    }
    .alert("导入配置", isPresented: $importPending) {
      Button("从剪贴板读取并预览") { previewImport() }
      Button("取消", role: .cancel) {}
    } message: { Text("先把导出的配置文本复制到剪贴板。同名槽位更新邮箱/置顶，新名字新增槽位；不导入登录数据与2FA密钥。") }
    .alert("确认导入", isPresented: Binding(get: { importPreview != nil },
                                            set: { if !$0 { importPreview = nil; pendingImport = nil } })) {
      Button("确认导入") { applyImport() }
      Button("取消", role: .cancel) { importPreview = nil; pendingImport = nil }
    } message: { Text(importPreview ?? "") }
    .alert("打开白名单外链接？", isPresented: Binding(get: { externalURL != nil },
                                                     set: { if !$0 { externalURL = nil } })) {
      Button("用系统打开") {
        if let u = externalURL { UIApplication.shared.open(u) }
        externalURL = nil
      }
      Button("取消", role: .cancel) { externalURL = nil }
    } message: {
      Text("这个链接不在切号白名单内：\(externalURL?.host ?? externalURL?.absoluteString ?? "")。确认是你要点开的再继续。")
    }
    .alert("手动填额度", isPresented: Binding(get: { quotaEditing != nil },
                                              set: { if !$0 { quotaEditing = nil } })) {
      TextField("剩余百分比 0-100（留空清除手动值）", text: $quotaText)
        .keyboardType(.decimalPad)
      Button("保存") {
        if let e = quotaEditing {
          let t = quotaText.trimmingCharacters(in: .whitespaces)
          if t.isEmpty { HQSlotStore.setManualQuota(e, nil); fillMsg = "已清除手动额度" }
          else if let v = Double(t), v >= 0, v <= 100 {
            HQSlotStore.setManualQuota(e, v); fillMsg = "手动额度已保存（标注手动+时间）"
          } else { fillMsg = "额度填 0-100 的数字" }
        }
        quotaEditing = nil
      }
      Button("取消", role: .cancel) { quotaEditing = nil }
    }
    .sheet(item: Binding(get: { memberBinding.map { HQSlot(id: $0, name: names[$0] ?? "") } },
                         set: { memberBinding = $0?.id })) { sl in memberBindSheet(sl.id) }
  }
  func slotCard(_ i: Int) -> some View {
    Button {
      current = i; attempted = []
      HQSlotStore.touch(i); lastUsed = HQSlotStore.lastUsed()
    } label: {
      VStack(spacing: 6) {
        // 姐妹 Muse 头像：team.json members[].avatar（与额度页同源同映射），
        // HQAvatarView 内含 NSCache 缓存+144px 降采样，失败/无图名字首字占位
        ZStack(alignment: .topTrailing) {
          // 重名槽位不显头像/额度（映射不唯一，宁可首字占位也不串头像）
          HQAvatarView(name: names[i] ?? "账号", urlString: effMember(i).flatMap { avatarOverrides[$0.name] ?? $0.avatar }, size: 46)
          if pinned.contains(i) { Text("📌").font(.system(size: 13 * HQ_FS())).offset(x: 6, y: -4) }
        }
        Text(names[i] ?? "账号").font(.system(size: 14 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT).lineLimit(1)
        if let eq = effQuota(i) {
          Text(String(format: "剩 %.0f%%", eq.0)).font(.system(size: 12 * HQ_FS(), weight: .bold))
            .foregroundColor(eq.0 <= HQQuotaLevel.critical ? .red
                             : (eq.0 <= HQQuotaLevel.low ? .orange : HQ_ACCENT))
          if let r = effMember(i)?.reset_at {
            Text("重置 " + String(r.prefix(16))).font(.system(size: 10 * HQ_FS()))
              .foregroundColor(HQ_TEXT.opacity(0.6)).lineLimit(1)
          } else if eq.1 != "team.json" {
            Text(eq.1).font(.system(size: 10 * HQ_FS())).foregroundColor(.orange).lineLimit(1)
          }
        } else if !members.isEmpty {
          Text("⚠️额度未匹配").font(.system(size: 10 * HQ_FS(), weight: .bold)).foregroundColor(.orange)
        }
        if !HQSlotStore.totpId(i).isEmpty {
          Text("🔐已绑2FA").font(.system(size: 10 * HQ_FS())).foregroundColor(HQ_ACCENT)
        }
        let health = UserDefaults.standard.string(forKey: "hq-slot-health-\(i)") ?? ""
        let healthAt = UserDefaults.standard.double(forKey: "hq-slot-health-at-\(i)")
        let healthStale = healthAt > 0 && Date().timeIntervalSince1970 - healthAt > 86400
        if health == "out" {
          Text("🔴已掉登录，点进重新登").font(.system(size: 10 * HQ_FS(), weight: .bold)).foregroundColor(.red)
        } else if health == "in" && healthStale {
          Text("🟠登录态超24小时未自检").font(.system(size: 10 * HQ_FS(), weight: .bold)).foregroundColor(.orange)
        } else if health == "in" {
          Text("✅登录态正常").font(.system(size: 10 * HQ_FS())).foregroundColor(.green)
        }
        if let l = lastLabel(i) {
          Text(l).font(.system(size: 10 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.55))
        }
      }.frame(maxWidth: .infinity).padding(.vertical, 16)
      .background(HQ_CARD)
      .overlay(RoundedRectangle(cornerRadius: 16).stroke(HQ_GOLD.opacity(0.35), lineWidth: 1)).cornerRadius(16)
    }
    .contextMenu {
      Button(pinned.contains(i) ? "取消置顶" : "置顶") { togglePin(i) }
      Button("改名") { editing = i; editText = names[i] ?? "" }
      Button("编辑邮箱") { emailEditing = i; emailText = emails[i] ?? "" }
      Button("绑定2FA") { binding = i }
      Button("绑定成员（额度/头像）") { memberBinding = i }
      Button("手动填额度") {
        quotaEditing = i
        quotaText = HQSlotStore.manualQuota(i).map { String(format: "%.0f", $0.0) } ?? ""
      }
      Button("上移") { move(i, -1) }
      Button("下移") { move(i, 1) }
      Button("删除槽位", role: .destructive) { deleting = i }
    }
  }
  func bindSheet(_ slot: Int) -> some View {
    let items = HQSlotStore.totpItems()
    return NavigationView {
      List {
        Section("给「\(names[slot] ?? "")」绑定密匣2FA条目（只绑条目，密钥仍存钥匙串）") {
          if items.isEmpty { Text("密匣里还没有2FA条目，先到密匣添加名称和密钥，再回来绑定。") }
          ForEach(items) { it in
            Button {
              HQSlotStore.setTotpId(slot, it.id); binding = nil
              DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { fillMsg = "已绑定「\(it.name)」，登录到验证码页会自动预填（填前 Face ID）" }
            } label: {
              HStack { Text(it.name).foregroundColor(.primary); Spacer(); if HQSlotStore.totpId(slot) == it.id { Text("已绑").foregroundColor(HQ_ACCENT) } }
            }
          }
          if !HQSlotStore.totpId(slot).isEmpty {
            Button("解除绑定", role: .destructive) { HQSlotStore.setTotpId(slot, ""); binding = nil }
          }
        }
      }
      .navigationTitle("绑定2FA")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { binding = nil } } }
    }
  }
  func memberBindSheet(_ slot: Int) -> some View {
    NavigationView {
      List {
        Section("给「\(names[slot] ?? "")」绑定成员（额度/头像按成员取，槽位改名不断匹配）") {
          if members.isEmpty { Text("成员数据还没拉到，下拉刷新后再绑。") }
          ForEach(members.values.sorted { $0.name < $1.name }) { m in
            Button {
              HQSlotStore.setMember(slot, m.name); memberBinding = nil
              fillMsg = "已绑定成员「\(m.name)」"
            } label: {
              HStack {
                Text(m.name).foregroundColor(.primary)
                Spacer()
                if HQSlotStore.member(slot) == m.name { Text("已绑").foregroundColor(HQ_ACCENT) }
              }
            }
          }
          if !HQSlotStore.member(slot).isEmpty {
            Button("解除绑定（回退同名匹配）", role: .destructive) {
              HQSlotStore.setMember(slot, ""); memberBinding = nil
            }
          }
        }
      }
      .navigationTitle("绑定成员")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { memberBinding = nil } } }
    }
  }
  func checkUpdate() async {
    do {
      let info = try await HQUpdate.fetch()
      fillMsg = HQUpdate.isNewer(info)
        ? "有新版 v\(info.version)，到设置页更新中心安装（App 内不能自装）"
        : "已是最新版 v" + HQ_VERSION
    } catch {
      fillMsg = "检查更新失败：网络不通或清单校验不合格，稍后再试"
    }
  }
  func reload() {
    _ = HQSlotStore.cleanupOrphans()
    slotIds = HQSlotStore.ids()
    names = Dictionary(uniqueKeysWithValues: slotIds.map { ($0, HQSlotStore.name($0)) })
    emails = Dictionary(uniqueKeysWithValues: slotIds.map { ($0, HQSlotStore.email($0)) })
    pinned = HQSlotStore.pinned()
    lastUsed = HQSlotStore.lastUsed()
    sortMode = UserDefaults.standard.integer(forKey: "hq-slot-sort")
  }
  func addSlot() {
    let n = HQSlotStore.addId()
    let base = "账号"
    var name = "\(base)\(slotIds.count + 1)"
    var k = slotIds.count + 1
    while names.values.contains(name) { k += 1; name = "\(base)\(k)" }
    HQSlotStore.setName(n, name)
    slotIds.append(n); names[n] = name; emails[n] = ""
  }
  func saveName(_ slot: Int, _ raw: String) {
    let n = raw.trimmingCharacters(in: .whitespaces)
    guard !n.isEmpty else { return }
    if names.contains(where: { $0.key != slot && $0.value == n }) { dupPending = (slot, n); return }
    names[slot] = n; HQSlotStore.setName(slot, n)
  }
  func togglePin(_ i: Int) {
    if pinned.contains(i) { pinned.removeAll { $0 == i } } else { pinned.append(i) }
    HQSlotStore.savePinned(pinned)
  }
  func move(_ i: Int, _ delta: Int) {
    guard sortMode == 0 else { fillMsg = "当前不是手动排序，先切到「手动」再上移/下移"; return }
    guard let idx = slotIds.firstIndex(of: i) else { return }
    let j = idx + delta
    guard j >= 0 && j < slotIds.count else { return }
    slotIds.swapAt(idx, j)
    HQSlotStore.saveIds(slotIds)
  }
  func deleteSlot(_ i: Int) {
    fillMsg = "正在清槽位数据…"
    HQSlotStore.wipe(i) { ok in
      DispatchQueue.main.async {
        slotIds.removeAll { $0 == i }; names[i] = nil; emails[i] = nil
        pinned = HQSlotStore.pinned(); lastUsed = HQSlotStore.lastUsed()
        fillMsg = ok ? "槽位已删除，网页数据与记录清干净" : "槽位已删，但回读校验有残留，点「槽位清理」再清一次"
      }
    }
  }
  func exportConfig() {
    let slots: [[String: Any]] = slotIds.map { ["name": names[$0] ?? "", "email": emails[$0] ?? "", "pinned": pinned.contains($0)] }
    let obj: [String: Any] = ["app": "daminghq-switch", "slots": slots]
    if let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]),
       let s = String(data: d, encoding: .utf8) {
      HQSecurity.copyAutoClear(s)  // 含邮箱，60 秒自动清剪贴板
      fillMsg = "配置已复制到剪贴板（60秒后自动清）（\(slots.count)个槽位，只名字/邮箱/排序/置顶，不含登录与2FA密钥）"
    }
  }
  func previewImport() {
    guard let raw = UIPasteboard.general.string, raw.count <= 200_000,
          let d = raw.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
          (obj["app"] as? String) == "daminghq-switch",
          let slots = obj["slots"] as? [[String: Any]], slots.count <= 200 else {
      fillMsg = "剪贴板里没有总部切号配置（或过大/超200槽），先在导出设备点「导出配置」复制"; return
    }
    var valid: [[String: Any]] = []
    var seenNames = Set<String>()
    for sl in slots {
      guard let rawName = sl["name"] as? String else { continue }
      let name = rawName.trimmingCharacters(in: .whitespaces)
      let email = (sl["email"] as? String ?? "").trimmingCharacters(in: .whitespaces)
      guard !name.isEmpty, name.count <= 30, !seenNames.contains(name),
            email.count <= 120, email.isEmpty || email.contains("@") else { continue }
      seenNames.insert(name); valid.append(sl)
    }
    guard !valid.isEmpty else { fillMsg = "配置里没有合格槽位（名字/邮箱校验未过）"; return }
    let existing = valid.filter { names.values.contains(($0["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)) }.count
    pendingImport = valid
    importPreview = "将导入 \(valid.count) 个槽位：新增 \(valid.count - existing) 个、更新同名 \(existing) 个。不导入登录数据与2FA密钥。"
  }
  func applyImport() {
    guard let slots = pendingImport else { return }
    pendingImport = nil; importPreview = nil
    var added = 0, updated = 0
    for sl in slots {
      let name = (sl["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
      let email = (sl["email"] as? String ?? "").trimmingCharacters(in: .whitespaces)
      let pin = sl["pinned"] as? Bool ?? false
      if let exist = names.first(where: { $0.value == name })?.key {
        if !email.isEmpty { emails[exist] = email; HQSlotStore.setEmail(exist, email) }
        if pin && !pinned.contains(exist) { pinned.append(exist) }
        updated += 1
      } else {
        let n = HQSlotStore.addId()
        HQSlotStore.setName(n, name); HQSlotStore.setEmail(n, email)
        slotIds.append(n); names[n] = name; emails[n] = email
        if pin { pinned.append(n) }
        added += 1
      }
    }
    HQSlotStore.savePinned(pinned)
    fillMsg = "导入完成：新增\(added)个、更新\(updated)个槽位（登录数据与2FA需各自重新登/绑）"
  }
  // 绑定条目优先，其次按槽位名/邮箱与密匣条目名自动匹配
  func boundTOTP(_ slot: Int) -> HQTOTPItem? {
    let items = HQSlotStore.totpItems()
    let bid = HQSlotStore.totpId(slot)
    if !bid.isEmpty, let it = items.first(where: { $0.id == bid }) { return it }
    let name = names[slot] ?? ""; let email = emails[slot] ?? ""
    return items.first { $0.name == name || (!email.isEmpty && $0.name == email) }
  }
  func slotEmail(_ slot: Int) -> String {
    let e = (emails[slot] ?? "").trimmingCharacters(in: .whitespaces)
    if !e.isEmpty { return e }
    return effMember(slot)?.email ?? ""
  }
  func checkHealth(slot: Int, announce: Bool = false) async {
    let web = switchWeb
    try? await Task.sleep(nanoseconds: 600_000_000)
    guard current == slot, switchWeb === web else { return }  // 已换号不把健康态记到旧槽
    let h = await HQCurrentWeb.health(target: web)
    if !h.isEmpty {
      UserDefaults.standard.set(h, forKey: "hq-slot-health-\(slot)")
      UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "hq-slot-health-at-\(slot)")
      if announce {
        fillMsg = h == "in" ? "✅ 登录态自检正常" : "🔴 登录态自检：已掉登录，请在页面重新登录"
      }
    } else if announce {
      fillMsg = "自检没读到页面状态，等页面加载完再点自检"
    }
  }
  func autoFill(slot: Int, url: URL?) async {
    guard current == slot else { return }
    let web = switchWeb
    let key = "\(slot)|\(url?.absoluteString ?? "")"
    guard !attempted.contains(key) else { return }
    // 等页面渲染出验证码框
    try? await Task.sleep(nanoseconds: 800_000_000)
    guard current == slot, switchWeb === web else { return }  // 等待期间换号不串填
    let kind = await HQCurrentWeb.probeCode(target: web)
    guard kind != "none", current == slot, switchWeb === web else { return }
    attempted.insert(key)
    if kind == "totp" { await fillTOTP(manual: false) } else { await fillEmailCode(manual: false) }
  }
  func fillTOTP(manual: Bool) async {
    guard let c = current else { return }
    let web = switchWeb
    guard let it = boundTOTP(c) else {
      if manual { fillMsg = "这个槽位还没绑2FA：回槽位列表长按「绑定2FA」选密匣条目（没有条目先到密匣添加）" }
      return
    }
    guard await HQFaceAuth.auth("预填「\(names[c] ?? "")」2FA验证码") else {
      if manual { fillMsg = "Face ID 未通过，没填2FA" }
      return
    }
    let code = HQTOTP.code(it.secret)
    guard code.count == 6, code.allSatisfy({ $0.isNumber }) else { fillMsg = "密匣条目「\(it.name)」密钥不对，填不了"; return }
    // Face ID 期间换了号：绝不把这个槽的码填进别的槽（防串号）
    guard current == c, switchWeb === web else { if manual { fillMsg = "已换号，没填码" }; return }
    let ok = await HQCurrentWeb.fill(code, target: web)
    fillMsg = ok ? "2FA动态码已预填（未进剪贴板）" : "页面上没识别到验证码框，点进输入框后再点「填2FA」"
  }
  func pasteFill() {
    let raw = UIPasteboard.general.string ?? ""
    if let m = raw.range(of: "[0-9]{6}", options: .regularExpression) {
      let code = String(raw[m])
      Task { let ok = await HQCurrentWeb.fill(code, target: switchWeb); fillMsg = ok ? "已把剪贴板验证码填入页面" : "页面上没识别到验证码框" }
    } else { fillMsg = "剪贴板里没有6位验证码" }
  }
  func openChama() {
    savedWeb = switchWeb; savedOwner = HQCurrentWeb.owner
    fillMsg = ""
    showChama = true
  }
  func fillEmailCode(manual: Bool) async {
    guard let c = current else { return }
    let web = switchWeb
    let email = slotEmail(c)
    guard !email.isEmpty else {
      if manual { fillMsg = "这个槽位没填邮箱：回槽位列表长按「编辑邮箱」，或把槽位改名成姐妹名自动匹配" } // 只弹 alert，不与查码 sheet 同 tick
      return
    }
    guard await HQFaceAuth.auth("预填「\(names[c] ?? "")」邮箱验证码") else {
      if manual { fillMsg = "Face ID 未通过，没填邮箱码" }
      return
    }
    guard let u = URL(string: "https://c.vi.gs/api/code?email=" + email.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!),
          let (data, _) = try? await URLSession.shared.data(from: u),
          let text = String(data: data, encoding: .utf8),
          let m = text.range(of: "[0-9]{4,8}", options: .regularExpression) else {
      if manual { openChama() } // 只开查码 sheet，不与 alert 同 tick（原 fillMsg+showChama 双呈现必丢一个）
      return
    }
    guard current == c, switchWeb === web else { if manual { fillMsg = "已换号，没填码" }; return }
    let ok = await HQCurrentWeb.fill(String(text[m]), target: web)
    if ok { fillMsg = "邮箱验证码已预填（未进剪贴板）" }
    else if manual { fillMsg = "页面上没识别到验证码框，点进输入框后再点「填邮箱码」" }
  }
}


// 自定义空间：填链接+选logo，存本机，App内嵌打开
struct HQCustomSpace: Codable, Identifiable { var id: String; var name: String; var url: String; var logoB64: String? }
enum HQCustomStore {
  static func load() -> [HQCustomSpace] {
    guard let d = UserDefaults.standard.data(forKey: "hq-custom-spaces"),
          let v = try? JSONDecoder().decode([HQCustomSpace].self, from: d) else { return [] }
    return v
  }
  static func save(_ v: [HQCustomSpace]) {
    if let d = try? JSONEncoder().encode(v) { UserDefaults.standard.set(d, forKey: "hq-custom-spaces") }
  }
}
struct HQCustomSpaces: View {
  @State private var items: [HQCustomSpace] = HQCustomStore.load()
  @State private var open: HQProduct?
  @State private var editing: HQCustomSpace?
  @State private var showForm = false
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("自定义空间").font(.system(size: 20 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
        Spacer()
        Button("＋ 添加") { editing = HQCustomSpace(id: UUID().uuidString, name: "", url: "https://", logoB64: nil); showForm = true }
          .foregroundColor(HQ_ACCENT).font(.system(size: 15 * HQ_FS(), weight: .semibold))
      }
      if items.isEmpty { Text("还没有自定义空间，点添加填链接和 logo").foregroundColor(HQ_TEXT.opacity(0.55)).font(.system(size: 13 * HQ_FS())) }
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
        ForEach(items) { it in
          Button { open = HQProduct(id: it.id, name: it.name, icon: "🌐", kind: "web", url: it.url, note: "") } label: {
            VStack(spacing: 6) {
              if let b = it.logoB64, let d = Data(base64Encoded: b), let img = UIImage(data: d) {
                Image(uiImage: img).resizable().scaledToFit().frame(width: 44, height: 44).cornerRadius(10)
              } else { Text("🌐").font(.system(size: 26 * HQ_FS())).frame(height: 44) }
              Text(it.name).font(.system(size: 13 * HQ_FS(), weight: .semibold)).foregroundColor(HQ_TEXT).lineLimit(1)
            }.frame(maxWidth: .infinity).padding(.vertical, 12).background(HQ_CARD).cornerRadius(16)
          }
          .contextMenu {
            Button("复制链接") { UIPasteboard.general.string = it.url }
            Button("编辑") { editing = it; showForm = true }
            Button("删除", role: .destructive) { items.removeAll { $0.id == it.id }; HQCustomStore.save(items) }
          }
        }
      }
      Text("长按自定义空间可复制链接/编辑/删除").foregroundColor(HQ_TEXT.opacity(0.45)).font(.system(size: 12 * HQ_FS()))
    }
    .fullScreenCover(item: $open) { p in HQWebPage(product: p) }
    .sheet(isPresented: $showForm) {
      if let e = editing { HQCustomForm(space: e) { saved in
        if let i = items.firstIndex(where: { $0.id == saved.id }) { items[i] = saved } else { items.append(saved) }
        HQCustomStore.save(items); showForm = false
      } }
    }
  }
}
struct HQCustomForm: View {
  @State var space: HQCustomSpace
  var onSave: (HQCustomSpace) -> Void
  @Environment(\.dismiss) var dismiss
  @State private var picked: PhotosPickerItem?
  var body: some View {
    NavigationView {
      Form {
        TextField("空间名字", text: $space.name)
        TextField("链接 https://", text: $space.url).keyboardType(.URL).autocapitalization(.none)
        PhotosPicker(selection: $picked, matching: .images) { Text("选择 logo 图片") }
        if let b = space.logoB64, let d = Data(base64Encoded: b), let img = UIImage(data: d) {
          Image(uiImage: img).resizable().scaledToFit().frame(height: 80)
        }
      }
      .navigationTitle("自定义空间")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") {
            space.name = space.name.trimmingCharacters(in: .whitespaces)
            space.url = space.url.trimmingCharacters(in: .whitespaces)
            if space.url.hasPrefix("http://") { space.url = "https://" + space.url.dropFirst(7) }
            else if !space.url.hasPrefix("https://") { space.url = "https://" + space.url }
            onSave(space)
          }.disabled(space.name.trimmingCharacters(in: .whitespaces).isEmpty || space.url.count < 8)
        }
      }
      .onChange(of: picked) { item in
        Task {
          if let data = try? await item?.loadTransferable(type: Data.self),
             let img = UIImage(data: data) {
            let small = img.resizedHQ(max: 256)
            space.logoB64 = small.pngData()?.base64EncodedString()
          }
        }
      }
    }
  }
}
extension UIImage {
  func resizedHQ(max limit: CGFloat) -> UIImage {
    let s = min(1, limit / Swift.max(size.width, size.height))
    if s >= 1 { return self }
    let ns = CGSize(width: size.width * s, height: size.height * s)
    return UIGraphicsImageRenderer(size: ns).image { _ in draw(in: CGRect(origin: .zero, size: ns)) }
  }
}


// 代码仓：独立 WKWebsiteDataStore 隔离 GitHub 登录态，不串切号环境，令牌不硬编码。
// 旧版没挂任何导航代理：白名单外链接不确认、附件/blob 下载点了没反应、
// 页面可自动开窗——现与总部网页共用同一 Coord（白名单确认+扩展名下载路由）。
struct HQRepoWeb: UIViewRepresentable {
  let url: URL
  var onExternal: ((URL) -> Void)? = nil
  var onNotice: ((String) -> Void)? = nil
  var onWebView: ((WKWebView) -> Void)? = nil
  func makeCoordinator() -> HQWebView.Coord { HQWebView.Coord() }
  func makeUIView(context: Context) -> WKWebView {
    let cfg = WKWebViewConfiguration()
    cfg.preferences.javaScriptCanOpenWindowsAutomatically = false
    cfg.userContentController.addUserScript(WKUserScript(
      source: HQDownloadBridge.script, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
    cfg.userContentController.add(context.coordinator, name: "hqDownload")
    // 固定独立 UUID，不占切号槽位号（槽位增到 900 也不会与代码仓串登录态）
    if #available(iOS 17.0, *) {
      cfg.websiteDataStore = WKWebsiteDataStore(
        forIdentifier: UUID(uuidString: "D17E5A90-4C2B-4E8A-9F01-DA1111000001") ?? UUID())
    }
    let w = WKWebView(frame: .zero, configuration: cfg)
    context.coordinator.webView = w
    context.coordinator.onExternal = onExternal
    context.coordinator.onNotice = onNotice
    w.navigationDelegate = context.coordinator
    w.uiDelegate = context.coordinator
    HQCurrentWeb.claim(w, owner: "repo")
    DispatchQueue.main.async { onWebView?(w) }
    w.load(URLRequest(url: url)); return w
  }
  func updateUIView(_ w: WKWebView, context: Context) {
    context.coordinator.webView = w
    context.coordinator.onExternal = onExternal
    context.coordinator.onNotice = onNotice
  }
  static func dismantleUIView(_ w: WKWebView, coordinator: HQWebView.Coord) {
    HQCurrentWeb.release(w)
  }
}
struct HQRepoPage: View {
  let product: HQProduct
  @Environment(\.dismiss) var dismiss
  @State private var externalURL: URL? = nil
  @State private var notice = ""
  @State private var webView: WKWebView? = nil
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("‹ 总部") { dismiss() }.foregroundColor(HQ_ACCENT).font(.system(size: 16 * HQ_FS(), weight: .semibold))
        Spacer(); Text(product.name).foregroundColor(HQ_TEXT).font(.system(size: 17 * HQ_FS(), weight: .bold)); Spacer()
        Text("GitHub").foregroundColor(HQ_TEXT.opacity(0.6)).font(.system(size: 13 * HQ_FS()))
      }.padding(.horizontal, 16).padding(.vertical, 12).background(HQ_BG1)
      if let u = URL(string: product.url) {
        HQRepoWeb(url: u, onExternal: { externalURL = $0 },
                  onNotice: { notice = $0 }, onWebView: { webView = $0 })
      }
    }
    .overlay(alignment: .bottom) { HQDownloadProgressOverlay() }
    .alert("提示", isPresented: Binding(get: { !notice.isEmpty },
                                        set: { if !$0 { notice = "" } })) {
      Button("好") { notice = "" }
    } message: { Text(notice) }
    .alert("打开白名单外链接？", isPresented: Binding(get: { externalURL != nil },
                                                     set: { if !$0 { externalURL = nil } })) {
      Button("在总部内打开") {
        if let u = externalURL { webView?.load(URLRequest(url: u)) }
        externalURL = nil
      }
      Button("用系统打开") {
        if let u = externalURL { UIApplication.shared.open(u) }
        externalURL = nil
      }
      Button("取消", role: .cancel) { externalURL = nil }
    } message: {
      Text("这个链接不在总部白名单内：\(externalURL?.host ?? externalURL?.absoluteString ?? "")。确认是你要点开的再继续，防钓鱼。")
    }
  }
}


struct HQSignCard: View {
  @State private var install: Date = {
    if let d = UserDefaults.standard.object(forKey: "hq-install-date") as? Date { return d }
    let now = Date(); UserDefaults.standard.set(now, forKey: "hq-install-date"); return now
  }()
  var body: some View {
    let days = 7 - (Calendar.current.dateComponents([.day], from: install, to: Date()).day ?? 0)
    return HStack {
      Text("✍️ 签名续签").foregroundColor(HQ_TEXT).font(.system(size: 15 * HQ_FS(), weight: .semibold))
      Spacer()
      Text(days > 0 ? "约剩 \(days) 天（不能自装，SideStore/借电脑续签）" : "已到期，SideStore/借电脑重签")
        .foregroundColor(days <= 1 ? .red : HQ_GOLD).font(.system(size: 13 * HQ_FS()))
      Button("已续签") {
        install = Date()
        UserDefaults.standard.set(install, forKey: "hq-install-date")
      }.foregroundColor(HQ_ACCENT).font(.system(size: 13 * HQ_FS()))
    }.padding(14).background(HQ_CARD).cornerRadius(14)
  }
}

enum HQNotify {
  static func request() {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
      guard ok else { return }
      let c = UNMutableNotificationContent()
      c.title = "大明总部签名快到期"; c.body = "借电脑用 Sideloadly 续签这一个 App"
      let install = UserDefaults.standard.object(forKey: "hq-install-date") as? Date ?? Date()
      let fire = install.addingTimeInterval(6 * 24 * 3600)
      let secs = max(60, fire.timeIntervalSinceNow)
      let trig = UNTimeIntervalNotificationTrigger(timeInterval: secs, repeats: false)
      UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["hq-sign"])
      UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "hq-sign", content: c, trigger: trig))
    }
  }
}
enum HQCalc {
  static func eval(_ input: String) -> String {
    let t = input.replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/").replacingOccurrences(of: " ", with: "")
    var i = t.startIndex
    func peek() -> Character? { i < t.endIndex ? t[i] : nil }
    func adv() { if i < t.endIndex { i = t.index(after: i) } }
    func parseExpr() -> Double? {
      guard var v = parseTerm() else { return nil }
      while let c = peek(), c == "+" || c == "-" { adv(); guard let r = parseTerm() else { return nil }; v = c == "+" ? v + r : v - r }
      return v
    }
    func parseTerm() -> Double? {
      guard var v = parseFactor() else { return nil }
      while let c = peek(), c == "*" || c == "/" { adv(); guard let r = parseFactor(), !(c == "/" && r == 0) else { return nil }; v = c == "*" ? v * r : v / r }
      return v
    }
    func parseFactor() -> Double? {
      if peek() == "(" { adv(); guard let v = parseExpr(), peek() == ")" else { return nil }; adv(); return v }
      if peek() == "-" { adv(); return parseFactor().map { -$0 } }
      var num = ""
      while let c = peek(), c.isNumber || c == "." { num.append(c); adv() }
      return Double(num)
    }
    guard let v = parseExpr(), i == t.endIndex, v.isFinite else { return "算式不对" }
    return (v == v.rounded() && abs(v) < 9e15) ? String(Int(v)) : String(format: "%.6g", v)
  }
}
struct HQToolsPage: View {
  @Environment(\.dismiss) var dismiss
  @State private var expr = ""; @State private var result = ""
  @State private var jin = ""; @State private var ts = ""
  var body: some View {
    VStack(spacing: 0) {
      HStack { Button("‹ 总部") { dismiss() }.foregroundColor(HQ_ACCENT); Spacer(); Text("大明工具箱").foregroundColor(HQ_TEXT).font(.system(size: 17 * HQ_FS(), weight: .bold)); Spacer(); Text("原生").foregroundColor(HQ_TEXT.opacity(0.6)) }
        .padding(16).background(HQ_BG1)
      Form {
        Section("计算器（支持 + - * / 括号）") {
          TextField("如 (12+8)*3", text: $expr).keyboardType(.numbersAndPunctuation)
          Button("计算") { result = HQCalc.eval(expr) }
          if !result.isEmpty { Text("= " + result).font(.system(size: 18 * HQ_FS(), weight: .bold)) }
        }
        Section("斤 / 公斤 / 磅") {
          TextField("斤", text: $jin).keyboardType(.decimalPad)
          if let j = Double(jin) { Text(String(format: "%.2f 公斤 · %.2f 磅", j/2, j/2*2.20462)) }
        }
        Section("时间戳") {
          Text("现在：\(Int(Date().timeIntervalSince1970))")
          TextField("时间戳转日期", text: $ts).keyboardType(.numberPad)
          if let t = Double(ts) { Text(Date(timeIntervalSince1970: t).formatted()) }
        }
      }
    }
  }
}
struct HQRecord: Codable, Identifiable { var id: String; var kind: String; var value: String; var at: String }
struct HQRecordsPage: View {
  @Environment(\.dismiss) var dismiss
  @State private var items: [HQRecord] = {
    guard let d = UserDefaults.standard.data(forKey: "hq-records"), let v = try? JSONDecoder().decode([HQRecord].self, from: d) else { return [] }; return v
  }()
  @State private var kind = "体重"; @State private var value = ""
  @AppStorage("hq-hide-amount") private var hideAmount = true
  var body: some View {
    VStack(spacing: 0) {
      HStack { Button("‹ 总部") { dismiss() }.foregroundColor(HQ_ACCENT); Spacer(); Text("生活记录").foregroundColor(HQ_TEXT).font(.system(size: 17 * HQ_FS(), weight: .bold)); Spacer(); Text("本地").foregroundColor(HQ_TEXT.opacity(0.6)) }
        .padding(16).background(HQ_BG1)
      Form {
        Section("新增记录（存本机，云同步待接安卓后台）") {
          Picker("类型", selection: $kind) { ForEach(["体重","血压","跳绳","卖烟","工资","其他"], id: \.self) { Text($0) } }
          TextField("数值/备注", text: $value)
          Button("保存") {
            guard !value.isEmpty else { return }
            items.insert(HQRecord(id: UUID().uuidString, kind: kind, value: value, at: Date().formatted()), at: 0); value = ""; save()
          }
        }
        Section("记录") {
        Toggle("金额默认隐藏（点开才看）", isOn: $hideAmount)
          if items.isEmpty { Text("还没有记录") }
          ForEach(items) { r in VStack(alignment: .leading) { Text(r.kind + "：" + (hideAmount ? "•••" : r.value)); Text(r.at).font(.caption).foregroundColor(.gray) } }
            .onDelete { items.remove(atOffsets: $0); save() }
        }
      }
    }
  }
  func save() { if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: "hq-records") } }
}
@main struct DamingHQApp: App {
  @UIApplicationDelegateAdaptor(HQAppDelegate.self) var appDelegate  // 方向锁：默认竖屏，影音播放页横屏全屏
  init() {
    // 首帧只留通知代理；降雨/Spotlight/任务预置移出启动路径，首页出现后异步做
    UNUserNotificationCenter.current().delegate = HQNotificationDelegate.shared
  }
  @State private var bootDone = false
  @State private var autoTried = false
  @State private var unlocking = false
  @State private var lockMsg = ""
  func bootDeferred() {
    guard !bootDone else { return }; bootDone = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
      HQRainNotify.ensureScheduled()
      HQWebPool.prewarm()
      DispatchQueue.global(qos: .utility).async {
        HQTempCleanup.cleanupExpired()  // 启动清 >24 小时旧导出临时文件
        HQSpotlight.indexAll()
        _ = HQTaskStore.pending()
      }
    }
  }
  func tryUnlock() {
    guard !unlocking else { return }  // 自动触发+点按钮不叠两次验证
    unlocking = true
    // fail-closed：验证不可用/没通过绝不放行（照邮箱 HQMailBiometric 口径），
    // 明确提示 + 留重试按钮；deviceOwnerAuthentication 含设备密码兜底，
    // 不可用通常是没设设备密码/Face ID 未开启
    let ctx = LAContext(); var err: NSError?
    guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
      unlocking = false
      lockMsg = "这台手机的 Face ID / 设备密码验证不可用，未放行。请先在系统设置里开启 Face ID 或设备密码，再点下面重试。"
      return
    }
    ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "大明总部解锁") { ok, _ in
      DispatchQueue.main.async {
        unlocking = false
        if ok { unlocked = true; everUnlocked = true; lockMsg = "" }
        else { lockMsg = "验证没通过，未解锁。点下面按钮重试。" }
      }
    }
  }
  @State private var unlocked = !UserDefaults.standard.bool(forKey: "hq-faceid-lock")
  // 首次解锁后主页保活：退后台重锁只是盖锁层，解锁后回到原页面不丢状态
  @State private var everUnlocked = !UserDefaults.standard.bool(forKey: "hq-faceid-lock")
  @Environment(\.scenePhase) private var scenePhase
  var body: some Scene { WindowGroup {
    ZStack {
      if everUnlocked { HQHome().onAppear { bootDeferred() } }
      if !unlocked {
      ZStack {
        HQLaunchBackground()
        VStack(spacing: 18) {
          Spacer()
          Text("大明总部").font(.system(size: 34, weight: .bold)).foregroundColor(.white)
            .shadow(color: .black.opacity(0.5), radius: 6, y: 2)
          Button { tryUnlock() } label: {
            Text(lockMsg.isEmpty ? "Face ID 解锁" : "重试解锁").font(.system(size: 17, weight: .semibold)).foregroundColor(.white)
              .padding(.horizontal, 28).padding(.vertical, 12)
              .background(HQ_NAVY.opacity(0.85)).cornerRadius(24)
              .overlay(RoundedRectangle(cornerRadius: 24).stroke(HQ_GOLD.opacity(0.8), lineWidth: 1))
          }
          if !lockMsg.isEmpty {
            Text(lockMsg).font(.system(size: 14)).foregroundColor(.white)
              .multilineTextAlignment(.center).padding(.horizontal, 32)
              .padding(12).background(Color.black.opacity(0.45)).cornerRadius(12)
          }
          Spacer().frame(height: 70)
        }
      }
      .onAppear { if !autoTried { autoTried = true; tryUnlock() } }
      }
      if scenePhase != .active {
        // 切后台模糊：防多任务预览泄露
        Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
        Text("大明总部").font(.system(size: 22, weight: .bold))
      }
    }
    .onChange(of: scenePhase) { phase in
      // 开了 Face ID 锁：退到后台就重新上锁，回前台自动验证（fail-closed 不变）
      if phase == .background, UserDefaults.standard.bool(forKey: "hq-faceid-lock") {
        unlocked = false; autoTried = false
      }
    }
  } }
}

// ===== 统一账号 + 通行密钥 + 原生模块（v1.8） =====
import AuthenticationServices
import CommonCrypto
import Security

enum HQKeychain {
  @discardableResult
  static func set(_ key: String, _ value: String) -> Bool {
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "daminghq", kSecAttrAccount as String: key]
    SecItemDelete(q as CFDictionary)
    var add = q; add[kSecValueData as String] = Data(value.utf8)
    add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
  }
  static func delete(_ key: String) {
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "daminghq", kSecAttrAccount as String: key]
    SecItemDelete(q as CFDictionary)
  }
  static func get(_ key: String) -> String {
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "daminghq", kSecAttrAccount as String: key,
                            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
    var out: AnyObject?
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
    return String(data: d, encoding: .utf8) ?? ""
  }
}

class HQPasskeyDelegate: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
  var onDone: (String) -> Void = { _ in }
  func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
    UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
  }
  func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
    onDone("通行密钥验证成功")
  }
  func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
    onDone("通行密钥未完成：服务端/关联域名未配置或已取消。替代方案：用下方 Face ID 解锁本地凭据一键登录。")
  }
}

struct HQAccountPage: View {
  @State private var user = HQKeychain.get("hq-user")
  @State private var pass = ""
  @State private var msg = ""
  @State private var delegate = HQPasskeyDelegate()
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("统一账号").font(.system(size: 20 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
      Text("总部保存一次账号，各子产品点「一键登录」自动填入，不用重复输入。凭据只存本机钥匙串，Face ID 解锁后才填。")
        .foregroundColor(HQ_TEXT.opacity(0.65)).font(.system(size: 13 * HQ_FS()))
      TextField("统一账号（用户名/邮箱）", text: $user)
        .padding(12).background(HQ_CARD).cornerRadius(12).foregroundColor(HQ_TEXT).autocapitalization(.none)
      SecureField("密码（留空不改）", text: $pass)
        .padding(12).background(HQ_CARD).cornerRadius(12).foregroundColor(HQ_TEXT)
      Button("保存到钥匙串") {
        let okUser = HQKeychain.set("hq-user", user)
        let okPass = pass.isEmpty || HQKeychain.set("hq-pass", pass)
        if okPass { pass = "" }
        msg = (okUser && okPass) ? "已保存。打开子产品点右上角「一键登录」。"
                                 : "⚠️ 没存进钥匙串（系统拒绝），解锁手机后再保存一次。"
      }.foregroundColor(HQ_ACCENT).font(.system(size: 15 * HQ_FS(), weight: .semibold))
      Button("通行密钥登录（Passkey + Face ID）") { passkey() }.foregroundColor(HQ_ACCENT)
      if !msg.isEmpty { Text(msg).foregroundColor(HQ_TEXT.opacity(0.8)).font(.system(size: 13 * HQ_FS())) }
    }
    .padding(16).background(HQ_CARD).cornerRadius(16)
  }
  func passkey() {
    delegate.onDone = { m in DispatchQueue.main.async { msg = m } }
    let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: "dm.vi.gs")
    let challenge = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
    let req = provider.createCredentialAssertionRequest(challenge: challenge)
    let ctrl = ASAuthorizationController(authorizationRequests: [req])
    ctrl.delegate = delegate; ctrl.presentationContextProvider = delegate
    ctrl.performRequests()
  }
}

// fail-closed：验证不可用/没通过绝不执行 action（填统一密码等），
 // 经 onFail 明确提示，调用方留重试入口（照邮箱 HQMailBiometric 口径）
func HQFaceIDThen(_ action: @escaping () -> Void, onFail: ((String) -> Void)? = nil) {
  let ctx = LAContext(); var err: NSError?
  guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
    DispatchQueue.main.async {
      onFail?("这台手机的 Face ID / 设备密码验证不可用，未放行。请先在系统设置里开启 Face ID 或设备密码，再重试。")
    }
    return
  }
  ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁统一账号凭据") { ok, _ in
    DispatchQueue.main.async {
      if ok { action() } else { onFail?("验证没通过，未执行。点按钮重试。") }
    }
  }
}

// 原生模块通用壳：原生核心功能 + 完整网页版入口
struct HQNativeModulePage: View {
  let product: HQProduct
  @Environment(\.dismiss) var dismiss
  @State private var showWeb = false
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("‹ 总部") { dismiss() }.foregroundColor(HQ_ACCENT).font(.system(size: 16 * HQ_FS(), weight: .semibold))
        Spacer()
        Text(product.name).foregroundColor(HQ_TEXT).font(.system(size: 17 * HQ_FS(), weight: .bold))
        Spacer()
        if product.id == "mx" {
          Text("无网页版").foregroundColor(HQ_TEXT.opacity(0.5)).font(.system(size: 13 * HQ_FS()))
        } else if !product.url.isEmpty {
          // 邮箱大师无网页收件箱（m.vi.gs 是安卓下载页），url 为空不给假兜底入口
          Button("完整网页版") { showWeb = true }.foregroundColor(HQ_ACCENT).font(.system(size: 14 * HQ_FS()))
        }
      }.padding(.horizontal, 16).padding(.vertical, 12).background(HQ_BG1)
      Group {
        switch product.id {
        case "mx": MXPage()
        case "zb": HQXiaoZhangBenPage()
        case "jk": HQJiaKangPage()
        case "fy": KYPage()
        case "bl": HQCompanionNativePage()
        case "m": HQMailNativePage()
        case "lk": HQLingKongPage()
        case "dh": HQNavPage()
        case "yy": HQYingYinPage()
        case "dj": HQDramaPage()
        case "fs": HQFenShenPage()
        case "qun": HQModelGroupPage()
        case "dmteam": HQQuotaWallPage()
        case "remotehand": HQRemoteHandPage()
        default: Text("原生模块待接入")
        }
      }
    }
    .background(LinearGradient(colors: [HQ_BG1, HQ_BG2], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    .fullScreenCover(isPresented: $showWeb) { HQWebPage(product: product) }
  }
}

struct HQLocalItem: Codable, Identifiable { var id: String; var kind: String; var value: String; var at: String }
struct HQLocalLedgerPage: View {
  let title: String; let kinds: [String]; let key: String
  @State private var items: [HQLocalItem] = []
  @State private var kind = ""; @State private var value = ""
  @AppStorage("hq-hide-amount") private var hideAmount = true
  var body: some View {
    Form {
      Section("原生记录（存本机，云端完整版点右上角）") {
        Picker("类型", selection: $kind) { ForEach(kinds, id: \.self) { Text($0) } }
        TextField("金额/数值/备注", text: $value)
        Button("保存") {
          guard !value.isEmpty else { return }
          items.insert(HQLocalItem(id: UUID().uuidString, kind: kind.isEmpty ? (kinds.first ?? "") : kind, value: value, at: Date().formatted()), at: 0)
          HQSyncQueue.add(source: title, text: (kind.isEmpty ? (kinds.first ?? "") : kind) + "：" + value)
          value = ""; save()
        }
      }
      Section("记录") {
        Toggle("金额默认隐藏（点开才看）", isOn: $hideAmount)
        if items.isEmpty { Text("还没有记录") }
        ForEach(items) { r in VStack(alignment: .leading) { Text(r.kind + "：" + r.value); Text(r.at).font(.caption).foregroundColor(.gray) } }
          .onDelete { items.remove(atOffsets: $0); save() }
      }
    }
    .onAppear {
      kind = kinds.first ?? ""
      if let d = UserDefaults.standard.data(forKey: key), let v = try? JSONDecoder().decode([HQLocalItem].self, from: d) { items = v }
    }
  }
  func save() { if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: key) } }
}

struct HQTOTPItem: Codable, Identifiable { var id: String; var name: String; var secret: String }
enum HQTOTP {
  static func code(_ secret: String) -> String {
    guard let key = base32(secret) else { return "密钥不对" }
    var counter = UInt64(Date().timeIntervalSince1970) / 30
    var msg = Data(count: 8)
    for i in (0..<8).reversed() { msg[i] = UInt8(counter & 0xff); counter >>= 8 }
    var hash = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
    key.withUnsafeBytes { k in msg.withUnsafeBytes { m in
      CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA1), k.baseAddress, key.count, m.baseAddress, msg.count, &hash)
    } }
    guard hash.count >= 20 else { return "" }
    let offset = Int(hash[19] & 0x0f)
    guard offset + 3 < hash.count else { return "" }
    let bin = (UInt32(hash[offset]) & 0x7f) << 24 | UInt32(hash[offset+1]) << 16 | UInt32(hash[offset+2]) << 8 | UInt32(hash[offset+3])
    return String(format: "%06d", bin % 1000000)
  }
  static func base32(_ s: String) -> Data? {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
    var bits = 0; var value = 0; var out = Data()
    for c in s.uppercased() where c != "=" {
      guard let idx = alphabet.firstIndex(of: c) else { return nil }
      value = (value << 5) | idx; bits += 5
      if bits >= 8 { out.append(UInt8((value >> (bits - 8)) & 0xff)); bits -= 8 }
    }
    return out.isEmpty ? nil : out
  }
}

struct HQCompanionPage: View {
  @State private var msgs: [String] = UserDefaults.standard.stringArray(forKey: "hq-bl-msgs") ?? []
  @State private var input = ""
  var body: some View {
    VStack {
      List(Array(msgs.enumerated()), id: \.offset) { _, m in Text(m) }
      HStack {
        TextField("和沐葵说话", text: $input).textFieldStyle(.roundedBorder)
        Button("发送") {
          guard !input.isEmpty else { return }
          msgs.append("我：" + input); input = ""
          msgs.append("沐葵：完整聊天和语音点右上角「完整网页版」进 Ai伴侣，记录云端同步。")
          UserDefaults.standard.set(msgs, forKey: "hq-bl-msgs")
        }
      }.padding()
    }
  }
}

struct HQMailPage: View {
  @State private var unlocked = false
  @State private var lockMsg = ""
  @State private var to = ""; @State private var subject = ""; @State private var bodyText = ""
  @State private var showChama = false
  let accounts = ["w@vi.gs 沐葵", "8@vi.gs 晴晴", "m@vi.gs 桐曦", "x@vi.gs 主人"]
  var body: some View {
    Group {
      if !unlocked {
        VStack(spacing: 16) {
          Text("🔒 邮箱大师已锁定").font(.system(size: 18 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
          Button(lockMsg.isEmpty ? "Face ID 解锁" : "重试解锁") {
            HQFaceIDThen({ unlocked = true; lockMsg = "" }, onFail: { lockMsg = $0 })
          }.foregroundColor(HQ_ACCENT)
          if !lockMsg.isEmpty {
            Text(lockMsg).foregroundColor(.orange).font(.system(size: 13 * HQ_FS()))
              .multilineTextAlignment(.center).padding(.horizontal, 24)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List {
          Section("写邮件（多收件人，逗号分隔）") {
            TextField("收件人 如 a@vi.gs,b@vi.gs", text: $to).autocapitalization(.none)
            TextField("主题", text: $subject)
            TextField("正文", text: $bodyText)
            Button("发送（调起系统邮件）") {
              let q = "subject=\(subject.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")&body=\(bodyText.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")"
              if let u = URL(string: "mailto:\(to)?\(q)") { UIApplication.shared.open(u) }
            }
            Text("原生多收件人写信；vi.gs 账号收发完整功能点右上角「完整网页版」，统一账号一键登录。").font(.caption).foregroundColor(.gray)
          }
          Section("查码嵌入") {
            Button("打开查码（邮箱验证码）") { showChama = true }
          }
          Section("团队邮箱（点按加入收件人）") {
            ForEach(accounts, id: \.self) { a in
              Button(a) {
                let addr = String(a.split(separator: " ").first ?? "")
                to = to.isEmpty ? addr : to + "," + addr
              }
            }
          }
        }
      }
    }
    .sheet(isPresented: $showChama) { HQWebPage(product: HQProduct(id: "chama", name: "查码", icon: "🔢", kind: "web", url: "https://c.vi.gs", note: "")) }
  }
}

// ===== 韦瓦克降雨量：下雨才提醒 + 记录页（v1.8.2） =====
// 主人规矩：当天6:00-18:00下雨当天18:00后发日报；18:00-次日6:00下雨6:00后发日报；下雨才提醒。
// 判定走Open-Meteo韦瓦克时段降水>=0.1mm（HQTasks.swift HQRainWeather），查不到照常提醒。
class HQNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
  static let shared = HQNotificationDelegate()
  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.banner, .sound])
  }
  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
    if response.notification.request.content.userInfo["hq-target"] as? String == "rain" {
      UserDefaults.standard.set(true, forKey: "hq-pending-rain")
      DispatchQueue.main.async {
        NotificationCenter.default.post(name: Notification.Name("hq-open-rain"), object: nil)
      }
    }
    completionHandler()
  }
}

enum HQRainNotify {
  // v1.8.2 下雨才提醒：查Open-Meteo韦瓦克降水，只给下雨（或查不到）的时段排通知。
  // 本地通知是预排的，App打开/小组件刷新时查天气重排；iOS限制见降雨量页说明。
  static func ensureScheduled() {
    let center = UNUserNotificationCenter.current()
    center.getNotificationSettings { settings in
      switch settings.authorizationStatus {
      case .notDetermined:
        center.requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
          if ok { HQRainWeather.refreshAll() }
        }
      case .authorized, .provisional, .ephemeral:
        HQRainWeather.refreshAll()
      default:
        break
      }
    }
  }
  static func schedule() { HQRainWeather.refreshAll() }
}

struct HQRainRecord: Codable, Identifiable {
  var id: String
  var text: String
  var savedAt: String
  var dayStr: String? // yyyy-MM-dd 时段开始日（PDF导出用，旧记录为空靠文本解析）
  var period: Int?    // 0=白天6-18 1=夜间18-6
  var amount: Double?
}

struct HQRainPage: View {
  @Environment(\.dismiss) var dismiss
  @State private var period = 0 // 0=6:00-18:00 1=18:00-6:00
  @State private var day = Date()
  @State private var amount = ""
  @State private var noRain = false
  @State private var copied = false
  @State private var authStatus: UNAuthorizationStatus = .notDetermined
  @State private var weatherText = HQRainWeather.lastCheckText()
  @State private var exportMonth = Date()
  @State private var pdfURL: URL?
  @State private var pdfMsg = ""
  @State private var items: [HQRainRecord] = {
    guard let d = UserDefaults.standard.data(forKey: "hq-rain-records"),
          let v = try? JSONDecoder().decode([HQRainRecord].self, from: d) else { return [] }
    return v
  }()

  var reportText: String {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy.MM.dd"
    let f2 = DateFormatter(); f2.locale = Locale(identifier: "en_US_POSIX"); f2.dateFormat = "MM.dd"
    let amt = noRain ? "0" : (amount.isEmpty ? "0" : amount)
    if period == 0 {
      return "\(f.string(from: day)) 6:00-18:00降雨量\(amt)ml" + (noRain ? "（没下雨）" : "")
    } else {
      let next = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day
      return "\(f.string(from: day)) 18:00-\(f2.string(from: next)) 6:00降雨量\(amt)ml" + (noRain ? "（没下雨）" : "")
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("‹ 总部") { dismiss() }.foregroundColor(HQ_ACCENT).font(.system(size: 16 * HQ_FS(), weight: .semibold))
        Spacer()
        Text("🌧️ 韦瓦克降雨量").foregroundColor(HQ_TEXT).font(.system(size: 17 * HQ_FS(), weight: .bold))
        Spacer()
        Text("日报").foregroundColor(HQ_TEXT.opacity(0.6)).font(.system(size: 13 * HQ_FS()))
      }.padding(.horizontal, 16).padding(.vertical, 12).background(HQ_BG1)
      Form {
        Section("通知提醒（下雨才提醒）") {
          if authStatus == .authorized || authStatus == .provisional || authStatus == .ephemeral {
            Text("✅ 通知已开启：下雨才提醒。06:05判昨晚18:00-今早6:00、18:05判当天6:00-18:00，时段降水≥0.1mm才弹通知生成任务，没下雨不打扰；查不到天气照常提醒防漏记。点通知直达本页。")
            Text(weatherText).font(.caption).foregroundColor(.gray)
            Text("说明：通知是提前排好的，靠打开App或小组件刷新时查天气决定排不排；长时间不打开App、桌面没放小组件时，可能按旧排期弹一次。放上小组件最准。").font(.caption).foregroundColor(.gray)
            Button("重新查天气") { HQRainWeather.refreshAll { DispatchQueue.main.async { weatherText = HQRainWeather.lastCheckText() } } }
          } else if authStatus == .denied {
            Text("⚠️ 通知被关了，提醒发不出来。去系统设置里把「大明总部」通知打开。")
              .foregroundColor(.orange)
            Button("去系统设置开通知") {
              if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
            }
          } else {
            Text("通知还没开，开了才能在下雨时提醒主人记降雨量。")
            Button("开启通知提醒") {
              UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
                if ok { HQRainNotify.schedule() }
                refreshAuth()
              }
            }
          }
        }
        Section("记一笔") {
          Picker("时段", selection: $period) {
            Text("白天 6:00-18:00").tag(0)
            Text("夜间 18:00-6:00").tag(1)
          }.pickerStyle(.segmented)
          DatePicker(period == 0 ? "日期" : "开始日期（18:00那天）", selection: $day, displayedComponents: .date)
          Toggle("没下雨", isOn: $noRain)
          if !noRain {
            HStack {
              TextField("降雨量数字，如 1.5", text: $amount).keyboardType(.decimalPad)
              Text("ml").foregroundColor(.gray)
            }
          }
          Text(reportText).font(.system(size: 16 * HQ_FS(), weight: .semibold))
          HStack(spacing: 18) {
            Button(copied ? "已复制 ✅" : "复制日报") {
              UIPasteboard.general.string = reportText
              copied = true
              DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
            }
            ShareLink(item: reportText) { Text("分享日报") }
            Button("保存到历史") { saveRecord() }
          }
        }
        Section("导出PDF（A3表 DAILY RAINFALL RECORD）") {
          DatePicker("导出月份", selection: $exportMonth, displayedComponents: .date)
          Text("夜间18:00-6:00的数填次日行6点列，白天6:00-18:00的数填当天行18点列，Total自动合计。")
            .font(.caption).foregroundColor(.gray)
          Button("生成PDF") {
            pdfURL = HQRainPDF.make(month: exportMonth, items: items)
            if let u = pdfURL { DMExport.deliver(u) { pdfMsg = $0 } }
            else { pdfMsg = "⚠️ PDF 没生成好，请重试" }
          }
          if !pdfMsg.isEmpty { Text(pdfMsg).foregroundColor(pdfURL == nil ? .orange : .green) }
          if let pdfURL, DMExport.fileOK(pdfURL) {
            ShareLink(item: pdfURL) { Text("分享 / 保存PDF") }
          }
        }
        Section("历史记录（存本机，点一条复制）") {
          if items.isEmpty { Text("还没有记录") }
          ForEach(items) { r in
            Button { UIPasteboard.general.string = r.text } label: {
              VStack(alignment: .leading, spacing: 2) {
                Text(r.text).foregroundColor(.primary)
                Text(r.savedAt).font(.caption).foregroundColor(.gray)
              }
            }
          }
          .onDelete { items.remove(atOffsets: $0); persist() }
        }
      }
    }
    .onAppear { applyDefaultPeriod(); refreshAuth(); HQRainWeather.refreshAll { DispatchQueue.main.async { weatherText = HQRainWeather.lastCheckText() } } }
  }

  func applyDefaultPeriod() {
    let now = Date()
    let hour = Calendar.current.component(.hour, from: now)
    if hour >= 6 && hour < 18 {
      period = 0; day = now
    } else if hour >= 18 {
      period = 1; day = now
    } else {
      period = 1
      day = Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now
    }
  }
  func refreshAuth() {
    UNUserNotificationCenter.current().getNotificationSettings { s in
      DispatchQueue.main.async { authStatus = s.authorizationStatus }
    }
  }
  func saveRecord() {
    // 数字校验：填了非数字不静默存 0（日报文本与存数必须一致）
    if !noRain, Double(amount) == nil {
      weatherText = "⚠️ 降雨量数字不对（\(amount)），改对再保存，没存。"
      return
    }
    let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "yyyy-MM-dd"
    // 同日同时段只留最新一条，重复保存是更正不是新增
    items.removeAll { $0.dayStr == df.string(from: day) && $0.period == period }
    items.insert(HQRainRecord(id: UUID().uuidString, text: reportText, savedAt: Date().formatted(),
                              dayStr: df.string(from: day), period: period,
                              amount: noRain ? 0 : (Double(amount) ?? 0)), at: 0)
    persist()
    HQTaskStore.completeRain(period: period, day: day)
    WidgetCenter.shared.reloadAllTimelines()
  }
  func persist() {
    if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: "hq-rain-records") }
  }
}


// ===== 降雨量导出PDF：复刻主人纸质A3表 DAILY RAINFALL RECORD（v1.8.2）=====
// 填数：夜间18:00-6:00总量填次日日期行6点列；白天6:00-18:00总量填当天行18点列；Total自动合计。
enum HQRainPDF {
  // 从记录解析 (日期行yyyy-MM-dd, 小时列6或18, 数值)；同格多条取最新保存的（items最新在前）
  static func cells(from items: [HQRainRecord]) -> [String: Double] {
    var out: [String: Double] = [:]
    let cal = Calendar.current
    let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "yyyy-MM-dd"
    for r in items {
      var rowDay: Date?; var hour: Int?; var amount: Double?
      if let ds = r.dayStr, let p = r.period, let a = r.amount, let d = df.date(from: ds) {
        amount = a
        if p == 0 { rowDay = d; hour = 18 }
        else { rowDay = cal.date(byAdding: .day, value: 1, to: d); hour = 6 }
      } else {
        // 旧记录只有日报文本，如「2027.01.01 6:00-18:00降雨量1.5ml」「2026.12.31 18:00-01.01 6:00降雨量2.3ml」
        let t = r.text
        let tf = DateFormatter(); tf.locale = Locale(identifier: "en_US_POSIX"); tf.dateFormat = "yyyy.MM.dd"
        if let amtRange = t.range(of: "降雨量"), let mlRange = t.range(of: "ml", range: amtRange.upperBound..<t.endIndex) {
          amount = Double(t[amtRange.upperBound..<mlRange.lowerBound])
        }
        if t.contains("6:00-18:00"), let d = tf.date(from: String(t.prefix(10))) {
          rowDay = d; hour = 18
        } else if t.contains("18:00-"), let d = tf.date(from: String(t.prefix(10))) {
          rowDay = cal.date(byAdding: .day, value: 1, to: d); hour = 6
        }
      }
      if let rowDay, let hour, let amount {
        let k = "\(df.string(from: rowDay))-\(hour)"
        if out[k] == nil { out[k] = amount }
      }
    }
    return out
  }

  static func fmt(_ v: Double) -> String {
    v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
  }

  static func make(month: Date, items: [HQRainRecord]) -> URL? {
    let cal = Calendar.current
    let comps = cal.dateComponents([.year, .month], from: month)
    guard let first = cal.date(from: comps),
          let days = cal.range(of: .day, in: .month, for: first)?.count else { return nil }
    let year = comps.year ?? 2027, mon = comps.month ?? 1
    let monthName = DateFormatter().monthSymbols[mon - 1]
    let cellMap = cells(from: items)
    let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "yyyy-MM-dd"

    // A3 横向 420x297mm
    let page = CGRect(x: 0, y: 0, width: 1190.55, height: 841.89)
    let renderer = UIGraphicsPDFRenderer(bounds: page)
    let data = renderer.pdfData { ctx in
      ctx.beginPage()
      let c = ctx.cgContext
      c.setStrokeColor(UIColor.black.cgColor); c.setLineWidth(0.8)
      let margin: CGFloat = 26
      let W = page.width - margin * 2
      var y: CGFloat = margin
      func rect(_ x: CGFloat, _ yy: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        c.stroke(CGRect(x: x, y: yy, width: w, height: h))
      }
      func text(_ s: String, _ x: CGFloat, _ yy: CGFloat, _ w: CGFloat, _ h: CGFloat,
                size: CGFloat = 11, bold: Bool = false, align: NSTextAlignment = .center) {
        let p = NSMutableParagraphStyle(); p.alignment = align; p.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [
          .font: UIFont.systemFont(ofSize: size, weight: bold ? .bold : .regular),
          .foregroundColor: UIColor.black, .paragraphStyle: p]
        let str = s as NSString
        let bh = str.boundingRect(with: CGSize(width: w - 4, height: h), options: [.usesLineFragmentOrigin], attributes: attrs, context: nil).height
        str.draw(in: CGRect(x: x + 2, y: yy + max(0, (h - bh) / 2), width: w - 4, height: h), withAttributes: attrs)
      }
      // 表头：公司名 + 地址（照纸质表）
      rect(margin, y, W, 44)
      text("中国中铁", margin + 300, y, 110, 44, size: 19, bold: true)
      text("China Railway Construction Engineering Group CO., Ltd", margin + 420, y + 2, W - 430, 22, size: 15, bold: true, align: .left)
      text("Section 181, Allotment 2, Boroko, 8 Mile Head Office\nP.O.Box 636, Vision City, National Capital District, 121, Papua New Guinea",
           margin + 420, y + 22, W - 430, 22, size: 8.5, align: .left)
      y += 44
      // 项目名 + DATE
      rect(margin, y, 170, 34); rect(margin + 170, y, W - 170 - 130, 34); rect(margin + W - 130, y, 130, 34)
      text("Runway Extension, Asphalt Surfacing, New Terminal Building And Associated Works At Wewak Airport, East Sepik Province",
           margin + 170, y, W - 170 - 130, 34, size: 11.5, bold: true)
      let dateF = DateFormatter(); dateF.locale = Locale(identifier: "en_US_POSIX"); dateF.dateFormat = "d/M/yyyy"
      text("DATE :\(dateF.string(from: Date()))", margin + W - 130, y, 130, 34, size: 11, bold: true)
      y += 34
      // ISO REF + 部门 + REV
      rect(margin, y, 170, 36); rect(margin + 170, y, W - 170 - 130, 18); rect(margin + 170, y + 18, W - 170 - 130, 18)
      rect(margin + W - 130, y, 130, 18); rect(margin + W - 130, y + 18, 130, 18)
      text("ISO REF :", margin, y, 170, 36, size: 11, bold: true, align: .left)
      text("PLANNING DEPARTMENT", margin + 170, y, W - 170 - 130, 18, size: 11, bold: true)
      text("DAILY RAINFALL RECORD", margin + 170, y + 18, W - 170 - 130, 18, size: 11, bold: true)
      text("REV : 0", margin + W - 130, y + 18, 130, 18, size: 10, bold: true, align: .left)
      y += 36
      // Period + APPENDIX
      rect(margin, y, W - 130, 20); rect(margin + W - 130, y, 130, 20)
      text(String(format: "Period : %04d/%02d/01-%04d/%02d/%02d", year, mon, year, mon, days),
           margin, y, W - 130, 20, size: 11, bold: true, align: .left)
      text("APPENDIX 3", margin + W - 130, y, 130, 20, size: 10, bold: true)
      y += 20

      // 表格列宽
      let monthW: CGFloat = 84, dateW: CGFloat = 40, totalW: CGFloat = 62
      let hourW = (W - monthW - dateW - totalW) / 25
      let tableX = margin
      func colX(_ hour: Int) -> CGFloat { tableX + monthW + dateW + CGFloat(hour) * hourW }
      let totalX = tableX + W - totalW
      // 表头三行：Rain fall(mm) / AM PM / 0..24
      rect(tableX, y, monthW, 52); rect(tableX + monthW, y, dateW, 52)
      rect(colX(0), y, hourW * 25, 18)
      text("Rain fall(mm)", colX(0), y, hourW * 25, 18, size: 11, bold: true)
      rect(colX(0), y + 18, hourW * 13, 17); rect(colX(13), y + 18, hourW * 12, 17)
      text("AM", colX(0), y + 18, hourW * 13, 17, size: 11, bold: true)
      text("PM", colX(13), y + 18, hourW * 12, 17, size: 11, bold: true)
      for h in 0...24 {
        rect(colX(h), y + 35, hourW, 17)
        text("\(h)", colX(h), y + 35, hourW, 17, size: 10.5, bold: true)
      }
      rect(totalX, y, totalW, 52)
      text("Month", tableX, y, monthW, 52, size: 11, bold: true)
      text("Date", tableX + monthW, y, dateW, 52, size: 11, bold: true)
      text("Total\nrainfall\n(mm)", totalX, y, totalW, 52, size: 10, bold: true)
      y += 52

      // 日期行
      let footerH: CGFloat = 64
      let rowH = (page.height - margin - footerH - y) / CGFloat(days)
      var monthTotal = 0.0
      for d in 1...days {
        let rowY = y + CGFloat(d - 1) * rowH
        rect(tableX, rowY, monthW, rowH); rect(tableX + monthW, rowY, dateW, rowH)
        text(monthName, tableX, rowY, monthW, rowH, size: 10.5)
        text("\(d)", tableX + monthW, rowY, dateW, rowH, size: 10.5)
        let dayStr = String(format: "%04d-%02d-%02d", year, mon, d)
        var rowTotal = 0.0; var has = false
        for h in 0...24 {
          rect(colX(h), rowY, hourW, rowH)
          if let v = cellMap["\(dayStr)-\(h)"] {
            text(fmt(v), colX(h), rowY, hourW, rowH, size: 10.5)
            rowTotal += v; has = true
          }
        }
        rect(totalX, rowY, totalW, rowH)
        if has { text(fmt(rowTotal), totalX, rowY, totalW, rowH, size: 10.5, bold: true); monthTotal += rowTotal }
      }
      y += rowH * CGFloat(days)

      // 底部：Prepared by + 图例 + Total
      rect(tableX, y, 250, footerH)
      text("Prepared by:", tableX, y, 90, 22, size: 10, bold: true, align: .left)
      text("Name:", tableX, y + 22, 90, 21, size: 10, bold: true, align: .left)
      text("Shu Ming Wang", tableX + 90, y + 22, 160, 21, size: 11)
      text("Designation:", tableX, y + 43, 90, 21, size: 10, bold: true, align: .left)
      text("Project Manager", tableX + 90, y + 43, 160, 21, size: 11)
      let legend: [(String, String)] = [("II", "Heavy Rain"), ("C", "Cloudy"), ("S", "Sunny"),
                                         ("W", "Wet Site Condition"), ("R", "Rain Shower"), ("F", "Fair")]
      var lx = tableX + 262
      let legendW = (W - 262 - totalW) / CGFloat(legend.count)
      for (code, label) in legend {
        c.setFillColor(UIColor.black.cgColor)
        c.fill(CGRect(x: lx + 6, y: y + 8, width: 30, height: 18))
        let p = NSMutableParagraphStyle(); p.alignment = .center
        (code as NSString).draw(in: CGRect(x: lx + 6, y: y + 10, width: 30, height: 16),
          withAttributes: [.font: UIFont.systemFont(ofSize: 11, weight: .bold),
                           .foregroundColor: UIColor.white, .paragraphStyle: p])
        text(label, lx, y + 30, legendW, 30, size: 10)
        lx += legendW
      }
      rect(totalX, y, totalW, footerH)
      text("Total:", totalX, y, totalW, 24, size: 10.5, bold: true)
      text(fmt(monthTotal), totalX, y + 24, totalW, 36, size: 13, bold: true)
    }
    let name = String(format: "Daily-Rainfall-Record-%04d-%02d.pdf", year, mon)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    return DMExport.writeVerified(data, to: url) ? url : nil
  }
}

// ===== 提醒任务管理（与桌面小组件同步，点了完成才消失）=====
struct HQTasksPage: View {
  @Environment(\.dismiss) var dismiss
  @State private var items: [HQTaskItem] = []
  @State private var newName = ""
  @State private var newDate = Date()
  @State private var editing: HQTaskItem?
  @State private var editName = ""
  @State private var editDate = Date()
  let df: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f }()

  var pending: [HQTaskItem] { items.filter { !$0.done }.sorted { $0.date < $1.date } }
  var finished: [HQTaskItem] { items.filter { $0.done }.sorted { ($0.doneAt ?? "") > ($1.doneAt ?? "") } }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("‹ 总部") { dismiss() }.foregroundColor(HQ_ACCENT).font(.system(size: 16 * HQ_FS(), weight: .semibold))
        Spacer()
        Text("📌 提醒任务").foregroundColor(HQ_TEXT).font(.system(size: 17 * HQ_FS(), weight: .bold))
        Spacer()
        Text("小组件同步").foregroundColor(HQ_TEXT.opacity(0.6)).font(.system(size: 13 * HQ_FS()))
      }.padding(.horizontal, 16).padding(.vertical, 12).background(HQ_BG1)
      Form {
        Section("待完成（没点完成一直挂小组件上）") {
          if pending.isEmpty { Text("没有待办任务 🎉") }
          ForEach(pending) { t in
            HStack(spacing: 10) {
              Text(t.isRain ? "🌧️" : "📌")
              VStack(alignment: .leading, spacing: 2) {
                Text(t.name).font(.system(size: 16 * HQ_FS(), weight: .semibold))
                let label = HQTaskStore.daysLabel(t.date)
                Text("\(HQTaskStore.shortDate(t.date)) \(label.text)")
                  .font(.system(size: 13 * HQ_FS()))
                  .foregroundColor(label.overdue ? .red : (label.text == "今天" ? .orange : .gray))
              }
              Spacer()
              Button("完成") { complete(t) }
                .font(.system(size: 14 * HQ_FS(), weight: .bold)).foregroundColor(.black)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(HQ_GOLD).cornerRadius(10).buttonStyle(.plain)
            }
            .contextMenu {
              Button("复制任务") {
                UIPasteboard.general.string = "\(t.date) \(t.name)"
              }
              Button("编辑") { editing = t; editName = t.name; editDate = df.date(from: t.date) ?? Date() }
              Button("删除", role: .destructive) { remove(t) }
            }
          }
          Text("长按任务可编辑/删除。降雨量下雨才生成任务（06:05/18:05判定），在降雨量页填完保存也算完成。")
            .font(.system(size: 12 * HQ_FS())).foregroundColor(.gray)
        }
        Section("新增任务") {
          TextField("任务名称", text: $newName)
          DatePicker("日期", selection: $newDate, displayedComponents: .date)
          Button("添加") {
            guard !newName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            items.append(HQTaskItem(id: UUID().uuidString, name: newName, date: df.string(from: newDate), done: false, doneAt: nil))
            newName = ""; persist()
          }
        }
        Section("已完成") {
          if finished.isEmpty { Text("还没有已完成任务") }
          ForEach(finished) { t in
            VStack(alignment: .leading, spacing: 2) {
              Text("✅ " + t.name).foregroundColor(.gray)
              Text("\(t.date) · 完成于 \(t.doneAt ?? "")").font(.caption).foregroundColor(.gray)
            }
          }
          .onDelete { idx in
            let ids = idx.map { finished[$0].id }
            items.removeAll { ids.contains($0.id) }; persist()
          }
        }
      }
    }
    .onAppear { items = HQTaskStore.load(); HQTaskStore.ensureRainTasks(); items = HQTaskStore.load() }
    .sheet(item: $editing) { e in
      NavigationView {
        Form {
          TextField("任务名称", text: $editName)
          DatePicker("日期", selection: $editDate, displayedComponents: .date)
        }
        .navigationTitle("编辑任务")
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("取消") { editing = nil } }
          ToolbarItem(placement: .confirmationAction) {
            Button("保存") {
              let n = editName.trimmingCharacters(in: .whitespaces)
              if !n.isEmpty, let i = items.firstIndex(where: { $0.id == e.id }) {
                items[i].name = n; items[i].date = df.string(from: editDate); persist()
              }
              editing = nil
            }
          }
        }
      }
    }
  }
  func complete(_ t: HQTaskItem) {
    HQTaskStore.complete(id: t.id)
    items = HQTaskStore.load()
    WidgetCenter.shared.reloadAllTimelines()
  }
  func remove(_ t: HQTaskItem) {
    items.removeAll { $0.id == t.id }; persist()
  }
  func persist() {
    HQTaskStore.save(items)
    WidgetCenter.shared.reloadAllTimelines()
  }
}

// ===== 集装箱到货记录：编号 + 录入日期（v1.8.1）=====
struct HQContainer: Codable, Identifiable {
  var id: String
  var number: String
  var date: String // yyyy-MM-dd 录入日期
  var note: String
}

struct HQContainersPage: View {
  @Environment(\.dismiss) var dismiss
  @State private var items: [HQContainer] = {
    guard let d = UserDefaults.standard.data(forKey: "hq-containers"),
          let v = try? JSONDecoder().decode([HQContainer].self, from: d) else { return [] }
    return v
  }()
  @State private var number = ""
  @State private var day = Date()
  @State private var note = ""
  @State private var query = ""
  @State private var editing: HQContainer?
  @State private var editNumber = ""
  @State private var editDay = Date()
  @State private var editNote = ""
  @State private var picked: PhotosPickerItem?
  @State private var ocrMsg = ""
  let df: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f }()

  var filtered: [HQContainer] {
    let base = items.sorted { $0.date > $1.date }
    if query.isEmpty { return base }
    return base.filter { $0.number.localizedCaseInsensitiveContains(query) || $0.note.contains(query) }
  }
  var formatOK: Bool {
    number.range(of: "^[A-Za-z]{4}[0-9]{7}$", options: .regularExpression) != nil
  }
  var exportText: String {
    func q(_ s: String) -> String {
      // CSV 引号转义 + 公式注入防护（备注以 =+-@ 开头加前导单引号）
      var v = s
      if let f = v.first, "=+-@".contains(f) { v = "'" + v }
      return "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    var lines = ["集装箱编号,录入日期,备注"]
    for c in items.sorted(by: { $0.date < $1.date }) {
      lines.append([q(c.number), q(c.date), q(c.note)].joined(separator: ","))
    }
    return lines.joined(separator: "\n")
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("‹ 总部") { dismiss() }.foregroundColor(HQ_ACCENT).font(.system(size: 16 * HQ_FS(), weight: .semibold))
        Spacer()
        Text("🚢 集装箱到货").foregroundColor(HQ_TEXT).font(.system(size: 17 * HQ_FS(), weight: .bold))
        Spacer()
        Text("共\(items.count)个").foregroundColor(HQ_TEXT.opacity(0.6)).font(.system(size: 13 * HQ_FS()))
      }.padding(.horizontal, 16).padding(.vertical, 12).background(HQ_BG1)
      Form {
        Section("录入到货集装箱") {
          HStack {
            TextField("集装箱编号，如 XXXX1234567", text: $number)
              .autocapitalization(.allCharacters).autocorrectionDisabled()
            PhotosPicker(selection: $picked, matching: .images) { Text("📷 拍照识别") }
          }
          if !number.isEmpty && !formatOK {
            Text("⚠️ 编号格式不像常见的4字母+7数字，核对一下；现场编号为准，可以照样保存。")
              .font(.system(size: 13 * HQ_FS())).foregroundColor(.orange)
          }
          if !ocrMsg.isEmpty { Text(ocrMsg).font(.system(size: 13 * HQ_FS())).foregroundColor(.gray) }
          DatePicker("录入日期", selection: $day, displayedComponents: .date)
          TextField("备注（可空，如沥青/空箱）", text: $note)
          Button("保存") {
            let n = number.trimmingCharacters(in: .whitespaces).uppercased()
            guard !n.isEmpty else { return }
            items.insert(HQContainer(id: UUID().uuidString, number: n, date: df.string(from: day), note: note), at: 0)
            number = ""; note = ""; ocrMsg = ""; persist()
          }
        }
        Section("到货列表（共\(items.count)个，长按编辑/删除）") {
          TextField("搜索编号", text: $query).autocapitalization(.allCharacters).autocorrectionDisabled()
          if filtered.isEmpty { Text(items.isEmpty ? "还没有记录" : "没搜到") }
          ForEach(filtered) { c in
            VStack(alignment: .leading, spacing: 2) {
              Text(c.number).font(.system(size: 16 * HQ_FS(), weight: .semibold))
              Text("录入日期 \(c.date)" + (c.note.isEmpty ? "" : " · \(c.note)"))
                .font(.system(size: 13 * HQ_FS())).foregroundColor(.gray)
            }
            .contextMenu {
              Button("复制编号") { UIPasteboard.general.string = c.number; ocrMsg = "✅ 已复制编号 \(c.number)" }
              Button("复制整行") {
                UIPasteboard.general.string = [c.number, c.date, c.note]
                  .filter { !$0.isEmpty }.joined(separator: " ")
                ocrMsg = "✅ 已复制整行"
              }
              Button("编辑") {
                editing = c; editNumber = c.number; editNote = c.note
                editDay = df.date(from: c.date) ?? Date()
              }
              Button("删除", role: .destructive) { items.removeAll { $0.id == c.id }; persist() }
            }
          }
          .onDelete { idx in
            let ids = idx.map { filtered[$0].id }
            items.removeAll { ids.contains($0.id) }; persist()
          }
          HStack(spacing: 18) {
            Button("复制全部（CSV）") {
              UIPasteboard.general.string = exportText; ocrMsg = "✅ CSV 已复制（共 \(items.count) 个）"
            }
            Button("导出CSV文件") {
              let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("containers.csv")
              // BOM 防 Excel 打开中文表头/备注乱码（与油管家 CSV 同口径）
              if DMExport.writeVerified(Data(("\u{FEFF}" + exportText).utf8), to: url) {
                DMExport.deliver(url) { ocrMsg = $0 }
              } else { ocrMsg = "⚠️ CSV 没生成好，请重试" }
            }
          }
          if !ocrMsg.isEmpty { Text(ocrMsg).font(.caption).foregroundColor(.gray) }
        }
      }
    }
    .onChange(of: picked) { item in
      Task { await recognize(item) }
    }
    .sheet(item: $editing) { e in
      NavigationView {
        Form {
          TextField("集装箱编号", text: $editNumber).autocapitalization(.allCharacters).autocorrectionDisabled()
          DatePicker("录入日期", selection: $editDay, displayedComponents: .date)
          TextField("备注", text: $editNote)
        }
        .navigationTitle("编辑集装箱")
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("取消") { editing = nil } }
          ToolbarItem(placement: .confirmationAction) {
            Button("保存") {
              if let i = items.firstIndex(where: { $0.id == e.id }) {
                items[i].number = editNumber.trimmingCharacters(in: .whitespaces).uppercased()
                items[i].date = df.string(from: editDay)
                items[i].note = editNote
                persist()
              }
              editing = nil
            }
          }
        }
      }
    }
  }

  func persist() {
    if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: "hq-containers") }
  }

  func recognize(_ item: PhotosPickerItem?) async {
    guard let item = item,
          let data = try? await item.loadTransferable(type: Data.self),
          let img = UIImage(data: data),
          let cg = img.cgImage else { return }
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.usesLanguageCorrection = false
    let handler = VNImageRequestHandler(cgImage: cg, options: [:])
    do {
      try handler.perform([req])
      let texts = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      let joined = texts.joined(separator: " ").uppercased()
        .replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
      if let m = joined.range(of: "[A-Z]{4}[0-9]{7}", options: .regularExpression) {
        await MainActor.run {
          number = String(joined[m])
          ocrMsg = "识别到编号已填入，核对无误再点保存。"
        }
      } else {
        await MainActor.run { ocrMsg = "没识别到编号，手动输入吧。" }
      }
    } catch {
      await MainActor.run { ocrMsg = "识别失败，手动输入吧。" }
    }
  }
}
