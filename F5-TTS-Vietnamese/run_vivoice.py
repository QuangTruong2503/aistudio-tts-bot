import argparse
from functools import partial
from importlib.resources import files
from pathlib import Path
import sys
import tempfile
import unicodedata

import numpy as np
from omegaconf import OmegaConf
import soundfile as sf
import torch
import torchaudio

from chapter_split import BALANCED_SPLIT, LEGACY_MAX_BYTES, LEGACY_SPLIT, reference_chunk_budget, story_chunks

# Prefer the source in this workspace even if the editable install points elsewhere.
ROOT = Path(__file__).resolve().parent
LOCAL_SOURCE = ROOT / "F5-TTS-Vietnamese" / "src"
if LOCAL_SOURCE.is_dir():
    sys.path.insert(0, str(LOCAL_SOURCE))

from f5_tts.infer import utils_infer
from f5_tts.model import CFM, DiT
from f5_tts.model.utils import get_tokenizer


MODEL_DIR = ROOT / "F5-TTS-Vietnamese-ViVoice"
REF_AUDIO = ROOT / "F5-TTS-Vietnamese" / "ref.wav"
REF_TEXT = "cả hai bên hãy cố gắng hiểu cho nhau"
SAMPLE_RATE = 24_000


def load_vivoice(device):
    config = OmegaConf.load(str(files("f5_tts").joinpath("configs/F5TTS_Base.yaml"))).model
    vocab, vocab_size = get_tokenizer(str(MODEL_DIR / "vocab.txt"), "custom")
    model = CFM(
        transformer=DiT(**config.arch, text_num_embeds=vocab_size, mel_dim=config.mel_spec.n_mel_channels),
        mel_spec_kwargs=dict(config.mel_spec),
        odeint_kwargs={"method": "euler"},
        vocab_char_map=vocab,
    ).to(device=device, dtype=torch.float16 if device == "cuda" else torch.float32)

    # Keep the training checkpoint on disk and copy only the EMA inference weights.
    checkpoint = torch.load(str(MODEL_DIR / "model_last.pt"), map_location="cpu", weights_only=True, mmap=True)
    state = {
        name.removeprefix("ema_model."): value
        for name, value in checkpoint["ema_model_state_dict"].items()
        if name.startswith("ema_model.")
    }
    state.pop("mel_spec.mel_stft.mel_scale.fb", None)
    state.pop("mel_spec.mel_stft.spectrogram.window", None)
    model.load_state_dict(state)
    return model.eval()


def read_story(story_path):
    return story_chunks(story_path.read_text(encoding="utf-8-sig"))


def prepare_renderer(
    *,
    reference_path=REF_AUDIO,
    reference_text=REF_TEXT,
    speed=1.0,
    paragraph_pause=0.24,
    chunk_pause=0.10,
    splitting=LEGACY_SPLIT,
):
    reference_path = Path(reference_path)
    if not reference_path.is_file():
        raise FileNotFoundError(f"Không tìm thấy tệp giọng mẫu: {reference_path}")
    reference_text = unicodedata.normalize("NFC", " ".join(reference_text.split())).lower()
    if not reference_text:
        raise ValueError("Hãy nhập đúng lời nói trong tệp giọng mẫu.")
    if not 0.3 <= speed <= 2.0:
        raise ValueError("Tốc độ đọc phải từ 0,30× đến 2,00×.")
    if not (0 <= paragraph_pause <= 10 and 0 <= chunk_pause <= 10):
        raise ValueError("Khoảng nghỉ phải từ 0 đến 10 giây.")

    paragraph_pause_frames = round(paragraph_pause * SAMPLE_RATE)
    chunk_pause_frames = round(chunk_pause * SAMPLE_RATE)
    torch.set_num_threads(4)
    device = "cuda" if torch.cuda.is_available() else "cpu"
    ref_path, ref_text = utils_infer.preprocess_ref_audio_text(str(reference_path), reference_text)
    try:
        ref_audio = torchaudio.load(ref_path)
    finally:
        Path(ref_path).unlink()

    reference_waveform, reference_rate = ref_audio
    if (
        not reference_waveform.numel()
        or not torch.isfinite(reference_waveform).all()
        or reference_waveform.abs().max() < 1e-4
    ):
        raise ValueError("Tệp giọng mẫu không có tín hiệu âm thanh đủ rõ.")

    max_bytes = LEGACY_MAX_BYTES
    if splitting == BALANCED_SPLIT:
        # Match the reference duration and the extra trailing space used by F5-TTS.
        samples = (reference_waveform.shape[-1] * SAMPLE_RATE + reference_rate - 1) // reference_rate
        frames = samples // utils_infer.hop_length
        if frames < 1:
            raise ValueError("Tệp giọng mẫu quá ngắn để phân chia văn bản.")
        reference_seconds = frames * utils_infer.hop_length / SAMPLE_RATE
        reference_bytes = len(ref_text.encode("utf-8")) + ref_text[-1].isascii()
        max_bytes = reference_chunk_budget(reference_seconds, reference_bytes, speed)
    plan = partial(story_chunks, max_bytes=max_bytes, splitting=splitting)

    print(f"Loading ViVoice on {device}.", flush=True)
    model = load_vivoice(device)
    vocoder = utils_infer.load_vocoder(device=device)

    def render(jobs, destination, on_progress, *, cancelled=lambda: False, overwrite=True):
        torch.manual_seed(392)
        frames_written = 0
        with tempfile.NamedTemporaryFile(dir=destination.parent, prefix=".f5-", suffix=".tmp", delete=False) as temp:
            partial = Path(temp.name)
        try:
            with sf.SoundFile(partial, "w", SAMPLE_RATE, 1, subtype="PCM_16", format="WAV") as output:
                for index, (text, paragraph_end) in enumerate(jobs, start=1):
                    if cancelled():
                        return False
                    chunks = utils_infer.infer_batch_process(
                        ref_audio,
                        ref_text,
                        [text],
                        model,
                        vocoder,
                        progress=None,
                        speed=speed,
                        device=device,
                        streaming=True,
                        chunk_size=SAMPLE_RATE * 45,
                    )
                    samples = [wave for wave, _ in chunks]
                    if not samples:
                        raise RuntimeError(f"ViVoice produced no audio for chunk {index}.")
                    wave = np.concatenate(samples)
                    if not len(wave) or not np.isfinite(wave).all() or np.max(np.abs(wave)) < 1e-4:
                        raise RuntimeError(f"ViVoice produced invalid audio for chunk {index}.")
                    fade = min(240, len(wave) // 2)
                    if fade:
                        wave[:fade] *= np.linspace(0, 1, fade, dtype=wave.dtype)
                        wave[-fade:] *= np.linspace(1, 0, fade, dtype=wave.dtype)
                    output.write(wave)
                    frames_written += len(wave)
                    if index < len(jobs):
                        pause = paragraph_pause_frames if paragraph_end else chunk_pause_frames
                        if pause:
                            output.write(np.zeros(pause, dtype=np.float32))
                            frames_written += pause
                    on_progress(index, len(jobs), frames_written / SAMPLE_RATE)
            if cancelled():
                return False
            if overwrite:
                partial.replace(destination)
            else:
                # On Windows, rename fails atomically if another job created the destination.
                partial.rename(destination)
            return True
        finally:
            partial.unlink(missing_ok=True)

    return render, plan


def load_renderer(**options):
    render, _ = prepare_renderer(**options)
    return render


def main():
    parser = argparse.ArgumentParser(description="Render a UTF-8 Vietnamese story with ViVoice.")
    parser.add_argument("story", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--sample-chunks", type=int)
    args = parser.parse_args()

    jobs = read_story(args.story)
    if args.sample_chunks is not None:
        jobs = jobs[:args.sample_chunks]
    if not jobs:
        parser.error("The selected story has no text to render.")

    def report(index, total, seconds):
        print(f"{index}/{total} | {seconds:.1f}s of audio", flush=True)

    render = load_renderer()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    render(jobs, args.output, report)
    print(f"Saved {args.output}", flush=True)


if __name__ == "__main__":
    main()
