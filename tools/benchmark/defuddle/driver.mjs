// Benchmark driver for issue #64: pinned Defuddle (see package.json)
// over one saved fixture, via jsdom. Prints the median parse time and
// the extracted content as text lines (H: for headings, T: for table
// rows, P: for everything else) so the orchestrator can score all
// engines the same way.
// Usage: node driver.mjs <fixture.html> <url> [runs]
import { readFileSync } from 'node:fs';
import { JSDOM } from 'jsdom';
import Defuddle from 'defuddle';

const [file, url, runsArg] = process.argv.slice(2);
const runs = Math.max(1, parseInt(runsArg ?? '20', 10) || 20);
const html = readFileSync(file, 'utf8');

function extract() {
  const dom = new JSDOM(html, { url });
  const result = new Defuddle(dom.window.document).parse();
  return result.content ?? '';
}

extract(); // warm-up
const times = [];
let content = '';
for (let i = 0; i < runs; i++) {
  const start = performance.now();
  content = extract();
  times.push(performance.now() - start);
}
times.sort((a, b) => a - b);
console.log(`MEDIAN_MS ${times[Math.floor(times.length / 2)]}`);

const dom = new JSDOM(content, { url });
const body = dom.window.document.body;
for (const el of body.querySelectorAll('h1,h2,h3,h4,h5,h6,p,li,tr')) {
  const text = el.textContent.replace(/\s+/g, ' ').trim();
  if (!text) continue;
  if (/^H[1-6]$/.test(el.tagName)) console.log(`H: ${text}`);
  else if (el.tagName === 'TR') console.log(`T: ${text}`);
  else console.log(`P: ${text}`);
}
