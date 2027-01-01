import Foundation
@testable import SignerCore
@testable import SignerMachO
import SignerTestSupport
import Testing

struct MachOTests {
    @Test func readsPrograms() throws {
        let program = try #require(MachOFile(Programs.contents(of: .program)).slices.first)
        #expect(program.kind == .executable)
        #expect(program.architecture.description == "arm64")
        #expect(program.platform == .iOS)
        #expect(program.minimumOS == 16 << 16)
        #expect(program.libraries.map(\.path) == ["/usr/lib/libSystem.B.dylib"])
        #expect(program.installName == nil)
        #expect(!program.isEncrypted)

        let library = try MachOFile(Programs.contents(of: .fatLibrary))
        #expect(library.isFat)
        #expect(library.slices.map(\.architecture.description) == ["arm64", "arm64e"])
        #expect(library.slices.map(\.architecture.isARM64e) == [false, true])
        #expect(library.slices[1].architecture.hasCurrentPointerSigning)
        #expect(library.slices.allSatisfy { $0.kind == .library && $0.installName == "@rpath/fat.dylib" })
    }

    /// Adds a library to a program, signs both and runs the result on this Mac. The kernel checks every page of it
    /// against the signature, so this only works when all of it is right.
    @Test func changedProgramsRun() throws {
        try Programs.withFolder { folder in
            let program = folder.appending(path: "program"), library = folder.appending(path: "injected.dylib")
            let hello = folder.appending(path: "hello.dylib"), other = folder.appending(path: "other.dylib")
            func say(_ text: String) -> String {
                "#include <stdio.h>\nconst char *word(void) { return \"\(text)\"; }"
            }
            try Programs.compileForMac(say("hello"), to: hello, ["-dynamiclib", "-install_name", "/nowhere/hello.dylib"])
            try Programs.compileForMac(say("other"), to: other, ["-dynamiclib", "-install_name", "/nowhere/hello.dylib"])
            try Programs.compileForMac("""
            #include <stdio.h>
            __attribute__((constructor)) static void start(void) { printf("injected "); }
            """, to: library, ["-dynamiclib", "-install_name", "@rpath/injected.dylib"])
            try Programs.compileForMac("""
            #include <stdio.h>
            const char *word(void);
            int main(void) { printf("%s\\n", word()); return 0; }
            """, to: program, [hello.path, "-Wl,-headerpad,0x1000"])

            for (file, name) in [(library, "injected"), (other, "other")] {
                try CodeSigner().sign(file, as: SignatureContents(identifier: name))
            }
            try CodeSigner().sign(program, as: SignatureContents(identifier: "program")) { editor in
                editor.addLibrary("@rpath/injected.dylib", weak: true)
                editor.addLibrary("@rpath/missing.dylib", weak: true)
                editor.addRunPath("@executable_path")
                let found = editor.redirectLibrary("/nowhere/hello.dylib", to: "@rpath/other.dylib")
                let foundNothing = editor.redirectLibrary("/nowhere/else.dylib", to: "@rpath/other.dylib")
                #expect(found && !foundNothing)
            }
            #expect(try Programs.run(program.path, []) == "injected other\n")

            let slice = try #require(MachOFile(contentsOf: program).slices.first)
            #expect(CodeSignature.problems(of: slice) == [])
            #expect(slice.runPaths == ["@executable_path"])
            #expect(slice.libraries.suffix(2).map(\.link) == [.weak, .weak])
            // Apple's tool agrees that nothing is broken.
            try Programs.run("/usr/bin/codesign", ["--verify", "--strict", "-vvvv", program.path])

            // One changed byte is enough for the kernel to refuse it.
            var bytes = try Data(contentsOf: program)
            let text = try #require(slice.segment(named: "__TEXT"))
            bytes[text.file.upperBound - 200] ^= 1
            let broken = folder.appending(path: "broken")
            try bytes.write(to: broken)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: broken.path)
            #expect(throws: Programs.Failure.self) {
                try Programs.run("/usr/bin/codesign", ["--verify", "--strict", broken.path])
            }
        }
    }

    @Test func refusesWhatDoesNotFit() throws {
        let slice = try #require(MachOFile(Programs.contents(of: .crampedLibrary)).slices.first)
        // Keep adding until it is full. It has to stop with an error, and never reach the code.
        var editor = MachOEditor(slice)
        var added = 0
        while (try? editor.header()) != nil, added < 1000 {
            editor.addLibrary("@rpath/library\(added).dylib", weak: true)
            added += 1
        }
        #expect(added < 1000)
        #expect(throws: MachOProblem.self) { try editor.header() }

        var fits = MachOEditor(slice)
        for index in 0 ..< added - 1 { fits.addLibrary("@rpath/library\(index).dylib", weak: true) }
        let header = try fits.header()
        #expect(header.count == slice.firstContent)
        #expect(try MachOSlice(Bytes(header + slice.bytes.data.dropFirst(header.count))).libraries.count
            == slice.libraries.count + added - 1)
    }

    @Test func refusesToOverwriteWhatIsHidden() throws {
        // Something sits in the free space that no load command mentions.
        var bytes = try Programs.contents(of: .library)
        let slice = try MachOSlice(Bytes(bytes))
        bytes[slice.commandsEnd + 20] = 1
        var editor = try MachOEditor(MachOSlice(Bytes(bytes)))
        editor.addLibrary("@rpath/library.dylib", weak: true)
        #expect(throws: MachOProblem.self) { try editor.header() }
    }

    @Test func renamesLibraries() throws {
        let slice = try MachOSlice(Bytes(Programs.contents(of: .library)))
        for name in ["@rpath/a", "@rpath/" + String(repeating: "long/", count: 60) + "name.dylib"] {
            var editor = MachOEditor(slice)
            editor.setInstallName(name)
            let changed = try MachOSlice(Bytes(editor.header() + slice.bytes.data.dropFirst(slice.firstContent)))
            #expect(changed.installName == name)
            #expect(changed.commands.map(\.kind) == slice.commands.map(\.kind))
        }
    }

    @Test func refusesWhatIsNotAProgram() {
        for data in [Data(), Data("hello, this is just some text and no program".utf8), Data(count: 100)] {
            #expect(throws: MachOProblem.notMachO) { try MachOFile(data) }
        }
        // A Java class starts with the same four bytes as a file for several architectures.
        let java = Data([0xCA, 0xFE, 0xBA, 0xBE, 0x00, 0x00, 0x00, 0x41]) + Data(count: 100)
        #expect(throws: MachOProblem.notMachO) { try MachOFile(java) }
    }

    /// The time it takes may grow with the size of a file, and not with the square of it.
    @Test(.timeLimit(.minutes(1))) func isDoneWithLongListsInTime() throws {
        let count = 60000
        func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }
        var file = Data([0xCF, 0xFA, 0xED, 0xFE]) + number(0x100000C) + number(0) + number(6)
        file += number(count) + number(count * 72) + number(0) + number(0)
        for index in 0 ..< count {
            let name = Data("segment\(index)".utf8)
            file += number(0x19) + number(72) + name + Data(count: 16 - name.count) + Data(count: 48)
        }
        #expect(try MachOFile(file).slices.first?.segments.count == count)
    }

    /// Whatever gets damaged, the answer is an error or a result, and never a crash. This goes through everything that
    /// happens to a file from outside: reading, taking its signature apart, editing and signing.
    @Test(arguments: [Programs.Kind.program, .fatLibrary])
    func survivesDamage(kind: Programs.Kind) throws {
        let good = try Programs.withFolder { folder in
            let file = folder.appending(path: "file")
            try Programs.write(kind, to: file)
            try CodeSigner().sign(file, as: SignatureContents(identifier: "a", entitlements: [:]))
            return try Data(contentsOf: file)
        }
        let slices = try MachOFile(good).slices
        func exercise(_ data: Data) {
            guard let file = try? MachOFile(data) else { return }
            for slice in file.slices {
                _ = try? CodeSignature(of: slice)
                _ = try? CodeSigner().signed(slice, as: SignatureContents(identifier: "a")) {
                    $0.addLibrary("@rpath/x.dylib", weak: true)
                }
            }
        }

        // Every four bytes of the headers and of the signature, with the values that break naive arithmetic.
        var interesting = Array(stride(from: 0, to: 64, by: 4))
        for slice in slices {
            let start = slice.bytes.data.startIndex
            interesting += stride(from: start, to: start + slice.commandsEnd, by: 4)
            if let signature = slice.signature {
                interesting += stride(from: start + signature.lowerBound, to: start + signature.lowerBound + 160, by: 4)
            }
        }
        for position in interesting {
            for value in [0, 1, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF, 0xFFFF_FFF0] as [UInt32] {
                var changed = good
                withUnsafeBytes(of: value.littleEndian) { changed.replaceSubrange(position ..< position + 4, with: $0) }
                exercise(changed)
            }
        }
        for length in stride(from: 0, to: 4096, by: 61) { exercise(good.prefix(length)) }
    }
}
