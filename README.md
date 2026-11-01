# Sonda

Reproductor de música propio, **100 % offline**, ligero y muy personalizable. Un solo código en Flutter para **Android (.apk)**, **Windows (.exe)**, **Mac (.dmg)** e **iPhone (.ipa)**.

## Qué hace

- **Sin internet, sin cuentas, sin anuncios.** Tu música vive en la carpeta privada de la app.
- **Suena en segundo plano**: con la pantalla apagada, el móvil bloqueado o la app minimizada. Controles en la notificación, la pantalla de bloqueo y los auriculares Bluetooth. Se pausa sola al desconectar los auriculares.
- **Importación sencilla** de mp3, m4a, flac, wav, ogg, opus y **mp4** (también mkv, webm y mov). En PC puedes arrastrar archivos o carpetas a la ventana, o usar "Importar carpeta".
  - Lee título, artista, álbum y portada de las etiquetas. Si no las hay, entiende nombres tipo `Artista - Canción (Official Video).mp3`.
  - Si junto a la canción hay un `.lrc` o `.txt` con el mismo nombre, la letra se añade sola.
  - No importa dos veces el mismo archivo.
- **Fundido (crossfade)** entre canciones, de 0 a 12 s, con curva de potencia constante para que el volumen no baje en la mezcla. También puede fundir al pulsar "siguiente".
- **Portadas cuadradas personalizables**: elige cualquier imagen y se recorta y optimiza sola.
- **Tema dinámico**: toda la app toma el color de la portada de lo que suena, con fondo animado en el reproductor. Cada canción puede tener su propio color y estilo (Vibrante, Expresivo, Suave, Neón o Monocromo).
- **Letras** sincronizadas (.lrc) que se resaltan al ritmo de la canción (tócalas para saltar a esa parte), o letra en texto. Incluye un modo para **sincronizar tú mismo** una letra tocando al empezar cada línea.
- Favoritas, listas con portada propia, cola editable, aleatorio, repetir, búsqueda sin tildes, ordenar por más escuchadas, temporizador de apagado con fundido, velocidad de reproducción y "saltar silencios" (Android).
- **Volumen general** y **volumen por canción** (se guardan), para nivelar las que suenan demasiado fuerte.
- **Volumen uniforme** (desactivable): al analizar cada canción se mide su sonoridad y al reproducirla se ajusta para que todas suenen al mismo nivel, sin recortes.
- **Ecualizador** de cinco bandas con presets (Plano, Graves, Voz, Agudos, Rock, Pop, Electrónica, Acústica, Noche) o ajuste manual; en Android usa el ecualizador del sistema y en Windows filtros de ffmpeg dentro de libmpv.
- **Modo karaoke**: letra a pantalla completa, línea a línea con la siguiente esperando debajo, y la pantalla no se apaga.
- **Copia de seguridad**: un zip con toda la biblioteca (música, portadas, letras, espectros y listas). En PC se guarda donde elijas; en el móvil se comparte (Archivos, Drive...). "Añadir desde una copia" mezcla sin duplicar: sirve para pasar la biblioteca del PC al móvil o al revés.
- Canciones agrupadas por **artista** y por **álbum**, y una pantalla de novedades tras cada actualización.
- **Descargas vigiladas** (Android): al abrir Sonda busca música o vídeos nuevos en la carpeta Descargas y ofrece importarlos desde Inicio.
- **Sincronización por Wi-Fi** PC ↔ móvil sin cables ni internet: Ajustes → Sincronizar en los dos dispositivos, tocar el otro y escribir su código de 6 cifras. Se copian en ambos sentidos las canciones (con portada, letra y espectro), las listas y las favoritas que falten; nunca borra nada. Si la red no deja descubrir dispositivos, se puede conectar por IP.
- **Letras automáticas con Whisper** (solo PC): `whisper-cli` (whisper.cpp) va incluido en el instalador; el modelo (base 148 MB o small 488 MB) se descarga una vez desde Ajustes y después todo funciona sin internet. Desde el panel de letra de una canción, o "todas las canciones sin letra" en Ajustes. Las letras pasan luego al móvil con la sincronización.
- **Vídeo**: los mp4 se escuchan como audio por defecto (menos batería) y con el botón de vídeo se ven a pantalla completa, continuando por donde iba la canción. Si lo que suena es un mp4, su imagen se ve de fondo en Inicio, Canciones y Listas (no en Ajustes), teñida de morado y difuminada (en el móvil en vertical, recortada al centro). Se desactiva con "Fondos animados" en Ajustes. Si un mp4 no trae portada, Sonda mira varios fotogramas y usa el más colorido como miniatura (también se puede elegir desde "Editar canción" con el botón "Fotograma del vídeo").
- **Fusión** (mashup): una canción nueva hecha con dos. Cada una se separa en el propio dispositivo en voz, música y batería (sherpa-onnx con Spleeter «Rápida» o UVR MDX-Net Voc_FT «Alta calidad», más una separación armónico/percusiva con filtros de mediana para la batería) y se analiza su estructura: compases (pulso, tiempo fuerte), frases de 4/8/16 compases y partes (intro, estrofa, estribillo, puente, instrumental, final) con una matriz de autosimilitud de acordes, timbre, energía y melodía de la voz, segmentación por programación dinámica y agrupación de partes repetidas. Después las partes de las dos canciones se van turnando, cada una a su tempo, unidas como lo haría un DJ (mezcla con cambio de graves si los tempos casan, eco, subida con ruido y filtro, parón de plato, la voz sola, la voz de una sobre la batería de la otra) y, si encajan en tempo y tono, un estribillo mashup con la música de una y la voz de la otra (WSOLA y cambio de tono). Duración corta/normal/larga, reparto entre las dos y «Otra versión». Se escucha entera antes, tocando cualquier parte para saltar a ella, y se guarda en el álbum «Fusiones»; el vídeo va siguiendo a la canción de cada parte (libmpv en PC, Media3 Transformer en Android). Las canciones analizadas se guardan en caché (Biblioteca/tmp/separadas).
- **Espectro real**: al importar, cada canción se analiza una vez (FFT en segundo plano) y se guarda su espectro en `Biblioteca/espectros`. Mientras suena, unas barras sutiles de fondo (Inicio y reproductor) siguen las frecuencias reales de la canción sin gastar batería.
- **Logo animado al abrir** (3 s, desactivable): una S hueca que se llena con las barras del espectro de una canción tuya, y la música sigue sonando después del logo.
- **El logo vive**: la S de arriba a la izquierda y, en Windows, el icono de la ventana y de la barra de tareas mueven sus barras con la música y se llenan de morado unos segundos al cambiar de canción. Solo se anima mientras suena algo (desactivable en Ajustes).
- En PC: barra de avance arrastrable como en YouTube, atajos de teclado (espacio, ← → 5 s, ↑ ↓ volumen, N/P siguiente/anterior, M silencio), **teclas multimedia** del teclado aunque la ventana no esté delante, **icono en la bandeja** (al cerrar la ventana mientras suena, la música sigue; se cierra del todo desde el icono, y se puede desactivar en Ajustes) y la ventana recuerda su tamaño y posición.
- Recuerda la cola y el punto donde lo dejaste.

### Sobre los mp4

Por defecto se reproduce solo el **audio** del mp4 con su calidad original, así gasta muy poca batería. Con el botón de vídeo (en la lista o en el reproductor) se ve la imagen a pantalla completa.

## Descargar

Descargas directas de la última versión (hay que tener la sesión de GitHub iniciada porque el repositorio es privado):

- Android: https://github.com/Iker2402/Sonda/releases/latest/download/Sonda.apk
- Windows (instalador): https://github.com/Iker2402/Sonda/releases/latest/download/Sonda-Setup.exe
- Windows (portable): https://github.com/Iker2402/Sonda/releases/latest/download/Sonda-portable.zip
- Linux (AppImage): https://github.com/Iker2402/Sonda/releases/latest/download/Sonda-Linux.AppImage

Todas las versiones están en la página de [Releases](https://github.com/Iker2402/Sonda/releases). Cada cambio en `main` compila la app en GitHub Actions y, si el APK va firmado (ver abajo), publica o actualiza la release de la versión que indica `pubspec.yaml`. Los archivos sueltos también quedan en el apartado *Artifacts* del run.

Para instalar el apk en el móvil: abre el enlace de Android en el navegador del móvil, toca el archivo descargado y acepta instalar desde esa fuente.

En Linux: dale permiso de ejecución al AppImage (clic derecho › Propiedades › Permitir ejecutar, o `chmod +x Sonda-Linux.AppImage`) y ábrelo. Lleva dentro libmpv y lo que necesita; funciona en distribuciones de 2022 en adelante (Ubuntu 22.04, Debian 12, Fedora 36…). Si tu sistema no tiene FUSE: `./Sonda-Linux.AppImage --appimage-extract-and-run`.

### Mac e iPhone (gratis, sin App Store)

- Mac: https://github.com/Iker2402/Sonda/releases/download/apple/Sonda.dmg
- iPhone: https://github.com/Iker2402/Sonda/releases/download/apple/Sonda.ipa

Se compilan solo a mano (Actions › Compilar app › Run workflow › «Mac e iPhone» o «Todo»), porque en un repositorio privado los minutos de macOS cuentan x10. Cada compilación buena se publica en la release fija `apple` (marcada como prerelease para que `latest` siga siendo la del apk y el exe).

- **Mac**: abre el .dmg y arrastra Sonda a Aplicaciones. Va sin firma de Apple (firma ad hoc): la primera vez macOS la bloquea; ve a Ajustes del Sistema › Privacidad y seguridad › «Abrir igualmente». Si dice que está dañada: `xattr -dr com.apple.quarantine /Applications/Sonda.app` en el Terminal.
- **iPhone**: el .ipa va sin firmar. Se instala desde el PC con [Sideloadly](https://sideloadly.io) o [AltStore](https://altstore.io) y un Apple ID gratuito; Apple obliga a renovarla cada 7 días (AltStore lo hace solo si el PC está encendido en la misma wifi). Con iOS 14.0–16.6.1, 16.7 RC o 17.0, [TrollStore](https://github.com/opa334/TrollStore) la instala para siempre. Activa el Modo desarrollador del iPhone (Ajustes › Privacidad y seguridad) la primera vez.
- Diferencias: usan libmpv de media-kit, que solo trae el ecualizador entre los filtros de ffmpeg y no codifica. Por eso el Sonido 360° y el Realce no están, y la Fusión se guarda como WAV (solo sonido). En el iPhone, lo que copies a Archivos › En mi iPhone › Sonda aparece en Inicio para importarlo.

### Firma del APK

Para que cada versión nueva se instale **encima** de la anterior sin perder la biblioteca, el APK debe firmarse siempre con la misma clave. Añade estos secretos al repositorio (Settings → Secrets and variables → Actions):

- `ANDROID_KEYSTORE_BASE64`: el archivo `.jks` en base64
- `ANDROID_KEYSTORE_PASSWORD`: su contraseña (alias `sonda`)

Sin ellos la compilación usa una clave de depuración temporal.

## Desarrollo

```bash
flutter pub get
flutter run            # en un móvil Android conectado
flutter run -d windows # en Windows
flutter test
```

Estructura:

- `lib/services/audio_handler.dart`: motor de reproducción (dos reproductores para el crossfade, segundo plano con audio_service).
- `lib/services/library_service.dart`: carpeta de la app, importación, portadas, letras y listas (`library.json`).
- `lib/services/media_processing.dart`: lectura de etiquetas y procesado de portadas en segundo plano.
- `lib/ui/`: pantallas.

## Próximas ideas

- Escanear un código QR en vez de escribir el código al sincronizar.
- Modelos de Whisper más grandes (medium) para letras aún más precisas.
