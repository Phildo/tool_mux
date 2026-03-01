param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'config.txt')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

if (-not ('ToolMuxControls.MessageEnterDataGridView' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Windows.Forms;

namespace ToolMuxControls
{
    public class MessageEnterDataGridView : DataGridView
    {
        public event EventHandler MessageEnterPressed;

        private bool IsMessageCellFocused()
        {
            if (this.CurrentCell == null || this.CurrentCell.OwningColumn == null)
            {
                return false;
            }

            return string.Equals(this.CurrentCell.OwningColumn.Name, "Message", StringComparison.OrdinalIgnoreCase);
        }

        private bool TryHandleEnterKey(Keys keyData)
        {
            if ((keyData & Keys.KeyCode) != Keys.Enter || !IsMessageCellFocused())
            {
                return false;
            }

            if (MessageEnterPressed != null)
            {
                MessageEnterPressed(this, EventArgs.Empty);
            }
            return true;
        }

        protected override bool ProcessDialogKey(Keys keyData)
        {
            if (TryHandleEnterKey(keyData))
            {
                return true;
            }

            return base.ProcessDialogKey(keyData);
        }

        protected override bool ProcessDataGridViewKey(KeyEventArgs e)
        {
            if (e != null && TryHandleEnterKey(e.KeyData))
            {
                return true;
            }

            return base.ProcessDataGridViewKey(e);
        }
    }
}
"@ -ReferencedAssemblies @('System.Windows.Forms.dll', 'System.Drawing.dll')
}

$script:DirtyStatusPollTimer = $null
$script:DirtyStatusProcessInfos = @()
$script:DirtyStatusGrid = $null
$script:ToolMuxName = 'tool_mux'
$script:ToolMuxDirectory = $PSScriptRoot
$script:ToolsDirectory = Join-Path $PSScriptRoot 'tools'
$script:ToolTemplateDirectory = Join-Path $PSScriptRoot 'tool_template'

function Load-Config {
    param([string]$Path)

    $config = [ordered]@{
        AgentCmd = 'codex --yolo'
    }

    if (-not (Test-Path -LiteralPath $Path)) {
        return $config
    }

    foreach ($rawLine in Get-Content -LiteralPath $Path -ErrorAction Stop) {
        $line = $rawLine.Trim()

        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('#')) {
            continue
        }

        $parts = $line.Split('=', 2)
        if ($parts.Count -ne 2) {
            continue
        }

        $key = $parts[0].Trim().ToUpperInvariant()
        $value = $parts[1].Trim()

        switch ($key) {
            'AGENT_CMD' { $config.AgentCmd = $value }
        }
    }

    return $config
}

function Save-Config {
    param(
        [string]$Path,
        [string]$AgentCmd
    )

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# tool_mux config')
    $lines.Add('AGENT_CMD=' + $AgentCmd)

    Set-Content -LiteralPath $Path -Value $lines -Encoding UTF8
}

function Ensure-ToolStructure {
    foreach ($path in @($script:ToolsDirectory, $script:ToolTemplateDirectory)) {
        if (-not (Test-Path -LiteralPath $path -PathType Container)) {
            New-Item -ItemType Directory -Path $path -Force | Out-Null
        }
    }
}

function Get-ResolvedPathOrNull {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $null
    }

    try {
        return (Resolve-Path -LiteralPath $Path -ErrorAction Stop).Path
    }
    catch {
        return $null
    }
}

function Test-IsManagedToolDirectory {
    param([string]$Directory)

    $resolvedDirectory = Get-ResolvedPathOrNull -Path $Directory
    $resolvedToolsDirectory = Get-ResolvedPathOrNull -Path $script:ToolsDirectory
    if ([string]::IsNullOrWhiteSpace($resolvedDirectory) -or [string]::IsNullOrWhiteSpace($resolvedToolsDirectory)) {
        return $false
    }

    $normalizedTools = $resolvedToolsDirectory.TrimEnd('\')
    $expectedPrefix = $normalizedTools + '\'
    return $resolvedDirectory.StartsWith($expectedPrefix, [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-ToolEntriesFromFilesystem {
    Ensure-ToolStructure

    $entries = New-Object System.Collections.Generic.List[object]
    $entries.Add([pscustomobject]@{
        Name = $script:ToolMuxName
        Path = $script:ToolMuxDirectory
        RowType = 'Core'
    })

    $toolFolders = Get-ChildItem -LiteralPath $script:ToolsDirectory -Directory -ErrorAction SilentlyContinue |
        Sort-Object -Property Name
    foreach ($toolFolder in $toolFolders) {
        $entries.Add([pscustomobject]@{
            Name = $toolFolder.Name
            Path = $toolFolder.FullName
            RowType = 'Tool'
        })
    }

    return $entries.ToArray()
}

function Start-CmdInDirectory {
    param(
        [string]$Directory,
        [string]$Command
    )

    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        [System.Windows.Forms.MessageBox]::Show("Directory not found: $Directory", 'tool_mux', 'OK', 'Error') | Out-Null
        return
    }

    $args = "/K cd /d `"$Directory`""
    if (-not [string]::IsNullOrWhiteSpace($Command)) {
        $args += " && $Command"
    }

    Start-Process -FilePath 'cmd.exe' -ArgumentList $args | Out-Null
}

function Start-GitCommitInDirectory {
    param(
        [string]$Directory,
        [string]$Message
    )

    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        [System.Windows.Forms.MessageBox]::Show("Directory not found: $Directory", 'tool_mux', 'OK', 'Error') | Out-Null
        return $false
    }

    if ([string]::IsNullOrWhiteSpace($Message)) {
        [System.Windows.Forms.MessageBox]::Show('Enter a commit message first.', 'tool_mux', 'OK', 'Warning') | Out-Null
        return $false
    }

    $safeMessage = $Message.Trim().Replace('"', "'")
    $command = "git add . && git commit -m `"$safeMessage`""

    try {
        Start-Process -FilePath 'cmd.exe' -ArgumentList "/c $command" -WorkingDirectory $Directory | Out-Null
        return $true
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show("Failed to run git command in '$Directory'.`r`n$($_.Exception.Message)", 'tool_mux', 'OK', 'Error') | Out-Null
        return $false
    }
}

function Test-GitWorkingTreeClean {
    param(
        [string]$Directory,
        [switch]$Silent
    )

    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        if (-not $Silent) {
            [System.Windows.Forms.MessageBox]::Show("Directory not found: $Directory", 'tool_mux', 'OK', 'Error') | Out-Null
        }
        return $null
    }

    try {
        $statusOutput = & git -C $Directory status --porcelain 2>&1
        $exitCode = $LASTEXITCODE
        if ($exitCode -ne 0) {
            $details = ($statusOutput | Out-String).Trim()
            if ([string]::IsNullOrWhiteSpace($details)) {
                $details = 'Unknown git error.'
            }

            throw "git status failed in '$Directory' with exit code $exitCode.`r`n$details"
        }

        $joinedOutput = if ($statusOutput -is [System.Array]) {
            ($statusOutput -join [Environment]::NewLine)
        }
        else {
            [string]$statusOutput
        }

        return [string]::IsNullOrWhiteSpace($joinedOutput)
    }
    catch {
        if (-not $Silent) {
            [System.Windows.Forms.MessageBox]::Show("Failed to run git status in '$Directory'.`r`n$($_.Exception.Message)", 'tool_mux', 'OK', 'Error') | Out-Null
        }
        return $null
    }
}

function Set-DirtyCellState {
    param(
        [System.Windows.Forms.DataGridViewRow]$Row,
        [ValidateSet('Unknown', 'Clean', 'Dirty')]
        [string]$State = 'Unknown'
    )

    if ($null -eq $Row -or $null -eq $Row.DataGridView -or -not $Row.DataGridView.Columns.Contains('Dirty')) {
        return
    }

    $cell = $Row.Cells['Dirty']
    if ($null -eq $cell) {
        return
    }

    $colorHex = switch ($State) {
        'Clean' { '#2E7D32' }
        'Dirty' { '#C62828' }
        default { '#9E9E9E' }
    }

    $backColor = [System.Drawing.ColorTranslator]::FromHtml($colorHex)
    $cell.Value = '?'
    $cell.Style.BackColor = $backColor
    $cell.Style.ForeColor = [System.Drawing.Color]::White
    $cell.Style.SelectionBackColor = $backColor
    $cell.Style.SelectionForeColor = [System.Drawing.Color]::White
}

function Update-DirtyCellsByDirectory {
    param(
        [System.Windows.Forms.DataGridView]$Grid,
        [string]$Directory,
        [ValidateSet('Unknown', 'Clean', 'Dirty')]
        [string]$State
    )

    if ($null -eq $Grid -or $Grid.IsDisposed -or [string]::IsNullOrWhiteSpace($Directory)) {
        return
    }

    $targetDirectory = $Directory.Trim()
    foreach ($row in $Grid.Rows) {
        if ($row.IsNewRow) {
            continue
        }

        $rowDirectory = [string]$row.Cells['Directory'].Value
        if ([string]::IsNullOrWhiteSpace($rowDirectory)) {
            continue
        }

        if ([string]::Equals($rowDirectory.Trim(), $targetDirectory, [System.StringComparison]::OrdinalIgnoreCase)) {
            Set-DirtyCellState -Row $row -State $State
        }
    }
}

function Start-DirtyStatusProcess {
    param([string]$Directory)

    if ([string]::IsNullOrWhiteSpace($Directory)) {
        return $null
    }

    $targetDirectory = $Directory.Trim()
    if (-not (Test-Path -LiteralPath $targetDirectory -PathType Container)) {
        return $null
    }

    try {
        $escapedDirectory = $targetDirectory.Replace('"', '""')
        $processInfo = New-Object System.Diagnostics.ProcessStartInfo
        $processInfo.FileName = 'cmd.exe'
        $processInfo.Arguments = "/d /c git -C `"$escapedDirectory`" status --porcelain"
        $processInfo.UseShellExecute = $false
        $processInfo.RedirectStandardOutput = $true
        $processInfo.CreateNoWindow = $true

        $process = New-Object System.Diagnostics.Process
        $process.StartInfo = $processInfo
        $null = $process.Start()
        return $process
    }
    catch {
        return $null
    }
}

function Initialize-DirtyStatusPoller {
    param([System.Windows.Forms.DataGridView]$Grid)

    if ($null -eq $Grid -or $Grid.IsDisposed) {
        return
    }

    $script:DirtyStatusGrid = $Grid
    if ($null -ne $script:DirtyStatusPollTimer) {
        return
    }

    $script:DirtyStatusPollTimer = New-Object System.Windows.Forms.Timer
    $script:DirtyStatusPollTimer.Interval = 120
    $script:DirtyStatusPollTimer.Add_Tick({
        try {
            if ($null -eq $script:DirtyStatusGrid -or $script:DirtyStatusGrid.IsDisposed) {
                foreach ($processInfo in $script:DirtyStatusProcessInfos) {
                    $process = $processInfo.Process
                    if ($null -ne $process) {
                        try { if (-not $process.HasExited) { $process.Kill() | Out-Null } } catch {}
                        try { $process.Dispose() } catch {}
                    }
                }
                $script:DirtyStatusProcessInfos = @()
                $script:DirtyStatusPollTimer.Stop()
                return
            }

            if ($script:DirtyStatusProcessInfos.Count -eq 0) {
                $script:DirtyStatusPollTimer.Stop()
                return
            }

            $remaining = @()
            foreach ($processInfo in $script:DirtyStatusProcessInfos) {
                $process = $processInfo.Process
                if ($null -eq $process) {
                    continue
                }

                if (-not $process.HasExited) {
                    $remaining += $processInfo
                    continue
                }

                $state = 'Dirty'
                try {
                    $output = $process.StandardOutput.ReadToEnd()
                    if ($process.ExitCode -eq 0 -and [string]::IsNullOrWhiteSpace($output)) {
                        $state = 'Clean'
                    }
                }
                catch {
                    $state = 'Dirty'
                }
                finally {
                    try { $process.Dispose() } catch {}
                }

                Update-DirtyCellsByDirectory -Grid $script:DirtyStatusGrid -Directory ([string]$processInfo.Directory) -State $state
            }

            $script:DirtyStatusProcessInfos = $remaining
            if ($script:DirtyStatusProcessInfos.Count -eq 0) {
                $script:DirtyStatusPollTimer.Stop()
            }
        }
        catch {
            $script:DirtyStatusPollTimer.Stop()
        }
    })
}

function Start-DirtyStatusRefreshForGrid {
    param([System.Windows.Forms.DataGridView]$Grid)

    if ($null -eq $Grid -or $Grid.IsDisposed -or -not $Grid.Columns.Contains('Dirty')) {
        return
    }

    Initialize-DirtyStatusPoller -Grid $Grid
    $script:DirtyStatusGrid = $Grid
    foreach ($processInfo in $script:DirtyStatusProcessInfos) {
        $process = $processInfo.Process
        if ($null -ne $process) {
            try { if (-not $process.HasExited) { $process.Kill() | Out-Null } } catch {}
            try { $process.Dispose() } catch {}
        }
    }

    $script:DirtyStatusProcessInfos = @()
    if ($null -ne $script:DirtyStatusPollTimer) {
        $script:DirtyStatusPollTimer.Stop()
    }

    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($row in $Grid.Rows) {
        if ($row.IsNewRow) {
            continue
        }

        $directory = [string]$row.Cells['Directory'].Value
        if ([string]::IsNullOrWhiteSpace($directory)) {
            continue
        }

        $normalizedDirectory = $directory.Trim()
        if ($seen.Add($normalizedDirectory)) {
            $process = Start-DirtyStatusProcess -Directory $normalizedDirectory
            if ($null -eq $process) {
                Update-DirtyCellsByDirectory -Grid $Grid -Directory $normalizedDirectory -State 'Dirty'
                continue
            }

            $script:DirtyStatusProcessInfos += [pscustomobject]@{
                Directory = $normalizedDirectory
                Process = $process
            }
        }
    }

    if ($script:DirtyStatusProcessInfos.Count -gt 0 -and $null -ne $script:DirtyStatusPollTimer) {
        $script:DirtyStatusPollTimer.Start()
    }
}

function Open-FolderInExplorer {
    param([string]$Directory)

    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        [System.Windows.Forms.MessageBox]::Show("Directory not found: $Directory", 'tool_mux', 'OK', 'Error') | Out-Null
        return
    }

    try {
        Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$Directory`"" | Out-Null
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show("Failed to open Explorer for '$Directory'.`r`n$($_.Exception.Message)", 'tool_mux', 'OK', 'Error') | Out-Null
    }
}

function Get-BatPath {
    param(
        [string]$Directory,
        [string]$FileName
    )

    if ([string]::IsNullOrWhiteSpace($Directory) -or [string]::IsNullOrWhiteSpace($FileName)) {
        return $null
    }

    $batPath = Join-Path -Path $Directory.Trim() -ChildPath $FileName.Trim()
    if (Test-Path -LiteralPath $batPath -PathType Leaf) {
        return $batPath
    }

    return $null
}

function Get-RunBatPath {
    param([string]$Directory)

    return Get-BatPath -Directory $Directory -FileName 'run.bat'
}

function Start-RunBatInDirectory {
    param([string]$Directory)

    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        [System.Windows.Forms.MessageBox]::Show("Directory not found: $Directory", 'tool_mux', 'OK', 'Error') | Out-Null
        return
    }

    $runBatPath = Get-RunBatPath -Directory $Directory
    if ([string]::IsNullOrWhiteSpace($runBatPath)) {
        [System.Windows.Forms.MessageBox]::Show("run.bat not found in: $Directory", 'tool_mux', 'OK', 'Warning') | Out-Null
        return
    }

    try {
        Start-Process -FilePath 'cmd.exe' -ArgumentList "/c `"`"$runBatPath`"`"" -WorkingDirectory $Directory | Out-Null
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show("Failed to run '$runBatPath'.`r`n$($_.Exception.Message)", 'tool_mux', 'OK', 'Error') | Out-Null
    }
}

function Set-ButtonCellColor {
    param(
        [System.Windows.Forms.DataGridViewCell]$Cell,
        [string]$HexColor,
        [System.Drawing.Color]$TextColor
    )

    if ($null -eq $Cell) {
        return
    }

    $backColor = [System.Drawing.ColorTranslator]::FromHtml($HexColor)
    $Cell.Style.BackColor = $backColor
    $Cell.Style.ForeColor = $TextColor
    $Cell.Style.SelectionBackColor = $backColor
    $Cell.Style.SelectionForeColor = $TextColor
    if ($Cell -is [System.Windows.Forms.DataGridViewButtonCell]) {
        $Cell.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    }
}

function Set-ActionCellBlank {
    param([System.Windows.Forms.DataGridViewCell]$Cell)

    if ($null -eq $Cell) {
        return
    }

    $blank = [System.Drawing.SystemColors]::Window
    $Cell.Value = ''
    $Cell.Style.BackColor = $blank
    $Cell.Style.ForeColor = $blank
    $Cell.Style.SelectionBackColor = $blank
    $Cell.Style.SelectionForeColor = $blank
    if ($Cell -is [System.Windows.Forms.DataGridViewButtonCell]) {
        $Cell.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    }
}

function Set-ToolRowCellValues {
    param(
        [System.Windows.Forms.DataGridViewRow]$Row,
        [string]$Directory,
        [ValidateSet('Core', 'Tool')]
        [string]$RowType
    )

    if ($null -eq $Row -or [string]::IsNullOrWhiteSpace($Directory)) {
        return
    }

    $Row.Cells['AI'].Value = 'AI'
    $Row.Cells['Dirty'].Value = '?'
    $Row.Cells['Cmd'].Value = 'Cmd'
    $Row.Cells['Folder'].Value = 'Folder'
    $Row.Cells['Run'].Value = if (Get-RunBatPath -Directory $Directory) { 'Run' } else { '' }
    $Row.Cells['X'].Value = if ($RowType -eq 'Core') { '' } else { 'x' }
    $Row.Cells['Message'].ReadOnly = $false
    if ($RowType -eq 'Core') {
        Set-ActionCellBlank -Cell $Row.Cells['X']
    }
    else {
        Set-ButtonCellColor -Cell $Row.Cells['X'] -HexColor '#C62828' -TextColor ([System.Drawing.Color]::White)
    }
    Set-DirtyCellState -Row $Row -State 'Unknown'
}

function Set-AddToolRowCellValues {
    param([System.Windows.Forms.DataGridViewRow]$Row)

    if ($null -eq $Row) {
        return
    }

    $Row.Cells['Name'].Value = 'Add Tool'
    $Row.Cells['Directory'].Value = ''
    $Row.Cells['RowType'].Value = 'Add'
    $Row.Cells['Message'].Value = ''
    $Row.Cells['Message'].ReadOnly = $true
    $Row.Cells['X'].Value = '+'

    foreach ($cellName in @('AI', 'Dirty', 'Cmd', 'Folder', 'Run')) {
        Set-ActionCellBlank -Cell $Row.Cells[$cellName]
        $Row.Cells[$cellName].ReadOnly = $true
    }

    $Row.Cells['Message'].Style.BackColor = [System.Drawing.SystemColors]::Window
    $Row.Cells['Message'].Style.SelectionBackColor = [System.Drawing.SystemColors]::Window
    $Row.Cells['Message'].Style.SelectionForeColor = [System.Drawing.SystemColors]::WindowText
    Set-ButtonCellColor -Cell $Row.Cells['X'] -HexColor '#2E7D32' -TextColor ([System.Drawing.Color]::White)
}

function Get-RowTypeAtIndex {
    param(
        [System.Windows.Forms.DataGridView]$Grid,
        [int]$RowIndex
    )

    if ($null -eq $Grid -or $RowIndex -lt 0 -or $RowIndex -ge $Grid.Rows.Count) {
        return ''
    }

    return [string]$Grid.Rows[$RowIndex].Cells['RowType'].Value
}

function Show-NewToolNameDialog {
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = 'Add Tool'
    $dialog.StartPosition = 'CenterParent'
    $dialog.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.Width = 320
    $dialog.Height = 140

    $label = New-Object System.Windows.Forms.Label
    $label.Text = 'Tool name:'
    $label.AutoSize = $true
    $label.Location = New-Object System.Drawing.Point(10, 14)
    $dialog.Controls.Add($label)

    $textBox = New-Object System.Windows.Forms.TextBox
    $textBox.Width = 280
    $textBox.Location = New-Object System.Drawing.Point(10, 34)
    $dialog.Controls.Add($textBox)

    $okButton = New-Object System.Windows.Forms.Button
    $okButton.Text = 'OK'
    $okButton.Width = 80
    $okButton.Location = New-Object System.Drawing.Point(122, 68)
    $okButton.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dialog.Controls.Add($okButton)

    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = 'Cancel'
    $cancelButton.Width = 80
    $cancelButton.Location = New-Object System.Drawing.Point(210, 68)
    $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dialog.Controls.Add($cancelButton)

    $dialog.AcceptButton = $okButton
    $dialog.CancelButton = $cancelButton
    $dialog.Add_Shown({ $textBox.Select() })

    $result = $dialog.ShowDialog()
    $toolName = $textBox.Text
    $dialog.Dispose()

    if ($result -ne [System.Windows.Forms.DialogResult]::OK) {
        return $null
    }

    return $toolName
}

function Add-NewToolFromTemplate {
    param([System.Windows.Forms.DataGridView]$Grid)

    Ensure-ToolStructure
    $toolName = Show-NewToolNameDialog
    if ($null -eq $toolName) {
        return
    }

    $toolName = $toolName.Trim()
    if ([string]::IsNullOrWhiteSpace($toolName)) {
        [System.Windows.Forms.MessageBox]::Show('Tool name is required.', 'tool_mux', 'OK', 'Warning') | Out-Null
        return
    }

    if ($toolName.IndexOfAny([System.IO.Path]::GetInvalidFileNameChars()) -ge 0) {
        [System.Windows.Forms.MessageBox]::Show('Tool name contains invalid filename characters.', 'tool_mux', 'OK', 'Warning') | Out-Null
        return
    }

    $targetDirectory = Join-Path $script:ToolsDirectory $toolName
    if (Test-Path -LiteralPath $targetDirectory) {
        [System.Windows.Forms.MessageBox]::Show("Tool already exists: $toolName", 'tool_mux', 'OK', 'Warning') | Out-Null
        return
    }

    try {
        Copy-Item -LiteralPath $script:ToolTemplateDirectory -Destination $targetDirectory -Recurse -ErrorAction Stop
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show("Failed to create tool '$toolName'.`r`n$($_.Exception.Message)", 'tool_mux', 'OK', 'Error') | Out-Null
        return
    }

    try {
        $gitOutput = & git -C $targetDirectory init 2>&1
        if ($LASTEXITCODE -ne 0) {
            $details = ($gitOutput | Out-String).Trim()
            if ([string]::IsNullOrWhiteSpace($details)) {
                $details = 'Unknown git error.'
            }

            throw "git init failed.`r`n$details"
        }
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show("Created '$toolName', but git init failed.`r`n$($_.Exception.Message)", 'tool_mux', 'OK', 'Warning') | Out-Null
    }

    Refresh-GridAndDirtyStatus -Grid $Grid
}

function Remove-ToolAtRow {
    param(
        [System.Windows.Forms.DataGridView]$Grid,
        [int]$RowIndex
    )

    if ($null -eq $Grid -or $RowIndex -lt 0 -or $RowIndex -ge $Grid.Rows.Count) {
        return
    }

    $rowType = Get-RowTypeAtIndex -Grid $Grid -RowIndex $RowIndex
    if ($rowType -ne 'Tool') {
        return
    }

    $directory = [string]$Grid.Rows[$RowIndex].Cells['Directory'].Value
    if ([string]::IsNullOrWhiteSpace($directory)) {
        return
    }

    $directory = $directory.Trim()
    if (-not (Test-IsManagedToolDirectory -Directory $directory)) {
        [System.Windows.Forms.MessageBox]::Show("Refusing to delete unmanaged folder: $directory", 'tool_mux', 'OK', 'Error') | Out-Null
        return
    }

    $confirm = [System.Windows.Forms.MessageBox]::Show('delete tool?', 'tool_mux', 'YesNo', 'Question')
    if ($confirm -ne [System.Windows.Forms.DialogResult]::Yes) {
        return
    }

    try {
        Remove-Item -LiteralPath $directory -Recurse -Force -ErrorAction Stop
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show("Failed to delete tool folder '$directory'.`r`n$($_.Exception.Message)", 'tool_mux', 'OK', 'Error') | Out-Null
        return
    }

    Refresh-GridAndDirtyStatus -Grid $Grid
}

function Resize-TopPanelToContent {
    param(
        [System.Windows.Forms.Panel]$Panel,
        [System.Windows.Forms.SplitContainer]$Split
    )

    if ($Split.Panel1Collapsed) {
        return
    }

    $maxBottom = 0
    foreach ($control in $Panel.Controls) {
        if ($control.Bottom -gt $maxBottom) {
            $maxBottom = $control.Bottom
        }
    }

    $desired = $maxBottom + $Panel.Padding.Bottom + 10
    if ($desired -lt 100) {
        $desired = 100
    }

    if ($Split.Height -le 0) {
        return
    }

    $maxAllowed = [Math]::Max(120, $Split.Height - 140)
    if ($desired -gt $maxAllowed) {
        $desired = $maxAllowed
    }

    if ($desired -gt 0) {
        $Split.SplitterDistance = $desired
    }
}

$form = New-Object System.Windows.Forms.Form
$form.Text = 'tool_mux'
$form.Width = 550
$form.Height = 250
$form.StartPosition = 'CenterScreen'

$layout = New-Object System.Windows.Forms.TableLayoutPanel
$layout.Dock = 'Fill'
$layout.ColumnCount = 1
$layout.RowCount = 2
$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 36)))
$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
$form.Controls.Add($layout)

$configBar = New-Object System.Windows.Forms.Panel
$configBar.Dock = 'Fill'
$configBar.Padding = New-Object System.Windows.Forms.Padding(8, 6, 8, 6)
$layout.Controls.Add($configBar, 0, 0)

$btnToggleConfig = New-Object System.Windows.Forms.Button
$btnToggleConfig.Text = 'Config'
$btnToggleConfig.Width = 95
$btnToggleConfig.Location = New-Object System.Drawing.Point(8, 6)
$configBar.Controls.Add($btnToggleConfig)

$split = New-Object System.Windows.Forms.SplitContainer
$split.Dock = 'Fill'
$split.Orientation = [System.Windows.Forms.Orientation]::Horizontal
$split.FixedPanel = [System.Windows.Forms.FixedPanel]::Panel1
$split.IsSplitterFixed = $true
$split.SplitterWidth = 4
$split.Panel1MinSize = 100
$layout.Controls.Add($split, 0, 1)

$topPanel = New-Object System.Windows.Forms.Panel
$topPanel.Dock = 'Fill'
$topPanel.Height = 100
$topPanel.Padding = New-Object System.Windows.Forms.Padding(10)

$lblAgent = New-Object System.Windows.Forms.Label
$lblAgent.Text = 'Agent cmd:'
$lblAgent.AutoSize = $true
$lblAgent.Location = New-Object System.Drawing.Point(10, 12)
$topPanel.Controls.Add($lblAgent)

$txtAgent = New-Object System.Windows.Forms.TextBox
$txtAgent.Width = 46
$txtAgent.Location = New-Object System.Drawing.Point(90, 8)
$topPanel.Controls.Add($txtAgent)

$btnReload = New-Object System.Windows.Forms.Button
$btnReload.Text = 'Reload'
$btnReload.Width = 95
$btnReload.Location = New-Object System.Drawing.Point(142, 8)
$topPanel.Controls.Add($btnReload)

$btnSave = New-Object System.Windows.Forms.Button
$btnSave.Text = 'Save Config'
$btnSave.Width = 95
$btnSave.Location = New-Object System.Drawing.Point(245, 8)
$topPanel.Controls.Add($btnSave)

$hint = New-Object System.Windows.Forms.Label
$hint.Text = 'tool_mux stays first. Use + to add a tool and x to delete a tool.'
$hint.AutoSize = $true
$hint.Location = New-Object System.Drawing.Point(10, 44)
$topPanel.Controls.Add($hint)

$grid = New-Object ToolMuxControls.MessageEnterDataGridView
$grid.Dock = 'Fill'
$grid.AllowUserToAddRows = $false
$grid.AllowUserToResizeRows = $false
$grid.RowHeadersVisible = $false
$grid.SelectionMode = 'FullRowSelect'
$grid.MultiSelect = $false
$grid.AutoSizeRowsMode = 'None'
$grid.ReadOnly = $false
$grid.EditMode = [System.Windows.Forms.DataGridViewEditMode]::EditOnEnter
$grid.EnableHeadersVisualStyles = $false
$split.Panel1.Controls.Add($topPanel)
$split.Panel2.Controls.Add($grid)
Resize-TopPanelToContent -Panel $topPanel -Split $split
$form.Add_Shown({
    Resize-TopPanelToContent -Panel $topPanel -Split $split
})
$form.Add_Resize({
    Resize-TopPanelToContent -Panel $topPanel -Split $split
})
$btnToggleConfig.Add_Click({
    $split.Panel1Collapsed = -not $split.Panel1Collapsed
    if ($split.Panel1Collapsed) {
        $btnToggleConfig.Text = 'Config'
        return
    }

    $btnToggleConfig.Text = 'Hide Config'
    Resize-TopPanelToContent -Panel $topPanel -Split $split
})
$split.Panel1Collapsed = $true

$colDirectory = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
$colDirectory.Name = 'Directory'
$colDirectory.HeaderText = 'Directory'
$colDirectory.Visible = $false
$grid.Columns.Add($colDirectory) | Out-Null

$colRowType = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
$colRowType.Name = 'RowType'
$colRowType.HeaderText = 'RowType'
$colRowType.Visible = $false
$grid.Columns.Add($colRowType) | Out-Null

$colName = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
$colName.Name = 'Name'
$colName.HeaderText = 'Name'
$colName.AutoSizeMode = 'Fill'
$grid.Columns.Insert(0, $colName)
$grid.Columns['Directory'].DisplayIndex = 1
$grid.Columns['Directory'].Visible = $false
$grid.Columns['RowType'].Visible = $false
$grid.Columns['Name'].DisplayIndex = 0
$grid.Columns['Name'].AutoSizeMode = 'Fill'
$grid.Columns['Name'].ReadOnly = $true
$colDirectory.AutoSizeMode = 'Fill'
$colDirectory.ReadOnly = $true

$colMessage = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
$colMessage.Name = 'Message'
$colMessage.HeaderText = 'Save'
$colMessage.Width = 70
$colMessage.ReadOnly = $false
$grid.Columns.Add($colMessage) | Out-Null

$gridButtonColors = @{
    'AI' = '#7B1FA2'
    'Dirty' = '#9E9E9E'
    'Run' = '#EF6C00'
    'Cmd' = '#000000'
    'Folder' = '#F3E5AB'
    'X' = '#C62828'
}

foreach ($name in @('AI', 'Dirty', 'Run', 'Cmd', 'Folder', 'X')) {
    $col = New-Object System.Windows.Forms.DataGridViewButtonColumn
    $displayName = if ($name -eq 'X') { 'x' } elseif ($name -eq 'Dirty') { '?' } else { $name }
    $col.Name = $name
    $col.HeaderText = if ($name -eq 'X') { '' } elseif ($name -eq 'Dirty') { 'Dirty' } else { $displayName }
    $col.UseColumnTextForButtonValue = $false
    if ($name -eq 'X') {
        $col.Width = 30
    }
    elseif ($name -eq 'Folder') {
        $col.Width = 40
    }
    elseif ($name -eq 'Dirty') {
        $col.Width = 30
    }
    else {
        $col.Width = 35
    }

    $colorHex = $gridButtonColors[$name]
    if ($colorHex) {
        $buttonColor = [System.Drawing.ColorTranslator]::FromHtml($colorHex)
        $textColor = if ($name -eq 'Folder') { [System.Drawing.Color]::Black } else { [System.Drawing.Color]::White }
        $col.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $col.DefaultCellStyle.BackColor = $buttonColor
        $col.DefaultCellStyle.ForeColor = $textColor
        $col.DefaultCellStyle.SelectionBackColor = $buttonColor
        $col.DefaultCellStyle.SelectionForeColor = $textColor
    }

    $grid.Columns.Add($col) | Out-Null
}

$grid.Columns['X'].DisplayIndex = 0
$grid.Columns['Name'].DisplayIndex = 1
$grid.Columns['AI'].DisplayIndex = 2
$grid.Columns['Dirty'].DisplayIndex = 3
$grid.Columns['Message'].DisplayIndex = 4
$grid.Columns['Run'].DisplayIndex = 5
$grid.Columns['Cmd'].DisplayIndex = 6
$grid.Columns['Folder'].DisplayIndex = 7
$dirtyHeaderColor = [System.Drawing.ColorTranslator]::FromHtml('#9E9E9E')
$grid.Columns['Dirty'].HeaderCell.Style.BackColor = $dirtyHeaderColor
$grid.Columns['Dirty'].HeaderCell.Style.ForeColor = [System.Drawing.Color]::White
$grid.Columns['Dirty'].HeaderCell.Style.SelectionBackColor = $dirtyHeaderColor
$grid.Columns['Dirty'].HeaderCell.Style.SelectionForeColor = [System.Drawing.Color]::White
$grid.Columns['Dirty'].HeaderCell.ToolTipText = 'Refresh Dirty for all rows'

function Invoke-GitCommitFromRow {
    param(
        [System.Windows.Forms.DataGridView]$Grid,
        [int]$RowIndex
    )

    if ($null -eq $Grid -or $RowIndex -lt 0 -or $RowIndex -ge $Grid.Rows.Count) {
        return
    }

    $rowType = Get-RowTypeAtIndex -Grid $Grid -RowIndex $RowIndex
    if ($rowType -eq 'Add') {
        return
    }

    $directory = [string]$Grid.Rows[$RowIndex].Cells['Directory'].Value
    if ([string]::IsNullOrWhiteSpace($directory)) {
        return
    }

    $message = [string]$Grid.Rows[$RowIndex].Cells['Message'].Value
    if (Start-GitCommitInDirectory -Directory $directory.Trim() -Message $message) {
        $Grid.Rows[$RowIndex].Cells['Message'].Value = ''
        Set-DirtyCellState -Row $Grid.Rows[$RowIndex] -State 'Clean'

        if ($Grid.Columns.Contains('Name')) {
            $Grid.ClearSelection()
            $Grid.Rows[$RowIndex].Selected = $true
            $Grid.CurrentCell = $Grid.Rows[$RowIndex].Cells['Name']
        }
    }
}

function Refresh-Grid {
    param([System.Windows.Forms.DataGridView]$Grid)

    $Grid.Rows.Clear()
    foreach ($entry in Get-ToolEntriesFromFilesystem) {
        $rowIndex = $Grid.Rows.Add()
        $row = $Grid.Rows[$rowIndex]
        $row.Cells['Name'].Value = [string]$entry.Name
        $row.Cells['Directory'].Value = [string]$entry.Path
        $row.Cells['RowType'].Value = [string]$entry.RowType
        Set-ToolRowCellValues -Row $row -Directory ([string]$entry.Path) -RowType ([string]$entry.RowType)
    }

    $addRowIndex = $Grid.Rows.Add()
    Set-AddToolRowCellValues -Row $Grid.Rows[$addRowIndex]
}

function Refresh-GridAndDirtyStatus {
    param([System.Windows.Forms.DataGridView]$Grid)

    Refresh-Grid -Grid $Grid
    Start-DirtyStatusRefreshForGrid -Grid $Grid
}

function Load-IntoUi {
    Ensure-ToolStructure
    $config = Load-Config -Path $ConfigPath
    $txtAgent.Text = $config.AgentCmd
    Refresh-GridAndDirtyStatus -Grid $grid
}

if (-not (Test-Path -LiteralPath $ConfigPath)) {
    Save-Config -Path $ConfigPath -AgentCmd 'codex --yolo'
}

$btnReload.Add_Click({
    Load-IntoUi
})

$btnSave.Add_Click({
    Save-Config -Path $ConfigPath -AgentCmd $txtAgent.Text.Trim()
    [System.Windows.Forms.MessageBox]::Show("Saved: $ConfigPath", 'tool_mux') | Out-Null
})

$grid.Add_ColumnHeaderMouseClick({
    param($sender, $e)

    if ($e.ColumnIndex -lt 0) {
        return
    }

    switch ($grid.Columns[$e.ColumnIndex].Name) {
        'Dirty' {
            Start-DirtyStatusRefreshForGrid -Grid $grid
        }
    }
})

$grid.Add_CellContentClick({
    param($sender, $e)

    if ($e.RowIndex -lt 0 -or $e.ColumnIndex -lt 0) {
        return
    }

    $rowType = Get-RowTypeAtIndex -Grid $grid -RowIndex $e.RowIndex
    $columnName = $grid.Columns[$e.ColumnIndex].Name

    if ($rowType -eq 'Add') {
        if ($columnName -eq 'X') {
            Add-NewToolFromTemplate -Grid $grid
        }
        return
    }

    $directory = [string]$grid.Rows[$e.RowIndex].Cells['Directory'].Value
    if ([string]::IsNullOrWhiteSpace($directory)) {
        return
    }

    $directory = $directory.Trim()

    switch ($columnName) {
        'AI' {
            $agentCmd = $txtAgent.Text.Trim()
            if ([string]::IsNullOrWhiteSpace($agentCmd)) {
                [System.Windows.Forms.MessageBox]::Show('Set Agent cmd first.', 'tool_mux', 'OK', 'Warning') | Out-Null
                return
            }
            Start-CmdInDirectory -Directory $directory -Command $agentCmd
        }
        'Dirty' {
            $isClean = Test-GitWorkingTreeClean -Directory $directory
            if ($isClean -eq $true) {
                Set-DirtyCellState -Row $grid.Rows[$e.RowIndex] -State 'Clean'
            }
            else {
                Set-DirtyCellState -Row $grid.Rows[$e.RowIndex] -State 'Dirty'
            }
        }
        'Cmd' {
            Start-CmdInDirectory -Directory $directory -Command ''
        }
        'Run' {
            Start-RunBatInDirectory -Directory $directory
        }
        'Folder' {
            Open-FolderInExplorer -Directory $directory
        }
        'X' {
            if ($rowType -eq 'Core') {
                return
            }

            Remove-ToolAtRow -Grid $grid -RowIndex $e.RowIndex
        }
    }
})

$grid.Add_MessageEnterPressed({
    if ($null -eq $grid.CurrentCell) {
        return
    }

    $rowIndex = $grid.CurrentCell.RowIndex
    $grid.EndEdit() | Out-Null
    Invoke-GitCommitFromRow -Grid $grid -RowIndex $rowIndex
})

$form.Add_FormClosed({
    if ($null -ne $script:DirtyStatusPollTimer) {
        $script:DirtyStatusPollTimer.Stop()
        $script:DirtyStatusPollTimer.Dispose()
        $script:DirtyStatusPollTimer = $null
    }

    $script:DirtyStatusProcessInfos = @()
    $script:DirtyStatusGrid = $null
})

Load-IntoUi

[void]$form.ShowDialog()

