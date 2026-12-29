// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

public struct NoodletWindowOptions: Codable, Sendable, Equatable {
  public enum Kind: String, Codable, Sendable { case standard, floating, preview }
  public enum Background: String, Codable, Sendable { case opaque, translucent, transparent }
  /// true, false, "tall" for no title bar but its buttons as low as beside a toolbar, or "none" for
  /// a noodlet that draws its own title bar and window buttons.
  public enum Titlebar: Codable, Sendable {
    case visible, hidden, tall, none
    public init(from decoder: Decoder) throws {
      let value = try decoder.singleValueContainer()
      if let visible = try? value.decode(Bool.self) {
        self = visible ? .visible : .hidden
      } else {
        switch try value.decode(String.self) {
        case "tall": self = .tall
        case "none": self = .none
        default:
          throw DecodingError.dataCorruptedError(
            in: value, debugDescription: "titlebar must be true, false, \"tall\" or \"none\".")
        }
      }
    }
    public func encode(to encoder: Encoder) throws {
      var value = encoder.singleValueContainer()
      switch self {
      case .visible: try value.encode(true)
      case .hidden: try value.encode(false)
      case .tall: try value.encode("tall")
      case .none: try value.encode("none")
      }
    }
  }
  /// The size of the small window the noodlet can switch to while it runs.
  public struct Mini: Codable, Sendable, Equatable {
    public var width: Int
    public var height: Int
  }
  /// Whether closing the window of the noodlet's own app quits it, or only puts the window away while it runs on.
  /// In Noodle Applet closing always ends it.
  public enum Close: String, Codable, Sendable { case quit, hide }
  public var type: Kind = .standard
  public var background: Background = .opaque
  public var resizable = true
  public var rememberFrame = false
  public var titlebar = Titlebar.visible
  /// Set, the window has no title bar, which is what macOS rounds, and this radius instead.
  public var cornerRadius: Double?
  public var width: Int?
  public var height: Int?
  public var minWidth: Int?
  public var minHeight: Int?
  public var maxWidth: Int?
  public var maxHeight: Int?
  /// Set, the noodlet has a mini window.
  public var mini: Mini?
  public var close: Close = .quit
  public init() {}
  enum CodingKeys: String, CodingKey {
    case type, background, resizable, rememberFrame, titlebar, cornerRadius, width, height, minWidth, minHeight,
      maxWidth, maxHeight, mini, close
  }
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    type = try c.decodeIfPresent(Kind.self, forKey: .type) ?? .standard
    background = try c.decodeIfPresent(Background.self, forKey: .background) ?? .opaque
    resizable = try c.decodeIfPresent(Bool.self, forKey: .resizable) ?? true
    rememberFrame = try c.decodeIfPresent(Bool.self, forKey: .rememberFrame) ?? false
    titlebar = try c.decodeIfPresent(Titlebar.self, forKey: .titlebar) ?? .visible
    cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius)
    width = try c.decodeIfPresent(Int.self, forKey: .width)
    height = try c.decodeIfPresent(Int.self, forKey: .height)
    minWidth = try c.decodeIfPresent(Int.self, forKey: .minWidth)
    minHeight = try c.decodeIfPresent(Int.self, forKey: .minHeight)
    maxWidth = try c.decodeIfPresent(Int.self, forKey: .maxWidth)
    maxHeight = try c.decodeIfPresent(Int.self, forKey: .maxHeight)
    mini = try c.decodeIfPresent(Mini.self, forKey: .mini)
    close = try c.decodeIfPresent(Close.self, forKey: .close) ?? .quit
  }
  public func validate() throws {
    if titlebar == .tall, type == .preview {
      throw AppletError(#""titlebar": "tall" needs a standard or floating window."#)
    }
    if let cornerRadius {
      guard titlebar == .none, type != .preview else {
        throw AppletError(#"cornerRadius needs "titlebar": "none" and a standard or floating window."#)
      }
      guard (0...100).contains(cornerRadius) else {
        throw AppletError("cornerRadius must be between 0 and 100 points.")
      }
    }
    for value in [width, height, minWidth, minHeight, maxWidth, maxHeight, mini?.width, mini?.height].compactMap({ $0 }) {
      guard (120...4096).contains(value) else {
        throw AppletError("Window dimensions must be between 120 and 4096 points.")
      }
    }
    guard (minWidth ?? 120) <= (maxWidth ?? 4096), (minHeight ?? 120) <= (maxHeight ?? 4096) else {
      throw AppletError("Window minimum dimensions cannot exceed maximum dimensions.")
    }
    if let width, !((minWidth ?? 120)...(maxWidth ?? 4096)).contains(width) {
      throw AppletError("Window width is outside its minimum and maximum.")
    }
    if let height, !((minHeight ?? 120)...(maxHeight ?? 4096)).contains(height) {
      throw AppletError("Window height is outside its minimum and maximum.")
    }
  }
  public func size(width requestedWidth: Int? = nil, height requestedHeight: Int? = nil) -> CGSize {
    CGSize(
      width: CGFloat(min(max(requestedWidth ?? width ?? 900, minWidth ?? 120), maxWidth ?? 4096)),
      height: CGFloat(
        min(max(requestedHeight ?? height ?? 620, minHeight ?? 120), maxHeight ?? 4096)))
  }
}
