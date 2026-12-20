<#
.SYNOPSIS
    Schvali k instalaci neschvalene aktualizace WSUS, ktere aspon jeden pocitac hlasi jako potrebne nebo neuspesne.

.DESCRIPTION
    Cil: WSUS schvaluje jen to, o co si klienti reknou. Katalog (metadata) obsahuje vse,
    schvaluje se jen potrebne.
    - Vybere aktualizace: Get-WsusUpdate -Classification All -Approval Unapproved -Status FailedOrNeeded
      (priklad 1 v dokumentaci Approve-WsusUpdate, Microsoft Learn).
    - U aktualizace s dosud neprijatym licencnim ujednanim (EULA) ho prijme (IUpdate.AcceptLicenseAgreement).
    - Schvali ji k instalaci pro skupinu Vsechny pocitace (ComputerTargetGroupId.AllComputers),
      nazev skupiny se cte ze serveru, nezavisle na lokalizaci.
    - Zamitnute (Declined) aktualizace se nevybiraji.
    - Upgrade na Windows 11 (klasifikace Upgrades, Windows 11 v nazvu nebo produktu) neschvali, kdyz ho potrebuje
      aspon jeden pocitac s buildem pod 22000 (Windows 10) nebo s neznamym buildem: prechod W10 -> W11 nikdy
      automaticky pri schvalovani. Upgrady, ktere potrebuji jen pocitace s Windows 11, se schvaluji dal.
      WSUS schvaluje po skupinach, ne po pocitacich, proto se takovy upgrade neschvali ani pocitacum s Windows 11.
    Spousti se naplanovanou ulohou pres Approve-NeededWsusUpdate.cmd.
    Vystup je Ansible-ready: logy jen do souboru (anglicky, ASCII), na stdout jen jeden radek
    JSON {changed, reboot_required, msg}.

.PARAMETER ListOnly
    Nic nemeni. Co by se schvalilo, zapise do detailniho logu, pocet uvede v poli msg.

.EXAMPLE
    .\Approve-NeededWsusUpdate.cmd -ListOnly

.EXAMPLE
    .\Approve-NeededWsusUpdate.cmd

.NOTES
    Nazev: Approve-NeededWsusUpdate.ps1
    Autor: David Nemecek
    Vytvoreno: 2026-12-17
    Verze: 1.3
    Mantinely: bezi lokalne na serveru WSUS jako spravce nebo SYSTEM (modul UpdateServices);
               nevola ApplyRule (Run Rule); neschvaluje zamitnute; meni jen schvaleni a prijeti EULA.
               Nepodporovano: zdedene -WhatIf ($WhatIfPreference) z volajici relace; nahled je -ListOnly.
    Kontrola: logs\main.log (souhrn behu), logs\detail_<cas>_<PID>.log (kazda aktualizace);
              stdout = JSON; navratovy kod 0 = bez chyby, 1 = aspon jedna chyba.
    Historie zmen:
      1.0  2026-12-17  Vytvoreni.
      1.1  2026-12-17  Ansible-ready vystup (JSON na stdout, logy anglicky v ASCII jen do souboru),
                       typ a zasobnik vyjimek v logu, opakovani pripojeni k WSUS, PascalCase.
      1.2  2026-12-18  Sdilene funkce (Add-Log, ConvertTo-Ascii, Format-ErrorRecord, Write-RunLog) z ps-common, submodul common/.
      1.3  2026-12-20  Upgrade na Windows 11 se neschvali, kdyz ho v okamziku schvalovani potrebuje pocitac s Windows 10 (build pod 22000).
#>
[CmdletBinding()]
param(
    [switch]$ListOnly
)

$ErrorActionPreference = 'Stop'

#region Logovani
$script:LogFolder = Join-Path $PSScriptRoot 'logs'
$script:StartTime = Get-Date
$script:Invariant = [System.Globalization.CultureInfo]::InvariantCulture
$script:MainLog = Join-Path $script:LogFolder 'main.log'
$script:RunStamp = $script:StartTime.ToString('yyyyMMdd_HHmmss', $script:Invariant)
$script:DetailLog = Join-Path $script:LogFolder ('detail_{0}_{1}.log' -f $script:RunStamp, $PID)
# Technicke konstanty opakovani pripojeni k WSUS (zadavatel je nemeni).
$script:CONNECT_ATTEMPTS = 3
$script:CONNECT_DELAY_SECONDS = 30
# Klasifikace Upgrades (ID nezavisle na lokalizaci) a prvni build Windows 11. OSDescription hlasi Windows 11
# jako Windows 10, spolehlivy je build.
$script:UPGRADES_CLASSIFICATION_ID = [guid]'3689bdc8-b205-4af4-8d4a-a63924c5e9d5'
$script:WINDOWS11_MIN_BUILD = 22000
# Stavy, ve kterych pocitac aktualizaci potrebuje (odpovida -Status FailedOrNeeded).
$script:NEEDED_STATES = 'NotInstalled', 'Downloaded', 'InstalledPendingReboot', 'Failed'

#endregion

#region Hlavni beh
$ExitCode = 0
$Changed = $false
# Telo bezi dot-sourced s presmerovanim vsech proudu do $null: na stdout smi jit jen zaverecny JSON,
# i pri zdedenem -Verbose/-Debug nebo vystupu cmdletu (ansible_ready).
. {
    try {
        # Sdilene funkce z ps-common (submodul common/).
        foreach ($Module in 'Add-Log', 'ConvertTo-Ascii', 'Format-ErrorRecord', 'Write-RunLog') { . (Join-Path $PSScriptRoot ('common\{0}.ps1' -f $Module)) }
        $PSDefaultParameterValues['Write-RunLog:MainLog'] = $script:MainLog
        $PSDefaultParameterValues['Write-RunLog:DetailLog'] = $script:DetailLog
        $PSDefaultParameterValues['Write-RunLog:StartTime'] = $script:StartTime
        # -Force: soubezne prvni spusteni (rucni nahled a uloha) nesmi selhat na existujici slozce.
        New-Item -ItemType Directory -Path $script:LogFolder -Force | Out-Null
        Import-Module UpdateServices

        # Opakovani pripojeni: sluzba WSUS muze byt pri startu ulohy chvili nedostupna.
        for ($Attempt = 1; ; $Attempt++) {
            try { $Wsus = Get-WsusServer; break }
            catch {
                if ($Attempt -ge $script:CONNECT_ATTEMPTS) { throw }
                $Reason = Format-ErrorRecord $_
                $Text = 'Connect try {0} failed, retry in {1}s: {2}' -f $Attempt, $script:CONNECT_DELAY_SECONDS, $Reason
                Write-RunLog $Text -Level WARNING -Main
                Start-Sleep -Seconds $script:CONNECT_DELAY_SECONDS
            }
        }
        $GroupId = [Microsoft.UpdateServices.Administration.ComputerTargetGroupId]::AllComputers
        $Group = $Wsus.GetComputerTargetGroup($GroupId)
        $GroupName = $Group.Name
        Write-RunLog ('Start. Group: {0}. ListOnly: {1}' -f $GroupName, [bool]$ListOnly) -Main

        $Updates = @(Get-WsusUpdate -UpdateServer $Wsus -Classification All -Approval Unapproved -Status FailedOrNeeded)
        Write-RunLog ('Unapproved needed updates found: {0}' -f $Updates.Count) -Main

        $Approved = 0
        $Skipped = 0
        $Failed = 0
        $Build = $null
        foreach ($Item in $Updates) {
            $Title = $Item.Update.Title
            # Log je mimo try: chyba zapisu logu se nepocita jako chyba aktualizace a zastavi beh (vnejsi catch).
            $Step = 'Windows11Check'
            try {
                $Blocked = 0
                if ($Item.Update.GetUpdateClassification().Id -eq $script:UPGRADES_CLASSIFICATION_ID -and
                    ($Title -match 'Windows 11' -or $Item.Update.ProductTitles -contains 'Windows 11')) {
                    # Mapa pocitac -> build se nacte jen jednou za beh, a jen kdyz je co kontrolovat.
                    if ($null -eq $Build) {
                        $Build = @{}
                        $Wsus.GetComputerTargets() | ForEach-Object { $Build[$_.Id] = $_.OSInfo.Version.Build }
                    }
                    # Neznamy build (pocitac v mape chybi) se pocita jako Windows 10: radeji neschvalit.
                    $Blocked = @($Item.Update.GetUpdateInstallationInfoPerComputerTarget($Group) | Where-Object {
                        $script:NEEDED_STATES -contains $_.UpdateInstallationState.ToString() -and
                        -not ($Build[$_.ComputerTargetId] -ge $script:WINDOWS11_MIN_BUILD)
                    }).Count
                }
                if ($Blocked) {
                    $Skipped++
                    $Result = 'Skipped, Windows 11 upgrade needed by {0} computers below build {1}: {2}' -f $Blocked, $script:WINDOWS11_MIN_BUILD, $Title
                    $Level = 'WARNING'
                }
                elseif ($ListOnly) {
                    $Result = 'ListOnly, would approve: {0}' -f $Title
                    $Level = 'INFO'
                }
                else {
                    $Step = 'EULA'
                    # Prijme jen dosud neprijatou EULA (vzor ms744635), aby changed=true znamenalo skutecnou zmenu.
                    if ($Item.Update.RequiresLicenseAgreementAcceptance -and
                        -not $Item.Update.GetLicenseAgreement().IsAccepted) {
                        $Item.Update.AcceptLicenseAgreement()
                        $Changed = $true
                    }
                    $Step = 'Approve'
                    $Item | Approve-WsusUpdate -Action Install -TargetGroupName $GroupName -Confirm:$false | Out-Null
                    $Changed = $true
                    $Approved++
                    $Result = 'Approved: {0}' -f $Title
                    $Level = 'INFO'
                }
            }
            catch {
                $Failed++
                $Result = 'Error in step {0} for {1}: {2}' -f $Step, $Title, (Format-ErrorRecord $_)
                $Level = 'ERROR'
            }
            Write-RunLog $Result -Level $Level
        }

        if ($ListOnly) { $Msg = 'ListOnly: {0} updates would be approved, skipped (Windows 10 to 11): {1}, failed: {2}' -f ($Updates.Count - $Skipped - $Failed), $Skipped, $Failed }
        else { $Msg = 'Found: {0}, approved: {1}, skipped (Windows 10 to 11): {2}, failed: {3}' -f $Updates.Count, $Approved, $Skipped, $Failed }
        Write-RunLog ('End. {0}' -f $Msg) -Level $(if ($Failed -gt 0) { 'WARNING' } else { 'INFO' }) -Main
        if ($Failed -gt 0) { $ExitCode = 1 }
    }
    catch {
        $ExitCode = 1
        # Puvodni chyba se ulozi pred pokusem o zapis do logu, aby ji neprepsala pripadna chyba logovani.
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
