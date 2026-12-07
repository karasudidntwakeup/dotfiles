import Quickshell
import Quickshell.Wayland
import Quickshell.Io
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Effects

PanelWindow {
    id: calPopup
    visible: false
    // NOTE: no `focusable:` here on purpose. PanelWindow.focusable and
    // WlrLayershell.keyboardFocus write the same underlying property, so
    // setting both fights and Exclusive loses nondeterministically. mango
    // only auto-focuses Exclusive layers (niri focuses OnDemand too).
    WlrLayershell.keyboardFocus: calPopup.visible ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    color: "transparent"

    WlrLayershell.namespace: "calendar-card"
    WlrLayershell.layer: WlrLayer.Overlay
    anchors.top: true
    anchors.bottom: true
    anchors.left: true
    anchors.right: true

    property var rootRef: null
    property var anchorItem: null
    property var anchorWin: null

    // Same shading as the bar pills: soft tint instead of saturated red.
    readonly property color calColor: rootRef
        ? (rootRef.tonalPillColor ? rootRef.tonalPillColor(rootRef.barColor("tertiary_container")) : rootRef.colorOf("tertiary_container"))
        : Qt.rgba(0.08, 0.08, 0.08, 0.85)
    readonly property color popupFg: rootRef
        ? rootRef.contrastColor(calColor)
        : "#ffffff"
    readonly property color mutedFg: rootRef ? rootRef.mutedInk(calColor) : "#b1b1bb"

    readonly property color accentCol: rootRef
        ? rootRef.readableColor(rootRef.primary, calColor)
        : "#4a9eff"
    readonly property color doneGreen: rootRef
        ? rootRef.readableColor(rootRef.colorOf("green"), calColor)
        : "#2e7d32"
    readonly property color accentFg: rootRef ? rootRef.contrastColor(accentCol) : "#ffffff"
    readonly property color errorInk: rootRef ? rootRef.readableColor(rootRef.error, calColor) : "#ff8080"

    property bool closingBySelf: false
    property int shownYear: new Date().getFullYear()
    property int shownMonth: new Date().getMonth()

    property var notes: ({})
    property string selectedKey: ""

    // Monday-first grid (0 = Sunday toggle), ISO weeks, fixed 6 rows.
    property int weekStart: 1
    // Real events: ~/.local/state/omarchy/calendar-events.json, version 1.
    property var realEvents: ({})
    property string eventsSyncInfo: ""
    readonly property date nowTick: rootRef ? rootRef.currentMinute : new Date()
    readonly property string todayKey: {
        var n = calPopup.nowTick
        return calPopup.dateKey(n.getFullYear(), n.getMonth(), n.getDate())
    }
    // Grid shows the current month: top date shows today, else the month.
    readonly property bool viewingCurrentMonth: {
        var n = calPopup.nowTick
        return calPopup.shownYear === n.getFullYear() && calPopup.shownMonth === n.getMonth()
    }

    property var entries: []
    property int selectedEntryId: -1
    property int newEntryId: -1
    property int entrySeq: 0

    readonly property int dayCellHeight: 28
    readonly property int dayRowSpacing: 2
    readonly property int calendarGridHeight: 6 * (dayCellHeight + dayRowSpacing)
    readonly property int editorHeight: 164

    property real popProgress: 0
    property real baseTop: 0

    // Smooth opacity ramp decoupled from the bouncy pop: OutBack
    // finishes ~95% in the first 150ms, which reads as a pop.
    property real fadeProgress: 0
    Behavior on fadeProgress { Anim { type: Anim.SlowEffects } }

    property real editorProgress: calPopup.selectedKey.length > 0 ? 1 : 0
    Behavior on editorProgress {
        Anim { type: Anim.BouncyFast }
    }

    readonly property int timerHeight: 56

    FileView {
        id: notesFile
        path: Quickshell.env("HOME") + "/.cache/quickshell/calendar-notes.json"
        preload: true
        printErrors: false

        onLoaded: {

            var raw = notesAdapter.notes || {}
            var converted = {}
            var maxId = 0
            for (var k in raw) {
                var v = raw[k]
                if (typeof v === "string")
                    converted[k] = [{ id: ++maxId, text: v, saved: true, done: false }]
                else
                    converted[k] = calPopup.toEntryList(v)
            }
            for (var d in converted) {
                var list = converted[d]
                for (var i = 0; i < list.length; i++)
                    if (list[i].id > maxId) maxId = list[i].id
            }
            calPopup.entrySeq = maxId
            calPopup.notes = converted
        }

        onLoadFailed: error => {
            if (error === FileViewError.FileNotFound) notesFile.writeAdapter()
        }

        onAdapterUpdated: notesFile.writeAdapter()
        onSaveFailed: error => console.log("[cal] notesFile saveFailed error=" + error)

        JsonAdapter {
            id: notesAdapter
            property var notes: ({})
        }
    }

    // Any events-file writer (sync, khal, vdirsyncer, ICS script) lands here.
    FileView {
        id: realEventsFile
        path: (Quickshell.env("HOME") || "") + "/.local/state/omarchy/calendar-events.json"
        watchChanges: true
        printErrors: false
        onLoaded: calPopup.applyRealEvents(text())
        onLoadFailed: calPopup.applyRealEvents("")
        onFileChanged: realEventsFile.reload()
    }

    Component.onCompleted: {
        Quickshell.execDetached(["mkdir", "-p", Quickshell.env("HOME") + "/.cache/quickshell"])
        visible = false
    }

    // Same open/close animation as the notification center.
    Behavior on popProgress {
        Anim { type: Anim.Bouncy }
    }

    onFadeProgressChanged: {
        if (fadeProgress <= 0.001 && closingBySelf) calPopup.visible = false
    }

    function open() {
        if (calPopup.visible)
            calPopup.visible = false
        const now = new Date()
        calPopup.shownYear = now.getFullYear()
        calPopup.shownMonth = now.getMonth()
        calPopup.visible = true
    }

    function close() {
        calPopup.closingBySelf = true
        timerSection.playCloseAnim()
        calPopup.popProgress = 0
        calPopup.fadeProgress = 0
    }

    // Pill position is computed analytically: cross-window
    // mapToGlobal/mapFromGlobal is unreliable between layer-shell surfaces
    // on Wayland (clients never learn global surface positions), so we
    // chain same-window x/y reads and add the bar window's known offset
    // (top-anchored at margins.top, centered on the unanchored axis).
    function updateCalPosition() {
        var anchor = calPopup.anchorItem
        var win = calPopup.anchorWin
        if (!anchor || !win || !calPopupContent) return false
        if (calPopupContent.width <= 0 || calPopupContent.height <= 0) return false
        var scr = calPopup.screen
        if (!scr || !(scr.width > 0)) return false
        var winW = win.width
        if (!(winW > 0)) return false
        var row = anchor.parent
        var content = row ? row.parent : null
        if (!row || !content) return false
        var pillWinX = (content.x || 0) + row.x + anchor.x
        var pillWinY = (content.y || 0) + row.y + anchor.y
        var barWinX = (scr.width - winW) / 2
        var barWinY = (win.margins ? win.margins.top : 0) || 0
        var pillX = barWinX + pillWinX
        var pillY = barWinY + pillWinY
        var centerX = pillX + anchor.width / 2
        // niri pushes top-anchored overlay surfaces below the bar's reserved
        // area (bar margins.top + bar exclusiveZone); compensate so the card
        // lands exactly under the pill. Derived live so bar tweaks follow.
        var reservedTop = ((win.margins ? win.margins.top : 0) || 0) + (win.exclusiveZone || 0)
        calPopup.baseTop = Math.round(pillY + anchor.height + 14 - reservedTop)
        calPopupBody.anchors.topMargin = calPopup.baseTop
        // Center the card on the pill body (clamped to stay on screen).
        var halfBody = calPopupBody.width / 2
        var clamped = Math.max(halfBody + 8, Math.min(calPopupContent.width - halfBody - 8, centerX))
        calPopupBody.anchors.rightMargin = Math.round(calPopupContent.width - (clamped + halfBody))
        return true
    }

    // Always 42 cells (6x7) so the popup never jumps height between
    // months. Out-of-month days are kept dimmed but selectable.
    function rebuildModel() {
        calDays.clear()
        var y = calPopup.shownYear
        var m = calPopup.shownMonth
        var leading = (new Date(y, m, 1).getDay() - calPopup.weekStart + 7) % 7
        for (var i = 0; i < 42; i++) {
            var dt = new Date(y, m, 1 - leading + i)
            var cy = dt.getFullYear()
            var cm = dt.getMonth()
            var cd = dt.getDate()
            calDays.append({
                day: cd,
                inMonth: (cm === m && cy === y) ? 1 : 0,
                cellY: cy,
                cellM: cm,
                week: calPopup.isoWeekFor(new Date(cy, cm, cd))
            })
        }
    }

    function toggleWeekStart() {
        calPopup.weekStart = calPopup.weekStart === 1 ? 0 : 1
        calPopup.rebuildModel()
    }

    function goToToday() {
        var n = new Date()
        calPopup.shownYear = n.getFullYear()
        calPopup.shownMonth = n.getMonth()
        calPopup.rebuildModel()
    }

    function weekdayOrder() {
        var names = ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"]
        var out = []
        for (var i = 0; i < 7; i++) out.push(names[(calPopup.weekStart + i) % 7])
        return out
    }

    // ISO-8601 week number: week owning the Thursday.
    function isoWeekFor(dt) {
        var d = new Date(Date.UTC(dt.getFullYear(), dt.getMonth(), dt.getDate()))
        var wd = d.getUTCDay() || 7
        d.setUTCDate(d.getUTCDate() + 4 - wd)
        var yearStart = new Date(Date.UTC(d.getUTCFullYear(), 0, 1))
        return Math.ceil(((d.getTime() - yearStart.getTime()) / 86400000 + 1) / 7)
    }

    function rowWeekNumber(row) {
        // Thursday of this grid row defines the ISO week.
        var thursdayIdx = (4 - calPopup.weekStart + 7) % 7
        var idx = row * 7 + thursdayIdx
        if (idx < 0 || idx >= calDays.count) return ""
        var c = calDays.get(idx)
        return calPopup.isoWeekFor(new Date(c.cellY, c.cellM, c.day))
    }

    // False while a text field owns focus, so nav keys never fire mid-edit.
    function navGuard() {
        const f = calPopupContent.Window.window?.activeFocusItem
        return !(f instanceof TextField) && !(f instanceof TextInput) && !(f instanceof TextArea)
    }

    function shiftMonth(amount) {
        // Total-months math so ±12 (year steps) lands on the same month.
        var total = calPopup.shownYear * 12 + calPopup.shownMonth + amount
        var m = total % 12
        if (m < 0) m += 12
        calPopup.shownYear = Math.floor((total - m) / 12)
        calPopup.shownMonth = m
        calPopup.rebuildModel()
    }

    function dateKey(y, m, d) {
        function pad(n) { return n < 10 ? "0" + n : "" + n }
        return y + "-" + pad(m + 1) + "-" + pad(d)
    }

    // ---- Real events (tmn73.calendar contract) ----
    function applyRealEvents(raw) {
        var index = {}
        var info = ""
        if (raw) {
            try {
                var doc = JSON.parse(raw)
                if (doc && doc.version === 1 && doc.events instanceof Array) {
                    var evs = doc.events
                    for (var i = 0; i < evs.length; i++) {
                        var e = evs[i]
                        if (!e || !e.dateKey) continue
                        // Hide working-location markers + declined, like the plugin.
                        if (String(e.eventType || "") === "workingLocation") continue
                        if (String(e.responseStatus || "") === "declined") continue
                        if (!index[e.dateKey]) index[e.dateKey] = []
                        index[e.dateKey].push(e)
                    }
                    for (var k in index) {
                        index[k].sort((a, b) => {
                            var as = a.allDay ? "1" : "0"
                            var bs = b.allDay ? "1" : "0"
                            if (as !== bs) return as < bs ? -1 : 1
                            return String(a.start || "") < String(b.start || "") ? -1 : 1
                        })
                    }
                    var n = evs.length
                    var when = ""
                    if (doc.syncedAt) {
                        var mins = Math.max(0, Math.round((Date.now() - Date.parse(doc.syncedAt)) / 60000))
                        when = mins < 1 ? "just now" : mins < 60 ? mins + "m ago" : Math.floor(mins / 60) + "h ago"
                    }
                    info = n + (n === 1 ? " event" : " events") + (when ? " · " + when : "")
                } else if (doc && doc.version !== undefined) {
                    info = "events file v" + doc.version + " unsupported"
                }
            } catch (e2) { info = "" }
        }
        calPopup.realEvents = index
        calPopup.eventsSyncInfo = info
    }

    // Whole dot strip in one call: deduped event colors + one dot per
    // task (doneGreen = done, accent = open). Single Repeater downstream.
    function dayDots(key, selected) {
        var out = []
        var evs = calPopup.realEvents[key] || []
        for (var i = 0; i < evs.length && out.length < 3; i++) {
            var c = evs[i].color || ""
            if (c && out.indexOf(c) < 0) out.push(c)
        }
        var tasks = calPopup.notes[key] || []
        var open = String(selected ? calPopup.accentFg : calPopup.accentCol)
        for (var j = 0; j < tasks.length && out.length < 6; j++)
            out.push(tasks[j].done ? String(calPopup.doneGreen) : open)
        return out
    }

    function fmtClock(iso) {
        var ms = Date.parse(iso)
        if (isNaN(ms)) return ""
        return Qt.formatDateTime(new Date(ms), "HH:mm")
    }

    function eventPhase(e) {
        if (!e || e.allDay) return "later"
        var now = calPopup.nowTick.getTime()
        var s = Date.parse(e.start)
        var en = Date.parse(e.end)
        if (isNaN(s)) return "later"
        if (isNaN(en) || en < s) en = s
        if (en <= now) return "past"
        if (s <= now) return "now"
        return "later"
    }

    function formatCountdown(ms) {
        if (ms === null || ms === undefined || isNaN(ms) || ms < 0) return ""
        if (ms >= 86400000) return ""
        if (ms < 60000) return "now"
        var mins = Math.floor(ms / 60000)
        if (mins < 60) return "in " + mins + "min"
        var h = Math.floor(mins / 60)
        var r = mins % 60
        return r === 0 ? "in " + h + "h" : "in " + h + "h " + r + "min"
    }

    function nextCountdownToday() {
        var arr = calPopup.realEvents[calPopup.todayKey] || []
        var now = calPopup.nowTick.getTime()
        var best = -1
        var bestMs = 0
        for (var i = 0; i < arr.length; i++) {
            if (arr[i].allDay) continue
            var s = Date.parse(arr[i].start)
            if (isNaN(s) || s < now) continue
            if (best < 0 || s < bestMs) { best = i; bestMs = s }
        }
        if (best < 0) return ""
        return calPopup.formatCountdown(bestMs - now)
    }

    function safeHttps(url) {
        var t = String(url || "").trim()
        if (t.indexOf("https://") !== 0) return ""
        if (/[\s"'<>]/.test(t)) return ""
        return t
    }

    function isJoinable(e) {
        var m = calPopup.safeHttps(e && e.meetingUrl)
        if (!m) return false
        if (e.allDay) return e.dateKey === calPopup.todayKey
        var now = calPopup.nowTick.getTime()
        var s = Date.parse(e.start)
        var en = Date.parse(e.end)
        if (isNaN(s)) return false
        if (isNaN(en) || en < s) en = s
        return now >= s - 15 * 60000 && now <= en + 15 * 60000
    }

    function openHttps(url) {
        var u = calPopup.safeHttps(url)
        if (u) Quickshell.execDetached(["xdg-open", u])
    }

    function toEntryList(v) {
        var out = []
        if (v === null || v === undefined) return out
        if (typeof v === "string") {
            out.push({ id: 0, text: v, saved: true, done: false })
            return out
        }
        var n = typeof v.length === "number" ? v.length : 0
        for (var i = 0; i < n; i++) {
            var e = v[i]
            if (e === null || e === undefined) continue
            out.push({
                id: typeof e.id === "number" ? e.id : 0,
                text: e.text !== undefined && e.text !== null ? String(e.text) : "",
                saved: !!e.saved,
                done: !!e.done
            })
        }
        return out
    }

    function selectDay(key) {

        if (calPopup.selectedKey === key) {
            calPopup.selectedKey = ""
            calPopup.selectedEntryId = -1
            calPopup.newEntryId = -1
            calPopup.entries = []
            entriesModel.clear()
            return
        }
        calPopup.selectedKey = key
        calPopup.selectedEntryId = -1
        calPopup.newEntryId = -1
        calPopup.entries = calPopup.toEntryList(calPopup.notes[key])
        calPopup.syncNotes()
    }

    function syncNotes() {
        var copy = Object.assign({}, calPopup.notes || {})
        if ((calPopup.entries || []).length === 0)
            delete copy[calPopup.selectedKey]
        else
            copy[calPopup.selectedKey] = calPopup.entries.slice()
        calPopup.notes = copy
        notesAdapter.notes = JSON.parse(JSON.stringify(copy))
        entriesModel.clear()
        var list = calPopup.entries || []
        for (var i = 0; i < list.length; i++)
            entriesModel.append({ entryId: list[i].id, entryText: list[i].text, saved: list[i].saved, entryDone: list[i].done })
    }

    function selectEntry(eid) {
        if (calPopup.selectedEntryId !== eid) calPopup.selectedEntryId = eid
    }

    function addEntry() {
        if (calPopup.selectedKey.length === 0) return
        var entry = { id: ++calPopup.entrySeq, text: "", saved: false, done: false }
        calPopup.entries = calPopup.entries.concat([entry])
        calPopup.selectedEntryId = entry.id
        calPopup.newEntryId = entry.id
        calPopup.syncNotes()
    }

    function saveEntry(eid, text) {
        var list = calPopup.entries || []
        for (var i = 0; i < list.length; i++) {
            if (list[i].id !== eid) continue
            var trimmed = (text || "").trim()
            if (trimmed.length === 0) return
            var updated = list.slice()
            updated[i] = { id: eid, text: trimmed, saved: true, done: list[i].done }
            calPopup.entries = updated
            calPopup.selectedEntryId = eid
            calPopup.syncNotes()
            return
        }
    }

    function toggleEntryDone(eid) {
        var list = calPopup.entries || []
        for (var i = 0; i < list.length; i++) {
            if (list[i].id !== eid) continue
            var updated = list.slice()
            updated[i] = { id: eid, text: list[i].text, saved: true, done: !list[i].done }
            calPopup.entries = updated
            calPopup.syncNotes()
            return
        }
    }

    function removeSelectedEntry() {
        if (calPopup.selectedEntryId < 0) return
        var list = calPopup.entries || []
        var out = []
        var removed = false
        for (var i = 0; i < list.length; i++) {
            if (list[i].id === calPopup.selectedEntryId) { removed = true; continue }
            out.push(list[i])
        }
        if (!removed) return
        calPopup.selectedEntryId = -1
        calPopup.newEntryId = -1
        calPopup.entries = out
        calPopup.syncNotes()
    }

    function selectedDateLabel() {
        if (calPopup.selectedKey.length === 0) return ""
        var parts = calPopup.selectedKey.split("-")
        var y = parseInt(parts[0], 10)
        var m = parseInt(parts[1], 10) - 1
        var d = parseInt(parts[2], 10)
        return Qt.formatDate(new Date(y, m, d), "ddd, MMM d")
    }

    // Retry the initial positioning while the anchor chain is still laying
    // out. Geometry is only computable once the bar window, its content and
    // the popup card all have non-zero sizes, which spans a few frames.
    // Backs off geometrically (25/50/100/200/400ms) instead of hammering at
    // 16ms: on a healthy layout this settles on the first or second attempt.
    Timer {
        id: positionTimer
        interval: 25
        repeat: false
        property int attempts: 0
        onTriggered: {
            if (calPopup.updateCalPosition() || attempts >= 5) return
            attempts++
            positionTimer.interval = Math.min(positionTimer.interval * 2, 400)
            positionTimer.restart()
        }
    }

    // Debounced follower: pill metrics jitter constantly (network/memory
    // labels, animated pill widths), so coalesce repositioning instead of
    // re-laying out the popup every frame.
    Timer {
        id: followTimer
        interval: 150
        repeat: false
        onTriggered: { if (calPopup.visible) calPopup.updateCalPosition() }
    }

    // Keep the card glued under the clock pill if the popup window resizes.
    Connections {
        target: calPopupContent
        function onWidthChanged() { if (calPopup.visible) followTimer.restart() }
        function onHeightChanged() { if (calPopup.visible) followTimer.restart() }
    }

    // Keep the card glued under the clock pill if the pill moves/resizes
    // (e.g. clock text width changes each minute).
    Connections {
        target: calPopup.anchorItem
        function onXChanged() { if (calPopup.visible) followTimer.restart() }
        function onYChanged() { if (calPopup.visible) followTimer.restart() }
        function onWidthChanged() { if (calPopup.visible) followTimer.restart() }
        function onHeightChanged() { if (calPopup.visible) followTimer.restart() }
    }

    onVisibleChanged: {
        if (visible) {
            calPopup.rebuildModel()
            timerBody.opacity = 0
            positionTimer.attempts = 0
            positionTimer.interval = 25
            positionTimer.restart()
            timerPopupOut.stop()
            Qt.callLater(() => {
                if (calPopup.visible && !calPopup.closingBySelf) timerPopupIn.restart()
            })
            calPopup.popProgress = 1
            calPopup.fadeProgress = 1
        } else {
            timerPopupIn.stop()
            calPopup.closingBySelf = false
            calPopup.selectedKey = ""
            calPopup.selectedEntryId = -1
            calPopup.newEntryId = -1
            calPopup.entries = []
            entriesModel.clear()
            timerBody.opacity = 1
            calPopup.popProgress = 0
        }
    }

    Item {
        id: calPopupContent
        focus: true
        anchors.fill: parent
        Keys.onEscapePressed: {
            if (calPopup.rootRef && calPopup.rootRef.closeCalendar) calPopup.rootRef.closeCalendar()
            else calPopup.close()
        }
        // Arrows = months (up/down = year); t = today, w = week start, [ ] = month.
        Keys.onLeftPressed: event => { if (calPopup.navGuard()) calPopup.shiftMonth(-1) }
        Keys.onRightPressed: event => { if (calPopup.navGuard()) calPopup.shiftMonth(1) }
        Keys.onUpPressed: event => { if (calPopup.navGuard()) calPopup.shiftMonth(-12) }
        Keys.onDownPressed: event => { if (calPopup.navGuard()) calPopup.shiftMonth(12) }
        Keys.onPressed: event => {
            if (!calPopup.navGuard()) return
            var t = event.text || ""
            if (t === "[") { calPopup.shiftMonth(-1); event.accepted = true }
            else if (t === "]") { calPopup.shiftMonth(1); event.accepted = true }
            else if (t === "t" || t === "T") { calPopup.goToToday(); event.accepted = true }
            else if (t === "w" || t === "W") { calPopup.toggleWeekStart(); event.accepted = true }
        }

        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.ArrowCursor
            onClicked: {
                if (calPopup.rootRef && calPopup.rootRef.closeCalendar) calPopup.rootRef.closeCalendar()
                else calPopup.close()
            }
        }

        Rectangle {
            id: calPopupBody
            width: 356
            anchors.top: calPopupContent.top
            anchors.right: calPopupContent.right
            // Size follows content like the other popup cards (no hardcoded override).
            height: bodyColumn.implicitHeight + 24

            MouseArea {
                anchors.fill: parent
            }

        Behavior on height {
            Anim { type: Anim.BouncyFast }
        }

        radius: 10
        color: calPopup.calColor
        border.width: 1
        border.color: Qt.rgba(1, 1, 1, 0.12)
        clip: true
        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: Quickshell.env("QS_NO_SHADOW") !== "1"
            shadowBlur: 0.9
            blurMax: 28
            shadowHorizontalOffset: 5
            shadowVerticalOffset: 10
            shadowColor: Qt.rgba(0, 0, 0, 0.9)
            shadowOpacity: 0.95
        }

        opacity: calPopup.fadeProgress
        transform: Translate { y: (1 - calPopup.popProgress) * 8 }

        ColumnLayout {
            id: bodyColumn
            anchors.fill: parent
            anchors.margins: 12
            spacing: 6

            RowLayout {
                Layout.fillWidth: true
                Layout.preferredHeight: 26
                spacing: 8

                Rectangle {
                    Layout.preferredWidth: 26
                    Layout.preferredHeight: 26
                    Layout.alignment: Qt.AlignVCenter
                    radius: 10
                    color: calPrevHover.containsMouse ? rootRef.withAlpha(calPopup.popupFg, 0.15) : "transparent"

                    QIcon {
                        anchors.centerIn: parent
                        source: Qt.resolvedUrl("../assets/icons/chev-left.svg")
                        color: calPopup.popupFg
                        iconSize: rootRef.fontSize + 4
                    }

                    MouseArea {
                        id: calPrevHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: calPopup.shiftMonth(-1)
                    }
                }

                // Top-center date in the house header style (+1 DemiBold).
                Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 26

                    Row {
                        anchors.centerIn: parent
                        spacing: 6

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: calPopup.viewingCurrentMonth
                                ? Qt.formatDate(calPopup.nowTick, "MMM d")
                                : Qt.formatDate(new Date(calPopup.shownYear, calPopup.shownMonth, 1), "MMM yyyy")
                            color: heroMouse.containsMouse ? calPopup.accentCol : calPopup.popupFg
                            font.family: rootRef.uiFont
                            font.pixelSize: rootRef.fontSize + 1
                            font.weight: Font.DemiBold
                        }

                        Text {
                            visible: calPopup.viewingCurrentMonth
                            anchors.verticalCenter: parent.verticalCenter
                            text: {
                                var s = Qt.formatDate(calPopup.nowTick, "dddd")
                                var cd = calPopup.nextCountdownToday()
                                return "·  " + (cd ? s + "  ·  " + cd : s)
                            }
                            color: calPopup.mutedFg
                            font.family: rootRef.uiFont
                            font.pixelSize: rootRef.fontSize - 1
                            font.weight: Font.Medium
                        }
                    }

                    MouseArea {
                        id: heroMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: calPopup.goToToday()
                    }
                }

                Rectangle {
                    Layout.preferredWidth: 26
                    Layout.preferredHeight: 26
                    radius: 10
                    color: calNextHover.containsMouse ? rootRef.withAlpha(calPopup.popupFg, 0.15) : "transparent"

                    QIcon {
                        anchors.centerIn: parent
                        source: Qt.resolvedUrl("../assets/icons/chev-right.svg")
                        color: calPopup.popupFg
                        iconSize: rootRef.fontSize + 4
                    }

                    MouseArea {
                        id: calNextHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: calPopup.shiftMonth(1)
                    }
                }

                Rectangle {
                    Layout.preferredWidth: 26
                    Layout.preferredHeight: 26
                    radius: 10
                    color: calCloseHover.containsMouse ? rootRef.withAlpha(rootRef.error, 0.25) : "transparent"

                    QIcon {
                        anchors.centerIn: parent
                        source: Qt.resolvedUrl("../assets/icons/close.svg")
                        color: calCloseHover.containsMouse ? calPopup.errorInk : calPopup.popupFg
                        iconSize: rootRef.fontSize + 3
                    }

                    MouseArea {
                        id: calCloseHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: calPopup.close()
                    }
                }
            }

            Row {
                Layout.fillWidth: true
                Layout.preferredHeight: 18
                spacing: 0

                // "W" toggles Monday/Sunday week start.
                Text {
                    width: 28
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    text: "W"
                    color: wToggleHover.containsMouse ? calPopup.accentCol : calPopup.mutedFg
                    font.family: rootRef.uiFont
                    font.pixelSize: rootRef.fontSize - 2
                    font.weight: Font.Bold

                    MouseArea {
                        id: wToggleHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: calPopup.toggleWeekStart()
                    }
                }

                Item { width: 8; height: 1 }

                Repeater {
                    model: calPopup.weekdayOrder()
                    delegate: Text {
                        required property string modelData
                        width: (calPopupBody.width - 24 - 36) / 7
                        horizontalAlignment: Text.AlignHCenter
                        text: modelData
                        color: calPopup.mutedFg
                        font.family: rootRef.uiFont
                        font.pixelSize: rootRef.fontSize - 2
                        font.weight: Font.Bold
                    }
                }
            }

            Row {
                Layout.fillWidth: true
                Layout.preferredHeight: calPopup.calendarGridHeight
                spacing: 0

                // Scroll on the grid steps months, like the plugin.
                WheelHandler {
                    onWheel: function(event) {
                        if (event.angleDelta.y === 0) return
                        calPopup.shiftMonth(event.angleDelta.y > 0 ? -1 : 1)
                        event.accepted = true
                    }
                }

                // ISO week numbers gutter.
                Column {
                    width: 28
                    spacing: 0
                    Repeater {
                        model: 6
                        delegate: Text {
                            required property int index
                            width: 28
                            height: calPopup.dayCellHeight + calPopup.dayRowSpacing
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                            text: calPopup.rowWeekNumber(index)
                            color: calPopup.mutedFg
                            font.family: rootRef.uiFont
                            font.pixelSize: rootRef.fontSize - 2
                        }
                    }
                }

                Item { width: 8; height: 1 }

                Grid {
                    width: parent.width - 36
                    height: calPopup.calendarGridHeight
                    columns: 7
                    columnSpacing: 0
                    rowSpacing: calPopup.dayRowSpacing

                    Repeater {
                        model: ListModel { id: calDays }

                        delegate: Item {
                            required property int day
                            required property int inMonth
                            required property int cellY
                            required property int cellM

                            readonly property string key: calPopup.dateKey(cellY, cellM, day)
                            readonly property bool isToday: calPopup.todayKey === key
                            readonly property bool isSelected: calPopup.selectedKey === key
                            readonly property var dots: calPopup.dayDots(key, isSelected)

                            width: (calPopupBody.width - 24 - 36) / 7
                            height: calPopup.dayCellHeight

                            Rectangle {
                                id: dayTile
                                anchors.fill: parent
                                anchors.margins: 2
                                radius: 10
                                border.width: isToday && !isSelected ? 1 : 0
                                border.color: rootRef ? rootRef.withAlpha(calPopup.accentCol, 0.55) : "transparent"
                                color: isSelected
                                    ? calPopup.accentCol
                                    : dayHover.containsMouse
                                        ? rootRef.mixColor(calPopup.calColor, calPopup.popupFg, 0.18)
                                        : isToday && rootRef ? rootRef.mixColor(calPopup.calColor, calPopup.accentCol, 0.35) : "transparent"

                                Text {
                                    anchors.centerIn: parent
                                    anchors.verticalCenterOffset: dots.length > 0 ? -3 : 0
                                    text: day
                                    color: {
                                        if (isSelected) return calPopup.accentFg
                                        if (!rootRef) return calPopup.popupFg
                                        const background = dayTile.color.a > 0 ? dayTile.color : calPopup.calColor
                                        return inMonth ? rootRef.readableColor(calPopup.popupFg, background)
                                            : rootRef.mutedInk(background)
                                    }
                                    font.family: rootRef.uiFont
                                    font.pixelSize: rootRef.fontSize
                                    font.weight: isToday || isSelected ? Font.Bold : Font.Normal
                                }

                                Row {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    anchors.bottom: parent.bottom
                                    anchors.bottomMargin: 3
                                    spacing: 2
                                    visible: dots.length > 0

                                    Repeater {
                                        model: dots
                                        delegate: Rectangle {
                                            required property var modelData
                                            width: 4
                                            height: 4
                                            radius: 10
                                            color: modelData
                                            opacity: inMonth ? 0.9 : 0.4
                                        }
                                    }
                                }

                                MouseArea {
                                    id: dayHover
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: calPopup.selectDay(key)
                                }
                            }
                        }
                    }
                }
            }

            // Sync state: event count + age. Countdown lives by the top date.
            Text {
                Layout.fillWidth: true
                visible: text.length > 0
                text: calPopup.eventsSyncInfo
                color: calPopup.mutedFg
                font.family: rootRef.uiFont
                font.pixelSize: rootRef.fontSize - 2
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
            }

            // Selected day's agenda: past faded, live highlighted + Join button.
            ColumnLayout {
                id: agendaBox
                Layout.fillWidth: true
                visible: (calPopup.realEvents[calPopup.selectedKey.length > 0 ? calPopup.selectedKey : calPopup.todayKey] || []).length > 0
                spacing: 4

                readonly property string agendaKey: calPopup.selectedKey.length > 0 ? calPopup.selectedKey : calPopup.todayKey
                readonly property var agendaEvents: calPopup.realEvents[agendaBox.agendaKey] || []

                Repeater {
                    model: agendaBox.agendaEvents
                    delegate: Item {
                        required property var modelData
                        readonly property string phase: calPopup.eventPhase(modelData)
                        readonly property real startMs: modelData.allDay ? NaN : Date.parse(modelData.start)
                        Layout.fillWidth: true
                        Layout.preferredHeight: 24

                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: modelData.eventUrl || modelData.meetingUrl ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: calPopup.openHttps(modelData.eventUrl || modelData.meetingUrl)
                        }

                        RowLayout {
                            anchors.fill: parent
                            spacing: 6

                            Rectangle {
                                Layout.preferredWidth: 3
                                Layout.fillHeight: true
                                radius: 10
                                color: modelData.color || calPopup.accentCol
                            }

                            Text {
                                Layout.preferredWidth: 44
                                text: modelData.allDay ? "all day" : calPopup.fmtClock(modelData.start)
                                color: phase === "now" ? calPopup.accentCol
                                    : phase === "past" || modelData.allDay ? calPopup.mutedFg : calPopup.popupFg
                                font.family: rootRef.uiFont
                                font.pixelSize: rootRef.fontSize - 2
                                font.weight: phase === "now" ? Font.Bold : Font.Normal
                                elide: Text.ElideRight
                            }

                            Text {
                                Layout.fillWidth: true
                                text: {
                                    var t = modelData.title || "(no title)"
                                    if (phase !== "now") return t
                                    var left = modelData.end ? Date.parse(modelData.end) - calPopup.nowTick.getTime() : NaN
                                    if (!isNaN(left) && left > 0 && left < 3600000)
                                        return t + " · " + Math.ceil(left / 60000) + "min left"
                                    return t
                                }
                                color: phase === "now" ? calPopup.accentCol
                                    : phase === "past" ? calPopup.mutedFg : calPopup.popupFg
                                font.family: rootRef.uiFont
                                font.pixelSize: rootRef.fontSize - 1
                                font.weight: phase === "now" ? Font.Bold : Font.Normal
                                elide: Text.ElideRight
                                verticalAlignment: Text.AlignVCenter
                            }

                            Text {
                                visible: !modelData.allDay && phase === "later" && !isNaN(startMs) && startMs >= calPopup.nowTick.getTime()
                                text: calPopup.formatCountdown(startMs - calPopup.nowTick.getTime())
                                color: calPopup.mutedFg
                                font.family: rootRef.uiFont
                                font.pixelSize: rootRef.fontSize - 2
                                verticalAlignment: Text.AlignVCenter
                            }

                            Rectangle {
                                visible: calPopup.isJoinable(modelData)
                                z: 2
                                Layout.preferredWidth: 44
                                Layout.preferredHeight: 20
                                radius: 10
                                color: joinHover.containsMouse
                                    ? rootRef.withAlpha(calPopup.accentCol, 0.85)
                                    : calPopup.accentCol

                                Text {
                                    anchors.centerIn: parent
                                    text: "Join"
                                    color: calPopup.accentFg
                                    font.family: rootRef.uiFont
                                    font.pixelSize: rootRef.fontSize - 2
                                    font.weight: Font.Bold
                                }

                                MouseArea {
                                    id: joinHover
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: calPopup.openHttps(modelData.meetingUrl)
                                }
                            }
                        }
                    }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.preferredHeight: calPopup.editorHeight * calPopup.editorProgress
                visible: calPopup.editorProgress > 0
                opacity: calPopup.editorProgress
                clip: true
                spacing: 6

                RowLayout {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 22
                    spacing: 8

                    QIcon {
                        source: Qt.resolvedUrl("../assets/icons/calendar.svg")
                        color: calPopup.popupFg
                        iconSize: rootRef.fontSize + 3
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Text {
                        text: calPopup.selectedDateLabel()
                        color: calPopup.popupFg
                        font.family: rootRef.uiFont
                        font.pixelSize: rootRef.fontSize + 1
                        font.weight: Font.Bold
                        Layout.fillWidth: true
                        verticalAlignment: Text.AlignVCenter
                    }

                    Text {
                        text: (calPopup.entries || []).length === 0
                            ? "0 tasks"
                            : (function () {
                                var list = calPopup.entries || []
                                var done = 0
                                for (var i = 0; i < list.length; i++)
                                    if (list[i].done) done++
                                return done + "/" + list.length + " tasks"
                            })()
                        color: calPopup.popupFg
                        font.family: rootRef.uiFont
                        font.pixelSize: rootRef.fontSize - 2
                        verticalAlignment: Text.AlignVCenter
                    }

                    Item {
                        Layout.preferredWidth: 20
                        Layout.preferredHeight: 22

                        QIcon {
                            anchors.centerIn: parent
                            source: Qt.resolvedUrl("../assets/icons/close.svg")
                            color: calPopup.popupFg
                            iconSize: rootRef.fontSize + 3
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: calPopup.close()
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 24
                    spacing: 6

                    Rectangle {
                        Layout.preferredWidth: 26
                        Layout.fillHeight: true
                        radius: 10
                        color: addHover.containsMouse
                            ? rootRef.withAlpha(calPopup.popupFg, 0.35)
                            : rootRef.withAlpha(calPopup.popupFg, 0.22)

                        QIcon {
                            anchors.centerIn: parent
                            source: Qt.resolvedUrl("../assets/icons/plus.svg")
                            color: calPopup.popupFg
                            iconSize: rootRef.fontSize + 4
                        }

                        MouseArea {
                            id: addHover
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: calPopup.addEntry()
                        }
                    }

                    Rectangle {
                        Layout.preferredWidth: 26
                        Layout.fillHeight: true
                        radius: 10
                        color: minusHover.containsMouse && calPopup.selectedEntryId >= 0
                            ? rootRef.withAlpha(rootRef.error, 0.35)
                            : rootRef.withAlpha(calPopup.popupFg, calPopup.selectedEntryId >= 0 ? 0.12 : 0.05)
                        enabled: calPopup.selectedEntryId >= 0

                        QIcon {
                            anchors.centerIn: parent
                            source: Qt.resolvedUrl("../assets/icons/minus.svg")
                            color: calPopup.selectedEntryId >= 0 ? calPopup.errorInk : rootRef.withAlpha(calPopup.popupFg, 0.3)
                            iconSize: rootRef.fontSize + 4
                        }

                        MouseArea {
                            id: minusHover
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: calPopup.removeSelectedEntry()
                        }
                    }

                    Item { Layout.fillWidth: true }
                }

                Flickable {
                    id: entriesList
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredHeight: 100
                    clip: true
                    contentWidth: width
                    contentHeight: entriesCol.height
                    boundsBehavior: Flickable.StopAtBounds

                    ScrollBar.vertical: ScrollBar {
                        width: 3
                        policy: ScrollBar.AsNeeded
                        background: Item {}
                        contentItem: Rectangle {
                            implicitWidth: 3
                            radius: 10
                            color: rootRef.withAlpha(calPopup.popupFg, 0.3)
                        }
                    }

                    Column {
                        id: entriesCol
                        width: entriesList.width
                        spacing: 6

                        Repeater {
                            model: ListModel { id: entriesModel }

                            delegate: Rectangle {
                                required property int entryId
                                required property string entryText
                                required property bool saved
                                required property bool entryDone

                                readonly property bool isSelected: calPopup.selectedEntryId === entryId

                                width: entriesCol.width
                                height: 30
                                radius: 10
                                color: rootRef.withAlpha(calPopup.popupFg, saved ? 0.05 : 0.08)
                                border.width: 1
                                border.color: isSelected
                                    ? calPopup.accentCol
                                    : saved ? "transparent" : rootRef.withAlpha(calPopup.popupFg, 0.15)

                                RowLayout {
                                    z: 1
                                    anchors.fill: parent
                                    anchors.leftMargin: 8
                                    anchors.rightMargin: 4
                                    spacing: 6

                                    Rectangle {
                                        visible: saved
                                        Layout.preferredWidth: 18
                                        Layout.preferredHeight: 18
                                        radius: 10
                                        color: entryDone
                                            ? (todoCheckArea.containsMouse ? rootRef.withAlpha(calPopup.accentCol, 0.8) : calPopup.accentCol)
                                            : (todoCheckArea.containsMouse ? rootRef.withAlpha(calPopup.popupFg, 0.08) : "transparent")
                                        border.width: 1
                                        border.color: entryDone ? calPopup.accentCol : rootRef.withAlpha(calPopup.popupFg, 0.35)

                                        Behavior on color { CAnim { type: CAnim.FastEffects } }

                                        QIcon {
                                            visible: entryDone
                                            anchors.centerIn: parent
                                            source: Qt.resolvedUrl("../assets/icons/check.svg")
                                            color: calPopup.accentFg
                                            iconSize: rootRef.fontSize
                                        }

                                        MouseArea {
                                            id: todoCheckArea
                                            z: 2
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: calPopup.toggleEntryDone(entryId)
                                        }
                                    }

                                    CharField {
                                        id: entryInput
                                        visible: !saved
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        text: entryText
                                        textColor: calPopup.popupFg
                                        font.family: rootRef.uiFont
                                        font.pixelSize: rootRef.fontSize
                                        selectByMouse: true
                                        onInputFocusChanged: {
                                            if (inputFocus) calPopup.selectEntry(entryId)
                                        }
                                        onAccepted: calPopup.saveEntry(entryId, entryInput.text)
                                    }

                                    Text {
                                        visible: saved
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        text: entryText
                                        color: entryDone ? calPopup.doneGreen : calPopup.popupFg
                                        font.family: rootRef.uiFont
                                        font.pixelSize: rootRef.fontSize
                                        font.strikeout: entryDone
                                        elide: Text.ElideRight
                                        verticalAlignment: Text.AlignVCenter
                                    }

                                    Rectangle {
                                        visible: !saved
                                        Layout.preferredWidth: 22
                                        Layout.preferredHeight: 22
                                        radius: 10
                                        color: saveHover.containsMouse ? rootRef.withAlpha(calPopup.popupFg, 0.25) : "transparent"

                                        QIcon {
                                            anchors.centerIn: parent
                                            source: Qt.resolvedUrl("../assets/icons/check.svg")
                                            color: calPopup.popupFg
                                            iconSize: rootRef.fontSize + 2
                                        }

                                        MouseArea {
                                            id: saveHover
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: calPopup.saveEntry(entryId, entryInput.text)
                                        }
                                    }
                                }

                                MouseArea {
                                    visible: saved
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: calPopup.selectEntry(entryId)
                                }

                                Component.onCompleted: {
                                    if (entryId === calPopup.newEntryId && !saved) {
                                        Qt.callLater(() => entryInput.forceActiveFocus())
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 1
                Layout.topMargin: 10
                Layout.bottomMargin: 6
                radius: 10
                color: rootRef ? rootRef.withAlpha(calPopup.popupFg, 0.12) : Qt.rgba(1, 1, 1, 0.1)
            }

            Item {
                Layout.fillHeight: true
            }

            Item {
                id: timerSection
                Layout.fillWidth: true
                Layout.preferredHeight: calPopup.timerHeight

                ParallelAnimation {
                    id: timerPopupIn
                    running: false
                    Anim { target: timerBody; property: "opacity"; to: 1; type: Anim.DefaultEffects }
                }

                SequentialAnimation {
                    id: timerPopupOut
                    running: false
                    ParallelAnimation {
                        Anim { target: timerBody; property: "opacity"; to: 0; type: Anim.FastEffects }
                    }
                }

                function playCloseAnim() {
                    timerPopupIn.stop()
                    timerPopupOut.restart()
                }

                Item {
                    id: timerBody
                    anchors.fill: parent
                    opacity: 0

                    RowLayout {
                        anchors.fill: parent
                        spacing: 6

                        QIcon {
                            source: Qt.resolvedUrl("../assets/icons/timer.svg")
                            color: calPopup.popupFg
                            iconSize: rootRef.fontSize + 4
                            Layout.alignment: Qt.AlignVCenter
                        }

                        Text {
                            text: rootRef.fmtTimer(rootRef.timerRemainingMs)
                            color: rootRef.timerRemainingMs <= 0 ? calPopup.errorInk : calPopup.popupFg
                            font.family: rootRef.uiFont
                            font.pixelSize: rootRef.fontSize + 8
                            font.weight: Font.Normal
                            Layout.fillWidth: true
                            verticalAlignment: Text.AlignVCenter
                        }

                        Rectangle {
                            Layout.preferredWidth: 26
                            Layout.preferredHeight: 26
                            Layout.alignment: Qt.AlignVCenter
                            radius: 10
                            color: timerMinusHover.containsMouse
                                ? rootRef.withAlpha(calPopup.popupFg, 0.35)
                                : rootRef.withAlpha(calPopup.popupFg, 0.18)

                            QIcon {
                                anchors.centerIn: parent
                                source: Qt.resolvedUrl("../assets/icons/minus.svg")
                                color: calPopup.popupFg
                                iconSize: rootRef.fontSize + 4
                            }

                            MouseArea {
                                id: timerMinusHover
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: rootRef.adjustTimerMinutes(-5)
                            }
                        }

                        Rectangle {
                            Layout.preferredWidth: 26
                            Layout.preferredHeight: 26
                            Layout.alignment: Qt.AlignVCenter
                            radius: 10
                            color: timerPlusHover.containsMouse
                                ? rootRef.withAlpha(calPopup.popupFg, 0.35)
                                : rootRef.withAlpha(calPopup.popupFg, 0.18)

                            QIcon {
                                anchors.centerIn: parent
                                source: Qt.resolvedUrl("../assets/icons/plus.svg")
                                color: calPopup.popupFg
                                iconSize: rootRef.fontSize + 4
                            }

                            MouseArea {
                                id: timerPlusHover
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: rootRef.adjustTimerMinutes(5)
                            }
                        }

                        Rectangle {
                            Layout.preferredWidth: 34
                            Layout.preferredHeight: 26
                            Layout.alignment: Qt.AlignVCenter
                            radius: 10
                            color: rootRef.timerRunning
                                ? (timerToggleHover.containsMouse ? rootRef.withAlpha(calPopup.accentCol, 0.85) : calPopup.accentCol)
                                : (timerToggleHover.containsMouse ? rootRef.withAlpha(calPopup.popupFg, 0.45) : rootRef.withAlpha(calPopup.popupFg, 0.28))

                            QIcon {
                                anchors.centerIn: parent
                                source: rootRef.timerRunning ? Qt.resolvedUrl("../assets/icons/pause.svg") : Qt.resolvedUrl("../assets/icons/play.svg")
                                color: rootRef.timerRunning ? calPopup.accentFg : calPopup.popupFg
                                iconSize: rootRef.fontSize + 4
                            }

                            MouseArea {
                                id: timerToggleHover
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: rootRef.toggleTimer()
                            }
                        }

                        Rectangle {
                            Layout.preferredWidth: 26
                            Layout.preferredHeight: 26
                            Layout.alignment: Qt.AlignVCenter
                            radius: 10
                            color: timerResetHover.containsMouse
                                ? rootRef.withAlpha(rootRef.error, 0.35)
                                : rootRef.withAlpha(calPopup.popupFg, 0.08)

                            QIcon {
                                anchors.centerIn: parent
                                source: Qt.resolvedUrl("../assets/icons/refresh.svg")
                                color: calPopup.errorInk
                                iconSize: rootRef.fontSize + 2
                            }

                            MouseArea {
                                id: timerResetHover
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: rootRef.resetTimer()
                            }
                        }
                    }
                }
            }
        }
    }
}
}
