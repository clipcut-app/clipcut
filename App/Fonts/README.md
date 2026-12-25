# Fonts

ClipCut's two typefaces, copied unchanged into `ClipCut.app/Contents/Resources/Fonts`
by `scripts/build-app.sh`. The app builds each face straight from its bundled file,
so a copy installed on the Mac is never used and nothing is registered with the system.

| File | Typeface | License | Source |
| --- | --- | --- | --- |
| `SchibstedGrotesk-Variable.ttf` | Schibsted Grotesk, weights 400 to 900 | SIL Open Font License 1.1, `OFL-SchibstedGrotesk.txt` | `ofl/schibstedgrotesk/SchibstedGrotesk[wght].ttf` in [google/fonts](https://github.com/google/fonts) |
| `MartianMono-Variable.ttf` | Martian Mono, weights 100 to 800, widths 75 to 112.5 | SIL Open Font License 1.1, `OFL-MartianMono.txt` | `ofl/martianmono/MartianMono[wdth,wght].ttf` in [google/fonts](https://github.com/google/fonts) |

SHA-256, matching google/fonts at `ba5b6e57f9ba`:

```
6ceeadf6be8e1fd7687011c7fa38ed0edd1abe967a0b73d97caec183552e823d  SchibstedGrotesk-Variable.ttf
c3467843ec1c2574b05fbcfd7147c7bfbcf63ddca8fc2bcb9d117f1bfb1b22e7  MartianMono-Variable.ttf
3b4f3063b6ac7c1e403e2c4a5e8ef3a58190ff83ed7b15af66511858699139ce  OFL-SchibstedGrotesk.txt
ddafd2c3f37ef1d83ef284ca63e159befd3820850c5e9eded14ca52eee92c256  OFL-MartianMono.txt
```

Martian Mono's default instance is its SemiExpanded width (112.5), so its PostScript
name is `MartianMono-SemiExpandedRegular`, not "Martian Mono". The design uses the
normal width, 100, like every named instance in the file, so the app sets `wdth` to 100
on every Martian Mono style.

`scripts/check-app.sh` checks the files against the hashes above.
