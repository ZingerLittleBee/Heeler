# Landscape framing

A full-screen clip shows small in a landscape feed such as X.
`scripts/promo-landscape.py` plays a reviewed clip inside a drawn phone on the
right of a 1920x1080 field, shows a card of text on the left for each feature,
and moves its view over the phone to where that feature happens. Its `--help`
lists the spec's fields.

Work under `build/promo-media/<feature>/landscape/`: the video and poster at
the top, the spec and review sheets in `source/`.

## 1. Measure the clip

A still is a stretch of the clip where nothing on screen changes. List them:

```sh
ffmpeg -i <clip> -vf freezedetect=n=0.00005:d=0.3 -map 0:v -f null - 2>&1 | grep freeze_
```

Then, from the clip's frames at each tap and each result, note which part of
the screen every feature uses, with the keyboard up and with it down.

Done when each feature has its first and last moment in clip seconds, the part
of the screen it needs, and the stills around it.

## 2. Write the spec

`source/landscape.json`, times in clip seconds.

- **Cards**: an opening headline, one card per feature (a kicker such as
  `01 / 03`, the feature's name, one sentence) and a closing card. Take the
  words from the post. A card is read alone, so name its subject where the
  post says "it".
- **Timing**: a `lead_in` of about 1.5 s keeps the headline on screen for 2 s.
  A feature's card enters as its first screen appears. Its last result stays
  1 s before the closing card, which holds at least 1 s.
- **Views**: zoom 1, the whole phone, under the headline and the closing card.
  For a feature, the largest zoom up to 1.4 that keeps everything it needs in
  frame from one anchor, top or bottom. A move finishes before the next tap
  lands.
- **Length**: within a second of the clip. `drops` inside stills pay for the
  lead-in.
- **Accents**: one per feature from `MOCKUPS` in
  `output/app-store/iphone-6.9/compose_mockups.py`, and a neutral gray for the
  headline and the closing card.

Done when `sheet`, at the middle of every card and at every result, shows the
text clear of the phone and the feature's part of the screen in frame.

## 3. Render and review

`render` verifies each drop before encoding and fails if any cut has 10 or more
pixels differing by more than 24 levels between the frame before the drop and
the frame after it (`scripts/promo-landscape.py check <spec>` runs that gate
alone). Move a failing drop to a later still, then render the video without
audio. Review the encoded file: tile its frames with ffmpeg, one a second over
the whole length, then every 0.05 s across each card change:

```sh
ffmpeg -ss <start> -t 1.4 -i <video> -vf "fps=20,scale=480:-1,tile=4x7" -frames:v 1 <sheet.png>
```

The video passes when:

- `check` / `render` passes every drop cut (`<10` pixels `>24` levels apart).
- At each card change the old text is gone before the new text arrives.
- Every tap marker and every result a card names is in frame.

Done when the encoded file passes.
