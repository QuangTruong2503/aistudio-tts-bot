"""Local catalog and durable batch state for the Windows TTS app."""

from contextlib import contextmanager
from hashlib import file_digest, sha256
import json
import os
from pathlib import Path
import shutil
import sqlite3
import tempfile
from time import time_ns
import unicodedata
import uuid
import wave

from chapter_split import BALANCED_SPLIT, LEGACY_SPLIT


ROOT = Path(__file__).resolve().parent
DEFAULT_VOICE = {
    "reference_path": str(ROOT / "F5-TTS-Vietnamese" / "ref.wav"),
    "reference_text": "cả hai bên hãy cố gắng hiểu cho nhau",
    "speed": 1.0,
    "paragraph_pause": 0.24,
    "chunk_pause": 0.10,
    "splitting": BALANCED_SPLIT,
}
DATABASE = ".f5-vivoice.sqlite3"
SCHEMA = """
CREATE TABLE IF NOT EXISTS batches (
    id TEXT PRIMARY KEY, voice TEXT NOT NULL, voice_key TEXT NOT NULL,
    overwrite INTEGER NOT NULL, output_format TEXT NOT NULL DEFAULT 'wav'
);
CREATE TABLE IF NOT EXISTS jobs (
    batch TEXT NOT NULL, position INTEGER NOT NULL, source TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending', detail TEXT NOT NULL DEFAULT '',
    candidate TEXT, changed INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (batch, position)
);
CREATE TABLE IF NOT EXISTS outputs (name TEXT PRIMARY KEY, metadata TEXT NOT NULL);
"""


def encode(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def stamp(path):
    try:
        info = path.stat()
    except FileNotFoundError:
        return None
    return [info.st_size, info.st_mtime_ns, info.st_ino]


def audio_digest(reference):
    if not reference.is_file() or not reference.stat().st_size:
        raise ValueError("Hãy chọn tệp giọng mẫu có nội dung.")
    with reference.open("rb") as audio:
        return file_digest(audio, "sha256").hexdigest()


def voice_settings(settings):
    if settings.get("engine") == "vieneu":
        from run_vieneu import MODEL, SDK_VERSION, validate_settings

        voice = validate_settings(settings)
        signature = dict(voice, model=MODEL, sdk=SDK_VERSION)
        if voice["mode"] == "clone":
            signature["audio"] = audio_digest(Path(signature.pop("reference_path")))
        return voice, sha256(encode(signature).encode("utf-8")).hexdigest()
    if "engine" in settings:
        raise ValueError("Không nhận ra mô hình giọng đọc.")
    voice = DEFAULT_VOICE | settings
    if voice["splitting"] not in (LEGACY_SPLIT, BALANCED_SPLIT):
        raise ValueError("Không nhận ra cách chia đoạn của lượt chạy này.")
    reference = Path(voice["reference_path"])
    digest = audio_digest(reference)
    voice["reference_text"] = unicodedata.normalize("NFC", " ".join(voice["reference_text"].split())).lower()
    if not voice["reference_text"]:
        raise ValueError("Hãy nhập lời nói trong tệp giọng mẫu.")
    for field, low, high in (("speed", 0.3, 2), ("paragraph_pause", 0, 10), ("chunk_pause", 0, 10)):
        voice[field] = float(voice[field])
        if not low <= voice[field] <= high:
            raise ValueError("Tốc độ phải từ 0,30 đến 2,00. Khoảng nghỉ phải từ 0 đến 10 giây.")

    signature = {key: value for key, value in voice.items() if key != "reference_path"}
    if voice["splitting"] == LEGACY_SPLIT:
        del signature["splitting"]
    signature["audio"] = digest
    # A locally replaced model or vocabulary also makes earlier outputs stale.
    model = ROOT / "F5-TTS-Vietnamese-ViVoice"
    signature["engine"] = [stamp(model / name) for name in ("model_last.pt", "vocab.txt")]
    return voice, sha256(encode(signature).encode("utf-8")).hexdigest()


def read_source(path):
    data = path.read_bytes()
    try:
        text = data.decode("utf-8-sig")
    except UnicodeError as error:
        raise ValueError("Hãy lưu tệp văn bản dưới dạng UTF-8.") from error
    if not text.strip():
        raise ValueError("Tệp không có nội dung để đọc.")
    return text, sha256(data).hexdigest()


def validate_output_format(output_format):
    if output_format not in ("wav", "m4a"):
        raise ValueError("Định dạng đầu ra phải là WAV hoặc M4A.")
    return output_format


def require_encoder(output_format):
    if output_format == "m4a" and not shutil.which("ffmpeg"):
        raise FileNotFoundError("Không tìm thấy FFmpeg để nén M4A (AAC 48 kbps).")


def output_for(directory, source, output_format="wav"):
    return directory / Path(source).with_suffix(f".{output_format}").name


def duration(path):
    try:
        with wave.open(str(path), "rb") as wav:
            return round(wav.getnframes() / wav.getframerate(), 2)
    except (wave.Error, EOFError, OSError):
        return None


def check_output(directory):
    parent = directory
    while not parent.exists() and parent != parent.parent:
        parent = parent.parent
    if not parent.is_dir():
        raise OSError(f"Đường dẫn lưu âm thanh không phải thư mục: {parent}")
    with tempfile.TemporaryFile(dir=parent):
        pass


def table_columns(db, table):
    return {column["name"] for column in db.execute(f"PRAGMA table_info({table})")}


def connect(directory, *, write=False):
    path = directory / DATABASE
    if not write and not path.is_file():
        return None
    connection = sqlite3.connect(path if write else path.resolve().as_uri() + "?mode=ro", uri=not write, timeout=3)
    connection.row_factory = sqlite3.Row
    if write:
        connection.executescript(SCHEMA)
        if "changed" not in table_columns(connection, "jobs"):
            connection.execute("ALTER TABLE jobs ADD COLUMN changed INTEGER NOT NULL DEFAULT 0")
        if "output_format" not in table_columns(connection, "batches"):
            connection.execute("ALTER TABLE batches ADD COLUMN output_format TEXT NOT NULL DEFAULT 'wav'")
    return connection


@contextmanager
def batch_lock(directory):
    """A process-owned lock is released by Windows even when the worker dies."""
    import msvcrt

    with (directory / ".f5-vivoice.lock").open("a+b") as lock:
        lock.seek(0)
        try:
            msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
        except OSError as error:
            raise RuntimeError("Thư mục này đang được một lượt F5-TTS khác xử lý.") from error
        yield


def create_batch(db, sources, voice, key, overwrite, output_format="wav"):
    identifier = uuid.uuid4().hex
    with db:
        db.execute(
            "INSERT INTO batches (id, voice, voice_key, overwrite, output_format) VALUES (?, ?, ?, ?, ?)",
            (identifier, encode(voice), key, overwrite, validate_output_format(output_format)),
        )
        db.executemany(
            "INSERT INTO jobs (batch, position, source) VALUES (?, ?, ?)",
            [(identifier, position, source) for position, source in enumerate(sources)],
        )
    return identifier


def resumable(db):
    if db is None:
        return None
    row = db.execute("""
        SELECT b.*, COUNT(*) AS pending
        FROM batches AS b JOIN jobs AS j ON j.batch = b.id
        WHERE j.status = 'pending' GROUP BY b.id ORDER BY b.rowid DESC LIMIT 1
        """).fetchone()
    if row is None:
        return None
    return {
        "id": row["id"], "pending": row["pending"], "voice": json.loads(row["voice"]),
        "output_format": row["output_format"] if "output_format" in row.keys() else "wav",
    }


def record_result(db, job, status, detail="", metadata=None):
    with db:
        if metadata is not None:
            output_format = metadata.get("output_format", "wav")
            name = Path(job["source"]).with_suffix(f".{output_format}").name.casefold()
            db.execute(
                "INSERT OR REPLACE INTO outputs VALUES (?, ?)",
                (name, encode(metadata)),
            )
        db.execute(
            "UPDATE jobs SET status = ?, detail = ?, candidate = NULL, changed = ? WHERE batch = ? AND position = ?",
            (status, detail, time_ns(), job["batch"], job["position"]),
        )


def stage_for(directory, job, output_format="wav"):
    return directory / ".f5-work" / f'{job["batch"]}-{job["position"]}.{output_format}'


def recover_publications(db, directory):
    for job in db.execute("SELECT * FROM jobs WHERE candidate IS NOT NULL").fetchall():
        metadata = json.loads(job["candidate"])
        output_format = metadata.get("output_format", "wav")
        target = output_for(directory, job["source"], output_format)
        # Rename keeps the file identity. An older file cannot complete a pending job.
        if stamp(target) == metadata["stamp"]:
            record_result(db, job, "saved", metadata=metadata)
        else:
            stage_for(directory, job, output_format).unlink(missing_ok=True)
            record_result(db, job, "pending")
        if output_format == "m4a":
            stage_for(directory, job).unlink(missing_ok=True)


def publish(db, directory, job, stage, voice, voice_key, source_key, overwrite, *, output_format="wav", seconds=None):
    target = output_for(directory, job["source"], output_format)
    with stage.open("r+b") as audio:
        os.fsync(audio.fileno())
    metadata = {
        "stamp": stamp(stage), "voice_key": voice_key, "source_key": source_key,
        "voice": {k: v for k, v in voice.items() if k not in ("reference_text", "pronunciation")},
        "output_format": output_format,
        "seconds": duration(stage) if seconds is None else seconds,
    }
    with db:
        db.execute(
            "UPDATE jobs SET candidate = ? WHERE batch = ? AND position = ?",
            (encode(metadata), job["batch"], job["position"]),
        )
    if overwrite:
        os.replace(stage, target)
    else:
        # Windows rename refuses to clobber an existing destination.
        os.rename(stage, target)
    record_result(db, job, "saved", metadata=metadata)
    return metadata


def inspect(request):
    directory = Path(request["output"])
    output_format = validate_output_format(request.get("output_format", "wav"))
    settings_error = ""
    key = None
    try:
        check_output(directory)
        _, key = voice_settings(request.get("voice", {}))
        require_encoder(output_format)
    except (OSError, ValueError) as error:
        settings_error = str(error)

    db = None
    try:
        db = connect(directory)
        catalog = {row[0]: json.loads(row[1]) for row in db.execute("SELECT * FROM outputs")} if db else {}
        errors = {}
        if db:
            order = "j.changed, j.rowid" if "changed" in table_columns(db, "jobs") else "j.rowid"
            saved_format = "b.output_format" if "output_format" in table_columns(db, "batches") else "'wav'"
            for row in db.execute(f"""
                SELECT j.source, j.status, j.detail FROM jobs AS j JOIN batches AS b ON j.batch = b.id
                WHERE j.status <> 'pending' AND {saved_format} = ? ORDER BY {order}
                """, (output_format,)):
                errors[row["source"]] = row["detail"] if row["status"] == "error" else ""
        # A published candidate is already trustworthy if the process was killed before commit.
        if db:
            for row in db.execute("SELECT source, candidate FROM jobs WHERE candidate IS NOT NULL"):
                candidate = json.loads(row["candidate"])
                if candidate.get("output_format", "wav") != output_format:
                    continue
                target = output_for(directory, row["source"], output_format)
                if stamp(target) == candidate["stamp"]:
                    catalog[target.name.casefold()] = candidate
                    errors.pop(row["source"], None)
        plan = []
        for source in request["files"]:
            target = output_for(directory, source, output_format)
            issue = ""
            source_key = None
            try:
                _, source_key = read_source(Path(source))
                if target.exists() and not target.is_file():
                    issue = "Đường dẫn tệp đầu ra trùng tên với một thư mục."
            except (OSError, ValueError) as error:
                issue = str(error)
            exists = target.is_file()
            metadata = catalog.get(target.name.casefold()) if exists else None
            if metadata and metadata["stamp"] != stamp(target):
                metadata = None
            state = "missing"
            if exists and not metadata:
                state = "unknown"
            elif metadata:
                state = "current" if key and key == metadata["voice_key"] and source_key == metadata["source_key"] else "old" if key else "known"
            plan.append({
                "source": source, "target": str(target), "asset": state, "issue": issue,
                "error": errors.get(source, ""), "voice": metadata["voice"] if metadata else None,
                "seconds": metadata["seconds"] if metadata else duration(target) if exists else None,
            })
        return {"items": plan, "error": settings_error, "resume": resumable(db)}
    except sqlite3.Error as error:
        return {"items": [], "error": f"Không đọc được nhật ký thư mục: {error}", "resume": None}
    finally:
        if db:
            db.close()
