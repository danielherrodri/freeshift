def priority(model):
    score = model.get('score', 0)
    cost = model.get('cost', 0)
    seconds = model.get('seconds', 0)
    id = model.get('id', None)
    return [-score, cost, seconds, id]


def select(models, records, memory, context, tool="python"):
    if __package__:
        from .models import fits
    else:
        from models import fits
    if __package__:
        from .privacy import allow
    else:
        from privacy import allow
    eligible = [m for m in models if allow(m) and fits(m, memory, context) and tool in m["tools"]]
    if not eligible:
        return None, "no eligible local weights"
    ranked = []
    for model in eligible:
        samples = [r for r in records if r.get("split") == "calibration" and r.get("model") == model["sha256"]]
        rows = samples[-1]["results"] if samples else []
        if len({r["case"] for r in rows}) < 10:
            return eligible[0], "registry order (insufficient calibration)"
        ranked.append(dict(model, score=sum(r["status"] == "PASS" for r in rows) / len(rows),
                           seconds=sum(r["seconds"] for r in rows) / len(rows)))
    return min(ranked, key=priority), "calibration success, API cost, duration, id"
