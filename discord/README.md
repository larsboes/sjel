# Discord

This macOS CLI checks the connection to the Server-Help bot over Discord's HTTP API. It uses Python 3 and macOS Keychain.

Save the token from the Discord Developer Portal's **Bot** page in Keychain. Run this in your own terminal and paste the token at the password prompt.

```sh
/usr/bin/security add-generic-password -U -a Server-Help -s smiverk-discord -w
```

From the repository root, check the bot's identity, server membership and Administrator status.

```sh
python3 discord/discord.py check
```
