# 002 · iPhone 16 prototype

Proposed on 2026-12-28. This is a cut of `plans/001-iphone-architecture.md` that puts a usable build on one iPhone 16 early. 001 stays the reference for the screens, CSV contract, ledger rules, and paths. This plan says what to build first and what to leave out. Development happens on this Mac.

## Status on 2027-01-01

- Steps 1 to 6 are built, apart from their checks on the phone.
- In debug and release builds, 153 package tests pass on macOS 27.3 with Swift 6.4.4. Ubuntu 24.04 arm64 with Swift 6.2.3 last passed on 2026-12-31 with the 124 tests of that day, and the 29 added since have not run there. The remaining private-export check needs a nonempty CSV in `tmp/`.
- The shared `SixMoney` scheme passes the package tests and 27 UI tests on the iPhone 17 simulator with iOS 27.3. The 20 UI tests before these also passed on the iPhone 18 Pro simulator, and the 7 added since have run on the iPhone 17 one only. On 2026-12-31 the app also opened on its real ledger file on the iPhone 18 Pro simulator, migrated it from schema version 2 to 3, and started empty. Xcode 27.3 has no iPhone 16 simulator.
- Not checked yet: the install and signing on the iPhone, the Files picker, the real CSV, the change of day at midnight with the app open, and step 7.

## Goal

- On the phone, offline: import the real 1Money CSV, see balances that match the export, and record income, expenses, and transfers every day.
- Done when each account equals its exported closing balance, period totals match the old app side by side, and an added, edited, and deleted entry survives a relaunch in airplane mode.

## Keep the old app safe

- The 1Money copy on the phone is the last one. Use it for side-by-side checks only.
- First, export a fresh CSV and run its Backup data command, and keep copies off the phone. Put the CSV in `tmp/`.
- Turn off Offload Unused Apps on the phone. An offloaded or deleted app that has left the App Store may not come back. The same holds after erasing or restoring the phone, or moving to a new one.
- 6Money installs beside it under its own bundle ID. No step here deletes, replaces, or writes to the old app.

## Owner setup

- Done: Xcode is installed and selected, XcodeGen is installed, the Apple ID is added in Xcode with the free Personal Team, and the iPhone is paired with Developer Mode on.
- A free build stops launching after 7 days until it is reinstalled from Xcode, and its data stays.
- Decide on paid membership before step 7. Moving to a paid team later can require a fresh install, so export the ledger file first.
- Still to do: choose the bundle ID, and trust the developer profile on the iPhone after the first install.

## Decisions for the prototype

- Keep 001's layout: portable `LedgerCore`, `LedgerStore` with `CSQLite`, `OneMoneyCSV`, a slim `LedgerPresentation`, and the SwiftUI app under `ios/` generated from `ios/project.yml`. Deployment target iOS 17.
- Build and test on this Mac. Keep the package free of Apple-only imports, as `AGENTS.md` requires.
- Money is our own type holding decimal digits: text in, text out, text in SQLite, sums in Swift. Sums and products are exact at any length, so valuing a 19-digit fraction at a 19-digit rate cannot overflow. A typed amount is limited to 15 integer and 19 fraction digits. Division rounds to 19 fraction digits. The keypad works a chain of operations out exactly and rounds once, to two fraction digits, when the chain ends at the equals key or at Save. It carries the result so far as a fraction, so a quotient inside a chain is not cut short: `1 ÷ 12 × 1,5` is 0,125 and ends as 0,13.
- Every write goes through one store command in one SQLite transaction, with a revision or deletion marker.
- Import is one-shot into an empty ledger. Store the receipt, file digest, and 001's v1 record IDs so the full reconciliation can be added without a re-import.
- One manual rate per foreign currency, entered at import and editable in Settings. No network. A rate is stored with the reporting currency it was quoted in, so a new reporting currency starts without rates and the old quotes wait under their own. The import screen follows the same rule for a rate that is typed and not yet saved: changing the default currency there empties the rate fields. An imported rate has the digit limits of one saved in Settings. The receipt keeps the rates its import was valued with, and a later rate edit leaves them alone. A rate takes effect on its day. Settings lists the rate in effect today, starts its field with that rate and saves one for today. A rate dated later is named beside it, `1,2 $ from 2 March 2099`, and stays as it is.
- The star marks the default account. A new entry preselects it, and starring another active account moves the star. Archiving clears the star. The store refuses to star an archived account.
- Icons are SF Symbols and colors come from a fixed palette. The team ID and bundle ID live in an ignored `ios/Local.xcconfig`.

Settled while building:

- Each CSV table must start with a header. The transaction header has ten fields and cannot start with a ledger date. Its ten labels must match the observed English header or the Russian one of the localized fixture, in order, ignoring case and surrounding whitespace. Rows are read by position, so renamed or reordered columns stop the import until column mapping is built: with the two account columns exchanged, every transfer would be booked backwards and the balances would still reconcile. A three-field row starting with a date in that table is a truncated transaction. The closing header must match `NAME,BALANCE,CURRENCY`, `ИМЯ,БАЛАНС,ВАЛЮТА` or `NAAM,SALDO,VALUTA`, ignoring case and surrounding whitespace. An unfamiliar header or a first balance such as `Jar,N/A,USD` stops the import. In the transaction table a record without a readable date is a bad transaction only when it has the ten fields with a value past the third. Any other record starts the closing table and has to be its header. A closing table with a trailing comma on its records, an extra or a missing column, or padding to ten fields as a spreadsheet saves it, therefore stops the import. Set aside as bad transactions, those records would leave their accounts archived at zero. A currency code is three to six capital letters.
- A quoted CSV field ends at its closing quote. Text right after it stops the import, since `"5"6` would otherwise read as 56.
- The import suggests the latest day in the file as the balance day, counting rows set aside for other errors, and refuses an earlier day. A file with balances and no dated rows asks for the day. A file with no accounts or transactions is not imported.
- A ledger takes one import. A second is refused while a receipt exists, also when the first saved no entries.
- A transfer inside one currency imported with two different amounts keeps both. The form shows both, and an edit of the note or day leaves them alone. A new same-currency transfer has one amount, and reversing it keeps that amount.
- An imported amount of zero stays through an edit of the day or note. A movement that changes needs amounts above zero, like a new one.
- A transfer row that names one account and currency on both sides is set aside as a bad row. Booked, both legs would land on one account and no later edit could save the entry.
- Changing an entry's account to one in another currency clears the amount. Changing a transfer's receiving currency clears the received amount. Swapping accounts keeps each amount with its currency.
- A note is trimmed when it is typed. An imported note that an edit does not touch stays as it was, padding included. The Return key ends the note and adds no line break. A line break the note already holds, as an imported or pasted one can, stays while it is edited.
- An account or category name is trimmed when it is typed. A name that an edit leaves as stored stays as it was, padding included: an import tells ` Coins ` from `Coins`, and changing the icon of one does not rename it into the other.
- Where two active accounts read the same, the scope menu and the entry form's account menu add the currency code, `Cash (EUR)`. An import takes one name in two currencies.
- An account's currency locks for good with its first opening or posting, and the lock is stored. Deleting or moving that entry does not lift it.
- An account that appears only in transactions is imported archived with a zero opening, and the import preview lists these accounts before the commit. Archived accounts stay out of the lists and the total, and keep their history. When every account is archived, Accounts says so and lists them with Restore in place of the first-run screen. The first-run screen offers the import only while the ledger still takes one, so not once it holds a category.
- A file without a closing table states no balances. All its accounts open at zero, and it gets no reporting opening, so the recorded balance starts at zero too. The preview shows no total for it. A closing table that states zero is still a stated value to work back from.
- An archived account takes no new posting, a Balance correction included. The account sheet turns those actions off and the store refuses them. An entry already on the account can still be edited or moved away.
- Two closing rows with the same name and currency stop the import. 001's ordinal suffix is not built yet.
- Imported categories are ordered most-used first, and a subcategory starts with its parent's look. The store refuses a batch whose subcategory sits under another subcategory or under itself, as it does for a category created by hand.
- A saved entry keeps the value it was booked with. Changing its amount or account revalues it at the rate in effect on its day. An entry dated before every stored rate is booked at the earliest one, so it can be backdated past the first rate.
- Editing a balance adjustment changes its day and note. Its account, amount and origin stay: the form does not offer them and the store refuses a command that changes them, turns another entry into an adjustment, or records one with a typed amount. Only the Balance action posts an adjustment. The digit limit applies to the balance that is typed, not to the difference the ledger works out from it.
- Search covers the selected period. Choose All time to search everything. Keys use Unicode case folding, so `STRASSE`, `Straße`, and `STRAẞE` find each other. Resetting the ledger closes search, clears its text and releases keyboard focus. It also closes Settings and every open sheet and editor, and shows all accounts.
- A transaction row signs its amount, `+` for income and `−` for an expense, and VoiceOver reads the kind of entry first. Color is not the only cue. An amount below a cent keeps its sign and shows its first two significant digits, `−0,0005`. Income or an expense of zero, which an import can hold, is signed by its kind: `+0` and `−0`.
- A new entry does not start on an archived account, and a transfer does not offer its source as the destination.
- An entry filed under a subcategory that was archived later shows that subcategory among the chips while it is open, marked as archived and selected, and can be moved away and put back. Another entry and a new one are offered the active subcategories only.
- Current account balances and holdings use today's ledger day, and the latest rate dated on or before it. A rate dated later does not count yet: until its day the total reads `Rate needed`, also when an import dated its rates on a scheduled row's day. Period reports include future postings inside the selected period. The Balance sheet follows the chosen day until the first edit. The typed target then stays put even if it matches another day's balance.
- Overview rounds each percentage once from the exact amounts. The bar width uses an approximation.
- Each shown amount is rounded to two decimals on its own. Where that leaves the parts a cent away from their total, the difference gets a `Rounding` line: in Overview between the flows and the net change and between the starting and ending balance, and in Transactions under the balance cards for the day totals below them. A search lists some of the days, so it shows none.
- Period navigation stops at the first and last supported ledger days, `0001-01-01` and `9999-12-31`. The last month and year both end on that last day.
- Schema version 2 adds the currency lock, receipt rates, a change marker on receipt rows, and the target currency of each rate. Version 3 gives the default currency a revision and change marker of its own, also when an import sets it. Each migration rechecks the version after acquiring its write lock so concurrent opens apply it once.
- A store command works from the file's state under the write lock and commits only if the result loads again. Opening a file reads it in one read transaction. If another writer changed a currency used by an entry, balance or rate, the store refuses the stale command and the app asks for fresh input. An open entry form remembers the currency each amount was entered in. Whenever the app takes in a new state, also after a command that has nothing to do with the entry, an amount whose account now has another currency is emptied and the form says why. The form remembers the default currency the same way. While no movement is saved another writer can change it, and a pending income or expense amount, which would be valued in it, is emptied too. A transfer is not valued and keeps its amounts.
- An edit of an entry names the revision its editor opened on. A command that names none takes the revision its store last published. The store refuses the edit when the entry has been saved again since, before it replaces anything: a draft that changes only the note still carries the earlier amount. The editor then loads the entry as it is and says why nothing was saved.
- When the store refuses a command and the file has moved on, the app reads it again before showing the failure. A delete of an entry that another writer already removed takes the row and its editor off the screen and brings the balances up to date.
- After Delete all data by another connection, a store refuses every command until its caller refreshes. Importing the same file again gives the new records the IDs of the old ones, so a command written against the old ledger could otherwise change the new one. The refresh that follows a refusal closes every sheet and editor opened on the old ledger and says that it was reset, so a second tap on Save has no old draft to send. Export copies the file, so the store compares the copy's ledger with the one it publishes. After such a reset it removes the copy and refuses like a command, and the app shows the new ledger. When another writer only added to the same ledger, the copy is handed over and the screens catch up with it.
- The store checks import batches for posting direction and digit limits. Income credits and expenses debit the account. Transfers debit the source, credit a different destination and contribute zero to the reporting total. Imported zeros are allowed on either side. An amount on an account has the limits of a typed one, so a committed entry can always be saved again. An adjustment and a value in the default currency are worked out by the ledger and have none. No entry is dated after the batch's balance day, and its reporting opening and rates are dated on it.
- Text is stored and read at its full length, so a note that holds a NUL character comes back whole.
- Import freezes the currency, balance day and rates while preparing the batch. The sheet cannot be swiped away during preparation. Cancel remains available and stops the import before the commit.
- The ledger copy staged for the share sheet is removed when sharing ends or is canceled, at Delete all data, and at launch.
- The app's day follows midnight and clock changes while the app stays open. A form that is already open keeps its day.
- Digit groups use a no-break space. The narrow one all but vanished beside a 1.
- The app takes `-demo` for a fictional in-memory ledger, `-ephemeral` for an empty one, and `-scratch <name>` for a file in its temporary folder. With any of them, `-tab`, `-show`, `-period year`, and `-importFile <path>` open a screen directly, and `-importDelay <seconds>` holds an import in its preparing step. The UI tests and screenshots use these and never touch the real ledger file.

## Steps

1. **Skeleton on the phone.** Add `Package.swift`, the money type, schema v1, and commands for an account, a category, and an expense. Test: save an expense, reopen the database, check the balance. Add one Accounts screen that reads the store. Check: `swift test` passes and the app launches on the iPhone 16.
2. **Import.** Parse both CSV tables against the tracked fixtures. Create accounts in closing-table order and categories from `Parent (Child)`. Book both transfer legs. Infer each native opening as closing balance minus replayed postings. Confirm the cutoff day. In the app: Files picker, preview with counts, currencies, and row errors, then commit. Check: 001's fixture values (openings 4 EUR and 0 USD, 17.50 USD held), and the private CSV reconciles on the Mac with nothing saved to tracked files.
3. **Transactions.** Period model with all time, day, week, month, year, and range, plus step arrows. Day groups with a day net, starting and ending balance cards, and search over notes and labels.
4. **Entry.** Sheet with Income, Expense, and Transfer. Pick a category or account, then a form with the starred account preselected, keypad amount with `+ − × ÷`, date, note, and a second amount for a cross-currency transfer. Edit and delete from a row. Account sheet: Recharge, Withdraw, Transfer, Balance, Transactions, and the star.
5. **Categories and Overview.** Spending ring with Swift Charts, category grid with period totals, and a tap that starts an entry. Overview shows income, spending, and net change for the period.
6. **Editing and Settings.** Add, edit, and archive accounts and categories. Settings: default currency, rates, import, export a copy of the ledger file, delete data, About.
7. **A week of daily use.** Compare with the old app each day and file what is wrong or missing.

Record the platform checked at each step: `swift test` on macOS and the flow on the iPhone 16.

## Checks

- `scripts/verify` builds the package and runs its tests on macOS.
- `scripts/mac-verify` then generates the project and runs the package tests and the UI tests on an iPhone simulator. The UI tests cover adding accounts and categories, recording and editing entries, deleting an expense, relaunching on a ledger file, changing the source of a cross-currency transfer, correcting a balance, moving the star, renaming, archiving and changing rates. They check scheduled income against today's balances and the all-time report. They also cover search, period navigation, export and resetting the ledger with search open, a keypad chain with a division, a rate dated after today, a ledger with only archived accounts, and the rounding line. Eight of them open a second connection to the app's scratch file, which the test runner can reach in the Simulator only. One changes an account's currency under an open entry form, and one the default currency. One resets and re-imports the ledger under an open editor, and one resets it under Settings before an export. One changes and then deletes an entry under its open editor. One reads back an imported note with a line break after typing into it. Two fill the file before launch: one for the rounding line, and one with two accounts of one name, an income and an expense of zero, and an entry in an archived subcategory. The staged-export checks read the tested app's own container.
- Import checks cover the fictional ledger, a balances-only file, a file with an account missing from the closing table, a file with no closing table, and one whose closing table carries trailing commas. They change the default currency in preview, verify that options freeze during preparation and cancel a delayed import. One test opens every screen in light, dark and large text and keeps the screenshots in `build/mac-report/screenshots/`.
- `SIXMONEY_PRIVATE_CSV=tmp/<file>.csv swift test --filter PrivateExportTests` imports the real export into a throwaway ledger and checks every account against its closing balance. It prints counts only, also when it fails: an error is named by its type and case, without the row, name, or balance it carries.

## Left out

- Import retries, deferred rows, overlapping files, and header mapping for localized files. The English and Russian headers and type tokens are still decoded.
- Pending valuations, the versioned backup, CSV export, budget, passcode, and notifications.
- Theme, number format, and week and month start settings. Fixed for now: system theme, the format in the screenshots, Monday, day 1.
- My Finances, the overview of assets and debts. The owner does not use it.
- Drag reordering, the `sixmoney` CLI, text snapshots, sync, TestFlight, and the App Store.
- Layouts for the largest text sizes. Text scales up to the first accessibility size and stops there. At the largest size the header, balance cards, and entry form broke down.

## Open question

- Free Personal Team or paid membership for daily use. Start free and decide before step 7.
