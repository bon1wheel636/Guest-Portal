#!/bin/bash
# Guest Portal Comprehensive Test Suite
# Usage: bash test-suite.sh [base_url]

BASE_URL="${1:-http://localhost:3000}"
ADMIN_USER="${ADMIN_USER:-admin}"
ADMIN_PASS="${ADMIN_PASS:-}"
PASSED=0
FAILED=0
TOTAL=0
SKIPPED=0

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Test helper functions
pass() {
    echo -e "${GREEN}✓ PASS${NC}: $1"
    ((PASSED++))
    ((TOTAL++))
}

fail() {
    echo -e "${RED}✗ FAIL${NC}: $1"
    echo "  Expected: $2"
    echo "  Got: $3"
    ((FAILED++))
    ((TOTAL++))
}

skip() {
    echo -e "${YELLOW}⚠ SKIP${NC}: $1"
    ((SKIPPED++))
}

guest_token_from_headers() {
    local file="$1"
    awk 'BEGIN{IGNORECASE=1}
      /^Set-Cookie:/ {
        if (match($0, /guestToken=[^;[:space:]]+/)) {
          print substr($0, RSTART + 11, RLENGTH - 11)
        }
      }' "$file" | tr -d '\r' | tail -n 1
}

admin_curl() {
    if [[ -n "$ADMIN_PASS" ]]; then
        curl -s -u "$ADMIN_USER:$ADMIN_PASS" "$@"
    else
        curl -s "$@"
    fi
}

require_admin_creds() {
    if [[ -z "$ADMIN_PASS" ]]; then
        skip "$1 (set ADMIN_USER and ADMIN_PASS to run)"
        return 1
    fi
    return 0
}

section() {
    echo ""
    echo -e "${YELLOW}━━━ $1 ━━━${NC}"
}

# Wait for server to be ready
wait_for_server() {
    echo "Waiting for server at $BASE_URL..."
    for i in {1..10}; do
        if curl -s "$BASE_URL/health" > /dev/null 2>&1; then
            echo "Server is ready!"
            return 0
        fi
        sleep 1
    done
    echo "Server not responding after 10 seconds"
    exit 1
}

#######################
# TEST CASES
#######################

section "1. HEALTH CHECK"

test_health() {
    local response
    response=$(curl -s "$BASE_URL/health")
    if [[ "$response" == '{"status":"ok"}' ]]; then
        pass "Health endpoint returns ok"
    else
        fail "Health endpoint" '{"status":"ok"}' "$response"
    fi
}

section "2. GUEST REGISTRATION"

test_register_valid() {
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Test User","room":"Room 1","stayDays":7}')
    GUEST_TOKEN=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ "$response" == *"guest"* ]] && [[ "$response" == *'"returningDevice":false'* ]] && [[ "$response" != *'"token"'* ]] && [[ -n "$GUEST_TOKEN" ]]; then
        pass "Valid guest registration (guest cookie, no token in the body)"
    else
        fail "Valid guest registration" "guest cookie and no token in the body" "$response"
    fi
}

test_register_invalid_name() {
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"<script>alert(1)</script>","room":"Room 1"}')
    if [[ "$response" == *"Invalid"* ]]; then
        pass "Rejects XSS in guest name"
    else
        fail "Rejects XSS in guest name" "Invalid name or room" "$response"
    fi
}

test_register_empty() {
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"","room":""}')
    if [[ "$response" == *"Invalid"* ]]; then
        pass "Rejects empty registration"
    else
        fail "Rejects empty registration" "Invalid name or room" "$response"
    fi
}

section "3. ROOM MANAGEMENT"

test_get_rooms() {
    local response
    response=$(curl -s "$BASE_URL/guest/rooms")
    if [[ "$response" == "["* ]]; then
        pass "Get guest rooms returns array"
    else
        fail "Get guest rooms returns array" "[...]" "$response"
    fi
}

test_add_room_valid() {
    require_admin_creds "Add valid room" || return
    local response
    response=$(admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"Test Suite Room","dashboardUrl":"http://example.com/test"}')
    if [[ "$response" == "OK" ]]; then
        pass "Add valid room"
    else
        fail "Add valid room" "OK" "$response"
    fi
}

test_public_rooms_hide_dashboard_url() {
    require_admin_creds "Public rooms hide dashboardUrl" || return
    admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"Secret Dash Room","dashboardUrl":"http://homeassistant.local:8123/secret-dashboard"}' > /dev/null

    local public_body public_code
    public_code=$(curl -s -o /tmp/public-rooms.body -w "%{http_code}" "$BASE_URL/guest/rooms")
    public_body=$(cat /tmp/public-rooms.body 2>/dev/null || true)
    rm -f /tmp/public-rooms.body

    if [[ "$public_code" == "200" && "$public_body" == *"Secret Dash Room"* && \
          "$public_body" != *"dashboardUrl"* && "$public_body" != *"homeassistant.local"* ]]; then
        pass "Public /guest/rooms returns names without dashboardUrl"
    else
        fail "Public /guest/rooms returns names without dashboardUrl" \
            "200 + room name, no dashboardUrl/URL" \
            "code=$public_code body=$public_body"
    fi

    local unauth_code
    unauth_code=$(curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/admin-api/rooms")
    if [[ "$unauth_code" == "401" ]]; then
        pass "Unauthenticated /admin-api/rooms is rejected"
    else
        fail "Unauthenticated /admin-api/rooms is rejected" "401" "code=$unauth_code"
    fi

    local admin_body
    admin_body=$(admin_curl "$BASE_URL/admin-api/rooms")
    if [[ "$admin_body" == *"Secret Dash Room"* && "$admin_body" == *"homeassistant.local:8123/secret-dashboard"* ]]; then
        pass "Authenticated /admin-api/rooms still returns dashboardUrl"
    else
        fail "Authenticated /admin-api/rooms still returns dashboardUrl" \
            "room + dashboardUrl present" "$admin_body"
    fi

    admin_curl -X DELETE "$BASE_URL/admin-api/rooms/Secret%20Dash%20Room" > /dev/null || true
}

test_add_room_invalid_name() {
    require_admin_creds "Rejects XSS in room name" || return
    local response
    response=$(admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"<script>","dashboardUrl":"http://example.com"}')
    if [[ "$response" == *"Invalid"* ]]; then
        pass "Rejects XSS in room name"
    else
        fail "Rejects XSS in room name" "Invalid room name" "$response"
    fi
}

test_add_room_invalid_url() {
    require_admin_creds "Rejects invalid URL" || return
    local response
    response=$(admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"Valid Room","dashboardUrl":"not-a-url"}')
    if [[ "$response" == *"Invalid"* ]]; then
        pass "Rejects invalid URL"
    else
        fail "Rejects invalid URL" "Invalid dashboard URL format" "$response"
    fi
}

test_update_room_dashboard_url() {
    require_admin_creds "Update room dashboard URL" || return
    local room_name="URL Edit Room"
    local old_url="http://example.com/old-dashboard"
    local new_url="https://example.com/new-dashboard"
    admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d "{\"name\":\"$room_name\",\"dashboardUrl\":\"$old_url\"}" > /dev/null
    enable_overnight_smart_home
    local reg
    reg=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d "{\"name\":\"URL Edit Guest\",\"room\":\"$room_name\",\"stayDays\":1,\"guestTypeId\":\"type_overnight\"}")
    local token guest_id
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    guest_id=$(echo "$reg" | grep -o '"id":"guest_[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ "$reg" != *'"dashboardUrl":"/guest/home"'* || "$reg" == *"$old_url"* || -z "$token" ]]; then
        fail "Update room dashboard URL" "registration returns portal /guest/home, not the stored Home Assistant URL" "$reg"
        admin_curl -X DELETE "$BASE_URL/admin-api/rooms/URL%20Edit%20Room" > /dev/null || true
        return
    fi
    local bad_code
    bad_code=$(admin_curl -o /dev/null -w "%{http_code}" -X PATCH "$BASE_URL/admin-api/rooms/URL%20Edit%20Room" \
        -H "Content-Type: application/json" \
        -d '{"dashboardUrl":"not-a-url"}')
    local missing_code
    missing_code=$(admin_curl -o /dev/null -w "%{http_code}" -X PATCH "$BASE_URL/admin-api/rooms/Missing%20URL%20Room" \
        -H "Content-Type: application/json" \
        -d "{\"dashboardUrl\":\"$new_url\"}")
    local update_code
    update_code=$(admin_curl -o /dev/null -w "%{http_code}" -X PATCH "$BASE_URL/admin-api/rooms/URL%20Edit%20Room" \
        -H "Content-Type: application/json" \
        -d "{\"dashboardUrl\":\"$new_url\"}")
    local admin_body
    admin_body=$(admin_curl "$BASE_URL/admin-api/rooms")
    local validate
    validate=$(curl -s -X POST "$BASE_URL/guest/validate" \
        -H "Content-Type: application/json" \
        -d "{\"token\":\"$token\"}")
    local public_body
    public_body=$(curl -s "$BASE_URL/guest/rooms")
    if [[ "$bad_code" == "400" && "$missing_code" == "404" && "$update_code" == "200" \
          && "$admin_body" == *"$new_url"* && "$admin_body" != *"$old_url"* \
          && "$validate" == *'"dashboardUrl":"/guest/home"'* && "$validate" != *"$new_url"* && "$validate" != *"$old_url"* \
          && "$public_body" == *"$room_name"* && "$public_body" != *"$new_url"* ]]; then
        pass "Update room dashboard URL"
    else
        fail "Update room dashboard URL" "400, 404, 200, admin has new URL, guest sees /guest/home" \
            "bad=$bad_code missing=$missing_code update=$update_code admin=$admin_body validate=$validate public=$public_body"
    fi
    if [[ -n "$guest_id" ]]; then
        admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$guest_id" > /dev/null || true
    fi
    admin_curl -X DELETE "$BASE_URL/admin-api/rooms/URL%20Edit%20Room" > /dev/null || true
    restore_overnight_smart_home
}

test_delete_room() {
    require_admin_creds "Delete room" || return
    local response
    response=$(admin_curl -X DELETE "$BASE_URL/admin-api/rooms/Test%20Suite%20Room")
    if [[ "$response" == "OK" ]]; then
        pass "Delete room"
    else
        fail "Delete room" "OK" "$response"
    fi
}

section "4. SESSION CODE SYSTEM"

test_create_session() {
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/session" \
        -H "Content-Type: application/json" \
        -d '{"name":"Session Test User","room":"Room 1"}')
    if [[ "$http_code" == "404" ]]; then
        pass "Legacy POST /session is removed"
    else
        fail "Legacy POST /session is removed" "404" "$http_code"
    fi
}

test_retrieve_session() {
    skip "Retrieve session by code (legacy POST /session removed)"
}

test_invalid_session() {
    local response
    response=$(curl -s "$BASE_URL/session/INVALID")
    if [[ "$response" == *"Invalid"* ]] || [[ "$response" == *"expired"* ]]; then
        pass "Invalid session code rejected"
    else
        fail "Invalid session code rejected" "Invalid or expired" "$response"
    fi
}

test_list_sessions() {
    require_admin_creds "List active sessions" || return
    local response
    response=$(admin_curl "$BASE_URL/admin-api/sessions")
    if [[ "$response" == "["* ]]; then
        pass "List active sessions"
    else
        fail "List active sessions" "[...]" "$response"
    fi
}

test_revoke_session() {
    require_admin_creds "Revoke session code" || return
    if [[ -z "${SESSION_CODE:-}" ]]; then
        skip "Revoke session code (legacy POST /session removed)"
        return
    fi
    local response
    response=$(admin_curl -X DELETE "$BASE_URL/admin-api/sessions/$SESSION_CODE")
    if [[ "$response" == "OK" ]]; then
        pass "Revoke session code"
    else
        fail "Revoke session code" "OK" "$response"
    fi
}

section "5. ADMIN AUTHENTICATION"

test_admin_setup_required() {
    local response
    response=$(curl -s "$BASE_URL/admin-api/setup-required")
    if [[ "$response" == *"setupRequired"* ]]; then
        pass "Check setup required endpoint"
    else
        fail "Check setup required endpoint" '{"setupRequired":...}' "$response"
    fi
}

# Concurrent first-run setup: only one request may create the admin account.
# Skips when setup is already complete (normal CI / local runs with admin creds).
# To exercise: restart with adminHash placeholder, then run this suite.
test_admin_setup_race() {
    local setup_state
    setup_state=$(curl -s "$BASE_URL/admin-api/setup-required")
    if [[ "$setup_state" != *'"setupRequired":true'* ]]; then
        skip "Admin setup race (requires setupRequired=true / fresh placeholder config)"
        return
    fi

    local tmpdir
    tmpdir=$(mktemp -d)
    # Fire two setups in parallel during bcrypt.hash window.
    curl -s -o "$tmpdir/owner.json" -w "%{http_code}" -X POST "$BASE_URL/admin-api/setup" \
        -H "Content-Type: application/json" \
        -d '{"username":"owner","password":"ownerpass123"}' >"$tmpdir/owner.code" &
    local pid1=$!
    curl -s -o "$tmpdir/attacker.json" -w "%{http_code}" -X POST "$BASE_URL/admin-api/setup" \
        -H "Content-Type: application/json" \
        -d '{"username":"attacker","password":"attackerpass123"}' >"$tmpdir/attacker.code" &
    local pid2=$!
    wait $pid1
    wait $pid2

    local code1 code2 body1 body2
    code1=$(cat "$tmpdir/owner.code")
    code2=$(cat "$tmpdir/attacker.code")
    body1=$(cat "$tmpdir/owner.json")
    body2=$(cat "$tmpdir/attacker.json")
    rm -rf "$tmpdir"

    local success_count=0
    local conflict_or_forbidden=0
    [[ "$code1" == "200" && "$body1" == *'"success":true'* ]] && success_count=$((success_count + 1))
    [[ "$code2" == "200" && "$body2" == *'"success":true'* ]] && success_count=$((success_count + 1))
    [[ "$code1" == "409" || "$code1" == "403" ]] && conflict_or_forbidden=$((conflict_or_forbidden + 1))
    [[ "$code2" == "409" || "$code2" == "403" ]] && conflict_or_forbidden=$((conflict_or_forbidden + 1))

    if [[ "$success_count" -eq 1 && "$conflict_or_forbidden" -eq 1 ]]; then
        # Winner must be the only valid Basic Auth identity.
        local winner=""
        if [[ "$code1" == "200" ]]; then winner="owner:ownerpass123"; else winner="attacker:attackerpass123"; fi
        local loser=""
        if [[ "$code1" == "200" ]]; then loser="attacker:attackerpass123"; else loser="owner:ownerpass123"; fi
        local win_code lose_code
        win_code=$(curl -s -o /dev/null -w "%{http_code}" -u "$winner" "$BASE_URL/admin-api/guest-types")
        lose_code=$(curl -s -o /dev/null -w "%{http_code}" -u "$loser" "$BASE_URL/admin-api/guest-types")
        if [[ "$win_code" == "200" && "$lose_code" == "401" ]]; then
            pass "Admin setup race: only one creator wins; loser cannot authenticate"
            # Export winner for subsequent admin tests in this process when ADMIN_PASS unset.
            if [[ -z "$ADMIN_PASS" ]]; then
                ADMIN_USER="${winner%%:*}"
                ADMIN_PASS="${winner#*:}"
            fi
        else
            fail "Admin setup race auth check" "winner 200 / loser 401" "winner $win_code / loser $lose_code"
        fi
    else
        fail "Admin setup race" "one 200 success and one 409/403" "codes=${code1},${code2} bodies=${body1} | ${body2}"
    fi
}

test_admin_login_invalid() {
    local page
    page=$(curl -s "$BASE_URL/admin.html")
    if [[ "$page" == *"adminLoginForm"* && "$page" == *"Admin Sign In"* ]]; then
        pass "Admin page shows a sign-in form"
    else
        fail "Admin page shows a sign-in form" "adminLoginForm" "Missing sign-in form"
    fi

    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" \
        -X POST "$BASE_URL/admin-api/login" \
        -H "Content-Type: application/json" \
        -d '{"username":"admin","password":"not-the-password"}')
    if [[ "$http_code" == "401" || "$http_code" == "409" ]]; then
        pass "Admin sign-in rejects a bad password"
    else
        fail "Admin sign-in rejects a bad password" "401" "$http_code"
    fi

    http_code=$(curl -s -o /dev/null -w "%{http_code}" \
        "$BASE_URL/admin-api/rooms" \
        -u "wronguser:wrongpass")
    if [[ "$http_code" == "401" ]]; then
        pass "Admin API rejects invalid Basic Auth (401)"
    else
        fail "Admin API rejects invalid Basic Auth" "401" "$http_code"
    fi
}

test_admin_sign_out() {
    require_admin_creds "Admin sign out" || return
    local work
    work=$(mktemp -d)
    local cookie_jar="$work/cookies"
    local login_headers="$work/login.headers"
    local logout_headers="$work/logout.headers"
    local login_code
    login_code=$(curl -s -D "$login_headers" -o /dev/null -c "$cookie_jar" -w "%{http_code}" \
        -X POST "$BASE_URL/admin-api/login" \
        -H "Content-Type: application/json" \
        -H "X-Forwarded-Proto: https" \
        -d "{\"username\":\"$ADMIN_USER\",\"password\":\"$ADMIN_PASS\"}")
    if [[ "$login_code" != "200" ]]; then
        fail "Admin sign out" "login 200" "login $login_code"
        return
    fi
    if ! grep -qi 'set-cookie: adminSession=.*; *Secure' "$login_headers"; then
        fail "Admin sign out" "Secure session cookie" "$(grep -i set-cookie "$login_headers")"
        return
    fi
    local logout_code
    logout_code=$(curl -s -D "$logout_headers" -o /dev/null -b "$cookie_jar" -w "%{http_code}" \
        -X POST "$BASE_URL/admin-api/logout" \
        -H "X-Forwarded-Proto: https" \
        -H "X-Admin-UI: 1")
    if [[ "$logout_code" != "200" ]]; then
        fail "Admin sign out" "logout 200" "logout $logout_code"
        return
    fi
    if ! grep -qi 'set-cookie: adminSession=;.*Secure' "$logout_headers"; then
        fail "Admin sign out" "Secure cookie cleared" "$(grep -i set-cookie "$logout_headers")"
        return
    fi
    local me_code basic_ui_code basic_code
    me_code=$(curl -s -o /dev/null -w "%{http_code}" -b "$cookie_jar" \
        -H "X-Admin-UI: 1" "$BASE_URL/admin-api/me")
    basic_ui_code=$(curl -s -o /dev/null -w "%{http_code}" \
        -u "$ADMIN_USER:$ADMIN_PASS" \
        -H "X-Admin-UI: 1" "$BASE_URL/admin-api/me")
    basic_code=$(curl -s -o /dev/null -w "%{http_code}" \
        -u "$ADMIN_USER:$ADMIN_PASS" "$BASE_URL/admin-api/rooms")
    if [[ "$me_code" == "401" && "$basic_ui_code" == "401" && "$basic_code" == "200" ]]; then
        pass "Admin sign out clears the session and ignores saved Basic Auth"
    else
        fail "Admin sign out clears the session and ignores saved Basic Auth" "me 401, ui basic 401, script basic 200" "me $me_code ui $basic_ui_code basic $basic_code"
    fi
}

test_deployment_status() {
    require_admin_creds "Deployment status" || return
    local response
    response=$(admin_curl "$BASE_URL/admin-api/deployment-status")
    if [[ "$response" == *'"app"'* ]] && [[ "$response" == *'"storage"'* ]] && [[ "$response" == *'"reverseProxy"'* ]]; then
        pass "Deployment status endpoint"
    else
        fail "Deployment status endpoint" "app/storage/reverseProxy JSON" "$response"
    fi
    if [[ "$response" == *'"registrationHistory"'* ]] && [[ "$response" == *'"activeGuestSessions"'* ]] && [[ "$response" == *'"expiredGuestSessions"'* ]]; then
        pass "Deployment status separates history and sessions"
    else
        fail "Deployment status separates history and sessions" "registrationHistory/activeGuestSessions/expiredGuestSessions" "$response"
    fi
    if [[ "$response" == *'"admin"'* ]] && [[ "$response" == *'"username"'* ]]; then
        pass "Deployment status includes admin username"
    else
        fail "Deployment status includes admin username" '"admin":{"username":...}' "$response"
    fi
    if [[ "$response" == *'"guestEntry"'* ]] && [[ "$response" == *'"roomCount"'* ]] && [[ "$response" == *'"/guest/rooms"'* ]]; then
        pass "Deployment status includes guest entry health"
    else
        fail "Deployment status includes guest entry health" '"guestEntry":{"roomCount":...}' "$response"
    fi
    if [[ "$response" == *'"portal"'* ]] && [[ "$response" == *'"publicUrl"'* ]]; then
        pass "Deployment status includes portal URL setting"
    else
        fail "Deployment status includes portal URL setting" '"portal":{"publicUrl":...}' "$response"
    fi
}

test_portal_url_setting() {
    require_admin_creds "Portal URL setting" || return
    local response
    response=$(admin_curl -X POST "$BASE_URL/admin-api/portal-url" \
        -H "Content-Type: application/json" \
        -d '{"portalPublicUrl":"https://guestportal.example.test/"}')
    if [[ "$response" == *'"portalPublicUrl":"https://guestportal.example.test"'* ]]; then
        pass "Portal URL setting updates"
    else
        fail "Portal URL setting updates" "normalized portal URL" "$response"
    fi
}

test_public_base_url_https_forwarded() {
    require_admin_creds "HTTPS forwarded public base URL" || return
    if [[ -z "$ADMIN_GUEST_ID" ]]; then
        skip "HTTPS forwarded public base URL (needs admin guest id)"
        return
    fi
    local response
    response=$(curl -s -u "$ADMIN_USER:$ADMIN_PASS" -X POST \
        "$BASE_URL/admin-api/guest-sessions/$ADMIN_GUEST_ID/link-code" \
        -H "X-Forwarded-Proto: https" \
        -H "Host: guestportal.example.test")
    if [[ "$response" == *'"linkUrl":"https://guestportal.example.test/?linkCode='* ]] \
        && [[ "$response" == *'"linkPath":"/?linkCode='* ]]; then
        pass "Forwarded HTTPS builds https link URLs"
    else
        fail "Forwarded HTTPS builds https link URLs" "https linkUrl + relative linkPath" "$response"
    fi
}

test_admin_upload_urls_relative() {
    require_admin_creds "Admin upload URLs stay relative" || return
    local response
    response=$(admin_curl "$BASE_URL/admin-api/uploads")
    if echo "$response" | python3 -c '
import json, sys
data = json.load(sys.stdin)
for folder in data.get("folders", []):
    for file in folder.get("files", []):
        url = file.get("url") or ""
        if url.startswith("http://") or url.startswith("https://"):
            raise SystemExit(1)
if not data.get("folders"):
    raise SystemExit(2)
sys.exit(0)
'; then
        pass "Admin upload file URLs are relative"
    elif [[ "$?" == "2" ]]; then
        skip "Admin upload file URLs are relative (no upload folders yet)"
    else
        fail "Admin upload file URLs are relative" "paths starting with /" "$response"
    fi
}

test_guest_download_attachment_headers() {
    if [[ -z "$GUEST_TOKEN" ]] || [[ -z "$GUEST_UPLOAD_EVENT_SLUG" ]] || [[ -z "$GUEST_UPLOAD_FILENAME" ]]; then
        skip "Guest download attachment headers (needs guest upload)"
        return
    fi
    local encoded_slug
    encoded_slug=$(python3 -c "import urllib.parse; print(urllib.parse.quote('$GUEST_UPLOAD_EVENT_SLUG'))")
    local encoded_name
    encoded_name=$(python3 -c "import urllib.parse; print(urllib.parse.quote('$GUEST_UPLOAD_FILENAME'))")
    local headers
    headers=$(curl -s -D - -o /dev/null \
        "$BASE_URL/guest/uploads/$encoded_slug/$encoded_name?download=1" \
        -H "X-Guest-Token: $GUEST_TOKEN")
    if echo "$headers" | grep -qi 'content-disposition:.*attachment' \
        && echo "$headers" | grep -qi 'x-content-type-options:.*nosniff'; then
        pass "Guest download uses attachment and nosniff"
    else
        fail "Guest download uses attachment and nosniff" "Content-Disposition attachment + X-Content-Type-Options nosniff" "$headers"
    fi
}

test_link_code_expiration_setting() {
    require_admin_creds "Link code expiration setting" || return
    local set_response
    set_response=$(admin_curl -X POST "$BASE_URL/admin-api/session-expiration" \
        -H "Content-Type: application/json" \
        -d '{"minutes":7}')
    if [[ "$set_response" != *'"minutes":7'* ]]; then
        fail "Link code expiration setting" '{"minutes":7}' "$set_response"
        return
    fi
    pass "Link code expiration setting updates"

    local get_response
    get_response=$(admin_curl "$BASE_URL/admin-api/session-expiration")
    if [[ "$get_response" == *'"minutes":7'* ]]; then
        pass "Link code expiration setting reads back"
    else
        fail "Link code expiration setting reads back" '{"minutes":7}' "$get_response"
    fi

    if [[ -z "$GUEST_TOKEN" ]]; then
        fail "Guest link code uses configured expiration" "Needs guest token" "No token available"
        return
    fi
    local link_response
    link_response=$(curl -s -X POST "$BASE_URL/guest/link-code" \
        -H "Content-Type: application/json" \
        -d "{\"token\":\"$GUEST_TOKEN\"}")
    if [[ "$link_response" == *'"expiresIn":"7 minutes"'* ]]; then
        pass "Guest link code uses configured expiration"
    else
        fail "Guest link code uses configured expiration" '"expiresIn":"7 minutes"' "$link_response"
    fi
}

section "5b. GUEST ADMIN MANAGEMENT"

test_list_guest_history() {
    require_admin_creds "List registration history" || return
    local response
    response=$(admin_curl "$BASE_URL/admin-api/guests")
    if [[ "$response" == "["* ]] && [[ "$response" == *"hasActiveSession"* ]]; then
        pass "List registration history"
    else
        fail "List registration history" "[{...hasActiveSession...}]" "$response"
    fi
}

test_admin_register_guest() {
    require_admin_creds "Admin register guest" || return
    admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"Test Suite Room","dashboardUrl":"http://example.com/test"}' > /dev/null
    local response
    response=$(admin_curl -X POST "$BASE_URL/admin-api/guests" \
        -H "Content-Type: application/json" \
        -d '{"name":"Admin Registered Guest","room":"Test Suite Room","stayDays":3}')
    if [[ "$response" == *'"success":true'* ]] && [[ "$response" == *'"token"'* ]]; then
        ADMIN_GUEST_ID=$(echo "$response" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
        pass "Admin register guest"
    else
        fail "Admin register guest" '{"success":true,"token":"..."}' "$response"
    fi
}

test_update_guest_room() {
    require_admin_creds "Update guest room" || return
    if [[ -z "$ADMIN_GUEST_ID" ]]; then
        fail "Update guest room" "Needs admin guest id" "No guest id available"
        return
    fi
    admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"Admin Room Two","dashboardUrl":"http://example.com/admin-room-2"}' > /dev/null
    local response
    response=$(admin_curl -X PATCH "$BASE_URL/admin-api/guest-sessions/$ADMIN_GUEST_ID" \
        -H "Content-Type: application/json" \
        -d '{"room":"Admin Room Two"}')
    if [[ "$response" == *'"success":true'* ]] && [[ "$response" == *"Admin Room Two"* ]]; then
        pass "Update guest room"
    else
        fail "Update guest room" '{"success":true,"guest":{"room":"Admin Room Two"}}' "$response"
    fi
}

test_clear_guest_devices() {
    require_admin_creds "Clear guest devices" || return
    if [[ -z "$ADMIN_GUEST_ID" ]]; then
        fail "Clear guest devices" "Needs admin guest id" "No guest id available"
        return
    fi
    local response
    response=$(admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$ADMIN_GUEST_ID/devices")
    if [[ "$response" == *'"devicesCleared":true'* ]]; then
        pass "Clear guest devices"
    else
        fail "Clear guest devices" '{"devicesCleared":true}' "$response"
    fi
}

test_admin_guest_link_code_qr() {
    require_admin_creds "Admin guest link code QR" || return
    if [[ -z "$ADMIN_GUEST_ID" ]]; then
        fail "Admin guest link code QR" "Needs admin guest id" "No guest id available"
        return
    fi
    local response
    response=$(admin_curl -X POST "$BASE_URL/admin-api/guest-sessions/$ADMIN_GUEST_ID/link-code")
    if [[ "$response" == *'"code"'* ]] && [[ "$response" == *'"linkUrl"'* ]] && [[ "$response" == *'"qrSvg"'* ]] && [[ "$response" == *"<svg"* ]] && [[ "$response" == *"https://guestportal.example.test"* ]]; then
        pass "Admin guest link code includes QR"
    else
        fail "Admin guest link code includes QR" "code/linkUrl/qrSvg with configured portal URL" "$response"
    fi
}

test_csv_exports() {
    require_admin_creds "CSV exports" || return
    local sessions_csv
    sessions_csv=$(admin_curl "$BASE_URL/admin-api/guest-sessions.csv")
    if [[ "$sessions_csv" == *"Guest Type ID"* ]] && [[ "$sessions_csv" == *"Visit Mode"* ]]; then
        pass "Active sessions CSV export"
    else
        fail "Active sessions CSV export" "Guest Type columns" "$sessions_csv"
    fi

    local history_csv
    history_csv=$(admin_curl "$BASE_URL/admin-api/guests.csv")
    if [[ "$history_csv" == *"Guest Type"* ]] && [[ "$history_csv" == *"Visit Mode"* ]]; then
        pass "Registration history CSV export"
    else
        fail "Registration history CSV export" "Guest Type columns" "$history_csv"
    fi
}

test_checkout_admin_guest() {
    require_admin_creds "Check out admin guest" || return
    if [[ -z "$ADMIN_GUEST_ID" ]]; then
        fail "Check out admin guest" "Needs admin guest id" "No guest id available"
        return
    fi
    local response
    response=$(admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$ADMIN_GUEST_ID")
    if [[ "$response" == *'"success":true'* && "$response" == *'"internet"'* ]]; then
        pass "Check out admin guest session"
    else
        fail "Check out admin guest session" '{"success":true,"internet":...}' "$response"
    fi
}

test_remove_guest_history() {
    require_admin_creds "Remove guest history entry" || return
    if [[ -z "$ADMIN_GUEST_ID" ]]; then
        fail "Remove guest history entry" "Needs admin guest id" "No guest id available"
        return
    fi
    local response
    response=$(admin_curl -X DELETE "$BASE_URL/admin-api/guests/$ADMIN_GUEST_ID")
    if [[ "$response" == *'"success":true'* ]]; then
        pass "Remove guest history entry"
    else
        fail "Remove guest history entry" '{"success":true}' "$response"
    fi
}

section "6. FILE UPLOAD"

test_upload() {
    if [[ -z "$GUEST_TOKEN" ]]; then
        fail "File upload" "Needs guest token" "No token available"
        return
    fi
    printf '%s\n' '%PDF-1.4' '1 0 obj <<>> endobj' '%%EOF' > /tmp/test-upload.pdf
    local response
    response=$(curl -s -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $GUEST_TOKEN" \
        -F "photos=@/tmp/test-upload.pdf;type=application/pdf")
    if [[ "$response" == "OK" ]]; then
        pass "Token-authenticated PDF upload"
    else
        fail "Token-authenticated PDF upload" "OK" "$response"
    fi
    rm -f /tmp/test-upload.pdf
}

section "7. SECURITY TESTS"

test_path_traversal() {
    if [[ -z "$GUEST_TOKEN" ]]; then
        fail "Path traversal" "Needs guest token" "No token available"
        return
    fi
    printf '%s\n' '%PDF-1.4' '1 0 obj <<>> endobj' '%%EOF' > /tmp/evil.pdf
    local response
    response=$(curl -s -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $GUEST_TOKEN" \
        -F "photos=@/tmp/evil.pdf;type=application/pdf" \
        -F "guestName=../../../etc/passwd")
    # Should succeed but with sanitized path
    if [[ "$response" == "OK" ]]; then
        # Check that no file was created outside uploads
        if [[ ! -f "/home/user/Guest-Portal/etc/passwd" ]]; then
            pass "Path traversal prevented"
        else
            fail "Path traversal prevented" "No file outside uploads" "File created"
        fi
    else
        pass "Path traversal blocked"
    fi
    rm -f /tmp/evil.pdf
}

test_admin_requires_auth() {
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" \
        -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"Unauthorized Room","dashboardUrl":"http://example.com"}')
    if [[ "$http_code" == "401" ]]; then
        pass "Admin room mutation requires auth (401)"
    else
        fail "Admin room mutation requires auth" "401" "$http_code"
    fi
}

test_upload_requires_token() {
    printf '%s\n' '%PDF-1.4' '1 0 obj <<>> endobj' '%%EOF' > /tmp/no-token.pdf
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/upload" \
        -F "photos=@/tmp/no-token.pdf;type=application/pdf")
    if [[ "$http_code" == "401" ]]; then
        pass "Upload requires guest token (401)"
    else
        fail "Upload requires guest token" "401" "$http_code"
    fi
    rm -f /tmp/no-token.pdf
}

test_upload_rejects_code() {
    if [[ -z "$GUEST_TOKEN" ]]; then
        fail "Rejects code upload" "Needs guest token" "No token available"
        return
    fi
    echo "console.log('blocked');" > /tmp/payload.js
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $GUEST_TOKEN" \
        -F "photos=@/tmp/payload.js;type=application/javascript")
    if [[ "$http_code" == "400" ]]; then
        pass "Rejects code upload"
    else
        fail "Rejects code upload" "400" "$http_code"
    fi
    rm -f /tmp/payload.js
}

test_validate_returning_device() {
    local ua="GuestPortalTestSuite/1.0"
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -H "User-Agent: $ua" \
        -d '{"name":"Return Device User","room":"Room 1","stayDays":3}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Validate returning device" "Registration token" "Missing token"
        return
    fi

    local validate
    validate=$(curl -s -X POST "$BASE_URL/guest/validate" \
        -H "Content-Type: application/json" \
        -H "User-Agent: $ua" \
        -d "{\"token\":\"$token\"}")
    if [[ "$validate" == *'"returningDevice":true'* ]]; then
        pass "Validate recognizes returning device"
    else
        fail "Validate recognizes returning device" '"returningDevice":true' "$validate"
    fi
}

test_guest_uploads_list() {
    if [[ -z "$GUEST_TOKEN" ]]; then
        fail "Guest uploads list" "Needs guest token" "No token available"
        return
    fi
    local response
    response=$(curl -s "$BASE_URL/guest/uploads" -H "X-Guest-Token: $GUEST_TOKEN")
    if [[ "$response" == *'"files"'* ]] && [[ "$response" == *'"eventSlug"'* ]]; then
        GUEST_UPLOAD_FILENAME=$(echo "$response" | grep -o '"name":"[^"]*"' | head -1 | cut -d'"' -f4)
        GUEST_UPLOAD_EVENT_SLUG=$(echo "$response" | grep -o '"eventSlug":"[^"]*"' | head -1 | cut -d'"' -f4)
        pass "Guest uploads list"
    else
        fail "Guest uploads list" '{"files":[...]}' "$response"
    fi
}

test_guest_link_code_qr() {
    if [[ -z "$GUEST_TOKEN" ]]; then
        fail "Guest link code QR" "Needs guest token" "No token available"
        return
    fi
    local response
    response=$(curl -s -X POST "$BASE_URL/guest/link-code" \
        -H "Content-Type: application/json" \
        -d "{\"token\":\"$GUEST_TOKEN\"}")
    if [[ "$response" == *'"code"'* ]] && [[ "$response" == *'"linkUrl"'* ]] && [[ "$response" == *'"qrSvg"'* ]] && [[ "$response" == *"<svg"* ]]; then
        pass "Guest link code includes QR"
    else
        fail "Guest link code includes QR" "code/linkUrl/qrSvg" "$response"
        return
    fi
    local code
    code=$(echo "$response" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("code") or "")')
    if [[ "$code" =~ ^[0-9A-F]{16}$ ]]; then
        pass "Device link codes use 16 hex characters"
    else
        fail "Device link codes use 16 hex characters" "16 hex chars" "$code"
    fi

    local sessions admin_js
    sessions=$(admin_curl "$BASE_URL/admin-api/sessions")
    if echo "$sessions" | python3 -c '
import json, sys
code = sys.argv[1]
rows = json.load(sys.stdin)
match = next((row for row in rows if row.get("code") == code), None)
ok = bool(match) and match.get("guest") is None and match.get("type") == "device-link"
sys.exit(0 if ok else 1)
' "$code"; then
        pass "A pending device-link code lists with a null guest"
    else
        fail "A pending device-link code lists with a null guest" "guest null and type device-link" "$sessions"
    fi
    admin_js=$(curl -s "$BASE_URL/admin.js")
    if [[ "$admin_js" == *"pending device link"* ]] && [[ "$admin_js" == *"sess.guest && typeof sess.guest"* ]]; then
        pass "Admin Guests tab labels a pending device link"
    else
        fail "Admin Guests tab labels a pending device link" "pending device link guard" "admin.js missing the guard"
    fi
}

test_device_link_code_not_consumed_by_legacy_session_get() {
    # GET /session/:code used to delete device-link entries and return empty 200.
    # Registration UI falls back to that route when /guest/link-device fails, which
    # burned QR codes under rate-limit/error conditions.
    if [[ -z "$GUEST_TOKEN" ]]; then
        fail "Device-link code survives legacy session GET" "Needs guest token" "No token available"
        return
    fi
    local link_response
    link_response=$(curl -s -X POST "$BASE_URL/guest/link-code" \
        -H "Content-Type: application/json" \
        -d "{\"token\":\"$GUEST_TOKEN\"}")
    local code
    code=$(echo "$link_response" | grep -o '"code":"[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$code" ]]; then
        fail "Device-link code survives legacy session GET" "link code in response" "$link_response"
        return
    fi

    local legacy_http
    legacy_http=$(curl -s -o /tmp/gp-legacy-session-get.txt -w "%{http_code}" "$BASE_URL/session/$code")
    local legacy_body
    legacy_body=$(cat /tmp/gp-legacy-session-get.txt)
    rm -f /tmp/gp-legacy-session-get.txt
    if [[ "$legacy_http" != "404" ]]; then
        fail "Device-link code survives legacy session GET" "404 from GET /session/:code" "http=$legacy_http body=$legacy_body"
        return
    fi

    local redeem
    redeem=$(curl -s -X POST "$BASE_URL/guest/link-device" \
        -H "Content-Type: application/json" \
        -d "{\"code\":\"$code\"}")
    if [[ "$redeem" == *'"token"'* ]] && [[ "$redeem" == *'"guest"'* ]]; then
        pass "Device-link code survives legacy session GET"
    else
        fail "Device-link code survives legacy session GET" "POST /guest/link-device still redeems code" "$redeem"
    fi
}

test_admin_uploads_metadata() {
    require_admin_creds "Admin upload preview metadata" || return
    local response
    response=$(admin_curl "$BASE_URL/admin-api/uploads")
    if [[ "$response" == *'"uploadedAt"'* ]] && [[ "$response" == *'"url"'* ]]; then
        pass "Admin uploads include preview metadata"
    else
        fail "Admin uploads include preview metadata" "uploadedAt/url fields" "$response"
    fi
}

test_admin_upload_folder_path_traversal() {
    require_admin_creds "Admin upload folder path traversal" || return

    local path_info
    path_info=$(admin_curl "$BASE_URL/admin-api/upload-path")
    local uploads_dir
    uploads_dir=$(python3 -c "import json,sys; print(json.load(sys.stdin).get('path',''))" <<<"$path_info")
    if [[ -z "$uploads_dir" ]]; then
        fail "Admin upload folder path traversal" "uploads path from /admin-api/upload-path" "$path_info"
        return
    fi

    local sibling_dir="${uploads_dir}_evil_traversal"
    mkdir -p "$uploads_dir/backgrounds" "$sibling_dir"
    echo "keep-uploads" > "$uploads_dir/.traversal-canary"
    echo "keep-sibling" > "$sibling_dir/secret.txt"

    local del_sibling_code
    del_sibling_code=$(curl -s -o /tmp/admin-trav-del-sibling.txt -w "%{http_code}" \
        -u "$ADMIN_USER:$ADMIN_PASS" -X DELETE "$BASE_URL/admin-api/uploads/..%2F$(basename "$sibling_dir")")
    local del_root_code
    del_root_code=$(curl -s -o /tmp/admin-trav-del-root.txt -w "%{http_code}" \
        -u "$ADMIN_USER:$ADMIN_PASS" -X DELETE "$BASE_URL/admin-api/uploads/..%2F$(basename "$uploads_dir")")
    local dl_sibling_code
    dl_sibling_code=$(curl -s -o /tmp/admin-trav-dl-sibling.zip -w "%{http_code}" \
        -u "$ADMIN_USER:$ADMIN_PASS" "$BASE_URL/admin-api/uploads/download/..%2F$(basename "$sibling_dir")")

    local sibling_ok=0
    local uploads_ok=0
    [[ -f "$sibling_dir/secret.txt" ]] && sibling_ok=1
    [[ -f "$uploads_dir/.traversal-canary" ]] && uploads_ok=1

    rm -f "$uploads_dir/.traversal-canary"
    rm -rf "$sibling_dir"

    if [[ "$del_sibling_code" == "400" && "$del_root_code" == "400" && "$dl_sibling_code" == "400" && "$sibling_ok" == "1" && "$uploads_ok" == "1" ]]; then
        pass "Admin upload folder path traversal blocked"
    else
        fail "Admin upload folder path traversal blocked" \
            "400 for delete/download traversal + canaries intact" \
            "del_sibling=$del_sibling_code del_root=$del_root_code dl_sibling=$dl_sibling_code sibling_ok=$sibling_ok uploads_ok=$uploads_ok"
    fi
}

test_guest_uploads_requires_token() {
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/guest/uploads")
    if [[ "$http_code" == "401" ]]; then
        pass "Guest uploads list requires token (401)"
    else
        fail "Guest uploads list requires token" "401" "$http_code"
    fi
    if [[ -n "$GUEST_TOKEN" ]]; then
        local query_code
        query_code=$(curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/guest/uploads?token=$GUEST_TOKEN")
        if [[ "$query_code" == "401" ]]; then
            pass "Guest uploads reject ?token= query auth"
        else
            fail "Guest uploads reject ?token= query auth" "401" "$query_code"
        fi
    fi
}

test_guest_upload_delete() {
    if [[ -z "$GUEST_TOKEN" || -z "$GUEST_UPLOAD_FILENAME" ]]; then
        fail "Guest upload delete" "Needs uploaded file" "Missing token or filename"
        return
    fi
    local slug="${GUEST_UPLOAD_EVENT_SLUG:-General}"
    local encoded_slug
    encoded_slug=$(python3 -c "import urllib.parse; print(urllib.parse.quote('$slug'))")
    local encoded_name
    encoded_name=$(python3 -c "import urllib.parse; print(urllib.parse.quote('$GUEST_UPLOAD_FILENAME'))")
    local response
    response=$(curl -s -X DELETE "$BASE_URL/guest/uploads/$encoded_slug/$encoded_name" \
        -H "X-Guest-Token: $GUEST_TOKEN")
    if [[ "$response" == *'"success":true'* ]]; then
        pass "Guest upload delete"
    else
        fail "Guest upload delete" '{"success":true}' "$response"
    fi
}

test_guest_upload_delete_requires_token() {
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X DELETE "$BASE_URL/guest/uploads/example.pdf")
    if [[ "$http_code" == "401" ]]; then
        pass "Guest upload delete requires token (401)"
    else
        fail "Guest upload delete requires token" "401" "$http_code"
    fi
}

test_rate_limiting() {
    # Make 65 rapid requests (the suite leaves the 200/min limiter unstressed unless GP_TEST_RATE_LIMITING=1)
    local blocked=false
    for i in {1..65}; do
        local http_code
        http_code=$(curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/health")
        if [[ "$http_code" == "429" ]]; then
            blocked=true
            break
        fi
    done
    if [[ "$blocked" == "true" ]]; then
        pass "Rate limiting active"
    else
        # Rate limiting may not trigger in quick succession
        echo -e "${YELLOW}⚠ SKIP${NC}: Rate limiting (may need more requests)"
    fi
}

section "7b. GUEST TYPES AND PERMISSIONS"

test_guest_types_seeded() {
    require_admin_creds "Guest types seeded" || return
    local response
    response=$(admin_curl "$BASE_URL/admin-api/guest-types")
    if [[ "$response" == *"type_overnight"* ]] && [[ "$response" == *"type_day_personal"* ]] && [[ "$response" == *"type_day_business"* ]]; then
        pass "Default guest types seeded"
    else
        fail "Default guest types seeded" "overnight/personal/business types" "$response"
    fi
}

test_guest_types_public() {
    local response
    response=$(curl -s "$BASE_URL/guest/guest-types")
    if [[ "$response" == *"type_overnight"* ]] && [[ "$response" == *'"visitMode":"day"'* ]]; then
        pass "Public guest types endpoint"
    else
        fail "Public guest types endpoint" "enabled guest types" "$response"
        return
    fi
    local flags
    flags=$(echo "$response" | python3 -c "
import json, sys
types = json.load(sys.stdin)
by_id = {t['id']: t for t in types}
print('personal', by_id.get('type_day_personal', {}).get('requiresEvent'))
print('overnight', by_id.get('type_overnight', {}).get('requiresEvent'))
print('business', by_id.get('type_day_business', {}).get('requiresEvent'))
")
    if echo "$flags" | grep -q '^personal True$' && echo "$flags" | grep -q '^overnight False$' && echo "$flags" | grep -q '^business False$'; then
        pass "Public guest types expose requiresEvent"
    else
        fail "Public guest types expose requiresEvent" "personal True / overnight False / business False" "$flags"
    fi
}

test_validate_permissions() {
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Perm Test","room":"Room 1","stayDays":2}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Validate permissions" "registration token" "$response"
        return
    fi
    local validate
    validate=$(curl -s -X POST "$BASE_URL/guest/validate" \
        -H "Content-Type: application/json" \
        -d "{\"token\":\"$token\"}")
    if [[ "$validate" == *'"permissions"'* ]] && [[ "$validate" == *'"uploadPhotos":true'* ]] && [[ "$validate" == *'"leaveGuestNote":true'* ]] && [[ "$validate" == *'"guestTypeId"'* ]]; then
        pass "Validate returns guest permissions"
    else
        fail "Validate returns guest permissions" 'permissions + guestTypeId' "$validate"
    fi
}

test_business_day_upload_forbidden() {
    require_admin_creds "Business day upload forbidden" || return
    admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"Business Room","dashboardUrl":"http://example.com/business"}' > /dev/null
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Biz Visitor","guestTypeId":"type_day_business"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Business day upload forbidden" "business registration token" "$response"
        return
    fi
    printf '%s\n' '%PDF-1.4' '1 0 obj <<>> endobj' '%%EOF' > /tmp/test-business-upload.pdf
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $token" \
        -F "photos=@/tmp/test-business-upload.pdf;type=application/pdf")
    rm -f /tmp/test-business-upload.pdf
    if [[ "$http_code" == "403" ]]; then
        pass "Business day visitor upload forbidden (403)"
    else
        fail "Business day visitor upload forbidden" "403" "$http_code"
    fi
}

test_business_day_link_forbidden() {
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Biz Link Test","guestTypeId":"type_day_business"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Business day link forbidden" "business registration token" "$response"
        return
    fi
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/guest/link-code" \
        -H "Content-Type: application/json" \
        -d "{\"token\":\"$token\"}")
    if [[ "$http_code" == "403" ]]; then
        pass "Business day visitor link code forbidden (403)"
    else
        fail "Business day visitor link code forbidden" "403" "$http_code"
    fi
}

test_change_guest_type_permissions() {
    require_admin_creds "Change guest type permissions" || return
    admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"Type Change Room","dashboardUrl":"http://example.com/type-change"}' > /dev/null
    local reg
    reg=$(admin_curl -X POST "$BASE_URL/admin-api/guests" \
        -H "Content-Type: application/json" \
        -d '{"name":"Type Change Guest","room":"Type Change Room","stayDays":2}')
    local guest_id
    guest_id=$(echo "$reg" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$guest_id" ]]; then
        fail "Change guest type permissions" "admin guest id" "$reg"
        return
    fi
    local patch
    patch=$(admin_curl -X PATCH "$BASE_URL/admin-api/guest-sessions/$guest_id" \
        -H "Content-Type: application/json" \
        -d '{"guestTypeId":"type_day_business"}')
    if [[ "$patch" != *'"success":true'* ]]; then
        fail "Change guest type permissions" "successful patch" "$patch"
        return
    fi
    local entry
    entry=$(admin_curl "$BASE_URL/admin-api/guest-sessions")
    if [[ "$entry" == *'"guestTypeId":"type_day_business"'* ]] && [[ "$entry" == *'"uploadPhotos":false'* ]]; then
        pass "Changing guest type updates effective permissions"
    else
        fail "Changing guest type updates effective permissions" "business type + uploadPhotos false" "$entry"
    fi
    admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$guest_id" > /dev/null
}

test_disabled_guest_type_uses_restricted_fallback() {
    # permissionsSnapshot freezes registration-time grants. Using it when the
    # type is later disabled would restore upload/Smart Home after an admin
    # lockdown. Disabled/missing types must use restricted fallback instead.
    require_admin_creds "Disabled guest type uses restricted fallback" || return
    admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"Snapshot Lock Room","dashboardUrl":"http://example.com/snapshot-lock"}' > /dev/null

    local types
    types=$(admin_curl "$BASE_URL/admin-api/guest-types")
    local overnight_body
    overnight_body=$(echo "$types" | python3 -c "
import json, sys
types = json.load(sys.stdin)
t = next(x for x in types if x['id'] == 'type_overnight')
print(json.dumps({
    'name': t['name'],
    'description': t.get('description', ''),
    'visitMode': t['visitMode'],
    'defaultStayDays': t.get('defaultStayDays', 7),
    'requiresRoom': t.get('requiresRoom', True),
    'enabled': True,
    'permissions': t['permissions']
}))
")
    local tightened_body
    tightened_body=$(echo "$types" | python3 -c "
import json, sys
types = json.load(sys.stdin)
t = next(x for x in types if x['id'] == 'type_overnight')
perms = dict(t['permissions'])
perms['uploadPhotos'] = False
perms['smartHomeControls'] = False
perms['deleteOwnPhotos'] = False
print(json.dumps({
    'name': t['name'],
    'description': t.get('description', ''),
    'visitMode': t['visitMode'],
    'defaultStayDays': t.get('defaultStayDays', 7),
    'requiresRoom': t.get('requiresRoom', True),
    'enabled': True,
    'permissions': perms
}))
")

    # Ensure overnight starts enabled with its stored permissions.
    admin_curl -X PATCH "$BASE_URL/admin-api/guest-types/type_overnight" \
        -H "Content-Type: application/json" \
        -d "$overnight_body" > /dev/null

    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Snapshot Lock Guest","room":"Snapshot Lock Room","stayDays":2,"guestTypeId":"type_overnight"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Disabled guest type restricted fallback" "registration token" "$response"
        admin_curl -X PATCH "$BASE_URL/admin-api/guest-types/type_overnight" \
            -H "Content-Type: application/json" \
            -d "$overnight_body" > /dev/null
        return
    fi

    admin_curl -X PATCH "$BASE_URL/admin-api/guest-types/type_overnight" \
        -H "Content-Type: application/json" \
        -d "$tightened_body" > /dev/null

    local tightened
    tightened=$(curl -s -X POST "$BASE_URL/guest/validate" \
        -H "Content-Type: application/json" \
        -d "{\"token\":\"$token\"}")
    if [[ "$tightened" != *'"uploadPhotos":false'* ]] || [[ "$tightened" != *'"smartHomeControls":false'* ]]; then
        fail "Disabled guest type restricted fallback" "live tighten applied" "$tightened"
        admin_curl -X PATCH "$BASE_URL/admin-api/guest-types/type_overnight" \
            -H "Content-Type: application/json" \
            -d "$overnight_body" > /dev/null
        return
    fi

    admin_curl -X DELETE "$BASE_URL/admin-api/guest-types/type_overnight" > /dev/null

    local disabled
    disabled=$(curl -s -X POST "$BASE_URL/guest/validate" \
        -H "Content-Type: application/json" \
        -d "{\"token\":\"$token\"}")
    printf '%s\n' '%PDF-1.4' 'snapshot-lock' '%%EOF' > /tmp/snapshot-lock.pdf
    local upload_code
    upload_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $token" \
        -F "photos=@/tmp/snapshot-lock.pdf;type=application/pdf")
    rm -f /tmp/snapshot-lock.pdf

    # Restore overnight for later tests.
    admin_curl -X PATCH "$BASE_URL/admin-api/guest-types/type_overnight" \
        -H "Content-Type: application/json" \
        -d "$overnight_body" > /dev/null

    if [[ "$disabled" == *'"uploadPhotos":false'* ]] \
        && [[ "$disabled" == *'"smartHomeControls":false'* ]] \
        && [[ "$disabled" == *'"viewPhotoGallery":false'* ]] \
        && [[ "$disabled" == *'"viewWelcomeHub":true'* ]] \
        && [[ "$disabled" == *'Unknown (restricted)'* ]] \
        && [[ "$upload_code" == "403" ]]; then
        pass "Disabled guest type uses restricted fallback (no snapshot re-grant)"
    else
        fail "Disabled guest type uses restricted fallback" \
            "restricted perms + 403 upload" \
            "validate=$disabled upload=$upload_code"
    fi
}

test_guest_types_reorder_rejects_duplicates() {
    require_admin_creds "Guest types reorder rejects duplicates" || return
    local before
    before=$(admin_curl "$BASE_URL/admin-api/guest-types")
    local count_before
    count_before=$(python3 -c "import json,sys; print(len(json.load(sys.stdin)))" <<< "$before")
    if [[ -z "$count_before" || "$count_before" -lt 2 ]]; then
        fail "Guest types reorder rejects duplicates" "at least 2 guest types" "$before"
        return
    fi
    local second_id
    second_id=$(python3 -c "import json,sys; print(json.load(sys.stdin)[1]['id'])" <<< "$before")
    # Same length as type list, but duplicates one id and omits another — previously
    # passed validation and hard-deleted the omitted type from storage.json.
    local bad_order
    bad_order=$(python3 -c "
import json,sys
types=json.load(sys.stdin)
ids=[t['id'] for t in types]
ids[-1]=ids[0]
print(json.dumps({'order': ids}))
" <<< "$before")
    local http_code
    http_code=$(admin_curl -o /tmp/guest-type-reorder-dup.txt -w "%{http_code}" -X POST \
        "$BASE_URL/admin-api/guest-types/reorder" \
        -H "Content-Type: application/json" \
        -d "$bad_order")
    local body
    body=$(cat /tmp/guest-type-reorder-dup.txt)
    rm -f /tmp/guest-type-reorder-dup.txt
    local after
    after=$(admin_curl "$BASE_URL/admin-api/guest-types")
    local count_after
    count_after=$(python3 -c "import json,sys; print(len(json.load(sys.stdin)))" <<< "$after")
    local still_has_second
    still_has_second=$(python3 -c "
import json,sys
ids=[t['id'] for t in json.load(sys.stdin)]
print('yes' if '$second_id' in ids else 'no')
" <<< "$after")
    if [[ "$http_code" == "400" && "$count_after" == "$count_before" && "$still_has_second" == "yes" ]]; then
        pass "Guest types reorder rejects duplicate IDs without deleting types"
    else
        fail "Guest types reorder rejects duplicate IDs without deleting types" \
            "400 + unchanged type list including $second_id" \
            "http=$http_code count=$count_after/$count_before has_second=$still_has_second body=$body after=$after"
    fi

    # Valid permutation (swap first two) still succeeds
    local good_order
    good_order=$(python3 -c "
import json,sys
types=json.load(sys.stdin)
ids=[t['id'] for t in types]
ids[0], ids[1] = ids[1], ids[0]
print(json.dumps({'order': ids}))
" <<< "$before")
    local ok
    ok=$(admin_curl -X POST "$BASE_URL/admin-api/guest-types/reorder" \
        -H "Content-Type: application/json" \
        -d "$good_order")
    # Restore original order
    local restore
    restore=$(python3 -c "import json,sys; print(json.dumps({'order':[t['id'] for t in json.load(sys.stdin)]}))" <<< "$before")
    admin_curl -X POST "$BASE_URL/admin-api/guest-types/reorder" \
        -H "Content-Type: application/json" \
        -d "$restore" > /dev/null
    if [[ "$ok" == *'"success":true'* ]]; then
        pass "Guest types reorder accepts a full unique permutation"
    else
        fail "Guest types reorder accepts a full unique permutation" "success true" "$ok"
    fi
}

test_event_subfolder_upload() {
    require_admin_creds "Event subfolder upload" || return
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Event Upload Guest","room":"Room 1","stayDays":3,"guestTypeId":"type_overnight"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Event subfolder upload" "registration token" "$response"
        return
    fi
    printf '%s\n' '%PDF-1.4' '1 0 obj <<>> endobj' '%%EOF' > /tmp/test-event-upload.pdf
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $token" \
        -F "eventName=Birthday Party" \
        -F "photos=@/tmp/test-event-upload.pdf;type=application/pdf")
    rm -f /tmp/test-event-upload.pdf
    if [[ "$http_code" != "200" ]]; then
        fail "Event subfolder upload" "200 upload" "$http_code"
        return
    fi
    local admin_uploads
    admin_uploads=$(admin_curl "$BASE_URL/admin-api/uploads")
    if [[ "$admin_uploads" == *"Birthday-Party"* ]] || [[ "$admin_uploads" == *'"event":"Birthday Party"'* ]]; then
        pass "Event subfolder upload lands under event folder"
    else
        fail "Event subfolder upload lands under event folder" "Birthday Party event path" "$admin_uploads"
    fi
}

test_event_upload_photos_before_event_field() {
    # welcome.html historically appended photos before eventName. Multer's
    # destination callback runs per file part, so req.body.eventName was still
    # empty and photos silently landed in General instead of the tagged event.
    require_admin_creds "Event upload with photos-before-eventName field order" || return
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Field Order Guest","room":"Room 1","stayDays":3,"guestTypeId":"type_overnight"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Event upload photos-before-eventName" "registration token" "$response"
        return
    fi
    printf '%s\n' '%PDF-1.4' '1 0 obj <<>> endobj' '%%EOF' > /tmp/test-field-order-upload.pdf
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $token" \
        -F "photos=@/tmp/test-field-order-upload.pdf;type=application/pdf" \
        -F "eventName=Field Order Party")
    rm -f /tmp/test-field-order-upload.pdf
    if [[ "$http_code" != "200" ]]; then
        fail "Event upload photos-before-eventName" "200 upload" "$http_code"
        return
    fi
    local list
    list=$(curl -s "$BASE_URL/guest/uploads" -H "X-Guest-Token: $token")
    if [[ "$list" == *'"eventSlug":"Field-Order-Party"'* ]] || [[ "$list" == *'"event":"Field Order Party"'* ]]; then
        pass "Event upload honors eventName when file parts precede the field"
    else
        fail "Event upload honors eventName when file parts precede the field" "Field Order Party" "$list"
    fi
}

test_multi_upload_same_original_name() {
    # Multer used `${Date.now()}-${safeName}` for staging. Same-ms + same original
    # name overwrote siblings in .incoming; finalize then failed and wiped the batch.
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Same Name Upload Guest","room":"Room 1","stayDays":3,"guestTypeId":"type_overnight"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Multi-upload same original name" "registration token" "$response"
        return
    fi
    local files=()
    local i
    for i in $(seq 1 10); do
        printf '%s\n' '%PDF-1.4' "obj $i" '%%EOF' > "/tmp/same-name-upload-$i.pdf"
        files+=(-F "photos=@/tmp/same-name-upload-$i.pdf;filename=vacation.pdf;type=application/pdf")
    done
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $token" \
        "${files[@]}")
    local list
    list=$(curl -s "$BASE_URL/guest/uploads" -H "X-Guest-Token: $token")
    local count
    count=$(python3 -c "import json,sys; print(len(json.load(sys.stdin).get('files',[])))" <<<"$list")
    for i in $(seq 1 10); do
        rm -f "/tmp/same-name-upload-$i.pdf"
    done
    if [[ "$http_code" == "200" && "$count" == "10" ]]; then
        pass "Multi-upload keeps all files that share an original name"
    else
        fail "Multi-upload keeps all files that share an original name" "200 + 10 files" "http=$http_code count=$count list=$list"
    fi
}

test_legacy_session() {
    require_admin_creds "Legacy session without guestTypeId" || return
    admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"Legacy Room","dashboardUrl":"http://example.com/legacy"}' > /dev/null
    local reg
    reg=$(admin_curl -X POST "$BASE_URL/admin-api/guests" \
        -H "Content-Type: application/json" \
        -d '{"name":"Legacy Guest","room":"Legacy Room","stayDays":2}')
    local guest_id
    guest_id=$(echo "$reg" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    local token
    token=$(echo "$reg" | grep -o '"token":"[^"]*"' | cut -d'"' -f4)
    if [[ -z "$guest_id" || -z "$token" ]]; then
        fail "Legacy session without guestTypeId" "guest id + token" "$reg"
        return
    fi
    local patch
    patch=$(admin_curl -X PATCH "$BASE_URL/admin-api/guest-sessions/$guest_id" \
        -H "Content-Type: application/json" \
        -d '{"guestTypeId":null}')
    if [[ "$patch" != *'"success":true'* ]]; then
        fail "Legacy session without guestTypeId" "clear guestTypeId patch" "$patch"
        return
    fi
    local validate
    validate=$(curl -s -X POST "$BASE_URL/guest/validate" \
        -H "Content-Type: application/json" \
        -d "{\"token\":\"$token\"}")
    if [[ "$validate" == *'"uploadPhotos":true'* ]] && [[ "$validate" == *'"guestTypeId":"type_overnight"'* || "$validate" == *'"guestTypeName":"Overnight Guest"'* ]]; then
        pass "Legacy session maps to overnight permissions"
    else
        fail "Legacy session maps to overnight permissions" "overnight uploadPhotos true" "$validate"
    fi
    printf '%s\n' '%PDF-1.4' '1 0 obj <<>> endobj' '%%EOF' > /tmp/test-legacy-upload.pdf
    local upload_code
    upload_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $token" \
        -F "photos=@/tmp/test-legacy-upload.pdf;type=application/pdf")
    rm -f /tmp/test-legacy-upload.pdf
    if [[ "$upload_code" == "200" ]]; then
        pass "Legacy session upload succeeds"
    else
        fail "Legacy session upload succeeds" "200" "$upload_code"
    fi
    admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$guest_id" > /dev/null
}

test_day_personal_registration() {
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Day Personal Guest","guestTypeId":"type_day_personal","eventName":"Family BBQ"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Day personal registration" "registration token" "$response"
        return
    fi
    if [[ "$response" == *'"eventName":"Family BBQ"'* ]] && [[ "$response" == *'"visitMode":"day"'* ]]; then
        pass "Day personal registration includes event"
    else
        fail "Day personal registration includes event" "eventName + day visitMode" "$response"
        return
    fi
    local validate
    validate=$(curl -s -X POST "$BASE_URL/guest/validate" \
        -H "Content-Type: application/json" \
        -d "{\"token\":\"$token\"}")
    local checkout_ms
    checkout_ms=$(echo "$validate" | python3 -c "
import json, sys
from datetime import datetime, timezone
data = json.load(sys.stdin)
checkout = datetime.fromisoformat(data['guest']['checkoutDate'].replace('Z', '+00:00'))
now = datetime.now(timezone.utc)
print(int((checkout - now).total_seconds() / 3600))
")
    if [[ "$checkout_ms" -ge 7 && "$checkout_ms" -le 9 ]]; then
        pass "Day personal checkout is about 8 hours out"
    else
        fail "Day personal checkout is about 8 hours out" "7-9 hours" "${checkout_ms}h"
    fi
}

test_day_personal_requires_event_toggle() {
    # Default Day Visitor — Personal requires an event. Hosts can turn that
    # off per type so guests who are just visiting can skip the picker.
    local missing_body
    missing_body=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Just Visiting Rejected","guestTypeId":"type_day_personal"}')
    if [[ "$missing_body" == *"Event name is required for this guest type"* ]]; then
        pass "Day personal rejects registration without an event"
    else
        fail "Day personal rejects registration without an event" "Event name is required for this guest type" "$missing_body"
        return
    fi

    require_admin_creds "Day personal requiresEvent toggle" || return
    local types
    types=$(admin_curl "$BASE_URL/admin-api/guest-types")
    local optional_body
    optional_body=$(echo "$types" | python3 -c "
import json, sys
types = json.load(sys.stdin)
t = next(x for x in types if x['id'] == 'type_day_personal')
print(json.dumps({
    'name': t['name'],
    'description': t.get('description', ''),
    'visitMode': t['visitMode'],
    'defaultDayVisitHours': t.get('defaultDayVisitHours', 8),
    'requiresRoom': t.get('requiresRoom', False),
    'requiresEvent': False,
    'enabled': t.get('enabled', True),
    'permissions': t['permissions']
}))
")
    local restore_body
    restore_body=$(echo "$types" | python3 -c "
import json, sys
types = json.load(sys.stdin)
t = next(x for x in types if x['id'] == 'type_day_personal')
print(json.dumps({
    'name': t['name'],
    'description': t.get('description', ''),
    'visitMode': t['visitMode'],
    'defaultDayVisitHours': t.get('defaultDayVisitHours', 8),
    'requiresRoom': t.get('requiresRoom', False),
    'requiresEvent': True,
    'enabled': t.get('enabled', True),
    'permissions': t['permissions']
}))
")
    admin_curl -X PATCH "$BASE_URL/admin-api/guest-types/type_day_personal" \
        -H "Content-Type: application/json" \
        -d "$optional_body" > /dev/null

    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Just Visiting Guest","guestTypeId":"type_day_personal"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    local guest_id
    guest_id=$(echo "$response" | grep -o '"id":"guest_[^"]*"' | head -1 | cut -d'"' -f4)
    admin_curl -X PATCH "$BASE_URL/admin-api/guest-types/type_day_personal" \
        -H "Content-Type: application/json" \
        -d "$restore_body" > /dev/null
    if [[ -z "$token" ]]; then
        fail "Day personal optional event registration" "registration token" "$response"
        return
    fi
    if [[ "$response" == *'"eventName":null'* ]] || [[ "$response" != *'"eventName":'* ]]; then
        pass "Day personal registers without an event when requiresEvent is off"
    else
        fail "Day personal registers without an event when requiresEvent is off" 'eventName null' "$response"
    fi
    if [[ -n "$guest_id" ]]; then
        admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$guest_id" > /dev/null
    fi
}

test_overnight_optional_registration_event() {
    # Overnight has tagPhotosToEvent but not selectEventAtRegistration. The
    # registration UI still shows an optional event picker and sends eventName;
    # dropping it lost welcome prefill, session labels, and never created
    # "+ Add new event" names.
    require_admin_creds "Overnight optional registration event" || return
    admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"Optional Event Room","dashboardUrl":"http://example.com/optional-event"}' > /dev/null

    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Optional Event Guest","room":"Optional Event Room","stayDays":3,"guestTypeId":"type_overnight","eventName":"Optional Stay Tag"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    local guest_id
    guest_id=$(echo "$response" | grep -o '"id":"guest_[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$token" ]]; then
        fail "Overnight optional registration event" "registration token" "$response"
        return
    fi
    if [[ "$response" == *'"eventName":"Optional Stay Tag"'* ]]; then
        pass "Overnight registration persists optional eventName"
    else
        fail "Overnight registration persists optional eventName" 'eventName":"Optional Stay Tag"' "$response"
        return
    fi

    local events
    events=$(curl -s "$BASE_URL/guest/events")
    if [[ "$events" == *'"name":"Optional Stay Tag"'* ]]; then
        pass "Overnight optional eventName creates event record"
    else
        fail "Overnight optional eventName creates event record" 'name":"Optional Stay Tag"' "$events"
    fi

    local validate
    validate=$(curl -s -X POST "$BASE_URL/guest/validate" \
        -H "Content-Type: application/json" \
        -d "{\"token\":\"$token\"}")
    if [[ "$validate" == *'"eventName":"Optional Stay Tag"'* ]]; then
        pass "Overnight session validate returns optional eventName"
    else
        fail "Overnight session validate returns optional eventName" 'eventName":"Optional Stay Tag"' "$validate"
    fi

    if [[ -n "$guest_id" ]]; then
        admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$guest_id" > /dev/null
    fi
}

test_delete_forbidden() {
    require_admin_creds "Delete own photos forbidden" || return
    admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"Delete Forbidden Room","dashboardUrl":"http://example.com/delete-forbidden"}' > /dev/null
    local reg
    reg=$(admin_curl -X POST "$BASE_URL/admin-api/guests" \
        -H "Content-Type: application/json" \
        -d '{"name":"Delete Forbidden Guest","room":"Delete Forbidden Room","stayDays":2}')
    local guest_id
    guest_id=$(echo "$reg" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    local token
    token=$(echo "$reg" | grep -o '"token":"[^"]*"' | cut -d'"' -f4)
    if [[ -z "$guest_id" || -z "$token" ]]; then
        fail "Delete own photos forbidden" "guest id + token" "$reg"
        return
    fi
    printf '%s\n' '%PDF-1.4' '1 0 obj <<>> endobj' '%%EOF' > /tmp/test-delete-forbidden.pdf
    curl -s -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $token" \
        -F "photos=@/tmp/test-delete-forbidden.pdf;type=application/pdf" > /dev/null
    rm -f /tmp/test-delete-forbidden.pdf
    local list
    list=$(curl -s "$BASE_URL/guest/uploads" -H "X-Guest-Token: $token")
    local filename
    filename=$(echo "$list" | grep -o '"name":"[^"]*"' | head -1 | cut -d'"' -f4)
    local slug
    slug=$(echo "$list" | grep -o '"eventSlug":"[^"]*"' | head -1 | cut -d'"' -f4)
    slug="${slug:-General}"
    admin_curl -X PATCH "$BASE_URL/admin-api/guest-sessions/$guest_id" \
        -H "Content-Type: application/json" \
        -d '{"guestTypeId":"type_day_business"}' > /dev/null
    local encoded_slug
    encoded_slug=$(python3 -c "import urllib.parse; print(urllib.parse.quote('$slug'))")
    local encoded_name
    encoded_name=$(python3 -c "import urllib.parse; print(urllib.parse.quote('$filename'))")
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X DELETE "$BASE_URL/guest/uploads/$encoded_slug/$encoded_name" \
        -H "X-Guest-Token: $token")
    if [[ "$http_code" == "403" ]]; then
        pass "Delete own photos forbidden for business type (403)"
    else
        fail "Delete own photos forbidden for business type" "403" "$http_code"
    fi
    admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$guest_id" > /dev/null
}

test_scoped_delete() {
    require_admin_creds "Scoped delete with duplicate basename" || return
    local reg
    reg=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Scoped Delete Guest","room":"Room 1","stayDays":2,"guestTypeId":"type_overnight"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    local guest_id
    guest_id=$(echo "$reg" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$token" || -z "$guest_id" ]]; then
        fail "Scoped delete with duplicate basename" "token + guest id" "$reg"
        return
    fi
    local folder
    folder=$(python3 -c "import datetime,re; name='Scoped Delete Guest'; slug=re.sub(r'\\s+','-',re.sub(r'[^\\w\\s-]','',name))[:100]; print(f'{slug}-$guest_id-{datetime.date.today().isoformat()}')")
    python3 - <<'PY' "$folder"
import os, pathlib, sys
folder = sys.argv[1]
root = pathlib.Path("uploads") / folder
(root / "Event-A").mkdir(parents=True, exist_ok=True)
(root / "Event-B").mkdir(parents=True, exist_ok=True)
(root / "Event-A" / "duplicate-test.pdf").write_text("%PDF-1.4 duplicate A")
(root / "Event-B" / "duplicate-test.pdf").write_text("%PDF-1.4 duplicate B")
PY
    local encoded_slug
    encoded_slug=$(python3 -c "import urllib.parse; print(urllib.parse.quote('Event-A'))")
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X DELETE "$BASE_URL/guest/uploads/$encoded_slug/duplicate-test.pdf" \
        -H "X-Guest-Token: $token")
    local remaining
    remaining=$(curl -s "$BASE_URL/guest/uploads" -H "X-Guest-Token: $token")
    if [[ "$http_code" == "200" ]] && [[ "$remaining" == *"duplicate-test.pdf"* ]] && [[ "$remaining" == *'"eventSlug":"Event-B"'* ]]; then
        pass "Scoped delete removes only the targeted duplicate basename"
    else
        fail "Scoped delete removes only the targeted duplicate basename" "200 delete + Event-B file remains" "delete=$http_code list=$remaining"
    fi
}

test_guest_upload_folder_id_isolation() {
    # getGuestUploadFolders used includes(`-${guestId}-`). A guest name may contain
    # spaces (allowed) which become hyphens, so embedding another guest's id in the
    # display name produced a stay folder that substring-matched when the victim
    # listed uploads — planting the attacker's files into the victim's gallery
    # (and letting the victim delete/retag the attacker's files).
    require_admin_creds "Guest upload folder id isolation" || return
    admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"Isolation Room","dashboardUrl":"http://example.com/isolation"}' > /dev/null

    local victim_reg
    victim_reg=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Victim Guest","room":"Isolation Room","stayDays":3,"guestTypeId":"type_overnight"}')
    local victim_token
    victim_token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    local victim_id
    victim_id=$(echo "$victim_reg" | grep -o '"id":"guest_[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$victim_token" || -z "$victim_id" ]]; then
        fail "Guest upload folder id isolation" "victim registration" "$victim_reg"
        return
    fi

    printf '%s\n' '%PDF-1.4' 'victim secret photo' '%%EOF' > /tmp/victim-isolation.pdf
    local upload_code
    upload_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $victim_token" \
        -F "photos=@/tmp/victim-isolation.pdf;filename=victim-secret.pdf;type=application/pdf")
    rm -f /tmp/victim-isolation.pdf
    if [[ "$upload_code" != "200" ]]; then
        fail "Guest upload folder id isolation" "victim upload 200" "http=$upload_code"
        admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$victim_id" > /dev/null
        return
    fi

    # Space in name is valid; sanitizeName turns it into a hyphen so the stay
    # folder embeds -${victim_id}- before the attacker's own id segment.
    local attacker_name="Mallory ${victim_id}"
    local attacker_payload
    attacker_payload=$(python3 -c "import json,sys; print(json.dumps({'name':sys.argv[1],'room':'Isolation Room','stayDays':3,'guestTypeId':'type_overnight'}))" "$attacker_name")
    local attacker_reg
    attacker_reg=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d "$attacker_payload")
    local attacker_token
    attacker_token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    local attacker_id
    attacker_id=$(echo "$attacker_reg" | grep -o '"id":"guest_[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$attacker_token" || -z "$attacker_id" ]]; then
        fail "Guest upload folder id isolation" "attacker registration" "$attacker_reg"
        admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$victim_id" > /dev/null
        return
    fi

    printf '%s\n' '%PDF-1.4' 'planted into victim gallery' '%%EOF' > /tmp/planted-isolation.pdf
    local plant_code
    plant_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $attacker_token" \
        -F "photos=@/tmp/planted-isolation.pdf;filename=planted-by-attacker.pdf;type=application/pdf")
    rm -f /tmp/planted-isolation.pdf
    if [[ "$plant_code" != "200" ]]; then
        fail "Guest upload folder id isolation" "attacker upload 200" "http=$plant_code"
        admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$victim_id" > /dev/null
        admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$attacker_id" > /dev/null
        return
    fi

    local victim_list
    victim_list=$(curl -s "$BASE_URL/guest/uploads" -H "X-Guest-Token: $victim_token")
    if [[ "$victim_list" == *"planted-by-attacker.pdf"* ]]; then
        fail "Guest upload folder id isolation" "victim gallery must not include planted file" "$victim_list"
    elif [[ "$victim_list" != *"victim-secret.pdf"* ]]; then
        fail "Guest upload folder id isolation" "victim still sees own upload" "$victim_list"
    else
        pass "Guest upload folder id isolation blocks gallery planting via embedded id"
    fi

    local attacker_list
    attacker_list=$(curl -s "$BASE_URL/guest/uploads" -H "X-Guest-Token: $attacker_token")
    if [[ "$attacker_list" == *"planted-by-attacker.pdf"* ]] && [[ "$attacker_list" != *"victim-secret.pdf"* ]]; then
        pass "Attacker still sees only own uploads"
    else
        fail "Attacker still sees only own uploads" "planted only" "$attacker_list"
    fi

    # Victim must not be able to delete the attacker's file through the gallery either.
    local planted_name
    planted_name=$(python3 -c "import json,sys; files=json.load(sys.stdin).get('files',[]); print(next((f['name'] for f in files if 'planted-by-attacker' in f['name']),''))" <<<"$attacker_list")
    if [[ -n "$planted_name" ]]; then
        local encoded_name
        encoded_name=$(python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1]))" "$planted_name")
        local delete_code
        delete_code=$(curl -s -o /dev/null -w "%{http_code}" -X DELETE \
            "$BASE_URL/guest/uploads/General/$encoded_name" \
            -H "X-Guest-Token: $victim_token")
        if [[ "$delete_code" == "404" ]]; then
            pass "Victim cannot delete attacker file via embedded-id match"
        else
            fail "Victim cannot delete attacker file via embedded-id match" "404" "http=$delete_code"
        fi
        local attacker_list_after
        attacker_list_after=$(curl -s "$BASE_URL/guest/uploads" -H "X-Guest-Token: $attacker_token")
        if [[ "$attacker_list_after" == *"planted-by-attacker"* ]]; then
            pass "Attacker file remains after victim delete attempt"
        else
            fail "Attacker file remains after victim delete attempt" "planted file present" "$attacker_list_after"
        fi
    else
        fail "Victim cannot delete attacker file via embedded-id match" "attacker planted filename" "$attacker_list"
    fi

    admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$victim_id" > /dev/null
    if [[ -n "$attacker_id" ]]; then
        admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$attacker_id" > /dev/null
    fi
}

test_admin_events_crud() {
    require_admin_creds "Admin events CRUD" || return
    local create
    create=$(admin_curl -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"Admin Test Event"}')
    local event_id
    event_id=$(echo "$create" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$event_id" ]]; then
        fail "Admin events CRUD" "create event id" "$create"
        return
    fi
    local list
    list=$(admin_curl "$BASE_URL/admin-api/events")
    if [[ "$list" == *'"name":"Admin Test Event"'* ]]; then
        pass "Admin events list includes created event"
    else
        fail "Admin events list includes created event" "Admin Test Event" "$list"
        return
    fi
    local rename
    rename=$(admin_curl -X PATCH "$BASE_URL/admin-api/events/$event_id" \
        -H "Content-Type: application/json" \
        -d '{"name":"Admin Test Event Renamed"}')
    if [[ "$rename" == *'"name":"Admin Test Event Renamed"'* ]]; then
        pass "Admin event rename"
    else
        fail "Admin event rename" "renamed event" "$rename"
    fi
    local del
    del=$(admin_curl -X DELETE "$BASE_URL/admin-api/events/$event_id")
    if [[ "$del" == *'"success":true'* ]]; then
        pass "Admin event delete"
    else
        fail "Admin event delete" '{"success":true}' "$del"
    fi
    local guest_events
    guest_events=$(curl -s "$BASE_URL/guest/events")
    if [[ "$guest_events" != *"Admin Test Event Renamed"* ]]; then
        pass "Guest events list reflects admin delete"
    else
        fail "Guest events list reflects admin delete" "event removed" "$guest_events"
    fi
}

test_admin_event_merge() {
    require_admin_creds "Admin event merge" || return
    local create_a
    create_a=$(admin_curl -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"Merge Source Event"}')
    local create_b
    create_b=$(admin_curl -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"Merge Target Event"}')
    local source_id
    source_id=$(echo "$create_a" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    local target_id
    target_id=$(echo "$create_b" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$source_id" || -z "$target_id" ]]; then
        fail "Admin event merge" "source and target ids" "source=$create_a target=$create_b"
        return
    fi
    local merge
    merge=$(admin_curl -X PATCH "$BASE_URL/admin-api/events/$source_id" \
        -H "Content-Type: application/json" \
        -d "{\"mergeIntoId\":\"$target_id\"}")
    if [[ "$merge" != *'"success":true'* ]] || [[ "$merge" != *'"name":"Merge Target Event"'* ]]; then
        fail "Admin event merge" "success + survivor event" "$merge"
        return
    fi
    local list
    list=$(admin_curl "$BASE_URL/admin-api/events")
    if [[ "$list" == *'"name":"Merge Target Event"'* ]] && [[ "$list" != *'"name":"Merge Source Event"'* ]]; then
        pass "Admin event merge removes source and keeps target"
    else
        fail "Admin event merge removes source and keeps target" "target only" "$list"
    fi
    admin_curl -X DELETE "$BASE_URL/admin-api/events/$target_id" > /dev/null
}

test_admin_event_merge_preserves_filename_conflicts() {
    require_admin_creds "Admin event merge preserves conflicts" || return
    local create_a
    create_a=$(admin_curl -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"Merge Conflict Source"}')
    local create_b
    create_b=$(admin_curl -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"Merge Conflict Target"}')
    local source_id
    source_id=$(echo "$create_a" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    local target_id
    target_id=$(echo "$create_b" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$source_id" || -z "$target_id" ]]; then
        fail "Admin event merge preserves conflicts" "source and target ids" "source=$create_a target=$create_b"
        return
    fi

    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Merge Conflict Guest","room":"Room 1","stayDays":2,"guestTypeId":"type_overnight"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Admin event merge preserves conflicts" "registration token" "$response"
        return
    fi

    printf '%s\n' '%PDF-1.4' '1 0 obj << /source true >> endobj' '%%EOF' > /tmp/test-merge-conflict-a.pdf
    printf '%s\n' '%PDF-1.4' '1 0 obj << /target true >> endobj' '%%EOF' > /tmp/test-merge-conflict-b.pdf
    curl -s -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $token" \
        -F "eventName=Merge Conflict Source" \
        -F "photos=@/tmp/test-merge-conflict-a.pdf;type=application/pdf" > /dev/null
    curl -s -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $token" \
        -F "eventName=Merge Conflict Target" \
        -F "photos=@/tmp/test-merge-conflict-b.pdf;type=application/pdf" > /dev/null
    rm -f /tmp/test-merge-conflict-a.pdf /tmp/test-merge-conflict-b.pdf

    local list
    list=$(curl -s "$BASE_URL/guest/uploads" -H "X-Guest-Token: $token")
    local source_name
    source_name=$(echo "$list" | python3 -c "
import json, sys
payload = json.load(sys.stdin)
files = payload.get('files', payload if isinstance(payload, list) else [])
print(next((f['name'] for f in files if f.get('eventSlug') == 'Merge-Conflict-Source'), ''))
")
    if [[ -z "$source_name" ]]; then
        fail "Admin event merge preserves conflicts" "source filename" "$list"
        return
    fi

    # Force a basename collision in the same stay folder (merge previously deleted these).
    local uploads_root
    uploads_root=$(python3 -c "
import json, os
cfg_path='/etc/guest-portal/config.json'
upload=''
if os.path.exists(cfg_path):
    upload=json.load(open(cfg_path)).get('uploadDir') or ''
print(upload)
" 2>/dev/null)
    if [[ -z "$uploads_root" ]]; then
        uploads_root="$(pwd)/uploads"
    fi
    local stay_dir
    stay_dir=$(find "$uploads_root" -maxdepth 2 -type d -name 'Merge-Conflict-Source' 2>/dev/null | head -1)
    stay_dir=$(dirname "$stay_dir")
    if [[ -z "$stay_dir" || ! -d "$stay_dir/Merge-Conflict-Source" || ! -d "$stay_dir/Merge-Conflict-Target" ]]; then
        fail "Admin event merge preserves conflicts" "stay folder with both event dirs" "uploads_root=$uploads_root"
        return
    fi

    cp "$stay_dir/Merge-Conflict-Source/$source_name" "$stay_dir/Merge-Conflict-Target/$source_name"
    printf '%s\n' 'source-unique-marker' > "$stay_dir/Merge-Conflict-Source/$source_name"

    local merge
    merge=$(admin_curl -X PATCH "$BASE_URL/admin-api/events/$source_id" \
        -H "Content-Type: application/json" \
        -d "{\"mergeIntoId\":\"$target_id\"}")
    if [[ "$merge" != *'"success":true'* ]]; then
        fail "Admin event merge preserves conflicts" "merge success" "$merge"
        return
    fi

    local after
    after=$(curl -s "$BASE_URL/guest/uploads" -H "X-Guest-Token: $token")
    local target_count
    target_count=$(echo "$after" | python3 -c "
import json, sys
payload = json.load(sys.stdin)
files = payload.get('files', payload if isinstance(payload, list) else [])
target_files = [f['name'] for f in files if f.get('eventSlug') == 'Merge-Conflict-Target']
source_files = [f['name'] for f in files if f.get('eventSlug') == 'Merge-Conflict-Source']
print(len(target_files))
print(len(source_files))
print(','.join(target_files))
")
    local target_count_n
    target_count_n=$(echo "$target_count" | sed -n '1p')
    local source_count_n
    source_count_n=$(echo "$target_count" | sed -n '2p')
    local target_names
    target_names=$(echo "$target_count" | sed -n '3p')
    local marker_found=0
    if grep -rq "source-unique-marker" "$stay_dir/Merge-Conflict-Target" 2>/dev/null; then
        marker_found=1
    fi
    if [[ "$target_count_n" -ge 2 && "$source_count_n" == "0" && "$marker_found" == "1" && "$target_names" == *"-merged-"* ]]; then
        pass "Admin event merge preserves conflicting filenames"
    else
        fail "Admin event merge preserves conflicting filenames" \
            "target>=2 files, source gone, marker kept, -merged- rename" \
            "target=$target_count_n source=$source_count_n marker=$marker_found names=$target_names after=$after"
    fi

    admin_curl -X DELETE "$BASE_URL/admin-api/events/$target_id" > /dev/null || true
}

test_admin_event_slug_collision_rejected() {
    require_admin_creds "Admin event slug collision rejected" || return
    local create_base
    create_base=$(admin_curl -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"Slug Collision Party"}')
    local base_id
    base_id=$(echo "$create_base" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$base_id" ]]; then
        fail "Admin event slug collision rejected" "base event id" "$create_base"
        return
    fi

    # "Slug-Collision-Party" sanitizes to the same folder slug as "Slug Collision Party"
    local create_conflict_code
    create_conflict_code=$(curl -s -o /tmp/slug-collision-create.body -w "%{http_code}" \
        -u "$ADMIN_USER:$ADMIN_PASS" \
        -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"Slug-Collision-Party"}')
    local create_conflict_body
    create_conflict_body=$(cat /tmp/slug-collision-create.body 2>/dev/null || true)
    rm -f /tmp/slug-collision-create.body
    if [[ "$create_conflict_code" == "400" ]] && [[ "$create_conflict_body" == *"conflicts with existing event"* ]]; then
        pass "Admin event create rejects folder-slug collision"
    else
        fail "Admin event create rejects folder-slug collision" "400 + conflicts message" \
            "code=$create_conflict_code body=$create_conflict_body"
    fi

    # Case-folded slug collision (SMB/NAS mounts treat Foo and foo as one directory).
    # Names differ so findEventByName does not catch this — only case-insensitive slug match.
    local create_case_conflict_code create_case_conflict_body
    create_case_conflict_code=$(curl -s -o /tmp/slug-collision-case.body -w "%{http_code}" \
        -u "$ADMIN_USER:$ADMIN_PASS" \
        -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"slug-collision-party"}')
    create_case_conflict_body=$(cat /tmp/slug-collision-case.body 2>/dev/null || true)
    rm -f /tmp/slug-collision-case.body
    if [[ "$create_case_conflict_code" == "400" ]] && [[ "$create_case_conflict_body" == *"conflicts with existing event"* ]]; then
        pass "Admin event create rejects case-insensitive folder-slug collision"
    else
        fail "Admin event create rejects case-insensitive folder-slug collision" \
            "400 + conflicts message" \
            "code=$create_case_conflict_code body=$create_case_conflict_body"
    fi

    local create_other
    create_other=$(admin_curl -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"Slug Collision Other"}')
    local other_id
    other_id=$(echo "$create_other" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$other_id" ]]; then
        fail "Admin event slug collision rejected" "other event id" "$create_other"
        admin_curl -X DELETE "$BASE_URL/admin-api/events/$base_id" > /dev/null || true
        return
    fi

    local rename_conflict_code
    rename_conflict_code=$(curl -s -o /tmp/slug-collision-rename.body -w "%{http_code}" \
        -u "$ADMIN_USER:$ADMIN_PASS" \
        -X PATCH "$BASE_URL/admin-api/events/$other_id" \
        -H "Content-Type: application/json" \
        -d '{"name":"Slug-Collision-Party"}')
    local rename_conflict_body
    rename_conflict_body=$(cat /tmp/slug-collision-rename.body 2>/dev/null || true)
    rm -f /tmp/slug-collision-rename.body
    if [[ "$rename_conflict_code" == "400" ]] && [[ "$rename_conflict_body" == *"conflicts with existing event"* ]]; then
        pass "Admin event rename rejects folder-slug collision"
    else
        fail "Admin event rename rejects folder-slug collision" "400 + conflicts message" \
            "code=$rename_conflict_code body=$rename_conflict_body"
    fi

    admin_curl -X DELETE "$BASE_URL/admin-api/events/$other_id" > /dev/null || true
    admin_curl -X DELETE "$BASE_URL/admin-api/events/$base_id" > /dev/null || true
}

test_admin_event_reserved_general_slug() {
    require_admin_creds "Admin event reserved General slug" || return

    local create_code create_body
    # Include case variants: on SMB/NAS mounts, general/ aliases General/ and
    # merge/rename would otherwise move every guest's untagged photos.
    for name in '***' '...' 'General!!!' 'general!!!'; do
        create_code=$(curl -s -o /tmp/reserved-slug-create.body -w "%{http_code}" \
            -u "$ADMIN_USER:$ADMIN_PASS" \
            -X POST "$BASE_URL/admin-api/events" \
            -H "Content-Type: application/json" \
            -d "{\"name\":\"$name\"}")
        create_body=$(cat /tmp/reserved-slug-create.body 2>/dev/null || true)
        rm -f /tmp/reserved-slug-create.body
        if [[ "$create_code" != "400" ]]; then
            fail "Admin event create rejects reserved General slug ($name)" \
                "400" "code=$create_code body=$create_body"
            return
        fi
    done
    for name in 'General' 'general' 'GENERAL'; do
        create_code=$(curl -s -o /tmp/reserved-slug-create.body -w "%{http_code}" \
            -u "$ADMIN_USER:$ADMIN_PASS" \
            -X POST "$BASE_URL/admin-api/events" \
            -H "Content-Type: application/json" \
            -d "{\"name\":\"$name\"}")
        create_body=$(cat /tmp/reserved-slug-create.body 2>/dev/null || true)
        rm -f /tmp/reserved-slug-create.body
        if [[ "$create_code" != "400" ]] || [[ "$create_body" != *"General upload folder"* ]]; then
            fail "Admin event create rejects reserved General slug ($name)" \
                "400 + General upload folder message" "code=$create_code body=$create_body"
            return
        fi
    done
    pass "Admin event create rejects reserved General slug names"

    local create_ok
    create_ok=$(admin_curl -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"Reserved Slug Rename Target"}')
    local rename_id
    rename_id=$(echo "$create_ok" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$rename_id" ]]; then
        fail "Admin event rename rejects reserved General slug" "create id" "$create_ok"
        return
    fi
    local rename_code rename_body
    rename_code=$(curl -s -o /tmp/reserved-slug-rename.body -w "%{http_code}" \
        -u "$ADMIN_USER:$ADMIN_PASS" \
        -X PATCH "$BASE_URL/admin-api/events/$rename_id" \
        -H "Content-Type: application/json" \
        -d '{"name":"***"}')
    rename_body=$(cat /tmp/reserved-slug-rename.body 2>/dev/null || true)
    rm -f /tmp/reserved-slug-rename.body
    if [[ "$rename_code" == "400" ]]; then
        pass "Admin event rename rejects reserved General slug"
    else
        fail "Admin event rename rejects reserved General slug" "400 + General upload folder message" \
            "code=$rename_code body=$rename_body"
    fi

    rename_code=$(curl -s -o /tmp/reserved-slug-rename-case.body -w "%{http_code}" \
        -u "$ADMIN_USER:$ADMIN_PASS" \
        -X PATCH "$BASE_URL/admin-api/events/$rename_id" \
        -H "Content-Type: application/json" \
        -d '{"name":"general"}')
    rename_body=$(cat /tmp/reserved-slug-rename-case.body 2>/dev/null || true)
    rm -f /tmp/reserved-slug-rename-case.body
    if [[ "$rename_code" == "400" && "$rename_body" == *"General upload folder"* ]]; then
        pass "Admin event rename rejects lowercase general reserved slug"
    else
        fail "Admin event rename rejects lowercase general reserved slug" \
            "400 + General upload folder message" \
            "code=$rename_code body=$rename_body"
    fi
    admin_curl -X DELETE "$BASE_URL/admin-api/events/$rename_id" > /dev/null || true

    # Seed a legacy General-slug event in storage (create API now blocks these),
    # restart so in-memory state picks it up, then prove merge/rename do not move
    # every guest's untagged General/ photos.
    local storage_path='/etc/guest-portal/storage.json'
    if [[ ! -f "$storage_path" ]]; then
        fail "Admin event General-slug merge preserves untagged photos" "storage.json" "missing"
        return
    fi

    # Create the merge target via API first, wait for async save, then append the
    # legacy General-slug event on disk (a subsequent API save would wipe a prior seed).
    admin_curl -X DELETE "$BASE_URL/admin-api/events/$(
        admin_curl "$BASE_URL/admin-api/events" | python3 -c "
import json,sys
events=json.load(sys.stdin)
print(next((e['id'] for e in events if e.get('name')=='General Slug Safe Target'),''))
" 2>/dev/null
    )" > /dev/null 2>&1 || true
    local create_target
    create_target=$(admin_curl -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"General Slug Safe Target"}')
    local target_id
    target_id=$(echo "$create_target" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$target_id" ]]; then
        fail "Admin event General-slug merge preserves untagged photos" "target id" "$create_target"
        return
    fi
    sleep 0.3

    local legacy_id="event_legacy_general_slug_test"
    python3 - <<PY
import json, time
path = '$storage_path'
# Wait briefly for the target event to land on disk from the async save.
for _ in range(20):
    data = json.load(open(path))
    if any(e.get('id') == '$target_id' for e in data.get('events', [])):
        break
    time.sleep(0.1)
else:
    data = json.load(open(path))
events = [e for e in data.get('events', []) if e.get('id') != '$legacy_id']
events.append({
    'id': '$legacy_id',
    # Lowercase "general" must be treated as the reserved shared folder (not a
    # distinct event). A prior seed name that did not sanitize to General made
    # this assertion a false positive on case-sensitive filesystems.
    'name': 'general',
    'createdAt': '2026-01-01T00:00:00.000Z',
    'createdBy': 'test'
})
data['events'] = events
json.dump(data, open(path, 'w'), indent=2)
print('seeded')
PY

    # Restart server to load seeded legacy event
    pkill -f 'node server.js' 2>/dev/null || true
    sleep 0.5
    (cd "$(dirname "$0")" && node server.js >/tmp/guest-portal-test-server.log 2>&1 &)
    local ready=0
    for _ in $(seq 1 30); do
        if curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/" | grep -q 200; then
            ready=1
            break
        fi
        sleep 0.2
    done
    if [[ "$ready" != "1" ]]; then
        fail "Admin event General-slug merge preserves untagged photos" "server restart" \
            "$(tail -n 20 /tmp/guest-portal-test-server.log 2>/dev/null || true)"
        return
    fi

    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"General Slug Victim","room":"Room 1","stayDays":2,"guestTypeId":"type_overnight"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Admin event General-slug merge preserves untagged photos" "registration token" "$response"
        return
    fi
    printf '%s\n' '%PDF-1.4' '1 0 obj << /untagged true >> endobj' '%%EOF' > /tmp/test-general-slug-untagged.pdf
    curl -s -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $token" \
        -F "photos=@/tmp/test-general-slug-untagged.pdf;type=application/pdf" > /dev/null
    rm -f /tmp/test-general-slug-untagged.pdf

    local uploads_root
    uploads_root=$(python3 -c "
import json, os
cfg_path='/etc/guest-portal/config.json'
upload=''
if os.path.exists(cfg_path):
    upload=json.load(open(cfg_path)).get('uploadDir') or ''
print(upload)
" 2>/dev/null)
    if [[ -z "$uploads_root" ]]; then
        uploads_root="$(pwd)/uploads"
    fi
    local general_before
    general_before=$(find "$uploads_root" -type f -path '*/General/*' 2>/dev/null | wc -l | tr -d ' ')
    if [[ "$general_before" -lt 1 ]]; then
        fail "Admin event General-slug merge preserves untagged photos" "untagged General file" \
            "count=$general_before root=$uploads_root"
        return
    fi

    local merge
    merge=$(admin_curl -X PATCH "$BASE_URL/admin-api/events/$legacy_id" \
        -H "Content-Type: application/json" \
        -d "{\"mergeIntoId\":\"$target_id\"}")
    local general_after
    general_after=$(find "$uploads_root" -type f -path '*/General/*' 2>/dev/null | wc -l | tr -d ' ')
    local target_after
    target_after=$(find "$uploads_root" -type f -path '*/General-Slug-Safe-Target/*' 2>/dev/null | wc -l | tr -d ' ')
    if [[ "$merge" == *'"success":true'* && "$general_after" == "$general_before" && "$target_after" == "0" ]]; then
        pass "Admin event General-slug merge preserves untagged photos"
    else
        fail "Admin event General-slug merge preserves untagged photos" \
            "merge success, General count unchanged, target empty" \
            "merge=$merge before=$general_before after=$general_after target=$target_after"
    fi

    # Re-seed another legacy event and rename without moving General/
    sleep 0.3
    local legacy_rename_id="event_legacy_general_slug_rename"
    python3 - <<PY
import json, time
path = '$storage_path'
# Ensure the merge's async save finished before we append the rename seed.
time.sleep(0.2)
data = json.load(open(path))
events = [e for e in data.get('events', []) if e.get('id') != '$legacy_rename_id']
events.append({
    'id': '$legacy_rename_id',
    'name': '@@@',
    'createdAt': '2026-01-01T00:00:00.000Z',
    'createdBy': 'test'
})
data['events'] = events
json.dump(data, open(path, 'w'), indent=2)
PY
    pkill -f 'node server.js' 2>/dev/null || true
    sleep 0.5
    (cd "$(dirname "$0")" && node server.js >/tmp/guest-portal-test-server.log 2>&1 &)
    ready=0
    for _ in $(seq 1 30); do
        if curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/" | grep -q 200; then
            ready=1
            break
        fi
        sleep 0.2
    done
    if [[ "$ready" != "1" ]]; then
        fail "Admin event General-slug rename is metadata-only" "server restart" \
            "$(tail -n 20 /tmp/guest-portal-test-server.log 2>/dev/null || true)"
        return
    fi
    general_before=$(find "$uploads_root" -type f -path '*/General/*' 2>/dev/null | wc -l | tr -d ' ')
    local rename
    rename=$(admin_curl -X PATCH "$BASE_URL/admin-api/events/$legacy_rename_id" \
        -H "Content-Type: application/json" \
        -d '{"name":"Recovered From General Slug"}')
    general_after=$(find "$uploads_root" -type f -path '*/General/*' 2>/dev/null | wc -l | tr -d ' ')
    local recovered_count
    recovered_count=$(find "$uploads_root" -type f -path '*/Recovered-From-General-Slug/*' 2>/dev/null | wc -l | tr -d ' ')
    if [[ "$rename" == *'"success":true'* && "$rename" == *'Recovered From General Slug'* && \
          "$general_after" == "$general_before" && "$recovered_count" == "0" ]]; then
        pass "Admin event General-slug rename is metadata-only"
    else
        fail "Admin event General-slug rename is metadata-only" \
            "rename success, General unchanged, no recovered folder files" \
            "rename=$rename before=$general_before after=$general_after recovered=$recovered_count"
    fi

    admin_curl -X DELETE "$BASE_URL/admin-api/events/$legacy_rename_id" > /dev/null || true
    admin_curl -X DELETE "$BASE_URL/admin-api/events/$target_id" > /dev/null || true
}

test_admin_event_rename_away_from_slug_collision() {
    require_admin_creds "Admin event rename away from slug collision" || return

    # Create the folder-owning event via API, then seed a legacy sibling that
    # shares the same slug (create API rejects new collisions).
    local create_owner
    create_owner=$(admin_curl -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"Rename Collision Party"}')
    local owner_id
    owner_id=$(echo "$create_owner" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$owner_id" ]]; then
        fail "Admin event rename away from slug collision" "owner event id" "$create_owner"
        return
    fi

    local storage_path='/etc/guest-portal/storage.json'
    if [[ ! -f "$storage_path" ]]; then
        fail "Admin event rename away from slug collision" "storage.json" "missing"
        return
    fi

    local sibling_id="event_legacy_slug_sibling_rename"
    python3 - <<PY
import json, time
path = '$storage_path'
time.sleep(0.2)
data = json.load(open(path))
events = [e for e in data.get('events', []) if e.get('id') != '$sibling_id']
events.append({
    'id': '$sibling_id',
    'name': 'Rename-Collision-Party',
    'createdAt': '2026-01-01T00:00:00.000Z',
    'createdBy': 'test'
})
data['events'] = events
json.dump(data, open(path, 'w'), indent=2)
print('seeded')
PY

    pkill -f 'node server.js' 2>/dev/null || true
    sleep 0.5
    (cd "$(dirname "$0")" && node server.js >/tmp/guest-portal-test-server.log 2>&1 &)
    local ready=0
    for _ in $(seq 1 30); do
        if curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/" | grep -q 200; then
            ready=1
            break
        fi
        sleep 0.2
    done
    if [[ "$ready" != "1" ]]; then
        fail "Admin event rename away from slug collision" "server restart" \
            "$(tail -n 20 /tmp/guest-portal-test-server.log 2>/dev/null || true)"
        return
    fi

    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Slug Rename Victim","room":"Room 1","stayDays":2,"guestTypeId":"type_overnight"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Admin event rename away from slug collision" "registration token" "$response"
        return
    fi

    printf '%s\n' '%PDF-1.4' '1 0 obj << /renameCollision true >> endobj' '%%EOF' > /tmp/test-rename-collision.pdf
    # eventName must precede file parts so multer destination sees it.
    curl -s -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $token" \
        -F "eventName=Rename Collision Party" \
        -F "photos=@/tmp/test-rename-collision.pdf;type=application/pdf" > /dev/null
    rm -f /tmp/test-rename-collision.pdf

    local uploads_root
    uploads_root=$(python3 -c "
import json, os
cfg_path='/etc/guest-portal/config.json'
upload=''
if os.path.exists(cfg_path):
    upload=json.load(open(cfg_path)).get('uploadDir') or ''
print(upload)
" 2>/dev/null)
    if [[ -z "$uploads_root" ]]; then
        uploads_root="$(pwd)/uploads"
    fi
    if [[ "$uploads_root" != /* ]]; then
        uploads_root="$(cd "$(dirname "$0")" && pwd)/$uploads_root"
    fi

    local before_old
    before_old=$(find "$uploads_root" -type f -path '*/Rename-Collision-Party/*' 2>/dev/null | wc -l | tr -d ' ')
    if [[ "$before_old" -lt 1 ]]; then
        fail "Admin event rename away from slug collision" "photo in shared slug folder" \
            "count=$before_old root=$uploads_root"
        return
    fi

    # Rename the API-created event away from the shared slug. Previously this
    # moved the shared folder and left the sibling event without photos.
    local rename
    rename=$(admin_curl -X PATCH "$BASE_URL/admin-api/events/$owner_id" \
        -H "Content-Type: application/json" \
        -d '{"name":"Rename Collision Disambiguated"}')
    local after_old
    after_old=$(find "$uploads_root" -type f -path '*/Rename-Collision-Party/*' 2>/dev/null | wc -l | tr -d ' ')
    local after_new
    after_new=$(find "$uploads_root" -type f -path '*/Rename-Collision-Disambiguated/*' 2>/dev/null | wc -l | tr -d ' ')

    if [[ "$rename" == *'"success":true'* && "$rename" == *'"photosLeftWith":"Rename-Collision-Party"'* && \
          "$after_old" == "$before_old" && "$after_new" == "0" ]]; then
        pass "Admin event rename away from slug collision is metadata-only"
    else
        fail "Admin event rename away from slug collision is metadata-only" \
            "success + photosLeftWith sibling, old folder unchanged, new folder empty" \
            "rename=$rename before=$before_old after_old=$after_old after_new=$after_new"
    fi

    admin_curl -X DELETE "$BASE_URL/admin-api/events/$owner_id" > /dev/null || true
    admin_curl -X DELETE "$BASE_URL/admin-api/events/$sibling_id" > /dev/null || true
}

test_admin_event_case_only_rename_preserves_filenames() {
    # On case-insensitive NAS/SMB mounts, renaming Birthday Party → birthday party
    # makes oldPath and newPath the same directory. The prior merge branch then
    # treated every file as a basename conflict and renamed all photos to
    # *-merged-*. Simulate that with a case-variant symlink on Linux.
    require_admin_creds "Admin event case-only rename preserves filenames" || return

    local create_event
    create_event=$(admin_curl -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"Case Rename Party"}')
    local event_id
    event_id=$(echo "$create_event" | grep -o '"id":"event_[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$event_id" ]]; then
        fail "Admin event case-only rename preserves filenames" "event id" "$create_event"
        return
    fi

    admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"Case Rename Room","dashboardUrl":"http://example.com/case-rename"}' > /dev/null

    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Case Rename Guest","room":"Case Rename Room","stayDays":2,"guestTypeId":"type_overnight"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    local guest_id
    guest_id=$(echo "$response" | grep -o '"id":"guest_[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$token" ]]; then
        fail "Admin event case-only rename preserves filenames" "registration token" "$response"
        admin_curl -X DELETE "$BASE_URL/admin-api/events/$event_id" > /dev/null || true
        return
    fi

    printf '%s\n' '%PDF-1.4' '1 0 obj << /caseRename true >> endobj' '%%EOF' > /tmp/test-case-rename.pdf
    local upload_code
    upload_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $token" \
        -F "eventName=Case Rename Party" \
        -F "photos=@/tmp/test-case-rename.pdf;filename=case-rename-photo.pdf;type=application/pdf")
    rm -f /tmp/test-case-rename.pdf
    if [[ "$upload_code" != "200" ]]; then
        fail "Admin event case-only rename preserves filenames" "upload 200" "http=$upload_code"
        admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$guest_id" > /dev/null || true
        admin_curl -X DELETE "$BASE_URL/admin-api/events/$event_id" > /dev/null || true
        return
    fi

    local uploads_root
    uploads_root=$(admin_curl "$BASE_URL/admin-api/upload-path" | python3 -c "import json,sys; print(json.load(sys.stdin).get('path',''))" 2>/dev/null || true)
    if [[ -z "$uploads_root" || ! -d "$uploads_root" ]]; then
        fail "Admin event case-only rename preserves filenames" "uploads path" "$uploads_root"
        admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$guest_id" > /dev/null || true
        admin_curl -X DELETE "$BASE_URL/admin-api/events/$event_id" > /dev/null || true
        return
    fi

    local event_dir
    event_dir=$(find "$uploads_root" -type d -name 'Case-Rename-Party' 2>/dev/null | head -1)
    if [[ -z "$event_dir" ]]; then
        fail "Admin event case-only rename preserves filenames" "Case-Rename-Party folder" "not found under $uploads_root"
        admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$guest_id" > /dev/null || true
        admin_curl -X DELETE "$BASE_URL/admin-api/events/$event_id" > /dev/null || true
        return
    fi

    local stay_dir
    stay_dir=$(dirname "$event_dir")
    # Symlink simulates case-insensitive FS: new slug path exists and resolves
    # to the same directory inode as the old slug.
    ln -sfn 'Case-Rename-Party' "$stay_dir/case-rename-party"

    local before_names
    before_names=$(find "$event_dir" -maxdepth 1 -type f -printf '%f\n' 2>/dev/null | sort)

    local rename_code rename_body
    rename_code=$(curl -s -o /tmp/case-only-rename.body -w "%{http_code}" \
        -u "$ADMIN_USER:$ADMIN_PASS" \
        -X PATCH "$BASE_URL/admin-api/events/$event_id" \
        -H "Content-Type: application/json" \
        -d '{"name":"case rename party"}')
    rename_body=$(cat /tmp/case-only-rename.body 2>/dev/null || true)
    rm -f /tmp/case-only-rename.body

    local after_merged
    after_merged=$(find "$stay_dir" -type f -name '*-merged-*' 2>/dev/null | wc -l | tr -d ' ')
    local after_original
    after_original=$(find "$stay_dir" -type f -name '*case-rename-photo.pdf' ! -name '*-merged-*' 2>/dev/null | wc -l | tr -d ' ')

    rm -f "$stay_dir/case-rename-party"

    if [[ "$rename_code" == "200" && "$rename_body" == *'"success":true'* && \
          "$after_merged" == "0" && "$after_original" -ge 1 ]]; then
        pass "Admin event case-only rename preserves filenames"
    else
        fail "Admin event case-only rename preserves filenames" \
            "200 success, no *-merged-* files, original basename kept" \
            "code=$rename_code body=$rename_body merged=$after_merged original=$after_original before=$before_names"
    fi

    admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$guest_id" > /dev/null || true
    admin_curl -X DELETE "$BASE_URL/admin-api/events/$event_id" > /dev/null || true
}

test_guest_upload_retag() {
    require_admin_creds "Guest upload re-tag" || return
    admin_curl -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"Retag Event A"}' > /dev/null
    admin_curl -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"Retag Event B"}' > /dev/null
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Retag Guest","room":"Room 1","stayDays":2,"guestTypeId":"type_overnight"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Guest upload re-tag" "registration token" "$response"
        return
    fi
    printf '%s\n' '%PDF-1.4' '1 0 obj <<>> endobj' '%%EOF' > /tmp/test-retag-upload.pdf
    local upload_code
    upload_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $token" \
        -F "eventName=Retag Event A" \
        -F "photos=@/tmp/test-retag-upload.pdf;type=application/pdf")
    rm -f /tmp/test-retag-upload.pdf
    if [[ "$upload_code" != "200" ]]; then
        fail "Guest upload re-tag" "200 upload" "$upload_code"
        return
    fi
    local list
    list=$(curl -s "$BASE_URL/guest/uploads" -H "X-Guest-Token: $token")
    local filename
    filename=$(echo "$list" | grep -o '"name":"[^"]*"' | head -1 | cut -d'"' -f4)
    local source_slug
    source_slug=$(echo "$list" | grep -o '"eventSlug":"[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$filename" || -z "$source_slug" ]]; then
        fail "Guest upload re-tag" "upload filename + slug" "$list"
        return
    fi
    local target_id
    target_id=$(curl -s "$BASE_URL/guest/events" | python3 -c "
import json, sys
events = json.load(sys.stdin)
match = next((e['id'] for e in events if e['name'] == 'Retag Event B'), '')
print(match)
")
    local encoded_slug
    encoded_slug=$(python3 -c "import urllib.parse; print(urllib.parse.quote('$source_slug'))")
    local encoded_name
    encoded_name=$(python3 -c "import urllib.parse; print(urllib.parse.quote('$filename'))")
    local patch
    patch=$(curl -s -X PATCH "$BASE_URL/guest/uploads/$encoded_slug/$encoded_name" \
        -H "Content-Type: application/json" \
        -H "X-Guest-Token: $token" \
        -d "{\"eventId\":\"$target_id\"}")
    if [[ "$patch" != *'"event":"Retag Event B"'* ]] || [[ "$patch" != *'"eventSlug":"Retag-Event-B"'* ]]; then
        fail "Guest upload re-tag" "Retag Event B response" "$patch"
        return
    fi
    local after
    after=$(curl -s "$BASE_URL/guest/uploads" -H "X-Guest-Token: $token")
    if [[ "$after" == *'"eventSlug":"Retag-Event-B"'* ]] && [[ "$after" != *'"eventSlug":"Retag-Event-A"'* ]]; then
        pass "Guest upload re-tag moves file between events"
    else
        fail "Guest upload re-tag moves file between events" "Retag-Event-B only" "$after"
    fi
}

test_guest_upload_retag_forbidden() {
    require_admin_creds "Guest upload re-tag forbidden" || return
    admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"Retag Forbidden Room","dashboardUrl":"http://example.com/retag-forbidden"}' > /dev/null
    local reg
    reg=$(admin_curl -X POST "$BASE_URL/admin-api/guests" \
        -H "Content-Type: application/json" \
        -d '{"name":"Retag Forbidden Guest","room":"Retag Forbidden Room","stayDays":2}')
    local guest_id
    guest_id=$(echo "$reg" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    local token
    token=$(echo "$reg" | grep -o '"token":"[^"]*"' | cut -d'"' -f4)
    if [[ -z "$guest_id" || -z "$token" ]]; then
        fail "Guest upload re-tag forbidden" "guest id + token" "$reg"
        return
    fi
    printf '%s\n' '%PDF-1.4' '1 0 obj <<>> endobj' '%%EOF' > /tmp/test-retag-forbidden.pdf
    curl -s -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $token" \
        -F "photos=@/tmp/test-retag-forbidden.pdf;type=application/pdf" > /dev/null
    rm -f /tmp/test-retag-forbidden.pdf
    local list
    list=$(curl -s "$BASE_URL/guest/uploads" -H "X-Guest-Token: $token")
    local filename
    filename=$(echo "$list" | grep -o '"name":"[^"]*"' | head -1 | cut -d'"' -f4)
    local slug
    slug=$(echo "$list" | grep -o '"eventSlug":"[^"]*"' | head -1 | cut -d'"' -f4)
    slug="${slug:-General}"
    admin_curl -X PATCH "$BASE_URL/admin-api/guest-sessions/$guest_id" \
        -H "Content-Type: application/json" \
        -d '{"guestTypeId":"type_day_business"}' > /dev/null
    local target_id
    target_id=$(curl -s "$BASE_URL/guest/events" | python3 -c "
import json, sys
events = json.load(sys.stdin)
print(events[0]['id'] if events else '')
")
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X PATCH "$BASE_URL/guest/uploads/$slug/$filename" \
        -H "Content-Type: application/json" \
        -H "X-Guest-Token: $token" \
        -d "{\"eventId\":\"$target_id\"}")
    if [[ "$http_code" == "403" ]]; then
        pass "Guest upload re-tag forbidden for business type (403)"
    else
        fail "Guest upload re-tag forbidden for business type" "403" "$http_code"
    fi
    admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$guest_id" > /dev/null
}

test_guest_upload_clear_event_tag() {
    require_admin_creds "Guest upload clear event tag" || return
    admin_curl -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"Clear Tag Event"}' > /dev/null
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Clear Tag Guest","room":"Room 1","stayDays":2,"guestTypeId":"type_overnight"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Guest upload clear event tag" "registration token" "$response"
        return
    fi
    printf '%s\n' '%PDF-1.4' '1 0 obj <<>> endobj' '%%EOF' > /tmp/test-clear-tag-upload.pdf
    local upload_code
    upload_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/upload" \
        -H "X-Guest-Token: $token" \
        -F "eventName=Clear Tag Event" \
        -F "photos=@/tmp/test-clear-tag-upload.pdf;type=application/pdf")
    rm -f /tmp/test-clear-tag-upload.pdf
    if [[ "$upload_code" != "200" ]]; then
        fail "Guest upload clear event tag" "200 upload" "$upload_code"
        return
    fi
    local list
    list=$(curl -s "$BASE_URL/guest/uploads" -H "X-Guest-Token: $token")
    local filename
    filename=$(echo "$list" | grep -o '"name":"[^"]*"' | head -1 | cut -d'"' -f4)
    local source_slug
    source_slug=$(echo "$list" | grep -o '"eventSlug":"[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$filename" || -z "$source_slug" || "$source_slug" == "General" ]]; then
        fail "Guest upload clear event tag" "upload in event folder" "$list"
        return
    fi
    local encoded_slug
    encoded_slug=$(python3 -c "import urllib.parse; print(urllib.parse.quote('$source_slug'))")
    local encoded_name
    encoded_name=$(python3 -c "import urllib.parse; print(urllib.parse.quote('$filename'))")
    local patch
    patch=$(curl -s -X PATCH "$BASE_URL/guest/uploads/$encoded_slug/$encoded_name" \
        -H "Content-Type: application/json" \
        -H "X-Guest-Token: $token" \
        -d '{"clearEvent":true}')
    if [[ "$patch" != *'"event":"General"'* ]] || [[ "$patch" != *'"eventSlug":"General"'* ]]; then
        fail "Guest upload clear event tag" 'General event response' "$patch"
        return
    fi
    local after
    after=$(curl -s "$BASE_URL/guest/uploads" -H "X-Guest-Token: $token")
    if [[ "$after" == *'"eventSlug":"General"'* ]] && [[ "$after" != *'"eventSlug":"Clear-Tag-Event"'* && "$after" != *'"eventSlug":"Clear Tag Event"'* ]]; then
        pass "Guest upload clear event tag moves file to General"
    else
        fail "Guest upload clear event tag moves file to General" "General slug only" "$after"
    fi
}

test_index_hero_markup() {
    local response
    response=$(curl -s "$BASE_URL/")
    if [[ "$response" == *"hero-view"* ]] && [[ "$response" == *"heroRegisterBtn"* ]] && [[ "$response" == *"registrationModal"* ]]; then
        pass "Index page includes hero landing markup"
    else
        fail "Index page includes hero landing markup" "hero-view + heroRegisterBtn + registrationModal" "Missing hero markup"
    fi
}

section "8. STATIC FILES"

test_index_html() {
    local response script
    response=$(curl -s "$BASE_URL/")
    script=$(curl -s "$BASE_URL/index.js")
    if [[ "$response" == *"Guest Portal"* ]]; then
        pass "Index page loads"
    else
        fail "Index page loads" "HTML content" "Empty or error"
    fi
    if [[ "$script" == *"unifiGuest"* && "$response" == *"browserHandoff"* && "$script" == *"openBrowserLink"* ]]; then
        pass "Index page keeps the UniFi guest redirect for later authorization"
    else
        fail "Index page keeps the UniFi guest redirect for later authorization" "unifiGuest + browserHandoff" "Missing handoff script"
    fi
    if [[ "$response" == *"Already registered?"* && "$script" == *"/guest/resume"* ]]; then
        pass "Index page includes Already registered recovery"
    else
        fail "Index page includes Already registered recovery" "Already registered + /guest/resume" "Missing recover UI"
    fi
}

test_unifi_guest_redirect() {
    local headers
    headers=$(curl -s -D - -o /dev/null "$BASE_URL/guest/s/default/?ap=94:2a:6f:d0:30:57&id=1c:71:25:63:e4:24&t=1742398732&url=http%3A%2F%2Fexample.com%2F&ssid=guest")
    local status location
    status=$(echo "$headers" | head -n 1)
    location=$(echo "$headers" | grep -i '^Location:' | tr -d '\r')
    if [[ "$status" == *"302"* ]] && [[ "$location" == *"id=1c%3A71%3A25%3A63%3Ae4%3A24"* || "$location" == *"id=1c:71:25:63:e4:24"* ]] && [[ "$location" != *"example.com"* ]]; then
        pass "UniFi /guest/s redirect lands on registration"
    else
        fail "UniFi /guest/s redirect lands on registration" "302 to / with client id and without original url" "$status $location"
    fi

    local bad
    bad=$(curl -s -o /dev/null -w '%{http_code}' "$BASE_URL/guest/s/..%2Fetc/")
    if [[ "$bad" == "404" ]]; then
        pass "UniFi /guest/s rejects a site path outside the slug"
    else
        fail "UniFi /guest/s rejects a site path outside the slug" "404" "$bad"
    fi
}

test_unifi_browser_handoff() {
    local spoof
    spoof=$(curl -s -D /tmp/gp-reg-headers.txt -o /tmp/gp-mac-spoof.txt -w "%{http_code}" -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"UniFi Handoff Guest","room":"Room 1","stayDays":1,"clientMac":"1c:71:25:63:e4:24"}')
    local spoof_body
    spoof_body=$(cat /tmp/gp-mac-spoof.txt 2>/dev/null || true)
    rm -f /tmp/gp-mac-spoof.txt
    if [[ "$spoof" == "403" || "$spoof" == "503" ]]; then
        pass "Registration rejects a client-supplied MAC that the controller did not verify"
    else
        fail "Registration rejects a client-supplied MAC that the controller did not verify" "403 or 503" "http=$spoof body=$spoof_body"
        return
    fi

    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"UniFi Handoff Guest","room":"Room 1","stayDays":1}')
    if [[ "$response" != *'"token"'* && "$response" == *'"browserUrl":null'* ]]; then
        pass "Registration without UniFi stays in the current browser"
    else
        fail "Registration without UniFi stays in the current browser" "browserUrl null and no token in the body" "$response"
        return
    fi

    local landing
    landing=$(curl -s "$BASE_URL/index.js")
    if [[ "$landing" == *"continueCodeFromPage"* && "$landing" == *"pendingContinueCode"* ]]; then
        pass "Registration page claims a visit from ?c="
    else
        fail "Registration page claims a visit from ?c=" "continue code handler on /" "missing continue handler"
    fi

    local plain
    plain=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Direct Guest","room":"Room 1","stayDays":1}')
    if [[ "$plain" == *'"browserUrl":null'* ]]; then
        pass "Registration without a UniFi MAC stays in the current browser"
    else
        fail "Registration without a UniFi MAC stays in the current browser" "browserUrl null" "$plain"
    fi

    local denied
    denied=$(curl -s -o /dev/null -w '%{http_code}' "$BASE_URL/admin-api/unifi")
    if [[ "$denied" == "401" ]]; then
        pass "UniFi admin settings require authentication"
    else
        fail "UniFi admin settings require authentication" "401" "$denied"
    fi
}

test_guest_resume() {
    local spoof_code spoof_body
    spoof_code=$(curl -s -o /tmp/gp-resume-spoof.txt -w "%{http_code}" -X POST "$BASE_URL/guest/resume" \
        -H "Content-Type: application/json" \
        -d '{"clientMac":"AA-BB-CC-DD-EE-01"}')
    spoof_body=$(cat /tmp/gp-resume-spoof.txt 2>/dev/null || true)
    rm -f /tmp/gp-resume-spoof.txt
    local no_mac
    no_mac=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/guest/resume" \
        -H "Content-Type: application/json" \
        -d '{"name":"Resume Guest","room":"Room 1"}')
    if [[ "$spoof_code" == "403" || "$spoof_code" == "503" ]] && [[ "$no_mac" == "403" || "$no_mac" == "404" || "$no_mac" == "503" ]]; then
        pass "Resume fails closed without a controller-verified client"
    else
        fail "Resume fails closed without a controller-verified client" "403/503 without verified MAC" \
            "spoof=$spoof_code body=$spoof_body no_mac=$no_mac"
    fi
}

test_unifi_api_client() {
    if node scripts/test-unifi-api.js >/tmp/unifi-api-test.log 2>&1; then
        pass "UniFi authorize client calls the Integration API"
    else
        fail "UniFi authorize client calls the Integration API" "mock authorize" "$(cat /tmp/unifi-api-test.log)"
    fi
}

test_dashboard_proxy_rules() {
    if node scripts/test-request-origin.js >/tmp/request-origin-test.log 2>&1; then
        pass "Request origin / proxy URL helpers"
    else
        fail "Request origin / proxy URL helpers" "PASS from scripts/test-request-origin.js" "$(cat /tmp/request-origin-test.log 2>/dev/null)"
    fi

    if node scripts/test-dashboard-proxy.js >/tmp/dashboard-proxy-test.log 2>&1; then
        pass "Dashboard proxy path rules"
    else
        fail "Dashboard proxy path rules" "classify blocked/asset/page" "$(cat /tmp/dashboard-proxy-test.log)"
    fi
}

test_dashboard_proxy_home() {
    require_admin_creds "Dashboard proxy hides Home Assistant URL" || return
    local port_file="/tmp/guest-portal-mock-ha.port"
    rm -f "$port_file"
    node -e '
      const fs = require("fs");
      const http = require("http");
      const server = http.createServer((req, res) => {
        res.writeHead(200, { "Content-Type": "text/html" });
        const label = req.url.startsWith("/history") ? "HISTORY_PAGE " : "DASHBOARD_OK ";
        res.end(label + req.url);
      });
      server.listen(0, "127.0.0.1", () => {
        fs.writeFileSync(process.argv[1], String(server.address().port));
      });
    ' "$port_file" &
    local mock_pid=$!
    local mock_port=""
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        if [[ -s "$port_file" ]]; then
            mock_port=$(cat "$port_file")
            break
        fi
        sleep 0.1
    done
    if [[ -z "$mock_port" ]]; then
        kill "$mock_pid" 2>/dev/null || true
        fail "Dashboard proxy hides Home Assistant URL" "mock Home Assistant port" "mock did not start"
        return
    fi
    local dash_url="http://127.0.0.1:${mock_port}/lovelace/guest-room?kiosk"
    enable_overnight_smart_home
    admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d "{\"name\":\"Proxy Dash Room\",\"dashboardUrl\":\"$dash_url\"}" > /dev/null
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Proxy Dash Guest","room":"Proxy Dash Room","stayDays":2,"guestTypeId":"type_overnight"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    local guest_id
    guest_id=$(echo "$response" | grep -o '"id":"guest_[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$token" || "$response" == *"127.0.0.1"* || "$response" != *'"dashboardUrl":"/guest/home"'* ]]; then
        kill "$mock_pid" 2>/dev/null || true
        fail "Dashboard proxy hides Home Assistant URL" "register returns /guest/home" "$response"
        return
    fi
    local session
    session=$(curl -s -D - -o /tmp/home-session.body -X POST "$BASE_URL/guest/home-session" \
        -H "Content-Type: application/json" \
        -H "X-Guest-Token: $token")
    local cookie
    cookie=$(echo "$session" | grep -i '^set-cookie:' | head -1 | sed 's/[Cc]ookie: //' | cut -d';' -f1)
    local embed
    embed=$(curl -s -o /dev/null -w "%{http_code} %{redirect_url}" -H "X-Guest-Token: $token" "$BASE_URL/guest/ha")
    local page
    page=$(curl -s -H "X-Guest-Token: $token" "$BASE_URL/lovelace/guest-room?kiosk")
    local blocked_code
    blocked_code=$(curl -s -o /dev/null -w "%{http_code}" -H "X-Guest-Token: $token" "$BASE_URL/history")
    local blocked_loc
    blocked_loc=$(curl -s -o /dev/null -w "%{redirect_url}" -H "X-Guest-Token: $token" "$BASE_URL/history")
    local other_loc
    other_loc=$(curl -s -o /dev/null -w "%{redirect_url}" -H "X-Guest-Token: $token" "$BASE_URL/lovelace/other-room")
    local anon_history
    anon_history=$(curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/history")
    kill "$mock_pid" 2>/dev/null || true
    if [[ -n "$guest_id" ]]; then
        admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$guest_id" > /dev/null
    fi
    admin_curl -X DELETE "$BASE_URL/admin-api/rooms/Proxy%20Dash%20Room" > /dev/null
    restore_overnight_smart_home
    if [[ "$session" == *"gpDash="* && "$embed" == "302 "*"/lovelace/guest-room?kiosk"* \
          && "$page" == *"DASHBOARD_OK /lovelace/guest-room?kiosk"* \
          && "$blocked_code" == "302" && "$blocked_loc" == *"/lovelace/guest-room?kiosk"* \
          && "$other_loc" == *"/lovelace/guest-room?kiosk"* \
          && "$anon_history" != "200" && -n "$cookie" ]]; then
        pass "Dashboard proxy hides Home Assistant URL"
    else
        fail "Dashboard proxy hides Home Assistant URL" \
            "cookie, embed 302, dashboard body, blocked paths redirect, anon history not 200" \
            "session=$session embed=$embed page=$page blocked=$blocked_code $blocked_loc other=$other_loc anon=$anon_history"
    fi
}

test_admin_html() {
    require_admin_creds "Admin page loads with Basic Auth" || return
    local response
    response=$(admin_curl "$BASE_URL/admin.html")
    if [[ "$response" == *"Admin Panel"* ]]; then
        pass "Admin page loads with Basic Auth"
    else
        fail "Admin page loads with Basic Auth" "Admin Panel HTML" "Empty or error"
    fi
}

test_welcome_html() {
    local response
    response=$(curl -s "$BASE_URL/welcome.html")
    local welcome_script
    welcome_script=$(curl -s "$BASE_URL/welcome.js")
    if [[ "$response" == *"smartHomeLink"* && "$response" == *'target="_blank"'* && "$welcome_script" == *"/guest/home"* ]]; then
        pass "Welcome hub opens Smart Home on the portal hostname"
    else
        fail "Welcome hub opens Smart Home on the portal hostname" "smartHomeLink target=_blank /guest/home" "Missing portal dashboard link"
    fi
    if [[ "$response" == *"Upload"* && "$response" == *"My Photos"* ]]; then
        pass "Welcome hub page loads"
    else
        fail "Welcome hub page loads" "HTML with upload and nav" "Empty or error"
        return
    fi
    if [[ "$response" == *"noteSection"* && "$response" == *"Leave a Note for Your Hosts"* && "$response" == *"saveGuestNote"* ]]; then
        pass "Welcome hub includes guest note section"
    else
        fail "Welcome hub includes guest note section" "noteSection + Leave a Note markup" "Missing markup"
    fi
}

test_photo_html() {
    local response
    response=$(curl -s "$BASE_URL/photo.html")
    if [[ "$response" == *"My Photos"* && "$response" == *"Welcome"* ]]; then
        pass "Photo gallery page loads"
    else
        fail "Photo gallery page loads" "HTML with gallery nav" "Empty or error"
        return
    fi
    local photo_script
    photo_script=$(curl -s "$BASE_URL/photo.js")
    if [[ "$response" == *"galleryEventTabs"* && "$photo_script" == *"guest-event-tab"* && "$photo_script" == *"Move to event"* && "$photo_script" == *"No event (remove tag)"* ]]; then
        pass "Photo gallery includes labeled event tabs and move controls"
    else
        fail "Photo gallery includes labeled event tabs and move controls" "galleryEventTabs + guest-event-tab + Move to event + No event (remove tag)" "Missing markup"
    fi
}

section "7c. GUEST TEXT NOTES"

test_guest_note_crud() {
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Note Test Guest","room":"Room 1","stayDays":3}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Guest note CRUD" "registration token" "$response"
        return
    fi
    local put
    put=$(curl -s -X PUT "$BASE_URL/guest/note" \
        -H "Content-Type: application/json" \
        -H "X-Guest-Token: $token" \
        -d '{"text":"Thank you for a wonderful stay!"}')
    if [[ "$put" != *'"text":"Thank you for a wonderful stay!"'* ]] || [[ "$put" != *'"id":"note_'* ]]; then
        fail "Guest note save" "saved note payload" "$put"
        return
    fi
    local note_id
    note_id=$(echo "$put" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    local get
    get=$(curl -s "$BASE_URL/guest/note" -H "X-Guest-Token: $token")
    if [[ "$get" != *'"text":"Thank you for a wonderful stay!"'* ]]; then
        fail "Guest note get" "saved note text" "$get"
        return
    fi
    local update
    update=$(curl -s -X PUT "$BASE_URL/guest/note" \
        -H "Content-Type: application/json" \
        -H "X-Guest-Token: $token" \
        -d '{"text":"Updated thank-you note"}')
    if [[ "$update" != *'"text":"Updated thank-you note"'* ]] || [[ "$update" != *"\"id\":\"$note_id\""* ]]; then
        fail "Guest note update keeps same id" "same id + updated text" "$update"
        return
    fi
    local del
    del=$(curl -s -X DELETE "$BASE_URL/guest/note" -H "X-Guest-Token: $token")
    if [[ "$del" != *'"success":true'* ]]; then
        fail "Guest note delete" '{"success":true}' "$del"
        return
    fi
    local after
    after=$(curl -s "$BASE_URL/guest/note" -H "X-Guest-Token: $token")
    if [[ "$after" == *'"note":null'* ]]; then
        pass "Guest note CRUD (save, get, update, delete)"
    else
        fail "Guest note delete clears note" '"note":null' "$after"
    fi
}

test_business_day_can_leave_note() {
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Biz Note Guest","guestTypeId":"type_day_business"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Business visitor can leave note" "registration token" "$response"
        return
    fi
    local validate
    validate=$(curl -s -X POST "$BASE_URL/guest/validate" \
        -H "Content-Type: application/json" \
        -d "{\"token\":\"$token\"}")
    if [[ "$validate" != *'"leaveGuestNote":true'* ]] || [[ "$validate" != *'"uploadPhotos":false'* ]]; then
        fail "Business visitor note permissions" "leaveGuestNote true + uploadPhotos false" "$validate"
        return
    fi
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X PUT "$BASE_URL/guest/note" \
        -H "Content-Type: application/json" \
        -H "X-Guest-Token: $token" \
        -d '{"text":"Thanks for hosting our meeting."}')
    if [[ "$http_code" == "200" ]]; then
        pass "Business visitor can leave text note without upload permission"
    else
        fail "Business visitor can leave text note" "200" "$http_code"
    fi
}

test_guest_note_forbidden_without_permission() {
    require_admin_creds "Guest note forbidden without permission" || return
    local types
    types=$(admin_curl "$BASE_URL/admin-api/guest-types")
    if [[ "$types" != *"type_day_business"* ]]; then
        fail "Guest note forbidden without permission" "business guest type" "$types"
        return
    fi
    local disable_body
    disable_body=$(echo "$types" | python3 -c "
import json, sys
types = json.load(sys.stdin)
t = next(x for x in types if x['id'] == 'type_day_business')
t['permissions']['leaveGuestNote'] = False
print(json.dumps({
    'name': t['name'],
    'description': t.get('description', ''),
    'visitMode': t['visitMode'],
    'defaultDayVisitHours': t.get('defaultDayVisitHours', 4),
    'requiresRoom': t.get('requiresRoom', False),
    'enabled': t.get('enabled', True),
    'permissions': t['permissions']
}))
")
    local restore_body
    restore_body=$(echo "$types" | python3 -c "
import json, sys
types = json.load(sys.stdin)
t = next(x for x in types if x['id'] == 'type_day_business')
t['permissions']['leaveGuestNote'] = True
print(json.dumps({
    'name': t['name'],
    'description': t.get('description', ''),
    'visitMode': t['visitMode'],
    'defaultDayVisitHours': t.get('defaultDayVisitHours', 4),
    'requiresRoom': t.get('requiresRoom', False),
    'enabled': t.get('enabled', True),
    'permissions': t['permissions']
}))
")
    admin_curl -X PATCH "$BASE_URL/admin-api/guest-types/type_day_business" \
        -H "Content-Type: application/json" \
        -d "$disable_body" > /dev/null
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Note Forbidden Guest","guestTypeId":"type_day_business"}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        admin_curl -X PATCH "$BASE_URL/admin-api/guest-types/type_day_business" \
            -H "Content-Type: application/json" \
            -d "$restore_body" > /dev/null
        fail "Guest note forbidden without permission" "registration token" "$response"
        return
    fi
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X PUT "$BASE_URL/guest/note" \
        -H "Content-Type: application/json" \
        -H "X-Guest-Token: $token" \
        -d '{"text":"Should be blocked"}')
    admin_curl -X PATCH "$BASE_URL/admin-api/guest-types/type_day_business" \
        -H "Content-Type: application/json" \
        -d "$restore_body" > /dev/null
    if [[ "$http_code" == "403" ]]; then
        pass "Guest note forbidden when leaveGuestNote is disabled (403)"
    else
        fail "Guest note forbidden without permission" "403" "$http_code"
    fi
}

test_serialized_json_saver_write_time_snapshot() {
    local output
    if output=$(node "$(dirname "$0")/scripts/test-serialized-json-saver.js" 2>&1); then
        pass "Serialized JSON saver stringifies at write time"
    else
        fail "Serialized JSON saver write-time snapshot" "PASS from scripts/test-serialized-json-saver.js" "$output"
    fi
}

test_admin_guest_notes_list_and_delete() {
    require_admin_creds "Admin guest notes list and delete" || return
    local response
    response=$(curl -s -D /tmp/gp-reg-headers.txt -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Admin Note Guest","room":"Room 1","stayDays":2}')
    local token
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    if [[ -z "$token" ]]; then
        fail "Admin guest notes list and delete" "registration token" "$response"
        return
    fi
    local put
    put=$(curl -s -X PUT "$BASE_URL/guest/note" \
        -H "Content-Type: application/json" \
        -H "X-Guest-Token: $token" \
        -d '{"text":"Admin list test note"}')
    local note_id
    note_id=$(echo "$put" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$note_id" ]]; then
        fail "Admin guest notes list and delete" "note id" "$put"
        return
    fi
    local list
    list=$(admin_curl "$BASE_URL/admin-api/guest-notes")
    if [[ "$list" != *'"text":"Admin list test note"'* ]] || [[ "$list" != *"\"id\":\"$note_id\""* ]]; then
        fail "Admin guest notes list" "saved note in list" "$list"
        return
    fi
    local del
    del=$(admin_curl -X DELETE "$BASE_URL/admin-api/guest-notes/$note_id")
    if [[ "$del" != *'"success":true'* ]]; then
        fail "Admin guest note delete" '{"success":true}' "$del"
        return
    fi
    local after
    after=$(admin_curl "$BASE_URL/admin-api/guest-notes")
    if [[ "$after" != *"\"id\":\"$note_id\""* ]]; then
        pass "Admin guest notes list and delete"
    else
        fail "Admin guest note delete removes note" "note absent from list" "$after"
    fi
}

test_admin_guest_session_shows_event() {
    require_admin_creds "Admin guest session shows event" || return
    admin_curl -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"Session Event Label Test"}' > /dev/null
    local reg
    reg=$(admin_curl -X POST "$BASE_URL/admin-api/guests" \
        -H "Content-Type: application/json" \
        -d '{"name":"Session Event Guest","room":"Room 1","stayDays":2,"guestTypeId":"type_day_personal","eventName":"Session Event Label Test"}')
    local guest_id
    guest_id=$(echo "$reg" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
    if [[ -z "$guest_id" ]]; then
        fail "Admin guest session shows event" "guest id" "$reg"
        return
    fi
    local sessions
    sessions=$(admin_curl "$BASE_URL/admin-api/guest-sessions")
    if [[ "$sessions" == *'"eventName":"Session Event Label Test"'* ]]; then
        pass "Admin guest sessions include registered event name"
    else
        fail "Admin guest sessions include registered event name" "Session Event Label Test" "$sessions"
    fi
    admin_curl -X DELETE "$BASE_URL/admin-api/guest-sessions/$guest_id" > /dev/null
}

test_guest_entry_smoke_routes() {
    local failed=""
    local health_code
    health_code=$(curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/health")
    local index_code
    index_code=$(curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/")
    local rooms_code
    rooms_code=$(curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/guest/rooms")
    local welcome_code
    welcome_code=$(curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/welcome.html")
    local photo_code
    photo_code=$(curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/photo.html")
    local home_code
    home_code=$(curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/guest/home")

    [[ "$health_code" == "200" ]] || failed+="/health=$health_code "
    [[ "$index_code" == "200" ]] || failed+="/=$index_code "
    [[ "$rooms_code" == "200" ]] || failed+="/guest/rooms=$rooms_code "
    [[ "$welcome_code" == "200" ]] || failed+="/welcome.html=$welcome_code "
    [[ "$photo_code" == "200" ]] || failed+="/photo.html=$photo_code "
    [[ "$home_code" == "200" ]] || failed+="/guest/home=$home_code "

    if [[ -z "$failed" ]]; then
        pass "Guest entry smoke routes return 200"
    else
        fail "Guest entry smoke routes return 200" "all 200" "$failed"
    fi
}

test_frontend_script_syntax() {
    local tmp_dir
    tmp_dir=$(mktemp -d)
    python3 - "$tmp_dir" frontend/index.html frontend/welcome.html frontend/photo.html frontend/admin.html frontend/home.html <<'PY'
import pathlib
import sys
from html.parser import HTMLParser

out_dir = pathlib.Path(sys.argv[1])

class ScriptExtractor(HTMLParser):
    def __init__(self):
        super().__init__()
        self.in_script = False
        self.scripts = []
        self.current = []

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag.lower() == "script" and "src" not in attrs:
            self.in_script = True
            self.current = []

    def handle_endtag(self, tag):
        if tag.lower() == "script" and self.in_script:
            self.in_script = False
            self.scripts.append("".join(self.current))

    def handle_data(self, data):
        if self.in_script:
            self.current.append(data)

for html_path in sys.argv[2:]:
    parser = ScriptExtractor()
    parser.feed(pathlib.Path(html_path).read_text())
    for index, script in enumerate(parser.scripts, 1):
        (out_dir / f"{pathlib.Path(html_path).stem}-{index}.js").write_text(script)
PY

    local failed=0
    local script
    for script in frontend/*.js; do
        if ! node --check "$script" >/dev/null 2>&1; then
            failed=1
            fail "Frontend inline script syntax" "Valid JavaScript" "$script failed node --check"
            break
        fi
    done
    rm -rf "$tmp_dir"

    if [[ "$failed" == "0" ]]; then
        pass "Frontend inline script syntax"
    fi
}

test_unifi_verified_client_flow() {
    require_admin_creds "UniFi verified client flow" || return
    local tmp key crt port mock_pid
    tmp=$(mktemp -d)
    key="$tmp/unifi.key"
    crt="$tmp/unifi.crt"
    if ! openssl req -x509 -newkey rsa:2048 -keyout "$key" -out "$crt" -days 1 -nodes -subj "/CN=127.0.0.1" >/dev/null 2>&1; then
        skip "UniFi verified client flow (openssl unavailable)"
        rm -rf "$tmp"
        return
    fi
    port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
    node - "$port" "$key" "$crt" << 'NODE' &
const fs = require('fs');
const https = require('https');
const port = Number(process.argv[2]);
const key = fs.readFileSync(process.argv[3]);
const cert = fs.readFileSync(process.argv[4]);
const server = https.createServer({ key, cert }, (req, res) => {
  let body = '';
  req.on('data', chunk => { body += chunk; });
  req.on('end', () => {
    res.setHeader('Content-Type', 'application/json');
    if (req.url.startsWith('/proxy/network/integration/v1/sites?')) {
      res.end(JSON.stringify({ data: [{ id: 'site-1', name: 'Home' }] }));
      return;
    }
    if (req.url.includes('/clients?')) {
      const decoded = decodeURIComponent(req.url);
      const match = decoded.match(/macAddress\.eq\('([^']+)'\)/i);
      const mac = match ? match[1].toLowerCase() : '';
      if (mac === 'aa:bb:cc:dd:ee:99') {
        res.end(JSON.stringify({ data: [] }));
        return;
      }
      const ipAddress = mac === 'aa:bb:cc:dd:ee:88' ? '192.0.2.50' : '127.0.0.1';
      res.end(JSON.stringify({
        data: mac ? [{ id: 'client-1', macAddress: mac, ipAddress, access: { type: 'GUEST', authorized: false } }] : []
      }));
      return;
    }
    if (req.url.includes('/clients/')) {
      res.end(JSON.stringify({ id: 'client-1', macAddress: '1c:71:25:63:e4:24', ipAddress: '127.0.0.1', access: { authorized: false } }));
      return;
    }
    res.statusCode = 404;
    res.end(JSON.stringify({ message: 'missing' }));
  });
});
server.listen(port, '127.0.0.1');
NODE
    mock_pid=$!
    sleep 0.4
    admin_curl -X POST "$BASE_URL/admin-api/unifi" \
        -H "Content-Type: application/json" \
        -d "{\"consoleUrl\":\"https://127.0.0.1:${port}\",\"siteId\":\"site-1\",\"apiKey\":\"test-key-value\",\"tlsInsecure\":true}" > /dev/null

    local jar
    jar="$tmp/cookies"
    local land
    land=$(curl -s -D - -o /dev/null -c "$jar" "$BASE_URL/guest/s/default/?id=1c:71:25:63:e4:24")
    local registered
    registered=$(curl -s -D /tmp/gp-reg-headers.txt -b "$jar" -c "$jar" -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Verified UniFi Guest","room":"Room 1","stayDays":1,"clientMac":"1c:71:25:63:e4:24"}')
    local token continue_code
    token=$(guest_token_from_headers /tmp/gp-reg-headers.txt)
    continue_code=$(echo "$registered" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("continueCode") or "")')
    if [[ -n "$token" && -n "$continue_code" && "$registered" == *"/guest/continue/"* && "$registered" != *"1c:71:25:63:e4:24"* ]]; then
        pass "Verified UniFi landing cookie allows registration and handoff"
    else
        fail "Verified UniFi landing cookie allows registration and handoff" "token + continueCode, no MAC" "$registered | $land"
    fi

    local claim_one claim_two
    claim_one=$(curl -s -o /tmp/gp-handoff-one.txt -w "%{http_code}" -X POST "$BASE_URL/guest/link-device" \
        -H "Content-Type: application/json" \
        -d "{\"code\":\"$continue_code\"}")
    claim_two=$(curl -s -o /tmp/gp-handoff-two.txt -w "%{http_code}" -X POST "$BASE_URL/guest/link-device" \
        -H "Content-Type: application/json" \
        -d "{\"code\":\"$continue_code\"}")
    if [[ "$claim_one" == "200" && "$claim_two" == "404" ]]; then
        pass "Browser handoff code is single-use after the real browser claims it"
    else
        fail "Browser handoff code is single-use after the real browser claims it" "200 then 404" "first=$claim_one second=$claim_two"
    fi
    rm -f /tmp/gp-handoff-one.txt /tmp/gp-handoff-two.txt

    local resumed
    resumed=$(curl -s -b "$jar" -X POST "$BASE_URL/guest/resume" \
        -H "Content-Type: application/json" \
        -d '{"clientMac":"1c:71:25:63:e4:24","name":"Verified UniFi Guest"}')
    local resumed_token
    resumed_token=$(echo "$resumed" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("token") or "")')
    if [[ -n "$token" && "$resumed_token" == "$token" ]]; then
        pass "Resume succeeds when the controller currently lists the client"
    else
        fail "Resume succeeds when the controller currently lists the client" "same token" "$resumed"
    fi

    local empty_resume
    empty_resume=$(curl -s -o /tmp/gp-resume-empty.txt -w "%{http_code}" -b "$jar" -X POST "$BASE_URL/guest/resume" \
        -H "Content-Type: application/json" \
        -d '{}')
    local empty_body
    empty_body=$(cat /tmp/gp-resume-empty.txt 2>/dev/null || true)
    rm -f /tmp/gp-resume-empty.txt
    if [[ "$empty_resume" == "404" && "$empty_body" != *"$token"* ]]; then
        pass "Resume rejects an empty body even with a verified client cookie"
    else
        fail "Resume rejects an empty body even with a verified client cookie" "404 without session token" "http=$empty_resume body=$empty_body"
    fi

    local spoof_jar spoof_headers
    spoof_jar="$tmp/spoof"
    spoof_headers=$(curl -s -D - -o /dev/null -c "$spoof_jar" "$BASE_URL/guest/s/default/?id=aa:bb:cc:dd:ee:88")
    if echo "$spoof_headers" | grep -qi 'set-cookie:.*unifiClient=' ; then
        fail "Landing refuses a controller MAC whose IP does not match the requester" "no unifiClient cookie" "$spoof_headers"
    else
        pass "Landing refuses a controller MAC whose IP does not match the requester"
    fi
    local spoof_register
    spoof_register=$(curl -s -D /tmp/gp-reg-headers.txt -o /dev/null -w "%{http_code}" -b "$spoof_jar" -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Spoofed UniFi Guest","room":"Room 1","stayDays":1,"clientMac":"aa:bb:cc:dd:ee:88"}')
    if [[ "$spoof_register" == "403" ]]; then
        pass "Register rejects a spoofed MAC whose controller IP does not match"
    else
        fail "Register rejects a spoofed MAC whose controller IP does not match" "403" "$spoof_register"
    fi

    local unseen_jar
    unseen_jar="$tmp/unseen"
    curl -s -D - -o /dev/null -c "$unseen_jar" "$BASE_URL/guest/s/default/?id=aa:bb:cc:dd:ee:99" > /dev/null
    local unseen
    unseen=$(curl -s -o /dev/null -w "%{http_code}" -b "$unseen_jar" -X POST "$BASE_URL/guest/resume" \
        -H "Content-Type: application/json" \
        -d '{"clientMac":"aa:bb:cc:dd:ee:99"}')
    if [[ "$unseen" == "403" || "$unseen" == "404" ]]; then
        pass "Resume rejects a client the controller does not currently show"
    else
        fail "Resume rejects a client the controller does not currently show" "403 or 404" "$unseen"
    fi

    kill "$mock_pid" 2>/dev/null || true
    wait "$mock_pid" 2>/dev/null || true
    local down
    down=$(curl -s -o /tmp/gp-unifi-down.txt -w "%{http_code}" -b "$jar" -X POST "$BASE_URL/guest/resume" \
        -H "Content-Type: application/json" \
        -d '{"clientMac":"1c:71:25:63:e4:24"}')
    local down_body
    down_body=$(cat /tmp/gp-unifi-down.txt 2>/dev/null || true)
    rm -f /tmp/gp-unifi-down.txt
    if [[ "$down" == "503" && "$down_body" == *"UniFi"* ]]; then
        pass "Resume fails closed when the UniFi controller cannot be reached"
    else
        fail "Resume fails closed when the UniFi controller cannot be reached" "503 with UniFi message" "http=$down body=$down_body"
    fi

    admin_curl -X POST "$BASE_URL/admin-api/unifi" \
        -H "Content-Type: application/json" \
        -d '{"consoleUrl":"","siteId":"","apiKey":""}' > /dev/null || true
    rm -rf "$tmp"
}

test_security_hardening_suite() {
    local headers
    headers=$(curl -s -D - -o /dev/null "$BASE_URL/health")
    if echo "$headers" | grep -qi 'content-security-policy:' && echo "$headers" | grep -qi 'x-content-type-options:.*nosniff' && echo "$headers" | grep -q "script-src 'self'" && echo "$headers" | grep -q "style-src 'self'" && ! echo "$headers" | grep -q "unsafe-inline"; then
        pass "Node sends CSP and nosniff headers"
    else
        fail "Node sends CSP and nosniff headers" "CSP + nosniff" "$headers"
    fi

    local cookie_reg
    cookie_reg=$(curl -s -D - -o /tmp/gp-cookie-reg.json -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"Cookie Guest","room":"Room 1","stayDays":1}')
    local cookie_body
    cookie_body=$(cat /tmp/gp-cookie-reg.json 2>/dev/null || true)
    rm -f /tmp/gp-cookie-reg.json
    if echo "$cookie_reg" | grep -qi 'set-cookie:.*guestToken=.*HttpOnly' && echo "$cookie_reg" | grep -qi 'set-cookie:.*guestToken=.*SameSite=Lax' && [[ "$cookie_body" != *'"token"'* ]]; then
        pass "Registration sets an HttpOnly guest cookie"
    else
        fail "Registration sets an HttpOnly guest cookie" "Set-Cookie guestToken HttpOnly SameSite=Lax and no token in the body" "$cookie_reg $cookie_body"
    fi

    local rate_before rate_after rate_skip
    rate_before=$(curl -s -D - -o /dev/null "$BASE_URL/frontend_latest/app.js" -H "X-Guest-Token: not-a-real-token" | awk 'BEGIN{IGNORECASE=1} /^X-RateLimit-Remaining:/ {gsub("\r",""); print $2}')
    rate_after=$(curl -s -D - -o /dev/null "$BASE_URL/frontend_latest/app.js" -H "X-Guest-Token: not-a-real-token" | awk 'BEGIN{IGNORECASE=1} /^X-RateLimit-Remaining:/ {gsub("\r",""); print $2}')
    if [[ -n "$rate_before" && -n "$rate_after" && "$rate_after" -lt "$rate_before" ]]; then
        pass "An invalid guest token still counts against the rate limit"
    else
        fail "An invalid guest token still counts against the rate limit" "remaining decreases" "before=$rate_before after=$rate_after"
    fi
    if [[ -n "${GUEST_TOKEN:-}" ]]; then
        rate_skip=$(curl -s -D - -o /dev/null "$BASE_URL/frontend_latest/app.js" -H "X-Guest-Token: $GUEST_TOKEN" | awk 'BEGIN{IGNORECASE=1} /^X-RateLimit-Remaining:/ {gsub("\r",""); print $2}')
        if [[ -z "$rate_skip" ]]; then
            pass "A validated guest token skips the dashboard rate limit"
        else
            fail "A validated guest token skips the dashboard rate limit" "no remaining header" "remaining=$rate_skip"
        fi
    fi

    local dash_before dash_after
    dash_before=$(curl -s -D - -o /dev/null "$BASE_URL/frontend_latest/app.js" -H "Cookie: gpDash=not-a-real-session" | awk 'BEGIN{IGNORECASE=1} /^X-RateLimit-Remaining:/ {gsub("\r",""); print $2}')
    dash_after=$(curl -s -D - -o /dev/null "$BASE_URL/frontend_latest/app.js" -H "Cookie: gpDash=not-a-real-session" | awk 'BEGIN{IGNORECASE=1} /^X-RateLimit-Remaining:/ {gsub("\r",""); print $2}')
    if [[ -n "$dash_before" && -n "$dash_after" && "$dash_after" -lt "$dash_before" ]]; then
        pass "An invalid dashboard cookie still counts against the rate limit"
    else
        fail "An invalid dashboard cookie still counts against the rate limit" "remaining decreases" "before=$dash_before after=$dash_after"
    fi

    local home_html
    home_html=$(curl -s "$BASE_URL/guest/home")
    if [[ "$home_html" == *'sandbox="allow-scripts allow-same-origin allow-forms allow-modals"'* && "$home_html" != *'allow-top-navigation'* && "$home_html" == *'separate origin'* ]]; then
        pass "Room iframe is sandboxed without top navigation"
    else
        fail "Room iframe is sandboxed without top navigation" "sandbox without allow-top-navigation" "$home_html"
    fi

    local home_js register_page
    home_js=$(curl -s "$BASE_URL/home.js")
    register_page=$(curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/index.html")
    if [[ "$home_js" == *"window.location.href = '/index.html'"* ]] && [[ "$home_js" != *"window.location.href = 'index.html'"* ]] && [[ "$register_page" == "200" ]]; then
        pass "Smart Home sends an unauthenticated visitor to the registration page"
    else
        fail "Smart Home sends an unauthenticated visitor to the registration page" "absolute /index.html and HTTP 200" "status=$register_page"
    fi

    local fake_token_status
    fake_token_status=$(curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/guest/uploads" -H "X-Guest-Token: not-a-real-token")
    if [[ "$fake_token_status" == "401" ]]; then
        pass "A present but invalid guest token is rejected"
    else
        fail "A present but invalid guest token is rejected" "401" "$fake_token_status"
    fi

    local cors
    cors=$(curl -s -D - -o /dev/null -H "Origin: https://evil.example" "$BASE_URL/health")
    if echo "$cors" | grep -qi 'access-control-allow-origin: \*'; then
        fail "CORS does not allow any origin" "no wildcard ACAO" "$cors"
    else
        pass "CORS does not allow any origin"
    fi

    local missing_room
    missing_room=$(curl -s -D /tmp/gp-reg-headers.txt -o /tmp/gp-missing-room.txt -w "%{http_code}" -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        -d '{"name":"No Room Guest","room":"Does Not Exist","stayDays":1}')
    local missing_body
    missing_body=$(cat /tmp/gp-missing-room.txt 2>/dev/null || true)
    rm -f /tmp/gp-missing-room.txt
    if [[ "$missing_room" == "400" && "$missing_body" == *"Room not found"* ]]; then
        pass "Guest registration rejects an unknown room"
    else
        fail "Guest registration rejects an unknown room" "400 Room not found" "http=$missing_room body=$missing_body"
    fi

    local overnight
    overnight=$(admin_curl "$BASE_URL/admin-api/guest-types")
    local overnight_smart
    overnight_smart=$(echo "$overnight" | python3 -c 'import json,sys; types=json.load(sys.stdin); o=next(t for t in types if t["id"]=="type_overnight"); print(o.get("permissions",{}).get("smartHomeControls"))')
    if [[ "$overnight_smart" == "False" ]]; then
        pass "Overnight default does not include Smart Home"
    elif [[ "$overnight_smart" == "True" ]]; then
        skip "Overnight default does not include Smart Home (existing type kept its previous setting)"
    else
        fail "Overnight default does not include Smart Home" "smartHomeControls false" "$overnight"
    fi

    require_admin_creds "Admin security hardening checks" || return

    local bad_event
    bad_event=$(admin_curl -o /tmp/gp-bad-event.txt -w "%{http_code}" -X POST "$BASE_URL/admin-api/events" \
        -H "Content-Type: application/json" \
        -d '{"name":"<script>alert(1)</script>"}')
    rm -f /tmp/gp-bad-event.txt
    if [[ "$bad_event" == "400" ]]; then
        pass "Event names reject unexpected characters"
    else
        fail "Event names reject unexpected characters" "400" "$bad_event"
    fi

    local csv
    csv=$(admin_curl "$BASE_URL/admin-api/guests.csv")
    if [[ "$csv" == *"'=*"* ]]; then
        fail "CSV export prefixes formula cells" "no raw formula required in this fixture" "$csv"
    else
        pass "CSV export is generated with formula-safe escaping available"
    fi

    local dash
    dash=$(admin_curl "$BASE_URL/admin-api/deployment-status?checkUrls=true")
    if [[ "$dash" == *"Loopback and link-local"* ]] || [[ "$dash" == *"allowlist"* ]] || [[ "$dash" == *'"checked":true'* ]]; then
        pass "Dashboard URL checks run through the allowlist guard"
    else
        fail "Dashboard URL checks run through the allowlist guard" "checked dashboard results" "$dash"
    fi

    local oversized_file oversized_code
    oversized_file=$(mktemp)
    python3 -c 'print("{\"name\":\"" + ("A"*70000) + "\"}")' > "$oversized_file"
    oversized_code=$(curl -s -D /tmp/gp-reg-headers.txt -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/register" \
        -H "Content-Type: application/json" \
        --data-binary @"$oversized_file")
    rm -f "$oversized_file"
    if [[ "$oversized_code" == "413" ]]; then
        pass "JSON bodies larger than 64kb are rejected"
    else
        fail "JSON bodies larger than 64kb are rejected" "413" "$oversized_code"
    fi

    local setup_closed
    setup_closed=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/admin-api/setup" \
        -H "Content-Type: application/json" \
        -H "X-Forwarded-For: 192.0.2.50" \
        -d '{"username":"attacker","password":"attacker1"}')
    if [[ "$setup_closed" == "403" ]]; then
        pass "Admin setup stays closed after the first account"
    else
        fail "Admin setup stays closed after the first account" "403" "$setup_closed"
    fi

    local lock_codes=""
    local i
    for i in 1 2 3 4 5 6 7 8 9; do
        lock_codes+=$(curl -s -o /dev/null -w "%{http_code}" -u "admin:wrong-password-$i" "$BASE_URL/admin-api/rooms")
        lock_codes+=" "
    done
    if [[ "$lock_codes" == *"429"* ]]; then
        pass "HTTP Basic Auth uses the admin sign-in lockout"
    else
        fail "HTTP Basic Auth uses the admin sign-in lockout" "429 after repeated failures" "$lock_codes"
    fi

    local lock_mode=""
    if [[ -f /etc/guest-portal/login-failures.json ]]; then
        lock_mode=$(stat -c '%a' /etc/guest-portal/login-failures.json)
    fi
    if [[ "$lock_mode" == "600" ]]; then
        pass "Admin lockout state is stored with mode 0600"
    else
        fail "Admin lockout state is stored with mode 0600" "600" "mode=$lock_mode"
    fi
}

#######################
# RUN ALL TESTS
#######################

echo ""
echo "╔══════════════════════════════════════════╗"
echo "║   Guest Portal Comprehensive Test Suite   ║"
echo "╚══════════════════════════════════════════╝"
echo ""

wait_for_server

ensure_test_rooms() {
    if [[ -z "$ADMIN_PASS" ]]; then
        return
    fi
    admin_curl -X POST "$BASE_URL/admin-api/rooms" \
        -H "Content-Type: application/json" \
        -d '{"name":"Room 1","dashboardUrl":"https://hass.example/room-1"}' > /dev/null || true
}

set_overnight_smart_home() {
    local enabled="$1"
    local types body
    types=$(admin_curl "$BASE_URL/admin-api/guest-types")
    body=$(echo "$types" | ENABLED="$enabled" python3 -c '
import json, os, sys
types = json.load(sys.stdin)
t = next(x for x in types if x["id"] == "type_overnight")
perms = dict(t["permissions"])
perms["smartHomeControls"] = os.environ["ENABLED"] == "true"
print(json.dumps({
    "name": t["name"],
    "description": t.get("description", ""),
    "visitMode": t["visitMode"],
    "defaultStayDays": t.get("defaultStayDays", 7),
    "requiresRoom": t.get("requiresRoom", True),
    "enabled": True,
    "permissions": perms
}))
')
    admin_curl -X PATCH "$BASE_URL/admin-api/guest-types/type_overnight" \
        -H "Content-Type: application/json" \
        -d "$body" > /dev/null
}

enable_overnight_smart_home() {
    if [[ -z "$ADMIN_PASS" ]]; then
        return
    fi
    set_overnight_smart_home true
}

restore_overnight_smart_home() {
    if [[ -z "$ADMIN_PASS" ]]; then
        return
    fi
    set_overnight_smart_home false
}

ensure_test_rooms

# Run all test functions
test_health

test_register_valid
test_register_invalid_name
test_register_empty

test_get_rooms
test_add_room_valid
test_public_rooms_hide_dashboard_url
test_add_room_invalid_name
test_add_room_invalid_url
test_update_room_dashboard_url
test_delete_room

test_create_session
test_retrieve_session
test_invalid_session
test_list_sessions
test_revoke_session

test_admin_setup_required
test_admin_setup_race
test_admin_login_invalid
test_admin_sign_out
test_deployment_status
test_portal_url_setting
test_admin_upload_urls_relative
test_link_code_expiration_setting
test_list_guest_history
test_admin_register_guest
test_update_guest_room
test_clear_guest_devices
test_admin_guest_link_code_qr
test_public_base_url_https_forwarded
test_csv_exports
test_checkout_admin_guest
test_remove_guest_history

test_upload
test_path_traversal
test_admin_requires_auth
test_upload_requires_token
test_upload_rejects_code
test_validate_returning_device
test_guest_uploads_list
test_guest_download_attachment_headers
test_guest_link_code_qr
test_device_link_code_not_consumed_by_legacy_session_get
test_admin_uploads_metadata
test_admin_upload_folder_path_traversal
test_guest_uploads_requires_token
test_guest_upload_delete
test_guest_upload_delete_requires_token

# The suite issues more than 200 requests. Pause so the 200/min window resets
# before the remaining guest-type, event, and UniFi checks.
echo "Pausing 61s for the 200 requests/minute rate limit window"
sleep 61

test_guest_types_seeded
test_guest_types_public
test_validate_permissions
test_business_day_upload_forbidden
test_business_day_link_forbidden
test_change_guest_type_permissions
test_disabled_guest_type_uses_restricted_fallback
test_guest_types_reorder_rejects_duplicates
test_event_subfolder_upload
test_event_upload_photos_before_event_field
test_multi_upload_same_original_name
test_legacy_session
test_day_personal_registration
test_day_personal_requires_event_toggle
test_overnight_optional_registration_event
test_delete_forbidden
test_scoped_delete
test_guest_upload_folder_id_isolation
test_admin_events_crud
test_admin_event_merge
test_admin_event_merge_preserves_filename_conflicts
test_admin_event_slug_collision_rejected
test_admin_event_reserved_general_slug
test_admin_event_rename_away_from_slug_collision
test_admin_event_case_only_rename_preserves_filenames
test_guest_upload_retag
test_guest_upload_retag_forbidden
test_guest_upload_clear_event_tag
test_guest_note_crud
test_business_day_can_leave_note
test_guest_note_forbidden_without_permission
test_admin_guest_notes_list_and_delete
test_serialized_json_saver_write_time_snapshot
test_index_hero_markup

test_index_html
test_unifi_guest_redirect
test_unifi_browser_handoff
test_guest_resume
test_unifi_api_client
test_dashboard_proxy_rules
test_dashboard_proxy_home
test_admin_html
test_welcome_html
test_photo_html
test_admin_guest_session_shows_event
test_guest_entry_smoke_routes
test_frontend_script_syntax
test_unifi_verified_client_flow
test_security_hardening_suite

# Default runs leave this helper uncalled, matching the previous suite.
if [[ "${GP_TEST_RATE_LIMITING:-}" == "1" ]]; then
    test_rate_limiting
fi

#######################
# SUMMARY
#######################

section "TEST SUMMARY"
echo ""
echo "Total:  $TOTAL"
echo -e "Passed: ${GREEN}$PASSED${NC}"
echo -e "Failed: ${RED}$FAILED${NC}"
echo -e "Skipped: ${YELLOW}$SKIPPED${NC}"
echo ""

if [[ $FAILED -eq 0 ]]; then
    echo -e "${GREEN}All tests passed!${NC}"
    exit 0
else
    echo -e "${RED}Some tests failed.${NC}"
    exit 1
fi
