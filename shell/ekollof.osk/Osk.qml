import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import "KeyboardLayout.js" as KeyboardLayout
import "PredictMap.js" as PredictMap

// On-screen keyboard (wvkbd terminal layout) as an omarchy shell overlay.
//
// Touch handling: the hypr-osk compositor plugin consumes all touchscreen
// input EXCEPT inside the rect we publish via the PANEL command — inside it,
// the plugin re-emits the contact as a synthetic pointer click on this layer
// surface (TapHandler works; keyboard focus never moves here). Key presses
// go back over the same unix socket as TEXT/KEY/MOD commands and are
// injected into the focused client by the plugin.
//
// Layouts: the plugin's synthetic keyboard carries the ACTIVE xkb keymap
// (LAYOUT command, any layout installed under /usr/share/X11/xkb). The main
// layer's letter grid is dumped from that keymap (ROWS command) so labels
// always match what typing produces. Config (layout + repeat rates) lives
// in ~/.config/omarchy/osk.json; the bar applet edits it via the IPC methods
// below (getState/setLayout/setRepeat).
//
// Summon = toggle: `omarchy-shell shell summon ekollof.osk '{}'` opens when
// hidden and hides when open.
Item {
  id: root

  // Injected by omarchy-shell
  property var shell: null
  property var manifest: null

  property bool opened: false
  property string currentLayer: "main"
  property bool shift: false          // one-shot: consumed by the next char
  property bool capsLock: false       // sticky upper
  property var stickyMods: ({ "ctrl": false, "alt": false, "super": false })

  // Settings, persisted in ~/.config/omarchy/osk.json
  property string layout: ""          // "us", "dk", "us(intl)"… (current; follows the active group)
  property string savedLayout: ""     // persisted default in osk.json
  property int repeatDelay: 400       // ms before hold-repeat starts
  property int repeatInterval: 60     // ms between repeats
  property bool repeatEnabled: true   // hold-to-repeat on/off (bar applet toggle)
  property int flingDecay: 320        // fling momentum decay constant (ms)
  property int flingCap: 5500         // fling entry velocity cap (px/s)
  property int dragSlop: 12           // px of movement before a touch becomes a drag
  property int longPress: 450         // ms still-hold → right click (0 = off)
  property int keyHeight: 46          // key height in Style.space units (persisted)
  property int scrollGain: 100        // two-finger scroll speed (percent)
  property bool scrollAxisPx: false   // true: axis value is pixels (terminals); false: Chromium-scaled
  property bool touchSwallow: true    // on: virtual pointer device; off: native touchscreen
  property bool predict: false        // suggestion strip (off by default; one dictionary, loaded on demand)
  property var grid: null             // letter grid from the plugin (ROWS)
  property string touchMonitor: ""    // monitor with the touch surface (plugin MON reply)
  property bool gamepad: true         // want: pad reader on (auto when a pad streams)
  property bool padActive: false      // have: plugin holds a streaming pad (push)
  property var gamepadMap: ({})       // allowlisted button/stick map (osk.json)

  // Suggestion strip state: the word currently being typed (letters typed
  // since the last space/enter/backspace-to-empty), tracked only in QML —
  // the plugin never reads the focused client's text, so the strip can go
  // stale if the user types with a physical keyboard while it is open.
  // predictWordCap bounds the tracked prefix length. Acceptance appends
  // only the completion tail (one TEXT + KEY 57 space), so the cap is
  // no longer about ring safety — it limits how stale the tracked word
  // can get before the strip hides. Past the cap the strip hides
  // (wordOverflow) until backspace catches up.
  property string currentWord: ""
  property int wordOverflow: 0
  // Focus fingerprint stamped when the tracked word starts (address +
  // class + title + workspace of the active toplevel). Acceptance never
  // deletes, but a window switch still invalidates the word: the strip
  // clears eagerly, and a context mismatch at tap time sends nothing.
  // Title moves with tabs but also with typing in some clients; a drift
  // only loses a suggestion.
  property string wordContext: ""
  readonly property string focusContext: {
    var top = Hyprland.toplevels && Hyprland.toplevels.values
      ? Hyprland.toplevels.values.find(function(w) { return w.wayland && w.wayland === ToplevelManager.activeToplevel })
      : null
    if (!top)
      return ""
    var ipc = top.lastIpcObject || {}
    var ws = ipc.workspace && ipc.workspace.name !== undefined ? String(ipc.workspace.name)
      : (top.workspace ? String(top.workspace.name || "") : "")
    return String(ipc.address || "") + "|" + String(ipc.class || "") + "|" +
           String(ipc.title || "") + "|" + ws
  }

  function clearTrackedWord() {
    root.currentWord = ""
    root.wordOverflow = 0
    root.wordContext = ""
    root.suggestions = []
  }

  // True when the tracked word was typed in the currently focused
  // context. An unknown context (no toplevel resolvable) refuses.
  function contextMatches() {
    return root.wordContext !== "" && root.focusContext !== "" &&
           root.wordContext === root.focusContext
  }
  property var suggestions: []
  readonly property int predictWordCap: 20
  // Empty while suggestions are off, so the Loader does not parse a
  // word list into the keepLoaded shell. PredictMap picks the file from
  // the xkb layout, including variants that change language (ca, ch).
  readonly property string predictSource: root.predict ? PredictMap.fileFor(root.layout) : ""
  readonly property string predictLang: {
    const src = PredictMap.fileFor(root.layout)
    const slash = src.lastIndexOf("/")
    const dot = src.lastIndexOf(".")
    if (slash < 0 || dot < 0)
      return ""
    return src.slice(slash + 1, dot)
  }
  readonly property bool predictAvailable: root.predict && predictLoader.item !== null
  readonly property int predictWords: predictLoader.item ? predictLoader.item.wordCount() : 0

  // Active XKB group tracking: the keyboard named by the last activelayout
  // event, and whether a devices query is still owed.
  property string layoutQueryKeyboard: ""
  property bool layoutQueryPending: false

  // Gamepad grid navigation (Steam-like typing): the plugin routes pad
  // buttons to `nav <action> <1|0>` lines while the panel is visible.
  // True only while a controller is operational (gamepad on + padActive).
  property bool navActive: false
  property int navRow: 2
  property int navCol: 6
  property var navHeld: ({})          // action -> true while its direction is held

  readonly property real unit: (panel.width - Style.space(8) * 2) / 15.0 // widest row (home row)
  readonly property int keyH: Style.space(root.keyHeight)
  // Key labels scale with the key height (20/15 u at the 46 u default) so
  // they don't overflow short keys or look lost on tall ones.
  readonly property real keyScale: root.keyHeight / 46.0
  readonly property int keyLabelSize: Math.round(Style.space(20) * root.keyScale)
  readonly property int keyLabelSizeSmall: Math.round(Style.space(15) * root.keyScale)
  readonly property int panelH: rowsCol.implicitHeight + Style.space(8) * 2 +
                                (root.predictAvailable && root.suggestions.length > 0 ? Style.space(30) + Style.space(3) : 0)

  function open(payloadJson) {
    if (root.opened)
      root.close()
    else
      root.show()
  }

  function close() {
    root.hide()
  }

  function show() {
    root.opened = true
    root.navRow = 2
    root.navCol = 6
    root.clampNav()
    root.updateNavActive()
    root.clearTrackedWord()
    root.refreshSuggestions()
    send("MON") // re-check which screen carries the touch surface
    // The group may have changed while the overlay was closed; mirror it
    // before the first grid is shown.
    root.requestActiveLayout("")
    syncPanel()
    // The layer surface maps asynchronously after we show; a PANEL that
    // lands first finds no mapped ekollof-osk layer, so the plugin gates
    // TEXT/KEY/nav as hidden and nothing re-sends. Re-publish once the
    // map has had time to complete (one-shot: zero steady-state cost).
    panelResync.restart()
  }

  function hide() {
    root.opened = false
    root.clearTrackedWord()
    root.shift = false
    root.capsLock = false
    stopRepeat()
    root.updateNavActive()
    for (const m in root.stickyMods)
      root.stickyMods[m] = false
    root.stickyModsChanged()
    setLayer("main")
    send("PANEL 0 0 0 0")
    send("MODS off")
  }

  function setLayer(name) {
    root.currentLayer = name
    if (name !== "main") {
      // entering a layer drops one-shot shift, keeps sticky mods
      root.shift = false
    }
    root.clampNav()
  }

  function syncPanel() {
    // Publish our rect to the plugin, normalized against the touch screen's
    // logical frame — the same frame ev.pos is normalized to. The plugin
    // reports that frame (and the monitor's name) via MON.
    const s = panel.screen
    if (!root.opened || !s || s.height <= 0)
      return
    // root.panelH, not panel.height: the window's reported height lags the
    // mapped layer surface (258 vs 101 observed)
    const ny = (s.height - root.panelH) / s.height
    const nh = root.panelH / s.height
    // @@syncPanel@@
    send("PANEL 0 " + ny.toFixed(4) + " 1 " + nh.toFixed(4))
  }

  // ---- settings -----------------------------------------------------------

  // Locale of the session decides the default layout: da_DK.UTF-8 → "dk".
  // Standard precedence LC_ALL > LC_CTYPE > LANG; territory → xkb layout.
  function defaultLayout() {
    const loc = String(Quickshell.env("LC_ALL") || Quickshell.env("LC_CTYPE") || Quickshell.env("LANG") || "")
    const m = loc.match(/^[a-zA-Z]{2,3}[_-]([a-zA-Z]{2,4})/)
    const territory = m ? m[1].toUpperCase() : ""
    const map = {
      US: "us", GB: "gb", IE: "ie", CA: "ca", AU: "us", NZ: "us", ZA: "za",
      DK: "dk", DE: "de", AT: "at", CH: "ch", ES: "es", MX: "latam", AR: "latam",
      FR: "fr", BE: "be", IT: "it", PT: "pt", BR: "br", NL: "nl", LU: "lu",
      NO: "no", SE: "se", FI: "fi", IS: "is", PL: "pl", CZ: "cz", SK: "sk",
      HU: "hu", SI: "si", HR: "hr", RS: "rs", BA: "ba", TR: "tr", GR: "gr",
      RU: "ru", UA: "ua", BY: "by", RO: "ro", BG: "bg", EE: "ee", LV: "lv",
      LT: "lt", JP: "jp", KR: "kr", CN: "cn", TW: "tw", HK: "hk", IN: "in",
      PK: "pk", IL: "il", SA: "sa", AE: "ae", TH: "th", VN: "vn", ID: "id", MY: "my"
    }
    return map[territory] || "us"
  }

  function clampInt(v, min, max, fallback) {
    const n = parseInt(v, 10)
    if (!isFinite(n))
      return fallback
    return Math.min(max, Math.max(min, n))
  }

  function applyConfig(raw) {
    let cfg = {}
    try { cfg = JSON.parse(raw || "{}") || {} } catch (e) { cfg = {} }
    let layout = String(cfg.layout || "")
    if (!/^[a-z0-9_-]+(\([a-z0-9_-]+\))?$/.test(layout))
      layout = defaultLayout()
    root.layout = layout
    root.savedLayout = layout
    root.repeatDelay = clampInt(cfg.repeatDelay, 100, 2000, 400)
    root.repeatInterval = clampInt(cfg.repeatInterval, 15, 500, 60)
    root.repeatEnabled = cfg.repeat !== undefined ? !!cfg.repeat : true // default on
    root.flingDecay = clampInt(cfg.flingDecay, 100, 800, 320)
    root.flingCap = clampInt(cfg.flingCap, 1000, 8000, 5500)
    root.dragSlop = clampInt(cfg.dragSlop, 4, 40, 12)
    root.longPress = clampInt(cfg.longPress, 0, 2000, 450)
    root.keyHeight = clampInt(cfg.keyHeight, 24, 120, 46)
    root.scrollGain = clampInt(cfg.scrollGain, 50, 200, 100)
    root.scrollAxisPx = cfg.scrollAxisPx !== undefined ? !!cfg.scrollAxisPx : false
    root.touchSwallow = cfg.touchSwallow !== undefined ? !!cfg.touchSwallow : true
    root.predict = cfg.predict !== undefined ? !!cfg.predict : false
    root.gamepad = cfg.gamepad !== undefined ? !!cfg.gamepad : true
    root.gamepadMap = root.sanitizeGamepadMap(cfg.gamepadMap)
    root.cfgLoaded = true
    // persist on first run so the applet sees the LANG-derived default too
    if (!raw || !cfg.layout || cfg.repeat === undefined || cfg.flingDecay === undefined ||
        cfg.flingCap === undefined || cfg.touchSwallow === undefined ||
        cfg.gamepad === undefined || cfg.gamepadMap === undefined || cfg.predict === undefined ||
        cfg.dragSlop === undefined || cfg.longPress === undefined ||
        cfg.scrollGain === undefined || cfg.scrollAxisPx === undefined ||
        cfg.keyHeight === undefined ||
        cfg.repeatDelay !== root.repeatDelay || cfg.repeatInterval !== root.repeatInterval)
      persistConfig()
    // pushes the (possibly changed) layout to the plugin and pulls the grid
    Qt.callLater(root.announce)
  }

  function persistConfig() {
    const helper = root.jsonHelper()
    if (!helper) {
      root.cfgSaveError = "Configuration helper unavailable"
      return
    }
    root.cfgPendingBody = JSON.stringify({
      layout: root.savedLayout,
      repeat: root.repeatEnabled,
      repeatDelay: root.repeatDelay,
      repeatInterval: root.repeatInterval,
      flingDecay: root.flingDecay,
      flingCap: root.flingCap,
      dragSlop: root.dragSlop,
      longPress: root.longPress,
      keyHeight: root.keyHeight,
      scrollGain: root.scrollGain,
      scrollAxisPx: root.scrollAxisPx,
      touchSwallow: root.touchSwallow,
      predict: root.predict,
      gamepad: root.gamepad,
      gamepadMap: root.gamepadMap
    })
    root.cfgSavePending = true
    root.startConfigSave()
  }

  function startConfigSave() {
    if (!root.cfgSavePending || root.cfgSaving || cfgSave.running)
      return
    const helper = root.jsonHelper()
    if (!helper) {
      root.cfgSavePending = false
      root.cfgSaveError = "Configuration helper unavailable"
      return
    }
    root.cfgSavePending = false
    root.cfgSaving = true
    root.cfgSaveStarted = false
    root.cfgSaveExited = false
    root.cfgSaveTimedOut = false
    root.cfgSaveError = ""
    cfgSave.command = ["/usr/bin/python3", helper, "save", root.cfgPath(), root.cfgPendingBody]
    cfgSave.running = true
  }

  // ---- IPC methods for the bar applet (omarchy-shell shell call …) --------

  function getState() {
    return JSON.stringify({
      layout: root.layout,
      repeat: root.repeatEnabled,
      repeatDelay: root.repeatDelay,
      repeatInterval: root.repeatInterval,
      flingDecay: root.flingDecay,
      flingCap: root.flingCap,
      dragSlop: root.dragSlop,
      longPress: root.longPress,
      keyHeight: root.keyHeight,
      scrollGain: root.scrollGain,
      scrollAxisPx: root.scrollAxisPx,
      touchSwallow: root.touchSwallow,
      predict: root.predict,
      predictWords: root.predictWords,
      predictLang: root.predictLang,
      predictAvailable: root.predictAvailable,
      gamepad: root.gamepad,
      gamepadMap: root.gamepadMap,
      padActive: root.padActive,
      gridLoaded: !!root.grid,
      opened: root.opened,
      loadError: root.cfgLoadError,
      saveError: root.cfgSaveError
    })
  }

  function setLayout(arg) {
    const layout = String(arg || "").trim()
    if (!/^[a-z0-9_-]+(\([a-z0-9_-]+\))?$/.test(layout)) {
      console.warn("[ekollof.osk] setLayout: bad layout " + layout)
      return "err bad layout"
    }
    root.layout = layout
    root.savedLayout = layout
    root.announced = false // layout changed: re-handshake
    persistConfig()
    Qt.callLater(root.announce)
    return "ok"
  }

  // ---- follow the active XKB group ---------------------------------------
  // activelayout names the keyboard and the layout's display name; LAYOUT
  // wants the xkb code, so read the named keyboard from hyprctl instead of
  // parsing that second field. The plugin's own hypr-osk-vk raises the event
  // too when our LAYOUT lands, so it and other non-typing devices are skipped
  // to keep the handshake from feeding back into the listener.
  function isTypedKeyboard(name) {
    var n = String(name || "")
    if (/^hypr-osk-vk(-\d+)?$/.test(n)) return false
    if (/^hl-virtual-keyboard(-.*)?$/.test(n)) return false
    if (/^openlinkhub-virtual-(keyboard|mouse)(-\d+)?$/.test(n)) return false
    if (/^(power-button|sleep-button|lid-switch|video-bus)(-\d+)?$/.test(n)) return false
    return !/-(wmi-hotkeys|wireless-radio-control|consumer-control)(-\d+)?$/.test(n)
  }

  function eventKeyboard(event) {
    var parts = null
    try {
      if (event && event.parse)
        parts = event.parse(2)
    } catch (e) {
    }
    if (!parts)
      parts = String(event && event.data ? event.data : "").split(",")
    return String(parts[0] || "")
  }

  function requestActiveLayout(keyboardName) {
    root.layoutQueryKeyboard = String(keyboardName || "")
    root.layoutQueryPending = true
    layoutQueryTimer.restart()
  }

  function runLayoutQuery() {
    if (devicesProc.running)
      return
    root.layoutQueryPending = false
    devicesProc.running = true
  }

  // With no event-named keyboard (a sync on open), take the typed device
  // furthest through the seat's layout list; a seat in lockstep reads the
  // same whichever device answers.
  function pickKeyboard(keyboards) {
    var best = null
    for (var i = 0; i < keyboards.length; i++) {
      var keyboard = keyboards[i]
      if (!keyboard || !root.isTypedKeyboard(keyboard.name) || !keyboard.layout)
        continue
      if (!best || (Number(keyboard.active_layout_index) || 0) > (Number(best.active_layout_index) || 0))
        best = keyboard
    }
    return best
  }

  // `layout` is the whole configured list ("us,il"), not the active entry;
  // active_layout_index picks the entry, and `variant` is the parallel list
  // of per-layout variants. Compose the LAYOUT spec (us, il, us(intl)).
  function activeLayoutName(keyboard) {
    var names = String(keyboard && keyboard.layout ? keyboard.layout : "")
      .split(",").map(function(name) { return name.trim() }).filter(function(name) { return name !== "" })
    if (names.length === 0)
      return ""
    var variants = String(keyboard && keyboard.variant ? keyboard.variant : "")
      .split(",").map(function(name) { return name.trim() })
    var index = Number(keyboard.active_layout_index) || 0
    if (index < 0 || index >= names.length)
      index = 0
    var variant = variants[index] || ""
    return variant ? names[index] + "(" + variant + ")" : names[index]
  }

  function applyActiveLayout(raw) {
    var data = null
    try {
      data = JSON.parse(raw || "{}")
    } catch (e) {
      return
    }
    var keyboards = data && Array.isArray(data.keyboards) ? data.keyboards : []
    var keyboard = null
    if (root.layoutQueryKeyboard !== "") {
      for (var i = 0; i < keyboards.length; i++) {
        if (keyboards[i] && String(keyboards[i].name) === root.layoutQueryKeyboard) {
          keyboard = keyboards[i]
          break
        }
      }
      if (!keyboard || !root.isTypedKeyboard(keyboard.name))
        return
    } else {
      keyboard = root.pickKeyboard(keyboards)
    }
    if (!keyboard)
      return
    root.followLayout(root.activeLayoutName(keyboard))
  }

  function followLayout(arg) {
    const layout = String(arg || "").trim()
    if (!root.cfgLoaded || !/^[a-z0-9_-]+(\([a-z0-9_-]+\))?$/.test(layout))
      return
    if (layout === root.layout)
      return
    root.layout = layout
    root.announced = false // re-send LAYOUT and pull the new grid
    // Session-only: the layout saved in osk.json remains the user's default.
    Qt.callLater(root.announce)
  }

  function setRepeat(arg) {
    const parts = String(arg || "").trim().split(/[\s,]+/)
    if (parts.length !== 2)
      return "err need 'delay interval'"
    root.repeatDelay = clampInt(parts[0], 100, 2000, root.repeatDelay)
    root.repeatInterval = clampInt(parts[1], 15, 500, root.repeatInterval)
    persistConfig()
    return "ok"
  }

  function setRepeatEnabled(arg) {
    const v = String(arg || "").trim().toLowerCase()
    if (v !== "on" && v !== "off" && v !== "true" && v !== "false" && v !== "1" && v !== "0")
      return "err need on|off"
    root.repeatEnabled = (v === "on" || v === "true" || v === "1")
    persistConfig()
    return "ok"
  }

  function setKeyHeight(arg) {
    const v = clampInt(String(arg || "").trim(), 24, 120, root.keyHeight)
    root.keyHeight = v
    persistConfig()
    return "ok"
  }

  function setFling(arg) {
    const parts = String(arg || "").trim().split(/[\s,]+/)
    if (parts.length !== 2)
      return "err need 'decay cap'"
    root.flingDecay = clampInt(parts[0], 100, 800, root.flingDecay)
    root.flingCap = clampInt(parts[1], 1000, 8000, root.flingCap)
    persistConfig()
    send("FLING " + root.flingDecay + " " + root.flingCap)
    return "ok"
  }

  function setPointer(arg) {
    const parts = String(arg || "").trim().split(/[\s,]+/)
    if (parts.length !== 2)
      return "err need 'slop longPress'"
    root.dragSlop = clampInt(parts[0], 4, 40, root.dragSlop)
    root.longPress = clampInt(parts[1], 0, 2000, root.longPress)
    persistConfig()
    send("POINTER " + root.dragSlop + " " + root.longPress)
    return "ok"
  }

  function setScroll(arg) {
    const parts = String(arg || "").trim().split(/[\s,]+/)
    root.scrollGain = clampInt(parts[0], 50, 200, root.scrollGain)
    if (parts.length >= 2) {
      const v = parts[1].toLowerCase()
      root.scrollAxisPx = (v === "1" || v === "on" || v === "true")
    }
    persistConfig()
    send("SCROLL " + root.scrollGain + " " + (root.scrollAxisPx ? "1" : "0"))
    return "ok"
  }

  function setScrollAxis(arg) {
    const v = String(arg || "").trim().toLowerCase()
    if (v !== "on" && v !== "off" && v !== "true" && v !== "false" && v !== "1" && v !== "0")
      return "err need on|off"
    root.scrollAxisPx = (v === "on" || v === "true" || v === "1")
    persistConfig()
    send("SCROLL " + root.scrollGain + " " + (root.scrollAxisPx ? "1" : "0"))
    return "ok"
  }

  function setPredict(arg) {
    const v = String(arg || "").trim().toLowerCase()
    if (v !== "on" && v !== "off" && v !== "true" && v !== "false" && v !== "1" && v !== "0")
      return "err need on|off"
    root.predict = (v === "on" || v === "true" || v === "1")
    if (!root.predict) {
      root.clearTrackedWord()
    } else {
      root.refreshSuggestions()
    }
    persistConfig()
    return "ok"
  }

  function setTouchSwallow(arg) {
    const v = String(arg || "").trim().toLowerCase()
    if (v !== "on" && v !== "off" && v !== "true" && v !== "false" && v !== "1" && v !== "0")
      return "err need on|off"
    root.touchSwallow = (v === "on" || v === "true" || v === "1")
    persistConfig()
    send("SWALLOW " + (root.touchSwallow ? "1" : "0"))
    return "ok"
  }

  function setGamepad(arg) {
    const v = String(arg || "").trim().toLowerCase()
    if (v !== "on" && v !== "off" && v !== "toggle" && v !== "true" && v !== "false" && v !== "1" && v !== "0")
      return "err need on|off|toggle"
    if (v === "toggle")
      root.gamepad = !root.gamepad
    else
      root.gamepad = (v === "on" || v === "true" || v === "1")
    persistConfig()
    send("GAMEPAD " + (root.gamepad ? "on" : "off"))
    root.updateNavActive()
    return root.gamepad ? "on" : "off"
  }

  readonly property var padActNames: [
    "none", "enter", "escape", "backspace", "space", "tab",
    "up", "down", "left", "right", "menu", "toggleOsk",
    "commit", "close", "navUp", "navDown", "navLeft", "navRight",
    "leftClick", "rightClick"
  ]
  readonly property var padCtrlNames: [
    "a", "b", "x", "y", "dpadUp", "dpadDown", "dpadLeft", "dpadRight",
    "lb", "rb", "lt", "rt", "select", "start", "guide", "lsClick", "rsClick",
    "leftPadClick", "rightPadClick"
  ]

  function defaultGamepadMap() {
    return {
      pointer: "rightStick,rightPad",
      scroll: "leftStick",
      desktop: {
        a: "enter", b: "escape", x: "backspace", y: "space",
        dpadUp: "up", dpadDown: "down", dpadLeft: "left", dpadRight: "right",
        select: "tab", start: "menu", guide: "toggleOsk",
        rt: "leftClick", lt: "rightClick",
        rightPadClick: "leftClick", leftPadClick: "rightClick"
      },
      osk: {
        a: "commit", b: "close", x: "backspace", y: "space",
        dpadUp: "navUp", dpadDown: "navDown", dpadLeft: "navLeft", dpadRight: "navRight",
        select: "tab", start: "menu", guide: "toggleOsk",
        rt: "leftClick", lt: "rightClick",
        rightPadClick: "leftClick", leftPadClick: "rightClick"
      }
    }
  }

  function sanitizeGamepadMap(raw) {
    const d = root.defaultGamepadMap()
    const src = (raw && typeof raw === "object") ? raw : {}
    const analogOk = /^(none|leftStick|rightStick|rightPad)(,(leftStick|rightStick|rightPad))*$/
    let pointer = String(src.pointer || d.pointer)
    let scroll = String(src.scroll || d.scroll)
    if (!analogOk.test(pointer))
      pointer = d.pointer
    if (!analogOk.test(scroll))
      scroll = d.scroll
    function table(v, fallback) {
      const out = {}
      const srcT = (v && typeof v === "object") ? v : {}
      for (let i = 0; i < root.padCtrlNames.length; i++) {
        const k = root.padCtrlNames[i]
        const a = String(srcT[k] !== undefined ? srcT[k] : (fallback[k] || "none"))
        out[k] = root.padActNames.indexOf(a) >= 0 ? a : (fallback[k] || "none")
      }
      return out
    }
    return { pointer: pointer, scroll: scroll, desktop: table(src.desktop, d.desktop), osk: table(src.osk, d.osk) }
  }

  function padBtnCsv(table) {
    const t = table || {}
    const parts = []
    for (let i = 0; i < root.padCtrlNames.length; i++) {
      const k = root.padCtrlNames[i]
      if (t[k] && t[k] !== "none")
        parts.push(k + "=" + t[k])
    }
    return parts.join(",")
  }

  function sendGamepadMap() {
    const m = root.sanitizeGamepadMap(root.gamepadMap)
    root.gamepadMap = m
    send("PADMAP pointer=" + m.pointer + " scroll=" + m.scroll)
    send("PADBTN d " + root.padBtnCsv(m.desktop))
    send("PADBTN o " + root.padBtnCsv(m.osk))
  }

  function setGamepadMap(arg) {
    let raw = arg
    if (typeof arg === "string") {
      try { raw = JSON.parse(arg) } catch (e) { return "err bad json" }
    }
    root.gamepadMap = root.sanitizeGamepadMap(raw)
    persistConfig()
    root.sendGamepadMap()
    return "ok"
  }

  // ---- IPC: the bar applet (and scripts) drive settings through here -----
  // `omarchy-shell ekollof.osk <method> [args…]`. The shell target's generic
  // `call` verb is currently broken for panel plugins, so the applet routes
  // through this dedicated target instead.
  IpcHandler {
    target: "ekollof.osk"

    function ping(): string { return "pong" }

    function getState(): string { return root.getState() }

    function setLayout(layout: string): string { return root.setLayout(layout) }

    function setRepeat(delay: string, interval: string): string {
      return root.setRepeat(delay + " " + interval)
    }

    function setRepeatEnabled(on: string): string {
      return root.setRepeatEnabled(on)
    }

    function setKeyHeight(height: string): string {
      return root.setKeyHeight(height)
    }

    function setFling(decay: string, cap: string): string {
      return root.setFling(decay + " " + cap)
    }

    function setPointer(slop: string, hold: string): string {
      return root.setPointer(slop + " " + hold)
    }

    function setScroll(gain: string): string {
      return root.setScroll(gain)
    }

    function setScrollAxis(on: string): string {
      return root.setScrollAxis(on)
    }

    function setTouchSwallow(on: string): string {
      return root.setTouchSwallow(on)
    }

    function setPredict(on: string): string {
      return root.setPredict(on)
    }

    function setGamepad(on: string): string {
      return root.setGamepad(on)
    }

    function setGamepadMap(json: string): string {
      return root.setGamepadMap(json)
    }

    function toggle(): string {
      root.open("{}")
      return root.opened ? "open" : "closed"
    }
  }

  // ---- plugin socket ------------------------------------------------------
  // On unix sockets connect() can complete synchronously DURING component
  // creation, so signals may fire before the Loader's item is assigned and
  // before the config file loads. announce() only fires once BOTH sides are
  // ready, and re-arms until it succeeds; the plugin also pushes the grid
  // on every client connect, so a lost announce self-heals anyway.
  property bool sockReady: false
  property bool cfgLoaded: false
  property bool cfgLoadStarted: false
  property bool cfgLoadExited: false
  property bool cfgLoadTimedOut: false
  property string cfgLoadError: ""
  property bool cfgSaving: false
  property bool cfgSaveStarted: false
  property bool cfgSaveExited: false
  property bool cfgSavePending: false
  property bool cfgSaveTimedOut: false
  property string cfgSaveError: ""
  property string cfgPendingBody: ""
  property bool announced: false

  function connected() {
    const s = sockLoader.item
    return !!(s && s.connected)
  }

  function send(line) {
    const s = sockLoader.item
    if (s && s.connected) {
      s.write(line + "\n")
      s.flush() // write() queues; flush puts it on the wire now
      return
    }
    // Quickshell persists console.warn. A dropped TEXT/KEY/MOD line is a
    // keystroke, so a disconnect must not record it.
    if (/^(TEXT|KEY|MODS?)( |$)/.test(line))
      return
    console.warn("[ekollof.osk] socket down, dropping: " + line)
  }

  // Handshake: layout first, then the plugin replies with the grid (and
  // pushes a fresh one after every LAYOUT)
  function announce() {
    if (!root.cfgLoaded || root.announced || !connected())
      return
    root.announced = true
    send("LAYOUT " + root.layout)
    send("ROWS")
    send("MON")
    send("FLING " + root.flingDecay + " " + root.flingCap)
    send("POINTER " + root.dragSlop + " " + root.longPress)
    send("SCROLL " + root.scrollGain + " " + (root.scrollAxisPx ? "1" : "0"))
    send("SWALLOW " + (root.touchSwallow ? "1" : "0"))
    send("GAMEPAD " + (root.gamepad ? "on" : "off"))
    root.sendGamepadMap()
    if (root.opened)
      Qt.callLater(root.syncPanel)
  }

  function handleReply(line) {
    if (line === "toggle") {
      root.open("{}")
      return
    }
    if (line.indexOf("grid ") === 0) {
      try {
        root.grid = JSON.parse(line.substring(5))
        root.clampNav()
      } catch (e) {
        console.warn("[ekollof.osk] bad grid reply: " + e)
      }
    } else if (line.indexOf("nav ") === 0) {
      const p = line.split(/\s+/)
      root.navEvent(p[1] || "", p[2] === "1")
    } else if (line.indexOf("pad ") === 0) {
      const p = line.split(/\s+/)
      root.gamepad = p[1] === "1"
      root.padActive = p[2] === "1"
      root.updateNavActive()
    } else if (line.indexOf("mon ") === 0) {
      // "mon <name> x y w h" — the monitor whose frame touch ev.pos is
      // normalized against; dock the keyboard there
      const name = line.split(/\s+/)[1] || ""
      if (name && name !== root.touchMonitor) {
        // @@touch-monitor@@
        root.touchMonitor = name
        Qt.callLater(root.syncPanel)
      }
    }
  }

  Loader {
    id: sockLoader
    active: true
    sourceComponent: Socket {
      path: Quickshell.env("XDG_RUNTIME_DIR") + "/hypr-osk.sock"
      connected: true
      parser: SplitParser {
        onRead: function(line) { root.handleReply(line) }
      }
      onConnectedChanged: {
        // @@socket@@
        root.sockReady = connected
        if (!connected) {
          root.announced = false
          retryTimer.restart() // server dropped us; quickshell won't redial on its own
        } else {
          Qt.callLater(root.announce)
        }
      }
      onError: retryTimer.restart()
    }
  }

  // Safety net for any missed announce (races between file load, connects
  // and layout switches): retry every 2s while the handshake is incomplete.
  // `running` is bound, so a completed handshake stops the timer entirely —
  // an idle session carries zero active timers.
  Timer {
    interval: 2000
    running: root.cfgLoaded && (!root.announced || !connected())
    repeat: true
    onTriggered: root.announce()
  }

  // One-shot delayed PANEL re-publish after show(): the layer surface maps
  // asynchronously, and a pre-map PANEL leaves the plugin gating us hidden.
  Timer {
    id: panelResync
    interval: 800
    onTriggered: {
      if (root.opened)
        root.syncPanel()
    }
  }

  Timer {
    id: retryTimer
    interval: 1500
    onTriggered: {
      // a fresh Socket object is the only way to retry a failed connect
      sockLoader.active = false
      sockLoader.active = true
    }
  }

  // activelayout arrives on Hyprland's event socket. Coalesce briefly:
  // `switchxkblayout all next` emits one event per keyboard for one switch.
  Timer {
    id: layoutQueryTimer
    interval: 50
    onTriggered: root.runLayoutQuery()
  }

  Process {
    id: devicesProc
    command: ["/bin/sh", "-c", "/usr/bin/hyprctl -j devices 2>/dev/null | /usr/bin/head -c 65536"]
    stdout: StdioCollector {
      id: devicesOut
      waitForEnd: true
    }
    onExited: function(code) {
      devicesKill.stop()
      if (code === 0)
        root.applyActiveLayout(devicesOut.text)
      if (root.layoutQueryPending)
        layoutQueryTimer.restart()
    }
  }

  // hyprctl talks to the compositor socket: a wedged compositor would hang
  // the query forever. Same timer-kill discipline as the config loader.
  Timer {
    id: devicesTimeout
    interval: 5000
    running: devicesProc.running
    onTriggered: {
      devicesProc.running = false
      devicesKill.start()
    }
  }

  Timer {
    id: devicesKill
    interval: 1000
    onTriggered: {
      if (devicesProc.running)
        devicesProc.signal(9)
    }
  }

  // A focus switch invalidates the tracked word: its prefix lives in the
  // previous window now. Clear eagerly (cheaper than re-checking later,
  // and the strip must not outlive its context).
  Connections {
    target: ToplevelManager
    function onActiveToplevelChanged() {
      if (root.currentWord.length > 0 || root.wordOverflow > 0)
        root.clearTrackedWord()
    }
  }

  Connections {
    target: Hyprland

    function onRawEvent(event) {
      if (!event || !event.name)
        return
      // A reload can add or remove groups without a switch, leaving the
      // overlay on a layout the seat no longer has.
      if (event.name === "configreloaded") {
        root.requestActiveLayout("")
        return
      }
      if (event.name !== "activelayout")
        return
      var keyboard = root.eventKeyboard(event)
      if (!root.isTypedKeyboard(keyboard))
        return
      root.requestActiveLayout(keyboard)
    }
  }

  // ---- config file --------------------------------------------------------
  // FileView is not used: it blocks, follows symlinks, and has no size cap.
  // osk-json.py opens the path with O_NOFOLLOW, checks owner/type, and caps
  // the read/write at 8 KiB.

  function cfgPath() {
    const base = Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")
    return base + "/omarchy/osk.json"
  }

  function jsonHelper() {
    const d = root.manifest && root.manifest.__sourceDir ? String(root.manifest.__sourceDir) : ""
    if (d.charAt(0) === "/" && d.indexOf("..") === -1)
      return d + "/osk-json.py"
    const u = Qt.resolvedUrl("osk-json.py").toString()
    if (u.indexOf("file://") === 0)
      return decodeURIComponent(u.slice(7))
    return ""
  }

  function startConfigLoad() {
    const helper = root.jsonHelper()
    if (!helper) {
      root.cfgLoadError = "Configuration helper unavailable"
      root.applyConfig("")
      return
    }
    root.cfgLoadStarted = false
    root.cfgLoadExited = false
    root.cfgLoadTimedOut = false
    root.cfgLoadError = ""
    cfgLoad.command = ["/usr/bin/python3", helper, "load", root.cfgPath()]
    cfgLoad.running = true
  }

  Timer {
    id: cfgLoadTimeout
    interval: 3000
    running: cfgLoad.running
    onTriggered: {
      root.cfgLoadTimedOut = true
      root.cfgLoadError = "Configuration load timed out"
      cfgLoad.running = false
      cfgLoadKill.start()
      if (!root.cfgLoaded)
        root.applyConfig("")
    }
  }

  Timer {
    id: cfgLoadKill
    interval: 1000
    onTriggered: {
      if (cfgLoad.running)
        cfgLoad.signal(9)
    }
  }

  Process {
    id: cfgLoad
    stdout: StdioCollector {
      id: cfgLoadOut
      waitForEnd: true
    }
    onStarted: root.cfgLoadStarted = true
    onExited: function(code) {
      root.cfgLoadExited = true
      cfgLoadKill.stop()
      if (root.cfgLoadTimedOut) {
        root.cfgLoadTimedOut = false
        return
      }
      if (root.cfgLoaded)
        return
      root.applyConfig(code === 0 ? cfgLoadOut.text : "")
    }
    onRunningChanged: function() {
      if (cfgLoad.running || root.cfgLoadStarted || root.cfgLoadExited || root.cfgLoaded)
        return
      root.cfgLoadError = "Could not start config loader"
      root.applyConfig("")
    }
  }

  Process {
    id: cfgSave
    onStarted: root.cfgSaveStarted = true
    onExited: function(code) {
      root.cfgSaveExited = true
      cfgSaveKill.stop()
      const timedOut = root.cfgSaveTimedOut
      root.cfgSaveTimedOut = false
      root.cfgSaving = false
      if (code !== 0 || timedOut)
        root.cfgSaveError = timedOut ? "Saving settings timed out" : "Could not save settings"
      else
        root.cfgSaveError = ""
      if (root.cfgSavePending)
        root.startConfigSave()
    }
    onRunningChanged: function() {
      if (cfgSave.running || root.cfgSaveStarted || root.cfgSaveExited || !root.cfgSaving)
        return
      root.cfgSaving = false
      root.cfgSaveError = "Could not start config writer"
      if (root.cfgSavePending)
        root.startConfigSave()
    }
  }

  Timer {
    id: cfgSaveTimeout
    interval: 3000
    running: cfgSave.running
    onTriggered: {
      root.cfgSaveTimedOut = true
      root.cfgSaveError = "Saving settings timed out"
      cfgSave.running = false
      cfgSaveKill.start()
    }
  }

  Timer {
    id: cfgSaveKill
    interval: 1000
    onTriggered: {
      if (cfgSave.running)
        cfgSave.signal(9)
    }
  }

  // press-and-hold auto-repeat (all char/code keys) — one key held at a time
  // on touch, so a single root timer works for every key
  function startRepeat(k, key) {
    if (!root.repeatEnabled)
      return
    repeatTimer.key = key
    repeatTimer.code = k.t === "code" ? (k.c || 0) : 0
    repeatTimer.text = k.t === "char" ? (resolveChar(k) || "") : ""
    repeatTimer.fired = false
    repeatTimer.interval = Math.max(100, root.repeatDelay)
    repeatTimer.restart()
  }

  function stopRepeat() {
    repeatTimer.stop()
  }

  // Qt's V4 regex returns false for \p{L}/\p{Lu} unicode property
  // escapes, so letter tests use a portable ASCII+cased range check.
  function isLetterChar(ch) {
    if (!ch || ch.length !== 1)
      return false
    const c = ch.charCodeAt(0)
    return (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c >= 0xC0
  }

  // Letters a dictionary can contain. Narrower than isLetterChar, which
  // also treats Cyrillic and symbols as letters so caps lock still works
  // on layouts with no word list. × and ÷ sit inside Latin-1 and are not
  // letters. A suggestion is rejected unless every character passes this,
  // so a word list cannot smuggle a newline (the plugin turns \\n in TEXT
  // into Enter) or a second socket command.
  function isWordChar(ch) {
    if (!ch || ch.length !== 1)
      return false
    const c = ch.charCodeAt(0)
    if ((c >= 65 && c <= 90) || (c >= 97 && c <= 122))
      return true
    if (c === 0xD7 || c === 0xF7)
      return false
    if (c >= 0xC0 && c <= 0x024F)
      return true
    if (c >= 0x1E00 && c <= 0x1EFF)
      return true
    return false
  }

  function isWordString(s) {
    if (!s)
      return false
    for (let i = 0; i < s.length; i++) {
      if (!root.isWordChar(s[i]))
        return false
    }
    return true
  }

  function isUpperChar(ch) {
    if (!ch)
      return false
    const c = ch.charCodeAt(0)
    return (c >= 65 && c <= 90) || (c >= 0xC0 && c <= 0xDE && c !== 0xD7)
  }

  // caps lock shifts letters only; caps+shift gives lowercase (real caps)
  function resolveChar(k) {
    const isLetter = root.isLetterChar(k.l || "")
    const wantUpper = k.s && (root.shift ? (root.capsLock ? false : true) : (root.capsLock && isLetter))
    if (wantUpper)
      return k.s
    if (root.shift && root.capsLock && isLetter && k.s)
      return k.l
    return k.l
  }

  Timer {
    id: repeatTimer
    interval: 400
    repeat: true // one-shot would fire a single repeat then stop: hold = no autorepeat
    property int code: 0
    property string text: "" // char keys repeat as TEXT, resolved at press time
    property bool fired: false
    property QtObject key: null
    onTriggered: {
      if (!fired) {
        fired = true
        interval = Math.max(15, root.repeatInterval)
        if (text !== "")
          clearOneShot() // phone-style: one-shot mods apply to exactly one char
      }
      if (key)
        key.repeatFired = true
      if (code > 0) {
        send("KEY " + code + " 1")
        send("KEY " + code + " 0")
        if (code === 14)
          root.noteBackspace()
        else if (code === 57 || code === 28)
          root.noteWordBoundary()
      } else if (text !== "") {
        send("TEXT " + text)
        root.noteChar(text)
      }
    }
  }

  function sendMod(name, on) {
    send("MOD " + name + (on ? " on" : " off"))
  }

  function clearOneShot() {
    // phone-style: shift and held mods apply to exactly one key, then clear
    let changed = false
    for (const m in root.stickyMods) {
      if (root.stickyMods[m]) {
        root.stickyMods[m] = false
        sendMod(m, false)
        changed = true
      }
    }
    if (changed)
      root.stickyModsChanged()
    if (root.shift)
      root.shift = false
  }

  // ---- suggestion strip ----------------------------------------------------
  // The tracked word is QML-only state built from our own taps (the plugin
  // injects into the focused client without reading it back). Letters
  // extend it, space/enter end it, backspace trims it. Any other code key
  // (arrows, Tab, Esc…) ends it too — the caret may have moved.
  function noteChar(ch) {
    if (!root.predictAvailable)
      return
    if (!root.isWordChar(ch)) {
      root.clearTrackedWord()
      root.refreshSuggestions()
      return
    }
    if (root.wordOverflow > 0 || root.currentWord.length >= root.predictWordCap) {
      root.wordOverflow++
      root.suggestions = []
      return
    }
    // First letter of a word stamps the input context it was typed in;
    // a mismatch means the word belongs to a previous context.
    if (root.currentWord.length === 0) {
      root.wordContext = root.focusContext
    } else if (!root.contextMatches()) {
      root.clearTrackedWord()
      root.wordContext = root.focusContext
    }
    root.currentWord += ch
    root.refreshSuggestions()
  }

  function noteBackspace() {
    if (!root.predictAvailable)
      return
    if (root.wordOverflow > 0) {
      root.wordOverflow--
      if (root.wordOverflow === 0)
        root.refreshSuggestions()
      return
    }
    root.currentWord = root.currentWord.slice(0, -1)
    root.refreshSuggestions()
  }

  function noteWordBoundary() {
    if (!root.predictAvailable)
      return
    root.clearTrackedWord()
    root.refreshSuggestions()
  }

  function refreshSuggestions() {
    const mod = predictLoader.item
    if (!root.predictAvailable || !mod || root.wordOverflow > 0 ||
        root.currentWord.length < 2 || root.currentWord.length > root.predictWordCap) {
      root.suggestions = []
      return
    }
    // Fetch one extra so dropping the exact-word echo (which needs no
    // commit) still leaves up to three real completions.
    try {
      var next = mod.suggest(root.currentWord, 4)
      var lower = root.currentWord.toLowerCase()
      next = next.filter(function(w) { return String(w).toLowerCase() !== lower })
      root.suggestions = next.slice(0, 3)
    } catch (e) {
      root.loadError = "predict: " + e
      root.suggestions = []
    }
  }

  // Non-destructive acceptance: insert only the part of the suggestion
  // that extends the tracked prefix. This platform cannot verify the
  // caret or field (no text-input readback), so deleting the prefix —
  // by backspace — could erase unrelated text after a caret move or
  // field switch inside the same window. Appending can only ever add
  // the completion's tail. The focus fingerprint remains as a
  // stale-strip guard: a window switch clears the word, and a mismatch
  // at tap time sends nothing at all.
  function commitSuffix(typed, word) {
    if (!typed || !word)
      return ""
    var t = String(typed).toLowerCase()
    var w = String(word).toLowerCase()
    if (w.indexOf(t) !== 0)
      return ""
    return String(word).substring(typed.length)
  }

  function commitSuggestion(word) {
    if (!root.predictAvailable || typeof word !== "string" || root.wordOverflow > 0)
      return
    if (!root.contextMatches()) {
      root.clearTrackedWord()
      return
    }
    if (root.suggestions.indexOf(word) < 0)
      return
    if (!root.isWordString(word) || word.length > 64)
      return
    // Casing: the typed prefix already carries its case ("Hel" + "lo"
    // reads "Hello"), so only an all-caps prefix needs the tail shouted
    // too. Everything else appends the dictionary tail as-is.
    var suffix = root.commitSuffix(root.currentWord, word)
    if (root.currentWord.length > 1 &&
        root.currentWord === root.currentWord.toUpperCase())
      suffix = suffix.toUpperCase()
    if (!root.isWordString(suffix) || suffix.length > 80)
      return
    root.stopRepeat()
    if (suffix.length > 0)
      send("TEXT " + suffix)
    // Same key as the space bar (evdev 57), so the next letter starts a
    // new word in the client and in the tracker.
    send("KEY 57 1")
    send("KEY 57 0")
    root.clearTrackedWord()
  }

  function activate(k) {
    switch (k.t) {
    case "char": {
      const ch = resolveChar(k)
      send("TEXT " + ch)
      root.noteChar(ch)
      clearOneShot()
      break
    }
    case "code":
      send("KEY " + k.c + " 1")
      send("KEY " + k.c + " 0")
      if (k.c === 14)
        root.noteBackspace()
      else
        root.noteWordBoundary()
      clearOneShot()
      break
    case "mod": {
      root.stickyMods[k.m] = !root.stickyMods[k.m]
      root.stickyModsChanged()
      sendMod(k.m, root.stickyMods[k.m])
      break
    }
    case "shift":
      root.shift = !root.shift
      break
    case "caps":
      root.capsLock = !root.capsLock
      if (root.capsLock)
        root.shift = false
      break
    case "layer":
      setLayer(k.to)
      break
    case "back":
      setLayer("main")
      break
    }
  }

  // ---- gamepad grid navigation --------------------------------------------
  // Highlight-committed typing: D-pad / left stick move, A commits, X =
  // backspace, Y = space, B closes. Movement repeats while held (navTimer);
  // commits reuse activate() + the hold-repeat machinery with no key item.
  // The highlight is only active while a controller is operational: without
  // it navActive stays false so no key (e.g. 'h' at the default 2,6) shows
  // highlighted.

  function updateNavActive() {
    const want = root.opened && root.gamepad && root.padActive
    if (want === root.navActive)
      return
    root.navActive = want
    if (!want) {
      root.navHeld = {}
      navTimer.stop()
      stopRepeat()
    }
  }

  function navRows() {
    return KeyboardLayout.rows(root.currentLayer, root.grid)
  }

  function clampNav() {
    const rows = root.navRows()
    if (!rows.length)
      return
    root.navRow = Math.min(Math.max(0, root.navRow), rows.length - 1)
    const cols = rows[root.navRow].length
    root.navCol = cols ? Math.min(Math.max(0, root.navCol), cols - 1) : 0
  }

  function navStep(dx, dy) {
    if (!root.opened)
      return
    const rows = root.navRows()
    if (!rows.length)
      return
    root.navRow = Math.min(Math.max(0, root.navRow + dy), rows.length - 1)
    const cols = rows[root.navRow].length
    root.navCol = cols ? Math.min(Math.max(0, root.navCol + dx), cols - 1) : 0
  }

  function navCommitKey() {
    const rows = root.navRows()
    if (!rows.length || !rows[root.navRow])
      return null
    return rows[root.navRow][root.navCol] || null
  }

  function navEvent(action, press) {
    if (!root.opened || !root.navActive)
      return
    const dirs = { up: [0, -1], down: [0, 1], left: [-1, 0], right: [1, 0] }
    if (action in dirs) {
      if (press) {
        const d = dirs[action]
        root.navStep(d[0], d[1])
        root.navHeld[action] = true
        root.navHeldChanged()
        navTimer.interval = Math.max(100, root.repeatDelay)
        navTimer.restart()
      } else {
        delete root.navHeld[action]
        root.navHeldChanged()
        if (!Object.keys(root.navHeld).length)
          navTimer.stop()
      }
      return
    }
    if (!press)
      { if (action === "commit" || action === "back" || action === "space") root.stopRepeat(); return }
    if (action === "commit") {
      const k = root.navCommitKey()
      if (k && (k.t === "char" || k.t === "code")) {
        root.startRepeat(k, null)
        root.activate(k)
      } else if (k) {
        root.activate(k) // mods / shift / caps / layers toggle, no repeat
      }
    } else if (action === "back") {
      const k = { t: "code", c: 14 }
      root.startRepeat(k, null)
      root.activate(k)
    } else if (action === "space") {
      const k = { t: "code", c: 57 }
      root.startRepeat(k, null)
      root.activate(k)
    } else if (action === "close") {
      root.close()
    }
  }

  Timer {
    id: navTimer
    interval: 400
    repeat: true
    onTriggered: {
      interval = Math.max(15, root.repeatInterval)
      const dirs = { up: [0, -1], down: [0, 1], left: [-1, 0], right: [1, 0] }
      for (const a in root.navHeld) {
        if (dirs[a])
          root.navStep(dirs[a][0], dirs[a][1])
      }
      if (!Object.keys(root.navHeld).length)
        navTimer.stop()
    }
  }

  // ---- window ------------------------------------------------------------
  PanelWindow {
    id: panel
    visible: root.opened
    screen: root.touchMonitor
            ? (Quickshell.screens.find(s => s.name === root.touchMonitor) ?? null)
            : null
    anchors {
      left: true
      bottom: true
      right: true
    }
    exclusiveZone: root.opened ? root.panelH : 0
    color: "transparent"
    WlrLayershell.namespace: "ekollof-osk"
    WlrLayershell.layer: WlrLayer.Top
    // Never take keyboard focus: taps must keep focus on the target window —
    // the plugin injects TEXT/KEY into the currently focused client. This is
    // how wvkbd behaves too (keyboard_interactivity = NONE).
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    implicitHeight: root.panelH

    onScreenChanged: root.syncPanel()
    onHeightChanged: root.syncPanel()
    onWidthChanged: root.syncPanel()

    Rectangle {
      id: kbdColumn
      anchors.fill: parent
      color: Commons.Color.bar.background

      Column {
        id: rowsCol
        anchors.centerIn: parent
        spacing: Style.space(3)

        // Suggestion strip: dictionary completions of the word being typed.
        // Tapping one replaces the partial word and types a trailing space.
        Row {
          visible: root.predictAvailable && root.suggestions.length > 0
          spacing: Style.space(3)
          width: kbdColumn.width - Style.space(8) * 2
          height: visible ? Style.space(30) : 0

          Repeater {
            model: root.suggestions

            Rectangle {
              required property var modelData
              width: (kbdColumn.width - Style.space(8) * 2 - 2 * Style.space(3)) / 3
              height: Style.space(30)
              radius: Style.space(5)
              color: Qt.alpha(Commons.Color.bar.text, 0.10)

              Text {
                anchors.centerIn: parent
                text: parent.modelData
                color: Commons.Color.bar.text
                font.family: Style.fontFamily
                font.pixelSize: root.keyLabelSizeSmall
                elide: Text.ElideRight
                width: parent.width - Style.space(8)
                horizontalAlignment: Text.AlignHCenter
              }

              TapHandler {
                onTapped: root.commitSuggestion(parent.modelData)
              }
            }
          }
        }

        Repeater {
          model: KeyboardLayout.rows(root.currentLayer, root.grid)

            Row {
              id: keyRow
              required property var modelData
              required property int index
              spacing: Style.space(3)

            // per-row unit: every row flexes to span the panel width exactly,
            // gaps included (rows differ in key count and width units)
            readonly property real totalUnits: {
              let s = 0
              for (let i = 0; i < modelData.length; i++)
                s += modelData[i].w
              return s
            }
            readonly property real rowUnit: (kbdColumn.width - Style.space(8) * 2 -
                                             (modelData.length - 1) * spacing) / totalUnits

            Repeater {
              model: keyRow.modelData

              Rectangle {
                id: key
                required property var modelData
                required property int index
                property bool keyDown: false
                property bool repeatFired: false // hold-repeat owned this press; suppress the tap
                readonly property bool upper: root.shift || root.capsLock
                readonly property bool navHere: root.navActive && root.opened &&
                                                 keyRow.index === root.navRow && index === root.navCol
                readonly property bool active: keyDown || navHere ||
                                               (modelData.t === "shift" && root.shift) ||
                                               (modelData.t === "caps" && root.capsLock) ||
                                               (modelData.t === "mod" && root.stickyMods[modelData.m])

                width: modelData.w * keyRow.rowUnit
                height: root.keyH
                radius: Style.space(5)
                color: key.active ? Commons.Color.bar.active : (modelData.scheme ? Qt.alpha(Commons.Color.bar.text, 0.14) : Qt.alpha(Commons.Color.bar.text, 0.06))
                border.width: modelData.scheme ? 1 : 0
                border.color: Qt.alpha(Commons.Color.bar.text, 0.25)

                Text {
                  anchors.centerIn: parent
                  text: (key.upper && parent.modelData.s) ? parent.modelData.s : parent.modelData.l
                  color: key.active ? Commons.Color.bar.background : Commons.Color.bar.text
                  font.family: Style.fontFamily
                  font.pixelSize: parent.modelData.l.length > 2 ? root.keyLabelSizeSmall : root.keyLabelSize
                }

                TapHandler {
                  onPressedChanged: {
                    key.keyDown = pressed
                    if (pressed) {
                      key.repeatFired = false
                      const t = key.modelData.t
                      if (t === "char" || t === "code") {
                        root.startRepeat(key.modelData, key)
                        root.activate(key.modelData)
                        key.repeatFired = true
                      }
                    } else {
                      root.stopRepeat()
                    }
                  }
                  onTapped: {
                    if (!key.repeatFired)
                      root.activate(key.modelData)
                  }
                }
              }
            }
          }
        }
      }
    }
  }

  // One dictionary at a time, and only while suggestions are enabled.
  // Destroying the Loader drops that list; the other languages are
  // never parsed.
  Loader {
    id: predictLoader
    active: root.predictSource !== ""
    asynchronous: false
    source: root.predictSource
    onLoaded: root.refreshSuggestions()
  }

  onPredictSourceChanged: {
    root.clearTrackedWord()
  }

  onOpenedChanged: syncPanel()
  onPanelHChanged: syncPanel()
  Component.onCompleted: { // rev41
    // @@loaded@@
    root.startConfigLoad()
  }
}
