# Localization

Heeler ships English, the source language, plus Japanese, Simplified Chinese
and Traditional Chinese. `Sources/Heeler/Resources/Localizable.xcstrings` holds
the app's text and `InfoPlist.xcstrings` its permission prompts. The widget and
notification-service extensions each keep a copy of the keys they use, in
their own `Resources/Localizable.xcstrings`.

## What gets localized

- SwiftUI literals (`Text("…")`, `Button("…")`) localize themselves. Any other
  text a person sees is created with `String(localized:)` where the value is
  made, one whole sentence per key, with placeholders for what varies. A
  sentence is always one key: pieces localized separately cannot be reordered
  by a translator.
- A string that is matched, looked up, persisted, typed into a program or sent
  over a protocol stays a plain literal. When one value is both shown and
  compared, logic keeps a stable token or enum and only the shown form is
  localized.
- Agent content, program names, commands and paths keep their original form.
  Developer text (crash messages, logs, previews) stays in English.

## Adding or changing text

1. Create display text as a SwiftUI literal or `String(localized:)` where the
   value is made. Add a `comment` when the English alone does not say where the
   text shows or what a placeholder holds.
2. Word it so a translator needs only the catalog:
   - A count is an argument of the key (`"\(files) files"`). English's
     singular goes in that key's `en` plural variation (`one`: `%lld file`)
     rather than an `n == 1` branch in code.
   - Close a sentence with `asSentence`, test for a closing mark with
     `endsSentence`, join short phrases with `joinedAsPhrases()`, and set
     whole sentences side by side with `joinedAsSentences()`, which leaves
     out the space after a full-width mark
     ([LocalizedPhrasing](../../../../Packages/HeelerKit/Sources/HeelerCore/Support/LocalizedPhrasing.swift)).
     Durations, dates and numbers use Foundation format styles.
   - When one English word means two things, such as the Agent status Done
     and a Done button, one of them gets its own key:
     `String(localized: "Agent status Done", defaultValue: "Done")`.
3. Build, then sync the catalogs. Only Xcode's IDE updates
   `Localizable.xcstrings` on build; a command-line build needs the sync.

   ```sh
   python3 scripts/check-localizations.py --sync build/DerivedData-simulator
   ```

   It runs Xcode's `xcstringstool sync`: it adds the keys code uses, marks keys
   no code uses `stale` (delete those entries), copies comments and default
   values from code, and marks a translation `needs_review` when its English
   changes (check it, then set it back to `translated`). It then copies the
   keys each extension uses from the main catalog into the extension's
   catalog, reports how many keys each language still shows in English
   (`--list <language>` names them), and fails on stale keys, on a translation
   whose format specifiers or leading/trailing whitespace differ from the
   English, on a plural/count key or permission prompt missing in a shipped
   language, and on an extension copy that no longer matches the main catalog.
4. After translating, run `--sync-extensions` again without a path, so the
   extensions' copies pick up the new values.

## Translating

Edit only catalog values: `localizations.<language>.stringUnit`, with
`state` set to `translated`.

- Keep every format specifier of the English text with its type. Reorder with
  positional forms (`%2$@ の %1$lld 個`), numbering every specifier in that
  value.
- Keep leading and trailing whitespace; such a value sits beside other text.
- A language with plural forms gives a count key `variations.plural` in its own
  localization; one without them uses a single `stringUnit`.
- Leave `shouldTranslate: false` keys alone. They are matched against what
  other programs print.
- A count key lands with every shipped language's value: a language without
  its value shows the key itself. Other keys may show English until a later
  translation.
