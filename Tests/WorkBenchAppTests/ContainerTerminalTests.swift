import Foundation
import Testing
@testable import WorkBench

/// A podman runner that records every command without running podman, so
/// the container lifecycle is tested as a command sequence. The store runs
/// podman on the main thread here, but the recorder stays thread-safe like
/// the git recorder it mirrors.
final class PodmanRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var commands: [[String]] = []
    /// Whether `container exists` reports the container as present; flipping
    /// this simulates the container having been created (or lost with the
    /// podman machine).
    var containerExists = false
    /// When set, every command fails with this message.
    var failure: String?

    var runner: WorkUnitStore.PodmanRunner {
        { arguments in
            self.lock.lock()
            self.commands.append(arguments)
            let exists = self.containerExists
            let failure = self.failure
            self.lock.unlock()
            if let failure {
                throw NSError(domain: "PodmanRecorder", code: 125,
                              userInfo: [NSLocalizedDescriptionKey: failure])
            }
            if arguments.first == "container", arguments.contains("exists"), !exists {
                throw NSError(domain: "PodmanRecorder", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "no such container"])
            }
            // `podman save -o <path> <tag>` writes a real file so the
            // archive's tar step has something to compress; a load reads it
            // back. Everything else just records.
            if arguments.first == "save",
               let outputIndex = arguments.firstIndex(of: "-o"),
               arguments.indices.contains(outputIndex + 1) {
                try? "stub-image-\(UUID().uuidString)".write(to: URL(fileURLWithPath: arguments[outputIndex + 1]),
                                                             atomically: true,
                                                             encoding: .utf8)
            }
            return ""
        }
    }

    /// The commands recorded so far, name by first argument.
    func recorded(startingWith prefix: String) -> [[String]] {
        lock.lock()
        defer { lock.unlock() }
        return commands.filter { $0.first == prefix }
    }
}

/// Covers container-backed terminals: the spec's backward-compatible
/// decoding, the launch configuration a container unit resolves to, the
/// podman command sequence with a fake runner, and the graceful fallback
/// when podman is missing or failing.
@Suite("Container-backed terminals")
@MainActor
struct ContainerTerminalTests {

    @MainActor
    private struct Fixture {
        let root: URL
        let reviewsDirectory: URL
        let recorder: PodmanRecorder
        let workUnits: WorkUnitStore

        /// `podmanInstalled` false simulates a machine without podman.
        init(podmanInstalled: Bool = true) {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("container-tests-\(UUID().uuidString)", isDirectory: true)
                .standardizedFileURL
            self.root = root
            reviewsDirectory = root.appendingPathComponent("Reviews", isDirectory: true)
            let recorder = PodmanRecorder()
            self.recorder = recorder
            workUnits = WorkUnitStore(reviewsDirectory: reviewsDirectory,
                                      git: { _, _ in
                                          throw NSError(domain: "ContainerTerminalTests", code: 1,
                                                        userInfo: [NSLocalizedDescriptionKey: "git must not run here"])
                                      },
                                      podman: recorder.runner,
                                      podmanBinaryPath: { podmanInstalled ? "/usr/bin/podman" : nil })
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// The archive round-trip fixture: a real ArchiveStore (real tar by
    /// default) against a store whose podman is a recorder, so the image's
    /// ride through the tarball is exercised for real.
    @MainActor
    private struct ArchiveFixture {
        let root: URL
        let reviewsDirectory: URL
        let archivesDirectory: URL
        let recorder: PodmanRecorder
        let workUnits: WorkUnitStore
        let store: DocumentStore
        let chats: ChatStore
        let archives: ArchiveStore

        init(tar: @escaping ArchiveStore.TarRunner = { try ArchiveStore.runTar($0) }) {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("container-archive-\(UUID().uuidString)", isDirectory: true)
                .standardizedFileURL
            self.root = root
            reviewsDirectory = root.appendingPathComponent("Reviews", isDirectory: true)
            archivesDirectory = root.appendingPathComponent("Archives", isDirectory: true)
            let recorder = PodmanRecorder()
            self.recorder = recorder
            workUnits = WorkUnitStore(reviewsDirectory: reviewsDirectory,
                                      git: { _, _ in
                                          throw NSError(domain: "ContainerTerminalTests", code: 1,
                                                        userInfo: [NSLocalizedDescriptionKey: "git must not run here"])
                                      },
                                      podman: recorder.runner,
                                      podmanBinaryPath: { "/usr/bin/podman" })
            store = DocumentStore(hasLiveTerminalProcess: { _ in false },
                                  removeTerminalSession: { _ in },
                                  sessionDefaults: makeScratchDefaults(),
                                  labels: LabelStore(storageURL: root.appendingPathComponent("labels.json")))
            chats = ChatFixture(chatStorageURL: nil).chat
            archives = ArchiveStore(directory: archivesDirectory, tar: tar)
        }

        func cleanUp() {
            store.closeAll()
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test("a unit record without a container decodes as local; with one, the spec round-trips")
    func specDecodesAcrossGenerations() throws {
        let legacy = """
        {
          "id": "0F2C1E60-8A5D-4C0B-9B2C-2A4A5F7A1234",
          "prURL": "https://github.com/owner/repo/pull/12",
          "title": "owner/repo #12",
          "worktreePath": "/tmp/reviews/owner-repo-12-1A2B3C4D/worktree",
          "createdAt": "2025-01-02T03:04:05Z"
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let local = try decoder.decode(WorkUnit.self, from: Data(legacy.utf8))
        #expect(local.container == nil)

        let imageOnly = try decoder.decode(WorkUnit.self, from: Data("""
        {
          "id": "0F2C1E60-8A5D-4C0B-9B2C-2A4A5F7A1234",
          "title": "Notes",
          "kind": "group",
          "container": { "image": "docker.io/library/ubuntu:24.04" },
          "createdAt": "2025-01-02T03:04:05Z"
        }
        """.utf8))
        let spec = try #require(imageOnly.container)
        #expect(spec.image == "docker.io/library/ubuntu:24.04")
        #expect(spec.resolvedShell == "/bin/bash")
        #expect(spec.allowsNetwork)
        #expect(spec.mountMode == "rw")

        // The spec round-trips with its customizations intact.
        let full = WorkUnit(title: "Notes",
                            container: ContainerSpec(image: "quay.io/fedora/fedora:40",
                                                     shell: "/bin/zsh",
                                                     networkAccess: false,
                                                     hostFileAccess: "ro"))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(full)
        let restored = try decoder.decode(WorkUnit.self, from: data)
        #expect(restored.container == full.container)
    }

    @Test("a container-backed unit's terminal resolves to podman exec, creating the container first")
    func launchCreatesContainerThenExecs() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Sandbox")
        let name = WorkUnitStore.containerName(for: group.id)
        let workspace = try #require(group.baseFolderURL)

        // A unit without a container stays local, and runs no podman.
        #expect(fixture.workUnits.terminalLaunch(forWorkUnitID: group.id) == nil)

        fixture.workUnits.setContainer(ContainerSpec(image: "docker.io/library/ubuntu:24.04"),
                                       for: group.id)

        let launch = try #require(fixture.workUnits.terminalLaunch(forWorkUnitID: group.id))
        #expect(launch.executable == "/usr/bin/podman")
        #expect(launch.arguments == ["exec", "-it", "-w", "/workspace", name, "/bin/bash"])
        #expect(launch.failureSuggestion != nil)
        let run = fixture.recorder.recorded(startingWith: "run")
        #expect(run == [["run", "-d", "--name", name,
                         "-v", "\(workspace.path):/workspace:rw",
                         "docker.io/library/ubuntu:24.04", "sleep", "infinity"]])

        // Once the container exists, opening another terminal only starts it
        // (in case the podman machine was rebooted) and execs again.
        fixture.recorder.containerExists = true
        let second = try #require(fixture.workUnits.terminalLaunch(forWorkUnitID: group.id))
        #expect(second.arguments == launch.arguments)
        #expect(fixture.recorder.recorded(startingWith: "start") == [["start", name]])
        #expect(fixture.recorder.recorded(startingWith: "run").count == 1)
    }

    @Test("the spec's restrictions shape the container: network off, sealed or read-only mounts")
    func restrictionsShapeTheContainer() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Sealed")
        fixture.workUnits.setContainer(ContainerSpec(image: "img",
                                                     networkAccess: false,
                                                     hostFileAccess: "none"),
                                       for: group.id)
        let name = WorkUnitStore.containerName(for: group.id)
        _ = try #require(fixture.workUnits.terminalLaunch(forWorkUnitID: group.id))
        #expect(fixture.recorder.recorded(startingWith: "run") == [["run", "-d", "--name", name,
                                                                    "--network", "none",
                                                                    "img", "sleep", "infinity"]])

        let readonly = try fixture.workUnits.createGroup(title: "ReadOnly")
        fixture.workUnits.setContainer(ContainerSpec(image: "img", hostFileAccess: "ro"),
                                       for: readonly.id)
        let readonlyLaunch = try #require(fixture.workUnits.terminalLaunch(forWorkUnitID: readonly.id))
        #expect(readonlyLaunch.arguments.contains("-w"))
        let arguments = fixture.recorder.recorded(startingWith: "run").last
        #expect(arguments?.contains("-v") == true)
        #expect(arguments?.contains { $0.hasSuffix(":/workspace:ro") } == true)

        // A sealed container mounts no workspace, so exec cannot cd into
        // /workspace; the image's default working directory is used.
        let sealedLaunch = try #require(fixture.workUnits.terminalLaunch(forWorkUnitID: group.id))
        #expect(sealedLaunch.arguments == ["exec", "-it",
                                           WorkUnitStore.containerName(for: group.id),
                                           "/bin/bash"])
    }

    @Test("a failing podman falls back to a local shell with a note, once per unit")
    func failureFallsBackWithNote() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Sandbox")
        fixture.workUnits.setContainer(ContainerSpec(image: "img"), for: group.id)
        fixture.recorder.failure = "machine not running"

        #expect(fixture.workUnits.terminalLaunch(forWorkUnitID: group.id) == nil)
        let note = try #require(fixture.workUnits.containerFallbackNote)
        #expect(note.contains("could not be started"))
        fixture.workUnits.dismissContainerFallbackNote()
        #expect(fixture.workUnits.containerFallbackNote == nil)

        // The note is not repeated for the same unit this app run.
        #expect(fixture.workUnits.terminalLaunch(forWorkUnitID: group.id) == nil)
        #expect(fixture.workUnits.containerFallbackNote == nil)
    }

    @Test("no podman installed falls back with its own note")
    func missingPodmanFallsBack() throws {
        let fixture = Fixture(podmanInstalled: false)
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Sandbox")
        fixture.workUnits.setContainer(ContainerSpec(image: "img"), for: group.id)

        #expect(fixture.workUnits.terminalLaunch(forWorkUnitID: group.id) == nil)
        let note = try #require(fixture.workUnits.containerFallbackNote)
        #expect(note.contains("podman is not installed"))
    }

    @Test("a container group's archive carries its committed image, and restore loads it")
    func archiveCarriesAndRestoresImage() async throws {
        let fixture = ArchiveFixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Sandbox")
        fixture.workUnits.setContainer(ContainerSpec(image: "docker.io/library/ubuntu:24.04"),
                                       for: group.id)
        // The group had a terminal open at some point, so its container
        // exists to commit.
        fixture.recorder.containerExists = true

        let archive = try await fixture.archives.archive(group.id,
                                                         workUnits: fixture.workUnits,
                                                         documents: fixture.store,
                                                         chats: fixture.chats)

        #expect(archive.imageFile == "image.tar")
        #expect(fixture.archives.note == nil)
        let tag = WorkUnitStore.handoffImageTag(for: group.id)
        let commit = fixture.recorder.recorded(startingWith: "commit")
        #expect(commit == [["commit", WorkUnitStore.containerName(for: group.id), tag]])
        let save = fixture.recorder.recorded(startingWith: "save")
        #expect(save.count == 1)
        #expect(save.first?.dropFirst().first == "-o")
        // The container stops before tar reads the workspace, so nothing
        // inside it can write mid-archive.
        #expect(fixture.recorder.recorded(startingWith: "stop")
                == [["stop", WorkUnitStore.containerName(for: group.id)]])

        try await fixture.archives.restore(archive.id,
                                           workUnits: fixture.workUnits,
                                           documents: fixture.store,
                                           chats: fixture.chats)

        let load = fixture.recorder.recorded(startingWith: "load")
        #expect(load.count == 1)
        #expect(load.first?.contains("-i") == true)
        // The restored unit points at the committed image, so its installed
        // packages survive; the container is created from it on the next
        // terminal open. The base image it replaced is remembered, so a
        // later archive that cannot carry its image falls back to it.
        let restored = try #require(fixture.workUnits.unit(group.id))
        #expect(restored.container?.image == tag)
        #expect(restored.container?.baseImage == "docker.io/library/ubuntu:24.04")

        // And its next terminal creates the container from that image.
        fixture.recorder.containerExists = false
        _ = try #require(fixture.workUnits.terminalLaunch(forWorkUnitID: group.id))
        let run = fixture.recorder.recorded(startingWith: "run").last
        #expect(run?.contains(tag) == true)
    }

    @Test("a re-archive that cannot carry its image falls back to the base image")
    func rearchiveWithoutPodmanFallsBackToBaseImage() async throws {
        let fixture = ArchiveFixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Sandbox")
        fixture.workUnits.setContainer(ContainerSpec(image: "docker.io/library/ubuntu:24.04"),
                                       for: group.id)
        fixture.recorder.containerExists = true
        let first = try await fixture.archives.archive(group.id,
                                                       workUnits: fixture.workUnits,
                                                       documents: fixture.store,
                                                       chats: fixture.chats)
        try await fixture.archives.restore(first.id,
                                           workUnits: fixture.workUnits,
                                           documents: fixture.store,
                                           chats: fixture.chats)

        // The re-archive cannot commit an image (podman failing here) and
        // carries no container, so its spec must not promise the handoff
        // tag — the restoring machine would not have it.
        fixture.recorder.failure = "podman machine not running"
        let second = try await fixture.archives.archive(group.id,
                                                        workUnits: fixture.workUnits,
                                                        documents: fixture.store,
                                                        chats: fixture.chats)
        #expect(second.imageFile == nil)
        let archivedSpec = try #require(second.units.first?.unit.container)
        #expect(archivedSpec.image == "docker.io/library/ubuntu:24.04")

        // The recipient restores without loading anything, and the next
        // terminal still creates a container from a real image.
        try await fixture.archives.restore(second.id,
                                           workUnits: fixture.workUnits,
                                           documents: fixture.store,
                                           chats: fixture.chats)
        let restored = try #require(fixture.workUnits.unit(group.id))
        #expect(restored.container?.image == "docker.io/library/ubuntu:24.04")
        fixture.recorder.failure = nil
        fixture.recorder.containerExists = false
        _ = try #require(fixture.workUnits.terminalLaunch(forWorkUnitID: group.id))
        #expect(fixture.recorder.recorded(startingWith: "run").last?
            .contains("docker.io/library/ubuntu:24.04") == true)
    }

    @Test("archiving without a working podman skips the image and says so")
    func archiveWithoutPodmanSkipsImage() async throws {
        let fixture = ArchiveFixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Sandbox")
        fixture.workUnits.setContainer(ContainerSpec(image: "img"), for: group.id)
        fixture.recorder.failure = "podman machine not running"

        let archive = try await fixture.archives.archive(group.id,
                                                         workUnits: fixture.workUnits,
                                                         documents: fixture.store,
                                                         chats: fixture.chats)

        // The archive still carries everything that matters; the note says
        // what was skipped.
        #expect(archive.imageFile == nil)
        let note = try #require(fixture.archives.note)
        #expect(note.contains("image was not included"))
        fixture.archives.dismissNote()
        #expect(fixture.archives.note == nil)
    }

    @Test("a failed archive restarts the stopped containers")
    func failedArchiveRestartsContainers() async throws {
        let fixture = ArchiveFixture(tar: { _ in throw ArchiveError.tarFailed("disk full") })
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Sandbox")
        fixture.workUnits.setContainer(ContainerSpec(image: "img"), for: group.id)
        fixture.recorder.containerExists = true

        await #expect(throws: ArchiveError.tarFailed("disk full")) {
            try await fixture.archives.archive(group.id,
                                               workUnits: fixture.workUnits,
                                               documents: fixture.store,
                                               chats: fixture.chats)
        }

        let name = WorkUnitStore.containerName(for: group.id)
        // The container stopped before the (failed) compression and starts
        // again with it, so the group keeps working.
        #expect(fixture.recorder.recorded(startingWith: "stop") == [["stop", name]])
        #expect(fixture.recorder.recorded(startingWith: "start") == [["start", name]])
        #expect(fixture.workUnits.unit(group.id)?.container != nil)
    }

    @Test("a restore whose image will not load still restores the group")
    func restoreWithUnloadableImageStillRestores() async throws {
        let fixture = ArchiveFixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Sandbox")
        fixture.workUnits.setContainer(ContainerSpec(image: "docker.io/library/ubuntu:24.04"),
                                       for: group.id)
        fixture.recorder.containerExists = true
        let archive = try await fixture.archives.archive(group.id,
                                                         workUnits: fixture.workUnits,
                                                         documents: fixture.store,
                                                         chats: fixture.chats)
        #expect(archive.imageFile == "image.tar")

        // The restoring machine cannot load the image (podman missing
        // there, say). Everything else comes back; the container is created
        // from the base image on the next terminal open.
        fixture.recorder.failure = "no podman here"
        try await fixture.archives.restore(archive.id,
                                           workUnits: fixture.workUnits,
                                           documents: fixture.store,
                                           chats: fixture.chats)

        let restored = try #require(fixture.workUnits.unit(group.id))
        #expect(restored.container?.image == "docker.io/library/ubuntu:24.04")
        let note = try #require(fixture.archives.note)
        #expect(note.contains("could not be loaded"))
    }

    @Test("archives without an image file decode as before")
    func legacyArchiveDecodesWithoutImage() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let group = WorkUnit(title: "Notes",
                             createdAt: Date(timeIntervalSince1970: 0))
        let archive = GroupArchive(id: UUID(), title: "Notes",
                                   archivedAt: Date(timeIntervalSince1970: 0),
                                   units: [ArchivedUnit(unit: group, payloadPath: nil)],
                                   tabs: SavedView(name: "Notes", paths: []),
                                   conversations: [:],
                                   bundledFiles: [:],
                                   payloadBytes: 0)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let restored = try decoder.decode(GroupArchive.self, from: encoder.encode(archive))
        #expect(restored.imageFile == nil)
        #expect(restored.units == archive.units)
    }

    @Test("deleting a unit removes its container")
    func deleteRemovesContainer() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Sandbox")
        fixture.workUnits.setContainer(ContainerSpec(image: "img"), for: group.id)
        let name = WorkUnitStore.containerName(for: group.id)

        try fixture.workUnits.delete(group.id)

        // The container is removed even after its spec was cleared mid-life,
        // so a "Run Terminals Locally" detour cannot orphan it.
        #expect(fixture.recorder.recorded(startingWith: "rm")
                .allSatisfy { $0 == ["rm", "-f", name] })
        #expect(fixture.recorder.recorded(startingWith: "rm").count == 2)
    }

    @Test("clearing a unit's container spec removes the live container")
    func clearingSpecRemovesContainer() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Sandbox")
        fixture.workUnits.setContainer(ContainerSpec(image: "img"), for: group.id)
        let name = WorkUnitStore.containerName(for: group.id)
        fixture.recorder.containerExists = true

        fixture.workUnits.setContainer(nil, for: group.id)

        #expect(fixture.recorder.recorded(startingWith: "rm").last == ["rm", "-f", name])
    }

    @Test("changing a unit's container spec drops the old container so restrictions apply")
    func changedSpecRecreatesContainer() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Sandbox")
        let name = WorkUnitStore.containerName(for: group.id)
        fixture.workUnits.setContainer(ContainerSpec(image: "img",
                                                     networkAccess: true,
                                                     hostFileAccess: "rw"),
                                       for: group.id)
        fixture.recorder.containerExists = true
        _ = try #require(fixture.workUnits.terminalLaunch(forWorkUnitID: group.id))
        #expect(fixture.recorder.recorded(startingWith: "run").isEmpty)

        // Tightening the restrictions must not leave the permissive
        // container running: saving drops it, and the next launch recreates.
        fixture.workUnits.setContainer(ContainerSpec(image: "img",
                                                     networkAccess: false,
                                                     hostFileAccess: "ro"),
                                       for: group.id)
        #expect(fixture.recorder.recorded(startingWith: "rm").last == ["rm", "-f", name])
        // The removal really happened, so the next launch builds a fresh
        // container from the tightened spec.
        fixture.recorder.containerExists = false
        _ = try #require(fixture.workUnits.terminalLaunch(forWorkUnitID: group.id))
        let run = fixture.recorder.recorded(startingWith: "run")
        #expect(run.count == 1)
        #expect(run.first?.contains("--network") == true)
        #expect(run.first?.contains { $0.hasSuffix(":/workspace:ro") } == true)
    }

    @Test("a changed base folder drops a unit's container so the mount follows")
    func changedBaseFolderRecreatesContainer() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Sandbox")
        fixture.workUnits.setContainer(ContainerSpec(image: "img"), for: group.id)
        let name = WorkUnitStore.containerName(for: group.id)
        fixture.recorder.containerExists = true

        let chosen = fixture.root.appendingPathComponent("Chosen", isDirectory: true)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        fixture.workUnits.setBaseFolder(chosen.path, for: group.id)

        #expect(fixture.recorder.recorded(startingWith: "rm").last == ["rm", "-f", name])
    }

    @Test("a session for a container launch validates the podman binary and shows its suggestion")
    func sessionValidatesContainerLaunch() {
        let session = TerminalSession(
            terminal: TerminalTab(workingDirectory: FileManager.default.temporaryDirectory),
            launch: TerminalLaunch(executable: "/nonexistent/podman-\(UUID().uuidString)",
                                   arguments: ["exec", "-it", "workbench-ab12cd34", "/bin/bash"],
                                   failureSuggestion: "Run `podman machine start`."))

        #expect(session.hasExited)
        #expect(session.failureReason?.contains("could not be found or run") == true)
        #expect(session.failureSuggestion == "Run `podman machine start`.")
    }

    @Test("the store hands its session provider the resolved launch for the tab's unit")
    func documentStoreResolvesLaunch() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Sandbox")
        fixture.workUnits.setContainer(ContainerSpec(image: "img"), for: group.id)
        let launch = try #require(fixture.workUnits.terminalLaunch(forWorkUnitID: group.id))

        var resolvedID: WorkUnit.ID?
        var resolvedLaunch: TerminalLaunch?
        let stub = TerminalSession(
            terminal: TerminalTab(workingDirectory: FileManager.default.temporaryDirectory),
            shellPath: "/nonexistent/shell-\(UUID().uuidString)")
        let store = DocumentStore(
            terminalSessionProvider: { terminal, _, launch in
                resolvedID = terminal.workUnitID
                resolvedLaunch = launch()
                return stub
            },
            terminalLaunchResolver: { id in
                guard id == group.id else { return nil }
                return launch
            })
        defer { store.closeAll() }

        store.openTerminal(inGroup: group)
        let terminal = try #require(store.terminals.last)
        _ = store.session(terminal.id)

        #expect(resolvedID == group.id)
        #expect(resolvedLaunch == launch)
    }
}
