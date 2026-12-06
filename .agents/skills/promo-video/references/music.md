# Music

For a clip or landscape video the maintainer wants posted with music. You
cannot hear the result: pick by what a track's page says, check by numbers,
and leave the choice by ear to the maintainer.

Work under `build/promo-media/<feature>/source/music/`.

## 1. Collect tracks

Take CC0 tracks from OpenGameArt.org, most favourited first:

```text
https://opengameart.org/art-search-advanced?keys=&field_art_type_tid[]=12&field_art_licenses_tid[]=4&sort_by=count&sort_order=DESC
```

Choose two or three that differ in feel, going by each page's description and
tags. For each, save in `<track>/` the audio file and a copy of its page, where
"License(s): CC0" can be read, and add its row to `README.md`: folder, track,
author, page.

Done when two or three tracks each have their file, their licence page and
their row.

## 2. Mix

```sh
scripts/promo-landscape.py music <video> <track file> <video name>-music-<track>.mp4
```

The picture is copied unchanged. The level printed every 2 s shows a quiet
intro as first values well under the rest: move `--start` past it.

Done when every track has a version as long as the video at about -16 LUFS.

## 3. Hand the choice over

Report each version with its track's feel in its page's words, and state that
they were chosen by description and level, unheard. Name the version the
maintainer picks in the feature's README and in the post.

Done when the maintainer has picked a version and the README names it.
