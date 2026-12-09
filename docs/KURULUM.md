# WolfTeam 2016 TR Sunucu Kurulum ve İşletim Rehberi

Bu rehber, **WolfTeam 2016 TR** sunucu yığınını (`wtserver.exe`, `wtpanel.exe`, `wtsite.exe`) Windows Server / VDS veya yerel bir Windows makinesi üzerinde sıfırdan kurup çalıştırmanız için gereken tüm adımları kapsar.

---

## İçindekiler

1. [Gereksinimler ve Ağ Portları](#1-gereksinimler-ve-ağ-portları)
2. [PostgreSQL 17 Kurulumu](#2-postgresql-17-kurulumu)
3. [Otomatik Kurulum (`deploy-windows.ps1`)](#3-otomatik-kurulum-deploy-windowsps1)
4. [Manuel Kurulum Adımları](#4-manuel-kurulum-adımları)
5. [IIS Reverse Proxy ve NyxLauncher Yapılandırması](#5-iis-reverse-proxy-ve-nyxlauncher-yapılandırması)
6. [Hesap Yönetimi, GM Yetkisi ve Ekonomi Ayarları](#6-hesap-yönetimi-gm-yetkisi-ve-ekonomi-ayarları)
7. [Ortam Değişkenleri Referansı](#7-ortam-değişkenleri-referansı)
8. [Sık Karşılaşılan Sorunlar ve Çözümleri](#8-sık-karşılaşılan-sorunlar-ve-çözümleri)

---

## 1. Gereksinimler ve Ağ Portları

### Sistem Gereksinimleri
- **İşletim Sistemi:** Windows Server 2019 / 2022 / 2025 (x64) veya Windows 10 / 11 (x64)
- **Veritabanı:** PostgreSQL `17` (`pgcrypto` eklentisi dahil)
- **Web Sunucusu (İsteğe Bağlı):** Alan adı üzerinden HTTPS web portalı (`wtsite.exe`) ve 80 portundan NyxLauncher (`fetch.dll`) sunmak için IIS + **URL Rewrite 2.1** + **Application Request Routing (ARR) 3.0**

### Güvenlik Duvarı ve Bulut (VCN / Security Group) Portları

VDS (Oracle Cloud, Hetzner, AWS vb.) üzerinde hem **Windows Defender Firewall** hem de **bulut paneli** tarafında şu portlara izin verilmelidir:

| Port | Protokol | Servis | Zorunluluk |
|---|---|---|---|
| `40706` | TCP | Broker (Kanal Listesi) | **Zorunlu** |
| `40707` | TCP & UDP | Ana Oyun Sunucusu | **Zorunlu** |
| `40708` | UDP | Bot Peer Bootstrap (`GamePort + 1`) | **Zorunlu** |
| `40709` | TCP | Buddy (Arkadaşlık) | Önerilen |
| `40710` | UDP | Varsayılan Relay UDP | Önerilen |
| `41000-41255` | UDP | Oda Bazlı NAT Relay (`WT_RELAY_PORT_COUNT=256`) | **Zorunlu** |
| `8080` | TCP | NyxLauncher Patcher & Duyuru Servisi | Önerilen (IIS yoksa zorunlu) |
| `80` / `443` | TCP | IIS Reverse Proxy (`wtsite` + `fetch.dll`) | Web portalı için |
| `8444` | TCP | Launcher TLS Auth | İsteğe bağlı |

> **Kritik Güvenlik Notu:** PostgreSQL (`5432`), Yönetim Paneli (`8090`), Oyun Introspect (`8091`) ve Web Portalı arka uç (`8095`) portlarını **asla** dış internete açmayın. Bu servisler yalnızca `127.0.0.1` üzerinde dinlemelidir.

---

## 2. PostgreSQL 17 Kurulumu

### Seçenek A: Standart Windows Kurulum Sihirbazı
EnterpriseDB PostgreSQL 17 Windows x64 yükleyicisini kurun. Varsayılan `psql.exe` yolu:
`C:\Program Files\PostgreSQL\17\bin\psql.exe`

### Seçenek B: Taşınabilir (Zip) Paket ile Windows Servisi Kurulumu
VDS üzerinde kurulum sihirbazı olmadan `D:\WolfTeam\pgsql` dizininde çalıştırmak isterseniz:

```powershell
New-Item -ItemType Directory -Force -Path D:\WolfTeam\pgdata, D:\WolfTeam\logs | Out-Null
icacls D:\WolfTeam\pgdata /grant "NT AUTHORITY\NetworkService:(OI)(CI)F" /T
icacls D:\WolfTeam\logs   /grant "NT AUTHORITY\NetworkService:(OI)(CI)F" /T

$pwFile = "$env:TEMP\pg_pw.txt"
Set-Content -Path $pwFile -Value "GUCLU_POSTGRES_SUPER_SIFRESI" -NoNewline -Encoding Ascii
& D:\WolfTeam\pgsql\bin\initdb.exe -D D:\WolfTeam\pgdata -U postgres --encoding=UTF8 --locale=C --pwfile=$pwFile
Remove-Item -Force $pwFile

# PostgreSQL'i Windows Servisi olarak kaydedip başlatın (SSH kapandığında kapanmaması için)
& D:\WolfTeam\pgsql\bin\pg_ctl.exe register -N "postgresql-17" -D "D:\WolfTeam\pgdata"
Start-Service "postgresql-17"
```

---

## 3. Otomatik Kurulum (`deploy-windows.ps1`)

Depoyu sunucuda örneğin `D:\WolfTeam\wolf2016` klasörüne indirdikten sonra Yönetici PowerShell ile tek komutta kurulum yapabilirsiniz:

```powershell
cd D:\WolfTeam\wolf2016

.\scripts\deploy-windows.ps1 `
  -ServerIP "203.0.113.10" `
  -DbPassword "GucluVeritabaniSifresi_2026!" `
  -PgSuperPassword "GUCLU_POSTGRES_SUPER_SIFRESI" `
  -PsqlPath "D:\WolfTeam\pgsql\bin\psql.exe" `
  -NoticeHttpPort 8080 `
  -SiteDomain "wolfteam.example.com" `
  -RegisterScheduledTasks
```

> **İpucu:** Eğer önüne IIS Reverse Proxy koyup 80 portundan `fetch.dll` ve `/softnyx/game/Notice/` sunacaksanız `-NoticeHttpPort 80` parametresini verin.

Betik şunları otomatik olarak yapar:
1. Kök dizindeki `.dat` dosyalarından `catalog/` klasörünü hazırlar.
2. `wolfteam2016` PostgreSQL kullanıcısını, veritabanını ve `pgcrypto` eklentisini oluşturur.
3. `sql/postgres.sql` ve `sql/migrations/010..120` arasındaki 39 migrasyonu sırayla uygular.
4. `market-deployments/` altındaki tüm market katalog paketlerini `wtmarket.exe` ile içeri aktarır.
5. `servernotice/NoticeInfo.txt` ve `NoticeVersion.txt` dosyalarını sunucu IP ve portunuza göre günceller.
6. Rastgele 64 karakterlik `introspect.token` ve yerel `start-game.ps1`, `start-panel.ps1`, `start-site.ps1` dosyalarını üretir.
7. Windows Firewall kurallarını açar ve `-RegisterScheduledTasks` verildiğinde `WolfTeam-2016-Game`, `WolfTeam-2016-Panel`, `WolfTeam-2016-Site` görevlerini başlatır.

---

## 4. Manuel Kurulum Adımları

Otomatik betik yerine adımları tek tek çalıştırmak isterseniz:

1. **Şema ve Migrasyonlar:**
   ```powershell
   $psql = "C:\Program Files\PostgreSQL\17\bin\psql.exe"
   $env:PGPASSWORD = "GucluVeritabaniSifresi_2026!"
   & $psql -h 127.0.0.1 -U wolfteam2016 -d wolfteam2016 -v ON_ERROR_STOP=1 -f .\sql\postgres.sql
   Get-ChildItem .\sql\migrations\*.sql | Sort-Object Name | ForEach-Object {
       & $psql -h 127.0.0.1 -U wolfteam2016 -d wolfteam2016 -v ON_ERROR_STOP=1 -f $_.FullName
   }
   ```
2. **Market Manifestleri:**
   ```powershell
   $env:WT_DATABASE_URL = "postgres://wolfteam2016:GucluVeritabaniSifresi_2026!@127.0.0.1:5432/wolfteam2016?sslmode=disable"
   Get-ChildItem .\market-deployments\applied\*.json, .\market-deployments\*.json | Sort-Object Name | ForEach-Object {
       Get-Content -Raw $_.FullName | .\wtmarket.exe
   }
   ```
3. **Başlatma Betikleri:**
   `scripts/start-game.example.ps1`, `scripts/start-panel.example.ps1` ve `scripts/start-site.example.ps1` dosyalarını depo kök dizinine `start-game.ps1`, `start-panel.ps1`, `start-site.ps1` adıyla kopyalayıp IP ve veritabanı şifrenizi düzenleyin.

---

## 5. IIS Reverse Proxy ve NyxLauncher Yapılandırması

WolfTeam 2016 NyxLauncher istemcisi varsayılan olarak 80 portundan `fetch.dll`, `patches/`, `wolftu-launcher.html` ve `/softnyx/game/Notice/` uç noktalarına istek atar. Aynı alan adında hem web kayıt sitesini (`wtsite.exe` — `8095`) hem de NyxLauncher yama servisini (`wtserver.exe` — `8080`) sunmak için:

1. IIS üzerinde **URL Rewrite 2.1** ve **ARR 3.0** modüllerini kurun.
2. Örnek IIS kurulum betiğini çalıştırın:
   ```powershell
   .\scripts\setup-iis-reverse-proxy.example.ps1 `
     -Domain "wolfteam.example.com" `
     -SiteRoot "C:\HostingSpaces\WolfTeam2016Site" `
     -DownloadsDir "D:\WolfTeam\downloads"
   ```
3. `servernotice/NoticeInfo.txt` ve `servernotice/NoticeVersion.txt` dosyalarının 1. satırına sunucu IP/alan adınızı, 3. satırına `80` yazın.
4. SSL sertifikası için `win-acme` (`wacs.exe`) kullanarak HTTPS bağlamasını ekleyin; `.well-known/acme-challenge` kuralı `web.config` içinde hazır tanımlıdır.

---

## 6. Hesap Yönetimi, GM Yetkisi ve Ekonomi Ayarları

### Komut Satırından Hesap Oluşturma ve Şifre Değiştirme (`wtadmin.exe`)

`wtadmin.exe`, şifreyi komut satırı geçmişinde iz bırakmamak için `WT_ACCOUNT_PASSWORD` ortam değişkeninden okur:

```powershell
$env:WT_DATABASE_URL = "postgres://wolfteam2016:GucluVeritabaniSifresi_2026!@127.0.0.1:5432/wolfteam2016?sslmode=disable"

# Varsayılan admin hesabının şifresini değiştirme (ZORUNLU):
$env:WT_ACCOUNT_PASSWORD = "YeniGucluAdminSifresi!"
.\wtadmin.exe password admin

# Yeni oyuncu hesabı oluşturma:
$env:WT_ACCOUNT_PASSWORD = "OyuncuSifresi123!"
.\wtadmin.exe create oyuncu1
Remove-Item Env:\WT_ACCOUNT_PASSWORD
```

> **Not:** Oyuncular ayrıca `wtsite.exe` web portalı üzerinden kayıt olduklarında hem oyun içi (`bcrypt`) hem de NyxLauncher giriş karma değeri (`nyx_pass_hash`) otomatik oluşturulur.

### Yeni Kayıt Başlangıç Bakiyesini Güncelleme

`116_starter_profile.sql` ile gelen `starter_profile` tablosundan yeni kayıt olan oyuncuların başlangıç Altın / Kurt Parası / Nakit değerlerini ayarlayabilirsiniz:

```sql
UPDATE starter_profile
SET gold = 999999999,
    wc   = 999999999,
    cash = 999999999,
    updated_at = now()
WHERE singleton;
```

### Yönetim Paneline (`wtpanel.exe`) Erişim

`wtpanel.exe` yalnızca `127.0.0.1:8090` üzerinde dinler. Uzak sunucudaki panele kendi bilgisayarınızdan güvenli erişmek için **SSH tüneli** açın:

```bash
ssh -L 8090:127.0.0.1:8090 kullanici@SUNUCU_IP_ADRESI
```

Ardından tarayıcınızda `http://127.0.0.1:8090` adresini açın. İlk kurulumda panelin tek kullanımlık kurulum anahtarı `logs\wolf2016-panel.log` dosyasına yazılır.

---

## 7. Ortam Değişkenleri Referansı

### `wtserver.exe`
| Değişken | Varsayılan / Örnek | Açıklama |
|---|---|---|
| `WT_DATABASE_URL` | `postgres://...` | PostgreSQL 17 bağlantı dizesi |
| `WT_ADVERTISED_IP` / `WT_PUBLIC_IP` | `203.0.113.10` | İstemcilere bildirilen genel IPv4 adresi |
| `WT_PEER_ENDPOINT_MODE` | `2` | `2` = Oda bazlı NAT-dostu UDP relay modu |
| `WT_RELAY_PORT_BASE` / `COUNT` | `41000` / `256` | Oda UDP relay port aralığı (`41000-41255`) |
| `WT_PATCH_ENABLED` / `WT_PATCH_PORT` | `true` / `8080` | NyxLauncher HTTP yama ve duyuru servisi |
| `WT_UNLIMITED_CURRENCY` | `true` | Harcamalarda sınırsız bakiye modu |
| `WT_REQUIRE_LAUNCHER` | `false` | Yalnızca doğrulanmış başlatıcı oturumlarını zorunlu tutar |
| `WT_REQUIRE_DISCORD` | `false` | Hesaplar için Discord eşleşmesini zorunlu tutar |
| `WT_INTROSPECT_PORT` / `TOKEN` | `8091` / `<hex>` | `wtpanel` canlı durum okuma portu ve gizli anahtarı |

### `wtpanel.exe` & `wtsite.exe`
| Değişken | Varsayılan / Örnek | Açıklama |
|---|---|---|
| `WT_ADMIN_LISTEN` | `127.0.0.1:8090` | Yönetim paneli dinleme adresi |
| `WT_LIVE_PUBLIC` | `true` | `/api/canli/ozet` uç noktasını `wtsite` için açar |
| `WT_SITE_LISTEN` | `127.0.0.1:8095` | Oyuncu web portalı dinleme adresi |
| `WT_SITE_OPEN_REGISTRATION` | `true` | Web üzerinden yeni oyuncu kaydını açar/kapatır |
| `WT_SITE_LOADER_URL` | `https://.../wtloader.exe` | Web portalındaki İndir butonunun hedef bağlantısı |

---

## 8. Sık Karşılaşılan Sorunlar ve Çözümleri

- **Kanal listesi geliyor fakat kanala girilmiyor:**
  - `WT_ADVERTISED_IP` ve `WT_PUBLIC_IP` değerlerinin VDS'in gerçek genel IPv4 adresi olduğundan ve `40707` (TCP+UDP) portunun bulut VCN panelinde açık olduğundan emin olun.
  - Tek `wtserver.exe` süreci çalıştırıyorsanız veritabanında yalnızca `port = 40707` olan kanallar `enabled = true` olmalıdır (`deploy-windows.ps1` bunu otomatik ayarlar).
- **Odaya giriliyor ancak maç başlarken oyuncular birbirine bağlanamıyor:**
  - `WT_PEER_ENDPOINT_MODE=2` olmalı ve `40708`, `40710`, `41000-41255` **UDP** port aralığı hem Windows Firewall hem de bulut güvenlik grubunda açık olmalıdır.
- **IIS üzerinden `fetch.dll` çağrıldığında `404.7` (File extension denied) hatası alınıyor:**
  - IIS Request Filtering varsayılan olarak `.dll` uzantılı URL'leri engeller. `scripts/setup-iis-reverse-proxy.example.ps1` içindeki `<location path="fetch.dll">` bloğu bu izni güvenli şekilde yalnızca `fetch.dll` yolu için açar.
