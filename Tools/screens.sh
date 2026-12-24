#!/bin/bash
# Opens every screen in the simulator with a sample model and takes a picture. Run after building for the simulator into build/.
set -u
cd "$(dirname "$0")/.."
mkdir -p screens
app=build/Build/Products/Release-iphonesimulator/Scanner3D.app
id=com.itsragnarok.scanner3d
xcrun simctl list devices available | grep -E "iPhone" | head -20
phone=$(xcrun simctl list devices available | grep -E "iPhone (16|17|15|14) Pro \(" | head -1 | grep -oE "[0-9A-F-]{36}")
echo "phone $phone"
xcrun simctl boot "$phone"; xcrun simctl bootstatus "$phone" -b > /dev/null
xcrun simctl install "$phone" "$app"
export SIMCTL_CHILD_DEMO_OUT="$PWD/screens"
shot() { # screen subject seconds [purpose] [distance]
  SIMCTL_CHILD_DEMO_SCREEN=$1 SIMCTL_CHILD_DEMO_SUBJECT=$2 SIMCTL_CHILD_DEMO_PURPOSE=${4:-print} SIMCTL_CHILD_DEMO_DISTANCE=${5:-1} xcrun simctl launch --terminate-running-process "$phone" $id > /dev/null || echo "FAILED to launch $1"
  sleep "$3"
  xcrun simctl io "$phone" screenshot --type=jpeg "screens/$1-$2${5:+-$5}.jpg" > /dev/null 2>&1
  xcrun simctl spawn "$phone" launchctl list 2>/dev/null | grep -q "$id" && echo "ok $1 $2" || echo "CRASHED $1 $2"
}
shot home person 12
shot empty person 5
shot pick person 7
shot pick building 7
shot purpose person 7
shot prepare person 7
shot prepare room 7
shot prepare building 7
shot capture person 34
shot capture person 14 print 1.7
shot capture object 14 print 0.6
shot process person 130
shot capture room 20
shot color building 8
shot points model 8
shot depth object 8
shot wire person 8
shot measure building 9
shot edit person 9
shot plan room 8
shot plan building 8
shot ar object 9
shot print person 12
shot print building 14
shot export person 8
shot files person 12
shot files building 12
shot process object 130
cp ~/Library/Logs/DiagnosticReports/Scanner3D*.ips screens/ 2>/dev/null
ls screens
