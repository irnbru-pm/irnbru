import Foundation

public enum FormulaServiceAction: String, Codable, CaseIterable, Sendable {
    case run, start, restart, stop

    public var title: String {
        switch self {
        case .run: "Run for This Session"
        case .start: "Start at Login"
        case .restart: "Restart and Start at Login"
        case .stop: "Stop"
        }
    }
}

public struct FormulaServiceRow: Codable, Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public let registered: Bool
    public let loaded: Bool
    public let pid: Int?
    public let exitCode: Int?
    public let eligible: Bool
    public let issue: String?
    public var arguments: [String]?
    public var workingDirectory: String?

    public init(name: String, registered: Bool, loaded: Bool, pid: Int?, exitCode: Int?, eligible: Bool, issue: String?) {
        self.name = name; self.registered = registered; self.loaded = loaded
        self.pid = pid; self.exitCode = exitCode; self.eligible = eligible; self.issue = issue
    }

    public var status: String {
        if pid != nil { return "Running" }
        guard loaded else { return "Stopped" }
        if let exitCode, exitCode < 0 { return "Terminated by signal \(exitCode.magnitude)" }
        if let exitCode, exitCode > 0 { return "Failed (exit code \(exitCode))" }
        return "Waiting"
    }

    public func allows(_ action: FormulaServiceAction) -> Bool {
        switch action {
        case .run: eligible && !loaded && !registered
        case .start: eligible && (!loaded || !registered)
        case .restart: eligible
        case .stop: loaded || registered
        }
    }
}
