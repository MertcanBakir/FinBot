"""Enforce independent line and branch gates from coverage JSON."""

import json
import sys
from pathlib import Path


def main(path: Path, minimum: float = 80.0) -> int:
    totals = json.loads(path.read_text(encoding="utf-8"))["totals"]
    values = {
        "lines": totals["percent_statements_covered"],
        "branches": totals["percent_branches_covered"],
    }
    for name, value in values.items():
        print(f"{name}: {value:.2f}% (minimum {minimum:.2f}%)")
    return int(any(value < minimum for value in values.values()))


if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1])))
