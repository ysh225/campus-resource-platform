function createRequestError(message, details) {
 const error = new Error(message);
 error.kind = details.kind;
 error.status = details.status ?? null;
 error.code = details.code ?? null;
 if (details.cause !== undefined) error.cause = details.cause;
 return error;
}

export async function request(path, options = {}) {
 const token = sessionStorage.getItem('token');
 let response;

 try {
  response = await fetch(path, {
   ...options,
   headers: {
    'Content-Type': 'application/json',
    ...(token ? {Authorization: `Bearer ${token}`} : {}),
    ...options.headers
   }
  });
 } catch (cause) {
  throw createRequestError('网络请求失败，请检查连接后重试。', {
   kind: 'network',
   cause
  });
 }

 const body = await response.json();

 if (!response.ok) {
  if (response.status === 401) sessionStorage.removeItem('token');
  throw createRequestError(body?.message || `请求失败 ${response.status}`, {
   kind: 'http',
   status: response.status,
   code: body?.code
  });
 }

 return body.data;
}
