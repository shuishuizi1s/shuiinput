import XCTest
@testable import ShuiShuiLogic

final class OrderedTouchActionsTests: XCTestCase {
    func testFastOverlappingTapsKeepTouchDownOrderAndRepeatedKeys() {
        var actions = OrderedTouchActions<Int, String>()
        for id in 0..<4 {
            actions.begin(id)
        }

        for (id, key) in [(3, "o"), (2, "l"), (1, "l")] {
            actions.enqueue(key, for: id)
            actions.finish(id)
        }
        XCTAssertNil(actions.nextAction())

        actions.enqueue("e", for: 0)
        actions.finish(0)
        XCTAssertEqual(actions.nextAction(), "e")
        XCTAssertEqual(actions.nextAction(), "l")
        XCTAssertEqual(actions.nextAction(), "l")
        XCTAssertEqual(actions.nextAction(), "o")
        XCTAssertNil(actions.nextAction())
        XCTAssertNil(actions.firstTouchID)
    }

    func testCancellationDiscardsOnlyThatFingersActionsAndUnblocksNextTap() {
        var actions = OrderedTouchActions<Int, TouchGestureEvent>()
        actions.begin(1)
        actions.begin(2)
        actions.begin(3)
        actions.enqueue(.deleteClearAll, for: 2)
        actions.enqueue(.commitPrimary, for: 3)
        actions.finish(3)

        actions.cancel(2)
        XCTAssertNil(actions.nextAction())
        actions.cancel(1)
        XCTAssertEqual(actions.nextAction(), .commitPrimary)
        XCTAssertNil(actions.nextAction())
    }

    func testSpaceSwipeWaitsForEarlierFlickAndStillMovesBeforeLift() {
        var actions = OrderedTouchActions<Int, TouchGestureEvent>()
        let flick = TouchGestureStateMachine()
        let space = TouchGestureStateMachine()
        actions.begin(1)
        _ = flick.begin(kind: .character(primary: "a", flickUp: "!"), x: 0, y: 30)
        _ = flick.move(x: 0, y: 10)
        actions.begin(2)
        _ = space.begin(kind: .space, x: 0, y: 0)
        _ = space.move(x: 12, y: 0)
        actions.enqueue(space.move(x: 24, y: 0), for: 2)
        XCTAssertNil(actions.nextAction())

        actions.enqueue(flick.end(), for: 1)
        actions.finish(1)
        XCTAssertEqual(actions.nextAction(), .commitFlick("!"))
        XCTAssertEqual(actions.nextAction(), .moveCursor(delta: 1))
        XCTAssertNil(actions.nextAction())

        XCTAssertEqual(space.end(), .none)
        actions.finish(2)
        XCTAssertNil(actions.nextAction())
        XCTAssertNil(actions.firstTouchID)
    }
}
