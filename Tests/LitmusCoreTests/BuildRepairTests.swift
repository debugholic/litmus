import Foundation
import Testing

@testable import LitmusCore

/// Taking out the mutants a build rejected, on a real injected copy.
@Suite("Build repair")
struct BuildRepairTests {
    private static let source = """
    func f(_ a: Int, _ b: Int) -> Bool {
        let first = a < b
        let second = a == b
        return first && second
    }
    """

    /// An original with one file, and its injected working copy.
    private final class Injected {
        let project: URL
        let copy: URL
        let mutants: [Mutant]

        /// `changed` narrows the run to those lines, as `--changed` does.
        init(_ source: String, changed: Set<Int>? = nil) throws {
            let base = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("litmus-repair-\(UUID().uuidString)")
            project = base.appendingPathComponent("Project")
            copy = base.appendingPathComponent("Copy")

            let sources = project.appendingPathComponent("Sources")
            try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
            try source.write(
                to: sources.appendingPathComponent("Sample.swift"), atomically: true, encoding: .utf8
            )
            mutants = try ProjectInjection(
                changed: changed.map { ChangedLines(lines: ["Sources/Sample.swift": $0]) }
            )(project: project, workingCopy: copy).mutants
        }

        deinit {
            try? FileManager.default.removeItem(at: project.deletingLastPathComponent())
        }

        var file: String { copy.appendingPathComponent("Sources/Sample.swift").path }
        var text: String { (try? String(contentsOfFile: file, encoding: .utf8)) ?? "" }

        func lineNumber(containing mutant: Mutant) -> Int {
            let flag = MutationSwitch.flagName(mutant.switchName)
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            return (lines.firstIndex { $0.contains(flag) && !$0.contains("private var") } ?? 0) + 1
        }

        /// One repair for the life of the copy, as a run has.
        lazy var repairer = BuildRepair(project: project, workingCopy: copy)

        func repair(_ log: String) throws -> BuildRepair.Outcome {
            try repairer(log: log, mutants: mutants)
        }

        /// Compiles the copy and repairs it until it builds, as a run does,
        /// with the real compiler's errors. What comes back is every mutant
        /// the repair took out.
        func buildRepairing() throws -> [Mutant] {
            var left = mutants
            var removed: [Mutant] = []

            for _ in 0..<10 {
                guard let log = try Self.compile(file) else { return removed }
                let outcome = try repairer(log: log, mutants: left)
                guard !outcome.changedNothing else { throw Unrepaired(log: log) }

                let ids = Set(outcome.removed.map(\.switchName))
                left.removeAll { ids.contains($0.switchName) }
                removed += outcome.removed
            }
            throw Unrepaired(log: try Self.compile(file) ?? "")
        }

        struct Unrepaired: Error {
            let log: String
        }

        /// The compiler's errors for one file, or nil when it builds.
        private static func compile(_ file: String) throws -> String? {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            process.arguments = ["swiftc", "-typecheck", file]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            try process.run()
            let log = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? nil : String(decoding: log, as: UTF8.self)
        }
    }

    /// `+` on two arrays: the mutant to `-` builds neither as a call nor as
    /// a copy.
    private static let arrays = """
    func all(_ mine: [Int], _ builtIn: [Int]) -> [Int] {
        return mine + builtIn
    }
    func isEmpty(_ count: Int) -> Bool {
        return count == 0
    }
    """

    /// A call takes numbers, `Comparable` and `Equatable`; a copy of the
    /// expression takes whatever the original did. Only a copy that fails
    /// too means the mutant itself does not build.
    @Test("moves an operator the compiler rejected back to a copy, and takes it out if that fails too")
    func namedLine() throws {
        let injected = try Injected(Self.source)
        let rejected = try #require(injected.mutants.first { $0.description.contains("<") })
        let flag = MutationSwitch.flagName(rejected.switchName)

        let first = try injected.repair(
            "\(injected.file):\(injected.lineNumber(containing: rejected)):20: error: cannot convert value"
        )

        #expect(first.removed.isEmpty)
        #expect(first.moved == 1)
        #expect(injected.text.contains("(\(flag) ? (a >= b) : (a < b))"))
        for kept in injected.mutants {
            #expect(injected.text.contains(MutationSwitch.flagName(kept.switchName)))
        }

        let second = try injected.repair(
            "\(injected.file):\(injected.lineNumber(containing: rejected)):20: error: binary operator '>=' cannot be applied"
        )

        #expect(second.removed == [rejected])
        #expect(second.moved == 0)
        #expect(!injected.text.contains(flag))
    }

    /// `.now() + delay` does not fit the numeric helper; the call removed
    /// on the same line was taken out with it, and it builds fine.
    @Test("keeps a mutant that shares a line with an operator it moves back")
    func sharedLine() throws {
        let injected = try Injected("""
        import Foundation
        func f(_ delay: Double) {
            schedule(at: Date() + delay)
        }
        func schedule(at date: Date) {}
        """)
        let call = try #require(injected.mutants.first { $0.operator == "RemoveSideEffects" })
        let plus = try #require(injected.mutants.first { $0.description == "changed + to -" })
        let lines = injected.text.split(separator: "\n", omittingEmptySubsequences: false)
        let line = injected.lineNumber(containing: plus)
        let at = try #require(lines[line - 1].range(of: "Date()")).lowerBound.utf16Offset(in: lines[line - 1]) + 1

        let outcome = try injected.repair("\(injected.file):\(line):\(at): error: cannot convert value of type 'Date'")

        #expect(outcome.removed.isEmpty)
        #expect(outcome.moved == 1)
        #expect(injected.text.contains(MutationSwitch.flagName(call.switchName)))

        // The copy fails too: only the switch the error is inside comes out.
        let copied = injected.text.split(separator: "\n", omittingEmptySubsequences: false)
        let row = try #require(copied.firstIndex { $0.contains("(\(MutationSwitch.flagName(plus.switchName)) ?") })
        let column = try #require(copied[row].range(of: "Date() - delay")).lowerBound.utf16Offset(in: copied[row]) + 1
        let second = try injected.repair("\(injected.file):\(row + 1):\(column): error: binary operator '-' cannot be applied")

        #expect(second.removed == [plus])
        #expect(injected.text.contains(MutationSwitch.flagName(call.switchName)))
    }

    @Test("finds the call an error points into when the flag is on another line")
    func multilineCall() throws {
        let file = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("litmus-call-\(UUID().uuidString).swift")
        defer { try? FileManager.default.removeItem(at: file) }
        try """
        let x = __litmus_add(__litmus_outer, a, __litmus_mul(__litmus_inner, b,
            c.value))
        let y = 1
        """.write(to: file, atomically: true, encoding: .utf8)

        #expect(BuildRepair.innermostFlag(at: (file.path, 2, 7)) == "__litmus_inner")
        #expect(BuildRepair.innermostFlag(at: (file.path, 3, 9)) == nil)
    }

    @Test("takes out the whole file when the line has no switch on it")
    func unnamedLine() throws {
        let injected = try Injected(Self.source)

        let first = try injected.repair("\(injected.file):1:1: error: something further down broke")

        // An error no switch is around is not a call's: nothing is moved
        // back, and the file's mutants come out at once.
        #expect(first.moved == 0)
        #expect(Set(first.removed.map(\.switchName)) == Set(injected.mutants.map(\.switchName)))
        #expect(injected.text == Self.source)
    }

    @Test("leaves everything alone when the error is in a file litmus did not write")
    func foreignFile() throws {
        let injected = try Injected(Self.source)
        let before = injected.text

        let outcome = try injected.repair("/elsewhere/Other.swift:3:1: error: no such module 'Lottie'")

        #expect(outcome.changedNothing)
        #expect(injected.text == before)
    }

    // MARK: - with the compiler

    @Test("takes out only the mutant the compiler rejects")
    func compiledWholeFile() throws {
        let injected = try Injected(Self.arrays)
        let minus = try #require(injected.mutants.first { $0.line == 2 && $0.description == "changed + to -" })

        let removed = try injected.buildRepairing()

        #expect(removed == [minus])
    }

    /// `--changed` used to write the whole file's mutants and run only the
    /// change's. The compiler rejected one on a line the change did not
    /// touch, the repair was not handed it and could not name it, and it
    /// took every mutant in the file out — eight on the change, none of
    /// them rejected, reported as the compiler's.
    @Test("narrowed to a change, takes out nothing the compiler did not reject")
    func compiledChange() throws {
        let injected = try Injected(Self.arrays, changed: [5])
        #expect(!injected.mutants.isEmpty)
        #expect(injected.mutants.allSatisfy { $0.line == 5 })

        let removed = try injected.buildRepairing()

        #expect(removed.isEmpty)
    }

    @Test("narrowed to a change with a rejected mutant on it, takes out only that one")
    func compiledChangeWithRejection() throws {
        let injected = try Injected(Self.arrays, changed: [2, 5])
        let minus = try #require(injected.mutants.first { $0.line == 2 && $0.description == "changed + to -" })
        #expect(injected.mutants.contains { $0.line == 5 })

        let removed = try injected.buildRepairing()

        #expect(removed == [minus])
    }

    @Test("reads only error lines from a build log")
    func parsesErrors() {
        let log = """
        /p/A.swift:12:5: error: cannot find 'x' in scope
        /p/B.swift:3:1: warning: unused
        note: something
        /p/C.swift:7:9: error: type mismatch
        """

        #expect(BuildRepair.errors(in: log).map(\.path) == ["/p/A.swift", "/p/C.swift"])
        #expect(BuildRepair.errors(in: log).map(\.line) == [12, 7])
    }

    @Test("reads an error line swift build coloured")
    func coloured() {
        let log = "/p/A.swift:10:75: \u{1B}[1;31merror: \u{1B}[1;39mrequires Comparable\u{1B}[0;0m"

        #expect(BuildRepair.errors(in: log).map(\.line) == [10])
    }

    @Test("reads a syntax error swift build writes path last")
    func pathLast() {
        let log = """
        error: /p/My Project/A.swift:227:85 consecutive statements on a line must be separated by ';': FixIt(sourceRange: SourceRange(path: "/p/My Project/A.swift", startLine: 227))
        error: SwiftDriver LitmusCore normal arm64 failed with a nonzero exit code.
        error: Build failed
        """

        let errors = BuildRepair.errors(in: log)
        #expect(errors.map(\.path) == ["/p/My Project/A.swift"])
        #expect(errors.map(\.line) == [227])
        #expect(errors.map(\.column) == [85])
    }
}
