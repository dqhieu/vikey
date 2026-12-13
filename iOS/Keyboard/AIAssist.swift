import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// AI in the keyboard: next-word ideas from Apple Intelligence on device, only on iPhones that have it.
enum AIAssist {
    #if DEBUG
    /// Tests stand in for the model (the simulator's Apple model may not be there).
    struct Stub {
        var next: (String) -> [String] = { _ in [] }
    }
    static var stub: Stub?
    #endif

    /// Whether Apple Intelligence can answer here (next words). Read from a cached value: asking the system can block
    /// for a while on a cold start (seen as a keyboard that took no taps after a notification opened an app), so the
    /// keyboard never asks on the main thread; `refresh()` asks off it when the keyboard appears.
    static var available: Bool {
        #if DEBUG
        if stub != nil { return true }
        #endif
        return cachedAvailable
    }
    private static var cachedAvailable = false

    /// Asks the system off the main thread. No prewarm: loading the Apple model at launch cost ~5 MB on top of a
    /// keyboard close to iOS's memory limit; the first answer is a little slower instead.
    static func refresh() {
        DispatchQueue.global(qos: .utility).async {
            var on = false
            #if canImport(FoundationModels)
            if #available(iOS 26.0, *) { on = SystemLanguageModel.default.isAvailable }
            #endif
            DispatchQueue.main.async { cachedAvailable = on }
        }
    }

    /// Up to 3 likely next words after `context` (the text before the cursor).
    static func nextWords(after context: String) async -> [String] {
        #if DEBUG
        if let stub { return stub.next(context) }
        #endif
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), available { return await Impl.nextWords(context) }
        #endif
        return []
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable struct AINextWords {
    @Guide(description: "The three single words the user is most likely to type next, most likely first. Never repeat the typed text.", .count(3))
    var words: [String]
}

@available(iOS 26.0, *)
private enum Impl {
    static let nextRules = """
    You are a phone keyboard's next-word predictor. Given the text typed so far, give the 3 words most likely to come next. \
    Text can be Vietnamese, English or both; continue in the language the sentence is in. Each item is a single word.
    """

    static func nextWords(_ context: String) async -> [String] {
        let s = LanguageModelSession(instructions: nextRules)
        guard let r = try? await s.respond(to: String(context.suffix(200)), generating: AINextWords.self, options: GenerationOptions(sampling: .greedy)) else { return [] }
        return r.content.words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && !$0.contains(" ") }
    }
}
#endif
