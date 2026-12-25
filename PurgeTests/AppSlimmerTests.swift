import Foundation
import Testing
@testable import Purge

@Suite("AppSlimmer")
struct AppSlimmerTests {
    private static let minimumSliceBytes = 4096

    private func makeFatBinary(is64Bit: Bool) -> (data: Data, arm64Slice: Data) {
        let arm64CPUType: UInt32 = 0x0100_000C
        let x86CPUType: UInt32 = 0x0100_0007
        let fatMagic: UInt32 = is64Bit ? 0xCAFE_BABF : 0xCAFE_BABE
        let machOMagic64LE: UInt32 = 0xFEED_FACF
        let headerSize = 8 + 2 * (is64Bit ? 32 : 20)
        let x86Offset = UInt64(4096)
        let x86Size = UInt64(4096)
        let arm64Offset = UInt64(8192)
        let arm64Size = UInt64(5120)

        var data = Data()
        data.appendUInt32BE(fatMagic)
        data.appendUInt32BE(2)

        if is64Bit {
            // x86_64 arch64 entry
            data.appendUInt32BE(x86CPUType)
            data.appendUInt32BE(3) // cpusubtype
            data.appendUInt64BE(x86Offset)
            data.appendUInt64BE(x86Size)
            data.appendUInt32BE(12) // align
            data.appendUInt32BE(0)  // reserved
            // arm64 arch64 entry
            data.appendUInt32BE(arm64CPUType)
            data.appendUInt32BE(0)
            data.appendUInt64BE(arm64Offset)
            data.appendUInt64BE(arm64Size)
            data.appendUInt32BE(14)
            data.appendUInt32BE(0)
        } else {
            // x86_64 arch entry
            data.appendUInt32BE(x86CPUType)
            data.appendUInt32BE(3)
            data.appendUInt32BE(UInt32(x86Offset))
            data.appendUInt32BE(UInt32(x86Size))
            data.appendUInt32BE(12)
            // arm64 arch entry
            data.appendUInt32BE(arm64CPUType)
            data.appendUInt32BE(0)
            data.appendUInt32BE(UInt32(arm64Offset))
            data.appendUInt32BE(UInt32(arm64Size))
            data.appendUInt32BE(14)
        }

        precondition(data.count == headerSize)
        data.append(Data(repeating: 0, count: Int(x86Offset) - data.count))
        var x86Slice = Data(repeating: 0x11, count: Int(x86Size))
        x86Slice.replaceSubrange(0..<4, with: machOMagic64LE.littleEndianBytes)
        data.append(x86Slice)

        var arm64Slice = Data(repeating: 0x22, count: Int(arm64Size))
        arm64Slice.replaceSubrange(0..<4, with: machOMagic64LE.littleEndianBytes)
        data.append(arm64Slice)

        return (data, arm64Slice)
    }

    @Test("Inspects and thins 32-bit and 64-bit FAT Mach-O binaries")
    func inspectsAndThinsFatBinaries() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("slim-fat-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        for is64Bit in [false, true] {
            let (fatData, expectedArm64) = makeFatBinary(is64Bit: is64Bit)
            let url = dir.appendingPathComponent(is64Bit ? "bin64" : "bin32")
            try fatData.write(to: url)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)

            let slice = MachOFatThinner.inspectArm64Slice(at: url)
            #expect(slice != nil)
            #expect(slice?.size == UInt64(expectedArm64.count))
            #expect(slice?.reclaimableBytes == Int64(fatData.count - expectedArm64.count))

            let saved = try MachOFatThinner.thinToArm64InPlace(at: url)
            #expect(saved == Int64(fatData.count - expectedArm64.count))
            let thinned = try Data(contentsOf: url)
            #expect(thinned == expectedArm64)
            let attrs = try fm.attributesOfItem(atPath: url.path)
            #expect((attrs[.posixPermissions] as? Int) == 0o755)
            // Thinning again is a no-op
            #expect(MachOFatThinner.inspectArm64Slice(at: url) == nil)
        }
    }

    @Test("Rejects Java .class files sharing 0xCAFEBABE magic")
    func rejectsJavaClassFiles() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("slim-java-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        var classData = Data()
        classData.appendUInt32BE(0xCAFE_BABE)
        classData.appendUInt32BE(0x0000_0037) // Java 11 class file version (55 > 16)
        classData.append(Data(repeating: 0, count: 8192))
        let url = dir.appendingPathComponent("Sample.class")
        try classData.write(to: url)

        #expect(MachOFatThinner.inspectArm64Slice(at: url) == nil)
    }

    @Test("CodeResourcesInspector flags sealed plain files and skips nested bundles")
    func codeResourcesInspectorFiltersSealedFiles() throws {
        let fm = FileManager.default
        let appURL = fm.temporaryDirectory.appendingPathComponent("Sample-\(UUID().uuidString).app", isDirectory: true)
        let sigDir = appURL.appendingPathComponent("Contents/_CodeSignature", isDirectory: true)
        try fm.createDirectory(at: sigDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: appURL) }

        let plist: [String: Any] = [
            "files": [
                "Resources/helper": Data([1, 2, 3, 4])
            ],
            "files2": [
                "Resources/plain.bin": ["hash": Data([5, 6, 7, 8])],
                "Frameworks/Sub.framework": ["nested": true, "cdhash": Data([9, 10])]
            ]
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: sigDir.appendingPathComponent("CodeResources"))

        let sealed = CodeResourcesInspector.sealedPlainFilePaths(inAppBundle: appURL)
        let base = appURL.appendingPathComponent("Contents").resolvingSymlinksInPath().standardizedFileURL.path
        #expect(sealed.contains("\(base)/Resources/helper"))
        #expect(sealed.contains("\(base)/Resources/plain.bin"))
        #expect(!sealed.contains("\(base)/Frameworks/Sub.framework"))
    }

    @Test("AppSlimScanPolicy refuses system apps, App Store apps, symlinks, Purge itself, and Intel Macs")
    func eligibilityPolicyRefusesProtectedApps() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("slim-policy-\(UUID().uuidString)", isDirectory: true)
        let appsDir = base.appendingPathComponent("Applications", isDirectory: true)
        try fm.createDirectory(at: appsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let goodApp = appsDir.appendingPathComponent("Good.app", isDirectory: true)
        try fm.createDirectory(at: goodApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)

        let masApp = appsDir.appendingPathComponent("Store.app", isDirectory: true)
        let receiptDir = masApp.appendingPathComponent("Contents/_MASReceipt", isDirectory: true)
        try fm.createDirectory(at: receiptDir, withIntermediateDirectories: true)
        try Data().write(to: receiptDir.appendingPathComponent("receipt"))

        let linkApp = appsDir.appendingPathComponent("Link.app", isDirectory: true)
        try fm.createSymbolicLink(at: linkApp, withDestinationURL: goodApp)

        let appleApp = appsDir.appendingPathComponent("Apple.app", isDirectory: true)
        try fm.createDirectory(at: appleApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let applePlist: [String: Any] = ["CFBundleIdentifier": "com.apple.example"]
        let appleData = try PropertyListSerialization.data(fromPropertyList: applePlist, format: .xml, options: 0)
        try appleData.write(to: appleApp.appendingPathComponent("Contents/Info.plist"))

        #expect(AppSlimScanPolicy.isEligibleBundle(goodApp, allowedRoots: [appsDir], currentBundleURL: nil, appleSilicon: true) == .eligible)

        if case .eligible = AppSlimScanPolicy.isEligibleBundle(goodApp, allowedRoots: [appsDir], currentBundleURL: nil, appleSilicon: false) {
            Issue.record("Expected refusal on Intel Mac")
        }
        if case .eligible = AppSlimScanPolicy.isEligibleBundle(masApp, allowedRoots: [appsDir], currentBundleURL: nil, appleSilicon: true) {
            Issue.record("Expected refusal for App Store app")
        }
        if case .eligible = AppSlimScanPolicy.isEligibleBundle(linkApp, allowedRoots: [appsDir], currentBundleURL: nil, appleSilicon: true) {
            Issue.record("Expected refusal for symlinked app")
        }
        if case .eligible = AppSlimScanPolicy.isEligibleBundle(appleApp, allowedRoots: [appsDir], currentBundleURL: nil, appleSilicon: true) {
            Issue.record("Expected refusal for com.apple.* app")
        }
        if case .eligible = AppSlimScanPolicy.isEligibleBundle(goodApp, allowedRoots: [appsDir], currentBundleURL: goodApp, appleSilicon: true) {
            Issue.record("Expected refusal for Purge itself")
        }
        if case .eligible = AppSlimScanPolicy.isEligibleBundle(URL(fileURLWithPath: "/System/Applications/Notes.app"), allowedRoots: [appsDir], currentBundleURL: nil, appleSilicon: true) {
            Issue.record("Expected refusal for /System app")
        }
    }
}

private extension Data {
    mutating func appendUInt32BE(_ value: UInt32) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    mutating func appendUInt64BE(_ value: UInt64) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }
}

private extension UInt32 {
    var littleEndianBytes: [UInt8] {
        var le = self.littleEndian
        return Swift.withUnsafeBytes(of: &le) { Array($0) }
    }
}
