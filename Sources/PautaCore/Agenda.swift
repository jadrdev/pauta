import Foundation
import EventKit
import Observation
import os

/// Un evento del calendario, tal como lo enseña Pauta.
///
/// Es una copia de lectura y **no se guarda nunca**. Si los eventos entraran en
/// el almacén acabarían escritos en la carpeta como copias del calendario de
/// verdad, y dos copias de lo mismo terminan discrepando: se edita el evento
/// fuera y aquí queda la versión vieja para siempre. La fuente es el calendario;
/// esto es lo que se lee de él cada vez.
public struct Evento: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let start: Date
    public let end: Date
    public let isAllDay: Bool
    public let calendarName: String
    public let color: RGB?

    public init(id: String, title: String, start: Date, end: Date,
                isAllDay: Bool, calendarName: String, color: RGB?) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.calendarName = calendarName
        self.color = color
    }

    /// «9:00 – 10:30», o solo la hora de inicio si no dura nada.
    public var timeLabel: String {
        if isAllDay { return String(localized: "Todo el día", comment: "Horario de un evento que dura el día entero") }
        let desde = start.formatted(.dateTime.hour().minute())
        guard end > start else { return desde }
        return "\(desde) – \(end.formatted(.dateTime.hour().minute()))"
    }

    public func hasPassed(_ now: Date = .now) -> Bool { !isAllDay && end <= now }
}

/// El color del calendario, ya en sRGB. Se guarda descompuesto y no como
/// `CGColor` para que `PautaCore` siga sin saber nada de dibujar.
public struct RGB: Hashable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// Una fila del día: lo que hay que hacer y lo que ya está comprometido.
public enum FilaDelDia: Identifiable, Hashable {
    case tarea(Item)
    case evento(Evento)
    /// La tarea y el evento que son lo mismo, en una fila: la de la tarea, que
    /// es la que se tacha, con el horario del evento.
    case juntos(Evento, Item)

    public var id: String {
        switch self {
        case .tarea(let item): "t:\(item.id.uuidString)"
        case .evento(let evento): "e:\(evento.id)"
        case .juntos(let evento, let item): "j:\(evento.id):\(item.id.uuidString)"
        }
    }
}

/// Los eventos de hoy, leídos del calendario del sistema.
///
/// Van como fuente aparte y se mezclan **solo en la vista**. Al revés —escribir
/// las tareas de Pauta como eventos del calendario— sería mala idea: duplicaría
/// cada tarea en dos sitios que se editan por separado y hay que reconciliar.
@Observable
@MainActor
public final class Agenda {
    public private(set) var eventos: [Evento] = []
    /// El permiso del calendario, **observable**.
    ///
    /// `Agenda.authorization` pregunta al sistema cada vez, pero una vista no
    /// se entera de que la respuesta cambió: solo se redibujaba si cambiaba
    /// otra cosa. Al conceder el permiso se releían los eventos, y si ese día
    /// no había ninguno no cambiaba nada y la franja de «Mostrar los eventos del
    /// calendario» se quedaba pegada. Esto se pone al día al pedirlo y en cada
    /// lectura —que también se hace al volver a la app, por si se cambió en
    /// los ajustes del sistema—.
    public private(set) var permiso: EKAuthorizationStatus = Agenda.authorization
    /// El día que se está enseñando, para no releer sin motivo.
    private var diaCargado: Date?

    private let ek = EKEventStore()
    private let log = Logger(subsystem: "dev.jadrdev.pauta", category: "calendario")
    /// El testigo del observador, en una caja. `deinit` no puede entrar en el
    /// actor principal y una propiedad observable no admite `nonisolated`, así
    /// que la caja —que sí es constante— es lo que permite soltarlo al morir en
    /// vez de dejarlo avisando al vacío.
    @ObservationIgnored private let testigo = Testigo()

    private final class Testigo: @unchecked Sendable {
        var valor: (any NSObjectProtocol)?
    }

    public init() {
        // El calendario cambia por fuera —se acepta una invitación, se mueve una
        // reunión— y la lista tiene que enterarse sin reabrir la app.
        testigo.valor = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: ek, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let dia = self.diaCargado else { return }
                await self.load(dia, force: true)
            }
        }
    }

    deinit {
        if let valor = testigo.valor { NotificationCenter.default.removeObserver(valor) }
    }

    /// El permiso del calendario, tal como está **de verdad**.
    ///
    /// No basta con preguntarle al sistema. Justo después de contestar al
    /// diálogo, `EKEventStore.authorizationStatus` sigue diciendo «sin
    /// preguntar» en ese proceso hasta que la app se reabre. Así un probador con
    /// la app recién instalada concedía el calendario, la tarjeta de bienvenida
    /// seguía ofreciéndolo, y al volver a pulsar ya no salía diálogo —ya estaba
    /// contestado—: atascado en la bienvenida. Reproducido en el simulador; al
    /// reabrir, el permiso aparecía concedido.
    ///
    /// Así que la respuesta del diálogo se recuerda en el proceso y manda
    /// mientras el sistema diga «sin preguntar». Si el sistema dice otra cosa
    /// —denegado en los ajustes, por ejemplo—, manda el sistema.
    public static var authorization: EKAuthorizationStatus {
        let sistema = EKEventStore.authorizationStatus(for: .event)
        guard sistema == .notDetermined, let respuesta = respuestaDelDialogo else { return sistema }
        return respuesta ? .fullAccess : .denied
    }

    /// Lo que se contestó al diálogo en este proceso, si se contestó.
    nonisolated(unsafe) static var respuestaDelDialogo: Bool?

    public static var isAuthorized: Bool {
        authorization == .fullAccess
    }

    @discardableResult
    public func requestAccess() async -> Bool {
        defer { permiso = Agenda.authorization }
        do {
            let granted = try await ek.requestFullAccessToEvents()
            Agenda.respuestaDelDialogo = granted
            if !granted { log.notice("acceso al calendario no concedido") }
            return granted
        } catch {
            log.error("no se pudo pedir acceso al calendario: \(error.localizedDescription)")
            return false
        }
    }

    /// Lee los eventos de un día. Sin permiso deja la lista vacía y no insiste.
    public func load(_ day: Date = .now, force: Bool = false) async {
        let inicio = Calendar.current.startOfDay(for: day)
        let antes = permiso
        if permiso != Agenda.authorization { permiso = Agenda.authorization }
        // Un almacén de EventKit creado antes de tener permiso no ve eventos
        // aunque ya lo tenga: Apple pide reiniciarlo. Sin esto, recién
        // concedido, Hoy seguía sin eventos hasta reabrir la app.
        if antes != .fullAccess && permiso == .fullAccess { ek.reset() }
        guard force || diaCargado != inicio else { return }
        diaCargado = inicio

        guard Agenda.isAuthorized else {
            if !eventos.isEmpty { eventos = [] }
            return
        }
        guard let fin = Calendar.current.date(byAdding: .day, value: 1, to: inicio) else { return }

        let predicado = ek.predicateForEvents(withStart: inicio, end: fin, calendars: nil)
        let leidos = ek.events(matching: predicado)
            .filter { $0.status != .canceled }
            .map(Agenda.convertir)
            .sorted(by: Agenda.antes)
        let unicos = Agenda.sinRepetir(leidos)
        if unicos != eventos { eventos = unicos }
    }

    /// Vacía la lista, para cuando se deja de mirar el día.
    public func clear() {
        diaCargado = nil
        if !eventos.isEmpty { eventos = [] }
    }

    /// Eventos inventados para la maqueta. No tocan el calendario del sistema
    /// ni piden permiso: `--demo` sirve para mirar el diseño, no los datos.
    public func seedForDemo() {
        let cal = Calendar.current
        let base = cal.startOfDay(for: .now)
        func e(_ titulo: String, _ desde: Int, _ minutos: Int,
               _ agenda: String, _ color: RGB, todoElDia: Bool = false) -> Evento {
            let inicio = cal.date(byAdding: .minute, value: desde, to: base) ?? base
            return Evento(id: titulo, title: titulo, start: inicio,
                          end: inicio.addingTimeInterval(TimeInterval(minutos * 60)),
                          isAllDay: todoElDia, calendarName: agenda, color: color)
        }
        eventos = [
            e(String(localized: "Día de la Cruz", comment: "Evento de ejemplo de la maqueta"), 0, 24 * 60,
              String(localized: "Festivos", comment: "Calendario de ejemplo de la maqueta"),
              RGB(red: 0.95, green: 0.61, blue: 0.16), todoElDia: true),
            e(String(localized: "Reunión de equipo", comment: "Evento de ejemplo de la maqueta"), 10 * 60, 60,
              String(localized: "Trabajo", comment: "Calendario de ejemplo de la maqueta"),
              RGB(red: 0.30, green: 0.55, blue: 0.95)),
            e(String(localized: "Comida con Ana", comment: "Evento de ejemplo de la maqueta"), 14 * 60, 90,
              String(localized: "Personal", comment: "Calendario de ejemplo de la maqueta"),
              RGB(red: 0.36, green: 0.78, blue: 0.45)),
            e(String(localized: "Fisioterapeuta", comment: "Evento de ejemplo de la maqueta"), 18 * 60 + 30, 45,
              String(localized: "Personal", comment: "Calendario de ejemplo de la maqueta"),
              RGB(red: 0.36, green: 0.78, blue: 0.45)),
        ]
    }

    /// Un evento que llega repetido de varios calendarios, una sola vez.
    ///
    /// Pasa con los festivos: cada calendario de festivos suscrito —el de la
    /// cuenta de iCloud, el de Google, el del trabajo— trae su «Día de la
    /// Hispanidad», y Hoy enseñaba cuatro filas iguales con rayas de colores
    /// distintos. Es el mismo evento si se llama igual —sin mayúsculas ni
    /// tildes— y ocupa lo mismo: el mismo día si es de todo el día, la misma
    /// hora de inicio y de fin si no. Se queda el primero.
    ///
    /// Dos eventos que coinciden en hora pero se llaman distinto siguen siendo
    /// dos: «Fiesta Nacional de España» no se junta con «Día de la Hispanidad»
    /// aunque sean el mismo día. Adivinar sinónimos acabaría juntando dos
    /// reuniones distintas.
    static func sinRepetir(_ eventos: [Evento], calendar: Calendar = .current) -> [Evento] {
        var vistos = Set<String>()
        return eventos.filter { e in
            let titulo = e.title.folding(options: [.caseInsensitive, .diacriticInsensitive],
                                         locale: .current)
                .trimmingCharacters(in: .whitespaces)
            let cuando = e.isAllDay
                ? "dia:\(calendar.startOfDay(for: e.start).timeIntervalSince1970)"
                : "\(e.start.timeIntervalSince1970)-\(e.end.timeIntervalSince1970)"
            return vistos.insert(titulo + "|" + cuando).inserted
        }
    }

    static func antes(_ a: Evento, _ b: Evento) -> Bool {
        if a.isAllDay != b.isAllDay { return a.isAllDay }
        return a.start == b.start ? a.title < b.title : a.start < b.start
    }

    private static func convertir(_ e: EKEvent) -> Evento {
        Evento(id: e.eventIdentifier ?? UUID().uuidString,
               title: (e.title ?? "").isEmpty
                   ? String(localized: "Sin título", comment: "Evento del calendario que no tiene nombre")
                   : e.title,
               start: e.startDate,
               end: e.endDate,
               isAllDay: e.isAllDay,
               calendarName: e.calendar?.title ?? "",
               color: e.calendar?.cgColor.flatMap(RGB.init(cgColor:)))
    }

    /// Mezcla las tareas del día con los eventos, en el orden en que se lee un
    /// día: primero lo de todo el día, luego lo que tiene hora —da igual si es
    /// evento o tarea— y por último lo que no tiene hora, en su orden manual.
    ///
    /// Los eventos no se cuelan en el orden manual: no son tuyos, no se
    /// reordenan, y una reunión a las diez es a las diez.
    public static func filas(tareas: [Item], eventos: [Evento], momento: Date = .now,
                             noche: Int = Hoy.horaDeLaNoche) -> [FilaDelDia] {
        let (conHora, sinHora) = dia(tareas: tareas, eventos: eventos, momento: momento, noche: noche)
        return conHora + sinHora.map(FilaDelDia.tarea)
    }

    /// El día en sus dos tramos, para quien quiera tratarlos distinto.
    ///
    /// Arriba lo que tiene hora —eventos y tareas mezclados, por reloj— y abajo
    /// lo que no la tiene. La lista del Mac agrupa por proyecto el segundo tramo
    /// y deja el primero en paz: ahí el criterio es qué va antes, y un proyecto
    /// metido en medio se llevaría por delante lo único que ese tramo dice.
    ///
    /// Lo que pusiste para **esta noche** va en el tramo del reloj y no abajo:
    /// a la hora `noche` (la de los ajustes), después de todo lo que empieza antes y antes
    /// de lo que empieza a esa hora o más tarde. No tiene hora, pero tiene
    /// sitio en el día, y Hoy se lee en el orden en que va a ocurrir.
    public static func dia(tareas: [Item], eventos: [Evento], momento: Date = .now,
                           noche minutosDeLaNoche: Int = Hoy.horaDeLaNoche)
    -> (conHora: [FilaDelDia], sinHora: [Item]) {
        let todoElDia = eventos.filter(\.isAllDay).map(FilaDelDia.evento)

        var conHora: [(Date, FilaDelDia)] = eventos
            .filter { !$0.isAllDay }
            .map { ($0.start, .evento($0)) }
        let cal = Calendar.current
        // Medio segundo antes de la hora: lo que empieza justo a esa hora va
        // detrás, que esto es «a partir de entonces», no «a las ocho en punto».
        let noche = cal.date(byAdding: .minute, value: minutosDeLaNoche,
                             to: cal.startOfDay(for: momento))?.addingTimeInterval(-0.5)
        var deNoche: Set<UUID> = []
        for tarea in tareas {
            if tarea.esDeNoche(momento), let noche {
                conHora.append((noche, .tarea(tarea)))
                deNoche.insert(tarea.id)
                continue
            }
            guard let minutos = tarea.timeOfDay else { continue }
            let base = Calendar.current.startOfDay(for: tarea.when ?? .now)
            let momento = Calendar.current.date(byAdding: .minute, value: minutos, to: base) ?? base
            // Si es el mismo evento apuntado como tarea, ocupa su fila. Cada
            // evento se junta con una sola tarea: la primera, que es la de
            // más prioridad.
            if let i = conHora.firstIndex(where: { hora, fila in
                guard case .evento(let evento) = fila else { return false }
                return abs(hora.timeIntervalSince(momento)) < 60
                    && MismaCosa.titulos(evento.title, tarea.title)
            }), case .evento(let evento) = conHora[i].1 {
                conHora[i].1 = .juntos(evento, tarea)
                continue
            }
            conHora.append((momento, .tarea(tarea)))
        }
        // Estable: a igual hora se respeta el orden en que venían, que para las
        // tareas es su prioridad manual.
        let ordenadas = conHora.enumerated()
            .sorted { $0.element.0 == $1.element.0 ? $0.offset < $1.offset
                                                  : $0.element.0 < $1.element.0 }
            .map(\.element.1)

        return (todoElDia + ordenadas,
                tareas.filter { $0.timeOfDay == nil && !deNoche.contains($0.id) })
    }
}

extension RGB {
    /// Pasa un color de calendario a sRGB. Puede venir en otro espacio, y
    /// leerle las componentes tal cual daría colores equivocados.
    init?(cgColor: CGColor) {
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let convertido = cgColor.converted(to: sRGB, intent: .defaultIntent, options: nil),
              let c = convertido.components, c.count >= 3
        else { return nil }
        self.init(red: Double(c[0]), green: Double(c[1]), blue: Double(c[2]))
    }
}
