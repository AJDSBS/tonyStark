# Test fixtures

The macOS tests that run the real MediaPipe hand and face trackers use four photographs from Google's public
MediaPipe asset bucket, `https://storage.googleapis.com/mediapipe-assets/`. They are downloaded by
`scripts/fetch-fixtures.sh` into `vendor/fixtures/` and checked against pinned SHA-256 hashes. They are
not committed here.

| File | Used for |
| --- | --- |
| `pointing_up.jpg` | A pointing hand: the pose, the cursor and arming tests |
| `fist.jpg` | A fist that must never read as a point or move the cursor |
| `right_hands.jpg` | Two hands in one frame |
| `portrait.jpg` | A frontal face: 478 face landmarks, both irises, the head-pose matrix and iris depth |

The MediaPipe repository publishes these as test assets under the Apache License 2.0. The individual
photographs carry no separate license notice that we could find, so this repository does not redistribute
them. The video the tests decode is built from these stills at run time with AVAssetWriter and deleted
afterwards. It is a still image held for each pose, so it proves decoding, timestamps, and the tracker's
output on real pixels, but it does not contain real hand motion.
