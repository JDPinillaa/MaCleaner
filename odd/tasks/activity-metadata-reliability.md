# Activity metadata reliability

Harden Spotlight/activity metadata behavior and deterministic reporting on `fix/activity-metadata-reliability`, based on `dev`.
The approved scope preserves the read-only product behavior and existing CLI contracts except for the corrections below.

## Specs

### S1 — Current filesystem modification date

> **Evitar falsas fechas de apertura por Spotlight desactualizado.**
> Comparar la fecha de última apertura con la fecha de modificación actual del archivo, no únicamente con la almacenada en el índice de Spotlight.

### S2 — CLI activity-read failure behavior

> **Probar el comportamiento completo ante errores de metadatos.**
> Verificar a través del CLI que el archivo afectado:
> - desaparece de los candidatos;
> - no incrementa los protegidos;
> - genera una advertencia;
> - produce salida 1;
> - no oculta los demás resultados.

### S3 — Deterministic Spotlight test seam

> **Introducir una seam de prueba para Spotlight.**
> Inyectar el lector de metadatos en `MaCleanerCore` para simular fechas conocidas, errores y `used == modified`, sin depender del estado real de Spotlight ni agregar hooks de testing al comando público.

### S4 — Associated deterministic cleanups

> **Dejar dos correcciones pequeñas asociadas:**
> - ordenar y deduplicar las rutas ilegibles;
> - eliminar la asignación innecesaria de `files` en el modo detallado.

## Tasks

- T1 — S1-S3 — bounded worker: implement activity reliability and focused tests, test-first — commit: `91fabc0`
- T2 — S4 — parent inline: deterministic unreadable paths and summary allocation cleanup with tests — commit: `3eea598`
- T3 — S1-S4 — parent: full verification, native assessment/review as routed, and final work-unit evidence — commit: n/a (verification; closure recorded in the final docs commit)

## Log

- L0 — Prior user-approved extension scope: "Listo, ahora tambien me gustaria que ademas de los directorios que muestra como candidatos, muestre las extensiones de archivos que contienen".
- L0.1 — PR #2 (`b3d128a`) implemented that extension output and was merged into `dev` before this reliability work; S1-S4 do not remove or reauthorize it.
- L1 — User request: "Listo, merge hecho, cual verias tu como el siguiente paso logico?"
- L2 — Approved proposal context: create `fix/activity-metadata-reliability` toward `dev`; address S1-S4, then full verification. No deletion/cleanup feature and no release are included.
- L3 — User authorization: "Listo, llevemoslo a cabo"
- L4 — T1 evidence: parent observed 22/22 tests passing and committed `91fabc0`. The cohesive implementation/tests/spec slice is 490 diff lines (457 insertions, 33 deletions); it remains one work unit rather than splitting behavior from its tests.
- L5 — T2 evidence: parent observed 23/23 tests passing and committed `3eea598` (51 insertions, 4 deletions). Native assessment: medium risk, review not due.
- L6 — T3 final evidence: S1-S4 verified by 23/23 tests, successful CLI help rendering, and clean diff checks. Full committed range versus `origin/dev`: medium risk, review not due. No push or PR was authorized in this request.
