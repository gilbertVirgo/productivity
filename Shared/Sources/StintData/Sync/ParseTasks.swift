import Foundation
import Supabase
import Core

private struct ParseRequest: Encodable {
    struct P: Encodable { let id: UUID; let name: String }
    struct Card: Encodable { let id: UUID; let title: String; let project_id: UUID? }
    let transcript: String
    let projects: [P]
    let board: [Card]? // nil is left out: the server then behaves as it did before boards
    let now: String // spoken past times are read against it (spec 2026-12-03)
}
private struct ParseResponse: Decodable { let tasks: [ParsedTask] }

extension SyncEngine {
    /// Calls the `parse-tasks` edge function with the signed-in user's token. Throws on any non-2xx (503 = no AI key yet).
    public func parseTasks(transcript: String, projects: [Project], board: [TaskItem] = [], now: Date = .now) async throws -> [ParsedTask] {
        let body = ParseRequest(transcript: transcript, projects: projects.map { .init(id: $0.id, name: $0.name) },
                                board: board.isEmpty ? nil : board.prefix(200).map { .init(id: $0.id, title: $0.title, project_id: $0.project?.id) },
                                now: VoiceTasks.wireNow(now))
        let r: ParseResponse = try await client.functions.invoke("parse-tasks", options: FunctionInvokeOptions(body: body),
                                                                 decoder: JSONDecoder())
        return r.tasks
    }
}
