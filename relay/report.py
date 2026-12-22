def decision(status):
    mapping = {'blocked': 'repair', 'waiting': 'human', 'review': 'inspect', 'retry': 'retry'}
    return mapping.get(status, 'wait')


def risk_order(attempts):
    failures = [d for d in attempts if d['check'] != 'PASS']
    successes = [d for d in attempts if d['check'] == 'PASS']
    return failures + successes


def summary(data):
    summary_data = {'status': data.get('status'), 'pending': data.get('pending'), 'files': data.get('files'), 'base': data.get('base'), 'commit': data.get('commit'), 'api_spend_usd': data.get('api_spend_usd'), 'decision': decision(data.get('status')), 'attempts': risk_order(data.get('attempts', []))}
    return summary_data


def markdown(summary):
    lines = ['# FreeShift']
    for key, value in summary.items():
        lines.append(f'- {key}: {str(value)}')
    return '\n'.join(lines)
