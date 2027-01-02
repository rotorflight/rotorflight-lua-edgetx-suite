---
title: Model
sidebar_label: Model
sidebar_position: 130
---

# Model

Settings the flight controller stores for this model: three parameters it applies to the
radio's timers or global variables on connect, and the radio-side features it asks for.
They are stored on the board, so they travel with the helicopter rather than with the radio,
and a second radio flying the same craft gets them too.

## Where to find it

*Configuration* → *Setup* → *Model*

Greyed out until the flight controller answers. Read-only while the model is armed.

## Settings

| Setting | What it does |
| --- | --- |
| Parameter 1 Type to Parameter 3 Type | What the slot sets on the radio when the flight controller connects: *None*, one of the radio's three timers (*Timer 1* to *Timer 3*), or a global variable (*GV1* to *GV9*). |
| Parameter 1 Value to Parameter 3 Value | The value written into that timer or global variable. -32000 to 32000; greyed out while the slot's type is *None*. |
| Synchronize Model Parameters | Whether this radio applies the three parameters on connect at all. Stored on this radio, for every model. |
| Set Model Name on the Radio | Whether the radio's model is renamed after the craft name the flight controller reports. From MSP API 12.09 the flight controller carries this decision and the switch writes it there; on older firmware the switch is a preference of this radio and applies to every model. Only one of the two is ever shown. |

## Notes

- The parameters and the model-name flag belong to the flight controller; the radio-wide
  switches belong to the radio's own settings file.
- A line under a slot says when in-flight tuning changes the same global variable. The radio then sets it to the
  slot's value on every connect, and in-flight tuning writes its own into it in flight, so the slot's value does not
  last. Pick another variable here or under *System* → *Settings* →
  *Dashboard* → *In-Flight Tuning*. It is a warning only, shown while in-flight tuning is on for this radio model and
  *Synchronize Model Parameters* is on.
- Only changed settings are written to each destination. A refused radio write leaves the
  switch edit available to retry, without applying it to the live radio settings when the
  card did not open for writing. The changed flight-controller settings can still be saved.
  The save notice distinguishes a missing radio write, a confirmed radio write and a radio
  write that could not be verified, alongside the flight-controller outcome. When a radio
  write may already have reached the card, its edit remains pending for a retry.
- When the save to the flight controller cannot start, for example because another save is
  still running, the notice includes the reason as a short code (such as `busy`). If only the
  FC settings changed, it shows an Error; if the radio settings were also edited, it reports
  their independent outcome and explains that the FC save did not start. Changed radio
  settings are saved first, independently of the flight controller.
- If the radio's own settings could not be read from the SD card, a save that changes a radio-wide
  switch is refused with that reason, and nothing is sent to the flight controller either; close the
  tool, open it again and make the change again.
- Where the flight controller does not answer the read, the page says the settings could not be
  read instead of showing its fields, and Save is refused until **Reload** has read them.
- The rename is temporary. The model's own name is put back when the craft disconnects, or at
  the next start if the radio was switched off while connected. The dashboard widget (or the
  service widget) does both, not the configuration tool: a link that drops and comes back while
  the tool is open leaves the craft name in place, and one that is still down when the tool is
  closed is put back by the widget then.
- A model that carries neither the dashboard widget nor the service widget any more when the craft
  disconnects keeps the craft name; the configuration tool does not put it back. The model's own
  name stays recorded: once one of the two widgets is on the model again, it puts the name back the
  first time it runs without a link.
- The model is renamed only once its own name is recorded on the card. Where the card refuses
  that record, the model keeps its own name for that connection, because a rename the radio
  could not undo after being switched off is worse than none.
- After an update from the older per-flight-controller name record, an already renamed model
  can recover its original name while it still wears the craft name. If the names differ and
  no restore record exists for the radio model, its current radio name is preserved for the
  next restore. The older record cannot establish an outstanding rename after the craft's
  name changes. Clearing the older record keeps newer unrelated settings on the card.
- The craft name and the model-name flag are read from the flight controller on every connect.
  Where it does not answer the craft-name read, the model is not renamed; where it does not answer
  the flag read, the radio's own preference decides, as it does below MSP API 12.09. The name and
  the flag of a craft connected earlier, with the radio left on, are not carried over to the next one.
- The announcements at connect (the model name, the initial fuel) are switched under
  *System* → *Settings* → *Audio* → *Events*, not here.

*Documented against RFSuite 0.1.6.*
