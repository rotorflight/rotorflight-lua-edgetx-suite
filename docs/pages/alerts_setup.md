---
title: Alerts Setup
sidebar_label: Alerts Setup
sidebar_position: 20
---

# Alerts Setup

A guided walk through the suite's alarms and announcements, one topic at a time: first which of
the topic's alarms you want to hear, then the levels of each alarm you switched on, then how they
repeat. It needs no flight controller: everything it sets is kept on the radio.

Every row is the same row as on the [audio events](../audio/events.md) pages under *Settings* →
*Audio* → *Events*, with the same range and default, and it is saved by the same save. The
assistant has no `?` buttons, its menu included: it is meant to guide, so what a row is for is said on the card
itself, and the full explanation of each row stays on its Events page. Nothing
is kept twice: a change made here shows on that page, and the other way round.

## Where to find it

*Configuration* → *Wizards* → *Alerts Setup*.

Always available; locked while the model is armed. The *Wizards* tile is always shown; the
*Helicopter Setup* beside it keeps its own conditions ([helicopter setup](helicopter_setup.md)).

## The menu

The menu lists the topics as tiles, as the helicopter setup lists its steps.

| Entry | What it does |
| --- | --- |
| Complete setup | Every topic in order, from the first. *Back* on a topic's first card goes to the topic before. |
| 1. Battery | The flight pack: the low-voltage alert, *Main Power Lost*, the SmartFuel callouts, and what is said on connect about the pack -- its capacity, the first SmartFuel reading and *Pack Not Full*. These rows sit on three Events pages: *Voltage*, *SmartFuel* and *On Connect*. |
| 2. Link | The radio link and the telemetry over it: *Link Quality*, *Telemetry Lost*, *Telemetry Dropouts*, *TX Power*, *RSSI*, *Downlink*, *SNR* and *Downlink SNR* -- the *Link* page. *Telemetry Lost*, which also speaks a lost radio link, is the one that is on as shipped. |
| 3. ESC & Temps | *ESC Temperature*, *MCU Temperature* and *ESC Load* -- the *ESC* page. The ESC temperature's two levels are not in this topic: it offers the switch but no card of levels; they are set on the *ESC* page -- radio-wide, or for a connected model its own -- and saving this topic leaves them as they are. |
| 4. Flight States | What is said when the flight controller's state changes: arming (*Arming Flags*), the governor (*Governor State* and which of its states are spoken) and a rescue (*Rescue Active*, *Rescue Off*) -- the *Arming*, *Governor* and *Rescue* pages. |
| 5. Connect & Switching | The model's name on connect (*Model Name*), the *PID Profile* and *Rate Profile* when they change, and an adjustment function's new value (*Adjustment Announcements*) -- the *On Connect*, *Profiles* and *Adjustments* pages. |

A topic opened from its own tile also goes on to the next one at its end; *Exit* leaves at any card.

## The screen

The assistant looks and moves like the [helicopter setup](helicopter_setup.md): it takes the whole
screen and follows *Color scheme* on
[*Settings* → *General* → *Appearance*](settings/general.md).

| Part | What it does |
| --- | --- |
| Header | Names the topic, the card and its place, such as *Battery › Choose (1/6)*, and where there is room the topic's number. Pressing it opens the overview. |
| Overview | Every topic as a button, the current one in the accent colour. Choosing one goes to its first card; with unsaved changes it asks first. |
| Status line | *Unsaved changes* while the topic holds a change that is not saved. |
| Back, RTN key | One card back. On the first card of the first topic, or of a topic opened from its tile, they leave the assistant. |
| Exit | Leaves the assistant. |
| Continue | The next card. On a topic's last card the button reads *Next topic*, on the last topic's *Finish*: it saves the topic if something was changed and goes on, or leaves. |

Leaving with unsaved changes asks whether to save or discard them, as any settings page does; on an
armed model there is no question, and they are dropped. If the radio cannot write the settings, an
error is shown, the topic stays unsaved and the alarms go back to what was set before; the same button
tries again. A write that broke off near its end can have reached the file all the same: if you leave
without saving again, the change can take effect when the suite next reads its settings. If the radio's
own settings could not be read from the SD card, the topic is not saved and the error says so; close the
tool, open it again and make the change again.

A save writes the rows you changed. On an Events page with a change it also writes the rows you were
shown since you opened the topic, as their cards showed them, where they can be operated. Everything
else stays as it is stored: a card you did not open, a greyed row, the levels of an alarm that is off
(unless you changed them before switching it off).

This matters only for a value the suite does not offer, such as a *Maximum (mW)* of 333 written into
the settings file by hand. Its card shows the value the suite falls back to, here 100, as the Events
page does. With *TX Power* and *Own Maximum* on, saving another change on the same Events page then
stores 100 if you were shown that card. If you were not, or save nothing, 333 stays and the alarm goes
by it, also when you have just switched the alarm on. A number between two steps of its control, such
as a *Reset* of 120 mV where the control steps by 50, is kept as it is although the card shows the
nearest step, here too as on the Events page.

## The cards of a topic

Nothing scrolls: what does not fit on one card goes on over the next, so a small screen has more cards.

| Card | What it shows |
| --- | --- |
| Choose | The topic's switches, each with a line saying what it does. Two rows that are both called *SmartFuel* on their Events pages are *SmartFuel callouts* and *SmartFuel on connect* here. The count in the header follows a switch at once, since each alarm that is on can add cards. The card itself stays as it is, except where a change decides whether more cards follow (the first alarm switched on, or the last one off): it is then drawn again with the other button. |
| One card per alarm that is on | Named after the alarm: its levels, as on its Events page, under a line saying what they mean -- what *Warning* and *Critical* are spoken at, what *Hold* waits for; for the governor, which of its states are spoken. An alarm that is off, or has no level of its own, gets no card. |
| Repeat | *Repeat* and *Haptic* of the Events pages the topic's switched-on alarms belong to, under a line saying what they do; for the battery also *Announce as*, and one card each for *Voltage* and *SmartFuel callouts*. Not shown while all of them are off, and not in *Flight States* and *Connect & Switching*, whose rows are announcements rather than alerts. With only *Pack Not Full* on, the battery shows *Announce as* alone: it decides how *Pack Not Full* is spoken, while *Repeat* and *Haptic* do not apply to it. *Telemetry Lost* alone brings *Haptic* without *Repeat*, since it speaks once per loss, and *Telemetry Dropouts* alone *Repeat* without *Haptic*, since it never vibrates. |

## Notes

- **The *Raise Volume* rows are not in these topics.** They only act in the *Master volume* mode
  of [Settings > Audio > Volume](settings/audio/volume.md) ([Raise Volume](../audio/events.md#raise-volume)),
  and stay on the Events pages.
- **A *Critical* level on the wrong side of *Warning* counts as the *Warning* level**, as on the
  [Events pages](../audio/events.md): both are then reached at once.
- **No marks are kept.** Unlike the helicopter setup the assistant has no ticks for finished topics:
  it stores nothing of its own, and running it again shows the settings as they are now.
- **A topic shows its empty frame for a moment before its first card.** Opening a topic is spread over
  a few screen updates, so no single one comes near the radio's limit for a script.
- **The flight timer and the BEC / receiver alert** are kept per flight controller under
  *Setup* → *Power* → *Alerts* and are not part of these topics. The BEC / receiver alert does follow
  the *Repeat* and *Haptic* of *Voltage*, here as on the [Voltage page](../audio/events.md).

## Related

- [Audio events](../audio/events.md) -- every row, its range and what it announces

*Documented against RFSuite 0.4.0.*
