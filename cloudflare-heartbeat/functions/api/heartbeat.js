// Cloudflare Pages Function - Heartbeat receiver
// POST /api/heartbeat with X-Heartbeat-Token header

export async function onRequestPost(context) {
  const { request, env } = context;

  // Verify token
  const token = request.headers.get('X-Heartbeat-Token');
  const expectedToken = env.HEARTBEAT_TOKEN || 'change-me-in-cf-pages-settings';

  if (!token || token !== expectedToken) {
    return new Response('Unauthorized', { status: 401 });
  }

  try {
    const body = await request.json();
    const host = body.host || 'unknown';
    const status = body.status || 'unknown';
    const timestamp = new Date().toISOString();

    // Store in KV (requires KV namespace binding named HEARTBEAT_KV)
    if (env.HEARTBEAT_KV) {
      await env.HEARTBEAT_KV.put(
        `heartbeat:${host}`,
        JSON.stringify({
          host,
          status,
          timestamp,
          body
        }),
        { expirationTtl: 7200 } // 2 hours TTL
      );
    }

    return new Response(JSON.stringify({
      ok: true,
      host,
      timestamp
    }), {
      status: 200,
      headers: { 'Content-Type': 'application/json' }
    });
  } catch (error) {
    return new Response(JSON.stringify({
      ok: false,
      error: error.message
    }), {
      status: 500,
      headers: { 'Content-Type': 'application/json' }
    });
  }
}

// GET /api/heartbeat - Check status
export async function onRequestGet(context) {
  const { env } = context;

  if (!env.HEARTBEAT_KV) {
    return new Response(JSON.stringify({
      error: 'KV not configured'
    }), {
      status: 500,
      headers: { 'Content-Type': 'application/json' }
    });
  }

  try {
    // List all heartbeats
    const list = await env.HEARTBEAT_KV.list({ prefix: 'heartbeat:' });
    const heartbeats = [];

    for (const key of list.keys) {
      const value = await env.HEARTBEAT_KV.get(key.name);
      if (value) {
        heartbeats.push(JSON.parse(value));
      }
    }

    return new Response(JSON.stringify({
      ok: true,
      heartbeats,
      count: heartbeats.length
    }), {
      status: 200,
      headers: {
        'Content-Type': 'application/json',
        'Access-Control-Allow-Origin': '*'
      }
    });
  } catch (error) {
    return new Response(JSON.stringify({
      ok: false,
      error: error.message
    }), {
      status: 500,
      headers: { 'Content-Type': 'application/json' }
    });
  }
}
