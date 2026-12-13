# Powersoft Suite

One iOS dylib for **Mobile Legends: Bang Bang** with both halves:

| Half | What it is | Engine |
|---|---|---|
| **ESP / aim / drone** | overlay boxes, names, health, distance, snaplines, hero discovery, camera zoom, drone view | il2cpp + UIKit overlay (`Game.mm`) |
| **Collection spoof** | showcase skin wall, collector badge, skin counts, rank/title | the game's own Lua VM (`powersoft.mm`) |
| **Auto-buy / swap** | priority item purchase, Winter Crown passive | Lua |
| **Auto Retribution / Purify / Combo** | drives the game's battle methods through the Lua VM; candidate names are probed and the hit is logged | Lua |
| **Menu** | NeverLose-style shell: title bar, left icon rail (ESP / Memory / Room / Minimap / Stream / Account / Skins / Settings), header cards, tab strips, Off/On pills, sliders | UIKit |

Both overlays sit at `UIWindowLevelAlert+1` and both are pass-through: they only
claim touches inside their own panels, so the game keeps input everywhere else.

## Build

GitHub Actions builds it — no Mac needed:

- push to `main`, or **Actions → Run workflow**
- **Artifacts → Powersoft-dylib**

Locally (macOS + Xcode CLT):

```sh
make deps
make
```

## Inject

Sideloadly: decrypted IPA + `Powersoft.dylib` in the tweak slot, sign, install.
Or `insert_dylib @executable_path/Frameworks/Powersoft.dylib` + re-sign.

## Rebrand

`src/brand.h` — name, version, accent, embedded icon, prefs namespace.
`MOD_NAME` in `.github/workflows/build.yml` — output filename.

## Offsets

ESP discovery is heuristic by design (`Game.mm` scans candidate classes, then
locks the one that walks like a hero list). If boxes stop appearing after a game
update, the class name or field offsets moved — that is the one block to re-dump,
not the whole file.
