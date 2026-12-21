# Install-WsusServer

Nainstaluje a nastaví nový server WSUS na zelené louce (Windows Server 2022, WID). Opakované spuštění nic nezmění.

## Co nastaví
- Roli UpdateServices s nástroji, `wsusutil postinstall CONTENT_DIR` (databáze WID zůstává na C:).
- Jazyky cs a en; soubory lokálně a jen pro schválené aktualizace (HostBinariesOnMicrosoftUpdate=false, DownloadUpdateBinariesAsNeeded=true); bez express souborů; automatické revize, zamítání expirovaných, schvalování aktualizací samotného WSUS; úvodní konfigurace označená jako hotová (`OobeInitialized`), takže konzole neotevírá Průvodce konfigurací. Vlastnost v dokumentaci API Microsoftu není, stejně ji nastavuje komunitní modul [UpdateServicesDsc](https://github.com/dsccommunity/UpdateServicesDsc) (ten až po první synchronizaci, skript už před ní).
- Vypne všechna pravidla automatického schvalování.
- Synchronizaci jen kategorií, produkty a klasifikace podle ID ze složky `config`.
- Režim zařazování počítačů (parametr) a skupiny z `config\groups.txt`, pokud existuje.
- Plán synchronizace 1× denně (UTC).
- IIS: WsusPool podle WSUS best practices (Queue 2000, Idle 0, Ping vyp., Time 0, Virtual a Private Memory 0).
- Kontrolu typů .msu a .wim a SelfUpdate (jen varování).
- Výjimky Microsoft Defender pro `<ContentDir>\WsusContent` a složku databáze WID (zjistí ji z databáze). Automatické výjimky role WSUS podle [Microsoftu](https://learn.microsoft.com/defender-endpoint/configure-server-exclusions-microsoft-defender-antivirus) vedou na výchozí cesty pod `%systemroot%`, jejich umístění bere Microsoft z klíče `HKLM\Software\Microsoft\Update Services\Server\Setup`; zda to pokryje i `ContentDir` na jiném disku, neověřeno. WID stránka neuvádí. Duplicitní výjimka neškodí. Bez Defenderu jen varování.
- Limit požadavku klienta na ClientWebService 4 MB: `maxReceivedMessageSize` a `maxBufferSize` ve `Web.config` služby (výchozí 1 MB; větší požadavky klientů dostanou HTTP 413, ověřeno na serveru). Zápis převezme vlastnictví souboru pro skupinu Administrators ([Microsoft](https://learn.microsoft.com/troubleshoot/mem/configmgr/update-management/error-80244007-when-wsus-client-scans-updates)); kopie původního souboru jde do `logs\`. Reverzní proxy před WSUS musí propustit stejnou velikost.
- Limit paměti WID (`max server memory`): výchozí 30 % fyzické paměti zaokrouhlené na 1024 MB (40 GB → 12 288 MB), nejméně 1024 MB; parametr `-WidMaxMemoryMB` (nejméně 1024) ho přepíše. Skript zapne `show advanced options` a nechá ji zapnutou (jen zobrazuje pokročilé volby). Platí hned bez restartu ([Microsoft](https://learn.microsoft.com/sql/database-engine/configure-windows/server-memory-server-configuration-options)). WsusPool zůstává bez limitu podle [WSUS best practices](https://learn.microsoft.com/troubleshoot/mem/configmgr/windows-server-update-services-best-practices); zbytek paměti je pro jeho cache a systém. Že WID limit dodržuje, dokumentace Microsoftu výslovně neuvádí; na serveru ověřeno 2026-12-20.

## Konfigurace (`config\`)
- `classifications.txt` – předvyplněno: Critical, Security, Definition Updates, Updates, Update Rollups, Upgrades (ID podle https://learn.microsoft.com/en-us/previous-versions/windows/desktop/ff357803(v=vs.85); ID Upgrades tam uvedeno není, NEOVĚŘENO – neznámé ID zastaví nastavení výběru beze změny).
- `products.txt` – ID produktů, jedno na řádek. Při prvním běhu prázdné: skript po synchronizaci kategorií zapíše `available-products.txt` (ID | název), produkty nenastaví, plnou synchronizaci nespustí a plán synchronizace nezapne. Vybraná ID zkopírovat do `products.txt` a spustit znovu, nebo je zaškrtnout v okně přepínačem `-SelectProducts`.
- `groups.txt` – nepovinné, názvy skupin počítačů, jedno na řádek (UTF-8).

## Prerekvizity
- Windows Server 2022 plně aktualizovaný (oprava CVE-2025-59287: build 20348, UBR ≥ 4297, KB5070884), odchozí přístup na Microsoft Update.
- Datový disk NTFS pro obsah.

## Použití (PowerShell jako správce)
```powershell
.\Install-WsusServer.cmd -ContentDir D:\WSUS -StartSync
```
Výběr produktů zaškrtnutím v okně (nahoře filtr podle názvu, zaškrtnutí ve skrytých řádcích se zachová; aktuální produkty jsou předem zaškrtnuté; OK uloží zaškrtnuté do `products.txt`). Na prázdném serveru se okno otevře až po synchronizaci kategorií (desítky minut):
```powershell
.\Install-WsusServer.cmd -ContentDir D:\WSUS -SelectProducts -StartSync
```
Parametry: `-ContentDir` (povinný), `-ConfigPath` (výchozí `config`), `-TargetingMode` Client|Server (výchozí Client), `-SyncTimeUtc` (výchozí 02:00), `-StartSync`, `-WidMaxMemoryMB` (výchozí 0 = 30 % RAM), `-SelectProducts` (jen ruční spuštění na serveru s grafickým rozhraním, ne GPO ani Ansible; Storno nebo nic nezaškrtnuto = chyba, výběr beze změny).

## Výstup
Jeden řádek JSON `{changed, reboot_required, msg}`; logy `logs\main.log`, `logs\detail_<čas>_<PID>.log`; návratový kód 0 / 1.

## Co se nezmění
IP adresa, GPO, Nginx, indexy SUSDB (sada maintenance-wsus), schvalování (Approve-NeededWsusUpdate).

## Známá omezení
- S `-StartSync` vrací changed=true při každém běhu (spuštění synchronizace je změna).
- Typy .msu a .wim skript nepřidává (přidá je kumulativní aktualizace; ruční přidání na úrovni serveru = duplicita a chyba 500), jen varuje.
- Synchronizace jen kategorií čeká nejvýš 120 minut; dokud je `products.txt` prázdný, spustí se při každém běhu znovu (changed=true), i před oknem `-SelectProducts`.
- `-SelectProducts` nefunguje na Server Core ani ve vzdálené relaci PowerShellu (okno potřebuje grafické rozhraní; přes RDP funguje).
- Neplatný řádek v `products.txt` zastaví běh dřív, než se okno otevře; opravit ručně.
- Výjimky Defenderu: když zásada skrývá výjimky před místními správci (HideExclusionsFromLocalAdmins), skript je nevidí, přidává je při každém běhu a vrací changed=true. Výjimky spravované přes Intune nebo Configuration Manager mohou lokální výjimky přepsat.
- Konfiguraci serveru (krok 2) nejde uložit, když běží synchronizace nebo server ještě zpracovává předchozí uložení konfigurace, až 3 min ([Microsoft](https://learn.microsoft.com/previous-versions/windows/desktop/ms746984(v=vs.85))); běh pak skončí chybou, spustit znovu po synchronizaci.
- Kumulativní aktualizace může `Web.config` ClientWebService přepsat (neověřeno); po aktualizaci skript spustit znovu.
- Limit WID se počítá z celé fyzické paměti; jiné aplikace na serveru ani dynamickou paměť VM nezohlední (zadat `-WidMaxMemoryMB`).
- Při jiném antiviru vedle běžícího Defenderu se výjimky zapíšou jen do Defenderu; v jiném antiviru je nastavit ručně.

## Rollback
Odinstalace role: `Uninstall-WindowsFeature -Name UpdateServices,UpdateServices-WidDB -IncludeManagementTools`; databáze WID a složka obsahu zůstanou a mažou se ručně. Výjimky Defenderu: `Remove-MpPreference -ExclusionPath <ContentDir>\WsusContent, <složka WID>` (výchozí `C:\Windows\WID\Data`, přesné cesty viz `Defender exclusions added` v main.log). Limit ClientWebService: vrátit kopii `logs\ClientWebService-Web.config_<čas>` do `%ProgramFiles%\Update Services\WebServices\ClientWebService\Web.config`. Vlastníkem souboru zůstane skupina Administrators; původní vlastník a oprávnění skript neukládá. Průvodce konfigurací: `$c = (Get-WsusServer).GetConfiguration(); $c.OobeInitialized = $false; $c.Save()`. Limit WID: `EXEC sp_configure 'max server memory (MB)', 2147483647; RECONFIGURE;` (výchozí, bez limitu), např. v PowerShellu přes `System.Data.SqlClient` na `np:\\.\pipe\MICROSOFT##WID\tsql\query` jako krok 11 skriptu; předchozí hodnota je v main.log (`was … MB`).

## Legenda
WID – Windows Internal Database; UTC – koordinovaný světový čas; ID – Guid produktu nebo klasifikace, nezávislé na jazyce serveru.

*Autor: David Němeček | Prosinec 2026*
