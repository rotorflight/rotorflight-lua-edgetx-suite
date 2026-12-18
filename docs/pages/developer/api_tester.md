---
title: API Tester
sidebar_label: API Tester
sidebar_position: 20
---

# API Tester

Reads a selected MSP API so you can inspect its returned values
and see whether the read succeeded or failed.

## Where to find it

*System* → *Developer* → *API Tester*

Not listed at all until *Developer Tools* is switched on under *System* → *Settings* →
*General*. Greyed out until the flight controller answers. Read-only while the model is armed.

## Settings

| Setting | What it does |
| --- | --- |
| API | Choose the API to read. The list is built over a few moments when the page opens and stays blank until it is ready. It contains APIs with a read command and a reply parser. Modules that only write, such as reboot or EEPROM write, and the ESC parameter APIs are not offered. The first API in the list is selected automatically. |
| Test | Press to read the selected API. The suite may use a cached reply or retry the request. Test presses are ignored until the finished list has been drawn and while a read is pending. |

Four APIs (`name`, `feature_config`, `advanced_config` and `pid_tuning`) can show a previously
received reply from the suite's response cache without sending a new request to the flight controller.

## What it shows

| Row | What it shows |
| --- | --- |
| Status | Above *Read Result*: *Idle* before a test, *Reading* followed by the API name during a read, *OK: n fields* on completion (with the number of fields shown), *Error* on a failed read or if Test is pressed with no API selected, or *Load failed* if the API cannot be loaded or MSP is unavailable. |

During loading, the message reads *Reading live data 0/1*.
The *Read Result* section can be expanded or collapsed and shows the response rows.

| Row | What it shows |
| --- | --- |
| Info | Initially *Choose an API and press Test*. With no API selected, *Test* shows *No API selected*. If a reply produces no parsed result or no fields to show, it says *No parsed result* or *Read completed with 0 fields*. |
| Status | *Waiting for response* during a read, or *Read failed* on a failed read. |
| Error | The reason the read or load failed. |
| Parsed fields | One row per parsed field, with its name and value, excluding the raw buffer. The fields `status`, `info`, `error` and `value`, when present, appear first in that order, followed by the remaining fields alphabetically. Tables appear as `<table>` and booleans as `true` or `false`. |

The loading wait gives up after eight seconds and shows *Loading failed: Timeout*. If the read
completes successfully after that, its result replaces the timeout notice.

When a read fails, the status changes to *Error*, the result shows *Read failed*, and the *Error*
row and the *Loading failed* notice name the reason, for example `max_retries` (no reply) or
`refused` (the flight controller answered with an error). Reads that need an index, such as a
single servo's or a single mixer input's configuration, are sent without one and fail.

## Notes

- **The test only reads.** It never writes to the flight controller.

*Documented against RFSuite 0.3.1.*
