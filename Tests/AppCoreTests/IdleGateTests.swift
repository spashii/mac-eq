import XCTest
@testable import AppCore

final class IdleGateTests: XCTestCase {
    func testRunsRightAwayWhenIdle() {
        let gate = IdleGate()
        var runs = 0
        gate.run { runs += 1 }
        XCTAssertEqual(runs, 1)
    }

    func testWaitsForTheWriteToEnd() {
        let gate = IdleGate()
        var runs = 0
        gate.set(idle: false)
        gate.run { runs += 1 }
        XCTAssertEqual(runs, 0)
        gate.set(idle: false)
        XCTAssertEqual(runs, 0)
        gate.set(idle: true)
        XCTAssertEqual(runs, 1)
    }

    func testRunsAgainAtEachReturnToIdle() {
        let gate = IdleGate()
        var runs = 0
        gate.set(idle: false)
        gate.run { runs += 1 }
        gate.set(idle: true)
        gate.set(idle: false)
        gate.set(idle: true)
        XCTAssertEqual(runs, 2)
    }

    func testOnceRunsOnlyOnce() {
        let gate = IdleGate()
        var runs = 0
        gate.set(idle: false)
        gate.runOnce { runs += 1 }
        gate.set(idle: true)
        gate.set(idle: false)
        gate.set(idle: true)
        XCTAssertEqual(runs, 1)
    }

    func testOnceRunsAtOnceWhenIdle() {
        let gate = IdleGate()
        var runs = 0
        gate.runOnce { runs += 1 }
        XCTAssertEqual(runs, 1)
    }
}
