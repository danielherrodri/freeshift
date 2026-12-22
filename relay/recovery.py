def strategy(category, attempts):
    if category in ('PRIVACY', 'CONTRACT'):
        return 'block'
    elif category in ('QUOTA', 'INFRA'):
        return 'pause'
    elif attempts < 2:
        return 'repair'
    else:
        return 'escalate'
