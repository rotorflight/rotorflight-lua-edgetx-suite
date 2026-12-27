---
title: Motor Override
sidebar_label: Motor Override
---

# Motor Override

Test one motor directly, for example to check its direction or to teach an ESC its throttle
range. Remove the blades, secure the model and stand clear before enabling the override.

## Where to find it

*Configuration* → *Setup* → *ESC & Motors* → *Motor Override*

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

If nothing was sent for a second, for example while the question on Reload stood over the tool, the
flight controller has stopped the motor. The throttle then goes back to 0%, and the motor starts only
when it is turned up again.

The throttle also goes back to 0% when it is above 0% and no answer to a value of the override has
arrived for two seconds, although the link still counts as up. The page cannot tell whether the motor
still turns, so it sends zeros from then on. An answer that arrives late counts as well.

One gap is left. The flight controller stops the motor when it gets no value for more than a second.
If values get through again before the page has gone back to 0%, the motor starts again by itself. That
is possible for up to about two seconds behind the last value, on a slow link for more than three.

Switching off, reloading or leaving sets the selected motor to zero, once a value was sent for it.
The zero is sent twice, and each of the two up to three more times while it has no answer. The
flight controller also ends the override by itself one second after the last value or zero it got,
whichever motor that was for. An override that is switched on again right away therefore starts a
second later at the earliest.

*Documented against RFSuite 0.1.7.*
