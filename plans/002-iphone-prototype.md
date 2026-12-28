# 002 · iPhone 16 prototype

Proposed on 2026-12-28. This is a cut of `plans/001-iphone-architecture.md` that puts a usable build on one iPhone 16 early. 001 stays the reference for the screens, CSV contract, ledger rules, and paths. This plan says what to build first and what to leave out.

## Goal

- On the phone, offline: import the real 1Money CSV, see balances that match the export, and record income, expenses, and transfers every day.
- Done when each account equals its exported closing balance, period totals match the old app side by side, and an added, edited, and deleted entry survives a relaunch in airplane mode.

## Before any code (owner)

- Install Xcode from the App Store and select it. This Mac has only the Command Line Tools. Then `brew install xcodegen`.
- Sign in to Xcode with an Apple ID. A free Personal Team is enough: a build stops launching after 7 days and is reinstalled from Xcode, and its data stays. Paid membership is needed only for TestFlight.
- On the iPhone: connect by cable, trust the Mac, turn on Developer Mode, and trust the developer profile after the first install.
- Put the CSV export in `tmp/`. Only the nine screenshots are there now.

## Decisions for the prototype

- Keep 001's layout: portable `LedgerCore`, `LedgerStore` with `CSQLite`, `OneMoneyCSV`, a slim `LedgerPresentation`, and the SwiftUI app under `ios/` generated from `ios/project.yml`. Deployment target iOS 17.
- Money is our own type wrapping Foundation `Decimal`: text in, text out, text in SQLite, sums in Swift. It holds 38 digits. 001's widened products replace the internals later.
- Every write goes through one store command in one SQLite transaction, with a revision or deletion marker, as `AGENTS.md` requires.
- Import is one-shot into an empty ledger. Store the receipt, file digest, and 001's v1 record IDs so the full reconciliation can be added without a re-import.
- One manual rate per foreign currency, entered at import and editable in Settings. No network.
- Icons are SF Symbols and colors come from a fixed palette. The team ID and bundle ID live in an ignored `ios/Local.xcconfig`.

## Steps

1. **Skeleton on the phone.** Add `Package.swift`, the money type, schema v1, and commands for an account, a category, and an expense. Test: save an expense, reopen the database, check the balance. Add one Accounts screen that reads the store. Check: `swift test` passes and the app launches on the iPhone 16.
2. **Import.** Parse both CSV tables against the tracked fixtures. Create accounts in closing-table order and categories from `Parent (Child)`. Book both transfer legs. Infer each native opening as closing balance minus replayed postings. Confirm the cutoff day. In the app: Files picker, preview with counts, currencies, and row errors, then commit. Check: 001's fixture values (openings 4 EUR and 0 USD, 17.50 USD held), and the private CSV reconciles on the Mac with nothing saved to tracked files.
3. **Transactions.** Period model with all time, day, week, month, year, and range, plus step arrows. Day groups with a day net, starting and ending balance cards, and search over notes and labels.
4. **Entry.** Sheet with Income, Expense, and Transfer. Pick a category or account, then a form with account, keypad amount with `+ − × ÷`, date, note, and a second amount for a cross-currency transfer. Edit and delete from a row. Account sheet: Recharge, Withdraw, Transfer, Balance, Transactions.
5. **Categories and Overview.** Spending ring with Swift Charts, category grid with period totals, and a tap that starts an entry. Overview shows income, spending, and net change for the period.
6. **Editing and Settings.** Add, edit, and archive accounts and categories. Settings: default currency, rates, import, export a copy of the ledger file, delete data, About.
7. **A week of daily use.** Compare with the old app each day and file what is wrong or missing.

Record the platform checked at each step: `swift test` on macOS and the flow on the iPhone 16. The package uses no Apple-only imports, and Linux is checked when Kubuntu or CI is available.

## Left out

- Import retries, deferred rows, overlapping files, and header mapping for localized files. English and Russian type tokens are still decoded.
- Pending valuations, the versioned backup, CSV export, budget, passcode, and notifications.
- Theme, number format, and week and month start settings. Fixed for now: system theme, the format in the screenshots, Monday, day 1.
- My Finances, drag reordering, the `sixmoney` CLI, text snapshots, sync, TestFlight, and the App Store.

## Open questions

- Free Personal Team, or paid membership now?
- Is this Mac the development machine now? 001 assumes Kubuntu with occasional Mac sessions. This plan assumes the Mac.
- What do the star and My Finances do in the old app? Assumed here: the star marks the default account for new entries, and My Finances is a placeholder.
- Is the old app still on the phone for side-by-side checks?
