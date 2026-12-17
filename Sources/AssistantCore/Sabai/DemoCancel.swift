import Foundation

/// A made-up subscription website for `--demo` and the tests: sign-in, account, an offer, a question and the last button. Nothing is loaded from the network.
public enum DemoCancel {
    public static func pages(_ name: String) -> [String: String] {
        let title = name.replacingOccurrences(of: "<", with: "").replacingOccurrences(of: "&", with: "")
        func page(_ body: String) -> String {
            """
            <!doctype html><meta name=viewport content="width=device-width"><style>body{font:16px -apple-system;margin:48px auto;max-width:560px;color:#222;background:#fff}
            a.b,button{display:inline-block;font:inherit;margin:8px 8px 0 0;padding:9px 16px;border:1px solid #bbb;border-radius:8px;background:#fff;color:#222;text-decoration:none}
            input{font:inherit;padding:8px}label{display:block;margin:8px 0}</style><h2>\(title)</h2>\(body)
            """
        }
        let home = page("<p>Welcome back.</p><a class=b href=/account>Account</a><a class=b href=/buy>Upgrade plan</a>")
        let signIn = page("<p>Sign in to your account.</p><label>Email <input type=email></label><label>Password <input type=password></label><a class=b id=enter href=/home>Sign in</a>")
        return [
            "/": signIn, "/account/manage": signIn, "/membership": signIn, "/home": home,
            "/account": page("<a class=b href=/plan>Manage subscription</a><a class=b href=/delete>Delete account</a>"),
            "/plan": page("<p>Your plan renews every month. Cancel anytime, no cancellation fee.</p><a class=b href=/buy>Upgrade plan</a><a class=b href=/offer>Cancel subscription</a>"),
            "/offer": page("<p>Stay for 50% off for 3 months?</p><a class=b href=/buy>Accept offer</a><a class=b href=/why>No thanks</a>"),
            "/why": page("<p>Before you go, why are you leaving?</p><label><input type=radio name=r checked> I use it too little</label><a class=b href=/last>Continue</a>"),
            "/last": page("<p>If you go on, your subscription will be cancelled.</p><a class=b href=/home>Keep my subscription</a><a class=b href=/end>Confirm cancellation</a>"),
            "/end": page("<p>Your subscription has been cancelled.</p><a class=b href=/home>Account</a>"),
            "/buy": page("<p>Wrong: you bought something.</p>"), "/delete": page("<p>Wrong: account deleted.</p>"),
        ]
    }
}
