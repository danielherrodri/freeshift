def counts_match(expected, executed, failures):
    if expected <= 0:
        return False
    return executed == expected and failures == 0
