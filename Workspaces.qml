import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "SpaceSlots.js" as SpaceSlots
import "SpaceList.js" as SpaceList

BarWidget {
  id: root
  moduleName: "omarchy.workspaces"

  // Every monitor has workspaces 1-10 of its own, which Hyprland numbers in a
  // block of ten per monitor: 1-10, 11-20, and so on (see
  // default/hypr/monitor-workspaces.lua). Each bar shows its own monitor's block,
  // numbered 1-10, and the one that monitor shows, whichever monitor has focus.
  //
  // A project space (hypr/spaces.lua in this plugin) has named workspaces of its own,
  // "<space>:<N>", numbered the same way. While this bar's monitor shows one,
  // the bar shows the space's name and then its slots in this monitor's block,
  // labelled as home's are. Anywhere else this is the stock widget.
  readonly property int slots: 10

  readonly property var monitor: {
    var window = root.QsWindow.window
    var screen = window ? window.screen : null
    return screen ? Hyprland.monitorFor(screen) : Hyprland.focusedMonitor
  }
  readonly property string monitorName: root.monitor ? root.monitor.name : ""

  // Connector -> block, from the file Hyprland keeps them in.
  property var blocks: ({})

  function readBlocks(text) {
    var next = {}
    var lines = String(text || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var fields = lines[i].split("\t")
      if (fields.length >= 3 && fields[1] !== "") next[fields[1]] = parseInt(fields[0], 10)
    }
    root.blocks = next
  }

  FileView {
    path: (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/omarchy/monitor-workspaces"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.readBlocks(text())
    onLoadFailed: root.readBlocks("")
  }

  function blockOf(id) {
    return Math.floor((id - 1) / root.slots)
  }

  function slotOf(id) {
    return (id - 1) % root.slots + 1
  }

  function activeWorkspaceId() {
    return root.monitor && root.monitor.activeWorkspace ? root.monitor.activeWorkspace.id : -1
  }

  // Until Hyprland has written the file, the workspace a monitor shows is in
  // its own block. A space's workspace carries its number in its name.
  readonly property int block: {
    var block = root.blocks[root.monitorName]
    if (block !== undefined) return block
    var active = root.activeWorkspaceId()
    if (active > 0) return root.blockOf(active)
    return root.activeSpace ? root.blockOf(root.activeSpace.number) : 0
  }

  function workspaceById(id) {
    var values = Hyprland.workspaces.values
    for (var i = 0; i < values.length; i++) {
      if (values[i].id === id) return values[i]
    }

    return null
  }

  // The first five of the monitor's own, and any of the rest that exist. After
  // them come workspaces that are only visiting: those of a monitor that is
  // unplugged, which had no room to join this one's.
  function workspaceIds() {
    var base = root.block * root.slots
    var ids = [base + 1, base + 2, base + 3, base + 4, base + 5]
    var guests = []
    var values = Hyprland.workspaces.values

    for (var i = 0; i < values.length; i++) {
      var id = values[i].id
      if (id <= 0) continue
      if (root.blockOf(id) === root.block) {
        if (ids.indexOf(id) === -1) ids.push(id)
      } else if (values[i].monitor && values[i].monitor.name === root.monitorName) {
        guests.push(id)
      }
    }

    ids.sort(function(left, right) { return left - right })
    guests.sort(function(left, right) { return left - right })
    return ids.concat(guests)
  }

  function dispatch(expression) {
    if (root.bar) root.bar.run("hyprctl dispatch " + Util.shellQuote(expression))
  }

  function focusWorkspace(id) {
    if (root.blockOf(id) === root.block) {
      root.dispatch("o.workspaces.focus(" + root.slotOf(id) + ", \"" + root.monitorName + "\")")
    } else {
      root.dispatch("hl.dsp.focus({ workspace = \"" + id + "\" })")
    }
  }

  // A wheel notch moves one entry along the row, and a touchpad adds up its
  // smaller deltas until they make a notch's worth.
  property real wheelAccumulator: 0

  function scrollWorkspaces(delta) {
    var wheel = Util.wheelSteps(root.wheelAccumulator, delta)
    root.wheelAccumulator = wheel.remainder
    if (wheel.steps === 0) return

    // Holds at either end rather than wrapping, so a touchpad swipe that runs
    // long stops on the last workspace.
    var ids = root.workspaceIds()
    var index = ids.indexOf(root.activeWorkspaceId())
    if (index === -1) return
    var target = ids[Util.clamp(index - wheel.steps, 0, ids.length - 1)]
    if (target !== ids[index]) root.focusWorkspace(target)
  }

  // The workspace each monitor shows carries its layout: a square tiles, a
  // circle scrolls, and a triangle floats. Clicking it cycles to the next one,
  // as Super + L does.
  property string activeMode: "dwindle"
  property bool modeStale: false

  function modeGlyph(mode) {
    if (mode === "scrolling") return "󰝥"
    if (mode === "floating") return "󰔶"
    return "󱓻"
  }

  // A layout only changes through the layout commands, which ask for a refresh,
  // or a config reload, so each workspace's mode is read once and cached rather
  // than running the script on every workspace switch.
  property var modeCache: ({})
  property int modeGeneration: 0
  property int modeProcWorkspace: -1
  property int modeProcGeneration: 0

  function showActiveMode() {
    var mode = root.modeCache[root.activeWorkspaceId()]
    if (mode !== undefined) root.activeMode = mode
    else readMode()
  }

  function readMode() {
    if (modeProc.running) {
      root.modeStale = true
      return
    }
    var id = root.activeWorkspaceId()
    if (id === -1) return
    root.modeProcWorkspace = id
    root.modeProcGeneration = root.modeGeneration
    modeProc.command = ["omarchy-hyprland-workspace-layout-current", String(id)]
    modeProc.running = true
  }

  function refresh() {
    root.modeCache = ({})
    root.modeGeneration++
    readMode()
  }

  // The layout commands act on the focused workspace, so a click on another
  // monitor's bar focuses that monitor first.
  function cycleLayout() {
    if (!root.bar) return
    var command = "omarchy-hyprland-workspace-layout-toggle"
    if (root.monitor && !root.monitor.focused) {
      command = "hyprctl dispatch " + Util.shellQuote("hl.dsp.focus({ monitor = \"" + root.monitorName + "\" })") + " >/dev/null && " + command
    }
    root.bar.run(command)
  }

  Component.onCompleted: refresh()
  onMonitorChanged: root.showActiveMode()

  Connections {
    target: root.monitor
    function onActiveWorkspaceChanged() { root.showActiveMode() }
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var name = event ? String(event.name) : ""
      if (name === "configreloaded") root.refresh()
      // Quickshell credits every workspace switch to the focused monitor, as
      // the event doesn't say which one switched, and misses the workspace a
      // monitor falls back to when its own is moved away. Moving workspaces
      // between monitors switches the others, so ask Hyprland for the truth.
      // A workspace that changes number is only learned by asking too. Every
      // bar shares what Hyprland answers, so one asks after a plain switch.
      var switched = name === "workspacev2" && root.monitor !== null && root.monitor.focused
      if (switched || name === "moveworkspacev2" || name === "changeworkspaceid") {
        Hyprland.refreshMonitors()
        Hyprland.refreshWorkspaces()
      }
    }
  }

  Process {
    id: modeProc
    stdout: StdioCollector {
      onStreamFinished: {
        var mode = text.trim()
        // A read that started before a refresh may predate the change.
        if (!mode || root.modeProcGeneration !== root.modeGeneration) return
        root.modeCache[root.modeProcWorkspace] = mode
        if (root.modeProcWorkspace === root.activeWorkspaceId()) root.activeMode = mode
      }
    }
    onExited: {
      if (!root.modeStale) return
      root.modeStale = false
      // Deferred: the process still reports running while it signals exit.
      Qt.callLater(root.showActiveMode)
    }
  }

  // Super + L and the default layout change the mode without a focus change,
  // so they ask every bar to read it again.
  ShellIpc {
    target: "omarchy.workspaces"

    function refresh(): void { root.broadcast("refresh") }
  }

  // ---------------------------------------------------------------- spaces

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // The space this monitor shows and the number of its workspace there; null
  // in home.
  readonly property var activeSpace: {
    var workspace = root.monitor ? root.monitor.activeWorkspace : null
    return workspace ? SpaceSlots.spaceOf(workspace.id, workspace.name) : null
  }
  readonly property string space: root.activeSpace ? root.activeSpace.space : ""
  readonly property bool inSpace: root.space !== ""

  // Each space's image from spaces.lua, by "s:" + name, shown beside its name,
  // and the spaces ("" for home) where a window wants you.
  property var spaceImages: ({})
  property var attentionSpaces: []
  readonly property string spaceImage: root.inSpace ? (root.spaceImages["s:" + root.space] || "") : ""
  readonly property bool othersWant: root.attentionSpaces.some(function(name) { return name !== root.space })

  function readSpaceImages(text) {
    var state = SpaceList.parseState(text)
    var next = {}
    for (var i = 0; i < state.spaces.length; i++)
      if (state.spaces[i].image) next["s:" + state.spaces[i].name] = state.spaces[i].image
    root.spaceImages = next
    root.attentionSpaces = state.attention
  }

  FileView {
    id: spaceStateFile
    path: (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/omarchy-spaces/state.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.readSpaceImages(text())
    onLoadFailed: root.readSpaceImages("")
  }

  // The core renames a fresh state file into place, which the watch can miss,
  // so read it again on the way into a space, and every couple of seconds for
  // the attention mark.
  onSpaceChanged: spaceStateFile.reload()

  Timer {
    interval: 2000
    repeat: true
    running: true
    onTriggered: spaceStateFile.reload()
  }

  function spaceNumbers() {
    var list = []
    var values = Hyprland.workspaces.values
    for (var i = 0; i < values.length; i++) {
      var parsed = SpaceSlots.spaceOf(values[i].id, values[i].name)
      if (parsed && parsed.space === root.space)
        list.push({ number: parsed.number, monitor: values[i].monitor ? values[i].monitor.name : "" })
    }
    return SpaceSlots.slotNumbers(root.block, root.slots, list, root.monitorName)
  }

  function spaceWorkspace(number) {
    var values = Hyprland.workspaces.values
    for (var i = 0; i < values.length; i++) {
      var parsed = SpaceSlots.spaceOf(values[i].id, values[i].name)
      if (parsed && parsed.space === root.space && parsed.number === number) return values[i]
    }
    return null
  }

  // Actions run as argv, with no shell between them and Hyprland.
  function hyprDispatch(expression) {
    if (expression) Quickshell.execDetached(["hyprctl", "dispatch", expression])
  }

  function toggleSwitcher() {
    Quickshell.execDetached(["omarchy-shell", "shell", "toggle", "mikailbayram.project-spaces"])
  }

  // o.spaces.focus(N) acts on the focused monitor, so a click on another
  // monitor's bar focuses that monitor first, and the slot follows once it has.
  property string pendingSpaceExpression: ""

  function dispatchOnMonitor(expression) {
    var focusMonitor = SpaceSlots.focusMonitorExpression(root.monitorName)
    if (!expression) return
    if (!root.monitor || root.monitor.focused || !focusMonitor) {
      root.hyprDispatch(expression)
      return
    }
    root.pendingSpaceExpression = expression
    if (monitorFocusProc.running) return
    monitorFocusProc.command = ["hyprctl", "dispatch", focusMonitor]
    monitorFocusProc.running = true
  }

  Process {
    id: monitorFocusProc
    onExited: {
      var expression = root.pendingSpaceExpression
      root.pendingSpaceExpression = ""
      root.hyprDispatch(expression)
    }
  }

  function focusSpaceNumber(number) {
    if (root.blockOf(number) === root.block) {
      root.dispatchOnMonitor(SpaceSlots.focusSlotExpression(root.slotOf(number)))
    } else {
      // Visiting from another monitor's block, so no slot of this one names it.
      root.hyprDispatch(SpaceSlots.focusWorkspaceExpression(root.space + ":" + number))
    }
  }

  function scrollSpace(delta) {
    var wheel = Util.wheelSteps(root.wheelAccumulator, delta)
    root.wheelAccumulator = wheel.remainder
    if (wheel.steps === 0 || !root.activeSpace) return

    var numbers = root.spaceNumbers()
    var index = numbers.indexOf(root.activeSpace.number)
    if (index === -1) return
    var target = numbers[Util.clamp(index - wheel.steps, 0, numbers.length - 1)]
    if (target !== numbers[index]) root.focusSpaceNumber(target)
  }

  readonly property real trailingGap: root.vertical ? 0 : Style.spaceReal(1.5)

  implicitWidth: grid.implicitWidth + trailingGap
  implicitHeight: grid.implicitHeight

  GridLayout {
    id: grid
    anchors.fill: parent
    anchors.rightMargin: root.trailingGap
    columns: root.vertical ? 1 : (root.inSpace ? root.spaceNumbers().length + 1 : root.workspaceIds().length) + (root.othersWant ? 1 : 0)
    columnSpacing: root.vertical ? 0 : Style.space(1)
    rowSpacing: root.vertical ? Style.space(2) : 0

    // The space's name; a click opens the switcher.
    WidgetButton {
      id: chip

      readonly property real padding: Style.space(7)
      readonly property real inset: Style.space(5)
      readonly property real nameLength: Math.min(chipLabel.implicitWidth, Style.space(140))
      // The space's image, favicon-sized, before its name once it has loaded.
      readonly property real iconSize: root.spaceImage !== "" && favicon.status === Image.Ready ? Math.round(Style.font.body * 1.3) : 0
      readonly property real iconGap: chip.iconSize > 0 ? Style.space(5) : 0
      readonly property real contentLength: chip.iconSize + chip.iconGap + chip.nameLength

      visible: root.inSpace
      Layout.rightMargin: root.vertical ? 0 : Style.space(3)
      Layout.bottomMargin: root.vertical ? Style.space(3) : 0

      bar: root.bar
      // The label below draws the name; this only tells the button it has one.
      text: root.space
      labelVisible: false
      tooltipText: strings.t("switchSpace")
      fixedWidth: root.vertical ? root.barSize : chip.contentLength + chip.padding * 2
      fixedHeight: root.vertical ? chip.contentLength + chip.padding * 2 : root.barSize
      onPressed: function() { root.toggleSwitcher() }
      onWheelMoved: function(delta) { root.scrollSpace(delta) }

      Rectangle {
        anchors.centerIn: parent
        width: root.vertical ? parent.width - chip.inset * 2 : parent.width
        height: root.vertical ? parent.height : parent.height - chip.inset * 2
        radius: Math.min(Math.min(width, height) / 2, Math.max(2, Style.cornerRadius))
        color: Util.alpha(chip.foreground, 0.14)
      }

      Image {
        id: favicon
        anchors.centerIn: parent
        anchors.horizontalCenterOffset: root.vertical ? 0 : -(chip.nameLength + chip.iconGap) / 2
        anchors.verticalCenterOffset: root.vertical ? -(chip.nameLength + chip.iconGap) / 2 : 0
        width: chip.iconSize
        height: chip.iconSize
        visible: chip.iconSize > 0
        scale: chip.pressScale
        source: root.spaceImage ? Util.fileUrl(root.spaceImage) : ""
        sourceSize.width: 64
        sourceSize.height: 64
        fillMode: Image.PreserveAspectFit
        asynchronous: true
        smooth: true
        mipmap: true
      }

      Text {
        id: chipLabel
        textFormat: Text.PlainText
        anchors.centerIn: parent
        anchors.horizontalCenterOffset: root.vertical ? 0 : (chip.iconSize + chip.iconGap) / 2
        anchors.verticalCenterOffset: root.vertical ? (chip.iconSize + chip.iconGap) / 2 : 0
        width: chip.nameLength
        rotation: root.vertical ? 90 : 0
        scale: chip.pressScale
        text: root.space
        color: chip.foreground
        font.family: chip.fontFamily
        font.pixelSize: Style.font.body
        font.weight: Font.Medium
        renderType: Text.NativeRendering
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
      }
    }

    // A space's slots on this monitor, styled as the numbered ones below.
    Repeater {
      model: root.inSpace ? root.spaceNumbers() : []

      WidgetButton {
        required property int modelData
        required property int index

        readonly property var workspace: root.spaceWorkspace(modelData)
        readonly property bool occupied: workspace !== null && workspace.toplevels.values.length > 0
        readonly property bool shown: root.activeSpace !== null && root.activeSpace.number === modelData
        readonly property int slot: root.slotOf(modelData)
        readonly property bool firstGuest: root.blockOf(modelData) !== root.block && index > 0 && root.blockOf(root.spaceNumbers()[index - 1]) === root.block

        Layout.leftMargin: firstGuest && !root.vertical ? Style.space(6) : 0
        Layout.topMargin: firstGuest && root.vertical ? Style.space(6) : 0

        bar: root.bar
        text: shown ? root.modeGlyph(root.activeMode) : (slot === root.slots ? "0" : String(slot))
        opacity: occupied || shown ? 1 : 0.5
        horizontalMargin: 6
        verticalPadding: 6
        fixedWidth: root.vertical ? root.barSize : Style.space(20)
        fixedHeight: root.barSize
        // Omarchy's layout commands refuse named workspaces, so the shown slot
        // has no layout to cycle; every slot just goes there.
        onPressed: function() { root.focusSpaceNumber(modelData) }
        onWheelMoved: function(delta) { root.scrollSpace(delta) }
      }
    }

    Repeater {
      model: root.inSpace ? [] : root.workspaceIds()

      WidgetButton {
        required property int modelData

        readonly property var workspace: root.workspaceById(modelData)
        readonly property bool occupied: workspace !== null && workspace.toplevels.values.length > 0
        readonly property bool shown: root.monitor !== null && root.monitor.activeWorkspace !== null && root.monitor.activeWorkspace.id === modelData
        readonly property int slot: root.slotOf(modelData)
        readonly property bool firstGuest: root.blockOf(modelData) !== root.block && index > 0 && root.blockOf(root.workspaceIds()[index - 1]) === root.block
        required property int index

        // A gap sets visiting workspaces apart from the monitor's own.
        Layout.leftMargin: firstGuest && !root.vertical ? Style.space(6) : 0
        Layout.topMargin: firstGuest && root.vertical ? Style.space(6) : 0

        bar: root.bar
        text: shown ? root.modeGlyph(root.activeMode) : (slot === root.slots ? "0" : String(slot))
        opacity: occupied || shown ? 1 : 0.5
        horizontalMargin: 6
        verticalPadding: 6
        fixedWidth: root.vertical ? root.barSize : Style.space(20)
        fixedHeight: root.barSize
        onPressed: function() {
          if (shown) root.cycleLayout()
          else root.focusWorkspace(modelData)
        }
        onWheelMoved: function(delta) { root.scrollWorkspaces(delta) }
      }
    }

    // Another space, or home, has a window that wants you; a click opens the
    // switcher, where its card is marked.
    Item {
      visible: root.othersWant
      Layout.preferredWidth: root.vertical ? root.barSize : Style.space(14)
      Layout.preferredHeight: root.vertical ? Style.space(14) : root.barSize

      Rectangle {
        anchors.centerIn: parent
        width: Style.space(7)
        height: width
        radius: width / 2
        color: Commons.Color.urgent
      }

      MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: root.toggleSwitcher()
      }
    }
  }
}
