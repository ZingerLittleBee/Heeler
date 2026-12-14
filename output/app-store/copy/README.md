# App Store listing copy

`promo.txt`, `keywords.txt`, and `description.txt` hold draft `en-US` App Store
Connect listing text for `scripts/store-shots.py asc`:

| File | App Store Connect field | Limit (UTF-16 code units) |
| --- | --- | --- |
| `promo.txt` | `promotionalText` | 170 |
| `keywords.txt` | `keywords` | 100 |
| `description.txt` | `description` | 4000 |

These files match the listing saved for 0.1.28. Its keywords include claude,
code, codex and cli, and the description's first sentence names Claude Code and
Codex. The feature list gained Resume and GitHub in 0.1.26, and in 0.1.28 Host
order, icons and CPU, memory and disk usage, a first prompt for New Agent, Pi
and Oh My Pi Token Usage, SSH certificates, and Duo push or one-time code
sign-in. Apple may reject or edit keywords that name other companies' products,
so if review objects, drop claude, code and codex first. Compare every file
against the live App Store Connect listing before any upload, so store edits
made since are not overwritten.

`python3 scripts/test-store-shots.py` checks these character limits so edits
fail locally before an App Store Connect upload is tried. To preview or apply an
upload when the user asks to update the store listing, run
`python3 scripts/store-shots.py asc --help`; write actions print a plan until
`--apply`.
