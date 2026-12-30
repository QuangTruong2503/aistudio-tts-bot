"""Run local TTS jobs from the Windows app and report progress as JSON lines."""

from base64 import b64decode
from contextlib import closing, redirect_stdout, suppress
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from time import monotonic, sleep
import traceback

import batch_state as state
from chapter_split import LEGACY_SPLIT


def report(event, **details):
    print(json.dumps({"event": event, **details}), file=sys.__stdout__, flush=True)


def load_renderer(voice, *, stream=False):
    if voice.get("engine") == "vieneu":
        from run_vieneu import prepare_renderer

        report("loading", model="VieNeu-TTS v3 Turbo")
        return prepare_renderer(voice, report, convert_audio, stream=stream)
    report("loading", model="ViVoice")
    from run_vivoice import prepare_renderer

    return prepare_renderer(**voice)


def preview(request):
    voice, _ = state.voice_settings(request.get("voice", {}))
    text = request.get("text", "").strip()
    if not text and request.get("source"):
        text, _ = state.read_source(Path(request["source"]))
    if not text.strip():
        raise ValueError("Hãy nhập lời nghe thử hoặc chọn một chương.")
    stream = request.get("stream") is True and voice.get("engine") == "vieneu"
    cancelled = Path(request["cancel"]).exists
    target = Path(request["target"])
    render, plan = load_renderer(voice, stream=stream)
    if not cancelled() and render(plan(text)[:2], target, lambda *_: None, cancelled=cancelled):
        if stream:
            report("streamed")
        else:
            report("preview", target=str(target), seconds=state.duration(target))


def convert_audio(source, target, options, cancelled, error_message):
    """Use FFmpeg to write a complete audio file before moving it to its destination."""
    if cancelled():
        return False
    with tempfile.NamedTemporaryFile(dir=target.parent, prefix=".f5-audio-", suffix=".tmp", delete=False) as temp:
        partial = Path(temp.name)
    try:
        command = [
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", "-y",
            "-i", str(source), "-map", "0:a:0", *options, str(partial),
        ]
        try:
            process = subprocess.Popen(
                command, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
            )
        except FileNotFoundError as error:
            raise RuntimeError("Không tìm thấy FFmpeg để xử lý tệp âm thanh.") from error
        with process:
            while True:
                try:
                    _, errors = process.communicate(timeout=0.2)
                    break
                except subprocess.TimeoutExpired:
                    if cancelled():
                        process.terminate()
                        process.communicate()
                        return False
            if cancelled():
                return False
            if process.returncode != 0 or not partial.stat().st_size:
                detail = errors.decode("utf-8", errors="replace").strip()
                raise RuntimeError(f"{error_message} {detail}".strip())
        partial.replace(target)
        return True
    finally:
        partial.unlink(missing_ok=True)


def decode_sample(request):
    target = Path(request["target"])
    cancelled = Path(request["cancel"]).exists
    if convert_audio(request["source"], target, ["-c:a", "pcm_s16le", "-f", "wav"], cancelled, "Không mở được tệp giọng mẫu."):
        report("preview", target=str(target), seconds=state.duration(target))


def clean_sample(request):
    from run_vieneu import load_model, reference_wav, validate_settings

    target = Path(request["target"])
    if target.resolve() == Path(request["source"]).resolve() or target.suffix.lower() != ".wav":
        raise ValueError("Chọn một tệp WAV khác tệp mẫu.")
    cancelled = Path(request["cancel"]).exists
    report("loading", model="VieNeu-TTS v3 Turbo")
    tts = load_model(validate_settings(request["voice"]))
    with reference_wav(request["source"]) as wav, tempfile.TemporaryDirectory(dir=target.parent) as folder:
        if cancelled():
            return
        clean = Path(folder) / "clean.wav"
        tts.denoise(wav, out_path=str(clean))
        if not state.duration(clean):
            raise ValueError("Không nhận được âm thanh sau khi lọc nhiễu.")
        if not cancelled():
            clean.replace(target)
            report("cleaned", target=str(target))


def process_batch(db, directory, identifier, request, voice, voice_key, overwrite, output_format):
    cancelled = Path(request["cancel"]).exists
    paused = Path(request["pause"]).exists if request.get("pause") else lambda: False
    rows = db.execute("SELECT * FROM jobs WHERE batch = ? ORDER BY position", (identifier,)).fetchall()
    counts = {status: sum(row["status"] == status for row in rows) for status in ("saved", "skipped", "error")}
    report("started", total=len(rows), output_format=output_format, **counts)

    def pause_if_requested():
        if paused() and not cancelled():
            report("paused", paused=True)
            while paused() and not cancelled():
                sleep(0.15)
            report("paused", paused=False)

    pending = [row for row in rows if row["status"] == "pending"]
    weights = {}
    for job in pending:
        try:
            weights[job["position"]] = Path(job["source"]).stat().st_size
        except OSError:
            weights[job["position"]] = 0
        if not overwrite and state.output_for(directory, job["source"], output_format).is_file():
            weights[job["position"]] = 0
    work_left = sum(weights.values())
    time_rendered = 0.0
    work_done = 0.0
    render = None
    plan = None

    for job in pending:
        pause_if_requested()
        if cancelled():
            break
        source = Path(job["source"])
        output = state.output_for(directory, source, output_format)
        wav_stage = state.stage_for(directory, job)
        stage = state.stage_for(directory, job, output_format)
        stages = {wav_stage, stage}
        for path in stages:
            path.unlink(missing_ok=True)
        already_exists = output.is_file()
        details = {"index": job["position"], "source": str(source), "target": str(output)}
        weight = weights[job["position"]]
        work_left -= weight
        if already_exists and not overwrite:
            state.record_result(db, job, "skipped")
            report("result", **details, status="skipped")
            continue
        try:
            text, source_key = state.read_source(source)
            if output.exists() and not already_exists:
                raise ValueError("Đường dẫn tệp đầu ra trùng tên với một thư mục.")
        except (OSError, ValueError) as error:
            state.record_result(db, job, "error", str(error))
            report("result", **details, status="error", message=str(error))
            continue

        if render is None:
            render, plan = load_renderer(voice)
            if state.voice_settings(voice)[1] != voice_key:
                raise ValueError("Giọng mẫu hoặc mô hình đã thay đổi khi đang nạp. Hãy bắt đầu một lượt mới.")
        pause_if_requested()
        if cancelled():
            break
        stage.parent.mkdir(exist_ok=True)
        tick = monotonic()

        def progress(chunk, total, seconds):
            nonlocal time_rendered, tick
            time_rendered += monotonic() - tick
            partial_weight = weight * chunk / total
            finished = work_done + partial_weight
            eta = round(time_rendered * (work_left + weight - partial_weight) / finished) if finished else None
            report("progress", **details, chunk=chunk, total=total, seconds=round(seconds, 1), eta=eta)
            pause_if_requested()
            tick = monotonic()

        try:
            try:
                jobs = plan(text)
                report("progress", **details, chunk=0, total=len(jobs), seconds=0)
                saved = render(jobs, wav_stage, progress, cancelled=cancelled)
                seconds = None
                if saved and output_format == "m4a" and not cancelled():
                    pause_if_requested()
                    if not cancelled():
                        seconds = state.duration(wav_stage)
                        if not seconds:
                            raise ValueError("Tệp âm thanh trung gian không có thời lượng hợp lệ.")
                        report("encoding", **details)
                        saved = convert_audio(
                            wav_stage, stage,
                            ["-c:a", "aac", "-profile:a", "aac_low", "-b:a", "48k", "-movflags", "+faststart", "-f", "ipod"],
                            cancelled, "Không nén được tệp M4A.",
                        )
            except Exception as error:
                traceback.print_exc()
                state.record_result(db, job, "error", str(error))
                report("result", **details, status="error", message=str(error))
                continue

            if not saved or cancelled():
                report("result", **details, status="stopped")
                break
            try:
                metadata = state.publish(
                    db, directory, job, stage, voice, voice_key, source_key, overwrite,
                    output_format=output_format, seconds=seconds,
                )
            except OSError as error:
                if not stage.exists():
                    raise
                if not overwrite and output.is_file():
                    state.record_result(db, job, "skipped")
                    report("result", **details, status="skipped")
                else:
                    state.record_result(db, job, "error", str(error))
                    report("result", **details, status="error", message=str(error))
            else:
                work_done += weight
                report("result", **details, status="saved", replaced=already_exists, seconds=metadata["seconds"])
        finally:
            for path in stages:
                path.unlink(missing_ok=True)
    report("done", stopped=cancelled(), resume=state.resumable(db))


def run(request):
    mode = request.get("mode", "start")
    if mode == "inspect":
        report("snapshot", **state.inspect(request))
        return
    if mode == "preview":
        preview(request)
        return
    if mode == "decode-sample":
        decode_sample(request)
        return
    if mode == "clean":
        clean_sample(request)
        return

    directory = Path(request["output"])
    directory.mkdir(parents=True, exist_ok=True)
    with state.batch_lock(directory), closing(state.connect(directory, write=True)) as db:
        state.recover_publications(db, directory)
        if (work := directory / ".f5-work").is_dir():
            for partial in work.glob(".f5-*.tmp"):
                # An encoder may still be releasing its temporary file after a crash.
                with suppress(PermissionError):
                    partial.unlink(missing_ok=True)
        if mode == "resume":
            identifier = request["batch"]
            saved = db.execute("SELECT * FROM batches WHERE id = ?", (identifier,)).fetchone()
            if not saved:
                raise ValueError("Không tìm thấy lượt chạy đã lưu.")
            saved_voice = json.loads(saved["voice"])
            if "engine" not in saved_voice:
                saved_voice.setdefault("splitting", LEGACY_SPLIT)
            voice, key = state.voice_settings(saved_voice)
            if key != saved["voice_key"]:
                raise ValueError("Tệp giọng mẫu hoặc mô hình đã đổi. Hãy khôi phục bản cũ để tiếp tục, hoặc tạo lượt mới.")
            overwrite = bool(saved["overwrite"])
            output_format = state.validate_output_format(saved["output_format"])
        else:
            voice, key = state.voice_settings(request.get("voice", {}))
            overwrite = request.get("overwrite") is True
            output_format = state.validate_output_format(request.get("output_format", "wav"))
        state.require_encoder(output_format)
        if mode != "resume":
            identifier = state.create_batch(db, list(dict.fromkeys(request["files"])), voice, key, overwrite, output_format)
        process_batch(db, directory, identifier, request, voice, key, overwrite, output_format)


def main():
    try:
        request = json.loads(b64decode(sys.stdin.buffer.readline().decode("utf-8-sig")))
        with redirect_stdout(sys.stderr):
            run(request)
    except Exception as error:
        traceback.print_exc()
        report("fatal", message=str(error))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
