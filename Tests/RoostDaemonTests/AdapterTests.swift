import Testing

@testable import RoostDaemon

@Test func appleScriptEscapesQuotesBackslashesAndLineBreaks() {
    let script = OsascriptNotifier.script(
        title: #"Roost "session" \ ended"#,
        body: "First line\nSecond line"
    )

    #expect(
        script
            == #"display notification "First line\nSecond line" with title "Roost \"session\" \\ ended""#
    )
}
