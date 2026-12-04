import Foundation
import Observation
import UserNotifications

/// Si hay algo que avisar y el sistema no va a dejar.
///
/// Un aviso que no llega y no lo dice es peor que no tener avisos: la tarea
/// parece cubierta y no lo está. Esto es lo que permite que la interfaz lo
/// cuente en vez de callarse.
@Observable
@MainActor
public final class AvisoEstado {
    public static let shared = AvisoEstado()
    public private(set) var mudos = false
    private init() {}

    static func set(_ valor: Bool) { shared.mudos = valor }
}

/// Avisos del sistema para las tareas que tienen hora.
///
/// Una hora sin aviso no sería más que una etiqueta: la app tendría que estar
/// abierta y mirándose para que sirviera de algo. Con el aviso, la hora es lo
/// que dice ser.
///
/// Los avisos se **reconstruyen enteros** en cada cambio en vez de irse
/// añadiendo y quitando uno a uno. Es más trabajo por cambio y muchísimo menos
/// de lo que cuesta razonar sobre qué avisos quedaron pendientes de una tarea
/// que se completó, se movió de día, se borró o volvió de otro dispositivo.
/// Lo que la app quiere que pase cuando se toca un aviso. Lo rellena la app al
/// arrancar; vive aquí porque el delegado no tiene forma de alcanzarla.
///
/// **Lo que llega antes de que haya quien lo atienda se guarda.** Con la app
/// cerrada, tocar un aviso la arranca y el toque se entrega enseguida, antes de
/// que la interfaz haya dicho qué hacer con él. Antes se perdía: la app se
/// abría y no iba a ninguna parte. Ahora espera, y se atiende en cuanto se
/// instala lo que le toca.
@MainActor
public enum AvisoAcciones {
    public static var alAbrir: ((UUID) -> Void)? { didSet { atenderPendientes() } }
    /// Asíncronas porque en el teléfono se atienden sin abrir la app: el
    /// sistema espera a que terminen, y si volvieran antes de escribir, la app
    /// podría dormirse a medias.
    public static var alCompletar: ((UUID) async -> Void)? { didSet { atenderPendientes() } }
    public static var alAplazar: ((UUID, Int) async -> Void)? { didSet { atenderPendientes() } }
    /// El repaso no lleva tarea dentro: abre la app para decidir el día.
    public static var alRepasar: (() -> Void)? { didSet { atenderPendientes() } }

    enum Respuesta { case abrir(UUID), completar(UUID), aplazar(UUID, Int), repasar }
    private static var pendientes: [Respuesta] = []

    static func entregar(_ respuesta: Respuesta) async {
        if await !atender(respuesta) { pendientes.append(respuesta) }
    }

    /// Si había quien la atendiera.
    private static func atender(_ respuesta: Respuesta) async -> Bool {
        switch respuesta {
        case .abrir(let id):
            guard let alAbrir else { return false }
            alAbrir(id)
        case .completar(let id):
            guard let alCompletar else { return false }
            await alCompletar(id)
        case .aplazar(let id, let minutos):
            guard let alAplazar else { return false }
            await alAplazar(id, minutos)
        case .repasar:
            guard let alRepasar else { return false }
            alRepasar()
        }
        return true
    }

    private static func atenderPendientes() {
        guard !pendientes.isEmpty else { return }
        let cola = pendientes
        pendientes = []
        Task { for r in cola { await entregar(r) } }
    }
}

/// Delegado del centro de notificaciones.
///
/// Sin él no pasan dos cosas. La primera: **el aviso no se ve si Pauta está
/// delante**, porque el sistema lo silencia por defecto dando por hecho que ya
/// estás mirando la app — y en una app de tareas ese es justo el momento en que
/// más falta hace. La segunda: pulsarlo no hace nada.
///
/// Con los métodos de **respuesta** y no con sus versiones `async`, y la
/// respuesta siempre en el hilo principal. Con `async`, el sistema contestaba
/// al terminar desde un hilo cualquiera, y en el iPhone esa respuesta actualiza
/// la captura de la app, que UIKit solo admite en el principal: Pauta se
/// cerraba de golpe cada vez que se tocaba un aviso o uno de sus botones
/// (TestFlight 1.0.3 (46), `-[UIApplication _updateSnapshotAndStateRestoration…]`).
public final class AvisoDelegado: NSObject, UNUserNotificationCenterDelegate {
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        // Lo que hace falta se saca aquí: la respuesta no se lleva a otro hilo.
        let peticion = response.notification.request.identifier
        let accion = response.actionIdentifier
        nonisolated(unsafe) let terminar = completionHandler
        Task { @MainActor in
            await Self.atender(peticion: peticion, accion: accion)
            terminar()
        }
    }

    @MainActor
    static func atender(peticion: String, accion: String) async {
        if peticion == Repaso.identificador {
            await AvisoAcciones.entregar(.repasar)
            return
        }
        guard let id = UUID(uuidString: peticion) else { return }
        switch accion {
        case Avisos.accionCompletar:
            await AvisoAcciones.entregar(.completar(id))
        case Avisos.accionAplazar:
            await AvisoAcciones.entregar(.aplazar(id, Avisos.minutosAplazados))
        default:
            await AvisoAcciones.entregar(.abrir(id))
        }
    }
}

public enum Avisos {
    /// Identificadores de las acciones y de su categoría.
    static let accionCompletar = "completar"
    static let accionAplazar = "aplazar"
    static let categoria = "tarea"

    /// Cuánto aplaza el botón de aplazar. Diez minutos de fábrica: lo bastante
    /// para terminar lo que tenías entre manos y lo bastante poco para que
    /// aplazar no sea otra forma de perderlo de vista. Se cambia en los ajustes.
    @MainActor
    public static var minutosAplazados: Int { Ajustes.shared.minutosAplazados }

    nonisolated(unsafe) private static let delegado = AvisoDelegado()

    /// Se llama al arrancar, antes de que la app termine de lanzarse: puesto
    /// más tarde, el sistema ya habría entregado sin delegado los avisos que
    /// esperaban.
    @MainActor
    public static func hookUp() {
        guard let centro else { return }
        centro.delegate = delegado
        actualizarCategorias()
    }

    /// Vuelve a registrar los botones.
    ///
    /// Hace falta al cambiar los minutos de aplazamiento: el título del botón se
    /// congela al registrar la categoría, así que sin esto seguiría diciendo
    /// «Aplazar 10 min» y aplazando quince.
    @MainActor
    public static func actualizarCategorias() {
        guard let centro else { return }
        // Poder completar desde el propio aviso es lo que hace que una rutina
        // diaria no obligue a abrir la app para nada.
        // Y aplazar es lo que evita el descarte: un aviso que llega en mal
        // momento se quita de en medio con el gesto de siempre, y ese gesto se
        // lo lleva hasta mañana. Con el botón, «ahora no» deja de significar
        // «nunca».
        centro.setNotificationCategories([
            UNNotificationCategory(
                identifier: categoria,
                actions: [UNNotificationAction(identifier: accionCompletar,
                                               title: String(localized: "Completar", comment: "Botón del aviso de una tarea: marcarla como hecha"),
                                               options: []),
                          UNNotificationAction(identifier: accionAplazar,
                                               title: String(localized: "Aplazar \(minutosAplazados) min", comment: "Botón del aviso de una tarea: que vuelva a sonar dentro de unos minutos"),
                                               options: [])],
                intentIdentifiers: [])
        ])
    }

    /// Cuántos avisos se programan como mucho.
    ///
    /// El sistema descarta los que pasen de 64 por app, y sin un tope propio se
    /// perderían los primeros sin avisar de nada. Con 60 queda margen y se
    /// programan siempre los más cercanos, que son los que importan.
    static let tope = 60

    private static var centro: UNUserNotificationCenter? {
        // Sin bundle no hay centro de notificaciones, y pedirlo revienta el
        // proceso. Pasa al ejecutar el binario suelto, fuera del .app.
        guard Bundle.main.bundleIdentifier != nil else { return nil }
        return UNUserNotificationCenter.current()
    }

    public static func authorization() async -> UNAuthorizationStatus {
        guard let centro else { return .denied }
        return await centro.notificationSettings().authorizationStatus
    }

    /// Pide permiso. Devuelve si quedó concedido.
    ///
    /// `.badge` va desde la 0.3.8, para el globo del icono con las atrasadas. A
    /// quien ya había concedido los avisos **no se le vuelve a preguntar**: el
    /// sistema solo enseña el diálogo cuando no hay decisión tomada, así que su
    /// globo se queda apagado hasta que lo encienda a mano. Por eso existe
    /// `puedeGlobo`: la app lee el estado de verdad en vez de suponerlo, y lo
    /// dice donde se pueda arreglar.
    @discardableResult
    public static func request() async -> Bool {
        guard let centro else { return false }
        return (try? await centro.requestAuthorization(
            options: [.alert, .sound, .badge])) ?? false
    }

    /// Si el sistema deja poner el globo en el icono.
    ///
    /// Es un permiso aparte del de avisar, y puede estar apagado con los avisos
    /// concedidos. Se lee, no se supone.
    ///
    /// En el reloj no existe la pregunta —`badgeSetting` no está disponible en
    /// watchOS— y como el núcleo es el mismo, se responde que no en vez de no
    /// compilar allí.
    public static func puedeGlobo() async -> Bool {
        #if os(watchOS)
        return false
        #else
        guard let centro else { return false }
        return await centro.notificationSettings().badgeSetting == .enabled
        #endif
    }

    /// Lo que el sistema ya ha entregado y sigue en el centro de
    /// notificaciones. Es la única forma de comprobar que un aviso llegó de
    /// verdad: lo programado dice lo que va a pasar, no lo que pasó.
    public static func delivered() async -> [(id: String, titulo: String,
                                              subtitulo: String, cuando: Date)] {
        guard let centro else { return [] }
        return await centro.deliveredNotifications().map {
            (id: $0.request.identifier,
             titulo: $0.request.content.title,
             subtitulo: $0.request.content.subtitle,
             cuando: $0.date)
        }
    }

    /// Los botones que lleva cada categoría, tal como los tiene registrados el
    /// sistema. Que estén en el código no significa que estén puestos.
    public static func categories() async -> [(String, [String])] {
        guard let centro else { return [] }
        return await centro.notificationCategories()
            .map { ($0.identifier, $0.actions.map(\.title)) }
    }

    public static func pending() async -> [String] {
        guard let centro else { return [] }
        return await centro.pendingNotificationRequests().map(\.identifier)
    }

    /// Si este proceso ya pidió el permiso desde `reschedule`.
    nonisolated(unsafe) private static var yaSePidio = false

    /// Vuelve a programar todos los avisos a partir de las tareas.
    ///
    /// El permiso se pide aquí y solo cuando hay algo que avisar: preguntarlo al
    /// arrancar molestaría a quien no use horas, y no preguntarlo nunca dejaría
    /// los avisos mudos sin explicación.
    ///
    /// Pero **una vez por arranque**. En un aparato recién instalado con
    /// tareas en iCloud, cada tanda que llegaba volvía a reprogramar y a
    /// pedirlo, y esas peticiones se pisaban con el «Activar» de la tarjeta de
    /// bienvenida: el botón pasaba a «…» y volvía a «Activar» sin diálogo.
    public static func reschedule(_ items: [Item], now: Date = .now) async {
        guard let centro else { return }

        // El repaso primero, porque decide cuántos huecos quedan para tareas.
        let repaso = await Avisos.repasoPendiente(items, now: now)
        let pendientes = items
            .filter { $0.deletedAt == nil && !$0.isCompleted }
            .compactMap { item -> (Item, Date)? in
                guard let cuando = item.nextAlarm(after: now) else { return nil }
                return (item, cuando)
            }
            .sorted { $0.1 < $1.1 }
            .prefix(repaso == nil ? tope : tope - 1)

        centro.removeAllPendingNotificationRequests()
        guard !pendientes.isEmpty || repaso != nil else {
            await AvisoEstado.set(false)
            return
        }

        if !yaSePidio, await authorization() == .notDetermined {
            yaSePidio = true
            RegistroDeArranque.apuntar("permiso avisos: pedido al reprogramar")
            await request()
        }
        let permitido = await authorization() == .authorized
        await AvisoEstado.set(!permitido)
        guard permitido else { return }

        for (item, cuando) in pendientes {
            let contenido = UNMutableNotificationContent()
            contenido.title = item.title.isEmpty
                ? String(localized: "Sin título", comment: "Tarea que no tiene nombre")
                : item.title
            var explicacion: [String] = []
            // Cuando suena antes de la hora hay que decir cuánto falta, o
            // parecerá que la hora está mal puesta.
            if !item.isSnoozed(now: now), item.warnBefore != nil,
               let momento = item.nextOccurrence(after: now) {
                explicacion.append(Cuenta.restante(momento, now: cuando))
            }
            // Con fecha absoluta y no «hace tres días»: el aviso se escribe hoy
            // y puede sonar mañana, y entonces la cuenta ya no cuadraría.
            if item.daysLate > 0, let dia = item.day {
                let fecha = dia.formatted(.dateTime.day().month(.wide))
                explicacion.append(String(localized: "Pendiente desde el \(fecha)",
                                          comment: "Aviso de una tarea atrasada; el hueco es la fecha, «3 de mayo»"))
            }
            contenido.subtitle = explicacion.joined(separator: " · ")
            if !item.notes.isEmpty { contenido.body = item.notes }
            contenido.sound = .default
            contenido.categoryIdentifier = categoria

            // Lo de hoy y lo atrasado insiste cada día a su hora hasta que se
            // haga; lo de más adelante avisa el día que le toca y punto.
            //
            // La repetición es de la insistencia, no de la tarea repetitiva: una
            // serie avanza creando la sucesora al completar, y esa trae su
            // propio aviso. Un disparador diario atado a la serie seguiría
            // sonando después de que la serie hubiera acabado.
            let insiste = item.alarmInsists(now: now)
            let campos: Set<Calendar.Component> =
                insiste ? [.hour, .minute] : [.year, .month, .day, .hour, .minute]
            // Lo aplazado va por intervalo y no por calendario: un disparador de
            // calendario se cuenta al minuto, y aplazar diez minutos a y media y
            // treinta segundos daría un momento ya pasado —que no suena nunca—.
            let disparador: UNNotificationTrigger
            if item.isSnoozed(now: now) {
                disparador = UNTimeIntervalNotificationTrigger(
                    timeInterval: max(1, cuando.timeIntervalSince(now)), repeats: false)
            } else {
                disparador = UNCalendarNotificationTrigger(
                    dateMatching: Calendar.current.dateComponents(campos, from: cuando),
                    repeats: insiste)
            }
            let peticion = UNNotificationRequest(
                identifier: item.id.uuidString,
                content: contenido,
                trigger: disparador)
            try? await centro.add(peticion)
        }

        if let (cuando, resumen) = repaso {
            let contenido = UNMutableNotificationContent()
            contenido.title = resumen.titulo
            contenido.body = resumen.cuerpo
            contenido.sound = .default
            // Sin categoría: no lleva una tarea dentro, así que «Completar» no
            // tendría a qué aplicarse y «Aplazar» solo serviría para aplazar la
            // decisión, que es lo contrario de para lo que existe.
            let peticion = UNNotificationRequest(
                identifier: Repaso.identificador,
                content: contenido,
                trigger: UNCalendarNotificationTrigger(
                    dateMatching: Calendar.current.dateComponents(
                        [.year, .month, .day, .hour, .minute], from: cuando),
                    repeats: false))
            try? await centro.add(peticion)
        }
    }

    /// El repaso que toca, si toca alguno.
    ///
    /// **Uno solo y sin repetición**, aunque el repaso sea diario: el texto lleva
    /// las cuentas dentro, y un disparador repetitivo seguiría cantando las de
    /// hoy dentro de un mes. El siguiente se programa en cuanto algo cambia o
    /// cambia el día, que es lo que mantiene el texto verdadero.
    @MainActor
    static func repasoPendiente(_ items: [Item],
                                now: Date) -> (Date, Repaso.Resumen)? {
        guard let cuando = Repaso.proximo(hora: Repaso.hora, after: now) else { return nil }
        let resumen = Repaso.resumen(items, para: cuando)
        // Un repaso que dice «nada» enseña a ignorar los repasos.
        guard !resumen.vacio else { return nil }
        return (cuando, resumen)
    }
}
