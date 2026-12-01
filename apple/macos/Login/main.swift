import Foundation
import ServiceManagement

@main struct PocketLogin {
    static func main() async {
        let service = SMAppService.agent(plistName: "dev.codexpocket.login.plist")
        do {
            guard CommandLine.arguments.count == 2 else { throw LoginError.invalidAction }
            switch CommandLine.arguments[1] {
            case "Enable": try service.register()
            case "Disable": try await service.unregister()
            case "Status": break
            case "OpenSettings": SMAppService.openSystemSettingsLoginItems()
            default: throw LoginError.invalidAction
            }
            let status = service.status
            let result: [String: Any] = [
                "enabled": status == .enabled,
                "registered": status == .enabled || status == .requiresApproval,
                "requiresApproval": status == .requiresApproval
            ]
            let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            FileHandle.standardOutput.write(data)
        } catch {
            FileHandle.standardError.write(Data("macos_login_registration_failed\n".utf8))
            exit(1)
        }
    }
    enum LoginError: Error { case invalidAction }
}
