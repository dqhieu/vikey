import XCTest
import UIKit

/// Field-specific layouts like the system keyboard (email, URL, web search, number pads), rendered for a look.
final class KeyboardLayoutTests: XCTestCase {
    private func render(_ type: UIKeyboardType, layer: KeyboardView.Layer = .letters, _ name: String) -> KeyboardView {
        let kb = KeyboardView(frame: CGRect(x: 0, y: 0, width: 402, height: KeyboardView.keyboardHeight(compactHeight: false)))
        kb.fieldType = type
        kb.layer_ = layer
        kb.backgroundColor = UIColor(red: 0.82, green: 0.83, blue: 0.86, alpha: 1)
        kb.layoutIfNeeded()
        let img = UIGraphicsImageRenderer(bounds: kb.bounds).image { ctx in kb.layer.render(in: ctx.cgContext) }
        try? FileManager.default.createDirectory(atPath: "/tmp/claude-501/layouts", withIntermediateDirectories: true)
        try? img.pngData()?.write(to: URL(fileURLWithPath: "/tmp/claude-501/layouts/\(name).png"))
        return kb
    }
    private func titles(_ kb: KeyboardView) -> [String] { kb.subviews.compactMap { ($0 as? KeyCap)?.label.text } }

    /// Paste takes the emoji key's place in the bottom row, and is in email, URL, web search and Twitter fields too.
    func testPasteReplacesEmoji() {
        func caps(_ kb: KeyboardView, symbol: String) -> [KeyCap] {   // a symbol image's description names it
            kb.subviews.compactMap { $0 as? KeyCap }.filter { $0.icon.image?.description.contains("system: \(symbol)") == true }
        }
        for layer in [KeyboardView.Layer.letters, .numbers, .symbols] {
            let kb = render(.default, layer: layer, "paste_\(layer)")
            let paste = caps(kb, symbol: "clipboard")
            XCTAssertEqual(paste.count, 1, "\(layer): one Paste key")
            XCTAssertGreaterThan(paste.first?.frame.minY ?? 0, 150, "\(layer): in the bottom row")
            XCTAssertTrue(caps(kb, symbol: "face.smiling").isEmpty, "\(layer): no emoji key")
        }
        // email, URL, web search (Safari's address bar) and Twitter fields keep Paste, with a usable space bar
        for (type, name) in [(UIKeyboardType.emailAddress, "email"), (.URL, "url"), (.webSearch, "websearch"), (.twitter, "twitter")] {
            let kb = render(type, "paste_\(name)")
            XCTAssertEqual(caps(kb, symbol: "clipboard").count, 1, "\(name): one Paste key")
            if let space = kb.subviews.compactMap({ $0 as? KeyCap }).first(where: { $0.label.text == kb.languageTitle }) {
                XCTAssertGreaterThanOrEqual(space.frame.width, 40, "\(name): the space bar still fits")
                // too narrow for "Tiếng Việt" (email, Twitter): a blank bar, not a cut-off name
                XCTAssertEqual(space.label.isHidden, space.frame.width < KeyboardView.spaceLabelMinWidth, "\(name): space label")
            } else if type != .URL { XCTFail("\(name): a space bar") }
        }
        let plain = render(.default, "paste_default_space")
        XCTAssertEqual(plain.subviews.compactMap { $0 as? KeyCap }.first { $0.label.text == plain.languageTitle }?.label.isHidden, false,
                       "the normal space bar keeps its label")
        let mail = render(.emailAddress, "paste_email_space")
        XCTAssertEqual(mail.subviews.compactMap { $0 as? KeyCap }.first { $0.label.text == mail.languageTitle }?.label.isHidden, true,
                       "email: the narrow space bar shows no label")
        // next to a globe key (Touch ID iPhones) there is no room: those fields go without Paste
        let kb = KeyboardView(frame: CGRect(x: 0, y: 0, width: 375, height: KeyboardView.keyboardHeight(compactHeight: false)))
        kb.showsGlobe = true; kb.fieldType = .emailAddress
        kb.layoutIfNeeded()
        XCTAssertTrue(caps(kb, symbol: "clipboard").isEmpty, "email with a globe key: no Paste")
    }

    /// VI/EN sits in the bottom row right after Paste, with the suggestion strip on or off.
    func testLanguageKeyNextToPaste() {
        KeyboardView.langStyle = 0
        defer { KeyboardView.barOn = false }
        for bar in [true, false] {
            KeyboardView.barOn = bar
            let kb = render(.default, bar ? "language_strip" : "language_nostrip")
            let caps = kb.subviews.compactMap { $0 as? KeyCap }.filter { !$0.isHidden }
            let bottom = caps.map(\.frame.minY).max() ?? 0
            let row = caps.filter { abs($0.frame.minY - bottom) < 1 }.sorted { $0.frame.minX < $1.frame.minX }
            let paste = row.firstIndex { $0.icon.image?.description.contains("system: clipboard") == true }
            let language = row.firstIndex { $0.label.text == "VI" }
            XCTAssertNotNil(paste, "strip \(bar): Paste in the bottom row")
            XCTAssertEqual(language, paste.map { $0 + 1 }, "strip \(bar): VI right after Paste")
            XCTAssertTrue(kb.mark.isHidden, "strip \(bar): no corner pill")
        }
    }

    func testEmailHasAtAndDot() { let t = titles(render(.emailAddress, "email")); XCTAssertTrue(t.contains("@") && t.contains(".")) }
    func testURLHasSlashAndDotCom() { let t = titles(render(.URL, "url")); XCTAssertTrue(t.contains("/") && t.contains(".com")) }
    func testWebSearchHasDot() { XCTAssertTrue(titles(render(.webSearch, "websearch")).contains(".")) }
    func testNumberPad() {
        let kb = render(.numberPad, layer: .numpad, "numberpad")
        XCTAssertEqual(Set(titles(kb).filter { !$0.isEmpty }), Set("1234567890".map(String.init)))
    }
    func testDecimalAndPhonePads() {
        XCTAssertTrue(titles(render(.decimalPad, layer: .numpad, "decimalpad")).contains(Locale.current.decimalSeparator ?? "."))
        XCTAssertTrue(titles(render(.phonePad, layer: .numpad, "phonepad")).contains("+"))
    }
    func testDefaultUnchanged() { let t = titles(render(.default, "default")); XCTAssertFalse(t.contains("@")) }
}

/// Design proposals: the VI/EN key in the top-left corner of the suggestion strip (Tony). Renders only.
final class LanguageKeyProposalTests: XCTestCase {
    func testRenderProposals() {
        KeyboardView.barOn = true
        for dark in [false, true] {
            for style in 0...3 {
                KeyboardView.langStyle = style
                let kb = KeyboardView(frame: CGRect(x: 0, y: 0, width: 402, height: KeyboardView.keyboardHeight(compactHeight: false)))
                kb.dark = dark
                kb.languageShort = "VI"; kb.languageTitle = "Tiếng Việt"
                kb.backgroundColor = dark ? UIColor(white: 0.17, alpha: 1) : UIColor(red: 0.82, green: 0.83, blue: 0.86, alpha: 1)
                kb.suggestions = [Suggestion(text: "tooi", quoted: true), Suggestion(text: "tôi", highlighted: true), Suggestion(text: "tối")]
                kb.layoutIfNeeded()
                let img = UIGraphicsImageRenderer(bounds: kb.bounds).image { ctx in kb.layer.render(in: ctx.cgContext) }
                try? img.pngData()?.write(to: URL(fileURLWithPath: "/tmp/claude-501/layouts/lang_\(style)_\(dark ? "dark" : "light").png"))
            }
        }
        KeyboardView.langStyle = 1
    }

    func testPillStates() {
        KeyboardView.barOn = true; KeyboardView.langStyle = 1
        for (lang, title) in [("VI", "Tiếng Việt"), ("EN", "English")] {
            let kb = KeyboardView(frame: CGRect(x: 0, y: 0, width: 402, height: KeyboardView.keyboardHeight(compactHeight: false)))
            kb.languageShort = lang; kb.languageTitle = title
            kb.backgroundColor = UIColor(red: 0.82, green: 0.83, blue: 0.86, alpha: 1)
            kb.layoutIfNeeded()
            let img = UIGraphicsImageRenderer(bounds: kb.bounds).image { ctx in kb.layer.render(in: ctx.cgContext) }
            try? img.pngData()?.write(to: URL(fileURLWithPath: "/tmp/claude-501/layouts/pill_\(lang).png"))
            let caps = kb.subviews.compactMap { $0 as? KeyCap }
            // the language key stays in the corner (it takes the taps); the corner element draws VI/EN over it
            XCTAssertTrue(caps.contains { $0.frame.minY < 40 && $0.frame.minX < 20 }, "the pill sits in the strip's corner")
            XCTAssertFalse(kb.mark.isHidden)
            XCTAssertEqual(kb.mark.vietnamese, lang == "VI")
        }
        KeyboardView.barOn = false
        let kb = KeyboardView(frame: CGRect(x: 0, y: 0, width: 402, height: KeyboardView.keyboardHeight(compactHeight: false)))
        kb.layoutIfNeeded()
        XCTAssertTrue(kb.subviews.compactMap { $0 as? KeyCap }.contains { $0.label.text == "VI" && $0.frame.minY > 150 }, "no strip: back in the bottom row")
    }
}


/// Key frames vs the iOS 26.5 system keyboard, measured from simulator screenshots of iPhone 17 Pro Max (440 pt).
final class SystemKeyboardGeometryTests: XCTestCase {
    func testMatchesSystemKeyboardAt440() throws {
        guard KeyboardView.tallKeys else { throw XCTSkip("needs a Pro Max-size simulator") }
        KeyboardView.barOn = true; KeyboardView.langStyle = 1
        let kb = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: KeyboardView.keyboardHeight(compactHeight: false)))
        kb.layoutIfNeeded()
        let caps = kb.subviews.compactMap { $0 as? KeyCap }
        func frame(_ label: String) -> CGRect? { caps.first { $0.label.text == label }?.frame }
        let q = try XCTUnwrap(frame("q")), a = try XCTUnwrap(frame("a")), z = try XCTUnwrap(frame("z")), p = try XCTUnwrap(frame("p"))
        let top = q.minY
        func near(_ v: CGFloat, _ want: CGFloat, _ what: String) { XCTAssertEqual(v, want, accuracy: 0.5, what) }
        near(q.minX, 6.67, "q x"); near(q.width, 37.33, "letter width")
        near(q.height, 48, "key height (taller than the system's 45)")
        near(p.maxX, 433.67, "p right edge")
        near(a.minX, 28.0, "a x"); near(a.minY - top, 54, "row pitch: rows 6 pt apart")
        near(z.minX, 71.33, "z x"); near(z.minY - top, 108, "row 3")
        // row 3 sides: shift 6.67 w 50.0, delete 383.33 w 50.33; bottom row: 123 w 48 at 6.67, return 331.33 w 102.33
        let row3 = caps.filter { abs($0.frame.minY - z.minY) < 1 }.sorted { $0.frame.minX < $1.frame.minX }
        near(row3.first!.frame.width, 50, "shift width"); near(row3.last!.frame.minX, 383.33, "delete x")
        let bottom = caps.filter { abs($0.frame.minY - (top + 162)) < 1 }.sorted { $0.frame.minX < $1.frame.minX }
        near(bottom.first!.frame.width, 48, "123 width"); near(bottom.last!.frame.minX, 331.33, "return x"); near(bottom.last!.frame.width, 102.33, "return width")
    }
}

/// The brand on the right of an empty suggestion strip (Tony). Renders only.
final class StripBrandTests: XCTestCase {
    func testRenderEmptyAndFullStrip() {
        KeyboardView.barOn = true
        KeyboardView.langStyle = 1
        for dark in [false, true] {
            for (name, s) in [("empty", [Suggestion]()), ("words", [Suggestion(text: "tooi", quoted: true), Suggestion(text: "tôi", highlighted: true), Suggestion(text: "tối")])] {
                let kb = KeyboardView(frame: CGRect(x: 0, y: 0, width: 402, height: KeyboardView.keyboardHeight(compactHeight: false)))
                kb.dark = dark
                kb.languageShort = "VI"; kb.languageTitle = "Tiếng Việt"
                kb.backgroundColor = dark ? UIColor(white: 0.17, alpha: 1) : UIColor(red: 0.82, green: 0.83, blue: 0.86, alpha: 1)
                kb.suggestions = s
                kb.layoutIfNeeded()
                let img = UIGraphicsImageRenderer(bounds: kb.bounds).image { ctx in kb.layer.render(in: ctx.cgContext) }
                try? FileManager.default.createDirectory(atPath: "/tmp/claude-501/layouts", withIntermediateDirectories: true)
                try? img.pngData()?.write(to: URL(fileURLWithPath: "/tmp/claude-501/layouts/brand_\(name)_\(dark ? "dark" : "light").png"))
            }
        }
    }
}

/// The corner mark's opening plays at most once every 10 minutes (Tony).
final class MarkIntroThrottleTests: XCTestCase {
    func testIntroAtMostEveryTenMinutes() {
        KeyboardView.barOn = true; KeyboardView.langStyle = 1
        let key = "markIntroLast"
        UserDefaults.standard.removeObject(forKey: key)
        let kb = KeyboardView(frame: CGRect(x: 0, y: 0, width: 402, height: KeyboardView.keyboardHeight(compactHeight: false)))
        kb.layoutIfNeeded()
        kb.playMarkIntro()
        let first = UserDefaults.standard.double(forKey: key)
        XCTAssertGreaterThan(first, 0, "the first opening plays")
        kb.playMarkIntro()
        XCTAssertEqual(UserDefaults.standard.double(forKey: key), first, "a second opening right after does not")
        UserDefaults.standard.set(first - 601, forKey: key)
        kb.playMarkIntro()
        XCTAssertGreaterThan(UserDefaults.standard.double(forKey: key), first - 601, "after 10 minutes it plays again")
        UserDefaults.standard.removeObject(forKey: key)
    }
}

/// The key under the corner element never shows, even when the strip came on after the keyboard was built
/// (Tony, build 51: a key-coloured square behind the pill in dark mode).
final class CornerKeyInvisibleTests: XCTestCase {
    func testLanguageKeyClearAfterStripTurnsOn() {
        KeyboardView.barOn = false; KeyboardView.langStyle = 1
        let kb = KeyboardView(frame: CGRect(x: 0, y: 0, width: 402, height: KeyboardView.keyboardHeight(compactHeight: false)))
        kb.dark = true
        kb.layoutIfNeeded()
        KeyboardView.barOn = true
        kb.setNeedsLayout(); kb.layoutIfNeeded()
        let cap = kb.subviews.compactMap { $0 as? KeyCap }.first { $0.frame.minY < 40 && $0.frame.minX < 20 }
        XCTAssertNotNil(cap)
        XCTAssertEqual(cap?.fill, .clear)
        XCTAssertEqual(cap?.normalColor, .clear)
    }
}

/// A tap iOS held back at the screen's edge (outer edge of shift, delete, 123, return) still vibrates (Hieu); only a
/// backlog of touches (a key already vibrated since this finger landed) stays quiet.
final class LateTouchHapticTests: XCTestCase {
    func testLateTouchVibratesUnlessBacklog() {
        let kb = KeyboardView(frame: CGRect(x: 0, y: 0, width: 402, height: KeyboardView.keyboardHeight(compactHeight: false)))
        kb.haptics = true
        kb.layoutIfNeeded()
        let cap = kb.subviews.compactMap { $0 as? KeyCap }.first!
        let start = Diag.haptics

        kb.press(cap, landed: CACurrentMediaTime() - 0.3)   // held back 300 ms, nothing else pressed
        XCTAssertEqual(Diag.haptics, start + 1, "a lone late touch vibrates")

        Thread.sleep(forTimeInterval: 0.06)                  // past the one-vibration-per-press window
        kb.press(cap, landed: CACurrentMediaTime() - 0.3)   // landed before the last vibration: a backlog
        XCTAssertEqual(Diag.haptics, start + 1, "a backlog touch stays quiet")

        Thread.sleep(forTimeInterval: 0.06)
        kb.press(cap, landed: CACurrentMediaTime())          // on time
        XCTAssertEqual(Diag.haptics, start + 2, "an on-time touch vibrates")
    }
}

/// The shift key is always blue with a white arrow (Hieu), in light and dark, on every letter page state.
final class ShiftTintTests: XCTestCase {
    func testShiftIsBlue() {
        for dark in [false, true] {
            let kb = KeyboardView(frame: CGRect(x: 0, y: 0, width: 402, height: KeyboardView.keyboardHeight(compactHeight: false)))
            kb.dark = dark
            kb.layoutIfNeeded()
            for state in [KeyboardView.Shift.off, .on, .locked] {
                kb.shift = state
                let shift = kb.subviews.compactMap { $0 as? KeyCap }.first { $0.icon.image?.description.contains("system: shift") == true || $0.icon.image?.description.contains("system: capslock") == true }
                XCTAssertEqual(shift?.fill, .systemBlue, "dark \(dark), \(state): blue")
                XCTAssertEqual(shift?.icon.tintColor, .white, "dark \(dark), \(state): white arrow")
            }
        }
    }
}

/// The delete key is always red with a white icon (Hieu), in light and dark, on every page.
final class DeleteTintTests: XCTestCase {
    func testDeleteIsRed() {
        for dark in [false, true] {
            let kb = KeyboardView(frame: CGRect(x: 0, y: 0, width: 402, height: KeyboardView.keyboardHeight(compactHeight: false)))
            kb.dark = dark
            for layer in [KeyboardView.Layer.letters, .numbers, .symbols] {
                kb.layer_ = layer
                kb.layoutIfNeeded()
                let delete = kb.subviews.compactMap { $0 as? KeyCap }.first { $0.icon.image?.description.contains("system: delete.left") == true }
                XCTAssertEqual(delete?.fill, .systemRed, "dark \(dark), \(layer): red")
                XCTAssertEqual(delete?.icon.tintColor, .white, "dark \(dark), \(layer): white icon")
            }
        }
    }
}

/// VI is indigo with a white label, EN the plain key with an indigo label; Paste is tinted only with something to
/// paste; a pressed key keeps its colour at half the opacity instead of turning white (Hieu).
final class KeyTintTests: XCTestCase {
    private func make(dark: Bool) -> KeyboardView {
        KeyboardView.langStyle = 0
        let kb = KeyboardView(frame: CGRect(x: 0, y: 0, width: 402, height: KeyboardView.keyboardHeight(compactHeight: false)))
        kb.dark = dark
        kb.layoutIfNeeded()
        return kb
    }
    private func caps(_ kb: KeyboardView) -> [KeyCap] { kb.subviews.compactMap { $0 as? KeyCap } }
    private func symbol(_ kb: KeyboardView, _ name: String) -> KeyCap? { caps(kb).first { $0.icon.image?.description.contains("system: \(name)") == true } }
    private func alpha(_ c: UIColor?) -> CGFloat { c?.cgColor.alpha ?? -1 }

    func testLanguageKeyTint() {
        for dark in [false, true] {
            let kb = make(dark: dark)
            let plain = caps(kb).first { $0.label.text == "Q" || $0.label.text == "q" }!.fill
            kb.languageShort = "VI"
            let vi = caps(kb).first { $0.label.text == "VI" }!
            XCTAssertNotEqual(vi.fill, plain, "dark \(dark): VI is tinted")
            XCTAssertEqual(alpha(vi.fill), 1, "dark \(dark): a solid indigo")
            XCTAssertEqual(vi.label.textColor, .white)
            kb.languageShort = "EN"
            let en = caps(kb).first { $0.label.text == "EN" }!
            XCTAssertEqual(en.fill, plain, "dark \(dark): EN is the plain key")
            XCTAssertNotEqual(en.label.textColor, .white, "dark \(dark): EN keeps the indigo label")
        }
    }

    func testPasteTintOnlyWithSomethingToPaste() {
        let kb = make(dark: false)
        let plain = caps(kb).first { $0.label.text == "Q" || $0.label.text == "q" }!.fill
        XCTAssertEqual(symbol(kb, "clipboard")?.fill, plain, "nothing to paste: plain")
        kb.pasteReady = true
        XCTAssertEqual(symbol(kb, "clipboard")?.fill, KeyboardView.pasteTint)
        XCTAssertEqual(symbol(kb, "clipboard")?.icon.tintColor, .white)
        kb.pasteReady = false
        XCTAssertEqual(symbol(kb, "clipboard")?.fill, plain)
    }

    func testPressedKeepsTheColourAtHalfOpacity() {
        let kb = make(dark: false)
        for cap in [symbol(kb, "shift"), symbol(kb, "delete.left"), caps(kb).first { $0.label.text == "Q" || $0.label.text == "q" }] {
            guard let cap else { return XCTFail("key missing") }
            XCTAssertEqual(cap.pressedColor, KeyboardView.pressed(cap.normalColor))
            XCTAssertEqual(alpha(cap.pressedColor), alpha(cap.normalColor) * 0.5, accuracy: 0.001)
        }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        symbol(kb, "shift")!.pressedColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        var r0: CGFloat = 0, g0: CGFloat = 0, b0: CGFloat = 0, a0: CGFloat = 0
        UIColor.systemBlue.resolvedColor(with: kb.traitCollection).getRed(&r0, green: &g0, blue: &b0, alpha: &a0)
        XCTAssertEqual(b, b0, accuracy: 0.01, "pressed shift stays blue, not white")
    }
}

/// Split wave (Vikey app › Bàn phím › Bố cục phím): two halves, each curving along its thumb's arc.
final class SplitWaveLayoutTests: XCTestCase {
    override func setUp() { super.setUp(); KeyboardView.langStyle = 0 }   // VI/EN in the bottom row, whatever ran before
    override func tearDown() { KeyboardView.splitWave = false; KeyboardView.barOn = false; super.tearDown() }

    private func make(_ layer: KeyboardView.Layer = .letters, width: CGFloat = 402, dark: Bool = false, name: String? = nil) -> KeyboardView {
        let kb = KeyboardView(frame: CGRect(x: 0, y: 0, width: width, height: KeyboardView.keyboardHeight(compactHeight: false)))
        kb.layer_ = layer
        kb.dark = dark
        kb.overrideUserInterfaceStyle = dark ? .dark : .light
        kb.backgroundColor = dark ? UIColor(red: 0.09, green: 0.09, blue: 0.12, alpha: 1) : UIColor(red: 0.82, green: 0.83, blue: 0.86, alpha: 1)
        kb.layoutIfNeeded()
        if let name {
            let img = UIGraphicsImageRenderer(bounds: kb.bounds).image { ctx in kb.layer.render(in: ctx.cgContext) }
            try? FileManager.default.createDirectory(atPath: "/tmp/claude-501/layouts", withIntermediateDirectories: true)
            try? img.pngData()?.write(to: URL(fileURLWithPath: "/tmp/claude-501/layouts/\(name).png"))
        }
        return kb
    }
    private func cap(_ kb: KeyboardView, _ t: String) -> KeyCap? { kb.subviews.compactMap { $0 as? KeyCap }.first { $0.label.text == t } }
    /// The key's level frame (a tilted view's frame is its bounding box).
    private func level(_ c: KeyCap) -> CGRect { CGRect(x: c.center.x - c.bounds.width / 2, y: c.center.y - c.bounds.height / 2, width: c.bounds.width, height: c.bounds.height) }
    private func angle(_ c: KeyCap) -> CGFloat { atan2(c.transform.b, c.transform.a) }

    func testOffByDefault() {
        XCTAssertFalse(KeyboardView.splitWave)
        let kb = make()
        XCTAssertTrue(kb.subviews.compactMap { $0 as? KeyCap }.allSatisfy { $0.transform.isIdentity }, "no key tilted")
    }

    func testHalvesPartAndCurve() throws {
        KeyboardView.barOn = true
        let flatHeight = KeyboardView.keyboardHeight(compactHeight: false)
        let flat = make()
        KeyboardView.splitWave = true
        XCTAssertEqual(KeyboardView.keyboardHeight(compactHeight: false), flatHeight + KeyboardView.waveDrop(compactHeight: false), "taller by the drop")
        let kb = make(name: "splitwave_letters")
        let split = KeyboardView.splitGap(width: 402), drop = KeyboardView.waveDrop(compactHeight: false)
        func f(_ t: String) throws -> CGRect { level(try XCTUnwrap(cap(kb, t), t)) }
        // the halves part between t|y, g|h, v|b (b goes to the right hand)
        for (l, r) in [("t", "y"), ("g", "h"), ("v", "b")] {
            XCTAssertEqual(try f(r).minX - f(l).maxX, 6 + split, accuracy: 0.5, "\(l)|\(r) gap")
        }
        // outer keys stay put, the keys toward the middle sink, the halves mirror each other
        let q0 = level(try XCTUnwrap(cap(flat, "q")))
        XCTAssertEqual(try f("q").minY, q0.minY, accuracy: 1.5, "q barely moves")
        XCTAssertGreaterThan(try f("t").minY, try f("q").minY + drop * 0.6, "t sinks")
        XCTAssertEqual(try f("q").minY, try f("p").minY, accuracy: 0.5, "q and p mirror")
        XCTAssertEqual(try f("t").minY, try f("y").minY, accuracy: 0.5, "t and y mirror")
        XCTAssertGreaterThan(angle(try XCTUnwrap(cap(kb, "t"))), 0.03, "the left half tilts down toward the middle")
        XCTAssertLessThan(angle(try XCTUnwrap(cap(kb, "y"))), -0.03, "the right half mirrors it")
        XCTAssertEqual(angle(try XCTUnwrap(cap(kb, "t"))), -angle(try XCTUnwrap(cap(kb, "y"))), accuracy: 0.001)
        XCTAssertLessThan(angle(try XCTUnwrap(cap(kb, "b"))), -0.03, "b tilts with the right half")
        // everything inside the keyboard, no two keys overlap, each key's centre types it
        let all = kb.subviews.compactMap { $0 as? KeyCap }.filter { !$0.isHidden }
        for c in all {
            let r = level(c)
            XCTAssertTrue(kb.bounds.contains(r), "\(c.label.text ?? "?") inside")
            XCTAssertTrue(kb.capForTests(at: CGPoint(x: r.midX, y: r.midY)) === c, "\(c.label.text ?? "?") centre types it")
            for o in all where o !== c { XCTAssertFalse(r.insetBy(dx: 1, dy: 1).intersects(level(o)), "\(c.label.text ?? "?") overlaps \(o.label.text ?? "?")") }
        }
        // the bottom row curves too: 123 and return barely move, VI sinks and tilts, a space bar in each half
        let space0 = level(try XCTUnwrap(cap(flat, flat.languageTitle)))
        XCTAssertEqual(flat.subviews.compactMap { $0 as? KeyCap }.filter { $0.label.text == flat.languageTitle }.count, 1, "off: one space bar")
        let spaces = kb.subviews.compactMap { $0 as? KeyCap }.filter { $0.label.text == kb.languageTitle }.sorted { $0.center.x < $1.center.x }
        XCTAssertEqual(spaces.count, 2, "a space bar in each half")
        let ls = level(spaces[0]), rs = level(spaces[1])
        XCTAssertEqual(ls.width, rs.width, accuracy: 0.5, "the same size")
        XCTAssertEqual(rs.minX - ls.maxX, 6 + split, accuracy: 0.5, "the halves' gap between them")
        XCTAssertGreaterThan(angle(spaces[0]), 0.02); XCTAssertLessThan(angle(spaces[1]), -0.02)
        for sp in [ls, rs] { XCTAssertLessThanOrEqual(sp.maxY, kb.bounds.height - 3 + 0.5, "the usual bottom margin at most") }
        let n123 = try f("123"), vi = try f("VI")
        XCTAssertEqual(n123.minY, space0.minY, accuracy: 1, "123 stays put")
        XCTAssertGreaterThan(vi.minY, n123.minY + drop * 0.3, "VI sinks")
        XCTAssertGreaterThan(angle(try XCTUnwrap(cap(kb, "VI"))), 0.02, "VI tilts with the left half")
        let ret = try XCTUnwrap(kb.subviews.compactMap { $0 as? KeyCap }.first { $0.icon.image?.description.contains("system: return") == true })
        XCTAssertLessThan(angle(ret), 0, "return tilts with the right half")
        // either space bar types a space
        let caps = kb.subviews.compactMap { $0 as? KeyCap }
        XCTAssertTrue(caps.contains { kb.capForTests(at: CGPoint(x: ls.midX, y: ls.midY)) === $0 && $0 === spaces[0] })
        XCTAssertTrue(caps.contains { kb.capForTests(at: CGPoint(x: rs.midX, y: rs.midY)) === $0 && $0 === spaces[1] })
    }

    func testRenders() {
        KeyboardView.splitWave = true
        KeyboardView.barOn = true
        _ = make(.numbers, name: "splitwave_numbers")
        _ = make(.symbols, name: "splitwave_symbols")
        _ = make(dark: true, name: "splitwave_dark")
        _ = make(width: 440, name: "splitwave_440")
        KeyboardView.barOn = false
        _ = make(name: "splitwave_nostrip")
    }

    /// The joystick sits between the halves, where g, h, v and b meet (numbers and symbols: between ( and ), as the row
    /// below parts elsewhere): round, clear of every key; only in the split layout.
    func testStickBetweenTheHalves() throws {
        let flat = make()
        XCTAssertTrue(flat.stick.isHidden, "off: no stick")
        XCTAssertNil(flat.stickSpot)
        KeyboardView.splitWave = true
        KeyboardView.barOn = true
        for (layer, l, r) in [(KeyboardView.Layer.letters, "g", "h"), (.numbers, "(", ")"), (.symbols, "<", ">")] {
            let kb = make(layer, name: layer == .letters ? "splitwave_stick" : nil)
            let k = kb.stick.frame, lf = level(try XCTUnwrap(cap(kb, l))), rf = level(try XCTUnwrap(cap(kb, r)))
            XCTAssertFalse(kb.stick.isHidden, "\(layer): a stick")
            XCTAssertEqual(k.width, k.height, accuracy: 0.01, "round")
            XCTAssertEqual(k.minX - lf.maxX, rf.minX - k.maxX, accuracy: 0.5, "\(layer): midway between \(l) and \(r)")
            let keys = kb.subviews.compactMap { $0 as? KeyCap }.filter { !$0.isHidden }
            if layer == .letters {
                // between the home row and the row below, v under g and b under h
                let vf = level(try XCTUnwrap(cap(kb, "v"))), bf = level(try XCTUnwrap(cap(kb, "b")))
                XCTAssertEqual(k.midX, (vf.maxX + bf.minX) / 2, accuracy: 0.5, "midway between v and b")
                XCTAssertEqual(k.midY, ((lf.maxY + rf.maxY) / 2 + (vf.minY + bf.minY) / 2) / 2, accuracy: 0.5, "between the two rows")
                XCTAssertGreaterThanOrEqual(k.width, 24, "the pocket has room for a bigger one")
                // clear of the four keys' round corners
                for f in [lf, rf, vf, bf] {
                    let R = KeyCap.cornerRadius
                    let arc = CGPoint(x: f.midX < k.midX ? f.maxX - R : f.minX + R, y: f.midY < k.midY ? f.maxY - R : f.minY + R)
                    XCTAssertGreaterThanOrEqual(hypot(arc.x - k.midX, arc.y - k.midY) - R - k.width / 2, 4, "clear of a key's corner")
                }
            } else {
                XCTAssertGreaterThanOrEqual(k.width, 20, "\(layer): big enough to see")
                XCTAssertGreaterThanOrEqual(k.minX - lf.maxX, 3.5, "\(layer): clear of \(l)")
                XCTAssertEqual(k.midY, (lf.midY + rf.midY) / 2, accuracy: 0.5, "\(layer): in the home row")
                for c in keys { XCTAssertFalse(k.intersects(level(c)), "\(layer): the stick overlaps \(c.label.text ?? "?")") }
            }
            // a touch on the stick is the stick's; every key's centre is still the key's
            XCTAssertTrue(kb.isOnStick(CGPoint(x: k.midX, y: k.midY)))
            XCTAssertTrue(kb.isOnStick(CGPoint(x: k.minX + 1, y: k.midY)))
            for c in keys { XCTAssertFalse(kb.isOnStick(c.center), "\(layer): \(c.label.text ?? "?")'s centre is its own") }
            // pushed all the way, the ball top stays on its socket, between the keys
            kb.beginStick(at: CGPoint(x: k.midX, y: k.midY), time: 0)
            for (dx, dy) in [(200.0, 0.0), (-200, 0), (0, 200), (0, -200)] {
                kb.pushStick(to: CGPoint(x: k.midX + dx, y: k.midY + dy))
                let ball = try XCTUnwrap(kb.stick.subviews.compactMap { $0 as? KeyCap }.first).frame, mid = kb.stick.bounds
                XCTAssertTrue(mid.insetBy(dx: -0.5, dy: -0.5).contains(ball), "\(layer): the ball stays on the socket")
                XCTAssertGreaterThan(hypot(ball.midX - mid.midX, ball.midY - mid.midY), 1, "\(layer): it leans")
                XCTAssertEqual(dx == 0 ? ball.midX : ball.midY, dx == 0 ? mid.midX : mid.midY, accuracy: 0.01, "\(layer): the way it is pushed only")
            }
            _ = kb.endStick(time: 1)
        }
        let pad = make(.numpad)
        XCTAssertTrue(pad.stick.isHidden, "number pad: no stick")
        XCTAssertNil(pad.stickSpot)
    }

    private final class CursorSpy: KeyboardViewDelegate {
        var moves: [Int] = [], lines: [Bool] = [], ended = 0
        func keyboard(_ view: KeyboardView, didTap kind: KeyKind) {}
        func keyboard(_ view: KeyboardView, insertAlternate text: String) {}
        func keyboardBackspaceRepeat(_ view: KeyboardView, count n: Int) {}
        func keyboard(_ view: KeyboardView, moveCursorBy offset: Int) { moves.append(offset) }
        func keyboard(_ view: KeyboardView, moveCursorByLine down: Bool) { lines.append(down) }
        func keyboardCursorModeEnded(_ view: KeyboardView) { ended += 1 }
        func keyboard(_ view: KeyboardView, pickSuggestion index: Int) {}
    }

    /// Pushing the joystick moves the cursor one character at once, then on and on while it is held, faster the further
    /// it is pushed; a quick tap is a typing miss (the nearest key), a finger that rested on it is nothing.
    func testStickMovesTheCursor() throws {
        KeyboardView.splitWave = true
        let kb = make(), spy = CursorSpy()
        kb.delegate = spy
        let c = try XCTUnwrap(kb.stickSpot).centre, dead = KeyboardView.stickDead
        func at(_ dx: CGFloat, _ dy: CGFloat = 0) -> CGPoint { CGPoint(x: c.x + dx, y: c.y + dy) }
        var total: Int { spy.moves.reduce(0, +) }
        /// Hold the stick where it is for this long, in 60 Hz frames.
        func hold(_ seconds: Double) { for _ in 0..<Int((seconds * 60).rounded()) { kb.stickTick(dt: 1.0 / 60) } }
        // a small push, inside the dead zone: nothing, however long
        kb.beginStick(at: c, time: 10)
        kb.pushStick(to: at(dead - 2)); hold(1)
        XCTAssertEqual(total, 0)
        // just past it: one character at once, then slowly on (3 a second)
        kb.pushStick(to: at(dead + 1))
        XCTAssertEqual(total, 1, "a flick is one character")
        hold(1.1)
        XCTAssertEqual(total, 4)
        XCTAssertTrue(spy.moves.allSatisfy { $0 == 1 }, "one character at a time")
        // all the way: 33 a second, and no faster beyond
        XCTAssertEqual(KeyboardView.stickSpeed(push: dead + 36), 33, accuracy: 0.01)
        XCTAssertEqual(KeyboardView.stickSpeed(push: 300), 33, accuracy: 0.01)
        XCTAssertEqual(KeyboardView.stickSpeed(push: -(dead + 36)), 33, accuracy: 0.01)
        kb.pushStick(to: at(100)); hold(1)
        XCTAssertEqual(Double(total), 4 + 33, accuracy: 1)
        // thrown to the other side: one back at once, then back at that side's speed
        let before = total
        kb.pushStick(to: at(-dead - 1))
        XCTAssertEqual(total, before - 1)
        hold(1.1)
        XCTAssertEqual(total, before - 4)
        // back to the middle: it stops
        kb.pushStick(to: c); hold(1)
        XCTAssertEqual(total, before - 4)
        XCTAssertTrue(spy.lines.isEmpty, "left and right never move a line")
        XCTAssertFalse(kb.endStick(time: 10.1), "a push types no key, however short")
        XCTAssertEqual(spy.ended, 1, "the controller starts over at the new cursor")
        XCTAssertEqual(kb.stick.lean, .zero, "it springs back")
        // a quick tap that never pushed it: the nearest key is typed, the cursor is left alone
        let after = total
        kb.beginStick(at: c, time: 20)
        kb.pushStick(to: at(3, 2))   // a tap wobbles
        XCTAssertTrue(kb.endStick(time: 20.1))
        // a finger that rested on the stick and left: nothing
        kb.beginStick(at: c, time: 30)
        XCTAssertFalse(kb.endStick(time: 30.6))
        XCTAssertEqual(total, after); XCTAssertEqual(spy.ended, 1)
        // no finger on the stick: nothing moves
        kb.pushStick(to: at(50)); kb.stickTick(dt: 1)
        XCTAssertEqual(total, after)
    }

    /// Pushed up or down the joystick moves the cursor a line at once, then a line at a time while held (2 to 4 a
    /// second). It goes the way it is pushed more, and keeps to that way through a wobble.
    func testStickMovesByLines() throws {
        KeyboardView.splitWave = true
        let kb = make(), spy = CursorSpy()
        kb.delegate = spy
        let c = try XCTUnwrap(kb.stickSpot).centre, dead = KeyboardView.stickDead
        func at(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: c.x + dx, y: c.y + dy) }
        func hold(_ seconds: Double) { for _ in 0..<Int((seconds * 60).rounded()) { kb.stickTick(dt: 1.0 / 60) } }
        kb.beginStick(at: c, time: 10)
        kb.pushStick(to: at(2, -dead - 1))
        XCTAssertEqual(spy.lines, [false], "up: a line up at once")
        hold(1.1)
        XCTAssertEqual(spy.lines, [false, false, false], "then 2 a second")
        XCTAssertEqual(KeyboardView.stickSpeed(push: 300, vertical: true), 4, accuracy: 0.01)
        // a wobble to the side while pushed up: still up, no characters
        kb.pushStick(to: at(-14, -dead - 4)); hold(0.6)
        XCTAssertEqual(spy.lines.count, 4); XCTAssertTrue(spy.lines.allSatisfy { !$0 })
        XCTAssertTrue(spy.moves.isEmpty)
        // clearly to the right now: characters, one at once
        kb.pushStick(to: at(30, -dead - 4))
        XCTAssertEqual(spy.moves, [1]); XCTAssertEqual(spy.lines.count, 4)
        // and down: a line down at once, however fast it is held one line per step
        kb.pushStick(to: at(4, 60))
        XCTAssertEqual(spy.lines.last, true); XCTAssertEqual(spy.lines.count, 5)
        hold(1)
        XCTAssertEqual(Double(spy.lines.count), 5 + 4, accuracy: 1)
        XCTAssertEqual(spy.moves, [1])
        XCTAssertFalse(kb.endStick(time: 10.1))
        XCTAssertEqual(spy.ended, 1)
    }

    /// The setting changes while a keyboard is built (the controller calls applySplitWave on appearing).
    func testTurningOnRebuilds() {
        let kb = make()
        func spaces() -> Int { kb.subviews.compactMap { $0 as? KeyCap }.filter { $0.label.text == kb.languageTitle }.count }
        XCTAssertEqual(spaces(), 1)
        KeyboardView.splitWave = true; kb.applySplitWave(); kb.layoutIfNeeded()
        XCTAssertEqual(spaces(), 2)
        KeyboardView.splitWave = false; kb.applySplitWave(); kb.layoutIfNeeded()
        XCTAssertEqual(spaces(), 1)
    }
}
