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
        _ = try #require(fixture.workUnits.terminalLaunch(forWorkUnitID: readonly.id))
        let arguments = fixture.recorder.recorded(startingWith: "run").last
        #expect(arguments?.contains("-v") == true)
        #expect(arguments?.contains { $0.hasSuffix(":/workspace:ro") } == true)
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

    @Test("deleting a unit removes its container")
    func deleteRemovesContainer() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }

        let group = try fixture.workUnits.createGroup(title: "Sandbox")
        fixture.workUnits.setContainer(ContainerSpec(image: "img"), for: group.id)
        let name = WorkUnitStore.containerName(for: group.id)

        try fixture.workUnits.delete(group.id)

        #expect(fixture.recorder.recorded(startingWith: "rm")
                == [["rm", "-f", name]])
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
                resolvedLaunch = launch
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
