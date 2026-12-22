# FreeShift F19 · Local development and review

[Guía en español](#ejecutar-f19)

The [F19 queue](../examples/f19.json) turns a FreeShift development task into
two serial jobs. The first creates a Python module and its test file. The
second extends both. A separate supervisor runs the generated tests, the
declared regressions and independent cases. The worker sees inputs only.
A human review ends the run. The supervisor records snapshot commits in a private lab repository. Inference needs no API keys or network access. The existing hosted watchdog has separate
settings. Use this feature from a FreeShift source checkout on Linux.

Use the [pinned local model and images](offline.md#reproduce-from-the-repository-root).
Run the preparation block below, inspect the plan and compare the printed
digest before running the second block. `--step` stops after a single attempt.
Use `python3 relay/review.py --lab "$lab"` to read evidence as Markdown or
add `--format json`. The viewer runs the installed, reviewed report module.
It never imports the lab's candidate. Unknown costs remain null. A waiting
report requires a person to inspect the evidence and patch.

## Ejecutar F19

Trabaja en la raíz del repositorio de FreeShift con Linux, Git, Python 3.10+
y Docker local. Consulta la [preparación de imágenes y pesos](offline.md#reproduce-from-the-repository-root).
Las descargas iniciales requieren internet. En la prueba se usó Qwen2.5-Coder
1.5B Instruct Q4_K_M con un núcleo y hasta 2800 MiB por contenedor. El modo
local no llama a APIs de inferencia. La máquina y la electricidad tienen su
propio coste.

1. Prepara una carpeta privada nueva fuera del repositorio.

```bash
lab="$HOME/freeshift-f19"
model="$HOME/.cache/freeshift/model.gguf"
sha=cc324af070c2ecbfd324a30884d2f951a7ff756aba85cb811a6ec436933bb046
python3 relay/develop.py prepare --plan examples/f19.json --lab "$lab"
cat "$lab/plan.json"
```

2. Revisa el commit base, las instrucciones, las rutas, las pruebas y el
   presupuesto. El hash de abajo corresponde al ejemplo exacto. Si cambia,
   revisa el nuevo plan antes de aprobarlo.

```bash
python3 relay/develop.py run --budget 0 --lab "$lab" --model "$model" \
  --sha256 "$sha" --approve 0183f27bde9337a9d7c03a7eb66e483c021895eb1cf3d0f6e419bdc7c7f1910f
python3 relay/review.py --lab "$lab"
python3 relay/review.py --lab "$lab" --format json
```

3. Si el proceso llega a `waiting`, revisa `report.json`, `candidate.patch`
   y los directorios `snapshot-N`. Cada parche es acumulativo desde la base.
   El ejemplo reproduce el desarrollo en v0.2.2. El código de esta rama ya
   incluye la funcionalidad resultante. No vuelvas a aplicarle el parche.

### Cómo se interpreta el informe

| Campo | Significado |
| --- | --- |
| `status`, `pending` | Estado y lista de tareas que aún no se han aceptado. |
| `decision` | `human` pide revisión, `repair` requiere corregir un bloqueo, `retry` permite reintentar, `wait` mantiene la espera e `inspect` deja la revisión del resultado. |
| `base`, `commit`, `files` | Identidad de la base, commit si existe y rutas cambiadas. Los commits privados del laboratorio solo contienen los archivos declarados. |
| `attempts` | Intentos fallidos primero, luego los correctos, con tarea, número, comprobación, hash del modelo y segundos. |
| `regressions` | Intentos en los que falló la batería de regresión. Los fallos de formato o comportamiento aparecen en la tabla de intentos. |
| `api_spend_usd` | Gasto documentado. Si se desconoce, JSON deja `null` y Markdown muestra `unknown`. |

El visor selecciona campos concretos. Excluye instrucciones, respuestas,
salidas de procesos y rutas externas. No transmite telemetría. Conserva la
evidencia original en privado.

### Preparar otra funcionalidad Python

Usa [el contrato F19](../examples/f19.json) como plantilla para la IA que
redacta las tareas. El modelo que ejecuta la cola necesita instrucciones
breves y precisas. Cada plan v2 tiene una base Git completa, un objetivo y
una lista explícita de archivos Python de la base en `sources`. Incluye
todos los módulos necesarios y al menos una prueba de regresión. El
laboratorio lee objetos Git, de modo que los cambios locales sin commit no
entran en la instantánea. No uses datos reales ni secretos en los archivos o
las instrucciones.

- Ordena `tasks` por dependencias. Cada tarea debe aportar código y pruebas.
  El último elemento es una revisión humana que depende de todos los anteriores.
- Divide los cambios en `parts`. `add` crea un archivo o añade una definición.
  `replace` sustituye una función sin decoradores por nombre. La versión inicial
  admite funciones en `relay/*.py` y clases nuevas de `unittest` en
  `tests/test_*.py`. El supervisor y sus dependencias están reservados.
  No se aceptan imports generados ni comandos libres. El supervisor prepara
  los imports de los nuevos archivos de pruebas.
- Define al menos dos casos por función con `args` y `expected`, o `contains`
  para fragmentos de texto. Las funciones reciben y devuelven datos JSON.
  Añade casos negativos, vacíos y de orden. No se permite mutar los argumentos.
  Cada nueva tarea vuelve a ejecutar las comprobaciones anteriores.
- En `hints` puedes incluir una instrucción alternativa para `CASE`, `CALL`,
  `MUTATION`, `TEST` o `FORMAT`. Los reintentos dentro de una ejecución
  conservan en memoria las demás respuestas. Nunca se reenvía stderr al modelo.
  Cada tarea admite de uno a tres intentos, hasta 1200 segundos por intento.
  El límite del modelo es de 512 tokens de salida por definición.
- Para avanzar un intento añade `--step` a `run`. En `prepared` o `retry`,
  repite el comando con el mismo plan, modelo y laboratorio. Los reintentos
  tras salir del proceso vuelven a generar la tarea pendiente. En `blocked`
  o si una interrupción dejó `running`, conserva la evidencia y prepara
  un laboratorio nuevo. No edites el estado para forzar una aprobación.

Los hashes ayudan a detectar cambios accidentales. Se confía en el equipo
local, el supervisor, el plan revisado y las imágenes fijadas. Los tests
generados se ejecutan dentro de Docker sin red. El análisis de sintaxis por
sí solo no garantiza la seguridad ni cubre todos los comportamientos. Revisa
el parche antes de ejecutar código generado en el equipo.
