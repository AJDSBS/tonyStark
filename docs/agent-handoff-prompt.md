# Starting a new agent session

Paste this as the first message of a new coding-agent session (Claude Code with Opus/Sonnet recommended, run from `~/Code/tonyStark` on the Mac so it can build, test and run the unattended lane itself).

```text
You're taking over Tony Stark (github.com/AJDSBS/tonyStark, branch main) as its lead engineer. Before anything else, read AGENTS.md, then docs/captain-handoff.md and README.md. AGENTS.md is your standing brief: follow how I want you to work (full autonomy, short replies, main is the working branch, merge your own PRs once CI is green) and keep it up to date as things change.

Then:
1. git pull, and from macos/ run `swift test` to confirm a clean baseline.
2. Reply in 5 bullets max: current state, the open items in priority order, and what you're doing first.
```
