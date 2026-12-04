import Foundation
import PlatformKit

/// A run of an Agent's work between two pieces of prose: its thoughts, tool
/// calls and todo updates, shown in the conversation as one line.
public struct Activity: Identifiable, Equatable, Sendable {
    public let id: String
    public let parts: [TranscriptPart]
    /// Whether the Agent is still adding to it.
    public let live: Bool

    /// The run in one line: what is happening now while it is live, and
    /// what was done once it is over.
    public var summary: String {
        live ? Self.now(parts.last) : Self.done(parts)
    }

    static func now(_ part: TranscriptPart?) -> String {
        switch part {
        case .thought(_, let text): return headline(text) ?? "Thinking…"
        case .tool(let call): return call.title.isEmpty ? "Using a tool" : call.title
        case .plan: return "Updating todos"
        case .text, nil: return "Thinking…"
        }
    }

    static func done(_ parts: [TranscriptPart]) -> String {
        var tools: [ToolCall] = []
        var planned = false
        for part in parts {
            switch part {
            case .tool(let call): tools.append(call)
            case .plan: planned = true
            case .thought, .text: break
            }
        }
        let failed = tools.filter(\.failed).count
        let failure = failed == 0 ? "" : ", \(failed) failed"
        switch tools.count {
        case 0: return planned ? "Updated todos" : "Thought it through"
        case 1: return (tools[0].title.isEmpty ? "Used a tool" : tools[0].title) + failure
        default: return "Used \(tools.count) tools" + failure
        }
    }

    /// The newest line of a thought, without its markdown marks.
    static func headline(_ thought: String) -> String? {
        for line in thought.split(separator: "\n").reversed() {
            let plain = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t#*_`>-"))
            if !plain.isEmpty { return plain }
        }
        return nil
    }
}

/// A reply as it is drawn: prose, and the work between the prose.
public enum ReplySegment: Identifiable, Equatable, Sendable {
    case prose(id: String, String)
    case activity(Activity)

    public var id: String {
        switch self {
        case .prose(let id, _): return id
        case .activity(let activity): return "activity-\(activity.id)"
        }
    }
}

extension TranscriptMessage {
    /// The reply's parts with each run of work folded into one activity.
    public var segments: [ReplySegment] {
        var segments: [ReplySegment] = []
        var run: [TranscriptPart] = []
        func close(live: Bool) {
            guard let first = run.first else { return }
            segments.append(.activity(Activity(id: first.id, parts: run, live: live)))
            run = []
        }
        for part in parts {
            if case .text(_, let text) = part {
                close(live: false)
                segments.append(.prose(id: part.id, text))
            } else {
                run.append(part)
            }
        }
        close(live: streaming)
        return segments
    }

    /// Everything the Agent did in the turn other than write prose.
    public var trace: [TranscriptPart] {
        parts.filter {
            if case .text = $0 { return false }
            return true
        }
    }

    /// Whether the reply ends in work that is still going on.
    public var endsInLiveActivity: Bool {
        guard streaming, let last = parts.last else { return false }
        if case .text = last { return false }
        return true
    }
}

extension Transcript {
    /// The thread's todos: the list the Agent last wrote.
    public var plan: [PlanEntry] {
        for message in messages.reversed() {
            for part in message.parts.reversed() {
                if case .plan(_, let entries) = part { return entries }
            }
        }
        return []
    }
}

extension Array where Element == PlanEntry {
    public var done: Int { filter { $0.status == "completed" }.count }
}
