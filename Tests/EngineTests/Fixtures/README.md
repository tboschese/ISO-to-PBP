# Fixtures — raw PSXPackager CLI output

Captured from the real binary, not hand-written. Do not reformat or "clean up"
these files: the control characters are the whole point. Several contain
backspace (0x08) runs and CR (0x0d) that `ProgressParser` must handle.

The only edit made to them is anonymisation — the disc's title and the absolute
paths were replaced with `Example Game (USA)` and `/Users/example/Games`. That
changes line lengths but not structure: the backspace runs belong to the
percentages, which are untouched.

- Binary: `psxpackager-osx-arm64`, release tag `v1.6.3`, self-reports `1.6.2`
- Host: macOS 26.5 / Apple Silicon (arm64)
- Sample: `Example Game (USA)` — 7z containing `.bin` + `.cue`
- Flags: `-l 5 -x -v 4`

| File | Case | Exit |
|---|---|---|
| `help.stderr.txt` | `--help` — note it goes to **stderr**, stdout is empty | 0 |
| `version.stdout.txt` | `--version` | 0 |
| `convert-7z-v4.stdout.raw` | 7z input, full success, 4 decompress phases + write | 0 |
| `convert-cue-v4.stdout.raw` | `.cue` input, full success, single write phase | 0 |
| `error-filenotfound.stderr.txt` | missing input — .NET unhandled exception on **stderr** | 134 |
| `error-notiso9660.stdout.txt` | valid file, invalid content — error on **stdout** | 1 |
| `cancel-sigkill-v4.stdout.raw` | truncated mid-write by a signal | 137 |

`convert-7z-v4.stderr.raw` and `error-notiso9660.stderr.txt` are empty on
purpose — they document that those paths write nothing to stderr.
