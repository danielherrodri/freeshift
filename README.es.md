# FreeShift — CLI de turno nocturno para agentes de código

[![ci](https://github.com/danielherrodri/freeshift/actions/workflows/ci.yml/badge.svg)](https://github.com/danielherrodri/freeshift/actions/workflows/ci.yml)
[![release](https://img.shields.io/github/v/release/danielherrodri/freeshift)](https://github.com/danielherrodri/freeshift/releases/latest)
[![PyPI](https://img.shields.io/pypi/v/freeshift)](https://pypi.org/project/freeshift/)
[![ghcr.io](https://img.shields.io/badge/ghcr.io-freeshift--worker-2496ed?logo=docker&logoColor=white)](https://github.com/danielherrodri/freeshift/pkgs/container/freeshift-worker)
[![licencia: MIT](https://img.shields.io/badge/licencia-MIT-blue.svg)](LICENSE)

**Enlaces:** [PyPI](https://pypi.org/project/freeshift/) · [danielherrodri.tech](https://danielherrodri.tech/) · [Changelog](https://github.com/danielherrodri/freeshift/releases)

**FreeShift es un CLI de turno nocturno para agentes de código.** Escribes una cola de tareas
pequeñas y especificadas. freeshift las trabaja de noche en un VPS, un commit por
tarea, rotando entre un grupo de modelos (gratuitos), y solo conserva un cambio
cuando pasan tus propias pruebas. En la mañana revisas una rama y fusionas lo que
te sirva.

[English](README.md)

![Demo de freeshift: un modelo sin cuota se salta sin gastar intento, un cambio que no pasa las pruebas se descarta y cada tarea que pasa queda como un commit en relay/v1.](docs/demo.svg)

<sub>Grabado con [`demo/run.sh`](demo/run.sh) usando un agente de prueba, sin modelo ni llave de API. Córrelo tú en unos 10 segundos (Linux o WSL2, requiere `git`, `python3`, `flock`):
`git clone https://github.com/danielherrodri/freeshift && bash freeshift/demo/run.sh`</sub>

![Cómo funciona freeshift: en la tarde escribes una cola; de noche un agente en un sandbox de Docker programa cada tarea y tus pruebas deciden; si pasan queda un commit en relay/v1, si fallan se descarta y prueba el siguiente modelo; en la mañana revisas y fusionas.](docs/freeshift-flow.svg)

## ¿Por qué otro ejecutor de agentes?

Ya existen buenas herramientas para correr agentes sin supervisión: los bucles
estilo Ralph, [tsk](https://github.com/dtormoen/tsk), [Open SWE](https://github.com/langchain-ai/open-swe)
y otras. freeshift es a propósito más chico y más estricto:

- **Bash y la biblioteca estándar de Python.** Cero dependencias en tiempo de ejecución, sin servidor, sin base de datos, sin cuenta.
- **Grupos de modelos con relevo.** Si un modelo no termina una tarea, pasa al siguiente.
  Pensado para los modelos gratuitos de OpenCode, pero sirve con cualquier CLI (Claude Code, Codex, Aider).
- **Tus pruebas deciden.** Un cambio solo se guarda si pasa `verify_cmd`. Si no, se tira,
  se guarda un resumen de causa raíz en `state/<tarea>.err` y el siguiente modelo lo recibe
  para no repetir el error (`RELAY_ERR_FEEDBACK=1`). Las pruebas también corren en el sandbox,
  porque el agente pudo haberlas escrito.
- **Quedarse sin cuota no es un fallo.** Un 429 o "quota exceeded" pasa la tarea al siguiente
  modelo sin gastar un intento. Si todo el grupo está sin cuota, el relevo espera y vuelve a
  intentar — deteniéndose con `exit 75` tras `RELAY_QUOTA_MAX_WAITS`, o esperando de forma
  continua con backoff exponencial acotado con `RELAY_WAIT_QUOTA=1`.
- **Cuarentena por modelo + cortacircuitos.** Un modelo que muere en menos de `RELAY_MIN_RUNTIME`
  segundos entra en cuarentena (`state/cooldown.json`) mientras los modelos sanos siguen trabajando.
  El cortacircuitos global (`exit 2`) solo se dispara si todos los modelos del grupo quedan en
  cuarentena, sin culpar a ninguna tarea.
- **Guardas 24/7 para VPS.** Reconstruye automáticamente la imagen Docker del worker al arrancar
  o ante `exit 125` bajo un `flock` compartido, frena limpio si falta disco (`exit 77`) e incluye
  plantilla `systemd` lista para producción.
- **El agente no se califica solo.** La cola se congela al empezar, el archivo de estado
  no es visible dentro del contenedor y cualquier cambio a la carpeta del relevo se descarta.
- **Tú fusionas. Siempre.** Trabaja en un clon aparte, solo en ramas `relay/*`,
  nunca sube tu rama base y nunca usa `--force`.

![Comparativa honesta entre FreeShift v0.3, SWE-agent / OpenHands y bucles Ralph / cron en 8 dimensiones de turnos nocturnos](docs/freeshift-comparison.es.svg)

Usa **FreeShift** cuando quieras una cola desatendida multi-CLI o de modelos gratuitos en un VPS pequeño, con `verify_cmd` estricto y un commit limpio por tarea. Usa **SWE-agent** u **OpenHands** cuando necesites un agente que descomponga issues abiertos por sí solo, controle un navegador headless o UI web, corra en sandboxes cloud remotos o mida gasto en dólares/tokens. Usa un bucle **Ralph / cron** crudo solo si arrancar sin redactar specs pesa más que el aislamiento o sobrevivir a `429`.

## Modelos locales (experimental)

**Piloto local desde el repositorio.** [Prueba dos correcciones en cadena con un modelo local](docs/offline.es.md). El modelo trabaja sin red ni API de pago. El resultado es un parche para revisión. Una tarea humana requiere `done` incluso si se omite una dependencia intermedia.

**Desarrollo en varios archivos.** [Ejecuta F19, la tarea de informes de FreeShift](docs/report.md#ejecutar-f19). Un modelo local escribe funciones y pruebas en un laboratorio privado. FreeShift verifica el resultado con casos independientes y espera la revisión humana.

**Autodesarrollo local.** [Reconstruye 18 funciones de FreeShift y sus pruebas](docs/self-improvement.md#ejecutar-la-cola-local) con pesos verificados, reanudación y revisión local.

## Arranque rápido

Requisitos en el VPS: `git`, `python3` (3.10+), `tmux`, `docker`, `curl` y la CLI de un agente
(OpenCode por defecto). Opcional: `uv` o `pipx` para instalar desde PyPI, y `gh` para abrir el PR en borrador por ti.
freeshift vive dentro de tu proyecto, en `ops/relay/`; abajo tu proyecto se llama `miapp`.

```bash
# 1. Agrégalo a tu proyecto (solo escribe en ops/relay/)
cd ~/proyectos/miapp

# Opción A — PyPI (sin curl | bash; instala el mismo paquete en ops/relay/)
uvx freeshift install                  # después: uvx freeshift install --update
# o con pipx: pipx install freeshift && freeshift install

# Opción B — Instalador Bash fijado a v0.3.0 (lee install.sh antes o pasa --sha256 desde SHA256SUMS.txt)
curl -fsSL https://raw.githubusercontent.com/danielherrodri/freeshift/v0.3.0/install.sh | bash -s -- --version v0.3.0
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

Opciones del instalador: `--version vX.Y.Z` fija una versión (quítalo y usa `main` en la URL
para el código sin publicar), `--sha256 HEX` verifica el bundle descargado contra
`SHA256SUMS.txt` antes de extraer, `--update` actualiza el código después y conserva
tu configuración, cola y specs, y `--dir` elige otra carpeta.
Sin curl ni PyPI: `git clone https://github.com/danielherrodri/freeshift` y corre
`bash ../freeshift/install.sh` (o donde lo hayas clonado) desde tu proyecto.
La CLI `freeshift` (`uvx freeshift validate|summary|ready|prompt`) inspecciona colas
en Linux, macOS y Windows; el supervisor nocturno (`bootstrap.sh`, `doctor.sh`,
`watchdog.sh`) requiere entorno POSIX (Linux/WSL2 con bash 4+, `flock`, `timeout` y Docker).

Mira los primeros 30 segundos. Si la primera tarea sigue corriendo después del
primer segundo, el agente está trabajando de verdad. Ya puedes cerrar SSH.

Así luce `tail -f ops/relay/state/watchdog.log` cuando un modelo recibe 429,
rota sin gastar intento, pasa `verify_cmd` y deja el commit en `relay/v1`:

```text
2026-12-13T03:00:01Z watchdog started in /home/ubuntu/proyectos/miapp-relay on relay/v1
2026-12-13T03:00:02Z == T01 (Add a health check endpoint) pool=code attempts<=3
2026-12-13T03:00:02Z T01 attempt 1/3 with opencode/big-pickle
2026-12-13T03:00:08Z T01: opencode/big-pickle is out of quota (exit 1); not counted as a failure
2026-12-13T03:00:09Z T01 attempt 1/3 with opencode/second-model
2026-12-13T03:02:41Z T01: done with opencode/second-model
2026-12-13T03:02:46Z watchdog stopped (no runnable tasks left). pending=1 running=0 done=1 blocked=0 skipped=0
```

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
python3 ops/relay/queue.py ready           # tareas que podrían arrancar ya, con su grupo
python3 ops/relay/queue.py prompt T01      # ve exactamente lo que recibe el agente
python3 ops/relay/queue.py unblock T07 [T08...] # o: unblock --all (limpia contadores de fallos y state/*.err; conserva state/partial/)
python3 ops/relay/queue.py reset                # respalda status.json y limpia cuarentenas de modelos (state/cooldown.json)
tail -f ops/relay/state/watchdog.log            # sigue la corrida
ls ops/relay/state/logs/                        # un registro por intento (resumen de fallos de verify en state/<tarea>.err)
bash ops/relay/publish.sh                  # sube relay/* y abre un PR en borrador
```

## Configuración

Todo va en `relay.env` (ignorado por git, sin secretos). Lo importante:

| Variable | Por defecto | |
|---|---|---|
| `RELAY_RUNNER` | `opencode run -m {model} {prompt}` | Cómo llamar a tu agente. `{model}`, `{prompt}` y `{prompt_file}` se entrecomillan solos. |
| `RELAY_TASK_TIMEOUT` / `VERIFY_TIMEOUT` | 1800 / 900 s | Por intento. |
| `RELAY_MAX_HOURS` / `RELAY_MAX_TASKS` | 10 / 0 | Límite de una corrida. |
| `RELAY_MIN_RUNTIME` / `RELAY_MODEL_FAST_FAILS` / `RELAY_MODEL_COOLDOWN` | 5 s / 2 / 1800 s | Cuarentena por modelo tras fallos rápidos consecutivos; cortacircuitos global (`exit 2`) solo cuando todo el grupo está en cuarentena. |
| `RELAY_QUOTA_BACKOFF` / `RELAY_QUOTA_MAX_WAITS` | 900 s / 4 | Espera cuando todo el grupo está sin cuota y esperas antes de `exit 75` (con `RELAY_WAIT_QUOTA=0`). |
| `RELAY_WAIT_QUOTA` / `RELAY_QUOTA_MAX_BACKOFF` | 0 / 1800 s | 1 = espera continua con backoff exponencial con techo (respetando `RELAY_MAX_HOURS`). |
| `RELAY_ERR_FEEDBACK` / `RELAY_ERR_FEEDBACK_LINES` | 1 / 40 | Anexa un resumen acotado de `state/<tarea>.err` al prompt del siguiente modelo tras fallar `verify_cmd`. |
| `RELAY_MIN_DISK_MB` | 1024 | Espacio libre mínimo en MB en `state/` antes de lanzar tareas (`0` lo desactiva; sale con `exit 77`). |
| `RELAY_QUOTA_RE` | 429, rate limit, quota... | Expresión regular extendida (sin distinguir mayúsculas) que se busca en las últimas `RELAY_QUOTA_TAIL` (40) líneas de un intento fallido. |
| `USE_AGY` / `AGY_SANDBOX` | 0 / 0 | 1 = `agy` de Antigravity va primero en cada grupo (ver abajo). |
| `RELAY_PARALLEL` / `RELAY_POOL_PARALLEL` | 1 / vacío | Tareas a la vez, en total y por grupo (`code=2 docs=1`). 1 = en serie (ver abajo). |
| `SANDBOX` / `SANDBOX_DOCKERFILE` | 1 / auto | `0` corre directo en el servidor (no recomendado). Detecta `<relay>/Dockerfile.worker` o `docker/Dockerfile.worker` para auto-build y recuperación ante `exit 125`. |
| `SANDBOX_MOUNTS` / `SANDBOX_PASS_ENV` | vacío | La sesión del agente y los **nombres** de variables de entorno que puede ver. |
| `RELAY_AUTO_PR` / `RELAY_PR_BASE` | 0 / main | Sube la rama y abre un PR en borrador al terminar. |

Ejemplos de `RELAY_RUNNER`:

```bash
RELAY_RUNNER='opencode run -m {model} {prompt}'
RELAY_RUNNER='claude -p {prompt} --model {model}'
RELAY_RUNNER='codex exec -m {model} {prompt}'
RELAY_RUNNER='aider --model {model} --message-file {prompt_file} --yes-always'
```

## Sin cuota

Los modelos gratuitos se quedan sin cuota, muchas veces a media noche. Cuando un intento
falla y su registro termina con un mensaje de cuota (`429`, `rate limit`, `quota exceeded`,
`RESOURCE_EXHAUSTED`... ver `RELAY_QUOTA_RE`), freeshift:

1. No lo cuenta como fallo: no gasta un intento y no toca el cortacircuitos.
2. Guarda lo que el agente había escrito como parche en `state/partial/`, regresa el clon
   al último commit limpio y le da la tarea al siguiente modelo del grupo.
3. Si todos los modelos sanos del grupo están sin cuota, espera `RELAY_QUOTA_BACKOFF` segundos y
   vuelve a intentar la misma tarea desde ese commit limpio.
4. Con `RELAY_WAIT_QUOTA=0` (por omisión): después de `RELAY_QUOTA_MAX_WAITS` esperas (o si la
   siguiente espera rebasaría `RELAY_MAX_HOURS`), deja la tarea `pending`, no `blocked`, y detiene
   la corrida con código de salida `75`.
5. Con `RELAY_WAIT_QUOTA=1`: sigue esperando con backoff exponencial acotado (duplicando desde
   `RELAY_QUOTA_BACKOFF` hasta `RELAY_QUOTA_MAX_BACKOFF` segundos, tanto en serie como en paralelo),
   recortando el `sleep` a `RELAY_MAX_HOURS` y terminando limpio con código `0` si se agota el presupuesto horario.

Un timeout no es un error de cuota: ese modelo sí trabajó, así que el intento cuenta.
Algunas CLI imprimen el error de cuota y salen con 0 sin cambios; eso también cuenta como sin cuota.

## CLI de Antigravity (agy), opcional

Pon tus modelos de `agy` en `models.conf` y actívalo en `relay.env`:

```bash
# models.conf
agy   gemini-4-neon-medium
# relay.env
USE_AGY=1
```

Así cada grupo empieza con `agy:<modelo>`, y el resto del grupo toma la tarea cuando agy
falla, se niega o se queda sin cuota. agy usa su propia plantilla:

```bash
RELAY_AGY_RUNNER='agy -p {prompt} --model {model} --dangerously-skip-permissions'
```

La imagen del sandbox no trae agy, así que por defecto agy corre **en el servidor**, en el
clon del relevo, con los permisos de tu usuario (`AGY_SANDBOX=0`): la misma confianza que
`SANDBOX=0`. `verify_cmd` sigue corriendo en el sandbox. Si construyes una imagen con agy y
montas su sesión, pon `AGY_SANDBOX=1`. `doctor.sh` revisa las líneas de agy, la plantilla y el binario.

## Modo en paralelo (opcional)

Por omisión freeshift corre una tarea a la vez. Para correr al mismo tiempo
tareas independientes, en `relay.env`:

```bash
RELAY_PARALLEL=3                    # como máximo 3 tareas a la vez
RELAY_POOL_PARALLEL="code=2 docs=1" # y como máximo estas por grupo
```

- **Solo arrancan las tareas listas.** Una tarea arranca cuando todo su `depends_on`
  está terminado *y unido*, así que siempre ve el código del que depende.
- **Un clon por tarea.** Cada tarea corre en su propio clon local desechable en
  `state/workers/`, con su propio contenedor y los mismos intentos, cambio de modelo
  y `verify_cmd` que en serie. Tu clon del relay solo lo toca la unión.
- **Una unión a la vez.** El watchdog une cada commit verificado a `relay/*` en el
  orden en que terminan. Si no entró nada mientras tanto, es un avance directo
  (fast-forward); si no, hace cherry-pick y vuelve a correr `verify_cmd` encima de lo
  que ya entró, para que no lleguen a la rama dos cambios que solo pasan por separado.
- **Un conflicto repite la tarea.** Un conflicto al unir, o un `verify_cmd` que falla
  después de unir, regresa la tarea a pendiente para correrla otra vez sobre los
  commits nuevos. Tras `RELAY_MERGE_RETRIES` repeticiones (1 por omisión) queda bloqueada.
- **La cuota es compartida.** Los modelos de un grupo comparten una cuota; deja el tope
  de cada grupo igual o menor que su número de modelos (`doctor.sh` avisa si no). Un
  modelo que un worker encuentra sin cuota lo saltan los demás durante
  `RELAY_QUOTA_BACKOFF` segundos; un grupo con todos sus modelos en espera no arranca
  tareas nuevas hasta que vuelva uno.
- **Detenerlo.** Los límites de tiempo y de tareas dejan de arrancar tareas y esperan
  a las que corren. Ctrl+C detiene cada worker y su contenedor; sus tareas vuelven a
  pendiente. Sin cuota (`75`), cortacircuitos (`2`), fallo de build de imagen (`76`) y
  poco espacio en disco (`77`) detienen la corrida limpiamente al terminar las tareas en curso.

Los commits entran en el orden en que terminan las tareas, no en el de la cola. Las
tareas que editan las mismas líneas chocan y se repiten, así que el modo en paralelo
rinde con tareas que tocan archivos distintos. Las cuarentenas de modelos (`state/cooldown.json`)
y los builds de imagen (`state/docker-build.lock`) se comparten entre todos los workers con `flock`.

## Operación 24/7 (`systemd`) y códigos de salida

Para correr freeshift sin supervisión 24/7 en un VPS, instala [examples/freeshift.service](examples/freeshift.service):

```bash
sudo cp examples/freeshift.service /etc/systemd/system/freeshift-miapp.service
# Edita User, WorkingDirectory (tu clon del relay) y opcionalmente EnvironmentFile
sudo systemctl daemon-reload
sudo systemctl enable --now freeshift-miapp.service
journalctl -u freeshift-miapp.service -f
```

La unidad configura `RELAY_WAIT_QUOTA=1`, `Restart=on-failure`, `RestartSec=30`,
`KillMode=control-group` y `RestartPreventExitStatus=0 2 76 77` para reiniciar tras
caídas o reinicios del servidor sin ciclar en paradas terminales:

| Código | Significado | Estado de la tarea |
|---|---|---|
| `0` | Cola terminada o presupuesto de tiempo/tareas alcanzado | limpia / `pending` |
| `2` | Cortacircuitos global (todos los modelos del grupo en cuarentena) | `pending` |
| `75` | Sin cuota (`RELAY_WAIT_QUOTA=0`) | `pending` |
| `76` | Imagen Docker del worker ausente y falló `docker build` | `pending` |
| `77` | Espacio libre en `state/` por debajo de `RELAY_MIN_DISK_MB` | `pending` |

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
| El agente ejecuta código en el servidor vía `.git` | Cada git del relevo corre con hooks, fsmonitor, firmas y `protocol.ext` apagados; `sanitize_git` descarta `.git/config` si es symlink y limpia hooks, filtros, drivers diff/merge, `remote.*.uploadpack`/`receivepack`, `core.gitProxy` y `core.alternateRefsCommand` antes de tocar git. |
| El agente escapa vía socket Docker | `sandbox_wrap` rechaza montar `docker.sock` y `doctor.sh` falla si `SANDBOX_MOUNTS` lo expone. |
| El agente lee tus secretos | Docker sin capacidades extra y sin el entorno del servidor, salvo los nombres que listes. `verify_cmd` corre en el mismo sandbox. |
| Un agente atorado sigue corriendo | Los contenedores corren con `--init`, se eliminan con timeout acotado tras cada intento y se barren al inicio, al salir y entre tareas. |
| Se cuela un cambio malo | Solo se guarda si pasa `verify_cmd`; un commit por tarea, fácil de revertir. Si falla `verify_cmd`, guarda resumen de causa raíz en `state/<tarea>.err`. |
| Un modelo roto o mala config quema la cola | Los modelos con fallos rápidos entran en cuarentena (`state/cooldown.json`) mientras los sanos continúan; el cortacircuitos (`exit 2`) solo para si todo el grupo queda en cuarentena. |
| Se borra la imagen Docker a mitad de turno | Se reconstruye sola desde `Dockerfile.worker` bajo `flock` al arrancar o ante `exit 125`; si el build falla sale con `76` y deja la tarea `pending`. |
| Se acaba la cuota a las 3 a. m. | Siguiente modelo, luego espera (o espera exponencial continua con `RELAY_WAIT_QUOTA=1`); la tarea queda `pending`, nunca `blocked`. |
| Se llena el disco del VPS | `RELAY_MIN_DISK_MB` frena limpiamente con `exit 77` antes de lanzar tareas y las deja en `pending`. |
| Tareas en paralelo se rompen entre sí | Se unen de una en una; `verify_cmd` vuelve a correr tras un cherry-pick; un conflicto repite la tarea. |

Docker aísla, pero no es una barrera de seguridad contra un atacante decidido.
Úsalo en un VPS que no tenga nada que no puedas perder, con un modelo al que le
confíes tu código.

### Verificar integridad de releases

Cada release a partir de `v0.3.0` adjunta `SHA256SUMS.txt` y atestaciones criptográficas **SLSA Build Provenance** de GitHub Actions. Consulta [SECURITY.md](SECURITY.md) para versiones soportadas, reporte privado y comandos de verificación:

```bash
grep "  freeshift-v0.3.0-bundle.tar.gz$" SHA256SUMS.txt | sha256sum -c -
gh attestation verify freeshift-v0.3.0-bundle.tar.gz --owner danielherrodri
```

## Límites

- No hay tope de archivos que una tarea puede cambiar ni presupuesto de tokens o costo:
  los únicos límites son de tiempo (`RELAY_MAX_HOURS`, los timeouts) y de número de tareas.
- Una cola y un clon del relay. Varias tareas a la vez solo con `RELAY_PARALLEL`
  (apagado por omisión), y comparten la cuota de cada grupo.
- Tu `verify_cmd` es el único juez. Una prueba débil deja pasar un cambio débil.

## Problemas comunes

**Todos los modelos fallan en 1 segundo con `Invalid model reference: {model`.**
Se cortó la plantilla del runner. Lee [docs/the-brace-bug.md](docs/the-brace-bug.md):
dos comportamientos de bash que freeshift evita y que `doctor.sh` revisa.

**Una tarea quedó `blocked`.** Lee `state/<tarea>.err` (resumen de causa raíz con contexto de errores y cola final) y `state/logs/<tarea>-*.log`, corrige la especificación o la prueba, corre `queue.py unblock <tarea>` (o `unblock --all`) para limpiar contadores de fallos y borrar `.err` (los parches en `state/partial/` se conservan), y arranca de nuevo.

**La imagen Docker del worker faltaba o fue borrada con `prune` (`exit 125`).** `watchdog.sh` verifica `SANDBOX_IMAGE` al arrancar y ante un `exit 125` a mitad de turno, reconstruyéndola automáticamente desde `Dockerfile.worker` con un `flock` compartido (`state/docker-build.lock`) sin gastar intento ni disparar el cortacircuitos. Si `docker build` falla, la corrida se detiene limpiamente con código 76 y deja la tarea `pending` (revisa `state/logs/docker-build.log`).

**La corrida se detuvo por "circuit breaker" (`exit 2`).** Todos los modelos candidatos del grupo de la tarea tuvieron fallos rápidos consecutivos (`< RELAY_MIN_RUNTIME`) y entraron en cuarentena (`state/cooldown.json`): venció la sesión, falta la CLI en la imagen o cambió la lista de modelos. Corre `doctor.sh`, corrige la causa (o corre `queue.py reset` para limpiar cuarentenas) y vuelve a arrancar. Ninguna tarea quedó marcada como fallida.

**La corrida se detuvo por "out of quota" (`exit 75`).** Todos los modelos de un grupo siguieron respondiendo con error de cuota (con `RELAY_WAIT_QUOTA=0`). La tarea sigue `pending`; arranca el watchdog cuando regrese la cuota, agrega modelos a ese grupo o activa `RELAY_WAIT_QUOTA=1` para seguir esperando con backoff exponencial con techo. Lo que el agente había escrito está en `state/partial/`.

**Poco espacio en disco (`exit 77`).** El espacio libre en `state/` bajó de `RELAY_MIN_DISK_MB` (1024 MB por omisión). La corrida se detiene limpiamente dejando las tareas en `pending` para no llenar el disco del VPS.

**Operación 24/7 con `systemd`.** Copia [examples/freeshift.service](examples/freeshift.service) a `/etc/systemd/system/`, ajusta `User` y `WorkingDirectory` a tu clon del relay y actívalo. Usa `RELAY_WAIT_QUOTA=1` y `RestartPreventExitStatus=0 2 76 77` para reiniciar tras caídas pero no ciclar si la cola terminó (`0`), todo el grupo entró en cuarentena (`2`), falló el build de la imagen (`76`) o falta disco (`77`).

## Pruebas

```bash
bash tests/test_runner.sh                 # marcadores, cuota, imagen Docker, .err y disco
bash tests/test_install.sh                # instalador y --update
python3 -m unittest discover -s tests     # lógica de la cola, unblock y reset
bash tests/e2e.sh                         # corrida completa con un agente falso, sin Docker
bash tests/e2e-docker.sh                  # lo mismo en modo Docker (construye antes la imagen)
bash tests/e2e-parallel.sh                # modo en paralelo con un agente falso, sin Docker
```

## Licencia

MIT. Ver [LICENSE](LICENSE).
