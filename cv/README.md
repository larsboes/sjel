# CV builder

Render a private master CV as an English or German PDF. Profiles select the headline, summary
and relevant entries. When a profile exceeds its page limit (one page by default), the builder
tries dropping priority 3 and then priority 2. It errors if the priority-1 content alone won't fit.
Set a profile's `page_limit` to `0` for the full CV.

Requires Rust and Typst (`brew install typst` on this Mac). Use the existing vault master or
fill a private copy of [the synthetic skeleton](master_cv.schema.yaml).

```sh
cd ~/Developer/sjel/cv
master="${SJEL_VAULT:-$HOME/Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault}/Areas/Work/CV/master_cv.yaml"
cargo run --locked -- profiles "$master"
cargo run --locked -- build "$master" swe en "$HOME/Downloads/CV_swe_en.pdf"
cargo run --locked -- build-all "$master" "$HOME/Downloads/CV variants"
cargo test --locked
```

An optional last argument to `build-all` limits the build to `en` or `de`; the master's
`profile_langs` still applies. The builder never changes the master or overwrites an existing
PDF. Keep the master and PDFs outside this repository. No Sjel runtime, application tracker
or LinkedIn integration is required or included.

The template and master format come from [Sjel at `4d31398`](https://github.com/larsboes/sjel/tree/4d313984efd3f6aba1361827d5eeb0561bd1b2be/crates/cv)
under [AGPL-3.0-only](LICENSE). The bundled Tabler icons retain their [MIT license](templates/icons/LICENSE).
