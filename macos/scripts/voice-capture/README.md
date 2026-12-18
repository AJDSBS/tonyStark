# Tony Stark voice recording kit

You only need the attached `record-tonystark-voice.sh` file, your Mac's Terminal, and the installed Xcode command-line compiler. No app install, repo checkout, account, or network is used by the recorder.

1. Save `record-tonystark-voice.sh` to Downloads. **Quit Tony Stark and any other assistant that might act on a spoken command.** Open Terminal and run:

   ```bash
   cd ~/Downloads
   /bin/bash ./record-tonystark-voice.sh --session 1
   ```

2. Read the consent notice and type `YES` if you agree. Allow microphone access if macOS asks. Use the default input you would normally use for Tony Stark (System Settings → Sound → Input). There are 10 enrollment reads and 60 short commands in blocks of quiet, background noise, and about 2 m away. A fan is preferable; if you use music, use wordless music and don't record bystanders. Plan for about 12–18 minutes per sitting.
3. On each prompt, press Enter to start, wait for **Speak now**, and read it once naturally. After **Stop**, press Enter to keep, `r` to re-record, or `s` to skip. If flagged, try again rather than keeping it. Type `q` to save a ZIP and stop. If interrupted, rerun the same command; it skips clean takes already saved and offers skipped or flagged prompts again. Change the distance/noise when asked.
4. If possible, run this on a different day or at a different time, with the same Mac and usual mic:

   ```bash
   cd ~/Downloads
   /bin/bash ./record-tonystark-voice.sh --session 2
   ```

5. **Optional:** If a second person wants to help and explicitly consents, have them type their own consent and read the prompts:

   ```bash
   cd ~/Downloads
   /bin/bash ./record-tonystark-voice.sh --session 1 --speaker other
   ```

   They can optionally repeat with `--session 2`. Use the same second speaker both times. Don't substitute other people or use a recording of someone.

When you finish (or type `q`), Terminal prints the exact ZIP path and an `open -R` command. Paste that command into Terminal to reveal the ZIP in Finder. Recordings and archives stay in `~/tonystark-voice-capture`, outside iCloud Desktop and Documents. **Send the latest ZIP privately to Arav (not via GitHub)** after checking that everyone recorded agrees to share it for this evaluation. That ZIP contains all kept takes from both sittings and the optional speaker; send only the newest one. Nothing is uploaded automatically. You can delete the capture folder when you no longer need to resume or keep the recordings. Do not share the ZIP publicly.

### Evaluator: prepare the corpus and embeddings

From the checkout's `macos` directory, after receiving the ZIP (substitute its actual local path and use the existing offline evaluation Python environment for the embedding command):

```bash
python3 scripts/voice-capture/ingest-voice-capture.py "$HOME/Downloads/tonystark-voice-YYYY-MM-DD.zip" \
  --out .build/voice-capture/corpus
.build/owner-voice/venv/bin/python scripts/voice/eval-ecapa.py \
  --corpus .build/voice-capture/corpus --out .build/voice-capture/embeddings.json
.build/release/tonystark-bench --suite voice --corpus .build/voice-capture/corpus \
  --embeddings .build/voice-capture/embeddings.json --out .build/voice-capture/results --quiet
```

The importer requires the ten clean session-1 enrollment prompts and at least one usable owner command across the two sittings. It reports quality exclusions and reuses session-1 enrollment in each sitting with usable commands; session-2 enrollment audio stays in the ZIP for a separate experiment. Session 1 is development and session 2 can provide a different-sitting holdout of the **same owner**. This pilot is not speaker-disjoint. Read speaker-only FRR where there are owner commands and raw impostor counts where there are optional second-speaker clips. Wake/command timings are estimates, so do not use this corpus for pipeline, ASR, replay or hard-impostor claims, or invoke the synthetic CI gates on it.
