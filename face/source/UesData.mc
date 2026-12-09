import Toybox.Application;
import Toybox.Lang;
import Toybox.System;
import Toybox.Time;

const UES_NONE = 0; // never fetched
const UES_OK = 1; // last fetch succeeded <= 15 min ago
const UES_STALE = 2; // phone is there but UES does not answer (or the data is old)
const UES_PHONE = 3; // phone not connected

// Reader of what the background service stored (Application.Storage "wf", "wfAt", "wfCode"); see FaceBg / AuroraApp.
class UesData {
    var data as Dictionary? = null;
    var state as Number = UES_NONE;
    var age as Number = 0; // minutes since the last good fetch

    function refresh() as Void {
        var d = Application.Storage.getValue("wf");
        var at = Application.Storage.getValue("wfAt");
        var code = Application.Storage.getValue("wfCode");
        if (!(d instanceof Dictionary) || !(at instanceof Number)) {
            data = null;
            state = UES_NONE;
            return;
        }
        data = d as Dictionary;
        age = (Time.now().value() - (at as Number)) / 60;
        if (age < 0) {
            age = 0;
        }
        if (code == 200 && age <= 15) {
            state = UES_OK;
        } else if (code == -104 || !System.getDeviceSettings().phoneConnected) {
            state = UES_PHONE;
        } else {
            state = UES_STALE;
        }
    }
}
