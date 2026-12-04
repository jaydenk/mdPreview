<p align="center">
  <img src="docs/logo.png" alt="Project logo" width="120">
</p>

# Widget Toolkit

[![Build](https://img.shields.io/badge/build-passing-brightgreen.svg)](https://example.com/ci)
[![Licence: MIT](https://img.shields.io/badge/licence-MIT-blue.svg)](LICENSE)
![Version](https://img.shields.io/badge/version-1.2.3-orange.svg "Current version")

A small toolkit for building widgets. Press <kbd>Cmd</kbd>+<kbd>K</kbd> to open
the palette, or visit www.example.com for the full guide. Questions go to
help@example.com or <https://example.com/support>.

<details>
<summary>Table of contents</summary>

- [Installation](#installation)
- [Usage](#usage)
- [Licence](#licence)

</details>

## Installation

```sh
swift package add widget-toolkit
```

## Usage

Import the module and create a widget:

```swift
import WidgetToolkit

let widget = Widget(name: "Clock")
widget.show()
```

<!-- A comment that should not render -->

Some text with an inline <span class="note">note</span> and an entity: &copy; 2026 &amp; beyond.

Text with a <span
data-multi="line">tag across two lines</span> in it.

<table>
  <tr><td>Raw</td><td>HTML table</td></tr>
</table>

## Licence

MIT &mdash; see [LICENSE](LICENSE "The licence file").
