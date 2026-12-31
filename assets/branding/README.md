# Little Limits brand

The Little Limits mascot is a plush pocket gauge. Its honey knit rim, cream fleece face, bead eyes, rosy cheeks and stitched smile follow Cosette’s plush illustrations. The coral needle points to the low end of the dial.

## App icons

The four 1024 px PNGs in `app-icon/artwork/` extend to all four edges. Paper fades from cream (#FFF8EC) to butter (#F7E8C8). Night fades from plum (#221D34) to deep indigo (#171324). Both use the same gauge. The small versions use three thick ticks, larger eyes and a bolder smile for 16 and 32 px.

- Icon Composer uses `paper.png` and `night.png` as `limits.png` and `limits-dark.png` in `Resources/AppIcon.icon/Assets/`. The high-contrast grayscale copy of Night is `limits-tinted.png`.
- Run `scripts/compose_icon_master.sh` on each artwork file to make the masked master of the same name in `app-icon/`. Copy the Paper master to `assets/app-icon.png`. Run `scripts/create_app_icon.sh` with the two Night masters to make `Resources/AppIconNight.icns`.

## Character

The built-in image generator made the gauge, small gauge, waving mascot and blank face. ImageMagick composed the backgrounds and stripped metadata. Both character PNGs in `character/` are 1024 px with transparent backgrounds. The app copies live in `Sources/AIUsageStats/Resources/Character/`.

- `plush-mascot.png` is the waving character, 512 px in the app.
- `gauge-head-blank.png` is the loading face, 384 px in the app. The Models page draws the eyes and coral needle. Reduce Motion holds the needle at the low end.

The banner, social preview, lockups, character sheet, wave and concepts show earlier designs. The wordmark is raster art. Crop or scale the lockup or banner to reuse the lettering.

## Website and earlier artwork

| Name | Hex | Use |
| --- | --- | --- |
| Paper | #FBFAF7 | Light ground: banner, website, the thin line round the figure |
| Night | #1E1E1E | Dark ground: dark lockup, website dark mode |
| Butter accent | #F4DC8A | Website buttons and the gauge arc |
| Accent ink | #7A5600 | Website links and focus on Paper (6.4:1) |
| Ink | #0B0B0B | Words on Paper |
| Off-white | #F4F1EA | Words on Night |

| File | What it is |
| --- | --- |
| `character/wave.png` | The whole character waving on its honey circle on Paper |
| `banner.png` | README banner, 1536 x 768: the November 2 character waving on its butter circle, with the words below |
| `social-preview.png` | 1280 x 640 copy of the banner, for GitHub and link previews |
| `lockup/lockup-light.png`, `lockup-dark.png` | The November 2 icon drawing on its butter circle and the wordmark, 2000 x 500, on Paper and on Night |
| `concepts/` | The five first-round concepts. The owner chose the gauge with the needle low |

## Earlier designs

### November 17, 2026 redraw

One Codex job (the built-in image tool) drew the sheet, the icon, the dark icon, the small icon, the blank icon and the waving picture from `prompts/icon-redo-2026-11-17.md`, with the approved sketch and Lou's and Folio's character sheets and icons attached. Afterwards, with Pillow:

- Every file was saved again with pixels only, with no C2PA, EXIF or text chunks.
- The white line round the small icon's head was thinned to 3 px, as the prompt asks, so it is not a thick sticker border.
- The Night small artwork replaces the small icon's butter ground with #2B2A28.
- The loading picture is `gauge-head-blank.png` cut to the square round the honey circle (centre 507.2, 482.6, radius 448.5 in the 1024 px drawing) and scaled to 384 px. The needle, hub and eyes were measured by comparing the icon with the blank, which is lined up with it: in the 384 px crop the hub is at (0.5181, 0.2000) of the side with radius 0.0290, the needle is 0.1333 long and 0.0229 wide and rests at -113 degrees, and the eyes are at x 0.4511 and 0.6736, y 0.5223, 0.0598 wide and 0.1016 tall. The needle sweeps from -113 to 113 degrees, from the coral end along the dial floor to the other side.

Each picture was checked at full size and at 64, 32 and 16 px. The prompts for pictures no longer shipped are in git history.

### November 2, 2026 redraw

Parker asked for the character, icons, social preview and loading picture in the Little Worker cast style. Two headless Codex jobs (Codex CLI 0.164.0, the built-in image tool) on Parker's M1 Max, each in its own empty folder under `/tmp`. Each prompt was its job file followed by `prompts/cast-style-2026-11-02.md`. Attached with `-i`: Lou's character sheet and pose sheet, Lou at rest, waving and done, the Little Worker GitHub social preview and Mac app icon (all from the Little Worker brand page files), and the October 29 `app-icon/artwork/paper.png`. Job 2 had the new sheet attached first.

- Job 1 drew the sheet. Its needle is long and covers the leftmost tick, so job 2 asked for a short needle that stops before it.
- Job 2 drew the icon, the small icon, rest, wave, walk, the head alone and the blank bust. All were on model on the first try.
- Codex painted the bezel and hoodie warm brown (about #312921) where Lou's are near black. One tone change, the same for every file, fixed that: each pixel darker than 30 percent luminance becomes neutral grey at luminance to the power 1.3, the change fades out between 30 and 55 percent, and lighter colours are unchanged. With ImageMagick 7.1.2: `-fx 'lum=0.299*r+0.587*g+0.114*b; wt=lum<0.30?1:(lum>0.55?0:(0.55-lum)/0.25); wt*pow(lum,1.3)+(1-wt)*u'`.
- The small artwork is the small icon cropped to 894 px round the head, with the Paper corners filled with butter. The Night artwork replaces the Paper ground with #33312E: a flood fill from the corners at 5 percent fuzz, shrunk 1 px and softened 0.8 px, so the soft edges carry no light fringe. Then `scripts/compose_icon_master.sh` for all four and `scripts/create_app_icon.sh` for both `.icns` files.
- The banner, social preview and lockups reuse the October 29 lettering pixel for pixel, cut from the old banner by its darkness. No image model drew any word.
- The loading picture's needle, hub and eyes were measured by comparing the icon with the blank bust, which Codex drew in the same place. In the 384 px crop the hub is at (0.5037, 0.3824) of the side, the ticks sit at -56, -29, 0, 30 and 56 degrees from it, and the needle at rest points at -56 degrees.

Each picture was checked at full size and at 64, 32 and 16 px, and every word of the banner, social preview and lockups was checked.

### October 29, 2026 redraw

One headless Codex job on the M4 (`codex exec`, the built-in image tool) drew six pictures from `prompts/redraw-2026-10-29.md`, with Lou's character sheet from Little Worker, the first version's `app-icon/artwork/paper.png` and `banner.png` attached with `-i`. A script then:

- kept every word of the banner, social preview and lockups exactly as before and put the new character on the same butter circle,
- cropped the small artwork, made the Night artwork by swapping the Paper ground for #33312E, placed all four on the macOS icon grid (824 px body, 185.4 px radius, the same drop shadow as `scripts/compose_icon_master.sh`) and made the website copies,
- and `scripts/create_app_icon.sh` made both `.icns` files on the M4.

Nothing was retouched by hand. Website images changed content, so they have new `-v2` names (see `website/_headers`).

### First version, October 20, 2026

Codex image generation, headless, on October 20, 2026, with Codex CLI 0.163.0. Each job ran in its own empty folder, with the sibling products' art attached as style references:

```sh
codex exec --sandbox workspace-write --skip-git-repo-check -C <empty-folder> \
  -i assets/branding/concepts/gauge-low-icon.png \
  -i <little-ci>/assets/icon.png -i <little-worker>/docs/brand/oauth/app-icon-512.png \
  - < assets/branding/prompts/icon.md
```

- `prompts/concepts.md` made the first round. For each concept, only the character paragraph and the pastel accent changed: gauge on butter yellow, battery on lavender, hourglass on peach, measuring cup on sky blue. The gauge job produced two icons; the second, with the needle low, became its own concept.
- `prompts/icon.md`, `prompts/banner.md`, and `prompts/lockup.md` made the finals, with the chosen concept attached first. The banner job also had the first-round gauge banner and the Little CI banner attached; the lockup job had the Little CI banner.
- The Night icons, the icon grid, and every resized website copy were made with ImageMagick 7.1.2 from these files. Nothing was retouched by hand.

Each output was checked by eye at full size and at 64, 32, and 16 px, and every word was checked for spelling.
