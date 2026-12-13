# Live pinning and shutters

## GTK shutter controls

Use **Shutter pane** in the title bar or the merged pane's toolbar. The
keyboard command for the focused pane is **Ctrl+Shift+F11**. With a Gossamer
window focused, **Ctrl+Shift+F12** shutters every GTK pane sharing the user's
runtime directory. Press it again from any Gossamer window to restore the
panes it covered. A manually closed pane stays closed. New panes inherit
the boss shutter, and closing the initiating window leaves it engaged.

Closing a shutter replaces the live surface with a neutral cover, conceals
the title, and mutes the main and docked WebKit views. Reopening restores
each view's previous mute state. The Ephapax policy is compiled to Wasm in
the ownership gate. The gate evaluates all twelve transitions and compares
them to the finite table embedded by native builds.

## Further shutter work

Add configurable shortcut bindings. Qualify compositor thumbnails and
reconnecting portals.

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

## GTK live pins

Open **Pins** on the source pane. **Pin view** places a live copy of its
visible WebKit viewport in a corner. **Pin region** lets you drag a rectangle
over that viewport. You can also position the selection with the arrow keys,
resize it with Shift+arrows, and confirm with Enter or cancel with Escape.
The rectangle is stored in viewport coordinates. Scrolling changes what is
visible there. In a paired session, **Pin view to other pane** and **Pin region
to other pane** place the copy on the partner, whether the panes are separate,
clipped, or merged. Select a region on the source. Manage the resulting pin
from the destination. Clicks pass through to the content underneath.

Use **Pins → Edit pins** to drag a pin or move it with the arrow keys. Scroll
or press +/− to resize it. Delete removes the focused pin. **Remove last pin**
also works from the menu. Pins follow the pane through reparenting. Each
shares the source's capture loop, capped at eight requests per second with
one request outstanding. Copies have no audio stream.

Shuttering the source discards the shared image and cancels outstanding
work. Its copies on the partner disappear until a fresh snapshot arrives after
reopening. Closing either pane removes the shared pins and cancels any region
selection that was targeting its partner. Local pins on the survivor keep working.
The GTK adapter checks the source identity by keeping each completion on its
originating source and checks its generation before accepting pixels.

## Further live pin work

Extend placement to independently launched processes. Coordinate pin editing
with the merged frame's Edit layout command across process boundaries.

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
