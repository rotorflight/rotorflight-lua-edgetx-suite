---
title: Motor Override
sidebar_label: Motor Override
---

# Motor Override

Test one motor directly, for example to check its direction or to teach an ESC its throttle
range. Remove the blades, secure the model and stand clear before enabling the override.

## Where to find it

*Configuration* → *Setup* → *ESC & Motors* → *Motor Override*

In the menu from user level *Advanced*.
Available from MSP API 12.09. Read-only while the model is armed.

## Settings

| Setting | What it does |
| --- | --- |
| Motor | Selects the motor before enabling the override, when more than one motor is configured. |
| Enable motor override | Requests confirmation and checks the current FC identity before starting the override. Switching it off takes effect without a question. |
| Throttle | Drives the selected motor from 0% to 100% while the override is active. |

The override is refreshed while the session is active. Changing the connection retires the
session, so a new adjustment requires a fresh read and confirmation. Each refresh sends the
throttle as it is set when it goes out, and a change made just then goes out with the next one. While
it stands at 0%, no earlier value is sent.

EdgeTX does not run the suite while a window of the radio stands over it or while the power button is
held. If nothing was sent for a second, the flight controller has stopped the motor. The throttle then
goes back to 0%, the override stays on, and the motor starts only when the throttle is turned up again.
The second counts from the last value that went out completely, so a shorter pause can be enough: about
0.7 seconds on a good link, and less on a slow one.
A `?` in a row would open such a window, so the rows of this page have none. The `?` in the header does
not interrupt the override.

The throttle also goes back to 0% when it is above 0% and no answer to a value of the override has
arrived for two seconds, although the link still counts as up. The page cannot tell whether the motor
still turns, so it sends zeros from then on. An answer that arrives late counts as well.

Two gaps are left. In both the flight controller has stopped the motor, and the next value starts it again.

- A value is lost on the way, and more than a second passes between two that arrive. On a slow link a
  single lost one can be enough. This is possible for a little more than two seconds behind the last
  value, on a slow link for more than three. Then the throttle is back at 0%.
- The model is armed and disarmed again before the page has seen it.

Switching off, reloading or leaving sets the selected motor to zero, once a first value was queued for it.
The zero is sent twice, and each of the two up to three more times while it has no answer. The
flight controller also ends the override by itself one second after the last value or zero it got,
whichever motor that was for. An override that is switched on again right away therefore starts a
second later at the earliest. For the same reason another motor that something else has overridden,
the Configurator for example, goes on turning while this page sends values. The page does not set it to
zero.

*Documented against RFSuite 0.1.7.*
