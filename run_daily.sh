
#!/bin/bash

# ==========================================
# AWS Daily Monitoring - Main Automation
# ==========================================

set -uo pipefail

BASE_DIR="$HOME/aws-monitoring"
REPORT_DIR="$BASE_DIR/reports"
LOG_DIR="$BASE_DIR/logs"

RUN_LOG="$LOG_DIR/daily_execution.log"

mkdir -p "$REPORT_DIR" "$LOG_DIR"

# Prevent overlapping executions
exec 9>"$BASE_DIR/monitoring.lock"

if ! flock -n 9; then
    echo "$(date): Another execution is running. Exiting." >> "$RUN_LOG"
    exit 0
fi

cd "$BASE_DIR" || exit 1

echo "========================================" >> "$RUN_LOG"
echo "AWS automation started: $(date)" >> "$RUN_LOG"

# Record start time to identify the newly generated report
START_TIME=$(date '+%Y-%m-%d %H:%M:%S')

# STEP 1: Generate AWS inventory report
echo "STEP 1: Generating AWS report..." >> "$RUN_LOG"

if ./daily_aws_report.sh >> "$RUN_LOG" 2>&1; then
    REPORT_STATUS=0
else
    REPORT_STATUS=$?
fi

# STEP 2: Check whether a new report was generated
NEW_REPORT=$(find "$REPORT_DIR" \
    -maxdepth 1 \
    -type f \
    -name "aws_report_*.html" \
    -newermt "$START_TIME" \
    -print -quit)

if [[ -z "$NEW_REPORT" ]]; then
    echo "ERROR: No new report was generated. Email skipped." >> "$RUN_LOG"
    exit 1
fi

echo "New report generated: $NEW_REPORT" >> "$RUN_LOG"

# STEP 3: Send the report through Amazon SES
echo "STEP 2: Sending report through SES..." >> "$RUN_LOG"

if ./send_email.sh >> "$RUN_LOG" 2>&1; then
    EMAIL_STATUS=0
else
    EMAIL_STATUS=$?
fi

# STEP 4: Final execution status
echo "----------------------------------------" >> "$RUN_LOG"
echo "Report generation exit code: $REPORT_STATUS" >> "$RUN_LOG"
echo "Email sending exit code: $EMAIL_STATUS" >> "$RUN_LOG"

if [[ "$REPORT_STATUS" -eq 0 && "$EMAIL_STATUS" -eq 0 ]]; then
    echo "FINAL STATUS: SUCCESS" >> "$RUN_LOG"
else
    echo "FINAL STATUS: COMPLETED WITH ERRORS" >> "$RUN_LOG"
fi

echo "Automation finished: $(date)" >> "$RUN_LOG"
echo "========================================" >> "$RUN_LOG"

if [[ "$REPORT_STATUS" -ne 0 || "$EMAIL_STATUS" -ne 0 ]]; then
    exit 1
fi

exit 0
