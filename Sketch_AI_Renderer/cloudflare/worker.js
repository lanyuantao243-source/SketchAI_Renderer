const ARCHITECTURE_SYSTEM_PROMPT = 'Strictly maintain original architectural geometry, exact perspective, do not add or remove structural elements, highly detailed architectural visualization,';
const ARCHITECTURE_NEGATIVE_PROMPT = 'mutated structure, changed geometry, bad proportions, missing walls, hallucinatory architecture';

const CORS_HEADERS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, HEAD, POST, OPTIONS',
  'Access-Control-Allow-Headers': 'Content-Type, Authorization, X-API-Key, X-Beta-Code',
  'Access-Control-Max-Age': '86400'
};

export default {
  async fetch(request, env) {
    try {
      if (request.method === 'OPTIONS') {
        return new Response(null, { status: 204, headers: CORS_HEADERS });
      }

      const key = extractClientKey(request);
      if (!key) {
        return jsonResponse({ error: '请在插件中输入有效的卡密' }, 401);
      }

      if (!env.KEY_DB) {
        return jsonResponse({ error: 'Worker 未绑定 KEY_DB' }, 500);
      }

      if (!env.CARD_LOCKS) {
        return jsonResponse({ error: 'Worker 未绑定 CARD_LOCKS' }, 500);
      }

      const lockId = env.CARD_LOCKS.idFromName(key);
      const lock = env.CARD_LOCKS.get(lockId);

      return lock.fetch(request);
    } catch (_error) {
      return jsonResponse({ error: 'Worker 执行失败，请稍后重试或联系管理员' }, 500);
    }
  }
};

export class CardCreditLock {
  constructor(state, env) {
    this.state = state;
    this.env = env;
    this.queue = Promise.resolve();
  }

  async fetch(request) {
    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    const task = this.queue.then(() => this.handleRequest(request));
    this.queue = task.catch(() => undefined);
    return task;
  }

  async handleRequest(request) {
    try {
      const authResult = await verifyKeyAndCredits(request, this.env);
      if (!authResult.ok) {
        return jsonResponse({ error: authResult.message }, authResult.status || 401);
      }

      if (request.method === 'GET' || request.method === 'HEAD') {
        const body = request.method === 'HEAD'
          ? null
          : JSON.stringify({
              success: true,
              message: '卡密有效',
              credits: authResult.keyData.credits
            });
        return new Response(body, {
          status: 200,
          headers: {
            ...CORS_HEADERS,
            'Content-Type': 'application/json; charset=utf-8'
          }
        });
      }

      if (request.method !== 'POST') {
        return jsonResponse({ error: '只允许 POST 请求' }, 405);
      }

      const upstreamUrl = this.env.UPSTREAM_URL;
      if (!upstreamUrl) {
        return jsonResponse({ error: 'Worker 未配置 UPSTREAM_URL' }, 500);
      }

      const input = await readJson(request);
      const providerPayload = buildProviderPayload(input, this.env);
      const upstreamHeaders = buildUpstreamHeaders(this.env);

      const upstreamResponse = await fetch(upstreamUrl, {
        method: 'POST',
        headers: upstreamHeaders,
        body: JSON.stringify(providerPayload)
      });

      const contentType = upstreamResponse.headers.get('Content-Type') || 'application/json';
      const bodyText = await upstreamResponse.text();

      if (isBillableSuccess(upstreamResponse, bodyText, contentType)) {
        await deductCredit(this.env, authResult.key, authResult.keyData);
      }

      return new Response(bodyText, {
        status: upstreamResponse.status,
        headers: {
          ...CORS_HEADERS,
          'Content-Type': contentType
        }
      });
    } catch (_error) {
      return jsonResponse({ error: 'Worker 执行失败，请稍后重试或联系管理员' }, 500);
    }
  }
}

async function verifyKeyAndCredits(request, env) {
  const key = extractClientKey(request);
  if (!key) {
    return { ok: false, status: 401, message: '请在插件中输入有效的卡密' };
  }

  const keyDataString = await env.KEY_DB.get(key);
  if (!keyDataString) {
    return { ok: false, status: 401, message: '卡密不存在或填写错误' };
  }

  let keyData;
  try {
    keyData = JSON.parse(keyDataString);
  } catch (_error) {
    return { ok: false, status: 500, message: '卡密数据格式错误，请联系管理员' };
  }

  const credits = Number(keyData.credits || 0);
  if (!Number.isFinite(credits) || credits <= 0) {
    return { ok: false, status: 403, message: '该卡密渲染次数已用尽，请重新购买' };
  }

  keyData.credits = credits;
  return { ok: true, key, keyData };
}

function extractClientKey(request) {
  const authHeader = request.headers.get('Authorization') || '';
  const betaHeader = request.headers.get('X-Beta-Code') || '';
  const apiKeyHeader = request.headers.get('X-API-Key') || '';
  return normalizeToken(betaHeader || apiKeyHeader || authHeader);
}

function normalizeToken(value) {
  return String(value || '').trim().replace(/^Bearer\s+/i, '').replace(/^Key\s+/i, '');
}

async function deductCredit(env, key, keyData) {
  const nextData = {
    ...keyData,
    credits: Math.max(0, Number(keyData.credits || 0) - 1),
    updated_at: new Date().toISOString()
  };
  await env.KEY_DB.put(key, JSON.stringify(nextData));
}

async function readJson(request) {
  const text = await request.text();
  if (!text.trim()) return {};
  try {
    return JSON.parse(text);
  } catch (_error) {
    throw new Error('请求体不是合法 JSON');
  }
}

function buildProviderPayload(input, env) {
  const payload = { ...input };
  const userPrompt = String(input.prompt || '').trim();
  payload.prompt = enforceArchitecturePrompt(userPrompt);
  payload.negative_prompt = env.NEGATIVE_PROMPT || ARCHITECTURE_NEGATIVE_PROMPT;

  if (!payload.image && input.image_base64) payload.image = input.image_base64;
  if (!payload.image_url && input.image_base64 && truthy(env.IMAGE_AS_DATA_URL)) {
    payload.image_url = toDataUrl(input.image_base64);
  }
  if (!payload.images && Array.isArray(input.image_urls)) payload.images = input.image_urls;

  if (env.UPSTREAM_MODEL) payload.model = env.UPSTREAM_MODEL;

  return removeEmptyFields(payload);
}

function enforceArchitecturePrompt(prompt) {
  if (!prompt) return ARCHITECTURE_SYSTEM_PROMPT;
  if (prompt.startsWith(ARCHITECTURE_SYSTEM_PROMPT)) return prompt;
  return `${ARCHITECTURE_SYSTEM_PROMPT} ${prompt}`;
}

function buildUpstreamHeaders(env) {
  const headers = {
    'Content-Type': 'application/json',
    'Accept': 'application/json'
  };

  const upstreamKey = cleanHeaderValue(env.UPSTREAM_API_KEY || '');
  if (upstreamKey) {
    const authHeader = cleanHeaderName(env.UPSTREAM_AUTH_HEADER || 'Authorization');
    const authScheme = cleanHeaderValue(env.UPSTREAM_AUTH_SCHEME || 'Bearer');
    headers[authHeader] = authScheme.toLowerCase() === 'none'
      ? upstreamKey
      : `${authScheme} ${upstreamKey}`;
  }

  return headers;
}

function isBillableSuccess(response, bodyText, contentType) {
  if (!response.ok) return false;
  if (response.status === 202) return false;

  const payload = parseJsonSafely(bodyText, contentType);
  if (!payload) return true;
  if (payload.success === false) return false;

  return payload.success === true || hasImageResult(payload) || hasCompletedStatus(payload);
}

function parseJsonSafely(bodyText, contentType) {
  const text = String(bodyText || '').trim();
  if (!text) return null;
  if (!String(contentType || '').toLowerCase().includes('json') && !text.startsWith('{') && !text.startsWith('[')) {
    return null;
  }

  try {
    return JSON.parse(text);
  } catch (_error) {
    return null;
  }
}

function hasImageResult(payload) {
  const found = findDeep(payload, (value, key) => {
    const text = String(value || '');
    const name = String(key || '').toLowerCase();
    return text.startsWith('data:image/') ||
      text.startsWith('http://') ||
      text.startsWith('https://') ||
      (name.includes('b64') && text.length > 100) ||
      (name.includes('base64') && text.length > 100);
  });
  return Boolean(found);
}

function hasCompletedStatus(payload) {
  const completed = ['success', 'succeeded', 'completed', 'complete', 'done', 'finished', 'finish'];
  return Boolean(findDeep(payload, (value, key) => {
    const name = String(key || '').toLowerCase();
    if (!['status', 'state', 'successflag'].includes(name)) return false;
    return completed.includes(String(value || '').trim().toLowerCase());
  }));
}

function findDeep(value, predicate, key = '') {
  if (predicate(value, key)) return true;
  if (Array.isArray(value)) {
    return value.some((item, index) => findDeep(item, predicate, String(index)));
  }
  if (value && typeof value === 'object') {
    return Object.entries(value).some(([childKey, childValue]) => findDeep(childValue, predicate, childKey));
  }
  return false;
}

function cleanHeaderName(value) {
  const text = String(value || '').trim();
  return /^[A-Za-z0-9-]+$/.test(text) ? text : 'Authorization';
}

function cleanHeaderValue(value) {
  return String(value || '').replace(/[\r\n]+/g, '').trim();
}

function truthy(value) {
  return ['1', 'true', 'yes', 'on'].includes(String(value || '').toLowerCase());
}

function toDataUrl(value) {
  const text = String(value || '');
  if (text.startsWith('data:image/')) return text;
  return `data:image/png;base64,${text}`;
}

function removeEmptyFields(value) {
  const result = {};
  for (const [key, item] of Object.entries(value)) {
    if (item === undefined || item === null || item === '') continue;
    result[key] = item;
  }
  return result;
}

function jsonResponse(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      ...CORS_HEADERS,
      'Content-Type': 'application/json; charset=utf-8'
    }
  });
}
