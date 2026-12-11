import XCTest
@testable import SlipCore

final class MarkdownCheckboxTests: XCTestCase {
    func testNestedCheckboxesAndCodeBlockExclusion() {
        let markdown = """
        # Sprint Checklist

        - [ ] First task
          - [x] Nested done task
            * [ ] Deeply nested task

        ```markdown
        - [ ] Fake task inside backtick fence
        - [x] Another fake task
        ```

        ~~~
        - [ ] Fake task inside tilde fence
        ~~~

        - [ ] Final real task
        """

        let found = MarkdownCheckboxHelper.findCheckboxes(in: markdown)
        XCTAssertEqual(found.count, 4)
        XCTAssertEqual(found.map { $0.isChecked }, [false, true, false, false])

        // Toggle 4th real checkbox (index 3) -> must not touch code block checkboxes!
        let toggled = MarkdownCheckboxHelper.toggleCheckbox(at: 3, in: markdown)
        XCTAssertTrue(toggled.contains("- [x] Final real task"))
        XCTAssertTrue(toggled.contains("- [ ] Fake task inside backtick fence"))
        XCTAssertTrue(toggled.contains("- [ ] Fake task inside tilde fence"))

        // Toggle 2nd real checkbox (index 1: Nested done task) from x -> space
        let toggled2 = MarkdownCheckboxHelper.toggleCheckbox(at: 1, in: toggled)
        XCTAssertTrue(toggled2.contains("  - [ ] Nested done task"))
    }
}
