# TextReplace

Replaces text in messages you send. The rules are one option, `find=>replace` with `|` between them:

    brb=>be right back|omw=>on my way

Each message gets a space on both sides first, as in Vencord, so ` u => you ` only changes whole
words. `\n` in a replacement is a new line.

Regexes are a second option, written as in JavaScript and applied after the others:

    /\bu\b/gi=>you|/(\d+) ?eur/g=>€$1

Flags are `g` (every match, not only the first), `i`, `m` and `s`; a `/` inside needs a `\` before it.
Replacements can use `$1`, `$<name>`, `$&`, `` $` ``, `$'` and `$$`. A regex with a mistake in it is
skipped and named in Helicord's log.

Ported from Vencord's `src/plugins/textReplace`. Not ported: "only if includes", the rule editor, and
messages you edit.

Uses: `edit_message` and `options_changed`.
