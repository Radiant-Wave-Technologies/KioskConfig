# Fleet decryption key bootstrap for age-encrypted secrets in ./secrets/.
#
# The ciphertext files in ./secrets/ live in the public repo and are baked into
# each system generation. The fleet age identity stays out of the repo:
#   - CI supplies it via the KIOSK_AGE_KEY GitHub Actions secret when building
#     ISO / SD images, so a newly installed home gets it on first activation.
#   - autoUpgrade on an already-running home does not set KIOSK_AGE_KEY; the key
#     already in /var/lib/radiantwave-secrets/age.key is left untouched.
#
# The key is only written when missing, so a later normal evaluation can never
# clobber an existing identity.
{ config, lib, pkgs, kioskAgeKey ? "", ... }:

let
  cfg = config.radiantwaveSecrets;
in
{
  options.radiantwaveSecrets = {
    ageKeyPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/radiantwave-secrets/age.key";
      description = "Root-only path to the fleet age identity used to decrypt in-repo secrets.";
    };
  };

  config = lib.mkIf (kioskAgeKey != "") {
    system.activationScripts.radiantwave-secrets-age-key = lib.stringAfter [ "specialfs" "users" ] ''
      if [ ! -s ${lib.escapeShellArg cfg.ageKeyPath} ]; then
        ${pkgs.coreutils}/bin/mkdir -p ${lib.escapeShellArg (builtins.dirOf cfg.ageKeyPath)}
        ${pkgs.coreutils}/bin/chmod 0700 ${lib.escapeShellArg (builtins.dirOf cfg.ageKeyPath)}
        (
          umask 077
          printf '%s\n' ${lib.escapeShellArg kioskAgeKey} > ${lib.escapeShellArg cfg.ageKeyPath}
        )
        echo "radiantwave-secrets: installed fleet age identity at ${cfg.ageKeyPath}"
      fi
    '';
  };
}
