import Foundation

// launchd owns only this short-lived login launcher. Runtime Hosts never become
// members of a keep-alive service that an app update could terminate.
let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
guard app.pathExtension == "app" else { exit(1) }
let open = Process()
open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
open.arguments = ["-g", "-a", app.path, "--args", "--background"]
do { try open.run(); open.waitUntilExit(); exit(open.terminationStatus) } catch { exit(1) }
