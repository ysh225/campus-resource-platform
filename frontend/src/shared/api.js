export async function request(path, options = {}) {
 const token = sessionStorage.getItem('token');
 const response = await fetch(path, {...options, headers: {
  'Content-Type':'application/json', ...(token ? {Authorization:`Bearer ${token}`} : {}), ...options.headers
 }});
 const body = await response.json();
 if (!response.ok) {
  if (response.status === 401) sessionStorage.removeItem('token');
  throw new Error(body.message || `请求失败 ${response.status}`);
 }
 return body.data;
}
