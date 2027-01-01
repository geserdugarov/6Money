# 6Money

6Money is the working name for an offline personal finance app for iPhone. Its first job is to carry an existing 1Money ledger forward. You should be able to import the CSV, check each account against its exported balance, then keep recording income, expenses, and transfers. Accounts, categories, and subcategories are yours to create, rename, style, reorder, and archive.

The project is a working prototype. The architecture plan maps the screens and CSV to a ledger model, defines what the export can recover, and sets milestones through TestFlight. The prototype plan cuts that down to a first build on an iPhone 16 and records what is built so far. [Architecture plan](plans/001-iphone-architecture.md) · [Prototype plan](plans/002-iphone-prototype.md) · [Repository conventions](AGENTS.md)

## Developing on a Mac

Development happens on a Mac with Xcode. The stack is a SwiftUI iPhone app backed by a portable Swift package and SQLite. The package holds the accounting rules, database migrations, CSV importer, and reports, and its tests run without the Simulator. Install Xcode from the App Store, add the iOS platform, and install XcodeGen with `brew install xcodegen`. XcodeGen generates the Xcode project from a tracked spec. [Xcode system requirements](https://developer.apple.com/xcode/system-requirements/) · [XcodeGen](https://github.com/yonaskolb/XcodeGen)

Build and test the package from the repository root. `scripts/mac-verify` also generates the Xcode project and runs the package and UI tests on an iPhone simulator. It leaves a summary and screenshots of every screen in the ignored `build/mac-report/`.

```sh
scripts/verify        # swift build and swift test
scripts/mac-verify    # the same, then the app and its UI tests in the Simulator
```

To open the app in Xcode, generate the project and open it.

```sh
xcodegen generate --spec ios/project.yml
open ios/SixMoney.xcodeproj
```

For a build on your own iPhone, create `ios/Local.xcconfig` with your team and a bundle ID of your own. Git ignores this file. The Simulator needs neither.

```
SIXMONEY_TEAM = ABCDE12345
SIXMONEY_BUNDLE_ID = com.yourname.sixmoney
```

Launch the app with `-demo` to see a fictional ledger that is never saved, or with `-ephemeral` for an empty one. In Xcode, add the argument under Product > Scheme > Edit Scheme > Run > Arguments.

The app runs in the iPhone Simulator and installs on a connected iPhone straight from Xcode. A free Apple ID is enough for that. Such a build opens for 7 days and is then reinstalled from Xcode. TestFlight and App Store distribution require Apple Developer Program membership. The package avoids Apple-only frameworks, so it can also build on Linux with a Swift toolchain and `libsqlite3-dev`. [Apple developer membership](https://developer.apple.com/programs/whats-included/) · [Swift installation on Linux](https://www.swift.org/install/linux/)

## Working with the references

The screenshots and CSV in `tmp/` are private local inputs. Git ignores this directory. Tests, previews, and App Store screenshots should use invented data. The neighboring Android checkout, `../4money`, provides a behavioral reference for transfers, category ordering, and offline sync. The iPhone project will use its own implementation, artwork, and product identity.
