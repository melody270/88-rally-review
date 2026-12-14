#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")" && pwd)"
build_dir="$project_dir/.build"
output_dir="${OUTPUT_DIR:-$project_dir/../outputs}"
app="$output_dir/88复盘台.app"
archive="$output_dir/88复盘台-Mac.zip"

mkdir -p "$build_dir/module-cache" "$app/Contents/MacOS"
swiftc -swift-version 6 -target arm64-apple-macosx15.0 -whole-module-optimization -O -parse-as-library \
    -module-cache-path "$build_dir/module-cache" \
    "$project_dir/Sources/SourceScore.swift" "$project_dir/Sources/FileDrop.swift" "$project_dir/Sources/Media.swift" \
    "$project_dir/Sources/Scoreboard.swift" "$project_dir/Sources/PointDetector.swift" \
    "$project_dir/Sources/BlurBallDetector.swift" "$project_dir/Sources/TT3DSegmentation.swift" \
    "$project_dir/Sources/BallPlayback.swift" "$project_dir/Sources/BallFlight.swift" "$project_dir/Sources/BallView.swift" \
    "$project_dir/Sources/EndTrackRefiner.swift" "$project_dir/Sources/FinalStrokeDetector.swift" \
    "$project_dir/Sources/ScoreSamples.swift" "$project_dir/Sources/ScoringQueue.swift" "$project_dir/Sources/ScoringPane.swift" \
    "$project_dir/Sources/PointSequence.swift" \
    "$project_dir/Sources/BallLanding.swift" "$project_dir/Sources/BallTrail.swift" \
    "$project_dir/Sources/SwingDetector.swift" "$project_dir/Sources/ContactAudio.swift" "$project_dir/Sources/ContactReview.swift" \
    "$project_dir/Sources/ServeActivityDetector.swift" \
    "$project_dir/Sources/RallyReconstruction.swift" \
    "$project_dir/Sources/RallySequenceView.swift" \
    "$project_dir/Sources/MatchAnalysis.swift" "$project_dir/Sources/MatchReview.swift" \
    "$project_dir/Sources/StudioModel.swift" "$project_dir/Sources/StudioApp.swift" \
    -o "$build_dir/RallyStudio"
mv -f "$build_dir/RallyStudio" "$app/Contents/MacOS/RallyStudio"
cp "$project_dir/Info.plist" "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Resources"
cp "$project_dir/LICENSE" "$app/Contents/Resources/LICENSE"
cp "$project_dir/Assets/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
ditto -c -k --keepParent "$app" "$archive"
printf '%s\n' "$app" "$archive"
