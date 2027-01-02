---
title: Saving configuration
sidebar_label: Saving configuration
---

# Saving configuration

The **Save** action on a configuration page writes the values that page has read and edited.
A page can display initial values before the flight controller has answered; those values are
not a configuration that is ready to save.

On the pages listed below, Save requires a successful read of every record in the page load.
If loading is still running, failed, or returned data the parser rejected, Save reports **Not
saved** and explains that the complete configuration must be read first. It queues neither the
page writes nor the host EEPROM commit. Wait for loading to finish, or use **Reload** to try
again. A reload invalidates the previous completion until its own reads succeed.

The check also runs after a save confirmation, immediately before the deferred save executes.
A page change cancels that pending save and reports **Not saved**, asking you to return to the
page and save again. Arming continues to prevent FC writes. Both checks of the arming state use
the configured warning style: the notice, or the transient banner when the armed warning is
disabled. Local radio settings do not need an FC read and keep their existing save behaviour.

Radio settings pages use the same save notice. **Saved** confirms that the settings were
written and closes automatically. **Not saved** explains the refusal and stays open until
acknowledged. An unconfirmed write is identified as such. Every Save writes the file, also where no value
was changed.

## Confirming a save

*Confirm on Save*, under *System* > *Settings* > *General*, puts a question in front of every Save.
It is on by default and can be switched off. Two things override it, and both ask whatever the
preference says.

The first is an arming state that cannot be read: the question is asked anyway, because the
alternative is writing to a flight controller that may be armed without anybody having been told
the check did not run.

The second is a page whose Save does something the pilot has to know first. Such a page supplies the
words of the question itself, so that it names what is about to happen instead of only asking whether
to save, and it requires the question rather than leaving it to the preference:

- **Tools > Copy Profiles** names the profile that is about to be overwritten and the one it is copied from,
  because nothing anywhere holds what was there before.
- **Setup > Servos > PWM Output** says, for a changed *Rate*, that the flight controller restarts and that the
  servos can move then.
- **Setup > Telemetry** names the sensors that are replaced or no longer sent.
- **Flight Tuning > Tune Advisor** lists the changes it is about to write.

Answering *No* writes nothing. Nor is anything written where the page's question cannot be put up, because its
call was stopped for example: the notice then says that the confirmation could not be shown, and the next press
of Save asks again.

The re-checks described above are unaffected either way: the page, its read state and the arming
state are all checked again after the answer and immediately before anything is written.

## Blocking arming during a save

Setup > Controls > Modes blocks arming on the flight controller while its ranges are written, because the flight
controller arms as soon as a range of ARM is written that holds the switch. The save ends when the flight controller has
said that the block is gone, whether the save worked or not, so it takes one to two seconds longer than others. If that does
not come about within 20 seconds, the notice says so and stays until it is read. Closed meanwhile, the tool opened from the
*Tools* page tries for some seconds to take the block back, and then closes also where that did not work, as on a lost link:
the model can then stay blocked, without a notice. A block that stood before the save is not taken back, and the notice says that
the model may stay blocked. A restart of the flight controller ends the block in each of these cases: disconnect the
battery and any USB cable, then connect it again.

## Checking the flight controller's identity

Before writing anything through the shared Save action, the suite asks the flight controller for
its identity. If the answer differs from the identity the suite held for the connection the page
was opened on, nothing is saved and the notice reports *Not saved* with the sentence that another
flight controller answered. This includes a flight controller swapped before the page was read,
if the radio has not noticed a new connection. If the flight controller does not answer, nothing
is saved either, and the notice says that the flight controller did not answer. Close the notice
and press Save again: it asks again, without the longer wait
the suite keeps between its own identity reads after a failure. Where the flight controller has
not identified itself at all since the link came up, Save works as before, without this check.

On pages whose values belong to one PID or rate profile, the flight controller is asked for its
active profile before the write, even on a radio without live profile sensors. The write leaves the radio
in several parts, and the flight controller acts on it only when the last part arrives, so any live
profile sensor is checked each time a part is handed over, including a part the radio was too busy to take at
once, until the last part has left. If one of these checks shows another profile, nothing is saved
and the notice says that the flight controller changed profile. They are checks at those moments,
not a record of every switch: a switch made and undone between two of them is not noticed. Mostly the
values land in the profile the page was read from all the same; where the write arrives in between, they
land in the other one, and only the pages that read their record back notice it. This first write is sent once, with a five-second
reply window. For PID tuning, RC tuning, and Rescue, the suite asks the flight controller for its active
profile again and reads the written record before committing to EEPROM. The other profile records --
Governor, and the advanced pages that change the PID profile's settings -- are not read back; there the
suite asks for the active profile once more behind the last write, so a switch right before the write
arrived is not stored either. A missing write reply can still
lead to a successful save if the controller confirms the profile and all the values. A changed profile,
different values or an unanswered verification stops the save without an EEPROM commit. The notice
offers Continue or Restart FC when values may already be in use. Other records retain the normal write
confirmation requirement unless their read reply has the same layout as the write and the firmware stores
the values unchanged. The shared save also verifies the accelerometer trim, beeper configuration,
flight statistics, board alignment, GPS configuration, feature flags, pilot configuration, mixer
configuration, battery profile selection and Blackbox configuration before EEPROM. While it logs, for the
grace period after a flight and while its flash is erased, the flight controller confirms a new Blackbox
configuration and keeps the one it has; the save then ends as failed. Each verified record is read even
if the page has been closed. The reply may be longer than the write: a later firmware can add fields behind
the ones the suite knows, which the write leaves as they are. A shorter reply counts as not stored.

If the first identity arrives after a page has received a read from an unidentified controller, the
page reads its settings once more by itself, because the earlier read could not be tied to a
controller, not even where it turns out to be the same one. Where a value on the page has been
changed by then, nothing is read under it: Save asks for the page to be read again, and Reload does
that.
A save begun before the first identity arrives also withholds its remaining requests once that
identity is known, even if the tool has already been closed. A write already sent may have been
applied.

When another flight controller answers, the suite treats it as a new connection and reads its
identity again, so pages opened and read again work and save as usual.
Unsaved changes on an open page are treated just as when the radio reconnects to another flight
controller, so the page may read again. Settings read at connection, such as battery and telemetry
settings, are cleared and read again by the new connect sequence.

This check covers saves to the flight controller through the shared Save action, including Copy
Profiles, the volatile profile changes of Tools > Select Profile, the dashboard's battery
profile changes, and Set up suggested functions in the in-flight tuning ground view.
Selecting PID and rate profiles sends no EEPROM write or restart. Changes sent outside Save, such as
live adjustments and wizards, are outside this check.

A Save that writes the connected model's own settings file asks the same question first, also where the
page sends nothing to the flight controller: Power Preferences, Alerts, Battery, SmartFuel, the ESC levels of the
audio events, and the dashboard settings of the connected model. If another flight controller answers, or
none, the file is not written. Without a connection, or where the flight controller has given no identity,
there is nobody to ask, and the page says itself why its model's settings cannot be saved. The radio's own settings and the settings of a model
picked from the list that is not connected belong to no flight controller on the link, so nothing is asked for them.

Between saves the suite asks once more when a repeated request got no answer to any of its tries, since
the flight controller may have been swapped while the receiver stayed on. A request that is sent only once does
not count. The same one changes nothing.
Another one is treated as a new connection, without a save having been pressed. Nothing is asked
while armed, and a swap is not noticed this way when no request was waiting for an answer, or when
the new flight controller answers one of the repeated tries. The check before each save still applies.

## Leaving a page with unsaved changes

A value changed on a page lives only on that page until it is saved; leaving the page discards it.
On the pages listed below, Back on a page with a change that is not saved does not leave at once.
It asks first, in a box titled **Unsaved changes**, with three answers:

- **Stay** closes the box and keeps the page with its changes. Back while the box is up does the
  same, so pressing Back twice never discards anything. Stay is the button that has the focus when
  the box opens.
- **Save** saves the page exactly as the header's Save does -- the same checks, the same notice --
  and the page stays open; Back then leaves it without asking. The box counts as the confirmation,
  so *Confirm on Save* does not ask a second time. A save that has to be confirmed anyway -- an
  arming state that cannot be read, Copy Profiles -- still asks.
- **Discard** leaves the page. Nothing is written; the next visit reads the flight controller
  again.

The question is put only where the header offers Save, never while the model is armed, and not
while a save of the page is still on its way: then Back leaves the page as before. It is not put
when the page goes without a Back on it -- the link to the flight controller is lost, or the tool
opened from the dashboard closes because full screen was left or the model armed; the changes are
discarded then as before. On Trims, Tail, Swash Geometry and both Servos pages an override that is on stays on while
the question stands and behind *Stay* and *Save*. A save that restarts the flight controller ends it: a changed *Rate* on
*PWM Output*, for example. *Discard* takes back what was sent live and then releases the
outputs (see *A change sent live under an override* below).

The page decides what counts as a change through `hasUnsavedChanges()`, an optional hook the
tool asks before it leaves; on the pages below it is the same state that draws their *Unsaved
changes* line. A page without the hook is left as before.

Pages that ask:

- Flight Tuning: PIDs, Rates and Governor.
- Flight Tuning > Advanced: Autolevel, Filters, Main Rotor, PID Bandwidth, PID Controller,
  Rescue, Tail Rotor, and all three Rates Advanced pages.
- Setup: Configuration, Radio Config, Accelerometer, Alignment, GPS, Ports, Model and Telemetry.
- Setup > Mixer: Swash, Swash Geometry, Tail and Trims.
- Setup > Servos: PWM Output and BUS Output.
- Setup > Power: Battery, Sources, SmartFuel, Alerts and Preferences.
- Setup > Governor: General, Time, Filters and Curves.
- Setup > ESC/Motors: RPM, Telemetry, Throttle, and the ten ESC Configurator pages.
- Setup > Controls: Modes, Adjustments, In-Flight Tuning, Failsafe, Stats, both Beepers pages, and
  Blackbox Configuration and Logging.
- System > Settings: General and Localization; Audio: Volume and all nine Audio Events pages;
  Dashboard: Theme and Quick Settings.

### While a save runs

The header's **Save** cannot be pressed from the press until the whole save is over: the writes, a restart of
the flight controller, and the read of what was stored. The same holds while a pick from the dashboard, such as
a battery, is being written. It can be pressed again as soon as that has ended, however it ended: stored,
refused, not answered, or with the link lost. If the page cannot read back what was stored, Save comes back when
that read is given up. Leaving a page with a change made meanwhile still asks about it, and the **Save** of that
question waits for the running one.

### A change made behind a stored save

Once the settings are stored, the page can be changed again: behind **Continue** while the flight controller
restarts, and while the page reads back what was stored. Such a change is a new one. It stays on the page when
the restart and the read are over, counts as not saved, and goes out with the next Save. Save itself is
offered again once the page has been read back. Where another flight controller answers behind the restart, nothing of the page is
written to it. If the PID or rate profile is switched before the page has been read back, the change stays with
the profile it was made in, and Save is refused until that profile is active again.

### Picking another servo with an unsaved change

Setup > Servos > PWM Output and BUS Output show one servo at a time, and their Save writes the
servo that is selected. So picking another servo in the *Servo* selector while the one on screen has
a change that is not saved puts the same box up first, with a message about the servo rather than
the page:

- **Stay** keeps the servo on screen with its change; the selector goes back to it. Back on the box
  does the same.
- **Save** saves the servo on screen as the header's Save does, and the other servo is picked once
  the flight controller has stored it. If the save is refused or fails, nothing is picked and the
  change stays on screen, still unsaved.
- **Discard** drops the change and picks the other servo. The servo goes back to the values the
  page read from the flight controller (or last saved there). PWM Output sends its centre to the
  flight controller again where it differs, as Reload does; BUS Output does so where a centre was
  sent under the servo override since, so the flight controller is back on its own centre too.

The selector is locked while the servo override is on, as before.

### A change sent live under an override

Trims with the swash override on, Swash Geometry in setup mode and Servos > BUS Output with the
servo override on send a changed value to the flight controller while it is being edited, so the
servos show it at once. That value is a trial: it is in the flight controller's working memory
only, and the page keeps it marked as not saved until Save writes it to EEPROM.

Leaving such a page without Save -- Discard on Back's question, the tool closing, or the tool opened from the dashboard
closing -- puts the values the page read from the flight controller on this visit (or the values
of the last save that reached EEPROM) back on the flight controller, and only then switches the
override or setup mode off. Reload does the same before it reads again, and so does **Discard**
on BUS Output's question before another servo is picked. Only what was sent is taken back: a visit
that never sent a value live writes nothing when it is left, and on Swash Geometry only the
records that differ are written again. PWM Output already puts its servo back on Reload and when
it is left with a change that is not saved.

Without the rollback, a trial value stayed in the flight controller's memory: the model flew with
it until the next restart, and the next save from any page stored it, because a save writes the
whole configuration from that memory.

## What the save notice shows

While a save sends its settings and stores them on the flight controller, the notice under
*Saving...* reads *Applying settings*, and its bar fills step by step as the writes go out and the
settings are stored.
It does not name the individual writes. A save that restarts the flight controller then says what it
is waiting for -- *Restarting the flight controller...*, *Waiting for the flight controller...*,
*Reconnecting...*, *Reading the settings back...* -- and the notice ends with the outcome.
If the radio cuts a save off before anything was sent, the notice says *Not saved* and Save can be
pressed again.

## A flight controller that restarts during a save

What a save sends is in the flight controller's working memory until it is stored. A flight controller that restarts in
between, by a short loss of its supply for example, has lost it, and a receiver that stays connected does not show that.
So the pages that save with the notice above look at the flight controller's clock, which a restart clears: if it was set as
the save began and is not any more right before the store, the store is not sent. The notice then does not say that the
settings were saved. Where it offers a restart of the flight controller, that brings back what the flight controller has
stored. Those can be the new settings already, if the store had gone out once before and its answer was lost: the notice is
titled *Save not confirmed* then. Check the values behind the restart.

The same is done where the profile of a picked battery, the setup of in-flight tuning or the flight controller's side of the
ELRS link is stored. It is not done for changes that are applied without being stored, as on Select Profile, nor by the
helicopter setup as it stores its own steps.

Not every restart is seen: not where the flight controller's clock was not set as the save began or could not be asked for,
not where something else has set it again in the meantime, a GPS for example, and not in the moment between the last look and
the store. A save that sends no value and only stores cannot see one from before it began.

## A save that restarts the flight controller

A save on Configuration, Alignment, GPS, Ports, Radio Config, Setup > Telemetry, and ESC/Motors
RPM, Telemetry and Throttle restarts the flight controller after writing; on Swash and Tail it does so when the swash
type or the tail mode differs from what the page read; on the four Setup > Governor pages it does
so when the governor settings written differ from what the page read, or, on General, the governor
feature changes; on Setup > Servos > PWM Output when the rate of the servo was changed, and on Blackbox >
Configuration when the device, the logging rate or a debug value was. PWM Output asks first, whatever the preference says,
since the servos can move as the flight controller starts. A Save that was refused or did not finish
leaves that comparison as it was, so the next Save restarts the flight controller too, also where another
page has stored its own settings in between; the page compares with the new values only once a save is done. While the settings are being written the
page cannot be left.
Once the flight controller has confirmed they are stored, the notice can be closed and the page
left, and the save finishes on its own. Its outcome is shown the next time that page is opened, in
the same box a save reports in when it is watched to the end.

The save is reported as a plain success only when the restart was seen. Before the restart the
tool reads whether the flight controller's clock is set -- the connection sets it, and a restart
clears it -- and reads it again as soon as the board answers. *Settings saved.* means the clock was
cleared, so the board did restart, and the notice clears itself after two seconds. If the clock is
still set, the reboot command most likely did not take effect (it can be lost on the link while the
board keeps answering), and settings that take effect at boot, such as a port's function, are then
not in effect yet. The same notice comes up where the clock was not set before the restart -- a board
built without a clock answers so, and the connection may have failed to set it -- because then nothing
can show that the board restarted. If that read before the restart gets no answer, or an error, no restart is sent:
the tool does not ask before a restart which flight controller is behind the receiver, so
one connected there since could take it. The settings are stored, and the notice says the
restart could not be confirmed; power the flight controller off and on before flying. As after a
restart, a page that kept its values for the next visit reads them from the flight controller again. A GPS that sends the date can also set
the clock again before the board's first answer; a restart is then reported as unconfirmed although
it happened. If the link is lost or the model arms after the settings are stored and before the restart
is asked for, no restart is sent, not even once the link is back; nor is one where the radio cut off the
tool after it had taken in the flight controller's confirmation and no further one came. In all these
cases the notice reads *Settings saved, but the flight controller's restart could not be confirmed.
Power it off and on before flying.* and stays up until it is closed; the settings are stored either
way. A board that does not answer again within 20 seconds is reported as *The flight controller has
not come back yet*, as before. Where the radio cut off the tool after the EEPROM write had started
going out and before it had taken the confirmation in, the tool cannot tell whether the flight controller
stored the settings, and the notice is titled *Save not confirmed*. A save cut off before its
EEPROM write started going out is reported as not saved.

The tool opened from the dashboard closes when full screen is left or the model arms, and it can
do so while such a save is still under way. The close does what Back does on that notice: the save
is dismissed -- at once if the flight controller has confirmed the settings are stored, otherwise
the moment it does -- and finishes without a screen. The dashboard carries it on: it waits for the
board to answer, runs the connection steps again for the restarted board, and reads the clock as
above. Its outcome is shown the next time that page is opened, a save that failed before the
settings were stored included. If the tool is opened again before the flight controller has
confirmed the settings, the save's notice is shown again on whatever the tool opens on, and the
outcome is reported in that notice instead of being held for the page. Once the settings are
confirmed that is no longer so: a tool opened again while the board restarts or is being waited for
shows no notice for the save, and its outcome is shown when the page is opened again, as after Back.
A save that does not restart
the flight controller is not dismissed, as Back does not dismiss it: a success clears itself, and a
failure is shown when the tool is opened again, as is a notice that was still standing when the tool
closed. Before, the save stopped waiting when the tool closed: the connection steps were not run
again after the restart, and the next open of the tool reported a board that had come back long
before as *The flight controller has not come back yet*.

A model armed while the tool closes gets nothing more of what was still waiting: the rest of a save, its EEPROM write and
the restart of the flight controller are dropped, as they are when a model is armed with the tool open. The suite learns of
the arming from the flight controller's telemetry, so what goes out before that has arrived still reaches the model. The
pages whose values belong to one PID or rate profile ask the flight controller for its active profile ahead of each
of their records, and the same answer says whether it is armed: then that record and every later one are not sent, nor the
EEPROM write. Ahead of the first record the notice says that the model is armed. Behind one that has gone out it says that
some of the new values may already be in use, and offers the restart while the model reads as disarmed. Armed only behind
the last record, the EEPROM write still goes out; the flight controller refuses it and stores the values at the disarm.

Once the model reads as disarmed again, the dashboard says so in a line at the lower edge of the widget:

- *Save cut short by arming. Please save again.*, and, where something of the save had gone out, *Some of the new values may already
  be in use.*
- *Armed before the save was confirmed. Please check the settings.*, where the EEPROM write had gone out and its answer was not
  read any more: the settings can be stored.
- That the restart could not be confirmed, and to power the flight controller off and on before flying, where a save needs a
  restart and the settings were stored or can be.

An armed flight controller refuses the EEPROM write, and while it is logging it leaves its Blackbox configuration as it was. A save
can fail on that before the radio has received the arming. So any save that failed up to three seconds ahead of it is told in the
same way, whatever it failed on. Where an earlier save is still to be told, that one stays.

The line is never shown while the model is armed, and not in full screen. It goes when the notice of that save has been read in the
tool, which shows it the next time it is opened, or, for a save that restarts the flight controller, the next time that page is
opened. It also goes when that page is saved again, when the link is lost behind it, or when another flight controller connects. The
same line is shown for a save that arming cut with the tool still open in the dashboard. Opened from the *Tools* page, the tool has
no dashboard behind it: closed, it can no longer say anything. Look at the page again there if you have armed right behind a save.

## A save that fails after reaching the flight controller

A save sends its writes one by one and then asks the flight controller to store them in its
EEPROM. The flight controller uses most written values at once; only the EEPROM write keeps them,
and after a restart it loads what it has stored. When a save fails before the flight controller
has confirmed the EEPROM write, the notice *Not saved* says which of two cases it is:

- **No write can have been taken.** The first write was refused by the flight controller, or it
  was never sent. The notice reads *The flight controller did not confirm the settings.* and
  offers **Continue**.
- **A write may have been taken.** At least one write was confirmed, or a write was sent and
  never answered -- a lost answer looks the same as a lost write -- and the save then ended at that
  write, at a later one or at the EEPROM write. The flight controller may then run some of the new
  values until it restarts. The notice says so and offers **Continue** and **Restart FC**. Where the
  EEPROM write itself had gone out and only its answer was lost -- the link went, the model armed, or
  no answer came -- the flight controller may have stored the settings, so that notice is titled
  *Save not confirmed* instead. An EEPROM write the flight controller refuses because the model is armed
  is stored by the flight controller once it is disarmed.

**Continue** keeps the page with its changes, so Save can be tried again. **Restart FC** restarts
the flight controller and writes nothing; the notice shows the same waiting steps as a save that
restarts the flight controller. It ends with *The flight controller restarted and runs the
settings it has stored.* when the restart was seen (see above), and otherwise with *The flight
controller's restart could not be confirmed. Power it off and on before flying.* -- also when the
board does not answer again within 20 seconds, or when a step of the restart gets no answer for
30 seconds. Either notice stays up until it is closed. An EEPROM write whose answer was lost may
still have been stored, so what the flight controller loads after the restart is what it has
stored, which can be the new values.

Restart FC is offered only while the connection is up to the flight controller the save wrote to
(a different one connected since is not restarted) and the model is neither armed nor of unknown
arming state. The button comes and goes with these while the notice
stands, and a press is checked again: if the model was armed since, it restarts nothing. Because
the flight controller accepts the restart command over telemetry whatever its arming state, the
tool then asks the flight controller itself whether it is armed and sends the command only on its
answer that it is not, and only within two seconds of asking and while the radio's own check
still holds. A restart held back that way ends with *could not be confirmed*. If the tool opened from the dashboard closes during the
restart, the restart finishes on its own and its outcome is shown the next time the tool opens.
Pages that save through their own chain rather than through the shared save are not covered.
Flight Tuning > Tune Advisor shows this notice too. It has sentences of its own for a save that changed
nothing, a profile switched during the save, and an EEPROM write that was not confirmed (see its page).

A save step that gets no answer for 30 seconds ends the save. None of its writes, its EEPROM write
or its restart is sent after that -- each is checked at the moment it would be sent -- and the
requests it still had waiting are dropped, so a late EEPROM write cannot store what the notice
reported as not saved. The ended save ignores any answer that still arrives for it instead of
moving the save or restart that follows.

## When a different flight controller answers

What a page shows belongs to the flight controller it was read from, and so does everything the page
sends: a save, the restart after it, a value sent live under an override, the release of an
override. After a lost link none of it goes to another flight controller, with one exception: an
override that was switched on without an id is released on the flight controller that is there, since a
release harms none:

- **The link has not been lost** since the page was opened: everything is sent as usual.
- **The link was lost and the same flight controller is back:** what was asked for while the link was
  down is sent once the flight controller has given its id, in the order it was asked for. That is the
  rollback of a trial value and the release of an override from a page the lost link closed, and the
  restart of a save that had stored its settings just before. What was already on its way when the link
  went is dropped: a save that was still writing has failed. A rollback or a release that was on its way,
  because the page was left or the override switched off just before, is not dropped but sent again.
- **Another flight controller is there,** or no id arrives in time: what was waiting is dropped. If another
  flight controller has answered, or the link goes again without an id, a page still open from before
  is refused its Save with a notice, also when the first one is back; open it again before saving.
  On a flight controller that does not give its id the Save is refused as well, until the first one is back.
  A page that saves settings of the radio only, such as *Alerts Setup*, is not refused. A save that had
  stored its settings and was about to restart the flight controller reports that it has not come back yet,
  also where the restart was already on its way when the link went.

The wait for the id ends when the flight controller has not answered the first few requests for its
version or its id, or when the link has been up for 30 seconds without one. A save that waits longer than
its own time limit has failed. The model arming, or the link going again, drops what waits as well.

After a lost link a page that is opened again starts without what it had read on its visit before; the
exceptions for a short gap below still apply. A page that stays open keeps its values and its edits when
the same one comes back and no other was connected in between. If the flight controller had not given its
id before the link was lost, the page has to be opened again before it can save, even on the same flight
controller. Setup > Helicopter Setup handles a lost link itself.

A battery profile pressed under **Battery Profile** in the dashboard's menu goes only to the flight
controller whose capacities were listed. The profile of a pack picked at the battery prompt is tied in the
same way, to the flight controller whose capacities the suite holds when it is written, a moment after the
press; a pack with a profile of its own in the battery list as well. After a short gap on one that never
gives its id, have its capacities read again, by opening Setup > Power > Battery, and press the profile or
pick the pack again.

The identity check goes before the profile write. The EEPROM write follows its acknowledged answer; where
that answer was lost, the same flight controller has to name itself again and report the pressed profile as
its active one first. A flight controller with a known identity that answers with a different identity or does not
answer the check is refused. A configuration read on an unidentified controller remains usable on
the same uninterrupted unidentified link; if its first identity arrives, read the configuration again.
While another save is running the write waits for it, up to 30 seconds. A failed profile write may already have changed the active profile, but
the dashboard does not commit it to EEPROM after an unanswered profile command.
The dashboard reports its battery-profile change on the view that started it, without a Save notice
in the tool. A page's earlier held result is retained; while the shared slot is occupied, it waits
until the slot is free and the page is entered again.

The pack's file edit also belongs to the deliberate press. Its accepted battery key is compared
against the file after the profile's answer, preserving other settings changed in the meantime.
A newer conflicting pack choice is kept. If the connection or flight has changed before the
answer is recorded, pick again. A refusal by the card can still name the next flight on the
original connection, as described in [Flight Log](../pages/tools/flight_log.md).
If the model-settings target cannot be loaded, the card write reports that dependency as
unavailable. The provisional choice can be picked again once the target is available.

After a gap of less than two seconds the suite keeps what it has read at connect: the battery warnings, the
pilot configuration, the battery capacities, the active profiles. When an id other than the last one known comes, in
answer to the suite's own question behind the gap or to the identity check before a save, the suite clears all of
that and reads the configuration of the new flight controller, as on any connect. The dashboard goes back to its
waiting screen meanwhile, and a page opened in the first moments behind the change can close. Armed before its
battery settings are read, the new helicopter has no low-voltage alert in that flight, not even by the settings of
the first one.
The suite's own question waits while it sees the model as armed, so a helicopter that answers armed is flown with the
values of the first one. If either of the two never gives its id, that question cannot confirm the change, and the
values of the first one can remain until a page reads them again or the connection ends. A page opened then can show some of them and save them to it, for example a page under **Setup > Power**.
Telemetry received by the radio can still show values from the previous helicopter until new telemetry arrives.
Leave a helicopter off for a few seconds before connecting the next.

**Closing the tool that was opened from the radio's Tools page** ends its connection to the flight controller too. It
therefore stays behind *Closing RFSuite...* until what its pages took back as they were left has been sent, the values tried
live and the release of an override, and until a save that is still running has sent everything, the restart of the flight
controller included where the page asks for one. On a slow link that can take some seconds more.

If something is still waiting then, or was given up while the tool closed because the link was lost or no answer came, or if the
save failed or its restart was not sent, the tool says so for three seconds and closes; after the first second any key ends it.
Then switch the flight controller off and on before you fly. Closed while the model is armed, the tool says nothing and waits
only for a save that still has to take back its block against arming.
Opened from the dashboard, the tool closes at once and the dashboard sends the rest.

**An override that could not be released** ends by itself after a few seconds, where the firmware knows a
time for it (see *Live overrides* below). With older firmware, 4.6.0 among it, it can keep its flight controller
from arming: the Governor tile shows *Override* as the reason. This happens when the link is lost while a servo
or mixer override is active and that flight controller does not come back, or gave its id before and does not
give it any more. Switch it off and on again, and do so before saving anything else on it: until then it may
still run a trial value, and the next save from any page would store that too.

All this holds for a lost link that the suite's connection to the flight controller has seen. The radio
needs about a second without telemetry to report one. Another helicopter that takes the connection over
faster than that, or just as the loss is reported, cannot be told from the first. A change while the
suite stands still is not noticed either, for example while a dialog of the radio is open over the
standalone tool: open the page again after changing the helicopter.

If the same flight controller comes back with a different MSP API version, Adjustments, Beepers,
Blackbox, Failsafe and Stats under Setup > Controls, the four Governor pages, both Servos pages, and
ESC/Motors Motor Override, RPM, Telemetry and Throttle read again when they are still open.

## Settings kept for the model

Everything under *Setup* > *Power* > *Preferences* is kept on the SD card in the connected model's own
file. Each of the two ESC temperature levels under *Settings* > *Audio* > *Events* > *ESC* is kept there
on its own: one the model has no value for is the radio's, and Save adds it to the model's file only
when it was changed. Both pages note which model they read these settings for, and save them for that
model only. When another model is there, or one has come where none was known:

- **None of these settings changed:** the page reads the model's own ones and shows them. Save does the
  same before it writes.
- **One of them changed and not saved yet:** the page keeps it and Save is refused, with the reason
  that these settings were not loaded for the connected model. Nothing is written. On the ESC page
  that includes the radio's settings, and the notice says *Nothing on this page was saved*.
  Opening the page again loads the model's settings; changes not saved can be lost. On
  *Preferences* a setting changed and set back counts as changed, on the ESC page a level does so after
  a save that was stopped on the way.

For *Preferences* this holds on the link it was opened on, for example where the model was not known yet
at the opening, and when the same flight controller is back. Once another one has been connected, or the
link was lost before the model was known, its Save is refused as described under
[When a different flight controller answers](#when-a-different-flight-controller-answers), changed or
not, and the page has to be opened again. The ESC page is a page of the radio's settings and is not
refused for that.

While no model is known, a change made for a model is refused with *Connect the flight controller to
save this model's settings*; it can be saved when the same one is back after a short loss, while the
page is still open. The ESC levels changed and saved while no model is there are the radio's. The
other settings on the ESC page always are: a change of them stays when a model comes, and is saved
with the page.

If the flight controller is identified but its settings have not been read from the SD card,
saving those settings is refused with a request to reconnect the flight controller and open the page again.

The ESC page merges its edited model levels into the current model file. An edited level that was
changed or removed independently since it was read makes the Save refuse both stores before writing.
Unedited levels and other model settings are preserved. An owned, unchanged level is restored only
after a freshly accepted same-model read actually shows that level absent. After an interrupted
model write, retrying requires the same model and an independently readable, exact file in the
expected or attempted state. This includes a first model file committed before the page could
publish its selected path. An unread file or an intervening different level still refuses the retry.
The old model table remains marked unreadable for saving until its file is read again. After the
ESC editor is rebuilt for another model, its previous number controls cannot modify the new model.
An adjacent model save preserves newer radio defaults; only an interrupted radio edit made by
that page may be rolled back.

A Save that writes the file of the connected model asks the flight controller who it is first, also where
nothing is written to the flight controller itself: *Power* → *Alerts*, *Preferences*, *Battery* and *SmartFuel*,
the ESC levels under *Audio* → *Events* and in the *Alerts Setup*, and the dashboard settings of the connected
model. Another flight controller, or no answer, refuses the Save with the same sentence as any other Save, and no
file is written. A model that is edited without being connected, and a flight controller without an id, are not
asked.

The radio's own settings file is not written from settings that were not read from it. Where the SD
card lists the file but does not give it, or reading it was stopped by the radio's instruction limit, a
Save that would write it is refused with *The radio's settings could not be read from the SD card, so
nothing was saved*. On *Settings* → *Audio* → *Events*, the dashboard theme settings, the *Alerts Setup*
and *Setup* → *Model*, the model's file and the flight controller of that Save are not written either.
A card that answers neither the read of the file nor the look at its folder when the settings are read
looks like a card without settings to the dashboard widget and to the tool opened from it. A Save looks
once more, before anything is written: where the card lists the file by then, the former
`preferences.ini`, or the whole temporary file of an interrupted save, it is refused in the same way;
where it still does not, the Save writes the settings as on a new card. A temporary file that this Save
has written itself and could not finish does not stop the next one. The tool started from
the radio's Tools menu takes such a card for one that does not answer, and refuses the Save as above.

The dashboard widget reads the radio's file again when it changes -- a Save of the radio's settings in
the tool does that; a Save of a model's own settings usually reads only that model's file -- or when it starts
again. After a read the card did not answer, it tries the file again every 30 seconds, while it is on
screen and the model is not armed, and takes the settings over once the card gives them. Settings it had
read before it keeps meanwhile. Until then its own saves are refused: the settings it holds are the defaults,
or can be older than those in the file.
Where it found no settings file at all, it reads the file once as soon as the card lists one. The
service widget looks for a change every 30 seconds while the model is not armed, and reads the file at each
look for as long as the card does not give it; it keeps the settings it had read before as well. The tool
reads it when it is closed and opened again, and a change refused there has to be made again.

## When the profile changes under an open page

PIDs, Rates and Governor, and the advanced tuning pages except Filters, each show one PID or rate
profile, and their Save writes the whole record of that profile. The flight controller has no way
to be told which profile a record is for: it stores it in whichever profile is active when the
write arrives. So a profile switch from the transmitter -- a profile switch or an adjustment --
while such a page is open matters:

Which profile the values on the page belong to is what the flight controller itself says: the page asks
it before it reads the settings and once more behind them, and reads again where the two answers differ.
A pilot who goes on switching meanwhile gets the notice that the settings could not be read. What
the telemetry says never names the profile, as it can be a moment behind; it only tells the page that
something has changed.

- **Nothing edited:** the page reads the new profile, and the heading shows its number.
- **An edit not yet saved:** the page keeps the edit and does not read over it, and its heading
  keeps the number of the profile the values were read from. Save is refused
  with **Not saved** and a notice that the profile changed after the page was read; nothing is
  written and no EEPROM commit is queued. Switching back to the profile the page was read from
  makes Save available again. **Reload** reads the active profile instead and replaces the edit,
  after the usual question if *Confirm on Reload* is on. Leaving the page asks about the unsaved
  change as on any other page.

For pages using the shared identity check, the flight controller is asked which profile is active
after the identity reply, before the first profile write. Available live profile sensors are also
checked at each flush until the first write's last chunk has left the radio. A profile switch seen
during those checks leaves the edit unsaved and shows the profile-change notice.

A page learns of a switch from the `pid_profile` and `rate_profile` telemetry sensors, or from the
packed *System Config* sensor on MSP API 12.10 when those are not selected. Without any of them it
cannot see a switch while the page is open, and keeps showing the profile it was read from. Save
asks the flight controller directly and refuses; **Reload** shows the profile that is active now. These
pages always read their settings from the flight controller itself, never from a reply kept earlier.

A save that has already started can be overtaken by a switch, too: a save of several writes sends
them one after another, and each lands in the profile active when it arrives. The Tune Advisor's
Save therefore asks the flight controller for the active PID and rate profile right before each of
its writes, and stops at the first write for which the flight controller, or the radio's profile
sensors, report other profiles than the advice's: that write and every later one are not sent and
no EEPROM commit is queued. A switch in the moment between that answer and the write is not seen
before the write. The shared pipeline asks again after the PID tuning and RC tuning writes and
verifies their records before committing. A checked write is sent once even when its reply is lost.
The PID profile record still requires an acknowledged write.

Tail Rotor saves its PID profile and then its governor profile in two writes, and the governor
profile write carries the whole governor profile, not only Tail Torque Assist. Its Save asks the
flight controller for the active PID profile the same way right before each write, and stops at the
first write for which the flight controller, or the radio's PID profile sensor, reports another PID
profile than the one the values were read from. Without that sensor, the status reply must still
confirm the profile recorded when the page loaded. The save notice then reports a failed save; when the first
write had already been sent, it says that a restart brings back the stored settings. That holds
only while nothing stores the settings first: until the restart, what already reached the flight
controller can stay active, and a later save on any page that goes through stores it too. The other
pages above check the profile when Save is pressed, as described, and not again between their
writes.

Power > Sources writes the battery configuration, whose cell values belong to the battery profiles
on MSP API 12.10. Its Save sends every profile's cell values back as they were read, so a battery
profile switch while the page is open leaves every profile's values where they were.

## When a save is not taken

The notice shows a sentence when another save is still finishing, the model is armed, or values
could not be prepared for sending. A message that consists only of another internal
reason word, or says "MSP write failed", reads "The save could not be completed." A page's own
sentence is shown as it is, also where it names a reason among other words. An unexpected error
while saving a page also gets the generic sentence. Where the tool cannot load these sentences,
the notice shows the page's message unchanged.

## Pages covered

- Flight Tuning: PIDs, Rates and Governor.
- Flight Tuning > Advanced: Autolevel, Filters, Main Rotor, PID Bandwidth, PID Controller,
  Rescue, Tail Rotor, and all three Rates Advanced pages.
- Setup: Configuration, Radio Config, Accelerometer, Alignment and Model.
- Setup > Governor: General, Time, Filters and Curves.
- Setup > ESC/Motors: RPM, Throttle and Telemetry.
- Setup > Controls: Modes, Failsafe, Stats, both Beepers pages, and Blackbox Configuration
  and Logging.
- Setup > Power: Battery, Sources and SmartFuel.
- Setup > Mixer: Swash, Swash Geometry, Tail and Trims.
- Setup > Servos: PWM Output and BUS Output.

A chained load must finish successfully even if an earlier error allowed the page to continue
reading other records. Previously read session values alone do not grant permission to save.
The page's existing parameter help and save/reboot sequence are otherwise unchanged.

Power > Battery, Sources and SmartFuel save a record that was read from the flight controller, with the
changes made on the page. The suite reads the same settings itself after connecting and clears its
shared copy while it does, so a page opened right after connecting can be ready to save while that
copy is empty; the save then uses the record read before. If a value is changed before the first
record has arrived, the other fields still show starting values: Save stays refused, and **Reload**
reads them.

Configuration, Radio Config, Accelerometer and SmartFuel write whole records from what the page
holds, and before a read has succeeded that is the page's own starting values rather than the
board's. On Configuration that would be every feature switched off -- the serial receiver
included -- and an empty craft name, followed by a restart.

**Tools > Copy Profiles** reads no record of its own; what its Save needs is how many profiles of
the selected kind the flight controller has, which the connection reads straight away. Until that
count has arrived, Save is held and the lists offer six. Reload asks the flight controller again.

## A read that fails

On the pages under **Setup** and **Flight Tuning** that show settings of the flight controller, a read
that fails -- no answer after the retries, or a reply that cannot be read -- leaves the page showing
*Could not read the settings from the flight controller. Use Reload to try again.* in place of
its fields, so nothing on screen stands for a value the flight controller did not send. The page
does not ask again by itself; **Reload** does.

- A read interrupted because the model was armed or the link dropped begins again by itself once the
  model is disarmed and connected; one interrupted again and again counts as failed.
- A page that is opened before the flight controller has told its API version -- from a menu that
  stayed up over a short loss of the link -- shows its loading view and reads nothing before the
  version is there. On *ESC & Motors* > *Throttle* and *Telemetry* and on *Setup* > *Telemetry*,
  the protocol list, the settings and the offered sensors stay those of the flight controller the
  page was read from, also while the link is away.
- GPS says the firmware was built without GPS support only where the flight controller answered
  the GPS read with an error, which is how such a firmware answers it. Save is refused in both
  cases, and while the read is still out.
- Motor Override offers no motor until it has read how many motors the flight controller has and
  what it is driving now. Its Reload ends a running override first, as leaving the page does.
  A confirmation, control or read response retained from an earlier visit cannot enable or
  alter the new visit's override. The selected motor cannot change while the override is active.

On Tail, the yaw limits and the centre trim are kept as the flight controller stores them, and
changing Tail Mode changes only the unit they are shown in -- percent for a motorised tail, degrees
for variable pitch. The firmware applies the same stored numbers in every tail mode, so a Save after
a Tail Mode change writes them back unchanged unless one of those fields was edited. Yaw Calibration
is set to the new mode's starting value on that change -- 100 % for a motorised or bidirectional
tail, 25 % for variable pitch -- as in the Rotorflight Configurator; the yaw direction is kept.

The four Mixer pages show the values of their previous visit while they read again, and each
writes whole records -- the mixer configuration, and on Swash, Swash Geometry and Tail the mixer
inputs -- with the page's own fields laid over them. A save from a visit whose read did not
succeed would send an earlier visit's records, including settings another Mixer page has changed
since. The live write that Trims sends while the swash override is on, and Swash Geometry while
setup mode is on, waits for the same read: until it has succeeded, a changed value is shown and
not sent. Switching the override or setup mode on with the * button waits for it too -- the button
is disabled until the read has succeeded -- while switching either off is available at any time.

The two Servos pages write one servo's whole record -- the one selected -- from what the page
holds, and keep the records of their previous visit while they read again. Save waits for this
visit's read and, after another servo has been picked, for that servo's own read; a servo whose
record this visit has not read shows no fields. Switching the servo override on with the * button
waits for the same read, while switching it off is available at any time. On flight controllers before API 12.09,
which read every servo in one reply, a reply shorter than the servo count it announces is refused
instead of being read as zeros. When PWM Output puts a servo back -- on Reload, or when the page
is left with a change that was not saved -- it sends the value of this visit's read, or of the last
save that completed, not the value of the first visit. Reload on PWM Output then reads the flight
controller again, as it does on BUS Output.

Swash Geometry, PWM Output and BUS Output send their save through the tool's shared save rather than
from the page: Swash Geometry writes the mixer configuration and its three mixer inputs, each Servos
page the selected servo's record, every payload built when Save is pressed, then one EEPROM write.
While it runs, the page is covered by the save's progress. A save that worked reads *Settings
saved.* and the notice clears itself after two seconds; one that failed reads *Not saved* and stays
up until it is closed. Before, these pages said *Saved* as soon as the write was queued, also when
the flight controller then refused it or did not answer. Back pressed while the save runs steps back
to the menu, and the page is released once the notice has gone. When the tool opened from the
dashboard closes during the save, the save still finishes with the values Save was pressed with, and
its replies no longer reach what the page's close released. Before, Swash Geometry queued each write
from the reply to the one before it, through the module handles its close releases: with the page
closed after the first write, the mixer configuration was changed on the flight controller, the
three mixer inputs were not sent, and nothing was stored. On the Servos pages the EEPROM write's
reply ran against the closed page; the MSP queue catches the raise that followed and logs it as a
warning. In the EdgeTX simulator without a flight controller these three saves behave as on the
other pages that use the shared save.

Modes and Adjustments under Setup > Controls write only the ranges that were changed since the page
last read or saved, then one EEPROM write; a Save with nothing changed writes nothing at all. A
range the page did not touch stays on the flight controller as it was stored -- on Modes that
includes an AUX channel above AUX 13 stored by another tool, which a save used to move to AUX 13.
Reload discards every change -- on Adjustments that includes a slot other than the one shown, which
is read again when it is next selected. While Modes writes its ranges, the page is covered by the
save's progress, as Adjustments is, so a range cannot be changed half-way through a save.

Adjustments and Failsafe send their save through the tool's shared save rather than from the
page: one write for each slot or channel that was changed, then one EEPROM write. Failsafe builds
every write when Save is pressed. Adjustments copies every changed slot when Save is pressed and
builds each slot's write from that copy when its turn comes, one slot at a time, so that a save of
many slots in the tool opened from the dashboard does not run into EdgeTX's instruction limit for a
single call; the shared save offers this to any page whose steps would otherwise be built all at
once. While it runs, the page is covered by the save's progress. A save that worked
reads *Settings saved.* and the notice clears itself after two seconds; one that failed reads *Not
saved* and stays up until it is closed (before, Adjustments put up its own message, and a failed
write on Failsafe said nothing). Back pressed while the save runs is not asked about unsaved
changes; the page is left once the notice has gone. When the tool opened from the dashboard closes
during the save, the save still finishes with the values Save was pressed with. Before, every
write after the first was built from the page only when the one before it was answered: with the
page closed by then, the first slot or channel was changed on the flight controller, the others
were not, and nothing was stored; with the page opened again at once, the remaining writes went out
with that visit's values -- on Adjustments a slot's starting values, which switched the slot off --
and were stored. A change made on a visit opened while an earlier save was still running is kept
when that save finishes; before, it was marked as saved and the next Save did not write it. A page
opened while the notice of a save of the shared kind stands reads the flight controller only once
that is gone: after a save that worked has cleared itself or was dismissed, after a restart, or once a
notice that stays up is closed. Before, it read between two writes, showed values from before the
save, and the next Save could write them back. A save dismissed during its restart shows no notice and
holds nothing, as before: a page opened then can read while the flight controller restarts. After a
save that worked, Failsafe reads the flight controller again if it is still open; Adjustments does
not, as before. In the EdgeTX simulator without a flight controller these two saves behave as on
the other pages that use the shared save.

Modes sends its own chain: one write for each range that was changed, each queued when the one
before it is answered, then one EEPROM write. All of them are put together when Save is pressed, so
what goes out is what stood on the page then, also when the page is left while they are on their
way. A page opened again during that time is covered by *Saving*, and reads the flight controller
once the save is over; before, the remaining writes were built from that visit's values. Save and
Reload pressed in the header while a save runs have no effect (a confirmation the preferences ask
for first is still shown). The save ends without its remaining writes when the link is lost, when
the model arms, or when no answer has come for 30 seconds. The notice then says *Not saved*, which
means that the save was not confirmed: the flight controller may already run ranges it has received,
and after a restart it loads what its EEPROM holds. That can be the new ranges, when only the answer
to the EEPROM write was lost. Reload shows what the flight controller holds at the moment. A tool
opened from the dashboard that was closed meanwhile shows no notice; the page opened again reads the
flight controller.

Blackbox Configuration and Blackbox Logging send their save through the tool's shared save rather
than from the page: Configuration writes its logging settings and then its debug settings, Logging
its logging settings, each built when Save is pressed, then one EEPROM write. While it runs, the
page is covered by the save's progress. A save that worked reads *Settings saved.* and the notice
clears itself after two seconds; one that failed reads *Not saved* and stays up until it is closed
(a failed write said nothing before). Back pressed while the save runs is not asked about unsaved
changes; the page is left once the notice has gone. When the tool opened from the dashboard closes
during the save, the save still finishes with the values Save was pressed with, and its replies no
longer reach what the page's close released. Before, Configuration built its debug settings from
the page only when the first write was answered: with the page closed by then they were not sent
at all, and with the page opened again they went out as that visit's values. A debug settings write
the flight controller refuses now fails the save before the EEPROM write; before, the EEPROM write
followed. After a save that worked, the page reads the flight controller again if it is still open;
if it was closed, its next visit reads. Both pages also end their read when they are left before it
is answered; before, the next read of the chain was still sent after the page had gone, and on
Configuration a visit opened again at once could then refuse Save until Reload. In the EdgeTX
simulator without a flight controller these two saves behave as on the other pages that use the
shared save.

Stats, both Beepers pages and Blackbox Logging send a single write, built when Save is pressed, then
one EEPROM write. Stats and both Beepers pages verify the record before the EEPROM write. They ignore Save and Reload while that runs as well, so every page under Setup >
Controls that saves to the flight controller does: a second Save there used to send the same write
again with a second EEPROM write.

On Stats and both Beepers pages, that write and its EEPROM write are sent by the tool's shared save
rather than by the page. While it runs, the page is covered by the save's progress. A save that
worked reads *Settings saved.* and the notice clears itself after two seconds; one that failed reads
*Not saved* and stays up until it is closed (a failed write said nothing before). Back pressed
while the save runs is not asked about unsaved changes; the page is left once the notice has gone.
When the tool opened from the dashboard closes during the save, the save still finishes, and its
replies no longer reach what the page's close released. After a save that worked, the page reads
the flight controller again if it is still open; if it was closed, its next visit reads. Before, the page
queued the EEPROM write from the write's reply and its read from the EEPROM write's reply, so a page
left in between ran that reply against the state its close had released; the MSP queue catches such
a raise and logs it as a warning. On Stats the flight count kept for the flight record is now set
from the saved value also when the page was closed. In the EdgeTX simulator without a flight
controller these three saves behave as on the other pages that use the shared save.

Autolevel, Main Rotor, PID Bandwidth and PID Controller send their save through the tool's shared
save: one write, built when Save is pressed, then one EEPROM write. The page is marked clean only
once the flight controller has stored the values. A write the flight controller refuses or does
not answer is shown as *Not saved*. Save pressed while their save is still running is ignored.
After a save that worked, the page reads the values back from the flight controller if it is still
open; if it was closed, its next visit reads.

PIDs and Governor under Flight Tuning send their save through the tool's shared save. PIDs verifies
the active profile and written values before EEPROM, and can succeed after a lost write reply.
Governor requires its write reply. The page is marked clean after the flight controller confirms
storage. A refused write or failed verification leaves the edits unsaved. A Save pressed while their save is
still running is ignored. After a successful save, each page reads the values back if it is still
open; if it was closed, its next visit reads.

Rescue and Filters under Flight Tuning > Advanced save through the tool's shared save: Rescue
writes and verifies the rescue profile, Filters writes the filter configuration, then one EEPROM commit.
The page is marked clean only once the flight controller has stored the values. Rescue can succeed
after a lost write reply if its profile and values match. Save pressed while their save is still running is ignored. After a
successful save, each page reads its values back from the flight controller if it is still open;
otherwise its next visit reads them.

Rates and the Table, Dynamics and Cyclic Behaviour pages under Rates (Advanced) send their save
through the tool's shared save: each writes and verifies the active rate profile, then one EEPROM write.
The page is marked clean only once the flight controller has stored the verified values. A lost write
reply can still succeed if the profile and all values match. A Save pressed while the save is still
running is ignored. After a successful save, each page reads the values back if it is still open.

Tail Rotor under Flight Tuning > Advanced sends its save through the tool's shared save: the PID
profile write and, when available, the governor profile write, then one EEPROM commit. Each write
follows a check of the active PID profile and stops the save when the profile has moved (see
*When the profile changes under an open page* above); a write whose reply is lost is not sent
again. The page is marked clean only once the flight controller has stored the values; a refused
or unanswered write or commit is shown as a failed save. A Save pressed while its save is still
running is ignored.
After a successful save, the page reads the values back from the flight controller if it is still
open.

Setup > Telemetry sends its save through the tool's shared save: the telemetry configuration
write, then one EEPROM write, then a restart, because the flight controller sets up its telemetry
sensors and the CRSF telemetry mode only at start-up. The page is marked clean only once the flight
controller has stored the values; a write the flight controller refuses or does not answer is shown
as a failed save. Save pressed while the save is still running is ignored.

General, Ramp Time, Filters and Bypass Curve under Setup > Governor send their save through the
tool's shared save: the governor configuration write (on General also the feature configuration,
when the governor feature changes, with verification of the feature record), then one EEPROM write, then a restart when the written governor
settings differ from what the page read or, on General, when the governor feature changes, because
the flight controller hands both to the running governor only at start-up. A save that changes
nothing does not restart. The page is marked clean only once the flight controller has stored the
values; a refused write, an unanswered governor configuration write or a failed feature verification
is shown as a failed save and leaves the edits unsaved. A Save
pressed while the save is still running is ignored, and a save is refused while the model is armed.
The outcome of a save whose notice was put away with Back is shown as soon as the save ends while
the page is open, also when the page was left and opened again in between. A save that ends after
another flight controller was connected does not change what the tool holds of that board's
governor settings.

Battery, Sources and SmartFuel under Setup > Power send their save through the tool's shared save.
Battery writes and verifies the battery profile when it was selected on the page, then the battery
configuration, and then, on firmware with SmartFuel and when the page could read it on this
visit, the SmartFuel configuration, unchanged: the flight controller applies the minimum and full
cell voltage to its own SmartFuel estimate only when that configuration is written. Sources writes the battery
configuration and SmartFuel its own configuration. One EEPROM write follows; none of the three
restarts the flight controller. The page is marked clean only once the flight controller has
stored the values; a refused write, failed profile verification or unanswered configuration write is
shown as *Not saved*. A Save pressed while
their save is still running is ignored. After a successful save, the page reads its values back
if it is still open.

Battery and SmartFuel also keep values in the connected model's own settings on the SD card: Battery the
consumption reserve, SmartFuel its three tuning values. That part is written only when one of those values
was changed on the page, and before anything goes to the flight controller. If the card refuses the write,
nothing is sent to the flight controller and the notice says the settings file could not be written to the
SD card. The changed card keys are merged into a fresh read of the selected model's file from the
accepted edit baseline. Unrelated settings are preserved, and a conflicting newer value refuses the
card part, including any of SmartFuel's three tuning keys when that group is edited. A save that
changes only the flight controller's values does not write the card, even when its model settings
are unread. A flight
controller without an id gets its part as before; where a value kept on the card was changed, the notice
says the model's settings were not saved, and on SmartFuel the card still owes those values until the page
is reloaded or closed, so the next Save after a complete identified page read writes the tuning values
it still shows first. A read without an identity cannot be used to write an identified board or its card
settings. The board's on-wire identity is verified by the shared save after the separate card part;
if a silently exchanged controller is then detected, the flight-controller write is refused. The
durable card change remains for the previously read model. The save notice reports both parts if the
card was stored and the flight controller's save failed, including a refusal before the first write.
If the EEPROM write was sent but its acknowledgement was lost, it says that the FC did not confirm the save.
When a changed model setting could not be stored because the flight controller gave no id, the warning
stays in the final save notice until acknowledged, even after a successful FC save.

Both *Power* > *Preferences* and *Power* > *Alerts* merge explicit edited rows into the accepted
model file. A fresh read preserves unrelated changes from another page or Lua state. A newer value
of the same edited row refuses the save. An unchanged page makes no card write. On a refused write
the running suite continues with the last accepted settings, and a stopped publication leaves the
older settings marked unread until an accepted reload. These pages use the model identity already
accepted by the connection, and send no flight-controller settings or EEPROM commands.

## ESC temperature announcements

The model-specific warning and critical levels are saved as two independent scalar settings.
The save rereads the selected file and preserves other changes. A conflicting newer level or
an unread store must be resolved before saving. When only model levels change, the radio's
settings file is untouched. The hosted tool writes mixed model and radio changes in successive
passes and keeps the save pending until both parts finish.

## ESC Configurator pages

*Setup* > *ESC & Motors* > *ESC Tools* opens one page per ESC firmware. What the pages do alike is in one file,
`app/pages/setup/esc_motors/esc_tools/esc_page.lua`: the safety notice, choosing the ESC, the read, the save and the
top of the page. A maker's page names its ESC and draws its settings; *OMP*, *XDFly* and *ZTW* have the same block and share
one page. The block is read as any page's settings are, and the change of a setting stands over a short loss of the link.

These pages do not use the shared Save action above; each writes the ESC's whole parameter block over MSP, not the
settings that were changed. Before the primary parameter write, the shared page identity
admission checks a fresh FC UID against the accepted read. The manufacturer-specific write,
readback and forwarding sequence keeps its existing protocol. Two rules follow from that.

AM32, Scorpion and YGE also keep the reported current limit and its origin in the selected model's
SD-card settings. The parameter request captures the identified link and the accepted card pair;
its reply must still belong to that link and current page read. The pair is merged into a fresh
read of the same model file, preserving unrelated keys and refusing a conflicting newer pair.
An absent field, a partial no-limit reply or a retired observation does not update the model file. These card changes use their
own model-settings store; they neither add to nor repeat the manufacturer parameter writes.

A page reads the block only if it is that ESC's. The flight controller names the ESC family it
detected in the first byte of the block, and the *AM32*, *BLHeli_S*, *Bluejay*, *Flyrotor*,
*Hobbywing V5*, *OMP*, *Scorpion*, *XDFly*, *YGE* and *ZTW* pages -- all ten -- refuse a reply
from another family rather than decoding it with their own field list. BLHeli_S and Bluejay
report the same family, so those two decide on the ESC's main revision instead. After a refused
read the page says that the settings could not be read and shows none; use the page for
the ESC that is actually fitted.

On every ESC Configurator page, Save is refused until the read of the current visit has
succeeded, and reports the reason. Without a link it says that the values could not be sent, and the change stands. A block that was never read cannot be written back: every
setting the page does not itself show would go to the ESC as zero. The page is kept between
visits, so a block read on an earlier one does not authorise a save on a later one: a read that
fails -- a different ESC, another *ESC Target*, an ESC that did not answer -- cannot be saved
from what the previous one sent. The settings on screen, the ESC's name and its firmware go
when the page is left as well, so a visit whose read fails does not show the previous ESC's either.
A YGE block that ends before the length it names is shown as far as it goes and cannot be saved: what is missing would go to
the ESC as zero.

An answer does not say which of two ESCs it came from. On AM32, BLHeli_S and Bluejay the read therefore begins only once the
flight controller has acknowledged the selection of the ESC, and choosing the other one drops what was asked before.

The ESC Tools grid lights AM32, Goosky, BLHeli_S and Bluejay together on *BLHELI32*, because what
lights them is the ESC telemetry protocol, which they share; *GOOSKY* lights AM32 and Goosky alone.
The Goosky tile opens the AM32 page, so all of this holds for it as it does for AM32. Which of the
pages fits is still the pilot's choice; on the BLHeli_S and Bluejay pages these checks make a wrong choice visible
instead of writing it to the ESC.

A save that was pressed is carried out also when the page is left before the flight controller has said who it is, as long as
the same one stays on the link; if it comes to nothing, the tool says so when it is opened again.
The answer to a parameter write changes nothing on the page that was left. On AM32, BLHeli_S and Bluejay it no
longer starts the reset that follows a save on a page that stays open, so the next visit runs the
full connection sequence; on FlyRotor, Hobbywing V5, Scorpion and YGE it does not send the read that follows a
save. Before, the answer ran against the closed page and stopped with an error in the log, and on
AM32, BLHeli_S and Bluejay the next visit ran that post-save reset in place of its connection
sequence. The same holds when the page is left while that post-save reset is still out: its answer,
or its refusal, no longer sets the connection state of the page that was left.

## Live overrides

The mixer, servo and motor override controls share the fresh UID admission at entry.
A changed link or identity retires the admitted live session. Live values are withheld from
an unrelated connection. The original release and rollback operations keep their board-bound
cleanup policy.

The page shows a servo or mixer override as on once the flight controller has acknowledged it for every input, and
sends changed values live only from then on. Where it is not acknowledged, the page releases it and says that it was
not started.

A servo or mixer override of a setup page holds for three seconds and is renewed after one, so it ends by
itself once nobody renews it. The time is longer, up to nine seconds, where the link takes more than about 0.2
seconds for an answer, or loses the first one, and nine for a flight controller that does not give its id. A request
of the page whose answer is lost, in a Save for example, can take longer than that: the override then ends, and what was saved is
not affected. The time counts from the last write the flight controller has acknowledged. When it has run out,
the page releases the override and says that it has ended; it is never switched on again unasked. Whether the
firmware knows such a time is asked each time an override is switched on, as the setup assistant does
(`lib/override_timeout.lua`), because the API version does not tell. Firmware without it gets one write per
input, as before, and holds until it is released or restarted. The motor override has always ended by itself.

A page hands its outputs back as it closes. Where the radio's instruction limit stops that, it is done once more in
the same pass (`app/pages/init.lua`, `ui/home.lua`, `widgets/dashboard/tool_host.lua`).

## Scope

The shared check protects the Save action from absent page data. The page identity admission
also checks the ownership of a queued ESC parameter write before dispatch. ESC encoding,
validation of individual parser fields and telemetry-catalog issues have separate fixes.

Checked against RFSuite 0.1.7. Related: [issue 273](https://github.com/rotorflight/rotorflight-lua-edgetx-suite/issues/273).
