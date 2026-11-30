import Foundation

/// El puente entre la carpeta del teléfono y la del Mac.
///
/// El Mac guarda sus tareas en una carpeta de iCloud Drive y las lee por ruta,
/// porque no está en sandbox. El teléfono no puede hacer eso: en iOS una app no
/// recorre rutas, y el contenedor de iCloud —la puerta buena— la cierra la
/// cuenta. Lo que sí puede es leer **una carpeta que le des tú** con el selector
/// de archivos del sistema, que devuelve un permiso con ámbito.
///
/// Y con esa carpeta a mano, la tentación es apuntar el almacén ahí. No se hace:
/// la carpeta puede no estar —sin red, con el permiso caducado, con el archivo
/// todavía en la nube— y entonces la app se quedaría sin datos en vez de
/// funcionar sola. Cada lado guarda lo suyo y esto los cruza.
///
/// La regla es la del almacén y no una nueva: **gana la versión modificada más
/// recientemente**, archivo a archivo. Es lo que hace que dos aparatos tocando
/// tareas distintas no se pisen nunca, y lo que hace que una lápida borre en el
/// otro lado en vez de resucitar la tarea.
public enum Puente {
    /// Qué se movió en un cruce. Sirve para contarlo y para saber si hubo algo
    /// que hacer: dos cruces seguidos sin tocar nada deben dar cero.
    public struct Balance: Equatable, Sendable {
        /// Archivos que vinieron de la otra carpeta.
        public var traidas = 0
        /// Archivos que se llevaron a la otra carpeta.
        public var llevadas = 0
        /// Marcadores de iCloud encontrados: hay datos que aún no han bajado y
        /// que aparecerán en el siguiente cruce.
        public var pendientesDeBajar = 0
        /// Qué objetos vinieron, por clave. Lo usa la transición a CloudKit:
        /// lo que trae un aparato viejo por la carpeta hay que subirlo también.
        public var claveTraidas: [Ficha.Clave] = []

        public init() {}

        /// Los dos cruces de un mismo turno, contados como uno.
        public mutating func sumar(_ otro: Balance) {
            traidas += otro.traidas
            llevadas += otro.llevadas
            pendientesDeBajar += otro.pendientesDeBajar
            claveTraidas += otro.claveTraidas
        }
    }

    /// Solo hace falta la fecha para decidir quién gana, así que no se decodifica
    /// la tarea entera: un objeto con miles de pasos y notas se compara por dos
    /// campos.
    private struct Version: Decodable {
        let updatedAt: Date
    }

    private static let subcarpetas = ["items", "projects", "areas"]

    /// Si un nombre de archivo es de datos: el identificador del objeto y
    /// `.json`, nada más. Lo demás no es una tarea, aunque acabe en `.json`.
    public static func esDeDatos(_ nombre: String) -> Bool {
        guard nombre.hasSuffix(".json") else { return false }
        return UUID(uuidString: String(nombre.dropLast(5))) != nil
    }

    /// Si es una **copia de conflicto** de iCloud Drive, el nombre del original.
    ///
    /// Cuando dos aparatos escriben el mismo archivo a la vez, iCloud guarda el
    /// segundo al lado con un número: `<id> 2.json`, `<id> 3.json`… Leídas como
    /// tareas, salía la misma dos y tres veces (pasó el 30 de noviembre: 126
    /// copias, todas idénticas a su original).
    static func originalDeLaCopia(_ nombre: String) -> String? {
        guard nombre.hasSuffix(".json") else { return nil }
        let base = nombre.dropLast(5)
        guard let espacio = base.lastIndex(of: " ") else { return nil }
        let id = base[..<espacio]
        let numero = base[base.index(after: espacio)...]
            .trimmingCharacters(in: CharacterSet(charactersIn: "()"))
        guard UUID(uuidString: String(id)) != nil, !numero.isEmpty,
              numero.allSatisfy(\.isNumber) else { return nil }
        return "\(id).json"
    }

    /// La fecha de un archivo, o `nil` si no se entiende. Un archivo que no se
    /// puede leer no gana nunca: sobrescribir datos buenos con algo ilegible es
    /// la única forma de perder información aquí.
    private static func version(_ url: URL) -> Date? {
        guard let datos = try? Data(contentsOf: url), !datos.isEmpty else { return nil }
        return (try? ISODate.decodificador().decode(Version.self, from: datos))?.updatedAt
    }

    private static func copiar(_ origen: URL, a destino: URL) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: destino.deletingLastPathComponent(),
                                withIntermediateDirectories: true)
        guard let datos = try? Data(contentsOf: origen) else { return false }
        // Atómico, como todo lo que escribe la app: al otro lado puede haber
        // alguien leyendo justo ahora.
        return (try? datos.write(to: destino, options: .atomic)) != nil
    }

    /// Quita las copias de conflicto de una carpeta de datos.
    ///
    /// Es lo único que el puente borra, y no se pierde nada: si una copia es
    /// más nueva que su original, primero pasa a ser el original. Si no se
    /// puede escribir aquí (`escribir` en falso) y la copia es más nueva, se
    /// deja estar. Devuelve cuántas quitó.
    @discardableResult
    static func quitarCopias(en dir: URL, escribir: Bool = true,
                             enLocal: (URL) -> Bool = Puente.enLocal) -> Int {
        let fm = FileManager.default
        let todo = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var quitadas = 0
        for copia in todo {
            guard let nombre = originalDeLaCopia(copia.lastPathComponent) else { continue }
            // Sin bajar no se sabe si es más nueva que el original, y no se
            // borra a ciegas: se pide la descarga y se quita en el cruce
            // siguiente. En el Mac, iCloud deja así las copias que crea otro
            // aparato, y sin esto no se iban nunca.
            guard enLocal(copia) else {
                try? fm.startDownloadingUbiquitousItem(at: copia)
                continue
            }
            let original = dir.appendingPathComponent(nombre)
            if let suya = version(copia) {
                let mia = version(original)
                if mia == nil || suya > mia! {
                    guard escribir, copiar(copia, a: original) else { continue }
                }
            }
            if (try? fm.removeItem(at: copia)) != nil { quitadas += 1 }
        }
        return quitadas
    }

    /// Si el archivo está de verdad en el disco, y en su última versión.
    ///
    /// Un archivo de iCloud puede existir en el listado y no estar bajado.
    /// Sin esta comprobación, leerlo dispara la descarga y **espera**: es lo
    /// que congelaba la app en el primer cruce con una carpeta de verdad.
    /// Lo que no es de iCloud no tiene este estado y se da por bueno.
    public static func enLocal(_ url: URL) -> Bool {
        guard let valores = try? url.resourceValues(
                forKeys: [.ubiquitousItemDownloadingStatusKey]),
              let estado = valores.ubiquitousItemDownloadingStatus else { return true }
        return estado == .current
    }

    /// Cruza dos carpetas de datos. Devuelve qué se movió.
    ///
    /// No borra nunca un archivo de datos: lo que sobrescribe es la versión
    /// perdedora, y un borrado viaja como lápida. Así un cruce con la carpeta
    /// equivocada se deshace volviendo a cruzar con la buena. Lo único que
    /// quita son las copias de conflicto de iCloud (`quitarCopias`).
    ///
    /// Con `soloTraer`, **no escribe nunca en `alla`**: es lo que hacen los
    /// aparatos con CloudKit con el contenedor de iCloud. Entre ellos ya se
    /// sincronizan por CloudKit; del contenedor solo les hace falta lo que
    /// apunte un aparato con una versión vieja. Cuando escribían todos, un
    /// cambio que llegaba por CloudKit lo escribían a la vez dos o tres aparatos
    /// en el mismo archivo, e iCloud lo guardaba como copias de conflicto.
    ///
    /// `enLocal` solo lo cambian los tests: fuera de iCloud no hay archivos a
    /// medio bajar con los que probar.
    @discardableResult
    public static func cruzar(_ aqui: URL, _ alla: URL, soloTraer: Bool = false,
                              enLocal: (URL) -> Bool = Puente.enLocal) -> Balance {
        var balance = Balance()
        let fm = FileManager.default

        for sub in subcarpetas {
            let dirAqui = aqui.appendingPathComponent(sub, isDirectory: true)
            let dirAlla = alla.appendingPathComponent(sub, isDirectory: true)
            quitarCopias(en: dirAqui, enLocal: enLocal)
            quitarCopias(en: dirAlla, escribir: !soloTraer, enLocal: enLocal)

            /// Los nombres de archivo de datos, y de paso la cuenta de lo que
            /// iCloud tiene desalojado. Un `.nombre.json.icloud` es un marcador
            /// vacío: copiarlo sería copiar la nada encima de una tarea.
            ///
            /// Y se descartan también los que iCloud tiene sin bajar **sin
            /// marcador visible**, que es el caso de una carpeta compartida por
            /// el selector de archivos. Ahí `Data(contentsOf:)` no falla: se
            /// queda esperando la descarga, y con sesenta archivos eso es una
            /// app que parece colgada. Se pide la descarga y se dejan para el
            /// cruce siguiente.
            ///
            /// Los que se quedan fuera se anotan en `aMedias`: existen, solo que
            /// aún no se pueden leer, y eso **no es lo mismo que faltar**.
            var aMedias: Set<String> = []
            func nombres(_ dir: URL) -> Set<String> {
                let todo = (try? fm.contentsOfDirectory(at: dir,
                            includingPropertiesForKeys: [.ubiquitousItemDownloadingStatusKey])) ?? []
                var buenos: Set<String> = []
                for url in todo {
                    if url.pathExtension == "icloud" {
                        balance.pendientesDeBajar += 1
                        continue
                    }
                    guard esDeDatos(url.lastPathComponent) else { continue }
                    if enLocal(url) {
                        buenos.insert(url.lastPathComponent)
                    } else {
                        balance.pendientesDeBajar += 1
                        aMedias.insert(url.lastPathComponent)
                        try? fm.startDownloadingUbiquitousItem(at: url)
                    }
                }
                return buenos
            }

            let deAqui = nombres(dirAqui)
            let deAlla = nombres(dirAlla)
            func traida(_ nombre: String) {
                balance.traidas += 1
                if let tipo = Ficha.Tipo(carpeta: sub),
                   let id = UUID(uuidString: (nombre as NSString).deletingPathExtension) {
                    balance.claveTraidas.append(Ficha.Clave(tipo, id))
                }
            }

            // Lo que está a medio bajar en cualquiera de los dos lados no se
            // toca hasta el cruce siguiente. Antes se tomaba por ausente y se
            // le copiaba encima la versión del otro lado, **más vieja**: el
            // teléfono cruzaba antes de que iCloud le bajara lo tachado en el
            // Mac, y lo destachaba. Así volvió una «Revisión diaria» que se
            // había hecho, y junto a su sucesora parecía una tarea repetida.
            for nombre in deAqui.union(deAlla).subtracting(aMedias) {
                let uno = dirAqui.appendingPathComponent(nombre)
                let otro = dirAlla.appendingPathComponent(nombre)
                switch (deAqui.contains(nombre), deAlla.contains(nombre)) {
                case (true, false):
                    if !soloTraer, copiar(uno, a: otro) { balance.llevadas += 1 }
                case (false, true):
                    if copiar(otro, a: uno) { traida(nombre) }
                case (true, true):
                    guard let mia = version(uno), let suya = version(otro) else {
                        // Uno de los dos no se entiende: gana el que sí, y si
                        // ninguno se entiende no se toca nada.
                        if version(uno) != nil, !soloTraer, copiar(uno, a: otro) { balance.llevadas += 1 }
                        else if version(otro) != nil, copiar(otro, a: uno) { traida(nombre) }
                        continue
                    }
                    if suya > mia, copiar(otro, a: uno) { traida(nombre) }
                    else if mia > suya, !soloTraer, copiar(uno, a: otro) { balance.llevadas += 1 }
                case (false, false):
                    continue
                }
            }
        }
        // Los adjuntos cruzan en los dos sentidos también con `soloTraer`:
        // todavía no viajan por CloudKit, y el contenedor es su único camino.
        // No dan copias de conflicto: no cambian nunca y solo se copian si
        // faltan.
        cruzarAdjuntos(aqui, alla, balance: &balance, enLocal: enLocal)
        return balance
    }

    /// Lleva a cada lado los ficheros adjuntos que le faltan.
    ///
    /// Va **después** de las tareas, porque son ellas las que dicen qué
    /// ficheros hacen falta: solo cruzan los vigentes de alguna tarea. Copiar
    /// todo lo que haya en la carpeta devolvería al otro lado lo que su
    /// limpieza ya se llevó —una tarea hecha hace más de siete días, un adjunto
    /// quitado— y no se acabaría de borrar nunca.
    ///
    /// Aquí no hay versiones que comparar: un adjunto no cambia nunca, así que
    /// o está o falta.
    private static func cruzarAdjuntos(_ aqui: URL, _ alla: URL, balance: inout Balance,
                                       enLocal: (URL) -> Bool) {
        let fm = FileManager.default
        let decoder = ISODate.decodificador()

        var vigentes: [Adjunto] = []
        var vistos: Set<UUID> = []
        for raiz in [aqui, alla] {
            let dir = raiz.appendingPathComponent("items", isDirectory: true)
            let todo = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for url in todo where esDeDatos(url.lastPathComponent) && enLocal(url) {
                guard let datos = try? Data(contentsOf: url),
                      let item = try? decoder.decode(Item.self, from: datos) else { continue }
                for adjunto in item.adjuntosVigentes() where vistos.insert(adjunto.id).inserted {
                    vigentes.append(adjunto)
                }
            }
        }

        enum Estado { case falta, aMedias, listo(URL) }
        func estado(_ raiz: URL, _ adjunto: Adjunto) -> Estado {
            let carpeta = raiz.appendingPathComponent("adjuntos", isDirectory: true)
                .appendingPathComponent(adjunto.id.uuidString, isDirectory: true)
            let fichero = carpeta.appendingPathComponent(adjunto.nombre)
            // El marcador de iCloud de un fichero desalojado: está, pero no aquí.
            let marcador = carpeta.appendingPathComponent(".\(adjunto.nombre).icloud")
            if fm.fileExists(atPath: marcador.path) {
                try? fm.startDownloadingUbiquitousItem(at: fichero)
                return .aMedias
            }
            guard fm.fileExists(atPath: fichero.path) else { return .falta }
            guard enLocal(fichero) else {
                try? fm.startDownloadingUbiquitousItem(at: fichero)
                return .aMedias
            }
            return .listo(fichero)
        }

        func copiar(_ origen: URL, a raiz: URL, _ adjunto: Adjunto) -> Bool {
            let carpeta = raiz.appendingPathComponent("adjuntos", isDirectory: true)
                .appendingPathComponent(adjunto.id.uuidString, isDirectory: true)
            try? fm.createDirectory(at: carpeta, withIntermediateDirectories: true)
            // `copyItem` y no leer y escribir: un vídeo no tiene por qué caber
            // en memoria.
            return (try? fm.copyItem(at: origen, to: carpeta.appendingPathComponent(adjunto.nombre))) != nil
        }

        for adjunto in vigentes {
            switch (estado(aqui, adjunto), estado(alla, adjunto)) {
            case (.aMedias, _), (_, .aMedias):
                balance.pendientesDeBajar += 1
            case (.listo(let origen), .falta):
                if copiar(origen, a: alla, adjunto) { balance.llevadas += 1 }
            case (.falta, .listo(let origen)):
                if copiar(origen, a: aqui, adjunto) { balance.traidas += 1 }
            case (.listo, .listo), (.falta, .falta):
                continue
            }
        }
    }
}
