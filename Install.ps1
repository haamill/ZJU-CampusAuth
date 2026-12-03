[CmdletBinding()]
param(
    [ValidateSet('Install', 'Status', 'Remove', 'ShowSchedule')][string]$Action = 'Install',
    [switch]$Elevated
)

$ErrorActionPreference = 'Stop'
$destination = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'ZJU-CampusAuth'
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$taskName = 'ZJU-CampusAuth'
$tag = 'ZJU-CampusAuth (local Windows installation)'
$systemSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
$adminsSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')

function Get-Schedule {
    param([datetimeoffset]$Now = [datetimeoffset]::Now)

    $firstPoll = $Now.ToUniversalTime().AddMinutes(5).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    $exe = [Security.SecurityElement]::Escape($powershell)
    $worker = [Security.SecurityElement]::Escape((Join-Path $destination 'CampusAuth.ps1'))
    $working = [Security.SecurityElement]::Escape($destination)

    @"
<Task version="1.3" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>$tag</Description></RegistrationInfo>
  <Triggers>
    <BootTrigger><Enabled>true</Enabled><Delay>PT20S</Delay></BootTrigger>
    <TimeTrigger>
      <Repetition><Interval>PT5M</Interval></Repetition>
      <StartBoundary>$firstPoll</StartBoundary><Enabled>true</Enabled>
    </TimeTrigger>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription><![CDATA[<QueryList><Query Id="0" Path="Microsoft-Windows-WLAN-AutoConfig/Operational"><Select Path="Microsoft-Windows-WLAN-AutoConfig/Operational">*[System[EventID=8001] and EventData[Data[@Name='SSID']='ZJUWLAN']]</Select></Query></QueryList>]]></Subscription>
      <Delay>PT8S</Delay>
    </EventTrigger>
  </Triggers>
  <Principals><Principal id="LocalSystem">
    <UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel>
  </Principal></Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <StartWhenAvailable>true</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <WakeToRun>false</WakeToRun><ExecutionTimeLimit>PT1M</ExecutionTimeLimit>
  </Settings>
  <Actions Context="LocalSystem"><Exec>
    <Command>$exe</Command>
    <Arguments>-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "$worker"</Arguments>
    <WorkingDirectory>$working</WorkingDirectory>
  </Exec></Actions>
</Task>
"@
}

function Initialize-InstallDirectory {
    $access = [Security.AccessControl.DirectorySecurity]::new()
    $access.SetOwner($adminsSid)
    $access.SetAccessRuleProtection($true, $false)
    foreach ($sid in @($adminsSid, $systemSid)) {
        $rule = [Security.AccessControl.FileSystemAccessRule]::new($sid, 'FullControl',
            'ContainerInherit,ObjectInherit', 'None', 'Allow')
        $access.AddAccessRule($rule)
    }
    if (-not [IO.Directory]::Exists($destination)) {
        $null = [IO.Directory]::CreateDirectory($destination, $access)
    }
    $item = Get-Item -LiteralPath $destination -Force
    $acl = Get-Acl -LiteralPath $destination
    $rules = $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])
    $unknown = @($rules | Where-Object { $_.IdentityReference.Value -notin @($adminsSid.Value, $systemSid.Value) })
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or -not $acl.AreAccessRulesProtected -or
        $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $adminsSid.Value -or $unknown.Count) {
        throw 'Installation directory has unexpected permissions or is a link.'
    }
    foreach ($child in Get-ChildItem -LiteralPath $destination -Force) {
        if ($child.PSIsContainer -or ($child.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Installation directory contains an unexpected subdirectory or link.'
        }
        $childAcl = Get-Acl -LiteralPath $child.FullName
        if (@($childAcl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) |
                Where-Object { $_.IdentityReference.Value -notin @($adminsSid.Value, $systemSid.Value) }).Count) {
            throw 'An installed file has unexpected permissions.'
        }
    }
}

function Get-ExistingTask {
    $task = Get-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction SilentlyContinue
    if ($task -and $task.Description -ne $tag) { throw 'The task name is already in use.' }
    $task
}

function Stop-CampusTask {
    param($Task)
    if ($Task) {
        $Task | Disable-ScheduledTask | Out-Null
        $Task | Stop-ScheduledTask
    }
}

function Install-CampusTask {
    $existing = Get-ExistingTask
    $probe = & (Join-Path $PSScriptRoot 'CampusAuth.ps1') -Check
    Write-Host "Campus gateway check: $probe"
    $account = (Read-Host 'Campus network username').Trim()
    if ([string]::IsNullOrWhiteSpace($account)) { throw 'Username is required.' }
    $secret = Read-Host 'Campus network password (hidden)' -AsSecureString
    if ($secret.Length -eq 0) { throw 'Password is required.' }

    Initialize-InstallDirectory
    Add-Type -AssemblyName System.Security
    $credential = [PSCredential]::new($account, $secret)
    $bytes = [Text.Encoding]::UTF8.GetBytes($credential.GetNetworkCredential().Password)
    try {
        $protected = [Security.Cryptography.ProtectedData]::Protect(
            $bytes, $null, [Security.Cryptography.DataProtectionScope]::LocalMachine)
    } finally {
        [array]::Clear($bytes, 0, $bytes.Length)
        $secret.Dispose()
    }
    Stop-CampusTask $existing
    try {
        foreach ($file in 'CampusAuth.ps1', 'Srun.cs') {
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination (Join-Path $destination $file) -Force
        }
        $config = [ordered]@{ UserName = $account; Secret = [Convert]::ToBase64String($protected) }
        $configTemp = Join-Path $destination 'settings.json.new'
        $configFile = Join-Path $destination 'settings.json'
        [IO.File]::WriteAllText($configTemp, ($config | ConvertTo-Json -Compress))
        if ([IO.File]::Exists($configFile)) { [IO.File]::Replace($configTemp, $configFile, [NullString]::Value) }
        else { [IO.File]::Move($configTemp, $configFile) }
        $state = Join-Path $destination 'state.json'
        if (Test-Path -LiteralPath $state) { Remove-Item -LiteralPath $state -Force }
        $null = Register-ScheduledTask -TaskName $taskName -TaskPath '\' -Xml (Get-Schedule) -Force
    } catch {
        if ($existing) { $existing | Enable-ScheduledTask | Out-Null }
        throw
    }
    Start-ScheduledTask -TaskName $taskName -TaskPath '\'
    Write-Host "Installed and started $taskName. Check with Status.cmd."
}

function Show-CampusTask {
    $task = Get-ExistingTask
    if (-not $task) { Write-Host 'Campus authentication is not installed.'; return }
    $task | Get-ScheduledTaskInfo | Format-List LastRunTime, LastTaskResult, NextRunTime
    $log = Join-Path $destination 'activity.log'
    if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Tail 16 }
}

function Remove-CampusTask {
    $task = Get-ExistingTask
    if (Test-Path -LiteralPath $destination) { Initialize-InstallDirectory }
    if ($task) {
        Stop-CampusTask $task
        Unregister-ScheduledTask -TaskName $taskName -TaskPath '\' -Confirm:$false
    }
    if (Test-Path -LiteralPath $destination) {
        foreach ($file in 'CampusAuth.ps1', 'Srun.cs', 'settings.json', 'settings.json.new',
                'state.json', 'state.json.tmp', 'activity.log', 'activity.log.old') {
            $path = Join-Path $destination $file
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
        }
        if (@(Get-ChildItem -LiteralPath $destination -Force).Count -eq 0) {
            [IO.Directory]::Delete($destination)
        }
    }
    Write-Host 'Campus authentication removed.'
}

if ($MyInvocation.InvocationName -eq '.') { return }
if ($Action -eq 'ShowSchedule') { Get-Schedule; return }
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    if ($Elevated) { throw 'Administrator access is required.' }
    $arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Action $Action -Elevated"
    $process = Start-Process -FilePath $powershell -ArgumentList $arguments -Verb RunAs -PassThru -Wait
    exit $process.ExitCode
}

$exitCode = 0
try {
    switch ($Action) {
        'Install' { Install-CampusTask }
        'Status' { Show-CampusTask }
        'Remove' { Remove-CampusTask }
    }
} catch {
    Write-Host "Error: $($_.Exception.Message)"
    $exitCode = 1
}
if ($Elevated) { $null = Read-Host 'Press Enter to close' }
exit $exitCode
