$ErrorActionPreference = 'Stop'
$oldDir = $env:F5_TTS_STATE_DIR
$testDir = Join-Path $PSScriptRoot ("output\ui-test-" + [guid]::NewGuid())
$env:F5_TTS_STATE_DIR = $testDir

function Assert-Ui($condition, $description) {
    if (!$condition) { throw "UI check failed: $description" }
}

function Wait-ForWorker {
    $deadline = [DateTime]::UtcNow.AddMinutes(3)
    while ($script:worker) {
        if ([DateTime]::UtcNow -gt $deadline) { Request-Stop; throw 'Worker timeout' }
        [Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 50
    }
    Assert-Ui (!$script:failure) $script:failure
}

try {
    . "$PSScriptRoot\batch_ui.ps1" -NoShow
    $window.ShowInTaskbar = $false
    $window.Opacity = 0
    $window.ShowActivated = $false
    $window.Show()
    $window.UpdateLayout()
    $initial = if ([IO.File]::Exists($python)) { 'f5' } else { 'vieneu' }
    Assert-Ui ($engineBox.SelectedValue -eq $initial) 'Default engine'
    $engineBox.SelectedValue = 'f5'
    $original = Read-Voice
    $engineBox.SelectedIndex = 1
    Assert-Ui ($presetBox.Items.Count -eq 25 -and $presetBox.SelectedValue -eq 'Hải Đăng') 'SDK preset catalog'
    Assert-Ui ($f5Panel.Visibility -eq 'Collapsed' -and $wavOption.Content -match '48 kHz') '48 kHz panel'
    $backendBox.SelectedValue = 'cpu'
    $presetBox.SelectedValue = 'Mai Anh'
    $temperatureBox.Text = '0,85'
    $dialogueBox.IsChecked = $true
    $voiceProfile.Text = 'Thử nghiệm'
    $saveProfile.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    $profile = $script:profiles['Thử nghiệm']
    Assert-Ui ($profile.temperature -eq 0.85 -and $profile.dialogue -and !$profile.reference_path) 'Profile'
    Apply-Voice $original
    Assert-Ui ((Read-Voice).reference_text -eq $defaultReferenceText -and $f5Panel.IsVisible) 'Old F5 profile'
    Apply-Voice $profile
    Assert-Ui ($presetBox.IsVisible -and $presetBox.SelectedValue -eq 'Mai Anh') 'Restore preset'
    $previewWords.Text = 'Đây là bản nghe thử trực tiếp.'
    if (Get-Command ffplay.exe -ErrorAction SilentlyContinue) {
        $env:SDL_AUDIODRIVER = 'dummy'
        Start-Preview $true
        Wait-ForWorker
        Assert-Ui ($script:previewResult.event -eq 'streamed') 'Streaming'
    }
    if (!$hasFFmpeg) { Assert-Ui ($outputFormat.SelectedValue -eq 'wav') 'Offline WAV default' }
    $storyDir = Join-Path $testDir 'stories'
    [void][IO.Directory]::CreateDirectory($storyDir)
    [IO.File]::WriteAllText((Join-Path $storyDir 'Chương 1.txt'), 'Đây là bản kiểm tra tiếng Việt.')
    $outputFormat.SelectedValue = 'wav'
    Set-Queue $storyDir
    Start-Scan
    Wait-ForWorker
    Assert-Ui (!$script:scanError) $script:scanError
    Start-Selected
    Request-Stop
    Wait-ForWorker
    Assert-Ui ($script:resume.voice.preset -eq 'Mai Anh') 'Interrupted batch'
    Apply-Voice $original
    $resumeBatch.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    Wait-ForWorker
    Start-Scan
    Wait-ForWorker
    Assert-Ui ($queueData.Rows[0]['Asset'] -eq 'current') $queueData.Rows[0]['Detail']
    $voiceMode.SelectedValue = 'clone'
    $cloneBox.Text = $queueData.Rows[0]['Target']
    $clone = Read-Voice
    Assert-Ui ($clone.denoise -and !$clone.reference_text -and !$clone.preset) 'Clone without transcript'
    Apply-Voice $profile
    Save-Preferences
    $saved = [IO.File]::ReadAllText($preferencesPath) | ConvertFrom-Json
    Assert-Ui ($saved.engine -eq 'vieneu' -and $saved.vieneu.preset -eq 'Mai Anh') 'Preferences'
    Write-Output "UI OK: $testDir"
} finally {
    if ($window) { $window.Close() }
    $env:F5_TTS_STATE_DIR = $oldDir
}
