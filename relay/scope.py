def permitted(changed, allowed, protected):
    return len(changed) > 0 and all((word in allowed for word in changed)) and all((word not in protected for word in changed))


def conflict(a, b):
    return bool(set(a['write']) & set(b['write'] + b['read']) or set(b['write']) & set(a['read']))


def staged(raw, allowed, protected):
    """Check both endpoints of git diff --cached --raw -z --no-abbrev."""
    if not raw or not raw.endswith(b"\0"):
        return False
    tokens = iter(raw[:-1].decode().split("\0"))
    names = []
    for header in tokens:
        parts = header.split()
        if len(parts) != 5:
            return False
        old, new, _, _, kind = parts
        if (old, new, kind) not in {(":100644", "100644", "M"), (":000000", "100644", "A")}:
            return False
        name = next(tokens, None)
        if not name:
            return False
        names.append(name)
    return permitted(names, allowed, protected)


def independent(tasks, completed, limit):
    """Reserve disjoint writes for one bounded wave. Readers can share inputs."""
    chosen = []
    for task in tasks:
        if task.get("host") or len(chosen) >= limit:
            break
        if set(task["depends_on"]) <= set(completed) and not any(conflict(task, t) for t in chosen):
            chosen.append(task)
    return chosen
