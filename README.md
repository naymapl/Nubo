<p align="center">
  <img src="docs/icon.png" width="128" alt="Ikona Nubo">
</p>

<h1 align="center">Nubo</h1>

<p align="center">
  <b>Lekki, natywny klient SFTP, FTP i FTPS dla macOS.</b><br>
  Dwa panele, przeciąganie plików, kolejka transferów i edycja plików na serwerze – bez abonamentu i bez zbędnego balastu.
</p>

<p align="center">
  <a href="https://github.com/naymapl/Nubo/releases/latest"><img src="https://img.shields.io/github/v/release/naymapl/Nubo?label=wersja&color=6b73fa" alt="Najnowsza wersja"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-M1%2B-555555" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white" alt="Swift i SwiftUI">
  <img src="https://img.shields.io/badge/j%C4%99zyk-PL%20%7C%20EN-38bdf8" alt="Polski i angielski">
</p>

<p align="center">
  <a href="https://github.com/naymapl/Nubo/releases/latest"><b>⬇︎ Pobierz Nubo dla macOS</b></a>
  &nbsp;·&nbsp;
  <a href="#instalacja">Instalacja</a>
  &nbsp;·&nbsp;
  <a href="#skróty-klawiszowe">Skróty</a>
  &nbsp;·&nbsp;
  <a href="#english">English</a>
</p>

<br>

![Nubo – pliki lokalne po lewej, lista serwerów po prawej](docs/screenshot.png)

## Dlaczego Nubo?

- **Natywne i szybkie.** Napisane w Swifcie i SwiftUI specjalnie dla Maców z procesorami Apple. Cała aplikacja waży około 4,5 MB.
- **Bez dodatkowych zależności.** SFTP korzysta z systemowego `ssh`, więc działają Twoje klucze, `~/.ssh/config` i `known_hosts`. FTP i FTPS obsługuje systemowy `libcurl`.
- **Twoje dane zostają u Ciebie.** Hasła trafiają do Pęku kluczy macOS. Nubo nie wysyła żadnej telemetrii ani statystyk.
- **Po polsku.** Interfejs jest dostępny po polsku i po angielsku, a język możesz zmienić w ustawieniach.

## Funkcje

### 🔌 Połączenia

- **SFTP:** logowanie hasłem albo kluczem SSH (także z hasłem do klucza). Hosty z `~/.ssh/config` pojawiają się na liście same. Nowe klucze serwerów są weryfikowane przez `known_hosts`.
- **FTP i FTPS:** szyfrowanie *explicit* (AUTH TLS) i *implicit*, tryb pasywny lub aktywny oraz wybór kodowania nazw plików (UTF-8, Windows-1250, ISO-8859-2 i inne).
- **Stabilne połączenie:** podtrzymywanie połączenia (keep-alive) i automatyczne ponowne łączenie po zerwaniu.
- **Wiele naraz:** pracuj w kartach i osobnych oknach, z kilkoma serwerami jednocześnie.
- **Szybkie transfery:** wiele plików naraz, a duże pliki SFTP przez kilka połączeń jednocześnie (liczbę ustawisz sam).
- **Dziennik połączenia:** podgląd komunikacji z serwerem, przydatny, gdy coś nie działa.

### ⚡ Szybkie połączenie

Wpisz adres w pole wyszukiwania na liście serwerów i naciśnij **Enter**:

```
sftp://jan@moj-serwer.pl:2222
ftp://ftp.example.com
jan@moj-serwer.pl
```

To samo pole filtruje zapisane serwery: wpisz fragment nazwy, a Enter połączy z pierwszym wynikiem. Pełne okno szybkiego połączenia otwiera **⌘K**.

### ⭐ Ulubione serwery

- Własna nazwa i jeden z **15 kolorów** dla każdego serwera, alfabetyczna lista i wyszukiwanie.
- Hasła zapisane bezpiecznie w **Pęku kluczy** macOS.
- **Duplikowanie** serwera jednym kliknięciem, wygodne przy wielu kontach u jednego dostawcy.
- Na liście widać, kiedy ostatnio łączyłeś się z danym serwerem i który jest otwarty w panelu.
- Opcjonalna **synchronizacja przez iCloud Drive** między Twoimi Macami. Hasła nigdy nie trafiają do chmury.

### 🗂️ Przeglądanie plików

- **Dwa panele** obok siebie: dowolne połączenie lokalne lub zdalne po każdej stronie.
- Lista kolumnowa z rozwijanymi folderami, sortowaniem, rozmiarem i datą modyfikacji.
- Klikalny **pasek ścieżki**, który możesz też edytować ręcznie.
- **Quick Look** (spacja albo ⌘Y), także dla plików na serwerze.
- **Filtr** w bieżącym folderze i przełącznik **ukrytych plików**.

### 🔁 Transfery

- **Przeciągnij i upuść** między panelami albo z i do Findera.
- **Kolejka** z kilkoma transferami naraz (liczbę ustawisz w ustawieniach).
- **Wznawianie** przerwanych transferów od miejsca, w którym się zatrzymały.
- **Pauza** i **anulowanie**, także podczas skanowania dużych folderów.
- Gdy plik już istnieje, możesz go **nadpisać**, **wznowić**, **pominąć** albo **zmienić nazwę**.
- **Historia** transferów i **powiadomienia** po ich zakończeniu.
- Wskaźnik postępu z procentami w pasku narzędzi.

### ✏️ Praca na plikach

- **Edycja w zewnętrznym edytorze** (VS Code, BBEdit, Sublime Text, TextEdit…). Zapisz plik, a Nubo samo wyśle zmiany na serwer.
- Ustawienie domyślnego edytora albo wybór innego dla jednego pliku.
- **Zmiana nazwy bezpośrednio na liście**, jak w Finderze: kliknij nazwę zaznaczonego pliku albo naciśnij Enter.
- Nowy folder, nowy plik, usuwanie.
- **Uprawnienia** (chmod) z wygodnym okienkiem, także rekursywnie.
- **Kopiowanie ścieżki** lub pełnego adresu URL pliku.

### 🎨 Wygląd

- Tryb jasny i **ciemny**, zgodnie z ustawieniami systemu.
- Menu kontekstowe pod prawym przyciskiem myszy w każdym miejscu.
- Opcjonalna ikona w **pasku menu**.

### 🔄 Aktualizacje

- Nubo raz dziennie sprawdza, czy na GitHubie jest nowa wersja, i pokazuje listę zmian.
- Jednym kliknięciem pobiera, sprawdza i instaluje aktualizację, a potem uruchamia się ponownie.
- Każda aktualizacja jest weryfikowana sumą kontrolną SHA-256 przed instalacją.
- Sprawdzanie wyłączysz w **Ustawieniach**, a ręcznie uruchomisz przez **Nubo → Sprawdź uaktualnienia…**.

## Skróty klawiszowe

| Skrót | Akcja | | Skrót | Akcja |
|---|---|---|---|---|
| <kbd>⌘</kbd> <kbd>K</kbd> | Szybkie połączenie | | <kbd>⌘</kbd> <kbd>↩</kbd> | Prześlij do drugiego panelu |
| <kbd>⌘</kbd> <kbd>T</kbd> | Nowa karta | | <kbd>⌘</kbd> <kbd>E</kbd> | Edytuj w edytorze |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>S</kbd> | Pokaż serwery | | <kbd>⌘</kbd> <kbd>Y</kbd> | Quick Look |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>D</kbd> | Rozłącz | | <kbd>↩</kbd> | Zmień nazwę |
| <kbd>⌃</kbd> <kbd>⇥</kbd> | Przełącz panel | | <kbd>⌘</kbd> <kbd>I</kbd> | Uprawnienia |
| <kbd>⌘</kbd> <kbd>[</kbd> / <kbd>]</kbd> | Wstecz / Dalej | | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>C</kbd> | Kopiuj ścieżkę |
| <kbd>⌘</kbd> <kbd>↑</kbd> | Folder nadrzędny | | <kbd>⌘</kbd> <kbd>⌫</kbd> | Usuń |
| <kbd>⌘</kbd> <kbd>R</kbd> | Odśwież | | <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>N</kbd> | Nowy folder |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>.</kbd> | Pokaż ukryte pliki | | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>N</kbd> | Nowy plik |
| <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>T</kbd> | Pokaż transfery | | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>L</kbd> | Dziennik połączenia |

## Instalacja

1. Pobierz **`Nubo.zip`** z [najnowszego wydania](https://github.com/naymapl/Nubo/releases/latest) i rozpakuj go.
2. Przenieś **`Nubo.app`** do folderu **Aplikacje**.
3. Uruchom Nubo. Aplikacja nie jest notaryzowana przez Apple, więc przy pierwszym uruchomieniu macOS ją zablokuje. Otwórz wtedy **Ustawienia systemowe → Prywatność i ochrona** i kliknij **Otwórz mimo to**.

Możesz też zdjąć blokadę jednym poleceniem w Terminalu:

```bash
xattr -dr com.apple.quarantine /Applications/Nubo.app
```

**Wymagania:** macOS 14 Sonoma lub nowszy, Mac z procesorem Apple (M1 lub nowszy).

## Prywatność i bezpieczeństwo

- Hasła do serwerów i kluczy SSH są przechowywane wyłącznie w **Pęku kluczy macOS**.
- Lista serwerów jest zapisana lokalnie w `~/Library/Application Support/Nubo`. Po włączeniu synchronizacji trafia też na Twój iCloud Drive, ale **bez haseł**.
- Połączenia SFTP przechodzą przez systemowy `ssh` z pełną weryfikacją kluczy serwerów.
- Nubo nie zbiera żadnych danych. Łączy się tylko z serwerami, które sam dodasz, oraz raz dziennie z GitHubem, żeby sprawdzić, czy jest nowa wersja. Nie wysyła przy tym żadnych informacji o Tobie ani Twoich serwerach, a sprawdzanie możesz wyłączyć w Ustawieniach.

## Najczęstsze pytania

**Serwer odrzuca moje hasło, choć jest poprawne.**
Niektórzy dostawcy (np. hostingi współdzielone) dopuszczają przez SFTP tylko logowanie kluczem SSH. Nubo rozpozna taką sytuację i wyświetli podpowiedź. Wygeneruj klucz poleceniem `ssh-keygen -t ed25519`, dodaj klucz publiczny w panelu dostawcy i wskaż plik klucza w ustawieniach serwera.

**Czy Nubo działa na Macach z procesorem Intel?**
Gotowe wydanie jest przygotowane dla procesorów Apple. Na Macu z Intelem możesz zbudować aplikację ze źródeł.

**Jak przenieść serwery na drugiego Maca?**
Włącz **Ustawienia → Synchronizacja → iCloud Drive** na obu komputerach. Hasła wpiszesz ponownie przy pierwszym połączeniu.

## Budowanie ze źródeł

Wymaga Xcode z Swiftem 5.10 lub nowszym.

```bash
git clone https://github.com/naymapl/Nubo.git
cd Nubo
./scripts/build.sh
open build/Nubo.app
```

Skrypt buduje wersję release, dodaje ikonę i podpisuje aplikację lokalnie, a gotowe `Nubo.app` zapisuje w folderze `build/`.

Nowe wydanie publikuje `./scripts/release.sh 1.2 opis.md`: buduje aplikację, pakuje ją jako `Nubo.zip`, dopisuje do opisu sumę SHA-256 (sprawdzaną przez wbudowany aktualizator) i tworzy wydanie na GitHubie.

### Struktura projektu

```
Sources/
├── CCurl/          # cienka nakładka C na systemowy libcurl
└── Nubo/
    ├── SFTP/       # protokół SFTP v3 przez systemowy ssh
    ├── FTP/        # FTP i FTPS przez libcurl
    ├── FS/         # wspólny interfejs plików lokalnych i zdalnych
    ├── Core/       # kolejka transferów, edycja, powiadomienia
    ├── Model/      # serwery, ulubione, synchronizacja iCloud
    └── UI/         # interfejs w SwiftUI i AppKit
```

---

## English

**Nubo** is a lightweight, native SFTP / FTP / FTPS client for macOS on Apple Silicon. It offers a dual-pane browser, drag & drop, a transfer queue with resume, pause and parallel transfers, editing remote files in your favourite editor with automatic upload, favorites with Keychain passwords and optional iCloud Drive sync, and a combined search / quick-connect field. SFTP uses the system `ssh`, so your keys, `~/.ssh/config` and `known_hosts` just work. The interface is available in English and Polish.

[Download the latest release](https://github.com/naymapl/Nubo/releases/latest). The app is not notarized: on first launch open **System Settings → Privacy & Security → Open Anyway**, or run `xattr -dr com.apple.quarantine /Applications/Nubo.app`.
