<div align="center">

<img src="https://raw.githubusercontent.com/tune-music/.github/main/profile/logo.png" width="88" alt="Tune для iOS" />

<h1>Tune для iOS</h1>

<p><b>Нативный клиент Яндекс Музыки для iPhone и iPad на SwiftUI</b><br />
«Без цензуры», «Каталог Tune», темы с параллаксом, CarPlay, Live Activities и офлайн-библиотека.</p>

<p>
  <a href="https://github.com/tune-music/tune-ios/releases/latest"><img src="https://img.shields.io/github/release-date/tune-music/tune-ios?style=for-the-badge&label=%D0%9E%D0%B1%D0%BD%D0%BE%D0%B2%D0%BB%D0%B5%D0%BD%D0%BE&labelColor=18181b&color=facc15" alt="Последнее обновление" /></a>
  <a href="https://github.com/tune-music/tune-ios/releases"><img src="https://img.shields.io/github/downloads/tune-music/tune-ios/total?style=for-the-badge&label=%D0%97%D0%B0%D0%B3%D1%80%D1%83%D0%B7%D0%BA%D0%B8&labelColor=18181b&color=27272a" alt="Загрузки" /></a>
  <img src="https://img.shields.io/badge/iOS-16%2B%20%7C%20iPadOS-27272a?style=for-the-badge&logo=apple&logoColor=white&labelColor=18181b" alt="iOS 16+ / iPadOS" />
  <img src="https://img.shields.io/badge/Swift-SwiftUI-27272a?style=for-the-badge&logo=swift&logoColor=white&labelColor=18181b" alt="Swift / SwiftUI" />
  <a href="#установка-и-обновления"><img src="https://img.shields.io/badge/AltStore-SideStore-27272a?style=for-the-badge&labelColor=18181b" alt="AltStore / SideStore" /></a>
</p>

<p>
  <a href="https://tune-music.github.io/#ios"><b>Сайт</b></a> &nbsp;·&nbsp;
  <a href="https://github.com/tune-music/tune-ios/releases/latest/download/Tune.ipa"><b>Скачать Tune.ipa</b></a> &nbsp;·&nbsp;
  <a href="#установка-и-обновления"><b>Источник AltStore</b></a> &nbsp;·&nbsp;
  <a href="https://github.com/tune-music"><b>Все проекты Tune</b></a>
</p>

</div>

---

## Скриншоты

<table align="center">
  <tr>
    <td align="center" width="25%">
      <img src="https://github.com/tune-music/tune-ios/releases/latest/download/shot-home.png" width="205" alt="Главная и Моя волна" />
      <br /><sub><b>Главная и «Моя волна»</b></sub>
    </td>
    <td align="center" width="25%">
      <img src="https://github.com/tune-music/tune-ios/releases/latest/download/shot-player.png" width="205" alt="Полноэкранный плеер" />
      <br /><sub><b>Плеер</b></sub>
    </td>
    <td align="center" width="25%">
      <img src="https://github.com/tune-music/tune-ios/releases/latest/download/shot-library.png" width="205" alt="Коллекция" />
      <br /><sub><b>Коллекция и офлайн</b></sub>
    </td>
    <td align="center" width="25%">
      <img src="https://github.com/tune-music/tune-ios/releases/latest/download/shot-search.png" width="205" alt="Поиск" />
      <br /><sub><b>Поиск</b></sub>
    </td>
  </tr>
</table>

---

## Возможности

- **Без цензуры и блюра.** Оригинальные версии треков, обложки и названия по списку [FckCensor](https://github.com/Hazzz895/FckCensorData), выбор версии Яндекса или без цензуры прямо в плеере, ручная подмена треков, альбомов и исполнителей и загрузка личных аудиофайлов.
- **Каталог Tune и Tune Sync.** Дополнительная библиотека удалённых и редких треков и альбомов с пометкой `T` (из репозитория [tune-catalog-data](https://github.com/tune-music/tune-catalog-data)). Автоматическая синхронизация лайков, плейлистов и истории прослушиваний между iOS, Windows и Android.
- **Другие сервисы.** Поиск, воспроизведение и скачивание недоступных треков из ВКонтакте, SoundCloud без VPN (многопоточная загрузка фрагментами) и открытых каталогов — с выбором и закреплением нужного варианта.
- **Темы с параллаксом, видеофон и иконки.** Темы Aquarium, Night of Knights (с реактивными глазами под музыку), Frutiger Aero, EVERYTHING WILL FREEZE и Kokou no Sousei с многослойным 120 Гц параллаксом и настройками стекла. Видеофон в плеере, выбор иконки приложения («Tune», «Tune Альтернатива», «Без цензуры»), светлая и тёмная темы.
- **Звук и Music Haptics.** 10-полосный эквалайзер с пресетами, 8D-звук, стереореверб большого зала, скорость от 0,5× до 2× с сохранением или изменением тона, кроссфейд, выравнивание громкости, Apple Music Haptics (iOS 18+) и встроенный режим вибрации «Весь трек».
- **Офлайн и медиатека.** Фоновые загрузки и автоскачивание плейлистов, офлайн-волна и офлайн-поиск по скачанным трекам, синхронные тексты (Яндекс, LRCLIB, NetEase), чарт, клипы, афиша концертов, импорт и экспорт плейлистов (TXT / M3U / M3U8), статистика и несколько аккаунтов.
- **Интеграция с iOS.** CarPlay, Live Activities и Dynamic Island с кнопками и полосой прогресса, виджет, команды Siri, Ynison и Яндекс Станции, панель с Liquid Glass на iOS 26+.

---

## Установка и обновления

1. Установите **AltStore** или **SideStore** (для первой установки самого магазина понадобится компьютер).
2. Откройте вкладку **Sources**, нажмите **«+»** и добавьте ссылку на источник:

   ```text
   https://github.com/tune-music/tune-ios/releases/latest/download/altstore.json
   ```

3. Найдите Tune в добавленном источнике и нажмите **Установить**.

### Актуальные обновления

AltStore и SideStore не всегда сразу показывают актуальную версию из источника. Чтобы гарантированно получать свежую сборку, обновляйте приложение через сам клиент Tune: когда внутри Tune появится уведомление об обновлении, нажмите на него — откроется выбранный источник (AltStore или SideStore) и сразу запустится обновление.

### Другие способы установки

**Dev (тестовая версия).** Отдельное приложение `dev.tune.music.dev`, устанавливается рядом со стабильной Tune и обновляется независимо:

```text
https://github.com/tune-music/tune-ios/releases/download/dev/altstore-dev.json
```

**Файлом.** Скачайте на iPhone [Tune.ipa](https://github.com/tune-music/tune-ios/releases/latest/download/Tune.ipa) и откройте его в SideStore или AltStore (`My Apps` → `+`).

Обновление ставится поверх старой версии: скачанная музыка и вход сохраняются. Музыка пропадает, только если удалить приложение.

---

## Проекты Tune

| Проект | Платформа | Стек | Релиз |
| :--- | :--- | :--- | :--- |
| [**Tune Native**](https://github.com/tune-music/tune-native) | Windows 10/11 | Rust · iced · wgpu | [![Release](https://img.shields.io/github/v/release/tune-music/tune-native?style=flat-square&labelColor=18181b&color=facc15)](https://github.com/tune-music/tune-native/releases/latest) |
| **Tune для iOS** *(вы здесь)* | iOS 16+ · iPadOS | Swift · SwiftUI | [![Release](https://img.shields.io/github/release-date/tune-music/tune-ios?style=flat-square&label=latest&labelColor=18181b&color=facc15)](https://github.com/tune-music/tune-ios/releases/latest) |
| [**Tune для Android**](https://github.com/tune-music/tune-android) | Android 8.0+ | Kotlin · Media3 | [![Release](https://img.shields.io/github/v/release/tune-music/tune-android?style=flat-square&labelColor=18181b&color=facc15)](https://github.com/tune-music/tune-android/releases/latest) |
| [**Каталог Tune**](https://github.com/tune-music/tune-catalog-data) | Данные | JSON | — |

---

<details>
<summary><b>Сборка из исходников, Tune Dev, CarPlay и структура проекта</b></summary>

<br />

### Сборка

Сборку делает GitHub Actions (`.github/workflows/build.yml`) на каждый push; сборка из `main` попадает в релиз `latest`. На Mac то же самое:

```bash
brew install xcodegen
xcodegen generate && open Tune.xcodeproj
```

### Tune Dev

Ветка `dev` собирает отдельное приложение `dev.tune.music.dev` с отдельным виджетом. Оно устанавливается рядом с обычной Tune; аккаунт и загрузки в Dev нужно настроить заново. Для локальной сборки используйте схему `Tune` и конфигурацию `Dev`. Для частного HTTPS-хоста адрес своей ленты можно указать через `TUNE_DEV_SOURCE_URL` при сборке.

Пуш в `dev` запускает проверку в Actions, но ничего не публикует по умолчанию. Если включить публичную публикацию переменной `TUNE_DEV_PUBLIC=true`, prerelease `dev` получает отдельный IPA и `altstore-dev.json` для AltStore Classic или SideStore. Стабильный источник это не меняет.

### CarPlay

Для CarPlay выберите схему **Tune-CarPlay** и укажите свою команду в **Signing & Capabilities**. Профиль подписи для `dev.tune.music` должен содержать разрешение CarPlay Audio. Если у вашей команды зарегистрирован другой Bundle ID, укажите его для приложения и расширения виджета. [Разрешения CarPlay](https://developer.apple.com/documentation/carplay/requesting-carplay-entitlements)

Схема **Tune** используется для релиза AltStore. Для проверки интерфейса CarPlay на Mac можно выбрать схему **Tune-CarPlay** и открыть внешний дисплей CarPlay в iOS Simulator. [Симулятор CarPlay](https://developer.apple.com/documentation/carplay/using-the-carplay-simulator)

### Где что лежит

- `Tune/Core/API.swift` — запросы к API Яндекс Музыки.
- `Tune/Core/Player.swift` — плеер: очередь, фон, экран блокировки, волна.
- `Tune/Core/Downloads.swift` — скачанные треки (`Application Support/Tune/Tracks`).
- `Tune/Core/Uncensor.swift` — список FckCensor и подмены.
- `Tune/UI` — экраны.

</details>

---

<div align="center">
  <sub>Tune — независимый проект, не связанный с Яндексом. «Яндекс Музыка» — товарный знак ООО «Яндекс».</sub>
</div>
