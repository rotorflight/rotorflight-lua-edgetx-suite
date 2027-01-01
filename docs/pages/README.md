---
title: Menu
sidebar_label: Menu
---

# Menu

For the shared Save action, read [Saving configuration](../reference/saving.md).

One file per page, at the path of the page under `src/rfsuite/app/pages/` with `.md`
appended: the page `setup/power/smartfuel/page.lua` is documented in
`docs/pages/setup/power/smartfuel.md`. Menu entries that only open a submenu have no file.
On the website these files are listed under *Menu*, in the menus, the order and the
titles the tool shows; the folders here follow the page sources instead.

**Status:** which pages are reachable, and which of them have a file here, is listed in the
generated [menu structure](../reference/menu-structure.md), which CI keeps current. A page with
an in-app help text behind the `?` in the header starts its file from that text; the others
start from the page source.
**Status:** 97 reachable pages, 56 written. 81 of them carry an in-app help text behind the
**Status:** 97 reachable pages, 42 written. 81 of them carry an in-app help text behind the
**Status:** 97 reachable pages, 43 written. 81 of them carry an in-app help text behind the
`?` in the header, which is the text to start a page file from; the others start from the
page source.

The help text opens as a page of its own, titled with the page it belongs to. EXIT returns to
that page, and so does the X at the top right of the header on a touch screen. A text taller
than the screen is read on by turning the rotary encoder, one line of the text per step in
either direction (the line marker in the focus colour shows where), or by dragging on a touch
screen.

On a page longer than the screen, some switches and choices redraw the page when they are
changed, for example to show or hide the rows that depend on them. The page then stays scrolled
where it was. The rotary focus does not: after such a redraw it is on the page's first control
again, which may be above the part of the page on screen. The next turn of the wheel moves the view
back to it, and ENTER pressed before any turn acts on that first control. Another view of the same page
(the next window of the flight log list, a log's statistics, the view Back returns to), a page
opened again, or another page starts at its top.

The *Conditions* column names what hides, greys out or locks a page; the sentences to use in
a page file are in [_template.md](../_template.md), and the mechanics are explained in
[reference/](../reference/README.md) (`hidden-and-locked-pages.md`, to write).

## Configuration → Flight Tuning

| Page | File | In-app help | Conditions | Status |
| --- | --- | --- | --- | --- |
| PIDs | [flight_tuning/pids.md](flight_tuning/pids.md) | yes | from user level Intermediate, read-only while armed | written |
| Rates | [flight_tuning/rates.md](flight_tuning/rates.md) | yes | read-only while armed | written |
| Tune Advisor | [flight_tuning/tune_advisor.md](flight_tuning/tune_advisor.md) | yes | read-only while armed, needs MSP API 12.10 | written |
| Governor | [flight_tuning/governor.md](flight_tuning/governor.md) | yes | read-only while armed, needs MSP API 12.09 | written |
| Advanced → Filters | `flight_tuning/advanced/filters.md` | yes | from user level Advanced, read-only while armed | to write |
| Governor | `flight_tuning/governor.md` | yes | read-only while armed, needs MSP API 12.09 | to write |
| Advanced → Filters | [flight_tuning/advanced/filters.md](flight_tuning/advanced/filters.md) | yes | from user level Advanced, read-only while armed | written |
| Advanced → PID Controller | [flight_tuning/advanced/pid_controller.md](flight_tuning/advanced/pid_controller.md) | yes | from user level Advanced, read-only while armed | written |
| Advanced → PID Bandwidth | [flight_tuning/advanced/pid_bandwidth.md](flight_tuning/advanced/pid_bandwidth.md) | yes | from user level Advanced, read-only while armed | written |
| Advanced → Autolevel | [flight_tuning/advanced/autolevel.md](flight_tuning/advanced/autolevel.md) | yes | from user level Advanced, read-only while armed | written |
| Advanced → Main Rotor | [flight_tuning/advanced/main_rotor.md](flight_tuning/advanced/main_rotor.md) | yes | from user level Advanced, read-only while armed | written |
| Advanced → Tail Rotor | [flight_tuning/advanced/tail_rotor.md](flight_tuning/advanced/tail_rotor.md) | yes | from user level Advanced, read-only while armed | written |
| Advanced → Rescue | [flight_tuning/advanced/rescue.md](flight_tuning/advanced/rescue.md) | yes | from user level Advanced, read-only while armed | written |
| Advanced → Rates (Advanced) → Advanced | `flight_tuning/advanced/rates_advanced/advanced.md` | yes | from user level Advanced, read-only while armed | to write |
| Advanced → Rates (Advanced) → Cyclic Behaviour | `flight_tuning/advanced/rates_advanced/cyclic_behaviour.md` | yes | from user level Advanced, read-only while armed | to write |
| Advanced → Rates (Advanced) → Rate Table | `flight_tuning/advanced/rates_advanced/table.md` | yes | from user level Advanced, read-only while armed | to write |
| Advanced → Rescue | `flight_tuning/advanced/rescue.md` | yes | from user level Advanced, read-only while armed | to write |
| Advanced → Rates (Advanced) → Advanced | [flight_tuning/advanced/rates_advanced/advanced.md](flight_tuning/advanced/rates_advanced/advanced.md) | yes | from user level Advanced, read-only while armed | written |
| Advanced → Rates (Advanced) → Cyclic Behaviour | [flight_tuning/advanced/rates_advanced/cyclic_behaviour.md](flight_tuning/advanced/rates_advanced/cyclic_behaviour.md) | yes | from user level Advanced, read-only while armed | written |
| Advanced → Rates (Advanced) → Rate Table | [flight_tuning/advanced/rates_advanced/table.md](flight_tuning/advanced/rates_advanced/table.md) | yes | from user level Advanced, read-only while armed | written |

## Configuration → Setup

| Page | File | In-app help | Conditions | Status |
| --- | --- | --- | --- | --- |
| Configuration | [setup/configuration.md](setup/configuration.md) | yes | read-only while armed | written |
| Radio Config | [setup/radio_config.md](setup/radio_config.md) | yes | read-only while armed | written |
| Telemetry | [setup/telemetry.md](setup/telemetry.md) | yes | from user level Intermediate, read-only while armed | written |
| Accelerometer | [setup/accelerometer.md](setup/accelerometer.md) | yes | from user level Intermediate, read-only while armed | written |
| Alignment | [setup/alignment.md](setup/alignment.md) | yes | from user level Intermediate, read-only while armed | written |
| Ports | [setup/ports.md](setup/ports.md) | yes | from user level Intermediate, read-only while armed | written |
| Mixer → Swash | [setup/mixer/swash.md](setup/mixer/swash.md) | no | read-only while armed | written |
| Mixer → Geometry | [setup/mixer/swashgeometry.md](setup/mixer/swashgeometry.md) | yes | read-only while armed | written |
| Mixer → Tail | [setup/mixer/tail.md](setup/mixer/tail.md) | yes | from user level Intermediate, read-only while armed | written |
| Mixer → Trims | [setup/mixer/trims.md](setup/mixer/trims.md) | yes | from user level Intermediate, read-only while armed | written |
| Servos → PWM Output | [setup/servos/pwm.md](setup/servos/pwm.md) | yes | from user level Intermediate, read-only while armed | written |
| Servos → BUS Output | [setup/servos/bus.md](setup/servos/bus.md) | yes | from user level Advanced, read-only while armed | written |
| Controls → Modes | [setup/controls/modes.md](setup/controls/modes.md) | yes | read-only while armed | written |
| Controls → Adjustments | [setup/controls/adjustments.md](setup/controls/adjustments.md) | yes | from user level Intermediate, read-only while armed | written |
| Controls → Failsafe | [setup/controls/failsafe.md](setup/controls/failsafe.md) | yes | read-only while armed | written |
| Controls → Beepers → Configuration | [setup/controls/beepers/configuration.md](setup/controls/beepers/configuration.md) | yes | from user level Advanced, read-only while armed | written |
| Controls → Beepers → ESC Beacon | [setup/controls/beepers/dshot.md](setup/controls/beepers/dshot.md) | yes | from user level Advanced, read-only while armed | written |
| Controls → Blackbox → Configuration | [setup/controls/blackbox/configuration.md](setup/controls/blackbox/configuration.md) | yes | read-only while armed | written |
| Controls → Blackbox → Logging | [setup/controls/blackbox/logging.md](setup/controls/blackbox/logging.md) | yes | read-only while armed | written |
| Controls → Blackbox → Status | [setup/controls/blackbox/status.md](setup/controls/blackbox/status.md) | yes | read-only while armed | written |
| Controls → Stats | [setup/controls/stats.md](setup/controls/stats.md) | yes | from user level Intermediate, read-only while armed | written |
| Power → Battery | [setup/power/battery.md](setup/power/battery.md) | yes | read-only while armed | written |
| Power → Alerts | [setup/power/alerts.md](setup/power/alerts.md) | yes | always available | written |
| Power → Sources | [setup/power/sources.md](setup/power/sources.md) | yes | read-only while armed | written |
| Power → SmartFuel | [setup/power/smartfuel.md](setup/power/smartfuel.md) | yes | from user level Intermediate, read-only while armed, needs MSP API 12.09 | written |
| Power → Preferences | [setup/power/preferences.md](setup/power/preferences.md) | yes | from user level Intermediate, always available | written |
| ESC & Motors → Throttle | [setup/esc_motors/throttle.md](setup/esc_motors/throttle.md) | yes | from user level Intermediate, read-only while armed | written |
| ESC & Motors → Telemetry | [setup/esc_motors/telemetry.md](setup/esc_motors/telemetry.md) | yes | from user level Intermediate, read-only while armed | written |
| ESC & Motors → RPM | [setup/esc_motors/rpm.md](setup/esc_motors/rpm.md) | yes | from user level Intermediate, read-only while armed | written |
| ESC & Motors → ESC Tools → AM32 | [setup/esc_motors/esc_tools/escmfg/am32.md](setup/esc_motors/esc_tools/escmfg/am32.md) | yes | from user level Advanced, read-only while armed, lit for two ESC telemetry protocols | written |
| ESC & Motors → ESC Tools → BLHeli_S | [setup/esc_motors/esc_tools/escmfg/blheli_s.md](setup/esc_motors/esc_tools/escmfg/blheli_s.md) | no | from user level Advanced, read-only while armed, lit for one ESC telemetry protocol | written |
| ESC & Motors → ESC Tools → Bluejay | [setup/esc_motors/esc_tools/escmfg/bluejay.md](setup/esc_motors/esc_tools/escmfg/bluejay.md) | no | from user level Advanced, read-only while armed, lit for one ESC telemetry protocol | written |
| ESC & Motors → ESC Tools → Flyrotor | [setup/esc_motors/esc_tools/escmfg/flrtr.md](setup/esc_motors/esc_tools/escmfg/flrtr.md) | no | from user level Advanced, read-only while armed, lit for one ESC telemetry protocol | written |
| ESC & Motors → ESC Tools → Goosky | the AM32 page, [setup/esc_motors/esc_tools/escmfg/am32.md](setup/esc_motors/esc_tools/escmfg/am32.md) | yes | from user level Advanced, read-only while armed, lit for two ESC telemetry protocols | written |
| ESC & Motors → ESC Tools → Hobbywing V5 | [setup/esc_motors/esc_tools/escmfg/hw5.md](setup/esc_motors/esc_tools/escmfg/hw5.md) | no | from user level Advanced, read-only while armed, lit for one ESC telemetry protocol | written |
| ESC & Motors → ESC Tools → OMP | [setup/esc_motors/esc_tools/escmfg/omp.md](setup/esc_motors/esc_tools/escmfg/omp.md) | no | from user level Advanced, read-only while armed, lit for one ESC telemetry protocol | written |
| ESC & Motors → ESC Tools → Scorpion | [setup/esc_motors/esc_tools/escmfg/scorp.md](setup/esc_motors/esc_tools/escmfg/scorp.md) | yes | from user level Advanced, read-only while armed, lit for one ESC telemetry protocol | written |
| ESC & Motors → ESC Tools → XDFly | [setup/esc_motors/esc_tools/escmfg/xdfly.md](setup/esc_motors/esc_tools/escmfg/xdfly.md) | no | from user level Advanced, read-only while armed, lit for one ESC telemetry protocol | written |
| ESC & Motors → ESC Tools → YGE | [setup/esc_motors/esc_tools/escmfg/yge.md](setup/esc_motors/esc_tools/escmfg/yge.md) | yes | from user level Advanced, read-only while armed, lit for one ESC telemetry protocol | written |
| ESC & Motors → ESC Tools → ZTW | [setup/esc_motors/esc_tools/escmfg/ztw.md](setup/esc_motors/esc_tools/escmfg/ztw.md) | no | from user level Advanced, read-only while armed, lit for one ESC telemetry protocol | written |
| ESC & Motors → ESC Tools → ESC Configurator (the shared run page) | `setup/esc_motors/esc_tools/run.md` | no | read-only while armed | to write |
| ESC & Motors → Motor Override | [setup/esc_motors/motor_override.md](setup/esc_motors/motor_override.md) | yes | from user level Advanced, read-only while armed, needs MSP API 12.09 | written |
| ESC & Motors → SRXL2 ESC | [setup/esc_motors/srxl2.md](setup/esc_motors/srxl2.md) | yes | from user level Advanced, read-only while armed, needs MSP API 12.10, lit for the SRXL2 ESC telemetry protocol | written |
| Governor → General | [setup/governor/general.md](setup/governor/general.md) | yes | read-only while armed | written |
| Governor → Ramp Time | [setup/governor/time.md](setup/governor/time.md) | yes | from user level Intermediate, read-only while armed | written |
| Governor → Filters | [setup/governor/filters.md](setup/governor/filters.md) | yes | from user level Intermediate, read-only while armed | written |
| Governor → Bypass Curve | [setup/governor/curves.md](setup/governor/curves.md) | yes | from user level Intermediate, read-only while armed | written |
| Model | [setup/model.md](setup/model.md) | yes | needs the flight controller, read-only while armed | written |
| GPS | [setup/gps.md](setup/gps.md) | yes | from user level Intermediate, read-only while armed | written |

## Configuration → Wizards

| Page | File | In-app help | Conditions | Status |
| --- | --- | --- | --- | --- |
| Helicopter Setup (complete, 19 steps, history) | [helicopter_setup.md](helicopter_setup.md) | yes | preview switch *Setup Assistant*, connected/disarmed, needs MSP API 12.10 (offered from 12.09, then shows *Firmware too old*) | written |
| Alerts Setup (complete, one per topic) | [alerts_setup.md](alerts_setup.md) | no (explains on its cards) | locked while armed | written |

## System → Tools

| Page | File | In-app help | Conditions | Status |
| --- | --- | --- | --- | --- |
| Copy Profiles | [tools/copy_profiles.md](tools/copy_profiles.md) | yes | from user level Intermediate, needs the flight controller, read-only while armed | written |
| Select Profile | [tools/select_profile.md](tools/select_profile.md) | yes | needs the flight controller, read-only while armed | written |
| Flight Log | [tools/flight_log.md](tools/flight_log.md) | yes | read-only while armed | written |
| Diagnostics → FBL Status | [tools/diagnostics/fblstatus.md](tools/diagnostics/fblstatus.md) | yes | from user level Intermediate, needs the flight controller, read-only while armed | written |
| Diagnostics → RF Status | `tools/diagnostics/rfstatus.md` | yes | from user level Intermediate, needs the flight controller, read-only while armed | to write |
| Diagnostics → ELRS Link | [tools/diagnostics/elrs_link.md](tools/diagnostics/elrs_link.md) | yes | from user level Intermediate, read-only while armed | written |
| Diagnostics → Validate Sensors | [tools/diagnostics/validate_sensors.md](tools/diagnostics/validate_sensors.md) | yes | from user level Intermediate, needs the flight controller, read-only while armed | written |
| Diagnostics → SmartFuel | `tools/diagnostics/smartfuel.md` | no | from user level Intermediate, needs the flight controller, read-only while armed, needs MSP API 12.09 | to write |
| Diagnostics → CRSF Sensors | [tools/diagnostics/crsf_sensors.md](tools/diagnostics/crsf_sensors.md) | yes | from user level Intermediate, needs the flight controller, read-only while armed, needs MSP API 12.10 | written |
| Diagnostics → System Status | [tools/diagnostics/system_status.md](tools/diagnostics/system_status.md) | yes | from user level Intermediate, read-only while armed; the sensors need MSP API 12.10 | written |
| Diagnostics → Session Logs | [tools/diagnostics/session_logs.md](tools/diagnostics/session_logs.md) | yes | from user level Intermediate, always available | written |
| Diagnostics → Info | [tools/diagnostics/info.md](tools/diagnostics/info.md) | yes | from user level Intermediate, read-only while armed | written |

## System → Logs

| Page | File | In-app help | Conditions | Status |
| --- | --- | --- | --- | --- |
| Logs (the telemetry CSV browser) | [logs.md](logs.md) | yes | always available | written |

## System → Settings

| Page | File | In-app help | Conditions | Status |
| --- | --- | --- | --- | --- |
| General | [settings/general.md](settings/general.md) | yes | always available | written |
| Dashboard → Theme | [settings/dashboard/theme.md](settings/dashboard/theme.md) | yes | always available | written |
| Dashboard → Settings (one page per configurable theme) | [settings/dashboard/settings.md](settings/dashboard/settings.md) | yes | always available | written |
| Dashboard → Settings → Per-Model Settings (and each theme's settings for the model) | [settings/dashboard/overrides.md](settings/dashboard/overrides.md) | yes | always available | written |
| Dashboard → Quick Settings | [settings/dashboard/quick_menu.md](settings/dashboard/quick_menu.md) | yes | always available | written |
| Dashboard → Keys | [settings/dashboard/keys.md](settings/dashboard/keys.md) | yes | always available | written |
| Dashboard → Standby screen | [settings/dashboard/standby.md](settings/dashboard/standby.md) | yes | always available | written |
| Dashboard → In-Flight Tuning | [settings/dashboard/inflight.md](settings/dashboard/inflight.md) | yes | preview switch *In-flight tuning* | written |
| Localization | [settings/localization.md](settings/localization.md) | yes | always available | written |
| Audio → Volume | [settings/audio/volume.md](settings/audio/volume.md) | yes | from user level Intermediate, always available | written |
| Audio → Events → On Connect | `settings/audio/events/connect.md` | yes | from user level Intermediate, always available | to write |
| Audio → Events → Arming | `settings/audio/events/arming.md` | yes | from user level Intermediate, always available | to write |
| Audio → Events → Governor | `settings/audio/events/governor.md` | yes | from user level Intermediate, always available | to write |
| Audio → Events → Voltage | `settings/audio/events/voltage.md` | yes | from user level Intermediate, always available | to write |
| Audio → Events → Profiles | `settings/audio/events/profiles.md` | yes | from user level Intermediate, always available | to write |
| Audio → Events → ESC | `settings/audio/events/esc.md` | yes | from user level Intermediate, always available | to write |
| Audio → Events → Adjustments | `settings/audio/events/adjustment.md` | yes | from user level Intermediate, always available | to write |
| Audio → Events → SmartFuel | [settings/audio/events/fuel.md](settings/audio/events/fuel.md) | yes | from user level Intermediate, always available | written |
| Audio → Events → Link | `settings/audio/events/link.md` | yes | from user level Intermediate, always available | to write |
| Audio → Events → Rescue | [settings/audio/events/rescue.md](settings/audio/events/rescue.md) | yes | from user level Intermediate, always available | written |

## System → Developer

| Page | File | In-app help | Conditions | Status |
| --- | --- | --- | --- | --- |
| MSP Speed | [developer/msp_speed.md](developer/msp_speed.md) | yes | hidden until *Developer Tools* is on, needs the flight controller, read-only while armed | written |
| API Tester | [developer/api_tester.md](developer/api_tester.md) | yes | hidden until *Developer Tools* is on, needs the flight controller, read-only while armed | written |
| MSP Experiments | `developer/msp_experiments.md` | yes | hidden until *Developer Tools* is on, needs the flight controller, read-only while armed | to write |
| Settings | [developer/developer_settings.md](developer/developer_settings.md) | yes | hidden until *Developer Tools* is on | written |

## Not documented on purpose

Page directories that exist in the source but cannot be reached from the menu, and therefore
get no file: `settings/shortcuts` (its entry is disabled and hidden), `settings/activelook`
and `settings/dashboard/page.lua` (not registered), and `tools/diagnostics/fblsensors` (its
entry is commented out in the manifest). If one of them is wired up, it gets a file then.
