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
    Verze: 1.1
    Mantinely: bezi lokalne na serveru WSUS jako spravce nebo SYSTEM (modul UpdateServices);
               nevola ApplyRule (Run Rule); neschvaluje zamitnute; meni jen schvaleni a prijeti EULA.
               Nepodporovano: zdedene -WhatIf ($WhatIfPreference) z volajici relace; nahled je -ListOnly.
    Kontrola: logs\main.log (souhrn behu), logs\detail_<cas>_<PID>.log (kazda aktualizace);
              stdout = JSON; navratovy kod 0 = bez chyby, 1 = aspon jedna chyba.
    Historie zmen:
      1.0  2026-12-17  Vytvoreni.
      1.1  2026-12-17  Ansible-ready vystup (JSON na stdout, logy anglicky v ASCII jen do souboru),
                       typ a zasobnik vyjimek v logu, opakovani pripojeni k WSUS, PascalCase.
#>
[CmdletBinding()]
param(
    [switch]$ListOnly
)

$ErrorActionPreference = 'Stop'

#region Logovani
$script:LogFolder = Join-Path $PSScriptRoot 'logs'
$script:StartTime = Get-Date
# Stopwatch je monotonni: doba behu nezaporna ani pri zmene casu (letni cas, NTP).
$script:Clock = [System.Diagnostics.Stopwatch]::StartNew()
$script:Invariant = [System.Globalization.CultureInfo]::InvariantCulture
$script:MainLog = Join-Path $script:LogFolder 'main.log'
$script:RunStamp = $script:StartTime.ToString('yyyyMMdd_HHmmss', $script:Invariant)
$script:DetailLog = Join-Path $script:LogFolder ('detail_{0}_{1}.log' -f $script:RunStamp, $PID)
# Technicke konstanty opakovani pripojeni k WSUS (zadavatel je nemeni).
$script:CONNECT_ATTEMPTS = 3
$script:CONNECT_DELAY_SECONDS = 30

function ConvertTo-Ascii {
    <#
    .SYNOPSIS
        Prevede text na ASCII: odstrani diakritiku, ostatni ne-ASCII znaky nahradi otaznikem.
    .NOTES
        Mantinely: nazvy aktualizaci a skupin z ceske lokalizace serveru obsahuji diakritiku;
                   logy a JSON musi byt jen ASCII (ansible_ready).
        Kontrola: 'Vsechny pocitace' s diakritikou -> 'Vsechny pocitace'.
    #>
    param([string]$Text)
    $decomposed = $Text.Normalize([System.Text.NormalizationForm]::FormD)
    return ($decomposed -replace '\p{Mn}', '' -replace '[^\x20-\x7E]', '?')
}

function Format-ErrorRecord {
    <#
    .SYNOPSIS
        Vrati typ vyjimky, zpravu a zasobnik skriptu jednim radkem (typ, zprava, zasobnik).
    .NOTES
        Mantinely: kontext (krok, aktualizace) doplnuje volajici do zpravy.
        Kontrola: radek obsahuje nazev typu vyjimky a ScriptStackTrace.
    #>
    param([System.Management.Automation.ErrorRecord]$Record)
    $stack = $Record.ScriptStackTrace -replace '\r?\n', ' <- '
    return ('{0}: {1} | {2}' -f $Record.Exception.GetType().FullName, $Record.Exception.Message, $stack)
}

function Add-Log {
    <#
    .SYNOPSIS
        Zapise radek do detailniho logu, volitelne i do hlavniho logu. Na stdout nepise nic.
    .NOTES
        Mantinely: format [YYYY-MM-DD HH:mm:ss.fff] (+n.nnn) [LEVEL] Message;
                   ASCII, cas nezavisly na kulture uctu; stdout je vyhrazen pro JSON (ansible_ready).
        Kontrola: radek je v souboru logu.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [ValidateSet('INFO', 'WARNING', 'ERROR', 'DEBUG', 'FATAL')][string]$Level = 'INFO',
        [switch]$Main
    )
    $time = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff', $script:Invariant)
    $elapsed = $script:Clock.Elapsed.TotalSeconds.ToString('0.000', $script:Invariant)
    $line = ConvertTo-Ascii ('[{0}] (+{1}) [{2}] {3}' -f $time, $elapsed, $Level, $Message)
    # -LiteralPath: hranate zavorky v ceste instalace nejsou zastupny vzor.
    # Hlavni log se pise prvni: souhrn a FATAL v nem zustanou, i kdyz detailni log zapsat nejde.
    if ($Main) { Add-Content -LiteralPath $script:MainLog -Value $line -Encoding ASCII }
    Add-Content -LiteralPath $script:DetailLog -Value $line -Encoding ASCII
}
#endregion

#region Hlavni beh
$ExitCode = 0
$Changed = $false
# Telo bezi dot-sourced s presmerovanim vsech proudu do $null: na stdout smi jit jen zaverecny JSON,
# i pri zdedenem -Verbose/-Debug nebo vystupu cmdletu (ansible_ready).
. {
    try {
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
                Add-Log $Text -Level WARNING -Main
                Start-Sleep -Seconds $script:CONNECT_DELAY_SECONDS
            }
        }
        $GroupId = [Microsoft.UpdateServices.Administration.ComputerTargetGroupId]::AllComputers
        $GroupName = $Wsus.GetComputerTargetGroup($GroupId).Name
        Add-Log ('Start. Group: {0}. ListOnly: {1}' -f $GroupName, [bool]$ListOnly) -Main

        $Updates = @(Get-WsusUpdate -UpdateServer $Wsus -Classification All -Approval Unapproved -Status FailedOrNeeded)
        Add-Log ('Unapproved needed updates found: {0}' -f $Updates.Count) -Main

        $Approved = 0
        $Failed = 0
        foreach ($Item in $Updates) {
            $Title = $Item.Update.Title
            if ($ListOnly) {
                Add-Log ('ListOnly, would approve: {0}' -f $Title)
                continue
            }
            # Log je mimo try: chyba zapisu logu se nepocita jako chyba aktualizace a zastavi beh (vnejsi catch).
            $Step = 'EULA'
            try {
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
            catch {
                $Failed++
                $Result = 'Error in step {0} for {1}: {2}' -f $Step, $Title, (Format-ErrorRecord $_)
                $Level = 'ERROR'
            }
            Add-Log $Result -Level $Level
        }

        if ($ListOnly) { $Msg = 'ListOnly: {0} updates would be approved' -f $Updates.Count }
        else { $Msg = 'Found: {0}, approved: {1}, failed: {2}' -f $Updates.Count, $Approved, $Failed }
        Add-Log ('End. {0}' -f $Msg) -Level $(if ($Failed -gt 0) { 'WARNING' } else { 'INFO' }) -Main
        if ($Failed -gt 0) { $ExitCode = 1 }
    }
    catch {
        $ExitCode = 1
        # Puvodni chyba se ulozi pred pokusem o zapis do logu, aby ji neprepsala pripadna chyba logovani.
        $Msg = 'Run failed: {0}' -f (Format-ErrorRecord $_)
        try { Add-Log $Msg -Level FATAL -Main }
        catch { $Msg = '{0}; logging failed: {1}' -f $Msg, $_.Exception.Message }
    }
} *> $null
# Jediny vystup na stdout (ansible_ready): JSON pro Ansible facts.
[ordered]@{ changed = $Changed; reboot_required = $false; msg = (ConvertTo-Ascii $Msg) } | ConvertTo-Json -Compress
exit $ExitCode
#endregion
