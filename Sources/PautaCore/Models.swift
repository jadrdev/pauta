import Foundation
import CryptoKit

/// Cada cuánto se repite una tarea.
public enum Recurrence: String, Codable, CaseIterable, Sendable {
    case diaria, semanal, mensual, anual

    public var title: String {
        switch self {
        case .diaria: String(localized: "Cada día", comment: "Repetición de una tarea")
        case .semanal: String(localized: "Cada semana", comment: "Repetición de una tarea")
        case .mensual: String(localized: "Cada mes", comment: "Repetición de una tarea")
        case .anual: String(localized: "Cada año", comment: "Repetición de una tarea")
        }
    }

    /// La siguiente fecha a partir de una dada.
    public func next(after date: Date, calendar: Calendar = .current) -> Date {
        let componente: Calendar.Component
        switch self {
        case .diaria: componente = .day
        case .semanal: componente = .weekOfYear
        case .mensual: componente = .month
        case .anual: componente = .year
        }
        return calendar.startOfDay(
            for: calendar.date(byAdding: componente, value: 1, to: date) ?? date)
    }
}

// MARK: - Adjuntos

/// Un fichero que va con una tarea.
///
/// Es una **copia**, no un enlace al original: viaja con la tarea al teléfono
/// y al otro Mac, y no se rompe si el original se mueve o se borra. El
/// contenido está en `adjuntos/<id>/<nombre>` y no cambia nunca: un fichero
/// que no se edita no puede entrar en conflicto entre dos aparatos.
public struct Adjunto: Identifiable, Codable, Hashable, Sendable {
    public var id = UUID()
    /// El nombre con el que se adjuntó, extensión incluida. Es también el
    /// nombre en disco: con él se sabe qué es y con qué se abre.
    public var nombre: String
    /// En bytes. Para decir cuánto ocupa sin tener que bajarlo de iCloud.
    public var tamano: Int64 = 0
    public var anadido = Date()

    public init(id: UUID = UUID(), nombre: String, tamano: Int64 = 0, anadido: Date = Date()) {
        self.id = id
        self.nombre = nombre
        self.tamano = tamano
        self.anadido = anadido
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id      = try c.decodeIfPresent(UUID.self,   forKey: .id) ?? UUID()
        nombre  = try c.decodeIfPresent(String.self, forKey: .nombre) ?? "Adjunto"
        tamano  = try c.decodeIfPresent(Int64.self,  forKey: .tamano) ?? 0
        anadido = try c.decodeIfPresent(Date.self,   forKey: .anadido) ?? Date()
    }

    /// Lo que ocupa, como lo diría el Finder.
    public var tamanoLegible: String {
        ByteCountFormatter.string(fromByteCount: tamano, countStyle: .file)
    }

    /// El nombre limpio para usarlo en disco.
    ///
    /// Una barra partiría la ruta y los dos puntos el Finder los enseña como
    /// barras; un nombre vacío o de solo puntos no es un fichero. Lo demás se
    /// respeta tal cual: es el nombre que eligió quien lo creó.
    public static func nombreSeguro(_ nombre: String) -> String {
        let limpio = nombre
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return limpio.trimmingCharacters(in: CharacterSet(charactersIn: ".")).isEmpty
            ? String(localized: "Adjunto", comment: "Nombre de un archivo adjunto a una tarea cuando el original no tiene nombre válido")
            : limpio
    }
}

// MARK: - Tarea

/// Un paso dentro de una tarea.
///
/// Es una lista de comprobación, no subtareas: no tiene fecha, ni proyecto, ni
/// prioridad propia. Lo que se planifica sigue siendo la tarea entera; los pasos
/// solo dicen por dónde va.
public struct ChecklistStep: Identifiable, Codable, Hashable {
    public var id = UUID()
    public var title: String
    public var isCompleted = false

    public init(id: UUID = UUID(), title: String) {
        self.id = id
        self.title = title
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id          = try c.decodeIfPresent(UUID.self,   forKey: .id) ?? UUID()
        title       = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        isCompleted = try c.decodeIfPresent(Bool.self,   forKey: .isCompleted) ?? false
    }
}

public struct Item: Identifiable, Codable, Hashable {
    public var id = UUID()
    public var title: String
    public var notes: String = ""
    public var isCompleted = false
    public var completedAt: Date?
    /// Fecha para la que está planificada. `nil` = sin planificar.
    public var when: Date?
    /// Aparcada sin fecha, a propósito. Distinto de `when == nil`, que solo
    /// significa «todavía sin planificar» y deja la tarea en la bandeja.
    public var isSomeday = false
    public var projectID: UUID?
    public var createdAt = Date()
    /// Última modificación. Con un archivo por tarea, es lo que permite resolver
    /// un conflicto entre dos dispositivos que tocaron la misma: gana la más
    /// reciente.
    public var updatedAt = Date()
    /// Lápida. Borrar no elimina el archivo: lo marca. Si se eliminara, un
    /// dispositivo que no vio el borrado resucitaría la tarea al sincronizar.
    public var deletedAt: Date?
    /// Prioridad manual. Una sola posición para toda la app, no una por lista:
    /// las listas son consultas sobre la misma tarea, así que su prioridad es
    /// intrínseca y todas la respetan.
    ///
    /// Es `Double` para poder insertar entre dos vecinas sacando el punto medio,
    /// y así reordenar toca **un solo archivo** en vez de reescribirlos todos —
    /// que con la carpeta sincronizada importa mucho.
    public var position: Double = 0
    /// Fecha de entrega, distinta de `when`.
    ///
    /// `when` es cuándo pienso ponerme; `deadline` es cuándo tiene que estar. Son
    /// cosas distintas y mezclarlas obliga a elegir entre planificar y avisar.
    public var deadline: Date?
    /// Cada cuánto se repite, si se repite.
    ///
    /// El **inicio** no es un campo aparte: es `when`, la fecha de la tarea. Una
    /// semanal puesta para el 1 de septiembre empieza ahí. Guardarlo dos veces
    /// solo daría ocasión de que discreparan.
    public var recurrence: Recurrence?
    /// Último día en que puede caer una repetición. `nil` = no acaba nunca.
    public var recurrenceEnd: Date?
    /// El día que le tocaba según su serie, si se trasladó a otro.
    ///
    /// Trasladar una vuelta —«hoy no puedo, mañana»— mueve **esa vuelta y no
    /// la serie**: una semanal de los miércoles pasada al jueves tiene que
    /// volver el miércoles siguiente, no el jueves. La cuenta de la siguiente
    /// sale de aquí cuando lo hay, y de `when` cuando no. `nil` = está en su día.
    public var recurrenceAnchor: Date?
    /// El día en que la pusiste para **esta noche**, si la pusiste.
    ///
    /// Hoy tiene dos mitades, como en Things: lo del día y lo de la noche.
    /// Entre «hoy» y «a las 21:00» faltaba un término medio para lo que se hace
    /// al volver a casa pero no a una hora fija. Se guarda el día y no un sí o
    /// un no porque solo vale para ese día: si no se hizo, mañana vuelve a Hoy
    /// como cualquier atrasada, no se queda en la noche para siempre.
    public var nocheDel: Date?
    /// Si esta tarea nació al completarse otra repetitiva, cuál era.
    ///
    /// Sirve para deshacer: si descompletas la original, la sucesora que generó
    /// se retira, en vez de quedarse ahí duplicando el trabajo.
    public var spawnedFrom: UUID?
    /// Hora del día, en minutos desde medianoche. `nil` = sin hora.
    ///
    /// Va aparte de `when` y no dentro. `when` es **un día**: hay quince sitios
    /// que lo normalizan a las 00:00 para comparar, agrupar y ordenar. Meterle
    /// una hora dentro le daría dos significados al mismo campo, y la cuenta de
    /// la repetición —que devuelve el arranque del día siguiente— la perdería
    /// en silencio. Un campo aparte no se puede perder sin que se note.
    public var timeOfDay: Int?
    /// Los pasos de la tarea, en orden. Vacío = no es una lista.
    public var checklist: [ChecklistStep] = []
    /// Etiquetas, en el orden en que se pusieron.
    ///
    /// Son cadenas y no objetos con identidad propia a propósito: una etiqueta
    /// no es más que su nombre, y guardarla aparte obligaría a mantener viva una
    /// entidad que nadie edita salvo para renombrarla.
    public var tags: [String] = []
    /// Cuántos minutos antes de la hora avisa. `nil` = a la hora en punto.
    ///
    /// Avisar justo a la hora llega tarde para todo lo que no se hace sentado:
    /// hay que cerrar lo que se estaba haciendo, moverse, prepararse. El margen
    /// es lo que convierte el aviso en «prepárate» en vez de «ya se te pasó».
    ///
    /// Adelanta **el aviso y no la tarea**: `timeOfDay` sigue siendo la hora a
    /// la que toca. Mover las dos cosas dejaría el margen sin efecto.
    public var warnBefore: Int?
    /// Cuánto se cree que va a costar, en minutos. `nil` = sin estimar.
    ///
    /// Es una **creencia y no un dato**: nadie mide después si acertó, y el
    /// valor no cambia solo. Sirve para que la suma del día se pueda ver antes
    /// de vivirlo, que es lo único que evita planificar quince cosas para una
    /// tarde.
    public var estimate: Int?
    /// Aplazado hasta este instante, si se aplazó.
    ///
    /// Un aviso que llega en mal momento se descarta, y descartarlo se lo lleva
    /// hasta mañana. Aplazar es la salida que evita ese descarte, y se guarda
    /// —en vez de vivir solo en el centro de notificaciones— para que sobreviva
    /// a reiniciar la app y para que la fila pueda decir que está aplazada, que
    /// si no sería estado invisible.
    public var snoozedUntil: Date?
    /// Los ficheros que lleva, en el orden en que se adjuntaron.
    ///
    /// Aquí solo va **de qué fichero se trata**; el contenido vive aparte, en
    /// `adjuntos/`. Meterlo en el JSON haría que cambiar el título reescribiera
    /// un PDF entero, y que iCloud lo volviera a subir.
    public var adjuntos: [Adjunto] = []

    public init(id: UUID = UUID(), title: String) {
        self.id = id
        self.title = title
    }

    /// Decodificación tolerante a claves ausentes.
    ///
    /// El `Codable` sintetizado de Swift usa `decode` para las propiedades no
    /// opcionales e **ignora sus valores por defecto**, así que añadir un campo
    /// nuevo rompería la lectura de los archivos ya guardados. Leyendo todo con
    /// `decodeIfPresent` los datos antiguos siguen abriéndose, y los campos que
    /// se añadan en el futuro tampoco los romperán.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id          = try c.decodeIfPresent(UUID.self,   forKey: .id) ?? UUID()
        title       = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        notes       = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        isCompleted = try c.decodeIfPresent(Bool.self,   forKey: .isCompleted) ?? false
        completedAt = try c.decodeIfPresent(Date.self,   forKey: .completedAt)
        when        = try c.decodeIfPresent(Date.self,   forKey: .when)
        isSomeday   = try c.decodeIfPresent(Bool.self,   forKey: .isSomeday) ?? false
        projectID   = try c.decodeIfPresent(UUID.self,   forKey: .projectID)
        createdAt   = try c.decodeIfPresent(Date.self,   forKey: .createdAt) ?? Date()
        timeOfDay   = try c.decodeIfPresent(Int.self,    forKey: .timeOfDay)
        checklist   = try c.decodeIfPresent([ChecklistStep].self, forKey: .checklist) ?? []
        tags        = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        warnBefore  = try c.decodeIfPresent(Int.self,    forKey: .warnBefore)
        estimate    = try c.decodeIfPresent(Int.self,    forKey: .estimate)
        snoozedUntil = try c.decodeIfPresent(Date.self,  forKey: .snoozedUntil)
        updatedAt   = try c.decodeIfPresent(Date.self,   forKey: .updatedAt) ?? createdAt
        deletedAt   = try c.decodeIfPresent(Date.self,   forKey: .deletedAt)
        position    = try c.decodeIfPresent(Double.self, forKey: .position) ?? 0
        deadline    = try c.decodeIfPresent(Date.self,   forKey: .deadline)
        recurrence  = try c.decodeIfPresent(Recurrence.self, forKey: .recurrence)
        recurrenceEnd = try c.decodeIfPresent(Date.self, forKey: .recurrenceEnd)
        recurrenceAnchor = try c.decodeIfPresent(Date.self, forKey: .recurrenceAnchor)
        nocheDel    = try c.decodeIfPresent(Date.self,   forKey: .nocheDel)
        spawnedFrom = try c.decodeIfPresent(UUID.self,   forKey: .spawnedFrom)
        adjuntos    = try c.decodeIfPresent([Adjunto].self, forKey: .adjuntos) ?? []
    }

    /// Cuánto duran los adjuntos de una tarea hecha.
    ///
    /// Una tarea hecha es historial, y el historial no se borra; sus ficheros
    /// sí, porque ocupan iCloud por algo que ya pasó. Siete días dan margen
    /// para destacharla si se tachó por error, o para sacar el fichero antes de
    /// que se vaya.
    public static let vidaDeLosAdjuntos: TimeInterval = 7 * 24 * 3600

    /// Si sus ficheros ya se fueron, o se van en la próxima limpieza.
    ///
    /// **Se calcula, no se apunta.** Apuntarlo sería escribir la tarea al
    /// arrancar, y abrir no escribe nada: una escritura desde una copia vieja
    /// pisa lo que el otro aparato hizo después. Así los dos aparatos llegan a
    /// lo mismo por su cuenta, sin hablarse.
    ///
    /// Una tarea borrada conserva los suyos mientras se pueda recuperar de la
    /// papelera: recuperarla sin ellos no sería recuperarla.
    public func adjuntosCaducados(ahora: Date = .now) -> Bool {
        if isCompleted, let completedAt,
           ahora.timeIntervalSince(completedAt) >= Item.vidaDeLosAdjuntos { return true }
        if let deletedAt, Retention.caducada(deletedAt, ahora: ahora) { return true }
        return false
    }

    /// Los adjuntos que se pueden abrir: ninguno si ya caducaron.
    public func adjuntosVigentes(ahora: Date = .now) -> [Adjunto] {
        adjuntosCaducados(ahora: ahora) ? [] : adjuntos
    }

    /// Cuánto les queda a los adjuntos de una tarea hecha, para decirlo en la
    /// ficha. `nil` si no está hecha o no tiene adjuntos.
    public func adjuntosSeVan(ahora: Date = .now) -> String? {
        guard isCompleted, let completedAt, !adjuntos.isEmpty else { return nil }
        let segundos = Item.vidaDeLosAdjuntos - ahora.timeIntervalSince(completedAt)
        let dias = Int((segundos / 86_400).rounded(.up))
        if dias <= 0 {
            return String(localized: "Los adjuntos se borran hoy", comment: "Ficha de una tarea hecha: cuándo se borran sus adjuntos")
        }
        return dias == 1
            ? String(localized: "Los adjuntos se borran mañana", comment: "Ficha de una tarea hecha: cuándo se borran sus adjuntos")
            : String(localized: "Los adjuntos se borran en \(dias) días", comment: "Ficha de una tarea hecha: cuándo se borran sus adjuntos")
    }

    /// Su fecha límite es hoy o ya pasó.
    public var deadlineIsDue: Bool {
        guard let deadline, !isCompleted else { return false }
        return Calendar.current.startOfDay(for: deadline)
            <= Calendar.current.startOfDay(for: .now)
    }

    /// La fecha límite ya pasó: no es «para hoy», es tarde.
    public var isOverdue: Bool {
        guard let deadline, !isCompleted else { return false }
        return Calendar.current.startOfDay(for: deadline)
            < Calendar.current.startOfDay(for: .now)
    }

    /// Planificada para hoy o antes, o con la fecha límite encima.
    ///
    /// Una fecha límite que vence arrastra la tarea a Hoy aunque no estuviera
    /// planificada: si no saliera a la superficie el día que toca, no serviría de
    /// nada. Lo aparcado en «Algún día» sí se respeta, porque aparcarlo fue una
    /// decisión explícita.
    public var isToday: Bool {
        guard !isCompleted, !isSomeday else { return false }
        if deadlineIsDue { return true }
        guard let when else { return false }
        return Calendar.current.startOfDay(for: when) <= Calendar.current.startOfDay(for: .now)
    }

    /// Estaba en Hoy y ya la has tachado hoy.
    ///
    /// `isToday` deja de ser cierto en cuanto se completa, así que la tarea se
    /// cae de la lista al instante. Para contar bien un grupo hace falta esto:
    /// si el denominador encogiera con cada tacha, el contador iría de «0 de 3»
    /// a «0 de 2» a «0 de 1» y nunca llegaría a estar entero — justo al revés de
    /// lo que tiene que enseñar.
    public var seHizoHoy: Bool {
        guard isCompleted, !isSomeday,
              let completedAt, Calendar.current.isDateInToday(completedAt)
        else { return false }
        let hoy = Calendar.current.startOfDay(for: .now)
        if let deadline, Calendar.current.startOfDay(for: deadline) <= hoy { return true }
        guard let when else { return false }
        return Calendar.current.startOfDay(for: when) <= hoy
    }

    /// Cuántos días lleva arrastrándose desde el día para el que se planificó.
    /// Cero si es de hoy, del futuro, o si no tiene día.
    public var daysLate: Int {
        guard !isCompleted, let day else { return 0 }
        let hoy = Calendar.current.startOfDay(for: .now)
        return max(0, Calendar.current.dateComponents([.day], from: day, to: hoy).day ?? 0)
    }

    /// Quita la hora y lo que cuelga de ella.
    ///
    /// En un método y no repetido en cada sitio: se hace al dejar una tarea sin
    /// fecha, al aparcarla y al arrastrarla a la bandeja o a `Cualquier
    /// momento`, y hasta ahora cada uno se acordaba por su cuenta —o no—. Una
    /// hora sin día no dice cuándo, y un margen sin hora no cuenta desde
    /// ninguna parte.
    public mutating func sinHora() {
        timeOfDay = nil
        warnBefore = nil
        snoozedUntil = nil
    }

    /// Le cambia el día sin mover su serie.
    ///
    /// La primera vez que una repetitiva sale de su día, se apunta cuál era;
    /// los traslados siguientes ya no lo tocan, porque el día que le tocaba no
    /// cambia por moverla dos veces. Si vuelve a su día, deja de hacer falta.
    /// Todo lo que cambia `when` pasa por aquí, para que ninguna puerta se lo
    /// salte.
    public mutating func ponerDia(_ dia: Date?, calendar: Calendar = .current) {
        if recurrence != nil, recurrenceAnchor == nil, let when {
            recurrenceAnchor = calendar.startOfDay(for: when)
        }
        when = dia
        if let ancla = recurrenceAnchor, let dia,
           calendar.isDate(ancla, inSameDayAs: dia) {
            recurrenceAnchor = nil
        }
        // La noche es de un día: llevarla a otro se la quita.
        if let noche = nocheDel, dia.map({ calendar.isDate($0, inSameDayAs: noche) }) != true {
            nocheDel = nil
        }
    }

    /// Si está en la noche de hoy. Lo que tiene hora no: la hora ya dice
    /// cuándo, y manda.
    public func esDeNoche(_ momento: Date = .now, calendar: Calendar = .current) -> Bool {
        guard timeOfDay == nil, !isCompleted, let nocheDel else { return false }
        return calendar.isDate(nocheDel, inSameDayAs: momento)
    }

    /// El día desde el que se cuenta la siguiente vuelta.
    public var diaDeLaSerie: Date? { recurrenceAnchor ?? when }

    /// El momento exacto, cuando tiene día y hora.
    public var scheduledAt: Date? {
        guard let day, let timeOfDay else { return nil }
        return Calendar.current.date(byAdding: .minute, value: timeOfDay, to: day)
    }

    /// Si el aviso debe repetirse cada día hasta que la tarea se haga.
    ///
    /// Solo lo de hoy y lo atrasado: una tarea de la semana que viene tiene que
    /// avisar su día, no todos los días desde hoy.
    /// Un aplazamiento tampoco insiste: es «ahora no» una vez, no un horario
    /// nuevo.
    public func alarmInsists(now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard !isCompleted, deletedAt == nil, timeOfDay != nil, let when else { return false }
        guard !isSnoozed(now: now) else { return false }
        return calendar.startOfDay(for: when) <= calendar.startOfDay(for: now)
    }

    /// Aplazada y todavía dentro del plazo.
    public func isSnoozed(now: Date = .now) -> Bool {
        guard !isCompleted, deletedAt == nil, let snoozedUntil else { return false }
        return snoozedUntil > now
    }

    /// El próximo momento en que toca ponerse: su hora, el día que le toque.
    ///
    /// Es la cuenta atrás de la tarea, no la del aviso: el margen no la mueve.
    public func nextOccurrence(after now: Date = .now, calendar: Calendar = .current) -> Date? {
        guard !isCompleted, deletedAt == nil, let timeOfDay else { return nil }
        return proximoReloj(aMinuto: timeOfDay, after: now, calendar: calendar)
    }

    /// Cuándo toca avisar: su momento menos el margen, si aún no ha pasado; y si
    /// ya pasó, la próxima vez que el reloj marque esa hora.
    ///
    /// Lo atrasado sigue pendiente, así que el aviso vuelve —hoy mismo si la
    /// hora aún no ha llegado, y mañana si ya pasó—. Deja de volver cuando la
    /// tarea se completa, que es la única forma sensata de callarlo.
    public func nextAlarm(after now: Date = .now, calendar: Calendar = .current) -> Date? {
        guard !isCompleted, deletedAt == nil else { return nil }
        // El aplazamiento va primero y no exige hora: «recuérdamelo en diez
        // minutos» tiene sentido para cualquier tarea, y mientras esté vivo es
        // lo que la persona ha pedido, por encima de su horario.
        if let snoozedUntil, snoozedUntil > now { return snoozedUntil }
        guard let timeOfDay else { return nil }
        return proximoReloj(aMinuto: timeOfDay - (warnBefore ?? 0),
                            after: now, calendar: calendar)
    }

    /// La próxima vez que el reloj marque esa altura del día: el día de la tarea
    /// si aún no ha llegado, hoy si toca hoy, y mañana si ya pasó.
    ///
    /// El minuto puede caerse fuera del día —un margen de diez sobre las 0:05—
    /// y entonces sale la noche anterior, que es cuando de verdad hay que
    /// enterarse.
    private func proximoReloj(aMinuto minuto: Int, after now: Date,
                              calendar: Calendar) -> Date? {
        // Las cuentas salen del calendario que llega y no de `scheduledAt`, que
        // usa el del sistema: un método que acepta calendario y luego usa otro
        // miente sobre lo que hace.
        if let when,
           let momento = calendar.date(byAdding: .minute, value: minuto,
                                       to: calendar.startOfDay(for: when)),
           momento > now { return momento }
        guard let aEsaHora = calendar.date(byAdding: .minute, value: minuto,
                                           to: calendar.startOfDay(for: now))
        else { return nil }
        if aEsaHora > now { return aEsaHora }
        return calendar.date(byAdding: .day, value: 1, to: aEsaHora)
    }

    /// La hora escrita como la escribe el idioma: «9:30» aquí, «9:30 AM» donde
    /// se use el reloj de doce.
    public var timeLabel: String? {
        guard let timeOfDay else { return nil }
        let base = Calendar.current.startOfDay(for: .now)
        return Calendar.current.date(byAdding: .minute, value: timeOfDay, to: base)?
            .formatted(.dateTime.hour().minute())
    }

    /// «10 min antes»: el aviso tiene que poder decir por qué suena antes de la
    /// hora, o parecerá que la hora está mal.
    public var warnLabel: String? {
        guard let warnBefore, warnBefore > 0 else { return nil }
        if warnBefore % 60 == 0 {
            let horas = warnBefore / 60
            return String(localized: "\(horas) h antes", comment: "Cuánto antes de la hora suena el aviso, en horas: «1 h antes»")
        }
        return String(localized: "\(warnBefore) min antes", comment: "Cuánto antes de la hora suena el aviso, en minutos: «10 min antes»")
    }

    /// Cuántos días lleva sin hacerse desde que se apuntó, para lo que no tiene
    /// fecha.
    ///
    /// Desde `createdAt` y no desde `updatedAt`: si contara desde la última
    /// modificación, cambiarle una coma al título la dejaría como nueva y una
    /// tarea que se toquetea sin hacerse nunca no llegaría a estar rancia jamás.
    public func staleDays(now: Date = .now, calendar: Calendar = .current) -> Int? {
        guard !isCompleted, deletedAt == nil, when == nil else { return nil }
        return calendar.dateComponents([.day],
                                       from: calendar.startOfDay(for: createdAt),
                                       to: calendar.startOfDay(for: now)).day
    }

    /// Tres semanas quietas.
    ///
    /// Lo que tiene fecha no cuenta nunca: si se pasó, ya lo dice el retraso, y
    /// dos marcas para lo mismo no dicen el doble. Lo aparcado en «Algún día» sí,
    /// porque aparcarlo fue decir «no ahora», no «no me lo recuerdes nunca».
    public static let diasParaRancia = 21

    public func estaRancia(now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard let dias = staleDays(now: now, calendar: calendar) else { return false }
        return dias >= Item.diasParaRancia
    }

    /// «3 sem», «2 meses». En semanas mientras se cuenten con los dedos y en
    /// meses cuando ya da vergüenza contarlas.
    /// - Parameter largo: «3 semanas» en vez de «3 sem», para la ayuda que sale
    ///   al pasar por encima. Se pide aquí y no se despliega fuera cambiando
    ///   «sem» por «semanas»: en otro idioma la abreviatura es otra.
    public func staleLabel(now: Date = .now, calendar: Calendar = .current,
                           largo: Bool = false) -> String? {
        guard estaRancia(now: now, calendar: calendar),
              let dias = staleDays(now: now, calendar: calendar) else { return nil }
        // En semanas hasta las nueve: «7 sem» dice más que «1 mes», y a partir
        // de ahí la cuenta exacta ya da igual porque el mensaje es el mismo.
        if dias < 63 {
            let semanas = dias / 7
            if largo {
                return semanas == 1
                    ? String(localized: "1 semana")
                    : String(localized: "\(semanas) semanas", comment: "Cuánto lleva una tarea sin fecha, en la ayuda: «3 semanas»")
            }
            return String(localized: "\(semanas) sem", comment: "Marca en la fila de una tarea sin fecha desde hace semanas; «sem» abrevia «semanas», «3 sem»")
        }
        let meses = dias / 30
        return String(localized: "\(meses) meses", comment: "Marca en la fila de una tarea sin fecha desde hace meses: «2 meses»")
    }

    /// La hora hasta la que está aplazada, si lo está.
    public func snoozeLabel(now: Date = .now) -> String? {
        guard isSnoozed(now: now), let snoozedUntil else { return nil }
        return snoozedUntil.formatted(.dateTime.hour().minute())
    }

    /// Cuántos pasos están hechos.
    public var checklistDone: Int { checklist.filter(\.isCompleted).count }

    /// Lleva esa etiqueta, sin distinguir mayúsculas.
    public func hasTag(_ name: String) -> Bool {
        tags.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// El día para el que está planificada, sin hora.
    public var day: Date? { when.map { Calendar.current.startOfDay(for: $0) } }

    /// Planificada para un día posterior a hoy.
    public var isUpcoming: Bool {
        guard let when, !isCompleted, !isSomeday else { return false }
        return Calendar.current.startOfDay(for: when) > Calendar.current.startOfDay(for: .now)
    }

    /// Se puede hacer ya: ni aparcada ni planificada para el futuro. La bandeja
    /// queda fuera a propósito: lo que hay allí todavía está sin decidir.
    ///
    /// Y **lo que tiene hora tampoco entra**. La lista dice «cualquier
    /// momento», y una tarea de las nueve tiene el suyo: se hace a las nueve,
    /// no cuando puedas. Antes entraba todo lo de Hoy, con hora o sin ella, y
    /// con una repetitiva diaria a una hora fija eso llenaba la lista todos los
    /// días de cosas que no se pueden elegir hacer «ahora».
    ///
    /// Se mira el momento completo —día **y** hora— y no solo la hora: una hora
    /// sin día no dice cuándo, y por la interfaz no se puede llegar a ese estado
    /// —quitar el día se lleva la hora—, pero un archivo traído de otro sitio
    /// sí. Descontarla por la hora dejaría esa tarea sin ninguna lista, y una
    /// tarea invisible es peor que una mal colocada.
    public var isAnytime: Bool {
        guard !isCompleted, !isSomeday, !isUpcoming else { return false }
        guard scheduledAt == nil else { return false }
        return projectID != nil || when != nil
    }
}

/// Lo que basta para resolver un conflicto de sincronización: quedarse con la
/// versión modificada más recientemente.
public protocol Timestamped: Codable {
    var updatedAt: Date { get }
}

extension Item: Timestamped {}
extension Project: Timestamped {}
extension Area: Timestamped {}

extension Item {
    /// Orden total: por creación y, cuando coincide, por identificador.
    ///
    /// El desempate no es cosmético. Las fechas se guardan con fracción de
    /// segundo, pero los archivos escritos por versiones anteriores solo tienen
    /// segundos, así que los empates existen; y `sorted` no garantiza
    /// estabilidad. Sin un orden total, la lista se reordenaría sola entre
    /// arranques.
    public static func byCreation(_ a: Item, _ b: Item) -> Bool {
        a.createdAt == b.createdAt
            ? a.id.uuidString < b.id.uuidString
            : a.createdAt < b.createdAt
    }

    /// Orden manual, con la creación como desempate para que siga siendo total.
    public static func byPosition(_ a: Item, _ b: Item) -> Bool {
        a.position == b.position ? byCreation(a, b) : a.position < b.position
    }

    /// El orden dentro de un día: primero lo que tiene hora, por hora, y debajo
    /// el orden manual.
    ///
    /// La hora gana a la prioridad manual porque no es una preferencia sino una
    /// restricción de fuera: no puedes decidir que las nueve van después de las
    /// seis. Solo se usa donde el marco es «el día» —Hoy y cada día de
    /// Próximamente—; en un proyecto o en la bandeja manda el orden manual, que
    /// ahí comparar horas de días distintos no diría nada.
    public static func bySchedule(_ a: Item, _ b: Item) -> Bool {
        switch (a.timeOfDay, b.timeOfDay) {
        case let (x?, y?): x == y ? byPosition(a, b) : x < y
        case (_?, nil): true
        case (nil, _?): false
        case (nil, nil): byPosition(a, b)
        }
    }
}

extension UUID {
    /// Una identidad **derivada** de otra, y no sacada del aire.
    ///
    /// Existe por las repetitivas con dos aparatos. Al completar una diaria nace
    /// la vuelta siguiente, y si su identidad es aleatoria, el Mac y el teléfono
    /// paren cada uno la suya: al cruzar las carpetas quedan **dos** «Revisión
    /// diaria» para mañana, que es exactamente lo que pasó.
    ///
    /// La vuelta del día 11 de una tarea es la misma vuelta la calcule quien la
    /// calcule, así que su identidad sale de quién la parió y de qué día es.
    /// Dos aparatos llegan al mismo identificador sin hablar entre ellos, y el
    /// cruce —que se queda con la versión más reciente de cada archivo— las une
    /// en vez de acumularlas.
    ///
    /// Es un UUID de versión 5 en todo menos en el espacio de nombres: lo que
    /// importa aquí no es el estándar, es que sea estable y que no choque con
    /// los aleatorios.
    public static func derivada(de origen: UUID, y clave: String) -> UUID {
        var digest = SHA256()
        digest.update(data: Data(origen.uuidString.utf8))
        digest.update(data: Data("|".utf8))
        digest.update(data: Data(clave.utf8))
        var b = Array(digest.finalize().prefix(16))
        b[6] = (b[6] & 0x0F) | 0x50   // versión 5
        b[8] = (b[8] & 0x3F) | 0x80   // variante RFC 4122
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}

// MARK: - Proyecto

public struct Project: Identifiable, Codable, Hashable {
    public var id = UUID()
    public var name: String
    public var notes: String = ""
    /// Emoji que identifica al proyecto en la barra lateral. Vacío = sin emoji.
    public var icon: String = ""
    public var isCompleted = false
    public var createdAt = Date()
    public var updatedAt = Date()
    public var deletedAt: Date?
    /// Orden manual en la barra lateral. Como en las tareas, es un hueco entre
    /// vecinos y no un índice, para que mover uno escriba un solo archivo.
    public var position: Double = 0
    /// El área a la que pertenece, si está en alguna.
    public var areaID: UUID?
    /// Lo que este objeto dejó suelto al borrarse, para poder devolvérselo.
    ///
    /// **Solo significa algo en una lápida.** Borrar un proyecto no borra sus
    /// tareas: las suelta en la bandeja. Sin apuntar cuáles eran, recuperarlo
    /// devolvería un proyecto vacío y habría que volver a archivar quince tareas
    /// a mano, que no es recuperar nada.
    public var sueltos: [UUID] = []

    public init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id          = try c.decodeIfPresent(UUID.self,   forKey: .id) ?? UUID()
        name        = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        notes       = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        icon        = try c.decodeIfPresent(String.self, forKey: .icon) ?? ""
        isCompleted = try c.decodeIfPresent(Bool.self,   forKey: .isCompleted) ?? false
        createdAt   = try c.decodeIfPresent(Date.self,   forKey: .createdAt) ?? Date()
        updatedAt   = try c.decodeIfPresent(Date.self,   forKey: .updatedAt) ?? createdAt
        deletedAt   = try c.decodeIfPresent(Date.self,   forKey: .deletedAt)
        position    = try c.decodeIfPresent(Double.self, forKey: .position) ?? 0
        areaID      = try c.decodeIfPresent(UUID.self,   forKey: .areaID)
        sueltos     = try c.decodeIfPresent([UUID].self, forKey: .sueltos) ?? []
    }
}

/// Un cajón de proyectos: «Trabajo», «Casa», «Estudios».
///
/// No guarda tareas propias. Lo que un área agrupa son proyectos, así que sus
/// tareas son las de sus proyectos: sin proyecto no hay a qué colgarlas, y una
/// tarea suelta dentro de un área sería un segundo padre con sus propias reglas.
public struct Area: Identifiable, Codable, Hashable {
    public var id = UUID()
    public var name: String
    /// Emoji que la identifica en la barra lateral. Vacío = sin emoji.
    public var icon: String = ""
    public var createdAt = Date()
    public var updatedAt = Date()
    public var deletedAt: Date?
    public var position: Double = 0
    /// Los proyectos que dejó sueltos al borrarse. Como en `Project`, solo
    /// significa algo en una lápida.
    public var sueltos: [UUID] = []

    public init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id        = try c.decodeIfPresent(UUID.self,   forKey: .id) ?? UUID()
        name      = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        icon      = try c.decodeIfPresent(String.self, forKey: .icon) ?? ""
        createdAt = try c.decodeIfPresent(Date.self,   forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self,   forKey: .updatedAt) ?? createdAt
        deletedAt = try c.decodeIfPresent(Date.self,   forKey: .deletedAt)
        sueltos   = try c.decodeIfPresent([UUID].self, forKey: .sueltos) ?? []
        position  = try c.decodeIfPresent(Double.self, forKey: .position) ?? 0
    }
}

extension Project {
    /// Orden total, por el mismo motivo que en `Item`.
    public static func byCreation(_ a: Project, _ b: Project) -> Bool {
        a.createdAt == b.createdAt
            ? a.id.uuidString < b.id.uuidString
            : a.createdAt < b.createdAt
    }

    /// El orden de la barra lateral: manual, y por creación al empatar.
    public static func byPosition(_ a: Project, _ b: Project) -> Bool {
        a.position == b.position ? byCreation(a, b) : a.position < b.position
    }

    /// Orden alfabético del idioma del usuario: respeta acentos y la ñ, que un
    /// `<` entre cadenas compara por su valor Unicode y coloca al final.
    public static func byName(_ a: Project, _ b: Project) -> Bool {
        let comparacion = a.name.localizedStandardCompare(b.name)
        return comparacion == .orderedSame ? byCreation(a, b) : comparacion == .orderedAscending
    }
}

extension Area {
    /// Orden total, por el mismo motivo que en `Item`.
    public static func byCreation(_ a: Area, _ b: Area) -> Bool {
        a.createdAt == b.createdAt
            ? a.id.uuidString < b.id.uuidString
            : a.createdAt < b.createdAt
    }

    public static func byPosition(_ a: Area, _ b: Area) -> Bool {
        a.position == b.position ? byCreation(a, b) : a.position < b.position
    }

    public static func byName(_ a: Area, _ b: Area) -> Bool {
        let comparacion = a.name.localizedStandardCompare(b.name)
        return comparacion == .orderedSame ? byCreation(a, b) : comparacion == .orderedAscending
    }
}

// MARK: - Perspectivas de la barra lateral

public enum Perspective: Hashable, CaseIterable {
    case inbox
    case today
    case upcoming
    case anytime
    case someday
    case completed
    case project(UUID)
    case area(UUID)
    case tag(String)
    /// Lo borrado que todavía se puede recuperar.
    ///
    /// Fuera de `allCases` a propósito: no es una de las listas fijas, solo
    /// aparece cuando tiene algo dentro. Una papelera vacía permanente en la
    /// barra lateral es un recordatorio diario de una cosa que no ha pasado.
    case papelera

    /// Las fijas, en el orden en que se muestran. Los proyectos van aparte.
    public static var allCases: [Perspective] { [.inbox, .today, .upcoming, .anytime, .someday, .completed] }

    public var title: String {
        switch self {
        case .inbox: String(localized: "Bandeja", comment: "Lista de la barra lateral: lo apuntado sin decidir")
        case .today: String(localized: "Hoy", comment: "Lista de la barra lateral")
        case .upcoming: String(localized: "Próximamente", comment: "Lista de la barra lateral: lo planificado para días siguientes")
        case .anytime: String(localized: "Cualquier momento", comment: "Lista de la barra lateral: lo que se puede hacer ya, sin hora")
        case .someday: String(localized: "Algún día", comment: "Lista de la barra lateral: lo aparcado")
        case .completed: String(localized: "Completadas", comment: "Lista de la barra lateral: tareas hechas")
        case .project: String(localized: "Proyecto", comment: "Título genérico de la vista de un proyecto (sustantivo)")
        case .area: String(localized: "Área", comment: "Título genérico de la vista de un área, grupo de proyectos")
        case .tag(let name): name
        case .papelera: String(localized: "Papelera", comment: "Lista de la barra lateral: lo eliminado")
        }
    }

    /// Símbolos monocromos, elegidos para no chocar con otros significados de
    /// la interfaz: un check para «Completadas» competiría con la casilla de
    /// completar, y una estrella se lee como «favorito», no como «hoy».
    public var symbol: String {
        switch self {
        case .inbox: "tray"
        case .today: "sun.max"
        case .upcoming: "calendar"
        case .anytime: "list.bullet"
        case .someday: "shippingbox"
        case .completed: "archivebox"
        case .project: "circle.dotted"
        case .area: "square.stack"
        case .tag: "tag"
        case .papelera: "trash"
        }
    }

    /// El icono propio de la lista (`tools/iconos.swift`), o uno del sistema
    /// donde Pauta no tiene propio. Los propios empiezan por `pauta.` y van en
    /// el catálogo `Iconos.xcassets` de cada paquete; se piden con
    /// `Image(icono:)`, que distingue unos de otros.
    public var icono: String {
        switch self {
        case .inbox: "pauta.bandeja"
        case .today: "pauta.hoy"
        case .upcoming: "pauta.proximamente"
        case .anytime: "pauta.cualquiermomento"
        case .someday: "pauta.algundia"
        case .completed: "pauta.completadas"
        case .project: "circle.dotted"
        case .area: "pauta.areas"
        case .tag: "pauta.etiqueta"
        case .papelera: "pauta.papelera"
        }
    }

    /// Dónde tiene sentido crear una tarea. En «Completadas» nacería ya hecha;
    /// en un área no habría a qué proyecto colgarla, porque lo que un área
    /// agrupa son proyectos.
    public var acceptsNewItems: Bool {
        switch self {
        case .completed, .area, .papelera: false
        default: true
        }
    }

    /// La lista de completadas no lleva contador: crece sin parar y no es una
    /// pendiente que haya que vigilar.
    public var showsCount: Bool {
        if case .completed = self { return false }
        return true
    }
}

/// Una fila de la papelera: una tarea, o una serie repetitiva entera, que se
/// enseña una vez con cuántas vueltas lleva dentro.
public struct BorradaEnPapelera: Identifiable {
    public let tarea: Item
    public let vueltas: Int
    public var id: UUID { tarea.id }
}

// MARK: - Vueltas previstas

/// Una vuelta de una repetitiva que todavía no existe: nacerá al completar la
/// anterior. Solo para enseñarla en `Próximamente` (`Store.vueltasPrevistas`).
public struct VueltaPrevista: Identifiable, Hashable {
    /// La tarea viva de la serie, de la que se copia lo que se enseña.
    public let tarea: Item
    /// El día que le tocará.
    public let dia: Date

    public init(tarea: Item, dia: Date) {
        self.tarea = tarea
        self.dia = dia
    }

    /// Estable mientras la serie no cambie: la tarea y el día.
    public var id: String { "\(tarea.id.uuidString)-\(Int(dia.timeIntervalSinceReferenceDate))" }

    /// La cuenta, sin almacén: la usa el almacén y la usa el widget, que lee
    /// los archivos por su cuenta.
    ///
    /// La misma que `Store.spawnNextOccurrence`: desde el día de la serie,
    /// después de hoy y del día que tiene ahora, sin pasar del fin. Así lo que
    /// se ve es lo que va a nacer. `enterradas` son las tareas borradas a mano:
    /// si la que nacería primero es una de ellas, no nace, y con ella se acaba
    /// la serie.
    public static func calcular(_ items: [Item], enterradas: Set<UUID>,
                                dias: Int = Store.diasDeVueltasPrevistas,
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
            guard !items.contains(where: { $0.spawnedFrom == item.id && !$0.isCompleted && $0.deletedAt == nil })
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
}

/// Un día de `Próximamente`: sus tareas y, detrás, las vueltas previstas.
public struct DiaDeProximamente: Identifiable {
    public let dia: Date
    public var tareas: [Item]
    public var previstas: [VueltaPrevista]
    public var id: Date { dia }
}
