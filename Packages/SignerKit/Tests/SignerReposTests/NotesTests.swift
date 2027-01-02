import SignerRepos
import Testing

struct NotesTests {
    @Test(arguments: [
        ("# New\n## Fixes\n- one\n  * two\n#3 stays", "New\nFixes\n• one\n  • two\n#3 stays"),
        ("**Bold** and `code`, 2 * 3 - 1", "Bold and code, 2 * 3 - 1"),
        ("Built from me/app@a284976d1543cbd774218816a2b1ef93ccae8baf.", "Built from me/app@a284976."),
        // A checksum is longer than a commit, and half of one would be wrong.
        (String(repeating: "ab", count: 32), String(repeating: "ab", count: 32)),
        ("-\n- \n-no", "-\n• \n-no"),
    ])
    func takesMarkupOut(text: String, plain: String) { #expect(text.withoutMarkup == plain) }

    @Test func takesEmptyLinesOut() { #expect("a\n\n \n\nb\nc".withoutEmptyLines == "a\nb\nc") }

    /// As long as a repo may make them, and made to keep an expression busy.
    @Test(arguments: ["\n", "\n ", " ", "#", "-", "- ", "*", "a", "\n-", "\n#", "\t\n"])
    func isQuick(part: String) {
        let text = "a" + String(repeating: part, count: 20000 / part.count) + "b"
        let time = ContinuousClock().measure { _ = text.withoutMarkup.withoutEmptyLines }
        // It takes milliseconds. Going through it again from every line took longer than ten seconds.
        #expect(time < .seconds(2))
    }
}
