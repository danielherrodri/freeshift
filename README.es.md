# freeshift

[![ci](https://github.com/danielherrodri/freeshift/actions/workflows/ci.yml/badge.svg)](https://github.com/danielherrodri/freeshift/actions/workflows/ci.yml)
[![licencia: MIT](https://img.shields.io/badge/licencia-MIT-blue.svg)](LICENSE)

**Un turno nocturno para agentes de código.** Escribes una cola de tareas
pequeñas y especificadas. freeshift las trabaja de noche en un VPS, un commit por
tarea, rotando entre un grupo de modelos (gratuitos), y solo conserva un cambio
cuando pasan tus propias pruebas. En la mañana revisas una rama y fusionas lo que
te sirva.

[English](README.md)

```
TASKS_QUEUE.json ──► watchdog.sh ──► agente en Docker (modelo 1 → 2 → 3)
   (revisada,           │                 │
    inmutable)          │                 ▼
                        │           ¿pasa verify_cmd? ── no ──► se descarta, sigue otro modelo
                        │                 │ sí
                        ▼                 ▼
              state/status.json     un commit en relay/v1 ──► (opcional) PR en borrador
```

## ¿Por qué otro ejecutor de agentes?

Ya existen buenas herramientas para correr agentes sin supervisión: los bucles
estilo Ralph, [tsk](https://github.com/dtormoen/tsk), [Open SWE](https://github.com/langchain-ai/open-swe)
y otras. freeshift es a propósito más chico y más estricto:

- **Bash y un solo archivo de Python.** Sin servidor, sin base de datos, sin cuenta. Se lee en 15 minutos.
- **Grupos de modelos con relevo.** Si un modelo no termina una tarea, pasa al siguiente.
  Pensado para los modelos gratuitos de OpenCode, pero sirve con cualquier CLI (Claude Code, Codex, Aider).
- **Tus pruebas deciden.** Un cambio solo se guarda si pasa `verify_cmd`. Si no, se tira.
  Las pruebas también corren dentro del sandbox, porque el agente pudo haberlas escrito.
- **Cortacircuitos.** Si los modelos empiezan a morir en un segundo (configuración rota,
  sesión vencida), la corrida se detiene en vez de marcar toda tu cola como fallida.
- **El agente no se califica solo.** La cola se congela al empezar, el archivo de estado
  no es visible dentro del contenedor y cualquier cambio a la carpeta del relevo se descarta.
- **Tú fusionas. Siempre.** Trabaja en un clon aparte, solo en ramas `relay/*`,
  nunca sube tu rama base y nunca usa `--force`.

## Arranque rápido

Requisitos en el VPS: `git`, `python3`, `tmux`, `docker`, `curl` y la CLI de un agente
(OpenCode por defecto). Opcional: `gh`, para que abra el PR en borrador por ti.
freeshift vive dentro de tu proyecto, en `ops/relay/`; abajo tu proyecto se llama `miapp`.

```bash
# 1. Agrégalo a tu proyecto (solo escribe en ops/relay/; si quieres, lee antes install.sh)
cd ~/proyectos/miapp
curl -fsSL https://raw.githubusercontent.com/danielherrodri/freeshift/main/install.sh | bash
#    Pon ids de modelos reales en ops/relay/models.conf (en OpenCode: `opencode models`).
#    Si la CLI de tu agente pide iniciar sesión, hazlo una vez en el servidor:
#    SANDBOX_MOUNTS en relay.env comparte esa sesión con el sandbox.

# 2. Escribe tu cola (el instalador copió los ejemplos; hazlos tuyos)
python3 ops/relay/queue.py validate

# 3. Construye la imagen del sandbox (agrégale lo que necesita tu verify_cmd: ahí corre también)
docker build -f ops/relay/Dockerfile.worker -t freeshift-worker:latest .
#    (o parte de la imagen ya publicada: FROM ghcr.io/danielherrodri/freeshift-worker:latest)

# 4. Haz commit y crea el clon aislado en relay/v1
git add ops/relay && git commit -m "Agrega freeshift"
bash ops/relay/bootstrap.sh --base main          # crea ../miapp-relay

# 5. Revisa y arráncalo en tmux
cd ../miapp-relay
bash ops/relay/doctor.sh
tmux new -s miapp-relay
bash ops/relay/watchdog.sh                         # Ctrl+B y luego D para salir sin detenerlo
```

Opciones del instalador: `| bash -s -- --version v0.1.0` fija una versión, `--update`
actualiza el código después y conserva tu configuración, cola y specs, y `--dir` elige
otra carpeta. Sin curl: `git clone https://github.com/danielherrodri/freeshift` y corre
`bash ../freeshift/install.sh` (o donde lo hayas clonado) desde tu proyecto.

Mira los primeros 30 segundos. Si la primera tarea sigue corriendo después del
primer segundo, el agente está trabajando de verdad. Ya puedes cerrar SSH.

## La cola

`TASKS_QUEUE.json` se revisa y se versiona como código. No cambia durante una corrida.

```json
{
  "defaults": { "pool": "code", "verify_cmd": "npm test --silent", "max_attempts": 3 },
  "tasks": [
    { "id": "T01", "title": "Add a health check endpoint", "spec": "SPEC-01" },
    { "id": "T02", "title": "Validate signup", "spec": "SPEC-02", "depends_on": ["T01"] },
    { "id": "T03", "title": "Create the prod database", "host": true }
  ]
}
```

| Campo | Qué es |
|---|---|
| `id`, `title` | Obligatorios. El id aparece en commits y registros. |
| `prompt` / `spec` | Qué hacer. `spec` apunta a `specs/<SPEC>.md`. Al menos uno es obligatorio; con los dos, el agente recibe el prompt y luego la especificación. |
| `verify_cmd` | Comando que debe pasar para conservar el cambio. |
| `depends_on` | Tareas que deben estar `done` antes. Se rechazan los ciclos. |
| `pool` | Qué grupo de modelos de `models.conf` usar. |
| `max_attempts` | Modelos que se prueban antes de marcarla `blocked`. |
| `host` | `true` = la hace una persona; el relevo la salta y sus dependientes esperan. |

Ganan las tareas chicas: una especificación de menos de 80 líneas y un solo comando de prueba.

## Comandos

```bash
python3 ops/relay/queue.py validate        # revisa la cola
python3 ops/relay/queue.py summary         # conteos y tareas bloqueadas
python3 ops/relay/queue.py prompt T01      # ve exactamente lo que recibe el agente
python3 ops/relay/queue.py unblock T07     # o: unblock --all
tail -f ops/relay/state/watchdog.log       # sigue la corrida
ls ops/relay/state/logs/                   # un registro por cada intento de tarea
bash ops/relay/publish.sh                  # sube relay/* y abre un PR en borrador
```

## Configuración

Todo va en `relay.env` (ignorado por git, sin secretos). Lo importante:

| Variable | Por defecto | |
|---|---|---|
| `RELAY_RUNNER` | `opencode run -m {model} {prompt}` | Cómo llamar a tu agente. `{model}`, `{prompt}` y `{prompt_file}` se entrecomillan solos. |
| `RELAY_TASK_TIMEOUT` / `VERIFY_TIMEOUT` | 1800 / 900 s | Por intento. |
| `RELAY_MAX_HOURS` / `RELAY_MAX_TASKS` | 10 / 0 | Límite de una corrida. |
| `RELAY_MIN_RUNTIME` / `RELAY_MAX_INFRA_FAILS` | 5 s / 3 | Cortacircuitos. |
| `SANDBOX` | 1 | 0 corre el agente directo en el servidor. No recomendado. |
| `SANDBOX_MOUNTS` / `SANDBOX_PASS_ENV` | vacío | La sesión del agente y los **nombres** de variables de entorno que puede ver. |
| `RELAY_AUTO_PR` / `RELAY_PR_BASE` | 0 / main | Sube la rama y abre un PR en borrador al terminar. |

Ejemplos de `RELAY_RUNNER`:

```bash
RELAY_RUNNER='opencode run -m {model} {prompt}'
RELAY_RUNNER='claude -p {prompt} --model {model}'
RELAY_RUNNER='codex exec -m {model} {prompt}'
RELAY_RUNNER='aider --model {model} --message-file {prompt_file} --yes-always'
```

## Alertas por Telegram (opcional)

```bash
export RELAY_TELEGRAM_TOKEN=...   # de @BotFather
export RELAY_TELEGRAM_CHAT=...
```

Viven solo en la terminal del servidor. Nunca se escriben en el repo ni entran al
contenedor (`doctor.sh` falla si lo intentas).

## Modelo de seguridad

| Riesgo | Qué hace freeshift |
|---|---|
| El agente rompe tu copia de trabajo | Trabaja en un clon aparte creado por `bootstrap.sh`; se niega a correr en otro lado. |
| El agente sube o fuerza cambios | El relevo solo sube `relay/*`, nunca con `--force` ni a la rama base. |
| El agente marca su propio trabajo como hecho | Cola congelada al empezar; estado oculto al contenedor; cambios a la carpeta del relevo descartados. |
| El agente lee tus secretos | Docker sin capacidades extra y sin el entorno del servidor, salvo los nombres que listes. `verify_cmd` corre en el mismo sandbox. |
| Un agente atorado sigue corriendo | Cada contenedor tiene nombre y se borra al terminar su intento; los que deje una caída se borran al arrancar. |
| Se cuela un cambio malo | Solo se guarda si pasa `verify_cmd`; un commit por tarea, fácil de revertir. |
| Una configuración rota quema la cola | El cortacircuitos detiene la corrida y no culpa a ninguna tarea. |

Docker aísla, pero no es una barrera de seguridad contra un atacante decidido.
Úsalo en un VPS que no tenga nada que no puedas perder, con un modelo al que le
confíes tu código.

## Límites

- No hay tope de archivos que una tarea puede cambiar ni presupuesto de tokens o costo:
  los únicos límites son de tiempo (`RELAY_MAX_HOURS`, los timeouts) y de número de tareas.
- Una cola, un clon y una tarea a la vez. No hay agentes en paralelo.
- Tu `verify_cmd` es el único juez. Una prueba débil deja pasar un cambio débil.

## Problemas comunes

**Todos los modelos fallan en 1 segundo con `Invalid model reference: {model`.**
Se cortó la plantilla del runner. Lee [docs/the-brace-bug.md](docs/the-brace-bug.md):
dos comportamientos de bash que freeshift evita y que `doctor.sh` revisa.

**Una tarea quedó `blocked`.** Lee `state/logs/<tarea>-*.log`, corrige la
especificación o la prueba, corre `queue.py unblock <tarea>` y arranca de nuevo.

**La corrida se detuvo por "circuit breaker".** Algo fuera de las tareas está roto:
la sesión del agente venció, a la imagen le falta la CLI o cambió la lista de modelos.
Corre `doctor.sh` y vuelve a arrancar. Ninguna tarea quedó marcada como fallida.

## Pruebas

```bash
bash tests/test_runner.sh                 # sustitución de los marcadores
python3 -m unittest discover -s tests     # lógica de la cola
bash tests/e2e.sh                         # corrida completa con un agente falso, sin Docker
bash tests/e2e-docker.sh                  # lo mismo en modo Docker (construye antes la imagen)
```

## Licencia

MIT. Ver [LICENSE](LICENSE).
