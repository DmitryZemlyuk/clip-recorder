import XCTest
@testable import ClipKit

final class ClipKitTests: XCTestCase {
    func testSourceRectFlipsY() {
        let local = CGRect(x: 100, y: 50, width: 400, height: 300)
        let r = Geometry.sourceRect(fromLocal: local, screenHeight: 900)
        XCTAssertEqual(r, CGRect(x: 100, y: 550, width: 400, height: 300))
    }

    func testEvenPixels() {
        XCTAssertEqual(Geometry.evenPixels(1441.7), 1440)
        XCTAssertEqual(Geometry.evenPixels(1440), 1440)
        XCTAssertEqual(Geometry.evenPixels(0.5), 2)
    }

    func testRectFromPointsIsClampedAndNormalized() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let r = Geometry.rect(from: CGPoint(x: 900, y: 700), to: CGPoint(x: 1200, y: -50), in: bounds)
        XCTAssertEqual(r, CGRect(x: 900, y: 0, width: 100, height: 700))
    }

    func testMoveStaysInside() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let r = Geometry.move(CGRect(x: 800, y: 600, width: 150, height: 150), by: CGVector(dx: 500, dy: 500), in: bounds)
        XCTAssertEqual(r, CGRect(x: 850, y: 650, width: 150, height: 150))
    }

    func testUsableArea() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        XCTAssertNil(Geometry.usable(CGRect(x: 900, y: 0, width: 200, height: 100), in: bounds))
        XCTAssertNil(Geometry.usable(CGRect(x: 0, y: 0, width: 10, height: 100), in: bounds))
        XCTAssertNotNil(Geometry.usable(CGRect(x: 10, y: 10, width: 200, height: 100), in: bounds))
        XCTAssertNil(Geometry.usable(nil, in: bounds))
    }

    func testBitRateIsBoundedAndHevcIsSmaller() {
        let hevc = Quality.compact.bitRate(width: 1440, height: 900, codec: .hevc)
        let h264 = Quality.compact.bitRate(width: 1440, height: 900, codec: .h264)
        XCTAssertLessThan(hevc, h264)
        XCTAssertGreaterThanOrEqual(Quality.compact.bitRate(width: 2, height: 2, codec: .hevc), 600_000)
        XCTAssertLessThanOrEqual(Quality.high.bitRate(width: 6000, height: 4000, codec: .h264), 40_000_000)
    }

    func testQualityScale() {
        XCTAssertEqual(Quality.compact.scale(backingScale: 2), 1)
        XCTAssertEqual(Quality.high.scale(backingScale: 2), 2)
        XCTAssertEqual(Quality.compact.fps, 30)
        XCTAssertEqual(Quality.high.fps, 60)
    }

    func testFileName() {
        let date = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(Naming.fileName(prefix: "Clip", date: date, timeZone: TimeZone(identifier: "UTC")!),
                       "Clip 1970-01-01 00.00.00.mp4")
        XCTAssertEqual(Naming.derivedName("Clip 1.mp4", suffix: "trimmed"), "Clip 1 (trimmed).mp4")
    }

    func testUniqueURL() {
        let dir = URL(fileURLWithPath: "/tmp/x")
        let taken: Set<String> = ["/tmp/x/a.mp4", "/tmp/x/a 2.mp4"]
        let u = Naming.uniqueURL(in: dir, name: "a.mp4") { taken.contains($0.path) }
        XCTAssertEqual(u.lastPathComponent, "a 3.mp4")
    }

    func testPauseClock() {
        var c = PauseClock()
        XCTAssertEqual(c.adjusted(10), 10)
        c.pause(at: 10)
        XCTAssertTrue(c.isPaused)
        XCTAssertEqual(c.end(at: 25), 10)
        c.pause(at: 12)              // second pause call is ignored
        c.resume(at: 15)
        XCTAssertFalse(c.isPaused)
        XCTAssertEqual(c.adjusted(16), 11)
        c.pause(at: 20)
        c.resume(at: 30)
        XCTAssertEqual(c.adjusted(31), 16)
        XCTAssertEqual(c.end(at: 40), 25)
        c.resume(at: 50)             // resume without pause changes nothing
        XCTAssertEqual(c.offset, 15)
    }

    func testPreciseAndSeconds() {
        XCTAssertEqual(Format.precise(4.04), "0:04.0")
        XCTAssertEqual(Format.precise(75.25), "1:15.2")
        XCTAssertEqual(Format.precise(-3), "0:00.0")
        XCTAssertEqual(Format.seconds(3.44, unit: "s", locale: Locale(identifier: "en_US")), "3.4 s")
        XCTAssertEqual(Format.seconds(3.44, unit: "с", locale: Locale(identifier: "ru_RU")), "3,4 с")
        XCTAssertEqual(Format.seconds(75, unit: "s"), "1:15")
    }

    func testDuration() {
        XCTAssertEqual(Format.duration(42.9), "0:42")
        XCTAssertEqual(Format.duration(3723), "1:02:03")
        XCTAssertEqual(Format.duration(-1), "0:00")
    }
}
