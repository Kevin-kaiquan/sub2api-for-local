# sub2api-for-local

<div align="center">

**一鍵在本地安裝、配置並運行 Sub2API 的輔助工具（Windows）**
**A one-click helper to install, configure and run Sub2API locally (Windows)**

<br>

**Choose your language · 選擇語言**

<a href="#english"><img src="https://img.shields.io/badge/%F0%9F%87%AC%F0%9F%87%A7%20English-Click%20here-2563EB?style=for-the-badge" alt="Read in English"></a>
&nbsp;
<a href="#中文"><img src="https://img.shields.io/badge/%F0%9F%87%A8%F0%9F%87%B3%20%E4%B8%AD%E6%96%87-%E9%BB%9E%E6%93%8A%E9%80%B2%E5%85%A5-DC2626?style=for-the-badge" alt="閱讀中文"></a>

</div>

> [!IMPORTANT]
> This repository is an **unofficial** installer/helper. It is **not** affiliated with,
> endorsed by, or maintained by the Sub2API authors. It does not contain any Sub2API
> source code or binaries — it clones the official repository and downloads official
> release binaries at run time.
>
> 本倉庫是**非官方**的安裝輔助工具，**與 Sub2API 官方沒有任何隸屬或背書關係**。
> 本倉庫**不包含** Sub2API 的任何源代碼或可執行檔，僅在運行時從官方倉庫克隆源碼、
> 從官方 Release 下載可執行檔。

---

## English

### What this does

`sub2api-for-local` wraps the whole "get it running on my own PC" flow into a single
interactive PowerShell script. It targets non-technical users ("小白"). Given two answers
— **where to install** and **your VPN subscription link** — it will:

1. Check prerequisites (Git, Python, PyYAML).
2. Clone the official Sub2API source from GitHub.
3. Download the matching official `sub2api.exe` release and **verify its SHA-256 checksum**.
4. Provision a self-contained PostgreSQL + Redis + Mihomo runtime.
5. Parse your **VPN subscription link** into a local Mihomo proxy and route all of
   Sub2API's outbound traffic through it.
6. Generate local secrets/credentials and start the whole stack.

It talks to two external projects, both downloaded at run time and neither redistributed here:

- **Sub2API** — the app itself · https://github.com/Wei-Shaw/sub2api (LGPL-3.0)
- **Mihomo** — the proxy core used to consume subscription links · https://github.com/MetaCubeX/mihomo

### Prerequisites

Install these first (the script checks for them and stops with a link if missing):

| Tool | Why | Get it |
|------|-----|--------|
| Git for Windows | clone the source | https://git-scm.com/download/win |
| Python 3 | parse the subscription link | https://www.python.org/downloads/ |
| PowerShell 5.1+ | run the scripts | ships with Windows |

PyYAML is installed automatically if missing.

> **PostgreSQL / Redis runtimes:** the script provisions these by copying from an existing
> runtime folder if you point `-RuntimeSource` at one, otherwise you must download the
> Windows binaries yourself (see [Runtime binaries](#runtime-binaries) below). They are
> **not** bundled in this repository because of their size.

### Step-by-step

1. **Download this repo**
   ```powershell
   git clone https://github.com/Kevin-kaiquan/sub2api-for-local.git
   cd sub2api-for-local
   ```

2. **Allow scripts to run in this window** (session-only, safe)
   ```powershell
   Set-ExecutionPolicy -Scope Process Bypass
   ```

3. **Run the installer**
   ```powershell
   .\install-sub2api.ps1
   ```

4. **Answer the two questions**
   - `Enter the folder to install Sub2API into` → type any folder, e.g. `E:\sub2api-local`
     (press Enter to accept the default).
   - `Subscription link` → paste the same link you use in v2rayN / Clash / Mihomo.
     It can be an `https://…` link, a base64 blob, or a path to a Clash `.yaml` file.

5. **Done.** When it finishes it prints your local URLs and credentials file:
   - Admin UI: `http://127.0.0.1:18080`
   - API base URL: `http://127.0.0.1:18080/v1`
   - Credentials: `<install>\config\credentials.txt`

### Everyday use

From your install folder:

```powershell
.\Sub2API-Control.ps1     # interactive menu: start / stop / restart / status / open / update / quota
```

Or individually:

```powershell
.\start-mihomo-proxy.ps1  # start the subscription proxy
.\start-sub2api.ps1       # start PostgreSQL + Redis + the app
.\stop-sub2api.ps1        # stop the stack
.\status-sub2api.ps1      # show listening ports + credentials
.\update-sub2api.ps1      # update sub2api.exe to the latest official release
```

### Non-interactive install

```powershell
.\install-sub2api.ps1 `
  -InstallDir "E:\sub2api-local" `
  -Subscription "https://your-provider.example/sub?token=..." `
  -RuntimeSource "E:\existing-runtime-folder" `
  -ProxyPort 17890
```

`-SkipStart` provisions everything without launching it.

### Runtime binaries

If you don't have an existing runtime to copy from, download these and extract so the
layout matches, then re-run:

- PostgreSQL Windows binaries → `<install>\runtime\postgresql-17.5\pgsql\bin\postgres.exe`
  (https://www.enterprisedb.com/download-postgresql-binaries)
- Redis for Windows → `<install>\runtime\redis-8.8.0\redis-server.exe`
- Mihomo is downloaded automatically from its official releases if not found locally.

### How the subscription parsing works

`tools/build_mihomo_from_subscription.py` recognizes three input styles automatically:

- **Clash / Mihomo YAML** (has a top-level `proxies:` list) → nodes are embedded directly,
  grouped into a `url-test` group named `SUB2API`.
- **Remote https subscription link** → wired in via Mihomo's native `proxy-providers`, so
  Mihomo fetches and refreshes it on a schedule.
- **base64 node list** (`vless://`, `vmess://`, `trojan://`, `ss://`, `hysteria2://`, …) →
  decoded and served through a local Mihomo provider file.

Sub2API then uses `HTTP_PROXY / HTTPS_PROXY / ALL_PROXY = http://127.0.0.1:17890`.

### Security notes

- Your subscription link is saved to `<install>\config\subscription.json`. **It is personal —
  do not commit or share it.** This repo's `.gitignore` excludes `config/`, `data/`,
  `runtime/`, `downloads/`, `logs/`, `run/` and the secrets files, so running the installer
  in-place will not leak them.
- The admin password and other secrets are generated locally on first start and written to
  `<install>\config\credentials.txt` and `local-secrets.ps1`. Keep them private.
- Sub2API's local service still needs provider/account configuration in the admin UI before
  `/v1` can serve requests. **Do not put third-party or unknown-account credentials into it.**

### ⚠️ Legal / disclaimer

- Using Sub2API may violate the terms of service of upstream providers (e.g. Anthropic).
  Read the relevant ToS first; all resulting risk is yours.
- Use only in compliance with the laws and regulations of your country/region. Do not use it
  for any unlawful purpose.
- This helper and Sub2API are provided for technical study and research only, with no
  warranty. The author of this repository is not liable for any account bans, service
  interruptions, data loss, or any direct/indirect damages arising from its use.
- No commercial authorization is granted or implied.

See [NOTICE](NOTICE) for third-party attributions and [LICENSE](LICENSE) for this repo's terms.

---

## 中文

### 這是什麼

`sub2api-for-local` 把「在自己電腦上把 Sub2API 跑起來」的整個流程包成**一個互動式
PowerShell 腳本**，面向**小白**用戶。你只要回答兩個問題 —— **裝在哪裡** 和
**你的 VPN 訂閱鏈接** —— 它就會自動：

1. 檢查前置環境（Git、Python、PyYAML）。
2. 從 GitHub 克隆 Sub2API 官方源碼。
3. 下載對應版本的官方 `sub2api.exe`，並**校驗 SHA-256 哈希**。
4. 佈署自帶的 PostgreSQL + Redis + Mihomo 運行環境。
5. 把你的 **VPN 訂閱鏈接**解析成本地 Mihomo 代理，讓 Sub2API 所有對外流量都走它。
6. 生成本地密鑰/帳密，並啟動整套服務。

它用到兩個外部項目，二者都在運行時下載、**本倉庫均不轉載**：

- **Sub2API** —— 應用本體 · https://github.com/Wei-Shaw/sub2api （LGPL-3.0）
- **Mihomo** —— 用來消費訂閱鏈接的代理核心 · https://github.com/MetaCubeX/mihomo

### 前置環境

先裝好以下工具（腳本會檢查，缺了會給出下載鏈接並停止）：

| 工具 | 作用 | 下載 |
|------|------|------|
| Git for Windows | 克隆源碼 | https://git-scm.com/download/win |
| Python 3 | 解析訂閱鏈接 | https://www.python.org/downloads/ |
| PowerShell 5.1+ | 運行腳本 | Windows 自帶 |

PyYAML 若缺失會自動安裝。

> **PostgreSQL / Redis 運行環境：** 腳本會從你用 `-RuntimeSource` 指定的現有運行目錄複製；
> 若沒有，你需要自己下載 Windows 版二進制（見下方 [運行環境二進制](#運行環境二進制)）。
> 因體積過大，本倉庫**不打包**這些文件。

### 一步一步使用

1. **下載本倉庫**
   ```powershell
   git clone https://github.com/Kevin-kaiquan/sub2api-for-local.git
   cd sub2api-for-local
   ```

2. **在當前窗口允許運行腳本**（僅本次會話，安全）
   ```powershell
   Set-ExecutionPolicy -Scope Process Bypass
   ```

3. **運行安裝腳本**
   ```powershell
   .\install-sub2api.ps1
   ```

4. **回答兩個問題**
   - `Enter the folder to install Sub2API into`（裝到哪個文件夾）→ 輸入任意文件夾，
     例如 `E:\sub2api-local`（直接回車用默認值）。
   - `Subscription link`（訂閱鏈接）→ 貼上你在 v2rayN / Clash / Mihomo 裡用的那條鏈接。
     可以是 `https://…` 鏈接、base64 字符串，或一個 Clash `.yaml` 文件的路徑。

5. **完成。** 結束時會打印本地地址與帳密文件位置：
   - 管理後台：`http://127.0.0.1:18080`
   - API 地址：`http://127.0.0.1:18080/v1`
   - 帳密文件：`<安裝目錄>\config\credentials.txt`

### 日常使用

在安裝目錄下：

```powershell
.\Sub2API-Control.ps1     # 互動菜單：啟動 / 停止 / 重啟 / 狀態 / 打開後台 / 更新 / 查用量
```

或單獨執行：

```powershell
.\start-mihomo-proxy.ps1  # 啟動訂閱代理
.\start-sub2api.ps1       # 啟動 PostgreSQL + Redis + 應用
.\stop-sub2api.ps1        # 停止整套服務
.\status-sub2api.ps1      # 查看監聽端口與帳密
.\update-sub2api.ps1      # 把 sub2api.exe 更新到最新官方版本
```

### 非互動安裝

```powershell
.\install-sub2api.ps1 `
  -InstallDir "E:\sub2api-local" `
  -Subscription "https://你的機場.example/sub?token=..." `
  -RuntimeSource "E:\已有的運行環境目錄" `
  -ProxyPort 17890
```

加 `-SkipStart` 只佈署不啟動。

### 運行環境二進制

若沒有可複製的現成運行環境，請下載以下文件並解壓到對應位置後重跑：

- PostgreSQL Windows 二進制 → `<安裝目錄>\runtime\postgresql-17.5\pgsql\bin\postgres.exe`
  （https://www.enterprisedb.com/download-postgresql-binaries）
- Redis for Windows → `<安裝目錄>\runtime\redis-8.8.0\redis-server.exe`
- Mihomo 若本地找不到，腳本會自動從官方 Release 下載。

### 訂閱解析原理

`tools/build_mihomo_from_subscription.py` 會自動識別三種輸入：

- **Clash / Mihomo YAML**（含頂層 `proxies:` 列表）→ 節點直接嵌入，組成名為 `SUB2API`
  的 `url-test` 節點組。
- **遠程 https 訂閱鏈接** → 通過 Mihomo 原生 `proxy-providers` 接入，由 Mihomo 定時
  自動抓取與更新。
- **base64 節點清單**（`vless://`、`vmess://`、`trojan://`、`ss://`、`hysteria2://` …）
  → 解碼後寫入本地 Mihomo provider 文件供其讀取。

之後 Sub2API 使用 `HTTP_PROXY / HTTPS_PROXY / ALL_PROXY = http://127.0.0.1:17890`。

### 安全提示

- 你的訂閱鏈接會保存到 `<安裝目錄>\config\subscription.json`。**這是私人信息，切勿提交或外傳。**
  本倉庫的 `.gitignore` 已排除 `config/`、`data/`、`runtime/`、`downloads/`、`logs/`、`run/`
  及密鑰文件，因此就地運行安裝腳本不會洩露它們。
- 管理員密碼等密鑰在首次啟動時本地生成，寫入 `<安裝目錄>\config\credentials.txt` 與
  `local-secrets.ps1`，請妥善保管。
- Sub2API 本地服務在 `/v1` 能對外服務前，仍需你在管理後台自行配置供應商/帳號。
  **請勿把第三方或來歷不明的帳號憑證放進去。**

### ⚠️ 法律聲明 / 免責

- 使用 Sub2API 可能違反上游服務商（如 Anthropic）的服務條款。請先仔細閱讀相關 ToS，
  由此產生的一切風險由你自行承擔。
- 請在符合你所在國家/地區法律法規的前提下使用，嚴禁用於任何違法違規用途。
- 本輔助工具與 Sub2API 僅供技術學習與研究使用，不提供任何擔保。本倉庫作者不對因使用
  本工具導致的帳號封禁、服務中斷、數據丟失或任何直接/間接損失承擔責任。
- 未授予、也不暗示任何商業授權。

第三方致謝見 [NOTICE](NOTICE)，本倉庫授權條款見 [LICENSE](LICENSE)。

---

## 🙏 致謝 / Acknowledgements

This project would not exist without the excellent work of:

- **[Sub2API](https://github.com/Wei-Shaw/sub2api)** by Wei-Shaw and contributors — the AI
  API gateway this helper installs and configures. Licensed under LGPL-3.0. All credit for the
  application itself goes to its authors. 感謝 Sub2API 官方項目及其貢獻者，本工具只是圍繞它
  做的本地安裝輔助。
- **[Mihomo](https://github.com/MetaCubeX/mihomo)** by MetaCubeX — the proxy core used to turn
  a subscription link into a local proxy.

Please support and star the upstream projects. 請多多支持並 star 上游項目。
