/// A made-up shop for `--demo`: nothing is loaded from the network.
public enum DemoShop {
    public static let pages: [String: String] = [
        "/": page("Stride Shop", "<p>Shoes for slow walks.</p>"),
        "/orders": page("Your orders", "<p>Blue running shoes, delivered <a href=/return>Return this item</a></p><p>Grey wool socks, delivered</p>"),
        "/return": page("Return: Blue running shoes", """
            <form action=/sent method=get><label>Reason <select name=why required><option value="">Choose</option><option>Too small</option><option>Too big</option><option>Damaged</option></select></label>
            <fieldset><legend>Refund</legend><label><input type=radio name=how value=card> Back to my card</label><label><input type=radio name=how value=credit> Store credit</label></fieldset><button>Submit return</button></form>
            """),
        "/sent": page("Your return is on its way", "<p>We mailed you a label.</p>"),
    ]

    private static func page(_ title: String, _ body: String) -> String {
        """
        <!doctype html><html lang=en><title>\(title)</title><meta name=viewport content="width=device-width"><style>body{font:16px -apple-system;margin:40px auto;max-width:620px;color:#222}nav a{margin-right:16px}
        label{display:block;margin:10px 0}fieldset{border:1px solid #ccc;border-radius:8px;margin:14px 0}button,select{font:inherit;padding:8px 14px}</style>
        <nav><a href=/>Home</a><a href=/orders>Your orders</a></nav><main><h1>\(title)</h1>\(body)</main>
        """
    }
}
