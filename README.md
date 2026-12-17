<p align="center"><img src="docs/icon.png" width="128" alt="Ikona Nubo"></p>
<h1 align="center">Nubo</h1>
<p align="center">Szybki, natywny klient SFTP, FTP i FTPS dla macOS na Apple Silicon.</p>
<p align="center"><a href="https://github.com/naymapl/Nubo/releases/latest"><b>⬇︎ Pobierz najnowszą wersję</b></a></p>

![Nubo – dwa panele: pliki lokalne i lista serwerów](docs/screenshot.png)

## Funkcje

- **Protokoły:** SFTP (hasło, klucze SSH, `~/.ssh/config`, `known_hosts`), FTP, FTPS explicit i implicit, tryb pasywny i aktywny, wybór kodowania
- **Dwa panele:** lista kolumnowa, pasek ścieżki, Quick Look, filtr i pliki ukryte, karty i wiele okien
- **Transfery:** przeciąganie plików, kolejka z równoległymi transferami, wznawianie, pauza, historia i powiadomienia
- **Edycja:** otwieranie plików w zewnętrznym edytorze z automatycznym wysyłaniem zmian, uprawnienia (chmod), kopiowanie ścieżki
- **Serwery:** ulubione z hasłami w Pęku kluczy, duplikowanie, kolory, opcjonalna synchronizacja przez iCloud Drive
- **Szybkie połączenie:** wpisz w pole wyszukiwania `sftp://użytkownik@serwer` i naciśnij Enter
- Tryb ciemny, skróty klawiszowe, ikona w pasku menu, język polski i angielski

## Instalacja

1. Pobierz `Nubo.zip` z [Releases](https://github.com/naymapl/Nubo/releases/latest) i rozpakuj.
2. Przenieś `Nubo.app` do folderu **Aplikacje**.
3. Aplikacja nie jest notaryzowana przez Apple, więc przy pierwszym uruchomieniu macOS ją zablokuje. Otwórz **Ustawienia systemowe → Prywatność i ochrona** i kliknij **Otwórz mimo to**, albo w Terminalu:

```bash
xattr -dr com.apple.quarantine /Applications/Nubo.app
```

Wymagania: macOS 14 lub nowszy, Mac z procesorem Apple (M1 lub nowszy).

## Budowanie ze źródeł

Wymaga Xcode (Swift 5.10+).

```bash
./scripts/build.sh
open build/Nubo.app
```
