#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scheme="Kernfield - Open Engineering Workbench"
selection=()
for suite in RunReliabilityTests RunRecoveryIntegrationTests CFDSymmetryAndRichardsonTests FEMReferenceCaseTests FEMRainflowTests FEMMinerRuleTests FEMStressFieldTests FEMConvergenceStudyTests FEMAssemblySettingsTests ThermalReferenceTests ThermalNetworkSolverTests; do
    selection+=("-only-testing:${scheme}Tests/$suite")
done
xcodebuild test -project "$scheme.xcodeproj" -scheme "$scheme" \
  -destination 'platform=macOS' -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO "${selection[@]}"
