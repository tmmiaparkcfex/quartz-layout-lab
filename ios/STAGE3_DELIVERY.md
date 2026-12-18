# Build checks

Run swift test --package-path PrismCloudDriveKit, swift test and python3 -m unittest discover -s scripts.
The Windows harness is Test-Windows.ps1. Layout CI builds iOS, tests the interface, checks the arm64
load graph and bundled resources, and produces an unsigned archive. Signing and physical-device
validation are separate. A test result is not evidence of third-party service availability.
