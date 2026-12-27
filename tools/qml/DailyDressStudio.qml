import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

ApplicationWindow {
    id: window
    width: 1440; height: 900
    minimumWidth: 980; minimumHeight: 680
    visible: true
    title: "Daily Dress · Local Styling Studio"
    readonly property bool integratedTitleBar: Qt.platform.os === "windows"
    flags: integratedTitleBar ? Qt.Window | Qt.FramelessWindowHint : Qt.Window
    color: "#fffaf7"
    font.family: "Segoe UI"
    readonly property bool compactControls: height < 760 || (wardrobeOpen && (height - 110) * mainSplit < 370)
    font.pixelSize: 14
    property color ink: "#42394b"
    property color muted: "#83798d"
    property color accent: "#795ab6"
    property color line: "#eee6f2"
    property string activeMaterial: "hair"
    onActiveMaterialChanged: {
        if (inspectorScroll && inspectorScroll.contentItem)
            inspectorScroll.contentItem.contentY = 0
    }
    property bool eyePlacementOpen: false
    readonly property bool showMaterialCounts: studio.editorMode === "pixels" && !studio.texturePainting
        && (activeMaterial === "outfit" || activeMaterial === "accessory")
    onShowMaterialCountsChanged: studio.setMaterialInspection(showMaterialCounts)
    property real comparePosition: .5
    property real mainSplit: .68
    property bool splitWasDragged: false
    property string splitMonitorKey: ""
    property bool allowClose: false
    readonly property string activeWorkspace: studio.editorMode
    readonly property bool wardrobeAvailable: !activeWorkspace || (activeWorkspace === "pixels" && !studio.samplingColor)
    property bool wardrobeCollapsed: false
    property var collapsedWardrobeLocation: null
    readonly property bool wardrobeOpen: wardrobeAvailable && !wardrobeCollapsed
    readonly property bool wardrobeKeysEnabled: wardrobeOpen && !studio.texturePainting && !categoryDialog.visible && !skinNameDialog.visible && !undoBoundaryDialog.visible
        && !(activeFocusItem instanceof TextInput || activeFocusItem instanceof TextEdit)
    readonly property bool sortingKeysEnabled: studio.hasSkins && wardrobeKeysEnabled
    function monitorKey() {
        return Math.round(Screen.virtualX) + ":" + Math.round(Screen.virtualY) + ":" + Math.round(Screen.width) + ":" + Math.round(Screen.height)
    }
    function refit() {
        const key = monitorKey()
        if (key !== splitMonitorKey) {
            splitMonitorKey = key
            const saved = studio.splitForMonitor(key)
            splitWasDragged = saved >= 0
            mainSplit = saved >= 0 ? saved : Math.max(.52, Math.min(.72, (height - 320) / Math.max(1, height - 24)))
        }
        if (!splitWasDragged) mainSplit = Math.max(.52, Math.min(.72, (height - 320) / Math.max(1, height - 24)))
    }
    onHeightChanged: Qt.callLater(refit)
    onWidthChanged: Qt.callLater(refit)
    onScreenChanged: Qt.callLater(refit)
    function ensureStyleWorkspace() {
        if (!window.allowClose && studio.hasSkins && studio.editorMode === "") studio.openPixels()
    }
    Component.onCompleted: { Qt.callLater(refit); Qt.callLater(ensureStyleWorkspace) }
    onClosing: function(close) {
        if (allowClose) return
        close.accepted = false
        studio.finishClose()
        if (studio.pendingPaintDrafts > 0) closeDraftDialog.open()
        else if (studio.flushForClose()) { allowClose = true; close.accepted = true; Qt.callLater(function() { Qt.quit() }) }
        else closeError.open()
    }
    function sortSkin(status) {
        carousel.cancelFlick()
        if (status === "remove") studio.toggleRemoved()
        else studio.setStatus(status)
    }
    property var wardrobeBack: []
    property var wardrobeForward: []
    property bool searchingWardrobe: false
    function currentWardrobeLocation() {
        const location = studio.wardrobeLocation()
        location.offset = Math.max(0, carousel.contentX - carousel.originX)
        return location
    }
    function restoreCarouselOffset(location) {
        Qt.callLater(function() {
            carousel.forceLayout()
            carousel.contentX = carousel.originX + Math.min(location.offset, Math.max(0, carousel.contentWidth - carousel.width))
        })
    }
    function rememberWardrobeLocation() {
        carousel.cancelFlick()
        pushWardrobeLocation(currentWardrobeLocation())
    }
    function pushWardrobeLocation(location) {
        wardrobeBack = [...wardrobeBack.slice(-49), location]
        wardrobeForward = []
    }
    function rememberSkinSelection(index) {
        if (!studio.reviewMode && index !== studio.selectedIndex && index >= 0 && index < carousel.count)
            rememberWardrobeLocation()
    }
    function changeWardrobeFilter(filter) {
        searchingWardrobe = false
        rememberWardrobeLocation()
        studio.setFilter(filter)
    }
    function navigateWardrobe(back) {
        const history = back ? wardrobeBack : wardrobeForward
        if (!history.length) return
        carousel.cancelFlick()
        const previous = currentWardrobeLocation()
        const destination = history[history.length - 1]
        if (!studio.restoreWardrobeLocation(destination)) {
            wardrobeBack = []
            wardrobeForward = []
            return
        }
        searchingWardrobe = false
        wardrobeSearch.text = destination.search
        if (back) {
            wardrobeBack = history.slice(0, -1)
            wardrobeForward = [...wardrobeForward, previous]
        } else {
            wardrobeForward = history.slice(0, -1)
            wardrobeBack = [...wardrobeBack, previous]
        }
        restoreCarouselOffset(destination)
        carousel.forceActiveFocus()
    }
    onActiveWorkspaceChanged: {
        if (!activeWorkspace && wardrobeOpen) Qt.callLater(function() { carousel.forceActiveFocus() })
    }
    // Explicit light palette: Windows dark-mode defaults otherwise make input
    // text nearly white on our deliberately pale custom field backgrounds.
    palette.text: ink
    palette.base: "#f7f3fb"
    palette.button: "#f7f3fb"
    palette.buttonText: ink
    palette.highlight: accent
    palette.highlightedText: "#ffffff"
    palette.window: "#fffafd"
    palette.windowText: ink
    palette.toolTipBase: "#fffafd"
    palette.toolTipText: ink

    Popup {
        id: wardrobeCategoryPopup
        objectName: "wardrobeCategoryPopup"
        parent: Overlay.overlay
        width: 200
        padding: 8
        margins: 8
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        exit: Transition { NumberAnimation { property: "opacity"; to: 0; duration: 120 } }
        enter: Transition { NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 100 } }
        background: SoftPopupSurface {}
        property string skinKey: ""
        property var draft: []
        function openForSkin(position) {
            skinKey = studio.selectedSkinKey
            draft = Array.from(studio.selectedTags)
            x = position.x
            y = position.y - height - 4
            open()
        }
        Connections {
            target: studio
            function onSelectionChanged() {
                if (wardrobeCategoryPopup.visible && studio.selectedSkinKey !== wardrobeCategoryPopup.skinKey)
                    wardrobeCategoryPopup.close()
            }
        }
        contentItem: ColumnLayout {
            LabelText { text: "Categories"; font.bold: true }
            ScrollView {
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(categoryChecks.height, window.height / 2)
                contentWidth: availableWidth
                clip: true
                Item {
                    id: categoryChecks
                    width: parent.width
                    height: categoryRows.height
                    Column {
                        id: categoryRows
                        width: parent.width
                        Repeater {
                            id: categoryRepeater
                            model: studio.categories
                            Toggle {
                                required property var modelData
                                objectName: "skinCategory-" + modelData.key
                                width: categoryRows.width
                                text: modelData.name
                                checked: wardrobeCategoryPopup.draft.includes(modelData.key)
                            }
                        }
                    }
                    MouseArea {
                        anchors.fill: parent
                        preventStealing: true
                        property int lastRow: -1
                        property bool checking: false
                        function rowAt(y) {
                            for (let i = 0; i < categoryRepeater.count; i++) {
                                const row = categoryRepeater.itemAt(i)
                                if (row && y >= row.y && y < row.y + row.height)
                                    return i
                            }
                            return -1
                        }
                        function visit(index) {
                            const key = categoryRepeater.itemAt(index).modelData.key
                            const tags = wardrobeCategoryPopup.draft
                            if (checking === tags.includes(key)) return
                            wardrobeCategoryPopup.draft = checking ? [...tags, key] : tags.filter(tag => tag !== key)
                        }
                        onPressed: function(mouse) {
                            lastRow = rowAt(mouse.y)
                            if (lastRow < 0) return
                            checking = !wardrobeCategoryPopup.draft.includes(categoryRepeater.itemAt(lastRow).modelData.key)
                            visit(lastRow)
                        }
                        onPositionChanged: function(mouse) {
                            const row = rowAt(mouse.y)
                            if (!pressed || lastRow < 0 || row < 0 || row === lastRow) return
                            const step = row > lastRow ? 1 : -1
                            for (let i = lastRow + step; i !== row + step; i += step) visit(i)
                            lastRow = row
                        }
                        onReleased: {
                            if (lastRow >= 0 && studio.selectedSkinKey === wardrobeCategoryPopup.skinKey)
                                studio.setTags(wardrobeCategoryPopup.draft)
                            lastRow = -1
                        }
                        onCanceled: {
                            lastRow = -1
                            wardrobeCategoryPopup.draft = Array.from(studio.selectedTags)
                        }
                    }
                }
            }
        }
    }
    component LabelText: Text { color: window.ink; font.pixelSize: window.compactControls ? 12 : 14 }
    component Caption: Text { color: window.muted; font.pixelSize: window.compactControls ? 11 : 12; font.weight: Font.DemiBold }
    component SoftPopupSurface: Rectangle {
        color: "#fffafd"
        border.color: "#e4d6ef"
        radius: 13
    }
    component SoftDialog: Dialog {
        background: SoftPopupSurface { radius: 16 }
    }
    component SoftTip: ToolTip {
        id: tip
        objectName: "studioHelpTip"
        delay: 450
        timeout: 5000
        margins: 10
        padding: 8
        horizontalPadding: 12
        width: Math.min(310, window.width - 20, measure.advanceWidth + leftPadding + rightPadding)
        x: parent ? (parent.width - width) / 2 : 0
        y: parent && parent.mapToItem(window.contentItem, 0, 0).y < height + 16 ? parent.height + 6 : -height - 6
        font.pixelSize: 13
        TextMetrics { id: measure; text: tip.text; font: tip.font }
        contentItem: Text {
            text: tip.text
            textFormat: Text.PlainText
            font: tip.font
            color: window.ink
            wrapMode: Text.Wrap
            lineHeight: 1.15
        }
        background: SoftPopupSurface { color: "#faf3ff"; radius: 11 }
    }
    component SoftCombo: ComboBox {
        id: combo
        font.pixelSize: window.compactControls ? 12 : 14
        implicitWidth: 140
        implicitHeight: window.compactControls ? 28 : 38
        padding: window.compactControls ? 4 : 8
        leftPadding: 11
        rightPadding: 27
        hoverEnabled: true
        background: Rectangle {
            radius: 11
            color: combo.down ? "#ece1f7" : combo.hovered ? "#f4ecfb" : "#f7f1fc"
            border.color: combo.visualFocus ? window.accent : "#e9def2"
            border.width: combo.visualFocus ? 2 : 1
        }
        contentItem: Text {
            text: combo.displayText
            textFormat: Text.PlainText
            color: combo.enabled ? window.ink : window.muted
            font: combo.font
            elide: Text.ElideRight
            verticalAlignment: Text.AlignVCenter
        }
        indicator: Text {
            text: combo.popup.visible ? "▴" : "▾"
            color: combo.enabled ? window.accent : window.muted
            font.pixelSize: 15
            x: combo.width - width - 10
            y: (combo.height - height) / 2
        }
        property var optionSwatches: []
        delegate: ItemDelegate {
            id: choice
            required property int index
            objectName: "studioDropdownChoice" + index
            width: ListView.view.width
            height: 34
            text: combo.textAt(index)
            highlighted: combo.highlightedIndex === index
            hoverEnabled: true
            horizontalPadding: 8
            readonly property var swatches: combo.optionSwatches[index] || []
            contentItem: RowLayout {
                spacing: 6
                Text {
                    Layout.fillWidth: true
                    text: choice.text
                    textFormat: Text.PlainText
                    font.family: combo.font.family
                    font.pixelSize: combo.font.pixelSize
                    font.weight: choice.index === combo.currentIndex ? Font.DemiBold : Font.Normal
                    color: choice.index === combo.currentIndex ? window.accent : window.ink
                    elide: Text.ElideRight
                    verticalAlignment: Text.AlignVCenter
                }
                Row {
                    spacing: 3
                    visible: choice.swatches.length > 0
                    Repeater {
                        model: choice.swatches
                        Rectangle {
                            required property var modelData
                            width: 15; height: 15; radius: 4
                            color: modelData.hex || "#fff"
                            border.color: "#d8cce1"
                            Text {
                                anchors.centerIn: parent
                                visible: !modelData.hex
                                text: "–"; color: window.muted; font.pixelSize: 10
                            }
                            HoverHandler { id: swatchHover }
                            ToolTip.visible: swatchHover.hovered
                            ToolTip.delay: 450
                            ToolTip.text: modelData.label + (modelData.hex ? " " + modelData.hex : " stays as is")
                        }
                    }
                }
            }
            background: Rectangle {
                radius: 8
                color: choice.down ? "#e6d8f4" : choice.highlighted || choice.hovered ? "#eee4f8"
                       : choice.index === combo.currentIndex ? "#f6effb" : "transparent"
            }
        }
        popup: Popup {
            objectName: "studioDropdownList"
            y: combo.height + 4
            width: combo.width
            height: Math.min(contentItem.implicitHeight + topPadding + bottomPadding, 248, window.height - 20)
            margins: 10
            padding: 5
            contentItem: ListView {
                clip: true
                implicitHeight: contentHeight
                model: combo.delegateModel
                currentIndex: combo.highlightedIndex
                ScrollIndicator.vertical: ScrollIndicator {}
            }
            background: SoftPopupSurface {}
        }
    }
    component Pill: Button {
        id: pill
        property bool active: false
        padding: window.compactControls ? 5 : 10
        horizontalPadding: window.compactControls ? 10 : 14
        background: Rectangle {
            radius: 17
            color: pill.down ? "#ded0f2" : pill.active ? "#e9dff8" : pill.hovered ? "#f4eefb" : "transparent"
            Behavior on color { ColorAnimation { duration: 110 } }
        }
        contentItem: Text {
            text: pill.text; color: pill.active ? window.accent : window.ink
            font.pixelSize: window.compactControls ? 12 : 14; font.weight: pill.active ? Font.DemiBold : Font.Normal
            opacity: pill.enabled ? 1 : .4
            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
        }
    }
    component WardrobeHistoryButton: Pill {
        id: historyButton
        Layout.preferredWidth: 32
        Layout.preferredHeight: 32
        property bool back: false
        padding: 0
        background: Rectangle {
            radius: width / 2
            color: historyButton.down ? "#eac5cf" : historyButton.hovered ? "#f4dbe2" : "#faeaf0"
            border.color: historyButton.visualFocus ? "#782a46" : "#c38a9d"
        }
        contentItem: Item {
            Image {
                anchors.centerIn: parent
                width: 22; height: 22
                source: "icons/wardrobe-arrow.svg"
                rotation: historyButton.back ? 180 : 0
                opacity: historyButton.enabled ? 1 : .52
            }
        }
    }
    component GameApprovalControls: GridLayout {
        id: approvalControls
        property string buttonName: "approveForGame"
        signal showStyled()
        columns: 2
        rowSpacing: 2; columnSpacing: 3
        visible: studio.hasSkins && studio.selectedStatus !== "remove" && studio.gameApproval !== "shadingBase"
        Pill {
            text: "Remove approval"
            visible: studio.gameApproval !== ""
            padding: 4; horizontalPadding: 8
            onClicked: studio.removeGameApproval()
            SoftTip { text: "Take this look out of game rotation"; visible: parent.hovered }
        }
        Pill {
            id: gameApprovalButton
            objectName: approvalControls.buttonName
            enabled: !studio.previewBusy && !studio.previewError && studio.gameApproval !== "approved"
            active: studio.gameApproval === "approved"
            padding: 6; horizontalPadding: 9
            text: active ? "✓ Approved for game"
                  : studio.gameApproval === "changes" ? "Update game look"
                  : studio.gameApproval === "review" ? "Review and approve" : "Approve for game"
            background: Rectangle {
                radius: 12
                color: gameApprovalButton.active ? "#dceedd"
                       : gameApprovalButton.down ? "#dfd0f2"
                       : gameApprovalButton.hovered ? "#ece1f8" : "#f4ebfb"
                border.color: gameApprovalButton.visualFocus ? window.ink : gameApprovalButton.active ? "#8fb89b" : "#a285c3"
            }
            contentItem: Text {
                text: gameApprovalButton.text
                color: gameApprovalButton.active ? "#315e46" : "#543482"
                opacity: gameApprovalButton.active || gameApprovalButton.enabled ? 1 : .5
                font.pixelSize: 14; font.weight: Font.DemiBold
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
            }
            onClicked: { approvalControls.showStyled(); studio.approveForGame() }
            SoftTip {
                text: studio.gameApproval === "changes"
                      ? "Unapproved changes · the last approved look stays in rotation"
                      : "Save the finished Styled look for game rotation"
                visible: parent.hovered
            }
        }
    }
    component EditorClose: ToolButton {
        id: closeButton
        text: "×"
        Accessible.name: "Close editor"
        hoverEnabled: true
        implicitWidth: 32
        implicitHeight: 32
        padding: 0
        onClicked: studio.closeEditor()
        background: Rectangle {
            radius: width / 2
            color: closeButton.down ? "#ded0f2" : closeButton.hovered ? "#e6d8f4" : "#eee5f8"
            border.width: closeButton.visualFocus ? 2 : 1
            border.color: closeButton.visualFocus ? window.accent : "#dacbec"
        }
        contentItem: Text {
            text: closeButton.text
            color: window.accent
            font.pixelSize: 20
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
        SoftTip { text: "Close editor"; visible: closeButton.hovered }
    }
    component CompareDivider: MouseArea {
        property real fraction: .5
        signal moved(real position)
        readonly property bool compactGrip: window.height < 760 || height < 300
        property int gripWidth: compactGrip ? 14 : 20
        property int gripHeight: compactGrip ? 24 : 34
        x: parent.width * fraction - width / 2
        width: Math.max(24, gripWidth + 4); height: parent.height
        cursorShape: Qt.SplitHCursor
        onPositionChanged: function(mouse) {
            if (pressed) moved(Math.max(0, Math.min(1, mapToItem(parent, mouse.x, mouse.y).x / parent.width)))
        }
        Rectangle { anchors.horizontalCenter: parent.horizontalCenter; width: 2; height: parent.height; color: window.accent; opacity: .6 }
        Rectangle {
            anchors.centerIn: parent
            width: parent.gripWidth; height: parent.gripHeight
            radius: width / 2; color: "#ffffff"; border.color: window.accent
            Text { anchors.centerIn: parent; text: "↔"; color: window.accent; font.pixelSize: parent.width < 20 ? 10 : 14 }
        }
    }
    component ArmModelPicker: SoftCombo {
        Accessible.name: "Arm model"
        readonly property var options: [{label: "Auto", key: "auto"}, {label: "Slim", key: "slim"},
                                        {label: "Regular", key: "classic"}]
        textRole: "label"
        valueRole: "key"
        model: options
        currentIndex: options.findIndex(option => option.key === studio.selectedArmModel)
        displayText: "Arms: " + currentText
        onActivated: studio.setArmModel(currentValue)
        SoftTip { text: "Arm width for this skin · Slim is 3 pixels, Regular is 4"; visible: parent.hovered }
    }
    component BodyShadingPicker: SoftCombo {
        Accessible.name: "Skin shading"
        readonly property var bases: studio.shadingBases.filter(item => item.key !== studio.selectedSkinKey)
        readonly property var keys: ["", ...bases.map(item => item.key)]
        enabled: studio.hasSkins
        model: ["Original shading", ...bases.map(item => item.name)]
        currentIndex: Math.max(0, keys.indexOf(studio.styleOptions.shadingBase))
        onActivated: studio.useShadingBase(keys[currentIndex])
        SoftTip {
            text: "Make another skin available as a shading base in the wardrobe to use it here."
            visible: !parent.bases.length && parent.hovered
        }
    }
    component ColorSlider: Slider {
        id: control
        property color startColor: "#ffffff"
        property color middleColor: "#9a73bd"
        property color endColor: "#000000"
        property bool rainbow: false
        function mix(a, b, amount) {
            return Qt.rgba(a.r + (b.r - a.r) * amount, a.g + (b.g - a.g) * amount, a.b + (b.b - a.b) * amount, 1)
        }
        implicitHeight: 28
        background: Rectangle {
            x: control.leftPadding; y: control.topPadding + control.availableHeight / 2 - height / 2
            width: control.availableWidth; height: 10; radius: 5
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0; color: control.rainbow ? "#ed626b" : control.startColor }
                GradientStop { position: .17; color: control.rainbow ? "#f1d252" : control.mix(control.startColor, control.middleColor, .34) }
                GradientStop { position: .33; color: control.rainbow ? "#66c779" : control.mix(control.startColor, control.middleColor, .66) }
                GradientStop { position: .5; color: control.rainbow ? "#60c7cd" : control.middleColor }
                GradientStop { position: .67; color: control.rainbow ? "#6c8ce0" : control.mix(control.middleColor, control.endColor, .34) }
                GradientStop { position: .83; color: control.rainbow ? "#c875d1" : control.mix(control.middleColor, control.endColor, .66) }
                GradientStop { position: 1; color: control.rainbow ? "#ed626b" : control.endColor }
            }
        }
        handle: Rectangle {
            x: control.leftPadding + control.visualPosition * (control.availableWidth - width)
            y: control.topPadding + control.availableHeight / 2 - height / 2
            width: 18; height: 18; radius: 9
            color: "#ffffff"; border.color: window.accent; border.width: 2
        }
        onPressedChanged: { if (pressed) studio.beginStyleEdit(); else studio.endStyleEdit() }
    }
    component Toggle: CheckBox {
        id: control
        implicitHeight: window.compactControls ? 23 : 30
        spacing: window.compactControls ? 6 : 9
        indicator: Rectangle {
            x: control.leftPadding; y: control.topPadding + control.availableHeight / 2 - height / 2
            width: window.compactControls ? 16 : 20; height: width; radius: 5
            color: control.checked ? window.accent : "#ffffff"
            border.color: control.checked ? window.accent : "#d8cce1"
            opacity: control.enabled ? 1 : .45
            Rectangle { visible: control.checked; x: parent.width * .2; y: parent.height * .5; width: parent.width * .3; height: 2; rotation: 45; color: "white" }
            Rectangle { visible: control.checked; x: parent.width * .4; y: parent.height * .4; width: parent.width * .45; height: 2; rotation: -48; color: "white" }
        }
        contentItem: Text {
            text: control.text; color: window.ink; font.pixelSize: window.compactControls ? 12 : 14
            leftPadding: control.indicator.width + control.spacing
            verticalAlignment: Text.AlignVCenter; opacity: control.enabled ? 1 : .45
        }
    }
    component RecentSwatches: Row {
        required property string colorKey
        spacing: 5
        Repeater {
            model: studio.recentColors
            Rectangle {
                required property string modelData
                width: window.compactControls ? 17 : 21; height: width; radius: 6
                color: modelData; border.color: "#24000000"
                SoftTip { text: modelData; visible: recentHover.hovered }
                HoverHandler { id: recentHover }
                TapHandler { onTapped: studio.setColor(colorKey, modelData) }
            }
        }
    }
    component SwatchField: RowLayout {
        id: swatch
        required property string colorKey
        required property string hex
        property bool readOnlyHex: false
        Rectangle {
            width: window.compactControls ? 25 : 34; height: width; radius: 10; color: swatch.hex || "transparent"
            border.color: "#18000000"
            TapHandler { onTapped: studio.chooseColor(swatch.colorKey) }
            HoverHandler { id: pickerHover }
            SoftTip { text: "Choose a color"; visible: pickerHover.hovered }
        }
        TextField {
            objectName: swatch.colorKey === "hairColor" ? "hairHex" : swatch.colorKey === "skinColor" ? "skinHex" : swatch.colorKey + "Hex"
            property bool edited: false
            property string draftSkin: ""
            Layout.fillWidth: true; Layout.minimumWidth: 72
            font.pixelSize: window.compactControls ? 12 : 14
            topPadding: window.compactControls ? 4 : 8
            bottomPadding: topPadding
            text: swatch.hex
            readOnly: swatch.readOnlyHex
            selectByMouse: true
            color: window.ink; selectionColor: window.accent; selectedTextColor: "white"
            onTextEdited: { edited = true; draftSkin = studio.styleSkinKey }
            onEditingFinished: {
                if (edited) {
                    edited = false
                    if (draftSkin === studio.styleSkinKey) studio.setColor(swatch.colorKey, text)
                    text = Qt.binding(function() { return swatch.hex })
                }
            }
            background: Rectangle { radius: 12; color: "#f7f3fb" }
        }
    }
    component HslSliders: ColumnLayout {
        id: hsl
        required property string colorKey
        readonly property var channels: colorKey === "hairColor"
            ? ({hue: studio.styleOptions.hairHue, saturation: studio.styleOptions.hairSaturation, lightness: studio.styleOptions.hairLightness})
            : (studio.colorChannels[colorKey] || ({hue: 0, saturation: 0, lightness: 0}))
        spacing: 2
        Repeater {
            model: ["Hue", "Saturation", "Lightness"]
            ColumnLayout {
                required property int index
                required property string modelData
                readonly property string channel: modelData.toLowerCase()
                Layout.fillWidth: true
                spacing: 0
                Caption { text: modelData }
                ColorSlider {
                    objectName: hsl.colorKey === "hairColor" && index === 0 ? "hairHue" : ""
                    Layout.fillWidth: true; from: 0; to: index === 0 ? 360 : 100
                    value: hsl.channels[channel]
                    rainbow: index === 0
                    startColor: index === 1 ? "#bbbbbb" : "#111111"
                    middleColor: Qt.hsla(hsl.channels.hue / 360, index === 1 ? .5 : hsl.channels.saturation / 100, .5, 1)
                    endColor: index === 1 ? Qt.hsla(hsl.channels.hue / 360, 1, .5, 1) : "white"
                    onMoved: studio.setColorChannel(hsl.colorKey, channel, value)
                }
            }
        }
    }
    component MaterialPane: ColumnLayout {
        id: tint
        required property string material
        property bool inlineSampling: false
        property string samplingKey: ""
        signal requestSample(string key)
        readonly property string colorKey: material + "Color"
        readonly property string enabledKey: material + "Enabled"
        readonly property bool skinTone: material === "skin"
        readonly property string target: ({"hair":"hair color", "skin":"skin tone", "outfit":"outfit color", "accessory":"accessory color"})[material] || ""
        readonly property string applyLabel: ({"hair":"Recolor hair", "skin":"Apply skin tone", "outfit":"Recolor outfit", "accessory":"Recolor accessories"})[material] || ""
        spacing: window.compactControls ? 2 : 5

        Caption { visible: tint.skinTone; text: "Skin shading" }
        BodyShadingPicker {
            objectName: "inspectorBodyShadingBase"
            visible: tint.skinTone
            Layout.fillWidth: true
        }
        Toggle {
            objectName: tint.material + "RecolorToggle"
            text: tint.applyLabel
            checked: studio.styleOptions[tint.enabledKey] === true
            enabled: studio.hasSkins
            onToggled: studio.setStyleToggle(tint.enabledKey, checked)
        }
        Caption {
            visible: studio.hasSkins && studio.materialCounts[tint.material] === 0
                     && (tint.material === "outfit" || tint.material === "accessory")
            text: "No matching pixels · mark areas to recolor"
            Layout.fillWidth: true; wrapMode: Text.Wrap
        }
        GridLayout {
            Layout.fillWidth: true
            columns: window.compactControls ? 2 : 1
            rowSpacing: 5
            columnSpacing: 2
            SwatchField {
                Layout.fillWidth: true
                colorKey: tint.colorKey; hex: studio.styleOptions[colorKey] || ""
            }
            RowLayout {
                Layout.fillWidth: !window.compactControls
                spacing: 2
                Pill {
                    id: pickButton
                    objectName: "pickMaterialColor"
                    text: "Pick " + tint.target + "…"
                    active: tint.inlineSampling ? tint.samplingKey === tint.colorKey : true
                    horizontalPadding: 7; padding: window.compactControls ? 3 : 7
                    enabled: studio.hasSkins
                    onClicked: {
                        if (tint.inlineSampling) tint.requestSample(tint.colorKey)
                        else studio.openColorSampler(tint.colorKey)
                    }
                    contentItem: Row {
                        spacing: 5
                        Image { source: "icons/eyedropper.svg"; width: 16; height: 16; anchors.verticalCenter: parent.verticalCenter }
                        Text { text: pickButton.text; color: window.accent; font.pixelSize: window.compactControls ? 12 : 14; font.weight: Font.DemiBold; elide: Text.ElideRight; width: Math.max(0, parent.width - 21) }
                    }
                    SoftTip { text: "Set " + tint.target + " from a pixel on this skin"; visible: parent.hovered }
                }
                Pill {
                    id: wheelButton
                    objectName: "materialColorWheel"
                    text: "Choose " + tint.target
                    enabled: studio.hasSkins
                    padding: window.compactControls ? 3 : 6; horizontalPadding: 7
                    onClicked: studio.chooseColor(tint.colorKey)
                    contentItem: Item {
                        implicitWidth: window.compactControls ? 18 : 23; implicitHeight: implicitWidth
                        Image { anchors.fill: parent; source: "icons/color-wheel.svg" }
                    }
                    SoftTip { text: wheelButton.text; visible: wheelButton.hovered }
                }
            }
        }
        SoftCombo {
            id: savedSwatchButton
            objectName: "savedSwatchButton"
            Layout.fillWidth: true
            readonly property var palettes: studio.savedPalettes.filter(item => !!item.colors[tint.colorKey])
            visible: palettes.length > 0
            model: ["Apply " + tint.material + " swatch…", ...palettes.map(item => item.name)]
            onActivated: function(index) {
                const name = index > 0 ? textAt(index) : ""
                currentIndex = 0
                if (name) studio.applyPalette(name, tint.colorKey)
            }
            contentItem: Row {
                spacing: 5
                Image { source: "icons/swatch-" + tint.material + ".svg"; width: 16; height: 16; anchors.verticalCenter: parent.verticalCenter }
                LabelText { text: savedSwatchButton.displayText; anchors.verticalCenter: parent.verticalCenter }
            }
            Accessible.description: "Apply just the color for " + tint.target
        }
        Caption { text: "Recent colors"; visible: studio.hasSkins && studio.recentColors.length > 0 }
        RecentSwatches {
            colorKey: tint.colorKey
            visible: studio.hasSkins && studio.recentColors.length > 0
        }
    }
    Component {
        id: eyesInspector
        ColumnLayout {
            spacing: 5
            Toggle { text: "Use styled eyes"; checked: studio.styleOptions.eyesEnabled; enabled: studio.hasEyeReference; onToggled: studio.setStyleToggle("eyesEnabled", checked) }
            Caption { text: "Eye source: " + studio.eyeReferenceName; Layout.fillWidth: true; elide: Text.ElideRight }
            SoftCombo {
                Layout.fillWidth: true
                model: ["Change eye source…", "Selected skin’s eyes", "Soft lashes preset",
                        ...(studio.hasLegacyEyes ? ["Legacy saved eyes"] : [])]
                onActivated: {
                    if (currentIndex > 0) studio.setEyeSource(["selected", "preset", "legacy"][currentIndex - 1])
                    currentIndex = 0
                }
                SoftTip { text: "Choosing eyes does not change hair or skin tone"; visible: parent.hovered }
            }
            SoftCombo {
                id: favoriteEyesPicker
                Layout.fillWidth: true
                model: ["Favorite Eyes…", ...studio.eyeDesignNames]
            }
            RowLayout {
                visible: favoriteEyesPicker.currentIndex > 0
                Pill {
                    text: "Apply"; padding: 5; horizontalPadding: 8
                    onClicked: studio.loadEyeDesign(favoriteEyesPicker.currentText)
                }
                Pill {
                    text: "Edit favorite"; padding: 5; horizontalPadding: 8
                    onClicked: studio.editFavoriteEye(favoriteEyesPicker.currentText)
                }
            }
            Pill {
                text: "Original eyes"
                visible: studio.styleOptions.eyesEnabled
                padding: 5
                onClicked: studio.setStyleToggle("eyesEnabled", false)
            }
            RowLayout {
                spacing: 3
                Pill { objectName: "designEyes"; text: "Design Eyes"; active: true; horizontalPadding: 8; padding: 7; enabled: studio.hasSkins; onClicked: studio.openEyes() }
                Pill { text: "Placement " + (window.eyePlacementOpen ? "▾" : "▸"); horizontalPadding: 6; padding: 7; onClicked: window.eyePlacementOpen = !window.eyePlacementOpen }
            }
            Row {
                visible: window.eyePlacementOpen && studio.styleOptions.eyesEnabled
                spacing: 3
                Pill { text: "↑"; padding: 5; Accessible.name: "Move eyes up"; onClicked: studio.nudgeEyes(-1) }
                Pill { text: "↓"; padding: 5; Accessible.name: "Move eyes down"; onClicked: studio.nudgeEyes(1) }
                Pill { text: "Reset"; padding: 5; onClicked: studio.nudgeEyes(-studio.styleOptions.eyeOffset) }
            }
            Toggle { visible: window.eyePlacementOpen; text: "Show over bangs"; checked: studio.styleOptions.eyesOverBangs; enabled: studio.hasEyeReference; onToggled: studio.setStyleToggle("eyesOverBangs", checked) }
            Toggle { visible: window.eyePlacementOpen; text: "Keep 3D lashes"; checked: studio.styleOptions.keep3DLashes; enabled: studio.hasEyeReference; onToggled: studio.setStyleToggle("keep3DLashes", checked) }
        }
    }
    component PixelNeighbor: Item {
        id: side
        required property int direction
        property var neighbor
        readonly property string label: direction < 0 ? "Previous skin" : "Next skin"
        signal navigate()
        Pill {
            objectName: side.direction < 0 ? "previousPixelSkin" : "nextPixelSkin"
            visible: !!side.neighbor
            width: side.width; height: Math.min(side.height, 142)
            anchors.verticalCenter: parent.verticalCenter
            text: side.label
            verticalPadding: 6; horizontalPadding: 4
            onClicked: side.navigate()
            contentItem: Item {
                opacity: parent.hovered || parent.visualFocus ? 1 : .52
                Behavior on opacity { NumberAnimation { duration: 110 } }
                Row {
                    anchors.centerIn: parent
                    spacing: 3
                    layoutDirection: side.direction < 0 ? Qt.LeftToRight : Qt.RightToLeft
                    Text {
                        width: 18
                        text: side.direction < 0 ? "‹" : "›"
                        color: window.accent; font.pixelSize: 38
                        horizontalAlignment: Text.AlignHCenter
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Image {
                        width: 28
                        height: Math.min(114, side.height - 12)
                        anchors.verticalCenter: parent.verticalCenter
                        source: side.neighbor ? side.neighbor.thumbnail : ""
                        fillMode: Image.PreserveAspectFit
                        smooth: false
                    }
                }
            }
            SoftTip { text: side.neighbor ? side.label + " · " + side.neighbor.name : ""; visible: parent.hovered }
        }
    }
    Component {
        id: pixelWorkspace
        ColumnLayout {
            id: editor
            readonly property bool modalOpen: resetCorrections.visible || assignAll.visible || overwritePaintDialog.visible || skinNameDialog.visible || paletteNameDialog.visible
            property string material: window.activeMaterial
            property bool markAreas: false
            property bool styleVisibilityOpen: false
            readonly property bool visibilityOpen: studio.texturePainting || markAreas || styleVisibilityOpen
            property string styleSampleKey: ""
            readonly property bool marking: !studio.texturePainting && markAreas && !styleSampleKey
            readonly property bool showAtlas: !use3D && (showTexture || studio.texturePainting || markAreas || studio.samplingColor || !!styleSampleKey)
            property string tool: "paint"
            property bool altHeld: false
            property bool eraseHeld: false
            property bool addPixels: false
            property bool fillEnabled: false
            property bool wrapFill: false
            readonly property bool fillActive: studio.texturePainting && fillEnabled
                && (effectiveTool === "paint" || effectiveTool === "erase")
            readonly property string effectiveTool: studio.texturePainting && altHeld ? "sample" : studio.texturePainting && eraseHeld ? "erase" : tool
            readonly property string paintOperation: effectiveTool === "erase" ? "erase" : addPixels ? "add" : "recolor"
            Keys.onPressed: function(event) {
                if (studio.texturePainting && event.key === Qt.Key_Alt) {
                    altHeld = true
                    event.accepted = true
                } else if (studio.texturePainting && event.key === Qt.Key_E && event.modifiers === Qt.NoModifier) {
                    eraseHeld = true
                    event.accepted = true
                }
            }
            Keys.onReleased: function(event) {
                if (event.key === Qt.Key_Alt && altHeld && !event.isAutoRepeat) {
                    altHeld = false
                    event.accepted = true
                } else if (event.key === Qt.Key_E && eraseHeld && !event.isAutoRepeat) {
                    eraseHeld = false
                    event.accepted = true
                }
            }
            Connections {
                target: window
                function onActiveChanged() { if (!window.active) { editor.altHeld = false; editor.eraseHeld = false } }
            }
            property bool baseVisible: true
            property bool outerVisible: true
            readonly property string layerMode: baseVisible ? (outerVisible ? "visible" : "base")
                                                            : (outerVisible ? "outer" : "none")
            property bool showTexture: false
            property bool viewportFailed: false
            property bool compare: true
            property bool paintCompare: false
            property real comparePosition: window.comparePosition
            property bool showGuides: true
            property string paintLayer: "base"
            property var copyParts: []
            property bool selectingCopyParts: false
            property string copyStatus: ""
            property var bodyParts: ["Head", "Torso", "Right arm", "Left arm", "Right leg", "Left leg"]
            property var hiddenParts: []
            property string matchNotice: ""
            property bool showRecentPaintColors: false
            readonly property bool use3D: studio.viewportAvailable && !studio.samplingColor && !showTexture && !viewportFailed
            property var materialNames: ["Hair", "Skin", "Eyes", "Outfit", "Accessories", "Ignore"]
            property var materialKeys: ["hair", "skin", "eyes", "outfit", "accessory", "ignore"]
            property var materialColors: ["#da5daa", "#f7b580", "#5be2d3", "#59a1eb", "#f6cc52", "#505050"]
            readonly property string skinKey: studio.styleSkinKey
            onSkinKeyChanged: { if (pixels) pixels.clearSelection(); matchNotice = ""; styleSampleKey = ""; copyParts = []; selectingCopyParts = false; copyStatus = "" }
            function queueHistory(undo) { return use3D && fixViewport.queueAction(undo ? "undo" : "redo", 0) }
            function navigate(step) {
                window.rememberSkinSelection(studio.selectedIndex + step)
                if (!use3D || !fixViewport.queueAction("navigate", step)) studio.navigatePixels(step)
            }
            function setPaintMode(painting) {
                if (studio.texturePainting === painting) return
                editor.tool = "paint"
                editor.styleSampleKey = ""
                editor.matchNotice = ""
                editor.altHeld = false
                editor.eraseHeld = false
                if (painting) editor.paintCompare = false
                studio.setTexturePainting(painting)
            }
            function finishMatch(count) {
                if (count < 0) return
                matchNotice = "Marked " + count + (count === 1 ? " matching pixel as " : " matching pixels as ")
                              + materialNames[materialKeys.indexOf(material)] + "."
                matchNoticeTimer.restart()
            }
            function resetAllFixes() { resetCorrections.all = true; resetCorrections.open() }
            Timer { id: matchNoticeTimer; interval: 4500; onTriggered: editor.matchNotice = "" }
            spacing: 3
            RowLayout {
                id: editorHeader
                Layout.minimumHeight: window.compactControls ? 32 : 44
                z: 2
                Layout.fillWidth: true
                Layout.rightMargin: 28
                LabelText {
                    objectName: "pixelWorkspaceTitle"
                    visible: studio.samplingColor
                    text: "Pick " + studio.samplingTarget
                    font.bold: true
                }
                Rectangle {
                    id: editorModeSwitch
                    visible: !studio.samplingColor
                    implicitWidth: editorModes.implicitWidth + 6
                    implicitHeight: editorModes.implicitHeight + 4
                    radius: height / 2; color: "#f5f1f7"; border.color: "#e5dbec"
                    Row {
                        id: editorModes
                        anchors.centerIn: parent
                            Pill {
                                objectName: "colorAreasMode"
                                text: "Style"
                                active: !studio.texturePainting
                                background: Rectangle { radius: height / 2; color: parent.active ? "#fff" : "transparent" }
                                onClicked: editor.setPaintMode(false)
                            }
                            Pill {
                                objectName: "paintSkinMode"
                                text: "Paint Skin"
                                active: studio.texturePainting
                                background: Rectangle { radius: height / 2; color: parent.active ? "#fff" : "transparent" }
                                onClicked: editor.setPaintMode(true)
                            }
                    }
                }
                RowLayout {
                    id: skinIdentity
                    spacing: 5
                    Caption {
                        visible: studio.hasSkins && !studio.samplingColor
                        text: studio.selectedName
                        Layout.minimumWidth: 0
                        Layout.maximumWidth: window.width < 1150 ? 105 : 170
                        elide: Text.ElideRight
                        TapHandler { enabled: studio.hasSkins; onTapped: skinNameDialog.start("rename") }
                        HoverHandler { id: skinNameHover; cursorShape: Qt.PointingHandCursor }
                        SoftTip { text: studio.selectedName + " · Click to rename"; visible: skinNameHover.hovered }
                    }
                    Pill {
                        id: skinActionsButton
                        objectName: "skinActionsButton"
                        visible: studio.hasSkins && !studio.samplingColor
                        text: "⋯"
                        Layout.preferredWidth: 30; Layout.preferredHeight: 30
                        padding: 0
                        Accessible.name: "Skin actions"
                        background: Rectangle {
                            radius: width / 2
                            color: skinActionsButton.down ? "#c8d9f4" : skinActionsButton.hovered ? "#d6e4fa" : "#e5eefc"
                            border.color: skinActionsButton.visualFocus ? window.accent : "#c5d6f0"
                        }
                        contentItem: Item {
                            Row {
                                anchors.centerIn: parent
                                spacing: 3
                                Repeater {
                                    model: 3
                                    Rectangle { width: 3; height: 3; radius: 1.5; color: "#49648d" }
                                }
                            }
                        }
                        onClicked: skinActions.open()
                        Popup {
                            id: skinActions
                            objectName: "skinActionsMenu"
                            parent: skinActionsButton
                            popupType: Popup.Item
                            x: skinActionsButton.width - width
                            y: skinActionsButton.height
                            margins: 8
                            width: 270
                            padding: 5
                            focus: true
                            background: SoftPopupSurface {}
                            contentItem: Column {
                                spacing: 2
                                Pill {
                                    objectName: "renameSkinAction"
                                    width: parent.width
                                    text: "Rename…"
                                    onClicked: { skinActions.close(); skinNameDialog.start("rename") }
                                }
                                Pill {
                                    width: parent.width
                                    objectName: "duplicateLook"
                                    text: "Duplicate look"
                                    enabled: !studio.texturePainting
                                    onClicked: { skinActions.close(); studio.duplicateLook() }
                                }
                                Pill {
                                    width: parent.width
                                    objectName: "saveStyledAsNewSkin"
                                    text: "Save styled as new skin…"
                                    enabled: !studio.texturePainting && !studio.previewBusy && !studio.previewError
                                    onClicked: { skinActions.close(); skinNameDialog.start("styled") }
                                }
                                Pill {
                                    width: parent.width
                                    objectName: "markShadingBase"
                                    text: studio.shadingBases.some(item => item.key === studio.selectedSkinKey)
                                          ? "Remove as shading base" : "Make shading base"
                                    onClicked: { skinActions.close(); studio.toggleShadingBase() }
                                }
                                Rectangle { width: parent.width; height: 1; color: "#ded4e7"; visible: editor.use3D && editor.marking }
                                Pill {
                                    width: parent.width
                                    text: "Record area review from this angle"
                                    visible: editor.use3D && editor.marking
                                    enabled: fixViewport.ready
                                    onClicked: { skinActions.close(); fixViewport.queueAction("approve", 0) }
                                }
                                Pill {
                                    width: parent.width
                                    text: "Record area review from all angles"
                                    visible: editor.use3D && editor.marking
                                    enabled: fixViewport.ready
                                    onClicked: { skinActions.close(); fixViewport.queueAction("approveAll", 0) }
                                }
                            }
                        }
                    }
                }
                GridLayout {
                    id: topEditorTools
                    columns: studio.texturePainting ? 1 : 8
                    parent: studio.texturePainting ? paintToolRail : editorHeader
                    Layout.row: 0
                    Layout.column: 0
                    Layout.alignment: Qt.AlignTop | Qt.AlignLeft
                    visible: !studio.samplingColor
                    Pill {
                        id: matchButton
                        visible: editor.marking
                        objectName: "matchPixelColor"
                        text: "Match color"
                        checkable: true
                        checked: editor.tool === "match"
                        active: checked
                        enabled: !editor.use3D || fixViewport.ready
                        horizontalPadding: 9; padding: 7
                        onClicked: {
                            studio.endPixelStroke()
                            editor.matchNotice = ""
                            editor.tool = checked ? "match" : "paint"
                        }
                        background: Rectangle {
                            radius: height / 2
                            color: matchButton.checked ? "#ded0f4"
                                 : matchButton.hovered ? "#eee1f8" : "#f7eefc"
                            border.color: matchButton.checked || matchButton.visualFocus ? window.accent : "#dfcbed"
                            border.width: matchButton.visualFocus ? 2 : 1
                        }
                        contentItem: Row {
                            spacing: 5
                            Image {
                                objectName: "matchWandIcon"
                                source: "icons/magic-wand.svg"
                                width: 17; height: 17
                                anchors.verticalCenter: parent.verticalCenter
                            }
                            Text {
                                text: matchButton.text
                                color: "#614395"
                                font.pixelSize: 13; font.weight: Font.DemiBold
                                anchors.verticalCenter: parent.verticalCenter
                            }
                            opacity: matchButton.enabled ? 1 : .45
                        }
                        SoftTip {
                            text: "Pick exact color matches. Click again to return to the brush."
                            visible: matchButton.hovered
                        }
                    }
                    Pill {
                        objectName: "texturePaintColor"
                        visible: studio.texturePainting
                        text: studio.textureColor
                        background: Rectangle {
                            radius: 14; color: parent.hovered ? "#f6effa" : "#fff"
                            border.color: parent.visualFocus ? window.accent : "#ded4e7"
                        }
                        onClicked: studio.chooseTextureColor()
                        contentItem: Row {
                            spacing: 7
                            Rectangle { width: 18; height: 18; radius: 5; color: studio.textureColor }
                            LabelText { text: studio.textureColor }
                        }
                    }
                    Pill {
                        objectName: "textureEyedropper"
                        visible: studio.texturePainting
                        text: "Eyedropper"; active: editor.effectiveTool === "sample"
                        background: Rectangle {
                            radius: 14; color: parent.active ? "#dfd0ed" : parent.hovered ? "#f6effa" : "#fff"
                            border.color: parent.active || parent.visualFocus ? window.accent : "#ded4e7"
                        }
                        contentItem: Row {
                            spacing: 5
                            Image { source: "icons/eyedropper.svg"; width: 16; height: 16; anchors.verticalCenter: parent.verticalCenter }
                            LabelText { text: "Eyedropper"; anchors.verticalCenter: parent.verticalCenter }
                        }
                        onClicked: editor.tool = editor.tool === "sample" ? "paint" : "sample"
                        SoftTip { text: "Hold Alt to sample temporarily"; visible: parent.hovered }
                    }
                    Pill {
                        objectName: "textureFill"
                        visible: studio.texturePainting
                        text: "Fill"; active: editor.fillActive
                        horizontalPadding: 9
                        background: Rectangle {
                            radius: 14; color: parent.active ? "#dfd0ed" : parent.hovered ? "#f6effa" : "#fff"
                            border.color: parent.active || parent.visualFocus ? window.accent : "#ded4e7"
                        }
                        onClicked: {
                            editor.fillEnabled = !editor.fillEnabled
                            if (editor.fillEnabled && editor.tool !== "erase") editor.tool = "paint"
                        }
                        contentItem: Row {
                            spacing: 5
                            Image { source: "icons/paint-bucket.svg"; width: 16; height: 16; anchors.verticalCenter: parent.verticalCenter }
                            LabelText { text: "Fill"; anchors.verticalCenter: parent.verticalCenter }
                        }
                        SoftTip { text: "Fill connected matching pixels"; visible: parent.hovered }
                    }
                    Pill {
                        visible: studio.texturePainting && editor.fillEnabled
                        text: "Wrap"; checkable: true; checked: editor.wrapFill; active: checked
                        horizontalPadding: 9
                        background: Rectangle {
                            radius: 14; color: parent.active ? "#dfd0ed" : parent.hovered ? "#f6effa" : "#fff"
                            border.color: parent.active || parent.visualFocus ? window.accent : "#ded4e7"
                        }
                        onToggled: editor.wrapFill = checked
                        SoftTip { text: "Fill around edges of the same body part"; visible: parent.hovered }
                    }
                    Pill {
                        objectName: "mirrorPixels"
                        visible: studio.texturePainting || editor.marking
                        text: "Mirror"; checkable: true; active: checked
                        background: Rectangle { radius: 14; color: parent.checked ? "#dfd0ed" : "#fff"; border.color: parent.checked ? window.accent : "#ded4e7" }
                        contentItem: Row {
                            spacing: 5
                            Image { source: "icons/mirror.svg"; width: 16; height: 16 }
                            Text { text: parent.parent.text; color: window.ink }
                        }
                        onToggled: studio.setMirrorPixels(checked)
                    }
                }
                Item { Layout.fillWidth: true }
                Item {
                    id: editorZoomSlot
                    Layout.preferredWidth: editorZoomGroup.implicitWidth
                    Layout.preferredHeight: editorZoomGroup.implicitHeight
                }
                Pill {
                    visible: studio.samplingTarget === "hair color" || studio.samplingTarget === "skin tone"
                    text: "Use detected " + studio.samplingTarget
                    onClicked: {
                        const sampled = studio.samplingTarget === "hair color" ? studio.sampleHair() : studio.sampleSkinTone()
                        if (sampled) studio.closeEditor()
                    }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 8
                GridLayout {
                    id: paintToolRail
                    columns: 1
                    visible: studio.texturePainting && !studio.samplingColor
                    Layout.preferredWidth: stylePanel.Layout.preferredWidth
                    Layout.minimumWidth: Layout.preferredWidth
                    Layout.maximumWidth: Layout.preferredWidth
                    Layout.fillHeight: true
                    rowSpacing: 0
                    Item { Layout.fillHeight: true; Layout.row: 1; Layout.column: 0 }
                }
                ScrollView {
                    id: stylePanel
                    objectName: "stylePanel"
                    Layout.preferredWidth: window.width < 1150 ? 174 : 218
                    Layout.fillHeight: true
                    visible: !studio.samplingColor && !studio.texturePainting
                    clip: true
                    contentWidth: availableWidth
                    ColumnLayout {
                        width: stylePanel.availableWidth
                        spacing: window.compactControls ? 2 : 6
                        Pill {
                            objectName: "markStyleAreas"
                            text: "Mark areas"
                            Layout.fillWidth: true
                            active: editor.markAreas
                            onClicked: {
                                studio.endPixelStroke()
                                editor.tool = "paint"
                                editor.styleSampleKey = ""
                                editor.markAreas = !editor.markAreas
                            }
                            background: Rectangle {
                                radius: 12
                                color: parent.active ? "#e8dcf5" : parent.hovered ? "#f6f1fa" : "#fff"
                                border.color: parent.active ? "#a285c3" : "#ded4e7"
                            }
                        }
                        GridLayout {
                            columns: window.compactControls ? 3 : 2
                            rowSpacing: window.compactControls ? 3 : 5
                            columnSpacing: window.compactControls ? 3 : 5
                            Layout.fillWidth: true
                            Repeater {
                                model: editor.materialNames
                                delegate: Pill {
                                    required property string modelData
                                    required property int index
                                    visible: modelData !== "Ignore" || editor.markAreas
                                    text: modelData
                                    horizontalPadding: window.compactControls ? 3 : 6; padding: window.compactControls ? 3 : 6
                                    Layout.fillWidth: true
                                    active: editor.material === editor.materialKeys[index]
                                    background: Rectangle {
                                        radius: 10; color: parent.hovered ? "#f6f1fa" : "#fff"
                                        border.color: parent.active ? "#a285c3" : "#ded4e7"
                                    }
                                    onClicked: {
                                        editor.styleSampleKey = ""
                                        editor.material = editor.materialKeys[index]
                                        if (editor.material !== "ignore") window.activeMaterial = editor.material
                                    }
                                }
                            }
                        }
                        SoftCombo {
                            visible: studio.savedPalettes.length > 0
                            Layout.fillWidth: true
                            objectName: "wholePalettePicker"
                            model: ["Apply whole palette…", ...studio.savedPalettes.map(item => item.name)]
                            optionSwatches: [[], ...studio.savedPalettes.map(palette => [
                                {label: "Hair", hex: palette.colors.hairColor},
                                {label: "Skin", hex: palette.colors.skinColor},
                                {label: "Outfit", hex: palette.colors.outfitColor},
                                {label: "Accessories", hex: palette.colors.accessoryColor}
                            ])]
                            onActivated: function(index) {
                                const name = index > 0 ? textAt(index) : ""
                                currentIndex = 0
                                if (name) studio.applyPalette(name, "")
                            }
                        }
                        Pill {
                            text: "Save current colors…"; padding: 5; horizontalPadding: 8
                            onClicked: paletteNameDialog.open()
                        }
                        Loader {
                            Layout.fillWidth: true
                            sourceComponent: editor.material === "eyes" ? eyesInspector
                                           : editor.material === "ignore" ? null : inlineMaterialPane
                        }
                        Pill {
                            visible: editor.marking
                            text: "Set all to " + editor.materialNames[editor.materialKeys.indexOf(editor.material)] + "…"
                            Layout.fillWidth: true
                            horizontalPadding: 5; padding: 6
                            onClicked: assignAll.open()
                        }
                    }
                }
                Component {
                    id: inlineMaterialPane
                    MaterialPane {
                        material: editor.material
                        inlineSampling: true
                        samplingKey: editor.styleSampleKey
                        onRequestSample: function(key) {
                            studio.endPixelStroke()
                            editor.styleSampleKey = editor.styleSampleKey === key ? "" : key
                        }
                    }
                }
                ColumnLayout {
                    id: editorControlsColumn
                    Layout.fillWidth: true
                    spacing: 5
                    readonly property bool expandedPreview: editor.use3D && !editor.styleSampleKey && width >= 650
                    Item {
                        id: previewFrame
                        Layout.fillWidth: true; Layout.fillHeight: true
                        RowLayout {
                            anchors.fill: parent
                            anchors.topMargin: editorControlsColumn.expandedPreview ? -18 : 0
                            anchors.bottomMargin: editorControlsColumn.expandedPreview ? -styleFooter.height - 5 : 0
                            PixelNeighbor {
                                visible: !studio.samplingColor
                                Layout.preferredWidth: 60; Layout.fillHeight: true
                                direction: -1; neighbor: studio.pixelNeighbors.previous
                                onNavigate: editor.navigate(-1)
                            }
                            PixelCanvas {
                                id: pixels
                                rightDragPans: true
                                visible: editor.showAtlas
                                Layout.fillWidth: true; Layout.fillHeight: true
                                source: editor.marking || studio.texturePainting || studio.samplingColor || !!editor.styleSampleKey
                                    ? studio.editorSource : studio.styledAtlasSource
                                panTool: editor.effectiveTool === "pan"; selectTool: editor.effectiveTool === "select"
                                filterAtlas: true
                                showGuides: editor.showGuides && !studio.samplingColor
                                atlasGuides: studio.atlasGuides.filter(part => !editor.hiddenParts.includes(part.label)
                                    && (part.outer ? editor.outerVisible : editor.baseVisible))
                                matchTool: !!editor.styleSampleKey || editor.fillActive || editor.effectiveTool === "match" || editor.effectiveTool === "sample"
                                onPaintCell: function(x, y, restore) {
                                    if (!editor.activeFocus) editor.forceActiveFocus()
                                    if (studio.samplingColor && !restore) studio.paintPixel(x, y, editor.material, false)
                                    else if (editor.styleSampleKey) {
                                        if (!restore && studio.sampleStyleColor(x, y, editor.styleSampleKey)) editor.styleSampleKey = ""
                                    }
                                    else if (editor.effectiveTool === "sample" && !restore) studio.sampleTextureColor(x, y, false)
                                    else if (editor.tool === "match" && !restore) editor.finishMatch(studio.matchPixelColor(x, y, editor.material))
                                    else if (editor.fillActive && !restore) studio.fillTextureRegion(x, y, editor.paintLayer, editor.paintOperation, editor.wrapFill)
                                    else if (studio.texturePainting) studio.paintPixel(x, y, editor.material, restore, editor.paintOperation, editor.paintLayer)
                                    else if (editor.marking) studio.paintPixel(x, y, editor.material, restore)
                                }
                                onStrokeEnded: studio.endPixelStroke()
                            }
                            Item {
                                visible: !editor.use3D && !editor.showAtlas
                                Layout.fillWidth: true; Layout.fillHeight: true
                                Image {
                                    anchors.fill: parent
                                    source: studio.stageSource
                                    fillMode: Image.PreserveAspectFit; smooth: false
                                }
                                Item {
                                    visible: editor.compare
                                    width: parent.width * editor.comparePosition
                                    height: parent.height; clip: true
                                    Image {
                                        width: parent.parent.width; height: parent.height
                                        source: studio.originalSource
                                        fillMode: Image.PreserveAspectFit; smooth: false
                                    }
                                }
                                CompareDivider {
                                    visible: editor.compare
                                    fraction: editor.comparePosition
                                    onMoved: function(position) { editor.comparePosition = position }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    acceptedButtons: Qt.RightButton
                                    property real lastX
                                    onPressed: function(event) { lastX = event.x }
                                    onPositionChanged: function(event) {
                                        if (pressed) { studio.rotate((event.x - lastX) * .7); lastX = event.x }
                                    }
                                }
                            }
                            ViewportHost {
                                id: fixViewport
                                objectName: "fixViewport"
                                visible: editor.use3D
                                Layout.fillWidth: true; Layout.fillHeight: true
                                requested: !studio.samplingColor && !editor.viewportFailed
                                editing: true
                                idleAnimation: studio.idleAnimations && !studio.texturePainting && !editor.markAreas
                                               && !editor.styleSampleKey && window.visible
                                painting: !editor.modalOpen && (studio.texturePainting || editor.marking || !!editor.styleSampleKey)
                                styleSampleKey: editor.styleSampleKey
                                paintLayer: studio.texturePainting ? editor.paintLayer : ""
                                paintOperation: editor.paintOperation
                                filling: editor.fillActive
                                wrapFill: editor.wrapFill
                                matchingColor: !!editor.styleSampleKey || (editor.marking && editor.effectiveTool === "match") || editor.effectiveTool === "sample"
                                previewMode: studio.texturePainting ? (editor.paintCompare ? "Compare" : "Styled") : (editor.compare ? "Compare" : "Styled")
                                comparePosition: editor.comparePosition
                                material: editor.material; layerMode: editor.layerMode; hiddenParts: editor.hiddenParts.join(",")
                            onColorMatched: function(count) {
                                if (editor.styleSampleKey) {
                                    if (count >= 0) editor.styleSampleKey = ""
                                } else if (editor.marking) editor.finishMatch(count)
                            }
                            onReviewed: function(count, approved, allAngles) {
                                if (count < 0) return
                                editor.matchNotice = (approved ? "Recorded area review for " : "Cleared area review for ") + count + (allAngles ? " " : " visible ") + editor.material + " pixels" + (allAngles ? " from all angles." : ".")
                                matchNoticeTimer.restart()
                            }
                                onFailedChanged: if (failed) editor.viewportFailed = true
                                CompareDivider {
                                    objectName: "editorCompareHandle"
                                    visible: editor.use3D && (studio.texturePainting ? editor.paintCompare : editor.compare)
                                    fraction: editor.comparePosition
                                    onMoved: function(position) { editor.comparePosition = position }
                                }
                            }
                            PixelNeighbor {
                                visible: !studio.samplingColor
                                Layout.preferredWidth: 60; Layout.fillHeight: true
                                direction: 1; neighbor: studio.pixelNeighbors.next
                                onNavigate: editor.navigate(1)
                            }

                        }
                        Item {
                            anchors.fill: parent
                            z: 2
                            Pill {
                                id: compareButton
                                objectName: "editorCompare"
                                visible: editor.use3D || !editor.showAtlas
                                text: "Compare"; active: studio.texturePainting ? editor.paintCompare : editor.compare
                                background: Rectangle {
                                    radius: height / 2
                                    color: parent.active ? "#e6daf5" : parent.hovered ? "#f9f5fc" : "#fff"
                                    border.color: parent.visualFocus ? window.accent : "#ded4e7"
                                }
                                onClicked: { studio.endPixelStroke(); if (studio.texturePainting) editor.paintCompare = !editor.paintCompare; else editor.compare = !editor.compare }
                                SoftTip { text: "Original on the left, styled on the right"; visible: parent.hovered }
                            }
                            Rectangle {
                                id: editorZoomGroup
                                objectName: "editorZoomGroup"
                                parent: editorZoomSlot
                                anchors.centerIn: parent
                                width: implicitWidth
                                height: implicitHeight
                                implicitWidth: zoomButtons.implicitWidth + 6
                                implicitHeight: zoomButtons.implicitHeight + 4
                                radius: height / 2
                                color: "#f7f2fb"; border.color: "#ded4e7"
                                Row {
                                    id: zoomButtons
                                    anchors.centerIn: parent
                                    Pill {
                                        objectName: "pixelZoomOut"; text: "−"; horizontalPadding: 8
                                        enabled: editor.use3D ? fixViewport.ready && fixViewport.viewZoom > .65 : pixels.zoom > 1
                                        onClicked: editor.use3D ? fixViewport.control("zoom", 1 / 1.5) : pixels.zoomBy(1 / 1.5)
                                        SoftTip { text: "Zoom out"; visible: parent.hovered }
                                    }
                                    Pill {
                                        objectName: "pixelZoomIn"; text: "+"; horizontalPadding: 8
                                        enabled: editor.use3D ? fixViewport.ready && fixViewport.viewZoom < 3 : pixels.zoom < 12
                                        onClicked: editor.use3D ? fixViewport.control("zoom", 1.5) : pixels.zoomBy(1.5)
                                        SoftTip { text: "Zoom in"; visible: parent.hovered }
                                    }
                                    Pill {
                                        objectName: "pixelFit"; text: "Fit"
                                        enabled: !editor.use3D || fixViewport.ready
                                        onClicked: editor.use3D ? fixViewport.control("fit", 0) : pixels.fit()
                                    }
                                }
                            }
                        }
                    }
                    ColumnLayout {
                        id: styleFooter
                        z: 1
                        spacing: 5
                        Layout.fillWidth: true
                        RowLayout {
                            Layout.fillWidth: true
                            visible: !studio.samplingColor
                            spacing: 3
                            ColumnLayout {
                                spacing: 3
                                Pill {
                                    objectName: "fixPixels3D"
                                    visible: studio.viewportAvailable && !studio.samplingColor && !editor.viewportFailed
                                    text: editor.use3D ? "Show 2D Texture" : "Show 3D"
                                    active: !editor.use3D
                                    padding: 6; horizontalPadding: 9
                                    background: Rectangle {
                                        radius: height / 2
                                        color: parent.active ? "#e6daf5" : parent.hovered ? "#f9f5fc" : "#fff"
                                        border.color: parent.visualFocus ? window.accent : "#ded4e7"
                                    }
                                    onClicked: {
                                        studio.endPixelStroke()
                                        if (editor.tool !== "match") editor.tool = "paint"
                                        editor.showTexture = editor.use3D
                                    }
                                }
                                ArmModelPicker { objectName: "pixelArmModel"; Layout.preferredWidth: 124 }
                            }
                            Item { Layout.fillWidth: true }
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            Caption {
                                id: editorMouseHints
                                objectName: "editorMouseHints"
                                text: studio.texturePainting
                                    ? (editor.fillActive ? "Click to fill" : "Left-drag to paint")
                                        + " · Middle-click restores original\n"
                                        + (editor.use3D ? "Right-drag rotates · Shift + right-drag pans" : "Right-drag pans")
                                        + "\nScroll to zoom"
                                    : editor.styleSampleKey ? "Click a pixel to pick its color"
                                    : editor.marking ? "Left-drag marks · Middle-click restores automatic\nRight-drag rotates"
                                    : "Choose colors and shading.\nUse Mark areas to refine the selection."
                                Layout.preferredHeight: Math.ceil(lineHeight * fontMetrics.lineSpacing * 3)
                                FontMetrics { id: fontMetrics; font: editorMouseHints.font }
                            }
                            Item { Layout.fillWidth: true }
                            Caption {
                                objectName: "editorCorrectionCount"
                                Layout.alignment: Qt.AlignBottom
                                visible: !studio.texturePainting && !studio.samplingColor && studio.correctionCount > 0
                                text: studio.correctionCount + " corrected"
                                color: "#9d91ad"
                            }
                        }
                    }
                    RowLayout {
                        visible: editor.showAtlas && !studio.samplingColor
                        spacing: 3
                        Pill {
                            objectName: "atlasGuideToggle"
                            visible: editor.showAtlas; text: "Part labels"; horizontalPadding: 8; padding: 6
                            active: editor.showGuides
                            onClicked: editor.showGuides = !editor.showGuides
                        }
                        Pill { visible: editor.showAtlas; text: "Pan"; horizontalPadding: 8; padding: 6; active: editor.tool === "pan"; onClicked: editor.tool = active ? "paint" : "pan" }
                        Pill { visible: editor.showAtlas; text: "Select area"; horizontalPadding: 8; padding: 6; active: editor.tool === "select"; onClicked: editor.tool = active ? "paint" : "select" }
                        SoftCombo {
                            visible: editor.showAtlas && editor.marking
                            Layout.preferredWidth: 110
                            model: ["All outlines", ...editor.materialNames, "Automatic only", "Texture only"]
                            onActivated: studio.setMaskFilter(["all", ...editor.materialKeys, "auto", "none"][currentIndex])
                            SoftTip { text: "Show area outlines. White corner marks show manual edits."; visible: parent.hovered }
                        }
                        Item { Layout.fillWidth: true }
                        Pill {
                            visible: editor.showAtlas && editor.marking
                            text: "Revert area"; horizontalPadding: 6; padding: 6
                            enabled: pixels.hasSelection && studio.correctionCount > 0
                            onClicked: { resetCorrections.all = false; resetCorrections.open() }
                        }
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: false
                    Layout.minimumWidth: 176
                    Layout.preferredWidth: 176
                    Layout.maximumWidth: 176
                    Layout.fillHeight: true
                    visible: !studio.samplingColor
                    spacing: 4
                    ScrollView {
                        id: editorSideScroll
                        objectName: "editorBodyParts"
                        Layout.fillWidth: true; Layout.fillHeight: true
                        clip: true; contentWidth: availableWidth
                        ColumnLayout {
                            width: editorSideScroll.availableWidth; spacing: window.height < 760 ? 2 : 4
                            Rectangle {
                                visible: studio.texturePainting
                                Layout.alignment: Qt.AlignHCenter
                                readonly property int swatchSlots: Math.max(studio.textureSkinColors.length,
                                                                             studio.textureRecentColors.length)
                                implicitWidth: Math.max(paletteToggle.implicitWidth, 112) + 12
                                implicitHeight: paletteToggle.implicitHeight + Math.ceil(swatchSlots / 4) * 28 + 8
                                radius: 13; color: "#eae1f3"
                                GridLayout {
                                    columns: 4
                                    anchors.fill: parent; anchors.margins: 4
                                    anchors.leftMargin: 6; anchors.rightMargin: 6; rowSpacing: 4; columnSpacing: 4
                                    Rectangle {
                                        id: paletteToggle
                                        Layout.columnSpan: 4
                                        Layout.alignment: Qt.AlignHCenter
                                        implicitWidth: paletteModes.implicitWidth + 6
                                        implicitHeight: paletteModes.implicitHeight + 4
                                        radius: height / 2; color: "#e1d5ee"
                                        Row {
                                            id: paletteModes
                                            anchors.centerIn: parent
                                            Pill { objectName: "textureSkinPalette"; text: "Skin"; active: !editor.showRecentPaintColors; background: Rectangle { radius: height / 2; color: parent.active ? "#fff" : "transparent" } onClicked: editor.showRecentPaintColors = false }
                                            Pill { objectName: "textureRecentPalette"; text: "Recent"; active: editor.showRecentPaintColors; background: Rectangle { radius: height / 2; color: parent.active ? "#fff" : "transparent" } onClicked: editor.showRecentPaintColors = true }
                                        }
                                    }
                                    Repeater {
                                        model: editor.showRecentPaintColors ? studio.textureRecentColors : studio.textureSkinColors
                                        delegate: ToolButton {
                                            required property string modelData
                                            objectName: "textureSwatch-" + modelData
                                            Layout.alignment: Qt.AlignHCenter
                                            implicitWidth: 24; implicitHeight: 24
                                            Accessible.name: "Paint with " + modelData
                                            onClicked: { studio.setTextureColor(modelData); editor.tool = "paint" }
                                            background: Rectangle { radius: 6; color: parent.modelData; border.color: studio.textureColor === parent.modelData ? window.accent : "#30000000" }
                                        }
                                    }
                                }
                            }
                            Toggle {
                                objectName: "idleAnimationsToggle"
                                visible: editor.use3D && !studio.texturePainting
                                text: "Idle animations"
                                checked: studio.idleAnimations
                                onToggled: studio.setIdleAnimations(checked)
                            }
                            Pill {
                                objectName: "styleVisibilityToggle"
                                visible: !studio.texturePainting && !editor.markAreas
                                text: (editor.styleVisibilityOpen ? "▾" : "▸") + " Visibility"
                                    + (editor.baseVisible && editor.outerVisible && !editor.hiddenParts.length ? "" : " · Hidden")
                                active: editor.styleVisibilityOpen
                                padding: 5; horizontalPadding: 7
                                onClicked: editor.styleVisibilityOpen = !editor.styleVisibilityOpen
                            }
                            Caption { text: "LAYERS"; visible: editor.visibilityOpen }
                            GridLayout {
                                visible: editor.visibilityOpen
                                columns: window.compactControls ? 2 : 1
                                columnSpacing: 12
                                rowSpacing: 2
                                Toggle { objectName: "baseLayerVisible"; text: "Base"; checked: editor.baseVisible; onToggled: editor.baseVisible = checked }
                                Toggle { objectName: "outerLayerVisible"; text: "Outer"; checked: editor.outerVisible; onToggled: editor.outerVisible = checked }
                            }
                            Row {
                                visible: studio.texturePainting
                                spacing: 2
                                Caption { text: "Paint on"; anchors.verticalCenter: parent.verticalCenter }
                                Repeater {
                                    model: ["Base", "Outer"]
                                    Pill {
                                        required property string modelData
                                        text: modelData
                                        padding: 5; horizontalPadding: 6
                                        active: editor.paintLayer === modelData.toLowerCase()
                                        onClicked: {
                                            studio.endPixelStroke()
                                            editor.paintLayer = modelData.toLowerCase()
                                            if (editor.paintLayer === "base") editor.baseVisible = true
                                            else editor.outerVisible = true
                                        }
                                    }
                                }
                            }
                            Row {
                                visible: studio.texturePainting
                                spacing: 2
                                Pill {
                                    text: "Recolor"; padding: 5; horizontalPadding: 6
                                    active: !editor.addPixels && editor.effectiveTool !== "erase"
                                    onClicked: { editor.addPixels = false; editor.tool = "paint" }
                                }
                                Pill {
                                    text: "Add"; padding: 5; horizontalPadding: 6
                                    active: editor.addPixels && editor.effectiveTool !== "erase"
                                    onClicked: { editor.addPixels = true; editor.tool = "paint" }
                                    SoftTip { text: "Paint opaque pixels, including empty spots"; visible: parent.hovered }
                                }
                                Pill {
                                    text: "Eraser"; padding: 5; horizontalPadding: 6
                                    active: editor.effectiveTool === "erase"
                                    onClicked: editor.tool = editor.tool === "erase" ? "paint" : "erase"
                                    SoftTip { text: "Hold E to erase temporarily"; visible: parent.hovered }
                                }
                            }
                            Caption { text: "Body parts"; visible: editor.visibilityOpen }
                            Item {
                                id: partRows
                                visible: editor.visibilityOpen
                                Layout.fillWidth: true
                                Layout.maximumWidth: editorSideScroll.availableWidth
                                implicitHeight: partColumn.implicitHeight
                                property bool dragCopies: false
                                property bool dragAdds: true
                                property int lastIndex: -1
                                function visit(index) {
                                    const name = editor.bodyParts[index]
                                    const parts = dragCopies ? editor.copyParts : editor.hiddenParts
                                    if (parts.includes(name) === dragAdds) return
                                    const updated = dragAdds ? [...parts, name] : parts.filter(part => part !== name)
                                    if (dragCopies) editor.copyParts = updated
                                    else editor.hiddenParts = updated
                                }
                                GridLayout {
                                    id: partColumn
                                    columns: window.compactControls ? 2 : 1
                                    columnSpacing: 4
                                    rowSpacing: 0
                                    width: parent.width
                                    Repeater {
                                        id: partRepeater
                                        model: editor.bodyParts
                                        Toggle {
                                            required property string modelData
                                            objectName: "bodyPart" + modelData
                                            Layout.minimumWidth: 0
                                            Layout.preferredWidth: (partRows.width - (partColumn.columns - 1) * partColumn.columnSpacing) / partColumn.columns
                                            Layout.fillWidth: true
                                            text: modelData
                                            checked: !editor.hiddenParts.includes(modelData)
                                            opacity: studio.texturePainting && editor.selectingCopyParts ? .65 : 1
                                            onToggled: editor.hiddenParts = checked ? editor.hiddenParts.filter(part => part !== modelData) : [...editor.hiddenParts, modelData]
                                            Rectangle {
                                                anchors.fill: parent; anchors.margins: 1
                                                color: "transparent"; radius: 7; border.color: "#b04e9b"
                                                visible: studio.texturePainting && editor.copyParts.includes(parent.modelData)
                                            }
                                        }
                                    }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    // Keep row drags from turning into sidebar scrolling.
                                    preventStealing: true
                                    function indexAt(x, y) {
                                        for (let i = 0; i < partRepeater.count; i++) {
                                            const row = partRepeater.itemAt(i)
                                            if (x >= row.x && x < row.x + row.width && y >= row.y && y < row.y + row.height) return i
                                        }
                                        return -1
                                    }
                                    onPressed: function(mouse) {
                                        const index = indexAt(mouse.x, mouse.y)
                                        if (index < 0) return
                                        const name = editor.bodyParts[index]
                                        if (studio.texturePainting && ((mouse.modifiers & Qt.ShiftModifier)
                                                || (editor.selectingCopyParts && !(mouse.modifiers & Qt.ControlModifier)))) {
                                            editor.selectingCopyParts = true
                                            partRows.dragCopies = true
                                            partRows.dragAdds = !editor.copyParts.includes(name)
                                            partRows.lastIndex = index
                                            partRows.visit(index)
                                        } else if (mouse.modifiers & Qt.ControlModifier) {
                                            const alreadySolo = editor.hiddenParts.length === editor.bodyParts.length - 1
                                                && !editor.hiddenParts.includes(name)
                                            editor.hiddenParts = alreadySolo ? [] : editor.bodyParts.filter(part => part !== name)
                                        } else {
                                            partRows.dragCopies = false
                                            partRows.dragAdds = !editor.hiddenParts.includes(name)
                                            partRows.lastIndex = index
                                            partRows.visit(index)
                                        }
                                    }
                                    onPositionChanged: function(mouse) {
                                        if (!pressed || partRows.lastIndex < 0) return
                                        const index = indexAt(mouse.x, mouse.y)
                                        if (index < 0 || index === partRows.lastIndex) return
                                        const previous = partRows.lastIndex
                                        const columns = partColumn.columns
                                        const sameColumn = index % columns === previous % columns
                                        const stride = sameColumn ? columns : 1
                                        if (sameColumn || Math.floor(index / columns) === Math.floor(previous / columns)) {
                                            const step = index > previous ? stride : -stride
                                            for (let i = previous + step; i !== index + step; i += step)
                                                partRows.visit(i)
                                        } else {
                                            partRows.visit(index)
                                        }
                                        partRows.lastIndex = index
                                    }
                                    onReleased: partRows.lastIndex = -1
                                    onCanceled: partRows.lastIndex = -1
                                }
                            }
                            Pill {
                                visible: studio.texturePainting
                                text: editor.selectingCopyParts ? "Done selecting" : "Select parts to copy"
                                verticalPadding: 4
                                active: editor.selectingCopyParts
                                onClicked: editor.selectingCopyParts = !editor.selectingCopyParts
                            }
                            Pill {
                                visible: studio.texturePainting && editor.copyParts.length > 0
                                text: "Copy selected parts"
                                verticalPadding: 4
                                onClicked: {
                                    editor.copyStatus = studio.copyTextureParts(editor.copyParts)
                                    editor.selectingCopyParts = false
                                }
                            }
                            Pill {
                                visible: studio.texturePainting && studio.copiedTexturePartCount > 0
                                text: "Paste parts (" + studio.copiedTexturePartCount + ")"
                                verticalPadding: 4
                                onClicked: editor.copyStatus = studio.pasteTextureParts()
                            }
                            Caption {
                                visible: studio.texturePainting && !!editor.copyStatus
                                text: editor.copyStatus
                                Layout.fillWidth: true
                                wrapMode: Text.Wrap
                            }
                        }
                    }
                    GameApprovalControls {
                        buttonName: "approveForGameInStyle"
                        columns: 1
                        Layout.alignment: Qt.AlignRight
                        visible: !studio.texturePainting && studio.hasSkins && studio.selectedStatus !== "remove"
                        onShowStyled: {
                            editor.compare = false
                            editor.showTexture = false
                            editor.markAreas = false
                            editor.styleSampleKey = ""
                        }
                    }
                }
            }
            SoftDialog {
                id: assignAll
                implicitWidth: 380
                anchors.centerIn: Overlay.overlay
                title: "Set all to " + editor.materialNames[editor.materialKeys.indexOf(editor.material)] + "?"
                modal: true
                standardButtons: Dialog.Ok | Dialog.Cancel
                LabelText { text: "This replaces material assignments on both layers. You can undo it in one step."; wrapMode: Text.Wrap }
                onAccepted: studio.setAllPixels(editor.material)
            }
            SoftDialog {
                id: resetCorrections
                objectName: "resetPixelDialog"
                property bool all: false
                anchors.centerIn: Overlay.overlay
                title: all ? "Reset all corrections?" : "Reset selected corrections?"
                modal: true
                standardButtons: Dialog.Ok | Dialog.Cancel
                onAccepted: studio.resetPixels(0, 0, 63, 63)
            }
        }
    }
    Component {
        id: eyeWorkspace
        ColumnLayout {
            id: eyeEditor
            readonly property bool modalOpen: designName.visible
            property string material: "iris"
            readonly property string colorKey: ({iris:"irisColor", liner:"linerColor", white:"whiteColor"})[material] || "irisColor"
            readonly property string colorLabel: ({iris:"Iris color", liner:"Liner and lash color", white:"Eye white color"})[material] || ""
            spacing: 3
            RowLayout {
                Layout.rightMargin: 28
                LabelText { text: "Design Eyes"; font.bold: true }
                Item { Layout.fillWidth: true }
                Caption { text: studio.eyeReferenceName; elide: Text.ElideRight; Layout.preferredWidth: Math.min(eyeEditor.width * .38, 190) }
                Pill { text: "−"; horizontalPadding: 8; enabled: eyesCanvas.zoom > 1; onClicked: eyesCanvas.zoomBy(1 / 1.5); SoftTip { text: "Zoom out"; visible: parent.hovered } }
                Pill { text: "+"; horizontalPadding: 8; enabled: eyesCanvas.zoom < 12; onClicked: eyesCanvas.zoomBy(1.5); SoftTip { text: "Zoom in"; visible: parent.hovered } }
                Pill { text: "Fit"; onClicked: eyesCanvas.fit() }
            }
            RowLayout {
                Caption { text: "PAINT WITH" }
                Repeater {
                    model: [{key: "iris", name: "Iris"}, {key: "liner", name: "Liner & lashes"},
                            {key: "white", name: "Whites"}, {key: "eraser", name: "Eraser"}]
                    Pill {
                        required property var modelData
                        text: modelData.name; active: eyeEditor.material === modelData.key
                        padding: 6; horizontalPadding: 8
                        onClicked: eyeEditor.material = modelData.key
                    }
                }
                Item { Layout.fillWidth: true }
            }
            RowLayout {
                Layout.fillWidth: true; Layout.fillHeight: true
                PixelCanvas {
                    id: eyesCanvas
                    Layout.fillWidth: true; Layout.fillHeight: true
                    gridSize: 8; source: studio.editorSource
                    onPaintCell: function(x, y, restore) { studio.paintEye(x, y, eyeEditor.material, restore) }
                    onStrokeEnded: studio.endEyeStroke()
                }
                Item {
                    Layout.preferredWidth: Math.min(130, eyeEditor.width * .22)
                    Layout.maximumWidth: Layout.preferredWidth; Layout.fillWidth: false; Layout.fillHeight: true
                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width; spacing: 6
                        Image {
                            width: parent.width; height: width
                            source: studio.styledFaceSource; cache: false; smooth: false; fillMode: Image.PreserveAspectFit
                        }
                        Caption { text: "On this skin"; anchors.horizontalCenter: parent.horizontalCenter }
                    }
                }
                ScrollView {
                    id: eyeColorsScroll
                    visible: eyeEditor.material !== "eraser"
                    Layout.preferredWidth: 172; Layout.fillHeight: true
                    clip: true; contentWidth: availableWidth
                    ColumnLayout {
                        width: eyeColorsScroll.availableWidth; spacing: 4
                        Caption { text: eyeEditor.colorLabel }
                        SwatchField {
                            Layout.fillWidth: true
                            colorKey: eyeEditor.colorKey; hex: studio.eyeColors[colorKey] || ""
                        }
                        HslSliders {
                            Layout.fillWidth: true
                            colorKey: eyeEditor.colorKey
                        }
                        Pill {
                            text: "Restore source color"
                            horizontalPadding: 6
                            onClicked: studio.resetEyeColor(eyeEditor.colorKey)
                        }
                    }
                }
            }
            RowLayout {
                spacing: 5
                Toggle { text: "Mirror eyes"; checked: studio.styleOptions.eyeMirror; onToggled: studio.setStyleToggle("eyeMirror", checked) }
                Item { Layout.fillWidth: true }
                SoftCombo {
                    Layout.preferredWidth: 145
                    visible: !studio.editingFavoriteEye
                    model: ["Load favorite…", ...studio.eyeDesignNames]
                    onActivated: { if (currentIndex > 0) studio.loadEyeDesign(currentText); currentIndex = 0 }
                }
                Pill {
                    visible: !!studio.editingFavoriteEye
                    text: "Save changes"; horizontalPadding: 7
                    onClicked: {
                        eyeSaveStatus.text = studio.saveEyeDesign(studio.editingFavoriteEye, true) || "Favorite updated."
                    }
                }
                Pill { text: studio.editingFavoriteEye ? "Save as new favorite…" : "Save as favorite…"; horizontalPadding: 7; onClicked: designName.open() }
            }
            Caption { text: studio.editorError || "Paint in the eye band · Right restores reference · Scroll to zoom"; elide: Text.ElideRight; width: Math.max(0, parent.width - 21) }
            Caption { id: eyeSaveStatus; visible: !!text; text: ""; Layout.fillWidth: true; wrapMode: Text.Wrap }
            SoftDialog {
                id: designName
                title: "Name favorite eyes"
                anchors.centerIn: Overlay.overlay
                modal: true
                function submit() {
                    designError.text = studio.saveEyeDesign(designField.text)
                    if (!designError.text) {
                        eyeSaveStatus.text = "Favorite saved."
                        close()
                    }
                }
                onOpened: { designField.clear(); designError.text = ""; designField.forceActiveFocus() }
                ColumnLayout {
                    TextField {
                        id: designField
                        Layout.preferredWidth: 255
                        placeholderText: "e.g. Rose sparkle"
                        maximumLength: 60
                        onAccepted: designName.submit()
                    }
                    LabelText { id: designError; visible: !!text; Layout.fillWidth: true; wrapMode: Text.Wrap }
                    Row {
                        Layout.alignment: Qt.AlignRight
                        Pill { text: "Cancel"; onClicked: designName.close() }
                        Pill { text: "Save"; active: true; onClicked: designName.submit() }
                    }
                }
            }
        }
    }
    SoftDialog {
        id: paletteNameDialog
        objectName: "paletteNameDialog"
        title: "Save palette"
        modal: true
        anchors.centerIn: Overlay.overlay
        readonly property var swatches: [
            {label: "Hair", hex: studio.palettePreview.hairColor},
            {label: "Skin tone", hex: studio.palettePreview.skinColor},
            {label: "Outfit", hex: studio.palettePreview.outfitColor},
            {label: "Accessories", hex: studio.palettePreview.accessoryColor}
        ].filter(item => !!item.hex)
        function submit() {
            paletteError.text = studio.savePalette(paletteName.text)
            if (!paletteError.text) close()
        }
        onOpened: { paletteName.clear(); paletteError.text = ""; paletteName.forceActiveFocus() }
        ColumnLayout {
            LabelText {
                Layout.preferredWidth: 320
                wrapMode: Text.Wrap
                text: paletteNameDialog.swatches.length
                      ? "Save the colors applied in Style to “" + studio.selectedName + "”."
                      : "No style colors are applied to “" + studio.selectedName + "” yet. Choose a color in Style first."
            }
            Repeater {
                model: paletteNameDialog.swatches
                RowLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    Rectangle { width: 19; height: 19; radius: 5; color: modelData.hex; border.color: "#d9cce6" }
                    LabelText { text: modelData.label; Layout.fillWidth: true }
                    Caption { text: modelData.hex }
                }
            }
            TextField {
                id: paletteName
                Layout.fillWidth: true
                maximumLength: 60
                placeholderText: "Palette name"
                enabled: paletteNameDialog.swatches.length > 0
                onAccepted: paletteNameDialog.submit()
            }
            LabelText { id: paletteError; visible: !!text; Layout.fillWidth: true; wrapMode: Text.Wrap }
            Row {
                Layout.alignment: Qt.AlignRight
                Pill { text: "Cancel"; onClicked: paletteNameDialog.close() }
                Pill { text: "Save"; active: true; enabled: paletteName.enabled && !!paletteName.text.trim(); onClicked: paletteNameDialog.submit() }
            }
        }
    }
    SoftDialog {
        id: overwritePaintDialog
        modal: true
        anchors.centerIn: Overlay.overlay
        title: "Save over this skin?"
        property string errorText: ""
        function save(confirmed) {
            errorText = studio.saveTextureInPlace(confirmed)
            if (errorText) open()
            else close()
        }
        function start() {
            errorText = ""
            if (studio.paintSaveNeedsConfirmation()) open()
            else save(false)
        }
        ColumnLayout {
            LabelText {
                text: "Save replaces this skin’s PNG. Use Save as new skin to keep a separate copy."
                Layout.maximumWidth: 350
                wrapMode: Text.Wrap
            }
            LabelText {
                visible: !!overwritePaintDialog.errorText
                text: overwritePaintDialog.errorText
                Layout.maximumWidth: 350
                wrapMode: Text.Wrap
                color: "#ad5275"
            }
            Row {
                Layout.alignment: Qt.AlignRight
                Pill { text: "Cancel"; onClicked: overwritePaintDialog.close() }
                Pill { text: "Save"; active: true; onClicked: overwritePaintDialog.save(true) }
            }
        }
    }
    SoftDialog {
        id: skinNameDialog
        objectName: "skinNameDialog"
        modal: true
        anchors.centerIn: Overlay.overlay
        property string action: "rename"
        title: action === "styled" ? "Save styled as new skin"
                                   : action === "paint" ? "Save as new skin" : "Rename skin"
        function start(nextAction) {
            action = nextAction
            skinNameField.text = action === "styled" ? studio.styledNameSuggestion()
                               : action === "paint" ? studio.paintedNameSuggestion() : studio.selectedName
            skinNameError.text = ""
            open()
        }
        function submit() {
            skinNameError.text = action === "styled" ? studio.saveStyledAs(skinNameField.text)
                               : action === "paint" ? studio.saveTextureAs(skinNameField.text)
                               : studio.renameSelectedSkin(skinNameField.text)
            if (!skinNameError.text) close()
        }
        onOpened: { skinNameField.forceActiveFocus(); skinNameField.selectAll() }
        ColumnLayout {
            TextField {
                id: skinNameField
                objectName: "skinNameField"
                Layout.preferredWidth: 340
                maximumLength: skinNameDialog.action === "rename" ? 120 : 160
                selectByMouse: true
                placeholderText: "Skin name"
                onAccepted: skinNameDialog.submit()
            }
            LabelText {
                id: skinNameError
                Layout.fillWidth: true
                visible: !!text
                wrapMode: Text.Wrap
                color: "#ad5275"
            }
            Row {
                Layout.alignment: Qt.AlignRight
                Pill { text: "Cancel"; onClicked: skinNameDialog.close() }
                Pill { text: "Save"; active: true; enabled: !!skinNameField.text.trim(); onClicked: skinNameDialog.submit() }
            }
        }
    }
    SoftDialog {
        id: closeDraftDialog
        objectName: "closeDraftDialog"
        modal: true
        anchors.centerIn: Overlay.overlay
        title: "Unsaved Paint Skin draft"
        standardButtons: Dialog.NoButton
        closePolicy: Popup.NoAutoClose
        ColumnLayout {
            LabelText { text: studio.pendingPaintDrafts ? "Unsaved paint for “" + studio.closeDraftName() + "”. Save it as a new skin or discard it?" : ""; wrapMode: Text.Wrap; Layout.maximumWidth: 390 }
            LabelText { visible: !!studio.editorError; text: studio.editorError; color: "#ad5275"; wrapMode: Text.Wrap }
            RowLayout {
                Pill { text: "Save as new skin"; active: true; onClicked: {
                    if (studio.savePendingCloseDraft()) {
                        if (studio.pendingPaintDrafts > 0) closeDraftDialog.open()
                        else if (studio.flushForClose()) { closeDraftDialog.close(); window.allowClose = true; window.close() }
                        else closeError.open()
                    }
                } }
                Pill { text: "Discard and close"; onClicked: {
                    studio.discardCloseDraft()
                    if (studio.pendingPaintDrafts > 0) closeDraftDialog.open()
                    else if (studio.flushForClose()) { closeDraftDialog.close(); window.allowClose = true; window.close() }
                    else closeError.open()
                } }
                Pill { text: "Keep editing"; onClicked: closeDraftDialog.close() }
            }
        }
    }
    SoftDialog {
        id: closeError
        implicitWidth: 400
        modal: true
        anchors.centerIn: Overlay.overlay
        title: "Couldn't save before closing"
        standardButtons: Dialog.Close
        LabelText { text: studio.closeErrorText(); wrapMode: Text.Wrap; Layout.maximumWidth: 400 }
    }
    SoftDialog {
        id: undoBoundaryDialog
        objectName: "undoBoundaryDialog"
        modal: true
        anchors.centerIn: Overlay.overlay
        title: "Undo outside this skin?"
        property string targetSkin: ""
        property string actionDescription: ""
        onClosed: studio.cancelCrossSkinUndo()
        ColumnLayout {
            LabelText {
                Layout.maximumWidth: 360
                wrapMode: Text.Wrap
                text: undoBoundaryDialog.targetSkin
                      ? "The next Undo would reverse " + undoBoundaryDialog.actionDescription + " on “" + undoBoundaryDialog.targetSkin + "”."
                      : "The next Undo would reverse " + undoBoundaryDialog.actionDescription + " for the wardrobe."
            }
            Row {
                Layout.alignment: Qt.AlignRight
                Pill { text: "Cancel"; onClicked: undoBoundaryDialog.close() }
                Pill {
                    text: undoBoundaryDialog.targetSkin ? "Undo on that skin" : "Undo wardrobe change"
                    onClicked: { studio.confirmCrossSkinUndo(); undoBoundaryDialog.close() }
                }
            }
        }
    }
    function stepHistory(undo) {
        if (undoBoundaryDialog.visible) return
        if (studio.editorMode === "pixels" && workspaceLoader.item && workspaceLoader.item.queueHistory(undo)) return
        if (undo) studio.undo()
        else studio.redo()
    }
    Shortcut { sequences: [StandardKey.Undo]; onActivated: window.stepHistory(true) }
    Shortcut { sequences: [StandardKey.Redo]; onActivated: window.stepHistory(false) }
    Shortcut { sequence: "1"; enabled: window.sortingKeysEnabled; autoRepeat: false; onActivated: window.sortSkin("favorite") }
    Shortcut { sequence: "2"; enabled: window.sortingKeysEnabled; autoRepeat: false; onActivated: window.sortSkin("remove") }
    Shortcut { sequence: "3"; enabled: window.wardrobeKeysEnabled && studio.canUndo; autoRepeat: false; onActivated: window.stepHistory(true) }
    Shortcut {
        sequence: "Escape"
        enabled: studio.editorMode !== "" && workspaceLoader.item !== null && !workspaceLoader.item.modalOpen && !undoBoundaryDialog.visible
        onActivated: {
            if (studio.editorMode === "pixels" && workspaceLoader.item.styleSampleKey)
                workspaceLoader.item.styleSampleKey = ""
            else if (studio.editorMode === "eyes" || studio.samplingColor) studio.closeEditor()
        }
    }
    Connections {
        target: studio
        function syncCarousel() {
            if (window.wardrobeAvailable && carousel.currentIndex !== studio.selectedIndex)
                carousel.currentIndex = studio.selectedIndex
        }
        function onSelectionChanged() { Qt.callLater(syncCarousel); Qt.callLater(window.ensureStyleWorkspace) }
        function onEditorChanged() { Qt.callLater(syncCarousel); Qt.callLater(window.ensureStyleWorkspace) }
        function onUndoBoundaryRequested(name, description) {
            if (undoBoundaryDialog.visible) return
            undoBoundaryDialog.targetSkin = name
            undoBoundaryDialog.actionDescription = description
            undoBoundaryDialog.open()
        }
    }

    header: Rectangle {
        id: studioHeader
        readonly property bool compact: window.width < 1180
        height: window.compactControls ? 54 : window.integratedTitleBar ? 68 : 70
        color: "#ffffff"
        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: studioHeader.compact ? 14 : 24
            anchors.rightMargin: window.integratedTitleBar ? 156 : 24
            spacing: studioHeader.compact ? 6 : 14
            Text { text: "Daily Dress"; color: window.accent; font.pixelSize: 25; font.weight: Font.Bold }
            Rectangle { visible: !(studioHeader.compact && studio.texturePainting); width: 1; height: 28; color: window.line }
            ColumnLayout {
                visible: !(studioHeader.compact && studio.texturePainting)
                spacing: 1; Layout.maximumWidth: 180
                LabelText { text: studio.wardrobeName; font.weight: Font.DemiBold; elide: Text.ElideRight; width: Math.max(0, parent.width - 21) }
                Caption { text: studio.wardrobeInfo }
            }
            Pill {
                objectName: "resetAllPixels"
                text: "Revert all fixes"
                visible: window.activeWorkspace && studio.editorMode === "pixels" && !studio.texturePainting
                enabled: studio.correctionCount > 0
                onClicked: workspaceLoader.item.resetAllFixes()
            }
            RowLayout {
                id: paintSaveControls
                visible: window.activeWorkspace && studio.texturePainting
                Layout.alignment: Qt.AlignHCenter
                readonly property bool shortcutsEnabled: visible && workspaceLoader.item
                    && !workspaceLoader.item.modalOpen && !undoBoundaryDialog.visible
                    && !closeDraftDialog.visible && !categoryDialog.visible
                Pill {
                    id: savePaint
                    text: "Save"
                    visible: studio.canSavePaintInPlace
                    enabled: studio.hasTextureDraft
                    active: true
                    onClicked: overwritePaintDialog.start()
                    Shortcut {
                        sequence: "Ctrl+S"
                        enabled: paintSaveControls.shortcutsEnabled && savePaint.visible && savePaint.enabled
                        autoRepeat: false
                        onActivated: savePaint.click()
                    }
                }
                Pill {
                    id: savePaintAs
                    text: "Save as new skin"
                    enabled: studio.hasTextureDraft
                    onClicked: skinNameDialog.start("paint")
                    Shortcut {
                        sequence: "Ctrl+Shift+S"
                        enabled: paintSaveControls.shortcutsEnabled && savePaintAs.enabled
                        autoRepeat: false
                        onActivated: savePaintAs.click()
                    }
                }
                Pill { text: "Revert to original"; enabled: studio.hasTextureDraft; onClicked: studio.revertTextureDraft() }
            }
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true
                DragHandler {
                    enabled: window.integratedTitleBar
                    target: null
                    onActiveChanged: if (active) window.startSystemMove()
                }
                TapHandler {
                    enabled: window.integratedTitleBar
                    onDoubleTapped: {
                        if (window.visibility === Window.Maximized) window.showNormal()
                        else window.showMaximized()
                    }
                }
            }
            Caption { text: studio.statusText; color: "#4b826b" }
            Pill { objectName: "studioUndo"; text: "Undo"; enabled: studio.canUndo; onClicked: window.stepHistory(true); SoftTip { text: window.wardrobeOpen && !studio.texturePainting ? "3 or Ctrl+Z" : "Ctrl+Z"; visible: parent.hovered } }
            Pill { objectName: "studioRedo"; text: "Redo"; enabled: studio.canRedo; onClicked: window.stepHistory(false); SoftTip { text: "Ctrl+Y"; visible: parent.hovered } }
            Pill {
                objectName: "toggleWardrobeDock"
                visible: window.wardrobeAvailable
                text: window.wardrobeCollapsed ? "Show wardrobe" : "Hide wardrobe"
                horizontalPadding: 8
                onClicked: {
                    const location = window.currentWardrobeLocation()
                    window.wardrobeCollapsed = !window.wardrobeCollapsed
                    if (window.wardrobeCollapsed) {
                        window.collapsedWardrobeLocation = location
                        if (workspaceLoader.item) workspaceLoader.item.forceActiveFocus()
                    } else if (window.collapsedWardrobeLocation
                               && window.collapsedWardrobeLocation.skin === studio.selectedSkinKey) {
                        window.restoreCarouselOffset(window.collapsedWardrobeLocation)
                    }
                }
            }
        }
        Row {
            visible: window.integratedTitleBar
            anchors.right: parent.right
            anchors.rightMargin: 6
            anchors.verticalCenter: parent.verticalCenter
            Repeater {
                model: [
                    { name: "Minimize", glyph: "−", action: function() { window.showMinimized() } },
                    { name: window.visibility === Window.Maximized ? "Restore" : "Maximize",
                      glyph: window.visibility === Window.Maximized ? "❐" : "□",
                      action: function() {
                          if (window.visibility === Window.Maximized) window.showNormal()
                          else window.showMaximized()
                      } },
                    { name: "Close", glyph: "×", action: function() { window.close() } }
                ]
                Button {
                    id: windowControl
                    required property var modelData
                    objectName: "window" + modelData.name
                    text: modelData.name
                    width: 46; height: 36
                    onClicked: modelData.action()
                    contentItem: Text {
                        text: windowControl.modelData.glyph
                        color: windowControl.hovered && windowControl.text === "Close" ? "#ffffff" : window.ink
                        font.pixelSize: 20
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                    }
                    background: Rectangle {
                        radius: 7
                        color: windowControl.hovered ? (windowControl.text === "Close" ? "#ac4261" : "#eee6f5")
                               : windowControl.visualFocus ? "#eee6f5" : "transparent"
                    }
                }
            }
        }
        Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: window.line }
    }

    Repeater {
        model: window.integratedTitleBar && window.visibility === Window.Windowed
            ? [Qt.LeftEdge, Qt.RightEdge, Qt.TopEdge, Qt.BottomEdge] : []
        MouseArea {
            required property int modelData
            readonly property bool vertical: modelData === Qt.LeftEdge || modelData === Qt.RightEdge
            readonly property real grip: 5
            parent: Overlay.overlay
            width: vertical ? grip : parent.width
            height: vertical ? Math.max(0, parent.height - 2 * grip) : grip
            x: modelData === Qt.RightEdge ? parent.width - width : 0
            y: vertical ? grip : modelData === Qt.BottomEdge ? parent.height - height : 0
            hoverEnabled: true
            readonly property int cornerEdge: mouseX < grip ? Qt.LeftEdge
                : mouseX >= width - grip ? Qt.RightEdge : 0
            cursorShape: vertical ? Qt.SizeHorCursor : !cornerEdge ? Qt.SizeVerCursor
                : (modelData === Qt.TopEdge) === (cornerEdge === Qt.LeftEdge) ? Qt.SizeFDiagCursor : Qt.SizeBDiagCursor
            onPressed: function(mouse) {
                window.startSystemResize(vertical ? modelData : modelData | cornerEdge)
            }
        }
    }

    ColumnLayout {
        anchors.fill: parent; anchors.leftMargin: 20; anchors.rightMargin: 20; anchors.topMargin: 12; anchors.bottomMargin: 12; spacing: 8
        RowLayout {
            Layout.fillWidth: true; Layout.fillHeight: true
            readonly property real stageHeight: window.wardrobeOpen
                ? Math.min(parent.height * window.mainSplit,
                           parent.height - tray.Layout.minimumHeight - mainSplitter.Layout.preferredHeight - 2 * parent.spacing)
                : parent.height
            Layout.preferredHeight: Math.max(0, stageHeight)
            Layout.maximumHeight: Layout.preferredHeight
            spacing: 10
            Item {
                id: stage
                objectName: "stage"
                Layout.fillWidth: true; Layout.fillHeight: true
                clip: true
                Rectangle {
                    objectName: "stageCard"
                    anchors.fill: parent
                    anchors.topMargin: window.activeWorkspace ? 6 : 0
                    anchors.rightMargin: window.activeWorkspace ? 6 : 0
                    radius: 26
                    gradient: Gradient {
                        GradientStop { position: 0; color: "#f3edfc" }
                        GradientStop { position: 1; color: "#faf6ff" }
                    }
                }
                LabelText {
                    anchors.centerIn: parent
                    visible: !workspaceLoader.active
                    text: studio.selectedName
                }
                Loader {
                    id: workspaceLoader
                    anchors.fill: parent; anchors.margins: 12
                    active: studio.editorMode !== ""
                    sourceComponent: studio.editorMode === "eyes" ? eyeWorkspace : pixelWorkspace
                    onLoaded: item.forceActiveFocus()
                }
                EditorClose {
                    objectName: "leaveEyes"
                    visible: studio.editorMode === "eyes" || studio.samplingColor
                    z: 3
                    anchors.top: parent.top
                    anchors.right: parent.right
                }
            }

        }

        MouseArea {
            id: mainSplitter
            objectName: "mainSplitter"
            visible: window.wardrobeOpen
            Layout.fillWidth: true
            Layout.preferredHeight: window.compactControls ? 12 : 16
            cursorShape: Qt.SplitVCursor
            property real startY: 0
            property real startSplit: 0
            onPressed: function(event) {
                startY = mapToItem(window.contentItem, event.x, event.y).y
                startSplit = stage.height / Math.max(1, parent.height)
            }
            onPositionChanged: function(event) {
                if (!pressed) return
                const y = mapToItem(window.contentItem, event.x, event.y).y
                const maximum = (parent.height - tray.Layout.minimumHeight - height - 2 * parent.spacing)
                    / Math.max(1, parent.height)
                const minimum = Math.min(.45, maximum - .08)
                window.mainSplit = Math.max(minimum, Math.min(maximum, startSplit + (y - startY) / Math.max(1, parent.height)))
                window.splitWasDragged = true
                studio.setSplitForMonitor(window.splitMonitorKey, window.mainSplit)
            }
            onDoubleClicked: { window.splitWasDragged = false; studio.clearSplitForMonitor(window.splitMonitorKey); window.refit() }
            Rectangle { anchors.centerIn: parent; width: 58; height: 3; radius: 2; color: parent.containsMouse ? window.accent : "#d8cce2" }
            ToolTip.visible: containsMouse
            ToolTip.text: "Drag to resize · Double-click for Auto fit"
        }
        Rectangle {
            id: tray
            objectName: "wardrobeTray"
            visible: window.wardrobeOpen
            Layout.fillWidth: true; Layout.fillHeight: true; Layout.minimumHeight: 164
            color: "#fffdfb"; radius: 24; border.color: window.line
            ColumnLayout {
                anchors.fill: parent; anchors.topMargin: window.compactControls ? 5 : 10; spacing: 2
                RowLayout {
                    Layout.fillWidth: true; Layout.leftMargin: 18; Layout.rightMargin: 18
                    Layout.preferredHeight: window.compactControls ? 36 : 49
                    Layout.maximumHeight: Layout.preferredHeight
                    spacing: 8
                    WardrobeHistoryButton {
                        back: true
                        enabled: !studio.reviewMode && window.wardrobeBack.length > 0
                        Accessible.name: "Back in wardrobe"
                        onClicked: window.navigateWardrobe(true)
                        SoftTip { text: "Back to previous wardrobe view"; visible: parent.hovered }
                    }
                    WardrobeHistoryButton {
                        enabled: !studio.reviewMode && window.wardrobeForward.length > 0
                        Accessible.name: "Forward in wardrobe"
                        onClicked: window.navigateWardrobe(false)
                        SoftTip { text: "Forward to next wardrobe view"; visible: parent.hovered }
                    }
                    Pill {
                        objectName: "reviewUnsorted"
                        text: studio.reviewMode ? "‹ Back to wardrobe" : "Review Unsorted"
                        active: true; horizontalPadding: 12
                        enabled: window.wardrobeAvailable
                        onClicked: {
                            carousel.cancelFlick()
                            studio.toggleReview()
                            carousel.forceActiveFocus()
                        }
                        SoftTip { text: "Review undecided skins · Approve for game, 1 Favorite, or 2 Remove"; delay: 550; visible: parent.hovered }
                    }
                    Caption {
                        objectName: "reviewProgress"
                        visible: studio.reviewMode
                        text: studio.reviewReviewed + " reviewed · " + studio.reviewRemaining + " left"
                    }
                    ProgressBar {
                        id: reviewMeter
                        visible: studio.reviewMode && studio.reviewReviewed + studio.reviewRemaining > 0
                        Layout.preferredWidth: 88
                        Layout.preferredHeight: 5
                        to: Math.max(1, studio.reviewReviewed + studio.reviewRemaining)
                        value: studio.reviewReviewed
                        padding: 0
                        background: Rectangle { radius: 3; color: "#eee5f6" }
                        contentItem: Item {
                            Rectangle { width: parent.width * reviewMeter.visualPosition; height: parent.height; radius: 3; color: "#a788cb" }
                        }
                    }
                    Item { visible: studio.reviewMode; Layout.fillWidth: true }
                    Item {
                        visible: !studio.reviewMode
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Flickable {
                            anchors.fill: parent
                            anchors.rightMargin: moreButton.visible ? moreButton.width + 6 : 0
                            contentWidth: filterRow.implicitWidth; contentHeight: height
                            clip: true; flickableDirection: Flickable.HorizontalFlick
                            boundsBehavior: Flickable.StopAtBounds
                            ScrollBar.horizontal: ScrollBar { policy: ScrollBar.AsNeeded }
                            RowLayout {
                                id: filterRow
                                spacing: 4
                                TextField {
                                    id: wardrobeSearch
                                    objectName: "wardrobeSearch"
                                    Layout.preferredWidth: window.width < 1150 ? 128 : 184
                                    placeholderTextColor: "#8d8198"; placeholderText: "Search skins…"; selectByMouse: true
                                    onActiveFocusChanged: { if (!activeFocus) window.searchingWardrobe = false }
                                    onTextEdited: {
                                        if (!window.searchingWardrobe) window.rememberWardrobeLocation()
                                        window.searchingWardrobe = true
                                        studio.setSearch(text)
                                    }
                                    background: Rectangle { radius: 15; color: "#f5f1f7"; border.color: parent.activeFocus ? window.accent : "transparent" }
                                }
                                Repeater {
                                    model: ["All", "Game approved", "Favorites", "Unsorted", "Removed",
                                            ...studio.categories.map(item => "tag:" + item.key)]
                                    delegate: Pill {
                                        id: filterButton
                                        required property string modelData
                                        objectName: tagKey ? "wardrobeCategory-" + tagKey : ""
                                        text: tagKey ? studio.categories.find(item => item.key === tagKey)?.name || "" : modelData
                                        horizontalPadding: window.width < 1150 ? 7 : 11
                                        padding: 6
                                        background: Rectangle {
                                            radius: 7
                                            color: filterButton.active ? "#efe8f8" : filterButton.hovered ? "#f7f3fb" : "transparent"
                                            border.color: filterButton.active ? "#dfd2ef" : "transparent"
                                        }
                                        readonly property string statusKey: ({"Game approved":"gameApproved", "Favorites":"favorite", "Unsorted":"unsorted", "Removed":"remove"})[modelData] || ""
                                        readonly property string tagKey: modelData.startsWith("tag:") ? modelData.slice(4) : ""
                                        active: modelData === "All" ? !studio.statusFilter && !studio.tagFilter :
                                            (statusKey !== "" ? studio.statusFilter === statusKey : studio.tagFilter === tagKey)
                                        onClicked: window.changeWardrobeFilter(modelData)
                                        TapHandler {
                                            acceptedButtons: Qt.RightButton
                                            enabled: !!filterButton.tagKey && filterButton.tagKey !== "other"
                                            onTapped: categoryDialog.showEditor(filterButton.tagKey, filterButton.text)
                                        }
                                    }
                                }
                                }
                            }
                        Menu {
                            id: moreCategories
                            parent: moreButton
                            x: moreButton.width - width
                            y: -height - 6
                            background: SoftPopupSurface {}
                            Repeater {
                                model: ["All", "Game approved", "Favorites", "Unsorted", "Removed", ...studio.categories.map(item => "tag:" + item.key)]
                                MenuItem {
                                    required property string modelData
                                    text: modelData.startsWith("tag:") ? studio.categories.find(item => item.key === modelData.slice(4))?.name || "" : modelData
                                    onTriggered: {
                                        window.changeWardrobeFilter(modelData)
                                    }
                                }
                            }
                        }
                        ToolButton {
                            id: moreButton
                            objectName: "wardrobeMore"
                            text: "More"
                            visible: filterRow.implicitWidth > parent.width + 1
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            onClicked: moreCategories.open()
                            background: Rectangle { radius: 9; color: "#fff"; border.color: "#ded4e7" }
                        }
                    }
                    Pill { text: "+ Category"; visible: !studio.reviewMode; onClicked: categoryDialog.showEditor("", "") }
                }
                RowLayout {
                    id: wardrobeActions
                    Layout.fillWidth: true
                    Layout.leftMargin: 18
                    Layout.rightMargin: 18
                    spacing: 4
                    RowLayout {
                        id: wardrobeSetup
                        spacing: 4
                        Pill {
                            objectName: "chooseSkinsFolder"
                            text: "Choose skins folder…"
                            horizontalPadding: 8; padding: 5
                            onClicked: {
                                const previousSource = studio.wardrobeLocation().source
                                studio.chooseSource()
                                if (studio.wardrobeLocation().source !== previousSource) {
                                    window.wardrobeBack = []
                                    window.wardrobeForward = []
                                    wardrobeSearch.clear()
                                }
                            }
                            SoftTip { text: "Pick the folder of skin PNGs to browse and edit"; visible: parent.hovered }
                        }
                        Pill {
                            objectName: "minecraftProfile"
                            text: "Minecraft profile… " + studio.gameSyncName
                            visible: !studio.reviewMode
                            horizontalPadding: 8; padding: 5
                            onClicked: studio.connectGameSync()
                            SoftTip { text: "Choose the Minecraft instance that receives game-approved looks"; visible: parent.hovered }
                        }
                    }
                    Item {
                        Layout.preferredWidth: Math.max(0, (wardrobeActions.width - wardrobeDecisions.implicitWidth) / 2
                            - wardrobeSetup.width - 2 * wardrobeActions.spacing)
                    }
                    RowLayout {
                        id: wardrobeDecisions
                        spacing: 4
                        Caption {
                            text: studio.selectionHeld ? "DECISION · OUTSIDE FILTER" : "DECISION"
                            Layout.rightMargin: 7
                            SoftTip { text: "This skin stays selected until you browse to another skin or change the filter."; visible: studio.selectionHeld && heldHover.hovered }
                            HoverHandler { id: heldHover }
                        }
                        Repeater {
                            model: [["♥ Favorite", "favorite", 1], ["Remove", "remove", 2]]
                            delegate: Pill {
                                required property var modelData
                                text: (studio.reviewMode ? modelData[2] + " · " : "") + modelData[0]
                                active: studio.selectedStatus === modelData[1]
                                enabled: studio.hasSkins && window.wardrobeAvailable
                                onClicked: { window.sortSkin(modelData[1]); carousel.forceActiveFocus() }
                                SoftTip { text: (modelData[1] === "remove" && parent.active ? "Click again to restore · " : "") + "Shortcut: " + modelData[2]; visible: parent.hovered }
                            }
                        }
                        Pill {
                            text: "Unsort"; horizontalPadding: 8
                            visible: !studio.reviewMode && studio.hasSkins && studio.selectedStatus !== "unsorted"
                            enabled: window.wardrobeAvailable
                            onClicked: { window.sortSkin("unsorted"); carousel.forceActiveFocus() }
                            SoftTip { text: "Clear this decision"; visible: parent.hovered }
                        }
                        SoftDialog {
                            id: categoryDialog
                            property string key: ""
                            anchors.centerIn: Overlay.overlay
                            modal: true
                            title: key ? "Rename category" : "New category"
                            function showEditor(categoryKey, name) {
                                key = categoryKey
                                categoryName.text = name
                                categoryError.text = ""
                                open()
                                categoryName.forceActiveFocus()
                                categoryName.selectAll()
                            }
                            function save() {
                                categoryError.text = studio.saveCategory(key, categoryName.text)
                                if (!categoryError.text) close()
                            }
                            ColumnLayout {
                                TextField { id: categoryName; placeholderText: "Category name"; maximumLength: 40; onAccepted: categoryDialog.save() }
                                LabelText { id: categoryError; visible: !!text }
                                Row {
                                    Pill { text: "Cancel"; onClicked: categoryDialog.close() }
                                    Pill { text: "Save"; active: true; onClicked: categoryDialog.save() }
                                }
                            }
                        }
                    }
                    Item { Layout.fillWidth: true }
                }
                Item {
                    id: carouselArea
                    Layout.fillWidth: true; Layout.fillHeight: true
                    clip: true
                    ListView {
                        id: carousel
                        objectName: "carousel"
                        anchors.fill: parent
                        anchors.bottomMargin: 12
                        ScrollBar.horizontal: ScrollBar {
                            id: wardrobeScrollbar
                            objectName: "wardrobeScrollbar"
                            parent: carouselArea
                            orientation: Qt.Horizontal
                            x: 12; y: carouselArea.height - height
                            width: carouselArea.width - 24; height: 12
                            z: 2
                            policy: ScrollBar.AlwaysOn
                            visible: size < 1
                            property var startLocation: null
                            onPressedChanged: {
                                if (pressed) {
                                    carousel.cancelFlick()
                                    startLocation = window.currentWardrobeLocation()
                                } else if (startLocation) {
                                    const before = startLocation
                                    startLocation = null
                                    if (Math.abs(window.currentWardrobeLocation().offset - before.offset) > 1)
                                        window.pushWardrobeLocation(before)
                                }
                            }
                            Accessible.name: "Scroll wardrobe"
                            background: Rectangle { radius: 5; color: "#f1eaf6" }
                            contentItem: Rectangle { radius: 5; color: wardrobeScrollbar.pressed ? "#7957ad" : "#b19ac9" }
                        }
                        orientation: ListView.Horizontal
                        model: studio.wardrobe
                        spacing: 12
                        Component.onCompleted: currentIndex = studio.selectedIndex
                        clip: true
                        focus: true
                        boundsBehavior: Flickable.DragAndOvershootBounds
                        flickDeceleration: 1550
                        maximumFlickVelocity: 2600
                        snapMode: ListView.SnapToItem
                        preferredHighlightBegin: (width - 124) / 2
                        preferredHighlightEnd: (width + 124) / 2
                        highlightRangeMode: ListView.StrictlyEnforceRange
                        highlightMoveDuration: 220
                        highlightResizeDuration: 180
                        cacheBuffer: 150
                        // Filtering can move the ListView's index without user
                        // input. Only let a real gesture change the selection.
                        onCurrentIndexChanged: {
                            if (dragging || flicking) {
                                carousel.forceActiveFocus()
                                studio.selectVisible(currentIndex)
                            }
                        }
                        Keys.forwardTo: studio.texturePainting && workspaceLoader.item ? [workspaceLoader.item] : []
                        Keys.onLeftPressed: { wardrobeCategoryPopup.close(); studio.selectVisible(studio.selectedIndex - 1) }
                        Keys.onRightPressed: { wardrobeCategoryPopup.close(); studio.selectVisible(studio.selectedIndex + 1) }
                        WheelHandler {
                            target: null
                            onWheel: function(event) {
                                const delta = Math.abs(event.angleDelta.y) > Math.abs(event.angleDelta.x) ? event.angleDelta.y : event.angleDelta.x
                                if (delta !== 0) {
                                    wardrobeCategoryPopup.close()
                                    carousel.forceActiveFocus()
                                    studio.selectVisible(studio.selectedIndex + (delta > 0 ? -1 : 1))
                                }
                                event.accepted = true
                            }
                        }
                        delegate: Item {
                            id: card
                            required property int index
                            required property string skinName
                            required property string skinFilename
                            required property string skinStatus
                            required property string category
                            required property string thumbnail
                            required property bool isReference
                            readonly property int bottomInset: window.compactControls ? 4 : 13
                            height: Math.min(220, Math.max(40, carousel.height - (window.compactControls ? 3 : 21)))
                            width: Math.round(height * .75)
                            readonly property real distance: Math.abs(x + width / 2 - carousel.contentX - carousel.width / 2)
                            readonly property real edge: Math.min(1, distance / Math.max(1, carousel.width * .47))
                            readonly property bool selected: index === studio.selectedIndex
                            z: selected ? 2 : 1
                            Item {
                                anchors.fill: parent
                                // Bottom-facing perspective: the middle is LOWER (a shallow U).
                                // Selection lifts only six pixels from that curved baseline.
                                transform: Translate { y: window.compactControls || carouselArea.height < 104 ? 2 : 23 - 16 * card.edge * card.edge - (card.selected ? 6 : 0) - (hover.hovered ? 2 : 0)
                                    Behavior on y { NumberAnimation { duration: 125; easing.type: Easing.OutCubic } }
                                }
                                scale: 1 - .075 * card.edge + (card.selected ? .025 : 0)
                                opacity: 1 - .25 * card.edge
                                Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
                                Rectangle {
                                    x: 2; y: card.selected ? 7 : 4; width: parent.width - 4; height: parent.height - card.bottomInset
                                    radius: 18; color: "#0c79668a"
                                }
                                Rectangle {
                                    anchors.fill: parent; anchors.bottomMargin: card.bottomInset
                                    radius: 17; color: card.selected ? "#faf3ff" : "#ffffff"
                                    Behavior on color { ColorAnimation { duration: 120 } }
                                    border.color: card.selected ? window.accent : "#eee5f2"
                                    border.width: card.selected ? 2 : 1
                                }
                                Image {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    y: 5; width: parent.width * .76; height: Math.max(1, skinCardName.y - y - 2)
                                    source: card.thumbnail; fillMode: Image.PreserveAspectFit
                                    horizontalAlignment: Image.AlignHCenter; verticalAlignment: Image.AlignVCenter
                                    smooth: false; mipmap: false
                                }
                                Text {
                                    id: skinCardName
                                    x: 5; y: card.height - card.bottomInset - height - 3
                                    width: card.width - 10; text: card.skinName
                                    elide: Text.ElideRight; horizontalAlignment: Text.AlignHCenter
                                    color: window.ink; font.pixelSize: Math.max(10, Math.min(12, card.height * .075)); font.weight: Font.DemiBold
                                }
                                Text {
                                    anchors.right: parent.right; anchors.rightMargin: 8; y: 6
                                    text: ({"favorite":"♥", "keep":"✓", "maybe":"?", "remove":"×"})[card.skinStatus] || ""
                                    opacity: text ? 1 : 0
                                    Behavior on opacity { NumberAnimation { duration: 120 } }
                                    color: card.skinStatus === "favorite" ? "#c55b86" : card.skinStatus === "keep" ? "#4b826b" : window.muted
                                    font.pixelSize: Math.max(11, Math.min(17, card.height * .095))
                                }
                                Text { x: 7; y: 5; visible: card.isReference; text: "✦"; color: window.accent; font.pixelSize: Math.max(11, Math.min(16, card.height * .09)) }
                                HoverHandler { id: hover }
                                SoftTip { text: card.skinFilename; delay: 650; visible: hover.hovered && !carousel.moving }
                                TapHandler {
                                    acceptedButtons: Qt.RightButton
                                    onTapped: function(eventPoint) {
                                        const position = card.mapToItem(Overlay.overlay, eventPoint.position)
                                        window.rememberSkinSelection(card.index)
                                        carousel.forceActiveFocus()
                                        studio.selectVisible(card.index)
                                        wardrobeCategoryPopup.openForSkin(position)
                                    }
                                }
                                TapHandler {
                                    onTapped: {
                                        window.rememberSkinSelection(card.index)
                                        carousel.forceActiveFocus()
                                        studio.selectVisible(card.index)
                                    }
                                }
                            }
                        }
                    }
                    Caption {
                        visible: !studio.hasSkins; anchors.centerIn: parent
                        text: studio.reviewMode ? studio.selectedName : "No matches. Try another filter or choose a skins folder."
                    }
                }
            }
        }
    }
}
