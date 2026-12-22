def fits(model, memory, context):
    return model['memory'] <= memory and model['context'] >= context


# Local registry. Values are conservative minimum MiB and useful context tokens.
PINNED = {
    "model.gguf": ("1.5B", "f86cb2c1fa58255f8052cc32aeede1b7482d4361",
                   "cc324af070c2ecbfd324a30884d2f951a7ff756aba85cb811a6ec436933bb046", 2300),
    "small.gguf": ("0.5B", "ebb2015119c907b064c512bf053e945850b5875f",
                   "1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32", 1500),
}


def inventory(folder):
    if __package__:
        from .offline import weights
    else:
        from offline import weights
    for filename, (size, revision, sha, memory) in PINNED.items():
        path = folder / filename
        if path.is_symlink() or not path.is_file() or weights(path) != sha:
            continue
        yield dict(id="Qwen2.5-Coder-" + size + "-Instruct", filename=filename, sha256=sha,
                   provider="local", license="Apache-2.0", revision=revision,
                   context=4096, tools=["python", "bash"], quantization="Q4_K_M",
                   memory=memory, cost=0)


if __name__ == "__main__":
    import json
    from pathlib import Path
    import time
    if __package__:
        from .offline import ENGINE, WORKER, container
    else:
        from offline import ENGINE, WORKER, container
    from context import isolated
    candidates = list(inventory(Path.home() / ".cache/freeshift"))
    if not candidates:
        raise SystemExit("No eligible pinned local weights")
    for image in (WORKER, ENGINE):
        result = container(image, "/bin/sh", ["-c", "test ! -e /var/run/docker.sock && cat /proc/net/dev"],
                           {}, time.monotonic() + 20)
        names = [line.partition(":")[0].strip() for line in result.stdout.decode().splitlines()[2:]]
        if result.returncode or not isolated(names, []):
            raise SystemExit("Isolation preflight failed")
    print(json.dumps(candidates, indent=2))
