# Install-WsusServer

Nainstaluje a nastaví server WSUS (Windows Server 2022, WID) podle konfigurace exportované ze stávajícího serveru skriptem Export-WsusServerConfiguration. Opakované spuštění nic nezmění.

## Co nastaví
- Roli UpdateServices s nástroji, `wsusutil postinstall CONTENT_DIR` (databáze WID zůstává na C:).
- Jazyky cs a en; soubory lokálně a jen pro schválené aktualizace (HostBinariesOnMicrosoftUpdate=false, DownloadUpdateBinariesAsNeeded=true); bez express souborů; automatické revize, zamítání expirovaných, schvalování aktualizací samotného WSUS.
- Vypne všechna pravidla automatického schvalování.
- Synchronizaci jen kategorií (když server produkty z exportu nezná), produkty a klasifikace podle ID.
- Režim zařazování počítačů a skupiny.
- Plán synchronizace 1× denně (UTC).
- IIS: WsusPool podle WSUS best practices (Queue 2000, Idle 0, Ping vyp., Time 0, Virtual a Private Memory 0), kontrola typů .msu a .wim (jen varování).
- Kontrolu SelfUpdate (jen varování).

## Prerekvizity
- Windows Server 2022 plně aktualizovaný (oprava CVE-2025-59287: build 20348, UBR ≥ 4297, KB5070884), odchozí přístup na Microsoft Update.
- Datový disk NTFS pro obsah.
- Složka `config` vedle skriptu se soubory z Export-WsusServerConfiguration.

## Použití (PowerShell jako správce)
```powershell
.\Install-WsusServer.cmd -ContentDir D:\WSUS -StartSync
```
Parametry: `-ContentDir` (povinný), `-ConfigPath` (výchozí `config`), `-SyncTimeUtc` (výchozí 02:00), `-StartSync`.

## Výstup
Jeden řádek JSON `{changed, reboot_required, msg}`; logy `logs\main.log`, `logs\detail_<čas>_<PID>.log`; návratový kód 0 / 1.

## Co se nezmění
IP adresa, GPO, Nginx, indexy SUSDB (sada maintenance-wsus), schvalování (Approve-NeededWsusUpdate).

## Známá omezení
- S `-StartSync` vrací changed=true při každém běhu (spuštění synchronizace je změna).
- Typy .msu a .wim skript nepřidává (přidá je kumulativní aktualizace; ruční přidání na úrovni serveru = duplicita a chyba 500), jen varuje.
- Vnořené skupiny vzniknou jako ploché.
- Synchronizace jen kategorií čeká nejvýš 120 minut.

## Rollback
Odinstalace role: `Uninstall-WindowsFeature -Name UpdateServices,UpdateServices-WidDB -IncludeManagementTools`; databáze WID a složka obsahu zůstanou a mažou se ručně.

## Legenda
WID – Windows Internal Database; UTC – koordinovaný světový čas.

*Autor: David Němeček | Prosinec 2026*
