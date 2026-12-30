# MaCleaner

MaCleaner es una herramienta para inspeccionar y limpiar archivos de caché de usuario en macOS. Incluye una utilidad de línea de comandos de solo lectura (`macleaner`) y una aplicación de escritorio nativa en SwiftUI (`MaCleanerApp`), ambas impulsadas por `MaCleanerCore`. La CLI no elimina, mueve ni modifica archivos; las acciones de envío a la Papelera están disponibles de forma interactiva en la aplicación de escritorio con confirmación explícita.

## Escaneo desde la línea de comandos

Requiere macOS 26 o posterior y Swift 6.2 o posterior para compilar desde el código fuente.

```sh
swift run macleaner scan
```

El resumen muestra la cantidad de archivos candidatos, el tamaño lógico total, hasta las cinco carpetas de caché de primer nivel más grandes y el número de rutas ilegibles. Cada fila de carpeta lista las extensiones de sus archivos candidatos, agregadas recursivamente, en minúsculas y ordenadas; los archivos sin extensión se muestran como `(no extension)` en la CLI y como `(sin extensión)` en la aplicación gráfica. Los archivos ubicados directamente en el directorio de caché se agrupan por separado con el mismo formato de extensiones. El filtrado por actividad también filtra estas listas de extensiones. Los tamaños reportados son tamaños lógicos y no garantizan el espacio exacto que se liberaría en disco.

MaCleaner excluye `~/Library/Caches/Homebrew` en todos los escaneos y no lo incluye en los conteos ni en los tamaños. Otras carpetas de caché, como JetBrains, permanecen dentro del alcance.

Para ver la ruta de cada archivo candidato, su tamaño en bytes y sus fechas de actividad, además de cada ruta ilegible por separado:

```sh
swift run macleaner scan --details
```

`Last access` corresponde a la fecha de último acceso registrada por el sistema de archivos. `Last opened` corresponde a la fecha reportada por Spotlight como último uso, cuando puede distinguirse de la fecha de modificación. Ambas se muestran en UTC; las fechas no disponibles o ambiguas aparecen como `unknown`. Un error al leer metadatos no se trata como fecha no disponible, sino que se reporta como ruta ilegible.

Para excluir archivos accedidos o abiertos en los últimos 30 días, o sin ninguna fecha de actividad disponible:

```sh
swift run macleaner scan --protect-recent 30
```

Se puede indicar cualquier número entero positivo de días. El filtro también funciona con `--details`. Sin esta opción, los archivos no se filtran por actividad. Una fecha antigua por sí sola no garantiza que un archivo pueda eliminarse sin consecuencias.

Un candidato es un archivo regular encontrado dentro del directorio de caché del usuario, no una recomendación automática de borrado. El escaneo omite enlaces simbólicos. Si falla el escaneo de una ruta o la lectura de metadatos de actividad solicitada, ambos modos conservan los resultados restantes, emiten una advertencia por error estándar y finalizan con código de salida `1`. El archivo afectado no se cuenta como candidato ni como protegido por el filtro de actividad. El resumen solo lee metadatos de actividad cuando se utiliza `--protect-recent`.

Ejecuta `swift run macleaner scan --help` para consultar la ayuda del comando.

## Aplicación de escritorio en SwiftUI para macOS

Abre `MaCleanerApp/MaCleanerApp.xcodeproj` en Xcode (SDK de macOS 26 o posterior, Swift 6) y ejecuta el esquema `MaCleanerApp`.

La aplicación de escritorio enlaza el paquete local `MaCleanerCore` y se ejecuta sin App Sandbox para poder inspeccionar y mover a la Papelera de macOS los archivos de caché del usuario dentro de `~/Library/Caches`. Permite:

- Escaneo paralelo con indicador de progreso en vivo y cancelación inmediata.
- Explorar carpetas de caché ordenadas por tamaño con cantidad de archivos y extensiones.
- Inspeccionar archivos ordenados por mayor tamaño primero, con búsqueda instantánea, paginación para carpetas grandes, carga diferida de fechas de actividad y acceso directo para mostrar en el Finder.
- Activar o desactivar la protección de archivos recientes (habilitada por defecto en 30 días).
- Mover a la Papelera archivos seleccionados o todos los candidatos elegibles de una carpeta con confirmación explícita y actualización incremental inmediata.

Antes de mover cada archivo, `CacheTrasher` vuelve a validar con rutas frescas sin caché que se trate de un archivo regular sin enlaces simbólicos (ni en el archivo ni en sus carpetas ancestras), dentro de `~/Library/Caches`, fuera de `Homebrew` y no protegido por la ventana de recencia activa.

## Empaquetado e instalación local

Para generar el paquete `Release` (`dist/MaCleaner.app` y `dist/MaCleaner.dmg`) firmado en modo ad-hoc para tu propia Mac:

```sh
./scripts/package-app.sh
```

Para compilar e instalar `MaCleaner.app` directamente en `/Applications`:

```sh
./scripts/package-app.sh --install
```

También admite `--no-dmg` (omite la generación del `.dmg`), `--output-dir <ruta>` y `--install-dir <ruta>`. Ejecuta `./scripts/package-app.sh --help` para ver todas las opciones.

## Desarrollo

Ejecuta `swift test` para correr la suite de pruebas de escaneo, análisis compartido, concurrencia, validaciones de seguridad de `CacheTrasher` y salida de la CLI sobre directorios temporales aislados.

Para compilar la aplicación gráfica desde la terminal:

```sh
xcodebuild -project MaCleanerApp/MaCleanerApp.xcodeproj -scheme MaCleanerApp -configuration Debug build
```

Arquitectura de módulos:

- `MaCleanerCore`: escaneo del sistema de archivos, análisis compartido sincrónico y paralelo, verificación de actividad y operaciones seguras de Papelera, sin depender de la CLI ni de la interfaz gráfica.
- `MaCleanerCLI`: resuelve el directorio de caché del usuario actual y presenta los reportes en terminal.
- `MaCleanerApp`: interfaz nativa en SwiftUI construida sobre `MaCleanerCore`.
