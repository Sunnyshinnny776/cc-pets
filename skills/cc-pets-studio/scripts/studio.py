#!/usr/bin/env python3
"""Create, upgrade, extend, repair and install local CC Pets characters."""
import argparse
from bisect import bisect_right
import hashlib
import io
import json
import math
import os
import re
import sys
import tempfile
from datetime import datetime
from itertools import accumulate
from pathlib import Path

try:
    from PIL import Image, ImageChops, ImageDraw
except ImportError:
    raise SystemExit("Python 3 and Pillow with PNG/WebP support are required.")

KINDS = ("creature", "humanoid", "machine", "object", "abstract")
ROOT = Path.home() / ".cc-pets"
WORKSPACE = ROOT / "workspace"
PETS = ROOT / "pets"


def pet_name(name):
    if (not name.strip() or name.startswith(".") or name != name.strip() or
            any(c in name for c in "/\\:") or not name.isprintable()):
        raise ValueError("Expected a single visible pet name, not a path")
    return name


def create_workspace(name):
    parent = WORKSPACE / pet_name(name)
    if WORKSPACE.is_symlink() or parent.is_symlink():
        raise ValueError("Workspace directories must not be symbolic links")
    parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    return tempfile.mkdtemp(prefix=datetime.now().strftime("%Y%m%d-%H%M%S-"), dir=str(parent))


def require_workspace(path):
    root = WORKSPACE.resolve()
    target = path.resolve()
    if WORKSPACE.is_symlink() or root not in target.parents or len(target.relative_to(root).parts) < 3:
        raise ValueError("Use 'workspace NAME' first. Output must be inside ~/.cc-pets/workspace/NAME/RUN/")
    run = root.joinpath(*target.relative_to(root).parts[:2])
    if not run.is_dir():
        raise ValueError("Create the run directory with 'workspace NAME' first")
    return run


def source_name(source):
    if source.is_dir():
        return source.resolve().name
    if source.stem == "spritesheet" or source.resolve().parent.parent == PETS.resolve():
        return source.resolve().parent.name
    return source.stem


def publish_package(stage, target, backup):
    # Move the entire original folder, including unknown files. A cross-volume move
    # fails safely before the original is touched.
    if backup is not None:
        target.rename(backup)
    try:
        if target.exists() or target.is_symlink():
            raise FileExistsError(f"Destination already exists: {target}")
        stage.rename(target)
    except BaseException:
        if backup is not None:
            if target.exists() or target.is_symlink():
                raise OSError(f"Destination changed during installation. Original preserved at {backup}")
            try:
                backup.rename(target)
            except OSError as error:
                raise OSError(f"Restore failed. Original preserved at {backup}") from error
        raise


def install_package(source, name=None, mode="add"):
    run = require_workspace(source)
    if mode not in ("add", "replace"):
        raise ValueError("Choose add or replace")
    receipt = source / "install-source.json"
    if receipt.is_symlink():
        raise ValueError("Invalid source record")
    origin = json.loads(receipt.read_text(encoding="utf-8")) if receipt.exists() else {}
    if not isinstance(origin, dict) or (receipt.exists() and not isinstance(origin.get("name"), str)):
        raise ValueError("Invalid source record")
    original = pet_name(origin.get("name") or name or "")
    if name is not None and pet_name(name) != original:
        raise ValueError(f"Original name does not match this package: {original}")
    new_pet = origin.get("new") is True
    if new_pet and mode != "add":
        raise ValueError("New pets must be installed under an unused name")
    target = PETS / (original + "-HD" if mode == "add" and not new_pet else original)
    if PETS.is_symlink() or target.is_symlink():
        raise ValueError(f"Refusing to follow links: {target}")
    if mode == "add" and target.exists():
        raise ValueError(f"Destination already exists: {target}")
    if mode == "replace":
        if not target.is_dir():
            raise ValueError(f"Original installed pet not found: {target}")
        sprite, _ = read_sprite(target)
        if sprite.is_symlink() or sprite.stat().st_size > 64*1024*1024:
            raise ValueError("Invalid original sprite")
        if origin and hashlib.sha256(sprite.read_bytes()).hexdigest() != origin.get("sha256"):
            raise ValueError("Original sprite changed since build. Review it before replacing")
        original_stat = target.stat()
    files = runtime_files(source)
    config = json.loads(files["cc-pet.json"])
    # Only publish a complete, verified directory. Hidden staging is skipped by the picker.
    PETS.mkdir(mode=0o700, parents=True, exist_ok=True)
    backup = None
    with tempfile.TemporaryDirectory(prefix=".install-", dir=PETS) as scratch:
        stage = Path(scratch) / "ready"
        stage.mkdir(mode=0o700)
        for filename, data in files.items():
            (stage / filename).write_bytes(data)
        _, _, rows, _ = inspect(stage)
        if config.get("rows") != rows:
            raise ValueError("Package row count mismatch")
        if mode == "replace":
            if target.is_symlink() or not os.path.samestat(target.stat(), original_stat):
                raise ValueError("Original directory changed during installation")
            backup = Path(tempfile.mkdtemp(prefix="backup-", dir=run)) / original
        publish_package(stage, target, backup)
    return dict(mode=mode, installed=str(target), backup=str(backup) if backup else None, files=sorted(files))


def runtime_files(source):
    files = {}

    def read(filename, limit, expected=None):
        path = source / filename
        if path.is_symlink() or not path.is_file() or path.stat().st_size > limit:
            raise ValueError(f"Invalid runtime file: {filename}")
        data = path.read_bytes()
        if expected is not None and hashlib.sha256(data).hexdigest() != expected:
            raise ValueError(f"Checksum mismatch: {filename}")
        files[filename] = data
        return data

    pet = json.loads(read("pet.json", 16384))
    config = json.loads(read("cc-pet.json", 16384))
    if not isinstance(pet, dict) or not isinstance(config, dict) or config.get("version") != 1:
        raise ValueError("Invalid CC Pets package")
    sheet = pet.get("spritesheetPath")
    if sheet not in ("spritesheet.webp", "spritesheet.png"):
        raise ValueError("Invalid sprite filename")
    read(sheet, 64*1024*1024, config.get("sha256") or "")
    clips = config.get("clips", {})
    if not isinstance(clips, dict) or not all(valid_action(key) for key in clips):
        raise ValueError("Invalid clip entries")
    assets = dict(clips)
    if "idleLayers" in config:
        assets["layers"] = config["idleLayers"]
    for key, entry in assets.items():
        if not isinstance(entry, dict):
            raise ValueError(f"Invalid runtime entry: {key}")
        read(key + ".png", 8*1024*1024, entry.get("sha256") or "")
    return files


ORGANIC = ("creature", "humanoid")
# A preset compiles to numeric values. The player doesn't need a list of character types.
PERSONALITIES = {
    "balanced": (1.0, {}),
    "lively": (0.7, {"stretch": 5, "head-tilt": 5, "yawn": 1}),
    "aloof": (1.5, {"chin-rest": 5, "hair-fix": 4, "blush": 1}),
    "lazy": (1.3, {"yawn": 6, "stretch": 5, "eye-rub": 4}),
    "shy": (1.15, {"blush": 6, "hair-fix": 4}),
    "affectionate": (0.8, {"head-tilt": 5, "blush": 5, "wave": 6}),
}
GESTURES = {
    "yawn": ("Eyelids droop, gently yawn, mouth closes and return to neutral.", [160,240,580,250,180]),
    "stretch": ("Gather in, extend into a full relaxed stretch, release without yawning.", [160,260,580,240,180]),
    "chin-rest": ("Rest the chin on a hand or paw, daydream briefly, then release.", [220,280,850,260,200]),
    "head-tilt": ("Tilt the head curiously to one side and slowly straighten.", [160,220,560,260,160]),
    "hair-fix": ("Brush a loose lock of existing hair aside, let it settle, lower the hand.", [180,220,300,270,200]),
    "blush": ("A shy downward glance, cheeks flush, recover the original expression.", [160,220,600,260,160]),
    "eye-rub": ("Close the eyes, briefly rub one eye, reopen and lower the hand or paw.", [180,180,400,180,200]),
    "wave": ("Lift one hand or paw, wave and return to rest.", [180,200,180,200,180]),
    "nod": ("Dip the head slightly, pause and raise it.", [160,200,220,240]),
}
STATES = {"idle", "standby", "sleep", "resume", "wake"}


def valid_action(name):
    return (re.fullmatch(r"[a-z][a-z0-9-]{0,31}", name) and not name.startswith("row-")
            and name not in {"layers", "spritesheet", "preview", "sizes"})


def action_settings(name, spec, personality):
    weights = PERSONALITIES[personality][1]
    legacy = name in ("stretch", "accent")
    weight = spec.get("weight", weights.get(name, 1 if legacy and personality == "balanced" else 3))
    cooldown = spec.get("cooldownSeconds", 0 if legacy else 25)
    if type(weight) is not int or not 1 <= weight <= 100:
        raise ValueError(f"{name}: weight must be an integer from 1 to 100")
    if type(cooldown) is not int or not 0 <= cooldown <= 3600:
        raise ValueError(f"{name}: cooldownSeconds must be an integer from 0 to 3600")
    return dict(weight=weight, cooldownSeconds=cooldown)
ROW_LENGTHS = (6, 8, 8, 4, 5, 8, 6, 6, 6, 8, 8)
ROLES = ("idle", "move right", "move left", "acknowledge", "attention", "error",
         "waiting", "active", "review", "directions 0-157.5", "directions 180-337.5")


def prepare(args, raw, rows, frames):
    # The model chooses the kind from the reference, never infer anatomy from a file name.
    cues = {
        "creature": ("Use only visible anatomy. Keep contact points grounded.",
                     "rest", "rouse", "a small spontaneous gesture"),
        "humanoid": ("Preserve facial identity, hair, clothing and proportions. Use natural hand poses. "
                     "Do not add animal features. Keep the support point fixed.",
                     "sit and doze off", "open eyes, rub one eye and return to rest", "a subtle nod"),
        "machine": ("Keep rigid surfaces rigid. Use existing indicators, lenses or joints.",
                    "enter low power", "power up", "a sensor sweep or indicator pulse"),
        "object": ("Keep the silhouette and support point. Only move existing movable elements.",
                   "settle", "return to ready", "one short movement with a soft stop"),
        "abstract": ("Preserve geometry, color identity and center. Vary phase or intensity.",
                     "reduce energy", "restore energy", "one ripple or light pulse"),
    }[args.kind]
    prompt = ("Match the supplied identity and style. Transparent background, equal cells, shared scale "
              "and registration, no cutoffs, labels or new features. " + cues[0])
    if args.kind not in ORGANIC:
        prompt += " Do not add a face, limbs, ears, a tail or animal gestures."
    jobs = []
    for row, count in enumerate(ROW_LENGTHS[:rows]):
        note = f"{ROLES[row]}, return smoothly to idle."
        if row == 0:
            note = ("Quiet seamless idle. Lock the camera, silhouette scale, support point and head height. "
                    "Keep facial landmarks aligned, including the last-to-first seam. No head lift, bob, "
                    "zoom or exaggerated breathing. Use small local changes only. Put big gestures in separate clips.")
        if row >= 9:
            note = f"Eight fixed orientations clockwise from {(row-9)*180} degrees, step 22.5, zero is up."
        jobs.append(dict(file=f"{row}.png", frames=count, role=ROLES[row],
                         prompt=f"Create {count} full poses in a single horizontal strip: {note}"))
    plan = dict(kind=args.kind, sharedPrompt=prompt, rows=jobs,
                optionalClips=dict(zip(("standby", "resume", "accent"), cues[1:])))
    if args.new:
        plan["name"] = pet_name(str(args.source))
    else:
        plan["sourceSha256"] = hashlib.sha256(raw).hexdigest()
    plan["motion"] = "subtle" if args.kind in ORGANIC else "none"
    if args.kind in ORGANIC:
        plan["breathingGuide"] = ("If a stationary body layer is available, mark the chest band between "
                                  "shoulders and waist, with separate accessories. Keep feet and face out "
                                  "of that band. Otherwise retain subtle breathing.")
    chosen = args.actions
    if chosen is None:
        chosen = {"humanoid": ["yawn", "stretch", "chin-rest", "head-tilt", "eye-rub"],
                  "creature": ["yawn", "stretch"]}.get(args.kind, [])
    if "stretch" in chosen and "accent" in chosen:
        raise ValueError("Use only one of stretch and accent")
    plan["personality"] = args.personality
    plan["actions"] = {}
    if "stretch" in chosen or "accent" in chosen:
        plan["optionalClips"].pop("accent")
    timings = {}
    for name in chosen:
        if not valid_action(name) or name in STATES:
            raise ValueError(f"Invalid gesture name: {name}")
        note, times = GESTURES.get(name, (f"Perform the requested {name} motion and return to rest.",
                                          [180, 220, 420, 180]))
        plan["actions"][name] = dict(file=name+".png", frames=len(times), prompt=note)
        timings[name] = dict(durationsMs=times, **action_settings(name, {"cooldownSeconds": 25}, args.personality))
    args.output.mkdir(parents=True, exist_ok=False)
    if timings:
        actions = args.output / "actions"
        actions.mkdir()
        (actions / "clips.json").write_text(json.dumps(timings, indent=2) + "\n", encoding="utf-8")
    if not args.new:
        contact_sheet(frames).save(args.output / "idle.png")
        references(raw, frames[0].size).save(args.output / "references.png")
    (args.output / "jobs.json").write_text(json.dumps(plan, indent=2) + "\n", encoding="utf-8")
    return dict(plan=str(args.output / "jobs.json"), rows=rows, kind=args.kind)


def assemble_rows(directory, rows):
    atlas = None
    for row, count in enumerate(ROW_LENGTHS[:rows]):
        path = directory / f"{row}.png"
        with Image.open(path) as strip:
            w, h = strip.width // count, strip.height
            if (strip.format != "PNG" or getattr(strip, "is_animated", False) or strip.width % count or
                    w * 13 != h * 12 or w*h*8*rows > 64_000_000):
                raise ValueError(f"Row {row}: expected {count} equal 12:13 PNG cells, total atlas up to 64 MP")
            if atlas is None:
                atlas = Image.new("RGBA", (8*w, rows*h))
            if atlas.size != (8*w, rows*h):
                raise ValueError(f"Row {row}: cell size differs from row 0")
            rgba = strip.convert("RGBA")
            for i in range(count):
                alpha = rgba.crop((w*i, 0, w*(i+1), h)).getchannel("A")
                low, high = alpha.getextrema()
                if not high or low == 255:
                    raise ValueError(f"Row {row} frame {i}: empty or opaque")
            atlas.paste(rgba, (0, h*row))
    encoded = io.BytesIO()
    atlas.save(encoded, format="PNG")
    data = encoded.getvalue()
    if len(data) > 64*1024*1024:
        raise ValueError("Encoded atlas exceeds 64 MiB")
    return data, [atlas.crop((w*i, 0, w*(i+1), h)) for i in range(6)]


def read_sprite(source):
    if not source.is_dir():
        return source, None
    manifest = source / "pet.json"
    data = json.loads(manifest.read_text(encoding="utf-8")) if manifest.exists() else {}
    if not isinstance(data, dict):
        raise ValueError("Invalid pet.json")
    names = ["spritesheet.webp", "spritesheet.png"]
    configured = data.get("spritesheetPath")
    if isinstance(configured, str) and configured:
        names.insert(0, Path(configured).name)
    for name in names:
        candidate = source / name
        if candidate.is_file():
            return candidate, data.get("spriteVersionNumber")
    raise ValueError("No sprite sheet found")


def inspect(source):
    path, version = read_sprite(source)
    if path.stat().st_size > 64 * 1024 * 1024:
        raise ValueError("Sheet exceeds 64 MiB")
    raw = path.read_bytes()
    with Image.open(io.BytesIO(raw)) as sheet:
        if sheet.format not in ("PNG", "WEBP") or getattr(sheet, "is_animated", False):
            raise ValueError("Expected a static PNG or WebP sheet")
        ext = sheet.format.lower()
        width, height = sheet.size
        rows = next((n for n in (9, 11) if width % 8 == 0 and height % n == 0
                     and width * 208 * n == height * 192 * 8), None)
        if not rows or width * height > 64_000_000:
            raise ValueError("Expected an 8x9 or 8x11 grid of 192:208 cells, up to 64 MP")
        if version is not None and (type(version) is not int or version != (2 if rows == 11 else 1)):
            raise ValueError("spriteVersionNumber does not match the grid")
        w, h = width // 8, height // rows
        frames = [sheet.crop((i*w, 0, (i+1)*w, h)).convert("RGBA") for i in range(6)]
        for i, frame in enumerate(frames):
            low, high = frame.getchannel("A").getextrema()
            if high == 0 or low == 255:
                raise ValueError(f"Idle frame {i} is empty or has no transparent background")
    return raw, ext, rows, frames


def idle_stability(frames):
    """Estimate coherent vertical motion in an upper-center patch, including the loop seam."""
    w, h = 192, 208
    normalized = []
    for frame in frames:
        thumb = frame.resize((w, h), Image.Resampling.LANCZOS)
        alpha = thumb.getchannel("A")
        box = alpha.point(lambda v: 255 if v >= 128 else 0).getbbox()
        gray = Image.new("L", (w, h), 128)
        gray.paste(thumb.convert("L"), mask=alpha)
        normalized.append((gray, box))
    findings = []
    for i, (a, box) in enumerate(normalized):
        j = (i + 1) % len(normalized)
        b, other = normalized[j]
        if i == j or not box or not other:
            continue
        left, top, right, bottom = box
        width, height = right-left, bottom-top
        if width < 16 or height < 24:
            continue
        # Track the central details independently of animated ears, tails and outer margins.
        x0, x1 = round(left + 0.24*width), round(right - 0.24*width)
        y0, y1 = round(top + 0.16*height), round(top + 0.51*height)
        template = a.crop((x0, y0, x1, y1))

        def error(dx, dy):
            current = b.crop((x0+dx, y0+dy, x1+dx, y1+dy))
            diff = ImageChops.difference(template, current)
            return sum(n * v for v, n in enumerate(diff.histogram()))

        initial = error(0, 0)
        dy = 0
        if initial > (x1-x0)*(y1-y0)*2:
            # A blink can change many pixels. Require translation to explain most of the change.
            residual, _, shift = min((error(x, y), abs(y), y)
                                     for x in range(-3, 4) for y in range(-20, 21))
            if residual < initial * 0.55:
                dy = shift
        baseline = other[3] - bottom
        if max(abs(dy), abs(baseline)) > h * 0.01:
            findings.append(dict(start=i, end=j, upperPct=round(100*dy/h, 2),
                                 baselinePct=round(100*baseline/h, 2)))
    return findings


def tile(frame, size, label, smooth=False):
    w, h = size
    canvas = Image.new("RGB", (w + 16, h + 36), "#e7edf5")
    draw = ImageDraw.Draw(canvas)
    draw.rounded_rectangle((3, 3, canvas.width-4, canvas.height-4), 10, fill="#fafcff")
    draw.text((12, 9), label, fill="#21476b")
    sprite = frame.resize(size, Image.Resampling.LANCZOS if smooth else Image.Resampling.NEAREST)
    canvas.paste(sprite, (8, 28), sprite)
    return canvas


def contact_sheet(frames, labels=None):
    result = Image.new("RGB", (208*3, 244*2))
    for i, frame in enumerate(frames):
        label = labels[i] if labels else f"IDLE   /   {i}"
        result.paste(tile(frame, (192, 208), label), (208*(i % 3), 244*(i // 3)))
    return result


def references(raw, size):
    poses = [(0, 0, "FRONT"), (1, 0, "RIGHT"), (2, 0, "LEFT"),
             (3, 1, "RESPONSE"), (5, 3, "ERROR"), (8, 1, "REVIEW")]
    w, h = size
    with Image.open(io.BytesIO(raw)) as sheet:
        poses = [(sheet.crop((i*w, r*h, (i+1)*w, (r+1)*h)).convert("RGBA"),
                  f"{label}   /   {r},{i}") for r, i, label in poses]
    return contact_sheet([p[0] for p in poses], [p[1] for p in poses])


def read_clips(directory, budget, personality, existing=()):
    manifest = directory / "clips.json"
    if manifest.stat().st_size > 16384:
        raise ValueError("clips.json exceeds 16 KiB")
    times = json.loads(manifest.read_text(encoding="utf-8"))
    aliases = {"sleep": "standby", "wake": "resume", "stretch": "accent"}
    if not isinstance(times, dict) or not times or not all(valid_action(name) for name in times):
        raise ValueError("Invalid clip entries in clips.json")
    for old, new in aliases.items():
        if old in times and new in times:
            raise ValueError(f"Use only one of {old} and {new}")
    if {"wake", "resume"} & times.keys() and not {"sleep", "standby"} & (times.keys() | set(existing)):
        raise ValueError("resume/wake requires a standby/sleep clip")
    clips = {}
    for name, value in times.items():
        spec = value if isinstance(value, dict) else {"durationsMs": value}
        allowed = {"durationsMs"} if name in STATES else {"durationsMs", "weight", "cooldownSeconds"}
        if set(spec) - allowed:
            raise ValueError(f"{name}: unsupported clip fields")
        durations = spec.get("durationsMs")
        settings = {} if name in STATES else action_settings(name, spec, personality)
        if (not isinstance(durations, list) or not 1 <= len(durations) <= 24 or
                any(type(ms) is not int or not 40 <= ms <= 5000 for ms in durations)):
            raise ValueError(f"{name}: expected 1-24 durations of 40-5000 ms")
        path = directory / (name + ".png")
        if path.stat().st_size > 8 * 1024 * 1024:
            raise ValueError(f"{name}: PNG exceeds 8 MiB")
        data = path.read_bytes()
        with Image.open(io.BytesIO(data)) as strip:
            if strip.format != "PNG" or getattr(strip, "is_animated", False) or data[24] > 8:
                raise ValueError(f"{name}: expected one static PNG strip with at most 8 bits per channel")
            budget -= strip.width * strip.height
            if budget < 0:
                raise ValueError("Clip pack exceeds 12 MP")
            w, h = strip.width // len(durations), strip.height
            if strip.width % len(durations) or abs(w / h * 13 / 12 - 1) > 0.02:
                raise ValueError(f"{name}: check frame count and 12:13 cell ratio (2% tolerance)")
            frames = []
            for i in range(len(durations)):
                frame = strip.crop((i*w, 0, (i+1)*w, h)).convert("RGBA")
                low, high = frame.getchannel("A").getextrema()
                if high == 0 or low == 255:
                    raise ValueError(f"{name}: empty or opaque frame {i}")
                frames.append(frame)
        entry = dict(durationsMs=durations, sha256=hashlib.sha256(data).hexdigest(), **settings)
        clips[name] = data, entry, frames
    return clips


def read_layers(directory):
    manifest = directory / "layers.json"
    if manifest.stat().st_size > 8192:
        raise ValueError("layers.json exceeds 8 KiB")
    specs = json.loads(manifest.read_text(encoding="utf-8"))
    if not isinstance(specs, list) or not 1 <= len(specs) <= 8:
        raise ValueError("Expected 1-8 layers ordered back to front")

    def bounded(value, low, high):
        return type(value) in (float, int) and low <= value <= high

    parts, images = [], []
    for i, spec in enumerate(specs):
        if not isinstance(spec, dict) or spec.get("motion") not in ("static", "spin", "sway", "pulse"):
            raise ValueError(f"Layer {i}: invalid motion")
        motion = spec["motion"]
        anchor = spec.get("anchor", [0.5, 0.5])
        if not isinstance(anchor, list) or len(anchor) != 2 or not all(bounded(v, 0, 1) for v in anchor):
            raise ValueError(f"Layer {i}: anchor must contain two coordinates between 0 and 1")
        part = dict(anchor=anchor, motion=motion)
        if motion != "static":
            period = spec.get("periodMs")
            if type(period) is not int or not 400 <= period <= 60000:
                raise ValueError(f"Layer {i}: periodMs must be 400-60000")
            part["periodMs"] = period
        if motion == "pulse":
            if not bounded(spec.get("minOpacity"), 0, 1):
                raise ValueError(f"Layer {i}: minOpacity must be 0-1")
            part["minOpacity"] = spec["minOpacity"]
        if motion == "sway":
            if not bounded(spec.get("degrees"), 1, 45):
                raise ValueError(f"Layer {i}: degrees must be 1-45")
            part["degrees"] = spec["degrees"]
        if set(spec) - part.keys():
            raise ValueError(f"Layer {i}: unexpected fields for {motion}")
        parts.append(part)
        path = directory / f"{i}.png"
        if path.stat().st_size > 8 * 1024 * 1024:
            raise ValueError(f"Layer {i}: PNG exceeds 8 MiB")
        with Image.open(path) as image:
            w, h = image.size
            if (image.format != "PNG" or getattr(image, "is_animated", False) or
                    w*h*len(specs) > 12_000_000 or abs(w/h * 13/12 - 1) > 0.02 or
                    (images and image.size != images[0].size)):
                raise ValueError(f"Layer {i}: expected equal static 12:13 PNG canvases, total up to 12 MP")
            frame = image.convert("RGBA")
            low, high = frame.getchannel("A").getextrema()
            if not high or low == 255:
                raise ValueError(f"Layer {i}: empty or opaque")
            images.append(frame)
    strip = Image.new("RGBA", (w*len(images), h))
    for i, image in enumerate(images):
        strip.paste(image, (i*w, 0))
    encoded = io.BytesIO()
    strip.save(encoded, format="PNG")
    data = encoded.getvalue()
    if len(data) > 8 * 1024 * 1024:
        raise ValueError("layers.png exceeds 8 MiB")
    return data, dict(layout="parts-v1", parts=parts, sha256=hashlib.sha256(data).hexdigest()), images


def read_breathing(directory, parts):
    path = directory / "breathing.json"
    if not path.is_file() or path.stat().st_size > 4096:
        raise ValueError("Layered breathing requires a breathing.json file up to 4 KiB")
    spec = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(spec, dict) or set(spec) - {"body", "chest", "followers"}:
        raise ValueError("Expected body, chest and optional followers in breathing.json")
    body, band = spec.get("body"), spec.get("chest")
    if type(body) is not int or not 0 <= body < len(parts) or parts[body]["motion"] != "static":
        raise ValueError("body must identify a static layer")
    if (not isinstance(band, list) or len(band) != 2 or
            not all(type(v) in (int, float) and 0.05 <= v <= 0.95 for v in band) or
            band[1] - band[0] < 0.1 - 1e-9):
        raise ValueError("chest needs two top-down heights in 0.05-0.95, at least 0.1 apart")
    seen = {body}
    followers = spec.get("followers", [])
    if not isinstance(followers, list):
        raise ValueError("followers must be an array")
    for follower in followers:
        if not isinstance(follower, dict) or set(follower) != {"layer", "gain", "delayMs"}:
            raise ValueError("Each follower needs layer, gain and delayMs")
        index, gain, delay = follower["layer"], follower["gain"], follower["delayMs"]
        if type(index) is not int or index in seen or not 0 <= index < len(parts):
            raise ValueError("Each follower must refer to a different non-body layer")
        if (type(gain) not in (float, int) or not 0 <= gain <= 1 or
                type(delay) is not int or not 0 <= delay <= 350):
            raise ValueError("Expected gain 0-1 and delayMs 0-350")
        seen.add(index)
    return spec


def layer_preview(images, parts, smooth):
    # Sample a short preview on a common canvas. The runtime animates each layer independently.
    size = (288, 312)
    mode = Image.Resampling.LANCZOS if smooth else Image.Resampling.NEAREST
    layers = [image.resize(size, mode) for image in images]
    frames = []
    for t in range(0, 4000, 100):
        frame = Image.new("RGBA", size)
        for layer, part in zip(layers, parts):
            phase = (t % part.get("periodMs", 1)) / part.get("periodMs", 1)
            wave = (1 - math.cos(2 * math.pi * phase)) / 2
            if part["motion"] in ("spin", "sway"):
                center = tuple(v*n for v, n in zip(part["anchor"], size))
                angle = -360*phase if part["motion"] == "spin" else wave * part["degrees"]
                layer = layer.rotate(angle, center=center, resample=Image.Resampling.BICUBIC if smooth
                                     else Image.Resampling.NEAREST)
            elif part["motion"] == "pulse":
                layer = layer.copy()
                opacity = 1 - wave*(1-part["minOpacity"])
                layer.putalpha(layer.getchannel("A").point(lambda a: a*opacity))
            frame.alpha_composite(layer)
        frames.append(frame)
    return frames


def size_check(original, enhanced, smooth):
    result = Image.new("RGB", (2*296, 186+336), "#e7edf5")
    for y, size, label in [(0, (140, 150), "1x"), (186, (280, 300), "2x")]:
        for col, (pose, title) in enumerate([(original, "Original"), (enhanced, "HD")]):
            card = tile(pose, size, title + "  /  " + label, col == 1 and smooth)
            result.paste(card, (col*296 + (296-card.width)//2, y))
    return result


def clip_preview(originals, frames, durations, smooth):
    # Merge the two independent timelines so neither side changes the other's tempo.
    ends = list(accumulate(durations))
    stop = max(1320, ends[-1])
    times = set(range(0, stop, 220))
    for start in range(0, stop, ends[-1]):
        times.update(start + ms for ms in ends if start + ms < stop)
    times = sorted(times | {stop})
    size = (280, 300)
    left = [tile(frame, size, "ORIGINAL") for frame in originals]
    right = [tile(frame, size, "CC PETS", smooth) for frame in frames]
    w, h = left[0].size
    images, delays = [], []
    for t, end in zip(times, times[1:]):
        ms = (round(end / 10) - round(t / 10)) * 10
        if not ms:
            continue
        pair = Image.new("RGB", (2*w, h))
        pair.paste(left[t // 220 % 6])
        pair.paste(right[bisect_right(ends, t % ends[-1])], (w, 0))
        images.append(pair)
        delays.append(ms)
    return images, delays


def preview(originals, frames, config):
    # A reproducible 3-cycle then 4-cycle example of the runtime's 2–5 cycle range.
    blink = config.get("blink")
    smooth = config["sampling"] == "smooth"
    size = (280, 300)
    left = [tile(frame, size, "ORIGINAL") for frame in originals]
    right = [tile(frame, size, "CC PETS", smooth) for frame in frames]
    w, h = left[0].size
    sequence = []
    for cycle in range(1, 8 if blink else 2):
        for i in range(6):
            j = blink["open"] if blink and i == blink["closed"] and cycle not in (3, 7) else i
            pair = Image.new("RGB", (2*w, h))
            pair.paste(left[i])
            j = config.get("behavior", {}).get("idleFrame", j)
            pair.paste(right[j], (w, 0))
            sequence.append(pair)
    return sequence


def make_package(args, raw, ext, rows, frames):
    originals = frames
    origin = (dict(name=pet_name(str(args.source)), new=True) if args.new else
              dict(name=pet_name(source_name(args.source)), sha256=hashlib.sha256(raw).hexdigest()))
    if args.rows:
        raw, frames = assemble_rows(args.rows, rows)
        ext = "png"
        if args.new:
            originals = frames
    config = dict(version=1, rows=rows, sha256=hashlib.sha256(raw).hexdigest(), sampling=args.sampling)
    if args.rows:
        config["profile"] = "work-v1"
    explicit = any(v is not None for v in (args.kind, args.motion, args.scan, args.track,
                                            args.emotes, args.rigid, args.idle_frame))
    if explicit or args.layers:
        organic = args.kind in ORGANIC
        legacy = not args.kind and not args.layers and args.idle_frame is None
        has_band = args.layers and (args.layers / "breathing.json").is_file()
        motion = args.motion or ("layered" if organic and has_band else
                                 "subtle" if organic or legacy else "none")
        scan = args.scan if args.scan is not None else organic or legacy
        track = args.track if args.track is not None else organic or legacy
        if args.track and rows != 11:
            raise ValueError("--track needs a v2 sheet with 16 directions")
        emotes = args.emotes if args.emotes is not None else organic or legacy
        rigid = args.rigid if args.rigid is not None else not (organic or legacy)
        config["behavior"] = dict(motion=motion, scan=scan, track=track and rows == 11,
                                  emotes=emotes, rigid=rigid)
        if args.idle_frame is not None:
            config["behavior"]["idleFrame"] = args.idle_frame
    if args.dark_fur_edges:
        config["edgeTreatment"] = "dark-fur"
    if args.personality != "balanced" or args.interval_scale is not None:
        interval = args.interval_scale if args.interval_scale is not None else PERSONALITIES[args.personality][0]
        if not 0.5 <= interval <= 3:
            raise ValueError("--interval-scale must be between 0.5 and 3")
        config.setdefault("behavior", {})["intervalScale"] = interval
    budget = 12_000_000
    if args.layers:
        layer_data, config["idleLayers"], layers = read_layers(args.layers)
        budget -= layers[0].width * layers[0].height * len(layers)
    if config.get("behavior", {}).get("motion") == "layered":
        if not args.layers:
            raise ValueError("--motion layered requires --layers and breathing.json")
        config["behavior"]["breathing"] = read_breathing(args.layers, config["idleLayers"]["parts"])
    clips = read_clips(args.clips, budget, args.personality) if args.clips else {}
    if clips:
        config["clips"] = {name: entry for name, (_, entry, _) in clips.items()}
    if sum((args.idle_frame is not None, bool(args.layers), "idle" in clips, bool(args.blink))) > 1:
        raise ValueError("Choose only one idle source. Omit --blink, --idle-frame, --layers or the idle clip")
    if args.blink:
        closed, opened = args.blink
        if closed == opened or frames[closed].tobytes() == frames[opened].tobytes():
            raise ValueError("Choose distinct closed and open poses")
        config["blink"] = {"closed": closed, "open": opened}
    elif not args.rows and args.sampling == "pixel" and not clips and not args.dark_fur_edges and "behavior" not in config:
        raise ValueError("No change selected. Inspect the sheet first or choose --smooth")
    filename = "spritesheet." + ext
    manifest = {"spriteVersionNumber": 2 if rows == 11 else 1, "spritesheetPath": filename}
    smooth = args.sampling == "smooth"
    if args.layers:
        poses = layer_preview(layers, config["idleLayers"]["parts"], smooth)
        images, delays = clip_preview(originals, poses, [100] * len(poses), smooth)
        checked = poses
    elif "idle" in clips:
        _, entry, poses = clips["idle"]
        images, delays = clip_preview(originals, poses, entry["durationsMs"], smooth)
        checked = poses
    else:
        images, delays = preview(originals, frames, config), 220
        checked = frames if args.idle_frame is None else [frames[args.idle_frame]]
    findings = idle_stability(checked)
    if args.new:
        images = [image.crop((image.width//2, 0, image.width, image.height)) for image in images]
    if args.blink:
        without_blink = frames.copy()
        without_blink[closed] = frames[opened]
        for finding in idle_stability(without_blink):
            if finding not in findings:
                findings.append(dict(finding, variant="open"))
    if len(json.dumps(config, indent=2).encode()) + 1 > 16384:
        raise ValueError("cc-pet.json exceeds 16 KiB; reduce the number of actions")
    args.output.mkdir(parents=True, exist_ok=False)
    report = dict(frames=len(checked), thresholdPct=1, warnings=findings)
    (args.output / "idle-review.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    if findings:
        print(f"Review idle motion in {args.output / 'idle-review.json'}: {findings}", file=sys.stderr)
    (args.output / filename).write_bytes(raw)
    if args.rows:
        w, h = frames[0].size
        with Image.open(io.BytesIO(raw)) as atlas:
            for row, count in enumerate(ROW_LENGTHS[:rows]):
                cells = [atlas.crop((i*w, row*h, (i+1)*w, (row+1)*h)) for i in range(count)]
                tiles = [tile(cell, (192, 208), ROLES[row].upper(), smooth) for cell in cells]
                tiles[0].save(args.output / f"row-{row}.gif", save_all=True, append_images=tiles[1:],
                              duration=220, loop=0)
    if args.layers:
        (args.output / "layers.png").write_bytes(layer_data)
        if not args.new:
            size_check(originals[0], poses[0], smooth).save(args.output / "sizes.png")
    for name, obj in [("pet.json", manifest), ("cc-pet.json", config), ("install-source.json", origin)]:
        (args.output / name).write_text(json.dumps(obj, indent=2) + "\n", encoding="utf-8")
    images[0].save(args.output / "preview.gif", save_all=True, append_images=images[1:],
                   loop=0, duration=delays)
    save_clips(args.output, clips, None if args.new else originals, smooth)
    return config


def save_clips(output, clips, originals, smooth):
    for name, (data, entry, poses) in clips.items():
        (output / (name + ".png")).write_bytes(data)
        if name == "idle" and originals:
            size_check(originals[0], poses[0], smooth).save(output / "sizes.png")
        else:
            tiles = [tile(pose, (280, 300), name.upper(), smooth) for pose in poses]
            tiles[0].save(output / (name + ".gif"), save_all=True, append_images=tiles[1:],
                          duration=entry["durationsMs"], loop=0)


def revise_package(args, raw, ext, rows, frames):
    """Keep the verified base, layer stack and unrelated clips when adding or repairing art."""
    if not args.clips and not getattr(args, "sheet", None):
        raise ValueError("Supply --clips or --sheet")
    files = {}
    if (args.source / "cc-pet.json").exists():
        files = runtime_files(args.source)
        config = json.loads(files.pop("cc-pet.json"))
        manifest = json.loads(files.pop("pet.json"))
        if config.get("rows") != rows:
            raise ValueError("Package row count mismatch")
    else:
        config = dict(version=1, rows=rows, sampling="pixel")
        manifest = dict(spriteVersionNumber=2 if rows == 11 else 1)
    origin = dict(name=pet_name(source_name(args.source)), sha256=hashlib.sha256(raw).hexdigest())
    originals = frames
    if getattr(args, "sheet", None):
        raw, ext, new_rows, frames = inspect(args.sheet)
        if new_rows != rows or frames[0].size != originals[0].size:
            raise ValueError("Repair must preserve row count and cell size")
    if manifest.get("spritesheetPath"):
        files.pop(manifest["spritesheetPath"], None)
    manifest["spritesheetPath"] = "spritesheet." + ext
    config["sha256"] = hashlib.sha256(raw).hexdigest()
    old = config.setdefault("clips", {})
    clips = read_clips(args.clips, 12_000_000, "balanced", old) if args.clips else {}
    for name, (_, entry, _) in clips.items():
        if args.action == "extend" and name in old:
            raise ValueError(f"{name} already exists. Use repair to replace it")
        if name == "idle" and ("idleLayers" in config or "blink" in config or
                               "idleFrame" in config.get("behavior", {})):
            raise ValueError("The existing idle configuration conflicts with this clip")
        old[name] = entry
        files.pop(name + ".png", None)
    for a, b in (("stretch", "accent"), ("standby", "sleep"), ("resume", "wake")):
        if a in old and b in old:
            raise ValueError(f"Use only one of {a} and {b}")
    pixels = 0
    for data in [*files.values(), *(item[0] for item in clips.values())]:
        with Image.open(io.BytesIO(data)) as strip:
            pixels += strip.width * strip.height
    if pixels > 12_000_000 or len(json.dumps(config, indent=2).encode()) + 1 > 16384:
        raise ValueError("Package exceeds the 12 MP or 16 KiB metadata budget")
    files[manifest["spritesheetPath"]] = raw
    smooth = config.get("sampling") == "smooth"
    images, delays = preview(originals, frames, config), 220
    checked = frames
    if "idle" in clips:
        _, entry, checked = clips["idle"]
        images, delays = clip_preview(originals, checked, entry["durationsMs"], smooth)
    args.output.mkdir(parents=True, exist_ok=False)
    for name, data in files.items():
        (args.output / name).write_bytes(data)
    review = dict(frames=len(checked), thresholdPct=1, warnings=idle_stability(checked))
    for name, obj in [("pet.json", manifest), ("cc-pet.json", config),
                      ("install-source.json", origin), ("idle-review.json", review)]:
        (args.output / name).write_text(json.dumps(obj, indent=2) + "\n", encoding="utf-8")
    images[0].save(args.output / "preview.gif", save_all=True, append_images=images[1:], loop=0, duration=delays)
    save_clips(args.output, clips, None, smooth)
    return dict(package=str(args.output), updated=list(clips), warnings=review["warnings"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("workspace", help="Create an isolated authoring run").add_argument("name")
    install = commands.add_parser("install", help="Add NAME-HD or back up and replace NAME")
    install.add_argument("source", type=Path)
    install.add_argument("name", nargs="?", help="Original pet name (required for older packages)")
    install.add_argument("--mode", choices=("add", "replace"), default="add")
    inspect_parser = commands.add_parser("inspect")
    inspect_parser.add_argument("--references", action="store_true", help="Show six identity references")
    plan_parser = commands.add_parser("plan")
    plan_parser.add_argument("--kind", choices=KINDS, required=True)
    plan_parser.add_argument("--actions", nargs="*", help="Optional gesture names, e.g. yawn stretch hair-fix")
    build_parser = commands.add_parser("build")
    for command in (plan_parser, build_parser):
        command.add_argument("--new", action="store_true", help="Use the first argument as a new pet name")
        command.add_argument("--directions", action="store_true", help="Include 16 directions for a new pet")
        command.add_argument("--personality", choices=PERSONALITIES, default="balanced")
    build_parser.add_argument("--interval-scale", type=float, help="Idle action interval multiplier (0.5-3)")
    extend = commands.add_parser("extend", help="Add clips while preserving existing animations")
    extend.add_argument("--clips", type=Path, required=True)
    repair = commands.add_parser("repair", help="Replace specific clips or supply a corrected sheet")
    repair.add_argument("--clips", type=Path)
    repair.add_argument("--sheet", type=Path)
    for command in (inspect_parser, plan_parser, build_parser, extend, repair):
        command.add_argument("source", type=Path)
        command.add_argument("output", type=Path, help="New contact PNG (inspect) or new directory (plan/build)")
    build_parser.add_argument("--blink", type=int, nargs=2, choices=range(6), metavar=("CLOSED", "OPEN"))
    build_parser.add_argument("--clips", type=Path, help="Directory with clips.json and PNG strips")
    build_parser.add_argument("--rows", type=Path, help="Complete directory of numbered PNG action strips")
    build_parser.add_argument("--kind", choices=KINDS,
                              help="Select sensible defaults; non-creatures have no automatic body movement")
    build_parser.add_argument("--motion", choices=("none", "hover", "subtle", "layered", "breathe"),
                              help="Organic default: subtle, or layered with calibrated breathing.json")
    build_parser.add_argument("--scan", action=argparse.BooleanOptionalAction, help="Allow spontaneous row 3")
    build_parser.add_argument("--track", action=argparse.BooleanOptionalAction, help="Allow v2 cursor tracking")
    build_parser.add_argument("--emotes", action=argparse.BooleanOptionalAction, help="Allow multi-click emotions")
    build_parser.add_argument("--rigid", action=argparse.BooleanOptionalAction, help="Disable landing squash")
    build_parser.add_argument("--idle-frame", type=int, choices=range(6), help="Hold an inspected idle pose")
    build_parser.add_argument("--layers", type=Path, help="Directory with layers.json and numbered PNGs")
    build_parser.add_argument("--smooth", dest="sampling", action="store_const", const="smooth", default="pixel")
    build_parser.add_argument("--dark-fur-edges", action="store_true",
                              help="Suppress pale rim light on dark fur in the macOS renderer")
    args = parser.parse_args()
    try:
        if args.action == "workspace":
            print(create_workspace(args.name))
            return
        if args.action == "install":
            print(json.dumps(install_package(args.source, args.name, args.mode), ensure_ascii=False))
            return
        require_workspace(args.output)
        if args.output.exists() or args.output.is_symlink():
            raise ValueError(f"Output already exists: {args.output}")
        new = getattr(args, "new", False)
        if getattr(args, "directions", False) and not new:
            raise ValueError("--directions only applies to new pets")
        if not new and args.source.is_dir() and args.source.resolve() in args.output.resolve().parents:
            raise ValueError("Choose an output outside the source directory")
        for option in ("layers", "clips", "rows"):
            directory = getattr(args, option, None)
            if directory and directory.resolve() in args.output.resolve().parents:
                raise ValueError("Choose an output outside the supplied asset directories")
        if new:
            pet_name(str(args.source))
            if args.action == "build" and not args.rows:
                raise ValueError("New pets require --rows")
            raw, ext, rows, frames = None, "png", 11 if args.directions else 9, None
        else:
            raw, ext, rows, frames = inspect(args.source)
        if args.action == "plan":
            print(json.dumps(prepare(args, raw, rows, frames)))
        elif args.action in ("extend", "repair"):
            print(json.dumps(revise_package(args, raw, ext, rows, frames), ensure_ascii=False))
        elif args.action == "inspect":
            args.output.parent.mkdir(parents=True, exist_ok=True)
            with args.output.open("xb") as file:
                image = references(raw, frames[0].size) if args.references else contact_sheet(frames)
                image.save(file, format="PNG")
            print(json.dumps(dict(rows=rows, cell=frames[0].size, contact=str(args.output),
                                  idleWarnings=idle_stability(frames))))
        else:
            print(json.dumps(make_package(args, raw, ext, rows, frames)))
    except (OSError, ValueError, Image.DecompressionBombError) as exc:
        parser.error(str(exc))


if __name__ == "__main__":
    main()
