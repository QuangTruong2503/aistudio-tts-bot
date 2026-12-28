# Thiết lập F5-TTS Vietnamese trên máy Windows mới

> Dành cho agent. Thực hiện các lệnh bên dưới trên máy người dùng. Sau khi script chạy xong, xác nhận tệp `output\setup-check\sample.wav` có âm thanh, ghi lại thiết bị đã dùng (`cuda` hoặc `cpu`) và chỉ cho người dùng cách mở ứng dụng. Nếu gặp lỗi, xử lý nguyên nhân rồi chạy lại bước thiết lập.

## 1. Cài công cụ và lấy dự án

Cần Windows 10 hoặc 11 x64, kết nối mạng và khoảng 15 GB dung lượng trống trên các ổ chứa dự án và bộ nhớ đệm. Dùng PowerShell. Nếu thiếu công cụ nào, cài công cụ đó bằng WinGet.

```powershell
winget install --id Git.Git -e --source winget --accept-source-agreements --accept-package-agreements
winget install --id astral-sh.uv -e --source winget --accept-source-agreements --accept-package-agreements
winget install --id Gyan.FFmpeg -e --source winget --accept-source-agreements --accept-package-agreements
```

Mở lại PowerShell để nhận `PATH` mới nếu `Get-Command git, uv, ffmpeg, ffprobe` báo thiếu. Nếu đã có thư mục chứa `setup.ps1`, chuyển vào thư mục đó và sang bước 2. Khi cần tải từ GitHub, dùng sparse checkout để chỉ lấy thư mục F5.

```powershell
git clone --branch f5-tts-windows --single-branch --depth 1 --filter=blob:none --sparse https://github.com/QuangTruong2503/aistudio-tts-bot.git
git -C aistudio-tts-bot sparse-checkout set F5-TTS-Vietnamese
Set-Location .\aistudio-tts-bot\F5-TTS-Vietnamese
```

Nếu GitHub yêu cầu đăng nhập, dùng tài khoản có quyền đọc repo.

## 2. Tải tài nguyên và chạy thử

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\setup.ps1
```

Script tạo môi trường Python 3.12 trong `.venv`, cài PyTorch và lấy mã nguồn F5-TTS Vietnamese cùng giọng mẫu đi kèm. Script tải `model_last.pt` (khoảng 5,4 GB) và `vocab.txt` của ViVoice, kiểm tra SHA-256 của checkpoint và chuẩn bị Vocos 24 kHz trong bộ nhớ đệm Hugging Face của tài khoản Windows hiện tại. ViVoice công bố giấy phép CC BY-NC-SA 4.0 cho mục đích nghiên cứu phi thương mại. [Mã nguồn F5-TTS Vietnamese](https://github.com/nguyenthienhy/F5-TTS-Vietnamese) · [ViVoice](https://huggingface.co/nst1511/F5-TTS-Vietnamese-ViVoice) · [Vocos 24 kHz](https://huggingface.co/charactr/vocos-mel-24khz)

Mặc định script chọn CUDA nếu nhận ra GPU NVIDIA và driver phù hợp. Nếu thiếu GPU, thiếu VRAM hoặc gặp lỗi CUDA, chạy lại với CPU. Trên CPU, bản kiểm tra có thể mất lâu hơn.

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\setup.ps1 -Backend cpu
```

Nếu tải bị gián đoạn, chạy lại cùng lệnh. Nếu Hugging Face trả về 401 hoặc 403 do quyền truy cập, dùng tài khoản có quyền tải mô hình, đăng nhập bằng `& .\.venv\Scripts\python.exe -m huggingface_hub.cli.hf auth login`, rồi chạy lại. [Hướng dẫn Hugging Face CLI](https://huggingface.co/docs/huggingface_hub/en/guides/cli)

Khi thấy `Setup complete`, kiểm tra `sample_rate=24000`, `channels=1` và `duration` lớn hơn 0 trong kết quả `ffprobe`. Dòng `Loading ViVoice on ...` cho biết thiết bị thực sự dùng để dựng âm thanh.

## 3. Mở ứng dụng

```powershell
.\Mo-F5-TTS.bat
```

Mở chương trình trên phiên Windows có giao diện. Chọn thư mục chứa tệp `.txt` UTF-8, chọn các tệp muốn đọc và chọn định dạng WAV hoặc M4A. Giọng mặc định dùng `F5-TTS-Vietnamese\ref.wav` đi kèm mã nguồn. Khi đổi giọng mẫu, chọn tệp âm thanh và nhập đúng lời nói trong tệp.

Prompt có thể gửi kèm file này cho agent trên máy mới:

> Đọc `SETUP_AGENT.md`, chạy các bước thiết lập F5-TTS Vietnamese trên máy này và xác nhận bản thử WAV được tạo thành công. Báo lại thiết bị đã dùng và đường dẫn mở ứng dụng.
