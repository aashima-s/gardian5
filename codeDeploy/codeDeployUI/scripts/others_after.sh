#!/bin/bash
SCRIPT_PATH="$(readlink -f "$0")"
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"
cd ${SCRIPT_DIR}/../
source scripts/common.sh
load_env

if [[ "$CW_AGENT" == "false" ]]; then
    echo "Stopping and disabling CloudWatch Agent (CW_AGENT=false)"
    sudo systemctl stop amazon-cloudwatch-agent 2>/dev/null || true
    sudo systemctl disable amazon-cloudwatch-agent 2>/dev/null || true

elif [[ "$CW_AGENT" == "true" ]]; then
    if [[ -f "$CW_CONFIG_FILE" && -d "$CW_PATH" ]]; then
        sed -i -e "s/{ENV}/${ENV}/g" -e "s/{CLIENT}/${CLIENT}/g" "$CW_CONFIG_FILE"
        echo "Updating CloudWatch config at $CW_PATH/config.json"
        cp "$CW_CONFIG_FILE" "$CW_PATH/config.json"

        sudo yum install -y collectd >/dev/null
        echo "Fetching and starting CloudWatch Agent"
        sudo "${CW_PATH}/amazon-cloudwatch-agent-ctl" -a fetch-config -m ec2 -c file:"${CW_PATH}/config.json" -s
        sudo systemctl restart amazon-cloudwatch-agent
    else
        echo "[ERROR] Missing CW_CONFIG_FILE or CW_PATH. Cannot configure CloudWatch Agent."
        exit 1
    fi

else
    echo "[WARN] Invalid CW_AGENT value: '$CW_AGENT' (expected 'true' or 'false')"
    exit 1
fi

if [[ "$NGINX_UPDATE" == true ]]; then
    echo "Nginx changes enabled."

    echo "Copying nginx config files to ${ALERT_NGINX_PATH}"
    yes | cp -rf scripts/configs/. "${ALERT_NGINX_PATH}"
    sed -i "s|ENVURL|${ENV_URL}|g" "${ALERT_NGINX_PATH}/conf.d/alert.conf"

    echo "Restarting Nginx..."
    sudo systemctl restart nginx
else
    echo "Nginx changes disabled."
fi

if [[ "$NGINX_LOG_S3_UPLOAD" == true ]]; then
    echo "[INFO] Nginx log upload to S3 is enabled."

    if ! command -v aws &>/dev/null; then
        if command -v yum &>/dev/null; then
            sudo yum install -y awscli
        elif command -v apt &>/dev/null; then
            sudo apt-get update && sudo apt-get install -y awscli
        else
            echo "[ERROR] Neither yum nor apt found. Please install AWS CLI manually."
            exit 1
        fi
    fi

    echo "[INFO] Checking for cron..."
    if ! command -v crond &>/dev/null && ! command -v cron &>/dev/null; then
        echo "[WARN] Cron not found. Installing..."
        if command -v yum &>/dev/null; then
            sudo yum install -y cronie
        elif command -v apt &>/dev/null; then
            sudo apt-get update && sudo apt-get install -y cron
        else
            echo "[ERROR] No supported package manager found. Please install cron manually."
            exit 1
        fi
    else
        echo "[INFO] Cron already installed."
    fi

    echo "[INFO] Ensuring crond service is enabled and running..."
    if systemctl list-unit-files | grep -q crond.service; then
        sudo systemctl enable crond
        sudo systemctl start crond
    elif systemctl list-unit-files | grep -q cron.service; then
        sudo systemctl enable cron
        sudo systemctl start cron
    else
        echo "[WARN] Could not detect systemd service. Trying legacy service start..."
        sudo service crond start 2>/dev/null || sudo service cron start 2>/dev/null
    fi

    SYNC_SCRIPT="/usr/local/bin/sync-ui-nginx-logs.sh"
    
    sudo tee "$SYNC_SCRIPT" > /dev/null <<'EOF'
#!/bin/bash
set -e

ENV_FILE="/opt/AlertEnterprise/.env_ui"
if [ -f "$ENV_FILE" ]; then
    set -a
    source "$ENV_FILE"
    set +a
else
    echo "[ERROR] ${ENV_FILE} not found. Exiting."
    exit 1
fi

LOG_DIR="/var/log/nginx"
S3_BUCKET="s3://${S3_LOGS_BUCKET}/alert_logs/uilogs/"

if [ ! -d "$LOG_DIR" ]; then
    echo "[WARN] Nginx log directory ${LOG_DIR} does not exist. Skipping sync."
    exit 0
fi

echo "[INFO] Syncing all Nginx logs from ${LOG_DIR} to ${S3_BUCKET}"

aws s3 sync "$LOG_DIR" "$S3_BUCKET" \
    --exclude "*" \
    --include "*.log" \
    --include "*.gz" \
    --storage-class STANDARD_IA \
    --region "${REGION}"

echo "[SUCCESS] Sync complete."
EOF

    sudo chmod +x "$SYNC_SCRIPT"

    sudo mkdir -p /var/log
    sudo touch /var/log/ui-nginx-logs-sync.log
    sudo chmod 664 /var/log/ui-nginx-logs-sync.log

    CRON_FILE="/etc/cron.d/ui-nginx-logs-sync"
    sudo tee "$CRON_FILE" > /dev/null <<EOF
*/${NGINX_S3_SYNC_INTERVAL} * * * * root $SYNC_SCRIPT >> /var/log/ui-nginx-logs-sync.log 2>&1
EOF

    echo "[INFO] Cron job created at ${CRON_FILE}"
    echo "[INFO] Running initial sync test..."
    sudo bash "$SYNC_SCRIPT"
else
    echo "[INFO] Nginx logs S3 sync not enabled."
fi