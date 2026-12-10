# Estado del proyecto

*Para retomar el trabajo en otro ordenador o en otra sesión. Actualizado el 10
de diciembre de 2026.*

Antes de nada: `git pull --ff-only`, y leer `git log -20` y
[plan-cloudkit.md](plan-cloudkit.md). Este documento resume; el historial y los
planes mandan si dicen otra cosa.

## Versiones

- **App Store, iOS:** 1.0.8 (52) publicada. **1.0.9 (53) en revisión**, con la
  novedad del «+» que abre el menú con un toque (español, catalán e inglés).
- La 1.0.7 (51), ya publicada, trajo los widgets de Próximamente y el «+» de
  Hoy, los adjuntos por CloudKit y la fase 4.
- **Mac:** la versión se publica como disco notarizado y en el cask de Homebrew
  (`jadrdev/homebrew-pauta`). Se genera en el Mac que tiene el certificado
  «Developer ID Application» del equipo 26W4G92PSS y el perfil de notarización
  `pauta-notario`. Sin esas dos cosas, `tools/make-dmg.sh` firma solo con el
  certificado de desarrollo y ese disco **no se puede publicar**: Gatekeeper lo
  bloquea y lo manda a la papelera.
- En `project.yml`: 1.0.9 (53).

## CloudKit ([plan-cloudkit.md](plan-cloudkit.md))

- **Fases 1 a 4 hechas.** La 4 quitó el cruce con el contenedor de iCloud, los
  vigilantes de carpeta y todas las mudanzas (`Puente`, `Mudanza`,
  `MudanzaACloudKit`, `MudanzaDelMac`, `Contenedor`). Lo que quedó vivo está en
  `CarpetaDeDatos`.
- **El Mac guarda siempre en** `~/Library/Application Support/dev.jadrdev.pauta`.
  Antes de instalar la versión de la fase 4 en un Mac, comprobar con
  `Pauta --cloudkit` que ya estaba mudado a CloudKit.
- **Los adjuntos van por CloudKit**: registro `Adjunto` con `archivo` (Asset) y
  `nombre` (String), ya desplegado en el esquema de producción.
- **Fase 5** (el reloj sincroniza por su cuenta): opcional, sin empezar.
- **Sin resolver:** al Mac no le llegan los avisos silenciosos de CloudKit, así
  que pregunta cada 5 segundos.

## Arreglos recientes en iOS

- `Sincronizar.conICloud`: una sincronía a la vez; las peticiones que llegan
  mientras tanto se juntan en una más.
- La tarjeta de permisos de la bienvenida recuerda cada permiso por separado y
  relee el estado cada 2 segundos.
- `RegistroDeArranque` apunta lo que tarda cada cosa al arrancar. En las
  compilaciones de depuración también va a `Library/Caches/arranque.log`, que
  se saca del aparato por cable (con iPadOS 17, `idevicesyslog` no recibe nada):

  ```bash
  xcrun devicectl device copy from --device <UDID> --domain-type appDataContainer --domain-identifier dev.jadrdev.pauta --source Library/Caches/arranque.log --destination ./arranque.log
  ```

## Pendiente

- Esperar la revisión de la 1.0.9.
- Probar en aparatos de verdad con CloudKit de **producción** (TestFlight o App
  Store; una compilación de Xcode usa el entorno de desarrollo):
  - el primer arranque del iPad tras borrar la app, con los datos en iCloud;
  - un adjunto puesto en el Mac aparece en el iPhone, y al revés;
  - la fila «Idioma» de Ajustes abre la página de Pauta en los Ajustes del
    sistema (en el simulador abría la portada).
- El iPad de pruebas (UDID `0d8bcb32a8a11cba9f7da6f47072b9e10707de67`) está
  emparejado y con el modo de desarrollador. Si aún tiene una compilación
  instalada por cable, borrarla y reinstalar desde la App Store o TestFlight.
- La carpeta `iCloud Drive ▸ Pauta` y el contenedor de iCloud de la app ya no
  los usa nadie: se pueden borrar a mano. La app no los borra nunca.

## Cómo se trabaja

- Commits en español, descriptivos, que terminan en
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. La subida de
  versión va en un commit aparte: «Versión X.Y.Z (N)».
- Commit, push, subidas a Apple y envíos a revisión: solo cuando se piden.
- Pruebas: `. tools/xcode.sh && swift test`.
- Subir a TestFlight: `tools/testflight.sh` (necesita la sesión de la cuenta
  de Apple en Xcode ▸ Ajustes ▸ Cuentas).
- Disco del Mac: `tools/make-dmg.sh`, solo en el Mac con Developer ID.
- Textos: `tools/textos.sh` pone al día el catálogo en español, catalán e
  inglés, y no se publica nada si falta una traducción.
