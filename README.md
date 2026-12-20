# raven

## 🪶 What it is

raven is a self-hosted personal notes platform with three apps: raven native (SwiftUI notes for iPhone and iPad), ravenink (handwritten notes on its own Swift + Metal ink engine) and raven-tui (a terminal app). They are local-first and sync through one Go API on Postgres and MinIO.

## ✨ Features

- 🔄 **Local-first sync:** every app writes its own local store and pushes in the background, so nothing waits on the network. When two devices edit the same note, one version wins and the other is kept as a conflict copy, so nothing is lost.
- ✍️ **Its own ink engine:** ravenink draws with a Swift + Metal engine written from scratch: pen, eraser, lasso, pictures and PDF pages, with pan and zoom.
- 📥 **Imports:** bring in Goodnotes notebooks inside ravenink, or the notebooks from the old ravenh app.
- 📝 **Native Markdown editor:** raven native edits plain Markdown in a native text view with `[[links]]`, task lists, embedded pictures, search, attachments and PDF export. A note can be made public.
- ⌨️ **Terminal app with vim keys:** raven-tui has real vim editing, a link graph, backlinks, search, shares, and pictures, PDF pages and handwritten notes drawn in the terminal.
- 🔒 **Private by network:** the sync API answers only on your tailnet (no key to enter); the public domain serves just the notes you make public, at `<domain>/<note id>`.

## 🛠️ Local setup

You need Docker, Go, Bun and Node; Xcode for the iOS apps. Local development needs no secrets and no `.env`.

Run the dev stack (Postgres, MinIO) and the API:

```sh
make dev
```

Run the terminal app against it, or install it:

```sh
bun install --cwd tui --frozen-lockfile
make tui
make install-tui
```

Open the iOS projects in Xcode, pick a simulator or device and press ⌘R (a raven native Debug build talks to `http://localhost:8080`; in ravenink set the server in Settings):

```sh
open mobile/notes/ravenNotes.xcodeproj
open mobile/ink/ravenink.xcodeproj
```

Tests:

```sh
npm run check:tui
npm run test:ravennotes
npm run test:ravenink
go -C backend test ./...
```

`CLAUDE.md` is the full brief: every check, the invariants and how each app is built. Deploying the API is in [docs/deployment.md](docs/deployment.md).

<div align="center">
<pre>
@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
@@@@@@@@@@@%%#####%@@@@@@@@@@@@@@@@@@@
@@@@@@%#*=:.       :+@@@@@@@@@@@@@@@@@
@@@*-..             .-#@@@@@@@@@@@@@@@
@@@@@@%%%#-.          .-+@@@@@@@@@@@@@
@@@@@@@@@@@*.            #@@@@@@@@@@@@
@@@@@@@@@@@%.            -%@@@@@@@@@@@
@@@@@@@@@*+=     .        .+*#@@@@@@@@
@@@@@@@@%..      .         .  =@@@@@@@
@@@@@@@@=                     :%@@@@@@
@@@@@@@%=. :.                 :%@@@@@@
@@@@@@%++. .                   *@@@@@@
@@@@@@@:.       ..          .. :@@@@@@
@@@@@@*          .       .-..=. *@@@@@
@@@@@@+.                 .--.:. :@@@@@
@@@@@@*:              ..   ..  .:@@@@@
@@@@@@@*.             .-.       #@@@@@
@@@@@@@@+.          ...+.      .*@@@@@
@@@@@@@@%+ ..       =*:==      .#@@@@@
@@@@@@@@@@+*=       =%:..       #@@@@@
@@@@@@@@@@@@%:      -=.      .. =@@@@@
@@@@@@@@@@@@@#.     ...      :: .%@@@@
@@@@@@@@@@@@@@=. .           .=  #@@@@
@@@@@@@@@@@@@@#- =: ..        -: +@@@@
@@@@@@@@@@@@@@%#.:* .:.       .= .@@@@
@@@@@@@@@@@@@@@@%=%: -=. .     += %@@@
@@@@@@@@@@@@@@@@@@@%::%*.     .*@#@@@@
@@@@@@@@@@@@@@@@@@@@@*@@:      +@@@@@@
@@@@@@@@@@@@@@@@@@@@@@@@+      =@@@@@@
@@@@@@@@@@@@@@@@@@@@@@@@@.  .. :@@@@@@
@@@@@@@@@@@@@@@@@@@@@@@@@*. .:  *@@@@@
@@@@@@@@@@@@@@@@@@@@@@@@@@+..-. =@@@@@
@@@@@@@@@@@@@@@@@@@@@@@@#@%= +: =@@@@@
@@@@@@@@@@@@@@@@@@@@@@@@@@@%-=* :@@@@@
@@@@@@@@@@@@@@@@@@@@@@@@@@@@@*%. %@@@@
@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@#.#@@@@
@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@#%@@@@
@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
</pre>
</div>
