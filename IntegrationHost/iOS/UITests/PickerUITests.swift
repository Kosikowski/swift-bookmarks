import XCTest

/// Taps in the system's document picker, which runs in another process: only a UI test can
/// cancel it or pick in it. Each test opens the picker from one of the app's buttons, which
/// go through the library, and reads what the library reported from the app's labels.
@MainActor
final class PickerUITests: XCTestCase {
    let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        app.launch()
        XCTAssertTrue(app.staticTexts["ready"].waitForExistence(timeout: 20), "the app prepared its store")
    }

    func label(_ identifier: String) -> String {
        app.staticTexts[identifier].label
    }

    /// The picker's navigation bar, which is there whatever the picker shows.
    var pickerBar: XCUIElement {
        app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
    }

    func waitForPicker(timeout: TimeInterval = 20) {
        XCTAssertTrue(pickerBar.waitForExistence(timeout: timeout), "the document picker is presented\n\(app.debugDescription)")
    }

    func waitForNoPicker(timeout: TimeInterval = 20) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: pickerBar)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: timeout), .completed, "the document picker is gone")
    }

    /// Cancels the picker as a person would: with its Cancel button where the system shows
    /// one, and otherwise by pulling the sheet down, which is how the folder picker of iOS 26
    /// is dismissed. Its bar has Browse, More and Open, and no Cancel.
    func cancelPicker() {
        waitForPicker()
        let cancel = pickerBar.buttons["Cancel"]
        if cancel.exists, cancel.isHittable {
            cancel.tap()
        } else {
            pullPickerDown()
        }
        waitForNoPicker()
    }

    func pullPickerDown() {
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.11))
        top.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
    }

    func waitForLabel(_ identifier: String, toBe value: String, timeout: TimeInterval = 20) {
        let predicate = NSPredicate(format: "label == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: app.staticTexts[identifier])
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: timeout), .completed, "\(identifier) is \"\(label(identifier))\", expected \"\(value)\"")
    }

    func testCancellingTheSwiftUIRegrantReportsNoRecordOnceAndClearsTheKey() {
        app.buttons["regrant-swiftui"].tap()
        cancelPicker()

        waitForLabel("regrant-outcome", toBe: "cancelled")
        waitForLabel("regrant-key", toBe: "no key")
        // Long enough for an importer wrongly counted as abandoned to report a second time.
        sleep(2)
        XCTAssertEqual(label("regrant-reports"), "1")
    }

    func testTheSwiftUIRegrantPresentsAgainAfterEachCancellation() {
        for round in 1...3 {
            app.buttons["regrant-swiftui"].tap()
            cancelPicker()
            waitForLabel("regrant-reports", toBe: "\(round)")
            waitForLabel("regrant-key", toBe: "no key")
        }
        XCTAssertEqual(label("regrant-outcome"), "cancelled")
    }

    func testCancellingTheUIKitPickerReturnsNothing() {
        app.buttons["choose-uikit"].tap()
        cancelPicker()

        waitForLabel("choose-outcome", toBe: "0 picked")
        XCTAssertEqual(label("choose-returns"), "1")
    }

    func testTheUIKitPickerPresentsAgainAfterACancellation() {
        for round in 1...2 {
            app.buttons["choose-uikit"].tap()
            cancelPicker()
            waitForLabel("choose-returns", toBe: "\(round)")
        }
    }

    func testCancellingTheUIKitRegrantReturnsNoRecord() {
        app.buttons["regrant-uikit"].tap()
        cancelPicker()

        waitForLabel("regrant-uikit-outcome", toBe: "cancelled")
    }

    /// Dismissing the picker by swiping it down is a cancellation too.
    func testSwipingTheUIKitPickerAwayReturnsNothing() {
        app.buttons["choose-uikit"].tap()
        waitForPicker()

        pullPickerDown()

        waitForLabel("choose-outcome", toBe: "0 picked")
        waitForNoPicker()
    }

    /// Open picks the folder the picker shows.
    func testPickingAFolderWithTheUIKitPickerReturnsIt() {
        app.buttons["choose-uikit"].tap()
        waitForPicker()

        pickerBar.buttons["Open"].tap()

        waitForLabel("choose-outcome", toBe: "1 picked")
        waitForNoPicker()
    }

    func testPickingAFolderRegrantsThroughSwiftUI() {
        app.buttons["regrant-swiftui"].tap()
        waitForPicker()

        pickerBar.buttons["Open"].tap()

        let outcome = app.staticTexts["regrant-outcome"]
        let regranted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH 'regranted '"), object: outcome)
        XCTAssertEqual(XCTWaiter().wait(for: [regranted], timeout: 20), .completed, "the outcome is \"\(outcome.label)\"")
        waitForLabel("regrant-key", toBe: "no key")
        XCTAssertEqual(label("regrant-reports"), "1")
    }

    func testPickingAFolderRegrantsThroughUIKit() {
        app.buttons["regrant-uikit"].tap()
        waitForPicker()

        pickerBar.buttons["Open"].tap()

        let outcome = app.staticTexts["regrant-uikit-outcome"]
        let regranted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH 'regranted '"), object: outcome)
        XCTAssertEqual(XCTWaiter().wait(for: [regranted], timeout: 20), .completed, "the outcome is \"\(outcome.label)\"")
    }
}
