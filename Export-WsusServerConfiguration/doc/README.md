# Export-WsusServerConfiguration

Vyexportuje ze stávajícího serveru WSUS vstup pro Install-WsusServer. Na serveru nic nemění.

## Výstup (složka `config` vedle skriptu, nebo `-OutputPath`)
- `products.txt`, `classifications.txt` – ID (Guid), jedno na řádek.
- `groups.txt` – názvy skupin bez vestavěných (Všechny počítače, Nezařazené počítače, vynechány podle ID), UTF-8.
- `targeting.txt` – Client nebo Server.

Na stdout jeden řádek JSON `{changed, reboot_required, msg}` s počty; log `logs\main.log`; návratový kód 0 / 1.

## Použití (PowerShell jako správce na stávajícím serveru)
```powershell
.\Export-WsusServerConfiguration.cmd
```
Složku `config` zkopírovat k Install-WsusServer na nový server.

## Známá omezení
Vnořené skupiny se exportují jen jako názvy (plochý seznam).

## Legenda
Guid – jednoznačný identifikátor produktu nebo klasifikace, nezávislý na jazyce serveru.

*Autor: David Němeček | Prosinec 2026*
