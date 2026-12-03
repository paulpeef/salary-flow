#!/bin/bash
# Прогон тестов расчётного ядра. Xcode не нужен — только Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/.."

BUILD=".build"
mkdir -p "$BUILD"

swiftc -O \
  Sources/Model/Settings.swift \
  Sources/Model/Engine.swift \
  Sources/Model/Holidays.swift Sources/Model/WorkCalendar.swift \
  Sources/Model/Formatting.swift Sources/Model/Backup.swift \
  Sources/Model/Mood.swift Sources/Model/MoodStats.swift \
  Sources/Model/Reminders.swift Sources/Model/Browsers.swift \
  Sources/Model/FocusTimer.swift Sources/Model/Snippets.swift \
  Sources/Support/Migration.swift \
  Sources/Support/Log.swift \
  Sources/Support/PrivacyMonitor.swift \
  Sources/Support/MeetingDelivery.swift Sources/Support/MeetingIndicator.swift Sources/Support/MeetingAccessibility.swift Sources/Support/MeetingChat.swift Sources/Support/MeetingZoomBanner.swift Tests/ZoomTileChecks.swift \
  Sources/UI/MeetingBlock.swift Sources/UI/MeetingExtraSettings.swift Sources/Support/MeetingProcessing.swift Sources/Support/MeetingRecorder.swift \
  Sources/Model/MeetingTranscript.swift Sources/Model/MeetingVoiceMatching.swift Sources/Support/MeetingReference.swift Sources/Support/MeetingGoogle.swift Tests/MeetingChecks.swift Tests/MeetingIntegrationChecks.swift \
  Tests/main.swift \
  -o "$BUILD/EngineTests"

SALARYFLOW_LOG_DIR="$(mktemp -d)/logs" \
SALARYFLOW_MOOD="$(mktemp -d)/test-mood.json" \
SALARYFLOW_TIMERS="$(mktemp -d)/test-timers.json" \
"$BUILD/EngineTests"
