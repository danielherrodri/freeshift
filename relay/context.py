def isolated(interfaces, mounts):
    return interfaces == ['lo'] and all((m.endswith(':ro') for m in mounts)) and (not any(('docker.sock' in m for m in mounts)))


def paths(read, write):
    return sorted(set(read + write))
