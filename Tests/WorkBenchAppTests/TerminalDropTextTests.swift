import Foundation
import Testing
@testable import WorkBench

/// Covers the text a file drop sends to a terminal: paths are shell-quoted and
/// joined, so a dropped picture is referenced in the console rather than
/// opened as a document.
@Suite("Terminal file drops")
struct TerminalDropTextTests {

    @Test("a plain path is single-quoted and trails a space")
    func plainPath() {
        let url = URL(fileURLWithPath: "/tmp/photo.png")
        #expect(TerminalDropText.shellArguments(for: [url]) == "'/tmp/photo.png' ")
    }

    @Test("spaces stay inside one quoted argument")
    func spaces() {
        let url = URL(fileURLWithPath: "/Users/me/My Pictures/cat.png")
        #expect(TerminalDropText.shellArguments(for: [url])
                == "'/Users/me/My Pictures/cat.png' ")
    }

    @Test("an embedded single quote is escaped")
    func embeddedQuote() {
        let url = URL(fileURLWithPath: "/tmp/it's here.png")
        #expect(TerminalDropText.shellArguments(for: [url]) == "'/tmp/it'\\''s here.png' ")
    }

    @Test("several paths are separated by spaces")
    func severalPaths() {
        let urls = [URL(fileURLWithPath: "/tmp/a.png"), URL(fileURLWithPath: "/tmp/b.png")]
        #expect(TerminalDropText.shellArguments(for: urls) == "'/tmp/a.png' '/tmp/b.png' ")
    }

    @Test("no URLs produce no text")
    func empty() {
        #expect(TerminalDropText.shellArguments(for: []) == "")
    }
}
