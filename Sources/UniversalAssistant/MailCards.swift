import AppKit
import AssistantCore
import SwiftUI

private let rowDate: DateFormatter = {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); f.dateStyle = .medium; f.timeStyle = .none; return f
}()

/// Numbers computed by code. All mail text is shown as plain text, never as Markdown or links.
struct MoneyCard: View {
    let overview: MoneyOverview
    var mail: MailViewModel?
    var checkAgain: (() -> Void)?
    var compact = false
    @AppStorage("mailsExpanded", store: AppDefaults.store) private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: paidLine).font(.title3.weight(.semibold))
            Text(verbatim: "Estimated \(overview.recurringCount) recurring subscription\(overview.recurringCount == 1 ? "" : "s")").font(.body)
            countsLine
            ForEach(Array(overview.trials.enumerated()), id: \.offset) { _, mail in
                Text(verbatim: "Free trial mail: \(mail.name), \(mail.subject) (received \(rowDate.string(from: mail.date)))")
                    .font(.callout).foregroundStyle(Color.sabaiAmber)
            }
            if !compact { DisclosureGroup(isExpanded: $expanded) { MailRows(items: overview.items, mail: mail).padding(.top, 8) } label: { Text("Mails behind these numbers (\(overview.items.count))") } }
            if overview.paidWithoutAmount > 0 { Text(verbatim: "\(overview.paidWithoutAmount) payment mail\(overview.paidWithoutAmount == 1 ? " has" : "s have") no amount I could read ($ and ₩ only).").font(.callout).foregroundStyle(Color.sabaiAmber) }
            if overview.skipped > 0 { Text(verbatim: "\(overview.skipped) mail\(overview.skipped == 1 ? " was" : "s were") too large to read and \(overview.skipped == 1 ? "is" : "are") not counted.").font(.callout).foregroundStyle(Color.sabaiAmber) }
            Text(verbatim: "Estimated from the amounts written in your mails, as of \(rowDate.string(from: overview.asOf)). Two mails for one payment count twice. Refunds are not deducted.")
                .font(.caption).foregroundStyle(.secondary)
            if let checkAgain { Button("Check again", action: checkAgain).buttonStyle(SabaiButtonStyle(prominent: false)) }
        }
        .card()
    }

    private var paidLine: String {
        if !overview.paidThisMonth.isEmpty { return overview.paidThisMonth.joined(separator: " and ") + " paid this month" }
        return overview.paidWithoutAmount > 0 ? "No amount I could read this month" : "No payments found this month"
    }

    private var countsLine: some View {
        Text(verbatim: "Found: \(overview.trials.count) trial ending, \(overview.priceChanges.count) price change, \(overview.refunds.count) refund")
            .font(.callout).foregroundStyle(.secondary)
    }
}

/// Who really sent it: a name alone can be anything. Long addresses are shortened in the middle.
struct AddressText: View {
    let address: String

    var body: some View {
        Text(verbatim: address.isEmpty ? "unknown address" : address)
            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).layoutPriority(-1)
    }
}

struct MailRows: View {
    let items: [MailItem]
    var mail: MailViewModel?   // when given, subscriptions get "Cancel subscription", recent payments "Ask for a refund"
    var snippets = false   // in a chat answer: the day a trial ends is in the mail's text

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: rowDate.string(from: item.date)).foregroundStyle(.secondary)
                        Text(verbatim: item.name).fontWeight(.medium).lineLimit(1)
                        AddressText(address: item.sender)
                        Spacer(minLength: 8)
                        Text(verbatim: item.amount ?? "")
                    }
                    Text(verbatim: item.subject)
                    if let found = mail?.overview?.subscriptions.first(where: { $0.mail == item }) { Text(verbatim: found.line).foregroundStyle(.secondary) }
                    if snippets, !item.snippet.isEmpty { Text(verbatim: String(item.snippet.prefix(200))).foregroundStyle(.secondary) }
                    HStack(spacing: 12) {
                        if let mail, mail.isSubscription(item), items.firstIndex(where: { $0.subscriptionKey == item.subscriptionKey }) == index {   // once per subscription
                            if let store = item.store { Button("Open \(store.name) subscriptions") { NSWorkspace.shared.open(store.page) }.buttonStyle(SabaiButtonStyle(small: true)) }
                            else { Button("Cancel subscription") { mail.cancelSubscription(item) }.buttonStyle(SabaiButtonStyle(small: true)) }
                        }
                        if let mail, item.canAskRefund() {
                            Button("Ask for a refund") { mail.askRefund(item) }.buttonStyle(SabaiButtonStyle(prominent: false, small: true))
                        }
                    }.padding(.top, 2)
                }
                .font(.callout).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 1, 2, 3, 4: one short line each. Pressing one, or typing its number, brings its mail and buttons.
struct NumberedRows: View {
    let items: [MailItem]
    let mail: MailViewModel
    let cancels: Bool

    var body: some View {
        VStack(spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                Button { once { mail.pick(item, cancels: cancels) } } label: {
                    HStack(spacing: 12) {
                        NumberBadge(number: index + 1)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: item.name).fontWeight(.medium).lineLimit(1)
                            Text(verbatim: cancels ? mail.cancelLine(item) : mail.listLine(item)).font(.caption).foregroundStyle(.secondary).lineLimit(cancels ? 2 : 1)
                            if cancels, mail.cancelLine(item).contains("xn--") { Text("This address uses letters that can look like others. Pick it only if you know it.").font(.caption).foregroundStyle(.orange) }
                        }
                        Spacer(minLength: 8)
                        Text(verbatim: item.amount ?? "")
                        if cancels { Text("Cancel").font(.callout.weight(.medium)).foregroundStyle(Color.sabai) }
                    }
                    .padding(.vertical, 5).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "\(cancels ? "Cancel " : "")\(index + 1), \(item.name), \(item.amount ?? ""), \(cancels ? mail.cancelLine(item) : mail.listLine(item))"))
            }
        }
    }
}

/// What Sabai can take care of for a move, picked by number.
struct MoveRows: View {
    let day: Date
    let mail: MailViewModel

    var body: some View {
        VStack(spacing: 4) {
            ForEach(MoveStep.allCases, id: \.self) { step in
                Button { once { mail.pickMove(step, day) } } label: {
                    HStack(spacing: 12) {
                        NumberBadge(number: step.rawValue + 1)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: step.title).fontWeight(.medium)
                            Text(verbatim: step.line).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                    }
                    .padding(.vertical, 5).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct NumberBadge: View {
    let number: Int
    var body: some View {
        Text(verbatim: "\(number)").font(.callout.weight(.semibold)).foregroundStyle(Color.sabai)
            .frame(width: 26, height: 26).background(Color.sabai.opacity(0.12), in: Circle())
    }
}

/// Shows the host and opens only MailItem.link (https, checked when the mail was read). It opens in the browser.
struct ManageLinkButton: View {
    let link: String?

    var body: some View {
        if let link, let url = URL(string: link), url.scheme == "https", let host = url.host {
            Button("Open \(host)") { NSWorkspace.shared.open(url) }.buttonStyle(.link).font(.caption)
        }
    }
}

struct MailHitRows: View {
    let hits: [MailHit]
    var mail: MailViewModel?   // when given, rows get Reply and Add to calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if hits.isEmpty { Text("No matching mail found.").foregroundStyle(.secondary) }
            ForEach(Array(hits.enumerated()), id: \.offset) { _, hit in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: rowDate.string(from: hit.date)).foregroundStyle(.secondary)
                        Text(verbatim: hit.sender).fontWeight(.medium).lineLimit(1)
                        AddressText(address: hit.address)
                        Spacer(minLength: 0)
                    }
                    Text(verbatim: hit.subject)
                    if !hit.snippet.isEmpty { Text(verbatim: hit.snippet).foregroundStyle(.secondary) }
                    if let mail { MailActionLinks(hit: hit, mail: mail).padding(.top, 2) }
                }
                .font(.callout).textSelection(.enabled)
            }
        }
        .card()
    }
}

/// What the user asked Sabai to remember, each with its own Forget.
struct MemoryRows: View {
    let shown: [Memory]
    @ObservedObject var mail: MailViewModel

    var body: some View {
        let left = shown.filter { one in mail.memories.contains { $0.id == one.id } }
        VStack(alignment: .leading, spacing: 8) {
            Text("You asked me to remember").font(.caption).foregroundStyle(.secondary)
            if left.isEmpty { Text("Forgotten.").foregroundStyle(.secondary) }
            ForEach(left) { one in
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: one.content).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Forget") { mail.forget(one) }.accessibilityLabel(Text(verbatim: "Forget: \(one.content)"))
                }
            }
        }
        .card()
    }
}
