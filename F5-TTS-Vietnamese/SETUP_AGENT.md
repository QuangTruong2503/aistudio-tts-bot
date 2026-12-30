# Thiết lập F5-TTS Vietnamese và VieNeu-TTS v3 Turbo trên Windows

## Chạy VieNeu offline trên Windows 10/11 x64

1. Tải **F5-TTS-Vietnamese-Windows-Offline.zip** trong [GitHub Releases](https://github.com/QuangTruong2503/aistudio-tts-bot/releases). Chọn đúng tệp có chữ **Offline**. Các tệp Source code do GitHub tạo chỉ chứa mã nguồn.
2. Giải nén toàn bộ vào đường dẫn ngắn có quyền ghi, ví dụ `C:\TTS`. Giữ nguyên hai thư mục `vieneu-cpu` và `vieneu-models` cạnh `Mo-F5-TTS.bat`. Nếu cập nhật bản cũ, đóng ứng dụng và giữ nguyên thư mục dữ liệu của bạn.
3. Mở **Mo-F5-TTS.bat**. Chọn **VieNeu-TTS v3 Turbo** ở góc trên bên phải, chọn giọng và thử xuất **WAV** với tốc độ **1×**. Bạn có thể làm ngay trên CPU khi máy không kết nối mạng, không phải cài Python hoặc chạy `Cai-Dat.bat`.

Gói Offline có Python 3.12 x64, SDK VieNeu 3.8.7, 25 giọng, trọng số CPU FP32/INT8 và GPU, bộ mã hóa MOSS, bộ lọc nhiễu và bộ nhận dạng đặc trưng giọng. Chế độ này chỉ dùng tệp đi kèm. Nếu báo thiếu mô hình, kiểm tra SHA-256 rồi giải nén lại toàn bộ ZIP. Nên dùng FP32 nếu chưa rõ CPU có VNNI hay không.

- **GPU NVIDIA** dùng cùng thư mục mô hình. Nếu máy chưa có môi trường CUDA cho ứng dụng, chạy `Cai-Dat.bat` và chọn **2** khi có mạng để cài PyTorch và các thư viện. Không phải tải lại trọng số VieNeu. Để dùng bản CPU kèm sẵn sau khi cài GPU, chọn CPU trong mục thiết bị.
- **Âm thanh** có thể tạo WAV, nhân bản từ WAV và lọc nhiễu ngay. M4A, thay đổi tốc độ khi xuất tệp và một số định dạng giọng mẫu cần FFmpeg. Nghe trực tiếp cần FFplay. Khi thiếu FFplay, dùng **Tạo và nghe thử**. Nếu Windows báo thiếu DLL của Visual C++, cài Visual C++ Redistributable x64 của Microsoft.
- **ViVoice** được cài riêng, cần tải mô hình nếu máy chưa có. Gói offline chỉ kèm trọng số VieNeu và codec tương ứng.

## Cài từ bản ZIP gọn trên GitHub

1. Tải gói **F5-TTS-Vietnamese-Windows.zip** trong [GitHub Releases](https://github.com/QuangTruong2503/aistudio-tts-bot/releases). Giải nén vào thư mục có quyền ghi. Nếu đang cập nhật, đóng ứng dụng rồi chép các tệp mới vào đúng thư mục có `Mo-F5-TTS.bat`. Giữ lại các thư mục môi trường, mô hình và âm thanh cũ.
2. Chạy **Cai-Dat.bat** nếu cần cài mô hình. Chọn **1** cho VieNeu trên CPU, **2** cho VieNeu trên GPU NVIDIA hỗ trợ CUDA 12.8 hoặc **3** cho ViVoice. Có thể chạy lại để cài thêm mô hình. Nếu thiếu công cụ, cửa sổ cài đặt sẽ hiện lệnh WinGet cần dùng. Lần cài đầu cần Internet để tải thư viện và trọng số.
3. Mở **Mo-F5-TTS.bat**. Nếu chỉ cài VieNeu, ứng dụng tự chọn VieNeu. Nếu có cả hai, lần đầu ứng dụng chọn ViVoice. Đổi mô hình ở góc trên bên phải. Xem [cách dùng VieNeu](#dùng-giọng-đọc) bên dưới.

Nếu Windows chặn tập lệnh tải từ mạng, hãy kiểm tra nguồn và mã SHA-256 trong bản phát hành. Sau khi xác nhận gói tin cậy, mở Properties của tệp ZIP, chọn Unblock nếu có rồi giải nén lại.

## Cài thủ công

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

## VieNeu-TTS v3 Turbo

Mở `Mo-F5-TTS.bat` và chọn **VieNeu-TTS v3 Turbo** ở góc trên bên phải. Với bản gọn, ứng dụng tìm môi trường `.venv-vieneu` trong thư mục này trước, sau đó dùng `..\vieneu-tts\.venv` nếu đã có ở dự án cha. Không cần cài lại khi danh sách giọng đã hiện và nghe thử được.

### Cài trên máy mới với bản gọn

Chạy **một** trong hai lệnh sau từ thư mục chứa `Mo-F5-TTS.bat`. Bộ cài tạo môi trường Python 3.12 riêng cho VieNeu và thử xuất `output\setup-check\vieneu.wav`. Lần đầu cần mạng để tải mô hình và codec từ Hugging Face. Khi đổi thiết bị hoặc chọn INT8 lần đầu, có thể phải tải thêm trọng số.

```powershell
# CPU với ONNX
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\setup-vieneu.ps1

# GPU NVIDIA, trình điều khiển tương thích CUDA 12.8
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\setup-vieneu.ps1 -Cuda
```

Mở lại ứng dụng sau khi cài. Khi chọn **Tự động**, SDK ưu tiên CUDA nếu PyTorch nhìn thấy GPU, nếu không sẽ dùng CPU. Chọn CPU FP32 để ưu tiên chất lượng hoặc CPU INT8 nếu bộ xử lý hỗ trợ VNNI. Nếu thiếu bộ nhớ GPU, giảm **Lô GPU** từ 4 xuống 1 hoặc chuyển sang CPU. Một lượt chỉ nạp mô hình một lần. Mỗi lần nghe thử khởi động một tiến trình riêng.

### Dùng giọng đọc

- **Giọng có sẵn** lấy tên, vùng và phong cách từ bộ giọng của SDK 3.8.7. Bản này có 25 giọng, mặc định là Hải Đăng. Chọn giọng để thay đổi phong cách vì v3 Turbo bỏ qua tham số `style`.
- **Nhân bản từ tệp mẫu** dùng đoạn thu rõ 3–8 giây của một người mà bạn được phép sử dụng. Có thể bật lọc nhiễu, không cần chép lời. **Lưu WAV đã lọc** xuất riêng bản sạch 44,1 kHz. **Lưu hồ sơ** ghi cấu hình và đường dẫn tệp, nên giữ tệp mẫu tại vị trí đó. Ứng dụng mã hóa giọng một lần cho cả lượt.
- **Hội thoại nhiều giọng** nhận tên giọng có sẵn ở đầu mỗi dòng, theo sau là dấu hai chấm. Dòng không có tên khớp sẽ được đọc nguyên văn bằng giọng đang chọn. Có thể trộn tiếng Việt và tiếng Anh. Các thẻ biểu cảm vẫn đang thử nghiệm.

```text
Buổi sáng, hai người gặp nhau bên cửa sổ.
Mai Anh: [cười] Good morning! Hôm nay bạn có kế hoạch gì không?
Hải Đăng: [hắng giọng] Mình sẽ đi thư viện.
Mai Anh: [thở dài] Tiếc quá, mình lại phải đi làm.
```

- **Thiết bị và tùy chỉnh VieNeu** cho phép chỉnh nhiệt độ, Top K, Top P, mức chống lặp, số phần xử lý cùng lúc trên GPU và từ điển phát âm. Nên thử với nhiệt độ 0,8 trước. Nếu cần, ghi mỗi từ và phiên âm IPA trên một dòng, ví dụ `chánh = tʃˈeɜɲ`.
- **Nghe thử** đọc tối đa hai phần đầu của văn bản nhập hoặc chương đang chọn. **Nghe trực tiếp** phát theo luồng qua FFplay và dừng bằng nút **Dừng**. **Tạo và nghe thử** tạo xong WAV rồi phát bằng trình nghe của Windows.
- **Tạo âm thanh** lưu WAV PCM 16-bit mono 48 kHz hoặc M4A AAC 48 kbps. Tốc độ khác 1× được xử lý bằng FFmpeg. Khoảng nghỉ áp dụng giữa dòng và giữa các phần dài do ứng dụng chia. SDK tự xử lý ngắt câu bên trong mỗi phần. Khi chuyển giọng hoặc mô hình, chọn **Chọn tệp cũ** rồi bật **Ghi đè** nếu muốn thay bản đã có. Bạn cũng có thể chọn thư mục lưu khác để giữ cả hai.

Xem [thẻ mô hình](https://huggingface.co/pnnbao-ump/VieNeu-TTS-v3-Turbo), [SDK 3.8.7](https://pypi.org/project/vieneu/3.8.7/) và [hướng dẫn thiết bị](https://docs.vieneu.io/docs/sdk/standard-mode). Tích hợp này phục vụ đọc văn bản cục bộ. Huấn luyện LoRA và máy chủ API là các công cụ riêng của dự án VieNeu.

### Kiểm tra

Chạy `python -m unittest -v test_vieneu` bằng Python 3.12 để kiểm tra cấu hình, chia lời thoại và tiếp tục lượt dở. Chạy `powershell.exe -NoProfile -STA -ExecutionPolicy RemoteSigned -File .\test_ui.ps1` để thử giao diện với SDK, CPU và FFplay. Bài kiểm tra dùng thư mục tạm riêng trong `output` và thiết bị phát giả lập.

### Đóng gói lại từ mã nguồn

Trong thư mục mã nguồn của nhánh `f5-tts-windows`, chạy `python package_offline.py .\output\release` bằng Python 3.12 x64 đã có `requests`, `huggingface_hub==0.36.2` và lệnh `uv`. Quá trình dựng gói cần Internet. Script kiểm tra các tệp theo phiên bản đã chọn, tạo ZIP và tệp SHA-256. Chỉ những tệp mô hình được liệt kê trong script mới được đưa vào ZIP.
