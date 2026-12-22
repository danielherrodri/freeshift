def classification(project, task):
    if project == 'public' and task == 'public':
        return 'public'
    else:
        return 'private'


def allow(model, project="private", task="private"):
    # Even public tasks cannot spend money or fall back to an API in offline mode.
    if __package__:
        from .models import PINNED
    else:
        from models import PINNED
    record = PINNED.get(model.get("filename"))
    if not record or model.get("provider") != "local" or model.get("cost") != 0:
        return False
    if any(key in model for key in ("fallback", "endpoint", "alias", "host", "agy")):
        return False
    size, revision, sha, _ = record
    return (model.get("id") == "Qwen2.5-Coder-" + size + "-Instruct"
            and model.get("revision") == revision and model.get("sha256") == sha
            and model.get("license") == "Apache-2.0")
