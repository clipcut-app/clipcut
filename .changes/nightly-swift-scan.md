---
kind: changed
---
CodeQL scans the Swift code every night and in each release instead of in the merge queue, so each merge needs one Mac less. A release is not signed if the scan of its commit finds anything or doesn't finish, and a night without a good scan opens an issue.
