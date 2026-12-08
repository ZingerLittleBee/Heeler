# Music

For a clip or landscape video the maintainer wants posted with music. You
cannot hear the result: pick by what a track's page says, check by numbers,
and leave the choice by ear to the maintainer.

Work under `build/promo-media/<feature>/source/music/`.

## 1. Collect tracks

Every earlier promo lists the tracks it mixed in
`build/promo-media/*/source/music/README.md`. Take tracks that appear in none of
them, preferring authors that appear in none of them either. A
`music-candidates/README.md` beside one lists unused tracks with the reason each
was passed over: take one only when its reason does not apply to this video and
was not its licence.

Search these sources, past the first page of each one's most favourited:

- OpenGameArt.org, music under CC0:
  `https://opengameart.org/art-search-advanced?keys=&field_art_type_tid[]=12&field_art_licenses_tid[]=4`,
  adding `&sort_by=count` (favourites) or `&sort_by=created` (newest), and
  genre words in `keys=`. Prefer standalone tracks to game loops.
- Free Music Archive, License filter "Public Domain", keeping tracks whose own
  page says CC0.
- Freesound, filtered to Creative Commons 0.
- Mixkit, whose music all carries the Mixkit Stock Music Free License (social
  video posts and online ads, no credit); its terms are at
  `https://mixkit.co/license/modal/musicFree/`.

A track qualifies when:

- its own page states CC0, or a licence that allows commercial use, ads
  included, in videos on any social platform with no credit (an album page can
  mix licences);
- it runs long enough to cover the video from where its full beat starts.

Choose two or three that differ in feel, going by each page's description and
tags. For each, save in `<track>/` the audio file, a copy of the page that names
its licence and, for a licence other than CC0, a copy of its terms. Add its row
to `README.md`: folder, track, author, licence, page.

Done when two or three qualifying tracks that appear in no earlier
`music/README.md` each have their file, their saved licence and their row.

## 2. Mix

```sh
scripts/promo-landscape.py music <video> <track file> <video name>-music-<track>.mp4
```

The picture is copied unchanged. The level printed every 2 s shows a quiet
intro as first values well under the rest: move `--start` past it.

Done when every track has a version as long as the video at about -16 LUFS.

## 3. Hand the choice over

Report each version with its track's feel in its page's words and any condition
of its licence, and state that they were chosen by description and level,
unheard. Name the version the maintainer picks in the feature's README and in
the post.

Done when the maintainer has picked a version and the README names it.
