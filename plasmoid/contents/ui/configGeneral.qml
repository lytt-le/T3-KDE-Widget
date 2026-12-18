import QtQuick
import QtQuick.Controls as QQC2
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    property alias cfg_serverUrl: serverField.text
    property alias cfg_t3Command: t3Field.text
    property alias cfg_autoStart: autoStartBox.checked
    property alias cfg_popupWidth: widthBox.value
    property alias cfg_popupHeight: heightBox.value
    property alias cfg_zoom: zoomBox.value
    property alias cfg_keepOpen: keepOpenBox.checked
    property alias cfg_snapToEdge: snapBox.checked
    property alias cfg_unloadAfterMinutes: unloadBox.value

    Kirigami.FormLayout {
        QQC2.SpinBox {
            id: widthBox
            Kirigami.FormData.label: i18n("Popup width:")
            from: 0
            to: 120
            textFromValue: function (value) { return value === 0 ? i18n("Automatic") : i18n("%1 units", value); }
            valueFromText: function (text) { return parseInt(text) || 0; }
        }

        QQC2.SpinBox {
            id: heightBox
            Kirigami.FormData.label: i18n("Popup height:")
            from: 0
            to: 90
            textFromValue: function (value) { return value === 0 ? i18n("Automatic") : i18n("%1 units", value); }
            valueFromText: function (text) { return parseInt(text) || 0; }
        }

        QQC2.SpinBox {
            id: zoomBox
            Kirigami.FormData.label: i18n("Zoom:")
            from: 50
            to: 200
            stepSize: 5
            textFromValue: function (value) { return value + "%"; }
            valueFromText: function (text) { return parseInt(text); }
        }

        QQC2.CheckBox {
            id: snapBox
            text: i18n("Open against the nearest screen edge")
        }

        QQC2.CheckBox {
            id: keepOpenBox
            text: i18n("Keep open when clicking elsewhere")
        }

        QQC2.CheckBox {
            id: autoStartBox
            text: i18n("Start T3 in the background when it isn't running")
        }

        QQC2.SpinBox {
            id: unloadBox
            Kirigami.FormData.label: i18n("Free memory after closed for:")
            from: 0
            to: 240
            textFromValue: function (value) {
                return value === 0 ? i18n("Never") : i18np("%1 minute", "%1 minutes", value);
            }
            valueFromText: function (text) { return parseInt(text) || 0; }
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
        }

        QQC2.TextField {
            id: serverField
            Kirigami.FormData.label: i18n("Server:")
            placeholderText: i18n("Automatic (the running T3 Code app)")
        }

        QQC2.TextField {
            id: t3Field
            Kirigami.FormData.label: i18n("t3 command:")
        }

    }
}
