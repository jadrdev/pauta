#!/usr/bin/env python3
"""Hace la web de Pauta en los tres idiomas: `python3 fuente/generar.py`.

La portada sale de `portada.html` (en español) con los textos de `TRADUCCION`;
la ayuda y las novedades, de sus `.md`; la privacidad, de `docs/*.md`, que son
los que enlazan la app y la App Store. No editar a mano los `.html` generados.
"""
import html, re
from pathlib import Path

RAIZ = Path(__file__).resolve().parent.parent
AQUI = RAIZ / "fuente"
BASE = "https://pauta-app.es/"
INCIDENCIAS = "https://github.com/jadrdev/pauta/issues"

I = {
 "es": dict(dir="", nombre="Español", tienda="https://apps.apple.com/es/app/pauta-tareas-para-hoy/id6832558784",
   ayuda="ayuda.html", nov="novedades.html", priv="docs/privacidad.html", privmd="privacidad",
   t=("Ayuda", "Novedades", "Privacidad", "Escribir al desarrollador", "Hecha en Canarias"),
   desc="Un gestor de tareas para iPhone, iPad, Apple Watch y Mac. Gratis hasta el 7 de enero, sin cuentas y sin anuncios.",
   titulo="Pauta: tareas para hoy", navl="Principal", lema="Lo que toca hoy, sin más."),
 "ca": dict(dir="ca/", nombre="Català", tienda="https://apps.apple.com/es/app/id6832558784?l=ca",
   ayuda="ca/ajuda.html", nov="ca/novetats.html", priv="docs/privacitat.html", privmd="privacitat",
   t=("Ajuda", "Novetats", "Privadesa", "Escriure al desenvolupador", "Feta a les Canàries"),
   desc="Un gestor de tasques per a iPhone, iPad, Apple Watch i Mac. Gratis fins al 7 de gener, sense comptes i sense anuncis.",
   titulo="Pauta: tasques per a avui", navl="Principal", lema="El que toca avui, i prou."),
 "en": dict(dir="en/", nombre="English", tienda="https://apps.apple.com/app/id6832558784",
   ayuda="en/help.html", nov="en/news.html", priv="docs/privacy.html", privmd="privacy",
   t=("Help", "What's new", "Privacy", "Contact the developer", "Made in the Canary Islands"),
   desc="A task manager for iPhone, iPad, Apple Watch and Mac. Free until January 7, with no accounts and no ads.",
   titulo="Pauta: tasks for today", navl="Main", lema="Just what's on for today."),
}

# (español, catalán, inglés). Cada texto tiene que estar en la portada: si se
# cambia allí y no aquí, esto se para en vez de dejar una frase sin traducir.
TRADUCCION = [
 ("<title>Pauta: tareas para hoy", "<title>Pauta: tasques per a avui", "<title>Pauta: tasks for today"),
 ("Un gestor de tareas para iPhone, iPad, Apple Watch y Mac. Gratis hasta el 7 de enero, sin cuentas y sin anuncios.", I["ca"]["desc"], I["en"]["desc"]),
 ("Lo que toca hoy, sin más.", I["ca"]["lema"], I["en"]["lema"]),
 ("Pauta es un gestor de tareas para iPhone, iPad, Apple Watch y Mac. Apuntas, tachas y sigues con tu día.", "Pauta és un gestor de tasques per a iPhone, iPad, Apple Watch i Mac. Apuntes, marques i continues amb el teu dia.", "Pauta is a task manager for iPhone, iPad, Apple Watch and Mac. Jot it down, check it off and get on with your day."),
 ("Descargar en la App Store", "Descarregar a l'App Store", "Download on the App Store"),
 ("Gratis hasta el 7 de enero, sin cuentas y sin anuncios.", "Gratis fins al 7 de gener, sense comptes i sense anuncis.", "Free until January 7, with no accounts and no ads."),
 (">Sin cuentas y sin anuncios.", ">Sense comptes i sense anuncis.", ">No accounts and no ads."),
 ("<h2>Hoy</h2>", "<h2>Avui</h2>", "<h2>Today</h2>"), ("</svg>Hoy</b>", "</svg>Avui</b>", "</svg>Today</b>"),
 ("</svg>Próximamente</b>", "</svg>Properament</b>", "</svg>Upcoming</b>"), ("</svg>Bandeja</b>", "</svg>Safata</b>", "</svg>Inbox</b>"), ("</svg>Más</b>", "</svg>Més</b>", "</svg>More</b>"),
 ("6 abiertas", "6 obertes", "6 open"), ("?' abiertas':' abierta'", "?' obertes':' oberta'", "?' open':' open'"),
 ("Todo tachado", "Tot fet", "All done"), ("Hoy, hecho.", "Avui, fet.", "That's today done."), ("Volver a empezar", "Tornar a començar", "Start again"), ("Tachar: ", "Marcar com a feta: ", "Complete: "),
 ("Escríbelo como lo dirías.", "Escriu-ho com ho diries.", "Type it the way you'd say it."),
 ("Llamar a la gestoría <mark>mañana a las 10</mark>", "Trucar a la gestoria <mark>demà a les 10</mark>", "Call the accountant <mark>tomorrow at 10</mark>"),
 ('id="r1">Llamar a la gestoría', 'id="r1">Trucar a la gestoria', 'id="r1">Call the accountant'), ('id="r2">Mañana', 'id="r2">Demà', 'id="r2">Tomorrow'),
 ("<dt>Tarea</dt>", "<dt>Tasca</dt>", "<dt>Task</dt>"), ("<dt>Día</dt>", "<dt>Dia</dt>", "<dt>Day</dt>"), ("<dt>Hora</dt>", "<dt>Hora</dt>", "<dt>Time</dt>"), ('aria-label="Ejemplos"', 'aria-label="Exemples"', 'aria-label="Examples"'),
 ("En el Mac, a una tecla de distancia.", "Al Mac, a una tecla de distància.", "On the Mac, one shortcut away."),
 ("Pulsa ⌃Espacio desde cualquier app, apunta la tarea y vuelve a lo tuyo. Y lo siguiente que toca, siempre en la barra de menús.", "Prem ⌃Espai des de qualsevol app, apunta la tasca i torna al que feies. I el que toca després, sempre a la barra de menús.", "Press ⌃Space from any app, add the task and go back to what you were doing. What's next is always in the menu bar."),
 ("Pauta en el Mac: la lista de Hoy, con los eventos del calendario y las tareas del día", "Pauta al Mac: la llista d'Avui, amb els esdeveniments del calendari i les tasques del dia", "Pauta on the Mac: the Today list, with calendar events and the day's tasks"),
 ("Cada tarea, en su momento.", "Cada tasca, al seu moment.", "Every task in its own time."),
 ("<dt>Bandeja</dt><dd>Lo que acabas de apuntar. Ya decidirás luego.", "<dt>Safata</dt><dd>El que acabes d'apuntar. Ja decidiràs després.", "<dt>Inbox</dt><dd>What you've just jotted down. Decide later."),
 ("<dt>Hoy</dt><dd>Lo de hoy, lo que vence y los eventos de tu calendario.", "<dt>Avui</dt><dd>El d'avui, el que venç i els esdeveniments del teu calendari.", "<dt>Today</dt><dd>Today's tasks, what's due and your calendar events."),
 ("<dt>Próximamente</dt><dd>Lo que viene, agrupado por día.", "<dt>Properament</dt><dd>El que ve, agrupat per dia.", "<dt>Upcoming</dt><dd>What's ahead, grouped by day."),
 ("<dt>Cualquier momento</dt><dd>Lo que puedes hacer cuando tengas un rato.", "<dt>Qualsevol moment</dt><dd>El que pots fer quan tinguis una estona.", "<dt>Anytime</dt><dd>What you can do when you have a moment."),
 ("<dt>Algún día</dt><dd>Lo que aparcas a propósito, para que no estorbe.", "<dt>Algun dia</dt><dd>El que aparques expressament, perquè no faci nosa.", "<dt>Someday</dt><dd>What you set aside on purpose, out of the way."),
 ("A mano en todos tus aparatos.", "A mà a tots els teus aparells.", "Close at hand on every device."), ("iPhone y iPad", "iPhone i iPad", "iPhone and iPad"),
 ("Widgets de Hoy y de lo próximo", "Widgets d'Avui i del que ve", "Widgets for Today and what's next"), ("Hoy, también en la pantalla de bloqueo", "Avui, també a la pantalla bloquejada", "Today on the Lock Screen too"), ("Avisos a la hora que digas", "Avisos a l'hora que diguis", "Alerts at the time you choose"),
 ("Las tareas de Hoy en la muñeca", "Les tasques d'Avui al canell", "Today's tasks on your wrist"), ("Apunta desde el reloj", "Apunta des del rellotge", "Add tasks from your watch"), ("Complicaciones para tu esfera", "Complicacions per a la teva esfera", "Complications for your watch face"),
 ("Apunta con ⌃Espacio", "Apunta amb ⌃Espai", "Add tasks with ⌃Space"), ("Lo siguiente, en la barra de menús", "El que ve, a la barra de menús", "What's next, in the menu bar"), ("Widgets en el escritorio", "Widgets a l'escriptori", "Widgets on the desktop"),
 ("Tus tareas son tuyas.", "Les teves tasques són teves.", "Your tasks are yours."),
 ("Se guardan en tus aparatos y se sincronizan por tu iCloud. No hay que crear una cuenta y no existe un servidor de Pauta, así que nadie más las ve.", "Es desen als teus aparells i se sincronitzen pel teu iCloud. No cal crear cap compte i no hi ha cap servidor de Pauta, així que ningú més no les veu.", "They're kept on your devices and synced through your iCloud. There's no account to create and no Pauta server, so nobody else sees them."),
 ("Lee la política de privacidad", "Llegeix la política de privadesa", "Read the privacy policy"),
 ("Empieza por hoy.", "Comença per avui.", "Start with today."), ("Felices fiestas desde Canarias.", "Bones festes des de les Canàries.", "Happy holidays from the Canary Islands."),
 ("Gratis hasta el 7 de enero para iPhone, iPad, Apple Watch y Mac.", "Gratis fins al 7 de gener per a iPhone, iPad, Apple Watch i Mac.", "Free until January 7 for iPhone, iPad, Apple Watch and Mac."),
 (">Para iPhone, iPad, Apple Watch y Mac.", ">Per a iPhone, iPad, Apple Watch i Mac.", ">For iPhone, iPad, Apple Watch and Mac."),
 ("['Recoger las truchas','19:30'],['Encargar el cherne','15 min'],['Comprar papas y mojo',''],['Montar el belén',''],['Regar la flor de Pascua','']", "['Recollir els dolços','19:30'],['Encarregar el peix','15 min'],['Comprar papes i mojo',''],['Muntar el pessebre',''],['Regar la ponsètia','']", "['Pick up the pastries','19:30'],['Order the fish','15 min'],['Buy potatoes and mojo',''],['Set up the nativity',''],['Water the poinsettia','']"),
 ("['Regar las plantas','8:30'],['Llamar al fontanero',''],['Devolver el paquete',''],['Comprar tinta',''],['Recoger las llaves','20 min'],['Renovar el pasaporte','']", "['Regar les plantes','8:30'],['Trucar al lampista',''],['Tornar el paquet',''],['Comprar tinta',''],['Recollir les claus','20 min'],['Renovar el passaport','']", "['Water the plants','8:30'],['Call the plumber',''],['Return the parcel',''],['Buy ink',''],['Pick up the keys','20 min'],['Renew passport','']"),
 ("['Recoger las truchas en la dulcería','mañana a las 10','Mañana','10:00'],['Reservar mesa en el guachinche','pasado mañana','Pasado mañana','Sin hora'],['Llamar a la abuela de La Palma','a las 17:30','Hoy','17:30']", "['Recollir els dolços','demà a les 10','Demà','10:00'],['Reservar taula al guachinche','demà passat','Demà passat','Sense hora'],['Trucar a l’àvia','a les 17:30','Avui','17:30']", "['Pick up the pastries','tomorrow at 10','Tomorrow','10:00'],['Book a table','on Thursday at 6pm','Thursday','18:00'],['Call grandma','at 5:30pm','Today','17:30']"),
 ("['Llamar a la gestoría','mañana a las 10','Mañana','10:00'],['Cita con el dentista','pasado mañana','Pasado mañana','Sin hora'],['Llamar al fontanero','a las 17:30','Hoy','17:30']", "['Trucar a la gestoria','demà a les 10','Demà','10:00'],['Cita amb el dentista','demà passat','Demà passat','Sense hora'],['Trucar al lampista','a les 17:30','Avui','17:30']", "['Call the accountant','tomorrow at 10','Tomorrow','10:00'],['Dentist','on Thursday at 6pm','Thursday','18:00'],['Call the plumber','at 5:30pm','Today','17:30']"),
]

# Apóstrofo de imprenta en catalán e inglés, salvo en los trozos de código.
apostrofo = lambda x: x if "['" in x or "?'" in x else re.sub(r"(?<=\w)'(?=\w)", "’", x)
TRADUCCION = [(es, apostrofo(ca), apostrofo(en)) for es, ca, en in TRADUCCION]
for x in I.values():
    x["t"] = tuple(map(apostrofo, x["t"])); x["lema"] = apostrofo(x["lema"])

def meta(l, r, titulo, desc, rutas):
    alt = "".join(f'<link rel="alternate" hreflang="{k}" href="{BASE}{v}">\n' for k, v in rutas.items())
    e = lambda x: html.escape(x, quote=True)
    return (f'<link rel="icon" href="{r}docs/img/icono.png">\n<link rel="apple-touch-icon" href="{r}docs/img/icono.png">\n'
            f'<link rel="canonical" href="{BASE}{rutas[l]}">\n{alt}<meta name="apple-itunes-app" content="app-id=6832558784">\n'
            f'<meta property="og:type" content="website"><meta property="og:url" content="{BASE}{rutas[l]}">\n'
            f'<meta property="og:title" content="{e(titulo)}"><meta property="og:description" content="{e(desc)}">\n'
            f'<meta property="og:image" content="{BASE}docs/img/compartir-{l}.png"><meta property="og:image:width" content="1200"><meta property="og:image:height" content="630">\n'
            f'<meta name="twitter:card" content="summary_large_image">')

def otros(l, r, rutas, corto):
    return "".join(f'<a href="{r}{v or "./"}" lang="{k}" hreflang="{k}"{" aria-label=" + chr(34) + I[k]["nombre"] + chr(34) if corto else ""}>{k.upper() if corto else I[k]["nombre"]}</a>'
                   for k, v in rutas.items() if k != l)

def cabecera(l, r, rutas):
    x = I[l]; t = x["t"]
    return (f'<header>\n    <a class="logo" href="{r}{x["dir"] or "./"}"><picture><source srcset="{r}docs/img/monograma-claro.png" media="(prefers-color-scheme:dark)">'
            f'<img src="{r}docs/img/monograma-tinta.png" alt="" width="30" height="27"></picture>Pauta</a>\n    <nav aria-label="{x["navl"]}">'
            f'<a href="{r}{x["ayuda"]}">{t[0]}</a><a class="nov" href="{r}{x["nov"]}">{t[1]}</a><a class="pri" href="{r}{x["priv"]}">{t[2]}</a>{otros(l, r, rutas, True)}</nav>\n  </header>')

def pie(l, r, rutas):
    x = I[l]; t = x["t"]
    return (f'<footer><div class="w"><a href="{r}{x["ayuda"]}">{t[0]}</a><a href="{r}{x["nov"]}">{t[1]}</a><a href="{r}{x["priv"]}">{t[2]}</a>'
            f'<a href="{INCIDENCIAS}">{t[3]}</a>{otros(l, r, rutas, False)}<span>{t[4]} 🇮🇨</span></div></footer>')

def en_linea(s):
    s = apostrofo(html.escape(s, quote=False))
    def enlace(m):
        return '<a href="%s">%s</a>' % (re.sub(r"^(\w+)\.md$", r"\1.html", m[2]), m[1])
    s = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", enlace, s)
    s = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", s)
    return re.sub(r"(?<!\*)\*([^*]+)\*(?!\*)", r"<em>\1</em>", s)

def markdown(s):
    """Lo justo de markdown para estos textos: títulos, listas, párrafos y «término :: definición»."""
    sale = []
    for b in re.split(r"\n\s*\n", s.strip()):
        ls = b.split("\n")
        if m := re.match(r"(#+) (.+)", ls[0]):
            sale.append(f"<h{len(m[1])}>{en_linea(m[2])}</h{len(m[1])}>")
        elif ls[0].startswith("- "):
            sale.append("<ul>" + "".join(f"<li>{en_linea(' '.join(x.split()))}</li>" for x in re.split(r"\n(?=- )", b) for x in [x[2:]]) + "</ul>")
        elif " :: " in ls[0]:
            sale.append("<dl>" + "".join("<div><dt>{}</dt><dd>{}</dd></div>".format(*map(en_linea, x.split(" :: "))) for x in ls) + "</dl>")
        else:
            sale.append(f"<p>{en_linea(' '.join(ls))}</p>")
    return "\n".join(sale)

def escribir(ruta, texto):
    sobra = re.findall(r"\{(?:R|LANG|META|CABECERA|PIE|PRIV|TIENDA)\}", texto)
    assert not sobra, (ruta, sobra)
    f = RAIZ / ruta; f.parent.mkdir(exist_ok=True); f.write_text(texto)
    print(ruta)

def portada(l):
    x = I[l]; r = "../" if x["dir"] else ""; rutas = {k: v["dir"] for k, v in I.items()}
    s = (AQUI / "portada.html").read_text()
    for es, ca, en in TRADUCCION:
        assert es in s, f"no está en la portada: {es}"
        if l != "es": s = s.replace(es, "\0" + str(TRADUCCION.index((es, ca, en))) + "\0")
    s = re.sub("\0(\\d+)\0", lambda m: TRADUCCION[int(m[1])][1 if l == "ca" else 2], s)
    for k, v in dict(CABECERA=cabecera(l, r, rutas), PIE=pie(l, r, rutas), META=meta(l, r, x["titulo"], x["desc"], rutas),
                     R=r, LANG=l, PRIV=r + x["priv"], TIENDA=x["tienda"]).items(): s = s.replace("{" + k + "}", v)
    escribir(x["dir"] + "index.html", s)

def interior(l, clave, md, rutas):
    x = I[l]; ruta = rutas[l]; r = "../" * ruta.count("/")
    cuerpo = markdown(md); titulo = re.search(r"^# (.+)", md, re.M)[1]
    completo = titulo if "Pauta" in titulo else f"{titulo} · Pauta"
    escribir(ruta, f'''<!doctype html>
<html lang="{l}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>{completo}</title>
<meta name="description" content="{x["desc"]}">
{meta(l, r, completo, x["desc"], rutas)}
<link rel="stylesheet" href="{r}estilo.css">
</head>
<body class="interior">
<div class="w">
  {cabecera(l, r, rutas)}
  <main class="texto">
{cuerpo}
  </main>
</div>
{pie(l, r, rutas)}
</body>
</html>
''')

for l in I:
    portada(l)
    interior(l, "ayuda", (AQUI / f"ayuda.{l}.md").read_text(), {k: v["ayuda"] for k, v in I.items()})
    interior(l, "nov", (AQUI / f"novedades.{l}.md").read_text(), {k: v["nov"] for k, v in I.items()})
    interior(l, "priv", (RAIZ / "docs" / f'{I[l]["privmd"]}.md').read_text(), {k: v["priv"] for k, v in I.items()})

# El mapa del sitio, para Google: cada página con sus versiones en los otros idiomas.
urls = ""
for clave in ("dir", "ayuda", "nov", "priv"):
    alt = "".join(f'<xhtml:link rel="alternate" hreflang="{k}" href="{BASE}{v[clave]}"/>' for k, v in I.items())
    urls += "".join(f"<url><loc>{BASE}{v[clave]}</loc>{alt}</url>\n" for v in I.values())
escribir("sitemap.xml", '<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" '
         f'xmlns:xhtml="http://www.w3.org/1999/xhtml">\n{urls}</urlset>\n')
escribir("robots.txt", f"User-agent: *\nAllow: /\n\nSitemap: {BASE}sitemap.xml\n")
