#!/usr/bin/env python3
"""Issue #64 benchmark orchestrator.

Runs three offline extractors over the saved fixtures in
tools/fixtures/ and writes RESULTS.md:

- Swift: the app's own HTMLText.articleBlocks (post #61/#62 fixes),
  compiled with swiftc against tools/offline-tests/stubs.swift.
- Defuddle 0.19.13 (pinned in defuddle/package.json), via jsdom, fully
  offline at run time (npm install is the only network step).
- Rust: blindrss-core's extract_article, via the rust-driver crate
  (expects a BlindRSS-Rust clone beside this repo; see README.md).

Metrics per engine and fixture: missing expected paragraphs, extra
clutter present, structure preserved, median in-process extraction
latency over N runs, and the driver process's peak RSS (macOS
/usr/bin/time -l; includes the runtime baseline, so compare across
engines with that in mind).

Usage: python3 tools/benchmark/run_benchmark.py
"""
import json
import os
import re
import statistics
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BENCH = ROOT / "tools" / "benchmark"
FIXTURES = ROOT / "tools" / "fixtures"
RUNS = 20

MANIFEST = {
    "android_authority_promo.html": {
        "url": "https://www.androidauthority.com/oneplus-bootloader-unlocking-restriction-coloros-16-3587810/",
        "expected": ["OnePlus is placing additional restrictions",
                     "The rule applies to users in China with ColorOS 16"],
        "clutter": ["want to miss the best", "latest exclusive reports"],
    },
    "publisher_full.html": {
        "url": "https://example.com/ferry",
        "expected": ["harbour ferry will return to full service",
                     "replaced both engines and rebuilt the passenger deck",
                     "seasonal passes during the closure will have them honoured",
                     "second vessel joins the route in August"],
        "clutter": ["Credit:", "Read more:", "Subscribe to our newsletter"],
    },
    "miniflux_partial.html": {
        "url": "https://example.com/ferry",
        "expected": ["harbour ferry will return to full service",
                     "replaced both engines and rebuilt the passenger deck"],
        "clutter": ["Credit: Example News staff photo", "Photo: The MV Seabird",
                    "Read more:", "Subscribe to our newsletter"],
    },
    "short_story.html": {
        "url": "https://example.com/bridge",
        "expected": ["The council voted on Tuesday night",
                     "old bridge will reopen in June"],
        "clutter": ["All rights reserved"],
    },
    "jsonld_only.html": {
        "url": "https://example.com/library",
        "expected": ["main library reopens on Saturday",
                     "reading room has doubled in size"],
        "clutter": ["Search the site", "Sign in"],
    },
    "structure.html": {
        "url": "https://example.com/results",
        "expected": ["Season results",
                     "final round of matches at the community arena",
                     "First item of the season list",
                     "Second item with a details link inside it",
                     "winners received the trophy"],
        "clutter": [],
    },
}


def run_timed(cmd):
    """Run cmd under /usr/bin/time -l; return (stdout, peak_rss_mb)."""
    with tempfile.NamedTemporaryFile(delete=False) as tf:
        timefile = tf.name
    try:
        proc = subprocess.run(["/usr/bin/time", "-l", "-o", timefile] + cmd,
                              capture_output=True, text=True, timeout=600)
        rss = None
        try:
            m = re.search(r"(\d+)\s+maximum resident set size", Path(timefile).read_text())
            if m:
                rss = int(m.group(1)) / (1024 * 1024)
        except OSError:
            pass
        if proc.returncode != 0:
            # A failed engine must abort the benchmark, never score as
            # empty output (issue #64 harness audit).
            raise RuntimeError(
                f"benchmark engine failed ({proc.returncode}): {cmd!r}\n"
                f"{proc.stderr.strip()[-2000:]}")
        return proc.stdout, rss, proc.returncode
    finally:
        os.unlink(timefile)


def parse_output(stdout):
    median = None
    lines = []
    structured = []
    in_structured = False
    for line in stdout.splitlines():
        if line.startswith("MEDIAN_MS "):
            median = float(line.split()[1])
        elif line == "STRUCTURED-BEGIN":
            in_structured = True
        elif line.startswith(("H: ", "P: ", "T: ")):
            lines.append(line[3:])
        elif line.startswith("S: "):
            # Structured lines are kept separate: they are the whole
            # page linearized, not the extraction, so they only feed
            # the structure checks, never missing/clutter scoring.
            structured.append(line[3:])
    return median, lines, structured


def score(lines, spec):
    text = "\n".join(lines)
    missing = [m for m in spec["expected"] if m not in text]
    clutter = [c for c in spec["clutter"] if c in text]
    return missing, clutter


def heading_preserved(engine, stdout, heading="Season results"):
    """True only when the heading survives AS a heading. Swift and
    Defuddle drivers flag heading blocks "H: "; the Rust structured
    text marks them "Heading level N: " (the driver enables the
    headings structure option). A plain line containing the words is
    not a preserved heading (issue #64 harness audit)."""
    if engine == "rust":
        pattern = re.compile(r"^S: Heading level [1-6]: " + re.escape(heading) + r"\b")
        return any(pattern.search(l) for l in stdout.splitlines())
    return any(l.startswith("H: ") and heading in l for l in stdout.splitlines())


def median_latency(values):
    """True median; with six fixtures the old sorted()[len//2] was the
    upper-middle value, not the median (issue #64 harness audit)."""
    return statistics.median(values)


def main():
    results = {}  # engine -> fixture -> dict

    # --- Swift ---
    swift_bin = str(Path(tempfile.mkdtemp()) / "bench-swift")
    subprocess.run(["swiftc", "-O", "-o", swift_bin,
                    str(ROOT / "BlindRSS/Services/HTMLText.swift"),
                    str(ROOT / "tools/offline-tests/stubs.swift"),
                    str(BENCH / "swift-driver/main.swift")], check=True)
    # --- Defuddle (install once) ---
    if not (BENCH / "defuddle/node_modules/defuddle").exists():
        subprocess.run(["npm", "install", "--no-audit", "--no-fund"],
                       cwd=BENCH / "defuddle", check=True)
    # --- Rust ---
    env = dict(os.environ)
    cargo_home = Path.home() / "mark/tmp/cargo"
    if (cargo_home / "bin/cargo").exists():
        env["CARGO_HOME"] = str(cargo_home)
        env["RUSTUP_HOME"] = str(Path.home() / "mark/tmp/rustup")
        env["PATH"] = str(cargo_home / "bin") + ":" + env["PATH"]
    subprocess.run(["cargo", "build", "--release"], cwd=BENCH / "rust-driver",
                   env=env, check=True, capture_output=True, text=True)
    rust_bin = str(BENCH / "rust-driver/target/release/blindrss-bench-rust-driver")

    engines = {
        "swift": lambda f, u: [swift_bin, str(FIXTURES / f), u, str(RUNS)],
        "defuddle": lambda f, u: ["node", str(BENCH / "defuddle/driver.mjs"),
                                  str(FIXTURES / f), u, str(RUNS)],
        "rust": lambda f, u: [rust_bin, str(FIXTURES / f), u, str(RUNS)],
    }
    # Heading flags need the raw lines; keep them alongside.
    raw = {}
    for engine, make_cmd in engines.items():
        results[engine] = {}
        raw[engine] = {}
        for fixture, spec in MANIFEST.items():
            stdout, rss, rc = run_timed(make_cmd(fixture, spec["url"]))
            median, lines, structured = parse_output(stdout)
            missing, clutter = score(lines, spec)
            results[engine][fixture] = {
                "median_ms": median, "peak_rss_mb": rss,
                "missing": missing, "clutter": clutter, "blocks": len(lines),
            }
            raw[engine][fixture] = (stdout, lines, structured)

    # Structure detail for structure.html.
    def heading_ok(engine):
        return heading_preserved(engine, raw[engine]["structure.html"][0])

    def table_row_ok(engine):
        _, lines, structured = raw[engine]["structure.html"]
        pool = lines + structured
        return any("Falcons" in l and "36" in l for l in pool)

    def list_ok(engine):
        _, lines, structured = raw[engine]["structure.html"]
        pool = lines + structured
        return any("First item of the season list" in l for l in pool)

    lines_out = []
    lines_out.append("# Issue #64 benchmark results\n")
    lines_out.append("Engines: Swift (BlindRSS-iOS HTMLText, after the #61/#62 fixes), "
                     "Defuddle 0.19.13 pinned (jsdom, offline), Rust (blindrss-core extract_article). "
                     f"Fixtures: the saved pages in tools/fixtures/. Latency is the median of {RUNS} "
                     "in-process runs per fixture; memory is the driver process peak RSS "
                     "(/usr/bin/time -l, includes each runtime's baseline).\n")
    totals = {e: {"missing": 0, "clutter": 0} for e in engines}
    for fixture, spec in MANIFEST.items():
        lines_out.append(f"## {fixture}\n")
        for engine in engines:
            r = results[engine][fixture]
            totals[engine]["missing"] += len(r["missing"])
            totals[engine]["clutter"] += len(r["clutter"])
            lines_out.append(
                f"- {engine}: blocks {r['blocks']}, median {r['median_ms']} ms, "
                f"peak RSS {r['peak_rss_mb'] and round(r['peak_rss_mb'], 1)} MB, "
                f"missing {len(r['missing'])} {r['missing'] or ''}, "
                f"clutter {len(r['clutter'])} {r['clutter'] or ''}")
        lines_out.append("")
    lines_out.append("## Structure (structure.html)\n")
    for engine in engines:
        lines_out.append(f"- {engine}: heading preserved as heading: {heading_ok(engine)}; "
                         f"list item preserved: {list_ok(engine)}; "
                         f"table row cells on one line: {table_row_ok(engine)}")
    lines_out.append("")
    lines_out.append("## Totals\n")
    for engine in engines:
        med = [results[engine][f]["median_ms"] for f in MANIFEST]
        lines_out.append(f"- {engine}: missing paragraphs total {totals[engine]['missing']}, "
                         f"clutter total {totals[engine]['clutter']}, "
                         f"median latency across fixtures {median_latency(med)} ms")
    lines_out.append("")
    lines_out.append("Raw results JSON: results.json in this folder.\n")
    (BENCH / "RESULTS.md").write_text("\n".join(lines_out))
    (BENCH / "results.json").write_text(json.dumps(results, indent=2))
    print("\n".join(lines_out))


if __name__ == "__main__":
    main()
