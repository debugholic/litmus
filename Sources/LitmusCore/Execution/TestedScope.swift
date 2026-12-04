import Foundation
import SwiftParser
import SwiftSyntax

/// The source files a scheme's tests are aimed at.
///
/// Coverage says which lines ran, not which lines a test checked. With a host
/// app that difference is most of the project: launching it runs every module
/// it links, so a scheme with seven tests for one feature marked 153 files as
/// reached, and every mutant outside that feature survived — 1,200 runs to
/// learn that the Setting tests do not look at the Game module.
///
/// The build knows better. Each test target is compiled from a list of files,
/// and so is each module; the modules a test target is aimed at are the one
/// it is named after, the ones it imports with `@testable`, and the
/// `<Module>Interface` of each of those that it imports.
public struct TestedScope: Sendable, Equatable {
    /// A test target and the files it was compiled from.
    public struct TestTarget: Sendable, Equatable {
        public let name: String
        /// The test target's own sources.
        public let files: [String]
        /// The sources of the modules it tests: the one it is named after,
        /// the ones it imports with `@testable`, and their interfaces.
        let aimedAt: Set<String>

        public init(name: String, files: [String], aimedAt: Set<String> = []) {
            self.name = name
            self.files = files
            self.aimedAt = Set(aimedAt.map(TestedScope.normalise))
        }

        public func aims(at path: String) -> Bool {
            aimedAt.contains(TestedScope.normalise(path))
        }
    }

    public let modules: [String]
    let files: Set<String>
    public let testTargets: [TestTarget]
    /// The module each file was compiled into, by normalised path.
    let moduleOf: [String: String]

    public init(
        modules: [String],
        files: Set<String>,
        testTargets: [TestTarget] = [],
        moduleOf: [String: String] = [:]
    ) {
        self.modules = modules
        self.files = Set(files.map(Self.normalise))
        self.testTargets = testTargets
        self.moduleOf = Dictionary(moduleOf.map { (Self.normalise($0.key), $0.value) }) { first, _ in first }
    }

    /// The module a file was compiled into, when the build said.
    public func module(of path: String) -> String? {
        moduleOf[Self.normalise(path)]
    }

    public func contains(_ path: String) -> Bool {
        files.contains(Self.normalise(path))
    }

    static func normalise(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
}

extension TestedScope {
    /// Works the scope out from a finished build.
    ///
    /// Nil when it cannot: an unfamiliar layout, or a test target whose module
    /// is not among the ones built. A run with no scope mutates everything it
    /// was given, which is the old behaviour rather than a wrong one.
    static func from(xctestrun: URL, derivedData: URL) -> TestedScope? {
        guard
            let data = try? Data(contentsOf: xctestrun),
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
            let root = plist as? [String: Any]
        else { return nil }

        return from(testTargets: testTargetNames(in: root), derivedData: derivedData)
    }

    /// Works the scope out from the result bundle of a finished test run.
    ///
    /// `xcodebuild test`, which the coverage run uses, leaves no .xctestrun
    /// behind. The result bundle names the test bundles it ran, and the
    /// build's file lists are in the same DerivedData as they would be after
    /// build-for-testing.
    static func from(resultBundle: URL, derivedData: URL) -> TestedScope? {
        from(testTargets: testTargetNames(inResultBundle: resultBundle), derivedData: derivedData)
    }

    static func from(testTargets: [String], derivedData: URL) -> TestedScope? {
        guard !testTargets.isEmpty else { return nil }

        let fileLists = swiftFileLists(
            under: derivedData.appendingPathComponent("Build/Intermediates.noindex")
        )

        func sources(ofModule module: String) -> [String] {
            (fileLists[module] ?? []).flatMap { self.files(inSwiftFileList: $0) }
        }

        var modules: [String] = []
        var targets: [TestTarget] = []
        for target in testTargets {
            let sources = sources(ofModule: target)

            var aimedAt = [moduleName(forTestTarget: target)]
            var imported: Set<String> = []
            for source in sources {
                guard let text = try? String(contentsOfFile: source, encoding: .utf8) else { continue }
                aimedAt.append(contentsOf: testableImports(in: text))
                imported.formUnion(imports(in: text))
            }
            // A module's tests check the types its interface declares, with a
            // plain import: `DomainTipTests` builds `TipPack`s from
            // `DomainTipInterface`. Other plain imports stay out; every test
            // target in a project may import the same shared interface.
            aimedAt += aimedAt
                .map { $0 + "Interface" }
                .filter { imported.contains($0) }
            aimedAt = aimedAt.filter { fileLists[$0] != nil }

            modules.append(contentsOf: aimedAt)
            targets.append(TestTarget(
                name: target,
                files: sources.sorted(),
                aimedAt: Set(aimedAt.flatMap(sources(ofModule:)))
            ))
        }

        var seen: Set<String> = []
        modules = modules.filter { seen.insert($0).inserted }

        var moduleOf: [String: String] = [:]
        for module in modules {
            for file in sources(ofModule: module) where moduleOf[file] == nil { moduleOf[file] = module }
        }
        let files = Array(moduleOf.keys)

        guard !files.isEmpty else { return nil }
        return TestedScope(modules: modules, files: Set(files), testTargets: targets, moduleOf: moduleOf)
    }

    /// Why a test target's tests cannot all run in one process, or nil
    /// when they can.
    ///
    /// The driver reruns Swift Testing inside the process; it cannot rerun
    /// XCTest cases. Some tests would never run with the mutant on, and a
    /// mutant only they would kill would be reported as a survivor.
    static func batchIneligibility(of target: TestTarget) -> String? {
        guard !target.files.isEmpty else { return "could not find the sources of \(target.name)" }

        var swiftTesting = false
        for file in target.files {
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else {
                return "could not read \(URL(fileURLWithPath: file).lastPathComponent)"
            }
            // The driver litmus adds is an XCTestCase of its own.
            let own = text.components(separatedBy: Batch.driverMarker).first ?? text
            if Self.declaresXCTestCase(in: own) {
                return "\(target.name) has XCTest cases, which only a fresh process reruns"
            }
            if own.contains("import Testing") { swiftTesting = true }
        }

        return swiftTesting ? nil : "\(target.name) has no Swift Testing tests"
    }

    /// Whether the file declares tests XCTest runs.
    ///
    /// `: XCTestCase` alone missed a Quick spec (`: QuickSpec`, `: AsyncSpec`)
    /// and a case built on a project's own base class. A target of those and
    /// Swift Testing went to the batch, which reruns Swift Testing only, and
    /// every mutant only they would have caught came back a survivor. So a
    /// file that imports XCTest or Quick and subclasses anything counts too.
    ///
    /// Read from the parse, not the text: Litmus's own tests hold XCTest
    /// cases in string literals, as fixtures, and a pattern over the text
    /// took them for real ones and ran the target one process per mutant.
    static func declaresXCTestCase(in source: String) -> Bool {
        let tree = Parser.parse(source: source)

        var importsXCTest = false
        var subclasses: [[String]] = []
        for item in tree.statements {
            if let declaration = item.item.as(ImportDeclSyntax.self),
               let module = declaration.path.first?.name.text,
               module == "XCTest" || module == "Quick" {
                importsXCTest = true
            }
        }
        final class Classes: SyntaxVisitor {
            var inherited: [[String]] = []
            override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
                if let clause = node.inheritanceClause {
                    inherited.append(clause.inheritedTypes.map { $0.type.trimmedDescription })
                }
                return .visitChildren
            }
        }
        let classes = Classes(viewMode: .sourceAccurate)
        classes.walk(tree)
        subclasses = classes.inherited

        if subclasses.contains(where: { $0.contains("XCTestCase") }) { return true }
        return importsXCTest && !subclasses.isEmpty
    }

    /// Test target names from either `.xctestrun` layout.
    ///
    /// Format 1 keys each test target at the top level; format 2 nests them
    /// under `TestConfigurations`. Xcode writes whichever the scheme asks for.
    static func testTargetNames(in root: [String: Any]) -> [String] {
        if let configurations = root["TestConfigurations"] as? [[String: Any]] {
            return configurations
                .flatMap { $0["TestTargets"] as? [[String: Any]] ?? [] }
                .compactMap { $0["BlueprintName"] as? String }
        }

        return root.keys
            .filter { !$0.hasPrefix("__") }
            .filter { root[$0] is [String: Any] }
            .sorted()
    }

    /// The test bundles a result bundle says ran.
    static func testTargetNames(inResultBundle bundle: URL, failedOnly: Bool = false) -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["xcresulttool", "get", "test-results", "tests", "--path", bundle.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return testTargetNames(inTestResults: data, failedOnly: failedOnly)
    }

    /// The test bundles a result bundle says failed.
    ///
    /// The log's `Failing tests:` list names Swift Testing suites, not the
    /// bundles they are in; the result bundle knows which bundle each is in.
    public static func failedTestTargets(inResultBundle bundle: URL) -> [String] {
        testTargetNames(inResultBundle: bundle, failedOnly: true)
    }

    static func testTargetNames(inTestResults data: Data, failedOnly: Bool = false) -> [String] {
        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let nodes = root["testNodes"] as? [[String: Any]]
        else { return [] }

        var names: [String] = []
        func walk(_ node: [String: Any]) {
            if let type = node["nodeType"] as? String, type.hasSuffix("test bundle"),
               let name = node["name"] as? String,
               !failedOnly || node["result"] as? String == "Failed" {
                names.append(name)
            }
            for child in node["children"] as? [[String: Any]] ?? [] { walk(child) }
        }
        nodes.forEach(walk)

        var seen: Set<String> = []
        return names.filter { seen.insert($0).inserted }
    }

    /// The same scope, for a copy of the project at another path.
    ///
    /// Measured on the original and applied to litmus's working copy, where
    /// every file has the same place relative to the root.
    public func rebased(from original: URL, to copy: URL) -> TestedScope {
        let from = Self.normalise(original.path) + "/"
        let to = Self.normalise(copy.path) + "/"

        func move(_ path: String) -> String {
            let path = Self.normalise(path)
            return path.hasPrefix(from) ? to + path.dropFirst(from.count) : path
        }

        return TestedScope(
            modules: modules,
            files: Set(files.map(move)),
            testTargets: testTargets.map {
                TestTarget(name: $0.name, files: $0.files.map(move), aimedAt: Set($0.aimedAt.map(move)))
            },
            moduleOf: Dictionary(moduleOf.map { (move($0.key), $0.value) }) { first, _ in first }
        )
    }

    /// `FeatureSettingTests` tests `FeatureSetting`; `AppUITests` tests `App`.
    static func moduleName(forTestTarget target: String) -> String {
        for suffix in ["UITests", "Tests"] where target.hasSuffix(suffix) && target.count > suffix.count {
            return String(target.dropLast(suffix.count))
        }
        return target
    }

    /// Every module the source imports, with or without `@testable`.
    static func imports(in source: String) -> [String] {
        source.split(separator: "\n").compactMap { line in
            var words = line.split(whereSeparator: \.isWhitespace)
            if words.first == "@testable" { words.removeFirst() }
            guard words.count >= 2, words[0] == "import" else { return nil }
            // `import struct Foo.Bar` and `import Foo.Bar` both import Foo.
            let path = words.count >= 3 && Self.importKinds.contains(String(words[1])) ? words[2] : words[1]
            return path.split(separator: ".").first.map(String.init)
        }
    }

    private static let importKinds: Set<String> = [
        "typealias", "struct", "class", "enum", "protocol", "let", "var", "func",
    ]

    static func testableImports(in source: String) -> [String] {
        source.split(separator: "\n").compactMap { line in
            let words = line.split(whereSeparator: \.isWhitespace)
            guard words.count >= 3, words[0] == "@testable", words[1] == "import" else { return nil }
            return String(words[2])
        }
    }

    /// Every `<Name>.SwiftFileList` the build wrote, by name.
    static func swiftFileLists(under root: URL) -> [String: [URL]] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        else { return [:] }

        var lists: [String: [URL]] = [:]
        for case let url as URL in walker where url.pathExtension == "SwiftFileList" {
            lists[url.deletingPathExtension().lastPathComponent, default: []].append(url)
        }
        return lists
    }

    static func files(inSwiftFileList url: URL) -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parseSwiftFileList(text)
    }

    /// One path per line, with the shell escaping xcodebuild applies:
    /// `/Volumes/Secret\ Friend/...` is a path with a space in it.
    static func parseSwiftFileList(_ text: String) -> [String] {
        text.split(separator: "\n").map { line in
            var path = ""
            var escaped = false
            for character in line {
                if escaped {
                    path.append(character)
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else {
                    path.append(character)
                }
            }
            return path
        }
        .filter { !$0.isEmpty }
    }
}
