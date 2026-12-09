# Writing a theme for mdPreview

A theme is a CSS file that sets a handful of variables. mdPreview's own base stylesheet uses them
to draw the page, so a theme decides colours, typefaces and measure, and leaves layout alone.

## Where themes go

Put `.css` files in:

```
~/Library/Application Support/mdPreview/Themes/
```

The theme menu has an item that opens it. Themes in it appear in the theme menu and in Settings, after the four built-in themes, sorted by name.

A file is used when it:

- ends in `.css` and is not hidden (names starting with `.` are skipped),
- is a regular file (a symbolic link to one is fine) of at most 1 MiB,
- is UTF-8 text, and
- sets at least one `--mdp-` variable.

Any other `.css` file is left out of the theme menu and Settings. If the theme you chose stops loading (deleted,
broken, too large), mdPreview shows the System theme instead and tells you. If you edit the theme you
chose, the page shows the edit when you next switch to mdPreview's window.

A variable your theme does not set keeps its built-in value, which is the System theme's light
colour. That suits a light theme that changes a few things. A dark theme has to set every colour
variable (headings, secondary text, code backgrounds, borders and the rest), or those parts stay
light: dark headings on a dark page, white boxes behind code.

The page only loads files the app serves: `@import`, web fonts and `url()` images in a theme do not
load. Use fonts installed on the Mac.

## The header

A theme may start with a comment holding two optional keys:

```css
/*
 * @name Solarised Night
 * @appearance dark
 */
```

- `@name` is the name shown in menus. Without it, the file name without `.css` is used. Either way, control, bidirectional and other invisible formatting characters are taken out, and line or paragraph separators become spaces, so a name cannot read differently in a menu from what it is.
- `@appearance` is `light`, `dark` or `auto`. It sets the window's own appearance, so the title
  bar matches the page. Without it, a theme containing `prefers-color-scheme` counts as `auto`,
  and any other as `light`.

Only a comment at the very start of the file is read.

## Light and dark

To follow the system setting, set the light values on `:root`, restate the colours inside
`@media (prefers-color-scheme: dark)`, and add `color-scheme: light dark;` to `:root` so
checkboxes and scroll bars match. A light-only or dark-only theme sets `color-scheme: light;` or
`color-scheme: dark;`.

Printing always uses a light palette, whatever the theme.

## Increase Contrast

When the Mac's Increase Contrast setting is on (System Settings › Accessibility › Display), the
page matches `@media (prefers-contrast: more)`. The System theme uses it to take the High Contrast
theme's text colours (`--mdp-color-text`, `--mdp-color-text-secondary`, `--mdp-color-heading`,
`--mdp-color-notice-text`, `--mdp-code-text`) and its border colour (`--mdp-color-border`, which
also draws rules), light and dark. The High Contrast theme is the same either way.

Your own theme is unaffected unless it opts in the same way. Put the contrast blocks after the dark
block, so they win over it:

```css
@media (prefers-contrast: more) {
    :root {
        --mdp-color-text: #000000;
        --mdp-color-border: #595959;
    }
}
@media (prefers-contrast: more) and (prefers-color-scheme: dark) {
    :root {
        --mdp-color-text: #ffffff;
        --mdp-color-border: #a6a6a6;
    }
}
```

## The variables

Set them on `:root`. Any you leave out get a light default. A dark theme, or the dark variant
of an `auto` theme, should therefore set every colour variable, or light defaults will show
through on a dark page.

Type and measure:

| Variable | What it sets |
| --- | --- |
| `--mdp-font-body` | Typeface for body text, lists, tables and notices. |
| `--mdp-font-heading` | Typeface for headings. |
| `--mdp-font-mono` | Typeface for code, inline code and keys. |
| `--mdp-font-size` | Base text size (for example `16px`); everything else scales from it. |
| `--mdp-line-height` | Line height of body text (for example `1.6`). |
| `--mdp-content-width` | Widest the text column grows (for example `44rem`). |

Page colours:

| Variable | What it colours |
| --- | --- |
| `--mdp-color-background` | The page behind the text. |
| `--mdp-color-text` | Body text. |
| `--mdp-color-text-secondary` | Quieter text: block quotes, list markers, struck text, the sixth-level heading, image placeholders. |
| `--mdp-color-heading` | Headings, table header text and summaries. |
| `--mdp-color-link` | Links and their underline. |
| `--mdp-color-accent` | Focus rings, checkboxes and highlighted (`mark`) text. |
| `--mdp-color-border` | Rules, table and block borders, the quote bar. |
| `--mdp-color-selection` | Selected text. |
| `--mdp-color-code-background` | Behind code blocks, inline code and keys. |
| `--mdp-color-table-header` | Behind table header cells. |
| `--mdp-color-table-stripe` | Behind every other table row. |
| `--mdp-color-notice-background` | Behind the brief notice at the top of the window and the remote images bar. |
| `--mdp-color-notice-text` | Text of that notice and bar. |

Code colours (highlighting groups related kinds onto each):

| Variable | What it colours |
| --- | --- |
| `--mdp-code-text` | Plain code, operators and punctuation. |
| `--mdp-code-keyword` | Keywords, markup tags and documentation tags. |
| `--mdp-code-string` | Strings, regular expressions and escapes. |
| `--mdp-code-comment` | Comments and quotes. |
| `--mdp-code-number` | Numbers, literals such as `true` and `nil`, symbols. |
| `--mdp-code-type` | Types, built-ins, class names and CSS selectors. |
| `--mdp-code-function` | Function names, titles and section headings. |
| `--mdp-code-variable` | Variables, parameters, attributes and properties. |
| `--mdp-code-meta` | Preprocessor lines, annotations such as `@MainActor`, list bullets. |
| `--mdp-code-addition` | Added lines in a diff (also tints their background). |
| `--mdp-code-deletion` | Removed lines in a diff (also tints their background). |

The words of the notice and of the remote images bar are drawn as generated content
(`content: attr(data-text)` on `#mdp-notice::before`, `#mdp-remote-images span::before` and
`#mdp-remote-images button::before`), so that Find does not land on them. A theme that sets `content` on any of
those replaces the words; style them with the variables above instead.

## An example

```css
/* @name Ink @appearance auto */
:root {
    color-scheme: light dark;
    --mdp-font-body: "Avenir Next", sans-serif;
    --mdp-color-background: #fbfbf8;
    --mdp-color-text: #22252a;
    --mdp-color-link: #2457a6;
}
@media (prefers-color-scheme: dark) {
    :root {
        --mdp-color-background: #17181b;
        --mdp-color-text: #e4e4e0;
        --mdp-color-link: #8db4f0;
    }
}
```

The built-in themes in the app's resources (`Themes/system.css`, `github.css`, `reading.css`,
`high-contrast.css`) set every variable and are good starting points.
