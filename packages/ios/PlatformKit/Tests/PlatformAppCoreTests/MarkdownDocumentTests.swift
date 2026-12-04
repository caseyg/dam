import XCTest

@testable import PlatformAppCore

final class MarkdownDocumentTests: XCTestCase {
    func testADocumentSplitsIntoTheBlocksAReaderDraws() {
        let text = """
            ---
            title: Plan
            ---
            # Plan ##

            First line
            second line.

            - one
              carried on
              - [x] nested
            2. two
            > quoted
            > again

            ```swift
            let a = 1

            # not a heading
            ```
            ***
            | A | B |
            |---|:-:|
            | 1 | 2 |
            """
        XCTAssertEqual(
            MarkdownBlock.parse(text),
            [
                .code("title: Plan"),
                .heading(level: 1, text: "Plan"),
                .paragraph("First line second line."),
                .item(depth: 0, marker: .bullet, text: "one carried on"),
                .item(depth: 1, marker: .task(done: true), text: "nested"),
                .item(depth: 0, marker: .number("2"), text: "two"),
                .quote("quoted\nagain"),
                .code("let a = 1\n\n# not a heading"),
                .rule,
                .table([["A", "B"], ["1", "2"]]),
            ])
    }

    func testProseThatOnlyLooksLikeMarkupStaysProse() {
        XCTAssertEqual(
            MarkdownBlock.parse("#hashtag\n3.14 is pi\na | b"),
            [.paragraph("#hashtag 3.14 is pi a | b")])
    }
}
