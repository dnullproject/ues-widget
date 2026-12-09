import Toybox.Application;
import Toybox.Background;
import Toybox.Communications;
import Toybox.Lang;
import Toybox.System;

// Every 5 min: GET /api/watch/face and hand the JSON (or the error code) to AuroraApp.onBackgroundData.
(:background)
class FaceBg extends System.ServiceDelegate {
    function initialize() {
        ServiceDelegate.initialize();
    }

    function onTemporalEvent() as Void {
        Communications.makeWebRequest(
            (Application.Properties.getValue("baseUrl") as String) + "/api/watch/face",
            {"tz" => "Europe/Kyiv"},
            {
                :method => Communications.HTTP_REQUEST_METHOD_GET,
                :headers => {"X-API-Key" => Application.Properties.getValue("apiKey") as String},
                :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON
            },
            method(:onReceive)
        );
    }

    function onReceive(code as Number, data as Dictionary or String or Null) as Void {
        Background.exit(code == 200 && data instanceof Dictionary ? data : code);
    }
}
