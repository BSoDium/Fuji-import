# Contributing

Thanks for wanting to help. This is a small hobby project, so keep changes focused and explain them plainly.

## Reporting a problem

[Open an issue](https://github.com/BSoDium/Fuji-import/issues/new/choose) with your macOS version, your camera, your cloud app, and the last lines of `~/Library/Application Support/FujiImport/import.log` if it's about importing. Remove anything private from the log first (folder names can include your name). Never attach your photos.

A report from a camera other than a Fujifilm X-T4 is especially welcome: that's the only one tested with real cards.

## Changing the code

- The importer is `fuji_import.py`: Python 3.9 standard library only, because it runs on the Python that comes with macOS. Fuji Cull is in `cull/` (Swift, built by `cull/build.sh` with the Command Line Tools, no Xcode project).
- **Safety comes first.** A change must never let a card be called "safe to format" while a file on it might not be on the server, never write to a card, and never overwrite a file in the photo folder. When unsure, fail closed: say "please check" rather than "safe".
- Add or update a test with each change, and run them:
  - `python3 tests/test_importer.py` (anywhere)
  - `tests/run.sh` (macOS: makes virtual cards with `hdiutil`, never touches real ones)
  - `cull/build.sh test` (macOS 26 SDK, temporary folders only)
- Test with generated photos or copies, never with your only copy of anything.
- Keep messages to the user short, calm and in plain language.

Pull requests run the same tests on GitHub Actions.

## Making a release (maintainers)

Actions ▸ **Release** ▸ **Run workflow**, enter a version such as `1.0.0`. It runs the tests, builds the downloads and creates a **draft** release with them. Check the draft, then click **Publish release**. Pushing a tag such as `v1.0.0` does the same.
