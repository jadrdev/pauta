import SwiftUI
import WidgetKit
import UserNotifications
import PautaCore

/// Pauta en el teléfono.
///
/// Comparte con el Mac todo el núcleo —modelo, almacén, consultas, avisos— y no
/// comparte una sola vista, a propósito. Un teléfono no se maneja como un Mac:
/// no hay barra lateral que quepa, no hay clic derecho, y la mano tapa media
/// pantalla.
@main
@MainActor
struct PautaIOSApp: App {
    @State private var store = Maqueta.activa ? Store.demo() : Store()
    @State private var agenda = Agenda()
    @UIApplicationDelegateAdaptor(DelegadoDeLaApp.self) private var delegado

    init() {
        // Antes de la interfaz: un aviso pulsado con la app cerrada se entrega
        // sin nadie que lo atienda si el delegado llega tarde.
        Avisos.hookUp()
        // Los botones del aviso, también aquí y no en una vista: iOS los
        // atiende en segundo plano, cuando puede no haber ninguna montada.
        AvisoAcciones.alCompletar = { await DesdeElAviso.completar($0) }
        AvisoAcciones.alAplazar = { await DesdeElAviso.aplazar($0, minutos: $1) }
        // Y la sesión con el reloj, que tarda en activarse: pedirla al arrancar
        // es lo que hace que el primer vistazo salga y no se quede esperando.
        EnlaceConElReloj.shared.activar()
        // El refresco en segundo plano se registra **aquí**: el sistema exige
        // que sea antes de que termine el lanzamiento, y desde una vista ya es
        // tarde. Su almacén es propio y no el de la interfaz, porque cuando el
        // sistema despierta la app no hay ninguna interfaz montada.
        RefrescoEnSegundoPlano.registrar {
            await RefrescoEnSegundoPlano.cruzarYAvisar()
        }
        // CloudKit, antes de la interfaz: si iOS despierta la app por un aviso
        // del servidor, no monta ninguna, y el motor tiene que estar.
        SincroniaDelTelefono.shared.arrancar()
    }

    var body: some Scene {
        WindowGroup {
            RaizView()
                .environment(store)
                .environment(agenda)
                .tint(Papel.accentInk)
        }
    }
}

/// Las pestañas.
///
/// Abajo y no en una tira arriba: es donde llega el pulgar, es un toque para
/// cambiar, y es lo que iOS entiende por «cambiar de sección» —una fila de
/// fichas arriba es un patrón de web, y en un teléfono se lee como un
/// navegador—.
///
/// Cuatro y no siete. Las tres que se usan a diario tienen su sitio fijo; el
/// resto —las listas de fondo, los proyectos, las áreas, las etiquetas— vive en
/// «Más», porque una barra de siete iconos no se lee: se adivina.
struct RaizView: View {
    @Environment(Store.self) private var store
    @Environment(Agenda.self) private var agenda
    @Environment(\.scenePhase) private var fase

    /// La pestaña que se ve. Deja de ser cosa del sistema porque ahora se puede
    /// llegar de fuera: un toque en el widget tiene que abrir **su** lista, no
    /// la última que quedara abierta.
    @State private var pestana = Pestana.hoy
    /// La tarea que pidió el widget, si pidió una.
    @State private var delEnlace: Item?
    /// Un pulso, no un interruptor: cada vez que suba, la lista abre la barra
    /// de apuntar. Con un booleano habría que acordarse de bajarlo, y dos
    /// toques seguidos en el widget no harían nada la segunda vez.
    @State private var pulsoApuntar = 0
    /// Vigila el contenedor de iCloud mientras la app está delante, para que
    /// un cambio hecho en otro aparato aparezca aquí sin tener que salir y
    /// volver.
    @State private var vigilante = VigilanteDeCarpeta()

    private enum Pestana: Hashable { case hoy, proximamente, bandeja, mas }

    /// La pestaña de arranque en la maqueta de las capturas.
    private static var pestanaDeMaqueta: Pestana? {
        switch Maqueta.vista {
        case "proximamente": .proximamente
        case "bandeja": .bandeja
        case "mas": .mas
        case "hoy": .hoy
        default: nil
        }
    }

    var body: some View {
        TabView(selection: $pestana) {
            ListaView(perspectiva: .today, pidenApuntar: pulsoApuntar)
                .tabItem { Label("Hoy", systemImage: "sun.max") }
                .tag(Pestana.hoy)
            ListaView(perspectiva: .upcoming)
                .tabItem { Label("Próximamente", systemImage: "calendar") }
                .tag(Pestana.proximamente)
            ListaView(perspectiva: .inbox)
                .tabItem { Label("Bandeja", systemImage: "tray") }
                .tag(Pestana.bandeja)
            MasView()
                .tabItem { Label("Más", systemImage: "ellipsis") }
                .tag(Pestana.mas)
        }
        // La tarea del enlace se abre **aquí arriba** y no dentro de la lista:
        // así da igual en qué pestaña estuvieras y no hay que llevar el enlace
        // a mano hasta el fondo de la vista que la enseña.
        .sheet(item: $delEnlace) { DetalleView(item: $0) }
        .task { if let p = Self.pestanaDeMaqueta { pestana = p } }
        .onOpenURL { url in
            switch Enlaces.destino(url) {
            case .hoy:
                pestana = .hoy
            case .proximamente:
                pestana = .proximamente
            case .bandeja:
                pestana = .bandeja
            case .apuntar:
                pestana = .hoy
                pulsoApuntar += 1
            case .tarea(let id):
                // Si ya no existe —se completó desde el Mac, se borró— se
                // aterriza en Hoy sin más: es donde estaba.
                pestana = .hoy
                delEnlace = store.items.first { $0.id == id && $0.deletedAt == nil }
            case .none:
                break
            }
        }
        // Al volver del fondo: el día pudo cambiar mientras la app dormía, y lo
        // que era «de hoy» pasó a ser atrasado.
        .onChange(of: fase) { _, nueva in
            // Al irse al fondo se deja de vigilar —sin nadie mirando no sirve
            // de nada— y se pide el siguiente despertar.
            guard nueva == .active else {
                vigilante.parar()
                RefrescoEnSegundoPlano.programar()
                // Y lo último que se hizo aquí sale hacia el Mac antes de
                // dormir. El sistema da unos segundos si se piden; sin
                // pedirlos, la app se congela a medio cruce.
                if nueva == .background { cruzarAntesDeDormir() }
                return
            }
            vigilante.empezar {
                // Sin recargar aparte: el cruce ya recarga cuando trae algo,
                // y recargar por costumbre en cada aviso de iCloud era
                // trabajo en el hilo principal por cada archivo que llegaba.
                Task { await Sincronizar.conICloud(store) }
            }
            store.reload()
            // El teléfono puede pasar días sin cerrarse del todo: la copia del
            // día se pide también al volver.
            store.copiaDelDia()
            // Al volver del fondo es cuando hace falta cruzar con el Mac: entre
            // dejar el teléfono y volver a cogerlo es cuando se ha estado
            // delante del otro aparato. Sin iCloud no hace nada, y
            // nunca en el hilo principal: son archivos, y algunos hay que
            // bajarlos. Y se trae lo de CloudKit: un aviso silencioso pudo no
            // llegar con la app dormida.
            Task { await Sincronizar.conICloud(store, traer: true) }
            // Los eventos se releen a la fuerza: pudo aceptarse una invitación
            // o moverse una reunión mientras la app dormía, y el día que se
            // enseña ya no sería el de verdad.
            Task {
                if !Maqueta.activa { await Avisos.reschedule(store.items) }
                await agenda.load(force: true)
            }
        }
        .task(id: store.items) {
            // Un segundo de espera, como en el Mac: escribir un título cambia
            // las tareas en cada tecla.
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            // La maqueta no toca nada de fuera: reprogramar borra los avisos
            // pendientes, y serían los de verdad cambiados por los de muestra.
            guard !Maqueta.activa else { return }
            await Avisos.reschedule(store.items)
            avisarAFuera()
            // Lo cambiado aquí sale hacia el Mac al momento, y no la próxima
            // vez que se abra la app: antes una fecha cambiada en el teléfono
            // se quedaba en el teléfono hasta entonces, y en el Mac parecía
            // que no se había guardado. Si el cruce trae algo, recarga y este
            // bloque vuelve a correr, pero el segundo cruce ya no mueve nada.
            await Sincronizar.conICloud(store)
        }
        .task {
            // También al arrancar en frío: apoyarse solo en el cambio de fase
            // deja el primer cruce a merced de si el sistema pasa por
            // «inactiva» antes de «activa». Cruzar dos veces no hace nada, así
            // que sobra pedirlo dos veces y falta no pedirlo ninguna.
            SincroniaDelTelefono.shared.enganchar(store)
            await Sincronizar.conICloud(store, traer: true)
            // La copia de seguridad del día, si aún no está.
            store.copiaDelDia()
            // Se avisa a fuera **aquí también**, no solo en el bloque de
            // arriba.
            //
            // Ese bloque espera un segundo y se reinicia con cada cambio del
            // almacén; al arrancar hay una ráfaga —recargar, cruzar con el Mac—
            // y entre cancelación y cancelación no llegaba a ejecutarse nunca.
            // Comprobado en el registro del simulador: cero recargas del widget
            // en un arranque entero, y el reloj esperando un vistazo que no
            // salía.
            avisarAFuera()
            // También al arrancar en frío: el cambio de fase no siempre pasa por
            // «activa» cuando la app se abre de cero, y apoyarse solo en él deja
            // la primera sesión sin vigilante.
            vigilante.empezar {
                // Sin recargar aparte: el cruce ya recarga cuando trae algo,
                // y recargar por costumbre en cada aviso de iCloud era
                // trabajo en el hilo principal por cada archivo que llegaba.
                Task { await Sincronizar.conICloud(store) }
            }
            RefrescoEnSegundoPlano.programar()
            // Y quién atiende lo que pida el reloj, que hasta ahora solo
            // recibía. Se instala aquí porque el almacén vive en la vista: el
            // enlace no guarda ninguno a propósito.
            // Tocar el aviso abre **su** tarea, como un toque en el widget; y
            // el repaso abre Hoy, que es donde se decide el día. Antes el
            // teléfono no sabía qué hacer con el toque y se abría donde
            // estuviera. Si el toque llegó con la app cerrada, estaba
            // esperando y se atiende ahora.
            AvisoAcciones.alAbrir = { id in
                pestana = .hoy
                delEnlace = store.items.first { $0.id == id && $0.deletedAt == nil }
            }
            AvisoAcciones.alRepasar = { pestana = .hoy }
            EnlaceConElReloj.shared.obedecer = { orden in
                switch orden {
                case .completar(let tarea):
                    // Solo se avisa a fuera si cambió algo: una orden repetida
                    // —el sistema reintenta— no tiene por qué mover nada.
                    if store.completar(tarea) { avisarAFuera() }
                case .apuntar(let texto):
                    // Lo dictado en la muñeca. Por el mismo camino que el campo
                    // de escribir, que es quien ya sabe partir líneas y
                    // descartar lo que queda en blanco.
                    if !store.addItems(from: texto, in: .inbox).isEmpty {
                        avisarAFuera()
                    }
                case .refrescar:
                    // El reloj no sabe si lo que tiene sigue valiendo, así que
                    // lo pregunta. Se relee del disco antes de contestar: puede
                    // haber cambiado algo desde otro sitio mientras esta app
                    // dormía, y mandarle lo que había en memoria sería
                    // contestarle con lo mismo que él ya tenía.
                    store.reload()
                    WidgetCenter.shared.reloadAllTimelines()
                    // Por mensaje y no solo por contexto: el que pregunta suele
                    // ser un reloj que no tiene el contexto, y el contexto no se
                    // reenvía cuando no ha cambiado.
                    EnlaceConElReloj.shared.responder(
                        Vistazo.de(store.items, proyectos: store.projects,
                                   limite: Vistazo.limitePublicado))
                }
            }
            // El atajo de Siri, que escribe en la carpeta por su
            // cuenta: sin esto, apuntar con la app delante no cambiaría nada en
            // pantalla hasta salir y volver, que es justo cuando parece que se
            // perdió. Este bucle no termina, y va el último a propósito.
            for await _ in NotificationCenter.default
                .notifications(named: .pautaApuntadoDesdeFuera).map({ _ in () }) {
                store.reload()
            }
        }
    }

    private func cruzarAntesDeDormir() {
        let permiso = UIApplication.shared.beginBackgroundTask(withName: "cruzar")
        Task {
            await Sincronizar.conICloud(store)
            UIApplication.shared.endBackgroundTask(permiso)
        }
    }

    /// Lo que hay que contarle a lo que vive fuera de la app: el widget y el
    /// reloj. Los dos enseñan el mismo vistazo y ninguno se entera por su
    /// cuenta.
    private func avisarAFuera() {
        // Las tareas de muestra no salen al widget, al reloj ni al globo.
        guard !Maqueta.activa else { return }
        let vistazo = Vistazo.de(store.items, proyectos: store.projects,
                                 limite: Vistazo.limitePublicado)
        // El widget, que si no se enteraría cuando el sistema quisiera:
        // completar algo y verlo seguir ahí media hora es lo que hace que un
        // widget deje de creerse.
        WidgetCenter.shared.reloadAllTimelines()
        // Y el reloj. Sin reloj emparejado no hace nada.
        EnlaceConElReloj.shared.publicar(vistazo)
        // Y el globo del icono, del mismo vistazo: las tres cosas cuentan lo
        // mismo porque cuentan lo mismo, no porque coincidan.
        //
        // A diferencia del Mac, aquí el globo lo pone el sistema y sobrevive a
        // cerrar la app — que es justo cuando sirve. El precio es que necesita
        // permiso, y quien concedió los avisos antes de la 0.3.8 lo tiene
        // apagado hasta que lo encienda: se lo dice la pantalla de ajustes.
        Task { try? await UNUserNotificationCenter.current()
            .setBadgeCount(vistazo.atrasadas) }
    }

}
