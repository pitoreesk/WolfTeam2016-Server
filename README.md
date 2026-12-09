# WolfTeam 2016 TR Private Server (Go + PostgreSQL 17)

Go (`1.25+`) ve PostgreSQL (`17`) tabanlı, **WolfTeam 2016 TR** istemcisi için tam özellikli oyun sunucusu (`wtserver`), yönetim paneli (`wtpanel`), oyuncu web portalı (`wtsite`), NyxLauncher HTTP yama/duyuru servisi ve istemci yükleyicisini (`wtloader`) içeren hazır özel sunucu yığını.

> **English Summary:** Ready-to-run Windows x64 game server stack (built with Go 1.25 + PostgreSQL 17) for **WolfTeam 2016 TR** clients. Ships with the all-in-one game/broker/relay/NyxLauncher patcher server (`wtserver.exe`), web admin & live telemetry dashboard (`wtpanel.exe`), public player registration portal (`wtsite.exe`), portable market catalog deployer (`wtmarket.exe`), CLI account manager (`wtadmin.exe`), client loader (`wtloader.exe`), 39 SQL migrations (`010..120`), 2016 `.dat` item/forge/camp catalogs, and automated Windows Server / VDS + IIS reverse proxy setup scripts.

---

## Özellikler

- **Çok Servisli Modüler Mimari:**
  - **`wtserver.exe` (Ana Oyun Sunucusu):** Broker (`40706`), Game TCP/UDP (`40707`), AI Bot Peer Bootstrap (`40708`), Buddy/Arkadaşlık (`40709`), Oda Bazlı NAT/Relay UDP (`40710`, `41000-41255`), NyxLauncher HTTP Patcher (`fetch.dll`, `patches/`, `servernotice/` — `8080`), TLS Giriş (`8444`) ve Canlı Durum Introspection (`8091`) servislerini tek süreçte çalıştırır.
  - **`wtpanel.exe` (Yönetim ve Telemetri Paneli):** Canlı çevrimiçi oyuncu/oda/bot takibi (`/api/canli/ozet`), hesap moderasyonu, W-Pack/market katalog yönetimi ve bakım modu kontrolü (`127.0.0.1:8090`).
  - **`wtsite.exe` (Oyuncu Web Portalı):** Web üzerinden açık oyuncu kaydı, NyxLauncher kimlik doğrulama uyumluluğu, başlangıç bakiyesi (`WT_UNLIMITED_CURRENCY`) ve istemci indirme sayfası (`127.0.0.1:8095`).
  - **`wtmarket.exe` & `wtadmin.exe`:** Taşınabilir JSON market revizyonlarını veritabanına aktaran katalog aracı ve komut satırı hesap/şifre yönetim aracı.
  - **`wtloader.exe`:** WolfTeam 2016 TR istemci başlatıcı / yükleyici.
- **Zengin 2016 Oyun Sistemleri & Kalıcı Veritabanı (PostgreSQL 17):**
  - `sql/postgres.sql` temel şeması + **`39` adet SQL migrasyonu** (`sql/migrations/010..120`).
  - Kamp Sistemi (`campdata.dat`), Eşya Üretim / Item Forge (`forge.dat`), Şans Kutusu / Lucky Box (`bighitboxitem.dat`), W-Pack & K-Pack, VIP Lounge & Premium Dükkan, Kupon & Etkinlik Ödülleri, Oyun Süresi ve Rütbe Ödülleri, Klan (Pride) & Arma (`crestdata.dat`, `pridemarkdata.dat`), PvE Raunt verileri (`pverounddata.dat`) ve Türkçe sohbet filtresi.
- **Tek Komutluk Windows Server / VDS Kurulumu:** [`scripts/deploy-windows.ps1`](scripts/deploy-windows.ps1) ile PostgreSQL veritabanı, tüm migrasyonlar, market manifestleri, güvenlik duvarı kuralları ve Windows Görev Zamanlayıcı (`Scheduled Tasks`) servisleri otomatik kurulur.

---

## Depo Yapısı

```text
.
├── wtserver.exe                  # Ana oyun, broker, buddy, relay ve NyxLauncher yama sunucusu
├── wtpanel.exe                   # Yönetim ve canlı sunucu telemetri paneli (127.0.0.1:8090)
├── wtsite.exe                    # Oyuncu kayıt ve web portalı (127.0.0.1:8095)
├── wtadmin.exe                   # Hesap oluşturma ve şifre sıfırlama CLI aracı
├── wtmarket.exe                  # Taşınabilir market katalog manifest uygulayıcı
├── wtloader.exe                  # WolfTeam 2016 TR istemci yükleyici / başlatıcı
├── *.dat                         # 2016 oyun katalogları (shop, forge, camp, crest, pve, luckybox vb.)
├── catalog/                      # Çalışma zamanı düzenlenebilir katalog kopyaları (otomatik doldurulur)
├── sql/
│   ├── postgres.sql              # Temel PostgreSQL 17 veritabanı şeması ve başlangıç kanalları
│   └── migrations/               # 010..120 arası 39 adet SQL migrasyonu
├── market-deployments/           # wtmarket.exe ile uygulanan JSON market katalog paketleri
├── patches/
│   └── trwolf_504.xfs            # Sunucu taraflı yama paketi
├── servernotice/                 # NyxLauncher duyuru görselleri, NoticeVersion ve metin tabloları
├── scripts/
│   ├── deploy-windows.ps1        # Otomatik Windows Server / VDS kurulum betiği
│   ├── start-game.example.ps1    # wtserver.exe örnek başlatma şablonu
│   ├── start-panel.example.ps1   # wtpanel.exe örnek başlatma şablonu
│   ├── start-site.example.ps1    # wtsite.exe örnek başlatma şablonu
│   └── setup-iis-reverse-proxy.example.ps1 # IIS URL Rewrite + ARR ters vekil şablonu
├── docs/
│   └── KURULUM.md                # Ayrıntılı Türkçe kurulum, IIS, hesap yönetimi ve sorun giderme rehberi
└── LICENSE.md                    # MIT Lisansı
```

---

## Hızlı Başlangıç (Windows Server / VDS)

> **Not:** Bu depo yalnızca sunucu ikililerini, veritabanı şemasını ve yapılandırma betiklerini içerir; telifli tam oyun istemcisini (`Setup.exe`) dağıtmaz.

1. **PostgreSQL 17** kurulu ve `127.0.0.1:5432` üzerinde çalışır durumda olmalıdır (`pgcrypto` eklentisi standart kurulumla birlikte gelir).
2. PowerShell'i **Yönetici (Administrator)** olarak açıp depo dizinine geçin ve otomatik kurulum betiğini çalıştırın:
   ```powershell
   .\scripts\deploy-windows.ps1 `
     -ServerIP "203.0.113.10" `
     -DbPassword "GucluBirVeritabaniSifresi_2026!" `
     -PgSuperPassword "POSTGRES_SUPERUSER_SIFRESI" `
     -PsqlPath "C:\Program Files\PostgreSQL\17\bin\psql.exe" `
     -RegisterScheduledTasks
   ```
   *(Yerel test için `-ServerIP "127.0.0.1"` verebilirsiniz.)*

3. Servislerin ayağa kalktığını doğrulayın:
   ```powershell
   curl.exe http://127.0.0.1:8080/healthz
   curl.exe http://127.0.0.1:8090/api/canli/ozet
   curl.exe http://127.0.0.1:8095/healthz
   ```

---

## Ayrıntılı Kurulum Rehberi

- **PostgreSQL 17 Windows Servisi kurulumu ve manuel migrasyon adımları**,
- **IIS + URL Rewrite + ARR ile `wtsite` ve NyxLauncher (`fetch.dll`) Reverse Proxy kurulumu**,
- **`wtadmin.exe` ile hesap oluşturma, GM yetkisi verme ve başlangıç bakiyesi ayarları**,
- **Ortam değişkenleri referansı ve sık karşılaşılan sorunların çözümleri**

için ayrıntılı rehbere bakın: **[`docs/KURULUM.md`](docs/KURULUM.md)**.

---

## Temel Portlar

| Port | Protokol | Servis | Erişim | Açıklama |
|---|---|---|---|---|
| `40706` | TCP | Broker | Genel (Public) | Sunucu ve kanal listesi |
| `40707` | TCP + UDP | Game | Genel (Public) | Ana kanal sunucusu + UDP eşleşme |
| `40708` | UDP | Bot Peer | Genel (Public) | AI bot / eş bootstrap soketi |
| `40709` | TCP | Buddy | Genel (Public) | Arkadaşlık ve mesajlaşma |
| `40710` | UDP | Relay | Genel (Public) | Varsayılan UDP relay soketi |
| `41000-41255` | UDP | Room Relay | Genel (Public) | Oda bazlı NAT-dostu UDP relay aralığı (`256` port) |
| `8080` | TCP | HTTP Patcher | Genel / IIS Proxy | NyxLauncher (`fetch.dll`), `/healthz`, yama ve duyuru servisi |
| `8444` | TCP | Launcher Auth | Genel (İsteğe bağlı) | TLS başlatıcı giriş servisi |
| `8090` | TCP | Admin Panel | Yalnızca `127.0.0.1` | `wtpanel.exe` yönetim ve canlı özet API'si |
| `8091` | TCP | Introspect | Yalnızca `127.0.0.1` | `wtserver` -> `wtpanel` token korumalı durum servisi |
| `8095` | TCP | Web Portal | `127.0.0.1` (IIS arkası) | `wtsite.exe` oyuncu kayıt ve indirme sitesi |

---

## Güvenlik Uyarısı

Canlı bir VDS veya internete açık makinede yayınlamadan önce:

1. Veritabanı için güçlü bir şifre belirleyin ve PostgreSQL portunu (`5432`) **yalnızca `127.0.0.1`** üzerinde dinleyin; dış internete açmayın.
2. `wtpanel.exe` (`8090`) ve `wtserver` Introspect (`8091`) portlarını dış güvenlik duvarında kapalı tutun (`127.0.0.1` üzerinde dinler).
3. `sql/postgres.sql` tarafından oluşturulan varsayılan `admin` / `admin` oyun hesabının şifresini ilk kurulumdan hemen sonra `wtadmin.exe` ile değiştirin.
4. Gerçek şifrelerinizi, `introspect.token` dosyasını veya sunucu IP'nizi içeren `start-*.ps1` dosyalarını Git'e göndermeyin (`.gitignore` tarafından otomatik engellenir).

---

## İlgili Projeler ve Lisans

- **2013 / Eylül 2012 TR Sunucu Yığını:** [`pitoreesk/WolfTeam2013-Server`](https://github.com/pitoreesk/WolfTeam2013-Server)
- Bu dağıtım **MIT Lisansı** ile lisanslanmıştır. Ayrıntılar için [`LICENSE.md`](LICENSE.md) dosyasına bakın.
