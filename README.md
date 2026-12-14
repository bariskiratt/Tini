<p align="center"><img src="icon/tini-logo.png" width="160" alt="Tını logo"></p>

<h1 align="center">Tını</h1>

<p align="center"><b>Free, open-source per-app volume mixer and EQ for the macOS menu bar.</b><br>
Set each app's volume (0–200%), send it to a different output, add EQ and effects. No audio is recorded, nothing leaves your Mac.</p>

<p align="center"><a href="https://github.com/bariskiratt/Tini/releases/latest"><b>⬇︎ Download</b></a> · macOS 14.2+ · Apple Silicon · MIT</p>

<p align="center"><img src="docs/panel-dark.png" width="640" alt="Tını panel, dark mode"></p>

## Features

- **Per-app volume** from 0% to 200%, with a notch at 100% and an amber boost zone above it. Mute any app.
- **Per-app output device**: Spotify on your AirPods, everything else on the speakers.
- **Effects drawer for each app**: Overdrive (1–4×) with a soft limiter, a compressor that lifts quiet sounds, a **10-band EQ** with preamp, presets and headphone profiles (AutoEQ), Audio Unit plug-ins, left/right balance, timed mute.
- **System section**: output, input and alert devices with their own volume, plus a device-specific system EQ.
- **Profiles** (Focus, Meeting, Movie/Music) and your own saved layouts.
- **Auto-ducking**: other apps drop to 25% while FaceTime, Zoom, Teams, Discord or Slack is playing.
- **Global shortcuts**: `⌃⌥T` open the panel, `⌃⌥M` mute the front app, `⌃⌥↑ / ⌃⌥↓` change its volume.
- **Spotify in the notch**: a small island around the MacBook notch shows the cover, level bars and "title · artist" centred under the notch, long names scroll (a small pill on screens without one); hover to open it with previous / play-pause / next. Turn it off in Settings. Reads Spotify through AppleScript, so macOS asks once for Automation permission.
- **English and Turkish**: switch with the `TR | EN` toggle in the header.
- Native AppKit look, light and dark mode, launch at login.

<p align="center">
<img src="docs/effects-light.png" width="420" alt="Effects drawer with 10-band EQ">
<img src="docs/eq-dark.png" width="420" alt="Floating EQ window">
</p>

## Install

1. Download `Tini-0.8.0.zip` from [Releases](https://github.com/bariskiratt/Tini/releases/latest) and move `Tini.app` to Applications.
2. The app is not notarized by Apple, so macOS blocks the first launch. Either run
   ```bash
   xattr -dr com.apple.quarantine /Applications/Tini.app
   ```
   or open it once, then go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. Allow **audio capture** when asked. Tını needs it to change other apps' sound.

### Build from source

Needs macOS 14.2+, Apple Silicon and Xcode or the Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/bariskiratt/Tini.git
cd Tini
./build.sh            # installs ~/Applications/Tini.app
```

The build is signed ad-hoc, so macOS asks for the audio permission again after each rebuild. To avoid that, sign with your own identity:
`TINI_SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" ./build.sh`

## How it works

Tını uses Core Audio **process taps** (macOS 14.2+). Each app's audio goes through a real-time render callback with no locks or allocations: a 10-band RBJ biquad cascade, the Audio Unit chain, the compressor, balance, gain and a soft limiter. No kernel extension, no virtual audio driver.

## Privacy

Tını processes audio live and never records it. It makes no network requests. The microphone permission is only used for the input level meter.

## License

[MIT](LICENSE).

---

## Türkçe

Ücretsiz ve açık kaynak macOS menü çubuğu ses mikseri (Türkçe ve İngilizce, başlıktaki `TR | EN` anahtarıyla): her uygulamanın sesini ayrı ayarla (%0–%200), farklı bir çıkışa yönlendir, EQ ve efekt ekle. Ses kaydedilmez, hiçbir şey Mac'inden çıkmaz.

**Kurulum:** [Releases](https://github.com/bariskiratt/Tini/releases/latest) sayfasından `Tini-0.8.0.zip` dosyasını indir, `Tini.app`'i Uygulamalar klasörüne taşı. Apple onaylı (notarize) olmadığı için ilk açılışta macOS engeller: yukarıdaki `xattr` komutunu çalıştır ya da **Sistem Ayarları → Gizlilik ve Güvenlik → Yine de Aç**'a bas. Ses yakalama iznini ver.

<p align="center"><img src="docs/system-eq-light.png" width="420" alt="Sistem EQ"></p>

### Ne yapar (v0.7)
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
  - **Çentikte Spotify şarkısını göster** (varsayılan açık): MacBook çentiğinin çevresinde küçük bir ada: yanlarda kapak ve ses çubukları, çentiğin altında ortada "şarkı · sanatçı", uzun adlar kayar (çentiksiz ekranda üst ortada ince hap); üstüne gelince açılır, önceki / çal-duraklat / sonraki düğmeleri çıkar. Spotify kapalı ya da duraklatılmışsa gizlenir. Bilgi Spotify'ın AppleScript sözlüğünden okunur; macOS bir kez Otomasyon izni sorar.
- Yerel AppKit `NSMenu` açılır menüleri, `NSVisualEffectView` (`.popover`) malzeme arka planı, tek vurgu rengi (Tını çivit-mor), açık ve koyu tema.

### Nasıl çalışır
Core Audio process tap (macOS 14.2+) kullanılıyor. Gerçek zamanlı IOProc (`AppTap.render`) kilit ve bellek ayırma olmadan çift katsayı bankalı 10 bantlı RBJ biquad kaskadını, ön-ayrılmış tamponlu Audio Unit işlemcisini, dinamik kompresörü, stereo dengeyi, kazanç/Overdrive/preamp/ducking çarpanını ve yumuşak sınırlayıcıyı uygular.

### Kaynaktan derleme
```bash
./build.sh
```
Gereken: macOS 14.2+, Apple Silicon, Xcode ya da Command Line Tools (`xcode-select --install`).

Sonuç `~/Applications/Tini.app`. Varsayılan imza ad-hoc'tur; ilk açılışta macOS ses yakalama izni ister. Her derlemede iznin sıfırlanmaması için kendi Apple Development kimliğinle derle:
```bash
TINI_SIGN_IDENTITY="Apple Development: Adın (TAKIM)" ./build.sh
```

### Test & Ekran Görüntüleri
```bash
# Self-test (20/20 PASS); ton.wav = 30 sn+ süren saf 440 Hz sinüs (beklenen EQ değerleri buna göre)
afplay -v 0.15 ton.wav & P=$!; sleep 1.5; rm -f /tmp/tini-st.txt; open -n -W ~/Applications/Tini.app --args --selftest $P /tmp/tini-st.txt; kill $P; cat /tmp/tini-st.txt

# Ekran görüntüleri (12 PNG: panel, expanded, syseq, eq, empty, nomic — light & dark)
rm -rf shots && ~/Applications/Tini.app/Contents/MacOS/Tini --snapshot "$PWD/shots"
```

İkon: `icon/tini-logo.png`.
