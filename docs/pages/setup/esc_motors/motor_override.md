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
| Enable motor override | Requests confirmation and checks the current FC identity before starting the override. |
| Throttle | Drives the selected motor from 0% to 100% while the override is active. |

The override is refreshed while the session is active. Changing the connection retires the
session, so a new adjustment requires a fresh read and confirmation. Each refresh sends the
throttle as it is set at that moment; an earlier value is not sent again when its answer is lost.

Switching off, reloading or leaving returns the motors to zero, the selected one first. Such a
zero is sent up to three more times while it has no answer. The flight controller also stops the
override one second after the last refresh.

*Documented against RFSuite 0.1.7.*
