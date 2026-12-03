// Los iconos propios de Pauta, como símbolos de SF Symbols de dos capas.
//
//   swift tools/iconos.swift            rehace Resources/iconos/Iconos.xcassets
//
// Se dibujan aquí, en código, y no en un editor: una rejilla de 24, trazo de 2
// con los extremos y las esquinas redondos, y dos capas —«primary», la tinta, y
// «secondary», el verde—. Así se rehacen todos a la vez si un día cambia el
// trazo o el tamaño, y se puede leer qué es cada uno.
//
// El diseño parte de unos dibujos del autor (hechos con ChatGPT, en
// docs/iconos-boceto-claro.png y docs/iconos-boceto-oscuro.png): trazo en
// tinta y un detalle en verde. Los símbolos del sistema pintados en dos colores
// no daban eso —el verde cae donde Apple decide—, por eso son propios. Siguen
// siendo símbolos: escalan con el texto, cambian solos en modo oscuro y valen
// en los widgets. En la interfaz se piden con `Image(icono:)` y se pintan con
// `.dosTintas(tinta, acento)`.
//
// CoreGraphics hace el trabajo fino: `copy(strokingWithWidth:)` convierte cada
// trazo en su contorno, y `union`/`subtracting` los juntan o los recortan.

import Foundation
import CoreGraphics

/// De la rejilla de 24 a las unidades de la plantilla. 4,9 deja los iconos del
/// mismo tamaño que los del sistema al lado del texto (medido: 40 puntos frente
/// a 42 de `sun.max` a 34 pt; con 3,8 salían un 25 % más pequeños).
let escala: CGFloat = 4.9
/// Cuánto baja el icono por debajo de la línea base, en unidades de plantilla.
let bajada: CGFloat = 13
let trazo: CGFloat = 2

// MARK: - Piezas

func trazado(_ p: CGPath) -> CGPath {
    p.copy(strokingWithWidth: trazo, lineCap: .round, lineJoin: .round, miterLimit: 10)
}

func circulo(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r), transform: nil)
}

func linea(_ puntos: [(CGFloat, CGFloat)], cerrada: Bool = false) -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: puntos[0].0, y: puntos[0].1))
    for q in puntos.dropFirst() { p.addLine(to: CGPoint(x: q.0, y: q.1)) }
    if cerrada { p.closeSubpath() }
    return p
}

func caja(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
}

func unir(_ caminos: [CGPath]) -> CGPath {
    var total = caminos[0].normalized()
    for c in caminos.dropFirst() { total = total.union(c) }
    return total
}

/// Un camino con curvas, escrito como en SVG pero en la rejilla de 24.
func camino(_ pasos: (CGMutablePath) -> Void) -> CGPath {
    let p = CGMutablePath()
    pasos(p)
    return p
}

func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

struct Icono {
    let nombre: String
    /// La capa de tinta: el trazo.
    let tinta: CGPath?
    /// La capa verde: el detalle.
    let verde: CGPath?
}

// MARK: - Los iconos

var iconos: [Icono] = []

// Hoy: el sol en verde, los rayos en tinta.
iconos.append({
    var rayos: [CGPath] = []
    for i in 0..<8 {
        let a = CGFloat(i) * .pi / 4
        rayos.append(trazado(linea([(12 + cos(a) * 7.8, 12 + sin(a) * 7.8),
                                    (12 + cos(a) * 10.2, 12 + sin(a) * 10.2)])))
    }
    return Icono(nombre: "pauta.hoy", tinta: unir(rayos), verde: circulo(12, 12, 4.7))
}())

// Próximamente: el calendario; los días en verde.
iconos.append({
    let marco = trazado(caja(3, 4.6, 18, 16.4, 3.2))
    let cabecera = trazado(linea([(3.5, 9.2), (20.5, 9.2)]))
    let anillas = [trazado(linea([(8, 2.6), (8, 6.4)])), trazado(linea([(16, 2.6), (16, 6.4)]))]
    var dias: [CGPath] = []
    for y in [13.4, 17.2] as [CGFloat] { for x in [8, 12, 16] as [CGFloat] { dias.append(circulo(x, y, 1.25)) } }
    return Icono(nombre: "pauta.proximamente", tinta: unir([marco, cabecera] + anillas), verde: unir(dias))
}())

// Bandeja: la caja en tinta y el borde de dentro en verde.
iconos.append({
    let p = camino { p in
        p.move(to: P(3, 13)); p.addLine(to: P(6.3, 5.9))
        p.addQuadCurve(to: P(7.6, 5), control: P(6.7, 5))
        p.addLine(to: P(16.4, 5))
        p.addQuadCurve(to: P(17.7, 5.9), control: P(17.3, 5))
        p.addLine(to: P(21, 13)); p.addLine(to: P(21, 17.4))
        p.addQuadCurve(to: P(18.4, 20), control: P(21, 20))
        p.addLine(to: P(5.6, 20))
        p.addQuadCurve(to: P(3, 17.4), control: P(3, 20))
        p.closeSubpath()
    }
    let borde = trazado(linea([(4.2, 13), (8, 13), (9.4, 15.6), (14.6, 15.6), (16, 13), (19.8, 13)]))
    return Icono(nombre: "pauta.bandeja", tinta: trazado(p), verde: borde)
}())

// Nueva tarea: el círculo verde con la cruz calada. Una sola capa: la cruz es
// el fondo, así que se ve sobre cualquiera.
iconos.append({
    let cruz = unir([trazado(linea([(12, 7.2), (12, 16.8)])), trazado(linea([(7.2, 12), (16.8, 12)]))])
    return Icono(nombre: "pauta.nueva", tinta: nil, verde: circulo(12, 12, 10.5).subtracting(cruz))
}())

// Cualquier momento: una lista con las marcas en verde.
iconos.append({
    var marcas: [CGPath] = [], renglones: [CGPath] = []
    for y in [6, 12, 18] as [CGFloat] {
        marcas.append(trazado(linea([(3, y), (4.9, y + 1.8), (8.1, y - 1.7)])))
        renglones.append(trazado(linea([(11.5, y), (21, y)])))
    }
    return Icono(nombre: "pauta.cualquiermomento", tinta: unir(renglones), verde: unir(marcas))
}())

// Algún día: la caja aparcada, con la cinta en verde.
iconos.append({
    let tapa = linea([(12, 2.8), (20.6, 7.2), (12, 11.6), (3.4, 7.2)], cerrada: true)
    let lados = linea([(3.4, 7.2), (3.4, 16.6), (12, 21), (20.6, 16.6), (20.6, 7.2)])
    let arista = linea([(12, 11.6), (12, 21)])
    let cinta = trazado(linea([(7.7, 5), (16.3, 9.4)]))
    return Icono(nombre: "pauta.algundia",
                 tinta: unir([trazado(tapa), trazado(lados), trazado(arista)]), verde: cinta)
}())

// Completadas: el archivo, con la marca en verde.
iconos.append({
    let tapa = trazado(caja(2.6, 3.6, 18.8, 4.6, 1.6))
    let cuerpo = trazado(camino { p in
        p.move(to: P(4.2, 8.2)); p.addLine(to: P(4.2, 18.4))
        p.addQuadCurve(to: P(6.4, 20.6), control: P(4.2, 20.6))
        p.addLine(to: P(17.6, 20.6))
        p.addQuadCurve(to: P(19.8, 18.4), control: P(19.8, 20.6))
        p.addLine(to: P(19.8, 8.2))
    })
    let marca = trazado(linea([(8.6, 14.2), (11, 16.5), (15.4, 12.1)]))
    return Icono(nombre: "pauta.completadas", tinta: unir([tapa, cuerpo]), verde: marca)
}())

// Papelera: el cubo en tinta y las estrías en verde.
iconos.append({
    let tapa = trazado(linea([(3.5, 6.2), (20.5, 6.2)]))
    let asa = trazado(camino { p in
        p.move(to: P(9, 6.2)); p.addLine(to: P(9, 4.4))
        p.addQuadCurve(to: P(10, 3.4), control: P(9, 3.4))
        p.addLine(to: P(14, 3.4))
        p.addQuadCurve(to: P(15, 4.4), control: P(15, 3.4))
        p.addLine(to: P(15, 6.2))
    })
    let cubo = trazado(camino { p in
        p.move(to: P(5.6, 6.6)); p.addLine(to: P(6.6, 18.8))
        p.addQuadCurve(to: P(8.8, 20.8), control: P(6.8, 20.8))
        p.addLine(to: P(15.2, 20.8))
        p.addQuadCurve(to: P(17.4, 18.8), control: P(17.2, 20.8))
        p.addLine(to: P(18.4, 6.6))
    })
    let estrias = unir([trazado(linea([(10, 10.4), (10, 17)])), trazado(linea([(14, 10.4), (14, 17)]))])
    return Icono(nombre: "pauta.papelera", tinta: unir([tapa, asa, cubo]), verde: estrias)
}())

// Áreas: las capas; la de arriba en verde.
iconos.append({
    let arriba = trazado(linea([(12, 3), (21, 7.8), (12, 12.6), (3, 7.8)], cerrada: true))
    let capas = unir([trazado(linea([(3, 12.2), (12, 17), (21, 12.2)])),
                      trazado(linea([(3, 16.4), (12, 21.2), (21, 16.4)]))])
    return Icono(nombre: "pauta.areas", tinta: capas, verde: arriba)
}())

// Etiqueta: la etiqueta en tinta y el ojal en verde.
iconos.append({
    let etiqueta = trazado(camino { p in
        p.move(to: P(12.6, 3)); p.addLine(to: P(19, 3))
        p.addQuadCurve(to: P(21, 5), control: P(21, 3))
        p.addLine(to: P(21, 11.4))
        p.addQuadCurve(to: P(20.4, 12.8), control: P(21, 12.2))
        p.addLine(to: P(12.8, 20.4))
        p.addQuadCurve(to: P(10, 20.4), control: P(11.4, 21.8))
        p.addLine(to: P(3.6, 14))
        p.addQuadCurve(to: P(3.6, 11.2), control: P(2.2, 12.6))
        p.addLine(to: P(11.2, 3.6))
        p.addQuadCurve(to: P(12.6, 3), control: P(11.8, 3))
        p.closeSubpath()
    })
    return Icono(nombre: "pauta.etiqueta", tinta: etiqueta, verde: circulo(16.6, 7.4, 1.8))
}())

// Avisos: la campana en tinta y el punto en verde, con hueco alrededor.
iconos.append({
    let campana = trazado(camino { p in
        p.move(to: P(5.5, 17)); p.addLine(to: P(6.5, 15.6))
        p.addQuadCurve(to: P(7, 14), control: P(7, 14.9))
        p.addLine(to: P(7, 10.6))
        p.addCurve(to: P(12, 5.2), control1: P(7, 7.6), control2: P(9.2, 5.2))
        p.addCurve(to: P(17, 10.6), control1: P(14.8, 5.2), control2: P(17, 7.6))
        p.addLine(to: P(17, 14))
        p.addQuadCurve(to: P(17.5, 15.6), control: P(17, 14.9))
        p.addLine(to: P(18.5, 17))
        p.closeSubpath()
    })
    let badajo = trazado(camino { p in p.move(to: P(10, 19.8)); p.addQuadCurve(to: P(14, 19.8), control: P(12, 21.8)) })
    let asa = trazado(linea([(12, 3.2), (12, 5.2)]))
    let punto = circulo(18.2, 5.2, 2.8)
    let tinta = unir([campana, badajo, asa]).subtracting(circulo(18.2, 5.2, 4.3))
    return Icono(nombre: "pauta.avisos", tinta: tinta, verde: punto)
}())

// Ajustes: la rueda en tinta y el centro en verde.
iconos.append({
    let p = CGMutablePath()
    let fuera: CGFloat = 10, dentro: CGFloat = 7.9
    for i in 0..<8 {
        let a = CGFloat(i) * .pi / 4
        func punto(_ r: CGFloat, _ grados: CGFloat) -> CGPoint {
            let b = a + grados * .pi / 180
            return P(12 + cos(b) * r, 12 + sin(b) * r)
        }
        if i == 0 { p.move(to: punto(dentro, -15)) } else { p.addLine(to: punto(dentro, -15)) }
        p.addLine(to: punto(fuera, -8))
        p.addLine(to: punto(fuera, 8))
        p.addLine(to: punto(dentro, 15))
    }
    p.closeSubpath()
    return Icono(nombre: "pauta.ajustes", tinta: trazado(p), verde: trazado(circulo(12, 12, 3.2)))
}())

// Más: tres puntos, solo tinta.
iconos.append(Icono(nombre: "pauta.mas",
                    tinta: unir([circulo(5, 12, 1.9), circulo(12, 12, 1.9), circulo(19, 12, 1.9)]),
                    verde: nil))

// MARK: - A la plantilla

/// Las tres variantes que pide el sistema: pequeña, mediana y grande. Con solo
/// la mediana, actool no se queja, pero SwiftUI no encuentra el icono donde
/// pide otra —las filas de una lista piden la grande— y no sale nada. Se midió
/// con `UIImage(named:in:with:)`: escala `.medium`, sí; `.small` y `.large`, no.
/// Los factores son los de los símbolos del sistema, aproximados.
let variantes: [(nombre: String, factor: CGFloat, base: CGFloat)] = [
    ("S", 0.82, 696), ("M", 1, 1126), ("L", 1.24, 1556),
]

/// De la rejilla (y hacia abajo, de 0 a 24) a la plantilla: origen en el
/// margen izquierdo y la línea base, a la escala de la variante.
func aPlantilla(_ p: CGPath, _ factor: CGFloat = 1) -> CGPath {
    let k = escala * factor
    var t = CGAffineTransform(translationX: 0, y: -(24 * escala - bajada) * factor).scaledBy(x: k, y: k)
    return p.copy(using: &t) ?? p
}

func datos(_ p: CGPath) -> String {
    var d = ""
    func n(_ v: CGFloat) -> String { String(format: "%.3f", v) }
    p.applyWithBlock { e in
        let pts = e.pointee.points
        switch e.pointee.type {
        case .moveToPoint: d += "M\(n(pts[0].x)) \(n(pts[0].y))"
        case .addLineToPoint: d += "L\(n(pts[0].x)) \(n(pts[0].y))"
        case .addQuadCurveToPoint: d += "Q\(n(pts[0].x)) \(n(pts[0].y)) \(n(pts[1].x)) \(n(pts[1].y))"
        case .addCurveToPoint:
            d += "C\(n(pts[0].x)) \(n(pts[0].y)) \(n(pts[1].x)) \(n(pts[1].y)) \(n(pts[2].x)) \(n(pts[2].y))"
        case .closeSubpath: d += "Z"
        @unknown default: break
        }
    }
    return d
}

/// La plantilla de SF Symbols, versión 5, con las variantes Regular S, M y L:
/// los demás grosores los deriva el sistema. `template-version`
/// tiene que ir con ese id: sin él, actool la toma por una plantilla antigua,
/// sin capas, y todo sale de un solo color.
func plantilla(_ i: Icono) -> String {
    let x0: CGFloat = 1391.71
    var margenes = ""
    var grupos = ""
    let guia = "style=\"fill:none;stroke:#27AAE1;opacity:1;stroke-width:0.5;\""
    for v in variantes {
        let ancho = 24 * escala * v.factor
        margenes += "  <line id=\"left-margin-Regular-\(v.nombre)\" \(guia) x1=\"\(x0)\" x2=\"\(x0)\" y1=\"\(v.base - 95)\" y2=\"\(v.base + 24)\"/>\n"
        margenes += "  <line id=\"right-margin-Regular-\(v.nombre)\" \(guia) x1=\"\(x0 + ancho)\" x2=\"\(x0 + ancho)\" y1=\"\(v.base - 95)\" y2=\"\(v.base + 24)\"/>\n"
        var capas = ""
        var n = 0
        for (capa, jerarquia) in [(i.tinta, "primary"), (i.verde, i.tinta == nil ? "primary" : "secondary")] {
            guard let capa else { continue }
            capas += "   <path class=\"monochrome-\(n) multicolor-\(n):tintColor hierarchical-\(n):\(jerarquia) SFSymbolsPreviewWireframe\" d=\"\(datos(aPlantilla(capa, v.factor)))\"/>\n"
            n += 1
        }
        grupos += "  <g id=\"Regular-\(v.nombre)\" transform=\"matrix(1 0 0 1 \(x0) \(v.base))\">\n\(capas)  </g>\n"
    }
    let nota = "style=\"stroke:none;fill:black;font-family:sans-serif;font-size:13;\""
    return """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">
    <!-- Generado por tools/iconos.swift. No se edita a mano. -->
    <svg version="1.1" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="3300" height="2200">
     <style>.SFSymbolsPreviewWireframe {fill:none;opacity:1.0;stroke:black;stroke-width:0.5}
    </style>
     <g id="Notes">
      <text id="template-version" \(nota) transform="matrix(1 0 0 1 263 322)">Template v.5.0</text>
      <text id="descriptive-name" \(nota) transform="matrix(1 0 0 1 263 341)">\(i.nombre)</text>
     </g>
     <g id="Guides">
      <line id="Baseline-S" \(guia) x1="263" x2="3036" y1="696" y2="696"/>
      <line id="Capline-S" \(guia) x1="263" x2="3036" y1="625.541" y2="625.541"/>
      <line id="Baseline-M" \(guia) x1="263" x2="3036" y1="1126" y2="1126"/>
      <line id="Capline-M" \(guia) x1="263" x2="3036" y1="1055.54" y2="1055.54"/>
      <line id="Baseline-L" \(guia) x1="263" x2="3036" y1="1556" y2="1556"/>
      <line id="Capline-L" \(guia) x1="263" x2="3036" y1="1485.54" y2="1485.54"/>
    \(margenes) </g>
     <g id="Symbols">
    \(grupos) </g>
    </svg>
    """
}

// MARK: - Al catálogo

let raiz = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1]
               : "Resources/iconos/Iconos.xcassets")
let fm = FileManager.default
// Se rehace entero: un icono que se quita de aquí no puede quedarse en el catálogo.
try? fm.removeItem(at: raiz)
try fm.createDirectory(at: raiz, withIntermediateDirectories: true)
try #"{ "info" : { "author" : "xcode", "version" : 1 } }"#.write(
    to: raiz.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
for i in iconos {
    let carpeta = raiz.appendingPathComponent("\(i.nombre).symbolset", isDirectory: true)
    try fm.createDirectory(at: carpeta, withIntermediateDirectories: true)
    try plantilla(i).write(to: carpeta.appendingPathComponent("\(i.nombre).svg"), atomically: true, encoding: .utf8)
    try """
    {
      "info" : { "author" : "xcode", "version" : 1 },
      "symbols" : [ { "filename" : "\(i.nombre).svg", "idiom" : "universal" } ]
    }
    """.write(to: carpeta.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
}
print("✓ \(iconos.count) iconos en \(raiz.path)")
