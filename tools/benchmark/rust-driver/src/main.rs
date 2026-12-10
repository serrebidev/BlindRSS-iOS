// Benchmark driver for issue #64: runs the Rust extraction pipeline
// (blindrss_core::extract::extract_article) over one saved fixture and
// prints the text plus the median extraction time.
// Usage: bench-rust <fixture.html> <url> [runs]
use std::time::Instant;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let html = std::fs::read_to_string(&args[1]).expect("fixture readable");
    let url = &args[2];
    let runs: usize = args.get(3).and_then(|v| v.parse().ok()).unwrap_or(20);

    let run = |html: &str, url: &str| -> String {
        match blindrss_core::extract::extract_article(html, url, Some(html)) {
            blindrss_core::ExtractOutcome::Article { text, .. } => text,
            other => format!("NO-ARTICLE: {:?}", std::mem::discriminant(&other)),
        }
    };
    let _ = run(&html, url); // warm-up
    let mut times = Vec::new();
    let mut text = String::new();
    for _ in 0..runs {
        let start = Instant::now();
        text = run(&html, url);
        times.push(start.elapsed().as_secs_f64() * 1000.0);
    }
    times.sort_by(|a, b| a.partial_cmp(b).unwrap());
    println!("MEDIAN_MS {}", times[times.len() / 2]);
    for line in text.lines() {
        let line = line.trim();
        if !line.is_empty() {
            println!("P: {}", line);
        }
    }
    // Structured form, for the structure checks: headings and table
    // rows survive as lines there.
    let structured = blindrss_core::extract::html_to_text_with_structure(
        &html,
        false,
        blindrss_core::extract::StructureOptions {
            // Default is tables only; without these the structured
            // text carries no heading or list markers, so the harness
            // could not tell a preserved heading from a plain line.
            headings: true,
            lists: true,
            ..blindrss_core::extract::StructureOptions::default()
        },
    );
    println!("STRUCTURED-BEGIN");
    for line in structured.lines() {
        let line = line.trim();
        if !line.is_empty() {
            println!("S: {}", line);
        }
    }
}
