import SwiftUI
import UIKit
import Foundation
import UniformTypeIdentifiers
import MessageUI

// 大明油管家 iOS v1.0.25：设备档案照片同步显示（云端 photo 字段，v1.0.24 只显示占位图已修）；其余对齐安卓版 v1.0.24
// 五页签 首页/加油/用油/设备/设置（emoji 图标，选中金色指示）；深蓝顶栏 logo+名称+版本+同步状态
// 云端读写走 FUStore（剩余/记录/记用油/记进油/设备档案/同步）；无接口项如实标注，不做假按钮

let FUAPP_VERSION = "1.0.25"

let FUCATEGORIES = ["挖掘机", "装载机", "推土机", "平地机", "压路机", "摊铺机", "自卸车", "大货车",
  "洒水车", "油罐车", "混凝土搅拌车", "混凝土泵车", "汽车吊", "叉车", "皮卡车", "客车",
  "发电机", "空压机", "水泵", "电焊机", "夯机", "照明灯车", "其他"]

// MARK: - 主题（皮肤/字体，设置页点选即时生效、本机保存）

struct FUFuelTheme {
  var primary: Color
  var primaryDark: Color
  var scale: CGFloat
  var bg: Color = Color(red: 238 / 255, green: 241 / 255, blue: 245 / 255)
  var card: Color = .white
  var text: Color = Color(red: 26 / 255, green: 32 / 255, blue: 40 / 255)
  var sub: Color = Color(red: 85 / 255, green: 95 / 255, blue: 107 / 255)
  var border: Color = Color(red: 217 / 255, green: 222 / 255, blue: 229 / 255)
  var inputBorder: Color = Color(red: 185 / 255, green: 196 / 255, blue: 209 / 255)
  var isDark: Bool = false
}

private struct FuelThemeKey: EnvironmentKey {
  static let defaultValue = FUFuelTheme(
    primary: Color(red: 20 / 255, green: 69 / 255, blue: 110 / 255),
    primaryDark: Color(red: 10 / 255, green: 42 / 255, blue: 74 / 255), scale: 1)
}

extension EnvironmentValues {
  var fuelTheme: FUFuelTheme {
    get { self[FuelThemeKey.self] }
    set { self[FuelThemeKey.self] = newValue }
  }
}

func FUthemeFor(skin: String, font: String) -> FUFuelTheme {
  let scale: CGFloat
  switch font {
  case "小": scale = 0.92
  case "大": scale = 1.12
  case "特大": scale = 1.25
  default: scale = 1.0
  }
  // 四皮肤真换色：主色+背景+卡片+文字+边框整套换，曜石暗夜为深色
  switch skin {
  case "翡翠绿":
    return FUFuelTheme(primary: Color(red: 7 / 255, green: 94 / 255, blue: 74 / 255),
                     primaryDark: Color(red: 4 / 255, green: 64 / 255, blue: 50 / 255), scale: scale,
                     bg: Color(red: 233 / 255, green: 243 / 255, blue: 238 / 255),
                     border: Color(red: 196 / 255, green: 220 / 255, blue: 208 / 255),
                     inputBorder: Color(red: 150 / 255, green: 190 / 255, blue: 172 / 255))
  case "曜石暗夜":
    return FUFuelTheme(primary: Color(red: 58 / 255, green: 66 / 255, blue: 82 / 255),
                     primaryDark: Color(red: 18 / 255, green: 20 / 255, blue: 26 / 255), scale: scale,
                     bg: Color(red: 13 / 255, green: 15 / 255, blue: 20 / 255),
                     card: Color(red: 28 / 255, green: 32 / 255, blue: 42 / 255),
                     text: Color(red: 232 / 255, green: 236 / 255, blue: 244 / 255),
                     sub: Color(red: 158 / 255, green: 168 / 255, blue: 184 / 255),
                     border: Color(red: 52 / 255, green: 58 / 255, blue: 72 / 255),
                     inputBorder: Color(red: 74 / 255, green: 82 / 255, blue: 100 / 255),
                     isDark: true)
  case "暖阳橙":
    return FUFuelTheme(primary: Color(red: 194 / 255, green: 84 / 255, blue: 18 / 255),
                     primaryDark: Color(red: 140 / 255, green: 56 / 255, blue: 10 / 255), scale: scale,
                     bg: Color(red: 250 / 255, green: 241 / 255, blue: 231 / 255),
                     border: Color(red: 234 / 255, green: 214 / 255, blue: 192 / 255),
                     inputBorder: Color(red: 214 / 255, green: 176 / 255, blue: 140 / 255))
  default: // 深海蓝金
    return FUFuelTheme(primary: Color(red: 20 / 255, green: 69 / 255, blue: 110 / 255),
                     primaryDark: Color(red: 10 / 255, green: 42 / 255, blue: 74 / 255), scale: scale)
  }
}

extension Color {
  static let fuelGold = Color(red: 224 / 255, green: 164 / 255, blue: 24 / 255)    // #e0a418
  static let fuelBg = Color(red: 238 / 255, green: 241 / 255, blue: 245 / 255)      // #eef1f5
  static let fuelBorder = Color(red: 217 / 255, green: 222 / 255, blue: 229 / 255)  // #d9dee5
  static let fuelRed = Color(red: 192 / 255, green: 57 / 255, blue: 43 / 255)       // #c0392b
  static let fuelSub = Color(red: 85 / 255, green: 95 / 255, blue: 107 / 255)       // #555f6b
  static let fuelSync = Color(red: 215 / 255, green: 230 / 255, blue: 245 / 255)    // #d7e6f5
  static let fuelBarBg = Color(red: 222 / 255, green: 229 / 255, blue: 238 / 255)   // #dee5ee
  static let fuelNoteBg = Color(red: 253 / 255, green: 246 / 255, blue: 216 / 255)  // #fdf6d8
  static let fuelNoteTx = Color(red: 122 / 255, green: 91 / 255, blue: 0)           // #7a5b00
  static let fuelInputBorder = Color(red: 185 / 255, green: 196 / 255, blue: 209 / 255)
}

enum FUSheetKind: String, Identifiable {
  case usage, refuel, adjust, addEquip, dashboard
  var id: String { rawValue }
}

enum FUListSheet: Identifiable {
  case form(FUSheetKind)
  case edit(FURecordEditItem)
  var id: String {
    switch self {
    case .form(let k): return "form-" + k.rawValue
    case .edit(let item): return "edit-" + item.id
    }
  }
}

func FUformSheet(_ kind: FUSheetKind) -> AnyView {
  switch kind {
  case .usage: return AnyView(FUUsageFormView())
  case .refuel: return AnyView(FURefuelFormView())
  case .adjust: return AnyView(FUAdjustFormView())
  case .addEquip: return AnyView(FUEquipFormView())
  case .dashboard: return AnyView(FUDashboardView())
  }
}

// MARK: - 根视图（顶栏 + 五页签底栏，照安卓）

struct FURootView: View {
  @EnvironmentObject var store: FUStore
  @Environment(\.scenePhase) var scenePhase
  @AppStorage("skin") var skin = "深海蓝金"
  @AppStorage("fontSize") var fontSize = "标准"
  @State var tab = 0
  // 已访问页保活（搜索词/设置未保存输入切页不丢），未访问页不提前构建
  @State var visited: Set<Int> = [0]
  let tabs: [(String, String)] = [("🏠", "首页"), ("🛢️", "加油"), ("🚜", "用油"), ("🚗", "设备"), ("⚙️", "设置")]

  var body: some View {
    VStack(spacing: 0) {
      FUTopBar()
      ZStack {
        if tab == 0 || visited.contains(0) {
          FUHomeView().opacity(tab == 0 ? 1 : 0).allowsHitTesting(tab == 0)
            .accessibilityHidden(tab != 0)
        }
        if tab == 1 || visited.contains(1) {
          FURefuelsView().opacity(tab == 1 ? 1 : 0).allowsHitTesting(tab == 1)
            .accessibilityHidden(tab != 1)
        }
        if tab == 2 || visited.contains(2) {
          FUUsagesView().opacity(tab == 2 ? 1 : 0).allowsHitTesting(tab == 2)
            .accessibilityHidden(tab != 2)
        }
        if tab == 3 || visited.contains(3) {
          FUEquipsView().opacity(tab == 3 ? 1 : 0).allowsHitTesting(tab == 3)
            .accessibilityHidden(tab != 3)
        }
        if tab == 4 || visited.contains(4) {
          FUSettingsView().opacity(tab == 4 ? 1 : 0).allowsHitTesting(tab == 4)
            .accessibilityHidden(tab != 4)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .onChange(of: tab) { visited.insert($0) }
      tabBar
    }
    .background(FUthemeFor(skin: skin, font: fontSize).bg.ignoresSafeArea())
    .foregroundColor(FUthemeFor(skin: skin, font: fontSize).text)
    .environment(\.fuelTheme, FUthemeFor(skin: skin, font: fontSize))
    .task {
      // 先显缓存，后台补发队列+同步；之后前台每 3 分钟静默自动同步（弱网不刷屏提示）
      if store.hasKey {
        await store.refresh()
        if store.lowNotifyEnabled { _ = await store.requestLowNotificationAuthorization() }
      }
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 180 * 1_000_000_000)
        if Task.isCancelled { break }
        if store.hasKey && !store.busy { await store.refresh(silent: true) }
      }
    }
    .onChange(of: scenePhase) { phase in
      // 回前台立即补发离线队列+同步（断网期间记的账联网后不用手动点）
      if phase == .active && store.hasKey && !store.busy {
        Task { await store.refresh(silent: true) }
      }
    }
  }

  var tabBar: some View {
    HStack(spacing: 0) {
      ForEach(Array(tabs.enumerated()), id: \.offset) { idx, t in
        Button {
          tab = idx
        } label: {
          VStack(spacing: 2) {
            Rectangle()
              .fill(tab == idx ? Color.fuelGold : Color.clear)
              .frame(height: 3)
            Text(t.0).font(.system(size: 24))
            Text(t.1)
              .font(.system(size: 14, weight: tab == idx ? .bold : .regular))
              .foregroundColor(tab == idx
                ? (FUthemeFor(skin: skin, font: fontSize).isDark ? Color.fuelGold
                   : FUthemeFor(skin: skin, font: fontSize).primary)
                : FUthemeFor(skin: skin, font: fontSize).sub)
          }
          .frame(maxWidth: .infinity)
          .padding(.bottom, 6)
        }
        .buttonStyle(.plain)
      }
    }
    .background(FUthemeFor(skin: skin, font: fontSize).card.ignoresSafeArea(edges: .bottom))
    .overlay(Rectangle().fill(FUthemeFor(skin: skin, font: fontSize).border).frame(height: 1), alignment: .top)
  }
}

struct FULogoImage: View {
  var width: CGFloat = 56
  var body: some View {
    if let img = UIImage(named: "FUIcon") {
      Image(uiImage: img)
        .resizable().scaledToFit()
        .frame(width: width, height: width * 0.78)
    } else {
      Text("🛢️").font(.system(size: width * 0.7))
    }
  }
}

// 设备档案照片：云端 equipments.photo（/photo/<token>.jpg，公开读）优先显示，
// 无照片/加载失败回退拖拉机占位图；URLCache 缓存，列表滚动不重复下载
func FUequipPhotoURL(_ eq: FURow, base: String) -> URL? {
  let ph = (eq["photo"]?.s ?? "").trimmingCharacters(in: .whitespaces)
  guard ph.hasPrefix("/photo/"), ph.hasSuffix(".jpg"), !ph.contains("..") else { return nil }
  return URL(string: base + ph)
}

struct FUEquipPhotoView: View {
  @Environment(\.fuelTheme) var theme
  @EnvironmentObject var store: FUStore
  let eq: FURow
  var size: CGFloat = 76
  var large: Bool = false
  @State private var img: UIImage? = nil
  @State private var failed = false
  var body: some View {
    Group {
      if let img {
        Image(uiImage: img).resizable().scaledToFill()
      } else {
        Text("🚜").font(.system(size: large ? 64 : 40))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(width: large ? nil : size, height: large ? 240 : size)
    .frame(maxWidth: large ? .infinity : nil)
    .background(theme.bg)
    .clipped()
    .cornerRadius(14)
    .overlay(RoundedRectangle(cornerRadius: 14).stroke(theme.border, lineWidth: 1))
    .task(id: eq["photo"]?.s ?? "") {
      img = nil; failed = false
      await load()
    }
  }
  func load() async {
    guard img == nil, !failed, let url = FUequipPhotoURL(eq, base: store.base) else { return }
    var req = URLRequest(url: url)
    req.cachePolicy = .returnCacheDataElseLoad
    req.timeoutInterval = 30
    if let (d, resp) = try? await URLSession.shared.data(for: req),
       (resp as? HTTPURLResponse)?.statusCode == 200, let ui = UIImage(data: d) {
      img = ui
    } else {
      failed = true
    }
  }
}

struct FUTopBar: View {
  @EnvironmentObject var store: FUStore
  @Environment(\.fuelTheme) var theme
  var syncText: String {
    if store.busy { return "同步中…" }
    if !store.hasKey { return "未登录 · 设置页统一账号登录一次" }
    if let t = store.lastRefresh {
      let f = DateFormatter()
      f.dateFormat = "HH:mm:ss"
      let g = DateFormatter()
      g.dateFormat = "HH:mm"
      let pending = store.pendingCount > 0 ? " · 待同步 \(store.pendingCount) 笔" : ""
      if store.pendingCount > 0 || store.truncated {
        return "已同步 \(f.string(from: t))\(pending)"
          + (store.truncated ? " · 数据超上限可能不完整" : "")
      }
      return "已同步 \(f.string(from: t)) · 数据一致 ✓ \(g.string(from: t))"
    }
    if store.pendingCount > 0 { return "离线缓存 · 待同步 \(store.pendingCount) 笔" }
    return "云端已连接"
  }
  var body: some View {
    HStack(alignment: .center, spacing: 10) {
      FULogoImage(width: 58)
      VStack(alignment: .leading, spacing: 1) {
        Text("大明油管家").font(.system(size: 22, weight: .bold)).foregroundColor(.white)
        Text("v\(FUAPP_VERSION)").font(.system(size: 13)).foregroundColor(.fuelSync)
      }
      Spacer()
      Text(syncText).font(.system(size: 13)).foregroundColor(.fuelSync)
        .multilineTextAlignment(.trailing)
    }
    .padding(.horizontal, 14).padding(.vertical, 10)
    .frame(maxWidth: .infinity)
    .background(LinearGradient(colors: [theme.primary, theme.primaryDark],
                               startPoint: .leading, endPoint: .trailing))
    .overlay(Rectangle().fill(Color.fuelGold).frame(height: 3), alignment: .bottom)
  }
}

struct FUPage<Content: View>: View {
  @EnvironmentObject var store: FUStore
  @Environment(\.fuelTheme) var theme
  let content: Content
  init(@ViewBuilder content: () -> Content) { self.content = content() }
  var body: some View {
    ScrollView {
      LazyVStack(spacing: 14) {
        content
        FUFooterView()
      }
      .padding(12)
    }
    .background(theme.bg)
    .foregroundColor(theme.text)
    .refreshable { await store.refresh() }
  }
}

struct FUFooterView: View {
  @Environment(\.fuelTheme) var theme
  var body: some View {
    VStack(spacing: 6) {
      HStack(spacing: 8) {
        Link("🧭 大明产品导航", destination: URL(string: "https://dh.vi.gs")!)
          .font(.system(size: 14, weight: .semibold)).foregroundColor(theme.primary)
        Text("|").foregroundColor(.fuelBorder)
        Text("💬 微信：nftscj")
          .font(.system(size: 14, weight: .semibold)).foregroundColor(theme.primary)
      }
      Text("大明油管家 v\(FUAPP_VERSION)").font(.system(size: 13)).foregroundColor(theme.sub)
    }
    .padding(.vertical, 10)
    .frame(maxWidth: .infinity)
  }
}

// MARK: - 通用组件

struct FUCard<Content: View>: View {
  @Environment(\.fuelTheme) var theme
  let title: String?
  var goldTop = false
  let content: Content
  init(title: String? = nil, goldTop: Bool = false, @ViewBuilder content: () -> Content) {
    self.title = title
    self.goldTop = goldTop
    self.content = content()
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let title {
        Text(title).font(.system(size: 18 * theme.scale, weight: .bold))
      }
      content
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(16)
    .background(theme.card)
    .cornerRadius(16)
    .overlay(RoundedRectangle(cornerRadius: 16).stroke(theme.border, lineWidth: 1))
    .overlay(alignment: .top) {
      if goldTop {
        RoundedRectangle(cornerRadius: 2).fill(Color.fuelGold)
          .frame(height: 4).padding(.horizontal, 10)
      }
    }
    .shadow(color: Color.black.opacity(0.05), radius: 4, y: 2)
  }
}

struct FUPrimaryButton: View {
  @Environment(\.fuelTheme) var theme
  let title: String
  var disabled = false
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      Text(title).font(.system(size: 17 * theme.scale, weight: .semibold))
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity).frame(minHeight: 54)
        .background(LinearGradient(colors: [theme.primary, theme.primaryDark],
                                   startPoint: .top, endPoint: .bottom))
        .foregroundColor(.white)
        .cornerRadius(12)
    }
    .disabled(disabled).opacity(disabled ? 0.5 : 1)
  }
}

struct FUSecondaryButton: View {
  @Environment(\.fuelTheme) var theme
  let title: String
  var disabled = false
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      Text(title).font(.system(size: 17 * theme.scale, weight: .semibold))
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity).frame(minHeight: 54)
        .background(theme.card).foregroundColor(theme.isDark ? Color.fuelGold : theme.primary)
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.isDark ? Color.fuelGold : theme.primary, lineWidth: 2))
    }
    .disabled(disabled).opacity(disabled ? 0.5 : 1)
  }
}

struct FUSmallButton: View {
  @Environment(\.fuelTheme) var theme
  let title: String
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      Text(title).font(.system(size: 15 * theme.scale, weight: .semibold))
        .padding(.horizontal, 14).frame(height: 42)
        .background(theme.card).foregroundColor(theme.isDark ? Color.fuelGold : theme.primary)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.isDark ? Color.fuelGold : theme.primary, lineWidth: 1.5))
    }
    .buttonStyle(.plain)
  }
}

struct FUMsgBar: View {
  @Environment(\.fuelTheme) var theme
  @EnvironmentObject var store: FUStore
  var body: some View {
    if !store.msg.isEmpty {
      Text(store.msg).font(.footnote).foregroundColor(theme.sub)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

// 金边搜索框（照安卓）
struct FUGoldSearchField: View {
  @Environment(\.fuelTheme) var theme
  let placeholder: String
  @Binding var text: String
  var body: some View {
    HStack(spacing: 8) {
      Text("🔍").font(.system(size: 18))
      TextField(placeholder, text: $text)
        .font(.system(size: 17))
        .autocorrectionDisabled().textInputAutocapitalization(.never)
      if !text.isEmpty {
        Button { text = "" } label: {
          Image(systemName: "xmark.circle.fill").foregroundColor(theme.sub)
        }
        .buttonStyle(.plain)
      }
    }
    .padding(.horizontal, 14).frame(height: 58)
    .background(theme.card).cornerRadius(14)
    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.fuelGold, lineWidth: 2.5))
  }
}

// 普通输入框（照安卓设置页）
struct FUFuelField: View {
  @Environment(\.fuelTheme) var theme
  let placeholder: String
  @Binding var text: String
  var keyboard: UIKeyboardType = .default
  var secure = false
  var body: some View {
    Group {
      if secure {
        SecureField(placeholder, text: $text)
      } else {
        TextField(placeholder, text: $text)
      }
    }
    .font(.system(size: 16))
    .autocorrectionDisabled().textInputAutocapitalization(.never)
    .keyboardType(keyboard)
    .padding(.horizontal, 12).frame(height: 54)
    .background(theme.card).cornerRadius(10)
    .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.inputBorder, lineWidth: 1.5))
  }
}

struct FUFieldLabel: View {
  let text: String
  var body: some View {
    Text(text).font(.system(size: 15, weight: .semibold))
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct FURecordRow: View {
  @Environment(\.fuelTheme) var theme
  let title: String
  let sub: String
  var note: String = ""
  var extra: String = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title).font(.system(size: 17 * theme.scale, weight: .bold))
      if !sub.isEmpty {
        Text(sub).font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
      }
      if !note.isEmpty {
        Text("备注：" + note).font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
      }
      if !extra.isEmpty {
        Text(extra).font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct FUItemCard<Content: View>: View {
  @Environment(\.fuelTheme) var theme
  let content: Content
  init(@ViewBuilder content: () -> Content) { self.content = content() }
  var body: some View {
    content
      .padding(.horizontal, 16).padding(.vertical, 14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(theme.card)
      .cornerRadius(16)
      .overlay(RoundedRectangle(cornerRadius: 16).stroke(theme.border, lineWidth: 1))
      .shadow(color: Color.black.opacity(0.04), radius: 3, y: 1)
  }
}

struct FUEmptyText: View {
  @Environment(\.fuelTheme) var theme
  let text: String
  var body: some View {
    Text(text).foregroundColor(theme.sub)
      .frame(maxWidth: .infinity).padding(.vertical, 18)
  }
}

struct FUNoteBox: View {
  @Environment(\.fuelTheme) var theme
  let text: String
  var body: some View {
    Text(text).foregroundColor(.fuelNoteTx)
      .font(.system(size: 15))
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 12).padding(.vertical, 10)
      .background(Color.fuelNoteBg).cornerRadius(10)
      .overlay(RoundedRectangle(cornerRadius: 10)
        .stroke(Color(red: 236 / 255, green: 210 / 255, blue: 122 / 255), lineWidth: 1))
  }
}

struct FUViewHead: View {
  @Environment(\.fuelTheme) var theme
  let title: String
  let buttonTitle: String
  let action: () -> Void
  var body: some View {
    HStack(spacing: 10) {
      Text(title).font(.system(size: 24 * theme.scale, weight: .heavy))
      Spacer()
      Button(action: action) {
        Text(buttonTitle).font(.system(size: 17 * theme.scale, weight: .semibold))
          .padding(.horizontal, 20).frame(height: 56)
          .background(LinearGradient(colors: [theme.primary, theme.primaryDark],
                                     startPoint: .top, endPoint: .bottom))
          .foregroundColor(.white)
          .cornerRadius(12)
      }
      .buttonStyle(.plain)
    }
    .padding(.vertical, 4)
  }
}

// MARK: - 记录文案（照安卓截图口径）

func FUaiLine(_ r: FURow) -> String {
  let op = r["sourceOperator"]?.s ?? ""
  return op.isEmpty ? "" : "AI代录：" + op
}

func FUreadingText(_ u: FURow) -> String {
  if let km = u["km"]?.n { return "\(FUfmtL(km)) km" }
  if let h = u["hours"]?.n { return "\(FUfmtL(h))H" }
  return ""
}

func FUusageSub(_ u: FURow) -> String {
  var parts = [String((u["time"]?.s ?? "").prefix(10))]
  let catPlate = [u["category"]?.s ?? "", u["plate"]?.s ?? ""]
    .filter { !$0.isEmpty }.joined(separator: " ")
  if !catPlate.isEmpty { parts.append(catPlate) }
  let rd = FUreadingText(u)
  if !rd.isEmpty { parts.append(rd) }
  let tags = FULEDGERS.filter { FUledgersOf(u).contains($0) }
  if tags != ["自用"] { parts.append(tags.joined(separator: "+")) }
  if let mb = u["meterBefore"]?.n, let ma = u["meterAfter"]?.n {
    parts.append("油表 \(FUfmtL(mb))→\(FUfmtL(ma))")
  }
  return parts.filter { !$0.isEmpty }.joined(separator: " · ")
}

func FUrefuelSub(_ r: FURow) -> String {
  let bol = r["bol"]?.s ?? ""
  let before = r["meterBefore"]?.n.map { FUfmtL($0) } ?? "—"
  let after = r["meterAfter"]?.n.map { FUfmtL($0) } ?? "—"
  return "\(FUfmtTime(r["time"]?.s ?? "")) · BOL \(bol.isEmpty ? "—" : bol) · 油表 \(before) → \(after)"
}

// 账目归类：A4 分表标签 ledgers（自用/监理及外部/87KM，一笔可多选，默认自用）
func FUaccountsOf(_ u: FURow) -> Set<String> { FUledgersOf(u) }

// 拼音搜索：把含汉字的字段转成「全拼连写 首字母连写」一并进搜索串，
// 如挖掘机 -> "wajueji wjj"、发电机 -> "fadianji fdj"，原文匹配保留不变。
// 结果按原文缓存（设备名/类别/供应商等重复值多，列表每帧过滤不重复转换）；
// 纯 ASCII 字段（车牌/日期/数字）不转换。搜索都在视图层主线程调用，缓存无需加锁。
private var FUpinyinCache: [String: String] = [:]
func FUpinyinSearchText(_ s: String) -> String {
  if let hit = FUpinyinCache[s] { return hit }
  var out = ""
  let hasCJK = s.unicodeScalars.contains {
    (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value)
  }
  if hasCJK {
    let ms = NSMutableString(string: s)
    _ = CFStringTransform(ms, nil, kCFStringTransformMandarinLatin, false)
    _ = CFStringTransform(ms, nil, kCFStringTransformStripDiacritics, false)
    // 转写结果按音节空格分隔（混排的英文/数字片段也成一段，如小松PC200 -> xiao song pc200）
    let syllables = (ms as String).lowercased()
      .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    let full = syllables.joined()
    let initials = syllables.compactMap { $0.first }.map { String($0) }.joined()
    out = [full, initials].filter { !$0.isEmpty }.joined(separator: " ")
  }
  if FUpinyinCache.count > 2000 { FUpinyinCache.removeAll() }
  FUpinyinCache[s] = out
  return out
}

func FUrowMatches(_ r: FURow, query: String, keys: [String]) -> Bool {
  let q = query.trimmingCharacters(in: .whitespaces).lowercased()
  if q.isEmpty { return true }
  let tokens = q.split(separator: " ").map(String.init)
  var hay: [String] = []
  func addText(_ s: String) {
    if s.isEmpty { return }
    hay.append(s.lowercased())
    let py = FUpinyinSearchText(s)
    if !py.isEmpty { hay.append(py) }
  }
  for k in keys {
    if let v = r[k] {
      addText(v.s)
      for item in v.a { addText(item.s) }  // 别名等数组字段也要能搜（含拼音）
      if let n = v.n { hay.append(FUfmtL(n).replacingOccurrences(of: ",", with: "")); hay.append("\(FUfmtL(n))l") }
    }
  }
  let joined = hay.joined(separator: " ")
  return tokens.allSatisfy { joined.contains($0.replacingOccurrences(of: ",", with: "")) }
}

// MARK: - 首页

struct FUHomeView: View {
  @EnvironmentObject var store: FUStore
  @Environment(\.fuelTheme) var theme
  @State var sheet: FUListSheet? = nil
  @State var globalQuery = ""
  @State var monthKey = ""

  var body: some View {
    FUPage {
      // 全局搜索
      FUCard(goldTop: true) {
        Text("🔍 全局搜索").font(.system(size: 19 * theme.scale, weight: .bold))
        FUGoldSearchField(placeholder: "搜车牌 / 机型 / 机型+车牌 / 日期 / 升数 / 供应商 / 经手人 / 拼音", text: $globalQuery)
        Text("输入即搜全部台账（设备 / 用油 / 来油 / 校准）：可搜车牌（含尾号如 135）、机型（类别/设备名）、机型+车牌（空格分隔、顺序不限，如「挖掘机 小松」）、日期（如 2026-11-27、11-27）、升数带单位（如 135L、18000L）、供应商、经手人；支持拼音全拼/首字母（如 wajueji、fdj）。")
          .font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
        if !globalQuery.trimmingCharacters(in: .whitespaces).isEmpty {
          let results = globalResults()
          if results.isEmpty {
            FUEmptyText(text: store.hasKey ? "没有搜到相关台账" : "先到设置页统一账号登录并同步")
          }
          ForEach(Array(results.enumerated()), id: \.offset) { idx, item in
            FURecordRow(title: item.0, sub: item.1, note: item.2)
            if idx < results.count - 1 { Divider() }
          }
        }
      }

      // 油罐卡
      FUCard(goldTop: true) {
        Text("CRCEG 1号罐 · 容量 \(FUfmtL(store.tankCapacity)) L")
          .font(.system(size: 16 * theme.scale)).foregroundColor(theme.sub)
        HStack(alignment: .firstTextBaseline, spacing: 4) {
          Text(store.hasKey ? FUfmtL(store.remaining) : "—")
            .font(.system(size: 46 * theme.scale, weight: .heavy)).foregroundColor(theme.primary)
          Text("L").font(.system(size: 20)).foregroundColor(theme.sub)
        }
        GeometryReader { geo in
          ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 7).fill(Color.fuelBarBg)
            RoundedRectangle(cornerRadius: 7)
              .fill(LinearGradient(colors: [theme.primary, Color.fuelGold],
                                   startPoint: .leading, endPoint: .trailing))
              .frame(width: geo.size.width * CGFloat(max(0, min(1, store.remaining / store.tankCapacity))))
          }
        }
        .frame(height: 14)
        if store.hasKey && store.isLow {
          Text("⚠ 低油预警：当前剩余 \(FUfmtL(store.remaining)) L，已不高于提醒值 \(FUfmtL(store.threshold)) L，请尽快安排送油！")
            .font(.system(size: 18 * theme.scale, weight: .heavy)).foregroundColor(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 14)
            .background(Color.fuelRed).cornerRadius(10)
        }
        if store.hasKey {
          if let est = estimateText() {
            FUNoteBox(text: est)
          }
          if store.adjusts.isEmpty {
            FUNoteBox(text: "尚无盘点校准记录，请做一次「盘点校准」对齐实际存量。")
          }
        } else {
          FUNoteBox(text: "还没登录：到「设置」页用统一账号登录一次，之后打开即已登录。")
        }
        HStack(spacing: 10) {
          FUPrimaryButton(title: "+ 记一笔用油") { sheet = .form(.usage) }
          FUSecondaryButton(title: "+ 油罐加油") { sheet = .form(.refuel) }
        }
        HStack(spacing: 10) {
          FUSecondaryButton(title: "盘点校准") { sheet = .form(.adjust) }
          FUSecondaryButton(title: store.busy ? "同步中…" : "立即同步",
                          disabled: store.busy || !store.hasKey) {
            Task { await store.refresh() }
          }
        }
        if store.pendingCount > 0 {
          FUNoteBox(text: "离线待同步 \(store.pendingCount) 笔：已存本机队列，联网后点「立即同步」自动补发，服务端判重不会重复记。")
        }
        FUMsgBar()
      }

      // 用油排行榜仪表盘
      FUCard(title: "用油排行榜仪表盘") {
        Text("按设备用油升数排行，可切本月/近30天/全部与账目筛选，点某台打开它的档案与导出。")
          .font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
        FUPrimaryButton(title: "打开仪表盘") { sheet = .form(.dashboard) }
      }

      // 月度分账汇总
      FUCard(title: "月度分账汇总") {
        Menu {
          ForEach(monthOptions(), id: \.self) { m in
            Button(monthLabel(m)) { monthKey = m }
          }
        } label: {
          HStack {
            Text(monthLabel(currentMonthKey())).font(.system(size: 17)).foregroundColor(theme.text)
            Spacer()
            Image(systemName: "chevron.up.chevron.down").foregroundColor(theme.sub)
          }
          .padding(.horizontal, 14).frame(height: 56)
          .background(theme.card).cornerRadius(12)
          .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.inputBorder, lineWidth: 1.5))
        }
        let s = monthlySummary()
        summaryRow("自用", s.0, s.1)
        Divider()
        summaryRow("监理及外部", s.2, s.3)
        Divider()
        summaryRow("87KM", s.4, s.5)
        Divider()
        summaryRow("总计", s.6, s.7)
        Text("一笔可同时记多个账，各账分别统计；总计按不重复笔数算。")
          .font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
      }

      // 最近记录
      FUCard(title: "最近记录") {
        let recent = recentRows()
        if recent.isEmpty {
          FUEmptyText(text: store.hasKey ? "暂无记录" : "先到设置页统一账号登录并同步")
        }
        ForEach(Array(recent.enumerated()), id: \.offset) { idx, item in
          FURecordRow(title: item.0, sub: item.1)
          if idx < recent.count - 1 { Divider() }
        }
      }

      // 盘点校准记录
      FUCard(title: "盘点校准记录") {
        let list = store.sortedDesc(store.adjusts)
        if list.isEmpty {
          FUEmptyText(text: "暂无校准记录")
        } else {
          LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(Array(list.enumerated()), id: \.offset) { idx, a in
              Button { sheet = .edit(FURecordEditItem(collection: "adjusts", row: a)) } label: {
                FURecordRow(
                  title: "实测 \(FUfmtL(a["measured"]?.n ?? 0)) L",
                  sub: FUfmtTime(a["time"]?.s ?? "") + " · 系统 \(FUfmtL(a["system"]?.n ?? 0)) L · 差异 \(FUfmtL(a["delta"]?.n ?? 0)) L",
                  note: a["note"]?.s ?? "", extra: FUaiLine(a))
              }
              .buttonStyle(.plain)
              if idx < list.count - 1 { Divider() }
            }
          }
        }
      }
    }
    .sheet(item: $sheet) { item in
      switch item {
      case .form(let kind): FUformSheet(kind)
      case .edit(let edit): FURecordEditView(item: edit)
      }
    }
  }

  func summaryRow(_ name: String, _ liters: Double, _ count: Int) -> some View {
    Text("\(name)：\(FUfmtL(liters)) L · \(count) 笔")
      .font(.system(size: 17 * theme.scale, weight: .bold))
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 4)
  }

  func estimateText() -> String? {
    let cutoff = FUdayString(Date().addingTimeInterval(-30 * 24 * 3600))
    let last30 = store.usages
      .filter { String(($0["time"]?.s ?? "").prefix(10)) >= cutoff }
      .reduce(0) { $0 + ($1["liters"]?.n ?? 0) }
    guard last30 > 0 else { return nil }
    if store.remaining <= 0 {
      return "当前剩余已不高于 0 L，请尽快安排送油并做盘点校准核对。"
    }
    let daily = last30 / 30
    let days = store.remaining / daily
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd"
    f.locale = Locale(identifier: "en_US_POSIX")
    let end = Date().addingTimeInterval(days * 24 * 3600)
    return "按最近30天日均 \(FUfmtL((daily * 10).rounded() / 10)) L 估算，库存还能用约 \(FUfmtL((days * 10).rounded() / 10)) 天，预计 \(f.string(from: end)) 用完"
  }

  func monthOptions() -> [String] {
    var set = Set<String>()
    for u in store.usages {
      let m = String((u["time"]?.s ?? "").prefix(7))
      if m.count == 7 { set.insert(m) }
    }
    set.insert(String(FUdayString(Date()).prefix(7)))
    return set.sorted(by: >)
  }

  func currentMonthKey() -> String {
    monthKey.isEmpty ? String(FUdayString(Date()).prefix(7)) : monthKey
  }

  func monthLabel(_ m: String) -> String {
    let parts = m.split(separator: "-")
    guard parts.count == 2, let mo = Int(parts[1]) else { return m }
    return "\(parts[0])年\(mo)月"
  }

  // (自用L, 自用笔, 监理L, 监理笔, 87KML, 87KM笔, 总L, 总笔)
  func monthlySummary() -> (Double, Int, Double, Int, Double, Int, Double, Int) {
    let mk = currentMonthKey()
    var selfL = 0.0, supL = 0.0, kmL = 0.0, totL = 0.0
    var selfC = 0, supC = 0, kmC = 0, totC = 0
    for u in store.usages where String((u["time"]?.s ?? "").prefix(7)) == mk {
      let liters = u["liters"]?.n ?? 0
      let acc = FUaccountsOf(u)
      if acc.contains("自用") { selfL += liters; selfC += 1 }
      if acc.contains("监理及外部") { supL += liters; supC += 1 }
      if acc.contains("87KM") { kmL += liters; kmC += 1 }
      totL += liters; totC += 1
    }
    return (selfL, selfC, supL, supC, kmL, kmC, totL, totC)
  }

  func recentRows() -> [(String, String)] {
    var rows: [(String, String, String)] = []
    for r in store.refuels {
      let bol = r["bol"]?.s ?? ""
      var sub = String((r["time"]?.s ?? "").prefix(10)) + " · BOL " + (bol.isEmpty ? "—" : bol)
      let ai = FUaiLine(r)
      if !ai.isEmpty { sub += " · " + ai }
      rows.append((r["time"]?.s ?? "",
                   "[加油] \(r["supplier"]?.s ?? "") 加油 \(FUfmtL(r["liters"]?.n ?? 0)) L", sub))
    }
    for u in store.usages {
      var parts = [String((u["time"]?.s ?? "").prefix(10))]
      if let p = u["plate"]?.s, !p.isEmpty { parts.append(p) }
      let rd = FUreadingText(u)
      if !rd.isEmpty { parts.append(rd) }
      let ai = FUaiLine(u)
      if !ai.isEmpty { parts.append(ai) }
      rows.append((u["time"]?.s ?? "",
                   "[用油] \(u["equipName"]?.s ?? "") 用油 \(FUfmtL(u["liters"]?.n ?? 0)) L",
                   parts.filter { !$0.isEmpty }.joined(separator: " · ")))
    }
    return rows.sorted { $0.0 > $1.0 }.prefix(8).map { ($0.1, $0.2) }
  }

  func globalResults() -> [(String, String, String)] {
    // 每类最多 8 条，避免用油命中占满、设备/加油结果被截没；截断明示
    var out: [(String, String, String)] = []
    var truncated = false
    let keys = ["equipName", "name", "plate", "category", "aliases", "ledgers", "time", "liters",
                "supplier", "handler", "sourceOperator", "bol", "note", "purpose"]
    func collect<T>(_ rows: [T], _ make: (T) -> (String, String, String)) {
      if rows.count > 8 { truncated = true }
      out += rows.prefix(8).map(make)
    }
    collect(store.sortedDesc(store.usages).filter { FUrowMatches($0, query: globalQuery, keys: keys) }) { u in
      ("[用油] \(u["equipName"]?.s ?? "") 用油 \(FUfmtL(u["liters"]?.n ?? 0)) L",
       FUusageSub(u), u["note"]?.s ?? "")
    }
    collect(store.sortedDesc(store.refuels).filter { FUrowMatches($0, query: globalQuery, keys: keys) }) { r in
      ("[加油] \(r["supplier"]?.s ?? "") 加油 \(FUfmtL(r["liters"]?.n ?? 0)) L",
       FUrefuelSub(r), r["note"]?.s ?? "")
    }
    collect(store.sortedDesc(store.adjusts).filter { FUrowMatches($0, query: globalQuery, keys: keys + ["measured"]) }) { a in
      ("[校准] 实测 \(FUfmtL(a["measured"]?.n ?? 0)) L", FUfmtTime(a["time"]?.s ?? ""), a["note"]?.s ?? "")
    }
    collect(store.equipments.filter { FUrowMatches($0, query: globalQuery, keys: keys) }) { e in
      ("[设备] \(e["name"]?.s ?? "")\((e["plate"]?.s ?? "").isEmpty ? "" : "（\(e["plate"]?.s ?? "")）")",
       e["category"]?.s ?? "", "")
    }
    if truncated {
      out.append(("…结果较多，每类只显示前 8 条，请加关键词缩小范围", "", ""))
    }
    return out
  }
}

// MARK: - 用油排行榜仪表盘

struct FUDashboardView: View {
  @EnvironmentObject var store: FUStore
  @Environment(\.fuelTheme) var theme
  @State var range = "本月"
  @State var account = "全部账目"
  struct DetailItem: Identifiable { let id = UUID(); let eq: FURow }
  @State var detailItem: DetailItem? = nil

  var body: some View {
    VStack(spacing: 0) {
      FUSheetHead(title: "用油排行榜仪表盘").padding(16)
      ScrollView {
        LazyVStack(spacing: 14) {
          FUCard(title: "库存与用量") {
            let stats = dashboardStats()
            HStack(spacing: 10) {
              statBox("剩余库存", store.hasKey ? "\(FUfmtL(store.remaining)) L" : "—")
              statBox("可用天数", stats.days.map { "约 \(FUfmtL($0)) 天" } ?? "—")
            }
            HStack(spacing: 10) {
              statBox("本月总用油", "\(FUfmtL(stats.monthLiters)) L")
              statBox("日均用量（近30天）", "\(FUfmtL(stats.daily)) L")
            }
          }
          FUCard {
            Picker("时间", selection: $range) {
              ForEach(["本月", "近30天", "全部"], id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("账目", selection: $account) {
              ForEach(["全部账目", "自用", "监理及外部", "87KM"], id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.segmented)
            let rows = ranking()
            if rows.isEmpty {
              FUEmptyText(text: store.hasKey ? "该筛选下暂无用油记录" : "先到设置页统一账号登录并同步")
            } else {
              LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(Array(rows.enumerated()), id: \.offset) { idx, item in
                  Button {
                    let eq = store.equipments.first(where: {
                      ($0["name"]?.s ?? "") == item.0
                        && FUnormPlate($0["plate"]?.s ?? "") == FUnormPlate(item.3)
                    }) ?? store.equipments.first(where: { ($0["name"]?.s ?? "") == item.0 })
                    if let eq {
                      detailItem = DetailItem(eq: eq)
                    } else {
                      store.msg = "「\(item.0)」暂无设备档案，记一笔用油后自动建档"
                    }
                  } label: {
                    VStack(alignment: .leading, spacing: 4) {
                      HStack {
                        Text("\(idx + 1). \(item.0)\(item.3.isEmpty ? "" : "（\(item.3)）")")
                          .font(.system(size: 16 * theme.scale, weight: .bold))
                          .foregroundColor(theme.text)
                        Spacer()
                        Text("\(FUfmtL(item.1)) L · \(percentText(item.1, rows)) · \(item.2) 笔")
                          .font(.system(size: 15 * theme.scale, weight: .semibold))
                          .foregroundColor(theme.primary)
                      }
                      GeometryReader { geo in
                        ZStack(alignment: .leading) {
                          RoundedRectangle(cornerRadius: 5).fill(Color.fuelBarBg)
                          RoundedRectangle(cornerRadius: 5)
                            .fill(LinearGradient(colors: [theme.primary, Color.fuelGold],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: geo.size.width * CGFloat(item.1 / max(1, rows.first?.1 ?? 1)))
                        }
                      }
                      .frame(height: 10)
                    }
                  }
                  .buttonStyle(.plain)
                  if idx < rows.count - 1 { Divider() }
                }
                Divider()
                HStack {
                  Text("合计").font(.system(size: 16 * theme.scale, weight: .bold))
                  Spacer()
                  Text("\(FUfmtL(rows.reduce(0) { $0 + $1.1 })) L · 100% · \(rows.reduce(0) { $0 + $1.2 }) 笔")
                    .font(.system(size: 15 * theme.scale, weight: .semibold))
                    .foregroundColor(theme.primary)
                }
              }
            }
            FUMsgBar()
          }
          FUFooterView()
        }
        .padding(12)
      }
    }
    .background(theme.bg.ignoresSafeArea())
    .sheet(item: $detailItem) { item in
      NavigationView { FUEquipDetailView(eq: item.eq) }
        .navigationViewStyle(.stack)
    }
  }

  func statBox(_ label: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(label).font(.system(size: 13 * theme.scale)).foregroundColor(theme.sub)
      Text(value).font(.system(size: 19 * theme.scale, weight: .heavy))
        .foregroundColor(theme.isDark ? Color.fuelGold : theme.primary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(theme.bg).cornerRadius(12)
    .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.border, lineWidth: 1))
  }
  func percentText(_ liters: Double, _ rows: [(String, Double, Int, String)]) -> String {
    let total = rows.reduce(0) { $0 + $1.1 }
    guard total > 0 else { return "0%" }
    return "\(FUfmtL((liters / total * 1000).rounded() / 10))%"
  }
  func dashboardStats() -> (days: Double?, monthLiters: Double, daily: Double) {
    let monthPrefix = String(FUdayString(Date()).prefix(7))
    let cutoff = FUdayString(Date().addingTimeInterval(-30 * 24 * 3600))
    var month = 0.0, last30 = 0.0
    for u in store.usages {
      let t = u["time"]?.s ?? ""
      if String(t.prefix(7)) == monthPrefix { month += u["liters"]?.n ?? 0 }
      if String(t.prefix(10)) >= cutoff { last30 += u["liters"]?.n ?? 0 }
    }
    let daily = last30 / 30
    return (daily > 0 && store.remaining > 0 ? (store.remaining / daily * 10).rounded() / 10 : nil,
            month, (daily * 10).rounded() / 10)
  }

  func ranking() -> [(String, Double, Int, String)] {
    let monthPrefix = String(FUdayString(Date()).prefix(7))
    let cutoff = FUdayString(Date().addingTimeInterval(-30 * 24 * 3600))
    var totals: [String: (String, Double, Int, String)] = [:]  // 键=名|车牌，同名不同车不合并
    for u in store.usages {
      let t = u["time"]?.s ?? ""
      if range == "本月" && String(t.prefix(7)) != monthPrefix { continue }
      if range == "近30天" && String(t.prefix(10)) < cutoff { continue }
      if account != "全部账目" && !FUaccountsOf(u).contains(account) { continue }
      let name = u["equipName"]?.s ?? ""
      if name.isEmpty { continue }
      let plate = u["plate"]?.s ?? ""
      let key = name + "|" + FUnormPlate(plate)
      let cur = totals[key] ?? (name, 0, 0, plate)
      totals[key] = (name, cur.1 + (u["liters"]?.n ?? 0), cur.2 + 1, plate)
    }
    return Array(totals.values).sorted { $0.1 > $1.1 }
  }
}

// MARK: - 加油页

struct FURefuelsView: View {
  @EnvironmentObject var store: FUStore
  @State var sheet: FUListSheet? = nil
  @State var query = ""
  var filtered: [FURow] {
    store.cachedFiltered("refuels", rows: store.refuels, query: query,
      keys: ["supplier", "bol", "time", "liters", "handler", "sourceOperator", "note"])
  }
  var body: some View {
    FUPage {
      FUViewHead(title: "油罐加油记录", buttonTitle: "+ 新增") { sheet = .form(.refuel) }
      FUGoldSearchField(placeholder: "搜供应商 / BOL / 日期 / 升数 / 经手人 / 拼音", text: $query)
      FUMsgBar()
      if filtered.isEmpty {
        FUEmptyText(text: store.hasKey ? "暂无加油记录" : "先到设置页统一账号登录")
      }
      ForEach(Array(filtered.enumerated()), id: \.offset) { _, r in
        Button { sheet = .edit(FURecordEditItem(collection: "refuels", row: r)) } label: {
          FUItemCard {
            FURecordRow(
              title: "\((r["supplier"]?.s ?? "").isEmpty ? "供应商未填" : r["supplier"]?.s ?? "") · \(FUfmtL(r["liters"]?.n ?? 0)) L",
              sub: FUrefuelSub(r), note: r["note"]?.s ?? "", extra: FUaiLine(r))
          }
        }
        .buttonStyle(.plain)
      }
    }
    .sheet(item: $sheet) { item in
      switch item {
      case .form(let kind): FUformSheet(kind)
      case .edit(let edit): FURecordEditView(item: edit)
      }
    }
  }
}

// MARK: - 用油页

struct FUUsagesView: View {
  @EnvironmentObject var store: FUStore
  @State var sheet: FUListSheet? = nil
  @State var query = ""
  var filtered: [FURow] {
    store.cachedFiltered("usages", rows: store.usages, query: query,
      keys: ["equipName", "plate", "category", "aliases", "ledgers", "time", "liters", "handler", "sourceOperator", "note", "purpose"])
  }
  var body: some View {
    FUPage {
      FUViewHead(title: "设备用油记录", buttonTitle: "+ 新增") { sheet = .form(.usage) }
      FUGoldSearchField(placeholder: "搜车牌 / 机型 / 别名 / 机型+车牌 / 日期 / 升数 / 经手人 / 拼音", text: $query)
      FUMsgBar()
      if filtered.isEmpty {
        FUEmptyText(text: store.hasKey ? "暂无用油记录" : "先到设置页统一账号登录")
      }
      Text("点任意一条可编辑/删除（删除需操作密码；编辑需 PIN 登录，无 PIN 只能更正升数）")
        .font(.footnote).foregroundColor(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      ForEach(Array(filtered.enumerated()), id: \.offset) { _, u in
        Button { sheet = .edit(FURecordEditItem(collection: "usages", row: u)) } label: {
          FUItemCard {
            FURecordRow(title: "\(u["equipName"]?.s ?? "") · \(FUfmtL(u["liters"]?.n ?? 0)) L",
                      sub: FUusageSub(u), note: u["note"]?.s ?? "", extra: FUaiLine(u))
          }
        }
        .buttonStyle(.plain)
      }
    }
    .sheet(item: $sheet) { item in
      switch item {
      case .form(let kind): FUformSheet(kind)
      case .edit(let edit): FURecordEditView(item: edit)
      }
    }
  }
}

// MARK: - 设备页

@MainActor func equipUsages(_ store: FUStore, _ eq: FURow) -> [FURow] {
  let eqId = eq["id"]?.s ?? ""
  let name = eq["name"]?.s ?? ""
  let plate = (eq["plate"]?.s ?? "").uppercased()
  let matched = store.usages.filter { u in
    let uId = u["equipId"]?.s ?? ""
    if !eqId.isEmpty && !uId.isEmpty { return uId == eqId }
    let uPlate = (u["plate"]?.s ?? "").uppercased()
    // 两边都有车牌且不同 = 不同车，同名也不串账
    if !plate.isEmpty && !uPlate.isEmpty { return uPlate == plate }
    return !name.isEmpty && (u["equipName"]?.s ?? "") == name
  }
  return store.sortedDesc(matched)
}

func FUequipTitle(_ eq: FURow) -> String {
  let plate = eq["plate"]?.s ?? ""
  return (eq["name"]?.s ?? "") + (plate.isEmpty ? "" : "（\(plate)）")
}

struct FUEquipsView: View {
  @EnvironmentObject var store: FUStore
  @Environment(\.fuelTheme) var theme
  @State var sheet: FUSheetKind? = nil
  @State var query = ""
  var filtered: [FURow] {
    store.cachedFiltered("equips", rows: store.equipments, query: query,
      keys: ["name", "plate", "category", "aliases"], sorted: false)
  }
  var body: some View {
    NavigationView {
      FUPage {
        FUViewHead(title: "设备档案", buttonTitle: "+ 新增设备") { sheet = .addEquip }
        FUGoldSearchField(placeholder: "搜车牌 / 机型 / 别名 / 机型+车牌 / 拼音，如挖掘机 WAJ", text: $query)
        Text("设备档案改名/改类别/改车牌：点设备档案编辑保存，同步该车全部台账；修改单独一条用油记录只改本条，不全局改动。其他名称（别名）在档案编辑里增删，报别名记油/搜索都能对上这台。")
          .font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
          .frame(maxWidth: .infinity, alignment: .leading)
        FUMsgBar()
        if filtered.isEmpty {
          FUEmptyText(text: store.hasKey
            ? "暂无设备档案（点右上角「+ 新增设备」可提前录入，首次记用油也会自动建档）"
            : "先到设置页统一账号登录")
        }
        ForEach(Array(filtered.enumerated()), id: \.offset) { _, eq in
          NavigationLink {
            FUEquipDetailView(eq: eq)
          } label: {
            FUItemCard {
              HStack(alignment: .center, spacing: 14) {
                FUEquipPhotoView(eq: eq)
                FURecordRow(title: FUequipTitle(eq), sub: equipSub(eq))
              }
            }
          }
          .buttonStyle(.plain)
        }
      }
      .navigationBarHidden(true)
    }
    .navigationViewStyle(.stack)
    .sheet(item: $sheet) { kind in FUformSheet(kind) }
  }

  // 类别 · 累计 · 近30天 · 最近日期（照安卓截图）
  func equipSub(_ eq: FURow) -> String {
    store.cachedEquipSub(eq) { computeEquipSub(eq) }
  }
  func computeEquipSub(_ eq: FURow) -> String {
    let rows = equipUsages(store, eq)
    let total = rows.reduce(0) { $0 + ($1["liters"]?.n ?? 0) }
    let cutoff = FUdayString(Date().addingTimeInterval(-30 * 24 * 3600))
    let last30 = rows.filter { String(($0["time"]?.s ?? "").prefix(10)) >= cutoff }
      .reduce(0) { $0 + ($1["liters"]?.n ?? 0) }
    var parts: [String] = []
    if let c = eq["category"]?.s, !c.isEmpty { parts.append(c) }
    let aliases = FUaliasesOf(eq)
    if !aliases.isEmpty { parts.append("其他名称：" + aliases.joined(separator: "、")) }
    parts.append("累计 \(FUfmtL(total)) L")
    parts.append("近30天 \(FUfmtL(last30)) L")
    if let last = rows.first {
      parts.append("最近 " + String((last["time"]?.s ?? "").prefix(10)))
    }
    return parts.joined(separator: " · ")
  }
}

struct FUEquipDetailView: View {
  @Environment(\.fuelTheme) var theme
  @EnvironmentObject var store: FUStore
  let eq: FURow
  @State var shareItem: FUShareItem? = nil
  @State var detailSheet: FUListSheet? = nil
  @State var opAction: (() -> Void)? = nil
  var currentEq: FURow {
    let eqId = eq["id"]?.s ?? ""
    if !eqId.isEmpty, let hit = store.equipments.first(where: { ($0["id"]?.s ?? "") == eqId }) {
      return hit
    }
    let plate = FUnormPlate(eq["plate"]?.s ?? "")
    if !plate.isEmpty, let hit = store.equipments.first(where: {
      FUnormPlate($0["plate"]?.s ?? "") == plate
    }) { return hit }
    return store.equipments.first(where: { ($0["name"]?.s ?? "") == (eq["name"]?.s ?? "") }) ?? eq
  }
  var body: some View {
    let eq = currentEq
    let rows = equipUsages(store, eq)
    let total = rows.reduce(0) { $0 + ($1["liters"]?.n ?? 0) }
    ScrollView {
      LazyVStack(spacing: 14) {
        FUCard {
          HStack(alignment: .center, spacing: 14) {
            FUEquipPhotoView(eq: eq)
            FURecordRow(
              title: FUequipTitle(eq),
              sub: [eq["category"]?.s ?? "",
                    FUaliasesOf(eq).isEmpty ? "" : "其他名称：" + FUaliasesOf(eq).joined(separator: "、"),
                    "累计用油 \(FUfmtL(total)) L", "共 \(rows.count) 笔"]
                .filter { !$0.isEmpty }.joined(separator: " · "),
              note: eq["note"]?.s ?? "")
          }
          if FUequipPhotoURL(eq, base: store.base) != nil {
            FUEquipPhotoView(eq: eq, large: true)
          }
          FUPrimaryButton(title: "编辑设备档案（改名/改类别/改车牌/别名）") { detailSheet = .form(.addEquip) }
          FUSecondaryButton(title: "导出本设备台账 .xlsx（需操作密码）") {
            opAction = {
              DMExport.deliver(exportDeviceCSV(store: store, eq: eq, rows: rows)?.url) { store.msg = $0 }
            }
          }
          FUSecondaryButton(title: "删除设备档案（需操作密码，不删用油台账）") {
            opAction = {
              DMExport.confirm(title: "删除设备档案「\(FUequipTitle(eq))」？",
                message: "只删档案、用油台账保留；删除同步云端（墓碑），断网入队补发。确定？",
                onYes: { Task { _ = await store.deleteRecord(collection: "equipments", row: eq, label: "设备档案") } }
              ) { store.msg = $0 }
            }
          }
          FUMsgBar()
        }
        FUCard(title: "该设备用油记录") {
          if rows.isEmpty { FUEmptyText(text: "暂无用油记录") } else {
            LazyVStack(alignment: .leading, spacing: 10) {
              ForEach(Array(rows.enumerated()), id: \.offset) { idx, u in
                Button { detailSheet = .edit(FURecordEditItem(collection: "usages", row: u)) } label: {
                  FURecordRow(title: "\(u["equipName"]?.s ?? "") · \(FUfmtL(u["liters"]?.n ?? 0)) L",
                            sub: FUusageSub(u), note: u["note"]?.s ?? "", extra: FUaiLine(u))
                }
                .buttonStyle(.plain)
                if idx < rows.count - 1 { Divider() }
              }
            }
          }
        }
        FUFooterView()
      }
      .padding(12)
    }
    .background(theme.bg.ignoresSafeArea())
    .navigationTitle(eq["name"]?.s ?? "设备")
    .navigationBarTitleDisplayMode(.inline)
    .sheet(item: $detailSheet) { item in
      switch item {
      case .form: FUEquipFormView(original: eq)
      case .edit(let edit): FURecordEditView(item: edit)
      }
    }
    .fuOpGate($opAction) { store.msg = $0 } // 密码错/取消回显到本页 FUMsgBar，不哑火
  }
}

// MARK: - 记录编辑 / 删除（点记录打开；删除过操作密码门）

struct FURecordEditItem: Identifiable {
  let collection: String
  let row: FURow
  var id: String { collection + "|" + (row["id"]?.s ?? UUID().uuidString) }
}

struct FURecordEditView: View {
  @EnvironmentObject var store: FUStore
  @Environment(\.dismiss) var dismiss
  @Environment(\.fuelTheme) var theme
  let item: FURecordEditItem
  @State var liters = ""
  @State var km = ""
  @State var hours = ""
  @State var handler = ""
  @State var purpose = ""
  @State var note = ""
  @State var supplier = ""
  @State var bol = ""
  @State var meterBefore = ""
  @State var meterAfter = ""
  @State var measured = ""
  @State var date = Date()
  @State var ledgers: Set<String> = ["自用"]
  @State var loaded = false
  @State var opAction: (() -> Void)? = nil

  var title: String {
    switch item.collection {
    case "usages": return "编辑用油记录"
    case "refuels": return "编辑加油记录"
    default: return "盘点校准记录"
    }
  }
  var deleteLabel: String {
    switch item.collection {
    case "usages": return "用油记录"
    case "refuels": return "加油记录"
    default: return "校准记录"
    }
  }
  func numOrNil(_ s: String) -> Double? {
    let t = s.trimmingCharacters(in: .whitespaces)
    return t.isEmpty ? nil : Double(t)
  }
  var canSave: Bool {
    guard store.hasKey, !store.busy else { return false }
    if item.collection == "adjusts" {
      return (numOrNil(measured) ?? -1) >= 0
    }
    return (numOrNil(liters) ?? 0) > 0 && (numOrNil(liters) ?? 0).isFinite
  }

  var body: some View {
    VStack(spacing: 0) {
      FUSheetHead(title: title).padding(16)
      Form {
        if item.collection == "usages" {
          Section("用油") {
            LabeledContent("设备", value: FUequipTitle([
              "name": .str(item.row["equipName"]?.s ?? ""),
              "plate": .str(item.row["plate"]?.s ?? "")]))
            DatePicker("日期", selection: $date, displayedComponents: .date)
            TextField("用油升数（L）", text: $liters).keyboardType(.decimalPad)
            TextField("公里数（可空）", text: $km).keyboardType(.decimalPad)
            TextField("工作小时（可空）", text: $hours).keyboardType(.decimalPad)
            TextField("油罐油表码-前（可空）", text: $meterBefore).keyboardType(.decimalPad)
            TextField("油罐油表码-后（可空）", text: $meterAfter).keyboardType(.decimalPad)
            TextField("领用人 / 驾驶人", text: $handler)
            TextField("用途 / 作业区", text: $purpose)
            VStack(alignment: .leading, spacing: 8) {
              Text("A4 分表标签（可多选）").font(.footnote).foregroundColor(theme.sub)
              HStack(spacing: 8) {
                ForEach(FULEDGERS, id: \.self) { tag in
                  Button {
                    if ledgers.contains(tag) { ledgers.remove(tag) } else { ledgers.insert(tag) }
                  } label: {
                    Text((ledgers.contains(tag) ? "✓ " : "") + tag)
                      .font(.system(size: 15, weight: .semibold))
                      .padding(.horizontal, 12).frame(height: 40)
                      .background(ledgers.contains(tag) ? theme.primary : theme.card)
                      .foregroundColor(ledgers.contains(tag) ? .white : theme.text)
                      .cornerRadius(10)
                  }
                  .buttonStyle(.plain)
                }
              }
            }
            TextField("备注", text: $note)
          }
        } else if item.collection == "refuels" {
          Section("加油") {
            DatePicker("日期", selection: $date, displayedComponents: .date)
            TextField("加油升数（L）", text: $liters).keyboardType(.decimalPad)
            TextField("供应商", text: $supplier)
            TextField("送货单 / BOL 号（可空）", text: $bol).autocorrectionDisabled()
            TextField("加油前油表码（可空）", text: $meterBefore).keyboardType(.decimalPad)
            TextField("加油后油表码（可空）", text: $meterAfter).keyboardType(.decimalPad)
            TextField("备注", text: $note)
          }
        } else {
          Section("校准") {
            LabeledContent("时间", value: FUfmtTime(item.row["time"]?.s ?? ""))
            TextField("实测存量（L）", text: $measured).keyboardType(.decimalPad)
            TextField("备注", text: $note)
            Text("校准记录编辑仅管理员 PIN 可同步；删除走墓碑同步。")
              .font(.footnote).foregroundColor(theme.sub)
          }
        }
        Section {
          FUPrimaryButton(title: "保存编辑", disabled: !canSave) { save() }
            .listRowInsets(EdgeInsets())
          if !store.hasPIN {
            Text("当前未 PIN 登录：用油仅改升数可直接更正，其余字段需先在设置页用名字+PIN 登录。")
              .font(.footnote).foregroundColor(.orange)
          }
          FUMsgBar()
        }
        Section {
          FUSecondaryButton(title: "删除这条\(deleteLabel)（需操作密码）") {
            opAction = {
              DMExport.confirm(title: "删除这条\(deleteLabel)？",
                message: "删除同步云端（墓碑），断网入队补发；剩余油量随之重算。确定？",
                onYes: {
                  Task {
                    if await store.deleteRecord(collection: item.collection,
                                                row: item.row, label: deleteLabel) {
                      dismiss()
                    }
                  }
                }) { store.msg = $0 }
            }
          }
          .listRowInsets(EdgeInsets())
        }
      }
    }
    .background(theme.bg.ignoresSafeArea())
    .foregroundColor(theme.text)
    .onAppear { load() }
    .fuOpGate($opAction) { store.msg = $0 }
  }

  func load() {
    guard !loaded else { return }
    loaded = true
    let r = item.row
    liters = FUnumStr(r["liters"]?.n)
    km = FUnumStr(r["km"]?.n)
    hours = FUnumStr(r["hours"]?.n)
    handler = r["handler"]?.s ?? ""
    purpose = r["purpose"]?.s ?? ""
    note = r["note"]?.s ?? ""
    supplier = r["supplier"]?.s ?? ""
    bol = r["bol"]?.s ?? ""
    meterBefore = FUnumStr(r["meterBefore"]?.n)
    meterAfter = FUnumStr(r["meterAfter"]?.n)
    measured = FUnumStr(r["measured"]?.n)
    ledgers = FUledgersOf(r)
    let day = String((r["time"]?.s ?? "").prefix(10))
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd"
    f.locale = Locale(identifier: "en_US_POSIX")
    if let d = f.date(from: day) { date = d }
  }

  func save() {
    var row = item.row
    func setNum(_ key: String, _ text: String) {
      if let v = numOrNil(text) { row[key] = .num(v) } else { row.removeValue(forKey: key) }
    }
    func setStr(_ key: String, _ text: String) {
      let t = text.trimmingCharacters(in: .whitespaces)
      if t.isEmpty { row.removeValue(forKey: key) } else { row[key] = .str(t) }
    }
    switch item.collection {
    case "usages":
      row["time"] = .str(FUdayString(date))
      setNum("liters", liters); setNum("km", km); setNum("hours", hours)
      setNum("meterBefore", meterBefore); setNum("meterAfter", meterAfter)
      setStr("handler", handler); setStr("purpose", purpose); setStr("note", note)
      row["ledgers"] = .arr(FULEDGERS.filter { ledgers.contains($0) }.map { .str($0) })
    case "refuels":
      row["time"] = .str(FUdayString(date))
      setNum("liters", liters)
      setNum("meterBefore", meterBefore); setNum("meterAfter", meterAfter)
      setStr("supplier", supplier); setStr("bol", bol); setStr("note", note)
    default:
      setNum("measured", measured); setStr("note", note)
    }
    Task {
      if await store.editRecord(collection: item.collection, original: item.row, edited: row) {
        dismiss()
      }
    }
  }
}

// MARK: - 表单（sheet，复用 FUStore 写接口）

struct FUSheetHead: View {
  let title: String
  @Environment(\.dismiss) var dismiss
  @Environment(\.fuelTheme) var theme
  var body: some View {
    HStack {
      Text(title).font(.system(size: 20, weight: .heavy))
      Spacer()
      Button("✕ 关闭") { dismiss() }
        .font(.system(size: 15, weight: .semibold)).foregroundColor(theme.primary)
        .padding(.horizontal, 12).frame(height: 40)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.primary, lineWidth: 2))
    }
  }
}

struct FUUsageFormView: View {
  @EnvironmentObject var store: FUStore
  @Environment(\.dismiss) var dismiss
  @Environment(\.fuelTheme) var theme
  @State var plate = ""
  @State var name = ""
  @State var category = "其他"
  @State var km = ""
  @State var hours = ""
  @State var liters = ""
  @State var meterBefore = ""
  @State var meterAfter = ""
  @State var ledgers: Set<String> = ["自用"]
  @State var aliasText = ""
  @State var date = Date()
  @State var handler = ""
  @State var purpose = ""
  @State var note = ""
  @State var equipQuery = ""
  @State var selectedExisting = false
  @State var selectedName = ""
  @State var selectedPlate = ""
  @State var autoKm = ""
  @State var autoHours = ""
  @State var showConfirm = false

  var litersVal: Double? { Double(liters.trimmingCharacters(in: .whitespaces)) }
  func numOrNil(_ s: String) -> Double? {
    s.trimmingCharacters(in: .whitespaces).isEmpty ? nil : Double(s.trimmingCharacters(in: .whitespaces))
  }
  var canSubmit: Bool {
    store.hasKey && !store.busy && (litersVal ?? 0) > 0 && (litersVal ?? 0).isFinite
      && !ledgers.isEmpty &&
      (!plate.trimmingCharacters(in: .whitespaces).isEmpty || !name.trimmingCharacters(in: .whitespaces).isEmpty) &&
      [km, hours, meterBefore, meterAfter].allSatisfy {
        let txt = $0.trimmingCharacters(in: .whitespaces)
        if txt.isEmpty { return true }
        guard let v = Double(txt) else { return false }
        return v.isFinite && v >= 0
      }
  }
  // 选过档案后又改名/改牌：不再按整表替换别名，防把另一台的别名清掉
  var aliasesReplaceEffective: Bool {
    selectedExisting && name == selectedName && FUnormPlate(plate) == selectedPlate
  }
  var suggestions: [FURow] {
    // 与各列表搜索同一口径：原文 + 拼音全拼/首字母 + 别名
    let q = equipQuery.trimmingCharacters(in: .whitespaces)
    if q.isEmpty { return [] }
    return Array(store.equipments.filter {
      FUrowMatches($0, query: q, keys: ["name", "plate", "category", "aliases"])
    }.prefix(8))
  }
  var plateSuggestions: [FURow] {
    let p = FUnormPlate(plate)
    if p.isEmpty { return [] }
    return Array(store.equipments.filter {
      let ep = FUnormPlate($0["plate"]?.s ?? "")
      return !ep.isEmpty && ep.hasPrefix(p) && ep != p
    }.prefix(6))
  }

  func applyEquipment(_ eq: FURow) {
    plate = eq["plate"]?.s ?? ""
    name = eq["name"]?.s ?? ""
    if let c = eq["category"]?.s, FUCATEGORIES.contains(c) { category = c }
    aliasText = FUaliasesOf(eq).joined(separator: "、")
    selectedExisting = true
    selectedName = name; selectedPlate = FUnormPlate(plate)
    equipQuery = ""
    fillLastReadings()
  }
  /// 公里/小时自动带上次读数（只覆盖上次自动带出的值，不动用户手改的）
  func fillLastReadings() {
    let last = store.lastReadings(plate: plate, name: name)
    if km.isEmpty || km == autoKm {
      km = last.km.map { FUnumStr($0) } ?? ""
      autoKm = km
    }
    if hours.isEmpty || hours == autoHours {
      hours = last.hours.map { FUnumStr($0) } ?? ""
      autoHours = hours
    }
  }
  /// 车牌输入反带设备：精确命中自动带名称/类别/别名/上次读数
  func plateChanged(_ newValue: String) {
    let p = FUnormPlate(newValue)
    guard !p.isEmpty,
          let eq = store.equipments.first(where: { FUnormPlate($0["plate"]?.s ?? "") == p })
    else { return }
    name = eq["name"]?.s ?? name
    if let c = eq["category"]?.s, FUCATEGORIES.contains(c) { category = c }
    aliasText = FUaliasesOf(eq).joined(separator: "、")
    selectedExisting = true
    selectedName = name; selectedPlate = p
    fillLastReadings()
  }

  var body: some View {
    VStack(spacing: 0) {
      FUSheetHead(title: "新增用油").padding(16)
      Form {
        Section("时间与设备") {
          DatePicker("时间", selection: $date, displayedComponents: .date)
          TextField("设备名称（输 1 个字下拉点选 / 新建，含别名拼音）", text: $equipQuery)
            .autocorrectionDisabled()
          ForEach(Array(suggestions.enumerated()), id: \.offset) { _, eq in
            Button { applyEquipment(eq) } label: {
              Text("\(eq["name"]?.s ?? "")\((eq["plate"]?.s ?? "").isEmpty ? "" : "（\(eq["plate"]?.s ?? "")）") · \(eq["category"]?.s ?? "")\(FUaliasesOf(eq).isEmpty ? "" : " · 别名 \(FUaliasesOf(eq).joined(separator: "、"))")")
            }
          }
          TextField("设备名称", text: $name)
            .onChange(of: name) { _ in if equipQuery.isEmpty { fillLastReadings() } }
          Picker("设备类别", selection: $category) {
            ForEach(FUCATEGORIES, id: \.self) { Text($0).tag($0) }
          }
          TextField("车牌号（选设备带出 / 输车牌反带设备，无车牌可空）", text: $plate)
            .autocorrectionDisabled().textInputAutocapitalization(.characters)
            .onChange(of: plate) { plateChanged($0) }
          ForEach(Array(plateSuggestions.enumerated()), id: \.offset) { _, eq in
            Button { applyEquipment(eq) } label: {
              Text("\(eq["plate"]?.s ?? "") · \(eq["name"]?.s ?? "") · \(eq["category"]?.s ?? "")")
            }
          }
        }
        Section("读数与升数") {
          TextField("公里数（自动带上次，可改可空）", text: $km).keyboardType(.decimalPad)
          TextField("工作小时（自动带上次，可改可空）", text: $hours).keyboardType(.decimalPad)
          TextField("用油升数（L，必填）", text: $liters).keyboardType(.decimalPad)
          TextField("油罐油表码-前（可空）", text: $meterBefore).keyboardType(.decimalPad)
          TextField("油罐油表码-后（可空）", text: $meterAfter).keyboardType(.decimalPad)
        }
        Section("领用与分表") {
          TextField("领用人 / 驾驶人", text: $handler)
          VStack(alignment: .leading, spacing: 8) {
            Text("A4 分表标签（可多选，默认自用）").font(.footnote).foregroundColor(theme.sub)
            HStack(spacing: 8) {
              ForEach(FULEDGERS, id: \.self) { tag in
                Button {
                  if ledgers.contains(tag) { ledgers.remove(tag) } else { ledgers.insert(tag) }
                } label: {
                  Text((ledgers.contains(tag) ? "✓ " : "") + tag)
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, 12).frame(height: 40)
                    .background(ledgers.contains(tag) ? theme.primary : theme.card)
                    .foregroundColor(ledgers.contains(tag) ? .white : theme.text)
                    .cornerRadius(10)
                    .overlay(RoundedRectangle(cornerRadius: 10)
                      .stroke(ledgers.contains(tag) ? theme.primary : theme.inputBorder, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
              }
            }
            if ledgers.isEmpty {
              Text("至少选一个分表标签").font(.footnote).foregroundColor(.red)
            }
          }
          TextField("用途 / 作业区", text: $purpose)
          TextField("其他名称别名（多个用、分隔，报别名也能对上这台）", text: $aliasText)
          TextField("备注", text: $note)
          Text("记录人 operator：\(store.operatorName)（固定）").font(.footnote).foregroundColor(theme.sub)
        }
        Section {
          if let warn = kmRollbackWarn {
            Text(warn).foregroundColor(.red).font(.footnote)
          }
          FUPrimaryButton(title: "核对后保存", disabled: !canSubmit || kmRollbackWarn != nil) { showConfirm = true }
            .listRowInsets(EdgeInsets())
          if !store.hasKey { Text("先到设置页统一账号登录").font(.footnote).foregroundColor(.orange) }
          FUMsgBar()
        }
      }
    }
    .background(theme.bg.ignoresSafeArea())
    .foregroundColor(theme.text)
    .confirmationDialog("写入前请核对", isPresented: $showConfirm, titleVisibility: .visible) {
      Button("确认无误，记入云端") {
        Task {
          let ok = await store.addUsage(
            plate: plate, name: name, category: category,
            km: numOrNil(km), hours: numOrNil(hours),
            liters: litersVal ?? 0, date: date, handler: handler, purpose: purpose, note: note,
            meterBefore: numOrNil(meterBefore), meterAfter: numOrNil(meterAfter),
            ledgers: FULEDGERS.filter { ledgers.contains($0) },
            aliases: FUparseAliases(aliasText), aliasesReplace: aliasesReplaceEffective)
          if ok { dismiss() }
        }
      }
      Button("再改改", role: .cancel) {}
    } message: {
      Text(confirmText)
    }
  }
  var kmRollbackWarn: String? {
    // 公里/小时倒退拦截：同车（车牌优先、无牌按名）历史最大读数 > 本次则拦下防错账
    let p = FUnormPlate(plate)
    let mine = store.usages.filter { u in
      if !p.isEmpty { return FUnormPlate(u["plate"]?.s ?? "") == p }
      return !name.isEmpty && (u["equipName"]?.s ?? "") == name
    }
    if let v = numOrNil(km), v > 0 {
      let hist = mine.compactMap { $0["km"]?.n }.max() ?? 0
      if hist > v { return "⚠️ 公里倒退拦截：该车历史最大 \(FUfmtL(hist)) km，本次 \(FUfmtL(v)) km，请核对读数" }
    }
    if let v = numOrNil(hours), v > 0 {
      let hist = mine.compactMap { $0["hours"]?.n }.max() ?? 0
      if hist > v { return "⚠️ 工作小时倒退拦截：该车历史最大 \(FUfmtL(hist)) H，本次 \(FUfmtL(v)) H，请核对读数" }
    }
    return nil
  }
  var confirmText: String {
    let who = plate.trimmingCharacters(in: .whitespaces).isEmpty
      ? "设备：\(name)" : "车牌：\(FUnormPlate(plate))\(name.isEmpty ? "" : "（\(name)）")"
    var lines = [who, "类别：\(category)"]
    if !km.isEmpty { lines.append("公里数：\(km)") }
    if !hours.isEmpty { lines.append("工作小时：\(hours)") }
    lines.append("升数：\(liters) L")
    if !meterBefore.isEmpty || !meterAfter.isEmpty {
      lines.append("油表码：\(meterBefore.isEmpty ? "—" : meterBefore) → \(meterAfter.isEmpty ? "—" : meterAfter)")
    }
    lines.append("分表：\(FULEDGERS.filter { ledgers.contains($0) }.joined(separator: "、"))")
    if !aliasText.isEmpty { lines.append("别名：\(aliasText)") }
    lines.append("日期：\(FUdayString(date))")
    lines.append("记录人：\(store.operatorName)")
    return lines.joined(separator: "\n")
  }
}

struct FURefuelFormView: View {
  @Environment(\.fuelTheme) var theme
  @EnvironmentObject var store: FUStore
  @Environment(\.dismiss) var dismiss
  @State var liters = ""
  @State var supplier = "PUMA"
  @State var bol = ""
  @State var date = Date()
  @State var meterBefore = ""
  @State var meterAfter = ""
  @State var note = ""
  @State var showConfirm = false

  var litersVal: Double? { Double(liters.trimmingCharacters(in: .whitespaces)) }
  var canSubmit: Bool {
    store.hasKey && !store.busy && (litersVal ?? 0) > 0 && (litersVal ?? 0).isFinite
      && [meterBefore, meterAfter].allSatisfy {
        let txt = $0.trimmingCharacters(in: .whitespaces)
        if txt.isEmpty { return true }
        guard let v = Double(txt) else { return false }
        return v.isFinite && v >= 0
      }
  }

  var body: some View {
    VStack(spacing: 0) {
      FUSheetHead(title: "油罐加油").padding(16)
      Form {
        Section("加油") {
          DatePicker("时间", selection: $date, displayedComponents: .date)
          TextField("供应商（如 PUMA）", text: $supplier)
          TextField("送货单 / BOL 号（可空）", text: $bol)
            .autocorrectionDisabled()
          TextField("加油升数（L，必填，按送货单填）", text: $liters)
            .keyboardType(.decimalPad)
        }
        Section("油表码（可空）") {
          TextField("加油前油表码（无读数填 0）", text: $meterBefore).keyboardType(.decimalPad)
          TextField("加油后油表码", text: $meterAfter).keyboardType(.decimalPad)
          TextField("备注", text: $note)
          Text("记录人 operator：\(store.operatorName)（固定）").font(.footnote).foregroundColor(theme.sub)
        }
        Section {
          FUPrimaryButton(title: "核对后保存", disabled: !canSubmit) { showConfirm = true }
            .listRowInsets(EdgeInsets())
          if !store.hasKey { Text("先到设置页统一账号登录").font(.footnote).foregroundColor(.orange) }
          FUMsgBar()
        }
      }
    }
    .background(theme.bg.ignoresSafeArea())
    .foregroundColor(theme.text)
    .confirmationDialog("写入前请核对", isPresented: $showConfirm, titleVisibility: .visible) {
      Button("确认无误，记入云端") {
        Task {
          let ok = await store.addRefuel(
            liters: litersVal ?? 0, date: date, supplier: supplier, note: note,
            bol: bol,
            meterBefore: meterBefore.isEmpty ? nil : Double(meterBefore),
            meterAfter: meterAfter.isEmpty ? nil : Double(meterAfter))
          if ok { dismiss() }
        }
      }
      Button("再改改", role: .cancel) {}
    } message: {
      Text("加油升数：\(liters) L\n供应商：\(supplier.isEmpty ? "未填" : supplier)\nBOL：\(bol.isEmpty ? "未填" : bol)\n日期：\(FUdayString(date))\n记录人：\(store.operatorName)\n记完剩余约 \(FUfmtL(store.remaining + (litersVal ?? 0))) L")
    }
  }
}

// 盘点校准：接云端 /admin/adjust 真提交（时刻取当日 23:59，dedupeKey 防重复；断网进队列）
struct FUAdjustFormView: View {
  @EnvironmentObject var store: FUStore
  @Environment(\.dismiss) var dismiss
  @Environment(\.fuelTheme) var theme
  @State var date = Date()
  @State var measured = ""
  @State var note = ""
  @State var showConfirm = false
  var measuredVal: Double? { Double(measured.trimmingCharacters(in: .whitespaces)) }
  var canSubmit: Bool {
    store.hasKey && !store.busy && (measuredVal ?? -1) >= 0
      && (measuredVal ?? 0).isFinite && (measuredVal ?? 0) <= store.tankCapacity
      && FUdayString(date) <= FUdayString(Date())
  }

  var body: some View {
    VStack(spacing: 0) {
      FUSheetHead(title: "盘点校准").padding(16)
      Form {
        Section("校准") {
          DatePicker("时间", selection: $date, displayedComponents: .date)
          TextField("实测存量（L）", text: $measured).keyboardType(.decimalPad)
          HStack {
            Text("系统计算存量（L，自动）")
            Spacer()
            Text(store.hasKey ? FUfmtL(store.remaining) : "—").foregroundColor(theme.sub)
          }
          HStack {
            Text("差异（L，自动 = 实测 − 系统）")
            Spacer()
            if let m = measuredVal, store.hasKey {
              Text(FUfmtL(m - store.remaining))
                .foregroundColor(m - store.remaining == 0 ? theme.sub : Color.fuelRed)
                .font(.body.bold())
            } else {
              Text("—").foregroundColor(theme.sub)
            }
          }
          TextField("备注（如 首次盘点校准）", text: $note)
          if FUdayString(date) > FUdayString(Date()) {
            Text("⚠️ 校准日期不能选未来日期").font(.footnote).foregroundColor(.red)
          }
          if let m = measuredVal, m > store.tankCapacity {
            Text("⚠️ 实测存量超过油罐容量 \(FUfmtL(store.tankCapacity)) L，请核对").font(.footnote).foregroundColor(.red)
          }
          Text("提交后库存对齐实测值（按当日 23:59 生效，晚于该日全部用油）；重复提交服务端判重不重复校准，断网自动进待同步队列。")
            .font(.footnote).foregroundColor(theme.sub)
        }
        Section {
          FUPrimaryButton(title: "核对后提交校准", disabled: !canSubmit) { showConfirm = true }
            .listRowInsets(EdgeInsets())
          if !store.hasKey { Text("先到设置页统一账号登录").font(.footnote).foregroundColor(.orange) }
          FUMsgBar()
        }
      }
    }
    .background(theme.bg.ignoresSafeArea())
    .foregroundColor(theme.text)
    .confirmationDialog("提交前请核对", isPresented: $showConfirm, titleVisibility: .visible) {
      Button("确认无误，提交校准") {
        Task {
          if await store.addAdjust(date: date, measured: measuredVal ?? 0, note: note) { dismiss() }
        }
      }
      Button("再改改", role: .cancel) {}
    } message: {
      Text("日期：\(FUdayString(date))\n实测存量：\(measured) L\n系统存量：\(FUfmtL(store.remaining)) L\n差异：\(FUfmtL((measuredVal ?? 0) - store.remaining)) L\n记录人：\(store.operatorName)")
    }
  }
}

// 新增/编辑设备档案：改名/改类别/改车牌/别名同步全部台账（equipment-model + 改牌并档）
struct FUEquipFormView: View {
  @EnvironmentObject var store: FUStore
  @Environment(\.dismiss) var dismiss
  @Environment(\.fuelTheme) var theme
  var original: FURow? = nil
  init(original: FURow? = nil) { self.original = original }
  @State var name = ""
  @State var category = "其他"
  @State var plate = ""
  @State var initialKm = ""
  @State var initialHours = ""
  @State var aliasText = ""
  @State var note = ""
  @State var loaded = false
  @State var showConfirm = false

  var isEdit: Bool { original != nil }
  var plateChanged: Bool {
    isEdit && FUnormPlate(plate) != FUnormPlate(original?["plate"]?.s ?? "")
  }
  var canSubmit: Bool {
    store.hasKey && !store.busy && !name.trimmingCharacters(in: .whitespaces).isEmpty
      && [initialKm, initialHours].allSatisfy {
        let txt = $0.trimmingCharacters(in: .whitespaces)
        if txt.isEmpty { return true }
        guard let v = Double(txt) else { return false }
        return v.isFinite && v >= 0
      }
  }
  func numOrNil(_ s: String) -> Double? {
    s.trimmingCharacters(in: .whitespaces).isEmpty ? nil : Double(s.trimmingCharacters(in: .whitespaces))
  }

  var body: some View {
    VStack(spacing: 0) {
      FUSheetHead(title: isEdit ? "编辑设备档案" : "新增设备").padding(16)
      Form {
        Section("设备档案") {
          TextField("设备名称（必填）", text: $name)
          Picker("设备类别", selection: $category) {
            ForEach(FUCATEGORIES, id: \.self) { Text($0).tag($0) }
          }
          TextField("车牌号（无车牌可空）", text: $plate)
            .autocorrectionDisabled().textInputAutocapitalization(.characters)
          TextField("初始公里数（可空）", text: $initialKm).keyboardType(.decimalPad)
          TextField("初始工作小时（可空）", text: $initialHours).keyboardType(.decimalPad)
          TextField("其他名称别名（多个用、分隔）", text: $aliasText)
          TextField("备注", text: $note)
          Text("改名/改类别/改车牌/别名保存后同步该车全部台账；初始公里/小时与备注云端接口不收，只存本机显示与导出。")
            .font(.footnote).foregroundColor(theme.sub)
          if plateChanged {
            Text("⚠️ 车牌已改：保存将把旧档案全部台账并入新车牌档案（并档不可撤销），请核对新车牌无误。")
              .font(.footnote).foregroundColor(.red)
          }
        }
        Section {
          FUPrimaryButton(title: "核对后保存", disabled: !canSubmit) { showConfirm = true }
            .listRowInsets(EdgeInsets())
          if !store.hasKey { Text("先到设置页统一账号登录").font(.footnote).foregroundColor(.orange) }
          FUMsgBar()
        }
      }
    }
    .background(theme.bg.ignoresSafeArea())
    .foregroundColor(theme.text)
    .onAppear {
      guard !loaded else { return }
      loaded = true
      if let eq = original {
        name = eq["name"]?.s ?? ""
        if let c = eq["category"]?.s, FUCATEGORIES.contains(c) { category = c }
        plate = eq["plate"]?.s ?? ""
        initialKm = eq["initialKm"]?.n.map { FUnumStr($0) } ?? ""
        initialHours = eq["initialHours"]?.n.map { FUnumStr($0) } ?? ""
        aliasText = FUaliasesOf(eq).joined(separator: "、")
        note = eq["note"]?.s ?? ""
      }
    }
    .confirmationDialog("保存前请核对", isPresented: $showConfirm, titleVisibility: .visible) {
      Button(plateChanged ? "确认改牌并档保存" : "确认无误，保存档案") {
        Task {
          let ok = await store.saveEquipment(
            original: original, name: name, category: category, plate: plate,
            aliases: FUparseAliases(aliasText),
            initialKm: numOrNil(initialKm), initialHours: numOrNil(initialHours), note: note)
          if ok { dismiss() }
        }
      }
      Button("再改改", role: .cancel) {}
    } message: {
      Text("设备：\(name)\n类别：\(category)\n车牌：\(plate.isEmpty ? "无" : FUnormPlate(plate))\(aliasText.isEmpty ? "" : "\n别名：\(aliasText)")\(plateChanged ? "\n⚠️ 改车牌将并档迁移全部台账，不可撤销" : "")")
    }
  }
}

// 操作密码门（用户自设 / 服务端校验，零硬编码；旧版固定口令已停用）
// PIN 管理员走服务端 /auth/op-verify；其余走本机自设哈希（Keychain）。
// 首次使用且未自设时引导自设并明示迁移：旧台账/缓存/待同步队列不受影响。
// UIKit 直呈（DMExport.present），不占 SwiftUI alert 名额，避免多呈现哑火。
struct FUOpPasswordGate: ViewModifier {
  @EnvironmentObject var store: FUStore
  @Binding var action: (() -> Void)?
  var onMsg: (String) -> Void = { _ in }
  func body(content: Content) -> some View {
    content.onChange(of: action != nil) { presented in
      guard presented, let run = action else { return }
      action = nil
      presentGate(run)
    }
  }
  func presentGate(_ run: @escaping () -> Void) {
    if !store.hasLocalOpPassword && !store.isPINAdmin {
      // 迁移引导：自设新操作密码后直接执行本次操作
      let alert = UIAlertController(
        title: "自设操作密码",
        message: "旧版固定口令已停用，不再接受。旧台账、缓存与待同步队列数据不受影响。"
          + "请自设新的操作密码（至少 6 位，只存加盐哈希于本机钥匙串，忘记可在设置页用统一账号密码重置）。",
        preferredStyle: .alert)
      alert.addTextField { tf in
        tf.placeholder = "新操作密码（至少 6 位）"; tf.isSecureTextEntry = true
      }
      alert.addTextField { tf in
        tf.placeholder = "再输入一次确认"; tf.isSecureTextEntry = true
      }
      alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
        onMsg("已取消（尚未自设操作密码）")
      })
      alert.addAction(UIAlertAction(title: "设置并继续", style: .default) { _ in
        let pw = alert.textFields?.first?.text ?? ""
        let pw2 = alert.textFields?.last?.text ?? ""
        guard pw.count >= 6 else { onMsg("⚠️ 操作密码至少 6 位，未执行"); return }
        guard pw == pw2 else { onMsg("⚠️ 两次输入不一致，未执行"); return }
        guard store.setLocalOpPassword(pw) else { onMsg("⚠️ \(store.msg)"); return }
        onMsg("操作密码已自设，正在执行…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { run() }
      })
      DMExport.present(alert, onMsg)
      return
    }
    let alert = UIAlertController(
      title: "操作密码",
      message: store.isPINAdmin ? "需验证操作密码（服务端校验），防止误触"
                                : "需验证操作密码（本机自设），防止误触",
      preferredStyle: .alert)
    alert.addTextField { tf in
      tf.placeholder = "操作密码"; tf.isSecureTextEntry = true
    }
    alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
      onMsg("已取消操作密码验证")
    })
    alert.addAction(UIAlertAction(title: "验证", style: .default) { _ in
      let pw = alert.textFields?.first?.text ?? ""
      Task {
        let (ok, why) = await store.verifyOpPassword(pw)
        if ok {
          onMsg("正在执行…")
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { run() }
        } else {
          onMsg("⚠️ \(why)，未执行")
        }
      }
    })
    DMExport.present(alert, onMsg)
  }
}
extension View {
  func fuOpGate(_ action: Binding<(() -> Void)?>,
                onMsg: @escaping (String) -> Void = { _ in }) -> some View {
    modifier(FUOpPasswordGate(action: action, onMsg: onMsg))
  }
}

// MARK: - 分享 / 导出 / 备份工具

struct FUShareItem: Identifiable {
  let id = UUID()
  let url: URL
}

struct FUShareSheet: UIViewControllerRepresentable {
  let url: URL
  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: [url], applicationActivities: nil)
  }
  func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// 邮件备份：优先复用邮箱大师已存账号 SMTP/Resend 直发（凭据只存钥匙串，
// 不另存一份）；无可用账号时回落系统邮件带附件发送。
struct FUMailBackupItem: Identifiable {
  let id = UUID()
  var recipient: String
  var subject: String
  var body: String
  var attachments: [(data: Data, mime: String, name: String)]
}
struct FUMailComposer: UIViewControllerRepresentable {
  let item: FUMailBackupItem
  var onDone: (Bool) -> Void
  func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }
  func makeUIViewController(context: Context) -> MFMailComposeViewController {
    let vc = MFMailComposeViewController()
    vc.mailComposeDelegate = context.coordinator
    if !item.recipient.isEmpty { vc.setToRecipients([item.recipient]) }
    vc.setSubject(item.subject)
    vc.setMessageBody(item.body, isHTML: false)
    for a in item.attachments { vc.addAttachmentData(a.data, mimeType: a.mime, fileName: a.name) }
    return vc
  }
  func updateUIViewController(_ vc: MFMailComposeViewController, context: Context) {}
  final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
    var onDone: (Bool) -> Void
    init(onDone: @escaping (Bool) -> Void) { self.onDone = onDone }
    func mailComposeController(_ controller: MFMailComposeViewController,
                               didFinishWith result: MFMailComposeResult, error: Error?) {
      controller.dismiss(animated: true)
      onDone(result == .sent)
    }
  }
}

func FUcsvEscape(_ s: String) -> String {
  var t = s
  if let f = t.first, "=+-@".contains(f) { t = "'" + t }  // 防 Excel 公式注入
  if t.contains(",") || t.contains("\"") || t.contains("\n") || t.contains("\r") {
    return "\"" + t.replacingOccurrences(of: "\"", with: "\"\"") + "\""
  }
  return t
}

func FUcsvLine(_ cols: [String]) -> String { cols.map(FUcsvEscape).joined(separator: ",") }

func FUnumStr(_ v: Double?) -> String {
  guard let v else { return "" }
  return String(format: "%g", v)
}

func FUwriteTempFile(_ name: String, _ data: Data) -> FUShareItem? {
  // 文件名净化防穿越（设备名/车牌拼进文件名）+ 写后校验大小，
  // 空数据不生成 0 字节文件冒充导出成功
  guard !data.isEmpty else { return nil }
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent(HQDownloadBridge.safeFilename(name, fallback: "fuel-export.bin"))
  return DMExport.writeVerified(data, to: url) ? FUShareItem(url: url) : nil
}

func FUwriteCSVFile(_ name: String, _ lines: [String]) -> FUShareItem? {
  let text = "\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n"
  return FUwriteTempFile(name, Data(text.utf8))
}

let FUUSAGE_HEADER = ["时间", "设备名称", "类别", "车牌", "公里数", "工作小时", "用油升数(L)",
                    "油表码-前", "油表码-后", "分表标签", "领用人", "用途", "备注"]

func FUusageCSVLine(_ u: FURow) -> String {
  FUcsvLine(FUusageRow(u))
}

func FUusageRow(_ u: FURow) -> [String] {
  [FUfmtTime(u["time"]?.s ?? ""), u["equipName"]?.s ?? "", u["category"]?.s ?? "",
   u["plate"]?.s ?? "", FUnumStr(u["km"]?.n), FUnumStr(u["hours"]?.n),
   FUnumStr(u["liters"]?.n), FUnumStr(u["meterBefore"]?.n), FUnumStr(u["meterAfter"]?.n),
   FULEDGERS.filter { FUledgersOf(u).contains($0) }.joined(separator: "、"),
   u["handler"]?.s ?? "", u["purpose"]?.s ?? "", u["note"]?.s ?? ""]
}
func FUymdCompact(_ d: Date) -> String {
  let f = DateFormatter(); f.dateFormat = "yyyyMMdd"; return f.string(from: d)
}
func FUwriteXlsxFile(_ name: String, sheets: [(String, [[String]])]) -> FUShareItem? {
  FUwriteTempFile(name, HQxlsxData(sheets: sheets))
}

@MainActor func exportDeviceCSV(store: FUStore, eq: FURow, rows: [FURow]) -> FUShareItem? {
  // 与安卓 buildDeviceExport 同口径：真 xlsx 两表（用油明细/设备汇总），时间升序
  let sorted = rows.sorted { ($0["time"]?.s ?? "") < ($1["time"]?.s ?? "") }
  let total = sorted.reduce(0) { $0 + ($1["liters"]?.n ?? 0) }
  let detail: [[String]] = [["时间", "用油升数(L)", "公里数", "工作小时", "油表码-前", "油表码-后", "用途", "领用人"]]
    + sorted.map { [FUfmtTime($0["time"]?.s ?? ""), FUnumStr($0["liters"]?.n), FUnumStr($0["km"]?.n),
                    FUnumStr($0["hours"]?.n), FUnumStr($0["meterBefore"]?.n), FUnumStr($0["meterAfter"]?.n),
                    $0["purpose"]?.s ?? "", $0["handler"]?.s ?? ""] }
  let kms = sorted.filter { $0["km"]?.n != nil }
  var per100 = "—（公里读数不足）"
  if kms.count >= 2, let first = kms.first?["km"]?.n, let last = kms.last?["km"]?.n, last > first {
    let fuel = kms.dropFirst().reduce(0) { $0 + ($1["liters"]?.n ?? 0) }
    per100 = FUnumStr((fuel / (last - first) * 100 * 100).rounded() / 100)
  }
  let summary: [[String]] = [["项目", "数值"],
    ["设备名称", eq["name"]?.s ?? ""], ["类别", eq["category"]?.s ?? ""], ["车牌号", eq["plate"]?.s ?? ""],
    ["初始公里数", FUnumStr(eq["initialKm"]?.n)], ["初始工作小时", FUnumStr(eq["initialHours"]?.n)],
    ["档案备注", eq["note"]?.s ?? ""], ["导出范围", "全部时间"],
    ["范围内用油次数", String(sorted.count)], ["范围内累计用油(L)", FUnumStr((total * 100).rounded() / 100)],
    ["百公里油耗(L/100km)", per100],
    ["首次用油时间", sorted.first.map { FUfmtTime($0["time"]?.s ?? "") } ?? "—"],
    ["最近用油时间", sorted.last.map { FUfmtTime($0["time"]?.s ?? "") } ?? "—"],
    ["全部时间累计用油(L)", FUnumStr((total * 100).rounded() / 100)],
    ["全部时间用油次数", String(sorted.count)]]
  func safe(_ v: String) -> String { String(v.filter { !"\\/:*?\"<>| \t".contains($0) }.prefix(30)) }
  let plate = safe(eq["plate"]?.s ?? "").isEmpty ? "无车牌" : safe(eq["plate"]?.s ?? "")
  return FUwriteXlsxFile("燃油台账-\(safe(eq["name"]?.s ?? "设备"))-\(plate)-\(FUymdCompact(Date())).xlsx",
                         sheets: [("用油明细", detail), ("设备汇总", summary)])
}

// A4 PDF 导出：表格排版（网格/表头跨页重复/合计行/页码/生成信息）。
// 旧版是纯文本逐行 draw：长行超出页宽直接截断、列靠空格对齐必然错位、
// 分表无合计、无页码。FUmakePDFFile 保留作通用文本版（自动换行不截断）。
func FUmakePDFFile(_ name: String, title: String, lines: [String]) -> FUShareItem? {
  let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)
  let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
  var pageNo = 0
  let data = renderer.pdfData { ctx in
    let margin: CGFloat = 40
    let width = pageRect.width - margin * 2
    let titleAttrs: [NSAttributedString.Key: Any] = [
      .font: UIFont.boldSystemFont(ofSize: 16), .foregroundColor: UIColor.black]
    let attrs: [NSAttributedString.Key: Any] = [
      .font: UIFont.systemFont(ofSize: 10), .foregroundColor: UIColor.black]
    let footAttrs: [NSAttributedString.Key: Any] = [
      .font: UIFont.systemFont(ofSize: 8), .foregroundColor: UIColor.darkGray]
    func newPage(first: Bool) -> CGFloat {
      ctx.beginPage(); pageNo += 1
      var y = margin
      if first {
        (title as NSString).draw(
          in: CGRect(x: margin, y: y, width: width, height: 24),
          withAttributes: titleAttrs)
        y += 34
      }
      ("第 \(pageNo) 页" as NSString).draw(
        at: CGPoint(x: pageRect.width / 2 - 20, y: pageRect.height - 28),
        withAttributes: footAttrs)
      return y
    }
    var y = newPage(first: true)
    for line in lines {
      if line == title { continue }  // 标题不重复印
      let text = line.isEmpty ? " " : line
      let h = (text as NSString).boundingRect(
        with: CGSize(width: width, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin], attributes: attrs, context: nil).height
      if y + h > pageRect.height - 44 { y = newPage(first: false) }
      (text as NSString).draw(
        in: CGRect(x: margin, y: y, width: width, height: h),
        withAttributes: attrs)
      y += h + 4
    }
  }
  return FUwriteTempFile(name, data)
}

struct FUPDFSection {
  var heading: String
  var headers: [String]
  var rows: [[String]]
  var widths: [CGFloat]  // 列宽占比（和不必为 1，按比例分）
  var totalLabel: String? = nil
  var totalValue: String? = nil
  var totalColumn: Int = 0  // 合计值所在列下标
}

/// 表格 PDF：标题+副标题（范围/条数/生成时间）+ 多分表，表头跨页重复，
/// 单元格自动换行不截断，行高随内容，页脚页码。
func FUmakeTablePDFFile(_ name: String, title: String, subtitle: String,
                        sections: [FUPDFSection]) -> FUShareItem? {
  let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)  // A4
  let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
  var pageNo = 0
  let data = renderer.pdfData { ctx in
    let margin: CGFloat = 36
    let width = pageRect.width - margin * 2
    let bottom = pageRect.height - 40
    func attrs(_ size: CGFloat, bold: Bool = false) -> [NSAttributedString.Key: Any] {
      [.font: bold ? UIFont.boldSystemFont(ofSize: size)
                   : UIFont.systemFont(ofSize: size),
       .foregroundColor: UIColor.black]
    }
    func textHeight(_ t: String, _ w: CGFloat, _ a: [NSAttributedString.Key: Any]) -> CGFloat {
      max(13, ((t.isEmpty ? " " : t) as NSString).boundingRect(
        with: CGSize(width: max(10, w - 8), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin], attributes: a, context: nil).height + 6)
    }
    func drawCell(_ t: String, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat,
                  a: [NSAttributedString.Key: Any], fill: UIColor? = nil) {
      let rect = CGRect(x: x, y: y, width: w, height: h)
      if let fill { fill.setFill(); UIRectFill(rect) }
      UIColor.darkGray.setStroke()
      let path = UIBezierPath(rect: rect); path.lineWidth = 0.5; path.stroke()
      (t as NSString).draw(
        in: rect.insetBy(dx: 4, dy: 3), withAttributes: a)
    }
    func newPage() -> CGFloat {
      ctx.beginPage(); pageNo += 1
      ("大明油管家 · 第 \(pageNo) 页" as NSString).draw(
        at: CGPoint(x: margin, y: pageRect.height - 30),
        withAttributes: attrs(8))
      return margin
    }
    var y = newPage()
    (title as NSString).draw(
      in: CGRect(x: margin, y: y, width: width, height: 26),
      withAttributes: attrs(17, bold: true))
    y += 28
    let subH = textHeight(subtitle, width, attrs(10))
    (subtitle as NSString).draw(
      in: CGRect(x: margin, y: y, width: width, height: subH),
      withAttributes: attrs(10))
    y += subH + 8
    for sec in sections {
      let totalW = max(1, sec.widths.reduce(0, +))
      let colW = sec.widths.map { width * $0 / totalW }
      func drawHeader() {
        let h = zip(sec.headers, colW).map { textHeight($0.0, $0.1, attrs(10, bold: true)) }.max() ?? 18
        var x = margin
        for (i, head) in sec.headers.enumerated() {
          drawCell(head, x: x, y: y, w: colW[i], h: h,
                   a: attrs(10, bold: true), fill: UIColor(white: 0.92, alpha: 1))
          x += colW[i]
        }
        y += h
      }
      // 分表标题（放不下整段表头就换页，不让标题孤悬页底）
      if y + 70 > bottom { y = newPage() }
      (sec.heading as NSString).draw(
        in: CGRect(x: margin, y: y, width: width, height: 20),
        withAttributes: attrs(13, bold: true))
      y += 24
      drawHeader()
      if sec.rows.isEmpty {
        let h: CGFloat = 20
        if y + h > bottom { y = newPage(); drawHeader() }
        drawCell("（本范围无记录）", x: margin, y: y, w: width, h: h, a: attrs(10))
        y += h
      }
      for row in sec.rows {
        let cells = (0..<sec.headers.count).map { $0 < row.count ? row[$0] : "" }
        let h = zip(cells, colW).map { textHeight($0.0, $0.1, attrs(10)) }.max() ?? 18
        if y + h > bottom { y = newPage(); drawHeader() }
        var x = margin
        for (i, cell) in cells.enumerated() {
          drawCell(cell, x: x, y: y, w: colW[i], h: h, a: attrs(10))
          x += colW[i]
        }
        y += h
      }
      if let label = sec.totalLabel, let value = sec.totalValue {
        let h: CGFloat = 22
        if y + h > bottom { y = newPage(); drawHeader() }
        var x = margin
        for i in sec.headers.indices {
          let t = i == 0 ? label : (i == sec.totalColumn ? value : "")
          drawCell(t, x: x, y: y, w: colW[i], h: h,
                   a: attrs(10, bold: true), fill: UIColor(white: 0.95, alpha: 1))
          x += colW[i]
        }
        y += h
      }
      y += 16
    }
  }
  return FUwriteTempFile(name, data)
}

func FUbackupDir() -> URL {
  let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  let dir = docs.appendingPathComponent("backups", isDirectory: true)
  try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir
}

func FUbackupFiles() -> [URL] {
  let files = (try? FileManager.default.contentsOfDirectory(
    at: FUbackupDir(), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
  // 按修改时间倒序（原按文件名排，before_first_sync.json 永远排最前，导出/最近备份会拿错旧文件）
  return files.filter { $0.pathExtension == "json" }
    .sorted {
      let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
      let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
      return a > b
    }
}

@MainActor func snapshotData(_ store: FUStore) -> Data? {
  let snap: [String: FUJSONValue] = [
    "app": .str("大明油管家"), "version": .str(FUAPP_VERSION),
    "exportedAt": .str(FUdayString(Date())),
    "usages": .arr(store.usages.map { .obj($0) }),
    "refuels": .arr(store.refuels.map { .obj($0) }),
    "adjusts": .arr(store.adjusts.map { .obj($0) }),
    "equipments": .arr(store.equipments.map { .obj($0) }),
    // 设备本机补充字段一并备份，换机/重装恢复不丢初始读数与备注
    "overlay": .obj(store.loadOverlay().mapValues { FUJSONValue.obj($0) }),
    "lowThreshold": .num(store.threshold),
  ]
  return try? JSONEncoder().encode(FUJSONValue.obj(snap))
}

@MainActor func applySnapshot(_ store: FUStore, _ data: Data) -> Bool {
  guard let j = try? JSONDecoder().decode(FUJSONValue.self, from: data) else { return false }
  let o = j.o
  func rows(_ k: String) -> [FUJSONValue]? {
    if case .arr(let r)? = o[k] { return r }
    return nil
  }
  // 四个集合一个都没有 = 不是油管家备份，拒绝（原先任意 JSON 都把本机四表清零落盘）
  guard rows("usages") != nil || rows("refuels") != nil
      || rows("adjusts") != nil || rows("equipments") != nil else { return false }
  for k in ["usages", "refuels", "adjusts", "equipments"] {
    if let r = rows(k), r.contains(where: { if case .obj = $0 { return false }; return true }) {
      return false
    }
  }
  // 缺集合保留本机不清零；明确给出空数组才清空该集合（确认弹窗已显示条数对比）
  if let r = rows("usages") { store.usages = r.map { $0.o } }
  if let r = rows("refuels") { store.refuels = r.map { $0.o } }
  if let r = rows("adjusts") { store.adjusts = r.map { $0.o } }
  if let r = rows("equipments") { store.equipments = store.applyOverlay(r.map { $0.o }) }
  // 恢复备份里的设备补充字段（与本机现有合并，备份值优先；旧备份无此段不动本机）
  if let overlay = o["overlay"]?.o {
    var merged = store.loadOverlay()
    for (k, v) in overlay { if case .obj(let row) = v { merged[k] = row } }
    let obj = FUJSONValue.obj(merged.mapValues { FUJSONValue.obj($0) })
    if let d = try? JSONEncoder().encode(obj) {
      store.rotateBackup(store.overlayURL)
      try? d.write(to: store.overlayURL, options: ZCProtectedFile.writeOptions)
    }
    store.equipments = store.applyOverlay(store.equipments)
  }
  store.saveCache()
  return true
}

// MARK: - 设置页（卡片顺序照安卓截图）

struct FUSettingsView: View {
  @EnvironmentObject var store: FUStore
  @Environment(\.fuelTheme) var theme
  @AppStorage("skin") var skin = "深海蓝金"
  @AppStorage("fontSize") var fontSize = "标准"
  @AppStorage("backupEmail") var backupEmail = ""
  @AppStorage("autoBackup") var autoBackup = true
  @State var keyInput = ""
  @State var loginUser = ""
  @State var loginPass = ""
  @State var pinNameInput = ""
  @State var pinInput = ""
  @State var lowNotify = true
  @State var opCurrent = ""
  @State var opNew = ""
  @State var opConfirm = ""
  @State var opResetMode = false
  @State var baseInput = ""
  @State var thresholdInput = ""
  @State var memberName = ""
  @State var memberEmail = ""
  @State var memberRole = "成员（可看可记，只能改自己的，不能删）"
  @State var exportQuery = ""
  @State var exportEquipName = ""
  @State var exportEquipPlate = ""
  @State var timeRange = "全部时间"
  @State var shareItem: FUShareItem? = nil
  @State var backupCount = 0
  @State var latestBackup = ""
  @State var opAction: (() -> Void)? = nil
  @State var newPinText = ""
  @State var editEmails: [String: String] = [:]
  @State var mailItem: FUMailBackupItem? = nil
  @AppStorage("mailBackupLog") var mailBackupLog = ""
  @AppStorage("mailBackupLastAt") var mailBackupLastAt = 0.0

  var body: some View {
    FUPage {
      // 版本卡
      FUCard(goldTop: true) {
        HStack(alignment: .center, spacing: 14) {
          FULogoImage(width: 84)
          VStack(alignment: .leading, spacing: 4) {
            Text("大明油管家 v\(FUAPP_VERSION)")
              .font(.system(size: 21 * theme.scale, weight: .bold)).foregroundColor(theme.primary)
            Text("燃油单独台账，不进仓库主台账。离线优先：无网络时照常记录，联网后自动同步。")
              .font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
          }
        }
        FUPrimaryButton(title: "检查更新（随大明总部）") {
          store.msg = "正在检查更新…"
          Task {
            do {
              let info = try await HQUpdate.fetch()
              store.msg = HQUpdate.isNewer(info)
                ? "有新版大明总部 v\(info.version)，到总部设置页更新中心安装（当前内嵌油管家 v\(FUAPP_VERSION)，随总部升版）"
                : "已是最新版：大明总部 iOS v\(HQ_VERSION)（内嵌油管家 v\(FUAPP_VERSION)）"
            } catch {
              store.msg = "检查更新失败：网络不通，稍后再点一次（当前内嵌油管家 v\(FUAPP_VERSION)，随大明总部 iOS v\(HQ_VERSION) 升版）"
            }
          }
        }
        FUMsgBar()
      }

      // 账号（统一账号，与智仓共用，打开即已登录）
      FUCard(title: "账号") {
        Text(store.hasKey ? "当前登录：\(store.accountName.isEmpty ? "统一账号" : store.accountName)（统一账号）" : "当前登录：未登录")
          .font(.system(size: 15 * theme.scale)).foregroundColor(theme.sub)
        if !store.hasKey {
          Text("用统一账号登录一次（与智仓同一个账号），之后打开油管家和智仓都是已登录，不用填密钥。")
            .font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
          FUFuelField(placeholder: "统一账号", text: $loginUser)
          FUFuelField(placeholder: "密码", text: $loginPass, secure: true)
          FUPrimaryButton(title: store.busy ? "登录中…" : "登录", disabled: store.busy || loginUser.isEmpty || loginPass.isEmpty) {
            Task { if await store.loginUnified(loginUser, loginPass) { loginPass = "" } }
          }
        }
        FUSecondaryButton(title: "退出登录", disabled: !store.hasKey) {
          let pending = store.pendingCount
          DMExport.confirm(title: "退出登录？",
            message: "将清除本机登录令牌（与智仓共用，两边都要重新登录）与本机缓存；退出后不会自动登回，须手动登录。"
              + (pending > 0 ? "\(pending) 笔待同步记录与设备补充字段保留，下次登录自动补发。" : "设备补充字段保留。")
              + "确定？",
            onYes: { store.clearKey() }) { store.msg = $0 }
        }
        FUMsgBar()
      }

      // PIN 登录（同事名字+PIN；全量同步/编辑记录/提醒统一靠它，令牌存钥匙串）
      FUCard(title: "PIN 登录（同事账号）") {
        if store.hasPIN {
          Text("当前 PIN 登录：\(store.pinName)（\(store.pinRole == "admin" ? "管理员" : "成员")）· 已开启全量同步（不受 2000 条上限）")
            .font(.system(size: 15 * theme.scale)).foregroundColor(theme.sub)
          FUSecondaryButton(title: "退出 PIN 登录", disabled: store.busy) {
            Task { await store.logoutPIN() }
          }
        } else {
          Text("用管理员开通的名字+6 位 PIN 登录：可全量同步、编辑记录；管理员 PIN 还可把提醒值同步服务端、操作密码走服务端校验。PIN 不落盘，令牌只存本机钥匙串。")
            .font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
          FUFuelField(placeholder: "名字（如 张三）", text: $pinNameInput)
          FUFuelField(placeholder: "6 位 PIN", text: $pinInput, keyboard: .numberPad, secure: true)
          FUPrimaryButton(title: store.busy ? "登录中…" : "PIN 登录",
                          disabled: store.busy || pinNameInput.isEmpty || pinInput.isEmpty) {
            Task { if await store.loginPIN(name: pinNameInput, pin: pinInput) { pinInput = "" } }
          }
        }
        FUMsgBar()
      }

      // 成员管理（管理员，接 /auth/members，只认管理员密钥）
      FUCard(title: "成员管理（管理员）") {
        Text("给同事开账号：填名字选角色，服务端生成 6 位 PIN 只显示一次，同事用名字+PIN 登录看/写同一份数据。此接口只认管理员密钥（下方「云同步」卡）或管理员 PIN 登录，统一账号令牌不认。")
          .font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
        if !store.hasAdminKey && !store.isPINAdmin {
          FUNoteBox(text: "尚未保存管理员密钥、也未管理员 PIN 登录：先在「云同步」卡填管理员密钥，或用管理员名字+PIN 登录，再回来管理成员。")
        }
        FUFieldLabel(text: "成员名字")
        FUFuelField(placeholder: "如 张三", text: $memberName)
        FUFieldLabel(text: "邮箱（可选，油量预警邮件发到这里）")
        FUFuelField(placeholder: "如 zhangsan@example.com", text: $memberEmail, keyboard: .emailAddress)
        FUFieldLabel(text: "角色")
        Picker("角色", selection: $memberRole) {
          Text("成员（可看可记，只能改自己的，不能删）")
            .tag("成员（可看可记，只能改自己的，不能删）")
          Text("管理员（全部权限）").tag("管理员（全部权限）")
        }
        .pickerStyle(.menu)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).frame(height: 54)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.inputBorder, lineWidth: 1.5))
        HStack(spacing: 10) {
          FUPrimaryButton(title: "加成员", disabled: store.busy || memberName.isEmpty) {
            Task {
              if let pin = await store.addMember(name: memberName, email: memberEmail,
                                                 isAdmin: memberRole.hasPrefix("管理员")) {
                newPinText = pin.isEmpty
                  ? "成员 \(memberName) 已添加，但服务端未返回 PIN：不要重复添加，请刷新列表后用「重置 PIN」获取"
                  : "成员 \(memberName) 的 PIN：\(pin)（只显示这一次，请当场转交本人）"
                memberName = ""; memberEmail = ""
              }
            }
          }
          FUSecondaryButton(title: "刷新列表", disabled: store.busy) {
            Task { await store.loadMembers() }
          }
        }
        if !newPinText.isEmpty {
          FUNoteBox(text: newPinText)
        }
        if store.membersLoaded && store.members.isEmpty {
          FUEmptyText(text: "暂无成员")
        }
        ForEach(Array(store.members.enumerated()), id: \.offset) { _, m in
          memberRow(m)
        }
        FUMsgBar()
      }

      // 云同步
      FUCard(title: "云同步") {
        FUFieldLabel(text: "同步服务地址")
        FUFuelField(placeholder: "同步服务地址", text: $baseInput, keyboard: .URL)
        FUFieldLabel(text: "管理员密钥（成员管理需要；日常记油用统一账号即可）")
        Text(store.hasKey ? "状态：已连接（统一账号自动登录）" : "状态：未连接")
          .font(.system(size: 14)).foregroundColor(store.hasKey ? .green : .orange)
        FUFuelField(placeholder: store.hasAdminKey ? "已保存管理员密钥（重填可更换）" : "成员管理时填写", text: $keyInput, secure: true)
        HStack(spacing: 10) {
          FUPrimaryButton(title: "保存设置", disabled: store.busy) {
            Task { await saveSyncSettings() }
          }
          FUSecondaryButton(title: store.busy ? "同步中…" : "立即同步",
                          disabled: store.busy || !store.hasKey) {
            Task { await store.refresh() }
          }
        }
        Text(syncStatusText())
          .font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
        Text("密钥与 PIN 令牌只存本机钥匙串，不写进源码、不进日志/剪贴板。")
          .font(.system(size: 13)).foregroundColor(theme.sub)
        if !store.dataWarning.isEmpty {
          FUNoteBox(text: store.dataWarning)
        }
        FUMsgBar()
      }

      // 剩余量提醒（服务端 meta 为统一口径；PIN 管理员保存即同步服务端）
      FUCard(title: "剩余量提醒") {
        Text("剩余油量提醒值（升）——剩余 ≤ 此值时首页红底横幅 + 本机通知提醒")
          .font(.system(size: 15 * theme.scale, weight: .semibold))
        FUFuelField(placeholder: "提醒值 L", text: $thresholdInput, keyboard: .decimalPad)
        FUSecondaryButton(title: store.isPINAdmin ? "保存提醒值（同步服务端统一口径）" : "保存提醒值（本机）") {
          if let v = Double(thresholdInput), v.isFinite, v >= 0, v <= store.tankCapacity {
            Task { await store.applyThreshold(v) }
          } else {
            store.msg = "提醒值要填 0 到油罐容量之间的数字"
          }
        }
        Text(store.serverThreshold.map {
          "当前提醒值 \(FUfmtL(store.threshold)) L · 服务端 \(FUfmtL($0)) L\(abs($0 - store.threshold) < 0.001 ? "（已统一）" : "（未统一，保存后同步）")"
        } ?? "当前提醒值 \(FUfmtL(store.threshold)) L（本机口径；服务端缺省 5000 L，用名字+PIN 登录同步后自动统一）")
          .font(.system(size: 14)).foregroundColor(theme.sub)
        Toggle(isOn: $lowNotify) {
          Text("低油本机通知（剩余 ≤ 提醒值时每天最多提醒一次）")
            .font(.system(size: 15 * theme.scale))
        }
        .toggleStyle(.switch)
        .onChange(of: lowNotify) { on in
          store.lowNotifyEnabled = on
          if on {
            Task {
              let granted = await store.requestLowNotificationAuthorization()
              store.msg = granted ? "低油通知已开启" : "系统未授权通知：请到系统设置里允许大明总部通知，首页横幅提醒仍在"
              if granted { store.checkLowNotification() }
            }
          } else {
            store.msg = "低油通知已关闭（首页横幅提醒仍在）"
          }
        }
        FUMsgBar()
      }

      // 操作密码（自设/服务端校验，零硬编码；旧固定口令停用迁移明示）
      FUCard(title: "操作密码") {
        Text(store.hasLocalOpPassword
          ? "已自设操作密码（只存加盐哈希于钥匙串）\(store.isPINAdmin ? "；当前管理员 PIN 登录，验证优先走服务端" : "")。导出、邮件备份、删除记录需验证。"
          : "尚未自设操作密码。旧版固定口令已停用、不再接受；旧台账/缓存/待同步队列不受影响。\(store.isPINAdmin ? "当前管理员 PIN 登录，验证走服务端校验，也可另设本机密码作断网回落。" : "请自设（至少 6 位），只存加盐哈希于钥匙串。")")
          .font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
        if store.hasLocalOpPassword {
          FUFuelField(placeholder: opResetMode ? "统一账号密码（重置验证）" : "当前操作密码",
                      text: $opCurrent, secure: true)
          FUSecondaryButton(title: opResetMode ? "改回用当前操作密码修改" : "忘记操作密码？用统一账号密码重置") {
            opResetMode.toggle(); opCurrent = ""
          }
        }
        FUFuelField(placeholder: "新操作密码（至少 6 位）", text: $opNew, secure: true)
        FUFuelField(placeholder: "再输入一次确认", text: $opConfirm, secure: true)
        FUPrimaryButton(title: store.hasLocalOpPassword ? "修改操作密码" : "设置操作密码",
                        disabled: opNew.count < 6 || opNew != opConfirm
                          || (store.hasLocalOpPassword && opCurrent.isEmpty)) {
          Task {
            if store.hasLocalOpPassword && opResetMode {
              // 重置须验统一账号密码（服务端登录校验），不凭本机状态直接改
              let user = store.accountName
              guard !user.isEmpty else {
                store.msg = "请先用统一账号登录，再重置操作密码"; return
              }
              guard await store.loginUnified(user, opCurrent, quiet: true) else {
                store.msg = "统一账号密码验证失败，未重置操作密码"; return
              }
            } else if store.hasLocalOpPassword {
              let (ok, why) = await store.verifyOpPassword(opCurrent)
              guard ok else { store.msg = "当前操作密码验证失败：\(why)"; return }
            }
            if store.setLocalOpPassword(opNew) {
              opCurrent = ""; opNew = ""; opConfirm = ""; opResetMode = false
              store.msg = "操作密码已\(store.hasLocalOpPassword ? "更新" : "设置")（哈希存钥匙串）"
            }
          }
        }
        Text("忘记操作密码可用统一账号密码重置（上方按钮）；哈希不可逆，无法找回原密码。")
          .font(.system(size: 13)).foregroundColor(theme.sub)
        FUMsgBar()
      }

      // 邮件云备份（系统邮件带 JSON+Excel 附件；云端 /backup 只认同步口令，iOS 走邮件发送）
      FUCard(title: "邮件云备份") {
        FUFieldLabel(text: "备份收件邮箱")
        FUFuelField(placeholder: "备份收件邮箱", text: $backupEmail, keyboard: .emailAddress)
        Toggle(isOn: $autoBackup) {
          Text("自动备份提醒（超 24 小时未备份时进设置页提醒生成）")
            .font(.system(size: 15 * theme.scale))
        }
        .toggleStyle(.switch)
        HStack(spacing: 10) {
          FUSecondaryButton(title: "保存备份设置") {
            store.msg = "备份设置已保存（本机）"
          }
          FUPrimaryButton(title: "立即备份（需操作密码）", disabled: !store.hasKey) {
            opAction = { mailBackupNow() }
          }
        }
        FUSecondaryButton(title: "发件邮箱设置") {
          store.msg = "直发复用邮箱大师里已存的发件账号（SMTP/Resend，凭据存钥匙串）；没存账号时用本机系统邮件账号发送，在系统「设置-邮件」里添加即可"
        }
        Text(mailBackupStatusText())
          .font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
        FUFieldLabel(text: "备份日志（最近）")
        Text(mailBackupLog.isEmpty ? "暂无备份记录" : mailBackupLog)
          .font(.system(size: 14)).foregroundColor(theme.sub)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 12).padding(.vertical, 10)
          .background(theme.bg).cornerRadius(8)
        FUMsgBar()
      }

      // 导出台账
      FUCard(title: "导出台账（真 xlsx · 导出需操作密码）") {
        Text("与安卓同格式：真 xlsx（全量四表/单台两表），用当前已同步数据生成，可分享到微信/文件/邮件。导出前建议先点「立即同步」。")
          .font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
        FUPrimaryButton(title: "导出全量燃油台账 .xlsx", disabled: !store.hasKey) { opAction = { exportAll() } }
        Text("A4 机械设备加油表（手写表格式 · 一页 31 行 · 签名留空 · 分两次导出）：")
          .font(.system(size: 15 * theme.scale, weight: .semibold))
        HStack(spacing: 10) {
          FUPrimaryButton(title: "导出 A4 自用总表 Excel", disabled: !store.hasKey) {
            opAction = { exportA4(account: "自用", pdf: false) }
          }
          FUPrimaryButton(title: "导出 A4 自用总表 PDF", disabled: !store.hasKey) {
            opAction = { exportA4(account: "自用", pdf: true) }
          }
        }
        HStack(spacing: 10) {
          FUSecondaryButton(title: "导出 A4 分表 Excel", disabled: !store.hasKey) {
            opAction = { exportA4(account: "分表", pdf: false) }
          }
          FUSecondaryButton(title: "导出 A4 分表 PDF", disabled: !store.hasKey) {
            opAction = { exportA4(account: "分表", pdf: true) }
          }
        }
        Text("自用是总表（含全部记录）；分表含监理及外部、87KM 两张。A4 表时间范围与下方「单台设备导出」共用同一个选择（默认全部时间）。")
          .font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
        Text("单台设备导出：搜索设备名/车牌，点选一台只导出它的用油记录")
          .font(.system(size: 15 * theme.scale, weight: .semibold))
        FUFuelField(placeholder: "搜设备名或车牌，如 厨房、WAJ095；点选一台", text: $exportQuery)
        ForEach(Array(exportCandidates().enumerated()), id: \.offset) { _, eq in
          Button {
            exportEquipName = eq["name"]?.s ?? ""
            exportEquipPlate = eq["plate"]?.s ?? ""
            exportQuery = FUequipTitle(eq)
          } label: {
            let selected = exportEquipName == (eq["name"]?.s ?? "")
              && FUnormPlate(exportEquipPlate) == FUnormPlate(eq["plate"]?.s ?? "")
            HStack {
              Text(FUequipTitle(eq)).foregroundColor(theme.text)
              Spacer()
              if selected {
                Text("✓ 已选").foregroundColor(theme.primary).font(.system(size: 14, weight: .bold))
              }
            }
            .padding(.horizontal, 12).frame(height: 46)
            .overlay(RoundedRectangle(cornerRadius: 10)
              .stroke(selected ? Color.fuelGold : theme.border,
                      lineWidth: selected ? 2 : 1))
          }
          .buttonStyle(.plain)
          .contextMenu {
            Button("复制设备名") { UIPasteboard.general.string = eq["name"]?.s ?? "" }
            if !(eq["plate"]?.s ?? "").isEmpty {
              Button("复制车牌") { UIPasteboard.general.string = eq["plate"]?.s ?? "" }
            }
            Button("复制设备信息") { UIPasteboard.general.string = FUequipTitle(eq) }
          }
        }
        FUFieldLabel(text: "时间范围（单台设备 / A4 加油表共用）")
        Picker("时间范围", selection: $timeRange) {
          ForEach(["全部时间", "本月", "近30天", "近90天", "本年"], id: \.self) { Text($0).tag($0) }
        }
        .pickerStyle(.menu)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).frame(height: 54)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.inputBorder, lineWidth: 1.5))
        FUSecondaryButton(title: "导出本设备台账 .xlsx",
                        disabled: !store.hasKey || exportEquipName.isEmpty) {
          opAction = { exportDevice() }
        }
      }

      // 数据备份 / 恢复
      FUCard(title: "数据备份 / 恢复") {
        HStack(spacing: 10) {
          FUSecondaryButton(title: "立即备份到本机", disabled: !store.hasKey) { backupNow() }
          FUSecondaryButton(title: "导出备份文件") { exportBackup() }
        }
        HStack(spacing: 10) {
          FUSecondaryButton(title: "导入备份文件恢复") {
            DMExport.pickJSON({ url in
              let scoped = url.startAccessingSecurityScopedResource()
              defer { if scoped { url.stopAccessingSecurityScopedResource() } }
              if let data = try? Data(contentsOf: url) {
                confirmRestore(data, title: "导入备份覆盖本机？")
              } else { store.msg = "导入失败：读不到所选文件" }
            }) { store.msg = $0 }
          }
          FUSecondaryButton(title: "恢复首次同步前备份") { restoreFirstSync() }
        }
        Text(backupCount > 0
          ? "本机已有 \(backupCount) 份备份（最近：\(latestBackup)）"
          : "本机暂无备份")
          .font(.system(size: 14 * theme.scale)).foregroundColor(theme.sub)
        FUMsgBar()
      }

      // 外观（皮肤 / 字体大小）
      FUCard(title: "外观（皮肤 / 字体大小）") {
        Text("皮肤（点选即时生效，本机保存）")
          .font(.system(size: 15 * theme.scale, weight: .semibold))
        let skins: [(String, [Color])] = [
          ("深海蓝金", [Color(red: 20 / 255, green: 69 / 255, blue: 110 / 255), Color.fuelGold]),
          ("翡翠绿", [Color(red: 7 / 255, green: 94 / 255, blue: 74 / 255), Color.fuelGold]),
          ("曜石暗夜", [Color(red: 18 / 255, green: 20 / 255, blue: 26 / 255), Color.fuelGold]),
          ("暖阳橙", [Color(red: 194 / 255, green: 84 / 255, blue: 18 / 255),
                      Color(red: 20 / 255, green: 69 / 255, blue: 110 / 255)]),
        ]
        ForEach([0, 2], id: \.self) { row in
          HStack(spacing: 10) {
            ForEach([row, row + 1], id: \.self) { i in
              Button {
                skin = skins[i].0
              } label: {
                VStack(spacing: 6) {
                  RoundedRectangle(cornerRadius: 8)
                    .fill(LinearGradient(colors: skins[i].1, startPoint: .leading, endPoint: .trailing))
                    .frame(height: 26)
                  Text(skins[i].0).font(.system(size: 16, weight: .semibold)).foregroundColor(theme.text)
                }
                .padding(10).frame(maxWidth: .infinity)
                .overlay(RoundedRectangle(cornerRadius: 12)
                  .stroke(skin == skins[i].0 ? Color.fuelGold : theme.border,
                          lineWidth: skin == skins[i].0 ? 2.5 : 1))
              }
              .buttonStyle(.plain)
            }
          }
        }
        Text("字体大小（点选即时生效，本机保存）")
          .font(.system(size: 15 * theme.scale, weight: .semibold))
        ForEach([0, 2], id: \.self) { row in
          HStack(spacing: 10) {
            ForEach([row, row + 1], id: \.self) { i in
              let name = ["小", "标准", "大", "特大"][i]
              Button {
                fontSize = name
              } label: {
                Text(name).font(.system(size: 17, weight: .semibold)).foregroundColor(theme.text)
                  .frame(maxWidth: .infinity).frame(height: 56)
                  .overlay(RoundedRectangle(cornerRadius: 12)
                    .stroke(fontSize == name ? Color.fuelGold : theme.border,
                            lineWidth: fontSize == name ? 2.5 : 1))
              }
              .buttonStyle(.plain)
            }
          }
        }
      }
    }
    .onAppear {
      thresholdInput = FUfmtL(store.threshold).replacingOccurrences(of: ",", with: "")
      baseInput = store.base
      lowNotify = store.lowNotifyEnabled
      if pinNameInput.isEmpty { pinNameInput = store.pinName }
      refreshBackupInfo()
      if autoBackup && store.hasKey && Date().timeIntervalSince1970 - mailBackupLastAt > 24 * 3600 {
        store.msg = "已超 24 小时未邮件备份：点「邮件云备份-立即备份」生成带附件邮件发送"
      }
      if (store.hasAdminKey || store.isPINAdmin) && !store.membersLoaded {
        Task { await store.loadMembers() }
      }
    }
    .sheet(item: $mailItem) { item in
      FUMailComposer(item: item) { sent in
        if sent {
          mailBackupLastAt = Date().timeIntervalSince1970
          appendMailLog("邮件备份已发送到 \(item.recipient.isEmpty ? "（未填收件人）" : item.recipient)")
          store.msg = "邮件备份已发送"
        } else {
          appendMailLog("邮件备份未发送（取消或失败）")
          store.msg = "邮件备份未发送"
        }
        mailItem = nil
      }
    }
    .fuOpGate($opAction) { store.msg = $0 }
  }

  func syncStatusText() -> String {
    if let t = store.lastRefresh {
      let f = DateFormatter()
      f.dateFormat = "HH:mm:ss"
      let g = DateFormatter()
      g.dateFormat = "HH:mm"
      let consistent = store.pendingCount == 0 && !store.truncated
      return "状态：已同步 \(f.string(from: t))"
        + (consistent ? " · 数据一致 ✓ \(g.string(from: t))" : "（待同步 \(store.pendingCount) 笔\(store.truncated ? "，数据超上限可能不完整" : "")）")
        + "；服务地址：\(store.base)"
    }
    return "状态：\(store.hasKey ? "云端已连接，尚未同步" : "未连接")；服务地址：\(store.base)"
  }

  func memberRow(_ m: FURow) -> some View {
    let name = m["name"]?.s ?? ""
    let disabled = m["disabled"]?.isTrue == true
    let isAdmin = (m["role"]?.s ?? "") == "admin"
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(name).font(.system(size: 16 * theme.scale, weight: .bold))
        Text(isAdmin ? "管理员" : "成员")
          .font(.system(size: 12, weight: .semibold))
          .padding(.horizontal, 8).frame(height: 24)
          .background(theme.bg).cornerRadius(8)
        if disabled {
          Text("已停用").font(.system(size: 12, weight: .bold)).foregroundColor(Color.fuelRed)
        }
        Spacer()
      }
      HStack(spacing: 8) {
        FUFuelField(placeholder: "邮箱（油量预警发到这里）",
                    text: Binding(get: { editEmails[name] ?? (m["email"]?.s ?? "") },
                                  set: { editEmails[name] = $0 }),
                    keyboard: .emailAddress)
        FUSmallButton(title: "改邮箱") {
          Task { _ = await store.setMemberEmail(name: name, email: editEmails[name] ?? (m["email"]?.s ?? "")) }
        }
      }
      HStack(spacing: 8) {
        FUSmallButton(title: disabled ? "启用" : "停用") {
          if disabled {
            Task { _ = await store.setMemberDisabled(name: name, disabled: false) }
          } else {
            DMExport.confirm(title: "停用成员「\(name)」？",
              message: "停用后其会话立即撤销，无法再登录。确定？",
              onYes: { Task { _ = await store.setMemberDisabled(name: name, disabled: true) } }) { store.msg = $0 }
          }
        }
        FUSmallButton(title: "重置 PIN") {
          DMExport.confirm(title: "重置成员「\(name)」的 PIN？",
            message: "旧 PIN 与其现有会话立即失效，新 PIN 只显示一次。确定？",
            onYes: {
              Task {
                if let pin = await store.resetMemberPin(name: name) {
                  newPinText = pin.isEmpty
                    ? "成员 \(name) PIN 已重置，但服务端未返回新 PIN：旧 PIN 已失效，请再重置一次获取"
                    : "成员 \(name) 的新 PIN：\(pin)（只显示这一次，请当场转交本人）"
                }
              }
            }) { store.msg = $0 }
        }
      }
    }
    .padding(12)
    .background(theme.bg).cornerRadius(12)
    .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.border, lineWidth: 1))
  }

  func mailBackupStatusText() -> String {
    let last = mailBackupLastAt > 0
      ? FUdayString(Date(timeIntervalSince1970: mailBackupLastAt)) : "从未"
    return "上次成功备份：\(last)；通道：邮箱大师账号 SMTP/Resend 直发优先，无可用账号回落系统邮件（附件 JSON 全量 + Excel 台账）。云端存档接口只认同步口令，iOS 不存该凭据，故走邮件发送，收件邮箱即云端存档。"
  }
  func appendMailLog(_ line: String) {
    let stamp = FUdayString(Date())
    let lines = (["\(stamp) \(line)"] + mailBackupLog.split(separator: "\n").map(String.init))
      .prefix(8)
    mailBackupLog = lines.joined(separator: "\n")
  }
  func mailBackupNow() {
    guard let json = snapshotData(store) else {
      store.msg = "备份生成失败，请先同步数据再试"
      return
    }
    backupNow()
    let day = FUdayString(Date())
    let summary = "大明油管家备份 \(day)\n剩余油量：\(FUfmtL(store.remaining)) L\n用油 \(store.usages.count) 笔 · 加油 \(store.refuels.count) 笔 · 校准 \(store.adjusts.count) 笔 · 设备 \(store.equipments.count) 台\n附件1：全量数据 JSON；附件2：Excel 燃油台账。"
    var attachments: [(data: Data, mime: String, name: String)] =
      [(json, "application/json", "大明油管家备份-\(day).json")]
    if let xlsx = fullLedgerXlsxItem(), let data = try? Data(contentsOf: xlsx.url),
       !data.isEmpty {
      attachments.append((data, "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                          "燃油台账-\(FUymdCompact(Date())).xlsx"))
    }
    let recipient = backupEmail.trimmingCharacters(in: .whitespaces)
    // SMTP/Resend 直发：复用邮箱大师账号。只在「唯一可用账号」或
    // 「发件账号与收件人相同（发给自己存档）」时直发，多账号不猜用哪个发；
    // 直发失败如实报并回落系统邮件，不假报已发送。
    let usable = HQMailStore.loadAccounts().filter {
      $0.isViGs ? !$0.resendKey.isEmpty : !$0.password.isEmpty
    }
    let sender = usable.first { $0.email.lowercased() == recipient.lowercased() }
      ?? (usable.count == 1 ? usable.first : nil)
    if let sender, HQMailSender.isValidAddress(recipient) {
      store.msg = "正在用 \(sender.email) 直发备份邮件…"
      let subject = "大明油管家备份 \(day)"
      let atts = attachments.map {
        HQMailOutgoingAttachment(name: $0.name, data: $0.data, mimeType: $0.mime)
      }
      Task.detached(priority: .userInitiated) {
        do {
          try HQMailSender.send(account: sender, to: [recipient],
                                subject: subject, body: summary, attachments: atts)
          await MainActor.run {
            mailBackupLastAt = Date().timeIntervalSince1970
            appendMailLog("邮件备份已直发到 \(recipient)（发件 \(sender.email)）")
            store.msg = "✅ 邮件备份已直发到 \(recipient)"
          }
        } catch {
          await MainActor.run {
            appendMailLog("直发失败：\(error.localizedDescription)，已回落系统邮件")
            store.msg = "⚠️ 直发失败（\(error.localizedDescription)），改用系统邮件发送"
            presentMailComposerOrShare(recipient: recipient, day: day,
                                       summary: summary, attachments: attachments,
                                       json: json)
          }
        }
      }
      return
    }
    presentMailComposerOrShare(recipient: recipient, day: day, summary: summary,
                               attachments: attachments, json: json)
  }

  func presentMailComposerOrShare(recipient: String, day: String, summary: String,
                                  attachments: [(data: Data, mime: String, name: String)],
                                  json: Data) {
    if MFMailComposeViewController.canSendMail() {
      mailItem = FUMailBackupItem(recipient: recipient,
                                  subject: "大明油管家备份 \(day)", body: summary,
                                  attachments: attachments)
    } else {
      // 本机没配邮件账号：退到分享备份文件，如实说明
      DMExport.deliver(FUwriteTempFile("大明油管家备份-\(day).json", json)?.url) { store.msg = $0 }
      appendMailLog("本机未配邮件账号，已生成备份文件待分享")
      store.msg = "本机未配置系统邮件账号：已生成备份文件，可分享到邮箱/微信存档；在系统「设置-邮件」添加账号后可直接发邮件备份"
    }
  }


  func saveSyncSettings() async {
    let b = baseInput.trimmingCharacters(in: .whitespaces)
    if !b.isEmpty && b != store.base {
      guard let okBase = FUStore.validatedBase(b) else {
        _ = store.setBase(b)  // 复用校验文案
        baseInput = store.base
        return
      }
      if okBase != FUStore.defaultBase {
        // 改到非默认地址后令牌/管理员密钥会发往该地址，须明确确认
        let confirmed = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
          DMExport.confirm(title: "同步地址改为非默认服务器？",
            message: "保存后登录令牌与管理员密钥将发往 \(okBase)。只在这是你自己的服务器时继续。确定？",
            onYes: { cont.resume(returning: true) }) { _ in cont.resume(returning: false) }
        }
        guard confirmed else {
          baseInput = store.base
          store.msg = "已取消改同步地址，仍用原地址"
          return
        }
      }
      guard store.setBase(b) else { baseInput = store.base; return }
      baseInput = store.base
    }
    if !keyInput.isEmpty {
      if await store.verifyAndSaveKey(keyInput) { keyInput = "" }
    } else {
      store.msg = "设置已保存"
      if store.hasKey { await store.refresh() }
    }
  }

  func inRange(_ time: String) -> Bool {
    let day = String(time.prefix(10))
    switch timeRange {
    case "本月": return String(time.prefix(7)) == String(FUdayString(Date()).prefix(7))
    case "近30天": return day >= FUdayString(Date().addingTimeInterval(-30 * 24 * 3600))
    case "近90天": return day >= FUdayString(Date().addingTimeInterval(-90 * 24 * 3600))
    case "本年": return String(time.prefix(4)) == String(FUdayString(Date()).prefix(4))
    default: return true
    }
  }

  func exportCandidates() -> [FURow] {
    let q = exportQuery.trimmingCharacters(in: .whitespaces)
    if q.isEmpty { return [] }
    return Array(store.equipments.filter {
      FUrowMatches($0, query: q, keys: ["name", "plate", "category", "aliases"])
    }.prefix(6))
  }

  func exportAll() {
    store.msg = "正在生成导出文件…"
    DMExport.deliver(fullLedgerXlsxItem()?.url) { store.msg = $0 }
  }
  func fullLedgerXlsxItem() -> FUShareItem? {
    // 与安卓 fullExportSheets 同口径：真 xlsx 四表，时间升序，数字列数值
    let refuels = store.refuels.sorted { ($0["time"]?.s ?? "") < ($1["time"]?.s ?? "") }
    let usages = store.usages.sorted { ($0["time"]?.s ?? "") < ($1["time"]?.s ?? "") }
    let rRows: [[String]] = [["时间", "供应商", "BOL号", "油品", "加油升数(L)", "加油前油表码", "加油后油表码", "经手人", "备注"]]
      + refuels.map { [FUfmtTime($0["time"]?.s ?? ""), $0["supplier"]?.s ?? "", $0["bol"]?.s ?? "",
                       $0["fuelType"]?.s ?? "", FUnumStr($0["liters"]?.n), FUnumStr($0["meterBefore"]?.n),
                       FUnumStr($0["meterAfter"]?.n), $0["handler"]?.s ?? "", $0["note"]?.s ?? ""] }
    let uRows: [[String]] = [FUUSAGE_HEADER] + usages.map(FUusageRow)
    let cutoff = Date().addingTimeInterval(-30 * 86400)
    let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
    let cutoffStr = df.string(from: cutoff)
    let eRows: [[String]] = [["设备名称", "类别", "车牌", "初始公里数", "初始工作小时", "用油次数",
                               "累计用油(L)", "近30天用油(L)", "最近用油时间", "最近公里数",
                               "百公里油耗(L)", "每小时油耗(L)", "备注"]]
      + store.equipments.map { eq in
          let mine = Array(equipUsages(store, eq).reversed())  // 按 id/车牌/名匹配，同名不同车不串
          let total = mine.reduce(0) { $0 + ($1["liters"]?.n ?? 0) }
          let last30 = mine.filter { String(($0["time"]?.s ?? "").prefix(10)) >= cutoffStr }
            .reduce(0) { $0 + ($1["liters"]?.n ?? 0) }
          let last = mine.last
          let kms = mine.filter { $0["km"]?.n != nil }
          var per100 = ""
          if kms.count >= 2, let a = kms.first?["km"]?.n, let b = kms.last?["km"]?.n, b > a {
            per100 = FUnumStr((kms.dropFirst().reduce(0) { $0 + ($1["liters"]?.n ?? 0) } / (b - a) * 100 * 100).rounded() / 100)
          }
          let hrs = mine.filter { $0["hours"]?.n != nil }
          var perHour = ""
          if hrs.count >= 2, let a = hrs.first?["hours"]?.n, let b = hrs.last?["hours"]?.n, b > a {
            perHour = FUnumStr((hrs.dropFirst().reduce(0) { $0 + ($1["liters"]?.n ?? 0) } / (b - a) * 100).rounded() / 100)
          }
          return [eq["name"]?.s ?? "", eq["category"]?.s ?? "", eq["plate"]?.s ?? "",
                  FUnumStr(eq["initialKm"]?.n), FUnumStr(eq["initialHours"]?.n), String(mine.count),
                  FUnumStr(total), FUnumStr(last30),
                  last.map { FUfmtTime($0["time"]?.s ?? "") } ?? "",
                  FUnumStr(last?["km"]?.n ?? eq["initialKm"]?.n), per100, perHour, eq["note"]?.s ?? ""]
        }
    let sumRows: [[String]] = [["项目", "数值"], ["油罐", "CRCEG 1号罐"],
      ["容量(L)", FUnumStr(store.tankCapacity)], ["当前计算存量(L)", FUnumStr(store.remaining)],
      ["是否已盘点校准", store.adjusts.isEmpty ? "否" : "是"],
      ["加油总计(L)", FUnumStr(refuels.reduce(0) { $0 + ($1["liters"]?.n ?? 0) })],
      ["用油总计(L)", FUnumStr(usages.reduce(0) { $0 + ($1["liters"]?.n ?? 0) })]]
    return FUwriteXlsxFile("燃油台账-\(FUymdCompact(Date())).xlsx",
      sheets: [("加油表", rRows), ("用油表", uRows), ("设备汇总", eRows), ("油罐总览", sumRows)])
  }

  func exportA4(account: String, pdf: Bool) {
    // 导出结构：总表（纸质六列样式，含监理+自用+87KM全部）排最前，后接自用/监理及外部/87KM用油分表
    let all = store.usages.sorted { ($0["time"]?.s ?? "") < ($1["time"]?.s ?? "") }
      .filter { inRange($0["time"]?.s ?? "") }
    func dotDate(_ u: FURow) -> String {
      String((u["time"]?.s ?? "").prefix(10)).replacingOccurrences(of: "-", with: ".")
    }
    func plateOf(_ u: FURow) -> String {
      let plate = u["plate"]?.s ?? ""
      return plate.isEmpty ? (u["equipName"]?.s ?? "") : plate
    }
    func grp(_ name: String) -> [FURow] { all.filter { FUaccountsOf($0).contains(name) } }
    let ziyong = all.filter { !FUaccountsOf($0).contains("监理及外部") && !FUaccountsOf($0).contains("87KM") }
    func simpleRows(_ rows: [FURow]) -> [[String]] {
      [["序号", "日期", "使用部位", "加油量", "签名"]]
        + rows.enumerated().map { i, u in [String(i + 1), dotDate(u), plateOf(u),
                                           FUnumStr(u["liters"]?.n), ""] }  // 签名留空手签
    }
    var totalRows: [[String]] = [
      ["机械设备加油表/Mechanical equipment table"], [], [],
      ["公司名称/Company name：中铁建工集团有限公司/CRCEG  项目名称/Project name：WWK"],
      ["用油单位/CRCEG"],
      ["序号/Number", "日期/Date", "车牌号/License plate", "H/KM", "加油量/Fuel charge (L)", "签名/Signature"]]
    for (i, u) in all.enumerated() {
      let reading = u["km"]?.n != nil ? FUnumStr(u["km"]?.n) : FUnumStr(u["hours"]?.n)
      totalRows.append([String(i + 1), dotDate(u), plateOf(u), reading, FUnumStr(u["liters"]?.n), ""])
    }
    totalRows.append(["合计/Total(L)", FUnumStr(all.reduce(0) { $0 + ($1["liters"]?.n ?? 0) })])
    totalRows.append(["制表人：          库管：          物资设备部：          项目经理："])
    if pdf {
      // 表格 PDF（与 Excel 同数据口径）：分表带各自合计，总表带公司/项目抬头与总合计
      let stamp = FUdayString(Date())
      func sumL(_ rows: [FURow]) -> String {
        FUnumStr((rows.reduce(0) { $0 + ($1["liters"]?.n ?? 0) } * 100).rounded() / 100)
      }
      if account == "分表" {
        let jianli = grp("监理及外部"), km87 = grp("87KM")
        let sections = [
          FUPDFSection(heading: "监理及外部（\(jianli.count) 笔）",
                       headers: ["序号", "日期", "使用部位", "加油量(L)", "签名"],
                       rows: Array(simpleRows(jianli).dropFirst()),
                       widths: [1, 2, 3, 2, 2],
                       totalLabel: "合计", totalValue: sumL(jianli), totalColumn: 3),
          FUPDFSection(heading: "87KM用油（\(km87.count) 笔）",
                       headers: ["序号", "日期", "使用部位", "加油量(L)", "签名"],
                       rows: Array(simpleRows(km87).dropFirst()),
                       widths: [1, 2, 3, 2, 2],
                       totalLabel: "合计", totalValue: sumL(km87), totalColumn: 3),
        ]
        DMExport.deliver(FUmakeTablePDFFile(
          "CRCEG加油分表-\(FUymdCompact(Date())).pdf",
          title: "机械设备加油表（分表）",
          subtitle: "范围：\(timeRange) · 共 \(jianli.count + km87.count) 笔 · 合计 \(sumL(jianli + km87)) L · 生成于 \(stamp) · 签名栏留空手签",
          sections: sections)?.url) { store.msg = $0 }
      } else {
        let bodyRows: [[String]] = all.enumerated().map { i, u in
          [String(i + 1), dotDate(u), plateOf(u),
           u["km"]?.n != nil ? FUnumStr(u["km"]?.n) : FUnumStr(u["hours"]?.n),
           FUnumStr(u["liters"]?.n), ""]
        }
        let section = FUPDFSection(
          heading: "总表（含监理+自用+87KM全部，\(all.count) 笔）",
          headers: ["序号/Number", "日期/Date", "车牌号/License plate",
                    "H/KM", "加油量/Fuel charge (L)", "签名/Signature"],
          rows: bodyRows, widths: [1.2, 1.6, 2.4, 1.6, 2.2, 2],
          totalLabel: "合计/Total(L)", totalValue: sumL(all), totalColumn: 4)
        DMExport.deliver(FUmakeTablePDFFile(
          "CRCEG加油表-\(FUymdCompact(Date())).pdf",
          title: "机械设备加油表/Mechanical equipment table",
          subtitle: "公司名称/Company name：中铁建工集团有限公司/CRCEG　项目名称/Project name：WWK　用油单位/CRCEG\n范围：\(timeRange) · 生成于 \(stamp) · 制表人：____　库管：____　物资设备部：____　项目经理：____",
          sections: [section])?.url) { store.msg = $0 }
      }
    } else {
      let sheets = account == "分表"
        ? [HQSheet(name: "监理及外部", rows: simpleRows(grp("监理及外部")), widths: [8, 14.2, 14.4, 14.4, 14.1]),
           HQSheet(name: "87KM用油", rows: simpleRows(grp("87KM")), widths: [8, 11.7, 16, 14, 14])]
        : [HQSheet(name: "总表", rows: totalRows, merges: ["A1:F3", "A4:F4", "A5:F5"],
                widths: [13.9, 15.2, 18, 14.4, 20, 22.2]),
           HQSheet(name: "自用", rows: simpleRows(ziyong), widths: [8, 12.6, 16.8, 14.6, 14]),
           HQSheet(name: "监理及外部", rows: simpleRows(grp("监理及外部")), widths: [8, 14.2, 14.4, 14.4, 14.1]),
           HQSheet(name: "87KM用油", rows: simpleRows(grp("87KM")), widths: [8, 11.7, 16, 14, 14])]
      DMExport.deliver(FUwriteTempFile("CRCEG加油表-\(FUymdCompact(Date())).xlsx", HQxlsxData(sheets: sheets))?.url) { store.msg = $0 }
    }
  }

  func exportDevice() {
    guard let eq = store.equipments.first(where: {
      ($0["name"]?.s ?? "") == exportEquipName
        && FUnormPlate($0["plate"]?.s ?? "") == FUnormPlate(exportEquipPlate)
    }) ?? store.equipments.first(where: { ($0["name"]?.s ?? "") == exportEquipName }) else {
      store.msg = "请先搜索并点选一台设备"
      return
    }
    let rows = equipUsages(store, eq).filter { inRange($0["time"]?.s ?? "") }
    DMExport.deliver(exportDeviceCSV(store: store, eq: eq, rows: rows)?.url) { store.msg = $0 }
  }

  func refreshBackupInfo() {
    let files = FUbackupFiles()
    backupCount = files.count
    latestBackup = files.first?.deletingPathExtension().lastPathComponent ?? ""
  }

  func backupNow() {
    guard let data = snapshotData(store) else {
      store.msg = "备份失败，请重试"
      return
    }
    let f = DateFormatter()
    f.dateFormat = "yyyyMMdd-HHmmss"
    let name = "backup-\(f.string(from: Date())).json"
    do {
      try data.write(to: FUbackupDir().appendingPathComponent(name), options: ZCProtectedFile.writeOptions)
      // 只保留最近 10 份 backup-*.json（首次同步前备份不动），防备份无限堆积
      let olds = FUbackupFiles().filter { $0.lastPathComponent.hasPrefix("backup-") }
      for old in olds.dropFirst(10) { try? FileManager.default.removeItem(at: old) }
      refreshBackupInfo()
      store.msg = "已备份到本机：\(name)"
    } catch {
      store.msg = "备份失败：\(error.localizedDescription)"
    }
  }

  func exportBackup() {
    // 优先导出当前数据快照，不拿旧备份冒充最新
    if store.hasKey, let data = snapshotData(store) {
      DMExport.deliver(FUwriteTempFile("大明油管家备份-\(FUdayString(Date())).json", data)?.url) { store.msg = $0 }
      return
    }
    if let first = FUbackupFiles().first {
      store.msg = "未登录，先导出本机最近备份 \(first.lastPathComponent)"
      DMExport.deliver(first) { store.msg = $0 }
      return
    }
    guard store.hasKey, let data = snapshotData(store) else {
      store.msg = "暂无备份文件：先同步数据再点「立即备份到本机」"
      return
    }
    DMExport.deliver(FUwriteTempFile("大明油管家备份-\(FUdayString(Date())).json", data)?.url) { store.msg = $0 }
  }

  // 导入/恢复整表覆盖：先弹确认显示各集合条数对比（UIKit 直呈），确认后先备份当前本机数据再覆盖；
  // 文件缺的集合保留本机不清零（见 applySnapshot）。
  func confirmRestore(_ data: Data, title: String) {
    guard let j = try? JSONDecoder().decode(FUJSONValue.self, from: data) else {
      store.msg = "导入失败：文件不是大明油管家备份"
      return
    }
    let o = j.o
    let fields: [(String, String, Int)] = [
      ("usages", "用油", store.usages.count), ("refuels", "加油", store.refuels.count),
      ("adjusts", "校准", store.adjusts.count), ("equipments", "设备", store.equipments.count)]
    func count(_ k: String) -> Int? {
      if case .arr(let r)? = o[k] { return r.count }
      return nil
    }
    guard fields.contains(where: { count($0.0) != nil }) else {
      store.msg = "导入失败：文件里没有油管家数据"
      return
    }
    let lines = fields.map { f in
      count(f.0).map { "\(f.1)：本机 \(f.2) → 导入 \($0)" }
        ?? "\(f.1)：本机 \(f.2) → 文件缺此集合，保留本机不清零"
    }
    DMExport.confirm(title: title,
      message: lines.joined(separator: "\n")
        + "\n\n覆盖前会自动备份当前本机数据；只改本机显示，未写回云端（点「立即同步」才恢复云端）。确定？",
      onYes: {
        backupNow()
        if applySnapshot(store, data) {
          refreshBackupInfo()
          store.msg = "已恢复到本机显示（覆盖前已备份；未写回云端，点「立即同步」恢复云端数据）"
        } else {
          store.msg = "导入失败：文件不是大明油管家备份"
        }
      }) { store.msg = $0 }
  }

  func restoreFirstSync() {
    let url = FUbackupDir().appendingPathComponent("before_first_sync.json")
    if let data = try? Data(contentsOf: url) {
      confirmRestore(data, title: "恢复首次同步前备份？")
    } else {
      store.msg = "本机暂无首次同步前备份"
    }
  }
}
