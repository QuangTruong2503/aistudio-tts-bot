param([switch]$NoShow)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, System.Windows.Forms

$python = Join-Path $PSScriptRoot '.venv\Scripts\python.exe'
$portablePython = Join-Path $PSScriptRoot 'vieneu-cpu\python.exe'
$hasPortable = [IO.File]::Exists($portablePython)
$vieNeuPython = Join-Path $PSScriptRoot '.venv-vieneu\Scripts\python.exe'
if (![IO.File]::Exists($vieNeuPython) -and !$hasPortable) {
    $vieNeuPython = Join-Path $PSScriptRoot '..\vieneu-tts\.venv\Scripts\python.exe'
}
$vieNeuHome = Split-Path (Split-Path $vieNeuPython)
if ($hasPortable -and !(Test-Path -LiteralPath (Join-Path $vieNeuHome 'Lib\site-packages\vieneu\assets\voices_v3_turbo.json'))) {
    $vieNeuPython = $portablePython
    $vieNeuHome = Split-Path $portablePython
}
$vieNeuAssets = Join-Path $vieNeuHome 'Lib\site-packages\vieneu\assets\voices_v3_turbo.json'
$hasFFmpeg = $null -ne (Get-Command ffmpeg.exe -ErrorAction SilentlyContinue)
$workerScript = Join-Path $PSScriptRoot 'batch_vivoice.py'
$defaultReferencePath = Join-Path $PSScriptRoot 'F5-TTS-Vietnamese\ref.wav'
$defaultReferenceText = 'cả hai bên hãy cố gắng hiểu cho nhau'

$xaml = Join-Path $PSScriptRoot 'batch_ui.xaml'
$stream = [IO.File]::OpenRead($xaml)
try {
    $window = [Windows.Markup.XamlReader]::Load($stream)
} finally {
    $stream.Dispose()
}
$window.Background = $window.FindResource('Canvas')
$window.Foreground = $window.FindResource('Ink')
$window.Width = [Math]::Min($window.Width, [Windows.SystemParameters]::WorkArea.Width)
$window.Height = [Math]::Min($window.Height, [Windows.SystemParameters]::WorkArea.Height)

$controls = @(
    'RailColumn', 'Rail', 'DrawerShade', 'OpenNav', 'CloseNav', 'NavFolders', 'NavVoice', 'NavQueue',
    'Workspace', 'WorkScroll', 'SettingsColumn', 'ContentGap', 'QueueColumn', 'FoldersCard', 'VoiceCard', 'QueueCard',
    'ChooseInput', 'ChooseOutput', 'ChooseReference', 'InputBox', 'OutputBox', 'OutputFormat', 'OverwriteBox', 'OverwriteHint',
    'ReferenceBox', 'ReferenceWords', 'SpeedBox', 'ParagraphPauseBox', 'ChunkPauseBox',
    'EngineBox', 'EngineInfo', 'WavOption', 'F5Panel', 'VieNeuPanel', 'VieNeuWarning', 'VoiceMode', 'PresetBox',
    'ClonePanel', 'ChooseClone', 'CloneBox', 'CleanSample', 'DenoiseBox', 'DialogueBox', 'DialogueHint', 'StreamPreview',
    'BackendBox', 'TemperatureBox', 'TopKBox', 'TopPBox', 'PenaltyBox', 'BatchSizeBox', 'PronunciationBox',
    'VoiceProfile', 'SaveProfile', 'PreviewProfile', 'PreviewWords', 'Preview',
    'Queue', 'QueueCount', 'QueueEmpty', 'QueueFilter', 'SearchBox', 'PlanSummary',
    'SelectVisible', 'ClearSelection', 'SelectOld', 'RetryErrors', 'Preflight',
    'ResumePanel', 'ResumeBatch', 'ResumeHint', 'PauseBatch',
    'PlayOutput', 'StopAudio', 'LocateOutput', 'FileDetails', 'AudioInfo',
    'Progress', 'StatusLabel', 'OpenOutput', 'Stop', 'Start'
)
foreach ($name in $controls) {
    Set-Variable -Name $name -Value $window.FindName($name)
}

$referenceBox.Text = $defaultReferencePath
$referenceWords.Text = $defaultReferenceText
$speedBox.Text = (1.0).ToString('0.00')
$paragraphPauseBox.Text = (0.24).ToString('0.00')
$chunkPauseBox.Text = (0.10).ToString('0.00')

# Load the SDK's bundled catalog without initializing PyTorch or downloading weights.
try {
    $catalog = [IO.File]::ReadAllText($vieNeuAssets) | ConvertFrom-Json
    foreach ($entry in ($catalog.presets.PSObject.Properties | Sort-Object { if ($_.Value.featured) { $_.Value.featured } else { 999 } }, Name)) {
        $item = [Windows.Controls.ComboBoxItem]::new()
        $item.Tag = $entry.Name
        $description = $entry.Value.description -replace 'Phong cách |Giọng đọc ', ''
        $item.Content = "$($entry.Name) · $description"
        [void]$presetBox.Items.Add($item)
    }
    $presetBox.SelectedValue = $catalog.default_voice
    if ($presetBox.SelectedIndex -lt 0) { $presetBox.SelectedIndex = 0 }
} catch {
    $vieNeuWarning.Text = 'Chưa tìm thấy SDK VieNeu. Chạy setup-vieneu.ps1 rồi mở lại ứng dụng.'
    $vieNeuWarning.Visibility = 'Visible'
}

$queueData = [Data.DataTable]::new()
[void]$queueData.Columns.Add('Checked', [bool])
foreach ($name in 'Name', 'SourcePath', 'Status', 'State', 'Detail', 'Asset', 'Issue', 'Target', 'Seconds', 'VoiceInfo') {
    [void]$queueData.Columns.Add($name, [string])
}
$queue.ItemsSource = $queueData.DefaultView
$queue.Add_SizeChanged({
    param($sender, $eventArgs)
    $available = $eventArgs.NewSize.Width - $queue.Columns[0].Width.Value - $queue.Columns[2].Width.Value - [Windows.SystemParameters]::VerticalScrollBarWidth
    $queue.Columns[1].Width = [Windows.Controls.DataGridLength]::new([Math]::Max($queue.Columns[1].MinWidth, $available))
})

$script:worker = $null
$script:closing = $false
$script:customOutput = $false
$script:inputFolder = ''
$script:outputFolder = ''
$script:compact = $null
$script:scanVersion = 0
$script:checkedVersion = -1
$script:resume = $null
$script:scanError = ''
$script:buildingQueue = $false
$script:restoring = $true
$script:profiles = @{}
$script:mode = ''
$script:afterScan = $false
$script:playing = $false
$script:playingProfile = $false
$script:rowsBySource = @{}
$preferencesDir = if ($env:F5_TTS_STATE_DIR) { $env:F5_TTS_STATE_DIR } else {
    Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'F5-TTS-Vietnamese'
}
$preferencesPath = Join-Path $preferencesDir 'settings.json'
$previewPath = Join-Path ([IO.Path]::GetTempPath()) ("f5-preview-" + [guid]::NewGuid() + ".wav")
$player = [Windows.Media.MediaPlayer]::new()
$timer = [Windows.Threading.DispatcherTimer]::new()
$timer.Interval = [TimeSpan]::FromMilliseconds(120)
$scanTimer = [Windows.Threading.DispatcherTimer]::new()
$scanTimer.Interval = [TimeSpan]::FromMilliseconds(420)
$saveTimer = [Windows.Threading.DispatcherTimer]::new()
$saveTimer.Interval = [TimeSpan]::FromMilliseconds(400)
$folderTimer = [Windows.Threading.DispatcherTimer]::new()
$folderTimer.Interval = [TimeSpan]::FromMilliseconds(350)

function Set-Status($text, $color = 'SecondaryInk') {
    $statusLabel.Text = $text
    $statusLabel.Foreground = $window.FindResource($color)
}

function Set-Drawer([bool]$open) {
    $drawerShade.Visibility = if ($open) { 'Visible' } else { 'Collapsed' }
    $rail.Visibility = if ($open -or !$script:compact) { 'Visible' } else { 'Collapsed' }
    $workspace.IsEnabled = !$open
    if ($open) { [void]$closeNav.Focus() }
}

function Update-Layout([double]$width) {
    $compact = $width -lt 1024
    if ($script:compact -eq $compact) { return }
    $script:compact = $compact
    $openNav.Visibility = if ($compact) { 'Visible' } else { 'Collapsed' }
    $closeNav.Visibility = $openNav.Visibility
    $railColumn.Width = [Windows.GridLength]::new($(if ($compact) { 0 } else { 224 }))
    $settingsColumn.Width = [Windows.GridLength]::new(1.1, [Windows.GridUnitType]::Star)
    $contentGap.Width = [Windows.GridLength]::new($(if ($compact) { 0 } else { 16 }))
    $queueColumn.Width = if ($compact) { [Windows.GridLength]::new(0) } else { [Windows.GridLength]::new(1, [Windows.GridUnitType]::Star) }
    [Windows.Controls.Grid]::SetColumn($queueCard, $(if ($compact) { 0 } else { 2 }))
    [Windows.Controls.Grid]::SetRow($queueCard, [int]$compact)
    $queueCard.Margin = [Windows.Thickness]::new(0, $(if ($compact) { 16 } else { 0 }), 0, 0)
    Set-Drawer $false
}

function Show-Section($card, $target) {
    Set-Drawer $false
    $card.BringIntoView()
    [void]$target.Focus()
}

$window.Add_SizeChanged({ param($sender, $eventArgs) Update-Layout $eventArgs.NewSize.Width })
$openNav.Add_Click({ Set-Drawer $true })
$closeNav.Add_Click({ Set-Drawer $false; [void]$openNav.Focus() })
$drawerShade.Add_MouseLeftButtonDown({ Set-Drawer $false; [void]$openNav.Focus() })
$window.Add_PreviewKeyDown({
    param($sender, $eventArgs)
    if ($eventArgs.Key -eq 'Escape' -and $drawerShade.IsVisible) {
        Set-Drawer $false
        [void]$openNav.Focus()
        $eventArgs.Handled = $true
    }
})
$navFolders.Add_Click({ Show-Section $foldersCard $inputBox })
$navVoice.Add_Click({ Show-Section $voiceCard $voiceProfile })
$navQueue.Add_Click({ Show-Section $queueCard $queue })

$window.Add_SourceInitialized({
    if ([Windows.SystemParameters]::HighContrast) { return }
    try {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class ViVoiceWindowBackdrop
{
    [StructLayout(LayoutKind.Sequential)]
    private struct Margins { public int Left, Right, Top, Bottom; }

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr window, int attribute, ref int value, int size);

    [DllImport("dwmapi.dll")]
    private static extern int DwmExtendFrameIntoClientArea(IntPtr window, ref Margins margins);

    public static bool TryEnableMica(IntPtr window)
    {
        const int SystemBackdropType = 38;
        int mainWindowBackdrop = 2;
        if (DwmSetWindowAttribute(window, SystemBackdropType, ref mainWindowBackdrop, sizeof(int)) < 0)
            return false;

        var glass = new Margins { Left = -1, Right = -1, Top = -1, Bottom = -1 };
        return DwmExtendFrameIntoClientArea(window, ref glass) >= 0;
    }
}
'@
        $handle = [Windows.Interop.WindowInteropHelper]::new($window).Handle
        if ([ViVoiceWindowBackdrop]::TryEnableMica($handle)) {
            [Windows.Interop.HwndSource]::FromHwnd($handle).CompositionTarget.BackgroundColor = [Windows.Media.Colors]::Transparent
            $window.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#E6F3F3F3')
        }
    } catch {
        $window.Background = $window.FindResource('Canvas')
    }
})

function Select-Folder($description, $previousPath) {
    $picker = New-Object Windows.Forms.FolderBrowserDialog -Property @{
        Description = $description
        ShowNewFolderButton = $true
    }
    try {
        if ([IO.Directory]::Exists($previousPath)) {
            $picker.SelectedPath = $previousPath
        }
        if ($picker.ShowDialog() -eq 'OK') {
            return $picker.SelectedPath
        }
    } finally {
        $picker.Dispose()
    }
}

function Select-ReferenceFile($previous = $referenceBox.Text) {
    $picker = New-Object Microsoft.Win32.OpenFileDialog -Property @{
        Title = 'Chọn tệp giọng mẫu'
        Filter = 'Tệp âm thanh (*.wav;*.mp3;*.flac;*.m4a;*.ogg)|*.wav;*.mp3;*.flac;*.m4a;*.ogg'
        CheckFileExists = $true
        InitialDirectory = if ($previous) { [IO.Path]::GetDirectoryName($previous) } else { $PSScriptRoot }
    }
    if ($picker.ShowDialog($window)) {
        return $picker.FileName
    }
}

function Get-CheckedRows {
    $queueData.Rows | Where-Object { $_['Checked'] }
}

function Get-OutputFormat {
    return [string]$outputFormat.SelectedItem.Tag
}

function Get-VoiceLabel($voice) {
    if ($voice.engine -eq 'vieneu') {
        $label = if ($voice.mode -eq 'clone') { [IO.Path]::GetFileName($voice.reference_path) } else { $voice.preset }
        if ($voice.dialogue) { $label += ' · Hội thoại' }
        return "VieNeu · $label"
    }
    return "ViVoice · $([IO.Path]::GetFileName($voice.reference_path))"
}

function Set-Resume($resume) {
    $script:resume = $resume
    $resumePanel.Visibility = if ($resume) { 'Visible' } else { 'Collapsed' }
    if ($resume) {
        $name = Get-VoiceLabel $resume.voice
        $format = if ($resume.output_format -eq 'm4a') { 'M4A' } else { 'WAV' }
        $resumeHint.Text = "$($resume.pending) tệp dang dở · $format · $name · $($resume.voice.speed)×"
    }
}

function Update-Plan {
    $checked = @(Get-CheckedRows)
    $queueCount.Text = "$($checked.Count)/$($queueData.Rows.Count) tệp đã chọn"
    if ($script:checkedVersion -ne $script:scanVersion) {
        $planSummary.Text = if ($queueData.Rows.Count) { 'Đang chờ kiểm tra danh sách…' } else { '' }
        return
    }
    $new = $replace = $skip = $bad = 0
    foreach ($row in $checked) {
        $exists = $row['Asset'] -ne 'missing'
        if ($exists -and !$overwriteBox.IsChecked) { $skip++ }
        elseif ($row['Issue']) { $bad++ }
        elseif ($exists) { $replace++ }
        else { $new++ }
    }
    $planSummary.Text = "Tạo $new  ·  Ghi đè $replace  ·  Bỏ qua $skip  ·  Lỗi $bad"
    if ($script:scanError) { $planSummary.Text += "  ·  $script:scanError" }
    $planSummary.Foreground = $window.FindResource($(if ($script:scanError) { 'Danger' } else { 'SecondaryInk' }))
}

function Test-FolderEditsApplied {
    return $inputBox.Text -eq $script:inputFolder -and $outputBox.Text -eq $script:outputFolder
}

function Update-Buttons {
    $idle = !$script:worker
    $working = !$idle -and $script:mode -ne 'inspect'
    $pathsApplied = Test-FolderEditsApplied
    foreach ($control in $chooseInput, $chooseOutput, $chooseReference, $speedBox, $paragraphPauseBox, $chunkPauseBox, $outputFormat, $overwriteBox, $voiceProfile, $saveProfile, $engineBox, $vieNeuPanel) {
        $control.IsEnabled = !$working
    }
    $queue.Tag = !$working
    $inputBox.IsReadOnly = $working
    $outputBox.IsReadOnly = $working
    $referenceWords.IsReadOnly = $working
    $anyChecked = $null -ne (Get-CheckedRows | Select-Object -First 1)
    $canCheck = $pathsApplied -and $script:outputFolder -and $queueData.Rows.Count -gt 0
    $start.IsEnabled = $idle -and $canCheck -and $anyChecked
    $preflight.IsEnabled = $idle -and $canCheck
    $resumeBatch.IsEnabled = $idle -and $pathsApplied -and $null -ne $script:resume
    $retryErrors.IsEnabled = $idle -and $pathsApplied -and $queueData.Select("State = 'error'").Length -gt 0
    $selectVisible.IsEnabled = !$working -and $queue.Items.Count -gt 0
    $clearSelection.IsEnabled = !$working -and $anyChecked
    $selectOld.IsEnabled = !$working -and $queueData.Select("Asset = 'old'").Length -gt 0
    $preview.IsEnabled = $idle -and $pathsApplied
    $streamPreview.IsEnabled = $preview.IsEnabled
    $cleanSample.IsEnabled = $idle -and [IO.File]::Exists($cloneBox.Text)
    $previewProfile.IsEnabled = $script:playingProfile -or ($idle -and $script:profiles.ContainsKey($voiceProfile.Text.Trim()))
    $previewProfile.Content = if ($script:playingProfile) { 'Dừng nghe' } else { 'Nghe thử hồ sơ' }
    $previewProfile.ToolTip = if ($script:playingProfile) { 'Dừng phát.' } else { 'Nghe giọng của hồ sơ đã lưu.' }
    $stop.IsEnabled = $working -and ![IO.File]::Exists($script:cancelPath)
    $pauseBatch.IsEnabled = $stop.IsEnabled -and $script:mode -in 'start', 'resume'
    $openOutput.IsEnabled = $pathsApplied -and [IO.Directory]::Exists($script:outputFolder)
    $selected = $queue.SelectedItem
    $audioExists = $selected -and [IO.File]::Exists($selected['Target'])
    $playOutput.IsEnabled = !$working -and $pathsApplied -and $audioExists
    $stopAudio.IsEnabled = $script:playing
    $locateOutput.IsEnabled = $pathsApplied -and $audioExists
    $fileDetails.IsEnabled = $selected -and ($selected['Detail'] -or $selected['VoiceInfo'])
}

function Save-Preferences {
    if ($script:restoring) { return }
    $saveTimer.Stop()
    $tempFile = $preferencesPath + '.' + [guid]::NewGuid() + '.tmp'
    $settings = @{
        input = $script:inputFolder; output = $script:outputFolder; customOutput = $script:customOutput
        outputFormat = (Get-OutputFormat)
        profile = $voiceProfile.Text; profiles = $script:profiles
        engine = $engineBox.SelectedValue
        vieneu = Get-VieNeuFields
        fields = @{
            reference_path = $referenceBox.Text; reference_text = $referenceWords.Text
            speed = $speedBox.Text; paragraph_pause = $paragraphPauseBox.Text; chunk_pause = $chunkPauseBox.Text
        }
    }
    try {
        [void][IO.Directory]::CreateDirectory($preferencesDir)
        [IO.File]::WriteAllText($tempFile, ($settings | ConvertTo-Json -Compress -Depth 6), [Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($preferencesPath)) {
            [IO.File]::Replace($tempFile, $preferencesPath, [NullString]::Value)
        } else {
            [IO.File]::Move($tempFile, $preferencesPath)
        }
    } catch {
        Set-Status "Không lưu được thiết lập. $($_.Exception.Message)" 'Danger'
    } finally {
        [IO.File]::Delete($tempFile)
    }
}

function Schedule-Save {
    if (!$script:restoring) { $saveTimer.Stop(); $saveTimer.Start() }
}

function Schedule-Scan {
    $script:scanVersion++
    $script:afterScan = $false
    $scanTimer.Stop()
    if ($script:outputFolder) { $scanTimer.Start() }
    Update-Plan
    Schedule-Save
}

function Set-Queue($folder) {
    $files = @(Get-ChildItem -LiteralPath $folder -File -Force |
        Where-Object Extension -EQ '.txt' |
        Sort-Object { [regex]::Replace($_.Name, '[0-9]+', { param($number) $number.Value.PadLeft(20, '0') }) })
    $script:inputFolder = $folder
    $inputBox.Text = $folder
    if (!$script:customOutput) {
        $outputEdited = $outputBox.Text -ne $script:outputFolder
        $script:outputFolder = Join-Path $folder 'audio'
        if (!$outputEdited) { $outputBox.Text = $script:outputFolder }
    }
    Set-Resume $null
    $script:buildingQueue = $true
    $queueData.BeginLoadData()
    try {
        $queueData.Clear()
        $script:rowsBySource = @{}
        foreach ($file in $files) {
            $row = $queueData.Rows.Add($true, $file.Name, $file.FullName, 'Chờ kiểm tra', 'pending', '', 'missing', '', '', '', '')
            $script:rowsBySource[$file.FullName] = $row
        }
    } finally {
        $queueData.EndLoadData()
        $script:buildingQueue = $false
    }
    $queueEmpty.Visibility = if ($files.Count) { 'Collapsed' } else { 'Visible' }
    $queueEmpty.Text = 'Thư mục này không có tệp .txt.'
    $progress.Value = 0
    Schedule-Scan
    Update-Buttons
}

function Clear-OutputDetails {
    $script:buildingQueue = $true
    $queueData.BeginLoadData()
    try {
        foreach ($row in $queueData.Rows) {
            $row['Status'] = 'Chờ kiểm tra'
            $row['State'] = 'pending'
            $row['Asset'] = 'missing'
            foreach ($key in 'Target', 'Seconds', 'VoiceInfo', 'Issue', 'Detail') { $row[$key] = '' }
        }
    } finally {
        $queueData.EndLoadData()
        $script:buildingQueue = $false
    }
    if (!$script:playing) { $audioInfo.Text = '' }
    Schedule-Scan
    Update-Filter
}

function Set-OutputFolder($folder) {
    $script:customOutput = $true
    $script:outputFolder = $folder
    $outputBox.Text = $folder
    Set-Resume $null
    Clear-OutputDetails
}

function Apply-FolderEdit($box) {
    $isInput = $box -eq $inputBox
    $previous = if ($isInput) { $script:inputFolder } else { $script:outputFolder }
    if ($box.IsReadOnly -or $box.Text -eq $previous) { return }

    try {
        $entered = $box.Text.Trim()
        if ($entered.Length -ge 2 -and $entered.StartsWith('"') -and $entered.EndsWith('"')) {
            $entered = $entered.Substring(1, $entered.Length - 2)
        }
        if ([string]::IsNullOrWhiteSpace($entered)) { throw 'Hãy nhập đường dẫn thư mục.' }
        $folder = [IO.Path]::GetFullPath($entered)
        if ($folder.Length -gt [IO.Path]::GetPathRoot($folder).Length) {
            $folder = $folder.TrimEnd('\', '/')
        }
        if ($isInput -and ![IO.Directory]::Exists($folder)) { throw 'Không tìm thấy thư mục văn bản.' }
        if (!$isInput -and [IO.File]::Exists($folder)) { throw 'Nơi lưu âm thanh phải là thư mục.' }

        if ($folder -eq $previous) { $box.Text = $previous }
        elseif ($isInput) { Set-Queue $folder }
        else { Set-OutputFolder $folder }
        if (Test-FolderEditsApplied) { Set-Status 'Đã áp dụng đường dẫn thư mục.' }
    } catch {
        Set-Status $_.Exception.Message 'Danger'
    }
    Update-Buttons
}

function Update-Filter {
    $filters = @()
    if ($searchBox.Text.Trim()) {
        $safe = [regex]::Replace($searchBox.Text.Trim(), '[*%\[\]]', { param($match) '[' + $match.Value + ']' }).Replace("'", "''")
        $filters += "Name LIKE '%$safe%'"
    }
    switch ($queueFilter.SelectedItem.Tag) {
        'missing'  { $filters += "Asset = 'missing'" }
        'old'      { $filters += "Asset = 'old'" }
        'unknown'  { $filters += "Asset = 'unknown'" }
        'error'    { $filters += "(State = 'error' OR Issue <> '')" }
        'existing' { $filters += "Asset <> 'missing'" }
    }
    $queueData.DefaultView.RowFilter = $filters -join ' AND '
    $queueEmpty.Visibility = if ($queue.Items.Count) { 'Collapsed' } else { 'Visible' }
    if ($queueData.Rows.Count) { $queueEmpty.Text = 'Không có tệp khớp bộ lọc.' }
    Update-Buttons
}

function Set-Selection($rows, [bool]$checked, [bool]$clear = $false) {
    $script:buildingQueue = $true
    try {
        if ($clear) {
            foreach ($item in $queueData.Rows) { $item['Checked'] = $false }
        }
        foreach ($item in $rows) { $item['Checked'] = $checked }
    } finally {
        $script:buildingQueue = $false
    }
    Update-Plan
    Update-Buttons
}

function Update-VoicePanel {
    $turbo = $engineBox.SelectedItem.Tag -eq 'vieneu'
    $engineInfo.Text = if ($turbo -and $hasPortable) { 'VieNeu-TTS v3 Turbo · 48 kHz · Offline' } elseif ($turbo) { 'VieNeu-TTS v3 Turbo · 48 kHz' } else { 'ViVoice · 24 kHz' }
    $wavOption.Content = if ($turbo) { 'WAV · PCM 48 kHz' } else { 'WAV · PCM 24 kHz' }
    $f5Panel.Visibility = if ($turbo) { 'Collapsed' } else { 'Visible' }
    $vieNeuPanel.Visibility = if ($turbo) { 'Visible' } else { 'Collapsed' }
    $streamPreview.Visibility = $vieNeuPanel.Visibility
    $clonePanel.Visibility = if ($voiceMode.SelectedItem.Tag -eq 'clone') { 'Visible' } else { 'Collapsed' }
    $presetBox.Visibility = if ($voiceMode.SelectedItem.Tag -eq 'preset') { 'Visible' } else { 'Collapsed' }
    $dialogueHint.Visibility = if ($dialogueBox.IsChecked) { 'Visible' } else { 'Collapsed' }
    if (!$script:restoring) { Schedule-Scan }
}

function Get-VieNeuFields {
    return @{
        engine = 'vieneu'; backend = $backendBox.SelectedValue; mode = $voiceMode.SelectedValue
        preset = $presetBox.SelectedValue; reference_path = $cloneBox.Text; denoise = [bool]$denoiseBox.IsChecked
        temperature = $temperatureBox.Text; top_k = $topKBox.Text; top_p = $topPBox.Text
        repetition_penalty = $penaltyBox.Text; batch_size = $batchSizeBox.Text
        dialogue = [bool]$dialogueBox.IsChecked; pronunciation = $pronunciationBox.Text
    }
}

function Set-VieNeuFields($voice) {
    $voiceMode.SelectedValue = $voice.mode
    $backendBox.SelectedValue = $voice.backend
    if ($voice.preset) { $presetBox.SelectedValue = $voice.preset }
    if ($null -ne $voice.reference_path) { $cloneBox.Text = $voice.reference_path }
    if ($null -ne $voice.denoise) { $denoiseBox.IsChecked = $voice.denoise }
    $dialogueBox.IsChecked = [bool]$voice.dialogue
    $temperatureBox.Text = [string]$voice.temperature
    $topKBox.Text = [string]$voice.top_k
    $topPBox.Text = [string]$voice.top_p
    $penaltyBox.Text = [string]$voice.repetition_penalty
    $batchSizeBox.Text = [string]$voice.batch_size
    $pronunciationBox.Text = [string]$voice.pronunciation
}

function Apply-Voice($voice) {
    if ($voice.engine -eq 'vieneu') {
        $engineBox.SelectedValue = 'vieneu'
        Set-VieNeuFields $voice
    } else {
        $engineBox.SelectedValue = 'f5'
        $referenceBox.Text = $voice.reference_path
        $referenceWords.Text = $voice.reference_text
    }
    $speedBox.Text = [string]$voice.speed
    $paragraphPauseBox.Text = [string]$voice.paragraph_pause
    $chunkPauseBox.Text = [string]$voice.chunk_pause
}

function Read-Voice {
    $settings = @{ reference_path = $referenceBox.Text; reference_text = $referenceWords.Text }
    $ranges = @(
        @{ field = 'speed'; box = $speedBox; min = 0.3; max = 2; name = 'Tốc độ đọc' },
        @{ field = 'paragraph_pause'; box = $paragraphPauseBox; min = 0; max = 10; name = 'Nghỉ giữa đoạn' },
        @{ field = 'chunk_pause'; box = $chunkPauseBox; min = 0; max = 10; name = 'Nghỉ khi chia đoạn' }
    )
    if ($engineBox.SelectedValue -eq 'vieneu') {
        if (!$presetBox.Items.Count) { throw $vieNeuWarning.Text }
        $settings = Get-VieNeuFields
        if ($settings.mode -eq 'clone') {
            if (![IO.File]::Exists($settings.reference_path)) { throw 'Hãy chọn một tệp mẫu để nhân bản giọng.' }
            $settings.Remove('preset')
        } else {
            if (!$settings.preset) { throw 'Chọn lại một giọng VieNeu có sẵn.' }
            $settings.Remove('reference_path')
            $settings.Remove('denoise')
        }
        $ranges += @(
            @{ field = 'temperature'; box = $temperatureBox; min = 0.1; max = 2; name = 'Nhiệt độ' },
            @{ field = 'top_k'; box = $topKBox; min = 1; max = 512; name = 'Top K'; integer = $true },
            @{ field = 'top_p'; box = $topPBox; min = 0.01; max = 1; name = 'Top P' },
            @{ field = 'repetition_penalty'; box = $penaltyBox; min = 1; max = 3; name = 'Chống lặp' },
            @{ field = 'batch_size'; box = $batchSizeBox; min = 1; max = 32; name = 'Lô GPU'; integer = $true }
        )
    }
    foreach ($item in $ranges) {
        $number = 0.0
        $text = $item.box.Text.Trim().Replace(',', '.')
        if (![double]::TryParse($text, [Globalization.NumberStyles]::AllowDecimalPoint, [Globalization.CultureInfo]::InvariantCulture, [ref]$number) -or
            [double]::IsNaN($number) -or $number -lt $item.min -or $number -gt $item.max) {
            throw "$($item.name) phải từ $($item.min) đến $($item.max)."
        }
        if ($item.integer -and $number % 1 -ne 0) { throw "$($item.name) phải là số nguyên." }
        $settings[$item.field] = $number
    }
    return $settings
}

function Format-Duration([double]$seconds) {
    $duration = [TimeSpan]::FromSeconds($seconds)
    if ($duration.TotalHours -ge 1) { return ('{0}:{1:00}:{2:00}' -f [int][Math]::Floor($duration.TotalHours), $duration.Minutes, $duration.Seconds) }
    return ('{0}:{1:00}' -f $duration.Minutes, $duration.Seconds)
}

function Close-Audio {
    $player.Close()
    $script:playing = $false
    $script:playingProfile = $false
    Update-Buttons
}

function Play-Audio($path, $seconds, [switch]$savedProfile) {
    if (![IO.File]::Exists($path)) { Set-Status 'Không tìm thấy tệp âm thanh để phát.' 'Danger'; return }
    Close-Audio
    $audioInfo.Text = if ($null -ne $seconds -and $seconds -ne '') { Format-Duration $seconds } else { '' }
    $player.Open([uri]::new([IO.Path]::GetFullPath($path)))
    $script:playing = $true
    $script:playingProfile = $savedProfile.IsPresent
    $player.Play()
    Update-Buttons
}

function Show-FileDetails {
    $selected = $queue.SelectedItem
    if (!$selected) { return }
    $details = @($selected['Detail'], $selected['VoiceInfo']) | Where-Object { $_ }
    if ($details) { [void][Windows.MessageBox]::Show($window, ($details -join "`n`n"), $selected['Name']) }
}

$chooseInput.Add_Click({
    $folder = Select-Folder 'Chọn thư mục chứa các tệp .txt' $script:inputFolder
    if (!$folder) { return }
    try { Set-Queue $folder } catch { Set-Status $_.Exception.Message 'Danger' }
})
$chooseOutput.Add_Click({
    $previous = if ([IO.Directory]::Exists($script:outputFolder)) { $script:outputFolder } else { $script:inputFolder }
    $folder = Select-Folder 'Chọn thư mục lưu âm thanh' $previous
    if ($folder) { Set-OutputFolder $folder }
})
$outputFormat.Add_SelectionChanged({ if (!$script:restoring) { Clear-OutputDetails } })
foreach ($box in $inputBox, $outputBox) {
    $box.Add_TextChanged({
        if (!$script:restoring) {
            $folderTimer.Stop()
            if (!(Test-FolderEditsApplied)) { $folderTimer.Start() }
            Update-Buttons
        }
    })
    $box.Add_PreviewKeyDown({
        param($sender, $eventArgs)
        if ($eventArgs.Key -eq 'Enter') {
            $eventArgs.Handled = $true
            Apply-FolderEdit $sender
        }
    })
    $box.Add_LostKeyboardFocus({ param($sender, $eventArgs) Apply-FolderEdit $sender })
}
$overwriteBox.Add_Checked({
    $overwriteHint.Text = 'Tệp cùng định dạng và trùng tên sẽ được thay sau khi lưu xong bản mới.'
    $overwriteHint.Foreground = $window.FindResource('Warning')
    Update-Plan
})
$overwriteBox.Add_Unchecked({
    $overwriteHint.Text = 'Tệp cùng định dạng đã có sẽ được bỏ qua.'
    $overwriteHint.Foreground = $window.FindResource('SecondaryInk')
    Update-Plan
})
$chooseReference.Add_Click({
    $file = Select-ReferenceFile
    if (!$file -or $file -eq $referenceBox.Text) { return }
    $referenceBox.Text = $file
    if ($file -eq $defaultReferencePath) {
        $referenceWords.Text = $defaultReferenceText
        Set-Status 'Đã chọn giọng mẫu mặc định.'
    } else {
        $referenceWords.Clear()
        Set-Status 'Nhập đúng lời nói trong tệp giọng mẫu vừa chọn.'
        [void]$referenceWords.Focus()
    }
    Schedule-Scan
})
$chooseClone.Add_Click({
    $file = Select-ReferenceFile $cloneBox.Text
    if ($file) {
        $cloneBox.Text = $file
        Update-Buttons
        Schedule-Scan
    }
})
$cleanSample.Add_Click({
    $picker = New-Object Microsoft.Win32.SaveFileDialog -Property @{
        Title = 'Lưu bản lọc nhiễu'; Filter = 'WAV (*.wav)|*.wav'
        FileName = [IO.Path]::GetFileNameWithoutExtension($cloneBox.Text) + '-clean.wav'
    }
    if (!$picker.ShowDialog($window)) { return }
    if ($picker.FileName -eq $cloneBox.Text) { Set-Status 'Hãy chọn tên khác để giữ bản gốc.' 'Warning'; return }
    Launch-Worker 'clean' @{ source = $cloneBox.Text; target = $picker.FileName; voice = @{ engine = 'vieneu'; backend = $backendBox.SelectedValue } }
})
$saveProfile.Add_Click({
    $name = $voiceProfile.Text.Trim()
    if (!$name) {
        Set-Status 'Nhập tên hồ sơ giọng trước khi lưu.' 'Warning'
        [void]$voiceProfile.Focus()
        return
    }
    try { $voice = Read-Voice } catch { Set-Status $_.Exception.Message 'Danger'; return }
    if ($voice.engine -ne 'vieneu' -and (![IO.File]::Exists($voice.reference_path) -or !$voice.reference_text.Trim())) {
        Set-Status 'Chọn tệp giọng mẫu và nhập lời mẫu trước khi lưu hồ sơ.' 'Warning'
        return
    }
    $script:profiles[$name] = $voice
    $voiceProfile.ItemsSource = @($script:profiles.Keys | Sort-Object)
    $voiceProfile.Text = $name
    Save-Preferences
    Update-Buttons
    Set-Status "Đã lưu hồ sơ `"$name`"."
})
$voiceProfile.Add_SelectionChanged({
    $name = [string]$voiceProfile.SelectedItem
    if (!$script:restoring -and $name -and $script:profiles.ContainsKey($name)) {
        Apply-Voice $script:profiles[$name]
        Schedule-Scan
    }
    Update-Buttons
})
$profileTextProperty = [ComponentModel.DependencyPropertyDescriptor]::FromProperty(
    [Windows.Controls.ComboBox]::TextProperty, [Windows.Controls.ComboBox])
$profileTextChanged = [EventHandler]{
    if (!$script:restoring) { Update-Buttons }
}
$profileTextProperty.AddValueChanged($voiceProfile, $profileTextChanged)
$window.Add_Closed({ $profileTextProperty.RemoveValueChanged($voiceProfile, $profileTextChanged) })
foreach ($field in $engineBox, $voiceMode, $backendBox, $presetBox) {
    $field.Add_SelectionChanged({ Update-VoicePanel })
}
foreach ($field in $dialogueBox, $denoiseBox) {
    $field.Add_Checked({ Update-VoicePanel })
    $field.Add_Unchecked({ Update-VoicePanel })
}
foreach ($field in $referenceWords, $speedBox, $paragraphPauseBox, $chunkPauseBox, $temperatureBox, $topKBox, $topPBox, $penaltyBox, $batchSizeBox, $pronunciationBox) {
    $field.Add_TextChanged({ if (!$script:restoring) { Schedule-Scan } })
}
$queueData.Add_ColumnChanged({
    param($sender, $eventArgs)
    if (!$script:buildingQueue -and $eventArgs.Column.ColumnName -eq 'Checked') {
        Update-Plan
        Update-Buttons
    }
})
$searchBox.Add_TextChanged({ Update-Filter })
$queueFilter.Add_SelectionChanged({ Update-Filter })
$queue.Add_SelectionChanged({
    if ($script:buildingQueue) { return }
    $selected = $queue.SelectedItem
    if (!$script:playing) { $audioInfo.Text = if ($selected -and $selected['Seconds']) { Format-Duration $selected['Seconds'] } else { '' } }
    Update-Buttons
})
$queue.Add_MouseDoubleClick({ Show-FileDetails })
$queue.Add_PreviewKeyDown({
    param($sender, $eventArgs)
    if (!$queue.SelectedItem) { return }
    if ($eventArgs.Key -eq 'Enter') { $eventArgs.Handled = $true; Show-FileDetails }
    if ($eventArgs.Key -eq 'Space' -and $queue.Tag -and $eventArgs.OriginalSource -isnot [Windows.Controls.CheckBox]) {
        $eventArgs.Handled = $true
        $queue.SelectedItem['Checked'] = !$queue.SelectedItem['Checked']
    }
})
$selectVisible.Add_Click({ Set-Selection @($queue.Items) $true })
$clearSelection.Add_Click({ Set-Selection @() $false $true })
$selectOld.Add_Click({
    Set-Selection $queueData.Select("Asset = 'old'") $true $true
    if (!$overwriteBox.IsChecked) { Set-Status 'Đã chọn tệp cũ. Bật ghi đè để tạo lại trong cùng thư mục.' 'Warning' }
})
$openOutput.Add_Click({ Invoke-Item -LiteralPath $script:outputFolder })
$fileDetails.Add_Click({ Show-FileDetails })
$playOutput.Add_Click({ if ($queue.SelectedItem) { Play-Audio $queue.SelectedItem['Target'] $queue.SelectedItem['Seconds'] } })
$stopAudio.Add_Click({ Close-Audio })
$locateOutput.Add_Click({
    if ($queue.SelectedItem -and [IO.File]::Exists($queue.SelectedItem['Target'])) {
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"' + $queue.SelectedItem['Target'] + '"')
    }
})
$player.Add_MediaEnded({ Close-Audio })
$player.Add_MediaOpened({
    if ($player.NaturalDuration.HasTimeSpan) { $audioInfo.Text = Format-Duration $player.NaturalDuration.TimeSpan.TotalSeconds }
})
$player.Add_MediaFailed({
    param($sender, $eventArgs)
    Close-Audio
    Set-Status "Không phát được tệp âm thanh. $($eventArgs.ErrorException.Message)" 'Danger'
})
function Launch-Worker($mode, $request) {
    if ($script:worker) { return }
    $runtime = $python
    $jobVoice = if ($mode -eq 'resume') { $script:resume.voice } else { $request.voice }
    if ($jobVoice.engine -eq 'vieneu') {
        $runtime = $vieNeuPython
        if ($hasPortable -and ($mode -eq 'inspect' -or $jobVoice.backend -in 'cpu', 'int8')) {
            $runtime = $portablePython
        }
    }
    if ($mode -in 'inspect', 'decode-sample' -and ![IO.File]::Exists($runtime)) {
        $runtime = if ([IO.File]::Exists($python)) { $python } else { $vieNeuPython }
    }
    if (![IO.File]::Exists($runtime)) {
        $setup = if ($runtime -eq $python) { 'setup.ps1' } else { 'setup-vieneu.ps1' }
        Set-Status "Không tìm thấy Python. Chạy $setup rồi mở lại ứng dụng." 'Danger'
        return
    }
    $script:mode = $mode
    $script:isProfilePreview = $request.profile -eq $true
    $script:failure = ''
    $script:previewResult = $null
    $script:workerVersion = $script:scanVersion
    $script:cancelPath = Join-Path ([IO.Path]::GetTempPath()) ("f5-" + [guid]::NewGuid() + ".stop")
    $script:pausePath = "$script:cancelPath.pause"
    $request.mode = $mode
    $request.cancel = $script:cancelPath
    $request.pause = $script:pausePath
    $info = New-Object Diagnostics.ProcessStartInfo -Property @{
        FileName = $runtime
        Arguments = '-B -u "' + $workerScript + '"'
        WorkingDirectory = $PSScriptRoot
        UseShellExecute = $false
        CreateNoWindow = $true
        RedirectStandardInput = $true
        RedirectStandardOutput = $true
        RedirectStandardError = $true
        StandardOutputEncoding = [Text.Encoding]::UTF8
        StandardErrorEncoding = [Text.Encoding]::UTF8
    }
    $info.EnvironmentVariables['PYTHONUTF8'] = '1'
    try {
        $json = $request | ConvertTo-Json -Compress -Depth 6
        $script:worker = [Diagnostics.Process]::Start($info)
        $script:stderr = $script:worker.StandardError.ReadToEndAsync()
        $script:line = $script:worker.StandardOutput.ReadLineAsync()
        $script:worker.StandardInput.WriteLine([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)))
        $script:worker.StandardInput.Close()
        $timer.Start()
    } catch {
        if ($script:worker) {
            $script:worker.StandardInput.Close()
            $script:worker.Dispose()
            $script:worker = $null
        }
        $script:afterScan = $false
        Set-Status "Không khởi động được F5-TTS. $($_.Exception.Message)" 'Danger'
    }
    Update-Buttons
}

function Start-Scan {
    if ($script:worker -or !$script:outputFolder) { return }
    $scanTimer.Stop()
    $script:scanValidation = ''
    try { $voice = Read-Voice } catch {
        $script:scanValidation = $_.Exception.Message
        $voice = @{reference_path = $referenceBox.Text; reference_text = $referenceWords.Text; speed = 0}
    }
    Launch-Worker 'inspect' @{
        output = $script:outputFolder
        output_format = (Get-OutputFormat)
        voice = $voice
        files = @($queueData.Rows | ForEach-Object { $_['SourcePath'] })
    }
}

function Apply-Snapshot($message) {
    if ($script:workerVersion -ne $script:scanVersion) { return }
    $format = (Get-OutputFormat).ToUpperInvariant()
    $script:buildingQueue = $true
    $queueData.BeginLoadData()
    try {
        foreach ($file in $message.items) {
            $row = $script:rowsBySource[$file.source]
            if ($null -eq $row) { continue }
            $row['Asset'] = $file.asset
            $row['Target'] = $file.target
            $row['Seconds'] = [string]$file.seconds
            $row['Issue'] = [string]$file.issue
            $row['Detail'] = (@($file.issue, $file.error) | Where-Object { $_ }) -join "`n"
            $row['VoiceInfo'] = ''
            if ($file.voice) {
                $name = Get-VoiceLabel $file.voice
                $row['VoiceInfo'] = "$name`nTốc độ $($file.voice.speed)× · Nghỉ giữa đoạn $($file.voice.paragraph_pause) giây · Nghỉ khi chia $($file.voice.chunk_pause) giây"
                if ($file.voice.engine -eq 'vieneu') {
                    $row['VoiceInfo'] += "`n48 kHz · Nhiệt độ $($file.voice.temperature) · Top K $($file.voice.top_k) · Top P $($file.voice.top_p) · Chống lặp $($file.voice.repetition_penalty)"
                }
            } elseif ($file.asset -eq 'unknown') {
                $row['VoiceInfo'] = 'Tệp có sẵn chưa có thông tin cấu hình trong ứng dụng.'
            }
            if ($file.issue -or $file.error) {
                $row['State'] = 'error'
                $row['Status'] = 'Lỗi'
            } elseif ($row['State'] -ne 'saved' -or $file.asset -ne 'current') {
                $row['State'] = if ($file.asset -eq 'current') { 'saved' } elseif ($file.asset -eq 'old') { 'stopped' } else { 'pending' }
                $row['Status'] = @{
                    missing = "Chưa có $format"; current = 'Đúng cấu hình'; old = 'Cấu hình cũ'
                    unknown = 'Chưa rõ cấu hình'; known = "Đã có $format"
                }[$file.asset]
            }
        }
    } finally {
        $queueData.EndLoadData()
        $script:buildingQueue = $false
    }
    $script:checkedVersion = $script:scanVersion
    $script:scanError = if ($script:scanValidation) { $script:scanValidation } else { $message.error }
    Set-Resume $message.resume
    Update-Plan
    Update-Filter
}

function Start-Selected {
    if (!(Test-FolderEditsApplied)) { return }
    if ($script:checkedVersion -ne $script:scanVersion) {
        $script:afterScan = $true
        Set-Status 'Đang kiểm tra tệp trước khi tạo âm thanh…'
        Start-Scan
        return
    }
    if ($script:scanError) { Set-Status $script:scanError 'Danger'; return }
    $rows = @(Get-CheckedRows)
    if (!$rows.Count) { return }
    try { $voice = Read-Voice } catch { Set-Status $_.Exception.Message 'Danger'; return }
    Save-Preferences
    Close-Audio
    foreach ($row in $rows) {
        $row['Status'] = 'Chờ xử lý'
        $row['State'] = 'pending'
        $row['Detail'] = ''
    }
    Set-Status 'Đang khởi động mô hình…'
    Launch-Worker 'start' @{
        output = $script:outputFolder; files = @($rows | ForEach-Object { $_['SourcePath'] })
        voice = $voice; overwrite = [bool]$overwriteBox.IsChecked; output_format = (Get-OutputFormat)
    }
}

function Request-Stop {
    if (!$stop.IsEnabled) { return }
    try {
        [IO.File]::WriteAllBytes($script:cancelPath, [byte[]]@())
        Set-Status 'Đang dừng sau đoạn đang xử lý…'
        Update-Buttons
    } catch { Set-Status "Không gửi được yêu cầu dừng. $($_.Exception.Message)" 'Danger' }
}

function Receive-Progress($message) {
    switch ($message.event) {
        'snapshot' { Apply-Snapshot $message }
        'started' {
            $script:counts = @{ saved = [int]$message.saved; skipped = [int]$message.skipped; error = [int]$message.error; replaced = 0 }
            $progress.Maximum = [Math]::Max(1, $message.total)
            $progress.Value = $message.saved + $message.skipped + $message.error
        }
        'loading' {
            if ($stop.IsEnabled) { Set-Status "Đang nạp mô hình $($message.model)…" }
        }
        'ready' {
            if ($engineBox.SelectedValue -eq 'vieneu' -and !$script:isProfilePreview) {
                $engineInfo.Text = "VieNeu-TTS v3 Turbo · 48 kHz · $($message.device)"
            }
            if ($stop.IsEnabled) { Set-Status "Đang xử lý bằng $($message.device)…" }
        }
        'cleaned' { $script:previewResult = $message }
        'streamed' { $script:previewResult = $message }
        'paused' {
            if ($message.paused -and $stop.IsEnabled) { Set-Status 'Đã tạm dừng. Bấm Tiếp tục để đọc phần còn lại.' }
        }
        'progress' {
            $row = $script:rowsBySource[$message.source]
            if ($null -ne $row) {
                $row['State'] = 'working'
                $row['Status'] = "Đang đọc $($message.chunk)/$($message.total)"
            }
            if ($stop.IsEnabled) {
                $eta = if ($message.eta -gt 0) { "  ·  Còn khoảng $(Format-Duration $message.eta)" } else { '' }
                Set-Status "$( [IO.Path]::GetFileName($message.source) )  ·  $([int]$progress.Value)/$([int]$progress.Maximum) đã xử lý$eta"
            }
        }
        'encoding' {
            $row = $script:rowsBySource[$message.source]
            if ($null -ne $row) { $row['Status'] = 'Đang nén M4A' }
            if ($stop.IsEnabled) {
                Set-Status "Đang nén $([IO.Path]::GetFileName($message.target)) sang AAC 48 kbps…"
            }
        }
        'result' {
            $row = $script:rowsBySource[$message.source]
            if ($null -ne $row) {
                $row['State'] = $message.status
                $row['Status'] = @{
                    saved = 'Đã lưu'; skipped = 'Tệp đã có'; error = 'Lỗi'; stopped = 'Đã dừng'
                }[$message.status]
                if ($message.replaced) { $row['Status'] = 'Đã ghi đè' }
                if ($message.message) { $row['Detail'] = $message.message }
                if ($message.status -eq 'saved') {
                    $row['Seconds'] = [string]$message.seconds
                }
                if ($message.status -in 'saved', 'skipped') { $row['Target'] = $message.target }
            }
            if ($message.replaced) { $script:counts.replaced++ }
            if ($message.status -ne 'stopped') {
                $script:counts[$message.status]++
                $progress.Value++
            }
            Update-Buttons
        }
        'done' {
            Set-Resume $message.resume
            $prefix = if ($message.stopped) { 'Đã dừng' } else { 'Hoàn tất' }
            $replacement = if ($script:counts.replaced) { "  ·  Ghi đè $($script:counts.replaced)" } else { '' }
            Set-Status "$prefix  ·  Đã lưu $($script:counts.saved)$replacement  ·  Bỏ qua $($script:counts.skipped)  ·  Lỗi $($script:counts.error)"
        }
        'preview' { $script:previewResult = $message }
        'fatal' { $script:failure = $message.message }
    }
}

function Complete-Worker {
    $timer.Stop()
    $mode = $script:mode
    $failed = $script:worker.ExitCode -ne 0
    if ($failed) {
        if (!$script:failure) { $script:failure = $script:stderr.GetAwaiter().GetResult().Trim() }
        if (!$script:failure) { $script:failure = "Mã thoát $($script:worker.ExitCode)" }
        $script:afterScan = $false
        Set-Status $script:failure 'Danger'
    }
    $script:worker.Dispose()
    $script:worker = $null
    [IO.File]::Delete($script:cancelPath)
    [IO.File]::Delete($script:pausePath)
    $pauseBatch.Content = 'Tạm dừng'
    Update-Buttons
    if ($script:closing) { $window.Close(); return }
    if ($mode -in 'preview', 'decode-sample' -and !$failed) {
        $decodedSample = $mode -eq 'decode-sample'
        if ($script:previewResult.event -eq 'streamed') {
            Set-Status 'Đã phát xong bản nghe trực tiếp.'
        } elseif ($script:previewResult) {
            Set-Status $(if ($decodedSample) { 'Tệp giọng mẫu đã mở.' } else { 'Đã tạo bản nghe thử.' })
            Play-Audio $script:previewResult.target $script:previewResult.seconds -SavedProfile:($decodedSample -or $script:isProfilePreview)
        } else {
            Set-Status $(if ($decodedSample) { 'Đã dừng mở tệp giọng mẫu.' } else { 'Đã dừng tạo bản nghe thử.' })
        }
    } elseif ($mode -eq 'clean' -and !$failed) {
        if ($script:previewResult) { Set-Status "Đã lưu bản lọc nhiễu tại $($script:previewResult.target)" }
        else { Set-Status 'Đã dừng lọc nhiễu.' }
    } elseif ($mode -in 'start', 'resume') {
        Schedule-Scan
    } elseif ($mode -eq 'inspect' -and $script:afterScan) {
        $script:afterScan = $false
        Start-Selected
    }
}

$start.Add_Click({ Start-Selected })
$preflight.Add_Click({ Start-Scan })
$resumeBatch.Add_Click({
    if (!$script:resume) { return }
    $resume = $script:resume
    Apply-Voice $resume.voice
    if ($resume.output_format -in 'wav', 'm4a') { $outputFormat.SelectedValue = $resume.output_format }
    Save-Preferences
    Close-Audio
    Set-Status 'Đang mở lại lượt chạy với cấu hình đã lưu…'
    Launch-Worker 'resume' @{ output = $script:outputFolder; batch = $resume.id }
})
$retryErrors.Add_Click({
    $rows = $queueData.Select("State = 'error'")
    if (!$rows.Length) { return }
    Set-Selection $rows $true $true
    Start-Selected
})
function Start-Preview([bool]$live) {
    try { $voice = Read-Voice } catch { Set-Status $_.Exception.Message 'Danger'; return }
    $source = if ($queue.SelectedItem) { $queue.SelectedItem['SourcePath'] }
    if (!$previewWords.Text.Trim() -and !$source) {
        Set-Status 'Hãy nhập nội dung nghe thử hoặc chọn một chương.' 'Warning'
        return
    }
    Close-Audio
    Set-Status 'Đang tạo bản nghe thử…'
    Launch-Worker 'preview' @{ text = $previewWords.Text; source = $source; target = $previewPath; voice = $voice; stream = $live }
}
$preview.Add_Click({ Start-Preview $false })
$streamPreview.Add_Click({ Start-Preview $true })
$previewProfile.Add_Click({
    if ($script:playingProfile) { Close-Audio; return }
    $name = $voiceProfile.Text.Trim()
    if (!$script:profiles.ContainsKey($name)) { return }
    $profileVoice = $script:profiles[$name]
    if ($profileVoice.engine -eq 'vieneu' -and $profileVoice.mode -eq 'preset') {
        Close-Audio
        Launch-Worker 'preview' @{ text = "Xin chào, đây là giọng $($profileVoice.preset)."; target = $previewPath; voice = $profileVoice; profile = $true }
        return
    }
    $path = $script:profiles[$name].reference_path
    if (![IO.File]::Exists($path)) {
        Set-Status "Không tìm thấy tệp giọng mẫu của hồ sơ $name." 'Danger'
        return
    }
    if ([IO.Path]::GetExtension($path) -eq '.ogg') {
        Close-Audio
        Set-Status "Đang mở tệp giọng mẫu của hồ sơ $name…"
        Launch-Worker 'decode-sample' @{ source = $path; target = $previewPath }
        return
    }
    Set-Status "Tệp giọng mẫu của hồ sơ $name."
    Play-Audio $path $null -SavedProfile
})
$stop.Add_Click({ Request-Stop })
$pauseBatch.Add_Click({
    try {
        if ([IO.File]::Exists($script:pausePath)) {
            [IO.File]::Delete($script:pausePath)
            $pauseBatch.Content = 'Tạm dừng'
            Set-Status 'Đang tiếp tục…'
        } else {
            [IO.File]::WriteAllBytes($script:pausePath, [byte[]]@())
            $pauseBatch.Content = 'Tiếp tục'
            Set-Status 'Sẽ tạm dừng sau đoạn đang xử lý…'
        }
    } catch { Set-Status $_.Exception.Message 'Danger' }
})
$scanTimer.Add_Tick({ Start-Scan })
$saveTimer.Add_Tick({ Save-Preferences })
$folderTimer.Add_Tick({
    $folderTimer.Stop()
    Apply-FolderEdit $outputBox
    Apply-FolderEdit $inputBox
})
$timer.Add_Tick({
    for ($i = 0; $i -lt 64 -and $script:line.IsCompleted; $i++) {
        $receivedLine = $script:line.GetAwaiter().GetResult()
        if ($null -eq $receivedLine) {
            if ($script:worker.HasExited -and $script:stderr.IsCompleted) { Complete-Worker }
            break
        }
        Receive-Progress ($receivedLine | ConvertFrom-Json)
        $script:line = $script:worker.StandardOutput.ReadLineAsync()
    }
})

$window.Add_Closing({
    param($sender, $eventArgs)
    Save-Preferences
    $scanTimer.Stop()
    $folderTimer.Stop()
    if ($script:worker) {
        $eventArgs.Cancel = $true
        $script:closing = $true
        $script:afterScan = $false
        Request-Stop
    } else {
        $player.Close()
        [IO.File]::Delete($previewPath)
    }
})

if (![IO.File]::Exists($python) -and $presetBox.Items.Count) {
    $engineBox.SelectedValue = 'vieneu'
}
if ([IO.File]::Exists($preferencesPath)) {
    try {
        $settings = [IO.File]::ReadAllText($preferencesPath) | ConvertFrom-Json
        foreach ($property in $settings.profiles.PSObject.Properties) { $script:profiles[$property.Name] = $property.Value }
        $voiceProfile.ItemsSource = @($script:profiles.Keys | Sort-Object)
        $voiceProfile.Text = $settings.profile
        if ($settings.fields) { Apply-Voice $settings.fields }
        if ($settings.vieneu) { Set-VieNeuFields $settings.vieneu }
        if ($settings.engine -eq 'vieneu' -or (![IO.File]::Exists($python) -and $presetBox.Items.Count)) {
            $engineBox.SelectedValue = 'vieneu'
        }
        $script:customOutput = [bool]$settings.customOutput
        $script:outputFolder = [string]$settings.output
        $outputBox.Text = $script:outputFolder
        if ($settings.outputFormat -in 'wav', 'm4a') { $outputFormat.SelectedValue = $settings.outputFormat }
        if ([IO.Directory]::Exists($settings.input)) { Set-Queue $settings.input }
    } catch {
        Set-Status "Không đọc được thiết lập đã lưu. $($_.Exception.Message)" 'Warning'
    }
}
if (!$hasFFmpeg) {
    $outputFormat.SelectedValue = 'wav'
    $outputFormat.Items[0].IsEnabled = $false
    $outputFormat.ToolTip = 'Cài FFmpeg để xuất M4A và chỉnh tốc độ.'
}
Update-VoicePanel
$script:restoring = $false
if ($script:outputFolder) { Schedule-Scan }
Update-Buttons
Update-Layout $window.Width
if (!$NoShow) { [void]$window.ShowDialog() }
