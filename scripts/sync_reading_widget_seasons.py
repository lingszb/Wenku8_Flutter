#!/usr/bin/env python3
"""Build widget-sized derivatives of the four approved report illustrations."""

from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
for season in ('spring', 'summer', 'autumn', 'winter'):
    source = ROOT / f'assets/report/char_season_{season}.webp'
    with Image.open(source) as image:
        image = image.convert('RGB')
        image.thumbnail((720, 405), Image.Resampling.LANCZOS)
        image.save(ROOT / 'android/app/src/main/res/drawable-nodpi' / f'widget_season_{season}.webp', format='WEBP', quality=90, method=6)
    print(season)
