"""Fast regression tests. No model downloads or GPU required."""

from hashlib import sha256
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import wave

import batch_state as state
import batch_vivoice as worker
from chapter_split import LEGACY_SPLIT
from run_vieneu import plan_story, use_bundled_models, validate_settings


class VoiceTest(unittest.TestCase):
    @patch.dict(os.environ, {"HF_HOME": "previous", "HF_HUB_OFFLINE": "0"})
    def test_offline_package(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            use_bundled_models(root)
            self.assertEqual(os.environ["HF_HOME"], "previous")
            (root / "vieneu-cpu").mkdir()
            with self.assertRaises(RuntimeError):
                use_bundled_models(root)
            cache = root / "vieneu-models"
            cache.mkdir()
            (cache / "manifest.json").write_text("{}", encoding="utf-8")
            use_bundled_models(root)
            for name in ("HF_HUB_CACHE", "TRANSFORMERS_CACHE", "HUGGINGFACE_HUB_CACHE"):
                self.assertEqual(os.environ[name], str(cache / "hub"))
            self.assertEqual(os.environ["HF_HUB_OFFLINE"], "1")
            self.assertEqual(os.environ["TRANSFORMERS_OFFLINE"], "1")

    def test_signature(self):
        voice, key = state.voice_settings({"engine": "vieneu"})
        self.assertEqual(voice["preset"], "Hải Đăng")
        self.assertNotIn("reference_path", voice)
        self.assertEqual(key, state.voice_settings(dict(voice, reference_path="missing.wav"))[1])
        for change in [dict(preset="Mai Anh"), dict(dialogue=True), dict(backend="cpu"),
                       dict(temperature=0.9), dict(pronunciation="abc = xyz")]:
            self.assertNotEqual(key, state.voice_settings(voice | change)[1])

    def test_reference_and_f5_compatibility(self):
        with tempfile.TemporaryDirectory() as folder:
            ref = Path(folder) / "ref.wav"
            ref.write_bytes(b"sample")
            params = dict(reference_path=str(ref), engine="vieneu", mode="clone")
            voice, key = state.voice_settings(params)
            self.assertNotIn("reference_text", voice)
            self.assertNotEqual(key, state.voice_settings(dict(params, denoise=False))[1])
            ref.write_bytes(b"changed")
            self.assertNotEqual(key, state.voice_settings(params)[1])
            # Reproduce the exact pre-integration signature for an old batch.
            _, old_key = state.voice_settings(dict(reference_path=str(ref), splitting=LEGACY_SPLIT))
            model = state.ROOT / "F5-TTS-Vietnamese-ViVoice"
            expected = dict(reference_text=state.DEFAULT_VOICE["reference_text"], speed=1.0,
                            paragraph_pause=0.24, chunk_pause=0.1, audio=sha256(b"changed").hexdigest(),
                            engine=[state.stamp(model / name) for name in ("model_last.pt", "vocab.txt")])
            self.assertEqual(old_key, sha256(state.encode(expected).encode()).hexdigest())
            ref.unlink()
            with self.assertRaises(ValueError):
                state.voice_settings(params)

    def test_invalid_settings(self):
        for change in [dict(backend="invalid"), dict(mode="unknown"), dict(top_k=1.2),
                       dict(batch_size=0), dict(top_p=1.2), dict(temperature=float("nan")),
                       dict(pronunciation="missing IPA"), dict(preset="")]:
            with self.assertRaises(ValueError):
                validate_settings(change)

    def test_dialogue_and_cues(self):
        story = "Chương 1: Hello! [cười]\nMAI ANH: [thở dài] Xin chào.\nĐã hết."
        jobs = plan_story(story, "A", {"mai anh": "Mai Anh"})
        self.assertEqual(jobs, [("A", "Chương 1: Hello! [cười]", True),
                                ("Mai Anh", "[thở dài] Xin chào.", True), ("A", "Đã hết.", True)])
        self.assertIn("MAI ANH:", plan_story(story, "A", {})[1][1])
        long_text = " ".join(["Good morning. [hắng giọng]"] * 50)
        parts = plan_story(long_text, "A", {})
        self.assertGreater(len(parts), 1)
        self.assertEqual(" ".join(s for _, s, _ in parts), long_text)
        self.assertTrue(all(s.count("[") == s.count("]") for _, s, _ in parts))
        self.assertEqual(sum(end for _, _, end in parts), 1)

    @patch("batch_vivoice.report")
    @patch("batch_vivoice.load_renderer")
    def test_resume_and_inspect(self, load, report):
        def render(jobs, target, progress, cancelled):
            with wave.open(str(target), "wb") as wav:
                wav.setparams((1, 2, 48000, 0, "NONE", ""))
                wav.writeframes(bytes(9600))
            return True
        load.return_value = render, lambda text: plan_story(text, "A", {})
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / "01.txt"
            source.write_text("Xin chào.", encoding="utf-8")
            cancel = Path(folder) / "cancel"
            request = dict(files=[str(source)], output=folder, cancel=str(cancel),
                           voice={"engine": "vieneu", "preset": "Mai Anh"})
            cancel.touch()
            worker.run(request)
            load.assert_not_called()
            cancel.unlink()
            batch = state.inspect(request)["resume"]["id"]
            worker.run(dict(request, mode="resume", batch=batch, voice={}))
            self.assertEqual(load.call_args.args[0]["preset"], "Mai Anh")
            snapshot = state.inspect(request)
            self.assertEqual(snapshot["items"][0]["asset"], "current")
            self.assertIsNone(snapshot["resume"])
            request["voice"]["preset"] = "Hải Đăng"
            self.assertEqual(state.inspect(request)["items"][0]["asset"], "old")


if __name__ == "__main__":
    unittest.main()
