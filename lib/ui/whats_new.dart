import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../app_state.dart';

/// What changed in each version, newest first. Shown once after an update
/// and always available from Ajustes.
const changelog = <String, List<String>>{
  '1.22.2': [
    'Android: el vídeo de fondo vuelve a funcionar exactamente como en la 1.18, la forma que ya iba bien en los móviles. La portada viva del reproductor deja de momento el vídeo en el móvil y se queda con la imagen (sigue flotando y latiendo con la música).',
    'Android: si Sonda se cierra sola, la próxima vez que la abras te dice por qué, con un botón para copiar el informe y pasárselo a Claude, que así puede arreglarlo a la primera.',
  ],
  '1.22.1': [
    'Arreglado: el vídeo de fondo no se veía desde la 1.19 (en el PC y en el móvil), salvo con «Vídeo de fondo en alta resolución» activado. Ahora se ve otra vez, también en resolución normal, que es la que viene puesta.',
    'Android: arreglada la portada viva de las canciones con vídeo, que fallaba al abrir el reproductor. En los móviles estrechos, los botones de abajo del reproductor ya no se salen de la pantalla con una canción con vídeo.',
    'El probador automático ahora mira la pantalla de verdad: reproduce un vídeo que parpadea y comprueba que se ve en el fondo, en la portada viva y a pantalla completa, en Windows y en Android, antes de publicar cada versión.',
  ],
  '1.22.0': [
    'Android Auto: Sonda sale en la pantalla del coche, con Inicio (Mezclar todo, favoritas, añadidas hace poco y las más escuchadas), tus listas, artistas y álbumes, con sus portadas. Puedes buscar y pedir por voz «Pon … en Sonda» (un artista, una lista o una canción). Al arrancar el coche, te ofrece seguir con lo que sonaba.',
    'Como Sonda no viene de Google Play, la primera vez hay que dejar que Android Auto la muestre: abre los ajustes de Android Auto (en el móvil, Ajustes › Dispositivos conectados › Android Auto), toca diez veces «Versión», y luego en el menú de los tres puntos › ajustes para desarrolladores, activa «Fuentes desconocidas».',
    'Cada salida con su sonido: el altavoz del móvil, los auriculares con cable, cada aparato Bluetooth (el coche, unos cascos, un altavoz) y el USB guardan su propio ecualizador, Realce y sonido 360°, y al cambiar de uno a otro vuelve el suyo solo. Una salida nueva empieza con lo que tenías puesto, y con todo apagado el sonido sale tal cual, sin tocarlo. También en Linux; en Windows llegará más adelante. Se quita en Ajustes › «Sonido según por dónde suene».',
    'PC con Windows: Demucs, el separador de la Fusión, usa la tarjeta gráfica (NVIDIA, AMD o Intel) y suele ir mucho más rápido. Si la tarjeta no puede, lo hace el procesador como antes. Se quita en Ajustes › Fusión.',
  ],
  '1.21.0': [
    'Sincronización sola: después de sincronizar una vez con el código, los dos dispositivos quedan emparejados y se sincronizan solos cada vez que los dos tienen Sonda abierta en la misma wifi (en el móvil, con Sonda en pantalla). Las favoritas y las listas se quedan con el último cambio, y lo que borras en uno ya no vuelve desde el otro. Se quita o se olvida un dispositivo en «Sincronizar por Wi-Fi».',
    'Actualizaciones desde Sonda: en Ajustes › Acerca de, «Buscar actualizaciones» mira si hay una versión nueva, te cuenta qué trae y la instala con un toque. El móvil te pide confirmar; en el PC Sonda se cierra y se abre ya actualizada. Como el repositorio es privado, hace falta poner una vez tu clave de GitHub (los pasos están en la misma pantalla). Con ella, Sonda también te avisa sola de las versiones nuevas.',
    'PC: miniventana. Un reproductor pequeño, siempre encima de las demás ventanas, con la portada y los botones. Se abre desde la canción que suena, desde el icono junto al reloj o en Ajustes, y se mueve arrastrándolo.',
    'PC: letra flotante. Una franja siempre encima con la línea de la letra que se está cantando y la siguiente, para seguirla mientras trabajas o juegas.',
    'PC: Discord. Si lo activas en Ajustes, tus amigos ven en tu perfil «Escuchando» con la canción, el artista y la barra de tiempo. Se quita al pausar.',
  ],
  '1.20.0': [
    'Datos y portadas desde internet: a las canciones sin álbum, año, género o portada se les completa lo que falta con MusicBrainz (gratis y abierto). Solo rellena lo vacío, nunca cambia lo que ya tienen. Se hace solo cuando hay internet (en el móvil, solo con wifi) y se puede quitar en Ajustes › Biblioteca. En cada canción, «Completar con internet» lo hace al momento.',
    'Canciones repetidas: en Ajustes › Biblioteca, Sonda encuentra la misma canción guardada dos veces (aunque se llamen un poco distinto, como «(Remastered)» o «(Video Oficial)») y te recomienda la copia con mejor calidad. Al juntarlas no pierdes escuchas, favoritos, letras ni su sitio en tus listas. Las versiones en directo, remezclas y acústicas no cuentan como repetidas.',
    'Trae tus listas de Spotify: en Listas, el botón nuevo lee la descarga de datos de Spotify (o un .csv de Exportify, TuneMyMusic y similares), crea las mismas listas con las canciones que ya tienes y te dice cuáles te faltan. Puedes copiar esa lista de las que faltan.',
    'Portadas vivas: en el reproductor, la portada flota, le cruza la luz y late con el bajo de la canción. Las canciones con vídeo repiten sin sonido sus mejores 8 segundos. Se quita en Ajustes › Apariencia.',
  ],
  '1.19.0': [
    '«Mezclar» en la pantalla de la canción (y en la notificación): cada vez que lo tocas, todas las canciones de la cola cambian de sitio, en un orden distinto cada vez, y empieza a sonar la primera del nuevo orden. Antes solo subía la que sonaba al principio de la cola. Para volver al orden de antes, «Orden original» en la cola.',
    'Sin silencios entre canciones: con el fundido apagado, cada canción empieza en el instante exacto en que acaba la anterior, sin el pequeño hueco de antes. Los discos en directo y los que enlazan una canción con otra suenan seguidos, como deben.',
    'Fundido más listo: empieza donde acaba de verdad la música (no al final de un silencio o de un final que ya no se oye), y la siguiente entra donde empieza su música. Las canciones seguidas de un mismo álbum se enlazan sin fundido y sin huecos.',
    'El volumen uniforme respeta los álbumes: si escuchas un disco seguido, sus canciones mantienen las diferencias que les dio el artista (la balada sigue más suave que la canción fuerte de al lado). Se puede quitar en Ajustes › «Respetar los álbumes».',
    'PC: arreglado un fallo por el que el ecualizador, el Realce, el sonido 360° y la subida de las canciones flojas podían no aplicarse al empezar una canción, que además entraba con un pequeño fundido.',
    'Windows: «Modo exclusivo» en Ajustes. El sonido va directo a la tarjeta de sonido, sin pasar por el mezclador de Windows. Mientras suena Sonda, las demás apps no se oyen.',
    'El vídeo de fondo gasta mucho menos: se dibuja a menor resolución, que con el difuminado se ve igual. Si lo quieres nítido, activa «Vídeo de fondo en alta resolución» en Ajustes.',
    'Linux: el vídeo usa la tarjeta gráfica cuando el ordenador tiene una.',
    'Guardar la biblioteca ya no provoca pequeños parones, aunque tengas muchas canciones.',
    'Android: la descarga pesa mucho menos. Sonda.apk vale para casi todos los móviles; para uno muy antiguo (de 32 bits) está Sonda-32bits.apk.',
    'Antes de publicarse, cada versión pasa ahora por un probador automático: se instala sola en un Android, en Windows y en Linux, importa canciones, las reproduce y recorre las pantallas.',
  ],
  '1.18.1': [
    'Android: la música sigue sonando aunque otra app ponga sonido, como un vídeo de TikTok, YouTube o Instagram. Si pones música mientras suena un vídeo, se oyen los dos. Las llamadas la siguen pausando (y vuelve al colgar), y al desconectar los auriculares se para como siempre.',
    'Viene activado. Si prefieres lo de antes (que otra app pare la música), quítalo en Ajustes › «Seguir sonando con otras apps».',
  ],
  '1.18.0': [
    'La Fusión ya no te deja esperando: dale a «Guardar» y sigue usando Sonda con normalidad (escuchar música, mirar tus listas, ir a Ajustes…). Arriba ves una pastilla con cómo va, y al tocarla vuelves a la Fusión.',
    'Cuando la fusión está lista, aparece arriba un aviso que se ilumina con los colores de las dos canciones, con «Escuchar» para ponerla al momento. Si sales de la Fusión y vuelves, siguen elegidas las mismas canciones.',
    'PC: «Elegir fotograma» ahora es el vídeo de verdad, en pausa. Mueve la barra, avanza fotograma a fotograma o dale a reproducir y páralo donde quieras: el fotograma que ves es exactamente el que se usa como portada (antes podía coger el que sonaba de fondo).',
    'El botón de portada del vídeo a pantalla completa también coge ahora el fotograma exacto.',
  ],
  '1.17.0': [
    'Volumen uniforme de verdad: antes solo bajaba las canciones muy fuertes, y las flojas se quedaban flojas aunque las pusieras al 100 %. Ahora también sube las flojas (hasta 12 dB), con un limitador para que no distorsionen. Viene activado y está en Ajustes.',
    'Letras desde internet: en una canción sin letra, «Buscar en internet» la trae de LRCLIB (gratis y abierto), sincronizada si la hay. En Ajustes › Letras se buscan las de todas las canciones que no tienen. Se guardan y luego funcionan sin conexión.',
    'Temporizador para dormir más suave: la música va bajando poco a poco durante el último tramo (hasta 5 minutos) en vez de pararse de golpe.',
    'Listas automáticas en Listas: Más escuchadas, Añadidas este mes, Sin escuchar todavía y Hace tiempo que no suenan. Se actualizan solas.',
    'Dentro de una lista: arrastra el asa para cambiar el orden y desliza una canción hacia un lado para quitarla (con «Deshacer»).',
    'El buscador encuentra también por género, año y por un trozo de la letra.',
    'Tus estadísticas (en Listas): reproducciones, horas de música, tus canciones y artistas más escuchados del mes, del año o de siempre.',
    'Android: widget para la pantalla de inicio con la canción que suena, su portada y los botones de anterior, pausa y siguiente.',
  ],
  '1.16.0': [
    '«Aleatorio» ahora se llama «Mezclar»: cambia de sitio todas las canciones (cada vez en un orden nuevo, el mismo que ves en la cola) y empieza por la primera. Tocar una canción de una lista la reproduce en su orden.',
    'El fondo (el vídeo que suena o las luces de colores) se ve ahora en toda la app: Ajustes, dentro de las listas, artistas y álbumes, al editar una canción, la Fusión… Es el mismo vídeo para todas las pantallas, así que no vuelve a empezar al entrar o salir de una.',
    'En Ajustes se ve en directo cómo queda el difuminado del vídeo mientras mueves la barra.',
  ],
  '1.15.0': [
    'La Fusión ahora es un mashup de estudio. Sonda separa cada canción en voz, batería, bajo y resto con un separador mucho mejor, las lleva al mismo tempo (sin que la voz cambie de tono) y a tonos que encajan, y monta una canción nueva cruzándolas: la voz de una sobre la música y la batería de la otra.',
    'Tiene forma de canción: intro con filtro, estrofas, estribillos, puente y un estribillo final con las dos voces a dúo. Entre una parte y otra hay subidas, parones, golpes y ecos, como en una producción de verdad.',
    'Suena más limpio y más fuerte: la voz lleva compresión y reverb, la música se aparta un poco cuando entra la voz y el resultado queda al mismo volumen que el resto de tu música.',
    'Antes de guardar ves el plan parte por parte (qué voz y qué música suena en cada una), lo escuchas y puedes pedir «Otra versión» o cambiar la duración.',
    'La primera vez con cada canción tarda más: separarla en cuatro pistas lleva alrededor de un minuto en un PC. Después queda guardada y ya es inmediato.',
    'En móviles con menos de 8 GB de RAM se usa el separador de antes (voz y música), porque el nuevo necesita mucha memoria.',
  ],
  '1.14.0': [
    'Portadas automáticas de los vídeos mucho mejores: Sonda ya no se queda con el fotograma más colorido sin más. Ahora busca uno que parezca una portada de verdad: nítido (sin el borrón de un movimiento), sin fundidos a negro ni mezclas entre dos planos, con formas grandes que se ven bien en pequeño (un primer plano, una cara, un personaje) y sin pantallas de texto como créditos o letras.',
    'Mira el doble de momentos del vídeo y, alrededor de los dos mejores, vuelve a mirar un poco antes y un poco después para quedarse con el instante más limpio.',
    'Las portadas que ya tienes no cambian solas. Para rehacer la de un vídeo: «Editar canción» › «Automático».',
  ],
  '1.13.0': [
    'Elige tú la portada de un vídeo: en «Editar canción» › «Elegir fotograma» recorres el vídeo entero, fotograma a fotograma si quieres, y usas el que más te guste. También desde el vídeo a pantalla completa, con el botón de la esquina: el fotograma que se ve pasa a ser la portada.',
    'Arreglado: la barra de «Difuminado del vídeo de fondo» no se movía al arrastrarla (el fondo sí cambiaba). Lo mismo le pasaba al selector del modo ligero.',
    'Arreglado: algunos vídeos de fondo iban a tirones, sobre todo al abrir la app. Sonda intentaba corregir el desfase con la música saltando una y otra vez antes de que el vídeo llegase al sitio; ahora espera a que se asiente y solo corrige cuando hace falta. También sigue la velocidad de reproducción.',
    'Arreglado: al borrar la canción que sonaba, la música se paraba en vez de seguir con la siguiente.',
  ],
  '1.12.0': [
    'Las listas de reproducción se quedan en bucle: al acabar la última canción vuelven a empezar, igual que la cola de Inicio.',
    'Sonda recuerda el modo de repetición (sin repetir, todas o una) aunque cierres la app. De serie, todas.',
    'Nuevo en Ajustes: «Difuminado del vídeo de fondo». Desde nítido del todo hasta muy difuminado; «Restablecer» lo deja como estaba.',
  ],
  '1.11.0': [
    'La Fusión, hecha de nuevo: ya no es una voz encima de la música de otra. Ahora crea una canción nueva con las dos: Sonda encuentra las partes de cada una (intro, estrofas, estribillos, puente, final) y las va alternando, cada una a su ritmo, como en un mashup de verdad.',
    'Las partes se unen como lo haría un DJ: mezcla con cambio de graves cuando los ritmos casan, eco, subida con ruido y filtro, parón de plato, la voz sola antes de que entre la música, o la voz de una cantando sobre la batería de la otra.',
    'Si las dos encajan en tempo y tono, hay un estribillo mashup: la música de una con la voz de la otra, a su ritmo y en su tono.',
    'Antes de guardar ves la fusión parte por parte, la escuchas entera y tocas cualquier parte para saltar a ella. Puedes elegir la duración (corta, normal o larga), el reparto entre las dos canciones y pedir «Otra versión».',
    'El vídeo va siguiendo a la canción que suena en cada parte.',
    'Sonda para Linux: un AppImage que se descarga y se abre sin instalar nada.',
  ],
  '1.10.0': [
    'Sonda para Mac e iPhone, gratis y sin pasar por la App Store. Mac: un .dmg; arrastra Sonda a Aplicaciones. iPhone: se instala desde el PC con Sideloadly o AltStore y tu Apple ID gratuito (Apple obliga a renovarla cada 7 días).',
    'iPhone: copia canciones o vídeos a Archivos › En mi iPhone › Sonda (desde el PC con el cable, por AirDrop o desde otras apps) y Sonda te ofrece importarlos. Al importarlos se mueven a tu música, así no ocupan el doble.',
    'En Mac e iPhone están la biblioteca, las listas, los vídeos, el ecualizador, el análisis de cada canción y la Fusión (allí se guarda solo con sonido). El Sonido 360° y el Realce, de momento, solo en Android y en el PC.',
  ],
  '1.9.0': [
    'La Fusión, rehecha: ya no pone una canción encima de otra. Ahora elige una canción para la MÚSICA y otra para la VOZ: Sonda le quita la voz a la primera y saca solo la voz de la segunda, la pone a su ritmo y en un tono que case, y su estribillo cae justo en el de la música.',
    'La voz entra y sale entre frases, sin cortar palabras; lo que se cuela de la batería de su canción entre frase y frase se apaga, y la música deja un hueco suave a la voz solo mientras canta.',
    'La separación se hace en el propio móvil o PC, sin internet, con un modelo que se descarga una vez (34 MB). En el PC también hay uno de «Alta calidad» (64 MB): voz más limpia, pero mucho más lento. Se elige en la Fusión o en Ajustes.',
    'Las canciones ya separadas se guardan un tiempo: hacer otra fusión con ellas es al momento. Se pueden borrar en Ajustes.',
    'Si los dos tienen vídeo, se ve más el de la voz mientras canta.',
  ],
  '1.8.0': [
    'Nuevo modo Fusión: elige dos canciones y Sonda las junta en una nueva. La base marca el ritmo, el tono y los graves; la otra se pone a su mismo tempo y en un tono que case, y entra justo en el estribillo, golpe con golpe.',
    'Antes de guardar ves cómo encajan (BPM, tono y cuánto se ha cambiado), puedes escuchar el momento clave, ajustar cuánto suena cada una y mover dónde entra la segunda compás a compás.',
    'Se guarda como una canción más (álbum «Fusiones»), con portada hecha con las dos. Si tienen vídeo, el vídeo es una mezcla de los dos: cada uno se ve más cuando su canción suena con más fuerza.',
    'Para entrar: la tarjeta «Fusión» de Inicio o «Fusionar con otra canción» en el menú de cualquier canción.',
  ],
  '1.7.0': [
    'Nuevo inicio: solo la S de Sonda, que se llena con el espectro de la canción y se abre justo cuando la canción explota (el estribillo o el drop). La música sigue sonando desde ahí.',
    'Inicio con más estilo: saludo con la fecha, botones nuevos y todo entra con una animación suave.',
    'Fondo de luces que siguen la música en las canciones sin vídeo: laten con el bombo, crecen con la intensidad y cambian de color según el tipo de música (más cálidas con mucho bajo, más frías en canciones suaves). También detrás del reproductor.',
    'Portadas de vídeo mejor encuadradas: sin las bandas negras de los vídeos y miniaturas, y centradas en lo importante (caras, colores, detalle). Si el mp4 trae portada, se usa esa. Las que hizo Sonda antes se rehacen solas una vez.',
    'Títulos y artistas mucho más limpios: fuera «(Official Video)», «[4K]», «VEVO», «- Topic», los nombres de conversores y los códigos de YouTube. Se corrigen los acentos rotos y los años imposibles, y se arreglan también las canciones que ya tenías.',
    'Descripción de cada canción (la que traen los vídeos de YouTube y los comentarios del archivo), editable en «Editar canción».',
    'Sonda gasta menos con varias animaciones a la vez: todas cambian en el mismo fotograma.',
  ],
  '1.6.0': [
    'Sonido 360°: sonido envolvente para auriculares, como si la música sonara desde altavoces a tu alrededor en una sala. Está en el botón de sonido del reproductor, con su intensidad.',
    'Realce: devuelve parte de los agudos que pierden los archivos comprimidos (los mp3 y mp4 sacados de YouTube). Se ajusta solo a lo que le falta a cada canción.',
    'Calidad real: en «Editar canción» se ve la calidad de verdad de cada archivo, midiendo hasta dónde llegan sus agudos. Avisa de los «320 kbps falsos» y de los FLAC que salen de un mp3.',
    'El ecualizador, el Realce y el 360° nunca saturan: un limitador evita la distorsión aunque subas mucho las bandas.',
    'Modo ligero (en Ajustes): sin vídeo de fondo ni casi animaciones, para que gaste y caliente lo mínimo. Se activa solo en móviles y PCs con poca memoria.',
    'Sonda gasta menos: las animaciones van a un ritmo más bajo y se paran del todo con la música en pausa, la ventana minimizada o la pantalla apagada. Con la pantalla apagada solo trabaja el reproductor.',
    'PC: nuevo motor de audio y vídeo, más completo, sin procesos internos que no se usaban.',
  ],
  '1.5.2': [
    'Arreglado: en el móvil, a veces ninguna canción se podía reproducir hasta cerrar la app del todo. El reproductor de música decodificaba también la imagen de los vídeos aunque no se viera; ahora solo el sonido, y gasta menos batería.',
    'Si un reproductor se queda bloqueado, Sonda crea uno nuevo y vuelve a intentarlo sola.',
    'Cuando algo no se puede reproducir, el botón «Detalles» muestra el error exacto, y en Ajustes quedan guardados los últimos para copiarlos.',
    'Al encender el móvil, Sonda ya no carga canciones ni vídeos en segundo plano hasta que la abres.',
    'PC: si la última canción era un archivo dañado, la ventana se quedaba en negro al abrir Sonda. Arreglado.',
    'Móvil: el ecualizador recuerda su ajuste al volver a abrir la app.',
  ],
  '1.5.1': [
    'Arreglado: en el móvil algunos vídeos sonaban medio segundo y se paraban, o no sonaban. El vídeo de fondo le quitaba el sonido a la canción; ahora va siempre en silencio y no la interrumpe.',
    'El vídeo de fondo ya no decodifica audio que nadie oye, así gasta un poco menos.',
  ],
  '1.5.0': [
    'El vídeo que suena se ve de fondo también en Canciones y Listas (en Ajustes no).',
    'El logo de Sonda está arriba a la izquierda: sus barras se mueven con la música y se llena de morado unos segundos al cambiar de canción.',
    'Windows: el icono de la ventana y de la barra de tareas es una S grande sin cuadrado, y también se anima con la música (se puede apagar en Ajustes).',
    'Los mp4 sin portada usan como miniatura el fotograma más colorido del vídeo. En «Editar canción» puedes volver a sacarlo con «Fotograma del vídeo».',
    'Arreglado: la franja de vídeo sin filtro a la izquierda y el margen de abajo, que ahora es igual que el de los lados.',
    'PC: la ventana no se puede encoger hasta descolocarse, y en Ajustes se puede elegir si la música sigue al cerrarla.',
  ],
  '1.4.1': [
    'El vídeo que suena ya no va en una caja: es el fondo de Inicio, teñido de morado y difuminado. En el móvil en vertical se recorta al centro, sin huecos.',
  ],
  '1.4.0': [
    'Móvil: Sonda avisa en Inicio cuando hay música o vídeos nuevos en Descargas y los importa con un toque (se puede apagar en Ajustes).',
    'Sincronización por Wi-Fi entre el PC y el móvil, sin cables ni internet: abre «Sincronizar» en los dos y escribe el código. Se copian las canciones, letras, listas y favoritas que falten en cada uno.',
    'PC: letras automáticas con Whisper. Desde el panel de letra (o para todas las canciones sin letra desde Ajustes). El modelo se descarga una sola vez.',
  ],
  '1.3.0': [
    'Volumen uniforme: todas las canciones suenan al mismo nivel. Se puede desactivar en Ajustes.',
    'Ecualizador de cinco bandas con presets, desde el botón de sonido del reproductor.',
    'En Windows: teclas multimedia del teclado, icono en la bandeja (la música sigue al cerrar la ventana) y la ventana recuerda su tamaño y posición.',
    'Copia de seguridad: guarda toda la biblioteca en un zip y añádela en otro dispositivo sin duplicados.',
    'Modo karaoke: letra a pantalla completa, línea a línea, desde el panel de letra.',
    'Canciones agrupadas por artista y por álbum.',
    'En Ajustes se ve cómo va el análisis de las canciones.',
  ],
  '1.2.1': [
    'Las barras del espectro salen desde el suelo.',
    'El vídeo de Inicio es mucho más grande y el difuminado de los bordes es muy sutil.',
  ],
  '1.2.0': [
    'Espectro real de cada canción, analizado una vez al importarla.',
    'Nuevo logo: una S hueca llena con el espectro, y la canción del arranque sigue sonando.',
    'Vista previa del vídeo en Inicio, sincronizada con el audio.',
  ],
  '1.1.0': [
    'Volumen general y por canción, pantalla de vídeo, edición de etiquetas, atajos de teclado y diseño morado.',
  ],
  '1.0.0': ['Primera versión: tu música, sin internet.'],
};

Future<String> appVersion() async {
  try {
    return (await PackageInfo.fromPlatform()).version;
  } catch (_) {
    return changelog.keys.first;
  }
}

/// Shows the news once per update. Nothing on a fresh install.
Future<void> maybeShowWhatsNew(BuildContext context) async {
  final v = await appVersion();
  final seen = settings.lastSeenVersion;
  if (seen == v) return;
  settings.lastSeenVersion = v;
  // Fresh install (nothing imported yet): no news to tell.
  if (seen == null && library.count == 0) return;
  if (!changelog.containsKey(v) || !context.mounted) return;
  await showWhatsNew(context, version: v);
}

/// [version] limits the dialog to one version; otherwise every version.
Future<void> showWhatsNew(BuildContext context, {String? version}) {
  final versions = version == null
      ? changelog.keys.toList()
      : [if (changelog.containsKey(version)) version];
  return showDialog<void>(
    context: context,
    builder: (context) {
      final theme = Theme.of(context);
      return AlertDialog(
        icon: const Icon(Icons.auto_awesome_rounded),
        title: Text(
          version == null
              ? 'Novedades de Sonda'
              : 'Novedades de Sonda $version',
        ),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final v in versions) ...[
                  if (version == null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12, bottom: 4),
                      child: Text(
                        'Versión $v',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ),
                  for (final line in changelog[v]!)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 2, right: 10),
                            child: Icon(
                              Icons.check_circle_rounded,
                              size: 18,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                          Expanded(
                            child: Text(
                              line,
                              style: theme.textTheme.bodyMedium,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Entendido'),
          ),
        ],
      );
    },
  );
}
