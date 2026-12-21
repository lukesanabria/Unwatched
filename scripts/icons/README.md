# App icon sources

- `icon-square.jpg`: iPhone, iPad and Mac icon (`Unwatched/Unwatched/Icons/AppIcon.icon`).
- `icon-tv-wide.jpg`: tvOS layered icon and Top Shelf images
  (`Unwatched/tvOS/Assets.xcassets/App Icon & Top Shelf Image.brandassets`).

`make_icons.py` regenerates every size. It splits the TV from the sage background (back layer:
background with a soft shadow, extended to the 5:3 and Top Shelf shapes rather than stretched;
front layer: the TV with transparency).

    python3 -m venv /tmp/iconvenv && /tmp/iconvenv/bin/pip install pillow numpy scipy
    /tmp/iconvenv/bin/python scripts/icons/make_icons.py scripts/icons/icon-square.jpg scripts/icons/icon-tv-wide.jpg /tmp/icons

Then copy the files from `/tmp/icons` over the ones in the asset catalogs (same names as in the
catalogs' Contents.json). The theme-colour alternate icons in `Icons/Release` are still upstream's.
