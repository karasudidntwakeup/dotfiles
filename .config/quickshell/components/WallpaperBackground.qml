pragma ComponentBehavior: Bound

import Quickshell
import Quickshell.Wayland
import Quickshell.Io
import QtQuick

// QS-native wallpaper background, one instance per screen (via Variants).
// Reads current.txt + transition.txt from the wallpaper cache dir and
// crossfades/slides/scales the new image in.
//
// transition.txt names mirror WallpaperPicker.transitionModel.
// Wave/ripple sine displacement is approximated as a directional reveal +
// fade (a true GPU wave would need a ShaderEffect pass).
PanelWindow {
    id: bg
    required property var modelData
    screen: modelData

    WlrLayershell.namespace: "qs-wallpaper"
    WlrLayershell.layer: WlrLayer.Background
    anchors.top: true
    anchors.bottom: true
    anchors.left: true
    anchors.right: true
    exclusionMode: ExclusionMode.Ignore
    color: "black"

    readonly property string cacheDir: (Quickshell.env("XDG_CACHE_HOME") || (Quickshell.env("HOME") + "/.cache")) + "/quickshell/wallpaper"
    readonly property size wallpaperSize: Qt.size(Math.ceil(bg.width * bg.devicePixelRatio),
                                                  Math.ceil(bg.height * bg.devicePixelRatio))

    property string requestedSource: ""
    property string requestedEffect: "fade"
    property WallpaperLayer currentLayer: layerA
    readonly property WallpaperLayer incomingLayer: currentLayer === layerA ? layerB : layerA

    property int transitionDuration: 0

    function isGif(p) {
        return String(p || "").toLowerCase().split(/[?#]/)[0].endsWith(".gif")
    }

    function durFor(name) {
        switch (name) {
        case "none": return 0
        case "simple": return 300
        case "fade-fast": return 400
        case "fade-slow": return 1500
        case "fade": return 750
        case "wipe": return 700
        case "wipe-h": return 700
        case "wipe-v": return 700
        case "wipe-diag": return 700
        case "wave": return 800
        case "wave-big": return 900
        case "wave-steep": return 800
        case "slide-left": return 600
        case "slide-right": return 600
        case "slide-up": return 600
        case "slide-down": return 600
        case "grow": return 800
        case "grow-corner": return 800
        case "grow-top": return 800
        case "iris": return 800
        case "any": return 800
        case "implode": return 800
        case "ripple": return 900
        default: return 750
        }
    }

    function showWallpaper(path, transition) {
        var p = String(path || "").trim()
        if (p.length === 0) return
        bg.requestedSource = p.startsWith("file://") ? p : "file://" + p.split("/").map(encodeURIComponent).join("/")
        bg.requestedEffect = String(transition || "fade").trim().split(/\s+/)[0] || "fade"
        Qt.callLater(bg.updateWallpaper)
    }

    function updateWallpaper() {
        if (anim.running || !bg.requestedSource) return

        var incoming = bg.incomingLayer
        if (bg.requestedSource === bg.currentLayer.imageSource) {
            incoming.imageSource = ""
            return
        }

        if (incoming.imageSource !== bg.requestedSource) {
            incoming.imageSource = bg.requestedSource
            // Let the image source bindings update before checking status.
            Qt.callLater(bg.updateWallpaper)
            return
        }
        if (incoming.loadStatus !== Image.Ready) return

        bg.transitionDuration = durFor(bg.requestedEffect)
        if (!bg.currentLayer.imageSource || bg.transitionDuration === 0) {
            finishWallpaper()
            return
        }

        setupFront(incoming, bg.requestedEffect)
        anim.start()
    }

    function finishWallpaper() {
        var previous = bg.currentLayer
        var incoming = bg.incomingLayer
        incoming.opacity = 1
        incoming.x = 0
        incoming.y = 0
        incoming.scale = 1
        previous.opacity = 0
        bg.currentLayer = incoming
        previous.imageSource = ""
        Qt.callLater(bg.updateWallpaper)
    }

    function setupFront(incoming, effect) {
        var W = bg.width
        var H = bg.height
        // Defaults: centered crossfade.
        incoming.opacity = 0
        incoming.x = 0
        incoming.y = 0
        incoming.scale = 1
        incoming.transformOrigin = Item.Center
        switch (effect) {
        case "simple":
        case "fade":
        case "fade-fast":
        case "fade-slow":
            break
        case "slide-left": // new slides in from the left
            incoming.x = -W
            break
        case "slide-right": // new slides in from the right
            incoming.x = W
            break
        case "slide-up": // hint: "slide from top"
            incoming.y = -H
            break
        case "slide-down": // hint: "slide from bottom"
            incoming.y = H
            break
        case "wipe-h":
            incoming.x = W
            break
        case "wipe-v":
            incoming.y = H
            break
        case "wipe":
            incoming.x = -W * 0.5
            incoming.y = -H * 0.5
            break
        case "wipe-diag":
            incoming.x = W * 0.5
            incoming.y = -H * 0.5
            break
        case "wave":
        case "wave-big":
        case "wave-steep":
            // APPROX: sine-wave pixel displacement would need a
            // ShaderEffect; this is a diagonal reveal + fade.
            // Same duration, same direction family.
            incoming.x = -W * 0.4
            incoming.y = -H * 0.25
            break
        case "grow":
            incoming.scale = 0.3
            break
        case "grow-corner":
            incoming.scale = 0.3
            incoming.transformOrigin = Item.BottomRight
            break
        case "grow-top":
            incoming.scale = 0.3
            incoming.transformOrigin = Item.Top
            break
        case "iris":
        case "center":
            incoming.scale = 0.2
            break
        case "any":
            incoming.scale = 0.2
            // Deterministic pseudo-random origin from path length so the
            // "anywhere" preset varies without extra state.
            const origins = [Item.TopLeft, Item.TopRight, Item.BottomLeft, Item.BottomRight, Item.Center]
            incoming.transformOrigin = origins[incoming.imageSource.length % origins.length]
            break
        case "implode":
        case "outer":
            incoming.scale = 1.4
            break
        case "ripple":
            // Anchored at bottom-left (matches the picker preset map).
            incoming.scale = 1.4
            incoming.transformOrigin = Item.BottomLeft
            break
        case "left":
            incoming.x = -W
            break
        case "right":
            incoming.x = W
            break
        case "top":
            incoming.y = -H
            break
        case "bottom":
            incoming.y = H
            break
        default:
            break
        }
    }

    // Keep the decoded image in its own layer when it becomes the wallpaper.
    component WallpaperLayer: Item {
        id: wallpaperLayer
        property string imageSource: ""
        readonly property bool animated: bg.isGif(imageSource)
        readonly property int loadStatus: animated ? animatedImage.status : stillImage.status
        readonly property bool current: bg.currentLayer === wallpaperLayer

        width: parent.width
        height: parent.height
        z: current ? 0 : 1
        opacity: 0

        onLoadStatusChanged: Qt.callLater(bg.updateWallpaper)

        Image {
            id: stillImage
            anchors.fill: parent
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            sourceSize: bg.wallpaperSize
            retainWhileLoading: true
            source: wallpaperLayer.animated ? "" : wallpaperLayer.imageSource
        }

        AnimatedImage {
            id: animatedImage
            anchors.fill: parent
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            source: wallpaperLayer.animated ? wallpaperLayer.imageSource : ""
            playing: wallpaperLayer.current || anim.running
        }
    }

    WallpaperLayer { id: layerA }
    WallpaperLayer { id: layerB }

    // Animators update the scene graph directly while QML handles picker and theme changes.
    ParallelAnimation {
        id: anim
        OpacityAnimator {
            target: bg.incomingLayer
            from: 0
            to: 1
            duration: bg.transitionDuration
            easing.type: Easing.InOutSine
        }
        XAnimator {
            target: bg.incomingLayer
            from: bg.incomingLayer.x
            to: 0
            duration: bg.transitionDuration
            easing.type: Easing.InOutSine
        }
        YAnimator {
            target: bg.incomingLayer
            from: bg.incomingLayer.y
            to: 0
            duration: bg.transitionDuration
            easing.type: Easing.InOutSine
        }
        ScaleAnimator {
            target: bg.incomingLayer
            from: bg.incomingLayer.scale
            to: 1
            duration: bg.transitionDuration
            easing.type: Easing.InOutSine
        }
        onFinished: bg.finishWallpaper()
    }

    FileView {
        id: curFile
        path: bg.cacheDir + "/current.txt"
        watchChanges: true
        blockLoading: true
        onFileChanged: curFile.reload()
        onLoaded: {
            transFile.wallpaperPath = curFile.text()
            transFile.reload()
        }
        onLoadFailed: error => console.log("[wallpaper] current.txt:", error)
    }

    FileView {
        id: transFile
        property string wallpaperPath: ""
        path: bg.cacheDir + "/transition.txt"
        blockLoading: true
        onLoaded: bg.showWallpaper(wallpaperPath, transFile.text())
        onLoadFailed: bg.showWallpaper(wallpaperPath, "fade")
    }
}
