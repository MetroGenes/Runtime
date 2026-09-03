# Runtime Heartbeat Monitor - Cloudflare Pages

This directory contains a Cloudflare Pages application for monitoring Runtime heartbeat status across multiple hosts.

## Features

- **Heartbeat Receiver**: POST endpoint to receive heartbeat pings
- **Status Dashboard**: Web UI showing real-time host status
- **Deadman Monitoring**: Automatic alerts when heartbeat stops (2-hour timeout)
- **Multi-host Support**: Track multiple Runtime deployments

## Architecture

```
runtime-heartbeat.sh (cron hourly)
  → POST /api/heartbeat (Cloudflare Pages Function)
  → Store in KV (2-hour TTL)
  → GET /api/heartbeat (Dashboard reads KV)
```

## Deployment

### 1. Create Cloudflare Pages Project

```bash
cd cloudflare-heartbeat
npx wrangler pages project create runtime-heartbeat
```

### 2. Create KV Namespace

```bash
npx wrangler kv:namespace create HEARTBEAT_KV
# Note the ID from output
```

### 3. Bind KV to Pages

In Cloudflare Dashboard:
1. Go to Pages → runtime-heartbeat → Settings → Functions
2. Add KV Namespace Binding:
   - Variable name: `HEARTBEAT_KV`
   - KV namespace: Select the created namespace

### 4. Set Environment Variables

In Cloudflare Dashboard → Pages → runtime-heartbeat → Settings → Environment variables:

```
HEARTBEAT_TOKEN=<generate-random-token>
```

Generate token:
```bash
openssl rand -hex 32
```

### 5. Deploy

```bash
npx wrangler pages deploy public
```

## Runtime Configuration

Update `.env` on each Runtime host:

```bash
# Cloudflare Pages heartbeat
CF_HEARTBEAT_URL=https://runtime-heartbeat.pages.dev/api/heartbeat
CF_HEARTBEAT_TOKEN=<same-token-as-cloudflare>

# Keep existing UPTIME_KUMA_PUSH_URL or HEALTHCHECKS_URL for redundancy
```

Update `bin/runtime-heartbeat.sh` to add CF Pages POST:

```bash
# Add after line 38 (after UPTIME_KUMA/HEALTHCHECKS push)
if [[ -n "${CF_HEARTBEAT_URL:-}" && -n "${CF_HEARTBEAT_TOKEN:-}" ]]; then
  cf_payload="$(python3 -c '
import json, os, sys
print(json.dumps({
  "host": os.environ.get("HOST_LABEL", "unknown"),
  "status": "pass" if sys.argv[1] == "0" else "fail",
  "exit_code": int(sys.argv[1]),
  "timestamp": __import__("datetime").datetime.utcnow().isoformat() + "Z"
}))
' "$rc")"
  wget -q -O /dev/null --timeout=15 \
    --header="Content-Type: application/json" \
    --header="X-Heartbeat-Token: ${CF_HEARTBEAT_TOKEN}" \
    --post-data="$cf_payload" \
    "${CF_HEARTBEAT_URL}" || true
fi
```

## Schedule Heartbeat

Add to crontab:

```bash
# Runtime heartbeat every hour
0 * * * * cd /home/user/Project/Runtime && ./bin/runtime-heartbeat.sh >> /var/log/runtime-heartbeat.log 2>&1
```

## Dashboard Access

Visit: `https://runtime-heartbeat.pages.dev`

Status indicators:
- 🟢 **正常** (< 1 hour since last heartbeat)
- 🟡 **延迟** (1-2 hours since last heartbeat)
- 🔴 **超时** (> 2 hours since last heartbeat)

## API Endpoints

### POST /api/heartbeat

Receive heartbeat ping.

**Headers:**
```
Content-Type: application/json
X-Heartbeat-Token: <token>
```

**Body:**
```json
{
  "host": "tokyo",
  "status": "pass",
  "exit_code": 0,
  "timestamp": "2026-07-29T11:00:00Z"
}
```

**Response:**
```json
{
  "ok": true,
  "host": "tokyo",
  "timestamp": "2026-07-29T11:00:00Z"
}
```

### GET /api/heartbeat

Get all heartbeat status.

**Response:**
```json
{
  "ok": true,
  "heartbeats": [
    {
      "host": "tokyo",
      "status": "pass",
      "timestamp": "2026-07-29T11:00:00Z",
      "body": { ... }
    }
  ],
  "count": 1
}
```

## Monitoring Logic

- **KV TTL**: 2 hours (automatic cleanup)
- **Stale threshold**: 1 hour (warning)
- **Dead threshold**: 2 hours (critical)
- **Dashboard refresh**: 60 seconds

## Security

- Token-based authentication
- KV namespace isolation
- CORS enabled for dashboard
- No sensitive data in heartbeat payload

## Testing

```bash
# Test heartbeat POST
curl -X POST https://runtime-heartbeat.pages.dev/api/heartbeat \
  -H "Content-Type: application/json" \
  -H "X-Heartbeat-Token: YOUR_TOKEN" \
  -d '{"host":"test","status":"pass","exit_code":0,"timestamp":"2026-07-29T11:00:00Z"}'

# Get status
curl https://runtime-heartbeat.pages.dev/api/heartbeat
```
