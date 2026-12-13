import XCTest
import UIKit

/// Next words (the table, Apple Intelligence on top), and what a selection does to the strip and the keys.
final class NextWordsFlowTests: XCTestCase {
    private let sender = KeyboardView()

    override func tearDown() { AIAssist.stub = nil; super.tearDown() }

    private func make(_ lang: Int = 0) -> (KeyboardViewController, CursorProxy) {
        let vc = KeyboardViewController()
        let p = CursorProxy()
        vc.proxy = p
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(x: 0, y: 0, width: 402, height: 300)
        vc.view.layoutIfNeeded()
        vc.viewWillAppear(false)
        vc.setLanguageForTests(lang)
        return (vc, p)
    }
    private func type(_ s: String, _ vc: KeyboardViewController) {
        for ch in s { vc.keyboard(sender, didTap: ch == " " ? .space : .char(String(ch).lowercased())) }
    }
    /// Lets the queued strip update land.
    /// With a condition, waits up to 10 s for it (CI machines are slow); without one, just lets the queued work run.
    private func settle(_ until: (() -> Bool)? = nil) {
        let end = Date().addingTimeInterval(until == nil ? 0.5 : 10)
        let until = until ?? { false }
        repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) } while !until() && Date() < end
    }
    private func strip(_ vc: KeyboardViewController) -> [Suggestion] { vc.keyboardViewForTests.suggestions }
    private func select(_ p: CursorProxy, _ vc: KeyboardViewController, _ part: String) {
        let r = p.text.range(of: part)!
        p.cursor = p.text.distance(from: p.text.startIndex, to: r.lowerBound); p.selection = part.count
        vc.selectionDidChange(nil)
    }

    // the table
    func testTableVietnameseAndEnglish() {
        XCTAssertEqual(NextWords.shared.predict(before: "cảm ơn ").first, "bạn")
        XCTAssertTrue(NextWords.shared.predict(before: "thank you ").contains("for"))
        XCTAssertTrue(NextWords.shared.predict(before: "cảm ơn").isEmpty, "only after a space")
    }

    func testNextWordsAfterASpaceAndPick() {
        let (vc, p) = make(1)
        type("camr own ", vc)
        settle { self.strip(vc).first?.kind == .next }
        XCTAssertEqual(strip(vc).first?.text, "bạn")
        XCTAssertTrue(strip(vc).allSatisfy { $0.kind == .next })
        vc.keyboard(sender, pickSuggestion: 0)
        XCTAssertEqual(p.text, "Cảm ơn bạn ")
        settle { self.strip(vc).first?.kind == .next }
        XCTAssertFalse(strip(vc).isEmpty, "and the next ones")
    }

    // a selection
    func testTheVIENKeySwitchesLanguageWhileTextIsSelected() {
        let (vc, p) = make(1)
        let kv = vc.keyboardViewForTests
        p.text = "some words here"; p.cursor = 0
        select(p, vc, p.text)
        settle()
        vc.keyboard(sender, didTap: .language)
        XCTAssertEqual(kv.languageShort, "EN")
        XCTAssertEqual(p.text, "some words here", "the selection is left alone")
    }

    func testTypingOverASelectedJustTypedWordReplacesIt() {
        let (vc, p) = make(1)
        type("the toi", vc)
        select(p, vc, "toi")                                   // the word the engine was still typing
        type("s", vc)
        XCTAssertEqual(p.text, "The s")
    }

    func testNoNextWordsWhileTextIsSelected() {
        let (vc, p) = make()
        p.text = "hello there and more"; p.cursor = 6
        select(p, vc, "there and")
        settle()
        XCTAssertFalse(strip(vc).contains { $0.kind == .next }, "a tap would replace the selection")
    }

    func testTappingTheStripNeverTypesAKey() {
        let (vc, p) = make()
        p.text = "All good here."; p.cursor = 0
        select(p, vc, p.text)
        settle()
        let kv = vc.keyboardViewForTests
        XCTAssertNil(kv.capForTests(at: CGPoint(x: 100, y: 20)), "the strip is not the Q-row")
        XCTAssertNotNil(kv.capForTests(at: CGPoint(x: 100, y: kv.bounds.height - 30)))
    }
}
