[English](README.md) | [简体中文](README.zh-CN.md) | [Русский](README.ru.md) | [Українська](README.uk.md) | [العربية](README.ar.md) | Türkçe | [Português (Brasil)](README.pt-BR.md)

<div align="center">

  <img src="Assets/purge-iOS-Default-1024x1024@1x.png" width="128" alt="Purge uygulama simgesi" />

  <h1>Purge</h1>

  <p><b>Mac'inizde yer açın. Güvenle.</b></p>

  <p>
    Mac'inizin kendiliğinden biriktirdiği önbellek ve gereksiz dosyaları temizleyen ücretsiz, açık kaynaklı, yerel bir Mac uygulaması.<br/>
    Dosyalar varsayılan olarak Çöp Sepeti'ne taşınır; böylece isterseniz geri alabilirsiniz.
  </p>

<p>
  <a href="https://purgemac.com"><img src="https://img.shields.io/badge/website-purgemac.com-blueviolet?logo=data:image/svg%2bxml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgZmlsbD0ibm9uZSIgc3Ryb2tlPSJ3aGl0ZSIgc3Ryb2tlLXdpZHRoPSIyIiBzdHJva2UtbGluZWNhcD0icm91bmQiIHN0cm9rZS1saW5lam9pbj0icm91bmQiPjxjaXJjbGUgY3g9IjEyIiBjeT0iMTIiIHI9IjEwIi8+PHBhdGggZD0iTTIgMTJoMjAiLz48cGF0aCBkPSJNMTIgMmExNS4zIDE1LjMgMCAwIDEgNCAxMCAxNS4zIDE1LjMgMCAwIDEtNCAxMCAxNS4zIDE1LjMgMCAwIDEtNC0xMCAxNS4zIDE1LjMgMCAwIDEgNC0xMHoiLz48L3N2Zz4K" alt="Web sitesi" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/actions/workflows/build.yml"><img src="https://img.shields.io/github/actions/workflow/status/jithin-sabu/purge-app/build.yml?branch=main&label=build" alt="Derleme durumu" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/blob/main/LICENSE"><img src="https://img.shields.io/github/license/jithin-sabu/purge-app?color=blue" alt="Lisans: MIT" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/releases/latest"><img src="https://img.shields.io/github/v/release/jithin-sabu/purge-app?label=latest&color=red" alt="Son sürüm" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/releases"><img src="https://img.shields.io/github/downloads/jithin-sabu/purge-app/total?label=downloads&color=orange" alt="Toplam indirme" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/stargazers"><img src="https://img.shields.io/github/stars/jithin-sabu/purge-app?color=yellow" alt="GitHub yıldızları" /></a>
</p>

<p>
  <a href="https://trendshift.io/repositories/64435" target="_blank"><picture><source media="(prefers-color-scheme: dark)" srcset="https://trendshift.io/api/badge/repositories/64435?theme=dark"><img src="https://trendshift.io/api/badge/repositories/64435?theme=light" alt="jithin-sabu/purge-app | Trendshift" width="250" height="55"/></picture></a>
</p>

  <p>
    <a href="https://github.com/jithin-sabu/purge-app/releases/latest"><b>İndir</b></a>
    &nbsp;·&nbsp;
    <a href="#kurulum">Kurulum kılavuzu</a>
    &nbsp;·&nbsp;
    <a href="#kaynak-koddan-derleme">Kaynak koddan derle</a>
    &nbsp;·&nbsp;
    <a href="#g%C3%BCvenlik">Güvenlik</a>
  </p>

  <img src="Assets/github-hero.png" width="720" alt="Purge, Mac'te güvenle temizlenebilecek önbellekleri tarıyor" />

</div>

---

Mac'iniz hiç istemediğiniz dosyalarla dolar: uygulama önbellekleri, günlükler, eski yükleyiciler, derleme klasörleri, simülatörler, unutulmuş indirmeler ve uzun zaman önce sildiğiniz uygulamaların artıkları. Purge bunları bulur ve her birinin ne olduğunu, kaldırılmasının güvenli olup olmadığını sade bir dille anlatır. Sonra güvenli olanları tek tıkla temizler.

Dosyalar Çöp Sepeti'ne gider ve Purge Çöp Sepeti'ni asla boşaltmaz, böylece onları geri koyabilirsiniz. Birkaç şey kalıcı olarak silinir. Bunlar [Çöp Sepeti'ne ne gider](#çöp-sepetine-ne-gider) bölümünde listelenir.

## Kurulum

Purge, macOS 13 veya üstünü gerektirir.

**Homebrew ile**

```bash
brew install --cask purge
```

**Ya da indirerek**

1. [Son sürümden](https://github.com/jithin-sabu/purge-app/releases/latest) `.dmg` dosyasını indirin.
2. Açın ve Purge'ü Uygulamalar klasörüne sürükleyin.
3. Purge'ü açın. Apple tarafından onaylandığı (notarized) için ek bir adım gerekmeden açılır.

<details>
<summary>İndirmenizi doğrulayın (isteğe bağlı)</summary>

v1.4.0 ve sonraki her sürümde bir `.dmg.sha256` dosyası bulunur. Bu dosyayı `.dmg` ile aynı klasöre indirin ve denetimi o klasörde çalıştırın. Bu örnekte klasör İndirilenler:

```bash
cd ~/Downloads
shasum -a 256 -c Purgev*.dmg.sha256
```

Sonuç `OK` ile bitiyorsa dosya, yayımlanan dosyanın birebir aynısıdır.

</details>

**Tam Disk Erişimi isteğe bağlıdır.** Bu izin olmadan Purge, Uygulama Önbellekleri ve Geliştirici Araçları'nı tarar. İzin verildiğinde App Store uygulamalarının önbelleklerini, büyük dosyaları, yüklü uygulamaları ve silinmiş uygulamaların artıklarını da bulur. Purge bunu ilk çalıştırmanın sonunda sorar. İzni sonradan vermek için **Daha derine bak** düğmesine, ardından **Purge'e izin ver** düğmesine tıklayın ve Sistem Ayarları'nda Purge'ün anahtarını açın. İzni istediğiniz zaman yeniden kapatabilirsiniz.

## Özellikler

### Genel Bakış

- Tüm disk için tek bir çubuk. Kullanılan, boş ve toplam alan doğrudan birimden okunur, bu yüzden Sistem Ayarları'ndaki değerlerle aynıdır.
- Her kategori için boyutunu ve diskteki payını gösteren bir satır: Uygulama Önbellekleri, Geliştirici Araçları, Büyük Dosyalar, yüklü uygulamalar ve silinmiş uygulamaların artıkları. Bir kategorinin sekmesini açmak için satırına tıklayın.
- **Diğer her şey**, diskin geri kalanının salt okunur bir haritasını açar: kendi dosyalarınız, başka bir uygulamadan boşaltacağınız alan (Fotoğraflar, Mail, Çöp Sepeti) ve macOS'in yönettikleri.
- **Güvenli Öğeleri Temizle**, tek bir onaydan sonra tüm "Güvenle Temizlenebilir" öğeleri Çöp Sepeti'ne taşır.
- **Sistem Verileri'nde gizli**, Time Machine yerel anlık görüntülerini ve macOS 27'de, macOS'un kaldırmanız için hiçbir anahtar sunmadığı Apple Intelligence modellerini gösterir.

### Uygulama Önbellekleri

- `~/Library/Caches` içindeki ve sandbox'lı uygulamaların kapsayıcılarındaki uygulama başına önbellek klasörleri. Her biri uygulamanın adı, simgesi ve kısa bir açıklamayla gösterilir.
- Sistem gereksizleri: uygulama günlükleri, çökme raporları, eski macOS yükleyicileri ve artakalan macOS güncelleme dosyaları.
- Video düzenleyiciler: Premiere Pro ve After Effects'in ortak medya önbelleği, DaVinci Resolve'un render önbelleği ve VN projeleri. Her proje, VN'nin içine kopyaladığı kliplerle birlikte ayrı bir Önce Kontrol Et satırıdır. Purge bir projeyi yalnızca VN kapalıyken taşır.
- Bir uygulama önbelleklerini birkaç yerde tutuyorsa bunlar tek satır olarak görünür.

### Geliştirici Araçları

- Xcode (Derived Data, Archives, Device Support), Homebrew, npm, pnpm, Yarn, CocoaPods, Gradle, Flutter, Docker Desktop, VS Code, Cursor, JetBrains, Cargo, Terraform ve diğerlerinin önbellekleri.
- `xcodebuild -derivedDataPath` komutunun Derived Data dışına koyduğu Xcode derleme klasörleri. Her biri "Önce Kontrol Et" olarak işaretlenir ve hangi projeden derlendiğini gösterir.
- Git çalışma ağaçları: commit edilmemiş bir şey içermeyen, commit'leri zaten varsayılan dalda olan ya da kendi dalında kalan bağlı çalışma ağaçları. Her biri "Önce Kontrol Et" olarak işaretlenir, ondan derlenen Xcode derleme klasörleriyle birlikte gelir ve birleştirilip birleştirilmediğine göre gruplanır. Hangi pull request'lerin kapatıldığını ya da hâlâ açık olduğunu GitHub CLI ile görmek için Ayarlar'da "GitHub'daki pull request'leri göster"i açın (varsayılan olarak kapalı). Çalışma ağacı ve Git'teki kaydı birlikte Çöp Sepeti'ne taşınır, dal kalır. İçindeki .env gibi yok sayılan dosyalar da gider. Commit edilmemiş değişiklikleri, stash'i ya da kilidi olan veya bir programın kullandığı çalışma ağaçları listelenmez. Purge'ün güvenle denetleyemedikleri de listelenmez: iCloud'da ya da başka eşitlenen klasörlerde olanlar, ya da alt modülleri veya kendi git filtreleri ya da birleştirme sürücüleri olan bir depodakiler.
- iOS simülatörleri, simülatör çalışma zamanları ve Xcode'un isteğe bağlı Metal Araç Zinciri.
- Artık üzerinde çalışmadığınız projelerdeki derleme klasörleri: `node_modules`, Python sanal ortamları, Rust `target`, Flutter derleme çıktısı, `Pods` ve diğerleri. Bunlar projeye göre gruplanır. Bir projenin ne kadar eski olması gerektiğini 1 aydan 2 yıla kadar siz seçersiniz. Yaş, git etkinliği dahil projenin herhangi bir yerindeki son değişiklikten itibaren sayılır. İçinde terminal veya geliştirme sunucusu çalışan bir proje hiç gösterilmez. Hâlâ üzerinde çalıştığınız bir proje yalnızca 100 MB'tan büyük derleme klasörlerini (Rust `target`, `.turbo` ve `.next` gibi) Önce Kontrol Et olarak gösterir.
- `CARGO_TARGET_DIR`, `CARGO_BUILD_TARGET_DIR` (`CARGO_TARGET_DIR` ayarlı değilse okunur) veya `build.target-dir` ile ayarladığınızda Cargo'nun Rust projeleri arasında paylaştığı derleme klasörü. "Önce Kontrol Et" olarak işaretlenir, çünkü onu kullanan her proje sıfırdan derlenir. Purge bu ayarı kendi ortamından, launchd'den ve Cargo'nun `$CARGO_HOME` içindeki (varsayılan olarak `~/.cargo`) kendi yapılandırma dosyasından okur; kabuk profilinden ya da bir projenin `.cargo/config.toml` dosyasından okumaz. İki değişken de mutlak bir yol içermeli: `../cargo-target` gibi göreli bir yol satır göstermez.
- Yapay zekâ kodlama araçlarının geride bıraktığı git worktree'leri. Bunlar, ait oldukları depo artık onları listelemediğinde gösterilir.
- Claude Code oturumları: klasörü artık olmayan ya da "Projeler şu süreden sonra eski sayılır" ayarındaki süre boyunca kullanmadığınız projelerin geçmiş konuşmaları. Her proje ayrı bir Önce Kontrol Et satırıdır. Çöp Sepeti'ne yalnızca oturumlar gider. Projenin bellek notları kalır.

<p align="center">
  <img src="Assets/readme/dev-tools.png" width="600" alt="Önbellekleri Güvenle Temizlenebilir ve Önce Kontrol Et etiketleriyle listeleyen Geliştirici Araçları" />
</p>

### Büyük Dosyalar

- Belgeler, Masaüstü, İndirilenler, Filmler, Müzik ve Resimler klasörlerindeki ve eklediğiniz klasör ya da sürücülerdeki büyük dosyalar.
- Boyuta ve bir dosyayı en son ne zaman kullandığınıza ya da türe göre filtreleyin: videolar, görseller, arşivler, belgeler, sanal makineler ve diğerleri.
- Parallels, UTM, VMware Fusion, VirtualBox ve Tart sanal makineleri, her biri tek satır. Kullanımdaki bir sanal makine listede görünmez.
- **Yükleyiciler**, İndirilenler ve Masaüstü klasörlerinde kalan disk görüntülerini ve paketleri boyutuna bakmadan listeler.
- **Kopyalar**, bayt bayt aynı olan kopyaları bulur ve hangisinin saklanacağını önerir.
- **Yapay Zekâ Modelleri**, Ollama, LM Studio, Hugging Face önbelleği, Whisper, GPT4All, Jan, Draw Things ve diğerlerindeki yerel modelleri her model için bir satır olacak şekilde listeler. Ollama'da boyut, yalnızca modeli silmenin boşaltacağı alanı sayar.
- **Yalnızca iCloud'da Tut**, bir iCloud dosyasının bu Mac'te kapladığı alanı boşaltır ve dosyayı iCloud'da tutar. Finder'daki İndirileni Kaldır komutuyla aynı işi yapar.
- Her satırda Hızlı Bakış ve Finder'da Göster bulunur.
- Fotoğraflar, Müzik ve diğer uygulama kitaplıklarına dokunulmaz.

<p align="center">
  <img src="Assets/readme/large-files.png" width="600" alt="Yapay zekâ modellerini, büyük indirmeleri ve bir kopya dosyayı listeleyen Büyük Dosyalar" />
</p>

### Uygulama Kaldırıcı

- Bir uygulamayı önbellekleri, tercihleri, kapsayıcıları, kayıtlı durumu, günlükleri ve oturum açma yardımcılarıyla birlikte kaldırır. Bir uygulamayı Çöp Sepeti'ne kendiniz sürüklerseniz bunların hepsi geride kalır.
- Herhangi bir şey taşınmadan önce bir inceleme sayfası her öğeyi yolu ve boyutuyla listeler. Eşleştirme katıdır. Yüklü başka bir uygulamanın hâlâ kullandığı her şey yerinde bırakılır ve işaretlenir.
- Purge çalışan bir uygulamadan kapanmasını ister ve onu asla zorla kapatmaz. Uygulama kapanmazsa yüklü kalır.
- **Artıklar**, daha önce sildiğiniz uygulamalardan kalan dosyaları bulur. **Komut Satırı Araçları**, bir betikle Homebrew, npm, pnpm, pipx, uv veya Cargo ile ya da `go install` komutuyla yüklenen araçları kaldırır.
- İsteğe bağlı: bir uygulamayı siler silmez artıklarını inceleyin ya da Finder'da bir uygulamaya sağ tıklayıp **Purge ile Kaldır** komutunu seçin.

<p align="center">
  <img src="Assets/readme/uninstaller.png" width="600" alt="VLC'yi ve artıklarını listeleyen Uygulama Kaldırıcı inceleme sayfası" />
</p>

### Zamanlanmış temizlik

- **Ayarlar → Temizlik** bölümünde **Otomatik temizle** seçeneğini açın ve haftalık, aylık, 3 ayda bir ya da kendi belirlediğiniz bir aralığı seçin.
- Zamanlanmış temizlikler yalnızca "Güvenle Temizlenebilir" öğeleri alır ve bunları Çöp Sepeti'ne taşır. İlk seferde Purge taşıyacağı her şeyi listeler ve sizi bekler.
- Purge bir temizliğin zamanı geldiğinde size hatırlatır ve temizliği Purge'ü bir sonraki açışınızda çalıştırır. Asla arka planda temizlik yapmaz.
- **Ayarlar → Güncellemeler ve Geçmiş** bölümündeki **Temizlik geçmişi**, her temizliği, neleri taşıdığını ve ne kadar yer açtığını gösterir.

### Diğer yerlerde

- **Menü çubuğu**: ne kadar yer açabileceğinizi gösteren ve güvenli bir temizlik çalıştıran isteğe bağlı bir simge.
- **Kestirmeler ve Spotlight**: Gereksizleri Tara, Güvenli Gereksizleri Temizle ve Bir Uygulamayı Kaldır.
- **Diller**: İngilizce, Basitleştirilmiş Çince, Rusça, Türkçe, Arapça, Brezilya Portekizcesi ve Japonca. Purge sistem dilinizi izler.

Her özellik ve ayar [Purge in detail](docs/features.md) sayfasında (İngilizce) anlatılır.

## Güvenlik etiketleri

Purge'ün gösterdiği her öğenin bir etiketi ve sade bir açıklaması vardır.

| Etiket | Anlamı |
| --- | --- |
| **Güvenle Temizlenebilir** | Yalnızca uygulamasının kendiliğinden yeniden oluşturduğu veriler, örneğin bir önbellek veya derleme klasörü. |
| **Önce Kontrol Et** | Büyük olasılıkla kaldırılabilir, ancak size bir şeye mal olabilir: yavaş bir yeniden oluşturma, bir indirme ya da bir ayar. Önce açıklamayı okuyun. |

Güvenli Öğeleri Temizle ve zamanlanmış temizlikler yalnızca "Güvenle Temizlenebilir" öğeleri alır. Purge'ün tanımadığı klasörler hiç gösterilmez.

## Çöp Sepeti'ne ne gider

Dosya ve klasörler Çöp Sepeti'ne gider ve Purge Çöp Sepeti'ni asla boşaltmaz. Birkaç şey Çöp Sepeti'ne gidemez, bu yüzden Purge bunları kalıcı olarak siler. Bunu, onları seçtiğiniz her yerde belirtir ve onları asla "Güvenle Temizlenebilir" olarak işaretlemez:

- Xcode'un `simctl` aracıyla iOS simülatörleri ve simülatör çalışma zamanları
- Bir projenin ihtiyacı olduğunda Xcode'un yeniden indirdiği Xcode Metal Araç Zinciri
- Time Machine yerel anlık görüntüleri. Purge en yenisini, bir yedeklemeden saklananların hepsini ve kullanımda olan ya da macOS'un koruduğu görüntüleri saklar
- macOS 27'de Purge'ün yeniden indirebildiği Apple Intelligence modelleri
- Paket yöneticisiyle kaldırmayı seçtiğinizde komut satırı araçları ve Homebrew uygulamaları

Ayarlar'da **Temizlenen öğeleri kalıcı olarak silmeyi öner** seçeneğini açarsanız, sizin başlattığınız bir temizlikten sonra bitiş ekranı Bitti düğmesinin altında **Şimdi Sil…** düğmesini sunar. Siz açana kadar kapalıdır. Onayladığınızda yalnızca o temizliğin Çöp Sepeti'ne taşıdıklarını siler, oradaki diğer her şeye dokunmaz. Bir klasör, o anda içinde ne varsa onunla birlikte silinir. Tam Disk Erişimi gerekir.

Docker Desktop'ın klasörü Çöp Sepeti'ne gider. Purge `docker system prune` çalıştırmaz.

## Güvenlik

Purge dosya siler, bu yüzden güvenlik her şeyden önce gelir.

- **Varsayılan olarak Çöp Sepeti**: Yukarıdaki kısa liste dışında Purge'ün kaldırdığı her şey Çöp Sepeti'ne gider.
- **Yalnızca izin listesi**: Purge yalnızca güvenlik izin listesindeki konumları temizler ve tanımadığı hiçbir şeye dokunmaz. [Güvenlik sayfası](https://purgemac.com/safety/) bu konumların hepsini listeler.
- **Silme anında yeniden denetim**: Herhangi bir şey taşınmadan hemen önce Purge her yolu güvenlik kurallarına göre yeniden denetler ve proje klasörlerinde git ve kilit dosyası denetimleri çalıştırır.
- **Root yardımcısı varsayılan olarak kapalı**: Bir yöneticinin yüklediği uygulamalar için root olarak çalışan küçük yardımcı, siz açana kadar kapalı kalır. Kaynak kodu `PurgeHelper/` klasöründedir.
- **Açık kaynak ve imzalı**: Tüm silme mantığı bu depodadır. Uygulama Apple tarafından onaylanmıştır ve Purge, geliştiricinin anahtarıyla imzalanmamış hiçbir güncellemeyi kabul etmez.

Purge'ün silmemesi gereken bir yolu silebileceğini mi fark ettiniz? [SECURITY.md](SECURITY.md) üzerinden gizlice bildirin.

## Gizlilik

- Purge tamamen Mac'inizde çalışır. Taradığınız veya temizlediğiniz hiçbir şey karşıya yüklenmez.
- Purge yapay zekâ kullanmaz.
- Purge yalnızca güncellemeler için internete bağlanır. Günde bir kez denetim yapar ve bir güncellemeyi siz yüklediğinizde ya da otomatik yüklemeyi açtıysanız arka planda indirir. Denetim Purge sürümünü gönderir, sizin veya Mac'iniz hakkında hiçbir şey göndermez. Denetimi **Ayarlar → Güncellemeler ve Geçmiş** bölümünden kapatabilirsiniz.

[Gizlilik hakkında daha fazlası](docs/features.md#privacy) (İngilizce).

## Klavye kısayolları

| Kısayol | Eylem |
| --- | --- |
| ⌘R | Geçerli sekmeyi tara |
| ⇧⌘R | Her Şeyi Tara |
| ⌘1 ile ⌘5 arası | Genel Bakış, Önbellekler, Geliştirici, Büyük Dosyalar veya Kaldırıcı sekmesine git |
| ⌥⌘1 ile ⌥⌘3 arası | Tümünü, "Güvenle Temizlenebilir" öğeleri veya "Önce Kontrol Et" öğelerini göster |
| ⌘F | Büyük Dosyalar ve Kaldırıcı sekmelerinde ara |
| ⌘, | Ayarlar'ı aç |

## SSS

**Bir temizliği geri alabilir miyim?**
Çöp Sepeti'ne giden her şey için evet. Çöp Sepeti'ni boşaltana kadar Finder'daki Geri Koy komutunu kullanabilirsiniz. **Ayarlar → Güncellemeler ve Geçmiş → Temizlik geçmişi** neyin nereye gittiğini gösterir. Kalıcı olarak silinen öğeler geri konamaz, ancak bazılarını Xcode ve Purge yeniden indirebilir.

**Temizlik uygulamalarımı bozar mı?**
"Güvenle Temizlenebilir" öğeler, bir uygulamanın kendiliğinden yeniden oluşturduğu verilerdir. Bir uygulama, temizlikten sonraki ilk açılışında önbelleğini yeniden oluştururken biraz daha yavaş olabilir. "Önce Kontrol Et" öğeleri neyi kaybedebileceğinizi belirtir.

**Purge neden bulduğu her şeyi temizlemiyor?**
Purge yalnızca güvenli olduğunu bildiği şeyleri temizler. Tanımadığı bir klasörde ayarlar, anahtarlar ya da kendi çalışmalarınız olabilir, bu yüzden Purge ona dokunmaz.

**Purge'ün Tam Disk Erişimi'ne ihtiyacı var mı?**
Hayır. Bu izin olmadan Uygulama Önbellekleri ve Geliştirici Araçları'nı kullanırsınız. İzinle Büyük Dosyalar, Uygulama Kaldırıcı ve artıklar da gelir.

**Purge'ü nasıl güncellerim?**
Purge günde bir kez denetler ve bir şey yüklemeden önce sürüm notlarını gösterir. **Ayarlar → Güncellemeler ve Geçmiş** bölümünden güncellemelerin kendiliğinden yüklenmesine izin verebilir ya da denetimleri kapatabilirsiniz. Homebrew ile `brew upgrade --cask purge` çalıştırın. Her iki durumda da ayarlarınız, zamanlamanız ve geçmişiniz korunur. [Güncelleme hakkında daha fazlası](docs/features.md#updating) (İngilizce).

**Purge'ü nasıl kaldırırım?**
Purge menüsünden **Purge'ü Kaldır…** seçeneğini seçin. Purge arka planda çalıştırdığı her şeyi kapatır, ardından kendini Çöp Sepeti'ne taşır. Ayarlarınız ve geçmişiniz, onları da Çöp Sepeti'ne atmak için kutuyu işaretlemediğiniz sürece kalır. [Kaldırma hakkında daha fazlası](docs/features.md#uninstalling) (İngilizce).

## Gereksinimler

- Apple silikon ya da Intel işlemcili bir Mac'te macOS 13 veya üstü
- Büyük Dosyalar, Uygulama Kaldırıcı ve artıklar için Tam Disk Erişimi (isteğe bağlı)
- iOS simülatörleri ve simülatör çalışma zamanları için Xcode (isteğe bağlı). Xcode'u sildiyseniz Purge, onun geride bıraktığı simülatörleri yine de bulur

## Kaynak koddan derleme

Xcode 26 veya üstü gerekir. Xcode 26 da macOS 15.6 veya üstünü ister. Derlediğiniz uygulama macOS 13 veya üstünde çalışır.

```bash
git clone https://github.com/jithin-sabu/purge-app.git
cd purge-app
open purge.xcodeproj
```

**purge** şemasını seçip **⌘R** tuşlarına basın. **Signing & Capabilities** bölümünde kendi ekibinizi veya **Sign to Run Locally** seçeneğini belirleyin. Komut satırından derleme ve testler [CONTRIBUTING.md](CONTRIBUTING.md#building-and-testing) dosyasında (İngilizce) anlatılır.

## Katkıda Bulunma

Hata raporları, güvenlik bulguları ve pull request'ler memnuniyetle karşılanır. [CONTRIBUTING.md](CONTRIBUTING.md) ile başlayın. Purge'ün neleri silebileceğini değiştiren katkılar ek incelemeden geçer. Bu bilinçli bir tercihtir.

## Lisans

MIT. Bkz. [LICENSE](LICENSE).

## Destek

Purge ücretsizdir. Size yer kazandırdıysa, uygulamadaki **Hakkında** ekranından veya [Buy Me a Coffee](https://buymeacoffee.com/jithinsabu) üzerinden destek olabilirsiniz.

<div align="center">

<a href="https://buymeacoffee.com/jithinsabu"><img src="https://img.shields.io/badge/support-Buy_me_a_coffee-FFDD00?style=flat&logo=buymeacoffee&logoColor=white" alt="Buy me a coffee" /></a>

</div>

---

<div align="center">

**Jithin Sabu**

<a href="https://jithinsabu.com"><img src="https://img.shields.io/badge/jithinsabu.com-black?style=flat&logo=safari&logoColor=white" alt="Web sitesi" /></a>
<a href="https://linkedin.com/in/jithinsabu"><img src="https://img.shields.io/badge/LinkedIn-0A66C2?style=flat&logo=linkedin&logoColor=white" alt="LinkedIn" /></a>
<a href="https://x.com/sabu_jithin"><img src="https://img.shields.io/badge/X-000000?style=flat&logo=x&logoColor=white" alt="X" /></a>
<a href="mailto:jithin@purgemac.com"><img src="https://img.shields.io/badge/Email-EA4335?style=flat&logo=gmail&logoColor=white" alt="E-posta" /></a>

</div>
