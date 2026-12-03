import XCTest
@testable import DocScanner

final class PageFilterTests: XCTestCase {
    func testLegacyBlackAndWhiteDecodesAndReencodesAsGrayscale() throws {
        let filter = try JSONDecoder().decode(PageFilter.self, from: Data("\"blackAndWhite\"".utf8))

        XCTAssertEqual(filter, .grayscale)
        XCTAssertEqual(try JSONEncoder().encode(filter), Data("\"grayscale\"".utf8))
    }

    func testOnlySupportedFiltersAreListedAndTheirRawValuesRoundTrip() throws {
        let expected: [(PageFilter, String, String)] = [
            (.original, "original", "Original"),
            (.enhanced, "enhanced", "Enhanced"),
            (.grayscale, "grayscale", "Grayscale")
        ]
        XCTAssertEqual(PageFilter.allCases, expected.map { $0.0 })
        for (filter, rawValue, displayName) in expected {
            let data = Data("\"\(rawValue)\"".utf8)
            XCTAssertEqual(filter.displayName, displayName)
            XCTAssertEqual(try JSONEncoder().encode(filter), data)
            XCTAssertEqual(try JSONDecoder().decode(PageFilter.self, from: data), filter)
        }
    }
}
