# Analysis experiments

This directory holds exploratory, research, benchmark, and independent audit
scripts that are **visibly separated from the production `amstats` import
path**.

## What lives here

- `ml_baselines.py` — cheap deterministic next-track baselines and session KNN.
- `ml_benchmark.py` — deterministic next-track evaluation harness CLI.
- `ml_lifecycle.py` — Kaplan-Meier song lifecycle survival analysis CLI.
- `replication_audit.py` — independent replication audit of `experiments.cooccurrence`.
- `cooccurrence.py`, `sessions.py`, `event_cache.py` — optional co-occurrence/session analytics and the research event cache moved out of production.
- `import_index.py` — standalone projected-CSV reader prototype and benchmark.
- `rediscovery.py` — temporal BPR-MLP ranking prototype for dormant (30-day) tracks.
- `return_risk.py` — 30-day competing-risk survival prototype (`none`, `autoplay`, `manual`, `unknown`).
- `taste_atlas.py` — seeded SOM 2D layout prototype for L2-normalized `PPMISVD` track embeddings.

Run scripts directly from the repository root with `PYTHONPATH=analysis`, e.g.:

```sh
PYTHONPATH=analysis uv run --project analysis python -m experiments.ml_benchmark --help
PYTHONPATH=analysis uv run --project analysis python -m experiments.ml_lifecycle --help
PYTHONPATH=analysis uv run --project analysis python -m experiments.replication_audit --help
PYTHONPATH=analysis uv run --project analysis python -m experiments.import_index --help
```

## Separation rules

- Production code under `analysis/amstats/` must never import from
  `experiments/`. This boundary is enforced by
  `analysis/tests/test_amstats_package.py`.
- ML helpers (`ml_contract`, `ml_data`, `ml_vectors`) live here alongside the
experiments and stay outside the production `amstats` package.
- Private outputs from experiments stay under git-ignored `analysis/local/`.
  Never commit personal listening data, and print only aggregate diagnostics.
