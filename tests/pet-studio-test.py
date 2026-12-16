"""Optional Studio tests, run with python3 tests/pet-studio-test.py (Pillow)."""
import hashlib
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
TOOL = ROOT / "skills/cc-pets-studio/scripts/studio.py"
BYTE_MOCHI = ROOT / "Sources/CCPets/Resources/ByteMochi/spritesheet.webp"


class StudioTest(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.home = Path(work.name)
        # Keep the test interpreter's Pillow when redirecting the user site under HOME.
        self.env = dict(os.environ, HOME=str(self.home), PYTHONPATH=os.pathsep.join(sys.path))
        self.work = self.new_run("桌宠 Test")
        self.output = self.work / "Plus"

    def new_run(self, name):
        return Path(subprocess.check_output([sys.executable, TOOL, "workspace", name],
                                           env=self.env, text=True).strip())

    def invoke(self, *args, success=True):
        result = subprocess.run([sys.executable, TOOL, *args], text=True, capture_output=True, env=self.env)
        self.assertEqual(result.returncode, 0 if success else 2, result.stderr)
        return json.loads(result.stdout) if success else result.stderr

    def test_workspace_and_install(self):
        self.assertEqual(self.work.parent, self.home / ".cc-pets/workspace/桌宠 Test")
        self.assertNotEqual(self.work, self.new_run("桌宠 Test"))
        for name in ("../escape", ".hidden", "a/b", " "):
            self.invoke("workspace", name, success=False)
        link = self.work / "escape"
        link.symlink_to(self.home, target_is_directory=True)
        for invalid in (self.home / "output", self.home / ".cc-pets/pets/X", link / "out"):
            self.assertIn("workspace", self.invoke("build", BYTE_MOCHI, invalid, "--smooth", success=False))
            self.assertFalse(invalid.exists())
        source = self.work / "示例.webp"
        source.write_bytes(BYTE_MOCHI.read_bytes())
        self.invoke("build", source, self.output, "--smooth")
        self.invoke("install", self.output, "../unsafe", success=False)
        (self.output / "notes.txt").write_text("draft")
        installed = self.invoke("install", self.output, "--mode", "add")
        target = self.home / ".cc-pets/pets/示例-HD"
        self.assertEqual(Path(installed["installed"]), target)
        self.assertIsNone(installed["backup"])
        self.assertEqual({f.name for f in target.iterdir()}, {"pet.json", "cc-pet.json", "spritesheet.webp"})
        self.assertIn("already exists", self.invoke("install", self.output, success=False))
        self.invoke("install", self.output, "other", "--mode", "replace", success=False)
        self.invoke("install", self.output, "--mode", "replace", success=False)
        self.invoke("install", self.output, "--mode", "invalid", success=False)
        self.assertEqual((target / "spritesheet.webp").read_bytes(), BYTE_MOCHI.read_bytes())

    def test_new_pet_from_rows(self):
        plan = self.work / "plan"
        self.invoke("plan", "Demo", plan, "--new", "--kind", "machine", "--directions")
        jobs = json.loads((plan / "jobs.json").read_text())
        self.assertEqual(len(jobs["rows"]), 11)
        self.assertFalse((plan / "references.png").exists())
        for job in jobs["rows"]:
            row = Image.new("RGBA", (12*job["frames"], 13))
            for i in range(job["frames"]):
                row.putpixel((i*12+3, 3), (30, 140, 220, 255))
            row.save(plan / job["file"])
        self.invoke("build", "Demo", self.output, "--new", "--directions", "--kind", "machine", "--rows", plan)
        target = self.invoke("install", self.output)
        self.assertEqual(Path(target["installed"]).name, "Demo")
        self.invoke("install", self.output, "--mode", "replace", success=False)
        self.invoke("build", "Demo", self.work / "invalid", "--new", success=False)

    def test_extend_and_repair_preserve_existing_pack(self):
        original = BYTE_MOCHI.parent
        cfg = json.loads((original / "cc-pet.json").read_text())
        art = self.work / "art"
        art.mkdir()
        (art / "clips.json").write_text('{"nod":[250,250]}')
        strip = Image.new("RGBA", (24, 13))
        strip.putpixel((1, 1), (45, 55, 60, 255))
        strip.putpixel((14, 2), (45, 55, 60, 255))
        strip.save(art / "nod.png")
        result = self.invoke("extend", original, self.output, "--clips", art)
        self.assertEqual(result["updated"], ["nod"])
        cfg2 = json.loads((self.output / "cc-pet.json").read_text())
        cfg2["clips"].pop("nod")
        self.assertEqual(cfg2, cfg)
        for name in ["layers.png", "spritesheet.webp", "sleep.png", "stretch.png"]:
            self.assertEqual((self.output / name).read_bytes(), (original / name).read_bytes())
        repaired = self.work / "repair"
        self.invoke("extend", self.output, repaired, "--clips", art, success=False)
        (art / "clips.json").write_text('{"nod":[200,400]}')
        self.invoke("repair", self.output, repaired, "--clips", art)
        cfg3 = json.loads((repaired / "cc-pet.json").read_text())
        self.assertEqual(cfg3["clips"]["nod"]["durationsMs"], [200, 400])
        self.assertEqual(cfg3["idleLayers"], cfg["idleLayers"])

    def installed_source(self):
        target = self.home / ".cc-pets/pets/墨团"
        target.mkdir(parents=True)
        (target / "spritesheet.webp").write_bytes(BYTE_MOCHI.read_bytes())
        (target / "pet.json").write_text('{"spriteVersionNumber":1}')
        (target / "old").mkdir()
        (target / "old/.notes").write_text("custom")
        self.invoke("build", target, self.output, "--smooth")
        return target

    def test_add_and_replace(self):
        original = self.installed_source()
        new = self.invoke("install", self.output)
        self.assertEqual(Path(new["installed"]), original.with_name("墨团-HD"))
        self.assertTrue((original / "old/.notes").is_file())
        self.assertIn("already exists", self.invoke("install", self.output, "--mode", "add", success=False))
        installed = self.invoke("install", self.output, "--mode", "replace")
        backup = Path(installed["backup"])
        self.assertEqual(backup.parent.parent, self.work.resolve())
        self.assertEqual(backup.name, "墨团")
        self.assertEqual((backup / "old/.notes").read_text(), "custom")
        self.assertEqual((backup / "pet.json").read_text(), '{"spriteVersionNumber":1}')
        self.assertEqual(Path(installed["installed"]), original)
        self.assertEqual({f.name for f in original.iterdir()}, set(new["files"]))
        self.assertTrue((original / "cc-pet.json").is_file())
        again = self.invoke("install", self.output, "--mode", "replace")
        self.assertNotEqual(again["backup"], str(backup))
        self.assertTrue((backup / "old/.notes").exists())

    def test_stale_or_corrupt_package_does_not_move_original(self):
        original = self.installed_source()
        (original / "spritesheet.webp").write_bytes(b"changed after build")
        self.assertIn("changed", self.invoke("install", self.output, "--mode", "replace", success=False))
        (original / "spritesheet.webp").write_bytes(BYTE_MOCHI.read_bytes())
        (self.output / "spritesheet.webp").write_bytes(b"changed")
        self.assertIn("Checksum", self.invoke("install", self.output, "--mode", "replace", success=False))
        self.assertTrue((original / "old/.notes").exists())
        self.assertFalse(list(self.work.glob("backup-*")))

    def test_replace_rolls_back_on_publish_failure(self):
        original = self.installed_source()
        rename = Path.rename
        def fail_publish(src, dst):
            if src.name == "ready":
                raise OSError("simulated publish failure")
            return rename(src, dst)
        with patch.dict(os.environ, self.env):
            install = runpy.run_path(str(TOOL))["install_package"]
            with patch.object(Path, "rename", fail_publish), self.assertRaisesRegex(OSError, "simulated"):
                install(self.output, mode="replace")
        self.assertEqual((original / "old/.notes").read_text(), "custom")
        self.assertFalse((original / "cc-pet.json").exists())
        self.assertFalse(list(original.parent.glob(".install-*")))

    def test_install_legacy_and_symlinks(self):
        self.invoke("build", BYTE_MOCHI, self.output, "--smooth")
        legacy = self.work / "legacy"
        legacy.mkdir()
        for name in ("pet.json", "cc-pet.json", "spritesheet.webp"):
            (legacy / name).write_bytes((self.output / name).read_bytes())
        installed = self.invoke("install", legacy, "旧版")
        self.assertEqual(Path(installed["installed"]).name, "旧版-HD")
        directory = self.home / ".cc-pets/pets"
        (directory / "旧版").symlink_to(self.output, target_is_directory=True)
        self.invoke("install", legacy, "旧版", "--mode", "replace", success=False)
        self.assertTrue((directory / "旧版").is_symlink())

    def test_humanoid_actions(self):
        plan = self.work / "plan"
        self.invoke("plan", BYTE_MOCHI, plan, "--kind", "humanoid", "--personality", "lazy",
                    "--actions", "yawn", "stretch", "hair-fix", "custom-nod")
        jobs = json.loads((plan / "jobs.json").read_text())
        self.assertNotIn("accent", jobs["optionalClips"])
        self.assertEqual(set(jobs["actions"]), {"yawn", "stretch", "hair-fix", "custom-nod"})
        directory = plan / "actions"
        manifest = directory / "clips.json"
        settings = json.loads(manifest.read_text())
        self.assertGreater(settings["yawn"]["weight"], settings["hair-fix"]["weight"])
        settings["custom-nod"].update(weight=7, cooldownSeconds=42)
        manifest.write_text(json.dumps(settings))
        for key, job in jobs["actions"].items():
            n = job["frames"]
            strip = Image.new("RGBA", (12*n, 13))
            for i in range(n):
                strip.putpixel((12*i+3+i, 5), (255, 100, 90, 255))
            strip.save(directory / job["file"])
        cfg = self.invoke("build", BYTE_MOCHI, self.output, "--kind", "humanoid",
                          "--clips", directory, "--personality", "lazy")
        self.assertEqual(cfg["behavior"]["motion"], "subtle")
        self.assertEqual(cfg["behavior"]["intervalScale"], 1.3)
        self.assertEqual(cfg["clips"]["custom-nod"]["cooldownSeconds"], 42)
        self.assertEqual(cfg["clips"]["custom-nod"]["weight"], 7)
        files = self.invoke("install", self.output, "--mode", "add")["files"]
        for key in settings:
            self.assertIn(key + ".png", files)
            self.assertNotIn(key + ".gif", files)
            self.assertTrue((self.output / (key + ".gif")).exists())

    def test_invalid_action_metadata(self):
        clips = self.work / "clips"
        clips.mkdir()
        for name, entry in [("yawn", {"weight": True}), ("stretch", {"weight": 101}),
                            ("yawn", {"cooldownSeconds": -1}), ("wake", {"weight": 1}),
                            ("layers", {}), ("row-1", {}), ("../oops", {})]:
            (clips / "clips.json").write_text(json.dumps({name: dict(entry, durationsMs=[100])}))
            self.invoke("build", BYTE_MOCHI, self.output, "--clips", clips, success=False)
        self.invoke("build", BYTE_MOCHI, self.output, "--interval-scale", "0", success=False)
        self.assertFalse(self.output.exists())

    def test_original_and_preview(self):
        report = self.invoke("inspect", BYTE_MOCHI, self.work / "idle.png")
        self.assertEqual(report["cell"], [384, 416])
        raw = BYTE_MOCHI.read_bytes()
        self.invoke("build", BYTE_MOCHI, self.output, "--blink", "2", "1")
        config = json.loads((self.output / "cc-pet.json").read_text())
        self.assertEqual(config["sha256"], hashlib.sha256(raw).hexdigest())
        self.assertEqual(config["blink"], {"closed": 2, "open": 1})
        self.assertEqual(config["sampling"], "pixel")
        self.assertEqual(raw, (self.output / "spritesheet.webp").read_bytes())
        with Image.open(self.output / "preview.gif") as gif:
            self.assertEqual(gif.n_frames, 42)
            # Compare the pose below the labels. GIF palette quantization may vary slightly.
            for i in range(42):
                gif.seek(i)
                self.assertEqual(gif.info["duration"], 220)
                w, h = gif.width // 2, gif.height
                left = gif.crop((0, 28, w, h)).convert("RGB")
                right = gif.crop((w, 28, 2*w, h)).convert("RGB")
                changed = sum(abs(a-b) > 40 for a, b in zip(left.tobytes(), right.tobytes()))
                self.assertEqual(changed > 1000, i in (2, 8, 20, 26, 32), i)
        self.assertIn("already exists", self.invoke("build", BYTE_MOCHI, self.output,
                                                  "--smooth", success=False))
        self.assertEqual(raw, BYTE_MOCHI.read_bytes())

    def test_v2_directory(self):
        source = self.work / "v2"
        source.mkdir()
        manifest = source / "pet.json"
        manifest.write_text('{"spriteVersionNumber":2,"spritesheetPath":"custom.png"}')
        sheet = Image.new("RGBA", (8*12, 11*13))
        for i in range(8*11):
            sheet.putpixel((i % 8 * 12, i // 8 * 13), (i, 120, 220, 255))
        sheet.save(source / "custom.png")
        config = self.invoke("build", source, self.output, "--smooth")
        self.assertEqual(config["rows"], 11)
        self.assertEqual(config["sampling"], "smooth")
        self.assertNotIn("blink", config)
        self.assertEqual(json.loads((self.output / "pet.json").read_text())["spriteVersionNumber"], 2)
        self.assertEqual((self.output / "spritesheet.png").read_bytes(), (source / "custom.png").read_bytes())
        manifest.write_text('{"spriteVersionNumber":1,"spritesheetPath":"custom.png"}')
        self.assertIn("does not match", self.invoke("inspect", source, self.work / "bad.png", success=False))

    def test_single_frame_hd_idle(self):
        source = self.work / "single-frame"
        source.mkdir()
        (source / "clips.json").write_text('{"idle":[1320]}')
        pose = Image.new("RGBA", (384, 416))
        pose.paste((45, 120, 190, 255), (96, 64, 288, 352))
        pose.save(source / "idle.png")
        result = self.invoke("build", BYTE_MOCHI, self.output, "--clips", source, "--smooth")
        self.assertEqual(result["clips"]["idle"]["durationsMs"], [1320])
        self.assertEqual((source / "idle.png").read_bytes(), (self.output / "idle.png").read_bytes())
        with Image.open(self.output / "sizes.png") as preview:
            self.assertEqual(preview.size, (592, 522))

    def test_hd_clips(self):
        refs = self.work / "identity.png"
        self.invoke("inspect", BYTE_MOCHI, refs, "--references")
        with Image.open(refs) as image:
            self.assertEqual(image.size, (624, 488))
        clips = self.work / "clips"
        clips.mkdir()
        poses = Image.new("RGBA", (24, 13))
        poses.putpixel((5, 5), (255, 0, 0, 255))
        poses.putpixel((17, 5), (0, 0, 255, 255))
        timings = {"idle": [100, 300], "sleep": [600, 400], "wake": [110, 90], "stretch": [120, 240]}
        for name in timings:
            poses.save(clips / (name + ".png"))
        manifest = clips / "clips.json"
        manifest.write_text(json.dumps(timings))
        args = ("build", BYTE_MOCHI, self.output, "--clips", clips, "--smooth")
        self.assertIn("Omit --blink", self.invoke(*args, "--blink", "2", "1", success=False))
        result = self.invoke(*args)
        for name, durations in timings.items():
            entry = result["clips"][name]
            file = name + ".png"
            self.assertEqual((clips / file).read_bytes(), (self.output / file).read_bytes())
            self.assertEqual(entry["durationsMs"], durations)
            self.assertEqual(entry["sha256"], hashlib.sha256((self.output / file).read_bytes()).hexdigest())
        with Image.open(self.output / "stretch.gif") as image:
            self.assertEqual(image.n_frames, 2)
            self.assertEqual(image.info["duration"], 120)
            image.seek(1)
            self.assertEqual(image.info["duration"], 240)
        self.assertTrue((self.output / "sizes.png").is_file())
        self.assertEqual((self.output / "spritesheet.webp").read_bytes(), BYTE_MOCHI.read_bytes())

    def test_clip_rejection(self):
        clips = self.work / "clips"
        clips.mkdir()
        Image.new("RGBA", (24, 13)).save(clips / "idle.png")
        for data, expected in [({"../bad": [100]}, "entries"), ({"wake": [500]}, "requires"),
                               ({"idle": [True]}, "durations"), ({"idle": [39]}, "durations"),
                               ({"idle": [100]}, "ratio"), ({"idle": [40, 80]}, "empty")]:
            (clips / "clips.json").write_text(json.dumps(data))
            error = self.invoke("build", BYTE_MOCHI, self.output, "--clips", clips, success=False)
            self.assertIn(expected, error)
            self.assertFalse(self.output.exists())

    def test_dark_fur_opt_in(self):
        config = self.invoke("build", BYTE_MOCHI, self.output, "--dark-fur-edges")
        self.assertEqual(config["edgeTreatment"], "dark-fur")
        self.assertEqual((self.output / "spritesheet.webp").read_bytes(), BYTE_MOCHI.read_bytes())

    def test_object_uses_selected_pose_without_emotes(self):
        config = self.invoke("build", BYTE_MOCHI, self.output, "--kind", "object", "--idle-frame", "3")
        self.assertEqual(config["behavior"], dict(motion="none", scan=False, track=False,
                                                 emotes=False, idleFrame=3, rigid=True))
        self.assertNotIn("blink", config)
        self.assertNotIn("clips", config)
        with Image.open(self.output / "preview.gif") as gif:
            # The right side remains on the selected pose through all six frames.
            for i in (0, 3, 5):
                gif.seek(i)
                pose = gif.crop((gif.width//2, 28, gif.width, gif.height)).convert("RGB")
                if i == 0:
                    first = pose.tobytes()
                else:
                    self.assertLess(sum(abs(a-b) > 45 for a, b in zip(first, pose.tobytes())), 1000)

    def test_idle_motion_detects_head_jump_and_seam_but_not_blink(self):
        path = self.work / "idle-test.png"
        sheet = Image.new("RGBA", (192*8, 208*9))
        for i in range(6):
            x, y = i*192, -10 if i == 5 else 0
            sheet.paste("#343843", (x+45, 30, x+145, 198))
            sheet.paste("#976745", (x+58, 63+y, x+132, 110+y))
            sheet.paste("#ecadbe", (x+89, 88+y, x+102, 96+y))
            for eye in (65, 110):
                sheet.paste("#ffe259", (x+eye, 72+y, x+eye+13, (74 if i == 2 else 83)+y))
        sheet.save(path)
        report = self.invoke("inspect", path, self.work / "check.png")
        warnings = report["idleWarnings"]
        self.assertEqual([(f["start"], f["end"]) for f in warnings], [(4, 5), (5, 0)])
        self.assertEqual(warnings[0]["baselinePct"], 0)
        self.assertLess(warnings[0]["upperPct"], -4)
        self.invoke("build", path, self.output, "--kind", "creature")
        review = json.loads((self.output / "idle-review.json").read_text())
        self.assertEqual(review["warnings"], warnings)
        self.assertEqual((self.output / "spritesheet.png").read_bytes(), path.read_bytes())
        still = self.work / "static"
        self.invoke("build", path, still, "--kind", "creature", "--idle-frame", "0")
        self.assertFalse(json.loads((still / "idle-review.json").read_text())["warnings"])

    def test_plan_and_rebuild_all_rows(self):
        for version, count in [(1, 9), (2, 11)]:
            path = self.work / f"v{version}.png"
            sheet = Image.new("RGBA", (8*12, 13*count))
            for i in range(6):
                sheet.putpixel((i*12+3, 3), (0, 120, 70, 255))
            sheet.save(path)
            plan = self.work / f"plan{version}"
            self.invoke("plan", path, plan, "--kind", "machine")
            jobs = json.loads((plan / "jobs.json").read_text())
            self.assertEqual(len(jobs["rows"]), count)
            self.assertEqual(set(jobs["optionalClips"]), {"standby", "resume", "accent"})
            for row, job in enumerate(jobs["rows"]):
                strip = Image.new("RGBA", (job["frames"]*24, 26))
                for i in range(job["frames"]):
                    strip.putpixel((i*24+10, 5), (row, i, 200, 255))
                strip.save(plan / job["file"])
            out = self.work / f"pack{version}"
            config = self.invoke("build", path, out, "--rows", plan, "--kind", "machine")
            self.assertEqual(config["profile"], "work-v1")
            self.assertFalse(config["behavior"]["track"])
            self.assertEqual(config["sha256"], hashlib.sha256((out / "spritesheet.png").read_bytes()).hexdigest())
            with Image.open(out / "spritesheet.png") as image:
                self.assertEqual(image.size, (8*24, 26*count))
                self.assertEqual(image.getpixel((10, 26*(count-1)+5)), (count-1, 0, 200, 255))
                self.assertEqual(image.getpixel((7*24+10, 5))[3], 0)
            self.assertTrue((out / f"row-{count-1}.gif").is_file())

    def test_layered_breathing(self):
        art = self.work / "body"
        art.mkdir()
        parts = [{"motion": "sway", "degrees": 3, "periodMs": 4500}, {"motion": "static"}]
        (art / "layers.json").write_text(json.dumps(parts))
        pose = Image.new("RGBA", (48, 52))
        pose.paste((20, 80, 100, 255), (8, 6, 29, 47))
        for i in range(2):
            pose.save(art / f"{i}.png")
        spec = {"body": 1, "chest": [0.42, 0.65],
                "followers": [{"layer": 0, "gain": 0.5, "delayMs": 170}]}
        path = art / "breathing.json"
        path.write_text(json.dumps(spec))
        cfg = self.invoke("build", BYTE_MOCHI, self.output, "--layers", art, "--kind", "humanoid")
        self.assertEqual(cfg["behavior"]["motion"], "layered")
        self.assertEqual(cfg["behavior"]["breathing"], spec)
        for change in ({"body": 0}, {"body": True}, {"chest": [0.62, 0.5]},
                       {"chest": [0.4, 0.44]}, {"followers": spec["followers"]*2},
                       {"followers": [{"layer": 1, "gain": 0.5, "delayMs": 150}]}):
            path.write_text(json.dumps(dict(spec, **change)))
            self.invoke("build", BYTE_MOCHI, self.work / "bad", "--layers", art,
                        "--motion", "layered", success=False)
        self.invoke("build", BYTE_MOCHI, self.work / "bad", "--motion", "layered", success=False)
        cfg = self.invoke("build", BYTE_MOCHI, self.work / "off", "--kind", "creature", "--motion", "none")
        self.assertEqual(cfg["behavior"]["motion"], "none")

    def test_machine_parts_and_standby(self):
        art = self.work / "art"
        art.mkdir()
        parts = [{"motion": "static"}, {"motion": "spin", "anchor": [0.25, 0.5], "periodMs": 1800},
                 {"motion": "pulse", "periodMs": 800, "minOpacity": 0.2},
                 {"motion": "sway", "degrees": 12, "periodMs": 2500}]
        for i, part in enumerate(parts):
            layer = Image.new("RGBA", (48, 52))
            layer.paste((50*i, 130, 150, 255), (6+i*9, 20, 12+i*9, 25))
            layer.save(art / f"{i}.png")
        manifest = art / "layers.json"
        manifest.write_text(json.dumps(parts))
        durations = {"standby": [800], "resume": [180], "accent": [600]}
        (art / "clips.json").write_text(json.dumps(durations))
        for name in durations:
            layer.save(art / f"{name}.png")
        args = ("build", BYTE_MOCHI, self.output, "--kind", "machine", "--layers", art, "--clips", art)
        self.assertIn("only one idle", self.invoke(*args, "--idle-frame", "1", success=False))
        config = self.invoke(*args)
        self.assertEqual(config["behavior"]["motion"], "none")
        self.assertEqual(set(config["clips"]), set(durations))
        self.assertEqual(config["idleLayers"]["layout"], "parts-v1")
        self.assertEqual(config["idleLayers"]["parts"][1], parts[1])
        self.assertEqual(config["idleLayers"]["sha256"], hashlib.sha256((self.output / "layers.png").read_bytes()).hexdigest())
        with Image.open(self.output / "preview.gif") as preview:
            self.assertGreater(preview.n_frames, 10)
        with Image.open(self.output / "layers.png") as strip:
            self.assertEqual(strip.size, (192, 52))
        for bad in ({"motion": "spin", "periodMs": 20}, {"motion": "static", "anchor": [-1, 1]},
                    {"motion": "unknown"}, {"motion": "sway", "degrees": 181, "periodMs": 900}):
            manifest.write_text(json.dumps([bad]))
            self.invoke("build", BYTE_MOCHI, self.work / "bad", "--layers", art, success=False)

    def test_invalid_inputs(self):
        for pair in [("0", "0"), ("6", "1"), ("-1", "0")]:
            self.invoke("build", BYTE_MOCHI, self.output, "--blink", *pair, success=False)
        for size, msg in [((96, 117), "empty"), ((97, 117), "grid")]:
            source = self.work / "invalid.png"
            Image.new("RGBA", size).save(source)
            self.assertIn(msg, self.invoke("build", source, self.output, "--smooth", success=False))
        self.assertFalse(self.output.exists())


if __name__ == "__main__":
    unittest.main()
