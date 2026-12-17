// Publish a staged app without a missing-path interval or a directory merge.
// Keep both directories on the same filesystem. Never fall back to copying.
import Darwin
import Foundation

func promote(_ staged: String, _ destination: String) throws {
    func directory(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }
    guard directory(staged) else { throw POSIXError(.ENOTDIR) }
    func regularFile(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG && info.st_size > 0
    }
    func identifier(_ path: String, stagedBundle: Bool = false) throws -> String {
        let contents = path + "/Contents"
        let metadata = contents + "/Info.plist"
        guard directory(contents), regularFile(metadata) else { throw POSIXError(.EINVAL) }
        let data = try Data(contentsOf: URL(fileURLWithPath: metadata))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let info = plist as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String, !id.isEmpty else {
            throw POSIXError(.EINVAL)
        }
        // A matching plist alone cannot establish that staging completed.
        if stagedBundle {
            let macOS = contents + "/MacOS"
            guard let name = info["CFBundleExecutable"] as? String,
                  !name.isEmpty, !name.contains("/"), !name.utf8.contains(0),
                  directory(macOS), regularFile(macOS + "/" + name),
                  access(macOS + "/" + name, X_OK) == 0 else { throw POSIXError(.EINVAL) }
        }
        return id
    }
    let id = try identifier(staged, stagedBundle: true)
    if renamex_np(staged, destination, UInt32(RENAME_EXCL)) == 0 { return }
    guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    guard directory(destination) else { throw POSIXError(.ENOTDIR) }
    guard try identifier(destination) == id else { throw POSIXError(.EINVAL) }
    if renamex_np(staged, destination, UInt32(RENAME_SWAP)) != 0 {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

func regression() throws {
    let fs = FileManager.default
    let root = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fs.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fs.removeItem(at: root) }
    let a = root.path + "/stage.app", b = root.path + "/product.app"
    try fs.createDirectory(atPath: a + "/old", withIntermediateDirectories: true)
    func fixture(_ id: String, executable: String = "app") throws {
        try fs.createDirectory(atPath: a + "/Contents", withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleExecutable": executable], format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: a + "/Contents/Info.plist"))
    }
    func writeExecutable() throws {
        try fs.createDirectory(atPath: a + "/Contents/MacOS", withIntermediateDirectories: true)
        let file = a + "/Contents/MacOS/app"
        try Data("#!/bin/sh\n".utf8).write(to: URL(fileURLWithPath: file))
        try fs.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file)
    }
    try fixture("test.app")
    try writeExecutable()
    try promote(a, b)
    do { try promote(a, b); fatalError("Missing stage accepted") }
    catch POSIXError.ENOTDIR {}
    try fs.createDirectory(atPath: a + "/new", withIntermediateDirectories: true)
    try fixture("test.app")
    func rejectIncomplete() throws {
        do { try promote(a, b); fatalError("Invalid stage accepted") }
        catch POSIXError.EINVAL {}
        precondition(fs.fileExists(atPath: b + "/old"))
    }
    try rejectIncomplete()
    try writeExecutable()
    let file = a + "/Contents/MacOS/app"
    try fs.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file)
    try rejectIncomplete()
    try writeExecutable()
    try Data().write(to: URL(fileURLWithPath: file))
    try rejectIncomplete()
    try fs.removeItem(atPath: file)
    try fs.createSymbolicLink(atPath: file, withDestinationPath: b + "/Contents/MacOS/app")
    try rejectIncomplete()
    try fs.removeItem(atPath: file)
    try writeExecutable()
    try fixture("test.app", executable: "../MacOS/app")
    try rejectIncomplete()
    try fixture("other.app")
    do { try promote(a, b); fatalError("Wrong identity accepted") }
    catch POSIXError.EINVAL {}
    try fixture("test.app")
    for i in 0..<1000 {
        try promote(a, b)
        precondition(fs.fileExists(atPath: b + "/new") == (i % 2 == 0))
        precondition(fs.fileExists(atPath: b + "/old") == (i % 2 == 1))
    }
    let link = root.path + "/link"
    try fs.createSymbolicLink(atPath: link, withDestinationPath: b)
    do { try promote(a, link); fatalError("Symlink accepted") }
    catch POSIXError.ENOTDIR {}
    print("First publish, incomplete bundle rejection, missing stage, identity mismatch, 1000 swaps and symlink refusal passed")
}

let args = CommandLine.arguments
if args.count == 2 && args[1] == "--test" {
    try regression()
} else if args.count == 3 {
    do { try promote(args[1], args[2]) }
    catch { fputs("Cannot publish staged app: \(error)\n", stderr); exit(1) }
} else {
    fputs("Usage: swift promote.swift STAGED_APP DESTINATION | --test\n", stderr)
    exit(2)
}
