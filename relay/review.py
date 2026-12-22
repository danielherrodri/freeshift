"""Format a FreeShift lab report without importing or running anything in the lab."""
import argparse
import json
import math
from pathlib import Path
import re

from plan import IDENT, read_json, require
from report import markdown, summary

STATES = {"prepared", "retry", "running", "waiting", "blocked", "review", "paused"}
CHECK = re.compile(r"PASS|TEST|TIMEOUT|FORMAT|MUTATION|INFRA|REGRESSION|UNIT|INTEGRITY|"
                   r"CALL|CASE_\d+|HOST-GATE|QUEUE-ORDER|QUEUE-CYCLE|NONBLANK-PROMPT")


def identifier(value, pattern):
    return value if isinstance(value, str) and pattern.fullmatch(value) else None


def amount(value):
    if type(value) in (float, int) and 0 <= value <= 10**12 and math.isfinite(value):
        return value
    return None


def review(data):
    """Allowlist fields at the input boundary. Never pass through nested raw evidence."""
    require(isinstance(data, dict) and data.get("status") in STATES, "invalid state")
    state = data["status"]
    pending = data.get("pending", [data.get("id")] if state != "review" else [])
    require(isinstance(pending, list) and all(identifier(t, IDENT) for t in pending), "invalid pending tasks")
    require(isinstance(data.get("attempts"), list), "missing attempts")
    attempts = []
    for a in data["attempts"]:
        require(isinstance(a, dict), "bad attempt")
        attempts.append({
            "task": identifier(a.get("task", data.get("id")), IDENT),
            "number": amount(a.get("number")),
            "model_sha256": identifier(a.get("model_sha256"), re.compile("[a-f0-9]{64}")),
            "check": identifier(a.get("check"), CHECK) or "UNKNOWN",
            "seconds": amount(a.get("seconds")),
        })
    if state == "review" and (pending or not attempts or attempts[-1]["check"] != "PASS"):
        state = "paused"
    paths = data.get("files", [])
    require(isinstance(paths, list), "bad file list")
    paths = sorted({p for p in paths if isinstance(p, str)
                    and re.fullmatch(r"(?:relay|tests)/[a-zA-Z0-9_]+\.py", p)})
    revision = re.compile("[a-f0-9]{40}")
    result = summary(dict(status=state, pending=pending, files=paths, attempts=attempts,
                          base=identifier(data.get("base"), revision),
                          commit=identifier(data.get("commit"), revision),
                          api_spend_usd=amount(data.get("api_spend_usd"))))
    result["regressions"] = sum(a["check"] in {"REGRESSION", "UNIT"} for a in attempts)
    return result


def render(data):
    fields = {k: v if v is not None else "unknown" for k, v in data.items() if k != "attempts"}
    body = [markdown(fields), "", "## Attempts by risk", "",
            "| Task | Attempt | Result | Model SHA-256 | Seconds |",
            "| --- | ---: | --- | --- | ---: |"]
    for a in data["attempts"]:
        columns = [a[k] for k in ("task", "number", "check", "model_sha256", "seconds")]
        body.append("| " + " | ".join("unknown" if v is None else str(v) for v in columns) + " |")
    return "\n".join(body)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--lab", type=Path, required=True)
    parser.add_argument("--format", choices=["markdown", "json"], default="markdown")
    args = parser.parse_args()
    try:
        path = args.lab / "report.json"
        require(not path.is_symlink() and path.is_file() and path.stat().st_size <= 4_000_000,
                "invalid report")
        data = review(read_json(path))
        print(render(data) if args.format == "markdown" else json.dumps(data, indent=2, allow_nan=False))
    except (OSError, ValueError, TypeError, KeyError):
        parser.error("cannot read or validate local report")


if __name__ == "__main__":
    main()
