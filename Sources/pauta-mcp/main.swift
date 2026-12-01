import Foundation
import PautaCore
import PautaMCP

// `pauta-mcp`: Pauta para Claude. Va dentro de Pauta.app
// (`Contents/MacOS/pauta-mcp`) y lo arranca la app de Claude, que habla con él
// por la entrada y la salida estándar. Por la salida solo van mensajes del
// protocolo; lo demás, a la de errores, que es la que Claude guarda como
// registro.

/// Las preferencias de la app y no las de este ejecutable: dicen en qué
/// carpeta están las tareas y qué margen se pone a una hora nueva. Dentro del
/// paquete, el sistema ya toma la app por la suya y le da las de la app; y
/// pedir por su nombre las del propio paquete no vale, así que solo se piden
/// cuando corre fuera.
let appID = "dev.jadrdev.pauta"
let preferencias = Bundle.main.bundleIdentifier == appID
    ? UserDefaults.standard
    : UserDefaults(suiteName: appID) ?? .standard

/// `PAUTA_RAIZ` sirve para probarlo contra una carpeta de pruebas.
let raiz = ProcessInfo.processInfo.environment["PAUTA_RAIZ"].map { URL(fileURLWithPath: $0) }
    ?? Store.raizDelMac(preferencias)

func registro(_ texto: String) {
    FileHandle.standardError.write(Data("pauta-mcp: \(texto)\n".utf8))
}

let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

MainActor.assumeIsolated {
    registro("\(version), tareas en \(raiz.path)")
    if !Apuntes.hayQuienRecoja(en: raiz) {
        // Sin sincronía en esa carpeta, lo que se cree se queda en este Mac.
        registro("esta carpeta no sincroniza con CloudKit: lo que se cree no saldrá de este Mac")
    }
    let store = Store(root: raiz)
    let herramientas = HerramientasDePauta(store: store,
                                           margenInicial: Ajustes(defaults: preferencias).margenPorDefecto)
    let servidor = ServidorMCP(herramientas: herramientas, version: version)
    // Una línea, una respuesta, en orden. Las llamadas son de milisegundos, así
    // que atenderlas de una en una no hace esperar a nadie.
    while let linea = readLine(strippingNewline: true) {
        guard let respuesta = servidor.atender(linea) else { continue }
        FileHandle.standardOutput.write(Data((respuesta + "\n").utf8))
    }
}
