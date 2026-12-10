# Issue #64 benchmark results

Engines: Swift (BlindRSS-iOS HTMLText, after the #61/#62 fixes), Defuddle 0.19.13 pinned (jsdom, offline), Rust (blindrss-core extract_article). Fixtures: the saved pages in tools/fixtures/. Latency is the median of 20 in-process runs per fixture; memory is the driver process peak RSS (/usr/bin/time -l, includes each runtime's baseline).

## android_authority_promo.html

- swift: blocks 2, median 1.3070106506347656 ms, peak RSS 7.8 MB, missing 0 , clutter 0 
- defuddle: blocks 3, median 20.14941699999997 ms, peak RSS 187.5 MB, missing 0 , clutter 1 ['want to miss the best']
- rust: blocks 9, median 0.546209 ms, peak RSS 119.5 MB, missing 0 , clutter 0 

## publisher_full.html

- swift: blocks 4, median 0.5810260772705078 ms, peak RSS 6.6 MB, missing 0 , clutter 0 
- defuddle: blocks 4, median 15.159582999999998 ms, peak RSS 174.9 MB, missing 0 , clutter 0 
- rust: blocks 7, median 0.5155420000000001 ms, peak RSS 118.9 MB, missing 0 , clutter 0 

## miniflux_partial.html

- swift: blocks 7, median 0.5899667739868164 ms, peak RSS 6.7 MB, missing 0 , clutter 4 ['Credit: Example News staff photo', 'Photo: The MV Seabird', 'Read more:', 'Subscribe to our newsletter']
- defuddle: blocks 7, median 15.812750000000051 ms, peak RSS 182.4 MB, missing 0 , clutter 4 ['Credit: Example News staff photo', 'Photo: The MV Seabird', 'Read more:', 'Subscribe to our newsletter']
- rust: blocks 10, median 0.627708 ms, peak RSS 119.0 MB, missing 0 , clutter 4 ['Credit: Example News staff photo', 'Photo: The MV Seabird', 'Read more:', 'Subscribe to our newsletter']

## short_story.html

- swift: blocks 1, median 0.14209747314453125 ms, peak RSS 6.5 MB, missing 0 , clutter 0 
- defuddle: blocks 1, median 23.150583000000097 ms, peak RSS 194.4 MB, missing 0 , clutter 0 
- rust: blocks 6, median 0.242208 ms, peak RSS 119.0 MB, missing 0 , clutter 1 ['All rights reserved']

## jsonld_only.html

- swift: blocks 1, median 0.23305416107177734 ms, peak RSS 6.8 MB, missing 0 , clutter 0 
- defuddle: blocks 0, median 27.179291000000035 ms, peak RSS 195.4 MB, missing 2 ['main library reopens on Saturday', 'reading room has doubled in size'], clutter 0 
- rust: blocks 1, median 0.340291 ms, peak RSS 118.8 MB, missing 0 , clutter 0 

## structure.html

- swift: blocks 8, median 0.3110170364379883 ms, peak RSS 7.7 MB, missing 0 , clutter 0 
- defuddle: blocks 7, median 37.981750000000034 ms, peak RSS 214.9 MB, missing 1 ['Season results'], clutter 0 
- rust: blocks 12, median 0.461375 ms, peak RSS 118.9 MB, missing 0 , clutter 0 

## Structure (structure.html)

- swift: heading preserved as heading: True; list item preserved: True; table row cells on one line: True
- defuddle: heading preserved as heading: False; list item preserved: True; table row cells on one line: True
- rust: heading preserved as heading: True; list item preserved: True; table row cells on one line: True

## Totals

- swift: missing paragraphs total 0, clutter total 4, median latency across fixtures 0.5810260772705078 ms
- defuddle: missing paragraphs total 3, clutter total 5, median latency across fixtures 23.150583000000097 ms
- rust: missing paragraphs total 0, clutter total 5, median latency across fixtures 0.5155420000000001 ms

Raw results JSON: results.json in this folder.
## Conclusion

Defuddle does not justify integration, so no prototype was built and
the native VoiceOver reader is unchanged.

- Completeness: Defuddle missed 3 expected paragraphs across the
  fixtures - the whole JSON-LD-only story (it has no structured-data
  fallback) and the "Season results" heading - while the Swift
  extractor (after #61/#62) and the Rust pipeline missed none.
- Clutter: Defuddle kept the Android Authority promo heading on the
  #60 fixture (the Swift and Rust extractors remove both promo
  halves), and like every engine it kept the photo credit, photo
  caption, Read more and subscribe lines of miniflux_partial.html at
  extraction time; on iOS those are handled by the #61 candidate
  scoring, which penalizes exactly that furniture when choosing
  between sources.
- Structure: Swift and Rust preserved the heading as a heading, the
  list items, and the table row with its cells together; Defuddle
  lost the heading level/text on structure.html.
- Cost: Defuddle was roughly 40x slower per page (median ~23 ms vs
  ~0.6 ms Swift, ~0.5 ms Rust) and its Node+jsdom driver process
  peaked at ~175-215 MB RSS against ~7 MB for the Swift driver
  process; the Rust binary process peaked at ~119 MB, which is its
  linked-dependency baseline rather than per-page growth. On device,
  Defuddle would also mean shipping a JavaScript engine pipeline for
  extraction, with the VoiceOver reader still native on top.

Recommendation: keep the Swift extractor. Revisit only if a future
Defuddle release adds structured-data extraction and materially
better furniture removal, re-running this benchmark first.

## Harness fixes after this run (2026-12-10, issue #64 audit)

The numbers above are unchanged and were not rerun: run_benchmark.py
always compiles the Swift driver with swiftc and the Rust driver with
cargo, and app builds belong on GitHub runners, so a rerun waits for a
runner route or an explicit local-build request. Three harness defects
named in the audit are fixed, with stdlib tests in
test_run_benchmark.py (8 tests, no engines or network):

- A failed engine now aborts the benchmark with its exit code and
  stderr instead of scoring empty output. No engine failed in the
  recorded run, so this alone shifts nothing.
- The Rust heading check required only a structured line containing
  the heading words. It now requires the actual "Heading level N:"
  marker, and the Rust driver enables the headings and lists
  structure options (the default is tables only, so the recorded
  Rust structured text carried no heading markers at all). The
  recorded "Rust heading preserved: True" was therefore unproven by
  the old check; on a rerun it must earn it, and Rust list lines gain
  bullet markers.
- "Median latency across fixtures" was the upper-middle of six values;
  it is now the true median, so that one totals figure per engine
  will shift slightly (per-fixture medians are unaffected).

The keep-the-Swift-extractor recommendation does not rest on any of
the three: missing, clutter, per-fixture latency, and memory stand.
