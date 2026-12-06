#!/usr/bin/env python3
"""Builds ftr_rules.txt (repo root) from fivefilters/ftr-site-config.

The envelope format is one section per host, introduced by a
"# host: <domain>" line, holding that host's fivefilters directives
verbatim (only the directives the app applies are kept). The same
text is (a) committed at the repo root as the file the app downloads
to update its rules, and (b) embedded into SiteRulesFTR.swift by
tools/sync_site_rules.py as the bundled fallback.

Source rules are CC0 (public domain) — see the LICENSE.txt in
https://github.com/fivefilters/ftr-site-config.

Usage: build_site_rules.py <path-to-ftr-site-config-clone>
"""
import re
import sys
from pathlib import Path

HOSTS = [
    "abc.net.au", "aljazeera.com", "apnews.com", "arstechnica.com",
    "axios.com", "bbc.co.uk", "bbc.com", "bloomberg.com", "cbc.ca",
    "cnet.com", "cnn.com", "dw.com", "economist.com", "engadget.com",
    "france24.com", "ft.com", "huffpost.com", "independent.co.uk",
    "latimes.com", "macrumors.com", "mashable.com", "medium.com",
    "metro.co.uk", "nationalpost.com", "npr.org", "nytimes.com",
    "reuters.com", "slate.com", "smh.com.au", "standard.co.uk",
    "techcrunch.com", "telegraph.co.uk", "theatlantic.com",
    "theguardian.com", "theverge.com", "usatoday.com", "vox.com",
    "washingtonpost.com", "wired.com", "zdnet.com",
]

KEEP = re.compile(
    r"^(body|strip|strip_id_or_class|single_page_link|next_page_link"
    r"|autodetect_on_failure|tidy|prune)\s*:"
)


def section(lines):
    kept = [ln.rstrip() for ln in lines if KEEP.match(ln)]
    return kept


def main():
    src = Path(sys.argv[1])
    out = []
    out.append("# BlindRSS iOS site rules, in fivefilters ftr-site-config format.")
    out.append("# One section per host ('# host: <domain>'), directives verbatim")
    out.append("# from fivefilters/ftr-site-config (CC0) unless noted. The app")
    out.append("# downloads this file to update its bundled rules; edit it here,")
    out.append("# then run tools/sync_site_rules.py to refresh the bundled copy.")
    out.append("")
    global_lines = section((src / "global.txt").read_text(errors="replace").splitlines())
    if global_lines:
        out.append("# host: *")
        out.extend(global_lines)
        out.append("")
    missing = []
    for host in HOSTS:
        path = src / f"{host}.txt"
        if not path.exists():
            missing.append(host)
            continue
        kept = section(path.read_text(errors="replace").splitlines())
        if not kept:
            continue
        out.append(f"# host: {host}")
        out.extend(kept)
        out.append("")
    text = "\n".join(out).rstrip() + "\n"
    Path("ftr_rules.txt").write_text(text)
    print(f"wrote ftr_rules.txt: {len(text)} bytes, hosts={text.count('# host:')}")
    if missing:
        print("missing source files:", ", ".join(missing))


if __name__ == "__main__":
    main()
