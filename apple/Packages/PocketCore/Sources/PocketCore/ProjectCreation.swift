import Foundation

public enum ProjectCreation {
    public typealias Call = (String, JSON) async throws -> JSON

    /// Comparison only; the original path is always sent to the execution host.
    public static func pathKey(_ path: String) -> String {
        var value = path.replacingOccurrences(of: "\\", with: "/")
        if value.lowercased().hasPrefix("//?/unc/") { value = "//" + String(value.dropFirst(8)) }
        else if value.hasPrefix("//?/"), String(value.dropFirst(4)).range(of: "^[A-Za-z]:/", options: .regularExpression) != nil { value = String(value.dropFirst(4)) }
        if value.hasPrefix("//") || value.range(of: "^[A-Za-z]:/", options: .regularExpression) != nil {
            while value.hasSuffix("/") { value.removeLast() }; return value.lowercased()
        }
        var unix = path
        while unix.hasSuffix("/"), unix.count > 1 { unix.removeLast() }
        return unix
    }
    public static func contains(_ project: JSON, directory: String) -> Bool {
        project["roots"].array.contains { pathKey($0["path"].string) == pathKey(directory) }
    }
    public static func canRegister(_ runtime: Runtime) -> Bool {
        ["project/list", "project/read", "project/create", "thread/name/set"].allSatisfy { runtime.supports($0) } && runtime.field("projectId", method: "thread/start")
    }
    public static func create(runtime: Runtime, directory: String, project: String?, register: Bool, makeDirectory: Bool,
                              read: Call, write: Call) async throws -> JSON {
        guard runtime.supports("thread/start") else { throw PocketError.unavailable("这个运行端暂不支持新建对话。") }
        if project != nil || register {
            guard runtime.field("projectId", method: "thread/start"), runtime.supports("thread/name/set") else { throw PocketError.unavailable("这个运行端暂不支持项目对话。") }
        }
        var projectID = project
        if register, projectID == nil {
            guard canRegister(runtime), !directory.isEmpty else { throw PocketError.unavailable("请填写项目目录，并选择支持项目的运行端。") }
            var cursor: JSON = .null, seen: Set<JSON> = []
            repeat {
                var params: JSON = ["limit": 100]; if !cursor.isNull { params["cursor"] = cursor }
                let page = try await read("project/list", params)
                if let existing = page["data"].array.first(where: { contains($0, directory: directory) }), let id = existing["id"].optionalString { projectID = id; break }
                cursor = page["nextCursor"]
                if !cursor.isNull, !seen.insert(cursor).inserted { throw PocketError.protocolFailure("project_cursor") }
            } while !cursor.isNull
            if projectID == nil {
                if makeDirectory {
                    guard runtime.supports("fs/createDirectory") else { throw PocketError.unavailable("这个运行端暂不支持创建目录。") }
                    _ = try await write("fs/createDirectory", ["path": .string(directory), "recursive": false])
                }
                let name = directory.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? "项目"
                let created = try await write("project/create", ["name": .string(name), "roots": [["path": .string(directory)]], "idempotencyKey": .string(UUID().uuidString)])
                guard let id = created["project"]["id"].optionalString else { throw PocketError.protocolFailure("project_create") }
                let verified = try await read("project/read", ["projectId": .string(id)])
                guard verified["project"]["id"].string == id, contains(verified["project"], directory: directory) else { throw PocketError.protocolFailure("project_readback") }
                projectID = id
            }
        }
        var params: JSON = [:]
        if !directory.isEmpty { params["cwd"] = .string(directory) }
        if let projectID { params["projectId"] = .string(projectID) }
        let created = try await write("thread/start", params)
        guard let id = created["thread"]["id"].optionalString else { throw PocketError.protocolFailure("thread_start") }
        if projectID != nil {
            // The desktop persists project association when the new thread is
            // named. This sends no user turn and preserves the native identity.
            _ = try await write("thread/name/set", ["threadId": .string(id), "name": "新对话"])
        }
        let verified = try await read("thread/read", ["threadId": .string(id), "includeTurns": false])
        guard verified["thread"]["id"].string == id, projectID == nil || verified["thread"]["projectId"].string == projectID else { throw PocketError.protocolFailure("thread_readback") }
        return created["thread"].merging(verified["thread"].object)
    }
}
