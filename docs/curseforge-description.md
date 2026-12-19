![TrailScout](https://raw.githubusercontent.com/feliarana/trail-scout-wow/main/assets/banner.png)

**Ask an AI what to do next, with your real character in front of it.** TrailScout takes a snapshot of your character (quests, gear, bags, talents, professions, party) that you paste into any AI chat. Every class and faction on **World of Warcraft: Forever**. English and Spanish.

## Start in one minute

**Step 1.** Install and log in. The TrailScout window opens by itself.

**Step 2.** Click a question, like *What should I do next?* A box opens with your summary already selected.

**Step 3.** Press Ctrl+C and paste it into ChatGPT, Claude, Gemini or any other AI chat.

## What it does

- **Plan with an AI** — ready-made questions about your next steps, your quests, your talents, what to sell and your gear. Or type your own: `/scout <question>`.
- **Routes** — ask the AI for a route, paste the line it gives you, and `/scout route` walks it stop by stop with waypoints. Stops tick themselves off as you finish each quest, and buttons under the floating button move you along the route with one click.
- **Find anything** — `/whereis <name>` points an arrow at an NPC, an object, what a quest item comes from or a party member, and opens the map on it.
- **Every quest you could take** — `/scout quests` lists the quests open to you anywhere in the world, sorted by XP at your level, by how much the reward improves your gear or by zone, and split into solo, group and dungeon. Each quest is checked against the game itself: its real level, and whether it still exists. Quests far above your level stay hidden until you ask for them. Tick the ones you like and copy them for the AI to route. Needs Questie.
- **Loot advice** — NEED or GREED on every roll, in chat and on the roll window, and a score on gear tooltips against what you wear. Stat weights for every class and role.
- **Reminders** — full bags, broken gear, unspent talent points, low ammo or reagents, an unhappy pet, what a hunter's pet can learn with its training points, logging out away from an inn. Each one has its own switch.
- **An arrow on the loot you missed** — a bouncing arrow over the nearest corpse that still has loot for you, for when the sparkles are not enough.
- **Group tools** — `/scout share` sends your route to the party, and `/scout ready` says what you are short of before a dungeon.
- **A targeting macro that writes itself** — `/scout macro` targets, marks and attacks the mobs of your quests. Add mobs of your own by targeting them, and untick the quest mobs you do not want, all in one small window.
- **Which addon is slowing the game?** — `/scout addons load` measures every addon for 30 seconds and ranks them by what they cost, and `/scout addons errors` lists the Lua errors each one raised.
- **Your abilities** — `/scout abilities` lists what you have learned, with the highest rank of each.

Everything is also a button in the window: nothing has to be typed.

## Good to know

- **Questie and TomTom are optional.** `/whereis` and routes use them; the rest works without.
- **It does not play for you.** It only reads what any addon can read.
- **Privacy:** the summary includes names of party members, friends and guild. Nothing leaves your computer unless you paste it.
- **For the curious:** free companion tools in the source repository read the full snapshot and plan routes, sales and builds offline. They need Python and are optional.

---

## En español

**Pregúntale a una IA qué hacer ahora, con tu personaje real delante.** TrailScout saca una foto de tu personaje (misiones, equipo, bolsas, talentos, profesiones, grupo) que pegas en cualquier chat de IA. Funciona con cualquier clase y facción en **World of Warcraft: Forever**. Si tu juego está en español, todo el addon aparece en español.

### Empieza en un minuto

**Paso 1.** Instálalo y entra al juego. La ventana de TrailScout se abre sola.

**Paso 2.** Haz clic en una pregunta, como *¿Qué hago ahora?* Se abre una caja con tu resumen ya seleccionado.

**Paso 3.** Presiona Ctrl+C y pégalo en ChatGPT, Claude, Gemini o cualquier otro chat de IA.

### Qué hace

- **Planifica con una IA** — preguntas listas sobre tus próximos pasos, tus misiones, tus talentos, qué vender y tu equipo. O escribe la tuya: `/scout <pregunta>`.
- **Rutas** — pídele una ruta a la IA, pega la línea que te da, y `/scout route` la recorre parada por parada con puntos en el mapa. Las paradas se tachan solas al terminar cada misión, y unos botones debajo del botón flotante te mueven por la ruta con un clic.
- **Encuentra lo que sea** — `/whereis <nombre>` apunta una flecha a un NPC, un objeto, de dónde sale un objeto de misión o un miembro del grupo, y abre el mapa ahí.
- **Todas las misiones que podrías tomar** — `/scout quests` lista las misiones abiertas para ti en cualquier parte del mundo, ordenadas por XP a tu nivel, por cuánto mejora tu equipo la recompensa o por zona, y separadas en solo, grupo y calabozo. Cada misión se comprueba contra el propio juego: su nivel real y si todavía existe. Las que están muy por encima de tu nivel quedan ocultas hasta que las pidas. Marca las que te interesan y cópialas para que la IA arme la ruta. Necesita Questie.
- **Consejo de botín** — NECESIDAD o CODICIA en cada tirada, en el chat y sobre la ventana de dados, y un puntaje en los tooltips de equipo contra lo que llevas puesto. Pesos de estadísticas para cada clase y rol.
- **Avisos** — bolsas llenas, equipo roto, talentos sin gastar, poca munición o componentes, mascota descontenta, qué puede aprender la mascota del cazador con sus puntos de entrenamiento, salir del juego lejos de una posada. Cada uno se apaga por separado.
- **Una flecha sobre el botín que no viste** — una flecha que rebota sobre el cadáver más cercano que todavía tiene botín para ti, para cuando los brillos no alcanzan.
- **Herramientas de grupo** — `/scout share` le envía tu ruta al grupo, y `/scout ready` dice qué te falta antes de una mazmorra.
- **Una macro de selección que se escribe sola** — `/scout macro` selecciona, marca y ataca a los enemigos de tus misiones. Agrega enemigos tuyos seleccionándolos, y desmarca los de misión que no quieres, todo en una ventana pequeña.
- **¿Qué addon pone lento el juego?** — `/scout addons load` mide cada addon durante 30 segundos y los ordena por lo que cuestan, y `/scout addons errors` lista los errores de Lua que tuvo cada uno.
- **Tus habilidades** — `/scout abilities` lista lo que tienes aprendido, con el rango más alto de cada una.

Todo está también como botón en la ventana: no hace falta escribir nada.

### Bueno saber

- **Questie y TomTom son opcionales.** `/whereis` y las rutas los usan; lo demás funciona sin ellos.
- **No juega por ti.** Solo lee lo que cualquier addon puede leer.
- **Privacidad:** el resumen incluye nombres de miembros del grupo, amigos y hermandad. Nada sale de tu computadora si no lo pegas.
- **Para curiosos:** las herramientas gratuitas del repositorio de código leen la foto completa y planifican rutas, ventas y talentos sin conexión. Necesitan Python y son opcionales.

---

Source code, issue tracker and the optional companion tools · Código fuente, reporte de problemas y herramientas complementarias: [github.com/feliarana/trail-scout-wow](https://github.com/feliarana/trail-scout-wow)
