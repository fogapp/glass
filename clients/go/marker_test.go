package glass

import "testing"

func TestMarkerIsAMarkerRecord(t *testing.T) {
	c, f := setup(t)
	c.Marker(MarkerRestart, "think server started", map[string]any{"version": "9a401b9"})
	c.Marker("", "studio is away", nil)
	c.Marker(MarkerEvent, "", nil) // no title, nothing to say
	c.flush(true)

	got := f.ofType("marker")
	if len(got) != 2 {
		t.Fatalf("markers: %v", got)
	}
	if got[0]["kind"] != "restart" || got[0]["title"] != "think server started" || got[0]["attrs"].(map[string]any)["version"] != "9a401b9" {
		t.Fatalf("first: %v", got[0])
	}
	if got[1]["kind"] != "event" || got[1]["attrs"] != nil || got[1]["ts"].(float64) <= 0 {
		t.Fatalf("second: %v", got[1])
	}

	var off *Client
	off.Marker(MarkerEvent, "x", nil) // nil-safe
}
