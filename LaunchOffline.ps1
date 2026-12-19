
param(
    [Parameter(Mandatory=$true)][string]$GameDir,
    [Parameter(Mandatory=$true)][string]$Version,
    [Parameter(Mandatory=$true)][string]$Username,
    [int]$Ram=4,
    [string]$JavaPath=''
)

$ErrorActionPreference = 'Stop'

# ==========================================
# SANIE LAUNCHER 2.1
# Offline Minecraft Launcher
# Automatic Java Runtime Installer
# ==========================================

$logDir = Join-Path $env:LOCALAPPDATA 'SanieLauncher'
[IO.Directory]::CreateDirectory($logDir) | Out-Null

$launcherLog = Join-Path $logDir 'launcher.log'
$nativeDir = $null

Start-Transcript -Path $launcherLog -Force | Out-Null

try {

    Write-Host ""
    Write-Host "============================================" -ForegroundColor Cyan
    Write-Host "          SANIE LAUNCHER 2.1" -ForegroundColor Cyan
    Write-Host "       AUTOMATIC JAVA INSTALLER" -ForegroundColor Cyan
    Write-Host "============================================" -ForegroundColor Cyan
    Write-Host ""

    if ($Username -notmatch '^[A-Za-z0-9_]{3,16}$') {
        throw 'Username must contain 3-16 ASCII letters, digits or underscores.'
    }

    $Ram = [Math]::Max(2, [Math]::Min(16, $Ram))
    $GameDir = [IO.Path]::GetFullPath($GameDir)

    function Get-Property($obj, [string]$key, $default=$null) {
        if ($null -ne $obj -and $null -ne $obj.PSObject.Properties[$key]) {
            return $obj.$key
        }
        return $default
    }

    function Require-File([string]$path) {
        if (-not [IO.File]::Exists($path)) {
            throw "Missing local file: $path. Install this version completely first."
        }
        return $path
    }

    function Safe-Child([string]$root, [string]$relative) {
        $base = [IO.Path]::GetFullPath($root).TrimEnd('\') + '\'
        $p = [IO.Path]::GetFullPath((Join-Path $base $relative))

        if (-not $p.StartsWith($base, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Path outside expected directory: $relative"
        }

        return $p
    }

    # ==========================================
    # VERSION METADATA
    # ==========================================

    $seen = @{}

    function Read-Version([string]$id) {

        if ($id -notmatch '^[^\\/:*?"<>|]+$' -or $id -eq '.' -or $id -eq '..') {
            throw 'Invalid version ID.'
        }

        if ($seen.ContainsKey($id)) {
            throw 'Cyclic version inheritance.'
        }

        $seen[$id] = $true

        $path = Safe-Child (Join-Path $GameDir 'versions') "$id\$id.json"

        $v = Get-Content -LiteralPath (Require-File $path) -Raw -Encoding UTF8 | ConvertFrom-Json

        $parent = Get-Property $v 'inheritsFrom'

        if ($parent) {

            $b = Read-Version $parent

            $vlibs = @(Get-Property $v 'libraries' @())
            $blibs = @(Get-Property $b 'libraries' @())

            foreach ($prop in $b.PSObject.Properties) {
                if ($null -eq $v.PSObject.Properties[$prop.Name]) {
                    $v | Add-Member NoteProperty $prop.Name $prop.Value
                }
            }

            $v.libraries = @($blibs) + @($vlibs)

            if ($v.arguments -and $b.arguments) {
                foreach ($kind in @('jvm', 'game')) {

                    $own = Get-Property $v.arguments $kind @()
                    $baseArgs = Get-Property $b.arguments $kind @()

                    $v.arguments | Add-Member NoteProperty $kind (@($baseArgs) + @($own)) -Force
                }
            }

            if (-not (Get-Property $v 'jar')) {
                $v | Add-Member NoteProperty 'jar' (Get-Property $b 'jar' $parent) -Force
            }
        }

        return $v
    }

    Write-Host "[1/8] Reading Minecraft version..." -ForegroundColor Cyan

    $meta = Read-Version $Version

    $major = [int](Get-Property (Get-Property $meta 'javaVersion') 'majorVersion' 8)
    $component = Get-Property (Get-Property $meta 'javaVersion') 'component' ''

    Write-Host "Minecraft: $Version"
    Write-Host "Required Java: $major"

    # ==========================================
    # JAVA DETECTION
    # ==========================================

    function Java-Major([string]$path) {

        try {
            $javaHome = Split-Path (Split-Path $path)
            $release = Join-Path $javaHome 'release'

            if (Test-Path -LiteralPath $release) {

                $s = Get-Content -LiteralPath $release -Raw

                if ($s -match 'JAVA_VERSION="(?:1\.)?(\d+)') {
                    return [int]$Matches[1]
                }
            }

            $output = & $path -version 2>&1 | Out-String

            if ($output -match 'version "?(?:1\.)?(\d+)') {
                return [int]$Matches[1]
            }
        }
        catch {}

        return 0
    }

    # ==========================================
    # JAVA AUTO INSTALLER
    # ==========================================

    if (-not $JavaPath) {

        $candidates = @()

        # Minecraft runtime
        if ($component) {

            $rt = Join-Path $GameDir "runtime\$component"

            if (Test-Path -LiteralPath $rt) {

                $candidates += @(
                    Get-ChildItem -LiteralPath $rt -Filter java.exe -Recurse -ErrorAction SilentlyContinue |
                    ForEach-Object FullName
                )
            }
        }

        # JAVA_HOME
        if ($env:JAVA_HOME) {
            $candidates += (Join-Path $env:JAVA_HOME 'bin\java.exe')
        }

        # Installed Java
        foreach ($root in @(
            (Join-Path $env:ProgramFiles 'Java'),
            (Join-Path $env:ProgramFiles 'Eclipse Adoptium'),
            (Join-Path $env:ProgramFiles 'Microsoft')
        )) {

            if (Test-Path -LiteralPath $root) {

                $candidates += @(
                    Get-ChildItem -LiteralPath $root -Filter java.exe -Recurse -ErrorAction SilentlyContinue |
                    ForEach-Object FullName
                )
            }
        }

        # PATH
        $cmd = Get-Command java.exe -ErrorAction SilentlyContinue

        if ($cmd) {
            $candidates += $cmd.Source
        }

        $JavaPath = $candidates |
            Where-Object {
                (Test-Path -LiteralPath $_) -and
                (Java-Major $_) -eq $major
            } |
            Select-Object -First 1

        # ======================================
        # DOWNLOAD IF JAVA NOT FOUND
        # ======================================

        if (-not $JavaPath) {

            Write-Host ""
            Write-Host "============================================" -ForegroundColor Cyan
            Write-Host "       SANIE JAVA AUTO INSTALLER" -ForegroundColor Cyan
            Write-Host "============================================" -ForegroundColor Cyan

            Write-Host "Java $major not found!" -ForegroundColor Yellow
            Write-Host "Installing automatically..." -ForegroundColor Yellow

            if (-not [Environment]::Is64BitOperatingSystem) {
                throw '64-bit Windows is required.'
            }

            $architecture = 'x64'

            if ($env:PROCESSOR_ARCHITEW6432 -eq 'ARM64' -or
                $env:PROCESSOR_ARCHITECTURE -eq 'ARM64') {
                $architecture = 'aarch64'
            }

            $runtimeRoot = Join-Path $logDir 'runtime'
            $installDir = Join-Path $runtimeRoot "java-$major"

            [IO.Directory]::CreateDirectory($runtimeRoot) | Out-Null

            # Check previously installed runtime
            if (Test-Path -LiteralPath $installDir) {

                $existing = Get-ChildItem -LiteralPath $installDir -Filter java.exe -Recurse -ErrorAction SilentlyContinue |
                    Select-Object -First 1

                if ($existing -and (Java-Major $existing.FullName) -eq $major) {

                    $JavaPath = $existing.FullName

                    Write-Host "Existing Java $major found!" -ForegroundColor Green
                }
                else {

                    Remove-Item -LiteralPath $installDir -Recurse -Force
                }
            }

            if (-not $JavaPath) {

                $downloadUrl = "https://api.adoptium.net/v3/binary/latest/$major/ga/windows/$architecture/jre/hotspot/normal/eclipse"

                $zipFile = Join-Path $env:TEMP "SanieJava$major.zip"

                $extractDir = Join-Path $env:TEMP ("SanieJavaExtract-" + [Guid]::NewGuid().ToString('N'))

                $oldProgress = $ProgressPreference

                try {

                    Write-Host ""
                    Write-Host "[1/3] Downloading Java $major..." -ForegroundColor Cyan

                    $ProgressPreference = 'SilentlyContinue'

                    Invoke-WebRequest `
                        -Uri $downloadUrl `
                        -OutFile $zipFile `
                        -UseBasicParsing

                    if (-not (Test-Path -LiteralPath $zipFile)) {
                        throw 'Java download failed.'
                    }

                    if ((Get-Item $zipFile).Length -lt 1000000) {
                        throw 'Downloaded Java archive is invalid or too small.'
                    }

                    Write-Host "[2/3] Extracting Java..." -ForegroundColor Cyan

                    Expand-Archive `
                        -LiteralPath $zipFile `
                        -DestinationPath $extractDir `
                        -Force

                    $downloadedJava = Get-ChildItem -LiteralPath $extractDir -Filter java.exe -Recurse |
                        Where-Object {
                            (Split-Path $_.DirectoryName -Leaf) -eq 'bin'
                        } |
                        Select-Object -First 1

                    if (-not $downloadedJava) {
                        throw 'java.exe not found in downloaded archive.'
                    }

                    if ((Java-Major $downloadedJava.FullName) -ne $major) {
                        throw 'Downloaded Java version does not match required version.'
                    }

                    Write-Host "[3/3] Installing Java..." -ForegroundColor Cyan

                    [IO.Directory]::CreateDirectory($installDir) | Out-Null

                    $javaRoot = Split-Path (Split-Path $downloadedJava.FullName)

                    Get-ChildItem -LiteralPath $javaRoot -Force |
                        Copy-Item -Destination $installDir -Recurse -Force

                    $installedJava = Join-Path $installDir 'bin\java.exe'

                    if (-not (Test-Path -LiteralPath $installedJava)) {
                        throw 'Java installation failed.'
                    }

                    if ((Java-Major $installedJava) -ne $major) {
                        throw 'Installed Java version verification failed.'
                    }

                    $JavaPath = $installedJava

                    Write-Host ""
                    Write-Host "JAVA $major INSTALLED SUCCESSFULLY!" -ForegroundColor Green
                }
                finally {

                    $ProgressPreference = $oldProgress

                    if (Test-Path -LiteralPath $zipFile) {
                        Remove-Item -LiteralPath $zipFile -Force -ErrorAction SilentlyContinue
                    }

                    if (Test-Path -LiteralPath $extractDir) {
                        Remove-Item -LiteralPath $extractDir -Recurse -Force -ErrorAction SilentlyContinue
                    }
                }
            }
        }
    }

    $JavaPath = Require-File $JavaPath

    if ((Java-Major $JavaPath) -ne $major) {
        throw "Wrong Java version. Required: $major."
    }

    Write-Host "Using Java: $JavaPath" -ForegroundColor Green

    # ==========================================
    # JAVA ARCHITECTURE
    # ==========================================

    $javaHome = Split-Path (Split-Path $JavaPath)
    $javaRelease = Join-Path $javaHome 'release'

    $arch = 'x86_64'

    if (Test-Path -LiteralPath $javaRelease) {

        $releaseText = Get-Content -LiteralPath $javaRelease -Raw

        if ($releaseText -match 'OS_ARCH="(x86|i386|i686)"') {
            throw '32-bit Java is unsupported.'
        }

        if ($releaseText -match 'OS_ARCH="(aarch64|arm64)"') {
            $arch = 'aarch64'
        }
    }

    # ==========================================
    # LIBRARY RULES
    # ==========================================

    function Allowed($entry) {

        $rules = Get-Property $entry 'rules'

        if ($null -eq $rules) {
            return $true
        }

        $allow = $false

        foreach ($rule in $rules) {

            $match = $true
            $os = Get-Property $rule 'os'

            if ($os) {

                if ((Get-Property $os 'name' 'windows') -ne 'windows') {
                    $match = $false
                }

                $ar = Get-Property $os 'arch'

                if ($ar -and $arch -notmatch $ar) {
                    $match = $false
                }

                $ver = Get-Property $os 'version'

                if ($ver -and [Environment]::OSVersion.Version.ToString() -notmatch $ver) {
                    $match = $false
                }
            }

            $features = Get-Property $rule 'features'

            if ($features) {
                foreach ($p in $features.PSObject.Properties) {
                    if ([bool]$p.Value) {
                        $match = $false
                    }
                }
            }

            if ($match) {
                $allow = $rule.action -eq 'allow'
            }
        }

        return $allow
    }

    # ==========================================
    # NATIVES
    # ==========================================

    Write-Host "[2/8] Preparing game libraries..." -ForegroundColor Cyan

    $nativeDir = Join-Path $logDir ('natives\' + [Guid]::NewGuid().ToString('N'))

    [IO.Directory]::CreateDirectory($nativeDir) | Out-Null

    Add-Type -AssemblyName System.IO.Compression.FileSystem

    function Extract-Natives([string]$jar, $excludes) {

        $zip = [IO.Compression.ZipFile]::OpenRead($jar)

        try {

            foreach ($entry in $zip.Entries) {

                $skip = $entry.FullName.StartsWith('META-INF/')

                foreach ($e in @($excludes)) {
                    if ($e -and $entry.FullName.StartsWith($e)) {
                        $skip = $true
                    }
                }

                if ($skip -or -not $entry.Name) {
                    continue
                }

                $out = Safe-Child $nativeDir $entry.FullName

                [IO.Directory]::CreateDirectory((Split-Path $out)) | Out-Null

                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $out, $true)
            }
        }
        finally {
            $zip.Dispose()
        }
    }

    # ==========================================
    # CLASSPATH
    # ==========================================

    $cp = New-Object 'System.Collections.Generic.List[string]'

    $libs = Join-Path $GameDir 'libraries'

    $libraryMap = [ordered]@{}

    foreach ($lib in @($meta.libraries)) {

        if (-not (Allowed $lib)) {
            continue
        }

        $parts = $lib.name -split ':'

        $key = ($parts | Select-Object -First 2) -join ':'

        if ($parts.Count -gt 3) {
            $key += ':' + $parts[3]
        }

        $libraryMap[$key] = $lib
    }

    foreach ($lib in $libraryMap.Values) {

        if (-not (Allowed $lib)) {
            continue
        }

        $downloads = Get-Property $lib 'downloads'
        $artifact = Get-Property $downloads 'artifact'
        $native = Get-Property (Get-Property $lib 'natives') 'windows'

        if ($artifact) {

            $cp.Add((Require-File (Safe-Child $libs $artifact.path)))
        }
        elseif (-not $native) {

            $p = $lib.name -split ':'

            if ($p.Count -lt 3) {
                throw 'Invalid Maven coordinate.'
            }

            $suffix = ''

            if ($p.Count -gt 3) {
                $suffix = '-' + $p[3]
            }

            $relative = ($p[0].Replace('.', '/')) + '/' + $p[1] + '/' + $p[2] + '/' + $p[1] + '-' + $p[2] + $suffix + '.jar'

            $cp.Add((Require-File (Safe-Child $libs $relative)))
        }

        if ($native) {

            $classifier = $native.Replace('${arch}', '64')

            $n = Get-Property (Get-Property $downloads 'classifiers') $classifier

            if (-not $n) {
                throw "Missing native classifier metadata: $classifier"
            }

            Extract-Natives `
                (Require-File (Safe-Child $libs $n.path)) `
                (Get-Property (Get-Property $lib 'extract') 'exclude' @())
        }
    }

    $jarId = Get-Property $meta 'jar' $Version

    $cp.Add((Require-File (Safe-Child (Join-Path $GameDir 'versions') "$jarId\$jarId.jar")))

    # ==========================================
    # ASSETS
    # ==========================================

    Write-Host "[3/8] Checking assets..." -ForegroundColor Cyan

    $assets = Join-Path $GameDir 'assets'

    $assetId = Get-Property (Get-Property $meta 'assetIndex') 'id' (Get-Property $meta 'assets' 'legacy')

    $indexFile = Require-File (Safe-Child (Join-Path $assets 'indexes') "$assetId.json")

    $index = Get-Content -LiteralPath $indexFile -Raw -Encoding UTF8 | ConvertFrom-Json

    foreach ($o in $index.objects.PSObject.Properties) {

        $hash = [string]$o.Value.hash

        if ($hash -notmatch '^[a-f0-9]{40}$') {
            throw 'Invalid asset hash.'
        }

        $source = Require-File (Join-Path $assets ('objects\' + $hash.Substring(0, 2) + '\' + $hash))

        $destRoots = @()

        if (Get-Property $index 'virtual' $false) {
            $destRoots += (Join-Path $assets "virtual\$assetId")
        }

        if (Get-Property $index 'map_to_resources' $false) {
            $destRoots += (Join-Path $GameDir 'resources')
        }

        foreach ($destRoot in $destRoots) {

            $dest = Safe-Child $destRoot $o.Name

            [IO.Directory]::CreateDirectory((Split-Path $dest)) | Out-Null

            if (-not (Test-Path -LiteralPath $dest)) {
                Copy-Item -LiteralPath $source -Destination $dest
            }
        }
    }

    # ==========================================
    # OFFLINE UUID
    # ==========================================

    Write-Host "[4/8] Preparing offline profile..." -ForegroundColor Cyan

    $md5 = [Security.Cryptography.MD5]::Create()

    try {
        $bytes = $md5.ComputeHash([Text.Encoding]::UTF8.GetBytes('OfflinePlayer:' + $Username))
    }
    finally {
        $md5.Dispose()
    }

    $bytes[6] = ($bytes[6] -band 15) -bor 48
    $bytes[8] = ($bytes[8] -band 63) -bor 128

    $uuid = ($bytes | ForEach-Object { $_.ToString('x2') }) -join ''

    # ==========================================
    # GAME ARGUMENT VALUES
    # ==========================================

    $values = @{
        auth_player_name = $Username
        version_name = $Version
        game_directory = $GameDir
        assets_root = $assets
        assets_index_name = $assetId
        auth_uuid = $uuid
        auth_access_token = '0'
        user_type = 'legacy'
        version_type = 'release'
        user_properties = '{}'
        auth_session = '0'
        natives_directory = $nativeDir
        launcher_name = 'Sanie'
        launcher_version = '2.1'
        classpath = ($cp -join ';')
        classpath_separator = ';'
        library_directory = $libs
        game_assets = (Join-Path $assets "virtual\$assetId")
        resolution_width = '1280'
        resolution_height = '720'
        clientid = ''
        auth_xuid = ''
    }

    function Expand-Arg([string]$s) {

        foreach ($key in $values.Keys) {
            $s = $s.Replace('${' + $key + '}', [string]$values[$key])
        }

        if ($s -match '\$\{[^}]+\}') {
            throw "Unsupported argument placeholder: $s"
        }

        return $s
    }

    function Collect-Args($entries) {

        foreach ($e in @($entries)) {

            if ($null -eq $e) {
                continue
            }

            if ($e -is [string]) {
                Expand-Arg $e
            }
            elseif (Allowed $e) {

                foreach ($s in @($e.value)) {
                    if ($null -ne $s) {
                        Expand-Arg $s
                    }
                }
            }
        }
    }

    # ==========================================
    # JVM ARGUMENTS
    # ==========================================

    Write-Host "[5/8] Building JVM arguments..." -ForegroundColor Cyan

    $jvm = @("-Xmx${Ram}G", '-XX:+UseG1GC')

    if (Get-Property $meta 'arguments') {

        $jvm += @(Collect-Args $meta.arguments.jvm)
        $game = @(Collect-Args $meta.arguments.game)
    }
    else {

        $jvm += @(
            ('-Djava.library.path=' + $nativeDir),
            '-cp',
            ($cp -join ';')
        )

        $game = @(
            Collect-Args (
                [regex]::Matches(
                    [string]$meta.minecraftArguments,
                    '"([^"]*)"|(\S+)'
                ) |
                ForEach-Object {
                    if ($_.Groups[1].Success) {
                        $_.Groups[1].Value
                    }
                    else {
                        $_.Groups[2].Value
                    }
                }
            )
        )
    }

    $logging = Get-Property (Get-Property $meta 'logging') 'client'

    if ($logging) {

        $logFile = Require-File (Safe-Child (Join-Path $assets 'log_configs') $logging.file.id)

        $jvm += ([string]$logging.argument).Replace('${path}', $logFile)
    }

    $cleanJvm = New-Object 'System.Collections.Generic.List[string]'

    foreach ($arg in @($jvm)) {

        if ($null -eq $arg -or [string]::IsNullOrWhiteSpace([string]$arg)) {
            continue
        }

        $cleanJvm.Add([string]$arg)
    }

    $jvm = @($cleanJvm.ToArray())

    $main = [string](Get-Property $meta 'mainClass')
    $main = $main.Trim()

    if ($main -notmatch '^[A-Za-z_$][A-Za-z0-9_$]*(\.[A-Za-z_$][A-Za-z0-9_$]*)+$') {
        throw "Invalid mainClass in version JSON: <$main>"
    }

    # ==========================================
    # CANONICAL CLASSPATH
    # ==========================================

    $canonicalCP = ([string[]]$cp.ToArray()) -join ';'

    if ([string]::IsNullOrWhiteSpace($canonicalCP)) {
        throw 'Computed classpath is empty.'
    }

    $normalizedJvm = New-Object 'System.Collections.Generic.List[string]'

    for ($i = 0; $i -lt $jvm.Count; $i++) {

        $arg = [string]$jvm[$i]

        if ($arg -in @('-cp', '-classpath', '--class-path')) {
            $i++
            continue
        }

        if ($arg.StartsWith('--class-path=') -or $arg.StartsWith('-Djava.class.path=')) {
            continue
        }

        if (-not [string]::IsNullOrWhiteSpace($arg)) {
            $normalizedJvm.Add($arg)
        }
    }

    $normalizedJvm.Add('-cp')
    $normalizedJvm.Add($canonicalCP)

    $jvm = @($normalizedJvm.ToArray())

    # ==========================================
    # MAIN CLASS VERIFICATION
    # ==========================================

    Write-Host "[6/8] Verifying main class..." -ForegroundColor Cyan

    $mainEntry = $main.Replace('.', '/') + '.class'
    $mainJar = $null

    foreach ($jar in $cp) {

        try {

            $archive = [IO.Compression.ZipFile]::OpenRead($jar)

            try {
                if ($null -ne $archive.GetEntry($mainEntry)) {
                    $mainJar = $jar
                }
            }
            finally {
                $archive.Dispose()
            }
        }
        catch {
            throw "Invalid classpath JAR: $jar. $($_.Exception.Message)"
        }

        if ($mainJar) {
            break
        }
    }

    if (-not $mainJar) {
        throw "Class $mainEntry is absent from all $($cp.Count) classpath JARs."
    }

    Write-Host "Main class found in: $mainJar"
    Write-Host "Classpath entries: $($cp.Count)"

    [IO.File]::WriteAllLines(
        (Join-Path $logDir 'classpath.txt'),
        [string[]]$cp.ToArray(),
        [Text.Encoding]::UTF8
    )

    # ==========================================
    # OFFLINE GAME OPTIONS
    # ==========================================

    $offlineOptions = [ordered]@{

        '--username' = [string]$Username
        '--version' = [string]$Version
        '--gameDir' = [string]$GameDir
        '--assetsDir' = [string]$assets
        '--assetIndex' = [string]$assetId
        '--uuid' = [string]$uuid
        '--accessToken' = '0'
        '--userType' = 'legacy'
        '--versionType' = [string](Get-Property $meta 'type' 'release')
    }

    $gameArgs = New-Object 'System.Collections.Generic.List[string]'

    for ($i = 0; $i -lt @($game).Count; $i++) {

        $token = [string]$game[$i]
        $option = ($token -split '=', 2)[0]

        if ($offlineOptions.Contains($option)) {

            if (
                $token.IndexOf('=') -lt 0 -and
                $i + 1 -lt @($game).Count -and
                -not ([string]$game[$i + 1]).StartsWith('--')
            ) {
                $i++
            }

            continue
        }

        if ($null -ne $game[$i]) {
            $gameArgs.Add($token)
        }
    }

    foreach ($option in $offlineOptions.Keys) {

        $value = [string]$offlineOptions[$option]

        if ([string]::IsNullOrWhiteSpace($value)) {
            throw "Empty required game option: $option"
        }

        $gameArgs.Add([string]$option)
        $gameArgs.Add($value)
    }

    $game = @($gameArgs.ToArray())

    # ==========================================
    # LAUNCH
    # ==========================================

    Write-Host "[7/8] Preparing Minecraft..." -ForegroundColor Cyan

    Write-Host "Game arguments: $($game.Count) tokens"
    Write-Host "Offline version: $Version"
    Write-Host "Username: $Username"

    $all = @($jvm) + @($main) + @($game)

    $debugLines = New-Object 'System.Collections.Generic.List[string]'

    $debugLines.Add("Java: $JavaPath")
    $debugLines.Add("Main class: <$main>")

    for ($i = 0; $i -lt $all.Count; $i++) {

        $section = if ($i -lt $jvm.Count) {
            'JVM'
        }
        elseif ($i -eq $jvm.Count) {
            'MAIN'
        }
        else {
            'GAME'
        }

        $debugLines.Add(('{0}[{1}] = <{2}>' -f $section, $i, [string]$all[$i]))
    }

    [IO.File]::WriteAllLines(
        (Join-Path $logDir 'launch-arguments.txt'),
        $debugLines.ToArray(),
        [Text.Encoding]::UTF8
    )

    # Java argument file
    if ($major -ge 9) {

        $argFile = Join-Path $nativeDir 'java-arguments.txt'

        $argLines = @(
            $all | ForEach-Object {
                '"' + ([string]$_).Replace('\', '\\').Replace('"', '\"').Replace("`r", '\r').Replace("`n", '\n').Replace("`t", '\t') + '"'
            }
        )

        [IO.File]::WriteAllLines(
            $argFile,
            [string[]]$argLines,
            (New-Object Text.UTF8Encoding($false))
        )

        $command = '"' + ('@' + $argFile) + '"'
    }
    else {

        function Quote-Arg([string]$a) {

            return '"' + ([regex]::Replace(
                ([regex]::Replace($a, '(\\*)"', '$1$1\"')),
                '(\\+)$',
                '$1$1'
            )) + '"'
        }

        $command = ($all | ForEach-Object {
            Quote-Arg ([string]$_)
        }) -join ' '
    }

    if ($command.Length -gt 30000) {
        throw 'Command line too long.'
    }

    Write-Host ""
    Write-Host "[8/8] Starting Minecraft..." -ForegroundColor Green
    Write-Host ""

    Write-Host "Java: $JavaPath"
    Write-Host "Minecraft: $Version"
    Write-Host "Player: $Username"

    $pi = New-Object Diagnostics.ProcessStartInfo

    $pi.FileName = $JavaPath
    $pi.Arguments = $command
    $pi.WorkingDirectory = $GameDir
    $pi.UseShellExecute = $false

    $process = [Diagnostics.Process]::Start($pi)

    $process.WaitForExit()

    if ($process.ExitCode -ne 0) {
        throw "Minecraft exited with code $($process.ExitCode). See .minecraft\logs\latest.log and launcher.log."
    }

    Write-Host ""
    Write-Host "Minecraft closed successfully." -ForegroundColor Green

}
catch {

    Write-Host ""
    Write-Host "============================================" -ForegroundColor Red
    Write-Host "             LAUNCH ERROR" -ForegroundColor Red
    Write-Host "============================================" -ForegroundColor Red

    Write-Host ""
    Write-Host $_.Exception.Message -ForegroundColor Red

    Write-Host ""
    Write-Host "Launcher log:"
    Write-Host $launcherLog

    Write-Host ""
    Write-Host "Press Enter to close."
    [void](Read-Host)
}
finally {

    if ($nativeDir -and (Test-Path -LiteralPath $nativeDir)) {

        Remove-Item -LiteralPath $nativeDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    Stop-Transcript | Out-Null
}
