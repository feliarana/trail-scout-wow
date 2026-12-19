-- TrailScout: writes a per-character snapshot into SavedVariables.
-- WoW only flushes SavedVariables to disk on /reload, character switch or logout,
-- so /scout builds the snapshot and the following /reload writes it to disk.
--
-- Usage: /scout [optional question]  -> saves snapshot + question and shows a copy box;
-- type /reload to write the full snapshot to disk. See README.md for every feature.
-- It also remembers the last quest reward window, trainer and vendor you opened.
-- /whereis <npc | party member> points a TomTom arrow at it (see where()).
-- Upkeep alerts warn about ammo, pet, bags and durability (see checkAlerts(), /scout alerts).
-- Gear tooltips get a weighted score line against what is equipped (see addTooltipScore()).

local frame = CreateFrame("Frame")

-- Data captured from windows during the session; kept until the next snapshot.
local session = {}
-- Lua memory in use, in KB (0 where the client does not allow the call).
function session.kb()
  local ok, value = pcall(collectgarbage, "count")
  return ok and tonumber(value) or 0
end
-- tonumber() of the first result of a call, nil when it returned nothing at all: plain
-- tonumber(f()) raises an error when f returns no value.
function session.num(...)
  return tonumber((...))
end
-- Books the memory allocated since `before` (a session.kb() reading) under a label: an event
-- name or one of the timers. The snapshot carries the totals as `selfCost`, so what the
-- addon spends while the player just plays can be read instead of guessed.
session.costs = {}
function session.spend(label, before)
  local used = session.kb() - before
  if used <= 0 then return end  -- nothing allocated, or the collector ran meanwhile
  local c = session.costs[label]
  if not c then
    c = { kb = 0, n = 0 }
    session.costs[label] = c
  end
  c.kb, c.n = c.kb + used, c.n + 1
end
-- A timer or hook callback that books what `fn` allocates.
function session.costed(label, fn)
  return function(...)
    local before = session.kb()
    fn(...)
    session.spend(label, before)
  end
end

-- Upkeep alerts (ammo, pet, bags, durability) and the first-login welcome line; defined
-- further down, used by the event handler.
local scheduleAlerts, welcome, routeResume, setupUi
-- The quest target macro ("/scout macro"): refresh, refreshSoon and command, filled in below.
local macro = {}
-- Reminders tied to a window: pet food at a vendor, the best quest reward. Filled in below.
local remind = {}
-- Sending the route to the group and taking one a party member sent. Filled in below.
local share = {}

-- Call a function safely; return nil instead of raising if the API is missing or errors.
-- It is called thousands of times per snapshot, so it must not allocate: the results go
-- straight through a second function instead of into a table (and every value is kept:
-- GetItemInfo returns more than ten).
local try
do
  local function results(ok, ...)
    if ok then return ... end
    return nil
  end
  function try(fn, ...)
    if type(fn) ~= "function" then return nil end
    return results(pcall(fn, ...))
  end
end

-- Every chat message goes through here so it carries the addon name.
local function say(text)
  DEFAULT_CHAT_FRAME:AddMessage("|cFF54E33BTrailScout|r: " .. text)
  -- The Tools page of the window shows what a command answered (session.capture is its list).
  if session.capture then session.capture[#session.capture + 1] = text end
end

-- Localization: the English text is the key, so a missing translation falls back to English.
-- Spanish clients (esMX, esES) get the table below; add another locale the same way.
local L = {}
local function T(text) return L[text] or text end
local clientLocale = GetLocale and GetLocale() or "enUS"
if clientLocale == "esMX" or clientLocale == "esES" then
  -- Loot advisor and tooltip
  L["NEED"] = "NECESIDAD"
  L["GREED"] = "CODICIA"
  L["not equippable"] = "no es equipable"
  L["the game shows it as not usable by you: %s"] = "el juego lo muestra como no utilizable por ti: %s"
  L["a weapon your class cannot use"] = "arma que tu clase no puede usar"
  L["armor too heavy for your class"] = "armadura demasiado pesada para tu clase"
  L["your class cannot use shields"] = "tu clase no puede usar escudos"
  L["armor type you can wear from level 40"] = "tipo de armadura que puedes usar desde el nivel 40"
  L["unknown slot (%s)"] = "ranura no reconocida (%s)"
  L[" (requires level %d)"] = " (requiere nivel %d)"
  L["upgrade, +%.1f points%s"] = "mejora, +%.1f puntos%s"
  L["not better than yours (%.1f)%s"] = "no mejora lo tuyo (%.1f)%s"
  L["about the same as yours (+%.1f)%s"] = "casi igual a lo tuyo (+%.1f)%s"
  L["not for you (%s)"] = "no es para ti (%s)"
  L["equipped, score %.1f"] = "equipado, puntaje %.1f"
  L["%+.1f vs equipped"] = "%+.1f contra lo equipado"
  L["(score %.1f)"] = "(puntaje %.1f)"
  L["needs level %d"] = "requiere nivel %d"
  L["no stat weights for your class yet, so there is no loot advice. Set your own: /scout weights agi=1 sta=0.5 (see /scout weights)."] =
    "todavía no hay pesos de estadísticas para tu clase, así que no hay consejo de botín. Pon los tuyos: /scout weights agi=1 sta=0.5 (mira /scout weights)."
  -- Stat weights command
  L["stat weights (%s): %s"] = "pesos de estadísticas (%s): %s"
  L["yours"] = "tuyos"
  L["Melee damage"] = "Daño cuerpo a cuerpo"
  L["Ranged damage"] = "Daño a distancia"
  L["Spell damage"] = "Daño con hechizos"
  L["Healer"] = "Sanador"
  L["Tank"] = "Tanque"
  L["your class has no weights for that role."] = "tu clase no tiene pesos para ese rol."
  L["class default"] = "por defecto de la clase"
  L["none set"] = "sin definir"
  L["usage: /scout weights agi=2.3 sta=0.7 ... | /scout weights healer (or tank, melee, caster, ranged: the roles your class has) | /scout weights reset. Stats: %s. dps is melee weapon DPS, rdps is ranged weapon DPS, crit and hit are per 1%%."] =
    "uso: /scout weights agi=2.3 sta=0.7 ... | /scout weights sanador (o tanque, cuerpo, hechizos, distancia: los roles de tu clase) | /scout weights reset. Estadísticas: %s. dps es el DPS del arma cuerpo a cuerpo, rdps el del arma a distancia, crit y hit son por cada 1%%."
  L["unknown stat \"%s\". Stats: %s."] = "estadística desconocida \"%s\". Estadísticas: %s."
  L["stat weights saved for this character."] = "pesos de estadísticas guardados para este personaje."
  L["stat weights reset to the class default."] = "pesos de estadísticas restablecidos a los de la clase."
  -- Copy box
  L["Ctrl+C to copy, then paste it into your AI chat. Esc to close."] = "Ctrl+C para copiar y pégalo en tu chat de IA. Esc para cerrar."
  L["FX1 %s | %s %s %s | level %s %s/%s XP rested %s | %s copper | %s - %s %.1f,%.1f map %s"] =
    "FX1 %s | %s %s %s | nivel %s %s/%s XP descansado %s | %s cobre | %s - %s %.1f,%.1f mapa %s"
  L["QUESTION: "] = "PREGUNTA: "
  L["hearthstone: %s cooldown %ss"] = "piedra de hogar: %s reutilización %ss"
  L["free bag slots %s, lowest durability %s%%"] = "lugares libres en bolsas %s, durabilidad más baja %s%%"
  L["buffs: "] = "beneficios: "
  L["pet: %s %s level %s xp %s/%s happiness %s"] = "mascota: %s %s nivel %s xp %s/%s felicidad %s"
  L["party: "] = "grupo: "
  L["friends online: "] = "amigos conectados: "
  L["none"] = "ninguno"
  L["%s (%s unspent): %s"] = "%s (%s sin gastar): %s"
  L["%s that can take a point: %s"] = "%s que aceptan un punto: %s"
  L["talents"] = "talentos"
  L["legacy perks"] = "ventajas de legado"
  L["perks"] = "ventajas"
  L["bags: "] = "bolsas: "
  L["gear: "] = "equipo: "
  L["Summary of your character (%d characters), already selected: just press Ctrl+C."] =
    "Resumen de tu personaje (%d caracteres), ya seleccionado: solo presiona Ctrl+C."
  -- /whereis
  L["%s left the party; arrow cleared."] = "%s salió del grupo; flecha borrada."
  L["%s: position hidden (instance or other continent)."] = "%s: posición oculta (instancia u otro continente)."
  L["arrow cleared."] = "flecha borrada."
  L["TomTom is not enabled; enable it to get the arrow."] = "TomTom no está activado; actívalo para tener la flecha."
  L["usage: /whereis <npc or object name, npc id | party member>, /whereis map, /whereis off. With no argument it uses your NPC target."] =
    "uso: /whereis <nombre de npc u objeto, id de npc | miembro del grupo>, /whereis map, /whereis off. Sin argumento usa el NPC que tienes de objetivo."
  L["following %s (party member)."] = "siguiendo a %s (miembro del grupo)."
  L["Questie is not loaded yet; try again in a few seconds."] = "Questie todavía no cargó; prueba de nuevo en unos segundos."
  L["nothing matches \"%s\" (NPCs and objects). Other players can only be tracked while in your party."] =
    "nada coincide con \"%s\" (NPCs y objetos). A otros jugadores solo se los puede seguir si están en tu grupo."
  L["Show on map"] = "Ver en mapa"
  L["no open quest has an item to pick up at a known place."] =
    "ninguna misión abierta tiene un objeto para recoger en un lugar conocido."
  L["nothing to show yet: use /whereis <name> first."] = "todavía no hay nada para mostrar: usa /whereis <nombre> primero."
  L["%s: no known spawn in the database."] = "%s: sin aparición conocida en la base de datos."
  L["%s: spawn zone %s has no map."] = "%s: la zona de aparición %s no tiene mapa."
  L["other continent"] = "otro continente"
  L["%d matches, nearest chosen. Others: %s. Use /whereis <id>."] = "%d coincidencias, se eligió la más cercana. Otras: %s. Usa /whereis <id>."
  -- Upkeep alerts
  L["No ammo equipped: drag arrows to the ammo slot."] = "Sin munición equipada: arrastra flechas a la ranura de munición."
  L["No ammo: buy arrows."] = "Sin munición: compra flechas."
  L["your other ammo"] = "tu otra munición"
  L[" Equip %s (%d)."] = " Equipa %s (%d)."
  L[" Buy more."] = " Compra más."
  L["Low ammo: %d %s left.%s"] = "Poca munición: quedan %d %s.%s"
  L["Pet is dead: cast Revive Pet."] = "La mascota está muerta: lanza Revivir mascota."
  L["Pet is unhappy (75% damage, may run away): Feed Pet now."] = "La mascota está descontenta (75% de daño, puede escaparse): aliméntala ya."
  L[" (%d points)"] = " (%d puntos)"
  L["Neck"] = "Cuello"
  L["Finger"] = "Dedo"
  L["Trinket"] = "Abalorio"
  L["Nothing equipped in: %s. Anything with stats there is a gain: look at quest rewards in the Quests tab."] =
    "Sin nada equipado en: %s. Cualquier objeto con atributos ahí suma: mira las recompensas en la pestaña Misiones."
  L["Rested XP: %d (%d%% of this level). Kills pay double until it is used up; quests do not use it."] =
    "XP de descanso: %d (%d%% de este nivel). Las muertes pagan doble hasta agotarla; las misiones no la usan."
  L["Logging out outside an inn or a city: rested XP builds up slower here."] =
    "Sales del juego fuera de una posada o ciudad: la XP de descanso se acumula más lento aquí."
  L["a player"] = "un jugador"
  L["level %d"] = "nivel %d"
  L[" Killed by: %s."] = " Te mató: %s."
  L["You died %d times in %s.%s"] = "Moriste %d veces en %s.%s"
  L["Level %d is close. Finished quests that pay less XP after it: %s. Turn in the ones near you first; a long trip for them does not pay."] =
    "El nivel %d está cerca. Misiones terminadas que pagan menos XP después: %s. Entrega primero las que tengas cerca; un viaje largo por ellas no rinde."
  L["The loot arrow uses the game's interact key and no key is set for it: the game shows its own notice at every login, on every character, until \"%s\" has a key (game menu, Options, Controls). With a key you also loot the marked corpse without clicking."] =
    "La flecha de botín usa la tecla de interacción del juego y no tiene tecla asignada: el juego muestra su propio aviso en cada inicio de sesión, en todos tus personajes, hasta que \"%s\" tenga una tecla (menú del juego, Opciones, Controles). Con una tecla también saqueas el cadáver marcado sin hacer clic."
  L["%s can learn %s: open %s."] = "%s puede aprender %s: abre %s."
  L["%s has %d unspent training points: open %s once so TrailScout can read what it can learn."] =
    "%s tiene %d puntos de entrenamiento sin gastar: abre %s una vez para que TrailScout lea qué puede aprender."
  L["Pet is only content: Feed Pet for +25% damage."] = "La mascota solo está conforme: aliméntala para +25% de daño."
  L["No pet out: Call Pet."] = "Sin mascota: lanza Llamar a mascota."
  L["%d unspent talent point(s): open the talent window."] = "%d punto(s) de talento sin gastar: abre la ventana de talentos."
  L["%d unspent talent point(s): your plan says %s."] = "%d punto(s) de talento sin gastar: tu plan dice %s."
  L["plan note: %s"] = "nota del plan: %s"
  L["talent point goes into %s"] = "el punto de talento va en %s"
  L["Bags almost full: %d free slot(s)."] = "Bolsas casi llenas: %d lugar(es) libre(s)."
  L["Gear at %d%% durability: repair."] = "Equipo al %d%% de durabilidad: repáralo."
  L["upkeep alerts off (/scout alerts on to enable)."] = "alertas apagadas (/scout alerts on para activarlas)."
  L["upkeep alerts on."] = "alertas activadas."
  L["on"] = "activadas"
  L["off"] = "apagadas"
  L["upkeep alerts %s: ammo < %d, free bag slots <= %d, durability < %d%%, pet dead / unhappy / content / missing, unspent talent points, class supplies running low. Repeat every %d min. /scout alerts on|off"] =
    "alertas %s: munición < %d, lugares libres <= %d, durabilidad < %d%%, mascota muerta / descontenta / conforme / ausente, puntos de talento sin gastar, consumibles de clase por acabarse. Se repiten cada %d min. /scout alerts on|off"
  -- Addon overlap check
  L["Bags"] = "Bolsas"
  L["Damage meters"] = "Medidores de daño"
  L["Action bars"] = "Barras de acción"
  L["Unit frames"] = "Marcos de unidad"
  L["Nameplates"] = "Placas de nombre"
  L["Leveling guides"] = "Guías de subida de nivel"
  L["Quest auto-accept"] = "Aceptar misiones automáticamente"
  L["Waypoint arrows"] = "Flechas de ruta"
  L["World map coordinates"] = "Coordenadas en el mapa"
  L["Auction house"] = "Casa de subastas"
  L["Vendor price in tooltips"] = "Precio de vendedor en tooltips"
  L["Fast loot"] = "Botín rápido"
  L["Swing / auto shot timers"] = "Temporizadores de golpe / disparo automático"
  L["Rare scanners"] = "Detectores de raros"
  L["%d addons loaded (of %d installed)."] = "%d addons cargados (de %d instalados)."
  L["no overlapping addons found."] = "no hay addons superpuestos."
  L["same job twice: keep one per line (Leatrix Plus / ElvUI only clash if that option is on)."] =
    "mismo trabajo dos veces: deja uno por línea (Leatrix Plus / ElvUI solo chocan si esa opción está activa)."
  -- Settings and help window
  L["Floating button (drag it anywhere on screen)"] = "Botón flotante (arrástralo a cualquier lugar de la pantalla)"
  L["Start"] =
    "Inicio"
  L["Copy with my question"] =
    "Copiar con mi pregunta"
  L["Find an NPC, an object or a party member"] =
    "Encontrar un NPC, un objeto o un miembro del grupo"
  L["Find"] =
    "Buscar"
  L["Clear arrow"] =
    "Quitar flecha"
  L["Type part of the name; the answer appears in chat. Questie (%s) is needed to find things, TomTom (%s) adds the arrow."] =
    "Escribe parte del nombre; la respuesta aparece en el chat. Hace falta Questie (%s) para encontrar cosas, y TomTom (%s) agrega la flecha."
  L["Left-click: ask an AI, find things, settings and help"] =
    "Clic izquierdo: preguntarle a una IA, buscar cosas, ajustes y ayuda"
  L["What should I do next?"] =
    "¿Qué hago ahora?"
  L["What should I do next? Give me the next steps in order."] =
    "¿Qué me conviene hacer ahora? Dame los próximos pasos en orden. Respóndeme en español."
  L["Which quests do I do or skip?"] =
    "¿Qué misiones hago o salteo?"
  L["Which of my quests should I do now, and which should I skip or abandon? Say why."] =
    "¿Cuáles de mis misiones me conviene hacer ahora, y cuáles saltear o abandonar? Explícame por qué. Respóndeme en español."
  L["Where do my talent points go?"] =
    "¿Dónde pongo mis talentos?"
  L["Where should I put my next talent points for my class and the way I am playing?"] =
    "¿Dónde me conviene poner mis próximos puntos de talento, para mi clase y mi forma de jugar? Respóndeme en español."
  L["What do I sell or keep?"] =
    "¿Qué vendo y qué guardo?"
  L["Looking at my bags, what should I sell and what should I keep?"] =
    "Mirando mis bolsas, ¿qué me conviene vender y qué guardar? Respóndeme en español."
  L["Is anything in my bags better?"] =
    "¿Tengo algo mejor en las bolsas?"
  L["Is any gear in my bags better than what I am wearing?"] =
    "¿Hay en mis bolsas algún equipo mejor que el que llevo puesto? Respóndeme en español."
  L["Stat weights for my class"] =
    "Pesos para mi clase"
  L["What stat weights should I use for my class and role while leveling? Answer with a single line I can type in game, in this exact form: /scout weights int=1 spi=0.8 sta=0.5"] =
    "¿Qué pesos de estadísticas me conviene usar para mi clase y mi rol mientras subo de nivel? Respóndeme en español, con una sola línea que pueda escribir en el juego, exactamente con esta forma: /scout weights int=1 spi=0.8 sta=0.5"
  L["1. Press one of the questions below, or write your own.\n2. A box opens with the text already selected: press Ctrl+C.\n3. Open your AI chat (ChatGPT, Claude, Gemini or any other) and paste with Ctrl+V.\n4. Read the answer. Ask again whenever your character changes."] =
    "1. Presiona una de las preguntas de abajo, o escribe la tuya.\n2. Se abre una caja con el texto ya seleccionado: presiona Ctrl+C.\n3. Abre tu chat de IA (ChatGPT, Claude, Gemini o cualquier otro) y pega con Ctrl+V.\n4. Lee la respuesta. Vuelve a preguntar cada vez que tu personaje cambie."
  L["the settings window could not be built on this client; here is the help instead."] =
    "no se pudo armar la ventana de ajustes en este cliente; va la ayuda en su lugar."
  L["/scout config: a window with every switch and the full help (also on the minimap button)."] =
    "/scout config: una ventana con todos los interruptores y la ayuda completa (también en el botón del minimapa)."
  L["Settings"] =
    "Ajustes"
  L["Help"] =
    "Ayuda"
  L["Apply"] =
    "Aplicar"
  L["Reset"] =
    "Restablecer"
  L["Reminders (master switch)"] =
    "Avisos (interruptor general)"
  L["Bags almost full"] =
    "Bolsas casi llenas"
  L["Gear about to break"] =
    "Equipo a punto de romperse"
  L["Unspent talent points"] =
    "Puntos de talento sin gastar"
  L["Quest log almost full"] = "Registro de misiones casi lleno"
  L["Quest log almost full (%d/%d).%s"] = "Registro de misiones casi lleno (%d/%d).%s"
  L[" Low-level quests you could drop: %s."] = " Misiones de nivel bajo que puedes abandonar: %s."
  L["Pet food is low (%d left): this vendor sells %s."] = "Queda poca comida para la mascota (%d): este vendedor vende %s."
  L["Quest reward: take %s (upgrade, +%.1f points)."] = "Recompensa: elige %s (mejora, +%.1f puntos)."
  L["%s is ready: use it next to this %s for a second herb."] = "%s está listo: úsalo junto a esta %s para sacar una segunda hierba."
  L["Cultivation ready with an herb next to you (tauren; needs the loot arrow)"] =
    "Cultivo listo con una hierba a tu lado (tauren; necesita la flecha de botín)"
  L["Quest reward: %s is a slight upgrade (+%.1f points)."] = "Recompensa: %s es una mejora leve (+%.1f puntos)."
  L["Quest reward: none is an upgrade for you. %s sells for the most (%s)."] =
    "Recompensa: ninguna es mejora para ti. %s es la que más vale al venderla (%s)."
  L["Low ammo or class supplies (shards, reagents)"] =
    "Poca munición o consumibles de clase (fragmentos, componentes)"
  L["No %s left."] = "No queda %s."
  L["Low on %s: %d left."] = "Queda poco de %s: %d."
  L["Pet dead, missing or unhappy (hunters)"] =
    "Mascota muerta, ausente o descontenta (cazadores)"
  L["NEED / GREED advice when a loot roll starts (chat and roll window)"] =
    "Consejo de NECESIDAD / CODICIA cuando empieza una tirada (chat y ventana de dados)"
  L["Score line on gear tooltips"] =
    "Línea de puntaje en los tooltips de equipo"
  L["Minimap button"] =
    "Botón del minimapa"
  L["Stat weights (%s). Stats: %s"] =
    "Pesos de estadísticas (%s). Estadísticas: %s"
  L["Copy summary"] =
    "Copiar resumen"
  L["Start route"] =
    "Iniciar ruta"
  L["Clear route"] =
    "Borrar ruta"
  L["Check my addons"] =
    "Revisar mis addons"
  L["Right-click: copy the summary for an AI"] =
    "Clic derecho: copiar el resumen para una IA"
  L["Drag: move this button"] =
    "Arrastrar: mover este botón"
  L["What TrailScout is for"] =
    "Para qué sirve TrailScout"
  L["It takes a snapshot of your character (quests with progress, gear, bags, talents, professions, party and friends online) so an AI assistant can plan your next steps with you. It never plays for you: it only reads what any addon can read and shows you information."] =
    "Saca una foto de tu personaje (misiones con su progreso, equipo, bolsas, talentos, profesiones, grupo y amigos conectados) para que un asistente de IA planifique contigo los próximos pasos. Nunca juega por ti: solo lee lo que cualquier addon puede leer y te muestra información."
  L["Ask an AI about your character"] =
    "Preguntarle a una IA por tu personaje"
  L["/scout opens a box with a summary of your character. Press Ctrl+C and paste it into any AI chat with your question. /scout <question> puts the question inside the summary. /reload writes the full snapshot to disk for the offline tools; the game only saves addon data on reload or logout."] =
    "/scout abre una caja con un resumen de tu personaje. Presiona Ctrl+C y pégalo en cualquier chat de IA con tu pregunta. /scout <pregunta> mete la pregunta dentro del resumen. /reload escribe la foto completa al disco para las herramientas offline; el juego solo guarda datos de addons al recargar o salir."
  L["Find NPCs, objects and party members"] =
    "Encontrar NPCs, objetos y miembros del grupo"
  L["/whereis <name> finds the nearest NPC or world object with that name: how far it is, an arrow to it and a [Show on map] link. /whereis <party member> follows them, and the name of an item an open quest asks for points at what it comes from (/whereis quest: the nearest of them all). /whereis alone uses your target, /whereis map opens the map again and /whereis off removes the arrow. Needs Questie; TomTom adds the arrow."] =
    "/whereis <nombre> encuentra el NPC u objeto del mundo más cercano con ese nombre: a qué distancia está, una flecha y un link [Ver en mapa]. /whereis <miembro del grupo> lo sigue, y el nombre de un objeto que pide una misión abierta apunta a de dónde sale (/whereis quest: el más cercano de todos). /whereis solo usa tu objetivo, /whereis map vuelve a abrir el mapa y /whereis off saca la flecha. Necesita Questie; TomTom agrega la flecha."
  L["Routes"] =
    "Rutas"
  L["/scout route walks a route stop by stop with waypoints. At a quest stop it tells you that you arrived and waits: type /scout route next when you are done. /scout route <number> jumps to a stop, /scout route list prints every stop, /scout route map <number> opens the world map on a stop and /scout route clear removes the route. A reload resumes where you were. To get a route, press \"Plan a route for me\" on the Start page, ask your AI chat and paste the TSR1 line it answers with; the offline tools can make one too. Needs TomTom, and Questie to place quest stops."] =
    "/scout route recorre una ruta parada por parada con puntos en el mapa. En una parada de misión te avisa que llegaste y espera: escribe /scout route next cuando termines. /scout route <número> salta a una parada, /scout route list muestra todas las paradas, /scout route map <número> abre el mapa grande en una parada y /scout route clear borra la ruta. Al recargar retoma donde estabas. Para conseguir una ruta, presiona \"Ármame una ruta\" en la página Inicio, pregúntale a tu chat de IA y pega la línea TSR1 que te conteste; las herramientas offline también pueden armar una. Necesita TomTom, y Questie para ubicar las paradas de misión."
  L["Loot advice"] =
    "Consejo de botín"
  L["When a loot roll starts, chat says NEED or GREED for you, and every gear tooltip gets a line with how much better or worse the item is than what you wear. /scout <shift-clicked item> checks any item. It works from stat weights. Every class comes with a set for each of its roles (damage, healer, tank): pick yours with the buttons on the Settings page or /scout weights healer. They are TrailScout's estimates for leveling, so tune them there or with /scout weights whenever you know better."] =
    "Cuando empieza una tirada de botín, el chat te dice NECESIDAD o CODICIA, y cada tooltip de equipo suma una línea con cuánto mejor o peor es el item que lo que tienes puesto. /scout <item con shift-clic> revisa cualquier item. Funciona con pesos de estadísticas. Cada clase trae un juego para cada uno de sus roles (daño, sanador, tanque): elige el tuyo con los botones de la página de Ajustes o con /scout weights sanador. Son estimaciones de TrailScout para subir de nivel, así que ajústalos ahí o con /scout weights cuando sepas algo mejor."
  L["Reminders"] =
    "Avisos"
  L["A warning on screen and a sound when your bags are almost full, your gear is about to break or you have a talent point to spend. Hunters also get low ammo and a dead, missing or unhappy pet. Each reminder repeats every five minutes while it lasts and can be switched off on the Settings page."] =
    "Un aviso en pantalla y un sonido cuando tus bolsas están casi llenas, tu equipo está por romperse o tienes un punto de talento para gastar. Los cazadores también reciben poca munición y mascota muerta, ausente o descontenta. Cada aviso se repite cada cinco minutos mientras dure y se puede apagar en la página de Ajustes."
  L["What is saved, and privacy"] =
    "Qué se guarda, y privacidad"
  L["The snapshot also keeps your XP pace, deaths, dungeon runs, known flight paths, recipes and where you accepted each quest. It includes the names of your party members, friends, guild and communities. Everything stays on your computer until you paste or share it: the addon cannot use the internet."] =
    "La foto también guarda tu ritmo de XP, muertes, mazmorras, rutas de vuelo conocidas, recetas y dónde aceptaste cada misión. Incluye los nombres de los miembros de tu grupo, amigos, hermandad y comunidades. Todo queda en tu computadora hasta que lo pegues o compartas: el addon no puede usar internet."
  L["Other addons"] =
    "Otros addons"
  L["Questie and TomTom are optional and only used by /whereis and /scout route. /scout addons lists addons you have that do the same job twice. The offline tools can also read Syndicator (bank and mail) and Auctionator (prices)."] =
    "Questie y TomTom son opcionales y solo los usan /whereis y /scout route. /scout addons lista los addons que tienes que hacen el mismo trabajo dos veces. Las herramientas offline también pueden leer Syndicator (banco y correo) y Auctionator (precios)."
  -- Help and welcome
  L["loaded"] = "cargado"
  L["not installed or disabled"] = "no instalado o desactivado"
  L["Optional addons, only needed for /whereis: Questie %s, TomTom %s."] = "Addons opcionales, solo necesarios para /whereis: Questie %s, TomTom %s."
  L["loaded. Type /scout help to see what it does."] = "cargado. Escribe /scout help para ver qué hace."
  L["TrailScout saves a snapshot of your character (quests, gear, bags, talents, friends) that an AI assistant or the offline tools can read to plan your next steps."] =
    "TrailScout guarda una foto de tu personaje (misiones, equipo, bolsas, talentos, amigos) que un asistente de IA o las herramientas offline pueden leer para planificar tus próximos pasos."
  L["/scout [question]: build the snapshot and open a box to copy a summary into an AI chat."] =
    "/scout [pregunta]: arma la foto y abre una caja para copiar un resumen a un chat de IA."
  L["/reload: writes the full snapshot to disk (the game only saves addon data on reload or logout)."] =
    "/reload: escribe la foto completa al disco (el juego solo guarda datos de addons al recargar o salir)."
  L["/whereis <npc | object | quest item | party member>: finds it, with an arrow (TomTom) and a link to see it on the map. /whereis quest finds the nearest quest item to pick up, /whereis map opens the map again, /whereis off clears the arrow. Needs Questie."] =
    "/whereis <npc | objeto | objeto de misión | miembro del grupo>: lo encuentra, con flecha (TomTom) y un link para verlo en el mapa. /whereis quest busca el objeto de misión más cercano para recoger, /whereis map vuelve a abrir el mapa, /whereis off borra la flecha. Necesita Questie."
  L["/scout <shift-clicked item>: NEED or GREED verdict against what you wear."] =
    "/scout <item con shift-clic>: veredicto de NECESIDAD o CODICIA contra lo que tienes puesto."
  L["/scout abilities: lists what you have learned, each ability with its highest rank, and your skills with their level."] =
    "/scout abilities: lista lo que tienes aprendido, cada habilidad con su rango más alto, y tus habilidades de profesión con su nivel."
  L["the spellbook is not loaded yet: try again in a moment."] = "el libro de hechizos todavía no cargó: prueba de nuevo en un momento."
  L["abilities you know, with the highest rank learned:"] = "habilidades que conoces, con el rango más alto aprendido:"
  L["Skills"] = "Profesiones"
  L["abilities (highest rank learned): "] = "habilidades (rango más alto aprendido): "
  L["/scout weights: show or set the stat weights used for loot advice and tooltips."] =
    "/scout weights: muestra o cambia los pesos de estadísticas del consejo de botín y los tooltips."
  L["/scout alerts [on|off]: warnings for bags, durability, talent points, and ammo and pet for hunters."] =
    "/scout alerts [on|off]: avisos de bolsas, durabilidad, puntos de talento, y munición y mascota para cazadores."
  L["/scout route [next|<n>|list|map <n>|path on/off|clear]: walk the loaded route, one TomTom waypoint per stop; list prints every stop, map <n> opens the world map on one and path chooses whether Shortest Path Forever shows the way. /scout import <TSR1 line>: load the route an AI chat gave you."] =
    "/scout route [next|<n>|list|map <n>|path on/off|clear]: recorre la ruta cargada, un punto de TomTom por parada; list muestra todas las paradas, map <n> abre el mapa grande en una y path elige si Shortest Path Forever muestra el camino. /scout import <línea TSR1>: carga la ruta que te dio un chat de IA."
  L["route finished."] = "ruta terminada."
  L["Shortest Path Forever shows the way to each stop. /scout route path off goes back to TomTom's straight arrow."] =
    "Shortest Path Forever muestra el camino a cada parada. /scout route path off vuelve a la flecha recta de TomTom."
  L["Follow the real path (Shortest Path Forever)"] = "Seguir el camino real (Shortest Path Forever)"
  L["Follow the real path: needs the addon Shortest Path Forever"] = "Seguir el camino real: necesita el addon Shortest Path Forever"
  L["On: Shortest Path Forever draws the way to each stop along roads, flights and zeppelins. Off: TomTom's arrow points straight at the stop. Same as /scout route path on/off."] =
    "Activado: Shortest Path Forever dibuja el camino a cada parada por calles, vuelos y zepelines. Desactivado: la flecha de TomTom apunta derecho a la parada. Igual que /scout route path on/off."
  L["route: TomTom's arrow shows the way again."] = "ruta: la flecha de TomTom vuelve a mostrar el camino."
  L["route: Shortest Path Forever shows the way to each stop."] = "ruta: Shortest Path Forever muestra el camino a cada parada."
  L["route: Shortest Path Forever is not installed; TomTom's arrow shows the way."] =
    "ruta: Shortest Path Forever no está instalado; la flecha de TomTom muestra el camino."
  L["already done, skipped: %s"] = "ya está hecho, se salta: %s"
  L["route cleared."] = "ruta borrada."
  L["next stop: %s (%d of %d)"] = "próxima parada: %s (%d de %d)"
  L["Route"] = "Ruta"
  L["Follow route"] = "Seguir ruta"
  L["Next stop"] = "Siguiente parada"
  L["Previous stop"] = "Parada anterior"
  L["View route"] = "Ver ruta"
  L["Quests"] = "Misiones"
  L["Copy for an AI"] = "Copiar para una IA"
  L["Tick the box at the left of one or more quests first, then press Copy for an AI."] =
    "Marca primero la casilla a la izquierda de una o más misiones y después presiona Copiar para una IA."
  L["Opens the world map on the zone where this quest starts, and points the arrow at it."] =
    "Abre el mapa grande en la zona donde empieza esta misión y apunta la flecha hacia ahí."
  L["Tick the quests you are interested in, then press this: a box opens with your character's summary and those quests, to paste into an AI chat and get a route back."] =
    "Marca las misiones que te interesan y presiona esto: se abre una caja con el resumen de tu personaje y esas misiones, para pegar en un chat de IA y que te devuelva una ruta."
  L["Green tick: the game knows the quest. Red cross: it does not, the quest may be gone. Tick the ones you want and press Copy for an AI."] =
    "Tilde verde: el juego conoce la misión. Cruz roja: no la conoce, puede que ya no exista. Marca las que quieras y presiona Copiar para una IA."
  L["The game does not know this quest: it is in the quest database, but it may be gone from Forever."] =
    "El juego no conoce esta misión: está en la base de datos de misiones, pero puede que ya no exista en Forever."
  L["The game knows this quest."] = "El juego conoce esta misión."
  L["From the quest database only: the game has not confirmed it yet."] =
    "Solo de la base de datos de misiones: el juego todavía no la confirmó."
  L["level %d (from %d)"] = "nivel %d (desde el %d)"
  L["starts at %s, map %d %.1f %.1f (%s)"] = "empieza en %s, mapa %d %.1f %.1f (%s)"
  L["start place unknown"] = "no se sabe dónde empieza"
  L["reward better than my gear: %s (+%.1f)"] = "recompensa mejor que mi equipo: %s (+%.1f)"
  L["no reward better than my gear"] = "ninguna recompensa mejor que mi equipo"
  L["rewards unknown"] = "recompensas desconocidas"
  L["the game does not know this quest, it may be gone"] = "el juego no conoce esta misión, puede que ya no exista"
  L["the game knows this quest"] = "el juego conoce esta misión"
  L["from the quest database only, not confirmed by the game"] = "solo de la base de datos de misiones, sin confirmar por el juego"
  L["I want to pick up and do the quests listed below, which I do not have yet. Tell me which are worth the trip and in what order, fitting them in with the quests already in my log, and say which ones need a group. Explain it briefly, then end with ONE line I can paste into the game, in this exact form: TSR1; route name; at 1424 63.8 35.6 Pick up Quest name; q123; t123. at = a place by its map number and coordinates (use the ones given for each quest to pick it up), q123 = go do quest 123, t123 = turn it in."] =
    "Quiero tomar y hacer las misiones de la lista de abajo, que todavía no tengo. Dime cuáles valen el viaje y en qué orden, combinándolas con las misiones que ya están en mi registro, y cuáles necesitan grupo. Explícalo en pocas palabras y termina con UNA línea que pueda pegar en el juego, exactamente con esta forma: TSR1; nombre de la ruta; at 1424 63.8 35.6 Tomar Nombre de la misión; q123; t123. at = un lugar por su número de mapa y coordenadas (usa los que se dan para tomar cada misión), q123 = ir a hacer la misión 123, t123 = entregarla."
  L["Q"] = "M"
  L["Quests you can pick up now"] = "Misiones que puedes tomar ahora"
  L["Every quest you could pick up now, anywhere: by XP, by reward, solo or group."] =
    "Todas las misiones que podrías tomar ahora, en cualquier zona: por XP, por recompensa, solo o en grupo."
  L["Order by"] = "Ordenar por"
  L["XP"] = "XP"
  L["Reward"] = "Recompensa"
  L["Zone"] = "Zona"
  L["Refresh"] = "Actualizar"
  L["Solo"] = "Solo"
  L["Group (elite)"] = "Grupo (élite)"
  L["Dungeon"] = "Calabozo"
  L["Raid"] = "Banda"
  L["Rewards"] = "Recompensas"
  L["From the quest database: the game has not confirmed these rewards yet."] =
    "De la base de datos de misiones: el juego todavía no confirmó estas recompensas."
  L["Most experience first, at your level. Same as /scout quests xp."] =
    "Primero las que dan más experiencia a tu nivel. Igual que /scout quests xp."
  L["The quests whose reward improves your gear most first, by your stat weights. Same as /scout quests items."] =
    "Primero las misiones cuya recompensa mejora más tu equipo, según tus pesos de estadísticas. Igual que /scout quests items."
  L["Grouped by the zone where each quest starts, to plan a trip. Same as /scout quests zone."] =
    "Agrupadas por la zona donde empieza cada misión, para planear un viaje. Igual que /scout quests zone."
  L["Surveys the quests again: after turning quests in, levelling up or learning a profession."] =
    "Vuelve a revisar las misiones: después de entregar misiones, subir de nivel o aprender una profesión."
  L["Quests with no elite, dungeon or raid in them."] = "Misiones sin élites, calabozos ni bandas."
  L["Quests the game marks as group quests, and quests that ask for an elite."] =
    "Misiones que el juego marca como de grupo, y misiones que piden un élite."
  L["Quests done inside a dungeon or a raid."] = "Misiones que se hacen dentro de un calabozo o una banda."
  L["Level %d, from level %d. %s."] = "Nivel %d, desde el nivel %d. %s."
  L["My level"] = "A mi nivel"
  L["The level is the game's own; the quest database says %d."] = "El nivel es el del juego; la base de misiones dice %d."
  L["Leaves out quests four or more levels above you. Untick it to see every quest the game would give you."] =
    "Deja afuera las misiones cuatro o más niveles por encima del tuyo. Destíldala para ver todas las que el juego te daría."
  L["%d more are well above your level: untick \"My level\"."] = "Hay %d más muy por encima de tu nivel: destilda \"A mi nivel\"."
  L["Where it starts is not in the database: an item or an event starts it."] =
    "Dónde empieza no está en la base de datos: la inicia un objeto o un evento."
  L["The game has not said what this quest rewards."] = "El juego todavía no dijo qué recompensa da esta misión."
  L["Click: arrow to where it starts"] = "Clic: flecha hacia donde empieza"
  L["This list needs the addon Questie: it knows which quests are open to you."] =
    "Esta lista necesita el addon Questie: es el que sabe qué misiones tienes disponibles."
  L["%d quests you can pick up now: %d solo, %d group, %d dungeon. Showing %d. Reward: + is the gain over what you wear, - nothing better, ? the game has not said yet."] =
    "%d misiones que puedes tomar ahora: %d solo, %d de grupo, %d de calabozo. Se muestran %d. Recompensa: + es la mejora sobre lo que llevas, - nada mejor, ? el juego todavía no lo dijo."
  L["/scout quests [xp|items|zone] [solo|group|dungeon|all] [level|high]: every quest you could pick up now, anywhere in the world, ordered by XP, by how much its reward improves your gear or by zone, with solo, group and dungeon quests told apart. Needs Questie."] =
    "/scout quests [xp|items|zone] [solo|group|dungeon|all] [level|high]: todas las misiones que podrías tomar ahora, en cualquier parte del mundo, ordenadas por XP, por cuánto mejora tu equipo su recompensa o por zona, distinguiendo las de solo, de grupo y de calabozo. Necesita Questie."
  L["Restart route"] = "Reiniciar ruta"
  L["Stop on map"] = "Parada en el mapa"
  L["Route buttons under the floating button"] = "Botones de ruta debajo del botón flotante"
  L["Hide the route buttons"] = "Ocultar los botones de ruta"
  L["Show the route buttons"] = "Mostrar los botones de ruta"
  L["Clear route"] = "Borrar ruta"
  L["Go"] = "Ir"
  L["Click a stop to see it on the world map. Go makes it the current stop."] =
    "Haz clic en una parada para verla en el mapa grande. Ir la vuelve la parada actual."
  L["%s %s (%s %.1f, %.1f)"] = "%s %s (%s %.1f, %.1f)"
  L["there is no stop %s: the route has %d."] = "no existe la parada %s: la ruta tiene %d."
  L["world map opened on %s (%s %.1f, %.1f)."] = "mapa grande abierto en %s (%s %.1f, %.1f)."
  L["you reached %s. Type /scout route next when you are done here."] = "llegaste a %s. Escribe /scout route next cuando termines aquí."
  L["no route loaded. Press \"Plan a route for me\" in the TrailScout window, ask your AI chat and paste the line it gives you there. The offline tools can write one too (tools/map_route.py --addon)."] =
    "no hay ruta cargada. Presiona \"Ármame una ruta\" en la ventana de TrailScout, pregúntale a tu chat de IA y pega ahí la línea que te dé. Las herramientas offline también pueden escribir una (tools/map_route.py --addon)."
  L["Plan a route for me"] = "Ármame una ruta"
  L["Plan a route for my quests: the order to do them and where to turn each one in. Explain it briefly, then end with ONE line I can paste into the game, in this exact form: TSR1; route name; q123; t123; find Npc Name; at 1424 63.8 35.6 Place name. q123 = go do quest 123 and t123 = turn it in (123 is the number after Q in my summary; [OK] quests only need the turn-in), find = an NPC or object by its exact name, at = a place by the map number in my summary and its coordinates. Prefer q and t: the game finds those places itself."] =
    "Arma una ruta para mis misiones: el orden para hacerlas y dónde entregar cada una. Explícala brevemente en español y termina con UNA línea que pueda pegar en el juego, exactamente con esta forma: TSR1; nombre de la ruta; q123; t123; find Nombre del PNJ; at 1424 63.8 35.6 Nombre del lugar. q123 = ir a hacer la misión 123 y t123 = entregarla (123 es el número después de la Q en mi resumen; las misiones [OK] solo necesitan la entrega), find = un PNJ u objeto por su nombre exacto, at = un lugar por el número de mapa de mi resumen y sus coordenadas. Prefiere q y t: el juego encuentra esos lugares solo."
  L["Paste a route from your AI chat"] = "Pega una ruta de tu chat de IA"
  L["Start this route"] = "Empezar esta ruta"
  L["Paste the line that starts with TSR1 (Ctrl+V) and press the button. Quest stops need Questie; the arrow needs TomTom."] =
    "Pega la línea que empieza con TSR1 (Ctrl+V) y presiona el botón. Las paradas de misión necesitan Questie; la flecha necesita TomTom."
  L["that is not a route line: it has to start with TSR1. Get one with the \"Plan a route for me\" question."] =
    "eso no es una línea de ruta: tiene que empezar con TSR1. Consigue una con la pregunta \"Ármame una ruta\"."
  L["Route from the AI"] = "Ruta de la IA"
  L["route imported: %s (%d stops)."] = "ruta importada: %s (%d paradas)."
  L["no stop of that route could be placed on the map."] = "no se pudo ubicar en el mapa ninguna parada de esa ruta."
  L["%d stops left out: %s"] = "%d paradas quedaron afuera: %s"
  L["Questie is needed"] = "hace falta Questie"
  -- Class reminders and the ready check
  L["Class buff, weapon imbue or shield missing"] = "Falta un beneficio de clase, el encantamiento del arma o el escudo"
  L["%s is not up: cast it."] = "%s no está activo: lánzalo."
  L["Your weapon has no imbue: cast a weapon enchant."] = "Tu arma no tiene encantamiento: lanza uno de arma."
  L["No demon out: summon one."] = "Sin demonio: invoca uno."
  L["You are set as tank and have no shield equipped."] = "Tu rol es tanque y no tienes escudo equipado."
  L["Drinks are low (%d left): this vendor sells %s."] = "Queda poca bebida (%d): este vendedor vende %s."
  L["gear %d%%"] = "equipo %d%%"
  L["bags %d free"] = "bolsas %d libres"
  L["ammo %d"] = "munición %d"
  L["drinks %d"] = "bebidas %d"
  L["bandages %d"] = "vendas %d"
  L["ready"] = "listo"
  L["/scout ready: says in party chat what you are short of before a dungeon (gear, bags, supplies, drinks); members with TrailScout answer with theirs."] =
    "/scout ready: dice en el chat de grupo qué te falta antes de una mazmorra (equipo, bolsas, consumibles, bebidas); quienes tengan TrailScout responden con lo suyo."
  -- Sharing a route with the group
  L["TrailScout route \"%s\", stop %d of %d: %s %.1f, %.1f: %s"] = "Ruta TrailScout \"%s\", parada %d de %d: %s %.1f, %.1f: %s"
  L["you are not in a group: there is nobody to share the route with."] =
    "no estás en un grupo: no hay con quién compartir la ruta."
  L["route sent to your group (%d stops). Members with TrailScout take it with /scout share accept."] =
    "ruta enviada a tu grupo (%d paradas). Quienes tengan TrailScout la toman con /scout share accept."
  L["%s shared a route: %s (%d stops). Type /scout share accept to follow it."] =
    "%s compartió una ruta: %s (%d paradas). Escribe /scout share accept para seguirla."
  L["nobody has shared a route with you in this session."] = "nadie compartió una ruta contigo en esta sesión."
  L["route from %s loaded: %s (%d stops)."] = "ruta de %s cargada: %s (%d paradas)."
  -- Quest shares blocked by a missing earlier quest
  L["%s cannot take %s yet: an earlier quest of the chain is missing."] =
    "%s todavía no puede tomar %s: le falta una misión anterior de la cadena."
  L["quest before it:"] = "misión anterior:"
  L["Accept"] = "Aceptar"
  L["Macro attack on/off"] = "Ataque de la macro sí/no"
  L["Whether the Scout macro also starts attacking, or only targets and marks. Same as /scout macro attack and /scout macro noattack."] =
    "Si la macro Scout también empieza a atacar, o solo apunta y marca. Igual que /scout macro attack y /scout macro noattack."
  L["The Scout macro now starts attacking."] = "La macro Scout ahora empieza a atacar."
  L["The Scout macro only targets and marks now."] = "La macro Scout ahora solo apunta y marca."
  L["Stop the macro"] = "Detener la macro"
  L["Stops updating the Scout macro; Write the macro turns it back on. Same as /scout macro off."] =
    "Deja de actualizar la macro Scout; Escribir la macro la vuelve a activar. Igual que /scout macro off."
  L["Nearest quest item"] = "Objeto de misión más cercano"
  L["Arrow and icon on the nearest corpse with loot (the interact key loots it)"] =
    "Flecha e icono sobre el cadáver con botín más cercano (la tecla de interactuar lo saquea)"
  L["This client does not let addons change that setting."] = "Este cliente no deja que los addons cambien ese ajuste."
  L["That setting cannot be changed in combat; try again after the fight."] =
    "Ese ajuste no se puede cambiar en combate; prueba de nuevo después de la pelea."
  L["The nearest corpse with loot now gets an arrow and an icon when you are near. Give a key to Interact with Target in the game's key bindings to loot without clicking."] =
    "El cadáver con botín más cercano ahora lleva una flecha y un icono cuando estás cerca. Asigna una tecla a Interactuar con objetivo en los atajos de teclado del juego para saquear sin hacer clic."
  L["Loot icon off: the game's settings are back as they were."] =
    "Icono de botín desactivado: los ajustes del juego volvieron a como estaban."
  L["Points at the nearest thing an open quest asks you to pick up: the chest, plant or mob it comes from. Same as /whereis quest."] =
    "Apunta a lo más cercano que una misión abierta te pide recoger: el cofre, la planta o el enemigo del que sale. Igual que /whereis quest."
  L["%s tried to share %s with you, but an earlier quest is missing; Questie does not know that quest, so the chain cannot be shown."] =
    "%s intentó compartir %s contigo, pero falta una misión anterior; Questie no conoce esa misión, así que no se puede mostrar la cadena."
  L["the chain begins at:"] = "la cadena empieza en:"
  L["%s (%d) - starts from the item %s"] = "%s (%d) - empieza con el objeto %s"
  L["%s (%d): already in your log, finish it"] = "%s (%d): ya está en tu registro, termínala"
  L["%s tried to share %s with you; Questie finds no missing earlier quest (another requirement may block it)."] =
    "%s intentó compartirte %s; Questie no encuentra ninguna misión anterior pendiente (puede bloquearla otro requisito)."
  L["%s tried to share %s with you. Earlier quests missing: %d. Start with:"] =
    "%s intentó compartirte %s. Misiones anteriores pendientes: %d. Empieza por:"
  L["%s: %d earlier quests missing for %s. Starts with %s"] =
    "%s: le faltan %d misiones anteriores para %s. Empieza por %s"
  L["/scout share: send the loaded route to your group. /scout share quiet skips the party chat line; /scout share accept takes a route someone sent you."] =
    "/scout share: envía la ruta cargada a tu grupo. /scout share quiet no escribe en el chat de grupo; /scout share accept toma una ruta que te enviaron."
  L["/scout share: sends the loaded route to your group; members with TrailScout take it with /scout share accept, everyone else sees the current stop in party chat."] =
    "/scout share: envía la ruta cargada a tu grupo; quienes tengan TrailScout la toman con /scout share accept, y los demás ven la parada actual en el chat de grupo."
  -- Quest target macro
  L["The Scout macro is no longer updated. /scout macro turns it back on."] =
    "La macro Scout ya no se actualiza. /scout macro la vuelve a activar."
  L["/scout macro [attack|noattack|off]: writes a macro named Scout that targets the mobs of your quests. /scout macro add <name> (or your target), remove <name>, clear: your own targets. skip <name>, unskip <name>: leave a quest mob out. only [off]: only your own targets. targets: a window for all of it."] =
    "/scout macro [attack|noattack|off]: escribe una macro llamada Scout que selecciona a los enemigos de tus misiones. /scout macro add <nombre> (o tu objetivo), remove <nombre>, clear: tus propios objetivos. skip <nombre>, unskip <nombre>: dejar fuera a un enemigo de misión. only [off]: solo tus objetivos. targets: una ventana para todo eso."
  L["%s is already taken by another player: press the Scout macro again for the next enemy."] =
    "%s ya es de otro jugador: presiona la macro Scout otra vez para pasar al siguiente enemigo."
  L["Scout macro targets"] = "Objetivos de la macro Scout"
  L["1. Your own targets"] = "1. Tus propios objetivos"
  L["Type names separated by commas, or target a mob now: its name is added by itself."] = "Escribe nombres separados por comas, o selecciona un enemigo ahora: su nombre se agrega solo."
  L["2. Quest mobs near you"] = "2. Enemigos de misión cerca de ti"
  L["Untick the ones you do not want in the macro. The quest stays in your log."] = "Desmarca los que no quieres en la macro. La misión sigue en tu registro."
  L["No quest mobs near you right now."] = "No hay enemigos de misión cerca de ti ahora."
  L["Only my own targets: leave every quest mob out"] = "Solo mis objetivos: dejar fuera a todos los enemigos de misión"
  L["Scout macro, quest mobs left out: %s."] = "Macro Scout, enemigos de misión que quedan fuera: %s."
  L["Scout macro: only your own targets, no quest mobs. /scout macro only off brings them back."] = "Macro Scout: solo tus objetivos, sin enemigos de misión. /scout macro only off los trae de vuelta."
  L["Scout macro: your own targets and your quest mobs."] = "Macro Scout: tus objetivos y los enemigos de tus misiones."
  L["Add my target"] = "Agregar mi objetivo"
  L["Save"] = "Guardar"
  L["Cancel"] = "Cancelar"
  L["Target a mob first (players cannot go in the macro)."] = "Selecciona primero a un enemigo (los jugadores no pueden ir en la macro)."
  L["Scout macro, your targets: %s."] = "Macro Scout, tus objetivos: %s."
  L["Macro targets"] = "Objetivos de la macro"
  L["Write the macro"] = "Escribir la macro"
  L["Opens a window to choose what the Scout macro targets: add mobs of your own by name or by targeting them, and untick the quest mobs you do not want. Same as /scout macro targets."] =
    "Abre una ventana para elegir a quién selecciona la macro Scout: agrega enemigos tuyos por nombre o seleccionándolos, y desmarca los enemigos de misión que no quieres. Igual que /scout macro targets."
  L["Macros cannot be changed in combat; try again after the fight."] =
    "Las macros no se pueden cambiar en combate; prueba de nuevo después de la pelea."
  L["No free macro slot: delete a character macro and try again."] =
    "No queda lugar para macros: borra una macro del personaje y prueba de nuevo."
  L["This client does not let addons write macros."] = "Este cliente no deja que los addons escriban macros."
  L["No quest mobs near you right now. The Scout macro fills in by itself when there are."] =
    "No hay enemigos de misión cerca en este momento. La macro Scout se completa sola cuando los haya."
  L["Scout macro: %s."] = "Macro Scout: %s."
  L["Drag the Scout macro from /macro to an action bar. It targets the nearest quest mob, marks it with a skull, pings it and attacks; it updates by itself outside combat."] =
    "Arrastra la macro Scout desde /macro a una barra de acción. Selecciona al enemigo de misión más cercano, lo marca con una calavera, lo señala y ataca; se actualiza sola fuera de combate."
  L["/scout macro: writes a macro named Scout that targets, marks and attacks the mobs of your quests. /scout macro noattack only targets and marks; /scout macro off stops updating it. /scout macro add <name> puts a mob of your choice in it (your target when no name is given); /scout macro targets opens a window for the list."] =
    "/scout macro: escribe una macro llamada Scout que selecciona, marca y ataca a los enemigos de tus misiones. /scout macro noattack solo selecciona y marca; /scout macro off deja de actualizarla. /scout macro add <nombre> le agrega un enemigo que elijas (tu objetivo si no das nombre); /scout macro targets abre una ventana con la lista."
  L["name not found"] = "nombre no encontrado"
  L["no known place"] = "sin lugar conocido"
  L["no place known for this quest"] = "sin lugar conocido para esta misión"
  L["not understood"] = "no se entendió"
  L["Turn in"] = "Entregar"
  L["Quest"] = "Misión"
  L["go there"] = "ir al lugar"
  L["(where you accepted it; the turn-in may be elsewhere)"] = "(donde la aceptaste; la entrega puede ser en otro lado)"
  L["route \"%s\": %d stops."] = "ruta \"%s\": %d paradas."
  L["new route loaded: %s (%d stops). Type /scout route to start."] = "ruta nueva cargada: %s (%d paradas). Escribe /scout route para empezar."
  L["/scout addons: loaded addons that do the same job. /scout addons load: measures for 30 seconds which addons use the most memory and CPU, to find the one slowing the game; /scout addons copy opens the last report to copy. /scout addons errors: the Lua errors of every addon this session."] =
    "/scout addons: addons cargados que hacen el mismo trabajo. /scout addons load: mide durante 30 segundos qué addons usan más memoria y CPU, para encontrar el que pone lento el juego; /scout addons copy abre el último reporte para copiarlo. /scout addons errors: los errores de Lua de cada addon en esta sesión."
  L["addon load over %d s: %d addons, %.1f MB, %d fps, sorted by %s."] = "carga de addons en %d s: %d addons, %.1f MB, %d fps, ordenados por %s."
  L["CPU time"] = "tiempo de CPU"
  L["time per frame"] = "tiempo por cuadro"
  L["memory allocated"] = "memoria reservada"
  L["no CPU numbers on this client yet: type /console scriptProfile 1, then /reload, and run it again. Turn it off afterwards (/console scriptProfile 0 and /reload): measuring slows the game."] =
    "este cliente todavía no da números de CPU: escribe /console scriptProfile 1, luego /reload, y repítelo. Apágalo después (/console scriptProfile 0 y /reload): medir pone más lento el juego."
  L["Addon load report (%d characters), already selected: just press Ctrl+C."] = "Reporte de carga de addons (%d caracteres), ya seleccionado: solo presiona Ctrl+C."
  L["full report, ready to paste to someone:"] = "reporte completo, listo para pegárselo a alguien:"
  L["Copy the report"] = "Copiar el reporte"
  L["%.2f ms/frame"] = "%.2f ms/cuadro"
  L["peak %.1f ms"] = "pico %.1f ms"
  L["Playing in a group"] = "Jugar en grupo"
  L["/scout share sends the loaded route to your party: members with TrailScout take it with /scout share accept, everyone else reads the current stop in party chat. /scout ready says in party chat what you are short of before a dungeon. When sharing a quest fails because the other player is missing an earlier one, chat says which quest that is and where its chain starts."] =
    "/scout share le envía la ruta cargada a tu grupo: los miembros con TrailScout la toman con /scout share accept, y los demás leen la parada actual en el chat del grupo. /scout ready dice en el chat del grupo qué te falta antes de una mazmorra. Cuando compartir una misión falla porque al otro jugador le falta una anterior, el chat dice cuál es esa misión y dónde empieza su cadena."
  L["The Scout macro"] = "La macro Scout"
  L["/scout macro writes a macro named Scout that targets the mobs of your open quests near you, marks the one it finds and attacks. Drag it to a bar once: it keeps itself up to date as your quests and position change. /scout macro noattack only targets and marks, /scout macro off stops updating it."] =
    "/scout macro escribe una macro llamada Scout que selecciona a los enemigos de tus misiones abiertas que tienes cerca, marca al que encuentra y ataca. Arrástrala a una barra una sola vez: se actualiza sola cuando cambian tus misiones y tu posición. /scout macro noattack solo selecciona y marca, /scout macro off deja de actualizarla."
  L["Your abilities, and a slow game"] = "Tus habilidades, y un juego lento"
  L["The Tools page of this window has a button for each of these, and shows the answer in a box you can copy. /scout abilities lists what you have learned: each ability with its highest rank, and your professions with their level. /scout addons load watches every addon for 30 seconds and ranks them by what they cost, to find the one slowing the game; /scout addons copy opens the last report to paste to someone. /scout addons errors lists the Lua errors each addon raised this session: one that keeps failing slows the game too."] =
    "La página Herramientas de esta ventana tiene un botón para cada una de estas cosas y muestra la respuesta en un cuadro que puedes copiar. /scout abilities lista lo que tienes aprendido: cada habilidad con su rango más alto, y tus profesiones con su nivel. /scout addons load observa cada addon durante 30 segundos y los ordena por lo que cuestan, para encontrar el que pone lento el juego; /scout addons copy abre el último reporte para pegárselo a alguien. /scout addons errors lista los errores de Lua que tuvo cada addon en esta sesión: uno que falla todo el tiempo también pone lento el juego."
  L["blocked action: "] = "acción bloqueada: "
  L["errors cannot be counted here: another addon owns the error handler, or this client does not allow it."] =
    "aquí no se pueden contar los errores: otro addon maneja los errores, o este cliente no lo permite."
  L["no addon errors this session."] = "ningún addon tuvo errores en esta sesión."
  L["addon errors this session, most first:"] = "errores de addons en esta sesión, de más a menos:"
  L["%s: %d errors (%d different). First: %s"] = "%s: %d errores (%d distintos). El primero: %s"
  L["%d errors"] = "%d errores"
  L["Addon errors"] = "Errores de addons"
  L["Lua errors and blocked actions of every addon this session, most first. An addon that keeps raising errors slows the game. Same as /scout addons errors."] =
    "Errores de Lua y acciones bloqueadas de cada addon en esta sesión, de más a menos. Un addon que tira errores todo el tiempo pone lento el juego. Igual que /scout addons errors."
  L["Tools"] = "Herramientas"
  L["My abilities"] = "Mis habilidades"
  L["Last addon report"] = "Último reporte"
  L["Measure addon load"] = "Medir addons"
  L["Share route"] = "Compartir ruta"
  L["Ready check"] = "¿Listos?"
  L["Scout macro"] = "Macro Scout"
  L["Your character"] = "Tu personaje"
  L["Group"] = "Grupo"
  L["Result"] = "Resultado"
  L["Select all"] = "Seleccionar todo"
  L["then Ctrl+C to copy"] = "y luego Ctrl+C para copiar"
  L["Selects the whole text: then press Ctrl+C to copy it and paste it anywhere."] = "Selecciona todo el texto: luego presiona Ctrl+C para copiarlo y pégalo donde quieras."
  L["Ask an AI about your character, find an NPC, or paste a route."] = "Pregúntale a una IA sobre tu personaje, busca un NPC o pega una ruta."
  L["The stops of the loaded route, with the plan's notes."] = "Las paradas de la ruta cargada, con las notas del plan."
  L["Your abilities, which addon slows the game, and group commands."] = "Tus habilidades, qué addon pone lento el juego y los comandos de grupo."
  L["Switch each reminder on or off and set your stat weights."] = "Activa o desactiva cada aviso y ajusta tus pesos de estadísticas."
  L["Every feature explained, with its commands."] = "Cada función explicada, con sus comandos."
  L["Every ability you know with its highest rank, and your professions with their level. Same as /scout abilities."] = "Cada habilidad que conoces con su rango más alto, y tus profesiones con su nivel. Igual que /scout abilities."
  L["Watches every addon for 30 seconds to find the one slowing the game. Keep playing; the report appears here. Same as /scout addons load."] = "Observa cada addon durante 30 segundos para encontrar el que pone lento el juego. Sigue jugando; el reporte aparece aquí. Igual que /scout addons load."
  L["The last measurement again, one addon per line."] = "La última medición otra vez, un addon por línea."
  L["Lists the addons you have that do the same job twice. Same as /scout addons."] = "Lista los addons que tienes que hacen el mismo trabajo dos veces. Igual que /scout addons."
  L["Sends the loaded route to your party. Same as /scout share."] = "Le envía la ruta cargada a tu grupo. Igual que /scout share."
  L["Says in party chat what you are short of before a dungeon. Same as /scout ready."] = "Dice en el chat del grupo qué te falta antes de una mazmorra. Igual que /scout ready."
  L["Writes a macro named Scout that targets and marks the mobs of your quests: drag it to a bar. Same as /scout macro."] = "Escribe una macro llamada Scout que selecciona y marca a los enemigos de tus misiones: arrástrala a una barra. Igual que /scout macro."
  L["Opens a box with the summary of your character to paste into an AI chat. Same as /scout."] = "Abre una caja con el resumen de tu personaje para pegarlo en un chat de IA. Igual que /scout."
  L["Starts the loaded route at its first open stop. Same as /scout route."] = "Empieza la ruta cargada en su primera parada pendiente. Igual que /scout route."
  L["Takes the route's waypoints off the map. Same as /scout route clear."] = "Quita del mapa los puntos de la ruta. Igual que /scout route clear."
  L["Lists the addons you have that do the same job twice, in chat. Same as /scout addons."] = "Lista en el chat los addons que tienes que hacen el mismo trabajo dos veces. Igual que /scout addons."
  L["(or /scout addons copy)"] = "(o /scout addons copy)"
  L["no addon load report yet: type /scout addons load."] = "todavía no hay reporte de carga de addons: escribe /scout addons load."
  L["already measuring, wait for the report."] = "ya está midiendo, espera el reporte."
  L["This client has no timers: the addon load cannot be measured."] = "Este cliente no tiene temporizadores: no se puede medir la carga de addons."
  L["measuring addon load for %d seconds. Keep playing as usual (a fight or a city is the best test)."] = "midiendo la carga de addons durante %d segundos. Sigue jugando normal (una pelea o una ciudad es la mejor prueba)."
  L["Privacy: the snapshot and the copy box include names of party members, friends, guild and communities. It stays on your computer until you paste or share it."] =
    "Privacidad: la foto y la caja de copiar incluyen nombres de miembros del grupo, amigos, hermandad y comunidades. Queda en tu computadora hasta que la pegues o compartas."
end

-- A string value that is safe to store: client APIs can return restricted ("secret") values,
-- and any operation on one raises an error, so a value that survives a comparison inside
-- pcall is a plain one.
local function plainText(value)
  if type(value) ~= "string" then return nil end
  local ok = pcall(function() return value == value end)
  return ok and value or nil
end

-- Per-character switches, changed from the settings window ("/scout config"). Stored in
-- TrailScoutHistory.settings; a feature is on unless its key was explicitly set to false.
--   tooltip, lootAdvice, minimap, floating, alert_ammo, alert_pet, alert_bags, alert_durability,
--   alert_talents
local function setting(key)
  local h = TrailScoutHistory
  local s = h and h.settings
  return not (type(s) == "table" and s[key] == false)
end

local function setSetting(key, value)
  TrailScoutHistory = TrailScoutHistory or {}
  local h = TrailScoutHistory
  h.settings = h.settings or {}
  h.settings[key] = value and true or false
end

local function itemIdFromLink(link)
  if not link then return nil end
  return tonumber(link:match("item:(%d+)"))
end

local function itemNameFromLink(link)
  if not link then return nil end
  return link:match("%[(.-)%]")
end

-- Short stat keys so the saved file stays readable.
local STAT_KEYS = {
  ITEM_MOD_AGILITY_SHORT = "agi",
  ITEM_MOD_STAMINA_SHORT = "sta",
  ITEM_MOD_STRENGTH_SHORT = "str",
  ITEM_MOD_INTELLECT_SHORT = "int",
  ITEM_MOD_SPIRIT_SHORT = "spi",
  RESISTANCE0_NAME = "armor",
  ITEM_MOD_DAMAGE_PER_SECOND_SHORT = "dps",
  ITEM_MOD_ATTACK_POWER_SHORT = "ap",
  ITEM_MOD_RANGED_ATTACK_POWER_SHORT = "rap",
  ITEM_MOD_CRIT_RATING_SHORT = "crit",
  ITEM_MOD_HIT_RATING_SHORT = "hit",
  ITEM_MOD_CRIT_SPELL_RATING_SHORT = "spellcrit",
  ITEM_MOD_HIT_SPELL_RATING_SHORT = "spellhit",
  ITEM_MOD_SPELL_POWER_SHORT = "sp",
  ITEM_MOD_SPELL_HEALING_DONE_SHORT = "heal",
  ITEM_MOD_POWER_REGEN0_SHORT = "mp5",
  -- The name Forever's GetItemStats uses for "Equip: Restores 2 mana per 5 sec."; without it
  -- the stat was saved under its raw key and left out of every gear score.
  ITEM_MOD_MANA_REGENERATION_SHORT = "mp5",
}

-- Forever's GetItemStats gives crit and hit in rating points (14 for "1% crit"), while the
-- weights are per 1%: the game converts them. Left as they are when it cannot.
local RATING_KINDS = { crit = "CR_CRIT_MELEE", hit = "CR_HIT_MELEE",
                       spellcrit = "CR_CRIT_SPELL", spellhit = "CR_HIT_SPELL" }
local function statValue(short, value)
  local kind = short and RATING_KINDS[short] and _G[RATING_KINDS[short]]
  if not kind or type(GetCombatRatingBonusForCombatRatingValue) ~= "function" then return value end
  local percent = try(GetCombatRatingBonusForCombatRatingValue, kind, value)
  return type(percent) == "number" and percent or value
end

-- What an item's enchant or armor kit adds, as { sta = 3, armor = 24 }, or nil. GetItemStats
-- leaves it out, so worn gear scored lower than it is and a drop looked better against it.
-- The only place the game says it is the green tooltip line ("Enchanted: Stamina +3 and
-- Armor +24"), read here against the client's own stat names. Crit, hit and weapon damage
-- are left out: that line gives them in units the weights do not use.
local ENCHANT_STATS
function session.enchantStats(link)
  if type(link) ~= "string" then return nil end
  local enchant = tonumber(link:match("item:%d+:(%d+)"))
  if not enchant or enchant == 0 or type(ENCHANTED_TOOLTIP_LINE) ~= "string" then return nil end
  if not session.enchantCache or session.enchantCount > 300 then session.enchantCache, session.enchantCount = {}, 0 end
  local cached = session.enchantCache[link]
  if cached ~= nil then return cached or nil end

  local magic = "[%^%$%(%)%.%[%]%*%+%-%?]"
  local wanted = "^" .. ENCHANTED_TOOLTIP_LINE:gsub(magic, "%%%0"):gsub("%%s", "(.+)") .. "$"
  local text, lines = nil, 0
  local data = C_TooltipInfo and try(C_TooltipInfo.GetHyperlink, link)
  if type(data) == "table" and type(data.lines) == "table" then
    for i, line in ipairs(data.lines) do
      lines = i
      local left = type(line) == "table" and line.leftText
      if not text and type(left) == "string" then text = left:match(wanted) end
    end
  else
    if session.scanTip == nil then
      session.scanTip = try(CreateFrame, "GameTooltip", "TrailScoutScanTooltip", nil, "GameTooltipTemplate") or false
    end
    local tip = session.scanTip
    if tip and tip.SetHyperlink and tip.NumLines then
      pcall(tip.SetOwner, tip, UIParent, "ANCHOR_NONE")
      pcall(tip.ClearLines, tip)
      pcall(tip.SetHyperlink, tip, link)
      lines = session.num(try(tip.NumLines, tip)) or 0
      for i = 2, math.min(lines, 30) do
        local fs = _G["TrailScoutScanTooltipTextLeft" .. i]
        local left = fs and fs.GetText and try(fs.GetText, fs)
        if not text and type(left) == "string" then text = left:match(wanted) end
      end
    end
  end
  if lines < 2 then return nil end  -- tooltip not loaded yet: ask again next time

  local found
  if text then
    if not ENCHANT_STATS then  -- longest name first: "Ranged Attack Power" before "Attack Power"
      ENCHANT_STATS = {}
      for global, short in pairs({ ITEM_MOD_AGILITY_SHORT = "agi", ITEM_MOD_STAMINA_SHORT = "sta",
          ITEM_MOD_STRENGTH_SHORT = "str", ITEM_MOD_INTELLECT_SHORT = "int", ITEM_MOD_SPIRIT_SHORT = "spi",
          RESISTANCE0_NAME = "armor", ITEM_MOD_ATTACK_POWER_SHORT = "ap", ITEM_MOD_RANGED_ATTACK_POWER_SHORT = "rap",
          ITEM_MOD_SPELL_POWER_SHORT = "sp", ITEM_MOD_SPELL_HEALING_DONE_SHORT = "heal" }) do
        local label = _G[global]
        if type(label) == "string" and label ~= "" then
          ENCHANT_STATS[#ENCHANT_STATS + 1] = { short = short, size = #label, pattern = label:lower():gsub(magic, "%%%0") }
        end
      end
      table.sort(ENCHANT_STATS, function(a, b) return a.size > b.size end)
    end
    text = text:lower()
    for _, stat in ipairs(ENCHANT_STATS) do
      for _, pattern in ipairs({ "%+(%d+)%s+" .. stat.pattern, stat.pattern .. "%s+%+(%d+)" }) do
        local from, to, amount = text:find(pattern)
        if from then
          found = found or {}
          found[stat.short] = (found[stat.short] or 0) + tonumber(amount)
          text = text:sub(1, from - 1) .. " | " .. text:sub(to + 1)  -- a number counts once
          break
        end
      end
    end
  end
  session.enchantCache[link] = found or false
  session.enchantCount = session.enchantCount + 1
  return found
end

-- Full description of an item: quality, slot, level requirement, sell price and stats.
-- Forever exposes these under C_Item; the old globals are kept as fallbacks.
local function describeItem(link)
  if not link then return nil end
  local d = { id = itemIdFromLink(link), name = itemNameFromLink(link) }
  local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local _, _, quality, ilvl, reqLevel, itemType, subType, _, equipLoc, _, sellPrice = try(getInfo, link)
  d.quality, d.ilvl, d.reqLevel = quality, ilvl, reqLevel
  d.type, d.subType, d.slot, d.sell = itemType, subType, equipLoc, sellPrice
  local getStats = (C_Item and C_Item.GetItemStats) or GetItemStats
  local stats = try(getStats, link)
  if type(stats) == "table" then
    d.stats = {}
    for k, v in pairs(stats) do d.stats[STAT_KEYS[k] or k] = statValue(STAT_KEYS[k], v) end
  end
  d.enchant = session.enchantStats(link)
  -- What the game marks in red on its tooltip (an armor type not trained, another class).
  local red = session.cannotUse and session.cannotUse(link)
  if red then d.unusable = red end
  return d
end

-- Loot advisor: scores an item with per-class stat weights and compares it to what is equipped,
-- so a Need/Greed decision can be made in chat without a /reload.
-- Weights per class token and role; the first role of a class is its default, the others
-- are picked with "/scout weights <role>" or the buttons on the Settings page. `dps` is
-- melee weapon DPS, `rdps` ranged weapon DPS (bows, guns, wands), crit and hit are per 1%.
-- The hunter set is RestedXP's for levels 20-29, with melee weapon damage at zero: a hunter's
-- melee weapon is there for its stats, and any weight on its damage rates a plain dagger
-- above one with agility. Every other set is TrailScout's own
-- estimate for leveling, worked out from Classic's rules (2 attack power per strength for
-- warriors, paladins, shamans and druids, 1 per agility for rogues and cats, Spirit Tap for
-- priests, Life Tap for warlocks...). They are a starting point, not verified on Forever:
-- any player can tune them with "/scout weights", saved per character in
-- TrailScoutHistory.weights.
local CLASS_ROLES = {
  WARRIOR = {
    { key = "melee", weights = { str = 2, agi = 1.2, sta = 0.8, spi = 0.3, ap = 1, crit = 16, hit = 14, armor = 0.03, dps = 12 } },
    { key = "tank", weights = { sta = 2, str = 1.2, agi = 1.3, armor = 0.15, ap = 0.6, crit = 8, hit = 12, dps = 7 } },
  },
  PALADIN = {
    { key = "melee", weights = { str = 2, agi = 0.8, sta = 0.9, int = 0.6, spi = 0.3, ap = 1, crit = 14, hit = 12, sp = 0.3, armor = 0.03, dps = 12 } },
    { key = "healer", weights = { int = 1.5, heal = 1, sp = 0.5, mp5 = 3, spi = 0.6, sta = 0.6, spellcrit = 10 } },
    { key = "tank", weights = { sta = 2, str = 1, agi = 0.8, int = 0.6, armor = 0.15, sp = 0.5, ap = 0.5, hit = 10, dps = 5 } },
  },
  HUNTER = {
    { key = "ranged", weights = { agi = 2.33, spi = 1.12, sta = 0.75, int = 0.55, str = 0.20, armor = 0.035,
                                  ap = 0.8, rap = 0.8, crit = 10, hit = 10, dps = 0, rdps = 14 } },
  },
  ROGUE = {
    { key = "melee", weights = { agi = 2, str = 1, sta = 0.7, ap = 1, crit = 16, hit = 16, armor = 0.02, dps = 13 } },
  },
  PRIEST = {
    { key = "caster", weights = { spi = 1.4, int = 1, sp = 1, sta = 0.6, mp5 = 2, heal = 0.3, spellcrit = 5, spellhit = 8, rdps = 6 } },
    { key = "healer", weights = { heal = 1, int = 1.2, spi = 1.3, mp5 = 3, sp = 0.4, sta = 0.6, spellcrit = 6 } },
  },
  SHAMAN = {
    { key = "melee", weights = { str = 1.8, agi = 1.3, sta = 0.8, int = 0.7, spi = 0.3, ap = 0.9, crit = 15, hit = 13, sp = 0.3, armor = 0.03, dps = 12 } },
    { key = "caster", weights = { sp = 1, int = 1, sta = 0.6, spi = 0.4, mp5 = 2.5, spellcrit = 9, spellhit = 9 } },
    { key = "healer", weights = { heal = 1, int = 1.3, mp5 = 3, spi = 0.5, sta = 0.6, sp = 0.4, spellcrit = 7 } },
  },
  MAGE = {
    { key = "caster", weights = { sp = 1, int = 1.1, spi = 0.6, sta = 0.6, mp5 = 2, spellcrit = 9, spellhit = 9, rdps = 2 } },
  },
  WARLOCK = {
    { key = "caster", weights = { sp = 1, sta = 0.9, int = 0.7, spi = 0.5, mp5 = 1, spellcrit = 7, spellhit = 9, rdps = 2 } },
  },
  DRUID = {
    { key = "melee", weights = { str = 2, agi = 1.6, sta = 0.9, int = 0.4, spi = 0.5, ap = 1, crit = 15, hit = 13, armor = 0.04 } },
    { key = "caster", weights = { sp = 1, int = 1, spi = 0.6, sta = 0.6, mp5 = 2, spellcrit = 9, spellhit = 9 } },
    { key = "healer", weights = { heal = 1, int = 1.2, spi = 1.1, mp5 = 3, sta = 0.6, sp = 0.4, spellcrit = 5 } },
  },
}
local ROLE_LABELS = { melee = "Melee damage", ranged = "Ranged damage", caster = "Spell damage",
                      healer = "Healer", tank = "Tank" }
-- Words "/scout weights <role>" also takes, for Spanish clients.
local ROLE_ALIASES = { sanador = "healer", sanadora = "healer", tanque = "tank", hechizos = "caster",
                       distancia = "ranged", cuerpo = "melee" }
-- Stat names "/scout weights" accepts, in display order.
local WEIGHT_STATS = { "agi", "str", "sta", "int", "spi", "armor", "ap", "rap", "crit", "hit",
                       "sp", "heal", "mp5", "spellcrit", "spellhit", "dps", "rdps" }

local function playerClass()
  return select(2, UnitClass("player"))
end

-- The role whose weights the character uses: the one it picked, else the class's first.
local function classRole()
  local roles = CLASS_ROLES[playerClass()]
  if not roles then return nil end
  local chosen = TrailScoutHistory and TrailScoutHistory.weightRole
  for _, role in ipairs(roles) do
    if role.key == chosen then return role end
  end
  return roles[1]
end

-- Weights in use: the character's own, else its class and role default, else nil (no loot
-- advice). Also returns where they come from and, for a default, the role's key.
local function activeWeights()
  local h = TrailScoutHistory
  if h and type(h.weights) == "table" and next(h.weights) then return h.weights, "yours" end
  local role = classRole()
  if role then return role.weights, "class default", role.key end
  return nil, "none set"
end

-- "class default: Healer", "yours"... for the lines that say which weights are in use.
local function weightsSourceText()
  local _, source, role = activeWeights()
  return T(source) .. (role and (": " .. T(ROLE_LABELS[role])) or "")
end

-- Weapon subclasses a hunter can equip (axes, bows, guns, polearms, swords, staves, misc, fist, daggers, thrown, crossbows).
-- Other classes have no list yet, so their weapons are never rejected.
local CLASS_WEAPONS = {
  HUNTER = { [0] = true, [1] = true, [2] = true, [3] = true, [6] = true, [7] = true, [8] = true,
             [10] = true, [13] = true, [14] = true, [15] = true, [16] = true, [18] = true },
}
-- Heaviest armor subclass each class wears {before level 40, from level 40}, Classic rules:
-- 1 cloth, 2 leather, 3 mail, 4 plate. Subclass 6 is shields.
local ARMOR_LIMIT = {
  WARRIOR = { 3, 4 }, PALADIN = { 3, 4 }, HUNTER = { 2, 3 }, SHAMAN = { 2, 3 }, ROGUE = { 2, 2 },
  DRUID = { 2, 2 }, PRIEST = { 1, 1 }, MAGE = { 1, 1 }, WARLOCK = { 1, 1 },
}
local SHIELD_CLASSES = { WARRIOR = true, PALADIN = true, SHAMAN = true }

local SLOTS_BY_EQUIPLOC = {
  INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 }, INVTYPE_CHEST = { 5 },
  INVTYPE_ROBE = { 5 }, INVTYPE_WAIST = { 6 }, INVTYPE_LEGS = { 7 }, INVTYPE_FEET = { 8 },
  INVTYPE_WRIST = { 9 }, INVTYPE_HAND = { 10 }, INVTYPE_FINGER = { 11, 12 }, INVTYPE_TRINKET = { 13, 14 },
  INVTYPE_CLOAK = { 15 }, INVTYPE_WEAPON = { 16, 17 }, INVTYPE_2HWEAPON = { 16 },
  INVTYPE_WEAPONMAINHAND = { 16 }, INVTYPE_WEAPONOFFHAND = { 17 }, INVTYPE_HOLDABLE = { 17 },
  INVTYPE_RANGED = { 18 }, INVTYPE_RANGEDRIGHT = { 18 }, INVTYPE_THROWN = { 18 },
}

-- What the game itself says about an item. Its tooltip prints in red whatever stops this
-- character from using it: an armor type not trained yet, a weapon skill it lacks, another
-- class. The tables above are Classic's rules and a guess for Forever (mail at level 40 has
-- to be learned first, and may not come at 40 at all), so the tooltip is asked first.
-- Returns the red text, false when nothing is red, and nil when the client gave no tooltip
-- (then the tables decide). A level requirement is left out: it has its own message.
function session.cannotUse(link)
  if type(link) ~= "string" then return nil end
  if not session.useCache or session.useCount > 300 then session.useCache, session.useCount = {}, 0 end
  local cached = session.useCache[link]
  if cached ~= nil then return cached end

  if session.levelLine == nil then
    local text = type(ITEM_MIN_LEVEL) == "string" and ITEM_MIN_LEVEL or nil
    session.levelLine = text and ("^" .. text:gsub("[%^%$%(%)%.%[%]%*%+%-%?]", "%%%0"):gsub("%%d", "%%d+") .. "$") or false  -- "Requires Level %d" -> "^Requires Level %d+$"
  end
  local lines, found = 0, false
  local function look(text, r, g, b)
    if found or type(text) ~= "string" or text == "" or type(r) ~= "number" then return end
    if r > 0.9 and (g or 1) < 0.25 and (b or 1) < 0.25 then
      if not (session.levelLine and text:find(session.levelLine)) then found = text end
    end
  end

  -- Newer clients hand the tooltip over as data; older ones need a hidden tooltip to read.
  local data = C_TooltipInfo and try(C_TooltipInfo.GetHyperlink, link)
  if type(data) == "table" and type(data.lines) == "table" then
    for i, line in ipairs(data.lines) do
      lines = i
      if i > 1 and type(line) == "table" then
        local c = line.leftColor
        if type(c) == "table" then look(line.leftText, c.r, c.g, c.b) end
        c = line.rightColor
        if type(c) == "table" then look(line.rightText, c.r, c.g, c.b) end
      end
    end
  else
    if session.scanTip == nil then
      session.scanTip = try(CreateFrame, "GameTooltip", "TrailScoutScanTooltip", nil, "GameTooltipTemplate") or false
    end
    local tip = session.scanTip
    if tip and tip.SetHyperlink and tip.NumLines then
      pcall(tip.SetOwner, tip, UIParent, "ANCHOR_NONE")
      pcall(tip.ClearLines, tip)
      pcall(tip.SetHyperlink, tip, link)
      lines = session.num(try(tip.NumLines, tip)) or 0
      for i = 2, math.min(lines, 14) do
        for _, side in ipairs({ "Left", "Right" }) do
          local fs = _G["TrailScoutScanTooltipText" .. side .. i]
          if fs and fs.GetText and fs.GetTextColor then look(try(fs.GetText, fs), try(fs.GetTextColor, fs)) end
        end
      end
    end
  end
  if lines < 2 then return nil end  -- not loaded yet, or no tooltip on this client: no verdict
  session.useCache[link] = found
  session.useCount = session.useCount + 1
  return found
end

local function scoreItem(link)
  if not link then return 0 end
  local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local equipLoc = select(9, try(getInfo, link))
  local getStats = (C_Item and C_Item.GetItemStats) or GetItemStats
  local stats = try(getStats, link) or {}
  local weights = activeWeights()
  if not weights then return 0 end
  local score = 0
  for key, value in pairs(stats) do
    local short = STAT_KEYS[key]
    if short == "dps" then
      local ranged = equipLoc == "INVTYPE_RANGED" or equipLoc == "INVTYPE_RANGEDRIGHT" or equipLoc == "INVTYPE_THROWN"
      score = score + value * ((ranged and weights.rdps or weights.dps) or 0)
    elseif short and weights[short] then
      score = score + statValue(short, value) * weights[short]
    end
  end
  for short, value in pairs(session.enchantStats(link) or {}) do
    score = score + value * (weights[short] or 0)
  end
  return score
end

-- Weighted score of an item against what is equipped in its slot.
-- Returns nil while the item is not cached yet. Otherwise a table with one of:
--   skip = reason        not gear the weights apply to (non-equippable, ammo, bags, shirts...)
--   unusable = reason    gear this class cannot wear or wield at this level
--   score, current, delta, reqLevel, equipped (true when this exact item is equipped)
local function evaluateItem(link)
  local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local name, _, _, _, reqLevel, _, _, _, equipLoc, _, _, classID, subClassID = try(getInfo, link)
  if not name then return nil end
  if not equipLoc or equipLoc == "" or equipLoc == "INVTYPE_NON_EQUIP_IGNORE" then
    return { skip = T("not equippable") }
  end
  local class = playerClass()
  -- The game's own word first; the class tables only when it gives none.
  local red = session.cannotUse(link)
  if red then return { unusable = string.format(T("the game shows it as not usable by you: %s"), red) } end
  local weapons = CLASS_WEAPONS[class]
  if red == nil and classID == 2 and weapons and not weapons[subClassID] then
    return { unusable = T("a weapon your class cannot use") }
  end
  if red == nil and classID == 4 then
    local limit = ARMOR_LIMIT[class]
    if subClassID == 6 and not SHIELD_CLASSES[class] then
      return { unusable = T("your class cannot use shields") }
    end
    if limit and subClassID and subClassID >= 1 and subClassID <= 4 then
      if subClassID > limit[2] then return { unusable = T("armor too heavy for your class") } end
      if subClassID > limit[1] and UnitLevel("player") < 40 then
        return { unusable = T("armor type you can wear from level 40") }
      end
    end
  end
  local slots = SLOTS_BY_EQUIPLOC[equipLoc]
  if not slots then return { skip = string.format(T("unknown slot (%s)"), tostring(equipLoc)) } end
  local result = { score = scoreItem(link), reqLevel = reqLevel }
  local id = itemIdFromLink(link)
  if equipLoc == "INVTYPE_2HWEAPON" then
    result.current = scoreItem(GetInventoryItemLink("player", 16)) + scoreItem(GetInventoryItemLink("player", 17))
    result.equipped = id ~= nil and id == itemIdFromLink(GetInventoryItemLink("player", 16))
  else
    for _, slot in ipairs(slots) do
      local equippedLink = GetInventoryItemLink("player", slot)
      local s = scoreItem(equippedLink)
      if not result.current or s < result.current then result.current = s end
      if id ~= nil and id == itemIdFromLink(equippedLink) then result.equipped = true end
    end
  end
  result.delta = result.score - (result.current or 0)
  return result
end

-- Returns verdict ("NEED", "GREED"), a short reason, and the score delta.
local function judgeItem(link)
  local e = evaluateItem(link)
  if not e then return nil end
  if e.skip or e.unusable then return "GREED", e.skip or e.unusable, 0 end
  local note = ""
  if e.reqLevel and e.reqLevel > UnitLevel("player") then note = string.format(T(" (requires level %d)"), e.reqLevel) end
  if e.delta > 0.5 then
    -- A gain under 3% of what is worn is a tie, not a reason to roll need: a weapon scoring
    -- 300 moves by a point or two on stats that barely matter.
    if (e.current or 0) > 0 and e.delta < e.current * 0.03 then
      return "GREED", string.format(T("about the same as yours (+%.1f)%s"), e.delta, note), e.delta
    end
    return "NEED", string.format(T("upgrade, +%.1f points%s"), e.delta, note), e.delta
  end
  return "GREED", string.format(T("not better than yours (%.1f)%s"), e.delta, note), e.delta
end

-- Loot advice and the tooltip score need stat weights: a class without a default set gets
-- none until the player sets their own with "/scout weights".
local function hasWeights()
  return activeWeights() ~= nil
end

local NO_WEIGHTS_HELP = "no stat weights for your class yet, so there is no loot advice. Set your own: /scout weights agi=1 sta=0.5 (see /scout weights)."

local function adviseItem(link, attempt)
  local verdict, reason, delta = judgeItem(link)
  if not verdict then
    -- Item data may not be cached yet; retry a few times.
    if (attempt or 0) < 5 and C_Timer then C_Timer.After(0.4, function() adviseItem(link, (attempt or 0) + 1) end) end
    return
  end
  local color = verdict == "NEED" and ("|cff00ff00" .. T("NEED") .. "|r") or ("|cffffd100" .. T("GREED") .. "|r")
  say(link .. " -> " .. color .. " (" .. reason .. ")")
  session.lastRolls = session.lastRolls or {}
  table.insert(session.lastRolls, 1, { item = describeItem(link), verdict = verdict, reason = reason,
                                       delta = math.floor((delta or 0) * 10) / 10, at = date("%H:%M:%S") })
  while #session.lastRolls > 10 do table.remove(session.lastRolls) end
end

-- The same verdict written over each open roll window, so it is read where the dice are and
-- not looked for in the chat. The game's roll frames are reused from roll to roll: every
-- frame is written again each time, and one without a verdict is cleared.
function session.rollLabels()
  for i = 1, tonumber(NUM_GROUP_LOOT_FRAMES) or 4 do
    local roll = _G["GroupLootFrame" .. i]
    if type(roll) == "table" and roll.CreateFontString then
      local verdict, reason
      local shown = roll.IsShown == nil or try(roll.IsShown, roll)
      local link = shown and roll.rollID and try(GetLootRollItemLink, roll.rollID)
      if link and hasWeights() and setting("lootAdvice") then verdict, reason = judgeItem(link) end
      local label = roll.trailScoutVerdict
      if verdict and not label then
        label = try(roll.CreateFontString, roll, nil, "OVERLAY", "GameFontNormalSmall")
        if label then
          pcall(label.SetPoint, label, "BOTTOMLEFT", roll, "TOPLEFT", 4, 2)
          roll.trailScoutVerdict = label
        end
      end
      if label then
        local color = verdict == "NEED" and "|cff00ff00" or "|cffffd100"
        pcall(label.SetText, label, verdict and ("TrailScout: " .. color .. T(verdict) .. "|r (" .. reason .. ")") or "")
      end
    end
  end
end


-- Map ID, map name and x,y (percent) of a unit; nil fields when the client hides them.
local function unitMapPos(unit)
  local out = {}
  if not (C_Map and C_Map.GetBestMapForUnit) then return out end
  local mapID = try(C_Map.GetBestMapForUnit, unit)
  if not mapID then return out end
  out.mapID = mapID
  local info = try(C_Map.GetMapInfo, mapID)
  if info then out.mapName = info.name end
  local pos = try(C_Map.GetPlayerMapPosition, mapID, unit)
  if pos and pos.GetXY then
    local x, y = pos:GetXY()
    if x and y then
      out.x = math.floor(x * 10000 + 0.5) / 100
      out.y = math.floor(y * 10000 + 0.5) / 100
    end
  end
  return out
end

-- Tooltip score: one line on every gear tooltip (bags, quest rewards, vendors, links) with the
-- weighted score difference against what is equipped in that slot. Needs stat weights (see activeWeights()).
local function addTooltipScore(tooltip)
  if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then return end  -- skip comparison tooltips
  if not hasWeights() or not setting("tooltip") then return end
  local _, link = tooltip:GetItem()
  if not link then return end
  local e = evaluateItem(link)
  if not e or e.skip then return end
  local text
  if e.unusable then
    text = "|cff808080TrailScout: " .. string.format(T("not for you (%s)"), e.unusable) .. "|r"
  elseif e.equipped then
    text = "|cff808080TrailScout: " .. string.format(T("equipped, score %.1f"), e.score) .. "|r"
  else
    local color = e.delta > 0.5 and "|cff00ff00" or (e.delta < -0.5 and "|cffff4040" or "|cffbbbbbb")
    text = color .. "TrailScout: " .. string.format(T("%+.1f vs equipped"), e.delta) .. "|r |cff808080"
      .. string.format(T("(score %.1f)"), e.score) .. "|r"
    if e.reqLevel and e.reqLevel > UnitLevel("player") then
      text = text .. " |cffff8000" .. string.format(T("needs level %d"), e.reqLevel) .. "|r"
    end
  end
  tooltip:AddLine(text)
  tooltip:Show()  -- resize to fit the new line
end

-- Modern clients route every item tooltip through TooltipDataProcessor; older ones fire
-- OnTooltipSetItem. Only one of the two is hooked so the line is never added twice.
if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
  TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, session.costed("tooltip", function(tooltip) pcall(addTooltipScore, tooltip) end))
else
  for _, tip in ipairs({ GameTooltip, ItemRefTooltip }) do
    if tip and tip.HookScript then
      pcall(tip.HookScript, tip, "OnTooltipSetItem", session.costed("tooltip", function(self) pcall(addTooltipScore, self) end))
    end
  end
end

local function getLocation()
  local loc = { zone = GetZoneText(), subZone = GetSubZoneText(), realZone = GetRealZoneText() }
  for k, v in pairs(unitMapPos("player")) do loc[k] = v end
  return loc
end

-- Quest objectives through the modern C_QuestLog API.
local function questObjectives(questID)
  local list = {}
  local objectives = C_QuestLog and try(C_QuestLog.GetQuestObjectives, questID)
  if type(objectives) == "table" then
    for _, o in ipairs(objectives) do
      list[#list + 1] = { text = o.text, type = o.type, done = o.finished and true or false,
                          have = o.numFulfilled, need = o.numRequired }
    end
  end
  return list
end

-- What a logged quest paid at each character level, as the client said it: the only way to
-- learn how fast Forever cuts the XP of a quest that falls behind (it is not Classic's
-- table). Kept per quest in TrailScoutHistory.questXp = { [id] = { level, at = { [47] = 1400 } } }.
function session.questXpSeen(id, questLevel, xp)
  local level = UnitLevel("player")
  if type(level) ~= "number" or type(questLevel) ~= "number" or questLevel <= 0 then return end
  TrailScoutHistory = TrailScoutHistory or {}
  TrailScoutHistory.questXp = TrailScoutHistory.questXp or {}
  local row = TrailScoutHistory.questXp[id] or { level = questLevel, at = {} }
  row.level, row.at[level] = questLevel, xp
  TrailScoutHistory.questXp[id] = row
end

-- At login: a quest seen at one level only says nothing once it has been turned in.
function session.questXpPrune()
  local seen = TrailScoutHistory and TrailScoutHistory.questXp
  local done = C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted
  if type(seen) ~= "table" or not done then return end
  for id, row in pairs(seen) do
    local levels = 0
    for _ in pairs(type(row.at) == "table" and row.at or {}) do levels = levels + 1 end
    if levels < 2 and try(done, id) then seen[id] = nil end
  end
end

-- What the client itself knows about a logged quest, for quests the quest database has no
-- data for (most of Forever's new ones): the XP it will pay at the current level, where the
-- game's own waypoint points next (the turn-in once the quest is complete) and who gave it.
local function questExtras(quest)
  local id = quest.id
  if not id then return quest end
  pcall(function()
    local xp = GetQuestLogRewardXP and GetQuestLogRewardXP(id)
    if type(xp) == "number" and xp > 0 then
      quest.xp = xp
      session.questXpSeen(id, quest.level, xp)
    end
  end)
  pcall(function()
    if not (C_QuestLog and C_QuestLog.GetNextWaypoint) then return end
    local mapID, x, y = C_QuestLog.GetNextWaypoint(id)
    if type(mapID) == "number" and type(x) == "number" and type(y) == "number" then
      quest.waypoint = { mapID = mapID, x = math.floor(x * 10000 + 0.5) / 100, y = math.floor(y * 10000 + 0.5) / 100 }
    end
  end)
  -- Party members who have this quest too, so a plan can tell shared work from solo work.
  -- The game answers for anyone in the party; they do not need the addon.
  if C_QuestLog and C_QuestLog.IsUnitOnQuest and IsInGroup and IsInGroup() then
    local names = {}
    for i = 1, 4 do
      pcall(function()
        local unit = "party" .. i
        if UnitExists(unit) and C_QuestLog.IsUnitOnQuest(unit, id) == true then
          names[#names + 1] = plainText(UnitName(unit))
        end
      end)
    end
    if #names > 0 then quest.party = names end
  end
  local givers = TrailScoutHistory and TrailScoutHistory.questGivers
  if givers and givers[id] then quest.giver = givers[id] end
  return quest
end

local function getQuestLog()
  local quests = {}
  local header

  -- Modern API first (used by clients built on the current engine).
  if C_QuestLog and C_QuestLog.GetNumQuestLogEntries and C_QuestLog.GetInfo then
    local num = try(C_QuestLog.GetNumQuestLogEntries) or 0
    for i = 1, num do
      local info = try(C_QuestLog.GetInfo, i)
      if info then
        if info.isHeader then
          header = info.title
        elseif info.questID then
          local id = info.questID
          local ready = try(C_QuestLog.ReadyForTurnIn, id) or try(C_QuestLog.IsComplete, id)
          quests[#quests + 1] = questExtras({
            id = id, title = info.title, level = info.level, group = info.suggestedGroup,
            zoneHeader = header, complete = ready and 1 or nil,
            failed = try(C_QuestLog.IsFailed, id) or nil,
            objectives = questObjectives(id),
          })
        end
      end
    end
    if #quests > 0 then return quests end
  end

  -- Classic-era fallback.
  local num = try(GetNumQuestLogEntries) or 0
  for i = 1, num do
    local title, level, suggestedGroup, isHeader, _, isComplete, _, questID = try(GetQuestLogTitle, i)
    if title then
      if isHeader then
        header = title
      else
        local q = { id = questID, title = title, level = level, group = suggestedGroup,
                    zoneHeader = header, complete = isComplete, objectives = {} }
        local nObj = try(GetNumQuestLeaderBoards, i) or 0
        for j = 1, nObj do
          local text, objType, finished = try(GetQuestLogLeaderBoard, j, i)
          q.objectives[#q.objectives + 1] = { text = text, type = objType, done = finished and true or false }
        end
        if #q.objectives == 0 and questID then q.objectives = questObjectives(questID) end
        quests[#quests + 1] = questExtras(q)
      end
    end
  end
  return quests
end

local function getCompletedQuests()
  local ids = {}
  if C_QuestLog and C_QuestLog.GetAllCompletedQuestIDs then
    local list = try(C_QuestLog.GetAllCompletedQuestIDs)
    if list then
      for _, id in ipairs(list) do ids[#ids + 1] = id end
      return ids
    end
  end
  local map = try(GetQuestsCompleted)
  if type(map) == "table" then
    for id in pairs(map) do ids[#ids + 1] = id end
    table.sort(ids)
  end
  return ids
end

local function getEquipment()
  local gear = {}
  for slot = 0, 19 do
    local link = GetInventoryItemLink("player", slot)
    if link then gear[slot] = describeItem(link) end
  end
  return gear
end

local function getBags()
  local items = {}
  local container = C_Container
  for bag = 0, 4 do
    local slots = (container and try(container.GetContainerNumSlots, bag)) or try(GetContainerNumSlots, bag) or 0
    for slot = 1, slots do
      local link, count
      if container and container.GetContainerItemInfo then
        local info = try(container.GetContainerItemInfo, bag, slot)
        if info then link, count = info.hyperlink, info.stackCount end
      else
        local _, c, _, _, _, _, l = try(GetContainerItemInfo, bag, slot)
        link, count = l, c
      end
      if link then
        -- Stack by the full item string, not the item ID: random-suffix gear ("of the Monkey",
        -- "of the Bear") shares one ID but has different stats.
        local key = link:match("|H(item:[^|]+)|h") or itemIdFromLink(link) or link
        local entry = items[key]
        if entry then
          entry.count = entry.count + (count or 1)
        else
          entry = describeItem(link)
          entry.count = count or 1
          items[key] = entry
        end
      end
    end
  end
  local list = {}
  for _, v in pairs(items) do list[#list + 1] = v end
  return list
end

local function getSkills()
  local skills = {}

  -- Classic-era skill list.
  local num = try(GetNumSkillLines) or 0
  for i = 1, num do
    local name, isHeader, _, rank, _, _, maxRank = try(GetSkillLineInfo, i)
    if name and not isHeader then skills[#skills + 1] = { name = name, rank = rank, max = maxRank } end
  end
  if #skills > 0 then return skills end

  -- Modern profession API.
  local indices = { try(GetProfessions) }
  for _, index in pairs(indices) do
    if index then
      local name, _, rank, maxRank = try(GetProfessionInfo, index)
      if name then skills[#skills + 1] = { name = name, rank = rank, max = maxRank } end
    end
  end
  return skills
end

-- Full talent trees, including unspent talents, so a build can be planned from the file.
-- Forever uses the modern trait system (C_ClassTalents + C_Traits); the classic API is a fallback.
local function spellName(spellID)
  if not spellID then return nil end
  if C_Spell and C_Spell.GetSpellName then return try(C_Spell.GetSpellName, spellID) end
  return (try(GetSpellInfo, spellID))
end

-- Talent text as the tooltip shows it, without colour codes; nil while the client has not
-- loaded it yet. Lets an assistant recommend talents for any class without a guide.
local talentsIncomplete = false
local function spellDescription(spellID)
  if not spellID then return nil end
  local text = (C_Spell and try(C_Spell.GetSpellDescription, spellID)) or try(GetSpellDescription, spellID)
  text = plainText(text)
  if type(text) ~= "string" or text == "" then
    talentsIncomplete = true
    return nil
  end
  text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("%s+", " ")
  if #text > 300 then text = text:sub(1, 297) .. "..." end
  return text
end

-- One trait tree: its point currencies and every node with rank, position, description and
-- whether a point can go there (open: prerequisites met; canBuy: open and a point is free).
local function readTraitTree(configID, treeID)
  local tree = { treeID = treeID, nodes = {} }
  local currencies = try(C_Traits.GetTreeCurrencyInfo, configID, treeID, false)
  if type(currencies) == "table" then
    tree.currencies = {}
    for _, c in ipairs(currencies) do
      tree.currencies[#tree.currencies + 1] = { id = c.traitCurrencyID, spent = c.spent, available = c.quantity, max = c.maxQuantity }
    end
  end
  local nodes = try(C_Traits.GetTreeNodes, treeID) or {}
  tree.nodeCount = #nodes
  for index, nodeID in ipairs(nodes) do
    local node = try(C_Traits.GetNodeInfo, configID, nodeID)
    -- Diagnostics for a tree the client lists but does not describe: keep the plain fields
    -- of its first node so the cause can be read from the saved file.
    if index == 1 and type(node) == "table" then
      tree.firstNode = { nodeID = nodeID }
      for key, value in pairs(node) do
        local kind = type(value)
        if kind == "number" or kind == "boolean" or kind == "string" then
          pcall(function() if value == value then tree.firstNode[key] = value end end)
        end
      end
    end
    if node and node.ID and node.ID ~= 0 then
      local entryID = (node.activeEntry and node.activeEntry.entryID) or (node.entryIDs and node.entryIDs[1])
      local name, desc
      if entryID then
        local entry = try(C_Traits.GetEntryInfo, configID, entryID)
        if entry and entry.definitionID then
          local def = try(C_Traits.GetDefinitionInfo, entry.definitionID)
          if def then
            name = def.overrideName or spellName(def.spellID)
            desc = def.overrideDescription or spellDescription(def.spellID)
          end
        end
      end
      -- Read defensively: these flags may be restricted values.
      local open, canBuy
      pcall(function()
        open = (node.isAvailable == true) or nil
        canBuy = (node.canPurchaseRank == true) or nil
      end)
      tree.nodes[#tree.nodes + 1] = {
        name = name, desc = desc, rank = node.activeRank or node.currentRank, max = node.maxRanks,
        x = node.posX, y = node.posY, open = open, canBuy = canBuy,
      }
    end
  end
  if #tree.nodes > 0 then tree.firstNode = nil end
  return tree
end

local function getTraitTalents()
  if not (C_ClassTalents and C_Traits) then return nil end
  local configID = try(C_ClassTalents.GetActiveConfigID)
  if not configID then return nil end
  local config = try(C_Traits.GetConfigInfo, configID)
  if not config or not config.treeIDs then return nil end
  local result = { configID = configID, trees = {} }
  for _, treeID in ipairs(config.treeIDs) do
    result.trees[#result.trees + 1] = readTraitTree(configID, treeID)
  end
  return result
end

-- Every other trait system the client exposes besides the class talents: on Forever that is
-- where account-wide perks such as the Legacy trees live. System IDs are not documented for
-- this client, so a small range is probed and whatever answers is recorded as it is. On
-- Forever 1.60 the Legacy trees are system 45 (trees 1187-1189, one shared point currency).
local function getTraitSystems()
  local TRAIT_SYSTEM_PROBE = 100
  if not (C_Traits and C_Traits.GetConfigIDBySystemID) then return nil end
  local classConfigID = C_ClassTalents and try(C_ClassTalents.GetActiveConfigID)
  local systems, seen = {}, {}
  for systemID = 1, TRAIT_SYSTEM_PROBE do
    local configID = try(C_Traits.GetConfigIDBySystemID, systemID)
    if type(configID) == "number" and configID ~= classConfigID and not seen[configID] then
      seen[configID] = true
      local config = try(C_Traits.GetConfigInfo, configID)
      if config and type(config.treeIDs) == "table" and #config.treeIDs > 0 then
        local system = { systemID = systemID, configID = configID, name = plainText(config.name),
                         configType = config.type, trees = {} }
        for _, treeID in ipairs(config.treeIDs) do
          system.trees[#system.trees + 1] = readTraitTree(configID, treeID)
        end
        systems[#systems + 1] = system
      end
    end
  end
  return systems
end

-- Names of the client APIs that could hold talent-like systems, so a missing one (legacy
-- points on a client build that keeps them elsewhere) can be found from the saved file.
local function getTraitApiNames()
  local found = {}
  for name, value in pairs(_G) do
    if type(name) == "string" and (name:find("Trait") or name:find("Legacy") or name:find("Perk")) then
      if type(value) == "table" and name:match("^C_") then
        local fns = {}
        for fnName, fn in pairs(value) do
          if type(fn) == "function" then fns[#fns + 1] = fnName end
        end
        table.sort(fns)
        found[name] = fns
      elseif type(value) == "function" then
        found.globals = found.globals or {}
        found.globals[#found.globals + 1] = name
      end
    end
  end
  if found.globals then table.sort(found.globals) end
  return found
end

local function getTalents()
  local traits = getTraitTalents()
  if traits and #traits.trees > 0 then
    traits.unspent = try(GetNumUnspentTalents)
    return traits
  end
  local tabs = {}
  local numTabs = try(GetNumTalentTabs) or 0
  for t = 1, numTabs do
    local a, b, c, d = try(GetTalentTabInfo, t)
    local tab = { raw = { a, b, c, d }, talents = {} }
    local numTalents = try(GetNumTalents, t) or 0
    for i = 1, numTalents do
      local name, _, tier, column, rank, maxRank = try(GetTalentInfo, t, i)
      if name then
        tab.talents[#tab.talents + 1] = { name = name, tier = tier, column = column, rank = rank, max = maxRank }
      end
    end
    tabs[#tabs + 1] = tab
  end
  return { tabs = tabs, unspent = try(GetNumUnspentTalents) }
end

-- Spellbook: every known spell with its rank, grouped by spellbook tab.
local function getSpellbook()
  local tabs = {}
  if C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines then
    local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player or 0
    for i = 1, (try(C_SpellBook.GetNumSpellBookSkillLines) or 0) do
      local line = try(C_SpellBook.GetSpellBookSkillLineInfo, i)
      if line then
        local tab = { name = line.name, spells = {} }
        for j = line.itemIndexOffset + 1, line.itemIndexOffset + line.numSpellBookItems do
          local item = try(C_SpellBook.GetSpellBookItemInfo, j, bank)
          if item and item.name then
            tab.spells[#tab.spells + 1] = { name = item.name, rank = item.subName, id = item.spellID,
                                            passive = item.isPassive or nil }
          end
        end
        tabs[#tabs + 1] = tab
      end
    end
    if #tabs > 0 then return tabs end
  end
  -- Classic-era fallback.
  for i = 1, (try(GetNumSpellTabs) or 0) do
    local name, _, offset, count = try(GetSpellTabInfo, i)
    if name then
      local tab = { name = name, spells = {} }
      for j = offset + 1, offset + count do
        local spellName, rank = try(GetSpellBookItemName, j, "spell")
        if spellName then tab.spells[#tab.spells + 1] = { name = spellName, rank = rank } end
      end
      tabs[#tabs + 1] = tab
    end
  end
  return tabs
end

-- Action bars: what sits in every action slot (spell, item or macro) plus key bindings
-- for the default main bar. Bartender4 uses the same action slots.
local function getActionBars()
  local slots = {}
  for slot = 1, 120 do
    local actionType, id, subType = try(GetActionInfo, slot)
    if actionType then
      local entry = { slot = slot, type = actionType }
      if actionType == "spell" then
        entry.name = (C_Spell and try(C_Spell.GetSpellName, id)) or try(GetSpellInfo, id)
      elseif actionType == "item" then
        entry.name = (C_Item and try(C_Item.GetItemNameByID, id)) or try(GetItemInfo, id)
      elseif actionType == "macro" then
        entry.name = try(GetMacroInfo, id) or try(GetActionText, slot)
      else
        entry.name = try(GetActionText, slot)
      end
      entry.subType = subType
      slots[#slots + 1] = entry
    end
  end
  local binds = {}
  for i = 1, 12 do
    local key = try(GetBindingKey, "ACTIONBUTTON" .. i)
    if key then binds[i] = key end
  end
  -- Bartender4 binds its buttons by name (button number = action slot); record all of them.
  for i = 1, 120 do
    local key = try(GetBindingKey, "CLICK BT4Button" .. i .. ":Keybind") or try(GetBindingKey, "CLICK BT4Button" .. i .. ":LeftButton")
    if key then binds["bt" .. i] = key end
  end
  return { slots = slots, binds = binds }
end

-- Active auras (buffs and debuffs) on a unit, with stacks and seconds left when readable.
local function getAuras(unit, filter)
  local list = {}
  for i = 1, 40 do
    local aura = C_UnitAuras and try(C_UnitAuras.GetAuraDataByIndex, unit, i, filter)
    if not aura then break end
    local entry = { name = aura.name, id = aura.spellId }
    -- Numeric fields may be restricted values; read them defensively.
    pcall(function()
      if aura.applications and aura.applications > 1 then entry.stacks = aura.applications end
      if aura.expirationTime and aura.expirationTime > 0 then
        entry.left = math.floor(aura.expirationTime - GetTime())
      end
    end)
    list[#list + 1] = entry
  end
  return list
end

-- Hearthstone: where it is bound and seconds left on its cooldown.
local function getHearth()
  local h = { bind = try(GetBindLocation) }
  local getCooldown = (C_Container and C_Container.GetItemCooldown) or GetItemCooldown
  local start, duration = try(getCooldown, 6948)
  pcall(function()
    if start and duration and start > 0 and duration > 0 then
      h.cooldownLeft = math.max(0, math.floor(start + duration - GetTime()))
    else
      h.cooldownLeft = 0
    end
  end)
  return h
end

-- Free bag slots and equipment durability (lowest percent and per slot below 100%).
session.GEAR_SLOTS = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 }

local function getUpkeep()
  local u = { freeSlots = 0, totalSlots = 0, durability = {} }
  for bag = 0, 4 do
    local free = (C_Container and try(C_Container.GetContainerNumFreeSlots, bag)) or try(GetContainerNumFreeSlots, bag) or 0
    local total = (C_Container and try(C_Container.GetContainerNumSlots, bag)) or try(GetContainerNumSlots, bag) or 0
    u.freeSlots, u.totalSlots = u.freeSlots + free, u.totalSlots + total
  end
  local lowest = 100
  for slot = 1, 18 do
    local cur, max = try(GetInventoryItemDurability, slot)
    if cur and max and max > 0 then
      local pct = math.floor(cur / max * 100)
      if pct < 100 then u.durability[#u.durability + 1] = { slot = slot, pct = pct } end
      if pct < lowest then lowest = pct end
    end
  end
  u.lowestDurability = lowest
  -- Slots with nothing in them (shirt, tabard, off hand and ranged left out: often empty on purpose).
  local empty = {}
  for _, slot in ipairs(session.GEAR_SLOTS) do
    if not try(GetInventoryItemLink, "player", slot) then empty[#empty + 1] = slot end
  end
  u.emptySlots = empty
  return u
end

-- Flight masters: the client only lists known nodes while the flight map is open,
-- so they are stored in the per-character history and kept across sessions.
local function captureTaxi()
  local h = TrailScoutHistory or {}
  TrailScoutHistory = h
  h.flights = h.flights or {}
  for i = 1, (try(NumTaxiNodes) or 0) do
    local name = try(TaxiNodeName, i)
    local kind = try(TaxiNodeGetType, i)
    if name then h.flights[name] = kind end
  end
  if C_TaxiMap and C_TaxiMap.GetAllTaxiNodes and C_Map then
    local mapID = try(C_Map.GetBestMapForUnit, "player")
    local nodes = mapID and try(C_TaxiMap.GetAllTaxiNodes, mapID)
    if type(nodes) == "table" then
      for _, n in ipairs(nodes) do
        if n.name then h.flights[n.name] = n.state end
      end
    end
  end
end

-- Profession recipes: recorded whenever a profession window is opened, kept across sessions.
-- The recipe list API keeps answering with the last profession that had recipes, so opening
-- one without any (fishing) used to save another profession's list under its name. Each
-- recipe is therefore filed under the profession the client says it belongs to.
local function sameRecipeNames(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do
    if a[i].name ~= b[i].name then return false end
  end
  return true
end

-- Drop a profession whose saved list is a copy of another one's (data from older versions):
-- the later capture is the wrong one.
local function dropDuplicateRecipes(recipes)
  recipes[""] = nil  -- a list saved before the client had named the profession
  local names = {}
  for name in pairs(recipes) do names[#names + 1] = name end
  for _, name in ipairs(names) do
    for _, other in ipairs(names) do
      local mine, theirs = recipes[name], recipes[other]
      if name ~= other and mine and theirs and #mine.list > 0 and sameRecipeNames(mine.list, theirs.list)
        and (mine.at or "") > (theirs.at or "") then
        recipes[name] = nil
      end
    end
  end
  -- An older, shorter list made only of another profession's recipes is that profession
  -- read under the wrong name (Fishing holding last month's Leatherworking).
  for _, name in ipairs(names) do
    local mine = recipes[name]
    for _, other in ipairs(names) do
      local theirs = recipes[other]
      if mine and theirs and name ~= other and #mine.list > 0 and #mine.list < #theirs.list
         and (mine.at or "") < (theirs.at or "") then
        local has, inside = {}, true
        for _, recipe in ipairs(theirs.list) do has[recipe.name or ""] = true end
        for _, recipe in ipairs(mine.list) do
          if not has[recipe.name or ""] then inside = false break end
        end
        if inside then recipes[name] = nil mine = nil end
      end
    end
  end
end

-- What a recipe takes and makes, for costing it offline: { makes = itemID, count = n,
-- reagents = { { id = itemID, name = "...", n = count } } }. Clients differ in how they
-- expose this, so each way is tried: the recipe schematic, the older C_TradeSkillUI calls,
-- and for the Classic-era window (index instead of recipeID) the global functions.
local function captureTradeSkill()
  local function itemIdOf(link)
    return type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
  end

  local function recipeParts(id, classicIndex)
    local out = { reagents = {} }
    local ui = C_TradeSkillUI
    if classicIndex then
      out.makes = itemIdOf(try(GetTradeSkillItemLink, classicIndex))
      local low = try(GetTradeSkillNumMade, classicIndex)
      out.count = tonumber(low)
      for j = 1, (try(GetTradeSkillNumReagents, classicIndex) or 0) do
        local name, _, n = try(GetTradeSkillReagentInfo, classicIndex, j)
        out.reagents[#out.reagents + 1] = { id = itemIdOf(try(GetTradeSkillReagentItemLink, classicIndex, j)),
                                            name = plainText(name), n = tonumber(n) or 1 }
      end
    elseif ui then
      local schematic = ui.GetRecipeSchematic and try(ui.GetRecipeSchematic, id, false)
      if type(schematic) == "table" and type(schematic.reagentSlotSchematics) == "table" then
        out.makes, out.count = tonumber(schematic.outputItemID), tonumber(schematic.quantityMin)
        for _, slot in ipairs(schematic.reagentSlotSchematics) do
          local first = type(slot.reagents) == "table" and slot.reagents[1]
          local itemID = type(first) == "table" and tonumber(first.itemID)
          -- Only what the recipe always takes: optional and finishing slots are left out.
          if itemID and (slot.required == nil or slot.required) and (slot.reagentType == nil or slot.reagentType == 1) then
            out.reagents[#out.reagents + 1] = { id = itemID, name = plainText((try(GetItemInfo, itemID)))
                                                or plainText(C_Item and C_Item.GetItemNameByID and try(C_Item.GetItemNameByID, itemID)),
                                                n = tonumber(slot.quantityRequired) or 1 }
          end
        end
      end
      if #out.reagents == 0 and ui.GetRecipeNumReagents then
        out.makes = out.makes or itemIdOf(ui.GetRecipeItemLink and try(ui.GetRecipeItemLink, id))
        out.count = out.count or tonumber(ui.GetRecipeNumItemsProduced and try(ui.GetRecipeNumItemsProduced, id))
        for j = 1, (try(ui.GetRecipeNumReagents, id) or 0) do
          local name, _, n = try(ui.GetRecipeReagentInfo, id, j)
          out.reagents[#out.reagents + 1] = { id = itemIdOf(ui.GetRecipeReagentItemLink and try(ui.GetRecipeReagentItemLink, id, j)),
                                              name = plainText(name), n = tonumber(n) or 1 }
        end
      end
    end
    if #out.reagents == 0 then return nil end
    return out
  end

  local h = TrailScoutHistory or {}
  TrailScoutHistory = h
  h.recipes = h.recipes or {}
  local now = date("%Y-%m-%d %H:%M")
  local byProfession = {}
  local ranks = {}
  for _, skill in ipairs(try(getSkills) or {}) do
    if skill.name then ranks[skill.name] = tonumber(skill.rank) end
  end

  -- Classic-era window: the list belongs to the open trade skill.
  local profession = try(GetTradeSkillLine)
  local list = {}
  for i = 1, (try(GetNumTradeSkills) or 0) do
    local name, kind = try(GetTradeSkillInfo, i)
    if name and kind ~= "header" then
      local parts = recipeParts(nil, i) or {}
      list[#list + 1] = { name = name, color = kind, makes = parts.makes, count = parts.count, reagents = parts.reagents }
    end
  end
  if type(profession) == "string" and profession ~= "" and #list > 0 then byProfession[profession] = list end

  if not next(byProfession) and C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs then
    local base = C_TradeSkillUI.GetBaseProfessionInfo and try(C_TradeSkillUI.GetBaseProfessionInfo) or {}
    for _, id in ipairs(try(C_TradeSkillUI.GetAllRecipeIDs) or {}) do
      local info = try(C_TradeSkillUI.GetRecipeInfo, id)
      if info and info.learned then
        local owner = C_TradeSkillUI.GetProfessionInfoByRecipeID and try(C_TradeSkillUI.GetProfessionInfoByRecipeID, id)
        local name = owner and (plainText(owner.parentProfessionName) or plainText(owner.professionName))
        if not name or name == "" then name = plainText(base.parentProfessionName) or plainText(base.professionName) end
        if name and name ~= "" then
          byProfession[name] = byProfession[name] or {}
          local parts = recipeParts(id) or {}
          table.insert(byProfession[name], { name = info.name, color = info.relativeDifficulty,
                                             makes = parts.makes, count = parts.count, reagents = parts.reagents })
        end
      end
    end
  end

  for name, recipes in pairs(byProfession) do
    -- Without per-recipe ownership a copy of another profession's list is the stale answer.
    local copy = false
    for other, saved in pairs(h.recipes) do
      if other ~= name and sameRecipeNames(recipes, saved.list) then copy = true end
    end
    -- The skill when the list was read: offline, a list read many points ago is known to be old.
    if not copy then h.recipes[name] = { at = now, list = recipes, rank = ranks[name] } end
  end
  dropDuplicateRecipes(h.recipes)
end

-- Pet happiness: 1 unhappy (75% damage), 2 content (100%), 3 happy (125%), plus the damage
-- percentage. Forever reports it through C_PetInfo; the global is the Classic-era fallback.
-- Returns nil when the client gives no usable number.
local function petHappiness()
  local happiness, damage
  if C_PetInfo and C_PetInfo.GetPetHappiness then happiness, damage = try(C_PetInfo.GetPetHappiness) end
  if happiness == nil then happiness, damage = try(GetPetHappiness) end
  local ok, value = pcall(function() return happiness + 0 end)
  if not ok then return nil end
  local okDamage, damageValue = pcall(function() return damage + 0 end)
  return value, okDamage and damageValue or nil
end

-- What the hunter can teach the pet. On Forever Beast Training opens the trainer window
-- (trainer type Pet) with one row per ability and rank the hunter knows how to teach, so the
-- list can only be read while that window is open: it is kept in TrailScoutHistory with the
-- pet's level and points at that moment. `status` is the client's: available (can be taught
-- now), unavailable (pet level, points or family) or used (the pet has it). The second value
-- of GetTrainerServiceCost is the training point cost on Classic; the tooltip lines are kept
-- too, so a client that puts the cost elsewhere can still be read from a snapshot.
-- settled = the window has had its moment to fill: an empty list is then what the game
-- shows (its default filter hides what the pet already has), and counts as read.
function session.petTeachRead(settled)
  local petType = Enum and Enum.TrainerType and Enum.TrainerType.Pet
  local kind = C_Trainer and C_Trainer.GetTrainerType and try(C_Trainer.GetTrainerType)
  if petType == nil or kind ~= petType or not UnitExists("pet") then return end
  local list = {}
  for i = 1, (try(GetNumTrainerServices) or 0) do
    -- Forever answers name, state, icon; Classic answered name, rank, state. The state is
    -- the one that is a word of the client's ("available", "unavailable", "used", "header").
    local name, second, third = try(GetTrainerServiceInfo, i)
    local states = { available = true, unavailable = true, used = true, header = true }
    local status = states[second] and second or states[third] and third or nil
    local rank = (not states[second]) and second or nil
    if type(name) == "string" and name ~= "" and status ~= "header" then
      -- Beast Training costs training points. Classic gave them second; Forever gives them
      -- first, where a class trainer has its price in copper.
      local first, talent = try(GetTrainerServiceCost, i)
      local points = (type(talent) == "number" and talent > 0) and talent
        or (type(first) == "number" and first > 0) and first or nil
      local row = { name = name, rank = (type(rank) == "string" and rank ~= "") and rank or nil, status = status,
        points = points, levelReq = try(GetTrainerServiceLevelReq, i) }
      pcall(function()
        local tip = C_TooltipInfo and C_TooltipInfo.GetTrainerService and C_TooltipInfo.GetTrainerService(i)
        local lines = {}
        for _, line in ipairs(tip and tip.lines or {}) do
          if type(line.leftText) == "string" and line.leftText ~= "" and #lines < 8 then lines[#lines + 1] = line.leftText end
        end
        if #lines > 0 then row.tip = lines end
        if tip and tip.id then row.id = tip.id end
        -- The rank is not in the list on Forever: the spell itself has it.
        if not row.rank and row.id then
          local sub = (C_Spell and C_Spell.GetSpellSubtext and C_Spell.GetSpellSubtext(row.id))
            or (GetSpellSubtext and GetSpellSubtext(row.id))
          if type(sub) == "string" and sub:find("%d") then row.rank = sub end
        end
      end)
      list[#list + 1] = row
    end
  end
  if #list == 0 and not settled then return end  -- the client fills the window a moment after it opens
  local points
  for attempt = 1, 2 do
    local get = attempt == 1 and C_PetInfo and C_PetInfo.GetPetTrainingPoints or attempt == 2 and GetPetTrainingPoints
    local total, spent = try(get)
    if points == nil and type(total) == "number" then points = total - (type(spent) == "number" and spent or 0) end
  end
  session.history().petTeach = { at = time(), pet = UnitName("pet"), level = UnitLevel("pet"), points = points, list = list }
end

-- The saved Beast Training list of the pet that is out, or nil. A list saved by 1.20.0's
-- first reading of the window (the icon where the state belongs) counts as not read.
function session.petTeachSaved()
  local saved = session.history().petTeach
  if not saved or saved.pet ~= UnitName("pet") then return nil end
  local first = saved.list and saved.list[1]
  if first and type(first.status) ~= "string" then return nil end
  return saved
end

-- The rows of the saved list the pet could be taught now: the highest rank of each ability
-- it does not have yet. `known` = { [name] = rank number } from the pet's own page; a row
-- with no rank counts as taught when the pet has the ability and nothing is left to pay.
-- A row the client called unavailable is counted once the reason it gave has gone: the pet
-- reached the level asked, or has the points. One with no such reason (another family's
-- ability) stays out.
function session.petTeachable(level, points, known)
  local saved = session.petTeachSaved()
  if not saved then return nil end
  level, known = level or UnitLevel("pet") or 0, known or {}
  local best, order = {}, {}
  for _, row in ipairs(saved.list or {}) do
    local fits = (not row.levelReq or row.levelReq <= level) and (not row.points or not points or row.points <= points)
    local was = (row.levelReq and saved.level and row.levelReq > saved.level)
      or (row.points and saved.points and row.points > saved.points)
    if fits and (row.status == "available" or (row.status == "unavailable" and was)) then
      local rank = tonumber(tostring(row.rank or ""):match("%d+")) or 0
      local need = row.levelReq or 0
      local top = best[row.name]
      if not top then order[#order + 1] = row.name end
      if not top or rank > top.n or (rank == top.n and need > top.need) then
        best[row.name] = { n = rank, need = need, row = row }
      end
    end
  end
  local out = {}
  for _, name in ipairs(order) do
    local top, has = best[name], known[name]
    local taught = has ~= nil and ((top.n > 0 and has >= top.n) or (top.n == 0 and not top.row.points))
    if not taught then out[#out + 1] = top.row end
  end
  return out
end

-- { [ability] = rank number } of what the pet's own page lists; 0 for one with no rank.
function session.petKnown(abilities)
  local known = {}
  for _, a in ipairs(abilities or {}) do
    local n = tonumber(tostring(a.rank or ""):match("%d+")) or 0
    if not known[a.name] or n > known[a.name] then known[a.name] = n end
  end
  return known
end

local function getPet()
  if not UnitExists("pet") then return nil end
  local pet = { name = UnitName("pet"), level = UnitLevel("pet"), family = try(UnitCreatureFamily, "pet") }
  pet.happiness, pet.damagePercent = petHappiness()
  -- What the pet eats, so food in the bags can be matched to it.
  local diet = { (C_PetInfo and try(C_PetInfo.GetPetFoodTypes)) or try(GetPetFoodTypes) }
  if type(diet[1]) == "table" then diet = diet[1] end
  local foods = {}
  for _, food in ipairs(diet) do
    if type(food) == "string" then foods[#foods + 1] = food end
  end
  if #foods > 0 then pet.foodTypes = foods end
  pcall(function()
    local loyalty = (C_PetInfo and C_PetInfo.GetPetLoyalty and C_PetInfo.GetPetLoyalty()) or (GetPetLoyalty and GetPetLoyalty())
    if type(loyalty) == "string" then pet.loyalty = loyalty end
  end)
  pcall(function()
    local xp, xpMax = GetPetExperience()
    pet.xp, pet.xpMax = xp, xpMax
  end)
  -- What the pet knows, read from its own spellbook page, and the training points left.
  pcall(function()
    local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Pet or 1
    local count = (C_SpellBook and C_SpellBook.HasPetSpells and C_SpellBook.HasPetSpells())
      or (HasPetSpells and HasPetSpells()) or 0
    local abilities = {}
    for i = 1, count do
      local name, rank
      local item = C_SpellBook and C_SpellBook.GetSpellBookItemInfo and try(C_SpellBook.GetSpellBookItemInfo, i, bank)
      if type(item) == "table" then name, rank = item.name, item.subName end
      if not name and GetSpellBookItemName then name, rank = try(GetSpellBookItemName, i, "pet") end
      -- Attack, Follow, Stay and the stances sit on the same page and are not abilities. The
      -- client marks every entry of the page as a pet action, so they are told apart by name.
      local command = name == PET_ACTION_ATTACK or name == PET_ACTION_FOLLOW or name == PET_ACTION_WAIT
        or name == PET_ACTION_MOVE_TO or name == PET_MODE_AGGRESSIVE or name == PET_MODE_DEFENSIVE
        or name == PET_MODE_PASSIVE or name == PET_MODE_ASSIST or name == PET_MODE_DEFENSIVEASSIST
      -- Forever names the stance differently from that text ("Defensiva"), and labels it
      -- where an ability has its rank ("Pet Stance"): a label with no number in it, other
      -- than the one for passives, is not an ability's rank.
      if type(rank) == "string" and rank ~= "" and not rank:find("%d") and rank ~= SPELL_PASSIVE then command = true end
      if type(name) == "string" and name ~= "" and not command then
        abilities[#abilities + 1] = { name = name, rank = (type(rank) == "string" and rank ~= "") and rank or nil }
      end
    end
    if #abilities > 0 then pet.abilities = abilities end
  end)
  -- Forever answers through C_PetInfo; the global is the Classic call. When neither answers,
  -- the names of the pet functions the client does have are saved, to find the right one.
  for attempt = 1, 2 do
    local get = attempt == 1 and C_PetInfo and C_PetInfo.GetPetTrainingPoints or attempt == 2 and GetPetTrainingPoints
    local total, spent = try(get)
    if pet.trainingPoints == nil and type(total) == "number" then
      pet.trainingPoints = total - (type(spent) == "number" and spent or 0)
    end
  end
  if pet.trainingPoints == nil and session.petApi == nil then
    local names = {}
    for name, fn in pairs(type(C_PetInfo) == "table" and C_PetInfo or {}) do
      if type(fn) == "function" then names[#names + 1] = "C_PetInfo." .. tostring(name) end
    end
    for name, fn in pairs(_G) do
      if type(name) == "string" and type(fn) == "function"
         and (name:find("TrainingPoint") or name:find("^GetPet") or name:find("PetTrain")) then
        names[#names + 1] = name
      end
    end
    table.sort(names)
    session.petApi = #names > 0 and names or false  -- the global table is read once a session
  end
  if pet.trainingPoints == nil and session.petApi then pet.trainingApi = session.petApi end
  -- The Beast Training list as it was last read, and what of it fits the pet now.
  pcall(function()
    local saved = session.petTeachSaved()
    if saved then
      pet.teach = saved
      pet.teachNow = session.petTeachable(pet.level, pet.trainingPoints, session.petKnown(pet.abilities))
    end
  end)
  return pet
end

-- Lists which talent, quest, skill and item API functions exist on this client,
-- so missing data can be fixed in the next version of the addon.
local function getApiDiagnostics()
  local found = {}
  local patterns = { "Talent", "Quest", "Skill", "Profession", "Item" }
  for name, value in pairs(_G) do
    if type(name) == "string" then
      if name:match("^C_") and type(value) == "table" then
        for _, pattern in ipairs(patterns) do
          if name:find(pattern) then
            local fns = {}
            for fnName, fn in pairs(value) do
              if type(fn) == "function" then fns[#fns + 1] = fnName end
            end
            table.sort(fns)
            found[name] = fns
            break
          end
        end
      elseif type(value) == "function" and (name:find("Talent") or name:find("SkillLine") or name:find("Profession")) then
        found.globals = found.globals or {}
        found.globals[#found.globals + 1] = name
      end
    end
  end
  if found.globals then table.sort(found.globals) end
  return found
end

local function getTarget()
  if not UnitExists("target") then return nil end
  return {
    name = UnitName("target"),
    level = UnitLevel("target"),
    classification = UnitClassification("target"), -- normal, elite, rare, rareelite, worldboss
    creatureType = try(UnitCreatureType, "target"),
    family = try(UnitCreatureFamily, "target"),
    hostile = UnitCanAttack("player", "target") and true or false,
    player = UnitIsPlayer("target") and true or false,
  }
end

-- Quest window: offered or completed quest with its reward choices (with stats).
local function captureQuestWindow(kind)
  local q = { kind = kind, title = try(GetTitleText), id = try(GetQuestID), at = date("%H:%M:%S") }
  q.choices, q.rewards = {}, {}
  for i = 1, (try(GetNumQuestChoices) or 0) do
    local link = try(GetQuestItemLink, "choice", i)
    if link then q.choices[#q.choices + 1] = describeItem(link) end
  end
  for i = 1, (try(GetNumQuestRewards) or 0) do
    local link = try(GetQuestItemLink, "reward", i)
    if link then q.rewards[#q.rewards + 1] = describeItem(link) end
  end
  q.money = try(GetRewardMoney)
  q.xp = try(GetRewardXP)
  session.lastQuestWindow = q
end

-- Trainer window (class, pet or profession trainer): every service with cost and requirement.
local function captureTrainer()
  local t = { npc = UnitName("npc"), at = date("%H:%M:%S"), services = {} }
  for i = 1, (try(GetNumTrainerServices) or 0) do
    local name, subText, category = try(GetTrainerServiceInfo, i)
    if name then
      t.services[#t.services + 1] = {
        name = name, rank = subText, status = category, -- available, unavailable, used, header
        cost = try(GetTrainerServiceCost, i),
        levelReq = try(GetTrainerServiceLevelReq, i),
      }
    end
  end
  -- An empty read (list not loaded yet, or the window closing) must not erase a good one.
  local last = session.lastTrainer
  if #t.services == 0 and last and last.npc == t.npc and #(last.services or {}) > 0 then return end
  session.lastTrainer = t
end

-- Vendor window: items for sale with price and stats.
local function captureMerchant()
  local m = { npc = UnitName("npc"), at = date("%H:%M:%S"), items = {} }
  for i = 1, (try(GetMerchantNumItems) or 0) do
    local link = try(GetMerchantItemLink, i)
    local _, _, price, quantity = try(GetMerchantItemInfo, i)
    if link then
      local d = describeItem(link)
      d.price, d.quantity = price, quantity
      m.items[#m.items + 1] = d
    end
  end
  session.lastMerchant = m
end

--------------------------------------------------------------------------------------------
-- Persistent history (survives between snapshots): XP pacing, deaths, dungeon runs.
--------------------------------------------------------------------------------------------

local MAX_ENTRIES = 60
local tracker = { lastXP = nil, lastXPMax = nil, lastLevel = nil }

local function history()
  TrailScoutHistory = TrailScoutHistory or {}
  local h = TrailScoutHistory
  h.levelUps = h.levelUps or {}
  h.deaths = h.deaths or {}
  h.runs = h.runs or {}
  h.xpTotal = h.xpTotal or 0
  return h
end
session.history = history  -- for code defined above this point

local function push(list, entry)
  list[#list + 1] = entry
  while #list > MAX_ENTRIES do table.remove(list, 1) end
end

-- Values from roster APIs can be restricted ("secret") on this client; storing one makes the
-- SavedVariables write trip the blocked-action dialog. Comparing a secret value raises an error,
-- so a value that survives a comparison inside pcall is a plain one and safe to keep.
local function plain(v)
  if v == nil then return nil end
  local ok = pcall(function() return v == v end)
  return ok and v or nil
end

local function isTrue(v)
  local ok, r = pcall(function() return v == true end)
  return ok and r or false
end

-- Strip the "-Realm" suffix the guild roster adds to names. Battle.net hides real names
-- behind protected "|K...|k" tokens that only the UI can render; those are dropped.
local function shortName(name)
  name = plain(name)
  if type(name) ~= "string" or name == "" or name:find("|K", 1, true) then return nil end
  return name:match("^([^-]+)") or name
end

local function partyMembers()
  local members = {}
  for i = 1, 4 do
    local unit = "party" .. i
    if UnitExists(unit) then
      local _, class = UnitClass(unit)
      -- Online flag and map position tell whether the member can actually help right now.
      local entry = { name = UnitName(unit), level = UnitLevel(unit), class = class }
      pcall(function() entry.race = plain(select(2, UnitRace(unit))) end)
      -- Connection state can come back as a restricted value; any test on it must stay inside pcall.
      pcall(function() entry.online = (UnitIsConnected(unit) == true) and "yes" or "no" end)
      pcall(function()
        for k, v in pairs(unitMapPos(unit)) do entry[k] = plain(v) end
      end)
      members[#members + 1] = entry
    end
  end
  return members
end

-- Ask the server for fresh friend and guild rosters; the data arrives a moment later
-- and is read by the next snapshot.
local function requestRosters()
  if C_FriendList and C_FriendList.ShowFriends then pcall(C_FriendList.ShowFriends) end
  if IsInGuild and IsInGuild() then
    if C_GuildInfo and C_GuildInfo.GuildRoster then pcall(C_GuildInfo.GuildRoster)
    elseif GuildRoster then pcall(GuildRoster) end
  end
end

-- Communities (C_Club): every subscribed club except the guild, with its online members.
-- Club types: 0 Battle.net, 1 WoW character community, 2 guild, 3 other.
-- Enum.ClubMemberPresence: 1 online, 2 online on mobile, 3 offline, 4 away, 5 busy.
local CLUB = { types = { [0] = "bnet", [1] = "wow", [3] = "other" },
               online = { [1] = true, [4] = true, [5] = true } }

local function className(classID)
  local info = classID and C_CreatureInfo and try(C_CreatureInfo.GetClassInfo, classID)
  return info and info.className
end

local function getCommunities()
  if not (C_Club and C_Club.GetSubscribedClubs) then return nil end
  local out = {}
  for _, club in ipairs(try(C_Club.GetSubscribedClubs) or {}) do
    local clubType = plain(club.clubType)
    if clubType ~= 2 then
      local entry = { name = plain(club.name), type = CLUB.types[clubType] or tostring(clubType),
                      members = plain(club.memberCount), online = {} }
      for _, memberId in ipairs(try(C_Club.GetClubMembers, club.clubId) or {}) do
        local m = try(C_Club.GetMemberInfo, club.clubId, memberId)
        if m and not isTrue(m.isSelf) and CLUB.online[plain(m.presence)] then
          entry.online[#entry.online + 1] = { name = shortName(m.name), level = plain(m.level),
            class = className(plain(m.classID)), zone = plain(m.zone) }
        end
      end
      out[#out + 1] = entry
    end
  end
  return out
end

-- Guild name, own rank and member counts; nil when not in a guild.
local function getGuild()
  if not (IsInGuild and IsInGuild()) then return nil end
  local name, rank, rankIndex = try(GetGuildInfo, "player")
  local total, online = try(GetNumGuildMembers)
  return { name = plain(name), rank = plain(rank), rankIndex = plain(rankIndex),
           members = plain(total), online = plain(online) }
end

-- Online friends (character list, Battle.net friends playing WoW, guild, communities) with
-- level and zone, so a session can be planned around who is actually playing and where.
local function getOnlineFriends()
  local out, seen = {}, {}
  local function add(source, name, level, class, zone, realm)
    name = shortName(name)
    if not name or seen[name] then return end
    seen[name] = true
    out[#out + 1] = { source = source, name = name, level = plain(level), class = plain(class),
                      zone = plain(zone), realm = plain(realm) }
  end

  if C_FriendList and C_FriendList.GetNumFriends and C_FriendList.GetFriendInfoByIndex then
    for i = 1, (try(C_FriendList.GetNumFriends) or 0) do
      local f = try(C_FriendList.GetFriendInfoByIndex, i)
      if f and isTrue(f.connected) then add("friend", f.name, f.level, f.className, f.area) end
    end
  end

  if BNGetNumFriends and C_BattleNet and C_BattleNet.GetFriendAccountInfo then
    for i = 1, (try(BNGetNumFriends) or 0) do
      local a = try(C_BattleNet.GetFriendAccountInfo, i)
      local g = a and a.gameAccountInfo
      if g and isTrue(g.isOnline) and plain(g.clientProgram) == "WoW" then
        add("bnet", g.characterName, g.characterLevel, g.className, g.areaName, g.realmName)
      end
    end
  end

  if IsInGuild and IsInGuild() and GetNumGuildMembers and GetGuildRosterInfo then
    for i = 1, (try(GetNumGuildMembers) or 0) do
      local name, _, _, level, class, zone, _, _, online = try(GetGuildRosterInfo, i)
      if isTrue(online) and shortName(name) ~= UnitName("player") then
        add("guild", name, level, class, zone)
      end
    end
  end

  for _, club in ipairs(getCommunities() or {}) do
    for _, m in ipairs(club.online) do add("community", m.name, m.level, m.class, m.zone) end
  end
  return out
end

-- Count every XP point gained, including across level-ups, into a running total.
local function onXPUpdate()
  local xp, xpMax, level = UnitXP("player"), UnitXPMax("player"), UnitLevel("player")
  if tracker.lastXP then
    local gained
    if level > tracker.lastLevel then
      gained = (tracker.lastXPMax - tracker.lastXP) + xp
    else
      gained = xp - tracker.lastXP
    end
    if gained and gained > 0 then
      local h = history()
      h.xpTotal = h.xpTotal + gained
    end
  end
  tracker.lastXP, tracker.lastXPMax, tracker.lastLevel = xp, xpMax, level
end

-- XP pacing. A play session survives /reload and ends after SESSION_GAP seconds without a
-- snapshot. One XP sample is kept every SAMPLE_EVERY seconds (about the last hour), so the
-- recent rate is not diluted by an AFK break earlier in the session.
-- (The constants live inside the function: the file's top level is close to Lua's limit of
-- 200 local variables.)
local function getPace()
  local SESSION_GAP, SAMPLE_EVERY, MAX_SAMPLES, MIN_PACE_SECONDS = 1800, 300, 13, 300
  local h, now = history(), time()
  local s = h.pace
  if not s or now - (s.lastSeen or 0) > SESSION_GAP then
    s = { start = now, startedAt = date("%Y-%m-%d %H:%M"), startXP = h.xpTotal, samples = {} }
    h.pace = s
  end
  s.lastSeen = now
  s.samples = s.samples or {}
  local last = s.samples[#s.samples]
  if not last or now - last.t >= SAMPLE_EVERY then
    s.samples[#s.samples + 1] = { t = now, xp = h.xpTotal }
    while #s.samples > MAX_SAMPLES do table.remove(s.samples, 1) end
  end

  local pace = { sessionStartedAt = s.startedAt, sessionSeconds = now - s.start,
                 sessionXP = h.xpTotal - s.startXP }
  if pace.sessionSeconds >= MIN_PACE_SECONDS then
    pace.xpPerHour = math.floor(pace.sessionXP * 3600 / pace.sessionSeconds)
  end
  local first = s.samples[1]
  if first and now - first.t >= MIN_PACE_SECONDS then
    pace.recentSeconds = now - first.t
    pace.recentXPPerHour = math.floor((h.xpTotal - first.xp) * 3600 / pace.recentSeconds)
  end
  return pace
end

-- Quest log size and cap, so advice can tell whether another quest still fits.
local function getQuestLogSize()
  local out = {}
  local _, count
  if C_QuestLog and C_QuestLog.GetNumQuestLogEntries then _, count = try(C_QuestLog.GetNumQuestLogEntries) end
  if not count then _, count = try(GetNumQuestLogEntries) end
  out.count = plain(count)
  out.max = plain((C_QuestLog and try(C_QuestLog.GetMaxNumQuestsCanAccept)) or MAX_QUESTS or MAX_QUESTLOG_QUESTS)
  return out
end

-- Unspent talent points. Forever keeps them in the trait tree currency; UnitCharacterPoints
-- is the classic fallback.
local function unspentTalentPoints()
  local points = plain(try(UnitCharacterPoints, "player"))
  if type(points) ~= "number" then points = 0 end
  if C_ClassTalents and C_Traits then
    local configID = try(C_ClassTalents.GetActiveConfigID)
    local config = configID and try(C_Traits.GetConfigInfo, configID)
    for _, treeID in ipairs(config and config.treeIDs or {}) do
      for _, c in ipairs(try(C_Traits.GetTreeCurrencyInfo, configID, treeID, false) or {}) do
        local quantity = plain(c.quantity)
        if type(quantity) == "number" and quantity > points then points = quantity end
      end
    end
  end
  return points
end

-- Who gave each quest and where the character stood when taking it. The quest database
-- has no start point for many of Forever's new quests; this records the player's own.
-- The giver is the unit of the open quest window; quests started by an item have none.
local function onQuestAccepted(first, second)
  -- The event carries (questID) on this client and (logIndex, questID) on Classic-era ones.
  local questID = (type(second) == "number" and second > 0) and second or first
  if type(questID) ~= "number" or questID <= 0 then return end
  local h = history()
  h.questGivers = h.questGivers or {}
  local entry = { at = date("%Y-%m-%d %H:%M") }
  for _, unit in ipairs({ "questnpc", "npc" }) do
    if UnitExists(unit) and not UnitIsPlayer(unit) then
      entry.name = plain(UnitName(unit))
      local guid = plain(UnitGUID and UnitGUID(unit))
      if type(guid) == "string" then
        local kind, id = guid:match("^(%a+)%-[^-]*%-[^-]*%-[^-]*%-[^-]*%-(%d+)")
        entry.kind, entry.id = kind, tonumber(id)
      end
      break
    end
  end
  local pos = unitMapPos("player")
  entry.mapID, entry.x, entry.y = pos.mapID, pos.x, pos.y
  h.questGivers[questID] = entry
end

-- Mobs and deaths. The combat log is restricted on this client, so what the player fights is
-- read from units instead: the target, the pet's target and the enemy nameplates on screen.
-- Two things come out of it:
--   * TrailScoutHistory.mobs: level, rank and health of every mob the player targeted or
--     fought. The quest database has Classic's numbers and nothing for Forever's new mobs.
--   * the attackers stored with each death: the mobs that were on the player or the pet in
--     the last seconds, so a death says what killed and how many there were.
-- Unit values can be restricted ("secret") in combat; those are skipped, so a field is
-- missing rather than wrong.
local combat = { seen = {}, lastDeathAt = nil, maxMobs = 400 }

-- NPC id of a unit. Forever obfuscates the server and spawn parts of the GUID, so only the
-- NPC id is assumed to be a number.
function combat.npcId(unit)
  local guid = plain(try(UnitGUID, unit))
  if type(guid) ~= "string" then return nil end
  local kind, id = guid:match("^(%a+)%-[^-]*%-[^-]*%-[^-]*%-[^-]*%-(%d+)")
  if kind ~= "Creature" and kind ~= "Vehicle" then return nil end
  return tonumber(id)
end

-- What the client says about a unit the player can attack, or nil.
function combat.describe(unit)
  if not (isTrue(try(UnitExists, unit)) and isTrue(try(UnitCanAttack, "player", unit))) then return nil end
  local name = plain(try(UnitName, unit))
  if type(name) ~= "string" or name == "" then return nil end
  local level = plain(try(UnitLevel, unit))
  local rank = plain(try(UnitClassification, unit))
  local hp = plain(try(UnitHealthMax, unit))
  return {
    name = name,
    level = type(level) == "number" and level or nil,  -- -1 is a skull: too high to read
    elite = type(rank) == "string" and rank ~= "normal" and rank ~= "trivial" and rank ~= "minus" and rank or nil,
    hp = type(hp) == "number" and hp > 1 and hp or nil,
    player = isTrue(try(UnitIsPlayer, unit)) or nil,
  }
end

-- Adds a mob to the book, or widens what is known about it.
function combat.note(info, id)
  if not info or info.player then return end
  local h = history()
  h.mobs = h.mobs or {}
  local mob = h.mobs[info.name]
  if not mob then
    -- Keep the book small: at the cap, the mobs not seen for the longest make room.
    local names = {}
    for name in pairs(h.mobs) do names[#names + 1] = name end
    if #names >= combat.maxMobs then
      table.sort(names, function(a, b) return (h.mobs[a].at or "") < (h.mobs[b].at or "") end)
      for i = 1, #names - combat.maxMobs + 1 do h.mobs[names[i]] = nil end
    end
    mob = {}
    h.mobs[info.name] = mob
  end
  if info.level and info.level > 0 then
    mob.min = math.min(mob.min or info.level, info.level)
    -- Health goes with the highest level seen, so it is comparable between sightings.
    if info.level >= (mob.max or 0) and info.hp then mob.hp = info.hp end
    mob.max = math.max(mob.max or info.level, info.level)
  elseif info.level then
    mob.skull = true
  end
  if info.elite then mob.elite = info.elite end
  mob.id = id or mob.id
  mob.zone = plain(GetRealZoneText and GetRealZoneText()) or plain(GetZoneText()) or mob.zone
  mob.at = date("%Y-%m-%d %H:%M")
end

-- How often each ability is used: TrailScoutHistory.casts counts every cast of the player and
-- the pet that went off, by spell name, since the date in `since`, next to the number of
-- fights in the same period. An ability that is known but missing here was never used.
combat.maxCasts = 300

function combat.onCast(unit, spellID)
  unit, spellID = plain(unit), plain(spellID)
  if (unit ~= "player" and unit ~= "pet") or type(spellID) ~= "number" then return end
  local name = plain((C_Spell and try(C_Spell.GetSpellName, spellID)) or (try(GetSpellInfo, spellID)))
  if type(name) ~= "string" or name == "" then return end
  local h = history()
  h.casts = h.casts or { since = date("%Y-%m-%d"), fights = 0, player = {}, pet = {} }
  local book = h.casts[unit]
  local entry = book[name]
  if not entry then
    local known = 0
    for _ in pairs(book) do known = known + 1 end
    if known >= combat.maxCasts then return end
    entry = { n = 0 }
    book[name] = entry
  end
  entry.n = entry.n + 1
  entry.id = spellID
  entry.at = date("%Y-%m-%d %H:%M")
end

function combat.onFight()
  local h = history()
  h.casts = h.casts or { since = date("%Y-%m-%d"), fights = 0, player = {}, pet = {} }
  h.casts.fights = (h.casts.fights or 0) + 1
end

-- One look at who is on the player or the pet right now. Runs every second in combat.
function combat.scan()
  local units = {}
  local plates = C_NamePlate and try(C_NamePlate.GetNamePlates)
  if type(plates) == "table" then
    for _, plate in ipairs(plates) do
      local unit = plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
      if type(unit) == "string" then units[#units + 1] = unit end
    end
  end
  if #units == 0 then
    -- Enemy nameplates are off: the target and the pet's target are all there is.
    units[1] = "target"
    if not isTrue(try(UnitIsUnit, "target", "pettarget")) then units[2] = "pettarget" end
  end
  local now, count = GetTime(), {}
  for _, unit in ipairs(units) do
    local info = combat.describe(unit)
    if info then
      combat.note(info, combat.npcId(unit))
      local victim = unit .. "target"
      if isTrue(try(UnitIsUnit, victim, "player")) or isTrue(try(UnitIsUnit, victim, "pet")) then
        count[info.name] = (count[info.name] or 0) + 1
        local seen = combat.seen[info.name]
        -- The same name can be several mobs: keep the highest level and the largest pack.
        if seen and (seen.level or 0) > (info.level or 0) then info.level, info.hp = seen.level, seen.hp end
        info.n = math.max(count[info.name], seen and now - seen.at <= 10 and seen.n or 0)
        info.at = now
        combat.seen[info.name] = info
      end
    end
  end
end

function combat.onTarget()
  combat.note(combat.describe("target"), combat.npcId("target"))
end

function combat.tick()
  if isTrue(try(UnitAffectingCombat, "player")) or (InCombatLockdown and InCombatLockdown()) then
    pcall(combat.scan)
  end
end

-- The game's own death recap: the last hits the player took, newest first, so the first one
-- is the killing blow. Fills death.recap ({ source, spell, amount } per hit) and, when the
-- blow names its source, the killer. Returns true once the recap of this death was read.
-- The recap can arrive a moment after PLAYER_DEAD and can still hold the previous death:
-- one whose link or time says it is old is left alone.
function combat.readRecap(death)
  if not (C_DeathRecap and C_DeathRecap.GetRecapEvents) then return false end
  local link = plain(try(C_DeathRecap.GetRecapLink))
  local id = type(link) == "string" and tonumber(link:match("death:(%d+)")) or nil
  if id and id == combat.lastRecapID then return false end
  local events = try(C_DeathRecap.GetRecapEvents)
  if type(events) ~= "table" or (issecrettable and issecrettable(events)) then return false end
  local hits = {}
  for i = 1, 5 do
    local event = events[i]
    if type(event) ~= "table" or (issecrettable and issecrettable(event)) then break end
    local stamp = plain(event.timestamp)
    if i == 1 and type(stamp) == "number" and stamp > 1000000000 and math.abs(time() - stamp) > 60 then return false end
    local source = not isTrue(event.hideCaster) and plain(event.sourceName) or nil
    local guid, spell, amount = plain(event.sourceGUID), plain(event.spellName), plain(event.amount)
    hits[#hits + 1] = {
      source = type(source) == "string" and source ~= "" and source or nil,
      player = type(guid) == "string" and guid:find("^Player%-") and true or nil,
      spell = type(spell) == "string" and spell ~= "" and spell or nil,
      amount = type(amount) == "number" and amount or nil,
    }
    -- A fall, lava or drowning has no caster: the recap names the kind of damage instead.
    local env = plain(event.environmentalType)
    if type(env) == "string" and env ~= "" then hits[#hits].env = env end
  end
  if #hits == 0 then return false end
  combat.lastRecapID = id
  death.recap = hits
  local blow = hits[1]
  if blow.env and not blow.source then death.environment = blow.env end
  if blow.source then
    death.killer, death.killerIsPlayer, death.killerFrom = blow.source, blow.player and true or false, "recap"
    death.killerLevel = nil
    for _, attacker in ipairs(death.attackers or {}) do
      if attacker.name == blow.source then death.killerLevel = attacker.level end
    end
    local mob = not death.killerLevel and (history().mobs or {})[blow.source]
    if mob then death.killerLevel = mob.max end
  end
  return true
end

-- Log each death with place, level and what was attacking. The killer comes from the game's
-- death recap when it can be read (killerFrom = "recap"). Otherwise it is the hostile target,
-- else the highest attacker seen in the last seconds: a best guess. With none of them, killer
-- and killerIsPlayer stay nil, so a death is never recorded as "not a player" without evidence.
local function onDeath()
  -- PLAYER_DEAD fires twice per death on this client; keep one entry.
  local now = GetTime()
  if combat.lastDeathAt and now - combat.lastDeathAt < 10 then return end
  combat.lastDeathAt = now
  pcall(combat.scan)
  local attackers = {}
  for _, info in pairs(combat.seen) do
    if now - info.at <= 10 then
      attackers[#attackers + 1] = { name = info.name, level = info.level, elite = info.elite, hp = info.hp,
                                    n = info.n, player = info.player }
    end
  end
  combat.seen = {}
  table.sort(attackers, function(a, b)
    local la, lb = a.level or 0, b.level or 0
    if la < 0 then la = 999 end  -- a skull outranks any level
    if lb < 0 then lb = 999 end
    if la ~= lb then return la > lb end
    return a.name < b.name
  end)
  while #attackers > 6 do table.remove(attackers) end
  local loc = getLocation()
  local killer, killerIsPlayer, killerLevel
  local target = combat.describe("target")
  if target then
    killer, killerIsPlayer, killerLevel = target.name, target.player and true or false, target.level
  elseif attackers[1] then
    killer, killerIsPlayer, killerLevel = attackers[1].name, attackers[1].player and true or false, attackers[1].level
  end
  local death = {
    at = date("%Y-%m-%d %H:%M"), level = UnitLevel("player"),
    zone = loc.zone, subZone = loc.subZone, x = loc.x, y = loc.y,
    killer = killer, killerIsPlayer = killerIsPlayer, killerLevel = killerLevel,
    attackers = #attackers > 0 and attackers or nil,
    grouped = IsInGroup() and true or false,
    watched = true,  -- attackers were being recorded: none listed means none were seen
  }
  push(history().deaths, death)
  -- The recap is not always there yet when the event fires: look now and twice more.
  local read = false
  local function look()
    if not read then
      local ok, got = pcall(combat.readRecap, death)
      read = ok and got or false
    end
  end
  look()
  if C_Timer then
    C_Timer.After(1, look)
    C_Timer.After(3, look)
  end
end

local function onZoneChange()
  local inInstance, instanceType = IsInInstance()
  local h = history()
  if inInstance and instanceType == "party" then
    if not h.openRun then
      local name = GetInstanceInfo()
      h.openRun = { dungeon = name, start = time(), startedAt = date("%Y-%m-%d %H:%M"),
                    startXP = h.xpTotal, level = UnitLevel("player"), party = partyMembers() }
    end
  elseif h.openRun then
    local run = h.openRun
    run.minutes = math.floor((time() - run.start) / 60 + 0.5)
    run.xp = h.xpTotal - run.startXP
    run.start, run.startXP = nil, nil
    push(h.runs, run)
    h.openRun = nil
  end
end

-- Addon overlap check: loaded addons that do the same job, so a long addon list can be trimmed.
-- Groups are matched by folder name prefix (case-insensitive). Leatrix Plus and ElvUI bundle many
-- features, so they are listed in several groups: whether they really clash depends on which of
-- their options are turned on.
local ADDON_GROUPS = {
  { label = "Bags", names = { "Baganator", "Bagnon", "AdiBags", "ArkInventory", "OneBag", "Combuctor", "BetterBags", "ElvUI" } },
  { label = "Damage meters", names = { "Details", "Recount", "Skada" } },
  { label = "Action bars", names = { "Bartender4", "Dominos", "ElvUI" } },
  { label = "Unit frames", names = { "ElvUI", "ShadowedUnitFrames", "PitBull4", "XPerl", "Z-Perl", "SUF" } },
  { label = "Nameplates", names = { "Plater", "TidyPlates", "Kui_Nameplates", "ElvUI" } },
  { label = "Leveling guides", names = { "RXPGuides", "Guidelime", "AAP", "AzerothAutoPilot", "TourGuide", "Zygor" } },
  { label = "Quest auto-accept", names = { "ForeverAutoQuest", "QuickQuest", "AutoTurnIn", "Leatrix_Plus" } },
  { label = "Waypoint arrows", names = { "TomTom", "Carbonite", "Waypoints" } },
  { label = "World map coordinates", names = { "WhereYouAt", "OpenMap", "Mapster", "Leatrix_Maps", "MapCoords" } },
  { label = "Auction house", names = { "Auctionator", "Auctioneer", "TradeSkillMaster", "TSM", "aux" } },
  { label = "Vendor price in tooltips", names = { "BetterVendorPrice", "VendorPrice", "Auctionator", "TradeSkillMaster" } },
  { label = "Fast loot", names = { "SpeedyAutoLoot", "FasterLoot", "AutoLooter", "Leatrix_Plus" } },
  { label = "Swing / auto shot timers", names = { "AutoshotForever", "Quartz", "WeaponSwingTimer", "SwingTimer" } },
  { label = "Chat", names = { "Prat", "Chatter", "ElvUI" } },
  { label = "Tooltips", names = { "TipTac", "TinyTooltip", "ElvUI" } },
  { label = "Rare scanners", names = { "RareScanner", "NPCScan", "SilverDragon", "UnitScan" } },
}

local function addonList()
  local num = (C_AddOns and C_AddOns.GetNumAddOns) or GetNumAddOns
  local info = (C_AddOns and C_AddOns.GetAddOnInfo) or GetAddOnInfo
  local loaded = (C_AddOns and C_AddOns.IsAddOnLoaded) or IsAddOnLoaded
  local out = {}
  for i = 1, (try(num) or 0) do
    local name, title = try(info, i)
    if name then
      out[#out + 1] = { name = name, title = title and title:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") or name,
                        loaded = try(loaded, i) and true or false }
    end
  end
  return out
end

-- {label, addons = {names}} for every group with two or more loaded addons.
local function addonOverlaps(list)
  local loadedNames = {}
  for _, a in ipairs(list) do if a.loaded then loadedNames[#loadedNames + 1] = a.name end end
  local result = {}
  for _, group in ipairs(ADDON_GROUPS) do
    local hits, seen = {}, {}
    for _, name in ipairs(loadedNames) do
      local lower = name:lower()
      for _, prefix in ipairs(group.names) do
        if lower:sub(1, #prefix) == prefix:lower() then
          -- Plugins (Details_Streamer, ...) count as their parent addon.
          local root = name:match("^([^_]+)_") or name
          if prefix:find("_") then root = name end
          if not seen[root] then seen[root] = true; hits[#hits + 1] = root end
          break
        end
      end
    end
    if #hits > 1 then result[#result + 1] = { label = group.label, addons = hits } end
  end
  return result
end

-- Snapshot section: loaded addon count, the full list and the overlaps.
local function getAddons()
  local list = addonList()
  local loaded = {}
  for _, a in ipairs(list) do if a.loaded then loaded[#loaded + 1] = a.name end end
  return { loaded = loaded, total = #list, overlaps = addonOverlaps(list) }
end

-- Heavy sections (thousands of completed quest IDs, the whole spellbook, 120 action slots plus
-- their bindings, the addon list) are cached and only rebuilt after an event that can change
-- them, so the periodic refresh stays cheap. A section missing from `heavyFresh` is rebuilt.
local heavyCache, heavyFresh = {}, {}
local talentRetries, perkRetries = 0, 0
local HEAVY_EVENTS = {
  QUEST_TURNED_IN = "completedQuests",
  TRAIT_CONFIG_UPDATED = "talents", TRAIT_TREE_CURRENCY_INFO_UPDATED = "talents",
  PLAYER_LEVEL_UP = "talents", PLAYER_TALENT_UPDATE = "talents",
  SPELLS_CHANGED = "spellbook", LEARNED_SPELL_IN_TAB = "spellbook",
  ACTIONBAR_SLOT_CHANGED = "actionBars", UPDATE_BINDINGS = "actionBars",
}

local function invalidateHeavy()
  for key in pairs(heavyFresh) do heavyFresh[key] = nil end
end

-- The sections that made most of the periodic snapshot's garbage (quest log, bags, online
-- friends, communities, reputations) are cached the same way, with two differences: several events
-- can make one stale, and each also expires after SOFT_SECONDS, because part of what it holds
-- changes with no event at all (a friend's zone, a party member taking a quest, an item
-- name that arrives late from the server).
session.SOFT_SECONDS = { quests = 120, bags = 120, onlineFriends = 60, communities = 120, reputations = 300 }
session.SOFT_EVENTS = {
  QUEST_LOG_UPDATE = { "quests" }, QUEST_ACCEPTED = { "quests" }, QUEST_REMOVED = { "quests" },
  QUEST_TURNED_IN = { "quests" }, GROUP_ROSTER_UPDATE = { "quests" },
  BAG_UPDATE = { "bags" }, BAG_UPDATE_DELAYED = { "bags" },
  -- A level changes what each quest pays; a level or a trained skill, what can be worn.
  PLAYER_LEVEL_UP = { "quests", "bags" }, SPELLS_CHANGED = { "bags" }, LEARNED_SPELL_IN_TAB = { "bags" },
  FRIENDLIST_UPDATE = { "onlineFriends" }, BN_FRIEND_INFO_CHANGED = { "onlineFriends" },
  BN_FRIEND_ACCOUNT_ONLINE = { "onlineFriends" }, BN_FRIEND_ACCOUNT_OFFLINE = { "onlineFriends" },
  CLUB_MEMBER_PRESENCE_UPDATED = { "communities" }, CLUB_MEMBER_UPDATED = { "communities" },
  UPDATE_FACTION = { "reputations" },
}

-- The quest log for the route, the alerts and the Scout macro: the cached list while it is
-- fresh, so they stop reading the whole log again on every check. An empty list is not
-- kept: the log may simply not be loaded yet.
function session.questLog()
  local builtAt = heavyFresh.quests
  if builtAt and GetTime() - builtAt < session.SOFT_SECONDS.quests then return heavyCache.quests end
  local list = getQuestLog()
  if list[1] then heavyCache.quests, heavyFresh.quests = list, GetTime() end
  return list
end

-- Makes every soft section stale: before a snapshot the player asked for, and at logout.
function session.staleSoft()
  for key in pairs(session.SOFT_SECONDS) do heavyFresh[key] = nil end
end

-- Size of every zone map in yards, so the offline tools can turn map percent into walking
-- time. The client converts map positions to world positions for any map, so all zones are
-- measured once per session without visiting them. Map IDs are probed in a range because
-- Forever adds zones whose IDs are not listed anywhere.
local function getMapSizes()
  local MAP_ID_PROBE = 2600
  if not (C_Map and C_Map.GetWorldPosFromMapPos and C_Map.GetMapInfo and CreateVector2D) then return nil end
  local zoneType = Enum and Enum.UIMapType and Enum.UIMapType.Zone or 3
  local topLeft, bottomRight = CreateVector2D(0, 0), CreateVector2D(1, 1)
  local sizes = {}
  for mapID = 1, MAP_ID_PROBE do
    local info = try(C_Map.GetMapInfo, mapID)
    if info and info.mapType == zoneType then
      pcall(function()
        local _, a = C_Map.GetWorldPosFromMapPos(mapID, topLeft)
        local _, b = C_Map.GetWorldPosFromMapPos(mapID, bottomRight)
        local top, left = a:GetXY()
        local bottom, right = b:GetXY()
        local width, height = math.abs(left - right), math.abs(top - bottom)
        if width > 0 and height > 0 then
          sizes[mapID] = { w = math.floor(width + 0.5), h = math.floor(height + 0.5) }
        end
      end)
    end
  end
  return sizes
end

-- Reputations as the Reputation pane lists them: `standing` 1 (Hated) to 8 (Exalted) and the
-- points earned inside it. The client does not list the factions under a collapsed header,
-- so such a header is kept with `collapsed` for the tools to say what is missing.
function session.reputations()
  local list = {}
  local modern = C_Reputation and C_Reputation.GetNumFactions and C_Reputation.GetFactionDataByIndex
  local num = try(modern and C_Reputation.GetNumFactions or GetNumFactions) or 0
  for i = 1, num do
    local name, standing, low, high, value, header, collapsed, hasRep, id, _
    if modern then
      local data = try(C_Reputation.GetFactionDataByIndex, i)
      if type(data) == "table" then
        name, standing, id = data.name, data.reaction, data.factionID
        low, high, value = data.currentReactionThreshold, data.nextReactionThreshold, data.currentStanding
        header, collapsed, hasRep = data.isHeader, data.isCollapsed, data.isHeaderWithRep
      end
    else
      name, _, standing, low, high, value, _, _, header, collapsed, hasRep, _, _, id = try(GetFactionInfo, i)
    end
    if name and header and collapsed then
      list[#list + 1] = { name = name, collapsed = true }
    elseif name and (not header or hasRep) then
      list[#list + 1] = { name = name, id = id, standing = standing,
        value = (value or 0) - (low or 0), max = (high or 0) - (low or 0) }
    end
  end
  return #list > 0 and list or nil
end

-- Build each section independently so one failing API cannot wipe the whole snapshot.
-- Any error message is stored under `errors` to help debugging.
local function buildSnapshot()
  local snap, errors = {}, {}
  -- What each section costs to build (memory allocated, time), kept in the snapshot as
  -- `buildCost`: this runs on a timer for the whole session, so its garbage adds up.
  local cost = {}
  local clock = debugprofilestop or function() return 0 end
  local function measured(key, fn)
    local kb, ms = session.kb(), clock()
    local ok, value = pcall(fn)
    kb, ms = session.kb() - kb, clock() - ms
    cost[#cost + 1] = { key = key, kb = kb, ms = ms }
    return ok, value
  end
  local function section(key, fn)
    local ok, value = measured(key, fn)
    if ok then
      snap[key] = value
    else
      errors[key] = tostring(value)
    end
  end
  -- Like section(), but reuses the cached value until its event invalidates it (or, for a
  -- soft section, until it is too old). A failed
  -- build keeps the previous value and is retried on the next snapshot.
  local function heavySection(key, fn)
    local builtAt, maxAge = heavyFresh[key], session.SOFT_SECONDS[key]
    if not builtAt or (maxAge and GetTime() - builtAt >= maxAge) then
      local ok, value = measured(key, fn)
      if ok then
        heavyCache[key], heavyFresh[key] = value, GetTime()
      else
        errors[key] = tostring(value)
      end
    end
    snap[key] = heavyCache[key]
  end

  section("savedAt", function() return date("%Y-%m-%d %H:%M:%S") end)
  section("question", function() return session.question end)
  section("weights", function()
    local weights, source, role = activeWeights()
    return weights and { source = source, role = role, values = weights } or nil
  end)
  section("name", function() return UnitName("player") end)
  section("realm", function() return GetRealmName() end)
  -- Non-localized tokens ("HUNTER", "Troll", "Horde") so offline tools can filter quests.
  section("class", function() return select(2, UnitClass("player")) end)
  section("race", function() return select(2, UnitRace("player")) end)
  section("faction", function() return UnitFactionGroup("player") end)
  section("level", function() return UnitLevel("player") end)
  section("xp", function() return UnitXP("player") end)
  section("xpMax", function() return UnitXPMax("player") end)
  section("rested", function() return GetXPExhaustion() or 0 end)
  -- Whether the game counts the character as resting right now (inn or city).
  section("resting", function() return IsResting and IsResting() and true or false end)
  section("money", function() return GetMoney() end)
  -- Current health is a protected "secret" value on this client: storing it makes the
  -- SavedVariables write trip the "blocked action" dialog, so only the maximum is kept.
  section("healthMax", function()
    local ok, value = pcall(function() return UnitHealthMax("player") + 0 end)
    return ok and value or nil
  end)
  section("location", getLocation)
  section("instance", function()
    local inInstance, instanceType = IsInInstance()
    return inInstance and { name = GetInstanceInfo(), type = instanceType } or nil
  end)
  section("party", function() return IsInGroup() and partyMembers() or nil end)
  heavySection("onlineFriends", getOnlineFriends)
  section("guild", getGuild)
  heavySection("communities", getCommunities)
  section("pvpFlagged", function() return UnitIsPVP("player") and true or false end)
  section("currentRun", function()
    local run = history().openRun
    return run and { dungeon = run.dungeon, startedAt = run.startedAt, xpSoFar = history().xpTotal - (run.startXP or 0) } or nil
  end)
  section("target", getTarget)
  heavySection("quests", getQuestLog)
  section("questLog", getQuestLogSize)
  section("pace", getPace)
  heavySection("completedQuests", getCompletedQuests)
  section("equipment", getEquipment)
  heavySection("bags", getBags)
  section("skills", getSkills)
  heavySection("reputations", session.reputations)
  -- Talent text arrives late from the server: rebuild on the next snapshots until it is all
  -- there (a few tries, since some talents have no description at all).
  talentsIncomplete = false
  local talentsWereFresh = heavyFresh.talents
  heavySection("talents", getTalents)
  heavySection("traitSystems", getTraitSystems)
  if not talentsWereFresh and talentsIncomplete and talentRetries < 5 then
    talentRetries = talentRetries + 1
    heavyFresh.talents, heavyFresh.traitSystems = nil, nil
  end
  -- Keep the API names until some other trait system comes back with readable nodes.
  local perksFound = false
  for _, system in ipairs(snap.traitSystems or {}) do
    for _, tree in ipairs(system.trees or {}) do
      if #tree.nodes > 0 then perksFound = true end
    end
  end
  if not perksFound then
    heavySection("traitApi", getTraitApiNames)
    -- Perk trees (legacy) arrive some time after login: probe again on the next snapshots,
    -- for about five minutes, instead of caching the empty answer.
    if perkRetries < 15 then
      perkRetries = perkRetries + 1
      heavyFresh.traitSystems = nil
    end
  end
  section("unspentTalentPoints", function() return try(UnitCharacterPoints, "player") end)
  section("pet", getPet)
  section("hearth", getHearth)
  section("upkeep", getUpkeep)
  section("flights", function() return TrailScoutHistory and TrailScoutHistory.flights end)
  section("recipes", function() return TrailScoutHistory and TrailScoutHistory.recipes end)
  section("casts", function() return TrailScoutHistory and TrailScoutHistory.casts end)
  section("addonLoad", function() return TrailScoutHistory and TrailScoutHistory.addonLoad end)
  section("luaErrors", function() return TrailScoutHistory and TrailScoutHistory.luaErrors end)
  section("luaErrorSource", function() return session.errorSource and session.errorSource() end)
  section("selfCost", function()
    local rows, total = {}, 0
    for label, c in pairs(session.costs) do
      rows[#rows + 1] = { key = label, kb = math.floor(c.kb + 0.5), n = c.n }
      total = total + c.kb
    end
    table.sort(rows, function(a, b) return a.kb > b.kb end)
    while #rows > 12 do rows[#rows] = nil end
    local seconds = math.max(1, GetTime() - (session.costSince or GetTime()))
    return { seconds = math.floor(seconds), kbPerSecond = math.floor(total / seconds * 10 + 0.5) / 10, top = rows }
  end)
  section("buffs", function() return getAuras("player", "HELPFUL") end)
  section("debuffs", function() return getAuras("player", "HARMFUL") end)
  heavySection("spellbook", getSpellbook)
  heavySection("actionBars", getActionBars)
  section("lastQuestWindow", function() return session.lastQuestWindow end)
  section("lastTrainer", function() return session.lastTrainer end)
  section("lastMerchant", function() return session.lastMerchant end)
  section("lastRolls", function() return session.lastRolls end)
  section("locale", function() return GetLocale() end)
  heavySection("addons", getAddons)  -- the loaded addon list cannot change without a /reload
  heavySection("mapSizes", getMapSizes)  -- zone sizes never change within a session
  -- Only collect API diagnostics while some section is still empty.
  local talentsFound = snap.talents and ((snap.talents.trees and #snap.talents.trees > 0) or (snap.talents.tabs and #snap.talents.tabs > 0))
  if not talentsFound or not (snap.skills and #snap.skills > 0) then
    section("apiDiagnostics", getApiDiagnostics)
  end

  if next(errors) then snap.errors = errors end
  local totalKb, totalMs = 0, 0
  for _, c in ipairs(cost) do totalKb, totalMs = totalKb + math.max(0, c.kb), totalMs + c.ms end
  table.sort(cost, function(a, b) return a.kb > b.kb end)
  local top = {}
  for i = 1, math.min(8, #cost) do
    top[i] = { key = cost[i].key, kb = math.floor(cost[i].kb + 0.5), ms = math.floor(cost[i].ms * 10 + 0.5) / 10 }
  end
  snap.buildCost = { kb = math.floor(totalKb + 0.5), ms = math.floor(totalMs * 10 + 0.5) / 10, top = top,
                     macro = session.macroCost }
  -- During logout the client tears unit data down (XP, money and bags read as empty);
  -- never overwrite a good snapshot with one of those.
  local valid = (snap.xpMax or 0) > 0 and type(snap.bags) == "table" and next(snap.bags) ~= nil
  if valid then
    TrailScoutDB = snap
  end
  return valid
end

frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("QUEST_DETAIL")
frame:RegisterEvent("QUEST_COMPLETE")
pcall(frame.RegisterEvent, frame, "QUEST_ACCEPTED")
pcall(frame.RegisterEvent, frame, "QUEST_DATA_LOAD_RESULT")
pcall(frame.RegisterEvent, frame, "QUEST_LOG_UPDATE")
pcall(frame.RegisterEvent, frame, "PLAYER_TARGET_CHANGED")
pcall(frame.RegisterEvent, frame, "CHAT_MSG_ADDON")
frame:RegisterEvent("TRAINER_SHOW")
pcall(frame.RegisterEvent, frame, "TRAINER_UPDATE")
frame:RegisterEvent("MERCHANT_SHOW")
frame:RegisterEvent("PLAYER_XP_UPDATE")
frame:RegisterEvent("PLAYER_LEVEL_UP")
frame:RegisterEvent("PLAYER_DEAD")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
pcall(frame.RegisterEvent, frame, "ZONE_CHANGED")
pcall(frame.RegisterEvent, frame, "PLAYER_CAMPING")
frame:RegisterEvent("START_LOOT_ROLL")
frame:RegisterEvent("PLAYER_LOGOUT")
frame:RegisterEvent("TAXIMAP_OPENED")
frame:RegisterEvent("TRADE_SKILL_SHOW")
pcall(frame.RegisterEvent, frame, "NEW_RECIPE_LEARNED")
pcall(frame.RegisterEvent, frame, "TRADE_SKILL_LIST_UPDATE")
-- Events that can change an upkeep alert. Some may not exist on every client, so each
-- registration is protected.
local ALERT_EVENTS = {
  BAG_UPDATE_DELAYED = true, UNIT_PET = true, UNIT_HAPPINESS = true, PET_UI_UPDATE = true,
  UPDATE_INVENTORY_DURABILITY = true, PLAYER_REGEN_ENABLED = true, PLAYER_ALIVE = true,
  PLAYER_UNGHOST = true, PLAYER_UPDATE_RESTING = true, PLAYER_MOUNT_DISPLAY_CHANGED = true,
  PLAYER_LEVEL_UP = true, TRAIT_CONFIG_UPDATED = true,
}
for event in pairs(ALERT_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
-- Where a failed quest share is reported (share.onSystem).
pcall(frame.RegisterEvent, frame, "CHAT_MSG_SYSTEM")
pcall(frame.RegisterEvent, frame, "UI_INFO_MESSAGE")
-- Ability use (combat.onCast): casts that went off, and the start of each fight.
-- Only the player's and the pet's casts: registered for every unit, a city fires it all the time.
if not (frame.RegisterUnitEvent and pcall(frame.RegisterUnitEvent, frame, "UNIT_SPELLCAST_SUCCEEDED", "player", "pet")) then
  pcall(frame.RegisterEvent, frame, "UNIT_SPELLCAST_SUCCEEDED")
end
pcall(frame.RegisterEvent, frame, "PLAYER_REGEN_DISABLED")
pcall(frame.RegisterEvent, frame, "ADDON_ACTION_BLOCKED")
pcall(frame.RegisterEvent, frame, "ADDON_ACTION_FORBIDDEN")
for event in pairs(HEAVY_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
for event in pairs(session.SOFT_EVENTS) do pcall(frame.RegisterEvent, frame, event) end
function session.onEvent(_, event, arg1, arg2, arg3, arg4)
  -- A level or a trained skill changes what can be worn: ask the game again.
  if event == "PLAYER_LEVEL_UP" or event == "SPELLS_CHANGED" or event == "LEARNED_SPELL_IN_TAB" then
    session.useCache = nil
  end
  if HEAVY_EVENTS[event] then
    -- Only mark the section stale; the next snapshot rebuilds it. Trait systems (legacy
    -- perks) change together with talents.
    heavyFresh[HEAVY_EVENTS[event]] = nil
    if HEAVY_EVENTS[event] == "talents" then heavyFresh.traitSystems, talentRetries, perkRetries = nil, 0, 0 end
  end
  for _, key in ipairs(session.SOFT_EVENTS[event] or {}) do heavyFresh[key] = nil end
  if event == "PLAYER_LOGIN" then
    pcall(session.lootArrowApply)
    pcall(session.questXpPrune)
    if C_Timer and C_Timer.After then C_Timer.After(8, function() pcall(session.interactKeyHint) pcall(remind.restedAtLogin) end) end
    session.costSince = GetTime()
    -- Clean recipe lists saved under the wrong profession by older versions.
    pcall(function()
      if TrailScoutHistory and TrailScoutHistory.recipes then dropDuplicateRecipes(TrailScoutHistory.recipes) end
    end)
    onXPUpdate()
    requestRosters()
    if session.attachErrors then pcall(session.attachErrors) end
    pcall(share.register)
    if C_Timer then
      C_Timer.After(10, function() scheduleAlerts() end)
      C_Timer.After(6, function() pcall(welcome) end)
      C_Timer.After(4, function() pcall(routeResume) end)
      C_Timer.After(2, function() pcall(setupUi) end)
    end
    -- Keep the snapshot fresh while playing, so a plain /reload always saves current data.
    -- Rosters are re-requested each tick; the server throttles them and the next tick reads them.
    if C_Timer and C_Timer.NewTicker then
      C_Timer.NewTicker(1, session.costed("timer: combat", combat.tick))  -- who is attacking, for the death log and the mob book
      C_Timer.After(5, function() pcall(buildSnapshot) end)
      C_Timer.NewTicker(20, session.costed("timer: snapshot and macro", function()
        -- Never spend frame time on a snapshot mid-fight; the first tick after combat catches
        -- up, and a /reload in combat still refreshes through PLAYER_LOGOUT.
        if not (InCombatLockdown and InCombatLockdown()) then
          pcall(requestRosters)
          pcall(buildSnapshot)
          local kb = session.kb()
          pcall(macro.refreshIfNeeded)  -- the nearest quest mobs change as the player moves
          session.macroCost = math.floor(math.max(0, session.kb() - kb) + 0.5)
        end
        scheduleAlerts()
      end))
    end
  elseif event == "CHAT_MSG_ADDON" then
    if arg1 == share.PREFIX then pcall(share.onMessage, arg2, arg3, arg4) end
  elseif event == "CHAT_MSG_SYSTEM" or event == "UI_INFO_MESSAGE" then
    -- UI_INFO_MESSAGE carries (type, text) on newer clients and (text) on older ones.
    -- CHAT_MSG_SYSTEM carries the text first (the second argument is an empty sender).
    pcall(share.onSystem, (event == "UI_INFO_MESSAGE" and type(arg2) == "string") and arg2 or arg1)
  elseif event == "PLAYER_TARGET_CHANGED" then
    pcall(combat.onTarget)
    if macro.onTarget then pcall(macro.onTarget) end
  elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
    pcall(combat.onCast, arg1, arg3)  -- (unit, cast GUID, spell id)
  elseif event == "PLAYER_REGEN_DISABLED" then
    pcall(combat.onFight)
  elseif event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
    if session.onBlocked then pcall(session.onBlocked, arg1, arg2) end
  elseif event == "QUEST_LOG_UPDATE" then
    session.routeLogDirty = true
    macro.refreshSoon()
  elseif event == "PLAYER_XP_UPDATE" then
    onXPUpdate()
  elseif event == "PLAYER_LEVEL_UP" then
    push(history().levelUps, { level = arg1, at = date("%Y-%m-%d %H:%M"), zone = GetZoneText() })
  elseif event == "PLAYER_DEAD" then
    onDeath()
  elseif event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" then
    onZoneChange()
    if C_Timer and C_Timer.After then C_Timer.After(3, function() pcall(remind.deathSpot) end) end
  elseif event == "ZONE_CHANGED" then
    pcall(remind.deathSpot)
  elseif event == "PLAYER_CAMPING" then
    pcall(remind.campingOutside)
  elseif event == "PLAYER_LOGOUT" then
    -- Fires on /reload and logout: refresh the snapshot so a plain /reload is enough.
    -- The periodic refresh already holds a fresh snapshot; this only adds a last update when data is still readable.
    session.staleSoft()  -- the saved file must not carry a quest log or bags from two minutes ago
    pcall(buildSnapshot)
    session.question = nil
  elseif event == "TAXIMAP_OPENED" then
    pcall(captureTaxi)
  elseif event == "TRADE_SKILL_SHOW" then
    -- Recipe data can arrive a moment after the window opens.
    pcall(captureTradeSkill)
    if C_Timer then C_Timer.After(1, function() pcall(captureTradeSkill) end) end
  elseif event == "START_LOOT_ROLL" then
    local link = try(GetLootRollItemLink, arg1)
    if link and hasWeights() and setting("lootAdvice") then adviseItem(link) end
    -- The roll window opens, and the item's data can arrive, a moment after the event.
    pcall(session.rollLabels)
    if C_Timer then
      C_Timer.After(0.3, function() pcall(session.rollLabels) end)
      C_Timer.After(1.5, function() pcall(session.rollLabels) end)
    end
  elseif event == "NEW_RECIPE_LEARNED" or event == "TRADE_SKILL_LIST_UPDATE" then
    -- A recipe learned while the profession window is open (or just closed) was missing from
    -- the saved list until the window was opened again. Read once per burst of events.
    if C_Timer and not session.recipeTimer then
      session.recipeTimer = true
      C_Timer.After(1, function()
        session.recipeTimer = nil
        pcall(captureTradeSkill)
      end)
    end
  elseif event == "QUEST_ACCEPTED" then
    pcall(onQuestAccepted, arg1, arg2)
  elseif event == "QUEST_DATA_LOAD_RESULT" then
    if session.survey then session.survey.loaded(arg1, arg2) end
  elseif event == "QUEST_DETAIL" then
    captureQuestWindow("offered")
  elseif event == "QUEST_COMPLETE" then
    captureQuestWindow("turnin")
    pcall(remind.questReward)
  elseif event == "TRAINER_SHOW" or event == "TRAINER_UPDATE" then
    captureTrainer()
    pcall(session.petTeachRead)
    -- The client fills the list a moment after the window opens: read it again.
    if event == "TRAINER_SHOW" and C_Timer then
      C_Timer.After(1, function() pcall(captureTrainer) pcall(session.petTeachRead, true) scheduleAlerts() end)
    else
      pcall(scheduleAlerts)  -- a rank just taught leaves the list: say what is left
    end
  elseif event == "MERCHANT_SHOW" then
    captureMerchant()
    pcall(remind.petFood)
    pcall(remind.drinks)
  end
  if ALERT_EVENTS[event] then scheduleAlerts() end
end
frame:SetScript("OnEvent", function(self, event, ...)
  local before = session.kb()
  session.onEvent(self, event, ...)
  session.spend(event, before)
end)

-- /scout [question] : store the optional question and build the snapshot.
-- The player then types /reload themselves: any reload started from addon code
-- (ReloadUI or a prefilled chat line) is tainted and blocked on this client.
-- /wow and /feli are older aliases.

-- Compact one-line export of the current snapshot, shown in a copy box so it can be pasted
-- straight into an AI chat without a /reload. Its words follow the client language like the
-- rest of the addon; the FX1 marker and the Q<id> quest tags stay as they are.
-- Abilities as the player thinks of them: one entry per ability with the highest rank
-- learned ("Arcane Shot 5"), per spellbook tab. The spellbook lists every rank on its own
-- line; passives are left out. Returns { { name = tab, list = { "Name 5", ... } }, ... }.
function remind.abilities(spellbook)
  local tabs = {}
  -- A menu that opens other spells ("Aspect", "Track") is listed like a spell but has no
  -- spell id; on a client that gives ids, an entry without one is such a menu.
  local hasIds = false
  for _, tab in ipairs(spellbook or {}) do
    for _, spell in ipairs(tab.spells or {}) do
      if spell.id then hasIds = true end
    end
  end
  for _, tab in ipairs(spellbook or {}) do
    local order, best = {}, {}
    for _, spell in ipairs(tab.spells or {}) do
      local name = plainText(spell.name)
      if name and name ~= "" and not spell.passive and (spell.id or not hasIds) then
        local rank = tonumber(tostring(spell.rank or ""):match("%d+")) or 0
        if best[name] == nil then order[#order + 1] = name end
        if rank >= (best[name] or 0) then best[name] = rank end
      end
    end
    local list = {}
    for i, name in ipairs(order) do list[i] = best[name] > 0 and (name .. " " .. best[name]) or name end
    if #list > 0 then tabs[#tabs + 1] = { name = tostring(tab.name), list = list } end
  end
  return tabs
end

-- "/scout abilities": what the character has learned, in chat. Abilities with their highest
-- rank, tab by tab, then the skills (professions) with their level.
function remind.abilityLines()
  local tabs = remind.abilities(getSpellbook())
  if #tabs == 0 then return nil end
  local lines = {}
  for _, tab in ipairs(tabs) do
    lines[#lines + 1] = "|cffffd100" .. tab.name .. "|r: " .. table.concat(tab.list, ", ")
  end
  local known, skills = getSkills(), {}
  table.sort(known, function(a, b)  -- highest first; the client lists them in no fixed order
    local x, y = tonumber(a.rank) or 0, tonumber(b.rank) or 0
    if x ~= y then return x > y end
    return tostring(a.name) < tostring(b.name)
  end)
  for _, skill in ipairs(known) do
    skills[#skills + 1] = tostring(skill.name) .. " " .. tostring(skill.rank) .. "/" .. tostring(skill.max)
  end
  if #skills > 0 then lines[#lines + 1] = "|cffffd100" .. T("Skills") .. "|r: " .. table.concat(skills, ", ") end
  return lines
end

function remind.abilitiesCommand()
  local lines = remind.abilityLines()
  if not lines then
    say(T("the spellbook is not loaded yet: try again in a moment."))
    return
  end
  say(T("abilities you know, with the highest rank learned:"))
  for _, line in ipairs(lines) do say(line) end
end

-- The same list for the TrailScout window (Tools page).
function remind.abilitiesText()
  local lines = remind.abilityLines()
  if not lines then return T("the spellbook is not loaded yet: try again in a moment.") end
  return T("abilities you know, with the highest rank learned:") .. "\n\n" .. table.concat(lines, "\n\n")
end

local function compactText(snap)
  local out = {}
  local function add(x) out[#out + 1] = x end
  local loc = snap.location or {}
  add(string.format(T("FX1 %s | %s %s %s | level %s %s/%s XP rested %s | %s copper | %s - %s %.1f,%.1f map %s"),
    tostring(snap.savedAt), tostring(snap.race), tostring(snap.class), tostring(snap.faction),
    tostring(snap.level), tostring(snap.xp), tostring(snap.xpMax),
    tostring(snap.rested), tostring(snap.money), tostring(loc.zone), tostring(loc.subZone),
    tonumber(loc.x) or 0, tonumber(loc.y) or 0, tostring(loc.mapID)))
  if snap.question then add(T("QUESTION: ") .. snap.question) end
  local h = snap.hearth or {}
  add(string.format(T("hearthstone: %s cooldown %ss"), tostring(h.bind), tostring(h.cooldownLeft)))
  local u = snap.upkeep or {}
  add(string.format(T("free bag slots %s, lowest durability %s%%"), tostring(u.freeSlots), tostring(u.lowestDurability)))
  local b = {}
  for _, a in ipairs(snap.buffs or {}) do b[#b + 1] = tostring(a.name) .. (a.left and ("(" .. a.left .. "s)") or "") end
  add(T("buffs: ") .. table.concat(b, ", "))
  local pet = snap.pet
  if pet then add(string.format(T("pet: %s %s level %s xp %s/%s happiness %s"), tostring(pet.name), tostring(pet.family),
    tostring(pet.level), tostring(pet.xp), tostring(pet.xpMax), tostring(pet.happiness))) end
  local party = {}
  for _, m in ipairs(snap.party or {}) do party[#party + 1] = tostring(m.name) .. " " .. tostring(m.class) .. " " .. tostring(m.level) .. " " .. tostring(m.online) .. " " .. tostring(m.mapName) end
  if #party > 0 then add(T("party: ") .. table.concat(party, ", ")) end
  local friends = {}
  for _, f in ipairs(snap.onlineFriends or {}) do friends[#friends + 1] = tostring(f.name) .. " " .. tostring(f.level) .. " " .. tostring(f.zone) end
  add(T("friends online: ") .. (#friends > 0 and table.concat(friends, ", ") or T("none")))
  for _, q in ipairs(snap.quests or {}) do
    local objs = {}
    for _, o in ipairs(q.objectives or {}) do objs[#objs + 1] = tostring(o.text) end
    add(string.format("Q%s %s%s %s", tostring(q.id), q.complete and "[OK] " or "", tostring(q.title), table.concat(objs, "; ")))
  end
  -- Abilities with their highest rank, when the question is about them: without the list an
  -- assistant has to guess what a character of this level has trained.
  local asked = type(snap.question) == "string" and snap.question:lower() or ""
  for _, word in ipairs({ "abilit", "spell", "rotation", "rank", "habilidad", "hechizo", "rotaci", "rango" }) do
    if asked:find(word, 1, true) then
      local all = {}
      for _, tab in ipairs(remind.abilities(snap.spellbook)) do
        for _, entry in ipairs(tab.list) do all[#all + 1] = entry end
      end
      if #all > 0 then add(T("abilities (highest rank learned): ") .. table.concat(all, ", ")) end
      break
    end
  end
  -- Talents and perks: what is taken, and with a point to spend or for the talent question,
  -- every one that can take a point with the game's own description. A chat that cannot
  -- read the saved file has nothing else to answer from.
  local detailed = type(snap.question) == "string" and (snap.question:lower():find("talent", 1, true)
    or snap.question == T("Where should I put my next talent points for my class and the way I am playing?"))
  local function traits(label, trees)
    local taken, options, free, listed = {}, {}, 0, {}
    for _, tree in ipairs(trees or {}) do
      for _, c in ipairs(tree.currencies or {}) do free = math.max(free, tonumber(c.available) or 0) end
      for _, n in ipairs(tree.nodes or {}) do
        local rank, max = tonumber(n.rank) or 0, tonumber(n.max) or 0
        if n.name then
          local short = tostring(n.name) .. " " .. rank .. "/" .. max
          if rank > 0 then taken[#taken + 1] = short end
          if n.canBuy or (n.open and rank < max) then
            -- Perks the game has not released yet all share one placeholder text: say it once.
            local option = short .. (n.desc and (": " .. n.desc) or "")
            if not listed[option] then
              listed[option] = true
              options[#options + 1] = option
            end
          end
        end
      end
    end
    if #taken == 0 and #options == 0 then return end
    add(string.format(T("%s (%s unspent): %s"), label, free, #taken > 0 and table.concat(taken, ", ") or T("none")))
    if (detailed or free > 0) and #options > 0 then
      add(string.format(T("%s that can take a point: %s"), label, table.concat(options, "; ")))
    end
  end
  traits(T("talents"), snap.talents and snap.talents.trees)
  for _, system in ipairs(snap.traitSystems or {}) do
    -- Forever's Legacy trees (system 45) come without a name.
    traits(system.systemID == 45 and T("legacy perks") or tostring(system.name or T("perks")), system.trees)
  end
  local bag = {}
  for _, it in pairs(snap.bags or {}) do bag[#bag + 1] = tostring(it.name) .. " x" .. tostring(it.count) end
  table.sort(bag)
  add(T("bags: ") .. table.concat(bag, ", "))
  local eq = {}
  for _, it in pairs(snap.equipment or {}) do if it and it.name then eq[#eq + 1] = it.name end end
  add(T("gear: ") .. table.concat(eq, ", "))
  return table.concat(out, " || ")
end

local copyFrame
local function showCopyBox(text, what)
  if not copyFrame then
    copyFrame = CreateFrame("Frame", "TrailScoutCopyFrame", UIParent, "BackdropTemplate")
    copyFrame:SetSize(520, 88)
    copyFrame:SetPoint("TOP", UIParent, "TOP", 0, -120)
    copyFrame:SetFrameStrata("DIALOG")
    if copyFrame.SetBackdrop then
      copyFrame:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 } })
      copyFrame:SetBackdropColor(0, 0, 0, 0.9)
    end
    local label = copyFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("TOP", 0, -8)
    label:SetText("TrailScout: " .. T("Ctrl+C to copy, then paste it into your AI chat. Esc to close."))
    -- Second line: says what the text is, since the one-line box only shows a slice of it.
    local info = copyFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    info:SetPoint("TOP", 0, -24)
    copyFrame.info = info
    local box = CreateFrame("EditBox", nil, copyFrame, "InputBoxTemplate")
    box:SetSize(480, 24)
    box:SetPoint("BOTTOM", 0, 12)
    box:SetAutoFocus(true)
    box:SetMaxLetters(0)
    box:SetScript("OnEscapePressed", function() copyFrame:Hide() end)
    -- Close once the text has been copied.
    box:SetScript("OnKeyUp", function(_, key)
      if key == "C" and IsControlKeyDown() then C_Timer.After(0.1, function() copyFrame:Hide() end) end
    end)
    -- The text arrives selected, so one stray key would replace it all (and the box has no
    -- undo): anything the player types is thrown away and the text comes back, selected.
    box:SetScript("OnTextChanged", function(self, userInput)
      if userInput and copyFrame.text and self:GetText() ~= copyFrame.text then
        self:SetText(copyFrame.text)
        self:SetCursorPosition(0)
        self:HighlightText()
      end
    end)
    copyFrame.box = box
  end
  copyFrame.text = text
  copyFrame:Show()
  copyFrame.info:SetText(string.format(T(what or "Summary of your character (%d characters), already selected: just press Ctrl+C."), #text))
  copyFrame.box:SetText(text)
  copyFrame.box:SetFocus()
  -- Show the start of the summary (level, zone) instead of the tail of the gear list.
  copyFrame.box:SetCursorPosition(0)
  copyFrame.box:HighlightText()
end

-- /whereis <npc name | npc id | party member>: points a TomTom arrow at the nearest spawn of an
-- NPC from Questie's database, or follows a party member's live position. With no argument it
-- uses the current target's NPC id. "/whereis off" clears the arrow.
-- Questie (spawn data) and TomTom (arrow and live distance) must be enabled.
local YARD_IN_METERS = 0.9144

local function questieModule(name)
  if not (QuestieLoader and QuestieLoader.ImportModule) then return nil end
  return try(QuestieLoader.ImportModule, QuestieLoader, name)
end

-- Lowercase and strip esMX accents (UTF-8 two-byte letters) so "jabali" matches "Jabalí".
local ACCENTS = {
  ["á"] = "a", ["é"] = "e", ["í"] = "i", ["ó"] = "o", ["ú"] = "u", ["ü"] = "u", ["ñ"] = "n",
  ["Á"] = "a", ["É"] = "e", ["Í"] = "i", ["Ó"] = "o", ["Ú"] = "u", ["Ü"] = "u", ["Ñ"] = "n",
}
local function fold(text)
  return (text:gsub("\195[\128-\191]", ACCENTS)):lower()
end

-- Name index over Questie's NPC and object tables (objects are things in the world such as
-- chests, plants and quest items on the ground), built on first use. Names come in the
-- client locale.
local npcIndex
local function getNpcIndex()
  if npcIndex then return npcIndex end
  local db = questieModule("QuestieDB")
  if not (db and db.NPCPointers and db.QueryNPCSingle) then return nil end
  local index = {}
  for id in pairs(db.NPCPointers) do
    local name = try(db.QueryNPCSingle, id, "name")
    if type(name) == "string" then index[#index + 1] = { id = id, name = name, key = fold(name), kind = "npc" } end
  end
  if db.ObjectPointers and db.QueryObjectSingle then
    for id in pairs(db.ObjectPointers) do
      local name = try(db.QueryObjectSingle, id, "name")
      if type(name) == "string" then index[#index + 1] = { id = id, name = name, key = fold(name), kind = "object" } end
    end
  end
  if #index > 0 then npcIndex = index end
  return npcIndex
end

-- Exact name matches win; otherwise every NPC or object whose name contains the query.
-- A number is an NPC ID (objects are found by name).
local function findNpcs(query)
  local index = getNpcIndex()
  if not index then return nil end
  local id, key = tonumber(query), fold(query)
  local exact, partial = {}, {}
  for _, e in ipairs(index) do
    if id then
      if e.id == id and e.kind == "npc" then exact[#exact + 1] = e end
    elseif e.key == key then
      exact[#exact + 1] = e
    elseif e.key:find(key, 1, true) then
      partial[#partial + 1] = e
    end
  end
  return #exact > 0 and exact or partial
end

-- Nearest spawn (world yards) across the given NPCs and objects, using Questie's own
-- distance helper.
local function nearestSpawn(entries)
  local db, du = questieModule("QuestieDB"), questieModule("DistanceUtils")
  if not (db and du and du.GetNearestSpawn) then return nil end
  local best
  for i = 1, math.min(#entries, 200) do
    local e = entries[i]
    local query = e.kind == "object" and db.QueryObjectSingle or db.QueryNPCSingle
    local spawns = try(query, e.id, "spawns")
    if type(spawns) == "table" and next(spawns) then
      local spawn, zone, d = try(du.GetNearestSpawn, spawns)
      if spawn and d and (not best or d < best.dist) then
        best = { entry = e, x = spawn[1], y = spawn[2], zone = zone, dist = d }
      end
    end
  end
  return best
end

local arrowUid, followTicker
local function clearArrow()
  if followTicker then followTicker:Cancel(); followTicker = nil end
  if arrowUid and TomTom and TomTom.RemoveWaypoint then pcall(TomTom.RemoveWaypoint, TomTom, arrowUid) end
  arrowUid = nil
end

local function setArrow(mapID, x, y, title, silent)
  if arrowUid and TomTom.RemoveWaypoint then pcall(TomTom.RemoveWaypoint, TomTom, arrowUid) end
  arrowUid = try(TomTom.AddWaypoint, TomTom, mapID, x / 100, y / 100,
    { title = title, crazy = true, persistent = false, silent = silent, from = "TrailScout" })
  return arrowUid ~= nil
end

local function partyUnitByName(query)
  local key = fold(query)
  for i = 1, 4 do
    local unit = "party" .. i
    local name = UnitExists(unit) and plain(UnitName(unit))
    if type(name) == "string" and fold(name):find(key, 1, true) then return unit, name end
  end
end

-- The last place /whereis found, for "/whereis map". Declared here because following a party
-- member updates it too: declared further down, that write went to a global by mistake and
-- "/whereis map" never opened on the party member.
local lastWhere

-- Re-point the arrow at a moving party member every 2 seconds.
local function followPartyMember(unit, name)
  local last
  local function update()
    if not UnitExists(unit) or plain(UnitName(unit)) ~= name then
      say(string.format(T("%s left the party; arrow cleared."), name))
      clearArrow()
      return
    end
    local pos = unitMapPos(unit)
    if not (pos.mapID and pos.x and pos.y) then
      if last then return end  -- keep the last known point
      say(string.format(T("%s: position hidden (instance or other continent)."), name))
      clearArrow()
      return
    end
    if last and last.mapID == pos.mapID and math.abs(last.x - pos.x) < 0.3 and math.abs(last.y - pos.y) < 0.3 then return end
    setArrow(pos.mapID, pos.x, pos.y, name, last ~= nil)
    lastWhere = { mapID = pos.mapID, x = pos.x, y = pos.y, name = name }
    last = pos
  end
  update()
  if arrowUid and C_Timer and C_Timer.NewTicker then followTicker = C_Timer.NewTicker(2, session.costed("timer: /whereis arrow", update)) end
  return arrowUid ~= nil  -- false: update() already said why (hidden position, no party member)
end

-- "Show on map": the last place /whereis found, opened on the world map so a far target can
-- be judged at a glance. Reached by a clickable chat link (an "addon:" hyperlink, delivered
-- by the client through the SetItemRef event) or by "/whereis map".
local MAP_LINK = "addon:TrailScout:map"

local function showOnMap()
  if not lastWhere then
    say(T("nothing to show yet: use /whereis <name> first."))
    return
  end
  if OpenWorldMap then
    pcall(OpenWorldMap, lastWhere.mapID)
  elseif ToggleWorldMap and WorldMapFrame and not WorldMapFrame:IsShown() then
    pcall(ToggleWorldMap)
  end
  if WorldMapFrame and WorldMapFrame.SetMapID then pcall(WorldMapFrame.SetMapID, WorldMapFrame, lastWhere.mapID) end
end

local function mapLink()
  return "|cff71d5ff|H" .. MAP_LINK .. "|h[" .. T("Show on map") .. "]|h|r"
end

if EventRegistry and EventRegistry.RegisterCallback then
  -- The callback receives the owner first on some builds; look for the link in any argument.
  pcall(EventRegistry.RegisterCallback, EventRegistry, "SetItemRef", function(...)
    for i = 1, select("#", ...) do
      local value = select(i, ...)
      if type(value) == "string" and value:find(MAP_LINK, 1, true) then
        showOnMap()
        return
      end
      -- "[Copy the report]" of /scout addons load; the function is set further down.
      if type(value) == "string" and value:find("addon:TrailScout:load", 1, true) and session.copyAddonLoad then
        session.copyAddonLoad()
        return
      end
      -- "[Accept]" on a route a party member shared; the function is set further down.
      if type(value) == "string" and value:find("addon:TrailScout:accept", 1, true) and session.acceptShared then
        session.acceptShared()
        return
      end
    end
  end, "TrailScout")
end

local function targetNpcId()
  return combat.npcId("target")
end

local function where(msg)
  msg = msg and msg:match("^%s*(.-)%s*$") or ""
  if msg == "off" or msg == "clear" then
    clearArrow()
    say(T("arrow cleared."))
    return
  end
  local lower = msg:lower()
  if lower == "map" or lower == "mapa" then
    showOnMap()
    return
  end
  -- Without TomTom there is no arrow, but the place is still found and can be opened on
  -- the map.
  local hasTomTom = TomTom and TomTom.AddWaypoint
  if msg == "" then
    local id = targetNpcId()
    if not id then
      say(T("usage: /whereis <npc or object name, npc id | party member>, /whereis map, /whereis off. With no argument it uses your NPC target."))
      return
    end
    msg = tostring(id)
  end

  local unit, member = partyUnitByName(msg)
  if unit then
    if not hasTomTom then
      say(T("TomTom is not enabled; enable it to get the arrow."))
      return
    end
    clearArrow()
    if followPartyMember(unit, member) then
      say(string.format(T("following %s (party member)."), member) .. (lastWhere and lastWhere.name == member and (" " .. mapLink()) or ""))
    end
    return
  end

  local found = findNpcs(msg)
  if not found then
    say(T("Questie is not loaded yet; try again in a few seconds."))
    return
  end
  -- A quest item is not a name Questie indexes: look for it among the open quests and point at
  -- what it comes from. "/whereis quest" asks for the nearest thing to pick up of them all.
  local folded = fold(msg)
  local pickUp = folded == "quest" or folded == "mision" or folded == "item" or folded == "objeto"
  local fromItem = false
  if (pickUp or #found == 0) and remind.questItemSources then
    local sources = remind.questItemSources(not pickUp and msg or nil)
    if #sources > 0 then
      found, fromItem = sources, true
    elseif pickUp then
      say(T("no open quest has an item to pick up at a known place."))
      return
    end
  end
  if #found == 0 then
    say(string.format(T("nothing matches \"%s\" (NPCs and objects). Other players can only be tracked while in your party."), msg))
    return
  end
  local best = nearestSpawn(found)
  if not best then
    say(string.format(T("%s: no known spawn in the database."), found[1].name))
    return
  end
  local zoneDB = questieModule("ZoneDB")
  local mapID = zoneDB and try(zoneDB.GetUiMapIdByAreaId, zoneDB, best.zone)
  if not mapID then
    say(string.format(T("%s: spawn zone %s has no map."), best.entry.name, tostring(best.zone)))
    return
  end
  local info = try(C_Map.GetMapInfo, mapID)
  -- Only replace the current arrow once the new target is known.
  clearArrow()
  -- A quest item is named with what holds it: "Tablet Shard: Gri'lek the Wanderer".
  local shown = best.entry.item and (best.entry.item .. ": " .. best.entry.name) or best.entry.name
  if hasTomTom then setArrow(mapID, best.x, best.y, shown, true) end
  lastWhere = { mapID = mapID, x = best.x, y = best.y, name = shown }
  local distance
  if best.dist >= 500000 then
    distance = T("other continent")
  else
    distance = string.format("%d yd (%d m)", math.floor(best.dist + 0.5), math.floor(best.dist * YARD_IN_METERS + 0.5))
  end
  say(string.format("%s (%d) — %s %.1f, %.1f — %s %s", shown, best.entry.id,
    info and info.name or "?", best.x, best.y, distance, mapLink()))
  if not hasTomTom then say(T("TomTom is not enabled; enable it to get the arrow.")) end
  if #found > 1 and not fromItem then
    local others = {}
    for i = 1, math.min(#found, 6) do
      if found[i] ~= best.entry then others[#others + 1] = found[i].name .. " (" .. found[i].id .. ")" end
    end
    say(string.format(T("%d matches, nearest chosen. Others: %s. Use /whereis <id>."), #found, table.concat(others, ", ") .. (#found > 6 and ", ..." or "")))
  end
end

-- /scout route: walks a route. It comes from "tools/map_route.py --addon" (Route.lua, the
-- global TrailScoutRoute, read again on every /reload) or from a line pasted from an AI
-- chat (see importRoute below); the newer of the two is used. Every remaining stop becomes a
-- TomTom waypoint and the arrow points at the current one. Waypoint stops ("poi") advance on
-- arrival; quest stops wait for "/scout route next", since killing or looting takes a while.
-- The current stop is saved, so a /reload resumes the same route where it was.
local ROUTE_ARRIVE = 1.5  -- map percent around a stop that counts as being there
local NO_ROUTE_HELP = "no route loaded. Press \"Plan a route for me\" in the TrailScout window, ask your AI chat and paste the line it gives you there. The offline tools can write one too (tools/map_route.py --addon)."
local routeUids, routeIndex, routeTicker, routeArrived = {}, nil, nil, nil

local function routeData()
  local best
  local function consider(route)
    if type(route) == "table" and type(route.points) == "table" and #route.points > 0
        and (not best or tostring(route.createdAt) > tostring(best.createdAt)) then
      best = route
    end
  end
  consider(TrailScoutRoute)
  consider(history().importedRoute)
  return best
end

-- A stop tied to a quest is done without the player saying so. `point.done` lists
-- { questID, state } rules and every one must hold: "complete" (objectives finished, or the
-- quest already turned in), "gone" (turned in: no longer in the log) or "have" (accepted).
function remind.stopDone(point)
  if type(point) ~= "table" or type(point.done) ~= "table" or #point.done == 0 then return false end
  local log, count = {}, 0
  for _, q in ipairs(session.questLog()) do
    if q.id then log[q.id], count = q, count + 1 end
  end
  if count == 0 then return nil end  -- quest log not loaded yet: do not guess (nil: ask again)
  for _, rule in ipairs(point.done) do
    local q, state = log[rule[1]], rule[2]
    local met
    if state == "have" then met = q ~= nil
    elseif state == "gone" then met = q == nil
    else
      met = q == nil or (q.complete and true or false)
      -- A third value ties the stop to one objective of the quest: the place is done when
      -- that line is, though the quest is not.
      local line = not met and type(rule[3]) == "number" and type(q.objectives) == "table" and q.objectives[rule[3]]
      if line and line.done then met = true end
    end
    if not met then return false end
  end
  return true
end

local function routeRemoveWaypoint(index)
  if routeUids[index] and TomTom and TomTom.RemoveWaypoint then
    pcall(TomTom.RemoveWaypoint, TomTom, routeUids[index])
  end
  routeUids[index] = nil
end

-- Shortest Path Forever plans the real way to a place (roads, flights, zeppelins) and draws
-- it on both maps, where TomTom's arrow points straight at the stop, through walls. When it
-- is installed and the player asks for it ("/scout route path on", or the switch on the
-- Route page) the route from the current stop on is handed to it through its public API and
-- TomTom keeps only the pins. Off by default: the straight arrow with its distance is the
-- simpler thing to read.
remind.PATH_OWNER = "TrailScout"
remind.PATH_STOPS = 64  -- the most stops Shortest Path takes in one route
remind.PATH_TRIES = 30  -- seconds a refused stop is offered again (combat, addon still loading)

-- `always`: even while the hand-over is switched off (to cancel a journey started before, and
-- to know whether the addon is there at all).
function remind.pathApi(always)
  if not always and history().routePath ~= true then return nil end
  local api = type(ShortestPathForever) == "table" and ShortestPathForever.API
  return type(api) == "table" and type(api.Navigate) == "function" and api or nil
end

-- True when Shortest Path took the route from stop `index` on: with every stop left it shows
-- the time and distance of the whole way, not just of the next leg. It wants map fractions,
-- the route holds percents. A stop where the player has something to do is held (`hold`):
-- Shortest Path stays on it until the route itself moves on and hands the rest over again.
-- A version without NavigateRoute gets the current stop alone.
function remind.pathGuide(index)
  local api = remind.pathApi()
  if not api then return false end
  local points, taken = routeData().points, nil
  remind.pathRoute = nil
  if type(api.NavigateRoute) == "function" then
    local stops = {}
    for i = index, math.min(#points, index + remind.PATH_STOPS - 1) do
      local point = points[i]
      stops[#stops + 1] = { map = point.m, x = point.x / 100, y = point.y / 100, title = point.label,
        hold = point.kind ~= "poi" }
    end
    taken = try(api.NavigateRoute, remind.PATH_OWNER, stops)
    remind.pathRoute = taken == true or nil
  else
    local point = points[index]
    taken = try(api.Navigate, remind.PATH_OWNER, point.m, point.x / 100, point.y / 100, point.label)
  end
  if taken ~= true then return false end
  remind.pathGuided = true
  return true
end

-- Shortest Path counts a place it only passes through as reached from 15 yards, which on a
-- small map (a city) is before the route does: true when it has moved on by itself.
function remind.pathMovedOn()
  local api = remind.pathRoute and remind.pathApi()
  if not (api and type(api.CurrentStop) == "function") then return false end
  local at = try(api.CurrentStop, remind.PATH_OWNER)
  return type(at) == "number" and at > 1
end

function remind.pathCancel()
  local api = remind.pathGuided and remind.pathApi(true)
  if api and type(api.Cancel) == "function" then try(api.Cancel, remind.PATH_OWNER) end
  remind.pathGuided, remind.pathOwed, remind.pathRoute = nil, nil, nil
end

-- Something can show the way: TomTom's arrow or Shortest Path's journey.
function remind.canGuide()
  return (TomTom and TomTom.AddWaypoint or remind.pathApi()) and true or false
end

local function routeStop()
  if routeTicker then routeTicker:Cancel(); routeTicker = nil end
  remind.pathCancel()
  local indexes = {}
  for index in pairs(routeUids) do indexes[#indexes + 1] = index end
  for _, index in ipairs(indexes) do routeRemoveWaypoint(index) end
  routeIndex, routeArrived = nil, nil
end

local function routeAddWaypoint(index, arrow)
  local point = routeData().points[index]
  routeRemoveWaypoint(index)
  if not (TomTom and TomTom.AddWaypoint) then return end
  routeUids[index] = try(TomTom.AddWaypoint, TomTom, point.m, point.x / 100, point.y / 100,
    -- cleardistance 0: TomTom must not drop a stop on arrival and send its arrow to the
    -- nearest other one; the route decides when a stop is done.
    { title = point.label, crazy = arrow, persistent = false, silent = true, from = "TrailScout", cleardistance = 0 })
end

-- Point the arrow at stop `index`; past the last stop the route ends, or restarts on a loop.
local function routeGoTo(index)
  local route = routeData()
  -- Skip what the quest log says is done already, so a reload never sends the player back.
  while index <= #route.points and remind.stopDone(route.points[index]) do
    say(string.format(T("already done, skipped: %s"), route.points[index].label))
    routeRemoveWaypoint(index)
    index = index + 1
  end
  if index > #route.points then
    if not route.loop then
      routeStop()
      history().routeState = nil
      say(T("route finished."))
      return
    end
    index = 1
  end
  routeIndex, routeArrived = index, nil
  history().routeState = { id = route.createdAt, index = index }
  -- With Shortest Path leading, TomTom only keeps the pin: two arrows would disagree.
  local guided = remind.pathGuide(index)
  local owed = not guided and remind.pathApi() and remind.PATH_TRIES or nil
  -- Refused (it takes no stop in combat): end the journey to the stop before, or its path and
  -- arrow keep leading there while the route has moved on. TomTom's arrow fills in.
  if owed then remind.pathCancel() end
  remind.pathOwed = owed
  routeAddWaypoint(index, not guided)
  say(string.format(T("next stop: %s (%d of %d)"), route.points[index].label, index, #route.points))
  if remind.onRoute then pcall(remind.onRoute) end
end

local function routeTick()
  local route = routeData()
  if not (route and routeIndex) then return end
  local point, pos = route.points[routeIndex], unitMapPos("player")
  -- Shortest Path refused the stop (in combat, or not loaded yet): offer it again.
  if remind.pathOwed then
    if remind.pathGuide(routeIndex) then
      remind.pathOwed = nil
      routeAddWaypoint(routeIndex, false)
    elseif not (InCombatLockdown and InCombatLockdown()) then
      -- A fight can outlast any count: the tries only run out once it is over.
      remind.pathOwed = remind.pathOwed > 1 and remind.pathOwed - 1 or nil
    end
  end
  -- Every few seconds: has the quest of this stop been finished, wherever the player is?
  remind.routeChecks = (remind.routeChecks or 0) + 1
  -- Reading the whole quest log is the costly part, so only after it changed (and once for
  -- each new stop).
  local check = point.done and remind.routeChecks % 3 == 0 and (session.routeLogDirty or remind.checkedStop ~= point)
  local stopDone = false
  if check then
    stopDone = remind.stopDone(point)
    -- nil: the quest log was not loaded. Keep the check owed, so it is not lost until the
    -- next quest log event.
    if stopDone ~= nil then session.routeLogDirty, remind.checkedStop = nil, point end
  end
  if stopDone then
    routeRemoveWaypoint(routeIndex)
    routeGoTo(routeIndex)
    return
  end
  if point.kind == "poi" and remind.pathMovedOn() then
    routeRemoveWaypoint(routeIndex)
    routeGoTo(routeIndex + 1)
    return
  end
  if pos.mapID ~= point.m or not (pos.x and pos.y) then return end
  if math.abs(pos.x - point.x) > ROUTE_ARRIVE or math.abs(pos.y - point.y) > ROUTE_ARRIVE then return end
  if point.kind == "poi" then
    routeRemoveWaypoint(routeIndex)
    routeGoTo(routeIndex + 1)
  elseif routeArrived ~= routeIndex then
    routeArrived = routeIndex
    say(string.format(T("you reached %s. Type /scout route next when you are done here."), point.label))
  end
end

local function routeStart(index, quiet)
  local route = routeData()
  -- A route pasted from an AI chat is new this session: its buttons appear now.
  if remind.routeBar then pcall(remind.routeBar) end
  if not route then
    say(T(NO_ROUTE_HELP))
    return
  end
  if not remind.canGuide() then
    say(T("TomTom is not enabled; enable it to get the arrow."))
    return
  end
  routeStop()
  index = math.max(1, math.min(index or 1, #route.points))
  for i = index + 1, #route.points do routeAddWaypoint(i, false) end
  if C_Timer and C_Timer.NewTicker then routeTicker = C_Timer.NewTicker(1, session.costed("timer: route", routeTick)) end
  if not quiet then say(string.format(T("route \"%s\": %d stops."), tostring(route.title), #route.points)) end
  if not quiet then pcall(remind.planNotes, route) end
  if not quiet and remind.pathApi() then
    say(T("Shortest Path Forever shows the way to each stop. /scout route path off goes back to TomTom's straight arrow."))
  end
  routeGoTo(index)
end

-- After login: resume the route that was being walked, or announce a new route file once.
routeResume = function()
  local route = routeData()
  if not route then return end
  local h = history()
  local state = h.routeState
  if state and state.id == route.createdAt and remind.canGuide() then
    routeStart(state.index, true)
  elseif h.routeSeen ~= route.createdAt then
    h.routeSeen = route.createdAt
    -- A route just written for this player: start it, so a /reload is all it takes.
    if remind.canGuide() then
      routeStart(1)
      return
    end
    say(string.format(T("new route loaded: %s (%d stops). Type /scout route to start."), tostring(route.title), #route.points))
  end
end

-- Importing a route from an AI chat. The "Plan a route for me" question asks the assistant
-- to end its answer with one line the player pastes back:
--   TSR1; route name; q514; t514; find Apothecary Lydon; at 1424 63.8 35.6 Tarren Mill
--   q<ID>                 where the unfinished objectives of quest ID are
--   t<ID>                 where quest ID is turned in
--   find <name>           an NPC or object by name, as /whereis finds it
--   at <map> <x> <y> [label]   a place by uiMapID and map coordinates
-- Quest and name stops are placed here from Questie's database, so the assistant does not
-- have to know any coordinates. Stops that cannot be placed are reported and left out.

-- The line cut into its parts; nil when the text has no route tag. Tolerates code fences,
-- line breaks and text before the tag.
local function routeParts(text)
  local ROUTE_TAG = "TSR1"
  text = (text:gsub("[`\r]", "")):gsub("\n", ";")
  local from = text:upper():find(ROUTE_TAG, 1, true)
  if not from then return nil end
  local parts = {}
  for part in (text:sub(from + #ROUTE_TAG) .. ";"):gmatch("(.-);") do
    part = part:match("^[%s:]*(.-)[%s%.]*$")
    if part ~= "" then parts[#parts + 1] = part end
  end
  return parts
end

local function routeStopSpec(part)
  local lower = part:lower()
  local id = lower:match("^q%s*[:#]?%s*(%d+)$")
  if id then return { type = "q", id = tonumber(id) } end
  id = lower:match("^t%s*[:#]?%s*(%d+)$")
  if id then return { type = "t", id = tonumber(id) } end
  if lower:match("^find[%s:]+%S") then
    return { type = "find", name = part:sub(5):match("^[%s:]*(.-)%s*$") }
  end
  local map, x, y, label = part:match("^[Aa][Tt]%s+(%d+)[%s,]+([%d%.]+)[%s,]+([%d%.]+)%s*(.*)$")
  if map and tonumber(x) and tonumber(y) then
    return { type = "at", map = tonumber(map), x = tonumber(x), y = tonumber(y), label = label }
  end
  return nil
end

-- Questie NPC or object as an entry nearestSpawn() takes.
local function questieEntry(db, kind, id)
  local query = kind == "object" and db.QueryObjectSingle or db.QueryNPCSingle
  local name = query and try(query, id, "name")
  return { id = id, kind = kind, name = type(name) == "string" and name or (kind .. " " .. tostring(id)) }
end

-- Nearest spawn of the entries as a route point (name = what is there), or nil.
local function spawnPoint(entries)
  if not entries or #entries == 0 then return nil end
  local best = nearestSpawn(entries)
  local zoneDB = questieModule("ZoneDB")
  local mapID = best and zoneDB and try(zoneDB.GetUiMapIdByAreaId, zoneDB, best.zone)
  if not mapID then return nil end
  return { m = mapID, x = best.x, y = best.y, name = best.entry.name }
end

-- The quest's title as the log shows it, else Questie's, else its number.
local function questTitle(db, questID)
  for _, q in ipairs((TrailScoutDB or {}).quests or {}) do
    if q.id == questID and q.title then return q.title end
  end
  local name = db and db.QueryQuestSingle and try(db.QueryQuestSingle, questID, "name")
  return type(name) == "string" and name or (T("Quest") .. " " .. questID)
end

-- NPCs and objects behind the objectives of a quest that are still open, one list per
-- objective: a creature to kill, an object to use, or whatever drops or sells an item to
-- collect. An objective the log shows as finished is matched by name and left out.
local function questTargets(db, questID)
  local groups, done = {}, {}
  for _, o in ipairs(questObjectives(questID)) do
    if o.done and type(o.text) == "string" then done[#done + 1] = fold(o.text) end
  end
  local function finished(name)
    if type(name) ~= "string" or name == "" then return false end
    local key = fold(name)
    for _, text in ipairs(done) do
      if text:find(key, 1, true) then return true end
    end
    return false
  end
  local function ids(list)  -- Questie lists hold ids or { id, text } pairs
    local out, keys = {}, {}
    if type(list) ~= "table" then return out end
    for key in pairs(list) do
      if type(key) == "number" then keys[#keys + 1] = key end
    end
    table.sort(keys)  -- keep the database's order, even through holes
    for _, key in ipairs(keys) do
      local value = list[key]
      local id = type(value) == "table" and value[1] or value
      if type(id) == "number" then out[#out + 1] = id end
    end
    return out
  end
  local objectives = db.QueryQuestSingle and try(db.QueryQuestSingle, questID, "objectives")
  if type(objectives) ~= "table" then return groups end
  -- Creatures and objects are their own objective.
  for index, kind in ipairs({ "npc", "object" }) do
    for _, id in ipairs(ids(objectives[index])) do
      local entry = questieEntry(db, kind, id)
      if not finished(entry.name) then groups[#groups + 1] = { entry } end
    end
  end
  -- An item is one objective with every source it has; the stop is named after the item.
  for _, itemID in ipairs(ids(objectives[3])) do
    local name = db.QueryItemSingle and try(db.QueryItemSingle, itemID, "name")
    if not finished(name) then
      local group = { item = type(name) == "string" and name or nil }
      for field, kind in pairs({ npcDrops = "npc", objectDrops = "object", vendors = "npc" }) do
        for _, id in ipairs(ids(db.QueryItemSingle and try(db.QueryItemSingle, itemID, field))) do
          group[#group + 1] = questieEntry(db, kind, id)
        end
      end
      if #group > 0 then groups[#groups + 1] = group end
    end
  end
  return groups
end

-- "/whereis <quest item>" and "/whereis quest": what the items of the open quests come from,
-- as entries nearestSpawn() takes, each carrying the item's name. With a name, every source
-- of the items matching it; without one, only what lies in the world (a chest, a plant, a
-- stone): an object cannot be targeted, so the Scout macro has no line for it, and the
-- mobs are the macro's job.
function remind.questItemSources(name)
  local db, out, seen = questieModule("QuestieDB"), {}, {}
  if not db then return out end
  local key = name and fold(name)
  for _, q in ipairs(session.questLog()) do
    if q.id and not q.complete then
      for _, group in ipairs(questTargets(db, q.id)) do
        if group.item and (not key or fold(group.item):find(key, 1, true)) then
          for _, entry in ipairs(group) do
            local id = entry.kind .. entry.id
            if (key or entry.kind == "object") and not seen[id] then
              seen[id] = true
              entry.item = group.item
              out[#out + 1] = entry
            end
          end
        end
      end
    end
  end
  return out
end

----------------------------------------------------------------------------------------
-- "/scout macro": a macro that targets the mobs of the player's open quests.
-- An addon cannot target for the player, but it can write a macro the player presses: one
-- /tar line per quest mob near the player, then a skull mark, a ping and the attack. The
-- macro is rewritten as quests and position change, never in combat (macros are locked).
----------------------------------------------------------------------------------------

do  -- one scope: the file is close to Lua's limit of 200 top-level locals
local MACRO_NAME = "Scout"
local MACRO_LIMIT = 255   -- bytes a macro body can hold
local MACRO_RANGE = 1500  -- yards: a mob with no spawn this close is not worth a line
local MACRO_PAUSE = 10    -- seconds between two refreshes caused by quest log events

-- The mob named by a kill objective as the log words it: "0/8 Name", "Name: 0/8" or
-- "Name slain: 0/8".
local function objectiveMobName(text)
  if type(text) ~= "string" then return nil end
  local name = text:match("^%d+/%d+%s+(.+)$") or text:match("^(.-)%s*:%s*%d+/%d+$")
  if not name then return nil end
  name = name:gsub("%s+slain$", "")
  return name ~= "" and name or nil
end

-- Names of the mobs behind the open objectives of every unfinished quest, nearest first.
-- Questie places them (and knows who drops a quest item); a quest it has no data for falls
-- back to the kill objectives the log shows, listed last.
-- With `questOnly` it returns every quest mob near the player and nothing else, whatever
-- the player left out: that is what the targets window lists.
local function macroTargets(questOnly)
  local db = questieModule("QuestieDB")
  local found, seen, skip = {}, {}, {}
  local function add(name, dist)
    local key = fold(name)
    if skip[key] then return end
    if seen[key] then
      seen[key].dist = math.min(seen[key].dist, dist)
    else
      seen[key] = { name = name, dist = dist }
      found[#found + 1] = seen[key]
    end
  end
  -- The player's own targets (/scout macro add, or the targets dialog) are nearer than any
  -- quest mob as far as the macro goes: they are written last, so they win.
  local h = history()
  if not questOnly then
    for i, name in ipairs(macro.extra()) do add(name, -1000 + i) end
    -- Quest mobs the player does not want (an elite to leave for later, a mob that is
    -- everywhere). Their own targets were added first, so a name in both lists stays.
    for _, name in ipairs(type(h.macroSkip) == "table" and h.macroSkip or {}) do skip[fold(name)] = true end
  end
  for _, quest in ipairs((questOnly or not h.macroOnly) and session.questLog() or {}) do
    if quest.id and not quest.complete then
      local placed = false
      if db then
        for _, group in ipairs(questTargets(db, quest.id)) do
          for _, entry in ipairs(group) do
            if entry.kind == "npc" then
              placed = true
              local spawn = nearestSpawn({ entry })
              if spawn and spawn.dist <= MACRO_RANGE then add(entry.name, spawn.dist) end
            end
          end
        end
      end
      if not placed then
        for _, o in ipairs(quest.objectives or {}) do
          local name = o.type == "monster" and not o.done and objectiveMobName(o.text)
          if name then add(name, MACRO_RANGE) end
        end
      end
    end
  end
  table.sort(found, function(a, b)
    if a.dist ~= b.dist then return a.dist < b.dist end
    return a.name < b.name
  end)
  local names = {}
  for i, target in ipairs(found) do names[i] = target.name end
  return names
end

-- The macro text and the names that fit in it. A later /tar replaces an earlier one, so the
-- names are written farthest first and the nearest mob wins.
local function macroBody(names)
  local tail = "/cleartarget [dead]\n/tm [exists,nodead] !8\n/ping [@target,exists,nodead] Ping"
  if setting("macroAttack") then
    tail = tail .. "\n/startattack [exists,nodead]"
    local class = playerClass()
    if class == "HUNTER" or class == "WARLOCK" then tail = tail .. "\n/petattack [exists,nodead]" end
  end
  local head, used = "/cleartarget\n", {}
  local room = MACRO_LIMIT - #head - #tail
  for _, name in ipairs(names) do
    local line = "/tar " .. name .. "\n"
    if #line > room then break end
    room = room - #line
    used[#used + 1] = name
  end
  local lines = {}
  for i = #used, 1, -1 do lines[#lines + 1] = "/tar " .. used[i] .. "\n" end
  return head .. table.concat(lines) .. tail, used
end

-- Writes the macro. Returns the names in it, or nil and why it could not be written.
local function macroWrite(create)
  if not (GetMacroIndexByName and EditMacro and CreateMacro) then return nil, "api" end
  local index = try(GetMacroIndexByName, MACRO_NAME) or 0
  if index == 0 and not create then return nil, "missing" end
  if InCombatLockdown and InCombatLockdown() then return nil, "combat" end
  local body, used = macroBody(macroTargets())
  -- What the macro can land on, to tell a target of the macro from any other.
  session.macroNames = {}
  for _, name in ipairs(used) do session.macroNames[fold(name)] = true end
  -- The current target belongs to another player: "/tar Name" would pick that same mob
  -- again, being the nearest, so for one press the macro moves on to the next enemy.
  if session.macroSkip then
    local tail = body:find("/cleartarget [dead]", 1, true)
    if tail then body = "/targetenemy\n" .. body:sub(tail) end
  end
  if index == 0 then
    -- Per-character macro; the question mark icon shows the icon of what the macro does.
    index = try(CreateMacro, MACRO_NAME, "INV_MISC_QUESTIONMARK", body, true) or 0
    if index == 0 then return nil, "full" end
  elseif body ~= session.macroBody then
    try(EditMacro, index, MACRO_NAME, nil, body)
  end
  session.macroBody = body
  return used
end

-- Keeps an existing macro current; silent, and a no-op until the player made one.
function macro.refresh()
  if TrailScoutHistory and TrailScoutHistory.settings and TrailScoutHistory.settings.macroAuto == false then return end
  session.macroAt, session.macroPos = GetTime(), macro.where()
  local _, why = macroWrite(false)
  -- Macros are locked in a fight: what changed is still owed, and the next tick writes it.
  session.macroDirty = why == "combat" or nil
end

-- Where the player is, in steps of 2% of the map: the nearest mobs only change with it.
function macro.where()
  local pos = unitMapPos("player")
  if not (pos.mapID and pos.x and pos.y) then return nil end
  return pos.mapID * 10000 + math.floor(pos.x / 2) * 100 + math.floor(pos.y / 2)
end

-- The periodic refresh: looking every quest mob up costs close to a megabyte of garbage, so
-- it only runs when the quest log changed or the player moved.
function macro.refreshIfNeeded()
  if session.macroDirty or macro.where() ~= session.macroPos then macro.refresh() end
end

-- Quest log events come in bursts, and the client sends them all the time (every loot, every
-- kill): one refresh a moment after the first one, and never two within MACRO_PAUSE seconds.
function macro.refreshSoon()
  session.macroDirty = true
  if session.macroQueued or not C_Timer then return end
  session.macroQueued = true
  local wait = MACRO_PAUSE - (GetTime() - (session.macroAt or -MACRO_PAUSE))
  C_Timer.After(math.max(2, wait), function()
    session.macroQueued = nil
    local before = session.kb()
    if session.macroDirty then pcall(macro.refresh) end
    session.spend("macro after a quest log event", before)
  end)
end

function macro.questMobs() return macroTargets(true) end

-- Targets the player chose by hand, kept across sessions. Any mob can go in: a rare, an
-- elite to wait for, the thing a quest database does not know about.
macro.MAX_EXTRA = 8

function macro.extra()
  local h = history()
  if type(h.macroTargets) ~= "table" then h.macroTargets = {} end
  return h.macroTargets
end

-- Replaces the list from text ("Name one, Name two"): trimmed, no repeats, MAX_EXTRA at most.
function macro.setExtra(text)
  local list, seen = {}, {}
  for name in tostring(text or ""):gmatch("[^,;\n]+") do
    name = name:match("^%s*(.-)%s*$")
    if name ~= "" and not seen[fold(name)] and #list < macro.MAX_EXTRA then
      seen[fold(name)] = true
      list[#list + 1] = name
    end
  end
  history().macroTargets = list
  return list
end

-- The name of the current target when it can go in the macro (not a player), else nil.
function macro.targetName()
  if isTrue(try(UnitIsPlayer, "target")) then return nil end
  local name = plain(UnitName("target"))
  return type(name) == "string" and name ~= "" and name or nil
end

-- Adds a name to comma-separated text unless it is already there. Returns the new text.
function macro.appendName(text, name)
  text = tostring(text or "")
  for existing in text:gmatch("[^,;\n]+") do
    if fold(existing:match("^%s*(.-)%s*$")) == fold(name) then return text end
  end
  return (text:match("%S") and (text:gsub("[%s,;]+$", "") .. ", ") or "") .. name
end

-- Quest mobs left out of the macro (names), kept across sessions.
function macro.skipList()
  local h = history()
  if type(h.macroSkip) ~= "table" then h.macroSkip = {} end
  return h.macroSkip
end

-- The targets window. Top: the player's own targets, typed or taken from the current
-- target. Below: every quest mob near the player with a tick; unticking one leaves it out
-- of the macro without touching the quest. Save writes the macro.
macro.ROWS = 8

-- `opener` is the window it was opened from (the TrailScout window, from its Tools page):
-- that one steps aside while this is up and comes back when it closes, so the two never
-- sit on top of each other.
-- `onResult(text)` gets what saving answered, for a window that shows results.
function macro.dialog(opener, onResult)
  local f = macro.frame
  if not f then
    f = CreateFrame("Frame", "TrailScoutMacroFrame", UIParent, "BackdropTemplate")
    f:SetSize(470, 300)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 80)
    -- Above the TrailScout window and anything else at DIALOG level, and it takes its own
    -- clicks: opened beside another window, the buttons of that one showed through it.
    f:SetFrameStrata("FULLSCREEN_DIALOG")
    f:SetToplevel(true)
    f:EnableMouse(true)
    function f.close()
      f:Hide()
      local back = f.returnTo
      f.returnTo = nil
      if back then back:Show() end
    end
    if f.SetBackdrop then
      f:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 } })
      f:SetBackdropColor(0, 0, 0, 1)
    end
    local function text(font, x, y, value, width)
      local t = f:CreateFontString(nil, "OVERLAY", font)
      t:SetPoint("TOPLEFT", x, y)
      if width then
        t:SetWidth(width)
        t:SetJustifyH("LEFT")
      end
      t:SetText(value)
      return t
    end
    local function button(label, width, onClick)
      local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
      b:SetSize(width, 24)
      b:SetText(label)
      b:SetScript("OnClick", onClick)
      return b
    end
    local function check(label)
      local c = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
      c:SetSize(24, 24)
      c.label = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
      c.label:SetPoint("LEFT", c, "RIGHT", 4, 0)
      c.label:SetText(label or "")
      return c
    end

    text("GameFontNormalLarge", 14, -12, T("Scout macro targets"))
    text("GameFontNormal", 14, -40, T("1. Your own targets"))
    text("GameFontHighlightSmall", 14, -58, T("Type names separated by commas, or target a mob now: its name is added by itself."), 442)
    local box = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    box:SetSize(290, 24)
    box:SetPoint("TOPLEFT", 18, -76)
    box:SetAutoFocus(false)
    box:SetMaxLetters(0)
    box:SetScript("OnEscapePressed", function() f.close() end)
    f.box = box
    f.addTarget = button(T("Add my target"), 140, function()
      local name = macro.targetName()
      if name then
        box:SetText(macro.appendName(box:GetText(), name))
      else
        say(T("Target a mob first (players cannot go in the macro)."))
      end
    end)
    f.addTarget:SetPoint("LEFT", box, "RIGHT", 8, 0)

    text("GameFontNormal", 14, -112, T("2. Quest mobs near you"))
    text("GameFontHighlightSmall", 14, -130, T("Untick the ones you do not want in the macro. The quest stays in your log."), 442)
    f.none = text("GameFontDisableSmall", 18, -152, T("No quest mobs near you right now."))
    f.rows = {}
    for i = 1, macro.ROWS do
      local row = check()
      -- Two columns of four, so eight mobs do not make the window tall.
      row:SetPoint("TOPLEFT", 14 + ((i - 1) % 2) * 226, -148 - math.floor((i - 1) / 2) * 24)
      f.rows[i] = row
    end
    f.onlyMine = check(T("Only my own targets: leave every quest mob out"))
    f.onlyMine:SetScript("OnClick", function() f.dim() end)

    -- With "only my own targets" on, the quest mobs are shown faded: they are not used.
    function f.dim()
      local off = f.onlyMine:GetChecked()
      for _, row in ipairs(f.rows) do
        row:SetAlpha(off and 0.4 or 1)
        row.label:SetAlpha(off and 0.4 or 1)
      end
    end

    local function save()
      local h = history()
      local shown, skip = {}, {}
      for _, row in ipairs(f.rows) do
        if row.name then
          shown[fold(row.name)] = true
          if not row:GetChecked() then skip[#skip + 1] = row.name end
        end
      end
      -- A mob left out earlier that is not near right now stays left out.
      for _, name in ipairs(macro.skipList()) do
        if not shown[fold(name)] then skip[#skip + 1] = name end
      end
      h.macroSkip = skip
      h.macroOnly = f.onlyMine:GetChecked() and true or nil
      macro.setExtra(box:GetText())
      local report = f.onResult
      f.close()
      session.capture = {}
      pcall(macro.command, "")
      local said = session.capture
      session.capture = nil
      if report then pcall(report, table.concat(said, "\n\n")) end
    end
    f.save = button(T("Save"), 110, save)
    f.save:SetPoint("BOTTOMRIGHT", -128, 12)
    f.cancel = button(T("Cancel"), 110, function() f.close() end)
    f.cancel:SetPoint("BOTTOMRIGHT", -12, 12)
    box:SetScript("OnEnterPressed", save)
    macro.frame = f
  end

  -- Fill it from what is saved and what is near the player right now.
  local skip = {}
  for _, name in ipairs(macro.skipList()) do skip[fold(name)] = true end
  local mobs = macro.questMobs()
  local used = 0
  for i, row in ipairs(f.rows) do
    local name = mobs[i]
    row.name = name
    row:SetShown(name ~= nil)
    row.label:SetShown(name ~= nil)
    if name then
      used = i
      row.label:SetText(name)
      row:SetChecked(not skip[fold(name)])
    end
  end
  f.none:SetShown(used == 0)
  local listEnd = 148 + math.max(1, math.ceil(used / 2)) * 24
  f.onlyMine:SetPoint("TOPLEFT", 14, -(listEnd + 8))
  f.onlyMine:SetChecked(history().macroOnly and true or false)
  f:SetHeight(listEnd + 8 + 24 + 50)
  f.dim()
  f.box:SetText(table.concat(macro.extra(), ", "))
  f.box:SetCursorPosition(0)
  if opener and opener ~= f and opener:IsShown() then
    f.returnTo = opener
    opener:Hide()
  end
  f.onResult = onResult
  f:Show()
end

-- While the dialog is open, a new target goes into its box.
function macro.onTarget()
  pcall(macro.checkTaken)
  -- The server can report the tap a moment after the target changes.
  if C_Timer and C_Timer.After then C_Timer.After(1, function() pcall(macro.checkTaken) end) end
  local f = macro.frame
  if not (f and f:IsShown()) then return end
  local name = macro.targetName()
  if name then f.box:SetText(macro.appendName(f.box:GetText(), name)) end
end

-- True when the target is alive and tapped by someone outside the player's group: no loot
-- and no quest credit from it.
function macro.targetTaken()
  if not UnitExists("target") or isTrue(try(UnitIsDead, "target")) then return false end
  if type(UnitIsTapDenied) == "function" then return isTrue(try(UnitIsTapDenied, "target")) end
  -- Older clients: tapped, and not by the player (or their group).
  return isTrue(try(UnitIsTapped, "target")) and not isTrue(try(UnitIsTappedByPlayer, "target"))
end

-- An addon cannot pick a target, and a macro cannot ask whether a mob is taken. What can be
-- done when the macro lands on a taken mob: say so, take the skull off it, and rewrite the
-- macro so the next press moves on to the next enemy. Once the target is free (or gone) the
-- macro goes back to normal; in a fight that waits for its end, as every rewrite does.
function macro.checkTaken()
  if TrailScoutHistory and TrailScoutHistory.settings and TrailScoutHistory.settings.macroAuto == false then return end
  local name = plain(UnitName("target"))
  local ours = type(name) == "string" and session.macroNames and session.macroNames[fold(name)]
  local taken = (ours or session.macroSkip) and macro.targetTaken()
  if taken then
    local guid = plain(try(UnitGUID, "target")) or name
    if session.macroTakenSeen ~= guid then
      session.macroTakenSeen = guid
      say(string.format(T("%s is already taken by another player: press the Scout macro again for the next enemy."), tostring(name)))
      -- The skull the macro just put on it would send the group after a mob that pays nothing.
      if try(GetRaidTargetIndex, "target") == 8 then try(SetRaidTarget, "target", 0) end
    end
    if not session.macroSkip then
      session.macroSkip = true
      macroWrite(false)
    end
  elseif session.macroSkip then
    session.macroSkip, session.macroTakenSeen = nil, nil
    local _, why = macroWrite(false)
    if why == "combat" then session.macroDirty = true end  -- written after the fight
  end
end

function macro.command(arg)
  -- The first word is the order; the rest keeps its capitals (mob names).
  local word, rest = tostring(arg or ""):match("^(%S*)%s*(.-)%s*$")
  word = word:lower()
  if word == "targets" or word == "edit" or word == "objetivos" then
    macro.dialog()
    return
  end
  if word == "add" or word == "agregar" then
    local name = rest ~= "" and rest or macro.targetName()
    if not name then
      say(T("Target a mob first (players cannot go in the macro)."))
      return
    end
    local list = macro.setExtra(macro.appendName(table.concat(macro.extra(), ", "), name))
    say(string.format(T("Scout macro, your targets: %s."), table.concat(list, ", ")))
    arg = ""
  elseif word == "remove" or word == "quitar" then
    local keep = {}
    for _, name in ipairs(macro.extra()) do
      if fold(name) ~= fold(rest) then keep[#keep + 1] = name end
    end
    macro.setExtra(table.concat(keep, ", "))
    say(string.format(T("Scout macro, your targets: %s."), #keep > 0 and table.concat(keep, ", ") or T("none")))
    arg = ""
  elseif word == "clear" or word == "limpiar" then
    macro.setExtra("")
    say(string.format(T("Scout macro, your targets: %s."), T("none")))
    arg = ""
  elseif word == "skip" or word == "saltar" or word == "unskip" or word == "incluir" then
    local name = rest ~= "" and rest or macro.targetName()
    if not name then
      say(T("Target a mob first (players cannot go in the macro)."))
      return
    end
    local keep = {}
    for _, other in ipairs(macro.skipList()) do
      if fold(other) ~= fold(name) then keep[#keep + 1] = other end
    end
    if word == "skip" or word == "saltar" then keep[#keep + 1] = name end
    history().macroSkip = keep
    say(string.format(T("Scout macro, quest mobs left out: %s."), #keep > 0 and table.concat(keep, ", ") or T("none")))
    arg = ""
  elseif word == "only" or word == "solo" then
    local on = rest:lower() ~= "off"
    history().macroOnly = on and true or nil
    say(on and T("Scout macro: only your own targets, no quest mobs. /scout macro only off brings them back.")
      or T("Scout macro: your own targets and your quest mobs."))
    arg = ""
  else
    arg = word
  end
  if arg == "off" then
    setSetting("macroAuto", false)
    say(T("The Scout macro is no longer updated. /scout macro turns it back on."))
    return
  end
  if arg == "attack" or arg == "noattack" then
    setSetting("macroAttack", arg == "attack")
    session.macroBody = nil
  elseif arg ~= "" then
    say(T("/scout macro [attack|noattack|off]: writes a macro named Scout that targets the mobs of your quests. /scout macro add <name> (or your target), remove <name>, clear: your own targets. skip <name>, unskip <name>: leave a quest mob out. only [off]: only your own targets. targets: a window for all of it."))
    return
  end
  setSetting("macroAuto", true)
  local used, why = macroWrite(true)
  if not used then
    if why == "combat" then
      say(T("Macros cannot be changed in combat; try again after the fight."))
    elseif why == "full" then
      say(T("No free macro slot: delete a character macro and try again."))
    else
      say(T("This client does not let addons write macros."))
    end
    return
  end
  if #used == 0 then
    say(T("No quest mobs near you right now. The Scout macro fills in by itself when there are."))
  else
    say(string.format(T("Scout macro: %s."), table.concat(used, ", ")))
  end
  say(T("Drag the Scout macro from /macro to an action bar. It targets the nearest quest mob, marks it with a skull, pings it and attacks; it updates by itself outside combat."))
end
end

-- A quest's open objectives as route points. Objectives close to each other (the same camp
-- or field) share a stop, so a quest gets one stop per place it sends the player to.
local function questPoints(db, questID)
  local QUEST_CLUSTER = 6  -- map percent
  local points = {}
  for _, group in ipairs(questTargets(db, questID)) do
    local point = spawnPoint(group)
    if point then
      local what = group.item or point.name
      local near
      for _, other in ipairs(points) do
        if other.m == point.m and math.abs(other.x - point.x) <= QUEST_CLUSTER
            and math.abs(other.y - point.y) <= QUEST_CLUSTER then
          near = other
          break
        end
      end
      if near then
        near.names[#near.names + 1] = what
      else
        point.names = { what }
        points[#points + 1] = point
      end
    end
  end
  return points
end

-- Turns one stop of the line into its route points (a quest can have several places), or
-- nil and the reason.
local function resolveStop(spec, db)
  if spec.type == "at" then
    local label = spec.label ~= "" and spec.label or string.format("%.1f, %.1f", spec.x, spec.y)
    return { { m = spec.map, x = spec.x, y = spec.y, label = label, kind = "poi" } }
  end
  if not db then return nil, T("Questie is needed") end
  local point
  if spec.type == "find" then
    local found = findNpcs(spec.name)
    if not found or #found == 0 then return nil, T("name not found") end
    point = spawnPoint(found)
    if not point then return nil, T("no known place") end
    point.label, point.kind = point.name, "poi"
  elseif spec.type == "q" then
    local points = questPoints(db, spec.id)
    if #points > 0 then
      local title = questTitle(db, spec.id)
      for _, p in ipairs(points) do
        local names = p.names
        -- Name the first two things to do there, count the rest.
        p.label = title .. ": " .. names[1] .. (names[2] and (" + " .. names[2]) or "")
          .. (#names > 2 and string.format(" (+%d)", #names - 2) or "")
        p.kind, p.name, p.names = "quest", nil, nil
      end
      return points
    end
    if not point then
      -- "Go to this place" quests have no NPC or object, only a spot: { text, { [zone] = { { x, y } } } }.
      local trigger = db.QueryQuestSingle and try(db.QueryQuestSingle, spec.id, "triggerEnd")
      local zoneDB = questieModule("ZoneDB")
      for zone, spots in pairs(type(trigger) == "table" and type(trigger[2]) == "table" and trigger[2] or {}) do
        local mapID = zoneDB and try(zoneDB.GetUiMapIdByAreaId, zoneDB, zone)
        local spot = type(spots) == "table" and spots[1]
        if mapID and type(spot) == "table" and tonumber(spot[1]) and tonumber(spot[2]) then
          point = { m = mapID, x = spot[1], y = spot[2], name = type(trigger[1]) == "string" and trigger[1] or T("go there") }
          break
        end
      end
    end
    if not point then return nil, T("no place known for this quest") end
    point.label, point.kind = questTitle(db, spec.id) .. ": " .. point.name, "quest"
  else
    local enders = db.QueryQuestSingle and try(db.QueryQuestSingle, spec.id, "finishedBy")
    local entries = {}
    if type(enders) == "table" then
      for _, id in pairs(type(enders[1]) == "table" and enders[1] or {}) do entries[#entries + 1] = questieEntry(db, "npc", id) end
      for _, id in pairs(type(enders[2]) == "table" and enders[2] or {}) do entries[#entries + 1] = questieEntry(db, "object", id) end
    end
    local title = T("Turn in") .. " " .. questTitle(db, spec.id)
    point = spawnPoint(entries)
    if point then
      point.label = title .. ": " .. point.name
    else
      -- Quests the database does not know: fall back to where the player accepted it.
      local giver = (history().questGivers or {})[spec.id]
      if not (giver and giver.mapID and giver.x and giver.y) then return nil, T("no place known for this quest") end
      point = { m = giver.mapID, x = giver.x, y = giver.y,
                label = title .. " " .. T("(where you accepted it; the turn-in may be elsewhere)") }
    end
    point.kind = "turnin"
  end
  point.name = nil
  return { point }
end

-- Reads a pasted route line, saves the route and starts it. Returns true when it loaded.
local function importRoute(text)
  local parts = routeParts(text or "")
  if not parts then
    say(T("that is not a route line: it has to start with TSR1. Get one with the \"Plan a route for me\" question."))
    return false
  end
  local db = questieModule("QuestieDB")
  local points, problems, title = {}, {}, nil
  for i, part in ipairs(parts) do
    local spec = routeStopSpec(part)
    if spec then
      local found, reason = resolveStop(spec, db)
      if found then
        for _, point in ipairs(found) do points[#points + 1] = point end
      else
        problems[#problems + 1] = part .. " (" .. reason .. ")"
      end
    elseif i == 1 then
      title = part
    else
      problems[#problems + 1] = part .. " (" .. T("not understood") .. ")"
    end
  end
  if #points == 0 then
    say(T("no stop of that route could be placed on the map."))
  else
    -- Stops in a row at the same place (several turn-ins at one town) become one stop.
    local merged = {}
    for _, point in ipairs(points) do
      local last = merged[#merged]
      if last and last.m == point.m and math.abs(last.x - point.x) <= ROUTE_ARRIVE
          and math.abs(last.y - point.y) <= ROUTE_ARRIVE then
        last.more = (last.more or 0) + 1
        if last.kind == "poi" then last.kind = point.kind end  -- wait there if any of them is work
      else
        merged[#merged + 1] = point
      end
    end
    points = merged
    for i, point in ipairs(points) do
      point.label = i .. ". " .. point.label .. (point.more and string.format(" (+%d)", point.more) or "")
      point.more = nil
    end
    local route = { title = title or T("Route from the AI"), createdAt = date("%Y-%m-%d %H:%M:%S"),
                    loop = false, imported = true, points = points }
    local h = history()
    h.importedRoute, h.routeSeen = route, route.createdAt
    say(string.format(T("route imported: %s (%d stops)."), route.title, #points))
  end
  if #problems > 0 then
    say(string.format(T("%d stops left out: %s"), #problems, table.concat(problems, "; ")))
  end
  if #points == 0 then return false end
  routeStart(1, true)
  return true
end

local function routeCommand(arg)
  if arg == "clear" or arg == "off" or arg == "stop" then
    routeStop()
    history().routeState = nil
    say(T("route cleared."))
  elseif arg:find("^path") or arg:find("^camino") then
    -- "/scout route path [on|off]": who shows the way, Shortest Path or TomTom's arrow.
    local off = arg:find("off") ~= nil
    if off then remind.pathCancel() end
    history().routePath = not off
    if off then
      say(T("route: TomTom's arrow shows the way again."))
    elseif remind.pathApi() then
      say(T("route: Shortest Path Forever shows the way to each stop."))
    else
      say(T("route: Shortest Path Forever is not installed; TomTom's arrow shows the way."))
    end
    if routeIndex then routeGoTo(routeIndex) end
  elseif arg == "list" or arg == "lista" or arg:find("^map") or arg:find("^mapa") then
    local route = routeData()
    if not route then
      say(T(NO_ROUTE_HELP))
      return
    end
    local function zoneOf(point)
      local info = C_Map and try(C_Map.GetMapInfo, point.m)
      return info and plainText(info.name) or ("map " .. tostring(point.m))
    end
    local current = routeIndex or (history().routeState and history().routeState.id == route.createdAt and history().routeState.index) or 1
    if arg == "list" or arg == "lista" then
      say(string.format(T("route \"%s\": %d stops."), tostring(route.title), #route.points))
      for i, point in ipairs(route.points) do
        say(string.format(T("%s %s (%s %.1f, %.1f)"), i == current and ">>" or "  ", tostring(point.label), zoneOf(point), point.x, point.y))
      end
      pcall(remind.planNotes, route)
      return
    end
    -- "/scout route map [n]": the world map on that stop's zone, whichever stop it is.
    local wanted = arg:match("%d+")
    local point = route.points[tonumber(wanted) or current]
    if not point then
      say(string.format(T("there is no stop %s: the route has %d."), tostring(wanted), #route.points))
      return
    end
    if OpenWorldMap then
      pcall(OpenWorldMap, point.m)
    elseif ToggleWorldMap and WorldMapFrame and not WorldMapFrame:IsShown() then
      pcall(ToggleWorldMap)
    end
    if WorldMapFrame and WorldMapFrame.SetMapID then pcall(WorldMapFrame.SetMapID, WorldMapFrame, point.m) end
    -- A stop already passed has no pin left: put one back so it shows on the map.
    local index = tonumber(wanted) or current
    if not routeUids[index] and TomTom and TomTom.AddWaypoint then routeAddWaypoint(index, false) end
    say(string.format(T("world map opened on %s (%s %.1f, %.1f)."), tostring(point.label), zoneOf(point), point.x, point.y))
  elseif arg == "next" and routeIndex then
    routeRemoveWaypoint(routeIndex)
    routeGoTo(routeIndex + 1)
  elseif tonumber(arg) then
    routeStart(tonumber(arg))
  else
    -- Plain "/scout route" starts the route, or carries on from the saved stop.
    local route, state = routeData(), history().routeState
    routeStart(route and state and state.id == route.createdAt and state.index or 1)
  end
end

----------------------------------------------------------------------------------------
-- "/scout share": the loaded route goes to the group.
-- Party members with TrailScout receive every stop as an addon message and take it with
-- "/scout share accept"; everyone else reads the current stop in party chat. Addon messages
-- do not travel inside dungeons and raids on this client: share before going in.
----------------------------------------------------------------------------------------

share.PREFIX = "TrailScout"
share.LABEL_BYTES = 150  -- a message holds 255 bytes: this leaves room for the other fields

function share.register()
  if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
    try(C_ChatInfo.RegisterAddonMessagePrefix, share.PREFIX)
  end
end

-- Cuts text to a byte limit without splitting a UTF-8 letter, and drops the field separator.
function share.clip(text, limit)
  text = tostring(text or ""):gsub("[\t\r\n]", " ")
  if #text <= limit then return text end
  local cut = limit
  while cut > 0 and text:byte(cut + 1) and text:byte(cut + 1) >= 128 and text:byte(cut + 1) < 192 do cut = cut - 1 end
  return text:sub(1, cut)
end

function share.channel()
  if not (IsInGroup and IsInGroup()) then return nil end
  return IsInRaid and IsInRaid() and "RAID" or "PARTY"
end

-- The stop the player is on (or the first one) as a line anyone can read in chat.
function share.stopLine(route)
  local index = math.max(1, math.min(routeIndex or 1, #route.points))
  local point = route.points[index]
  local info = C_Map and try(C_Map.GetMapInfo, point.m)
  local zone = info and plainText(info.name) or ("map " .. tostring(point.m))
  return share.clip(string.format(T("TrailScout route \"%s\", stop %d of %d: %s %.1f, %.1f: %s"),
    tostring(route.title), index, #route.points, zone, point.x, point.y, point.label), 250)
end

function share.send(quiet)
  local route = routeData()
  if not route then
    say(T(NO_ROUTE_HELP))
    return
  end
  local channel = share.channel()
  if not channel then
    say(T("you are not in a group: there is nobody to share the route with."))
    return
  end
  local messages = { table.concat({ "R1", tostring(route.createdAt), #route.points, share.clip(route.title, 120) }, "\t") }
  for index, point in ipairs(route.points) do
    messages[#messages + 1] = table.concat({ "R2", tostring(route.createdAt), index, point.m,
      string.format("%.1f", point.x), string.format("%.1f", point.y), point.kind or "poi",
      share.clip(point.label, share.LABEL_BYTES) }, "\t")
  end
  local send = C_ChatInfo and C_ChatInfo.SendAddonMessage
  if send then
    -- Spaced out: the client drops addon messages sent in a burst.
    for i, message in ipairs(messages) do
      if C_Timer and i > 1 then
        C_Timer.After((i - 1) * 0.2, function() try(send, share.PREFIX, message, channel) end)
      else
        try(send, share.PREFIX, message, channel)
      end
    end
  end
  if not quiet and SendChatMessage then try(SendChatMessage, share.stopLine(route), channel) end
  say(string.format(T("route sent to your group (%d stops). Members with TrailScout take it with /scout share accept."), #route.points))
end

-- A message from the group: the route arrives one stop at a time and is offered when whole.
function share.onMessage(text, channel, sender)
  if channel ~= "PARTY" and channel ~= "RAID" then return end
  text, sender = plainText(text), plainText(sender)
  if not (text and sender) then return end
  local who = sender:match("^[^-]+") or sender
  if who == UnitName("player") then return end
  local fields = {}
  for field in (text .. "\t"):gmatch("(.-)\t") do fields[#fields + 1] = field end
  session.shareIn = session.shareIn or {}
  if fields[1] == "R1" and tonumber(fields[3]) then
    session.shareIn[who] = { id = fields[2], count = tonumber(fields[3]), title = fields[4] or "", points = {}, got = 0 }
  elseif fields[1] == "Q1" then
    -- A ready check: answer with our own line, to the group channel, unseen in chat.
    local send = C_ChatInfo and C_ChatInfo.SendAddonMessage
    if send then try(send, share.PREFIX, "Q2\t" .. share.readyLine(), channel) end
  elseif fields[1] == "Q2" and fields[2] then
    say(fields[2])
  elseif fields[1] == "P1" then
    share.onPrereqAsk(fields, who, channel)
  elseif fields[1] == "P2" and fields[3] and fields[2] == UnitName("player") then
    say(fields[3])
  elseif fields[1] == "R2" then
    local incoming = session.shareIn[who]
    local index, m, x, y = tonumber(fields[3]), tonumber(fields[4]), tonumber(fields[5]), tonumber(fields[6])
    if not (incoming and incoming.id == fields[2] and index and m and x and y) then return end
    if index < 1 or index > incoming.count or incoming.points[index] then return end
    incoming.points[index] = { m = m, x = x, y = y, kind = (fields[7] or ""):match("^%a+$") or "poi",
                               label = fields[8] or tostring(index) }
    incoming.got = incoming.got + 1
    if incoming.got == incoming.count then
      session.shareIn[who] = nil
      session.sharedRoute = { title = incoming.title, points = incoming.points, from = who }
      say(string.format(T("%s shared a route: %s (%d stops). Type /scout share accept to follow it."), who, incoming.title, incoming.count)
          .. " |cff71d5ff|Haddon:TrailScout:accept|h[" .. T("Accept") .. "]|h|r")
    end
  end
end

function share.accept()
  local shared = session.sharedRoute
  if not shared then
    say(T("nobody has shared a route with you in this session."))
    return
  end
  session.sharedRoute = nil
  local route = { title = shared.title, createdAt = date("%Y-%m-%d %H:%M:%S"), loop = false, imported = true,
                  sharedBy = shared.from, points = shared.points }
  local h = history()
  h.importedRoute, h.routeSeen = route, route.createdAt
  say(string.format(T("route from %s loaded: %s (%d stops)."), shared.from, route.title, #route.points))
  routeStart(1, true)
end

session.acceptShared = function() pcall(share.accept) end

function share.command(arg)
  if arg == "accept" or arg == "aceptar" then
    share.accept()
  elseif arg == "quiet" or arg == "" then
    share.send(arg == "quiet")
  else
    say(T("/scout share: send the loaded route to your group. /scout share quiet skips the party chat line; /scout share accept takes a route someone sent you."))
  end
end

-- Quest sharing blocked by a missing prerequisite. The game only tells the sharer
-- "<name> has not completed all of the prerequisite quests", so the sharer's addon sends the
-- quest to the group ("P1"); the member it was meant for works out, from their own completed
-- quests and Questie's chains, which earlier quests they still need and where the first ones
-- start, prints it, and answers the sharer with one line ("P2").
share.PUSH_WINDOW = 15  -- seconds a push stays the quest behind the next failure message

-- The last pushes and the system lines right after them, kept in TrailScoutHistory.shareLog so a
-- share that showed nothing can be looked at after a /reload.
function share.log(entry)
  local h = history()
  h.shareLog = h.shareLog or {}
  entry.at = date("%Y-%m-%d %H:%M:%S")
  h.shareLog[#h.shareLog + 1] = entry
  while #h.shareLog > 12 do table.remove(h.shareLog, 1) end
end

-- The quest being shared. Clients differ: C_QuestLog.GetSelectedQuest can be missing or give
-- 0, and the log index can come as the argument or from the selection, so every way is tried.
function share.onPush(index)
  local function positive(v) v = tonumber(plain(v)); return v and v > 0 and v or nil end
  local id = C_QuestLog and C_QuestLog.GetSelectedQuest and positive(try(C_QuestLog.GetSelectedQuest))
  local logIndex = positive(index) or (GetQuestLogSelection and positive(try(GetQuestLogSelection)))
  if not id and logIndex and C_QuestLog and C_QuestLog.GetInfo then
    local info = try(C_QuestLog.GetInfo, logIndex)
    id = type(info) == "table" and positive(info.questID) or nil
  end
  if not id and logIndex and GetQuestLogTitle then id = positive(select(8, try(GetQuestLogTitle, logIndex))) end
  share.log({ push = id or false, index = logIndex or false })
  if id then session.pushed = { id = id, at = GetTime() } end
end

if hooksecurefunc and QuestLogPushQuest then pcall(hooksecurefunc, "QuestLogPushQuest", share.onPush) end

-- Lua patterns for the failure message: the client's own strings first, then the English and
-- Spanish texts in case this build names its string differently.
share.PREREQ_STRINGS = { "ERR_QUEST_PUSH_PREREQUISITE_TO_RECIPIENT_S", "ERR_QUEST_PUSH_PREREQUISITE_S" }
function share.prereqPatterns()
  local out = {}
  for _, key in ipairs(share.PREREQ_STRINGS) do
    local text = _G[key]
    if type(text) == "string" and text:find("%s", 1, true) then
      local pattern = text:gsub("[%%%^%$%(%)%.%[%]%*%+%-%?]", "%%%0"):gsub("%%%%s", "(.+)", 1)
      out[#out + 1] = "^" .. pattern
    end
  end
  out[#out + 1] = "^(.-) has not completed all"
  out[#out + 1] = "^(.-) todav\195\173a no ha completado todas las misiones requeridas"
  return out
end

-- Which earlier quests of a chain this character still needs. Returns the quests to start
-- with (missing ones whose own prerequisites are done or in the log), in chain order, and how
-- many quests are missing in all. "done" maps quest IDs to true; nil reads this character's
-- completed quests and quest log.
function share.missingPrereqs(questID, done)
  local db = questieModule("QuestieDB")
  if not (db and db.QueryQuestSingle) then return nil end
  local inLog = {}
  if not done then
    done = {}
    for _, id in ipairs(getCompletedQuests()) do done[id] = true end
    for _, q in ipairs(session.questLog()) do if q.id then inLog[q.id] = true end end
  end
  local player = questieModule("QuestiePlayer")
  local function forUs(id)  -- the Horde or Alliance copy of a quest, whichever fits this character
    local races = try(db.QueryQuestSingle, id, "requiredRaces")
    if not (races and races ~= 0 and player and player.HasRequiredRace) then return true end
    return try(player.HasRequiredRace, races) ~= false
  end
  local starts, seen, missing = {}, {}, 0
  local function visit(id, depth)
    if seen[id] or depth > 25 then return end
    seen[id] = true
    if done[id] then return end
    missing = missing + 1
    if inLog[id] and depth > 0 then
      starts[#starts + 1] = { id = id, inLog = true }
      return
    end
    local before = #starts
    local group = try(db.QueryQuestSingle, id, "preQuestGroup")
    for _, pre in ipairs(type(group) == "table" and group or {}) do visit(pre, depth + 1) end
    -- Any one of preQuestSingle is enough: follow one that fits the character, unless one is done.
    local single = try(db.QueryQuestSingle, id, "preQuestSingle")
    if type(single) == "table" and #single > 0 then
      local met
      for _, pre in ipairs(single) do if done[pre] then met = true end end
      if not met then
        for _, pre in ipairs(single) do
          if forUs(pre) then visit(pre, depth + 1); break end
        end
      end
    end
    if #starts == before and depth > 0 then starts[#starts + 1] = { id = id } end
  end
  visit(questID, 0)
  missing = math.max(missing - 1, 0)  -- the shared quest itself is not missing
  return starts, missing
end

-- "Title (id) - NPC, Zone 45.2, 30.1" for where a quest starts.
function share.startLine(questID)
  local db = questieModule("QuestieDB")
  local title = questTitle(db, questID)
  local starters = db and try(db.QueryQuestSingle, questID, "startedBy")
  local entries = {}
  if type(starters) == "table" then
    for _, id in pairs(type(starters[1]) == "table" and starters[1] or {}) do entries[#entries + 1] = questieEntry(db, "npc", id) end
    for _, id in pairs(type(starters[2]) == "table" and starters[2] or {}) do entries[#entries + 1] = questieEntry(db, "object", id) end
  end
  local point = spawnPoint(entries)
  if point then
    local info = C_Map and try(C_Map.GetMapInfo, point.m)
    return string.format("%s (%d) - %s, %s %.1f, %.1f", title, questID, point.name, info and info.name or "?", point.x, point.y)
  end
  local item = type(starters) == "table" and type(starters[3]) == "table" and starters[3][1]
  local itemName = item and db.QueryItemSingle and try(db.QueryItemSingle, item, "name")
  if itemName then return string.format(T("%s (%d) - starts from the item %s"), title, questID, itemName) end
  return string.format("%s (%d)", title, questID)
end

-- What to start with, one entry per line; at most three.
function share.startLines(starts)
  local lines = {}
  for i = 1, math.min(#starts, 3) do
    local s = starts[i]
    lines[#lines + 1] = s.inLog
      and string.format(T("%s (%d): already in your log, finish it"), questTitle(questieModule("QuestieDB"), s.id), s.id)
      or share.startLine(s.id)
  end
  return lines
end

-- The same failure on the side of the member the quest was shared with: the game names the
-- sharer and the quest ('Porla couldn't share "Quest" with you...'). The client's own string
-- first, whatever the order of its two placeholders, then the Spanish text seen in game.
share.RECIPIENT_STRINGS = { "ERR_QUEST_PUSH_PREREQUISITE_TO_RECIPIENT_S" }
function share.recipientMatch(text)
  -- The name above is the one modern clients use; whatever this client calls its
  -- "prerequisite" share errors is looked up once, so the message is recognised in every
  -- language without its text being known here.
  if not share.recipientKeys then
    local keys, seen = {}, {}
    for _, key in ipairs(share.RECIPIENT_STRINGS) do keys[#keys + 1] = key seen[key] = true end
    for name, value in pairs(_G) do
      if type(name) == "string" and type(value) == "string" and not seen[name]
         and name:find("^ERR_QUEST_PUSH_") and name:find("PREREQ") then
        keys[#keys + 1] = name
      end
    end
    table.sort(keys, function(a, b) return (seen[a] and 0 or 1) .. a < (seen[b] and 0 or 1) .. b end)
    share.recipientKeys = keys
  end
  for _, key in ipairs(share.recipientKeys) do
    local template = _G[key]
    if type(template) == "string" then
      local order = {}
      local pattern = template:gsub("[%%%^%$%(%)%.%[%]%*%+%-%?]", "%%%0")
      pattern = pattern:gsub("%%%%(%d?)%%?%$?s", function(n)
        order[#order + 1] = tonumber(n) or (#order + 1)
        return "(.-)"
      end)
      if #order == 2 then
        local a, b = text:match("^" .. pattern .. "$")
        if a then
          if order[1] == 2 then a, b = b, a end
          return a, b
        end
      end
    end
  end
  return text:match("^(.-) no pudo compartir la misi\195\179n (.-)%. Primero debes completar")
end

-- Quests with this title, as the client names them. Several quests can share one.
function share.questsByTitle(title)
  local db = questieModule("QuestieDB")
  local out = {}
  if not (db and db.QuestPointers and db.QueryQuestSingle) then return out end
  local want = fold(title)
  for id in pairs(db.QuestPointers) do
    local name = try(db.QueryQuestSingle, id, "name")
    if type(name) == "string" and fold(name) == want then out[#out + 1] = id end
  end
  table.sort(out)
  return out
end

-- True when the missing chain of this quest was printed a moment ago: the system message can
-- come on two events, and a sharer with TrailScout asks about the same quest right after.
function share.told(questID)
  local last = session.prereqTold
  local again = last and last.id == questID and GetTime() - last.at <= share.PUSH_WINDOW
  session.prereqTold = { id = questID, at = GetTime() }
  return again and true or false
end

-- What this character is missing for a quest someone tried to share with them.
function share.tellMissing(sharer, questID, starts, missing)
  local db = questieModule("QuestieDB")
  local title = questTitle(db, questID)
  local lines = share.startLines(starts)
  if #lines == 0 then
    say(string.format(T("%s tried to share %s with you; Questie finds no missing earlier quest (another requirement may block it)."), sharer, title))
    return lines
  end
  say(string.format(T("%s tried to share %s with you. Earlier quests missing: %d. Start with:"), sharer, title, missing))
  for _, line in ipairs(lines) do say("  " .. line) end
  -- A longer chain: also name the quest right before the shared one.
  local group = db and try(db.QueryQuestSingle, questID, "preQuestGroup")
  local single = db and try(db.QueryQuestSingle, questID, "preQuestSingle")
  local direct = (type(group) == "table" and group[1]) or (type(single) == "table" and single[1])
  if direct and missing > 1 and starts[1] and starts[1].id ~= direct then
    say("  " .. T("quest before it:") .. " " .. share.startLine(direct))
  end
  return lines
end

function share.onRecipient(sharer, title)
  sharer = sharer:match("^%s*(.-)%s*$")
  -- The title comes in quotes of one kind or another.
  title = title:gsub("^[%s\"']+", ""):gsub("[%s\"']+$", "")
  title = title:gsub("^\226\128[\156\157]", ""):gsub("\226\128[\156\157]$", "")
  title = title:gsub("^\194[\171\187]", ""):gsub("\194[\171\187]$", "")
  local done = {}
  for _, id in ipairs(getCompletedQuests()) do done[id] = true end
  local best, bestStarts, bestMissing
  for _, id in ipairs(share.questsByTitle(title)) do
    if not done[id] then
      local starts, missing = share.missingPrereqs(id)
      if starts and (not best or (#starts > 0 and #bestStarts == 0)) then
        best, bestStarts, bestMissing = id, starts, missing
      end
    end
  end
  if not best then
    say(string.format(T("%s tried to share %s with you, but an earlier quest is missing; Questie does not know that quest, so the chain cannot be shown."), sharer, title))
    return
  end
  if share.told(best) then return end
  share.tellMissing(sharer, best, bestStarts, bestMissing)
end

-- A system message on the sharer's side.
function share.onSystem(text)
  text = plainText(text)  -- chat text can be restricted ("secret") on this client
  if not text then return end
  local sharer, sharedTitle = share.recipientMatch(text)
  if sharer and sharedTitle then return share.onRecipient(sharer, sharedTitle) end
  if session.pushed and GetTime() - session.pushed.at <= share.PUSH_WINDOW then share.log({ system = text }) end
  local who
  for _, pattern in ipairs(share.prereqPatterns()) do
    who = text:match(pattern)
    if who then break end
  end
  if not who then return end
  -- No push seen (another addon shared through its own copy of the function): the quest log
  -- selection is the next best guess.
  if not (session.pushed and GetTime() - session.pushed.at <= share.PUSH_WINDOW) then share.onPush() end
  local pushed = session.pushed
  if not (pushed and GetTime() - pushed.at <= share.PUSH_WINDOW) then return end
  who = who:match("^%s*(.-)%s*$")
  local db = questieModule("QuestieDB")
  local title = questTitle(db, pushed.id)
  say(string.format(T("%s cannot take %s yet: an earlier quest of the chain is missing."), who, title))
  -- Without their quest history, show the quest right before this one and where the chain begins.
  local starts = share.missingPrereqs(pushed.id, {})
  local group = db and try(db.QueryQuestSingle, pushed.id, "preQuestGroup")
  local single = db and try(db.QueryQuestSingle, pushed.id, "preQuestSingle")
  local direct = (type(group) == "table" and group[1]) or (type(single) == "table" and single[1])
  if direct then say("  " .. T("quest before it:") .. " " .. share.startLine(direct)) end
  if starts and starts[1] and starts[1].id ~= direct then
    say("  " .. T("the chain begins at:") .. " " .. share.startLine(starts[1].id))
  end
  local channel = share.channel()
  local send = C_ChatInfo and C_ChatInfo.SendAddonMessage
  if channel and send then try(send, share.PREFIX, "P1\t" .. pushed.id .. "\t" .. who, channel) end
end

-- "P1": a quest shared with us failed. Only the member it was meant for answers.
function share.onPrereqAsk(fields, sender, channel)
  local questID, target = tonumber(fields[2]), fields[3]
  local me = UnitName("player")
  if not (questID and target and (target == me or (target:match("^[^-]+") == me))) then return end
  local starts, missing = share.missingPrereqs(questID)
  if not starts then return end
  local title = questTitle(questieModule("QuestieDB"), questID)
  -- The game's own message may have been answered already; the sharer still gets the reply.
  local lines = share.told(questID) and share.startLines(starts) or share.tellMissing(sender, questID, starts, missing)
  if #lines == 0 then return end
  local send = C_ChatInfo and C_ChatInfo.SendAddonMessage
  if send then
    local reply = string.format(T("%s: %d earlier quests missing for %s. Starts with %s"), me, missing, title, lines[1])
    try(send, share.PREFIX, "P2\t" .. sender .. "\t" .. share.clip(reply, 230), channel)
  end
end

SLASH_TRAILSCOUTWHERE1 = "/whereis"
SLASH_TRAILSCOUTWHERE2 = "/where"
SLASH_TRAILSCOUTWHERE3 = "/donde"  -- former name, kept so old habits still work
SlashCmdList.TRAILSCOUTWHERE = where

-- Upkeep alerts: a raid-warning style message, a sound and a chat line when ammo, the pet,
-- bag space or durability need attention. Each alert fires when its condition starts and
-- repeats every ALERT_LIMITS.repeatSeconds while it lasts. "/scout alerts off" mutes them.
local ALERT_LIMITS = {
  ammo = 400,           -- equipped ammo below this (two quiver stacks of 200)
  freeSlots = 2,        -- free bag slots at or below this
  durability = 25,      -- lowest equipped item durability (percent) below this
  questsLeft = 3,       -- free quest log entries at or below this
  pause = 5,            -- seconds between two checks, however many events ask for one
  projectileClass = 6,  -- item class ID of arrows and bullets
  -- Pet food: warned at a vendor that sells it when the bags hold fewer than this. The game
  -- does not say what an item feeds, so the vendor foods of each diet are listed (Classic's
  -- vendor foods; one Forever added is simply not counted). Diet names come localized.
  petFood = 20,
  emptySlotLevel = 30,  -- level from which an empty neck, ring or trinket slot is worth a line
  restedRepeat = 3600,  -- seconds before the rested XP line is said again at login
  deathSpot = 2,        -- deaths in one place from which arriving there is announced
  deathSpotRepeat = 1800,
  nearLevel = 0.9,      -- share of the level's XP from which the quests about to pay less are named
  petPoints = 10,       -- unspent pet training points from which to ask for the Beast Training list
  foods = {
    meat = { 117, 2287, 3770, 3771, 4599, 8952 },
    fish = { 787, 4592, 4593, 4594, 21552, 8957 },
    bread = { 4540, 4541, 4542, 4544, 4601, 8950 },
    cheese = { 2070, 414, 422, 1707, 3927, 8932 },
    fungus = { 4604, 4605, 4606, 4607, 4608, 8948 },
    fruit = { 4536, 4537, 4538, 4539, 4602, 8953 },
  },
  -- Drinks a vendor sells, warned like pet food for classes that use mana, below `drinks`.
  drinks = 10,
  water = { 159, 1179, 1205, 1708, 1645, 8766 },
  manaless = { WARRIOR = true, ROGUE = true },
  -- Bandages, for the ready check.
  bandages = { 1251, 2581, 3530, 3531, 6450, 6451, 8544, 8545, 14529, 14530 },
  -- Soul shards wanted when grouped: summons, healthstones and a soulstone go through them.
  groupShards = 5,
  -- Long self buffs by class, as rank 1 spell IDs (the client gives the localized name, and a
  -- higher rank or a "Greater" version carries the same name). A group is missing when the
  -- character knows one of its spells and has none of them up. Classic's spells: a spell
  -- Forever dropped is never known, so it never warns.
  buffs = {
    HUNTER = { { 13165, 13163, 5118, 13159, 13161, 20043 } },                     -- an Aspect
    SHAMAN = { { 324 } },                                                          -- Lightning Shield
    PALADIN = { { 465, 7294, 19746, 19876, 19888, 19891 },                         -- an Aura
                { 19740, 19742, 20217, 1038, 20911, 19977 } },                     -- a Blessing
    WARLOCK = { { 687, 706 } },                                                    -- Demon Skin / Armor
    PRIEST = { { 588 }, { 1243 } },                                                -- Inner Fire, Fortitude
    MAGE = { { 168, 7302, 6117 }, { 1459 } },                                      -- an Armor, Arcane Intellect
    DRUID = { { 1126 }, { 467 } },                                                 -- Mark of the Wild, Thorns
  },
  diets = { meat = "meat", carne = "meat", fish = "fish", pescado = "fish", bread = "bread", pan = "bread",
            cheese = "cheese", queso = "cheese", fungus = "fungus", hongo = "fungus", hongos = "fungus",
            fruit = "fruit", fruta = "fruit" },
  repeatSeconds = 300,
  -- Class supplies: { itemID, count below which to warn }. Only an item the character has
  -- carried in the last supplyDays is watched, so a spell not learned yet, a reagent Forever
  -- dropped or one a Legacy perk made unnecessary never warns.
  supplyDays = 7,
  supplies = {
    WARLOCK = { { 6265, 2 } },                                   -- Soul Shard
    -- Bandages: a warrior has no heal of its own. Only the kinds it has carried are watched.
    WARRIOR = { { 1251, 5 }, { 2581, 5 }, { 3530, 5 }, { 3531, 5 }, { 6450, 5 }, { 6451, 5 }, { 8544, 5 }, { 8545, 5 },
                { 14529, 5 }, { 14530, 5 } },
    ROGUE = { { 5140, 3 }, { 5530, 3 } },                        -- Flash Powder, Blinding Powder
    SHAMAN = { { 17030, 2 } },                                   -- Ankh
    MAGE = { { 17031, 2 }, { 17032, 2 }, { 17020, 5 }, { 17056, 2 } },  -- runes, Arcane Powder, Light Feather
    PRIEST = { { 17028, 5 }, { 17029, 5 }, { 17056, 2 } },       -- candles, Light Feather
    DRUID = { { 17034, 2 }, { 17035, 2 }, { 17036, 2 }, { 17037, 2 }, { 17038, 2 },  -- Rebirth seeds
              { 17021, 5 }, { 17026, 5 } },                      -- Wild Berries, Wild Thornroot
    PALADIN = { { 17033, 2 }, { 21177, 10 } },                   -- Symbol of Divinity, Symbol of Kings
  },
}
local alertState = {}

local function alertSettings()
  local h = history()
  h.alerts = h.alerts or { enabled = true }
  return h.alerts
end

-- Which settings switch each alert belongs to.
local ALERT_SETTING = {
  ammo = "alert_ammo", petDead = "alert_pet", petUnhappy = "alert_pet", petContent = "alert_pet",
  petMissing = "alert_pet", bags = "alert_bags", durability = "alert_durability", talents = "alert_talents",
  petFood = "alert_pet", questLog = "alert_quests", drinks = "alert_ammo", imbue = "alert_buffs",
  petTeach = "alert_pet", petTeachRead = "alert_pet", questDecay = "alert_quests",
  shield = "alert_buffs", demon = "alert_pet",
}

-- A notice the player must not miss: large text in the middle of the screen, the warning
-- sound and the chat line.
function session.shout(text)
  if RaidNotice_AddMessage and RaidWarningFrame then
    pcall(RaidNotice_AddMessage, RaidWarningFrame, text, { r = 1, g = 0.5, b = 0.1 })
  end
  if PlaySound and SOUNDKIT and SOUNDKIT.RAID_WARNING then pcall(PlaySound, SOUNDKIT.RAID_WARNING) end
  say(text)
end

-- `once`: warn a single time while the condition lasts, instead of repeating.
local function alert(key, active, text, once)
  local switch = ALERT_SETTING[key] or (key:find("^supply") and "alert_ammo") or (key:find("^buff") and "alert_buffs")
  if switch and not setting(switch) then active = false end
  if not active then
    alertState[key] = nil
    return
  end
  local now = GetTime()
  if alertState[key] and (once or now - alertState[key] < ALERT_LIMITS.repeatSeconds) then return end
  alertState[key] = now
  session.shout(text)
end

local function itemClassID(itemID)
  local getInfo = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
  return select(6, try(getInfo, itemID))
end

-- Ammo in bags (quiver included): the equipped type, every type, and the best other stack.
-- In this client the ammo slot (0) only references the bag stacks, so they are counted directly.
local function ammoCounts()
  local equippedID = try(GetInventoryItemID, "player", 0)
  local equipped, total, byItem = 0, 0, {}
  for bag = 0, 4 do
    local slots = (C_Container and try(C_Container.GetContainerNumSlots, bag)) or try(GetContainerNumSlots, bag) or 0
    for slot = 1, slots do
      local info = C_Container and try(C_Container.GetContainerItemInfo, bag, slot)
      local id, count = info and info.itemID, info and info.stackCount
      if id and count and itemClassID(id) == ALERT_LIMITS.projectileClass then
        total = total + count
        byItem[id] = (byItem[id] or 0) + count
        if id == equippedID then equipped = equipped + count end
      end
    end
  end
  local otherID, other = nil, 0
  for id, count in pairs(byItem) do
    if id ~= equippedID and count > other then otherID, other = id, count end
  end
  return equippedID, equipped, total, otherID, other
end

-- At a vendor that sells what the pet eats, with little of it in the bags: say so before
-- the player walks away. Shares the pet switch.
function remind.petFood()
  if playerClass() ~= "HUNTER" or not UnitExists("pet") or not alertSettings().enabled then return end
  local diet = C_PetInfo and try(C_PetInfo.GetPetFoodTypes)
  if type(diet) ~= "table" then diet = { try(GetPetFoodTypes) } end
  local eats = {}
  for _, food in ipairs(diet) do
    local kind = type(food) == "string" and ALERT_LIMITS.diets[fold(food)]
    for _, id in ipairs(ALERT_LIMITS.foods[kind] or {}) do eats[id] = true end
  end
  if not next(eats) then return end
  local have = 0
  for bag = 0, 4 do
    local slots = (C_Container and try(C_Container.GetContainerNumSlots, bag)) or try(GetContainerNumSlots, bag) or 0
    for slot = 1, slots do
      local info = C_Container and try(C_Container.GetContainerItemInfo, bag, slot)
      if info and eats[info.itemID] then have = have + (info.stackCount or 1) end
    end
  end
  if have >= ALERT_LIMITS.petFood then return end
  -- The dearest food on sale is the highest-level one.
  local best, bestPrice
  for i = 1, (try(GetMerchantNumItems) or 0) do
    local link = try(GetMerchantItemLink, i)
    local _, _, price = try(GetMerchantItemInfo, i)
    if link and eats[itemIdFromLink(link)] and (price or 0) >= (bestPrice or 0) then best, bestPrice = link, price or 0 end
  end
  if best then
    alert("petFood", true, string.format(T("Pet food is low (%d left): this vendor sells %s."), have, itemNameFromLink(best) or best))
  end
end

-- Same at a vendor that sells water, for a class that drinks.
-- A pet with something to learn: named when the saved Beast Training list has an ability
-- that fits it now. With points to spend and no list read for this pet, asks once for the
-- window to be opened, since the list can only be read there.
function remind.petTeach(busy)
  local name = UnitName("pet")
  local known = session.petTeachSaved() ~= nil
  local points
  for attempt = 1, 2 do
    local get = attempt == 1 and C_PetInfo and C_PetInfo.GetPetTrainingPoints or attempt == 2 and GetPetTrainingPoints
    local total, spent = try(get)
    if points == nil and type(total) == "number" then points = total - (type(spent) == "number" and spent or 0) end
  end
  local training = spellName(5149) or "Beast Training"
  local pet = known and getPet()
  local rows = pet and session.petTeachable(pet.level, points, session.petKnown(pet.abilities)) or {}
  local names = {}
  for i = 1, math.min(#rows, 3) do
    local row = rows[i]
    names[#names + 1] = row.name .. (row.rank and (" " .. row.rank) or "")
      .. (row.points and string.format(T(" (%d points)"), row.points) or "")
  end
  alert("petTeach", #names > 0 and not busy,
    string.format(T("%s can learn %s: open %s."), tostring(name), table.concat(names, ", "), training), true)
  alert("petTeachRead", not known and not busy and (points or 0) >= ALERT_LIMITS.petPoints,
    string.format(T("%s has %d unspent training points: open %s once so TrailScout can read what it can learn."),
      tostring(name), points or 0, training), true)
end

-- Close to the next level, once: the finished quests that will pay less after it. A quest
-- pays in full up to five levels below the character and less with each level past that;
-- one far below already pays its floor and is left out.
function remind.questDecay(busy)
  local xp, max, level = UnitXP("player"), UnitXPMax("player"), UnitLevel("player")
  local near = type(xp) == "number" and type(max) == "number" and max > 0 and xp / max >= ALERT_LIMITS.nearLevel
  if not near then return alert("questDecay", false) end
  if alertState.questDecay then return end  -- said for this level
  if busy then return end
  local names = {}
  for _, quest in ipairs(session.questLog()) do
    local gap = type(quest.level) == "number" and quest.level > 0 and level - quest.level
    if quest.complete and quest.title and gap and gap >= 5 and gap <= 8 and #names < 4 then
      names[#names + 1] = string.format("%s (%d)", quest.title, quest.level)
    end
  end
  alert("questDecay", #names > 0,
    string.format(T("Level %d is close. Finished quests that pay less XP after it: %s. Turn in the ones near you first; a long trip for them does not pay."),
      level + 1, table.concat(names, ", ")), true)
  if #names == 0 then alertState.questDecay = GetTime() end  -- nothing to say: do not read the log again
end

-- Jewellery slots with nothing in them, from the level where such items show up: said again
-- only when the set of empty slots changes, so a /reload does not repeat it.
function remind.emptySlots(u)
  local level = UnitLevel("player")
  local names = { [2] = T("Neck"), [11] = T("Finger"), [12] = T("Finger"), [13] = T("Trinket"), [14] = T("Trinket") }
  local list, ids = {}, {}
  for _, slot in ipairs(u.emptySlots or {}) do
    if names[slot] and type(level) == "number" and level >= ALERT_LIMITS.emptySlotLevel then
      list[#list + 1], ids[#ids + 1] = names[slot], tostring(slot)
    end
  end
  local h, key = history(), table.concat(ids, ",")
  if key == (h.emptySlotsSaid or "") then return end
  h.emptySlotsSaid = key
  if key == "" or not setting("alert_durability") then return end
  say(string.format(T("Nothing equipped in: %s. Anything with stats there is a gain: look at quest rewards in the Quests tab."),
    table.concat(list, ", ")))
end

-- Rested XP at login, at most once an hour: how much there is and what it covers.
function remind.restedAtLogin()
  local rested, max = GetXPExhaustion and GetXPExhaustion() or 0, UnitXPMax("player")
  local h = history()
  if type(rested) ~= "number" or rested <= 0 or type(max) ~= "number" or max <= 0 then return end
  if h.restedSaidAt and time() - h.restedSaidAt < ALERT_LIMITS.restedRepeat then return end
  h.restedSaidAt = time()
  if not alertSettings().enabled then return end
  say(string.format(T("Rested XP: %d (%d%% of this level). Kills pay double until it is used up; quests do not use it."),
    rested, math.floor(rested / max * 100 + 0.5)))
end

-- The logout countdown started outside an inn or a city.
function remind.campingOutside()
  if not alertSettings().enabled or (IsResting and IsResting()) then return end
  local level = UnitLevel("player")
  if type(level) == "number" and GetMaxPlayerLevel and level >= (try(GetMaxPlayerLevel) or 999) then return end
  -- On screen, not only in chat: the logout countdown is what the player is looking at.
  session.shout(T("Logging out outside an inn or a city: rested XP builds up slower here."))
end

-- Arriving where this character died two or more times: how often and to whom. At most once
-- every half hour for a place.
function remind.deathSpot()
  if not alertSettings().enabled then return end
  local loc = getLocation()
  local zone, sub = loc.zone, loc.subZone
  if type(zone) ~= "string" or zone == "" then return end
  if sub == "" then sub = nil end
  local count, killers, seen = 0, {}, {}
  for _, d in ipairs(history().deaths or {}) do
    local dsub = d.subZone ~= "" and d.subZone or nil
    if d.zone == zone and dsub == sub then
      count = count + 1
      if d.killer and not seen[d.killer] and #killers < 3 then
        seen[d.killer] = true
        local what = d.killerIsPlayer and T("a player") or (type(d.killerLevel) == "number" and d.killerLevel > 0
          and string.format(T("level %d"), d.killerLevel)) or nil
        killers[#killers + 1] = what and string.format("%s (%s)", d.killer, what) or d.killer
      end
    end
  end
  if count < ALERT_LIMITS.deathSpot then return end
  local h, place = history(), sub or zone
  h.deathSpotSaid = h.deathSpotSaid or {}
  if h.deathSpotSaid[place] and time() - h.deathSpotSaid[place] < ALERT_LIMITS.deathSpotRepeat then return end
  h.deathSpotSaid[place] = time()
  local by = #killers > 0 and string.format(T(" Killed by: %s."), table.concat(killers, ", ")) or ""
  say(string.format(T("You died %d times in %s.%s"), count, place, by))
end

function remind.drinks()
  if ALERT_LIMITS.manaless[playerClass()] or not alertSettings().enabled then return end
  local sells = {}
  for _, id in ipairs(ALERT_LIMITS.water) do sells[id] = true end
  local best, bestPrice
  for i = 1, (try(GetMerchantNumItems) or 0) do
    local link = try(GetMerchantItemLink, i)
    local _, _, price = try(GetMerchantItemInfo, i)
    if link and sells[itemIdFromLink(link)] and (price or 0) >= (bestPrice or 0) then best, bestPrice = link, price or 0 end
  end
  if not best then return end
  local have = remind.count(ALERT_LIMITS.water)
  -- Conjured water counts too: any drink the mage made is not on the vendor list, so only
  -- warn when the bags hold none of the vendor kinds and the character is past the first levels.
  if have < ALERT_LIMITS.drinks and UnitLevel("player") >= 5 then
    alert("drinks", true, string.format(T("Drinks are low (%d left): this vendor sells %s."), have, itemNameFromLink(best) or best))
  end
end

-- How many of the listed items the bags hold.
function remind.count(ids)
  local wanted, have = {}, 0
  for _, id in ipairs(ids) do wanted[id] = true end
  for bag = 0, 4 do
    local slots = (C_Container and try(C_Container.GetContainerNumSlots, bag)) or try(GetContainerNumSlots, bag) or 0
    for slot = 1, slots do
      local info = C_Container and try(C_Container.GetContainerItemInfo, bag, slot)
      if info and wanted[info.itemID] then have = have + (info.stackCount or 1) end
    end
  end
  return have
end

-- Names of the spells in the spellbook, read at most once a minute.
function remind.knownSpells()
  local now = GetTime()
  if not session.known or now - session.knownAt > 60 then
    local known = {}
    for _, tab in ipairs(getSpellbook()) do
      for _, spell in ipairs(tab.spells) do
        local name = plainText(spell.name)
        if name then known[name] = true end
      end
    end
    session.known, session.knownAt = known, now
  end
  return session.known
end

-- Class reminders beyond supplies: a long self buff that dropped, a shaman's weapon with no
-- imbue, a warlock with no demon, a tank with no shield. Out of combat only: in a fight the
-- player has other things to press, and aura data can be restricted.
function remind.class(class, inCombat, dead)
  local away = (IsResting and IsResting()) or (IsMounted and IsMounted()) or (UnitOnTaxi and UnitOnTaxi("player"))
  local idle = not inCombat and not dead and not away

  local groups = ALERT_LIMITS.buffs[class]
  if groups then
    local up = {}
    for _, aura in ipairs(getAuras("player", "HELPFUL")) do
      local name = plainText(aura.name)
      if name then up[#up + 1] = name end
    end
    local known = idle and remind.knownSpells() or {}
    for index, group in ipairs(groups) do
      local label, missing = nil, true
      for _, id in ipairs(group) do
        local name = plainText(spellName(id))
        if name then
          if known[name] and not label then label = name end
          for _, auraName in ipairs(up) do
            -- "Greater Blessing of Might" carries "Blessing of Might": a plain find covers both.
            if auraName:find(name, 1, true) then missing = false end
          end
        end
      end
      alert("buff" .. index, idle and label ~= nil and missing, label and string.format(T("%s is not up: cast it."), label))
    end
  end

  if class == "SHAMAN" then
    local imbued = try(GetWeaponEnchantInfo)
    local armed = try(GetInventoryItemLink, "player", 16) ~= nil
    alert("imbue", idle and armed and UnitLevel("player") >= 10 and imbued ~= nil and not isTrue(imbued),
      T("Your weapon has no imbue: cast a weapon enchant."))
  end

  if class == "WARLOCK" then
    alert("demon", idle and UnitLevel("player") >= 10 and not UnitExists("pet"), T("No demon out: summon one."))
  end

  if class == "WARRIOR" or class == "PALADIN" then
    local role = classRole()
    local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    local offhand = try(GetInventoryItemLink, "player", 17)
    local shield = offhand and select(9, try(getInfo, offhand)) == "INVTYPE_SHIELD"
    alert("shield", idle and role and role.key == "tank" and IsInGroup and IsInGroup() and not shield,
      T("You are set as tank and have no shield equipped."))
  end
end

-- A route written by the offline tools can carry the rest of the plan: notes (what to buy
-- and how many) and the talents to take next, in order.
function remind.planNotes(route)
  for _, note in ipairs(type(route.notes) == "table" and route.notes or {}) do
    say(string.format(T("plan note: %s"), tostring(note)))
  end
  local planned = unspentTalentPoints() > 0 and remind.planTalent()
  if planned then say(string.format(T("plan note: %s"), string.format(T("talent point goes into %s"), planned))) end
end

-- The first talent of the plan that can still take a point, read from the last snapshot of
-- the talent tree. A name the tree does not have is skipped: the plan may be for another
-- client language.
function remind.planTalent()
  local route = routeData()
  local wanted = route and type(route.talents) == "table" and route.talents or {}
  if #wanted == 0 then return nil end
  local nodes = {}
  for _, tree in ipairs((TrailScoutDB and TrailScoutDB.talents and TrailScoutDB.talents.trees) or {}) do
    for _, n in ipairs(tree.nodes or {}) do
      if n.name then nodes[tostring(n.name):lower()] = n end
    end
  end
  for _, name in ipairs(wanted) do
    local n = nodes[tostring(name):lower()]
    if n and (tonumber(n.rank) or 0) < (tonumber(n.max) or 0) and (n.open or n.canBuy) then
      return string.format("%s (%d/%d)", tostring(n.name), tonumber(n.rank) or 0, tonumber(n.max) or 0)
    end
  end
  return nil
end

-- A quest that lets the player pick a reward: say which one is the upgrade, or, when none
-- is, which sells for the most; silent when none of them sells. Shares the loot advice switch.
-- A gain under half a point is still named, as a slight one: at low level a few points of
-- armor are all an upgrade is, and "none is an upgrade" would be wrong.
function remind.questReward(attempt)
  if not (hasWeights() and setting("lootAdvice")) then return end
  local count = try(GetNumQuestChoices) or 0
  if count < 2 then return end
  local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local best, bestDelta, rich, richPrice, slight, slightDelta
  for i = 1, count do
    local link = try(GetQuestItemLink, "choice", i)
    local e = link and evaluateItem(link)
    if not e then
      -- Item data not loaded yet: look again in a moment, a few times at most.
      if C_Timer and (attempt or 0) < 4 then
        C_Timer.After(0.5, function() pcall(remind.questReward, (attempt or 0) + 1) end)
      end
      return
    end
    if e.delta and not e.equipped and e.delta > (bestDelta or 0.5) then best, bestDelta = link, e.delta end
    if e.delta and not e.equipped and e.delta > (slightDelta or 0.04) then slight, slightDelta = link, e.delta end
    local price = select(11, try(getInfo, link)) or 0
    if price > (richPrice or -1) then rich, richPrice = link, price end
  end
  if best then
    say(string.format(T("Quest reward: take %s (upgrade, +%.1f points)."), best, bestDelta))
  elseif slight then
    say(string.format(T("Quest reward: %s is a slight upgrade (+%.1f points)."), slight, slightDelta))
  elseif rich and richPrice > 0 then
    -- Rewards no vendor buys (a choice of mounts, of quest items) are a matter of taste:
    -- "sells for the most (0g 0s 0c)" would only mislead.
    local coins = string.format("%dg %ds %dc", math.floor(richPrice / 10000), math.floor(richPrice / 100) % 100, richPrice % 100)
    say(string.format(T("Quest reward: none is an upgrade for you. %s sells for the most (%s)."), rich, coins))
  end
end

-- "/scout ready": one line on what this character is short of before a dungeon, said in
-- party chat. Members with TrailScout answer with their own line, shown only to who asked.
function share.readyLine()
  local class = playerClass()
  local u = getUpkeep()
  local parts, short = {}, false
  local function add(text, low)
    parts[#parts + 1] = low and (text .. " (!)") or text
    short = short or low
  end
  add(string.format(T("gear %d%%"), u.lowestDurability), u.lowestDurability < 50)
  add(string.format(T("bags %d free"), u.freeSlots), u.freeSlots < 6)
  if class == "HUNTER" then
    local _, equipped = ammoCounts()
    add(string.format(T("ammo %d"), equipped), equipped < 600)
  end
  for _, supply in ipairs(ALERT_LIMITS.supplies[class] or {}) do
    local seen = (history().supplies or {})[supply[1]]
    if seen and seen.name and class ~= "WARRIOR" then
      local have = remind.count({ supply[1] })
      local want = supply[1] == 6265 and ALERT_LIMITS.groupShards or supply[2]
      add(string.format("%s %d", seen.name, have), have < want)
    end
  end
  if not ALERT_LIMITS.manaless[class] then
    local water = remind.count(ALERT_LIMITS.water)
    add(string.format(T("drinks %d"), water), water < ALERT_LIMITS.drinks)
  end
  local bandages = remind.count(ALERT_LIMITS.bandages)
  add(string.format(T("bandages %d"), bandages), bandages < 5 and ALERT_LIMITS.manaless[class] or false)
  local name = plainText(UnitName("player")) or "?"
  return share.clip(string.format("%s: %s%s", name, table.concat(parts, ", "), short and "" or (" - " .. T("ready"))), 240)
end

function share.ready(quiet)
  local line = share.readyLine()
  local channel = share.channel()
  say(line)
  if not channel then return end
  if not quiet and SendChatMessage then try(SendChatMessage, "TrailScout: " .. line, channel) end
  local send = C_ChatInfo and C_ChatInfo.SendAddonMessage
  if send then try(send, share.PREFIX, "Q1", channel) end
end

local function checkAlerts()
  if not alertSettings().enabled then return end
  local _, class = UnitClass("player")
  local inCombat = InCombatLockdown and InCombatLockdown()
  local dead = UnitIsDeadOrGhost("player")

  if class == "HUNTER" and not dead then
    local equippedID, equipped, total, otherID, other = ammoCounts()
    local name = equippedID and itemNameFromLink(try(GetInventoryItemLink, "player", 0)) or "ammo"
    if not equippedID then
      alert("ammo", true, total > 0 and T("No ammo equipped: drag arrows to the ammo slot.") or T("No ammo: buy arrows."))
    elseif equipped < ALERT_LIMITS.ammo then
      local hint = other > equipped and string.format(T(" Equip %s (%d)."), itemNameFromLink(select(2, try(GetItemInfo, otherID))) or T("your other ammo"), other)
        or (total < ALERT_LIMITS.ammo and T(" Buy more.") or "")
      alert("ammo", true, string.format(T("Low ammo: %d %s left.%s"), equipped, name, hint))
    else
      alert("ammo", false)
    end

    if UnitExists("pet") then
      alert("petMissing", false)
      local petDead = UnitIsDead("pet")
      alert("petDead", petDead and not inCombat, T("Pet is dead: cast Revive Pet."))
      -- 1 unhappy (75% damage), 2 content (100%), 3 happy (125%).
      local happiness = not petDead and petHappiness()
      alert("petUnhappy", happiness == 1, T("Pet is unhappy (75% damage, may run away): Feed Pet now."))
      alert("petContent", happiness == 2 and not inCombat, T("Pet is only content: Feed Pet for +25% damage."))
      pcall(remind.petTeach, petDead or inCombat)
    else
      alert("petTeach", false)
      alert("petTeachRead", false)
      alert("petDead", false)
      alert("petUnhappy", false)
      alert("petContent", false)
      local away = (IsResting and IsResting()) or (IsMounted and IsMounted()) or (UnitOnTaxi and UnitOnTaxi("player"))
      alert("petMissing", UnitLevel("player") >= 10 and not away and not inCombat, T("No pet out: Call Pet."))
    end
  end

  -- Class supplies (soul shards, reagents): warned once when they run low and once when
  -- they run out. Shares the ammo switch.
  -- Guarded on its own: a bag value the client refuses to hand over must not take the
  -- reminders below (talents, bags, durability) down with it.
  local supplies = ALERT_LIMITS.supplies[class]
  if supplies then pcall(function()
    local h = history()
    h.supplies = h.supplies or {}
    local counts, names = {}, {}
    for bag = 0, 4 do
      local slots = (C_Container and try(C_Container.GetContainerNumSlots, bag)) or try(GetContainerNumSlots, bag) or 0
      for slot = 1, slots do
        local info = C_Container and try(C_Container.GetContainerItemInfo, bag, slot)
        if info and info.itemID then
          counts[info.itemID] = (counts[info.itemID] or 0) + (info.stackCount or 1)
          names[info.itemID] = itemNameFromLink(info.hyperlink)
        end
      end
    end
    local now = time()
    for _, supply in ipairs(supplies) do
      local id, low = supply[1], supply[2]
      if id == 6265 and IsInGroup and IsInGroup() then low = ALERT_LIMITS.groupShards end
      local count = counts[id] or 0
      if count > 0 then h.supplies[id] = { name = names[id] or (h.supplies[id] and h.supplies[id].name), at = now } end
      local seen = h.supplies[id]
      local watched = seen and seen.name and now - (seen.at or 0) < ALERT_LIMITS.supplyDays * 86400 and not dead
      alert("supplyOut" .. id, watched and count == 0, watched and string.format(T("No %s left."), seen.name), true)
      alert("supplyLow" .. id, watched and count > 0 and count < low,
        watched and string.format(T("Low on %s: %d left."), seen.name, count), true)
    end
  end) end

  pcall(remind.class, class, inCombat, dead)

  local points = unspentTalentPoints()
  local planned = points > 0 and remind.planTalent()
  alert("talents", points > 0 and not inCombat and not dead,
    planned and string.format(T("%d unspent talent point(s): your plan says %s."), points, planned)
      or string.format(T("%d unspent talent point(s): open the talent window."), points))

  -- Quest log close to its cap, once per time it fills up, naming the gray quests: those
  -- pay the least and are the ones to drop.
  pcall(function()
    local size = getQuestLogSize()
    if not (size.count and size.max) then return end
    local full = size.max - size.count <= ALERT_LIMITS.questsLeft and not inCombat
    -- Reading the whole quest log is costly and this check runs often: the gray quests are
    -- only looked up for the one time the warning is going to be printed.
    local grays = {}
    if full and not alertState.questLog then
      local range = try(GetQuestGreenRange, "player") or 8
      for _, quest in ipairs(session.questLog()) do
        if quest.title and type(quest.level) == "number" and not quest.complete
            and quest.level > 0 and quest.level + range < UnitLevel("player") and #grays < 4 then
          grays[#grays + 1] = quest.title
        end
      end
    end
    local hint = #grays > 0 and string.format(T(" Low-level quests you could drop: %s."), table.concat(grays, ", ")) or ""
    alert("questLog", full,
      string.format(T("Quest log almost full (%d/%d).%s"), size.count, size.max, hint), true)
  end)

  pcall(remind.questDecay, inCombat or dead)

  local u = getUpkeep()
  pcall(remind.emptySlots, u)
  alert("bags", u.freeSlots <= ALERT_LIMITS.freeSlots,
    string.format(T("Bags almost full: %d free slot(s)."), u.freeSlots))
  alert("durability", not dead and u.lowestDurability < ALERT_LIMITS.durability,
    string.format(T("Gear at %d%% durability: repair."), u.lowestDurability))
end

-- Bag and unit events come in bursts, and some never stop (a hunter's pet sends its
-- happiness about every second): one check a second after the first event, and never two
-- within ALERT_LIMITS.pause seconds.
local alertPending = false
scheduleAlerts = function()
  if alertPending then return end
  alertPending = true
  local function run()
    alertPending = false
    session.alertsAt = GetTime()
    local before = session.kb()
    pcall(checkAlerts)
    session.spend("alerts", before)
  end
  local wait = ALERT_LIMITS.pause - (GetTime() - (session.alertsAt or -ALERT_LIMITS.pause))
  if C_Timer and C_Timer.After then C_Timer.After(math.max(1, wait), run) else run() end
end

local function alertsCommand(arg)
  local cfg = alertSettings()
  if arg == "off" then
    cfg.enabled = false
    say(T("upkeep alerts off (/scout alerts on to enable)."))
  elseif arg == "on" then
    cfg.enabled = true
    for k in pairs(alertState) do alertState[k] = nil end
    say(T("upkeep alerts on."))
    scheduleAlerts()
  else
    for k in pairs(alertState) do alertState[k] = nil end
    say(string.format(T("upkeep alerts %s: ammo < %d, free bag slots <= %d, durability < %d%%, pet dead / unhappy / content / missing, unspent talent points, class supplies running low. Repeat every %d min. /scout alerts on|off"),
      cfg.enabled and T("on") or T("off"), ALERT_LIMITS.ammo, ALERT_LIMITS.freeSlots, ALERT_LIMITS.durability, ALERT_LIMITS.repeatSeconds / 60))
    if cfg.enabled then pcall(checkAlerts) end
  end
end

-- "/scout addons" lives on this table (addonLoad.command) to stay under the limit of locals.
-- Addon load report ("/scout addons load"): which addons cost the most, to find the one that
-- makes a client slow. Loaded addons are sampled twice, `seconds` apart. Memory and how fast it
-- grows are always there: an addon that allocates a lot keeps the garbage collector busy.
-- CPU time needs the scriptProfile CVar (off by default, it slows the game while on) or the
-- client's own C_AddOnProfiler, on clients that have it. The result is printed, put in the copy
-- box so it can be pasted to someone else, and kept in TrailScoutHistory.addonLoad.
local addonLoad = { seconds = 30, keep = 40, shown = 8, waits = 150 }

function addonLoad.sample()
  try(UpdateAddOnMemoryUsage)
  local profiling = tostring(try(GetCVar, "scriptProfile")) == "1"
  if profiling then try(UpdateAddOnCPUUsage) end
  local metric = C_AddOnProfiler and C_AddOnProfiler.GetAddOnMetric
  local kinds = Enum and Enum.AddOnProfilerMetric
  local out = { at = GetTime(), profiling = profiling, addons = {} }
  for _, a in ipairs(addonList()) do
    if a.loaded then
      local row = { mem = session.num(try(GetAddOnMemoryUsage, a.name)) or 0 }
      if profiling then row.cpu = session.num(try(GetAddOnCPUUsage, a.name)) end
      if metric and kinds then
        row.frame = session.num(try(metric, a.name, kinds.RecentAverageTime))
        row.peak = session.num(try(metric, a.name, kinds.PeakTime))
      end
      out.addons[a.name] = row
    end
  end
  return out
end

-- One addon as text: "Details: 12.3 MB, 45.0 KB/s, CPU 3.2 ms/s" (size, allocated per second).
function addonLoad.line(row)
  local parts = { string.format("%.1f MB", row.mem / 1024), string.format("%.1f KB/s", row.grow) }
  if row.cpu then parts[#parts + 1] = string.format("CPU %.1f ms/s", row.cpu) end
  if row.frame then parts[#parts + 1] = string.format(T("%.2f ms/frame"), row.frame) end
  if row.peak then parts[#parts + 1] = string.format(T("peak %.1f ms"), row.peak) end
  if (row.errors or 0) > 0 then parts[#parts + 1] = string.format(T("%d errors"), row.errors) end
  return row.name .. ": " .. table.concat(parts, ", ")
end

-- Memory goes up as an addon allocates and drops when the garbage collector runs, so the
-- difference between two readings 30 seconds apart says little (it is often negative). Read
-- every second, the rises alone add up to what the addon allocated: that is its real churn.
function addonLoad.tick()
  local watch = addonLoad.watch
  if not watch then return end
  try(UpdateAddOnMemoryUsage)
  for name, last in pairs(watch.mem) do
    local now = session.num(try(GetAddOnMemoryUsage, name)) or last
    if now > last then watch.alloc[name] = watch.alloc[name] + (now - last) end
    watch.mem[name] = now
  end
end

function addonLoad.finish(first)
  addonLoad.running = nil
  if addonLoad.ticker then addonLoad.ticker:Cancel(); addonLoad.ticker = nil end
  addonLoad.tick()
  local alloc = addonLoad.watch and addonLoad.watch.alloc or {}
  addonLoad.watch = nil
  local second = addonLoad.sample()
  local seconds = math.max(1, second.at - first.at)
  local rows, total, hasFrame = {}, 0, false
  for name, now in pairs(second.addons) do
    local before = first.addons[name] or now
    local row = { name = name, mem = math.floor(now.mem + 0.5),
                  grow = math.floor((alloc[name] or math.max(0, now.mem - before.mem)) / seconds * 10 + 0.5) / 10 }
    if now.cpu and before.cpu then row.cpu = math.floor((now.cpu - before.cpu) / seconds * 10 + 0.5) / 10 end
    if now.frame then row.frame = math.floor(now.frame * 100 + 0.5) / 100; hasFrame = true end
    if now.peak then row.peak = math.floor(now.peak * 10 + 0.5) / 10 end
    local raised = addonLoad.book.addons[name]
    if raised and (raised.n or 0) > 0 then row.errors = raised.n end
    total = total + now.mem
    rows[#rows + 1] = row
  end
  -- Costliest first: CPU when the client measures it, else how fast memory grows.
  local by = (second.profiling and first.profiling and "cpu") or (hasFrame and "frame") or "grow"
  table.sort(rows, function(a, b)
    local x, y = a[by] or 0, b[by] or 0
    if x ~= y then return x > y end
    if a.mem ~= b.mem then return a.mem > b.mem end
    return a.name < b.name
  end)
  local loaded = #rows
  while #rows > addonLoad.keep do rows[#rows] = nil end
  local _, _, home, world = try(GetNetStats)
  local report = { at = date("%Y-%m-%d %H:%M"), seconds = math.floor(seconds + 0.5), by = by,
                   loaded = loaded, memory = math.floor(total + 0.5),
                   fps = math.floor((session.num(try(GetFramerate)) or 0) + 0.5),
                   home = tonumber(home), world = tonumber(world),
                   inCombat = try(InCombatLockdown) and true or false, addons = rows }
  history().addonLoad = report

  say(addonLoad.head(report))
  for i, row in ipairs(rows) do
    if i > addonLoad.shown then break end
    say(i .. ". " .. addonLoad.line(row))
  end
  if by == "grow" then
    say(T("no CPU numbers on this client yet: type /console scriptProfile 1, then /reload, and run it again. Turn it off afterwards (/console scriptProfile 0 and /reload): measuring slows the game."))
  end
  -- The link opens the box again later; the box itself opens now, so a player asked to
  -- "paste what it gives you" has the report in front of them and not the chat lines.
  say(T("full report, ready to paste to someone:") .. " |cff71d5ff|Haddon:TrailScout:load|h[" .. T("Copy the report")
    .. "]|h|r " .. T("(or /scout addons copy)"))
  addonLoad.open(addonLoad.waits)
end

-- The copy box takes the keyboard, and in a fight those keys are the player's abilities: the
-- box waits for the fight to end, looking again every two seconds.
function addonLoad.open(waits)
  if try(InCombatLockdown) then
    if waits > 0 and C_Timer and C_Timer.After then
      C_Timer.After(2, function() addonLoad.open(waits - 1) end)
    end
    return
  end
  addonLoad.copy()
end

function addonLoad.head(report)
  local by = report.by
  return string.format(T("addon load over %d s: %d addons, %.1f MB, %d fps, sorted by %s."),
    report.seconds or 0, report.loaded or 0, (report.memory or 0) / 1024, report.fps or 0,
    T(by == "cpu" and "CPU time" or by == "frame" and "time per frame" or "memory allocated"))
end

-- "/scout addons copy" and the chat link: the last report, also one from an earlier session.
function addonLoad.copy()
  local report = TrailScoutHistory and TrailScoutHistory.addonLoad
  if type(report) ~= "table" or type(report.addons) ~= "table" then
    say(T("no addon load report yet: type /scout addons load."))
    return
  end
  local text = { "TrailScout " .. (report.at or "") .. " " .. addonLoad.head(report) }
  for i, row in ipairs(report.addons) do text[#text + 1] = i .. ". " .. addonLoad.line(row) end
  showCopyBox(table.concat(text, " | "), "Addon load report (%d characters), already selected: just press Ctrl+C.")
end
session.copyAddonLoad = addonLoad.copy

-- The last report, one addon per line, for the TrailScout window (Tools page).
function addonLoad.text()
  local report = TrailScoutHistory and TrailScoutHistory.addonLoad
  if type(report) ~= "table" or type(report.addons) ~= "table" then
    return T("no addon load report yet: type /scout addons load.")
  end
  local lines = { (report.at or "") .. " " .. addonLoad.head(report), "" }
  for i, row in ipairs(report.addons) do lines[#lines + 1] = i .. ". " .. addonLoad.line(row) end
  return table.concat(lines, "\n")
end

----------------------------------------------------------------------------------------
-- Lua errors of every addon, this session. An addon that raises the same error on every
-- frame is a common reason for a slow game, and the load report could not see it. Each
-- error is counted under the addon whose file raised it, with the first message; blocked
-- actions (the game refusing something to an addon) are counted too. Nothing is swallowed:
-- the error still goes to whatever showed it before (the game's own window, or BugSack).
----------------------------------------------------------------------------------------
addonLoad.maxOwners, addonLoad.maxSeen = 40, 300

-- The book lives in a table of its own from the moment this file loads, so an addon that
-- fails while loading (the most common kind of error) is counted too; at login it is hung on
-- the saved history, which does not exist yet when the file runs.
addonLoad.book = { since = date("%Y-%m-%d %H:%M"), total = 0, addons = {} }
addonLoad.errorSeen, addonLoad.seenCount = {}, 0

-- Whose error it is: the addon folder in the file path the message starts with.
function addonLoad.errorOwner(message)
  local name = message:match("[Ii]nterface[/\\]+[Aa]dd[Oo]ns[/\\]+([^/\\]+)[/\\]")
  if name then return name end
  if message:find("[Ii]nterface[/\\]") or message:find("Blizzard_", 1, true) then return "Blizzard" end
  return "?"
end

-- Counts one error. `owner` is given for a blocked action, where the game names the addon.
function addonLoad.onError(message, owner)
  if addonLoad.recording then return end  -- an error raised in here must not come back in
  addonLoad.recording = true
  pcall(function()
    message = plain(message)
    if type(message) ~= "string" then message = tostring(message) end
    local book = addonLoad.book
    -- The same error repeats thousands of times: after the first, only a counter moves.
    local entry = addonLoad.errorSeen[message]
    if not entry then
      owner = plain(owner)
      if type(owner) ~= "string" or owner == "" then owner = addonLoad.errorOwner(message) end
      entry = book.addons[owner]
      if not entry then
        local owners = 0
        for _ in pairs(book.addons) do owners = owners + 1 end
        if owners >= addonLoad.maxOwners - 1 then owner = "?" end  -- the last place is for "?"
        entry = book.addons[owner] or { n = 0, kinds = 0 }
        book.addons[owner] = entry
      end
      if not entry.first then
        entry.first = message:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("%s+", " "):sub(1, 240)
      end
      -- Only a message that is remembered counts as a different one: once the memory is
      -- full a repeat cannot be told from a new error, and it must not pass for one.
      if addonLoad.seenCount < addonLoad.maxSeen then
        addonLoad.errorSeen[message] = entry
        addonLoad.seenCount = addonLoad.seenCount + 1
        entry.kinds = entry.kinds + 1
      end
    end
    entry.n = entry.n + 1
    entry.last = time()
    book.total = book.total + 1
  end)
  addonLoad.recording = nil
end

-- Where the errors come from, decided once when this file loads:
--   "BugGrabber": that addon owns the error handler; its callback is used and the handler
--                 is never touched.
--   "handler":    the game's error handler is wrapped; the previous one still runs with the
--                 same message.
--   "none":       neither is possible (BugGrabber without callbacks, or a client that does
--                 not let the handler be set): nothing is counted, and the list says so.
function session.hookErrors()
  if addonLoad.errorSource then return end
  addonLoad.errorSource = "none"
  if type(BugGrabber) == "table" then
    if type(BugGrabber.RegisterCallback) ~= "function" then try(BugGrabber.setupCallbacks) end
    if type(BugGrabber.RegisterCallback) == "function" then
      local ok = pcall(BugGrabber.RegisterCallback, addonLoad, "BugGrabber_BugGrabbed", function(_, bug)
        addonLoad.onError(type(bug) == "table" and bug.message or bug)
      end)
      if ok then addonLoad.errorSource = "BugGrabber" end
    end
    return
  end
  if type(geterrorhandler) ~= "function" or type(seterrorhandler) ~= "function" then return end
  local previous = geterrorhandler()
  local function handler(message, ...)
    addonLoad.onError(message)
    if type(previous) == "function" then return previous(message, ...) end
  end
  pcall(seterrorhandler, handler)
  if geterrorhandler() == handler then addonLoad.errorSource = "handler" end
end
pcall(session.hookErrors)

-- The game refused an action to an addon (a protected function, or one called in combat).
-- BugGrabber reports these as errors of its own, so they are not counted a second time.
function session.onBlocked(addon, what)
  if addonLoad.errorSource == "BugGrabber" then return end
  addonLoad.onError(T("blocked action: ") .. tostring(plain(what) or "?"), addon)
end

function session.errorSource() return addonLoad.errorSource end

-- At login the saved history exists: the book of this session replaces the last one's.
function session.attachErrors()
  history().luaErrors = addonLoad.book
end

-- { { name, n, kinds, first }, ... } with the addon that raised the most errors first.
function addonLoad.errorRows()
  local book = addonLoad.book
  local rows = {}
  for name, entry in pairs(type(book) == "table" and book.addons or {}) do
    rows[#rows + 1] = { name = name, n = entry.n or 0, kinds = entry.kinds or 0, first = entry.first }
  end
  table.sort(rows, function(a, b)
    if a.n ~= b.n then return a.n > b.n end
    return a.name < b.name
  end)
  return rows
end

function addonLoad.errorLines()
  local rows = addonLoad.errorRows()
  if addonLoad.errorSource == "none" then
    return { T("errors cannot be counted here: another addon owns the error handler, or this client does not allow it.") }
  end
  if #rows == 0 then return { T("no addon errors this session.") } end
  local lines = { T("addon errors this session, most first:") }
  for _, row in ipairs(rows) do
    lines[#lines + 1] = string.format(T("%s: %d errors (%d different). First: %s"), row.name, row.n, row.kinds,
      tostring(row.first))
  end
  return lines
end

function addonLoad.start()
  if addonLoad.running then
    say(T("already measuring, wait for the report."))
    return
  end
  if not (C_Timer and C_Timer.After) then
    say(T("This client has no timers: the addon load cannot be measured."))
    return
  end
  addonLoad.running = true
  local first = addonLoad.sample()
  local watch = { mem = {}, alloc = {} }
  for name, row in pairs(first.addons) do watch.mem[name], watch.alloc[name] = row.mem, 0 end
  addonLoad.watch = watch
  if C_Timer.NewTicker then addonLoad.ticker = C_Timer.NewTicker(1, function() pcall(addonLoad.tick) end) end
  say(string.format(T("measuring addon load for %d seconds. Keep playing as usual (a fight or a city is the best test)."), addonLoad.seconds))
  C_Timer.After(addonLoad.seconds, function()
    local ok, err = pcall(addonLoad.finish, first)
    if not ok then
      addonLoad.running, addonLoad.watch = nil, nil
      if addonLoad.ticker then addonLoad.ticker:Cancel(); addonLoad.ticker = nil end
      say(tostring(err))
    elseif session.onAddonLoad then
      pcall(session.onAddonLoad)  -- the window shows the report if it is open on Tools
    end
  end)
end

function addonLoad.command(arg)
  if arg == "load" or arg == "perf" or arg == "carga" or arg == "lento" or arg == "slow" then
    addonLoad.start()
    return
  end
  if arg == "copy" or arg == "copiar" or arg == "report" or arg == "reporte" then
    addonLoad.copy()
    return
  end
  if arg == "errors" or arg == "errores" then
    for _, line in ipairs(addonLoad.errorLines()) do say(line) end
    return
  end
  local a = getAddons()
  say(string.format(T("%d addons loaded (of %d installed)."), #a.loaded, a.total))
  if #a.overlaps == 0 then
    say(T("no overlapping addons found."))
    return
  end
  for _, o in ipairs(a.overlaps) do
    say("|cffffd100" .. T(o.label) .. "|r: " .. table.concat(o.addons, ", "))
  end
  say(T("same job twice: keep one per line (Leatrix Plus / ElvUI only clash if that option is on)."))
end

-- "/scout help": what the addon is for and every command, for someone who never used it.
local HELP_LINES = {
  "TrailScout saves a snapshot of your character (quests, gear, bags, talents, friends) that an AI assistant or the offline tools can read to plan your next steps.",
  "/scout [question]: build the snapshot and open a box to copy a summary into an AI chat.",
  "/reload: writes the full snapshot to disk (the game only saves addon data on reload or logout).",
  "/whereis <npc | object | quest item | party member>: finds it, with an arrow (TomTom) and a link to see it on the map. /whereis quest finds the nearest quest item to pick up, /whereis map opens the map again, /whereis off clears the arrow. Needs Questie.",
  "/scout <shift-clicked item>: NEED or GREED verdict against what you wear.",
  "/scout weights: show or set the stat weights used for loot advice and tooltips.",
  "/scout abilities: lists what you have learned, each ability with its highest rank, and your skills with their level.",
  "/scout alerts [on|off]: warnings for bags, durability, talent points, and ammo and pet for hunters.",
  "/scout route [next|<n>|list|map <n>|path on/off|clear]: walk the loaded route, one TomTom waypoint per stop; list prints every stop, map <n> opens the world map on one and path chooses whether Shortest Path Forever shows the way. /scout import <TSR1 line>: load the route an AI chat gave you.",
  "/scout quests [xp|items|zone] [solo|group|dungeon|all] [level|high]: every quest you could pick up now, anywhere in the world, ordered by XP, by how much its reward improves your gear or by zone, with solo, group and dungeon quests told apart. Needs Questie.",
  "/scout share: sends the loaded route to your group; members with TrailScout take it with /scout share accept, everyone else sees the current stop in party chat.",
  "/scout ready: says in party chat what you are short of before a dungeon (gear, bags, supplies, drinks); members with TrailScout answer with theirs.",
  "/scout macro: writes a macro named Scout that targets, marks and attacks the mobs of your quests. /scout macro noattack only targets and marks; /scout macro off stops updating it. /scout macro add <name> puts a mob of your choice in it (your target when no name is given); /scout macro targets opens a window for the list.",
  "/scout addons: loaded addons that do the same job. /scout addons load: measures for 30 seconds which addons use the most memory and CPU, to find the one slowing the game; /scout addons copy opens the last report to copy. /scout addons errors: the Lua errors of every addon this session.",
  "/scout config: a window with every switch and the full help (also on the minimap button).",
  "Privacy: the snapshot and the copy box include names of party members, friends, guild and communities. It stays on your computer until you paste or share it.",
}

local function helpCommand()
  for _, line in ipairs(HELP_LINES) do say(T(line)) end
  -- Questie and TomTom are optional: only /whereis uses them. Say which ones are loaded.
  local function status(loaded) return loaded and T("loaded") or T("not installed or disabled") end
  say(string.format(T("Optional addons, only needed for /whereis: Questie %s, TomTom %s."),
    status(QuestieLoader ~= nil), status(TomTom ~= nil)))
  if not hasWeights() then say(T(NO_WEIGHTS_HELP)) end
end

-- "/scout weights": show, set ("agi=2.3 sta=0.7") or reset the stat weights of this character.
local WEIGHTS_USAGE = "usage: /scout weights agi=2.3 sta=0.7 ... | /scout weights healer (or tank, melee, caster, ranged: the roles your class has) | /scout weights reset. Stats: %s. dps is melee weapon DPS, rdps is ranged weapon DPS, crit and hit are per 1%%."

local function weightsCommand(arg)
  local h = history()
  local statList = table.concat(WEIGHT_STATS, ", ")
  local roleKey = ROLE_ALIASES[arg] or arg
  local isRole = false
  for _, role in ipairs(CLASS_ROLES[playerClass()] or {}) do
    if role.key == roleKey then isRole = true end
  end
  if arg == "reset" then
    h.weights = nil
    say(T("stat weights reset to the class default."))
  elseif isRole then
    -- Picking a role drops the character's own numbers: the role's defaults are now in use.
    h.weightRole, h.weights = roleKey, nil
  elseif ROLE_LABELS[roleKey] then
    say(T("your class has no weights for that role."))
    return
  elseif arg ~= "" then
    local valid, parsed = {}, {}
    for _, stat in ipairs(WEIGHT_STATS) do valid[stat] = true end
    for stat, value in arg:gmatch("(%a%w*)%s*=%s*(-?[%d%.]+)") do
      if not valid[stat] then
        say(string.format(T("unknown stat \"%s\". Stats: %s."), stat, statList))
        return
      end
      parsed[stat] = tonumber(value)
    end
    if not next(parsed) then
      say(string.format(T(WEIGHTS_USAGE), statList))
      return
    end
    -- New values are merged over the weights already in use, so one stat can be tuned alone.
    local merged = {}
    for stat, value in pairs(activeWeights() or {}) do merged[stat] = value end
    for stat, value in pairs(parsed) do merged[stat] = value end
    h.weights = merged
    say(T("stat weights saved for this character."))
  end
  local weights = activeWeights()
  local parts = {}
  for _, stat in ipairs(WEIGHT_STATS) do
    if weights and weights[stat] then parts[#parts + 1] = stat .. "=" .. weights[stat] end
  end
  say(string.format(T("stat weights (%s): %s"), weightsSourceText(), #parts > 0 and table.concat(parts, " ") or "-"))
  if arg == "" then say(string.format(T(WEIGHTS_USAGE), statList)) end
end

-- One line on the first login of each character, pointing at the help.
welcome = function()
  local h = history()
  if h.welcomed then return end
  h.welcomed = true
  say(T("loaded. Type /scout help to see what it does."))
end

----------------------------------------------------------------------------------------
-- "/scout quests": every quest this character could pick up right now, anywhere in the
-- world, to choose what is worth the trip. Questie knows which quests are open (chains,
-- class, reputation, profession) and what they pay in XP at this level; the game says which
-- ones are group, dungeon or raid quests and, for the quests it holds data for, what they
-- reward. A reward is scored like any other item, against what is worn.
----------------------------------------------------------------------------------------

do  -- one scope: the file is close to Lua's limit of 200 top-level locals
local survey = { sort = "xp", show = { solo = true, group = true, dungeon = true },
                 ROWS = 200,   -- quests listed at most, and asked of the game per survey
                 nearLevel = true,  -- leave out quests more than ABOVE levels over the character
                 ABOVE = 3,
                 HIGH_ASKED = 100,  -- hidden quests above that level the game is asked about
                 requested = {}, missing = {}, picked = {} }
session.survey = survey

-- Questie's quest tags (QuestieDB.questTagIds) by what the quest takes.
local TAG_KINDS = { [1] = "group", [81] = "dungeon", [85] = "dungeon", [62] = "raid", [88] = "raid", [89] = "raid", [41] = "pvp" }
survey.KINDS = { solo = "Solo", group = "Group", dungeon = "Dungeon", raid = "Raid" }
survey.SORTS = { "xp", "items", "zone" }

-- True when an objective can only be met on elite mobs: an elite to kill, or an item that
-- nothing but elites drop. Many quests like that carry no group tag.
local function needsElite(db, questID)
  for _, group in ipairs(questTargets(db, questID)) do
    local elites, others = 0, 0
    for _, entry in ipairs(group) do
      local rank = entry.kind == "npc" and db.QueryNPCSingle and try(db.QueryNPCSingle, entry.id, "rank")
      if type(rank) == "number" and rank >= 1 and rank <= 3 then elites = elites + 1 else others = others + 1 end
    end
    if elites > 0 and others == 0 then return true end
  end
  return false
end

-- "solo", "group", "dungeon", "raid" or "pvp".
function survey.kind(db, questID)
  local tag = db.GetQuestTagInfo and try(db.GetQuestTagInfo, questID)
  if TAG_KINDS[tag] then return TAG_KINDS[tag] end
  local zone = try(db.QueryQuestSingle, questID, "zoneOrSort")
  local zoneDB = questieModule("ZoneDB")
  if type(zone) == "number" and zone > 0 and zoneDB and try(zoneDB.IsDungeonZone, zone) then return "dungeon" end
  return needsElite(db, questID) and "group" or "solo"
end

-- Asks the game about a quest, once. The quest list comes from Questie's database, which
-- can be behind Forever; the server's own answer is the check on it.
function survey.ask(questID)
  if survey.requested[questID] or not (C_QuestLog and C_QuestLog.RequestLoadQuestByID) then return end
  survey.requested[questID] = true
  try(C_QuestLog.RequestLoadQuestByID, questID)
end

-- QUEST_DATA_LOAD_RESULT: the server answered. A failure means it has no such quest.
function survey.loaded(questID, success)
  if type(questID) ~= "number" or not survey.requested[questID] then return end
  survey.missing[questID] = (success == false) or nil
  for _, e in ipairs(survey.list or {}) do
    if e.id == questID then e.missing = survey.missing[questID] end
  end
end

-- True once the game itself has this quest: its title came from the server or the cache.
function survey.confirmed(questID)
  if not C_QuestLog then return false end
  local title = try(C_QuestLog.GetTitleForQuestID, questID)
  if type(title) ~= "string" then title = try(C_QuestLog.GetQuestInfo, questID) end
  return type(title) == "string" and title ~= ""
end

-- { [questID] = { itemID, ... } }: what each quest rewards by the quest database, whose item
-- table lists the quests that reward each item. Built once, a slice per frame (the table
-- has some 24,000 items); nil until it is ready, and the list is read again when it is.
survey.INDEX_SLICE = 4000
survey.DB_SCORED = 100  -- quests scored from the database's rewards in one pass
function survey.rewardIndex()
  if survey.index or survey.indexing then return survey.index end
  local db = questieModule("QuestieDB")
  if not (db and type(db.ItemPointers) == "table" and db.QueryItemSingle) then return nil end
  local ids = {}
  for id in pairs(db.ItemPointers) do
    if type(id) == "number" then ids[#ids + 1] = id end
  end
  local index, at = {}, 0
  survey.indexing = true
  local function slice()
    local stop = C_Timer and math.min(at + survey.INDEX_SLICE, #ids) or #ids
    for i = at + 1, stop do
      local quests = try(db.QueryItemSingle, ids[i], "questRewards")
      for _, questID in pairs(type(quests) == "table" and quests or {}) do
        if type(questID) == "number" then
          index[questID] = index[questID] or {}
          table.insert(index[questID], ids[i])
        end
      end
    end
    at = stop
    if at < #ids then
      C_Timer.After(0, slice)
      return
    end
    survey.index, survey.indexing = index, nil
    if survey.list then survey.refill() end
    if survey.onUpdate then survey.onUpdate() end
  end
  slice()
  return survey.index
end

-- The reward items of a quest, choices first: { { id =, name = }, ... }. What the game holds
-- comes first; while it has not been told, the quest database's list stands in, marked
-- `fromDB`. Empty when neither knows, nil on a client that cannot be asked about a quest
-- outside the log and has no database list for it.
function survey.rewards(questID)
  local items
  if C_QuestLog and C_QuestLog.RequestLoadQuestByID and GetNumQuestLogChoices and GetQuestLogChoiceInfo then
    items = {}
    for _, source in ipairs({ { GetNumQuestLogChoices, GetQuestLogChoiceInfo }, { GetNumQuestLogRewards, GetQuestLogRewardInfo } }) do
      local count = try(source[1], questID)
      for i = 1, type(count) == "number" and count or 0 do
        local name, _, _, _, _, itemID = try(source[2], i, questID)
        if type(itemID) == "number" or type(name) == "string" then
          items[#items + 1] = { id = type(itemID) == "number" and itemID or nil, name = type(name) == "string" and name or nil }
        end
      end
    end
  end
  local ids = (not items or #items == 0) and survey.rewardIndex() and survey.index[questID]
  if ids then
    local db = questieModule("QuestieDB")
    items = { fromDB = true }
    for _, id in ipairs(ids) do
      local name = db and db.QueryItemSingle and try(db.QueryItemSingle, id, "name")
      items[#items + 1] = { id = id, name = type(name) == "string" and name or nil }
    end
  end
  return items
end

-- The reward that improves the character most: { delta =, name = }, or nil when none does.
-- Second result: true while an item is not in the client's cache yet.
function survey.bestReward(items)
  local best, pending
  for _, item in ipairs(items or {}) do
    local e = evaluateItem(item.id and ("item:" .. item.id) or item.name)
    if not e then
      pending = true
    elseif e.delta and e.delta > 0.5 and not e.equipped and (not best or e.delta > best.delta) then
      local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
      best = { delta = e.delta, name = item.name or (item.id and try(getInfo, "item:" .. item.id)) or "?" }
    end
  end
  return best, pending
end

-- Asks the game about the quests with the most XP and reads what it has answered so far:
-- whether it knows the quest, and what it rewards. The rest stay unknown.
function survey.fillRewards()
  local pending = false
  -- The rows on screen are the ones asked about: with a filter on they are not the first of
  -- the whole list, and a row never asked about stayed unconfirmed.
  for i, e in ipairs(survey.view()) do
    if i > survey.ROWS then break end
    survey.ask(e.id)
    e.confirmed = survey.confirmed(e.id)
    e.missing = survey.missing[e.id]
    survey.gameLevel(e)
    if not e.confirmed and not e.missing and survey.requested[e.id] then pending = true end
    e.items = survey.rewards(e.id)
    local best, waiting = survey.bestReward(e.items)
    e.best, e.waiting = best, waiting
    if waiting or (e.items and #e.items == 0) then pending = true end
  end
  -- The rest of the list is not asked of the server. What the quest database says those
  -- quests reward is scored a batch at a time, so the "Reward" order ranks the whole list.
  local scored = 0
  for _, e in ipairs(survey.index and survey.list or {}) do
    if survey.index[e.id] and (e.waiting or not e.items or #e.items == 0) then
      if scored >= survey.DB_SCORED then
        pending = true
        break
      end
      scored = scored + 1
      e.items = survey.rewards(e.id)
      e.best, e.waiting = survey.bestReward(e.items)
      if e.waiting then pending = true end
    end
  end
  -- Quests hidden for their level are asked about too, the best paid first: one the database
  -- places far above the character may be within reach by the game's own level.
  local asked = 0
  for _, e in ipairs(survey.nearLevel and survey.list or {}) do
    if asked >= survey.HIGH_ASKED then break end
    if survey.tooHigh(e) then
      asked = asked + 1
      survey.ask(e.id)
      e.confirmed = survey.confirmed(e.id)
      e.missing = survey.missing[e.id]
      survey.gameLevel(e)
    end
  end
  return pending
end

-- The quest database is Classic's with corrections and has levels Forever changed; once the
-- game holds the quest, its own level is the one shown and filtered by.
function survey.gameLevel(e)
  local real = e.confirmed and C_QuestLog and C_QuestLog.GetQuestDifficultyLevel
    and try(C_QuestLog.GetQuestDifficultyLevel, e.id)
  if type(real) == "number" and real > 0 and real ~= e.level then
    e.dbLevel = e.dbLevel or e.level
    e.level = real
  end
end

-- One quest of the survey: where it starts, what it pays and what it takes.
local function entry(db, xpModule, questID, level, required, kind)
  local starters = try(db.QueryQuestSingle, questID, "startedBy")
  local sources = {}
  if type(starters) == "table" then
    for _, id in pairs(type(starters[1]) == "table" and starters[1] or {}) do sources[#sources + 1] = questieEntry(db, "npc", id) end
    for _, id in pairs(type(starters[2]) == "table" and starters[2] or {}) do sources[#sources + 1] = questieEntry(db, "object", id) end
  end
  local point = spawnPoint(sources)
  local info = point and C_Map and try(C_Map.GetMapInfo, point.m)
  local xp = xpModule and try(xpModule.GetQuestLogRewardXP, xpModule, questID, false)
  return { id = questID, title = questTitle(db, questID), level = level, required = required, kind = kind,
           xp = type(xp) == "number" and xp or 0, point = point, zone = info and info.name or nil }
end

-- True for a quest with nothing to kill, use or collect: all it does is send the character
-- on to the next one.
function survey.leadIn(db, questID)
  local objectives = try(db.QueryQuestSingle, questID, "objectives")
  if type(objectives) ~= "table" then return true end
  for _, group in pairs(objectives) do
    if type(group) == "table" and next(group) ~= nil then return false end
  end
  return true
end

-- Surveys the whole quest database. Returns the list, most XP first, or nil without Questie.
function survey.build()
  local db = questieModule("QuestieDB")
  if not (db and db.QuestPointers and db.QueryQuestSingle and db.IsDoable) then
    survey.list = nil
    return nil
  end
  local xpModule = questieModule("QuestXP")
  local level = UnitLevel("player") or 1
  -- A quest further below the character than this is gray: it pays next to nothing.
  local range = (C_QuestLog and try(C_QuestLog.GetTrivialRange)) or try(GetQuestGreenRange) or 8
  local have = {}
  for _, q in ipairs(session.questLog()) do if q.id then have[q.id] = true end end
  -- A quest that only leads to one already done or in the log is a trip for nothing. Questie
  -- hides the ones it has marked as such; the rest are found here, from the chain itself:
  -- any of several quests opens the next one, and the ones not taken stay "available". Only
  -- a quest with no objective of its own is dropped: one with work in it still pays for it.
  local past, behind = {}, {}
  for id in pairs(have) do past[id] = true end
  for _, id in ipairs(try(getCompletedQuests) or {}) do past[id] = true end
  for id in pairs(past) do
    local before = try(db.QueryQuestSingle, id, "preQuestSingle")
    for _, pre in pairs(type(before) == "table" and before or {}) do
      if type(pre) == "number" then behind[pre] = true end
    end
  end
  local list = {}
  for id in pairs(db.QuestPointers) do
    local questLevel = not have[id] and try(db.QueryQuestSingle, id, "questLevel")
    if type(questLevel) == "number" then
      local required = try(db.QueryQuestSingle, id, "requiredLevel")
      required = type(required) == "number" and required or 0
      local maxLevel = try(db.QueryQuestSingle, id, "requiredMaxLevel")
      if questLevel == -1 then questLevel = math.max(level, required) end  -- scales with the character
      if required <= level and questLevel >= level - range
         and not (type(maxLevel) == "number" and maxLevel > 0 and level > maxLevel)
         and try(db.IsDoable, id) == true and not try(db.IsRepeatable, id) then
        local kind = survey.kind(db, id)
        local nextQuest = try(db.QueryQuestSingle, id, "nextQuestInChain")
        -- Battleground quests are left out: they are not a place to go and pick up XP.
        local passed = (behind[id] or (type(nextQuest) == "number" and past[nextQuest])) and survey.leadIn(db, id)
        if kind ~= "pvp" and not passed then list[#list + 1] = entry(db, xpModule, id, questLevel, required, kind) end
      end
    end
  end
  table.sort(list, function(a, b)
    if a.xp ~= b.xp then return a.xp > b.xp end
    return a.id < b.id
  end)
  survey.list = list
  -- A ticked quest that is no longer open (picked up, or closed by another) is let go.
  local open = {}
  for _, e in ipairs(list) do open[e.id] = true end
  for id in pairs(survey.picked) do
    if not open[id] then survey.picked[id] = nil end
  end
  survey.rewardIndex()
  survey.refill()
  return list
end

-- Asks the game about the rows now in view and reads its answers. Reward data arrives from
-- the server a moment after it is asked for, so it is read again a few times. Run after a
-- survey, and again when a filter or the order changes what is in view.
function survey.refill()
  local list = survey.list
  if not list then return end
  survey.run = (survey.run or 0) + 1
  local run = survey.run
  local function later(attempt)
    if survey.list ~= list or survey.run ~= run then return end
    local pending = survey.fillRewards()
    if survey.onUpdate then survey.onUpdate() end
    if pending and attempt < 3 and C_Timer then C_Timer.After(2, function() later(attempt + 1) end) end
  end
  if survey.fillRewards() and C_Timer then C_Timer.After(2, function() later(1) end) end
end

-- The surveyed quests the filters let through, in the chosen order.
-- True for a quest too far above the character to do now. Ordered by XP those came first,
-- ahead of everything that can be done.
function survey.tooHigh(e)
  return (e.level or 0) > (UnitLevel("player") or 0) + survey.ABOVE
end

function survey.view()
  local out = {}
  for _, e in ipairs(survey.list or {}) do
    if survey.show[e.kind == "raid" and "dungeon" or e.kind] and not (survey.nearLevel and survey.tooHigh(e)) then
      out[#out + 1] = e
    end
  end
  -- A quest the game says it does not have goes last in every order.
  local function byXp(a, b)
    if (a.missing == true) ~= (b.missing == true) then return b.missing == true end
    if a.xp ~= b.xp then return a.xp > b.xp end
    return a.id < b.id
  end
  if survey.sort == "items" then
    table.sort(out, function(a, b)
      if (a.missing == true) ~= (b.missing == true) then return b.missing == true end
      local da, db = a.best and a.best.delta or 0, b.best and b.best.delta or 0
      if da ~= db then return da > db end
      return byXp(a, b)
    end)
  elseif survey.sort == "zone" then
    table.sort(out, function(a, b)
      if (a.missing == true) ~= (b.missing == true) then return b.missing == true end
      if (a.zone or "~") ~= (b.zone or "~") then return (a.zone or "~") < (b.zone or "~") end
      return byXp(a, b)
    end)
  else
    table.sort(out, byXp)
  end
  return out
end

-- What the reward column says: the gain of the best reward, "-" when the rewards are known
-- and none is better than what is worn, "?" when the game has not said what the quest gives.
function survey.rewardText(e)
  if e.best then return string.format("|cff40ff40+%.1f|r %s", e.best.delta, e.best.name) end
  if e.items and #e.items > 0 then return "|cff9d9d9d-|r" end
  return "|cff9d9d9d?|r"
end

-- "/scout quests [xp|items|zone] [solo|group|dungeon|all] [level|high]": the order, one kind
-- only, and with or without the quests well above the character.
local WORDS = { xp = "xp", items = "items", item = "items", objetos = "items", zone = "zone", zona = "zone",
                solo = "solo", group = "group", grupo = "group", elite = "group", dungeon = "dungeon",
                calabozo = "dungeon", mazmorra = "dungeon", all = "all", todo = "all", todas = "all",
                level = "level", nivel = "level", high = "high", altas = "high", alto = "high" }
function survey.set(arg)
  for word in tostring(arg or ""):gmatch("%S+") do
    local what = WORDS[fold(word)]
    if what == "xp" or what == "items" or what == "zone" then
      survey.sort = what
    elseif what == "all" then
      survey.show = { solo = true, group = true, dungeon = true }
    elseif what == "level" or what == "high" then
      survey.nearLevel = what == "level"
    elseif what then
      survey.show = { [what] = true }
    end
  end
end

-- A mark for the list: the game knows the quest, the game has no such quest, or no answer.
function survey.mark(e)
  if e.missing then return "|TInterface\\RaidFrame\\ReadyCheck-NotReady:12|t" end
  if e.confirmed then return "|TInterface\\RaidFrame\\ReadyCheck-Ready:12|t" end
  return "|TInterface\\RaidFrame\\ReadyCheck-Waiting:12|t"
end

-- One line of plain text per quest, for an AI chat: everything the list shows, plus the
-- place to pick it up as a map number and coordinates a route line can use.
function survey.line(e)
  local parts = { string.format("Q%d %s", e.id, e.title),
    string.format(T("level %d (from %d)"), e.level, e.required),
    e.xp > 0 and (e.xp .. " XP") or "? XP", T(survey.KINDS[e.kind]) }
  if e.point then
    parts[#parts + 1] = string.format(T("starts at %s, map %d %.1f %.1f (%s)"), e.point.name, e.point.m, e.point.x, e.point.y, e.zone or "?")
  else
    parts[#parts + 1] = T("start place unknown")
  end
  if e.best then
    parts[#parts + 1] = string.format(T("reward better than my gear: %s (+%.1f)"), e.best.name, e.best.delta)
  elseif e.items and #e.items > 0 then
    parts[#parts + 1] = T("no reward better than my gear")
  else
    parts[#parts + 1] = T("rewards unknown")
  end
  parts[#parts + 1] = e.missing and T("the game does not know this quest, it may be gone")
    or e.confirmed and T("the game knows this quest") or T("from the quest database only, not confirmed by the game")
  return table.concat(parts, "; ")
end

survey.QUESTION = "I want to pick up and do the quests listed below, which I do not have yet. Tell me which are worth the trip and in what order, fitting them in with the quests already in my log, and say which ones need a group. Explain it briefly, then end with ONE line I can paste into the game, in this exact form: TSR1; route name; at 1424 63.8 35.6 Pick up Quest name; q123; t123. at = a place by its map number and coordinates (use the ones given for each quest to pick it up), q123 = go do quest 123, t123 = turn it in."

-- The question for an AI chat with the ticked quests under it; nil when none is ticked.
function survey.question()
  local lines = {}
  for _, e in ipairs(survey.list and survey.view() or {}) do
    if survey.picked[e.id] then lines[#lines + 1] = survey.line(e) end
  end
  if #lines == 0 then return nil end
  return T(survey.QUESTION) .. "\n" .. table.concat(lines, "\n")
end

-- Points the arrow at where a quest starts and says it in chat, with a [Show on map] link;
-- onMap opens the world map on that zone right away.
function survey.go(e, onMap)
  if not e.point then
    say(share.startLine(e.id))
    return
  end
  lastWhere = { mapID = e.point.m, x = e.point.x, y = e.point.y, name = e.title }
  say(share.startLine(e.id) .. " " .. mapLink())
  if TomTom and TomTom.AddWaypoint then
    clearArrow()
    setArrow(e.point.m, e.point.x, e.point.y, e.title, true)
  end
  if onMap then showOnMap() end
end
end

-- Settings and help window ("/scout config", or the minimap button). Everything the addon
-- does is explained on the Help page, and every switch is on the Settings page.
local command  -- defined below; the window's buttons call it
local optionsFrame, minimapButton
local updateMinimapButton, updateFloatButton

-- Settings page switches, top to bottom. "alerts" is the master switch kept by
-- "/scout alerts on|off"; the others are setting() keys.
local OPTION_CHECKS = {
  { key = "alerts", label = "Reminders (master switch)" },
  { key = "alert_bags", label = "Bags almost full", indent = true },
  { key = "alert_durability", label = "Gear about to break", indent = true },
  { key = "alert_talents", label = "Unspent talent points", indent = true },
  { key = "alert_quests", label = "Quest log almost full", indent = true },
  { key = "alert_ammo", label = "Low ammo or class supplies (shards, reagents)", indent = true },
  { key = "alert_buffs", label = "Class buff, weapon imbue or shield missing", indent = true },
  { key = "alert_pet", label = "Pet dead, missing or unhappy (hunters)", indent = true },
  { key = "alert_cultivation", label = "Cultivation ready with an herb next to you (tauren; needs the loot arrow)", indent = true },
  { key = "lootAdvice", label = "NEED / GREED advice when a loot roll starts (chat and roll window)" },
  { key = "tooltip", label = "Score line on gear tooltips" },
  { key = "lootIcon", label = "Arrow and icon on the nearest corpse with loot (the interact key loots it)" },
  { key = "minimap", label = "Minimap button" },
  { key = "floating", label = "Floating button (drag it anywhere on screen)" },
  { key = "routeBar", label = "Route buttons under the floating button", indent = true },
}

-- Help page: one entry per feature, title then explanation.
local HELP_TOPICS = {
  { "What TrailScout is for",
    "It takes a snapshot of your character (quests with progress, gear, bags, talents, professions, party and friends online) so an AI assistant can plan your next steps with you. It never plays for you: it only reads what any addon can read and shows you information." },
  { "Ask an AI about your character",
    "/scout opens a box with a summary of your character. Press Ctrl+C and paste it into any AI chat with your question. /scout <question> puts the question inside the summary. /reload writes the full snapshot to disk for the offline tools; the game only saves addon data on reload or logout." },
  { "Find NPCs, objects and party members",
    "/whereis <name> finds the nearest NPC or world object with that name: how far it is, an arrow to it and a [Show on map] link. /whereis <party member> follows them, and the name of an item an open quest asks for points at what it comes from (/whereis quest: the nearest of them all). /whereis alone uses your target, /whereis map opens the map again and /whereis off removes the arrow. Needs Questie; TomTom adds the arrow." },
  { "Routes",
    "/scout route walks a route stop by stop with waypoints. At a quest stop it tells you that you arrived and waits: type /scout route next when you are done. /scout route <number> jumps to a stop, /scout route list prints every stop, /scout route map <number> opens the world map on a stop and /scout route clear removes the route. A reload resumes where you were. To get a route, press \"Plan a route for me\" on the Start page, ask your AI chat and paste the TSR1 line it answers with; the offline tools can make one too. Needs TomTom, and Questie to place quest stops." },
  { "Loot advice",
    "When a loot roll starts, chat says NEED or GREED for you, and every gear tooltip gets a line with how much better or worse the item is than what you wear. /scout <shift-clicked item> checks any item. It works from stat weights. Every class comes with a set for each of its roles (damage, healer, tank): pick yours with the buttons on the Settings page or /scout weights healer. They are TrailScout's estimates for leveling, so tune them there or with /scout weights whenever you know better." },
  { "Reminders",
    "A warning on screen and a sound when your bags are almost full, your gear is about to break or you have a talent point to spend. Hunters also get low ammo and a dead, missing or unhappy pet. Each reminder repeats every five minutes while it lasts and can be switched off on the Settings page." },
  { "What is saved, and privacy",
    "The snapshot also keeps your XP pace, deaths, dungeon runs, known flight paths, recipes and where you accepted each quest. It includes the names of your party members, friends, guild and communities. Everything stays on your computer until you paste or share it: the addon cannot use the internet." },
  { "Playing in a group",
    "/scout share sends the loaded route to your party: members with TrailScout take it with /scout share accept, everyone else reads the current stop in party chat. /scout ready says in party chat what you are short of before a dungeon. When sharing a quest fails because the other player is missing an earlier one, chat says which quest that is and where its chain starts." },
  { "The Scout macro",
    "/scout macro writes a macro named Scout that targets the mobs of your open quests near you, marks the one it finds and attacks. Drag it to a bar once: it keeps itself up to date as your quests and position change. /scout macro noattack only targets and marks, /scout macro off stops updating it." },
  { "Your abilities, and a slow game",
    "The Tools page of this window has a button for each of these, and shows the answer in a box you can copy. /scout abilities lists what you have learned: each ability with its highest rank, and your professions with their level. /scout addons load watches every addon for 30 seconds and ranks them by what they cost, to find the one slowing the game; /scout addons copy opens the last report to paste to someone. /scout addons errors lists the Lua errors each addon raised this session: one that keeps failing slows the game too." },
  { "Other addons",
    "Questie and TomTom are optional and only used by /whereis and /scout route. /scout addons lists addons you have that do the same job twice. The offline tools can also read Syndicator (bank and mail) and Auctionator (prices)." },
}

-- Create a frame from a template when the client has it, plain otherwise.
local function make(frameType, name, parent, template)
  if template then
    local ok, created = pcall(CreateFrame, frameType, name, parent, template)
    if ok and created then return created end
  end
  return CreateFrame(frameType, name, parent)
end

-- An icon over the nearest corpse with loot. Addons are not told where a mob is, so nothing
-- can point at a far corpse; the client's own soft targeting marks the near one and loots it with the
-- "Interact with Target" key. It is off unless the player ticks it, and the values the
-- client had before are kept in TrailScoutHistory.lootIconSaved and put back when unticked.
-- By default the client only picks what is right in front of the player and in reach: the
-- range, the arc (2 = all around) and "only in range" (0 = before reaching it) widen that, so
-- a corpse a few steps away or behind is marked too.
session.LOOT_ICON_CVARS = { SoftTargetInteract = "3", SoftTargetIconInteract = "1", SoftTargetLowPriorityIcons = "1",
  SoftTargetInteractRange = "25", SoftTargetInteractArc = "2", SoftTargetInteractOnlyInRange = "0" }

-- Sets every managed value that is not set yet, keeping what the client had. Also runs at
-- login, so a value added by a newer version reaches a player who ticked the box before.
function session.lootIconSet()
  local get = GetCVar or (C_CVar and C_CVar.GetCVar)
  local set = SetCVar or (C_CVar and C_CVar.SetCVar)
  if not (get and set) or (InCombatLockdown and InCombatLockdown()) then return false end
  local h = history()
  h.lootIconSaved = h.lootIconSaved or {}
  for cvar, value in pairs(session.LOOT_ICON_CVARS) do
    local now = try(get, cvar)
    if h.lootIconSaved[cvar] == nil and now ~= nil then
      h.lootIconSaved[cvar] = tostring(now)
      if tostring(now) ~= value then pcall(set, cvar, value) end
    end
  end
  return true
end

function session.lootIconOn()
  local s = TrailScoutHistory and TrailScoutHistory.settings
  return type(s) == "table" and s.lootIcon == true
end

-- The loot arrow turns on the game's interact key, a setting all characters of the account
-- share. With no key bound to it the client shows its own notice at every login, on every
-- character: say once what that notice is and where the key is set.
function session.interactKeyHint()
  if type(GetBindingKey) ~= "function" then return false end
  local get = GetCVar or (C_CVar and C_CVar.GetCVar)
  local on = session.lootIconOn() or (get and tostring(try(get, "SoftTargetInteract") or "0") ~= "0")
  if not on or try(GetBindingKey, "INTERACTTARGET") then return false end
  local name = type(BINDING_NAME_INTERACTTARGET) == "string" and BINDING_NAME_INTERACTTARGET or "Interact With Target"
  say(string.format(T("The loot arrow uses the game's interact key and no key is set for it: the game shows its own notice at every login, on every character, until \"%s\" has a key (game menu, Options, Controls). With a key you also loot the marked corpse without clicking."), name))
  return true
end

function session.setLootIcon(on)
  local get = GetCVar or (C_CVar and C_CVar.GetCVar)
  local set = SetCVar or (C_CVar and C_CVar.SetCVar)
  if not (get and set) then
    say(T("This client does not let addons change that setting."))
    return false
  end
  if InCombatLockdown and InCombatLockdown() then
    say(T("That setting cannot be changed in combat; try again after the fight."))
    return false
  end
  local h = history()
  if on then
    session.lootIconSet()
    say(T("The nearest corpse with loot now gets an arrow and an icon when you are near. Give a key to Interact with Target in the game's key bindings to loot without clicking."))
    session.interactKeyHint()
  else
    -- A value the player changed meanwhile is theirs: only ours goes back.
    for cvar, value in pairs(session.LOOT_ICON_CVARS) do
      local was = h.lootIconSaved and h.lootIconSaved[cvar]
      if was and was ~= "" and tostring(try(get, cvar)) == value then pcall(set, cvar, was) end
    end
    h.lootIconSaved = nil
    say(T("Loot icon off: the game's settings are back as they were."))
  end
  setSetting("lootIcon", on)
  session.lootArrowApply()
  return true
end

-- A bouncing arrow over that corpse, for when the game's sparkles are not enough. An addon
-- cannot draw in the world, but it can hang a frame on a nameplate, and the client gives its
-- soft-interact target one while SoftTargetNameplateInteract is on. That setting is only
-- switched on while the target is a corpse and the player is out of combat (it cannot change
-- in combat, and left on it would put a nameplate on every NPC walked past), and it goes
-- back to what the player had (TrailScoutHistory.lootArrowWas) as soon as the corpse is gone.
session.lootArrow = { unit = "softinteract", cvar = "SoftTargetNameplateInteract", size = 44,
  events = { "PLAYER_SOFT_INTERACT_CHANGED", "NAME_PLATE_UNIT_ADDED", "NAME_PLATE_UNIT_REMOVED",
             "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED" } }

-- True when the thing the client would interact with is a corpse (loot or skin), not a
-- vendor, a chest or a dead player.
function session.lootArrowWanted()
  local unit = session.lootArrow.unit
  return session.lootIconOn() and try(UnitExists, unit) == true and try(UnitIsDead, unit) == true
    and try(UnitIsPlayer, unit) ~= true
end

function session.lootArrowGate(open)
  local a = session.lootArrow
  if a.gate == open or (InCombatLockdown and InCombatLockdown()) then return end
  local get = GetCVar or (C_CVar and C_CVar.GetCVar)
  local set = SetCVar or (C_CVar and C_CVar.SetCVar)
  local now = get and try(get, a.cvar)
  if not set or now == nil then return end  -- a client without that setting: no arrow
  local h = history()
  if open and h.lootArrowWas == nil then h.lootArrowWas = tostring(now) end
  local want = open and "1" or h.lootArrowWas
  if want and tostring(now) ~= want then pcall(set, a.cvar, want) end
  if not open then h.lootArrowWas = nil end
  a.gate = open
end

function session.lootArrowHide()
  local a = session.lootArrow
  if not a.anchor then return end
  a.anchor = nil
  a.frame:SetScript("OnUpdate", nil)
  a.frame:Hide()
end

function session.lootArrowShow(plate)
  local a = session.lootArrow
  if a.anchor == plate then return end
  if not a.frame then
    a.frame = CreateFrame("Frame", nil, UIParent)
    a.frame:SetSize(a.size, a.size)
    a.texture = a.frame:CreateTexture(nil, "OVERLAY")
    a.texture:SetTexture("Interface\\AddOns\\TrailScout\\Arrow")
    a.texture:SetAllPoints(a.frame)
  end
  local f = a.frame
  f:SetParent(plate)
  -- A nameplate is drawn small and fades with distance: the arrow must not.
  if f.SetIgnoreParentScale then f:SetIgnoreParentScale(true) end
  if f.SetIgnoreParentAlpha then f:SetIgnoreParentAlpha(true) end
  f:SetFrameStrata("HIGH")
  a.anchor, a.clock = plate, 0
  f:SetScript("OnUpdate", function(self, elapsed)
    a.clock = a.clock + (elapsed or 0)
    self:ClearAllPoints()
    self:SetPoint("BOTTOM", plate, "TOP", 0, 4 + 12 * math.abs(math.sin(a.clock * 4)))
  end)
  f:ClearAllPoints()
  f:SetPoint("BOTTOM", plate, "TOP", 0, 4)
  f:Show()
end

function session.lootArrowUpdate()
  local a = session.lootArrow
  if not session.lootArrowWanted() then
    session.lootArrowGate(false)
    session.lootArrowHide()
    return
  end
  session.lootArrowGate(true)
  -- The nameplate may come a moment after the setting: NAME_PLATE_UNIT_ADDED runs this again.
  local plate = C_NamePlate and try(C_NamePlate.GetNamePlateForUnit, a.unit)
  if plate then session.lootArrowShow(plate) else session.lootArrowHide() end
end

-- Tauren on Forever have Cultivation (spell 20552): cast next to an herb, it grows a second
-- one that can be picked whatever the Herbalism skill. The client's soft-interact target is
-- how the addon knows an herb is at hand, so this works only while the loot icon is on.
-- Herb nodes by their object id (Classic's, the same in the quest database for Forever); a
-- node Forever added is known by its name, which is the name of the herb it gives.
session.CULTIVATION = 20552
session.HERB_OBJECTS = {}
for _, id in ipairs({ 1617, 1618, 1619, 1620, 1621, 1622, 1623, 1624, 1628, 2041, 2042, 2043, 2044, 2045,
                      2046, 2866, 3724, 3725, 3726, 3727, 3729, 3730, 142140, 142141, 142142, 142143,
                      142144, 142145, 176583, 176584, 176586, 176587, 176588, 176589 }) do
  session.HERB_OBJECTS[id] = true
end

-- Name and GUID of the herb the client would interact with, nil when it is something else.
function session.softHerb()
  local unit = session.lootArrow.unit
  local guid = try(UnitGUID, unit)
  if type(guid) ~= "string" or not guid:find("^GameObject%-") then return nil end
  local name = try(UnitName, unit)
  local entry = tonumber(guid:match("^GameObject%-[^-]*%-[^-]*%-[^-]*%-[^-]*%-(%d+)%-"))
  if entry and session.HERB_OBJECTS[entry] then return name or "?", guid end
  if name then
    local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    local classID, subClassID = select(12, try(getInfo, name))
    if classID == 7 and subClassID == 9 then return name, guid end  -- trade goods, herb
  end
  return nil
end

-- True when the character knows the spell and it is off cooldown.
function session.spellReady(id)
  local known = (IsPlayerSpell and try(IsPlayerSpell, id)) or (IsSpellKnown and try(IsSpellKnown, id))
  if not known then return false end
  local duration
  if C_Spell and C_Spell.GetSpellCooldown then
    local c = try(C_Spell.GetSpellCooldown, id)
    duration = type(c) == "table" and c.duration or nil
  elseif GetSpellCooldown then
    duration = select(2, try(GetSpellCooldown, id))
  end
  return not (tonumber(duration) and tonumber(duration) > 1.5)  -- longer than the global cooldown
end

-- Said once per herb node, on screen and in chat.
function remind.cultivation()
  if not setting("alert_cultivation") then return end
  local herb, guid = session.softHerb()
  if not herb or guid == session.cultivationSaid then return end
  if not session.spellReady(session.CULTIVATION) then return end
  session.cultivationSaid = guid
  local text = string.format(T("%s is ready: use it next to this %s for a second herb."),
    spellName(session.CULTIVATION) or "Cultivation", herb)
  if UIErrorsFrame and UIErrorsFrame.AddMessage then pcall(UIErrorsFrame.AddMessage, UIErrorsFrame, text, 1, 0.82, 0) end
  say(text)
end

-- Listens only while the loot icon is switched on.
function session.lootArrowApply()
  local a = session.lootArrow
  if not a.listener then
    a.listener = CreateFrame("Frame")
    a.listener:SetScript("OnEvent", function(_, event)
      if event == "PLAYER_REGEN_DISABLED" then
        -- Last moment the setting can change: without this every mob killed in the fight
        -- would keep an empty nameplate.
        session.lootArrowGate(false)
        session.lootArrowHide()
        return
      end
      session.lootArrowUpdate()
      if event == "PLAYER_SOFT_INTERACT_CHANGED" then pcall(remind.cultivation) end
    end)
  end
  if session.lootIconOn() then session.lootIconSet() end
  for _, event in ipairs(a.events) do
    if session.lootIconOn() then pcall(a.listener.RegisterEvent, a.listener, event)
    else pcall(a.listener.UnregisterEvent, a.listener, event) end
  end
  session.lootArrowUpdate()
end

local function optionValue(key)
  if key == "alerts" then return alertSettings().enabled and true or false end
  if key == "lootIcon" then return session.lootIconOn() end
  return setting(key)
end

local function setOption(key, value)
  if key == "lootIcon" then
    session.setLootIcon(value)
    return
  end
  if key == "alerts" then
    alertSettings().enabled = value and true or false
  else
    setSetting(key, value)
  end
  -- A reminder switched back on should be able to fire right away.
  for k in pairs(alertState) do alertState[k] = nil end
  if key == "minimap" and updateMinimapButton then updateMinimapButton() end
  if (key == "floating" or key == "routeBar") and updateFloatButton then updateFloatButton() end
  if value then scheduleAlerts() end
end

local function weightsText()
  local weights = activeWeights()
  local parts = {}
  for _, stat in ipairs(WEIGHT_STATS) do
    if weights and weights[stat] then parts[#parts + 1] = stat .. "=" .. weights[stat] end
  end
  return table.concat(parts, " ")
end

local function helpText()
  local parts = {}
  for _, topic in ipairs(HELP_TOPICS) do
    parts[#parts + 1] = "|cffffd100" .. T(topic[1]) .. "|r\n" .. T(topic[2])
  end
  return table.concat(parts, "\n\n")
end

local function showOptionsPage(name)
  if name == "route" and optionsFrame.refreshRoute then optionsFrame.refreshRoute() end
  if name == "tools" and optionsFrame.showAbilities then optionsFrame.showAbilities() end
  if name == "quests" and optionsFrame.refreshQuests then optionsFrame.refreshQuests(true) end
  -- The quest list has more columns than the other pages have text: the window grows for it.
  optionsFrame:SetWidth(name == "quests" and 700 or 600)
  for pageName, page in pairs(optionsFrame.pages) do page:SetShown(pageName == name) end
  -- The tab of the page on show stays lit, so it is clear where you are.
  for tabName, tab in pairs(optionsFrame.tabs or {}) do
    tab.current = tabName == name
    if tab.current then tab:LockHighlight() else tab:UnlockHighlight() end
  end
  optionsFrame.page = name
end

-- Start page: the questions most players ask an AI, ready to copy. `label` is the button,
-- `question` what goes into the summary. Both are translated, so the AI is asked in the
-- player's language and answers in it.
local AI_QUESTIONS = {
  { label = "What should I do next?",
    question = "What should I do next? Give me the next steps in order." },
  { label = "Which quests do I do or skip?",
    question = "Which of my quests should I do now, and which should I skip or abandon? Say why." },
  { label = "Where do my talent points go?",
    question = "Where should I put my next talent points for my class and the way I am playing?" },
  { label = "What do I sell or keep?",
    question = "Looking at my bags, what should I sell and what should I keep?" },
  { label = "Is anything in my bags better?",
    question = "Is any gear in my bags better than what I am wearing?" },
  { label = "Plan a route for me",
    question = "Plan a route for my quests: the order to do them and where to turn each one in. Explain it briefly, then end with ONE line I can paste into the game, in this exact form: TSR1; route name; q123; t123; find Npc Name; at 1424 63.8 35.6 Place name. q123 = go do quest 123 and t123 = turn it in (123 is the number after Q in my summary; [OK] quests only need the turn-in), find = an NPC or object by its exact name, at = a place by the map number in my summary and its coordinates. Prefer q and t: the game finds those places itself." },
  { label = "Stat weights for my class",
    question = "What stat weights should I use for my class and role while leveling? Answer with a single line I can type in game, in this exact form: /scout weights int=1 spi=0.8 sta=0.5" },
}
local AI_STEPS = "1. Press one of the questions below, or write your own.\n2. A box opens with the text already selected: press Ctrl+C.\n3. Open your AI chat (ChatGPT, Claude, Gemini or any other) and paste with Ctrl+V.\n4. Read the answer. Ask again whenever your character changes."

local function refreshOptions()
  -- Say which of the two helper addons the search can count on right now.
  local function status(loaded) return loaded and T("loaded") or T("not installed or disabled") end
  optionsFrame.findHelp:SetText(string.format(
    T("Type part of the name; the answer appears in chat. Questie (%s) is needed to find things, TomTom (%s) adds the arrow."),
    status(QuestieLoader ~= nil), status(TomTom ~= nil)))
  for key, check in pairs(optionsFrame.checks) do check:SetChecked(optionValue(key)) end
  optionsFrame.weights:SetText(weightsText())
  optionsFrame.weights:SetCursorPosition(0)  -- show the start of the line, not its end
  optionsFrame.weightsSource:SetText(string.format(T("Stat weights (%s). Stats: %s"), weightsSourceText(), table.concat(WEIGHT_STATS, " ")))
end

local function buildOptions()
  local frame = make("Frame", "TrailScoutOptionsFrame", UIParent, "BackdropTemplate")
  frame:SetSize(600, 560)
  frame:SetPoint("CENTER")
  frame:SetFrameStrata("DIALOG")
  if frame.SetBackdrop then
    frame:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
      edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 14,
      insets = { left = 3, right = 3, top = 3, bottom = 3 } })
    frame:SetBackdropColor(0.05, 0.08, 0.10, 0.96)
  end
  frame:EnableMouse(true)
  frame:SetMovable(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
  if type(UISpecialFrames) == "table" then table.insert(UISpecialFrames, "TrailScoutOptionsFrame") end  -- Esc closes it

  local version = (C_AddOns and try(C_AddOns.GetAddOnMetadata, "TrailScout", "Version")) or try(GetAddOnMetadata, "TrailScout", "Version")
  local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  title:SetPoint("TOPLEFT", 18, -16)
  title:SetText("TrailScout" .. (version and (" " .. version) or ""))

  local close = make("Button", nil, frame, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", -4, -4)
  close:SetScript("OnClick", function() frame:Hide() end)

  local function button(parent, text, width, onClick)
    local b = make("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, 24)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    return b
  end
  -- What a button does, shown when the mouse is over it.
  local function tip(widget, text)
    widget.tip = text
    widget:SetScript("OnEnter", function(self)
      if not GameTooltip then return end
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:SetText(text, 1, 1, 1, 1, true)
      GameTooltip:Show()
    end)
    widget:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    return widget
  end

  frame.pages = { start = CreateFrame("Frame", nil, frame), settings = CreateFrame("Frame", nil, frame),
                  help = CreateFrame("Frame", nil, frame), route = CreateFrame("Frame", nil, frame),
                  tools = CreateFrame("Frame", nil, frame), quests = CreateFrame("Frame", nil, frame) }
  for _, page in pairs(frame.pages) do
    page:SetPoint("TOPLEFT", 16, -76)
    page:SetPoint("BOTTOMRIGHT", -16, 16)
  end
  -- Tabs in the order they are used: ask, follow the route, look things up, then settings.
  local tabDefs = {
    { "start", T("Start"), T("Ask an AI about your character, find an NPC, or paste a route.") },
    { "route", T("Route"), T("The stops of the loaded route, with the plan's notes.") },
    { "quests", T("Quests"), T("Every quest you could pick up now, anywhere: by XP, by reward, solo or group.") },
    { "tools", T("Tools"), T("Your abilities, which addon slows the game, and group commands.") },
    { "settings", T("Settings"), T("Switch each reminder on or off and set your stat weights.") },
    { "help", T("Help"), T("Every feature explained, with its commands.") },
  }
  frame.tabs = {}
  local previousTab
  for _, def in ipairs(tabDefs) do
    local name = def[1]
    local tab = tip(button(frame, def[2], 92, function() showOptionsPage(name) end), def[3])
    if previousTab then tab:SetPoint("LEFT", previousTab, "RIGHT", 3, 0) else tab:SetPoint("TOPLEFT", 16, -44) end
    previousTab = tab
    frame.tabs[name] = tab
  end

  -- Start page: ask an AI without typing a command, and find things by name.
  local start = frame.pages.start
  local function heading(text, y)
    local h = start:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    h:SetPoint("TOPLEFT", 0, y)
    h:SetText(text)
    return h
  end
  -- Copy the summary with a question in it. The window steps aside for the copy box.
  local function ask(question)
    frame:Hide()
    session.question = question ~= "" and question or nil
    session.staleSoft()
    buildSnapshot()
    showCopyBox(compactText(TrailScoutDB or {}))
  end
  heading(T("Ask an AI about your character"), 0)
  frame.steps = start:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  frame.steps:SetPoint("TOPLEFT", 0, -22)
  frame.steps:SetWidth(560)
  frame.steps:SetJustifyH("LEFT")
  frame.steps:SetText(T(AI_STEPS))
  frame.questions = {}
  for i, entry in ipairs(AI_QUESTIONS) do
    local question = entry.question
    local b = button(start, T(entry.label), 276, function() ask(T(question)) end)
    b:SetPoint("TOPLEFT", ((i - 1) % 2) * 284, -104 - math.floor((i - 1) / 2) * 30)
    frame.questions[i] = b
  end
  frame.ownQuestion = make("EditBox", nil, start, "InputBoxTemplate")
  frame.ownQuestion:SetSize(380, 24)
  frame.ownQuestion:SetPoint("TOPLEFT", 6, -232)
  frame.ownQuestion:SetAutoFocus(false)
  frame.ownQuestion:SetMaxLetters(0)
  frame.ownQuestion:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  local function askOwn() ask(frame.ownQuestion:GetText() or "") end
  frame.ownQuestion:SetScript("OnEnterPressed", askOwn)
  frame.askOwn = button(start, T("Copy with my question"), 172, askOwn)
  frame.askOwn:SetPoint("LEFT", frame.ownQuestion, "RIGHT", 8, 0)

  heading(T("Find an NPC, an object or a party member"), -274)
  frame.findBox = make("EditBox", nil, start, "InputBoxTemplate")
  frame.findBox:SetSize(240, 24)
  frame.findBox:SetPoint("TOPLEFT", 6, -296)
  frame.findBox:SetAutoFocus(false)
  frame.findBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  local function find()
    local name = (frame.findBox:GetText() or ""):match("^%s*(.-)%s*$")
    if name ~= "" then where(name) end
    frame.findBox:ClearFocus()
  end
  frame.findBox:SetScript("OnEnterPressed", find)
  frame.find = button(start, T("Find"), 90, find)
  frame.find:SetPoint("LEFT", frame.findBox, "RIGHT", 8, 0)
  frame.findMap = button(start, T("Show on map"), 100, function() where("map") end)
  frame.findMap:SetPoint("LEFT", frame.find, "RIGHT", 6, 0)
  frame.findClear = button(start, T("Clear arrow"), 110, function() where("off") end)
  frame.findClear:SetPoint("LEFT", frame.findMap, "RIGHT", 6, 0)
  frame.findQuest = tip(button(start, T("Nearest quest item"), 190, function() where("quest") end),
    T("Points at the nearest thing an open quest asks you to pick up: the chest, plant or mob it comes from. Same as /whereis quest."))
  frame.findQuest:SetPoint("TOPRIGHT", start, "TOPLEFT", 560, -268)
  frame.findHelp = start:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.findHelp:SetPoint("TOPLEFT", 0, -326)
  frame.findHelp:SetWidth(560)
  frame.findHelp:SetJustifyH("LEFT")

  -- The way back from the AI chat: paste the route line it answered with.
  heading(T("Paste a route from your AI chat"), -368)
  frame.routeBox = make("EditBox", nil, start, "InputBoxTemplate")
  frame.routeBox:SetSize(274, 24)
  frame.routeBox:SetPoint("TOPLEFT", 6, -390)
  frame.routeBox:SetAutoFocus(false)
  frame.routeBox:SetMaxLetters(0)
  frame.routeBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  local function startRoute()
    local line = frame.routeBox:GetText() or ""
    frame.routeBox:ClearFocus()
    if line:match("%S") and importRoute(line) then
      frame.routeBox:SetText("")
      frame:Hide()
    end
  end
  frame.routeBox:SetScript("OnEnterPressed", startRoute)
  frame.routeStart = button(start, T("Start this route"), 172, startRoute)
  frame.routeStart:SetPoint("LEFT", frame.routeBox, "RIGHT", 8, 0)
  frame.routeClear = button(start, T("Clear route"), 100, function() routeCommand("clear") end)
  frame.routeClear:SetPoint("LEFT", frame.routeStart, "RIGHT", 6, 0)
  frame.routeHelp = start:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.routeHelp:SetPoint("TOPLEFT", 0, -420)
  frame.routeHelp:SetWidth(560)
  frame.routeHelp:SetJustifyH("LEFT")
  frame.routeHelp:SetText(T("Paste the line that starts with TSR1 (Ctrl+V) and press the button. Quest stops need Questie; the arrow needs TomTom."))

  -- Settings page: one switch per feature.
  local page = frame.pages.settings
  frame.checks = {}
  local y = 0
  for _, option in ipairs(OPTION_CHECKS) do
    local check = make("CheckButton", nil, page, "UICheckButtonTemplate")
    check:SetSize(24, 24)
    check:SetPoint("TOPLEFT", option.indent and 24 or 0, y)
    local label = page:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    label:SetPoint("LEFT", check, "RIGHT", 4, 0)
    label:SetText(T(option.label))
    check.label = label
    local key = option.key
    check:SetScript("OnClick", function(self)
      setOption(key, self:GetChecked() and true or false)
      self:SetChecked(optionValue(key))  -- a switch that could not change shows what it is
    end)
    frame.checks[key] = check
    y = y - 24  -- fourteen rows, the weights and the action buttons fit the page at this step
  end

  -- Stat weights: the line "/scout weights" takes, editable in place.
  frame.weightsSource = page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  frame.weightsSource:SetPoint("TOPLEFT", 0, y - 12)
  frame.weightsSource:SetWidth(560)
  frame.weightsSource:SetJustifyH("LEFT")
  frame.weights = make("EditBox", nil, page, "InputBoxTemplate")
  frame.weights:SetSize(552, 24)
  frame.weights:SetPoint("TOPLEFT", 6, y - 46)
  frame.weights:SetAutoFocus(false)
  frame.weights:SetMaxLetters(0)
  frame.weights:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  local function applyWeights()
    weightsCommand((frame.weights:GetText() or ""):lower())
    frame.weights:ClearFocus()
    refreshOptions()
  end
  frame.weights:SetScript("OnEnterPressed", applyWeights)
  frame.applyWeights = button(page, T("Apply"), 76, applyWeights)
  frame.applyWeights:SetPoint("TOPLEFT", 0, y - 76)
  frame.resetWeights = button(page, T("Reset"), 90, function()
    weightsCommand("reset")
    refreshOptions()
  end)
  frame.resetWeights:SetPoint("LEFT", frame.applyWeights, "RIGHT", 6, 0)
  -- One button per role the class has weights for (damage, healer, tank...).
  frame.roles = {}
  local after = frame.resetWeights
  for i, role in ipairs(CLASS_ROLES[playerClass()] or {}) do
    local key = role.key
    local b = button(page, T(ROLE_LABELS[key]), 122, function()
      weightsCommand(key)
      refreshOptions()
    end)
    b:SetPoint("LEFT", after, "RIGHT", i == 1 and 14 or 6, 0)
    after = b
    frame.roles[i] = b
  end

  -- The things you would otherwise type.
  local actions = {
    { "Copy summary", function() frame:Hide(); command("") end },
    { "Start route", function() routeCommand("") end },
    { "Clear route", function() routeCommand("clear") end },
    { "Check my addons", function() addonLoad.command() end },
  }
  local actionTips = {
    T("Opens a box with the summary of your character to paste into an AI chat. Same as /scout."),
    T("Starts the loaded route at its first open stop. Same as /scout route."),
    T("Takes the route's waypoints off the map. Same as /scout route clear."),
    T("Lists the addons you have that do the same job twice, in chat. Same as /scout addons."),
  }
  frame.actions = {}
  local previous
  for i, action in ipairs(actions) do
    local b = tip(button(page, T(action[1]), 137, action[2]), actionTips[i])
    if previous then b:SetPoint("LEFT", previous, "RIGHT", 6, 0) else b:SetPoint("BOTTOMLEFT", 0, 4) end
    previous = b
    frame.actions[i] = b
  end

  -- Help page: every feature explained, scrollable.
  local help = frame.pages.help
  local scroll = make("ScrollFrame", "TrailScoutOptionsScroll", help, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", 0, 0)
  scroll:SetPoint("BOTTOMRIGHT", -26, 0)
  local content = CreateFrame("Frame", nil, scroll)
  content:SetSize(530, 10)
  frame.helpText = content:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  frame.helpText:SetPoint("TOPLEFT", 0, 0)
  frame.helpText:SetWidth(530)
  frame.helpText:SetJustifyH("LEFT")
  frame.helpText:SetText(helpText())
  content:SetHeight((frame.helpText.GetStringHeight and frame.helpText:GetStringHeight() or 0) + 20)
  if scroll.SetScrollChild then scroll:SetScrollChild(content) end

  -- Tools page: the commands that answer with a list, as buttons grouped by what they are
  -- about. Every answer lands in the box below, which can be selected and copied.
  local tools = frame.pages.tools
  local toolsScroll = make("ScrollFrame", "TrailScoutToolsScroll", tools, "UIPanelScrollFrameTemplate")
  toolsScroll:SetPoint("BOTTOMRIGHT", -26, 0)  -- its top is set below, under the buttons
  local box = make("EditBox", nil, toolsScroll)
  box:SetMultiLine(true)
  box:SetAutoFocus(false)
  box:SetMaxLetters(0)
  box:SetFontObject("ChatFontNormal")
  box:SetWidth(520)
  box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  -- Read-only in practice: whatever is typed is undone, so a stray key cannot wipe the text.
  box:SetScript("OnTextChanged", function(self, userInput)
    if userInput and frame.toolsShown and self:GetText() ~= frame.toolsShown then
      self:SetText(frame.toolsShown)
      self:HighlightText()
    end
  end)
  if toolsScroll.SetScrollChild then toolsScroll:SetScrollChild(box) end
  frame.toolsBox = box
  -- Colours and chat links are for the chat window; the box holds plain text to paste.
  local function showTool(text)
    text = tostring(text or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|H.-|h(.-)|h", "%1")
    frame.toolsShown = text
    box:SetText(text)
    box:SetCursorPosition(0)
    box:ClearFocus()
  end
  -- Runs a command and shows what it said (it is printed in chat too, as always).
  local function runTool(fn)
    session.capture = {}
    local ok, result = pcall(fn)
    local lines = session.capture
    session.capture = nil
    if not ok then lines[#lines + 1] = tostring(result) end
    -- A tool that opens a window of its own says nothing yet: what is shown stays.
    if type(result) == "string" or #lines > 0 then
      showTool(type(result) == "string" and result or table.concat(lines, "\n\n"))
    end
  end
  frame.showAbilities = function() showTool(remind.abilitiesText()) end
  session.onAddonLoad = function()
    if frame:IsShown() and frame.page == "tools" then showTool(addonLoad.text()) end
  end
  local toolGroups = {
    { T("Your character"), {
      { T("My abilities"), T("Every ability you know with its highest rank, and your professions with their level. Same as /scout abilities."),
        function() return remind.abilitiesText() end },
    } },
    { T("Addons"), {
      { T("Measure addon load"), T("Watches every addon for 30 seconds to find the one slowing the game. Keep playing; the report appears here. Same as /scout addons load."),
        function() addonLoad.start() end },
      { T("Last addon report"), T("The last measurement again, one addon per line."),
        function() return addonLoad.text() end },
      { T("Check my addons"), T("Lists the addons you have that do the same job twice. Same as /scout addons."),
        function() addonLoad.command() end },
      { T("Addon errors"), T("Lua errors and blocked actions of every addon this session, most first. An addon that keeps raising errors slows the game. Same as /scout addons errors."),
        function() return table.concat(addonLoad.errorLines(), "\n\n") end },
    } },
    { T("Group"), {
      { T("Share route"), T("Sends the loaded route to your party. Same as /scout share."),
        function() share.command("") end },
      { T("Ready check"), T("Says in party chat what you are short of before a dungeon. Same as /scout ready."),
        function() share.ready() end },
    } },
    { T("Scout macro"), {
      { T("Write the macro"), T("Writes a macro named Scout that targets and marks the mobs of your quests: drag it to a bar. Same as /scout macro."),
        function() macro.command("") end },
      { T("Macro targets"), T("Opens a window to choose what the Scout macro targets: add mobs of your own by name or by targeting them, and untick the quest mobs you do not want. Same as /scout macro targets."),
        function() macro.dialog(frame, showTool) end },
      { T("Macro attack on/off"), T("Whether the Scout macro also starts attacking, or only targets and marks. Same as /scout macro attack and /scout macro noattack."),
        function()
          local on = not setting("macroAttack")
          macro.command(on and "attack" or "noattack")
          say(on and T("The Scout macro now starts attacking.") or T("The Scout macro only targets and marks now."))
        end },
      { T("Stop the macro"), T("Stops updating the Scout macro; Write the macro turns it back on. Same as /scout macro off."),
        function() macro.command("off") end },
    } },
  }
  -- Laid out from the list: three buttons to a row beside the group's name, a group with
  -- more wraps onto the next row, and the result box starts under the last row. Adding a
  -- tool is one entry above; nothing here holds a position by hand.
  local PER_ROW, ROW_HEIGHT, FIRST_COLUMN, COLUMN_WIDTH = 3, 30, 118, 150
  frame.toolButtons = {}
  local row = 0
  for _, group in ipairs(toolGroups) do
    local label = tools:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    label:SetPoint("TOPLEFT", 0, -row * ROW_HEIGHT - 5)
    label:SetText(group[1])
    for index, tool in ipairs(group[2]) do
      local column = (index - 1) % PER_ROW
      if index > 1 and column == 0 then row = row + 1 end
      local run = tool[3]
      local b = tip(button(tools, tool[1], 144, function() runTool(run) end), tool[2])
      b:SetPoint("TOPLEFT", FIRST_COLUMN + column * COLUMN_WIDTH, -row * ROW_HEIGHT)
      frame.toolButtons[#frame.toolButtons + 1] = b
    end
    row = row + 1
  end
  local buttonsEnd = row * ROW_HEIGHT
  frame.toolRows = row
  toolsScroll:SetPoint("TOPLEFT", 0, -(buttonsEnd + 38))
  local resultLabel = tools:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  resultLabel:SetPoint("TOPLEFT", 0, -(buttonsEnd + 13))
  resultLabel:SetText(T("Result"))
  frame.toolsSelect = tip(button(tools, T("Select all"), 144, function()
    box:SetFocus()
    box:HighlightText()
  end), T("Selects the whole text: then press Ctrl+C to copy it and paste it anywhere."))
  frame.toolsSelect:SetPoint("TOPLEFT", FIRST_COLUMN, -(buttonsEnd + 8))
  local toolsHint = tools:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  toolsHint:SetPoint("LEFT", frame.toolsSelect, "RIGHT", 8, 0)
  toolsHint:SetText(T("then Ctrl+C to copy"))

  -- Route page: every stop of the loaded route as a row. Clicking a stop opens the world map
  -- on it; "Go" makes it the current stop. The plan's notes sit under the list.
  local routePage = frame.pages.route
  frame.routeTitle = routePage:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  frame.routeTitle:SetPoint("TOPLEFT", 0, 0)
  frame.routeTitle:SetWidth(560)
  frame.routeTitle:SetJustifyH("LEFT")
  local routeScroll = make("ScrollFrame", "TrailScoutRouteScroll", routePage, "UIPanelScrollFrameTemplate")
  routeScroll:SetPoint("TOPLEFT", 0, -38)
  routeScroll:SetPoint("BOTTOMRIGHT", -26, 62)
  local routeContent = CreateFrame("Frame", nil, routeScroll)
  routeContent:SetSize(530, 10)
  if routeScroll.SetScrollChild then routeScroll:SetScrollChild(routeContent) end
  frame.routeNotes = routeContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.routeNotes:SetWidth(520)
  frame.routeNotes:SetJustifyH("LEFT")
  frame.routeRows = {}
  local previousAction
  for _, action in ipairs({ { "Follow route", "" }, { "Next stop", "next" }, { "Clear route", "clear" } }) do
    local b = button(routePage, T(action[1]), 137, function()
      routeCommand(action[2])
      frame.refreshRoute()
    end)
    if previousAction then b:SetPoint("LEFT", previousAction, "RIGHT", 6, 0) else b:SetPoint("BOTTOMLEFT", 0, 4) end
    previousAction = b
  end

  -- Who shows the way: Shortest Path Forever's real path, or TomTom's straight arrow.
  frame.routePath = tip(make("CheckButton", nil, routePage, "UICheckButtonTemplate"),
    T("On: Shortest Path Forever draws the way to each stop along roads, flights and zeppelins. Off: TomTom's arrow points straight at the stop. Same as /scout route path on/off."))
  frame.routePath:SetSize(24, 24)
  frame.routePath:SetPoint("BOTTOMLEFT", 0, 32)
  frame.routePath.label = routePage:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  frame.routePath.label:SetPoint("LEFT", frame.routePath, "RIGHT", 4, 0)
  frame.routePath:SetScript("OnClick", function(self)
    routeCommand(self:GetChecked() and "path on" or "path off")
    frame.refreshRoute()
  end)

  local function routeRow(i)
    local row = frame.routeRows[i]
    if row then return row end
    row = make("Button", nil, routeContent)
    row:SetSize(456, 20)
    row:SetPoint("TOPLEFT", 0, -(i - 1) * 22)
    row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    row.label:SetPoint("LEFT", 2, 0)
    row.label:SetWidth(452)
    row.label:SetJustifyH("LEFT")
    if row.label.SetWordWrap then row.label:SetWordWrap(false) end
    if row.SetHighlightTexture then pcall(row.SetHighlightTexture, row, "Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD") end
    row:SetScript("OnClick", function() routeCommand("map " .. i) end)
    row.go = button(routeContent, T("Go"), 60, function()
      routeCommand(tostring(i))
      frame.refreshRoute()
    end)
    row.go:SetPoint("LEFT", row, "RIGHT", 6, 0)
    frame.routeRows[i] = row
    return row
  end

  frame.refreshRoute = function()
    local route = routeData()
    local points = route and route.points or {}
    local state = history().routeState
    local current = routeIndex or (route and state and state.id == route.createdAt and state.index) or nil
    frame.routeTitle:SetText(route and (tostring(route.title) .. "\n|cff9d9d9d"
      .. T("Click a stop to see it on the world map. Go makes it the current stop.") .. "|r") or T(NO_ROUTE_HELP))
    for i, point in ipairs(points) do
      local row = routeRow(i)
      local color = (i == current and "|cff40ff40") or (current and i < current and "|cff808080") or "|cffffffff"
      row.label:SetText(color .. (i == current and ">> " or "") .. tostring(point.label) .. "|r")
      row:Show()
      row.go:Show()
    end
    for i = #points + 1, #frame.routeRows do
      frame.routeRows[i]:Hide()
      frame.routeRows[i].go:Hide()
    end
    local notes = {}
    for _, note in ipairs(route and type(route.notes) == "table" and route.notes or {}) do
      notes[#notes + 1] = "- " .. tostring(note)
    end
    local planned = route and remind.planTalent()
    if planned then notes[#notes + 1] = "- " .. string.format(T("talent point goes into %s"), planned) end
    -- The switch only does something with Shortest Path Forever installed: say so when it is not.
    local installed = remind.pathApi(true) ~= nil
    frame.routePath:SetChecked(installed and history().routePath == true)
    if frame.routePath.SetEnabled then frame.routePath:SetEnabled(installed) end
    frame.routePath.label:SetText(installed and T("Follow the real path (Shortest Path Forever)")
      or "|cff808080" .. T("Follow the real path: needs the addon Shortest Path Forever") .. "|r")
    frame.routeNotes:ClearAllPoints()
    frame.routeNotes:SetPoint("TOPLEFT", 0, -#points * 22 - 10)
    frame.routeNotes:SetText(table.concat(notes, "\n"))
    routeContent:SetHeight(#points * 22 + 20 + (frame.routeNotes.GetStringHeight and frame.routeNotes:GetStringHeight() or 0))
  end
  remind.onRoute = function() if frame:IsShown() and frame.page == "route" then frame.refreshRoute() end end

  -- Quests page: the survey of "/scout quests" as rows, most XP first. The buttons on top
  -- choose the order, the ticks which kinds are listed. A click on a quest points the arrow
  -- at where it starts.
  local questsPage = frame.pages.quests
  local survey = session.survey
  local sortLabel = questsPage:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  sortLabel:SetPoint("TOPLEFT", 0, -5)
  sortLabel:SetText(T("Order by"))
  frame.questSorts, frame.questChecks, frame.questRows = {}, {}, {}
  local sortTexts = {
    xp = { T("XP"), T("Most experience first, at your level. Same as /scout quests xp.") },
    items = { T("Reward"), T("The quests whose reward improves your gear most first, by your stat weights. Same as /scout quests items.") },
    zone = { T("Zone"), T("Grouped by the zone where each quest starts, to plan a trip. Same as /scout quests zone.") },
  }
  for index, sort in ipairs(survey.SORTS) do
    local b = tip(button(questsPage, sortTexts[sort][1], 100, function()
      survey.sort = sort
      frame.refreshQuests()
    end), sortTexts[sort][2])
    b:SetPoint("TOPLEFT", 90 + (index - 1) * 104, 0)
    frame.questSorts[sort] = b
  end
  local refresh = tip(button(questsPage, T("Refresh"), 100, function() frame.refreshQuests(true) end),
    T("Surveys the quests again: after turning quests in, levelling up or learning a profession."))
  refresh:SetPoint("TOPRIGHT", 0, 0)
  frame.questsCopy = tip(button(questsPage, T("Copy for an AI"), 130, function()
    local question = survey.question()
    if question then
      ask(question)
    else
      -- Nothing ticked: say so where the player is looking, a silent button reads as broken.
      session.shout(T("Tick the box at the left of one or more quests first, then press Copy for an AI."))
      frame.refreshQuests()
    end
  end), T("Tick the quests you are interested in, then press this: a box opens with your character's summary and those quests, to paste into an AI chat and get a route back."))
  frame.questsCopy:SetPoint("TOPRIGHT", 0, -28)
  local checkTexts = {
    solo = { T("Solo"), T("Quests with no elite, dungeon or raid in them.") },
    group = { T("Group (elite)"), T("Quests the game marks as group quests, and quests that ask for an elite.") },
    dungeon = { T("Dungeon"), T("Quests done inside a dungeon or a raid.") },
  }
  for index, kind in ipairs({ "solo", "group", "dungeon" }) do
    local check = tip(make("CheckButton", nil, questsPage, "UICheckButtonTemplate"), checkTexts[kind][2])
    check:SetSize(24, 24)
    check:SetPoint("TOPLEFT", ({ 0, 80, 210 })[index], -28)
    check.label = questsPage:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    check.label:SetPoint("LEFT", check, "RIGHT", 2, 0)
    check.label:SetText(checkTexts[kind][1])
    check:SetScript("OnClick", function(self)
      survey.show[kind] = self:GetChecked() and true or nil
      frame.refreshQuests()
    end)
    frame.questChecks[kind] = check
  end
  frame.questsLevel = tip(make("CheckButton", nil, questsPage, "UICheckButtonTemplate"),
    T("Leaves out quests four or more levels above you. Untick it to see every quest the game would give you."))
  frame.questsLevel:SetSize(24, 24)
  frame.questsLevel:SetPoint("TOPLEFT", 310, -28)
  frame.questsLevel.label = questsPage:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  frame.questsLevel.label:SetPoint("LEFT", frame.questsLevel, "RIGHT", 2, 0)
  frame.questsLevel.label:SetText(T("My level"))
  frame.questsLevel:SetScript("OnClick", function(self)
    survey.nearLevel = self:GetChecked() and true or false
    frame.refreshQuests()
  end)
  frame.questsSummary = questsPage:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.questsSummary:SetPoint("TOPLEFT", 0, -58)
  frame.questsSummary:SetWidth(560)
  frame.questsSummary:SetJustifyH("LEFT")
  local questsScroll = make("ScrollFrame", "TrailScoutQuestsScroll", questsPage, "UIPanelScrollFrameTemplate")
  -- Under the summary, however many lines it wraps to in the client's language.
  questsScroll:SetPoint("TOPLEFT", frame.questsSummary, "BOTTOMLEFT", 0, -6)
  questsScroll:SetPoint("BOTTOMRIGHT", -26, 0)
  local questsContent = CreateFrame("Frame", nil, questsScroll)
  questsContent:SetSize(630, 10)
  if questsScroll.SetScrollChild then questsScroll:SetScrollChild(questsContent) end
  -- Columns of a row: field, left edge, width.
  local QUEST_COLUMNS = { { "label", 22, 186 }, { "xp", 212, 54 }, { "kind", 270, 62 }, { "zone", 336, 92 }, { "reward", 432, 104 } }
  local KIND_COLORS = { solo = "|cffffffff", group = "|cffff9020", dungeon = "|cff66b3ff", raid = "|cffff4040" }

  local function questRow(i)
    local row = frame.questRows[i]
    if row then return row end
    row = make("Button", nil, questsContent)
    row:SetSize(630, 18)
    row:SetPoint("TOPLEFT", 0, -(i - 1) * 19)
    for _, column in ipairs(QUEST_COLUMNS) do
      local text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      text:SetPoint("LEFT", column[2], 0)
      text:SetWidth(column[3])
      text:SetJustifyH("LEFT")
      if text.SetWordWrap then text:SetWordWrap(false) end
      row[column[1]] = text
    end
    if row.SetHighlightTexture then pcall(row.SetHighlightTexture, row, "Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD") end
    -- The tick picks the quest for "Copy for an AI"; it stays through sorting and filtering.
    row.pick = make("CheckButton", nil, row, "UICheckButtonTemplate")
    row.pick:SetSize(20, 20)
    row.pick:SetPoint("LEFT", 0, 0)
    row.pick:SetScript("OnClick", function(self)
      if not row.quest then return end
      survey.picked[row.quest.id] = self:GetChecked() and true or nil
      frame.refreshQuests()
    end)
    row:SetScript("OnClick", function(self) if self.quest then survey.go(self.quest) end end)
    row.map = tip(button(row, T("Show on map"), 90, function()
      if row.quest then survey.go(row.quest, true) end
    end), T("Opens the world map on the zone where this quest starts, and points the arrow at it."))
    row.map:SetSize(90, 18)
    row.map:SetPoint("LEFT", 540, 0)
    row:SetScript("OnEnter", function(self)
      local e = self.quest
      if not (e and GameTooltip) then return end
      -- Beside the window: anchored to the row it covered the buttons above the list.
      GameTooltip:SetOwner(self, "ANCHOR_NONE")
      GameTooltip:ClearAllPoints()
      GameTooltip:SetPoint("TOPLEFT", frame, "TOPRIGHT", 2, -60)
      GameTooltip:AddLine(e.title)
      GameTooltip:AddLine(string.format(T("Level %d, from level %d. %s."), e.level, e.required, T(survey.KINDS[e.kind])), 1, 1, 1)
      if e.dbLevel then
        GameTooltip:AddLine(string.format(T("The level is the game's own; the quest database says %d."), e.dbLevel), 0.6, 0.6, 0.6, true)
      end
      GameTooltip:AddLine(e.point and string.format("%s, %s %.1f, %.1f", e.point.name, e.zone or "?", e.point.x, e.point.y)
        or T("Where it starts is not in the database: an item or an event starts it."), 1, 1, 1, true)
      if e.items and #e.items > 0 then
        local names = {}
        for _, item in ipairs(e.items) do names[#names + 1] = item.name or ("item " .. tostring(item.id)) end
        GameTooltip:AddLine(T("Rewards") .. ": " .. table.concat(names, ", "), 1, 0.82, 0, true)
        if e.items.fromDB then
          GameTooltip:AddLine(T("From the quest database: the game has not confirmed these rewards yet."), 0.6, 0.6, 0.6, true)
        end
      else
        GameTooltip:AddLine(T("The game has not said what this quest rewards."), 0.6, 0.6, 0.6, true)
      end
      if e.missing then
        GameTooltip:AddLine(T("The game does not know this quest: it is in the quest database, but it may be gone from Forever."), 1, 0.3, 0.3, true)
      elseif e.confirmed then
        GameTooltip:AddLine(T("The game knows this quest."), 0.3, 1, 0.3, true)
      else
        GameTooltip:AddLine(T("From the quest database only: the game has not confirmed it yet."), 0.6, 0.6, 0.6, true)
      end
      GameTooltip:AddLine(T("Click: arrow to where it starts"), 0.7, 0.7, 0.7)
      GameTooltip:Show()
    end)
    row:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    frame.questRows[i] = row
    return row
  end

  -- rebuild = survey the database again; without it only the order and the filters change.
  frame.refreshQuests = function(rebuild)
    if rebuild or not survey.list then survey.build() end
    -- A filter or another order brings other rows into view: ask the game about those too.
    local key = table.concat({ survey.sort, tostring(survey.nearLevel), tostring(survey.show.solo),
                               tostring(survey.show.group), tostring(survey.show.dungeon) }, " ")
    if frame.questsKey ~= key then
      frame.questsKey = key
      if not rebuild then survey.refill() end
    end
    for sort, b in pairs(frame.questSorts) do
      if sort == survey.sort then b:LockHighlight() else b:UnlockHighlight() end
    end
    for kind, check in pairs(frame.questChecks) do check:SetChecked(survey.show[kind]) end
    frame.questsLevel:SetChecked(survey.nearLevel)
    local view = survey.list and survey.view() or {}
    local shown = math.min(#view, survey.ROWS)
    if not survey.list then
      frame.questsSummary:SetText(T("This list needs the addon Questie: it knows which quests are open to you."))
    else
      local counts, high = { solo = 0, group = 0, dungeon = 0 }, 0
      for _, e in ipairs(survey.list) do
        local kind = e.kind == "raid" and "dungeon" or e.kind
        counts[kind] = counts[kind] + 1
        if survey.tooHigh(e) then high = high + 1 end
      end
      frame.questsSummary:SetText(string.format(
        T("%d quests you can pick up now: %d solo, %d group, %d dungeon. Showing %d. Reward: + is the gain over what you wear, - nothing better, ? the game has not said yet."),
        #survey.list, counts.solo, counts.group, counts.dungeon, shown)
        .. (high > 0 and survey.nearLevel and (" " .. string.format(T("%d more are well above your level: untick \"My level\"."), high)) or "") .. "\n"
        .. T("Green tick: the game knows the quest. Red cross: it does not, the quest may be gone. Tick the ones you want and press Copy for an AI."))
    end
    local picked = 0
    for _ in pairs(survey.picked) do picked = picked + 1 end
    frame.questsCopy:SetText(picked > 0 and string.format("%s (%d)", T("Copy for an AI"), picked) or T("Copy for an AI"))
    for i = 1, shown do
      local e, row = view[i], questRow(i)
      row.quest = e
      local color = GetQuestDifficultyColor and try(GetQuestDifficultyColor, e.level)
      local hex = type(color) == "table" and color.r and string.format("|cff%02x%02x%02x", color.r * 255, color.g * 255, color.b * 255) or "|cffffd100"
      row.label:SetText(string.format("%s %s[%d]|r %s", survey.mark(e), hex, e.level, e.title))
      row.pick:SetChecked(survey.picked[e.id] == true)
      row.map:SetShown(e.point ~= nil)
      row.xp:SetText(e.xp > 0 and (e.xp .. " XP") or "? XP")
      row.kind:SetText(KIND_COLORS[e.kind] .. T(survey.KINDS[e.kind]) .. "|r")
      row.zone:SetText(e.zone or "?")
      row.reward:SetText(survey.rewardText(e))
      row:Show()
    end
    for i = shown + 1, #frame.questRows do frame.questRows[i]:Hide() end
    questsContent:SetHeight(shown * 19 + 10)
  end
  survey.onUpdate = function() if frame:IsShown() and frame.page == "quests" then frame.refreshQuests() end end

  frame:Hide()
  return frame
end

-- Open the window on a page ("start", "settings" or "help"), or close it when it already
-- shows that one.
local function toggleOptions(page)
  if not optionsFrame then
    -- The window uses the client's own widget templates; if this client lacks one, say so
    -- and fall back to the help in chat instead of raising an error.
    local ok, built = pcall(buildOptions)
    if not ok or not built then
      say(T("the settings window could not be built on this client; here is the help instead.") .. " (" .. tostring(built) .. ")")
      helpCommand()
      return
    end
    optionsFrame = built
  end
  page = page or "start"
  if optionsFrame:IsShown() and optionsFrame.page == page then
    optionsFrame:Hide()
    return
  end
  refreshOptions()
  showOptionsPage(page)
  optionsFrame:Show()
end

-- Minimap button: left-click opens the window, right-click copies the summary, drag moves
-- it around the minimap.
local MINIMAP_RADIUS = 80
updateMinimapButton = function()
  if not minimapButton then return end
  local h = history()
  local angle = math.rad(h.minimapAngle or 215)
  minimapButton:ClearAllPoints()
  minimapButton:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * MINIMAP_RADIUS, math.sin(angle) * MINIMAP_RADIUS)
  minimapButton:SetShown(setting("minimap"))
end

-- What both launcher buttons (minimap and floating) do: left-click opens the window,
-- right-click copies the summary, and the tooltip says so.
local function wireLauncher(b, anchor)
  b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  b:SetScript("OnClick", function(_, mouseButton)
    if mouseButton == "RightButton" then command("") else toggleOptions("start") end
  end)
  b:SetScript("OnEnter", function(self)
    if not GameTooltip then return end
    GameTooltip:SetOwner(self, anchor)
    GameTooltip:AddLine("TrailScout")
    GameTooltip:AddLine(T("Left-click: ask an AI, find things, settings and help"), 1, 1, 1)
    GameTooltip:AddLine(T("Right-click: copy the summary for an AI"), 1, 1, 1)
    GameTooltip:AddLine(T("Drag: move this button"), 0.7, 0.7, 0.7)
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
end

-- Floating button: the same launcher as a free-standing icon that can be dragged anywhere
-- on screen, for players who hide or crowd their minimap. Its place is saved per character.
local FLOAT_DEFAULT = { "LEFT", "LEFT", 24, 140 }
local floatButton
updateFloatButton = function()
  if not floatButton then return end
  local pos = history().floatPos or FLOAT_DEFAULT
  floatButton:ClearAllPoints()
  floatButton:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
  floatButton:SetShown(setting("floating"))
  if remind.routeBar then remind.routeBar() end
end

local function buildFloatButton()
  local b = CreateFrame("Button", "TrailScoutFloatButton", UIParent)
  b:SetSize(36, 36)
  -- Above quest trackers and bag bars: their invisible frames reach further than what they
  -- draw, and under one of them the button could only be clicked or dragged by its edges.
  b:SetFrameStrata("HIGH")
  b:SetMovable(true)
  b:SetClampedToScreen(true)
  b:RegisterForDrag("LeftButton")
  local icon = b:CreateTexture(nil, "ARTWORK")
  icon:SetTexture("Interface\\Icons\\INV_Misc_Map_01")
  icon:SetAllPoints(b)
  b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square")
  wireLauncher(b, "ANCHOR_RIGHT")
  b:SetScript("OnDragStart", b.StartMoving)
  b:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relativePoint, x, y = self:GetPoint()
    if point and x and y then
      history().floatPos = { point, relativePoint or point, math.floor(x + 0.5), math.floor(y + 0.5) }
    end
  end)
  -- A small button beside it opens the list of quests to pick up, whether a route is loaded
  -- or not.
  local quests = make("Button", "TrailScoutQuestsButton", b, "UIPanelButtonTemplate")
  quests:SetSize(20, 20)
  quests:SetPoint("BOTTOMLEFT", b, "BOTTOMRIGHT", 2, 0)
  quests:SetText(T("Q"))
  quests:SetScript("OnClick", function() toggleOptions("quests") end)
  quests:SetScript("OnEnter", function(self)
    if not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine(T("Quests you can pick up now"), 1, 1, 1)
    GameTooltip:AddLine("/scout quests", 0.7, 0.7, 0.7)
    GameTooltip:Show()
  end)
  quests:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  return b
end

-- Route buttons: what a player types most while walking a route, one click each, in a column
-- under the floating button. They move and hide with it, and are only there while a route is
-- loaded. Each entry: label, what it does, the command its tooltip names.
remind.ROUTE_BAR = {
  { "Next stop", "next", "/scout route next" },
  { "Previous stop", "back", "/scout route <n>" },
  { "Restart route", "1", "/scout route 1" },
  { "View route", "view", "/scout route list" },
  { "Stop on map", "map", "/scout route map" },
  { "Clear route", "clear", "/scout route clear" },
}

function remind.routeBarClick(what)
  -- "next" with no route under way starts or resumes it, as plain "/scout route" does.
  if what == "back" then what = tostring(math.max(1, (routeIndex or 1) - 1)) end
  -- Every stop with its Go button, to jump from any stop to any other: the Route page.
  if what == "view" then
    toggleOptions("route")
    return
  end
  routeCommand(what)
end

function remind.routeBar()
  if not floatButton then return end
  local bar = remind.routeBarFrame
  if not bar then
    bar = CreateFrame("Frame", "TrailScoutRouteBar", floatButton)
    bar:SetSize(130, #remind.ROUTE_BAR * 22)
    bar:SetPoint("TOPLEFT", floatButton, "BOTTOMLEFT", 0, -4)
    bar.buttons = {}
    for i, action in ipairs(remind.ROUTE_BAR) do
      local b = make("Button", nil, bar, "UIPanelButtonTemplate")
      b:SetSize(130, 20)
      b:SetPoint("TOPLEFT", 0, -(i - 1) * 22)
      b:SetText(T(action[1]))
      b:SetScript("OnClick", function() remind.routeBarClick(action[2]) end)
      b:SetScript("OnEnter", function(self)
        if not GameTooltip then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(action[3], 1, 1, 1)
        GameTooltip:Show()
      end)
      b:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
      bar.buttons[action[2]] = b
    end
    -- A small button beside the floating one folds the column away and brings it back; the
    -- choice is kept for the character.
    local fold = make("Button", "TrailScoutRouteBarFold", floatButton, "UIPanelButtonTemplate")
    fold:SetSize(20, 20)
    fold:SetPoint("BOTTOMLEFT", floatButton, "BOTTOMRIGHT", 24, 0)
    fold:SetScript("OnClick", function()
      history().routeBarFolded = not history().routeBarFolded or nil
      remind.routeBar()
    end)
    fold:SetScript("OnEnter", function(self)
      if not GameTooltip then return end
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine(T(history().routeBarFolded and "Show the route buttons" or "Hide the route buttons"), 1, 1, 1)
      GameTooltip:Show()
    end)
    fold:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    bar.fold = fold
    remind.routeBarFrame = bar
  end
  local there = setting("routeBar") and routeData() ~= nil
  local folded = history().routeBarFolded == true
  bar.fold:SetShown(there)
  bar.fold:SetText(folded and "+" or "-")
  bar:SetShown(there and not folded)
end

local function buildMinimapButton()
  if not Minimap then return nil end
  local b = CreateFrame("Button", "TrailScoutMinimapButton", Minimap)
  b:SetSize(31, 31)
  b:SetFrameStrata("MEDIUM")
  b:SetFrameLevel(8)
  b:RegisterForDrag("LeftButton")
  local icon = b:CreateTexture(nil, "BACKGROUND")
  icon:SetTexture("Interface\\Icons\\INV_Misc_Map_01")
  icon:SetSize(20, 20)
  icon:SetPoint("CENTER", 0, 0)
  local border = b:CreateTexture(nil, "OVERLAY")
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  border:SetSize(53, 53)
  border:SetPoint("TOPLEFT", 0, 0)
  b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
  wireLauncher(b, "ANCHOR_LEFT")
  local atan2 = math.atan2 or math.atan
  b:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
      local mx, my = Minimap:GetCenter()
      local cx, cy = GetCursorPosition()
      local scale = Minimap:GetEffectiveScale()
      if not (mx and my and cx and cy and scale) then return end
      history().minimapAngle = math.deg(atan2(cy / scale - my, cx / scale - mx))
      updateMinimapButton()
    end)
  end)
  b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  return b
end

setupUi = function()
  if not minimapButton then minimapButton = buildMinimapButton() end
  updateMinimapButton()
  if not floatButton then floatButton = buildFloatButton() end
  updateFloatButton()
  -- First login of a character: open the window on its Start page, so a new player sees
  -- what the addon does without having to find a command.
  local h = history()
  if not h.introduced then
    h.introduced = true
    toggleOptions("start")
  end
end

-- Addon compartment entry on clients that have one (the TOC names this function).
function TrailScout_OnAddonCompartmentClick()
  toggleOptions("start")
end

command = function(msg)
  msg = msg and msg:match("^%s*(.-)%s*$") or ""
  -- "/scout <shift-clicked item link>" gives an instant Need/Greed verdict, no reload needed.
  local link = msg:match("(|c.-|Hitem:.-|h.-|h|r)") or msg:match("(|Hitem:.-|h.-|h)")
  if link then
    if hasWeights() then
      adviseItem(link)
    else
      say(T(NO_WEIGHTS_HELP))
    end
    return
  end
  local lower = msg:lower()
  if lower == "help" or lower == "?" or lower == "ayuda" then
    helpCommand()
    return
  end
  if lower == "config" or lower == "options" or lower == "settings" or lower == "ui" or lower == "opciones" then
    toggleOptions("settings")
    return
  end
  if lower == "guide" or lower == "guia" then
    toggleOptions("help")
    return
  end
  local addonsArg = lower:match("^addons%s*(.*)$")
  if addonsArg then
    addonLoad.command(addonsArg)
    return
  end
  local routeLine = msg:match("^[Ii]mport%a*%s+(.+)$") or (msg:upper():find("^TSR1") and msg)
  if routeLine then
    importRoute(routeLine)
    return
  end
  local routeArg = lower:match("^route%s*(.*)$") or lower:match("^ruta%s*(.*)$")
  if routeArg then
    routeCommand(routeArg)
    return
  end
  local readyArg = lower:match("^ready%s*(.*)$") or lower:match("^listo%s*(.*)$")
  if readyArg then
    share.ready(readyArg == "quiet")
    return
  end
  local shareArg = lower:match("^share%s*(.*)$") or lower:match("^compartir%s*(.*)$")
  if shareArg then
    share.command(shareArg)
    return
  end
  local macroArg = msg:match("^[Mm][Aa][Cc][Rr][Oo]%s*(.*)$")
  if macroArg then
    macro.command(macroArg)
    return
  end
  local questsArg = lower:match("^quests%s*(.*)$") or lower:match("^misiones%s*(.*)$")
  if questsArg then
    session.survey.set(questsArg)
    -- With words it always ends up open on the list; bare, it opens or closes like a button.
    if questsArg ~= "" and optionsFrame and optionsFrame:IsShown() and optionsFrame.page == "quests" then
      optionsFrame.refreshQuests()
    else
      toggleOptions("quests")
    end
    return
  end
  if lower == "abilities" or lower == "habilidades" or lower == "spells" or lower == "hechizos" then
    remind.abilitiesCommand()
    return
  end
  local weightsArg = lower:match("^weights%s*(.*)$") or lower:match("^pesos%s*(.*)$")
  if weightsArg then
    weightsCommand(weightsArg)
    return
  end
  local alertsArg = msg:match("^alerts%s*(%a*)$")
  if alertsArg then
    alertsCommand(alertsArg:lower())
    return
  end
  session.question = msg ~= "" and msg or nil
  invalidateHeavy()  -- an explicit /scout always rebuilds everything
  buildSnapshot()
  -- Show the copy box right away; /reload is still available for the full detailed file.
  showCopyBox(compactText(TrailScoutDB or {}))
end

SLASH_TRAILSCOUT1 = "/scout"
SLASH_TRAILSCOUT2 = "/wow"
SLASH_TRAILSCOUT3 = "/feli"
SlashCmdList.TRAILSCOUT = command
