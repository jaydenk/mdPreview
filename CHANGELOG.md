# Changelog

All notable changes to mdPreview are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the app and the terminal tool share one version number.

## [0.1.0] - Unreleased

### Added

- The Mac app: opens Markdown files in document windows with a headings sidebar, find, four themes (and your own as CSS files), zoom, export as PDF and printing. Task list boxes can be ticked in place, with Undo and Redo for ticks.
- The terminal tool `mdpreview`: a full-screen Markdown viewer with search, a headings outline, code copying and optional mouse support, which prints the rendered document when its output is not a terminal.
- Ticking a task changes exactly one byte of the file, and only when the file still holds the task as shown. Both tools watch the file and show changes made by other programs.
- Remote images are off by default, and are fetched over HTTPS only once you allow them. Neither tool sends anything anywhere otherwise.
- Releases are signed with Developer ID and notarised by Apple, as a disk image for the app and an archive for the terminal tool, and can be installed with Homebrew (`brew install jaydenk/tap/mdpreview`, `brew install --cask jaydenk/tap/mdpreview-app`). They need macOS 27 or later and an Apple silicon Mac.
