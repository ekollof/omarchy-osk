import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Bar applet for the ekollof.osk on-screen keyboard plugin: enable/disable
// (plugin state in shell.json), show/hide (shell toggle), layout picker
// (xkb layouts via localectl, applied over the hypr-osk socket by the OSK
// plugin) and key-repeat rate sliders. Settings live in the OSK plugin's
// ~/.config/omarchy/osk.json — this applet only reads it; writes go through
// the OSK's IPC methods so it stays the single source of truth.
Panel {
  id: root
  moduleName: "ekollof.osk-applet"
  ipcTarget: "ekollof.osk-applet"

  readonly property string oskPluginId: "ekollof.osk"
  readonly property string padGlyph: "\uf11b" // U+F11B gamepad, ASCII escape
  readonly property string kbGlyph: ""

  property bool oskEnabled: false
  property bool gamepad: true
  property bool padActive: false
  property string layout: "us"
  property bool repeatEnabled: true
  property int repeatDelay: 400
  property int repeatInterval: 60
  property int flingDecay: 320
  property int flingCap: 5500
  property int dragSlop: 12
  property int longPress: 450
  property int keyHeight: 46
  property bool predict: false
  property int scrollGain: 100
  property bool scrollAxisPx: false
  property bool touchSwallow: true
  property var layouts: []
  property var gamepadMap: ({})
  property bool padBindsOpen: false
  property string saveError: ""
  property string panelTab: "keyboard"
  readonly property var padAnalogOptions: ["rightStick,rightPad", "rightStick", "leftStick", "rightPad", "none"]
  readonly property var padActOptions: [
    "none", "enter", "escape", "backspace", "space", "tab",
    "up", "down", "left", "right", "menu", "toggleOsk",
    "commit", "close", "navUp", "navDown", "navLeft", "navRight",
    "leftClick", "rightClick"
  ]

  implicitWidth: buttonsRow.implicitWidth
  implicitHeight: buttonsRow.implicitHeight

  function padTooltip() {
    return "Gamepad active (click to disable)"
  }

  function toggleGamepad() {
    root.gamepad = !root.gamepad
    if (!root.gamepad)
      root.padActive = false // icon hides at once; the poll reconciles
    root.callOsk("setGamepad", root.gamepad ? "on" : "off")
    Qt.callLater(root.refreshState)
  }

  function shellObj() {
    return root.bar && root.bar.shell ? root.bar.shell : null
  }

  // Third-party applets get a self-scoped pluginRegistry: isEnabled() is only
  // true for this applet's own id. Asking about ekollof.osk always returns
  // false, so the toggle showed "disabled" after every reload. Probe the
  // overlay instead: if getState answers with JSON, the overlay is loaded.
  function refreshState() {
    stateProc.gotState = false
    stateProc.running = false
    stateProc.running = true
  }

  function setOskEnabled(on) {
    const shell = root.shellObj()
    let ok = false
    if (shell && shell.pluginRegistry && typeof shell.pluginRegistry.setEnabled === "function")
      ok = shell.pluginRegistry.setEnabled(root.oskPluginId, on) === true
    if (!ok && root.bar)
      root.bar.run("omarchy plugin " + (on ? "enable" : "disable") + " " + root.oskPluginId)
    root.oskEnabled = on
  }

  // Toggle through the OSK's own IPC target: root.opened is the single
  // source of truth. shell.toggle() consults openPanelIds, which goes stale
  // (summon closes via open() without clearing it), so every other click
  // landed on a phantom "open" state and did nothing visible.
  function toggleOsk() {
    if (!root.bar)
      return
    root.bar.run("omarchy-shell ekollof.osk toggle")
  }

  function shellQuote(s) {
    return "'" + String(s).replace(/'/g, "'\\''") + "'"
  }

  // Settings changes ride the OSK plugin's own IPC target.
  function callOsk(method, arg) {
    if (!root.bar)
      return
    const parts = String(arg).trim().split(/\s+/).map(root.shellQuote).join(" ")
    root.bar.run("omarchy-shell ekollof.osk " + method + " " + parts)
  }

  function applyConfig(raw) {
    let cfg = {}
    try { cfg = JSON.parse(raw || "{}") || {} } catch (e) { cfg = {} }
    if (cfg.layout)
      root.layout = String(cfg.layout)
    if (cfg.repeat !== undefined)
      root.repeatEnabled = !!cfg.repeat
    if (cfg.repeatDelay)
      root.repeatDelay = parseInt(cfg.repeatDelay, 10) || 400
    if (cfg.repeatInterval)
      root.repeatInterval = parseInt(cfg.repeatInterval, 10) || 60
    if (cfg.flingDecay)
      root.flingDecay = parseInt(cfg.flingDecay, 10) || 320
    if (cfg.flingCap)
      root.flingCap = parseInt(cfg.flingCap, 10) || 5500
    if (cfg.dragSlop)
      root.dragSlop = parseInt(cfg.dragSlop, 10) || 12
    if (cfg.longPress !== undefined)
      root.longPress = parseInt(cfg.longPress, 10) || 0
    if (cfg.keyHeight !== undefined)
      root.keyHeight = parseInt(cfg.keyHeight, 10) || 46
    if (cfg.scrollGain)
      root.scrollGain = parseInt(cfg.scrollGain, 10) || 100
    if (cfg.scrollAxisPx !== undefined)
      root.scrollAxisPx = !!cfg.scrollAxisPx
    if (cfg.touchSwallow !== undefined)
      root.touchSwallow = !!cfg.touchSwallow
    if (cfg.predict !== undefined)
      root.predict = !!cfg.predict
    if (cfg.gamepad !== undefined)
      root.gamepad = !!cfg.gamepad
    if (cfg.padActive !== undefined)
      root.padActive = !!cfg.padActive
    if (cfg.gamepadMap && typeof cfg.gamepadMap === "object")
      root.gamepadMap = cfg.gamepadMap
    root.saveError = String(cfg.saveError || "")
  }

  function callOskQuoted(method, arg) {
    if (!root.bar)
      return
    root.bar.run("omarchy-shell ekollof.osk " + method + " " + root.shellQuote(arg))
  }

  function setMapAnalog(field, value) {
    const m = JSON.parse(JSON.stringify(root.gamepadMap || {}))
    m[field] = value
    root.gamepadMap = m
    root.callOskQuoted("setGamepadMap", JSON.stringify(m))
  }

  function setMapBtn(table, key, value, both) {
    const m = JSON.parse(JSON.stringify(root.gamepadMap || {}))
    if (!m[table] || typeof m[table] !== "object")
      m[table] = {}
    m[table][key] = value
    if (both) {
      const other = table === "desktop" ? "osk" : "desktop"
      if (!m[other] || typeof m[other] !== "object")
        m[other] = {}
      m[other][key] = value
    }
    root.gamepadMap = m
    root.callOskQuoted("setGamepadMap", JSON.stringify(m))
  }

  function setLayouts(raw) {
    const list = String(raw || "").split("\n").map(s => s.trim()).filter(s => s !== "")
    root.layouts = list.length > 0 ? list : ["us"]
  }

  Component.onCompleted: refreshState()

  // The bar icon reflects live pad presence (connect/disconnect), which can
  // change without any panel interaction — re-poll getState periodically.
  Timer {
    interval: 5000
    running: root.gamepad
    repeat: true
    onTriggered: root.refreshState()
  }

  onOpenedChanged: {
    if (opened) {
      refreshState()
      if (root.layouts.length === 0)
        layoutsProc.running = true
    }
  }

  Row {
    id: buttonsRow
    spacing: 0

    BarIconButton {
      id: kbButton
      bar: root.bar
      text: root.kbGlyph
      tooltipText: "On-screen keyboard"
      onPressed: function(b) {
        if (b === Qt.RightButton)
          root.toggleOsk()
        else
          root.toggle()
      }
    }

    BarIconButton {
      id: padButton
      visible: root.padActive // no controller attached: no icon (re-enable from the panel below)
      bar: root.bar
      text: root.padGlyph
      tooltipText: root.padTooltip()
      onPressed: function(b) {
        root.toggleGamepad()
      }
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: kbButton
    owner: root
    bar: root.bar
    open: root.opened
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    Item {
      anchors.fill: parent

    Flickable {
      id: panelFlick
      anchors.fill: parent
      readonly property bool overflow: contentHeight > height + 1
      contentWidth: width
      contentHeight: column.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      flickableDirection: Flickable.VerticalFlick
      // One-finger drags land on sliders/toggles, so don't rely on
      // Flickable stealing the press. Wheel/two-finger and the scrollbar do.
      interactive: false
      ScrollBar.vertical: ScrollBar {
        policy: panelFlick.overflow ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
        implicitWidth: Style.space(16)
        interactive: true
      }

      Column {
        id: column
        width: panelFlick.width - (panelFlick.overflow ? Style.space(20) : 0)
        spacing: Style.space(12)

      // ---------- hero ----------
      Row {
        spacing: Style.space(12)

        Text {
          textFormat: Text.PlainText
          text: root.kbGlyph
          color: root.bar ? root.bar.foreground : Commons.Color.foreground
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.display
          anchors.verticalCenter: parent.verticalCenter
        }

        Column {
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(2)

          Text {
            text: "On-screen keyboard"
            color: root.bar ? root.bar.foreground : Commons.Color.foreground
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: Style.font.title
            font.bold: true
            // @@applet-loaded@@
          }

          Text {
            text: root.oskEnabled ? root.layout : "disabled"
            color: root.bar ? Qt.darker(root.bar.foreground, 1.4) : Qt.darker(Commons.Color.foreground, 1.4)
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: Style.font.caption
            font.letterSpacing: 1.2
            textFormat: Text.PlainText
          }
        }
      }

      Text {
        width: parent.width
        visible: root.saveError !== ""
        text: root.saveError
        color: root.bar ? root.bar.urgent : Commons.Color.urgent
        font.family: root.bar ? root.bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
        textFormat: Text.PlainText
      }

      ButtonGroup {
        width: parent.width
        options: [
          { value: "keyboard", label: "Keyboard" },
          { value: "gamepad", label: "Gamepad" },
          { value: "pointer", label: "Pointer" }
        ]
        value: root.panelTab
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
        onChanged: function(v) {
          root.panelTab = v
          panelFlick.contentY = 0
        }
      }

      Toggle {
        visible: root.panelTab === "keyboard"
        width: parent.width
        label: "Enabled"
        description: "Bar toggle, swipe-up gesture and SUPER+SHIFT+K summon the keyboard"
        checked: root.oskEnabled
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
        onClicked: root.setOskEnabled(!root.oskEnabled)
      }

      Toggle {
        visible: root.panelTab === "pointer"
        width: parent.width
        label: "Virtual pointing device"
        description: root.touchSwallow
                     ? "On: touch input drives the virtual pointer (tap, drag, scroll, pinch)"
                     : "Off: native touchscreen support — apps receive raw touch, gestures are off"
        checked: root.touchSwallow
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
        onClicked: {
          root.touchSwallow = !root.touchSwallow
          root.callOsk("setTouchSwallow", root.touchSwallow ? "on" : "off")
        }
      }

      Button {
        visible: root.panelTab === "keyboard"
        width: parent.width
        text: "Toggle keyboard"
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
        enabled: root.oskEnabled
        onClicked: root.toggleOsk()
      }

      PanelSeparator {
        visible: root.panelTab === "keyboard"
        width: parent.width
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
      }

      // ---------- gamepad ----------
      PanelSectionHeader {
        visible: root.panelTab === "gamepad"
        width: parent.width
        text: "Gamepad"
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
      }

      Toggle {
        visible: root.panelTab === "gamepad"
        width: parent.width
        label: "Gamepad control"
        description: !root.gamepad ? "Off: the pad reader holds no device"
                     : root.padActive ? "On: controller connected — stick/pad move the pointer, GUIDE summons the OSK"
                     : "On: waiting for a controller (works as soon as one is detected)"
        checked: root.gamepad
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
        onClicked: root.toggleGamepad()
      }

      Text {
        visible: root.panelTab === "gamepad"
        width: parent.width
        wrapMode: Text.WordWrap
        text: "Steam Controller (Puck) and standard Bluetooth/USB gamepads (DualSense, Xbox, 8BitDo, …). Valve hidraw is preferred when both are present. Steam client will fight hidraw — quit it while using the Puck."
        color: root.bar ? Qt.darker(root.bar.foreground, 1.4) : Qt.darker(Commons.Color.foreground, 1.4)
        font.family: root.bar ? root.bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.caption
      }

      Dropdown {
        visible: root.panelTab === "gamepad"
        width: parent.width
        label: "Pointer"
        value: (root.gamepadMap && root.gamepadMap.pointer) ? root.gamepadMap.pointer : "rightStick,rightPad"
        options: root.padAnalogOptions
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
        onChanged: function(v) { root.setMapAnalog("pointer", v) }
      }

      Dropdown {
        visible: root.panelTab === "gamepad"
        width: parent.width
        label: "Scroll (nav when keyboard is open)"
        value: (root.gamepadMap && root.gamepadMap.scroll) ? root.gamepadMap.scroll : "leftStick"
        options: root.padAnalogOptions
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
        onChanged: function(v) { root.setMapAnalog("scroll", v) }
      }

      Toggle {
        visible: root.panelTab === "gamepad"
        width: parent.width
        label: "Button mapping"
        description: root.padBindsOpen ? "On: A/B/X/Y, Guide, Start, triggers" : "Off: collapsed — pointer and scroll stay above"
        checked: root.padBindsOpen
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
        onClicked: root.padBindsOpen = !root.padBindsOpen
      }

      Column {
        width: parent.width
        spacing: Style.space(12)
        visible: root.panelTab === "gamepad" && root.padBindsOpen
        height: visible ? implicitHeight : 0

        Repeater {
          model: [
            { table: "desktop", key: "a", label: "A (keyboard hidden)" },
            { table: "osk", key: "a", label: "A (keyboard open)" },
            { table: "desktop", key: "b", label: "B (keyboard hidden)" },
            { table: "osk", key: "b", label: "B (keyboard open)" },
            { table: "desktop", key: "x", label: "X (keyboard hidden)" },
            { table: "osk", key: "x", label: "X (keyboard open)" },
            { table: "desktop", key: "y", label: "Y (keyboard hidden)" },
            { table: "osk", key: "y", label: "Y (keyboard open)" },
            { table: "desktop", key: "guide", label: "Guide / Home", both: true },
            { table: "desktop", key: "start", label: "Start / Menu", both: true },
            { table: "desktop", key: "rt", label: "Right trigger", both: true },
            { table: "desktop", key: "lt", label: "Left trigger", both: true }
          ]
          delegate: Dropdown {
            required property var modelData
            width: parent.width
            label: modelData.label
            value: {
              const t = root.gamepadMap && root.gamepadMap[modelData.table]
              return (t && t[modelData.key]) ? t[modelData.key] : "none"
            }
            options: root.padActOptions
            foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
            fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
            onChanged: function(v) { root.setMapBtn(modelData.table, modelData.key, v, !!modelData.both) }
          }
        }

        Text {
          width: parent.width
          wrapMode: Text.WordWrap
          text: "Full map (dpad, bumpers, pad clicks, …) is in ~/.config/omarchy/osk.json under gamepadMap."
          color: root.bar ? Qt.darker(root.bar.foreground, 1.4) : Qt.darker(Commons.Color.foreground, 1.4)
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.caption
        }
      }

      PanelSeparator {
        visible: root.panelTab === "gamepad"
        width: parent.width
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
      }

      // ---------- layout ----------
      PanelSectionHeader {
        visible: root.panelTab === "keyboard"
        width: parent.width
        text: "Layout"
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
      }

      Dropdown {
        visible: root.panelTab === "keyboard"
        width: parent.width
        label: "Keyboard layout"
        value: root.layout
        options: root.layouts
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
        onChanged: function(v) {
          root.layout = v
          root.callOsk("setLayout", v)
        }
      }

      PanelSeparator {
        visible: root.panelTab === "keyboard"
        width: parent.width
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
      }

      // ---------- key repeat ----------
      PanelSectionHeader {
        visible: root.panelTab === "keyboard"
        width: parent.width
        text: "Key repeat (hold any key)"
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
      }

      Toggle {
        visible: root.panelTab === "keyboard"
        width: parent.width
        label: "Word suggestions"
        description: "Suggest completions while typing. Loads the word list for this layout"
        checked: root.predict
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
        onClicked: {
          root.predict = !root.predict
          root.callOsk("setPredict", root.predict ? "on" : "off")
        }
      }

      Toggle {
        visible: root.panelTab === "keyboard"
        width: parent.width
        label: "Enable repeat"
        description: "Holding a key repeats it (first after the delay, then at the interval)"
        checked: root.repeatEnabled
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
        onClicked: {
          root.repeatEnabled = !root.repeatEnabled
          root.callOsk("setRepeatEnabled", root.repeatEnabled ? "on" : "off")
        }
      }

      Column {
        visible: root.panelTab === "keyboard"
        width: parent.width
        spacing: Style.space(4)

        Text {
          text: "Delay · " + root.repeatDelay + " ms"
          color: root.bar ? root.bar.foreground : Commons.Color.foreground
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.caption
        }

        PanelSlider {
          width: parent.width
          bar: root.bar
          value: root.repeatDelay
          minimum: 100
          maximum: 1000
          step: 50
          integer: true
          onMoved: function(v) { root.repeatDelay = Math.round(v) }
          onReleased: function(v) { root.callOsk("setRepeat", root.repeatDelay + " " + root.repeatInterval) }
        }
      }

      Column {
        visible: root.panelTab === "keyboard"
        width: parent.width
        spacing: Style.space(4)

        Text {
          text: "Interval · " + root.repeatInterval + " ms"
          color: root.bar ? root.bar.foreground : Commons.Color.foreground
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.caption
        }

        PanelSlider {
          width: parent.width
          bar: root.bar
          value: root.repeatInterval
          minimum: 15
          maximum: 250
          step: 5
          integer: true
          onMoved: function(v) { root.repeatInterval = Math.round(v) }
          onReleased: function(v) { root.callOsk("setRepeat", root.repeatDelay + " " + root.repeatInterval) }
        }
      }

      PanelSeparator {
        visible: root.panelTab === "keyboard"
        width: parent.width
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
      }

      Column {
        visible: root.panelTab === "keyboard"
        width: parent.width
        spacing: Style.space(4)

        Text {
          text: "Key height · " + root.keyHeight + " u"
          color: root.bar ? root.bar.foreground : Commons.Color.foreground
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.caption
        }

        PanelSlider {
          width: parent.width
          bar: root.bar
          value: root.keyHeight
          minimum: 24
          maximum: 120
          step: 2
          integer: true
          onMoved: function(v) { root.keyHeight = Math.round(v) }
          onReleased: function(v) { root.callOsk("setKeyHeight", root.keyHeight) }
        }
      }

      // Pointer/scroll knobs only apply while the compositor swallows
      // touch; hide them in native-touchscreen mode so the panel is shorter.
      Column {
        width: parent.width
        spacing: Style.space(12)
        visible: root.panelTab === "pointer" && root.touchSwallow

      PanelSectionHeader {
        width: parent.width
        text: "Pointer (touch → mouse)"
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
      }

      Column {
        width: parent.width
        spacing: Style.space(4)

        Text {
          text: "Drag slop · " + root.dragSlop + " px"
          color: root.bar ? root.bar.foreground : Commons.Color.foreground
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.caption
        }

        PanelSlider {
          width: parent.width
          bar: root.bar
          value: root.dragSlop
          minimum: 4
          maximum: 40
          step: 1
          integer: true
          onMoved: function(v) { root.dragSlop = Math.round(v) }
          onReleased: function(v) { root.callOsk("setPointer", root.dragSlop + " " + root.longPress) }
        }
      }

      Column {
        width: parent.width
        spacing: Style.space(4)

        Text {
          text: root.longPress === 0 ? "Long-press right click · off" : "Long-press right click · " + root.longPress + " ms"
          color: root.bar ? root.bar.foreground : Commons.Color.foreground
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.caption
        }

        PanelSlider {
          width: parent.width
          bar: root.bar
          value: root.longPress
          minimum: 0
          maximum: 1000
          step: 50
          integer: true
          onMoved: function(v) { root.longPress = Math.round(v) }
          onReleased: function(v) { root.callOsk("setPointer", root.dragSlop + " " + root.longPress) }
        }
      }

      Column {
        width: parent.width
        spacing: Style.space(4)

        Text {
          text: "Scroll speed · " + root.scrollGain + "%"
          color: root.bar ? root.bar.foreground : Commons.Color.foreground
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.caption
        }

        PanelSlider {
          width: parent.width
          bar: root.bar
          value: root.scrollGain
          minimum: 50
          maximum: 200
          step: 10
          integer: true
          onMoved: function(v) { root.scrollGain = Math.round(v) }
          onReleased: function(v) { root.callOsk("setScroll", root.scrollGain + " " + (root.scrollAxisPx ? "1" : "0")) }
        }
      }

      Toggle {
        width: parent.width
        label: "Pixel axis value"
        description: root.scrollAxisPx
                     ? "On: force pixel axis for every app (terminals already get this automatically)"
                     : "Off: auto — terminals get pixels, Chromium-style clients get the ×12-safe axis"
        checked: root.scrollAxisPx
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
        onClicked: {
          root.scrollAxisPx = !root.scrollAxisPx
          root.callOsk("setScrollAxis", root.scrollAxisPx ? "on" : "off")
        }
      }

      PanelSeparator {
        width: parent.width
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
      }

      // ---------- fling ----------
      PanelSectionHeader {
        width: parent.width
        text: "Scroll fling (momentum after lifting the fingers)"
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
      }

      Column {
        width: parent.width
        spacing: Style.space(4)

        Text {
          text: "Glide · " + root.flingDecay + " ms"
          color: root.bar ? root.bar.foreground : Commons.Color.foreground
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.caption
        }

        PanelSlider {
          width: parent.width
          bar: root.bar
          value: root.flingDecay
          minimum: 100
          maximum: 800
          step: 20
          integer: true
          onMoved: function(v) { root.flingDecay = Math.round(v) }
          onReleased: function(v) { root.callOsk("setFling", root.flingDecay + " " + root.flingCap) }
        }
      }

      Column {
        width: parent.width
        spacing: Style.space(4)

        Text {
          text: "Speed cap · " + root.flingCap + " px/s"
          color: root.bar ? root.bar.foreground : Commons.Color.foreground
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.caption
        }

        PanelSlider {
          width: parent.width
          bar: root.bar
          value: root.flingCap
          minimum: 1000
          maximum: 8000
          step: 250
          integer: true
          onMoved: function(v) { root.flingCap = Math.round(v) }
          onReleased: function(v) { root.callOsk("setFling", root.flingDecay + " " + root.flingCap) }
        }
      }
      } // virtual-pointer settings

      Text {
        visible: root.panelTab === "pointer" && !root.touchSwallow
        width: parent.width
        wrapMode: Text.WordWrap
        text: "Native touchscreen support is on — pointer, scroll and fling settings apply to the virtual pointing device and are hidden."
        color: root.bar ? Qt.darker(root.bar.foreground, 1.4) : Qt.darker(Commons.Color.foreground, 1.4)
        font.family: root.bar ? root.bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.caption
      }
      } // column
    } // flickable

    // Two-finger scroll is a pointer axis (wheel). PanelSlider eats wheel
    // to nudge its value, so capture it above the controls. NoButton keeps
    // taps and slider drags going through to the children below.
    MouseArea {
      anchors.fill: parent
      anchors.rightMargin: panelFlick.overflow ? Style.space(18) : 0
      z: 10
      acceptedButtons: Qt.NoButton
      onWheel: function(wheel) {
        // hypr-osk two-finger scroll is high-res v120 with 1 unit ≈ 1 px
        // (SOURCE_WHEEL, so Qt leaves pixelDelta empty). Notch wheels send
        // multiples of 120; those become a ~48 px step. Dividing by 8 made
        // virtual-pointer scrolling ~8× too slow.
        const a = wheel.angleDelta.y
        let dy = wheel.pixelDelta.y
        // Finger-source axis: Qt pixelDelta is the tiny legacy value (px/12);
        // v120 lands in angleDelta as 1:1 pixels. Prefer that.
        if (dy === 0 || Math.abs(a) > Math.abs(dy) * 2)
          dy = (Math.abs(a) >= 120 && a % 120 === 0) ? (a / 120) * 48 : a
        const maxY = Math.max(0, panelFlick.contentHeight - panelFlick.height)
        panelFlick.contentY = Math.max(0, Math.min(maxY, panelFlick.contentY - dy))
        wheel.accepted = true
      }
    }
    } // viewport
  }

  Process {
    id: stateProc
    property bool gotState: false
    command: ["/usr/bin/timeout", "-k", "1", "3", "/bin/sh", "-c", "/usr/bin/omarchy-shell ekollof.osk getState | /usr/bin/head -c 65536"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        const raw = String(text || "").trim()
        stateProc.gotState = raw.charAt(0) === "{"
        if (stateProc.gotState) {
          root.oskEnabled = true
          root.applyConfig(raw)
        }
      }
    }
    onExited: function() {
      if (!stateProc.gotState) {
        console.warn("[ekollof.osk-applet] stateProc failed, oskEnabled=false")
        root.oskEnabled = false
      }
      stateProc.gotState = false
    }
  }

  Process {
    id: layoutsProc
    command: ["/usr/bin/timeout", "-k", "1", "3", "/bin/sh", "-c", "/usr/bin/localectl list-x11-keymap-layouts | /usr/bin/head -c 65536"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.setLayouts(text)
    }
  }
}
