# Release checklist

A small table that fits almost any pane.

| Step | Owner | Done |
|------|-------|:----:|
| Build | CI | yes |
| Sign | Release | no |

## Alignment and wrapping

| Left | Centre | Right |
|:-----|:------:|------:|
| A cell with enough words to wrap in a narrow pane | `inline code` | 1,024 |
| **Bold** and *italic* text | [a link](https://example.com/docs) | 7 |
| ~~struck~~ | ![logo](logo.png) | 0 |

## Too wide to fit

| Service | Region | Endpoint | Owner | Status | Notes |
|---------|--------|----------|-------|--------|-------|
| authentication | ap-southeast-2 | https://auth.example.com/v2/token/refresh | Platform team | Healthy | Rotates signing keys every ninety days and keeps two in service |
| billing | eu-west-1 | https://billing.example.com/v1/invoices | Finance engineering | Degraded | Retries failed charges three times |

## Wide characters

| 言語 | 例 | Emoji |
|------|----|:-----:|
| 日本語 | 日本語のテキストを表示する | 👨‍👩‍👧‍👦 |
| 中文 | 这是一个用于测试换行的句子 | 🇦🇺🇳🇿 |
| Français | café, naïve, Zoë | 👍🏾 |

## Ragged and header-only

| a | b | c |
|---|---|---|
| 1 |
| 1 | 2 |
| 1 | 2 | 3 |

| Only | A | Header |
|------|---|--------|

## Nested

> | Quoted | Table |
> |--------|-------|
> | inside | a block quote that wraps when the pane is narrow |

- [ ] Review the table below

  | Item | Cost |
  |------|-----:|
  | Coffee | $4.50 |

1. A numbered item

   | Key | Meaning |
   |-----|---------|
   | `q` | Quit the viewer |

| Empty | | Cells |
|-------|-|-------|
| | | |
