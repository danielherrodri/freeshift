# Local weights

Run `bash relay/doctor.sh --offline` to check both pinned images without pulling them and list recognized weights. The inventory shows file names, SHA-256, revision, license, resource estimates and supported benchmark languages. See [registry](../relay/models.py) for full digests. Both entries use Q4_K_M GGUF, Apache-2.0 and a 4096-token runtime window.

| Local file under ~/.cache/freeshift | Upstream artifact |
| --- | --- |
| model.gguf | [Qwen2.5-Coder-1.5B-Instruct](https://huggingface.co/Qwen/Qwen2.5-Coder-1.5B-Instruct-GGUF/tree/f86cb2c1fa58255f8052cc32aeede1b7482d4361) |
| small.gguf | [Qwen2.5-Coder-0.5B-Instruct](https://huggingface.co/Qwen/Qwen2.5-Coder-0.5B-Instruct-GGUF/tree/ebb2015119c907b064c512bf053e945850b5875f) |

With `--auto DIR`, only registered files with the expected digest are eligible. Set `--memory` to the available MiB per worker. Supply `--calibration FILE` once for each trusted benchmark report. A missing sample set uses registry priority. Reports tagged evaluation are excluded. With no eligible weights the command stops before inference. Manual `--model` and `--sha256` select a file the operator has independently reviewed. Verify its origin, license, template and resource requirements yourself.

Inference uses llama.cpp locally. No remote catalog or automatic downloads are involved. The Bash exercises measure short snippets. Production v2 editing is Python only.
