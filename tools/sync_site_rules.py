#!/usr/bin/env python3
"""Embeds ftr_rules.txt into SiteRulesFTR.swift between the
GENERATED-RULES markers, so the app bundle carries the same rules
the update download serves. Run after editing ftr_rules.txt."""
from pathlib import Path

root = Path(__file__).resolve().parent.parent
rules = (root / "ftr_rules.txt").read_text()
swift_path = root / "BlindRSS" / "Services" / "SiteRulesFTR.swift"
swift = swift_path.read_text()
begin = "    // GENERATED-RULES-BEGIN"
end = "    // GENERATED-RULES-END"
head, rest = swift.split(begin, 1)
_, tail = rest.split(end, 1)
block = begin + "\n    static let bundledText = #\"\"\"\n" + rules + "\"\"\"#\n" + end
swift_path.write_text(head + block + tail)
print(f"embedded {len(rules)} bytes of rules into {swift_path.name}")
