import Foundation
import Testing

@testable import LitmusCore

/// Copying a project and writing every mutant into the copy.
///
/// Built on a real directory in a temporary folder: the rules being checked are
/// about what is on disk, and a fake file system would only test the fake.
@Suite("Project injection")
struct ProjectInjectionTests {
    /// A tree written under a fresh temporary directory, removed afterwards.
    private final class Sandbox {
        let root: URL

        init(_ files: [String: String]) throws {
            root = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("litmus-tests-\(UUID().uuidString)")

            for (path, contents) in files {
                let file = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try contents.write(to: file, atomically: true, encoding: .utf8)
            }
        }

        deinit {
            try? FileManager.default.removeItem(at: root)
        }

        func read(_ path: String) -> String? {
            try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
    }

    private static let mutable = """
    func f(_ a: Bool, _ b: Bool) -> Bool {
        return a && b
    }
    """

    private func inject(
        _ files: [String: String],
        include: String? = nil
    ) throws -> (result: ProjectInjection.Result, copy: Sandbox) {
        let source = try Sandbox(files)
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("litmus-copy-\(UUID().uuidString)")

        let result = try ProjectInjection(include: include)(
            project: source.root,
            workingCopy: destination
        )

        // Wrapped so the copy is cleaned up with the same deinit.
        let copy = try Sandbox([:])
        try? FileManager.default.removeItem(at: copy.root)
        try FileManager.default.moveItem(at: destination, to: copy.root)

        return (result, copy)
    }

    // MARK: - what gets mutated

    @Test("writes the mutants into the copy and leaves the original alone")
    func leavesOriginalAlone() throws {
        let source = try Sandbox(["Sources/A.swift": Self.mutable])
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("litmus-copy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destination) }

        let result = try ProjectInjection()(project: source.root, workingCopy: destination)

        #expect(!result.mutants.isEmpty)
        #expect(source.read("Sources/A.swift") == Self.mutable)

        let copied = try String(
            contentsOf: destination.appendingPathComponent("Sources/A.swift"),
            encoding: .utf8
        )
        #expect(copied.contains("__litmus_"))
    }

    /// The copy used to be hardlinks, and a driver appended to a test file in
    /// it turned up in the user's project. Whatever writes to the copy in
    /// place has to leave the original alone.
    @Test("keeps the original safe from writes made in place in the copy")
    func inPlaceWriteStaysInCopy() throws {
        let source = try Sandbox([
            "Sources/A.swift": Self.mutable,
            "Tests/ATests.swift": "// test\n",
        ])
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("litmus-copy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destination) }

        _ = try ProjectInjection()(project: source.root, workingCopy: destination)

        let copied = destination.appendingPathComponent("Tests/ATests.swift")
        let handle = try FileHandle(forWritingTo: copied)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("// appended in place\n".utf8))
        try handle.close()

        #expect(source.read("Tests/ATests.swift") == "// test\n")
    }

    /// Test code is the thing being measured. Mutating it would let the suite
    /// grade itself.
    @Test("skips a Tests directory")
    func skipsTests() throws {
        let (result, copy) = try inject([
            "Sources/A.swift": Self.mutable,
            "Tests/ATests.swift": Self.mutable,
        ])

        #expect(result.mutants.allSatisfy { $0.filePath.contains("Sources") })
        #expect(copy.read("Tests/ATests.swift") == Self.mutable)
    }

    @Test("skips a Test directory too")
    func skipsSingularTest() throws {
        let (result, copy) = try inject([
            "Sources/A.swift": Self.mutable,
            "Test/ATests.swift": Self.mutable,
        ])

        #expect(result.mutants.allSatisfy { $0.filePath.contains("Sources") })
        #expect(copy.read("Test/ATests.swift") == Self.mutable)
    }

    /// The manifest is Swift, and rewriting it would change how the package
    /// builds rather than what it does.
    @Test("leaves Package.swift alone")
    func skipsManifest() throws {
        let (result, copy) = try inject([
            "Package.swift": Self.mutable,
            "Sources/A.swift": Self.mutable,
        ])

        #expect(result.mutants.allSatisfy { !$0.filePath.hasSuffix("Package.swift") })
        #expect(copy.read("Package.swift") == Self.mutable)
    }

    @Test("ignores files that are not Swift")
    func skipsNonSwift() throws {
        let (result, _) = try inject([
            "Sources/A.swift": Self.mutable,
            "Sources/notes.md": Self.mutable,
            "Sources/A.swift.bak": Self.mutable,
        ])

        #expect(result.mutants.allSatisfy { $0.filePath.hasSuffix("/A.swift") })
    }

    /// Dependency stores are linked to the original, because the build needs
    /// them and generated module maps name them by absolute path: a copy of
    /// its own made clang see every module twice. They are never mutated.
    @Test("links dependency stores to the original without mutating them")
    func linksDependencies() throws {
        let source = try Sandbox([
            "Sources/A.swift": Self.mutable,
            "Tuist/.build/checkouts/Other/B.swift": Self.mutable,
            "Pods/Lib/C.swift": Self.mutable,
        ])
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("litmus-copy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destination) }

        let result = try ProjectInjection()(project: source.root, workingCopy: destination)

        #expect(result.mutants.allSatisfy { $0.filePath.contains("/Sources/") })

        for linked in ["Tuist/.build", "Pods"] {
            let target = try FileManager.default.destinationOfSymbolicLink(
                atPath: destination.appendingPathComponent(linked).path
            )
            #expect(target == source.root.appendingPathComponent(linked).path)
        }

        #expect(source.read("Tuist/.build/checkouts/Other/B.swift") == Self.mutable)
    }

    /// A local package inside an app keeps its own `.build`, and the copy links
    /// it. The walk skipped that link with `skipDescendants()`, which on a link
    /// holds over to the next directory: everything in `Core`, read right after
    /// `.build`, went unmutated without a word.
    @Test("mutates the directories read after a linked dependency store")
    func walksPastLinkedStores() throws {
        let source = try Sandbox([
            "Modules/.build/debug/Stale.swift": Self.mutable,
            "Modules/Core/A.swift": Self.mutable,
            "Modules/Data/B.swift": Self.mutable,
            "Modules/Domain/C.swift": Self.mutable,
            "Modules/Feature/D.swift": Self.mutable,
        ])
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("litmus-copy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destination) }

        let result = try ProjectInjection()(project: source.root, workingCopy: destination)

        #expect(Set(result.mutants.map(\.fileName)) == ["A.swift", "B.swift", "C.swift", "D.swift"])
    }

    /// SwiftPM builds into the package's own `.build`. Linking that one would
    /// build mutants into the user's, so it is left for the copy to remake.
    @Test("leaves a package's own build directory out")
    func skipsRootBuildDirectory() throws {
        let (_, copy) = try inject([
            "Sources/A.swift": Self.mutable,
            ".build/debug/Stale.swift": Self.mutable,
        ])

        #expect(copy.read(".build/debug/Stale.swift") == nil)
    }

    /// Build output is regenerable, so it is not copied at all.
    @Test("leaves build output out of the copy")
    func skipsBuildOutput() throws {
        let (result, copy) = try inject([
            "Sources/A.swift": Self.mutable,
            "build/Stale.swift": Self.mutable,
            "DerivedData/Old.swift": Self.mutable,
        ])

        #expect(result.mutants.allSatisfy { $0.filePath.contains("/Sources/") })
        #expect(copy.read("build/Stale.swift") == nil)
        #expect(copy.read("DerivedData/Old.swift") == nil)
    }

    // MARK: - narrowed runs

    private static let twoFunctions = """
    func f(_ a: Bool, _ b: Bool) -> Bool {
        return a && b
    }
    func g(_ a: Int, _ b: Int) -> Bool {
        return a == b
    }
    """

    /// The build repair can only take out a mutant it was handed. One left in
    /// the file but out of the run — on a line the change did not touch — that
    /// the compiler rejected was a switch it could not name, so it took out
    /// every mutant in the file, the ones on the change included.
    @Test("writes only the mutants on the changed lines into the copy")
    func writesOnlyChanged() throws {
        let source = try Sandbox(["Sources/A.swift": Self.twoFunctions])
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("litmus-copy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destination) }

        let result = try ProjectInjection(changed: ChangedLines(lines: ["Sources/A.swift": [5]]))(
            project: source.root, workingCopy: destination
        )

        let copied = try String(contentsOf: destination.appendingPathComponent("Sources/A.swift"), encoding: .utf8)
        #expect(!result.mutants.isEmpty)
        #expect(result.mutants.allSatisfy { $0.line == 5 })
        #expect(result.unchanged > 0)
        #expect(Self.switches(in: copied) == Set(result.mutants.map { MutationSwitch.flagName($0.switchName) }))
        #expect(copied.contains("return a && b"))
    }

    /// Coverage narrows the same way, and a mutant no test reaches is as
    /// much out of the run.
    @Test("writes only the mutants a test reaches into the copy")
    func writesOnlyReached() throws {
        let source = try Sandbox(["Sources/A.swift": Self.twoFunctions])
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("litmus-copy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destination) }

        let coverage = Coverage(files: [
            "Sources/A.swift": .lines(covered: [1, 2, 3], accounted: [1, 2, 3, 4, 5, 6]),
        ])
        let result = try ProjectInjection(coverage: coverage)(project: source.root, workingCopy: destination)

        let copied = try String(contentsOf: destination.appendingPathComponent("Sources/A.swift"), encoding: .utf8)
        #expect(!result.mutants.isEmpty)
        #expect(result.mutants.allSatisfy { $0.line == 2 })
        #expect(result.uncovered > 0)
        #expect(Self.switches(in: copied) == Set(result.mutants.map { MutationSwitch.flagName($0.switchName) }))
        #expect(copied.contains("return a == b"))
    }

    /// The switches a file declares, one per mutant written into it.
    private static func switches(in source: String) -> Set<String> {
        let declared = try! NSRegularExpression(pattern: #"private var (__litmus_\w+): Bool \{ __litmus_on"#)
        let range = NSRange(source.startIndex..., in: source)
        return Set(declared.matches(in: source, range: range).compactMap {
            Range($0.range(at: 1), in: source).map { String(source[$0]) }
        })
    }

    // MARK: - bookkeeping

    @Test("counts files that had nothing to mutate")
    func countsUntouched() throws {
        let (result, _) = try inject([
            "Sources/A.swift": Self.mutable,
            "Sources/Empty.swift": "struct Empty { let value = 1 }",
            "Sources/AlsoEmpty.swift": "enum Nothing {}",
        ])

        #expect(result.untouched == 2)
    }

    @Test("narrows to the paths asked for")
    func include() throws {
        let (result, copy) = try inject([
            "Sources/Wanted.swift": Self.mutable,
            "Sources/Other.swift": Self.mutable,
        ], include: "Wanted")

        #expect(!result.mutants.isEmpty)
        #expect(result.mutants.allSatisfy { $0.filePath.hasSuffix("Wanted.swift") })
        #expect(copy.read("Sources/Other.swift") == Self.mutable)
    }

    /// Order is what makes a plan comparable between runs.
    @Test("returns mutants in a stable order")
    func stableOrder() throws {
        let files = ["C", "A", "B"].reduce(into: [String: String]()) {
            $0["Sources/\($1).swift"] = Self.mutable
        }

        // Compared by name: each run copies into its own temporary directory,
        // so the paths differ by a prefix that says nothing about order.
        let first = try inject(files).result.mutants.map(\.fileName)
        let second = try inject(files).result.mutants.map(\.fileName)

        #expect(first == second)
        // Two each: the connector, and the value returned.
        #expect(first == ["A.swift", "A.swift", "B.swift", "B.swift", "C.swift", "C.swift"])
    }
}
