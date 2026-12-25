import Carbon.HIToolbox
import XCTest
@testable import QuickShot

final class HotkeyStoreTests: XCTestCase {

    override func setUp() {
        super.setUp()
        HotkeyStore.resetAll()
    }

    override func tearDown() {
        HotkeyStore.resetAll()
        super.tearDown()
    }

    func testDefaultScreenshotChord() {
        let chord = HotkeyStore.currentChord(for: .screenshot)
        XCTAssertEqual(chord, HotkeyStore.Action.screenshot.defaultChord)
        XCTAssertEqual(HotkeyStore.displayString(for: .screenshot), "⌥⇧S")
    }

    func testCustomChordPersistsIncludingKeyCodeZero() {
        // kVK_ANSI_A == 0，旧实现用 `> 0` 会把 A 丢掉
        let chord = HotkeyStore.Chord(keyCode: kVK_ANSI_A, modifiers: UInt32(cmdKey | shiftKey))
        HotkeyStore.setChord(chord, for: .screenshot)
        XCTAssertEqual(HotkeyStore.currentChord(for: .screenshot), chord)
        XCTAssertEqual(HotkeyStore.displayString(for: .screenshot), "⇧⌘A")
    }

    func testClearAndReset() {
        HotkeyStore.setChord(nil, for: .screenshot)
        XCTAssertNil(HotkeyStore.currentChord(for: .screenshot))
        XCTAssertEqual(HotkeyStore.displayString(for: .screenshot), L10n.text("无", "None"))

        HotkeyStore.resetToDefault(for: .screenshot)
        XCTAssertEqual(HotkeyStore.currentChord(for: .screenshot),
                       HotkeyStore.Action.screenshot.defaultChord)
    }

    func testAllowedChordsMatchSnipasteDefaults() {
        let letterOnly = HotkeyStore.Chord(keyCode: kVK_ANSI_S, modifiers: 0)
        let shiftLetter = HotkeyStore.Chord(keyCode: kVK_ANSI_S, modifiers: UInt32(shiftKey))
        let optionShift = HotkeyStore.Chord(keyCode: kVK_ANSI_S, modifiers: UInt32(optionKey | shiftKey))
        let f1 = HotkeyStore.Chord(keyCode: kVK_F1, modifiers: 0)

        XCTAssertFalse(HotkeyStore.isAllowed(letterOnly))
        XCTAssertFalse(HotkeyStore.isAllowed(shiftLetter))
        XCTAssertTrue(HotkeyStore.isAllowed(optionShift))
        XCTAssertTrue(HotkeyStore.isAllowed(f1))
    }

    func testConflictDetection() {
        let chord = HotkeyStore.Chord(keyCode: kVK_ANSI_S, modifiers: UInt32(optionKey | shiftKey))
        XCTAssertEqual(HotkeyStore.conflictingAction(for: chord, excluding: .recording), .screenshot)
        XCTAssertNil(HotkeyStore.conflictingAction(for: chord, excluding: .screenshot))
    }
}
