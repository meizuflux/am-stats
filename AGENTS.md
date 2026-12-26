# AGENTS.md

Guidance for coding agents and Orca orchestration workers in `am-stats`.

## Repository & privacy

- **Layout:** `macos/Sources/ListeningHistory/` (Swift/AppKit + Metal macOS app), `macos/MusicLibraryBridge/` (local artwork bridge), `analysis/amstats/` (offline Python 3.13 pipeline via `uv`), `macos/Tests/`, and `analysis/tests/`.
- **Privacy (hard rule):** `temp/` and `analysis/local/` hold private user exports and outputs (gitignored). Never commit, log, or paste personal rows, track/artist names, or identifiers. Tests must use synthetic fixtures only, and external network lookups require explicit opt-in.
- **Commands:**
  - Focused tests: `env PYTHONPATH=analysis uv run --project analysis --extra ml python -m unittest <module>` or `swift test --package-path macos --filter <TestName>`
  - Suites: `just test-python`, `just test-swift`, `just test-bridge`, `just privacy`
  - Full offline gate: `just check`

## Testing & command safety

- **Build defaults:** Use incremental debug builds and focused debug tests by default, reusing existing build artifacts. Reserve release or production builds for explicit requests, packaging or distribution, or a specific release-only issue. Keep `just check` at integration gates. Full test runs do not require release builds.
- **Verify before reporting:** Run focused tests covering your changes and report the exact commands and pass/fail results. Syntax-only checks (`swiftc -parse`, `py_compile`) do not count as verification. Run the full `just check` suite once at integration gates rather than concurrently across every worktree.
- **Real regression tests:** New regression tests must fail on the old buggy behavior and pass after the fix — no tautological, mock-only, or unreachable assertions. Report unowned or stale failing tests as blockers instead of editing or hiding them.
- **Coverage balance:** Keep comprehensive tests for analysis, parsing, data integrity, and calculations. Prefer focused UI tests for behavior, accessibility, navigation, and regressions over brittle presentation duplicates; document tradeoffs before removing unique coverage.
- **Resource & user safety:** Batch edits before testing, wrap long test/build commands with a timeout, and watch memory for runaway loops. Avoid `just dev`, repeated app launches, or visual captures during routine implementation; batch interactive checks at explicit checkpoints.

## Git & parallel ownership

- **Disjoint scope:** Parallelize only independent areas with one owner per file or directory (e.g., Python pipeline vs. Swift data layer). Never run overlapping UI/design streams in parallel worktrees — integrate one before starting the next.
- **Protect concurrent edits:** Preserve other agents' uncommitted and staged changes. Stage explicit owned paths only, inspect `git diff --cached --name-only`, and never run `git add -A` or `git add .`. If another worker's edits appear in a file you own, stop and report the overlap instead of overwriting it.
- **Worktree hygiene:** Reuse worktrees and build artifacts while iterating; remove finished worktrees once integrated or abandoned.

## Orchestration & model budget

Preserve the role split below even if model names change.

| Role | Default model | Scope & boundaries |
|---|---|---|
| **Coordinator / planner** | Astra (`gpt-6.3-astra` via Codex) | Write short `PLAN.md` (6–8 tasks with file ownership & acceptance checks), resolve blockers, decide merges. Keep sessions short; never poll or ingest full logs/transcripts. |
| **Smart worker / reviewer** | Helium (`gemini-helium` via Antigravity) | Take 1–2 hard, ambiguous, or risky tasks; root-cause failures; review integrated diffs. Do not spend on mechanical renames or boilerplate. |
| **Implementer** | DeepSeek (`deepseek-v4.1-flash` via `opencode-go`) | Fresh session per small, bounded, low-ambiguity task with exact files and acceptance tests. Never hand open-ended audits or redesigns. |

### Budget & wave rules

- **Concurrency cap:** Up to **6 active agents total** — 1 coordinator, 1 smart worker/reviewer, and **up to 4 DeepSeek implementers** in parallel when split across genuinely independent features/areas (disjoint files/directories). Do not pile 6–8 agents onto one task or overlapping UI files; queue dependent work in waves.
- **Quota floor:** Stop starting new tasks at **90%** of any provider 5-hour window; checkpoint the plan and wait for reset. Reserve smart-model capacity for integration and review, and never hand the coordinator role to DeepSeek mid-run.
- **Worker stop rule:** Stop and escalate if tests fail twice without new information, edits exceed the task's file/line budget, or a DeepSeek session approaches ~40–50 messages.
- **Wave loop:** Plan tasks with explicit file ownership → launch up to 4 independent DeepSeek tasks (+ optional Helium) → integrate, run `just check` once at the gate, and have Helium review the diff → launch the next wave only after the gate passes.
- **Compact context & doc hygiene:** Keep active run state in a single temporary `PLAN.md` (not chat history) and delete handoff/plan markdown files once their wave is integrated. Escalate failures with the exact command, minimal failing output, and diff only — cached input tokens still count toward quotas and rate limits.

## Orca worker contract

- Finish every dispatched task with **exactly one `worker_done`** reporting: what changed, files touched, exact commands/tests run, and any blockers.
- If a decision is missing, ask via `orca orchestration ask` and end your turn until it replies. Never stop silently or claim completion while waiting.
- If an Orca CLI call fails, follow its printed recovery and reuse any request ID it names; never blindly retry or send `worker_done` twice.
