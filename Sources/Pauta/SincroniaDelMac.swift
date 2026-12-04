import AppKit
import CloudKit
import PautaCore

/// La sincronía con CloudKit en el Mac (docs/plan-cloudkit.md).
///
/// `Sincronia` con `MotorCloudKit` sobre la carpeta local del Mac. Sube lo que
/// el almacén escribe, y trae lo de los demás **cada 5 segundos** y al volver a
/// primer plano: los avisos silenciosos de CloudKit no llegan al Mac (fase 0,
/// sin resolver), así que se pregunta en vez de esperar.
///
/// Hasta la fase 4 había aquí dos piezas más: la mudanza de la carpeta de antes
/// a esta, y la transición, que cruzaba sin parar con el contenedor de iCloud
/// mientras hubiera aparatos sin CloudKit. Con todos los aparatos ya en
/// CloudKit se quitaron.
@MainActor
enum SincroniaDelMac {
    private static var sincronia: Sincronia?
    private static var motor: MotorCloudKit?

    private static let claveEstado = "cloudkit.estado"

    /// Qué pasó la última vez, para `Pauta --cloudkit`.
    static var estado: String? { UserDefaults.standard.string(forKey: claveEstado) }

    private static func apuntar(_ texto: String) {
        UserDefaults.standard.set("\(Date.now.formatted(date: .abbreviated, time: .standard)) · \(texto)",
                                  forKey: claveEstado)
    }

    static func arrancar(_ store: Store) {
        conectar(store)
    }

    private static func conectar(_ store: Store) {
        let raiz = store.storageURL
        let estado = CarpetaDeDatos.estado(en: raiz)
        let s = Sincronia(raiz: raiz, estado: estado.appendingPathComponent("sincronia.json"))
        let m = MotorCloudKit(sincronia: s, carpeta: estado.appendingPathComponent("motor", isDirectory: true))
        store.alEscribir = { s.escrito($0) }
        store.alPurgar = { s.purgadas($0) }
        store.alAdjuntar = { s.adjuntoGuardado($0) }
        store.alPurgarAdjuntos = { s.adjuntosPurgados($0) }
        s.alTraer = { store.reload() }
        sincronia = s
        motor = m

        Task {
            await m.comprobarCuenta()
            apuntar("sincronizando · \(s.estado)")
            await traer()
        }
        // Cada 5 segundos mientras la app está abierta. Eran 15, y era lo que
        // más tardaba un cambio del iPhone en verse aquí. Preguntar sin
        // cambios es una petición pequeña, y solo con la app abierta.
        Task {
            while true {
                try? await Task.sleep(for: .seconds(5))
                await traer()
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in Task { @MainActor in await traer() } }
    }

    private static func traer() async {
        guard let motor else { return }
        // Lo que escribió otro almacén —una orden del terminal, por ejemplo—
        // sale con esta vuelta.
        sincronia?.recogerApuntes()
        do {
            try await motor.traer()
        } catch {
            apuntar("al traer: \(error.localizedDescription)")
        }
    }

    /// Para `Pauta --cloudkit`: la cuenta y el estado, desde el terminal.
    static var resumen: String {
        """
        carpeta: \(CarpetaDeDatos.delMac.path)
        cuenta: \(sincronia.map { "\($0.estado)" } ?? "sin conectar en este proceso")
        última vez: \(estado ?? "nada")
        """
    }

    #if DEBUG
    /// `Pauta --cloudkit-esquema`, solo en depuración: crea en el entorno de
    /// **desarrollo** los tipos `Item`, `Project` y `Area` con todos sus campos
    /// —`json`, `jsonAsset`, `updatedAt`, `deletedAt`—, subiendo un registro de
    /// muestra de cada forma y borrándolo después. En producción no se pueden
    /// crear tipos: se crean aquí y se publican desde la consola de CloudKit.
    static func crearEsquema() async throws {
        let base = CKContainer(identifier: MotorCloudKit.contenedor).privateCloudDatabase
        _ = try await base.modifyRecordZones(saving: [CKRecordZone(zoneID: Ficha.zona)], deleting: [])
        let temporal = FileManager.default.temporaryDirectory
        var registros: [CKRecord] = []
        for tipo in Ficha.Tipo.allCases {
            let lapida = Ficha(clave: .init(tipo, UUID()), json: Data("{}".utf8),
                               updatedAt: .now, deletedAt: .now)
            let grande = Ficha(clave: .init(tipo, UUID()),
                               json: Data(repeating: 32, count: Ficha.limiteEnElRegistro + 1000),
                               updatedAt: .now, deletedAt: nil)
            registros += [lapida.registro(temporal: temporal), grande.registro(temporal: temporal)]
        }
        _ = try await base.modifyRecords(saving: registros, deleting: [])
        _ = try await base.modifyRecords(saving: [], deleting: registros.map(\.recordID))
    }
    #endif
}
