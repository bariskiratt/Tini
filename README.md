<p align="center"><img src="icon/tini-logo.png" width="160" alt="Tını logosu"></p>

# Tını

Uygulama başına ses ayarı, EQ ve yönlendirme yapan, ücretsiz ve açık kaynak macOS menü çubuğu ses mikseri (macOS 14.2+, Apple Silicon, Swift + SwiftUI + Core Audio process tap).

*Free, open-source per-app volume mixer and EQ for the macOS menu bar.*

## Ne yapar (v0.7)
- **Sistem** bölümü: çıkış cihazı + ses + **cihaza özel 10 bantlı Sistem EQ & AutoEQ**, giriş (mikrofon) cihazı + ses, ses efektleri cihazı + uyarı sesi; hepsinde sessize alma. Gerçek Core Audio cihaz adları gösterilir (`MacBook Pro Speakers`, `MacBook Pro Microphone`, `AirPods Pro`…). Bluetooth girişlerde A2DP ses kalitesini bozmamak için mikrofon ölçümü HFP modunu tetiklemez.
- **Uygulamalar** bölümü: ses kullanan tüm kullanıcı uygulamaları listelenir, boştakiler soluk görünür; sistem süreçleri gizli kalır. Sabitlenen (★) uygulamalar kapalıyken bile en üstte kalır.
- Tek satırlık (28 pt), hizalı sütun ızgarası: `★` | 8 bölmeli tepe tutmalı seviye göstergesi | ikon | ad | sessiz | ince yerel görünümlü sürgü (%0–%200, %100'de çentik ve yapışma, %100 üstü amber yükseltme) | `%150` | çıkış cihazı seçici | `FX` genişletme oku.
- Satır sonundaki `FX` okuyla açılan **efekt çekmecesi**:
  - **Ses Yükseltici (Overdrive)**: aç/kapat, `1× / 2× / 3× / 4×` ve yumuşak sınırlayıcı (`tanh`, 0,99 tavan).
  - **Akıllı Yükseltme (Kompresör)**: kısık sesleri yukarı çekip tepeleri yumuşatan gerçek zamanlı dinamik işlemci (`Hafif / Orta / Güçlü`).
  - **10 Bantlı Ekolayzır**: `32 Hz – 16 kHz` (±12 dB), **Preamp** (±12 dB), bypass anahtarı, hazır ayarlar, **Kulaklık Profilleri (AutoEQ)** (AirPods Pro 2, AirPods Max, AirPods 3, Sony WH-1000XM5/XM4, Bose QC Ultra, Sennheiser HD 650, MacBook Pro), özel eğri kaydetme (`+ Kaydet`), tıklayıp yazılabilir dB değerleri, sağ tık Q seçimi, gerçek tepki eğrisi ve her zaman üstte tutulabilen yüzen `NSPanel` penceresi. Eski 5 bantlı kayıtlar otomatik taşınır.
  - **macOS Audio Unit (AU) Eklentileri**: sistemdeki yerleşik Apple ve 3. parti efekt AU'larını zincire ekleme ve yüzen parametre penceresinden canlı ayarlama.
  - **Sol–Sağ Denge (L/R Balance)** ve **Süreli Sessize Alma (`5 dk / 15 dk / 30 dk / 1 sa`)**.
- **Hızlı Profiller (alt çubuk)**: `Odak`, `Toplantı`, `Film / Müzik`, `Varsayılan` ve mevcut düzeni isimlendirip kaydetme/uygulama/silme; sol altta `Favori ekle`.
- **Ayarlar menüsü (`⚙`)**:
  - **Açılışta başlat** (`SMAppService.mainApp`)
  - **Görüşmede otomatik kıs (Ducking)**: FaceTime/Zoom/Teams/Discord/Slack ses çalarken diğer uygulamaları otomatik %25'e kısar, bitince geri açar.
  - **AirPods telefonda kalsın / Mac'te kalsın** (biri seçilir; ilk açılışta Bluetooth izni ister): "telefonda" açıkken AirPods'un Mac'e her bağlanışı hemen kapatılır; "Mac'te" açıkken telefon AirPods'u çekerse Tını 1, 3 ve 6. saniyede geri bağlar, kutuya konunca 3 denemede vazgeçer.
  - **Global klavye kısayolları** (Erişilebilirlik izni gerektirmez): `⌃⌥T` paneli aç/kapat, `⌃⌥M` ön plandaki uygulamayı sustur, `⌃⌥↑ / ⌃⌥↓` ön plandaki uygulamanın sesini %10 artır/azalt.
- Yerel AppKit `NSMenu` açılır menüleri, `NSVisualEffectView` (`.popover`) malzeme arka planı, tek vurgu rengi (Tını çivit-mor), açık ve koyu tema.

## Nasıl çalışır
Core Audio process tap (macOS 14.2+) kullanılıyor. Gerçek zamanlı IOProc (`AppTap.render`) kilit ve bellek ayırma olmadan çift katsayı bankalı 10 bantlı RBJ biquad kaskadını, ön-ayrılmış tamponlu Audio Unit işlemcisini, dinamik kompresörü, stereo dengeyi, kazanç/Overdrive/preamp/ducking çarpanını ve yumuşak sınırlayıcıyı uygular.

## Derleme
```bash
./build.sh
```
Gereken: macOS 14.2+, Apple Silicon, Xcode ya da Command Line Tools (`xcode-select --install`).

Sonuç `~/Applications/Tini.app`. Varsayılan imza ad-hoc'tur; ilk açılışta macOS ses yakalama izni ister. Her derlemede iznin sıfırlanmaması için kendi Apple Development kimliğinle derle:
```bash
TINI_SIGN_IDENTITY="Apple Development: Adın (TAKIM)" ./build.sh
```

## Test & Ekran Görüntüleri
```bash
# Self-test (20/20 PASS); sarki.mp3 yerine 5 sn+ süren herhangi bir ses dosyası
afplay -v 0.15 sarki.mp3 & P=$!; sleep 1.5; rm -f /tmp/tini-st.txt; open -n -W ~/Applications/Tini.app --args --selftest $P /tmp/tini-st.txt; kill $P; cat /tmp/tini-st.txt

# Ekran görüntüleri (12 PNG: panel, expanded, syseq, eq, empty, nomic — light & dark)
rm -rf shots && ~/Applications/Tini.app/Contents/MacOS/Tini --snapshot "$PWD/shots"
```

İkon: `icon/tini-logo.png`.
