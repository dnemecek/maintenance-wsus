<#
.SYNOPSIS
    Udrzba serveru WSUS (WID): zaloha SUSDB, vlastni indexy, reindex, zamitnuti nepotrebnych nahrazenych, Cleanup Wizard.

.DESCRIPTION
    Cil: maly katalog a rychla databaze WSUS bez zasahu spravce (naplanovana uloha jednou tydne).
    Poradi podle WSUS maintenance guide (Microsoft Learn): zaloha, vlastni indexy, reindex, zamitnuti nahrazenych,
    Server Cleanup Wizard, znovu reindex. Behem udrzby nesmi bezet synchronizace; kdyz bezi, skript nic nezmeni a skonci chybou.
    - Zaloha SUSDB do BackupDir\SUSDB.bak (prepise predchozi). Bez uspesne zalohy dalsi kroky neprobehnou.
    - Vlastni indexy (sql\SUSDBIndexes.sql) jen kdyz zatim neexistuji.
    - Reindex (sql\SUSDBMaint.sql), hlaseni SQL do detailniho logu.
    - Zamitne nahrazene aktualizace (posledni revize), ktere zadny pocitac nema ve stavu NotInstalled, Downloaded,
      Failed ani InstalledPendingReboot.
    - Invoke-WsusServerCleanup se vsemi volbami, pak znovu reindex.
    Vystup je Ansible-ready: logy jen do souboru (anglicky, ASCII), na stdout jen jeden radek
    JSON {changed, reboot_required, msg}.

.PARAMETER BackupDir
    Slozka pro zalohu SUSDB (soubor SUSDB.bak se pri kazdem behu prepise). Slozka se vytvori a ucet sluzby WID
    dostane pravo zapisu.

.EXAMPLE
    .\Invoke-WsusMaintenance.cmd -BackupDir D:\SUSDB-Backup

.NOTES
    Nazev: Invoke-WsusMaintenance.ps1
    Autor: David Nemecek
    Vytvoreno: 2026-12-19
    Verze: 1.0
    Mantinely: bezi lokalne na serveru WSUS s databazi WID jako spravce nebo SYSTEM; nevola ApplyRule;
               zamita jen nahrazene, ktere zadny hlasici se pocitac nepotrebuje (stav Unknown se nepocita).
    Kontrola: logs\main.log, logs\detail_<cas>_<PID>.log; stdout = JSON; navratovy kod 0 = bez chyby, 1 = chyba.
    Historie zmen:
      1.0  2026-12-19  Vytvoreni.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$BackupDir
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

#region Logovani
$script:LogFolder = Join-Path $PSScriptRoot 'logs'
$script:StartTime = Get-Date
$script:Invariant = [System.Globalization.CultureInfo]::InvariantCulture
$script:MainLog = Join-Path $script:LogFolder 'main.log'
$script:DetailLog = Join-Path $script:LogFolder ('detail_{0}_{1}.log' -f $script:StartTime.ToString('yyyyMMdd_HHmmss', $script:Invariant), $PID)
# Databaze WID je dostupna jen pres pojmenovanou rouru (maintenance guide).
$script:WID_CONNECTION = 'Server=np:\\.\pipe\MICROSOFT##WID\tsql\query;Database=SUSDB;Integrated Security=True'
$script:WID_ACCOUNT = 'NT SERVICE\MSSQL$MICROSOFT##WID'
#endregion

#region Funkce
function Invoke-SusdbBatch {
    <#
    .SYNOPSIS
        Provede davku T-SQL v SUSDB bez casoveho limitu; hlaseni PRINT zapise do detailniho logu.
    .NOTES
        Mantinely: jedna davka bez oddelovace GO. Kontrola: chyba SQL vyhodi vyjimku.
    #>
    param([System.Data.SqlClient.SqlConnection]$Connection, [string]$Sql)
    $Command = $Connection.CreateCommand()
    $Command.CommandTimeout = 0
    $Command.CommandText = $Sql
    [void]$Command.ExecuteNonQuery()
}
#endregion

#region Hlavni beh
$ExitCode = 0
$Changed = $false
. {
    try {
        # Sdilene funkce z ps-common (submodul common/).
        foreach ($Module in 'Add-Log', 'ConvertTo-Ascii', 'Format-ErrorRecord', 'Write-RunLog') { . (Join-Path $PSScriptRoot ('common\{0}.ps1' -f $Module)) }
        $PSDefaultParameterValues['Write-RunLog:MainLog'] = $script:MainLog
        $PSDefaultParameterValues['Write-RunLog:DetailLog'] = $script:DetailLog
        $PSDefaultParameterValues['Write-RunLog:StartTime'] = $script:StartTime
        New-Item -ItemType Directory -Path $script:LogFolder -Force | Out-Null
        Write-RunLog ('Start. BackupDir: {0}' -f $BackupDir) -Main
        $SqlDir = Join-Path $PSScriptRoot 'sql'
        $IndexSql = Get-Content -LiteralPath (Join-Path $SqlDir 'SUSDBIndexes.sql') -Raw
        $MaintSql = @((Get-Content -LiteralPath (Join-Path $SqlDir 'SUSDBMaint.sql') -Raw) -split '(?m)^\s*GO\s*$' | Where-Object { $_.Trim() })

        Import-Module UpdateServices
        $Wsus = Get-WsusServer
        # Maintenance guide: behem cele udrzby nesynchronizovat.
        if ($Wsus.GetSubscription().GetSynchronizationStatus() -ne 'NotProcessing') { throw 'Synchronization is running; maintenance not started' }

        # 1. Zaloha SUSDB
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
        # Continue: v PS 5.1 by stderr nativniho prikazu pri Stop vyhodil vyjimku drive nez kontrola navratoveho kodu.
        $ErrorActionPreference = 'Continue'
        $IcaclsOut = & icacls.exe $BackupDir /grant ('{0}:(OI)(CI)M' -f $script:WID_ACCOUNT) 2>&1
        $ErrorActionPreference = 'Stop'
        if ($LASTEXITCODE -ne 0) { throw ('icacls failed ({0}): {1}' -f $LASTEXITCODE, ($IcaclsOut -join ' ')) }
        $BackupFile = Join-Path $BackupDir 'SUSDB.bak'
        $Connection = New-Object System.Data.SqlClient.SqlConnection $script:WID_CONNECTION
        $Connection.add_InfoMessage({ param($Source, $E) Write-RunLog ('SQL: {0}' -f $E.Message) })
        $Connection.Open()
        try {
            Invoke-SusdbBatch $Connection ("BACKUP DATABASE SUSDB TO DISK = N'{0}' WITH INIT" -f $BackupFile.Replace("'", "''"))
            $Changed = $true
            Write-RunLog ('Backup done: {0}' -f $BackupFile) -Main

            # 2. Vlastni indexy (jen jednou; opakovane vytvoreni konci chybou 1913)
            $Check = $Connection.CreateCommand()
            $Check.CommandText = "SELECT COUNT(*) FROM sys.indexes WHERE name IN ('nclLocalizedPropertyID', 'nclSupercededUpdateID')"
            $Existing = [int]$Check.ExecuteScalar()
            if ($Existing -eq 0) {
                Invoke-SusdbBatch $Connection $IndexSql
                Write-RunLog 'Custom indexes created' -Main
            }
            elseif ($Existing -ne 2) { throw ('Only {0} of 2 custom indexes exist; create the missing one manually' -f $Existing) }

            # 3. Reindex
            foreach ($Batch in $MaintSql) { Invoke-SusdbBatch $Connection $Batch }
            Write-RunLog 'Reindex done' -Main

            # 4. Nahrazene (posledni revize, nezamitnute), dotaz z maintenance guide
            $Query = $Connection.CreateCommand()
            $Query.CommandTimeout = 0
            $Query.CommandText = 'SELECT DISTINCT UpdateID FROM vwMinimalUpdate WHERE IsSuperseded = 1 AND Declined = 0 AND IsLatestRevision = 1'
            $Reader = $Query.ExecuteReader()
            $Superseded = @(while ($Reader.Read()) { $Reader.GetGuid(0) })
            $Reader.Close()
        }
        finally { $Connection.Close() }

        # Potrebne = aspon jeden pocitac ve stavu nize (UpdateScope.IncludedInstallationStates). Unknown se nepocita:
        # pocitac, ktery se nehlasi, by jinak blokoval zamitani vsech nahrazenych.
        $Declined = 0
        $Failed = 0
        try {
            $Scope = New-Object Microsoft.UpdateServices.Administration.UpdateScope
            $Scope.IncludedInstallationStates = [Microsoft.UpdateServices.Administration.UpdateInstallationStates]'NotInstalled, Downloaded, Failed, InstalledPendingReboot'
            $Needed = @{}
            foreach ($Update in $Wsus.GetUpdates($Scope)) { $Needed[$Update.Id.UpdateId] = $true }
            $ToDecline = @($Superseded | Where-Object { -not $Needed.ContainsKey($_) })
            Write-RunLog ('Superseded: {0}, needed by a computer: {1}, to decline: {2}' -f $Superseded.Count, ($Superseded.Count - $ToDecline.Count), $ToDecline.Count) -Main
            foreach ($Id in $ToDecline) {
                try {
                    $Update = $Wsus.GetUpdate((New-Object Microsoft.UpdateServices.Administration.UpdateRevisionId ($Id)))
                    $Update.Decline()
                    $Declined++
                    $Changed = $true
                    Write-RunLog ('Declined: {0}' -f $Update.Title)
                }
                catch {
                    $Failed++
                    Write-RunLog ('Decline failed for {0}: {1}' -f $Id, (Format-ErrorRecord $_)) -Level ERROR
                }
            }
            Write-RunLog ('Declined: {0}, failed: {1}' -f $Declined, $Failed) -Main
        }
        catch {
            # Vyber potrebnych muze vyprset (API WSUS); Cleanup Wizard a reindex probehnou i tak.
            $Failed++
            Write-RunLog ('Decline of superseded updates skipped: {0}' -f (Format-ErrorRecord $_)) -Level WARNING -Main
        }

        # 5. Server Cleanup Wizard
        $CleanupOut = @(Invoke-WsusServerCleanup -UpdateServer $Wsus -CleanupObsoleteComputers -CleanupObsoleteUpdates -CleanupUnneededContentFiles -CompressUpdates -DeclineExpiredUpdates -DeclineSupersededUpdates)
        $Changed = $true
        foreach ($Line in $CleanupOut) { Write-RunLog ('Cleanup: {0}' -f $Line) -Main }

        # 6. Reindex znovu: maintenance guide ho doporucuje po zamitnuti a po Cleanup Wizardu.
        $Connection = New-Object System.Data.SqlClient.SqlConnection $script:WID_CONNECTION
        $Connection.add_InfoMessage({ param($Source, $E) Write-RunLog ('SQL: {0}' -f $E.Message) })
        $Connection.Open()
        try { foreach ($Batch in $MaintSql) { Invoke-SusdbBatch $Connection $Batch } }
        finally { $Connection.Close() }
        Write-RunLog 'Reindex after cleanup done' -Main

        $Msg = 'Done. Declined: {0}, errors in decline step: {1}' -f $Declined, $Failed
        Write-RunLog $Msg -Level $(if ($Failed) { 'WARNING' } else { 'INFO' }) -Main
        if ($Failed) { $ExitCode = 1 }
    }
    catch {
        $ExitCode = 1
        # Bez obsahu common/ funkce Format-ErrorRecord chybi; chyba se pak popise primo, aby JSON vznikl vzdy.
        $Msg = 'Run failed: {0}' -f $(if (Get-Command Format-ErrorRecord -ErrorAction SilentlyContinue) { Format-ErrorRecord $_ } else { '{0}: {1}' -f $_.Exception.GetType().FullName, $_.Exception.Message })
        try { Write-RunLog $Msg -Level FATAL -Main }
        catch { $Msg = '{0}; logging failed: {1}' -f $Msg, $_.Exception.Message }
    }
} *> $null
# Jediny vystup na stdout (ansible_ready): JSON pro Ansible facts.
[ordered]@{ changed = $Changed; reboot_required = $false; msg = $(if (Get-Command ConvertTo-Ascii -ErrorAction SilentlyContinue) { ConvertTo-Ascii $Msg } else { $Msg }) } | ConvertTo-Json -Compress
exit $ExitCode
#endregion
