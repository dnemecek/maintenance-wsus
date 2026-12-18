<#
.SYNOPSIS
    Nainstaluje a nastavi novy server WSUS na zelene louce (Windows Server 2022, WID).

.DESCRIPTION
    Cil: novy server WSUS pripraveny ke schvalovani jen potrebnych aktualizaci (Approve-NeededWsusUpdate).
    Kroky (kazdy jen kdyz stav nesouhlasi, opakovane spusteni nic nezmeni):
    - Role UpdateServices s nastroji, wsusutil postinstall CONTENT_DIR (databaze WID zustava na C:).
    - Jazyky cs, en; soubory lokalne a jen pro schvalene aktualizace (HostBinariesOnMicrosoftUpdate=false,
      DownloadUpdateBinariesAsNeeded=true), bez express souboru; automaticke revize a zamitani expirovanych;
      automaticke schvalovani aktualizaci samotneho WSUS.
    - Vypne vsechna pravidla automatickeho schvalovani (ApplyRule nikdy nevola).
    - Synchronizace jen kategorii (kdyz server produkty ze souboru nezna), pak produkty a klasifikace podle ID
      ze souboru. Kdyz je products.txt prazdny, zapise seznam dostupnych produktu do available-products.txt
      a produkty nenastavi (vyber dopln a spust znovu).
    - Rezim zarazovani pocitacu (parametr), skupiny z groups.txt (nepovinny).
    - Plan synchronizace 1x denne v zadany cas (UTC).
    - IIS: WsusPool podle WSUS best practices, kontrola typu .msu a .wim (jen varovani).
    Vstup: slozka config (classifications.txt predvyplneny, products.txt vyplni spravce, groups.txt nepovinny).
    Vystup je Ansible-ready: logy jen do souboru (anglicky, ASCII), na stdout jen jeden radek
    JSON {changed, reboot_required, msg}.

.PARAMETER ContentDir
    Koren obsahu WSUS na datovem disku, napr. D:\WSUS. Slozka se vytvori.

.PARAMETER ConfigPath
    Slozka se soubory classifications.txt, products.txt (ID, jedno na radek) a nepovinnym groups.txt (nazvy skupin).
    Vychozi: config vedle skriptu.

.PARAMETER TargetingMode
    Zarazovani pocitacu do skupin: Client (podle GPO, vychozi) nebo Server (v konzoli).

.PARAMETER SyncTimeUtc
    Cas denni synchronizace v UTC (HH:mm). Vychozi 02:00.

.PARAMETER StartSync
    Po nastaveni spusti plnou synchronizaci.

.EXAMPLE
    .\Install-WsusServer.cmd -ContentDir D:\WSUS -StartSync

.NOTES
    Nazev: Install-WsusServer.ps1
    Autor: David Nemecek
    Vytvoreno: 2026-12-18
    Verze: 1.0
    Mantinely: bezi lokalne na novem serveru jako spravce; Windows Server 2022, WID; ceska i anglicka
               lokalizace (vse podle ID); nemeni IP, GPO ani Nginx; nevytvari indexy SUSDB (sada maintenance-wsus).
    Kontrola: logs\main.log, logs\detail_<cas>_<PID>.log; stdout = JSON; navratovy kod 0 = bez chyby, 1 = chyba.
    Historie zmen:
      1.0  2026-12-18  Vytvoreni podle postupu nasazeni WSUS (zelena louka).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$ContentDir,
    [string]$ConfigPath,
    [ValidateSet('Client', 'Server')][string]$TargetingMode = 'Client',
    [ValidatePattern('^([01]\d|2[0-3]):[0-5]\d$')][string]$SyncTimeUtc = '02:00',
    [switch]$StartSync
)

$ErrorActionPreference = 'Stop'
# Windows PowerShell 5.1 nema $PSScriptRoot ve vychozich hodnotach parametru, vychozi cesta se doplni az zde.
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config' }
# Ukazatel prubehu (Install-WindowsFeature, Invoke-WebRequest) nejde presmerovat a rusil by JSON na stdout.
$ProgressPreference = 'SilentlyContinue'

#region Logovani
$script:LogFolder = Join-Path $PSScriptRoot 'logs'
$script:Clock = [System.Diagnostics.Stopwatch]::StartNew()
$script:Invariant = [System.Globalization.CultureInfo]::InvariantCulture
$script:MainLog = Join-Path $script:LogFolder 'main.log'
$script:DetailLog = Join-Path $script:LogFolder ('detail_{0}_{1}.log' -f (Get-Date).ToString('yyyyMMdd_HHmmss', $script:Invariant), $PID)
# Technicke konstanty (zadavatel je nemeni).
$script:WSUSUTIL = Join-Path $env:ProgramFiles 'Update Services\Tools\WsusUtil.exe'
$script:CATEGORY_SYNC_TIMEOUT_MINUTES = 120

function ConvertTo-Ascii {
    <#
    .SYNOPSIS
        Prevede text na ASCII: odstrani diakritiku, ostatni ne-ASCII znaky nahradi otaznikem.
    .NOTES
        Mantinely: nazvy z ceske lokalizace obsahuji diakritiku; logy a JSON jen ASCII (ansible_ready).
        Kontrola: 'Vsechny pocitace' s diakritikou -> 'Vsechny pocitace'.
    #>
    param([string]$Text)
    return ($Text.Normalize([System.Text.NormalizationForm]::FormD) -replace '\p{Mn}', '' -replace '[^\x20-\x7E]', '?')
}

function Add-Log {
    <#
    .SYNOPSIS
        Zapise radek do detailniho logu, s -Main i do hlavniho. Na stdout nepise nic.
    .NOTES
        Mantinely: format [YYYY-MM-DD HH:mm:ss.fff] (+n.nnn) [LEVEL] Message; ASCII; stdout vyhrazen pro JSON.
        Kontrola: radek je v souboru logu.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [ValidateSet('INFO', 'WARNING', 'ERROR', 'FATAL')][string]$Level = 'INFO',
        [switch]$Main
    )
    $time = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff', $script:Invariant)
    $line = ConvertTo-Ascii ('[{0}] (+{1}) [{2}] {3}' -f $time, $script:Clock.Elapsed.TotalSeconds.ToString('0.000', $script:Invariant), $Level, $Message)
    if ($Main) { Add-Content -LiteralPath $script:MainLog -Value $line -Encoding ASCII }
    Add-Content -LiteralPath $script:DetailLog -Value $line -Encoding ASCII
}

function Read-IdList {
    <#
    .SYNOPSIS
        Nacte ze souboru v ConfigPath neprazdne radky jako Guid.
    .NOTES
        Mantinely: chybejici soubor = prazdny seznam; neplatny Guid zastavi beh pred jakoukoli zmenou vyberu.
        Kontrola: pocet vracenych Guid = pocet neprazdnych radku.
    #>
    param([string]$Name)
    $Path = Join-Path $ConfigPath $Name
    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    return @(Get-Content -LiteralPath (Join-Path $ConfigPath $Name) | Where-Object { $_.Trim() } | ForEach-Object { [guid]$_.Trim() })
}

function Test-SameIdSet {
    <#
    .SYNOPSIS
        Vrati $true, kdyz dve mnoziny Guid obsahuji stejne prvky.
    .NOTES
        Kontrola: (a,b) vs (b,a) -> $true; (a) vs (a,b) -> $false.
    #>
    param([guid[]]$Left, [guid[]]$Right)
    return (-not (Compare-Object @($Left | Sort-Object -Unique) @($Right | Sort-Object -Unique)))
}
#endregion

#region Hlavni beh
$ExitCode = 0
$Changed = $false
$Reboot = $false
$Warnings = 0
. {
    try {
        New-Item -ItemType Directory -Path $script:LogFolder -Force | Out-Null
        Add-Log ('Start. ContentDir: {0}, ConfigPath: {1}, SyncTimeUtc: {2}' -f $ContentDir, $ConfigPath, $SyncTimeUtc) -Main
        # Vstupy se nactou pred prvni zmenou: chybejici nebo vadny soubor nic nezmeni.
        $Products = Read-IdList 'products.txt'
        $Classifications = Read-IdList 'classifications.txt'
        if (-not $Classifications.Count) { throw 'classifications.txt is missing or empty' }
        $GroupsFile = Join-Path $ConfigPath 'groups.txt'
        $Groups = @(if (Test-Path -LiteralPath $GroupsFile) { Get-Content -LiteralPath $GroupsFile -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { $_.Trim() } })

        # 1. Role a postinstall
        if (-not (Get-WindowsFeature -Name UpdateServices).Installed) {
            $Result = Install-WindowsFeature -Name UpdateServices -IncludeManagementTools
            if (-not $Result.Success) { throw 'Install-WindowsFeature UpdateServices failed' }
            $Changed = $true
            if ($Result.RestartNeeded -eq 'Yes') { $Reboot = $true }
            Add-Log 'Role UpdateServices installed' -Main
        }
        Import-Module UpdateServices
        $Wsus = $null
        try { $Wsus = Get-WsusServer } catch { Add-Log ('WSUS not configured yet: {0}' -f $_.Exception.Message) }
        if (-not $Wsus) {
            New-Item -ItemType Directory -Path $ContentDir -Force | Out-Null
            # Pri Stop by kazdy radek stderr nativniho programu ukoncil beh pred kontrolou navratoveho kodu.
            $ErrorActionPreference = 'Continue'
            $Out = & $script:WSUSUTIL postinstall "CONTENT_DIR=$ContentDir" 2>&1 | Out-String
            $Rc = $LASTEXITCODE
            $ErrorActionPreference = 'Stop'
            if ($Rc -ne 0) { throw ('wsusutil postinstall exit {0}: {1}' -f $Rc, ($Out -replace '\s+', ' ')) }
            $Changed = $true
            $Wsus = Get-WsusServer
            Add-Log 'wsusutil postinstall done' -Main
        }
        # Typ vyctu je dostupny az po Import-Module UpdateServices.
        $Targeting = [Microsoft.UpdateServices.Administration.TargetingMode]$TargetingMode

        # 2. Konfigurace serveru
        $Config = $Wsus.GetConfiguration()
        $Langs = @($Config.GetEnabledUpdateLanguages())
        $Wanted = [ordered]@{ HostBinariesOnMicrosoftUpdate = $false; DownloadUpdateBinariesAsNeeded = $true; DownloadExpressPackages = $false
            AutoRefreshUpdateApprovals = $true; AutoRefreshUpdateApprovalsDeclineExpired = $true; AutoApproveWsusInfrastructureUpdates = $true
            TargetingMode = $Targeting }
        $Diff = @($Wanted.Keys | Where-Object { $Config.$_ -ne $Wanted[$_] })
        $LangOk = (-not $Config.AllUpdateLanguagesEnabled) -and $Langs.Count -eq 2 -and $Langs -contains 'cs' -and $Langs -contains 'en'
        if ($Diff.Count -or -not $LangOk) {
            foreach ($Key in $Wanted.Keys) { $Config.$Key = $Wanted[$Key] }
            $LangList = New-Object System.Collections.Specialized.StringCollection
            [void]$LangList.Add('cs'); [void]$LangList.Add('en')
            $Config.AllUpdateLanguagesEnabled = $false
            $Config.SetEnabledUpdateLanguages($LangList)
            $Config.Save()
            $Changed = $true
            Add-Log ('Configuration saved. Changed: {0}; languages fixed: {1}' -f ($Diff -join ','), (-not $LangOk)) -Main
        }

        # 3. Pravidla automatickeho schvalovani vypnout
        foreach ($Rule in @($Wsus.GetInstallApprovalRules() | Where-Object { $_.Enabled })) {
            $Rule.Enabled = $false
            $Rule.Save()
            $Changed = $true
            Add-Log ('Approval rule {0} disabled' -f $Rule.Id) -Main
        }

        # 4. Kategorie: synchronizace jen kategorii, kdyz server zadne produkty nezna
        $Subscription = $Wsus.GetSubscription()
        # Produkt neznamy serveru (cerstva instalace): GetUpdateCategory vyhodi vyjimku.
        $Unknown = @($Products | Where-Object { try { [void]$Wsus.GetUpdateCategory($_); $false } catch { $true } })
        if ($Unknown.Count -or -not $Products.Count) {
            $Subscription.StartSynchronizationForCategoryOnly()
            $Changed = $true
            Add-Log 'Category-only synchronization started' -Main
            $Deadline = (Get-Date).AddMinutes($script:CATEGORY_SYNC_TIMEOUT_MINUTES)
            do { Start-Sleep -Seconds 30 } while ($Subscription.GetSynchronizationStatus() -ne 'NotProcessing' -and (Get-Date) -lt $Deadline)
            if ($Subscription.GetSynchronizationStatus() -ne 'NotProcessing') { throw 'Category-only synchronization timed out' }
            Add-Log ('Category-only synchronization finished ({0} products were unknown)' -f $Unknown.Count) -Main
        }
        $ProductsMissing = -not $Products.Count
        if ($ProductsMissing) {
            # Zelena louka bez vyberu: seznam produktu pro spravce, produkty se nenastavi.
            $Available = @($Wsus.GetUpdateCategories() | Where-Object { $_.Type -eq 'Product' } | Sort-Object Title | ForEach-Object { '{0} | {1}' -f $_.Id, $_.Title })
            Set-Content -LiteralPath (Join-Path $ConfigPath 'available-products.txt') -Value $Available -Encoding UTF8
            $Warnings++
            Add-Log ('products.txt is empty: {0} products listed in available-products.txt, products not set' -f $Available.Count) -Level WARNING -Main
            $Products = @($Subscription.GetUpdateCategories() | ForEach-Object { $_.Id })
        }
        $CurrentP = @($Subscription.GetUpdateCategories() | ForEach-Object { $_.Id })
        $CurrentC = @($Subscription.GetUpdateClassifications() | ForEach-Object { $_.Id })
        if (-not (Test-SameIdSet $CurrentP $Products) -or -not (Test-SameIdSet $CurrentC $Classifications)) {
            # Vse se nacte pred ulozenim: neznamy Guid vyhodi vyjimku a vyber zustane beze zmeny.
            $PColl = New-Object Microsoft.UpdateServices.Administration.UpdateCategoryCollection
            foreach ($Id in $Products) { [void]$PColl.Add($Wsus.GetUpdateCategory($Id)) }
            $CColl = New-Object Microsoft.UpdateServices.Administration.UpdateClassificationCollection
            foreach ($Id in $Classifications) { [void]$CColl.Add($Wsus.GetUpdateClassification($Id)) }
            $Subscription.SetUpdateCategories($PColl)
            $Subscription.SetUpdateClassifications($CColl)
            $Subscription.Save()
            $Changed = $true
            Add-Log ('Products {0}, classifications {1} saved' -f $PColl.Count, $CColl.Count) -Main
        }

        # 5. Skupiny
        $Existing = @($Wsus.GetComputerTargetGroups() | ForEach-Object { $_.Name })
        foreach ($Name in @($Groups | Where-Object { $Existing -notcontains $_ })) {
            [void]$Wsus.CreateComputerTargetGroup($Name)
            $Changed = $true
            Add-Log ('Group created: {0}' -f $Name) -Main
        }

        # 6. Plan synchronizace (TimeOfDay je UTC)
        $Time = [TimeSpan]::ParseExact($SyncTimeUtc, 'hh\:mm', $script:Invariant)
        # Bez vyberu produktu se automaticka synchronizace nezapne (stahovala by metadata vychoziho vyberu).
        if (-not $ProductsMissing -and (-not $Subscription.SynchronizeAutomatically -or $Subscription.SynchronizeAutomaticallyTimeOfDay -ne $Time -or $Subscription.NumberOfSynchronizationsPerDay -ne 1)) {
            $Subscription.SynchronizeAutomatically = $true
            $Subscription.SynchronizeAutomaticallyTimeOfDay = $Time
            $Subscription.NumberOfSynchronizationsPerDay = 1
            $Subscription.Save()
            $Changed = $true
            Add-Log ('Sync schedule set: daily {0} UTC' -f $SyncTimeUtc) -Main
        }

        # 7. IIS: WsusPool podle best practices, MIME .msu a .wim
        Import-Module WebAdministration
        $Pool = 'IIS:\AppPools\WsusPool'
        $PoolWanted = [ordered]@{ 'queueLength' = 2000; 'processModel.idleTimeout' = [TimeSpan]::Zero; 'processModel.pingingEnabled' = $false
            'recycling.periodicRestart.time' = [TimeSpan]::Zero; 'recycling.periodicRestart.memory' = 0; 'recycling.periodicRestart.privateMemory' = 0 }
        $PoolChanged = $false
        $PoolItem = Get-Item -Path $Pool
        foreach ($Key in $PoolWanted.Keys) {
            # Vnorena vlastnost (processModel.idleTimeout) se cte postupne po castech nazvu.
            $Value = $PoolItem
            foreach ($Part in $Key.Split('.')) { $Value = $Value.$Part }
            if ($Value -ne $PoolWanted[$Key]) { Set-ItemProperty -Path $Pool -Name $Key -Value $PoolWanted[$Key]; $PoolChanged = $true }
        }
        if ($PoolChanged) { Restart-WebAppPool -Name WsusPool; $Changed = $true; Add-Log 'WsusPool settings applied' -Main }
        # Typy .msu a .wim pridava na web WSUS kumulativni aktualizace; rucni pridani na urovni serveru
        # by po CU vytvorilo duplicitni mimeMap (chyba 500), proto jen kontrola v platne konfiguraci /Content.
        $Site = (Get-Website | Where-Object { $_.bindings.Collection.bindingInformation -match ':8530:' }).Name
        $Static = @(Get-WebConfigurationProperty -PSPath "IIS:\Sites\$Site\Content" -Filter 'system.webServer/staticContent' -Name collection | ForEach-Object { $_.fileExtension })
        foreach ($Ext in @('.msu', '.wim' | Where-Object { $Static -notcontains $_ })) {
            $Warnings++
            Add-Log ('MIME {0} missing: install latest CU (adds it on WSUS site), do not add on server level' -f $Ext) -Level WARNING -Main
        }

        # 8. Kontrola SelfUpdate (Win7, 2008 R2, 2012 R2): jen varovani
        try { [void](Invoke-WebRequest -Uri 'http://localhost:8530/selfupdate/wuident.cab' -Method Head -UseBasicParsing) }
        catch { $Warnings++; Add-Log ('SelfUpdate check failed: {0}' -f $_.Exception.Message) -Level WARNING -Main }

        # 9. Plna synchronizace na vyzadani
        # Bez vyberu produktu by plna synchronizace stahovala metadata vsech produktu.
        if ($StartSync -and -not $ProductsMissing -and $Subscription.GetSynchronizationStatus() -eq 'NotProcessing') {
            $Subscription.StartSynchronization()
            $Changed = $true
            Add-Log 'Full synchronization started' -Main
        }
        $Msg = 'Done. Changed: {0}, warnings: {1}' -f $Changed, $Warnings
        Add-Log $Msg -Main
    }
    catch {
        $ExitCode = 1
        $Msg = 'Run failed: {0}: {1}' -f $_.Exception.GetType().FullName, $_.Exception.Message
        try { Add-Log ('{0} | {1}' -f $Msg, ($_.ScriptStackTrace -replace '\r?\n', ' <- ')) -Level FATAL -Main }
        catch { $Msg = '{0}; logging failed: {1}' -f $Msg, $_.Exception.Message }
    }
} *> $null
[ordered]@{ changed = $Changed; reboot_required = $Reboot; msg = (ConvertTo-Ascii $Msg) } | ConvertTo-Json -Compress
exit $ExitCode
#endregion
