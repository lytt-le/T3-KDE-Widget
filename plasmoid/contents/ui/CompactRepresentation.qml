import QtQuick
import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore
import org.kde.kirigami as Kirigami

MouseArea {
    id: compact

    // A 1 px marker at the end of the panel nearest this icon. The popup lines
    // up with it instead of the icon, and Plasma's screen clamping then pushes
    // the popup flush against that screen edge.
    readonly property Item edgeAnchor: anchorItem

    readonly property bool vertical: Plasmoid.formFactor === PlasmaCore.Types.Vertical
    property bool wasExpanded: false

    hoverEnabled: true
    acceptedButtons: Qt.LeftButton

    onPressed: wasExpanded = root.expanded
    onClicked: root.expanded = !wasExpanded

    Kirigami.Icon {
        anchors.fill: parent
        source: Plasmoid.icon
        active: compact.containsMouse
    }

    Item {
        id: anchorItem
        width: compact.vertical ? compact.width : 1
        height: compact.vertical ? 1 : compact.height
        x: 0
        y: 0

        function place() {
            var win = compact.Window.window;
            if (!win) {
                return;
            }
            var origin = compact.mapToItem(null, 0, 0);
            if (compact.vertical) {
                var toBottom = origin.y + compact.height / 2 > win.height / 2;
                x = 0;
                y = toBottom ? win.height - origin.y - 1 : -origin.y;
            } else {
                var toRight = origin.x + compact.width / 2 > win.width / 2;
                y = 0;
                x = toRight ? win.width - origin.x - 1 : -origin.x;
            }
        }
    }

    // The icon moves when panel widgets are added, removed or reordered.
    onXChanged: anchorItem.place()
    onYChanged: anchorItem.place()
    onWidthChanged: anchorItem.place()
    onHeightChanged: anchorItem.place()
    Connections {
        target: compact.Window.window
        function onWidthChanged() { anchorItem.place(); }
        function onHeightChanged() { anchorItem.place(); }
    }
    Component.onCompleted: anchorItem.place()
}
