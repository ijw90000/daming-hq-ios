import SwiftUI

// ---------- 远程模块架构（主人新规 2027-01-02） ----------
// 新增/修改模块不要主人更新 App：模块清单、入口、页面/数据接口服务端控制。
// 清单固定地址 https://dm.vi.gs/modules/manifest.json，App 启动/回前台/下拉拉取，
// 缓存首显弱网不白屏；服务端增删改模块后 App 下次拉取即出现/消失，免发版免借电脑。
// 安全口径（不回退）：清单只认 dm.vi.gs 固定地址；模块 url/dataUrl 只认 https 且
// 主机在 vi.gs 域内（精确子域校验防后缀仿冒）；id 白名单字符集、条数/长度限量；
// 远程页走既有 HQWebPage 受控容器（白名单外链接弹确认显 host），不注入任何凭据/令牌；
// 原生模板页只渲染 JSON 文本字段，不执行远程代码。清单签名：服务端清单与页面同源
// dm.vi.gs（Cloudflare 托管，部署权限即签名等价物），客户端再做 schema 毒化校验，
// 不合格清单不覆盖缓存、不上屏。
// 现有远程清单统一进本口径：合照 group/manifest.json、办公室 office/manifest.json、
// 姐妹互联以 kind=builtin 条目登记在模块清单里（入口显隐/排序服务端控制，
// 页面仍原生渲染各自清单），后续新模块优先 kind=template（原生模板+数据接口）
// 或 kind=web（受控网页），不再为加模块发新版。
struct HQRemoteModule: Decodable, Identifiable, Equatable {
  let id: String
  let title: String
  let subtitle: String?
  let icon: String?
  let section: String?
  let order: Int?
  let enabled: Bool?
  let kind: String // web | template | builtin
  let url: String?
  let dataUrl: String?
  let target: String? // builtin: group-photo | office | sisters
  let badge: String?
}
struct HQRemoteManifest: Decodable {
  let version: Int
  let updatedAt: String?
  let modules: [HQRemoteModule]
}

enum HQRemoteModules {
  static let manifestURL = "https://dm.vi.gs/modules/manifest.json"
  static let cacheKey = "hq-remote-modules-cache"
  static let builtinTargets: Set<String> = ["group-photo", "office", "sisters"]

  static func ownHTTPS(_ s: String?) -> URL? {
    guard let s, let u = URL(string: s), u.scheme == "https", let h = u.host,
          HQSecurity.isOwnDomain(h) else { return nil }
    return u
  }
  // schema 毒化校验：任一条不合格整份清单拒绝（不覆盖缓存），与 team.json 同口径
  static func validate(_ m: HQRemoteManifest) -> [HQRemoteModule]? {
    guard m.version >= 1, m.modules.count <= 100 else { return nil }
    var seen: Set<String> = []
    for it in m.modules {
      guard it.id.range(of: "^[A-Za-z0-9_-]{1,40}$", options: .regularExpression) != nil,
            !seen.contains(it.id),
            !it.title.isEmpty, it.title.count <= 30,
            (it.subtitle?.count ?? 0) <= 60, (it.icon?.count ?? 0) <= 4,
            (it.section?.count ?? 0) <= 20, (it.badge?.count ?? 0) <= 10
      else { return nil }
      seen.insert(it.id)
      switch it.kind {
      case "web": guard ownHTTPS(it.url) != nil else { return nil }
      case "template": guard ownHTTPS(it.dataUrl) != nil else { return nil }
      case "builtin":
        guard let t = it.target, builtinTargets.contains(t) else { return nil }
      default: return nil
      }
    }
    return m.modules.filter { $0.enabled != false }
      .sorted { ($0.order ?? 999, $0.id) < ($1.order ?? 999, $1.id) }
  }
  static func cached() -> [HQRemoteModule] {
    guard let d = UserDefaults.standard.data(forKey: cacheKey),
          let m = try? JSONDecoder().decode(HQRemoteManifest.self, from: d),
          let v = validate(m) else {
      UserDefaults.standard.removeObject(forKey: cacheKey) // 毒缓存清掉不复活
      return []
    }
    return v
  }
  static func fetch() async -> [HQRemoteModule]? {
    guard let u = URL(string: manifestURL) else { return nil }
    var req = URLRequest(url: u)
    req.cachePolicy = .reloadIgnoringLocalCacheData
    req.timeoutInterval = 15
    guard let (d, r) = try? await URLSession.shared.data(for: req),
          (r as? HTTPURLResponse)?.statusCode == 200, d.count <= 512 * 1024,
          let m = try? JSONDecoder().decode(HQRemoteManifest.self, from: d),
          let v = validate(m) else { return nil }
    UserDefaults.standard.set(d, forKey: cacheKey)
    return v
  }
}

@MainActor
final class HQRemoteModuleStore: ObservableObject {
  @Published var modules: [HQRemoteModule] = HQRemoteModules.cached()
  @Published var loaded = false
  private var lastFetch = Date.distantPast
  func load(force: Bool = false) async {
    if !force, Date().timeIntervalSince(lastFetch) < 300 { return } // 5 分钟降频
    lastFetch = Date()
    if let v = await HQRemoteModules.fetch() { modules = v }
    loaded = true
  }
}

// 首页「远程模块」区：入口全由清单决定，服务端加模块这里自动多一个入口
struct HQRemoteModulesSection: View {
  @ObservedObject var store: HQAlignStore
  @StateObject private var remote = HQRemoteModuleStore()
  @State private var open: HQRemoteModule?
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("🧩 远程模块").font(.system(size: 17 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
        Spacer()
        Text(remote.modules.isEmpty ? "服务端清单" : "\(remote.modules.count) 个 · 服务端更新免装新版")
          .font(.system(size: 11 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.55))
      }
      if remote.modules.isEmpty {
        Text(remote.loaded
             ? "远程清单暂未拉到（dm.vi.gs/modules/manifest.json），拉到后新模块自动出现在这里，不用更新 App。"
             : "拉取远程模块清单中…")
          .font(.system(size: 12 * HQ_FS())).foregroundColor(HQ_TEXT.opacity(0.6))
      } else {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
          ForEach(remote.modules) { m in
            Button { open = m } label: {
              VStack(spacing: 6) {
                Text(m.icon ?? "🧩").font(.system(size: 30 * HQ_FS())).frame(height: 44)
                Text(m.title).font(.system(size: 13 * HQ_FS(), weight: .semibold))
                  .foregroundColor(HQ_TEXT).lineLimit(1)
                Text(m.badge ?? m.subtitle ?? "远程")
                  .font(.system(size: 10 * HQ_FS())).foregroundColor(HQ_ACCENT).lineLimit(1)
              }
              .frame(maxWidth: .infinity).padding(.vertical, 14)
              .background(HQ_CARD)
              .overlay(RoundedRectangle(cornerRadius: 16).stroke(HQ_GOLD.opacity(0.35), lineWidth: 1))
              .cornerRadius(16)
            }.buttonStyle(.plain)
          }
        }
      }
    }
    .task { await remote.load() }
    .refreshable { await remote.load(force: true) }
    .fullScreenCover(item: $open) { m in
      HQRemoteModulePage(module: m, store: store)
    }
  }
}

struct HQRemoteModulePage: View {
  let module: HQRemoteModule
  @ObservedObject var store: HQAlignStore
  @Environment(\.dismiss) var dismiss
  var body: some View {
    switch module.kind {
    case "web":
      // 受控网页容器：白名单外确认、不注入凭据（HQWebPage 既有口径）
      HQWebPage(product: HQProduct(id: "remote-" + module.id, name: module.title,
                                    icon: module.icon ?? "🧩", kind: "web",
                                    url: module.url ?? "", note: "远程模块"))
    case "builtin":
      VStack(spacing: 0) {
        HStack {
          Button("‹ 总部") { dismiss() }
            .foregroundColor(HQ_ACCENT).font(.system(size: 16 * HQ_FS(), weight: .semibold))
          Spacer()
          Text(module.title).foregroundColor(HQ_TEXT)
            .font(.system(size: 17 * HQ_FS(), weight: .bold))
          Spacer()
          Text("远程入口").foregroundColor(HQ_TEXT.opacity(0.5))
            .font(.system(size: 12 * HQ_FS()))
        }.padding(.horizontal, 16).padding(.vertical, 12).background(HQ_BG1)
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 18) {
            if module.target == "group-photo" {
              HQGroupPhotoHeroSection(memberCount: store.team?.members.count ?? 0)
            } else if module.target == "office" {
              HQOfficeSection(store: store)
            } else {
              HQGroupPhotosSection(memberCount: store.team?.members.count ?? 0)
            }
          }.padding(18)
        }
        .background(LinearGradient(colors: [HQ_BG1, HQ_BG2], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
      }.background(HQ_BG2.ignoresSafeArea())
    default:
      HQRemoteTemplatePage(module: module)
    }
  }
}

// 原生模板页：服务端给数据接口 JSON，壳只渲染文本行（不执行远程代码）
struct HQRemoteTemplateData: Decodable {
  struct Row: Decodable, Identifiable {
    var id: String { title + "|" + (subtitle ?? "") + "|" + (value ?? "") }
    let title: String
    let subtitle: String?
    let value: String?
    let url: String?
  }
  struct Section: Decodable, Identifiable {
    var id: String { title }
    let title: String
    let rows: [Row]
  }
  let title: String?
  let subtitle: String?
  let sections: [Section]
}
struct HQRemoteTemplatePage: View {
  let module: HQRemoteModule
  @Environment(\.dismiss) var dismiss
  @State private var data: HQRemoteTemplateData?
  @State private var msg = "拉取数据中…"
  @State private var openWeb: HQRemoteModule?
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("‹ 总部") { dismiss() }
          .foregroundColor(HQ_ACCENT).font(.system(size: 16 * HQ_FS(), weight: .semibold))
        Spacer()
        Text(data?.title ?? module.title).foregroundColor(HQ_TEXT)
          .font(.system(size: 17 * HQ_FS(), weight: .bold)).lineLimit(1)
        Spacer()
        Button("刷新") { Task { await load() } }
          .foregroundColor(HQ_ACCENT).font(.system(size: 15 * HQ_FS()))
      }.padding(.horizontal, 16).padding(.vertical, 12).background(HQ_BG1)
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 16) {
          if let sub = data?.subtitle ?? module.subtitle, !sub.isEmpty {
            Text(sub).foregroundColor(HQ_TEXT.opacity(0.7))
              .font(.system(size: 13 * HQ_FS()))
          }
          if let data {
            ForEach(data.sections.prefix(50)) { sec in
              Text(sec.title).font(.system(size: 16 * HQ_FS(), weight: .bold)).foregroundColor(HQ_TEXT)
              ForEach(sec.rows.prefix(200)) { row in
                Button {
                  // 行链接只认 vi.gs 域内 https，走受控容器；域外不打开不明示跳转
                  if HQRemoteModules.ownHTTPS(row.url) != nil {
                    openWeb = HQRemoteModule(
                      id: module.id + "-row", title: row.title, subtitle: nil, icon: nil,
                      section: nil, order: nil, enabled: nil, kind: "web",
                      url: row.url, dataUrl: nil, target: nil, badge: nil)
                  }
                } label: {
                  HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                      Text(row.title).foregroundColor(HQ_TEXT)
                        .font(.system(size: 15 * HQ_FS(), weight: .semibold))
                      if let s = row.subtitle, !s.isEmpty {
                        Text(s).foregroundColor(HQ_TEXT.opacity(0.65))
                          .font(.system(size: 12 * HQ_FS()))
                      }
                    }
                    Spacer()
                    if let v = row.value, !v.isEmpty {
                      Text(v).foregroundColor(HQ_ACCENT)
                        .font(.system(size: 14 * HQ_FS(), weight: .semibold))
                    }
                    if HQRemoteModules.ownHTTPS(row.url) != nil {
                      Text("›").foregroundColor(HQ_TEXT.opacity(0.5))
                    }
                  }.hqCard()
                }.buttonStyle(.plain)
              }
            }
          } else {
            Text(msg).foregroundColor(HQ_TEXT.opacity(0.65))
              .font(.system(size: 13 * HQ_FS()))
          }
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
      }
      .background(LinearGradient(colors: [HQ_BG1, HQ_BG2], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
      .refreshable { await load() }
    }
    .background(HQ_BG2.ignoresSafeArea())
    .task { await load() }
    .fullScreenCover(item: $openWeb) { m in
      HQWebPage(product: HQProduct(id: "remote-" + m.id, name: m.title,
                                    icon: "🧩", kind: "web",
                                    url: m.url ?? "", note: "远程模块"))
    }
  }
  func load() async {
    guard let u = HQRemoteModules.ownHTTPS(module.dataUrl) else {
      msg = "数据接口地址不在 vi.gs 域内，已拦截。"; return
    }
    var req = URLRequest(url: u)
    req.cachePolicy = .reloadIgnoringLocalCacheData
    req.timeoutInterval = 15
    guard let (d, r) = try? await URLSession.shared.data(for: req),
          (r as? HTTPURLResponse)?.statusCode == 200, d.count <= 1024 * 1024,
          let v = try? JSONDecoder().decode(HQRemoteTemplateData.self, from: d),
          v.sections.count <= 50 else {
      msg = "数据拉取失败（弱网或接口未上线），下拉重试；模块入口不受影响。"
      return
    }
    data = v
  }
}
