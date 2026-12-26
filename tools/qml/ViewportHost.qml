import QtQuick

Item {
    id: host
    property bool requested: true
    property string previewMode: "Styled"
    property real comparePosition: .5
    property bool editing: false
    property bool idleAnimation: false
    property bool painting: true
    property string paintLayer: ""
    property string paintOperation: "recolor"
    property bool filling: false
    property bool wrapFill: false
    property string material: "hair"
    property string layerMode: "visible"
    property string hiddenParts: ""
    property bool matchingColor: false
    property string styleSampleKey: ""
    signal colorMatched(int count)
    signal reviewed(int count, bool approved, bool allAngles)
    readonly property bool ready: loader.item ? loader.item.ready : false
    readonly property bool failed: loader.status === Loader.Error || (loader.item ? loader.item.failed : false)
    readonly property point hit: loader.item ? loader.item.hit : Qt.point(-1, -1)
    readonly property real viewZoom: loader.item ? loader.item.viewZoom : 1
    function control(action, factor) {
        if (loader.item) loader.item.forwardInput(action, 0, 0, factor)
    }
    function orbit(action, x, y, buttons) {
        if (ready) loader.item.forwardInput(action, x, y, buttons || 0)
    }
    function queueAction(action, value) {
        if (!ready) return false
        loader.item.forwardInput(action, 0, 0, value)
        return true
    }

    Loader {
        id: loader
        anchors.fill: parent
        active: studio.viewportAvailable && host.requested
        source: active ? "StudioViewport.qml" : ""
        opacity: host.ready ? 1 : 0
        onLoaded: {
            item.objectName = host.editing ? "editWebViewport" : "previewWebViewport"
            item.previewMode = Qt.binding(function() { return host.previewMode })
            item.comparePosition = Qt.binding(function() { return host.comparePosition })
            item.editing = Qt.binding(function() { return host.editing })
            item.idleAnimation = Qt.binding(function() { return host.idleAnimation })
            item.wrapFill = Qt.binding(function() { return host.wrapFill })
            item.filling = Qt.binding(function() { return host.filling })
            item.paintOperation = Qt.binding(function() { return host.paintOperation })
            item.paintLayer = Qt.binding(function() { return host.paintLayer })
            item.painting = Qt.binding(function() { return host.painting })
            item.material = Qt.binding(function() { return host.material })
            item.layerMode = Qt.binding(function() { return host.layerMode })
            item.hiddenParts = Qt.binding(function() { return host.hiddenParts })
            item.styleSampleKey = Qt.binding(function() { return host.styleSampleKey })
            item.matchingColor = Qt.binding(function() { return host.matchingColor })
            item.colorMatched.connect(function(count) { host.colorMatched(count) })
            item.reviewed.connect(function(count, approved, allAngles) { host.reviewed(count, approved, allAngles) })
        }
    }
}
