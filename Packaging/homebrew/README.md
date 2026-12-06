# jaydenk/homebrew-tap

Homebrew formula and cask for [mdPreview](https://github.com/jaydenk/mdPreview), a Markdown viewer for macOS with tickable checklists. Both need macOS 27 and an Apple silicon Mac.

## The terminal tool

```sh
brew install jaydenk/tap/mdpreview
mdpreview README.md
```

## The Mac app

```sh
brew install --cask jaydenk/tap/mdpreview-app
```

This installs `mdPreview.app` into `/Applications`. To remove it along with its preferences and saved state, run `brew uninstall --cask --zap mdpreview-app`.

## How this tap is updated

These files are generated. When a release is published on [jaydenk/mdPreview](https://github.com/jaydenk/mdPreview), its workflow writes the new version and checksums here. Do not edit them by hand; changes belong in `Scripts/tap-files.sh` in that repository.
