def diagnostic(category, test, code):
    category = category if category in ['TEST', 'FORMAT', 'CASE', 'TIMEOUT', 'INFRA', 'MUTATION', 'REGRESSION', 'CALL'] else 'UNKNOWN'
    return {'category': category, 'test': test, 'code': code}


def safe_diagnostic(category, test, code):
    import re
    name = test if isinstance(test, str) and re.fullmatch(r"[A-Za-z][A-Za-z0-9_]{0,60}", test) else None
    return diagnostic(category, name, code if type(code) is int else None)
