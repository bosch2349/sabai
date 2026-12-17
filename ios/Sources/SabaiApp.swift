import SwiftUI
import UserNotifications

@main
struct SabaiApp: App {
    #if targetEnvironment(simulator)
    @StateObject private var home = Home(store: Sample.store)
    #else
    @StateObject private var home = Home(store: CloudLinkStore())
    #endif

    var body: some Scene {
        WindowGroup {
            HomeView(home: home)
            #if targetEnvironment(simulator)
                .task { await Sample.runPretendMac() }
            #endif
        }
    }
}

struct HomeView: View {
    @ObservedObject var home: Home
    @State private var draft = ""
    @FocusState private var typing: Bool
    @State private var alertsOff = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    header
                    if let problem = home.problem { Text(problem).foregroundStyle(Color("SabaiAmber")) }
                    if !home.news.isEmpty { today }
                    if !home.approvals.isEmpty { approvals }
                    ForEach(home.questions) { QuestionView(item: $0) }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: home.questions.last?.result) { _ in scrollToEnd(proxy) }
            .onChange(of: home.questions.count) { _ in scrollToEnd(proxy) }
        }
        .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 0).background(.bar) }   // text must not run under the clock
        .safeAreaInset(edge: .bottom) { askBox }
        .task(id: phase) {
            while phase == .active && !Task.isCancelled { await home.refresh(); try? await Task.sleep(nanoseconds: 3_000_000_000) }
        }
        .task(id: home.linked) { if home.linked { alertsOff = await !Alerts.turnOn(home.store) } }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image("hello").resizable().scaledToFit().frame(width: 72, height: 72).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(greeting).font(.title.bold())
                Text(status).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private var status: String {
        if !home.linked, home.problem == nil { return "Turn on the iPhone link in Sabai on your Mac, under Settings." }
        if home.items.isEmpty { return "Nothing from your Mac yet." }
        if home.approvals.contains(where: { $0.state == .waiting }) { return "Something is waiting for you." }
        return alertsOff ? "All caught up. Notifications are off." : "All caught up."
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: return "Good morning"
        case 12..<18: return "Good afternoon"
        default: return "Good evening"
        }
    }

    private var today: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Today").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            ForEach(home.news) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).fontWeight(.medium)
                    Text(item.body).font(.subheadline).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var approvals: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Waiting for you").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            ForEach(home.approvals) { item in
                ApprovalView(item: item) { yes in Task { await home.decide(item, approve: yes) } }
            }
        }
    }

    private var askBox: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Ask Sabai", text: $draft, axis: .vertical).lineLimit(1...4).focused($typing).padding(.vertical, 10)
            Button("Send", action: send)
                .fontWeight(.semibold).frame(minHeight: 44)
                .disabled(!home.linked || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 16).padding(.vertical, 2)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.bar)
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""; typing = false
        Task { if await !home.ask(text), draft.isEmpty { draft = text } }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
}

struct ApprovalView: View {
    let item: LinkItem
    let decide: (Bool) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.title).font(.headline)
            switch item.state {
            case .waiting: waiting
            case .approved: Text(item.expired() ? "Your Mac did not get this in time. Nothing was done." : "Approved. Waiting for your Mac.").font(.subheadline).foregroundStyle(.secondary)
            case .running: Text("Your Mac is doing it.").font(.subheadline).foregroundStyle(.secondary)
            case .done: Label(item.result, systemImage: "checkmark").font(.subheadline).foregroundStyle(Color("Sabai"))
            case .failed: Text(item.result).font(.subheadline).foregroundStyle(Color("SabaiAmber"))
            case .declined: Text("Skipped. Nothing was saved.").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color("Sabai").opacity(scheme == .dark ? 0.25 : 0.09), in: RoundedRectangle(cornerRadius: 16))
        .animation(.default, value: item.state)
    }

    @ViewBuilder private var waiting: some View {
        Text(item.body)
        Text(item.effect).font(.footnote).foregroundStyle(.secondary)
        HStack(spacing: 10) {
            Button { decide(true) } label: { Text("Approve").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
            Button { decide(false) } label: { Text("Not now").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
        }
        .controlSize(.large).padding(.top, 4)
    }
}

struct QuestionView: View {
    let item: LinkItem

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(item.body).padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color("Sabai").opacity(0.16), in: RoundedRectangle(cornerRadius: 16))
                .frame(maxWidth: .infinity, alignment: .trailing)
            if !item.result.isEmpty { Text(item.result) }
            else if item.expired() { Text("Your Mac did not get this in time.").foregroundStyle(.secondary) }
            else { Text("Waiting for your Mac.").foregroundStyle(.secondary) }
        }
    }
}

/// One notification kind: the Mac added something to approve.
enum Alerts {
    static func turnOn(_ store: LinkStore) async -> Bool {
        guard let cloud = store as? CloudLinkStore else { return true }
        guard (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true else { return false }
        await UIApplication.shared.registerForRemoteNotifications()
        do { try await cloud.notifyAboutApprovals(); return true } catch { return false }
    }
}
