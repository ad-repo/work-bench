import Foundation
import Testing
@testable import MarkdownViewer

@Suite("Repository source parsing")
struct RepositorySourceTests {

    @Test("parses an https clone URL and its browser page")
    func parsesHTTPSURL() throws {
        let source = try #require(RepositorySource.parse(" https://github.com/owner/repo.git "))

        #expect(source.cloneURL.absoluteString == "https://github.com/owner/repo.git")
        #expect(source.browserURL?.absoluteString == "https://github.com/owner/repo")
        #expect(source.name == "repo")
        #expect(source.safeName == "repo")
    }

    @Test("parses an scp-style GitHub remote into ssh and https URLs")
    func parsesSCPStyleRemote() throws {
        let source = try #require(RepositorySource.parse("git@github.com:owner/my-repo.git"))

        #expect(source.cloneURL.absoluteString == "ssh://git@github.com/owner/my-repo.git")
        #expect(source.browserURL?.absoluteString == "https://github.com/owner/my-repo")
        #expect(source.name == "my-repo")
        #expect(source.safeName == "my-repo")
    }

    @Test("parses a local path without inventing a browser page")
    func parsesLocalPath() throws {
        let source = try #require(RepositorySource.parse("/tmp/My Repo.git"))

        #expect(source.cloneURL.path == "/tmp/My Repo.git")
        #expect(source.browserURL == nil)
        #expect(source.name == "My Repo")
        #expect(source.safeName == "My-Repo")
    }

    @Test("rejects input that is not a repository URL or path")
    func rejectsInvalidInput() {
        for input in ["", "not a url", "owner/repo", "ftp://host/repo.git",
                      "https:///repo.git", "git@host:", "https://host/"] {
            #expect(RepositorySource.parse(input) == nil, "expected \(input) to be rejected")
        }
    }
}

@Suite("Work origin parsing")
struct WorkOriginTests {

    @Test("a pull request URL carries the PR details")
    func pullRequestOrigin() throws {
        let origin = try #require(WorkOrigin.pullRequest("github.com/owner/repo/pull/7"))

        #expect(origin.kind == .pullRequest)
        #expect(origin.title == "owner/repo #7")
        #expect(origin.sourceURL.absoluteString == "https://github.com/owner/repo/pull/7")
        #expect(origin.cloneURL.absoluteString == "https://github.com/owner/repo.git")
        #expect(origin.directoryPrefix == "owner-repo-7")
    }

    @Test("a repository URL carries the clone details")
    func cloneOrigin() throws {
        let origin = try #require(WorkOrigin.clone("git@github.com:owner/repo.git"))

        #expect(origin.kind == .clone)
        #expect(origin.title == "repo")
        #expect(origin.sourceURL.absoluteString == "https://github.com/owner/repo")
        #expect(origin.cloneURL.absoluteString == "ssh://git@github.com/owner/repo.git")
        #expect(origin.directoryPrefix == "clone-repo")
    }

    @Test("each origin rejects the other kind's input")
    func rejectsWrongKind() {
        #expect(WorkOrigin.clone("https://github.com/owner/repo/pull/7") == nil)
        #expect(WorkOrigin.pullRequest("https://github.com/owner/repo.git") == nil)
    }
}
