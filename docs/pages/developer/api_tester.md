---
title: API Tester
sidebar_label: API Tester
sidebar_position: 20
---

# API Tester

Reads a selected MSP API from the flight controller so you can inspect its live values
and see whether the read succeeded or failed.

## Where to find it

*System* → *Developer* → *API Tester*

Not listed at all until *Developer Tools* is switched on under *System* → *Settings* →
*General*. Greyed out until the flight controller answers. Read-only while the model is armed.

## Settings

| Setting | What it does |
| --- | --- |
| API | Choose the API to read. The list is built over a few moments when the page opens and stays blank until it is ready. It contains APIs that read and show a reply. Modules that only write, such as reboot or EEPROM write, and the ESC parameter APIs are not offered. The first API in the list is selected automatically. |
| Test | Press to read the selected API once from the flight controller. |

## What it shows

| Row | What it shows |
| --- | --- |
| Status | Above *Read Result*: *Idle* before a test, *Reading* followed by the API name during a read, *OK: n fields* on completion (with the number of fields shown), *Error* on a failed read, or *Load failed* if the API cannot be loaded or MSP is unavailable. |

While the page waits for a reply, the loading message reads *Reading live data*.
The *Read Result* section can be expanded or collapsed and shows the response rows.

| Row | What it shows |
| --- | --- |
| Info | Initially *Choose an API and press Test*. With no API selected, *Test* shows *No API selected*. If a reply produces no parsed result or no fields to show, it says *No parsed result* or *Read completed with 0 fields*. |
| Status | *Waiting for response* during a read, or *Read failed* on a failed read. |
| Error | The reason the read or load failed. |
| Parsed fields | One row per parsed field, with its name and value, excluding the raw buffer. Tables appear as `<table>` and booleans as `true` or `false`. |

If the loading wait times out, the page shows *Loading failed: Timeout*. A read given up
after unanswered attempts reports `max_retries` as its error.

## Notes

- **The test only reads.** It never writes to the flight controller.
