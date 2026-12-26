---
title: Page states and save answers
sidebar_label: Page states and save answers
---

# Page states and save answers

The host (`ui/home.lua`) draws what stands in a page's place while the page has nothing to show, and it makes the
notice of every save. A page names its state and its reason and draws neither.

## `getViewState(requestRebuild, i18n, menu, preferences, armed)`

Optional. The host asks it once per build, before `build`. Without an answer the page is built.

| Answer | The host draws |
| --- | --- |
| `"loading", progress, text` | the loading view; `progress` is 0 to 1 or a function that returns it, `text` says what is being read |
| `"saving", progress, text` | the same with the title of a save, for a write the save pipeline does not carry |
| `"waiting", nil, text` | the loading view without a bar |
| `"working", progress, text, title` | a task of the page's own under its own title, such as a calibration; no bar where `progress` is nil |
| `"failed", nil, heading` | the heading, where there is one, and *Could not read the settings from the flight controller* |
| `"notice", title, text, press` | a message with *OK*; `press` is called when it is read away |
| `"notSaved", reason, nil, press` | the notice of a save that ended without the save pipeline: *Not saved*, or *Save not confirmed* for `write_unconfirmed`, with the sentence of the reason |

`"notice"` is for warnings and information. A save that failed is never one: it names its reason.

A page with a frame of its own (`hideSuiteFrame`) gets the host's frame while it names a state, so that the way back and Reload
stay on the screen.

A failed read needs no answer of the page. If a read of the page's visit was given up or refused, or its reply could not
be read, and the page names no state and its `canSave` says no, the host draws the sentence of `"failed"` in place of
the starting values. *Reload* reads again. A read that fails while the page has its values, so that it can be saved,
changes nothing on the screen.

A page that starts its first read when it opens does so here, since `build` is not called in that pass.
Plain values are returned, no table. An answer that raises is treated like a `build` that raises.

## What `onSave` returns

| Answer | Notice |
| --- | --- |
| `true` | none; the save pipeline reports its own outcome |
| `true, "saved"` | *Saved*, for a save that is finished when `onSave` returns |
| `false, reason` | *Not saved* with the sentence of the reason (`lib/settings_core/save_reasons.lua`); a reason that is a sentence is shown as it is |
| `false, reason, "model"` | the same with the sentences of the model's settings file |
| `false, reason, "radio"` | the same with the sentences of the radio's settings file; `unconfirmed` as the reason is titled *Save not confirmed* |
| `false, reason, store, other` | a save over two stores that ended half done, see below |
| `false` | none |

`other` says what became of the part that came first: `"model"` or `"radio"` for a settings file that is written,
`"radio_refused"` and `"radio_unconfirmed"` for a radio file that is not or may not be, `"model_skipped"` for a model
without the flight controller's ID. The notice is titled *Partly saved* where a part is stored, *Save not
confirmed* for `"radio_unconfirmed"` and *Not saved* for the other two; it says that part first and then why the other
one failed. Without a `store` the part that failed is the flight controller's, and the notice says that its save did not start.

A page that still calls `reportSave` itself keeps its notice. New pages use the answers above.

## `savesModelFile()`

Optional. The host asks it before `onSave`: would this Save write the settings file of the connected model? On `true` the
flight controller on the link is asked who it is first, and `onSave` runs only once the known identity has answered
(*Checking the flight controller's identity* in [Saving configuration](saving.md)). A page that writes such a file and does
not say so is saved without the question, and nothing on the screen shows it;
`bin/msp/verify_model_file_save_asks.lua` looks for one. An answer that raises counts as `true`.

`python bin/settings/report_page_notices.py` counts the page and theme files that still draw one of these themselves and
names each file whose count changed from `bin/settings/page_notices_baseline.json`. It is a report and stops nothing.
