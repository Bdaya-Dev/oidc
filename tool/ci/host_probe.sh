#!/usr/bin/env bash
# Asks the conformance suite for one URL every few seconds from the host and
# writes one JSON line per try (schema oidc.host_probe/1). When the app's
# requests stall in a simulator, this says whether the host's own network
# stalled too.
#
# curl's times are seconds from the start: connect (TCP), tls, first_byte,
# total; a phase that was not reached is 0. http is a string ("000": none). exit is curl's exit code (0 ok, 28
# timed out). Any HTTP status, 401 included, means the request got through.
#
# HOST_PROBE_URL, HOST_PROBE_INTERVAL (s), HOST_PROBE_TIMEOUT (s) and
# HOST_PROBE_COUNT (0: until killed) override the defaults.
set -u
url="${HOST_PROBE_URL:-https://www.certification.openid.net/api/server}"
interval="${HOST_PROBE_INTERVAL:-15}"
limit="${HOST_PROBE_TIMEOUT:-20}"
count="${HOST_PROBE_COUNT:-0}"
i=0
while [ "$count" -eq 0 ] || [ "$i" -lt "$count" ]; do
  i=$((i + 1))
  # A failed request is a result here: curl still writes its line.
  curl -s -o /dev/null -m "$limit" -w "{\"schema\":\"oidc.host_probe/1\",\"at\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\",\"exit\":%{exitcode},\"http\":\"%{response_code}\",\"ip\":\"%{remote_ip}\",\"connect\":%{time_connect},\"tls\":%{time_appconnect},\"first_byte\":%{time_starttransfer},\"total\":%{time_total}}\n" "$url"
  if [ "$count" -eq 0 ] || [ "$i" -lt "$count" ]; then sleep "$interval"; fi
done
# The last request's failure is in its line, not this script's.
exit 0
