# Obsidian plugins

The plugins, patched Bases views and Obsidian skills live in
[obsidian-config](https://github.com/larsboes/obsidian-config), checked out at `~/Developer/obsidian-config`.
Its `install.ts` builds a plugin and copies it into a vault:

```sh
bun ~/Developer/obsidian-config/install.ts <plugin> --vault <absolute path>
```

PDF Workbench needs the `vault-scan` helper from [vault-intake](../vault-intake/README.md) for scan review.
