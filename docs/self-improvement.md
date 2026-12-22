# Build FreeShift with FreeShift

[Español](#ejecutar-la-cola-local) · [Design a task](architect.md) · [Privacy](privacy.md) · [Measurements](benchmark.md)

Use a full source checkout on Linux with Python 3.10+, Git, the two pinned Docker images and local GGUF weights. [Prepare the runtime](offline.md#reproduce-from-the-repository-root) before going offline. No hosted account or API key is required. Run the commands below from the checkout. Inspect the plan before accepting its digest. Budget 0 covers model APIs only.

The [development plan](../examples/self-development.json) rebuilds 18 policy functions and their tests from commit `593e5e4`. This is a reproducible subset of the development roadmap. The individual plans supplied by the architect contain the public requirements and independent acceptance cases. The model receives only a part instruction, one existing definition if replacing it, and a bounded repair hint. The supervisor runs the cumulative tests and checks outputs, input mutations and scope. Failed checks cannot be waived by a generated test. Inspect the resulting patch against the specified base. These functions are already integrated with additional supervisor code in this branch.

## Ejecutar la cola local

Para empezar sin descargas ni inferencia, ejecuta `python3 -m unittest discover -s tests -p test_develop.py`. Las pruebas usan respuestas simuladas y comprueban las interrupciones. Para usar pesos locales prepara las [imágenes y el modelo](offline.es.md). Elige un laboratorio nuevo fuera del repositorio. Reserva hasta 2800 MiB y un núcleo por trabajador, además de los recursos del sistema. Usa un trabajador si la máquina está ocupada.

```bash
lab="$HOME/freeshift-rebuild"
bash relay/doctor.sh --offline
bash relay/watchdog.sh --offline prepare --plan examples/self-development.json --lab "$lab"
cat "$lab/plan.json"
```

Comprueba el objetivo, la base, los archivos y las pruebas. Si el resumen SHA-256 coincide con la versión revisada, ejecuta el segundo bloque. La primera ejecución puede usar `--step` para inspeccionar un intento.

```bash
bash relay/watchdog.sh --offline run --lab "$lab" --budget 0 --workers 2 \
  --auto "$HOME/.cache/freeshift" --seconds 1800 --attempts 36 \
  --approve eaaca29d370efee6af2f47f1c16d6b99c052fec8a5c2defb0122fa9f840d0dce
python3 relay/review.py --lab "$lab"
git --git-dir="$lab/history.git" log --oneline refs/heads/candidate
```

- El modelo se selecciona por [registro local](models.md). El turno admite dos trabajadores para generar partes con rutas independientes. Las tareas se integran en serie y cada una repite los controles acumulados. El límite de intentos del turno se aplica al conjunto. Cada tarea tiene además un límite persistente en el contrato.
- Los commits privados representan solo los archivos declarados en el laboratorio. Para cada tarea se conserva el parche acumulado y el árbol verificado. La rama fuente permanece intacta. El informe registra los fallos y el identificador del modelo sin incluir sus respuestas.
- Para reanudar, repite el comando con el mismo plan, supervisor, pesos y laboratorio. Si se agota el límite del turno, la cola queda pendiente. Una interrupción durante la publicación del commit privado se reconcilia mediante un registro de transacción. Si cambian los archivos, el SHA o la historia, inspecciona la discrepancia antes de iniciar otro laboratorio.
- `blocked` requiere revisión de la instrucción o del diseño. `waiting` requiere revisar el parche y decidir su destino. Nada se publica automáticamente.
- Para descartar un candidato, conserva el laboratorio para auditoría y usa la revisión anterior del supervisor en otra carpeta. No apliques el parche de demostración a la rama actual. Consulta la [lista de entrega](release-checklist.md).

The ordinary watchdog can use remote providers. Only `--offline` selects this isolated route. Re-run the same command to resume. The private Git log tracks snapshots of selected files, not the entire source checkout. Keep the previous supervisor available. No automatic merge, push, installation or release occurs.
