<div align="center" dir="rtl">

# XProtocol

**پنل مدیریت چندپروتکلی VPN در قالب یک تک‌فایل باینری استاتیک لینوکس.**

[English](README.md) · فارسی

</div>

---

## نصب سریع

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/PouryaDe/XProtocol/main/install.sh)
```

نصب خودکار (غیرتعاملی) با پورت دلخواه:

```bash
curl -fsSL https://raw.githubusercontent.com/PouryaDe/XProtocol/main/install.sh | sudo bash -s -- --port 2053 -y
```

فایل‌های باینری آماده برای معماری‌های `linux/amd64` و `linux/arm64` به همراه فایل `SHA256SUMS` در بخش [Releases](https://github.com/PouryaDe/XProtocol/releases) منتشر شده‌اند.

## ویژگی‌های اصلی

- **تک‌فایل باینری استاتیک:** بدون نیاز به پیش‌نیازهای سنگین اجرا؛ رابط وب داخلی و دیتابیس SQLite WAL درون باینری.
- **پشتیبانی از ۸ پروتکل:** OpenVPN، WireGuard (با پشتیبانی از AmneziaWG)، OpenConnect (`ocserv`)، IKEv2، L2TP/IPsec، Xray-core (`VLESS`/`VMess`/`Trojan`/`Shadowsocks`/`Hysteria 2`)، پروکسی MTProto و SmartDNS.
- **بدون محدودیت تعداد کلاینت یا نود:** مدیریت نامحدود کاربران، نودهای راه‌دور، گروه‌ها، قالب‌ها و نمایندگان (Admin/Roles + Wallet).
- **مسیریابی خروجی (Egress & Routing):** هدایت ترافیک از طریق Cloudflare WARP، Psiphon، NordVPN یا پروکسی‌های بالادستی (SOCKS5/HTTP) بر اساس دامنه، پورت یا IP.
- **پورتال اشتراک ۶ تمه دوزبانه (فارسی/انگلیسی):** شامل تم‌های `Night`، `Aurora`، `Pop`، `Ticket`، `Orbit` و `Mono` با پشتیبانی کامل از راست‌به‌چپ (`RTL`).
- **ساختار افزونه‌پذیر:** دارای رجیستری ماژولار پلاگین‌ها و ابزار داخلی عیب‌یابی شبکه (تست TCP، استعلام DNS و وضعیت رابط‌های سرور).

## مدیریت از طریق ترمینال

پس از نصب، با دستور زیر منوی مدیریت باز می‌شود:

```bash
xprotocol-manage
```

دستورات پرکاربرد:

```bash
xprotocol-manage status      # مشاهده وضعیت سرویس و پورت‌ها
xprotocol-manage info        # نمایش آدرس ورود پنل و لینک ساب
xprotocol-manage update      # به‌روزرسانی خودکار از GitHub Releases
xprotocol-manage backup      # تهیه بکاپ کامل
xprotocol-manage uninstall   # حذف سرویس و پاک‌سازی
```
