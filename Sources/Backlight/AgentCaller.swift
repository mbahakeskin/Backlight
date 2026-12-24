import Foundation

/// Who a call is for, carried along with it (a task-local) into everything it does: the tab opened last is this
/// caller's own, and a call whose agent took it back or has left stops at its next step. An "Allow" given after the agent
/// had gone still did the click.
nonisolated final class AgentCaller: @unchecked Sendable {
    @TaskLocal static var now: AgentCaller?

    /// The agent, as its bridge names itself: a number made for each start of it, and one for all of a shell's `--call`s,
    /// which are a program each.
    let session: String
    private let lock = NSLock()
    private var left = false

    init(session: String) { self.session = session }

    func leave() { lock.withLock { left = true } }
    var gone: Bool { lock.withLock { left } }

    /// The call under way was taken back.
    static var isGone: Bool { now?.gone == true }
    static let farewell = "The agent took this call back, or left, before it was done: nothing more was done."
}
