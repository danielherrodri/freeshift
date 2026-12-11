# freeshift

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
estilo Ralph, [tsk](https://github.com/dtormoen/tsk), [Open SWE](https://github.com/Open-SWE/open-swe)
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
(OpenCode por defecto).

```bash
# 1. Agrega freeshift a tu proyecto
cd ~/proyectos/miapp
mkdir -p ops && cp -R /ruta/a/freeshift/relay ops/relay
cp ops/relay/models.conf.example ops/relay/models.conf
cp ops/relay/relay.env.example   ops/relay/relay.env

# 2. Escribe tu cola (parte de examples/TASKS_QUEUE.json y examples/specs/)
cp /ruta/a/freeshift/examples/TASKS_QUEUE.json ops/relay/
cp -R /ruta/a/freeshift/examples/specs ops/relay/specs
python3 ops/relay/queue.py validate

# 3. Construye la imagen del sandbox (agrégale lo que necesita tu verify_cmd: ahí corre también)
docker build -f /ruta/a/freeshift/docker/Dockerfile.worker -t freeshift-worker:latest .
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

Mira los primeros 30 segundos. Si la primera tarea sigue corriendo después del
primer segundo, el agente está trabajando de verdad. Ya puedes cerrar SSH.

## La cola

`TASKS_QUEUE.json` se revisa y se versiona como código. No cambia durante una corrida.

| Campo | Qué es |
|---|---|
| `id`, `title` | Obligatorios. El id aparece en commits y registros. |
| `prompt` / `spec` | Qué hacer. `spec` apunta a `specs/<SPEC>.md`. Uno de los dos es obligatorio. |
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
bash ops/relay/publish.sh                  # sube relay/* y abre un PR en borrador
```

## Configuración

Todo va en `relay.env` (ignorado por git, sin secretos). Los ejemplos de
`RELAY_RUNNER` para OpenCode, Claude Code, Codex y Aider están en
[relay.env.example](relay/relay.env.example) y en el [README en inglés](README.md#configuration).

## Alertas por Telegram (opcional)

```bash
export RELAY_TELEGRAM_TOKEN=...   # de @BotFather
export RELAY_TELEGRAM_CHAT=...
```

Viven solo en la terminal del servidor. Nunca se escriben en el repo ni entran al
contenedor (`doctor.sh` falla si lo intentas).

## Problemas comunes

**Todos los modelos fallan en 1 segundo con `Invalid model reference: {model`.**
Se cortó la plantilla del runner. Lee [docs/the-brace-bug.md](docs/the-brace-bug.md):
dos comportamientos de bash que freeshift evita y que `doctor.sh` revisa.

**Una tarea quedó `blocked`.** Lee `state/logs/<tarea>-*.log`, corrige la
especificación o la prueba, corre `queue.py unblock <tarea>` y arranca de nuevo.

**La corrida se detuvo por "circuit breaker".** Algo fuera de las tareas está roto:
la sesión del agente venció, a la imagen le falta la CLI o cambió la lista de modelos.
Corre `doctor.sh` y vuelve a arrancar. Ninguna tarea quedó marcada como fallida.

## Licencia

MIT. Ver [LICENSE](LICENSE).
