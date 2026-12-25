# The Swift toolchain CI uses on Linux. scripts/in-swift-image.sh reads this line, and
# Dependabot proposes updates to it, which it cannot do for an image named in a workflow.
#
# With each update, see whether CI should move to a newer Xcode (DEVELOPER_DIR in
# .github/workflows/ci.yml and security.yml). If so, change the version here and in
# .github/dependabot.yml too, so that Linux and macOS have the same Swift.
FROM swift:6.3-noble@sha256:d537278870c89bf370127584b7953f11885b9255b64970e681f7473a7cebfbc6
