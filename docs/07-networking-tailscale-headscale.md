# 7. Networking, Tailscale, Headscale, and Support Lookup

This page covers how kiosks get on Wi-Fi, how they become reachable for
support through the self-hosted Headscale control plane, how their tailnet
identity is chosen, and how support finds a machine from a customer email or
license key.

## Local networking

- **NetworkManager** is enabled. The RadiantWave provisioning page uses
  NetworkManager over the system D-Bus to scan and join Wi-Fi networks. The
  kiosk user is in the `networkmanager` group.
- `services.resolved.enable = false`; NetworkManager handles DNS/resolv.conf
  behavior with resolvconf. `NetworkManager-wait-online` and
  `systemd-networkd-wait-online` are disabled so boot is not held on network.
- The kiosk startup script does a best-effort 10-second ping wait before
  launching the app so fresh boots usually have connectivity by the time the
  app starts, but a missing network does not block the app forever.
- `networking.firewall.trustedInterfaces = [ "tailscale0" ]` lets support SSH
  and other services over the tailnet without exposing them to the local LAN
  or Internet. Normal inbound SSH on LAN requires firewall/LAN access; the
  tailnet is the intended support path.

### Why a kiosk may show two local IPs

The kiosk itself does not configure static IPs; NetworkManager's Wi-Fi profile
uses DHCP. If a DHCP server/router hands out more than one lease for the same
MAC address, both addresses can appear on the same interface. They are the
same machine and same NIC. This is harmless for the kiosk; Tailscale
addressing is independent of LAN DHCP.

## Tailscale and self-hosted Headscale

RadiantWave does **not** use Tailscale's hosted control plane. It runs
**Headscale**, an open-source implementation of the Tailscale control server,
at `https://hs.radiantwavetech.com`. Kiosk devices run the normal open-source
`tailscale` client pointing at that server.

In `configuration.nix`:

```nix
services.tailscale = {
  enable = true;
  useRoutingFeatures = "client";
};
```

No Headscale preauth key is stored in the repository, in the Nix store, or in
images. Enrollment credentials are minted on demand by the RadiantWave portal.

### Node naming: the license key is the machine ID

Support needs to map something a customer can see (email or license key) to a
real machine and its Tailscale IP. The tailnet node name is therefore derived
from the active license key:

1. The RadiantWave app stores the entered license key in
   `/home/kiosk/.local/radiantwave/license.txt` (the key is normalized in the
   app and mirrored here).
2. `radiantwave-tailscale-auth.service` reads that file; if missing it falls
   back to the SQLite `system_kv` table's `license_key` value.
3. The desired hostname is the license key lowercased with all non-alphanumeric
   characters removed (so `TEST-TEST-TEST-TEST` becomes `testtesttesttest`).
4. Before a license exists (brand-new unprovisioned machine) the desired name
   falls back to the hardware serial from DMI or device tree, sanitized to a
   valid RFC 1035 label.

This means every provisioned kiosk appears in Headscale under a name that is
derived from its license key; the portal admin lookup can match the key to the
node and IP.

### The enrollment service (`radiantwave-tailscale-auth.service`)

Defined in `configuration.nix`. It is a oneshot service ordered after
`tailscaled.service` and `network-online.target`, wanted by
`multi-user.target`. It runs at boot and is also triggered by a timer
(`OnBootSec = 5min`, `OnUnitInactiveSec = 10min`) so transient failures can
heal without manual intervention.

The script reads:

- `license_raw` from `license.txt`, fallback `sqlite3 radiantwave.db "select
  value from system_kv where key='license_key' limit 1"`
- `email` from `sqlite3 ... where key='email_address'` (lowercased and
  trimmed). The app requires an email to validate a license, so every
  provisioned kiosk has it locally.

Then it branches:

1. **Already running** (`BackendState == "Running"`):
   - Reads current hostname from `tailscale status --json`.
   - If it differs from the desired name, runs
     `tailscale set --hostname="$desired"` (no tunnel drop, no re-auth).
   - Logs "already joined" or "renaming node..." and exits 0.
   - **This is the path every already-deployed machine takes on every
     autoUpgrade**, so existing systems do not touch the portal or lose their
     connection just because the OS was updated.
2. **Not running**:
   - If license or email is missing, logs "waiting for license key and email
     before joining" and exits 0 (the 10-minute timer tries again later).
   - Otherwise asks the portal for an enrollment key:

     ```sh
     curl -fsS --connect-timeout 5 --max-time 10 \
       -X POST -H 'Content-Type: application/json' \
       --data '{"email":"...","licenseKey":"..."}' \
       https://www.radiantwavetech.com/api/v1/machines/tailnet-key
     ```

   - The response is `{"key":"hskey-auth-…","expiresAt":"…"}`.
   - The script runs up to 5 attempts of:

     ```sh
     tailscale up \
       --auth-key="$auth_key" \
       --login-server=https://hs.radiantwavetech.com \
       --hostname="$desired" \
       --accept-dns=false
     ```

   - The key is kept only in a shell variable, unset afterwards, and never
     written to disk.
   - On failure, logs and exits 0 so the update switch is never broken; the
     timer retries every 10 minutes.

Because the unit is oneshot without `RemainAfterExit`, it returns to inactive
and the timer can trigger it again.

## The portal endpoint: `POST /api/v1/machines/tailnet-key`

This endpoint lives in the RadiantWave portal application
(`radiant-wave-technologies`), not in KioskConfig, but it is the server half of
the kiosk enrollment flow.

Request:

```json
{"email":"customer@example.com","licenseKey":"ABCD-EFGH-IJKL-MNOP"}
```

Behavior:

1. Rate limit per client IP: 10 requests per minute.
2. Parse JSON, normalize the license key to 16 uppercase alphanumerics,
   validate email format.
3. Rate limit per license key: 12 requests per hour.
4. Resolve the license with the same logic as license validation:
   - key must exist and be `active = true`;
   - email must match (case-insensitively);
   - legacy "shadow" licenses (migrated from the old portal, no local user
     account) are allowed when the license's stored email matches.
5. Call Headscale's API `POST /api/v1/preauthkey` with the server-side
   `HEADSCALE_API_KEY`:
   - `user = HEADSCALE_USER_ID` (default `"2"`, the `radiantwave` Headscale
     user),
   - `reusable = false`, `ephemeral = false`,
   - `expiration = now + 10 minutes`.
6. Return `{"key": "<single-use key>", "expiresAt": "..."}` with
   `Cache-Control: no-store`.
7. Log issuance (license id, Headscale key id, expiry) without logging the
   key.

On invalid license/email the endpoint always returns a generic 401
`license validation failed`; on Headscale failure it returns 503. The Headscale
API key lives only in the portal server environment (Vercel production env);
the kiosk never sees it. Rate limits and license checks mean a leaked license
key cannot mint unlimited keys.

## Headscale server administration (reference)

The Headscale container runs on the infrastructure droplet
(`157.245.124.103`, LXD/host Docker; see the workspace infrastructure
runbook). Useful commands from the host:

```bash
# list nodes/users/keys (mask key secrets if pasting output)
docker exec headscale headscale nodes list
docker exec headscale headscale users list
docker exec headscale headscale preauthkeys list

# expire an old preauth key by id
docker exec headscale headscale preauthkeys expire -i <id> --force

# create a long-lived API key for the portal (store it only in Vercel env)
docker exec headscale headscale apikeys create --expiration 8760h
```

Portal environment variables:

- `HEADSCALE_API_KEY` — Headscale API key used by `/admin/machines` and
  `/api/v1/machines/tailnet-key` (production and preview).
- `HEADSCALE_API_URL` — optional, defaults to
  `https://hs.radiantwavetech.com`.
- `HEADSCALE_USER_ID` — optional, defaults to `"2"`.

Old reusable preauth keys that were ever committed to Git history have been
expired. Do not recreate a reusable key in the repo; the portal minting flow is
the supported enrollment path.

## Support lookup: the Admin "Machines" page

The portal has a read-only admin page at `/admin/machines` (linked from the
Admin header and overview; requires `license:list` permission, which staff and
above have). It is not an action page; all controls are read-only text.

It loads:

- license rows (`license_key`: key, email, system name, active,
  lastValidatedAt),
- activation rows (`license_activation` joined to `api_token` for token prefix
  and last seen timestamps),
- the live Headscale node list via `GET /api/v1/node` using
  `HEADSCALE_API_KEY` server-side.

Matching: the license key normalized to lowercase alphanumeric is compared
with the Headscale node's `name`/`givenName` normalized the same way. It then
shows:

- System name and license active state
- Owner email
- Formatted license key
- Machine ID / Headscale node name and Headscale node ID (or "Not joined")
- Tailnet IP addresses (IPv4 and IPv6)
- Online/offline state from Headscale
- Last seen timestamp (activation lastSeenAt or license lastValidatedAt) and
  token prefix

The search box accepts email, license key (dashed or not), system name, node
name, or IP address. If Headscale is unreachable it still shows the portal
license/activation rows and displays an amber notice that tailnet lookup is
unavailable. The page is dynamic (`force-dynamic`), so every load queries fresh
data; it does not cache Headscale responses.

To support a caller: ask for their email or license key, open
`https://www.radiantwavetech.com/admin/machines`, search, then use the tailnet
IP or node name to SSH/connect. If the node column says "Not joined", check the
kiosk's `radiantwave-tailscale-auth.service` logs (it may be unprovisioned or
the portal enrollment failed).

## Deployment checklist for the enrollment flow

1. Portal deployed with `HEADSCALE_API_KEY` present in production env and the
   endpoint/table code.
2. Headscale API key belongs to the `radiantwave` user or has permission to
   create preauth keys; old preauth keys expired.
3. KioskConfig dev/main has `configuration.nix` with the portal URL hardcoded
   as `https://www.radiantwavetech.com/api/v1/machines/tailnet-key`.
4. Existing kiosks upgrade via `autoUpgrade`; already-running nodes skip the
   portal entirely.
5. New kiosks need local license/email (the app stores both as part of
   provisioning) before the timer can enroll them. The timer retries every 10
   minutes.
6. If the portal or Headscale is down, a fresh kiosk remains functional
   offline; tailnet enrollment simply retries later. Existing tailnet
   connections are unaffected.

Next: [Storage, Users, SSH, and Security](08-storage-users-security.md).
