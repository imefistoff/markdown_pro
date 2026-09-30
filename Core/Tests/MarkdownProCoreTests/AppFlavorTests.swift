import XCTest
@testable import MarkdownProCore

final class AppFlavorTests: XCTestCase {
    func testFlavorFromInfoDictionary() {
        let cases: [([String: Any]?, AppFlavor)] = [
            (["MarkdownProFlavor": "release"], .release),
            (["MarkdownProFlavor": "dev"], .dev),
            (["MarkdownProFlavor": "Release"], .dev),
            (["MarkdownProFlavor": 1], .dev),
            ([:], .dev),
            (nil, .dev),
        ]
        for (info, expected) in cases {
            XCTAssertEqual(AppFlavor.from(infoDictionary: info), expected, "\(String(describing: info))")
        }
    }

    func testFolderAndEnvironmentsPerFlavor() {
        XCTAssertEqual(AppFlavor.release.supportDirectoryName, "MarkdownPro")
        XCTAssertEqual(AppFlavor.dev.supportDirectoryName, "MarkdownPro-Dev")
        XCTAssertEqual(AppFlavor.release.environments, [.prod])
        XCTAssertEqual(AppFlavor.dev.environments, [.dev, .test])
        XCTAssertEqual(AppFlavor.release.defaultEnvironment, .prod)
        XCTAssertEqual(AppFlavor.dev.defaultEnvironment, .dev)
    }

    func testSupportDirectoryUnderInjectedRoot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mdpro-flavor-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = AppFlavor.supportDirectory(for: .dev, root: root)
        XCTAssertEqual(dir.lastPathComponent, "MarkdownPro-Dev")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path))
    }
}
