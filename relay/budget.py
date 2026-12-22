def available(used, limit, now, deadline):
    return used < limit and now < deadline
