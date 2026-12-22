# Cómo hacer que FreeShift corrija su propia cola sin pagar una API

Este piloto parte de FreeShift v0.2.2 en un clon desechable. Una persona o
una IA redacta el contrato. Tú revisas los cambios permitidos. Qwen propone
expresiones de Python y FreeShift decide si cumplen pruebas externas. El
resultado se queda en el laboratorio para que lo revises.

| Tarea | Qué debe demostrar |
| --- | --- |
| GATE01 | Omitir una revisión humana mantiene bloqueado el trabajo dependiente. Completarla lo habilita. |
| TEXT02 | Una instrucción en blanco sin especificación se rechaza. Una especificación válida por sí sola sigue funcionando. |
| REVIEW | El proceso se detiene y deja un parche acumulado con evidencia de cada intento. |

La versión de trabajo comprueba también los antecesores indirectos. El parche
del modelo reproduce los fallos en la base histórica. Aplicarlo directamente
a una versión más reciente podría deshacer mejoras.

## Preparación

Trabaja desde la raíz del código fuente de FreeShift. Necesitas Linux, Python
3.10 o posterior, Git, el motor local de Docker y un directorio privado. Usa
un repositorio de confianza sin datos personales ni secretos. Si faltan las
imágenes o los pesos, consulta las [descargas fijadas](offline.md#reproduce-from-the-repository-root).
Esas descargas iniciales requieren internet. Cada contenedor de inferencia y
comprobación usa un núcleo, hasta 2800 MiB y red deshabilitada. El tiempo,
el almacenamiento y la electricidad dependen de tu equipo.

```bash
model="$HOME/.cache/freeshift/model.gguf"
sha=cc324af070c2ecbfd324a30884d2f951a7ff756aba85cb811a6ec436933bb046
lab="$HOME/freeshift-prueba"
relay/freeshift models available --free-only "$(dirname "$model")"
python3 relay/plan.py inspect examples/self-batch.json
relay/freeshift improve --self --plan examples/self-batch.json --dest "$lab"
cat "$lab/plan.json"
```

Usa una ruta nueva para cada laboratorio. Comprueba el hash del modelo, el
commit base, las instrucciones, el alcance y el resumen de `inspect`.
Las dos tareas escriben en el mismo archivo y se ejecutan en orden. El
ejemplo limita cada tarea a dos intentos de 180 segundos. El modelo recibe
la instrucción y, según `edit.include_anchor`, la expresión que debe cambiar.
En el segundo intento se invierte esa opción. Solo usa instrucciones sin secretos.

## Ejecución tras revisar el contrato

El hash siguiente corresponde al ejemplo exacto. Si cambia, vuelve a revisar
el plan antes de autorizarlo.

```bash
relay/freeshift run --budget 0 --lab "$lab" --model "$model" --sha256 "$sha" \
  --approve 8722a58d72dd209cf51126bbdf9c09420e9e650c51510c7679e8583c1bd72fde --overnight
relay/freeshift report --lab "$lab"
git -C "$lab/candidate" diff --check
git -C "$lab/candidate" diff
```

Sin `--overnight` se ejecuta un intento. Si el estado queda en `prepared`
o `retry`, puedes repetir el comando con el mismo laboratorio. El supervisor
comprueba la base, sus propios archivos, las evidencias y el parche anterior.
Conserva los cambios aceptados si el siguiente intento falla.

- `waiting` indica una revisión humana pendiente. Revisa `report.json`,
  los archivos `*.accepted.patch` y `candidate.patch`. El último parche
  contiene todos los cambios aceptados desde la base.
- Solo quien aprueba debe usar `relay/freeshift review --lab "$lab" --task REVIEW
  --approve HASH_DEL_PLAN --patch-sha256 HASH_DEL_PARCHE` con los hashes revisados.
  La aprobación queda registrada localmente. Una revisión inicial sin parche usa
  `none`. El comando no publica cambios ni arranca más tareas.
- `review` señala el fin de la ejecución. `blocked` agota los intentos.
  Si una interrupción deja el estado en `running`, conserva la evidencia,
  inspecciona lo ocurrido y utiliza un laboratorio nuevo.

## Alcance real

Este modo admite sustituciones de expresiones en `relay/queue.py` con un
catálogo fijo de pruebas. Para redactar otro plan, parte de
[este ejemplo](../examples/self-batch.json), fija un commit, separa los
cambios por tarea y usa anclas que existan en la base. Los identificadores
de aceptación pertenecen al supervisor. El modelo no puede elegir comandos
ni aprobar su propio cambio. Los hashes detectan cambios accidentales.
Quien controla el equipo y los informes sigue siendo de confianza.

El modo histórico de `watchdog.sh` puede conectarse a servicios externos.
No lo uses para ejecutar estos contratos. El presupuesto cero se aplica
al ejecutor local descrito aquí.
