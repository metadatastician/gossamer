# Live pinning and shutters

## First slice · shutters

Add **Shutter** to each view and give Gossamer a configurable command to
shutter all of its windows. Keep the original view lease, its layout position,
and its relationship to its neighbours. A closed shutter replaces the live
surface with an opaque cover, blocks input to that view, and mutes its audio.
Shuttering a source also covers and mutes every pin of that source. Window
titles, thumbnails, newly opened windows and reconnecting portals need to
honour the all-windows shutter while it is active.

For focus filtering, accept a selection of panes to keep visible and shutter
the rest. Record which shutters that operation changed, so restoring the
focus layout preserves shutters that were already closed. Keep the shutter
status available to keyboard and accessibility navigation.

Treat a PanLL portal as a separate input and output boundary. Cover and mute
incoming content immediately. Stop outgoing camera, microphone and screen
feeds, and record the transport's acknowledgement. Keep the local view
shuttered if the transport fails or reconnects while shuttered. Opening the
view leaves outgoing feeds disabled until the user resumes each one explicitly.

**Acceptance.** Exercise one pane, a selection, and the global shortcut across
separate windows and a merged frame. Verify visible output, accessibility
content, input, audio and pinned copies during shutter, restore, detach,
reconnect and close. Measure the interval between the shortcut and the cover
and check for exposed frames or audio. Test preview surfaces per platform and
document the coverage observed.

## Second slice · live pins

Start with **Pin view** and **Pin region** from a Gossamer-owned source. Show a
live copy that can be moved, resized and magnified in Edit layout. Use
click-through for the normal presentation, with keyboard access to reposition
or remove it in editing. Preserve independent positioning for an interpreter
or other persistent pin. Keep the whole source visible while a region is
pinned. Treat a region as a fixed selection in source coordinates and
recompute its display transform when the source is resized or scaled.

Once the first source type works, accept approved PanLL or application feeds
as full-view pins. A game or application can expose a separate camera or
tracking feed for moving targets. Test an interpreter feed for readable size
and placement clear of captions, and a fixed magnified game detail for stable
position and scale. Give pins a shared source-capture budget and measure
latency, memory and GPU/CPU cost for several simultaneous copies. Audio is
off on pins by default to avoid duplicate playback.

**Acceptance.** Confirm the pin keeps updating during merge, split,
Transmute and source resize. Check close, shutter, restore, and stale frame
delivery. A closed or retired source must blank or remove every pin, and
reopening must wait for a fresh authorized frame. Exercise keyboard placement,
mixed-DPI displays, slow consumers, and low-frame-rate sources.

## Ownership and display boundary

Ephapax owns source and portal leases, the shutter state, focus restore
records, and pin-to-source relationships. A pin borrows or subscribes to a
source with revocable authority. Removing a pin leaves the source lease
intact. Closing or shuttering the source revokes frame delivery to its pins.
Gate native results with source generation and shutter state before display.

Define lease events, media acknowledgement and failure states in Idris 2.
Keep GTK/WebKit rendering, input interception, audio handling, and PanLL
transport effects in the native adapters. Test the ABI boundary and
acknowledgement ordering separately from the live display and audio tests.
