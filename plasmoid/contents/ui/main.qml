import QtQuick
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasma5support as P5Support
import org.kde.kirigami as Kirigami

PlasmoidItem {
    id: root

    // "searching" -> "offline" | "ready"; "starting" while the background
    // server boots; "pairing" while a token is minted.
    property string state_: "searching"
    // Who owns the T3 home: "app" (desktop app), "headless" (our background
    // server), or "none".
    property string serverOwner: "none"
    // After a failed start, the background server isn't tried again until the
    // popup is reopened, so a failing start doesn't loop.
    property bool startTried: false
    property string serverUrl: ""
    property string errorText: ""
    // Pairing is attempted once per load of the app; a second failure in a row
    // is shown to the user instead of looping.
    property bool pairTried: false
    // True once the page has been destroyed to free memory; the next open
    // rebuilds it at lastUrl.
    property bool unloaded: false
    property string lastUrl: ""

    Plasmoid.icon: "t3-code-x86_64"
    toolTipMainText: i18n("T3 Code")
    toolTipSubText: state_ === "offline" ? i18n("T3 Code is not running")
        : serverOwner === "headless" ? i18n("Running in the background")
        : i18n("Projects and threads")

    hideOnWindowDeactivate: !Plasmoid.configuration.keepOpen

    switchWidth: Kirigami.Units.gridUnit * 20
    switchHeight: Kirigami.Units.gridUnit * 15

    // ---- shell commands -------------------------------------------------

    property var pending: ({})

    P5Support.DataSource {
        id: runner
        engine: "executable"
        connectedSources: []
        onNewData: function (source, data) {
            disconnectSource(source);
            var cb = root.pending[source];
            delete root.pending[source];
            if (cb) {
                cb(data["exit code"], data["stdout"] || "", data["stderr"] || "");
            }
        }
    }

    function run(cmd, cb) {
        // The executable engine dedupes identical sources; a nonce keeps
        // repeated commands (retries) from being swallowed.
        var source = cmd + " #" + Date.now() + Math.random();
        pending[source] = cb;
        runner.connectSource(source);
    }

    function shellPath(p) {
        p = String(p).trim();
        if (p.indexOf("~/") === 0) {
            return "\"$HOME\"" + shellQuote(p.slice(1));
        }
        return shellQuote(p);
    }

    function shellQuote(s) {
        return "'" + String(s).replace(/'/g, "'\\''") + "'";
    }

    // The helper that runs and stops the background server (contents/code).
    function helper(args) {
        var script = Qt.resolvedUrl("../code/t3mini.py").toString().replace("file://", "");
        return "T3MINI_T3=" + shellPath(Plasmoid.configuration.t3Command)
            + " python3 -I " + shellQuote(script) + " " + args;
    }

    // ---- finding the server ---------------------------------------------

    function discover() {
        errorText = "";
        var configured = Plasmoid.configuration.serverUrl.trim();
        if (configured !== "") {
            probe(configured.replace(/\/+$/, ""));
            return;
        }
        run(helper("status"), function (code, out) {
            var info = null;
            try {
                info = JSON.parse(out);
            } catch (e) {
                info = null;
            }
            if (!info) {
                state_ = "offline";
                errorText = i18n("Couldn't check for a T3 server: %1", out.trim() || i18n("no output"));
                return;
            }
            serverOwner = info.owner;
            if (info.up) {
                probe(info.origin);
            } else if (info.owner === "none" && root.expanded && Plasmoid.configuration.autoStart && !startTried) {
                startBackground();
            } else if (state_ !== "starting") {
                state_ = "offline";
            }
        });
    }

    function refreshOwner() {
        run(helper("status"), function (code, out) {
            try {
                serverOwner = JSON.parse(out).owner;
            } catch (e) {
                // Keep the last known owner.
            }
        });
    }

    function startBackground() {
        startTried = true;
        state_ = "starting";
        run(helper("start") + " 2>&1", function (code, out) {
            state_ = "searching";
            if (code !== 0) {
                state_ = "offline";
                errorText = i18n("The background server didn't start. Details are in ~/.local/state/t3mini/t3mini.log.");
                return;
            }
            // Only a failed start blocks another try; a server that started
            // and later went away may be restarted.
            startTried = false;
            discover();
        });
    }

    function stopBackground() {
        // Asks (in a dialog) before interrupting running threads.
        run(helper("stop") + " >/dev/null 2>&1", function () {
            refreshOwner();
        });
    }

    // Calls cb(true) if a T3 server answers at origin.
    function checkUp(origin, cb) {
        var xhr = new XMLHttpRequest();
        xhr.timeout = 3000;
        xhr.onreadystatechange = function () {
            if (xhr.readyState === XMLHttpRequest.DONE) {
                cb(xhr.status === 200);
            }
        };
        xhr.open("GET", origin + "/api/auth/session");
        xhr.send();
    }

    function probe(origin) {
        checkUp(origin, function (up) {
            if (!up) {
                state_ = "offline";
                return;
            }
            var changed = serverUrl !== origin;
            var wasDown = state_ !== "ready";
            serverUrl = origin;
            state_ = "ready";
            if (changed) {
                pairTried = false;
            }
            if (wasDown) {
                // The page may be showing an error or a dead connection from
                // before; reload it now that a server answers.
                serverBack();
            }
        });
    }

    // Something failed: find out whether T3 is still there, and start the
    // background server if nothing owns the T3 home.
    function recover() {
        errorText = "";
        pairTried = false;
        state_ = "searching";
        discover();
    }

    // When the popup opens, and every few seconds while it is open, make sure
    // the server is still there: closing the T3 app takes its server with it.
    function checkHealth() {
        if (state_ !== "ready" || serverUrl === "") {
            return;
        }
        checkUp(serverUrl, function (up) {
            if (!up && state_ === "ready") {
                recover();
            }
        });
    }

    Timer {
        interval: 5000
        repeat: true
        running: root.expanded && root.state_ === "ready"
        onTriggered: root.checkHealth()
    }

    // ---- pairing --------------------------------------------------------

    function pair(view) {
        // A page that can't find its session may simply have lost its server.
        checkUp(serverUrl, function (up) {
            if (up) {
                pairNow(view);
            } else {
                recover();
            }
        });
    }

    function pairNow(view) {
        if (pairTried) {
            errorText = i18n("Could not sign in to T3 Code. Use “Pair Again” from the widget's right-click menu.");
            return;
        }
        pairTried = true;
        state_ = "pairing";
        var cmd = shellPath(Plasmoid.configuration.t3Command)
            + " auth pairing create --ttl 2m --label 'Plasma widget' --json --base-url "
            + shellQuote(serverUrl) + " 2>&1";
        run(cmd, function (code, out) {
            var link = "";
            try {
                link = JSON.parse(out.slice(out.indexOf("{"))).pairUrl || "";
            } catch (e) {
                link = "";
            }
            state_ = "ready";
            if (code !== 0 || link === "") {
                errorText = i18n("Pairing failed: %1", out.trim().split("\n").pop() || i18n("no output"));
                return;
            }
            // The app may already sit on /pair (routed client-side), and a
            // URL differing only in its #fragment would not reload it; the
            // query forces a real load that reads the token.
            view.url = link.replace("#", (link.indexOf("?") === -1 ? "?" : "&") + "w=" + Date.now() + "#");
        });
    }

    // Opens the desktop app, first handing the T3 home over from the
    // background server (asking before interrupting running threads). The
    // page reconnects to the app's server on its own: same port, same home.
    function launchT3() {
        root.expanded = false;
        run("setsid " + helper("open") + " >/dev/null 2>&1 &", function () {});
    }

    Timer {
        // Keeps the owner (and so the menu and tooltip) current when the app
        // is opened or closed elsewhere.
        interval: 20000
        repeat: true
        running: true
        onTriggered: root.refreshOwner()
    }

    Timer {
        // While the popup is open and T3 is down, keep checking so it lights
        // up as soon as the app finishes starting.
        id: launchPoll
        interval: 2500
        repeat: true
        running: root.expanded && (root.state_ === "offline" || root.state_ === "searching") && root.errorText === ""
        onTriggered: root.discover()
    }

    Component.onCompleted: discover()

    onExpandedChanged: {
        if (root.expanded) {
            unloaded = false;
            if (state_ !== "ready") {
                discover();
            } else {
                checkHealth();
            }
        } else {
            startTried = false;
        }
    }

    function freeMemory() {
        root.expanded = false;
        unloaded = true;
    }

    Timer {
        // Frees the page once the popup has stayed closed this long.
        id: unloadTimer
        interval: Math.max(1, Plasmoid.configuration.unloadAfterMinutes) * 60000
        running: !root.expanded && !root.unloaded && Plasmoid.configuration.unloadAfterMinutes > 0
        onTriggered: root.unloaded = true
    }

    Plasmoid.contextualActions: [
        PlasmaCore.Action {
            text: i18n("Reload")
            icon.name: "view-refresh"
            onTriggered: {
                root.pairTried = false;
                root.reloadRequested();
            }
        },
        PlasmaCore.Action {
            text: i18n("Pair Again")
            icon.name: "network-connect"
            onTriggered: {
                root.pairTried = false;
                root.repairRequested();
            }
        },
        PlasmaCore.Action {
            text: i18n("Close and Free Memory")
            icon.name: "edit-clear-history"
            enabled: !root.unloaded
            onTriggered: root.freeMemory()
        },
        PlasmaCore.Action {
            text: i18n("Keep Open")
            icon.name: "window-pin"
            checkable: true
            checked: Plasmoid.configuration.keepOpen
            onTriggered: Plasmoid.configuration.keepOpen = checked
        },
        PlasmaCore.Action {
            text: i18n("Open T3 Code App")
            icon.name: "t3-code-x86_64"
            onTriggered: root.launchT3()
        },
        PlasmaCore.Action {
            text: i18n("Stop Background Server")
            icon.name: "process-stop"
            visible: root.serverOwner === "headless"
            onTriggered: root.stopBackground()
        }
    ]

    signal reloadRequested()
    signal serverBack()
    signal repairRequested()

    compactRepresentation: CompactRepresentation {}
    fullRepresentation: FullRepresentation {}
}
