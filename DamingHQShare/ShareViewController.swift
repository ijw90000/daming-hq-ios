import UIKit
import UniformTypeIdentifiers

// 快译分享扩展（对齐安卓 PROCESS_TEXT 选中文字翻译入口）：
// 其他 App 选中文字 -> 分享 -> 大明总部，文本经 App Group 交给内嵌快译自动翻译。
final class ShareViewController: UIViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    let label = UILabel()
    label.text = "正在把选中文字送到快译…"
    label.textAlignment = .center
    label.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(label)
    NSLayoutConstraint.activate([
      label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
    ])
    handle()
  }
  private func handle() {
    let providers = (extensionContext?.inputItems as? [NSExtensionItem])?
      .flatMap { $0.attachments ?? [] } ?? []
    guard !providers.isEmpty else { finish(); return }
    for provider in providers {
      if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
        provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { [weak self] value, _ in
          let text = (value as? String) ?? (value as? URL)?.absoluteString
            ?? (value as? NSAttributedString)?.string
            ?? (value as? Data).flatMap { String(data: $0, encoding: .utf8) } ?? ""
          self?.save(text)
        }
        return
      }
      if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
        provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { [weak self] value, _ in
          self?.save((value as? URL)?.absoluteString ?? "")
        }
        return
      }
    }
    finish()
  }
  private func save(_ text: String) {
    // 上限防超大文本塞爆 App Group
    let trimmed = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(10000))
    if !trimmed.isEmpty {
      UserDefaults(suiteName: "group.gs.vi.daminghq")?.set(trimmed, forKey: "ky-pending-text")
    }
    DispatchQueue.main.async { self.finish() }
  }
  private func finish() {
    extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
  }
}
