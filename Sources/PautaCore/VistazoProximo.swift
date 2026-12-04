import Foundation

/// Lo que enseña el widget de `Próximamente`: los próximos días, con las
/// vueltas de las repetitivas que aún no existen.
///
/// Es el hermano de `Vistazo` y se hace igual: en el teléfono el widget lo
/// calcula leyendo la carpeta del grupo; en el Mac, donde el widget no puede
/// leer tus datos, la app se lo deja escrito en `proximamente.json`.
///
/// Things tiene un widget de lo programado, y de ahí viene la idea. Lo que este
/// añade es lo que Pauta ya enseña en la lista: las rutinas también ocupan los
/// días que vienen, y una semana sin ellas se ve más vacía de lo que va a estar.
public struct VistazoProximo: Codable, Equatable, Sendable {
    public struct Fila: Identifiable, Codable, Equatable, Sendable {
        public let id: String
        /// La tarea —para una prevista, la viva de su serie—, para abrirla.
        public let tarea: UUID
        public let titulo: String
        public let dia: Date
        public let minuto: Int?
        /// Una vuelta que todavía no existe: se enseña en gris.
        public let prevista: Bool

        public init(id: String, tarea: UUID, titulo: String, dia: Date,
                    minuto: Int?, prevista: Bool) {
            self.id = id
            self.tarea = tarea
            self.titulo = titulo
            self.dia = dia
            self.minuto = minuto
            self.prevista = prevista
        }

        public var hora: String? {
            guard let minuto,
                  let momento = Calendar.current.date(byAdding: .minute, value: minuto,
                                                      to: Calendar.current.startOfDay(for: dia))
            else { return nil }
            return momento.formatted(.dateTime.hour().minute())
        }

        /// «mañana», «vie 5»: corto, porque va en una columna.
        public func etiquetaDeDia(hoy: Date = .now, calendar: Calendar = .current) -> String {
            let manana = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: hoy))
            if let manana, calendar.isDate(dia, inSameDayAs: manana) {
                return String(localized: "mañana", comment: "Widget de Próximamente: la fila es de mañana")
            }
            return dia.formatted(.dateTime.weekday(.abbreviated).day())
        }
    }

    /// El día para el que se calculó. Lo de «mañana» deja de serlo a las doce.
    public let dia: Date
    /// Cuántas tareas de verdad hay en `Próximamente`, sin las previstas.
    public let total: Int
    public let filas: [Fila]
    /// Las filas que no caben, previstas incluidas.
    public let restantes: Int

    public init(dia: Date, total: Int, filas: [Fila], restantes: Int) {
        self.dia = dia
        self.total = total
        self.filas = filas
        self.restantes = restantes
    }

    public var vacio: Bool { filas.isEmpty }

    // MARK: - Cálculo

    /// Las tareas de días que vienen y, mezcladas por día, las vueltas
    /// previstas de las próximas dos semanas. Dentro de cada día, primero lo
    /// que existe.
    public static func de(_ items: [Item], enterradas: Set<UUID> = [], limite: Int,
                          now: Date = .now, calendar: Calendar = .current) -> VistazoProximo {
        let inicio = calendar.startOfDay(for: now)
        let vivas = items.filter { $0.deletedAt == nil }
        let futuras = vivas.filter { item in
            guard let when = item.when, !item.isCompleted, !item.isSomeday else { return false }
            return calendar.startOfDay(for: when) > inicio
        }
        var filas: [(dia: Date, orden: Int, fila: Fila)] = futuras.map { item in
            let dia = calendar.startOfDay(for: item.when ?? inicio)
            return (dia, 0, Fila(id: "t:\(item.id.uuidString)", tarea: item.id, titulo: item.title,
                                 dia: dia, minuto: item.timeOfDay, prevista: false))
        }
        for vuelta in VueltaPrevista.calcular(vivas, enterradas: enterradas, momento: now) {
            let dia = calendar.startOfDay(for: vuelta.dia)
            filas.append((dia, 1, Fila(id: "p:\(vuelta.id)", tarea: vuelta.tarea.id,
                                       titulo: vuelta.tarea.title, dia: dia,
                                       minuto: vuelta.tarea.timeOfDay, prevista: true)))
        }
        // Por día; dentro del día, lo que existe antes que lo previsto, y en
        // cada mitad lo que tiene hora por su hora y lo demás detrás.
        let ordenadas = filas.enumerated().sorted { a, b in
            let x = a.element, y = b.element
            if x.dia != y.dia { return x.dia < y.dia }
            if x.orden != y.orden { return x.orden < y.orden }
            let hx = x.fila.minuto ?? Int.max, hy = y.fila.minuto ?? Int.max
            return hx == hy ? a.offset < b.offset : hx < hy
        }.map(\.element.fila)
        return VistazoProximo(dia: inicio, total: futuras.count,
                              filas: Array(ordenadas.prefix(limite)),
                              restantes: max(0, ordenadas.count - limite))
    }

    /// Lee la carpeta de datos directamente, como `Vistazo.leer`. Las lápidas
    /// cuentan: dicen qué vueltas borraste a mano.
    public static func leer(en root: URL, limite: Int, now: Date = .now,
                            calendar: Calendar = .current) -> VistazoProximo {
        let decoder = ISODate.decodificador()
        let dir = root.appendingPathComponent("items", isDirectory: true)
        let archivos = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil)) ?? []
        let items = archivos
            .filter { CarpetaDeDatos.esDeDatos($0.lastPathComponent) }
            .compactMap { try? Data(contentsOf: $0) }
            .compactMap { try? decoder.decode(Item.self, from: $0) }
        let enterradas = Set(items.filter { $0.deletedAt != nil }.map(\.id))
        return de(items, enterradas: enterradas, limite: limite, now: now, calendar: calendar)
    }

    /// Se publica de sobra y cada tamaño recorta.
    public func recortado(a limite: Int) -> VistazoProximo {
        guard filas.count > limite else { return self }
        return VistazoProximo(dia: dia, total: total, filas: Array(filas.prefix(limite)),
                              restantes: restantes + filas.count - limite)
    }

    /// La instantánea solo vale el día en que se hizo.
    public static func deHoy(_ guardado: VistazoProximo?, ahora: Date = .now,
                             calendar: Calendar = .current) -> VistazoProximo? {
        guard let guardado, calendar.isDate(guardado.dia, inSameDayAs: ahora) else { return nil }
        return guardado
    }

    // MARK: - La instantánea del Mac

    public nonisolated static var archivoCompartido: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: Store.grupo)?
            .appendingPathComponent("proximamente.json")
    }

    public static func publicar(_ vistazo: VistazoProximo, en archivo: URL) {
        guard let datos = try? ISODate.codificador().encode(vistazo) else { return }
        try? FileManager.default.createDirectory(
            at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? datos.write(to: archivo, options: .atomic)
    }

    public static func publicar(_ vistazo: VistazoProximo) {
        guard let archivo = archivoCompartido else { return }
        publicar(vistazo, en: archivo)
    }

    public static func instantanea(en archivo: URL) -> VistazoProximo? {
        guard let datos = try? Data(contentsOf: archivo) else { return nil }
        return try? ISODate.decodificador().decode(VistazoProximo.self, from: datos)
    }

    public static func instantanea() -> VistazoProximo? {
        guard let archivo = archivoCompartido else { return nil }
        return instantanea(en: archivo)
    }
}
