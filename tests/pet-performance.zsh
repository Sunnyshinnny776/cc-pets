#!/bin/zsh
# Run with zsh tests/pet-performance.zsh [sheet [rows [seconds-per-phase]]]
# Set CC_PETS_EVICT_TEST=1 to discard NSCache entries on every tick and time work transitions.
set -eu
root="${0:A:h:h}"
sheet="${1:-$root/Sources/CCPets/Resources/ByteMochi/spritesheet.webp}"
out="$root/.build/pet-performance"
mkdir -p "$out"
headers=("$root"/Sources/CCPets/**/*.h)
includes=(-I${^${(u)headers:h}})
clang -fobjc-arc -mmacosx-version-min=13.0 -Os -Wall -Wextra -Werror -Wno-unused-parameter \
  "${includes[@]}" -framework Cocoa -framework QuartzCore -framework ImageIO -lcompression \
  "$root"/Sources/CCPets/Pet/{PetView,PetView+MicroBehavior,CCPetsIdleLayers,CCPetsPetEnhancement,CCPetsImageLoader,CCPetsFrameStore,CCPetsPetSize}.m \
  "$root/tests/pet-performance.m" -o "$out/measure"
export CC_PETS_HOME="$out/cache-home"
if [[ -z "${CC_PETS_COLD_FRAMES:-}" ]]; then
  CC_PETS_PREPARE_FRAMES=1 "$out/measure" "$sheet" "${2:-9}" 1 || true
fi
exec "$out/measure" "$sheet" "${2:-9}" "${3:-10}"
