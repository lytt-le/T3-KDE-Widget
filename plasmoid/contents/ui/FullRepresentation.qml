import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import QtWebEngine
import org.kde.plasma.plasmoid
import org.kde.plasma.components as PlasmaComponents
import org.kde.kirigami as Kirigami

Item {
    id: full

    // Automatic size (a setting of 0) is phone-shaped: three quarters of the
    // height of the screen the panel is on, and 47% of that wide. T3 uses its
    // mobile layout there.
    readonly property real screenHeight: Plasmoid.containment && Plasmoid.containment.screenGeometry.height > 0
        ? Plasmoid.containment.screenGeometry.height : Screen.height
    readonly property real autoHeight: Math.round(screenHeight * 0.75)

    Layout.preferredWidth: Plasmoid.configuration.popupWidth > 0
        ? Kirigami.Units.gridUnit * Plasmoid.configuration.popupWidth
        : Math.round(autoHeight * 0.47)
    Layout.preferredHeight: Plasmoid.configuration.popupHeight > 0
        ? Kirigami.Units.gridUnit * Plasmoid.configuration.popupHeight
        : autoHeight
    Layout.minimumWidth: Kirigami.Units.gridUnit * 12
    Layout.minimumHeight: Kirigami.Units.gridUnit * 12

    // Cookies (the T3 browser session) and local storage live in this
    // profile, under ~/.local/share/plasmashell/QtWebEngine/t3mini, so the
    // widget stays signed in across Plasma restarts.
    WebEngineProfile {
        id: t3Profile
        storageName: "t3mini"
        offTheRecord: false
        persistentCookiesPolicy: WebEngineProfile.ForcePersistentCookies
        httpCacheType: WebEngineProfile.DiskHttpCache
    }

    function sameOrigin(u) {
        return String(u).indexOf(root.serverUrl + "/") === 0 || String(u) === root.serverUrl;
    }

    // Ask the page itself whether its cookie gives it a session. A synchronous
    // request keeps the answer inside one runJavaScript call.
    readonly property string sessionProbe:
        "(function(){try{var x=new XMLHttpRequest();x.open('GET','/api/auth/session',false);" +
        "x.withCredentials=true;x.send();return JSON.parse(x.responseText).authenticated===true;}" +
        "catch(e){return null;}})()"

    // The page lives in a Loader so the widget can destroy it to hand back
    // the renderer's memory (a couple of hundred MB) and rebuild it on the
    // next open. T3 keeps all thread state on its server, so nothing is lost.
    readonly property var view: viewLoader.item

    Loader {
        id: viewLoader
        anchors.fill: parent
        active: !root.unloaded
        visible: root.state_ === "ready" && root.errorText === ""
        sourceComponent: pageComponent
        onLoaded: full.loadServer()
    }

    Component {
        id: pageComponent

        WebEngineView {
            id: view
            profile: t3Profile
            zoomFactor: Plasmoid.configuration.zoom / 100
            backgroundColor: Kirigami.Theme.backgroundColor
            settings.javascriptCanAccessClipboard: true
            settings.javascriptCanPaste: true
            settings.localStorageEnabled: true
            settings.focusOnNavigationEnabled: true

            onLoadingChanged: function (info) {
                if (info.status !== WebEngineView.LoadSucceededStatus) {
                    if (info.status === WebEngineView.LoadFailedStatus && !info.url.toString().startsWith("about:")) {
                        root.recover();
                    }
                    return;
                }
                if (info.url.toString().indexOf("/pair") !== -1) {
                    return;
                }
                view.runJavaScript(full.sessionProbe, function (authenticated) {
                    if (authenticated === false) {
                        root.pair(view);
                    } else if (authenticated === true) {
                        root.pairTried = false;
                        root.errorText = "";
                    }
                });
            }

            // Links leaving T3 (docs, PRs, previews on other ports) open in the
            // normal browser rather than inside the popup.
            onNavigationRequested: function (request) {
                if (request.navigationType === WebEngineNavigationRequest.LinkClickedNavigation
                        && request.isMainFrame && !full.sameOrigin(request.url)) {
                    request.reject();
                    Qt.openUrlExternally(request.url);
                }
            }

            onNewWindowRequested: function (request) {
                Qt.openUrlExternally(request.requestedUrl);
            }

            onPermissionRequested: function (permission) {
                if (!full.sameOrigin(permission.origin)) {
                    permission.deny();
                    return;
                }
                switch (permission.permissionType) {
                case WebEnginePermission.PermissionType.ClipboardReadWrite:
                case WebEnginePermission.PermissionType.Notifications:
                case WebEnginePermission.PermissionType.MediaAudioCapture:
                    permission.grant();
                    break;
                default:
                    permission.deny();
                }
            }

            // Remember where the user was, so a rebuilt page reopens the same
            // thread instead of the start screen.
            onUrlChanged: {
                var u = url.toString();
                if (full.sameOrigin(u) && u.indexOf("/pair") === -1) {
                    root.lastUrl = u;
                }
            }
        }
    }

    // Lines the popup up with a marker at the panel's end instead of the
    // icon, so it opens flush against the nearest screen edge.
    function snapToEdge() {
        var win = full.Window.window;
        var compact = root.compactRepresentationItem;
        if (!Plasmoid.configuration.snapToEdge || !win || !compact || !compact.edgeAnchor
                || win.visualParent === undefined) {
            return;
        }
        compact.edgeAnchor.place();
        win.visualParent = compact.edgeAnchor;
    }

    Window.onWindowChanged: snapToEdge()

    function loadServer() {
        if (!view || root.serverUrl === "" || sameOrigin(view.url)) {
            return;
        }
        view.url = sameOrigin(root.lastUrl) ? root.lastUrl : root.serverUrl + "/";
    }

    Connections {
        target: root
        function onServerUrlChanged() { full.loadServer(); }
        function onServerBack() {
            if (view && root.serverUrl !== "") {
                view.url = full.sameOrigin(root.lastUrl) ? root.lastUrl : root.serverUrl + "/";
            }
        }
        function onReloadRequested() {
            root.errorText = "";
            if (root.serverUrl === "") {
                root.discover();
            } else if (view) {
                view.url = root.serverUrl + "/";
            }
        }
        function onRepairRequested() {
            root.errorText = "";
            if (root.serverUrl !== "" && view) {
                root.pair(view);
            }
        }
        function onExpandedChanged() {
            if (root.expanded) {
                full.snapToEdge();
            }
            if (root.expanded && view) {
                view.forceActiveFocus();
            }
        }
    }


    PlasmaComponents.BusyIndicator {
        anchors.centerIn: parent
        visible: root.state_ === "searching" || root.state_ === "pairing" || root.state_ === "starting"
            || (root.state_ === "ready" && (!view || (view.loading && view.loadProgress < 30)))
        running: visible
    }

    PlasmaComponents.Label {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.verticalCenter
        anchors.topMargin: Kirigami.Units.gridUnit * 2
        visible: root.state_ === "starting"
        text: i18n("Starting T3 in the background…")
        opacity: 0.7
    }

    Kirigami.PlaceholderMessage {
        anchors.centerIn: parent
        width: parent.width - Kirigami.Units.gridUnit * 4
        visible: root.state_ === "offline"
        icon.name: "t3-code-x86_64"
        text: i18n("T3 Code isn't running")
        explanation: root.errorText !== "" ? root.errorText
            : i18n("Start T3's server in the background to use it here, or open the app.")
        helpfulAction: Kirigami.Action {
            text: i18n("Start in Background")
            icon.name: "media-playback-start"
            onTriggered: {
                root.errorText = "";
                root.startBackground();
            }
        }
    }

    PlasmaComponents.Button {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Kirigami.Units.gridUnit * 2
        visible: root.state_ === "offline"
        text: i18n("Open T3 Code App")
        icon.name: "t3-code-x86_64"
        onClicked: root.launchT3()
    }

    Kirigami.PlaceholderMessage {
        anchors.centerIn: parent
        width: parent.width - Kirigami.Units.gridUnit * 4
        visible: root.state_ === "ready" && root.errorText !== ""
        icon.name: "dialog-error"
        text: i18n("Couldn't connect")
        explanation: root.errorText
        // Checks for the server again (starting the background one if T3 is
        // closed) and reloads; signing in again follows if it's still needed.
        helpfulAction: Kirigami.Action {
            text: i18n("Retry")
            icon.name: "view-refresh"
            onTriggered: root.recover()
        }
    }
}
