"""VieNeu-TTS v3 Turbo adapter. Keep inspection independent of the ML runtime."""

from contextlib import contextmanager
from itertools import groupby
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unicodedata

from chapter_split import split_balanced

MODEL = "pnnbao-ump/VieNeu-TTS-v3-Turbo"
SDK_VERSION = "3.8.7"
RATE = 48_000
CLONE = "__reference__"
SAMPLING = ("temperature", "top_k", "top_p", "repetition_penalty")
RANGES = {
    "speed": (1.0, 0.3, 2),
    "paragraph_pause": (0.24, 0, 10),
    "chunk_pause": (0.1, 0, 10),
    "temperature": (0.8, 0.1, 2),
    "top_k": (25, 1, 512),
    "top_p": (0.95, 0.01, 1),
    "repetition_penalty": (1.2, 1, 3),
    "batch_size": (4, 1, 32),
}


def phoneme_dict(text):
    result = {}
    for line in text.splitlines():
        if line.strip():
            key, _, ipa = line.partition("=")
            if not key.strip() or not ipa.strip():
                raise ValueError("Mỗi dòng trong từ điển phát âm cần có dạng từ = IPA.")
            result[key.strip()] = ipa.strip()
    return result


def validate_settings(raw):
    mode = raw.get("mode", "preset")
    backend = raw.get("backend", "auto")
    if mode not in ("preset", "clone") or backend not in ("auto", "cpu", "int8", "cuda"):
        raise ValueError("Chế độ giọng hoặc thiết bị VieNeu không hợp lệ.")
    voice = dict(engine="vieneu", mode=mode, backend=backend, dialogue=raw.get("dialogue") is True)
    if mode == "clone":
        voice.update(reference_path=raw.get("reference_path", ""), denoise=raw.get("denoise", True) is True)
    else:
        voice["preset"] = raw.get("preset", "Hải Đăng").strip()
        if not voice["preset"]:
            raise ValueError("Hãy chọn một giọng VieNeu.")
    voice["pronunciation"] = raw.get("pronunciation", "").strip()
    phoneme_dict(voice["pronunciation"])
    for field, (default, low, high) in RANGES.items():
        value = float(raw.get(field, default))
        if not low <= value <= high or (isinstance(default, int) and not value.is_integer()):
            raise ValueError(f"VieNeu · {field} phải từ {low} đến {high}.")
        voice[field] = type(default)(value)
    return voice


def plan_story(text, default, speakers):
    """Only a known preset followed by ':' overrides the narrator in dialogue mode."""
    jobs = []
    for line in unicodedata.normalize("NFC", text).splitlines():
        line = " ".join(line.split())
        name, sep, words = line.partition(":")
        speaker = speakers.get(name.strip().casefold()) if sep else None
        if speaker:
            line = words.strip()
        if not line:
            continue
        # Protect multi-word emotion tags at cuts. The SDK does its own finer
        # punctuation-aware normalization and En/Vi phonemization at inference.
        protected = re.sub(r"\[[^\]]+\]", lambda m: m[0].replace(" ", "\u2060"), line)
        chunks = split_balanced(protected, 320)
        for i, chunk in enumerate(chunks):
            jobs.append((speaker or default, chunk.replace("\u2060", " "), i == len(chunks) - 1))
    if not jobs:
        raise ValueError("Không có lời đọc sau tên người nói.")
    return jobs


def use_bundled_models(root):
    """Select only the package's cache, before importing transformers or Hub."""
    cache = root / "vieneu-models"
    if not cache.exists() and not (root / "vieneu-cpu").exists():
        return
    if not (cache / "manifest.json").is_file():
        raise RuntimeError("Thiếu dữ liệu VieNeu offline. Hãy giải nén toàn bộ ZIP vào thư mục ngắn, ví dụ C:\\TTS.")
    hub = str(cache / "hub")
    os.environ.update(
        HF_HOME=str(cache), HF_HUB_CACHE=hub, HUGGINGFACE_HUB_CACHE=hub,
        TRANSFORMERS_CACHE=hub, HF_MODULES_CACHE=str(cache / "modules"),
        HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1",
    )


def load_model(voice):
    use_bundled_models(Path(__file__).resolve().parent)
    from vieneu import Vieneu

    backend = voice["backend"]
    options = {}
    if backend in ("cpu", "int8"):
        options.update(backend="onnx", device="cpu", precision="int8" if backend == "int8" else "fp32")
    if backend == "cuda":
        try:
            import torch
            if not torch.cuda.is_available():
                raise ImportError
        except (ImportError, OSError) as exc:
            raise RuntimeError("Không có CUDA. Chọn CPU hoặc chạy setup-vieneu.ps1 -Cuda.") from exc
        options.update(backend="pytorch", device="cuda")
    try:
        return Vieneu(mode="v3turbo", backbone_repo=MODEL, max_batch_size=voice["batch_size"],
                      max_streams=1, **options)
    except OSError as exc:
        if os.environ.get("HF_HUB_OFFLINE") != "1":
            raise
        raise RuntimeError(f"Không nạp được VieNeu offline. Kiểm tra thư mục mô hình và đường dẫn giải nén. {exc}") from exc


@contextmanager
def reference_wav(path):
    """Decode all formats offered by the Windows file picker, including M4A."""
    import soundfile as sf
    import numpy as np

    with tempfile.TemporaryDirectory() as folder:
        wav = Path(folder) / "reference.wav"
        if shutil.which("ffmpeg"):
            result = subprocess.run(
                ["ffmpeg", "-v", "error", "-nostdin", "-i", path, "-map", "0:a:0",
                 "-ac", "1", "-c:a", "pcm_s16le", str(wav)], capture_output=True,
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
            )
            if result.returncode:
                raise ValueError("Không mở được tệp mẫu. " + result.stderr.decode("utf-8", "replace"))
            samples, _ = sf.read(wav, dtype="float32")
        else:
            try:
                data, rate = sf.read(path, dtype="float32", always_2d=True)
            except sf.LibsndfileError as exc:
                raise ValueError("Hãy chọn tệp mẫu WAV hoặc cài FFmpeg để đọc định dạng này.") from exc
            samples = data.mean(axis=1)
            sf.write(wav, samples, rate)
        if not samples.size or np.max(np.abs(samples)) < 1e-4:
            raise ValueError("Tệp giọng mẫu không có tín hiệu âm thanh đủ rõ.")
        yield str(wav)


def tempo_filter(speed):
    # FFmpeg atempo accepts factors >= 0.5. Chain stages for slower speech.
    return f"atempo=0.5,atempo={speed * 2}" if speed < 0.5 else f"atempo={speed}"


def play_stream(tts, jobs, options, voice, cancelled):
    import numpy as np

    command = ["ffplay", "-nodisp", "-autoexit", "-loglevel", "error", "-f", "f32le",
               "-ar", str(RATE), "-ch_layout", "mono", "-af", tempo_filter(voice["speed"]), "-i", "pipe:0"]
    try:
        player = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                                  creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    except FileNotFoundError as exc:
        raise RuntimeError("Chưa có ffplay. Hãy dùng Tạo và nghe thử hoặc cài FFmpeg đầy đủ.") from exc
    with player:
        try:
            for idx, (speaker, text, end) in enumerate(jobs):
                if cancelled():
                    return False
                heard = False
                for block in tts.infer_stream(text, voice=speaker, **options):
                    if cancelled():
                        return False
                    if not np.isfinite(block).all():
                        raise RuntimeError("VieNeu trả về âm thanh không hợp lệ.")
                    heard |= bool(np.any(block))
                    player.stdin.write(np.asarray(block, dtype="<f4").tobytes())
                if not heard:
                    raise RuntimeError("VieNeu không trả về âm thanh.")
                if idx + 1 < len(jobs):
                    pause = voice["paragraph_pause" if end else "chunk_pause"]
                    frames = round(pause * RATE * voice["speed"])
                    while frames > 0:
                        if cancelled():
                            return False
                        count = min(frames, RATE // 10)
                        player.stdin.write(bytes(4 * count))
                        frames -= count
            player.stdin.close()
            while not cancelled():
                try:
                    if player.wait(timeout=0.1):
                        raise RuntimeError("FFplay không phát được âm thanh.")
                    return True
                except subprocess.TimeoutExpired:
                    pass
            return False
        except BrokenPipeError as exc:
            raise RuntimeError("FFplay đã dừng. Kiểm tra thiết bị âm thanh hoặc dùng Tạo và nghe thử.") from exc
        finally:
            if player.poll() is None:
                player.terminate()


def prepare_renderer(voice, report, convert_audio, *, stream=False):
    import numpy as np
    import soundfile as sf

    if voice["speed"] != 1 and not stream and not shutil.which("ffmpeg"):
        raise ValueError("Hãy đặt tốc độ VieNeu về 1× hoặc cài FFmpeg để chỉnh tốc độ.")
    tts = load_model(voice)
    report("ready", device="GPU CUDA" if tts.backend == "pytorch" else "CPU ONNX")
    if voice["mode"] == "clone":
        if voice["denoise"] and getattr(tts.engine, "denoiser", None) is None:
            raise RuntimeError("Chưa nạp được bộ lọc nhiễu. Kiểm tra kết nối hoặc bỏ chọn lọc nhiễu.")
        with reference_wav(voice["reference_path"]) as wav:
            default = tts.add_voice(CLONE, wav, denoise=voice["denoise"])
    else:
        default = tts.resolve_voice_name(voice["preset"])
        if not default:
            raise ValueError(f'Không tìm thấy giọng VieNeu “{voice["preset"]}”. Hãy chọn lại giọng.')
    speakers = {name.casefold(): name for _, name in tts.list_preset_voices()} if voice["dialogue"] else {}
    options = {key: voice[key] for key in SAMPLING}
    options["phoneme_dict"] = phoneme_dict(voice["pronunciation"]) or None
    size = voice["batch_size"] if tts.backend == "pytorch" else 1

    def plan(text):
        return plan_story(text, default, speakers)

    def render(jobs, destination, on_progress, *, cancelled):
        if stream:
            return play_stream(tts, jobs, options, voice, cancelled)
        with tempfile.NamedTemporaryFile(dir=destination.parent, prefix=".f5-", suffix=".tmp", delete=False) as f:
            partial = Path(f.name)
        try:
            index = 0
            speed = voice["speed"]
            with sf.SoundFile(partial, "w", RATE, 1, format="WAV", subtype="PCM_16") as output:
                for speaker, group in groupby(jobs, key=lambda job: job[0]):
                    lines = list(group)
                    for start in range(0, len(lines), size):
                        if cancelled():
                            return False
                        batch = lines[start:start + size]
                        waves = tts.infer_batch([job[1] for job in batch], voice=speaker, **options)
                        for (_, _, end), wave in zip(batch, waves, strict=True):
                            if cancelled():
                                return False
                            if not len(wave) or not np.isfinite(wave).all() or np.max(np.abs(wave)) < 1e-4:
                                raise ValueError(f"VieNeu không tạo được âm thanh ở phần {index + 1}.")
                            output.write(wave)
                            index += 1
                            if index < len(jobs):
                                pause = voice["paragraph_pause" if end else "chunk_pause"]
                                output.write(np.zeros(round(pause * RATE * speed), dtype=np.float32))
                            on_progress(index, len(jobs), output.tell() / RATE / speed)
            if cancelled():
                return False
            if speed != 1:
                return convert_audio(partial, destination, ["-af", tempo_filter(speed), "-f", "wav"],
                                     cancelled, "Không chỉnh được tốc độ VieNeu.")
            partial.replace(destination)
            return True
        finally:
            partial.unlink(missing_ok=True)

    return render, plan
