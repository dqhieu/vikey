import XCTest
import UIKit

/// A text field with a cursor: what the keyboard sees before and after it, and taps that move it.
final class CursorProxy: NSObject, UITextDocumentProxy {
    var text = "", cursor = 0
    var selection = 0   // characters selected after the cursor
    @objc var keyboardType: UIKeyboardType = .default
    private var chars: [Character] { Array(text) }
    /// As a real text field reports once the cursor has moved (iOS 27.3): only the cursor's line, without the line
    /// break that ends it; a lone line break before the cursor at the start of a line that isn't the first; and a move
    /// past either end of the text is not made at all.
    var lineOnly = false
    var documentContextBeforeInput: String? {
        let all = String(chars[..<cursor])
        guard lineOnly else { return all }
        guard let i = all.lastIndex(of: "\n") else { return all.isEmpty ? nil : all }
        let line = String(all[all.index(after: i)...])
        return line.isEmpty ? "\n" : line
    }
    var documentContextAfterInput: String? {
        let all = String(chars[(cursor + selection)...])
        guard lineOnly else { return all }
        let line = String(all.prefix { $0 != "\n" })
        return line.isEmpty ? nil : line
    }
    var selectedText: String? { selection > 0 ? String(chars[cursor..<cursor + selection]) : nil }
    var documentInputMode: UITextInputMode? { nil }
    var documentIdentifier: UUID { UUID() }
    var hasText: Bool { !text.isEmpty }
    func adjustTextPosition(byCharacterOffset offset: Int) {
        if lineOnly, !(0...chars.count).contains(cursor + offset) { return }
        selection = 0; cursor = min(max(0, cursor + offset), chars.count)
    }
    func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
    func unmarkText() {}
    private func dropSelection() { guard selection > 0 else { return }; var c = chars; c.removeSubrange(cursor..<cursor + selection); text = String(c); selection = 0 }
    func insertText(_ t: String) { dropSelection(); var c = chars; c.insert(contentsOf: Array(t), at: cursor); text = String(c); cursor += t.count }
    func deleteBackward() { if selection > 0 { dropSelection(); return }; guard cursor > 0 else { return }; var c = chars; c.remove(at: cursor - 1); text = String(c); cursor -= 1 }
}

/// Moving the cursor with a tap while typing (Tony): the keyboard must start over where the cursor is,
/// never edit the text it was typing before.
final class KeyboardCursorTests: XCTestCase {
    private let sender = KeyboardView()

    private func make() -> (KeyboardViewController, CursorProxy) {
        let vc = KeyboardViewController()
        let p = CursorProxy()
        vc.proxy = p
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(x: 0, y: 0, width: 402, height: 300)
        vc.view.layoutIfNeeded()
        vc.viewWillAppear(false)
        vc.setLanguageForTests(1)
        return (vc, p)
    }
    private func type(_ s: String, _ vc: KeyboardViewController) {
        for ch in s { vc.keyboard(sender, didTap: ch == " " ? .space : .char(String(ch))) }
    }
    private func backspace(_ vc: KeyboardViewController, _ n: Int = 1) { for _ in 0..<n { vc.keyboard(sender, didTap: .backspace) } }
    /// A tap in the app: the cursor moves and iOS tells the keyboard.
    private func tap(_ vc: KeyboardViewController, _ p: CursorProxy, at i: Int) {
        vc.textWillChange(nil)
        p.cursor = i
        vc.selectionDidChange(nil)
        vc.textDidChange(nil)
    }

    /// The split wave's joystick pushed up or down: the cursor goes to the same column of the line above or below, keeps
    /// that column through shorter lines, and goes to the start or the end of the text when there is no such line.
    /// Whether the text field reports all of the text or, like a real one, only the cursor's line.
    func testUpAndDownByLineBreaks() {
        for lineOnly in [false, true] {
            let (vc, p) = make()
            p.lineOnly = lineOnly
            vc.lines.settle = { $0() }   // this text field reports at once
            p.text = "abc\ndefgh\nij"
            func up() { vc.keyboard(sender, moveCursorByLine: false) }
            func down() { vc.keyboard(sender, moveCursorByLine: true) }
            let m = lineOnly ? "line only: " : "all the text: "
            p.cursor = 9                       // defgh|
            up(); XCTAssertEqual(p.cursor, 3, m + "abc|: the line is shorter")
            down(); XCTAssertEqual(p.cursor, 9, m + "back to its column")
            down(); XCTAssertEqual(p.cursor, 12, m + "ij|")
            down(); XCTAssertEqual(p.cursor, 12, m + "the last line: the end of the text")
            up(); XCTAssertEqual(p.cursor, 9, m + "defgh|")
            up(); up(); XCTAssertEqual(p.cursor, 0, m + "the first line: the start of the text")
            down(); XCTAssertEqual(p.cursor, 9, m + "and back to its column")
            // a move along the line sets a new column
            p.cursor = 5                       // d|efgh
            vc.keyboard(sender, moveCursorBy: 1)   // de|fgh
            down(); XCTAssertEqual(p.cursor, 12, m + "ij|")
            vc.keyboard(sender, moveCursorBy: -1)  // i|j
            up(); XCTAssertEqual(p.cursor, 5, m + "d|efgh")
            down(); down(); XCTAssertEqual(p.cursor, 12, m + "from the middle of the last line: its end")
            // letting go of the stick forgets the column
            vc.keyboardCursorModeEnded(sender)
            p.cursor = 9; up()                 // abc|, wanting column 5
            vc.keyboardCursorModeEnded(sender)
            down(); XCTAssertEqual(p.cursor, 7, m + "def|gh: column 3, where it was")
            vc.keyboardCursorModeEnded(sender)
            // empty lines, and the start of a line
            p.text = "ab\n\ncd\n"; p.cursor = 5   // c|d
            up(); XCTAssertEqual(p.cursor, 3, m + "the empty line above")
            up(); XCTAssertEqual(p.cursor, 1, m + "a|b")
            down(); down(); XCTAssertEqual(p.cursor, 5, m + "c|d again")
            down(); XCTAssertEqual(p.cursor, 7, m + "the empty last line")
            down(); XCTAssertEqual(p.cursor, 7, m + "nothing below it")
            vc.keyboardCursorModeEnded(sender)
            p.cursor = 4                       // |cd
            up(); XCTAssertEqual(p.cursor, 3); up(); XCTAssertEqual(p.cursor, 0, m + "|ab")
            vc.keyboardCursorModeEnded(sender)
            // one paragraph, however it wraps on screen: the start and the end
            p.text = "một đoạn dài không xuống dòng"; p.cursor = 10
            up(); XCTAssertEqual(p.cursor, 0, m + "one paragraph: its start")
            down(); XCTAssertEqual(p.cursor, p.text.count, m + "one paragraph: its end")
            vc.keyboardCursorModeEnded(sender)
        }
    }

    /// A line is crossed in steps, each after the text field has reported the last: a push that comes meanwhile waits
    /// its turn (it is dropped), a move along the line stops it, and letting go of the stick lets it finish.
    func testLineMoveInSteps() {
        let (vc, p) = make()
        p.lineOnly = true
        var waiting: [() -> Void] = []
        vc.lines.settle = { waiting.append($0) }
        func report() { let w = waiting; waiting = []; w.forEach { $0() } }
        p.text = "abc\ndefgh\nij"; p.cursor = 12   // ij|
        vc.keyboard(sender, moveCursorByLine: false)
        XCTAssertEqual(p.cursor, 10, "first to the start of the line")
        vc.keyboard(sender, moveCursorByLine: false)   // pushed again before the first is over
        XCTAssertEqual(p.cursor, 10); XCTAssertEqual(waiting.count, 1, "one move at a time")
        vc.keyboardCursorModeEnded(sender)             // the finger leaves the stick: the move goes on
        report(); XCTAssertEqual(p.cursor, 9, "over the line break")
        report(); XCTAssertEqual(p.cursor, 6, "to its column: de|fgh")
        vc.keyboard(sender, moveCursorByLine: false)
        XCTAssertEqual(p.cursor, 6, "not before that last step is reported too")
        report(); XCTAssertTrue(waiting.isEmpty)
        // a move along the line while one is on its way: the rest of it is dropped
        vc.keyboard(sender, moveCursorByLine: false)
        XCTAssertEqual(p.cursor, 4)
        vc.keyboard(sender, moveCursorBy: 1)
        XCTAssertEqual(p.cursor, 5)
        report(); XCTAssertEqual(p.cursor, 5, "the line move stopped")
        vc.keyboard(sender, moveCursorByLine: true)    // and the stick is free again
        report(); report(); report()
        XCTAssertEqual(p.cursor, 11, "i|j")
    }

    func testTapInsideTheWordJustTyped() {
        let (vc, p) = make()
        type("tooi", vc)
        XCTAssertEqual(p.text.lowercased(), "tôi")
        tap(vc, p, at: 2)                 // tô|i
        type("s", vc)
        XCTAssertEqual(p.text.lowercased(), "tôsi")    // a new word at the cursor, not a tone on "tôi"
    }

    func testTapBackToAnEarlierWord() {
        let (vc, p) = make()
        type("xin chao", vc)
        tap(vc, p, at: 3)                 // xin| chao
        type("h", vc)
        XCTAssertEqual(p.text.lowercased(), "xinh chao")
    }

    func testTapThenTypeTelexOnTheWordBeforeTheCursor() {
        let (vc, p) = make()
        type("toi di ", vc)
        tap(vc, p, at: 3)                 // toi| di
        type("s", vc)
        XCTAssertEqual(p.text.lowercased(), "tois di ")   // the keyboard didn't type "toi": a lone s stays a letter
    }

    func testBackspaceAfterTap() {
        let (vc, p) = make()
        vc.setLanguageForTests(0)
        type("hello world", vc)
        tap(vc, p, at: 5)                 // hello| world
        backspace(vc)
        XCTAssertEqual(p.text.lowercased(), "hell world")
        type("p", vc)
        XCTAssertEqual(p.text.lowercased(), "hellp world")
    }

    func testBackspaceAfterTapDoesNotUndoAnAutoCorrection() {
        let (vc, p) = make()
        vc.setLanguageForTests(0)
        type("teh ", vc)
        let corrected = p.text
        tap(vc, p, at: 1)
        backspace(vc)
        XCTAssertEqual(p.text, String(corrected.prefix(0)) + String(corrected.dropFirst()))   // just one character, the one before the cursor
    }

    func testBackspaceAfterTheKeyboardReappearsDoesNotUndoAnAutoCorrection() {
        let (vc, p) = make()
        vc.setLanguageForTests(0)
        type("teh ", vc)
        let corrected = p.text
        XCTAssertNotEqual(corrected.lowercased(), "teh ")   // auto-correct ran
        vc.viewWillDisappear(false); vc.viewWillAppear(false)   // keyboard hidden, then back on the same text
        backspace(vc)
        XCTAssertEqual(p.text, String(corrected.dropLast()))   // only the space goes, the correction stays
    }

    func testTapToTheSamePlaceKeepsTheWord() {
        let (vc, p) = make()
        type("tooi", vc)
        tap(vc, p, at: p.text.count)      // tapped where the cursor already was
        type("s", vc)
        XCTAssertEqual(p.text.lowercased(), "tối")
    }

    func testTapToTheEndAfterEditingInTheMiddle() {
        let (vc, p) = make()
        type("ban toi", vc)
        tap(vc, p, at: 3)
        type("j", vc)                     // after a tap, a word already in the field isn't picked up again: "banj"
        tap(vc, p, at: p.text.count)      // back to the end: … toi|
        type("f", vc)
        XCTAssertEqual(p.text.lowercased(), "banj toif")   // neither word is edited behind the cursor
    }

    func testRepeatedDeleteAfterTapDeletesBeforeTheCursor() {
        let (vc, p) = make()
        type("mot hai ba", vc)
        tap(vc, p, at: 7)                 // mot hai| ba
        for i in 1...25 { vc.keyboardBackspaceRepeat(sender, count: i) }
        XCTAssertTrue(p.text.lowercased().hasSuffix(" ba"), p.text)
    }

    func testHeldDeleteShortensTheWord() {
        let (vc, p) = make()
        vc.setLanguageForTests(0)
        type("isnt", vc)
        backspace(vc)                     // Delete held: a tap, then repeats
        for i in 1...2 { vc.keyboardBackspaceRepeat(sender, count: i) }
        XCTAssertEqual(p.text.lowercased(), "i")
        type("t ", vc)
        XCTAssertEqual(p.text.lowercased(), "it ")    // the word is "it", not "isnt" → "isn't"
    }

    func testAppUndoToAnEarlierStateStartsOver() {
        let (vc, p) = make()
        type("toi di", vc)
        vc.textDidChange(nil)             // the app has our last edit
        p.text = String(p.text.prefix(4)); p.cursor = 4   // the app's undo: "toi |", a state we produced
        vc.textDidChange(nil)
        type("s", vc)
        XCTAssertEqual(p.text.lowercased(), "toi s")  // not a tone on "di" deleting the space: "toií"
    }

    func testAppCatchingUpAfterADeleteIsNotAMove() {
        let (vc, p) = make()
        type("tooi", vc); backspace(vc); type("i", vc)   // tôi, tô, tôi
        let full = p.text
        vc.textDidChange(nil)             // the app, lagging, reads back tôi (before the delete), tô, tôi
        p.text = String(full.prefix(2)); p.cursor = 2
        vc.textDidChange(nil)
        p.text = full; p.cursor = full.count
        vc.textDidChange(nil)
        type("s", vc)
        XCTAssertEqual(p.text.lowercased(), "tối")    // still the same word
    }
}
