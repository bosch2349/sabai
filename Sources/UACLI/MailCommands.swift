import AppKit
import AssistantCore
import Foundation

// ua-cli google login [--scope readonly|act] | check | use <address>      ua-cli money [--months N] [--rules-only]

/// Opens the sign-in link in the default browser (no helper process, so the link never shows in `ps`).
func openInBrowser(_ url: URL) { NSWorkspace.shared.open(url) }

func makeAuth() -> GoogleAuth { GoogleAuth(openURL: openInBrowser) }

func fail(_ error: Error) -> Never {
    fputs("\((error as? MailError)?.message ?? error.localizedDescription)\n", stderr)
    exit(1)
}

func runGoogle(_ args: [String]) -> Never {
    let auth = makeAuth()
    runAsync {
        do {
            switch args.first {
            case "login":
                let scope = args.firstIndex(of: "--scope").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } ?? "readonly"
                try await auth.login(scope: scope)
            case "check": try await auth.check(try auth.signedIn())
            case "use" where args.count == 2: try auth.use(args[1])
            default:
                fputs("usage: ua-cli google login [--scope readonly|act] | check | use <address>\n", stderr)
                exit(2)
            }
        } catch { fail(error) }
    }
}

func runMoney(_ args: [String]) -> Never {
    guard let months = MoneyScan.parseMonths(args) else { fputs("--months must be a whole number from 1 to 1200\n", stderr); exit(2) }
    let auth = makeAuth()
    runAsync {
        do {
            let summary = try await MoneyScan(auth: auth).run(account: try auth.signedIn(), months: months, rulesOnly: args.contains("--rules-only"))
            print(summary.line)
            print("Report (saved on this Mac only): \(summary.path?.path ?? "")")
        } catch { fail(error) }
    }
}
