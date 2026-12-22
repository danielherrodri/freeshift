"""Journal immutable inputs and publish each accepted snapshot once, outside the checkout."""
import os
from pathlib import Path
import subprocess
import tempfile

if __package__:
    from .plan import digest, encode, read_json, require
else:
    from plan import digest, encode, read_json, require


def reconcile(head, base, accepted):
    if accepted is not None and head == accepted:
        return 'complete'
    elif head == base:
        return 'retry'
    else:
        return 'review'


def next_attempt(entries, task):
    n = 0
    for entry in entries:
        if entry['task'] == task:
            n = max(n, entry['number'])
    return n + 1


def atomic(path, content):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        tmp.write(content)
        tmp.flush()
        os.fsync(tmp.fileno())
    Path(tmp.name).replace(path)
    fd = os.open(path.parent, os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def git(lab, *args, data=None):
    # Private object database. No checkout, remotes, hooks, inherited Git config or user identity.
    env = dict(PATH=os.environ["PATH"], HOME=str(lab), GIT_CONFIG_NOSYSTEM="1",
               GIT_CONFIG_GLOBAL=os.devnull, GIT_AUTHOR_NAME="FreeShift", GIT_COMMITTER_NAME="FreeShift",
               GIT_AUTHOR_EMAIL="local@example.invalid", GIT_COMMITTER_EMAIL="local@example.invalid")
    return subprocess.check_output(["git", "-c", "core.hooksPath=/dev/null", *args],
                                   input=data, cwd=lab / "history.git", env=env).decode().strip()


def head(lab):
    return git(lab, "for-each-ref", "--format=%(objectname)", "refs/heads/candidate") or "0"*40


def tree(lab, files):
    folders = {}
    for name, source in sorted(files.items()):
        directory, filename = name.split("/")
        blob = git(lab, "hash-object", "-w", "--stdin", data=source.encode())
        folders.setdefault(directory, []).append(f"100644 blob {blob}\t{filename}\n")
    lines = []
    for directory, entries in folders.items():
        child = git(lab, "mktree", data="".join(entries).encode())
        lines.append(f"040000 tree {child}\t{directory}\n")
    return git(lab, "mktree", data="".join(lines).encode())


def prepare_commit(lab, report, files, changes, previous, allowed, protected):
    if not (lab / "history.git").exists():
        (lab / "history.git").mkdir(mode=0o700)
        git(lab, "init", "--bare", "--quiet", "--object-format=sha1")
    parent = report.get("commit", "0"*40)
    require(head(lab) == parent, "unexpected candidate history")
    tid = report["completed"][-1]
    parents = [] if parent == "0"*40 else ["-p", parent]
    revision = git(lab, "commit-tree", tree(lab, files), *parents,
                   "-m", f"{tid} {report['plan']} {report['tree']}")
    if __package__:
        from .scope import staged
    else:
        from scope import staged
    raw = git(lab, "diff-tree", "--raw", "-z", "--no-commit-id", "--no-renames",
              "-r", tree(lab, previous), revision).encode()
    require(staged(raw, allowed, protected), "unexpected change in candidate commit")
    report["commit"] = revision
    report["attempts"][-1]["commit"] = revision
    atomic(lab / (tid + ".patch"), changes)
    journal = dict(parent=parent, report=report, previous=digest((lab / "report.json").read_bytes()))
    atomic(lab / "transaction.json", encode(journal))


def finish(lab, approval, supervisor):
    path = lab / "transaction.json"
    if not path.exists():
        return
    journal = read_json(path)
    report = journal["report"]
    require(report["plan"] == approval and report["supervisor"] == supervisor and
            digest((lab / "report.json").read_bytes()) in (journal["previous"], digest(encode(report))),
            "stale transaction")
    patch = (lab / (report["completed"][-1] + ".patch")).read_bytes()
    require(digest(patch) == report["patch_sha256"], "transaction patch changed")
    parent, revision = journal["parent"], report["commit"]
    decision = reconcile(head(lab), parent, revision)
    require(decision != "review", "unknown candidate revision")
    if decision == "retry":
        git(lab, "update-ref", "refs/heads/candidate", revision, parent)
    atomic(lab / "candidate.patch", patch)
    atomic(lab / "report.json", encode(report))
    path.unlink()


def verify_history(lab, report, files):
    revision = report.get("commit")
    if not revision:
        require(not report["completed"] and (not (lab / "history.git").exists()
                or head(lab) == "0"*40), "missing candidate revision")
        return
    require(head(lab) == revision and git(lab, "rev-parse", revision + "^{tree}") == tree(lab, files),
            "candidate revision changed")
    entries = [a for a in report["attempts"] if a["check"] == "PASS"]
    require(git(lab, "rev-list", "--reverse", revision).splitlines() == [a["commit"] for a in entries],
            "candidate history changed")
    for entry in entries:
        require(digest((lab / (entry["task"] + ".patch")).read_bytes()) == entry["patch_sha256"],
                "historical patch changed")
