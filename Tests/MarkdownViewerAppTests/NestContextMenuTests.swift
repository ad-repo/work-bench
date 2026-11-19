import Foundation
import Testing
@testable import MarkdownViewer

/// Covers the single context menu shared by empty groups and git-backed nests.
@Suite("Nest context menu")
@MainActor
struct NestContextMenuTests {

    @Test("an empty group shows add and management actions, never worktree actions")
    func emptyGroupActions() {
        let group = WorkUnit(title: "Release notes")
        let actions = NestMenuActions.for(group, canOpenSourceInBrowser: false)

        #expect(actions == NestMenuActions(
            showsGroupAdd: true,
            showsGroupManagement: true))
        #expect(!actions.showsOpenSource)
        #expect(!actions.showsWorktreeActions)
        #expect(!actions.showsArchive)
    }

    @Test("a worktree review shows worktree actions through the same menu model")
    func worktreeReviewActions() {
        let unit = WorkUnit(
            sourceURL: URL(string: "https://github.com/owner/repo/pull/12")!,
            kind: .pullRequest,
            title: "owner/repo #12",
            worktreePath: "/tmp/reviews/owner-repo-12/worktree")
        let actions = NestMenuActions.for(unit, canOpenSourceInBrowser: true)

        #expect(actions == NestMenuActions(
            showsOpenSource: true,
            showsWorktreeActions: true,
            showsArchive: true))
        #expect(!actions.showsGroupAdd)
        #expect(!actions.showsGroupManagement)
    }

    @Test("a non-web worktree source hides only the open-in-browser actions")
    func nonWebWorktreeSource() {
        let unit = WorkUnit(
            sourceURL: URL(string: "git@github.com:owner/repo.git")!,
            kind: .clone,
            title: "repo",
            worktreePath: "/tmp/reviews/repo/worktree")
        let actions = NestMenuActions.for(unit, canOpenSourceInBrowser: false)

        #expect(!actions.showsOpenSource)
        #expect(actions.showsWorktreeActions)
        #expect(actions.showsArchive)
        #expect(!actions.showsGroupAdd)
    }
}
