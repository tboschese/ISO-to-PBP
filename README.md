# ISO to PBP

A native macOS app that converts PlayStation 1 disc images into `EBOOT.PBP` for
POPS on the PSP and PS3, and for emulators that read the format.

It is a SwiftUI front end around the [PSXPackager](https://github.com/RupertAvery/PSXPackager)
CLI, which ships inside the app bundle. There is an official macOS CLI but no
macOS GUI — that is the gap this fills. Nobody installs .NET: the vendored
binary is self-contained.

## Building

```bash
./scripts/bundle.sh                                   # local, ad-hoc signed
SIGN_IDENTITY="Developer ID Application: …" ./scripts/bundle.sh
```

The result is `dist/ISO to PBP.app`, about 16 MB. `swift test` runs the suite
without building the bundle.

Requires Xcode (for `xcstringstool` and `codesign`). It does **not** require the
.NET SDK: `scripts/bundle.sh` downloads the prebuilt `osx-arm64` binary from the
release pinned in [`PSXPACKAGER_VERSION`](PSXPACKAGER_VERSION) and verifies its
SHA-256, rather than building PSXPackager from source.

## Licensing

PSXPackager is MIT. Redistributing its binary inside another app is permitted,
including commercially, provided the copyright notice and licence text travel
with it. `bundle.sh` copies both into `Contents/Resources/bin/`.

## What the CLI actually does

Everything below was measured against `psxpackager` v1.6.3 on macOS 26 / arm64,
not inferred from documentation. The raw captures are in
[`Tests/EngineTests/Fixtures/`](Tests/EngineTests/Fixtures/) and the parser is
tested against them.

**The release tag and the binary disagree about the version.** The v1.6.3
tarball contains a binary that reports `psxpackager 1.6.2`. Both are recorded in
`PSXPACKAGER_VERSION` and in each conversion's log.

**The binary ships unsigned.** On Apple Silicon the kernel kills unsigned arm64
binaries outright: exit 137, with empty stdout and stderr and no diagnostic of
any kind. Signing is therefore a requirement for it to run at all, not merely a
notarisation step. `ConversionFailure.launchBlocked` reports this in English
rather than letting it look like a mysterious crash.

**It is not a lone binary.** It needs a `Resources/` directory containing
`BASE.PBP`, `KEYS.BIN` and `gameInfo.db` next to it, resolved relative to the
binary's own directory rather than the working directory. Without it the process
aborts with a .NET `DirectoryNotFoundException`. `PSXPackagerLocator` checks for
it up front so the failure is a sentence instead of a stack trace.

**Progress is animated with backspaces, not lines.** One captured conversion
held 12,293 `\b` bytes against 16 newlines, with a single phase spanning 14,889
bytes and no newline at all. A line-oriented reader reports nothing until each
phase is already over. `TerminalLineAssembler` models a cursor into the current
line; `ProcessRunner` streams chunks so it can.

**`-v 4` is not "more verbose".** Per the CLI's own help, level 3 is already all
messages and level 4 adds timestamps. The `[hh:mm:ss]: ` prefix is what anchors
parsing, so it is worth passing anyway.

**Failure arrives on three different channels.**

| Case | Where | Exit |
|---|---|---|
| Success | stdout | 0 |
| Invalid content (`Volume is not ISO-9660`) | **stdout** | 1 |
| Missing input — raw .NET stack trace | **stderr** | 134 |
| Unsigned binary, killed by the kernel | nowhere | 137 |
| `--help` | **stderr**, stdout is empty | 0 |

**`Processing completed` does not mean success.** It is printed on the failure
path too, with a duration of `00h 00m 00s`. Only the exit code decides, which is
why `ProgressParser.resolve` exists separately from the event stream.

**SIGINT does not work; SIGTERM does.** A measured run survived five seconds of
SIGINT. `Process.interrupt()` is therefore useless as a fallback, and the
escalation is SIGTERM → grace period → SIGKILL. Both signals leave a partial
`.pbp` behind, which the app deletes — but only when that run wrote it.

## Entitlements

The hardened runtime needs exactly one entitlement, established by measurement
rather than assumption. Re-run `scripts/verify-entitlements.sh <identity> [test.cue]`
after bumping `PSXPACKAGER_VERSION`; the answer belongs to the .NET runtime
inside the release, not to this app.

| Entitlement | Needed | Evidence |
|---|---|---|
| `com.apple.security.cs.allow-jit` | **Yes** | Without it CoreCLR will not start: `Failed to create CoreCLR, HRESULT: 0x80004005` |
| `com.apple.security.cs.allow-unsigned-executable-memory` | **No** | A full 539 MB conversion completes without it |

The second is the usual companion recommendation for .NET under the hardened
runtime, and it turned out to be unnecessary here. It is not shipped: an
entitlement that buys nothing is only attack surface.

Note that the entitlement belongs to the **embedded CLI**, not to the app. They
are signed separately and inside out — `--deep` is deprecated and would apply
the outer entitlements to nested code.

## Design notes

**Cue sheets win over `.bin` files.** A PS1 rip is 2352-byte sectors whose track
layout lives in the cue. Converting from a `.bin` alone drops CD-DA audio, and
PSXPackager's README states it only merges multi-bin discs when handed the cue —
so on a multi-track rip a `.bin` loses every track but one. Matching by base name
would miss that, because audio tracks are named per track rather than after the
cue, so `InputResolver` reads the cue and suppresses every `.bin` it references.

**No synthesised overall progress.** Each phase runs its own 0–100% and their
durations differ by an order of magnitude — four decompressions of roughly 32
seconds each, then a 17-second write. Combining them into one number would mean
inventing weights, so the UI shows the current phase and that phase's own bar.

**One conversion at a time by default.** A conversion holds a core at 99% and
saturates the disk; running several only makes each slower for the same total.
`ConversionQueue` takes a limit, so this is a default rather than a constraint.

**A `.pbp` input is refused.** The CLI would extract it back to BIN+CUE, which is
the reverse of this app's job.

## Layout

```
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

SwiftPM copies a `.xcstrings` verbatim instead of compiling it, which produces
an app that silently falls back to its keys. `scripts/build-localizations.sh`
runs Xcode's `xcstringstool` to generate the `.lproj` bundles, and `bundle.sh`
calls it. The generated directories are committed so a plain `swift build`
works; re-run the script after editing a catalog.

`Tests/QueueTests/LocalizationTests.swift` checks that every key is translated
into both languages and that format specifiers agree between them — a `%@` count
that differs between languages is a crash, not a typo.

## Not in v1

Custom ICON0/PIC0/PIC1/SND0 artwork, multi-disc `.m3u`, extracting PBP back to
BIN+CUE, filename templates with GameID, and copying straight to a mounted PSP.
The CLI supports most of these already (`--extract`, `-d`, `-f %GAMEID%`), so
they are additions rather than redesigns.

Intel is not supported in v1. An `osx-x64` build exists, but these are
single-file .NET bundles with data appended past the Mach-O, so `lipo` cannot
merge them into a universal binary — real support means shipping both and
choosing at runtime.
