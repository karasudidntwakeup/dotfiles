pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
// Android-style YouTube client: phone sheet, same Pura X layout as WhatsApp.
Item {
    id: ytx
    property var rootRef: null
    property bool active: false
    property bool searching: false
    property bool searchFailed: false
    property string activeQuery: ""
    property real animProgress: ytx.active ? 1 : 0
    Behavior on animProgress { Anim { type: Anim.Bouncy; easing.overshoot: 3.2 } }

    // Smooth opacity ramp decoupled from the bouncy slide: OutBack
    // finishes ~95% in the first 150ms, which reads as a pop.
    property real fadeProgress: ytx.active ? 1 : 0
    Behavior on fadeProgress { Anim { type: Anim.SlowEffects } }

    opacity: ytx.fadeProgress
    visible: opacity > 0.01
    transform: Translate { y: (1 - ytx.animProgress) * 8 }

    Shortcut { sequence: "Ctrl+F"; enabled: ytx.active; onActivated: searchField.forceActiveFocus() }
    Shortcut { sequence: "Escape"; enabled: ytx.active; onActivated: ytx.requestClose() }

    // ---- Android roles from theme tokens (same source as WhatsApp) ----
    readonly property color bg: rootRef ? Qt.color(rootRef.colorOf("surface")) : "#0b141a"
    readonly property color header: rootRef ? Qt.color(rootRef.colorOf("surface_container")) : "#1f2c34"
    readonly property color field: rootRef ? Qt.color(rootRef.colorOf("surface_container_high")) : "#2a3942"
    readonly property color fg: ytx.waFg
    readonly property color waFg: rootRef ? Qt.color(rootRef.colorOf("on_surface")) : "#e9edef"
    readonly property color muted: rootRef ? Qt.color(rootRef.colorOf("on_surface_variant")) : "#8696a0"
    readonly property color divider: rootRef ? rootRef.withAlpha(Qt.color(rootRef.colorOf("outline_variant")), 0.5) : "#222d34"
    readonly property color green: rootRef ? Qt.color(rootRef.colorOf("primary")) : "#00a884"
    readonly property bool noShadow: Quickshell.env("QS_NO_SHADOW") === "1"

    readonly property int cornerRadius: 10
    readonly property int pad: 10
    readonly property int cardWidth: Math.min(568, Math.max(0, ytx.width - 32))
    readonly property int maxItems: 48
    readonly property int gridSpacing: 8
    readonly property real gridWidth: Math.max(0, cardWidth - pad * 2 + gridSpacing)
    readonly property int columns: Math.max(1, Math.min(3, Math.floor(gridWidth / 170)))
    readonly property real cellWidth: Math.max(1, gridWidth / columns - gridSpacing)
    readonly property int cellInset: 4
    readonly property int thumbSpacing: 5
    readonly property real thumbWidth: Math.max(1, cellWidth - cellInset * 2)
    readonly property int thumbHeight: Math.round(thumbWidth * 9 / 16)
    readonly property int titleHeight: Math.round((fontSize - 1) * 1.2) * 2
    readonly property int channelHeight: Math.max(10, fontSize - 3)
    readonly property int cellHeight: cellInset * 2 + thumbHeight + thumbSpacing + titleHeight + 2 + channelHeight
    readonly property string cardTile: "ytx_card"
    // Muted take on the periwinkle token — text/borders follow via contrastColor.
    readonly property color cardColor: {
        var base = rootRef ? rootRef.colorOf(cardTile) : "#f3dfd1"
        if (rootRef && rootRef.mixColor && rootRef.colorOf)
            base = rootRef.mixColor(base, rootRef.colorOf("surface_container_highest"), 0.2)
        return Qt.darker(base, 1.2)
    }
    readonly property color cardBorder: ytx.divider
    readonly property color accent: rootRef
        ? Qt.color(rootRef.colorOf("widget_error"))
        : "#bf616a"
    // Solid darkened selection bg: the old translucent-accent wash on the
    // pink card measured ~1.1:1 and red-on-pink text ~1.36:1 (unreadable).
    readonly property color selBg: Qt.darker(ytx.accent, 1.5)
    readonly property color selectedTileColor: rootRef ? rootRef.mixColor(header, selBg, 0.28) : selBg
    readonly property color selectedTitleColor: rootRef ? rootRef.readableColor(fg, selectedTileColor) : fg
    readonly property color selectedChannelColor: rootRef ? rootRef.mutedInk(selectedTileColor, 0.65) : muted
    // Text/alpha helpers live on root (contrastColor/withAlpha).
    readonly property string fontFamily: uiFont
    readonly property string uiFont: rootRef && rootRef.uiFont ? rootRef.uiFont : "Geist"
    readonly property int fontSize: rootRef && rootRef.fontSize ? Math.round(rootRef.fontSize) : 13
    readonly property int bottomMargin: 18
    readonly property string homeDir: Quickshell.env("HOME")
    readonly property string thumbCache: homeDir + "/.cache/rofi-youtube"
    property var videos: []
    property bool initialized: false
    property bool homeLoaded: false
    property bool homeFailed: false
    property bool pendingHome: false
    property string section: "home"
    property string musicError: ""
    readonly property bool showingFeed: !ytx.searching && ytx.activeQuery.length === 0
    readonly property bool showingHome: ytx.showingFeed && ytx.section === "home"
    readonly property bool showingMusic: ytx.showingFeed && ytx.section === "music"
    readonly property bool showingRecent: ytx.showingFeed && ytx.section === "recent"
    readonly property bool loading: ytx.searching || (ytx.showingHome && ytx.pendingHome)
                                   || (ytx.showingMusic && musicProc.running)
    property var thumbSources: ({})
    property var thumbQueue: []
    signal thumbResolved(string videoId, string url)

    // Grid delegates request images as they are created. Batch requests from
    // the same layout pass and keep one downloader per launcher.
    function requestThumb(videoId) {
        if (!/^[A-Za-z0-9_-]{11}$/.test(videoId)) return ""
        if (ytx.thumbSources[videoId] === undefined) {
            ytx.thumbSources[videoId] = ""
            ytx.thumbQueue.push(videoId)
            Qt.callLater(ytx.fetchThumbs)
        }
        return ytx.thumbSources[videoId]
    }

    function fetchThumbs() {
        if (thumbProc.running || !ytx.thumbQueue.length) return
        thumbProc.command = ["sh", Quickshell.shellDir + "/scripts/ytx-thumbs.sh",
            ytx.thumbCache].concat(ytx.thumbQueue)
        ytx.thumbQueue = []
        thumbProc.running = true
    }

    Process {
        id: thumbProc
        stdout: SplitParser {
            onRead: line => {
                const videoId = line.slice(1)
                const url = line[0] === "+" ? "file://" + ytx.thumbCache.split("/").map(encodeURIComponent).join("/")
                    + "/" + videoId + ".jpg" : "https://i.ytimg.com/vi/" + videoId + "/mqdefault.jpg"
                ytx.thumbSources[videoId] = url
                ytx.thumbResolved(videoId, url)
            }
        }
        onExited: Qt.callLater(ytx.fetchThumbs)
    }

    Process {
        id: homeProc
        onExited: (exitCode, exitStatus) => {
            ytx.pendingHome = false;
            if (exitCode === 0 && exitStatus === 0)
                homeFile.reload();
            else if (ytx.showingHome)
                ytx.homeFailed = true;
        }
    }
    Process {
        id: musicProc
        command: ["bash", Quickshell.shellDir + "/scripts/ytx-home.sh", "music"]
        stdout: StdioCollector { id: musicOutput }
        onExited: (exitCode, exitStatus) => {
            if (!ytx.showingMusic)
                return;
            if (exitStatus === 0 && exitCode === 0) {
                try {
                    ytx.videos = ytx.feedVideos(JSON.parse(musicOutput.text).results);
                    ytx.filter(searchField.text);
                    return;
                } catch (error) {
                    console.log("[ytx] Music results parse error:", error);
                }
            }
            ytx.videos = [];
            ytx.filter(searchField.text);
            ytx.musicError = exitStatus === 0 && exitCode === 2 ? "Sign in to YouTube in your browser"
                           : exitStatus === 0 && exitCode === 3 ? "Music feed unavailable for this account"
                           : "Couldn’t load Music";
        }
    }
    signal requestClose()
    // (alpha helper removed: use rootRef.withAlpha)
    function loadRecent() {
        if (recentFile)
            recentFile.reload();
    }
    function onRecentData(obj) {
        if (!obj || !obj.entries || !ytx.active || !ytx.showingRecent)
            return ;
        ytx.videos = ytx.feedVideos(obj.entries);
        ytx.filter(searchField.text);
    }
    function feedVideos(entries) {
        const arr = [];
        for (let i = 0; i < entries.length && arr.length < ytx.maxItems; i++) {
            const e = entries[i];
            if (!e || !e.id || !e.url)
                continue;
            arr.push({
                "title": e.title || "",
                "url": e.url,
                "channel": e.channel || "",
                "thumbnail": e.thumbnail || "",
                "thumbnailVideoId": e.thumbnailVideoId || e.id
            });
        }
        return arr;
    }
    function isSubsequence(sub, str) {
        var i = 0;
        var j = 0;
        while (i < sub.length && j < str.length) {
            if (sub[i] === str[j])
                i++;
            j++;
        }
        return i === sub.length;
    }
    function filter(text) {
        var q = text.trim().toLowerCase();
        listModel.clear();
        for (var i = 0; i < ytx.videos.length; i++) {
            var v = ytx.videos[i];
            var titleLower = v.title.toLowerCase();
            var ok = q.length === 0 || titleLower.indexOf(q) >= 0 || (v.channel.length > 0 && v.channel.toLowerCase().indexOf(q) >= 0) || ytx.isSubsequence(q, titleLower);
            if (!ok)
                continue;
            listModel.append({
                "title": v.title,
                "url": v.url,
                "channel": v.channel,
                "thumbnail": v.thumbnail,
                "thumbnailVideoId": v.thumbnailVideoId
            });
        }
        grid.currentIndex = listModel.count > 0 ? 0 : -1;
        grid.positionViewAtBeginning();
    }
    function play(args) {
        var cmd = ["bash", Quickshell.shellDir + "/scripts/ytx-play.sh"];
        for (var i = 0; i < args.length; i++)
            cmd.push(args[i]);
        Quickshell.execDetached(cmd);
    }
    function activate(asAudio) {
        var idx = grid.currentIndex;
        if (idx < 0 || idx >= listModel.count)
            return ;
        var it = listModel.get(idx);
        if (!it.url)
            return ;
        if (asAudio)
            ytx.play(["--no-video", "--ytdl-format=bestaudio/best", "--force-media-title=" + it.title, it.url]);
        else
            // 1080p cap: panel is 1920x1080, higher only burns CPU downscaling.
            ytx.play(["--ytdl-format=bv*[height<=1080][fps<=60][vcodec~='^(avc|h264)']+ba/bv*[height<=1080][fps<=60]+ba/b[height<=1080]/b", "--force-media-title=" + it.title, it.url]);
        ytx.requestClose();
    }
    function playAll(asAudio) {
        var urls = [];
        for (var i = 0; i < listModel.count; i++) {
            var it = listModel.get(i);
            if (it.url)
                urls.push(it.url);
        }
        if (urls.length === 0)
            return ;
        var args = [];
        if (asAudio)
            args.push("--no-video", "--ytdl-format=bestaudio/best");
        else
            args.push("--ytdl-format=bv*[height<=1080][fps<=60][vcodec~='^(avc|h264)']+ba/bv*[height<=1080][fps<=60]+ba/b[height<=1080]/b");
        for (var j = 0; j < urls.length; j++)
            args.push(urls[j]);
        ytx.play(args);
        ytx.requestClose();
    }
    function runSearch(q) {
        var query = q.trim();
        if (query.length === 0)
            return ;
        ytx.pendingHome = false;
        ytx.homeFailed = false;
        ytx.activeQuery = query;
        ytx.searchFailed = false;
        ytx.searching = true;
        ytx.startSearch()
    }
    function startSearch() {
        if (!ytx.searching || searchProc.running) return
        searchProc.query = ytx.activeQuery
        searchProc.command = ["bash", Quickshell.shellDir + "/scripts/ytx-search.sh", searchProc.query, "--stdout"]
        searchProc.running = true
    }
    function onSearchResults(obj) {
        if (!ytx.searching)
            return ;
        ytx.searching = false;
        if (!obj || !obj.results || obj.results.length === 0) {
            ytx.searchFailed = true;
            return ;
        }
        ytx.searchFailed = false;
        var arr = ytx.feedVideos(obj.results);
        if (arr.length === 0) {
            ytx.searchFailed = true;
            return ;
        }
        ytx.videos = arr;
        ytx.filter("");

    }
    function resetSearch() {
        searchField.text = "";
        ytx.activeQuery = "";
        ytx.searching = false;
        ytx.searchFailed = false;
    }
    function showRecent() {
        ytx.section = "recent";
        ytx.resetSearch();
        ytx.videos = [];
        ytx.filter("");
        ytx.homeLoaded = false;
        ytx.homeFailed = false;
        ytx.pendingHome = false;
        ytx.loadRecent();
    }
    function showMusic() {
        if (!ytx.showingMusic) {
            ytx.section = "music";
            ytx.resetSearch();
            ytx.videos = [];
            ytx.filter("");
        }
        ytx.refreshMusic();
    }
    function refreshMusic() {
        if (musicProc.running)
            return;
        ytx.musicError = "";
        musicProc.running = true;
    }
    function clearSearch() {
        if (ytx.activeQuery.length === 0)
            ytx.filter("");
        else if (ytx.section === "music")
            ytx.showMusic();
        else
            ytx.showRecent();
    }
    function ensureHome(force) {
        var switching = !ytx.showingHome;
        ytx.section = "home";
        ytx.resetSearch();
        if (switching) {
            ytx.videos = [];
            ytx.homeLoaded = false;
        }
        ytx.filter("");
        homeFile.reload();
        ytx.refreshFeed(force);
    }
    function refreshFeed(force) {
        ytx.pendingHome = true;
        if (homeProc.running)
            return ;
        ytx.homeFailed = false;
        homeProc.command = ["bash", Quickshell.shellDir + "/scripts/ytx-home.sh", "feed", force ? "force" : ""];
        homeProc.running = true;
    }
    function onHomeResults(obj) {
        if (!ytx.showingHome || !ytx.active)
            return ;
        ytx.pendingHome = homeProc.running;
        if (!obj || !obj.results || obj.results.length === 0) {
            ytx.homeFailed = true;
            return ;
        }
        var arr = ytx.feedVideos(obj.results);
        if (arr.length === 0) {
            ytx.homeFailed = true;
            return ;
        }
        ytx.homeLoaded = true;
        ytx.homeFailed = false;
        if (JSON.stringify(ytx.videos) !== JSON.stringify(arr)) {
            ytx.videos = arr;
            ytx.filter(searchField.text);

        }
    }
    onActiveChanged: {
        if (ytx.active) {
            if (!ytx.initialized) {
                ytx.initialized = true;
                ytx.ensureHome(false);
            } else if (ytx.showingHome) {
                homeFile.reload();
                ytx.refreshFeed(false);
            } else if (ytx.showingMusic) {
                ytx.refreshMusic();
            }
            focusRequest.restart();
        } else {
            focusRequest.stop();
        }
    }
    ListModel {
        id: listModel
    }
    Process {
        id: searchProc
        property string query: ""
        stdout: SplitParser {
            onRead: line => {
                if (!ytx.searching || searchProc.query !== ytx.activeQuery) return
                try { ytx.onSearchResults(JSON.parse(line)) }
                catch (error) { ytx.onSearchResults(null) }
            }
        }
        onExited: {
            if (!ytx.searching) return
            if (searchProc.query === ytx.activeQuery) ytx.onSearchResults(null)
            else Qt.callLater(ytx.startSearch)
        }
    }
    FileView {
        id: homeFile
        path: ytx.homeDir + "/.cache/quickshell/ytx-home.json"
        watchChanges: true
        blockLoading: false
        onFileChanged: homeFile.reload()
        onLoaded: {
            if (!ytx.showingHome)
                return ;
            try {
                var obj = JSON.parse(String(homeFile.text()));
                ytx.onHomeResults(obj);
            } catch (err) {
                console.log("[ytx] home parse error:", err);
                ytx.pendingHome = homeProc.running;
                ytx.homeFailed = true;
            }
        }
        onLoadFailed: (error) => {
            if (!ytx.showingHome)
                return ;
            console.log("[ytx] home results load failed:", error);
            ytx.pendingHome = homeProc.running;
            ytx.homeFailed = true;
        }
    }
    FileView {
        id: recentFile
        path: ytx.homeDir + "/.config/yt-x/recent.json"
        watchChanges: false
        blockLoading: true
        onLoaded: {
            if (!ytx.showingRecent)
                return ;
            try {
                var obj = JSON.parse(String(recentFile.text()));
                ytx.onRecentData(obj);
            } catch (err) {
                console.log("[ytx] recent parse error:", err);
            }
        }
        onLoadFailed: (error) => {
            console.log("[ytx] recent load failed:", error);
        }
    }
    Timer {
        id: focusRequest
        interval: 40
        repeat: false
        onTriggered: searchField.forceActiveFocus()
    }
    Timer {
        interval: 300000
        repeat: true
        running: ytx.active && ytx.showingHome
        onTriggered: ytx.refreshFeed(false)
    }
    // ---------- sheet (same Pura X phone sheet as WhatsApp) ----------
    MouseArea { anchors.fill: parent; onClicked: ytx.requestClose() }

    Rectangle {
        id: card
        width: ytx.cardWidth
        height: Math.min(620, Math.max(0, parent.height - ytx.bottomMargin - 48))
        anchors.horizontalCenter: parent.horizontalCenter
        y: Math.floor(parent.height - card.height - ytx.bottomMargin)
        radius: 10
        topLeftRadius: 10
        topRightRadius: 10
        bottomLeftRadius: 10
        bottomRightRadius: 10
        antialiasing: true
        color: ytx.header
        border.width: 1
        border.color: ytx.divider
        clip: true
        layer.enabled: !ytx.noShadow
        layer.effect: MultiEffect {
            shadowEnabled: !ytx.noShadow
            shadowBlur: 0.9
            blurMax: 28
            shadowHorizontalOffset: 5
            shadowVerticalOffset: 10
            shadowColor: Qt.rgba(0, 0, 0, 0.9)
            shadowOpacity: 0.95
        }

        Rectangle {
            anchors.fill: parent
            radius: 10
            topLeftRadius: 10
            topRightRadius: 10
            bottomLeftRadius: 10
            bottomRightRadius: 10
            color: "transparent"
            border.width: 1
            border.color: Qt.rgba(0, 0, 0, 0.4)
            z: 10
        }

        ColumnLayout {
            id: contentColumn
            anchors.fill: parent
            spacing: 0
            Rectangle { // header (android, like WhatsApp)
                Layout.fillWidth: true
                Layout.preferredHeight: 48
                radius: 10
                topLeftRadius: 10
                topRightRadius: 10
                bottomLeftRadius: 0
                bottomRightRadius: 0
                antialiasing: true
                color: ytx.header
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 16; anchors.rightMargin: 8
                    spacing: 8
                    Image {
                        Layout.preferredWidth: 28; Layout.preferredHeight: 20
                        Layout.alignment: Qt.AlignVCenter
                        fillMode: Image.PreserveAspectFit
                        smooth: true; mipmap: true; asynchronous: true
                        source: Qt.resolvedUrl("../assets/youtube.svg")
                    }
                    Text {
                        text: "YouTube"; color: ytx.waFg
                        font.family: ytx.uiFont; font.pixelSize: ytx.fontSize + 3; font.weight: Font.Bold
                        Layout.alignment: Qt.AlignVCenter
                    }
                    Item { Layout.fillWidth: true }
                    Rectangle { // inline search
                        Layout.preferredWidth: Math.min(220, Math.max(96, ytx.cardWidth - 190))
                        Layout.preferredHeight: 28
                        Layout.alignment: Qt.AlignVCenter
                        radius: 10; color: ytx.field
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 14; anchors.rightMargin: 6
                            spacing: 8
                            QIcon { source: Qt.resolvedUrl("../assets/icons/search.svg"); color: ytx.muted; iconSize: 15 }
                            CharField {
                                id: searchField
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                textColor: ytx.waFg
                                font.family: ytx.uiFont
                                font.pixelSize: ytx.fontSize
                                font.weight: Font.Medium
                                placeholderText: "Search YouTube"
                                placeholderTextColor: ytx.muted
                                selectByMouse: true
                                verticalAlignment: Text.AlignVCenter
                                onTextEdited: {
                                    if (searchField.text.trim().length === 0)
                                        ytx.clearSearch();
                                    else
                                        ytx.filter(searchField.text);
                                }
                                Keys.onDownPressed: (event) => {
                                    grid.moveCurrentIndexDown();
                                    event.accepted = true;
                                }
                                Keys.onUpPressed: (event) => {
                                    grid.moveCurrentIndexUp();
                                    event.accepted = true;
                                }
                                Keys.onRightPressed: (event) => {
                                    if (grid.currentIndex < listModel.count - 1)
                                        grid.currentIndex++;
                                    event.accepted = true;
                                }
                                Keys.onLeftPressed: (event) => {
                                    if (grid.currentIndex > 0)
                                        grid.currentIndex--;
                                    event.accepted = true;
                                }
                                Keys.onReturnPressed: (event) => {
                                    var q = searchField.text.trim();
                                    var asAudio = event.modifiers & Qt.AltModifier;
                                    if (q.length > 0 && q !== ytx.activeQuery && !ytx.searching)
                                        ytx.runSearch(q);
                                    else
                                        ytx.activate(asAudio);
                                    event.accepted = true;
                                }
                                Keys.onPressed: (event) => {
                                    if (event.key === Qt.Key_1 && (event.modifiers & Qt.AltModifier)) {
                                        ytx.ensureHome(false);
                                        searchField.text = "";
                                        searchField.forceActiveFocus();
                                        ytx.filter("");
                                        event.accepted = true;
                                        return ;
                                    }
                                    if (event.key === Qt.Key_P) {
                                        var q = searchField.text.trim();
                                        if (q.length > 0 && ytx.activeQuery.length === 0 && !ytx.searching)
                                            ytx.runSearch(q);
                                        else if (listModel.count > 0)
                                            ytx.playAll(false);
                                        event.accepted = true;
                                    }
                                }
                                Keys.onEscapePressed: (event) => {
                                    ytx.requestClose();
                                    event.accepted = true;
                                }
                            }
                            Rectangle {
                                visible: searchField.text.length > 0
                                Layout.preferredWidth: 24
                                Layout.preferredHeight: 24
                                Layout.alignment: Qt.AlignVCenter
                                radius: 10
                                color: "transparent"
                                QIcon {
                                    anchors.centerIn: parent
                                    source: Qt.resolvedUrl("../assets/icons/close.svg")
                                    color: ytx.muted
                                    iconSize: 13
                                }
                                MouseArea {
                                    id: clearHover
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        searchField.text = "";
                                        searchField.forceActiveFocus();
                                        ytx.clearSearch();
                                    }
                                }
                            }
                        }
                    }
                    Item { Layout.fillWidth: true }
                    IconBtn {
                        icon: "refresh"
                        tint: ytx.waFg
                        enabled: ytx.showingMusic ? !musicProc.running : !homeProc.running
                        onClicked: {
                            if (ytx.showingMusic)
                                ytx.refreshMusic();
                            else
                                ytx.ensureHome(true);
                        }
                    }
                }
            }
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 30
                Layout.leftMargin: ytx.pad; Layout.rightMargin: ytx.pad
                visible: true
                BusyIndicator {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    width: 16
                    height: 16
                    running: ytx.loading
                    visible: ytx.loading
                }
                Text {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: ytx.loading ? 22 : 2
                    anchors.right: chipRow.left
                    anchors.rightMargin: 12
                    elide: Text.ElideRight
                    text: {
                        if (ytx.searching)
                            return "Searching…";
                        if (ytx.loading)
                            return "Loading…";
                        if (ytx.searchFailed)
                            return "No results";
                        if (ytx.activeQuery.length > 0)
                            return ytx.videos.length + " results";
                        if (ytx.showingMusic)
                            return ytx.musicError || (ytx.videos.length ? ytx.videos.length + " recommended" : "No music recommendations");
                        if (ytx.homeFailed)
                            return "Couldn’t load";
                        return ytx.homeLoaded ? ytx.videos.length + " recommended" : "";
                    }
                    font.family: ytx.uiFont
                    font.pixelSize: Math.max(10, ytx.fontSize - 1)
                    color: ytx.searchFailed || (ytx.showingHome && ytx.homeFailed) || (ytx.showingMusic && ytx.musicError)
                           ? ytx.rootRef.readableColor(ytx.rootRef.error, ytx.header) : ytx.muted
                }
                Row {
                    id: chipRow
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 8
                    Repeater {
                        model: [
                            { section: "home", label: "Home", icon: "home" },
                            { section: "music", label: "Music", icon: "music" },
                            { section: "recent", label: "Recent", icon: "history" }
                        ]
                        delegate: Rectangle {
                            id: chip
                            required property var modelData
                            readonly property bool selected: ytx.showingFeed && ytx.section === chip.modelData.section

                            function activate() {
                                switch (chip.modelData.section) {
                                case "home":
                                    ytx.ensureHome(false);
                                    break;
                                case "music":
                                    ytx.showMusic();
                                    break;
                                case "recent":
                                    ytx.showRecent();
                                    break;
                                }
                                searchField.forceActiveFocus();
                            }

                            width: chipContent.implicitWidth + 20
                            height: 22
                            radius: 10
                            color: ytx.rootRef.withAlpha(ytx.fg, chip.selected ? 0.24 : chipHover.containsMouse ? 0.2 : 0.08)
                            Accessible.role: Accessible.Button
                            Accessible.name: chip.modelData.label
                            Accessible.onPressAction: chip.activate()

                            Row {
                                id: chipContent
                                anchors.centerIn: parent
                                spacing: 5
                                QIcon {
                                    anchors.verticalCenter: parent.verticalCenter
                                    source: Qt.resolvedUrl("../assets/icons/" + chip.modelData.icon + ".svg")
                                    color: ytx.fg
                                    iconSize: Math.max(10, ytx.fontSize - 1)
                                }
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: chip.modelData.label
                                    color: ytx.fg
                                    font.family: ytx.uiFont
                                    font.pixelSize: Math.max(10, ytx.fontSize - 2)
                                }
                            }
                            MouseArea {
                                id: chipHover
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: chip.activate()
                            }
                        }
                    }
                }
            }
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.leftMargin: ytx.pad; Layout.rightMargin: ytx.pad
                Layout.topMargin: 4; Layout.bottomMargin: ytx.pad
                // The window can have no size for the first frames after it
                // maps; with degenerate widths every cell would pile at the
                // origin for a flash. Keep the grid hidden until sane.
                visible: ytx.width > 64
                GridView {
                    id: grid
                    anchors.left: parent.left
                    anchors.top: parent.top
                    width: ytx.gridWidth
                    height: parent.height
                    model: ytx.width > 64 ? listModel : null
                    cellWidth: Math.max(1, width / ytx.columns)
                    cellHeight: ytx.cellHeight + ytx.gridSpacing
                    boundsBehavior: Flickable.StopAtBounds
                    clip: true
                    currentIndex: 0
                    highlightFollowsCurrentItem: true
                    // Springy grid motion while filtering. Overshoot is moderated from the
                    // default 2.6 so cells bounce without fully crossing each other.
                    move: Transition {
                        Anim { property: "x"; type: Anim.BouncyFast; easing.overshoot: 1.5 }
                        Anim { property: "y"; type: Anim.BouncyFast; easing.overshoot: 1.5 }
                        Anim { property: "opacity"; to: 1; type: Anim.DefaultEffects }
                    }
                    displaced: Transition {
                        Anim { property: "x"; type: Anim.BouncyFast; easing.overshoot: 1.5 }
                        Anim { property: "y"; type: Anim.BouncyFast; easing.overshoot: 1.5 }
                    }
                    add: Transition {
                        Anim { property: "opacity"; from: 0; to: 1; type: Anim.DefaultEffects }
                    }
                    delegate: Item {
                        id: cell
                        required property int index
                        required property string title
                        required property string channel
                        required property string thumbnail
                        required property string thumbnailVideoId
                        readonly property bool isSelected: grid.currentIndex === index
                        readonly property string remoteThumb: /^[A-Za-z0-9_-]{11}$/.test(cell.thumbnailVideoId)
                                                              ? "https://i.ytimg.com/vi/" + cell.thumbnailVideoId + "/mqdefault.jpg" : ""
                        property bool thumbnailFailed: false
                        readonly property string requestedThumbnail: !cell.thumbnail || cell.thumbnailFailed
                                                                     ? ytx.requestThumb(cell.thumbnailVideoId) : ""
                        property string resolvedThumbnail: ""
                        onThumbnailVideoIdChanged: resolvedThumbnail = ""
                        onThumbnailChanged: thumbnailFailed = false
                        Connections {
                            target: ytx
                            function onThumbResolved(videoId, url) {
                                if (cell.thumbnailVideoId === videoId) cell.resolvedThumbnail = url
                            }
                        }

                        width: ytx.cellWidth
                        height: ytx.cellHeight
                        Rectangle {
                            anchors.fill: parent
                            radius: 10
                            color: isSelected ? ytx.selectedTileColor : "transparent"
                            border.width: isSelected ? 2 : 0
                            border.color: ytx.selBg
                            Behavior on color {
                                CAnim { type: CAnim.FastEffects }
                            }
                        }
                        Column {
                            anchors.fill: parent
                            anchors.topMargin: ytx.cellInset
                            anchors.leftMargin: ytx.cellInset
                            anchors.rightMargin: ytx.cellInset
                            anchors.bottomMargin: ytx.cellInset
                            spacing: ytx.thumbSpacing
                            Rectangle {
                                width: ytx.thumbWidth
                                height: ytx.thumbHeight
                                radius: 10
                                clip: true
                                color: "transparent"
                                border.width: 1
                                border.color: rootRef.withAlpha(ytx.fg, 0.15)
                                Image {
                                    id: thumbImg
                                    anchors.fill: parent
                                    source: cell.thumbnail && !cell.thumbnailFailed ? cell.thumbnail
                                            : (cell.resolvedThumbnail || cell.requestedThumbnail)
                                    sourceSize: Qt.size(ytx.thumbWidth * 2, ytx.thumbHeight * 2)
                                    fillMode: Image.PreserveAspectCrop
                                    asynchronous: true
                                    clip: true
                                    // Thumbnails spring in with a bouncy pop + a
                                    // slight straightening wobble.
                                    opacity: status === Image.Ready ? 1 : 0
                                    Behavior on opacity { Anim { type: Anim.DefaultEffects } }
                                    scale: status === Image.Ready ? 1 : 0.75
                                    Behavior on scale { Anim { type: Anim.BouncyFast; easing.overshoot: 3.2 } }
                                    rotation: status === Image.Ready ? 0 : -5
                                    Behavior on rotation { Anim { type: Anim.BouncyFast; easing.overshoot: 2.5 } }
                                    transformOrigin: Item.Center
                                    onStatusChanged: {
                                        if (thumbImg.status !== Image.Error)
                                            return;
                                        if (cell.thumbnail && !cell.thumbnailFailed)
                                            cell.thumbnailFailed = true;
                                        else if (String(thumbImg.source).startsWith("file:"))
                                            cell.resolvedThumbnail = cell.remoteThumb;
                                    }
                                }
                                Rectangle {
                                    visible: thumbImg.status !== Image.Ready
                                    anchors.fill: parent
                                    radius: 10
                                    color: isSelected ? ytx.selBg : rootRef.withAlpha(ytx.fg, 0.08)
                                }
                            }
                            Column {
                                width: parent.width
                                spacing: 2
                                Text {
                                    width: parent.width
                                    height: ytx.titleHeight
                                    text: title
                                    elide: Text.ElideRight
                                    wrapMode: Text.Wrap
                                    maximumLineCount: 2
                                    font.family: ytx.uiFont
                                    font.pixelSize: ytx.fontSize - 1
                                    font.weight: isSelected ? Font.DemiBold : Font.Medium
                                    color: isSelected ? ytx.selectedTitleColor : ytx.fg
                                    lineHeight: 1.2
                                }
                                Text {
                                    width: parent.width
                                    height: ytx.channelHeight
                                    visible: channel.length > 0
                                    text: channel
                                    elide: Text.ElideRight
                                    verticalAlignment: Text.AlignVCenter
                                    font.family: ytx.uiFont
                                    font.pixelSize: Math.max(9, ytx.fontSize - 3)
                                    color: isSelected ? ytx.selectedChannelColor : ytx.muted
                                }
                            }
                        }
                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                grid.currentIndex = index;
                                ytx.activate(false);
                            }
                        }
                    }
                }
            }
        }
    }

    }
