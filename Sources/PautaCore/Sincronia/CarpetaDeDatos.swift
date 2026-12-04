import Foundation

/// Dónde viven los datos, y qué archivos lo son.
///
/// Lo que quedó de las mudanzas cuando se quitaron, en la fase 4 del plan de
/// CloudKit (docs/plan-cloudkit.md): el Mac guardó en iCloud Drive, luego en el
/// contenedor de iCloud de la app y desde la fase 2 en una carpeta local que
/// sincroniza CloudKit. Con todos los Mac ya en esa carpeta, las mudanzas y el
/// cruce con el contenedor sobraban.
public enum CarpetaDeDatos {
    /// La carpeta del almacén en el Mac: local, al lado de la de antes de
    /// iCloud (`Application Support/Pauta`) y no dentro, para no mezclarlas.
    public nonisolated static var delMac: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dev.jadrdev.pauta", isDirectory: true)
    }

    /// Dónde guarda la sincronía su estado: **dentro** del almacén, en una
    /// carpeta que no es de datos. Es de este aparato y no viaja.
    public nonisolated static func estado(en raiz: URL) -> URL {
        raiz.appendingPathComponent(".sincronia", isDirectory: true)
    }

    /// Si un nombre de archivo es de datos: el identificador del objeto y
    /// `.json`, nada más. Lo demás no es una tarea, aunque acabe en `.json`:
    /// una copia de conflicto de iCloud Drive (`<id> 2.json`) es la misma
    /// tarea otra vez, y leída salía repetida.
    public static func esDeDatos(_ nombre: String) -> Bool {
        guard nombre.hasSuffix(".json") else { return false }
        return UUID(uuidString: String(nombre.dropLast(5))) != nil
    }
}
