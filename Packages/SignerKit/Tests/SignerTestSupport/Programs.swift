import Foundation

/// Small iOS programs for the tests, compiled once per run into a temporary folder.
///
/// The tools used here write nothing outside of it: clang and codesign only touch the files they are given, as long as
/// codesign signs without an identity (`-s -`). With one it would look through the keychains.
public enum Programs {
    public struct Failure: Error, CustomStringConvertible {
        public var description: String
    }

    @discardableResult
    public static func run(_ tool: String, _ arguments: [String], in folder: URL? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        let text = String(decoding: output, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw Failure(description: "\(tool) \(arguments.joined(separator: " ")): \(text)")
        }
        return text
    }

    /// A new folder that disappears again when `body` is done.
    public static func withFolder<T>(_ body: (URL) throws -> T) throws -> T {
        let folder = FileManager.default.temporaryDirectory.appending(path: "signer-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try body(folder)
    }

    public enum Kind: String, CaseIterable, Sendable {
        /// An ordinary app executable.
        case program
        /// Large enough for several pages of code.
        case largeProgram
        case library
        /// Both kinds of ARM in one file.
        case fatLibrary
        /// Built so tightly that no load command fits any more.
        case crampedLibrary
        case simulatorProgram
        case macProgram
    }

    private static let built: Result<[Kind: Data], any Error> = Result {
        try withFolder { folder in
            func compile(
                _ name: String, _ source: String, _ arguments: [String],
                sdk: [String] = ["iphoneos", "clang", "-miphoneos-version-min=16.0"]
            ) throws -> Data {
                let input = folder.appending(path: "\(name).c"), output = folder.appending(path: name)
                try Data(source.utf8).write(to: input)
                try run("/usr/bin/xcrun", ["--sdk"] + sdk + ["-o", output.path, input.path] + arguments)
                return try Data(contentsOf: output)
            }
            let program = "int main(void) { return 0; }"
            let library = "int answer(void) { return 42; }"
            let table = "const unsigned char table[] = {" + (0 ..< 90000).map { "\($0 * 7 % 251)" }
                .joined(separator: ",") + "};"
            return try [
                .program: compile("program", program, ["-arch", "arm64"]),
                .largeProgram: compile(
                    "large", table + "int main(int c, char **v) { return table[c * 1000]; }", ["-arch", "arm64"]
                ),
                .library: compile("library", library, [
                    "-arch", "arm64", "-dynamiclib", "-install_name", "@rpath/library.dylib",
                ]),
                .fatLibrary: compile("fat", library, [
                    "-arch", "arm64", "-arch", "arm64e", "-dynamiclib", "-install_name", "@rpath/fat.dylib",
                ]),
                .crampedLibrary: compile("cramped", library, [
                    "-arch", "arm64", "-dynamiclib", "-install_name", "@rpath/cramped.dylib", "-Wl,-headerpad,0x0",
                    "-Wl,-segalign,0x4000",
                ]),
                .simulatorProgram: compile(
                    "simulator", program, ["-arch", "arm64"],
                    sdk: ["iphonesimulator", "clang", "-mios-simulator-version-min=16.0"]
                ),
                .macProgram: compile("mac", program, ["-arch", "arm64"], sdk: ["macosx", "clang"]),
            ]
        }
    }

    /// Compiles something that runs on this Mac.
    public static func compileForMac(_ source: String, to output: URL, _ arguments: [String] = []) throws {
        try compile(source, to: output, for: ["macosx", "clang", "-arch", "arm64"], arguments)
    }

    /// Compiles something that would run on an iPhone.
    public static func compileForPhone(_ source: String, to output: URL, _ arguments: [String] = []) throws {
        try compile(source, to: output, for: ["iphoneos", "clang", "-miphoneos-version-min=16.0"], arguments)
    }

    private static func compile(_ source: String, to output: URL, for sdk: [String], _ arguments: [String]) throws {
        let input = output.appendingPathExtension("c")
        try Data(source.utf8).write(to: input)
        defer { try? FileManager.default.removeItem(at: input) }
        // A language in the arguments has to stand before the source to count for it.
        let language = arguments.first == "-x" ? Array(arguments.prefix(2)) : []
        try run("/usr/bin/xcrun", ["--sdk"] + sdk + language + ["-o", output.path, input.path]
            + arguments.dropFirst(language.count))
    }

    public static func contents(of kind: Kind) throws -> Data {
        try need(built.get()[kind])
    }

    /// Writes the program into a folder, ready to be run through a tool.
    public static func write(_ kind: Kind, to url: URL) throws {
        try contents(of: kind).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
}
