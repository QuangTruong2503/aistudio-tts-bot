"""Build the Windows ZIP using Python 3.12 x64, uv and huggingface_hub 0.36.2."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from zipfile import ZipFile, ZIP_DEFLATED, ZIP_STORED

import requests
from huggingface_hub import hf_hub_download

ROOT = Path(__file__).resolve().parent
APP_FILES = (
    "Cai-Dat.bat", "Mo-F5-TTS.bat", "SETUP_AGENT.md", "batch_ui.ps1", "batch_ui.xaml",
    "batch_state.py", "batch_vivoice.py", "chapter_split.py", "run_vieneu.py", "run_vivoice.py",
    "setup-vieneu.ps1", "setup.ps1", "test_ui.ps1", "test_vieneu.py",
)
GRAPHS = (
    "config.json", "tokenizer.json", "vieneu_prefill.onnx", "vieneu_decode_step.onnx",
    "vieneu_acoustic_cached.onnx", "vieneu_backbone_shared.data", "vieneu_v3_heads.npz",
)
MODELS = {
    "pnnbao-ump/VieNeu-TTS-v3-Turbo": ("b5daee790bf7f94da74232259b4d8388dd2b80a7", [
        "LICENSE", "NOTICE", "config.json", "denoiser.onnx", "speaker_encoder.onnx",
        "update/config.json", "update/model.safetensors", "update/special_tokens_map.json",
        "update/tokenizer.json", "update/tokenizer_config.json",
        *(f"{group}/{name}" for group in ("onnx_update", "onnx_int8") for name in GRAPHS),
    ]),
    "OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano": ("6aa02b01e445cc585582cf0ba480bc3ea6c8dd68", [
        "__init__.py", "config.json", "configuration_moss_audio_tokenizer.py",
        "model-00001-of-00001.safetensors", "model.safetensors.index.json",
        "modeling_moss_audio_tokenizer.py",
    ]),
    "OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano-ONNX": ("ceff0d0749bfb3fa2d61149794ec6feef0d1e1ae", [
        "codec_browser_onnx_meta.json", "moss_audio_tokenizer_decode_full.onnx",
        "moss_audio_tokenizer_decode_shared.data", "moss_audio_tokenizer_decode_step.onnx",
        "moss_audio_tokenizer_encode.data", "moss_audio_tokenizer_encode.onnx",
    ]),
}
# Only the native CPU inference path is used. No PyTorch, Gradio or online client.
PACKAGES = """
vieneu==3.8.7 onnxruntime==1.32.0 numpy==2.5.5 sea-g2p==0.11.0
soxr==1.2.0 soundfile==0.14.0 kaldi-native-fbank==1.23.3 cffi==2.1.1 pycparser==3.0
tokenizers==0.22.2 huggingface-hub==0.36.2 pyyaml==6.0.4 requests==2.34.2
filelock==4.5.3 fsspec==2026.9.0 typing-extensions==4.16.0 packaging==26.4
tqdm==4.70.1 colorama==0.4.6 certifi==2026.11.20 charset-normalizer==3.5.3
idna==3.12 urllib3==2.8.0 flatbuffers==26.12.11 protobuf==7.37.0
""".split()


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def download(path, url, sha):
    if not path.exists():
        r = requests.get(url, timeout=90)
        r.raise_for_status()
        path.write_bytes(r.content)
    if digest(path) != sha:
        raise ValueError(f"Unexpected checksum: {path.name}")
    return path


def runtime(app, downloads):
    archive = download(downloads / "embedded.zip",
        "https://www.python.org/ftp/python/3.12.10/python-3.12.10-embed-amd64.zip",
        "4acbed6dd1c744b0376e3b1cf57ce906f9dc9e95e68824584c8099a63025a3c3")
    dest = app / "vieneu-cpu"
    dest.mkdir()
    with ZipFile(archive) as z:
        z.extractall(dest)
    (dest / "python312._pth").write_text("python312.zip\n.\nLib/site-packages\n..\n", encoding="ascii")
    with tempfile.TemporaryDirectory() as temp:
        subprocess.run(["uv", "pip", "install", "--python", sys.executable, "--target", temp,
                        "--only-binary", ":all:", "--no-deps", "--link-mode", "copy", *PACKAGES], check=True)
        shutil.copytree(temp, dest / "Lib/site-packages",
                        ignore=shutil.ignore_patterns("Scripts", "bin", "__pycache__", "*.pyc", ".lock",
                                                     "examples", "apps", "*.wav"))
    notices = app / "third-party"
    notices.mkdir()
    for name, url, sha in [
        ("soxr-1.2.0.tar.gz",
         "https://files.pythonhosted.org/packages/e4/a7/cd99c520343c2e080704912d1cf3c94afcbc4ff1e7c6f3360b9a0d272641/soxr-1.2.0.tar.gz",
         "e48aa895fe907029c83b0c3b3e711514d99fc70caf5cb30e85f932b797fefeef"),
        ("libsndfile-1.2.2.tar.xz",
         "https://github.com/libsndfile/libsndfile/releases/download/1.2.2/libsndfile-1.2.2.tar.xz",
         "3799ca9924d3125038880367bf1468e53a1b7e3686a934f098b7e1d286cdb80e"),
    ]:
        shutil.copyfile(download(downloads / name, url, sha), notices / name)
    (notices / "README.txt").write_text(
        "VieNeu-TTS by Pham Nguyen Ngoc Bao and MOSS-Audio-Tokenizer-Nano by OpenMOSS-Team\n"
        "Apache License 2.0. See LICENSE and NOTICE in this directory.\n"
        + "\n".join(f"https://huggingface.co/{repo}/tree/{rev}" for repo, (rev, _) in MODELS.items())
        + "\n\nPython 3.12.10 embeddable distribution. See vieneu-cpu/LICENSE.txt.\n"
        "python312._pth points to the bundled libraries and application.\n"
        "Python packages and license notices are in vieneu-cpu/Lib/site-packages.\n"
        "Source archives for the LGPL components python-soxr, libsoxr and libsndfile are supplied here.\n"
        "Their modules can be replaced in site-packages/soxr and site-packages/_soundfile_data.\n\n"
        + "\n".join(PACKAGES) + "\n", encoding="utf-8")


def models(app):
    # Never archive a user's HF_HOME, tokens, dynamic modules or cache symlinks.
    cache = app / "vieneu-models"
    manifest = {}
    for repo, (rev, files) in MODELS.items():
        print("Verifying", repo, rev, flush=True)
        response = requests.get(f"https://huggingface.co/api/models/{repo}/revision/{rev}?blobs=true", timeout=45)
        response.raise_for_status()
        meta = response.json()
        if meta["sha"] != rev or meta["cardData"]["license"] != "apache-2.0":
            raise ValueError(f"Unexpected repository revision or license for {repo}")
        entries = {f["rfilename"]: f for f in meta["siblings"]}
        base = cache / "hub" / ("models--" + repo.replace("/", "--"))
        (base / "refs").mkdir(parents=True)
        (base / "refs/main").write_text(rev, encoding="ascii")
        for name in files:
            dest = base / "snapshots" / rev / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            source = hf_hub_download(repo, name, revision=rev, token=False)
            shutil.copyfile(source, dest)
            info = entries[name]
            sha = digest(dest)
            if "lfs" in info:
                valid = sha == info["lfs"]["sha256"]
            else:
                git_blob = f"blob {info['size']}\0".encode() + dest.read_bytes()
                valid = hashlib.sha1(git_blob).hexdigest() == info["blobId"]
            if not valid or dest.stat().st_size != info["size"]:
                raise ValueError(f"Unexpected model file: {repo}/{name}")
            manifest[dest.relative_to(cache).as_posix()] = sha
            if name in ("LICENSE", "NOTICE"):
                shutil.copyfile(dest, app / "third-party" / name)
    (cache / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")


def package(output):
    output.mkdir(parents=True, exist_ok=True)
    archive = output / "F5-TTS-Vietnamese-Windows-Offline.zip"
    if archive.exists():
        raise FileExistsError(archive)
    with tempfile.TemporaryDirectory() as temp:
        app = Path(temp) / "F5-TTS-Vietnamese"
        app.mkdir()
        for name in APP_FILES:
            source = ROOT / name
            if name.endswith((".bat", ".ps1")):
                (app / name).write_text(source.read_text(encoding="utf-8"), encoding="utf-8", newline="\r\n")
            else:
                shutil.copyfile(source, app / name)
        runtime(app, output)
        models(app)
        print("Building", archive, flush=True)
        with ZipFile(archive, "x", ZIP_DEFLATED, compresslevel=2) as z:
            for f in sorted(app.rglob("*")):
                if f.is_symlink() or f.name in {".env", "token", "stored_tokens", "direct_url.json"}:
                    raise ValueError(f"Unexpected package entry: {f.name}")
                if f.is_file():
                    method = ZIP_STORED if f.suffix in (".data", ".safetensors", ".npz") else ZIP_DEFLATED
                    z.write(f, f.relative_to(app.parent), compress_type=method)
    with ZipFile(archive) as z:
        bad = z.testzip()
        if bad or archive.stat().st_size >= 2**31:
            raise ValueError(f"Corrupted or oversized archive: {bad}")
    archive.with_suffix(".zip.sha256").write_text(f"{digest(archive)}  {archive.name}\n", encoding="ascii")
    print(archive, archive.stat().st_size)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    package(parser.parse_args().output.resolve())
