# Sabai

A personal assistant that runs on your Mac and finishes tedious jobs for you. Website: [sabainow.com](https://sabainow.com)

**Status: early.** There is no public download yet. Google is still reviewing the Gmail sign-in, so only registered test accounts can connect.

## What it does

- Finds subscriptions, trials about to end, price changes and refunds in your Gmail.
- Answers questions about your mail in a chat, and other questions too, with a model that runs on your Mac. For places and news it hands you to the map or the web.
- Saves reply drafts and calendar events, only after you press Yes. It never sends mail.
- Helps you cancel a subscription on the company's own website. It asks before it presses a cancel button.
- Does small jobs on websites, such as filling a basket. This is off by default. It can use your own Claude API key if you add one; then the page it is on and your request go to Anthropic.
- Sends a morning briefing and alerts as Mac notifications.

Cancelling and website jobs were tested on practice pages, not yet on many real sites.

## The rules it follows

- Mail stays on your Mac. It is not sent to us or to Claude.
- You type passwords, codes and card numbers yourself.
- Saving, cancelling and paying each wait for your Yes, given with a button.
- Amounts and dates are worked out by code, not by a model.

Details: [privacy policy](https://sabainow.com/privacy.html).

## Build it

You need a Mac with Xcode 26 or later. The app runs on macOS 14 or later. Chat needs macOS 26 with Apple Intelligence.

```bash
swift test
./scripts/bundle.sh
open -n dist/Sabai.app --args --demo
```

`--demo` uses made-up mail, so you need no account. To connect a real Gmail account from your own build, create a Google OAuth client of your own, put its ID in `Sources/AssistantCore/Mail/GoogleConstants.swift`, and save its secret in the Keychain under the service `Sabai-Google-OAuth`.

## Where things are

| Folder | What is in it |
|---|---|
| `Sources/AssistantCore` | The logic: mail, chat, cancelling, website jobs, approvals |
| `Sources/UniversalAssistant` | The Mac app |
| `Sources/SabaiReader` | A test extension that lets the Claude app read one public page through Sabai |
| `ios` | The iPhone app, in progress, with sample data |
| `mailscan` | The first Python version, kept as a reference for the Swift tests |
| `site` | The website |

## Report a problem

Open an issue. For a security problem, write to hello@sabainow.com instead and do not post it publicly. Never paste real mail, keys or card numbers.

## License

[Apache-2.0](LICENSE). The name Sabai, the elephant and the logo are not part of the license: see [TRADEMARKS.md](TRADEMARKS.md).
