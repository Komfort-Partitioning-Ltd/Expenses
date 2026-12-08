# Hosting Komfort Expenses on a company server with a Cloudflare Tunnel

This moves the live site, **https://komfortexpenses.co.uk**, from Render to a company Windows server.
The app listens only on `127.0.0.1:3000` on the server and is published through a Cloudflare Tunnel:
the server connects *out* to Cloudflare, so no inbound firewall ports are opened.

The web address stays the same, so the Microsoft Entra app registration, `APP_URL`, email links and
the Android app all keep working unchanged. Everyone's Microsoft account links are stored in the
database, so they come across with it.

**Order of work** (each stage can be done on a different day; the live site stays on Render until step 8):

1. Prepare the server · 2. Install the app · 3. Settings · 4. Practice database · 5. Install and check ·
6. Move the domain's DNS to Cloudflare · 7. Practice run on a test address · 8. Switchover · 9. Afterwards

## 1. Prepare the server

- **Ideally a dedicated Windows VM** on its own network segment, rather than a file server: if the app
  were ever compromised, nothing else of value is on that machine. If it must share a server, the app
  still runs under the low-privilege built-in **LOCAL SERVICE** account (not SYSTEM), which can't use the
  server's credentials to reach other network shares.
- **Node.js 22 LTS or newer** (nodejs.org, the Windows installer). Check with `node --version` in a new PowerShell.
- **Git for Windows** (git-scm.com).
- A drive included in the **server backups** for the data folder, e.g. `D:\KomfortExpenses\data`.
  It must not be inside a staff file share: it holds everyone's claims and receipts.
- Optional check that tunnels work from this server: `powershell -ExecutionPolicy Bypass -File deploy\test-tunnel.ps1`.

## 2. Install the app

In an **elevated** PowerShell ("Run as administrator"):

```powershell
git clone https://github.com/Komfort-Partitioning-Ltd/Expenses.git C:\KomfortExpenses\app
cd C:\KomfortExpenses\app
git checkout backup/live-before-entra      # the branch the live site runs
npm ci
npm test
```

If Git refuses with "detected dubious ownership", run the command it suggests
(`git config --global --add safe.directory C:/KomfortExpenses/app`).

## 3. Settings (`.env`)

```powershell
copy .env.example .env
notepad .env
```

| Setting | Value |
|---|---|
| `HOST` / `PORT` | leave as `127.0.0.1` / `3000` |
| `DATA_DIR` | e.g. `D:\KomfortExpenses\data` |
| `JWT_SECRET` | a **new** value: `node -e "console.log(require('crypto').randomBytes(48).toString('base64url'))"`. Everyone signs in again once after the switch. |
| `MICROSOFT_TENANT_ID`, `MICROSOFT_CLIENT_ID`, `MICROSOFT_CLIENT_SECRET` | copy from Render → the service → **Environment** |
| `MICROSOFT_REDIRECT_URI` | `https://komfortexpenses.co.uk/api/auth/microsoft/callback` |
| `APP_URL` | `https://komfortexpenses.co.uk` |
| `GRAPH_*` (or `SMTP_*`) | copy from Render. **Leave empty for the practice run** (step 7) so test actions don't email staff. |
| `ADMIN_LOGIN_ENABLED` | `false` (not needed: accounts are already linked) |

The install script (step 5) restricts `.env` so only administrators and the app can read it: it contains secrets.

## 4. Practice database

1. Download a copy from the live site: sign in at https://komfortexpenses.co.uk as a finance user,
   press F12 → **Console**, paste and press Enter:

   ```js
   fetch('/api/backup',{headers:{Authorization:'Bearer '+localStorage.getItem('exp_token')}})
     .then(r=>{if(!r.ok)throw new Error('Download failed: '+r.status);return r.blob();})
     .then(b=>{const a=document.createElement('a');a.href=URL.createObjectURL(b);
       a.download='komfort-expenses-backup-'+new Date().toISOString().slice(0,10)+'.db';a.click();});
   ```
   (If Chrome warns about pasting, type `allow pasting` first.)
2. Check it's complete (prints only record counts): `node deploy\check-database.js <path to the downloaded file>`
3. Copy it into `DATA_DIR` and **rename it to `expenses-system.db`**.

For now this is a practice copy: at the switchover (step 8) it is replaced with a fresh one.

## 5. Install and check

```powershell
powershell -ExecutionPolicy Bypass -File deploy\install-app-task.ps1 -CheckOnly   # checks only, changes nothing
powershell -ExecutionPolicy Bypass -File deploy\install-app-task.ps1              # elevated
```

The script checks Node, the settings and the database; locks down `.env` and `DATA_DIR` (administrators
and the app only); and registers a **KomfortExpenses** scheduled task that starts the app at boot as
LOCAL SERVICE and restarts it if it stops. It finishes by confirming the app answers on
`http://127.0.0.1:3000`. Logs: `C:\KomfortExpenses\app\logs\server.log` (rotated at 10 MB).
Re-run it any time you change `.env`.

Microsoft sign-in won't complete at `http://127.0.0.1:3000` (Microsoft sends you back to the public
address); that's tested in step 7.

## 6. Move the domain's DNS to Cloudflare (no downtime)

The domain stays registered at 123-reg; only its DNS moves. komfortexpenses.co.uk is used only by this
app, so nothing else is affected.

1. Create a free Cloudflare account → **Add a domain** → `komfortexpenses.co.uk` → Free plan.
2. Cloudflare copies the existing DNS records. Compare them with 123-reg's DNS page and add anything
   missing. Set the record(s) pointing at Render (`@`, and `www` if used) to **DNS only** (grey cloud)
   so the live site carries on exactly as now.
3. In 123-reg → the domain → **Nameservers**, replace them with the two Cloudflare gives you.
4. Wait until Cloudflare shows the domain as **Active** (usually within a few hours). The site stays on
   Render throughout.

## 7. Practice run on a test address

1. **Create the tunnel:** Cloudflare dashboard → **Zero Trust** → **Networks → Tunnels** → **Create a
   tunnel** → Cloudflared → name it `komfort-expenses` → choose Windows, and run the
   `cloudflared.exe service install <token>` command it shows in an elevated PowerShell on the server.
   (Install `cloudflared` first with `winget install --id Cloudflare.cloudflared`, or the MSI from
   Cloudflare.) The tunnel shows as **Healthy**. Treat the token like a password.
2. In the tunnel → **Public hostnames** → add `test.komfortexpenses.co.uk` → service **HTTP** →
   `127.0.0.1:3000`.
3. In **Entra** → App registrations → the Expenses app → **Authentication** → add the redirect URI
   `https://test.komfortexpenses.co.uk/api/auth/microsoft/callback`.
4. In `.env`, set `APP_URL=https://test.komfortexpenses.co.uk` and
   `MICROSOFT_REDIRECT_URI=https://test.komfortexpenses.co.uk/api/auth/microsoft/callback`
   (keep `GRAPH_*` empty), then re-run `deploy\install-app-task.ps1`.
5. Open https://test.komfortexpenses.co.uk, sign in with Microsoft, and look around: dashboard, a claim,
   a receipt, the reports. Anything you change here is thrown away at the switchover.

## 8. Switchover

Pick a quiet time and tell staff the site will be unavailable for about 15 minutes.

1. **On the server, stop the app:** `powershell -ExecutionPolicy Bypass -File deploy\stop-app.ps1`
2. **Final download** from the live (Render) site, exactly as in step 4, and check it with
   `node deploy\check-database.js`. From now on, nothing should be entered on the Render site.
3. Replace `DATA_DIR\expenses-system.db` with it (renamed to `expenses-system.db`). Delete the practice
   backups in `DATA_DIR\backups` so they can't be confused with real ones.
4. In `.env`: set `APP_URL` and `MICROSOFT_REDIRECT_URI` back to `https://komfortexpenses.co.uk/...` and
   fill in `GRAPH_*` (or `SMTP_*`). Re-run `deploy\install-app-task.ps1`.
5. **In Cloudflare → DNS:** delete the record(s) pointing at Render for `komfortexpenses.co.uk`
   (and `www` if used).
6. **In the tunnel → Public hostnames:** add `komfortexpenses.co.uk` (and `www` if used) →
   **HTTP** → `127.0.0.1:3000`. Remove the `test` hostname.
7. Check: open https://komfortexpenses.co.uk (a private window avoids cached sessions), sign in with
   Microsoft, open a claim, send a test email from Settings, and try the Android app.
8. **Render:** suspend the service (don't delete it yet: its disk is your rollback copy) and turn off
   its auto-deploy from GitHub.
9. In Entra, remove the `test.` redirect URI.

**Rolling back:** stop the app on the server, add the Render DNS record back in Cloudflare (DNS only),
resume the Render service. Anything entered on the server since the switchover is not on Render: copy
the server's `expenses-system.db` back over Render's (Render Shell) if needed.

## 9. Afterwards

- **Updates:** push to the `backup/live-before-entra` branch on GitHub, then on the server (elevated):
  `powershell -ExecutionPolicy Bypass -File deploy\update-app.ps1`. It shows what's new, takes the site
  offline for a minute or two, updates, runs the tests, and goes back to the previous version by itself
  if anything fails.
- **Backups:** the app keeps dated snapshots in `DATA_DIR\backups` (`BACKUP_KEEP` in `.env`, default 14).
  The server is now the only copy, so `DATA_DIR` must be in the server backups, including off-site.
- **Keep software updated:** Windows Updates; Node (new LTS releases); `cloudflared`
  (`winget upgrade Cloudflare.cloudflared`, then `Restart-Service cloudflared`).
- **Stopping/starting:** `deploy\stop-app.ps1` stops the app (and the tunnel); `Start-ScheduledTask KomfortExpenses`
  and `Start-Service cloudflared` start them again.
- **Client IPs:** the server trusts `X-Forwarded-For` only from loopback (cloudflared), so rate limits
  apply per visitor. Override with `TRUST_PROXY` only if your set-up differs.
- **Optional extra gate:** Cloudflare Access can require a Microsoft sign-in before anyone reaches the
  site at all. The app already requires Microsoft sign-in, and Access complicates the Android app, so
  only add it if you want defence in depth for the website.

### Files in `deploy\`

| File | What it does |
|---|---|
| `install-app-task.ps1` | Checks the set-up, locks down files, installs/restarts the scheduled task (`-CheckOnly` to only check) |
| `run-server.ps1` | Run by the task: keeps Node running and writes the rotated log |
| `stop-app.ps1` | Stops the tunnel and the app after letting it save |
| `update-app.ps1` | Pulls the latest code, tests it, and rolls back on failure |
| `check-database.js` | Confirms a database file is complete; prints record counts only |
| `test-tunnel.ps1` | Checks a tunnel can run from this server, using a temporary dummy page |
| `cloudflared-config.example.yml` | Only if you manage the tunnel with a config file instead of the dashboard token |
