#!/bin/bash
set -euo pipefail

# Run from the repository root. The argument is the folder that holds the Terragrunt units.
if [ $# -ne 1 ]; then
    echo "Usage: $0 <project_name>"
    echo "Example: $0 myproject"
    exit 1
fi

PROJECT_NAME="$1"

# Download and setup Firefly CLI if not already present
if [ ! -f "./fireflyci" ]; then
    echo "Downloading Firefly CLI..."
    curl -O https://gofirefly-prod-iac-ci-cli-binaries.s3.amazonaws.com/fireflyci/latest/fireflyci_Linux_x86_64.tar.gz
    tar -xf fireflyci_Linux_x86_64.tar.gz
    chmod a+x fireflyci
fi

# Base directories
OUTPUTS_DIR="/tmp/outputs"

# Process each tfplan.tfplan file
exit_code=0
unit_count=0
while read -r plan_file; do
    unit_count=$((unit_count + 1))
    project_dir=$(dirname "$plan_file")
    relative_path=${project_dir#$OUTPUTS_DIR/}
    
    echo "Processing $relative_path..."
    
    # Create output files in the same directory
    plan_output_json="$project_dir/tfplan.json"
    plan_output_raw="$project_dir/plan_output_raw.log"
    
    # Generate the required outputs. terraform show needs the providers, so run it where the unit was initialized.
    echo "Generating plan outputs for $relative_path..."
    # That is the unit's own folder, or its .terragrunt-cache when the unit has a source. Don't search the whole folder: it can hold other units.
    unit_dir="$PROJECT_NAME/$relative_path"
    if [ -d "$unit_dir/.terraform" ]; then
        init_dir="$unit_dir/.terraform"
    else
        init_dir=$(find "$unit_dir/.terragrunt-cache" -type d -name ".terraform" -print -quit 2>/dev/null || true)
    fi
    if [ -z "$init_dir" ]; then
        echo "ERROR: $unit_dir is not initialized (no .terraform folder), so it was not sent to Firefly"
        exit_code=1
        continue
    fi
    run_dir=$(dirname "$init_dir")
    if ! terraform -chdir="$run_dir" show -json "$plan_file" > "$plan_output_json" ||
        ! terraform -chdir="$run_dir" show "$plan_file" > "$plan_output_raw"; then
        echo "ERROR: terraform show failed for $unit_dir, so it was not sent to Firefly"
        exit_code=1
        continue
    fi
    
    # Create workspace name based on project name and relative path
    workspace_name="${PROJECT_NAME}-${relative_path//\//-}"
    
    echo "Sending to Firefly workspace: $workspace_name"
    
    # Send to Firefly. If a guardrail blocks this unit, keep going so that every unit is reported.
    ./fireflyci post-plan \
        -f "$plan_output_json" \
        --plan-output-raw-log-file "$plan_output_raw" \
        --workspace "$workspace_name" || exit_code=$?
    
    echo "Completed processing $relative_path"
done < <(find "$OUTPUTS_DIR" -type f -name "tfplan.tfplan" | sort)

# Fail the step if there was nothing to report, so that the apply doesn't run without Firefly seeing the plan
if [ "$unit_count" -eq 0 ]; then
    echo "ERROR: no tfplan.tfplan files in $OUTPUTS_DIR. Run the plan with --out-dir $OUTPUTS_DIR --json-out-dir $OUTPUTS_DIR"
    exit 1
fi

# Fail the step if any unit was blocked or not sent
exit "$exit_code"
