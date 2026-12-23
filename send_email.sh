
#!/bin/bash

# ==========================================
# AWS Daily Report - Email Sending Script
# ==========================================

set -euo pipefail

# Configuration
SES_REGION="us-east-1"

# Replace these with your actual email addresses
FROM_EMAIL="YOUR_VERIFIED_SENDER_EMAIL"
TO_EMAIL="MANAGEMENT_EMAIL_ADDRESS"

# Project directories
BASE_DIR="$HOME/aws-monitoring"
REPORT_DIR="$BASE_DIR/reports"
LOG_DIR="$BASE_DIR/logs"

LOG_FILE="$LOG_DIR/email.log"

mkdir -p "$LOG_DIR"

echo "====================================" >> "$LOG_FILE"
echo "Email process started: $(date)" >> "$LOG_FILE"

# Find the latest HTML report
LATEST_REPORT=$(find "$REPORT_DIR" -maxdepth 1 \
    -type f -name "aws_report_*.html" \
    -printf '%T@ %p\n' | sort -nr | head -n 1 | cut -d' ' -f2-)

# Check if a report exists
if [[ -z "$LATEST_REPORT" ]]; then
    echo "ERROR: No HTML report found." | tee -a "$LOG_FILE"
    exit 1
fi

echo "Report found: $LATEST_REPORT" >> "$LOG_FILE"

# Create temporary directory
TEMP_DIR=$(mktemp -d)
trap 'rm -rf "$TEMP_DIR"' EXIT

RAW_JSON="$TEMP_DIR/raw-message.json"

# Generate MIME email with HTML attachment
export FROM_EMAIL TO_EMAIL LATEST_REPORT RAW_JSON

python3 <<'PYTHON'
import os
import json
from email.message import EmailMessage
from email import policy

sender = os.environ["FROM_EMAIL"]
recipient = os.environ["TO_EMAIL"]
report_path = os.environ["LATEST_REPORT"]
output_path = os.environ["RAW_JSON"]

message = EmailMessage(policy=policy.SMTP)

message["From"] = sender
message["To"] = recipient
message["Subject"] = "Daily AWS Infrastructure Inventory Report"

message.set_content(
    "Hello,\n\n"
    "Please find attached the latest AWS infrastructure "
    "inventory report.\n\n"
    "This report contains the resource inventory across "
    "your enabled AWS regions.\n\n"
    "Regards,\n"
    "AWS Monitoring Automation"
)

with open(report_path, "rb") as report:
    report_data = report.read()

message.add_attachment(
    report_data,
    maintype="text",
    subtype="html",
    filename=os.path.basename(report_path)
)

# AWS CLI receives the raw MIME email through JSON.
with open(output_path, "w", encoding="utf-8") as output:
    json.dump({"Data": message.as_string()}, output)

print("Email message prepared successfully.")
PYTHON

# Send email using Amazon SES
echo "Sending email through Amazon SES..." >> "$LOG_FILE"

if RESPONSE=$(aws ses send-raw-email \
    --raw-message "file://$RAW_JSON" \
    --region "$SES_REGION" \
    --cli-binary-format raw-in-base64-out \
    --output json 2>&1); then

    MESSAGE_ID=$(echo "$RESPONSE" | jq -r '.MessageId')

    echo "SUCCESS: Email sent." | tee -a "$LOG_FILE"
    echo "SES Message ID: $MESSAGE_ID" | tee -a "$LOG_FILE"

else
    echo "ERROR: Email sending failed." | tee -a "$LOG_FILE"
    echo "$RESPONSE" | tee -a "$LOG_FILE"
    exit 1
fi

echo "Email process completed: $(date)" >> "$LOG_FILE"
echo "====================================" >> "$LOG_FILE"
