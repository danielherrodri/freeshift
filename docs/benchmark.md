# Offline synthesis benchmark

Run from the source root. The fixture set contains 30 small tasks across queue behavior, Bash, state, verification, privacy and operations. The model sees only a prompt. Python functions or Bash scripts run in a separate read-only container with synthetic inputs. The supervisor compares results outside the container. Reproducibility covers the cases and ordering. Runtime and model output can vary.

```bash
out="$(mktemp -d)"
python3 bench/run.py --model "$HOME/.cache/freeshift/model.gguf" \
  --sha256 cc324af070c2ecbfd324a30884d2f951a7ff756aba85cb811a6ec436933bb046 \
  --split calibration --seed 42 --out "$out/large.json"
python3 bench/run.py --model "$HOME/.cache/freeshift/small.gguf" \
  --sha256 1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32 \
  --split calibration --seed 42 --out "$out/small.json"
```

Freeze selection before running `--split evaluation` with a new output path. Keep all failures in the denominator. Replace exposed evaluation cases before tuning again. API cost is zero for this local path. Unknown peak memory, machine costs and human time remain unmeasured.

## First local trial

The smaller model passed 3/10 calibration exercises and the larger passed 7/10. The larger model passed 15/20 reserved cases on attempt one and 16/20 after one repair. Failures covered empty Bash input, remaining budget, the human gate and missing dependencies. The target was 16 and 18 respectively. No claim of human time savings follows from these exercises. The review gate remains open.

## Independent follow-up

Commit `c21a8b7` used a Python system message even for Bash tasks. The follow-up supplies a language-specific system message and bounded repair feedback. Use `--split holdout` with a fresh output file for the second set of 20 exercises. It has a different difficulty mix. A difference in scores alone cannot establish the effect of the change.

On the second set the same 1.5B weights passed 12/20 on the first attempt and 12/20 overall. All three shell tasks passed. Python failures included dependency handling, ordering, input validation and slot limits. This result also missed the release thresholds. Keep a reviewer in the loop. Neither run measured paired human review time.

## Reconstruction and evaluation answer different questions

The [development exercise](../examples/self-development.json) contains specifications refined after earlier failed drafts. The isolated reconstruction passed 18 tasks in 22 attempts, including four successful repairs, with 64 cumulative input cases. The supervisor created 18 local snapshot commits across 30 files. Each generated definition was compared with the integrated source. These replay numbers measure reproducibility of reviewed tasks. Use fresh reserved cases to estimate success on unfamiliar work.
