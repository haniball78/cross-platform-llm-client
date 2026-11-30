# PrivateLM — تحليل معماري للضيف ولماذا فشلت الحزم (2026-11-30)

طلب Bibars: تحليل منطق التطبيق، إعادة تفكير مترابطة، ومقارنة بالمنصات المشابهة — قبل أي كود جديد.

## 1. الدليل الحاسم من الجوال (جديد، اليوم)

السجل الحالي (`app_flutter/app-log.txt`) يقول:

```
[15:55:48] unpack failed: exit=127
copy-failed /var/cache/apt/archives/libexpat1_2.4.7-1_arm64.deb
copy-failed /var/cache/apt/archives/libreadline8_8.1.2-1_arm64.deb
python3: error while loading shared libraries: libexpat.so.1
PTY start: ... execve("/usr/bin/bash"): No such file or directory
```

أي أن الكود الجديد (`fbf646d`) شحن فعلاً وعمل، لكنه فشل في نسخ الحزم التي تضع ملفات تحت `./lib/...`، لأن `/lib` في rootfs هو رابط رمزي إلى `usr/lib`. `cp -a` لا يدمج مجلد `lib` حقيقياً داخل رابط رمزي، فتفشل النسخة ويبقى `libexpat.so.1` غائباً.

**لكن السبب الأعمق كان مفهوماً خطأً منذ البداية.** كنا نظن أن `link(2)` ممنوع على Android FUSE، لذلك تجاوزنا `dpkg` واستخرجنا الـ `.deb` يدوياً (`16b70e9`). أي:

اختبار مباشر على الجوال، بنفس `libproot.so` المثبّت (Termux fork v5.1.107.102):

| الأمر داخل الضيف | بدون `-l` | مع `--link2symlink` (`-l`) |
|---|---|---|
| `ln /tmp/lnk-a /tmp/lnk-b` | `Permission denied` | نجح، نفس inode 1032452، link count = 2 |

ثم اختبار حقيقي:

```
proot -l ... /bin/sh -c 'dpkg -i /var/cache/apt/archives/libexpat1_2.4.7-1_arm64.deb; ldconfig; python3 --version; git --version; node --version; bash --version'
→ Unpacking libexpat1:arm64 (2.4.7-1) ... Setting up ...
  Python 3.10.4
  git version 2.34.1
  v12.22.9
  GNU bash, version 5.1.16(1)-release
```

**الخلاصة: `dpkg` يعمل تماماً إذا أضفنا `-l`.** المشكلة لم تكن في dpkg، بل في غياب خيار proot الذي صُمّم خصيصاً لـ Android. كنا نحارب المنصة بدل أن نستخدم ميزتها.

## 2. أين الخطأ المنطقي في التطبيق

1. `GuestSession.guestArgv()` لا يمرّر `--link2symlink`. كل المحاولات اللاحقة (download-only + dpkg-deb + cp) كانت حلّاً بديلاً لمشكلة يمكن حلها بسطر واحد في argv.
2. `GuestSetup.installPackages()` يستخرج يدوياً وينسخ إلى `/`، فيصطدم ببنية `/lib -> usr/lib` ويترك rootfs ناقصاً نصف تثبيت.
3. `GuestPty.start()` يستدعي `ensureGuestDns()` فقط؛ `ensureGuestLoader()` موجود لكنه يُستدعى في جلسة الأنبوب (agent) فقط. أي تلف في رابط المحمّل لا يُصلح في الترمينال — وهذا هو سبب `execve(...): No such file or directory` الذي يراه Bibars (المحمّل/المكتبة غائبة، لا `bash` نفسه).
4. علامة `ready_no_packages` تُكتب بعد تثبيت جزئي ولا تتراجع؛ فالجوال يبدأ جلسة على rootfs مكسور بدل إعادة التثبيت.
5. وثيقة `REWORK-SYNTHESIS-NOTES.md` صنّفت `-l` تحت «المرحلة 2 — تحسين»، بينما هي في الخطأ الجذري. هذا هو الانحراف المنطقي الذي تسبب في سلسلة الترقيع.

## 3. تقييم المسارات الممكنة

| المسار | التقييم |
|---|---|
| **أ. إرجاع `apt-get install` مع `-l` في argv** | **الأفضل الآن.** تغيير صغير، مدعوم بدليل مباشر على الجهاز نفسها، لا بنية تحتية جديدة، ولا تنزيل إضافي. يلغي كل كود الاستخراج اليدوي. |
| ب. rootfs جاهز مسبقاً خارج الجهاز (نموذج proot-distro / UserLAnd / Andronix) | الأقوى على المدى الطويل: الـ CI يبني صورة arm64 فيها python/git/node مثبّتة، والتطبيق ينزّل أرشيفاً واحداً بـ SHA. صفر apt/دبك على الجوال. التكلفة: 100–200 MB تنزيل + مكان استضافة (GitHub Release أو HF) يحتاج موافقة منفصلة. |
| ج. targetSdk 28 (نموذج Keva / dsh-go) | يتجاوز W^X/seccomp لكنه تغيير كبير في التطبيق؛ لا داعي له الآن لأن بروت Termux يعمل داخل التطبيق (bash بدأ فعلاً). |
| د. إصلاح `cp` الحالي بمسارات `lib→usr/lib` | ترقيع لآخر عَرَض فقط؛ كل حزمة جديدة قد تكسر شيئاً آخر. مرفوض. |

## 4. ما سأغيّره في المسار (أ) بعد موافقتك

1. `GuestSession.guestArgv()`: إضافة `-l` (أو `--link2symlink`) بجانب `-0`.
2. `GuestSetup.installPackages()`: حذف مسار `download-only + dpkg-deb + cp` والعودة إلى `DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3 git nodejs openssh-client bash curl` تحت `-l`، مع إبقاء الـ pin على jammy إذا لزم.
3. `GuestPty.start()`: استدعاء `GuestSession.ensureGuestLoader(context)` قبل الإقلاع، مثل جلسة الـ agent.
4. retry نظيف: عند فشل الحزم يمسح علامة `ready_no_packages` ويعيد apt من نقطة نظيفة بدل البدء من rootfs ناقص.
5. بوابة التحقق: `flutter analyze` + بناء CI + رفع APK + أنت تثبّت وتجرب (لا أدّعي نجاحاً قبل الدليل على S24 Ultra).

## 5. ملاحظة صادقة

أثناء التشخيص ثبّتُّ `libexpat1` داخل rootfs الموجود على الجوال (اختبار dpkg)، فالترمينال الحالي قد يعمل الآن عندك — لكن هذا أثر تشخيص محلي، **وليس إصلاحاً مشحوناً**. الإصلاح الحقيقي هو التغييرات أعلاه بعد موافقتك.

## المصادر

- سجل التطبيق على الجوال + فحص rootfs عبر `run-as` (اليوم).
- اختبار `ln` و `dpkg -i` داخل نفس `libproot.so` المثبّت (اليوم).
- `REWORK-SYNTHESIS-NOTES.md` / `REWORK-PLAN.md` (تحليل 2026-11-29): argv الخاص بـ proot-distro، وفجوة `-l`.
- `.github/workflows/build-apk.yml`: بروت Termux v5.1.107.102 يُبنى من المصدر كل تشغيل.

## 6. فحص التطبيق نفسه (2026-11-30، بعد APK `5907a96`)

### كيف يشغّل الضيف فعلياً
1. عملية Flutter واحدة (targetSdk 36) تملك كل شيء: الإعداد، جلسة الوكيل، والترمينال.
2. `GuestSetup`: تنزيل ubuntu-base (27MB) + قارئ tar مكتوب يدوياً + `apt` عبر `GuestSession.execute`.
3. `GuestSession`: bash دائم على **أنابيب**، يُولَّد بـ JNI مخصص (`GuestSpawn.spawnPipes` / posix_spawn) وبروتوكول sentinel؛ يستخدمه الوكيل **و** الإعداد.
4. `GuestPty`: bash **ثانٍ** على PTY، يُولَّد بـ JNI **آخر** (`GuestPty.createSubprocess`: ptmx + setsid + posix_spawn)، يبث البايتات إلى xterm2 عبر EventChannel.
5. كلاهما يستدعي `GuestSession.guestArgv()` (الآن مع `-l`) و`guestEnv()`.
6. إصلاحات المحمّل/DNS تتم من المضيف، وقراءة/كتابة ملفات الضيف تتم من المضيف أيضاً (`resolveGuestPath`).

### لماذا يبقى هشّاً
- **مسارا إقلاع منفصلان**: أي إصلاح يجب تطبيقه مرتين؛ سبق أن فات `ensureGuestLoader()` مسار الـ PTY، فظهر `execve(...): No such file or directory`.
- JNI مكتوب يدوياً يُستدعى من عملية Dart متعددة الخيوط: `posix_spawn` على bionic ما زال fork+exec، وليس حاجزاً لـ seccomp/atfork.
- مسار الـ PTY يفتح `/dev/ptmx` ويستخدم `setsid`؛ مسار الأنابيب لا يفعل — أي فرق في SELinux/seccomp يضرب أحدهما فقط.
- عمر الجلسة مرتبط بالنشاط؛ لا خدمة أمامية تملك الضيف.
- `apt` يعمل وقت التشغيل، بينما كل المشاريع الناجحة تُثبّت الحزم **خارج الجهاز** في rootfs جاهز.
- لا يوجد اختبار دخاني يُقلع الضيف داخل عملية التطبيق قبل الدفع.

### ما أثبته الجهاز بعد `5907a96`
- الحزم مثبّتة فعلاً (`guest-ready=ready`, `guest-packages-installed=installed`)، و`bash/python3/git/node` تعمل داخل proot `-l` من `run-as`.
- سجل التطبيق يُظهر `PTY start` مرتين دون `Terminal session exited` — أي أن جلسة الترمينال لم تُغلق؛ فالتشخيص لا يزال ناقصاً دون نص الشاشة الذي يراه Bibars.

### المقارنة الحاسمة
| مشروع | الإقلاع | rootfs | الحزم | العمر |
|---|---|---|---|---|
| proot-distro | سكربت واحد (`util.sh`) بـ `-l --sysvipc -L` وstubs | جاهز | مخبوزة مسبقاً | خدمة Termux |
| UserLAnd / Andronix | proot + خدمة أمامية (وSSH للوصول) | جاهز | مخبوزة مسبقاً | خدمة أمامية |
| Keva / dsh-go / DroidDeck | ProcessBuilder من خدمة أمامية + TerminalSession الأصلي | جاهز | مخبوزة مسبقاً | خدمة أمامية |

**التبسيط الجذري المقترح:** إلغاء مسار الـ PTY المخصص واستخدام مسار الأنابيب نفسه الذي أثبت عمله في الإعداد (`GuestSpawn`) لتشغيل الترمينال، مع تشغيل `script -q -c /bin/bash /dev/null` داخل الضيف للحصول على PTY حقيقي (echo + job control) يُبث عبر الـ EventChannel نفسه. نتيجة: مسار إقلاع واحد، إصلاح واحد، لا `ptmx`/`setsid` مخصص، ولا ازدواج جلسات. يليه — عند الحاجة — استبدال `apt` وقت التشغيل بـ rootfs جاهز من الـ CI.
