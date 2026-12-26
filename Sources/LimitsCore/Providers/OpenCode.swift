import Foundation

/// OpenCode Go. OpenCode documents this request for showing the limits in other programs.
enum OpenCodeGo {
    static func fetch(_ context: FetchContext) async throws -> Snapshot {
        let key = try context.requireSecret()
        let response = try await context.get(URL(web: "https://opencode.ai/inference/go/v1/usage"), bearer: key)
        if response.status == 403 { throw FetchError.forbidden("У этого ключа нет подписки OpenCode Go") }
        return try parse(try response.checked().json(), now: context.now)
    }

    static func parse(_ json: JSON, now: Date) throws -> Snapshot {
        let usage = json["usage"]
        var windows: [LimitWindow] = []
        if let used = usage["rolling"]["percent"].double {
            // Until the window starts, its reset is always five hours from now, which says nothing.
            windows.append(.session(used: used / 100, resetsAt: used > 0 ? usage["rolling"]["resetsAt"].date : nil))
        }
        if let used = usage["weekly"]["percent"].double {
            windows.append(.weekly(used: used / 100, resetsAt: usage["weekly"]["resetsAt"].date))
        }
        if let used = usage["monthly"]["percent"].double {
            windows.append(.monthly(used: used / 100, resetsAt: usage["monthly"]["resetsAt"].date))
        }
        guard !windows.isEmpty else { throw FetchError.badFormat("нет лимитов OpenCode Go") }
        return Snapshot(windows: windows, fetchedAt: now)
    }
}
