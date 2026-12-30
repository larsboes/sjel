---
type: reference
status: active
summary: "What Sjel is for, and how to tell whether a change fits."
updated: 2026-12-30
---

# Vision

Only the owner changes this page.

Sjel exists so that its owner's information, devices and media work for them, in apps shaped around one person.
The code is public, and each push publishes it. It stays just as personal, but it holds only code and invented examples.
It owns one thing: the tools around the owner's life, and the screens where they see and plan it. The homelab keeps the records and runs the work. The owner opens the Swift apps. A web page is a screen in them where it does the job better.

## Knowledge in the vault, life in Sjel

- The vault is the owner's knowledge base: what they learn, and what is true in general.
- Projects, plans and the journal are Markdown files in a private repository, and Sjel shows and edits them. Each kind stays in the vault until it has moved.
- Documents and papers are files in folders that iCloud can offload, not attachments in the vault.
- Sjel holds the records and settings that an app fills, filters or plans with: finance, gear, rooms, trips, places and people.
- The private repository is also the overlay for content and settings that the public code needs. Git syncs it to the homelab.
- Each kind of data has one home. It moves once, on purpose, with a backup and an export to an open format.
- Losing or silently replacing data is the worst bug Sjel can have.

## Use the best model, protect other people

- A cloud model may read most of the owner's own information when it does the job better.
- Three things never go to one: secrets, photos of people who have not agreed, and private information about friends or others.
- When a tool cannot tell whether an item belongs to these, it stays on the owner's own devices. The homelab is one of them.

## The homelab is the base

- One server on the homelab holds the records and checks every change. The apps read and write through it.
- The Mac and the PC speed up heavy work when they are on. Nothing waits for them forever, and nothing breaks without them.
- Personal data on a node lies on encrypted storage, and its backup is on another machine.
- A tool with a sign-in on a node cannot send messages or pay. A node never writes to the vault.
- Each piece of logic has one implementation. A rule about the records lives on the server, not again in each app.

## Web screens inside the Swift apps

- The best fit decides. A new view of the records starts as a web page inside the apps, because one page serves every device and changes fast. Native where it shows something better or has better functions.
- One map and one graph show everything. A new source becomes a layer or a filter there, not another screen.
- The apps show single web pages as their own screens, never the whole web app with its own menu.
- A web page stays until its native version is really good enough. A native screen also stays.
- The iPhone comes first, then the Mac. Both show the same records and share their parts. The Watch and widgets carry the moments that need no app.
- The apps do what only native ones can: open at once, look at home on the device, and use sensors, sleep, sound, live travel and Photos.
- What the owner needs on the way also works without a network, from a copy that shows its age. That part starts small and grows.
- A web screen in the apps also opens from a copy without a network and shows its age.
- A native screen goes only when the owner asks for it.

## Trust is earned by a trial

- A new tool prepares and the owner confirms. Each action leaves a log.
- After three months without a correction, a tool may act alone, also when a model decides. The owner grants this per tool.
- Payments and messages to people always need the owner's yes. A good record does not undo a wrong transfer.
- One bad action puts the tool back on trial.

## Small independent tools

- Each tool builds, runs and can be deleted on its own. Code is shared only when two clients use the same contract.
- An Apple framework or a proven open-source tool comes before own code.
- An unused part is a sign that it is not good enough. Find out why and rework it properly before proposing to remove it.

## Calm and beautiful in daily use

- The first screen says what is next and what needs a decision.
- A screen shows little first. Details open in place, and everything else has its own page. What needs no attention stays quiet.
- Sjel is beautiful and a joy to use. An element may be there only because it is lovely, such as a living background or a sound visual.
  It never hides or delays what the owner needs now. Repeated facts and filler are clutter, and they go.
- Help during the day and while travelling comes before more views on the Mac.
- An update never interrupts the owner: no surprise install, no relaunch, nothing during a night.

## Public code

- The code stays built around its owner. Others may read it, fork it and send changes.
- A change from someone else is welcome when it fits this page, or arrives finished and only needs a merge.

## Not this

- A general product that removes the personal parts to suit everyone.
- A second copy of information that already has a home.
- Support for older systems.
- Two implementations of one rule about the records. A web page and a native screen may show the same thing.
- A manager, shared build layer or framework over the tools.

A change fits when it removes a step from the owner's real week, improves something they already use,
and gives each piece of data exactly one home.

Turn a change down when it creates a second home for data, exposes a secret or another person,
lets an untested tool act alone, or adds a new part while a used one still works badly.
