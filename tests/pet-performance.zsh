#!/bin/zsh
# Run with zsh tests/pet-performance.zsh [sheet [rows [seconds-per-phase]]]
set -eu
root="${0:A:h:h}"
sheet="${1:-$root/Sources/CCPets/Resources/ByteMochi/spritesheet.webp}"
out="$root/.build/pet-performance"
mkdir -p "$out"
headers=("$root"/Sources/CCPets/**/*.h)
includes=(-I${^${(u)headers:h}})
clang -fobjc-arc -mmacosx-version-min=13.0 -Os -Wall -Wextra -Werror -Wno-unused-parameter \
  "${includes[@]}" -framework Cocoa -framework QuartzCore -framework ImageIO \
  "$root"/Sources/CCPets/Pet/{PetView,PetView+MicroBehavior,CCPetsIdleLayers,CCPetsPetEnhancement,CCPetsImageLoader,CCPetsPetSize}.m \
  "$root/tests/pet-performance.m" -o "$out/measure"
exec "$out/measure" "$sheet" "${2:-9}" "${3:-10}"
