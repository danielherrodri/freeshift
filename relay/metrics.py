def known_cost(costs):
    if any((cost is None for cost in costs)):
        return None
    return sum(costs)
