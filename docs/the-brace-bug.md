# The brace bug: why every model "failed" in one second

freeshift started as a private script that ran a queue of coding tasks overnight.
The first real night, every task in the queue was marked failed. Each model
exited with status 1 after about one second, with the same error:

```
Error: Invalid model reference: {model
```

The models were fine. The command that called them was broken, by two separate
bash behaviours. Both are easy to hit in any script that fills a command
template with `{placeholders}`.

## 1. A `}` inside `${VAR:-default}` ends the expansion

```bash
RELAY_RUNNER="${RELAY_RUNNER:-opencode run -m {model} {prompt}}"
echo "$RELAY_RUNNER"
# opencode run -m {model {prompt}}
```

Bash closes `${...}` at the first unquoted `}`, which here is the one after
`{model`. The default becomes `opencode run -m {model`, and the rest,
` {prompt}}`, is glued on as plain text. The placeholder `{model}` no longer
exists, so nothing replaces it, and the agent receives the literal `{model`.

**Fix:** keep a default that contains braces in its own single-quoted variable.

```bash
_default_runner='opencode run -m {model} {prompt}'
RELAY_RUNNER="${RELAY_RUNNER:-$_default_runner}"
```

## 2. `&` in a replacement means "the matched text" since bash 5.2

The natural way to fill the template is pattern substitution:

```bash
cmd="${RELAY_RUNNER//\{model\}/$model}"
cmd="${cmd//\{prompt\}/$prompt}"
```

Bash 5.2 added the shell option `patsub_replacement`, **on by default**. With it,
an unquoted `&` in the replacement is replaced by the text that matched:

```bash
t='say {prompt}'; p='fix A & B'
echo "${t//'{prompt}'/$p}"
# bash 5.1: say fix A & B
# bash 5.2: say fix A {prompt} B
```

Prompts are full of `&`. Model names and URLs can contain it too. The same
script behaves differently on a laptop with bash 5.1 and a VPS with bash 5.2,
and escaping the braces in the pattern (`\{model\}`) does not help with this.

**Fix:** don't do the substitution in bash. freeshift hands the template and
values to Python through environment variables, does a literal `str.replace`,
and shell-quotes each value with `shlex.quote`:

```bash
render_runner() {
  RR_TEMPLATE="$RELAY_RUNNER" RR_MODEL="$1" RR_PROMPT="$2" \
    python3 -I -c '
import os, shlex
t = os.environ["RR_TEMPLATE"]
t = t.replace("{model}",  shlex.quote(os.environ["RR_MODEL"]))
t = t.replace("{prompt}", shlex.quote(os.environ["RR_PROMPT"]))
print(t)'
}
```

## 3. The real lesson: a broken setup must not look like failed tasks

Both bugs produced the same symptom as "the model could not do the task", so the
watchdog dutifully tried the next model, then the next task, and blocked them all.

freeshift now treats a non-zero exit in under `RELAY_MIN_RUNTIME` seconds as an
infrastructure failure. A few of those in a row stop the run with a clear
message, and no task is marked as failed. `doctor.sh` also renders the runner with
a probe prompt (`Fix A & B; keep "quotes", $dollars and {braces}`) before you
leave it running for the night, and `tests/test_runner.sh` keeps both bugs fixed.
