# Issue #64 benchmark

Offline benchmark of three full-text extractors over the saved pages in
`tools/fixtures/` (the regression fixtures from issues #60-#62):

- Swift: the app's own `HTMLText.articleBlocks`, after the #61
  candidate-selection and #62 structure fixes.
- Defuddle 0.19.13, pinned in `defuddle/package.json` (do not float the
  version), running on jsdom under Node. `npm install` is the only
  network step; extraction itself is fully offline.
- Rust: `blindrss_core::extract::extract_article` from BlindRSS-Rust,
  via `rust-driver/`. Its Cargo.toml references the core crate by
  relative path and expects the standard workspace layout (a
  BlindRSS-Rust clone beside this clone, as in `~/mark/work`).

Run: `python3 tools/benchmark/run_benchmark.py` — writes `RESULTS.md`
and `results.json` in this folder.

Method: per fixture, each driver extracts the page 20 times in one
process and reports the median; the orchestrator also records the
driver process's peak RSS via `/usr/bin/time -l` (this includes each
runtime's baseline — Swift CLI, Node+jsdom, Rust binary — so memory is
comparable only with that caveat). Missing/clutter are scored against
the per-fixture expectations in `run_benchmark.py`.
