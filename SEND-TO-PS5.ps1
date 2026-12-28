# Installs, updates or uninstalls the menu on a PS5 whose ELF loader is running. Started by BluntMenuInstall.bat, it asks what to do.
#   .\SEND-TO-PS5.ps1 192.168.1.50 -Do install      Also: update, uninstall. The address is remembered.
# Installing sends kstuff first, if its .elf is in this folder.
param([string]$Address, [ValidateSet('ask', 'install', 'update', 'uninstall')][string]$Do = 'ask', [int]$Port = 9021, [int]$WaitMinutes = 15,
    [int]$KstuffSeconds = 10, [string]$Releases = 'https://api.github.com/repos/B1untman420/BluntMenu-PS5/releases/latest')

$agent = 'BluntMenu-PS5'
$isSource = Test-Path (Join-Path $PSScriptRoot 'build_ps5.py')  # the newest one is built here, not downloaded
$saved = Join-Path $PSScriptRoot 'ps5-address.txt'
if (-not $Address -and (Test-Path $saved)) { $Address = "$(Get-Content $saved -TotalCount 1)".Trim() }

function Get-MenuVersion([string]$Name) {
    if ($Name -match '^BluntMenu-PS5-v(\d+\.\d+\.\d+)\.elf$') { [version]$Matches[1] } else { [version]'0.0.0' }
}

function Find-Menu {
    Get-ChildItem -Path (Join-Path $PSScriptRoot 'build\release\BluntMenu-PS5-v*.elf'), (Join-Path $PSScriptRoot 'BluntMenu-PS5-v*.elf') -ErrorAction SilentlyContinue |
        Sort-Object { Get-MenuVersion $_.Name }, LastWriteTime | Select-Object -Last 1
}

function Get-VersionHere { $file = Find-Menu; if ($file) { Get-MenuVersion $file.Name } else { [version]'0.0.0' } }

function Get-Latest([int]$Seconds) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $latest = Invoke-RestMethod -Uri $Releases -UserAgent $agent -TimeoutSec $Seconds -UseBasicParsing
    if ("$($latest.tag_name)" -notmatch '^v(\d+\.\d+\.\d+)$') { throw 'the newest release has no version.' }
    [pscustomobject]@{ Version = [version]$Matches[1]; Assets = $latest.assets }
}

# True when there is a new version in this folder now. Without an answer or with a bad download the old one stays.
function Update-Menu {
    if ($isSource) { Write-Host 'This is the folder with the source: nothing is downloaded here.'; return $false }
    $here = Get-VersionHere
    $ProgressPreference = 'SilentlyContinue'  # the bar makes downloads very slow
    $folder = $null
    try {
        Write-Host 'Checking for updates...'
        $latest = Get-Latest 10
        $new = $latest.Version
        if ($new -le $here) { Write-Host "You have the newest version, v$here."; return $false }
        $name = "BluntMenu-PS5-v$new"
        $asset = @($latest.Assets | Where-Object { $_.name -eq "$name.zip" })[0]
        if (-not $asset -or "$($asset.digest)" -notmatch '^sha256:([0-9a-fA-F]{64})$') { throw "v$new has no zip that can be checked yet." }
        $wanted = $Matches[1]
        Write-Host "Downloading BluntMenu v$new..."
        $folder = Join-Path ([IO.Path]::GetTempPath()) ('BluntMenu-' + [guid]::NewGuid())
        New-Item -ItemType Directory $folder | Out-Null
        $zip = Join-Path $folder 'new.zip'
        Invoke-WebRequest -Uri $asset.browser_download_url -UserAgent $agent -TimeoutSec 120 -UseBasicParsing -OutFile $zip
        if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $wanted) { throw 'the download is not the file that GitHub lists.' }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $archive = [IO.Compression.ZipFile]::OpenRead($zip)
        try {
            # Only these, by their exact names. BluntMenuInstall.bat is running now, so it stays. The menu is last: with it, it is done.
            foreach ($file in 'READ-ME-FIRST.txt', 'Uninstall-BluntMenu-PS5.elf', 'SEND-TO-PS5.ps1', "$name.elf") {
                $entry = $archive.GetEntry($file)
                if (-not $entry) { if ($file -eq "$name.elf") { throw 'the zip has no menu in it.' } else { continue } }
                $part = Join-Path $folder $file
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $part, $true)
                Move-Item -LiteralPath $part -Destination (Join-Path $PSScriptRoot $file) -Force
            }
        } finally { $archive.Dispose() }
        Write-Host "Downloaded v$new. What is new is in READ-ME-FIRST.txt."
        return $true
    } catch {
        Write-Host "No update: $($_.Exception.Message)"
        return $false
    } finally {
        if ($folder) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Read-Address {
    if (-not $script:Address) { $script:Address = "$(Read-Host 'IP address of the PS5')".Trim() }
    if (-not $script:Address) { Write-Host 'No address given.' }
    return [bool]$script:Address
}

# Tries until the ELF loader answers. Sends on that same connection: an empty one could confuse the loader.
function Send-Payload($File) {
    $bytes = [IO.File]::ReadAllBytes($File.FullName)
    $end = (Get-Date).AddMinutes($WaitMinutes)
    $told = $false
    while ($true) {
        $client = New-Object Net.Sockets.TcpClient
        $isOpen = $false
        try {
            try { $isOpen = $client.ConnectAsync($Address, $Port).Wait(3000) -and $client.Connected } catch { }
            if ($isOpen) {
                try {
                    $stream = $client.GetStream(); $stream.Write($bytes, 0, $bytes.Length); $stream.Flush()
                    Write-Host "Sent $($File.Name) to $Address."
                    return $true
                } catch {
                    # Not tried again by itself: part of it may have arrived.
                    Write-Host "The connection broke while sending $($File.Name). Run this again."
                    return $false
                }
            }
        } finally { $client.Close() }
        if ((Get-Date) -ge $end) {
            Write-Host "No answer from $Address on port $Port. Check the address, the network and the ELF loader."
            return $false
        }
        if (-not $told) {
            $told = $true
            Write-Host "Waiting for the PS5 at $Address (up to $WaitMinutes minutes). Run the jailbreak and the ELF loader now."
        }
        Start-Sleep -Seconds 1
    }
}

function Install-Menu {
    if (-not (Find-Menu)) { [void](Update-Menu) }
    $menu = Find-Menu
    if (-not $menu) { Write-Host 'There is no BluntMenu .elf in this folder.'; return $false }
    if (-not (Read-Address)) { return $false }
    $kstuff = Get-ChildItem (Join-Path $PSScriptRoot 'kstuff*.elf') -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
    if ($kstuff) {
        if (-not (Send-Payload $kstuff)) { return $false }
        Write-Host "Giving kstuff $KstuffSeconds seconds to start."
        Start-Sleep -Seconds $KstuffSeconds
    }
    if (-not (Send-Payload $menu)) { return $false }
    Set-Content -Path $saved -Value $Address -Encoding ascii
    Write-Host 'Look at the PS5: if it says an older menu is still in the game, close GTA VI.'
    Write-Host 'Then start GTA VI within 2 minutes, load story mode, and press R3 + D-pad Right.'
    return $true
}

function Uninstall-Menu {
    $file = Get-ChildItem (Join-Path $PSScriptRoot 'Uninstall-BluntMenu-PS5.elf'), (Join-Path $PSScriptRoot 'build\release\Uninstall-BluntMenu-PS5.elf') -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if (-not $file) { Write-Host 'Uninstall-BluntMenu-PS5.elf is not in this folder. Unzip the download again.'; return $false }
    if ($Do -eq 'ask') {
        Write-Host 'This deletes the settings, logs and lists of the menu from the PS5. Your songs and game saves stay.'
        if ("$(Read-Host 'Type Y to uninstall')".Trim() -ne 'y') { Write-Host 'Nothing was uninstalled.'; return $false }
    }
    if (-not (Read-Address)) { return $false }
    if (-not (Send-Payload $file)) { return $false }
    Set-Content -Path $saved -Value $Address -Encoding ascii
    Write-Host 'Close GTA VI if it is open. The PS5 says when the menu is uninstalled.'
    Write-Host 'To remove it from this PC too, delete this folder.'
    return $true
}

switch ($Do) {
    'install' { exit [int](-not (Install-Menu)) }
    'uninstall' { exit [int](-not (Uninstall-Menu)) }
    'update' { if (Update-Menu) { exit [int](-not (Install-Menu)) } else { exit 0 } }
}

$here = Get-VersionHere
$note = ''
if (-not $isSource) { try { $new = (Get-Latest 5).Version; if ($new -gt $here) { $note = "  <- v$new is out" } } catch { } }
while ($true) {
    Write-Host ''
    Write-Host "BluntMenu PS5 v$here"
    Write-Host '  1  Install: send the menu to the PS5 (each time after you start the PS5 or the game)'
    Write-Host "  2  Check for updates: download the newest version and install it$note"
    Write-Host '  3  Uninstall: remove the menu from the PS5'
    Write-Host '  0  Close'
    switch ("$(Read-Host 'Type a number and press Enter')".Trim()) {
        '1' { exit [int](-not (Install-Menu)) }
        '2' { if (Update-Menu) { exit [int](-not (Install-Menu)) } }
        '3' { if (Uninstall-Menu) { exit 0 } }
        { $_ -in '0', '' } { exit 0 }
        default { Write-Host 'Type 1, 2, 3 or 0.' }
    }
}
