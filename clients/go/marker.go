package glass

import "time"

// Kinds of marker an agent may send. Incidents are Glass's own to write.
const (
	MarkerEvent      = "event"
	MarkerDeploy     = "deploy"
	MarkerRestart    = "restart"
	MarkerAnnotation = "annotation"
)

type markerRecord struct {
	T     string         `json:"t"`
	TS    float64        `json:"ts"`
	Kind  string         `json:"kind"`
	Title string         `json:"title"`
	Attrs map[string]any `json:"attrs,omitempty"`
}

// Marker records something that happened at a moment and belongs on every
// chart: a restart, a machine that went away, a setting that changed. kind
// is one of the Marker kinds ("" is an event); the title is cut to 200
// characters.
func (c *Client) Marker(kind, title string, attrs map[string]any) {
	if !c.active() || title == "" {
		return
	}
	if kind == "" {
		kind = MarkerEvent
	}
	rec := &markerRecord{T: "marker", TS: unixSeconds(time.Now()), Kind: kind, Title: truncateRunes(title, 200)}
	if len(attrs) > 0 {
		// A copy: the caller's map is theirs, and may be in use elsewhere.
		rec.Attrs = make(map[string]any, len(attrs))
		for k, v := range attrs {
			rec.Attrs[k] = attrValue(k, v)
		}
	}
	c.enqueue("marker", rec)
}
