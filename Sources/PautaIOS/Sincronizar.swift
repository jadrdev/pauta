import Foundation
import UIKit
import PautaCore

/// Sincronizar con iCloud, cuando se pueda.
///
/// Vive aparte de la pantalla que lo ofrece porque se llama desde varios
/// sitios: al volver del fondo, al irse, al arrancar, en segundo plano, desde
/// los botones de un aviso y a mano desde los ajustes.
///
/// Desde la fase 4 del plan (docs/plan-cloudkit.md) es **solo CloudKit**: sube
/// lo pendiente y, si se pide, trae lo de los demás. El cruce con el contenedor
/// de archivos de iCloud, que leía cientos de archivos y tardaba unos quince
/// segundos en un iPad, se quitó cuando todos los aparatos llevaban CloudKit.
/// Lo que pasa con la app delante llega con los avisos silenciosos del
/// servidor (`SincroniaDelTelefono`).
///
/// Y siempre **puede no hacer nada**: sin cuenta de iCloud la app sigue con sus
/// datos como si nada.
@MainActor
enum Sincronizar {
    /// Si hay una sincronía en marcha.
    private static var sincronizando = false
    /// Si alguien pidió sincronizar mientras había una en marcha, y si alguno
    /// pidió también traer.
    private static var otraVez = false
    private static var otraVezTrayendo = false
    /// Quienes esperan a la que empezará cuando acabe la de ahora.
    private static var esperando: [CheckedContinuation<Void, Never>] = []

    /// Sincroniza, **de una en una**.
    ///
    /// Se pide desde muchos sitios, y en un arranque coinciden varios. Si llega
    /// una petición con otra en marcha no se lanza otra: se apunta, y al acabar
    /// se hace **una más** por todas las que llegaron —trayendo si alguna lo
    /// pidió—. Una y no ninguna, porque lo que las motivó pudo pasar después
    /// de que empezara la de ahora.
    static func conICloud(_ store: Store, traer: Bool = false) async {
        // La maqueta de las capturas no toca iCloud: llevaría sus tareas de
        // muestra a las de verdad.
        guard !Maqueta.activa else { return }
        if sincronizando {
            otraVez = true
            if traer { otraVezTrayendo = true }
            return await withCheckedContinuation { esperando.append($0) }
        }
        sincronizando = true
        await unaVez(store, traer: traer)
        while otraVez {
            let trayendo = otraVezTrayendo
            otraVez = false
            otraVezTrayendo = false
            let estos = esperando
            esperando = []
            await unaVez(store, traer: trayendo)
            for espera in estos { espera.resume() }
        }
        sincronizando = false
    }

    private static func unaVez(_ store: Store, traer: Bool) async {
        let nube = SincroniaDelTelefono.shared
        nube.enganchar(store)
        let empiezo = Date()
        await nube.sincronizar(traer: traer)
        RegistroDeArranque.apuntar(
            "sincronía: CloudKit \(String(format: "%.2f", Date().timeIntervalSince(empiezo))) s"
            + (traer ? ", trayendo" : ""))
    }
}
