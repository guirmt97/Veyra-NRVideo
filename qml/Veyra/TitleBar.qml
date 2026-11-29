// The fixed title bar (2026-11-27): replaces the drop-down TopDock capsule on the
// windowed pages (首页 / 专业 / 节点 / 导出 / 设置), so page switching and the window
// controls are always in view instead of floating over the content.
//
// Main.qml shows it on the windowed pages, where the pages sit below the bar and
// Main.videoRect() moves the native video window by the same height. In fullscreen
// it slides in over the picture with the playback bar (2026-11-28), replacing the
// drop-down capsule.
//
// Layout: logo + name, labelled page tabs, a drag area (move / double-click to
// maximize, like a Windows caption), the engine lamp, then Windows-style
// minimize / maximize / close buttons the full bar height.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: barRoot
    z: 40
    implicitHeight: Theme.titleBarHeight
    color: Theme.shade(0, 0, 0, 0.28)

    required property string currentPage
    property bool maximized: false
    signal requestPage(string page)
    signal requestMinimize()
    signal requestMaximize()
    signal requestClose()
    signal requestMove()
    // Fullscreen (2026-11-28): the bar slides in over the picture instead of the old
    // capsule. Main.qml sets videoCover then, so the native video window leaves a
    // hole for it (main.cpp collectCovers reads this property).
    property bool videoCover: false
    readonly property bool hovered: barHover.hovered
    // The eye that brings the hidden playback bar back (was on the capsule).
    property bool pillToggleVisible: false
    property bool pillHidden: false
    signal requestTogglePill()
    // The controller-mapping panel (upstream 2.2.2 put its button on the capsule).
    property bool controllerPanelAvailable: false
    property bool controllerPanelOpen: false
    signal requestControllerPanel()
    HoverHandler { id: barHover }

    // Same pages, order and labels as the capsule (TopDock.items), plus 首页.
    readonly property var items: [
        { id: "home", icon: "home", label: qsTr("首页") },
        { id: "pro",  icon: "sliders", label: qsTr("专业模式") },
        { id: "exp",  icon: "upload", label: qsTr("导出") },
        { id: "set",  icon: "settings", label: qsTr("设置") }
    ]

    // Hairline under the bar.
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 1
        color: Theme.stroke
    }

    // The empty part of the bar behaves like a window caption. It sits under the
    // controls, which take their own presses first.
    Item {
        anchors.fill: parent
        DragHandler { target: null; onActiveChanged: if (active) barRoot.requestMove() }
        TapHandler { onDoubleTapped: barRoot.requestMaximize() }
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 10
        spacing: 0

        // Logo and name: back to 首页, as the capsule's logo does.
        Item {
            Layout.fillHeight: true
            implicitWidth: brand.implicitWidth + 16
            Rectangle {
                anchors.fill: parent
                anchors.topMargin: 6
                anchors.bottomMargin: 6
                radius: 8
                color: brandHover.hovered ? Qt.rgba(1, 1, 1, 0.06) : "transparent"
                Behavior on color { ColorAnimation { duration: Theme.d(Theme.durFast) } }
            }
            Row {
                id: brand
                anchors.centerIn: parent
                spacing: 8
                Image {
                    anchors.verticalCenter: parent.verticalCenter
                    source: Theme.logoImage
                    sourceSize.width: 20
                    fillMode: Image.PreserveAspectFit
                }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Veyra"
                    color: Theme.t1
                    font.family: Theme.fontUi
                    font.pixelSize: 13
                    font.weight: Font.DemiBold; font.variableAxes: Theme.axesDemiBold
                }
            }
            HoverHandler { id: brandHover; cursorShape: Qt.PointingHandCursor }
            TapHandler { onTapped: barRoot.requestPage("home") }
        }

        Rectangle { implicitWidth: 1; implicitHeight: 16; color: Theme.stroke2; Layout.leftMargin: 6; Layout.rightMargin: 6 }

        // Page tabs: icon + label; the current one sits on a raised chip.
        Repeater {
            model: barRoot.items
            delegate: Item {
                id: tab
                required property var modelData
                readonly property bool current: barRoot.currentPage === modelData.id
                objectName: "titlebar-" + modelData.id
                Layout.fillHeight: true
                implicitWidth: tabRow.implicitWidth + 22
                Rectangle {
                    anchors.fill: parent
                    anchors.topMargin: 6
                    anchors.bottomMargin: 6
                    radius: 8
                    color: tab.current ? Theme.card3 : tabHover.hovered ? Qt.rgba(1, 1, 1, 0.05) : "transparent"
                    border.width: tab.current ? 1 : 0
                    border.color: Theme.stroke2
                    Behavior on color { ColorAnimation { duration: Theme.d(Theme.durFast) } }
                }
                Row {
                    id: tabRow
                    anchors.centerIn: parent
                    spacing: 7
                    VIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        name: tab.modelData.icon
                        size: 14
                        color: tab.current ? Theme.t1 : Theme.t2
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: tab.modelData.label
                        color: tab.current || tabHover.hovered ? Theme.t1 : Theme.t2
                        font.family: Theme.fontUi
                        font.pixelSize: Theme.fsBody
                        font.weight: tab.current ? Font.DemiBold : Font.Medium
                        font.variableAxes: tab.current ? Theme.axesDemiBold : Theme.axesMedium
                    }
                }
                // A running export marks its tab, as on the capsule.
                VDot {
                    visible: tab.modelData.id === "exp" && veyra.exportRunning
                    warn: true
                    x: tab.width - width - 6
                    y: 9
                    width: 6; height: 6; radius: 3
                }
                HoverHandler { id: tabHover; cursorShape: Qt.PointingHandCursor }
                TapHandler { onTapped: barRoot.requestPage(tab.modelData.id) }
            }
        }

        // Drag area.
        Item { Layout.fillWidth: true; Layout.fillHeight: true }

        ControllerPanelButton {
            objectName: "controller-panel-titlebar"
            visible: barRoot.controllerPanelAvailable
            Layout.alignment: Qt.AlignVCenter
            Layout.rightMargin: 4
            icon: true
            iconName: "gamepad"
            ghost: !barRoot.controllerPanelOpen
            tip: qsTr("手柄映射")
            onClicked: barRoot.requestControllerPanel()
        }

        Item {
            objectName: "titlebar-pill-toggle"
            visible: barRoot.pillToggleVisible
            implicitWidth: 40
            Layout.fillHeight: true
            Rectangle {
                anchors.fill: parent
                anchors.topMargin: 6
                anchors.bottomMargin: 6
                radius: 8
                color: pillHover.hovered ? Qt.rgba(1, 1, 1, 0.06) : "transparent"
                Behavior on color { ColorAnimation { duration: Theme.d(Theme.durFast) } }
            }
            VIcon {
                anchors.centerIn: parent
                name: barRoot.pillHidden ? "eye" : "eyeoff"
                size: 15
                color: pillHover.hovered ? Theme.t1 : Theme.t2
            }
            HoverHandler { id: pillHover; cursorShape: Qt.PointingHandCursor }
            TapHandler { onTapped: barRoot.requestTogglePill() }
            ToolTip.visible: pillHover.hovered
            ToolTip.delay: 400
            ToolTip.text: barRoot.pillHidden ? qsTr("显示播放条") : qsTr("隐藏播放条")
        }

        // The engine-running lamp, lit only when the engine reports running.
        Item {
            implicitWidth: 28
            Layout.fillHeight: true
            VDot { anchors.centerIn: parent; off: !veyra.running; warn: veyra.captureRecovering }
            HoverHandler { id: lampHover }
            ToolTip.visible: lampHover.hovered
            ToolTip.delay: 400
            ToolTip.text: veyra.running ? qsTr("引擎运行中") : qsTr("引擎未运行")
        }

        // Window controls, Windows caption-button style: full bar height, red close.
        Repeater {
            model: [
                { id: "min", icon: "minus", tip: qsTr("最小化") },
                { id: "max", icon: "max", tip: barRoot.maximized ? qsTr("还原", "window") : qsTr("最大化") },
                { id: "close", icon: "x", tip: qsTr("关闭") }
            ]
            delegate: Rectangle {
                id: wbtn
                required property var modelData
                objectName: "titlebar-window-" + modelData.id
                Layout.fillHeight: true
                implicitWidth: 46
                color: whover.hovered ? (modelData.id === "close" ? "#C42B1C" : Qt.rgba(1, 1, 1, 0.07)) : "transparent"
                Behavior on color { ColorAnimation { duration: Theme.d(Theme.durFast) } }
                VIcon {
                    anchors.centerIn: parent
                    name: wbtn.modelData.icon
                    size: 13
                    color: whover.hovered && wbtn.modelData.id === "close" ? "#FFFFFF" : Theme.t2
                }
                HoverHandler { id: whover }
                TapHandler {
                    onTapped: {
                        if (wbtn.modelData.id === "min") barRoot.requestMinimize()
                        else if (wbtn.modelData.id === "max") barRoot.requestMaximize()
                        else barRoot.requestClose()
                    }
                }
                ToolTip.visible: whover.hovered
                ToolTip.delay: 600
                ToolTip.text: modelData.tip
            }
        }
    }
}
