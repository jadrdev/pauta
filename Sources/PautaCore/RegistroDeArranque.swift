import Foundation
import os

/// Lo que tarda cada cosa en el arranque, para medirlo en un aparato de verdad.
///
/// Va al registro del sistema (categoría `arranque`) y, **solo en las
/// compilaciones de depuración**, también a `Library/Caches/arranque.log`
/// dentro de la app. Ese archivo se saca por cable con
/// `xcrun devicectl device copy from --domain-type appDataContainer
/// --domain-identifier dev.jadrdev.pauta --source Library/Caches/arranque.log`:
/// con iPadOS 17, el registro del aparato no llega al Mac por `idevicesyslog`.
public enum RegistroDeArranque {
    private static let log = Logger(subsystem: "dev.jadrdev.pauta", category: "arranque")

    public static func apuntar(_ texto: String) {
        log.notice("\(texto, privacy: .public)")
        #if DEBUG
        guard let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return }
        let archivo = cache.appendingPathComponent("arranque.log")
        let linea = "\(ISO8601DateFormatter().string(from: .now)) \(texto)\n"
        if let manejador = try? FileHandle(forWritingTo: archivo) {
            manejador.seekToEndOfFile()
            manejador.write(Data(linea.utf8))
            try? manejador.close()
        } else {
            try? Data(linea.utf8).write(to: archivo)
        }
        #endif
    }
}
