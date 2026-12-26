---
title: Standby screen
sidebar_label: Standby screen
---

# Standby screen

The dashboard uses one configurable standby surface while it waits for the flight controller. The header keeps the Rotorflight logo and, in fullscreen mode, the standard Suite tool entry where the zone height allows it; there is no separate Standby title. Radio information appears in rows below the header, while the current connection reason remains available at the bottom.

![The standby screen with no layout saved on an 800x480 radio with an ELRS module: clock, TX battery and the selected model above the ELRS row](../images/dashboard/standby/standby-800x480.png)

![The same on a 480x320 radio: clock and TX battery above the ELRS row](../images/dashboard/standby/standby-480x320.png)

The editor builds the layout row by row. Every filled field in a row gets an equal share of its width, and no empty gap is stored. *+ Row* is offered only while another row fits the radio screen. *+ Field* is offered only when the existing modules and every choice offered for the new field fit at the narrower width. Each *Field* list is filtered to the modules that fit there. There are no manual size or move controls. A value too wide for its field at the normal size is drawn in the small font, and a model name or firmware string longer than its field is shortened with "...".

Until a layout is saved, a zone narrower than 700 pixels shows Clock and TX battery in the first row and a full-width ELRS row below it; a zone at least 700 pixels wide, such as the full screen of an 800x480 radio, shows Clock, TX battery and the selected model in the first row above the same ELRS row, and leaves the third row free. The ELRS row stays in the default on a radio without an ELRS module and then reads *No ELRS module*; replace it with another module to use the space.

A smaller widget zone draws the saved rows that fit it, packed from the top: a row whose fields do not fit the zone's width is skipped and the rows after it still show, and rows beyond the zone's height are left out. Rows not drawn remain in the layout and return in a larger zone. The screen does not page, rotate, or scroll.

The clock, the battery and the other readings are taken from the radio every five seconds, or every second where a model timer is shown, so the clock can run up to five seconds behind.

The transmitter-battery field shows a large filled battery symbol with its voltage and percentage small and centred below it; the fill follows the same radio battery range and warning level as the text. TX GPS is optional and is read only when selected. It shows fix state and satellite count. A TX GPS field with room for them also shows latitude, longitude, course, and HDOP: a full-width field in three columns on an 800x480 screen and in two on a 480x320 screen. A narrower field shows the compact presentation. Altitude and speed are not shown, because EdgeTX reports them in different units for UBX and NMEA receivers and a script cannot tell which one is fitted.

The full-width ELRS field uses the same content on every supported radio: three lines for the Packet Rate, the Telemetry Ratio and the power. These are the module's configured settings. The power is the Max Power ceiling and how it is used: *fixed*, *dynamic*, or *dynamic AUX9* through *AUX12*. A dual-band module on a regulated build shows two powers: *25/100 mW* is 25 mW on 868 MHz and 100 mW on 2.4 GHz. The module name is not shown. Re-entering standby starts a bounded read-only refresh, so a change made while the standby stands shows after leaving it and coming back. While no module has answered, for example one still starting after the radio was switched on, the screen tries again every ten seconds. EdgeTX routes CRSF to the internal module when both module bays use CRSF.

**The first start.** The first time the dashboard stands on a radio, a large tile takes the place of the rows and says what to look out for: no other dashboards or service widgets on the model, no other active background job such as `rf2bg` in its special functions (the suite then adds no [background decoder](../reference/background-decoder.md) of its own), the suite's own `rfsbg` entry stays, and in full screen SYS opens the suite and TELE the quick menu. It shows where the dashboard fills about the screen, at least three quarters of its width and height, top bar or not, which an App mode layout does as well. A smaller zone shows the rows, and so does a zone so low that the text does not fit at the smallest font. The tile holds nothing up: a flight controller that becomes ready brings the dashboard as always. The first change to full screen after the tile has stood closes it, and once that is saved, on the first moment the model reads disarmed, it is not offered again on that radio. A radio switched off before that save, or a save that fails, shows it once more at the next start. If the radio's own settings could not be read from the SD card when the dashboard started and have not been read since, that save is refused rather than writing the declared settings over the file, and the tile comes back at the next start; the dashboard reads the settings again only when they change -- a Save of the radio's settings in the tool -- or when it starts again. The key is `standby_intro_seen` in [`preferences.lua`](../reference/configuration-files.md); removing that line brings it back.

A fixed information strip summarizes the highest-priority prerequisite from the connection state already held by the dashboard. The exact connection reason and progress remain visible below it. The strip adds no radio or telemetry polling. While a flight controller connects, the screen is drawn again when something it shows changes: the strip's reason, the language, the layout, the color scheme, the size of the zone or a change to or from full screen; otherwise it stays as it is, and the progress below the strip moves without a redraw. The standby surface does not replace flight state: active-flight link loss, postflight view, and offline summary keep the existing dashboard behavior. The connection splash stands only where the standby does not: armed before the link is ready, past the soft timeout of a connection whose board has not answered with its id, and when the standby's own build keeps failing.

Its colors and the logo follow the [color scheme](../pages/settings/general.md), light or dark, like the loading screen it stands in for.

If the radio stops one of the widget's passes at its instruction limit while the standby stands, the screen stays as it is and the widget carries on after a pause of about a second; only a standby that was still being built, or whose contents the pass had already changed, is built again.

Configure it under *System* → *Settings* → *Dashboard* → *Standby screen*.

TX GPS reports the transmitter's built-in receiver. EdgeTX exposes neither GPS-time status nor a reception timestamp, so the field says nothing about either, and an unavailable value makes no hardware or freshness claim. Missing readings remain unavailable rather than becoming zero.

Offline regressions verify configuration, geometry, and state routing. The final packaged screen and physical ELRS and internal-GPS timing remain to be checked.
