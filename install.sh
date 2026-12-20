#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

DEFAULT_INSTALL_DIR="/var/www/aethercloud-billing"
DEFAULT_PANEL_DIR="/var/www/panel"
DEFAULT_HOMEPAGE_DIR="/var/www/aethercloud-homepage"
PAYMENTER_RELEASE="https://github.com/paymenter/paymenter/releases/latest/download/paymenter.tar.gz"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
SOURCE_DIR="${BILLING_SOURCE_DIR:-$SCRIPT_DIR}"
PAYMENTER_SOURCE_DIR=""
WORK_DIR=""

fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
cleanup() { [[ -z "$WORK_DIR" || ! -d "$WORK_DIR" ]] || rm -rf -- "$WORK_DIR"; }
trap cleanup EXIT

[[ -d "$SOURCE_DIR" ]] || fail "Billing source directory does not exist: $SOURCE_DIR"
SOURCE_DIR="$(cd -- "$SOURCE_DIR" && pwd -P)"
if [[ -f "$SOURCE_DIR/configure.php" && -d "$SOURCE_DIR/extensions" ]]; then
    PAYMENTER_SOURCE_DIR="$SOURCE_DIR"
elif [[ -f "$SOURCE_DIR/paymenter/configure.php" && -d "$SOURCE_DIR/paymenter/extensions" ]]; then
    PAYMENTER_SOURCE_DIR="$SOURCE_DIR/paymenter"
else
    fail "Paymenter source must contain configure.php and extensions/ at its root."
fi

ask() {
    local name="$1" prompt="$2" default="$3" answer="${!name:-}"
    if [[ -n "$answer" ]]; then printf '%s' "$answer"; return; fi
    if [[ -r /dev/tty && -w /dev/tty ]]; then
        printf '%s [%s]: ' "$prompt" "$default" >/dev/tty
        IFS= read -r answer </dev/tty || true
    else
        answer="$default"
        printf '%s=%s\n' "$prompt" "$answer" >&2
    fi
    printf '%s' "${answer:-$default}"
}

update_env() {
    local file="$1" key="$2" value="$3" temp
    [[ ! -L "$file" ]] || fail "Refusing to edit a symbolic-link environment file: $file"
    mkdir -p "$(dirname "$file")"
    touch "$file"
    temp="$(mktemp)"
    awk -v key="$key" -v value="$value" '
        BEGIN { found = 0 }
        index($0, key "=") == 1 { print key "=" value; found = 1; next }
        { print }
        END { if (!found) print key "=" value }
    ' "$file" >"$temp"
    cat "$temp" >"$file"
    rm -f -- "$temp"
    chmod 600 "$file"
}

if [[ "$EUID" -ne 0 ]]; then fail "Run as root, for example: sudo bash install.sh"; fi
for required in \
    extensions/Others/AetherPanel/AetherPanel.php \
    extensions/Servers/AetherPanelServer/AetherPanelServer.php \
    extensions/Gateways/ManualCryptoUPI/ManualCryptoUPI.php; do
    [[ -s "$PAYMENTER_SOURCE_DIR/$required" ]] || fail "Paymenter source is incomplete; missing $required."
done
[[ -f /etc/os-release ]] || fail "Cannot identify the operating system."
# shellcheck disable=SC1091
source /etc/os-release
[[ "${ID:-}" == "ubuntu" || "${ID:-}" == "debian" ]] || fail "Debian or Ubuntu is required."
command -v apt-get >/dev/null 2>&1 || fail "apt-get is required."

BILLING_DOMAIN="$(ask BILLING_DOMAIN "Billing domain (DNS must point to this server)" "billing.example.com")"
BILLING_DOMAIN="${BILLING_DOMAIN,,}"
[[ "$BILLING_DOMAIN" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || fail "Enter a valid billing hostname."
INSTALL_DIR="$(realpath -m -- "${1:-${BILLING_INSTALL_DIR:-$DEFAULT_INSTALL_DIR}}")"
PANEL_DIR="$(realpath -m -- "${PANEL_INSTALL_DIR:-$DEFAULT_PANEL_DIR}")"
HOMEPAGE_DIR="$(realpath -m -- "${HOMEPAGE_INSTALL_DIR:-$DEFAULT_HOMEPAGE_DIR}")"
PANEL_URL="$(ask PANEL_URL "Public AetherPanel URL" "https://panel.example.com")"
[[ "$PANEL_URL" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?/?$ ]] || fail "Enter the public AetherPanel HTTPS domain without a path."
PANEL_URL="${PANEL_URL%/}"
ADMIN_EMAIL="$(ask BILLING_ADMIN_EMAIL "Billing administrator email for TLS certificate" "admin@$BILLING_DOMAIN")"
[[ "$ADMIN_EMAIL" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]] || fail "Enter a valid administrator email."
UPI_ID="$(ask AETHER_UPI_ID "UPI ID / VPA (optional)" "")"
UPI_QR_URL="$(ask AETHER_UPI_QR_URL "UPI QR image HTTPS URL (optional)" "")"
if [[ -n "$UPI_QR_URL" && ! "$UPI_QR_URL" =~ ^https://[^[:space:]]+$ ]]; then fail "UPI QR image URL must use HTTPS."; fi
BTC_NETWORK="$(ask AETHER_BTC_NETWORK "Bitcoin network label (optional)" "Bitcoin mainnet")"
BTC_ADDRESS="$(ask AETHER_BTC_ADDRESS "Bitcoin receiving address (optional)" "")"
LTC_NETWORK="$(ask AETHER_LTC_NETWORK "Litecoin network label (optional)" "Litecoin mainnet")"
LTC_ADDRESS="$(ask AETHER_LTC_ADDRESS "Litecoin receiving address (optional)" "")"
SOL_NETWORK="$(ask AETHER_SOL_NETWORK "Solana network label (optional)" "Solana mainnet")"
SOL_ADDRESS="$(ask AETHER_SOL_ADDRESS "Solana receiving address (optional)" "")"
CRYPTO_QUOTE_CURRENCY="$(ask AETHER_CRYPTO_QUOTE_CURRENCY "Currency for manual crypto quotes" "INR")"
CRYPTO_QUOTE_CURRENCY="${CRYPTO_QUOTE_CURRENCY^^}"
[[ "$CRYPTO_QUOTE_CURRENCY" =~ ^[A-Z]{3}$ ]] || fail "Crypto quote currency must be a three-letter ISO code."
BTC_RATE="$(ask AETHER_BTC_RATE "Manual quote: 1 BTC in $CRYPTO_QUOTE_CURRENCY (optional)" "")"
LTC_RATE="$(ask AETHER_LTC_RATE "Manual quote: 1 LTC in $CRYPTO_QUOTE_CURRENCY (optional)" "")"
SOL_RATE="$(ask AETHER_SOL_RATE "Manual quote: 1 SOL in $CRYPTO_QUOTE_CURRENCY (optional)" "")"
for rate in "$BTC_RATE" "$LTC_RATE" "$SOL_RATE"; do
    if [[ -n "$rate" ]]; then
        [[ "$rate" =~ ^[0-9]+([.][0-9]{1,8})?$ ]] || fail "Manual crypto rates must be positive numbers."
        awk -v rate="$rate" 'BEGIN { exit !(rate > 0) }' || fail "Manual crypto rates must be greater than zero."
    fi
done

[[ "$INSTALL_DIR" != "/" ]] || fail "The billing application cannot be installed at the filesystem root."
[[ "$INSTALL_DIR" != "$PANEL_DIR" && "$INSTALL_DIR" != "$HOMEPAGE_DIR" ]] || fail "Billing must use its own installation directory."
case "$INSTALL_DIR/" in "$PANEL_DIR/"*|"$HOMEPAGE_DIR/"*) fail "Billing must use its own installation directory." ;; esac
[[ "$INSTALL_DIR" != *[[:space:]]* ]] || fail "Use an installation path without whitespace."
[[ ! -e "$INSTALL_DIR" ]] || {
    if [[ -n "$(find "$INSTALL_DIR" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
        fail "The billing install directory is not empty. Refusing to overwrite an existing application."
    fi
}
NGINX_SITE="/etc/nginx/sites-available/aethercloud-billing-$BILLING_DOMAIN.conf"
[[ ! -e "$NGINX_SITE" ]] || fail "An Nginx site configuration already exists at $NGINX_SITE."

printf '\nInstalling Paymenter into %s for %s.\n' "$INSTALL_DIR" "$BILLING_DOMAIN"
printf 'This installs PHP/MariaDB/Redis dependencies and creates a separate billing database.\n'

apt-get update -y
apt-get install -y software-properties-common curl ca-certificates gnupg lsb-release
if [[ "$ID" == "ubuntu" ]]; then
    add-apt-repository -y ppa:ondrej/php
else
    install -d -m 0755 /usr/share/keyrings
    curl -fsSL https://packages.sury.org/php/apt.gpg | gpg --dearmor -o /usr/share/keyrings/deb.sury.org-php.gpg
    printf 'deb [signed-by=/usr/share/keyrings/deb.sury.org-php.gpg] https://packages.sury.org/php/ %s main\n' \
        "$(lsb_release -sc)" >/etc/apt/sources.list.d/php-sury.list
fi
apt-get update -y
apt-get install -y \
    php8.3 php8.3-common php8.3-cli php8.3-gd php8.3-mysql php8.3-mbstring \
    php8.3-bcmath php8.3-xml php8.3-fpm php8.3-curl php8.3-zip php8.3-intl \
    php8.3-redis mariadb-server nginx redis-server tar unzip git composer certbot \
    python3-certbot-nginx

php8.3 -r 'exit(version_compare(PHP_VERSION, "8.3.0", ">=") ? 0 : 1);' || fail "Paymenter requires PHP 8.3 or newer."
systemctl enable --now mariadb redis-server php8.3-fpm

WORK_DIR="$(mktemp -d -t aethercloud-billing.XXXXXX)"
mkdir -p "$WORK_DIR/release" "$INSTALL_DIR"
curl -fL "$PAYMENTER_RELEASE" -o "$WORK_DIR/paymenter.tar.gz"
tar -xzf "$WORK_DIR/paymenter.tar.gz" -C "$WORK_DIR/release"
PAYMENTER_ROOT="$(find "$WORK_DIR/release" -mindepth 1 -maxdepth 4 -type f -name artisan -print -quit | xargs -r dirname)"
[[ -n "$PAYMENTER_ROOT" && -f "$PAYMENTER_ROOT/composer.json" ]] || fail "Official Paymenter release archive did not contain artisan and composer.json."
cp -a "$PAYMENTER_ROOT/." "$INSTALL_DIR/"

cp -a "$PAYMENTER_SOURCE_DIR/extensions/Others/AetherPanel" "$INSTALL_DIR/extensions/Others/"
cp -a "$PAYMENTER_SOURCE_DIR/extensions/Servers/AetherPanelServer" "$INSTALL_DIR/extensions/Servers/"
cp -a "$PAYMENTER_SOURCE_DIR/extensions/Gateways/ManualCryptoUPI" "$INSTALL_DIR/extensions/Gateways/"
cd "$INSTALL_DIR"
COMPOSER_ALLOW_SUPERUSER=1 php8.3 "$(command -v composer)" install --no-dev --optimize-autoloader --no-interaction

DB_NAME="aethercloud_billing"
DB_USER="aethercloud_billing"
DB_PASSWORD="$(openssl rand -hex 24)"
INTEGRATION_SECRET="$(openssl rand -hex 32)"
mysql --protocol=socket -uroot <<SQL
CREATE DATABASE IF NOT EXISTS \`$DB_NAME\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '$DB_USER'@'127.0.0.1' IDENTIFIED BY '$DB_PASSWORD';
ALTER USER '$DB_USER'@'127.0.0.1' IDENTIFIED BY '$DB_PASSWORD';
GRANT ALL PRIVILEGES ON \`$DB_NAME\`.* TO '$DB_USER'@'127.0.0.1';
FLUSH PRIVILEGES;
SQL

[[ -f .env ]] || cp .env.example .env
update_env "$INSTALL_DIR/.env" APP_URL "https://$BILLING_DOMAIN"
update_env "$INSTALL_DIR/.env" APP_DEBUG "false"
update_env "$INSTALL_DIR/.env" DB_CONNECTION "mysql"
update_env "$INSTALL_DIR/.env" DB_HOST "127.0.0.1"
update_env "$INSTALL_DIR/.env" DB_PORT "3306"
update_env "$INSTALL_DIR/.env" DB_DATABASE "$DB_NAME"
update_env "$INSTALL_DIR/.env" DB_USERNAME "$DB_USER"
update_env "$INSTALL_DIR/.env" DB_PASSWORD "$DB_PASSWORD"
update_env "$INSTALL_DIR/.env" QUEUE_CONNECTION "redis"
php8.3 artisan key:generate --force
php8.3 artisan storage:link
php8.3 artisan migrate --force --seed
php8.3 artisan db:seed --class=CustomPropertySeeder

chown -R www-data:www-data "$INSTALL_DIR"
chmod 640 "$INSTALL_DIR/.env"

cat >"$NGINX_SITE" <<NGINX
server {
    listen 80;
    listen [::]:80;
    server_name $BILLING_DOMAIN;
    root $INSTALL_DIR/public;
    index index.php;
    charset utf-8;
    add_header X-Frame-Options "SAMEORIGIN";
    add_header X-Content-Type-Options "nosniff";
    location / {
        try_files \$uri \$uri/ /index.php?\$query_string;
    }
    location ~ ^/index\\.php(/|$) {
        fastcgi_pass unix:/var/run/php/php8.3-fpm.sock;
        fastcgi_param SCRIPT_FILENAME \$realpath_root\$fastcgi_script_name;
        include fastcgi_params;
        fastcgi_hide_header X-Powered-By;
    }
    location ~ /\\. {
        deny all;
    }
}
NGINX
ln -s "$NGINX_SITE" "/etc/nginx/sites-enabled/$(basename "$NGINX_SITE")"
nginx -t
systemctl reload nginx

cat >/etc/systemd/system/aethercloud-paymenter-queue.service <<SERVICE
[Unit]
Description=AetherCloud Paymenter Queue Worker
After=network.target mariadb.service redis-server.service

[Service]
User=www-data
Group=www-data
WorkingDirectory=$INSTALL_DIR
Restart=always
ExecStart=/usr/bin/php8.3 $INSTALL_DIR/artisan queue:work --sleep=3 --tries=3 --timeout=90
StartLimitInterval=180
StartLimitBurst=30
RestartSec=5s

[Install]
WantedBy=multi-user.target
SERVICE
systemctl daemon-reload
systemctl enable --now aethercloud-paymenter-queue.service
printf '* * * * * www-data cd %s && php8.3 artisan schedule:run >> /dev/null 2>&1\n' "$INSTALL_DIR" \
    >/etc/cron.d/aethercloud-paymenter
chmod 644 /etc/cron.d/aethercloud-paymenter

if [[ -f "$PANEL_DIR/app.js" ]]; then
    update_env "$PANEL_DIR/.env" PAYMENTER_URL "https://$BILLING_DOMAIN"
    update_env "$PANEL_DIR/.env" PAYMENTER_SHARED_SECRET "$INTEGRATION_SECRET"
    chown "$(stat -c '%U:%G' "$PANEL_DIR/app.js")" "$PANEL_DIR/.env"
    printf 'AetherPanel .env updated. Restart the running Panel process to load the billing settings.\n'
else
    printf 'Warning: AetherPanel app.js not found at %s; configure PAYMENTER_URL and PAYMENTER_SHARED_SECRET in the panel .env.\n' "$PANEL_DIR" >&2
fi
if [[ -f "$HOMEPAGE_DIR/app.js" ]]; then
    update_env "$HOMEPAGE_DIR/.env" PAYMENTER_SYNC_URL "https://$BILLING_DOMAIN/extensions/aetherpanel/plans/sync"
    update_env "$HOMEPAGE_DIR/.env" PAYMENTER_SHARED_SECRET "$INTEGRATION_SECRET"
    update_env "$HOMEPAGE_DIR/.env" PANEL_URL "$PANEL_URL"
    chown "$(stat -c '%U:%G' "$HOMEPAGE_DIR/app.js")" "$HOMEPAGE_DIR/.env"

    if command -v node >/dev/null 2>&1; then
        if ! HOMEPAGE_DIR="$HOMEPAGE_DIR" BILLING_URL="https://$BILLING_DOMAIN" node <<'NODE'
'use strict';
const fs = require('fs');
const path = require('path');
const homepageDir = process.env.HOMEPAGE_DIR;
const dotenv = require(path.join(homepageDir, 'node_modules', 'dotenv'));
const sqlite3 = require(path.join(homepageDir, 'node_modules', 'sqlite3')).verbose();
const config = dotenv.parse(fs.readFileSync(path.join(homepageDir, '.env'), 'utf8'));
const dbPath = config.PANEL_DB_PATH
    ? path.resolve(homepageDir, config.PANEL_DB_PATH)
    : path.resolve(homepageDir, '..', 'panel-main', 'source', 'database.db');
if (!fs.existsSync(dbPath)) throw new Error(`Homepage panel database not found: ${dbPath}`);

const db = new sqlite3.Database(dbPath);
db.get("SELECT name FROM sqlite_master WHERE type='table' AND name='website_settings'", (error, table) => {
    if (error) throw error;
    if (!table) throw new Error('Homepage settings table is missing; start the homepage once, then rerun the billing installer.');
    db.run(`INSERT INTO website_settings (key, value, updated_at) VALUES ('billing_url', ?, CURRENT_TIMESTAMP)
        ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=CURRENT_TIMESTAMP`,
    [JSON.stringify(process.env.BILLING_URL)], runError => {
        if (runError) throw runError;
        db.close(closeError => {
            if (closeError) throw closeError;
            console.log('Homepage checkout URL set to ' + process.env.BILLING_URL);
        });
    });
});
NODE
        then
            printf 'Warning: Could not set the homepage checkout URL automatically. Set Website Admin -> Branding -> Paymenter billing URL to https://%s.\n' "$BILLING_DOMAIN" >&2
        fi
    else
        printf 'Warning: Node.js unavailable; set Website Admin -> Branding -> Paymenter billing URL to https://%s.\n' "$BILLING_DOMAIN" >&2
    fi

    if command -v pm2 >/dev/null 2>&1 && pm2 describe aethercloud-homepage >/dev/null 2>&1; then
        pm2 restart aethercloud-homepage --update-env || printf 'Warning: Restart the homepage PM2 process to load its new billing connection.\n' >&2
    else
        printf 'Homepage .env updated. Restart its PM2 process after setup.\n'
    fi
else
    printf 'Homepage app.js not found at %s; set PAYMENTER_SYNC_URL and PAYMENTER_SHARED_SECRET when installing the homepage.\n' "$HOMEPAGE_DIR"
fi

if [[ -r /dev/tty && -w /dev/tty ]]; then
    printf '\nPaymenter requires initial site settings and an administrator account.\n'
    php8.3 artisan app:init
    php8.3 artisan app:user:create
else
    printf '\nRun these interactively to finish first-time Paymenter setup:\n'
    printf '  cd %s && php8.3 artisan app:init && php8.3 artisan app:user:create\n' "$INSTALL_DIR"
fi

AETHERPANEL_INTEGRATION_SECRET="$INTEGRATION_SECRET" \
AETHERPANEL_PANEL_URL="$PANEL_URL" \
AETHER_UPI_ID="$UPI_ID" \
AETHER_UPI_QR_URL="$UPI_QR_URL" \
AETHER_BTC_NETWORK="$BTC_NETWORK" \
AETHER_BTC_ADDRESS="$BTC_ADDRESS" \
AETHER_LTC_NETWORK="$LTC_NETWORK" \
AETHER_LTC_ADDRESS="$LTC_ADDRESS" \
AETHER_SOL_NETWORK="$SOL_NETWORK" \
AETHER_SOL_ADDRESS="$SOL_ADDRESS" \
AETHER_CRYPTO_QUOTE_CURRENCY="$CRYPTO_QUOTE_CURRENCY" \
AETHER_BTC_RATE="$BTC_RATE" \
AETHER_LTC_RATE="$LTC_RATE" \
AETHER_SOL_RATE="$SOL_RATE" \
PAYMENTER_ROOT="$INSTALL_DIR" php8.3 "$PAYMENTER_SOURCE_DIR/configure.php"

if command -v certbot >/dev/null 2>&1; then
    if certbot --nginx -d "$BILLING_DOMAIN" --non-interactive --agree-tos --redirect -m "$ADMIN_EMAIL"; then
        printf 'HTTPS certificate installed for %s.\n' "$BILLING_DOMAIN"
    else
        printf 'Warning: TLS setup failed. Fix DNS/firewall, then run: certbot --nginx -d %s\n' "$BILLING_DOMAIN" >&2
    fi
fi

printf '\nPaymenter installation files: %s\n' "$INSTALL_DIR"
printf 'Billing URL: https://%s\n' "$BILLING_DOMAIN"
printf 'The installer enabled AetherPanel Integration, AetherPanel Server Provisioner, and Manual UPI / Crypto.\n'
printf 'UPI ID/QR, wallet addresses, networks, and manual quote rates were saved in the gateway settings.\n'
printf 'Shared integration secret (also saved in Paymenter):\n%s\n' "$INTEGRATION_SECRET"
printf 'Set the Paymenter URL in Website Admin -> Branding, then use Sync plans to Billing.\n'
printf 'Payments remain manual: verify each transfer and mark its invoice paid before service delivery.\n'
printf 'Paymenter service termination stops the panel server but intentionally retains its files for admin review.\n'
