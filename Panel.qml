import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Ui
import "Config.js" as Config

// Settings for the lock screen's idle face and unlock methods.
//
// Summoned with `omarchy-shell shell summon zeroge.lock`. Settings are
// written to ~/.config/omarchy/lockface.json, which the lock plugin reads
// directly — plugins cannot import each other's QML, so the file is the
// contract between them.
Item {
  id: root

  property var shell: null
  property var manifest: null

  property bool opened: false
  property var settings: Config.parse("")
  // Mirrored as discrete properties: a binding on `settings` re-evaluates
  // whenever any key changes, because the object identity changes with it.
  property string sBackground: ""
  property string sAvatarPath: ""
  property int    sBlur: 64
  property bool   sShowWeather: true
  property bool   sShowDate: true
  property bool   sShowBattery: true
  property bool   sShowNetwork: true
  property bool   sShowHint: true
  property string sLockDisplay: "internal"
  property string sLockFallback: "focused"
  property var monitors: []
  property bool hasInternal: false
  property bool   sFingerprintEnabled: true
  property bool   sFaceEnabled: false
  property bool   sArmOnInput: true

  function syncFromSettings() {
    sBackground = settings.background
    sAvatarPath = settings.avatarPath
    sBlur = settings.blur
    sShowWeather = settings.showWeather
    sShowDate = settings.showDate
    sShowBattery = settings.showBattery
    sShowNetwork = settings.showNetwork
    sShowHint = settings.showHint
    sLockDisplay = settings.lockDisplay
    sLockFallback = settings.lockFallback
    sFingerprintEnabled = settings.fingerprintEnabled
    sFaceEnabled = settings.faceEnabled
    sArmOnInput = settings.armOnInput
  }
  property var auth: ({ fingerprint: { enrolled: false, pam: false, watchdog: false },
                        face: { pam: false, camera: false, configured: false } })

  readonly property string settingsPath: Quickshell.env("HOME") + "/.config/omarchy/lockface.json"
  readonly property string statusScript: (manifest && manifest.__sourceDir ? manifest.__sourceDir : "")
    + "/bin/lock-auth-status"
  readonly property string backgroundsScript: (manifest && manifest.__sourceDir ? manifest.__sourceDir : "")
    + "/bin/lock-backgrounds"
  property var themeBackgrounds: []
  // Keyboard focus ring over the interactive rows, in visual order.
  readonly property var rows: ["background", "buttons", "avatarButtons", "blur", "display",
                               "date", "weather", "battery", "network", "hint",
                               "fingerprint", "watchdog", "face", "faceSetup", "armOnInput"]
  // Column within a multi-control row: 0 = Choose…, 1 = Reset.
  property int focusCol: 0
  property int focusRow: 0
  onFocusRowChanged: Qt.callLater(root.revealFocusedRow)
  readonly property string focusedRow: rows[Math.max(0, Math.min(rows.length - 1, focusRow))]

  function open(payloadJson) {
    root.opened = true
    root.focusRow = 0
    Qt.callLater(function() { if (root.opened) keyScope.forceActiveFocus() })
    settingsFile.reload()
    refreshAuth()
    Qt.callLater(function() { if (!blurTrack.dragging) blurTrack.liveBlur = root.sBlur })
    if (!backgroundsProc.running) backgroundsProc.running = true
    if (!monitorsProc.running) monitorsProc.running = true
  }

  function close() { root.opened = false }

  // Scroll the focused row into view. Rows are evenly distributed through the
  // column, so an approximate position is enough to keep the selection visible.
  function revealFocusedRow() {
    if (!content || content.contentHeight <= content.height) return
    var frac = root.focusRow / Math.max(1, root.rows.length - 1)
    var target = frac * (content.contentHeight - content.height)
    content.contentY = Math.max(0, Math.min(content.contentHeight - content.height, target))
  }

  function refreshAuth() {
    if (!statusProc.running) statusProc.running = true
  }

  function update(key, value) {
    var next = {}
    for (var k in root.settings) next[k] = root.settings[k]
    next[key] = value
    root.settings = Config.normalize(next)
    root.syncFromSettings()
    // Coalesce: a held arrow key or a drag would otherwise spawn a writer per
    // event, and each write bounces back through the file watcher.
    saveTimer.restart()
  }

  // Face unlock is opt-in: the script explains what enabling it costs and
  // asks for confirmation, so it runs in a terminal rather than silently here.
  // The setup scripts ship with the lock plugin, next to the service files
  // they install; the panel only launches them.
  readonly property string lockPluginDir:
    Quickshell.env("HOME") + "/.config/omarchy/plugins/zeroge.lock"

  function runSetupScript(name, action) {
    var script = root.lockPluginDir + "/bin/" + name
    Quickshell.execDetached(["omarchy-launch-tui",
      "bash", "-c", script + " " + action + "; echo; read -n1 -r -p \"Press any key to close\""])
    root.close()
  }

  function runFaceSetup(action) {
    var script = root.lockPluginDir + "/bin/lock-face-setup"
    Quickshell.execDetached(["omarchy-launch-tui",
      "bash", "-c", script + " " + action + "; echo; read -n1 -r -p \"Press any key to close\""])
    root.close()
  }

  // Commit the slider's working value once the user stops moving it, instead
  // of rebuilding the settings object on every keystroke.
  function queueBlurSave() {
    blurCommitTimer.restart()
  }

  function pickBackground() {
    root.close()
    // Delegated to the system picker rather than reimplemented: it already
    // knows the theme's backgrounds and the user's own folders.
    pickProc.running = true
  }

  function pickAvatar() {
    root.close()
    pickAvatarProc.running = true
  }

  FileView {
    id: settingsFile
    path: root.settingsPath
    watchChanges: true
    onFileChanged: reload()
    onLoaded: {
      // Our own write comes straight back through the watcher; adopting it
      // would reassign `settings` and re-run every binding for no reason.
      var incoming = Config.parse(text())
      if (JSON.stringify(incoming) === JSON.stringify(root.settings)) return
      var blurChanged = incoming.blur !== root.sBlur
      root.settings = incoming
      root.syncFromSettings()
      // Only adopt a blur that genuinely changed elsewhere: a reload triggered
      // by some other setting must not move the handle.
      if (blurChanged && !blurTrack.dragging && !blurCommitTimer.running)
        blurTrack.liveBlur = incoming.blur
    }
    onLoadFailed: { root.settings = Config.parse(""); root.syncFromSettings() }
  }

  Process {
    id: statusProc
    command: ["bash", "-lc", root.statusScript]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try { root.auth = JSON.parse(String(text || "")) } catch (e) { }
      }
    }
  }

  Process { id: saveProc }

  Timer {
    id: blurCommitTimer
    interval: 220
    repeat: false
    onTriggered: root.update("blur", blurTrack.liveBlur)
  }

  Timer {
    id: saveTimer
    interval: 180
    repeat: false
    onTriggered: {
      if (saveProc.running) { saveTimer.restart(); return }
      // Plain `bash -c`, not a login shell: this only redirects a heredoc.
      saveProc.command = ["bash", "-c",
        "cat > '" + root.settingsPath + "' <<'LOCKFACE_EOF'\n"
        + JSON.stringify(root.settings, null, 2) + "\nLOCKFACE_EOF"]
      saveProc.running = true
    }
  }

  Process {
    id: monitorsProc
    command: ["bash", "-c", (manifest && manifest.__sourceDir ? manifest.__sourceDir : "") + "/bin/lock-monitors"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          var d = JSON.parse(String(text || ""))
          root.monitors = d.monitors || []
          root.hasInternal = d.hasInternal === true
        } catch (e) { }
      }
    }
  }

  Process {
    id: backgroundsProc
    command: ["bash", "-lc", root.backgroundsScript]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try { root.themeBackgrounds = JSON.parse(String(text || "")) } catch (e) { }
      }
    }
  }

  Process {
    id: pickProc
    command: ["bash", "-lc",
      "f=$(zenity --file-selection --title='Lock background' --file-filter='Images | *.png *.jpg *.jpeg *.webp' 2>/dev/null) && echo \"$f\""]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var f = String(text || "").trim()
        if (f.length > 0) root.update("background", f)
        // Come back so the result is visible, whether or not one was picked.
        root.open("")
      }
    }
  }

  Process {
    id: pickAvatarProc
    command: ["bash", "-lc",
      "f=$(zenity --file-selection --title='Lock avatar' --file-filter='Images | *.png *.jpg *.jpeg *.webp' 2>/dev/null) && echo \"$f\""]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var f = String(text || "").trim()
        if (f.length > 0) root.update("avatarPath", f)
        root.open("")
      }
    }
  }

  PanelWindow {
    id: panelWindow
    visible: root.opened
    onVisibleChanged: if (visible) Qt.callLater(function() {
      if (root.opened) keyScope.forceActiveFocus()
    })
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "omarchy-lockface-settings"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    Rectangle {
      anchors.fill: parent
      color: Color.menu.scrim
      MouseArea { anchors.fill: parent; onClicked: root.close() }
    }

    Item {
      id: keyScope
      anchors.fill: parent
      focus: true
      Keys.onEscapePressed: root.close()

      Keys.onPressed: function(event) {
        var r = root.focusedRow

        if (event.key === Qt.Key_Down || (event.key === Qt.Key_Tab && !(event.modifiers & Qt.ShiftModifier))) {
          root.focusRow = (root.focusRow + 1) % root.rows.length
          root.focusCol = 0
          event.accepted = true
        } else if (event.key === Qt.Key_Up || (event.key === Qt.Key_Tab && (event.modifiers & Qt.ShiftModifier))
                   || event.key === Qt.Key_Backtab) {
          root.focusRow = (root.focusRow + root.rows.length - 1) % root.rows.length
          root.focusCol = 0
          event.accepted = true
        } else if ((r === "buttons" || r === "avatarButtons")
                   && (event.key === Qt.Key_Left || event.key === Qt.Key_Right)) {
          root.focusCol = event.key === Qt.Key_Right ? 1 : 0
          event.accepted = true
        } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right) {
          // Left/Right adjusts the blur, and steps through backgrounds when the
          // thumbnail row holds focus.
          var step = (event.key === Qt.Key_Right ? 1 : -1)
          if (r === "display") {
            var opts = root.hasInternal ? ["internal", "focused", "all"] : ["focused", "all"]
            var at = Math.max(0, opts.indexOf(root.sLockDisplay))
            root.update("lockDisplay", opts[(at + step + opts.length) % opts.length])
            event.accepted = true
          } else if (r === "blur") {
            var by = (event.modifiers & Qt.ShiftModifier) ? 1 : 8
            blurTrack.liveBlur = Math.max(0, Math.min(128, blurTrack.liveBlur + step * by))
            root.queueBlurSave()
            event.accepted = true
          } else if (r === "background" && root.themeBackgrounds.length > 0) {
            var idx = -1
            for (var i = 0; i < root.themeBackgrounds.length; i++)
              if (root.themeBackgrounds[i].path === root.sBackground) { idx = i; break }
            idx = Math.max(0, Math.min(root.themeBackgrounds.length - 1, idx + step))
            root.update("background", root.themeBackgrounds[idx].path)
            event.accepted = true
          }
        } else if (event.key === Qt.Key_Space || event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
          if (r === "weather") root.update("showWeather", !root.sShowWeather)
          else if (r === "date") root.update("showDate", !root.sShowDate)
          else if (r === "battery") root.update("showBattery", !root.sShowBattery)
          else if (r === "network") root.update("showNetwork", !root.sShowNetwork)
          else if (r === "hint") root.update("showHint", !root.sShowHint)
          else if (r === "fingerprint" && root.auth.fingerprint.enrolled && root.auth.fingerprint.pam)
            root.update("fingerprintEnabled", !root.sFingerprintEnabled)
          else if (r === "face" && root.auth.face.pam && root.auth.face.camera)
            root.update("faceEnabled", !root.sFaceEnabled)
          else if (r === "watchdog") {
            root.runSetupScript("lock-fprint-watchdog-setup",
              root.auth.fingerprint.watchdog ? "--remove" : "--install")
          }
          else if (r === "faceSetup") {
            if (root.auth.face.camera) root.runFaceSetup(root.auth.face.pam ? "--remove" : "--install")
          }
          else if (r === "armOnInput") root.update("armOnInput", !root.sArmOnInput)
          else if (r === "buttons") {
            if (root.focusCol === 0) root.pickBackground()
            else if (root.sBackground.length > 0) root.update("background", "")
          }
          else if (r === "avatarButtons") {
            if (root.focusCol === 0) root.pickAvatar()
            else if (root.sAvatarPath.length > 0) root.update("avatarPath", "")
          }
          event.accepted = true
        } else if (event.key === Qt.Key_Home && r === "blur") {
          blurTrack.liveBlur = 0; root.queueBlurSave(); event.accepted = true
        } else if (event.key === Qt.Key_End && r === "blur") {
          blurTrack.liveBlur = 128; root.queueBlurSave(); event.accepted = true
        } else if (event.key === Qt.Key_R && r === "background") {
          root.update("background", ""); event.accepted = true
        } else if (event.key === Qt.Key_R && r === "avatarButtons") {
          root.update("avatarPath", ""); event.accepted = true
        }
      }

      Rectangle {
        anchors.centerIn: parent
        width: Math.min(panelWindow.width - 80, 720)
        height: Math.min(panelWindow.height - 120, 1000)
        radius: Style.cornerRadius
        color: Color.menu.background
        border.width: 1
        border.color: Color.menu.border

        // Sits under the card's controls (z: -1) purely to keep a click on
        // empty card space from reaching the scrim and closing the panel.
        // Filling the card *above* the content would swallow presses meant for
        // the slider and toggles.
        MouseArea {
          anchors.fill: parent
          z: -1
          onPressed: function(m) { m.accepted = true }
        }

        Flickable {
          id: content
          anchors.fill: parent
          anchors.margins: 28
          anchors.rightMargin: 34
          anchors.bottomMargin: 52
          contentWidth: width
          contentHeight: settingsColumn.implicitHeight
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          flickableDirection: Flickable.VerticalFlick

          // Keep the focused row in view when moving by keyboard.
          function revealY(y, h) {
            if (y < contentY) contentY = Math.max(0, y - 8)
            else if (y + h > contentY + height)
              contentY = Math.min(Math.max(0, contentHeight - height), y + h - height + 8)
          }

          Rectangle {
            anchors.right: parent.right
            width: 3
            radius: 2
            color: Color.menu.selectedText
            opacity: content.contentHeight > content.height ? 0.35 : 0
            height: content.height * (content.height / content.contentHeight)
            y: content.contentY * (content.height / content.contentHeight)
          }

        ColumnLayout {
          id: settingsColumn
          width: content.width
          spacing: 13

          RowLayout {
            Layout.fillWidth: true
            spacing: 10

            Text {
              text: "\uf023"
              color: Color.menu.selectedText
              font.family: Style.font.family
              font.pixelSize: Math.round(Style.font.heading * 1.15)
              Layout.alignment: Qt.AlignVCenter
            }

            Text {
              text: "Lock Screen"
              color: Color.menu.text
              font.family: Style.font.family
              font.pixelSize: Math.round(Style.font.heading * 1.2)
              Layout.alignment: Qt.AlignVCenter
              Layout.fillWidth: true
            }
          }

          // ---- Appearance
          SectionLabel { text: "Appearance" }

          // Theme backgrounds as thumbnails; the file dialog below covers
          // anything outside the current theme.
          Flow {
            id: backgroundRow
            Layout.fillWidth: true
            Layout.preferredHeight: childrenRect.height
            spacing: 8
            visible: root.themeBackgrounds.length > 0



            Repeater {
              model: root.themeBackgrounds

              Rectangle {
                required property var modelData
                width: 104
                height: 62
                radius: Style.cornerRadius
                color: "transparent"
                border.width: root.sBackground === modelData.path ? 3 : 1
                border.color: root.sBackground === modelData.path
                  ? Color.menu.selectedText : Color.menu.border
                // The whole strip brightens when this row holds focus, which
                // reads far better than a thin ring on a dark theme.
                opacity: root.focusedRow === "background" ? 1.0 : 0.55
                Behavior on opacity { NumberAnimation { duration: 150 } }
                clip: true

                Image {
                  anchors.fill: parent
                  anchors.margins: 2
                  source: "file://" + modelData.path
                  fillMode: Image.PreserveAspectCrop
                  asynchronous: true
                  cache: true
                  sourceSize.width: 208
                }

                MouseArea {
                  anchors.fill: parent
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.update("background", modelData.path)
                }
              }
            }
          }

          RowLayout {
            Layout.fillWidth: true
            spacing: 12


            Text {
              text: root.sBackground.length > 0
                ? String(root.sBackground).split("/").pop()
                : "Following session background"
              color: Color.menu.selectedText
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              elide: Text.ElideMiddle
              Layout.fillWidth: true
            }

            PanelButton {
              text: "Choose…"
              focused: root.focusedRow === "buttons" && root.focusCol === 0
              onClicked: root.pickBackground()
            }

            PanelButton {
              text: "Reset"
              focused: root.focusedRow === "buttons" && root.focusCol === 1
              enabled: root.sBackground.length > 0
              onClicked: root.update("background", "")
            }
          }

          RowLayout {
            Layout.fillWidth: true
            spacing: 12

            Text {
              text: root.sAvatarPath.length > 0
                ? String(root.sAvatarPath).split("/").pop()
                : "No avatar — shows first letter of your name"
              color: Color.menu.selectedText
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              elide: Text.ElideMiddle
              Layout.fillWidth: true
            }

            PanelButton {
              text: "Choose…"
              focused: root.focusedRow === "avatarButtons" && root.focusCol === 0
              onClicked: root.pickAvatar()
            }

            PanelButton {
              text: "Reset"
              focused: root.focusedRow === "avatarButtons" && root.focusCol === 1
              enabled: root.sAvatarPath.length > 0
              onClicked: root.update("avatarPath", "")
            }
          }

          RowLayout {
            id: blurRow
            Layout.fillWidth: true
            spacing: 12


            Text {
              text: "Background blur"
              color: root.focusedRow === "blur" ? Color.menu.selectedText : Color.menu.text
              font.bold: root.focusedRow === "blur"
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              Layout.preferredWidth: 200
            }
            Rectangle {
              id: blurTrack
              Layout.fillWidth: true
              implicitHeight: 6
              radius: 3
              // Only the groove dims; opacity here would fade the fill and
              // handle with it, washing the control out exactly when in use.
              color: Color.menu.border

              // Dragging tracks a local value and persists on release: writing
              // on every mouse move respawns the save process dozens of times a
              // second, and each write bounces back through the file watcher to
              // fight the handle under the cursor.
              property int liveBlur: 0
              property bool dragging: false
              Component.onCompleted: liveBlur = root.sBlur
              readonly property int handleSize: 18
              readonly property real ratio: Math.max(0, Math.min(1, liveBlur / 128))

              onDraggingChanged: if (!dragging) root.update("blur", liveBlur)

              Rectangle {
                width: 11 + (blurTrack.width - 22) * blurTrack.ratio
                height: parent.height
                radius: 3
                color: Color.menu.selectedText
              }

              Item {
                // Position uses the maximum handle size, so the anchor point
                // never moves when the handle grows or shrinks with focus.
                readonly property int slot: 22
                width: slot
                height: slot
                anchors.verticalCenter: parent.verticalCenter
                x: (blurTrack.width - slot) * blurTrack.ratio

                Rectangle {
                  anchors.centerIn: parent
                  width: blurTrack.handleSize
                  height: width
                  radius: width / 2
                  color: Color.menu.selectedText
                  border.width: root.focusedRow === "blur" ? 2 : 0
                  border.color: Color.menu.background
                }
              }

              MouseArea {
                id: blurArea
                anchors.fill: parent
                anchors.topMargin: -12
                anchors.bottomMargin: -12
                cursorShape: Qt.PointingHandCursor
                // The groove is a few pixels tall, so a drag easily leaves it.
                // Grabbing keeps move and release events coming here wherever
                // the pointer goes: without it the handle freezes when the
                // cursor strays and the release lands on whatever sits below.
                preventStealing: true

                function setFromX(mx) {
                  // Measured against the live handle size, which changes with
                  // focus; a fixed number here skews the mapping by 6px.
                  var h = 22
                  var usable = blurTrack.width - h
                  if (usable <= 0) return
                  var r = Math.max(0, Math.min(1, (mx - h / 2) / usable))
                  blurTrack.liveBlur = Math.round(r * 128)
                }

                onPressed: function(m) {
                  root.focusRow = root.rows.indexOf("blur")
                  blurTrack.dragging = true
                  blurArea.grabMouse()
                  setFromX(m.x)
                }
                onPositionChanged: function(m) { if (blurTrack.dragging) setFromX(m.x) }
                onReleased: {
                  blurArea.ungrabMouse()
                  blurTrack.dragging = false
                }
                onCanceled: {
                  blurArea.ungrabMouse()
                  blurTrack.dragging = false
                }
              }
            }
            Text {
              text: String(blurTrack.liveBlur)
              color: Color.menu.selectedText
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              Layout.preferredWidth: 34
              horizontalAlignment: Text.AlignRight
            }
          }

          RowLayout {
            Layout.fillWidth: true
            spacing: 12

            Text {
              text: "Show lock on"
              color: root.focusedRow === "display" ? Color.menu.selectedText : Color.menu.text
              font.bold: root.focusedRow === "display"
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              Layout.preferredWidth: 200
            }

            Repeater {
              model: root.hasInternal
                ? [ { key: "internal", label: "Laptop" },
                    { key: "focused",  label: "Focused" },
                    { key: "all",      label: "All" } ]
                : [ { key: "focused",  label: "Focused" },
                    { key: "all",      label: "All" } ]

              Rectangle {
                required property var modelData
                readonly property bool active: root.sLockDisplay === modelData.key
                Layout.preferredWidth: seg.implicitWidth + 22
                Layout.preferredHeight: 28
                radius: Style.cornerRadius
                color: active ? Color.menu.selectedBackground : "transparent"
                border.width: active || (root.focusedRow === "display" && segArea.containsMouse) ? 2 : 1
                border.color: active ? Color.menu.selectedText : Color.menu.border

                Text {
                  id: seg
                  anchors.centerIn: parent
                  text: modelData.label
                  color: parent.active ? Color.menu.selectedText : Color.menu.text
                  font.family: Style.font.family
                  font.pixelSize: Style.font.bodySmall
                }

                MouseArea {
                  id: segArea
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: {
                    root.focusRow = root.rows.indexOf("display")
                    root.update("lockDisplay", modelData.key)
                  }
                }
              }
            }

            Item { Layout.fillWidth: true }
          }

          Text {
            Layout.fillWidth: true
            Layout.leftMargin: 4
            Layout.topMargin: -8
            text: "Laptop uses the built-in panel when the lid is open, and the focused screen when it is closed."
            color: Color.menu.selectedText
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
            Layout.preferredHeight: implicitHeight
            opacity: 0.75
          }

          RowLayout {
            Layout.fillWidth: true
            spacing: 12
            visible: root.sLockDisplay === "internal" && root.monitors.length > 1

            Text {
              text: "When lid is shut"
              color: Color.menu.text
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              Layout.preferredWidth: 200
            }

            Flow {
              Layout.fillWidth: true
              spacing: 8

              Rectangle {
                readonly property bool chosen: root.sLockFallback === "focused"
                width: focusedLabel.implicitWidth + 24
                height: 30
                radius: Style.cornerRadius
                color: chosen ? Color.menu.selectedBackground : "transparent"
                border.width: chosen ? 2 : 1
                border.color: chosen ? Color.menu.selectedText : Color.menu.border

                Text {
                  id: focusedLabel
                  anchors.centerIn: parent
                  text: "Focused"
                  color: parent.chosen ? Color.menu.selectedText : Color.menu.text
                  font.family: Style.font.family
                  font.pixelSize: Style.font.bodySmall
                }

                MouseArea {
                  anchors.fill: parent
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.update("lockFallback", "focused")
                }
              }

              Repeater {
                model: root.monitors

                Rectangle {
                  required property var modelData
                  visible: !modelData.internal
                  readonly property bool chosen: root.sLockFallback === modelData.description
                  width: visible ? monLabel.implicitWidth + 24 : 0
                  height: 30
                  radius: Style.cornerRadius
                  color: chosen ? Color.menu.selectedBackground : "transparent"
                  border.width: chosen ? 2 : 1
                  border.color: chosen ? Color.menu.selectedText : Color.menu.border

                  Text {
                    id: monLabel
                    anchors.centerIn: parent
                    // Descriptions carry a trailing serial that adds nothing here.
                    text: String(modelData.description).split(" ").slice(0, 2).join(" ")
                    color: parent.chosen ? Color.menu.selectedText : Color.menu.text
                    font.family: Style.font.family
                    font.pixelSize: Style.font.bodySmall
                  }

                  MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.update("lockFallback", modelData.description)
                  }
                }
              }
            }
          }

          SectionLabel { text: "Idle screen" }

          ToggleRow {
            Layout.fillWidth: true
            label: "Date"
            focused: root.focusedRow === "date"
            checked: root.sShowDate
            onToggled: root.update("showDate", !root.sShowDate)
          }

          ToggleRow {
            Layout.fillWidth: true
            label: "Weather"
            focused: root.focusedRow === "weather"
            checked: root.sShowWeather
            onToggled: root.update("showWeather", !root.sShowWeather)
          }

          ToggleRow {
            Layout.fillWidth: true
            label: "Battery"
            focused: root.focusedRow === "battery"
            checked: root.sShowBattery
            onToggled: root.update("showBattery", !root.sShowBattery)
          }

          ToggleRow {
            Layout.fillWidth: true
            label: "Network"
            focused: root.focusedRow === "network"
            checked: root.sShowNetwork
            onToggled: root.update("showNetwork", !root.sShowNetwork)
          }

          ToggleRow {
            Layout.fillWidth: true
            label: "Unlock hint"
            focused: root.focusedRow === "hint"
            checked: root.sShowHint
            onToggled: root.update("showHint", !root.sShowHint)
          }

          // ---- Unlock
          SectionLabel { text: "Unlock" }

          ToggleRow {
            Layout.fillWidth: true
            label: "Fingerprint"
            focused: root.focusedRow === "fingerprint"
            checked: root.sFingerprintEnabled
            available: root.auth.fingerprint.enrolled && root.auth.fingerprint.pam
            unavailableHint: root.auth.fingerprint.pam ? "not enrolled" : "no PAM"
            onToggled: root.update("fingerprintEnabled", !root.sFingerprintEnabled)
          }

          RowLayout {
            Layout.fillWidth: true
            spacing: 12


            Text {
              text: root.auth.fingerprint.watchdog
                ? "Reader recovery is active"
                : "Reader recovery is not set up"
              color: Color.menu.selectedText
              font.family: Style.font.family
              font.pixelSize: Style.font.bodySmall
              Layout.fillWidth: true
            }

            PanelButton {
              text: root.auth.fingerprint.watchdog ? "Remove…" : "Set up…"
              focused: root.focusedRow === "watchdog"
              onClicked: root.runSetupScript("lock-fprint-watchdog-setup",
                root.auth.fingerprint.watchdog ? "--remove" : "--install")
            }
          }

          ToggleRow {
            Layout.fillWidth: true
            label: "Face (IR camera)"
            focused: root.focusedRow === "face"
            checked: root.sFaceEnabled
            available: root.auth.face.pam && root.auth.face.camera
            unavailableHint: !root.auth.face.camera ? "no IR camera" : "not set up — see below"
            onToggled: root.update("faceEnabled", !root.sFaceEnabled)
          }

          RowLayout {
            Layout.fillWidth: true
            spacing: 12


            Text {
              text: root.auth.face.pam
                ? "Face unlock is set up"
                : "Face unlock is not set up"
              color: Color.menu.selectedText
              font.family: Style.font.family
              font.pixelSize: Style.font.bodySmall
              Layout.fillWidth: true
            }

            PanelButton {
              text: root.auth.face.pam ? "Remove…" : "Set up…"
              focused: root.focusedRow === "faceSetup"
              enabled: root.auth.face.camera
              onClicked: root.runFaceSetup(root.auth.face.pam ? "--remove" : "--install")
            }
          }

          ToggleRow {
            Layout.fillWidth: true
            label: "Arm on first keypress"
            focused: root.focusedRow === "armOnInput"
            checked: root.sArmOnInput
            onToggled: root.update("armOnInput", !root.sArmOnInput)
          }

          Text {
            Layout.fillWidth: true
            Layout.leftMargin: 4
            Layout.topMargin: -8
            text: "On: fingerprint and face wait for a key or click. Off: they scan the moment the screen locks, which can leave the reader wedged after a lid-close."
            color: Color.menu.selectedText
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
            // Fixed height: a text that re-wraps on toggle reflows the whole
            // column and the scroll area under it.
            Layout.preferredHeight: implicitHeight
            opacity: 0.75
          }

          // Room for the pinned hint below.
          Item { Layout.preferredHeight: 12 }
        }
        }

        Text {
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: parent.bottom
          anchors.margins: 28
          text: "↑↓ move · ←→ adjust · Space select · Esc close"
          color: Color.menu.selectedText
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
          opacity: 0.7
        }
      }
    }
  }


  component SectionLabel: Text {
    color: Color.menu.selectedText
    font.family: Style.font.family
    font.pixelSize: Style.font.bodySmall
    font.capitalization: Font.AllUppercase
    font.letterSpacing: 1
    topPadding: 6
  }

  component PanelButton: Rectangle {
    id: btn
    property string text: ""
    property bool enabled: true
    property bool focused: false
    signal clicked()
    implicitWidth: btnLabel.implicitWidth + 26
    implicitHeight: 32
    radius: Style.cornerRadius
    color: btnArea.containsMouse && btn.enabled ? Color.menu.selectedBackground : "transparent"
    border.width: btn.focused ? 2 : 1
    border.color: btn.focused ? Color.menu.selectedText : Color.menu.border
    opacity: btn.enabled ? 1 : 0.4

    Text {
      id: btnLabel
      anchors.centerIn: parent
      text: btn.text
      color: btn.focused ? Color.menu.selectedText : Color.menu.text
      font.family: Style.font.family
      font.pixelSize: Style.font.body
    }
    MouseArea {
      id: btnArea
      anchors.fill: parent
      hoverEnabled: true
      enabled: btn.enabled
      cursorShape: Qt.PointingHandCursor
      onClicked: btn.clicked()
    }
  }

  component ToggleRow: RowLayout {
    id: row
    property string label: ""
    property string description: ""
    property bool checked: false
    property bool available: true
    property string unavailableHint: ""
    property bool focused: false
    signal toggled()

    spacing: 12





    ColumnLayout {
      Layout.fillWidth: true
      spacing: 2

      Text {
        text: row.label
        color: row.focused ? Color.menu.selectedText
             : (row.available ? Color.menu.text : Color.menu.selectedText)
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        font.bold: row.focused
      }
      Text {
        text: row.available ? row.description : row.unavailableHint
        visible: text.length > 0
        color: Color.menu.selectedText
        font.family: Style.font.family
        font.pixelSize: Style.font.bodySmall
        wrapMode: Text.WordWrap
        Layout.fillWidth: true
        // Without an explicit cap the implicit width wins and the text runs
        // straight under the switch instead of wrapping.
        Layout.preferredWidth: 0
        opacity: 0.8
      }
    }

    Rectangle {
      id: sw
      Layout.preferredWidth: 44
      Layout.preferredHeight: 24
      Layout.alignment: Qt.AlignVCenter
      radius: 12
      opacity: row.available ? 1 : 0.35
      color: row.checked && row.available ? Color.menu.selectedText : Color.menu.border
      Behavior on color { ColorAnimation { duration: 140 } }

      // Focus is shown on the control as well as the label: a ring around the
      // switch, drawn as its own border so no child joins the layout.
      border.width: row.focused ? 2 : 0
      border.color: Color.menu.text

      Rectangle {
        width: 18; height: 18; radius: 9
        color: row.focused ? Color.menu.selectedText : Color.menu.background
        Behavior on color { ColorAnimation { duration: 120 } }
        border.width: row.focused ? 2 : 0
        border.color: Color.menu.background
        anchors.verticalCenter: parent.verticalCenter
        x: row.checked && row.available ? parent.width - width - 3 : 3
        Behavior on x { NumberAnimation { duration: 140; easing.type: Easing.OutQuad } }
      }

      MouseArea {
        anchors.fill: parent
        enabled: row.available
        cursorShape: Qt.PointingHandCursor
        onClicked: row.toggled()
      }
    }
  }
}
