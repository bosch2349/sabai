import Foundation

/// What is on the page now, read by Sabai's own script. The words are only compared with the patterns in CancelWords; no AI reads them.
struct CancelPage: Equatable, Decodable {
    struct Item: Equatable, Decodable { let index: Int; let text: String; let href: String
        var leads: Bool { !href.isEmpty && !href.hasPrefix("#") && !href.lowercased().hasPrefix("javascript:") }   // two links to one page are one button
    }
    struct Choice: Equatable, Decodable { let text: String; let on: Bool }
    var url = "", text = ""
    var items: [Item] = []      // visible, enabled buttons and links; only the open dialog's when there is one
    var choices: [Choice] = []  // answers to tick, with what is ticked now
    var signIn = false          // a password box or a security check is on the page
    var typing = false          // the user is in a text box
    var asks = false            // a box or an answer waits for the user
    var dialog = ""             // the words of the open dialog, "" when there is none
    var hidden = ""             // words in the page that nobody can see
    var shown: String?          // words that are in sight; nil in tests without a web page
    var frames: [String] = []   // addresses of visible frames, which Sabai cannot read
    var cut = false             // there was more text than Sabai reads
    var lang = ""

    var host: String { URL(string: url)?.host?.lowercased() ?? "" }
    /// The page without its digits: a countdown does not make it a new page.
    var still: CancelPage {
        var page = self
        page.text = Self.noDigits(text); page.dialog = Self.noDigits(dialog); page.hidden = Self.noDigits(hidden); page.shown = shown.map(Self.noDigits)
        return page
    }
    /// What a Yes is for: every digit counts, except those of a running clock.
    var unclocked: CancelPage {
        func calm(_ text: String) -> String { text.replacingOccurrences(of: #"\d+(:\d\d)+"#, with: "0", options: .regularExpression) }
        var page = self
        page.text = calm(text); page.dialog = calm(dialog); page.hidden = calm(hidden); page.shown = shown.map(calm)
        return page
    }
    static func noDigits(_ text: String) -> String { text.replacingOccurrences(of: #"\d+"#, with: "0", options: .regularExpression) }
    var path: String { URL(string: url)?.path ?? "" }
}

/// What the user says Yes to: this button on this page, with these words. Anything else on the page makes it a new question.
public struct CancelAsk: Equatable {
    public let say: String
    public let facts: [String]   // the page's own words about prices and dates
    let item: CancelPage.Item, page: CancelPage

    init(_ item: CancelPage.Item, on page: CancelPage, name: String) {
        self.item = item; self.page = page.unclocked
        say = "Shall I press \"\(item.text)\"? This may end \(name) right away."
        var seen: Set<String> = []
        let lines = CancelPlan.sentences([page.dialog, page.shown ?? page.text].joined(separator: "\n")).filter { seen.insert($0).inserted }
        let ends = lines.filter(Self.tellsWhen), costs = lines.filter { !Self.tellsWhen($0) && (CancelPlan.isRenewal($0) || $0.matches(Self.money, .caseInsensitive)) }
        facts = (ends + costs).prefix(4).map { "The page says: \(WatchText.clean($0, max: 160))" } + (ends.count + costs.count > 4 ? ["There are more prices or dates on the page. Please look at it first."] : [])
    }

    public static func == (a: Self, b: Self) -> Bool { a.item == b.item && a.page == b.page }   // the facts come from the page

    private static let money = CancelPlan.price + #"|\d\s?(usd|eur|gbp|chf|inr|jpy|krw|cny|dollars?|euros?|pounds?)\b"#
    private static func tellsWhen(_ line: String) -> Bool { CancelPlan.isEnding(line) || CancelPlan.isUnderstood(line) && line.matches(#"\d"#) && !line.matches(#"^(step )?\d+( (of|/) \d+)?$"#, .caseInsensitive) }
}

/// The next step towards a cancelled subscription. The user's request covers the cancel buttons on this one site and nothing else:
/// not deleting an account, paying, changing the plan or taking an offer.
/// Up to the first cancel button a page may say anything but a warning. After it, Sabai presses only when it knows every new sentence; otherwise the user decides.
struct CancelPlan {
    enum Move: Equatable {
        case press(CancelPage.Item)
        case signIn
        case needsUser(String)
        case done(String)   // the page's own words
    }

    static let several = "There is more than one subscription here. Press cancel on the right one and Sabai goes on."
    static let fee = "This page mentions a cost, so Sabai stopped. Press the button yourself if you accept it."
    static let deletes = "This page says something will be deleted or closed, so Sabai stopped. Press the button yourself if that is fine."
    static let unsure = "Sabai does not know this page. Read it and press the right button yourself. Sabai goes on after that."
    static let maybe = "This page says something is cancelled, but a step may be left. Read it to be sure."
    static let already = "This may be cancelled already. Read the page to be sure."
    static let unconfirmed = "Sabai pressed the last button, but this page does not say that it is cancelled. Check the page."
    static let answer = "Finish your answer. Sabai goes on after that."
    static let covered = "Something covers the button. Close it and Sabai goes on."
    static func elsewhere(_ host: String, not site: String) -> String { "This page is on \(host), not \(site). Sign in only if you trust it. Sabai does nothing here." }
    static let lost = "Sabai can't find the next step. Answer the question or open the subscription page, and Sabai goes on from there."
    static func nowhere(_ pages: Int, _ site: String) -> String {
        let looked = pages == 0 ? "I found no cancel button on \(site)." : "I looked at \(pages) more page\(pages == 1 ? "" : "s") on \(site) and found no cancel button."
        return looked + " I have not cancelled anything. Open the right page and I go on from there, or ask them by mail."
    }
    static func refused(_ site: String) -> String { "\(site) does not let me look around, so I stopped. I have not cancelled anything. Go on yourself on the page, or ask them by mail." }
    static let endsAlone = "This page shows an end date and no automatic renewal, so there may be nothing to cancel. Check your receipt to be sure."
    static let changing = "This page keeps changing or loading. Go on yourself; Sabai goes on when it stands still."
    static let patient: Set = [lost, endsAlone, unsure, maybe, already, unconfirmed]   // the page may still be loading
    static let maxPresses = 15, maxMenus = 10   // looking around leaves presses for the cancel buttons

    let site: String
    private let name: String   // "Cancel Netflix membership": the service's own name may stand in a button, but only on its own site
    private var pressed: Set<String> = []
    private var before: Set<String> = []     // everything on that first page: an old "has been cancelled" is no result
    private var known: Set<String> = []      // sentences on screen before the first cancel button was pressed
    private var standing: Set<String> = []   // cancel buttons that were already there
    private var labels: Set<String> = []     // every button that was already there
    private var ticked: Set<String> = []
    private var frames: Set<String> = []
    private var held: (why: String, path: String)?   // why Sabai did not press on the first page: the user presses there, whatever loads later
    private(set) var cancelling = false
    private var confirmed = false            // the last button was pressed: no cancel button after it is for this subscription
    private var answered = false

    init(start: URL, name: String = "") {
        site = Self.site(start.host ?? "")
        self.name = Self.owns(name, host: start.host ?? "") ? name : ""
    }

    mutating func next(_ page: CancelPage) -> Move {
        guard !site.isEmpty, !page.host.isEmpty else { return .signIn }
        guard Self.site(page.host) == site else { return .needsUser(Self.elsewhere(page.host, not: site)) }
        guard !page.signIn else { return .signIn }
        guard !page.typing else { return cancelling ? .needsUser(Self.answer) : .signIn }
        let cancels = cancelButtons(page)
        if cancelling { return after(page, cancels) }
        return cancels.isEmpty ? search(page) : first(cancels, page)
    }

    /// Every button that may be the last one. Only the ways between the questions need no Yes of their own, and only after a first one.
    func needsYes(_ item: CancelPage.Item, after yes: Bool) -> Bool {
        cancelling && !(yes && item.text.matches(Self.declines + #"|^(continue|next|계속|다음)$"#, .caseInsensitive))
    }

    /// The page's own "Are you sure?" box is answered once.
    mutating func answers(_ message: String) -> Bool {
        guard cancelling, !answered, Self.isCancelQuestion(message) else { return false }
        answered = true; confirmed = true
        return true
    }

    private func cancelButtons(_ page: CancelPage) -> [CancelPage.Item] {
        let aboutSubscription = cancelling || Self.namesSubscription((page.items.map(\.text) + [page.text]).joined(separator: "\n"))
        return page.items.filter {
            Self.isCancel($0.text, name: name) && aboutSubscription && (cancelling || Self.namesSubscription($0.text) || !Self.isBooking(page.text))
                && (!$0.text.matches(#"^구독\s*취소"#) || page.text.matches("결제|멤버십|요금"))   // also the label for unfollowing a channel
        }
    }

    // MARK: the first cancel button

    private mutating func first(_ cancels: [CancelPage.Item], _ page: CancelPage) -> Move {
        let lines = Self.sentences(page.text)
        before = Set(lines); known = Set(lines.filter { !Self.isWeighty($0) }); standing = Set(cancels.map(\.text)); labels = Set(page.items.map(\.text))
        ticked = Set(page.choices.filter(\.on).map(\.text)); frames = Set(page.frames); cancelling = true
        if let why = reasonToStop(cancels, page, spoken(lines + Self.sentences(page.dialog), page)) { held = (why, page.path); return .needsUser(why) }
        confirmed = Self.isLastStep(cancels[0].text)
        return press(cancels[0], page) ?? .needsUser(Self.lost)
    }

    private func reasonToStop(_ cancels: [CancelPage.Item], _ page: CancelPage, _ lines: [String]) -> String? {
        let lines = lines + page.choices.filter(\.on).map(\.text)
        if lines.contains(where: Self.warnsOfLoss) || page.choices.contains(where: { $0.on && Self.isDeletion($0.text) }) { return Self.deletes }
        if lines.contains(where: { Self.isFee($0) || Self.aboutLeaving($0) && Self.namesPrice($0) || Self.isExitCost($0) }) { return Self.fee }
        if areSeveral(cancels, page) || Self.showsSeveral(lines) { return Self.several }
        return page.cut || Self.isForeign(page.lang, lines) || page.choices.contains { $0.on && $0.text.matches(Self.deals, .caseInsensitive) } ? Self.unsure : nil
    }

    /// Two different cancel buttons, or one beside "Cancel Music plan".
    private func areSeveral(_ cancels: [CancelPage.Item], _ page: CancelPage) -> Bool {
        guard let first = cancels.first else { return false }
        return cancels.contains { $0.href != first.href || !$0.leads && $0.index != first.index }
            || page.items.contains { $0.text.matches(#"^(cancel|end|terminate) \S"#, .caseInsensitive) && !Self.isRefused($0.text) && !Self.isCancel($0.text, name: name) }
    }

    // MARK: every page after it

    /// First the result: only the page's own "has been cancelled", in sight, ends the run. Then the next button.
    private mutating func after(_ page: CancelPage, _ cancels: [CancelPage.Item]) -> Move {
        let all = Self.sentences(page.text).filter { !known.contains($0) }, fresh = all.filter { !before.contains($0) }
        if let said = fresh.first(where: { isConfirmation($0) && isInSight($0, page) }) {
            return isFinished(said, page, cancels, fresh) ? .done(WatchText.clean(said, max: 200)) : .needsUser(Self.maybe)
        }
        let unseen = Set(Self.sentences(page.hidden).map(Self.plain)).subtracting(Self.sentences(page.shown ?? "").map(Self.plain))
        if fresh.contains(where: { (isConfirmation($0) || Self.mentionsCancelled($0)) && !unseen.contains(Self.plain($0)) }) { return .needsUser(Self.maybe) }
        let new = spoken(all + Self.sentences(page.dialog), page)
        if let held {
            if held.path == page.path, page.dialog.isEmpty || !Self.sentences(page.dialog).contains(where: isQuestion) { return .needsUser(held.why) }
            if held.path != page.path { self.held = nil }
        }
        if let why = danger(new + page.choices.map(\.text), cancels) { return .needsUser(why) }
        let seen = new.filter { !unseen.contains(Self.plain($0)) }
        guard !seen.isEmpty else { return .needsUser(confirmed ? Self.unconfirmed : cancels.allSatisfy { standing.contains($0.text) } ? Self.lost : Self.unsure) }   // a new button without a word may have words Sabai cannot read
        guard !page.cut, frames.isSuperset(of: page.frames), !page.frames.contains("") else { return .needsUser(Self.unsure) }
        return step(page, cancels, seen) ?? .needsUser(confirmed ? Self.unconfirmed : Self.unsure)
    }

    /// Capitals and spaces can differ between what a page says and how it is drawn.
    private static func plain(_ line: String) -> String { line.lowercased().filter { !$0.isWhitespace } }
    private func isInSight(_ said: String, _ page: CancelPage) -> Bool {
        page.shown.map { Self.sentences($0).map(Self.plain).contains(Self.plain(said)) } ?? !Self.sentences(page.hidden).contains(said)
    }

    /// Nothing is left to press and nothing on the page speaks against it. Where the last button was not pressed by Sabai, or the words are only
    /// "Cancellation complete" (perhaps a step's name), everything else on the page must be known too.
    private func isFinished(_ said: String, _ page: CancelPage, _ cancels: [CancelPage.Item], _ lines: [String]) -> Bool {
        let clear = cancels.isEmpty && !page.items.contains { $0.text.matches(Self.stepsLeft, .caseInsensitive) }
            && !lines.contains { $0.matches(Self.speaksAgainst, .caseInsensitive) || Self.isReason($0) || isQuestion($0) || Self.isRenewal($0) || Self.isOffer($0) }
        guard clear, Self.isHeading(said) || !confirmed else { return clear }
        return spoken(lines, page).allSatisfy { isConfirmation($0) || isUnderstood($0) } && page.items.allSatisfy { labels.contains($0.text) || $0.text.matches(Self.leads, .caseInsensitive) }
    }

    private func danger(_ said: [String], _ cancels: [CancelPage.Item]) -> String? {
        if said.contains(where: Self.isDeletion) { return Self.deletes }
        return said.contains { Self.isFee($0) || Self.isCharge($0) || Self.isExitCost($0) || !cancels.isEmpty && Self.namesPrice($0) } ? Self.fee : nil
    }

    private mutating func step(_ page: CancelPage, _ cancels: [CancelPage.Item], _ said: [String]) -> Move? {
        let unknown = said.filter { !isUnderstood($0) }, chosen = page.choices.filter { $0.on && !ticked.contains($0.text) }.map(\.text)
        if !unknown.isEmpty { return unknown.allSatisfy(Self.isOffer) && chosen.isEmpty ? follow(page, Self.declines) : nil }
        if !cancels.isEmpty { return chosen.isEmpty ? confirm(page, cancels, said) : nil }
        if said.contains(where: Self.isEnding) { return .needsUser(Self.already) }
        let deal = page.items.contains { !labels.contains($0.text) && $0.text.matches(Self.deals, .caseInsensitive) }   // perhaps chosen already, and shown only by a colour
        return said.contains(where: Self.isReason) && !deal && chosen.allSatisfy(Self.isPlainReason) ? follow(page, Self.goesOn) : nil
    }

    /// The same button again needs the page's question; a new one such as "Confirm cancellation" says it itself.
    /// "Your subscription will end on January 3." may be the result already: there only a clear last step is pressed.
    private mutating func confirm(_ page: CancelPage, _ cancels: [CancelPage.Item], _ said: [String]) -> Move? {
        let asked = said.contains(where: isQuestion), new = cancels.filter { !standing.contains($0.text) }, best = new.isEmpty && asked ? cancels : new
        let ending = !asked && said.contains(where: Self.isEnding)
        guard !confirmed, let button = best.first, !ending || button.text.matches(#"^(yes|confirm|finish|complete)\b"#, .caseInsensitive) else { return ending ? .needsUser(Self.already) : nil }
        if areSeveral(best, page) { return .needsUser(Self.several) }
        guard let move = press(button, page) else { return nil }
        confirmed = !button.text.matches(#"^(continue|proceed)\b"#, .caseInsensitive)
        return move
    }

    /// "Cancel Shop?" and "Cancel Shop membership?" on Shop's own site.
    private func forms(_ line: String) -> [String] {
        guard !name.isEmpty else { return [line] }
        return [line] + [(name + " ", ""), (name, "your subscription")].map { line.replacingOccurrences(of: $0.0, with: $0.1, options: .caseInsensitive) }
    }
    private func isConfirmation(_ line: String) -> Bool { forms(line).contains(where: Self.isConfirmation) }
    private func isQuestion(_ line: String) -> Bool { forms(line).contains(where: Self.isQuestion) }
    private func isUnderstood(_ line: String) -> Bool { line.lowercased() == name.lowercased() || forms(line).contains(where: Self.isUnderstood) }

    // MARK: finding the page, pressing

    private mutating func search(_ page: CancelPage) -> Move {
        if page.items.contains(where: { $0.text.matches(Self.signInWords, .caseInsensitive) }) { return .signIn }
        let lines = Self.sentences(page.text)
        if lines.contains(where: { isConfirmation($0) || Self.mentionsCancelled($0) }) { return .needsUser(Self.already) }
        if page.items.contains(where: { Self.looksLikeCancel($0.text) }) { return .needsUser(Self.unsure) }
        for words in Self.menus where pressed.count < Self.maxMenus { if let move = follow(page, words, key: page.path) { return move } }
        return .needsUser(Self.endsByItself(lines) ? Self.endsAlone : Self.lost)
    }

    private mutating func follow(_ page: CancelPage, _ words: String, key: String? = nil) -> Move? {
        for item in page.items where item.text.matches(words, .caseInsensitive) && !Self.isRefused(item.text) {
            if let move = press(item, page, key: key) { return move }
        }
        return nil
    }

    /// Each button once for the same page: a press that changed nothing is not repeated.
    private mutating func press(_ item: CancelPage.Item, _ page: CancelPage, key: String? = nil) -> Move? {
        guard pressed.count < Self.maxPresses, pressed.insert(item.text + "\n" + (key ?? "\(page.url)\n\(page.choices)\n\(page.still.text)")).inserted else { return nil }
        return .press(item)
    }

    /// What the page says, without the words on its buttons and the answers to tick. A long or costly button is a statement too.
    private func spoken(_ lines: [String], _ page: CancelPage) -> [String] {
        let buttons = (page.items.map(\.text) + labels).filter { $0.split(separator: " ").count <= 6 && !Self.isFee($0) && !Self.isCharge($0) && !Self.namesPrice($0) && !Self.warnsOfLoss($0) }
        let quiet = Set((buttons + page.choices.map(\.text)).flatMap { [$0] + Self.sentences($0) }).sorted { $0.count > $1.count }
        return lines.filter { line in   // buttons side by side are one line of text
            !quiet.reduce(line) { $0.replacingOccurrences(of: $1, with: " ") }.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }
}
