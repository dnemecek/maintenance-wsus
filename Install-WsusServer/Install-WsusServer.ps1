<#
.SYNOPSIS
    Nainstaluje a nastavi novy server WSUS na zelene louce (Windows Server 2022, WID).

.DESCRIPTION
    Cil: novy server WSUS pripraveny ke schvalovani jen potrebnych aktualizaci (Approve-NeededWsusUpdate).
    Kroky (kazdy jen kdyz stav nesouhlasi, opakovane spusteni nic nezmeni):
    - Role UpdateServices s nastroji, wsusutil postinstall CONTENT_DIR (databaze WID zustava na C:).
    - Jazyky cs, en; soubory lokalne a jen pro schvalene aktualizace (HostBinariesOnMicrosoftUpdate=false,
      DownloadUpdateBinariesAsNeeded=true), bez express souboru; automaticke revize a zamitani expirovanych;
      automaticke schvalovani aktualizaci samotneho WSUS; uvodni konfigurace oznacena jako hotova (konzole neotevira pruvodce).
    - Vypne vsechna pravidla automatickeho schvalovani (ApplyRule nikdy nevola).
    - Synchronizace jen kategorii (kdyz server produkty ze souboru nezna), pak produkty a klasifikace podle ID
      ze souboru. Kdyz je products.txt prazdny, zapise seznam dostupnych produktu do available-products.txt
      a produkty nenastavi (vyber dopln a spust znovu). S -SelectProducts se produkty zaskrtnou v okne
      (Select-CheckedItem) a ulozi do products.txt.
    - Rezim zarazovani pocitacu (parametr), skupiny z groups.txt (nepovinny).
    - Plan synchronizace 1x denne v zadany cas (UTC).
    - IIS: WsusPool podle WSUS best practices, kontrola typu .msu a .wim (jen varovani).
    - Microsoft Defender: vyjimky pro ContentDir\WsusContent a slozku databaze WID (bez Defenderu jen varovani).
    - ClientWebService: limit pozadavku klienta 4 MB (maxReceivedMessageSize, maxBufferSize ve Web.config).
    - WID: limit pameti (max server memory), vychozi 30 % fyzicke pameti; WsusPool zustava bez limitu.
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

.PARAMETER SelectProducts
    Interaktivni vyber produktu v okne se zaskrtavacimi policky a filtrem (jen server s grafickym rozhranim).
    Aktualni produkty jsou predem zaskrtnute. Zaskrtnute ulozi do products.txt a nastavi. Storno nebo nic
    nezaskrtnuto skonci chybou a vyber produktu nezmeni.
    Pro GPO a Ansible se nepouziva; tam plati products.txt.

.PARAMETER WidMaxMemoryMB
    Limit pameti WID (max server memory) v MB: 0 = automaticky (vychozi), jinak nejmene 1024.
    Automaticky = 30 % fyzicke pameti zaokrouhlene na 1024 MB (40 GB -> 12288 MB), nejmene 1024 MB.
    Zapne show advanced options (pokrocila volba) a ponecha ji zapnutou.

.EXAMPLE
    .\Install-WsusServer.cmd -ContentDir D:\WSUS -StartSync

.EXAMPLE
    .\Install-WsusServer.cmd -ContentDir D:\WSUS -SelectProducts -StartSync

.NOTES
    Nazev: Install-WsusServer.ps1
    Autor: David Nemecek
    Vytvoreno: 2026-12-18
    Verze: 1.6
    Mantinely: bezi lokalne na novem serveru jako spravce; Windows Server 2022, WID; ceska i anglicka
               lokalizace (vse podle ID); nemeni IP, GPO ani Nginx; nevytvari indexy SUSDB (sada maintenance-wsus).
    Kontrola: logs\main.log, logs\detail_<cas>_<PID>.log; stdout = JSON; navratovy kod 0 = bez chyby, 1 = chyba.
    Historie zmen:
      1.0  2026-12-18  Vytvoreni podle postupu nasazeni WSUS (zelena louka).
      1.1  2026-12-18  Sdilene funkce (Add-Log, ConvertTo-Ascii, Write-RunLog) z ps-common, submodul common/.
      1.2  2026-12-18  Prepinac -SelectProducts: vyber produktu zaskrtnutim v okne (Select-CheckedItem z ps-common), ulozeni do products.txt.
      1.3  2026-12-19  Vyjimky Microsoft Defender pro obsah WSUS a databazi WID.
      1.4  2026-12-19  ClientWebService: limit pozadavku klienta 4 MB (HTTP 413 nad 1 MB).
      1.5  2026-12-20  WID: limit pameti (max server memory), parametr -WidMaxMemoryMB.
      1.6  2026-12-21  OobeInitialized: konzole po nasazeni neotevira Pruvodce konfiguraci.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$ContentDir,
    [string]$ConfigPath,
    [ValidateSet('Client', 'Server')][string]$TargetingMode = 'Client',
    [ValidatePattern('^([01]\d|2[0-3]):[0-5]\d$')][string]$SyncTimeUtc = '02:00',
    [switch]$StartSync,
    [switch]$SelectProducts,
    [ValidateScript({ $_ -eq 0 -or $_ -ge 1024 })][int]$WidMaxMemoryMB = 0
)

$ErrorActionPreference = 'Stop'
# Windows PowerShell 5.1 nema $PSScriptRoot ve vychozich hodnotach parametru, vychozi cesta se doplni az zde.
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config' }
# Ukazatel prubehu (Install-WindowsFeature, Invoke-WebRequest) nejde presmerovat a rusil by JSON na stdout.
$ProgressPreference = 'SilentlyContinue'

#region Logovani
$script:LogFolder = Join-Path $PSScriptRoot 'logs'
$script:StartTime = Get-Date
$script:Invariant = [System.Globalization.CultureInfo]::InvariantCulture
$script:MainLog = Join-Path $script:LogFolder 'main.log'
$script:DetailLog = Join-Path $script:LogFolder ('detail_{0}_{1}.log' -f (Get-Date).ToString('yyyyMMdd_HHmmss', $script:Invariant), $PID)
# Technicke konstanty (zadavatel je nemeni).
$script:WSUSUTIL = Join-Path $env:ProgramFiles 'Update Services\Tools\WsusUtil.exe'
$script:CATEGORY_SYNC_TIMEOUT_MINUTES = 120
# Databaze WID je dostupna jen pres pojmenovanou rouru (Microsoft, WSUS maintenance guide).
# Limit pozadavku klienta = vychozi httpRuntime maxRequestLength (4096 KB); vychozi 1 MB vraci klientum HTTP 413.
$script:CLIENT_MESSAGE_BYTES = 4194304
# Podil fyzicke pameti pro WID; zbytek pro cache WSUS v IIS (Microsoft: ustali se kolem 14 GB) a system.
$script:WID_MEMORY_SHARE = 0.3
$script:WID_MEMORY_MIN_MB = 1024
$script:WID_CONNECTION = 'Server=np:\\.\pipe\MICROSOFT##WID\tsql\query;Database=SUSDB;Integrated Security=True'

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
        # Sdilene funkce z ps-common (submodul common/).
        foreach ($Module in 'Add-Log', 'ConvertTo-Ascii', 'Select-CheckedItem', 'Write-RunLog') { . (Join-Path $PSScriptRoot ('common\{0}.ps1' -f $Module)) }
        $PSDefaultParameterValues['Write-RunLog:MainLog'] = $script:MainLog
        $PSDefaultParameterValues['Write-RunLog:DetailLog'] = $script:DetailLog
        $PSDefaultParameterValues['Write-RunLog:StartTime'] = $script:StartTime
        New-Item -ItemType Directory -Path $script:LogFolder -Force | Out-Null
        Write-RunLog ('Start. ContentDir: {0}, ConfigPath: {1}, SyncTimeUtc: {2}' -f $ContentDir, $ConfigPath, $SyncTimeUtc) -Main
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
            Write-RunLog 'Role UpdateServices installed' -Main
        }
        Import-Module UpdateServices
        $Wsus = $null
        try { $Wsus = Get-WsusServer } catch { Write-RunLog ('WSUS not configured yet: {0}' -f $_.Exception.Message) }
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
            Write-RunLog 'wsusutil postinstall done' -Main
        }
        # Typ vyctu je dostupny az po Import-Module UpdateServices.
        $Targeting = [Microsoft.UpdateServices.Administration.TargetingMode]$TargetingMode

        # 2. Konfigurace serveru
        $Config = $Wsus.GetConfiguration()
        $Langs = @($Config.GetEnabledUpdateLanguages())
        $Wanted = [ordered]@{ HostBinariesOnMicrosoftUpdate = $false; DownloadUpdateBinariesAsNeeded = $true; DownloadExpressPackages = $false
            AutoRefreshUpdateApprovals = $true; AutoRefreshUpdateApprovalsDeclineExpired = $true; AutoApproveWsusInfrastructureUpdates = $true
            TargetingMode = $Targeting; OobeInitialized = $true }
        # OobeInitialized: uvodni konfigurace hotova, konzole pak neotevira Pruvodce konfiguraci. Vlastnost v dokumentaci
        # API Microsoftu neni; stejne ji nastavuje modul UpdateServicesDsc. Ulozeni behem synchronizace WSUS odmitne.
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
            Write-RunLog ('Configuration saved. Changed: {0}; languages fixed: {1}' -f ($Diff -join ','), (-not $LangOk)) -Main
        }

        # 3. Pravidla automatickeho schvalovani vypnout
        foreach ($Rule in @($Wsus.GetInstallApprovalRules() | Where-Object { $_.Enabled })) {
            $Rule.Enabled = $false
            $Rule.Save()
            $Changed = $true
            Write-RunLog ('Approval rule {0} disabled' -f $Rule.Id) -Main
        }

        # 4. Kategorie: synchronizace jen kategorii, kdyz server zadne produkty nezna
        $Subscription = $Wsus.GetSubscription()
        # Produkt neznamy serveru (cerstva instalace): GetUpdateCategory vyhodi vyjimku.
        $Unknown = @($Products | Where-Object { try { [void]$Wsus.GetUpdateCategory($_); $false } catch { $true } })
        if ($Unknown.Count -or -not $Products.Count) {
            $Subscription.StartSynchronizationForCategoryOnly()
            $Changed = $true
            Write-RunLog 'Category-only synchronization started' -Main
            $Deadline = (Get-Date).AddMinutes($script:CATEGORY_SYNC_TIMEOUT_MINUTES)
            do { Start-Sleep -Seconds 30 } while ($Subscription.GetSynchronizationStatus() -ne 'NotProcessing' -and (Get-Date) -lt $Deadline)
            if ($Subscription.GetSynchronizationStatus() -ne 'NotProcessing') { throw 'Category-only synchronization timed out' }
            Write-RunLog ('Category-only synchronization finished ({0} products were unknown)' -f $Unknown.Count) -Main
        }
        if ($SelectProducts) {
            # Aktualni produkty (server i products.txt) jsou v okne predem zaskrtnute.
            $Selected = @($Subscription.GetUpdateCategories() | ForEach-Object { $_.Id }) + $Products
            $All = @($Wsus.GetUpdateCategories() | Where-Object { $_.Type -eq 'Product' } | Sort-Object Title)
            if (-not $All.Count) { throw 'Server knows no products; category synchronization did not deliver any' }
            $Picked = @(Select-CheckedItem -Item $All -Title 'Select WSUS products (filter at top, check products, OK)' -CheckedKey $Selected)
            # Storno nebo nic nezaskrtnuto: konec pred zmenou vyberu produktu.
            if (-not $Picked.Count) { throw 'No product checked in the window; products not changed' }
            $Products = @($Picked | ForEach-Object { [guid]$_.Id })
            Set-Content -LiteralPath (Join-Path $ConfigPath 'products.txt') -Value @($Products | ForEach-Object { $_.ToString() }) -Encoding ASCII
            Write-RunLog ('{0} products selected in the window and written to products.txt' -f $Products.Count) -Main
        }
        $ProductsMissing = -not $Products.Count
        if ($ProductsMissing) {
            # Zelena louka bez vyberu: seznam produktu pro spravce, produkty se nenastavi.
            $Available = @($Wsus.GetUpdateCategories() | Where-Object { $_.Type -eq 'Product' } | Sort-Object Title | ForEach-Object { '{0} | {1}' -f $_.Id, $_.Title })
            Set-Content -LiteralPath (Join-Path $ConfigPath 'available-products.txt') -Value $Available -Encoding UTF8
            $Warnings++
            Write-RunLog ('products.txt is empty: {0} products listed in available-products.txt, products not set' -f $Available.Count) -Level WARNING -Main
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
            Write-RunLog ('Products {0}, classifications {1} saved' -f $PColl.Count, $CColl.Count) -Main
        }

        # 5. Skupiny
        $Existing = @($Wsus.GetComputerTargetGroups() | ForEach-Object { $_.Name })
        foreach ($Name in @($Groups | Where-Object { $Existing -notcontains $_ })) {
            [void]$Wsus.CreateComputerTargetGroup($Name)
            $Changed = $true
            Write-RunLog ('Group created: {0}' -f $Name) -Main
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
            Write-RunLog ('Sync schedule set: daily {0} UTC' -f $SyncTimeUtc) -Main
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
        if ($PoolChanged) { Restart-WebAppPool -Name WsusPool; $Changed = $true; Write-RunLog 'WsusPool settings applied' -Main }
        # Typy .msu a .wim pridava na web WSUS kumulativni aktualizace; rucni pridani na urovni serveru
        # by po CU vytvorilo duplicitni mimeMap (chyba 500), proto jen kontrola v platne konfiguraci /Content.
        $Site = (Get-Website | Where-Object { $_.bindings.Collection.bindingInformation -match ':8530:' }).Name
        $Static = @(Get-WebConfigurationProperty -PSPath "IIS:\Sites\$Site\Content" -Filter 'system.webServer/staticContent' -Name collection | ForEach-Object { $_.fileExtension })
        foreach ($Ext in @('.msu', '.wim' | Where-Object { $Static -notcontains $_ })) {
            $Warnings++
            Write-RunLog ('MIME {0} missing: install latest CU (adds it on WSUS site), do not add on server level' -f $Ext) -Level WARNING -Main
        }

        # 8. Kontrola SelfUpdate (Win7, 2008 R2, 2012 R2): jen varovani
        try { [void](Invoke-WebRequest -Uri 'http://localhost:8530/selfupdate/wuident.cab' -Method Head -UseBasicParsing) }
        catch { $Warnings++; Write-RunLog ('SelfUpdate check failed: {0}' -f $_.Exception.Message) -Level WARNING -Main }

        # 9. Microsoft Defender: vyjimky pro obsah WSUS a databazi WID. Automaticke vyjimky role WSUS
        # vedou na vychozi cesty pod %systemroot%, WID neuvadeji (Microsoft Learn, Defender server exclusions).
        # Slozka databaze se zjisti z WID; kdyz WID neodpovi, nastavi se aspon vyjimka obsahu.
        $DbFolders = @()
        try {
            $Conn = New-Object System.Data.SqlClient.SqlConnection $script:WID_CONNECTION
            $Conn.Open()
            try {
                $Query = $Conn.CreateCommand()
                $Query.CommandText = 'SELECT physical_name FROM sys.database_files'
                $Reader = $Query.ExecuteReader()
                $DbFolders = @(while ($Reader.Read()) { Split-Path -Path $Reader.GetString(0) -Parent })
                $Reader.Close()
            }
            finally { $Conn.Close() }
        }
        catch { $Warnings++; Write-RunLog ('WID database folder not found: {0}' -f $_.Exception.Message) -Level WARNING -Main }
        try {
            $Wanted = @(@(Join-Path $ContentDir 'WsusContent') + $DbFolders | Sort-Object -Unique)
            $ExistingExclusions = @((Get-MpPreference).ExclusionPath)
            $Missing = @($Wanted | Where-Object { $ExistingExclusions -notcontains $_ })
            if ($Missing.Count) {
                Add-MpPreference -ExclusionPath $Missing
                $Changed = $true
                Write-RunLog ('Defender exclusions added: {0}' -f ($Missing -join ', ')) -Main
            }
        }
        catch {
            # Bez Defenderu (odinstalovany, sluzba vypnuta): jen varovani, vyjimky nastavit rucne.
            $Warnings++
            Write-RunLog ('Defender exclusions not set: {0}' -f $_.Exception.Message) -Level WARNING -Main
        }

        # 10. ClientWebService: limit velikosti pozadavku klienta. maxReceivedMessageSize a maxBufferSize shodne
        # (WCF, buffered prenos). Zapis vyzaduje prevzeti vlastnictvi souboru (Microsoft Learn, chyba 80244007);
        # vlastnikem zustane skupina Administrators. Kodovani a BOM souboru se zachovaji.
        try {
            $WebConfig = Join-Path $env:ProgramFiles 'Update Services\WebServices\ClientWebService\Web.config'
            $Bytes = [IO.File]::ReadAllBytes($WebConfig)
            $Bom = $Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF
            $Text = [IO.File]::ReadAllText($WebConfig)
            # Po elementech (binding): obe hodnoty na vetsi z limitu a stavajiciho maxReceivedMessageSize, aby zustaly shodne;
            # strop Int32 (maxBufferSize je int). Regex zasahne i element v komentari, to XML nevadi.
            $Pattern = '<[^>]*\smaxReceivedMessageSize="(\d+)"[^>]*>'
            $Low = @([regex]::Matches($Text, $Pattern) | Where-Object {
                $Target = [Math]::Min([Math]::Max([long]$_.Groups[1].Value, $script:CLIENT_MESSAGE_BYTES), [int]::MaxValue)
                [long]$_.Groups[1].Value -ne $Target -or ($_.Value -match '\smaxBufferSize="(\d+)"' -and [long]$Matches[1] -ne $Target)
            })
            if ($Low.Count) {
                if (-not $Bom -and @($Bytes | Where-Object { $_ -gt 127 }).Count) { throw 'Web.config has non-ASCII characters without BOM' }
                $New = [regex]::Replace($Text, $Pattern, {
                    param($Match)
                    $Target = [Math]::Min([Math]::Max([long]$Match.Groups[1].Value, $script:CLIENT_MESSAGE_BYTES), [int]::MaxValue)
                    $Match.Value -replace '(\s(maxReceivedMessageSize|maxBufferSize))="\d+"', ('$1="{0}"' -f $Target)
                })
                [void][xml]$New
                $Copy = Join-Path $script:LogFolder ('ClientWebService-Web.config_{0}' -f $script:StartTime.ToString('yyyyMMdd_HHmmss', $script:Invariant))
                Copy-Item -LiteralPath $WebConfig -Destination $Copy
                $ErrorActionPreference = 'Continue'
                $Out = & takeown.exe /f $WebConfig /a 2>&1 | Out-String
                $Rc = $LASTEXITCODE
                if (-not $Rc) {
                    $Out = & icacls.exe $WebConfig /grant '*S-1-5-32-544:(F)' 2>&1 | Out-String
                    $Rc = $LASTEXITCODE
                }
                $ErrorActionPreference = 'Stop'
                if ($Rc -ne 0) { throw ('takeown/icacls exit {0}: {1}' -f $Rc, ($Out -replace '\s+', ' ')) }
                [IO.File]::WriteAllText($WebConfig, $New, (New-Object System.Text.UTF8Encoding $Bom))
                $Changed = $true
                Write-RunLog ('ClientWebService message limit set to at least {0} B ({1} bindings), copy: {2}' -f $script:CLIENT_MESSAGE_BYTES, $Low.Count, $Copy) -Main
            }
            $Runtime = [regex]::Match($Text, '<httpRuntime[^>]*\smaxRequestLength="(\d+)"')
            if ($Runtime.Success -and [long]$Runtime.Groups[1].Value * 1024 -lt $script:CLIENT_MESSAGE_BYTES) {
                $Warnings++
                Write-RunLog ('ClientWebService maxRequestLength {0} KB is below the message limit' -f $Runtime.Groups[1].Value) -Level WARNING -Main
            }
        }
        catch { $Warnings++; Write-RunLog ('ClientWebService message limit not set: {0}' -f $_.Exception.Message) -Level WARNING -Main }

        # 11. WID: limit pameti. WsusPool zustava bez limitu (Microsoft, WSUS best practices: Private Memory Limit 0);
        # bez limitu WID zabere skoro vsechnu pamet a server stranku je. Nastaveni plati hned, bez restartu.
        try {
            $WidTarget = $WidMaxMemoryMB
            if (-not $WidTarget) {
                $RamMB = (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1MB
                $WidTarget = [int][Math]::Max($script:WID_MEMORY_MIN_MB, [Math]::Round($RamMB * $script:WID_MEMORY_SHARE / 1024) * 1024)
            }
            $Conn = New-Object System.Data.SqlClient.SqlConnection $script:WID_CONNECTION
            $Conn.Open()
            try {
                $Query = $Conn.CreateCommand()
                $Query.CommandText = "SELECT CONVERT(bigint, value_in_use) FROM sys.configurations WHERE name = 'max server memory (MB)'"
                $WidCurrent = [long]$Query.ExecuteScalar()
                if ($WidCurrent -ne $WidTarget) {
                    # $WidTarget je [int], do textu dotazu se dosazuje jen cislo.
                    $Query.CommandText = "EXEC sp_configure 'show advanced options', 1; RECONFIGURE; EXEC sp_configure 'max server memory (MB)', $WidTarget; RECONFIGURE;"
                    [void]$Query.ExecuteNonQuery()
                    $Changed = $true
                    Write-RunLog ('WID max server memory set: {0} MB (was {1} MB)' -f $WidTarget, $WidCurrent) -Main
                }
            }
            finally { $Conn.Close() }
        }
        catch { $Warnings++; Write-RunLog ('WID memory limit not set: {0}' -f $_.Exception.Message) -Level WARNING -Main }

        # 12. Plna synchronizace na vyzadani
        # Bez vyberu produktu by plna synchronizace stahovala metadata vsech produktu.
        if ($StartSync -and -not $ProductsMissing -and $Subscription.GetSynchronizationStatus() -eq 'NotProcessing') {
            $Subscription.StartSynchronization()
            $Changed = $true
            Write-RunLog 'Full synchronization started' -Main
        }
        $Msg = 'Done. Changed: {0}, warnings: {1}' -f $Changed, $Warnings
        Write-RunLog $Msg -Main
    }
    catch {
        $ExitCode = 1
        $Msg = 'Run failed: {0}: {1}' -f $_.Exception.GetType().FullName, $_.Exception.Message
        try { Write-RunLog ('{0} | {1}' -f $Msg, ($_.ScriptStackTrace -replace '\r?\n', ' <- ')) -Level FATAL -Main }
        catch { $Msg = '{0}; logging failed: {1}' -f $Msg, $_.Exception.Message }
    }
} *> $null
[ordered]@{ changed = $Changed; reboot_required = $Reboot; msg = $(if (Get-Command ConvertTo-Ascii -ErrorAction SilentlyContinue) { ConvertTo-Ascii $Msg } else { $Msg }) } | ConvertTo-Json -Compress
exit $ExitCode
#endregion
