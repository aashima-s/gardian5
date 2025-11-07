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
