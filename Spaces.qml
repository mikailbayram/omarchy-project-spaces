import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import QtQuick.Shapes
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "SpaceList.js" as SpaceList

// The project switcher (Super + P): a deck of slanted cards, one for each space
// named in ~/.config/omarchy-spaces/spaces.lua, in that order, and Home last.
// Each card wears its space's colour (its own, or one of the theme's) and the
// icons of the apps open there.
//
// The cursor starts on the space o.spaces.back() would return to, so Super + P
// then Enter flips back. Arrows or Tab move it, 1-9 jump straight to a space,
// 0 to Home, and typing picks the best match. Switching belongs to the
// Hyprland half in hypr/spaces.lua: this reads the state file it
// keeps and runs its actions through hyprctl, with no shell in between.
//
// Toggled by `omarchy-shell shell toggle mikailbayram.project-spaces`.
Item {
  id: root

  // Injected by omarchy-shell.
  property string omarchyPath: Quickshell.env("OMARCHY_PATH")
  property var shell: null
  property var manifest: null

  readonly property string pluginId: (root.manifest && root.manifest.id) || "mikailbayram.project-spaces"
  readonly property string homeDir: Quickshell.env("HOME") || ""
  readonly property string workDir: root.homeDir + "/Work"
  readonly property string statePath: (Quickshell.env("XDG_STATE_HOME") || root.homeDir + "/.local/state") + "/omarchy-spaces/state.json"
  readonly property string themeColorsPath: root.homeDir + "/.local/state/omarchy/current/theme/colors.toml"

  property bool opened: false
  property string query: ""
  property int selectedIndex: 0
  property var spaceState: SpaceList.parseState("")
  property var palette: SpaceList.parseThemeColors("")
  property var rows: []

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // Theme. Cards are paper with a cover in the space's colour; Home's cover is
  // ink, so it reads as the plain desktop next to the projects.
  readonly property color ink: Commons.Color.menu.text
  readonly property color paper: Commons.Color.background
  readonly property color muted: Commons.Color.muted
  readonly property color scrim: Commons.Color.menu.scrim
  readonly property string fontFamily: Style.font.menuFamily

  // The deck. Cards lean like the theme picker's, with even gaps between
  // their slanted edges.
  readonly property real skew: Style.space(30)
  readonly property real gap: Style.space(16)
  readonly property real pad: Style.space(16)
  readonly property real cardHeight: Style.space(340)
  readonly property real homeWidth: Style.space(200)
  readonly property real lift: Style.space(12)
  readonly property int projectCount: {
    var count = 0
    for (var i = 0; i < root.rows.length; i++) if (!root.rows[i].home) count++
    return count
  }
  readonly property int numberedCount: {
    var count = 0
    for (var i = 0; i < root.rows.length; i++) if (!root.rows[i].home && root.rows[i].number > 0) count++
    return count
  }
  readonly property real viewWidth: Math.max(Style.space(200), panel.width - Style.space(96))
  readonly property real cardWidth: {
    var count = Math.max(1, root.projectCount)
    var fit = (root.viewWidth - root.homeWidth - count * (root.gap - root.skew)) / count
    return Math.round(Math.max(Style.space(176), Math.min(Style.space(272), fit)))
  }
  readonly property var cardXs: {
    var xs = []
    var x = 0
    for (var i = 0; i < root.rows.length; i++) {
      xs.push(x)
      x += root.widthOf(root.rows[i]) + root.gap - root.skew
    }
    return xs
  }
  readonly property real deckWidth: root.rows.length > 0
    ? root.cardXs[root.rows.length - 1] + root.widthOf(root.rows[root.rows.length - 1])
    : 0
  // With more cards than fit, the deck slides to keep the cursor in view.
  readonly property real deckShift: {
    if (root.deckWidth <= root.viewWidth || root.selectedIndex >= root.cardXs.length) return 0
    var middle = root.cardXs[root.selectedIndex] + root.widthOf(root.rows[root.selectedIndex]) / 2
    return Math.max(root.viewWidth - root.deckWidth, Math.min(0, root.viewWidth / 2 - middle))
  }

  function widthOf(row) {
    return row && row.home ? root.homeWidth : root.cardWidth
  }

  // What Hyprland shows now: the space on the focused monitor ("" for home),
  // and every space that has a workspace.
  readonly property string currentSpace: {
    var monitor = Hyprland.focusedMonitor
    var workspace = monitor ? monitor.activeWorkspace : null
    return workspace ? SpaceList.spaceOfWorkspace(workspace.id, workspace.name) : root.spaceState.current
  }
  readonly property var openSpaces: {
    var names = []
    var values = Hyprland.workspaces.values
    for (var i = 0; i < values.length; i++) {
      var name = SpaceList.spaceOfWorkspace(values[i].id, values[i].name)
      if (name && names.indexOf(name) === -1) names.push(name)
    }
    return names
  }

  // The apps open in each space, scratchpads and dialogs left out.
  readonly property var appsBySpace: !root.opened ? ({})
    : SpaceList.groupWindows(root.demo ? root.demoData.windows : root.openWindows())

  function openWindows() {
    var windows = []
    var toplevels = Hyprland.toplevels.values
    for (var i = 0; i < toplevels.length; i++) {
      var toplevel = toplevels[i]
      var workspace = toplevel.workspace
      if (!workspace || String(workspace.name || "").indexOf("special:") === 0) continue
      var wayland = toplevel.wayland
      if (wayland && wayland.parent) continue
      var ipc = toplevel.lastIpcObject || {}
      var appId = wayland && wayland.appId ? wayland.appId : (ipc["class"] || "")
      windows.push({ space: SpaceList.spaceOfWorkspace(workspace.id, workspace.name), appId: String(appId) })
    }
    return windows
  }

  function appsOf(row) {
    return (row && root.appsBySpace["s:" + row.key]) || []
  }

  function iconSource(appId) {
    var id = String(appId || "")
    if (!id) return ""
    var entry = DesktopEntries.heuristicLookup(id)
    var icon = entry && entry.icon ? String(entry.icon) : id
    if (icon.charAt(0) === "/") return Util.fileUrl(icon)
    return Quickshell.iconPath(icon, true) || ""
  }

  onSpaceStateChanged: root.refreshRows()
  onPaletteChanged: root.refreshRows()
  onCurrentSpaceChanged: root.refreshRows()
  onOpenSpacesChanged: root.refreshRows()

  // A look at the deck that takes no keys and lets clicks through, with the
  // cursor on card `select`, for screenshots:
  // omarchy-shell shell toggle mikailbayram.project-spaces '{"preview":true,"select":2}'
  property bool preview: false
  // With "demo" too, made-up projects on the wallpaper, for showing it off:
  // omarchy-shell shell toggle mikailbayram.project-spaces '{"preview":true,"demo":true}'
  property bool demo: false
  // ...on the wallpaper, unless "wallpaper": false asks for a plain backdrop.
  property bool demoWallpaper: true
  // The plugin's own folder, for the demo's sample logo.
  readonly property string pluginDir: decodeURIComponent(String(Qt.resolvedUrl(".")).replace(/^[a-z]+:\/\//, "").replace(/\/$/, ""))
  readonly property var demoData: SpaceList.demoInput(root.homeDir, root.workDir, root.pluginDir)
  readonly property string wallpaperPath: root.homeDir + "/.local/state/omarchy/current/background"

  function open(payloadJson) {
    var payload = {}
    try { payload = JSON.parse(String(payloadJson || "{}")) || {} } catch (e) { payload = {} }
    root.preview = payload.preview === true
    root.demo = root.preview && payload.demo === true
    root.demoWallpaper = payload.wallpaper !== false

    // The core renames a fresh state file into place, which a watch on the old
    // one can miss, so read it again, before the first card is picked; the
    // theme's colours likewise, as a theme switch swaps the folder.
    stateFile.reload()
    themeFile.reload()
    root.spaceState = SpaceList.parseState(stateFile.text())
    root.palette = SpaceList.parseThemeColors(themeFile.text())
    root.query = ""
    root.rows = root.currentRows()
    var select = Number(payload.select)
    root.selectedIndex = root.preview && select >= 0 && select < root.rows.length && Math.floor(select) === select
      ? select : SpaceList.initialIndex(root.rows)
    root.opened = true
    pointerGate.reset()
    if (!root.preview) Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function close() {
    root.opened = false
    root.query = ""
  }

  function dismiss() {
    root.close()
    if (root.shell && typeof root.shell.hide === "function") root.shell.hide(root.pluginId)
  }

  function toggle() {
    if (root.opened) root.dismiss()
    else root.open("{}")
  }

  function currentRows() {
    return SpaceList.buildItems({
      workDir: root.workDir,
      homeDir: root.homeDir,
      state: root.demo ? root.demoData.state : root.spaceState,
      current: root.demo ? root.demoData.current : root.currentSpace,
      openSpaces: root.demo ? root.demoData.openSpaces : root.openSpaces,
      palette: root.palette,
      fallbackColor: String(Commons.Color.accent)
    })
  }

  // While open the deck follows the state file and Hyprland, and the cursor
  // stays on its card.
  function refreshRows() {
    if (!root.opened) return
    var row = root.rows[root.selectedIndex]
    var next = root.currentRows()
    var index = -1
    for (var i = 0; row && i < next.length; i++) if (next[i].key === row.key && next[i].home === row.home) index = i
    root.rows = next
    root.selectedIndex = index >= 0 ? index : SpaceList.initialIndex(next)
  }

  function select(delta) {
    var count = root.rows.length
    if (count === 0) return
    pointerGate.reset()
    root.selectedIndex = ((root.selectedIndex + delta) % count + count) % count
  }

  function selectAt(index) {
    if (index < 0 || index >= root.rows.length) return
    pointerGate.reset()
    root.selectedIndex = index
  }

  function setQuery(text) {
    root.query = text
    var index = SpaceList.matchIndex(root.rows, text, strings.t("home"))
    if (index >= 0) root.selectAt(index)
  }

  // A card slid under a pointer that hasn't moved doesn't take the cursor.
  function selectFromPointer(index, item, mouse) {
    if (pointerGate.moved(item, mouse)) root.selectedIndex = index
  }

  function activate(index) {
    var row = root.rows[index]
    if (!row || !row.expression) return
    root.dismiss()
    Quickshell.execDetached(["hyprctl", "dispatch", row.expression])
  }

  function handleKey(event) {
    var bare = !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))
    var control = (event.modifiers & Qt.ControlModifier)
      && !(event.modifiers & (Qt.AltModifier | Qt.MetaModifier | Qt.ShiftModifier))
    var key = Util.readingKey(event)
    var text = String(event.text || "")
    var code = text.length === 1 ? text.charCodeAt(0) : 0

    if (event.key === Qt.Key_Escape) {
      if (root.query) root.query = ""
      else root.dismiss()
    } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
      root.activate(root.selectedIndex)
    } else if (Util.editsFilter(event, root.query)) {
      root.setQuery(Util.editedFilter(event, root.query))
    } else if (key === Qt.Key_Left || event.key === Qt.Key_Up || event.key === Qt.Key_Backtab
        || (event.key === Qt.Key_Tab && (event.modifiers & Qt.ShiftModifier)) || (control && event.key === Qt.Key_P)) {
      root.select(-1)
    } else if (key === Qt.Key_Right || event.key === Qt.Key_Down || event.key === Qt.Key_Tab
        || (control && event.key === Qt.Key_N)) {
      root.select(1)
    } else if (event.key === Qt.Key_Home) {
      root.selectAt(0)
    } else if (event.key === Qt.Key_End) {
      root.selectAt(root.rows.length - 1)
    } else if (bare && !root.query && code >= 48 && code <= 57) {
      var index = SpaceList.numberIndex(root.rows, code - 48)
      if (index >= 0) root.activate(index)
    } else if (bare && code >= 32 && code !== 127) {
      root.setQuery(root.query + text)
    } else {
      return
    }
    event.accepted = true
  }

  // The cards as the switcher would show them now, for checking from a
  // terminal: omarchy-shell shell call mikailbayram.project-spaces listJson ""
  // The apps it would show on each card: ... shell call mikailbayram.project-spaces appsJson ""
  function appsJson() {
    return JSON.stringify(SpaceList.groupWindows(root.openWindows()))
  }

  function listJson(query) {
    var list = root.currentRows()
    return JSON.stringify(query ? SpaceList.filterItems(list, query, strings.t("home")) : list)
  }

  FileView {
    id: stateFile
    path: root.statePath
    watchChanges: true
    printErrors: false
    // open() reads it straight after asking for it again.
    blockAllReads: true
    onFileChanged: reload()
    onLoaded: root.spaceState = SpaceList.parseState(text())
    onLoadFailed: root.spaceState = SpaceList.parseState("")
  }

  FileView {
    id: themeFile
    path: root.themeColorsPath
    watchChanges: true
    printErrors: false
    blockAllReads: true
    onFileChanged: reload()
    onLoaded: root.palette = SpaceList.parseThemeColors(text())
    onLoadFailed: root.palette = SpaceList.parseThemeColors("")
  }

  PointerMoveGate {
    id: pointerGate
    referenceItem: deck
  }

  // A key and what it does, for the line under the deck.
  component KeyHint: Row {
    id: hint
    property var keys: []
    property string label: ""
    spacing: Style.space(6)

    Repeater {
      model: hint.keys

      Rectangle {
        required property string modelData
        anchors.verticalCenter: parent.verticalCenter
        width: Math.max(height, keyText.implicitWidth + Style.space(10))
        height: Style.space(20)
        radius: Style.cornerRadius
        color: Util.alpha(root.ink, 0.06)
        border.width: 1
        border.color: Util.alpha(root.ink, 0.22)

        Text {
          id: keyText
          textFormat: Text.PlainText
          anchors.centerIn: parent
          text: parent.modelData
          color: root.ink
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          font.weight: Font.DemiBold
        }
      }
    }

    Text {
      textFormat: Text.PlainText
      anchors.verticalCenter: parent.verticalCenter
      text: hint.label
      color: root.ink
      opacity: 0.66
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }

  OverlayWindow {
    id: panel
    shown: root.opened
    // The menu's namespace, so Hyprland's layer rules for the menu (no
    // compositor animation, the glassy blur) cover the switcher as well.
    WlrLayershell.namespace: "omarchy-menu"
    shownKeyboardFocus: root.preview ? WlrKeyboardFocus.None : WlrKeyboardFocus.Exclusive

    Region { id: passThrough }
    Binding {
      target: panel
      property: "mask"
      value: passThrough
      when: root.preview
    }

    Rectangle {
      anchors.fill: parent
      // A preview hides whatever is on screen behind it.
      color: root.preview ? Qt.darker(root.paper, 1.06) : root.scrim
    }

    // A demo without the wallpaper: a wash of the theme's accent.
    Rectangle {
      anchors.fill: parent
      visible: root.demo && !root.demoWallpaper
      gradient: Gradient {
        GradientStop { position: 0; color: Qt.tint(root.paper, Util.alpha(Commons.Color.accent, 0.2)) }
        GradientStop { position: 1; color: Qt.darker(root.paper, 1.08) }
      }
    }

    // A demo stands in for the desktop: the wallpaper, under the usual scrim.
    Image {
      anchors.fill: parent
      visible: root.demo && root.demoWallpaper
      source: root.demo && root.demoWallpaper ? Util.fileUrl(root.wallpaperPath) : ""
      sourceSize.width: Math.ceil(panel.width * Screen.devicePixelRatio)
      sourceSize.height: Math.ceil(panel.height * Screen.devicePixelRatio)
      fillMode: Image.PreserveAspectCrop
      asynchronous: false
      cache: false
      smooth: true

      Rectangle {
        anchors.fill: parent
        color: root.scrim
      }
    }

    MouseArea {
      anchors.fill: parent
      onClicked: root.dismiss()
    }

    Item {
      id: keyCatcher
      anchors.fill: parent
      focus: true
      Keys.onPressed: function(event) { root.handleKey(event) }
    }

    Item {
      id: stage
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.verticalCenter: parent.verticalCenter
      width: Math.min(root.deckWidth, root.viewWidth)
      height: root.lift + root.cardHeight + footer.anchors.topMargin + footer.height

      Text {
        textFormat: Text.PlainText
        anchors.bottom: parent.top
        anchors.bottomMargin: Style.space(18)
        anchors.horizontalCenter: parent.horizontalCenter
        visible: root.projectCount === 0
        text: strings.t("empty")
        color: root.ink
        font.family: root.fontFamily
        font.pixelSize: Style.font.title
      }

      Item {
        id: viewport
        y: 0
        width: parent.width
        height: root.lift + root.cardHeight
        clip: root.deckWidth > root.viewWidth

        Item {
          id: deck
          readonly property bool mirrored: LayoutMirroring.enabled
          x: root.deckShift
          y: root.lift
          width: root.deckWidth
          height: root.cardHeight
          Behavior on x { NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }

          Repeater {
            model: root.rows

            delegate: Item {
              id: card
              required property int index
              required property var modelData

              readonly property bool home: card.modelData.home === true
              readonly property bool selected: card.index === root.selectedIndex
              readonly property color tint: card.home ? root.ink : (card.modelData.color || Commons.Color.accent)
              readonly property real cover: Math.round(card.height * 0.54)
              readonly property var apps: root.appsOf(card.modelData)
              readonly property int maxIcons: card.home ? 4 : 6
              readonly property string label: card.home ? strings.t("home") : card.modelData.name
              readonly property string glyph: card.home ? "\uDB80\uDEDC" : card.modelData.icon
              // The project's image, once it has loaded; until then, or if it
              // can't, the icon or the initial.
              readonly property bool showsImage: !!card.modelData.image && logo.status === Image.Ready

              // Where the slanted edges are at height y.
              function leftAt(y) { return root.skew * (1 - y / card.height) }
              function rightAt(y) { return card.width - root.skew * y / card.height }

              readonly property real slot: root.cardXs[card.index] || 0
              x: deck.mirrored ? deck.width - card.slot - card.width : card.slot
              y: card.selected ? -root.lift : 0
              width: root.widthOf(card.modelData)
              height: root.cardHeight
              z: card.selected ? 2 : 1
              scale: card.selected ? 1 : 0.965

              Behavior on y { NumberAnimation { duration: Style.duration(160); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut } }
              Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut } }

              // A hard shadow under the cursor's card, as if lifted off the deck.
              Shape {
                x: root.lift * 0.75
                y: root.lift * 0.75
                width: card.width
                height: card.height
                preferredRendererType: Shape.CurveRenderer
                opacity: card.selected ? 1 : 0
                Behavior on opacity { NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic } }

                ShapePath {
                  strokeColor: "transparent"
                  fillColor: Util.alpha(root.ink, 0.22)
                  startX: card.leftAt(0); startY: 0
                  PathLine { x: card.width; y: 0 }
                  PathLine { x: card.rightAt(card.height); y: card.height }
                  PathLine { x: 0; y: card.height }
                  PathLine { x: card.leftAt(0); y: 0 }
                }
              }

              // The card, and the shape the pointer goes by.
              Shape {
                id: body
                anchors.fill: parent
                containsMode: Shape.FillContains
                preferredRendererType: Shape.CurveRenderer

                ShapePath {
                  strokeColor: "transparent"
                  fillColor: root.paper
                  startX: card.leftAt(0); startY: 0
                  PathLine { x: card.width; y: 0 }
                  PathLine { x: card.rightAt(card.height); y: card.height }
                  PathLine { x: 0; y: card.height }
                  PathLine { x: card.leftAt(0); y: 0 }
                }
              }

              // The cover, in the space's colour. A project with an image goes
              // without: its logo is identity enough.
              Shape {
                anchors.fill: parent
                visible: !card.showsImage
                preferredRendererType: Shape.CurveRenderer

                ShapePath {
                  strokeColor: "transparent"
                  fillGradient: LinearGradient {
                    x1: 0; y1: 0
                    x2: card.width; y2: card.cover
                    GradientStop { position: 0; color: Qt.lighter(card.tint, 1.1) }
                    GradientStop { position: 1; color: Qt.darker(card.tint, 1.25) }
                  }
                  startX: card.leftAt(0); startY: 0
                  PathLine { x: card.width; y: 0 }
                  PathLine { x: card.rightAt(card.cover); y: card.cover }
                  PathLine { x: card.leftAt(card.cover); y: card.cover }
                  PathLine { x: card.leftAt(0); y: 0 }
                }
              }

              // The space's initial, large, standing on the cover's lower edge.
              Item {
                width: card.width
                height: card.cover
                clip: true
                visible: !card.glyph && !card.showsImage

                Text {
                  id: initial
                  textFormat: Text.PlainText
                  x: card.rightAt(card.cover) - initial.width - root.pad * 0.5
                  y: card.cover - Style.space(2) - initial.baselineOffset
                  text: card.modelData.initial
                  color: Util.alpha(root.paper, 0.3)
                  font.family: root.fontFamily
                  font.pixelSize: Math.round(card.cover * 1.0)
                  font.weight: Font.Black
                }
              }

              // Or its image, as it is, on the plain card.
              Item {
                id: logoBox
                visible: card.showsImage
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.horizontalCenterOffset: root.skew * (1 - card.cover / card.height) / 2
                y: (card.cover - height) / 2 + Style.space(10)
                width: Math.round(card.cover * 0.58)
                height: logoBox.width

                Image {
                  id: logo
                  anchors.fill: parent
                  source: card.modelData.image ? Util.fileUrl(card.modelData.image) : ""
                  sourceSize.width: 256
                  sourceSize.height: 256
                  fillMode: Image.PreserveAspectFit
                  asynchronous: true
                  smooth: true
                  mipmap: true
                }
              }

              // Or its icon, whole.
              Text {
                textFormat: Text.PlainText
                visible: !!card.glyph && !card.showsImage
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.horizontalCenterOffset: root.skew * (1 - card.cover / card.height) / 2
                y: (card.cover - height) / 2 + Style.space(8)
                text: card.glyph
                color: Util.alpha(root.paper, 0.92)
                font.family: root.fontFamily
                font.pixelSize: Math.round(card.cover * 0.42)
              }

              // The key that picks the card.
              Rectangle {
                id: badge
                visible: card.modelData.number >= 0
                x: card.leftAt(badge.y) + root.pad
                y: root.pad
                width: Math.max(badge.height, numberText.implicitWidth + Style.space(12))
                height: Style.space(24)
                radius: Style.cornerRadius
                color: card.showsImage ? Util.alpha(root.ink, 0.07) : Util.alpha(root.paper, 0.94)

                Text {
                  id: numberText
                  textFormat: Text.PlainText
                  anchors.centerIn: parent
                  text: String(card.modelData.number)
                  color: card.home || card.showsImage ? root.ink : Qt.darker(card.tint, 1.1)
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.subtitle
                  font.weight: Font.Bold
                }
              }

              // Where you are now.
              Rectangle {
                id: here
                visible: card.modelData.current === true
                x: card.rightAt(here.y + here.height) - here.width - root.pad
                y: root.pad
                width: hereRow.implicitWidth + Style.space(16)
                height: badge.height
                radius: Style.cornerRadius
                color: card.showsImage ? Util.alpha(root.ink, 0.07) : Util.alpha(root.paper, 0.94)

                Row {
                  id: hereRow
                  anchors.centerIn: parent
                  spacing: Style.space(6)

                  Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(7)
                    height: width
                    radius: width / 2
                    color: card.home || card.showsImage ? root.ink : Qt.darker(card.tint, 1.1)
                  }

                  Text {
                    textFormat: Text.PlainText
                    anchors.verticalCenter: parent.verticalCenter
                    text: strings.t("current")
                    color: card.home || card.showsImage ? root.ink : Qt.darker(card.tint, 1.1)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.weight: Font.Bold
                    font.capitalization: Font.AllUppercase
                    font.letterSpacing: 1
                  }
                }
              }

              // A window in this space wants you.
              Rectangle {
                id: wants
                visible: card.modelData.attention === true
                x: card.rightAt(wants.y + wants.height) - wants.width - root.pad
                y: root.pad + (badge.height - wants.height) / 2
                width: Style.space(12)
                height: wants.width
                radius: wants.width / 2
                color: Commons.Color.urgent
                border.width: Style.space(2)
                border.color: root.paper
              }

              Text {
                id: nameText
                textFormat: Text.PlainText
                y: card.cover + Style.space(18)
                x: card.leftAt(nameText.y) + root.pad
                width: Math.max(0, card.rightAt(nameText.y + nameText.height) - nameText.x - root.pad)
                text: card.label
                color: root.ink
                font.family: root.fontFamily
                font.pixelSize: card.home ? Style.font.display : Style.font.displayLarge
                font.weight: Font.Bold
                elide: Text.ElideRight
              }

              Text {
                id: pathText
                textFormat: Text.PlainText
                y: nameText.y + nameText.height + Style.space(4)
                x: card.leftAt(pathText.y) + root.pad
                width: Math.max(0, card.rightAt(pathText.y + pathText.height) - pathText.x - root.pad)
                visible: !card.home
                text: card.modelData.path
                color: root.ink
                opacity: 0.55
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                elide: Text.ElideMiddle
              }

              // The apps open in the space.
              Row {
                id: appRow
                y: card.height - root.pad - appRow.height
                x: card.leftAt(appRow.y) + root.pad
                height: Style.space(24)
                spacing: Style.space(6)
                visible: card.apps.length > 0

                Repeater {
                  model: card.apps.slice(0, card.apps.length > card.maxIcons ? card.maxIcons - 1 : card.maxIcons)

                  Item {
                    id: app
                    required property var modelData
                    readonly property string source: root.iconSource(app.modelData.appId)
                    width: appRow.height
                    height: appRow.height

                    Image {
                      id: appIcon
                      anchors.fill: parent
                      source: app.source
                      sourceSize.width: Math.ceil(app.width * 2)
                      sourceSize.height: Math.ceil(app.height * 2)
                      fillMode: Image.PreserveAspectFit
                      asynchronous: false
                      smooth: true
                      mipmap: true
                    }

                    // No icon: the app's initial on a tile.
                    Rectangle {
                      anchors.fill: parent
                      visible: appIcon.status !== Image.Ready
                      radius: Style.cornerRadius
                      color: Util.alpha(card.tint, 0.18)

                      Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        text: SpaceList.monogram(String(app.modelData.appId).replace(/^.*\./, ""))
                        color: root.ink
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.bodySmall
                        font.weight: Font.Bold
                      }
                    }
                  }
                }

                Text {
                  textFormat: Text.PlainText
                  anchors.verticalCenter: parent.verticalCenter
                  visible: card.apps.length > card.maxIcons
                  text: strings.t("more").arg(card.apps.length - card.maxIcons + 1)
                  color: root.ink
                  opacity: 0.6
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  font.weight: Font.DemiBold
                }
              }

              Text {
                id: idleText
                textFormat: Text.PlainText
                visible: card.apps.length === 0
                y: card.height - root.pad - idleText.height - Style.space(3)
                x: card.leftAt(idleText.y) + root.pad
                width: Math.max(0, card.rightAt(idleText.y + idleText.height) - idleText.x - root.pad)
                text: card.home ? strings.t("homeIdle") : strings.t("idle")
                color: root.ink
                opacity: 0.45
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                elide: Text.ElideRight
              }

              // Cards without the cursor sit back: solid, but washed toward paper.
              Shape {
                anchors.fill: parent
                preferredRendererType: Shape.CurveRenderer
                opacity: card.selected ? 0 : 1
                Behavior on opacity { NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic } }

                ShapePath {
                  strokeColor: "transparent"
                  fillColor: Util.alpha(root.paper, 0.45)
                  startX: card.leftAt(0); startY: 0
                  PathLine { x: card.width; y: 0 }
                  PathLine { x: card.rightAt(card.height); y: card.height }
                  PathLine { x: 0; y: card.height }
                  PathLine { x: card.leftAt(0); y: 0 }
                }
              }

              // A hairline round every card, and a strong one round the cursor's.
              Shape {
                anchors.fill: parent
                preferredRendererType: Shape.CurveRenderer

                ShapePath {
                  fillColor: "transparent"
                  strokeColor: card.selected ? root.ink : Util.alpha(root.ink, 0.16)
                  strokeWidth: card.selected ? Style.space(3) : 1
                  joinStyle: ShapePath.MiterJoin
                  startX: card.leftAt(0); startY: 0
                  PathLine { x: card.width; y: 0 }
                  PathLine { x: card.rightAt(card.height); y: card.height }
                  PathLine { x: 0; y: card.height }
                  PathLine { x: card.leftAt(0); y: 0 }
                }
              }

              MouseArea {
                id: pointer
                anchors.fill: parent
                containmentMask: body
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onEntered: root.selectFromPointer(card.index, card, { x: pointer.mouseX, y: pointer.mouseY })
                onPositionChanged: function(mouse) { root.selectFromPointer(card.index, card, mouse) }
                onClicked: root.activate(card.index)
              }
            }
          }
        }
      }

      Item {
        id: footer
        anchors.top: viewport.bottom
        anchors.topMargin: Style.space(30)
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.max(hints.implicitWidth, queryText.implicitWidth)
        height: Style.space(22)

        Row {
          id: hints
          anchors.centerIn: parent
          visible: !root.query
          spacing: Style.space(22)

          KeyHint { keys: ["←", "→"]; label: strings.t("hint.move") }
          KeyHint {
            visible: root.numberedCount > 0
            keys: [root.numberedCount > 1 ? "1–" + root.numberedCount : "1", "0"]
            label: strings.t("hint.jump")
          }
          KeyHint { keys: ["↵"]; label: strings.t("hint.switch") }
          KeyHint { keys: ["Esc"]; label: strings.t("hint.close") }
        }

        Text {
          id: queryText
          textFormat: Text.PlainText
          anchors.centerIn: parent
          visible: !!root.query
          text: SpaceList.matchIndex(root.rows, root.query, strings.t("home")) >= 0
            ? strings.t("find").arg(root.query)
            : strings.t("noMatches").arg(root.query)
          color: root.ink
          font.family: root.fontFamily
          font.pixelSize: Style.font.title
          font.weight: Font.DemiBold
        }
      }
    }
  }
}
