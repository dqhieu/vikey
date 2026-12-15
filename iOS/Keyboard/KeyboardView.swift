import UIKit

/// Debug readout (Vikey app › Hiện thông số bàn phím): what one key press costs on a real device.
enum Diag {
    static var on = false
    static var touchStart: CFTimeInterval = 0
    static var touchUp: CFTimeInterval = 0
    static var touches = 0, haptics = 0, edits = 0, late = 0
    static var suggestMs = 0.0, delayMs = 0.0   // delay: finger down → the keyboard sees the touch
    static var readMs = 0.0
    static var lastKind = "letter"
}

/// What a key does.
enum KeyKind: Equatable {
    case char(String)      // inserts this (letters stored lowercase)
    case shift, backspace, space, returnKey, globe, language, paste
    case emoji             // opens the emoji keyboard; no key has it since Paste took its place
    case layer(KeyboardView.Layer)
}

struct KeyDef {
    var kind: KeyKind
    var frame: CGRect = .zero
}

protocol KeyboardViewDelegate: AnyObject {
    func keyboard(_ view: KeyboardView, didTap kind: KeyKind)
    /// A long-press alternate (… – ’ ă ê …), already in the right case.
    func keyboard(_ view: KeyboardView, insertAlternate text: String)
    /// Delete held down: n = how many repeats so far (the controller speeds up to whole words).
    func keyboardBackspaceRepeat(_ view: KeyboardView, count n: Int)
    /// Space held down and dragged, or the split wave's stick pushed: move the cursor by this many characters.
    func keyboard(_ view: KeyboardView, moveCursorBy offset: Int)
    /// The split wave's stick pushed up or down: move the cursor to the line above or below.
    func keyboard(_ view: KeyboardView, moveCursorByLine down: Bool)
    func keyboardCursorModeEnded(_ view: KeyboardView)
    /// A tap on the suggestion strip (index into `suggestions`).
    func keyboard(_ view: KeyboardView, pickSuggestion index: Int)
}

/// The iOS 26 system keyboard, measured from the simulator (iPhone 17 Pro, 402 pt wide) and copied:
/// 6 pt gaps, a 52 pt strip on top (where the system shows
/// suggestions; here it gives the top-row key popups room, since iOS clips a keyboard to its view).
/// Keys are 46 pt tall, not the system's 43, with rows 6 pt apart like the keys side by side.
/// Touches are handled by this view, not per key, so fast typing between keys never gets lost.
final class KeyboardView: UIView {
    enum Layer { case letters, numbers, symbols, numpad }   // numpad: number, phone and decimal fields
    enum Shift { case off, on, locked }

    weak var delegate: KeyboardViewDelegate?
    var layer_: Layer = .letters { didSet { if layer_ != oldValue { rebuild() } } }
    var shift: Shift = .off { didSet { if shift != oldValue { refreshLabels() } } }
    var dark = false { didSet { if dark != oldValue { refreshColors() } } }
    var showsGlobe = false { didSet { if showsGlobe != oldValue { rebuild() } } }
    /// The text field's kind: email and web fields get @ . / .com keys like the system keyboard.
    var fieldType: UIKeyboardType = .default { didSet { if fieldType != oldValue { rebuild() } } }
    /// Emoji search: Return is a green checkmark ("done searching"), like the system keyboard (Tony).
    var returnIsDone = false { didSet { if returnIsDone != oldValue { refreshLabels() } } }
    // setters restyle keys only when something changed: they run on every key press
    var languageTitle = "Tiếng Việt" { didSet { if languageTitle != oldValue { refreshLabels() } } }
    var languageShort = "VI" {
        didSet {
            guard languageShort != oldValue else { return }
            refreshLabels()
            if Self.markOn { mark.setLanguage(vietnamese: languageShort == "VI", animated: animatesLanguage) }
            else if langTop && animatesLanguage { animateLanguagePill(toVietnamese: languageShort == "VI") }
        }
    }
    /// Off while the keyboard comes up (the saved language is set, not switched to), on once it's shown.
    var animatesLanguage = false
    var returnTitle = "return" { didSet { if returnTitle != oldValue { refreshLabels() } } }
    var returnIsBlue = false { didSet { if returnIsBlue != oldValue { refreshColors() } } }
    var haptics = false
    var globeButton: UIButton?
    /// The letters typed so far in the current word and the mode, for the fat-finger model.
    var wordContext: (() -> (prefix: String, vietnamese: Bool))?
    private var letterRects: [VKKeyRect] = []
    var keyRects: [VKKeyRect] { letterRects }
    private var letterCaps: [Character: KeyCap] = [:]
    private let diagLabel = UILabel()
    var diagnostics: String? {
        didSet { diagLabel.text = diagnostics; diagLabel.isHidden = diagnostics == nil }
    }
    /// Where the last typed key was touched (the auto-correct model weighs letters by it).
    /// Taken (set to nil) by the controller; nil when a key wasn't typed by a touch.
    var lastTapPoint: CGPoint?
    let bar = SuggestionBar()
    var suggestions: [Suggestion] = [] { didSet { if suggestions != oldValue { bar.show(suggestions) } } }

    private var keys: [(def: KeyDef, view: KeyCap)] = []
    private var touch: UITouch?                 // the touch that owns the current key
    private var touchKey: KeyCap?
    private var touchStart: CGPoint = .zero
    private var slideFromLayer = false         // 123 pressed and slid onto a symbol: back to letters after
    private let popup = KeyPopup()
    private let alternates = AlternatesView()
    private var holdTimer: Timer?
    private var repeatCount = 0
    private var cursorMode = false
    private var cursorAnchor: CGFloat = 0
    /// Split wave: the joystick between the two halves (Hieu). Pushed left or right it moves the cursor that way for as
    /// long as it is held, faster the further it is pushed, and springs back when let go: like holding the space bar
    /// and sliding, without the wait. Pushed up or down it moves the cursor a line.
    let stick = CursorStick()
    /// Where a touch is on the stick: its centre, and how far from it still counts. Nil when there is none.
    private(set) var stickSpot: (centre: CGPoint, reach: CGFloat)?
    func isOnStick(_ p: CGPoint) -> Bool { stickSpot.map { hypot(p.x - $0.centre.x, p.y - $0.centre.y) <= $0.reach } ?? false }
    private var onStick = false                 // the current touch began on the stick: it presses no key
    private var stickPushed = false             // … and pushed it: the cursor moved, this is not a tap
    private var stickStart = CGPoint.zero       // where the finger landed: the push is measured from there
    private var stickVertical = false           // pushed up or down (lines), not left or right (characters)
    private var stickPush: CGFloat = 0          // how far it is pushed now that way, right and down = +
    private var stickOwed: CGFloat = 0          // the part of a character moved since the last one
    private var stickTimer: Timer?
    private var stickDown: TimeInterval = 0
    /// A touch on the stick shorter than this that never pushed it is a tap that missed a key, not a hand on the stick.
    static let stickTapTime: TimeInterval = 0.25
    /// A push shorter than this does nothing: a finger resting on the stick wobbles.
    static let stickDead: CGFloat = 8
    /// Characters a second for a push: 3 just past the dead zone (one at a time, to place the cursor), 33 at the full
    /// push, 36 pt further. Squared, so the slow end is wide. Up and down, lines a second: 2 to 4 (a line takes
    /// the controller a few steps, each waiting for the text field to report: CursorLines).
    static func stickSpeed(push: CGFloat, vertical: Bool = false) -> CGFloat {
        guard abs(push) > stickDead else { return 0 }
        let f = min((abs(push) - stickDead) / 36, 1)
        return vertical ? 2 + 2 * f * f : 3 + 30 * f * f
    }
    let feedback = KeyHaptics()

    // geometry (portrait iPhone; scaled for other widths; landscape rows are shorter)
    /// The suggestion strip is shown only when word suggestions are on; without it the keys start right away
    /// (Tony: no empty strip), and auto-correct still works, just without showing its fix first.
    /// Diagnostics add a readout line above it.
    static var barOn = false
    /// Where the VI/EN key sits: 0 = bottom row, next to Paste; 1-3 = the top-left corner of the suggestion strip
    /// (Tony's proposals): 1 a "VI" pill, 2 a "VI | EN" switch, 3 a "VI ⇄" chip. Only renders use 1-3 now.
    static var langStyle = 0
    private var langTop: Bool { Self.langStyle > 0 && Self.barOn && Self.searchTop == nil && layer_ != .numpad }
    private var langTopWidth: CGFloat { [0, 50, 96, 70][min(Self.langStyle, 3)] }
    /// The corner element: VI/EN switch and Vikey mark in one (LangMark.swift, Tony picked design A). Off = the plain
    /// pill and the strip's brand on the right (kept for the render tests of the old proposals).
    static var markOn = true
    let mark = LangMarkView()
    /// The keyboard is up: the mark plays its opening, at most once every 10 minutes (Tony: opening the keyboard many
    /// times in a row, switching apps, must not replay it). Saved, since iOS ends the keyboard's process often.
    static var markIntroEvery: TimeInterval = 600
    func playMarkIntro() {
        guard Self.markOn && langTop else { return }
        let key = "markIntroLast", now = Date().timeIntervalSince1970
        guard now - UserDefaults.standard.double(forKey: key) >= Self.markIntroEvery else { return }
        UserDefaults.standard.set(now, forKey: key)
        mark.playIntro()
    }
    static let pillH: CGFloat = 38
    static let barH: CGFloat = 44
    /// The corner of the glass iOS puts the keyboard in (measured, iOS 26.5: 80 px at 3x). Anything in a corner
    /// is concentric with it: its radius = this − its inset (Tony).
    static let hostCorner: CGFloat = 26.67
    static func diagH(compactHeight: Bool) -> CGFloat { Diag.on ? (compactHeight ? 30 : 40) : 0 }
    /// Emoji search (EmojiKeyboardView): the search field and a row of results take the top instead of the strip.
    static var searchTop: CGFloat?
    /// Keys are 48 pt tall on Pro Max-size iPhones (430-440 pt wide), 46 below that (Hieu); the iOS 26.5 system
    /// keyboard's are 45 / 43. Rows are 6 pt apart, the same as the keys side by side (Hieu).
    static let rowGap: CGFloat = 6
    /// Below this the space bar's language name ("Tiếng Việt", "English") would be cut off, so it shows none.
    static let spaceLabelMinWidth: CGFloat = 80
    static var portraitWidth: CGFloat { min(UIScreen.main.bounds.width, UIScreen.main.bounds.height) }
    static var tallKeys: Bool { portraitWidth >= 428 }
    static func metrics(compactHeight: Bool) -> (top: CGFloat, keyH: CGFloat, pitch: CGFloat, bottom: CGFloat) {
        let keyH: CGFloat = tallKeys ? 48 : 46, pitch = keyH + rowGap
        if let t = searchTop { return compactHeight ? (top: t, keyH: 34, pitch: 40, bottom: 4) : (top: t, keyH: keyH, pitch: pitch, bottom: 3) }
        let extra = diagH(compactHeight: compactHeight) + (barOn ? barH : 0)
        if compactHeight { return (top: 8 + extra, keyH: 34, pitch: 40, bottom: 4) }
        // Pro Max: rows 51.33 below the keyboard's top edge, and 2.67 pt higher than with a 3 pt bottom (measured
        // side by side with the system keyboard in the same app, iOS 26.5)
        if tallKeys { return (top: 11 + extra - (barOn ? 3.67 : 0), keyH: keyH, pitch: pitch, bottom: 5.67) }
        return (top: 11 + extra - (barOn ? 3 : 0), keyH: keyH, pitch: pitch, bottom: 3)
    }
    static func keyboardHeight(compactHeight: Bool) -> CGFloat {
        let m = metrics(compactHeight: compactHeight)
        return m.top + 3 * m.pitch + m.keyH + m.bottom + waveDrop(compactHeight: compactHeight)
    }
    /// Split wave (Vikey app › Bàn phím › Bố cục phím): the three rows above the space bar part in the middle, and
    /// each half of every row curves along the sweep of its thumb, which pivots at the phone's bottom corner: the outer
    /// keys stay where they are, the keys toward the middle sit lower and tilt along the arc. The space bar, across the
    /// middle, stays level at the curve's lowest point. The keyboard is taller by the drop. Between the halves, where
    /// g, h, v and b meet, is a joystick that moves the cursor (CursorStick).
    static var splitWave = false
    /// How much lower the innermost keys sit than the outermost (the bottom row moves down by as much).
    static func waveDrop(compactHeight: Bool) -> CGFloat { splitWave ? (compactHeight ? 6 : 10) : 0 }
    /// The gap between the two halves.
    static func splitGap(width: CGFloat) -> CGFloat { splitWave ? max(20, (width * 0.06).rounded()) : 0 }
    private var compactHeight: Bool { traitCollection.verticalSizeClass == .compact }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        // not .clear: iOS doesn't deliver touches on fully transparent parts of a keyboard,
        // so taps in the gaps between keys were lost
        backgroundColor = UIColor.black.withAlphaComponent(0.001)
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: layout

    private func rowKinds() -> [[KeyKind]] {
        func chars(_ s: String) -> [KeyKind] { s.map { .char(String($0)) } }
        // the system's email, URL, web search and Twitter layouts have no emoji key: room for @ . / .com and the space bar.
        // Paste stays there too (Hieu: pasting a link into Safari's address bar), except next to a globe key, where
        // the space bar would have no room left
        let special = layer_ == .letters && [.emailAddress, .URL, .webSearch, .twitter].contains(fieldType)
        var bottom: [KeyKind] = [layer_ == .letters ? .layer(.numbers) : .layer(.letters)] + (special && showsGlobe ? [] : [.paste])
        bottom.append(.language)   // VI/EN right after Paste
        if showsGlobe { bottom.append(.globe) }
        switch (layer_, fieldType) {   // like the system keyboard's email, URL, web search and Twitter layouts
        case (.letters, .emailAddress): bottom += [.space, .char("@"), .char(".")]
        case (.letters, .URL): bottom += [.char("."), .char("/"), .char(".com")]
        case (.letters, .webSearch): bottom += [.space, .char(".")]
        case (.letters, .twitter): bottom += [.space, .char("@"), .char("#")]
        default: bottom.append(.space)
        }
        // split wave: a space bar in each half, one under each thumb (Hieu)
        if Self.splitWave && layer_ != .numpad, let i = bottom.firstIndex(of: .space) { bottom.insert(.space, at: i) }
        bottom.append(.returnKey)
        switch layer_ {
        case .numpad:
            let left: KeyKind? = fieldType == .decimalPad ? .char(Locale.current.decimalSeparator ?? ".")
                : fieldType == .phonePad ? .char("+") : nil
            return [chars("123"), chars("456"), chars("789"), (left.map { [$0] } ?? []) + [.char("0"), .backspace]]
        case .letters: return [chars("qwertyuiop"), chars("asdfghjkl"), [.shift] + chars("zxcvbnm") + [.backspace], bottom]
        case .numbers: return [chars("1234567890"), chars("-/:;()$&@\""), [.layer(.symbols)] + chars(".,?!'") + [.backspace], bottom]
        case .symbols: return [chars("[]{}#%^*+="), chars("_\\|~<>€£¥•"), [.layer(.numbers)] + chars(".,?!'") + [.backspace], bottom]
        }
    }

    /// The split wave setting changed under a keyboard already built: the space bar is one key or two.
    func applySplitWave() { if builtSplit != Self.splitWave { rebuild() } }
    private var builtSplit = false

    private func rebuild() {
        builtSplit = Self.splitWave
        keys.forEach { $0.view.removeFromSuperview() }
        keys = []
        globeButton?.removeFromSuperview(); globeButton = nil
        for row in rowKinds() {
            for kind in row {
                let cap = KeyCap()
                cap.isUserInteractionEnabled = false
                addSubview(cap)
                keys.append((KeyDef(kind: kind), cap))
                if kind == .globe { let b = UIButton(type: .custom); addSubview(b); globeButton = b }
            }
        }
        diagLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        diagLabel.textColor = .secondaryLabel
        diagLabel.textAlignment = .center
        diagLabel.numberOfLines = 2
        addSubview(diagLabel)
        diagLabel.isHidden = diagnostics == nil
        addSubview(bar)
        bar.onPick = { [unowned self] i in self.delegate?.keyboard(self, pickSuggestion: i) }
        bar.onBrand = { [unowned self] in self.openVikeyApp() }
        addSubview(mark)
        addSubview(stick)
        addSubview(popup); popup.isHidden = true
        addSubview(alternates); alternates.isHidden = true
        setFonts()
        refreshLabels()
        // frames now, not at the next layout pass: a touch that comes first (a slide off ABC/123, the next tap of
        // fast typing) found every new key at zero size and was dropped
        setNeedsLayout()
        layoutIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let m = Self.metrics(compactHeight: compactHeight)
        let W = bounds.width
        // measured on the iOS 26.5 system keyboard at 402 and 440 pt (Tony: same sizes as the system keyboard):
        // the side margin and the gaps don't scale, the letter keys take the rest; function keys grow with the width
        let s = W / 402                       // older proportions still used for the less-measured pieces
        let side: CGFloat = 6.67, gap: CGFloat = 6
        let split = layer_ == .numpad ? 0 : Self.splitGap(width: W), drop = Self.waveDrop(compactHeight: compactHeight)
        let key = (W - 2 * side - 9 * gap - split) / 10
        func part(_ i: Int) -> CGFloat { i >= 5 ? split : 0 }   // the right half starts at the 6th key (y, h, n)
        func lerp(_ at402: CGFloat, _ at440: CGFloat) -> CGFloat { at402 + (W - 402) * (at440 - at402) / 38 }
        let rows = rowKinds()
        var frames: [CGRect] = []
        if layer_ == .numpad {   // 3 × 4, the whole height, like the system number pad
            let g = 6 * s, top: CGFloat = 8, bottomPad: CGFloat = 4
            let kw = (W - 2 * side - 2 * g) / 3, kh = (bounds.height - top - bottomPad - 3 * g) / 4
            for (r, row) in rows.enumerated() {
                let cols = row.count == 2 ? [1, 2] : [0, 1, 2]   // number pad: no key bottom left
                for (i, _) in row.enumerated() {
                    frames.append(CGRect(x: side + CGFloat(cols[i]) * (kw + g), y: top + CGFloat(r) * (kh + g), width: kw, height: kh))
                }
            }
        } else {
        for (r, row) in rows.enumerated() {
            let y = m.top + CGFloat(r) * m.pitch
            func rect(_ x: CGFloat, _ w: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: m.keyH) }
            switch r {
            case 0:
                for i in 0..<row.count { frames.append(rect(side + CGFloat(i) * (key + gap) + part(i), key)) }
            case 1:
                if row.count == 9 {
                    let x0 = side + (key + gap) / 2
                    for i in 0..<9 { frames.append(rect(x0 + CGFloat(i) * (key + gap) + part(i), key)) }
                } else {
                    for i in 0..<row.count { frames.append(rect(side + CGFloat(i) * (key + gap) + part(i), key)) }
                }
            case 2:
                let fn = lerp(45.5, 50.17)   // shift and delete: 45.33/45.67 at 402, 50.0/50.33 at 440
                frames.append(rect(side, fn))
                let inner = row.count - 2
                if inner == 7 {
                    let x0 = side + (key + gap) * 1.5
                    // split wave: b goes to the right hand (Hieu), so the gap is after v here, not after the 5th key
                    for i in 0..<7 { frames.append(rect(x0 + CGFloat(i) * (key + gap) + part(i + 1), key)) }
                } else {   // 5 wide punctuation keys between the function keys (split: 2 | 3, the gap left of ?)
                    let left = side + fn + gap * 2.5, right = W - side - fn - gap * 2.5
                    let w = (right - left - CGFloat(inner - 1) * gap - split) / CGFloat(inner)
                    for i in 0..<inner { frames.append(rect(left + CGFloat(i) * (w + gap) + (i >= inner / 2 ? split : 0), w)) }
                }
                frames.append(rect(W - side - fn, fn))
            default:
                let small = lerp(43.33, 48), ret = lerp(93, 102.33)   // 123, paste; return
                var x = side
                let fixed = row.filter { if case .char = $0 { return false }; return $0 != .space && $0 != .returnKey }.count
                let charKeys = row.filter { if case .char = $0 { return true }; return false }.count
                let hasSpace = row.contains(.space)
                let spaces = row.filter { $0 == .space }.count
                var spaceW: CGFloat = 0
                // without a space bar (URL fields) the extra keys share the room; with one they are small
                let charW: CGFloat = hasSpace ? small : (W - 2 * side - ret - CGFloat(fixed) * (small + gap) - CGFloat(charKeys) * gap) / CGFloat(max(1, charKeys))
                for kind in row {
                    switch kind {
                    case .space:
                        let after = CGFloat(charKeys) * (small + gap)
                        let room = W - side - ret - gap - x - after
                        if spaces == 2 {   // split wave: the room shared by two space bars, the halves' gap between them
                            if spaceW == 0 { spaceW = (room - gap - split) / 2; frames.append(rect(x, spaceW)); x += spaceW + gap + split }
                            else { frames.append(rect(x, spaceW)); x += spaceW + gap }
                        } else { frames.append(rect(x, room)); x += room + gap }
                    case .returnKey:
                        frames.append(rect(W - side - ret, ret))
                    case .language where langTop:   // up in the strip's corner: the bottom row gets its room
                        // inset the side margin from the top and the left, so it's concentric with the corner
                        let dh = Self.diagH(compactHeight: compactHeight)
                        frames.append(CGRect(x: side, y: dh + side, width: langTopWidth, height: Self.pillH))
                    case .char:
                        frames.append(rect(x, charW)); x += charW + gap
                    default:
                        frames.append(rect(x, small)); x += small + gap
                    }
                }
            }
        }
        }
        // the wave: each half sinks and tilts toward the middle, along its thumb's arc, the bottom row too
        var angles = [CGFloat](repeating: 0, count: frames.count)
        var inner: [Int: Int] = [:]   // per row, the last key of its left half (g, v): the stick sits by them
        if drop > 0 && layer_ != .numpad {
            let reach = (W - split) / 2 - side   // outer edge → the inner edge of a half
            var i0 = 0
            for (r, row) in rows.enumerated() {
                let idx = Array(i0..<min(i0 + row.count, frames.count)); i0 += row.count
                // which half a key is in: by the row's split (the stagger puts the upper rows' gaps right of the middle,
                // and the space bars' gap too: Return is wider than 123); a row without one (URL fields have no space
                // bar) by the middle, where a key across it stays level at the curve's lowest point
                var splitX = W / 2, parted = false
                if idx.count > 1, let j = idx.dropLast().max(by: { frames[$0 + 1].minX - frames[$0].maxX < frames[$1 + 1].minX - frames[$1].maxX }),
                   frames[j + 1].minX - frames[j].maxX >= split {
                    splitX = (frames[j].maxX + frames[j + 1].minX) / 2; parted = true
                    inner[r] = j
                }
                for i in idx {
                    if r == 3, row[i - idx[0]] == .language, langTop { continue }   // up in the strip's corner
                    let f = frames[i]
                    if !parted && f.minX < W / 2 && f.maxX > W / 2 { frames[i].origin.y += drop; continue }
                    let left = f.midX < splitX
                    let u = min(max((left ? f.midX - side : W - side - f.midX) / reach, 0), 1)
                    frames[i].origin.y += drop * u * u
                    angles[i] = atan(2 * drop * u / reach) * (left ? 1 : -1)   // the curve's tangent: (drop·u²)' = 2·drop·u / reach
                }
            }
        }
        // the stick: between the halves. Letters: where g, h, v and b meet (Hieu), as big as the pocket their round
        // corners leave. Numbers and symbols: the row below parts elsewhere, so in the home row's gap, between ( and )
        stickSpot = nil
        if let j = inner[1] {
            let l = frames[j], n = frames[j + 1]
            var c = CGPoint(x: (l.maxX + n.minX) / 2, y: (l.midY + n.midY) / 2)
            var d = min(n.minX - l.maxX - 8, m.keyH - 4, 30)   // round: nearest the keys at one point only, 4 pt there
            if let k = inner[2], abs((frames[k].maxX + frames[k + 1].minX) / 2 - c.x) < 1 {
                let below = [frames[k], frames[k + 1]]
                c.y = ((l.maxY + n.maxY) / 2 + (below[0].minY + below[1].minY) / 2) / 2
                // from the centre to each key's corner arc; 5 pt off it, as the keys are drawn tilted
                let R = KeyCap.cornerRadius
                let room = ([l, n] + below).map { f -> CGFloat in
                    hypot((f.midX < c.x ? f.maxX - R : f.minX + R) - c.x, (f.midY < c.y ? f.maxY - R : f.minY + R) - c.y) - R
                }.min() ?? 0
                d = min(max(2 * (room - 5), d), 32)
            }
            stick.frame = CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
            stickSpot = (c, d / 2 + 3)
        }
        stick.isHidden = stickSpot == nil
        let dh = Self.diagH(compactHeight: compactHeight)
        diagLabel.frame = CGRect(x: 8, y: 2, width: W - 16, height: max(dh - 4, 20))
        bar.isHidden = !Self.barOn || Self.searchTop != nil || layer_ == .numpad
        diagLabel.isHidden = diagnostics == nil || Self.searchTop != nil   // the emoji search field sits there
        let barX = side + (langTop ? langTopWidth + 8 : 0)
        let barY = langTop ? dh + side + Self.pillH / 2 - (Self.barH - 4) / 2 : dh + 2   // centred on the pill
        bar.frame = CGRect(x: barX, y: barY, width: W - side - barX, height: Self.barH - 4)
        bar.showsBrand = !Self.markOn   // no Vikey logo on an empty strip (only the old proposal renders had one)
        mark.isHidden = !(Self.markOn && langTop)
        if !mark.isHidden {
            // the key under the corner element is only a tap area; its colours may date from before the strip was on
            // (a key-coloured square showed behind the pill in dark mode, Tony, build 51)
            if let v = keys.first(where: { $0.def.kind == .language })?.view {
                v.normalColor = .clear; v.pressedColor = .clear; v.layer.shadowOpacity = 0
                v.fill = .clear
            }
            mark.frame = CGRect(x: side, y: dh + side, width: W - 2 * side, height: Self.pillH)
            mark.pillWidth = langTopWidth
            mark.dark = dark
            mark.setLanguage(vietnamese: languageShort == "VI", animated: false)
        }
        letterRects = []; letterCaps = [:]
        for i in keys.indices where i < frames.count {
            keys[i].def.frame = frames[i]   // level: touches and the fat-finger model use it, the tilt is only drawn
            keys[i].view.transform = .identity
            keys[i].view.frame = frames[i]
            if angles[i] != 0 { keys[i].view.transform = CGAffineTransform(rotationAngle: angles[i]) }
            // a narrow space bar (email and Twitter fields, with Paste) shows no "Tiếng…": a blank bar reads better (Hieu)
            if keys[i].def.kind == .space { keys[i].view.label.isHidden = frames[i].width < Self.spaceLabelMinWidth }
            if keys[i].def.kind == .globe { globeButton?.frame = frames[i].insetBy(dx: -gap / 2, dy: -6) }
            if layer_ == .letters, case .char(let c) = keys[i].def.kind, let ch = c.first, let a = ch.asciiValue, ch.isLetter {
                let f = frames[i]
                letterRects.append(VKKeyRect(letter: CChar(bitPattern: a), x: Float(f.minX), y: Float(f.minY), w: Float(f.width), h: Float(f.height)))
                letterCaps[ch] = keys[i].view
            }
        }
    }

    // MARK: appearance

    private func title(for kind: KeyKind) -> (String?, UIImage?) {
        let sym = UIImage.SymbolConfiguration(pointSize: 19, weight: .regular)
        switch kind {
        case .char(let c): return (shift != .off && layer_ == .letters && c.count == 1 ? c.uppercased() : c, nil)
        case .shift: return (nil, UIImage(systemName: shift == .locked ? "capslock.fill" : (shift == .on ? "shift.fill" : "shift"), withConfiguration: sym))
        case .backspace: return (nil, UIImage(systemName: "delete.left", withConfiguration: sym))
        case .space: return (cursorMode ? "" : languageTitle, nil)
        case .returnKey:
            if returnIsDone { return (nil, UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold))) }
            return returnTitle == "return" ? (nil, UIImage(systemName: "return", withConfiguration: sym)) : (returnTitle, nil)
        case .globe: return (nil, UIImage(systemName: "globe", withConfiguration: sym))
        case .paste: return (nil, UIImage(systemName: "clipboard", withConfiguration: sym))
        case .emoji: return (nil, UIImage(systemName: "face.smiling", withConfiguration: sym))
        case .language: return (languageShort, nil)
        case .layer(let l): return (l == .letters ? "ABC" : (l == .numbers ? "123" : "#+="), nil)
        }
    }

    private func setFonts() {
        for (def, v) in keys {
            switch def.kind {
            case .char(let c): v.label.font = .systemFont(ofSize: c.count > 1 ? 16 : layer_ == .numpad ? 26 : layer_ == .letters ? 23 : 22, weight: .regular)
            case .space: v.label.font = .systemFont(ofSize: 15, weight: .regular); v.label.adjustsFontSizeToFitWidth = true; v.label.minimumScaleFactor = 0.6
            case .language: v.label.font = .systemFont(ofSize: 16, weight: .semibold)
            case .returnKey: v.label.font = .systemFont(ofSize: 16, weight: .medium)
            default: v.label.font = .systemFont(ofSize: 16, weight: .regular)
            }
        }
    }

    private func refreshLabels() {
        for (def, v) in keys {
            var (t, img) = title(for: def.kind)
            if cursorMode, case .char = def.kind { t = "" }     // the system keyboard blanks the keys in cursor mode
            if def.kind == .language && langTop { styleTopLanguage(v); continue }
            if v.label.text != t { v.label.text = t }
            if v.icon.image != img { v.icon.image = img }
        }
        refreshColors()
    }

    /// The switch, seen: the new language rolls in (up into VI, down into EN) and the pill pops.
    private func animateLanguagePill(toVietnamese vi: Bool) {
        guard let v = keys.first(where: { $0.def.kind == .language })?.view else { return }
        let roll = CATransition()
        roll.type = .push
        roll.subtype = vi ? .fromTop : .fromBottom
        roll.duration = 0.22
        roll.timingFunction = CAMediaTimingFunction(name: .easeOut)
        v.label.layer.add(roll, forKey: "roll")
        let tint = CATransition(); tint.type = .fade; tint.duration = 0.22
        v.layer.add(tint, forKey: "tint")
        v.transform = CGAffineTransform(scaleX: 0.86, y: 0.86)
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.45, initialSpringVelocity: 6, options: [.allowUserInteraction]) {
            v.transform = .identity
        }
    }

    /// The proposals for a VI/EN key in the strip's corner.
    private func styleTopLanguage(_ v: KeyCap) {
        if Self.markOn { v.label.attributedText = nil; v.label.text = nil; v.icon.image = nil; v.layer.shadowOpacity = 0; return }
        let brand = dark ? UIColor(red: 0.62, green: 0.60, blue: 1, alpha: 1) : UIColor(red: 0.31, green: 0.27, blue: 0.90, alpha: 1)
        v.layer.cornerRadius = Self.pillH / 2   // = hostCorner − the inset, give or take a point
        v.layer.cornerCurve = .continuous
        v.icon.image = nil
        switch Self.langStyle {
        case 2:   // both, the current one highlighted: what a tap does is obvious
            let other = languageShort == "VI" ? "EN" : "VI"
            let a = NSMutableAttributedString(string: languageShort, attributes: [.foregroundColor: brand, .font: UIFont.systemFont(ofSize: 15, weight: .bold)])
            a.append(NSAttributedString(string: "  |  ", attributes: [.foregroundColor: UIColor.tertiaryLabel, .font: UIFont.systemFont(ofSize: 13)]))
            a.append(NSAttributedString(string: other, attributes: [.foregroundColor: UIColor.secondaryLabel, .font: UIFont.systemFont(ofSize: 15, weight: .medium)]))
            v.label.attributedText = a
        case 3:   // the language and a swap sign
            let a = NSMutableAttributedString(string: languageShort + " ", attributes: [.foregroundColor: brand, .font: UIFont.systemFont(ofSize: 15, weight: .bold)])
            let att = NSTextAttachment(image: UIImage(systemName: "arrow.left.arrow.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))!.withTintColor(brand))
            a.append(NSAttributedString(attachment: att))
            v.label.attributedText = a
        default:  // a small pill
            v.label.attributedText = NSAttributedString(string: languageShort, attributes: [.foregroundColor: brand, .font: UIFont.systemFont(ofSize: 15, weight: .bold)])
        }
    }

    /// The Paste key's colour while there is text to paste.
    static let pasteTint: UIColor = .systemOrange
    /// A pressed key keeps its colour at half the opacity (Hieu: not a white flash on blue shift or red delete).
    static func pressed(_ c: UIColor) -> UIColor { c.withAlphaComponent(c.cgColor.alpha * 0.5) }
    /// The pasteboard has text: the Paste key is tinted (set by the controller).
    var pasteReady = false { didSet { if pasteReady != oldValue { refreshColors() } } }

    private func refreshColors() {
        bar.dark = dark
        mark.dark = dark
        let fg: UIColor = dark ? .white : .black
        // the system keys over the keyboard's glass, measured: light (253,255,255) on (217,221,233) ≈ 95% white,
        // dark (61,61,67) on (23,24,31) ≈ 16.5% white (Tony: ours were too transparent)
        var key: UIColor = dark ? UIColor(white: 1, alpha: 0.165) : UIColor(red: 0.992, green: 1, blue: 1, alpha: 0.99)
        if KeyCap.glassOn {   // glass keys: a light white tint so the glass shows through (more hides it)
            key = UIColor(white: 1, alpha: dark ? 0.12 : 0.2)
        }
        let brand = dark ? UIColor(red: 0.62, green: 0.60, blue: 1, alpha: 1) : UIColor(red: 0.31, green: 0.27, blue: 0.90, alpha: 1)
        for (def, v) in keys {
            var bg = key, tint = fg
            if def.kind == .shift { bg = .systemBlue; tint = .white }   // always blue, like a blue Return (Hieu)
            if def.kind == .backspace { bg = .systemRed; tint = .white }   // always red (Hieu)
            if def.kind == .paste && pasteReady { bg = Self.pasteTint; tint = .white }   // something to paste (Hieu)
            if def.kind == .returnKey && returnIsBlue { bg = .systemBlue; tint = .white }
            if def.kind == .returnKey && returnIsDone { bg = .systemGreen; tint = .white }
            if def.kind == .language && langTop && Self.markOn {   // the corner element draws it (LangMark.swift), the key stays a tap area
                v.normalColor = .clear; v.pressedColor = .clear
                v.fill = .clear
                continue
            }
            if def.kind == .language {   // Vietnamese: indigo with a white VI; English: the plain key, indigo EN (Hieu)
                if languageShort == "VI" {
                    bg = dark ? UIColor(red: 0.42, green: 0.40, blue: 1, alpha: 1) : UIColor(red: 0.31, green: 0.27, blue: 0.90, alpha: 1)
                    tint = .white
                } else { tint = brand }
            }
            if cursorMode { bg = dark ? UIColor(white: 0.32, alpha: 1) : UIColor(white: 0.93, alpha: 1) }
            v.normalColor = bg
            v.pressedColor = Self.pressed(bg)
            if v !== touchKey { v.fill = bg }
            if v.label.textColor != tint { v.label.textColor = tint; v.icon.tintColor = tint }
        }
        stick.keyColor = cursorMode ? (dark ? UIColor(white: 0.32, alpha: 1) : UIColor(white: 0.93, alpha: 1)) : key
        stick.dark = dark
        popup.dark = dark
        alternates.dark = dark
    }

    // MARK: touches

    func capForTests(at p: CGPoint) -> KeyCap? { cap(at: p) }
    private func cap(at p: CGPoint) -> KeyCap? {
        // the keys' level frames: a tilted key's view frame is its bounding box, wider than the key
        for (d, v) in keys where !v.isHidden && d.frame.insetBy(dx: -3, dy: -5.5).contains(p) { return v }
        // the strip is not a key: a tap on it must never type the letter below
        if !bar.isHidden, p.y < bar.frame.maxY { return nil }
        var best: KeyCap?; var bestD = CGFloat.greatestFiniteMagnitude
        for (d, v) in keys where !v.isHidden {
            let f = d.frame.insetBy(dx: -3, dy: -5.5)
            let dx = max(f.minX - p.x, 0, p.x - f.maxX), dy = max(f.minY - p.y, 0, p.y - f.maxY)
            let d = dx * dx + dy * dy
            if d < bestD { bestD = d; best = v }
        }
        return bestD < 44 * 44 ? best : nil   // edges and gaps belong to the nearest key, like the system keyboard
    }
    private func kind(of cap: KeyCap) -> KeyKind? { keys.first { $0.view === cap }?.def.kind }
    private func levelFrame(of cap: KeyCap) -> CGRect { keys.first { $0.view === cap }?.def.frame ?? cap.frame }

    private var lastHaptic: CFTimeInterval = 0
    /// One vibration per key press at most (overlapping touches in fast typing must not double up).
    private func tick() {
        let t = CACurrentMediaTime()
        guard t - lastHaptic > 0.04 else { return }
        lastHaptic = t
        Diag.haptics += 1
        feedback.tick()
    }

    /// `landed`: when the finger came down. A touch that reaches us late (the keyboard was busy, or iOS held back a
    /// touch at the screen's edge) still vibrates, unless a key already vibrated since that finger landed: then it
    /// is part of a backlog, which would buzz two or three times in a row.
    func press(_ c: KeyCap, landed: CFTimeInterval) {
        c.fill = c.pressedColor
        if Self.markOn && langTop, keys.first(where: { $0.view === c })?.def.kind == .language { mark.pressed() }
        touchFeedback(landed: landed)
    }
    private func touchFeedback(landed: CFTimeInterval) {
        if CACurrentMediaTime() - landed > 0.05 {
            Diag.late += 1
            if lastHaptic > landed { return }
        }
        if haptics { tick() } else { lastHaptic = CACurrentMediaTime(); UIDevice.current.playInputClick() }
    }
    private func release(_ c: KeyCap) { c.fill = c.normalColor }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            let p = t.location(in: self)
            Diag.touches += 1
            Diag.touchStart = CACurrentMediaTime()
            Diag.delayMs = max(Diag.delayMs, (Diag.touchStart - t.timestamp) * 1000)
            // a new touch while another is down: the earlier key is typed now (fast two-thumb typing). First, as it
            // may change the layer (a symbol after a slide off 123 goes back to ABC): the new touch is on those keys
            if let prev = touch, let pk = touchKey { finish(prev, on: pk) }
            guard var c = cap(at: p), var k = kind(of: c), k != .globe else { continue }
            // fat-finger: a touch near a letter's border goes to the letter most likely next in this word
            // only on a letter key: the email/web . @ / .com keys on this page are never swapped for a letter (Tony: . gave n)
            if case .char(let ch) = k, ch.count == 1, ch.first?.isLetter == true, layer_ == .letters, let ctx = wordContext?(), !letterRects.isEmpty {
                let picked = ctx.prefix.lowercased().withCString { VKPickLetter(Float(p.x), Float(p.y), $0, ctx.vietnamese ? 1 : 0, letterRects, Int32(letterRects.count)) }
                if picked != 0, let pc = letterCaps[Character(UnicodeScalar(UInt8(bitPattern: picked)))], let pk = kind(of: pc) { c = pc; k = pk }
            }
            touch = t; touchKey = c; touchStart = p; slideFromLayer = false
            if isOnStick(p) {   // on the stick: no key is pressed; a quick tap still types the nearest one (finish)
                beginStick(at: p, time: t.timestamp)
                touchFeedback(landed: t.timestamp)
                continue
            }
            press(c, landed: t.timestamp)
            switch k {
            case .char:
                if traitCollection.horizontalSizeClass == .compact && layer_ != .numpad { popup.show(over: c, in: self) }
                startHold(after: 0.45) { [weak self] in self?.showAlternates(for: c) }
            case .backspace:
                delegate?.keyboard(self, didTap: .backspace)
                repeatCount = 0
                startHold(after: 0.45) { [weak self] in self?.startRepeat() }
            case .space:
                startHold(after: 0.4) { [weak self] in self?.enterCursorMode(at: p.x) }
            case .shift:
                delegate?.keyboard(self, didTap: .shift)
            case .layer:
                // the system keyboard switches on touch-down and lets you slide onto a symbol
                delegate?.keyboard(self, didTap: k)
                slideFromLayer = true
                if let nc = cap(at: p) { touchKey = nc; nc.fill = nc.pressedColor }
            default: break
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touch, touches.contains(t), let current = touchKey else { return }
        let p = t.location(in: self)
        if onStick { pushStick(to: p); return }
        if cursorMode {
            let step = 9 * bounds.width / 402
            let n = Int((p.x - cursorAnchor) / step)
            if n != 0 { delegate?.keyboard(self, moveCursorBy: n); cursorAnchor += CGFloat(n) * step }
            return
        }
        if !alternates.isHidden { alternates.select(at: t.location(in: alternates)); return }
        guard let k = kind(of: current), k != .backspace, k != .shift else { return }
        // a tap wobbles: keep the key it started on unless the finger really slid onto another one
        guard slideFromLayer || hypot(p.x - touchStart.x, p.y - touchStart.y) > 14 else { return }
        guard let c = cap(at: p), c !== current, levelFrame(of: c).insetBy(dx: 2, dy: 2).contains(p),
              let nk = kind(of: c), nk != .globe, nk != .backspace, nk != .shift else { return }
        release(current)
        touchKey = c
        c.fill = c.pressedColor
        holdTimer?.invalidate()
        if case .char = nk, traitCollection.horizontalSizeClass == .compact { popup.show(over: c, in: self) } else { popup.isHidden = true }
        if case .char = nk { startHold(after: 0.45) { [weak self] in self?.showAlternates(for: c) } }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches where t === touch {
            if let c = touchKey { finish(t, on: c) }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches where t === touch {
            if let c = touchKey { release(c) }
            reset()
        }
    }

    /// The touch that owns a key ended (or a newer touch began): type that key.
    private func finish(_ t: UITouch, on c: KeyCap) {
        Diag.touchUp = CACurrentMediaTime()
        holdTimer?.invalidate(); holdTimer = nil
        release(c)
        popup.isHidden = true
        let wasSlide = slideFromLayer
        let stickTap = onStick ? endStick(time: t.timestamp) : true
        if cursorMode {
            cursorMode = false
            refreshLabels()
            delegate?.keyboardCursorModeEnded(self)
        } else if !stickTap {
            // the stick was pushed, or a finger rested on it: no key
        } else if !alternates.isHidden {
            if let s = alternates.selected { delegate?.keyboard(self, insertAlternate: s) }
            alternates.isHidden = true
        } else if let k = kind(of: c) {
            switch k {
            case .backspace, .shift, .layer: break   // handled on touch-down
            default:
                lastTapPoint = touchStart
                delegate?.keyboard(self, didTap: k)
                if wasSlide, case .char = k { delegate?.keyboard(self, didTap: .layer(.letters)) }
            }
        }
        release(c)   // again: the tap may have changed its colour (VI ⇄ EN tints the pill), skipped while it was down
        reset()
    }

    /// A fresh start when the keyboard appears: no key held.
    func resetTouches() {
        if let c = touchKey { release(c) }
        reset()
    }

    private func reset() {
        holdTimer?.invalidate(); holdTimer = nil
        touch = nil; touchKey = nil; slideFromLayer = false
        popup.isHidden = true
        alternates.isHidden = true
        if cursorMode { cursorMode = false; refreshLabels(); delegate?.keyboardCursorModeEnded(self) }
        if onStick { _ = endStick(time: stickDown) }
    }

    private func startHold(after s: TimeInterval, _ f: @escaping () -> Void) {
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: s, repeats: false) { _ in f() }
    }

    private func startRepeat() {
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.09, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.repeatCount += 1
            self.delegate?.keyboardBackspaceRepeat(self, count: self.repeatCount)
        }
    }

    private func enterCursorMode(at x: CGFloat) {
        cursorMode = true
        cursorAnchor = touch?.location(in: self).x ?? x
        popup.isHidden = true
        if haptics { tick() }
        refreshLabels()
    }

    // MARK: the joystick (split wave)

    /// A finger came down on the stick.
    func beginStick(at p: CGPoint, time: TimeInterval) {
        onStick = true; stickPushed = false
        stickStart = p; stickPush = 0; stickVertical = false; stickOwed = 0; stickDown = time
        stick.pressed = true
    }

    /// The finger on the stick is now at p. Past the dead zone, the cursor moves at once (a flick is one character, or
    /// one line up or down), then keeps moving while the stick is held there (stickTick).
    func pushStick(to p: CGPoint) {
        guard onStick else { return }
        let dx = p.x - stickStart.x, dy = p.y - stickStart.y
        let was = stickPush, wasVertical = stickVertical, wasOut = abs(was) > Self.stickDead
        // the way it is pushed more. Once pushed one way it stays that way until the other is clearly more: a thumb
        // never pushes dead straight, and a wobble must not turn characters into lines
        if !wasOut { stickVertical = abs(dy) > abs(dx) }
        else if abs(wasVertical ? dx : dy) > 1.5 * abs(wasVertical ? dy : dx) { stickVertical.toggle() }
        stickPush = stickVertical ? dy : dx
        stick.lean = stickVertical ? CGPoint(x: 0, y: dy) : CGPoint(x: dx, y: 0)
        guard abs(stickPush) > Self.stickDead else { stickTimer?.invalidate(); stickTimer = nil; return }
        if !wasOut || wasVertical != stickVertical || (was > 0) != (stickPush > 0) {   // just pushed, or pushed another way
            stickOwed = 0
            moveByStick(1)
        }
        if stickTimer == nil {
            var last = CACurrentMediaTime()
            stickTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                let now = CACurrentMediaTime()
                self?.stickTick(dt: now - last); last = now
            }
        }
    }

    /// Time went by with the stick held: the cursor moves at the push's speed.
    func stickTick(dt: TimeInterval) {
        guard onStick, abs(stickPush) > Self.stickDead else { return }
        stickOwed += Self.stickSpeed(push: stickPush, vertical: stickVertical) * CGFloat(min(dt, 0.1))   // a stalled keyboard doesn't jump ahead
        let n = Int(stickOwed)
        guard n > 0 else { return }
        stickOwed -= CGFloat(n)
        moveByStick(n)
    }

    private func moveByStick(_ n: Int) {
        stickPushed = true
        // a line at a time: where the next one is depends on where this one put the cursor
        if stickVertical { delegate?.keyboard(self, moveCursorByLine: stickPush > 0) }
        else { delegate?.keyboard(self, moveCursorBy: stickPush > 0 ? n : -n) }
        if haptics { tick() }
    }

    /// The finger left the stick, which springs back. True = a quick tap that never pushed it: the tap missed a key,
    /// and types the nearest one like a tap in any gap between keys. A push moved the cursor, and a finger that rested
    /// there types nothing.
    func endStick(time: TimeInterval) -> Bool {
        guard onStick else { return false }
        let tap = !stickPushed && time - stickDown < Self.stickTapTime
        onStick = false
        stickTimer?.invalidate(); stickTimer = nil
        stickPush = 0
        stick.pressed = false
        stick.springBack()
        if stickPushed { stickPushed = false; delegate?.keyboardCursorModeEnded(self) }
        return tap
    }

    // MARK: long-press alternates

    static let alternateTable: [String: [String]] = [
        "a": ["a", "ă", "â", "á", "à", "ả", "ã", "ạ"], "e": ["e", "ê", "é", "è", "ẻ", "ẽ", "ẹ"],
        "o": ["o", "ô", "ơ", "ó", "ò", "ỏ", "õ", "ọ"], "u": ["u", "ư", "ú", "ù", "ủ", "ũ", "ụ"],
        "i": ["i", "í", "ì", "ỉ", "ĩ", "ị"], "y": ["y", "ý", "ỳ", "ỷ", "ỹ", "ỵ"], "d": ["d", "đ"],
        ".": [".", "…"], "-": ["-", "–", "—", "•"], "'": ["'", "’", "‘", "`"], "\"": ["\"", "“", "”", "„", "«", "»"],
        "!": ["!", "¡"], "?": ["?", "¿"], "$": ["$", "₫", "€", "£", "¥", "₩", "¢"], "0": ["0", "°"], "&": ["&", "§"],
        "/": ["/", "\\"], "%": ["%", "‰"], ".com": [".com", ".vn", ".net", ".org", ".edu", ".io"],
    ]

    private func showAlternates(for c: KeyCap) {
        guard let k = kind(of: c), case .char(let ch) = k, let list = Self.alternateTable[ch] else { return }
        let upper = shift != .off && layer_ == .letters
        popup.isHidden = true
        alternates.show(list.map { upper ? $0.uppercased() : $0 }, over: c, in: self)
        if haptics { tick() }
    }
}

/// One key.
final class KeyCap: UIView {
    let label = UILabel()
    let icon = UIImageView()
    var normalColor: UIColor = .white
    var pressedColor: UIColor = .lightGray
    /// Every key is a piece of Liquid Glass on iOS 26 and later (Hieu); before that, a solid key.
    static var glassOn: Bool { if #available(iOS 26.0, *) { return true } else { return false } }
    static let cornerRadius: CGFloat = 12   // Hieu; the system keyboard's are 8.5
    /// This key's corners, when not the usual ones (the split wave's joystick is round).
    var corner: CGFloat = KeyCap.cornerRadius {
        didSet { layer.cornerRadius = corner; glass?.layer.cornerRadius = corner; setNeedsLayout() }
    }
    /// The key's colour: the glass's tint, or the background without glass. Clear = no key drawn (a tap area only).
    var fill: UIColor = .white {
        didSet {
            guard fill != oldValue else { return }
            if let glass { tintGlass(glass) } else { backgroundColor = fill }
        }
    }
    private let glass: UIVisualEffectView?
    override init(frame: CGRect) {
        glass = Self.glassOn ? UIVisualEffectView() : nil
        super.init(frame: frame)
        layer.cornerRadius = Self.cornerRadius
        layer.cornerCurve = .continuous
        if let glass {
            glass.isUserInteractionEnabled = false   // the keyboard view takes every touch
            glass.layer.cornerRadius = Self.cornerRadius
            glass.layer.cornerCurve = .continuous
            glass.clipsToBounds = true
            addSubview(glass)
            tintGlass(glass)
        } else {
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.10   // light: the keys are translucent
            layer.shadowRadius = 0
            layer.shadowOffset = CGSize(width: 0, height: 1)
            backgroundColor = fill
        }
        label.textAlignment = .center
        icon.contentMode = .center
        addSubview(label); addSubview(icon)
    }
    required init?(coder: NSCoder) { fatalError() }
    private func tintGlass(_ v: UIVisualEffectView) {
        guard #available(iOS 26.0, *) else { return }
        var a: CGFloat = 0
        fill.getWhite(nil, alpha: &a)
        v.isHidden = a == 0
        guard a > 0 else { return }
        let e = UIGlassEffect(style: .regular)
        e.tintColor = fill
        v.effect = e
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        glass?.frame = bounds
        label.frame = bounds.insetBy(dx: 2, dy: 0).offsetBy(dx: 0, dy: -1)
        icon.frame = bounds
        // an explicit shadow path: without it every key's shadow is rendered offscreen on each frame
        if glass == nil { layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath }
    }
}

/// The joystick between the two halves of the split wave layout, seen from above: a socket, and on it the stick's ball
/// top, a round key that leans the way it is pushed and springs back.
final class CursorStick: UIView {
    private let socket = UIView()
    private let ball = KeyCap()   // the keys' material: glass on iOS 26, a solid key before
    var keyColor: UIColor = .white { didSet { if keyColor != oldValue { restyle() } } }
    var dark = false { didSet { if dark != oldValue { restyle() } } }
    var pressed = false { didSet { if pressed != oldValue { restyle() } } }
    /// How far the stick is pushed, in points of the finger's travel, right and down = +. The ball leans a little: it
    /// stays on its socket, between the keys around it.
    var lean = CGPoint.zero { didSet { place() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false   // the keyboard view takes every touch
        addSubview(socket)
        addSubview(ball)
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func restyle() {
        socket.backgroundColor = UIColor.black.withAlphaComponent(dark ? 0.35 : 0.13)
        ball.normalColor = keyColor
        ball.pressedColor = KeyboardView.pressed(keyColor)
        ball.fill = pressed ? ball.pressedColor : keyColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        socket.frame = bounds
        socket.layer.cornerRadius = bounds.width / 2
        let d = (bounds.width * 0.68).rounded()
        ball.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        ball.corner = d / 2
        place()
    }

    private func place() {
        let full = KeyboardView.stickDead + 36   // KeyboardView.stickSpeed's full push
        let reach = (bounds.width - ball.bounds.width) / 2   // to the socket's rim
        ball.center = CGPoint(x: bounds.midX + reach * min(max(lean.x / full, -1), 1), y: bounds.midY + reach * min(max(lean.y / full, -1), 1))
    }

    /// Let go: back to the middle with a small bounce.
    func springBack() {
        guard lean != .zero else { return }
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.5, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
            self.lean = .zero
        }
    }
}

/// The balloon shown above a pressed letter: the key itself grows upward into a wider bubble.
final class KeyPopup: UIView {
    let label = UILabel()
    private let shape = CAShapeLayer()
    var dark = false { didSet { shape.fillColor = (dark ? UIColor(white: 0.42, alpha: 1) : .white).cgColor; label.textColor = dark ? .white : .black } }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.addSublayer(shape)
        shape.fillColor = UIColor.white.cgColor
        shape.shadowColor = UIColor.black.cgColor
        shape.shadowOpacity = 0.28
        shape.shadowRadius = 3
        shape.shadowOffset = CGSize(width: 0, height: 1)
        label.font = .systemFont(ofSize: 38, weight: .regular)
        label.textAlignment = .center
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(over key: KeyCap, in parent: UIView) {
        label.text = key.label.text
        transform = .identity
        // the key's level frame (center and bounds ignore a split-wave tilt); the balloon is tilted with it at the end
        let k = CGRect(x: key.center.x - key.bounds.width / 2, y: key.center.y - key.bounds.height / 2, width: key.bounds.width, height: key.bounds.height)
        let extra: CGFloat = 13, bubbleH: CGFloat = 54
        var bubble = CGRect(x: k.minX - extra, y: k.minY - bubbleH + 6, width: k.width + 2 * extra, height: bubbleH)
        // keep the bubble on screen at the left and right edges
        if bubble.minX < 1 { bubble.origin.x = 1 }
        if bubble.maxX > parent.bounds.width - 1 { bubble.origin.x = parent.bounds.width - 1 - bubble.width }
        if bubble.minY < 0 {
            // no room above (top row, no strip on top): a widened key that grows to the top edge
            // instead of a balloon whose neck would fold back over the key
            let r = CGRect(x: bubble.minX, y: 0, width: bubble.width, height: k.maxY)
            frame = r
            let path = UIBezierPath(roundedRect: CGRect(origin: .zero, size: r.size), cornerRadius: 10)
            shape.path = path.cgPath
            shape.shadowPath = path.cgPath
            label.font = .systemFont(ofSize: 30, weight: .regular)
            label.frame = CGRect(x: 0, y: 2, width: r.width, height: r.height * 0.7)
            tilt(like: key)
            isHidden = false
            parent.bringSubviewToFront(self)
            return
        }
        label.font = .systemFont(ofSize: 38, weight: .regular)
        let all = bubble.union(k)
        frame = all
        let b = bubble.offsetBy(dx: -all.minX, dy: -all.minY), kk = k.offsetBy(dx: -all.minX, dy: -all.minY)
        let path = UIBezierPath()
        let r: CGFloat = 10, rk = KeyCap.cornerRadius, neck = kk.minY + 4
        path.move(to: CGPoint(x: b.minX + r, y: b.minY))
        path.addLine(to: CGPoint(x: b.maxX - r, y: b.minY))
        path.addQuadCurve(to: CGPoint(x: b.maxX, y: b.minY + r), controlPoint: CGPoint(x: b.maxX, y: b.minY))
        path.addLine(to: CGPoint(x: b.maxX, y: b.maxY - 10))
        path.addCurve(to: CGPoint(x: kk.maxX, y: neck + 8), controlPoint1: CGPoint(x: b.maxX, y: b.maxY), controlPoint2: CGPoint(x: kk.maxX, y: neck))
        path.addLine(to: CGPoint(x: kk.maxX, y: kk.maxY - rk))
        path.addQuadCurve(to: CGPoint(x: kk.maxX - rk, y: kk.maxY), controlPoint: CGPoint(x: kk.maxX, y: kk.maxY))
        path.addLine(to: CGPoint(x: kk.minX + rk, y: kk.maxY))
        path.addQuadCurve(to: CGPoint(x: kk.minX, y: kk.maxY - rk), controlPoint: CGPoint(x: kk.minX, y: kk.maxY))
        path.addLine(to: CGPoint(x: kk.minX, y: neck + 8))
        path.addCurve(to: CGPoint(x: b.minX, y: b.maxY - 10), controlPoint1: CGPoint(x: kk.minX, y: neck), controlPoint2: CGPoint(x: b.minX, y: b.maxY))
        path.addLine(to: CGPoint(x: b.minX, y: b.minY + r))
        path.addQuadCurve(to: CGPoint(x: b.minX + r, y: b.minY), controlPoint: CGPoint(x: b.minX, y: b.minY))
        path.close()
        shape.path = path.cgPath
        shape.shadowPath = path.cgPath
        label.frame = CGRect(x: b.minX, y: b.minY + 2, width: b.width, height: b.height - 8)
        tilt(like: key)
        isHidden = false
        parent.bringSubviewToFront(self)
    }

    /// A tilted key (split wave): the balloon turns with it, about the key's centre.
    private func tilt(like key: KeyCap) {
        guard !key.transform.isIdentity else { return }
        let d = CGPoint(x: key.center.x - center.x, y: key.center.y - center.y)
        transform = CGAffineTransform(translationX: d.x, y: d.y)
            .rotated(by: atan2(key.transform.b, key.transform.a)).translatedBy(x: -d.x, y: -d.y)
    }
}

/// The strip of alternates shown when a key is held; the finger slides to pick one.
final class AlternatesView: UIView {
    private var labels: [UILabel] = []
    private(set) var selected: String?
    private let highlight = UIView()
    var dark = false { didSet { backgroundColor = dark ? UIColor(white: 0.42, alpha: 1) : .white; labels.forEach { $0.textColor = dark ? .white : .black } } }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .white
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.28
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 1)
        highlight.backgroundColor = .systemBlue
        highlight.layer.cornerRadius = 7
        addSubview(highlight)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ items: [String], over key: KeyCap, in parent: UIView) {
        labels.forEach { $0.removeFromSuperview() }
        labels = items.map { s in
            let l = UILabel(); l.text = s; l.font = .systemFont(ofSize: 24); l.textAlignment = .center
            l.textColor = dark ? .white : .black; addSubview(l); return l
        }
        let w: CGFloat = 34, h: CGFloat = 46
        let total = CGFloat(items.count) * w + 8
        var x = key.frame.minX - 4
        if x + total > parent.bounds.width - 2 { x = parent.bounds.width - 2 - total }
        x = max(2, x)
        frame = CGRect(x: x, y: max(0, key.frame.minY - h - 6), width: total, height: h)
        for (i, l) in labels.enumerated() { l.frame = CGRect(x: 4 + CGFloat(i) * w, y: 0, width: w, height: h) }
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 10).cgPath
        selectIndex(0)
        isHidden = false
        parent.bringSubviewToFront(self)
    }

    func select(at p: CGPoint) {
        guard !labels.isEmpty else { return }
        let i = min(max(Int((p.x - 4) / 34), 0), labels.count - 1)
        selectIndex(i)
    }

    private func selectIndex(_ i: Int) {
        selected = labels[i].text
        highlight.frame = labels[i].frame.insetBy(dx: 1, dy: 5)
        for (j, l) in labels.enumerated() { l.textColor = j == i ? .white : (dark ? .white : .black) }
    }
}

/// One cell of the suggestion strip.
struct Suggestion: Equatable {
    enum Kind: Equatable { case word, next }
    var text: String
    var quoted = false        // the word as typed, when something else is offered
    var highlighted = false   // what the space bar will put in (auto-correct)
    var kind: Kind = .word    // a word being typed, or the next word
}

/// The strip above the keys: up to three words, like the system keyboard's.
final class SuggestionBar: UIView {
    var onPick: ((Int) -> Void)?
    var onBrand: (() -> Void)?
    var dark = false { didSet { if dark != oldValue { restyle() } } }
    private var cells: [UIButton] = []
    private var lines: [UIView] = []
    private var items: [Suggestion] = []
    /// The brand on the right of an empty strip (Tony): the icon and the wordmark, as in the Mac emoji panel.
    private let mark = UIView()
    var showsBrand = true { didSet { if showsBrand != oldValue { restyle() } } }
    private let markIcon = UILabel()
    private let markText = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        markIcon.text = "Vi"
        markIcon.font = .systemFont(ofSize: 10, weight: .bold)
        markIcon.textColor = .white
        markIcon.textAlignment = .center
        markIcon.layer.cornerRadius = 5
        markIcon.layer.cornerCurve = .continuous
        markIcon.layer.masksToBounds = true
        mark.addSubview(markIcon); mark.addSubview(markText)
        mark.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapBrand)))   // opens the Vikey app (Tony)
        mark.isAccessibilityElement = true
        mark.accessibilityLabel = "Vikey"
        mark.accessibilityTraits = .button
        addSubview(mark)
        for i in 0..<3 {
            let b = UIButton(type: .custom)
            b.tag = i
            b.titleLabel?.font = .systemFont(ofSize: 17)
            b.titleLabel?.lineBreakMode = .byTruncatingMiddle
            b.layer.cornerRadius = 8
            b.layer.cornerCurve = .continuous
            b.addTarget(self, action: #selector(tap(_:)), for: .touchUpInside)
            addSubview(b); cells.append(b)
        }
        for _ in 0..<2 { let l = UIView(); addSubview(l); lines.append(l) }
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func tapBrand() { onBrand?() }

    @objc private func tap(_ b: UIButton) { if b.tag < items.count { onPick?(b.tag) } }

    func show(_ s: [Suggestion]) { items = s; restyle(); setNeedsLayout() }

    private func restyle() {
        let fg: UIColor = dark ? .white : .black
        let indigo: UIColor = dark ? UIColor(red: 0.549, green: 0.529, blue: 1, alpha: 1) : UIColor(red: 0.310, green: 0.275, blue: 0.898, alpha: 1)
        markIcon.backgroundColor = UIColor(red: 0.310, green: 0.275, blue: 0.898, alpha: 1)   // the app icon's indigo in both modes
        let word = NSMutableAttributedString(string: "Vi", attributes: [.font: UIFont.systemFont(ofSize: 15, weight: .bold), .foregroundColor: fg])
        word.append(NSAttributedString(string: "key", attributes: [.font: UIFont.systemFont(ofSize: 15, weight: .bold), .foregroundColor: indigo]))
        markText.attributedText = word
        mark.isHidden = !items.isEmpty || !showsBrand   // only on an empty strip
        for (i, b) in cells.enumerated() {
            let it = i < items.count ? items[i] : nil
            let title: String? = it.map { $0.quoted ? "\u{201C}\($0.text)\u{201D}" : $0.text }
            b.setTitle(title, for: .normal)
            b.setTitleColor(fg, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 17, weight: .regular)
            b.backgroundColor = it?.highlighted == true ? (dark ? UIColor(white: 0.42, alpha: 1) : .white) : .clear
            b.isEnabled = it != nil
        }
        for (i, l) in lines.enumerated() {
            l.backgroundColor = fg.withAlphaComponent(0.18)
            // no line next to a highlighted cell, like the system strip
            l.isHidden = items.count < 2 || items.indices.contains(i) && items[i].highlighted || items.indices.contains(i + 1) && items[i + 1].highlighted
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        markText.sizeToFit()
        let iconSide: CGFloat = 18, gap: CGFloat = 6
        let mw = iconSide + gap + markText.bounds.width
        mark.frame = CGRect(x: bounds.width - 14 - mw, y: (bounds.height - iconSide) / 2, width: mw, height: iconSide)
        markIcon.frame = CGRect(x: 0, y: 0, width: iconSide, height: iconSide)
        markText.frame = CGRect(x: iconSide + gap, y: (iconSide - markText.bounds.height) / 2, width: markText.bounds.width, height: markText.bounds.height)
        let w = bounds.width / 3
        for (i, b) in cells.enumerated() { b.frame = CGRect(x: CGFloat(i) * w + 2, y: 2, width: w - 4, height: bounds.height - 4) }
        for (i, l) in lines.enumerated() { l.frame = CGRect(x: CGFloat(i + 1) * w - 0.5, y: bounds.height * 0.28, width: 1, height: bounds.height * 0.44) }
    }
}

extension KeyboardView {
    /// Opens the Vikey app (vikey://). A keyboard can't call UIApplication.shared, so this walks the responder chain
    /// to the host's UIApplication and calls open(_:options:completionHandler:) on it by selector.
    func openVikeyApp() {
        guard let url = URL(string: "vikey://") else { return }
        let sel = NSSelectorFromString("openURL:options:completionHandler:")
        var r: UIResponder? = self
        while let next = r {
            if next is UIApplication, next.responds(to: sel), let imp = next.method(for: sel) {
                typealias Open = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                unsafeBitCast(imp, to: Open.self)(next, sel, url as NSURL, NSDictionary(), nil)
                return
            }
            r = next.next
        }
    }
}
