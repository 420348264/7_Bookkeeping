#!/bin/bash
set -euo pipefail
# 解析器按 Asia/Shanghai 解析账单时间，测试用 Calendar.current 核对日期和小时；
# CI 机器默认 UTC，不固定时区会把上海时间误判成 UTC 而失败。
export TZ=Asia/Shanghai
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/7jz-tests.XXXXXX)"
cp "$ROOT/tools/ParserTests.swift" "$TEST_DIR/main.swift"
swiftc -O "$ROOT/Sources/Model/Models.swift" "$ROOT/Sources/Model/CategoryStore.swift" \
  "$ROOT/Sources/Model/LedgerStore.swift" "$ROOT/Sources/Model/Accounts.swift" \
  "$ROOT/Sources/Model/SyncPayload.swift" "$ROOT/Sources/Parser/BillParser.swift" \
  "$ROOT/Sources/Services/OCRLayout.swift" \
  "$TEST_DIR/main.swift" -o "$TEST_DIR/tests"
"$TEST_DIR/tests"
