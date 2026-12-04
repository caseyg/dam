#!/usr/bin/env bash
# Archives an iOS app and uploads it to App Store Connect for TestFlight, with
# plain xcodebuild and an App Store Connect API key. Works for any app: point
# it at the folder with the project.yml (XcodeGen) or the .xcodeproj.
#
#   testflight.sh [--check] [--project-dir DIR] [--scheme NAME]
#                 [--bundle-id ID] [--build-number N]
#
# Credentials come from ~/.config/appstoreconnect/env (or $ASC_ENV_FILE),
# never from the repository:
#   ASC_KEY_ID     the API key's ID
#   ASC_ISSUER_ID  the issuer ID shown above the keys in App Store Connect
#   TEAM_ID        the Apple Developer team ID
#   ASC_KEY_PATH   optional; defaults to
#                  ~/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8
#   TF_PROVISIONING_PROFILE  optional; the name of an App Store profile to
#                  sign with by hand. Needed when the key is not an Admin
#                  key, which Apple does not let sign automatically.
#   TF_SIGNING_KEYCHAIN      optional; a keychain holding the distribution
#                  certificate, unlocked with the password in
#                  ~/.config/appstoreconnect/signing-keychain-password
#
# --check validates the setup and contacts nobody.
# --bundle-id sets the APP_BUNDLE_ID build setting, so the app target's
# PRODUCT_BUNDLE_IDENTIFIER must be $(APP_BUNDLE_ID) for it to take effect.
set -euo pipefail

usage() { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; }

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
check_only=0
project_dir="${TF_PROJECT_DIR:-$script_dir/../App}"
scheme="${TF_SCHEME:-}"
bundle_id="${TF_BUNDLE_ID:-}"
build_number="${TF_BUILD_NUMBER:-}"

while [ $# -gt 0 ]; do
  case "$1" in
    --check) check_only=1 ;;
    --project-dir) project_dir="$2"; shift ;;
    --scheme) scheme="$2"; shift ;;
    --bundle-id) bundle_id="$2"; shift ;;
    --build-number) build_number="$2"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

problems=()
problem() { problems+=("$1"); }

# --- Tools and project -------------------------------------------------------
command -v xcodebuild >/dev/null || problem "xcodebuild not found: install Xcode."
if [ ! -d "$project_dir" ]; then
  problem "Project folder not found: $project_dir"
else
  project_dir="$(cd "$project_dir" && pwd)"
  if [ -f "$project_dir/project.yml" ] && ! command -v xcodegen >/dev/null; then
    problem "xcodegen not found (the project is generated from project.yml): brew install xcodegen"
  fi
  if [ ! -f "$project_dir/project.yml" ] && ! ls -d "$project_dir"/*.xcodeproj >/dev/null 2>&1; then
    problem "No project.yml or .xcodeproj in $project_dir"
  fi
fi

# --- Credentials ---------------------------------------------------------------
env_file="${ASC_ENV_FILE:-$HOME/.config/appstoreconnect/env}"
if [ -f "$env_file" ]; then
  set -a
  # shellcheck disable=SC1090
  . "$env_file"
  set +a
  for var in ASC_KEY_ID ASC_ISSUER_ID TEAM_ID; do
    if [ -z "${!var:-}" ]; then problem "$var is not set in $env_file"; fi
  done
else
  problem "Credentials file missing: $env_file, which must set ASC_KEY_ID, ASC_ISSUER_ID and TEAM_ID (start from env.example next to it)"
fi
key_path="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID:-<ASC_KEY_ID>}.p8}"
key_path="${key_path/#\~/$HOME}"
if [ ! -f "$key_path" ]; then
  problem "API key file missing: $key_path (download the .p8 when you create the key)"
elif [ -n "$(find "$key_path" -perm -044 2>/dev/null)" ]; then
  echo "warning: $key_path is readable by others; run: chmod 600 \"$key_path\"" >&2
fi

if [ ${#problems[@]} -gt 0 ]; then
  echo "TestFlight setup is incomplete:" >&2
  for p in "${problems[@]}"; do echo "  - $p" >&2; done
  echo "See packages/ios/README.md, section TestFlight." >&2
  exit 1
fi

# --- Project and scheme ------------------------------------------------------
cd "$project_dir"
if [ -f project.yml ]; then
  if [ "$check_only" = 1 ]; then
    echo "project.yml found; xcodegen will regenerate the project on upload."
  else
    xcodegen generate --quiet
  fi
fi
project="$(ls -d ./*.xcodeproj 2>/dev/null | head -n 1 || true)"
if [ -z "$project" ] && [ "$check_only" = 0 ]; then
  echo "No .xcodeproj in $project_dir after generation." >&2
  exit 1
fi
if [ -z "$scheme" ] && [ -n "$project" ]; then
  scheme="$(basename "$project" .xcodeproj)"
fi

if [ "$check_only" = 1 ]; then
  echo "TestFlight setup looks complete:"
  echo "  project dir  $project_dir"
  echo "  scheme       ${scheme:-<from the generated project>}"
  echo "  bundle id    ${bundle_id:-<from the project>}"
  echo "  team         $TEAM_ID"
  echo "  API key      $ASC_KEY_ID ($key_path)"
  echo "Nothing was sent to Apple; run without --check to upload."
  exit 0
fi

# --- Archive and upload ------------------------------------------------------
build_number="${build_number:-$(date -u +%Y%m%d%H%M)}"
auth=(
  -allowProvisioningUpdates
  -authenticationKeyPath "$key_path"
  -authenticationKeyID "$ASC_KEY_ID"
  -authenticationKeyIssuerID "$ASC_ISSUER_ID"
)
overrides=(
  "DEVELOPMENT_TEAM=$TEAM_ID"
  "CODE_SIGN_STYLE=Automatic"
  "CURRENT_PROJECT_VERSION=$build_number"
)
if [ -n "$bundle_id" ]; then overrides+=("APP_BUNDLE_ID=$bundle_id"); fi

# The archive goes where Xcode's Organizer finds it.
archive="$HOME/Library/Developer/Xcode/Archives/$(date +%Y-%m-%d)/$scheme $build_number.xcarchive"
work="$(mktemp -d "${TMPDIR:-/tmp}/testflight.XXXXXX")"
trap 'rm -rf "$work"' EXIT

echo "Archiving $scheme, build $build_number…"
xcodebuild archive \
  -project "$project" -scheme "$scheme" -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$archive" \
  "${auth[@]}" "${overrides[@]}"

signing="<key>signingStyle</key><string>automatic</string>"
if [ -n "${TF_PROVISIONING_PROFILE:-}" ]; then
  app_id="${bundle_id:-$(/usr/libexec/PlistBuddy -c 'Print :ApplicationProperties:CFBundleIdentifier' "$archive/Info.plist")}"
  signing="<key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Apple Distribution</string>
  <key>provisioningProfiles</key><dict><key>$app_id</key><string>$TF_PROVISIONING_PROFILE</string></dict>"
  password_file="$HOME/.config/appstoreconnect/signing-keychain-password"
  if [ -n "${TF_SIGNING_KEYCHAIN:-}" ] && [ -f "$password_file" ]; then
    security unlock-keychain -p "$(cat "$password_file")" "$TF_SIGNING_KEYCHAIN"
  fi
fi

cat > "$work/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  $signing
  <key>teamID</key><string>$TEAM_ID</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
EOF

echo "Uploading to App Store Connect…"
xcodebuild -exportArchive \
  -archivePath "$archive" -exportOptionsPlist "$work/ExportOptions.plist" \
  -exportPath "$work/export" "${auth[@]}"

echo "Uploaded $scheme build $build_number. It shows in TestFlight once Apple has processed it (usually 5–30 minutes)."
echo "Archive: $archive"
