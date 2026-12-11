import Foundation
import PlatformSupport
import XCTest
@testable import HummingbirdKit

final class UMPMediaCacheTests: XCTestCase {
    func testAnOpenGeneratedCacheCanGrow() async throws {
        try await assertGrowth(reopen: false)
    }

    func testAPersistedGeneratedCacheCanGrow() async throws {
        try await assertGrowth(reopen: true)
    }

    private func assertGrowth(reopen: Bool) async throws {
        let directory = KeptDirectory(named: "Media", inDataDirectory: makeTestDirectory())
        let initial = UMPMediaCache(directory: directory)
        let old = try await initial.open(.init(key: "growing", allocationBytes: 4096, isExact: false))
        let first = Data([2])
        try await initial.write(first, to: old, name: "first")

        let cache = reopen ? UMPMediaCache(directory: directory) : initial
        let grown = try await cache.open(.init(key: "growing", allocationBytes: 8192, isExact: false))
        let next = Data(repeating: 7, count: 5000)
        try await cache.write(next, to: grown, name: "next")

        let persisted = UMPMediaCache(directory: directory)
        let handle = try await persisted.open(.init(key: "growing", allocationBytes: 8192, isExact: false))
        let original = try await persisted.read(handle, name: "first")
        let appended = try await persisted.read(handle, name: "next")
        XCTAssertEqual(original, first)
        XCTAssertEqual(appended, next)
    }
}
