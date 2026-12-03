import Foundation

public func isQRDeviceLoginLink(_ value: String) -> Bool {
    guard let components = URLComponents(string: value), components.scheme?.lowercased() == "tg",
          components.host?.lowercased() == "login", components.path.isEmpty || components.path == "/",
          let token = components.queryItems?.last(where: { $0.name == "token" && $0.value?.isEmpty == false })?.value else {
        return false
    }
    var base64 = token.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    base64.append(String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4))
    return Data(base64Encoded: base64)?.isEmpty == false
}
