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
while read -r plan_file; do
    project_dir=$(dirname "$plan_file")
    relative_path=${project_dir#$OUTPUTS_DIR/}
    
    echo "Processing $relative_path..."
    
    # Terragrunt writes tfplan.json next to the plan file (--json-out-dir)
    plan_output_json="$project_dir/tfplan.json"
    plan_output_raw="$project_dir/plan_output_raw.log"
    
    # Generate the readable plan. terraform show needs the providers, so run it where the unit was initialized.
    echo "Generating plan outputs for $relative_path..."
    init_dir=$(find "$PROJECT_NAME/$relative_path" -type d -name ".terraform" -print -quit)
    terraform -chdir="$(dirname "$init_dir")" show "$plan_file" > "$plan_output_raw"
    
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

# Fail the step if any unit was blocked or not accepted
exit "$exit_code"
