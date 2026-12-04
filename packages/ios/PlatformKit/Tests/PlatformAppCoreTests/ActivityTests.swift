import Foundation
import Testing

@testable import PlatformAppCore
@testable import PlatformKit

@Suite struct ActivityTests {
    private func message(streaming: Bool) throws -> TranscriptMessage {
        let json = """
            {"id":"a","role":"assistant","parts":[
              {"thought":{"id":1,"_1":"First.\\n**Reading the files**"}},
              {"tool":{"_0":{"id":"t1","title":"Read README.md","kind":"read","status":"completed","output":"","diffs":[]}}},
              {"text":{"id":2,"_1":"Found it."}},
              {"plan":{"id":3,"_1":[{"content":"One","status":"completed"},{"content":"Two","status":"pending"}]}},
              {"tool":{"_0":{"id":"t2","title":"Run tests","kind":"execute","status":"failed","output":"","diffs":[]}}},
              {"tool":{"_0":{"id":"t3","title":"Run tests again","kind":"execute","status":"in_progress","output":"","diffs":[]}}}
            ],"streaming":\(streaming),"unconfirmed":false,"queued":false,"steered":false,"stopped":false,"sentHere":false}
            """
        return try JSONDecoder().decode(TranscriptMessage.self, from: Data(json.utf8))
    }

    @Test func foldsWorkBetweenProse() throws {
        let segments = try message(streaming: false).segments
        #expect(segments.count == 3)
        guard case .activity(let first) = segments[0], case .prose(_, let text) = segments[1],
            case .activity(let last) = segments[2]
        else {
            Issue.record("unexpected segments")
            return
        }
        #expect(first.summary == "Read README.md")
        #expect(text == "Found it.")
        #expect(last.summary == "Used 2 tools, 1 failed")
        #expect(!last.live)
    }

    @Test func onlyTheLastRunIsLive() throws {
        let reply = try message(streaming: true)
        guard case .activity(let first) = reply.segments[0], case .activity(let last) = reply.segments[2]
        else {
            Issue.record("unexpected segments")
            return
        }
        #expect(!first.live)
        #expect(last.live)
        #expect(last.summary == "Run tests again")
        #expect(reply.endsInLiveActivity)
        #expect(reply.trace.count == 5)
    }

    @Test func aThoughtShowsItsNewestLine() {
        #expect(Activity.headline("First.\n**Reading the files**\n") == "Reading the files")
        #expect(Activity.headline("  \n") == nil)
    }

    @Test func countsDoneTodos() throws {
        guard case .plan(_, let entries) = try message(streaming: false).parts[3] else { return }
        #expect(entries.done == 1)
    }
}
