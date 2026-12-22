"""Run a frozen set of small local synthesis exercises. Only the supervisor sees answers."""
import argparse
import json
from pathlib import Path
import random
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "relay"))
import develop as dev
from metrics import known_cost
from guidance import feedback


def fixture(split):
    name = "holdout" if split == "holdout" else "cases"
    return ROOT / "bench/fixtures" / (name + ".json")


def exercises(split, seed):
    counts = {}
    selected = []
    for item in dev.read_json(fixture(split)):
        group = item[0].split(".")[0]
        counts[group] = counts.get(group, 0) + 1
        calibration = counts[group] <= (1 if group in {"privacy", "ops"} else 2)
        if split == "holdout" or calibration == (split == "calibration"):
            selected.append(item)
    random.Random(seed).shuffle(selected)
    return selected


# Execute both languages only in the disposable worker. No fixture answers in this process.
CHECK = """import subprocess,sys,json,resource,tempfile
resource.setrlimit(resource.RLIMIT_FSIZE,(16384,16384))
cmd = ['bash','--noprofile','--norc','/solution'] if sys.argv[1]=='bash' else [sys.executable,'-IB','/solution']
for x in json.load(open('/inputs')):
    with tempfile.TemporaryFile() as out:
        arg=x if cmd[0]=='bash' else json.dumps(x)
        subprocess.run(cmd+[arg],stdout=out,stderr=subprocess.DEVNULL,check=True,timeout=3)
        out.seek(0)
        value=out.read().decode().rstrip('\\n')
        print(json.dumps(value if cmd[0]=='bash' else json.loads(value)))
"""


def score(solution, language, cases, deadline):
    import tempfile
    with tempfile.TemporaryDirectory() as folder:
        script = Path(folder) / "solution"
        inputs = Path(folder) / "inputs"
        if language == "python":
            solution = dev.source_block("", dict(name="solve", path="relay/solve.py", operation="add"), solution)
            solution += "\nimport sys,json\nprint(json.dumps(solve(json.loads(sys.argv[1]))))\n"
        elif solution.startswith("bash\n"):
            solution = solution[5:]
        script.write_text(solution)
        inputs.write_bytes(dev.encode([x for x, _ in cases]))
        response = dev.container(dev.WORKER, "python3", ["-IB", "-c", CHECK, language],
                                 {script: "/solution", inputs: "/inputs"}, deadline)
        actual = [json.loads(line) for line in response.stdout.splitlines()]
        return not response.returncode and dev.encode(actual) == dev.encode([v for _, v in cases])


def measure(model, split, seed, complete=dev.complete, check=score):
    rows = []
    for name, instruction, cases in exercises(split, seed):
        language = "bash" if name.startswith("bash.") else "python"
        prefix = ("Output only the Bash script using positional argument $1. No Python. "
                  if language == "bash" else
                  "Return only one Python function def solve(x). No imports or examples. Return the result. ")
        start = time.monotonic()
        for n in (1, 2):
            deadline = time.monotonic() + 75
            try:
                prompt = prefix + "Task: " + instruction + ". No markdown."
                if n == 2:
                    prompt += " Previous solution failed. " + feedback(status)
                result = complete(model, prompt, deadline, language)
                status = "PASS" if check(result, language, cases, deadline) else "FAIL"
            except (SyntaxError, ValueError, RecursionError):
                status = "FORMAT"
            except TimeoutError:
                status = "TIMEOUT"
            if status == "PASS":
                break
        rows.append(dict(case=name, attempts=n, status=status, seconds=round(time.monotonic()-start, 2),
                         api_usd=0, peak_memory_mb=None, human_minutes=None))
        print(name, status, n, flush=True)
    return dict(split=split, seed=seed, results=rows, first=sum(
        x["status"] == "PASS" and x["attempts"] == 1 for x in rows),
        accepted=sum(x["status"] == "PASS" for x in rows), api_usd=known_cost([r["api_usd"] for r in rows]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", required=True, type=Path)
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--split", choices=("calibration", "evaluation", "holdout"), required=True)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    dev.require(not args.out.exists() and dev.weights(args.model) == args.sha256, "output exists or model mismatch")
    data = measure(args.model, args.split, args.seed)
    data.update(model=args.sha256, fixtures=dev.digest(fixture(args.split).read_bytes()))
    with args.out.open("xb") as out:
        out.write(dev.encode(data))
