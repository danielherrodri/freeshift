def missing_refs(dependencies, ids):
    return sorted(set(dependencies) - set(ids))


def valid_budget(budget):
    return (isinstance(budget, dict) and set(budget) == {"max_attempts", "timeout_seconds"}
            and all(type(v) is int for v in budget.values())
            and within_bounds(budget["max_attempts"], budget["timeout_seconds"]))


def shared_paths(tasks):
    from collections import Counter
    counts = Counter(p for task in tasks for p in set(task.get("read", []) + task.get("write", [])))
    return repeated(counts)


def within_bounds(attempts, seconds):
    return 1 <= attempts <= 3 and 1 <= seconds <= 1200


def repeated(counts):
    return sorted([key for key, value in counts.items() if value > 1])


def contradictions(allow, deny):
    return sorted(list(set(allow) & set(deny)))
