# Contributing

Thanks for looking. ClipCut is small on purpose, so the most useful
contributions make the one workflow it covers faster, more reliable or easier to
understand. If you want to add a feature, open an issue first so we can agree it
belongs.

## Code of conduct

Everyone taking part agrees to the [code of conduct](CODE_OF_CONDUCT.md). To
report a problem in private, email
[divot.cliched-65@icloud.com](mailto:divot.cliched-65@icloud.com).

## Setup

- macOS 26.2 or a later macOS 26 with Xcode 26.6 (Swift 6.3), as CI has, for the full
  package. The app itself runs on macOS 15 and also builds with Swift 6.2.4, but the tests
  don't. CI checks that build in the merge queue. Xcode 27 hasn't been tried yet.
- Or any Linux with Swift 6.3 for `ClipCutCore` and the command-line tool.

```sh
swift build
swift test
swift format lint --strict --recursive Package.swift Sources Tests Fuzz
```

On a slow or busy Mac, run the tests as CI does, 24 at a time:

```sh
SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=24 swift test
```

Without that all of them start at once and wait for the one main thread. Time limits run
meanwhile, so tests that take two seconds by themselves can fail after sixty.

`swift format` ships with the Swift toolchain. To fix formatting in place:

```sh
swift format format --in-place --recursive Package.swift Sources Tests Fuzz
```

To run them with the exact toolchain CI uses on Linux, with Docker on any machine:

```sh
scripts/in-swift-image.sh swift test
```

The image is pinned in `.github/swift/Dockerfile`, and Dependabot proposes newer builds of
the same Swift version. When one comes, check whether CI should move to a newer Xcode.

### Building the app

There is no Xcode project. The app is the `ClipCutApp` executable in
`Package.swift`, and a script wraps it in an app bundle:

```sh
scripts/build-app.sh            # or: scripts/build-app.sh debug
open .build/app/ClipCut.app
scripts/check-app.sh            # signature, entitlements, launches to the toolbar only
```

The script copies `App/Info.plist` into the bundle and signs it ad hoc with the
Hardened Runtime and `App/ClipCut.entitlements`. Set `CODESIGN_IDENTITY` to sign
with your own certificate. Keeping the build in the package means one source of
truth for targets, plain-text files to review, and no project file to merge. You
can still open `Package.swift` in Xcode to edit and debug; run the bundle from the
script when you need the sandbox and entitlements to apply.

macOS takes each new ad hoc build for another app, so you turn on Screen Recording for
ClipCut again after a build that changed it. The script removes ClipCut's entry from
that list, because its switch would stay on and do nothing. macOS keeps one entry for all
copies of ClipCut, so an installed release asks again too.

Only one copy of ClipCut runs at a time, wherever it is on the disk. Quit the one you
use before you open your build, or your build hands over to it and quits.

The entitlements must match the list in [SECURITY.md](SECURITY.md), and the
Info.plist may not ask for any extra permission. `scripts/check-app-config.py`
checks both in CI, so changing an entitlement means changing SECURITY.md in the
same pull request. It also fails if code under `Sources` calls anything that needs
Input Monitoring or Accessibility, such as an event tap, or that reads which keys are
pressed.

Read [ARCHITECTURE.md](ARCHITECTURE.md) before changing code. The short version:
`ClipCutCore` must not import anything but Foundation, every edit goes through
`EditCommand`, and preview and export share one renderer.

## Making a change

1. Find or open an issue. Issues labelled `ready` have acceptance criteria and
   are clear to pick up; `good first issue` marks smaller ones.
2. Write the tests first, from the acceptance criteria.
3. Keep the pull request to one change, ideally under 400 changed lines.
4. Title it in [Conventional Commits](https://www.conventionalcommits.org) form,
   with the module as the scope: `fix(render): clamp padding`,
   `feat(core): add speed ramps`, `docs: explain trim`.
5. Add a note under [.changes/](.changes/README.md) if users would notice.

Tests must not be skipped, disabled or loosened to make a pull request pass. If a
test is wrong, fix the test in its own commit and say why.

### Project format changes

Anything that changes what `project.json` or `events.jsonl` can contain needs:

- a `formatVersion` bump and a migration from the previous version,
- a new fixture in `Tests/ClipCutCoreTests/Fixtures`, keeping the old ones,
- an update to [docs/project-format.md](docs/project-format.md).

### Fuzzing the file decoders

Project packages can come from anyone, so every night CI feeds made-up files to the
code that opens `project.json` and `events.jsonl`. To do the same on Linux:

```sh
scripts/fuzz.sh 60                     # a minute for each decoder
scripts/fuzz.sh 600 12345              # with the seed of a run that failed
scripts/fuzz.sh project .build/fuzz/found/project/<file>   # one input, with the reason
```

The targets are in `Fuzz`. A failed run shows only which decoder failed, how, and the
seed, because the log is public. Report the input in private, as
[SECURITY.md](SECURITY.md) says, and turn it into a unit test with the fix.

### Changes to how frames look

Render tests compare whole frames with the pictures in
`Tests/ClipCutRenderTests/Goldens`. If a change alters a frame on purpose, record the
new pictures as that folder's [README](Tests/ClipCutRenderTests/Goldens/README.md)
says, and show the before and after in the pull request.

### Dependencies

ClipCut has no third-party dependencies yet and aims to keep it that way. A new
one needs an issue first. Its license must be compatible with GPL-3.0 (MIT, BSD,
Apache-2.0, ISC, zlib, LGPL or GPL-3.0; never GPL-2.0-only) and recorded in
`scripts/dependency-licenses.json`. Versions are pinned exactly.

## Reviews and checks

Every pull request and merge queue entry runs these, apart from what the table says is left
to the merge queue. CI and the security checks also run nightly on main, and a nightly run
that doesn't pass opens an issue.

For now the two macOS jobs run on Intel Macs here, because GitHub is short of Apple
silicon ones, and on Apple silicon in the nightly run. A maintainer can start that run
on any branch under Actions, CI, Run workflow.

| Check | What it does |
| --- | --- |
| Core (Linux) | Formatting, build with warnings as errors, tests |
| macOS build and tests | Full package build and tests, including a Metal render check. The log is in the job Build and test on a Mac. In the merge queue it also makes, signs and launches the app, and builds it with Swift 6.2. A pull request that changes `App/`, `scripts/`, `Package.swift` or the CI or release workflow makes, signs and launches the app too. If that Mac stops answering before the tests begin, a second try starts by itself; a failed build or test never gets one. Nothing is built when a pull request only changes docs, change notes or top-level Markdown |
| Capture tests under ThreadSanitizer | The capture tests built with ThreadSanitizer. Runs when capture code, Core, the package, `scripts/run-tests.py` or `ci.yml` changes. Like the other macOS tests, a run of no tests fails |
| Dependency licenses, Dependency review | License allowlist and known vulnerabilities |
| Repository hygiene | Title format, change note, size warning, files that must not be committed |
| Secret scan, Workflow lint | Security checks |
| gates | Every `requires:` label has a matching `passed:` label |

CodeQL scans the Swift code every night on main, and again in each release, which stops if
the scan finds anything or doesn't finish. It doesn't run on a pull request or in the merge
queue, where the check CodeQL (Swift) shows as skipped. Maintainers can start it on any branch
under Actions, Security, Run workflow.

The log of a scan is public, so it says only how many findings there are, with a link for
maintainers. If the page no longer shows the branch,
`gh api "repos/clipcut-app/clipcut/code-scanning/analyses?sarif_id=<scan>"` finds the scan.
The code is already on main, so handle a finding in a private advisory, as
[SECURITY.md](SECURITY.md) says, and don't describe it in the issue that the nightly run opened.
For a false alarm, add its rule and file to `FALSE_ALARMS` in `scripts/check-scan-results.py`,
with the reason.

Labels are added by path. `requires:review` is on every pull request, and `gates` fails
without it or when labelling failed. Changes to file parsing, zooms, the cursor's path,
capture, export, the command-line tool, the editor, the recorder, how the app opens
files, the save folder, scripts, workflows or dependencies also get
`requires:security`, and so does any pull request that renames or moves a file; UI
changes get `requires:design`; capture, render and export get
`requires:perf`. A reviewer adds `passed:<kind>` or `changes:<kind>` and leaves the
`requires:` label in place. Any `changes:` label holds the pull request, and every
new push removes all `passed:` and `changes:` labels, so the latest commit is
always the one that was reviewed. The maintainer approves and merges. Pull requests that touch only documentation
or tests have no code owner and can merge once every check passes; README,
SECURITY and PRIVACY are the exceptions and always need the maintainer.

## Releases

Maintainers only. The secrets are in the `release` environment, which only `main` can use.

1. In a pull request, set `CFBundleShortVersionString` and `CFBundleVersion` in
   `App/Info.plist`, both to the new version, such as `0.3.0`.
2. Once it is on main, open Actions, Release, Run workflow.
3. Approve the "Sign and notarize" job when it asks, about 20 minutes later, once CodeQL has
   scanned the commit. If the scan's Mac stopped, run the failed jobs again. Approve only a
   run you started yourself, and look first that its commit is the one you mean to release.
   Apple takes a few minutes, sometimes hours. If the job runs out of time, run the failed
   jobs again later and approve again. An app that Apple has notarized by then is not sent
   again, but the image is.
4. The run ends in a draft under Releases. Try its `ClipCut.dmg` on a Mac and write what
   changed.
5. Right before you publish, check two things. Download the image again and run the
   `gh attestation verify` command from the draft's text on it: anything that may write to
   the repository can swap a draft's files. And see that the tag, such as `v0.3.0`, does
   not exist yet: GitHub would publish from it, whatever commit it is on.
6. Publish. That makes the tag.

Apple's certificate lasts a year, and the workflow warns 30 days before it ends. An app
signed before that keeps working.

## Testing on a real Mac

CI cannot grant the Screen Recording permission, so it never records the real
screen. If your change touches capture, describe in the pull request what you
checked by hand: which displays, which modes, and what happened when permission
was denied.

## Security

Do not open public issues for vulnerabilities. See [SECURITY.md](SECURITY.md).

## License

By contributing you agree that your contribution is licensed under the
[GPL-3.0](LICENSE), the same license as the project.
