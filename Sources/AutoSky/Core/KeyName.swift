import Foundation

enum KeyName {
  static func canonical(_ raw: String) -> String {
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch name {
    case "左", "左键", "左方向键", "向左", "向左键", "方向键左", "左箭头", "←", "arrowleft", "arrow_left",
      "left arrow":
      return "left"
    case "右", "右键", "右方向键", "向右", "向右键", "方向键右", "右箭头", "→", "arrowright", "arrow_right",
      "right arrow":
      return "right"
    case "上", "上键", "上方向键", "向上", "向上键", "方向键上", "上箭头", "↑", "arrowup", "arrow_up", "up arrow":
      return "up"
    case "下", "下键", "下方向键", "向下", "向下键", "方向键下", "下箭头", "↓", "arrowdown", "arrow_down",
      "down arrow":
      return "down"
    case "return", "enter", "回车", "kp_enter":
      return "enter"
    case "super", "meta", "command", "cmd", "super_l", "super_r":
      return "cmd"
    case "control", "ctrl", "control_l", "control_r":
      return "ctrl"
    case "option", "opt", "alt", "alt_l", "alt_r":
      return "alt"
    case "back_space", "backspace":
      return "backspace"
    case "page_up", "pageup", "prior":
      return "pageup"
    case "page_down", "pagedown", "next":
      return "pagedown"
    case "escape", "esc":
      return "esc"
    default: return name
    }
  }
}
