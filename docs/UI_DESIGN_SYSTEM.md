# نظام تصميم B-Link Nova (Android)

مرجع واحد لكل من يعدّل الواجهة عبر GitHub. الهدف: واجهة موحّدة، عربية من اليمين لليسار، واضحة، وسهلة القراءة.

## المبادئ

1. **شاشة رئيسية بمهمتين فقط:** إرسال واستقبال. كل شيء آخر في الإعدادات.
2. **لغة بسيطة:** لا أرقام ولا اختصارات تقنية في العناوين (استخدم «توفير» و«متوازنة» بدل `720p` و`128 kbps`). التفاصيل التقنية في سطر ثانوي صغير.
3. **عربية فقط في الرسائل الظاهرة:** يفحصها `ui_quality_test.py` (حالات فك الترميز والخدمة والأخطاء).
4. **RTL أولاً:** `android:supportsRtl="true"`، واستخدم `setPaddingRelative` و`marginStart/End` و`TEXT_ALIGNMENT_VIEW_START`.
5. **أيقونات متجهة (Vector) فقط** في `res/drawable/ic_*.xml` وتُلوَّن بالكود. ممنوع الإيموجي كأيقونات.
6. **لا يعتمد المعنى على اللون وحده:** كل حالة لها نص («جاهز»، «جارٍ الاتصال»، «البث يعمل»، «تنبيه»).

## الألوان والتباين

الحد الأدنى للنص الصغير 4.5:1 (WCAG AA). القيم الحالية محسوبة من الكود:

| الزوج | التباين |
|---|---|
| MUTED on background | 10.4:1 |
| MUTED on card | 8.9:1 |
| ACCENT on card | 7.2:1 |
| WARNING on card | 10.0:1 |
| white on card | 16.0:1 |
| white on SEND_COLOR (selected tab / step badge) | 4.9:1 |
| white on send gradient start | 6.9:1 |
| white on send gradient end | 4.9:1 |
| white on receive gradient start | 10.6:1 |
| white on receive gradient end | 7.5:1 |
| white on secondary button | 12.4:1 |
| white on blue button | 7.0:1 |
| white on darker blue button | 9.4:1 |
| white on stop button | 11.2:1 |
| white on summary chip | 13.9:1 |
| MUTED on summary chip | 7.8:1 |
| state IDLE on card | 6.2:1 |
| state CONNECTING on card | 10.0:1 |
| state LIVE on card | 9.1:1 |
| state ERROR on card | 6.3:1 |
| receiver: MUTED on card | 8.9:1 |
| receiver: ACCENT on card | 7.2:1 |
| receiver: white on SECONDARY button | 11.1:1 |
| receiver: white on ACCENT_BUTTON | 4.9:1 |

## المقاييس

| العنصر | القيمة |
|---|---|
| هامش الشاشة | 20dp (المستقبل 12dp) |
| نصف قطر البطاقة | 20dp مع حدّ 1dp بشفافية خفيفة |
| نصف قطر الأزرار | 14dp |
| أدنى ارتفاع للمس | 48dp |
| أدنى حجم نص | 12sp (الأساسي 14–16sp، العناوين 18–22sp) |
| الحركة | ظهور متتابع 300ms، ضغط 90ms، نبض 700ms |

## المكوّنات (في `MainActivity.kt` و`UiKit.kt`)

- `bigAction(icon, title, subtitle, from, to)`: بطاقة مهمة كبيرة بتدرّج.
- `card()` و`cardTitle()`: بطاقة وعنوانها.
- `actionButton(label, color)` و`Button.startIcon(res)`: زر مع أيقونة.
- `summaryChip(tab, icon)`: شريحة ملخص قابلة للضغط.
- `stepRow(n, text)`: خطوة مرقّمة.
- `UiState` + `renderState()`: حالة ملوّنة (نقطة نابضة وشريط تقدّم).
- `UiKit.applyInsets`, `pressable`, `enterChildren`, `fadeIn`, `pulse`.

## شاشة الاستقبال والاقتران

- قبل وصول أول إطار فيديو، تستخدم صفحة الاقتران كامل مساحة الهاتف؛ لا تعرض مساحة معاينة سوداء فارغة.
- بطاقة QR ورمز الاقتران هي العنصر الأول بعد العنوان، وتسبق تفاصيل عنوان الشبكة والإعدادات المتقدمة.
- بعد بدء تدفق الفيديو، ينتقل المستقبل إلى العرض الكامل. عند الخروج من العرض أثناء استمرار الاتصال تظهر لوحة الإعدادات ومعاينة أصغر؛ وعند انقطاع التدفق تعود صفحة الاقتران إلى كامل المساحة.
- عند غياب عنوان LAN صالح أو فشل إنشاء الرمز، تُخفى صورة QR القديمة ويظهر سبب واضح وإجراء مطلوب. لا تترك مربعاً أبيض أو QR منتهي الصلاحية على الشاشة.
- أبعاد QR ومساحة العرض يعاد حسابها عند تغيير الاتجاه؛ لا تفترض أن شاشة الهاتف عمودية دائماً.
- اختبار المصدر لا يغني عن تصوير واجهة التطبيق على أجهزة فعلية، خصوصاً في الاتجاه الأفقي ومع أحجام الخطوط الكبيرة.

## إضافة شاشة أو عنصر جديد

1. استخدم `newScreen()` ثم أضف البطاقات بترتيب: الحالة، المهمة الأساسية، الثانوي.
2. أي أيقونة جديدة: ملف `ic_*.xml` بأبعاد 24dp و`fillColor` أبيض، ثم `icon(R.drawable.ic_x, لون)`.
3. أي نص جديد بالعربية، وأي حجم لا يقل عن 12sp.
4. شغّل محلياً: `python3 tests/android/ui_quality_test.py`.

## ما يفحصه GitHub Actions تلقائياً

عند كل دفعة أو Pull Request يشغّل `android-apk.yml` أولاً مهمة `static-checks` (أقل من دقيقة) وهي `android_build_config_test.py` و`ui_quality_test.py`. إن نجحت يبني APK ويشغّل Android lint بشكل استعلامي. عند فشل الترجمة يُكتب ملخص الأخطاء في صفحة التشغيل (Summary) لتنسخه.

## ما لا يغطيه الفحص الآلي

الفحوص ثابتة على الكود. لا تكشف: الشكل الفعلي على الأجهزة، الخطوط الكبيرة في إعدادات النظام، الاتجاه الأفقي، أو سلوك الحركة. راجع لقطات الشاشة يدوياً قبل أي إصدار.
