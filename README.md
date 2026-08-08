<div align="center">

# ISO to PBP

**Convert PlayStation 1 discs to `EBOOT.PBP`, by dropping them on a window.**

[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-blue)](#building)
[![Apple Silicon](https://img.shields.io/badge/arch-Apple%20Silicon-black)](#building)
[![Swift](https://img.shields.io/badge/Swift-6-orange)](#building)
[![License](https://img.shields.io/badge/license-MIT-green)](LICENSE)

![The app's main window](docs/screenshot.png)

</div>

---

PSXPackager is the tool for turning PS1 rips into the `EBOOT.PBP` that POPS on
the PSP and PS3 wants. It has an official macOS command line build — and a GUI
for Windows only. This is the missing GUI.

It is a SwiftUI front end that wraps the
[PSXPackager](https://github.com/RupertAvery/PSXPackager) CLI, which ships
inside the app bundle. **Nobody installs .NET**: the vendored binary is
self-contained, and the whole app is a 16 MB download.

> [!IMPORTANT]
> **There are no prebuilt downloads, and there will not be.** Shipping a Mac
> app other people can open requires a paid Apple Developer Program membership,
> which this project does not have. Build it yourself — it takes one command
> and works fine on the machine that built it. See
> [Signing](#signing-or-why-there-is-no-download).

## Features

- **Drag and drop** files or whole folders onto the window — folders are scanned recursively
- **A queue** with per-item status, progress, and cancellation
- **Prefers the cue sheet** over the `.bin`, so audio tracks survive — see [why](#cue-sheets-win-over-bin-files)
- **Compression 0–9**, defaulting to 5
- **Output folder** of your choice, or beside each input
- **Reveal in Finder** when a conversion lands
- **A per-item log**, tucked behind a disclosure
- **English and Brazilian Portuguese**

### Input formats

Every one of these was fed to the bundled CLI and watched, rather than taken
from a feature list.

| Input | Status | Note |
| --- | --- | --- |
| `.cue` | Verified | The preferred form. Converted a 539 MB rip end to end |
| `.bin` | Verified | Promoted to its cue sheet when one exists |
| `.iso` | Accepted | Warns: 2048-byte sectors cannot carry CD-DA |
| `.img` | Accepted | |
| `.7z` | Verified | 286 MB archive converted end to end |
| `.rar` | Verified | **Both RAR4 and RAR5**, each converted end to end |
| `.zip` | Verified | Archive opened and its entry extracted |
| `.gz` | Verified | Archive opened and its entry extracted |
| `.pbp` | Refused | That is the output format; see [below](#a-pbp-input-is-refused) |

RAR5 is worth calling out. It is the default since WinRAR 5 and therefore what
most archives in the wild are, and the .NET library ecosystem has patchy support
for it — so it was tested separately rather than assumed to follow from RAR4.
Both produced a byte-identical PBP to converting the same disc from its cue.

## Building

```bash
git clone https://github.com/tboschese/ISO-to-PBP
cd ISO-to-PBP
./scripts/bundle.sh
```

That produces `dist/ISO to PBP.app`, ad-hoc signed, and it will run on the
machine that built it.

Requires Xcode, for `codesign` and `xcstringstool`. It does **not** require the
.NET SDK — `bundle.sh` downloads the prebuilt `osx-arm64` binary from the
release pinned in [`PSXPACKAGER_VERSION`](PSXPACKAGER_VERSION) and checks its
SHA-256.

### Signing, or why there is no download

Two separate Apple rules land on this project at once.

**Signing is not optional here, even locally.** The vendored psxpackager binary
ships unsigned, and on Apple Silicon the kernel kills unsigned arm64 binaries
outright — exit 137, no output, no message. `bundle.sh` therefore ad-hoc signs
it whether or not you give it an identity. That is enough for your own machine.

**Ad-hoc is not enough for anyone else's.** Copy that build to another Mac and
Gatekeeper refuses it, because it is not signed by a certificate Apple can trace
and it has not been notarised. Both require a **Developer ID Application**
certificate, which requires a paid Apple Developer Program membership.

This project has no such membership, so there is nothing to put in Releases. If
you have one, everything is wired and waiting:

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/bundle.sh
ditto -c -k --keepParent "dist/ISO to PBP.app" ISO-to-PBP.zip
xcrun notarytool submit ISO-to-PBP.zip --keychain-profile <profile> --wait
xcrun stapler staple "dist/ISO to PBP.app"
```

`bundle.sh` applies the [entitlements](#entitlements) to the embedded CLI, signs
inside out, and refuses to finish unless the signed binary actually runs.
Notarisation and distribution after that are yours to deal with.

If you were handed a build by someone else and macOS will not open it, that is
this rule doing its job. Take it up with whoever gave it to you.

```bash
swift test     # 106 tests, no bundle needed
```

Three more tests run a real conversion end to end. They need a disc image, so
they are opt-in:

```bash
PSXPACKAGER_PATH=/path/to/psxpackager \
PSXPACKAGER_TEST_INPUT=/path/to/game.cue \
swift test --filter LiveConversion
```

## Design notes

### Cue sheets win over `.bin` files

A PS1 rip is 2352-byte sectors, and the track layout lives in the cue sheet.
Convert from a `.bin` alone and CD-DA audio is dropped — a game whose music is
Red Book audio comes out silent.

It gets worse on multi-track rips. PSXPackager only merges multi-bin discs when
handed the cue, so converting from one `.bin` keeps that track and loses every
other. Matching a bin to a cue by filename would miss exactly this case, because
audio tracks are named per track rather than after the cue. So the resolver
reads the cue and suppresses every `.bin` it references.

Drop a `.bin`, get its cue. Drop both, get one job. Drop a folder of a hundred
games, get a hundred jobs, not three hundred.

### Progress is never invented

Each phase reports its own 0–100%, and the UI shows the phase along with that
phase's bar. It would be easy to blend them into one number, and dishonest: on
an archive the phases are four decompressions of roughly 32 seconds and then a
17-second write, so a single percentage would need invented weights.

Where the CLI reports nothing, the bar is indeterminate rather than
interpolated from elapsed time.

### One conversion at a time

A conversion pegs a core at 99% and saturates the disk. Running several only
makes each slower for the same total. The limit is configurable; the default is
1.

### A `.pbp` input is refused

Handed one, the CLI would extract it back to BIN+CUE — the reverse of this
app's job. The app says so rather than doing it.

## What the CLI actually does

Everything here was measured against `psxpackager` v1.6.3 on macOS 26 / arm64,
not taken from documentation. The raw captures live in
[`Tests/EngineTests/Fixtures/`](Tests/EngineTests/Fixtures/), and the parser is
tested against them.

**The release tag and the binary disagree.** The v1.6.3 tarball contains a
binary reporting `psxpackager 1.6.2`. Both are recorded, and logged with every
conversion.

**The binary ships unsigned**, and on Apple Silicon the kernel kills unsigned
arm64 binaries outright: exit 137, empty stdout, empty stderr, no diagnostic
whatsoever. Signing is a prerequisite for it to run at all, not just a
notarisation step.

**It is not a lone binary.** It needs a `Resources/` directory beside it —
`BASE.PBP`, `KEYS.BIN`, `gameInfo.db` — resolved relative to the binary rather
than the working directory. Without it, a .NET `DirectoryNotFoundException`.

**Progress is animated with backspaces, not lines.** One captured conversion
held **12,293 `\b` bytes against 16 newlines**, with a single phase spanning
14,889 bytes and no newline at all. A line-oriented reader shows nothing until
each phase is already over.

**`-v 4` is not "more verbose".** Level 3 is already all messages; 4 adds
timestamps. The `[hh:mm:ss]: ` prefix is what anchors parsing.

**Failure arrives on three different channels.**

| Case | Where | Exit |
| --- | --- | --- |
| Success | stdout | 0 |
| Invalid content — `Volume is not ISO-9660` | **stdout** | 1 |
| Missing input — raw .NET stack trace | **stderr** | 134 |
| Unsigned binary, killed by the kernel | nowhere | 137 |
| `--help` | **stderr**; stdout is empty | 0 |

**`Processing completed` does not mean success.** It prints on the failure path
too, with a duration of `00h 00m 00s`. Only the exit code decides.

**SIGINT does not work; SIGTERM does.** A measured run survived five seconds of
SIGINT, so `Process.interrupt()` is useless as a fallback. The escalation is
SIGTERM → grace period → SIGKILL. Both leave a partial `.pbp`, which the app
deletes — but only when that run wrote it.

## Entitlements

The hardened runtime needs exactly one entitlement, established by measurement.
`scripts/verify-entitlements.sh <identity> [test.cue]` reproduces it after a
version bump; the answer belongs to the .NET runtime in the release, not to this
app.

| Entitlement | Needed | Evidence |
| --- | --- | --- |
| `com.apple.security.cs.allow-jit` | **Yes** | Without it CoreCLR will not start: `Failed to create CoreCLR, HRESULT: 0x80004005` |
| `com.apple.security.cs.allow-unsigned-executable-memory` | **No** | A full 539 MB conversion completes without it |

The second is the usual companion recommendation for .NET, and it turned out to
be unnecessary. It is not shipped: an entitlement that buys nothing is only
attack surface.

The entitlement belongs to the **embedded CLI**, not the app. They are signed
separately and inside out — `--deep` is deprecated and would apply the outer
entitlements to nested code.

## Layout

```text
Sources/
  ISOToPBPCore/       engine, input resolution, queue — no UI, fully tested
    Engine/           ProcessRunner, TerminalLineAssembler, ProgressParser,
                      PSXPackagerRunner, PSXPackagerLocator
    Input/            InputResolver — cue preference, folder scan, dedup
    Models/           ConversionJob, JobStatus, ConversionSettings
    Queue/            ConversionQueue (actor), QueueStore (@Observable)
  ISOToPBP/           SwiftUI app
Tests/
  EngineTests/        includes Fixtures/ — real captured CLI output
  InputTests/
  QueueTests/         includes the String Catalog checks
scripts/
  bundle.sh                  build, embed, sign, verify
  build-localizations.sh     compile .xcstrings into .lproj
  verify-entitlements.sh     measure which entitlements are needed
```

## Localization

English and Brazilian Portuguese, authored as String Catalogs at
`Sources/*/Localizable.xcstrings`.

Two traps worth knowing if you add a language. SwiftPM copies a `.xcstrings`
verbatim instead of compiling it, so `build-localizations.sh` runs Xcode's
`xcstringstool`. And SwiftUI's `Text(_:comment:)` resolves against
`Bundle.main`, not the nested resource bundle SwiftPM puts strings in, so the
app's `.lproj` directories are installed into `Contents/Resources`. Both
failures are silent — the keys are the English text, so a broken build looks
perfectly fine in English and simply never switches language. `bundle.sh`
refuses to finish unless a known key comes back translated.

`Tests/QueueTests/LocalizationTests.swift` checks that every key is translated
and that format specifiers agree between languages, since a `%@` count that
differs is a crash rather than a typo.

## Not in v1

Custom ICON0/PIC0/PIC1/SND0 artwork, multi-disc `.m3u`, extracting PBP back to
BIN+CUE, filename templates with GameID, and copying straight to a mounted PSP.
The CLI already supports most of these (`--extract`, `-d`, `-f %GAMEID%`), so
they are additions rather than redesigns.

Intel is not supported. An `osx-x64` build exists, but these are single-file
.NET bundles with data appended past the Mach-O, so `lipo` cannot merge them
into a universal binary — real support means shipping both and choosing at
runtime.

## Licence

This app is MIT. See [LICENSE](LICENSE).

It bundles [PSXPackager](https://github.com/RupertAvery/PSXPackager) by
RupertAvery, also MIT, whose licence and notice are copied into the app bundle
at `Contents/Resources/bin/`.

No game data of any kind is included in this repository.
