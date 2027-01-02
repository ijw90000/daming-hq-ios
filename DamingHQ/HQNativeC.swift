import SwiftUI
import Foundation
import AVFoundation

// HQNativeC.swift —— 伴侣/邮箱对齐模块共用小工具（宽容 JSON 解析 + 输入框/卡片样式）。
// Ai伴侣实现见 HQCompanionAlign.swift（对齐安卓 v16.7），邮箱大师见 HQMailAlign.swift（对齐安卓 v1.11）。
// 全局 HQ_TEXT/HQ_CARD/HQ_ACCENT/HQ_GOLD/HQ_FS()/HQKeychain/HQFaceIDThen 由 HQViews.swift 提供。

// MARK: - 通用小工具（宽容解析服务端 JSON 信封）

struct HQNCError: LocalizedError {
  let text: String
  var errorDescription: String? { text }
}

enum HQNC {
  static func str(_ v: Any?) -> String {
    if let s = v as? String { return s }
    if let n = v as? NSNumber { return n.stringValue }
    return ""
  }
  static func firstStr(_ d: [String: Any], _ keys: [String]) -> String {
    for k in keys {
      let s = str(d[k]).trimmingCharacters(in: .whitespacesAndNewlines)
      if !s.isEmpty { return s }
    }
    return ""
  }
  // 从信封里找数组：顶层本身、或常见键、或 data 子信封里的常见键
  static func array(_ root: Any, _ keys: [String]) -> [[String: Any]] {
    if let a = root as? [[String: Any]] { return a }
    if let a = root as? [Any] { return a.compactMap { $0 as? [String: Any] } }
    guard let d = root as? [String: Any] else { return [] }
    for k in keys {
      if let a = d[k] as? [[String: Any]] { return a }
      if let a = d[k] as? [Any] {
        let rows = a.compactMap { $0 as? [String: Any] }
        if !rows.isEmpty { return rows }
      }
    }
    if let inner = d["data"] { return array(inner, keys) }
    return []
  }
  static func dict(_ root: Any, _ keys: [String]) -> [String: Any] {
    guard let d = root as? [String: Any] else { return [:] }
    for k in keys { if let v = d[k] as? [String: Any] { return v } }
    if let inner = d["data"] as? [String: Any] {
      let r = dict(inner, keys)
      if !r.isEmpty { return r }
      return inner
    }
    return d
  }
  static func errText(_ root: Any, status: Int) -> String {
    if let d = root as? [String: Any] {
      let m = firstStr(d, ["error", "message", "msg", "detail"])
      if !m.isEmpty { return m }
      if let e = d["error"] as? [String: Any] {
        let m = firstStr(e, ["message", "name", "code"])
        if !m.isEmpty { return m }
      }
    }
    if let s = root as? String, !s.isEmpty { return String(s.prefix(200)) }
    return "服务器返回 HTTP \(status)"
  }
  static func int(_ v: Any?) -> Int {
    if let n = v as? NSNumber { return n.intValue }
    if let s = v as? String { return Int(s) ?? 0 }
    return 0
  }
  static func bool(_ v: Any?) -> Bool {
    if let b = v as? Bool { return b }
    if let n = v as? NSNumber { return n.boolValue }
    if let s = v as? String { return s == "true" || s == "1" }
    return false
  }
  // id 可能是数字也可能是字符串：纯数字时按数字发，其余按字符串发
  static func idValue(_ id: String) -> Any {
    if let n = Int(id) { return n }
    return id
  }
}

extension View {
  func hqncInput() -> some View {
    self.padding(11)
      .background(HQ_CARD)
      .cornerRadius(12)
      .foregroundColor(HQ_TEXT)
      .font(.system(size: 15 * HQ_FS()))
  }
  func hqncCard() -> some View {
    self.padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(HQ_CARD)
      .cornerRadius(16)
      .overlay(RoundedRectangle(cornerRadius: 16).stroke(HQ_GOLD.opacity(0.35), lineWidth: 1))
  }
}

