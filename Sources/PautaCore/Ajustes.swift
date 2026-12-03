import Foundation
import Observation

/// Las preferencias de la app.
///
/// Hay pocas a propósito. Un ajuste por cada decisión de diseño convierte la app
/// en un panel de control y hace que todos los valores por defecto parezcan
/// arbitrarios; la lista de abajo es corta porque solo está lo que **cambia de
/// persona a persona**: a qué hora te viene bien el repaso, cuánto necesitas de
/// margen, cuánto es «un ratito» para ti, y cuánto sitio te sobra en la barra de
/// menús.
///
/// Lo que no está y no va a estar: el umbral de lo rancio, la ventana de la
/// cuenta atrás, la duración de una jornada contra la que medir el día. Son
/// juicios de la app, y volverlos ajustables sería pedirle al usuario que los
/// tome él sin darle con qué.
///
/// Se guarda en `UserDefaults` y no en la carpeta de datos: son preferencias de
/// **este Mac** —la hora a la que te levantas aquí, el sitio que te sobra en
/// esta pantalla— y no cosas que deban viajar con las tareas.
@Observable
@MainActor
public final class Ajustes {
    /// `var` y no `let` para que la maqueta pueda sustituirlo por uno de
    /// mentira antes de que nada lo use: `--demo` promete no tocar tus datos, y
    /// las preferencias son datos.
    public static var shared = Ajustes()

    /// Preferencias de usar y tirar, en su propio dominio y en blanco.
    public static func paraMaqueta() -> Ajustes {
        let nombre = "dev.jadrdev.pauta.maqueta"
        let d = UserDefaults(suiteName: nombre)!
        d.removePersistentDomain(forName: nombre)
        return Ajustes(defaults: d)
    }

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Tres casos y no dos: sin nada guardado va el de fábrica, el centinela
        // de apagado vuelve a `nil`, y cualquier otro es la hora elegida. Sin
        // esta traducción, apagarlo se leería como «las 23:59 menos un minuto».
        switch Ajustes.leer(defaults, .repaso) {
        case nil: repasoHora = Ajustes.repasoPorDefecto
        case Ajustes.apagado: repasoHora = nil
        case let guardada: repasoHora = guardada
        }
        margenPorDefecto = Ajustes.leer(defaults, .margen) ?? 0
        horaDeLaNoche = Ajustes.leer(defaults, .noche) ?? Hoy.horaDeLaNoche
        minutosAplazados = Ajustes.leer(defaults, .aplazar) ?? 10
        barraConCuenta = defaults.object(forKey: Clave.barra.rawValue) as? Bool ?? true
        avisarDeVersiones = defaults.object(forKey: Clave.avisarVersiones.rawValue) as? Bool ?? true
        // Dos enteros y no un objeto codificado: son dos números, y en las
        // preferencias del sistema se pueden leer y arreglar a mano si un día
        // alguien se deja el teclado en una combinación imposible.
        if let tecla = Ajustes.leer(defaults, .atajoTecla),
           let mods = Ajustes.leer(defaults, .atajoModificadores) {
            atajo = Atajo(tecla: tecla, modificadores: mods)
        } else {
            atajo = Atajo.porDefecto
        }
    }

    private enum Clave: String {
        case repaso = "repaso.hora"
        case margen = "aviso.margen"
        case noche = "noche.hora"
        case aplazar = "aviso.aplazar"
        case barra = "barra.cuenta"
        case atajoTecla = "atajo.tecla"
        case atajoModificadores = "atajo.modificadores"
        case avisarVersiones = "versiones.avisar"
        case ultimaMirada = "versiones.ultima"
    }

    /// El apagado se guarda como valor propio y no como ausencia: sin
    /// distinguirlos, apagar el repaso duraría hasta el siguiente arranque, que
    /// volvería a leer «no hay nada guardado» y lo daría por encendido.
    static let apagado = -1
    public static let repasoPorDefecto = 8 * 60 + 30

    private static func leer(_ d: UserDefaults, _ clave: Clave) -> Int? {
        d.object(forKey: clave.rawValue) as? Int
    }

    /// A qué hora suena el repaso, en minutos desde medianoche. `nil` = apagado.
    public var repasoHora: Int? {
        didSet {
            defaults.set(repasoHora.map { max(0, min(24 * 60 - 1, $0)) } ?? Ajustes.apagado,
                         forKey: Clave.repaso.rawValue)
        }
    }

    /// Minutos de antelación que se le ponen a una hora nueva. 0 = a la hora.
    ///
    /// Es un valor **inicial y no una regla**: se aplica al ponerle la hora a una
    /// tarea, y desde ahí la tarea manda. Si fuera una regla viva, cambiarlo
    /// reescribiría en silencio el margen de todas las tareas ya puestas.
    public var margenPorDefecto: Int {
        didSet { defaults.set(max(0, min(24 * 60, margenPorDefecto)),
                              forKey: Clave.margen.rawValue) }
    }

    /// A partir de qué hora va lo de **esta noche** en el reloj de Hoy, en
    /// minutos desde medianoche.
    ///
    /// Las ocho de fábrica, pero la noche no empieza a la misma hora para
    /// todos: quien cena a las siete y quien sale de trabajar a las nueve no
    /// leen igual «después». Es de este aparato, como el resto de estas
    /// preferencias: no cambia qué tarea es de la noche, solo dónde se ve.
    public var horaDeLaNoche: Int {
        didSet { defaults.set(max(0, min(24 * 60 - 1, horaDeLaNoche)),
                              forKey: Clave.noche.rawValue) }
    }

    /// Cuánto aplaza el botón de aplazar.
    public var minutosAplazados: Int {
        didSet { defaults.set(max(1, min(24 * 60, minutosAplazados)),
                              forKey: Clave.aplazar.rawValue) }
    }

    /// El atajo del alta rápida.
    ///
    /// Guardarlo es lo que permite que sea suyo y no mío: ⌃Espacio está bien
    /// hasta que choca con otra app, y entonces el usuario no tiene por qué
    /// quedarse sin atajo.
    public var atajo: Atajo {
        didSet {
            defaults.set(atajo.tecla, forKey: Clave.atajoTecla.rawValue)
            defaults.set(atajo.modificadores, forKey: Clave.atajoModificadores.rawValue)
        }
    }

    /// Si la barra de menús enseña la cuenta atrás además del icono.
    public var barraConCuenta: Bool {
        didSet { defaults.set(barraConCuenta, forKey: Clave.barra.rawValue) }
    }

    /// Si la app mira si hay versión nueva.
    ///
    /// Se puede apagar, y por eso existe el ajuste: una app que pregunta cosas
    /// por internet tiene que dejar decir que no. Es la única consulta de red
    /// que hace Pauta por su cuenta, y no manda nada — pregunta cuál es la
    /// última versión publicada y se calla.
    public var avisarDeVersiones: Bool {
        didSet { defaults.set(avisarDeVersiones, forKey: Clave.avisarVersiones.rawValue) }
    }

    /// Cuándo se miró por última vez, para no preguntar en cada arranque.
    public var ultimaMiradaDeVersiones: Date? {
        get { defaults.object(forKey: Clave.ultimaMirada.rawValue) as? Date }
        set { defaults.set(newValue, forKey: Clave.ultimaMirada.rawValue) }
    }

    /// Si toca mirar: una vez al día basta para algo que se publica cada varios
    /// días, y preguntar en cada arranque es gastar red de otro por costumbre.
    public func tocaMirarVersiones(ahora: Date = .now) -> Bool {
        guard avisarDeVersiones else { return false }
        guard let ultima = ultimaMiradaDeVersiones else { return true }
        return ahora.timeIntervalSince(ultima) >= 24 * 3600
    }

    /// Si ya está todo como venía de fábrica: entonces el botón de restaurar
    /// no tiene nada que hacer, y ofrecerlo es un botón que «no funciona».
    public var estaDeFabrica: Bool {
        repasoHora == Ajustes.repasoPorDefecto && margenPorDefecto == 0
            && minutosAplazados == 10 && avisarDeVersiones && barraConCuenta
            && atajo == Atajo.porDefecto && horaDeLaNoche == Hoy.horaDeLaNoche
    }

    /// Vuelve a dejarlo todo como venía de fábrica.
    ///
    /// Solo las preferencias: en el Mac, el atajo además hay que registrarlo
    /// en el sistema, y eso lo hace quien llama.
    public func restaurar() {
        repasoHora = Ajustes.repasoPorDefecto
        margenPorDefecto = 0
        minutosAplazados = 10
        avisarDeVersiones = true
        barraConCuenta = true
        atajo = Atajo.porDefecto
        horaDeLaNoche = Hoy.horaDeLaNoche
    }
}
