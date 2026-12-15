<p align="center"><img src="icon/tini-logo.png" width="160" alt="Tını logo"></p>

<h1 align="center">Tını</h1>

<p align="center"><b>Free, open-source per-app volume mixer and EQ for the macOS menu bar.</b><br>
Set each app's volume (0–200%), send it to a different output, add EQ and effects. Audio stays on your Mac. Spotify cover downloads are optional and off by default.</p>

<p align="center"><a href="https://github.com/bariskiratt/Tini/releases/latest"><b>⬇︎ Download</b></a> · macOS 14.2+ · Apple Silicon · MIT</p>

<p align="center"><img src="docs/panel-dark.png" width="640" alt="Tını panel, dark mode"></p>

## Spotify in 0.9.7

Track and artist scroll together after a short pause. The artwork sets the color of the five animated bars. Hover for a larger cover, two lines of text and playback controls. Scroll horizontally with two fingers to adjust Spotify volume. Turn album artwork on or off under **Settings → Appearance**.

## Settings in 0.9.6

Open the gear to switch between Sound, Devices, Appearance and General. Click anywhere on a switch row. Press Esc or choose **Back to mixer** to return. Existing preferences are kept.

<p align="center"><img src="docs/settings-dark.png" width="640" alt="Sound settings and call profiles"></p>

- **Settings → Devices** remembers app volume and effects by output. Assign a saved layout to a device or a call. When call audio ends, Tını restores the previous layout. Explicit routes and mute choices stay in place. A saved call layout replaces automatic ducking during that call.
- **Appearance** adds an optional 28-band spectrum while the panel is open and a compact layout. In the floating EQ window, A bypasses the current EQ and B restores it.
- **Level loud apps** slowly attenuates loud media using stereo RMS. It never raises a quiet input. Call apps are exempt.
- The AirPods Pro 3 balanced preset is a listening suggestion. It has no laboratory calibration.
- Scroll horizontally with two fingers over the expanded notch to adjust Spotify. With artwork enabled, the cover adds a subtle color tint.
- **Settings → General → Updates** offers signed updates via Sparkle. Automatic checks and downloads are off by default. Locally signed builds should be rebuilt with the same identity to preserve audio access.
- After an audio permission error, automatic capture attempts stop across apps and meters. Grant access in System Settings and choose **Retry**. Running a second copy does not start a second mixer.

## 0.9.0

- **Clean audio** in Settings measures the combined EQ response and compensates for boosts. Its linked stereo limiter uses an immediate attack and an 80 ms release. Manual gain and preamp still apply. An orange mark below the volume value indicates limiting. Clean audio is off by default and can make some presets quieter.
- **Mute the app if its selected output disconnects** is optional. This covers explicitly assigned outputs once the mixer detects the loss. It cannot guarantee silence during device changes, missing permissions or capture failures. Applications following the system output still follow it.
- Device EQ now also reaches individually mixed apps routed to that device. The two EQ stages retain independent Q settings and crossfade when adjusted on an active tap. The compressor links left and right.
- Meeting preserves mutes and leaves media gain intact. Ducking applies a single 0.25 multiplier to non-call apps during call audio.
- The notch uses local Spotify playback notifications and reads missing metadata in the background. A temporary timeout keeps the most recent track visible during a retry. Enable **Download Spotify artwork from the internet** to see covers.

## Features

- **Per-app volume** from 0% to 200%, with a notch at 100% and an amber boost zone above it. Mute any app.
- **Per-app output device**: Spotify on your AirPods, everything else on the speakers.
- **Effects drawer for each app**: Overdrive (1–4×) with a soft limiter, a compressor that lifts quiet sounds, a **10-band EQ** with preamp, presets and headphone profiles (AutoEQ), Audio Unit plug-ins, left/right balance, timed mute.
- **System section**: output, input and alert devices with their own volume, plus a device-specific system EQ.
- **Profiles** (Focus, Meeting, Movie/Music) and your own saved layouts.
- **Auto-ducking**: other apps drop to 25% while FaceTime, Zoom, Teams, Discord or Slack is playing.
- **Global shortcuts**: `⌃⌥T` open the panel, `⌃⌥M` mute the front app, `⌃⌥↑ / ⌃⌥↓` change its volume.
- **Spotify in the notch**: the optional cover and "title · artist" sit beside the MacBook notch, long names scroll (a small pill on screens without one); hover to open it with previous / play-pause / next. Turn it off in Settings. Reads Spotify through AppleScript, so macOS asks once for Automation permission.
- **English and Turkish**: switch with the `TR | EN` toggle in the header.
- Native AppKit look, light and dark mode, launch at login.

<p align="center">
<img src="docs/effects-light.png" width="420" alt="Effects drawer with 10-band EQ">
<img src="docs/eq-dark.png" width="420" alt="Floating EQ window">
</p>

## Install

1. Download the published ZIP from [Releases](https://github.com/bariskiratt/Tini/releases/latest) and move `Tini.app` to Applications.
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

To run the offline tests and build a preview without stopping the installed app, use a local build folder outside iCloud Drive.

```bash
Tests/run.sh
TINI_OUTPUT="$HOME/Library/Developer/Tini/0.9.7/Tini.app" ./build.sh
```

Optional integration tests run separately from the offline suite.

- `Tests/live.sh` plays a −100 dBFS test tone through a dedicated child process and checks gain, muting for an unavailable device ID and recovery. It captures only that process. It may request system audio access.
- `Tests/live.sh --watch` checks a physical AirPods cycle. Select AirPods in macOS Sound first. After READY, disconnect and reconnect them within 85 seconds. If needed, select the AirPods output again. The probe observes the mixer output and cannot detect sound that bypasses it during a route switch.
- `Tests/live.sh --spotify` checks that a running Spotify instance with a current track returns metadata. It does not send playback commands or log the title. It may request Automation access.

A local rebuild reuses the installed signing identity when available. For a first build, set your own identity to keep a consistent signature across versions. Without an identity the build is ad hoc and macOS may ask again for capture permission.
`TINI_SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" ./build.sh`

The build downloads the [Sparkle](https://sparkle-project.org/) binary pinned in `scripts/sparkle.sh` and checks its SHA-256. Set `TINI_OFFLINE_BUILD=1` to compile without the updater. The release configuration is documented in [RELEASE.md](RELEASE.md).

## How it works

Tını uses Core Audio **process taps** (macOS 14.2+). Each app's audio goes through a real-time render callback with no locks or allocations: independent 10-band RBJ stages, the Audio Unit, linked compressor, balance, gain and limiter. No kernel extension, no virtual audio driver.

## Privacy

Tını processes audio locally and never records it. When cover downloads are enabled, Tını requests the current artwork URL from Spotify’s CDN. The microphone permission is only used for the input level meter. Manual or enabled automatic update checks contact GitHub for the signed feed and selected release.

## License

[MIT](LICENSE).

---

## Türkçe

Ücretsiz ve açık kaynak macOS menü çubuğu ses mikseri (Türkçe ve İngilizce, başlıktaki `TR | EN` anahtarıyla): her uygulamanın sesini ayrı ayarla (%0–%200), farklı bir çıkışa yönlendir, EQ ve efekt ekle. Ses kaydedilmez ve Mac’inde kalır. Spotify kapakları yalnız izin verirsen internetten indirilir.

**Kurulum:** [Releases](https://github.com/bariskiratt/Tini/releases/latest) sayfasından yayımlanmış ZIP dosyasını indir, `Tini.app`'i Uygulamalar klasörüne taşı. Apple onaylı (notarize) olmadığı için ilk açılışta macOS engeller: yukarıdaki `xattr` komutunu çalıştır ya da **Sistem Ayarları → Gizlilik ve Güvenlik → Yine de Aç**'a bas. Ses yakalama iznini ver.

<p align="center"><img src="docs/system-eq-light.png" width="420" alt="Sistem EQ"></p>

### 0.9.7 Spotify oynatıcısı

Şarkı ve sanatçı kısa bir beklemenin ardından birlikte kayar. Beş hareketli çubuk rengini kapaktan alır. Çentiğin üzerine gelince kapak büyür, şarkı ve sanatçı ayrı satırlarda görünür. İki parmakla yatay kaydırarak sesi ayarlayabilirsin. Kapak indirmeyi **Ayarlar → Görünüm → Albüm kapakları** bölümünden yönetebilirsin.

### 0.9.6 ayarları

Dişli simgesinden Ses, Cihazlar, Görünüm ve Genel bölümlerine geçebilirsin. Açıp kapatmak için satıra tıkla. Esc veya **Miksere dön** ile geri gel. Eski tercihlerin korunur.

<p align="center"><img src="docs/settings-tr.png" width="640" alt="Ses ayarları ve görüşme profili"></p>

- **Ayarlar → Cihazlar** bölümünde her çıkış için uygulama seslerini ve efektlerini hatırlatabilir, bir cihaza veya görüşmelere kayıtlı bir profil atayabilirsin. Görüşme bitince önceki düzen geri gelir. Elle seçtiğin çıkışlar ve sessize aldığın uygulamalar korunur.
- **Görünüm** menüsünden kompakt görünümü ve 28 bantlı canlı spektrumu açabilirsin. Yüzen EQ penceresinde A ile EQ’yu devreden çıkarıp B ile yeniden etkinleştirebilirsin.
- **Sesleri dengele** yüksek sesli medyayı kademeli olarak kısar. Sessiz içerikleri yükseltmez. Görüşme uygulamaları kapsam dışındadır.
- AirPods Pro 3 için dengeli dinleme ayarı eklendi. Bu ayar kişisel zevke göre düzenlenebilir, laboratuvar ölçümüne dayanmaz.
- Spotify sesini değiştirmek için açık çentiğin üzerinde iki parmağınla yatay kaydır. Kapakları açtığında çentiğin rengi albüm kapağına uyum sağlar.
- **Ayarlar → Genel → Güncellemeler** menüsünden güncellemeleri kontrol edebilirsin. Sparkle imzalı güncelleme listesini ve paketi doğrular. Otomatik kontrol ve indirme başlangıçta kapalıdır. Yerel derlemede ses iznini korumak için aynı imza kimliğini kullan.
- Ses yakalama izni reddedildiğinde otomatik denemeler durur. Sistem Ayarları’nda izin verdikten sonra **Tekrar dene** düğmesine bas. İkinci bir kopya açıldığında yeni bir mikser başlatılmaz.

### 0.9.0

- Ayarlarda **Temiz ses** birleşik EQ eğrisindeki yükselmeyi dengeler. Ses seviyesi düşebilir. Turuncu çizgi sınırlayıcının etkin olduğunu gösterir.
- **Seçili çıkış koparsa uygulamayı sustur** yalnızca uygulamaya belirli bir cihaz seçtiğinde ve Tını kopmayı algıladığında devreye girer. Geçişte veya yakalama hatasında kısa bir ses sızıntısı olabilir.
- Temiz ses, çıkış kopunca susturma ve internetten kapak indirme varsayılan olarak kapalıdır. Toplantı profili önceki sessizleri korur ve medya sesini görüşme sırasında yalnız bir kez kısar.

### Özellikler
- **Sistem** bölümü: çıkış cihazı + ses + **cihaza özel 10 bantlı Sistem EQ & AutoEQ**, giriş (mikrofon) cihazı + ses, ses efektleri cihazı + uyarı sesi; hepsinde sessize alma. Gerçek Core Audio cihaz adları gösterilir (`MacBook Pro Speakers`, `MacBook Pro Microphone`, `AirPods Pro`…). Bluetooth girişlerde A2DP ses kalitesini bozmamak için mikrofon ölçümü HFP modunu tetiklemez.
- **Uygulamalar** bölümü: ses kullanan tüm kullanıcı uygulamaları listelenir, boştakiler soluk görünür; sistem süreçleri gizli kalır. Sabitlenen (★) uygulamalar kapalıyken bile en üstte kalır.
- Tek satırlık (28 pt), hizalı sütun ızgarası: `★` | 8 bölmeli tepe tutmalı seviye göstergesi | ikon | ad | sessiz | ince yerel görünümlü sürgü (%0–%200, %100'de çentik ve yapışma, %100 üstü amber yükseltme) | `%150` | çıkış cihazı seçici | `FX` genişletme oku.
- Satır sonundaki `FX` okuyla açılan **efekt çekmecesi**:
  - **Ses Yükseltici (Overdrive)**: aç/kapat, `1× / 2× / 3× / 4×` ve yumuşak sınırlayıcı (`tanh`, 0,99 tavan).
  - **Akıllı Yükseltme (Kompresör)**: kısık sesleri yukarı çekip tepeleri yumuşatan gerçek zamanlı dinamik işlemci (`Hafif / Orta / Güçlü`).
  - **10 Bantlı Ekolayzır**: `32 Hz – 16 kHz` (±12 dB), **Preamp** (±12 dB), bypass anahtarı, hazır ayarlar, **Kulaklık Profilleri (AutoEQ)** (AirPods Pro 2, AirPods Max, AirPods 3, Sony WH-1000XM5/XM4, Bose QC Ultra, Sennheiser HD 650, MacBook Pro), özel eğri kaydetme (`+ Kaydet`), tıklayıp yazılabilir dB değerleri, sağ tık Q seçimi, gerçek tepki eğrisi ve her zaman üstte tutulabilen yüzen `NSPanel` penceresi. Eski 5 bantlı kayıtlar otomatik taşınır.
  - **macOS Audio Unit (AU) Eklentileri**: sistemdeki yerleşik Apple ve 3. parti efekt AU'larını zincire ekleme ve yüzen parametre penceresinden canlı ayarlama.
  - **Sol–Sağ Denge (L/R Balance)** ve **Süreli Sessize Alma (`5 dk / 15 dk / 30 dk / 1 sa`)**.
- **Hızlı Profiller (üst çubuk)**: `Odak`, `Toplantı`, `Film / Müzik`, `Varsayılan` ve mevcut düzeni isimlendirip kaydetme/uygulama/silme. Favori eklemek için Ayarlar → Genel bölümünü aç.
- **Ayarlar paneli (`⚙`)**:
  - **Açılışta başlat** (`SMAppService.mainApp`)
  - **Görüşmede sesi kıs**: FaceTime/Zoom/Teams/Discord/Slack ses çalarken diğer uygulamaları otomatik %25'e kısar, bitince geri açar.
  - **AirPods · Otomatik / Mac / iPhone** (biri seçilir; ilk açılışta Bluetooth izni ister): iPhone seçiliyken AirPods'un Mac'e her bağlanışı hemen kapatılır; Mac seçiliyken telefon AirPods'u çekerse Tını 1, 3 ve 6. saniyede geri bağlar, kutuya konunca 3 denemede vazgeçer.
  - **Global klavye kısayolları** (Erişilebilirlik izni gerektirmez): `⌃⌥T` paneli aç/kapat, `⌃⌥M` ön plandaki uygulamayı sustur, `⌃⌥↑ / ⌃⌥↓` ön plandaki uygulamanın sesini %10 artır/azalt.
  - **Çentikte Spotify** (varsayılan açık): isteğe bağlı kapak ve "şarkı · sanatçı" satırı MacBook çentiğinin yanında durur, uzun adlar kayar (çentiksiz ekranda üst ortada ince hap); üstüne gelince açılır, önceki / çal-duraklat / sonraki düğmeleri çıkar. Spotify kapalı ya da duraklatılmışsa gizlenir. Parça bilgisi yerel Spotify bildirimlerinden ve arka planda AppleScript ile alınır. macOS Otomasyon izni isteyebilir.
- Yerel AppKit `NSMenu` açılır menüleri, `NSVisualEffectView` (`.popover`) malzeme arka planı, tek vurgu rengi (Tını çivit-mor), açık ve koyu tema.

### Nasıl çalışır
Core Audio process tap (macOS 14.2+) kullanılıyor. Gerçek zamanlı IOProc (`AppTap.render`) üç tamponlu ayar aktarımıyla iki ayrı 10 bantlı EQ katmanını, ön-ayrılmış tamponlu Audio Unit işlemcisini, dinamik kompresörü, stereo dengeyi, kazanç/Overdrive/preamp/ducking çarpanını ve yumuşak sınırlayıcıyı uygular.

### Kaynaktan derleme
```bash
./build.sh
```
Gereken: macOS 14.2+, Apple Silicon, Xcode ya da Command Line Tools (`xcode-select --install`).

Sonuç `~/Applications/Tini.app`. Mevcut geliştirme imzası korunur. İlk kurulumda sabit imza için kendi kimliğinle derle.
```bash
TINI_SIGN_IDENTITY="Apple Development: Adın (TAKIM)" ./build.sh
```

### Test & Ekran Görüntüleri

`Tests/run.sh` cihaz açmadan ve ses çalmadan üretim kodunu test eder. Uygulama kurmadan ayrı bir test derlemesi için `TINI_OUTPUT="$HOME/Library/Developer/Tini/0.9.7/Tini.app" ./build.sh` çalıştır. Derleme dizinini iCloud Drive dışında tut. Gerekirse `TINI_SDK` ile macOS SDK yolunu belirt.
```bash
# Canlı cihaz testi için ton.wav = 30 sn+ süren saf 440 Hz sinüs (beklenen EQ değerleri buna göre)
afplay -v 0.15 ton.wav & P=$!; sleep 1.5; rm -f /tmp/tini-st.txt; open -n -W "$HOME/Library/Developer/Tini/0.9.7/Tini.app" --args --selftest $P /tmp/tini-st.txt; kill $P; cat /tmp/tini-st.txt

# Örnek verilerle panel, EQ ve çentik önizlemeleri (dil başına 36 PNG)
"$HOME/Library/Developer/Tini/0.9.7/Tini.app/Contents/MacOS/Tini" --snapshot "$PWD/shots/tr" --lang tr
```

İkon: `icon/tini-logo.png`.
