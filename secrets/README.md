# Secrets

Encrypted secrets for `KioskConfig`. Public repo: only ciphertexts and the age
**public** key live here. Never commit a plaintext secret or an age private key.

## How it works

- `secrets/age.pub` — fleet age recipient (`age1...`).
- `secrets/headscale-auth-key.age` — Headscale preauth key, encrypted to that
  recipient. `configuration.nix` references this file; it is baked into every
  system generation (and therefore into every ISO / SD image).
- `secrets.nix` — manages the fleet age **identity** at
  `/var/lib/radiantwave-secrets/age.key` (root-only). CI passes it from the
  GitHub Actions secret `KIOSK_AGE_KEY` to the flake (`--impure` +
  `builtins.getEnv`), and the target system's activation writes it only when
  the file is missing. A home built from a CI image gets the key automatically;
  a later `autoUpgrade` evaluation does not set `KIOSK_AGE_KEY` and leaves the
  existing file alone.
- `configuration.nix` — `radiantwave-tailscale-auth.service` decrypts the
  ciphertext with `age` only when it actually needs to join the tailnet. It
  never runs during evaluation, so GitHub Actions never needs the plaintext
  secret.
- The existing local copy of the fleet identity is at
  `~/.config/radiantwave/kiosk-age.key`. Back it up; it is the only way to
  decrypt or rotate the repo secrets without regenerating a new fleet key.

### Rotation via `autoUpgrade`

1. Create the new secret (e.g. a new reusable Headscale preauth key).
2. Re-encrypt the ciphertext in the repo (no GitHub Actions secret change is
   needed for secret rotation — only the age identity itself lives in
   `KIOSK_AGE_KEY`):

   ```bash
   printf '%s' 'hskey-auth-...' \
     | nix shell nixpkgs#age -c age -a -r "$(cat secrets/age.pub)" \
         -o secrets/headscale-auth-key.age
   # verify
   nix shell nixpkgs#age -c age -d -i ~/.config/radiantwave/kiosk-age.key \
     secrets/headscale-auth-key.age
   ```

3. Commit and push to `dev` or `main`. Homes poll the flake every 10 minutes
   (`system.autoUpgrade` with `--refresh --impure`); the next switch picks up
   the new ciphertext in the generation. The next time the auth service needs
   to join (fresh install, re-enroll, or lost node state) it decrypts the new
   key.
4. Expire/delete the old key on the Headscale server.

### First-time key provisioning on homes installed before this change

The fleet age key is not in the repo. On an already-installed home that predates
this system, write it once over SSH (root):

```bash
ssh root@<home> 'install -d -m 0700 /var/lib/radiantwave-secrets &&
  cat > /var/lib/radiantwave-secrets/age.key &&
  chmod 600 /var/lib/radiantwave-secrets/age.key' \
  < ~/.config/radiantwave/kiosk-age.key
```

Homes installed from images built after this change already have it.

## Adding another secret

1. Encrypt a new file into `secrets/<name>.age` with the same recipient:
   ```bash
   printf '%s' 'value' \
     | nix shell nixpkgs#age -c age -a -r "$(cat secrets/age.pub)" \
         -o secrets/<name>.age
   ```
2. Reference it from the Nix module that needs it and decrypt with
   `${pkgs.age}/bin/age --decrypt --identity /var/lib/radiantwave-secrets/age.key <store-path>`.
   Never interpolate a plaintext value into a Nix string or commit it.

## Security note

The encrypted ciphertext is safe in the public repo, but anything baked into a
public ISO or Nix closure (including the CI-injected fleet age key, if someone
extracts the target closure) is not a strong secret against someone who already
holds the image. This design protects git history/PRs and gives reliable CI +
autoUpgrade rotation; it is not a substitute for per-device hardware-backed
keys if the images are untrusted.
