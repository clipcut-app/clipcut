# Golden pictures

`GoldenFrameTests.swift` draws each scene on the GPU and compares the frame with the
PNG of the same name here. A pixel differs when its colour is more than ΔE 2 (CIELAB,
1976) from the picture's, which is about the smallest difference people notice. One
pixel that differs fails the test.

When a test fails it writes three pictures to `.build/golden-failures`, or to the
folder named by `CLIPCUT_GOLDEN_FAILURES`:

- `<scene>.actual.png`: the frame that was drawn,
- `<scene>.expected.png`: the golden picture,
- `<scene>.diff.png`: the golden picture in grey with every pixel that differs in red.

On CI the same pictures are kept as the `golden-failures` artifact of the run, and the
log of the failed job has each drawn frame in base64.

## Recording new pictures

When a change to the look is meant, record the scenes that fail and commit the PNGs:

```sh
CLIPCUT_RECORD_GOLDENS=1 swift test --filter frameMatchesItsGoldenPicture
```

Only pictures that differ are rewritten, and the run fails for each one it rewrites, so
run the tests once more without the variable. Look at each new picture before
committing it, and say in the pull request what changed and why.

To add a scene, add a case to `GoldenScene` and record its picture the same way.
