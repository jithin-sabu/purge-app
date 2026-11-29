[English](README.md) | [简体中文](README.zh-CN.md) | [Русский](README.ru.md) | [Українська](README.uk.md) | العربية | [Türkçe](README.tr.md)

<div align="center">

  <img src="Assets/purge-iOS-Default-1024x1024@1x.png" width="128" alt="أيقونة تطبيق Purge" />

  <h1>Purge</h1>

  <p dir="rtl"><b>حرّر مساحة Mac. بأمان.</b></p>

  <p dir="rtl">
    تطبيق Mac أصلي مجاني ومفتوح المصدر يزيل ملفات ذاكرة التخزين المؤقت والملفات غير الضرورية التي يكدّسها Mac من تلقاء نفسه.<br/>
    تُنقل الملفات إلى سلة المهملات افتراضيًا، لذا يمكنك استعادتها.
  </p>

<p>
  <a href="https://purgemac.com"><img src="https://img.shields.io/badge/website-purgemac.com-blueviolet?logo=data:image/svg%2bxml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgZmlsbD0ibm9uZSIgc3Ryb2tlPSJ3aGl0ZSIgc3Ryb2tlLXdpZHRoPSIyIiBzdHJva2UtbGluZWNhcD0icm91bmQiIHN0cm9rZS1saW5lam9pbj0icm91bmQiPjxjaXJjbGUgY3g9IjEyIiBjeT0iMTIiIHI9IjEwIi8+PHBhdGggZD0iTTIgMTJoMjAiLz48cGF0aCBkPSJNMTIgMmExNS4zIDE1LjMgMCAwIDEgNCAxMCAxNS4zIDE1LjMgMCAwIDEtNCAxMCAxNS4zIDE1LjMgMCAwIDEtNC0xMCAxNS4zIDE1LjMgMCAwIDEgNC0xMHoiLz48L3N2Zz4K" alt="الموقع" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/actions/workflows/build.yml"><img src="https://img.shields.io/github/actions/workflow/status/jithin-sabu/purge-app/build.yml?branch=main&label=build" alt="حالة البناء" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/blob/main/LICENSE"><img src="https://img.shields.io/github/license/jithin-sabu/purge-app?color=blue" alt="الترخيص: MIT" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/releases/latest"><img src="https://img.shields.io/github/v/release/jithin-sabu/purge-app?label=latest&color=red" alt="أحدث إصدار" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/releases"><img src="https://img.shields.io/github/downloads/jithin-sabu/purge-app/total?label=downloads&color=orange" alt="إجمالي التنزيلات" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/stargazers"><img src="https://img.shields.io/github/stars/jithin-sabu/purge-app?color=yellow" alt="النجوم على GitHub" /></a>
</p>

<p>
  <a href="https://trendshift.io/repositories/64435" target="_blank"><picture><source media="(prefers-color-scheme: dark)" srcset="https://trendshift.io/api/badge/repositories/64435?theme=dark"><img src="https://trendshift.io/api/badge/repositories/64435?theme=light" alt="jithin-sabu/purge-app | Trendshift" width="250" height="55"/></picture></a>
</p>

  <p dir="rtl">
    <a href="https://github.com/jithin-sabu/purge-app/releases/latest"><b>تنزيل</b></a>
    &nbsp;·&nbsp;
    <a href="#التثبيت">دليل التثبيت</a>
    &nbsp;·&nbsp;
    <a href="#البناء-من-المصدر">البناء من المصدر</a>
    &nbsp;·&nbsp;
    <a href="#الأمان">الأمان</a>
  </p>

  <img src="Assets/github-hero.png" width="720" alt="Purge يفحص Mac بحثًا عن ذاكرة تخزين مؤقت آمنة للتنظيف" />

</div>

<div dir="rtl">

---

يمتلئ Mac بملفات لم تطلبها قط: ذاكرة التطبيقات المؤقتة، والسجلات، والمثبّتات القديمة، ومجلدات البناء، وأجهزة المحاكاة، والتنزيلات المنسية، وبقايا تطبيقات حذفتها منذ زمن. يعثر عليها Purge ويخبرك بلغة بسيطة ما هو كل منها وهل إزالته آمنة. ثم يزيل الآمن منها بنقرة واحدة.

تذهب الملفات إلى سلة المهملات، ولا يُفرغها Purge أبدًا، فيمكنك إعادتها. بعض الأشياء تُحذف نهائيًا، وتجدها في قسم [ما يذهب إلى سلة المهملات](#ما-يذهب-إلى-سلة-المهملات).

## التثبيت

يتطلب Purge نظام macOS 13 أو أحدث.

**باستخدام Homebrew**

<div dir="ltr">

```bash
brew install --cask purge
```

</div>

**أو نزّله**

1. نزّل ملف `.dmg` من [أحدث إصدار](https://github.com/jithin-sabu/purge-app/releases/latest).
2. افتحه واسحب Purge إلى مجلد التطبيقات.
3. افتح Purge. التطبيق موثّق من Apple، لذا يُفتح دون خطوات إضافية.

<details>
<summary>تحقّق من الملف الذي نزّلته (اختياري)</summary>

يأتي مع كل إصدار منذ v1.4.0 ملف `.dmg.sha256`. نزّله في المجلد نفسه الذي فيه ملف `.dmg`، ثم شغّل الفحص داخل ذلك المجلد. يستخدم المثال مجلد التنزيلات:

<div dir="ltr">

```bash
cd ~/Downloads
shasum -a 256 -c Purgev*.dmg.sha256
```

</div>

إذا انتهت النتيجة بـ `OK` فالملف مطابق تمامًا للملف المنشور.

</details>

**الوصول الكامل إلى القرص اختياري.** من دونه يفحص Purge الذاكرة المؤقتة وأدوات المطوّرين. ومعه يعثر Purge أيضًا على الذاكرة المؤقتة لتطبيقات App Store، والملفات الكبيرة، والتطبيقات المثبّتة، والملفات المتبقية من التطبيقات المحذوفة. يسألك Purge عنه في نهاية التشغيل الأول. ولتمنحه إياه لاحقًا، انقر **البحث بعمق أكبر** ثم **السماح لـPurge بالوصول**، وشغّل مفتاح Purge في إعدادات النظام. يمكنك إيقافه مجددًا في أي وقت.

## الميزات

### نظرة عامة

- شريط واحد للقرص كله. المساحة المستخدمة والمتاحة والإجمالية تأتي مباشرة من وحدة التخزين، لذا تطابق ما في إعدادات النظام.
- صف لكل فئة مع حجمها ونسبتها من القرص: الذاكرة المؤقتة، وأدوات المطوّرين، والملفات الكبيرة، والتطبيقات المثبّتة، والملفات المتبقية من التطبيقات المحذوفة. انقر صفًا لتفتح علامة التبويب الخاصة به.
- يفتح **كل ما عدا ذلك** خريطة للقراءة فقط لبقية القرص: ملفاتك الشخصية، والمساحة التي تحرّرها من تطبيق آخر (الصور، والبريد، وسلة المهملات)، وما يديره macOS.
- ينقل **تنظيف العناصر الآمنة** كل عنصر «آمن للتنظيف» إلى سلة المهملات بعد تأكيد واحد.
- يعرض **مخفي في بيانات النظام** اللقطات المحلية لـ Time Machine، وعلى macOS 27 نماذج Apple Intelligence التي لا يمنحك macOS أي مفتاح لإزالتها.

### الذاكرة المؤقتة

- مجلدات الذاكرة المؤقتة لكل تطبيق في `~/Library/Caches` وفي حاويات التطبيقات المعزولة، ولكل منها اسم التطبيق وأيقونته وشرح قصير.
- ملفات النظام غير الضرورية: سجلات التطبيقات، وتقارير الأعطال، ومثبّتات macOS القديمة، وبقايا ملفات تحديث macOS.
- ذاكرة مؤقتة كبيرة للوسائط من تطبيقات مثل Premiere Pro وAfter Effects.
- عندما يحتفظ تطبيق واحد بذاكرة مؤقتة في عدة أماكن، تظهر كلها في صف واحد.

### أدوات المطوّرين

- الذاكرة المؤقتة لـ Xcode (Derived Data وArchives وDevice Support) وHomebrew وnpm وpnpm وYarn وCocoaPods وGradle وFlutter وDocker Desktop وVS Code وCursor وJetBrains وCargo وTerraform وغيرها.
- مجلدات بناء Xcode التي وضعها `xcodebuild -derivedDataPath` خارج Derived Data. كل مجلد منها بتصنيف «افحص أولًا» ويذكر اسم المشروع الذي بُني منه.
- أجهزة محاكاة iOS، وبيئات تشغيل المحاكاة، وحزمة Metal Toolchain الاختيارية في Xcode.
- مجلدات البناء في المشاريع التي لم تعد تعمل عليها: `node_modules`، والبيئات الافتراضية لـ Python، و`target` في Rust، ومخرجات بناء Flutter، و`Pods` وغيرها، مجمّعة حسب المشروع. تختار أنت العمر الذي يجب أن يبلغه المشروع، من شهر واحد إلى سنتين. يُحسب العمر من آخر تغيير في أي مكان في المشروع، بما في ذلك نشاط git، ولا يظهر أبدًا مشروع تعمل فيه طرفية أو خادم تطوير.
- مجلدات Git worktree التي تركتها أدوات البرمجة بالذكاء الاصطناعي، متى لم يعد مستودعها يدرجها.

<p align="center">
  <img src="Assets/readme/dev-tools.png" width="600" alt="أدوات المطوّرين تعرض الذاكرة المؤقتة مع تصنيفَي «آمن للتنظيف» و«افحص أولًا»" />
</p>

### الملفات الكبيرة

- الملفات الكبيرة في Documents وDesktop وDownloads وMovies وMusic وPictures، وفي أي مجلدات أو أقراص تضيفها.
- صفِّ النتائج حسب الحجم وحسب آخر مرة استخدمت فيها الملف، أو حسب النوع: مقاطع الفيديو، والصور، والأرشيفات، والمستندات، والأجهزة الافتراضية، وغيرها.
- الأجهزة الافتراضية من Parallels وUTM وVMware Fusion وVirtualBox وTart، صف واحد لكل جهاز. لا يظهر في القائمة جهاز قيد الاستخدام.
- يعثر قسم **النسخ المكررة** على النسخ المتطابقة بايتًا ببايت ويقترح أيها تُبقي.
- يسرد قسم **نماذج الذكاء الاصطناعي** النماذج المحلية، صفًا لكل نموذج، من Ollama وLM Studio وذاكرة Hugging Face المؤقتة وWhisper وGPT4All وJan وDraw Things وغيرها. في Ollama، لا يحسب الحجم إلا ما سيحرّره حذف النموذج.
- يحرّر خيار **الإبقاء في iCloud فقط** المساحة التي يشغلها ملف iCloud على هذا الـ Mac ويُبقيه في iCloud، تمامًا مثل أمر «إزالة التنزيل» في Finder.
- Quick Look و«إظهار في Finder» من كل صف.
- تبقى مكتبات الصور والموسيقى وغيرها من التطبيقات كما هي.

<p align="center">
  <img src="Assets/readme/large-files.png" width="600" alt="الملفات الكبيرة تعرض نماذج ذكاء اصطناعي وتنزيلات كبيرة ونسخة مكررة" />
</p>

### إزالة التطبيقات

- تزيل التطبيق مع ذاكرته المؤقتة وتفضيلاته وحاوياته وحالته المحفوظة وسجلاته ومساعدات تسجيل الدخول الخاصة به. إن سحبت تطبيقًا إلى سلة المهملات بنفسك يبقى كل ذلك خلفه.
- تعرض نافذة مراجعة كل عنصر مع مساره وحجمه قبل نقل أي شيء. المطابقة صارمة، وأي شيء لا يزال يستخدمه تطبيق مثبّت آخر يُستبعد ويُعلَّم.
- يطلب Purge من التطبيق قيد التشغيل أن ينتهي، ولا يفرض إنهاءه أبدًا. إن لم ينتهِ التطبيق يبقى مثبّتًا.
- يعثر قسم **الملفات المتبقية** على ملفات من تطبيقات حذفتها من قبل. ويزيل قسم **أدوات سطر الأوامر** الأدوات المثبّتة بسكربت، أو عبر Homebrew أو npm أو pipx أو uv أو Cargo.
- اختياريًا: راجع الملفات المتبقية من تطبيق فور حذفه، أو انقر بزر الماوس الأيمن على تطبيق في Finder واختر **إلغاء التثبيت باستخدام Purge**.

<p align="center">
  <img src="Assets/readme/uninstaller.png" width="600" alt="نافذة المراجعة في إزالة التطبيقات تعرض VLC وملفاته المتبقية" />
</p>

### التنظيف المجدول

- شغّل **التنظيف تلقائيًا** في **الإعدادات ← التنظيف** واختر أسبوعيًا أو شهريًا أو كل 3 أشهر أو فترة تحددها بنفسك.
- لا يأخذ التنظيف المجدول إلا العناصر «آمن للتنظيف»، وينقلها إلى سلة المهملات. في المرة الأولى، يعرض Purge كل ما سينقله وينتظرك.
- يذكّرك Purge عندما يحين موعد التنظيف ويُجريه في المرة التالية التي تفتح فيها Purge. لا ينظّف في الخلفية أبدًا.
- يعرض **سجل التنظيف** في **الإعدادات ← التحديثات والسجل** كل عملية تنظيف، وما نقلته، وكم حرّرت من مساحة.

### في أماكن أخرى

- **شريط القائمة**: أيقونة اختيارية تعرض مقدار المساحة التي يمكنك تحريرها وتُجري تنظيفًا آمنًا.
- **الاختصارات وSpotlight**: «البحث عن الملفات غير الضرورية» و«تنظيف المخلفات الآمنة» و«إلغاء تثبيت تطبيق».
- **اللغات**: الإنجليزية والصينية المبسّطة والروسية والتركية والعربية. يتبع Purge لغة نظامك.

كل ميزة وإعداد موصوف في صفحة [Purge in detail](docs/features.md) (بالإنجليزية).

## تصنيفات الأمان

لكل عنصر يعرضه Purge تصنيف وشرح بلغة بسيطة.

| التصنيف | المعنى |
| --- | --- |
| **آمن للتنظيف** | لا يحتوي إلا على بيانات يعيد تطبيقها بناءها بنفسه، مثل الذاكرة المؤقتة أو مجلد البناء. |
| **افحص أولًا** | إزالته على الأرجح لا مشكلة فيها، لكنها قد تكلّفك شيئًا: إعادة بناء بطيئة، أو تنزيلًا، أو إعدادًا. اقرأ الشرح أولًا. |

لا يأخذ «تنظيف العناصر الآمنة» والتنظيف المجدول إلا العناصر «آمن للتنظيف». المجلدات التي لا يتعرّف عليها Purge لا تظهر أصلًا.

## ما يذهب إلى سلة المهملات

تذهب الملفات والمجلدات إلى سلة المهملات، ولا يُفرغها Purge أبدًا. بعض الأشياء لا يمكن أن تذهب إلى سلة المهملات، فيحذفها Purge نهائيًا. ويوضّح ذلك حيثما تختارها، ولا يصنّفها أبدًا «آمن للتنظيف»:

- أجهزة محاكاة iOS وبيئات تشغيل المحاكاة، عبر أداة `simctl` في Xcode
- حزمة Metal Toolchain في Xcode، التي ينزّلها Xcode مجددًا عندما يحتاج إليها مشروع
- اللقطات المحلية لـ Time Machine. يحتفظ Purge بأحدثها وباللقطة الخاصة بآخر نسخة احتياطية
- نماذج Apple Intelligence على macOS 27، والتي يستطيع Purge تنزيلها مجددًا
- أدوات سطر الأوامر وتطبيقات Homebrew، عندما تختار إزالتها بمدير الحزم الخاص بها

يذهب مجلد Docker Desktop إلى سلة المهملات. لا يشغّل Purge الأمر `docker system prune`.

## الأمان

يحذف Purge الملفات، لذا يأتي الأمان أولًا.

- **سلة المهملات افتراضيًا**: باستثناء القائمة القصيرة أعلاه، يذهب كل ما يزيله Purge إلى سلة المهملات.
- **قائمة سماح فقط**: لا ينظّف Purge إلا المواقع الموجودة في قائمة السماح الآمنة، ولا يمسّ ما لا يعرفه. تسرد [صفحة الأمان](https://purgemac.com/safety/) كل هذه المواقع.
- **فحص ثانٍ وقت الحذف**: قبل نقل أي شيء مباشرة، يفحص Purge كل مسار مجددًا وفق قواعد الأمان، ويُجري فحوص git وملفات القفل على مجلدات المشاريع.
- **المساعد بصلاحيات الجذر متوقف افتراضيًا**: مساعد صغير يعمل بصلاحيات الجذر، للتطبيقات التي ثبّتها مسؤول، يبقى متوقفًا حتى تشغّله بنفسك. شيفرته المصدرية في `PurgeHelper/`.
- **مفتوح المصدر وموقّع**: منطق الحذف كله في هذا المستودع. التطبيق موثّق من Apple، ويرفض Purge أي تحديث غير موقّع بمفتاح المطوّر.

هل وجدت مسارًا قد يحذفه Purge وما كان ينبغي له؟ أبلغ عنه بشكل خاص عبر [SECURITY.md](SECURITY.md).

## الخصوصية

- يعمل Purge على Mac بالكامل. لا يُرفع أي شيء تفحصه أو تنظّفه.
- لا يستخدم Purge الذكاء الاصطناعي.
- لا يتصل Purge بالشبكة إلا من أجل التحديثات: يتحقق منها مرة يوميًا، وينزّل التحديث عندما تثبّته، أو في الخلفية إذا فعّلت التثبيت التلقائي للتحديثات. يرسل التحقق إصدار Purge ولا شيء عنك أو عن Mac، ويمكنك إيقافه من **الإعدادات ← التحديثات والسجل**.

[المزيد عن الخصوصية](docs/features.md#privacy) (بالإنجليزية).

## اختصارات لوحة المفاتيح

| الاختصار | الإجراء |
| --- | --- |
| <span dir="ltr">⌘R</span> | فحص علامة التبويب الحالية |
| <span dir="ltr">⇧⌘R</span> | فحص كل شيء |
| <span dir="ltr">⌘1</span> إلى <span dir="ltr">⌘5</span> | الانتقال إلى نظرة عامة أو الذاكرة المؤقتة أو أدوات المطوّرين أو الملفات الكبيرة أو إزالة التطبيقات |
| <span dir="ltr">⌥⌘1</span> إلى <span dir="ltr">⌥⌘3</span> | إظهار «الكل» أو «آمن للتنظيف» أو «افحص أولًا» |
| <span dir="ltr">⌘F</span> | البحث في الملفات الكبيرة وإزالة التطبيقات |
| <span dir="ltr">⌘,</span> | فتح الإعدادات |

## الأسئلة الشائعة

**هل يمكنني التراجع عن التنظيف؟**
نعم، لكل ما ذهب إلى سلة المهملات. استخدم «إرجاع» في Finder ما دمت لم تُفرغ سلة المهملات. يعرض **الإعدادات ← التحديثات والسجل ← سجل التنظيف** ما نُقل وإلى أين. ما حُذف نهائيًا لا يمكن استعادته، لكن Xcode وPurge يستطيعان تنزيل بعضه مجددًا.

**هل سيعطّل التنظيف تطبيقاتي؟**
عناصر «آمن للتنظيف» بيانات يعيد التطبيق بناءها بنفسه. قد يكون التطبيق أبطأ قليلًا في أول تشغيل بعد ذلك بينما يعيد بناء ذاكرته المؤقتة. وتوضّح عناصر «افحص أولًا» ما قد تخسره.

**لماذا لا ينظّف Purge كل ما يعثر عليه؟**
لا ينظّف Purge إلا ما يعرف أنه آمن. قد يحتوي مجلد لا يتعرّف عليه على إعدادات أو مفاتيح أو عملك الشخصي، لذا يتركه Purge كما هو.

**هل يحتاج Purge إلى الوصول الكامل إلى القرص؟**
لا. من دونه تحصل على الذاكرة المؤقتة وأدوات المطوّرين. ومعه تحصل أيضًا على الملفات الكبيرة وإزالة التطبيقات والملفات المتبقية.

**كيف أحدّث Purge؟**
يتحقق Purge من التحديثات مرة يوميًا ويعرض ملاحظات الإصدار قبل أن يثبّت أي شيء. يمكنك من **الإعدادات ← التحديثات والسجل** أن تسمح له بتثبيت التحديثات تلقائيًا أو أن توقف التحقق. وإن كنت تستخدم Homebrew فشغّل `brew upgrade --cask purge`. تبقى إعداداتك وجدولك وسجلك في الحالتين. [المزيد عن التحديث](docs/features.md#updating) (بالإنجليزية).

**كيف ألغي تثبيت Purge؟**
اختر **إلغاء تثبيت Purge…** من قائمة Purge. يوقف Purge كل ما يشغّله في الخلفية، ثم ينقل نفسه إلى سلة المهملات. تبقى إعداداتك وسجلك ما لم تحدّد المربع لنقلها إلى سلة المهملات أيضًا. [المزيد عن إلغاء التثبيت](docs/features.md#uninstalling) (بالإنجليزية).

## المتطلبات

- macOS 13 أو أحدث، على Apple silicon أو Intel
- الوصول الكامل إلى القرص، وهو اختياري، للملفات الكبيرة وإزالة التطبيقات والملفات المتبقية
- Xcode، وهو اختياري، لأجهزة محاكاة iOS وبيئات تشغيل المحاكاة. إن حذفت Xcode، يظل Purge يعثر على أجهزة المحاكاة التي تركها خلفه

## البناء من المصدر

تحتاج إلى Xcode 26 أو أحدث، وهو يتطلب macOS 15.6 أو أحدث. يعمل التطبيق الذي تبنيه على macOS 13 أو أحدث.

<div dir="ltr">

```bash
git clone https://github.com/jithin-sabu/purge-app.git
cd purge-app
open purge.xcodeproj
```

</div>

اختر المخطط **purge** واضغط **<span dir="ltr">⌘R</span>**. في **Signing & Capabilities** اختر فريقك أو **Sign to Run Locally**. البناء والاختبارات من سطر الأوامر موصوفة في [CONTRIBUTING.md](CONTRIBUTING.md#building-and-testing) (بالإنجليزية).

## المساهمة

نرحّب ببلاغات الأخطاء وملاحظات الأمان وطلبات السحب. ابدأ بقراءة [CONTRIBUTING.md](CONTRIBUTING.md). التغييرات التي تمسّ ما يستطيع Purge حذفه تخضع لمراجعة أدق، وهذا مقصود.

## الترخيص

MIT. راجع [LICENSE](LICENSE).

## الدعم

Purge مجاني. إن وفّر لك بعض المساحة، يمكنك دعمه من شاشة **حول** داخل التطبيق أو عبر [Buy Me a Coffee](https://buymeacoffee.com/jithinsabu).

<div align="center">

<a href="https://buymeacoffee.com/jithinsabu"><img src="https://img.shields.io/badge/support-Buy_me_a_coffee-FFDD00?style=flat&logo=buymeacoffee&logoColor=white" alt="Buy me a coffee" /></a>

</div>

</div>

---

<div align="center">

**Jithin Sabu**

<a href="https://jithinsabu.com"><img src="https://img.shields.io/badge/jithinsabu.com-black?style=flat&logo=safari&logoColor=white" alt="Website" /></a>
<a href="https://linkedin.com/in/jithinsabu"><img src="https://img.shields.io/badge/LinkedIn-0A66C2?style=flat&logo=linkedin&logoColor=white" alt="LinkedIn" /></a>
<a href="https://x.com/sabu_jithin"><img src="https://img.shields.io/badge/X-000000?style=flat&logo=x&logoColor=white" alt="X" /></a>
<a href="mailto:jithin@purgemac.com"><img src="https://img.shields.io/badge/Email-EA4335?style=flat&logo=gmail&logoColor=white" alt="Email" /></a>

</div>
