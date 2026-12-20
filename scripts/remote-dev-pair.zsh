# Publish a complete development helper and its signed pin in one rename.
# The executable path is resolved to a generation before the client reads the pin.
cc_pets_install_dev_pair() (
  set -eu
  local src="$1" pair="$2"
  mkdir -p "$pair"
  local work="$(mktemp -d "$pair/.stage.XXXXXX")"
  trap 'rm -rf -- "$work"' EXIT
  local file
  for file in cc-pets-remote cdhash cdhash.sig; do cp -p "$src/$file" "$work/$file"; done
  # Identical binaries with the same host hash may be installed concurrently.
  local digest="$(/usr/bin/shasum -a 256 "$work/cc-pets-remote")"
  digest="${digest%% *}"
  local generation="$pair/$digest"
  if [[ ! -d "$generation" ]]; then
    # rename(2) must not move our staging directory inside an existing generation.
    /usr/bin/perl -e 'rename($ARGV[0], $ARGV[1]) || -d $ARGV[1] || die $!' "$work" "$generation"
  fi
  mkdir -p "$work"
  ln -s "$digest" "$work/current"
  mv -fh "$work/current" "$pair/current"
)
