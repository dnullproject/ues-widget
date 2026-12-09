import Toybox.Application;
import Toybox.Background;
import Toybox.Lang;
import Toybox.System;
import Toybox.Time;
import Toybox.WatchUi;

(:background)
class AuroraApp extends Application.AppBase {
    function initialize() {
        AppBase.initialize();
    }

    // Registered only when missing: re-registering would push the next run back.
    function onStart(state as Dictionary?) as Void {
        if (Background.getTemporalEventRegisteredTime() == null) {
            Background.registerForTemporalEvent(new Time.Duration(300));
        }
    }

    (:typecheck(disableBackgroundCheck))
    function getInitialView() as [Views] or [Views, InputDelegates] {
        return [new AuroraView()];
    }

    // A Dictionary is the face JSON (HTTP 200), a Number is the error code (-104: phone not connected).
    function onBackgroundData(data as Application.PersistableType) as Void {
        if (data instanceof Dictionary) {
            Application.Storage.setValue("wf", data);
            Application.Storage.setValue("wfAt", Time.now().value());
            Application.Storage.setValue("wfCode", 200);
        } else if (data instanceof Number) {
            Application.Storage.setValue("wfCode", data);
        }
        WatchUi.requestUpdate();
    }

    function getServiceDelegate() as [ServiceDelegate] {
        return [new FaceBg()];
    }
}
