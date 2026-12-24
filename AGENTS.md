# AGENTS.md

Guidance for coding agents and orchestration workers in this repository.

## Orchestration and model budget

These rules come from the Dec 23–24, 2026 Orca orchestration run. In ~5.5 hours it
burned ~1.95B tokens across ~12.5k events: 90% on DeepSeek, with ~162k prompt
tokens per request and many 100–200+ message sessions. All Codex and Antigravity
5-hour windows hit 100% by ~02:22, the orchestrator was handed off to DeepSeek
max, and the OpenCode weekly window ended at ~50% (5-hour window 99% at 04:30).
The bottleneck was concurrency and scope, not model choice alone.

### Hard limits

- **Cap active agents at 3–4 total:** 1 orchestrator/planner, 1 smart
  worker/reviewer, and **at most 2 DeepSeek implementers** in parallel.
- **Do not fan out 10+ agents in one wave.** Queue work in an Orca orchestration
  task DAG with dependencies and decision gates.
- **Stop at 70–75% of any provider 5-hour window.** Finish the current task,
  checkpoint the plan, and wait for the reset. Do not drain a window to 100%.
- **Protect smart-model capacity.** Reserve at least one Codex/Antigravity
  5-hour window for integration, debugging, and final review. Do not let
  implementation consume all smart quota before review.
- **Do not switch the orchestrator role to DeepSeek mid-run.** If the
  coordinator hits a cap, checkpoint the plan and wait for reset with a compact
  handoff, rather than falling back to a long-lived cheap-model chat.

### Model roles

If model names change, preserve the role split rather than the exact names.

- **Coordinator / planner — Astra (`gpt-6.3-astra` via Codex):**
  - Produce a short `PLAN.md` with task IDs, file ownership, acceptance checks,
    and risk notes. Read only what is needed.
  - Handle blockers, ambiguous requirements, and final merge decisions.
  - Keep sessions short. Do not poll worker status or read full logs/transcripts
    in the coordinator context; workers return concise summaries and diffs.
- **Smart worker / reviewer — Helium (`gemini-helium` / `gemini-4-helium` via
  Antigravity):**
  - Take the 1–2 genuinely hard, ambiguous, or risky tasks; root-cause failures;
    review integrated diffs.
  - Do not spend Helium turns on mechanical renames, formatting, or boilerplate.
- **Implementer — DeepSeek (`deepseek-v4.1-flash` via `opencode-go`):**
  - Use only for small, well-specified, low-ambiguity tasks with exact files,
    functions, and acceptance tests.
  - Start a **fresh session per task**. Never give DeepSeek an open-ended
    "add dark mode", "UX audit", or "redesign" prompt; split those into a plan
    and bounded implementation tasks first.
  - Include a stop rule: if more than a small file/line budget is touched, or
    tests fail twice, stop and report instead of looping.
  - If a DeepSeek session passes roughly 40–50 messages, stop it and either
    re-split the task or escalate the summary to Helium/Astra.

### Scope and ownership

- Parallelize only **independent areas** with disjoint ownership (for example,
  Python pipeline vs Swift data layer vs docs). One owner per file/directory.
- Never run multiple overlapping UI/design/redesign streams in separate
  worktrees. One UI stream at a time; integrate it before starting the next.
- Prefer fewer, higher-value tasks over launching agents for every idea.
- Put shared state in `PLAN.md` and concise handoff files, not in chat history.
  Workers report: what changed, files touched, commands/tests run, blockers.
- Avoid re-sending full logs, large diffs, or full transcripts in prompts. Keep
  contexts small and fresh; long cached contexts still consume quota and degrade
  quality.

### Recommended loop

1. **Plan:** Astra writes a 6–8 task `PLAN.md` with file ownership and acceptance
   checks. Check current quota readings first; schedule heavy waves just after
   resets when possible.
2. **Execute a small wave:** launch at most 2 DeepSeek implementers on the next
   independent tasks; one Helium worker may take the risky task or review.
3. **Gate:** integrate the wave, run the relevant tests **once** at the gate,
   and have Helium review the diff. Do not have every worker run full builds or
   the entire test suite.
4. **Repeat:** only after the gate passes, launch the next wave.
5. **Escalate:** send failed checks to Helium/Astra with the minimal failing
   output, exact command, and diff — not the full worker transcript.

### Command safety

- Batch related edits and run focused tests at a meaningful checkpoint, rather
  than rebuilding or rerunning tests after every small change. Run the full
  `just check` suite once at an integration gate when warranted.
- Avoid `just dev`, repeated app launches, and visual captures during routine
  implementation. They can interrupt the user. Run interactive or visual
  checks only when needed for the change, and batch them at a checkpoint.
- Keep comprehensive coverage for analysis, parsing, data integrity, and
  calculations. Prefer focused UI tests for meaningful behavior, accessibility,
  navigation, and regressions over tests that duplicate implementation details
  or repeatedly exercise the same presentation. Do not remove unique coverage
  without documenting the tradeoff.
- Record useful test failures, repeated runs, runtime, and user interruptions
  when evaluating whether a check should remain in the regular workflow.
- Wrap long test/build commands with a timeout and watch memory. Do not let a
  single test run unbounded (the `import-flow` `ImportResolutionTests`
  `RepoRootResolver.walkUp` loop previously ballooned to ~45 GB and drove 30+ GB
  of swap).
- Run `swift test`/pytest at orchestration gates, not simultaneously in every
  worktree. Reuse worktrees/build artifacts instead of creating and deleting
  worktrees for every attempt.
- Keep Orca/agent storage and worktrees clean between waves; remove finished
  worktrees when their changes are integrated or abandoned.

### Failure modes to avoid

- Open-ended prompts handed to cheap models.
- 10+ concurrent agents editing overlapping areas.
- Long-running orchestrator/worker chats that keep accumulating context.
- Consuming all smart-model quota before integration and review.
- Retrying failing tests or agents without new information.
- Treating "cached input tokens" as free: cache reads dominate token counts and
  still drive quotas, rate windows, and system load.
