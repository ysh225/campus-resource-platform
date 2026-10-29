// M2's independent identity is deliberately isolated from the platform token.
export class M2ApiError extends Error {
  constructor(message, status = 0, code = 'NETWORK_ERROR') {
    super(message);
    this.name = 'M2ApiError';
    this.status = status;
    this.code = code;
    this.uncertain = status === 0 || status >= 500 || status === 408 || code === 'INVALID_RESPONSE';
  }
}

export function createM2Api({ storage, fetchImpl = globalThis.fetch, onUnauthorized = () => {}, timeoutMs = 20000 }) {
  const getToken = () => storage.getItem('m2Token');
  async function request(path, { method = 'GET', body, headers = {}, anonymous = false } = {}) {
    const token = anonymous ? null : getToken();
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
      const response = await fetchImpl(`/api/m2${path}`, {
        method, signal: controller.signal, cache: 'no-store', credentials: 'omit',
        headers: { Accept: 'application/json', ...(body ? { 'Content-Type': 'application/json' } : {}),
          ...(token ? { Authorization: `Bearer ${token}` } : {}), ...headers },
        ...(body ? { body: JSON.stringify(body) } : {})
      });
      // Even a non-JSON 401 must invalidate this session, but never a newer login.
      if (response.status === 401 && token && getToken() === token) {
        storage.removeItem('m2Token');
        onUnauthorized();
      }
      let result;
      try { result = await response.json(); } catch { /* Gateway errors may contain HTML. */ }
      if (!response.ok) {
        throw new M2ApiError(result?.message || `服务请求失败（${response.status}），请稍后重试。`,
          response.status, result?.code || 'HTTP_ERROR');
      }
      if (result?.code !== 'OK' || !Object.hasOwn(result, 'data')) {
        throw new M2ApiError('服务返回格式异常，无法确认操作结果。', response.status, 'INVALID_RESPONSE');
      }
      return result.data;
    } catch (error) {
      if (error instanceof M2ApiError) throw error;
      throw new M2ApiError(controller.signal.aborted ? '请求超时，请检查连接后重试。' : '无法连接 M2 服务，请检查服务与网络后重试。');
    } finally { clearTimeout(timer); }
  }
  const roomPath = id => `/rooms/${encodeURIComponent(id)}`;
  return {
    getToken,
    saveToken: token => storage.setItem('m2Token', token),
    clearToken: () => storage.removeItem('m2Token'),
    login: credentials => request('/auth/login', { method: 'POST', body: credentials, anonymous: true }),
    me: () => request('/auth/me'),
    logout: () => request('/auth/logout', { method: 'POST' }),
    eligibility: () => request('/eligibility'),
    options: () => request('/application-options'),
    rooms: filters => {
      const params = new URLSearchParams();
      for (const [key, value] of Object.entries(filters)) {
        if (value !== '' && value !== null && value !== undefined) params.set(key, String(value));
      }
      return request(`/rooms?${params}`);
    },
    room: id => request(roomPath(id)),
    flow: id => request(`${roomPath(id)}/approval-flow`),
    check: (id, body) => request(`${roomPath(id)}/check-application`, { method: 'POST', body }),
    submit: (body, key) => request('/applications', { method: 'POST', body, headers: { 'Idempotency-Key': key } })
  };
}
