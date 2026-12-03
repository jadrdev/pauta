import Foundation
import Observation

/// Formateadores de fecha, a propósito fuera de `Store`: dentro quedarían
/// aislados al actor principal y el codificador los usa desde clausuras
/// `Sendable`. `ISO8601DateFormatter` es seguro para formatear en paralelo.
///
/// La fracción de segundo importa: sin ella, dos tareas creadas en el mismo
/// segundo quedan con la misma fecha y su orden relativo se pierde al guardar,
/// así que pegar varias líneas y reabrir la app las reordenaría.
enum ISODate {
    nonisolated(unsafe) static let precise: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) static let secondsOnly = ISO8601DateFormatter()

    /// Un codificador con las fechas en ISO, como todo lo que escribe la app.
    /// Legible al abrir el archivo, y lo que el decodificador de abajo espera.
    static func codificador() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(ISODate.precise.string(from: date))
        }
        return e
    }

    /// Un decodificador nuevo, no uno compartido: `JSONDecoder` no es
    /// `Sendable` y aquí lo usan el almacén —en el actor principal— y el
    /// vistazo del widget, que lee desde donde le toque.
    static func decodificador() -> JSONDecoder {
        let d = JSONDecoder()
        // Se acepta también el formato sin fracción, que es el que escribieron
        // las versiones anteriores.
        d.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = ISODate.precise.date(from: text) { return date }
            if let date = ISODate.secondsOnly.date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "fecha no reconocida: \(text)"))
        }
        return d
    }
}

/// Cuánto se conservan las lápidas antes de borrar su archivo.
///
/// Fuera de `Store` a propósito: dentro quedaría aislada al actor principal y se
/// usa como valor por defecto de un parámetro, que no lo está.
///
/// Treinta días es un compromiso. Da margen de sobra para que un dispositivo
/// apagado o sin conexión sincronice y se entere del borrado, sin que los
/// archivos se acumulen para siempre. Un dispositivo que pase más de ese tiempo
/// desconectado podría resucitar lo que borraste: es el precio de no guardar
/// lápidas eternas.
public enum Retention {
    public static let tombstones: TimeInterval = 30 * 24 * 3600

    /// Si una lápida ya no cuenta: ni sale en la papelera ni se puede recuperar,
    /// solo espera a que la barran.
    public static func caducada(_ borrado: Date, ahora: Date = .now) -> Bool {
        ahora.timeIntervalSince(borrado) >= tombstones
    }

    /// La fecha que se le pone a una lápida al vaciar la papelera.
    ///
    /// **Vaciar no borra el archivo, lo caduca.** Borrarlo no funciona: el
    /// puente con el otro aparato no borra nunca —copia a cada lado lo que le
    /// falta— así que el archivo volvía en el siguiente cruce y la papelera se
    /// rellenaba sola. Caducarlo sí viaja, porque es un cambio del archivo y
    /// gana la versión más reciente; entonces los dos lados lo barren por su
    /// cuenta con la limpieza de siempre.
    public static func caducar(_ ahora: Date = .now) -> Date {
        ahora.addingTimeInterval(-tombstones - 60)
    }

    /// Cuánto le queda a una lápida antes de irse sola.
    ///
    /// Es lo que enseña la papelera en cada fila, y no cuándo se borró: lo que
    /// hace falta saber mirándola es de cuánto tiempo dispones, no cuándo
    /// metiste la pata. Sale del mismo plazo que hace la limpieza, así que no
    /// puede decir una cosa y que pase otra.
    public static func leQuedan(desde borrado: Date, ahora: Date = .now) -> String {
        let segundos = tombstones - ahora.timeIntervalSince(borrado)
        let dias = Int((segundos / 86_400).rounded(.up))
        if dias <= 0 {
            return String(localized: "se va hoy", comment: "Papelera: lo que le queda a algo borrado antes de irse del todo")
        }
        return dias == 1
            ? String(localized: "queda 1 día", comment: "Papelera: lo que le queda a algo borrado antes de irse del todo")
            : String(localized: "quedan \(dias) días", comment: "Papelera: lo que le queda a algo borrado antes de irse del todo")
    }
}

/// Estado de la app + persistencia en JSON.
@Observable
@MainActor
public final class Store {
    public var items: [Item] = []
    public var projects: [Project] = []
    public var areas: [Area] = []

    private let root: URL
    private let itemsDir: URL
    private let projectsDir: URL
    private let areasDir: URL
    /// Los ficheros adjuntos, uno por carpeta: `adjuntos/<id>/<nombre>`.
    private let adjuntosDir: URL
    private let encoder = ISODate.codificador()
    private let decoder = ISODate.decodificador()

    /// En modo memoria no se lee ni se escribe en disco: sirve para maquetar.
    private let inMemory: Bool


    /// Vueltas de repetitivas que **borraste tú**, para no volver a parirlas.
    ///
    /// Sin esto, borrar la «Revisión diaria» de mañana no servía de nada: en
    /// cuanto la madre se completaba otra vez —desde el otro aparato, o
    /// descompletando y volviendo a completar— la vuelta se recreaba. Pasó de
    /// verdad: «esa tarea la borré ayer y volvió a aparecer».
    ///
    /// Se llena al cargar, leyendo las lápidas de la carpeta, así que un
    /// borrado hecho en el Mac también vale en el teléfono en cuanto cruza.
    private var enterradas: Set<UUID> = []

    /// Lo borrado que todavía se puede recuperar, lo último arriba.
    ///
    /// Borrar nunca borró: pone una lápida y `Retention.tombstones` la guarda
    /// treinta días. Lo que faltaba no era guardar, era una puerta — y sin ella
    /// borrar era la única acción sin vuelta atrás de toda la app, alcanzable
    /// desde un deslizamiento en el teléfono y propagada a los demás aparatos
    /// por la carpeta antes de que levantes el dedo.
    public private(set) var borradas: [Item] = []
    public private(set) var proyectosBorrados: [Project] = []
    public private(set) var areasBorradas: [Area] = []

    /// Lo borrado tal como lo enseña la papelera: **una fila por serie**.
    ///
    /// Una diaria borrada con un mes de historial son treinta tareas en la
    /// papelera con el mismo nombre si alguna vez se borraron sus vueltas por
    /// separado. Filas iguales no se leen; una que dice «3 repeticiones» sí, y
    /// devolverla las devuelve todas. La fila es la vuelta pendiente si la hay
    /// —la que estaba viva—, y si no, la más reciente.
    public var borradasEnPapelera: [BorradaEnPapelera] {
        var vistas: Set<UUID> = []
        var filas: [BorradaEnPapelera] = []
        for tarea in borradas where !vistas.contains(tarea.id) {
            let ids = borradasDeLaSerie(de: tarea.id)
            vistas.formUnion(ids)
            let vueltas = borradas.filter { ids.contains($0.id) }
            let cara = vueltas.first { !$0.isCompleted }
                ?? vueltas.max { ($0.when ?? $0.createdAt) < ($1.when ?? $1.createdAt) }
                ?? tarea
            filas.append(BorradaEnPapelera(tarea: cara, vueltas: vueltas.count))
        }
        return filas
    }

    /// Si hay algo que recuperar. La papelera solo se enseña cuando tiene algo:
    /// una lista vacía permanente en la barra lateral es ruido.
    public var papeleraLlena: Bool {
        !borradas.isEmpty || !proyectosBorrados.isEmpty || !areasBorradas.isEmpty
    }

    /// En qué orden se fue borrando, para deshacer por el final.
    ///
    /// No se guarda en disco a propósito: deshacer es de esta sesión y de este
    /// aparato. Lo que sí sobrevive es la papelera, que es donde se va a buscar
    /// lo de ayer.
    private enum Borrado {
        case tarea(UUID), serie([UUID]), proyecto(UUID), area(UUID)
        /// Una vuelta saltada (`quitarSoloEsta`): cómo estaba y adónde fue.
        case salto(UUID, dia: Date?, ancla: Date?, pasos: [ChecklistStep], aDia: Date)
    }
    private var pilaDeBorrados: [Borrado] = []

    /// Lo leído de cada archivo en la última carga, por nombre de archivo.
    private var itemCache: [String: Cached<Item>] = [:]
    private var projectCache: [String: Cached<Project>] = [:]
    private var areaCache: [String: Cached<Area>] = [:]

    /// Archivos que iCloud tenía desalojados en la última carga. Si es mayor que
    /// cero, faltan datos que aparecerán cuando terminen de bajar.
    public private(set) var pendingDownloads = 0

    /// Si los datos viven en iCloud Drive o solo en local.
    public var isSynced: Bool {
        root == Store.iCloudRoot || (Contenedor.rutaEnElMac.map { root == $0 } ?? false)
            || (MudanzaACloudKit.mudadoDesde() != nil && root == MudanzaACloudKit.carpeta)
    }

    /// Carpeta de la app dentro de iCloud Drive, si iCloud Drive está activo.
    ///
    /// No se usa `url(forUbiquityContainerIdentifier:)`: esa vía exige
    /// entitlements y un perfil de aprovisionamiento embebido, que no encajan con
    /// un bundle montado a mano. iCloud Drive es una carpeta normal, y la app no
    /// está en sandbox, así que puede escribir en ella directamente.
    /// En iOS es siempre `nil`: la app va en sandbox y no puede entrar en la
    /// carpeta de iCloud Drive por ruta. Ahí hace falta el contenedor de
    /// ubicuidad, y eso **lo cierra la cuenta**, no el trabajo: probado el 10 de
    /// septiembre de 2026, Apple se niega a emitir el perfil —«Personal
    /// development teams do not support the iCloud capability»—. Que el grupo de
    /// aplicaciones del widget sí funcionara no significaba que iCloud también:
    /// se dedujo y era falso.
    ///
    /// Así que el teléfono guarda en la carpeta del grupo, que es local pero
    /// funciona, y el puente entre los dos aparatos es la carpeta del Mac que se
    /// elige una vez en el selector del sistema.
    public nonisolated static var iCloudRoot: URL? {
        #if os(macOS)
        let drive = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs",
                                    isDirectory: true)
        guard FileManager.default.fileExists(atPath: drive.path) else { return nil }
        return drive.appendingPathComponent("Pauta", isDirectory: true)
        #else
        nil
        #endif
    }

    /// El grupo de aplicaciones: el identificador de la única carpeta que la app
    /// y el widget ven los dos.
    ///
    /// Distinto en cada plataforma, y no por gusto: en macOS un grupo tiene que
    /// llevar **el identificador del equipo delante** para una app que no viene
    /// de la App Store. En iOS no, y el prefijo `group.` es la convención.
    public nonisolated static let grupo = {
        #if os(macOS)
        "26W4G92PSS.dev.jadrdev.pauta"
        #else
        "group.dev.jadrdev.pauta"
        #endif
    }()

    /// Carpeta compartida con el widget, en el teléfono.
    ///
    /// Una extensión es otro proceso y otra caja: no comparte memoria con la
    /// app y **no puede leer su carpeta**. Lo único que ven las dos es el
    /// contenedor del grupo, así que en iOS los datos viven ahí y no en la
    /// carpeta privada de la app. El almacén adopta al arrancar lo que hubiera
    /// en la de antes, así que el cambio de sitio no pierde nada.
    ///
    /// En macOS es siempre `nil`: allí la app no está en sandbox y sus datos
    /// están en iCloud Drive, que es donde tienen que seguir.
    public nonisolated static var grupoRoot: URL? {
        #if os(iOS)
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: grupo)?
            .appendingPathComponent("Pauta", isDirectory: true)
        #else
        nil
        #endif
    }

    /// Carpeta local, que es también el respaldo si iCloud no está disponible.
    public nonisolated static var localRoot: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pauta", isDirectory: true)
    }

    /// iCloud si está; en el teléfono, la carpeta del grupo; y si no, la local.
    /// Nunca falla: sin iCloud y sin grupo la app sigue funcionando
    /// exactamente como antes.
    ///
    /// En el Mac, el contenedor de iCloud cuando la mudanza de este Mac se ha
    /// comprobado (docs/plan-contenedor-icloud.md); si no, la carpeta de
    /// siempre en iCloud Drive.
    public nonisolated static var defaultRoot: URL {
        #if os(macOS)
        return raizDelMac(.standard)
        #else
        return iCloudRoot ?? grupoRoot ?? localRoot
        #endif
    }

    #if os(macOS)
    /// La carpeta del almacén del Mac según las preferencias que se le den.
    ///
    /// Las de la app, en la app. Pero `pauta-mcp` es otro ejecutable y sus
    /// preferencias no son las de Pauta: sin esto miraría si **él** se ha
    /// mudado —nunca— y escribiría en la carpeta de antes de CloudKit, que la
    /// app ya no lee. Él pasa las de la app por su nombre.
    public nonisolated static func raizDelMac(_ defaults: UserDefaults) -> URL {
        // Con la mudanza a CloudKit comprobada, la carpeta local nueva
        // (docs/plan-cloudkit.md, fase 2). Si no, la de la mudanza anterior.
        MudanzaACloudKit.raiz(mudado: MudanzaACloudKit.mudadoDesde(defaults) != nil,
                              nueva: MudanzaACloudKit.carpeta, antes: raizAntesDeCloudKit(defaults))
    }
    #endif

    /// La carpeta del Mac antes de CloudKit: el contenedor de iCloud si este
    /// Mac se mudó a él, y si no, la de siempre.
    public nonisolated static var raizAntesDeCloudKit: URL {
        #if os(macOS)
        return raizAntesDeCloudKit(.standard)
        #else
        return iCloudRoot ?? grupoRoot ?? localRoot
        #endif
    }

    #if os(macOS)
    nonisolated static func raizAntesDeCloudKit(_ defaults: UserDefaults) -> URL {
        Mudanza.raiz(mudado: Mudanza.mudadoDesde(defaults) != nil,
                     contenedor: Contenedor.rutaEnElMac, vieja: carpetaDeAntes) ?? carpetaDeAntes
    }
    #endif

    /// La carpeta que usa un Mac **antes** de mudarse al contenedor: la de
    /// iCloud Drive si ya existe —quien venía de una versión anterior—, y si
    /// no, la local.
    ///
    /// Solo si ya existe, y eso importa: antes se elegía la de iCloud Drive
    /// con solo tener iCloud Drive, y un Mac nuevo la creaba vacía para
    /// mudarse de ella un momento después, con copia de seguridad vacía
    /// incluida. Y quien empezaba sin iCloud guardaba en la local; si luego lo
    /// activaba, el almacén saltaba a la de iCloud Drive, vacía, y sus tareas
    /// se quedaban en el disco sin enseñarse. Ahora la mudanza parte siempre de
    /// la que se estaba usando.
    public nonisolated static var carpetaDeAntes: URL {
        #if os(macOS)
        if let vieja = iCloudRoot, FileManager.default.fileExists(atPath: vieja.path) { return vieja }
        #endif
        return localRoot
    }

    /// `root` permite apuntar a otra carpeta en los tests.
    public init(inMemory: Bool = false, root: URL? = nil) {
        self.inMemory = inMemory
        let base = root ?? Store.defaultRoot
        self.root = base
        self.itemsDir = base.appendingPathComponent("items", isDirectory: true)
        self.projectsDir = base.appendingPathComponent("projects", isDirectory: true)
        self.areasDir = base.appendingPathComponent("areas", isDirectory: true)
        self.adjuntosDir = base.appendingPathComponent("adjuntos", isDirectory: true)
        if !inMemory {
            // Aquí se adoptaba lo que hubiera en la carpeta local si la de
            // iCloud se veía vacía: era para estrenar iCloud en agosto, y desde
            // entonces era un peligro —una carpeta de iCloud que tarda en
            // listarse se habría llenado con tareas de agosto—. Lo quitó la
            // mudanza al contenedor, que cambia de carpeta y lo habría hecho
            // más probable.
            migrateFromSingleFile()
            let fm = FileManager.default
            try? fm.createDirectory(at: itemsDir, withIntermediateDirectories: true)
            try? fm.createDirectory(at: projectsDir, withIntermediateDirectories: true)
            try? fm.createDirectory(at: areasDir, withIntermediateDirectories: true)
            load()
            purgeOldTombstones()
            purgarAdjuntos()
        }
    }

    public var storageLocation: String { root.path }
    /// La carpeta de datos, para quien necesite vigilarla.
    public var storageURL: URL { root }

    // MARK: - Persistencia
    //
    // Un archivo por objeto en vez de un único JSON con todo. Con un solo blob,
    // dos dispositivos que añaden tareas distintas escriben versiones
    // incompatibles del mismo archivo y una de las dos tareas se pierde en
    // silencio. Con un archivo por objeto, tocar tareas distintas no genera
    // ningún conflicto, y un archivo corrupto solo se lleva su propia tarea en
    // vez de todo el almacén.

    private func url(forItem id: UUID) -> URL {
        itemsDir.appendingPathComponent("\(id.uuidString).json")
    }

    private func url(forProject id: UUID) -> URL {
        projectsDir.appendingPathComponent("\(id.uuidString).json")
    }

    private func url(forArea id: UUID) -> URL {
        areasDir.appendingPathComponent("\(id.uuidString).json")
    }

    /// Pide a iCloud que baje lo que tenga desalojado.
    ///
    /// Para ahorrar espacio, iCloud puede dejar un archivo sin contenido local y
    /// sustituirlo por un marcador `.nombre.json.icloud`. Pedir la descarga es
    /// asíncrono: esta carga no lo verá, pero la siguiente sí. Devuelve cuántos
    /// quedaban pendientes, que es lo que hace falta para poder avisar.
    @discardableResult
    private func requestDownloads(in dir: URL) -> Int {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir,
                                                     includingPropertiesForKeys: nil)
        else { return 0 }
        var pending = 0
        for file in files where file.pathExtension == "icloud" {
            try? fm.startDownloadingUbiquitousItem(at: file)
            pending += 1
        }
        return pending
    }

    /// Resuelve un conflicto de sincronización quedándose con la versión
    /// modificada más recientemente.
    ///
    /// Cuando dos dispositivos tocan el mismo archivo, iCloud guarda las
    /// versiones en conflicto en vez de elegir. Con `updatedAt` en el propio
    /// contenido la elección es determinista, y sin resolverlas el conflicto se
    /// quedaría ahí para siempre.
    private func resolveConflict<T: Timestamped>(at url: URL, as type: T.Type) -> T? {
        guard let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: url),
              !conflicts.isEmpty else { return nil }

        func decode(_ from: URL) -> T? {
            guard let data = try? Data(contentsOf: from) else { return nil }
            return try? decoder.decode(T.self, from: data)
        }

        var best = decode(url)
        for version in conflicts {
            guard let candidate = decode(version.url) else { continue }
            if best == nil || candidate.updatedAt > best!.updatedAt { best = candidate }
        }
        if let best, let data = try? encoder.encode(best) {
            try? data.write(to: url, options: .atomic)
        }
        // Marcar resueltas: si no, iCloud las conserva y el conflicto persiste.
        for version in conflicts { version.isResolved = true }
        try? NSFileVersion.removeOtherVersionsOfItem(at: url)
        return best
    }

    /// Vuelve a leer la carpeta. Es lo que se llama cuando llegan cambios de
    /// otro dispositivo.
    ///
    /// Idempotente a propósito: si lo leído coincide con lo que ya hay, no toca
    /// nada. Sin eso, las escrituras de la propia app dispararían recargas que
    /// refrescarían la interfaz sin motivo, y podrían interrumpir una edición en
    /// curso.
    public func reload() {
        guard !inMemory else { return }
        load()
    }

    /// Sello de un archivo, para saber si cambió sin volver a abrirlo.
    ///
    /// Fecha y tamaño **no bastan**. iCloud pone en el Mac la fecha de la
    /// versión nueva —la del aparato que la escribió, no la de llegada— antes
    /// de traer su contenido, y quien lee en ese hueco se lleva lo viejo con la
    /// firma nueva. Por eso va también la fecha de cambio del archivo, que el
    /// sistema mueve con cualquier escritura y nadie puede fijar a mano.
    private struct FileStamp: Equatable {
        var modified: Date
        var size: Int
        var changed: Date?
    }

    /// Lo ya leído de un archivo y el sello que tenía al leerlo. `value` en
    /// `nil` es que no se pudo leer, y eso **no se da por bueno**: se reintenta
    /// en la carga siguiente aunque el sello no haya cambiado.
    private struct Cached<T> {
        var stamp: FileStamp?
        var value: T?
    }

    /// Cuántos archivos se han abierto de verdad, sin contar los que salieron
    /// de la caché. Solo lo miran los tests.
    private(set) var lecturas = 0

    private static let stampKeys: Set<URLResourceKey> = [
        .contentModificationDateKey, .fileSizeKey, .attributeModificationDateKey,
        .ubiquitousItemDownloadingStatusKey,
    ]

    private func stamp(of file: URL) -> FileStamp? {
        guard let values = try? file.resourceValues(forKeys: Store.stampKeys),
              let modified = values.contentModificationDate,
              let size = values.fileSize
        else { return nil }
        // Lo que iCloud aún no ha terminado de bajar no tiene sello: se relee
        // en cada carga hasta que esté, en vez de recordar lo que hubiera.
        if let estado = values.ubiquitousItemDownloadingStatus, estado != .current {
            try? FileManager.default.startDownloadingUbiquitousItem(at: file)
            return nil
        }
        return FileStamp(modified: modified, size: size,
                         changed: values.attributeModificationDate)
    }

    /// Lee una carpeta reaprovechando lo que ya se había leído.
    ///
    /// Antes cada recarga decodificaba todos los archivos. Como la carpeta la
    /// vigila un observador que salta con cualquier escritura —incluidas las
    /// nuestras—, marcar una tarea como hecha releía la lista entera. Ahora se
    /// compara el sello con el de la última lectura y solo se abre lo que
    /// cambió; el resto sale del diccionario.
    ///
    /// Un archivo sin sello legible se relee siempre: ante la duda, leer de más
    /// es correcto y leer de menos no.
    private func loadObjects<T: Timestamped>(in dir: URL,
                                             cache: inout [String: Cached<T>]) -> [T] {
        // Las claves se piden en el listado: así el sistema las trae de una vez
        // y consultarlas archivo a archivo no vuelve a tocar el disco.
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: Array(Store.stampKeys))) ?? []

        var fresh: [String: Cached<T>] = [:]
        fresh.reserveCapacity(files.count)
        // Solo los de nombre de datos: una copia de conflicto de iCloud
        // (`<id> 2.json`) es la misma tarea otra vez, y salía repetida.
        for file in files where Puente.esDeDatos(file.lastPathComponent) {
            let nombre = file.lastPathComponent
            let sello = stamp(of: file)
            // Solo se reaprovecha lo que se leyó bien. Un archivo de iCloud
            // sin bajar ya tiene su fecha y su tamaño definitivos, así que
            // bajarlo no cambia el sello: si lo ilegible se recordara, se
            // quedaría oculto hasta reiniciar la app. Pasó, y parecía que se
            // habían perdido los proyectos.
            if let sello, let conocido = cache[nombre], conocido.stamp == sello,
               conocido.value != nil {
                fresh[nombre] = conocido
                continue
            }
            // Lo que iCloud tiene sin bajar no se lee: leerlo **espera** a la
            // descarga, y con muchos archivos desalojados la app se colgaba al
            // arrancar. Se pide que baje y se deja lo que ya se sabía de él,
            // sin sello, para mirarlo de nuevo en la próxima recarga —que
            // llega sola: la descarga cambia el archivo y el vigilante salta—.
            guard Copias.bajada(file) else {
                if let conocido = cache[nombre] { fresh[nombre] = Cached(stamp: nil, value: conocido.value) }
                continue
            }
            // Preguntar por conflictos solo al releer. Hacerlo por cada archivo
            // en cada recarga era la parte cara, y un conflicto llega siempre
            // acompañado de un cambio en el archivo.
            //
            // Un archivo corrupto se salta: no debe tumbar la carga.
            lecturas += 1
            let valor = resolveConflict(at: file, as: T.self)
                ?? (try? Data(contentsOf: file))
                    .flatMap { try? decoder.decode(T.self, from: $0) }
            fresh[nombre] = Cached(stamp: sello, value: valor)
        }
        // Sustituir el diccionario entero da de baja lo que ya no está.
        cache = fresh
        return fresh.values.compactMap(\.value)
    }

    private func load() {
        pendingDownloads = requestDownloads(in: itemsDir)
            + requestDownloads(in: projectsDir)
            + requestDownloads(in: areasDir)

        var live: [Item] = []
        // Las lápidas se guardan enteras y no solo su identidad: son lo que
        // enseña y devuelve la papelera.
        var enterrado: [Item] = []
        for item in loadObjects(in: itemsDir, cache: &itemCache) {
            if item.deletedAt == nil {
                live.append(item)
            } else {
                enterradas.insert(item.id)
                enterrado.append(item)
            }
        }
        let freshItems = live.sorted(by: Item.byCreation)
        if freshItems != items { items = freshItems }
        // Las caducadas no salen: no esperan a que las recuperes, esperan a
        // que las barran. Es lo que hace que vaciar se note al instante aunque
        // el archivo siga en la carpeta hasta la próxima limpieza.
        let freshBorradas = enterrado
            .filter { !Retention.caducada($0.deletedAt ?? .distantPast) }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
        if freshBorradas != borradas { borradas = freshBorradas }

        let todosProyectos = loadObjects(in: projectsDir, cache: &projectCache)
        let freshProjects = todosProyectos
            .filter { $0.deletedAt == nil }
            .sorted(by: Project.byPosition)
        if freshProjects != projects { projects = freshProjects }
        let freshProyectosBorrados = todosProyectos
            .filter { $0.deletedAt.map { !Retention.caducada($0) } ?? false }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
        if freshProyectosBorrados != proyectosBorrados {
            proyectosBorrados = freshProyectosBorrados
        }

        let todasAreas = loadObjects(in: areasDir, cache: &areaCache)
        let freshAreas = todasAreas
            .filter { $0.deletedAt == nil }
            .sorted(by: Area.byPosition)
        if freshAreas != areas { areas = freshAreas }
        let freshAreasBorradas = todasAreas
            .filter { $0.deletedAt.map { !Retention.caducada($0) } ?? false }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
        if freshAreasBorradas != areasBorradas { areasBorradas = freshAreasBorradas }
    }

    /// Escritura atómica del objeto tocado, y solo de ese: reescribir todo en
    /// cada cambio agitaría las fechas de modificación de archivos intactos, que
    /// es justo lo que hace trabajar de más a la sincronización.
    /// Avisa de cada objeto que se escribe, para subirlo (`Sincronia`). Lo que
    /// entra por una recarga no pasa por aquí: no es un cambio de este aparato.
    public var alEscribir: ((Ficha.Clave) -> Void)?
    /// Avisa de las lápidas caducadas que se barren, para borrarlas también
    /// del servidor.
    public var alPurgar: (([Ficha.Clave]) -> Void)?

    /// A quien sincroniza, o a los apuntes si este almacén no está enganchado
    /// (el del widget, el de Siri, el de los avisos): ver `Apuntes`.
    private func escrito(_ clave: Ficha.Clave) {
        if let alEscribir { alEscribir(clave) } else { Apuntes.apuntar(guardar: [clave], en: root) }
    }

    private func persist(_ item: Item) {
        guard !inMemory, let data = try? encoder.encode(item) else { return }
        let file = url(forItem: item.id)
        try? data.write(to: file, options: .atomic)
        escrito(Ficha.Clave(.tarea, item.id))
        // Lo que acabamos de escribir ya lo tenemos en memoria: anotarlo evita
        // que la recarga que dispara nuestra propia escritura lo lea otra vez.
        itemCache[file.lastPathComponent] = Cached(stamp: stamp(of: file), value: item)
    }

    private func persist(_ project: Project) {
        guard !inMemory, let data = try? encoder.encode(project) else { return }
        let file = url(forProject: project.id)
        try? data.write(to: file, options: .atomic)
        escrito(Ficha.Clave(.proyecto, project.id))
        projectCache[file.lastPathComponent] = Cached(stamp: stamp(of: file), value: project)
    }

    private func persist(_ area: Area) {
        guard !inMemory, let data = try? encoder.encode(area) else { return }
        let file = url(forArea: area.id)
        try? data.write(to: file, options: .atomic)
        escrito(Ficha.Clave(.area, area.id))
        areaCache[file.lastPathComponent] = Cached(stamp: stamp(of: file), value: area)
    }

    /// Reparte el `data.json` de un solo blob en un archivo por objeto. El
    /// original se deja intacto como respaldo.
    private func migrateFromSingleFile() {
        let fm = FileManager.default
        let legacy = root.appendingPathComponent("data.json")
        guard fm.fileExists(atPath: legacy.path) else { return }
        let existing = (try? fm.contentsOfDirectory(at: itemsDir,
                                                   includingPropertiesForKeys: nil)) ?? []
        guard existing.filter({ $0.pathExtension == "json" }).isEmpty else { return }

        struct Snapshot: Decodable {
            var items: [Item]
            var projects: [Project]
        }
        guard let data = try? Data(contentsOf: legacy),
              let snap = try? decoder.decode(Snapshot.self, from: data) else { return }

        try? fm.createDirectory(at: itemsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: projectsDir, withIntermediateDirectories: true)
        // El blob guardaba el orden en el propio array, y sus fechas solo tienen
        // segundos, así que muchas empatan. Al trocearlo, el orden vendría del
        // identificador —aleatorio— y la lista del usuario aparecería revuelta.
        // Se separan un milisegundo respetando el orden original.
        var last: Date?
        var orden = 1
        for var item in snap.items {
            item.createdAt = Store.stamped(item.createdAt)
            if let previous = last, item.createdAt < previous.addingTimeInterval(0.001) {
                item.createdAt = Store.stamped(previous.addingTimeInterval(0.001))
            }
            item.updatedAt = item.createdAt
            item.position = Double(orden)
            orden += 1
            last = item.createdAt
            persist(item)
        }
        var lastProject: Date?
        for var project in snap.projects {
            project.createdAt = Store.stamped(project.createdAt)
            if let previous = lastProject, project.createdAt < previous.addingTimeInterval(0.001) {
                project.createdAt = Store.stamped(previous.addingTimeInterval(0.001))
            }
            project.updatedAt = project.createdAt
            lastProject = project.createdAt
            persist(project)
        }
    }

    /// Redondea al milisegundo, que es la precisión con la que se guardan las
    /// fechas.
    ///
    /// Sin esto, el valor en memoria conserva la precisión completa de `Date` y
    /// el del archivo no, así que releer devuelve algo distinto de lo que hay
    /// cargado y **cada recarga parece un cambio**. Con el vigilante de carpeta
    /// encendido eso refrescaría la interfaz sin motivo e interrumpiría cualquier
    /// edición en curso.
    static func stamped(_ date: Date = .now) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded() / 1000)
    }

    /// La fecha de un cambio: ahora, pero **siempre posterior** a la que
    /// tenía. Redondeando al milisegundo, dos cambios seguidos —crear una tarea
    /// y ponerle la fecha que venía escrita— podían quedar con la misma, y el
    /// otro aparato, que se queda con la más reciente, no veía el segundo.
    static func sello(despuesDe previa: Date, ahora: Date = .now) -> Date {
        max(stamped(ahora), stamped(previa.addingTimeInterval(0.001)))
    }

    /// Fuerza que la fecha de creación sea estrictamente posterior a la de
    /// cualquier tarea existente.
    ///
    /// Las fechas se guardan con precisión de milisegundo (es lo máximo que da
    /// ISO8601), así que dos tareas creadas en el mismo milisegundo —pegar varias
    /// líneas, por ejemplo— empatarían, y el desempate por identificador es
    /// aleatorio: la lista se reordenaría entre arranques. Lo que hay que
    /// preservar es el orden, no el instante exacto, y desplazar un milisegundo
    /// no le importa a nadie.
    private func stampCreation(_ item: inout Item) {
        // La comparación es contra «último + 1 ms», no contra «último»: dos fechas
        // separadas por microsegundos son distintas en memoria pero colapsan al
        // mismo milisegundo al guardarse, y el empate reaparece al recargar.
        let minimo = 0.001
        var created = Store.stamped(item.createdAt)
        if let last = items.map(\.createdAt).max(),
           created < last.addingTimeInterval(minimo) {
            created = Store.stamped(last.addingTimeInterval(minimo))
        }
        item.createdAt = created
        item.updatedAt = created
        // Lo nuevo va al final de la prioridad.
        item.position = (items.map(\.position).max() ?? 0) + 1
    }

    /// Aplica un cambio a una tarea, le pone fecha de modificación y la guarda.
    /// Centralizado para que ninguna mutación se olvide de una de las tres.
    private func mutateItem(_ id: UUID, _ change: (inout Item) -> Void) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let antes = items[idx].updatedAt
        change(&items[idx])
        items[idx].updatedAt = Store.sello(despuesDe: antes)
        persist(items[idx])
    }

    private func mutateProject(_ id: UUID, _ change: (inout Project) -> Void) {
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        let antes = projects[idx].updatedAt
        change(&projects[idx])
        projects[idx].updatedAt = Store.sello(despuesDe: antes)
        persist(projects[idx])
    }

    private func mutateArea(_ id: UUID, _ change: (inout Area) -> Void) {
        guard let idx = areas.firstIndex(where: { $0.id == id }) else { return }
        let antes = areas[idx].updatedAt
        change(&areas[idx])
        areas[idx].updatedAt = Store.sello(despuesDe: antes)
        persist(areas[idx])
    }

    // MARK: - Consultas

    /// Lo que estaba en Hoy y ya has tachado hoy.
    ///
    /// No sale en ninguna lista —al completar, una tarea se cae de Hoy— pero
    /// hace falta para contar: un grupo de proyecto que solo contara lo que
    /// queda tendría un denominador que encoge, y el contador nunca se cerraría.
    public var hechasHoy: [Item] {
        items.filter(\.seHizoHoy).sorted(by: Item.byPosition)
    }

    public func items(for perspective: Perspective) -> [Item] {
        switch perspective {
        case .inbox:
            items.filter { !$0.isCompleted && $0.projectID == nil
                           && $0.when == nil && !$0.isSomeday }
                .sorted(by: Item.byPosition)
        case .today:
            // Aquí manda el orden manual: es la lista que se prioriza a diario.
            items.filter(\.isToday).sorted(by: Item.bySchedule)
        case .upcoming:
            // El día manda; dentro de cada día, el orden manual.
            items.filter(\.isUpcoming)
                .sorted {
                    let a = $0.when ?? .distantFuture, b = $1.when ?? .distantFuture
                    return a == b ? Item.bySchedule($0, $1) : a < b
                }
        case .anytime:
            items.filter(\.isAnytime).sorted(by: Item.byPosition)
        case .someday:
            items.filter { !$0.isCompleted && $0.isSomeday }
                .sorted(by: Item.byPosition)
        case .completed:
            items.filter(\.isCompleted)
                .sorted {
                    let a = $0.completedAt ?? .distantPast, b = $1.completedAt ?? .distantPast
                    return a == b ? Item.byCreation($1, $0) : a > b
                }
        case .project(let id):
            items.filter { !$0.isCompleted && $0.projectID == id }
                .sorted(by: Item.byPosition)
        case .area(let id):
            itemsInArea(id)
        case .tag(let name):
            items.filter { !$0.isCompleted && $0.hasTag(name) }
                .sorted(by: Item.byPosition)
        // Ya vienen ordenadas por cuándo se borraron, lo último arriba.
        case .papelera:
            borradas
        }
    }

    /// Las etiquetas en uso, en orden alfabético del idioma.
    ///
    /// Salen de las tareas y no de una lista aparte: una etiqueta existe
    /// mientras algo la lleve, y así no quedan etiquetas huérfanas que limpiar.
    public var allTags: [String] {
        var vistas: [String: String] = [:]
        for item in items where !item.isCompleted {
            for tag in item.tags { vistas[tag.lowercased()] = tag }
        }
        return vistas.values.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Un área no tiene tareas propias: enseña las de sus proyectos.
    private func itemsInArea(_ id: UUID) -> [Item] {
        let suyos = Set(projects.filter { $0.areaID == id }.map(\.id))
        return items
            .filter { !$0.isCompleted && $0.projectID.map(suyos.contains) == true }
            .sorted(by: Item.byPosition)
    }

    /// Los proyectos de un área, o los que no están en ninguna si es `nil`.
    public func projects(in areaID: UUID?) -> [Project] {
        projects.filter { $0.areaID == areaID }
    }

    public func area(_ id: UUID) -> Area? { areas.first { $0.id == id } }

    public func count(for perspective: Perspective) -> Int { items(for: perspective).count }

    /// Las tareas de «Próximamente» agrupadas por día, en orden. Sin agrupar,
    /// una lista de fechas mezcladas no dice de un vistazo qué cae cada día.
    public func upcomingByDay() -> [(day: Date, items: [Item])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: items(for: .upcoming)) { item in
            calendar.startOfDay(for: item.when ?? .distantFuture)
        }
        return grouped.keys.sorted().map { ($0, grouped[$0] ?? []) }
    }

    /// Cuántos días por delante se enseñan las vueltas que aún no existen.
    ///
    /// Dos semanas: lo que se planifica de un vistazo. Más lejos, una diaria
    /// llenaría `Próximamente` de copias de sí misma y taparía lo demás.
    public nonisolated static let diasDeVueltasPrevistas = 14

    /// Las vueltas de las repetitivas que **todavía no existen**, en los
    /// próximos días.
    ///
    /// Una repetitiva es una sola tarea viva: la siguiente nace al completar
    /// esta. Así que `Próximamente` enseñaba la rutina una vez y la semana se
    /// veía más vacía de lo que iba a estar. Esto calcula las que vendrán, con
    /// la misma cuenta que usa `spawnNextOccurrence` —desde el día de la serie,
    /// después de hoy y del día que tiene ahora, sin pasar del fin—, para que
    /// lo que se ve aquí sea lo que va a nacer.
    ///
    /// No son tareas ni se guardan: no se pueden tachar ni mover, porque no hay
    /// nada que tachar todavía. Si algún día lo fueran, cada aparato las
    /// crearía por su lado y la sincronía tendría que casarlas.
    public func vueltasPrevistas(dias: Int = Store.diasDeVueltasPrevistas,
                                 momento: Date = .now) -> [VueltaPrevista] {
        let cal = Calendar.current
        let hoy = cal.startOfDay(for: momento)
        guard let tope = cal.date(byAdding: .day, value: dias, to: hoy) else { return [] }
        var previstas: [VueltaPrevista] = []
        for item in items where !item.isCompleted && item.deletedAt == nil && !item.isSomeday {
            guard let recurrence = item.recurrence, let serie = item.diaDeLaSerie,
                  let when = item.when else { continue }
            // Ya parió la siguiente —se completó y se descompletó en otro
            // aparato, por ejemplo—: esa la enseña su propia tarea.
            guard !items.contains(where: { $0.spawnedFrom == item.id && !$0.isCompleted })
            else { continue }
            let desde = max(hoy, cal.startOfDay(for: when))
            let fin = item.recurrenceEnd.map { cal.startOfDay(for: $0) }
            var dia = recurrence.next(after: serie)
            var vueltas = 0
            var primera = true
            while dia <= tope, vueltas < 5000 {
                vueltas += 1
                if let fin, dia > fin { break }
                if dia > desde {
                    // La primera que nacería tiene identidad conocida: si la
                    // borraste tú, no nace, y con ella se acaba la serie.
                    if primera {
                        let identidad = UUID.derivada(de: item.id, y: Store.claveDeDia.string(from: dia))
                        if enterradas.contains(identidad) { break }
                        primera = false
                    }
                    previstas.append(VueltaPrevista(tarea: item, dia: dia))
                }
                dia = recurrence.next(after: dia)
            }
        }
        return previstas.sorted {
            $0.dia == $1.dia ? Item.bySchedule($0.tarea, $1.tarea) : $0.dia < $1.dia
        }
    }

    /// `Próximamente` por días, con las vueltas previstas de cada día detrás de
    /// sus tareas de verdad. Un día puede tener solo vueltas previstas.
    public func proximamentePorDia(momento: Date = .now) -> [DiaDeProximamente] {
        let cal = Calendar.current
        var dias: [Date: DiaDeProximamente] = [:]
        for (dia, tareas) in upcomingByDay() {
            dias[dia] = DiaDeProximamente(dia: dia, tareas: tareas, previstas: [])
        }
        for vuelta in vueltasPrevistas(momento: momento) {
            let dia = cal.startOfDay(for: vuelta.dia)
            dias[dia, default: DiaDeProximamente(dia: dia, tareas: [], previstas: [])]
                .previstas.append(vuelta)
        }
        return dias.values.sorted { $0.dia < $1.dia }
    }

    public func project(_ id: UUID) -> Project? { projects.first { $0.id == id } }

    public func title(for perspective: Perspective) -> String {
        if case .project(let id) = perspective {
            return project(id)?.name
                ?? String(localized: "Proyecto", comment: "Título genérico de la vista de un proyecto (sustantivo)")
        }
        if case .area(let id) = perspective {
            return area(id)?.name
                ?? String(localized: "Área", comment: "Título genérico de la vista de un área, grupo de proyectos")
        }
        return perspective.title
    }

    // MARK: - Mutaciones de tareas

    /// Divide un texto (normalmente pegado) en títulos de tarea: uno por
    /// línea, sin viñetas (`*`, `-`, `•`, `1.`, `1)`) ni espacios sobrantes.
    /// Un texto de una sola línea devuelve un único título.
    public static func titles(from text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            var s = line.trimmingCharacters(in: .whitespaces)
            if let bullet = s.range(of: #"^([*\-•·+]|\d+[.)])\s+"#, options: .regularExpression) {
                s.removeSubrange(bullet)
                s = s.trimmingCharacters(in: .whitespaces)
            }
            return s.isEmpty ? nil : s
        }
    }

    /// Crea una tarea por cada línea del texto, en orden.
    @discardableResult
    /// Aquí entran **todas** las tareas que se escriben o se dictan: la fila de
    /// la lista, el panel del atajo, la barra de menús, la captura del teléfono,
    /// el atajo de Siri y lo que se dicta al reloj. Por eso la fecha se lee aquí
    /// y no en cada sitio: seis interfaces que entienden lo mismo porque llaman
    /// a lo mismo, no porque se hayan puesto de acuerdo.
    public func addItems(from text: String, in perspective: Perspective) -> [Item] {
        Store.titles(from: text).map { linea in
            let leido = Cuando.leer(linea)
            let item = addItem(title: leido.titulo, in: perspective)
            // Dentro de un proyecto ya está dicho dónde va; fuera, el nombre de
            // uno en el título lo dice. El título no se toca: «Arreglar los
            // comercios de» no es el nombre de nada.
            if case .project = perspective {} else if let proyecto = Store.proyectoNombrado(
                en: leido.titulo, entre: projects) {
                mutateItem(item.id) { $0.projectID = proyecto.id }
            }
            guard let dia = leido.dia else { return items.first { $0.id == item.id } ?? item }
            schedule(item, to: dia)
            if let minuto = leido.minuto { setTime(item, to: minuto) }
            return items.first { $0.id == item.id } ?? item
        }
    }

    /// El proyecto que nombra un título, si nombra alguno.
    ///
    /// «Arreglar el editar comercios de Krondoc» es de Krondoc, y apuntarla en
    /// la bandeja para luego arrastrarla allí es hacer dos veces lo mismo.
    ///
    /// Con cuidado de no ver proyectos donde no los hay:
    /// - **Palabra entera**, sin tildes: «Casa» no dentro de «casamiento».
    /// - **Con la mayúscula del nombre**: la primera letra tiene que ir como en
    ///   el proyecto. Sin esto, los proyectos con nombre de palabra corriente
    ///   se llevaban cualquier frase: «Mirar la pauta de la medicación» acababa
    ///   en Pauta y «Revisar redes del router» en Redes. Escrito con mayúscula
    ///   es un nombre propio; en minúscula, una palabra. El resto de letras da
    ///   igual: «Youtube» es YouTube y «CASA» es Casa.
    /// - Solo los vivos: lo completado o borrado ya no recibe trabajo.
    /// - Nombres de tres letras o más: con dos, «TV» o «UX» saldrían en
    ///   cualquier frase.
    /// - Si uno está dentro de otro, el de fuera: «Subir la portada de Krondoc
    ///   Web» es de «Krondoc Web» aunque diga también «Krondoc». Pero dos
    ///   proyectos distintos en la misma frase —«llevar la casa al coche»— no
    ///   dicen cuál: ahí no se elige ninguno, que elegir a suertes es
    ///   equivocarse la mitad de las veces sin que se note.
    nonisolated static func proyectoNombrado(en titulo: String,
                                             entre proyectos: [Project]) -> Project? {
        func plano(_ t: String) -> String {
            t.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
        /// Sin tildes pero con sus mayúsculas, para poder mirar la primera.
        func sinTildes(_ t: String) -> String {
            t.precomposedStringWithCanonicalMapping
                .folding(options: [.diacriticInsensitive], locale: nil)
        }
        func patron(_ nombre: String) -> String {
            #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: nombre)
                + #"(?![\p{L}\p{N}])"#
        }
        let texto = sinTildes(titulo)
        let ns = texto as NSString
        let encajan: [(proyecto: Project, nombre: String)] = proyectos.compactMap { proyecto in
            guard proyecto.deletedAt == nil, !proyecto.isCompleted else { return nil }
            let nombre = sinTildes(proyecto.name).trimmingCharacters(in: .whitespaces)
            guard nombre.count >= 3, let primera = nombre.first,
                  let re = try? NSRegularExpression(pattern: patron(nombre),
                                                    options: [.caseInsensitive])
            else { return nil }
            let comoElNombre = re.matches(in: texto, range: NSRange(location: 0, length: ns.length))
                .contains { m in
                    ns.substring(with: m.range).first.map { $0.isUppercase == primera.isUppercase } ?? false
                }
            guard comoElNombre else { return nil }
            return (proyecto, plano(nombre))
        }
        // Fuera los que solo encajan por estar dentro de otro que también encaja.
        let quedan = encajan.filter { uno in
            !encajan.contains { otro in
                otro.nombre != uno.nombre
                    && otro.nombre.range(of: patron(uno.nombre), options: .regularExpression) != nil
            }
        }
        return quedan.count == 1 ? quedan[0].proyecto : nil
    }

    /// La otra lectura del mismo texto: una sola tarea, y el resto de líneas
    /// como sus pasos. La primera línea hace de título.
    @discardableResult
    public func addItemWithChecklist(from text: String, in perspective: Perspective) -> Item? {
        let titulos = Store.titles(from: text)
        guard let primera = titulos.first else { return nil }
        let item = addItem(title: primera, in: perspective)
        for paso in titulos.dropFirst() { addStep(to: item, title: paso) }
        return items.first { $0.id == item.id }
    }

    /// Crea una tarea ya encajada en la perspectiva activa.
    @discardableResult
    public func addItem(title: String, in perspective: Perspective) -> Item {
        var item = Item(title: title)
        switch perspective {
        // En «Cualquier momento», una tarea sin fecha ni proyecto caería a la
        // bandeja y desaparecería de la vista; con fecha de hoy se queda donde
        // se creó.
        case .today, .anytime:
            item.when = Calendar.current.startOfDay(for: .now)
        case .upcoming:
            // Sin más contexto, «próximamente» más cercano es mañana.
            item.when = Calendar.current.startOfDay(
                for: Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now)
        case .someday:
            item.isSomeday = true
        case .project(let id):
            item.projectID = id
        // Creada dentro de una etiqueta, nace con ella puesta.
        case .tag(let name):
            item.tags = [name]
        // Un área no puede recibir una tarea: no sabría a qué proyecto colgarla.
        // La interfaz ni siquiera ofrece añadir estando en una. Y en la papelera
        // no se crea: es lo que ya no está.
        case .inbox, .completed, .area, .papelera:
            break
        }
        stampCreation(&item)
        items.append(item)
        persist(item)
        return item
    }


    public func update(_ item: Item) {
        mutateItem(item.id) { $0 = item }
    }

    public func toggleComplete(_ item: Item, momento: Date = .now) {
        // Todo se lee del almacén y nada del valor que llega: quien llama puede
        // tener una copia de antes de ponerle la hora, la repetición o los
        // pasos, y la sucesora nacería sin ellos.
        guard let antes = items.first(where: { $0.id == item.id }) else { return }
        let completandoAhora = !antes.isCompleted
        mutateItem(item.id) {
            // Destacharla pasados los siete días no devuelve los ficheros: la
            // limpieza ya se los llevó, y la lista no puede prometer lo que no
            // está. Se quita **aquí**, que es un cambio que hiciste tú, y no al
            // arrancar.
            if $0.isCompleted, $0.adjuntosCaducados() { $0.adjuntos = [] }
            $0.isCompleted.toggle()
            $0.completedAt = $0.isCompleted ? Store.stamped() : nil
            // Si vuelve a abrirse, que no arrastre un «ahora no» de otro día.
            $0.snoozedUntil = nil
        }
        guard let ahora = items.first(where: { $0.id == item.id }) else { return }
        if completandoAhora {
            spawnNextOccurrence(of: ahora, momento: momento)
        } else {
            retireSpawnedSuccessor(of: ahora)
        }
    }

    /// Al completar una tarea repetitiva, crea la siguiente.
    ///
    /// La completada se queda en el historial y nace una sucesora con la fecha
    /// avanzada. La alternativa —mover la misma tarea hacia adelante— dejaría sin
    /// rastro de lo hecho, que es justo lo que uno quiere ver de una rutina.
    /// El día, en texto, del que se deriva la identidad de una repetición.
    ///
    /// Sin hora y sin zona: lo que identifica una vuelta es el día del
    /// calendario, y dos aparatos en la misma zona tienen que escribir la misma
    /// cadena. Cruzando husos podrían discrepar un día y repetirse una tarea:
    /// mucho menos malo que dos tareas cada día en el mismo huso.
    nonisolated static let claveDeDia: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private func spawnNextOccurrence(of item: Item, momento: Date = .now) {
        guard let recurrence = item.recurrence else { return }
        // Si ya parió una vuelta que sigue viva, no pare otra.
        //
        // La identidad derivada no basta: sale del día que le toca, y ese día
        // depende de cuándo se tacha. Tachada el 14 por la noche, la siguiente
        // es la del 15; si un aparato la destacha y se vuelve a tachar el 15
        // por la mañana, la siguiente pasa a ser la del 16 —otra identidad— y
        // quedaban dos «Revisión diaria» el mismo día.
        guard !items.contains(where: { $0.spawnedFrom == item.id }) else { return }
        guard let proxima = proximaVuelta(de: item, momento: momento) else { return }

        // La identidad de la vuelta siguiente **se deriva**, no se sortea: de la
        // tarea que la pare y del día que le toca. Con dos aparatos, cada uno
        // completa por su lado y los dos llegan al mismo identificador, así que
        // el cruce de carpetas las une en vez de dejar dos tareas iguales para
        // mañana.
        let identidad = UUID.derivada(de: item.id, y: Store.claveDeDia.string(from: proxima))
        // Y si esa vuelta ya existe —porque la parió el otro aparato y llegó
        // antes, o porque esta se completó, se descompletó y se volvió a
        // completar— no se crea otra.
        guard !items.contains(where: { $0.id == identidad }) else { return }
        // Y si esa vuelta la borraste tú, se queda borrada. Volver a parirla
        // sería discutir contigo cada vez que se completa la madre.
        guard !enterradas.contains(identidad) else { return }

        var siguiente = Item(title: item.title)
        siguiente.id = identidad
        siguiente.notes = item.notes
        siguiente.projectID = item.projectID
        siguiente.when = proxima
        // La hora es lo que hace útil una repetitiva: «todos los días a las
        // nueve». Si no se heredara, la segunda vuelta ya no tendría hora.
        siguiente.timeOfDay = item.timeOfDay
        siguiente.warnBefore = item.warnBefore
        siguiente.estimate = item.estimate
        siguiente.tags = item.tags
        // Los pasos vuelven sin marcar: la lista es la de esta vuelta, no la
        // de la anterior ya hecha.
        siguiente.checklist = item.checklist.map { ChecklistStep(title: $0.title) }
        siguiente.recurrence = recurrence
        siguiente.recurrenceEnd = item.recurrenceEnd
        siguiente.spawnedFrom = item.id
        // Los adjuntos no pasan: son de esta vuelta —el justificante de este
        // mes, la foto de hoy— y se van con ella a los siete días.
        stampCreation(&siguiente)
        siguiente.position = item.position
        items.append(siguiente)
        persist(siguiente)
    }

    /// El día de la vuelta que sigue a esta, o `nil` si la serie se acaba aquí
    /// —no se repite, o la siguiente cae pasado su fin—.
    public func proximaVuelta(de item: Item, momento: Date = .now) -> Date? {
        guard let recurrence = item.recurrence else { return nil }
        // La cuenta sale de la fecha que tenía y no de hoy, para que una semanal
        // completada con un día de retraso siga cayendo en su día de la semana.
        // Y si se trasladó, del día que le tocaba y no del de destino: pasar
        // el miércoles al jueves no convierte la serie en de los jueves.
        //
        // Pero se avanza hasta pasar de hoy. Sin eso, completar una diaria con
        // tres días de retraso paría una sucesora ya vencida, y habría que
        // completarla tantas veces como días de retraso llevara solo para
        // ponerse al día: la app pidiendo cuentas por unos días que ya pasaron.
        let cal = Calendar.current
        let hoy = cal.startOfDay(for: momento)
        var proxima = recurrence.next(after: item.diaDeLaSerie ?? Store.stamped(momento))
        // El tope corta un bucle infinito si alguna vez `next` no avanzara.
        var vueltas = 0
        while cal.startOfDay(for: proxima) <= hoy, vueltas < 5000 {
            proxima = recurrence.next(after: proxima)
            vueltas += 1
        }
        // Pasado el fin, la última repetición se completa y no nace ninguna más.
        // Se comprueba después de ponerse al día: una serie que terminó mientras
        // la tarea estaba atrasada no debe revivir.
        if let fin = item.recurrenceEnd,
           cal.startOfDay(for: proxima) > cal.startOfDay(for: fin) { return nil }
        return proxima
    }

    /// Pone la tarea en la noche de hoy, o la devuelve al día.
    ///
    /// Ponerla en la noche la trae a hoy si era de otro día —una atrasada, por
    /// ejemplo—: la noche es solo la de hoy. Lo que tiene hora no se toca: la
    /// hora ya dice cuándo, y la interfaz no lo ofrece.
    public func ponerEstaNoche(_ item: Item, _ deNoche: Bool, momento: Date = .now) {
        let cal = Calendar.current
        let hoy = cal.startOfDay(for: momento)
        mutateItem(item.id) {
            guard deNoche else { $0.nocheDel = nil; return }
            guard $0.timeOfDay == nil, !$0.isCompleted else { return }
            if $0.when.map({ cal.isDate($0, inSameDayAs: hoy) }) != true { $0.ponerDia(hoy) }
            $0.isSomeday = false
            $0.snoozedUntil = nil
            $0.nocheDel = hoy
        }
    }

    /// Si al eliminar hay que preguntar «¿solo esta vez o toda la serie?».
    /// Solo si se repite y queda algo que elegir: una vuelta sin siguiente es
    /// la última, y quitarla sola o con la serie es lo mismo.
    public func preguntarAlEliminar(_ item: Item) -> Bool {
        guard let actual = items.first(where: { $0.id == item.id }),
              actual.recurrence != nil else { return false }
        return actual.isCompleted || proximaVuelta(de: actual) != nil
    }

    /// Lo que hace cada respuesta, dicho antes de elegir. El mismo texto en el
    /// Mac y en el teléfono.
    public func queHaceSoloEsta(_ item: Item) -> String {
        let actual = items.first { $0.id == item.id } ?? item
        if actual.isCompleted {
            return String(localized: "Solo esta vez la quita de Completadas y la serie sigue. Toda la serie quita también lo que queda por hacer; lo ya hecho se queda.",
                          comment: "Al eliminar una vuelta ya hecha de una tarea repetitiva")
        }
        let dia = (proximaVuelta(de: actual) ?? .now).formatted(.dateTime.weekday(.wide).day().month(.wide))
        return String(localized: "Solo esta vez la pasa a su siguiente día, el \(dia). Toda la serie la quita para siempre; lo ya hecho se queda.",
                      comment: "Al eliminar una tarea repetitiva; el día es el de la vuelta siguiente, «jueves, 4 de diciembre»")
    }

    /// Quita **solo esta vuelta** de una repetitiva; la serie sigue.
    ///
    /// `delete` acaba la rutina entera, y a veces lo que se quiere es saltarse
    /// un día: «este miércoles no hay reunión». No se puede hacer borrando
    /// esta tarea, porque la vuelta siguiente nace al completar esta: borrada,
    /// ya no nacería ninguna. Así que la tarea **salta a su vuelta siguiente**
    /// —el mismo día que le tocaría si la completaras ahora— sin pasar por
    /// Completadas, que es para lo hecho.
    ///
    /// Una vuelta ya tachada sí se borra sola: su sucesora ya nació, y quitarla
    /// del historial no tiene por qué llevarse la rutina.
    ///
    /// Si no queda vuelta siguiente —la serie acaba aquí—, saltarla y acabarla
    /// son lo mismo, y se borra como siempre. Devuelve el día al que saltó.
    @discardableResult
    public func quitarSoloEsta(_ item: Item, momento: Date = .now) -> Date? {
        guard let actual = items.first(where: { $0.id == item.id }) else { return nil }
        if actual.isCompleted {
            enterrar(actual.id)
            pilaDeBorrados.append(.tarea(actual.id))
            return nil
        }
        guard let proxima = proximaVuelta(de: actual, momento: momento) else {
            delete(actual)
            return nil
        }
        pilaDeBorrados.append(.salto(actual.id, dia: actual.when, ancla: actual.recurrenceAnchor,
                                     pasos: actual.checklist, aDia: proxima))
        mutateItem(actual.id) {
            $0.when = proxima
            // Cae en el día de su serie: ya no está trasladada.
            $0.recurrenceAnchor = nil
            $0.snoozedUntil = nil
            // Es otra vuelta, y empieza con los pasos sin marcar, como las que
            // nacen al completar.
            $0.checklist = $0.checklist.map { ChecklistStep(id: $0.id, title: $0.title) }
        }
        return proxima
    }

    /// Al descompletar, retira la sucesora que se generó si nadie la ha tocado.
    ///
    /// Sin esto, marcar y desmarcar una repetitiva dejaría copias acumuladas.
    private func retireSpawnedSuccessor(of item: Item) {
        guard let sucesora = items.first(where: {
            $0.spawnedFrom == item.id && !$0.isCompleted
        }) else { return }
        enterrar(sucesora.id)
        // Retirada por la app y no por ti. La lápida se queda —el otro aparato
        // tiene que enterarse de que esa vuelta se fue— pero aquí deja de
        // contar como «borrada a mano»: si vuelves a completar la madre, la
        // vuelta tiene que volver.
        enterradas.remove(sucesora.id)
    }

    /// Borrar deja una lápida en lugar de eliminar el archivo: si se eliminara,
    /// un dispositivo que no vio el borrado resucitaría la tarea al sincronizar.
    /// Marcar hecha una tarea por su identificador, **sin alternar**.
    ///
    /// Es lo que obedece una orden que viene de fuera —hoy, del reloj—, y por
    /// eso no es `toggleComplete`: la entrega de una orden puede repetirse, y
    /// alternar dos veces devolvería a pendiente lo que acabas de tachar.
    ///
    /// Devuelve si cambió algo. Falso no es un error: la tarea puede haberse
    /// completado ya aquí, o haberse borrado mientras la orden viajaba, y
    /// ninguna de las dos cosas hay que contársela a nadie.
    @discardableResult
    public func completar(_ id: UUID) -> Bool {
        guard let item = items.first(where: { $0.id == id }),
              !item.isCompleted, item.deletedAt == nil else { return false }
        toggleComplete(item)
        return true
    }

    /// Borra una tarea, y si se repite, **también sus repeticiones por hacer**.
    ///
    /// Una repetitiva no es una tarea, es una cadena: cada vez que se tacha
    /// nace la siguiente. Borrar solo la que tienes delante dejaba vivo el
    /// resto —borras la de hoy, ya tachada, y mañana vuelve a salir—, y borrar
    /// una rutina es decir que se acabó.
    ///
    /// Las tachadas no. **Tachar no es borrar**: una vuelta hecha es una tarea
    /// acabada, historial de Completadas, y sigue ahí aunque la rutina se
    /// termine. Lo que se va es la que borras y las que quedaban por hacer.
    /// Se van juntas a la papelera, y `⌘Z` o la papelera las devuelven juntas.
    public func delete(_ item: Item) {
        let ids = Store.serie(de: item.id, en: items).filter { id in
            id == item.id || items.contains { $0.id == id && !$0.isCompleted }
        }
        // La que tienes delante, la última: la papelera enseña lo último
        // arriba, y es la que buscarás.
        for id in ids where id != item.id { enterrar(id) }
        enterrar(item.id)
        pilaDeBorrados.append(ids.count == 1 ? .tarea(item.id) : .serie(Array(ids)))
    }

    /// Las vueltas de una serie: la tarea, las que la parieron y las que parió
    /// ella, siguiendo `spawnedFrom` en los dos sentidos. Una tarea que no se
    /// repite es una serie de una.
    nonisolated static func serie(de id: UUID, en tareas: [Item]) -> Set<UUID> {
        var dentro: Set<UUID> = [id]
        var pendientes = [id]
        while let actual = pendientes.popLast() {
            let madre = tareas.first { $0.id == actual }?.spawnedFrom
            for t in tareas where !dentro.contains(t.id)
                && (t.spawnedFrom == actual || t.id == madre) {
                dentro.insert(t.id)
                pendientes.append(t.id)
            }
        }
        return dentro.filter { id in tareas.contains { $0.id == id } }
    }

    /// Una tarea a la papelera, sola. Lo que hacen `delete`, para cada vuelta
    /// de la serie, y la retirada de una sucesora al destachar.
    private func enterrar(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        var buried = items.remove(at: idx)
        buried.deletedAt = Store.sello(despuesDe: buried.updatedAt)
        buried.updatedAt = buried.deletedAt!
        enterradas.insert(buried.id)
        borradas.insert(buried, at: 0)
        persist(buried)
    }

    /// Poner o quitar fecha saca la tarea de «Algún día» en ambos casos: una
    /// tarea aparcada y con fecha a la vez sería un estado contradictorio.
    public func schedule(_ item: Item, to date: Date?) {
        mutateItem(item.id) {
            $0.ponerDia(date.map { Calendar.current.startOfDay(for: $0) })
            $0.isSomeday = false
            // Quitar el día se lleva la hora: una hora sin día no dice cuándo.
            if date == nil { $0.sinHora() }
            // Cambiar el plan borra el aplazamiento: ese «ahora no» hablaba de
            // otro momento.
            $0.snoozedUntil = nil
        }
    }

    /// Pone o quita la hora, en minutos desde medianoche.
    ///
    /// Ponérsela a algo sin fecha lo programa para hoy: una hora suelta no
    /// significa nada, y «a las nueve» sin más quiere decir las nueve de hoy.
    /// `margenInicial` es el de los ajustes, y se aplica **solo si la tarea no
    /// tenía margen propio**: es un valor de partida, no una regla viva. Si
    /// mandara siempre, cambiar la preferencia reescribiría en silencio el
    /// margen de todo lo ya puesto.
    public func setTime(_ item: Item, to minutes: Int?, margenInicial: Int = 0) {
        mutateItem(item.id) {
            $0.timeOfDay = minutes.map { max(0, min(24 * 60 - 1, $0)) }
            // Con hora ya no es «esta noche»: es a esa hora.
            if minutes != nil { $0.nocheDel = nil }
            if minutes != nil, $0.when == nil {
                $0.when = Calendar.current.startOfDay(for: .now)
                $0.isSomeday = false
            }
            // Un margen sin hora no cuenta desde ninguna parte.
            if minutes == nil {
                $0.warnBefore = nil
            } else if $0.warnBefore == nil, margenInicial > 0 {
                $0.warnBefore = min(24 * 60, margenInicial)
            }
            $0.snoozedUntil = nil
        }
    }

    /// Pone o quita el margen del aviso, en minutos antes de la hora.
    ///
    /// Cero es no tener margen y no «avisar cero minutos antes», que es lo
    /// mismo dicho de forma que luego habría que distinguir en cinco sitios.
    public func setWarnBefore(_ item: Item, to minutes: Int?) {
        mutateItem(item.id) {
            guard let minutes, minutes > 0 else { $0.warnBefore = nil; return }
            $0.warnBefore = min(24 * 60, minutes)
        }
    }

    /// Pone o quita la estimación, en minutos.
    public func setEstimate(_ item: Item, to minutes: Int?) {
        mutateItem(item.id) {
            guard let minutes, minutes > 0 else { $0.estimate = nil; return }
            $0.estimate = min(24 * 60, minutes)
        }
    }

    /// Aplaza el aviso: vuelve a sonar dentro de esos minutos.
    ///
    /// No toca la hora de la tarea. Aplazar es «ahora no puedo», no un cambio
    /// de plan: si moviera la hora, cada aplazamiento reescribiría el horario y
    /// una rutina de las nueve acabaría a las once sin que nadie lo decidiera.
    public func snooze(_ item: Item, minutes: Int, now: Date = .now) {
        mutateItem(item.id) {
            $0.snoozedUntil = Store.stamped(now.addingTimeInterval(TimeInterval(minutes * 60)))
        }
    }

    /// Borra los archivos de lo eliminado hace más de `retention`.
    ///
    /// La lápida existe solo para que un dispositivo que no vio el borrado no
    /// resucite la tarea al sincronizar. Cumplido ese plazo ya no protege de
    /// nada: es un archivo que se lee en cada carga y ocupa sitio en iCloud.
    ///
    /// Hace falta que **las dos fechas** pasen del plazo: la del borrado y la
    /// de la última modificación. Vaciar la papelera pone la de borrado un mes
    /// atrás, y mirando solo esa el archivo se barría en el siguiente arranque,
    /// antes de que el otro aparato recibiera la caducidad; el puente veía que
    /// aquí faltaba y devolvía su copia, y la papelera se rellenaba sola. La
    /// última modificación es la del vaciado, así que la lápida caducada espera
    /// el mismo mes que cualquier otra, invisible.
    ///
    /// Devuelve cuántos archivos borró.
    @discardableResult
    func purgeOldTombstones(olderThan retention: TimeInterval = Retention.tombstones,
                            now: Date = .now) -> Int {
        guard !inMemory else { return 0 }
        let fm = FileManager.default
        let limite = now.addingTimeInterval(-retention)
        var borrados = 0
        var barridas: [Ficha.Clave] = []

        func purge<T: Timestamped>(_ dir: URL, as type: T.Type,
                                   deletedAt: (T) -> Date?) {
            guard let files = try? fm.contentsOfDirectory(at: dir,
                                                          includingPropertiesForKeys: nil)
            else { return }
            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file),
                      let objeto = try? decoder.decode(T.self, from: data),
                      let fecha = deletedAt(objeto), fecha < limite,
                      objeto.updatedAt < limite else { continue }
                if (try? fm.removeItem(at: file)) != nil {
                    borrados += 1
                    if let tipo = Ficha.Tipo(carpeta: dir.lastPathComponent),
                       let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) {
                        barridas.append(Ficha.Clave(tipo, id))
                    }
                }
            }
        }
        purge(itemsDir, as: Item.self) { $0.deletedAt }
        purge(projectsDir, as: Project.self) { $0.deletedAt }
        purge(areasDir, as: Area.self) { $0.deletedAt }
        if !barridas.isEmpty {
            if let alPurgar { alPurgar(barridas) } else { Apuntes.apuntar(borrar: barridas, en: root) }
        }
        return borrados
    }

    /// Posiciones estrictamente crecientes para una lista ya ordenada,
    /// cambiando solo las que empatan con la anterior.
    ///
    /// Entre dos iguales no hay punto medio, así que arrastrar entre ellas no
    /// movería nada. Antes esto se arreglaba **al abrir** renumerando todas
    /// las tareas, y era lo que destachaba lo tachado en el otro aparato: se
    /// reescribían desde la copia de esta carpeta, que podía ser vieja, y con
    /// fecha nueva ganaban en el siguiente cruce. Ahora se hace al arrastrar,
    /// solo en la lista que se ordena y solo en las empatadas.
    nonisolated static func desempatadas(_ posiciones: [Double]) -> [Double] {
        var nuevas = posiciones
        for i in nuevas.indices.dropFirst() where nuevas[i] <= nuevas[i - 1] {
            let previa = nuevas[i - 1]
            let siguiente = nuevas[(i + 1)...].first { $0 > previa }
            nuevas[i] = siguiente.map { (previa + $0) / 2 } ?? previa + 1
        }
        return nuevas
    }

    /// Coloca `item` justo antes de `other`, o al final si `other` es `nil`.
    ///
    /// La posición sale del punto medio entre las dos vecinas, así que reordenar
    /// **escribe un solo archivo**. Reasignar posiciones correlativas a toda la
    /// lista sería más simple de leer, pero reescribiría decenas de archivos por
    /// cada arrastre, y con la carpeta sincronizada eso es tráfico y ocasiones de
    /// conflicto por nada.
    /// Soltar una tarea sobre otra en `Hoy`.
    ///
    /// La fila sobre la que sueltas dice **dos cosas y no una**: la prioridad y,
    /// si está dentro de un bloque de proyecto, el proyecto. Aplicar solo la
    /// primera es lo que hacía que el gesto mintiera: soltabas una tarea entre
    /// dos de Mudanza y aparecía debajo del bloque entero, porque el bloque se
    /// dibuja de una pieza y ella no era de Mudanza. Es el mismo caso que
    /// «Próximamente» con el día, y se arregla igual.
    ///
    /// Al revés no: soltar **fuera** de un bloque no le quita el proyecto a
    /// nadie. Una fila suelta no es un sitio —puede ser la única tarea de otro
    /// proyecto hoy— y desorganizar una tarea por arrastrarla dos filas sería
    /// destruir con el gesto que sirve para ordenar el día. Para sacarla está
    /// «Mover a», que lo dice en voz alta.
    ///
    /// Vive aquí y no en la vista para que la semántica sea una sola y se pueda
    /// probar: el arrastre es lo único de esta lista que no se puede comprobar
    /// mirándola.
    public func soltar(_ item: Item, sobre destino: Item, enBloque: Bool) {
        if enBloque, let proyecto = destino.projectID, item.projectID != proyecto {
            move(item, to: .project(proyecto))
        }
        place(item, before: destino, in: .today)
    }

    public func place(_ item: Item, before other: Item?, in perspective: Perspective) {
        // «Próximamente» está agrupada por día, así que la fila sobre la que
        // sueltas dice dos cosas y no una: la prioridad **y** el día. Aplicar
        // solo la primera era lo que hacía que el gesto pareciera no hacer nada:
        // la tarea se quedaba donde estaba, en su día de antes.
        let destino: Date? = {
            guard case .upcoming = perspective, let other else { return nil }
            return other.day
        }()

        var lista = items(for: perspective).filter { $0.id != item.id }
        // Las posiciones son globales, no por día, y el orden de la lista lo
        // marca primero la fecha. La vecina de arriba de la primera tarea de un
        // día es la última del día anterior, cuya posición no tiene por qué ser
        // menor: el punto medio con ella caería en cualquier sitio. Los vecinos
        // que cuentan son los del día de destino.
        if let destino { lista = lista.filter { $0.day == destino } }
        guard !lista.isEmpty else { return }
        if Set(lista.map(\.position)).count != lista.count {
            let nuevas = Store.desempatadas(lista.map(\.position))
            for i in lista.indices where nuevas[i] != lista[i].position {
                mutateItem(lista[i].id) { $0.position = nuevas[i] }
                lista[i].position = nuevas[i]
            }
        }

        let nueva: Double
        if let other, let idx = lista.firstIndex(where: { $0.id == other.id }) {
            let anterior = idx > 0 ? lista[idx - 1].position : lista[idx].position - 2
            nueva = (anterior + lista[idx].position) / 2
        } else {
            nueva = (lista.map(\.position).max() ?? 0) + 1
        }
        mutateItem(item.id) {
            if let destino, destino != $0.day {
                $0.ponerDia(destino)
                $0.isSomeday = false
            }
            $0.position = nueva
        }
    }

    /// Mueve la tarea a la lista indicada, aplicando lo que esa lista significa.
    ///
    /// Las listas son consultas, no carpetas: «mover» es cambiar los campos que
    /// hacen que la tarea caiga en esa consulta. Vive aquí y no en la vista para
    /// que la semántica sea una sola y se pueda probar.
    public func move(_ item: Item, to perspective: Perspective) {
        switch perspective {
        case .inbox:
            // La bandeja es lo que no tiene nada decidido: ni fecha, ni proyecto.
            mutateItem(item.id) {
                $0.ponerDia(nil)
                $0.sinHora()
                $0.isSomeday = false
                $0.projectID = nil
                $0.isCompleted = false
                $0.completedAt = nil
            }
        case .today:
            mutateItem(item.id) {
                $0.ponerDia(Calendar.current.startOfDay(for: .now))
                $0.isSomeday = false
                $0.isCompleted = false
                $0.completedAt = nil
            }
        case .upcoming:
            // Si ya tenía fecha futura se respeta; si no, mañana.
            let manana = Calendar.current.startOfDay(
                for: Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now)
            mutateItem(item.id) {
                let actual = $0.when.map { Calendar.current.startOfDay(for: $0) }
                $0.ponerDia((actual.map { $0 > Calendar.current.startOfDay(for: .now) } == true)
                    ? actual : manana)
                $0.isSomeday = false
                $0.isCompleted = false
                $0.completedAt = nil
            }
        case .anytime:
            // Se puede hacer ya, pero sin día asignado. Conserva el proyecto.
            mutateItem(item.id) {
                $0.ponerDia(nil)
                $0.sinHora()
                $0.isSomeday = false
                $0.isCompleted = false
                $0.completedAt = nil
            }
        case .someday:
            mutateItem(item.id) {
                $0.isSomeday = true
                $0.ponerDia(nil)
                $0.sinHora()
                $0.isCompleted = false
                $0.completedAt = nil
            }
        case .completed:
            mutateItem(item.id) {
                guard !$0.isCompleted else { return }
                $0.isCompleted = true
                $0.completedAt = Store.stamped()
            }
        case .project(let id):
            mutateItem(item.id) { $0.projectID = id }
        case .area:
            break
        // Soltar una tarea sobre una etiqueta se la pone; no le quita las demás,
        // que para eso no son excluyentes.
        case .tag(let name):
            addTag(item, name)
        // A la papelera no se «mueve»: se borra, que es otra cosa y tiene su
        // propio gesto. Arrastrar hasta ahí sería un segundo camino para lo
        // único irreversible que hay.
        case .papelera:
            break
        }
    }

    /// Fija o quita la fecha límite. Es independiente de `when`: se puede tener
    /// una entrega el viernes y no haber decidido aún cuándo ponerse.
    public func setDeadline(_ item: Item, to date: Date?) {
        mutateItem(item.id) {
            $0.deadline = date.map { Calendar.current.startOfDay(for: $0) }
        }
    }

    /// Fija o quita la repetición. Quitarla borra también su fecha de fin: un
    /// «hasta» sin repetición no significa nada.
    ///
    /// Elegirla de nuevo cuenta desde el día que tiene ahora: la serie empieza
    /// donde está la tarea, y lo que hubiera de un traslado anterior se olvida.
    public func setRecurrence(_ item: Item, to recurrence: Recurrence?) {
        mutateItem(item.id) {
            $0.recurrence = recurrence
            $0.recurrenceAnchor = nil
            if recurrence == nil { $0.recurrenceEnd = nil }
        }
    }

    /// Que la serie siga desde el día que tiene ahora la tarea.
    ///
    /// Trasladar una vuelta no mueve la serie; esto sí. Es para cuando el
    /// cambio no es de una vez —«la reunión pasa a los jueves»— y no para
    /// cuando hoy no se pudo.
    public func repetirDesdeAqui(_ item: Item) {
        guard items.first(where: { $0.id == item.id })?.recurrenceAnchor != nil else { return }
        mutateItem(item.id) { $0.recurrenceAnchor = nil }
    }

    /// Hasta cuándo se repite. `nil` = no acaba nunca.
    public func setRecurrenceEnd(_ item: Item, to date: Date?) {
        mutateItem(item.id) {
            $0.recurrenceEnd = date.map { Calendar.current.startOfDay(for: $0) }
        }
    }

    /// Aparca la tarea en «Algún día», quitándole cualquier fecha.
    public func park(_ item: Item) {
        mutateItem(item.id) {
            $0.isSomeday = true
            $0.ponerDia(nil)
            $0.sinHora()
        }
    }

    // MARK: - Mutaciones de proyectos

    @discardableResult
    public func addProject(name: String) -> Project {
        var project = Project(name: name.isEmpty
                              ? String(localized: "Nuevo proyecto", comment: "Nombre de un proyecto recién creado sin nombre")
                              : name)
        var created = Store.stamped(project.createdAt)
        if let last = projects.map(\.createdAt).max(),
           created < last.addingTimeInterval(0.001) {
            created = Store.stamped(last.addingTimeInterval(0.001))
        }
        project.createdAt = created
        project.updatedAt = created
        project.position = (projects.map(\.position).max() ?? 0) + 1
        projects.append(project)
        persist(project)
        return project
    }

    /// Coloca `project` justo antes de `other`, o al final si `other` es `nil`.
    /// Mismo hueco entre vecinos que en las tareas: mueve uno, escribe uno.
    public func place(_ project: Project, before other: Project?) {
        var lista = projects.filter { $0.id != project.id }
        guard !lista.isEmpty else { return }
        if Set(lista.map(\.position)).count != lista.count {
            let nuevas = Store.desempatadas(lista.map(\.position))
            for i in lista.indices where nuevas[i] != lista[i].position {
                mutateProject(lista[i].id) { $0.position = nuevas[i] }
                lista[i].position = nuevas[i]
            }
        }

        let nueva: Double
        if let other, let idx = lista.firstIndex(where: { $0.id == other.id }) {
            let anterior = idx > 0 ? lista[idx - 1].position : lista[idx].position - 2
            nueva = (anterior + lista[idx].position) / 2
        } else {
            nueva = (lista.map(\.position).max() ?? 0) + 1
        }
        mutateProject(project.id) { $0.position = nueva }
        projects.sort(by: Project.byPosition)
    }

    /// Renumera áreas y proyectos por nombre.
    ///
    /// Aquí sí se reescriben archivos, y está bien: es una acción que se pide a
    /// mano y de una vez, no algo que ocurra en cada arrastre. Los que ya estén
    /// en su sitio no se tocan, así que ordenar dos veces seguidas no escribe
    /// nada la segunda.
    ///
    /// Los proyectos se ordenan **dentro de su grupo** —los sueltos primero y
    /// luego los de cada área—, porque así es como se leen en la barra lateral.
    /// La numeración sigue siendo única entre todos: si se repitiera entre
    /// grupos, el arranque la tomaría por un empate y renumeraría de nuevo.
    public func sortAlphabetically() {
        for (i, area) in areas.sorted(by: Area.byName).enumerated() {
            let nueva = Double(i + 1)
            guard area.position != nueva else { continue }
            mutateArea(area.id) { $0.position = nueva }
        }
        areas.sort(by: Area.byPosition)

        let grupos: [UUID?] = [nil] + areas.map { Optional($0.id) }
        var n = 0
        for grupo in grupos {
            for project in projects(in: grupo).sorted(by: Project.byName) {
                n += 1
                let nueva = Double(n)
                guard project.position != nueva else { continue }
                mutateProject(project.id) { $0.position = nueva }
            }
        }
        projects.sort(by: Project.byPosition)
    }

    /// Crea las tareas de un calendario pegado, ya revisadas.
    ///
    /// Una por propuesta, con su día, su hora y su duración, en el proyecto que
    /// se eligió para su apartado —o en la bandeja si ninguno—. La hora lleva el
    /// margen de aviso por defecto, como cualquier hora puesta a mano.
    @discardableResult
    public func crear(_ propuestas: [Calendario.Propuesta], prefijo: String = "",
                      proyecto: (Calendario.Propuesta) -> UUID?,
                      margen: Int = 0) -> [Item] {
        propuestas.map { p in
            let destino = proyecto(p)
            let titulo = prefijo.isEmpty ? p.titulo : prefijo + p.titulo
            var item = addItem(title: titulo, in: destino.map(Perspective.project) ?? .inbox)
            schedule(item, to: p.dia)
            if let minuto = p.minuto { setTime(item, to: minuto, margenInicial: margen) }
            if let duracion = p.duracion { setEstimate(item, to: duracion) }
            item = items.first { $0.id == item.id } ?? item
            return item
        }
    }

    /// Ordena las tareas pendientes de un proyecto por fecha, una vez.
    ///
    /// Una vez y no para siempre: el orden de un proyecto es el que tú
    /// decides, y después de esto se sigue arrastrando como siempre. Primero
    /// lo que tiene día, por día y dentro del día por hora; detrás lo que no
    /// tiene, en el orden en que estaba. Se reparten **los mismos huecos** de
    /// posición que ya ocupaban, así que las demás listas no se mueven, y solo
    /// se escribe lo que cambia de sitio.
    public func ordenarPorFecha(_ project: Project, calendar: Calendar = .current) {
        let lista = items(for: .project(project.id))
        guard lista.count > 1 else { return }
        let huecos = Store.desempatadas(lista.map(\.position).sorted())
        let ordenadas = lista.enumerated().sorted { a, b in
            func clave(_ i: Item) -> (Date, Int)? {
                (i.when ?? i.deadline).map { (calendar.startOfDay(for: $0), i.timeOfDay ?? Int.max) }
            }
            switch (clave(a.element), clave(b.element)) {
            case let (x?, y?):
                if x.0 != y.0 { return x.0 < y.0 }
                if x.1 != y.1 { return x.1 < y.1 }
                return a.offset < b.offset
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.offset < b.offset
            }
        }.map(\.element)
        for (i, item) in ordenadas.enumerated() where item.position != huecos[i] {
            mutateItem(item.id) { $0.position = huecos[i] }
        }
    }

    public func rename(_ project: Project, to name: String) {
        mutateProject(project.id) { $0.name = name }
    }

    /// Cambia el emoji del proyecto. Cadena vacía = quitarlo.
    public func setIcon(_ project: Project, to icon: String) {
        mutateProject(project.id) { $0.icon = icon }
    }

    // MARK: - Adjuntos

    /// Dónde está el fichero de un adjunto.
    public func url(de adjunto: Adjunto) -> URL {
        adjuntosDir
            .appendingPathComponent(adjunto.id.uuidString, isDirectory: true)
            .appendingPathComponent(adjunto.nombre)
    }

    /// Copia un fichero dentro de la carpeta y lo cuelga de la tarea.
    ///
    /// Se copia **antes** de apuntarlo en la tarea: si la copia falla, la tarea
    /// no queda señalando un fichero que no existe. Al revés, lo peor que pasa
    /// es una carpeta suelta, y esa la recoge la limpieza.
    ///
    /// En modo memoria solo se apunta: la maqueta no tiene disco.
    @discardableResult
    public func adjuntar(_ origen: URL, a item: Item) throws -> Adjunto {
        let fm = FileManager.default
        let tamano = (try? origen.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            .flatMap { $0 }.map(Int64.init) ?? 0
        let adjunto = Adjunto(nombre: Adjunto.nombreSeguro(origen.lastPathComponent),
                              tamano: tamano, anadido: Store.stamped())
        if !inMemory {
            let destino = url(de: adjunto)
            try fm.createDirectory(at: destino.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            try fm.copyItem(at: origen, to: destino)
        }
        mutateItem(item.id) { $0.adjuntos.append(adjunto) }
        return adjunto
    }

    /// Lo descuelga de la tarea. El fichero **no se borra aquí**: el otro
    /// aparato puede tener una copia de la tarea que aún lo nombra, y si gana
    /// su versión el adjunto tiene que seguir estando. Se va con la limpieza,
    /// cuando nadie lo nombre y haya pasado el plazo.
    public func quitarAdjunto(_ adjunto: Adjunto, de item: Item) {
        mutateItem(item.id) { $0.adjuntos.removeAll { $0.id == adjunto.id } }
    }

    /// Borra los ficheros que ya no tienen por qué estar.
    ///
    /// Dos casos, y en ninguno se escribe una tarea —abrir no escribe nada—:
    ///
    /// - **Caducados**: su tarea se hizo hace siete días, o su lápida ya no se
    ///   puede recuperar. Sale de los datos, así que los dos aparatos borran lo
    ///   mismo por su cuenta.
    /// - **Sueltos**: ninguna tarea los nombra. Se esperan siete días desde que
    ///   llegaron, porque iCloud puede traer el fichero antes que la tarea que
    ///   lo nombra, y borrarlo en ese hueco sería perderlo.
    ///
    /// Devuelve cuántos borró.
    @discardableResult
    func purgarAdjuntos(ahora: Date = .now) -> Int {
        guard !inMemory else { return 0 }
        let fm = FileManager.default
        guard let carpetas = try? fm.contentsOfDirectory(
                at: adjuntosDir, includingPropertiesForKeys: [.creationDateKey]) else { return 0 }
        // Quién nombra a quién, mirando también la papelera: una tarea borrada
        // se puede recuperar, y con ella sus ficheros.
        var duenos: [UUID: Item] = [:]
        for item in items + borradas {
            for adjunto in item.adjuntos { duenos[adjunto.id] = item }
        }
        var borrados = 0
        for carpeta in carpetas {
            guard let id = UUID(uuidString: carpeta.lastPathComponent) else { continue }
            let sobra: Bool
            if let dueno = duenos[id] {
                sobra = dueno.adjuntosCaducados(ahora: ahora)
            } else {
                let llego = (try? carpeta.resourceValues(forKeys: [.creationDateKey]))?
                    .creationDate ?? ahora
                sobra = ahora.timeIntervalSince(llego) >= Item.vidaDeLosAdjuntos
            }
            if sobra, (try? fm.removeItem(at: carpeta)) != nil { borrados += 1 }
        }
        return borrados
    }

    // MARK: - Listas de comprobación

    /// Añade un paso al final de la lista de la tarea.
    @discardableResult
    public func addStep(to item: Item, title: String) -> ChecklistStep? {
        let limpio = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return nil }
        let paso = ChecklistStep(title: limpio)
        mutateItem(item.id) { $0.checklist.append(paso) }
        return paso
    }

    public func toggleStep(_ item: Item, _ stepID: UUID) {
        mutateItem(item.id) {
            guard let i = $0.checklist.firstIndex(where: { $0.id == stepID }) else { return }
            $0.checklist[i].isCompleted.toggle()
        }
    }

    /// Cambia el texto de un paso. Dejarlo en blanco lo borra: un paso sin texto
    /// no dice nada y solo estorba.
    public func renameStep(_ item: Item, _ stepID: UUID, to title: String) {
        let limpio = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if limpio.isEmpty { deleteStep(item, stepID); return }
        mutateItem(item.id) {
            guard let i = $0.checklist.firstIndex(where: { $0.id == stepID }) else { return }
            $0.checklist[i].title = limpio
        }
    }

    public func deleteStep(_ item: Item, _ stepID: UUID) {
        mutateItem(item.id) { $0.checklist.removeAll { $0.id == stepID } }
    }

    // MARK: - Etiquetas

    /// Pone una etiqueta. Sin repetir y sin distinguir mayúsculas: «Casa» y
    /// «casa» son la misma, y dos veces la misma no dice nada dos veces.
    public func addTag(_ item: Item, _ name: String) {
        let limpio = Store.normalize(tag: name)
        guard !limpio.isEmpty else { return }
        mutateItem(item.id) {
            guard !$0.hasTag(limpio) else { return }
            $0.tags.append(limpio)
        }
    }

    public func removeTag(_ item: Item, _ name: String) {
        mutateItem(item.id) {
            $0.tags.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        }
    }

    /// Cambia el nombre de una etiqueta en todas las tareas que la lleven.
    ///
    /// Es el precio de que una etiqueta sea solo su nombre: renombrar toca cada
    /// tarea. A cambio no hay entidad que mantener viva ni etiquetas huérfanas.
    public func renameTag(_ old: String, to new: String) {
        let limpio = Store.normalize(tag: new)
        guard !limpio.isEmpty else { return }
        for item in items where item.hasTag(old) {
            mutateItem(item.id) {
                $0.tags = $0.tags.map {
                    $0.caseInsensitiveCompare(old) == .orderedSame ? limpio : $0
                }
                // Si ya llevaba la de destino, renombrar la dejaría dos veces.
                var vistas = Set<String>()
                $0.tags = $0.tags.filter { vistas.insert($0.lowercased()).inserted }
            }
        }
    }

    public func deleteTag(_ name: String) {
        for item in items where item.hasTag(name) { removeTag(item, name) }
    }

    /// Una etiqueta es una palabra: sin espacios sobrantes ni saltos de línea.
    static func normalize(tag: String) -> String {
        tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// Mete el proyecto en un área, o lo saca de todas si es `nil`.
    public func move(_ project: Project, toArea areaID: UUID?) {
        mutateProject(project.id) { $0.areaID = areaID }
    }

    @discardableResult
    public func addArea(name: String) -> Area {
        var area = Area(name: name.isEmpty
                        ? String(localized: "Nueva área", comment: "Nombre de un área recién creada sin nombre")
                        : name)
        var created = Store.stamped(area.createdAt)
        if let last = areas.map(\.createdAt).max(),
           created < last.addingTimeInterval(0.001) {
            created = Store.stamped(last.addingTimeInterval(0.001))
        }
        area.createdAt = created
        area.updatedAt = created
        area.position = (areas.map(\.position).max() ?? 0) + 1
        areas.append(area)
        persist(area)
        return area
    }

    public func rename(_ area: Area, to name: String) {
        mutateArea(area.id) { $0.name = name }
    }

    public func setIcon(_ area: Area, to icon: String) {
        mutateArea(area.id) { $0.icon = icon }
    }

    /// Coloca `area` justo antes de `other`, o al final si `other` es `nil`.
    public func place(_ area: Area, before other: Area?) {
        var lista = areas.filter { $0.id != area.id }
        guard !lista.isEmpty else { return }
        if Set(lista.map(\.position)).count != lista.count {
            let nuevas = Store.desempatadas(lista.map(\.position))
            for i in lista.indices where nuevas[i] != lista[i].position {
                mutateArea(lista[i].id) { $0.position = nuevas[i] }
                lista[i].position = nuevas[i]
            }
        }

        let nueva: Double
        if let other, let idx = lista.firstIndex(where: { $0.id == other.id }) {
            let anterior = idx > 0 ? lista[idx - 1].position : lista[idx].position - 2
            nueva = (anterior + lista[idx].position) / 2
        } else {
            nueva = (lista.map(\.position).max() ?? 0) + 1
        }
        mutateArea(area.id) { $0.position = nueva }
        areas.sort(by: Area.byPosition)
    }

    /// Borra el área y saca sus proyectos de ella.
    ///
    /// Los proyectos **no** se borran: un área es una forma de agrupar, no un
    /// contenedor del que las cosas dependan para existir. Borrarla arrastrando
    /// consigo el trabajo de dentro sería una pérdida difícil de deshacer.
    public func delete(_ area: Area) {
        let sueltos = projects.filter { $0.areaID == area.id }.map(\.id)
        for id in sueltos { mutateProject(id) { $0.areaID = nil } }
        guard let idx = areas.firstIndex(where: { $0.id == area.id }) else { return }
        var buried = areas.remove(at: idx)
        buried.deletedAt = Store.sello(despuesDe: buried.updatedAt)
        buried.updatedAt = buried.deletedAt!
        buried.sueltos = sueltos
        areasBorradas.insert(buried, at: 0)
        pilaDeBorrados.append(.area(buried.id))
        persist(buried)
    }

    /// Borra el proyecto y devuelve sus tareas a la bandeja de entrada.
    public func delete(_ project: Project) {
        let sueltas = items.filter { $0.projectID == project.id }.map(\.id)
        for id in sueltas { mutateItem(id) { $0.projectID = nil } }
        guard let idx = projects.firstIndex(where: { $0.id == project.id }) else { return }
        var buried = projects.remove(at: idx)
        buried.deletedAt = Store.sello(despuesDe: buried.updatedAt)
        buried.updatedAt = buried.deletedAt!
        buried.sueltos = sueltas
        proyectosBorrados.insert(buried, at: 0)
        pilaDeBorrados.append(.proyecto(buried.id))
        persist(buried)
    }

    // MARK: - La papelera

    /// Devuelve una tarea a donde estaba.
    ///
    /// Si su proyecto desapareció mientras ella esperaba, vuelve a la bandeja:
    /// una tarea con un `projectID` que no existe no sale en ninguna lista, y un
    /// «recuperado» que la deja invisible es peor que no recuperarla.
    ///
    /// Y si era una repetitiva, vuelve con toda su serie: se fue junta, y
    /// devolver una sola vuelta dejaría la rutina a medias.
    @discardableResult
    public func restaurar(_ id: UUID) -> Bool {
        guard borradas.contains(where: { $0.id == id }) else { return false }
        for vuelta in borradasDeLaSerie(de: id) { devolver(vuelta) }
        return true
    }

    /// Las vueltas borradas de la serie de una tarea. La cadena se sigue
    /// también por las vivas: las tachadas no se borran, y son las que unen la
    /// de hoy con la de mañana.
    private func borradasDeLaSerie(de id: UUID) -> Set<UUID> {
        let enLaPapelera = Set(borradas.map(\.id))
        return Store.serie(de: id, en: borradas + items).intersection(enLaPapelera)
    }

    private func devolver(_ id: UUID) {
        guard let idx = borradas.firstIndex(where: { $0.id == id }) else { return }
        var vuelta = borradas.remove(at: idx)
        vuelta.deletedAt = nil
        vuelta.updatedAt = Store.sello(despuesDe: vuelta.updatedAt)
        if let proyecto = vuelta.projectID,
           !projects.contains(where: { $0.id == proyecto }) {
            vuelta.projectID = nil
        }
        enterradas.remove(vuelta.id)
        items.append(vuelta)
        items.sort(by: Item.byCreation)
        persist(vuelta)
    }

    /// Devuelve un proyecto y le reengancha lo que soltó al borrarse.
    ///
    /// Solo lo que sigue suelto: si mientras tanto le diste otro sitio a una
    /// tarea, ese sitio gana. Fue una decisión tuya y posterior, y deshacer un
    /// borrado no puede deshacer también lo que hiciste después.
    @discardableResult
    public func restaurarProyecto(_ id: UUID) -> Bool {
        guard let idx = proyectosBorrados.firstIndex(where: { $0.id == id }) else { return false }
        var vuelto = proyectosBorrados.remove(at: idx)
        let recuperables = vuelto.sueltos
        vuelto.deletedAt = nil
        vuelto.updatedAt = Store.sello(despuesDe: vuelto.updatedAt)
        vuelto.sueltos = []
        if let area = vuelto.areaID, !areas.contains(where: { $0.id == area }) {
            vuelto.areaID = nil
        }
        projects.append(vuelto)
        projects.sort(by: Project.byPosition)
        persist(vuelto)
        for tarea in recuperables where items.contains(where: {
            $0.id == tarea && $0.projectID == nil
        }) {
            mutateItem(tarea) { $0.projectID = vuelto.id }
        }
        return true
    }

    /// Lo mismo un escalón más arriba: un área recupera sus proyectos.
    @discardableResult
    public func restaurarArea(_ id: UUID) -> Bool {
        guard let idx = areasBorradas.firstIndex(where: { $0.id == id }) else { return false }
        var vuelta = areasBorradas.remove(at: idx)
        let recuperables = vuelta.sueltos
        vuelta.deletedAt = nil
        vuelta.updatedAt = Store.sello(despuesDe: vuelta.updatedAt)
        vuelta.sueltos = []
        areas.append(vuelta)
        areas.sort(by: Area.byPosition)
        persist(vuelta)
        for proyecto in recuperables where projects.contains(where: {
            $0.id == proyecto && $0.areaID == nil
        }) {
            mutateProject(proyecto) { $0.areaID = vuelta.id }
        }
        return true
    }

    /// Devuelve lo último que se borró, sea tarea, proyecto o área.
    ///
    /// Es lo que hay detrás de `⌘Z`: el error que se deshace es casi siempre el
    /// que acabas de cometer, y para ese caso abrir una lista y buscar la fila es
    /// más camino del que hace falta. Devuelve el nombre de lo devuelto, para
    /// poder decirlo.
    ///
    /// El orden sale de una pila y **no de la fecha de borrado**: las fechas se
    /// redondean al milisegundo, así que dos borrados seguidos empatan y el
    /// desempate lo decidiría el orden en que se miraran las listas. Una pila
    /// sabe cuál fue el último porque estaba delante cuando pasó.
    @discardableResult
    public func deshacerUltimoBorrado() -> String? {
        // Se descartan los que ya no están: pueden haberse devuelto a mano desde
        // la papelera, o haberse ido en un vaciado.
        while let ultimo = pilaDeBorrados.popLast() {
            switch ultimo {
            case .tarea(let id):
                guard let t = borradas.first(where: { $0.id == id }) else { continue }
                let nombre = t.title.isEmpty ? String(localized: "Sin título", comment: "Tarea que no tiene nombre") : t.title
                if restaurar(id) { return nombre }
            case .serie(let ids):
                guard let t = borradas.first(where: { ids.contains($0.id) }) else { continue }
                let nombre = t.title.isEmpty ? String(localized: "Sin título", comment: "Tarea que no tiene nombre") : t.title
                if restaurar(t.id) { return nombre }
            case .proyecto(let id):
                guard let p = proyectosBorrados.first(where: { $0.id == id }) else { continue }
                let nombre = p.name.isEmpty ? String(localized: "Sin título", comment: "Proyecto que no tiene nombre") : p.name
                if restaurarProyecto(id) { return nombre }
            case .area(let id):
                guard let a = areasBorradas.first(where: { $0.id == id }) else { continue }
                let nombre = a.name.isEmpty ? String(localized: "Sin título", comment: "Área que no tiene nombre") : a.name
                if restaurarArea(id) { return nombre }
            case let .salto(id, dia, ancla, pasos, aDia):
                // Solo si sigue donde saltó y sin hacer: si después la moviste
                // o la tachaste, devolverla al día de antes desharía eso otro.
                guard let t = items.first(where: { $0.id == id }), !t.isCompleted,
                      t.when.map({ Calendar.current.isDate($0, inSameDayAs: aDia) }) == true
                else { continue }
                mutateItem(id) {
                    $0.when = dia
                    $0.recurrenceAnchor = ancla
                    $0.checklist = pasos
                }
                return t.title.isEmpty ? String(localized: "Sin título", comment: "Tarea que no tiene nombre") : t.title
            }
        }
        return nil
    }

    /// Si hay algo que deshacer, para poder apagar el comando del menú en vez de
    /// ofrecer un `⌘Z` que no hace nada.
    public var hayAlgoQueDeshacer: Bool { !pilaDeBorrados.isEmpty }

    /// Vacía la papelera: lo de dentro deja de poder recuperarse.
    ///
    /// **Caduca las lápidas en vez de borrar sus archivos.** Borrarlos era lo
    /// obvio y no funcionaba: el puente con el otro aparato no borra nunca —le
    /// copia a cada lado lo que le falta— así que el archivo volvía en el
    /// siguiente cruce y la papelera se rellenaba sola. Desde fuera parecía que
    /// el botón no hacía nada.
    ///
    /// Caducarla sí viaja, porque es un cambio del archivo y entre dos versiones
    /// gana la más reciente. El otro aparato la recibe ya caducada, tampoco la
    /// enseña, y la limpieza de siempre se lleva los archivos en los dos lados.
    public func vaciarPapelera() {
        let caducidad = Retention.caducar()
        // Estrictamente posterior a lo que tenía, no «ahora»: las fechas se
        // redondean al milisegundo, así que borrar y vaciar seguidos dan el
        // mismo sello y el puente no vería ganar a la caducidad. Con minutos de
        // por medio da igual; con dos clics seguidos, no.
        func sello(_ tenia: Date) -> Date {
            max(Store.stamped(), Store.stamped(tenia.addingTimeInterval(0.001)))
        }
        // Se escriben a pelo y no con `mutateItem`: una lápida ya no está en
        // `items` —`delete` la saca— así que el mutador no encontraría nada.
        for var item in borradas {
            item.deletedAt = caducidad
            item.updatedAt = sello(item.updatedAt)
            persist(item)
        }
        for var proyecto in proyectosBorrados {
            proyecto.deletedAt = caducidad
            proyecto.updatedAt = sello(proyecto.updatedAt)
            persist(proyecto)
        }
        for var area in areasBorradas {
            area.deletedAt = caducidad
            area.updatedAt = sello(area.updatedAt)
            persist(area)
        }
        borradas = []
        proyectosBorrados = []
        areasBorradas = []
        pilaDeBorrados = []
    }
}


// MARK: - Maqueta

extension Store {
    /// Datos de muestra en memoria para revisar el diseño (`--demo`).
    public static func demo() -> Store {
        let store = Store(inMemory: true)
        let project = store.addProject(name: String(localized: "Rediseño de la web", comment: "Tarea de ejemplo de la maqueta"))
        store.setIcon(project, to: "🎨")
        store.addItem(title: String(localized: "Llamar al fontanero", comment: "Tarea de ejemplo de la maqueta"), in: .today)
        var budget = store.addItem(title: String(localized: "Revisar el presupuesto del trimestre", comment: "Tarea de ejemplo de la maqueta"), in: .today)
        budget.notes = String(localized: "Comparar con las cifras de junio antes de enviarlo.", comment: "Tarea de ejemplo de la maqueta")
        store.update(budget)
        store.addItem(title: String(localized: "Definir la paleta de color", comment: "Tarea de ejemplo de la maqueta"), in: .project(project.id))
        store.schedule(store.items.last!, to: .now)
        // Sin fecha: solo se ve en el proyecto y en Cualquier momento.
        store.addItem(title: String(localized: "Escribir los textos de la portada", comment: "Tarea de ejemplo de la maqueta"), in: .project(project.id))
        store.addItem(title: String(localized: "Comprar entradas del concierto", comment: "Tarea de ejemplo de la maqueta"), in: .inbox)
        // Una arrastrada de días atrás, para ver cómo lo dice.
        let atrasada = store.addItem(title: String(localized: "Devolver el paquete", comment: "Tarea de ejemplo de la maqueta"), in: .inbox)
        store.schedule(atrasada,
                       to: Calendar.current.date(byAdding: .day, value: -3, to: .now))
        // Una lista de comprobación y unas etiquetas, para que se vean.
        for paso in [String(localized: "Cerrar junio", comment: "Tarea de ejemplo de la maqueta"), String(localized: "Pedir facturas", comment: "Tarea de ejemplo de la maqueta"), String(localized: "Enviar a gestoría", comment: "Tarea de ejemplo de la maqueta")] {
            store.addStep(to: budget, title: paso)
        }
        store.toggleStep(budget, store.items.first { $0.id == budget.id }!.checklist[0].id)
        store.addTag(budget, String(localized: "trabajo", comment: "Etiqueta de ejemplo de la maqueta"))
        store.addTag(store.items.first { $0.title == String(localized: "Llamar al fontanero", comment: "Tarea de ejemplo de la maqueta") }!, String(localized: "casa", comment: "Etiqueta de ejemplo de la maqueta"))
        store.addTag(store.items.first { $0.title == String(localized: "Llamar al fontanero", comment: "Tarea de ejemplo de la maqueta") }!, String(localized: "recados", comment: "Etiqueta de ejemplo de la maqueta"))
        store.addTag(store.items.first { $0.title == String(localized: "Comprar entradas del concierto", comment: "Tarea de ejemplo de la maqueta") }!, String(localized: "ocio", comment: "Etiqueta de ejemplo de la maqueta"))
        // Dos días distintos, para que se vea el agrupado de Próximamente.
        let calendar = Calendar.current
        let dentist = store.addItem(title: String(localized: "Cita con el dentista", comment: "Tarea de ejemplo de la maqueta"), in: .upcoming)
        store.schedule(dentist, to: calendar.date(byAdding: .day, value: 1, to: .now))
        let taxes = store.addItem(title: String(localized: "Presentar el trimestre", comment: "Tarea de ejemplo de la maqueta"), in: .upcoming)
        store.schedule(taxes, to: calendar.date(byAdding: .day, value: 4, to: .now))
        let flights = store.addItem(title: String(localized: "Buscar vuelos de septiembre", comment: "Tarea de ejemplo de la maqueta"), in: .upcoming)
        store.schedule(flights, to: calendar.date(byAdding: .day, value: 4, to: .now))
        // Unas cuantas más, repartidas por la semana y con hora: Próximamente
        // con tres filas parecía una lista vacía.
        for (titulo, dias, minuto) in [(String(localized: "Reunión con el equipo", comment: "Tarea de ejemplo de la maqueta"), 1, 10 * 60),
                                       (String(localized: "Recoger el traje", comment: "Tarea de ejemplo de la maqueta"), 2, 18 * 60 + 30),
                                       (String(localized: "Cena con Marta", comment: "Tarea de ejemplo de la maqueta"), 2, 21 * 60),
                                       (String(localized: "Revisión del coche", comment: "Tarea de ejemplo de la maqueta"), 3, 9 * 60),
                                       (String(localized: "Clase de guitarra", comment: "Tarea de ejemplo de la maqueta"), 5, 19 * 60),
                                       (String(localized: "Comprar el regalo de Lucía", comment: "Tarea de ejemplo de la maqueta"), 6, nil)] {
            let t = store.addItem(title: titulo, in: .upcoming)
            store.schedule(t, to: calendar.date(byAdding: .day, value: dias, to: .now))
            if let minuto { store.setTime(store.items.first { $0.id == t.id }!, to: minuto) }
        }
        // Una repetitiva con principio y fin.
        let riego = store.addItem(title: String(localized: "Regar las plantas", comment: "Tarea de ejemplo de la maqueta"), in: .today)
        store.setTime(riego, to: 8 * 60 + 30)
        store.setWarnBefore(riego, to: 10)
        store.setRecurrence(riego, to: .semanal)
        store.setRecurrenceEnd(store.items.last!,
                               to: calendar.date(byAdding: .day, value: 60, to: .now))
        // Fechas límite en sus tres estados: vencida, hoy y futura.
        let vencida = store.addItem(title: String(localized: "Renovar el pasaporte", comment: "Tarea de ejemplo de la maqueta"), in: .today)
        store.setDeadline(vencida, to: calendar.date(byAdding: .day, value: -2, to: .now))
        let hoyLimite = store.addItem(title: String(localized: "Enviar la factura de agosto", comment: "Tarea de ejemplo de la maqueta"), in: .today)
        store.setDeadline(hoyLimite, to: .now)
        let futura = store.addItem(title: String(localized: "Preparar la declaración", comment: "Tarea de ejemplo de la maqueta"), in: .inbox)
        store.setDeadline(futura, to: calendar.date(byAdding: .day, value: 12, to: .now))
        // Tres proyectos, y no uno: el orden de la barra lateral solo se ve
        // cuando hay varios. Dos de ellos dentro de un área.
        let mudanza = store.addProject(name: String(localized: "Mudanza", comment: "Tarea de ejemplo de la maqueta"))
        store.setIcon(mudanza, to: "📦")
        let bici = store.addProject(name: String(localized: "Bicicleta", comment: "Tarea de ejemplo de la maqueta"))
        store.setIcon(bici, to: "💪")
        store.addItem(title: String(localized: "Pedir cajas", comment: "Tarea de ejemplo de la maqueta"), in: .project(mudanza.id))
        // Tres de un mismo proyecto en Hoy, para ver el agrupado y el filete a
        // medio entintar. Una ya hecha: el contador tiene que seguir contándola
        // o el denominador encogería y la raya no avanzaría nunca.
        for (titulo, minutos) in [(String(localized: "Pedir presupuesto de furgoneta", comment: "Tarea de ejemplo de la maqueta"), 30),
                                  (String(localized: "Cambiar la dirección en el banco", comment: "Tarea de ejemplo de la maqueta"), 25),
                                  (String(localized: "Recoger las llaves", comment: "Tarea de ejemplo de la maqueta"), 20)] {
            let t = store.addItem(title: titulo, in: .project(mudanza.id))
            store.schedule(t, to: .now)
            store.setEstimate(store.items.first { $0.id == t.id }!, to: minutos)
        }
        store.toggleComplete(store.items.first { $0.title == String(localized: "Pedir presupuesto de furgoneta", comment: "Tarea de ejemplo de la maqueta") }!)
        store.addItem(title: String(localized: "Cambiar la cadena", comment: "Tarea de ejemplo de la maqueta"), in: .project(bici.id))
        let casa = store.addArea(name: String(localized: "Casa", comment: "Tarea de ejemplo de la maqueta"))
        store.setIcon(casa, to: "🏠")
        store.move(mudanza, toArea: casa.id)
        store.move(bici, toArea: casa.id)
        // Una con la hora encima, para ver la cuenta atrás de la barra de
        // menús, y una aplazada, para ver que se dice.
        let recogida = store.addItem(title: String(localized: "Recoger a los niños", comment: "Tarea de ejemplo de la maqueta"), in: .today)
        store.setTime(recogida, to: Calendar.current.component(.hour, from: .now) * 60
                                 + Calendar.current.component(.minute, from: .now) + 25)
        // Con la hora ya pasada, que es cuando se aplaza de verdad: sonó, no era
        // momento, y vuelve luego.
        let llamada = store.addItem(title: String(localized: "Llamar a la aseguradora", comment: "Tarea de ejemplo de la maqueta"), in: .today)
        let haceUnaHora = Calendar.current.component(.hour, from: .now) * 60
            + Calendar.current.component(.minute, from: .now) - 60
        store.setTime(llamada, to: max(0, haceUnaHora))
        store.snooze(llamada, minutes: 12)
        // Estimaciones en unas cuantas, para que la cabecera sume algo.
        for (titulo, minutos) in [(String(localized: "Llamar al fontanero", comment: "Tarea de ejemplo de la maqueta"), 15),
                                  (String(localized: "Revisar el presupuesto del trimestre", comment: "Tarea de ejemplo de la maqueta"), 90),
                                  (String(localized: "Recoger a los niños", comment: "Tarea de ejemplo de la maqueta"), 45),
                                  (String(localized: "Renovar el pasaporte", comment: "Tarea de ejemplo de la maqueta"), 60)] {
            if let t = store.items.first(where: { $0.title == titulo }) {
                store.setEstimate(t, to: minutos)
            }
        }
        // Y una apuntada hace mes y medio y todavía sin fecha, para ver la marca
        // de lo que se queda quieto.
        var bajo = store.addItem(title: String(localized: "Aprender a tocar el bajo", comment: "Tarea de ejemplo de la maqueta"), in: .someday)
        bajo.createdAt = calendar.date(byAdding: .day, value: -45, to: .now) ?? bajo.createdAt
        store.update(bajo)
        store.addItem(title: String(localized: "Rehacer la estantería del salón", comment: "Tarea de ejemplo de la maqueta"), in: .someday)
        let done = store.addItem(title: String(localized: "Reservar mesa para el viernes", comment: "Tarea de ejemplo de la maqueta"), in: .inbox)
        store.toggleComplete(done)
        // Algo en la papelera, para poder mirarla: una tarea y un proyecto con
        // tareas dentro, que es el caso que hay que ver —al devolverlo tiene que
        // decir con cuántas vuelve.
        let borrada = store.addItem(title: String(localized: "Mirar lo del seguro", comment: "Tarea de ejemplo de la maqueta"), in: .inbox)
        store.delete(borrada)
        let cursillo = store.addProject(name: String(localized: "Cursillo de cerámica", comment: "Tarea de ejemplo de la maqueta"))
        store.setIcon(cursillo, to: "🏺")
        store.addItem(title: String(localized: "Buscar horarios", comment: "Tarea de ejemplo de la maqueta"), in: .project(cursillo.id))
        store.addItem(title: String(localized: "Preguntar el precio", comment: "Tarea de ejemplo de la maqueta"), in: .project(cursillo.id))
        store.delete(cursillo)
        return store
    }
}

// MARK: - Copias de seguridad

extension Store {
    public var carpetaDeCopias: URL { Copias.carpeta(en: root) }
    public var copiasGuardadas: [URL] { Copias.guardadas(en: root) }
    public var copias: [Copias.Guardada] { Copias.resumenes(en: root) }

    /// Todo lo que hay en la carpeta, tal como está en el disco: lo vivo y lo
    /// de la papelera. Del disco y no de memoria, porque la memoria no guarda
    /// las lápidas caducadas y la copia tiene que ser completa.
    public func instantanea(ahora: Date = .now) -> Copia { foto(ahora: ahora).copia }

    /// La foto y cuántos archivos se quedaron fuera por estar en iCloud sin
    /// bajar. Esos no se leen —sería esperar a la descarga—, así que la foto
    /// puede salir incompleta, y quien la use tiene que saberlo.
    private func foto(ahora: Date) -> (copia: Copia, faltan: Int) {
        var faltan = 0
        func todos<T: Decodable>(_ dir: URL, _: T.Type) -> [T] {
            let archivos = (try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.ubiquitousItemDownloadingStatusKey])) ?? []
            return archivos.filter { Puente.esDeDatos($0.lastPathComponent) }.compactMap {
                guard Copias.bajada($0) else { faltan += 1; return nil }
                return (try? Data(contentsOf: $0)).flatMap { try? decoder.decode(T.self, from: $0) }
            }
        }
        let copia = Copia(hecha: Store.stamped(ahora),
                     items: todos(itemsDir, Item.self).sorted { $0.id.uuidString < $1.id.uuidString },
                     projects: todos(projectsDir, Project.self).sorted { $0.id.uuidString < $1.id.uuidString },
                     areas: todos(areasDir, Area.self).sorted { $0.id.uuidString < $1.id.uuidString })
        return (copia, faltan)
    }

    /// La copia del día, si todavía no está hecha. Devuelve dónde la dejó.
    ///
    /// Se pide al abrir la app y al cambiar de día, y solo escribe la primera
    /// vez: es la foto de cómo empezó el día, no de cómo acabó. Una carpeta sin
    /// ninguna tarea no se copia, porque una copia vacía podría acabar
    /// desplazando a las buenas al podar.
    @discardableResult
    public func copiaDelDia(ahora: Date = .now, calendar: Calendar = .current) -> URL? {
        guard !inMemory else { return nil }
        let destino = carpetaDeCopias.appendingPathComponent(
            Copias.nombre(para: ahora, calendar: calendar))
        guard !FileManager.default.fileExists(atPath: destino.path) else { return nil }
        // Incompleta no: al restaurarla, lo que faltara iría a la papelera.
        // Mejor ninguna hoy que una que miente; se intenta en la próxima.
        let (copia, faltan) = foto(ahora: ahora)
        guard faltan == 0, !copia.items.isEmpty else { return nil }
        guard (try? Copias.escribir(copia, en: destino)) != nil else { return nil }
        Copias.podar(en: root, ahora: ahora, calendar: calendar)
        return destino
    }

    /// Una copia de todo para llevársela fuera de la app: a Archivos, a otra
    /// nube, a un disco. Es lo que tiene quien no usa iCloud para no perder
    /// nada, y vale igual para pasar las tareas a otro aparato.
    ///
    /// Entera o ninguna, como la del día: una copia a la que le faltan tareas
    /// por bajar de iCloud se tomaría por completa. Los adjuntos no van dentro,
    /// como en las copias diarias: un vídeo inflaría cada una.
    public func exportar(ahora: Date = .now) throws -> (datos: Data, nombre: String) {
        let (copia, faltan) = foto(ahora: ahora)
        guard faltan == 0 else { throw Mudanza.Fallo.sinBajar(["\(faltan) archivos"]) }
        return (try Copias.datos(copia), Copias.nombre(para: ahora))
    }

    /// La copia de antes del primer cruce con el contenedor de iCloud.
    ///
    /// Entera o ninguna: si falta algo por bajar, falla, y quien la pide no
    /// cruza. En el teléfono los datos son locales y no pasa, pero si pasara,
    /// una copia incompleta sería creer que hay red cuando no la hay.
    public func copiaAntesDeLaMudanza(ahora: Date = .now) throws -> URL {
        let (copia, faltan) = foto(ahora: ahora)
        guard faltan == 0 else { throw Mudanza.Fallo.sinBajar(["\(faltan) archivos"]) }
        let destino = carpetaDeCopias.appendingPathComponent(Copias.nombreAntesDeLaMudanza(ahora))
        try Copias.escribir(copia, en: destino)
        return destino
    }

    /// Deja todo como estaba en la copia.
    ///
    /// Primero guarda una copia de ahora, para que restaurar se pueda deshacer
    /// restaurando esa. Luego escribe cada tarea, proyecto y área **con fecha
    /// nueva**: la sincronización se queda con la versión más reciente, y si
    /// se escribieran con su fecha de entonces perderían contra las de ahora y
    /// el otro aparato no se enteraría. Lo que no está en la copia —lo creado
    /// después— va a la papelera, no desaparece. Lo que ya estaba igual no se
    /// toca.
    ///
    /// Devuelve la copia de antes de restaurar.
    @discardableResult
    public func restaurar(_ copia: Copia, ahora: Date = .now,
                          calendar: Calendar = .current) -> URL? {
        guard !inMemory else { return nil }
        let antes = instantanea(ahora: ahora)
        let respaldo = carpetaDeCopias.appendingPathComponent(
            Copias.nombreAntesDeRestaurar(ahora, calendar: calendar))
        guard (try? Copias.escribir(antes, en: respaldo)) != nil else { return nil }

        func sello(despuesDe previa: Date?) -> Date {
            let nuevo = Store.stamped(ahora)
            guard let previa else { return nuevo }
            return max(nuevo, Store.stamped(previa.addingTimeInterval(0.001)))
        }

        let items = Dictionary(antes.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for var suya in copia.items {
            let actual = items[suya.id]
            if var igual = actual { igual.updatedAt = suya.updatedAt; if igual == suya { continue } }
            suya.updatedAt = sello(despuesDe: actual?.updatedAt)
            persist(suya)
        }
        let enLaCopia = Set(copia.items.map(\.id))
        for var sobra in antes.items where !enLaCopia.contains(sobra.id) && sobra.deletedAt == nil {
            sobra.updatedAt = sello(despuesDe: sobra.updatedAt)
            sobra.deletedAt = sobra.updatedAt
            persist(sobra)
        }

        let proyectos = Dictionary(antes.projects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for var suyo in copia.projects {
            let actual = proyectos[suyo.id]
            if var igual = actual { igual.updatedAt = suyo.updatedAt; if igual == suyo { continue } }
            suyo.updatedAt = sello(despuesDe: actual?.updatedAt)
            persist(suyo)
        }
        let proyectosDeLaCopia = Set(copia.projects.map(\.id))
        for var sobra in antes.projects where !proyectosDeLaCopia.contains(sobra.id) && sobra.deletedAt == nil {
            sobra.updatedAt = sello(despuesDe: sobra.updatedAt)
            sobra.deletedAt = sobra.updatedAt
            persist(sobra)
        }

        let areas = Dictionary(antes.areas.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for var suya in copia.areas {
            let actual = areas[suya.id]
            if var igual = actual { igual.updatedAt = suya.updatedAt; if igual == suya { continue } }
            suya.updatedAt = sello(despuesDe: actual?.updatedAt)
            persist(suya)
        }
        let areasDeLaCopia = Set(copia.areas.map(\.id))
        for var sobra in antes.areas where !areasDeLaCopia.contains(sobra.id) && sobra.deletedAt == nil {
            sobra.updatedAt = sello(despuesDe: sobra.updatedAt)
            sobra.deletedAt = sobra.updatedAt
            persist(sobra)
        }

        Copias.podar(en: root, ahora: ahora, calendar: calendar)
        reload()
        return respaldo
    }
}
