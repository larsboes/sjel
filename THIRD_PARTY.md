# Third-party work

What Sjel copies, adapts or needs from others. Checked on 2026-12-26 by reading the files and the installed packages. This is not legal advice.

## In this repository

| Part | Source | Licence | Notice |
|---|---|---|---|
| `cv/templates/icons/` | [Tabler Icons](https://github.com/tabler/tabler-icons) | MIT | [LICENSE](cv/templates/icons/LICENSE) |
| `vault-intake/notability-recovery/notebook-layers.patch` | [notability-to-pdf](https://github.com/lh/notability-to-pdf) | MIT | [renderer-LICENSE](vault-intake/notability-recovery/renderer-LICENSE) |
| `cv/` | The earlier [Sjel app](https://github.com/larsboes/sjel/tree/4d313984efd3f6aba1361827d5eeb0561bd1b2be), same author | AGPL-3.0-only | [LICENSE](cv/LICENSE) |
| `rail/fixtures/imtakt-*.json` | Answers of the [ImTakt API](https://imtakt.dev/http-api): timetable data of DELFI e.V., delays of Deutsche Bahn through [deutsche-bahn-data](https://github.com/piebro/deutsche-bahn-data) | CC BY 4.0 | The `attribution` field in the two `plan` files. `imtakt-find.json` has none, so this table is its notice |
| `rail/model/results/` | Computed from deutsche-bahn-data by Piet Brömmel | CC BY 4.0 | [README](rail/model/README.md) |

## Ideas and protocols, without copied code

| Part | Source |
|---|---|
| `ios/Sjel/Sources/Bike/` | The bike protocol as documented by [VanMoofKit](https://github.com/SvenTiigi/VanMoofKit) (MIT), [YABA](https://github.com/stevendoerr-lachance/yaba) (MIT) and [Mooovy](https://github.com/mjarkk/vanmoof-web-controller) (LGPL-2.1). A line-by-line comparison with Mooovy is open. |
| `apple-home-probe/Sources/SceneShortcut.swift` | Calls an action of the [Home Assistant app](https://github.com/home-assistant/iOS) (Apache-2.0) by its public name |

## Packages

Package managers download these, and the repository holds no copy. A built release of `web/` contains some of them, so it must carry their notices.

- **Web, `web/` and `gatherings/`:** mostly MIT, then Apache-2.0, ISC, BSD, and MPL-2.0 for the CSS compiler. `gatherings/` also installs an
  LGPL-3.0 image library as a development tool. It is not deployed (unverified).
- **Python:** PyYAML, NumPy, SciPy, scikit-learn, DuckDB, LightGBM, Matplotlib and Pillow, all permissive by their published licences.
  `msplat` is Apache-2.0.
- **Swift:** no package from others. The apps use Apple's frameworks only.
- **Programs that the tools start:** FFmpeg, yt-dlp, restic, grype, gitleaks and others in the [Brewfile](shell/Brewfile). They are installed separately.
