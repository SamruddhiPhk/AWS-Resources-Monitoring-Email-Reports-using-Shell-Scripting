#!/bin/bash

###############################################################################
# Project: Automated AWS Resource Monitoring and Daily Email Report
# Purpose: Collect AWS resource information across enabled AWS regions
# Author: Your Name
# Version: 1.0
###############################################################################

set -uo pipefail

# Disable AWS CLI interactive pager
export AWS_PAGER=""

# Project directories
BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPORT_DIR="$BASE_DIR/reports"
LOG_DIR="$BASE_DIR/logs"

# Date and time
TIMESTAMP=$(date '+%Y-%m-%d_%H-%M-%S')
REPORT_FILE="$REPORT_DIR/aws_report_${TIMESTAMP}.html"
LOG_FILE="$LOG_DIR/aws_report.log"

mkdir -p "$REPORT_DIR" "$LOG_DIR"

# Logging function
log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "$LOG_FILE"
}

# Check required utilities
for utility in aws jq; do
    if ! command -v "$utility" >/dev/null 2>&1; then
        log "ERROR: Required utility $utility is not installed."
        exit 1
    fi
done

# Verify AWS identity
ACCOUNT_ID=$(aws sts get-caller-identity \
    --query Account --output text 2>&1)

if [ $? -ne 0 ]; then
    log "ERROR: Unable to authenticate with AWS: $ACCOUNT_ID"
    exit 1
fi

# Discover enabled AWS regions
REGIONS_JSON=$(aws ec2 describe-regions \
    --all-regions \
    --query "Regions[?OptInStatus=='opt-in-not-required' || OptInStatus=='opted-in'].RegionName" \
    --output json 2>&1)

if [ $? -ne 0 ]; then
    log "ERROR: Unable to discover AWS regions: $REGIONS_JSON"
    exit 1
fi

mapfile -t REGIONS < <(printf '%s' "$REGIONS_JSON" | jq -r '.[]')

if [ "${#REGIONS[@]}" -eq 0 ]; then
    log "ERROR: No enabled AWS regions found."
    exit 1
fi

# Execution counters
SUCCESS_COUNT=0
FAILURE_COUNT=0
TOTAL_RESOURCES=0

log "Starting AWS resource inventory."
log "AWS Account ID: $ACCOUNT_ID"
log "Regions discovered: ${#REGIONS[@]}"

# Create HTML report header
cat > "$REPORT_FILE" <<EOF
<!DOCTYPE html>
<html>
<head>
<meta charset="UTF-8">
<title>AWS Daily Resource Report</title>
<style>
body {
    font-family: Arial, sans-serif;
    margin: 30px;
    background: #f4f6f9;
    color: #263238;
}
h1 { color: #17365d; }
h2 { color: #24527a; }
section {
    background: white;
    padding: 18px;
    margin: 15px 0;
    border-radius: 8px;
}
pre {
    background: #f1f3f5;
    padding: 12px;
    overflow-x: auto;
    white-space: pre-wrap;
    overflow-wrap: anywhere;
}
.success { color: #16803c; }
.failure { color: #c62828; }
small { color: #666; }
</style>
</head>
<body>
<h1>AWS Daily Resource Inventory Report</h1>
<p><b>Account ID:</b> $ACCOUNT_ID</p>
<p><b>Generated:</b> $(date '+%d-%m-%Y %H:%M:%S %Z')</p>
<p><b>Regions scanned:</b> ${#REGIONS[@]}</p>
<hr>
EOF

# Function to execute an AWS command and add its output to HTML
run_section() {

    local title="$1"
    local scope="$2"
    local count_filter="$3"

    shift 3

    local output
    local status
    local count
    local display
    local escaped
    local result_class

    log "Scanning: $title ($scope)"

    output=$("$@" --output json 2>&1)
    status=$?

    if [ "$status" -eq 0 ]; then

        display=$(printf '%s\n' "$output" | jq '.' 2>/dev/null)

        if [ $? -ne 0 ]; then
            display="$output"
        fi

        count=$(printf '%s\n' "$output" | jq -r "$count_filter" 2>/dev/null)

        if [[ "$count" =~ ^[0-9]+$ ]]; then
            TOTAL_RESOURCES=$((TOTAL_RESOURCES + count))
        else
            count="Unknown"
        fi

        SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
        result_class="success"

        log "SUCCESS: $title | Resources: $count"

    else

        display="$output"
        count="Unavailable"
        FAILURE_COUNT=$((FAILURE_COUNT + 1))
        result_class="failure"

        log "FAILED: $title | $output"

    fi

    # Escape command output before inserting it into HTML
    escaped=$(printf '%s' "$display" | jq -Rsr '@html')

    cat >> "$REPORT_FILE" <<EOF

<section>
<h2>$title</h2>
<p><b>Scope:</b> $scope</p>
<p><b>Status:</b> <span class="$result_class">$([ "$status" -eq 0 ] && echo "SUCCESS" || echo "FAILED")</span></p>
<p><b>Resources found:</b> $count</p>
<details>
<summary>View resource details</summary>
<pre>$escaped</pre>
</details>
</section>
EOF
}

###############################################################################
# GLOBAL SERVICES - Execute only once
###############################################################################

run_section "Amazon S3 Buckets" "Global" \
    '(.Buckets // [] | length)' \
    aws s3api list-buckets

run_section "CloudFront Distributions" "Global" \
    '(.DistributionList.Items // [] | length)' \
    aws cloudfront list-distributions

run_section "IAM Users" "Global" \
    '(.Users // [] | length)' \
    aws iam list-users

run_section "Route 53 Hosted Zones" "Global" \
    '(.HostedZones // [] | length)' \
    aws route53 list-hosted-zones

###############################################################################
# REGIONAL SERVICES - Execute for every enabled region
###############################################################################

for region in "${REGIONS[@]}"; do

    log "=========================================="
    log "Scanning AWS Region: $region"
    log "=========================================="

    run_section "EC2 Instances" "$region" \
        '([.Reservations[]?.Instances[]?] | length)' \
        aws ec2 describe-instances --region "$region"

    run_section "RDS Instances" "$region" \
        '(.DBInstances // [] | length)' \
        aws rds describe-db-instances --region "$region"

    run_section "VPCs" "$region" \
        '(.Vpcs // [] | length)' \
        aws ec2 describe-vpcs --region "$region"

    run_section "CloudWatch Alarms" "$region" \
        '((.MetricAlarms // []) + (.CompositeAlarms // []) | length)' \
        aws cloudwatch describe-alarms --region "$region"

    run_section "CloudFormation Stacks" "$region" \
        '(.Stacks // [] | length)' \
        aws cloudformation describe-stacks --region "$region"

    run_section "Lambda Functions" "$region" \
        '(.Functions // [] | length)' \
        aws lambda list-functions --region "$region"

    run_section "SNS Topics" "$region" \
        '(.Topics // [] | length)' \
        aws sns list-topics --region "$region"

    run_section "SQS Queues" "$region" \
        '(.QueueUrls // [] | length)' \
        aws sqs list-queues --region "$region"

    run_section "DynamoDB Tables" "$region" \
        '(.TableNames // [] | length)' \
        aws dynamodb list-tables --region "$region"

    run_section "EBS Volumes" "$region" \
        '(.Volumes // [] | length)' \
        aws ec2 describe-volumes --region "$region"

done

###############################################################################
# REPORT SUMMARY
###############################################################################

cat >> "$REPORT_FILE" <<EOF

<section>
<h2>Execution Summary</h2>
<p><b>AWS Account:</b> $ACCOUNT_ID</p>
<p><b>Regions scanned:</b> ${#REGIONS[@]}</p>
<p><b>Successful operations:</b> $SUCCESS_COUNT</p>
<p><b>Failed operations:</b> $FAILURE_COUNT</p>
<p><b>Total resources found:</b> $TOTAL_RESOURCES</p>
<p><b>Report generated:</b> $(date '+%d-%m-%Y %H:%M:%S %Z')</p>
</section>

</body>
</html>
EOF

log "=========================================="
log "AWS inventory completed."
log "Successful operations: $SUCCESS_COUNT"
log "Failed operations: $FAILURE_COUNT"
log "Total resources: $TOTAL_RESOURCES"
log "Report saved: $REPORT_FILE"
log "=========================================="

# Return failure if any individual service operation failed
if [ "$FAILURE_COUNT" -gt 0 ]; then
    exit 1
fi

exit 0
