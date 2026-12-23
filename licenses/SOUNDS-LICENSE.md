# Henka bundled sound cues — CC0 1.0 Universal

The six UI sound cues bundled in `flutter_app/android/app/src/main/res/raw/` are **original,
synthesized recordings** created for Henka by `scripts/generate_sounds.py`. No third-party
samples, recordings, melodies, or sample libraries were used.

To the extent possible under law, the Henka Authors have waived all copyright and related or
neighboring rights to these sound recordings under the **Creative Commons CC0 1.0 Universal
Public Domain Dedication**:

<https://creativecommons.org/publicdomain/zero/1.0/>

You may copy, modify, distribute and perform the recordings, including for commercial purposes,
without asking permission.

## Files

| File | Purpose | Bytes | SHA-256 |
|---|---|---:|---|
| `henka_tap.ogg` | Light tap / navigation | 3,504 | `ed1e37d6ae4e4f78b588831d63e2bc8eb03380e65d3e2a1403abcf30a45d5500` |
| `henka_select.ogg` | Selecting a file, format or preset | 3,487 | `3a3bc7609dbad38b0532c2ae8a86b33f963452f536f8e42096b209de1e144406` |
| `henka_start.ogg` | Conversion starts | 3,810 | `347aaa50163266daa20d408b46d30be01bfde879f7c1a80902de75ec90b05b01` |
| `henka_complete.ogg` | Conversion completes | 4,427 | `e485aee0bd076129bd874e0f80f50098bae1099c503c113301ee45db0b82305b` |
| `henka_saved.ogg` | Saved to the user's folder | 3,891 | `a1164a3c03ff4ffc395cbdb0bfdecd7403f6a3760db164b6d88f6c09bf72c9c9` |
| `henka_error.ogg` | Conversion or save error | 3,845 | `7a439320122c2957ebd2c754fbb5046c05d9de5b2bb0d35bb18b8e8129ec2b86` |

## Regeneration

```bash
python3 scripts/generate_sounds.py
```

The generator is deterministic (fixed seeds and timing) and uses `ffmpeg` with `libvorbis` at
quality 1, 32 kHz mono, normalized to −7 dBFS peak. Re-running it produces byte-identical Ogg
files on the pinned ffmpeg build described in the development report.

## Playback

`MainActivity.kt` plays the cues through Android `SoundPool` on the
`USAGE_ASSISTANCE_SONIFICATION` stream. Playback is skipped in silent/vibrate ringer modes, when
the stream is muted/at zero volume, or when another app holds audio focus; cues never overlap.
No network access is involved.
