# AetherCloud Billing

This folder contains a separate Paymenter deployment installer and AetherPanel extensions. Paymenter runs on PHP 8.3, PHP-FPM, MariaDB, Redis, and Nginx; it is not part of the Node.js/PM2 homepage or panel process.

## Install on the VPS

1. Point a billing hostname such as `billing.example.com` to the VPS and allow inbound ports 80 and 443.
2. Either install the homepage from option **3** and Billing from option **4** in the combined `installer-main/install.sh` menu, or run this installer as root from the billing project folder:

   ```bash
   sudo bash install.sh
   ```

   It asks for the billing domain, AetherPanel URL, certificate email, optional UPI ID/QR, each coin's network/address, and manual crypto quote rates. An optional first argument selects the separate install directory; the default is `/var/www/aethercloud-billing`.
   The combined installer downloads `paymenter.zip` and `install.sh` from the Billing repository. Before installing packages, it validates the Paymenter setup script and all AetherPanel extensions inside the archive.
3. Finish the initial Paymenter site/admin setup when prompted. The installer configures a dedicated MariaDB database, Nginx site, TLS, cron scheduler, and queue worker. It never removes the Nginx default site or overwrites a non-empty install directory.
4. The installer writes `PAYMENTER_URL` and `PAYMENTER_SHARED_SECRET` into the AetherPanel `.env`, and writes the signed plan-sync URL/secret plus the public panel URL into the homepage `.env` when those installs are present. If the homepage database is initialized, it also sets its checkout URL and restarts its PM2 process. The Panel Admin → Billing Setup page can also store the Paymenter URL and shared secret; the secret is encrypted at rest using a local key file. Restart the panel after changing environment variables.
5. The installer creates/enables the **AetherPanel Integration**, **AetherPanel Server Provisioner**, and **Manual UPI / Crypto** extensions with the values entered during setup. Review and change these values later in Paymenter Admin → Extensions as needed.
6. Confirm Website Admin → Branding points to `https://billing.your-domain`. In Website Admin → Plans, use **Sync plans to Billing** once. Later plan additions, edits, deactivations, and deletions sync when saved. Sync failures are shown in the admin notice.

Do not post the generated integration secret in chat or commit it to source control. Keep `source/.billing-secret-key` alongside the panel database and include it in secure backups; losing it means the saved secret must be entered again. If the homepage is installed after Billing, set `PAYMENTER_SYNC_URL=https://billing.example.com/extensions/aetherpanel/plans/sync` and the same secret in its `.env`. If the panel was not found during Billing installation, configure the URL and secret in Panel Admin → Billing Setup or set `PAYMENTER_URL` and `PAYMENTER_SHARED_SECRET` in the panel `.env`.

## Purchase and delivery

1. A customer selects a Bot or Minecraft plan on the homepage. Purchase goes to AetherPanel, requires the customer to log in, then redirects to Paymenter with a short-lived signed account-link token.
2. The signed token is consumed once and links the authenticated Paymenter account to that existing AetherPanel user. Email matching is not used.
3. The customer selects the billing period and creates an invoice in Paymenter.
4. The customer follows the UPI or native-chain payment instructions. Payments are **manual only**: no UPI polling, blockchain monitoring, automatic confirmations, or payment gateway is included.
5. In Paymenter Admin → Invoices, an administrator opens the invoice, matches the transfer against the invoice number, exact amount, currency/network and receiving account, then marks that invoice paid. The manual gateway does not detect or verify payments automatically. The server extension checks that the service is active and its latest invoice is paid, then sends a timestamped HMAC-signed request to AetherPanel.
6. AetherPanel validates the signature, linked user, resource limits, node capacity, Minecraft port allocation, and Paymenter service ID. The unique service ID makes repeated provisioning calls idempotent.

In Paymenter Admin → Extensions → Manual UPI / Crypto, administrators can independently enable or disable UPI, BTC, LTC, and SOL. Only enabled methods with a configured receiving detail appear to customers. Each coin's network label, address, and manual quote rate are configurable; funds sent on another network may be unrecoverable. If the invoice currency differs from the crypto quote currency, checkout asks the customer to contact billing support for an exact amount rather than guessing a conversion.

UPI accepts INR. If offering UPI, make the website plan currency and Paymenter invoice currency INR, and ensure INR is configured in Paymenter before plan synchronization. The extension does not convert currencies.

## Plan snapshots and server lifecycle

Every changed website plan creates a new Paymenter product version and disables the old version for new purchases. Existing Paymenter invoices/services retain their historical product and price; editing or deleting a homepage plan does not rewrite existing invoices or remove existing servers.

Bot products currently provision Node.js runtimes. Minecraft products currently provision Paper servers. RAM, CPU, and storage must be specified in Website Admin in recognizable units (for example `2 GB`, `2 vCPU`, `20 GB SSD`); an active priced plan without valid resource values is rejected during sync rather than being provisioned with guessed limits. Node capacity and available port ranges are checked at purchase time.

When a Paymenter service is suspended, its panel server is stopped. Termination also stops the server but intentionally keeps its files on the node for administrator review; it does not automatically erase customer data.

Use the sample prices only for testing. Before accepting live orders, verify DNS/TLS, create and test a Paymenter admin, configure the receiving wallets/UPI details and rates, ensure the account has an online node with sufficient capacity, and test the complete invoice → manual confirmation → server delivery flow.
