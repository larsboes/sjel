# HomelabKit

Shows the homelab nodes' status in Sjel on Mac and iPhone. Each node publishes a `status.json`
on the tailnet: role `status-page` in the private `homelab` repository (`docs/operations.md`
section "Status and discovery"). HomelabKit reads that file. It writes only when you tap a
[Minecraft](#minecraft) action: a pull request on GitHub, or a live verb on the node.

| Part | Job |
|---|---|
| `HomelabConfig` | The private values from `~/.config/sjel/apps.json` ([example](../ios/Sjel/apps.example.json)). `node` is the seed, the one node Sjel knows by itself. Its `nodes.json` lists every node with role `status-page`, so a new node needs no change here. |
| `NodeStatus` | The JSON, schema 1. |
| `HomelabStore` | Reads `nodes.json` from the seed, then every node's status in parallel, on request. No background polling. Without `nodes.json` it uses the last list that loaded (`HomelabStore.cacheKey` in the app's user defaults), else the seed alone, so a node that is down shows as not reachable. |
| `HomelabAttention` | The nodes that need you, for Today. Nil when all are fine. |
| `MinecraftStore`, `MinecraftView` | Homelab → **Minecraft**: game night on the node and the server settings. See [Minecraft](#minecraft). |
| `TOMLDocument` | Changes one value in `nodes.toml` and keeps comments, order and alignment. |
| `HomelabPush`, `PushContent` | iPhone alert notifications. See [Alert notifications](#alert-notifications). |
| `HomelabMachines` | The machines in one group, each opens in place: alerts first, then its figures and the services that do not run. |
| `HomelabView` | The page of the Mac: **Overview** with the jobs that the app passes in and the machines, and **Minecraft**. The iPhone builds its page from `HomelabMachines` and `HomelabMinecraftPage`. |

When it loads:

- Homelab opens: Mac sidebar **System → Homelab**. iPhone: **Library → Homelab**, the Homelab tile
  on Today, or `sjel://homelab` (a sheet). While it stays open, it reloads every `HomelabStore.openRefreshInterval`. The node writes a sample every
  3 minutes.
- Today appears on the Mac, or the iPhone app comes to the front, and the last load is older
  than `HomelabStore.todayMaxAge`.

**Off on purpose:** a node with `on_demand` in `nodes.json` shows as **Off** when it does not answer, without an alert.
Off and hung look the same from here. While it runs, its own alerts count like those of any node.

Today shows a homelab card only when a node needs you: the node's own alerts, no answer from an always-on node
(critical, leads Today), or a file older than `NodeReport.staleAfter`. The Mac sidebar row shows
the number of such nodes.

The device needs Tailscale on. Without it, the node counts as not reachable.

## Alert notifications

**Settings → Homelab alerts** on the iPhone turns on a notification for each new, escalated
or cleared node alert. The node side, and why Apple sees only a generic alert, are in the homelab
repository's `docs/operations.md` section "Sjel push".

1. The toggle asks for notification permission and an APNs device token.
2. `HomelabPush` registers the token with each node whose `nodes.json` entry has `push_url`:
   `POST push/devices` with `MinecraftLiveClient.writeHeader`. Tailscale Serve sends your identity.
   It also reports the APNs environment (`PushEnvironment`): `sandbox` for the development builds of
   `deploy.sh`, read from the embedded provisioning profile.
3. A push carries only "New homelab alert", the node name and a message ID. The Notification
   Service Extension (`ios/Sjel/NotificationService`) looks up the node in the app group
   (`PushRoutes`) and fetches `GET push/messages/<id>` over Tailscale. It replaces the alert with
   the node's title and text. Without Tailscale or an answer, the generic alert stays.
4. A tap opens `HomelabPush.tapURL`. The Watch shows the iPhone's notification.

Sjel asks for a new token at each launch while the toggle is on. Turning it off unregisters the
device at each node.

## MacBook card

Open Homelab to check the laptop. The [row](Sources/HomelabKit/MacHealth.swift) loads alongside the nodes,
but never contributes to Today or the server count. A laptop can sleep. If the Mac does not answer
or the sample is stale, the row says **Asleep or offline**.

The Mac reads the local service directly. The iPhone uses Tailscale HTTPS.
The [sampler](../security/hardware_sample.py) runs on request and reuses recent readings.
Only thermal state, CPU and GPU activity and temperatures, chip power, memory pressure,
swap, fan speeds, load, core count and sample time leave the Mac.
For process and project names, use the [local command](../security/README.md#mac-heat-and-load).

### Enable readings on the Mac

Check `macmon pipe -s 1` first. Without macmon the card still shows macOS thermal state and load.
Run these commands from the repo root. Check that the Serve route is free before enabling it.
Tailnet members with access to this HTTPS port can read the sample. Do not enable Funnel.

```sh
shell/schedules/install.sh local.sjel.mac-health
launchctl print gui/$(id -u)/local.sjel.mac-health
curl -fsS http://127.0.0.1:19842/mac.json
tailscale serve status
tailscale serve --bg --https=443 --set-path=/mac.json http://127.0.0.1:19842/mac.json
```

Set the HTTPS address as `mac_url` in `~/.config/sjel/apps.json` and check it from a tailnet client.
To stop sharing, run `tailscale serve --https=443 --set-path=/mac.json off`.
Then run `shell/schedules/install.sh --uninstall local.sjel.mac-health` to remove the local service.

## Minecraft

**Minecraft** in Homelab has two lanes. The homelab repository's `docs/friend-access.md`
section "Owner control" decides the split.

- **Settings** live in `nodes.toml`, in the only table `[nodes.<node>.minecraft]`, in the private repository
  [`HomelabConfig.repository`](Sources/HomelabKit/HomelabConfig.swift). Sjel reads the file at the head
  commit of `main`, or of the open pull request's branch. Edits stay local until you tap
  **Open pull request**. CI runs on the pull request. **Merge** appears when every check passed.
  The node's auto-deploy applies the merge. Sjel never writes settings to a node.
- **Add** looks up the UUID at Mojang and opens the pull request at once. If the server runs, it
  also adds the player on the node, so the player can join before the merge.
- **Game night** reads `GET minecraft/state` next to `status.json` (`HomelabNode.minecraftURL`).
  The seed node answers for the game, even when the game runs on a node behind it.
  **Start**, **Stop**, **New code** and the live whitelist add are `POST`s with the header
  `MinecraftLiveClient.writeHeader`. Tailscale Serve sends your identity. A 403 shows as "Not
  allowed from this device or login".
- **Show invite code** reads `GET minecraft/code` on tap. The code stays in the open view only.
- **New code** (`POST minecraft/rotate`) replaces a leaked code. Players online drop and reconnect with the new code.
  Sjel does not store or log it.

### GitHub token

Create a fine-grained token for the homelab repository only. Give it Contents and Pull requests
read and write, and Actions read. The pull request card reads the Actions runs on the head
commit, because the homelab CI runs on self-hosted Actions runners and sets no commit statuses. Sjel reads it from the keychain item in `GitHubToken`
(service and account). Sjel never creates a token and sends it only to `api.github.com`.

On the Mac, run the command in `GitHubToken.setupCommand`. It asks for the token, so it stays out
of the shell history. macOS asks once whether Sjel may read the item; choose **Always Allow**.
On the iPhone, paste the token into the setup card. That copy stays on the
phone.

## Test

```sh
swift test --package-path homelab
```

The apps' own tests never contact a node. With `--ui-testing`, or inside a test bundle, every request gets a
made-up answer from [HomelabFixture](Sources/HomelabKit/HomelabFixture.swift).
