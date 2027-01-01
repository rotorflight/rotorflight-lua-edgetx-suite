---
title: Stats
sidebar_label: Stats
sidebar_position: 60
---

# Stats

Update the flight statistics recorded by the flight controller.

## Where to find it

*Configuration* → *Setup* → *Controls* → *Stats*

In the menu from user level *Intermediate*.
Read-only while the model is armed. Editing and saving require MSP API 12.09 or later.

## Settings

| Setting | What it does |
| --- | --- |
| Flight Count | Number of flights recorded by the flight controller, from 0 to 1,000,000,000. |
| Total Flight Time | Total recorded flight time in seconds, from 0 to 1,000,000,000. |

## Notes

- Save requires a complete statistics record. Read it again if the controller identifies itself after the page was read.
- Save stores the changed count or time together with the other values as the page has read them, so open the page or press Reload behind a flight before saving. It does not reboot the flight controller.
- Reload reads the record from the controller and discards unsaved edits.
