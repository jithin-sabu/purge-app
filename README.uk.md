[English](README.md) | [简体中文](README.zh-CN.md) | [Русский](README.ru.md) | Українська | [العربية](README.ar.md) | [Türkçe](README.tr.md) | [Português (Brasil)](README.pt-BR.md)

<div align="center">

  <img src="Assets/purge-iOS-Default-1024x1024@1x.png" width="128" alt="Іконка застосунку Purge" />

  <h1>Purge</h1>

  <p><b>Звільніть місце на Mac. Безпечно.</b></p>

  <p>
    Безкоштовний нативний застосунок для Mac з відкритим кодом, який прибирає кеш і сміття,<br/>
    що накопичуються на Mac самі собою. Файли за замовчуванням потрапляють у Кошик, тож їх можна повернути.
  </p>

<p>
  <a href="https://purgemac.com"><img src="https://img.shields.io/badge/website-purgemac.com-blueviolet?logo=data:image/svg%2bxml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgZmlsbD0ibm9uZSIgc3Ryb2tlPSJ3aGl0ZSIgc3Ryb2tlLXdpZHRoPSIyIiBzdHJva2UtbGluZWNhcD0icm91bmQiIHN0cm9rZS1saW5lam9pbj0icm91bmQiPjxjaXJjbGUgY3g9IjEyIiBjeT0iMTIiIHI9IjEwIi8+PHBhdGggZD0iTTIgMTJoMjAiLz48cGF0aCBkPSJNMTIgMmExNS4zIDE1LjMgMCAwIDEgNCAxMCAxNS4zIDE1LjMgMCAwIDEtNCAxMCAxNS4zIDE1LjMgMCAwIDEtNC0xMCAxNS4zIDE1LjMgMCAwIDEgNC0xMHoiLz48L3N2Zz4K" alt="Вебсайт" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/actions/workflows/build.yml"><img src="https://img.shields.io/github/actions/workflow/status/jithin-sabu/purge-app/build.yml?branch=main&label=build" alt="Статус збірки" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/blob/main/LICENSE"><img src="https://img.shields.io/github/license/jithin-sabu/purge-app?color=blue" alt="Ліцензія: MIT" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/releases/latest"><img src="https://img.shields.io/github/v/release/jithin-sabu/purge-app?label=latest&color=red" alt="Остання версія" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/releases"><img src="https://img.shields.io/github/downloads/jithin-sabu/purge-app/total?label=downloads&color=orange" alt="Усього завантажень" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/stargazers"><img src="https://img.shields.io/github/stars/jithin-sabu/purge-app?color=yellow" alt="Зірки на GitHub" /></a>
</p>

<p>
  <a href="https://trendshift.io/repositories/64435" target="_blank"><picture><source media="(prefers-color-scheme: dark)" srcset="https://trendshift.io/api/badge/repositories/64435?theme=dark"><img src="https://trendshift.io/api/badge/repositories/64435?theme=light" alt="jithin-sabu/purge-app | Trendshift" width="250" height="55"/></picture></a>
</p>

  <p>
    <a href="https://github.com/jithin-sabu/purge-app/releases/latest"><b>Завантажити</b></a>
    &nbsp;·&nbsp;
    <a href="#встановлення">Інструкція зі встановлення</a>
    &nbsp;·&nbsp;
    <a href="#збирання-з-вихідного-коду">Збирання з вихідного коду</a>
    &nbsp;·&nbsp;
    <a href="#безпека">Безпека</a>
  </p>

  <img src="Assets/github-hero.png" width="720" alt="Purge шукає на Mac кеш, який безпечно очистити" />

</div>

---

> [!NOTE]
> Інтерфейс Purge поки що доступний англійською, спрощеною китайською, російською, турецькою та арабською мовами, тож на Mac з українською мовою системи застосунок буде англійською. Тому назви кнопок, вкладок і пунктів меню тут залишено англійською, так, як ви побачите їх у застосунку. Якщо цей текст десь розходиться з англійським README, правильним є англійський.

Ваш Mac заповнюється файлами, про які ви не просили: кешами застосунків, журналами, старими інсталяторами, папками збирання, симуляторами, забутими завантаженнями й залишками застосунків, які ви давно видалили. Purge знаходить їх і простою мовою пояснює, що це таке і чи безпечно це видаляти. Потім прибирає безпечне одним клацанням.

Файли переміщуються в Кошик, і Purge ніколи його не очищує, тож їх можна повернути. Деякі речі видаляються назавжди, їх перелічено в розділі [Що потрапляє в Кошик](#що-потрапляє-в-кошик).

## Встановлення

Purge працює на macOS 13 і новіших.

**Через Homebrew**

```bash
brew install --cask purge
```

**Або завантажте вручну**

1. Завантажте `.dmg` з [останнього релізу](https://github.com/jithin-sabu/purge-app/releases/latest).
2. Відкрийте його й перетягніть Purge до папки «Програми».
3. Відкрийте Purge. Застосунок нотаріально засвідчено Apple, тож він відкривається без додаткових кроків.

<details>
<summary>Перевірити завантаження (необов'язково)</summary>

До кожного релізу, починаючи з v1.4.0, додано файл `.dmg.sha256`. Завантажте його в ту саму папку, що й `.dmg`, і виконайте перевірку в цій папці. У прикладі це «Завантаження»:

```bash
cd ~/Downloads
shasum -a 256 -c Purgev*.dmg.sha256
```

Якщо результат закінчується на `OK`, файл точно збігається з опублікованим.

</details>

**«Повний доступ до диска» не обов'язковий.** Без нього Purge сканує App Caches і Dev Tools. З ним Purge також знаходить кеші застосунків з App Store, великі файли, встановлені застосунки й залишки видалених застосунків. Purge запитає про це наприкінці першого запуску. Щоб надати доступ пізніше, натисніть **Look deeper**, потім **Let Purge in** і ввімкніть перемикач Purge у Системних параметрах. Вимкнути доступ можна будь-коли.

## Можливості

### Overview

- Одна смуга для всього диска. Зайняте, вільне й загальне місце Purge бере безпосередньо з тому, тож ці числа збігаються з Системними параметрами.
- Рядок для кожної категорії з її розміром і часткою диска: App Caches, Dev Tools, Large Files, встановлені застосунки й залишки видалених застосунків. Клацніть рядок, щоб відкрити його вкладку.
- **Everything else** відкриває карту решти диска, лише для перегляду: ваші власні файли, місце, яке ви звільняєте в іншому застосунку (Фото, Пошта, Кошик), і те, чим керує macOS.
- **Clean Safe Items** після одного підтвердження переміщує в Кошик усі елементи Safe to Clean.
- **Hidden in System Data** показує локальні знімки Time Machine, а на macOS 27 ще й моделі Apple Intelligence, для видалення яких macOS не дає жодного перемикача.

### App Caches

- Папки кешу окремих застосунків у `~/Library/Caches` і в контейнерах застосунків із пісочницею, кожна з назвою застосунку, іконкою й коротким поясненням.
- Системне сміття: журнали застосунків, звіти про збої, старі інсталятори macOS і залишки файлів оновлень macOS.
- Великі медіакеші застосунків на кшталт Premiere Pro і After Effects.
- Якщо застосунок зберігає кеші в кількох місцях, вони показуються одним рядком.

### Dev Tools

- Кеші Xcode (Derived Data, Archives, Device Support), Homebrew, npm, pnpm, Yarn, CocoaPods, Gradle, Flutter, Docker Desktop, VS Code, Cursor, JetBrains, Cargo, Terraform та інших.
- Папки збирання Xcode, які `xcodebuild -derivedDataPath` створив поза Derived Data. Кожна має мітку Check First і називає проєкт, з якого її зібрано.
- Робочі дерева Git: пов'язані робочі дерева без незакомічених змін, чиї коміти вже в основній гілці або лишаються в їхній гілці. Кожне має мітку Check First, іде разом із папками збирання Xcode, зібраними з нього, і згруповане за тим, чи його злито. Увімкніть Show pull requests from GitHub у налаштуваннях (типово вимкнено), щоб через GitHub CLI бачити, які pull request закрито чи ще відкрито. Робоче дерево та його запис у Git переміщуються в Кошик разом, а гілка лишається. Ігноровані файли в ньому, як-от .env, переміщуються теж. Робочі дерева з незакоміченими змінами, stash, блокуванням або які використовує програма, не показуються. Не показуються й ті, що Purge не може безпечно перевірити: ті, що лежать в iCloud чи інших синхронізованих папках або в репозиторії з підмодулями чи власними фільтрами git або драйверами злиття.
- Симулятори iOS, середовища виконання симуляторів і необов'язковий Metal Toolchain для Xcode.
- Папки збирання в проєктах, з якими ви вже не працюєте: `node_modules`, віртуальні середовища Python, `target` у Rust, результати збирання Flutter, `Pods` та інші, згруповані за проєктами. Ви самі вибираєте, наскільки старим має бути проєкт: від 1 місяця до 2 років. Вік рахується від останньої зміни будь-де в проєкті, зокрема в git, а проєкт, у якому запущено термінал або сервер розробки, ніколи не показується. У проєкті, з яким ви ще працюєте, показуються лише папки збирання понад 100 МБ, як-от `target` у Rust, `.turbo` і `.next`, як Check First.
- Спільна папка збирання Cargo для проєктів на Rust, якщо ви задали її через `CARGO_TARGET_DIR`, `CARGO_BUILD_TARGET_DIR` (його Purge читає, коли `CARGO_TARGET_DIR` не задано) або `build.target-dir`. Вона має мітку Check First, бо кожен проєкт, що її використовує, збиратиметься з нуля. Purge читає це налаштування зі свого оточення, launchd і власного файлу конфігурації Cargo в `$CARGO_HOME` (типово `~/.cargo`), але не з профілю оболонки й не з `.cargo/config.toml` проєкту. Обидві змінні мають містити абсолютний шлях: з відносним, як-от `../cargo-target`, рядка не буде.
- Git worktrees, які залишили інструменти програмування зі ШІ, коли їхній репозиторій уже не має їх у списку.

<p align="center">
  <img src="Assets/readme/dev-tools.png" width="600" alt="Dev Tools зі списком кешів з мітками Safe to Clean і Check First" />
</p>

### Large Files

- Великі файли в папках «Документи», «Робочий стіл», «Завантаження», «Фільми», «Музика» й «Зображення», а також у будь-яких папках чи на дисках, які ви додасте.
- Фільтри за розміром і за тим, коли ви востаннє відкривали файл, або за типом: відео, зображення, архіви, документи, віртуальні машини та інше.
- Віртуальні машини Parallels, UTM, VMware Fusion, VirtualBox і Tart, по одному рядку на машину. Машина, яка зараз використовується, у список не потрапляє.
- **Duplicates** знаходить побайтові копії й підказує, яку залишити.
- **AI Models** показує локальні моделі, по рядку на модель, з Ollama, LM Studio, кешу Hugging Face, Whisper, GPT4All, Jan, Draw Things та інших. Для Ollama розмір враховує лише те, що звільнить видалення моделі.
- **Keep Only in iCloud** звільняє місце, яке файл iCloud займає на цьому Mac, і залишає файл в iCloud, так само як команда Remove Download у Finder.
- Quick Look і Show in Finder у кожному рядку.
- Бібліотеки Фото, Музики та інших застосунків Purge не чіпає.

<p align="center">
  <img src="Assets/readme/large-files.png" width="600" alt="Large Files зі списком моделей ШІ, великих завантажень і дубліката" />
</p>

### App Uninstaller

- Видаляє застосунок разом із його кешами, налаштуваннями, контейнерами, збереженим станом, журналами й помічниками входу. Якщо перетягнути застосунок у Кошик самостійно, усе це залишиться.
- Перш ніж щось переміститься, вікно перегляду показує кожен елемент із шляхом і розміром. Зіставлення суворе, а все, чим досі користується інший встановлений застосунок, залишається на місці й позначається.
- Purge просить запущений застосунок завершити роботу й ніколи не закриває його примусово. Якщо застосунок не завершується, він залишається встановленим.
- **Leftovers** знаходить файли застосунків, які ви вже видалили. **Command-Line Tools** видаляє інструменти, встановлені скриптом або через Homebrew, npm, pipx, uv чи Cargo.
- Необов'язково: переглядайте залишки застосунку одразу після того, як видалите його, або клацніть застосунок у Finder правою кнопкою й виберіть **Uninstall with Purge**.

<p align="center">
  <img src="Assets/readme/uninstaller.png" width="600" alt="Вікно перегляду App Uninstaller зі списком VLC і його залишків" />
</p>

### Очищення за розкладом

- Увімкніть **Clean automatically** у **Settings → Cleaning** і виберіть: щотижня, щомісяця, раз на 3 місяці або власний інтервал.
- Очищення за розкладом бере лише елементи Safe to Clean і переміщує їх у Кошик. Першого разу Purge показує все, що збирається перемістити, і чекає на вас.
- Purge нагадує, коли настав час очищення, і виконує його, коли ви наступного разу відкриєте Purge. У фоні він ніколи не очищує.
- **Cleaning history** у **Settings → Updates and History** показує кожне очищення: що воно перемістило і скільки місця звільнило.

### Поза головним вікном

- **Рядок меню**: необов'язковий значок, який показує, скільки місця можна звільнити, і запускає безпечне очищення.
- **Швидкі команди й Spotlight**: Scan for Junk, Clean Safe Junk і Uninstall an App.
- **Мови**: англійська, спрощена китайська, російська, турецька, арабська й бразильська португальська. Purge використовує мову вашої системи.

Кожну функцію й налаштування описано на сторінці [Purge in detail](docs/features.md) (англійською).

## Мітки безпеки

Кожен елемент, який показує Purge, має мітку й пояснення простою мовою.

| Мітка | Значення |
| --- | --- |
| **Safe to Clean** | Лише дані, які застосунок відновлює сам, наприклад кеш або папка збирання. |
| **Check First** | Імовірно, це можна видалити, але ви можете дещо втратити: час на повільне відновлення, повторне завантаження або налаштування. Спершу прочитайте пояснення. |

Clean Safe Items і очищення за розкладом беруть лише елементи Safe to Clean. Папки, яких Purge не розпізнає, взагалі не показуються.

## Що потрапляє в Кошик

Файли й папки переміщуються в Кошик, і Purge ніколи його не очищує. Деякі речі не можна перемістити в Кошик, тому Purge видаляє їх назавжди. Він повідомляє про це там, де ви їх вибираєте, і ніколи не позначає їх як Safe to Clean:

- Симулятори iOS і середовища виконання симуляторів, через `simctl` з Xcode
- Metal Toolchain для Xcode, який Xcode знову завантажить, коли він знадобиться проєкту
- Локальні знімки Time Machine. Purge залишає найновіший знімок, усі знімки, що залишилися від резервних копій, і ті, що зараз використовуються або захищені macOS
- Моделі Apple Intelligence на macOS 27, які Purge може завантажити знову
- Інструменти командного рядка й застосунки Homebrew, якщо ви вирішите видалити їх через їхній менеджер пакетів

Папка Docker Desktop переміщується в Кошик. Purge не запускає `docker system prune`.

## Безпека

Purge видаляє файли, тому безпека на першому місці.

- **Кошик за замовчуванням**: Усе, що видаляє Purge, крім короткого списку вище, потрапляє в Кошик.
- **Лише за списком дозволеного**: Purge очищує тільки місця зі свого списку безпечних і не чіпає того, чого не розпізнає. Усі вони перелічені на [сторінці безпеки](https://purgemac.com/safety/).
- **Повторна перевірка під час видалення**: Безпосередньо перед тим, як щось перемістити, Purge ще раз перевіряє кожен шлях за своїми правилами безпеки, а для папок проєктів перевіряє git і lock-файли.
- **Помічник із правами root вимкнено за замовчуванням**: Невеликий помічник, що працює від root і потрібен для застосунків, встановлених адміністратором, вимкнено, доки ви його не ввімкнете. Його вихідний код лежить у `PurgeHelper/`.
- **Відкритий код і підпис**: Уся логіка видалення є в цьому репозиторії. Застосунок нотаріально засвідчено Apple, а будь-яке оновлення без підпису ключем розробника Purge відхиляє.

Знайшли шлях, який Purge може видалити, хоча не повинен? Повідомте про це приватно, як описано в [SECURITY.md](SECURITY.md).

## Конфіденційність

- Purge працює повністю на вашому Mac. Нічого з того, що ви скануєте чи очищуєте, нікуди не вивантажується.
- Purge не використовує ШІ.
- Purge звертається до мережі лише заради оновлень. Раз на день він перевіряє їх і завантажує оновлення, коли ви його встановлюєте, або у фоні, якщо ввімкнено **Install updates automatically**. Перевірка надсилає версію Purge і нічого про вас чи ваш Mac, а вимкнути її можна в **Settings → Updates and History**.

[Докладніше про конфіденційність](docs/features.md#privacy) (англійською).

## Сполучення клавіш

| Сполучення | Дія |
| --- | --- |
| ⌘R | Сканувати поточну вкладку |
| ⇧⌘R | Scan Everything |
| Від ⌘1 до ⌘5 | Перейти до Overview, App Caches, Dev Tools, Large Files або App Uninstaller |
| Від ⌥⌘1 до ⌥⌘3 | Показати All, Safe to Clean або Check First |
| ⌘F | Пошук у Large Files і App Uninstaller |
| ⌘, | Відкрити Settings |

## Часті запитання

**Чи можна скасувати очищення?**
Так, для всього, що потрапило в Кошик. Повертайте файли з Кошика у Finder, доки не очистили його. **Settings → Updates and History → Cleaning history** показує, що куди пішло. Те, що видалено назавжди, повернути не можна, але частину цього Xcode і Purge можуть завантажити знову.

**Чи не зламає очищення мої застосунки?**
Елементи Safe to Clean містять дані, які застосунок відновлює сам. Під час першого запуску після очищення застосунок може працювати трохи повільніше, поки відновлює кеш. Елементи Check First пояснюють, що ви можете втратити.

**Чому Purge не очищує все, що знаходить?**
Purge очищує тільки те, що, як він знає, безпечно видаляти. Папка, якої він не розпізнає, може містити налаштування, ключі або вашу власну роботу, тож Purge її не чіпає.

**Чи потрібен Purge «Повний доступ до диска»?**
Ні. Без нього доступні App Caches і Dev Tools. З ним також доступні Large Files, App Uninstaller і залишки.

**Як оновити Purge?**
Purge раз на день перевіряє оновлення й показує список змін, перш ніж щось встановити. У **Settings → Updates and History** можна ввімкнути автоматичне встановлення оновлень або вимкнути перевірку. Якщо ви встановлювали через Homebrew, виконайте `brew upgrade --cask purge`. В обох випадках ваші налаштування, розклад та історія зберігаються. [Докладніше про оновлення](docs/features.md#updating) (англійською).

**Як видалити Purge?**
Виберіть **Uninstall Purge…** у меню Purge. Purge вимкне все, що запускає у фоні, і перемістить себе в Кошик. Ваші налаштування й історія залишаться, якщо ви не поставите позначку, щоб перемістити в Кошик і їх. [Докладніше про видалення](docs/features.md#uninstalling) (англійською).

## Вимоги

- macOS 13 або новіша, на Apple silicon чи Intel
- «Повний доступ до диска», необов'язково, для Large Files, App Uninstaller і залишків
- Xcode, необов'язково, для симуляторів iOS і середовищ виконання симуляторів. Якщо ви видалили Xcode, Purge однаково знайде симулятори, які від нього залишилися

## Збирання з вихідного коду

Знадобиться Xcode 26 або новіший, а йому потрібна macOS 15.6 або новіша. Зібраний застосунок працює на macOS 13 і новіших.

```bash
git clone https://github.com/jithin-sabu/purge-app.git
cd purge-app
open purge.xcodeproj
```

Виберіть схему **purge** і натисніть **⌘R**. У **Signing & Capabilities** виберіть свою команду або **Sign to Run Locally**. Збирання й тести з командного рядка описано в [CONTRIBUTING.md](CONTRIBUTING.md#building-and-testing) (англійською).

## Участь у розробці

Звіти про помилки, знахідки щодо безпеки й пул-реквести вітаються. Почніть із [CONTRIBUTING.md](CONTRIBUTING.md). Зміни в тому, що Purge може видалити, перевіряються суворіше, і це зроблено навмисно.

## Ліцензія

MIT. Див. [LICENSE](LICENSE).

## Підтримка

Purge безкоштовний. Якщо він звільнив вам місце, можете підтримати проєкт на екрані **About** у застосунку або через [Buy Me a Coffee](https://buymeacoffee.com/jithinsabu).

<div align="center">

<a href="https://buymeacoffee.com/jithinsabu"><img src="https://img.shields.io/badge/support-Buy_me_a_coffee-FFDD00?style=flat&logo=buymeacoffee&logoColor=white" alt="Buy me a coffee" /></a>

</div>

---

<div align="center">

**Jithin Sabu**

<a href="https://jithinsabu.com"><img src="https://img.shields.io/badge/jithinsabu.com-black?style=flat&logo=safari&logoColor=white" alt="Вебсайт" /></a>
<a href="https://linkedin.com/in/jithinsabu"><img src="https://img.shields.io/badge/LinkedIn-0A66C2?style=flat&logo=linkedin&logoColor=white" alt="LinkedIn" /></a>
<a href="https://x.com/sabu_jithin"><img src="https://img.shields.io/badge/X-000000?style=flat&logo=x&logoColor=white" alt="X" /></a>
<a href="mailto:jithin@purgemac.com"><img src="https://img.shields.io/badge/Email-EA4335?style=flat&logo=gmail&logoColor=white" alt="Email" /></a>

</div>
